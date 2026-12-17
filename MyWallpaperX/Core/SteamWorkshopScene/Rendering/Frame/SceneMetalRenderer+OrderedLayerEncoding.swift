import Foundation
import Metal
import QuartzCore
import simd

nonisolated extension SceneMetalRenderer {
    func hasWorldOrderDependency(_ id: Int, utility: SceneUtilityLayerRuntimePlanner.Execution) -> Bool {
        utility.memberRootsByLayerID[id] != nil || utility.plansByTriggerLayerID[id] != nil
            || utility.captureLayerIDs.contains(id) || hasWorldOrderTextureDependency(id)
    }

    func hasWorldOrderTextureDependency(_ id: Int) -> Bool {
        dependencyRuntime.requiresCapture(for: id)
            || dependencyRuntime.requiresGraphOutputCapture(for: id)
            || dependencyRuntime.plan.namedReferenceConsumerLayerIDs.contains(id)
            || dependencyRuntime.plan.baseMaterialNamedSources[id] != nil
            || staticModelResources.namedAlbedoLayerIDs.contains(id)
    }

    func worldTransparencyDepth(
        _ layer: SceneRenderDescriptor.Layer, state: SceneMaterialRenderState,
        cameraFrame: SceneParticleCameraFrame, worldFrame: simd_float4x4?,
        utility: SceneUtilityLayerRuntimePlanner.Execution, allowsPlainLayerSource: Bool = false
    ) -> Float? {
        guard state.blending == .translucent, state.depthTest == .enabled,
              !hasWorldOrderDependency(layer.id, utility: utility),
              let origin = worldFrame?.columns.3 else { return nil }
        if layer.contentKind != "text" || !layer.effects.isEmpty {
            let route = imageCompositor.preflightResolvedMaterialClaim(layerID: layer.id)
            let plainSource = allowsPlainLayerSource && layer.effects.isEmpty
                && route.allowsLayerSourcePassthrough
            if !plainSource {
                guard let claim = route.execution,
                      claim.sourceRoute == .capturedLayerTexture, claim.dependencyOwnership == .none,
                      claim.sceneBackgroundRequirement == nil,
                      imageCompositor.resolvedMaterialRuntime?.requiresSceneEnvironment(layerID: layer.id) != true
                else { return nil }
            }
        }
        let depth = simd_dot(SIMD3(origin.x, origin.y, origin.z), cameraFrame.cameraForward)
        return depth.isFinite ? depth : nil
    }

    func worldTransparencyOrder(
        _ authored: [SceneRenderDescriptor.Layer], layerDepths: [Int: Float],
        sorting: Bool, mayOrderText: Bool, modelFrame: StaticModelFrame,
        visible: Set<Int>, cameraFrame: SceneParticleCameraFrame, snapshot: SceneDynamicSnapshot,
        worldFrames: [Int: simd_float4x4],
        utility: SceneUtilityLayerRuntimePlanner.Execution, backgroundCuts: Set<Int>,
        particleBatches: [Int: [SceneParticleMetalPipeline.PreparedBatch]], activeSpotLight: SceneSpotLightRuntime?
    ) -> [SceneRenderDescriptor.Layer]? {
        func drawsOpaqueModel(_ layer: SceneRenderDescriptor.Layer) -> Bool {
            layer.contentKind == "model" && cameraFrame.resolvesPerspective(for: layer)
                && SceneDynamicLayerValues.alpha(layerID: layer.id,
                    authoredValue: layer.alpha, snapshot: snapshot) == 1
                && staticModelResources[layer.id]?.allSatisfy {
                    $0.testsDepth && $0.writesDepth && $0.materialBlending == .normal
                } == true
        }

        func isBarrier(_ layer: SceneRenderDescriptor.Layer) -> Bool {
            if layer.utilityLayer != nil || hasWorldOrderDependency(layer.id, utility: utility) { return true }
            switch layer.contentKind {
            case "container", "sound", "pointLight", "directionalLight", "tubeLight": return false
            case "spotLight" where activeSpotLight?.plansByLayerID[layer.id] == nil:
                return false
            default: break
            }
            if !visible.contains(layer.id) { return false }
            return !drawsOpaqueModel(layer)
        }

        func endsOpaquePrefix(_ layer: SceneRenderDescriptor.Layer) -> Bool {
            if layer.utilityLayer != nil { return true }
            switch layer.contentKind {
            case "container", "sound", "pointLight", "directionalLight", "tubeLight": return false
            case "spotLight": return activeSpotLight?.plansByLayerID[layer.id] != nil
            case "particle":
                return particleBatches[layer.id]?.contains {
                    $0.draw.refraction != nil || $0.draw.renderState.depthWriteEnabled
                        || $0.draw.renderState.blendMode != .additive
                } ?? false
            case "image", "solid", "text":
                guard (layer.colorBlendMode ?? 0) == 0,
                      cameraFrame.resolvesPerspective(for: layer) else { return true }
                let state = modelFrame.imageMaterialStates[layer.id]
                if state?.supportsImageNormalDepth == true { return true }
                let testsDepth = state.map {
                    $0.depthTest == .enabled && (layer.contentKind != "text" || $0.rawValues.depthTest != nil)
                } ?? false
                guard layer.effects.contains(where: { $0.visible != false }) else { return !testsDepth }
                guard let claim = imageCompositor.preflightResolvedMaterialClaim(layerID: layer.id).execution,
                      claim.sourceRoute == .capturedLayerTexture, claim.dependencyOwnership == .none,
                      claim.sceneBackgroundRequirement == nil else { return true }
                return !(testsDepth || (layer.contentKind == "solid" && claim.supportsTerminalMaterialReplay))
            default: return true
            }
        }

        var depths = layerDepths
        if mayOrderText {
            // A flush before a later draw or prefix reader still needs the
            // earlier glyph's depth to protect its original contribution.
            for layer in authored.reversed() {
                if depths[layer.id] != nil { continue }
                let isText = layer.contentKind == "text"
                if isText || (!sorting && layer.contentKind == "image"),
                   let state = modelFrame.imageMaterialStates[layer.id],
                   let depth = worldTransparencyDepth(layer, state: state, cameraFrame: cameraFrame,
                       worldFrame: worldFrames[layer.id], utility: utility) {
                    if isText {
                        modelFrame.imageMaterialStates[layer.id] = state.withoutDepthWrite
                        if sorting { depths[layer.id] = depth }
                    }
                } else if isBarrier(layer) { break }
            }
        }
        let hasBackgroundCuts = !backgroundCuts.isEmpty
        guard !depths.isEmpty || hasBackgroundCuts else { return nil }

        var ordered: [SceneRenderDescriptor.Layer] = []
        ordered.reserveCapacity(authored.count)
        var transparent: [(layer: SceneRenderDescriptor.Layer, depth: Float)] = []
        var firstBackgroundCut: Int?
        var lateOpaque: [SceneRenderDescriptor.Layer] = []
        var movedOpaque = false

        func finishOpaquePrefix() {
            if let firstBackgroundCut, !lateOpaque.isEmpty {
                ordered.insert(contentsOf: lateOpaque, at: firstBackgroundCut)
                lateOpaque.removeAll(keepingCapacity: true)
                movedOpaque = true
            }
            firstBackgroundCut = nil
        }

        func finishRange() {
            if transparent.count > 1 {
                // Swift sort is stable. Equal-depth cards keep their input order.
                transparent.sort { $0.depth > $1.depth }
            }
            for entry in transparent { ordered.append(entry.layer) }
            transparent.removeAll(keepingCapacity: true)
        }
        for layer in authored {
            let isBackgroundCut = hasBackgroundCuts && backgroundCuts.contains(layer.id)
            if firstBackgroundCut != nil, !isBackgroundCut {
                if hasWorldOrderDependency(layer.id, utility: utility) {
                    finishOpaquePrefix()
                } else if visible.contains(layer.id) {
                    if drawsOpaqueModel(layer) {
                        lateOpaque.append(layer)
                        continue
                    }
                    if endsOpaquePrefix(layer) { finishOpaquePrefix() }
                }
            }
            if let depth = depths[layer.id] {
                transparent.append((layer, depth))
                continue
            }
            if !transparent.isEmpty, isBarrier(layer) { finishRange() }
            if isBackgroundCut && firstBackgroundCut == nil {
                firstBackgroundCut = ordered.count
            }
            ordered.append(layer)
        }
        finishRange()
        finishOpaquePrefix()
        return movedOpaque || !depths.isEmpty ? ordered : nil
    }

    /// Owns prepared frame order and each layer's utility defer. Closing group
    /// encoders and finishing the main pass are part of the same stage.
    func encodeOrderedLayers(
        orderedLayers: [SceneRenderDescriptor.Layer],
        initiallyStopped: Bool,
        needsTerminalScratch: Bool,
        preparedGraphOutputLayerIDs: Set<Int>,
        preparationSchedule: SceneDependencyRenderPlan.PreparationSchedule,
        frameVisibleLayerIDs: Set<Int>,
        omittedPrivateLayerIDs: Set<Int>,
        imageTextures: SceneBaseImageTextureSnapshot,
        imagePipeline: SceneImageLayerPipeline?,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling],
        resolvedMaterialFrameTargetPlans: [Int: SceneResolvedMaterialFrameTargetPlan],
        frameContext: SceneFrameContext,
        frameWorldFrames: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        parallaxMouseNormalized: SIMD2<Float>,
        parallaxConfiguration: SceneLayerParallax.Configuration,
        viewportSize: CGSize,
        time: Float,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameLightSnapshot: SceneLightSnapshot,
        reflection: ReflectionFrame,
        environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?,
        modelFrame: StaticModelFrame,
        pointVolumePipeline: ScenePointVolumePipeline?, drawsCanvasPointVolume: Bool,
        activeSpotLight: SceneSpotLightRuntime?, volumeUse: inout SceneVolumeUse.Rendered,
        mainPass: SceneMainPassEncoder,
        rootMultisample: RootMultisamplePlan?,
        ordinaryRasterProjection: OrdinaryRasterProjection? = nil,
        boundedSuffix: BoundedColorSuffix? = nil,
        compositionGroupRuntime: SceneCompositionGroupFrameRuntime?,
        commandBuffer: MTLCommandBuffer,
        effectExecutionTrace: SceneEffectExecutionFrameTrace?,
        particleBatchesByID: [Int: [SceneParticleMetalPipeline.PreparedBatch]],
        particlePipeline: SceneParticleMetalPipeline?,
        frameDepthLeases: inout [SceneParticleDepthTargetLease],
        particlePerformanceObservations: inout [SceneParticlePerformanceObservation]?,
        performanceTelemetry: SceneFramePerformanceTelemetry?,
        sceneColor: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?,
        frameProjection: SceneMetalRendererFrameWorldProjection,
        layerTopology: SceneScriptLayerTopologySnapshot?,
        sourceUpdateTransaction: SceneSourceUpdateTransaction,
        initialVideoPresentation: inout InitialVideoPresentation?
    ) -> FrameOutcome? {
#if DEBUG
        let collectsPointLightExecutionEvidence =
            SceneDesktopWallpaperHost.usesDebugEvidenceWindow
            && frameContext.frameIndex <= 2
            && !frameLightSnapshot.point.isEmpty
        var dynamicEncodedLayerCount = 0
        var dynamicPassthroughLayerCount = 0
        var pointLitStaticModelLayerIDs: [Int] = []
#endif
        scriptModelPipeline?.beginFrame(with: layerTopology)
        var readyGraphOutputLayerIDs = preparedGraphOutputLayerIDs
        var stopsAfterClaimedFailure = initiallyStopped
        var lastLayerPass: SceneMainPassEncoder?
        if rootMultisample == nil, mainPass.colorTarget.isFramebufferOnly,
           mainPass.prepareLocalTerminal != nil,
           let last = orderedLayers.last(where: { layer in
               frameVisibleLayerIDs.contains(layer.id)
                   || frameProjection.utilityExecution.plansByTriggerLayerID[layer.id] != nil
                   || preparationSchedule.providersBeforeLayerID[layer.id] != nil
           }),
           last.contentKind == "solid", last.utilityLayer == nil,
           !hasWorldOrderDependency(last.id, utility: frameProjection.utilityExecution),
           !cameraFrame.resolvesPerspective(for: last),
           resolvedMaterialFrameTargetPlans[last.id] == nil,
           baseMaterialProviderBindings.baseMaterialBindings[last.id] == nil,
           baseMaterialProviderBindings.lightingProfile(for: last)?
            .drawsSurface(allowsSceneReflection: environmentSource != nil) != true,
           !last.effects.contains(where: { $0.visible != false }) {
            mainPass.localSolidMultisampleLayerID = last.id
        }
#if DEBUG
        performanceTelemetry?.beginStage("layer-loop")
#endif

#if DEBUG
        let hubLayerLoopStart = ProcessInfo.processInfo.systemUptime
#endif
        func beginRasterSuffix(at layerID: Int) {
            guard case let .afterColor(start, targets) = rootMultisample, start == layerID,
                  let imagePipeline else { return }
            _ = mainPass.beginMultisamplingAfterColorPrefix(
                attachmentsForTarget: targets.forTarget, prepareCrop: {
                    guard let suffix = boundedSuffix, let offscreenTexturePool,
                          let texture = mainPass.reserveColorSuffix(width: suffix.attachment.width,
                            height: suffix.attachment.height, { width, height, buffer in
                                offscreenTexturePool.reserveDisplayScratch(width: width, height: height,
                                    commandBuffer: buffer, use: .colorSuffix)
                            })
                    else { return nil }
                    return (texture, suffix.region)
                },
                seedColor: { imagePipeline.seedMultisampleColor(from: $0, origin: $1, encoder: $2) }
            )
        }
        let resolvesBeforeLayer: Int?
        if !stopsAfterClaimedFailure, case let .leadingOrdinary(boundary, targets) = rootMultisample,
           mainPass.beginMultisamplingFromClear(attachmentsForTarget: targets.forTarget) {
            resolvesBeforeLayer = boundary
        } else {
            resolvesBeforeLayer = nil
        }
        frameLayers: for layer in orderedLayers {
            if stopsAfterClaimedFailure || modelFrame.depthDeferralReason != nil
                || modelFrame.sceneDepthFailureReason != nil { break frameLayers }
            if layer.id == resolvesBeforeLayer, !mainPass.resolveForSingleSampleTail() {
                stopsAfterClaimedFailure = true
                break frameLayers
            }
            defer {
                if !stopsAfterClaimedFailure,
                   case let .clear(_, trigger?) = rootMultisample, trigger == layer.id,
                   !mainPass.resolveForSingleSampleTail() {
                    stopsAfterClaimedFailure = true
                }
                if !stopsAfterClaimedFailure,
                   !renderUtilityPlans(triggeredBy: layer.id,
                    frameVisibleLayerIDs: frameVisibleLayerIDs,
                    imagePipeline: imagePipeline,
                    offscreenTexturePool: offscreenTexturePool, frameContext: frameContext,
                    worldFramesByLayerID: frameWorldFrames, cameraFrame: cameraFrame,
                    parallaxConfiguration: parallaxConfiguration, viewportSize: viewportSize,
                    time: time, mainPass: mainPass, commandBuffer: commandBuffer,
                    modelFrame: modelFrame,
                    effectExecutionTrace: effectExecutionTrace,
                    resolvedMaterialFrameTargetPlans:
                        resolvedMaterialFrameTargetPlans,
                    compositionGroupRuntime: compositionGroupRuntime,
                    utilityExecution: frameProjection.utilityExecution,
                    layersByID: frameProjection.layersByID) {
                    // A utility plan that hit typed identity drift already
                    // sealed the frame as failed, so stop the layer loop like
                    // every other `.invalid` consumer instead of encoding
                    // work that can never be presented.
                    stopsAfterClaimedFailure = true
                }
            }
            // D1: a composition-group member encodes into its group's
            // isolated target. A degraded group skips the member entirely —
            // uncomposited member content must never reach the parent
            // target. The utility defer above stays registered so an
            // enclosing group whose trigger lands on this layer still
            // composites. Only one render encoder may be open per command
            // buffer, so switching passes closes the previous layer's pass.
            let layerMainPass: SceneMainPassEncoder
            let skipsGroupMember: Bool
            if let compositionGroupRuntime,
               let groupPass = compositionGroupRuntime.renderPass(
                   forLayerID: layer.id, beginsRendering: true
               ), groupPass !== mainPass {
                layerMainPass = groupPass
                skipsGroupMember = false
            } else {
                layerMainPass = mainPass
                skipsGroupMember = compositionGroupRuntime != nil
                    && frameProjection.utilityExecution.memberRootsByLayerID[layer.id] != nil
            }
            let providerIDs = preparationSchedule.providersBeforeLayerID[layer.id]
            if skipsGroupMember && providerIDs == nil { continue }
            if layerMainPass !== lastLayerPass {
                lastLayerPass?.closeForOffscreen()
            }
            lastLayerPass = layerMainPass
            if let imagePipeline, let providerIDs {
                guard let prepared = prepareDependencyProviders(
                    providerLayerIDs: providerIDs, layersByID: frameProjection.layersByID,
                    frameVisibleLayerIDs: frameVisibleLayerIDs, imageTextures: imageTextures,
                    imagePipeline: imagePipeline, frameContext: frameContext,
                    worldFramesByLayerID: frameWorldFrames, cameraFrame: cameraFrame,
                    parallaxConfiguration: parallaxConfiguration, viewportSize: viewportSize,
                    mainPass: layerMainPass, framePlans: resolvedMaterialFrameTargetPlans,
                    commandBuffer: commandBuffer, executionTrace: effectExecutionTrace
                ) else {
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
                readyGraphOutputLayerIDs.formUnion(prepared)
            }
            if skipsGroupMember || omittedPrivateLayerIDs.contains(layer.id) { continue }
            let reusesPreparedOutput = readyGraphOutputLayerIDs.contains(layer.id)
            if !reusesPreparedOutput, !frameVisibleLayerIDs.contains(layer.id),
               preparationSchedule.scheduledGraphProviderLayerIDs.contains(layer.id) { continue }
            if reusesPreparedOutput && !frameVisibleLayerIDs.contains(layer.id) { continue }
            let baseSelection: SceneBaseMaterialTextureSelection
            switch layer.contentKind {
            case "image", "solid", "text":
                baseSelection = reusesPreparedOutput ? .missing : baseMaterialTextureSelection(
                    for: layer,
                    imageTextures: imageTextures,
                    readyProviderUsesAuthoredLayerColor:
                        baseMaterialReadyProviderUsesAuthoredLayerColor(
                            for: layer,
                            dynamicValues: frameContext.dynamicValues
                        )
                )
            default:
                baseSelection = .missing
            }
            let baseSource = baseSelection.source
            if let reasonCode = baseSelection.rejectedProviderReason {
#if DEBUG
                effectExecutionTrace?.recordRouteOperation(
                    layerID: layer.id,
                    origin: Self.effectExecutionOrigin(for: layer.contentKind),
                    operation: "base-material-provider-rejected",
                    outcome: .failed(reasonCode: reasonCode)
                )
#endif

            } else if baseSource?.usesSystemProvider == true {
#if DEBUG
                effectExecutionTrace?.recordRouteOperation(
                    layerID: layer.id,
                    origin: Self.effectExecutionOrigin(for: layer.contentKind),
                    operation: "base-material-system-provider",
                    outcome: .encoded
                )
#endif

            } else if baseSource?.usesUserPropertyProvider == true {
#if DEBUG
                effectExecutionTrace?.recordRouteOperation(
                    layerID: layer.id,
                    origin: Self.effectExecutionOrigin(for: layer.contentKind),
                    operation: "base-material-user-property-provider",
                    outcome: .encoded
                )
#endif

            }
            if !reusesPreparedOutput,
               let providerGraphEncoded = executeDependencyGraphProviderIfRequired(
                layer: layer,
                isVisibleExecutionRoot: frameVisibleLayerIDs.contains(layer.id),
                framePlan: resolvedMaterialFrameTargetPlans[layer.id],
                textureRegistry: textureRegistry,
                dependencyRuntime: dependencyRuntime,
                mainPass: layerMainPass,
                commandBuffer: commandBuffer,
                geometryProduct: imageTextures.geometryProducts[layer.id],
                imagePipeline: imagePipeline,
                executionTrace: effectExecutionTrace
            ) {
                if !providerGraphEncoded {
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
                continue
            }
            if let imagePipeline, preparationSchedule.authoredRawProviderLayerIDs.contains(layer.id) {
                let captureResult = captureRawDependencyProvider(layer: layer, source: baseSource,
                    imageTextures: imageTextures, imagePipeline: imagePipeline, frameContext: frameContext,
                    worldFrames: frameWorldFrames, cameraFrame: cameraFrame,
                    parallax: parallaxConfiguration, viewportSize: viewportSize, mainPass: layerMainPass)

                // This route owns no publication of its own: an ordinary
                // miss keeps previous-current and the consumer-side
                // resolution localises it. A typed identity rejection is only
                // visible here, so it must fail closed instead of being
                // downgraded to that ordinary miss.
                if case let .invalid(reasonCode)? = captureResult {
#if DEBUG
                    effectExecutionTrace?.recordRouteOperation(
                        layerID: layer.id,
                        origin: Self.effectExecutionOrigin(
                            for: layer.contentKind
                        ),
                        operation: "named-provider-capture",
                        outcome: .failed(reasonCode: reasonCode)
                    )
#endif

                    imageCompositor.recordResolvedMaterialFramePreflightFailure(
                        reasonCode
                    )
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
            }
            guard frameVisibleLayerIDs.contains(layer.id) else { continue }
            switch layer.contentKind {
            case "image", "solid", "text":
                guard let imagePipeline,
                      !modelFrame.unavailableImageMaterialLayerIDs.contains(layer.id) else { continue }
                let videoLayerID = baseMaterialProviderBindings.namedSources[layer.id]?.providerLayerID ?? layer.id
                if baseSelection.hasPendingAuthoredVideo {
                    initialVideoPresentation?.pendingLayerIDs.insert(videoLayerID)
                }
                let observesOrdinaryVideo: Bool
                if reusesPreparedOutput || layerMainPass !== mainPass {
                    observesOrdinaryVideo = false
                } else if case .provider(.video)? = baseSource?.candidate?.identity {
                    observesOrdinaryVideo = true
                } else if case .provider(.namedLayerTarget)? = baseSource?.candidate?.identity {
                    observesOrdinaryVideo = imageTextures.initialVideoReadiness?[videoLayerID] != nil
                } else if baseSelection.hasPendingAuthoredVideo {
                    observesOrdinaryVideo = true
                } else if case .missing = baseSelection {
                    observesOrdinaryVideo = imageTextures.initialVideoReadiness?[videoLayerID] == .unavailable
                } else {
                    observesOrdinaryVideo = false
                }
                guard baseSource != nil || observesOrdinaryVideo || reusesPreparedOutput else { continue }
                let layerAlpha = reusesPreparedOutput ? 1 : SceneDynamicLayerValues.alpha(
                    layerID: layer.id, authoredValue: layer.alpha,
                    snapshot: frameContext.dynamicValues
                )
                let sourceMaterialAlpha: Float = reusesPreparedOutput ? 1 : baseMaterialProviderBindings.sourceMaterialAlpha(
                    layer: layer, snapshot: frameContext.dynamicValues
                )
                let usesPerspective = cameraFrame.resolvesPerspective(for: layer)
                let isWitness = ordinaryRasterProjection?.layerID == layer.id
                let preparedProjection = isWitness ? ordinaryRasterProjection : boundedSuffix?.projections[layer.id]
                if isWitness, baseSource != nil { beginRasterSuffix(at: layer.id) }
                let model = preparedProjection?.model ?? imageTextures.geometryProducts[layer.id].map {
                    geometryModelMatrix(
                        for: layer, worldFramesByLayerID: frameWorldFrames,
                        authoredSize: $0.authoredSize,
                        parallaxMouseNormalized: parallaxMouseNormalized,
                        configuration: parallaxConfiguration,
                        visibleHalfExtents: cameraFrame.coverHalfExtents,
                        usesPerspective: usesPerspective, dynamicValues: frameContext.dynamicValues
                    )
                } ?? ordinaryImageModelMatrix(for: layer, imageTextures: imageTextures,
                    worldFrames: frameWorldFrames, parallax: parallaxMouseNormalized,
                    configuration: parallaxConfiguration, camera: cameraFrame, usesPerspective: usesPerspective, dynamicValues: frameContext.dynamicValues)
                let mvp = preparedProjection?.mvp ?? (cameraFrame.viewProjection(for: layer) * model)
                let isVisibleOrdinaryVideo = observesOrdinaryVideo && layerAlpha > 0
                    && sourceMaterialAlpha > 0
                    && SceneLayerSourcePassthroughPlan.projectedGeometry(for: mvp) != nil
                if isVisibleOrdinaryVideo {
                    if baseSelection.hasPendingAuthoredVideo {
                        initialVideoPresentation?.pendingSurfaceLayerIDs.insert(videoLayerID)
                    } else if imageTextures.initialVideoReadiness?[videoLayerID] == .unavailable {
                        initialVideoPresentation?.hasUnavailableVideo = true
                    }
                }
                let imageResult: (stop: Bool, outcome: SceneImageLayerCompositor.DrawOutcome?)
                if reusesPreparedOutput {
                    imageResult = encodePreparedImageLayerOutput(layer: layer,
                        geometryProduct: imageTextures.geometryProducts[layer.id], imagePipeline: imagePipeline,
                        model: model, mvp: mvp, cameraFrame: cameraFrame, usesPerspective: usesPerspective,
                        time: time, frameLightSnapshot: frameLightSnapshot, modelFrame: modelFrame,
                        layerMainPass: layerMainPass, commandBuffer: commandBuffer,
                        effectExecutionTrace: effectExecutionTrace)
                } else {
                    guard let baseSource else { continue }
                    imageResult = encodeImageLayer(
                        layer: layer,
                        baseSource: baseSource,
                        imageTextures: imageTextures,
                        imagePipeline: imagePipeline,
                        specializedBaseTextureSamplings: specializedBaseTextureSamplings,
                        resolvedMaterialFrameTargetPlans: resolvedMaterialFrameTargetPlans,
                        frameContext: frameContext,
                        frameWorldFrames: frameWorldFrames,
                        cameraFrame: cameraFrame,
                        model: model,
                        mvp: mvp,
                        usesPerspective: usesPerspective,
                        layerAlpha: layerAlpha,
                        sourceMaterialAlpha: sourceMaterialAlpha,
                        viewportSize: viewportSize,
                        time: time,
                        offscreenTexturePool: offscreenTexturePool,
                        frameLightSnapshot: frameLightSnapshot,
                        reflection: reflection,
                        environmentSource: environmentSource,
                        modelFrame: modelFrame,
                        layerMainPass: layerMainPass,
                        commandBuffer: commandBuffer,
                        effectExecutionTrace: effectExecutionTrace
                    )
                }
                if imageResult.stop {
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
                guard let drawOutcome = imageResult.outcome else { continue }
                if isVisibleOrdinaryVideo && drawOutcome.encoded {
                    initialVideoPresentation?.readyLayerIDs.insert(videoLayerID)
                }
#if DEBUG
                if frameProjection.dynamicLayerIDs.contains(layer.id) {
                    if drawOutcome.encoded {
                        dynamicEncodedLayerCount += 1
                    }
                    if case .layerSourcePassthrough = drawOutcome {
                        dynamicPassthroughLayerCount += 1
                    }
                }
#endif
                if !reusesPreparedOutput {
                    dependencyRuntime.recordBindingIfRequired(
                        for: layer.id,
                        encoded: drawOutcome.consumedDependency,
                        on: commandBuffer
                    )
                }
                if !drawOutcome.encoded,
                   resolvedMaterialFrameTargetPlans[layer.id] != nil {
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
            case "composition":
                // D1: an isolated-group root without an admitted frame plan
                // must keep previous-current. Its members encoded only into
                // the group target, so the flat composition fallback would
                // draw parent content that never contained them.
                if resolvedMaterialFrameTargetPlans[layer.id] == nil,
                   layer.utilityLayer?.framebufferSource == nil,
                   frameProjection.utilityExecution.membersByRootID[layer.id] == nil,
                   let imagePipeline {
                    _ = drawCompositionSourceFallback(
                        layer: layer,
                        imageTextures: imageTextures,
                        imagePipeline: imagePipeline,
                        frameContext: frameContext,
                        worldFramesByLayerID: frameWorldFrames,
                        cameraFrame: cameraFrame,
                        parallaxConfiguration: parallaxConfiguration,
                        time: time,
                        mainPass: layerMainPass,
                        executionTrace: effectExecutionTrace
                    )
                }
            case "project", "fullscreen":
                break
            case "model":
                if initialVideoPresentation != nil,
                   let videoAlbedos = staticModelResources.videoAlbedoAssetsByLayerID[layer.id],
                   SceneDynamicLayerValues.alpha(layerID: layer.id,
                    authoredValue: layer.alpha, snapshot: frameContext.dynamicValues) > 0 {
                    for identity in videoAlbedos where staticModelResources[layer.id]?.contains(where: {
                        $0.albedoSource == .asset(identity) && staticModelUsesAlbedoFallback($0)
                    }) == true {
                        if case .pending = textureRegistry.lookup(.asset(identity)) {
                            initialVideoPresentation?.pendingLayerIDs.insert(layer.id)
                            if layerMainPass === mainPass {
                                initialVideoPresentation?.pendingSurfaceLayerIDs.insert(layer.id)
                            }
                        }
                    }
                }
                beginRasterSuffix(at: layer.id)
                let lit = drawStaticModel(layer: layer, state: modelFrame,
                    worldFrames: frameWorldFrames, frameContext: frameContext,
                    cameraFrame: cameraFrame, lighting: frameLightSnapshot,
                    reflection: layerMainPass === mainPass ? reflection.preparedEnvironment : nil,
                    pass: layerMainPass, commandBuffer: commandBuffer, leases: &frameDepthLeases)
                if let reason = modelFrame.depthDeferralReason {
                    compositionGroupRuntime?.closeAllGroupEncoders()
                    mainPass.closeForOffscreen()
                    return .deferred(reasonCode: reason)
                }
#if DEBUG
                if collectsPointLightExecutionEvidence, lit { pointLitStaticModelLayerIDs.append(layer.id) }
#endif
            case "scriptModel":
                guard let modelID = layer.scriptModelIdentity,
                      let geometry = layerTopology?.modelGeometryByID[modelID],
                      let world = frameWorldFrames[layer.id] else { continue }
                let alpha = SceneDynamicLayerValues.alpha(
                    layerID: layer.id, authoredValue: layer.alpha, snapshot: frameContext.dynamicValues)
                if alpha <= 0 { continue }
                let color = SceneDynamicLayerValues.color(
                    layerID: layer.id, authoredValue: layer.colorRGB,
                    snapshot: frameContext.dynamicValues)
                let model = authoredGeometryModelMatrix(
                    for: layer, worldFrame: world, authoredSize: .zero,
                    usesPerspective: cameraFrame.resolvesPerspective(for: layer),
                    dynamicValues: frameContext.dynamicValues)
                let drawn = scriptModelPipeline?.draw(geometry,
                    transform: cameraFrame.viewProjection(for: layer) * model,
                    tint: SIMD4(color, alpha), pass: layerMainPass,
                    transaction: sourceUpdateTransaction) == true
#if DEBUG
                effectExecutionTrace?.recordRouteOperation(
                    layerID: layer.id, origin: Self.effectExecutionOrigin(for: layer.contentKind),
                    operation: "script-model", outcome: drawn ? .encoded : .failed(reasonCode: "script-model-unavailable")
                )
#endif
            case "quad":
                if !drawQuadLayer(
                    layer: layer,
                    resolvedFramePlan: resolvedMaterialFrameTargetPlans[layer.id],
                    frameContext: frameContext,
                    mainPass: layerMainPass,
                    executionTrace: effectExecutionTrace
                ) {
                    stopsAfterClaimedFailure = true
                    break frameLayers
                }
            case "spotLight":
                guard let activeSpotLight, layer.spotLight?.castsVolumetrics == true else { continue }
                if activeSpotLight.render(
                    layerID: layer.id, worldFrame: frameWorldFrames[layer.id],
                    frame: .init(
                        frameContext: frameContext, cameraFrame: cameraFrame,
                        mainPass: layerMainPass, commandBuffer: commandBuffer
                    )
                ) {
                    volumeUse.spot = true
                }
            case "particle":
                guard let particlePipeline,
                      let layerBatches = particleBatchesByID[layer.id] else { continue }
                if layerMainPass === mainPass { beginRasterSuffix(at: layer.id) }
                let model = particleModelMatrix(
                    for: layer, worldFramesByLayerID: frameWorldFrames,
                    parallaxMouseNormalized: parallaxMouseNormalized,
                    configuration: parallaxConfiguration,
                    referenceWorldFrame: layerBatches.first?.draw.referenceWorldFrame
                )
                let groupFrame = frameProjection.utilityExecution.memberRootsByLayerID[layer.id]
                    .flatMap { frameWorldFrames[$0] }
                let usesPerspective = cameraFrame.resolvesPerspective(for: layer)
                if let depthLease = particlePipeline.drawBatches(
                    layerBatches,
                    model: model,
                    cameraFrame: cameraFrame,
                    layerUsesPerspective: usesPerspective,
                    groupFrame: groupFrame,
                    viewportSize: SIMD2(
                        Float(viewportSize.width),
                        Float(viewportSize.height)
                    ),
                    ambient: frameLightSnapshot.authoredShaderLighting.ambient,
                    hdrEnabled: frameProjection.descriptor.hdrEnabled,
                    mainPass: layerMainPass,
                    commandBuffer: commandBuffer,
                    preparedDepth: modelFrame.particleDepth[layer.id]?.acquisition,
                    readOnlySceneDepth: {
                        guard layerMainPass === mainPass, cameraFrame.defaultsToPerspective,
                              usesPerspective else { return nil }
                        return modelFrame.particleReadOnlyDepth(pass: mainPass, commandBuffer: commandBuffer)
                    },
                    performanceObservations: &particlePerformanceObservations
                ) {
                    if modelFrame.particleDepth[layer.id] == nil { frameDepthLeases.append(depthLease) }
                }
            default:
                continue
            }
        }
#if DEBUG
        performanceTelemetry?.endStage("layer-loop")
#endif

#if DEBUG
        hubStage(.layerLoopMicros, hubLayerLoopStart)
#endif
        // The main pass may still owe its first attachment operation. End
        // group encoders before finishing it on the shared command buffer.
        compositionGroupRuntime?.closeAllGroupEncoders()

        if let reason = modelFrame.sceneDepthFailureReason {
            mainPass.closeForOffscreen()
            return .dropped(reasonCode: reason)
        }

        if let reason = modelFrame.depthDeferralReason {
            mainPass.closeForOffscreen()
            return .deferred(reasonCode: reason)
        }

        guard mainPass.finishCroppedColorSuffix() else {
            return .dropped(reasonCode: "scene-color-suffix-writeback-unavailable")
        }
        let volumeCamera: ScenePointVolumePipeline.Camera?
        if stopsAfterClaimedFailure {
            volumeCamera = nil
        } else if drawsCanvasPointVolume {
            volumeCamera = .init(orthographicViewProjection:
                mainPass.rasterClipProjection(cameraFrame.orthographicViewProjection))
        } else if modelFrame.hasVolumeOccluder, let farPlane = cameraFrame.nativeFarPlane {
            volumeCamera = .init(
                origin: cameraFrame.perspectiveEyePosition,
                near: frameProjection.descriptor.camera.nearZ,
                forward: cameraFrame.cameraForward, far: farPlane.z,
                horizontal: cameraFrame.cameraRight * (farPlane.x / farPlane.z),
                vertical: cameraFrame.cameraUp * (farPlane.y / farPlane.z))
        } else {
            volumeCamera = nil
        }
        if let volumeCamera, let volume = ScenePointVolumePipeline.prepare(
            lights: frameLightSnapshot.point, camera: volumeCamera, viewport: mainPass.targetExtent
        ) {
            volumeUse.point = .unavailable
            if let pointVolumePipeline {
                var depth: MTLTexture?
                var depthOrigin = SIMD2<UInt32>.zero
                let readyForDraw: Bool
                if drawsCanvasPointVolume {
                    readyForDraw = mainPass.resolveForSingleSampleTail()
                } else {
                    let footprint = ScenePointVolumePipeline.DepthFootprint(
                        coverage: volume.scissor, extent: mainPass.targetExtent)
                    depth = encodeVolumeOccluderDepth(state: modelFrame, pass: mainPass,
                        footprint: footprint, pool: offscreenTexturePool, groups: compositionGroupRuntime,
                        needsTerminalScratch: needsTerminalScratch)
                    depthOrigin = footprint.origin
                    readyForDraw = depth != nil
                }
                if readyForDraw, let encoder = mainPass.encoder(required: false) {
                    pointVolumePipeline.draw(volume, depth: depth, depthOrigin: depthOrigin, encoder: encoder)
                    if volume.usesOnlyAnalyticIntegration {
                        volumeUse.point = .analytic
                    } else {
                        volumeUse.point = pointVolumePipeline.quadraturePointCount == 6 ? .sixPoint : .fourPoint
                    }
#if DEBUG
                    if let trace = mainPass.compositionTrace, trace.isCompositionSelected {
                        let coverage = volume.scissor.map { "\($0.x),\($0.y),\($0.width),\($0.height)" } ?? "full"
                        trace.recordComposition(.init(kind: "point-volume",
                            source: depth.map { .init($0, role: "model-camera-depth") },
                            target: mainPass.compositionTarget,
                            access: depth == nil ? "unoccluded-canvas" : "texture-bind", outcome: "draw-encoded",
                            details: ["screenCoverage": coverage,
                                      "quadrature": String(pointVolumePipeline.quadraturePointCount),
                                      "layerIDs": frameLightSnapshot.point.compactMap {
                                $0.volume == nil || $0.color == .zero ? nil : $0.layerID.map(String.init)
                            }.joined(separator: ",")]))
                    }
#endif
                }
            }
        }

        let mainEncoded = mainPass.finishEnsuringClear()
        reflection.mainSourceCompleted = mainEncoded
        modelFrame.finishShadowUse(drewCompleteMainColor: mainEncoded && !stopsAfterClaimedFailure)
        if !mainEncoded && (sceneColor != nil || mainPass.rasterSampleCount > 1
            || (mainPass.submittedRasterSampleCount ?? 1) > 1) {
            return .dropped(reasonCode: "scene-color-main-encoder-unavailable")
        }
#if DEBUG
        if collectsPointLightExecutionEvidence {
            logStaticModelLightExecutionEvidence(
                frameContext: frameContext,
                frameLightSnapshot: frameLightSnapshot,
                encodedLayerIDs: pointLitStaticModelLayerIDs,
                commandBuffer: commandBuffer
            )
        }
        reportDynamicLayerRenderEvidence(
            projection: frameProjection,
            imageTextures: imageTextures,
            dynamicValues: frameContext.dynamicValues,
            encodedLayerCount: dynamicEncodedLayerCount,
            passthroughLayerCount: dynamicPassthroughLayerCount,
            frameIndex: frameContext.frameIndex,
            topologyRevision: layerTopology?.topologyRevision ?? 0,
            commandBuffer: commandBuffer
        )
#endif
        return nil
    }
}
