import AppKit
import Darwin
import ImageIO

nonisolated enum LeaseClock {
    private static let lock = NSLock()
    private static var fixed: Date?
    static var now: Date { lock.lock(); defer { lock.unlock() }; return fixed ?? Date() }
    static func set(_ value: Date?) { lock.lock(); fixed = value; lock.unlock() }
    static func advance(_ interval: TimeInterval) {
        lock.lock(); fixed = (fixed ?? Date()).addingTimeInterval(interval); lock.unlock()
    }
}

nonisolated enum TrimLeaseClock {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var fixed: ContinuousClock.Instant?
    static var now: ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return fixed ?? ContinuousClock.now }
    static func set(_ value: ContinuousClock.Instant?) { lock.lock(); fixed = value; lock.unlock() }
}

final class LeaseURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var pending: [String: LeaseURLProtocol] = [:]
    private static var started = Set<String>()
    private static var stopped = Set<String>()
    private static var starts: [String: Int] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let key = request.url!.lastPathComponent
        Self.lock.lock(); Self.pending[key] = self; Self.started.insert(key); Self.starts[key, default: 0] += 1; Self.lock.unlock()
    }
    override func stopLoading() {
        let key = request.url!.lastPathComponent
        Self.lock.lock(); Self.pending.removeValue(forKey: key); Self.stopped.insert(key); Self.lock.unlock()
    }
    static func hasStarted(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return started.contains(key) }
    static func hasStopped(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return stopped.contains(key) }
    static func startCount(_ key: String) -> Int { lock.lock(); defer { lock.unlock() }; return starts[key, default: 0] }
    static var requestCounts: [String: Int] { lock.lock(); defer { lock.unlock() }; return starts }
    static func complete(_ key: String, data: Data, status: Int = 200, error: URLError? = nil) {
        lock.lock(); let operation = pending.removeValue(forKey: key); lock.unlock()
        guard let operation else { return }
        if let error { operation.client?.urlProtocol(operation, didFailWithError: error); return }
        let response = HTTPURLResponse(url: operation.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        operation.client?.urlProtocol(operation, didReceive: response, cacheStoragePolicy: .notAllowed)
        operation.client?.urlProtocol(operation, didLoad: data)
        operation.client?.urlProtocolDidFinishLoading(operation)
    }
}

final class LeaseDataGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var finished = false
    private var cancelled = false
    var waiting: Bool { lock.lock(); defer { lock.unlock() }; return continuation != nil }
    var didFinish: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func data() async -> Data? {
        let result: Data? = await withCheckedContinuation { value in
            lock.lock(); continuation = value; lock.unlock()
        }
        noteFinished(cancelled: Task.isCancelled)
        return result
    }
    private func noteFinished(cancelled: Bool) { lock.lock(); finished = true; self.cancelled = cancelled; lock.unlock() }
    func resume(_ data: Data) {
        lock.lock(); let continuation = continuation; self.continuation = nil; lock.unlock()
        continuation?.resume(returning: data)
    }
}

nonisolated final class LeaseDiskWriteGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var isWaiting = false
    private var isFinished = false
    var waiting: Bool { lock.lock(); defer { lock.unlock() }; return isWaiting }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return isFinished }
    func write(_ data: Data, to url: URL, blocking: Bool) throws {
        try data.write(to: url)
        guard blocking else { return }
        lock.lock(); isWaiting = true; lock.unlock()
        _ = semaphore.wait(timeout: .now() + 5)
        lock.lock(); isFinished = true; lock.unlock()
    }
    func release() { semaphore.signal() }
}

nonisolated final class LeaseWriteSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func isSecondWrite() -> Bool { lock.lock(); defer { lock.unlock() }; count += 1; return count == 2 }
}

@main struct SteamThumbnailLeaseChecks {
    @MainActor static func diskMaintenanceChecks() throws -> [String: Bool] {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
            .appendingPathComponent("trim-" + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let now = Date(), expired = Date().addingTimeInterval(-14 * 24 * 3600)
        let cutoff = now.addingTimeInterval(-7 * 24 * 3600)
        var checks: [String: Bool] = [:]
        func directory(_ name: String) throws -> URL {
            let value = root.appendingPathComponent(name, isDirectory: true)
            try fileManager.createDirectory(at: value, withIntermediateDirectories: true)
            return value
        }
        func file(_ parent: URL, _ name: String, bytes: Int, modified: Date, used: Date) throws -> URL {
            let value = parent.appendingPathComponent(name)
            try Data(repeating: 37, count: bytes).write(to: value)
            var times = [timeval(tv_sec: Int(used.timeIntervalSince1970), tv_usec: 0),
                         timeval(tv_sec: Int(modified.timeIntervalSince1970), tv_usec: 0)]
            guard value.path.withCString({ Darwin.utimes($0, &times) }) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return value
        }
        let expiry = try directory("expiry")
        let old = try file(expiry, "old", bytes: 16, modified: expired, used: now)
        let fresh = try file(expiry, "fresh", bytes: 8, modified: now, used: expired)
        let nested = expiry.appendingPathComponent("old-empty-directory", isDirectory: true)
        try fileManager.createDirectory(at: nested, withIntermediateDirectories: false)
        try fileManager.setAttributes([.modificationDate: expired], ofItemAtPath: nested.path)
        checks["trimExpiryPrecedesLRUAndPreservesFreshRegularFile"] = ThumbnailCache.trimDiskCache(
            directory: expiry, sizeLimit: 8, interval: .zero, expireBefore: cutoff)
            && !fileManager.fileExists(atPath: old.path) && fileManager.fileExists(atPath: fresh.path)
            && fileManager.fileExists(atPath: nested.path)

        let defaults = try directory("default")
        let unexpiredByPolicy = try file(defaults, "old", bytes: 8, modified: expired, used: expired)
        checks["trimDefaultDoesNotApplyExpiry"] = ThumbnailCache.trimDiskCache(
            directory: defaults, sizeLimit: 8, interval: .zero)
            && fileManager.fileExists(atPath: unexpiredByPolicy.path)
        let lru = try directory("lru")
        let leastUsed = try file(lru, "least-used", bytes: 8, modified: now, used: expired)
        let recent = try file(lru, "recent", bytes: 8, modified: now, used: now)
        checks["trimRetainsOriginalRemainingByteLRU"] = ThumbnailCache.trimDiskCache(
            directory: lru, sizeLimit: 8, interval: .zero, expireBefore: cutoff)
            && !fileManager.fileExists(atPath: leastUsed.path) && fileManager.fileExists(atPath: recent.path)

        // Equal dates use the actual enumerator order even on the short
        // prefix. Zero-byte oldest files force continuation into the rest.
        for emptyPrefix in [false, true] {
            let bulk = try directory(emptyPrefix ? "trim-bulk-fallback" : "trim-bulk-prefix")
            for index in 0..<160 {
                _ = try file(bulk, "entry-\(index)", bytes: emptyPrefix && index < 12 ? 0 : 4,
                             modified: now, used: emptyPrefix && index < 12 ? expired : now)
            }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey]
            let enumeration = fileManager.enumerator(at: bulk, includingPropertiesForKeys: Array(keys),
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])!
            let entries = try enumeration.compactMap { value -> (URL, Int, Date)? in
                guard let url = value as? URL else { return nil }
                let values = try url.resourceValues(forKeys: keys)
                return (url, values.fileSize ?? 0, values.contentAccessDate ?? values.contentModificationDate ?? .distantPast)
            }
            let total = entries.reduce(0) { $0 + $1.1 }
            var expected = Set<String>()
            var removedBytes = 0
            for (url, bytes, _) in entries.sorted(by: { $0.2 < $1.2 }) where removedBytes < 8 {
                expected.insert(url.path)
                removedBytes += bytes
            }
            let trimmed = ThumbnailCache.trimDiskCache(directory: bulk, sizeLimit: UInt64(total - 8), interval: .zero)
            let removed = Set(entries.compactMap { fileManager.fileExists(atPath: $0.0.path) ? nil : $0.0.path })
            checks[emptyPrefix ? "trimBulkZeroBytePrefixContinuesStableOrder" : "trimBulkNearCapPreservesEnumerationTies"] =
                trimmed && removed == expected
        }

        let throttled = try directory("throttled")
        checks["trimInitialDirectoryScanRuns"] = ThumbnailCache.trimDiskCache(
            directory: throttled, sizeLimit: 8, interval: .seconds(86_400), expireBefore: cutoff)
        let delayed = try file(throttled, "late-expired", bytes: 8, modified: expired, used: expired)
        checks["trimExpirySharesOriginalThrottle"] = !ThumbnailCache.trimDiskCache(
            directory: throttled, sizeLimit: 8, interval: .seconds(86_400), expireBefore: cutoff)
            && fileManager.fileExists(atPath: delayed.path)
        checks["trimNextEligibleScanDeletesExpiredFile"] = ThumbnailCache.trimDiskCache(
            directory: throttled, sizeLimit: 8, interval: .zero, expireBefore: cutoff)
            && !fileManager.fileExists(atPath: delayed.path)

        let started = ContinuousClock.now
        TrimLeaseClock.set(started)
        LeaseClock.set(now)
        defer { TrimLeaseClock.set(nil); LeaseClock.set(nil) }
        let backward = try directory("trim-clock-backward")
        let forward = try directory("trim-clock-forward")
        let recreated = try directory("trim-clock-recreated")
        let capacity = 128 * 1024 * 1024
        for path in [backward, forward, recreated] {
            let scanned = ThumbnailCache.trimDiskCache(directory: path, sizeLimit: UInt64(capacity))
            checks["trimClockFirstScan-\(path.lastPathComponent)"] = scanned
        }
        let oldBytes = try file(backward, "old-bytes", bytes: 16, modified: expired, used: expired)
        let retainedBytes = try file(backward, "retained-bytes", bytes: 0, modified: now, used: now)
        let sparse = try FileHandle(forWritingTo: retainedBytes)
        try sparse.truncate(atOffset: UInt64(capacity))
        try sparse.close()
        let delayedExpiry = try file(forward, "late-expired", bytes: 8, modified: expired, used: expired)

        LeaseClock.advance(86_400)
        TrimLeaseClock.set(started.advanced(by: .seconds(1)))
        checks["trimForwardWallJumpDoesNotRunBeforeElapsedDeadline"] = !ThumbnailCache.trimDiskCache(
            directory: forward, sizeLimit: 8, expireBefore: cutoff)
            && fileManager.fileExists(atPath: delayedExpiry.path)
        LeaseClock.set(now.addingTimeInterval(1))
        try fileManager.removeItem(at: recreated)
        _ = try directory(recreated.lastPathComponent)
        checks["trimSamePathRecreationKeepsThrottleWindow"] = !ThumbnailCache.trimDiskCache(
            directory: recreated, sizeLimit: UInt64(capacity))

        LeaseClock.set(now.addingTimeInterval(-86_400))
        TrimLeaseClock.set(started.advanced(by: .milliseconds(59_999)))
        checks["trimKeepsOriginalSubIntervalOvershoot"] = !ThumbnailCache.trimDiskCache(
            directory: backward, sizeLimit: UInt64(capacity))
            && fileManager.fileExists(atPath: oldBytes.path)
        TrimLeaseClock.set(started.advanced(by: .seconds(60)))
        checks["trimBackwardWallJumpStillEnforcesDiskBudgetAtElapsedDeadline"] = ThumbnailCache.trimDiskCache(
            directory: backward, sizeLimit: UInt64(capacity))
            && !fileManager.fileExists(atPath: oldBytes.path) && fileManager.fileExists(atPath: retainedBytes.path)
        checks["trimElapsedDeadlineStillUsesFileTimeForExpiry"] = ThumbnailCache.trimDiskCache(
            directory: forward, sizeLimit: 8, expireBefore: cutoff)
            && !fileManager.fileExists(atPath: delayedExpiry.path)
        LeaseClock.set(now.addingTimeInterval(60))
        checks["trimRecreatedPathReopensAtOriginalElapsedDeadline"] = ThumbnailCache.trimDiskCache(
            directory: recreated, sizeLimit: UInt64(capacity))
        checks["trimZeroIntervalAllowsImmediateRescan"] = ThumbnailCache.trimDiskCache(
            directory: backward, sizeLimit: UInt64(capacity), interval: .zero)

        if geteuid() != 0 {
            let failures = try directory("failure")
            let protected = failures.appendingPathComponent("protected", isDirectory: true)
            try fileManager.createDirectory(at: protected, withIntermediateDirectories: false)
            let retained = try file(protected, "expired", bytes: 9, modified: expired, used: expired)
            let removable = try file(failures, "fresh", bytes: 6, modified: now, used: now)
            try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: protected.path)
            defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path) }
            checks["trimFailedExpiryStillCountsBytesAndContinuesLRU"] = ThumbnailCache.trimDiskCache(
                directory: failures, sizeLimit: 6, interval: .zero, expireBefore: cutoff)
                && fileManager.fileExists(atPath: retained.path) && !fileManager.fileExists(atPath: removable.path)
        } else {
            FileHandle.standardError.write(Data("trim permission-failure case skipped: UID 0 bypasses directory permissions\n".utf8))
        }
        return checks
    }

    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        func png(_ color: NSColor) -> Data {
            let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(color.cgColor); context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            precondition(CGImageDestinationFinalize(destination))
            return data as Data
        }
        func pump(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        let red = png(.systemRed), blue = png(.systemBlue)
        let cache = ThumbnailCache(namespace: "lease-" + UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LeaseURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let coordinator = SteamWorkshopPreviewRequestCoordinator(session: session)
        var checks: [String: Bool] = [:], callbacks: [String: NSImage] = [:]
        func load(_ key: String, token: SteamWorkshopPreviewLoadCancellation, label: String? = nil,
                  priority: SteamWorkshopPreviewRequestPriority = .visible) {
            let url = URL(string: "https://example.invalid/" + key)!
            cache.loadImageDataAsync(forKey: key, loader: {
                await coordinator.loadData(from: url, priority: priority)
            }, decoder: steamWorkshopPreviewImage(from:), cancellation: token) { image in
                if let image { callbacks[label ?? key] = image }
            }
        }
        let old = (0..<4).map { _ in SteamWorkshopPreviewLoadCancellation() }
        for index in 0..<4 { load("slow-\(index)", token: old[index]) }
        checks["fourSlowRequestsOccupyVisibleSlots"] = pump { (0..<4).allSatisfy { LeaseURLProtocol.hasStarted("slow-\($0)") } }
        let fresh = SteamWorkshopPreviewLoadCancellation()
        load("fresh", token: fresh, priority: .userInitiated)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        checks["newDetailInitiallyWaitsBehindFourVisibleRequests"] = !LeaseURLProtocol.hasStarted("fresh")
        old.forEach { $0.cancel() }
        checks["lastConsumersCancelOldHTTPAndReleaseSlot"] = pump {
            (0..<4).allSatisfy { LeaseURLProtocol.hasStopped("slow-\($0)") } && LeaseURLProtocol.hasStarted("fresh")
        }
        LeaseURLProtocol.complete("fresh", data: blue)
        checks["newDetailSucceedsWithoutOldNetworkTimeout"] = pump { callbacks["fresh"] != nil }
        checks["cancelledConsumersNeverReceiveImages"] = (0..<4).allSatisfy { callbacks["slow-\($0)"] == nil }
        let first = SteamWorkshopPreviewLoadCancellation(), second = SteamWorkshopPreviewLoadCancellation()
        load("shared", token: first, label: "first")
        load("shared", token: second, label: "second")
        checks["sharedHTTPStarts"] = pump { LeaseURLProtocol.hasStarted("shared") }
        first.cancel()
        checks["firstConsumerCannotCancelRemainingHTTP"] = !LeaseURLProtocol.hasStopped("shared")
        LeaseURLProtocol.complete("shared", data: red)
        checks["remainingSharedConsumerReceivesImage"] = pump { callbacks["second"] != nil } && callbacks["first"] == nil
        // A cancelled loader that ignores cancellation cannot poison a new
        // producer using the same key or steal its completions.
        let gate = LeaseDataGate(), stale = SteamWorkshopPreviewLoadCancellation()
        var staleDelivered = false, newImage: NSImage?
        cache.loadImageDataAsync(forKey: "replacement", loader: { await gate.data() },
            decoder: steamWorkshopPreviewImage(from:), cancellation: stale) { _ in staleDelivered = true }
        checks["oldProducerWaiting"] = pump { gate.waiting }
        stale.cancel()
        cache.loadImageDataAsync(forKey: "replacement", loader: { blue }, decoder: steamWorkshopPreviewImage(from:)) { newImage = $0 }
        checks["newSameKeyProducerSucceeds"] = pump { newImage != nil }
        gate.resume(red)
        checks["lateCancelledProducerFinishes"] = pump { gate.didFinish }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        checks["lateCancelledProducerCannotPoisonNewImage"] = gate.wasCancelled && !staleDelivered
            && cache.cachedImage(forKey: "replacement") === newImage
        let pinned = LeaseDataGate(), pinnedToken = SteamWorkshopPreviewLoadCancellation()
        var legacyImage: NSImage?
        cache.loadImageDataAsync(forKey: "legacy", loader: { await pinned.data() },
            decoder: steamWorkshopPreviewImage(from:), cancellation: pinnedToken) { _ in }
        checks["legacyJoinProducerWaiting"] = pump { pinned.waiting }
        cache.loadImageDataAsync(forKey: "legacy", loader: { nil }, decoder: steamWorkshopPreviewImage(from:)) { legacyImage = $0 }
        pinnedToken.cancel(); pinned.resume(red)
        checks["uncancellableLegacyConsumerPinsSharedProducer"] = pump { legacyImage != nil } && !pinned.wasCancelled
        let rawGate = LeaseDataGate(), rawToken = SteamWorkshopPreviewLoadCancellation()
        var oldRawDelivered = false, newRaw: Data?
        cache.loadRawDataAsync(forKey: "raw-replacement", loader: { await rawGate.data() }, cancellation: rawToken) { _ in oldRawDelivered = true }
        checks["oldRawProducerWaiting"] = pump { rawGate.waiting }
        rawToken.cancel()
        cache.loadRawDataAsync(forKey: "raw-replacement", loader: { blue }) { newRaw = $0 }
        checks["newRawProducerSucceeds"] = pump { newRaw == blue }
        rawGate.resume(red)
        checks["oldRawFinishesCancelled"] = pump { rawGate.didFinish } && rawGate.wasCancelled
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        checks["lateRawCannotStealNewCompletion"] = !oldRawDelivered && newRaw == blue
        let rawFirst = SteamWorkshopPreviewLoadCancellation(), rawSecond = SteamWorkshopPreviewLoadCancellation(), sharedRaw = LeaseDataGate()
        var survivingRaw: Data?
        cache.loadRawDataAsync(forKey: "raw-shared", loader: { await sharedRaw.data() }, cancellation: rawFirst) { _ in }
        cache.loadRawDataAsync(forKey: "raw-shared", loader: { nil }, cancellation: rawSecond) { survivingRaw = $0 }
        checks["sharedRawProducerWaiting"] = pump { sharedRaw.waiting }
        rawFirst.cancel(); sharedRaw.resume(red)
        checks["remainingRawConsumerKeepsProducerAlive"] = pump { survivingRaw == red } && !sharedRaw.wasCancelled
        for raw in [false, true] {
            let diskGate = LeaseDiskWriteGate()
            let diskCache = ThumbnailCache(namespace: "commit-" + UUID().uuidString,
                writeEncodedData: { data, url in try diskGate.write(data, to: url, blocking: data == red) })
            let oldToken = SteamWorkshopPreviewLoadCancellation()
            var oldDelivered = false, freshDelivered = false
            if raw {
                diskCache.loadRawDataAsync(forKey: "same-key", loader: { red }, cancellation: oldToken) { _ in oldDelivered = true }
            } else {
                diskCache.loadImageDataAsync(forKey: "same-key", loader: { red }, decoder: steamWorkshopPreviewImage(from:), cancellation: oldToken) { _ in oldDelivered = true }
            }
            let label = raw ? "raw" : "image"
            checks[label + "OldWriteIsBlockedBeforePublication"] = pump { diskGate.waiting }
            oldToken.cancel()
            if raw {
                diskCache.loadRawDataAsync(forKey: "same-key", loader: { blue }) { freshDelivered = $0 == blue }
            } else {
                diskCache.loadImageDataAsync(forKey: "same-key", loader: { blue }, decoder: steamWorkshopPreviewImage(from:)) { freshDelivered = $0 != nil }
            }
            checks[label + "NewProducerCommitsWhileOldWriteIsBlocked"] = pump { freshDelivered }
            diskGate.release()
            checks[label + "OldWriteFinishes"] = pump { diskGate.finished }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            var persisted: Data?
            diskCache.loadRawDataAsync(forKey: "same-key", loader: { nil }) { persisted = $0 }
            checks[label + "LateWriteCannotOverwriteNewDiskData"] = pump { persisted != nil } && persisted == blue && !oldDelivered
        }
        let invalidationGate = LeaseDiskWriteGate()
        let invalidatedCache = ThumbnailCache(namespace: "invalidate-" + UUID().uuidString,
            writeEncodedData: { data, url in try invalidationGate.write(data, to: url, blocking: true) })
        var survivingImage: NSImage?, afterInvalidation: Data?, invalidationReadFinished = false
        invalidatedCache.loadImageDataAsync(forKey: "invalidated", loader: { red }, decoder: steamWorkshopPreviewImage(from:)) { survivingImage = $0 }
        checks["invalidatedProducerHasStagedData"] = pump { invalidationGate.waiting }
        invalidatedCache.remove(forKey: "invalidated")
        invalidationGate.release()
        checks["invalidationDoesNotStealExistingConsumerCompletion"] = pump { survivingImage != nil }
        invalidatedCache.loadRawDataAsync(forKey: "invalidated", loader: { nil }) { afterInvalidation = $0; invalidationReadFinished = true }
        checks["invalidationRetiresOldCachePublication"] = pump { invalidationReadFinished } && afterInvalidation == nil
            && invalidatedCache.cachedImage(forKey: "invalidated") == nil
        for clearDirectory in [false, true] {
            let gate = LeaseDiskWriteGate(), sequence = LeaseWriteSequence()
            let derived = ThumbnailCache(namespace: "derived-" + UUID().uuidString,
                writeEncodedData: { data, url in try gate.write(data, to: url, blocking: sequence.isSecondWrite()) })
            var completed = false, completions = 0
            derived.loadImageDataAsync(forKey: "still", sourceDataKey: "raw", loader: { red },
                decoder: steamWorkshopPreviewImage(from:)) { completed = $0 != nil; completions += 1 }
            let label = clearDirectory ? "derivedDirectoryClear" : "derivedKeyInvalidation"
            checks[label + "PublishesImageBeforeHeldDerivedWrite"] = pump { gate.waiting }
                && pump { completed } && completions == 1 && !gate.finished
            if clearDirectory { derived.clearAll() }
            else { derived.remove(forKey: "still"); derived.remove(forKey: "raw") }
            gate.release()
            checks[label + "PreservesExistingConsumerExactlyOnce"] = pump { completed && gate.finished } && completions == 1
            var stillRead = false, rawRead = false
            var persistedStill: Data?, persistedRaw: Data?
            derived.loadRawDataAsync(forKey: "still", loader: { nil }) { persistedStill = $0; stillRead = true }
            derived.loadRawDataAsync(forKey: "raw", loader: { nil }) { persistedRaw = $0; rawRead = true }
            checks[label + "NeitherFileNorMemoryRevives"] = pump { stillRead && rawRead }
                && persistedStill == nil && persistedRaw == nil && derived.cachedImage(forKey: "still") == nil
        }
        let crossGate = LeaseDiskWriteGate()
        let crossCache = ThumbnailCache(namespace: "cross-" + UUID().uuidString,
            writeEncodedData: { data, url in try crossGate.write(data, to: url, blocking: data == red) })
        var oldAnimationData: Data?, newStatic: NSImage?, crossDisk: Data?
        crossCache.loadRawDataAsync(forKey: "shared-disk-key", loader: { red }) { oldAnimationData = $0 }
        checks["oldAnimationStagesBeforeRefresh"] = pump { crossGate.waiting }
        crossCache.remove(forKey: "shared-disk-key")
        crossCache.loadImageDataAsync(forKey: "shared-disk-key", loader: { blue }, decoder: steamWorkshopPreviewImage(from:)) { newStatic = $0 }
        checks["newStaticCommitsDuringOldAnimationWrite"] = pump { newStatic != nil }
        crossGate.release()
        checks["refreshKeepsOldAnimationConsumersCompletion"] = pump { oldAnimationData == red }
        crossCache.loadRawDataAsync(forKey: "shared-disk-key", loader: { nil }) { crossDisk = $0 }
        checks["oldRawCannotOverwriteRefreshedImageDisk"] = pump { crossDisk != nil } && crossDisk == blue
        checks["backgroundReleaseStartsWithWarmImage"] = crossCache.cachedImage(forKey: "shared-disk-key") != nil
        crossCache.discardDecodedImages()
        checks["backgroundReleaseDropsCacheButKeepsDeliveredImage"] =
            crossCache.cachedImage(forKey: "shared-disk-key") == nil && newStatic != nil
        var afterRelease: Data?
        crossCache.loadRawDataAsync(forKey: "shared-disk-key", loader: { nil }) { afterRelease = $0 }
        checks["backgroundReleasePreservesOriginalDiskEntry"] = pump { afterRelease != nil } && afterRelease == blue
        let prefetchGate = LeaseDiskWriteGate()
        let prefetchCache = ThumbnailCache(namespace: "prefetch-" + UUID().uuidString,
            writeEncodedData: { data, url in try prefetchGate.write(data, to: url, blocking: data == red) })
        prefetchCache.loadRawDataAsync(forKey: "prefetch-key", priority: .prefetch,
            loader: { red }, completion: { _ in })
        checks["oldRawPrefetchStagesBeforeRefresh"] = pump { prefetchGate.waiting }
        prefetchCache.remove(forKey: "prefetch-key")
        var prefetchedStatic: NSImage?, prefetchDisk: Data?
        prefetchCache.loadImageDataAsync(forKey: "prefetch-key", loader: { blue }, decoder: steamWorkshopPreviewImage(from:)) { prefetchedStatic = $0 }
        checks["newStaticCommitsDuringOldPrefetchWrite"] = pump { prefetchedStatic != nil }
        prefetchGate.release()
        checks["oldRawPrefetchWriteCompletes"] = pump { prefetchGate.finished }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        prefetchCache.loadRawDataAsync(forKey: "prefetch-key", loader: { nil }) { prefetchDisk = $0 }
        checks["oldRawPrefetchCannotOverwriteRefreshedDisk"] = pump { prefetchDisk != nil } && prefetchDisk == blue
        checks.merge(try diskMaintenanceChecks(), uniquingKeysWith: { _, current in current })
        // Scope the coordinator clock to the failure-window cases below.
        let failureBase = Date(timeIntervalSince1970: 1_700_000_000)
        LeaseClock.set(failureBase)
        defer { LeaseClock.set(nil) }
        func fetch(_ key: String, priority: SteamWorkshopPreviewRequestPriority = .visible,
                   status: Int = 200, error: URLError? = nil) -> Data? {
            var finished = false, value: Data?
            let before = LeaseURLProtocol.startCount(key)
            Task { value = await coordinator.loadData(from: URL(string: "https://example.invalid/" + key)!, priority: priority); finished = true }
            precondition(pump { finished || LeaseURLProtocol.startCount(key) > before })
            if !finished { LeaseURLProtocol.complete(key, data: red, status: status, error: error) }
            precondition(pump { finished })
            return value
        }
        let windows: [(String, SteamWorkshopPreviewRequestPriority, TimeInterval, TimeInterval, TimeInterval)] = [
            ("user", .userInitiated, 2, 8, 12), ("visible", .visible, 4, 16, 35), ("prefetch", .prefetch, 8, 24, 18)]
        for (name, priority, firstDelay, thirdDelay, window) in windows {
            LeaseClock.set(failureBase)
            let key = "failure-" + name, url = URL(string: "https://example.invalid/failure-" + name)!
            let failed = fetch(key, priority: priority, status: 503) == nil
            let delay = coordinator.nextRetryDelay(for: url, priority: .visible)
            let denied = fetch(key) == nil && LeaseURLProtocol.startCount(key) == 1
            let userRetry = fetch(key, priority: .userInitiated, status: 503) == nil && LeaseURLProtocol.startCount(key) == 2
                && coordinator.nextRetryDelay(for: url, priority: .visible) == 4
            LeaseClock.advance(4)
            let third = fetch(key, priority: priority, status: 503) == nil
            checks["retry-\(name)-delays-and-user-only-interval-bypass"] = failed && delay == firstDelay && denied && userRetry && third
                && LeaseURLProtocol.startCount(key) == 3 && coordinator.nextRetryDelay(for: url, priority: .visible) == thirdDelay
            LeaseClock.set(failureBase.addingTimeInterval(window - 0.1))
            let beforeWindow = coordinator.nextRetryDelay(for: url, priority: priority) != nil
            LeaseClock.set(failureBase.addingTimeInterval(window))
            let exhausted = coordinator.nextRetryDelay(for: url, priority: priority) == nil
                && fetch(key, priority: priority) == nil && fetch(key, priority: .userInitiated) == nil
            LeaseClock.advance(601)
            checks["retry-\(name)-window-is-terminal-not-state-ttl"] = beforeWindow && exhausted
                && coordinator.nextRetryDelay(for: url, priority: priority) == nil
                && fetch(key, priority: priority) == nil && LeaseURLProtocol.startCount(key) == 3
        }
        LeaseClock.set(failureBase)
        let httpURL = URL(string: "https://example.invalid/failure-http404")!
        let httpFailed = fetch("failure-http404", status: 404) == nil
        checks["http404-remains-temporary-bad-server-response"] = httpFailed
            && coordinator.nextRetryDelay(for: httpURL, priority: .visible) == 4
        checks["http-success-clears-failure-state-for-immediate-prefetch"] = fetch("failure-http404", priority: .userInitiated) == red
            && coordinator.nextRetryDelay(for: httpURL, priority: .visible) == nil
            && fetch("failure-http404", priority: .prefetch) == red && LeaseURLProtocol.startCount("failure-http404") == 3
        let permanentURL = URL(string: "https://example.invalid/failure-missing")!
        let missing = fetch("failure-missing", error: URLError(.fileDoesNotExist)) == nil
            && coordinator.nextRetryDelay(for: permanentURL, priority: .visible) == nil
            && fetch("failure-missing", priority: .userInitiated) == nil && LeaseURLProtocol.startCount("failure-missing") == 1
        LeaseClock.advance(601)
        checks["missing-transport-remains-permanent-beyond-old-unused-600-seconds"] = missing
            && coordinator.nextRetryDelay(for: permanentURL, priority: .visible) == nil
            && fetch("failure-missing", priority: .userInitiated) == nil && LeaseURLProtocol.startCount("failure-missing") == 1
        coordinator.resetFailureState(for: permanentURL)
        checks["explicit-reset-restores-permanently-blocked-preview"] = fetch("failure-missing") == red
            && LeaseURLProtocol.startCount("failure-missing") == 2 && coordinator.nextRetryDelay(for: permanentURL, priority: .visible) == nil
        let cancelURL = URL(string: "https://example.invalid/failure-cancelled")!
        checks["transport-cancellation-does-not-record-failure"] = fetch("failure-cancelled", error: URLError(.cancelled)) == nil
            && coordinator.nextRetryDelay(for: cancelURL, priority: .visible) == nil
            && fetch("failure-cancelled") == red && LeaseURLProtocol.startCount("failure-cancelled") == 2
        FileHandle.standardError.write(Data("Lease request counts: \(String(data: try JSONEncoder().encode(LeaseURLProtocol.requestCounts), encoding: .utf8)!)\n".utf8))
        session.invalidateAndCancel()
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
