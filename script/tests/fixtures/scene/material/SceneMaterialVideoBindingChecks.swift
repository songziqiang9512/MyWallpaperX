import Foundation

// Native time and texture leaves are represented by deterministic receipts.
nonisolated struct SceneFrameTiming { let sceneTime: Double }
nonisolated enum SceneTextureProviderState: Equatable {
    case pending, unavailable, ready(MaterialVideoReceipt)
}
nonisolated struct MaterialVideoReceipt: Equatable {
    let source: Int
    let purpose: SceneTextureLoadPurpose
    let isComplete: Bool
}
nonisolated struct StaticAssetProvider {
    let base: [SceneAssetTextureIdentity: SceneTextureProviderState]
    func states(sceneTime: Double) -> [SceneAssetTextureIdentity: SceneTextureProviderState] { base }
}

@MainActor final class SceneVideoTextureSource {
    enum Status { case ready, pending, broken, incomplete }
    let id: Int
    let status: Status
    var didPrepare: ((Int, Bool?) -> Void)?
    var sampleCount = 0
    private var time: Double?

    init(_ id: Int, _ status: Status = .ready) { self.id = id; self.status = status }

    nonisolated struct Frame {
        let id: Int
        let complete: Bool

        func assetPublication(for identity: SceneAssetTextureIdentity) -> MaterialVideoReceipt? {
            guard identity.purpose != .normal else { return nil }
            return .init(source: id, purpose: identity.purpose, isComplete: complete)
        }
    }

    func prepareFrame(for timing: SceneFrameTiming, effectVisibility: Bool?) -> Frame? {
        didPrepare?(id, effectVisibility)
        if time != timing.sceneTime {
            sampleCount += 1
            time = timing.sceneTime
        }
        guard effectVisibility != false else { return nil }
        switch status {
        case .ready: return .init(id: id, complete: true)
        case .incomplete: return .init(id: id, complete: false)
        case .pending, .broken: return nil
        }
    }

    func initialFrameReadiness(preparedFrame: Frame?) -> SceneTextureProviderState {
        status == .broken ? .unavailable : .pending
    }
}

nonisolated final class SceneResolvedMaterialRuntimeBridge {
    let assetProvider: StaticAssetProvider
    init(_ assetProvider: StaticAssetProvider) { self.assetProvider = assetProvider }

    // BRIDGE_FROM_PRODUCT
}

@main enum Harness {
    struct Catalog { let videoDeclarations: [SceneAssetTextureIdentity: Bool] }
    struct Context { let materialAssetCatalog: Catalog }
    struct PreparedSurface {
        let materialRuntime: SceneResolvedMaterialRuntimeBridge
        let playback = Playback()
    }
    struct Playback { func teardown(reason: String) -> Bool { true } }

    @MainActor static func install(_ surfaces: [SceneResolvedMaterialRuntimeBridge],
        declarations: [SceneAssetTextureIdentity: Bool], sources assetVideoSources:
        [SceneAssetTextureIdentity: SceneVideoTextureSource], targets materialVideoVisibility:
        [SceneAssetTextureIdentity: SceneDynamicTarget] = [:], missingScreen: Int? = nil) {
        let launchContext = Context(materialAssetCatalog: Catalog(videoDeclarations: declarations))
        // STORAGE_FROM_PRODUCT
        let screensByID = Dictionary(uniqueKeysWithValues: surfaces.indices
            .filter { $0 != missingScreen }.map { ($0, true) })
        for (screenID, runtime) in surfaces.enumerated() {
            let prepared = PreparedSurface(materialRuntime: runtime)
            // SCREEN_GUARD_FROM_PRODUCT
            _ = screen
            let materialRuntime = prepared.materialRuntime
            // BIND_AND_ASSIGN_FROM_PRODUCT
        }
    }

    @MainActor static func main() throws {
        func asset(_ path: String, _ purpose: SceneTextureLoadPurpose = .straightAlbedo) -> SceneAssetTextureIdentity {
            SceneAssetTextureIdentity(virtualPath: "materials/" + path + ".tex", purpose: purpose)!
        }
        let color = asset("aa")
        let channels = asset("aa", .preservedChannels)
        let hidden = asset("bb"), pending = asset("cc"), dead = asset("dd")
        let incomplete = asset("ee"), mismatch = asset("ff", .normal), missing = asset("gg")
        let hiddenTarget = SceneDynamicTarget.effectVisibility(layerID: 11, effectIndex: 0)
        let showTarget = SceneDynamicTarget.effectVisibility(layerID: 20, effectIndex: 3)
        let producer = SceneVideoTextureSource(1)
        let muted = SceneVideoTextureSource(2)
        let noFrame = SceneVideoTextureSource(3, .pending)
        let bad = SceneVideoTextureSource(4, .broken)
        let partial = SceneVideoTextureSource(5, .incomplete)
        var calls: [String] = []
        for source in [producer, muted, noFrame, bad, partial] {
            source.didPrepare = { id, visible in calls.append("\(id):\(visible.map(String.init) ?? "?")") }
        }
        let sources = [color: producer, channels: producer, hidden: muted, pending: noFrame,
                       dead: bad, incomplete: partial, mismatch: producer]
        let declarations = Dictionary(uniqueKeysWithValues: [missing, channels, mismatch, incomplete,
            pending, dead, hidden, color].map { ($0, true) })
        let definitions: [SceneDynamicTargetDefinition] = [
            .init(target: hiddenTarget, valueType: .bool, authoredValue: .bool(false)),
            .init(target: showTarget, valueType: .bool, authoredValue: .bool(true)),
        ]
        let resolver = SceneDynamicSnapshotResolver()
        let snapshot = resolver.resolve(frameIndex: 1, generation: 1, definitions: definitions).snapshot
        let next = resolver.resolve(frameIndex: 2, generation: 2, definitions: definitions,
            sceneScriptValues: [hiddenTarget: .bool(true)]).snapshot
        let base = StaticAssetProvider(base: [hidden: .pending, dead: .pending])
        let left = SceneResolvedMaterialRuntimeBridge(base)
        let right = SceneResolvedMaterialRuntimeBridge(base)
        let timing = SceneFrameTiming(sceneTime: 1)
        var checks: [String: Bool] = [
            "emptyUsesOnlyStaticAssets": left.resolvedAssetStates(timing: timing, dynamicValues: snapshot) == base.base,
        ]
        install([left, right], declarations: declarations, sources: sources,
                targets: [hidden: hiddenTarget, pending: showTarget])
        let first = left.resolvedAssetStates(timing: timing, dynamicValues: snapshot)
        let order = ["1:?", "1:?", "2:false", "3:true", "4:?", "5:?", "1:?"]
        checks["sortedByQualifiedIdentityBeforeSourceCalls"] = calls == order
        checks["availableColorAndDataKeepIndependentReceipts"] =
            first[color] == .ready(.init(source: 1, purpose: .straightAlbedo, isComplete: true)) &&
            first[channels] == .ready(.init(source: 1, purpose: .preservedChannels, isComplete: true))
        checks["hiddenPreservesStaticProviderState"] = first[hidden] == .pending
        checks["pendingStaysPending"] = first[pending] == .pending
        checks["terminalIncompleteInvalidAndMissingAreUnavailable"] =
            [dead, incomplete, mismatch, missing].allSatisfy { first[$0] == .unavailable }
        let second = right.resolvedAssetStates(timing: timing, dynamicValues: snapshot)
        checks["surfacesGetSameOrderAndPublication"] = first == second && calls == order + order
        checks["sameSourceSharesItsOwnFrameClock"] = producer.sampleCount == 1
        checks["surfacesBorrowOneBuffer"] = left.orderedAssetVideoBindings!.withUnsafeBufferPointer { lhs in
            right.orderedAssetVideoBindings!.withUnsafeBufferPointer { $0.baseAddress == lhs.baseAddress }
        }
        let showing = left.resolvedAssetStates(timing: .init(sceneTime: 2), dynamicValues: next)
        checks["liveVisibilityUsesCurrentSnapshot"] =
            showing[hidden] == .ready(.init(source: 2, purpose: .straightAlbedo, isComplete: true)) &&
            muted.sampleCount == 2
        install([right], declarations: [:], sources: [:])
        checks["newEmptyCohortDoesNotClearOldSurface"] = right.orderedAssetVideoBindings == nil &&
            right.resolvedAssetStates(timing: timing, dynamicValues: snapshot) == base.base &&
            left.resolvedAssetStates(timing: timing, dynamicValues: snapshot) == first

        let dropped = SceneResolvedMaterialRuntimeBridge(base)
        install([dropped, right], declarations: declarations, sources: sources,
                targets: [hidden: hiddenTarget, pending: showTarget], missingScreen: 0)
        checks["removedDisplayIsNotInstalled"] = dropped.orderedAssetVideoBindings == nil &&
            right.resolvedAssetStates(timing: timing, dynamicValues: snapshot) == first

        // The frame table may retain a source only while at least one surface uses it.
        weak var retained: SceneVideoTextureSource?
        func installOwnedSource() {
            let source = SceneVideoTextureSource(22)
            retained = source
            install([left, right], declarations: [color: true], sources: [color: source])
        }
        installOwnedSource()
        install([left], declarations: [:], sources: [:])
        let otherSurfaceRetains = retained != nil
        install([right], declarations: [:], sources: [:])
        checks["lastSurfaceDropsItsSourceReference"] = otherSurfaceRetains && retained == nil
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
}
