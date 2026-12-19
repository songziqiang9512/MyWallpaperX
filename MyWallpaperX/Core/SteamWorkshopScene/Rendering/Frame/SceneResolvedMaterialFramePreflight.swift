import CoreGraphics
import Metal
import simd

nonisolated extension SceneMetalRenderer {
    nonisolated struct ResolvedMaterialFrameSourceFacts {
        let claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution
        let requestedWidth: Int
        let requestedHeight: Int
        let scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase?
        let extentPolicy: SceneFullFrameExtentPolicy
        let preferredExtent: SIMD2<Int>?
        let wholeScreenColor: Bool
        let materialFunctionTargetsByEffect: [SceneAuthoredEffectRenderPlan.EffectKey:
            Set<SceneAuthoredEffectRenderPlan.TextureIdentity>]
        let materialFunctionInvocations: [SceneGraphMaterialFunctionInvocationRequest]
        let directDrawOutputModelViewProjection: simd_float4x4?
        let sceneBackgroundResource: SceneFrameTextureResource?
        let sourceTexture: MTLTexture?
        let sourceTextureUse: SceneTextureUse.Binding?
        let sourceUniforms: SceneLayerFragmentUniforms?
        let sourcePipeline: SceneImageLayerPipeline
        let framebufferSourceMaterial: SceneResolvedMaterialRuntimeBridge.FramebufferSourceMaterial?
        let sourceLighting: SceneBaseMaterialLitCapturePayload?
        let terminalReplayTarget: MTLTexture?
        var frameInputs: SceneResolvedMaterialRuntimeBridge.FrameInputs
    }

    func preflightResolvedMaterialFrameTargets(
        imageTextures: SceneBaseImageTextureSnapshot,
        observesTextureUse: Bool = false,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling] = [:],
        imagePipeline: SceneImageLayerPipeline?,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameVisibleLayerIDs: Set<Int>,
        sourcePlan: SceneDependencyRenderPlan.SourcePreparationPlan,
        frameContext: SceneFrameContext,
        worldFramesByLayerID: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        parallaxConfiguration: SceneLayerParallax.Configuration,
        mainTarget: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        baseMaterialSelections: inout [Int: SceneBaseMaterialTextureSelection],
        environmentSource: ((MTLCommandBuffer) -> SceneFrameTextureResource?)?,
        frameLightSnapshot: SceneLightSnapshot? = nil,
        compositionGroupRuntime: SceneCompositionGroupFrameRuntime? = nil,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        liveLayerIDs: Set<Int>,
        utilityExecution: SceneUtilityLayerRuntimePlanner.Execution
    ) -> SceneResolvedMaterialGraphComposition.FramePreflightResult {
#if DEBUG
        performanceTelemetry?.beginStage("admit-preflight-targets")
#endif

#if DEBUG
        defer { performanceTelemetry?.endStage("admit-preflight-targets") }
#endif

        let viewportSize = frameContext.screenSize
        let pixelLimit: Double
        switch textureQuality {
        case .full: pixelLimit = .infinity
        case .automatic:
            pixelLimit = offscreenTexturePool.map {
                SceneOffscreenResolutionPolicy.automaticPixelLimit(residentBytes: $0.residentByteBudget,
                    pixelBytes: $0.backbufferFormat.logicalBytesPerPixel, drawable: viewportSize)
            } ?? 0
        case .performance: pixelLimit = 0
        }
        let orderedLayers = sourcePlan.preparationLayerIDs.compactMap { layersByID[$0] }
        compositionGroupRuntime?.reserveSources(
            orderedRootIDs: utilityExecution.orderedRootIDs,
            visibleLayerIDs: frameVisibleLayerIDs,
            requiredExecutionLayerIDs: Set(sourcePlan.preparationLayerIDs)
        )
        var byLayerID: [Int: SceneResolvedMaterialFrameTargetPlan] = [:]
        var sources: [Int: ResolvedMaterialFrameSourceFacts] = [:]
        var sourceCoverageFallbacks: [Int: String] = [:]
        var graphTargetFallbacks: [Int: String] = [:]
        let materialFunctionMutationsByLayerID = Dictionary(
            grouping: frameContext.materialFunctionMutations,
            by: \.layerID
        )
        func materialFunctionInvocations(
            for layer: SceneRenderDescriptor.Layer
        ) -> [SceneGraphMaterialFunctionInvocationRequest] {
            (materialFunctionMutationsByLayerID[layer.id] ?? [])
                .map { mutation in
                    let descriptorID: String
                    if layer.effects.indices.contains(mutation.effectIndex) {
                        descriptorID = layer.effects[mutation.effectIndex].id
                    } else {
                        descriptorID = "invalid-effect-index-\(mutation.effectIndex)"
                    }
                    return SceneGraphMaterialFunctionInvocationRequest(
                        effect: .init(
                            layerID: layer.id,
                            effectIndex: mutation.effectIndex,
                            descriptorID: descriptorID
                        ),
                        functionName: mutation.functionName,
                        frameEpoch: textureRegistry.frameEpoch
                    )
                }
        }
        func invalid(
            _ reasonCode: String
        ) -> SceneResolvedMaterialGraphComposition.FramePreflightResult {
            .rejected(reasonCode: "frame-preparation-request-invalid:\(reasonCode)")
        }
        let orderingContext = SceneGraphCommandQueueOrderingContext(
            commandBuffer: commandBuffer
        )
        let time = Float(frameContext.sceneTime)
        let imageModel: (SceneRenderDescriptor.Layer, [Float]?) -> simd_float4x4 = {
            layer, renderSizeOverride in
            self.imageModelMatrix(
                for: layer,
                worldFramesByLayerID: worldFramesByLayerID,
                renderSizeOverride: renderSizeOverride,
                textPlacement: imageTextures.layerSourceTextPlacement(for: layer.id),
                parallaxMouseNormalized: frameContext.cameraParallaxPosition,
                configuration: parallaxConfiguration,
                visibleHalfExtents: cameraFrame.coverHalfExtents,
                usesPerspective: cameraFrame.resolvesPerspective(for: layer), dynamicValues: frameContext.dynamicValues
            )
        }
        let dependencyProviderPlacement: (SceneRenderDescriptor.Layer)
            -> (mvp: simd_float4x4, viewport: CGSize) = { provider in
            let worldMVP = cameraFrame.captureViewProjection(for: provider)
                * imageModel(provider, imageTextures.layerSourceRenderSize(for: provider.id))
            guard provider.utilityLayer != nil else { return (worldMVP, viewportSize) }
            return (compositionGroupRuntime?.rasterModelViewProjection(
                forLayerID: provider.id, worldMVP: worldMVP) ?? worldMVP,
                compositionGroupRuntime?.enclosingTargetSize(forLayerID: provider.id) ?? viewportSize)
        }
        let geometryModel: (
            SceneRenderDescriptor.Layer, SceneGeometryProduct
        ) -> simd_float4x4 = { layer, product in
            self.geometryModelMatrix(
                for: layer,
                worldFramesByLayerID: worldFramesByLayerID,
                authoredSize: product.authoredSize,
                parallaxMouseNormalized: frameContext.cameraParallaxPosition,
                configuration: parallaxConfiguration,
                visibleHalfExtents: cameraFrame.coverHalfExtents,
                usesPerspective: cameraFrame.resolvesPerspective(for: layer), dynamicValues: frameContext.dynamicValues
            )
        }
        var excludedSlotsByConsumerLayerID: [Int: Set<SceneEffectPassSlot>] = [:]
        for layer in orderedLayers {
            let layerID = layer.id
            var directDrawOutputModelViewProjection: simd_float4x4?
            var directDrawOutputUnitModelMatrix: simd_float4x4?
            var directDrawGeometry: SceneDirectDrawOutputGeometry.Resolved?
            var capturedUnitModelMatrix: simd_float4x4?
            // Values the preparation request consumes, captured by the same
            // single pass that sizes the frame target.
            var capturedLayerSource: SceneBaseMaterialTextureSource?
            var utilityCaptureGeometry: SceneCaptureGeometry?
            var framebufferSourceMaterial: SceneResolvedMaterialRuntimeBridge.FramebufferSourceMaterial?
            var effectSourceExtent: SceneLayerEffectSourceExtent?
            var scaledFramebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase?
            // A utility outside the capture schedule has no encoder to consume its reservation.
            guard layer.utilityLayer == nil || utilityExecution.captureLayerIDs.contains(layerID) else {
                continue
            }
            let preparedSourceMaterial = imageCompositor.resolvedMaterialRuntime?.sourceMaterials[layerID]
            if layer.utilityLayer?.framebufferSource != nil {
                guard case .capturedMain? = preparedSourceMaterial?.outputDomain,
                      imagePipeline?.supportsReadOnlyDepth == true else { continue }
            }
            let route = imageCompositor.preflightResolvedMaterialClaim(
                layerID: layer.id
            )
            let claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution
            switch route {
            case .unclaimed:
                continue
            case let .localFallback(reasonCode):
                return .rejected(reasonCode: reasonCode)
            case let .rejected(reasonCode):
                return .rejected(reasonCode: reasonCode)
            case let .claimed(value):
                claim = value
            }
            let selectedMainSource: MTLTexture
            if let compositionGroupRuntime {
                guard let source = compositionGroupRuntime.preparedSource(
                    forLayerID: layerID, mainTarget: mainTarget
                ) else {
                    graphTargetFallbacks[layerID] = "frame-target-plan-rejected"
                    continue
                }
                selectedMainSource = source
            } else {
                selectedMainSource = mainTarget
            }
            let effectDrawAlpha = SceneDynamicLayerValues.alpha(
                layerID: layerID,
                authoredValue: layer.alpha,
                snapshot: frameContext.dynamicValues
            )
            let desiredSize: CGSize
            var preferredExtent: SIMD2<Int>?
            var isPlainCapture = false
            var terminalReplayTarget = initialResolvedTerminalReplayTarget(
                claim: claim, layer: layer, cameraFrame: cameraFrame,
                imageTextures: imageTextures, isVisible: frameVisibleLayerIDs.contains(layerID),
                mainSource: selectedMainSource)
            let effectSourceExtentContract = imageTextures.geometryProducts[
                layerID
            ]?.effectSourceExtentContract ?? .scalableStandard
            switch claim.sourceRoute {
            case .capturedLayerTexture:
                let selection = cachedBaseMaterialTextureSelectionImpl(
                    for: layer,
                    imageTextures: imageTextures,
                    readyProviderUsesAuthoredLayerColor:
                        baseMaterialReadyProviderUsesAuthoredLayerColor(
                            for: layer,
                            dynamicValues: frameContext.dynamicValues
                        ),
                    cache: &baseMaterialSelections
                )
                let selectedSource: SceneBaseMaterialTextureSource
                switch selection {
                case let .source(value):
                    selectedSource = value
                case .missing, .pendingAuthoredVideo:
                    // An asynchronous source must not hold the entire scene
                    // at frame zero: submission also lets its decoder warm up.
                    // No source is fabricated; retry this layer next frame.
                    sourceCoverageFallbacks[layerID] = "layer-source-not-ready"
                    continue
                case let .rejected(reasonCode):
                    return .rejected(reasonCode: reasonCode)
                }
                capturedLayerSource = selectedSource
                if imageTextures.geometryProducts[layer.id] != nil {
                    // A Puppet graph processes the atlas before skinning. Its
                    // target therefore follows the atlas sampling extent and
                    // never the pose coverage or viewport projection.
                    desiredSize = selectedSource.candidate?.mappedSize
                        ?? CGSize(
                            width: selectedSource.texture.width,
                            height: selectedSource.texture.height
                        )
                    break
                }
                if layer.contentKind != "solid" {
                    guard let extent = SceneLayerEffectSourceExtent.resolve(
                        publishedRenderSizeWH:
                            imageTextures.layerSourceEffectRenderSize(for: layer.id),
                        authoredRenderSizeWH: layer.renderSizeWH,
                        candidateMappedSize: selectedSource.candidate?.originalMappedSize
                            ?? selectedSource.candidate?.mappedSize
                    ) else {
                        return .rejected(
                            reasonCode: "layer-effect-source-extent-unavailable"
                        )
                    }
                    effectSourceExtent = extent
                    if layer.contentKind == "image", layer.parentID == nil,
                       let width = Int(exactly: extent.pixelSize.width.rounded(.up)),
                       let height = Int(exactly: extent.pixelSize.height.rounded(.up)) {
                        scaledFramebufferBase = .init(width: width, height: height)
                    }
                    let model = imageModel(layer, imageTextures.layerSourceRenderSize(for: layer.id))
                    capturedUnitModelMatrix = model
                    if dependencyRuntime.requiresGraphOutputCapture(for: layerID) {
                        desiredSize = extent.pixelSize
                        break
                    }
                    // Ordinary terminals retain placement density; shared named
                    // textures above retain layer-local sampling dimensions.
                    desiredSize = extent.placementSize(worldExtent: SIMD2(
                        simd_length(model.columns.0), simd_length(model.columns.1)))
                    break
                }
                let usesAuthoredBackgroundWork = claim.sceneBackgroundRequirement != nil
                    && claim.supportsSourceSizedSolidEffects && layer.parentID == nil
                    && selectedMainSource === mainTarget && (layer.colorBlendMode ?? 0) == 0
                    && layer.staticBaseTexturePath == nil
                    && baseMaterialProviderBindings.baseMaterialBindings[layerID] == nil
                if !cameraFrame.resolvesPerspective(for: layer),
                   usesAuthoredBackgroundWork
                    || ((layer.colorBlendMode ?? 0) == 0 && claim.supportsTerminalMaterialReplay
                        && claim.sceneBackgroundRequirement == nil)
                    || ((layer.colorBlendMode ?? 0) != 0 && claim.supportsSourceSizedSolidEffects
                        && claim.sceneBackgroundRequirement == nil && claim.dependencyOwnership == .none),
                   frameVisibleLayerIDs.contains(layerID),
                   !dependencyRuntime.requiresGraphOutputCapture(for: layerID),
                   let authoredSize = layer.renderSizeWH,
                   authoredSize.allSatisfy({ $0 > 0 }),
                   let solidExtent = SceneLayerEffectSourceExtent.resolveSolid(
                       authoredRenderSizeWH: authoredSize
                   ) {
                    // The texture or authored solid owns its source extent;
                    // qualified normal/additive terminals draw at placement density.
                    desiredSize = usesAuthoredBackgroundWork ? solidExtent.pixelSize
                        : (selectedSource.candidate?.mappedSize ?? solidExtent.pixelSize)
                    if claim.supportsTerminalMaterialReplay,
                       (layer.colorBlendMode ?? 0) == 0 || layer.colorBlendMode == 31 {
                        terminalReplayTarget = selectedMainSource
                    }
                    break
                }
                if terminalReplayTarget != nil,
                   let authoredSize = layer.renderSizeWH,
                   let extent = SceneLayerEffectSourceExtent.resolveSolid(
                       authoredRenderSizeWH: authoredSize
                   ) {
                    // Source sampling and terminal raster density are distinct:
                    // the final material draws in the main compositor below.
                    desiredSize = extent.pixelSize
                    break
                }
                let model = imageModel(layer, imageTextures.layerSourceRenderSize(for: layer.id))
                capturedUnitModelMatrix = model
                guard let projectedSize =
                    SceneCaptureGeometryResolver.projectedPixelSize(
                    layerMVP: cameraFrame.viewProjection(for: layer) * model,
                    viewportSize: viewportSize
                    ) else {
                    return .rejected(
                        reasonCode: "solid-offscreen-size-unavailable"
                    )
                }
                if let authoredSize = layer.renderSizeWH {
                    guard let extent = SceneLayerEffectSourceExtent.resolveSolid(
                        authoredRenderSizeWH: authoredSize
                    ) else {
                        graphTargetFallbacks[layer.id] =
                            "frame-target-plan-unsupported-target-descriptor"
                        continue
                    }
                    // Hidden graph providers can carry data even when their
                    // displayed quad collapses. Preserve the authored source
                    // independently of placement, retaining larger sampling.
                    desiredSize = CGSize(
                        width: max(projectedSize.width, extent.pixelSize.width),
                        height: max(projectedSize.height, extent.pixelSize.height)
                    )
                } else {
                    desiredSize = projectedSize
                }
            case .capturedMainTargetTexture:
                guard let utility = layer.utilityLayer,
                      layer.contentKind == utility.kind.rawValue else {
                    return .rejected(
                        reasonCode: "utility-source-shape-invalid"
                    )
                }
                let model = imageModel(layer, nil)
                capturedUnitModelMatrix = model
                let memberLayerIDs = utilityExecution.membersByRootID[layerID]
                let publishesGraphOutput = dependencyRuntime.requiresGraphOutputCapture(for: layerID)
                guard let source = SceneResolvedMaterialUtilitySource.prepare(
                    layer: layer, unitModelMatrix: model, cameraFrame: cameraFrame,
                    viewportSize: viewportSize, groups: compositionGroupRuntime,
                    memberLayerIDs: memberLayerIDs,
                    sourceTexture: selectedMainSource, frameEpoch: textureRegistry.frameEpoch,
                    preparedMaterial: preparedSourceMaterial
                ) else {
                    if utility.framebufferSource != nil { continue }
                    if publishesGraphOutput, !frameVisibleLayerIDs.contains(layerID) {
                        graphTargetFallbacks[layerID] = "frame-target-plan-rejected"
                        continue
                    }
                    return .rejected(reasonCode: "utility-offscreen-size-unavailable")
                }
                utilityCaptureGeometry = source.geometry
                framebufferSourceMaterial = source.material
                let usesPerspective = cameraFrame.resolvesPerspective(for: layer)
                isPlainCapture = (utility.kind == .fullscreen || (utility.kind == .project && utility.copyBackground))
                    && !utility.passthrough && utility.framebufferSource == nil
                    && source.material == nil && selectedMainSource === mainTarget && !publishesGraphOutput
                    && layer.childLayerIDs.isEmpty && memberLayerIDs?.isEmpty != false
                    && layer.parentID == nil && !usesPerspective
                    && claim.usesOnlyWorkingTargets && claim.dependencyOwnership == .none
                    && claim.sceneBackgroundRequirement == nil && (layer.colorBlendMode ?? 0) == 0
                if utility.kind == .project, claim.hasNonUnitFramebufferScale, layer.parentID == nil,
                   layer.childLayerIDs.isEmpty, memberLayerIDs?.isEmpty != false,
                   selectedMainSource === mainTarget, source.material == nil,
                   !publishesGraphOutput, !cameraFrame.defaultsToPerspective,
                   !usesPerspective,
                   let pool = offscreenTexturePool,
                   let extent = SceneLayerEffectSourceExtent.resolve(
                       publishedRenderSizeWH: nil, authoredRenderSizeWH: layer.renderSizeWH,
                       candidateMappedSize: nil
                   ), let width = Int(exactly: extent.pixelSize.width.rounded(.up)),
                   let height = Int(exactly: extent.pixelSize.height.rounded(.up)) {
                    scaledFramebufferBase = .init(
                        width: width, height: height,
                        maximumTargetDimension: SceneOffscreenResolutionPolicy.maximumDimension(
                            hardLimit: pool.maxDimension, policy: .standard
                        )
                    )
                }
                let permitsPlacementTail = claim.supportsPlacementSpaceTerminalReplay
                    && memberLayerIDs?.isEmpty != false
                    && (compositionGroupRuntime.map {
                        $0.compositeTargetPass(forRootID: layerID)?.isSceneRoot == true
                    } ?? true)
                    && effectDrawAlpha == 1 && !usesPerspective
                if claim.supportsTerminalMaterialReplay,
                   frameVisibleLayerIDs.contains(layerID),
                   !publishesGraphOutput,
                   permitsPlacementTail || source.permitsAttachmentRead(layer: layer, alpha: effectDrawAlpha, cameraFrame: cameraFrame,
                       viewportSize: viewportSize, groups: compositionGroupRuntime,
                       memberLayerIDs: memberLayerIDs) {
                    terminalReplayTarget = permitsPlacementTail ? mainTarget : selectedMainSource
                }
                if terminalReplayTarget == nil, !publishesGraphOutput,
                   utility.kind == .composition, utility.copyBackground, source.material == nil,
                   memberLayerIDs == nil, layer.childLayerIDs.isEmpty, selectedMainSource === mainTarget,
                   !usesPerspective || (!cameraFrame.defaultsToPerspective
                       && !layer.hasIndependentBackgroundPlacement),
                   let extent = SceneLayerEffectSourceExtent.resolve(
                       publishedRenderSizeWH: nil, authoredRenderSizeWH: layer.renderSizeWH,
                       candidateMappedSize: nil
                   ), let width = Int(exactly: extent.pixelSize.width.rounded(.up)),
                      let height = Int(exactly: extent.pixelSize.height.rounded(.up)) {
                    desiredSize = extent.pixelSize
                    if !usesPerspective, max(width, height) > SceneOffscreenResolutionPolicy.standardMaximumDimension {
                        preferredExtent = .init(width, height)
                    }
                } else {
                    desiredSize = source.geometry.pixelSize
                }
            case .transparentDirectDraw:
                guard layer.contentKind == "quad",
                      let model = directDrawOutputModelMatrix(
                        for: layer, worldFramesByLayerID: worldFramesByLayerID,
                        parallaxMouseNormalized: frameContext.cameraParallaxPosition,
                        configuration: parallaxConfiguration
                      ), let geometry = prepareDirectDrawFrameTargetGeometry(
                        contract: claim.frameInputContract, snapshot: frameContext.dynamicValues,
                        canvasSize: parallaxConfiguration.orthoSize, squareUnitModelMatrix: model,
                        viewProjection: cameraFrame.viewProjection(for: layer),
                        viewportSize: frameContext.screenSize
                      ) else {
                    graphTargetFallbacks[layerID] = "direct-draw-output-geometry-invalid"
                    continue
                }
                directDrawOutputModelViewProjection = geometry.outputModelViewProjection
                directDrawOutputUnitModelMatrix = model
                directDrawGeometry = geometry.authoredDomain
                desiredSize = geometry.pixelSize
            }
            let invocations = materialFunctionInvocations(for: layer)
            var invocationFailure: String?
            var materialFunctionTargetsByEffect: [
                SceneAuthoredEffectRenderPlan.EffectKey:
                    Set<SceneAuthoredEffectRenderPlan.TextureIdentity>
            ] = [:]
            for invocation in invocations {
                guard claim.admittedGraphs.contains(where: {
                    $0.effects.first?.key == invocation.effect
                }) else {
                    invocationFailure = "function-invocation-unknown-effect"
                    break
                }
                guard let function = claim.clearFunctionsByEffect[invocation.effect]
                    .flatMap({ $0.function(named: invocation.functionName) }) else {
                    invocationFailure = "function-invocation-unknown-function"
                    break
                }
                materialFunctionTargetsByEffect[invocation.effect, default: []]
                    .formUnion(function.targets)
            }
            if let invocationFailure {
                graphTargetFallbacks[claim.layerID] = invocationFailure
                continue
            }
            let lightingProfile = baseMaterialProviderBindings.lightingProfile(for: layer)
            let drawsLitSurface = lightingProfile?.drawsSurface(allowsSceneReflection: environmentSource != nil) == true
            // Terminal admission already excludes published, perspective and atlas sources.
            let isPlainImage = layer.contentKind == "image" && terminalReplayTarget === mainTarget
                && claim.usesOnlyWorkingTargets && !drawsLitSurface && capturedLayerSource?.spriteFrame == nil
            var workingSize = desiredSize
            if isPlainImage, let bound = capturedLayerSource?.candidate?.mappedSize {
                // Placement retains authored units. Only the working texture follows the bound mip.
                workingSize.width = min(workingSize.width, bound.width)
                workingSize.height = min(workingSize.height, bound.height)
            }
            let requestedWidth = max(1, Int(workingSize.width.rounded(.up)))
            let requestedHeight = max(1, Int(workingSize.height.rounded(.up)))
            guard let layerModelMatrix = worldFramesByLayerID[layerID] else {
                return invalid("layer-\(layerID)-world-frame-missing")
            }
            let sourceMVP: simd_float4x4
            let outputMVP: simd_float4x4
            let effectUnitModelMatrix: simd_float4x4?
            let sourceTexture: MTLTexture?
            let sourceCandidate: SceneTextureCandidate?
            let sourceUsesAuthoredLayerColor: Bool
            let textureFrame: SceneTextureUVTransform
            let capturesMainTarget: Bool
            let capturedGeometry = claim.sourceRoute == .capturedLayerTexture ? imageTextures.geometryProducts[layerID] : nil
            var sourceUniforms: SceneLayerFragmentUniforms? = nil
            var atlasPlacement: (geometry: SceneGeometryProduct, model: simd_float4x4)?
            switch claim.sourceRoute {
            case .capturedLayerTexture:
                guard let source = capturedLayerSource else {
                    return invalid("layer-\(layerID)-source-texture-missing")
                }
                if let geometry = capturedGeometry {
                    // Effects operate on normalized atlas UV. Scale the unit
                    // effect card to authored pixels for pointer/projection
                    // uniforms; the final mesh draw still consumes raw vertex
                    // positions with the unscaled geometry MVP exactly once.
                    let model = geometryModel(layer, geometry)
                    atlasPlacement = (geometry, model)
                    let size = SceneMatrix.scale(SIMD3(
                            geometry.authoredSize.x,
                            geometry.authoredSize.y,
                            1
                        ))
                    sourceMVP = cameraFrame.viewProjection(for: layer) * model * size
                    effectUnitModelMatrix = model * size
                } else {
                    let model = capturedUnitModelMatrix
                        ?? imageModel(layer, imageTextures.layerSourceRenderSize(for: layerID))
                    sourceMVP = cameraFrame.viewProjection(for: layer) * model
                    effectUnitModelMatrix = model
                }
                outputMVP = sourceMVP
                sourceTexture = source.texture
                sourceCandidate = source.candidate
                sourceUsesAuthoredLayerColor = source.usesAuthoredLayerColor
                textureFrame = source.spriteFrame?.textureFrame ?? .identity
                capturesMainTarget = false
                if layer.contentKind == "solid" {
                    // Use the accepted solid target, including the authored
                    // source floor retained for zero-area data helpers.
                    guard let pool = offscreenTexturePool,
                          let size = SceneOffscreenResolutionPolicy.resolvedDimensions(
                            width: requestedWidth, height: requestedHeight,
                            hardLimit: pool.maxDimension,
                            policy: SceneOffscreenResolutionPolicy.chainPlanningPolicy(
                                effectSourceExtentContract.targetPolicy)) else {
                        graphTargetFallbacks[layerID] = "frame-target-plan-rejected"
                        continue
                    }
                    effectSourceExtent = SceneLayerEffectSourceExtent(pixelSize: CGSize(
                        width: size.0, height: size.1
                    ))
                }
            case .capturedMainTargetTexture:
                sourceMVP = cameraFrame.viewProjection(for: layer)
                    * (capturedUnitModelMatrix ?? imageModel(layer, nil))
                guard let geometry = utilityCaptureGeometry else {
                    return invalid("layer-\(layerID)-utility-geometry-invalid")
                }
                outputMVP = geometry.outputMVP
                effectUnitModelMatrix = geometry.outputUnitModelMatrix
                sourceTexture = selectedMainSource
                sourceCandidate = nil
                sourceUsesAuthoredLayerColor = false
                textureFrame = geometry.sourceUV
                capturesMainTarget = true
                effectSourceExtent = SceneLayerEffectSourceExtent(
                    pixelSize: desiredSize
                )
            case .transparentDirectDraw:
                guard let directDrawOutputMVP =
                        directDrawOutputModelViewProjection else {
                    return invalid(
                        "layer-\(layerID)-direct-draw-output-geometry-invalid"
                    )
                }
                sourceMVP = directDrawGeometry?.squareModelViewProjection ?? directDrawOutputMVP
                outputMVP = directDrawOutputMVP
                effectUnitModelMatrix = directDrawOutputUnitModelMatrix
                sourceTexture = nil
                sourceCandidate = nil
                sourceUsesAuthoredLayerColor = false
                textureFrame = .identity
                capturesMainTarget = false
                effectSourceExtent = nil
            }
            let effectProjectionMVP: simd_float4x4 = switch
                claim.frameInputContract.effectTextureProjectionSource
            {
            case .emittedOutputGeometry:
                outputMVP
            }
            let cursorInverse = SceneLayerCursorGeometry
                .preciseInverseModelViewProjection(effectProjectionMVP, allowingFlatDepth: capturedGeometry == nil)
            let requiresEffectProjection = claim.frameInputContract.requiresInvertibleEffectTextureProjection
            let canvasReference = requiresEffectProjection && claim.sourceRoute == .capturedLayerTexture
                ? cameraFrame.effectTextureCanvasReference(usesPerspective: cameraFrame.resolvesPerspective(for: layer))
                : nil
            guard let effectTextureProjectionMatrixInverse =
                    SceneLayerCursorGeometry.effectTextureProjectionInverse(
                        inverseModelViewProjection: cursorInverse,
                        projectedOrigin: effectProjectionMVP.columns.3,
                        canvasReference: canvasReference,
                        required: requiresEffectProjection
                    ) else {
                return invalid("layer-\(layerID)-effect-projection-inverse-invalid")
            }
            let cursor = SceneLayerCursorGeometry.layerUV(
                mouseNormalized: frameContext.pointer.current,
                inverseModelViewProjection: cursorInverse
            )
            let previousCursor = SceneLayerCursorGeometry.layerUV(
                mouseNormalized: frameContext.pointer.previous,
                inverseModelViewProjection: cursorInverse
            )
            let effectDrawColor = SceneDynamicLayerValues.color(
                layerID: layerID,
                authoredValue: layer.colorRGB,
                snapshot: frameContext.dynamicValues
            )
            if let texture = sourceTexture {
                let request = SceneImageLayerDrawRequest(
                    layer: layer,
                    texture: texture,
                    baseTextureCandidate: sourceCandidate,
                    baseTextureSampling: specializedBaseTextureSamplings[layerID],
                    masks: .empty,
                    textureFrame: textureFrame,
                    mvp: outputMVP,
                    uniforms: .init(
                        time: time,
                        alpha: capturesMainTarget ? 1 : effectDrawAlpha,
                        cursorUV: cursor ?? .zero,
                        previousCursorUV: previousCursor ?? cursor ?? .zero,
                        cursorIsInside:
                            frameContext.pointer.isInside && cursor != nil,
                        previousCursorIsInside:
                            frameContext.pointer.isInside && previousCursor != nil,
                        primaryButtonIsDown:
                            frameContext.pointer.isPrimaryButtonDown,
                        frameTime: Float(frameContext.frameTime),
                        tint: capturesMainTarget || !sourceUsesAuthoredLayerColor
                            ? SIMD3(repeating: 1)
                            : effectDrawColor,
                        brightness: capturesMainTarget ? nil : SceneDynamicLayerValues.brightness(
                            layerID: layerID, authoredValue: layer.brightness, snapshot: frameContext.dynamicValues)
                    ),
                    sourceMaterialAlpha: capturesMainTarget ? 1
                        : baseMaterialProviderBindings.sourceMaterialAlpha(
                            layer: layer, snapshot: frameContext.dynamicValues
                        ),
                    sourceMaterialColor: capturesMainTarget ? .init(repeating: 1)
                        : baseMaterialProviderBindings.sourceMaterialColor(
                            layer: layer, snapshot: frameContext.dynamicValues
                        ),
                    offscreenTexturePool: nil,
                    effectSourceExtent: effectSourceExtent,
                    requiresSourceCopy: false,
                    finalCompositeAlpha: nil
                )
                guard var uniforms = imageCompositor.sourceFragmentUniforms(
                    for: request,
                    routesOffscreen: true
                ) else {
                    return invalid("layer-\(layerID)-source-uniforms-invalid")
                }
                if capturesMainTarget {
                    // The captured attachment extends its viewport edges. An
                    // authored repeat still applies when the Program samples it.
                    uniforms.sourceSampling.x &= ~UInt32(1)
                }
                uniforms.projectSourceCapture(utilityCaptureGeometry?.sourceProjection)
                sourceUniforms = uniforms
            }
            let sceneBackgroundResource: SceneFrameTextureResource?
            if let requirement = claim.sceneBackgroundRequirement {
                guard requirement.layerID == layerID,
                      let resource = SceneFrameTextureResource
                        .sameFrameSceneBackground(
                            consumerLayerID: layerID,
                            frameEpoch: textureRegistry.frameEpoch,
                            texture: compositionGroupRuntime?.enclosingTarget(forLayerID: layerID) ?? mainTarget
                        ) else {
                    return invalid("layer-\(layerID)-scene-background-invalid")
                }
                sceneBackgroundResource = resource
            } else {
                sceneBackgroundResource = nil
            }
            var frameInputs = SceneResolvedMaterialRuntimeBridge.FrameInputs(
                dynamicValues: frameContext.dynamicValues,
                cursorUV: cursor ?? .zero,
                previousCursorUV: previousCursor ?? cursor ?? .zero,
                pointerIsInside: frameContext.pointer.isInside && cursor != nil,
                previousPointerIsInside:
                    frameContext.pointer.isInside && previousCursor != nil,
                pointerMovement: simd_length(
                    frameContext.pointer.current - frameContext.pointer.previous
                ) * 0.5,
                primaryButtonIsDown: frameContext.pointer.isPrimaryButtonDown,
                layerModelMatrix: layerModelMatrix,
                effectOutputModelViewProjection:
                    directDrawGeometry?.squareModelViewProjection ?? effectProjectionMVP,
                effectUnitModelMatrix: effectUnitModelMatrix,
                terminalReplayModelViewProjection:
                    claim.sourceRoute == .capturedMainTargetTexture && claim.supportsPlacementSpaceTerminalReplay
                    ? outputMVP : compositionGroupRuntime?.rasterModelViewProjection(forLayerID: layer.id, worldMVP: outputMVP),
                effectTextureProjectionMatrixInverse:
                    effectTextureProjectionMatrixInverse,
                effectDrawAlpha: effectDrawAlpha,
                effectDrawColor: effectDrawColor,
                frameTime: Float(frameContext.frameTime),
                time: time,
                audioSpectrum: frameContext.audioSpectrum,
                directDrawGeometry: directDrawGeometry,
                directDrawSourceMaterialKey: claim.frameInputContract.directDrawGeometry?.sourceMaterialKey
            )
            guard let imagePipeline else {
                return invalid("shared-input-unavailable")
            }
            // Lit base capture: only a claimed layer whose launch lighting
            // profile enabled built-in lighting and whose source is a real
            // captured texture gets a lit payload. `sourcePipeline` stays
            // the unlit image pipeline; any resolution failure below keeps
            // `sourceLighting` nil so the executor takes the unlit capture
            // for exactly this layer and frame.
            var sourceLighting: SceneBaseMaterialLitCapturePayload? = nil
            let sourceRouteCapturesTexture: Bool
            switch claim.sourceRoute {
            case .capturedLayerTexture:
                sourceRouteCapturesTexture = true
            case .capturedMainTargetTexture, .transparentDirectDraw:
                sourceRouteCapturesTexture = false
            }
            if let lightingProfile, lightingProfile.lightsFromPuppetAtlas
                || environmentSource != nil && lightingProfile.reflectsFromPuppetGeometry,
               let atlasPlacement, atlasPlacement.geometry.samplingTexture === sourceTexture,
               utilityExecution.memberRootsByLayerID[layerID] == nil,
               !cameraFrame.resolvesPerspective(for: layer), !dependencyRuntime.requiresEffect(for: layerID) {
                frameInputs.puppetAtlasSurface = preparePuppetAtlasSurface(profile: lightingProfile,
                    geometry: atlasPlacement.geometry, model: atlasPlacement.model, camera: cameraFrame,
                    layer: layer, lighting: frameLightSnapshot, dynamicValues: frameContext.dynamicValues,
                    environmentSource: environmentSource)
            } else if drawsLitSurface, sourceRouteCapturesTexture, sourceTexture != nil {
                switch makeLitCapturePayload(
                    profile: lightingProfile,
                    snapshot: frameLightSnapshot,
                    dynamicValues: frameContext.dynamicValues,
                    layerModelMatrix: simd_inverse(cameraFrame.viewProjection(for: layer))
                        * sourceMVP,
                    layerWorldFrame: layerModelMatrix,
                    usesPerspective: cameraFrame.resolvesPerspective(for: layer),
                    cameraFrame: cameraFrame,
                    sceneViewProjection: cameraFrame.viewProjection(for: layer),
                    environmentSource: environmentSource,
                    geometryProduct: imageTextures.geometryProducts[layerID]
                ) {
                case let .payload(value):
                    sourceLighting = value
                case let .miss(reason):

#if DEBUG
SceneBaseMaterialLitCaptureMissLog.record(
                        reason: reason,
                        layerID: layerID
                    )
#endif

                }
            }
            var wholeScreenColor = false
            if let runtime = imageCompositor.resolvedMaterialRuntime {
                let activation = runtime.resolveStageActivations(claim: claim, frameInputs: &frameInputs)
                excludedSlotsByConsumerLayerID[layerID] = activation.excluded
                if isPlainCapture, effectDrawAlpha == 1, effectDrawColor == SIMD3(repeating: 1),
                   let geometry = utilityCaptureGeometry,
                   activation.allInactive || !utilityExecution.adjacentCaptures.isEmpty,
                   geometry.sourceMatchesOutputPixels(rasterOutputMVP: geometry.outputMVP, viewportSize: viewportSize) {
                    if activation.allInactive && layer.utilityLayer?.kind == .project { continue }
                    wholeScreenColor = !activation.allInactive && geometry.sourceProjection == nil
                        && geometry.sourceUV == .identity && frameVisibleLayerIDs.contains(layerID)
                        && invocations.isEmpty && terminalReplayTarget == nil
                }
            }
            if pixelLimit > 0, isPlainCapture || isPlainImage, let pool = offscreenTexturePool {
                preferredExtent = SceneOffscreenResolutionPolicy.preferredWorkingExtent(
                    width: requestedWidth, height: requestedHeight, hardLimit: pool.maxDimension, pixelLimit: pixelLimit)
            }
            sources[layerID] = .init(
                claim: claim, requestedWidth: requestedWidth, requestedHeight: requestedHeight,
                scaledFramebufferBase: scaledFramebufferBase,
                extentPolicy: effectSourceExtentContract.targetPolicy,
                preferredExtent: preferredExtent, wholeScreenColor: wholeScreenColor,
                materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
                materialFunctionInvocations: invocations,
                directDrawOutputModelViewProjection: directDrawOutputModelViewProjection,
                sceneBackgroundResource: sceneBackgroundResource,
                sourceTexture: sourceTexture,
                sourceTextureUse: observesTextureUse ? sourceCandidate?.ordinaryTextureUse : nil,
                sourceUniforms: sourceUniforms,
                sourcePipeline: imagePipeline, framebufferSourceMaterial: framebufferSourceMaterial,
                sourceLighting: sourceLighting, terminalReplayTarget: terminalReplayTarget,
                frameInputs: frameInputs
            )
        }
        guard let preparationSchedule = dependencyRuntime.preparationSchedule(
            sourcePlan: sourcePlan,
            excludingSlotsByConsumerLayerID: excludedSlotsByConsumerLayerID) else {
            return .rejected(reasonCode: "resolved-material-preparation-order-invalid")
        }
        let deferredCompositeLayerIDs = preparationSchedule.scheduledGraphProviderLayerIDs
            .intersection(frameVisibleLayerIDs)
        var preferredPlans: [Int: SceneResolvedMaterialFrameTargetPlan] = [:]
        for layerID in preparationSchedule.preparationLayerIDs {
            guard let source = sources[layerID], let layer = layersByID[layerID] else { continue }
            let claim = source.claim
            let requestedWidth = source.requestedWidth
            let requestedHeight = source.requestedHeight
            let materialFunctionTargetsByEffect = source.materialFunctionTargetsByEffect
            let directDrawOutputModelViewProjection = source.directDrawOutputModelViewProjection
            let directDrawGeometry = source.frameInputs.directDrawGeometry
            guard let offscreenTexturePool else {
                return .rejected(reasonCode: "frame-target-pool-unavailable")
            }
            let usesSharedPair = !deferredCompositeLayerIDs.contains(layerID)
            let framebufferBase = source.scaledFramebufferBase
            let projectBase = framebufferBase?.maximumTargetDimension != nil ? framebufferBase : nil
            let requiredFramebufferBase = projectBase == nil ? framebufferBase : nil
            func allocatePlan(
                width: Int, height: Int, policy: SceneFullFrameExtentPolicy,
                framebufferBase: SceneGraphRenderTargetPlan.ScaledFramebufferBase?
            )
                -> Result<ScenePersistentGraphTargetFramePlan, ScenePersistentGraphTargetPlanningFailure>
            {
                offscreenTexturePool.framePlanResultForPersistentGraphTargets(
                    admittedGraphs: claim.admittedGraphs,
                    materialFunctionTargetsByEffect: materialFunctionTargetsByEffect,
                    pairPlan: claim.pairPlan,
                    extentPolicy: policy,
                    requestedWidth: width,
                    requestedHeight: height,
                    scaledFramebufferBase: framebufferBase,
                    // Later graphs may overwrite shared scratch before this layer's authored draw.
                    usesSharedFullFrameWorkingPair: usesSharedPair,
                    orderingContext: orderingContext,
                    plansMemoIdentity: .init(capabilityToken: claim.token, layerID: claim.layerID)
                )
            }
            let allocation: ScenePersistentGraphTargetFramePlan
            switch allocatePlan(
                width: requestedWidth, height: requestedHeight, policy: source.extentPolicy,
                framebufferBase: requiredFramebufferBase
            ) {
            case let .success(value): allocation = value
            case let .failure(failure):
                graphTargetFallbacks[claim.layerID] =
                    failure.localFallbackReasonCode
                continue
            }
            let consumesExternalPrimaryDependency: Bool
            switch claim.dependencyOwnership {
            case .externalPrimary, .externalAggregate:
                consumesExternalPrimaryDependency = true
            default:
                consumesExternalPrimaryDependency = false
            }
            let frameTargetPlan = SceneResolvedMaterialFrameTargetPlan(
                token: claim.token,
                allocation: allocation,
                consumesExternalPrimaryDependency: consumesExternalPrimaryDependency,
                directDrawOutputModelViewProjection:
                    directDrawOutputModelViewProjection,
                directDrawGeometry: directDrawGeometry
            )
            guard allocation.graphPlan.key.layerID == claim.layerID,
                  byLayerID.updateValue(frameTargetPlan, forKey: claim.layerID) == nil
            else {
                graphTargetFallbacks[claim.layerID] = "frame-target-plan-rejected"
                continue
            }
            if let extent = source.preferredExtent, usesSharedPair,
               !preparationSchedule.previousProviderLayerIDs.contains(layerID),
               claim.sourceRoute == .capturedMainTargetTexture
                ? allocation.graphPlan.historyByteCost == 0
                : source.frameInputs.stageActivationDecisions.values.allSatisfy({
                   if case .active = $0 { return true }
                   return false
               }),
               case let .success(preferred) = allocatePlan(
                   width: extent.x, height: extent.y, policy: .exactInputExtent,
                   framebufferBase: requiredFramebufferBase
               )
            {
                preferredPlans[layerID] = .init(
                    token: claim.token, allocation: preferred,
                    consumesExternalPrimaryDependency: consumesExternalPrimaryDependency,
                    directDrawOutputModelViewProjection: directDrawOutputModelViewProjection,
                    directDrawGeometry: directDrawGeometry
                )
            } else if let projectBase, usesSharedPair, allocation.graphPlan.historyByteCost == 0,
                      case let .success(preferred) = allocatePlan(
                          width: requestedWidth, height: requestedHeight, policy: source.extentPolicy,
                          framebufferBase: projectBase
                      ) {
                preferredPlans[layerID] = .init(
                    token: claim.token, allocation: preferred,
                    consumesExternalPrimaryDependency: consumesExternalPrimaryDependency
                )
            }
            if dependencyRuntime.isStaticModelSourceProvider(layerID),
               dependencyRuntime.requiresGraphOutputCapture(for: layerID) {
                guard let extent = preparedGraphOutputExtent(
                    for: layerID, plans: byLayerID
                ) else { return invalid("model-provider-output-extent-missing") }
                var failureReason: String?
                guard dependencyRuntime.reserveStaticModelGraphOutput(
                    providerLayer: layer,
                    preparedOutputExtent: extent,
                    frameEpoch: textureRegistry.frameEpoch,
                    failureReason: &failureReason
                ) else {
                    guard failureReason == "target-pool-unavailable" else {
                        return invalid(failureReason ?? "model-provider-reservation-invalid")
                    }
                    byLayerID.removeValue(forKey: layerID)
                    graphTargetFallbacks[layerID] = "model-provider-target-unavailable"
                    continue
                }
            }
        }
        if let submissions = imageCompositor.resolvedMaterialRuntime?.submissions,
           !preparationSchedule.previousProviderLayerIDs.isEmpty
               || !dependencyRuntime.previousProviderLayerIDs.isEmpty {
            let previousProviders = preparationSchedule.previousProviderLayerIDs
            let frameEpoch = textureRegistry.frameEpoch
            dependencyRuntime.selectNamedGraphHistory(preparationSchedule,
                completed: submissions.namedGraphHistory(retaining: previousProviders), frameEpoch: frameEpoch)
            for provider in previousProviders {
                guard let extent = preparedGraphOutputExtent(for: provider, plans: byLayerID) else { continue }
                let history = dependencyRuntime.reserveHistoricalGraphOutput(
                    for: provider, sourceExtent: extent, frameEpoch: frameEpoch)
                if history.retiresPrevious {
                    submissions.discardNamedGraphHistory(for: provider)
                }
                if !history.reserved {
                    byLayerID.removeValue(forKey: provider)
                    graphTargetFallbacks[provider] = "named-provider-target-unavailable"
                }
            }
        }
        for (layerID, next) in utilityExecution.adjacentCaptures
            where sources[layerID]?.wholeScreenColor == true && sources[next]?.wholeScreenColor == true {
            byLayerID[layerID]?.nextScreenCapture = next
            preferredPlans[layerID]?.nextScreenCapture = next
        }
        var preparationRequests: [SceneResolvedMaterialRuntimeBridge.FramePreparationRequest] = []
        var pendingGraphLayerIDs = Set(sourcePlan.preparationLayerIDs)
        for layerID in preparationSchedule.preparationLayerIDs {
            pendingGraphLayerIDs.remove(layerID)
            guard var source = sources[layerID], let frameTargetPlan = byLayerID[layerID],
                  let layer = layersByID[layerID] else { continue }
            let claim = source.claim
            var dependencyFailureReason: String?
            guard let dependencies = reserveResolvedMaterialDependencyInputs(
                ownership: claim.dependencyOwnership,
                excludingSlots: excludedSlotsByConsumerLayerID[layerID] ?? [], layer: layer,
                liveLayerIDs: liveLayerIDs, pendingGraphLayerIDs: pendingGraphLayerIDs,
                layersByID: layersByID, plans: byLayerID,
                imageTextures: imageTextures, frameContext: frameContext,
                providerPlacement: dependencyProviderPlacement,
                baseMaterialSelections: &baseMaterialSelections,
                failureReason: &dependencyFailureReason) else {
                return invalid(dependencyFailureReason ?? "dependency-input-invalid")
            }
            source.frameInputs.dependencyEffects = dependencies.effects
            source.frameInputs.dependencyUnavailability = dependencies.unavailable
            preparationRequests.append(.init(
                claim: claim, targetPlan: frameTargetPlan,
                materialFunctionInvocations: source.materialFunctionInvocations,
                sceneBackgroundResource: source.sceneBackgroundResource,
                sourceTexture: source.sourceTexture, sourceTextureUse: source.sourceTextureUse,
                sourceUniforms: source.sourceUniforms,
                sourcePipeline: source.sourcePipeline,
                framebufferSourceMaterial: source.framebufferSourceMaterial,
                sourceLighting: source.sourceLighting,
                terminalReplayTarget: source.terminalReplayTarget,
                terminalReplayBlendMode: layer.colorBlendMode ?? 0,
                terminalReplayIsOptional: layer.contentKind == "image",
                frameInputs: source.frameInputs
            ))
        }
        var mergedFallbacks = sourceCoverageFallbacks
        mergedFallbacks.merge(graphTargetFallbacks) { _, graphReason in
            graphReason
        }
        return .ready(plans: byLayerID, preparationSchedule: preparationSchedule,
            localFallbacks: mergedFallbacks, preferredPlans: preferredPlans,
            preparationRequests: preparationRequests)
    }
}
