import Foundation
import Metal

struct SceneDesktopWallpaperLaunchContext {
    let renderDescriptor: SceneRenderDescriptor
    let canKeepOrdinaryPostProcessingWithoutBloom: Bool
    let hasNoReflectionReceivers: Bool
    let mayReadSourceSceneEnvironment: Bool
    let automaticMipZoomUpperBound: Float?
    let preparedParticleAssets: SceneParticleAssetGraph
    let particleLayerIDs: Set<Int>
    let textureQuality: SceneTextureQuality
    let hasNoTierSensitiveTextures: Bool
    let particleVisibilityRequirements: [Int: Set<Int>]
    var preparedParticleVisibilityLayerIDs: Set<Int> {
        Set(particleVisibilityRequirements.values.joined())
    }
#if DEBUG
    typealias EffectEvidence = SceneEffectAdmissionCatalog
#else
    typealias EffectEvidence = Set<SceneAuthoredEffectRenderPlan.EffectKey>
#endif
    let effectEvidence: EffectEvidence
    var verifiedXRayStageKeys: Set<SceneAuthoredEffectRenderPlan.EffectKey> {
#if DEBUG
        effectEvidence.verifiedXRayStageKeys
#else
        effectEvidence
#endif
    }
    let resolvedMaterialCatalog: SceneResolvedMaterialRuntimeCatalog
    let resolvedMaterialExecutionCapabilities:
        SceneResolvedMaterialExecutionCapabilityCatalog
    let materialAssetCatalog: SceneMaterialAssetTextureCatalog
    let stockNoiseTextures: SceneStockNoiseTextureStore
    let preparedDeviceResources: ScenePreparedDeviceResources
    let rasterSamples: (requested: Int, device: Int)
    let preparedFirstSurfaceRuntime: ScenePreparedFirstSurfaceRuntime
    let timelineProgram: SceneTimelineProgram
    let timelinePlaybackRuntime: SceneTimelinePlaybackRuntime
    let textureAnimationPlaybackRuntime: SceneTextureAnimationPlaybackRuntime
    let puppetAnimationPlaybackRuntime: ScenePuppetAnimationPlaybackRuntime
    let sceneScriptCursorProgram: SceneScriptCursorProgram
    let propertyVectorScriptProgram: SceneScriptVectorProgram
    let propertyVectorPassCandidateTargets: Set<SceneDynamicTarget>
    let propertyVectorPassConsumerTargets: Set<SceneDynamicTarget>
    let propertyVectorPassFailedTargets: Set<SceneDynamicTarget>
    let propertyVectorMediaTargets: Set<SceneDynamicTarget>
    let sceneScriptVectorMediaRoute: SceneScriptVectorMediaRouteState
    let sceneScriptScalarProgram: SceneScriptScalarProgram
    let spotLightPlans: [Int: SceneSpotLightPlan]
    let sceneScriptStringProgram: SceneScriptStringProgram
    let sceneScriptDynamicLayerRuntime: SceneScriptDynamicLayerRuntime
    let sceneScriptStorageSession: SceneScriptLocalStorageSession?
    let frameSchema: SceneDesktopWallpaperLaunchFrameSchema
    var sceneScriptStatefulTargets: Set<SceneDynamicTarget> {
        frameSchema.sceneScriptStatefulTargets
    }
    var dynamicDefinitionIndex: SceneDynamicSnapshotDefinitionIndex {
        frameSchema.dynamicDefinitionIndex
    }
    let baseMaterialProviderBindings: SceneBaseMaterialProviderBindingProgram
    let soundPlaybackProgram: SceneSoundPlaybackProgram
    var liveState: ScenePropertyLiveUpdateState
    let privateMediaCacheDirectory: URL
    let resourceView: SceneResourceView
    let logURL: URL?
    let recordID: String?
    let capturesExecutionObservations: Bool
    var userShortcuts: ScenePlaybackShortcutConfiguration = .empty
    var userShortcutKeys: Set<String> = []
    var userTextureDemands: Set<SceneUserPropertyTextureIdentity> = []
    var userTextureColorBudget: SceneUserPropertyTextureLoader.ColorBudget = [:]
    var userTextureProjection: [String: SceneAutomaticTextureProjection.Source] = [:]

    func requiresSystemMedia(excludingLayerIDs: Set<Int>) -> Bool {
        !propertyVectorScriptProgram.mediaOwnerRegistrations.isEmpty
            || !sceneScriptScalarProgram.mediaOwnerRegistrations.isEmpty
            || !sceneScriptStringProgram.mediaOwnerRegistrations.isEmpty
            || baseMaterialProviderBindings.baseMaterialBindings.values.contains {
                !excludingLayerIDs.contains($0.layerID) && $0.provider.isSystemProvider
            }
            || resolvedMaterialExecutionCapabilities.systemProviderConsumerLayerIDs.contains { provider, layerIDs in
                (provider.name == SceneBaseMaterialProviderBindingProgram.currentIdentity
                    || provider.name == SceneBaseMaterialProviderBindingProgram.previousIdentity)
                    && !layerIDs.subtracting(excludingLayerIDs).isEmpty
            }
    }

    func makeSurfacePreparationInput(
        dynamicValues: SceneDynamicSnapshot,
        topology: SceneScriptLayerTopologySnapshot,
        audioInput: SceneParticleAudioInput,
        sceneTime: Double = 0
    ) -> SceneSurfacePreparationInput {
        SceneSurfacePreparationInput(
            descriptor: renderDescriptor,
            particleAssets: preparedParticleAssets,
            baseImages: preparedDeviceResources.baseImages,
            device: preparedDeviceResources.device,
            visibilityLayerIDs: preparedParticleVisibilityLayerIDs,
            dynamicValues: dynamicValues, topology: topology, audioInput: audioInput,
            sceneTime: sceneTime,
            materialCatalog: resolvedMaterialCatalog,
            materialCapabilities: resolvedMaterialExecutionCapabilities,
            materialAssets: materialAssetCatalog,
            firstMaterialRuntime: preparedFirstSurfaceRuntime.take(),
            terminalSamples: rasterSamples.device,
            particleColorMipSelection: preparedDeviceResources.particleColorMipSelection,
            capturesExecutionObservations: capturesExecutionObservations
        )
    }

}

struct SceneSurfacePreparationInput {
    let descriptor: SceneRenderDescriptor
    let particleAssets: SceneParticleAssetGraph
    let baseImages: ScenePreparedBaseImageResources
    let device: MTLDevice
    let visibilityLayerIDs: Set<Int>
    let dynamicValues: SceneDynamicSnapshot
    let topology: SceneScriptLayerTopologySnapshot
    let audioInput: SceneParticleAudioInput
    let sceneTime: Double
    let materialCatalog: SceneResolvedMaterialRuntimeCatalog
    let materialCapabilities: SceneResolvedMaterialExecutionCapabilityCatalog
    let materialAssets: SceneMaterialAssetTextureCatalog
    let firstMaterialRuntime: SceneResolvedMaterialRuntimeBridge?
    let terminalSamples: Int
    let particleColorMipSelection: SceneOrdinaryImageMipSelection?
    let capturesExecutionObservations: Bool

    func prepare(displayIDs: [CGDirectDisplayID], cancellation: SceneWallpaperLaunchCancellation?,
                 reuseRootPrewarm: Bool = false) throws -> [SceneDesktopWallpaperSession.PreparedSurface] {
        try cancellation?.check()
        let destroyedLayerIDs = topology.destroyedAuthoredLayerIDs
        let particleDescriptor = destroyedLayerIDs.isEmpty ? descriptor : descriptor.applying(topology)
        let layerImage = baseImages.particleLayerImageCompilation(
            descriptor: particleDescriptor, destroyedIDs: destroyedLayerIDs)
        let automaticColors = baseImages.automaticParticleColorBindings()
        let rootPrewarmBatch = reuseRootPrewarm && displayIDs.count > 1
            ? SceneParticleRuntime.RootPrewarmBatch() : nil
        var particleWorld: SceneParticleRuntime.PreparedWorldInput?
        var prepared: [SceneDesktopWallpaperSession.PreparedSurface] = []
        do {
            for displayID in displayIDs {
                try cancellation?.check()
                if displayIDs.count > 1, particleWorld == nil {
                    particleWorld = .init(descriptor: particleDescriptor, dynamicValues: dynamicValues)
                }
                let playback = SceneParticlePlaybackState(
                    descriptor: particleDescriptor, preparedAssets: particleAssets,
                    device: device, textureLoader: baseImages.textureLoader,
                    layerImage: layerImage,
                    colorMipSelection: particleColorMipSelection, automaticColors: automaticColors,
                    preparedParticleVisibilityLayerIDs: visibilityLayerIDs,
                    initialDynamicValues: dynamicValues, initialPlayback: topology.particlePlayback,
                    initialAudioInput: audioInput,
                    initialSceneTime: sceneTime,
                    destroyedAuthoredLayerIDs: destroyedLayerIDs,
                    preparedWorld: particleWorld,
                    rootPrewarmBatch: rootPrewarmBatch,
                    shouldCancelPrewarm: { cancellation?.isCancelled == true })
                let material = prepared.isEmpty ? firstMaterialRuntime : nil
                prepared.append(.init(displayID: displayID, playback: playback,
                    materialRuntime: material ?? ScenePreparedDeviceResources.makeMaterialRuntime(
                        catalog: materialCatalog, capabilities: materialCapabilities,
                        assets: materialAssets, device: device, terminalSamples: terminalSamples,
                        capturesExecutionObservations: capturesExecutionObservations)))
                try cancellation?.check()
            }
            return prepared
        } catch {
            for surface in prepared { _ = surface.playback.teardown(reason: "preparationCancelled") }
            throw error
        }
    }
}

/// Prepares exactly one surface-scoped resolved-material runtime while the
/// launch worker continues compiling SceneScript Programs. The prepared
/// runtime is consumed by the first surface only; later displays still receive
/// independent graph/history/epoch owners.
final class ScenePreparedFirstSurfaceRuntime {
    private let lock = NSLock()
    private var runtime: SceneResolvedMaterialRuntimeBridge?

    init(_ runtime: SceneResolvedMaterialRuntimeBridge) {
        self.runtime = runtime
    }

    func take() -> SceneResolvedMaterialRuntimeBridge? {
        lock.lock()
        defer { lock.unlock() }
        let value = runtime
        runtime = nil
        return value
    }
}

extension ScenePreparedBaseImageResources {
    static func automaticParticleColorUses(
        _ assets: SceneParticleAssetGraph, descriptor: SceneRenderDescriptor,
        potentiallyVisible: Set<Int>, preserving: Set<Int>, changingTransforms: Set<Int>
    ) -> [SceneResourceView.FileInput: [Int: SceneParticleColorProjection]] {
        let projections = assets.automaticColorProjections(in: descriptor, preserving: preserving,
            changingTransforms: changingTransforms)
        let visible = SceneLayerVisibility.visibleLayerIDs(in: descriptor).union(potentiallyVisible)
        let children = Set(assets.assetsByPath.values.flatMap(\.childPaths))
        var uses: [SceneResourceView.FileInput: [Int: SceneParticleColorProjection]] = [:]
        var exact: Set<SceneResourceView.FileInput> = []
        for asset in assets.assetsByPath.values {
            if children.contains(asset.relativePath), case let .file(input)? = asset.textureSource { exact.insert(input) }
            if case let .file(input)? = asset.refraction?.normalTextureSource { exact.insert(input) }
        }
        for layer in descriptor.layers where visible.contains(layer.id) {
            guard let path = layer.particlePath.map(SceneParticleAssetGraphLoader.normalizedPath),
                  case let .file(input)? = assets.assetsByPath[path]?.textureSource else { continue }
            if let projection = projections[layer.id] {
                uses[input, default: [:]][layer.id] = projection
            } else {
                exact.insert(input)
            }
        }
        // Empty use identifies a consumer whose source must keep its existing representation.
        for input in exact { uses[input] = [:] }
        return uses
    }

    func automaticParticleColorBindings() -> [Int: SceneParticleAutomaticColor] {
        deferredLock.withLock { automaticParticleColors }
    }
}
