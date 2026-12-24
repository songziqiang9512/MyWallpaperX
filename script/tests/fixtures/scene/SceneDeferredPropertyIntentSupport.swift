import Foundation

enum SceneDeferredBaseImageStatus: Equatable {
    case notDeferred, pending, loading, ready
    case failed(String)
}

struct FixtureConditionalUpdates {
    var baseImages: [Int: Bool] = [:]
    var assets: [String: Bool] = [:]
}

struct FixtureMaterialCatalog {
    func replaceConditionalAssets(_ updates: [String: Bool]) {}
}

final class FixtureResources {
    let deferredLayerIDs: Set<Int>
    var statuses: [Int: SceneDeferredBaseImageStatus]
    var requests: [(layerID: Int, generation: UInt64)] = []
    var atlasSelection: [Int: Set<UInt32>] = [:]
    var atlasStatus: SceneDeferredBaseImageStatus = .loading
    var atlasTrace: [String] = []

    init(deferredLayerIDs: Set<Int> = [11, 22]) {
        self.deferredLayerIDs = deferredLayerIDs
        self.statuses = Dictionary(uniqueKeysWithValues: deferredLayerIDs.map { ($0, .pending) })
    }

    @discardableResult
    func requestDeferredBaseImage(layerID: Int, requestGeneration: UInt64)
        -> SceneDeferredBaseImageStatus {
        requests.append((layerID, requestGeneration))
        return deferredStatus(for: layerID)
    }
    func deferredStatus(for layerID: Int) -> SceneDeferredBaseImageStatus {
        statuses[layerID] ?? .notDeferred
    }
    func conditionalSelections(values: [String: SceneUserPropertyValue], changedKeys: Set<String>)
        -> [Int: Set<UInt32>] {
        changedKeys.contains("A") && values["A"] == .string("on") ? atlasSelection : [:]
    }
    func requestConditionalAtlases(_ selections: [Int: Set<UInt32>], generation: UInt64) {
        atlasTrace.append("request:\(generation)")
    }
    func conditionalStatus(generation: UInt64) -> SceneDeferredBaseImageStatus {
        atlasTrace.append("status:\(generation)")
        return atlasStatus
    }
    @discardableResult
    func finishConditionalAtlases(generation: UInt64, commit: Bool) -> FixtureConditionalUpdates {
        atlasTrace.append("finish:\(generation):\(commit)")
        return .init()
    }
}

final class FixtureAdoption {
    var successfulCalls = 0
    var failAfterSuccessfulCalls: Int?

    func accept() -> Bool {
        if let limit = failAfterSuccessfulCalls, successfulCalls >= limit { return false }
        successfulCalls += 1
        return true
    }
}

final class FixtureView {
    let adoption: FixtureAdoption
    var preparedParticleLayerIDs: Set<Int> = []
    var staged: Set<Int> = []
    var committed: Set<Int> = []
    var attempts = 0
    var discards = 0
    var commits = 0

    init(_ adoption: FixtureAdoption) { self.adoption = adoption }
    func adoptPreparedDeferredBaseImage(layerID: Int) -> Bool {
        attempts += 1
        guard adoption.accept() else { return false }
        staged.insert(layerID)
        return true
    }
    func discardPreparedDeferredBaseImages(layerIDs: Set<Int>) {
        discards += 1
        staged.subtract(layerIDs)
    }
    func commitPreparedDeferredBaseImages(layerIDs: Set<Int>) {
        commits += 1
        committed.formUnion(layerIDs)
        staged.subtract(layerIDs)
    }
    func replacePreparedBaseImages(_ updates: [Int: Bool]) {}
}

final class FixtureSound {
    var accepts = true
    var hasSources = true
    var applies = 0
    var frameApplies = 0
    var lastFrame: UInt64?
    var lastExcluding: Set<Int> = []
    var lastFrameOwners: Set<Int> = []
    var lastPropertyOwners: Set<Int> = []
    var lastPropertyFrame: UInt64?
    func canApply(userValues: [SceneDynamicTarget: SceneDynamicValue]) -> Bool { accepts }
    func apply(userValues: [SceneDynamicTarget: SceneDynamicValue], committedSnapshot: SceneDynamicSnapshot?,
               committedHandleVolumeLayerIDs: Set<Int>) {
        applies += 1
        lastPropertyFrame = committedSnapshot?.frameIndex
        lastPropertyOwners = committedHandleVolumeLayerIDs
    }
    func apply(snapshot: SceneDynamicSnapshot, excludingLayerIDs: Set<Int>,
               committedHandleVolumeLayerIDs: Set<Int>) {
        frameApplies += 1
        lastFrame = snapshot.frameIndex
        lastExcluding = excludingLayerIDs
        lastFrameOwners = committedHandleVolumeLayerIDs
    }
}

struct FixtureRuntimeInput { let propertyBindingProgram: ScenePropertyBindingProgram }
struct FixtureStaticModels { var preparedDirectModelAnimationVisibilityTargets: Set<SceneDynamicTarget> = [] }
struct FixtureDeviceResources {
    let baseImages: FixtureResources
    let staticModels = FixtureStaticModels()
}
struct FixtureScriptProgram { var generation: UInt64 = 1 }
final class FixtureLayerRuntime {
    struct Snapshot { var destroyedAuthoredLayerIDs: Set<Int> = [] }
    var soundOwnerReads = 0
    var committedSoundOwners: Set<Int> = []
    var committedHandleVolumeLayerIDs: Set<Int> {
        soundOwnerReads += 1
        return committedSoundOwners
    }
    func snapshot() -> Snapshot { .init() }
}
struct SceneDesktopWallpaperLaunchContext {
    let recordID: String?
    var liveState: ScenePropertyLiveUpdateState
    let runtimeInput: FixtureRuntimeInput
    let preparedDeviceResources: FixtureDeviceResources
    let materialAssetCatalog = FixtureMaterialCatalog()
    var particleLayerIDs: Set<Int> = []
    var particleVisibilityRequirements: [Int: Set<Int>] = [:]
    var preparedParticleVisibilityLayerIDs: Set<Int> {
        Set(particleVisibilityRequirements.values.joined())
    }
    var propertyVectorScriptProgram = FixtureScriptProgram()
    var sceneScriptScalarProgram = FixtureScriptProgram()
    var sceneScriptStringProgram = FixtureScriptProgram()
    var sceneScriptDynamicLayerRuntime = FixtureLayerRuntime()
    var sceneScriptStatefulTargets: Set<SceneDynamicTarget> = []
    var dynamicDefinitionIndex: SceneDynamicSnapshotDefinitionIndex {
        SceneDynamicSnapshotResolver.prepare(definitions: [])
    }
    var unavailable: Set<SceneDynamicTarget> = []
}

enum SceneDesktopWallpaperHost {
    static let usesDebugEvidenceWindow = false
    static func unavailableLiveScriptPropertyTargets(
        in context: SceneDesktopWallpaperLaunchContext
    ) -> Set<SceneDynamicTarget> { context.unavailable }
}

final class SceneDesktopWallpaperSession {
    struct Surface {
        let metalView: FixtureView
        var scriptGeneration: UInt64 = 1
        var particlePlayback: (preparedLayerIDs: Dictionary<Int, Int>.Keys, fixture: Void)? {
            (Dictionary(uniqueKeysWithValues: metalView.preparedParticleLayerIDs.map { ($0, 0) }).keys, ())
        }
        var preparedDirectModelAnimationVisibilityTargets: Set<SceneDynamicTarget> = []
    }
    var launchContext: SceneDesktopWallpaperLaunchContext?
    var surfaces: [Int: Surface] = [:]
    var preparedSurfaceIDs: Set<Int> = []
    var soundPlaybackRegistry: FixtureSound? = FixtureSound()
    var nextDeferredPropertyGeneration: UInt64 = 0
    var pendingDeferredLayerVisibilityUpdate: PendingDeferredLayerVisibilityUpdate?
    var evaluationTransaction = SceneEvaluationTransaction()
    init(_ context: SceneDesktopWallpaperLaunchContext) { launchContext = context }
    // PRODUCT_SOUND_OUTPUT
    func promoteAutomaticTextures() {}
    func refreshPausedBloom(previousUserValues: [SceneDynamicTarget: SceneDynamicValue],
                            in context: SceneDesktopWallpaperLaunchContext) {}
    func refreshPausedSoundProperties(in context: SceneDesktopWallpaperLaunchContext,
        candidate: ScenePropertyLiveUpdateState, changedPropertyKeys: Set<String>) -> Bool { true }

    // PRODUCT_PENDING_DECLARATION
}
