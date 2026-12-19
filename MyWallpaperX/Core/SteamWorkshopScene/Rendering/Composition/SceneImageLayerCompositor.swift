import Metal
import simd

nonisolated struct SceneImageLayerCompositor {
    nonisolated enum DrawOutcome: Equatable {
        case normal(consumedDependency: Bool)
        case layerSourcePassthrough
        case geometryEncoded(consumedDependency: Bool)
        case failed

        var encoded: Bool {
            switch self {
            case .normal, .layerSourcePassthrough, .geometryEncoded:
                return true
            case .failed:
                return false
            }
        }

        var consumedDependency: Bool {
            switch self {
            case let .normal(consumedDependency),
                 let .geometryEncoded(consumedDependency):
                return consumedDependency
            case .layerSourcePassthrough, .failed:
                return false
            }
        }
    }

    private let filterMinifiedGeometry: Bool
    private let colorBlendPipelineSlot: ScenePipelineSlot<SceneLayerColorBlendPipeline>
    let resolvedMaterialRuntime: SceneResolvedMaterialRuntimeBridge?

    var renderTargetResidentByteCost: Int {
        colorBlendPipelineSlot.resolvedValue()?.renderTargetResidentByteCost ?? 0
    }

    init?(device: MTLDevice) {
        self.init(pipelineRepository: SceneImageEffectPipelineRepository(device: device))
    }
    init(
        pipelineRepository: SceneImageEffectPipelineRepository,
        filterMinifiedGeometry: Bool = false,
        resolvedMaterialRuntime: SceneResolvedMaterialRuntimeBridge? = nil
    ) {
        self.filterMinifiedGeometry = filterMinifiedGeometry
        self.resolvedMaterialRuntime = resolvedMaterialRuntime
        let device = pipelineRepository.device
        colorBlendPipelineSlot = .init {
            guard let state = pipelineRepository.layerColorBlendState() else {
                return nil
            }
            return SceneLayerColorBlendPipeline(device: device, state: state)
        }
    }

    func prepareSnapshotCapacity(width: Int, height: Int, pixelFormat: MTLPixelFormat,
                                 then prepareRemaining: () -> Bool) -> Bool {
        guard let pipeline = colorBlendPipelineSlot.resolve() else { return false }
        return pipeline.framebufferSnapshot.prepareCapacity(width: width, height: height, pixelFormat: pixelFormat,
                                                then: prepareRemaining)
    }

    @discardableResult
    func draw(
        _ request: SceneImageLayerDrawRequest,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace? = nil,
        executionOrigin: SceneEffectExecutionOrigin = .image
    ) -> Bool {
        drawOutcome(
            request,
            explicitLayerSourcePublication: nil,
            pipeline: pipeline,
            mainPass: mainPass,
            executionTrace: executionTrace,
            executionOrigin: executionOrigin
        ).encoded
    }

    @discardableResult
    func drawOutcome(
        _ request: SceneImageLayerDrawRequest,
        explicitLayerSourcePublication: SceneTextureProviderPublication?,
        resolvedMaterialGraphOutputPublisher: ((
            MTLTexture,
            SceneTextureContent
        ) -> SceneGraphOutputPublicationResult)? = nil,
        compositeOutput: Bool = true,
        // Invariant: the draw-only rescue is passed only when the fallback
        // publisher is nil (see the renderer call site); a non-nil publisher
        // handles the graph-role case by capture, and the two together are
        // not a product combination.
        layerSourceGraphFallbackPublisher: ((MTLTexture) -> Bool)? = nil,
        allowsUnpublishedStaticSourceDraw: Bool = false,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace? = nil,
        executionOrigin: SceneEffectExecutionOrigin = .image
    ) -> DrawOutcome {
        var request = request
#if DEBUG
        if let executionTrace, executionTrace.isCompositionSelected {
            var source = SceneCompositionTextureObservation(request.baseTextureCandidate?.texture ?? request.texture,
                role: "layer-source-selection")
            if let candidate = request.baseTextureCandidate {
                source.candidateIdentity = String(describing: candidate.identity)
                source.candidateGeneration = String(describing: candidate.generation)
                source.purpose = String(describing: candidate.purpose)
                source.content = String(describing: candidate.content)
                source.uv = [candidate.uvTransform.origin.x, candidate.uvTransform.origin.y,
                    candidate.uvTransform.xAxis.x, candidate.uvTransform.xAxis.y,
                    candidate.uvTransform.yAxis.x, candidate.uvTransform.yAxis.y]
                source.sampling = "\(candidate.sampling.filter.rawValue)/\(candidate.sampling.addressMode.rawValue)"
            }
            source.logical = request.layer.imagePath
            executionTrace.recordComposition(.init(kind: "source-selection", layerID: request.layer.id,
                source: source, access: "selected", outcome: "prepared",
                reason: request.baseTextureCandidate == nil ? "candidate-provenance-unavailable" : nil))
        }
#endif
        let usesMaterialSource = request.layer.utilityLayer?.framebufferSource != nil
        if usesMaterialSource {
            guard request.resolvedMaterialFrameTargetPlan != nil,
                  request.terminalMaterialState == nil, request.terminalMVP == nil,
                  request.terminalDepth != nil, request.geometryProduct == nil,
                  (request.layer.colorBlendMode ?? 0) == 0 else { return .failed }
        } else if let state = request.terminalMaterialState {
            let needsDepth = state.requiresDepthAttachment
            guard request.layer.utilityLayer == nil,
                  pipeline.supports(state),
                  needsDepth == (request.terminalDepth != nil),
                  needsDepth == (request.terminalMVP != nil),
                  request.geometryProduct == nil,
                  (request.layer.colorBlendMode ?? 0) == 0 else { return .failed }
            if state.supportsImageNormalDepth {
                guard request.baseTextureCandidate?.content == .color(.resolved(.straightAlpha)),
                      request.layer.effects.isEmpty, request.sourceLighting == nil,
                      !request.requiresSourceCopy, !request.requiresDependencyEffect,
                      request.dependencyEffects.isEmpty,
                      request.resolvedMaterialFrameTargetPlan == nil else { return .failed }
            }
        } else if request.terminalDepth != nil || request.terminalMVP != nil {
            return .failed
        }
        guard request.resolvedMaterialFrameTargetPlan == nil
            || resolvedMaterialRuntime != nil else {
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: request.layer.id,
                origin: executionOrigin,
                operation: "resolved-material-claim",
                outcome: .failed(reasonCode: "resolved-material-runtime-unavailable")
            )
#endif

            return .failed
        }
        let resolvedMaterialRoute = resolvedMaterialClaim(for: request)
        guard !resolvedMaterialRoute.isRejected else { return .failed }
        let resolvedMaterialClaim = resolvedMaterialRoute.execution
        guard !usesMaterialSource || resolvedMaterialClaim != nil else { return .failed }
        guard compositeOutput || resolvedMaterialClaim != nil else { return .failed }
        let hasUnclaimedVisibleEffects = request.layer.effects.contains {
            $0.visible != false
        } && resolvedMaterialClaim == nil
        let passthroughResolution = SceneLayerSourcePassthroughPlan.resolve(
            request: request,
            publication: explicitLayerSourcePublication,
            route: resolvedMaterialRoute,
            allowsStaticSourceGraphPublication:
                layerSourceGraphFallbackPublisher != nil,
            allowsUnpublishedStaticSourceDraw: allowsUnpublishedStaticSourceDraw
        )
        if !usesMaterialSource, case let .success(passthroughPlan) = passthroughResolution {
            if request.blocksStaticLayerSourcePassthrough,
               let layerSourceGraphFallbackPublisher,
               !layerSourceGraphFallbackPublisher(
                   passthroughPlan.source.texture
               ) {
#if DEBUG
                executionTrace?.recordRouteOperation(
                    layerID: request.layer.id,
                    origin: executionOrigin,
                    operation: "degraded-named-provider-source-publication",
                    outcome: .failed(reasonCode: "named-target-capture-failed")
                )
#endif

                return .failed
            }
            let encoded = drawLayerSourcePassthrough(
                passthroughPlan,
                request: request,
                pipeline: pipeline,
                mainPass: mainPass
            )
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: request.layer.id,
                origin: executionOrigin,
                operation: passthroughPlan.degradedFromPublication
                    ? "degraded-static-source-draw-only"
                    : "degraded-layer-source-passthrough",
                outcome: encoded
                    ? .encoded
                    : .failed(reasonCode: "main-pass-encode-failed")
            )
#endif

            if request.blocksStaticLayerSourcePassthrough,
               layerSourceGraphFallbackPublisher != nil {
#if DEBUG
                executionTrace?.recordRouteOperation(
                    layerID: request.layer.id,
                    origin: executionOrigin,
                    operation: "degraded-named-provider-source-publication",
                    outcome: encoded
                        ? .encoded
                        : .failed(reasonCode: "main-pass-encode-failed")
                )
#endif

            }
            if encoded, mainPass.textureUse != nil, request.layer.colorBlendMode ?? 0 == 0,
               request.baseTextureCandidate?.texture === passthroughPlan.source.texture {
                mainPass.recordOrdinaryTextureUse(request.baseTextureCandidate?.ordinaryTextureUse)
            }
            return encoded ? .layerSourcePassthrough : .failed
        }
        guard !hasUnclaimedVisibleEffects else {
            let reasonCode: String
            switch passthroughResolution {
            case .success:
                reasonCode = "unclaimed-visible-effects"
            case let .failure(reason):
                reasonCode = "unclaimed-visible-effects-\(reason.rawValue)"
            }
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: request.layer.id,
                origin: executionOrigin,
                operation: "unclaimed-effect-product-authority",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            return .failed
        }
        let dependencyEffect = request.dependencyEffects.first
        let hasDependencyInput = !request.dependencyEffects.isEmpty
        let graphConsumesExternalPrimary = resolvedMaterialClaim != nil && request
            .resolvedMaterialFrameTargetPlan?
            .consumesExternalPrimaryDependency == true
        // The direct shader consumes one fixed input. Programs consume the
        // complete prepared vector through the shared executor instead.
        guard graphConsumesExternalPrimary || (request.dependencyEffects.count <= 1
            && (dependencyEffect.map {
                ($0.slotIndex == 1
                    && ($0.blendMode == 0 || $0.blendMode == 5))
                    || ($0.slotIndex == 3 && $0.blendMode == 0)
            } ?? true)) else {
            _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                reasonCode: "dependency-input-invalid")
            return .failed
        }
        let layerColorBlendMode = request.layer.colorBlendMode ?? 0
        guard SceneLayerColorBlendRenderer.supports(layerColorBlendMode) else {
            _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                reasonCode: "layer-color-blend-unsupported")
            return .failed
        }
        func colorBlendPipeline() -> SceneLayerColorBlendPipeline? {
            layerColorBlendMode == 0 ? nil : colorBlendPipelineSlot.resolve()
        }
        if resolvedMaterialClaim == nil, let lighting = request.sourceLighting,
           lighting.requiresReflection {
            request.sourceLighting = mainPass.encodeOffscreen { buffer in
                guard let pool = request.offscreenTexturePool,
                      let dimensions = offscreenDimensions(for: request),
                      let target = pool.compositionTarget(width: dimensions.width,
                        height: dimensions.height, commandBuffer: buffer) else {
                    return lighting.hasDirectLighting ? lighting : nil
                }
                mainPass.retainCompositionPin(target.pin)
                return lighting.resolvingEnvironment(for: target.texture, commandBuffer: buffer)
            }
        }
        let routesOffscreen = request.requiresSourceCopy
            || resolvedMaterialClaim != nil
            || layerColorBlendMode > 0
            || request.sourceLighting != nil
        guard !routesOffscreen || request.effectSourceExtent != nil else {
            _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                reasonCode: "layer-effect-source-extent-unavailable")
            return .failed
        }
        guard var directUniforms = sourceFragmentUniforms(
            for: request,
            routesOffscreen: routesOffscreen
        ) else {
            _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                reasonCode: "base-texture-frame-invalid")
            return .failed
        }
        directUniforms.projectSourceCapture(request.sourceCaptureProjection)
        if routesOffscreen,
           let pool = request.offscreenTexturePool {
            var renderedTexture: MTLTexture?
            var graphExecutionTicket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket?
            if let claim = resolvedMaterialClaim {
                guard let resolvedMaterialRuntime else {
                    _ = rejectResolvedMaterialClaim(
                        resolvedMaterialClaim,
                        reasonCode: "resolved-material-runtime-unavailable"
                    )
                    return .failed
                }
                switch executeResolvedMaterialClaim(
                    runtime: resolvedMaterialRuntime,
                    claim: claim,
                    framePlan: request.resolvedMaterialFrameTargetPlan,
                    layerID: request.layer.id,
                    dependencyEffects: request.dependencyEffects,
                    mainPass: mainPass,
                    executionTrace: executionTrace,
                    executionOrigin: executionOrigin
                ) {
                case let .encoded(texture, ticket):
                    (renderedTexture, graphExecutionTicket) = (texture, ticket)
                case .failed:
                    return .failed
                }
            } else {
                guard let dimensions = offscreenDimensions(for: request) else {
                    return .failed
                }
                guard let target = mainPass.encodeOffscreen({ buffer -> SceneOffscreenTexturePool.CompositionTarget? in
                    guard let target = pool.compositionTarget(width: dimensions.width,
                        height: dimensions.height, commandBuffer: buffer) else { return nil }
                    mainPass.retainCompositionPin(target.pin)
                    return target
                }) else { return .failed }
                renderedTexture = mainPass.encodeOffscreen { commandBuffer in
                    let encoded = SceneOffscreenEffectRenderer.captureSource(
                        sourceTexture: request.texture,
                        target: target.texture,
                        sourceUniforms: directUniforms,
                        pipeline: pipeline,
                        commandBuffer: commandBuffer,
                        sourceLighting: request.sourceLighting
                    )
#if DEBUG
                    if let executionTrace, executionTrace.isCompositionSelected {
                        let lighting = encoded ? request.sourceLighting : nil
                        let reflection = lighting?.environmentTexture.map { environment in
                            ["reflectionProjection": lighting?.lights.material.w == 1 ? "screen-tangent" : "world",
                             "environmentExtent": "\(environment.width)x\(environment.height)",
                             "environmentLevels": String(environment.mipmapLevelCount)]
                        }
                        executionTrace.recordComposition(.init(kind: "sourceCapture", layerID: request.layer.id,
                            source: .init(request.texture, role: "ordinary-source"),
                            target: .init(target.texture, role: "ordinary-capture"),
                            outcome: encoded ? "draw-encoded" : "failed", details: reflection))
                    }
#endif
                    return encoded ? target.texture : nil
                }
            }
            // Optional lighting can miss before capture emits any command.
            // Its source has not consumed authored coverage, tint or sprite UV;
            // reuse the ordinary direct uniforms rather than final-composite ones.
            if renderedTexture == nil, request.sourceLighting != nil,
               resolvedMaterialClaim == nil, !request.requiresSourceCopy {
                guard let fallbackUniforms = sourceFragmentUniforms(
                    for: request, routesOffscreen: false
                ) else { return .failed }
                let encoded = SceneImageLayerMainPassRenderer.draw(
                    texture: request.texture, mvp: request.mvp,
                    uniforms: fallbackUniforms,
                    dependencyTexture: dependencyEffect?.texture,
                    layer: request.layer, pipeline: pipeline,
                    colorBlendPipeline: colorBlendPipeline(),
                    distanceFog: request.distanceFog,
                    geometryProduct: request.geometryProduct,
                    terminalDepth: request.terminalDepth,
                    terminalMaterialState: request.terminalMaterialState,
                    terminalMVP: request.terminalMVP, mainPass: mainPass
                )
                guard encoded else { return .failed }
                mainPass.recordOrdinaryTextureUse(request.baseTextureCandidate?.ordinaryTextureUse)
                return request.geometryProduct == nil
                    ? .normal(consumedDependency: hasDependencyInput)
                    : .geometryEncoded(consumedDependency: hasDependencyInput)
            }
            guard let finalTexture = renderedTexture ?? (
                request.requiresSourceCopy
                    || resolvedMaterialClaim != nil
                    ? nil
                    : request.texture
            ) else {
                _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                    reasonCode: "final-offscreen-texture-unavailable")
                return .failed
            }
            var graphOutputPublished = false
            if let ticket = graphExecutionTicket,
               ticket.hasTerminalMaterialReplay {
                let transparentComposition = request.layer.utilityLayer?.kind == .composition
                    && request.layer.utilityLayer?.copyBackground == false
                    && request.layer.utilityLayer?.framebufferSource == nil
                    && request.layer.childLayerIDs.isEmpty
                    && !hasDependencyInput && request.terminalDepth == nil
                guard compositeOutput, request.terminalMaterialState == nil,
                      resolvedMaterialGraphOutputPublisher == nil,
                      (ticket.terminalReadsCurrentAttachment
                        ? (request.layer.contentKind == "solid" && ticket.placementTailEffect != nil
                            && !hasDependencyInput && request.terminalDepth == nil)
                            || (request.layer.utilityLayer?.kind == .composition
                            && request.layer.utilityLayer?.copyBackground == true
                            && request.layer.childLayerIDs.isEmpty && request.requiresSourceCopy
                            && !hasDependencyInput && request.terminalDepth == nil)
                        : transparentComposition || request.layer.contentKind == "solid" || request.layer.contentKind == "text"
                            || (request.layer.contentKind == "image"
                                && request.terminalDepth == nil && request.terminalMVP == nil
                                && request.distanceFog.color.w <= 0.5)),
                      request.geometryProduct == nil,
                      ticket.consumesExternalPrimaryDependency == hasDependencyInput,
                      ticket.terminalReplayBlendMode == (request.layer.colorBlendMode ?? 0),
                      ((request.layer.colorBlendMode ?? 0) == 0
                        || ((transparentComposition || request.layer.contentKind == "solid") && request.layer.colorBlendMode == 31
                            && !hasDependencyInput && request.terminalDepth == nil
                            && request.distanceFog.color.w <= 0.5)),
                      (request.finalCompositeAlpha ?? 1) == 1,
                      (ticket.finalContent == .color(.resolved(.opaque))
                        || ticket.finalContent == .color(.resolved(.premultipliedAlpha))
                        || ticket.finalContent == .color(.resolved(.straightAlpha))) else {
                    resolvedMaterialRuntime?.recordClaimedFailure(
                        reasonCode: "terminal-material-replay-compositor-rejected"
                    )
                    return .failed
                }
                guard consumeResolvedMaterialTerminalReplay(
                    ticket,
                    mainPass: mainPass,
                    layerID: request.layer.id,
                    executionTrace: executionTrace,
                    executionOrigin: executionOrigin
                ) else { return .failed }
                mainPass.recordOrdinaryTextureUse(ticket.sourceTextureUse)
                return .normal(consumedDependency: ticket.consumesExternalPrimaryDependency)
            }
            if let resolvedMaterialGraphOutputPublisher {
                guard let graphExecutionTicket else { return .failed }
                let publicationResult = resolvedMaterialGraphOutputPublisher(
                    finalTexture,
                    graphExecutionTicket.finalContent
                )
                switch publicationResult {
                case .published:
                    graphOutputPublished = true
                case let .unavailable(reasonCode):
                    if !compositeOutput {
                        guard resolveResolvedMaterialPublicationMiss(
                            graphExecutionTicket, texture: finalTexture,
                            reasonCode: reasonCode, layerID: request.layer.id,
                            executionTrace: executionTrace, executionOrigin: executionOrigin
                        ) else { return .failed }
                        return .normal(consumedDependency:
                            graphExecutionTicket.consumesExternalPrimaryDependency)
                    }
                    // Color providers still own a visible authored-order
                    // output.  Preserve that main-compositor result; the
                    // absent named target makes only its dependent consumer
                    // take the ordinary local-miss path.
                    guard graphExecutionTicket.finalContent != .data else {
#if DEBUG
                        executionTrace?.recordRouteOperation(layerID: request.layer.id,
                            origin: executionOrigin, operation: "named-provider-publication",
                            outcome: .failed(reasonCode: reasonCode))
#endif
                        _ = consumeResolvedMaterialNamedPublication(
                            graphExecutionTicket,
                            texture: finalTexture,
                            published: false,
                            layerID: request.layer.id,
                            executionTrace: executionTrace,
                            executionOrigin: executionOrigin
                        )
                        return .failed
                    }
                    guard resolveResolvedMaterialPublicationMiss(
                        graphExecutionTicket, texture: finalTexture,
                        reasonCode: reasonCode, preservesVisibleComposite: true,
                        layerID: request.layer.id, executionTrace: executionTrace,
                        executionOrigin: executionOrigin
                    ) else { return .failed }
                case let .invalid(reasonCode):
#if DEBUG
                    executionTrace?.recordRouteOperation(
                        layerID: request.layer.id,
                        origin: executionOrigin,
                        operation: "named-provider-publication",
                        outcome: .failed(reasonCode: reasonCode)
                    )
#endif

                    _ = consumeResolvedMaterialNamedPublication(
                        graphExecutionTicket,
                        texture: finalTexture,
                        published: false,
                        layerID: request.layer.id,
                        executionTrace: executionTrace,
                        executionOrigin: executionOrigin
                    )
                    return .failed
                }
            }
            if let graphExecutionTicket,
               !compositeOutput || graphExecutionTicket.finalContent == .data {
                // Hidden outputs and typed data terminate at their named
                // publication without entering the color compositor.
                guard resolvedMaterialGraphOutputPublisher != nil,
                      graphOutputPublished,
                      consumeResolvedMaterialNamedPublication(
                          graphExecutionTicket,
                          texture: finalTexture,
                          published: true,
                          layerID: request.layer.id,
                          executionTrace: executionTrace,
                          executionOrigin: executionOrigin
                      ) else {
                    return .failed
                }
                return .normal(
                    consumedDependency:
                        graphExecutionTicket.consumesExternalPrimaryDependency
                )
            }
            if let next = request.resolvedMaterialFrameTargetPlan?.nextScreenCapture,
               let ticket = graphExecutionTicket, ticket.finalContent == .color(.resolved(.opaque)),
               let runtime = resolvedMaterialRuntime,
               runtime.submissions.forwardScreenColor(ticket, texture: finalTexture, main: mainPass.colorTarget, to: next) {
                guard case .consumed = runtime.markOutputReady(ticket, texture: finalTexture) else { return .failed }
                return .normal(consumedDependency: false)
            }
            return compositeOffscreenOutput(
                request, texture: finalTexture, ticket: graphExecutionTicket,
                hasDependencyInput: hasDependencyInput,
                colorBlendPipeline: colorBlendPipeline(), pipeline: pipeline, mainPass: mainPass,
                executionTrace: executionTrace, executionOrigin: executionOrigin
            )
        }
        if request.requiresSourceCopy
            || resolvedMaterialClaim != nil
            || (routesOffscreen && hasDependencyInput) {
            _ = rejectResolvedMaterialClaim(resolvedMaterialClaim,
                reasonCode: "offscreen-pool-unavailable")
            return .failed
        }
        // A prepared source can reach the terminal draw without another
        // offscreen pass. Its final visibility must match the graph path;
        // it is independent of the source's own alpha/color preparation.
        var finalDirectUniforms = directUniforms
        finalDirectUniforms.alpha *= request.finalCompositeAlpha ?? 1
        let rendered = SceneImageLayerMainPassRenderer.draw(
            texture: request.texture,
            mvp: request.mvp,
            uniforms: finalDirectUniforms,
            dependencyTexture: dependencyEffect?.texture,
            puppetReflection: request.puppetReflection,
            layer: request.layer,
            pipeline: pipeline,
            colorBlendPipeline: colorBlendPipeline(),
            distanceFog: request.distanceFog,
            geometryProduct: request.geometryProduct,
            terminalDepth: request.terminalDepth,
            terminalMaterialState: request.terminalMaterialState,
            terminalMVP: request.terminalMVP,
            mainPass: mainPass
        )
        guard rendered else { return .failed }
        if mainPass.textureUse != nil {
            mainPass.recordOrdinaryTextureUse(request.baseTextureCandidate?.ordinaryTextureUse)
        }
        return request.geometryProduct == nil
            ? .normal(consumedDependency: hasDependencyInput)
            : .geometryEncoded(consumedDependency: hasDependencyInput)
    }

    private func drawLayerSourcePassthrough(
        _ plan: SceneLayerSourcePassthroughPlan,
        request: SceneImageLayerDrawRequest,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder
    ) -> Bool {
        let blendMode = request.layer.colorBlendMode ?? 0
        guard SceneLayerColorBlendRenderer.supports(blendMode) else {
            return false
        }
        let routesOffscreen = blendMode > 0
        let sourceUniforms = sourceFragmentUniforms(
            values: request.uniforms,
            layer: request.layer,
            sourceSample: SceneBaseImageTextureSample(
                textureFrame: plan.source.uvTransform,
                sampling: plan.source.sampling,
                representation: plan.source.content == .color(.resolved(.straightAlpha))
                    ? .straightAlpha : .premultipliedAlpha
            ),
            routesOffscreen: routesOffscreen,
            dependencyBlendMode: nil,
            sourceMaterialAlpha: request.sourceMaterialAlpha,
            sourceMaterialColor: request.sourceMaterialColor
        )

        if !routesOffscreen {
            return SceneImageLayerMainPassRenderer.draw(
                texture: plan.source.texture,
                mvp: plan.modelViewProjection,
                uniforms: sourceUniforms,
                dependencyTexture: nil,
                layer: request.layer,
                pipeline: pipeline,
                colorBlendPipeline: nil,
                distanceFog: request.distanceFog,
                terminalDepth: request.terminalDepth,
                terminalMaterialState: request.terminalMaterialState,
                terminalMVP: request.terminalMVP,
                mainPass: mainPass
            )
        }

        guard let colorBlendPipeline = colorBlendPipelineSlot.resolve(),
              let pool = request.offscreenTexturePool,
              let dimensions = offscreenDimensions(for: request),
              let target = mainPass.encodeOffscreen({ buffer -> SceneOffscreenTexturePool.CompositionTarget? in
                  guard let target = pool.compositionTarget(width: dimensions.width,
                      height: dimensions.height, commandBuffer: buffer) else { return nil }
                  mainPass.retainCompositionPin(target.pin)
                  return target
              }),
              let styledSource = mainPass.encodeOffscreen({ commandBuffer in
                  SceneOffscreenEffectRenderer.captureSource(
                      sourceTexture: plan.source.texture,
                      target: target.texture,
                      sourceUniforms: sourceUniforms,
                      pipeline: pipeline,
                      commandBuffer: commandBuffer
                  ) ? target.texture : nil
              }) else { return false }

        let finalUniforms = makeFragmentUniforms(
            values: SceneImageLayerUniformValues(
                time: request.uniforms.time,
                alpha: 1,
                cursorUV: request.uniforms.cursorUV
            ),
            textureFrame: .identity,
            tint: SIMD3(repeating: 1),
            dependencyBlendMode: nil
        )
        return SceneImageLayerMainPassRenderer.draw(
            texture: styledSource,
            mvp: plan.modelViewProjection,
            uniforms: finalUniforms,
            dependencyTexture: nil,
            layer: request.layer,
            pipeline: pipeline,
            colorBlendPipeline: colorBlendPipeline,
            distanceFog: request.distanceFog,
            terminalDepth: request.terminalDepth,
            terminalMaterialState: request.terminalMaterialState,
            terminalMVP: request.terminalMVP,
            mainPass: mainPass
        )
    }

    func executeResolvedMaterialClaim(
        runtime: SceneResolvedMaterialRuntimeBridge,
        claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution,
        framePlan: SceneResolvedMaterialFrameTargetPlan?,
        layerID: Int,
        dependencyEffects: [SceneDependencyEffectInput] = [],
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> SceneResolvedMaterialGraphComposition.Result {
        SceneResolvedMaterialGraphComposition.executeClaimed(
            runtime: runtime,
            claim: claim,
            framePlan: framePlan,
            layerID: layerID,
            dependencyEffects: dependencyEffects,
            mainPass: mainPass,
            executionTrace: executionTrace,
            executionOrigin: executionOrigin
        )
    }

    func compositeOffscreenOutput(
        _ request: SceneImageLayerDrawRequest,
        texture: MTLTexture,
        ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket?,
        hasDependencyInput: Bool,
        colorBlendPipeline: SceneLayerColorBlendPipeline?,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> DrawOutcome {
        let finalValues = SceneImageLayerUniformValues(
            time: request.uniforms.time,
            alpha: request.finalCompositeAlpha ?? 1,
            cursorUV: request.uniforms.cursorUV
        )
        let dependencyConsumed = ticket?
            .consumesExternalPrimaryDependency == true
        let finalRepresentation: SceneShaderColorRepresentation
        if let ticket {
            guard case let .color(.resolved(representation)) =
                ticket.finalContent,
                representation != .independentAlphaSignal else {
                return .failed
            }
            finalRepresentation = representation
        } else {
            finalRepresentation = .premultipliedAlpha
        }
        var finalUniforms = makeFragmentUniforms(
            values: finalValues,
            textureFrame: .identity,
            tint: SIMD3(repeating: 1),
            dependencyBlendMode: dependencyConsumed
                ? nil
                : request.dependencyEffects.first?.blendMode,
            sourceRepresentation: finalRepresentation
        )
        if filterMinifiedGeometry, request.geometryProduct != nil, ticket != nil,
           request.layer.contentKind == "image", (request.layer.colorBlendMode ?? 0) == 0,
           !hasDependencyInput, texture.mipmapLevelCount == 1,
           let candidate = request.baseTextureCandidate, !candidate.isSpriteSheet,
           request.effectiveSourceSampling(for: candidate.sampling).filter == .linear {
            finalUniforms.sourceSampling.x = 4
        }
        let finalDependencyTexture = dependencyConsumed
            ? nil : request.dependencyEffects.first?.texture
        let composited = SceneImageLayerMainPassRenderer.draw(
            texture: texture,
            mvp: request.mvp,
            uniforms: finalUniforms,
            dependencyTexture: finalDependencyTexture,
            layer: request.layer,
            pipeline: pipeline,
            colorBlendPipeline: colorBlendPipeline,
            distanceFog: request.distanceFog,
            geometryProduct: request.geometryProduct,
            terminalDepth: request.terminalDepth,
            terminalMaterialState: request.terminalMaterialState,
            terminalMVP: request.terminalMVP,
            mainPass: mainPass
        )
        if let ticket {
            guard consumeResolvedMaterialComposite(
                ticket,
                texture: texture,
                consumed: composited,
                layerID: request.layer.id,
                executionTrace: executionTrace,
                executionOrigin: executionOrigin
            ) else { return .failed }
        }
        guard composited else { return .failed }
        if let ticket {
            mainPass.recordOrdinaryTextureUse(ticket.sourceTextureUse)
        } else {
            mainPass.recordOrdinaryTextureUse(request.baseTextureCandidate?.ordinaryTextureUse)
        }
        return request.geometryProduct == nil
            ? .normal(consumedDependency: hasDependencyInput)
            : .geometryEncoded(consumedDependency: hasDependencyInput)
    }

    func drawPreparedOutput(
        _ request: SceneImageLayerDrawRequest,
        ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        pipeline: SceneImageLayerPipeline,
        mainPass: SceneMainPassEncoder,
        executionTrace: SceneEffectExecutionFrameTrace?,
        executionOrigin: SceneEffectExecutionOrigin
    ) -> DrawOutcome {
        let mode = request.layer.colorBlendMode ?? 0
        guard SceneLayerColorBlendRenderer.supports(mode) else {
            resolvedMaterialRuntime?.recordClaimedFailure(reasonCode: "layer-color-blend-unsupported")
            return .failed
        }
        let colorBlendPipeline = mode == 0 ? nil : colorBlendPipelineSlot.resolve()
        guard mode == 0 || colorBlendPipeline != nil else {
            resolvedMaterialRuntime?.recordClaimedFailure(reasonCode: "layer-color-blend-pipeline-unavailable")
            return .failed
        }
        return compositeOffscreenOutput(request, texture: request.texture, ticket: ticket,
            hasDependencyInput: ticket.consumesExternalPrimaryDependency,
            colorBlendPipeline: colorBlendPipeline, pipeline: pipeline, mainPass: mainPass,
            executionTrace: executionTrace, executionOrigin: executionOrigin)
    }
}
