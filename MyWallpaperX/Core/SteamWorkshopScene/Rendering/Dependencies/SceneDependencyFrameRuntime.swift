import CoreGraphics
import Metal
import simd

nonisolated enum SceneResolvedMaterialDependencyInputResolution {
    case ready(SceneDependencyEffectInput)
    case unavailable(reasonCode: String)
    case invalid(reasonCode: String)
}

nonisolated enum SceneResolvedMaterialAggregateInputResolution {
    case ready([SceneDependencyEffectInput])
    case invalid(reasonCode: String)
}

nonisolated enum SceneGraphOutputPublicationResult: Equatable {
    case published
    /// The prepared identity is still current, but the color product could
    /// not be encoded or published on this frame. Only color providers may
    /// localize this ordinary visual miss.
    case unavailable(reasonCode: String)
    /// Reservation, epoch, resource or registry identity no longer matches
    /// the prepared provider contract. Callers must fail closed.
    case invalid(reasonCode: String)
}

nonisolated final class SceneDependencyFrameRuntime {
    nonisolated enum GraphOutputPublicationRole {
        /// The authored visible layer publishes before its normal main-pass
        /// composite consumes the same graph execution ticket.
        case visibleMainLoop
        /// A hidden provider prepass publishes as its terminal output.
        case namedProviderPrepass
    }

    nonisolated struct EffectTargetReservation {
        nonisolated enum Kind: Hashable {
            case image
            case geometry
            case resolvedMaterial
            case solidLayer

            init(_ bindingKind: SceneDependencyRenderPlan.Binding.Kind) {
                switch bindingKind {
                case .imageLayerBlend, .visibleImageGraphOutput:
                    self = .image
                case .geometryLayer:
                    self = .geometry
                case .resolvedMaterial:
                    self = .resolvedMaterial
                case .solidLayer:
                    self = .solidLayer
                }
            }
        }

        let providerLayerID: Int
        /// Provider-target shape. Consumer route kinds remain on each binding;
        /// both image binding forms publish the same provider-owned texture.
        let kind: Kind
        let texture: MTLTexture
        let width: Int
        let height: Int
        /// Exact graph/source texture extent before a GeometryProduct
        /// rasterizes it into the provider-local publication target.
        let sourceWidth: Int
        let sourceHeight: Int
        let geometryResourceGeneration: UInt64?
        let geometrySamplingTexture: MTLTexture?
        let frameEpoch: UInt64
    }

    let plan: SceneDependencyRenderPlan
    let targetPool: SceneNamedRenderTargetPool
    /// Launch-invariant reverse indexes over the plan's consumer-keyed
    /// binding maps. Provider-keyed capture and publication queries would otherwise rescan every binding map on each call; the
    /// plan is immutable after construction, so these are built once here.
    let providerBindingsByLayerID: [Int: [SceneDependencyRenderPlan.Binding]]
    let nonStaticModelProviderLayerIDs: Set<Int>
    let staticModelProviderLayerIDs: Set<Int>
    private let baseMaterialProviderLayerIDs: Set<Int>
    let staticModelConsumerLayerIDsByProviderLayerID: [Int: Set<Int>]
    private let captureTelemetry = SceneGPUCompletionTelemetry(phase: "named-target-capture")
    private let namedGraphOutputPublicationTelemetry = SceneGPUCompletionTelemetry(
        phase: "named-graph-output-publication"
    )
    private let visibleGraphOutputPublicationTelemetry = SceneGPUCompletionTelemetry(
        phase: "visible-graph-output-publication"
    )
    let bindingTelemetry = SceneGPUCompletionTelemetry(phase: "named-target-binding")
    private var reservationFrameEpoch: UInt64?
    var demandedGraphOutputProviderLayerIDs: Set<Int> = []
    var reservationsByProviderLayerID: [Int: EffectTargetReservation] = [:]
    var previousProviderLayerIDs: Set<Int> = []
    var previousProvidersByConsumerLayerID: [Int: Set<Int>] = [:]
    var previousNamedGraphOutputs: [Int: SceneNamedGraphOutput] = [:]
    nonisolated private struct PreparationMemo {
        let authoredLayerIDs: [Int]
        let availableExecutionLayerIDs: Set<Int>
        let visibleRootLayerIDs: Set<Int>
        let activeStaticModelConsumerLayerIDs: Set<Int>
        let replacedBaseMaterialNamedConsumers: Set<Int>
        let topologyRevision: UInt64
        let sourcePlan: SceneDependencyRenderPlan.SourcePreparationPlan?
        var excludedSlots: [Int: Set<SceneEffectPassSlot>]?
        var schedule: SceneDependencyRenderPlan.PreparationSchedule?
    }
    private var preparationMemo: PreparationMemo?
    /// Defensive same-frame publication identity. The claim/ticket bridge
    /// executes one graph per layer per frame, so a repeated
    /// `publishGraphOutputIfRequired` for the same layer is either the same
    /// ticket re-requested (reuse the completed publication, skip the second
    /// full-texture blit) or identity drift (fail closed). The map is scoped
    /// to the current frame epoch and is cleared with reservations.
    private var publishedGraphOutputSourcesByLayerID: [Int: MTLTexture] = [:]
#if DEBUG
    private var debugCaptureFault = SceneDependencyCaptureFault()
    var debugPreparedOutputInstallFailureRecorded = false
    private var reportedNamedTargetRequests: Set<Int>?
#endif
    var renderTargetResidentByteCost: Int { targetPool.residentByteCost }

    init(
        descriptor: SceneRenderDescriptor,
        visibleLayerIDs: Set<Int>,
        executableUtilityConsumerLayerIDs: Set<Int>,
        verifiedXRayStageKeys: Set<SceneAuthoredEffectRenderPlan.EffectKey> = [],
        admittedResolvedMaterialReferences: Set<SceneDependencyRenderPlan.Reference> = [],
        preparedNamedInputBindingsByConsumerLayerID:
            [Int: [SceneDependencyRenderPlan.Binding]] = [:],
        baseMaterialNamedSources: [Int: SceneNamedTextureReference] = [:],
        device: MTLDevice
    ) {
        self.plan = SceneDependencyRenderPlan(
            descriptor: descriptor,
            visibleLayerIDs: visibleLayerIDs,
            executableUtilityConsumerLayerIDs: executableUtilityConsumerLayerIDs,
            verifiedXRayStageKeys: verifiedXRayStageKeys,
            admittedResolvedMaterialReferences:
                admittedResolvedMaterialReferences,
            preparedNamedInputBindingsByConsumerLayerID:
                preparedNamedInputBindingsByConsumerLayerID,
            baseMaterialNamedSources: baseMaterialNamedSources
        )
        self.targetPool = SceneNamedRenderTargetPool(
            device: device, pixelFormat: descriptor.colorTargetFormat.metalPixelFormat
        )
        var providerBindings: [Int: [SceneDependencyRenderPlan.Binding]] = [:]
        var nonStaticModelProviders = Set<Int>()
        func admit(_ binding: SceneDependencyRenderPlan.Binding) {
            providerBindings[binding.providerLayerID, default: []]
                .append(binding)
            nonStaticModelProviders.insert(binding.providerLayerID)
        }
        for binding in self.plan.bindingsByConsumerLayerID.values {
            admit(binding)
        }
        for aggregate in self.plan.multiProviderAggregatesByConsumerLayerID
            .values {
            for binding in aggregate.bindings {
                admit(binding)
            }
        }
        var staticModelProviders = Set<Int>()
        var staticModelConsumersByProvider: [Int: Set<Int>] = [:]
        for binding in self.plan.staticModelBindingsByConsumerLayerID.values {
            staticModelProviders.insert(binding.providerLayerID)
            staticModelConsumersByProvider[binding.providerLayerID, default: []]
                .insert(binding.consumerLayerID)
        }
        providerBindingsByLayerID = providerBindings
        nonStaticModelProviderLayerIDs = nonStaticModelProviders
        staticModelProviderLayerIDs = staticModelProviders
        baseMaterialProviderLayerIDs = Set(self.plan.baseMaterialNamedSources.values.map(\.providerLayerID))
        staticModelConsumerLayerIDsByProviderLayerID = staticModelConsumersByProvider
    }

    func requiresEffect(for consumerLayerID: Int) -> Bool {
        plan.requiredEffectConsumerLayerIDs.contains(consumerLayerID)
    }

    func requiresCapture(for providerLayerID: Int) -> Bool {
        plan.requiredProviderLayerIDs.contains(providerLayerID)
    }

    func requiresGraphOutputCapture(for providerLayerID: Int) -> Bool {
        plan.requiredGraphOutputProviderLayerIDs.contains(providerLayerID)
    }

    func requiresDemandedGraphOutputCapture(for providerLayerID: Int) -> Bool {
        demandedGraphOutputProviderLayerIDs.contains(providerLayerID)
    }

    func sourcePreparationPlan(
        authoredLayerIDs: [Int], availableExecutionLayerIDs: Set<Int>,
        visibleRootLayerIDs: Set<Int>,
        directConsumers: (activeModels: Set<Int>, replacedBaseMaterials: Set<Int>),
        topologyRevision: UInt64,
        sourceAfterLayerIDByLayerID: () -> (points: [Int: Int], previousEligible: Set<Int>, enclosed: Set<Int>)
    ) -> SceneDependencyRenderPlan.SourcePreparationPlan? {
        if let memo = preparationMemo,
           memo.authoredLayerIDs == authoredLayerIDs,
           memo.availableExecutionLayerIDs == availableExecutionLayerIDs,
           memo.visibleRootLayerIDs == visibleRootLayerIDs,
           memo.activeStaticModelConsumerLayerIDs == directConsumers.activeModels,
           memo.replacedBaseMaterialNamedConsumers == directConsumers.replacedBaseMaterials,
           memo.topologyRevision == topologyRevision { return memo.sourcePlan }
        let sources = sourceAfterLayerIDByLayerID()
        let plan = plan.sourcePreparationPlan(authoredLayerIDs: authoredLayerIDs,
            availableExecutionLayerIDs: availableExecutionLayerIDs,
            visibleRootLayerIDs: visibleRootLayerIDs,
            activeStaticModelConsumerLayerIDs: directConsumers.activeModels,
            replacedBaseMaterialNamedConsumers: directConsumers.replacedBaseMaterials,
            sourceAfterLayerIDByLayerID: sources.points,
            previousEligibleProviderLayerIDs: sources.previousEligible,
            previousIneligibleConsumerLayerIDs: sources.enclosed)
        preparationMemo = .init(authoredLayerIDs: authoredLayerIDs,
            availableExecutionLayerIDs: availableExecutionLayerIDs,
            visibleRootLayerIDs: visibleRootLayerIDs,
            activeStaticModelConsumerLayerIDs: directConsumers.activeModels,
            replacedBaseMaterialNamedConsumers: directConsumers.replacedBaseMaterials,
            topologyRevision: topologyRevision, sourcePlan: plan)
        return plan
    }

    func preparationSchedule(
        sourcePlan: SceneDependencyRenderPlan.SourcePreparationPlan,
        excludingSlotsByConsumerLayerID slots: [Int: Set<SceneEffectPassSlot>]
    ) -> SceneDependencyRenderPlan.PreparationSchedule? {
        let memo = preparationMemo
        if let memo, memo.sourcePlan === sourcePlan, memo.excludedSlots == slots {
            return memo.schedule
        }
        let schedule = sourcePlan.preparationSchedule(excludingSlotsByConsumerLayerID: slots)
        if var memo, memo.sourcePlan === sourcePlan {
            memo.excludedSlots = slots
            memo.schedule = schedule
            preparationMemo = memo
        }
#if DEBUG
        let requests = schedule.observedNamedTargetRequests
        let newRequests = requests.subtracting(reportedNamedTargetRequests ?? [])
        if reportedNamedTargetRequests == nil || !newRequests.isEmpty {
            reportedNamedTargetRequests = (reportedNamedTargetRequests ?? []).union(newRequests)
            NSLog("MWX DEBUG SCENE: phase=named-target-demand schema=1 layers=%@",
                  newRequests.sorted().map(String.init).joined(separator: ","))
        }
#endif
        return schedule
    }

    func blocksStaticLayerSourcePassthrough(for layerID: Int) -> Bool {
        plan.blocksStaticLayerSourcePassthrough(for: layerID)
    }

    nonisolated private enum CaptureTarget {
        case target(MTLTexture, SceneDependencyRenderPlan.Binding.Kind?)
        case finished(SceneGraphOutputPublicationResult)
    }

    /// Capacity is not publication. Normal providers can read the main target,
    /// so their original capture remains at its authored position.
    func prepareCaptureCapacity(
        layer: SceneRenderDescriptor.Layer, sourceTexture: MTLTexture?,
        sourceCandidate: SceneTextureCandidate?, spriteFrame: SceneBaseImageTextureSample? = nil,
        layerMVP: simd_float4x4,
        viewportSize: CGSize, textureRegistry: SceneFrameTextureRegistry
    ) -> Bool {
        switch captureTarget(layer: layer, sourceTexture: sourceTexture,
            sourceCandidate: sourceCandidate, spriteFrame: spriteFrame, layerMVP: layerMVP,
            viewportSize: viewportSize, textureRegistry: textureRegistry) {
        case .target, .finished(.published): return true
        case .finished: return false
        }
    }

    private func captureTarget(
        layer: SceneRenderDescriptor.Layer, sourceTexture: MTLTexture?,
        sourceCandidate: SceneTextureCandidate?, spriteFrame: SceneBaseImageTextureSample?,
        layerMVP: simd_float4x4,
        viewportSize: CGSize, textureRegistry: SceneFrameTextureRegistry
    ) -> CaptureTarget {
        let frameEpoch = textureRegistry.frameEpoch
        synchronizeReservations(to: frameEpoch)
        let reference = SceneNamedTextureReference(
            providerLayerID: layer.id,
            variant: .primary
        )
        let reservation = reservationsByProviderLayerID[layer.id]
        if reservation == nil,
           textureRegistry.completeNamedLayerTargetResource(
               reference: reference,
               frameEpoch: frameEpoch
           ) != nil {
            return .finished(.published)
        }
        let providerBindings = providerBindingsByLayerID[layer.id] ?? []
        let hasStaticModelBinding = staticModelProviderLayerIDs.contains(layer.id)
        let kind: SceneDependencyRenderPlan.Binding.Kind?
        if hasStaticModelBinding && baseMaterialProviderLayerIDs.contains(layer.id)
            && providerBindings.isEmpty {
            // A provider shared with a static model uses the model's prepared
            // source publication; the base slot only consumes that target.
            kind = nil
        } else {
            kind = providerBindings.first?.kind ?? (baseMaterialProviderLayerIDs.contains(layer.id)
                ? (layer.contentKind == "solid" ? .solidLayer : .imageLayerBlend) : nil)
        }
        guard kind != nil || hasStaticModelBinding else {
            return .finished(.invalid(reasonCode: "named-provider-binding-missing"))
        }
        guard (kind != nil) != hasStaticModelBinding else {
            // Mixed image and static-model consumers are not a proven capture
            // shape. Keep the previous local radius instead of stopping the
            // frame; the consumer side still localizes its missing
            // publication.
            return .finished(.unavailable(
                reasonCode: "named-provider-binding-shape-unsupported"
            ))
        }
        var captureFailureReason: String?
        let extent = captureExtentForProvider(layer: layer, kind: kind, reservation: reservation,
            frameEpoch: frameEpoch, sourceTexture: sourceTexture, sourceCandidate: sourceCandidate,
            spriteFrame: spriteFrame, layerMVP: layerMVP, viewportSize: viewportSize,
            failureReason: &captureFailureReason)
        guard let extent else {
            // A reservation is this frame's identity proof for the provider.
            // Once it exists, failing to reconstruct the same extent is
            // identity drift and must fail closed; otherwise the source is
            // simply not ready and the ordinary local miss still applies.
            return .finished(reservation == nil
                ? .unavailable(
                    reasonCode: captureFailureReason
                        ?? "named-provider-source-unavailable"
                )
                : .invalid(
                    reasonCode: captureFailureReason
                        ?? "named-provider-capture-identity-invalid"
                ))
        }
        let providerTargetKind = kind.map(EffectTargetReservation.Kind.init)
            ?? (layer.contentKind == "solid" ? .solidLayer : .image)
        guard providerBindings.allSatisfy({ .init($0.kind) == providerTargetKind }) else {
            return .finished(.invalid(reasonCode: "named-provider-binding-kind-invalid"))
        }
        let target: MTLTexture
        if let reservation {
            guard reservation.frameEpoch == frameEpoch,
                  reservation.providerLayerID == layer.id,
                  reservation.kind == providerTargetKind,
                  reservation.width == extent.width,
                  reservation.height == extent.height,
                  reservation.texture.width == extent.width,
                  reservation.texture.height == extent.height else {
                return .finished(.invalid(reasonCode: "named-provider-reservation-invalid"))
            }
            if let publishedResource = textureRegistry
                .completeNamedLayerTargetResource(
                    reference: reference,
                    frameEpoch: frameEpoch
                ) {
                guard publishedResource.publication.texture === reservation.texture else {
                    return .finished(.invalid(reasonCode: "named-provider-publication-identity-invalid"))
                }
                return .finished(.published)
            }
            target = reservation.texture
        } else {
            guard let pooledTarget = targetPool.texture(
                      for: layer.id,
                      width: extent.width,
                      height: extent.height
                  ) else {
                return .finished(.unavailable(reasonCode: "named-provider-target-unavailable"))
            }
            target = pooledTarget
        }

        return .target(target, kind)
    }

    /// Raw image capture preserves straight alpha; other color inputs use
    /// the capture target's associated representation. Reservation and encode
    /// must describe the same publication before any consumer is prepared.
    static func rawImageCaptureContent(_ content: SceneTextureContent?) -> SceneTextureContent {
        content == .color(.resolved(.straightAlpha))
            ? .color(.resolved(.straightAlpha)) : .color(.resolved(.premultipliedAlpha))
    }

    @discardableResult
    func captureProviderIfRequired(
        layer: SceneRenderDescriptor.Layer,
        sourceTexture: MTLTexture?,
        sourceCandidate: SceneTextureCandidate?,
        spriteFrame: SceneBaseImageTextureSample? = nil,
        usesAuthoredLayerColor: Bool = true,
        providerAlpha: Float? = nil,
        providerColor: SIMD3<Float>? = nil,
        layerMVP: simd_float4x4,
        viewportSize: CGSize,
        pipeline: SceneImageLayerPipeline,
        textureRegistry: SceneFrameTextureRegistry,
        mainPass: SceneMainPassEncoder,
        geometryProduct: SceneGeometryProduct? = nil,
        permitsGraphOutputSourceFallback: Bool = false
    ) -> SceneGraphOutputPublicationResult? {
        guard plan.requiredProviderLayerIDs.contains(layer.id) else { return nil }
        guard layer.utilityLayer?.kind != .fullscreen,
              permitsGraphOutputSourceFallback
                || !plan.requiredGraphOutputProviderLayerIDs.contains(layer.id) else {
            // A graph-output provider publishes through the graph route, not
            // through this raw capture entry point. That is an ordinary
            // route-not-applicable miss: the caller keeps its previous
            // current and the consumer side localizes a missing publication.
            return .unavailable(
                reasonCode: "graph-provider-raw-capture-unavailable"
            )
        }
#if DEBUG
        if debugCaptureFault.shouldDropCapture(
            for: layer.id,
            orderedProviderLayerIDs: plan.requiredProviderLayerIDs.sorted()
        ) {
            captureTelemetry.recordFailure(layerID: layer.id)
            NSLog(
                "MWX DEBUG SCENE: phase=named-provider-capture-fault state=dropped provider=%d reason=debug-evidence-injected-capture-failure",
                layer.id
            )
            return .unavailable(reasonCode: "named-provider-capture-unavailable")
        }
#endif
        let target: MTLTexture
        let kind: SceneDependencyRenderPlan.Binding.Kind?
        switch captureTarget(layer: layer, sourceTexture: sourceTexture,
            sourceCandidate: sourceCandidate, spriteFrame: spriteFrame, layerMVP: layerMVP,
            viewportSize: viewportSize, textureRegistry: textureRegistry) {
        case let .target(texture, captureKind): (target, kind) = (texture, captureKind)
        case let .finished(result):
            if result != .published { captureTelemetry.recordFailure(layerID: layer.id) }
            return result
        }
        let frameEpoch = textureRegistry.frameEpoch
        let reference = SceneNamedTextureReference(providerLayerID: layer.id, variant: .primary)
        let encoded: Bool
        var capturedContent: SceneTextureContent = .color(.resolved(.premultipliedAlpha))
        switch kind {
        case .imageLayerBlend, .visibleImageGraphOutput:
            guard let sourceTexture else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .unavailable(reasonCode: "image-provider-source-unavailable")
            }
            let sample: SceneBaseImageTextureSample
            if let sourceCandidate {
                guard sourceCandidate.texture === sourceTexture else {
                    captureTelemetry.recordFailure(layerID: layer.id)
                    return .invalid(reasonCode: "image-provider-source-identity-invalid")
                }
                guard Self.isExactImageProviderCandidate(sourceCandidate, matching: sourceTexture) else {
                    captureTelemetry.recordFailure(layerID: layer.id)
                    return .unavailable(reasonCode: "image-provider-source-unavailable")
                }
                capturedContent = Self.rawImageCaptureContent(sourceCandidate.content)
                sample = .init(textureFrame: sourceCandidate.uvTransform, sampling: sourceCandidate.sampling)
            } else if let spriteFrame, spriteFrame.spriteFrameExtent != nil {
                sample = spriteFrame
            } else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .unavailable(reasonCode: "image-provider-source-unavailable")
            }
            let isStraight = capturedContent == .color(.resolved(.straightAlpha))
            encoded = mainPass.encodeOffscreen { commandBuffer in
                var uniforms = SceneLayerFragmentUniforms.neutral()
                uniforms.textureFrame0 = sample.textureFrame.uniform0
                uniforms.textureFrame1 = sample.textureFrame.uniform1
                uniforms.sourceSampling = SIMD2(
                    sample.sampling.applying(
                        clampUVs: layer.clampUVs,
                        noInterpolation: layer.noInterpolation
                    ).imageLayerUniformMode,
                    isStraight ? 3 : 0
                )
                let didEncode = SceneOffscreenEffectRenderer.captureSource(
                    sourceTexture: sourceTexture,
                    target: target,
                    sourceUniforms: uniforms,
                    pipeline: pipeline,
                    commandBuffer: commandBuffer
                )
                captureTelemetry.record(
                    layerID: layer.id,
                    encoded: didEncode,
                    on: commandBuffer
                )
                return didEncode
            }
        case .geometryLayer:
            guard let sourceTexture,
                  let geometryProduct else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .unavailable(reasonCode: "geometry-provider-source-unavailable")
            }
            return mainPass.encodeOffscreen {
                commandBuffer -> SceneGraphOutputPublicationResult in
                publishGeometryOutputIfRequired(
                    layerID: layer.id,
                    sourceTexture: sourceTexture,
                    geometryProduct: geometryProduct,
                    textureRegistry: textureRegistry,
                    commandBuffer: commandBuffer,
                    telemetry: captureTelemetry,
                    content: sourceCandidate?.content ?? .color(.resolved(.premultipliedAlpha)),
                    sourceTextureFrame: sourceCandidate?.uvTransform ?? .identity,
                    retainAuxiliary: mainPass.retainAuxiliaryRelease
                ) ?? .invalid(
                    reasonCode: "geometry-provider-publication-route-missing"
                )
            }
        case .resolvedMaterial:
            guard let utility = layer.utilityLayer else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .invalid(reasonCode: "resolved-provider-geometry-invalid")
            }
            // This raw utility carrier has no members. Without background
            // input its authored source is transparent, not the enclosing pass.
            if !utility.copyBackground {
                encoded = mainPass.encodeOffscreen { commandBuffer in
                    let encoder = SceneOffscreenEffectRenderer.beginEncoder(
                        commandBuffer: commandBuffer, target: target)
                    encoder?.endEncoding()
                    captureTelemetry.record(layerID: layer.id,
                        encoded: encoder != nil, on: commandBuffer)
                    return encoder != nil
                }
                break
            }
            guard let geometry = SceneCaptureGeometryResolver.resolve(
                      kind: utility.kind,
                      layerMVP: layerMVP,
                      viewportSize: viewportSize
                  ) else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .invalid(reasonCode: "resolved-provider-geometry-invalid")
            }
            var didObserveCommandBuffer = false
            encoded = mainPass.withReadableTarget { mainTexture, commandBuffer in
                didObserveCommandBuffer = true
                var uniforms = SceneLayerFragmentUniforms.neutral()
                uniforms.textureFrame0 = geometry.sourceUV.uniform0
                uniforms.textureFrame1 = geometry.sourceUV.uniform1
                uniforms.projectSourceCapture(geometry.sourceProjection)
                let didEncode = SceneOffscreenEffectRenderer.captureSource(
                    sourceTexture: mainTexture,
                    target: target,
                    sourceUniforms: uniforms,
                    pipeline: pipeline,
                    commandBuffer: commandBuffer
                )
                captureTelemetry.record(
                    layerID: layer.id,
                    encoded: didEncode,
                    on: commandBuffer
                )
                return didEncode
            } ?? false
            if !didObserveCommandBuffer {
                captureTelemetry.recordFailure(layerID: layer.id)
            }
        case .solidLayer:
            guard let sourceTexture else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .unavailable(reasonCode: "solid-provider-source-unavailable")
            }
            var uniforms = SceneLayerFragmentUniforms.neutral()
            uniforms.sourceSampling.y = sourceCandidate?.content
                == .color(.resolved(.straightAlpha)) ? 1 : 0
            uniforms.alpha = max(0, providerAlpha ?? Float(layer.alpha ?? 1))
            let color = usesAuthoredLayerColor
                ? providerColor ?? SIMD3(layer.colorRGB ?? [], fill: 1)
                : SIMD3(repeating: 1)
            uniforms.tint = SIMD4(color.x, color.y, color.z, 1)
            uniforms.textureFrame0 = SceneTextureUVTransform.identity.uniform0
            uniforms.textureFrame1 = SceneTextureUVTransform.identity.uniform1
            encoded = mainPass.encodeOffscreen { commandBuffer in
                let didEncode = SceneOffscreenEffectRenderer.captureSource(
                    sourceTexture: sourceTexture,
                    target: target,
                    sourceUniforms: uniforms,
                    pipeline: pipeline,
                    commandBuffer: commandBuffer
                )
                captureTelemetry.record(
                    layerID: layer.id,
                    encoded: didEncode,
                    on: commandBuffer
                )
                return didEncode
            }
        case nil:
            guard let sourceTexture,
                  let providerSource = Self.staticModelProviderSource(
                      layer: layer,
                      texture: sourceTexture,
                      candidate: sourceCandidate
                  ) else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .unavailable(reasonCode: "static-model-provider-source-unavailable")
            }
            var uniforms = SceneLayerFragmentUniforms.neutral()
            uniforms.alpha = max(0, providerAlpha ?? Float(layer.alpha ?? 1))
            let color = usesAuthoredLayerColor
                ? providerColor ?? SIMD3(layer.colorRGB ?? [], fill: 1)
                : SIMD3(repeating: 1)
            uniforms.tint = SIMD4(color.x, color.y, color.z, 1)
            let isStraight = providerSource.content == .color(.resolved(.straightAlpha))
            uniforms.consumeCompletedMaterialSource(sourceCandidate?.identity)
            capturedContent = isStraight ? .color(.resolved(.straightAlpha)) : .color(.resolved(.premultipliedAlpha))
            uniforms.textureFrame0 = providerSource.textureFrame.uniform0
            uniforms.textureFrame1 = providerSource.textureFrame.uniform1
            uniforms.sourceSampling = SIMD2(
                providerSource.sampling.applying(
                    clampUVs: layer.clampUVs,
                    noInterpolation: layer.noInterpolation
                ).imageLayerUniformMode,
                isStraight ? 3 : 0
            )
            encoded = mainPass.encodeOffscreen { commandBuffer in
                let didEncode = SceneOffscreenEffectRenderer.captureSource(
                    sourceTexture: sourceTexture,
                    target: target,
                    sourceUniforms: uniforms,
                    pipeline: pipeline,
                    commandBuffer: commandBuffer
                )
                captureTelemetry.record(
                    layerID: layer.id,
                    encoded: didEncode,
                    on: commandBuffer
                )
                return didEncode
            }
        }
        if encoded {
            guard textureRegistry.publishReservedNamedLayerTarget(
                reference: SceneNamedTextureReference(
                    providerLayerID: layer.id,
                    variant: .primary
                ),
                frameEpoch: frameEpoch,
                texture: target,
                content: capturedContent
            ), textureRegistry.completeNamedLayerTargetResource(
                reference: reference,
                frameEpoch: frameEpoch
            )?.publication.texture === target else {
                captureTelemetry.recordFailure(layerID: layer.id)
                return .invalid(reasonCode: "named-provider-registry-publication-invalid")
            }
#if DEBUG
            if debugCaptureFault.observeSuccessfulCapture(for: layer.id) {
                NSLog(
                    "MWX DEBUG SCENE: phase=named-provider-capture-fault state=recovered provider=%d frameEpoch=%llu",
                    layer.id,
                    frameEpoch
                )
            }
#endif
        }
        return encoded
            ? .published
            : .unavailable(reasonCode: "named-provider-encode-unavailable")
    }

    /// Publishes the exact current source when a visible effect graph has no
    /// product owner. This is the named-target half of the same fail-soft
    /// source passthrough used by the compositor: downstream consumers receive
    /// the preserved current source, never an unpublished reservation or an
    /// unrelated texture atom.
    func captureGraphSourceFallbackIfRequired(
        layer: SceneRenderDescriptor.Layer,
        sourceTexture: MTLTexture?,
        sourceCandidate: SceneTextureCandidate?,
        spriteFrame: SceneBaseImageTextureSample? = nil,
        usesAuthoredLayerColor: Bool = true,
        layerMVP: simd_float4x4,
        viewportSize: CGSize,
        pipeline: SceneImageLayerPipeline,
        textureRegistry: SceneFrameTextureRegistry,
        mainPass: SceneMainPassEncoder,
        geometryProduct: SceneGeometryProduct? = nil
    ) -> SceneGraphOutputPublicationResult? {
        guard plan.requiredGraphOutputProviderLayerIDs.contains(layer.id) else {
            return nil
        }
        if isStaticModelSourceProvider(layer.id), !layer.dependencyLayerIDs.isEmpty {
            return .unavailable(reasonCode: "static-model-provider-graph-unavailable")
        }
        return captureProviderIfRequired(
            layer: layer,
            sourceTexture: sourceTexture,
            sourceCandidate: sourceCandidate,
            spriteFrame: spriteFrame,
            usesAuthoredLayerColor: usesAuthoredLayerColor,
            layerMVP: layerMVP,
            viewportSize: viewportSize,
            pipeline: pipeline,
            textureRegistry: textureRegistry,
            mainPass: mainPass,
            geometryProduct: geometryProduct,
            permitsGraphOutputSourceFallback: true
        )
    }

    /// Publishes an effectful provider's unified graph output into the exact
    /// named-target reservation. The graph runtime remains the producer and
    /// this registry remains the sole same-frame provider publication owner.
    func publishGraphOutputIfRequired(
        layerID: Int,
        texture: MTLTexture,
        publicationRole: GraphOutputPublicationRole,
        textureRegistry: SceneFrameTextureRegistry,
        commandBuffer: MTLCommandBuffer,
        geometryProduct: SceneGeometryProduct? = nil,
        content: SceneTextureContent = .color(.resolved(.premultipliedAlpha)),
        imagePipeline: SceneImageLayerPipeline? = nil,
        retainAuxiliary: SceneGeometryProduct.AuxiliaryRetainer? = nil
    ) -> SceneGraphOutputPublicationResult? {
        guard plan.requiredGraphOutputProviderLayerIDs.contains(layerID) else {
            return nil
        }
        // Publication is a provider action. One provider may legitimately feed
        // aggregate `.imageLayerBlend` consumers and singular
        // `.visibleImageGraphOutput` consumers at the same time, so consumer
        // binding kinds cannot select or veto this route.
        let publicationTelemetry: SceneGPUCompletionTelemetry
        switch publicationRole {
        case .visibleMainLoop:
            publicationTelemetry = visibleGraphOutputPublicationTelemetry
        case .namedProviderPrepass:
            publicationTelemetry = namedGraphOutputPublicationTelemetry
        }
        let frameEpoch = textureRegistry.frameEpoch
        synchronizeReservations(to: frameEpoch)
        guard let reservation = reservationsByProviderLayerID[layerID] else {
            publicationTelemetry.recordFailure(layerID: layerID)
            return .invalid(reasonCode: "named-provider-reservation-missing")
        }
        let reference = SceneNamedTextureReference(
            providerLayerID: layerID,
            variant: .primary
        )
        if let priorSource = publishedGraphOutputSourcesByLayerID[layerID] {
            guard let existing = textureRegistry
                      .completeNamedLayerTargetResource(
                          reference: reference,
                          frameEpoch: frameEpoch
                      ),
                  existing.publication.texture === reservation.texture else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(
                    reasonCode: "named-provider-publication-identity-invalid"
                )
            }
            if priorSource !== texture {
                let sameSourceExtent = reservation.sourceWidth == texture.width
                    && reservation.sourceHeight == texture.height
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(
                    reasonCode: sameSourceExtent
                        ? "named-provider-publication-identity-invalid"
                        : "named-provider-publication-target-extent-invalid"
                )
            }
            guard existing.publication.candidate.content == content else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(
                    reasonCode: "named-provider-publication-content-mismatch"
                )
            }
            return .published
        }
        if reservation.kind == .geometry {
            guard let geometryProduct else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(reasonCode: "geometry-provider-product-missing")
            }
            return publishGeometryOutputIfRequired(
                layerID: layerID,
                sourceTexture: texture,
                geometryProduct: geometryProduct,
                textureRegistry: textureRegistry,
                commandBuffer: commandBuffer,
                telemetry: publicationTelemetry,
                content: content,
                retainAuxiliary: retainAuxiliary
            )
        }
        // Within-cap extents keep the exact one-full-region-blit contract.
        // An over-cap resolved-color output may instead rasterize into its
        // aspect-normalized capped target - the same downsampling contract
        // the geometry route already owns. Preserved-channel (.data) content
        // never resamples and stays fail-closed over-cap.
        let withinCapBlit = reservation.width == reservation.sourceWidth
            && reservation.height == reservation.sourceHeight
        if !withinCapBlit {
            let normalized = Self.normalizedExtent(
                width: reservation.sourceWidth,
                height: reservation.sourceHeight
            )
            // The source format/renderTarget-usage checks the blit branch
            // makes are guaranteed upstream here: installPreparedGraphOutputs
            // enforces pool/output format and usage equality for demanded
            // providers, and the single image pipeline construction site
            // uses the pool's prepared scene color format.
            guard content.isColorContent,
                  let imagePipeline,
                  let normalized,
                  normalized.width == reservation.width,
                  normalized.height == reservation.height,
                  reservation.frameEpoch == frameEpoch,
                  reservation.providerLayerID == layerID,
                  reservation.texture !== texture,
                  reservation.sourceWidth == texture.width,
                  reservation.sourceHeight == texture.height,
                  texture.textureType == .type2D,
                  texture.sampleCount == 1,
                  texture.mipmapLevelCount == 1,
                  texture.usage.contains(.shaderRead) else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(
                    reasonCode: "named-provider-publication-target-extent-invalid"
                )
            }
            guard SceneOffscreenEffectRenderer.captureSource(
                sourceTexture: texture,
                target: reservation.texture,
                sourceUniforms: .neutral(),
                pipeline: imagePipeline,
                commandBuffer: commandBuffer
            ) else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .unavailable(
                    reasonCode: "named-provider-publication-encoder-unavailable"
                )
            }
#if DEBUG
            SceneGPUCensus.recordGraphOutputPublication(texture: reservation.texture)
#endif
            guard textureRegistry.publishReservedNamedLayerTarget(
                reference: reference,
                frameEpoch: frameEpoch,
                texture: reservation.texture,
                content: content
            ), textureRegistry.completeNamedLayerTargetResource(
                reference: reference,
                frameEpoch: frameEpoch
            )?.publication.texture === reservation.texture else {
                publicationTelemetry.recordFailure(layerID: layerID)
                return .invalid(reasonCode: "named-provider-registry-publication-invalid")
            }
            publicationTelemetry.record(
                layerID: layerID,
                encoded: true,
                on: commandBuffer
            )
            publishedGraphOutputSourcesByLayerID[layerID] = texture
            return .published
        }
        guard reservation.frameEpoch == frameEpoch,
              reservation.providerLayerID == layerID,
              reservation.texture !== texture,
              reservation.sourceWidth == texture.width,
              reservation.sourceHeight == texture.height,
              reservation.texture.pixelFormat == texture.pixelFormat,
              texture.textureType == .type2D,
              texture.sampleCount == 1,
              texture.mipmapLevelCount == 1,
              texture.usage.contains(.renderTarget),
              texture.usage.contains(.shaderRead) else {
            publicationTelemetry.recordFailure(layerID: layerID)
            return .invalid(reasonCode: "named-provider-publication-identity-invalid")
        }
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.blit(commandBuffer, role: "named-graph-copy")
        #else
        let timestampEncoder = commandBuffer.makeBlitCommandEncoder()
        #endif
        guard let blit = timestampEncoder else {
            publicationTelemetry.recordFailure(layerID: layerID)
            return .unavailable(reasonCode: "named-provider-publication-encoder-unavailable")
        }
        blit.label = "Scene named graph publication layer=\(layerID)"
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: .init(x: 0, y: 0, z: 0),
            sourceSize: .init(width: texture.width, height: texture.height, depth: 1),
            to: reservation.texture,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: .init(x: 0, y: 0, z: 0)
        )
#if DEBUG
        SceneGPUCensus.recordGraphOutputPublication(texture: texture)
#endif
        blit.endEncoding()
        guard textureRegistry.publishReservedNamedLayerTarget(
            reference: reference,
            frameEpoch: frameEpoch,
            texture: reservation.texture,
            content: content
        ), textureRegistry.completeNamedLayerTargetResource(
            reference: reference,
            frameEpoch: frameEpoch
        )?.publication.texture === reservation.texture else {
            publicationTelemetry.recordFailure(layerID: layerID)
            return .invalid(reasonCode: "named-provider-registry-publication-invalid")
        }
        publicationTelemetry.record(
            layerID: layerID,
            encoded: true,
            on: commandBuffer
        )
        publishedGraphOutputSourcesByLayerID[layerID] = texture
        return .published
    }

    func synchronizeReservations(to frameEpoch: UInt64) {
        guard reservationFrameEpoch != frameEpoch else { return }
        reservationFrameEpoch = frameEpoch
        reservationsByProviderLayerID.removeAll(keepingCapacity: true)
        demandedGraphOutputProviderLayerIDs.removeAll(keepingCapacity: true)
        publishedGraphOutputSourcesByLayerID.removeAll(keepingCapacity: true)
    }
}
