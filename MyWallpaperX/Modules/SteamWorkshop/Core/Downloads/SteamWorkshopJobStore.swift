//
//  SteamWorkshopJobStore.swift
//  MyWallpaperX
//

import Combine
import Darwin
import Foundation

// 下载任务单一权威：job/attempt/queue ordinal/state/receipt/提交阶段。
//
// 合同：
// - 同一 workshopItem 至多一个非终态任务（去重）；同任务重试递增 attempt。
// - 状态迁移只经 reducer（纯函数），非法迁移被拒绝而非静默改写。
// - 持久化：版本化 JSON、原子替换（.atomic）、不含任何凭据；当前权威
//   文件不可读时保留原字节并拒绝全部写入，不能以空状态覆盖未知任务。
// - 账号隔离：任务携带 accountSteamId；出队/取消可按账号过滤，其它账号的
//   任务不接管。
// - 执行器在 Service；库内现有元数据指针是 ready 的唯一提交依据。

enum SteamDownloadJobState: String, Codable, Equatable {
    case queued
    case running
    case staged
    case failed
    case cancelled

    case committing
    case completed

    var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled }
}

struct SteamDownloadJob: Codable, Identifiable, Equatable {
    let id: String
    let workshopItemId: String
    let title: String
    var state: SteamDownloadJobState
    var attempt: Int
    var queueOrdinal: Int
    let accountSteamId: String
    var stagingPath: String?
    var stagingManifestId: String? = nil
    var stagingLeaseIdentity: SteamWorkshopStagingLeaseIdentity? = nil
    var receipt: SteamWorkshopStagedReceipt? = nil
    var preparedCommit: SteamWorkshopLibraryCommit? = nil
    var failureMessage: String?
    let createdAt: Date
    var updatedAt: Date

    // Derived identity of this attempt; `id` still identifies the durable job.
    var attemptKey: String { Self.attemptKey(jobID: id, attempt: attempt) }

    // The existing helper, progress and terminal rows share the same spelling.
    nonisolated fileprivate static func attemptKey(jobID: String, attempt: Int) -> String {
        "\(jobID)-\(attempt)"
    }

    var isActive: Bool { !isTerminal }
    var isTerminal: Bool { state.isTerminal }
}

enum SteamDownloadHistoryOutcome: String, Codable, Equatable {
    case completed
    case failed
    case cancelled
}

/// A durable, terminal attempt owned by JobStore. `recordID` is only a reference
/// to the download library; history never decides whether an item is still ready.
struct SteamDownloadHistoryEntry: Codable, Identifiable, Equatable {
    let jobID: String
    let workshopItemId: String
    let title: String
    let accountSteamId: String
    let attempt: Int
    let outcome: SteamDownloadHistoryOutcome
    let failureMessage: String?
    let recordID: String?
    let terminalAt: Date

    var id: String { SteamDownloadJob.attemptKey(jobID: jobID, attempt: attempt) }
}

enum SteamDownloadJobEvent: Equatable {
    case retryQueued(ordinal: Int)
    case resourcesReleased
    case started
    case resumed
    /// 用户暂停：running → queued，保留完整恢复身份（staging/manifest/lease），
    /// 已下载字节不清。恢复复用既有出队路径（.started 保留 queued 的恢复身份）。
    case paused
    /// 用户插队：仅调整队列序，不改状态与恢复身份。
    case promoted(ordinal: Int)
    case stagingAllocated(
        path: String,
        manifestId: String,
        leaseIdentity: SteamWorkshopStagingLeaseIdentity
    )
    case recoveryInvalidated
    case staged(SteamWorkshopStagedReceipt)
    case committing(SteamWorkshopLibraryCommit)
    case completed
    case failed(String)
    case cancelled
}

/// 状态 reducer：非法迁移返回 nil。
enum SteamDownloadJobReducer {
    static func apply(
        _ event: SteamDownloadJobEvent,
        to job: SteamDownloadJob,
        now: Date
    ) -> SteamDownloadJob? {
        var next = job
        next.updatedAt = now
        switch event {
        case .retryQueued(let ordinal):
            guard job.state == .failed else { return nil }
            next.state = .queued
            next.queueOrdinal = ordinal
            next.failureMessage = nil
        case .resourcesReleased:
            guard job.state == .completed || job.state == .cancelled else { return nil }
            next.stagingPath = nil
            next.stagingManifestId = nil
            next.stagingLeaseIdentity = nil
            next.receipt = nil
            next.preparedCommit = nil
        case .started:
            guard job.state == .queued || job.state == .failed else { return nil }
            next.state = .running
            next.attempt = job.attempt + 1
            next.failureMessage = nil
            next.receipt = nil
            next.preparedCommit = nil
            // A queued retry may retain a complete descriptor-bound recovery
            // identity. A direct retry of an identityless failed job must start
            // a fresh helper lease instead of re-adopting its old lexical path.
            if job.state == .failed && job.stagingLeaseIdentity?.isComplete != true {
                next.stagingPath = nil
                next.stagingManifestId = nil
                next.stagingLeaseIdentity = nil
            }
        case .resumed:
            guard job.state == .failed, let path = job.stagingPath, path.hasPrefix("/"),
                  let manifestId = job.stagingManifestId,
                  SteamWorkshopLibraryTransaction.validID(manifestId),
                  job.stagingLeaseIdentity?.isComplete == true else { return nil }
            next.state = .running
            next.attempt = job.attempt + 1
            next.failureMessage = nil
            next.receipt = nil
            next.preparedCommit = nil
        case .paused:
            // 暂停不新增持久化状态枚举：任务回 queued 并完整保留恢复身份，
            // 重启后按普通 queued 任务经 .started 复用断点续传。
            guard job.state == .running else { return nil }
            next.state = .queued
        case .promoted(let ordinal):
            // 多次插队使 ordinal 递减为负无碍：出队取 min、恢复取 max、
            // 新入队取 max+1，min/max 语义均不受负值影响。
            guard job.state == .queued else { return nil }
            next.queueOrdinal = ordinal
        case .stagingAllocated(let path, let manifestId, let leaseIdentity):
            guard job.state == .running, path.hasPrefix("/"), !path.utf8.contains(0),
                  leaseIdentity.isComplete,
                  SteamWorkshopLibraryTransaction.validID(manifestId),
                  (job.stagingPath == nil || job.stagingPath == path),
                  (job.stagingManifestId == nil || job.stagingManifestId == manifestId),
                  (job.stagingLeaseIdentity == nil || job.stagingLeaseIdentity == leaseIdentity)
            else { return nil }
            next.stagingPath = path
            next.stagingManifestId = manifestId
            next.stagingLeaseIdentity = leaseIdentity
        case .recoveryInvalidated:
            guard job.state == .running else { return nil }
            next.stagingPath = nil
            next.stagingManifestId = nil
            next.stagingLeaseIdentity = nil
        case .staged(let receipt):
            guard job.state == .running, receipt.jobId == job.attemptKey,
                  receipt.workshopId == job.workshopItemId, receipt.accountSteamId == job.accountSteamId,
                  receipt.stagingLeaseIdentity?.isComplete == true,
                  job.stagingManifestId == nil || job.stagingManifestId == receipt.manifestId,
                  let stagedIdentity = job.stagingLeaseIdentity,
                  stagedIdentity == receipt.stagingLeaseIdentity else { return nil }
            next.state = .staged
            next.receipt = receipt
            next.stagingPath = receipt.stagingURL.path
            next.stagingManifestId = receipt.manifestId
            next.stagingLeaseIdentity = receipt.stagingLeaseIdentity
        case .committing(let commit):
            guard job.state == .staged, commit.jobId == job.receipt?.jobId,
                  commit.attempt == job.attempt, commit.workshopId == job.workshopItemId,
                  commit.manifestId == job.receipt?.manifestId, commit.contentDigest == job.receipt?.contentDigest else { return nil }
            next.state = .committing
            next.preparedCommit = commit
        case .completed:
            guard job.state == .committing, job.preparedCommit != nil else { return nil }
            next.state = .completed
        case .failed(let message):
            guard !job.isTerminal else { return nil }
            next.state = .failed
            next.failureMessage = message
        case .cancelled:
            guard !job.isTerminal || job.state == .failed else { return nil }
            next.state = .cancelled
        }
        return next
    }
}

@MainActor
final class SteamDownloadJobStore: ObservableObject {
    struct PersistedState: Codable {
        var version: Int
        var jobs: [SteamDownloadJob]
        var history: [SteamDownloadHistoryEntry]

        init(version: Int, jobs: [SteamDownloadJob], history: [SteamDownloadHistoryEntry] = []) {
            self.version = version
            self.jobs = jobs
            self.history = history
        }
    }

    static let persistenceVersion = 5
    static let historyLimit = 100
    static let historyRetentionInterval: TimeInterval = 30 * 24 * 60 * 60

    @Published private(set) var jobs: [SteamDownloadJob] = [] {
        didSet { activePositions = [:]; indexedJobCount = 0 }
    }
    @Published private(set) var history: [SteamDownloadHistoryEntry] = []
    // This is a first-position read index, not a second job list.
    private var activePositions: [String: Int] = [:]
    private var indexedJobCount = 0
    /// 当前持久 owner 是否可写；加载或保存失败时 UI 可提示（不伪报已保存）。
    private(set) var lastSaveSucceeded = true

    private var ordinal = 0
    /// An unreadable current file is still authoritative.
    /// Keep it in place and reject every mutation for this store lifetime.
    private var persistenceMutationAllowed = true
    private let persistenceURL: URL
    private let now: () -> Date

    init(
        persistenceURL: URL? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.now = now
        self.persistenceURL = persistenceURL ?? Self.defaultPersistenceURL()
        // 注入路径与默认路径统一确保父目录存在，否则原子写入会静默失败。
        try? FileManager.default.createDirectory(
            at: self.persistenceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        loadPersistedJobs()
    }

    static func defaultPersistenceURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("MyWallpaperX/SteamJobs", isDirectory: true)
        return base.appendingPathComponent("jobs-v5.json")
    }

    // MARK: - 查询

    func job(id: String) -> SteamDownloadJob? {
        jobs.first { $0.id == id }
    }

    func activeJob(forWorkshopItemId workshopItemId: String) -> SteamDownloadJob? {
        let rows = jobs
        guard rows.count >= 128 else { return rows.first { $0.workshopItemId == workshopItemId && $0.isActive } }
        if let position = activePositions[workshopItemId] { return rows[position] }
        while indexedJobCount < rows.count {
            let index = indexedJobCount
            indexedJobCount += 1
            guard rows[index].isActive else { continue }
            let id = rows[index].workshopItemId
            if activePositions[id] == nil { activePositions[id] = index }
            if id == workshopItemId { return rows[index] }
        }
        return nil
    }

    func failedJob(forWorkshopItemId workshopItemId: String, accountSteamId: String) -> SteamDownloadJob? {
        jobs.lazy
            .filter {
                $0.workshopItemId == workshopItemId && $0.state == .failed
                    && $0.accountSteamId == accountSteamId
            }
            .max { $0.updatedAt < $1.updatedAt }
    }

    func isQueuedOrRunning(workshopItemId: String) -> Bool {
        activeJob(forWorkshopItemId: workshopItemId) != nil
    }

    var activeJobs: [SteamDownloadJob] {
        jobs.filter(\.isActive)
    }

    var queuedCount: Int {
        jobs.lazy.filter { $0.state == .queued }.count
    }

    // MARK: - 命令

    /// 入队（去重）：已有同 item 非终态任务则原样返回 (existing, false)。
    @discardableResult
    func enqueue(
        workshopItemId: String,
        title: String,
        accountSteamId: String,
        stagingPath: String? = nil
    ) -> (job: SteamDownloadJob, isNew: Bool) {
        if let existing = activeJob(forWorkshopItemId: workshopItemId) {
            return (existing, false)
        }
        ordinal += 1
        if let failed = failedJob(forWorkshopItemId: workshopItemId, accountSteamId: accountSteamId) {
            let queued = apply(.retryQueued(ordinal: ordinal), toID: failed.id)
            return (queued ?? failed, queued != nil)
        }
        let stamp = now()
        let job = SteamDownloadJob(
            id: UUID().uuidString,
            workshopItemId: workshopItemId,
            title: title,
            state: .queued,
            attempt: 0,
            queueOrdinal: ordinal,
            accountSteamId: accountSteamId,
            stagingPath: stagingPath,
            stagingManifestId: nil,
            failureMessage: nil,
            createdAt: stamp,
            updatedAt: stamp
        )
        let candidate = jobs + [job]
        save(candidate)
        guard lastSaveSucceeded else { return (job, false) }
        jobs = candidate
        history = retainedHistory(history, now: stamp)
        return (job, true)
    }

    /// 出队：当前账号的最早入队 queued 任务（账号隔离）。`excluding` 为用户
    /// 暂停中的 workshopItemId——暂停任务不参与自动出队，由显式恢复接管。
    func popNextQueued(
        forAccount accountSteamId: String?,
        excluding itemIDs: Set<String> = []
    ) -> SteamDownloadJob? {
        let queue = jobs
        let selected = queue.indices.lazy.filter { index in
            queue[index].state == .queued
                && (accountSteamId == nil || queue[index].accountSteamId == accountSteamId)
                && !itemIDs.contains(queue[index].workshopItemId)
        }.min { queue[$0].queueOrdinal < queue[$1].queueOrdinal }
        guard let selected else { return nil }
        return apply(.started, toID: queue[selected].id)
    }

    /// 用户插队：把目标 queued 任务调到当前最小 ordinal 之前并持久化发布。
    /// 目标已是队首时同样前移一位（幂等无副作用）；经 reducer 单一迁移路径。
    @discardableResult
    func promote(workshopItemId: String, forAccount accountSteamId: String?) -> SteamDownloadJob? {
        guard let job = jobs.first(where: {
            $0.workshopItemId == workshopItemId && $0.state == .queued
                && (accountSteamId == nil || $0.accountSteamId == accountSteamId)
        }), let currentMin = jobs.lazy.filter({ $0.state == .queued }).map(\.queueOrdinal).min() else {
            return nil
        }
        return apply(.promoted(ordinal: currentMin - 1), toID: job.id)
    }

    /// 事件应用：reducer 拒绝的迁移返回 nil；成功则替换并持久化。
    @discardableResult
    func apply(_ event: SteamDownloadJobEvent, toID jobID: String) -> SteamDownloadJob? {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              let next = SteamDownloadJobReducer.apply(event, to: jobs[index], now: now()) else {
            return nil
        }
        var candidate = jobs
        candidate[index] = next
        let terminal = next.state != jobs[index].state ? historyEntry(for: next) : nil
        return commit(candidate, at: next.updatedAt, replacing: terminal.map { [$0] } ?? []) ? next : nil
    }

    @discardableResult
    func cancel(id: String) -> SteamDownloadJob? {
        apply(.cancelled, toID: id)
    }

    /// 取消全部非终态任务（登出/换号）；返回被取消的 workshopItemId 列表
    /// （供调用方清理对应 UI 投影）。
    @discardableResult
    func cancelAll(forAccount accountSteamId: String? = nil) -> [String] {
        let stamp = now()
        var cancelled: [SteamDownloadHistoryEntry] = []
        let candidate = jobs.map { job in
            guard job.isActive, accountSteamId == nil || job.accountSteamId == accountSteamId,
                  let next = SteamDownloadJobReducer.apply(.cancelled, to: job, now: stamp),
                  let entry = historyEntry(for: next) else { return job }
            cancelled.append(entry)
            return next
        }
        guard !cancelled.isEmpty else { return [] }
        guard commit(candidate, at: stamp, replacing: cancelled) else { return [] }
        return cancelled.map(\.workshopItemId)
    }

    private func commit(_ candidate: [SteamDownloadJob], at stamp: Date,
                        replacing updates: [SteamDownloadHistoryEntry]) -> Bool {
        guard let ordered = save(candidate, replacing: updates, publishingAt: stamp) else { return false }
        jobs = candidate
        history = retainedHistory(ordered, now: stamp)
        return true
    }

    /// Removes only terminal history records. Jobs, queue intent and the download
    /// library remain untouched.
    @discardableResult
    func clearHistory(forAccount accountSteamId: String? = nil) throws -> Int {
        let candidate: [SteamDownloadHistoryEntry]
        if let accountSteamId {
            candidate = history.filter { $0.accountSteamId != accountSteamId }
        } else {
            candidate = []
        }
        let removedCount = history.count - candidate.count
        guard removedCount > 0 else { return 0 }
        guard save(jobs, history: candidate) != nil else { throw CocoaError(.fileWriteUnknown) }
        history = candidate
        return removedCount
    }

    /// Removes every terminal attempt of one job for the account (panel-side
    /// clearing only; the download library is untouched).
    @discardableResult
    func removeHistory(forJobID jobID: String, accountSteamId: String?) throws -> Int {
        guard let accountSteamId, !accountSteamId.isEmpty else { return 0 }
        let candidate = history.filter {
            $0.accountSteamId != accountSteamId || $0.jobID != jobID
        }
        let removedCount = history.count - candidate.count
        guard removedCount > 0 else { return 0 }
        guard save(jobs, history: candidate) != nil else { throw CocoaError(.fileWriteUnknown) }
        history = candidate
        return removedCount
    }


    /// Caller supplies only available, published metadata pointers. Unpublished directories cannot settle a job.
    func reconcileInterruptedCommits(published readPublished: @autoclosure () -> [String: SteamWorkshopLibraryCommit]) {
        let active = activeJobs
        // Freeze the available pointers before any job mutation, and only if a commit can consume them.
        let published = active.contains { $0.state == .committing } ? readPublished() : [:]
        for job in active where job.state == .staged || job.state == .committing {
            if job.state == .committing, let commit = published[job.workshopItemId],
               commit == job.preparedCommit, !commit.removed {
                _ = apply(.completed, toID: job.id)
            } else {
                _ = apply(.failed(String(localized: "The last import wasn’t committed, so the old version is unchanged; start the download again.")), toID: job.id)
            }
        }
    }

    // MARK: - 持久化（版本化 + 原子替换 + 无凭据）

    @discardableResult
    private func save(
        _ candidate: [SteamDownloadJob],
        history candidateHistory: [SteamDownloadHistoryEntry]? = nil,
        replacing updates: [SteamDownloadHistoryEntry] = [],
        publishingAt: Date? = nil
    ) -> [SteamDownloadHistoryEntry]? {
        guard persistenceMutationAllowed else {
            lastSaveSucceeded = false
            return nil
        }
        // Failed jobs are durable user-visible intent. They are retried only by an
        // explicit user action and retain their staging identity for bounded cleanup.
        let persisted = candidate.filter { $0.isActive || $0.state == .failed || $0.stagingPath != nil || $0.preparedCommit != nil }
        let current = candidateHistory ?? history
        let stamp = now()
        // At the earlier cutoff, an omitted tail can never enter either later top 100.
        let ordered = updates.isEmpty ? current
            : orderedHistory(current, at: min(stamp, publishingAt ?? stamp), replacing: updates)
        let retained = retainedHistory(ordered, now: stamp)
        let state = PersistedState(
            version: Self.persistenceVersion,
            jobs: persisted,
            history: retained
        )
        guard let data = try? JSONEncoder().encode(state) else {
            lastSaveSucceeded = false
            return nil
        }
        do {
            try data.write(to: persistenceURL, options: .atomic)
            lastSaveSucceeded = true
            return ordered
        } catch {
            lastSaveSucceeded = false
            return nil
        }
    }

    private func loadPersistedJobs() {
        let descriptor = Darwin.open(
            persistenceURL.path,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        )
        guard descriptor >= 0 else {
            if errno == ENOENT { return }
            rejectUnreadableAuthoritativeState()
            return
        }
        var fileInfo = stat()
        guard fstat(descriptor, &fileInfo) == 0,
              (fileInfo.st_mode & S_IFMT) == S_IFREG,
              fileInfo.st_nlink == 1 else {
            _ = Darwin.close(descriptor)
            rejectUnreadableAuthoritativeState()
            return
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let data: Data
        do {
            data = try handle.readToEnd() ?? Data()
            try handle.close()
        } catch {
            try? handle.close()
            rejectUnreadableAuthoritativeState()
            return
        }
        guard let state = try? JSONDecoder().decode(PersistedState.self, from: data),
              state.version == Self.persistenceVersion else {
            rejectUnreadableAuthoritativeState()
            return
        }
        jobs = state.jobs
        let stamp = now()
        let restoredHistory = orderedHistory(state.history, at: stamp)
        var recoveredFailureIDs: Set<String> = []
        ordinal = jobs.lazy.map(\.queueOrdinal).max() ?? 0
        // A partial is resumable only when path, manifest and descriptor identity
        // were durably captured as one unit. An incomplete tuple cannot resume,
        // clean or adopt the lexical staging name from only device+inode.
        for index in jobs.indices {
            let stagingIdentityIsComplete = jobs[index].stagingLeaseIdentity?.isComplete == true
            let receiptIdentityIsIncomplete = jobs[index].receipt != nil
                && jobs[index].receipt?.stagingLeaseIdentity?.isComplete != true
            if (jobs[index].stagingLeaseIdentity != nil && !stagingIdentityIsComplete)
                || receiptIdentityIsIncomplete {
                jobs[index].stagingPath = nil
                jobs[index].stagingManifestId = nil
                jobs[index].stagingLeaseIdentity = nil
                jobs[index].receipt = nil
                if jobs[index].state == .staged {
                    jobs[index].state = .failed
                    jobs[index].failureMessage = String(localized: "The staging identity has no creation time; the task intent was kept. Download again.")
                    jobs[index].updatedAt = stamp
                    recoveredFailureIDs.insert(jobs[index].id)
                }
            }
            let hasRecoveryField = jobs[index].stagingPath != nil
                || jobs[index].stagingManifestId != nil
                || jobs[index].stagingLeaseIdentity != nil
                || jobs[index].receipt != nil
            let hasCompleteRecovery = jobs[index].stagingPath != nil
                && jobs[index].stagingManifestId != nil
                && jobs[index].stagingLeaseIdentity?.isComplete == true
                && (jobs[index].receipt == nil
                    || jobs[index].receipt?.stagingLeaseIdentity?.isComplete == true)
            if hasRecoveryField && !hasCompleteRecovery {
                jobs[index].stagingPath = nil
                jobs[index].stagingManifestId = nil
                jobs[index].stagingLeaseIdentity = nil
                jobs[index].receipt = nil
            }
        }
        for index in jobs.indices where jobs[index].state == .running {
            if jobs[index].stagingPath != nil && jobs[index].stagingManifestId != nil
                && jobs[index].stagingLeaseIdentity?.isComplete == true {
                jobs[index].state = .failed
                jobs[index].failureMessage = String(localized: "The last download was interrupted. Try again to verify and recover the completed chunks.")
                jobs[index].updatedAt = stamp
                recoveredFailureIDs.insert(jobs[index].id)
            } else {
                jobs[index].state = .queued
                jobs[index].stagingPath = nil
                jobs[index].stagingManifestId = nil
                jobs[index].stagingLeaseIdentity = nil
            }
        }
        let recovered: [SteamDownloadHistoryEntry] = recoveredFailureIDs.isEmpty ? [] : jobs.compactMap { job in
            job.state == .failed && recoveredFailureIDs.contains(job.id) ? historyEntry(for: job) : nil
        }
        history = recovered.isEmpty ? restoredHistory : orderedHistory(restoredHistory, at: stamp, replacing: recovered)

        if history != state.history || jobs != state.jobs {
            save(jobs, history: history)
        } else {
            lastSaveSucceeded = true
        }
    }

    private func historyEntry(for job: SteamDownloadJob) -> SteamDownloadHistoryEntry? {
        let outcome: SteamDownloadHistoryOutcome
        switch job.state {
        case .completed:
            outcome = .completed
        case .failed:
            outcome = .failed
        case .cancelled:
            outcome = .cancelled
        case .queued, .running, .staged, .committing:
            return nil
        }
        return SteamDownloadHistoryEntry(
            jobID: job.id,
            workshopItemId: job.workshopItemId,
            title: job.title,
            accountSteamId: job.accountSteamId,
            attempt: job.attempt,
            outcome: outcome,
            failureMessage: job.failureMessage,
            recordID: outcome == .completed ? job.workshopItemId : nil,
            terminalAt: job.updatedAt
        )
    }

    /// Save and publication may use different clocks. Limit only at the consumer.
    private func retainedHistory(_ ordered: [SteamDownloadHistoryEntry], now: Date) -> [SteamDownloadHistoryEntry] {
        let cutoff = now.addingTimeInterval(-Self.historyRetentionInterval)
        guard let oldest = ordered.last else { return ordered }
        if oldest.terminalAt >= cutoff { return ordered }
        return Array(ordered.prefix { $0.terminalAt >= cutoff })
    }

    private func orderedHistory(_ candidate: [SteamDownloadHistoryEntry], at earliestStamp: Date,
                                replacing updates: [SteamDownloadHistoryEntry] = []) -> [SteamDownloadHistoryEntry] {
        let cutoff = earliestStamp.addingTimeInterval(-Self.historyRetentionInterval)
        var entryByID: [String: SteamDownloadHistoryEntry] = [:]
        for entry in candidate where entry.terminalAt >= cutoff {
            let id = entry.id
            if let existing = entryByID[id], existing.terminalAt >= entry.terminalAt { continue }
            entryByID[id] = entry
        }
        // Replacing an attempt suppresses its old outcome even if the new one has expired.
        for entry in updates { entryByID[entry.id] = entry.terminalAt >= cutoff ? entry : nil }
        return entryByID.sorted { lhs, rhs in
            if lhs.value.terminalAt != rhs.value.terminalAt { return lhs.value.terminalAt > rhs.value.terminalAt }
            return lhs.key < rhs.key
        }.prefix(Self.historyLimit).map(\.value)
    }

    private func rejectUnreadableAuthoritativeState() {
        jobs = []
        history = []
        persistenceMutationAllowed = false
        lastSaveSucceeded = false
    }
}
