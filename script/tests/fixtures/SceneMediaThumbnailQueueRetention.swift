import Foundation

typealias SceneMediaThumbnailInbox = SystemMediaSnapshotStore
// ACTUAL_MEDIA_SNAPSHOT
final class DeallocatedBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [UInt8: Int] = [:]

    func add(_ key: UInt8, _ bytes: Int) {
        lock.lock(); defer { lock.unlock() }
        counts[key, default: 0] += bytes
    }

    func snapshot() -> [UInt8: Int] {
        lock.lock(); defer { lock.unlock() }
        return counts
    }

    func allocate(_ key: UInt8, _ bytes: Int) -> Data {
        let ptr = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
        ptr.initializeMemory(as: UInt8.self, repeating: key, count: bytes)
        return Data(bytesNoCopy: ptr, count: bytes, deallocator: .custom { [self] pointer, count in
            pointer.deallocate()
            self.add(key, count)
        })
    }
}

final class PlaybackArtActions: @unchecked Sendable {
    private var history: [String] = []
    private let lock = NSLock()
    let operated = DispatchSemaphore(value: 0)
    func add(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        history.append(message)
        operated.signal()
    }
    func snapshot() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return history
    }
}

final class SceneMediaThumbnailTextureStore: @unchecked Sendable {
    // ACTUAL_DECODE_REQUEST
    // ACTUAL_CONTENT_AVAILABILITY
    let queue: DispatchQueue
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let actions = PlaybackArtActions()
    let lock = NSLock()
    var requestedGeneration: UInt64 = 0
    var readyGeneration: UInt64 = 0
    var pendingRequest: DecodeRequest?
    var snapshotDirty = true
    var reportedPendingGeneration: UInt64?
    var lastSuccessfulEncodedCurrent: Data?
    var lastSuccessfulTextures: [Int] = []
    var currentTextures: [Int] = []
    var currentAvailability: ContentAvailability = .absent
    var onPublication: ((SceneMediaThumbnailTextureStore) -> Void)?
    init(_ queue: DispatchQueue) { self.queue = queue }
    // ACTUAL_UPDATE
    // ACTUAL_CANCEL_AND_DRAIN
    // ACTUAL_SHOULD_CONTINUE

    // A controlled decoder boundary. Hold one already started job past
    // cancellation; the real queue-entry/exit and admission remain in use.
    private func decode(_ request: DecodeRequest) {
        guard shouldContinue(request) else { return }
        if request.input.generation == 1 {
            let held = request.input.current
            actions.add("entered")
            entered.signal()
            precondition(leave.wait(timeout: .now() + 15) == .success)
            actions.add("returned")
            withExtendedLifetime(held) {}
        }
        guard shouldContinue(request) else { return }
        lock.lock()
        pendingRequest = nil
        let id = request.input.generation
        readyGeneration = id
        lock.unlock()
        actions.add("published-\(id)")
    }
}

@main struct QueueCheck {
    static func main() throws {
        let q = DispatchQueue(label: "blocked-artwork"), store = SceneMediaThumbnailTextureStore(q)
        let bytes = DeallocatedBytes(), size = 3 * 1_048_576
        func update(_ id: UInt8, isClear: Bool = false) {
            store.update(from: .init(current: isClear ? nil : bytes.allocate(id, size),
                secondaryColor: nil, generation: UInt64(id), playbackState: nil, playbackGeneration: 0))
        }
        update(1)
        precondition(store.entered.wait(timeout: .now() + 5) == .success)
        for id in 2...10 { update(UInt8(id)) }
        var checks = [String: Bool]()
        let held = bytes.snapshot()
        checks["obsoleteCoverBytesFreedWhileWorkerIsBlocked"] =
            held.values.reduce(0, +) == 8 * size && (2...9).allSatisfy { held[UInt8($0)] == size }
        checks["onlyRunningAndLatestHeld"] = held[1] == nil && held[10] == nil
        checks["drainOrdersAndDoesNotPublishObsolete"] = store.actions.snapshot() == ["entered"]
        let drained = DispatchSemaphore(value: 0)
        store.cancelAndDrain { store.actions.add("drain"); drained.signal() }
        checks["cancelDiscardsQueuedLatestBeforeActualDecoderReturns"] = bytes.snapshot()[10] == size
        checks["drainDoesNotCompleteAheadOfRunningDecoder"] = drained.wait(timeout: .now()) == .timedOut
        store.leave.signal()
        precondition(drained.wait(timeout: .now() + 5) == .success)
        // Sync separately so the barrier observer's stack has returned too.
        q.sync {}
        checks["actualWorkerFinallyReleasedBeforeNextWork"] =
            bytes.snapshot().values.reduce(0, +) == 10 * size
            && store.actions.snapshot() == ["entered", "returned", "drain"]

        let hold = DispatchSemaphore(value: 0)
        q.async { precondition(hold.wait(timeout: .now() + 15) == .success) }
        update(11); update(12); update(13, isClear: true)
        checks["clearReplacesAndReleasesQueuedCover"] = bytes.snapshot()[11] == size && bytes.snapshot()[12] == size
        hold.signal(); q.sync {}
        checks["latestClearStillExecutes"] = store.actions.snapshot().suffix(1) == ["published-13"]
        update(14); q.sync {}
        checks["subsequentLatestCoverStillExecutes"] = store.actions.snapshot().suffix(2) ==
            ["published-13", "published-14"] && store.readyGeneration == 14

        // Even if a not-yet-started request survives with its bytes, the latest
        // ready cover can advance metadata without executing any decode work.
        let metadataGate = DispatchSemaphore(value: 0)
        q.async { precondition(metadataGate.wait(timeout: .now() + 15) == .success) }
        let committed = bytes.allocate(15, size)
        store.lastSuccessfulEncodedCurrent = committed
        store.currentAvailability = .present
        store.lastSuccessfulTextures = [1]; store.currentTextures = [1]
        update(16)
        store.onPublication = { $0.actions.add("metadata") }
        store.update(from: .init(current: committed, secondaryColor: nil,
            generation: 17, playbackState: nil, playbackGeneration: 0))
        checks["metadataCancelsPendingPayloadWithoutWaitingForQueue"] = bytes.snapshot()[16] == size
        checks["metadataReusesReady"] = store.readyGeneration == 17 && store.actions.snapshot().last == "metadata"
        metadataGate.signal(); q.sync {}
        checks["supersededMetadataDecodeDoesNotPublishLater"] = store.actions.snapshot().last == "metadata"
        let retirementQueue = DispatchQueue(label: "artwork-retirement")
        let retireGate = DispatchSemaphore(value: 0), tail = DispatchSemaphore(value: 0)
        retirementQueue.async { precondition(retireGate.wait(timeout: .now() + 15) == .success) }
        var leaving: SceneMediaThumbnailTextureStore? = .init(retirementQueue)
        weak let retired = leaving
        let seen = PlaybackArtActions()
        leaving?.update(from: .init(current: bytes.allocate(18, size), secondaryColor: nil,
            generation: 18, playbackState: nil, playbackGeneration: 0))
        leaving?.cancelAndDrain { [weak leaving] in
            if leaving != nil { seen.add("alive-at-tail") }
            tail.signal()
        }
        leaving = nil
        checks["shutdownTailOwnsStoreWhenCallerReleases"] = retired != nil && tail.wait(timeout: .now()) == .timedOut
        retireGate.signal()
        precondition(tail.wait(timeout: .now() + 5) == .success)
        retirementQueue.sync {}
        checks["storeIsReleasedAfterActualTail"] = seen.snapshot() == ["alive-at-tail"] && retired == nil
        print(String(decoding: try JSONSerialization.data(withJSONObject: checks), as: UTF8.self))
    }
}
