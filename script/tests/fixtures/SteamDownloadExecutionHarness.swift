import Foundation
// 65a13231 给 +Downloads.swift 加了下载完成预热投影（通知名声明在 Shell 层），
// 该 fixture 的编译集不含 Shell，需要同名扩展才能编译整个文件。
extension Notification.Name {
    static let steamWorkshopSceneDownloadCompleted = Notification.Name("SteamWorkshopSceneDownloadCompleted")
}
struct SteamWorkshopBrowserItem: Codable { let id: String; let title: String; var fileSizeText: String? { nil } }
struct SteamWorkshopDownloadRecord: Codable, Equatable {
    enum Dependency: Codable, Equatable { case none, missing(String) }
    enum Status: Equatable, Codable { case queued, downloading, ready, failed(String) }
    let id: String; let title: String; let sizeText: String; var dependencyStatus = Dependency.none
    let status: Status
    var createdAt: Date? = nil
    var intentAccountSteamID: String? = nil
    var isStartupSnapshot: Bool? = nil
    var requiredWebDependencyID: String? = nil
    var updatedAt: Date = .distantPast
    var sizeBytes: Int64? = nil
    var publishedRevision: String? = nil
}
struct SteamWorkshopInstalledLibraryScanContext { let libraryRoot: URL }
struct SteamWorkshopProject {}
// Data-only stand-ins isolate the real executor/publication methods from unrelated AppKit rendering.
struct SteamWorkshopDownloadMetadataSnapshot: Codable {
    let fetchedAt: Date; let item: SteamWorkshopBrowserItem; let sourceVideoRelativePath: String?
    let previewRelativePath: String?; let exportedVideoURL: URL?; let legacyFolderURL: URL?; var legacyRemoved: Bool? = nil
    var commit: SteamWorkshopLibraryCommit? = nil
    var firstDownloadedAt: Date? = nil
}
@MainActor final class Auth { var steamId: String? = "76561198000000000"; var isOnline: Bool { steamId != nil } }
final class Transport: SteamServiceTransporting {
    var isRunning = false
    var onOutput: ((Data) -> Void)?; var onError: ((String) -> Void)?; var onTermination: ((Int32) -> Void)?
    var commands: [[String: Any]] = []
    var receipt: [String: Any] = [:]
    var hold = false
    var requireStagingAcknowledgement = false
    var failJobStoreBeforeAllocatedEvent = false
    var jobStoreURL: URL?
    var savedJobStoreURL: URL?
    var observedPersistedIdentityBeforeAcknowledgement = false
    var advertisedStagingAcknowledgementCapability: String? = SteamServiceProtocol.stagingAcknowledgementCapability
    var advertisesCdnDownloadCapability = true
    var rejectStagingAcknowledgementWithIntegrity = false
    var allocatedEventHasWrongAccountEpoch = false
    var allocatedEventOmitsAccountEpoch = false
    var allocatedEventHasWrongBirth = false; var terminalReceiptHasWrongBirth = false
    var replaceStagingBeforeProgress = false
    var startErrorCode: String?
    var preAllocationFailure: String?
    private var didReplaceStaging = false
    private var heldStartRequests: [String: [String: Any]] = [:]
    private func receiptData(for request: [String: Any]) -> [String: Any] {
        var data = receipt
        let payload = request["payload"] as? [String: Any]
        if payload?["workshopId"] as? String == "654321" {
            data["workshopId"] = "654321"
            data["stagingPath"] = receipt["secondStagingPath"]
            data["stagingDevice"] = receipt["secondStagingDevice"]
            data["stagingInode"] = receipt["secondStagingInode"]
            data["stagingBirthSeconds"] = receipt["secondStagingBirthSeconds"]
            data["stagingBirthNanoseconds"] = receipt["secondStagingBirthNanoseconds"]
        }
        data.removeValue(forKey: "secondStagingPath")
        data.removeValue(forKey: "secondStagingDevice")
        data.removeValue(forKey: "secondStagingInode")
        data.removeValue(forKey: "secondStagingBirthSeconds")
        data.removeValue(forKey: "secondStagingBirthNanoseconds")
        return data
    }
    func emit(_ frame: [String: Any]) { var bytes = try! JSONSerialization.data(withJSONObject: frame); bytes.append(10); onOutput?(bytes) }
    func start() throws {
        isRunning = true
        emit([
            "v": 1, "type": "ready", "protocol": 1, "helperVersion": "test",
            "capabilities": (advertisedStagingAcknowledgementCapability.map {
                ["ping", "shutdown", $0]
            } ?? ["ping", "shutdown"]) + (advertisesCdnDownloadCapability ? [SteamServiceProtocol.cdnDownloadCapability] : []),
        ])
    }
    func send(_ data: Data) -> Bool {
        let request = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        commands.append(request)
        let command = request["command"] as! String
        let responseData = receiptData(for: request)
        if command == "startDownload", let preAllocationFailure {
            emit(["v": 1, "type": "result", "ok": false, "requestId": request["requestId"]!,
                  "accountEpoch": request["accountEpoch"]!,
                  "error": ["code": "accessDenied", "message": preAllocationFailure]])
            return true
        }
        if command == "startDownload" {
            if failJobStoreBeforeAllocatedEvent {
                let original = jobStoreURL!.appendingPathExtension("before-allocation")
                try! FileManager.default.moveItem(at: jobStoreURL!, to: original)
                try! FileManager.default.createDirectory(
                    at: jobStoreURL!, withIntermediateDirectories: false
                )
                savedJobStoreURL = original
            }
            if replaceStagingBeforeProgress && !didReplaceStaging {
                didReplaceStaging = true
                let target = URL(fileURLWithPath: responseData["stagingPath"] as! String, isDirectory: true)
                let original = target.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("original-prebind", isDirectory: true)
                try! FileManager.default.moveItem(at: target, to: original)
                try! FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                try! Data("replacement".utf8).write(to: target.appendingPathComponent("sentinel"))
            }
            var progress: [String: Any] = [
                "v": 1, "type": "event", "event": "downloadProgress",
                "requestId": request["requestId"]!, "jobId": request["jobId"]!, "sequence": 1,
                "stage": requireStagingAcknowledgement || failJobStoreBeforeAllocatedEvent
                    ? "allocated" : "downloading",
                "stagingPath": responseData["stagingPath"]!,
                "manifestId": responseData["manifestId"]!,
                "stagingDevice": responseData["stagingDevice"]!,
                "stagingInode": responseData["stagingInode"]!,
                "stagingBirthSeconds": responseData["stagingBirthSeconds"]!,
                "stagingBirthNanoseconds": responseData["stagingBirthNanoseconds"]!,
            ]
            if !allocatedEventOmitsAccountEpoch {
                let accountEpoch = request["accountEpoch"] as! Int
                progress["accountEpoch"] = allocatedEventHasWrongAccountEpoch
                    ? accountEpoch + 1 : accountEpoch
            }
            if allocatedEventHasWrongBirth {
                progress["stagingBirthSeconds"] = String(Int64(
                    responseData["stagingBirthSeconds"] as! String)! + 1)
            }
            emit(progress)
        }
        if command == "startDownload"
            && (hold || requireStagingAcknowledgement || failJobStoreBeforeAllocatedEvent) {
            heldStartRequests[request["jobId"] as! String] = request
            return true
        }
        if command == "acknowledgeDownloadStaging" {
            precondition(requireStagingAcknowledgement)
            let payload = request["payload"] as! [String: Any]
            let persisted = try! JSONSerialization.jsonObject(
                with: Data(contentsOf: jobStoreURL!)
            ) as! [String: Any]
            let jobs = persisted["jobs"] as! [[String: Any]]
            let jobKey = request["jobId"] as! String
            let job = jobs.first { candidate in
                guard let id = candidate["id"] as? String,
                      let attempt = candidate["attempt"] as? Int else { return false }
                return "\(id)-\(attempt)" == jobKey
            }!
            let identity = job["stagingLeaseIdentity"] as! [String: Any]
            precondition(job["stagingPath"] as? String == payload["stagingPath"] as? String)
            precondition(job["stagingManifestId"] as? String == payload["manifestId"] as? String)
            precondition(String(identity["device"] as! UInt64) == payload["stagingDevice"] as? String)
            precondition(String(identity["inode"] as! UInt64) == payload["stagingInode"] as? String)
            precondition(String(identity["birthSeconds"] as! Int64) == payload["stagingBirthSeconds"] as? String)
            precondition(String(identity["birthNanoseconds"] as! Int64) == payload["stagingBirthNanoseconds"] as? String)
            observedPersistedIdentityBeforeAcknowledgement = true
            emit(["v":1,"type":"result","ok":true,"requestId":request["requestId"]!,
                  "accountEpoch":request["accountEpoch"]!,
                  "data":["acknowledged":!rejectStagingAcknowledgementWithIntegrity]])
            if rejectStagingAcknowledgementWithIntegrity {
                try! FileManager.default.removeItem(
                    at: URL(fileURLWithPath: responseData["stagingPath"] as! String)
                )
                finishHeldFailure(
                    jobId: jobKey,
                    code: "integrity",
                    message: "staging acknowledgement timed out"
                )
            } else if let startErrorCode {
                finishHeldFailure(
                    jobId: jobKey,
                    code: startErrorCode,
                    message: startErrorCode == "integrity"
                        ? "staging manifest changed" : "fixture network failure"
                )
            } else if !hold {
                finishHeldSuccess(jobId: jobKey)
            }
            return true
        }
        if command == "startDownload", let startErrorCode {
            emit(["v":1,"type":"result","ok":false,"requestId":request["requestId"]!,
                  "accountEpoch":request["accountEpoch"]!,
                  "error":["code":startErrorCode,"message":startErrorCode == "integrity"
                    ? "staging manifest changed" : "fixture network failure"]])
            return true
        }
        var data = responseData
        data["jobId"] = request["jobId"]
        emit(["v":1,"type":"result","ok":true,"requestId":request["requestId"]!,
              "accountEpoch":request["accountEpoch"]!,"data":command == "startDownload" ? data : [:]])
        return true
    }
    func finishHeldCancellation(jobId: String? = nil) {
        let selected = jobId ?? heldStartRequests.keys.first
        guard let selected, let request = heldStartRequests.removeValue(forKey: selected) else {
            fatalError("missing held start")
        }
        emit(["v":1,"type":"result","ok":false,"requestId":request["requestId"]!,
              "accountEpoch":request["accountEpoch"]!,
              "error":["code":"cancelled","message":"download cancelled"]])
    }
    func finishHeldFailure(jobId: String, code: String, message: String) {
        guard let request = heldStartRequests.removeValue(forKey: jobId) else {
            fatalError("missing held start")
        }
        emit(["v":1,"type":"result","ok":false,"requestId":request["requestId"]!,
              "accountEpoch":request["accountEpoch"]!,
              "error":["code":code,"message":message]])
    }
    func restoreJobStoreAfterAllocationFailure() {
        guard let jobStoreURL, let savedJobStoreURL else { fatalError("missing failed JobStore fixture") }
        try! FileManager.default.removeItem(at: jobStoreURL)
        try! FileManager.default.moveItem(at: savedJobStoreURL, to: jobStoreURL)
        self.savedJobStoreURL = nil
    }
    func finishHeldSuccess(jobId: String? = nil) {
        let selected = jobId ?? heldStartRequests.keys.first
        guard let selected, let request = heldStartRequests.removeValue(forKey: selected) else {
            fatalError("missing held start")
        }
        var data = receiptData(for: request)
        data["jobId"] = request["jobId"]
        if terminalReceiptHasWrongBirth {
            data["stagingBirthNanoseconds"] = String((Int64(
                data["stagingBirthNanoseconds"] as! String)! + 1) % 1_000_000_000)
        }
        emit(["v":1,"type":"result","ok":true,"requestId":request["requestId"]!,
              "accountEpoch":request["accountEpoch"]!,"data":data])
    }
    func closeInput() {}
    func terminate() { isRunning = false }
    func scheduleForcedTermination(after delay: TimeInterval) {}
}
@MainActor final class SceneDaemonClient {
    static let shared = SceneDaemonClient()
    var recordID: String?
    var stopped = false
    var completion: (() -> Void)?
    func hasIntent(for id: String) -> Bool { recordID == id }
    func shutdown(postsLaunchState: Bool = false, completion: (() -> Void)? = nil) {
        stopped = true; self.completion = completion
    }
}
@MainActor final class WallpaperManager { static let shared = WallpaperManager(); func stopCurrentPlayback() {} }
@MainActor final class SteamWorkshopService {
    var currentSteamDownloadAccount: String? { steamAuth.steamId }
    func currentAccountDownloadJob(for itemID: String) -> SteamDownloadJob? {
        guard let job = downloadJobStore.activeJob(forWorkshopItemId: itemID),
              job.accountSteamId == currentSteamDownloadAccount else { return nil }
        return job
    }
    static var detailCacheRootURL = URL(fileURLWithPath: "/private/tmp/mwx-unused-detail-cache")
    static func detailCacheFileURL(id: String) -> URL { detailCacheRootURL.appendingPathComponent(id + ".json") }
    // Product Manager ticket settlement is controlled here; the real service
    // must await its receipt before reclaiming the real version lease/files.
    var prepareSceneDownloadRemoval: ((String, @escaping (Bool) -> Void) -> Void)? = { _, done in
        SceneDaemonClient.shared.stopped = true
        SceneDaemonClient.shared.completion = { done(true) }
    }
    let copyBarrier = SteamDownloadCleanupBarrier()
    let stagingCleanupBarrier = SteamDownloadCleanupBarrier()
    var removingDownloadIDs: Set<String> = []
    var pausedDownloadItemIDs: Set<String> = []
    let steamLibraryVersionLeaseRegistry = SteamWorkshopLibraryVersionLeaseRegistry()
    func referencedLibraryStorageIdentities() -> Set<String> { steamLibraryVersionLeaseRegistry.protectedStorageIdentities() }
    func isRecordCurrentlyPlaying(_ record: SteamWorkshopDownloadRecord) -> Bool { false }
    let steamAuth = Auth()
    let steamServiceClient: SteamServiceClient
    let steamWorkshopQueryClient: SteamWorkshopQueryClient
    let downloadJobStore: SteamDownloadJobStore
    let downloadProgressStore = SteamWorkshopDownloadProgressStore()
    let libraryRootURL: URL; let steamDownloadStagingRootURL: URL
    var steamDownloadLibraryRootURL: URL { (try? SteamWorkshopLibraryTransaction.configuredRoot(libraryRootURL)) ?? libraryRootURL }
    let maximumConcurrentDownloads = 2
    var terminalDownloadCleanupTask: Task<Void, Never>?
    var activeDownloadItemIDs: Set<String> = []
    var activeDownloadJobKeysByItemID: [String: String] = [:]
    var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    var downloadStopByJobKey: [String: SteamWorkshopDownloadStop] = [:]
    var libraryCopyJobKey: String?
    var libraryCopyWaiters: [String: AsyncStream<Void>.Continuation] = [:]
    var statusMessage = ""; var downloadError: String?
    var isAuthenticating = false; var isLoginSheetPresented = false
    enum Phase { case credentials, awaitingGuardCode }; var authPhase = Phase.credentials
    var steamJobItemPayloads: [String: SteamWorkshopPendingDownloadRequest] = [:]
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    var downloads: [SteamWorkshopDownloadRecord] = []
    var selectedDownloadInspectorItem: SteamWorkshopBrowserItem?
    var selectedBrowserItem: SteamWorkshopBrowserItem?
    var selectedDownloadDetailItem: SteamWorkshopBrowserItem?
    var selectedDownloadDetailError: String?
    var isRefreshingSelectedDownloadDetailItem = false
    var detailCancellations = 0
    func cancelSelectedItemDetailRefresh() { detailCancellations += 1 }
    var hasCompletedInstalledLibraryLoad = false
    var installedLibraryScanGeneration = 0
    var cacheDirectoryURL: URL { libraryRootURL.appendingPathComponent("cache", isDirectory: true) }
    var reclamationRequests = 0
    // Web cache is an external leaf here; its real invalidation/publication
    // behavior is covered by test_web_runtime_cache, not this download fixture.
    var retiredWebCacheIDs: [String] = []
    func removeWebRuntimeCaches(for recordID: String) { retiredWebCacheIDs.append(recordID) }
    func scheduleLibraryVersionReclamation() { reclamationRequests += 1 }
    var reloads = 0
    init(base: URL, transport: Transport) {
        Self.detailCacheRootURL = base.appendingPathComponent("details", isDirectory: true)
        try! FileManager.default.createDirectory(at: Self.detailCacheRootURL, withIntermediateDirectories: true)
        steamServiceClient = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in transport })
        steamWorkshopQueryClient = SteamWorkshopQueryClient(client: steamServiceClient)
        downloadJobStore = SteamDownloadJobStore(persistenceURL: base.appendingPathComponent("jobs.json"))
        libraryRootURL = base.appendingPathComponent("library")
        steamDownloadStagingRootURL = base.appendingPathComponent("staging", isDirectory: true)
    }
    func browserItemForDownload(id: String) -> SteamWorkshopBrowserItem? { nil }
    func presentSteamLoginForUserAction(context: String) { statusMessage = "login required" }
    func appendSteamAuthDebugLog(_ message: String) {}
    func upsertTransientRecord(id: String, title: String, status: SteamWorkshopDownloadRecord.Status, accountSteamID: String, sizeText: String) {
        let record = SteamWorkshopDownloadRecord(id: id, title: title, sizeText: sizeText, status: status)
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads[index] = record
        } else {
            downloads.append(record)
        }
    }
    func reloadInstalledItems() { reloads += 1 }
    func installedLibraryScanContext() -> SteamWorkshopInstalledLibraryScanContext {
        .init(libraryRoot: steamDownloadLibraryRootURL)
    }
    nonisolated static func scanBuildInstalledRecord(from snapshot: SteamWorkshopDownloadMetadataSnapshot?,
        legacyDirectory: URL?, fallbackProject: SteamWorkshopProject?, fallbackIdentifier: String,
        managedSnapshots: [String: SteamWorkshopDownloadMetadataSnapshot]?, context: SteamWorkshopInstalledLibraryScanContext,
        knownDirectoryBytes: Int64?) -> SteamWorkshopDownloadRecord? {
        guard let snapshot, let commit = snapshot.commit,
              SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: context.libraryRoot),
              let knownDirectoryBytes else { return nil }
        return .init(id: fallbackIdentifier, title: snapshot.item.title, sizeText: "", status: .ready,
            createdAt: snapshot.firstDownloadedAt, updatedAt: commit.committedAt, sizeBytes: knownDirectoryBytes)
    }
    static func itemByMergingAuthorMetadata(into: SteamWorkshopBrowserItem?, id: String, title: String?,
        author: String, authorProfileURL: URL?, authorWorkshopURL: URL?) -> SteamWorkshopBrowserItem {
        SteamWorkshopBrowserItem(id: id, title: title ?? "test")
    }

    func exercisePause(_ mode: String, transport: Transport) async throws {
        let id = "123456", store = downloadJobStore
        var prepared = 0, restored = 0
        prepareExplicitLibraryRestoration = { _ in
            prepared += 1
            return { restored += 1 }
        }
        transport.hold = true
        if mode == "pause-queued" { libraryCopyJobKey = "busy" }
        downloadWorkshopItem(id: id, pageTitle: "fallback", item: .init(id: id, title: "original"))
        if mode == "pause-queued" {
            precondition(store.jobs.first?.state == .queued)
            libraryCopyJobKey = nil
            processNextQueuedDownloadIfPossible()
        }
        while !transport.observedPersistedIdentityBeforeAcknowledgement { await Task.yield() }
        let original = store.jobs.first!
        for attempt in 1...2 {
            let key = activeDownloadJobKeysByItemID[id]!
            pauseDownload(itemID: id)
            resumeDownload(itemID: id) // Too early: still waiting for the original transfer to stop.
            while !transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }) { await Task.yield() }
            transport.finishHeldCancellation(jobId: key)
            while !activeDownloadTasks.isEmpty { await Task.yield() }
            let held = store.job(id: original.id)!
            precondition(held.state == .queued && held.attempt == attempt && held.stagingLeaseIdentity == original.stagingLeaseIdentity)
            precondition(isDownloadPaused(itemID: id) && prepared == 1 && restored == 0)
            if mode == "pause-cancel-write-failure" {
                let url = transport.jobStoreURL!, backup = url.appendingPathExtension("backup")
                try FileManager.default.moveItem(at: url, to: backup)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                cancelDownloadImmediately(itemID: id, showFeedback: false)
                precondition(!store.lastSaveSucceeded)
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: backup, to: url)
                processNextQueuedDownloadIfPossible()
                precondition(isDownloadPaused(itemID: id) && activeDownloadTasks.isEmpty && store.job(id: original.id) == held,
                             "a failed cancellation must not resume the paused transfer")
                precondition(downloadError != nil && FileManager.default.fileExists(atPath: held.stagingPath!))
                cancelDownloadImmediately(itemID: id, showFeedback: false)
                while terminalDownloadCleanupTask != nil { await Task.yield() }
                precondition(store.job(id: original.id)?.state == .cancelled && !isDownloadPaused(itemID: id))
                precondition(!FileManager.default.fileExists(atPath: held.stagingPath!) && restored == 0 && steamJobItemPayloads.isEmpty)
                return
            }
            transport.observedPersistedIdentityBeforeAcknowledgement = false
            resumeDownload(itemID: id)
            while !transport.observedPersistedIdentityBeforeAcknowledgement { await Task.yield() }
        }
        transport.finishHeldSuccess()
        while !activeDownloadTasks.isEmpty { await Task.yield() }
        let url = downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json")
        let published = try JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: Data(contentsOf: url))
        precondition(store.job(id: original.id)?.state == .completed && steamJobItemPayloads.isEmpty)
        precondition(prepared == 1 && restored == 1 && published.item.title == "original",
                     "pause/resume must keep the original request and only restore once, after publication")
    }
}
@main struct Harness {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let mode = CommandLine.arguments[2]
        let transport = Transport()
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("receipt.json"))) as! [String: Any]
        transport.receipt = fixture["data"] as! [String: Any]
        let stagingRoot = base.appendingPathComponent("staging", isDirectory: true)
        let firstIdentity = try SteamWorkshopLibraryTransaction.stagingLeaseIdentity(
            stagingURL: URL(fileURLWithPath: transport.receipt["stagingPath"] as! String), stagingRoot: stagingRoot)
        transport.receipt["stagingDevice"] = String(firstIdentity.device); transport.receipt["stagingInode"] = String(firstIdentity.inode); transport.receipt["stagingBirthSeconds"] = String(firstIdentity.birthSeconds!); transport.receipt["stagingBirthNanoseconds"] = String(firstIdentity.birthNanoseconds!)
        let secondURL = URL(fileURLWithPath: transport.receipt["secondStagingPath"] as! String)
        if FileManager.default.fileExists(atPath: secondURL.path) {
            let secondIdentity = try SteamWorkshopLibraryTransaction.stagingLeaseIdentity(stagingURL: secondURL, stagingRoot: stagingRoot)
            transport.receipt["secondStagingDevice"] = String(secondIdentity.device); transport.receipt["secondStagingInode"] = String(secondIdentity.inode); transport.receipt["secondStagingBirthSeconds"] = String(secondIdentity.birthSeconds!); transport.receipt["secondStagingBirthNanoseconds"] = String(secondIdentity.birthNanoseconds!)
        }
        transport.jobStoreURL = base.appendingPathComponent("jobs.json")
        let rejectedJobStoreTarget = base.appendingPathComponent("missing-jobstore-target.json")
        if mode == "corrupt-current-jobstore" { try FileManager.default.createSymbolicLink(at: transport.jobStoreURL!, withDestinationURL: rejectedJobStoreTarget) }
        if mode == "missing-staging-ack-capability" { transport.advertisedStagingAcknowledgementCapability = nil }
        if mode == "old-staging-ack-capability" { transport.advertisedStagingAcknowledgementCapability = "download-staging-ack-v1" }
        if mode == "missing-cdn-capability" { transport.advertisesCdnDownloadCapability = false }
        if mode == "cdn-forbidden" {
            transport.preAllocationFailure = "下载清单失败（HTTP 403，节点 a.example，已尝试 2 次）。Steam 内容节点拒绝访问；请检查账号授权及代理设置后重试。"
        }
        transport.requireStagingAcknowledgement = mode != "missing-staging-ack-capability" && mode != "old-staging-ack-capability"
        transport.failJobStoreBeforeAllocatedEvent = mode == "staging-save-failure"; transport.rejectStagingAcknowledgementWithIntegrity = mode == "staging-ack-timeout"
        transport.allocatedEventHasWrongAccountEpoch = mode == "allocated-wrong-account-epoch"; transport.allocatedEventOmitsAccountEpoch = mode == "allocated-missing-account-epoch"
        transport.allocatedEventHasWrongBirth = mode == "allocated-wrong-birth"; transport.terminalReceiptHasWrongBirth = mode == "terminal-wrong-birth"
        transport.hold = mode.hasPrefix("copy-") || mode.hasPrefix("late-cleanup-") || mode.hasPrefix("ready-update-delete") || ["cancel", "switch", "concurrent-cancel", "concurrent-success",
            "prebind-replacement", "allocated-wrong-account-epoch",
            "allocated-missing-account-epoch", "allocated-wrong-birth"].contains(mode)
        transport.replaceStagingBeforeProgress = mode == "prebind-replacement"
        transport.startErrorCode = ["network-failure", "missing-resume-fresh", "busy-retry", "abandon"].contains(mode) ? "network" : mode == "manifest-mismatch" ? "integrity" : mode == "disk-full" ? "diskFull" : nil
        let service = SteamWorkshopService(base: base, transport: transport)
        if mode.hasPrefix("pause-") {
            try await service.exercisePause(mode, transport: transport)
            await service.steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode.hasPrefix("ready-update-delete") || mode == "opaque-source-delete" { service.hasCompletedInstalledLibraryLoad = true }
        if try await service.runOpaqueDeletionFixtureIfNeeded(mode: mode) { return }
        if try await service.runReadyUpdateDeletionFixtureIfNeeded(mode: mode, transport: transport) { return }
        if try await service.runLateCleanupFixtureIfNeeded(mode: mode, transport: transport) { return }
        if try await service.runUnsavedCancellationFixtureIfNeeded(mode: mode, transport: transport) { return }
        if mode == "current-only-metadata" {
            for version in [1, 2] {
                let id = "12345\(version)", generation = "11111111-1111-4111-8111-111111111111"
                let content = service.steamDownloadLibraryRootURL.appendingPathComponent(
                    version == 1 ? ".mywallpaperx-steam-versions/\(generation)/content" : "Web/\(id)-\(generation)", isDirectory: true)
                try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
                let sentinel = content.appendingPathComponent("index.html")
                try Data("old unimported content".utf8).write(to: sentinel)
                var snapshot = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: Date(), item: .init(id: id, title: "Old"),
                    sourceVideoRelativePath: nil, previewRelativePath: nil, exportedVideoURL: nil, legacyFolderURL: content)
                snapshot.commit = SteamWorkshopLibraryCommit(version: version, workshopId: id, jobId: "old", attempt: 1,
                    directoryName: version == 1 ? generation : id + "-" + generation, manifestId: "1",
                    contentDigest: String(repeating: "a", count: 64), contentType: "web", entryPath: "index.html", committedAt: Date())
                let bytes = try JSONEncoder().encode(snapshot)
                try SteamWorkshopLibraryTransaction.publish(metadata: bytes, itemID: id, libraryRoot: service.steamDownloadLibraryRootURL)
                let loaded = try service.loadManagedDownloadSnapshots(requireComplete: true, matchingItemID: id)
                precondition(loaded.isEmpty,
                    "old published metadata must not become current ready intent")
                let stored = try Data(contentsOf: service.downloadMetadataIndexDirectoryURL().appendingPathComponent(id + ".json"))
                let contentBytes = try Data(contentsOf: sentinel)
                precondition(stored == bytes && contentBytes == Data("old unimported content".utf8))
            }
            let invalidPointer = service.downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json")
            let invalidBytes = try Data(contentsOf: invalidPointer)
            precondition(invalidBytes == Data("OLD READY POINTER".utf8))
            var rejectedIncompleteIndex = false
            do {
                _ = try service.loadManagedDownloadSnapshots(requireComplete: true)
            } catch let failure as SteamWorkshopLibraryTransaction.Failure where failure.message == "The download index is incomplete, so version reclamation is paused." {
                rejectedIncompleteIndex = true
            }
            let retainedInvalidBytes = try Data(contentsOf: invalidPointer)
            precondition(rejectedIncompleteIndex && retainedInvalidBytes == invalidBytes)
            precondition(service.libraryCopyJobKey == nil && service.reloads == 0)
            await service.steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        var expectedFirstDownload: Date?
        if mode.hasPrefix("preserve-") {
            let first = Date(timeIntervalSince1970: 100)
            let legacyVideo = mode.contains("legacy-video") || mode.contains("local-video")
            let oldContent = service.steamDownloadLibraryRootURL.appendingPathComponent(legacyVideo ? "Video/renamed-wallpaper.mp4" : "Web/123456", isDirectory: !legacyVideo)
            try FileManager.default.createDirectory(at: legacyVideo ? oldContent.deletingLastPathComponent() : oldContent,
                withIntermediateDirectories: true)
            if legacyVideo {
                try Data([1, 2, 3]).write(to: oldContent)
                SteamReadyUpdateDeletionFixtureState.contentType = .video
                SteamReadyUpdateDeletionFixtureState.videoURL = oldContent
                SteamReadyUpdateDeletionFixtureState.legacyFolderURL = oldContent.deletingLastPathComponent()
                if mode.contains("symlink") {
                    let aliasRoot = base.appendingPathComponent("library-alias", isDirectory: true)
                    try FileManager.default.createSymbolicLink(at: aliasRoot, withDestinationURL: service.steamDownloadLibraryRootURL)
                    SteamReadyUpdateDeletionFixtureState.legacyFolderURL = aliasRoot.appendingPathComponent("Video")
                    SteamReadyUpdateDeletionFixtureState.videoURL = aliasRoot.appendingPathComponent("Video/renamed-wallpaper.mp4")
                }
                if !mode.contains("cold") {
                    service.downloads = [.init(id: "123456", title: "old", sizeText: "3 B", status: .ready)]
                }
            }
            var old = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: Date(), item: .init(id: "123456", title: "old"),
                sourceVideoRelativePath: nil, previewRelativePath: nil,
                exportedVideoURL: legacyVideo ? oldContent : nil, legacyFolderURL: legacyVideo ? nil : oldContent)
            old.firstDownloadedAt = first
            if mode == "preserve-managed-date" {
                for name in ["project.json", "index.html"] {
                    try Data(contentsOf: URL(fileURLWithPath: transport.receipt["stagingPath"] as! String).appendingPathComponent(name))
                        .write(to: oldContent.appendingPathComponent(name))
                }
                let oldCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: "123456", jobId: "old-ready",
                    attempt: 1, directoryName: "123456", manifestId: "123", contentDigest: transport.receipt["contentDigest"] as! String,
                    contentType: "web", entryPath: "index.html", committedAt: first, generation: "11111111-1111-4111-8111-111111111111")
                old.commit = oldCommit; old.firstDownloadedAt = nil
                try JSONEncoder().encode(oldCommit).write(to: oldContent.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
            }
            if mode.contains("local-video") {
                expectedFirstDownload = SteamWorkshopService.localCreationDate(at: oldContent)
            } else {
                let oldMetadata = legacyVideo ? service.downloadMetadataFileURL(forVideoURL: oldContent) : base.appendingPathComponent("library/.mywallpaperx-steam-metadata/123456.json")
                try JSONEncoder().encode(old).write(to: oldMetadata)
                expectedFirstDownload = first
            }
            if mode == "preserve-managed-date" {
                let loaded = try service.loadManagedDownloadSnapshots(requireComplete: true)["123456"]
                precondition(loaded?.commit == old.commit && loaded?.commit?.version == 3,
                    "the regression must start from a valid published managed v3 version")
            }
        }
        var sawSaving = false
        var readyAtProgressClear: SteamWorkshopDownloadRecord?
        var scansAtProgressClear: Int?
        service.downloadProgressStore.addObserver(for: "123456") { [weak service] snapshot in
            if snapshot?.phase == .saving { sawSaving = true }
            if snapshot == nil, sawSaving, scansAtProgressClear == nil {
                readyAtProgressClear = service?.latestDownloadRecord(for: "123456")
                scansAtProgressClear = service?.reloads
            }
        }
        if mode == "published-account-switch" {
            service.prepareExplicitLibraryRestoration = { [weak service] _ in
                {
                    guard let service else { return }
                    precondition(service.downloadJobStore.jobs.last?.state == .completed,
                        "the durable publication must complete before another account can cancel it")
                    precondition(!service.canRequestDownload(id: "123456"),
                        "a newly committed job must finish its saving handoff before accepting a replacement")
                    service.cancelDownloadImmediately(showFeedback: false)
                    for id in service.downloadJobStore.cancelAll() { service.removeTransientRecord(id: id) }
                    service.steamServiceClient.accountEpoch += 1
                    service.steamAuth.steamId = "76561198000000001"
                    service.installedLibraryScanGeneration += 1
                    service.statusMessage = "signed out"
                }
            }
        }
        service.downloadWorkshopItem(id: "123456", pageTitle: "test")
        if mode == "corrupt-current-jobstore" {
            let preservedJobStoreLink = try FileManager.default.destinationOfSymbolicLink(atPath: transport.jobStoreURL!.path)
            let storeSiblings = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            precondition(!service.downloadJobStore.lastSaveSucceeded && service.downloadJobStore.jobs.isEmpty
                && service.activeDownloadTasks.isEmpty && service.statusMessage == "The download task couldn’t be saved, so the download didn’t start.")
            precondition(!transport.commands.contains { $0["command"] as? String == "startDownload" })
            precondition(preservedJobStoreLink == rejectedJobStoreTarget.path && !FileManager.default.fileExists(atPath: rejectedJobStoreTarget.path)
                && !storeSiblings.contains { $0.lastPathComponent.hasPrefix("jobs.corrupted-") })
            await service.steamServiceClient.stop(shutdownTimeout: 0); print("EXECUTION PASS: \(mode)"); return
        }
        if mode == "missing-staging-ack-capability" || mode == "old-staging-ack-capability" || mode == "missing-cdn-capability" {
            for _ in 0..<100_000 where !service.activeDownloadTasks.isEmpty { await Task.yield() }
            precondition(service.activeDownloadTasks.isEmpty)
            precondition(!transport.commands.contains { $0["command"] as? String == "startDownload" },
                "a helper without the mandatory staging ack capability must never start a download")
            precondition(service.downloadJobStore.jobs.last?.state == .failed)
            let marker = base.appendingPathComponent("library/.mywallpaperx-steam-metadata/123456.json")
            let oldMarker = try String(contentsOf: marker, encoding: .utf8)
            precondition(oldMarker == "OLD READY POINTER")
            await service.steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        while !transport.commands.contains(where: { $0["command"] as? String == "startDownload" }) {
            precondition(!service.activeDownloadTasks.isEmpty, service.downloadError ?? service.statusMessage)
            await Task.yield()
        }
        let key = transport.commands.first! ["jobId"] as! String
        if mode == "staging-ack" {
            var observedAcknowledgement = false
            for _ in 0..<100_000 {
                if transport.commands.contains(where: {
                    $0["command"] as? String == "acknowledgeDownloadStaging"
                        && $0["jobId"] as? String == key
                }) {
                    observedAcknowledgement = true
                    break
                }
                await Task.yield()
            }
            precondition(observedAcknowledgement,
                "helper start advanced without a durable staging acknowledgement")
        }
        if mode == "staging-save-failure" {
            var observedCancellation = false
            for _ in 0..<100_000 {
                if transport.commands.contains(where: {
                    $0["command"] as? String == "cancelDownload"
                        && $0["jobId"] as? String == key
                }) {
                    observedCancellation = true
                    break
                }
                await Task.yield()
            }
            precondition(observedCancellation,
                "failed staging persistence did not cancel the helper start")
            precondition(!transport.commands.contains(where: {
                $0["command"] as? String == "acknowledgeDownloadStaging"
            }), "failed staging persistence must never release helper writes")
            transport.restoreJobStoreAfterAllocationFailure()
            try FileManager.default.removeItem(
                at: URL(fileURLWithPath: transport.receipt["stagingPath"] as! String)
            )
            transport.finishHeldCancellation(jobId: key)
        }
        if ["allocated-wrong-account-epoch", "allocated-missing-account-epoch", "allocated-wrong-birth"].contains(mode) {
            while !transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }) { await Task.yield() }
            precondition(!transport.commands.contains {
                $0["command"] as? String == "acknowledgeDownloadStaging"
            }, "an unscoped or physically mismatched allocated event must never release helper writes")
            precondition(service.downloadJobStore.job(id: key.split(separator: "-").dropLast().joined(separator: "-"))?.stagingPath == nil)
            transport.finishHeldCancellation(jobId: key)
        }
        if mode.hasPrefix("copy-") {
            let first = service.downloadJobStore.activeJob(forWorkshopItemId: "123456")!
            service.copyBarrier.heldJobID = first.id
            service.downloadWorkshopItem(id: "654321", pageTitle: "second")
            let second = service.downloadJobStore.activeJob(forWorkshopItemId: "654321")!
            let secondKey = "\(second.id)-\(second.attempt)"
            while transport.commands.filter({ $0["command"] as? String == "acknowledgeDownloadStaging" }).count < 2 {
                await Task.yield()
            }
            transport.finishHeldSuccess(jobId: key)
            while service.copyBarrier.enteredJob == nil { await Task.yield() }
            transport.finishHeldSuccess(jobId: secondKey)
            while service.libraryCopyWaiters[secondKey] == nil { await Task.yield() }
            precondition(service.downloadJobStore.job(id: second.id)?.state == .staged)
            service.downloadWorkshopItem(id: "654321", pageTitle: "duplicate")
            precondition(service.activeDownloadTasks.count == 2 && service.downloadJobStore.jobs.count == 2)
            precondition(service.libraryCopyJobKey == key)
            switch mode {
            case "copy-handoff":
                service.downloadWorkshopItem(id: "789123", pageTitle: "third")
                precondition(service.activeDownloadTasks.count == 2
                    && service.downloadJobStore.activeJob(forWorkshopItemId: "789123")?.state == .queued)
                service.cancelDownload(itemID: "789123")
            case "copy-owner-cancel": service.cancelDownload(itemID: "123456")
            case "copy-owner-error":
                let stage = URL(fileURLWithPath: transport.receipt["stagingPath"] as! String)
                try Data("wrong".utf8).write(to: stage.appendingPathComponent("index.html"))
            case "copy-waiter-cancel":
                service.cancelDownload(itemID: "654321")
                while service.activeDownloadTasks[secondKey] != nil { await Task.yield() }
                precondition(service.libraryCopyJobKey == key && service.libraryCopyWaiters.isEmpty)
            case "copy-epoch":
                service.steamServiceClient.accountEpoch += 1
                service.steamAuth.steamId = "76561198000000001"
            default: break
            }
            service.copyBarrier.release()
            while !service.activeDownloadTasks.isEmpty { await Task.yield() }
            precondition(service.libraryCopyJobKey == nil && service.libraryCopyWaiters.isEmpty)
            let firstState: SteamDownloadJobState = mode == "copy-owner-error" ? .failed
                : (mode == "copy-owner-cancel" || mode == "copy-epoch") ? .cancelled : .completed
            let secondState: SteamDownloadJobState = (mode == "copy-waiter-cancel" || mode == "copy-epoch") ? .cancelled : .completed
            precondition(service.downloadJobStore.job(id: first.id)?.state == firstState)
            precondition(service.downloadJobStore.job(id: second.id)?.state == secondState)
            for (id, state, old) in [("123456", firstState, "OLD READY POINTER"), ("654321", secondState, "OLD SECOND READY POINTER")] {
                let data = try Data(contentsOf: service.downloadMetadataIndexDirectoryURL().appendingPathComponent(id + ".json"))
                if state == .completed {
                    let snapshot = try JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data)
                    precondition(snapshot.commit?.workshopId == id)
                } else {
                    precondition(data == Data(old.utf8))
                }
            }
            if mode == "copy-owner-error" {
                try Data("hello".utf8).write(to: URL(fileURLWithPath: transport.receipt["stagingPath"] as! String)
                    .appendingPathComponent("index.html"))
                transport.hold = false
                service.downloadWorkshopItem(id: "123456", pageTitle: "retry")
                while !service.activeDownloadTasks.isEmpty { await Task.yield() }
                let retry = service.downloadJobStore.job(id: first.id)!
                precondition(retry.attempt == first.attempt + 1 && retry.state == .completed)
                precondition(service.libraryCopyJobKey == nil && service.libraryCopyWaiters.isEmpty)
            }
            await service.steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode == "concurrent-cancel" {
            service.downloadWorkshopItem(id: "654321", pageTitle: "second")
            while transport.commands.filter({ $0["command"] as? String == "startDownload" }).count < 2 {
                await Task.yield()
            }
            let starts = transport.commands.filter { $0["command"] as? String == "startDownload" }
            let second = starts.first {
                ($0["payload"] as? [String: Any])?["workshopId"] as? String == "654321"
            }!
            let secondKey = second["jobId"] as! String
            precondition(service.activeDownloadTasks.count == 2 && service.activeDownloadItemIDs == ["123456", "654321"])
            service.cancelDownload(itemID: "123456")
            while !transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }) { await Task.yield() }
            transport.finishHeldCancellation(jobId: key)
            while service.activeDownloadTasks[key] != nil { await Task.yield() }
            precondition(service.activeDownloadTasks[secondKey] != nil
                && service.downloadJobStore.activeJob(forWorkshopItemId: "654321")?.state == .running,
                "cancelling A must not retire B")
            transport.finishHeldSuccess(jobId: secondKey)
        }
        if mode == "concurrent-success" {
            service.downloadWorkshopItem(id: "654321", pageTitle: "second")
            while transport.commands.filter({ $0["command"] as? String == "startDownload" }).count < 2 {
                await Task.yield()
            }
            let starts = transport.commands.filter { $0["command"] as? String == "startDownload" }
            let second = starts.first {
                ($0["payload"] as? [String: Any])?["workshopId"] as? String == "654321"
            }!
            transport.finishHeldSuccess(jobId: key)
            transport.finishHeldSuccess(jobId: second["jobId"] as? String)
        }
        if mode == "cancel" {
            service.cancelDownload(itemID: "123456")
            while !transport.commands.contains(where: { $0["command"] as? String == "cancelDownload" }) {
                await Task.yield()
            }
            precondition(!service.activeDownloadTasks.isEmpty, "local queue advanced before helper drain")
            transport.finishHeldCancellation()
        }
        if mode == "switch" {
            service.steamServiceClient.accountEpoch += 1
            service.steamAuth.steamId = "76561198000000001"
            precondition(!service.activeDownloadTasks.isEmpty, "epoch change dropped the physical-drain waiter")
            transport.finishHeldSuccess()
        }
        if mode == "prebind-replacement" {
            while !transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }) { await Task.yield() }
            transport.finishHeldCancellation(jobId: key)
        }
        while !service.activeDownloadTasks.isEmpty { await Task.yield() }
        let marker = base.appendingPathComponent("library/.mywallpaperx-steam-metadata/123456.json")
        if mode == "concurrent-cancel" {
            let oldMarker = try String(contentsOf: marker, encoding: .utf8)
            precondition(oldMarker == "OLD READY POINTER")
            let secondMarker = base.appendingPathComponent("library/.mywallpaperx-steam-metadata/654321.json")
            let secondResult = try JSONDecoder().decode(
                SteamWorkshopDownloadMetadataSnapshot.self,
                from: Data(contentsOf: secondMarker)
            )
            precondition(secondResult.commit?.workshopId == "654321")
            precondition(service.downloadJobStore.jobs.first { $0.workshopItemId == "123456" }?.state == .cancelled)
            precondition(service.downloadJobStore.jobs.first { $0.workshopItemId == "654321" }?.state == .completed)
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String))
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["secondStagingPath"] as! String))
        } else if mode == "concurrent-success" {
            let firstResult = try JSONDecoder().decode(
                SteamWorkshopDownloadMetadataSnapshot.self,
                from: Data(contentsOf: marker)
            )
            let secondMarker = base.appendingPathComponent("library/.mywallpaperx-steam-metadata/654321.json")
            let secondResult = try JSONDecoder().decode(
                SteamWorkshopDownloadMetadataSnapshot.self,
                from: Data(contentsOf: secondMarker)
            )
            precondition(firstResult.commit?.workshopId == "123456"
                && secondResult.commit?.workshopId == "654321")
            precondition(service.downloadJobStore.jobs.allSatisfy { $0.state == .completed })
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String))
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["secondStagingPath"] as! String))
        } else if mode == "success" || mode == "staging-ack" || mode == "published-account-switch" || mode.hasPrefix("preserve-") {
            precondition(service.downloadError == nil, service.downloadError ?? service.statusMessage)
            let result = try JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: Data(contentsOf: marker))
            precondition(result.commit?.jobId == key && result.commit?.attempt == 1)
            if let expectedFirstDownload {
                precondition(result.firstDownloadedAt == expectedFirstDownload, "updating must retain the existing first-download date: expected \(expectedFirstDownload), got \(String(describing: result.firstDownloadedAt))")
            }
            precondition(service.downloadJobStore.jobs.last?.state == .completed && service.reloads == 1)
            if mode == "published-account-switch" {
                precondition(service.statusMessage == "signed out", "completed content must not post feedback into a new account")
            }
            precondition(readyAtProgressClear?.status == .ready && scansAtProgressClear == 0,
                "the published row must reach the card before progress is cleared or the whole library refresh starts")
            let installedMarker = result.legacyFolderURL!.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName)
            let downloadedBytes = Int64(String(describing: transport.receipt["verifiedBytes"]!))!
            precondition(readyAtProgressClear?.sizeBytes == downloadedBytes + SteamWorkshopService.localFileSizeBytes(at: installedMarker)!)
            precondition(transport.commands.filter { $0["command"] as? String == "startDownload" }.count == 1)
            if mode == "staging-ack" {
                precondition(transport.observedPersistedIdentityBeforeAcknowledgement)
                precondition(transport.commands.filter {
                    $0["command"] as? String == "acknowledgeDownloadStaging"
                }.count == 1)
            }
            let corrupt = marker.deletingLastPathComponent().appendingPathComponent("654321.json")
            try Data("broken-json".utf8).write(to: corrupt)
            precondition(service.managedDownloadSnapshots().keys.sorted() == ["123456"])
            do {
                _ = try service.loadManagedDownloadSnapshots(requireComplete: true)
                fatalError("corrupt metadata must prevent GC, while display retains valid entries")
            } catch {}
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String),
                "successful publication must retire its exact staging lease")
        } else if !["network-failure", "missing-resume-fresh", "busy-retry", "abandon", "publish-failure", "disk-full"].contains(mode) {
            let oldMarker = try String(contentsOf: marker, encoding: .utf8)
            precondition(oldMarker == "OLD READY POINTER")
            precondition(service.downloadJobStore.jobs.last?.state != .completed)
            if mode == "cdn-forbidden" {
                let job = service.downloadJobStore.jobs.last!
                precondition(job.state == .failed && job.stagingPath == nil)
                precondition(job.failureMessage == "Steam denied access. Sign in again and retry." && service.downloadError == job.failureMessage, "CDN access denial must surface the localized account fix")
                guard case let .failed(message)? = service.downloads.first?.status else { fatalError("missing failed card") }
                precondition(message == job.failureMessage)
                let reloaded = SteamDownloadJobStore(persistenceURL: base.appendingPathComponent("jobs.json"))
                precondition(reloaded.history.first?.failureMessage == job.failureMessage)
                precondition(!transport.commands.contains { $0["command"] as? String == "acknowledgeDownloadStaging" })
            }
            if mode == "cancel" {
                while !transport.commands.contains(where: { $0["command"] as? String == "cancelDownload" }) { await Task.yield() }
                precondition(transport.commands.contains { $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key })
                precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String),
                    "physical cancellation terminal must retire its exact staging lease")
            }
            if mode == "manifest-mismatch" {
                guard let failure = service.downloadJobStore.jobs.last else { fatalError("missing failed job") }
                precondition(failure.state == .failed && failure.stagingPath == nil
                    && failure.stagingManifestId == nil,
                    "manifest mismatch must invalidate recovery identity")
                precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String),
                    "manifest mismatch must retire its exact staging lease")
            }
            if mode == "staging-save-failure" {
                precondition(service.downloadJobStore.jobs.last?.state == .failed
                    && service.downloadJobStore.jobs.last?.stagingPath == nil
                    && service.downloadJobStore.jobs.last?.failureMessage?.isEmpty == false,
                    "persistence failure must remain visible without adopting helper storage")
                precondition(!FileManager.default.fileExists(
                    atPath: transport.receipt["stagingPath"] as! String
                ), "unacknowledged helper lease must be retired without App ownership")
            }
            if mode == "staging-ack-timeout" {
                precondition(service.downloadJobStore.jobs.last?.state == .failed
                    && service.downloadJobStore.jobs.last?.stagingPath == nil
                    && service.downloadJobStore.jobs.last?.stagingLeaseIdentity == nil,
                    "ack timeout must invalidate the helper-deleted recovery lease")
            }
            if mode == "allocated-wrong-account-epoch" || mode == "allocated-missing-account-epoch"
                || mode == "allocated-wrong-birth" {
                precondition(service.downloadJobStore.jobs.last?.state == .failed
                    && service.downloadJobStore.jobs.last?.stagingPath == nil,
                    "unscoped allocated events must not bind durable storage: \(String(describing: service.downloadJobStore.jobs.last))")
            }
            if mode == "terminal-wrong-birth" {
                precondition(service.downloadJobStore.jobs.last?.state == .failed
                    && service.downloadJobStore.jobs.last?.stagingLeaseIdentity?.isComplete == true,
                    "terminal birth mismatch must fail without replacing the allocated identity")
                precondition(FileManager.default.fileExists(
                    atPath: transport.receipt["stagingPath"] as! String
                ), "terminal mismatch must retain attributable staging for explicit recovery")
            }
            if mode == "prebind-replacement" {
                let replacement = URL(
                    fileURLWithPath: transport.receipt["stagingPath"] as! String,
                    isDirectory: true
                )
                precondition(service.downloadJobStore.jobs.last?.stagingPath == nil,
                    "a mismatched first progress event must not bind a lexical staging name")
                let replacementSentinel = try String(
                    contentsOf: replacement.appendingPathComponent("sentinel"),
                    encoding: .utf8
                )
                precondition(replacementSentinel == "replacement",
                    "rejected replacement must never be path-cleaned")
                precondition(FileManager.default.fileExists(
                    atPath: base.appendingPathComponent("original-prebind").path
                ), "the original helper lease remains separately attributable")
            }
        } else if ["network-failure", "missing-resume-fresh", "busy-retry", "abandon", "publish-failure"].contains(mode) {
            let oldMarker = try String(contentsOf: marker, encoding: .utf8)
            precondition(oldMarker == "OLD READY POINTER")
            guard let failure = service.downloadJobStore.jobs.last else { fatalError("missing failed job") }
            precondition(failure.state == .failed && failure.attempt == 1 && failure.stagingPath != nil)
            guard case let .failed(message)? = service.downloads.first?.status else {
                fatalError("missing failed card")
            }
            precondition(!message.isEmpty && message == failure.failureMessage)
            let reloaded = SteamDownloadJobStore(persistenceURL: base.appendingPathComponent("jobs.json"))
            precondition(reloaded.failedJob(
                forWorkshopItemId: "123456", accountSteamId: "76561198000000000")?.id == failure.id)
            if mode == "abandon" {
                let sibling = service.steamDownloadStagingRootURL.appendingPathComponent("keep.txt")
                try Data("keep".utf8).write(to: sibling)
                service.discardFailedDownload(jobID: failure.id)
                await service.terminalDownloadCleanupTask?.value
                precondition(!FileManager.default.fileExists(atPath: failure.stagingPath!))
                precondition(FileManager.default.fileExists(atPath: sibling.path))
                let after = SteamDownloadJobStore(persistenceURL: base.appendingPathComponent("jobs.json"))
                precondition(after.failedJob(forWorkshopItemId: "123456", accountSteamId: failure.accountSteamId) == nil)
                precondition(service.downloads.isEmpty)
                await service.steamServiceClient.stop(shutdownTimeout: 0)
                print("EXECUTION PASS: \(mode)")
                return
            }
            if mode == "publish-failure" {
                precondition(FileManager.default.fileExists(atPath: failure.stagingPath!))
                let index = marker.deletingLastPathComponent()
                try FileManager.default.removeItem(at: index) // fixture symlink only
                try FileManager.default.moveItem(at: base.appendingPathComponent("outside-index"), to: index)
            }
            if mode == "missing-resume-fresh" {
                try FileManager.default.removeItem(atPath: failure.stagingPath!)
                transport.receipt["stagingPath"] = transport.receipt["secondStagingPath"]
                transport.receipt["stagingDevice"] = transport.receipt["secondStagingDevice"]; transport.receipt["stagingInode"] = transport.receipt["secondStagingInode"]
                transport.receipt["stagingBirthSeconds"] = transport.receipt["secondStagingBirthSeconds"]; transport.receipt["stagingBirthNanoseconds"] = transport.receipt["secondStagingBirthNanoseconds"]
            }
            transport.startErrorCode = nil
            if mode == "busy-retry" {
                service.libraryCopyJobKey = "fixture-other"
                service.downloadWorkshopItem(id: "123456", pageTitle: "test")
                let queued = service.downloadJobStore.job(id: failure.id)!
                precondition(queued.state == .queued && queued.attempt == 1 && queued.stagingPath == failure.stagingPath)
                precondition(service.downloadJobStore.jobs.count == 1
                    && transport.commands.filter { $0["command"] as? String == "startDownload" }.count == 1)
                service.libraryCopyJobKey = nil
            }
            service.downloadWorkshopItem(id: "123456", pageTitle: "test")
            while !service.activeDownloadTasks.isEmpty { await Task.yield() }
            let starts = transport.commands.filter { $0["command"] as? String == "startDownload" }
            precondition(starts.count == 2 && starts.last?["jobId"] as? String == failure.id + "-2",
                "explicit retry must keep logical job identity and increment attempt")
            let retryPayload = starts.last?["payload"] as? [String: Any]
            if mode == "missing-resume-fresh" {
                precondition(retryPayload?["resumeStagingPath"] == nil
                    && retryPayload?["resumeManifestId"] == nil
                    && retryPayload?["resumeStagingDevice"] == nil
                    && retryPayload?["resumeStagingInode"] == nil
                    && retryPayload?["resumeStagingBirthSeconds"] == nil
                    && retryPayload?["resumeStagingBirthNanoseconds"] == nil,
                    "a missing persisted lease must restart fresh on the same explicit retry")
            } else {
                precondition(retryPayload?["resumeStagingPath"] as? String == failure.stagingPath
                    && retryPayload?["resumeManifestId"] as? String == failure.stagingManifestId
                    && retryPayload?["resumeStagingDevice"] as? String
                        == failure.stagingLeaseIdentity.map { String($0.device) }
                    && retryPayload?["resumeStagingInode"] as? String
                        == failure.stagingLeaseIdentity.map { String($0.inode) }
                    && retryPayload?["resumeStagingBirthSeconds"] as? String
                        == failure.stagingLeaseIdentity?.birthSeconds.map(String.init)
                    && retryPayload?["resumeStagingBirthNanoseconds"] as? String
                        == failure.stagingLeaseIdentity?.birthNanoseconds.map(String.init),
                    "explicit retry must send the complete descriptor-bound staging identity")
            }
            precondition(service.downloadJobStore.jobs.last?.state == .completed)
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String))
        } else {
            let oldMarker = try String(contentsOf: marker, encoding: .utf8)
            precondition(oldMarker == "OLD READY POINTER")
            guard let failure = service.downloadJobStore.jobs.last else { fatalError("missing failed job") }
            precondition(failure.state == .failed && failure.stagingPath != nil
                && failure.stagingManifestId == "123",
                "disk-full must retain manifest-bound staging for explicit retry")
            guard case let .failed(message)? = service.downloads.first?.status else {
                fatalError("missing disk-full card")
            }
            precondition(message.contains("Not enough disk space") && message.contains("try again"))
            precondition(FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String))
        }
        await service.steamServiceClient.stop(shutdownTimeout: 0)
        print("EXECUTION PASS: \(mode)")
    }
}
