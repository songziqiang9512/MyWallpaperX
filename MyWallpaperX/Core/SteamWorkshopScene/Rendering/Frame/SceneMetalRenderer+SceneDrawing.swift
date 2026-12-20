import Foundation
import Metal
import QuartzCore
import simd

nonisolated extension SceneMetalRenderer {
    /// Produces frame-local passes and leases into renderFrame's rollback
    /// scope; admission and prepass never acquire submission ownership.
    func encodeSceneDrawing(
        imageTextures: SceneBaseImageTextureSnapshot, textureUseRevision: UInt64?,
        layerTopology: SceneScriptLayerTopologySnapshot?,
        userPropertyTextures: [String: MTLTexture],
        userPropertyTextureStates: [SceneUserPropertyTextureIdentity: SceneTextureProviderState],
        mediaThumbnail: SceneMediaThumbnailTextureStore.Snapshot,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling],
        imagePipeline: SceneImageLayerPipeline?,
        frameProjection: SceneMetalRendererFrameWorldProjection,
        frameVisibleLayerIDs: Set<Int>, frameLightSnapshot: SceneLightSnapshot,
        pointVolumePipeline: ScenePointVolumePipeline?, drawsCanvasPointVolume: Bool, activeSpotLight: SceneSpotLightRuntime?,
        preparedParticleBatches: [SceneParticleDrawBatch],
        particlePipeline: SceneParticleMetalPipeline?,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameContext: SceneFrameContext,
        bloom: SceneBloomConfiguration,
        allowsSceneReflection: Bool,
        cameraFrame: SceneParticleCameraFrame,
        freeBackdrop: (rgb: UInt32, texture: MTLTexture)?,
        encodeSourceUpdates: ((MTLCommandBuffer, SceneSourceUpdateTransaction, StaticModelFrame) -> Void)?,
        performanceTelemetry: SceneFramePerformanceTelemetry?,
        drawable: CAMetalDrawable,
        commandBuffer: MTLCommandBuffer,
        sourceUpdateTransaction: SceneSourceUpdateTransaction,
        modelFrame: StaticModelFrame,
        effectExecutionTrace: SceneEffectExecutionFrameTrace?,
        mainTarget: MTLTexture, multisampleTargets: MainMultisampleTargets?,
        sceneColor: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?,
        displayMappingInput: inout SceneDisplayMappingPostProcess.Input,
        volumeUse: inout SceneVolumeUse.Rendered,
        frameDepthLeases: inout [SceneParticleDepthTargetLease],
        particleBatches: inout [SceneParticleMetalPipeline.PreparedBatch],
        particlePerformanceObservations: inout [SceneParticlePerformanceObservation]?,
        mainPassForSubmission: inout SceneMainPassEncoder?,
        reflectionFrame: inout ReflectionFrame?,
        compositionGroupRuntime: inout SceneCompositionGroupFrameRuntime?,
        initialVideoPresentation: inout InitialVideoPresentation?
    ) -> FrameOutcome? {
        var imageTextures = imageTextures
#if DEBUG
        performanceTelemetry?.beginStage("source-update")
#endif

#if DEBUG
        let hubSourceUpdateStart = ProcessInfo.processInfo.systemUptime
#endif
        encodeSourceUpdates?(commandBuffer, sourceUpdateTransaction, modelFrame)
#if DEBUG
        performanceTelemetry?.endStage("source-update")
#endif

#if DEBUG
        hubStage(.sourceUpdateMicros, hubSourceUpdateStart)
#endif
#if DEBUG
        performanceTelemetry?.beginStage("world-resolve")
#endif

#if DEBUG
        let hubWorldResolveStart = ProcessInfo.processInfo.systemUptime
#endif
        let frameDescriptor = frameProjection.descriptor
        let frameLayersByID = frameProjection.layersByID
        let frameWorldFrames = frameProjection.worldFrames
#if DEBUG
        performanceTelemetry?.endStage("world-resolve")
#endif

#if DEBUG
        hubStage(.worldResolveMicros, hubWorldResolveStart)
#endif
#if DEBUG
        performanceTelemetry?.beginStage("prologue")
#endif

#if DEBUG
        let hubPrologueStart = ProcessInfo.processInfo.systemUptime
#endif
        let viewportSize = frameContext.screenSize
        let time = Float(frameContext.sceneTime)
        let parallaxMouseNormalized = frameContext.cameraParallaxPosition
        let parallaxConfiguration = parallaxConfiguration(
            cameraFrame: cameraFrame,

            viewportSize: viewportSize,
            cameraProperties: frameContext.cameraProperties,
            allowsMouseParallax: frameContext.allowsMouseParallax
        )
        if parallaxConfiguration.enabled && !staticModelResources.isEmpty {
            modelFrame.cameraParallaxOffset = { layer in
                self.parallaxOffset(for: layer, worldFramesByLayerID: frameWorldFrames,
                    mouseNormalized: parallaxMouseNormalized, configuration: parallaxConfiguration)
            }
        }
        let activeStaticModelNamedAlbedoLayerIDs = Set(frameVisibleLayerIDs
            .intersection(staticModelResources.namedAlbedoLayerIDs).filter { layerID in
                staticModelResources[layerID]?.contains { entry in
                    guard case .named = entry.albedoSource else { return false }
                    return staticModelUsesAlbedoFallback(entry)
                } == true
            })
#if DEBUG
        performanceTelemetry?.beginStage("prepass-encoder")
#endif

        let sourceGeometriesByRootID = Dictionary(uniqueKeysWithValues:
            frameProjection.utilityExecution.localSourceRootIDs.compactMap { rootID -> (Int, SceneCompositionSourceGeometry)? in
                guard let layer = frameLayersByID[rootID] else { return nil }
                let model = imageModelMatrix(
                    for: layer, worldFramesByLayerID: frameWorldFrames,
                    parallaxMouseNormalized: parallaxMouseNormalized,
                    configuration: parallaxConfiguration,
                    visibleHalfExtents: cameraFrame.coverHalfExtents,
                    usesPerspective: false, dynamicValues: frameContext.dynamicValues
                )
                return SceneCompositionSourceGeometry(
                    authoredRenderSizeWH: layer.renderSizeWH,
                    worldMVP: cameraFrame.orthographicViewProjection * model
                ).map { (rootID, $0) }
            })
        let canvasBackdrop: SceneMainPassEncoder.CanvasBackdrop?
        if let freeBackdrop, let imagePipeline, imagePipeline.pixelFormat == mainTarget.pixelFormat,
           frameDescriptor.camera.clearEnabled,
           let width = frameDescriptor.camera.orthoWidth, let height = frameDescriptor.camera.orthoHeight {
            canvasBackdrop = makeCanvasBackdrop(rgb: freeBackdrop.rgb, texture: freeBackdrop.texture, pipeline: imagePipeline,
                projection: cameraFrame.orthographicViewProjection, width: width, height: height)
        } else {
            canvasBackdrop = nil
        }
        let (mainPass, groups) = makeScenePass(target: mainTarget,
            clearEnabled: frameDescriptor.camera.clearEnabled || (sceneColor != nil && sceneColor?.previous == nil),
            dynamicValues: frameContext.dynamicValues,
            pool: offscreenTexturePool,
            viewportSize: viewportSize, commandBuffer: commandBuffer,
            utilityExecution: frameProjection.utilityExecution,
            sourceGeometriesByRootID: sourceGeometriesByRootID,
            imagePipeline: imagePipeline, canvasBackdrop: canvasBackdrop)
#if DEBUG
        mainPass.compositionTrace = effectExecutionTrace
#endif
        mainPass.textureUse = textureUseRevision.map { SceneTextureUseSample(revision: $0) }
        compositionGroupRuntime = groups
        mainPassForSubmission = mainPass
#if DEBUG
        performanceTelemetry?.endStage("prepass-encoder")
#endif

        let reflection = ReflectionFrame(pool: offscreenTexturePool, mainPass: mainPass,
            groupRuntime: compositionGroupRuntime, commandBuffer: commandBuffer,
            frameEpoch: textureRegistry.frameEpoch)
        reflectionFrame = reflection
        let environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?
        if allowsSceneReflection { environmentSource = { reflection.resolve($0) } }
        else { environmentSource = nil }
#if DEBUG
        performanceTelemetry?.beginStage("prepass-particles")
#endif
        // Upload once before depth qualification, so only actual particle draws
        // participate in the original mandatory resource order.
        let groupMembers = frameProjection.utilityExecution.memberRootsByLayerID
        var hasOrthographicRootDepthWriter: Bool?
        particleBatches = particlePipeline?.prepare(preparedParticleBatches) { id in
            guard cameraFrame.defaultsToPerspective, let layer = frameLayersByID[id],
                  groupMembers[id] == nil, cameraFrame.resolvesPerspective(for: layer) else { return false }
            if let hasOrthographicRootDepthWriter { return !hasOrthographicRootDepthWriter }
            let mixedProjection = !staticModelResources.isEmpty && frameVisibleLayerIDs.contains { modelID in
                guard staticModelResources[modelID]?.contains(where: \.writesDepth) == true,
                      let model = frameLayersByID[modelID], groupMembers[modelID] == nil,
                      !cameraFrame.resolvesPerspective(for: model) else { return false }
                return SceneDynamicLayerValues.alpha(layerID: modelID, authoredValue: model.alpha,
                    snapshot: frameContext.dynamicValues) > 0
            }
            hasOrthographicRootDepthWriter = mixedProjection
            return !mixedProjection
        } ?? []
        let particleBatchesByID = Dictionary(grouping: particleBatches, by: \.draw.layerID)
#if DEBUG
        performanceTelemetry?.endStage("prepass-particles")
#endif
        let framebufferSourceLayerIDs: Set<Int> = imagePipeline?.supportsReadOnlyDepth == true
            ? frameProjection.framebufferSourceLayerIDs : []
        let requestedFramebufferSources = framebufferSourceLayerIDs.intersection(frameVisibleLayerIDs)
            .intersection(frameProjection.utilityExecution.captureLayerIDs)
        // Only prepared policy IDs are inspected. Source/effect programs retain
        // their coordinate ABI; this policy belongs to the ordinary terminal.
        var ordinaryDepthLayerIDs: Set<Int> = []
        var layerDepths: [Int: Float] = [:]
        var mayOrderText = false
        let sortsTransparency = frameDescriptor.transparentSorting == true
        if let imagePipeline {
            for id in frameProjection.imageMaterialStateLayerIDs.intersection(frameVisibleLayerIDs) {
                guard let layer = frameLayersByID[id],
                      let state = layer.imageMaterialRenderState, layer.utilityLayer == nil,
                      imageTextures.geometryProducts[id] == nil,
                      (compositionGroupRuntime?.renderPass(forLayerID: id) === mainPass
                        || compositionGroupRuntime == nil) else { continue }
                let additiveImage = state.supportsImageAdditiveRGB
                if additiveImage {
                    guard !dependencyRuntime.requiresGraphOutputCapture(for: id),
                          !dependencyRuntime.requiresEffect(for: id) else { continue }
                } else {
                    guard cameraFrame.defaultsToPerspective,
                          cameraFrame.resolvesPerspective(for: layer) else { continue }
                    if layer.contentKind == "solid", !layer.effects.isEmpty,
                       let claim = imageCompositor.preflightResolvedMaterialClaim(layerID: id).execution,
                       initialResolvedTerminalReplayTarget(
                           claim: claim, layer: layer, cameraFrame: cameraFrame,
                           imageTextures: imageTextures, isVisible: true, mainSource: mainTarget
                       ) != nil {
                        continue
                    }
                }
                guard imagePipeline.supports(state) else {
                    // Optional RGB policy failure keeps the prior safe image
                    // output. Existing required depth/state failures stay local.
                    if !additiveImage { modelFrame.unavailableImageMaterialLayerIDs.insert(id) }
                    continue
                }
                modelFrame.imageMaterialStates[id] = state
                if groups == nil, layer.contentKind == "text", imagePipeline.supportsReadOnlyDepth {
                    mayOrderText = mayOrderText || sortsTransparency || state.depthWrite == .enabled
                } else if groups == nil, sortsTransparency,
                          layer.contentKind == "image" || (layer.contentKind == "solid" && layer.effects.isEmpty) {
                    layerDepths[id] = worldTransparencyDepth(layer, state: state, cameraFrame: cameraFrame,
                        worldFrame: frameWorldFrames[id], utility: frameProjection.utilityExecution,
                        allowsPlainLayerSource: true)
                }
                if state.requiresDepthAttachment { ordinaryDepthLayerIDs.insert(id) }
            }
        }
        let utilityExecution = frameProjection.utilityExecution
        var backgroundCuts: Set<Int> = []
        if sortsTransparency, cameraFrame.defaultsToPerspective, imagePipeline != nil {
            backgroundCuts = utilityExecution.captureLayerIDs.filter { id in
                guard frameVisibleLayerIDs.contains(id), let layer = frameLayersByID[id],
                      layer.hasIndependentBackgroundPlacement,
                      layer.hasPerspectiveGeometryConsumer, cameraFrame.resolvesPerspective(for: layer),
                      !hasWorldOrderTextureDependency(id), (layer.colorBlendMode ?? 0) == 0,
                      let claim = imageCompositor.preflightResolvedMaterialClaim(layerID: id).execution
                else { return false }
                return claim.sourceRoute == .capturedMainTargetTexture
                    && claim.dependencyOwnership == .none && claim.sceneBackgroundRequirement == nil
            }
        }
        let reorderedLayers = mayOrderText || !layerDepths.isEmpty || !backgroundCuts.isEmpty
            ? worldTransparencyOrder(frameProjection.orderedLayers, layerDepths: layerDepths,
                sorting: sortsTransparency, mayOrderText: mayOrderText, modelFrame: modelFrame,
                visible: frameVisibleLayerIDs, cameraFrame: cameraFrame, snapshot: frameContext.dynamicValues,
                worldFrames: frameWorldFrames, utility: utilityExecution,
                backgroundCuts: backgroundCuts, particleBatches: particleBatchesByID, activeSpotLight: activeSpotLight) : nil
        let orderedLayers = reorderedLayers ?? frameProjection.orderedLayers
        let runtime = imageCompositor.resolvedMaterialRuntime
        let executionLayerIDs = runtime?.executionLayerIDs ?? []
        let nativeRootTargets = frameDescriptor.camera.clearEnabled && groups == nil
            && activeStaticModelNamedAlbedoLayerIDs.isEmpty
            ? multisampleTargets : nil
        func allowsNativeOrdinaryLayer(
            _ layer: SceneRenderDescriptor.Layer, samples: Int, allowsAlphaCoverage: Bool = false
        ) -> Bool {
            if layer.contentKind == "particle" {
                guard let batches = particleBatchesByID[layer.id] else { return true }
                return particlePipeline?.supportsMultisampleRoot(batches, samples: samples,
                    allowsAlphaCoverage: allowsAlphaCoverage) == true
            }
            guard imagePipeline?.multisampleRasterSampleCount == samples,
                  layer.utilityLayer == nil, (layer.colorBlendMode ?? 0) == 0,
                  imageTextures.geometryProducts[layer.id] == nil,
                  baseMaterialProviderBindings.lightingProfile(for: layer)?
                    .drawsSurface(allowsSceneReflection: allowsSceneReflection) != true
            else { return false }
            return modelFrame.imageMaterialStates[layer.id].map {
                imagePipeline?.supports($0, rasterSampleCount: samples) == true
            } ?? true
        }
        func firstNativeModelLayer(_ precomputed: [Int: [StaticModelDraw]]? = nil) -> Int? {
            self.firstNativeModelLayer(precomputed, orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
                worldFrames: frameWorldFrames, snapshot: frameContext.dynamicValues, layerByID: frameLayersByID,
                cameraFrame: cameraFrame, modelFrame: modelFrame, allowsSceneReflection: allowsSceneReflection)
        }
        var rootMultisample: RootMultisamplePlan?
        if let targets = nativeRootTargets, !staticModelResources.isEmpty,
           !ordinaryDepthLayerIDs.isEmpty
               || (!particleBatchesByID.isEmpty && !utilityExecution.plansByTriggerLayerID.isEmpty),
           requestedFramebufferSources.isEmpty,
           dependencyRuntime.nonStaticModelProviderLayerIDs.isEmpty,
           dependencyRuntime.previousProviderLayerIDs.isEmpty,
           runtime?.hasSourceMaterialSceneEnvironmentConsumer != true,
           let plan = clearRootMultisamplePlan(orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
               graphLayers: executionLayerIDs.intersection(frameVisibleLayerIDs),
               utility: utilityExecution, layersByID: frameLayersByID, activeSpotLight: activeSpotLight,
               allowsOrdinaryLayer: { allowsNativeOrdinaryLayer($0, samples: targets.sampleCount) },
               canPrepareLocalOutput: { layer in
                   guard layer.contentKind == "image", ordinaryDepthLayerIDs.contains(layer.id),
                         imageTextures.initialVideoReadiness?[layer.id] == nil,
                         !dependencyRuntime.isStaticModelSourceProvider(layer.id),
                         runtime?.requiresSceneEnvironment(layerID: layer.id) != true,
                         let claim = imageCompositor.preflightResolvedMaterialClaim(layerID: layer.id).execution
                   else { return false }
                   return claim.sourceRoute == .capturedLayerTexture
                       && claim.dependencyOwnership == .none && claim.sceneBackgroundRequirement == nil
               }, firstModelIndex: { firstNativeModelLayer() },
               tailUsesCameraDepth: { layer in
                   (modelFrame.prepared?[layer.id]?.isEmpty == false)
                       || modelFrame.imageMaterialStates[layer.id]?.requiresDepthAttachment == true
                       || particleBatchesByID[layer.id]?.isEmpty == false
               }),
           mainPass.prepareMultisampling(targets.forTarget(mainTarget)) {
            rootMultisample = plan
        }
        let unavailableDepthConsumers = unavailableSharedTerminalDepthLayers(
            requestedFramebufferSources, state: modelFrame, orderedLayers: orderedLayers,
            ordinaryLayerIDs: ordinaryDepthLayerIDs,
            visible: frameVisibleLayerIDs, worldFrames: frameWorldFrames, snapshot: frameContext.dynamicValues,
            batches: particleBatchesByID, particlePipeline: particlePipeline,
            mainPass: mainPass, groups: compositionGroupRuntime,
            commandBuffer: commandBuffer, leases: &frameDepthLeases)
        modelFrame.unavailableImageMaterialLayerIDs.formUnion(
            unavailableDepthConsumers.intersection(ordinaryDepthLayerIDs))
        let rejectedFramebufferSources = unavailableDepthConsumers.intersection(requestedFramebufferSources)
        let unavailableFramebufferSources = framebufferSourceLayerIDs.subtracting(requestedFramebufferSources)
            .union(rejectedFramebufferSources)
        let unavailableTerminalLayers = unavailableFramebufferSources
            .union(modelFrame.unavailableImageMaterialLayerIDs)
        if let reason = modelFrame.sceneDepthFailureReason {
            compositionGroupRuntime?.closeAllGroupEncoders()
            mainPass.closeForOffscreen()
            return .dropped(reasonCode: reason)
        }
        if let reason = modelFrame.depthDeferralReason {
            compositionGroupRuntime?.closeAllGroupEncoders()
            mainPass.closeForOffscreen()
            return .deferred(reasonCode: reason)
        }
        for layerID in rejectedFramebufferSources {
            utilityCaptureTelemetry.record(layerID: layerID, encoded: false, on: commandBuffer)
        }
#if DEBUG
        performanceTelemetry?.beginStage("frame-admission")
#endif

#if DEBUG
        let hubFrameAdmissionStart = ProcessInfo.processInfo.systemUptime
#endif
        let omittedPrivateLayerIDs = (runtime?.privateLayerAlphaPreservingIDs ?? []).filter { id in
            guard frameVisibleLayerIDs.contains(id), let layer = frameLayersByID[id],
                  layer.utilityLayer == nil,
                  SceneBlendModeShaderSource.keepsBackdropAtZeroOpacity(layer.colorBlendMode ?? 0),
                  imageTextures.geometryProducts[id] != nil || layer.contentKind == "image",
                  !ordinaryDepthLayerIDs.contains(id),
                  utilityExecution.memberRootsByLayerID[id] == nil,
                  frameLightSnapshot.distanceFogColor.w == 0,
                  !dependencyRuntime.requiresCapture(for: id) else { return false }
            return SceneDynamicLayerValues.alpha(layerID: id, authoredValue: layer.alpha,
                snapshot: frameContext.dynamicValues) == 0
        }
        let liveLayerIDs = frameProjection.renderLayerIDs.subtracting(unavailableTerminalLayers)
            .subtracting(omittedPrivateLayerIDs)
        let availableExecutionLayerIDs = executionLayerIDs.intersection(liveLayerIDs)
        guard let sourcePlan = dependencyRuntime.sourcePreparationPlan(
            authoredLayerIDs: reorderedLayers?.map(\.id) ?? frameProjection.orderedLayerIDs,
            availableExecutionLayerIDs: availableExecutionLayerIDs,
            visibleRootLayerIDs: frameVisibleLayerIDs,
            directConsumers: (activeStaticModelNamedAlbedoLayerIDs, replacedNamedBaseMaterialConsumers(visible: frameVisibleLayerIDs)),
            topologyRevision: layerTopology?.topologyRevision ?? 0,
            sourceAfterLayerIDByLayerID: {
                resolvedMaterialUtilitySourceCuts(orderedLayers: orderedLayers,
                    availableExecutionLayerIDs: availableExecutionLayerIDs, visibleLayerIDs: frameVisibleLayerIDs,
                    layersByID: frameLayersByID, utilityExecution: utilityExecution)
            }
        ) else {
            imageCompositor.recordResolvedMaterialFramePreflightFailure(
                "resolved-material-preparation-order-invalid")
            _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
            return .dropped(reasonCode: "resolved-material-preparation-order-invalid")
        }
        let resolvedMaterialFrameAdmission = admitResolvedMaterialFrameTargets(
            imageTextures: imageTextures,
            observesTextureUse: mainPass.textureUse != nil,
            frameVisibleLayerIDs: frameVisibleLayerIDs,
            sourcePlan: sourcePlan,
            performanceTelemetry: performanceTelemetry,
            specializedBaseTextureSamplings: specializedBaseTextureSamplings,
            imagePipeline: imagePipeline,
            userPropertyTextures: userPropertyTextures,
            userPropertyStates: userPropertyTextureStates,
            mediaThumbnail: mediaThumbnail,
            offscreenTexturePool: offscreenTexturePool,
            frameContext: frameContext,
            worldFramesByLayerID: frameWorldFrames,
            cameraFrame: cameraFrame,
            parallaxConfiguration: parallaxConfiguration,
            mainTarget: mainTarget,
            commandBuffer: commandBuffer,
            environmentSource: environmentSource,
            frameLightSnapshot: frameLightSnapshot,
            compositionGroupRuntime: compositionGroupRuntime,
            layersByID: frameLayersByID,
            liveLayerIDs: liveLayerIDs,
            utilityExecution: frameProjection.utilityExecution
        )
#if DEBUG
        performanceTelemetry?.endStage("frame-admission")
#endif

#if DEBUG
        hubStage(.frameAdmissionMicros, hubFrameAdmissionStart)
#endif
        let resolvedMaterialFrameTargetPlans: [Int: SceneResolvedMaterialFrameTargetPlan]
        let preparationSchedule: SceneDependencyRenderPlan.PreparationSchedule
        var preparationRequests: [SceneResolvedMaterialRuntimeBridge.FramePreparationRequest]
        let resourceBundle: SceneResolvedMaterialFrameResourceBundle?
        switch resolvedMaterialFrameAdmission {
        case let .ready(plans, schedule, requests, bundle):
            resolvedMaterialFrameTargetPlans = plans
            preparationSchedule = schedule
            preparationRequests = requests
            resourceBundle = bundle
        case let .deferred(reasonCode):
            return .deferred(reasonCode: reasonCode)
        case let .rejected(reasonCode):
            return .dropped(reasonCode: reasonCode)
        }
        defer { resourceBundle?.cancel() }
#if DEBUG
        performanceTelemetry?.endStage("prologue")
#endif

#if DEBUG
        hubStage(.prologueMicros, hubPrologueStart)
#endif
#if DEBUG
        performanceTelemetry?.beginStage("prepass")
#endif

#if DEBUG
        let hubPrepassStart = ProcessInfo.processInfo.systemUptime
#endif
        let shadowLights = modelFrame.shadowDimensionLimit == nil ? [] : frameLightSnapshot.shadowLights
        modelFrame.shadowLights = shadowLights
        if !staticModelResources.failedShadowReceiverLayerIDs.isDisjoint(with: frameVisibleLayerIDs),
           (modelFrame.shadowDimensionLimit == nil ? frameLightSnapshot.hasShadowLights : !modelFrame.shadowLights.isEmpty) {
            modelFrame.hadEligibleShadowReceiver = true
        }
        let hasShadowReceiver = !shadowLights.isEmpty && orderedLayers.contains { layer in
            frameVisibleLayerIDs.contains(layer.id)
                && staticModelResources[layer.id]?.contains(where: { $0.material.receivesLighting }) == true
        }
        let preparesNamedModelShadow = hasShadowReceiver && !activeStaticModelNamedAlbedoLayerIDs.isEmpty
        let shadowCandidates = hasShadowReceiver && !preparesNamedModelShadow
            ? (modelFrame.prepared ?? shadowDrawCandidates(orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
                worldFrames: frameWorldFrames, snapshot: frameContext.dynamicValues,
                groups: compositionGroupRuntime, state: modelFrame)) : nil
        // All callers inspect the same pre-source image/plan facts. Preserve
        // their short cuts while avoiding duplicate reflection-demand scans.
        let hasReadyReflectiveModel = allowsSceneReflection && staticModelResources.reflectiveLayerIDs.contains { id in
            guard let pipeline = staticModelResources.pipeline, frameVisibleLayerIDs.contains(id),
                  frameProjection.utilityExecution.memberRootsByLayerID[id] == nil,
                  !activeStaticModelNamedAlbedoLayerIDs.contains(id),
                  let layer = frameLayersByID[id], cameraFrame.resolvesPerspective(for: layer)
            else { return false }
            let draws = modelFrame.prepared?[id] ?? staticModelDraws(layer: layer,
                worldFrames: frameWorldFrames, snapshot: frameContext.dynamicValues, state: modelFrame)
            return draws?.contains {
                ($0.material.surfaceProfile?.reflectivity ?? 0) > 0
                    && pipeline.supportsReflection(additiveRGB: $0.entry.materialBlending == .additive)
            } == true
        }
        var sourceConsumers: [SceneResolvedMaterialRuntimeBridge.SourceMaterialConsumer]?
        func demandedSourceMaterials(in runtime: SceneResolvedMaterialRuntimeBridge)
            -> [SceneResolvedMaterialRuntimeBridge.SourceMaterialConsumer] {
            if let sourceConsumers { return sourceConsumers }
            let demanded = orderedLayers.compactMap { layer -> SceneResolvedMaterialRuntimeBridge.SourceMaterialConsumer? in
                guard let consumer = runtime.sourceMaterialConsumer(layerID: layer.id, modelPath: layer.imagePath) else { return nil }
                let needed = frameVisibleLayerIDs.contains(layer.id) || sourcePlan.baseMaterialProviderLayerIDs.contains(layer.id)
                    || dependencyRuntime.providerBindingsByLayerID[layer.id]?.contains {
                        resolvedMaterialFrameTargetPlans[$0.consumerLayerID] != nil
                    } == true
                    || dependencyRuntime.staticModelConsumerLayerIDsByProviderLayerID[layer.id]
                        .map { !$0.isDisjoint(with: activeStaticModelNamedAlbedoLayerIDs) } == true
                return needed ? consumer : nil
            }
            sourceConsumers = demanded
            return demanded
        }
        var reflectionDemand: ImageReflectionDemand? = hasNoReflectionReceivers ? .init() : nil
        func reflectionConsumers() -> ImageReflectionDemand {
            if let reflectionDemand { return reflectionDemand }
            var demand = imageReflectionDemand(imageTextures: imageTextures,
                framePlans: resolvedMaterialFrameTargetPlans, visibleLayerIDs: frameVisibleLayerIDs,
                orderedLayers: orderedLayers, cameraFrame: cameraFrame, groupMembers: groupMembers,
                includesBuiltin: allowsSceneReflection)
            if allowsSceneReflection, !demand.puppet {
                demand.puppet = preparationRequests.contains { $0.frameInputs.puppetAtlasSurface?.needsEnvironment == true }
            }
            if !demand.material, let runtime, runtime.hasSourceMaterialSceneEnvironmentConsumer {
                demand.material = demandedSourceMaterials(in: runtime).contains { consumer in
                    runtime.sourceMaterials[consumer.prototypeLayerID]?.requiresSceneEnvironment == true
                }
            }
            reflectionDemand = demand
            return demand
        }
        // The Puppet terminal only binds the environment already prepared before
        // ordered drawing. It is a 1× boundary without an offscreen source pass.
        func requiresMaterialReflection() -> Bool {
            allowsSceneReflection && reflectionConsumers().material
        }
        var ordinaryRasterProjection: OrdinaryRasterProjection?
        if rootMultisample == nil, let multisampleTargets = nativeRootTargets {
            let allowsAlphaCoverage = staticModelResources.isEmpty && !cameraFrame.defaultsToPerspective
            func allowsOrdinaryLayer(_ layer: SceneRenderDescriptor.Layer) -> Bool {
                modelFrame.imageMaterialStates[layer.id] == nil
                    && allowsNativeOrdinaryLayer(layer, samples: multisampleTargets.sampleCount,
                        allowsAlphaCoverage: allowsAlphaCoverage && layer.parentID == nil)
            }
            let startsAtClear = ordinaryDepthLayerIDs.isEmpty
                && dependencyRuntime.nonStaticModelProviderLayerIDs.isEmpty
                && resolvedMaterialFrameTargetPlans.isEmpty
                && preparationSchedule.prepassProviderLayerIDs.isEmpty
                && preparationSchedule.providersBeforeLayerID.isEmpty
                && !utilityExecution.plansByTriggerLayerID.values.contains(where: { plans in
                    plans.contains { Self.executesUtilityPlan($0,
                        framePlans: resolvedMaterialFrameTargetPlans, layers: frameLayersByID) }
                })
            func hasNoSuffixDependencies(_ layer: SceneRenderDescriptor.Layer) -> Bool {
                resolvedMaterialFrameTargetPlans[layer.id] == nil
                    && !dependencyRuntime.requiresDemandedGraphOutputCapture(for: layer.id)
                    && !preparationSchedule.authoredRawProviderLayerIDs.contains(layer.id)
                    && preparationSchedule.providersBeforeLayerID[layer.id] == nil
                    && utilityExecution.plansByTriggerLayerID[layer.id]?.contains {
                        Self.executesUtilityPlan($0, framePlans: resolvedMaterialFrameTargetPlans, layers: frameLayersByID)
                    } != true
                    && (!frameVisibleLayerIDs.contains(layer.id)
                        || !layer.effects.contains { $0.visible != false })
            }
            if staticModelResources.isEmpty {
                func coverage(_ layer: SceneRenderDescriptor.Layer) -> OrdinaryRasterProjection? {
                    guard layer.isImageRenderable, imageTextures[layer.id] != nil,
                          !layer.effects.contains(where: { $0.visible != false }),
                          SceneDynamicLayerValues.alpha(layerID: layer.id, authoredValue: layer.alpha,
                              snapshot: frameContext.dynamicValues) > 0,
                          baseMaterialProviderBindings.sourceMaterialAlpha(layer: layer, snapshot: frameContext.dynamicValues) > 0
                    else { return nil }
                    let model = ordinaryImageModelMatrix(for: layer, imageTextures: imageTextures,
                        worldFrames: frameWorldFrames, parallax: parallaxMouseNormalized,
                        configuration: parallaxConfiguration, camera: cameraFrame,
                        usesPerspective: cameraFrame.resolvesPerspective(for: layer), dynamicValues: frameContext.dynamicValues)
                    let mvp = cameraFrame.viewProjection(for: layer) * model
                    guard SceneLayerSourcePassthroughPlan.projectedGeometry(for: mvp)?
                        .cutsPixelCoverage(width: mainTarget.width, height: mainTarget.height) == true else { return nil }
                    return (layer.id, model, mvp)
                }
                typealias Witness = (layerID: Int, image: OrdinaryRasterProjection?)
                func coverageWitness(_ layer: SceneRenderDescriptor.Layer) -> Witness? {
                    if allowsAlphaCoverage, layer.parentID == nil,
                       particleBatchesByID[layer.id]?.contains(where: {
                           $0.draw.childTemplateIndex == nil && $0.draw.renderState.blendMode == .alphaToCoverage
                       }) == true {
                        return (layer.id, nil)
                    }
                    return coverage(layer).map { ($0.layerID, $0) }
                }
                var witness: Witness?
                func allowsClearOrdinaryLayer(_ layer: SceneRenderDescriptor.Layer) -> Bool {
                    guard allowsOrdinaryLayer(layer) else { return false }
                    if witness == nil { witness = coverageWitness(layer) }
                    return true
                }
                func canContinueOrdinaryRaster(_ layer: SceneRenderDescriptor.Layer) -> Bool {
                    hasNoSuffixDependencies(layer) && mainLayerAllowsMultisampling(layer,
                        visible: frameVisibleLayerIDs, activeSpotLight: activeSpotLight, allowsOrdinaryLayer: allowsOrdinaryLayer)
                }
                if startsAtClear, !requiresMaterialReflection(),
                   mainLayersAllowMultisampling(orderedLayers, visible: frameVisibleLayerIDs,
                       activeSpotLight: activeSpotLight, allowsOrdinaryLayer: allowsClearOrdinaryLayer),
                   let witness, mainPass.prepareMultisampling(multisampleTargets.forTarget(mainTarget)) {
                    rootMultisample = .clear(localOutput: nil, resolvesBeforeUtility: nil)
                    ordinaryRasterProjection = witness.image
                } else if ordinaryDepthLayerIDs.isEmpty, !requiresMaterialReflection() {
                    if !mainTarget.isFramebufferOnly, imagePipeline?.supportsMultisampleColorSeed == true,
                       offscreenTexturePool != nil,
                       let cut = orderedLayers.lastIndex(where: { !canContinueOrdinaryRaster($0) }),
                       let witness = orderedLayers.dropFirst(cut + 1).lazy
                         .filter({ frameVisibleLayerIDs.contains($0.id) }).compactMap(coverageWitness).first {
                        rootMultisample = .afterColor(layerID: witness.layerID, targets: multisampleTargets)
                        ordinaryRasterProjection = witness.image
                    } else if let cut = orderedLayers.firstIndex(where: { !canContinueOrdinaryRaster($0) }),
                              let witness = orderedLayers.prefix(cut).lazy
                                .filter({ frameVisibleLayerIDs.contains($0.id) }).compactMap(coverageWitness).first {
                        rootMultisample = .leadingOrdinary(resolvesBefore: orderedLayers[cut].id,
                            targets: multisampleTargets)
                        ordinaryRasterProjection = witness.image
                    }
                }
            } else if startsAtClear
                && mainLayersAllowMultisampling(orderedLayers, visible: frameVisibleLayerIDs,
                    activeSpotLight: activeSpotLight, allowsOrdinaryLayer: allowsOrdinaryLayer) {
                if !requiresMaterialReflection(), firstNativeModelLayer(shadowCandidates) != nil,
                   mainPass.prepareMultisampling(multisampleTargets.forTarget(mainTarget)) {
                    rootMultisample = .clear(localOutput: nil, resolvesBeforeUtility: nil)
                }
            } else if imagePipeline?.supportsMultisampleColorSeed == true, offscreenTexturePool != nil,
                      !requiresMaterialReflection(), let start = firstNativeModelLayer(shadowCandidates) {
                let suffix = orderedLayers[start...]
                if suffix.allSatisfy(hasNoSuffixDependencies)
                    && mainLayersAllowMultisampling(suffix, visible: frameVisibleLayerIDs,
                    activeSpotLight: activeSpotLight, allowsOrdinaryLayer: allowsOrdinaryLayer) {
                    rootMultisample = .afterColor(layerID: orderedLayers[start].id, targets: multisampleTargets)
                }
            }
        }
        let hasSourceMaterials = runtime?.sourceMaterials.isEmpty == false
        displayMappingInput = displayMappingPostProcess?.input(for: drawable.texture,
            clearEnabled: frameDescriptor.camera.clearEnabled,
            hasPersistentSceneColor: sceneColor != nil,
            hasCompetingColorLeases: shadowCandidates != nil && (hasReadyReflectiveModel
                || (allowsSceneReflection ? reflectionConsumers().hasConsumers : reflectionConsumers().material)
                || runtime.map { hasSourceMaterials && !demandedSourceMaterials(in: $0).isEmpty } == true)) ?? .textureSource
        let terminalExtent: (width: Int, height: Int)? = sceneColor == nil && displayMappingPostProcess != nil
            && displayMappingInput == .textureSource ? (drawable.texture.width, drawable.texture.height) : nil
        // The late named-shadow owner prepares its own ordered depth set.
        let hasLiveReflectionDemand = allowsSceneReflection && !preparesNamedModelShadow
            && (hasReadyReflectiveModel || reflectionConsumers().hasConsumers)
        var optionalScratch: [SceneOffscreenTexturePool.PinnedTexture]?
        if shadowCandidates != nil || hasLiveReflectionDemand, let pool = offscreenTexturePool,
           let targets = reserveCompositionScratch(
            pool: pool, imageTextures: imageTextures,
            frameContext: frameContext, framePlans: resolvedMaterialFrameTargetPlans,
            visibleLayerIDs: frameVisibleLayerIDs, orderedLayers: orderedLayers,
            worldFrames: frameWorldFrames, cameraFrame: cameraFrame, parallax: parallaxConfiguration,
            terminalExtent: terminalExtent, allowsSceneReflection: allowsSceneReflection,
            commandBuffer: commandBuffer) {
            optionalScratch = targets
        }
        func prepareTerminalAndFramebufferCapacity() -> Bool {
            prepareTerminalCapacity(sceneColor: sceneColor,
                target: drawable.texture, bloom: bloom)
                && prepareFramebufferSnapshotCapacity(orderedLayers: orderedLayers,
                    visible: frameVisibleLayerIDs, framePlans: resolvedMaterialFrameTargetPlans,
                    imageTextures: imageTextures, frameContext: frameContext,
                    batches: particleBatchesByID, particlePipeline: particlePipeline,
                    mainPass: mainPass, groups: groups,
                    utilityExecution: frameProjection.utilityExecution)
        }
        if optionalScratch != nil, let shadowCandidates, let pool = offscreenTexturePool {
            prepareModelShadow(state: modelFrame, candidates: shadowCandidates, lights: shadowLights,
                orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
                batches: particleBatchesByID, particlePipeline: particlePipeline,
                mainPass: mainPass, groups: compositionGroupRuntime, pool: pool,
                commandBuffer: commandBuffer, leases: &frameDepthLeases,
                mandatoryCapacity: prepareTerminalAndFramebufferCapacity,
                recordsEvidence: SceneDesktopWallpaperHost.usesDebugEvidenceWindow && frameContext.frameIndex <= 2,
                cameraFrame: cameraFrame)
        }
        if let reason = modelFrame.depthDeferralReason {
            compositionGroupRuntime?.closeAllGroupEncoders()
            mainPass.closeForOffscreen()
            return .deferred(reasonCode: reason)
        }
        let needsLiveReflection = optionalScratch != nil && hasLiveReflectionDemand
        let clearsAuthoredEnvironment = !allowsSceneReflection && reflectionConsumers().material
        if !allowsSceneReflection {
            reflection.use = .disabled
        } else if hasLiveReflectionDemand {
            reflection.use = .unavailable
        }
        let clearedEnvironmentNeedsDepthCapacity = clearsAuthoredEnvironment && (
            !staticModelResources.isEmpty && frameVisibleLayerIDs.contains { staticModelResources[$0] != nil }
                || particleBatches.contains { $0.draw.renderState.depthWriteEnabled })
        let hasEnvironmentDepthCapacity = !(needsLiveReflection || clearedEnvironmentNeedsDepthCapacity)
            || prepareReflectionDepth(requiresEarlyPlan: needsLiveReflection)
        let preparesReflection = needsLiveReflection && hasEnvironmentDepthCapacity
        func prepareReflectionDepth(requiresEarlyPlan: Bool) -> Bool {
            if let candidates = modelFrame.prepared ?? shadowDrawCandidates(orderedLayers: orderedLayers,
                visible: frameVisibleLayerIDs, worldFrames: frameWorldFrames,
                snapshot: frameContext.dynamicValues, groups: groups, state: modelFrame) {
                return prepareMandatoryDepth(state: modelFrame, candidates: candidates,
                    orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
                    batches: particleBatchesByID, particlePipeline: particlePipeline,
                    mainPass: mainPass, groups: groups,
                    commandBuffer: commandBuffer, leases: &frameDepthLeases)
            }
            // Named graph colors can arrive after this reservation. All
            // models in this route use one mandatory root depth.
            guard groups == nil,
                  !particleBatches.contains(where: { $0.draw.renderState.depthWriteEnabled }),
                  !dependencyRuntime.plan.requiredProviderLayerIDs.contains(where: { id in
                      dependencyRuntime.requiresCapture(for: id,
                        activeStaticModelConsumerLayerIDs: activeStaticModelNamedAlbedoLayerIDs)
                          && (resolvedMaterialFrameTargetPlans[id] == nil
                              || !dependencyRuntime.requiresGraphOutputCapture(for: id))
                  }) else { return !requiresEarlyPlan }
            return modelFrame.sharedDepth(pass: mainPass, pool: staticModelDepthTargetPool,
                device: device, commandBuffer: commandBuffer, leases: &frameDepthLeases).lease != nil
        }
        if let reason = modelFrame.depthDeferralReason {
            compositionGroupRuntime?.closeAllGroupEncoders()
            mainPass.closeForOffscreen()
            return .deferred(reasonCode: reason)
        }
        let hasRequiredCapacity = (preparesReflection || hasSourceMaterials || clearsAuthoredEnvironment)
            && prepareTerminalAndFramebufferCapacity()
        let demanded: [SceneResolvedMaterialRuntimeBridge.SourceMaterialConsumer] = if let runtime,
            hasSourceMaterials, hasRequiredCapacity {
            demandedSourceMaterials(in: runtime)
        } else { [] }
        let terminalPins: [SceneOffscreenTexturePool.PinnedTexture]? = if clearsAuthoredEnvironment || !demanded.isEmpty,
            optionalScratch == nil, let terminalExtent {
            offscreenTexturePool?.reserveCompositionTargets(dimensions: [terminalExtent], commandBuffer: commandBuffer)
        } else { [] }
        terminalPins?.forEach { mainPass.retainCompositionPin($0.pin) }
        func prepareEnvironment() -> Bool {
            var preparedEnvironment: SceneFrameTextureResource?
            if let targets = optionalScratch {
                var history: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?
                if preparesReflection, hasRequiredCapacity, let pool = offscreenTexturePool {
                    history = sceneColor ?? runtime?.reserveSceneColor(
                        pool: pool, width: mainTarget.width, height: mainTarget.height,
                        frameIndex: frameContext.frameIndex, commandBuffer: commandBuffer, intent: .snapshot,
                        waitingForHistory: { reflection.use = .waitingForHistory })
                }
                reflection.admit(targets, sceneColor: history)
                if history != nil { preparedEnvironment = reflection.resolve(commandBuffer) }
            }
            guard let runtime else { return true }
            if clearsAuthoredEnvironment, hasEnvironmentDepthCapacity, hasRequiredCapacity, terminalPins != nil {
                preparedEnvironment = reflection.prepareClearedEnvironment()
            }
            let atom: SceneFrameTextureLookupStatus = preparedEnvironment.map { .ready($0) } ?? .unavailable
            let snapshot = SceneFrameTextureRegistrySnapshot(frameEpoch: textureRegistry.frameEpoch,
                frameIndex: frameContext.frameIndex, entries: [.sceneEnvironment: atom])
            return runtime.overlayPreparedSceneEnvironment(from: snapshot)
        }
        let environmentOverlaid: Bool
        if let runtime, !demanded.isEmpty, terminalPins != nil {
            let defersEnvironment = hasRequiredCapacity
                && (clearsAuthoredEnvironment || sceneColor == nil && preparesReflection)
            let canPrepareSources = defersEnvironment || prepareEnvironment()
#if DEBUG
            performanceTelemetry?.beginStage("frame-admission")
#endif
            if canPrepareSources, let prepared = runtime.prepareSourceMaterials(imageTextures: imageTextures,
                consumers: demanded, registry: textureRegistry, pool: offscreenTexturePool,
                mainPass: mainPass, commandBuffer: commandBuffer,
                prepareOptionalEnvironment: defersEnvironment ? prepareEnvironment : nil,
                earlySourceByteAllowance: displayMappingInput == .colorAttachment && preparesReflection
                    && !clearsAuthoredEnvironment ? removableDisplayScratchBytes(pool: offscreenTexturePool,
                        target: mainTarget, composition: optionalScratch, rootRaster: rootMultisample,
                        knownLateCapture: utilityExecution.hasProjectColorCapture(visibleLayerIDs: frameVisibleLayerIDs)) : nil,
                sourceDrawColor4: { id in
                    guard let layer = frameLayersByID[id] else { return nil }
                    let values = frameContext.dynamicValues
                    let color = SceneDynamicLayerValues.color(layerID: id, authoredValue: layer.colorRGB, snapshot: values)
                    let brightness = SceneDynamicLayerValues.brightness(layerID: id, authoredValue: layer.brightness, snapshot: values)
                    let alpha = SceneDynamicLayerValues.alpha(layerID: id, authoredValue: layer.alpha, snapshot: values)
                    return SIMD4(color * brightness, alpha)
                }, sourceTransforms: { id, uv, size in
                    guard let layer = frameLayersByID[id] else { return nil }
                    let usesPerspective = cameraFrame.resolvesPerspective(for: layer)
                    let unitModel = ordinaryImageModelMatrix(for: layer, imageTextures: imageTextures,
                        worldFrames: frameWorldFrames, parallax: parallaxMouseNormalized,
                        configuration: parallaxConfiguration, camera: cameraFrame, usesPerspective: usesPerspective, dynamicValues: frameContext.dynamicValues)
                    let authoredFromRenderWorld = frameLightSnapshot.authoredShaderLighting.worldFromRenderWorld
                        ?? matrix_identity_float4x4
                    let eye: SIMD3<Float>
                    if usesPerspective {
                        let position = authoredFromRenderWorld * SIMD4(cameraFrame.perspectiveEyePosition, 1)
                        eye = SIMD3(position.x, position.y, position.z)
                    } else {
                        eye = cameraFrame.canvasShaderEyePosition
                    }
                    guard let placement = SceneCompositionSourceGeometry.sourceCard(
                        authoredFromRenderWorld: authoredFromRenderWorld, unitModel: unitModel,
                        sceneViewProjection: cameraFrame.viewProjection(for: layer),
                        authoredEyePosition: eye, sourceUV: uv, physicalSize: size) else { return nil }
                    return .init(model: placement.model, viewProjection: placement.viewProjection,
                        normalModel: placement.normalModel, eyePosition: placement.eyePosition,
                        rasterProjection: placement.rasterProjection)
                }) {
                preparationRequests = preparationRequests.map { request in
                    request.replacingSource(original: imageTextures, prepared: prepared)
                }
                imageTextures = prepared
                environmentOverlaid = true
            } else {
                environmentOverlaid = false
            }
        } else {
            environmentOverlaid = prepareEnvironment()
#if DEBUG
            performanceTelemetry?.beginStage("frame-admission")
#endif
        }
        guard environmentOverlaid else {
#if DEBUG
            performanceTelemetry?.endStage("frame-admission")
#endif
            imageCompositor.recordResolvedMaterialFramePreflightFailure("frame-environment-overlay-rejected")
            _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
            return .dropped(reasonCode: "frame-environment-overlay-rejected")
        }
#if DEBUG
        let hubFrameFinalizationStart = ProcessInfo.processInfo.systemUptime
#endif
        let finalized = finalizeResolvedMaterialFrameTargets(preparationRequests,
            resourceBundle: resourceBundle, pool: offscreenTexturePool,
            commandBuffer: commandBuffer, performanceTelemetry: performanceTelemetry,
            executionTrace: effectExecutionTrace)
#if DEBUG
        performanceTelemetry?.endStage("frame-admission")
#endif

#if DEBUG
        hubStage(.frameAdmissionMicros, hubFrameFinalizationStart)
#endif
        guard finalized else {
            return .dropped(reasonCode: "resolved-material-frame-preparation-rejected")
        }
        var stopsAfterClaimedFailure = false
        var preparedGraphOutputLayerIDs: Set<Int> = []
        if case let .clear(localID?, _) = rootMultisample,
           let localPlan = resolvedMaterialFrameTargetPlans[localID], let runtime {
            switch imageCompositor.resolvedMaterialClaim(layerID: localID) {
            case let .claimed(claim):
                if case let .encoded(texture, ticket) = imageCompositor.executeResolvedMaterialClaim(
                    runtime: runtime, claim: claim, framePlan: localPlan, layerID: localID,
                    mainPass: mainPass, executionTrace: effectExecutionTrace, executionOrigin: .image
                ), case .consumed = runtime.markOutputReady(ticket, texture: texture) {
                    preparedGraphOutputLayerIDs.insert(localID)
                } else { stopsAfterClaimedFailure = true }
            case .rejected:
                stopsAfterClaimedFailure = true
            case .unclaimed, .localFallback:
                break
            }
        }
        if !stopsAfterClaimedFailure, let imagePipeline {
#if DEBUG
            performanceTelemetry?.beginStage("prepass-forward-providers")
#endif

            if let prepared = prepareDependencyProviders(
                providerLayerIDs: preparationSchedule.prepassProviderLayerIDs,
                layersByID: frameLayersByID,
                frameVisibleLayerIDs: frameVisibleLayerIDs,
                imageTextures: imageTextures,
                imagePipeline: imagePipeline,
                frameContext: frameContext,
                worldFramesByLayerID: frameWorldFrames,
                cameraFrame: cameraFrame,
                parallaxConfiguration: parallaxConfiguration,
                viewportSize: viewportSize,
                mainPass: mainPass,
                framePlans: resolvedMaterialFrameTargetPlans,
                commandBuffer: commandBuffer,
                executionTrace: effectExecutionTrace
            ) {
                preparedGraphOutputLayerIDs.formUnion(prepared)
            } else {
                stopsAfterClaimedFailure = true
            }
#if DEBUG
            performanceTelemetry?.endStage("prepass-forward-providers")
#endif

        }
        if !stopsAfterClaimedFailure, preparesNamedModelShadow,
           let pool = offscreenTexturePool, let imagePipeline {
            if let reason = prepareOrderedModelShadow(state: modelFrame, lights: shadowLights, lighting: frameLightSnapshot,
                orderedLayers: orderedLayers, visible: frameVisibleLayerIDs,
                activeNamedModels: activeStaticModelNamedAlbedoLayerIDs,
                forwardGraphProviders: preparedGraphOutputLayerIDs,
                framePlans: resolvedMaterialFrameTargetPlans, imageTextures: imageTextures,
                imagePipeline: imagePipeline, frameContext: frameContext, worldFrames: frameWorldFrames,
                cameraFrame: cameraFrame, parallax: parallaxConfiguration, viewportSize: viewportSize,
                batches: particleBatchesByID, particlePipeline: particlePipeline,
                mainPass: mainPass, groups: compositionGroupRuntime,
                utilityExecution: frameProjection.utilityExecution, pool: pool,
                commandBuffer: commandBuffer, leases: &frameDepthLeases,
                terminalCapacity: {
                    guard prepareTerminalCapacity(sceneColor: sceneColor, target: drawable.texture,
                        bloom: bloom) else { return false }
                    if let terminalExtent {
                        // Only capacity/pin here. The coordinator's one-shot
                        // display reservation still belongs to terminal encode.
                        guard let targets = pool.reserveCompositionTargets(
                            dimensions: [terminalExtent],
                            commandBuffer: commandBuffer) else { return false }
                        targets.forEach { mainPass.retainCompositionPin($0.pin) }
                    }
                    return true
                }, recordsEvidence: SceneDesktopWallpaperHost.usesDebugEvidenceWindow && frameContext.frameIndex <= 2,
                executionTrace: effectExecutionTrace,
                environmentSource: reflection.scratchReady ? environmentSource : nil) {
                imageCompositor.recordResolvedMaterialFramePreflightFailure(reason)
                stopsAfterClaimedFailure = true
            }
        }
#if DEBUG
        performanceTelemetry?.endStage("prepass")
#endif

#if DEBUG
        hubStage(.prepassMicros, hubPrepassStart)
#endif
        if let reason = modelFrame.depthDeferralReason {
            compositionGroupRuntime?.closeAllGroupEncoders()
            mainPass.closeForOffscreen()
            return .deferred(reasonCode: reason)
        }
        let boundedSuffix = boundedColorSuffix(afterColorPlan: rootMultisample, witness: ordinaryRasterProjection,
            orderedLayers: orderedLayers, visible: frameVisibleLayerIDs, imageTextures: imageTextures,
            cameraFrame: cameraFrame, didPrepareOutput: preparedGraphOutputLayerIDs,
            utility: utilityExecution, target: mainTarget, hasSharedTerminalScratch: terminalExtent != nil) { layer in
            let model = ordinaryImageModelMatrix(for: layer, imageTextures: imageTextures,
                worldFrames: frameWorldFrames, parallax: parallaxMouseNormalized,
                configuration: parallaxConfiguration, camera: cameraFrame, usesPerspective: false,
                dynamicValues: frameContext.dynamicValues)
            return (layer.id, model, cameraFrame.viewProjection(for: layer) * model)
        }
        if let multisampleTargets, groups == nil, !resolvedMaterialFrameTargetPlans.isEmpty,
           let pool = offscreenTexturePool, let imagePipeline,
           modelFrame.hasSceneDepthDecision(for: mainPass)
            || !frameVisibleLayerIDs.contains(where: { staticModelResources[$0] != nil }),
           !particleBatches.contains(where: { $0.draw.renderState.depthWriteEnabled }) {
            prepareLocalTerminalRaster(on: mainPass, targets: multisampleTargets, pool: pool, pipeline: imagePipeline,
                commandBuffer: commandBuffer) {
                guard !utilityExecution.hasProjectColorCapture(visibleLayerIDs: frameVisibleLayerIDs) else { return false }
                if optionalScratch == nil {
                    guard let required = reserveCompositionScratch(pool: pool, imageTextures: imageTextures,
                        frameContext: frameContext, framePlans: resolvedMaterialFrameTargetPlans,
                        visibleLayerIDs: frameVisibleLayerIDs, orderedLayers: orderedLayers,
                        worldFrames: frameWorldFrames, cameraFrame: cameraFrame, parallax: parallaxConfiguration,
                        terminalExtent: terminalExtent, allowsSceneReflection: allowsSceneReflection,
                        commandBuffer: commandBuffer) else { return false }
                    required.forEach { mainPass.retainCompositionPin($0.pin) }
                }
                guard hasRequiredCapacity || prepareTerminalAndFramebufferCapacity() else { return false }
                if let extent = boundedSuffix?.attachment {
                    _ = mainPass.reserveColorSuffix(width: extent.width, height: extent.height, {
                        pool.reserveDisplayScratch(width: $0, height: $1, commandBuffer: $2, use: .colorSuffix)
                    })
                }
                return true
            }
        }
        defer { mainPass.prepareLocalTerminal = nil }
        return encodeOrderedLayers(
            orderedLayers: orderedLayers,
            initiallyStopped: stopsAfterClaimedFailure,
            needsTerminalScratch: sceneColor == nil && displayMappingPostProcess != nil
                && displayMappingInput == .textureSource,
            preparedGraphOutputLayerIDs: preparedGraphOutputLayerIDs,
            preparationSchedule: preparationSchedule,
            frameVisibleLayerIDs: frameVisibleLayerIDs,
            omittedPrivateLayerIDs: omittedPrivateLayerIDs,
            imageTextures: imageTextures,
            imagePipeline: imagePipeline,
            specializedBaseTextureSamplings: specializedBaseTextureSamplings,
            resolvedMaterialFrameTargetPlans: resolvedMaterialFrameTargetPlans,
            frameContext: frameContext,
            frameWorldFrames: frameWorldFrames,
            cameraFrame: cameraFrame,
            parallaxMouseNormalized: parallaxMouseNormalized,
            parallaxConfiguration: parallaxConfiguration,
            viewportSize: viewportSize,
            time: time,
            offscreenTexturePool: offscreenTexturePool,
            frameLightSnapshot: frameLightSnapshot,
            reflection: reflection,
            environmentSource: environmentSource,
            modelFrame: modelFrame,
            pointVolumePipeline: pointVolumePipeline, drawsCanvasPointVolume: drawsCanvasPointVolume,
            activeSpotLight: activeSpotLight, volumeUse: &volumeUse,
            mainPass: mainPass,
            rootMultisample: rootMultisample,
            ordinaryRasterProjection: ordinaryRasterProjection, boundedSuffix: boundedSuffix,
            compositionGroupRuntime: compositionGroupRuntime,
            commandBuffer: commandBuffer,
            effectExecutionTrace: effectExecutionTrace,
            particleBatchesByID: particleBatchesByID,
            particlePipeline: particlePipeline,
            frameDepthLeases: &frameDepthLeases,
            particlePerformanceObservations: &particlePerformanceObservations,
            performanceTelemetry: performanceTelemetry,
            sceneColor: sceneColor,
            frameProjection: frameProjection,
            layerTopology: layerTopology, sourceUpdateTransaction: sourceUpdateTransaction,
            initialVideoPresentation: &initialVideoPresentation
        )
    }
}
