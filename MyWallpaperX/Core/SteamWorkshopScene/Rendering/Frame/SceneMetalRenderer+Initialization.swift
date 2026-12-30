import Foundation
import Metal
import QuartzCore
import simd

nonisolated extension SceneMetalRenderer {
    var hasPreparedReflectionConsumers: Bool {
        if !staticModelResources.reflectiveLayerIDs.isEmpty { return true }
        if baseMaterialProviderBindings.lightingProfileByLayerID.values.contains(where: {
            $0.reflection != nil
        }) {
            return true
        }
        guard let runtime = imageCompositor.resolvedMaterialRuntime else { return false }
        return runtime.hasSourceMaterialSceneEnvironmentConsumer || runtime.executionLayerIDs.contains {
            runtime.requiresSceneEnvironment(layerID: $0)
        }
    }

    init?(
        renderDescriptor: SceneRenderDescriptor, textureQuality: SceneTextureQuality,
        utilitySourceRoutes: [Int: SceneUtilityLayerSourceRoute.Resolution],
        verifiedXRayStageKeys: Set<SceneAuthoredEffectRenderPlan.EffectKey>,
        baseMaterialProviderBindings: SceneBaseMaterialProviderBindingProgram = .empty,
        stockNoiseTextures: SceneStockNoiseTextureStore = .empty,
        staticModelResources: ScenePreparedStaticModelResources = .empty,
        ordinaryRasterSampleCount: Int = 1,
        allowsProjectedSpotVolume: Bool = true,
        allowsSceneReflection: Bool = true,
        hasNoReflectionReceivers: Bool,
        scriptModelMaterials: [SceneScriptModelPipeline.Material] = [],
        preparesBloom: Bool,
        spotLightPlans: [Int: SceneSpotLightPlan],
        pipelineRepository: SceneImageEffectPipelineRepository,
        resolvedMaterialRuntime: SceneResolvedMaterialRuntimeBridge? = nil
    ) {
        let device = pipelineRepository.device
        guard stockNoiseTextures.deviceRegistryID == nil
            || stockNoiseTextures.deviceRegistryID == device.registryID else { return nil }
        guard let commandQueue = device.makeCommandQueue() else {
            return nil
        }
        self.device = device
        self.textureQuality = textureQuality
        self.commandQueue = commandQueue
        self.renderDescriptor = renderDescriptor
        let bloom = renderDescriptor.camera.bloom
        self.bloomPostProcess = preparesBloom
            ? SceneBloomPostProcess(
                device: device,
                pixelFormat: renderDescriptor.colorTargetFormat.metalPixelFormat,
                hdrEnabled: bloom.hdr != nil
            ) : nil
        // Both HDR routes map a distinct opaque source; accumulating scenes
        // retain raw scene color through the existing submission coordinator.
        self.displayMappingPostProcess = SceneDisplayMappingPostProcess(
            device: device,
            pixelFormat: renderDescriptor.colorTargetFormat.metalPixelFormat,
            hdrEnabled: renderDescriptor.hdrEnabled
        )
        self.baseMaterialProviderBindings = baseMaterialProviderBindings
        let baseDemands = baseMaterialProviderBindings.orderedSystemProviderDemands
        if let graphDemands = resolvedMaterialRuntime?.systemProviderDemands, !graphDemands.isEmpty {
            self.orderedSystemProviderDemands = graphDemands.union(baseDemands).sorted {
                $0.reportToken < $1.reportToken
            }
        } else {
            self.orderedSystemProviderDemands = baseDemands
        }
        self.stockNoiseTextures = stockNoiseTextures
        self.staticModelResources = staticModelResources
        self.allowsSceneReflection = allowsSceneReflection
        self.hasNoReflectionReceivers = hasNoReflectionReceivers
        let rasterSampleCount = staticModelResources.isEmpty
            ? ordinaryRasterSampleCount : (staticModelResources.pipeline?.rasterSampleCount ?? 1)
        self.scriptModelPipeline = !scriptModelMaterials.isEmpty ? SceneScriptModelPipeline(materials: scriptModelMaterials,
            device: device, format: renderDescriptor.colorTargetFormat.metalPixelFormat,
            sampleCount: rasterSampleCount
        ) : nil
        self.multisampleTargets = rasterSampleCount > 1 ? MainMultisampleTargets(sampleCount: rasterSampleCount) : nil
        self.pipelineRepository = pipelineRepository
        if baseMaterialProviderBindings.hasLitImageConsumers {
            _ = pipelineRepository.prepareLitImageLayer()
        }
        if baseMaterialProviderBindings.hasPuppetAtlasLightingConsumers {
            pipelineRepository.preparePuppetAtlasLighting()
        }
        if baseMaterialProviderBindings.hasPuppetReflectionConsumers {
            let receivers = renderDescriptor.layers.lazy.filter {
                baseMaterialProviderBindings.lightingProfile(for: $0)?.reflectsFromPuppetGeometry == true
            }
            if receivers.contains(where: { $0.effects.isEmpty }) {
                pipelineRepository.preparePuppetReflection()
            }
            if receivers.contains(where: { !$0.effects.isEmpty }) {
                pipelineRepository.preparePuppetAtlasReflection()
            }
        }
        self.imageCompositor = SceneImageLayerCompositor(
            pipelineRepository: pipelineRepository, filterMinifiedGeometry: textureQuality == .full,
            resolvedMaterialRuntime: resolvedMaterialRuntime
        )
        let visibleLayerIDs = SceneLayerVisibility.visibleLayerIDs(in: renderDescriptor)
        self.visibleLayerIDs = visibleLayerIDs
        self.spotLightRuntime = allowsProjectedSpotVolume ? SceneSpotLightRuntime(
            plans: spotLightPlans,
            pipeline: pipelineRepository.spotLight()
        ) : nil
        let camera = renderDescriptor.camera
        let canvasWidth = camera.orthoWidth ?? 0
        let canvasHeight = camera.orthoHeight ?? 0
        let drawsCanvasPointVolume = allowsProjectedSpotVolume && camera.clearEnabled
            && canvasWidth.isFinite && canvasWidth > 0 && canvasHeight.isFinite && canvasHeight > 0
            && camera.nearZ.isFinite && camera.farZ.isFinite && camera.farZ > camera.nearZ
            && staticModelResources.isEmpty && !renderDescriptor.requiresImageDepthAttachment
            && renderDescriptor.lighting?.distanceFog == nil
            && !renderDescriptor.layers.contains { $0.staticModelPath != nil || $0.usesPerspective == true }
            && renderDescriptor.layers.contains { $0.pointLight?.volumeContribution(withoutOccluders: true) != nil }
        self.drawsCanvasPointVolume = drawsCanvasPointVolume
        if drawsCanvasPointVolume {
            self.pointVolumePipelines = pipelineRepository.pointVolume(usesDepth: false)
        } else {
            self.pointVolumePipelines = staticModelResources.pipeline?.supportsCameraDepth == true
                ? pipelineRepository.pointVolume() : nil
        }
        let resolvedMaterialLayerIDs = resolvedMaterialRuntime?.executionLayerIDs ?? []
        let resolvedMaterialVisibleRootLayerIDs =
            resolvedMaterialRuntime?.visibleExecutionRootLayerIDs ?? []
        let executableUtilityConsumerLayerIDs = SceneUtilityLayerRuntimePlanner
            .executableUtilityConsumerLayerIDs(
                in: renderDescriptor,
                resolvedMaterialLayerIDs: resolvedMaterialLayerIDs
            )
        let dependencyRuntime = SceneDependencyFrameRuntime(
            descriptor: renderDescriptor,
            visibleLayerIDs:
                visibleLayerIDs.union(resolvedMaterialVisibleRootLayerIDs),
            executableUtilityConsumerLayerIDs: executableUtilityConsumerLayerIDs,
            verifiedXRayStageKeys: verifiedXRayStageKeys,
            preparedNamedInputBindingsByConsumerLayerID: resolvedMaterialRuntime?
                .preparedNamedInputBindingsByConsumerLayerID ?? [:],
            baseMaterialNamedSources: baseMaterialProviderBindings.namedSources,
            device: device
        )
        self.dependencyRuntime = dependencyRuntime
        let utilityPlans = SceneUtilityLayerRuntimePlanner.plans(
            in: renderDescriptor,
            dependencyPlan: dependencyRuntime.plan,
            resolvedMaterialLayerIDs: resolvedMaterialLayerIDs,
            sourceRoutes: utilitySourceRoutes
        )
        let utilityExecution = SceneUtilityLayerRuntimePlanner.execution(
            in: renderDescriptor, plans: utilityPlans
        )
        self.utilityExecution = utilityExecution
        let byID = Dictionary(
            uniqueKeysWithValues: renderDescriptor.layers.map { ($0.id, $0) }
        )
        let authoredLayers = utilityExecution.orderedLayerIDs.compactMap {
            byID[$0]
        }
        self.authoredLayers = authoredLayers
        self.orderedLayerIDs = authoredLayers.map(\.id)
        self.renderLayerIDs = Set(self.orderedLayerIDs)
        self.framebufferSourceLayerIDs = Set(authoredLayers.compactMap {
            $0.utilityLayer?.framebufferSource == nil ? nil : $0.id
        })
        self.layersByID = byID
        self.imageMaterialStateLayerIDs = Set(renderDescriptor.layers.compactMap {
            $0.imageMaterialRenderState == nil ? nil : $0.id
        })
        self.lightLayerIDs = SceneLightSnapshot.orderedLightLayerIDs(
            descriptor: renderDescriptor,
            layersByID: byID
        )
        let worldFramesByLayerID = SceneLayerWorldFrameResolver.compute(
            descriptor: renderDescriptor,
            byID: byID
        )
        self.worldFramesByLayerID = worldFramesByLayerID
        self.parallaxByLayerID = SceneLayerParallax.resolveAll(layersByID: byID)
    }
}
