import AppKit
import Foundation

// HTTP replies and worker suspension are controlled; all cache, decode,
// publication, cancellation and maintenance bodies remain production code.
extension ThumbnailCache {
    nonisolated fileprivate func suspendDecodeQueue(_ value: Bool) {
        if value { decodeQueue.suspend() } else { decodeQueue.resume() }
    }
    nonisolated fileprivate func drainDecodeQueue() async {
        await withCheckedContinuation { continuation in
            decodeQueue.async(flags: .barrier) { continuation.resume() }
        }
    }
    nonisolated fileprivate func evictReady(_ key: String) { imageCache.removeObject(forKey: key as NSString) }
    nonisolated fileprivate func taskCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests.values.filter { $0.task != nil }.count
    }
    nonisolated fileprivate func decodeAudit() -> (requests: Int, consumers: Int, concurrency: Int, promoted: Int) {
        lock.lock(); defer { lock.unlock() }
        let images = requests.filter { if case .image = $0.key { return true }; return false }.map(\.value)
        return (images.count, images.reduce(0) { $0 + $1.consumers.count }, runningDecode,
                images.filter { $0.priority == .visible }.count)
    }
}

nonisolated private final class ProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String: [ControlledThumbnailProtocol]] = [:]
    private var starts: [String: Int] = [:]
    private var stops: [String: Int] = [:]
    private var rawStores: [String: Int] = [:]
    private var storedAfterReady = Set<String>()
    private var heldInput: (key: String, data: Data, entered: DispatchSemaphore, release: DispatchSemaphore)?
    private var requestedHooks: [String: Int] = [:]
    private var cancelledSourceHooks = Set<String>()
    func holdInput(_ key: String, data: Data, entered: DispatchSemaphore, release: DispatchSemaphore) {
        lock.lock(); heldInput = (key, data, entered, release); lock.unlock()
    }
    func releaseInputHold() { lock.lock(); heldInput = nil; lock.unlock() }
    func pauseInput(_ data: Data, key: String) {
        lock.lock(); let held = heldInput; lock.unlock()
        if let held, held.key == key, data == held.data {
            held.entered.signal(); held.release.wait()
        }
    }
    func requestedHook(_ url: URL) { lock.lock(); requestedHooks[url.absoluteString, default: 0] += 1; lock.unlock() }
    func sourceHook(_ url: URL, cancelled: Bool) {
        lock.lock(); defer { lock.unlock() }
        if cancelled { cancelledSourceHooks.insert(url.absoluteString) }
    }
    func hookAudit(_ url: URL) -> (requested: Int, cancelled: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (requestedHooks[url.absoluteString, default: 0], cancelledSourceHooks.contains(url.absoluteString))
    }
    func stored(_ url: URL, alreadyReady: Bool) {
        lock.lock(); defer { lock.unlock() }
        rawStores[url.absoluteString, default: 0] += 1
        if alreadyReady { storedAfterReady.insert(url.absoluteString) }
    }
    func storeAudit(_ url: URL) -> (count: Int, afterReady: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (rawStores[url.absoluteString, default: 0], storedAfterReady.contains(url.absoluteString))
    }
    func start(_ value: ControlledThumbnailProtocol) {
        lock.lock(); defer { lock.unlock() }
        let key = value.request.url!.absoluteString
        requests[key, default: []].append(value)
        starts[key, default: 0] += 1
    }
    func stop(_ value: ControlledThumbnailProtocol) {
        lock.lock(); defer { lock.unlock() }
        let key = value.request.url!.absoluteString
        requests[key]?.removeAll { $0 === value }
        stops[key, default: 0] += 1
    }
    func count(_ url: URL, stopped: Bool = false) -> Int {
        lock.lock(); defer { lock.unlock() }
        return (stopped ? stops : starts)[url.absoluteString, default: 0]
    }
    func pendingRequests(_ url: URL) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests[url.absoluteString, default: []].map(\.request)
    }
    func deliver(_ url: URL, data: Data, status: Int = 200) {
        lock.lock()
        let pending = requests.removeValue(forKey: url.absoluteString) ?? []
        lock.unlock()
        for value in pending {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            value.client?.urlProtocol(value, didReceive: response, cacheStoragePolicy: .notAllowed)
            value.client?.urlProtocol(value, didLoad: data)
            value.client?.urlProtocolDidFinishLoading(value)
        }
    }
}
nonisolated private final class ControlledThumbnailProtocol: URLProtocol, @unchecked Sendable {
    static let state = ProtocolState()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "thumbnail.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.state.start(self) }
    override func stopLoading() { Self.state.stop(self) }
}

extension OnlineImageThumbnailRequestCoordinator {
    fileprivate func consumerCount(_ url: URL) -> Int { inFlight[url.absoluteString]?.consumers.count ?? 0 }
    fileprivate func schedulerForAudit() -> OnlineImageThumbnailRequestScheduler { scheduler }
}

extension OnlineImageThumbnailRequestScheduler {
    fileprivate func auditState() -> (Int, Int, Int, Int) {
        (active.values.filter { $0 == .visible }.count, active.values.filter { $0 == .prefetch }.count,
         waiting.filter { $0.priority == .visible }.count, waiting.filter { $0.priority == .prefetch }.count)
    }
    fileprivate func occupy(_ id: UUID, priority: OnlineImageThumbnailRequestPriority) async {
        _ = await acquire(id: id, priority: priority)
    }
    fileprivate func vacate(_ id: UUID) { release(id: id) }
}

extension OnlineImageThumbnailCache {
    fileprivate func hasDiskEntry(_ resource: URL) -> Bool { FileManager.default.fileExists(atPath: cacheFile(for: resource).path) }
    fileprivate func seedScopedRaw(_ request: OnlineImageThumbnailRequest, data: Data) {
        _ = register(request)
        store(ThumbnailEncodedSource(data), for: request.cacheURL, generation: cacheGeneration, scopeID: request.scopeID)
    }
    fileprivate func evictRawMemory(_ resource: URL) { memCache.removeObject(forKey: resource.absoluteString as NSString) }
    fileprivate func evictRaw(_ resource: URL) {
        evictRawMemory(resource)
        try? FileManager.default.removeItem(at: cacheFile(for: resource))
    }
    fileprivate func scopeAudit(_ id: String, resource: URL) -> (count: Int, receipts: Int, contains: Bool) {
        (scopes.count, scopes[id]?.urls.count ?? 0, scopes[id]?.urls.contains(resource) == true)
    }
    fileprivate func compactScopeThroughRealStores(_ requests: [OnlineImageThumbnailRequest], data: Data) {
        // Raw-memory eviction is controlled, as in diskReadContract below.
        // Scope insertion, threshold compaction, filenames and disk publication
        // all run through their production bodies.
        for request in requests {
            seedScopedRaw(request, data: data)
            evictRawMemory(request.cacheURL)
        }
    }
    fileprivate func allDiskEntriesExist(_ resources: [URL]) -> Bool { resources.allSatisfy(hasDiskEntry) }
    fileprivate func noDiskEntriesExist(_ resources: [URL]) -> Bool { resources.allSatisfy { !hasDiskEntry($0) } }
    fileprivate func drainDecodeQueue() async { await preparedImages.drainDecodeQueue() }
    fileprivate func holdActor(_ entered: DispatchSemaphore, release: DispatchSemaphore) {
        holdProbe(entered, release: release)
    }
    nonisolated fileprivate func resumeDecodeWhileActorHeld() { preparedImages.suspendDecodeQueue(false) }
    nonisolated fileprivate func prepareTasksWhileActorHeld() -> Int { preparedImages.taskCount() }
    nonisolated fileprivate func prepareAuditWhileActorHeld() -> (requests: Int, consumers: Int, concurrency: Int, promoted: Int) {
        preparedImages.decodeAudit()
    }
    fileprivate func evictReady(_ url: URL) { preparedImages.evictReady(url.absoluteString) }
    fileprivate func diskReadContract() throws {
        let resource = url("disk-read")
        let file = cacheFile(for: resource)
        let data = Data("disk snapshot".utf8)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try expect(file.lastPathComponent == "aHR0cHM6Ly90aHVtYm5haWwudGVzdC9kaXNrLXJlYWQ=", "legacy padding changed")
        let escaped = url("~ab?x=1")
        let legacy = cacheDir.appendingPathComponent("aHR0cHM6Ly90aHVtYm5haWwudGVzdC9-YWI_eD0x")
        try data.write(to: legacy)
        try expect(cachedEncodedSource(for: escaped)?.data == data, "legacy disk keys with both substitutions must still load")
        try FileManager.default.removeItem(at: legacy)
        memCache.removeObject(forKey: escaped.absoluteString as NSString)
        try expect(cachedEncodedSource(for: resource) == nil, "missing disk cache must miss")
        try data.write(to: file)
        let disk = cachedEncodedSource(for: resource)
        try expect(disk?.data == data, "fresh disk cache must load")
        try FileManager.default.removeItem(at: file)
        try expect(disk != nil && cachedEncodedSource(for: resource) === disk,
            "warm compressed bytes rebuilt their encoded identity after the disk file disappeared")
        try data.write(to: file)
        memCache.removeObject(forKey: resource.absoluteString as NSString)
        let reopened = cachedEncodedSource(for: resource)
        try expect(reopened != nil && reopened !== disk && reopened?.signature == disk?.signature,
            "a separate disk receipt for the same bytes changed the decode identity")
        try FileManager.default.removeItem(at: file)
        memCache.removeObject(forKey: resource.absoluteString as NSString)
        try expect(cachedEncodedSource(for: resource) == nil, "missing disk cache must not survive memory eviction")
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-maxAge - 1)],
                                             ofItemAtPath: file.path)
        try expect(cachedEncodedSource(for: resource) == nil, "expired disk cache must miss")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try expect(cachedEncodedSource(for: resource) == nil, "unreadable cache entry must miss")
        try FileManager.default.removeItem(at: file)
    }
    fileprivate func suspendDecodeQueue(_ value: Bool) { preparedImages.suspendDecodeQueue(value) }
    fileprivate func decodeAudit() -> (requests: Int, consumers: Int, concurrency: Int, promoted: Int) {
        preparedImages.decodeAudit()
    }
}

nonisolated private enum Failure: Error { case assertion(String) }
nonisolated private func expect(_ condition: Bool, _ label: String) throws {
    if !condition { throw Failure.assertion(label) }
}
nonisolated private func eventually(_ label: String, _ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<3000 {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    throw Failure.assertion("timed out: " + label)
}
nonisolated private func thumbnailTarget(_ width: Int) -> ThumbnailRequest {
    ThumbnailRequest(width: width, height: width * 9 / 16, mode: .fit)
}
nonisolated private func url(_ name: String) -> URL { URL(string: "https://thumbnail.test/" + name)! }
nonisolated private func wasSignalled(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now()) == .success
}
nonisolated private func holdProbe(_ entered: DispatchSemaphore, release: DispatchSemaphore) {
    entered.signal(); release.wait()
}

@main private struct OnlineImageThumbnailSchedulingHarness {
    static func coordinator() -> OnlineImageThumbnailRequestCoordinator {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledThumbnailProtocol.self]
        return OnlineImageThumbnailRequestCoordinator(session: WallpaperNetworkSession(URLSession(configuration: config)))
    }
    static func pngData(width: Int = 1600, height: Int = 900) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return bitmap.representation(using: .png, properties: [:])!
    }
    static func leases() async throws {
        let coordinator = coordinator()
        let resource = url("leases")
        let first = Task { await coordinator.loadEncodedSource(for: .init(url: resource), priority: .prefetch, generation: 0) }
        try await eventually("first started") { ControlledThumbnailProtocol.state.count(resource) == 1 }
        let second = Task { await coordinator.loadEncodedSource(for: .init(url: resource), priority: .visible, generation: 0) }
        try await eventually("both consumers") { await coordinator.consumerCount(resource) == 2 }
        first.cancel()
        try expect(await first.value == nil, "cancelled consumer must return without waiting for shared HTTP")
        try expect(ControlledThumbnailProtocol.state.count(resource, stopped: true) == 0,
            "one consumer cancellation terminated another consumer")
        ControlledThumbnailProtocol.state.deliver(resource, data: Data([7]))
        try expect(await second.value?.data == Data([7]), "remaining consumer lost shared result")
        try expect(ControlledThumbnailProtocol.state.count(resource) == 1, "same URL requested twice")

        let sharedURL = url("shared-encoded-receipt")
        let preload = Task { await coordinator.loadEncodedSource(for: .init(url: sharedURL), priority: .prefetch, generation: 0) }
        let visible = Task { await coordinator.loadEncodedSource(for: .init(url: sharedURL), priority: .visible, generation: 0) }
        try await eventually("both consumers join the HTTP receipt") { await coordinator.consumerCount(sharedURL) == 2 }
        try await eventually("one request started") { ControlledThumbnailProtocol.state.count(sharedURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(sharedURL, data: Data([7, 8]))
        let (receipt, peer) = await (preload.value, visible.value)
        try expect(receipt?.data == Data([7, 8]) && receipt === peer,
            "coalesced consumers received separate encoded identities")

        // One response is shared even after many leaves concurrently join and
        // half withdraw. All remaining consumers get the same immutable receipt.
        let cohortURL = url("shared-cohort")
        let cohort = (0..<48).map { index in
            Task { await coordinator.loadEncodedSource(for: .init(url: cohortURL),
                priority: index % 3 == 0 ? .visible : .prefetch, generation: 0) }
        }
        try await eventually("all consumers join one pending request") {
            let count = await coordinator.consumerCount(cohortURL)
            return count == cohort.count && ControlledThumbnailProtocol.state.count(cohortURL) == 1
        }
        for index in cohort.indices where index.isMultiple(of: 2) { cohort[index].cancel() }
        for index in cohort.indices where index.isMultiple(of: 2) {
            try expect(await cohort[index].value == nil, "cancelled member of shared cohort received data")
        }
        try expect(await coordinator.consumerCount(cohortURL) == 24, "cancelled cohort held the other consumers")
        ControlledThumbnailProtocol.state.deliver(cohortURL, data: Data([4, 9]))
        let cohortReceipt = await cohort[1].value
        try expect(cohortReceipt?.data == Data([4, 9]), "live cohort had no response")
        for index in cohort.indices where !index.isMultiple(of: 2) {
            try expect(await cohort[index].value === cohortReceipt, "cohort got different encoded response lease")
        }
        try expect(await coordinator.consumerCount(cohortURL) == 0
            && ControlledThumbnailProtocol.state.count(cohortURL) == 1, "cohort did not retire its sole request")

        let lastURL = url("last-consumer")
        let last = Task { await coordinator.loadEncodedSource(for: .init(url: lastURL), priority: .visible, generation: 0) }
        try await eventually("last started") { ControlledThumbnailProtocol.state.count(lastURL) == 1 }
        last.cancel()
        try expect(await last.value == nil, "last cancellation did not return")
        try await eventually("HTTP cancelled") { ControlledThumbnailProtocol.state.count(lastURL, stopped: true) == 1 }
        let retry = Task { await coordinator.loadEncodedSource(for: .init(url: lastURL), priority: .visible, generation: 0) }
        try await eventually("retry started") { ControlledThumbnailProtocol.state.count(lastURL) == 2 }
        ControlledThumbnailProtocol.state.deliver(lastURL, data: Data([9]))
        try expect(await retry.value?.data == Data([9]), "cancelled request poisoned later retry")
    }
    static func scheduler() async throws {
        let scheduler = OnlineImageThumbnailRequestScheduler()
        let first = UUID(), second = UUID(), promotion = UUID()
        await scheduler.occupy(first, priority: .visible)
        await scheduler.occupy(second, priority: .visible)
        let cancelled = Task { await scheduler.run(priority: .prefetch) { 11 } }
        let promoted = Task { await scheduler.run(id: promotion, priority: .prefetch) { 13 } }
        try await eventually("queued prefetch") { await scheduler.auditState().3 == 2 }
        cancelled.cancel()
        try expect(await cancelled.value == nil, "cancelled queue executed an obsolete operation")
        await scheduler.promote(promotion)
        try await eventually("promoted pending") { await scheduler.auditState().2 == 1 }
        await scheduler.vacate(first)
        try expect(await promoted.value == 13, "promoted work waited for all visible permits to drain")
        await scheduler.vacate(second)
        try expect(await scheduler.auditState() == (0, 0, 0, 0), "permits leaked")
        let activeVisible = UUID(), activePrefetch = UUID()
        await scheduler.occupy(activeVisible, priority: .visible)
        let neighbor = Task { await scheduler.occupy(activePrefetch, priority: .prefetch) }
        try await eventually("unused slot serves one neighboring thumbnail") { await scheduler.auditState() == (1, 1, 0, 0) }
        await neighbor.value
        let secondVisible = UUID()
        await scheduler.occupy(secondVisible, priority: .visible)
        let visible = Task { await scheduler.run(priority: .visible) { 17 } }
        let nextPrefetch = Task { await scheduler.run(priority: .prefetch) { 19 } }
        try await eventually("existing two-visible and one-prefetch limits bound both queues") { await scheduler.auditState() == (2, 1, 1, 1) }
        await scheduler.vacate(activeVisible)
        try expect(await visible.value == 17, "prefetch stole the queued visible slot")
        try expect(await scheduler.auditState() == (1, 1, 0, 1), "a second prefetch ran beside the first")
        await scheduler.vacate(secondVisible)
        await scheduler.vacate(activePrefetch)
        try expect(await nextPrefetch.value == 19, "prefetch did not resume after the active neighbor")
        try expect(await scheduler.auditState() == (0, 0, 0, 0), "mixed permits leaked")
        let fullA = UUID(), fullB = UUID(), firstQueued = UUID(), secondQueued = UUID(), nextVisible = UUID()
        await scheduler.occupy(fullA, priority: .visible)
        await scheduler.occupy(fullB, priority: .visible)
        let older = Task { await scheduler.occupy(firstQueued, priority: .prefetch) }
        try await eventually("older neighbor queues first") { await scheduler.auditState() == (2, 0, 0, 1) }
        let younger = Task { await scheduler.occupy(secondQueued, priority: .prefetch) }
        try await eventually("younger neighbor queues second") { await scheduler.auditState() == (2, 0, 0, 2) }
        let immediate = Task { await scheduler.occupy(nextVisible, priority: .visible) }
        try await eventually("visible waits behind two neighbors") { await scheduler.auditState() == (2, 0, 1, 2) }
        await scheduler.vacate(fullA)
        await immediate.value
        try expect(await scheduler.auditState() == (2, 0, 0, 2), "queued visible work must move ahead of both neighbors")
        await scheduler.vacate(fullB)
        await older.value
        try expect(await scheduler.auditState() == (1, 1, 0, 1), "the oldest prefetch must take the permitted spare slot")
        await scheduler.vacate(firstQueued)
        await younger.value
        await scheduler.vacate(secondQueued)
        await scheduler.vacate(nextVisible)
        try expect(await scheduler.auditState() == (0, 0, 0, 0), "queued permit order must leave no outstanding work")
    }
    static func decode() async throws {
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator())
        await cache.clearAll()
        await cache.suspendDecodeQueue(true)
        let generation = await cache.publicationGeneration()
        let data = pngData(), resource = url("decode")
        await cache.store(ThumbnailEncodedSource(data), for: resource, generation: generation)
        let first = Task { await cache.image(for: resource, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("queued first decode") { await cache.decodeAudit().requests == 1 }
        let second = Task { await cache.image(for: resource, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("joined decode") { await cache.decodeAudit().consumers == 2 }
        let audit = await cache.decodeAudit()
        try expect(audit.requests == 1 && audit.concurrency > 0 && audit.concurrency <= 2 && audit.promoted == 1,
            "decode did not coalesce, bound, or promote")
        first.cancel()
        try expect(await first.value == nil, "cancelled decode consumer waited on suspended queue")
        try expect(await cache.decodeAudit().requests == 1, "one cancellation removed live shared decode")
        await cache.suspendDecodeQueue(false)
        try expect(await second.value != nil, "remaining decode consumer lost result")
        try expect(cache.readyImage(for: resource, request: thumbnailTarget(256)) != nil, "ready pixels not published")

        await cache.suspendDecodeQueue(true)
        await cache.store(ThumbnailEncodedSource(data), for: url("clear-decode"), generation: generation)
        let stale = Task { await cache.image(for: url("clear-decode"), request: thumbnailTarget(512), priority: .prefetch) }
        try await eventually("stale decode queued") { await cache.decodeAudit().requests == 1 }
        await cache.clearAll()
        try expect(await stale.value == nil, "clear did not release suspended decode consumer")
        await cache.suspendDecodeQueue(false)
        try expect(await cache.cachedEncodedSource(for: url("clear-decode")) == nil, "clear stale decode wrote raw cache")
    }
    static func preparationPolicy() async throws {
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator())
        await cache.clearAll()
        let resource = url("corrupt-cache-fallback"), data = pngData()
        let generation = await cache.publicationGeneration()
        await cache.store(ThumbnailEncodedSource(Data([1, 2, 3])), for: resource, generation: generation)
        let repaired = Task { await cache.image(for: resource, request: thumbnailTarget(512), priority: .visible) }
        try await eventually("corrupt raw cache falls back to HTTP once") { ControlledThumbnailProtocol.state.count(resource) == 1 }
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        let image = await repaired.value
        try expect(image != nil && cache.readyImage(for: resource, request: thumbnailTarget(512)) === image,
            "corrupt optional raw cache masked a valid HTTP image")
        try expect(await cache.cachedEncodedSource(for: resource)?.data == data, "ready publication preceded successful raw publication")
        try expect(await cache.image(for: resource, request: thumbnailTarget(256), priority: .visible) === image
            && cache.hasReadyImage(for: resource, request: thumbnailTarget(256))
            && ControlledThumbnailProtocol.state.count(resource) == 1, "compatible smaller request repeated HTTP/decode")
        let badURL = url("invalid-http-data")
        let bad = Task { await cache.image(for: badURL, request: thumbnailTarget(512), priority: .visible) }
        try await eventually("bad data HTTP starts") { ControlledThumbnailProtocol.state.count(badURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(badURL, data: Data([3, 2, 1]))
        try expect(await bad.value == nil, "invalid HTTP bytes became ready pixels")
        try expect(await cache.cachedEncodedSource(for: badURL) == nil && !cache.hasReadyImage(for: badURL, request: thumbnailTarget(512)),
            "invalid HTTP bytes persisted before successful preparation")

        await cache.suspendDecodeQueue(true)
        let knownURL = url("known-data-identity")
        await cache.store(ThumbnailEncodedSource(data), for: knownURL, generation: generation)
        let red = Task { await cache.image(for: knownURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("first known Data queued") { await cache.decodeAudit().requests == 1 }
        let replacement = pngData(width: 64, height: 36)
        await cache.store(ThumbnailEncodedSource(replacement), for: knownURL, generation: generation)
        let blue = Task { await cache.image(for: knownURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("different known Data cannot join old input") { await cache.decodeAudit().requests == 2 }
        let queuedURL = url("third-short-decode")
        await cache.store(ThumbnailEncodedSource(data), for: queuedURL, generation: generation)
        let third = Task { await cache.image(for: queuedURL, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("third short decode waits in the same owner") { await cache.decodeAudit().requests == 3 }
        let audit = await cache.decodeAudit()
        try expect(audit.concurrency == 2 && audit.consumers == 3, "known-data preparation bypassed the original two decode slots")
        await cache.suspendDecodeQueue(false)
        try expect(await red.value?.size == NSSize(width: 256, height: 144), "first known input received replacement data")
        try expect(await blue.value?.size == NSSize(width: 64, height: 36), "replacement known input received old pixels")
        try expect(await third.value != nil, "queued short decode lost its bounded slot")
        try expect(await cache.cachedEncodedSource(for: knownURL)?.data == replacement, "cached-data decode rewrote an older raw version")

        await cache.suspendDecodeQueue(true)
        let joinURL = url("cached-creator-http-join")
        await cache.store(ThumbnailEncodedSource(data), for: joinURL, generation: generation)
        let storesBefore = ControlledThumbnailProtocol.state.storeAudit(joinURL).count
        let cachedCreator = Task { await cache.image(for: joinURL, request: thumbnailTarget(512), priority: .prefetch) }
        try await eventually("cached creator registers before raw eviction") { await cache.decodeAudit().requests == 1 }
        await cache.evictRaw(joinURL)
        let httpJoin = Task { await cache.image(for: joinURL, request: thumbnailTarget(512), priority: .visible) }
        try await eventually("same-data HTTP join fetched missing raw") { ControlledThumbnailProtocol.state.count(joinURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(joinURL, data: data)
        try await eventually("HTTP consumer joins cached creator") { await cache.decodeAudit().consumers == 2 }
        await cache.suspendDecodeQueue(false)
        let joinedImage = await cachedCreator.value
        let joinedHTTP = await httpJoin.value
        try expect(joinedImage != nil && joinedHTTP === joinedImage,
            "cached creator and same-data HTTP join lost shared result")
        let stores = ControlledThumbnailProtocol.state.storeAudit(joinURL)
        try expect(stores.count - storesBefore == 1 && !stores.afterReady,
            "same-data successful source was missing, duplicated, or stored after ready publication")
        try expect(await cache.cachedEncodedSource(for: joinURL)?.data == data && cache.readyImage(for: joinURL, request: thumbnailTarget(512)) === joinedImage,
            "same-data HTTP join did not ensure raw before ready")

        let oldRawURL = url("cached-old-must-not-rewrite-new-HTTP-or-ready-image")
        await cache.store(ThumbnailEncodedSource(data), for: oldRawURL, generation: generation)
        let rawBefore = ControlledThumbnailProtocol.state.storeAudit(oldRawURL).count
        let oldEntered = DispatchSemaphore(value: 0), oldRelease = DispatchSemaphore(value: 0)
        defer { oldRelease.signal(); ControlledThumbnailProtocol.state.releaseInputHold() }
        ControlledThumbnailProtocol.state.holdInput(oldRawURL.absoluteString, data: data, entered: oldEntered, release: oldRelease)
        let cachedOld = Task { await cache.image(for: oldRawURL, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("cached A decoded but held before publication") { wasSignalled(oldEntered) }
        await cache.evictRaw(oldRawURL)
        let freshHTTP = Task { await cache.image(for: oldRawURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("new HTTP B after raw eviction") { ControlledThumbnailProtocol.state.count(oldRawURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(oldRawURL, data: replacement)
        let newImage = await freshHTTP.value
        try expect(newImage?.size == NSSize(width: 64, height: 36), "new HTTP input joined old cached Data")
        try expect(await cache.cachedEncodedSource(for: oldRawURL)?.data == replacement, "HTTP B did not store before its final callback")
        oldRelease.signal()
        try expect(await cachedOld.value?.size == NSSize(width: 256, height: 144), "cached A lost its independent old input")
        ControlledThumbnailProtocol.state.releaseInputHold()
        try expect(await cache.cachedEncodedSource(for: oldRawURL)?.data == replacement
            && ControlledThumbnailProtocol.state.storeAudit(oldRawURL).count - rawBefore == 1,
            "late cached A rewrote newer HTTP B raw data")
        let sameCrop = thumbnailTarget(256)
        try expect(cache.readyImage(for: oldRawURL, request: sameCrop) === newImage,
            "late cached A replaced the decoded warm result of accepted HTTP B")
        try expect(await cache.image(for: oldRawURL, request: sameCrop, priority: .visible) === newImage
            && ControlledThumbnailProtocol.state.count(oldRawURL) == 1,
            "the next visible consumer took stale decoded pixels or needlessly repeated HTTP")

        let warmStore = ThumbnailCache(namespace: "online-held-warm-" + UUID().uuidString)
        for operation in ["clear", "prefix"] {
            let key = "held-warm/" + operation
            var firstWarm: NSImage?
            for await value in warmStore.prepare(ThumbnailEncodedSource(data), forKey: key, request: thumbnailTarget(512)) { firstWarm = value }
            try expect(firstWarm != nil, "warm lifecycle setup failed")
            let enteredWarm = DispatchSemaphore(value: 0), releaseWarm = DispatchSemaphore(value: 0)
            defer { releaseWarm.signal() }
            let warming = Task { () -> NSImage? in
                for await value in warmStore.prepare(ThumbnailEncodedSource(data), forKey: key, request: thumbnailTarget(512), beforePublication: {
                    holdProbe(enteredWarm, release: releaseWarm); return true
                }) { return value }
                return nil
            }
            try await eventually("warm successful-source hook held") { wasSignalled(enteredWarm) }
            if operation == "clear" { warmStore.clearAll(cancelInFlight: true) }
            else { warmStore.removeImages(withKeyPrefix: "held-warm/", cancelInFlight: true) }
            try expect(await warming.value == nil, "clear/prefix did not terminate held warm stream")
            releaseWarm.signal()
            try expect(warmStore.cachedImage(forKey: key, request: thumbnailTarget(512)) == nil,
                "held warm hook refilled invalidated ready pixels")
            var nextWarm: NSImage?
            for await value in warmStore.prepare(ThumbnailEncodedSource(data), forKey: key, request: thumbnailTarget(512)) { nextWarm = value }
            try expect(nextWarm != nil, "fresh request joined an invalidated warm hook")
        }

        await cache.suspendDecodeQueue(true)
        let heldURL = url("cancel-before-raw-hook")
        let held = Task { await cache.image(for: heldURL, request: thumbnailTarget(512), priority: .visible) }
        try await eventually("held raw-hook HTTP") { ControlledThumbnailProtocol.state.count(heldURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(heldURL, data: data)
        try await eventually("held raw-hook registered synchronously") { await cache.decodeAudit().requests == 1 }
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let blocker = Task.detached { await cache.holdActor(entered, release: release) }
        try await eventually("actor held before source publication") { wasSignalled(entered) }
        cache.resumeDecodeWhileActorHeld()
        try await eventually("successful decode waits at actor hook") {
            cache.prepareTasksWhileActorHeld() == 1 && ControlledThumbnailProtocol.state.hookAudit(heldURL).requested == 1
        }
        held.cancel()
        try await eventually("last consumer revoked before raw hook") { cache.prepareAuditWhileActorHeld().requests == 0 }
        release.signal()
        await blocker.value
        try expect(await held.value == nil, "cancelled last consumer received held preparation")
        try expect(ControlledThumbnailProtocol.state.hookAudit(heldURL).cancelled,
            "cancelled successful-source action never exercised the actor cancellation guard")
        await cache.drainDecodeQueue()
        try expect(await cache.cachedEncodedSource(for: heldURL) == nil && !cache.hasReadyImage(for: heldURL, request: thumbnailTarget(512)),
            "cancelled pre-publication hook wrote raw or ready data")
        await cache.clearAll()
    }

    static func prefetchedVisibleReuse() async throws {
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator())
        await cache.clearAll()
        let resource = url("prefetched-visible-reuse"), data = pngData()
        let prefetch = Task { await cache.image(for: resource, request: thumbnailTarget(512), priority: .prefetch) }
        try await eventually("neighbor thumbnail HTTP") { ControlledThumbnailProtocol.state.count(resource) == 1 }
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        let image = await prefetch.value
        try expect(image != nil && cache.readyImage(for: resource, request: thumbnailTarget(512)) === image,
            "neighbor did not publish ready pixels for the card's same tier")
        let before = await cache.decodeAudit()
        let visible = await cache.image(for: resource, request: thumbnailTarget(512), priority: .visible)
        try expect(visible === image && ControlledThumbnailProtocol.state.count(resource) == 1,
            "visible same-tier consumer refetched an already prefetched thumbnail")
        try expect(await cache.decodeAudit().requests == before.requests, "warm visible consumer scheduled another decode")
        await cache.clearAll()
    }
    static func fullRequestEpoch() async throws {
        let coordinator = coordinator(), cache = OnlineImageThumbnailCache(requestCoordinator: coordinator)
        await cache.clearAll()
        let resource = url("clear-network"), data = pngData()
        let old = Task { await cache.image(for: resource, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("old HTTP") { ControlledThumbnailProtocol.state.count(resource) == 1 }
        await cache.clearAll()
        try await eventually("retired HTTP is detached before late delivery") { ControlledThumbnailProtocol.state.count(resource, stopped: true) == 1 }
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        try expect(await old.value == nil, "late HTTP request crossed cache clear epoch")
        try expect(await cache.cachedEncodedSource(for: resource) == nil, "late HTTP repopulated raw cache")
        try expect(cache.readyImage(for: resource, request: thumbnailTarget(256)) == nil, "late HTTP repopulated decoded cache")
        let fresh = Task { await cache.image(for: resource, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("fresh HTTP") { ControlledThumbnailProtocol.state.count(resource) == 2 }
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        try expect(await fresh.value != nil, "fresh request failed after clear")
        try expect(await cache.cachedEncodedSource(for: resource)?.data == data, "fresh request did not persist")
        await cache.clearAll()

        let sameURL = url("clear-while-network-held"), freshData = pngData(width: 800, height: 450)
        let state = ControlledThumbnailProtocol.state
        let prior = Task { await cache.image(for: sameURL, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("old transport held") { state.count(sameURL) == 1 }
        let oldPeer = Task { await cache.image(for: sameURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("both old waiters share one transport") { await coordinator.consumerCount(sameURL) == 2 }
        await cache.clearAll()
        let current = Task { await cache.image(for: sameURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("new transport while old reply was never delivered") { state.count(sameURL) == 2 }
        try await eventually("old transport actually cancelled") { state.count(sameURL, stopped: true) == 1 }
        let priorResult = await prior.value, peerResult = await oldPeer.value
        try expect(priorResult == nil && peerResult == nil, "clear left a retired network waiter attached")
        state.deliver(sameURL, data: freshData)
        try expect(await current.value != nil, "fresh thumbnail did not arrive while the old reply stayed retired")
        try expect(await cache.cachedEncodedSource(for: sameURL)?.data == freshData,
            "fresh lookup adopted the cleared HTTP producer")
        await cache.clearAll()
    }
    static func scopes() async throws {
        let coordinator = coordinator()
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator)
        await cache.clearAll()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledThumbnailProtocol.self]
        let transport = WallpaperNetworkSession(URLSession(configuration: config))
        defer { transport.retire() }
        let resource = url("scoped-shared"), other = url("scope-unrelated"), data = pngData()
        let a = OnlineImageThumbnailRequest(url: resource, scopeID: "account-A-fixture", session: transport,
            referer: URL(string: "https://www.pixiv.net/artworks/1"))
        let b = OnlineImageThumbnailRequest(url: resource, scopeID: "account-B-fixture", session: transport,
            referer: URL(string: "https://www.pixiv.net/artworks/2"))
        try expect(OnlineImageThumbnailRequest(url: resource).cacheURL == resource, "anonymous URL key changed")
        try expect(a.cacheURL != resource && a.cacheURL != b.cacheURL
            && !a.cacheURL.absoluteString.contains("account-A-fixture")
            && !a.cacheURL.absoluteString.contains("pixiv"), "scope key exposes source/session text or aliases another scope")
        let invalid = OnlineImageThumbnailRequest(url: resource, scopeID: "missing-transport")
        try expect(await cache.image(for: invalid, request: thumbnailTarget(256), priority: .visible) == nil,
            "scoped request used default transport")
        try expect(ControlledThumbnailProtocol.state.count(resource) == 0, "invalid transport reached network")

        let unaffected = Task { await cache.image(for: other, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("unrelated request") { ControlledThumbnailProtocol.state.count(other) == 1 }
        ControlledThumbnailProtocol.state.deliver(other, data: data)
        try expect(await unaffected.value != nil, "anonymous image did not load")
        let first = Task { await cache.image(for: a, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("scope A") { ControlledThumbnailProtocol.state.count(resource) == 1 }
        let joined = Task { await cache.image(for: a, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("scope A shares producer") { await coordinator.consumerCount(a.cacheURL) == 2 }
        first.cancel()
        try expect(await first.value == nil, "scoped consumer did not cancel independently")
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        try expect(await joined.value != nil, "remaining scoped consumer lost result")
        let secondScope = Task { await cache.image(for: b, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("scope B uses separate producer") { ControlledThumbnailProtocol.state.count(resource) == 2 }
        let pending = ControlledThumbnailProtocol.state.pendingRequests(resource)
        try expect(pending.first?.value(forHTTPHeaderField: "Referer") == b.referer?.absoluteString,
            "source Referer missing from explicit transport")
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        try expect(await secondScope.value != nil, "second scope failed")
        try expect(cache.readyImage(for: a, request: thumbnailTarget(256)) != nil && cache.readyImage(for: b, request: thumbnailTarget(256)) != nil,
            "scoped ready pixels missing")
        try expect(cache.readyImage(for: resource, request: thumbnailTarget(256)) == nil, "scoped image leaked to anonymous URL key")
        try expect(await cache.image(for: a, request: thumbnailTarget(256), priority: .visible) != nil
            && ControlledThumbnailProtocol.state.count(resource) == 2, "scoped warm hit refetched")
        let aFile = await cache.hasDiskEntry(a.cacheURL), bFile = await cache.hasDiskEntry(b.cacheURL)
        try expect(aFile && bFile, "scoped raw data not persisted")
        let generation = await cache.publicationGeneration()
        await cache.invalidate(scopeID: "account-A-fixture")
        try expect(await cache.publicationGeneration() == generation, "scope invalidation cleared global generation")
        try expect(cache.readyImage(for: a, request: thumbnailTarget(256)) == nil
            && cache.readyImage(for: b, request: thumbnailTarget(256)) != nil
            && cache.readyImage(for: other, request: thumbnailTarget(256)) != nil, "scope invalidation crossed sources")
        let oldRaw = await cache.cachedEncodedSource(for: a.cacheURL)?.data
        let oldFile = await cache.hasDiskEntry(a.cacheURL), survivingFile = await cache.hasDiskEntry(b.cacheURL)
        try expect(oldRaw == nil && !oldFile && survivingFile, "scope disk/raw invalidation crossed sources or left old data")

        await cache.suspendDecodeQueue(true)
        let staleDecode = Task { await cache.image(for: a, request: thumbnailTarget(512), priority: .visible) }
        try await eventually("scope A fresh producer") { ControlledThumbnailProtocol.state.count(resource) == 3 }
        ControlledThumbnailProtocol.state.deliver(resource, data: data)
        try await eventually("scope A suspended decode") { await cache.decodeAudit().requests == 1 }
        await cache.invalidate(scopeID: "account-A-fixture")
        try expect(await staleDecode.value == nil, "revoked scoped decode delivered pixels")
        await cache.suspendDecodeQueue(false)
        try expect(cache.readyImage(for: a, request: thumbnailTarget(512)) == nil
            && cache.readyImage(for: b, request: thumbnailTarget(256)) != nil, "stale decode republished or removed other scope")

        let staleNetwork = Task { await cache.image(for: a, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("scope A pending network") { ControlledThumbnailProtocol.state.count(resource) == 4 }
        let stoppedBeforeInvalidation = ControlledThumbnailProtocol.state.count(resource, stopped: true)
        await cache.invalidate(scopeID: "account-A-fixture")
        try expect(await staleNetwork.value == nil, "scope network cancellation did not release consumer")
        try await eventually("scope transport cancelled") {
            ControlledThumbnailProtocol.state.count(resource, stopped: true) > stoppedBeforeInvalidation
        }
        try expect(cache.readyImage(for: b, request: thumbnailTarget(256)) != nil, "scope network cancellation removed another scope")
        await cache.clearAll()
    }

    static func scopeIndexCompaction() async throws {
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator())
        await cache.clearAll()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledThumbnailProtocol.self]
        let transport = WallpaperNetworkSession(URLSession(configuration: config))
        defer { transport.retire() }
        let scope = "compaction-A-fixture", otherScope = "compaction-B-fixture"
        func scoped(_ name: String, _ id: String) -> OnlineImageThumbnailRequest {
            OnlineImageThumbnailRequest(url: url(name), scopeID: id, session: transport,
                referer: URL(string: "https://www.pixiv.net/"))
        }
        let original = scoped("compaction-original", scope)
        let neighbor = scoped("compaction-neighbor", otherScope)
        let anonymous = url("compaction-anonymous")
        let data = pngData(), freshData = pngData(width: 64, height: 36)
        await cache.seedScopedRaw(original, data: data)
        try expect(await cache.image(for: original, request: thumbnailTarget(256), priority: .visible) != nil,
            "first scoped pixel tier did not decode")
        try expect(await cache.image(for: original, request: thumbnailTarget(512), priority: .visible) != nil,
            "second scoped pixel tier did not decode")
        await cache.evictRawMemory(original.cacheURL)
        let fillers = (0..<600).map { scoped("compaction-filler-\($0)", scope) }
        await cache.compactScopeThroughRealStores(fillers, data: data)
        let audit = await cache.scopeAudit(scope, resource: original.cacheURL)
        try expect(audit.receipts <= 1 && !audit.contains,
            "scope raw receipts retained evicted history beyond the compaction threshold")
        let oldFiles = [original.cacheURL] + fillers.map(\.cacheURL)
        try expect(await cache.allDiskEntriesExist(oldFiles),
            "metadata compaction must not delete real disk entries")
        try expect(cache.readyImage(for: original, request: thumbnailTarget(256)) != nil
            && cache.readyImage(for: original, request: thumbnailTarget(512)) != nil,
            "raw receipt compaction unexpectedly discarded resident decoded tiers")

        await cache.seedScopedRaw(neighbor, data: data)
        try expect(await cache.image(for: neighbor, request: thumbnailTarget(256), priority: .visible) != nil,
            "neighbor scope did not warm")
        let generation = await cache.publicationGeneration()
        await cache.store(ThumbnailEncodedSource(data), for: anonymous, generation: generation)
        try expect(await cache.image(for: anonymous, request: thumbnailTarget(256), priority: .visible) != nil,
            "anonymous source did not warm")
        await cache.suspendDecodeQueue(true)
        let lateRequest = fillers[0]
        let stale = Task { await cache.image(for: lateRequest, request: thumbnailTarget(1200), priority: .visible) }
        let survivor = Task { await cache.image(for: neighbor, request: thumbnailTarget(1200), priority: .visible) }
        try await eventually("two scoped decodes suspended") { await cache.decodeAudit().requests == 2 }
        await cache.invalidate(scopeID: scope)
        try expect(await stale.value == nil, "compacted scope invalidation retained its decode consumer")
        try expect(await cache.publicationGeneration() == generation,
            "compacted scope invalidation changed the anonymous clear epoch")
        try expect(await cache.noDiskEntriesExist(oldFiles),
            "scope namespace invalidation left disk files omitted from compacted metadata")
        try expect(cache.readyImage(for: original, request: thumbnailTarget(256)) == nil
            && cache.readyImage(for: original, request: thumbnailTarget(512)) == nil,
            "prefix removal left a resident pixel tier without a raw receipt")
        let remaining = await cache.decodeAudit()
        try expect(remaining.requests == 1 && cache.readyImage(for: neighbor, request: thumbnailTarget(256)) != nil
            && cache.readyImage(for: anonymous, request: thumbnailTarget(256)) != nil,
            "one scope invalidation removed an unrelated decode or ready image")
        let neighborFile = await cache.hasDiskEntry(neighbor.cacheURL)
        let anonymousFile = await cache.hasDiskEntry(anonymous)
        try expect(neighborFile && anonymousFile, "scope disk scan removed another source's original filename")

        // Reuse the same opaque scope and URL while its cancelled operation is
        // still queued. Only the new revision may publish its larger source.
        await cache.seedScopedRaw(lateRequest, data: freshData)
        let fresh = Task { await cache.image(for: lateRequest, request: thumbnailTarget(1200), priority: .visible) }
        try await eventually("replacement scope decode queued") { await cache.decodeAudit().requests == 2 }
        await cache.suspendDecodeQueue(false)
        try expect(await survivor.value != nil, "neighbor decode lost its consumer during another scope's retirement")
        let image = await fresh.value
        // The decoder sets NSImage.size from its decoded CGImage dimensions.
        // NSImage may expose a Retina representation with twice that width.
        try expect(image?.size == NSSize(width: 64, height: 36),
            "old scope decode replaced the new same-URL revision: size=\(String(describing: image?.size))")
        await cache.drainDecodeQueue()
        try expect(await cache.cachedEncodedSource(for: lateRequest.cacheURL)?.data == freshData,
            "cancelled scope decode overwrote the fresh raw publication")
        try expect(cache.readyImage(for: neighbor, request: thumbnailTarget(1200)) != nil,
            "neighbor pixel tier failed to publish after the scope disk scan")

        await cache.evictReady(lateRequest.cacheURL)
        await cache.suspendDecodeQueue(true)
        let cleared = Task { await cache.image(for: lateRequest, request: thumbnailTarget(1600), priority: .visible) }
        try await eventually("scoped clear decode queued") { await cache.decodeAudit().requests == 1 }
        await cache.clearAll()
        try expect(await cleared.value == nil, "clearAll retained a scoped decode consumer")
        try expect(await cache.scopeAudit(scope, resource: lateRequest.cacheURL).count == 0,
            "clearAll retained scope registration metadata")
        await cache.suspendDecodeQueue(false)
        await cache.drainDecodeQueue()
        try expect(cache.readyImage(for: lateRequest, request: thumbnailTarget(1200)) == nil
            && cache.readyImage(for: lateRequest, request: thumbnailTarget(1600)) == nil
            && cache.readyImage(for: neighbor, request: thumbnailTarget(1200)) == nil,
            "clearAll or a late scoped decode revived cleared ready pixels")
        try expect(await cache.noDiskEntriesExist(oldFiles + [neighbor.cacheURL, anonymous]),
            "clearAll or a late scoped decode revived cleared disk namespaces")

        let decoded = DecodedThumbnailMemoryCache(countLimit: 3, totalCostLimit: 30)
        let sample = NSImage(size: NSSize(width: 1, height: 1))
        decoded.setObject(sample, forKey: "scope-A/one@256", cost: 10)
        decoded.setObject(sample, forKey: "scope-B/one@256", cost: 10)
        decoded.setObject(sample, forKey: "scope-A/one@512", cost: 10)
        decoded.removeObjects(withKeyPrefix: "scope-A/")
        decoded.setObject(sample, forKey: "scope-C/one@256", cost: 10)
        decoded.setObject(sample, forKey: "scope-C/two@256", cost: 10)
        try expect(decoded.object(forKey: "scope-A/one@256") == nil
            && decoded.object(forKey: "scope-A/one@512") == nil
            && decoded.object(forKey: "scope-B/one@256") != nil
            && decoded.object(forKey: "scope-C/one@256") != nil
            && decoded.object(forKey: "scope-C/two@256") != nil,
            "decoded prefix deletion damaged another namespace or retained deleted cost")
    }

    static func retiredTransport() async throws {
        let coordinator = coordinator(), cache = OnlineImageThumbnailCache(requestCoordinator: coordinator)
        await cache.clearAll()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlledThumbnailProtocol.self]
        let transport = WallpaperNetworkSession(URLSession(configuration: config))
        let queuedURL = url("retired-queued"), tintURL = url("retired-tint")
        let neighborURL = url("retired-neighbor-public"), data = pngData()
        let queuedRequest = OnlineImageThumbnailRequest(url: queuedURL, scopeID: "retired-account-fixture", session: transport,
            referer: URL(string: "https://www.pixiv.net/"))
        let tintRequest = OnlineImageThumbnailRequest(url: tintURL, scopeID: "retired-account-fixture", session: transport,
            referer: URL(string: "https://www.pixiv.net/"))
        let tint = ListThumbnailTintSource()
        tint.update(id: "retired-tint", assets: [tintRequest.cacheURL.absoluteString]) { completion in
            let task = Task {
                completion(await cache.image(for: tintRequest, request: thumbnailTarget(256), priority: .prefetch))
            }
            return { task.cancel() }
        }
        let delayedTint = tint.request!
        let scheduler = await coordinator.schedulerForAudit()
        let first = UUID(), second = UUID()
        await scheduler.occupy(first, priority: .visible)
        await scheduler.occupy(second, priority: .visible)
        let queued = Task { await cache.image(for: queuedRequest, request: thumbnailTarget(256), priority: .prefetch) }
        try await eventually("old scoped transport waits behind visible work") { await scheduler.auditState().3 == 1 }
        try expect(ControlledThumbnailProtocol.state.count(queuedURL) == 0, "queue boundary did not delay task creation")

        // Both old request values retain the same session-owned handle. Scope
        // cancellation/cache invalidation is deliberately absent: retirement at
        // the actual task-creation boundary must be sufficient to prevent a crash.
        transport.retire()
        await scheduler.vacate(first)
        await scheduler.vacate(second)
        try expect(await queued.value == nil, "retired request resumed from scheduler instead of cancelling")
        let tintImage: NSImage? = await withCheckedContinuation { continuation in
            _ = delayedTint.load { continuation.resume(returning: $0) }
        }
        try expect(tintImage == nil, "retained tint loader reused a retired session")
        try expect(ControlledThumbnailProtocol.state.count(queuedURL) == 0
            && ControlledThumbnailProtocol.state.count(tintURL) == 0,
            "retired captured requests reached HTTP")
        try expect(cache.readyImage(for: queuedRequest, request: thumbnailTarget(256)) == nil
            && cache.readyImage(for: tintRequest, request: thumbnailTarget(256)) == nil,
            "retired captured requests published pixels")

        let neighbor = Task { await cache.image(for: neighborURL, request: thumbnailTarget(256), priority: .visible) }
        try await eventually("neighbor source remains live") { ControlledThumbnailProtocol.state.count(neighborURL) == 1 }
        ControlledThumbnailProtocol.state.deliver(neighborURL, data: data)
        try expect(await neighbor.value != nil, "retirement blocked the adjacent public source")
        try expect(await scheduler.auditState() == (0, 0, 0, 0), "retired requests leaked scheduler permits")
        await cache.clearAll()
    }

    static func redirects() throws {
        let origin = URL(string: "https://i.pximg.net/example.jpg")!
        let policy = OnlineImageThumbnailRedirectPolicy(origin: origin)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let response = HTTPURLResponse(url: origin, statusCode: 302, httpVersion: nil, headerFields: nil)!
        var redirected: URLRequest?
        var request = URLRequest(url: URL(string: "https://unrelated.test/image.jpg")!)
        request.setValue("fixture-cookie", forHTTPHeaderField: "Cookie")
        request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) { redirected = $0 }
        try expect(redirected == nil, "cross-origin redirect forwarded authentication headers")
        request.url = URL(string: "https://i.pximg.net/next.jpg")!
        policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) { redirected = $0 }
        try expect(redirected?.url == request.url, "same-origin redirect was unnecessarily blocked")
    }
    static func main() async throws {
        try await leases()
        try await scheduler()
        try await decode()
        try await preparationPolicy()
        try await prefetchedVisibleReuse()
        try await fullRequestEpoch()
        try await scopes()
        try await scopeIndexCompaction()
        try await retiredTransport()
        try redirects()
        let cache = OnlineImageThumbnailCache(requestCoordinator: coordinator())
        try await cache.diskReadContract()
        await cache.clearAll()
        print("{\"networkConsumerLeases\":true,\"pendingCancellationAndPromotion\":true,\"boundedCoalescedDecode\":true,\"fullRequestClearEpoch\":true,\"diskReadContract\":true,\"scopedTransportAndInvalidation\":true,\"scopedRedirectPolicy\":true,\"retiredScopedTransportAfterQueueAndTintDelay\":true}")
    }
}
