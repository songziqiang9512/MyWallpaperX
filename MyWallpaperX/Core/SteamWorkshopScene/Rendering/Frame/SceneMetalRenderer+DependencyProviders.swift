import CoreGraphics
import Metal
import simd

nonisolated extension SceneMetalRenderer {
    func replacedNamedBaseMaterialConsumers(visible: Set<Int>) -> Set<Int> {
        Set(dependencyRuntime.plan.baseMaterialNamedSources.keys.filter { id in
            guard visible.contains(id),
                  let binding = baseMaterialProviderBindings.baseMaterialBindings[id],
                  case .named = binding.fallback,
                  case .ready = SceneBaseMaterialTextureResolver.resolve(binding: binding, registry: textureRegistry)
            else { return false }
            return true
        })
    }

    /// Resolves available dependency inputs for one image draw. Missing
    /// aggregate supply stays local; actual resource drift remains a failure.
    func resolveDependencyEffectInputs(
        layerID: Int,
        requiresDependencyEffect: Bool,
        hasResolvedFramePlan: Bool,
        preparedSlots: Set<SceneEffectPassSlot>?,
        dependencyRuntime: SceneDependencyFrameRuntime,
        textureRegistry: SceneFrameTextureRegistry
    ) -> (
        dependencyEffects: [SceneDependencyEffectInput],
        failure: String?
    ) {
        if preparedSlots?.isEmpty == true {
            return ([], nil)
        }
        if requiresDependencyEffect, hasResolvedFramePlan {
            if let aggregate = dependencyRuntime.plan
                .multiProviderAggregatesByConsumerLayerID[layerID] {
                switch dependencyRuntime.aggregateEffectInputResolution(
                    for: aggregate,
                    textureRegistry: textureRegistry,
                    selectedSlots: preparedSlots
                ) {
                case let .ready(inputs):
                    return (inputs, nil)
                case let .invalid(reasonCode):
                    return ([], reasonCode)
                }
            }
            switch dependencyRuntime.resolvedMaterialEffectInputResolution(
                for: layerID,
                textureRegistry: textureRegistry
            ) {
            case let .ready(input):
                return ([input], nil)
            case .unavailable:
                return ([], nil)
            case let .invalid(reasonCode):
                return ([], reasonCode)
            }
        }
        return (
            dependencyRuntime.effectInput(
                for: layerID,
                textureRegistry: textureRegistry
            ).map { [$0] } ?? [],
            nil
        )
    }

    /// Executes an effectful hidden dependency provider through the same
    /// resolved graph runtime as a visible image layer, then publishes that
    /// intermediate output to the existing named-target registry. It never
    /// composites the hidden provider directly into the main target.
    func executeDependencyGraphProviderIfRequired(
        layer: SceneRenderDescriptor.Layer,
        isVisibleExecutionRoot: Bool,
        preservesVisibleComposite: Bool = false,
        framePlan: SceneResolvedMaterialFrameTargetPlan?,
        textureRegistry: SceneFrameTextureRegistry,
        dependencyRuntime: SceneDependencyFrameRuntime,
        mainPass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer,
        geometryProduct: SceneGeometryProduct? = nil,
        imagePipeline: SceneImageLayerPipeline? = nil,
        executionTrace: SceneEffectExecutionFrameTrace?
    ) -> Bool? {
        guard layer.utilityLayer == nil else { return nil }
        guard dependencyRuntime.requiresDemandedGraphOutputCapture(
            for: layer.id
        ) else { return nil }
        guard !isVisibleExecutionRoot else { return nil }
        // A visual frame-local fallback intentionally publishes nothing. Any
        // downstream consumer then takes the ordinary provider-miss path.
        guard let framePlan else { return true }

        let preparedSlots = imageCompositor
            .preparedResolvedMaterialExternalDependencySlots(layerID: layer.id)
        let dependencyResolution = resolveDependencyEffectInputs(
            layerID: layer.id,
            requiresDependencyEffect: framePlan.consumesExternalPrimaryDependency,
            hasResolvedFramePlan: true,
            preparedSlots: preparedSlots,
            dependencyRuntime: dependencyRuntime,
            textureRegistry: textureRegistry
        )
        if let reasonCode = dependencyResolution.failure {
            dependencyRuntime.recordBindingFailure(for: layer.id)
            imageCompositor.recordResolvedMaterialFramePreflightFailure(reasonCode)
            return false
        }
        let dependencyEffects = dependencyResolution.dependencyEffects

        // Resolve available slots before consuming the claim; operations
        // reading missing publications retain their own effect entry.
        let claim: SceneResolvedMaterialRuntimeBridge.ClaimedExecution
        switch imageCompositor.resolvedMaterialClaim(layerID: layer.id) {
        case let .claimed(value):
            claim = value
        case .localFallback:
            return true
        case .unclaimed, .rejected:
            return false
        }

        guard let resolvedMaterialRuntime = imageCompositor.resolvedMaterialRuntime
        else { return false }
        let executed = imageCompositor.executeResolvedMaterialClaim(
            runtime: resolvedMaterialRuntime,
            claim: claim,
            framePlan: framePlan,
            layerID: layer.id,
            dependencyEffects: dependencyEffects,
            mainPass: mainPass,
            executionTrace: executionTrace,
            executionOrigin: .image
        )
        let texture: MTLTexture
        let ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket
        switch executed {
        case let .encoded(value, executionTicket):
            texture = value
            ticket = executionTicket
        case .failed:
            return false
        }
        // A model cannot use the unmasked effect-entry color when an
        // effect that reads a missing upstream has fallen back locally.
        if !ticket.effectFailures.isEmpty,
           dependencyRuntime.isStaticModelSourceProvider(layer.id),
           let failure = missingModelProviderInputFailure(
               ticket: ticket, ownership: claim.dependencyOwnership,
               readyInputs: dependencyEffects
           ) {
            return imageCompositor.resolveResolvedMaterialPublicationMiss(
                ticket, texture: texture, reasonCode: failure.reasonCode,
                preservesVisibleComposite: preservesVisibleComposite,
                layerID: layer.id, executionTrace: executionTrace, executionOrigin: .image
            )
        }
        let publicationResult = dependencyRuntime.publishGraphOutputIfRequired(
            layerID: layer.id,
            texture: texture,
            publicationRole: .namedProviderPrepass,
            textureRegistry: textureRegistry,
            commandBuffer: commandBuffer,
            geometryProduct: geometryProduct,
            content: ticket.finalContent,
            imagePipeline: imagePipeline,
            retainAuxiliary: mainPass.retainAuxiliaryRelease
        ) ?? .invalid(reasonCode: "named-provider-publication-route-missing")
        dependencyRuntime.recordBindingIfRequired(
            for: layer.id,
            encoded: ticket.consumesExternalPrimaryDependency,
            on: commandBuffer
        )
        switch publicationResult {
        case .published:
            return imageCompositor.consumeResolvedMaterialNamedPublication(
                ticket,
                texture: texture,
                published: true,
                layerID: layer.id,
                executionTrace: executionTrace,
                executionOrigin: .image
            )
        case let .unavailable(reasonCode) where ticket.finalContent != .data:
            return imageCompositor
                .resolveResolvedMaterialPublicationMiss(
                    ticket,
                    texture: texture,
                    reasonCode: reasonCode,
                    preservesVisibleComposite: preservesVisibleComposite,
                    layerID: layer.id,
                    executionTrace: executionTrace,
                    executionOrigin: .image
                )
        case let .unavailable(reasonCode), let .invalid(reasonCode):
#if DEBUG
            executionTrace?.recordRouteOperation(
                layerID: layer.id,
                origin: .image,
                operation: "named-provider-publication",
                outcome: .failed(reasonCode: reasonCode)
            )
#endif

            _ = imageCompositor.consumeResolvedMaterialNamedPublication(
                ticket,
                texture: texture,
                published: false,
                layerID: layer.id,
                executionTrace: executionTrace,
                executionOrigin: .image
            )
            return false
        }
    }

    private func missingModelProviderInputFailure(
        ticket: SceneResolvedMaterialRuntimeBridge.ExecutionTicket,
        ownership: SceneResolvedMaterialDependencyOwnership,
        readyInputs: [SceneDependencyEffectInput]
    ) -> SceneResolvedMaterialRuntimeBridge.ExecutionTicket.EffectFailure? {
        let bindings: [SceneDependencyRenderPlan.Binding]
        switch ownership {
        case let .externalPrimary(binding): bindings = [binding]
        case let .externalAggregate(aggregate): bindings = aggregate.bindings
        case .none, .graphInternal: return nil
        }
        return ticket.effectFailures.first { failure in
            bindings.contains { binding in
                binding.referenceSlots.contains { $0.effectID == failure.descriptorID }
                    && !readyInputs.contains { $0.slot == binding.slot }
            }
        }
    }

    /// Raw captures use the same source atom at the planned and authored
    /// call sites. Capacity-only never publishes content.
    func captureRawDependencyProvider(
        layer: SceneRenderDescriptor.Layer, source: SceneBaseMaterialTextureSource?,
        imageTextures: SceneBaseImageTextureSnapshot, imagePipeline: SceneImageLayerPipeline,
        frameContext: SceneFrameContext, worldFrames: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame, parallax: SceneLayerParallax.Configuration,
        viewportSize: CGSize, mainPass: SceneMainPassEncoder, preparesCapacityOnly: Bool = false
    ) -> SceneGraphOutputPublicationResult? {
        let model = imageModelMatrix(for: layer, worldFramesByLayerID: worldFrames,
            renderSizeOverride: imageTextures.layerSourceRenderSize(for: layer.id),
            textPlacement: imageTextures.layerSourceTextPlacement(for: layer.id),
            parallaxMouseNormalized: frameContext.cameraParallaxPosition, configuration: parallax,
            visibleHalfExtents: cameraFrame.coverHalfExtents,
            usesPerspective: cameraFrame.resolvesPerspective(for: layer), dynamicValues: frameContext.dynamicValues)
        let worldMVP = cameraFrame.captureViewProjection(for: layer) * model
        // Utility providers read the enclosing attachment. Independent image
        // and geometry publications retain their world-space placement.
        let mvp = layer.utilityLayer == nil ? worldMVP
            : mainPass.rasterModelViewProjection(worldMVP)
        let captureSize = layer.utilityLayer == nil ? viewportSize
            : CGSize(width: mainPass.targetExtent.width, height: mainPass.targetExtent.height)
        if preparesCapacityOnly {
            return dependencyRuntime.prepareCaptureCapacity(layer: layer, sourceTexture: source?.texture,
                sourceCandidate: source?.candidate, spriteFrame: source?.spriteFrame,
                layerMVP: mvp, viewportSize: captureSize,
                textureRegistry: textureRegistry) ? nil : .unavailable(reasonCode: "named-provider-capacity-unavailable")
        }
        return dependencyRuntime.captureProviderIfRequired(layer: layer, sourceTexture: source?.texture,
            sourceCandidate: source?.candidate, spriteFrame: source?.spriteFrame,
            usesAuthoredLayerColor: source?.usesAuthoredLayerColor ?? true,
            providerAlpha: Float(SceneDynamicLayerValues.alpha(layerID: layer.id,
                authoredValue: layer.alpha, snapshot: frameContext.dynamicValues)),
            providerColor: SceneDynamicLayerValues.color(layerID: layer.id,
                authoredValue: layer.colorRGB, snapshot: frameContext.dynamicValues),
            layerMVP: mvp, viewportSize: captureSize, pipeline: imagePipeline,
            textureRegistry: textureRegistry, mainPass: mainPass,
            geometryProduct: imageTextures.geometryProducts[layer.id])
    }

    /// Executes this source cut without moving final main composition.
    func prepareDependencyProviders(
        providerLayerIDs: [Int],
        layersByID: [Int: SceneRenderDescriptor.Layer],
        frameVisibleLayerIDs: Set<Int>,
        imageTextures: SceneBaseImageTextureSnapshot,
        imagePipeline: SceneImageLayerPipeline,
        frameContext: SceneFrameContext,
        worldFramesByLayerID: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        parallaxConfiguration: SceneLayerParallax.Configuration,
        viewportSize: CGSize,
        mainPass: SceneMainPassEncoder,
        framePlans: [Int: SceneResolvedMaterialFrameTargetPlan],
        commandBuffer: MTLCommandBuffer,
        executionTrace: SceneEffectExecutionFrameTrace?
    ) -> Set<Int>? {
        var graphProviderLayerIDs: Set<Int> = []
        let preparationLayers = providerLayerIDs.compactMap { layersByID[$0] }
        for provider in preparationLayers {
            if dependencyRuntime.requiresGraphOutputCapture(for: provider.id) {
                if framePlans[provider.id] == nil {
                    guard captureDependencyGraphSourceFallback(
                        provider: provider,
                        imageTextures: imageTextures,
                        imagePipeline: imagePipeline,
                        frameContext: frameContext,
                        worldFramesByLayerID: worldFramesByLayerID,
                        cameraFrame: cameraFrame,
                        parallaxConfiguration: parallaxConfiguration,
                        viewportSize: viewportSize,
                        mainPass: mainPass
                    ) else { return nil }
                    continue
                }
                guard executeDependencyGraphProviderIfRequired(
                    layer: provider,
                    isVisibleExecutionRoot: false,
                    preservesVisibleComposite: frameVisibleLayerIDs.contains(provider.id),
                    framePlan: framePlans[provider.id],
                    textureRegistry: textureRegistry,
                    dependencyRuntime: dependencyRuntime,
                    mainPass: mainPass,
                    commandBuffer: commandBuffer,
                    geometryProduct: imageTextures.geometryProducts[provider.id],
                    imagePipeline: imagePipeline,
                    executionTrace: executionTrace
                ) == true else { return nil }
                graphProviderLayerIDs.insert(provider.id)
                continue
            }
            let baseSource = baseMaterialTextureSelection(
                for: provider,
                imageTextures: imageTextures,
                readyProviderUsesAuthoredLayerColor:
                    baseMaterialReadyProviderUsesAuthoredLayerColor(
                        for: provider,
                        dynamicValues: frameContext.dynamicValues
                    )
            ).source
            let captureResult = captureRawDependencyProvider(layer: provider, source: baseSource,
                imageTextures: imageTextures, imagePipeline: imagePipeline, frameContext: frameContext,
                worldFrames: worldFramesByLayerID, cameraFrame: cameraFrame,
                parallax: parallaxConfiguration, viewportSize: viewportSize, mainPass: mainPass)

            // Same policy as the visible capture route: an ordinary miss is
            // localized by the consumer-side resolution, while a typed
            // identity rejection can only be seen here and aborts the prepass
            // so the caller stops on the claimed failure.
            if case let .invalid(reasonCode)? = captureResult {
#if DEBUG
                executionTrace?.recordRouteOperation(
                    layerID: provider.id,
                    origin: Self.effectExecutionOrigin(
                        for: provider.contentKind
                    ),
                    operation: "named-provider-capture",
                    outcome: .failed(reasonCode: reasonCode)
                )
#endif

                imageCompositor.recordResolvedMaterialFramePreflightFailure(
                    reasonCode
                )
                return nil
            }
        }
        return graphProviderLayerIDs
    }
}
