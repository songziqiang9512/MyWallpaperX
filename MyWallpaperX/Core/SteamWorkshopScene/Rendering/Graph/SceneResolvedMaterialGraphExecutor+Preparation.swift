import CoreGraphics
import Foundation
import Metal
import simd

nonisolated extension SceneResolvedMaterialGraphExecutor {
    nonisolated enum StagePreparationResult {
        case prepared
        case placement(SceneResolvedMaterialPassEncoder.PreparedPass)
        case passthrough(StagePassthrough)
        case failure(Failure)
    }

    nonisolated enum StagePassthrough {
        case activation(reasonCode: String, bypassProven: Bool)
        case visualFailure(reasonCode: String, boundedDetail: String?, rejection: Failure)
    }

    /// Prepare raw material output in the original pair. It samples the same
    /// main attachment only when this graph is encoded at its authored boundary.
    func prepareFramebufferSourceMaterial(
        _ source: SceneResolvedMaterialRuntimeBridge.FramebufferSourceMaterial,
        layerID: Int, sourceTexture: MTLTexture, target: MTLTexture,
        frame: SceneResolvedMaterialFrameSnapshot,
        frameInputs: SceneResolvedMaterialRuntimeBridge.FrameInputs,
        executionTrace: SceneEffectExecutionFrameTrace? = nil
    ) -> Result<(
        pass: SceneResolvedMaterialPassEncoder.PreparedPass,
        representation: SceneShaderColorRepresentation
    ), Failure> {
        guard case .capturedMain = source.material.outputDomain,
              source.material.pixelFormat == target.pixelFormat,
              source.source.publication.candidate.texture === sourceTexture,
              source.source.isCompleteSceneBackground(
                consumerLayerID: layerID, frameEpoch: frame.textureRegistrySnapshot.frameEpoch
              ), let inputFrame = frame.overlayingSceneBackground(
                consumerLayerID: layerID, resource: source.source
              ) else { return .failure(.captureRejected) }
        // The public quad ABI supplies target pixels; canonical geometry is a
        // unit card. Preserve its world footprint even after pool downsampling.
        let pixelsToUnit = simd_float4x4(diagonal: SIMD4(
            1 / Float(target.width), 1 / Float(target.height), 1, 1
        ))
        let input = inputFrame.finalizationInput(
            layerID: layerID,
            renderSize: CGSize(width: target.width, height: target.height),
            modelViewProjection: frameInputs.effectOutputModelViewProjection * pixelsToUnit,
            layerModelMatrix: source.unitModelMatrix * pixelsToUnit,
            effectOutputModelViewProjection: frameInputs.effectOutputModelViewProjection,
            effectUnitModelMatrix: source.unitModelMatrix,
            effectTextureProjectionMatrixInverse: frameInputs.effectTextureProjectionMatrixInverse
        )
        let program: SceneResolvedMaterialProgram
        switch source.material.bindFrame(input) {
        case let .success(value): program = value
        case let .failure(failure):
            return .failure(.sourceMaterialFinalizerRejected(failure))
        }
        guard program.textureSlots.first??.registryIdentity == .sceneBackground(layerID)
        else { return .failure(.captureRejected) }
#if DEBUG
        var pass: SceneResolvedMaterialPassEncoder.PreparedPass
#else
        let pass: SceneResolvedMaterialPassEncoder.PreparedPass
#endif
        switch materialEncoder.prepareResult(program: program, target: target) {
        case let .success(value): pass = value
        case let .failure(failure):
            return .failure(.sourceMaterialPassPreparationRejected(
                programKey: program.preparedShader.cacheKey, failure: failure
            ))
        }
        guard case let .color(.resolved(representation)) = pass.storedContent,
              representation != .independentAlphaSignal else {
            return .failure(.sourceMaterialPassPreparationRejected(
                programKey: program.preparedShader.cacheKey,
                failure: .fragmentOutputRejected
            ))
        }
#if DEBUG
        if executionTrace?.isCompositionSelected == true {
            pass.observeComposition(program: program, layerID: layerID)
        }
#endif
        return .success((pass, representation))
    }

    func prepare(
        stageIndex: Int,
        transition: State.Transition,
        graph: Graph,
        pairStep: Pair.EffectStep,
        stageCapability:
            SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability,
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        lease: SceneGraphRenderTargetLease,
        frame: SceneResolvedMaterialFrameSnapshot,
        namedDependencyTextures: inout SceneFrameTextureRegistrySnapshot?,
        frameInputs: SceneResolvedMaterialRuntimeBridge.FrameInputs,
        terminalReplayTarget: MTLTexture?,
        terminalReplayBlendMode: Int,
        terminalReplayIsOptional: Bool,
        captureForMaterial: SceneGraphResourcePassEncoder.PreparedCommand?,
        executionTrace: SceneEffectExecutionFrameTrace?,
        terminalMaterialReplay: inout SceneResolvedMaterialPassEncoder.PreparedPass?,
        visualFailureSnapshot: VisualFailureSnapshot,
        pair: inout PairAtom,
        publications: inout [Graph.TextureIdentity: SceneFrameTextureResource],
        historyReadPublications: [Graph.TextureIdentity: SceneFrameTextureResource],
        commands: inout [Command]
    ) -> StagePreparationResult {
        if let activation = stageCapability.execution.activationPolicy {
            let effect = stageCapability.product.graph.effects[0].key
            let decision = frameInputs.stageActivationDecisions[effect] ?? activation.evaluate(
                dynamicValues: frameInputs.dynamicValues,
                pointerIsInside: frameInputs.pointerIsInside
            )
#if DEBUG
            recordTypedUserPropertyBoolActivationPublication(
                activation: activation,
                decision: decision,
                graph: graph,
                frameInputs: frameInputs
            )
#endif
            switch decision {
            case .active:
                break
            case let .inactive(reasonCode):
                guard stageCapability.supportsEffectEntryPassthrough else {
                    // Optional visibility must not drop the whole frame. Keep
                    // this effect executed until its bypass is provable.
                    break
                }
                return .passthrough(.activation(reasonCode: reasonCode, bypassProven: true))
            case let .rejected(reasonCode):
                return .passthrough(.visualFailure(reasonCode: reasonCode,
                    boundedDetail: nil, rejection: .graphStructureRejected))
            }
        }
        if case let .initiallyInactivePassthrough(reasonCode) = stageCapability.execution {
            return .passthrough(.activation(reasonCode: reasonCode, bypassProven: false))
        }
        if case let .visualFailurePassthrough(reasonCode) = stageCapability.execution {
            return .passthrough(.visualFailure(reasonCode: reasonCode,
                boundedDetail: nil, rejection: .graphStructureRejected))
        }
        let dependencyInputs = frameInputs.dependencyEffects
        let dependencyFrame: SceneResolvedMaterialFrameSnapshot
        if dependencyInputs.isEmpty {
            dependencyFrame = frame
        } else {
            var textures: SceneFrameTextureRegistrySnapshot
            if let namedDependencyTextures {
                textures = namedDependencyTextures
            } else {
                textures = frame.textureRegistrySnapshot
                for dependency in dependencyInputs {
                    guard dependency.frameEpoch > 0, dependency.frameEpoch == textures.frameEpoch,
                          let resource = dependency.reservedMaterialResource,
                          let replacement = textures.overlayingNamedLayerTarget(
                            dependency.namedReference, resource: resource
                          ) else { return .failure(.graphPublicationRejected) }
                    textures = replacement
                }
                // The same input and base are used by later active stages of this prepare.
                if stageIndex + 1 < capability.stages.count {
                    namedDependencyTextures = textures
                }
            }
            guard let replacement = frame.replacingTextureSnapshot(textures) else {
                return .failure(.graphPublicationRejected)
            }
            dependencyFrame = replacement
        }
        let preparedExecution = lease.table.capabilityID == nil ? nil : lease.table.preparedExecution
        let nodes = preparedExecution?.nodesByIndex ?? Dictionary(uniqueKeysWithValues: graph.nodes.map {
            ($0.nodeIndex, $0)
        })
        let pairNodes = preparedExecution?.pairNodesByIndex ?? Dictionary(uniqueKeysWithValues: pairStep.nodes.map {
            ($0.nodeIndex, $0)
        })
        for intent in transition.transaction.intents {
            switch intent {
            case let .initialize(identity, resource, reason):
                guard let target = lease.texturesByToken[resource.token],
                      let initialization = initialization(reason),
                      let prepared = resourceEncoder?.prepareInitialization(
                          target: target,
                          clear: initialization.clear
                      ), let publication = framebufferResource(
                          lease: lease,
                          identity: identity,
                          resource: resource,
                          content: initializationContent(
                              format: resource.descriptor.format,
                              identity: identity,
                              graph: graph,
                              capability: capability,
                              representation: initialization.representation
                          )
                      ) else { return .failure(.resourceCommandRejected) }
                if case let .materialFunctionClear(
                    _, invocationOrdinal, targetOrdinal
                ) = reason {
                    commands.append(.functionClear(
                        prepared,
                        invocationOrdinal: invocationOrdinal,
                        targetOrdinal: targetOrdinal
                    ))
                } else {
                    commands.append(.resource(prepared))
                }
                publications[identity] = publication

            case let .material(nodeIndex, ordinal, bindings, fboTarget):
                guard let node = nodes[nodeIndex],
                      let pairNode = pairNodes[nodeIndex],
                      pairNode.currentMemberBeforeNode == pair.member,
                      validate(
                          bindings: bindings,
                          node: node,
                          preparedBindings: preparedExecution?.framebufferBindingsByNode[nodeIndex],
                          pair: pair,
                          publications: publications,
                          historyReadPublications: historyReadPublications
                      ), let target = materialTarget(
                          pairNode: pairNode,
                          fboTarget: fboTarget,
                          pair: pair,
                          lease: lease
                      ), let material = capability.material(for: node) else {
                    return .failure(.graphStructureRejected)
                }
                var materialPublications: [Graph.TextureIdentity: SceneFrameTextureResource] = [:]
                for binding in node.bindings {
                    if let reduced = bindings.first(where: { $0.identity == binding.texture }),
                       let prior = historyReadPublications[binding.texture],
                       publication(prior, matches: reduced.resource, identity: binding.texture) {
                        materialPublications[binding.texture] = prior
                    } else {
                        materialPublications[binding.texture] = publications[binding.texture]
                    }
                }
                materialPublications[pairStep.inputIdentity] = publications[pairStep.inputIdentity]
                guard let overlaid = dependencyFrame.overlayingGraphResources(
                    materialPublications
                ) else {
                    return .failure(.graphPublicationRejected)
                }
                let authoredGeometry = frameInputs.directDrawSourceMaterialKey
                    == .init(effect: node.effect, nodeIndex: node.nodeIndex)
                    ? frameInputs.directDrawGeometry : nil
                if let authoredGeometry {
                    guard authoredGeometry.frameIndex == overlaid.frameIndex,
                          authoredGeometry.generation == overlaid.dynamicGeneration else {
                        return .failure(.graphStructureRejected)
                    }
                }
                let finalized = material.bindFrame(
                    overlaid.finalizationInput(
                        layerID: node.effect.layerID,
                        renderSize: CGSize(width: target.width, height: target.height),
                        modelViewProjection: authoredGeometry?.captureModelViewProjection
                            ?? Self.fullTargetMVP(target),
                        layerModelMatrix: frameInputs.layerModelMatrix,
                        effectOutputModelViewProjection:
                            frameInputs.effectOutputModelViewProjection,
                        effectUnitModelMatrix: frameInputs.effectUnitModelMatrix,
                        effectTextureProjectionMatrixInverse:
                            frameInputs.effectTextureProjectionMatrixInverse,
                        effectDrawAlpha: frameInputs.effectDrawAlpha,
                        effectDrawColor: frameInputs.effectDrawColor,
                        implicitFramebufferIdentity: pairStep.inputIdentity,
                        vertexCoordinates: authoredGeometry?.coordinates ?? .unit,
                        vertexInputSize: authoredGeometry?.vertexInputSize
                    )
                )
                let program: SceneResolvedMaterialProgram
                switch finalized {
                case let .success(value):
                    program = value
                case let .failure(failure):
#if DEBUG
                    if failure.code == .colorContractUnproven {
                        NSLog(
                            "MWX DEBUG SCENE: phase=material-finalize-color layer=%d effect=%d details=%@",
                            node.effect.layerID,
                            node.effect.effectIndex,
                            failure.boundedDetails.joined(separator: " | ")
                        )
                    }
#endif
                    let rejection = Failure.materialFinalizerRejected(
                        stageIndex: stageIndex,
                        effect: node.effect,
                        nodeIndex: nodeIndex,
                        materialOrdinal: ordinal,
                        failure: failure
                    )
                    let visualFallbackReasonCode: String? = {
                        guard let fallback = failure.effectLocalVisualFallback,
                              let slot = failure.slot else { return nil }
                        let proven: Bool
                        switch fallback {
                        case .assetUnavailable, .namedProviderUnavailable:
                            proven = true
                        case .optionalTextureUnavailable,
                             .optionalTexturePurposeMismatch,
                             .optionalTextureContentMismatch,
                             .optionalTextureSamplingUnresolved:
                            proven = material.effectLocalFailureSlots.optionalTexture.contains(slot)
                        case .sceneEnvironmentUnavailable:
                            proven = material.effectLocalFailureSlots.sceneEnvironment.contains(slot)
                        case .systemProviderPending,
                             .systemProviderUnavailable,
                             .systemProviderPurposeMismatch,
                             .systemProviderSamplingUnresolved:
                            proven = material.effectLocalFailureSlots.systemProvider.contains(slot)
                        }
                        return proven ? fallback.rawValue : nil
                    }()
                    let reasonCode: String
                    if let visualFallbackReasonCode {
                        reasonCode = visualFallbackReasonCode
                    } else if failure.phase == .color,
                              failure.code == .colorContractUnproven {
                        reasonCode = "material-finalizer-color-contract"
                    } else if failure.phase == .invariant,
                              failure.code == .variantSelectionKeyInvariant {
                        // The launch envelope's optional-bit enumeration may
                        // disagree with a concrete frame's provider readiness
                        // (e.g. a dependency publication that only exists per
                        // frame). That drift is a bounded frame-time visual
                        // condition: fail this effect soft instead of
                        // rejecting the whole graph transaction.
                        reasonCode = "material-variant-selection-key-unstable"
                    } else {
                        guard failure.phase == .uniform else {
                            return .failure(rejection)
                        }
                        switch failure.code {
                        case .hostUniformInputUnavailable:
                            reasonCode =
                                "material-finalizer-host-input-unavailable"
                        case .dynamicUniformBindingInvalid:
                            reasonCode =
                                "material-finalizer-dynamic-uniform-binding"
                        case .staticUniformBindingInvalid:
                            reasonCode =
                                "material-finalizer-static-uniform-binding"
                        case .hostUniformDeclarationConflict:
                            reasonCode =
                                "material-finalizer-host-uniform-declaration-conflict"
                        default:
                            return .failure(rejection)
                        }
                    }
                    return .passthrough(.visualFailure(
                        reasonCode: reasonCode,
                        boundedDetail: failure.boundedDetails.first,
                        rejection: rejection
                    ))
                }
                let placementMVP = frameInputs.terminalReplayModelViewProjection
                    ?? frameInputs.effectOutputModelViewProjection
                if let terminalReplayTarget, !capability.placementTails.isEmpty,
                   !capability.terminalReadsCurrentAttachment
                    || placementMVP == frameInputs.effectOutputModelViewProjection,
                   case let .success(replay) = materialEncoder.prepareTerminalReplay(
                       program: program,
                       target: terminalReplayTarget,
                       unitModelViewProjection: placementMVP,
                       blendMode: terminalReplayBlendMode,
                       readsCurrentAttachment: capability.terminalReadsCurrentAttachment
                   ) {
#if DEBUG
                    recordPreparedMaterialDiagnostics(program, node: node, nodeIndex: nodeIndex,
                        frame: frame, frameInputs: frameInputs)
                    var observed = replay
                    observed.placementEffectGeneration = transition.transaction.effectGeneration
                    if executionTrace?.isCompositionSelected == true {
                        observed.observeComposition(program: program, layerID: node.effect.layerID,
                            effectIndex: node.effect.effectIndex, nodeIndex: nodeIndex, materialOrdinal: ordinal,
                            dependencyEffects: dependencyInputs)
                    }
                    return .placement(observed)
#else
                    return .placement(replay)
#endif
                }
                let captured = authoredGeometry == nil && fboTarget == nil
                    ? captureForMaterial.flatMap { prepareCapturedMaterial(program: program,
                        material: material, capture: $0, target: target) } : nil
                guard let passPreparation = captured.map({ .success($0.1) })
                    ?? prepareMaterialPass(program: program, material: material, target: target,
                        descriptor: fboTarget?.resource.descriptor, preserveTarget: node.preservesUnwrittenPixels == true,
                        partialCoverage: authoredGeometry != nil) else {
                    return .failure(.graphStructureRejected)
                }
                guard case let .success(prepared) = passPreparation else {
                    guard case let .failure(failure) = passPreparation else {
                        return .failure(.materialPassEncoderRejected)
                    }
                    let rejection = Failure.materialPassPreparationRejected(
                        stageIndex: stageIndex,
                        nodeIndex: nodeIndex,
                        materialOrdinal: ordinal,
                        programKey: program.preparedShader.cacheKey,
                        failure: failure
                    )
                    guard let reasonCode = failure.effectLocalPreEncodeReasonCode else {
                        return .failure(rejection)
                    }
                    return .passthrough(.visualFailure(
                        reasonCode: reasonCode,
                        boundedDetail: nil,
                        rejection: rejection
                    ))
                }
#if DEBUG
                var observedPass = prepared
                if executionTrace?.isCompositionSelected == true {
                    observedPass.observeComposition(program: program, layerID: node.effect.layerID,
                        effectIndex: node.effect.effectIndex, nodeIndex: nodeIndex, materialOrdinal: ordinal,
                        dependencyEffects: dependencyInputs)
                }
#else
                let observedPass = prepared
#endif
                commands.append(captured.map { .capturedMaterial($0.0, observedPass) } ?? .material(observedPass))
                // The executor selects the last successful material and keeps
                // any input that later passthrough commands would overwrite.
                if let terminalReplayTarget, capability.placementTails.isEmpty,
                   prepared.fragmentOutput == .opaque
                    || prepared.fragmentOutput == .premultipliedAlpha
                    || prepared.fragmentOutput == .straightAlpha {
                    switch materialEncoder.prepareTerminalReplay(
                        program: program,
                        target: terminalReplayTarget,
                        unitModelViewProjection:
                            frameInputs.terminalReplayModelViewProjection
                                ?? frameInputs.effectOutputModelViewProjection,
                        blendMode: terminalReplayBlendMode,
                        readsCurrentAttachment: capability.terminalReadsCurrentAttachment,
                        terminalSamples: capability.sourceRoute == .capturedLayerTexture
                            && authoredGeometry == nil ? terminalSamples : 1
                    ) {
                    case let .success(replay):
#if DEBUG
                        var observedReplay = replay
                        if executionTrace?.isCompositionSelected == true {
                            observedReplay.observeComposition(program: program, layerID: node.effect.layerID,
                                effectIndex: node.effect.effectIndex, nodeIndex: nodeIndex, materialOrdinal: ordinal,
                                dependencyEffects: dependencyInputs)
                        }
#else
                        let observedReplay = replay
#endif
                        terminalMaterialReplay = observedReplay
                    case let .failure(failure):
                        if capability.sourceRoute == .capturedMainTargetTexture
                            || (terminalReplayIsOptional
                                && failure.effectLocalPreEncodeReasonCode != nil) {
                            // This optional density entry must not revoke the
                            // already-prepared ordinary graph on unsupported PSO/ABI.
                            terminalMaterialReplay = nil
                            break
                        }
                        return .failure(.materialPassPreparationRejected(
                            stageIndex: stageIndex,
                            nodeIndex: nodeIndex,
                            materialOrdinal: ordinal,
                            programKey: program.preparedShader.cacheKey,
                            failure: failure
                        ))
                    }
                }
#if DEBUG
                recordPreparedMaterialDiagnostics(program, node: node, nodeIndex: nodeIndex,
                    frame: frame, frameInputs: frameInputs)
#endif

                if let fboTarget {
                    guard let publication = framebufferResource(
                        lease: lease,
                        identity: fboTarget.identity,
                        resource: fboTarget.resource,
                        content: prepared.storedContent
                    ) else {
                        return .failure(.graphPublicationRejected)
                    }
                    publications[fboTarget.identity] = publication
                } else {
                    guard let identity = node.target,
                          let member = pairNode.fullFrameWriteMember else {
                        return .failure(.graphStructureRejected)
                    }
                    guard let fragmentOutput = prepared.fragmentOutput
                        ?? (prepared.storedContent == .data
                            ? pair.representation : nil) else {
                        return .failure(.graphStructureRejected)
                    }
                    guard let generation = nextPairGeneration() else {
                        return .failure(.contentGenerationOverflow)
                    }
                    guard let publication = pairResource(
                        lease: lease,
                        identity: identity,
                        member: member,
                        generation: generation,
                        representation: fragmentOutput,
                        content: prepared.storedContent
                    ) else {
                        return .failure(.graphPublicationRejected)
                    }
                    publications[identity] = publication
                    if pairNode.rotatesAfterNode {
                        guard let input = pairResource(
                            lease: lease,
                            identity: pairStep.inputIdentity,
                            member: member,
                            generation: generation,
                            representation: fragmentOutput,
                            content: prepared.storedContent
                        ) else {
                            return .failure(.graphPublicationRejected)
                        }
                        publications[pairStep.inputIdentity] = input
                        pair = .init(
                            member: member,
                            resource: input,
                            representation: fragmentOutput
                        )
                    }
                }

            case let .copy(
                _, _, source, sourceResource, target, targetResource
            ):
                guard validateCommand(
                    kind: .copy,
                    source: source,
                    sourceResource: sourceResource,
                    target: target,
                    targetResource: targetResource,
                    publications: publications
                ), let sourcePublication = publications[source],
                      let content = storableContent(sourcePublication),
                      let sourceTexture = lease.texturesByToken[sourceResource.token],
                      let targetTexture = lease.texturesByToken[targetResource.token],
                      let prepared = resourceEncoder?.prepareCopy(
                          source: sourceTexture,
                          target: targetTexture
                      ), let publication = framebufferResource(
                          lease: lease,
                          identity: target,
                          resource: targetResource,
                          content: content
                      ) else { return .failure(.resourceCommandRejected) }
                commands.append(.resource(prepared))
                publications[target] = publication

            case let .swap(
                _, _, source, sourceResource, target, targetResource
            ):
                guard validateCommand(
                    kind: .swap,
                    source: source,
                    sourceResource: sourceResource,
                    target: target,
                    targetResource: targetResource,
                    publications: publications
                ), let sourcePublication = publications[source],
                      let targetPublication = publications[target],
                      let newSource = targetPublication.rewrappedForGraphIdentity(source),
                      let newTarget = sourcePublication.rewrappedForGraphIdentity(target)
                else { return .failure(.resourceCommandRejected) }
                publications[source] = newSource
                publications[target] = newTarget
            }
        }

        guard let final = publications[pairStep.outputIdentity],
              let representation = representation(final)
                ?? (final.publication.candidate.content == .data
                    ? pair.representation : nil),
              final.publication.texture === pairTexture(
                  lease: lease,
                  member: pairStep.outputMember
              ) else {
            return .failure(.graphPublicationRejected)
        }
        // The boundary output is the next stage's pair atom even when the
        // authored node leaves `compose` unset. Re-anchor the atom from the
        // validated publication so member identity follows the graph plan,
        // while retaining the data provider's non-color content separately.
        pair = .init(
            member: pairStep.outputMember,
            resource: final,
            representation: representation
        )
        return .prepared
    }

    private func validate(
        bindings: [State.MaterialBinding],
        node: Graph.Node,
        preparedBindings: [Graph.Binding]?,
        pair: PairAtom,
        publications: [Graph.TextureIdentity: SceneFrameTextureResource],
        historyReadPublications: [Graph.TextureIdentity: SceneFrameTextureResource]
    ) -> Bool {
        let expected = preparedBindings ?? node.bindings.filter { $0.texture.kind == .framebuffer }
            .sorted { ($0.slot ?? Int.max) < ($1.slot ?? Int.max) }
        guard expected.count == bindings.count else { return false }
        for (authored, reduced) in zip(expected, bindings) {
            guard authored.slot == reduced.slot,
                  authored.texture == reduced.identity,
                  bindingPublication(
                      for: reduced,
                      publications: publications,
                      historyReadPublications: historyReadPublications
                  ) != nil else { return false }
        }
        return node.bindings.allSatisfy { binding in
            switch binding.texture.kind {
            case .framebuffer:
                return true
            case .layerSource, .effectOutput:
                guard let resource = publications[binding.texture] else { return false }
                return resource.resourceGeneration == pair.resource.resourceGeneration
                    && resource.publication.texture
                        === pair.resource.publication.texture
            case .unresolved:
                return false
            }
        }
    }

    private func materialTarget(
        pairNode: Pair.NodeStep,
        fboTarget: State.MaterialTarget?,
        pair: PairAtom,
        lease: SceneGraphRenderTargetLease
    ) -> MTLTexture? {
        if let fboTarget {
            return lease.texturesByToken[fboTarget.resource.token]
        }
        guard let member = pairNode.fullFrameWriteMember,
              member == pair.member.opposite else { return nil }
        return pairTexture(lease: lease, member: member)
    }

    private func validateCommand(
        kind: Graph.NodeKind,
        source: Graph.TextureIdentity,
        sourceResource: State.VersionedResource,
        target: Graph.TextureIdentity,
        targetResource: State.VersionedResource,
        publications: [Graph.TextureIdentity: SceneFrameTextureResource]
    ) -> Bool {
        guard publication(
            publications[source], matches: sourceResource, identity: source
        ) else { return false }
        if kind == .swap {
            guard publication(
                publications[target], matches: targetResource, identity: target
            ) else { return false }
        } else {
            guard targetResource.contentGeneration > 0 else { return false }
        }
        return true
    }

    func framebufferResource(
        lease: SceneGraphRenderTargetLease,
        identity: Graph.TextureIdentity,
        resource: State.VersionedResource,
        representation: SceneShaderColorRepresentation
    ) -> SceneFrameTextureResource? {
        framebufferResource(
            lease: lease,
            identity: identity,
            resource: resource,
            content: .color(.resolved(representation))
        )
    }

    func framebufferResource(
        lease: SceneGraphRenderTargetLease,
        identity: Graph.TextureIdentity,
        resource: State.VersionedResource,
        content: SceneTextureContent
    ) -> SceneFrameTextureResource? {
        guard case let .success(publication) = lease.graphResource(
            for: identity,
            versionedResource: resource,
            storedContent: content
        ) else { return nil }
        return publication
    }

    private func initializationContent(
        format: SceneGraphRenderTargetPlan.TextureFormat,
        identity: Graph.TextureIdentity,
        graph: Graph,
        capability:
            SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        representation: SceneShaderColorRepresentation
    ) -> SceneTextureContent {
        switch format {
        case .r8: return .scalarRedUnorm
        case .rg88: return .redGreenUnorm
        case .r16f: return .scalarRedFloat16
        case .rg1616f: return .redGreenFloat16
        case .rgbaBackbuffer, .rgba16f:
            return .color(.resolved(
                capability.graphFramebufferColorRepresentations[identity]
                    ?? representation
            ))
        case .rgba8888:
            let isPreservedData = graph.nodes.contains { node in
                node.target == identity
                    && capability.material(for: node)?.attachmentStorage
                        == .preservedRGBAUnorm
            }
            return isPreservedData
                ? .data
                : .color(.resolved(
                    capability.graphFramebufferColorRepresentations[identity]
                        ?? representation
                ))
        }
    }

    private func bindingPublication(
        for binding: State.MaterialBinding,
        publications: [Graph.TextureIdentity: SceneFrameTextureResource],
        historyReadPublications: [Graph.TextureIdentity: SceneFrameTextureResource]
    ) -> SceneFrameTextureResource? {
        if let current = publications[binding.identity],
           publication(current, matches: binding.resource, identity: binding.identity) {
            return current
        }
        if let prior = historyReadPublications[binding.identity],
           publication(prior, matches: binding.resource, identity: binding.identity) {
            return prior
        }
        return nil
    }

    private func publication(
        _ publication: SceneFrameTextureResource?,
        matches resource: State.VersionedResource,
        identity: Graph.TextureIdentity
    ) -> Bool {
        guard let publication,
              SceneGraphRenderTargetLease.graphSamplingMatches(
                  publication,
                  descriptor: resource.descriptor
              ),
              publication.publication.requestIdentity == .graph(identity),
              publication.resourceGeneration == resource.contentGeneration,
              case let .provider(.graph(_, token)) =
                publication.publication.candidate.identity else { return false }
        return token == resource.token.rawValue
    }

}

#if DEBUG
nonisolated extension SceneResolvedMaterialGraphExecutor {
    func attachCompositionObservation(to graph: inout PreparedGraph,
                                     trace: SceneEffectExecutionFrameTrace?, layerID: Int) {
        guard let trace, trace.isCompositionSelected else { return }
        func observed(_ command: Command, effectIndex: Int?) -> Command {
            switch command {
            case var .material(pass):
                pass.compositionTrace = trace
                return .material(pass)
            case let .capturedMaterial(originalCapture, originalPass):
                var capture = originalCapture
                var pass = originalPass
                capture.compositionTrace = trace
                capture.compositionLayerID = layerID
                pass.compositionTrace = trace
                return .capturedMaterial(capture, pass)
            case var .resource(command):
                command.compositionTrace = trace
                command.compositionLayerID = layerID
                command.compositionEffectIndex = effectIndex
                return .resource(command)
            case let .functionClear(original, invocation, target):
                var command = original
                command.compositionTrace = trace
                command.compositionLayerID = layerID
                command.compositionEffectIndex = effectIndex
                return .functionClear(command, invocationOrdinal: invocation, targetOrdinal: target)
            }
        }
        graph.sourceCommand = graph.sourceCommand.map { observed($0, effectIndex: nil) }
        for index in graph.stages.indices {
            let effectIndex = graph.stages[index].effect.effectIndex
            graph.stages[index].commands = graph.stages[index].commands.map { observed($0, effectIndex: effectIndex) }
        }
        graph.terminalMaterialReplay?.compositionTrace = trace
    }
}
#endif
