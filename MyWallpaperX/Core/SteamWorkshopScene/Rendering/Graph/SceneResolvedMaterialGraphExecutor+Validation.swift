import Metal
import simd

nonisolated extension SceneResolvedMaterialGraphExecutor {
    nonisolated struct HistoryContext {
        let rehydration: [State.PhysicalToken: State.PhysicalToken]
        let commands: [SceneGraphResourcePassEncoder.PreparedCommand]
        let reads: [Graph.TextureIdentity: SceneFrameTextureResource]
        /// A descriptor-changing reprepare preserves the logical swap
        /// permutation but intentionally starts the new storage transparent.
        let discardsPreviousContent: Bool
    }

    func validate(
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        leases: [SceneGraphRenderTargetLease],
        token: SceneResolvedMaterialExecutionCapabilityCatalog.Token? = nil,
        materialFunctionTargetsByEffect: [
            Graph.EffectKey: Set<Graph.TextureIdentity>
        ] = [:]
    ) -> Bool {
        let products = capability.admittedProducts
        let pairPlan = capability.pairPlan
        guard !products.isEmpty,
              products.count == pairPlan.effects.count,
              leases.count == products.count,
              pairPlan.layerID == capability.layerID,
              pairPlan.terminalMember == Pair.fixedTerminalMember,
              let first = leases.first,
              first.generation > 0,
              first.fullFramePair.first != first.fullFramePair.second,
              let zero = first.texturesByToken[first.fullFramePair.first],
              let one = first.texturesByToken[first.fullFramePair.second],
              zero === first.table.fullFramePair.first,
              one === first.table.fullFramePair.second else { return false }
        for index in products.indices {
            let graph = products[index].graph
            let step = pairPlan.effects[index]
            let lease = leases[index]
            let role: SceneAuthoredEffectInputRole = index == 0
                ? .layerSource : .priorEffectOutput
            let expectedMatchesStoredPlan: Bool
            if let prepared = lease.table.preparedExecution,
               let preparedID = lease.table.capabilityID {
                // The immutable plan was made from this admitted capability.
                // Actual frame allocation, pair textures and publications are
                // checked below and at their consumers.
                guard preparedID == token?.capabilityID else { return false }
                expectedMatchesStoredPlan = prepared.materialFunctionTargets
                    == (materialFunctionTargetsByEffect[step.effect] ?? [])
            } else {
                let currentInputsDigest = SceneGraphRenderTargetPlan.makeInputsDigest(
                    inputRole: role,
                    inputWidth: lease.table.plan.inputExtent.width,
                    inputHeight: lease.table.plan.inputExtent.height,
                    scaledFramebufferBase: lease.table.plan.scaledFramebufferBase,
                    materialFunctionTargets:
                        materialFunctionTargetsByEffect[step.effect] ?? [],
                    backbufferFormat: lease.table.plan.backbufferFormat
                )
                if lease.table.makeInputsDigest == currentInputsDigest {
                    expectedMatchesStoredPlan = true
                } else {
                    let targetPlanResult = SceneGraphRenderTargetPlan.make(
                        graph: graph,
                        inputRole: index == 0 ? .layerSource : .priorEffectOutput,
                        inputWidth: lease.table.plan.inputExtent.width,
                        inputHeight: lease.table.plan.inputExtent.height,
                        scaledFramebufferBase: lease.table.plan.scaledFramebufferBase,
                        materialFunctionTargets:
                            materialFunctionTargetsByEffect[step.effect] ?? [],
                        backbufferFormat: lease.table.plan.backbufferFormat
                    )
                    switch targetPlanResult {
                    case let .success(expected):
                        expectedMatchesStoredPlan = expected == lease.table.plan
                    case .failure:
                        expectedMatchesStoredPlan = false
                    }
                }
            }
            guard graph.effects.count == 1,
                  graph.effects.first?.key == step.effect,
                  lease.table.plan.layerID == capability.layerID,
                  lease.table.plan.inputRole == role,
                  lease.table.plan.input == step.inputIdentity,
                  lease.table.plan.output == step.outputIdentity,
                  lease.generation == first.generation,
                  lease.fullFramePair.first == first.fullFramePair.first,
                  lease.fullFramePair.second == first.fullFramePair.second,
                  lease.table.fullFramePair.first === zero,
                  lease.table.fullFramePair.second === one,
                  expectedMatchesStoredPlan else { return false }
        }
        return true
    }

    func resolveMaterialFunctionInvocations(
        _ requests: [SceneGraphMaterialFunctionInvocationRequest],
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        leases: [SceneGraphRenderTargetLease],
        frameEpoch: UInt64
    ) -> Result<[
        Graph.EffectKey: [SceneGraphClearFunctionRegistry.ClearFunction]
    ], Failure> {
        guard capability.admittedProducts.count == leases.count else {
            return .failure(.functionInvocationTargetUnavailable)
        }
        guard !requests.isEmpty else { return .success([:]) }
        guard frameEpoch > 0 else { return .failure(.functionInvocationStaleFrame) }
        let indexed = Dictionary(grouping: capability.admittedProducts.indices, by: {
            capability.admittedProducts[$0].graph.effects.first?.key
        })
        var resolved: [
            Graph.EffectKey: [SceneGraphClearFunctionRegistry.ClearFunction]
        ] = [:]
        for request in requests {
            guard request.frameEpoch == frameEpoch else {
                return .failure(.functionInvocationStaleFrame)
            }
            guard let matches = indexed[request.effect], matches.count == 1,
                  let index = matches.first else {
                return .failure(.functionInvocationUnknownEffect)
            }
            let product = capability.admittedProducts[index]
            let lease = leases[index]
            guard let function = product.clearFunctions.function(
                named: request.functionName
            ) else {
                return .failure(.functionInvocationUnknownFunction)
            }
            guard !function.targets.isEmpty,
                  function.targets.allSatisfy({ identity in
                      identity.effect == request.effect
                          && identity.kind == .framebuffer
                          && lease.texture(for: identity) != nil
                  }) else {
                return .failure(.functionInvocationTargetUnavailable)
            }
            resolved[request.effect, default: []].append(function)
        }
        return .success(resolved)
    }

    func pairTexture(
        lease: SceneGraphRenderTargetLease,
        member: Pair.Member
    ) -> MTLTexture {
        member == .zero
            ? lease.table.fullFramePair.first
            : lease.table.fullFramePair.second
    }

    func pairResource(
        lease: SceneGraphRenderTargetLease,
        identity: Graph.TextureIdentity,
        member: Pair.Member,
        generation: UInt64,
        representation: SceneShaderColorRepresentation,
        content: SceneTextureContent? = nil
    ) -> SceneFrameTextureResource? {
        guard case let .success(resource) = lease.fullFrameResource(
            for: identity,
            member: member,
            contentGeneration: generation,
            fragmentColorRepresentation: .resolved(representation),
            content: content
        ) else { return nil }
        return resource
    }

    func activePlacementTail(
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        frameInputs: SceneResolvedMaterialRuntimeBridge.FrameInputs
    ) -> SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey? {
        guard !capability.placementTails.isEmpty else { return nil }
        let decisions = frameInputs.stageActivationDecisions
#if DEBUG
        if capturesExecutionDiagnostics {
            for stage in capability.stages where stage.supportsEffectEntryPassthrough {
                let effect = stage.product.graph.effects[0].key
                guard let decision = decisions[effect] else { continue }
                let state: String
                switch decision {
                case .active: state = "active"
                case .inactive: state = "inactive"
                case .rejected: state = "rejected"
                }
                let identity = "placement:\(effect.layerID):\(effect.effectIndex):\(effect.descriptorID):\(state)"
                typedUniformPublicationLock.lock()
                let inserted = typedUniformPublicationIdentities.insert(identity).inserted
                typedUniformPublicationLock.unlock()
                if inserted {
                    NSLog("MWX placement effect activation: layer=%d effect=%d descriptor=%@ decision=%@",
                          effect.layerID, effect.effectIndex, effect.descriptorID, state)
                }
            }
        }
#endif
        for stage in capability.stages.reversed() {
            let effect = stage.product.graph.effects[0].key
            if stage.supportsEffectEntryPassthrough,
               case .inactive? = decisions[effect] { continue }
            guard let tail = capability.placementTails[effect] else { return nil }
            let otherBackgroundIsActive = capability.sceneBackgroundRequirement?.consumers.contains {
                if $0.key == tail { return false }
                if case .inactive? = decisions[$0.key.effect] { return false }
                return true
            } == true
            return otherBackgroundIsActive ? nil : tail
        }
        return nil
    }

    /// A stage that may bypass this frame (inactive/rejected activation or a
    /// visual-failure plan) can discard the split's frame state; keep the
    /// seed copy on that frame so the committed history survives.
    func historySplitAllowed(
        capability: SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability,
        frameInputs: SceneResolvedMaterialRuntimeBridge.FrameInputs
    ) -> Bool {
        capability.stages.allSatisfy { stage in
            switch stage.execution {
            case let .resolved(_, activation):
                guard let activation else { return true }
                let effectKey = stage.product.graph.effects[0].key
                let decision = frameInputs.stageActivationDecisions[effectKey]
                    ?? activation.evaluate(
                        dynamicValues: frameInputs.dynamicValues,
                        pointerIsInside: frameInputs.pointerIsInside
                    )
                if case .active = decision { return true }
                return false
            case .visualFailurePassthrough, .initiallyInactivePassthrough:
                return false
            }
        }
    }

    func prepareHistoryContext(
        _ copies: [ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy],
        previous: State,
        previousResources: [Graph.TextureIdentity: SceneFrameTextureResource],
        lease: SceneGraphRenderTargetLease,
        graph: Graph,
        materialFunctionTargets: Set<Graph.TextureIdentity>,
        allowsHistorySplit: Bool,
        effectGeneration: UInt64,
        resetGeneration: UInt64
    ) -> HistoryContext? {
        let preservesPriorState = previous.effectGeneration == effectGeneration
            && previous.resetGeneration == resetGeneration
            && previous.allocationGeneration != nil
        guard preservesPriorState else {
            // A runtime material failure can drop this effect's committed state
            // while the allocator still plans seeds from its retained history
            // allocation. Without the previous mapping those seeds cannot be
            // rehydrated, so rebuild from the plan's first-frame initialization
            // and leave the stale seeds unencoded instead of dropping the frame.
            return .init(
                rehydration: [:],
                commands: [],
                reads: [:],
                discardsPreviousContent: !previousResources.isEmpty
            )
        }
        let readable = previous.logicalMapping.filter {
            $0.value.contentGeneration > 0
        }
        if readable.isEmpty {
            guard copies.isEmpty else { return nil }
            return .init(
                rehydration: [:],
                commands: [],
                reads: [:],
                discardsPreviousContent: false
            )
        }

        guard previousResources.count == readable.count,
              previousResources.allSatisfy({ identity, resource in
                  guard let versioned = readable[identity],
                        resource.isCompleteGraphResource,
                        SceneGraphRenderTargetLease.graphSamplingMatches(
                            resource,
                            descriptor: versioned.descriptor
                        ),
                        resource.publication.requestIdentity == .graph(identity),
                        resource.resourceGeneration == versioned.contentGeneration,
                        resource.publication.contentGeneration
                            == versioned.contentGeneration,
                        SceneGraphRenderTargetLease.textureMatches(
                            resource.publication.texture,
                            descriptor: versioned.descriptor
                        ), case let .provider(.graph(generation, token)) =
                            resource.publication.candidate.identity else { return false }
                  return generation == previous.allocationGeneration
                      && token == versioned.token.rawValue
              }) else { return nil }
        if previous.allocationGeneration == lease.generation {
            guard copies.isEmpty else { return nil }
            return .init(
                rehydration: [:],
                commands: [],
                reads: [:],
                discardsPreviousContent: false
            )
        }

        let previousDescriptors = previous.authoredResources.mapValues(\.descriptor)
        let nextResources = lease.framebufferAllocation.resources
        let nextDescriptors = nextResources.mapValues(\.descriptor)
        guard Set(previousDescriptors.keys) == Set(nextDescriptors.keys) else {
            return nil
        }
        if previousDescriptors != nextDescriptors {
            guard copies.isEmpty else { return nil }
            return .init(
                rehydration: [:],
                commands: [],
                reads: [:],
                discardsPreviousContent: true
            )
        }

        let expectedSources = Set(readable.values.map(\.token))
        let sourceTokens = copies.map(\.sourceToken)
        let targetTokens = copies.map(\.targetToken)
        guard copies.count == expectedSources.count,
              Set(sourceTokens) == expectedSources,
              Set(targetTokens).count == targetTokens.count else { return nil }
        let sourceTextures = Dictionary(uniqueKeysWithValues: copies.map {
            ($0.sourceToken, $0.sourceTexture)
        })
        guard readable.allSatisfy({ identity, resource in
            previousResources[identity]?.publication.texture
                === sourceTextures[resource.token]
        }) else { return nil }

        if allowsHistorySplit,
           materialFunctionTargets.isDisjoint(with: readable.keys),
           readable.keys.allSatisfy({
               previous.authoredResources[$0]?.descriptor.initialClear == nil
           }),
           readWriteSplitAdmitted(graph: graph, identities: Set(readable.keys)) {
            return .init(
                rehydration: [:],
                commands: [],
                reads: previousResources,
                discardsPreviousContent: false
            )
        }

        return prepareHistoryRehydration(copies, previous: previous, lease: lease)
    }

    func prepareHistoryRehydration(
        _ copies: [ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy],
        previous: State,
        lease: SceneGraphRenderTargetLease
    ) -> HistoryContext? {
        let oldDescriptors = Dictionary(uniqueKeysWithValues:
            previous.authoredResources.values.map { ($0.token, $0.descriptor) }
        )
        let newDescriptors = Dictionary(uniqueKeysWithValues:
            lease.framebufferAllocation.resources.values.map { ($0.token, $0.descriptor) }
        )
        var rehydration: [State.PhysicalToken: State.PhysicalToken] = [:]
        var commands: [SceneGraphResourcePassEncoder.PreparedCommand] = []
        for copy in copies {
            guard copy.sourceToken != copy.targetToken,
                  oldDescriptors[copy.sourceToken]
                    == newDescriptors[copy.targetToken],
                  lease.texturesByToken[copy.targetToken] === copy.targetTexture,
                  let prepared = resourceEncoder?.prepareCopy(
                      source: copy.sourceTexture,
                      target: copy.targetTexture
                  ), rehydration.updateValue(
                      copy.targetToken,
                      forKey: copy.sourceToken
                  ) == nil else { return nil }
            commands.append(prepared)
        }
        return .init(
            rehydration: rehydration,
            commands: commands,
            reads: [:],
            discardsPreviousContent: false
        )
    }

    func discardVisualFailure(
        _ transition: State.Transition,
        previous: State,
        previousResources: [Graph.TextureIdentity: SceneFrameTextureResource],
        history: inout HistoryContext,
        copies: [ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy],
        lease: SceneGraphRenderTargetLease,
        publications: inout [Graph.TextureIdentity: SceneFrameTextureResource],
        commands: inout [Command]
    ) -> State.Transition? {
        let wasSplit = !history.reads.isEmpty
        if wasSplit {
            guard let seeded = prepareHistoryRehydration(
                copies, previous: previous, lease: lease
            ) else { return nil }
            history = seeded
        }
        guard let discarded = State.discardingUncommittedVisualFailure(
            transition, previous: previous,
            historyRehydration: wasSplit ? history.rehydration : [:]
        ) else { return nil }
        if wasSplit {
            // The material never encoded its copy-back. Preserve the committed
            // contents in this frame's allocation only on the fallback path.
            guard publishRehydratedHistory(
                transition: discarded, previous: previous,
                previousResources: previousResources, history: history,
                lease: lease, publications: &publications
            ) else { return nil }
            commands.insert(contentsOf: history.commands.map(Command.resource), at: 0)
        }
        return discarded
    }

    func readWriteSplitAdmitted(
        graph: Graph,
        identities: Set<Graph.TextureIdentity>
    ) -> Bool {
        guard !identities.isEmpty else { return false }
        for identity in identities {
            var sawAccess = false
            var currentReadable = false
            var firstIsMaterialRead = false
            var restoredByCopy = false
            for node in graph.nodes {
                switch node.kind {
                case .material:
                    if node.target == identity { return false }
                    if node.bindings.contains(where: {
                        $0.texture == identity && $0.texture.kind == .framebuffer
                    }) {
                        if !sawAccess { firstIsMaterialRead = true }
                        sawAccess = true
                    }
                case .copy:
                    // A copy source reads the current mapping only; it is safe
                    // only after the author copy restored this identity.
                    if node.commandSource == identity {
                        guard currentReadable else { return false }
                        sawAccess = true
                    }
                    if node.commandTarget == identity {
                        currentReadable = true
                        sawAccess = true
                        restoredByCopy = true
                    }
                case .swap:
                    return false
                default:
                    break
                }
            }
            guard firstIsMaterialRead, restoredByCopy else { return false }
        }
        return true
    }

    func publishRehydratedHistory(
        transition: State.Transition,
        previous: State,
        previousResources: [Graph.TextureIdentity: SceneFrameTextureResource],
        history: HistoryContext,
        lease: SceneGraphRenderTargetLease,
        publications: inout [Graph.TextureIdentity: SceneFrameTextureResource]
    ) -> Bool {
        let readable = transition.transaction.mappingBefore.filter {
            $0.value.contentGeneration > 0
        }
        if !history.reads.isEmpty {
            guard history.commands.isEmpty,
                  Set(history.reads.keys) == Set(previousResources.keys) else {
                return false
            }
            return true
        }
        if history.discardsPreviousContent {
            return readable.isEmpty
        }
        guard Set(readable.keys) == Set(previousResources.keys) else {
            return readable.isEmpty && previousResources.isEmpty
        }
        for (identity, resource) in readable {
            guard let old = previous.logicalMapping[identity],
                  history.rehydration[old.token] == resource.token
                    || (history.rehydration[old.token] == nil
                        && old.token == resource.token),
                  let prior = previousResources[identity],
                  case let .success(published) = lease.graphResource(
                      for: identity,
                      versionedResource: resource,
                      storedContent: prior.publication.candidate.content
                  ) else { return false }
            publications[identity] = published
        }
        return true
    }

    func resources(
        matching mapping: [Graph.TextureIdentity: State.VersionedResource],
        from publications: [Graph.TextureIdentity: SceneFrameTextureResource]
    ) -> [Graph.TextureIdentity: SceneFrameTextureResource]? {
        let readable = mapping.filter { $0.value.contentGeneration > 0 }
        var result: [Graph.TextureIdentity: SceneFrameTextureResource] = [:]
        for (identity, versioned) in readable {
            guard let resource = publications[identity],
                  SceneGraphRenderTargetLease.graphSamplingMatches(
                      resource,
                      descriptor: versioned.descriptor
                  ),
                  resource.publication.requestIdentity == .graph(identity),
                  resource.resourceGeneration == versioned.contentGeneration,
                  case let .provider(.graph(_, token)) =
                    resource.publication.candidate.identity,
                  token == versioned.token.rawValue else { return nil }
            result[identity] = resource
        }
        return result
    }

    func historyTokens(
        _ stages: [PreparedStage]
    ) -> [Graph.EffectKey: Set<State.PhysicalToken>]? {
        var result: [Graph.EffectKey: Set<State.PhysicalToken>] = [:]
        for value in stages {
            let identities = value.transition.nextState.historyClosureIdentities
            guard Set(value.persistentResources.keys) == identities else {
                return nil
            }
            if !identities.isEmpty {
                result[value.effect] = Set(value.transition.nextState.logicalMapping
                    .filter { identities.contains($0.key) }
                    .map(\.value.token))
            }
        }
        return result
    }

    func initialization(
        _ reason: State.InitializationReason
    ) -> (clear: SceneGraphRenderTargetPlan.ClearColor,
          representation: SceneShaderColorRepresentation)? {
        let clear: SceneGraphRenderTargetPlan.ClearColor
        switch reason {
        case let .authoredClear(value): clear = value
        case .transparentHistorySeed, .materialFunctionClear:
            clear = .init(red: 0, green: 0, blue: 0, alpha: 0)
        }
        return (clear, .premultipliedAlpha)
    }

    func representation(
        _ resource: SceneFrameTextureResource
    ) -> SceneShaderColorRepresentation? {
        guard case let .color(.resolved(value)) =
                resource.publication.candidate.content else { return nil }
        return value
    }

    func storableContent(
        _ resource: SceneFrameTextureResource
    ) -> SceneTextureContent? {
        let content = resource.publication.candidate.content
        switch content {
        case .color(.resolved):
            return content
        case .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
             .redGreenFloat16, .data:
            return content
        case .color:
            return nil
        }
    }

    static func fullTargetMVP(_ target: MTLTexture) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(
            2 / Float(target.width), 2 / Float(target.height), 1, 1
        ))
    }
}

nonisolated extension SceneResolvedMaterialGraphExecutor.Failure {
    /// A color proof miss is an ordinary pre-encode visual failure. It may be
    /// localized by a caller that can independently prove a safe
    /// previous-current output; all identity, state, resource, and invariant
    /// finalizer failures remain hard rejections.
    var isColorContractVisualRejection: Bool {
        switch self {
        case let .materialFinalizerRejected(_, _, _, _, failure),
             let .sourceMaterialFinalizerRejected(failure):
            return failure.phase == .color
                && failure.code == .colorContractUnproven
        case .sourceMaterialPassPreparationRejected(_, .fragmentOutputRejected):
            return true
        default:
            return false
        }
    }

    var rawValue: String {
        switch self {
        case .invalidClaim: "invalid-claim"
        case .invalidFrame: "invalid-frame"
        case .invalidLease: "invalid-lease"
        case .stateRejected: "state-rejected"
        case .historyRejected: "history-rejected"
        case .graphPublicationRejected: "graph-publication-rejected"
        case .graphStructureRejected: "graph-structure-rejected"
        case let .materialFinalizerRejected(
            stageIndex, effect, nodeIndex, ordinal, failure
        ):
            "stage-\(stageIndex)-layer-\(effect.layerID)-effect-\(effect.effectIndex)-"
                + "descriptor-\(Self.descriptorDigest(effect.descriptorID))-"
                + "node-\(nodeIndex)-material-\(ordinal)-finalizer-"
                + "\(failure.phase.rawValue)-\(failure.code.rawValue)"
                + Self.detailSuffix(failure.boundedDetails.first)
        case let .sourceMaterialFinalizerRejected(failure):
            "source-finalizer-\(failure.phase.rawValue)-\(failure.code.rawValue)"
                + Self.detailSuffix(failure.boundedDetails.first)
        case let .sourceMaterialPassPreparationRejected(programKey, failure):
            "source-program-\(programKey.prefix(12))-pass-\(failure.code)-rejected"
        case .materialPassEncoderRejected: "material-pass-encoder-rejected"
        case let .materialPassPreparationRejected(
            stageIndex, nodeIndex, ordinal, programKey, failure
        ):
            "stage-\(stageIndex)-node-\(nodeIndex)-material-\(ordinal)-"
                + "program-\(programKey.prefix(12))-pass-\(failure.code)-rejected"
        case .resourceCommandRejected: "resource-command-rejected"
        case .functionInvocationStaleFrame: "function-invocation-stale-frame"
        case .functionInvocationUnknownEffect: "function-invocation-unknown-effect"
        case .functionInvocationUnknownFunction: "function-invocation-unknown-function"
        case .functionInvocationTargetUnavailable:
            "function-invocation-target-unavailable"
        case .functionClearEncodeRejected: "function-clear-encode-rejected"
        case .captureRejected: "capture-rejected"
        case .encodeRejected: "encode-rejected"
        case .contentGenerationOverflow: "content-generation-overflow"
        case .stalePreparation: "stale-preparation"
        }
    }

    private static func detailSuffix(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let characters = value.utf8.prefix(64).map { byte -> Character in
            switch byte {
            case 45, 46, 48 ... 57, 65 ... 90, 95, 97 ... 122:
                Character(UnicodeScalar(byte))
            default:
                "_"
            }
        }
        return "-detail-" + String(characters)
    }

    private static func descriptorDigest(_ value: String) -> String {
        String(SceneShaderStableDigest.hash(value).prefix(12))
    }
}
