import Metal

extension Harness {
    static func checkProviderReservations(device: MTLDevice, commandBuffer: MTLCommandBuffer,
                                          source: MTLTexture, candidate: SceneTextureCandidate) -> [String: Any] {
        // A provider owns one publication target even when different consumers
        // describe how they consume it with different binding kinds. This is
        // the real shape used by a visible graph provider that also feeds an
        // aggregate composition.
        let mixedProvider = SceneRenderDescriptor.Layer(
            id: 710,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let mixedSibling = SceneRenderDescriptor.Layer(
            id: 711,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let mixedVisibleBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 712,
            providerLayerID: 710,
            slot: .init(effectID: "visible", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .visibleImageGraphOutput
        )
        let mixedAggregateBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 713,
            providerLayerID: 710,
            slot: .init(effectID: "aggregate-a", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .imageLayerBlend,
            requiresResolvedMaterialProgram: true
        )
        let mixedSiblingBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 713,
            providerLayerID: 711,
            slot: .init(effectID: "aggregate-b", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .imageLayerBlend,
            requiresResolvedMaterialProgram: true
        )
        let mixedAggregate = SceneDependencyRenderPlan.MultiProviderAggregate(
            consumerLayerID: 713,
            bindings: [mixedAggregateBinding, mixedSiblingBinding]
        )
        let mixedRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [mixedProvider, mixedSibling],
                bindings: [712: mixedVisibleBinding],
                graphOutputProviderLayerIDs: [710],
                aggregates: [713: mixedAggregate]
            ),
            visibleLayerIDs: [710, 712, 713],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        var mixedAggregateReservationFailure: String?
        let mixedAggregateInput = mixedRuntime.reserveEffectInput(
            for: mixedAggregateBinding,
            providerLayer: mixedProvider,
            providerTexture: source,
            providerCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            frameEpoch: 18,
            failureReason: &mixedAggregateReservationFailure
        )
        var mixedVisibleReservationFailure: String?
        let mixedVisibleInput = mixedRuntime.reserveEffectInput(
            for: mixedVisibleBinding,
            providerLayer: mixedProvider,
            providerTexture: source,
            providerCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            frameEpoch: 18,
            failureReason: &mixedVisibleReservationFailure
        )
        var mixedSiblingReservationFailure: String?
        let mixedSiblingInput = mixedRuntime.reserveEffectInput(
            for: mixedSiblingBinding,
            providerLayer: mixedSibling,
            providerTexture: source,
            providerCandidate: candidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2),
            frameEpoch: 18,
            failureReason: &mixedSiblingReservationFailure
        )
        let missingAggregateRegistry = SceneFrameTextureRegistry(frameEpoch: 18)
        let aggregatePublicationMissHasNoAvailableInputs: Bool
        switch mixedRuntime.aggregateEffectInputResolution(
            for: mixedAggregate,
            textureRegistry: missingAggregateRegistry
        ) {
        case let .ready(inputs):
            aggregatePublicationMissHasNoAvailableInputs = inputs.isEmpty
        case .invalid:
            aggregatePublicationMissHasNoAvailableInputs = false
        }
        let wrongAggregateRegistry = SceneFrameTextureRegistry(frameEpoch: 18)
        let foreignAggregateTexture = texture(
            device,
            label: "foreign-aggregate-publication"
        )
        _ = wrongAggregateRegistry.publishReservedNamedLayerTarget(
            reference: .init(providerLayerID: 710, variant: .primary),
            frameEpoch: 18,
            texture: foreignAggregateTexture
        )
        let aggregatePublicationIdentityDriftIsInvalid: Bool
        switch mixedRuntime.aggregateEffectInputResolution(
            for: mixedAggregate,
            textureRegistry: wrongAggregateRegistry
        ) {
        case let .invalid(reasonCode):
            aggregatePublicationIdentityDriftIsInvalid =
                reasonCode == "external-primary-aggregate-publication-mismatch"
        case .ready:
            aggregatePublicationIdentityDriftIsInvalid = false
        }
        let mixedOutput = texture(device, label: "mixed-provider-output")
        let mixedRegistry = SceneFrameTextureRegistry(frameEpoch: 18)
        let mixedOutputInstalled = mixedRuntime.installPreparedGraphOutputs(
            [710: mixedOutput],
            frameEpoch: 18
        )
        let mixedPublicationSucceeded = mixedRuntime
            .publishGraphOutputIfRequired(
                layerID: 710,
                texture: mixedOutput,
                publicationRole: .visibleMainLoop,
                textureRegistry: mixedRegistry,
                commandBuffer: commandBuffer
            ) == .published
        let mixedConsumerKindsShareProviderPublication =
            mixedAggregateReservationFailure == nil
                && mixedVisibleReservationFailure == nil
                && mixedSiblingReservationFailure == nil
                && mixedSiblingInput != nil
                && mixedAggregateInput?.texture === mixedVisibleInput?.texture
                && mixedOutputInstalled
                && mixedPublicationSucceeded
                && mixedRegistry.completeNamedLayerTargetTexture(
                    reference: .init(providerLayerID: 710, variant: .primary),
                    frameEpoch: 18
                ) === mixedAggregateInput?.texture
        // A prepared graph target can be larger than the physical carrier
        // texture (for example a puppet/image provider rendered at a
        // normalized logical extent). Reservation, source fallback capture,
        // and graph publication must all use that one prepared extent.
        let preparedExtentProvider = SceneRenderDescriptor.Layer(
            id: 700,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1]
        )
        let preparedExtentBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 701,
            providerLayerID: 700,
            slot: .init(effectID: "prepared", passIndex: 0, slotIndex: 0),
            blendMode: 0,
            kind: .visibleImageGraphOutput
        )
        let preparedExtentRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [preparedExtentProvider],
                bindings: [701: preparedExtentBinding],
                graphOutputProviderLayerIDs: [700]
            ),
            visibleLayerIDs: [700, 701],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        let physicalCarrier = texture(
            device,
            width: 7,
            height: 5,
            label: "prepared-extent-source"
        )
        let physicalCarrierCandidate = SceneTextureCandidate(
            texture: physicalCarrier,
            purpose: .premultipliedColor,
            content: .init(isResolved: true),
            sampling: .linearClamp,
            uvTransform: .identity
        )
        var preparedExtentFailure: String?
        let preparedExtentInput = preparedExtentRuntime.reserveEffectInput(
            for: preparedExtentBinding,
            providerLayer: preparedExtentProvider,
            providerTexture: physicalCarrier,
            providerCandidate: physicalCarrierCandidate,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 7, height: 5),
            preparedOutputExtent: (width: 8, height: 4),
            frameEpoch: 17,
            failureReason: &preparedExtentFailure
        )
        let preparedExtentOutput = texture(
            device,
            width: 8,
            height: 4,
            label: "prepared-extent-output"
        )
        let preparedExtentRegistry = SceneFrameTextureRegistry(frameEpoch: 17)
        let preparedExtentInstalled = preparedExtentRuntime
            .installPreparedGraphOutputs(
                [700: preparedExtentOutput],
                frameEpoch: 17
            )
        let preparedExtentFallbackCaptured = preparedExtentRuntime
            .captureGraphSourceFallbackIfRequired(
                layer: preparedExtentProvider,
                sourceTexture: physicalCarrier,
                sourceCandidate: physicalCarrierCandidate,
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 7, height: 5),
                pipeline: .init(),
                textureRegistry: preparedExtentRegistry,
                mainPass: .init(
                    texture: physicalCarrier,
                    commandBuffer: commandBuffer
                )
            ) == .published
        let preparedExtentCapturePublished = preparedExtentRegistry
            .completeNamedLayerTargetTexture(
                reference: .init(providerLayerID: 700, variant: .primary),
                frameEpoch: 17
            ) === preparedExtentInput?.texture
        let preparedExtentPublished = preparedExtentRuntime
            .publishGraphOutputIfRequired(
                layerID: 700,
                texture: preparedExtentOutput,
                publicationRole: .visibleMainLoop,
                textureRegistry: preparedExtentRegistry,
                commandBuffer: commandBuffer
            ) == .published
        let preparedExtentWrongSize = texture(
            device,
            width: 7,
            height: 5,
            label: "prepared-extent-wrong-size"
        )
        let preparedExtentWrongSizeRejected = preparedExtentRuntime
            .publishGraphOutputIfRequired(
                layerID: 700,
                texture: preparedExtentWrongSize,
                publicationRole: .visibleMainLoop,
                textureRegistry: preparedExtentRegistry,
                commandBuffer: commandBuffer
            ) == .invalid(
                reasonCode: "named-provider-publication-target-extent-invalid"
            )
        // The publication route fills its named target with a single
        // full-region blit, so a reservation whose target normalized below
        // its prepared source must refuse the copy instead of writing out of
        // bounds.
        let oversizedSource = texture(
            device,
            width: 4096,
            height: 1,
            label: "prepared-extent-oversized-source"
        )
        var oversizedSourceReservationFailure: String?
        let oversizedSourceReservation = preparedExtentRuntime
            .reserveEffectInput(
                for: preparedExtentBinding,
                providerLayer: preparedExtentProvider,
                providerTexture: oversizedSource,
                providerCandidate: SceneTextureCandidate(
                    texture: oversizedSource,
                    purpose: .premultipliedColor,
                    content: .init(isResolved: true),
                    sampling: .linearClamp,
                    uvTransform: .identity
                ),
                layerMVP: matrix_identity_float4x4,
                viewportSize: CGSize(width: 4096, height: 1),
                preparedOutputExtent: (width: 4096, height: 1),
                frameEpoch: 23,
                failureReason: &oversizedSourceReservationFailure
            )
        let oversizedSourceRegistry = SceneFrameTextureRegistry(frameEpoch: 23)
        let oversizedSourceInstalled = preparedExtentRuntime
            .installPreparedGraphOutputs(
                [700: oversizedSource],
                frameEpoch: 23
            )
        // Over-cap without a rasterization pipeline keeps the historical
        // fail-closed contract.
        let preparedExtentTargetBelowSourceRejected =
            oversizedSourceReservation?.texture.width == 2_048
                && oversizedSourceReservation?.texture.height == 1
                && oversizedSourceReservationFailure == nil
                && oversizedSourceInstalled
                && preparedExtentRuntime.publishGraphOutputIfRequired(
                    layerID: 700,
                    texture: oversizedSource,
                    publicationRole: .visibleMainLoop,
                    textureRegistry: oversizedSourceRegistry,
                    commandBuffer: commandBuffer
                ) == .invalid(
                    reasonCode:
                        "named-provider-publication-target-extent-invalid"
                )
        // Over-cap resolved COLOR with a rasterization pipeline publishes
        // through the aspect-normalized capped target (the same downsampling
        // contract the geometry route owns); data content stays fail-closed.
        let oversizedRasterizedPublished =
            preparedExtentRuntime.publishGraphOutputIfRequired(
                layerID: 700,
                texture: oversizedSource,
                publicationRole: .visibleMainLoop,
                textureRegistry: oversizedSourceRegistry,
                commandBuffer: commandBuffer,
                imagePipeline: SceneImageLayerPipeline()
            ) == .published
        // Hidden effect-chain provider under a resolvedMaterial binding:
        // within-cap prepared extents keep identity, over-cap extents
        // normalize, and the rasterized publication publishes color /
        // fails closed for data. (A reservation whose extent differs from
        // normalized(source) is unreachable through reserveEffectInput -
        // both derive from the same function - so the mismatch guard is
        // exercised implicitly by these shapes.)
        let hiddenChainProvider = SceneRenderDescriptor.Layer(
            id: 800,
            contentKind: "image",
            utilityLayer: nil,
            alpha: 1,
            colorRGB: [1, 1, 1],
            effects: [.init(visible: true)]
        )
        let hiddenChainBinding = SceneDependencyRenderPlan.Binding(
            consumerLayerID: 801,
            providerLayerID: 800,
            slot: .init(effectID: "hidden", passIndex: 0, slotIndex: 1),
            blendMode: 0,
            kind: .resolvedMaterial
        )
        let hiddenChainRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [hiddenChainProvider],
                bindings: [801: hiddenChainBinding],
                graphOutputProviderLayerIDs: [800]
            ),
            visibleLayerIDs: [800, 801],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        var hiddenWithinCapFailure: String?
        let hiddenWithinCap = hiddenChainRuntime.reserveEffectInput(
            for: hiddenChainBinding,
            providerLayer: hiddenChainProvider,
            providerTexture: nil,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 1024, height: 512),
            preparedOutputExtent: (width: 1024, height: 512),
            frameEpoch: 31,
            failureReason: &hiddenWithinCapFailure
        )
        let hiddenOverCapRuntime = SceneDependencyFrameRuntime(
            descriptor: .init(
                layers: [hiddenChainProvider],
                bindings: [801: hiddenChainBinding],
                graphOutputProviderLayerIDs: [800]
            ),
            visibleLayerIDs: [800, 801],
            executableUtilityConsumerLayerIDs: [],
            device: device
        )
        var hiddenOverCapFailure: String?
        let hiddenOverCap = hiddenOverCapRuntime.reserveEffectInput(
            for: hiddenChainBinding,
            providerLayer: hiddenChainProvider,
            providerTexture: nil,
            providerCandidate: nil,
            layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 4096, height: 2048),
            preparedOutputExtent: (width: 4096, height: 2048),
            frameEpoch: 32,
            failureReason: &hiddenOverCapFailure
        )
        let hiddenOverCapOutput = texture(
            device,
            width: 4096,
            height: 2048,
            label: "hidden-chain-oversized-output"
        )
        let hiddenOverCapRegistry = SceneFrameTextureRegistry(frameEpoch: 32)
        let hiddenOverCapInstalled = hiddenOverCapRuntime
            .installPreparedGraphOutputs(
                [800: hiddenOverCapOutput],
                frameEpoch: 32
            )
        let hiddenOverCapPublished = hiddenOverCapRuntime
            .publishGraphOutputIfRequired(
                layerID: 800,
                texture: hiddenOverCapOutput,
                publicationRole: .namedProviderPrepass,
                textureRegistry: hiddenOverCapRegistry,
                commandBuffer: commandBuffer,
                imagePipeline: SceneImageLayerPipeline()
            ) == .published
        let hiddenDataRejected = hiddenOverCapRuntime
            .publishGraphOutputIfRequired(
                layerID: 800,
                texture: hiddenOverCapOutput,
                publicationRole: .namedProviderPrepass,
                textureRegistry: hiddenOverCapRegistry,
                commandBuffer: commandBuffer,
                content: .data,
                imagePipeline: SceneImageLayerPipeline()
            ) == .invalid(
                reasonCode: "named-provider-publication-content-mismatch"
            )
        let oversizedDataRejected =
            preparedExtentRuntime.publishGraphOutputIfRequired(
                layerID: 700,
                texture: oversizedSource,
                publicationRole: .visibleMainLoop,
                textureRegistry: oversizedSourceRegistry,
                commandBuffer: commandBuffer,
                content: .data,
                imagePipeline: SceneImageLayerPipeline()
            ) == .invalid(
                    reasonCode:
                        "named-provider-publication-content-mismatch"
                )

        return [
            "mixedConsumerKindsShareProviderPublication":
                mixedConsumerKindsShareProviderPublication,
            "aggregatePublicationMissHasNoAvailableInputs":
                aggregatePublicationMissHasNoAvailableInputs,
            "aggregatePublicationIdentityDriftIsInvalid":
                aggregatePublicationIdentityDriftIsInvalid,
            "preparedExtentReserved": preparedExtentInput?.texture.width == 8
                && preparedExtentInput?.texture.height == 4
                && preparedExtentFailure == nil
                && physicalCarrier.width == 7
                && physicalCarrier.height == 5,
            "preparedExtentInstalled": preparedExtentInstalled,
            "preparedExtentFallbackCaptured": preparedExtentFallbackCaptured,
            "preparedExtentCapturePublished": preparedExtentCapturePublished,
            "preparedExtentPublished": preparedExtentPublished,
            "preparedExtentWrongSizeRejected": preparedExtentWrongSizeRejected,
            "hiddenWithinCapIdentity": hiddenWithinCap?.texture.width == 1_024
                && hiddenWithinCap?.texture.height == 512
                && hiddenWithinCapFailure == nil,
            "hiddenOverCapNormalized": hiddenOverCap?.texture.width == 2_048
                && hiddenOverCap?.texture.height == 1_024
                && hiddenOverCapFailure == nil
                && hiddenOverCapInstalled,
            "hiddenOverCapPublished": hiddenOverCapPublished,
            "hiddenDataRejected": hiddenDataRejected,
            "oversizedRasterizedPublished": oversizedRasterizedPublished,
            "oversizedDataRejected": oversizedDataRejected,
            "preparedExtentTargetBelowSourceRejected":
                preparedExtentTargetBelowSourceRejected,
        ]
    }
}
