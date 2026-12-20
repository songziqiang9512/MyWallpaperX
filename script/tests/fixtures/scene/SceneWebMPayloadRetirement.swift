// Native AV writer/metadata and Metal are controlled leaves; the Source,
// per-device registry, Session join, and Host retirement run production bodies.
import Foundation

nonisolated final class Gate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    var hasEntered: Bool { entered.wait(timeout: .now()) == .success }
    func hold() throws {
        entered.signal()
        guard release.wait(timeout: .now() + 6) == .success else { throw TestError.failed }
    }
}
nonisolated enum TestError: Error { case failed }
nonisolated final class TestBytes: @unchecked Sendable {
    let freed = DispatchSemaphore(value: 0)
    func make() -> Data {
        let capacity = 4 * 1024 * 1024
        let allocation = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        allocation.initializeMemory(as: UInt8.self, repeating: 0xa1, count: capacity)
        return Data(bytesNoCopy: allocation, count: capacity, deallocator: .custom { [self] bytes, _ in
            bytes.deallocate(); freed.signal()
        })
    }
}
nonisolated struct SceneResourceView {
    struct PackageIdentity {}
}
nonisolated struct SceneTextureLoader {
    typealias SourceKey = String
}
nonisolated final class SceneVideoOwnedFile: @unchecked Sendable {
    nonisolated final class Writer: @unchecked Sendable { let file = SceneVideoOwnedFile() }
    static func makeWriter(cacheDirectory: URL) throws -> Writer { .init() }
    static func snapshot(payload: Data, cacheDirectory: URL, publishingPackageIdentity: SceneResourceView.PackageIdentity?,
                         checkCancellation: () throws -> Void) throws -> SceneVideoOwnedFile {
        try checkCancellation(); return .init()
    }
}
nonisolated enum SceneVideoPayloadPreparation {
    enum Failure: Error { case invalidMedia }
    nonisolated(unsafe) static var remux: ((Data) throws -> Void)?
    static func writeWebM(_ bytes: Data, to output: SceneVideoOwnedFile.Writer) async throws {
        if let remux { try remux(bytes) }
    }
}
nonisolated enum SceneVideoTexturePlaybackOwner: Hashable { case ordinary, asset }
nonisolated struct MTLDevice { let registryID: UInt64 }
nonisolated struct CMTime {
    static let zero = CMTime(value: 12, timescale: 1)
    let value: Int
    let timescale: Int
    var isNumeric: Bool { true }
}
nonisolated func CMTimeGetSeconds(_ value: CMTime) -> Double { Double(value.value) }
enum TestKey { case duration }
@MainActor final class Asset {
    let file: SceneVideoOwnedFile
    init(_ file: SceneVideoOwnedFile) { self.file = file }
    static var loadGate: Gate?
    func load(_ key: TestKey) async throws -> CMTime {
        if let gate = Self.loadGate {
            try await Task.detached { try gate.hold() }.value
        }
        return .zero
    }
}
@MainActor final class Item {
    let asset: Asset
    init(_ file: SceneVideoOwnedFile) { asset = Asset(file) }
    func cancelPendingSeeks() {}
}
@MainActor final class Player {
    func pause() {}
    func cancelPendingPrerolls() {}
    func replaceCurrentItem(with value: Item?) {}
}
nonisolated func CVMetalTextureCacheFlush(_ cache: Int, _ value: Int) {}
nonisolated struct Lifecycle {
    var stopped = false
    mutating func stop() -> Bool {
        guard !stopped else { return false }; stopped = true; return true
    }
}

@MainActor final class SceneVideoTextureSource {
    let player = Player(), textureCache = 0
    var ownedFile: SceneVideoOwnedFile?
    var item: Item?
    weak var installedLeaseForProof: SceneVideoOwnedFile?
    var endObserver: NSObjectProtocol?
    var itemPreparation: Task<Void, Never>?
    var itemPreparationID: UUID?
    var itemPreparationFailed = false
    var preparedDuration: (seconds: TimeInterval, timescale: Int)?
    var lifecycle = Lifecycle()
    var primeOperationID: UUID?, primeSeekResult: Bool?, primePrerollResult: Bool?
    var playerPositionState = Position.unchanged
    enum Position { case unchanged }
    var lastFrame: Int?, pendingFrame: Int?, pendingFrameIndex: Int?, pendingInitialPreparation: Int?
    var primedFrame: Int?, decodedFrameCandidate: Int?
    var playerEventState = PlayerEventState()
    struct PlayerEventState { func invalidateAnchor() {} }

    private init?(owner: SceneVideoTexturePlaybackOwner, fileLease: SceneVideoOwnedFile,
                  installPreparedItem: Bool, device: MTLDevice, capturesLifecycleObservations: Bool) {
        ownedFile = fileLease
        if installPreparedItem { prepareItem(fileLease) }
    }

    func installItem(_ file: SceneVideoOwnedFile) { item = Item(file); installedLeaseForProof = file }
    func adoptLifecycleEpoch(_ epoch: UInt64) {}
    func pause(hostTime: TimeInterval) {}

    // PAYLOAD_INITIALIZER
    // PREPARE_WEBM
    // PREPARE_ITEM
    // STOP_SOURCE
}

@MainActor final class SceneVideoTextureSourceRegistry {
    struct SourceIdentity: Hashable {
        let owner: SceneVideoTexturePlaybackOwner
        let source: String
        let deviceRegistryID: UInt64
    }
    struct RegisteredSource {
        let source: SceneVideoTextureSource
        let observationIndex: Int?
    }
    struct Pending { struct Candidate { func cancel() {} }; let value: Candidate? }
    let epoch: UInt64
    let capturesLifecycleObservations: Bool
    // REGISTRY_DRAIN
    var nextUserPropertyEpoch: UInt64
    var sources: [SourceIdentity: RegisteredSource] = [:]
    var pendingUserPropertyCandidates: [Int: Pending] = [:]
    var ordinarySources: [SceneVideoTextureSource?] = []
    var preparedSourceIdentitiesByModel: [Int: Int] = [:]
    var sourceIdentitiesByLayer: [Int: Int] = [:]
    var observationIndexByLayer: [Int: Int] = [:]
    var renderSourcesByDevice: [UInt64: [Int: SceneVideoTextureSource]] = [:]
    var pausedHostTime: TimeInterval?
    var isStopped = false
    func bind(_ identity: SourceIdentity, to layerID: Int) {}
    func asset(_ key: String, data: @autoclosure () -> Data, webm: Bool = true,
               onPrepared: (@Sendable (SceneVideoOwnedFile.Writer) throws -> Void)? = nil) throws -> SceneVideoTextureSource {
        let device = MTLDevice(registryID: 7)
        return try source(sourceKey: key, owner: .asset, device: device) {
            SceneVideoTextureSource(owner: .asset, mp4PayloadData: data(), isWebM: webm,
                cacheDirectory: URL(fileURLWithPath: "/unused"), device: device,
                // SOURCE_DRAIN_ARG
                onWebMPrepared: onPrepared)
        }!
    }
    // INIT_REGISTRY
    // SOURCE_REGISTRY
    // STOP_REGISTRY
}

@MainActor final class SceneDesktopWallpaperSession {
    let retiringSurfaceDrain = DispatchGroup()
    private var nextVideoProviderEpoch: UInt64 = 1
    var videoTextureSourceRegistry: SceneVideoTextureSourceRegistry?
    var sceneClock = Clock()
    struct Clock { let isPaused = false }
    nonisolated struct Context { let capturesExecutionObservations = false }
    var surfaceDrainFailed = false
    let surfaces: [Int: Surface] = [:]
    var retiringSurfaces: [ObjectIdentifier: Surface] = [:]
    nonisolated final class Queue: @unchecked Sendable { func makeCommandBuffer() -> MTLCommandBuffer? { nil } }
    struct View { let renderer = Renderer() }
    struct Renderer { let commandQueue = Queue() }
    final class Surface { let metalView = View() }
    nonisolated final class MTLCommandBuffer {
        var label: String?
        enum Status { case completed }
        let status = Status.completed
        let error: Error? = nil
        func commit() {}
        func waitUntilCompleted() {}
    }
    var drainCallbacks: [@MainActor (Bool) -> Void] = []
    var drainStarted = false
    var drainResult: Bool?
    let launchRequestID: UUID? = UUID()
    func bind(_ context: Context = .init()) { /* SESSION_BIND */ }
    func stop() {
        videoTextureSourceRegistry?.stop()
        videoTextureSourceRegistry = nil
    }
    // SESSION_DRAIN
    // SESSION_FINISH
}
nonisolated func CACurrentMediaTime() -> TimeInterval { 0 }

@MainActor final class Host {
    struct State { let requestID: UUID; let isInProgress: Bool }
    let launchPreparationQueue = DispatchQueue(label: "test.launch")
    var activeSession: SceneDesktopWallpaperSession?, candidateSession: SceneDesktopWallpaperSession?
    var unconfirmedPromotion: (previous: SceneDesktopWallpaperSession?, id: UUID)?
    var launchState: State?
    var retiringSessions: [ObjectIdentifier: SceneDesktopWallpaperSession] = [:]
    var requestResourcesReleasedHandler: ((UUID, Bool) -> Void)?
    // HOST_RETIRE
    // HOST_RELEASE
}

@main enum Checks {
    @MainActor static func spin(_ predicate: () -> Bool, through rounds: Int = 500) async -> Bool {
        for _ in 0..<rounds {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return predicate()
    }

    @MainActor static func main() async throws {
        var checks: [String: Bool] = [:]
        for late in [false, true] {
            let gate = Gate(), bytes = TestBytes()
            let session = SceneDesktopWallpaperSession(), host = Host()
            session.bind()
            let registry = session.videoTextureSourceRegistry!
            // Use release unconditionally on timeout, otherwise a broken test
            // would leave a detached task (and payload) outside the fixture.
            defer { gate.release.signal() }
            SceneVideoPayloadPreparation.remux = late ? nil : { data in
                try gate.hold()
                try Task.checkCancellation()
                precondition(data.count == 4 * 1024 * 1024)
            }
            let source = try registry.asset("shared", data: bytes.make(), onPrepared: { _ in
                if late { try gate.hold(); throw TestError.failed }
            })
            let reused = try registry.asset("shared", data: { fatalError("cache hit materialized bytes") }())
            let label = late ? "Publishing" : "Remux"
            checks[label + "SharesDeviceSource"] = source === reused && registry.sources.count == 1
            let held = await spin({ gate.hasEntered })
            precondition(held)
            let waiter = source.itemPreparation
            var receipts: [(UUID, Bool)] = [], observed: [Bool] = []
            host.requestResourcesReleasedHandler = { receipts.append(($0, $1)) }
            // A new live request stays healthy while the old Session retires.
            let survivor = SceneDesktopWallpaperSession()
            survivor.bind()
            host.activeSession = survivor
            if !late { session.stop() } // Also covers stop-before-drain.
            host.retire(session)
            host.whenRequestResourcesReleased(requestID: session.launchRequestID!) { observed.append($0) }
            let prematurelyAcknowledged = await spin({ !receipts.isEmpty }, through: 70)
            checks[label + "ResourcesStillOwned"] = bytes.freed.wait(timeout: .now()) == .timedOut
                && source.itemPreparation == nil && source.ownedFile == nil
            checks[label + "ReceiptWaitsForWorker"] = !prematurelyAcknowledged
                && receipts.isEmpty && observed.isEmpty && host.retiringSessions.count == 1
            let newSource = try survivor.videoTextureSourceRegistry!.asset("new", data: Data([1]), webm: false)
            await newSource.itemPreparation?.value
            checks[label + "DoesNotTouchNewOwner"] = host.activeSession === survivor
                && newSource.preparedDuration?.seconds == 12
                && survivor.retiringSurfaceDrain.wait(timeout: .now()) == .success
            gate.release.signal()
            await waiter?.value
            let delivered = await spin({ receipts.count == 1 && observed.count == 1 })
            precondition(delivered)
            checks[label + "TerminalOnce"] = receipts.first?.0 == session.launchRequestID
                && receipts.first?.1 == true && observed == [true] && host.retiringSessions.isEmpty
                && source.item == nil && source.preparedDuration == nil
            checks[label + "BytesEventuallyReleased"] = await spin({ bytes.freed.wait(timeout: .now()) == .success })
        }
        let good = SceneDesktopWallpaperSession()
        good.bind()
        SceneVideoPayloadPreparation.remux = nil
        let registry = good.videoTextureSourceRegistry!
        let published = DispatchSemaphore(value: 0)
        let webm = try registry.asset("good", data: Data([1])) { _ in published.signal() }
        await webm.itemPreparation?.value
        checks["SuccessPublishesAndLoadsMetadata"] = published.wait(timeout: .now()) == .success
            && webm.preparedDuration?.seconds == 12 && webm.installedLeaseForProof != nil
            && good.retiringSurfaceDrain.wait(timeout: .now()) == .success

        let mp4Load = Gate()
        Asset.loadGate = mp4Load
        let mp4 = try registry.asset("mp4", data: Data([2]), webm: false)
        let mp4Held = await spin({ mp4Load.hasEntered })
        precondition(mp4Held)
        let mp4Waiter = mp4.itemPreparation
        let mp4Host = Host()
        var mp4Receipt: Bool?
        mp4Host.requestResourcesReleasedHandler = { _, result in mp4Receipt = result }
        mp4Host.retire(good)
        checks["Mp4MetadataDoesNotJoinWebMDrain"] = await spin({ mp4Receipt != nil }, through: 70)
            && mp4Receipt == true && good.retiringSurfaceDrain.wait(timeout: .now()) == .success
        mp4Load.release.signal()
        await mp4Waiter?.value
        Asset.loadGate = nil
        checks["CancelledMp4DoesNotReinstallOrPublishMetadata"] = mp4.item == nil && mp4.preparedDuration == nil
        checks["FailureOrSuccessLeaveNoDanglingCount"] = good.retiringSurfaceDrain.wait(timeout: .now()) == .success
            && webm.installedLeaseForProof == nil && mp4.installedLeaseForProof == nil

        let failed = SceneDesktopWallpaperSession()
        failed.bind()
        SceneVideoPayloadPreparation.remux = { _ in throw TestError.failed }
        let rejected = try failed.videoTextureSourceRegistry!.asset("failed", data: Data([3]))
        await rejected.itemPreparation?.value
        checks["RemuxErrorIsStillLocalAndDrained"] = rejected.itemPreparationFailed
            && rejected.item == nil && failed.retiringSurfaceDrain.wait(timeout: .now()) == .success
        failed.stop()
        SceneVideoPayloadPreparation.remux = nil
        let direct = SceneDesktopWallpaperSession()
        direct.bind()
        let directMp4 = try direct.videoTextureSourceRegistry!.asset("direct", data: Data([4]), webm: false)
        await directMp4.itemPreparation?.value
        checks["Mp4StillLoadsMetadata"] = directMp4.preparedDuration?.seconds == 12
        direct.stop()
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
}
