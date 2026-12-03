import Metal
import simd

extension SceneMetalRenderer {
    /// Initial image/text terminal admission. Utility sources are evaluated
    /// after their actual capture and enclosing-target geometry is available.
    func initialResolvedTerminalReplayTarget(
        claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution,
        layer: SceneRenderDescriptor.Layer,
        cameraFrame: SceneParticleCameraFrame,
        imageTextures: SceneBaseImageTextureSnapshot,
        isVisible: Bool,
        mainSource: MTLTexture
    ) -> MTLTexture? {
        guard claim.supportsTerminalMaterialReplay,
              claim.sceneBackgroundRequirement == nil,
              claim.dependencyOwnership == .none,
              (layer.colorBlendMode ?? 0) == 0,
              imageTextures.geometryProducts[layer.id] == nil,
              !dependencyRuntime.requiresGraphOutputCapture(for: layer.id) else { return nil }
        if layer.contentKind == "image" {
            return claim.supportsPlacementSpaceTerminalReplay && isVisible
                && !cameraFrame.resolvesPerspective(for: layer)
                && layer.imageMaterialRenderState == nil && layer.utilityLayer == nil
                ? mainSource : nil
        }
        return claim.admittedGraphs.count == 1
            && ((layer.contentKind == "solid" && cameraFrame.defaultsToPerspective
                    && cameraFrame.resolvesPerspective(for: layer))
                || (layer.contentKind == "text" && isVisible
                    && !cameraFrame.resolvesPerspective(for: layer))) ? mainSource : nil
    }

    func resolvedMaterialUtilitySourceCuts(
        orderedLayers: [SceneRenderDescriptor.Layer], availableExecutionLayerIDs: Set<Int>,
        visibleLayerIDs: Set<Int>, layersByID: [Int: SceneRenderDescriptor.Layer],
        utilityExecution: SceneUtilityLayerRuntimePlanner.Execution
    ) -> (points: [Int: Int], previousEligible: Set<Int>, enclosed: Set<Int>) {
        var points: [Int: Int] = [:]
        var previousEligible = Set<Int>()
        for layer in orderedLayers {
            guard let utility = layer.utilityLayer else { continue }
            if utility.copyBackground || utility.kind == .fullscreen
                || availableExecutionLayerIDs.contains(layer.id)
                || dependencyRuntime.requiresGraphOutputCapture(for: layer.id) {
                points[layer.id] = layer.id
            }
        }
        for plans in utilityExecution.plansByTriggerLayerID.values {
            for plan in plans where availableExecutionLayerIDs.contains(plan.layerID) {
                points[plan.layerID] = plan.triggerLayerID
                if plan.kind == .composition,
                   dependencyRuntime.requiresGraphOutputCapture(for: plan.layerID),
                   !visibleLayerIDs.contains(plan.layerID),
                   let layer = layersByID[plan.layerID],
                   layer.parentID == nil, layer.childLayerIDs.isEmpty,
                   layer.utilityLayer?.framebufferSource == nil {
                    previousEligible.insert(plan.layerID)
                }
            }
        }
        return (points, previousEligible, previousEligible.isEmpty ? []
            : Set(utilityExecution.memberRootsByLayerID.keys))
    }

    func admitResolvedMaterialFrameTargets(
        imageTextures: SceneBaseImageTextureSnapshot,
        observesTextureUse: Bool = false,
        frameVisibleLayerIDs: Set<Int>,
        sourcePlan: SceneDependencyRenderPlan.SourcePreparationPlan,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling] = [:],
        imagePipeline: SceneImageLayerPipeline?,
        userPropertyTextures: [String: MTLTexture],
        userPropertyStates: [
            SceneUserPropertyTextureIdentity: SceneTextureProviderState
        ],
        mediaThumbnail: SceneMediaThumbnailTextureStore.Snapshot,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameContext: SceneFrameContext,
        worldFramesByLayerID: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        parallaxConfiguration: SceneLayerParallax.Configuration,
        mainTarget: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?,
        frameLightSnapshot: SceneLightSnapshot? = nil,
        compositionGroupRuntime: SceneCompositionGroupFrameRuntime? = nil,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        liveLayerIDs: Set<Int>,
        utilityExecution: SceneUtilityLayerRuntimePlanner.Execution
    ) -> SceneMetalRenderer.ResolvedMaterialFrameAdmission {
        // Source selection is frame-scoped: provider readiness and authored
        // fallback state are refreshed above, then shared by the single
        // preflight walk that also builds the preparation requests below.
        var baseMaterialSelections: [Int: SceneBaseMaterialTextureSelection] = [:]
        switch preflightResolvedMaterialFrameTargets(
            imageTextures: imageTextures,
            observesTextureUse: observesTextureUse,
            performanceTelemetry: performanceTelemetry,
            specializedBaseTextureSamplings: specializedBaseTextureSamplings,
            imagePipeline: imagePipeline,
            offscreenTexturePool: offscreenTexturePool,
            frameVisibleLayerIDs: frameVisibleLayerIDs,
            sourcePlan: sourcePlan,
            frameContext: frameContext,
            worldFramesByLayerID: worldFramesByLayerID,
            cameraFrame: cameraFrame,
            parallaxConfiguration: parallaxConfiguration,
            mainTarget: mainTarget,
            commandBuffer: commandBuffer,
            baseMaterialSelections: &baseMaterialSelections,
            environmentSource: environmentSource,
            frameLightSnapshot: frameLightSnapshot,
            compositionGroupRuntime: compositionGroupRuntime,
            layersByID: layersByID,
            liveLayerIDs: liveLayerIDs,
            utilityExecution: utilityExecution
        ) {
        case let .ready(plans, preparationSchedule, localFallbacks, preferredPlans, preparationRequests):
            guard imageCompositor.installResolvedMaterialFrameLocalFallbacks(
                localFallbacks
            ) else {
                imageCompositor.recordResolvedMaterialFramePreflightFailure(
                    "frame-local-fallback-install-rejected"
                )
                _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
                return .rejected(
                    reasonCode: "frame-local-fallback-install-rejected"
                )
            }
            let resourceBundle: SceneResolvedMaterialFrameResourceBundle?
            if preparationRequests.isEmpty {
                resourceBundle = nil
            } else {
                guard let pool = offscreenTexturePool,
                      let runtime = imageCompositor.resolvedMaterialRuntime else {
                    imageCompositor.recordResolvedMaterialFramePreflightFailure(
                        "frame-target-plan-allocation-failed")
                    _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
                    return .rejected(reasonCode: "frame-target-plan-allocation-failed")
                }
                if !preferredPlans.isEmpty {
                    var requests = preparationRequests
                    for index in requests.indices {
                        let layerID = requests[index].targetPlan.allocation.graphPlan.key.layerID
                        if let preferred = preferredPlans[layerID] {
                            requests[index].targetPlan = preferred
                        }
                    }
                    if case let .ready(bundle) = runtime.prepareFrameResourceBundle(
                        plans: requests.map(\.targetPlan), pool: pool, commandBuffer: commandBuffer
                    ) {
                        return .ready(plans: plans.merging(preferredPlans) { _, preferred in preferred },
                            preparationSchedule: preparationSchedule, preparationRequests: requests,
                            resourceBundle: bundle)
                    }
                }
                switch runtime.prepareFrameResourceBundle(
                    plans: preparationRequests.map(\.targetPlan), pool: pool,
                    commandBuffer: commandBuffer) {
                case let .ready(bundle): resourceBundle = bundle
                case .temporarilyBlocked:
                    _ = imageCompositor.deferResolvedMaterialFrame()
                    _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
                    return .deferred(reasonCode: "resolved-material-preflight-deferred")
                case let .rejected(reasonCode):
                    imageCompositor.recordResolvedMaterialFramePreflightFailure(reasonCode)
                    _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
                    return .rejected(reasonCode: reasonCode)
                }
            }
            return .ready(plans: plans, preparationSchedule: preparationSchedule,
                preparationRequests: preparationRequests, resourceBundle: resourceBundle)
        case .rejected(let reasonCode):
            imageCompositor.recordResolvedMaterialFramePreflightFailure(reasonCode)
            _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
            return .rejected(reasonCode: reasonCode)
        }
    }
    /// Complete the same preflight requests after mandatory resources and the
    /// optional environment phase. Only the original coordinator publishes graph output.
    func finalizeResolvedMaterialFrameTargets(
        _ preparationRequests: [SceneResolvedMaterialRuntimeBridge.FramePreparationRequest],
        resourceBundle: SceneResolvedMaterialFrameResourceBundle?,
        pool offscreenTexturePool: SceneOffscreenTexturePool?,
        commandBuffer: MTLCommandBuffer,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        executionTrace: SceneEffectExecutionFrameTrace? = nil
    ) -> Bool {
#if DEBUG
        performanceTelemetry?.beginStage("admit-prepare-frame")
#endif

#if DEBUG
        defer { performanceTelemetry?.endStage("admit-prepare-frame") }
#endif

        switch imageCompositor.prepareResolvedMaterialFrame(
            preparationRequests,
            pool: offscreenTexturePool,
            commandBuffer: commandBuffer,
            resourceBundle: resourceBundle,
            performanceTelemetry: performanceTelemetry,
            executionTrace: executionTrace
        ) {
        case .ready:
            // Observation only: splits admit-prepare-frame into the
            // coordinator's preparation and the provider-output install so
            // the remaining unattributed share can be located.
#if DEBUG
            performanceTelemetry?.beginStage("admit-install-graph-outputs")
#endif

#if DEBUG
            defer { performanceTelemetry?.endStage("admit-install-graph-outputs") }
#endif

            guard let preparedOutputs = imageCompositor
                    .preparedResolvedMaterialOutputTexturesByLayerID(),
                  dependencyRuntime.installPreparedGraphOutputs(
                    preparedOutputs,
                    frameEpoch: textureRegistry.frameEpoch
                  ) else {
                imageCompositor.recordResolvedMaterialFramePreflightFailure(
                    "prepared-provider-output-install-rejected"
                )
                _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
                return false
            }
        case .rejected:
            _ = imageCompositor.endResolvedMaterialFrame(on: commandBuffer)
            return false
        }
        return true
    }

    /// A single original plain consumer, shared by the F5 batch and the
    /// author-ordered mandatory preparation. Empty means no scratch consumer.
    func compositionScratchDimensions(
        for layer: SceneRenderDescriptor.Layer, pool: SceneOffscreenTexturePool,
        imageTextures: SceneBaseImageTextureSnapshot, frameContext: SceneFrameContext,
        worldFrames: [Int: simd_float4x4], cameraFrame: SceneParticleCameraFrame,
        parallax: SceneLayerParallax.Configuration,
        lightingResolution: SceneLitCapturePayloadResolution? = nil
    ) -> [(width: Int, height: Int)]? {
        // Only these authored kinds enter the plain image compositor. Model,
        // particle and light draws do not consume its colorBlend/profile fields.
        guard ["image", "solid", "text"].contains(layer.contentKind) else { return [] }
        let blendMode = layer.colorBlendMode ?? 0
        // The document preserves arbitrary authored integers. The compositor
        // rejects unsupported modes before both blend and lighting captures.
        guard SceneLayerColorBlendRenderer.supports(blendMode) else { return [] }
        let profile = baseMaterialProviderBindings.lightingProfile(for: layer)
        let lightingNeedsCapture: Bool
        switch lightingResolution {
        case .payload(_)?: lightingNeedsCapture = true
        case .miss(_)?: lightingNeedsCapture = false
        case nil:
            // The original F5 batch precedes reflection admission. Its existing
            // capacity policy is unchanged; the ordered path supplies the actual
            // post-admission producer result, including a plain/direct miss.
            lightingNeedsCapture = profile?.surfaceEnabled == true && imageTextures.geometryProducts[layer.id] == nil
        }
        let needsCapture = lightingNeedsCapture || blendMode > 0
        guard needsCapture,
              let source = baseMaterialTextureSelection(for: layer, imageTextures: imageTextures,
                readyProviderUsesAuthoredLayerColor: baseMaterialReadyProviderUsesAuthoredLayerColor(
                for: layer, dynamicValues: frameContext.dynamicValues)).source else { return [] }
        let extent: SceneLayerEffectSourceExtent?
        if layer.contentKind == "solid" {
            let model = imageModelMatrix(for: layer, worldFramesByLayerID: worldFrames,
                renderSizeOverride: imageTextures.layerSourceRenderSize(for: layer.id),
                textPlacement: imageTextures.layerSourceTextPlacement(for: layer.id),
                parallaxMouseNormalized: frameContext.cameraParallaxPosition, configuration: parallax,
                visibleHalfExtents: cameraFrame.coverHalfExtents,
                usesPerspective: cameraFrame.resolvesPerspective(for: layer), dynamicValues: frameContext.dynamicValues)
            extent = SceneCaptureGeometryResolver.projectedPixelSize(
                layerMVP: cameraFrame.viewProjection(for: layer) * model,
                viewportSize: frameContext.screenSize).flatMap(SceneLayerEffectSourceExtent.init(pixelSize:))
        } else {
            extent = SceneLayerEffectSourceExtent.resolve(
                publishedRenderSizeWH: imageTextures.layerSourceRenderSize(for: layer.id),
                authoredRenderSizeWH: layer.renderSizeWH,
                candidateMappedSize: source.candidate?.originalMappedSize ?? source.candidate?.mappedSize)
        }
        guard let size = extent?.pixelSize,
              let resolved = SceneOffscreenResolutionPolicy.resolvedDimensions(
                width: max(1, Int(size.width.rounded(.up))), height: max(1, Int(size.height.rounded(.up))),
                hardLimit: pool.maxDimension, policy: .standard) else { return nil }
        return [resolved]
    }

    struct ImageReflectionDemand {
        var material = false
        var puppet = false
        var hasConsumers: Bool { material || puppet }
    }

    func imageReflectionDemand(
        imageTextures: SceneBaseImageTextureSnapshot,
        framePlans: [Int: SceneResolvedMaterialFrameTargetPlan],
        visibleLayerIDs: Set<Int>, orderedLayers: [SceneRenderDescriptor.Layer],
        cameraFrame: SceneParticleCameraFrame, groupMembers: [Int: Int]
    ) -> ImageReflectionDemand {
        var demand = ImageReflectionDemand()
        let preparesPuppet = pipelineRepository.puppetReflection != nil
        for layer in orderedLayers {
            if demand.material && (demand.puppet || !preparesPuppet) { break }
            guard visibleLayerIDs.contains(layer.id) || framePlans[layer.id] != nil else { continue }
            if !demand.material, framePlans[layer.id] != nil,
               imageCompositor.resolvedMaterialRuntime?.requiresSceneEnvironment(layerID: layer.id) == true {
                demand.material = true
                continue
            }
            guard let profile = baseMaterialProviderBindings.lightingProfile(for: layer),
                  profile.reflection != nil else { continue }
            let geometry = imageTextures.geometryProducts[layer.id]
            if profile.reflectsFromPuppetGeometry {
                if preparesPuppet, !demand.puppet, layer.effects.isEmpty,
                   framePlans[layer.id] == nil, groupMembers[layer.id] == nil,
                   !cameraFrame.resolvesPerspective(for: layer), !dependencyRuntime.requiresEffect(for: layer.id),
                   let geometry, geometry.prepare == nil, geometry.samplingTexture === imageTextures.textures[layer.id],
                   puppetReflectionMaterial(profile) != nil {
                    demand.puppet = true
                }
            } else if !demand.material, geometry == nil, let asset = profile.normalAsset,
                      case .ready = SceneBaseMaterialLitCapturePayload.TextureInput.resolve(
                        textureRegistry.lookup(.asset(asset))) {
                demand.material = true
            }
        }
        return demand
    }

    func reserveCompositionScratch(
        pool: SceneOffscreenTexturePool, imageTextures: SceneBaseImageTextureSnapshot,
        frameContext: SceneFrameContext, framePlans: [Int: SceneResolvedMaterialFrameTargetPlan],
        visibleLayerIDs: Set<Int>, orderedLayers: [SceneRenderDescriptor.Layer],
        worldFrames: [Int: simd_float4x4], cameraFrame: SceneParticleCameraFrame,
        parallax: SceneLayerParallax.Configuration, terminalExtent: (width: Int, height: Int)?,
        commandBuffer: MTLCommandBuffer
    ) -> [SceneOffscreenTexturePool.PinnedTexture]? {
        var dimensions: [(width: Int, height: Int)] = []
        if let terminalExtent { dimensions.append(terminalExtent) }
        for layer in orderedLayers where visibleLayerIDs.contains(layer.id) && framePlans[layer.id] == nil {
            guard let required = compositionScratchDimensions(for: layer, pool: pool,
                imageTextures: imageTextures, frameContext: frameContext, worldFrames: worldFrames,
                cameraFrame: cameraFrame, parallax: parallax) else { return nil }
            dimensions.append(contentsOf: required)
        }
        return pool.reserveCompositionTargets(dimensions: dimensions, commandBuffer: commandBuffer)
    }

}
