import Foundation

nonisolated enum SteamWorkshopPreviewRequestPriority: Sendable {
    case userInitiated
    case visible
    case prefetch
}

nonisolated final class SteamWorkshopPreviewLoadCancellation: ThumbnailCacheLoadCancellation, @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    private var cancellationHandler: (@Sendable () -> Void)?

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }

    func cancel() {
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }
        isCancelled = true
        let handler = cancellationHandler
        cancellationHandler = nil
        lock.unlock()
        handler?()
    }

    func installCancellationHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            handler()
            return
        }
        cancellationHandler = handler
        lock.unlock()
    }

    func clearCancellationHandler() {
        lock.lock()
        cancellationHandler = nil
        lock.unlock()
    }
}

final class SteamWorkshopPreviewRequestCoordinator {
    static let shared = SteamWorkshopPreviewRequestCoordinator()

    private let session: URLSession
    private let scheduler = SteamWorkshopPreviewRequestScheduler()
    private let stateQueue = DispatchQueue(label: "com.songziqiang.MyWallpaperX.steamworkshop.preview.failures")

    // A reset revokes the retry effects of already admitted transports, not
    // their consumers. Only active transports and their own receipts retain this token.
    private nonisolated struct ActiveLoads {
        let resetRevision: UInt64
        var count: Int
    }
    private nonisolated struct RetryState {
        var failures: [String: FailureState] = [:]
        var activeLoads: [String: ActiveLoads] = [:]
        var resetRevision: UInt64 = 0
    }
    // All reads and writes are serialized by stateQueue, not the main actor.
    private nonisolated(unsafe) var retry = RetryState()

    private nonisolated enum RetryOutcome: Sendable { case success, cancelled, failed(Error, SteamWorkshopPreviewRequestPriority) }

    private nonisolated struct FailureState {
        var attempts: Int
        var firstFailureAt: Date
        // nil represents a permanent failure with no retry deadline.
        var retryAfter: Date?
    }

    init(session: URLSession) { self.session = session }

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 16
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func loadData(
        from url: URL,
        priority: SteamWorkshopPreviewRequestPriority,
        cancellation: SteamWorkshopPreviewLoadCancellation? = nil,
        priorityProvider: (@Sendable () -> SteamWorkshopPreviewRequestPriority)? = nil
    ) async -> Data? {
        guard cancellation?.cancelled != true else { return nil }
        let key = url.absoluteString
        guard let load = admitLoad(key: key, priority: priorityProvider?() ?? priority) else { return nil }
        do {
            let data = try await fetchData(
                from: url,
                priority: priority,
                cancellation: cancellation, priorityProvider: priorityProvider
            )
            settleLoad(key: key, load: load, outcome: .success)
            return data
        } catch {
            if error is CancellationError
                || (error as? URLError)?.code == .cancelled
                || cancellation?.cancelled == true {
                settleLoad(key: key, load: load, outcome: .cancelled)
                return nil
            }
            settleLoad(key: key, load: load, outcome: .failed(error, priorityProvider?() ?? priority))
            return nil
        }
    }

    func nextRetryDelay(
        for url: URL,
        priority: SteamWorkshopPreviewRequestPriority
    ) -> TimeInterval? {
        stateQueue.sync {
            guard let state = retry.failures[url.absoluteString] else { return nil }
            guard let retryAfter = state.retryAfter,
                  !hasExceededRetryWindow(state: state, priority: priority) else { return nil }
            if priority == .userInitiated {
                return 0
            }
            return max(0, retryAfter.timeIntervalSinceNow)
        }
    }

    func resetFailureState(for url: URL) {
        let key = url.absoluteString
        stateQueue.async {
            self.retry.failures.removeValue(forKey: key)
            if self.retry.activeLoads.removeValue(forKey: key) != nil { self.retry.resetRevision &+= 1 }
        }
    }

    /// The cache promotes a shared producer when its first visible consumer
    /// joins. The provider closes the race before scheduler registration.
    func promoteVisibleRequest(for url: URL) {
        Task { await scheduler.promoteVisible(key: url.absoluteString) }
    }

    private func fetchData(
        from url: URL,
        priority: SteamWorkshopPreviewRequestPriority,
        cancellation: SteamWorkshopPreviewLoadCancellation?,
        priorityProvider: (@Sendable () -> SteamWorkshopPreviewRequestPriority)?
    ) async throws -> Data {
        let requestTask = Task { [scheduler, session] in
            try await scheduler.run(priority: priority, key: url.absoluteString, priorityProvider: priorityProvider) {
                try Task.checkCancellation()
                let effectivePriority = priorityProvider?() ?? priority
                var request = URLRequest(url: url)
                request.timeoutInterval = self.timeout(for: effectivePriority)
                request.setValue(
                    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) MyWallpaperX/1.0",
                    forHTTPHeaderField: "User-Agent"
                )
                switch effectivePriority {
                case .userInitiated:
                    request.networkServiceType = .responsiveData
                case .visible:
                    request.networkServiceType = .responsiveData
                case .prefetch:
                    request.networkServiceType = .background
                }

                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                return data
            }
        }
        cancellation?.installCancellationHandler {
            requestTask.cancel()
        }
        defer { cancellation?.clearCancellationHandler() }
        return try await withTaskCancellationHandler {
            try await requestTask.value
        } onCancel: {
            requestTask.cancel()
        }
    }

    nonisolated private func timeout(for priority: SteamWorkshopPreviewRequestPriority) -> TimeInterval {
        switch priority {
        case .userInitiated:
            return 12
        case .visible:
            return 10
        case .prefetch:
            return 8
        }
    }

    private func admitLoad(key: String, priority: SteamWorkshopPreviewRequestPriority) -> UInt64? {
        stateQueue.sync {
            if let state = retry.failures[key] {
                guard let retryAfter = state.retryAfter, !hasExceededRetryWindow(state: state, priority: priority),
                      priority == .userInitiated || Date() >= retryAfter else { return nil }
            }
            var loads = retry.activeLoads[key] ?? ActiveLoads(resetRevision: retry.resetRevision, count: 0)
            loads.count += 1
            retry.activeLoads[key] = loads
            return loads.resetRevision
        }
    }

    private func settleLoad(key: String, load: UInt64, outcome: RetryOutcome) {
        stateQueue.async {
            guard var loads = self.retry.activeLoads[key], loads.resetRevision == load else { return }
            loads.count -= 1
            self.retry.activeLoads[key] = loads.count == 0 ? nil : loads
            switch outcome {
            case .success: self.retry.failures.removeValue(forKey: key)
            case .cancelled: break
            case let .failed(error, priority):
                self.recordFailure(key: key, error: error, priority: priority)
            }
        }
    }

    nonisolated private func recordFailure(key: String, error: Error, priority: SteamWorkshopPreviewRequestPriority) {
        let now = Date()
        let prior = self.retry.failures[key]
        let nextAttempts = (prior?.attempts ?? 0) + 1
        let firstFailureAt = prior?.firstFailureAt ?? now
        let statusCode = (error as NSError).code
        let retryAfter: Date?
        if statusCode == 404 || statusCode == NSURLErrorFileDoesNotExist {
            retryAfter = nil
        } else {
            let delay: TimeInterval
            switch priority {
            case .userInitiated:
                delay = min(8, pow(2, Double(min(nextAttempts, 3))))
            case .visible:
                delay = min(16, pow(2, Double(min(nextAttempts + 1, 4))))
            case .prefetch:
                delay = min(24, pow(2, Double(min(nextAttempts + 2, 5))))
            }
            retryAfter = now.addingTimeInterval(delay)
        }
        self.retry.failures[key] = FailureState(
            attempts: nextAttempts,
            firstFailureAt: firstFailureAt,
            retryAfter: retryAfter
        )
    }

    nonisolated private func hasExceededRetryWindow(
        state: FailureState,
        priority: SteamWorkshopPreviewRequestPriority
    ) -> Bool {
        return Date().timeIntervalSince(state.firstFailureAt) >= maxRetryWindow(for: priority)
    }

    nonisolated private func maxRetryWindow(for priority: SteamWorkshopPreviewRequestPriority) -> TimeInterval {
        switch priority {
        case .userInitiated:
            return 12
        case .visible:
            return 35
        case .prefetch:
            return 18
        }
    }
}

actor SteamWorkshopPreviewRequestScheduler {
    private struct Waiter {
        let id: UUID
        let key: String?
        var priority: SteamWorkshopPreviewRequestPriority
        let continuation: CheckedContinuation<SteamWorkshopPreviewRequestPriority?, Never>
    }
    private var activeUserRequests = 0
    private var activeVisibleRequests = 0
    private var activePrefetchRequests = 0
    private var waiting: [Waiter] = []

    func run<T>(
        priority: SteamWorkshopPreviewRequestPriority,
        key: String? = nil,
        priorityProvider: (@Sendable () -> SteamWorkshopPreviewRequestPriority)? = nil,
        operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        let acquired = await acquire(priority: priority, key: key, priorityProvider: priorityProvider)
        defer { if let acquired { release(priority: acquired) } }
        // Keep the existing rethrows contract: a cancelled operation receives
        // cancellation state immediately and its own throwing API decides exit.
        return try await operation()
    }

    func promoteVisible(key: String) {
        for index in waiting.indices where waiting[index].key == key && waiting[index].priority == .prefetch {
            waiting[index].priority = .visible
        }
        resumeNextIfPossible()
    }

    private func acquire(priority: SteamWorkshopPreviewRequestPriority, key: String?,
                         priorityProvider: (@Sendable () -> SteamWorkshopPreviewRequestPriority)?) async -> SteamWorkshopPreviewRequestPriority? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                // Promotion must appear in the provider here or find the
                // waiter by key after this atomic actor turn.
                let effective = priorityProvider?() ?? priority
                if waiting.isEmpty, reserve(effective) { continuation.resume(returning: effective); return }
                waiting.append(Waiter(id: id, key: key, priority: effective, continuation: continuation))
                resumeNextIfPossible()
            }
        } onCancel: {
            Task { await self.cancelWaiting(id: id) }
        }
    }

    private func cancelWaiting(id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(returning: nil)
        resumeNextIfPossible()
    }

    private func reserve(_ priority: SteamWorkshopPreviewRequestPriority) -> Bool {
        guard activeUserRequests == 0, activeVisibleRequests < 4 else { return false }
        switch priority {
        case .userInitiated: activeUserRequests += 1
        case .visible: activeVisibleRequests += 1
        case .prefetch:
            guard activeVisibleRequests < 2, activePrefetchRequests < 2 else { return false }
            activePrefetchRequests += 1
        }
        return true
    }

    private func release(priority: SteamWorkshopPreviewRequestPriority) {
        switch priority {
        case .userInitiated: activeUserRequests -= 1
        case .visible: activeVisibleRequests -= 1
        case .prefetch: activePrefetchRequests -= 1
        }
        resumeNextIfPossible()
    }

    private func resumeNextIfPossible() {
        // Scan for each next grant once; do not separately scan for blockers.
        while !waiting.isEmpty, activeUserRequests == 0, activeVisibleRequests < 4 {
            var index = waiting.startIndex
            var priority = waiting[index].priority
            for candidate in waiting.indices.dropFirst() {
                if priority == .userInitiated { break }
                let next = waiting[candidate].priority
                if next == .userInitiated || (next == .visible && priority == .prefetch) {
                    index = candidate
                    priority = next
                }
            }
            // If the highest-priority waiter is blocked, none below it can enter.
            guard reserve(priority) else { return }
            waiting.remove(at: index).continuation.resume(returning: priority)
        }
    }
}
