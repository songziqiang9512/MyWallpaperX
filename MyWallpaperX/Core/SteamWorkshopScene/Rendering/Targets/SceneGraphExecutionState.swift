import Foundation

/// Pure authored-FBO state reduction for one admitted effect.
/// The layer full-frame pair is validated by `pairStep` but is never allocated,
/// versioned, or published by this persistent state.
nonisolated struct SceneGraphExecutionState: Equatable {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias Plan = SceneGraphRenderTargetPlan
    typealias PairStep = SceneLayerFullFramePairPlan.EffectStep
    typealias Identity = Graph.TextureIdentity

    nonisolated struct PhysicalToken: Hashable { let rawValue: String }

    nonisolated struct ResourceDescriptor: Equatable {
        let extent: Plan.PixelExtent
        let format: Plan.TextureFormat
        let addressMode: Plan.UVAddressMode
        let isUnique: Bool
        let initialClear: Plan.ClearColor?
    }

    nonisolated struct Resource: Equatable {
        let token: PhysicalToken
        let descriptor: ResourceDescriptor

        func versioned(_ generation: UInt64 = 0) -> VersionedResource {
            .init(token: token, descriptor: descriptor, contentGeneration: generation)
        }
    }

    nonisolated struct VersionedResource: Equatable {
        let token: PhysicalToken
        let descriptor: ResourceDescriptor
        let contentGeneration: UInt64
    }

    /// Contains exactly `targetPlan.logicalTargets`; full-frame pair members are
    /// owned by the layer chain allocation and are deliberately absent here.
    nonisolated struct Allocation: Equatable {
        let generation: UInt64
        let resources: [Identity: Resource]
    }

    nonisolated enum InitializationReason: Equatable {
        case authoredClear(Plan.ClearColor)
        case transparentHistorySeed
        case materialFunctionClear(
            functionName: String,
            invocationOrdinal: Int,
            targetOrdinal: Int
        )
    }

    nonisolated struct MaterialBinding: Equatable {
        let slot: Int
        let identity: Identity
        let resource: VersionedResource
    }

    nonisolated struct MaterialTarget: Equatable {
        let identity: Identity
        let resource: VersionedResource
    }

    nonisolated struct MaterialFunctionInvocation: Equatable {
        let name: String
        let targets: [Identity]
    }

    /// Every resource carried by an intent is an authored framebuffer. Pair
    /// reads/writes are supplied separately by the matching pair-plan node.
    nonisolated enum Intent: Equatable {
        case initialize(
            identity: Identity,
            resource: VersionedResource,
            reason: InitializationReason
        )
        case material(
            nodeIndex: Int,
            materialOrdinal: Int,
            bindings: [MaterialBinding],
            target: MaterialTarget?
        )
        case copy(
            nodeIndex: Int,
            commandOrdinal: Int,
            source: Identity,
            sourceResource: VersionedResource,
            target: Identity,
            targetResource: VersionedResource
        )
        case swap(
            nodeIndex: Int,
            commandOrdinal: Int,
            source: Identity,
            sourceResource: VersionedResource,
            target: Identity,
            targetResource: VersionedResource
        )
    }

    nonisolated struct Transaction: Equatable {
        let intents: [Intent]
        let mappingBefore: [Identity: VersionedResource]
        let mappingAfter: [Identity: VersionedResource]
        let allocationGeneration: UInt64
        let effectGeneration: UInt64
        let resetGeneration: UInt64
    }

    /// A candidate is a pure value. Callers commit `nextState` only after all
    /// required rehydration and effect GPU work has completed successfully.
    nonisolated struct Transition: Equatable {
        let nextState: SceneGraphExecutionState
        let transaction: Transaction
    }

    nonisolated enum Failure: String, Error {
        case graphBlocked, conditionUnavailable, functionUnavailable
        case composeUnproven, unknownOperation, invalidTopology, ordinalMismatch
        case pairStepMismatch
        case missingIdentity, descriptorMismatch, physicalAlias
        case readBeforeWrite, readWriteHazard
        case allocationGenerationMismatch, freshAllocationTokenReuse
        case historyRehydrationMismatch, stateMismatch
        case generationRegression, contentGenerationOverflow
    }

    let effectGeneration: UInt64?
    let resetGeneration: UInt64?
    let allocationGeneration: UInt64?
    let authoredResources: [Identity: Resource]
    let logicalMapping: [Identity: VersionedResource]
    let initializedPhysicalTokens: Set<PhysicalToken>
    let historyLogicalIdentities: Set<Identity>
    let historyClosureIdentities: Set<Identity>
    let lastContentGeneration: UInt64
    /// Raw reducer callers retain their compiled operations. Production uses
    /// PreparedExecution from the original target-plan memo. Effect generation
    /// still advances before replacing the admitted graph or pair plan.
    private let compiledOperations: [Operation]?
    private let materialFunctionTargets: Set<Identity>
    private let topologySignature: Data?
    private let planSignature: Data?

    func hasSameCompletePlan(as other: Self) -> Bool {
        guard let planSignature, let otherSignature = other.planSignature else {
            return false
        }
        return planSignature == otherSignature
    }

    static let empty = Self(
        effectGeneration: nil, resetGeneration: nil, allocationGeneration: nil,
        authoredResources: [:], logicalMapping: [:],
        initializedPhysicalTokens: [], historyLogicalIdentities: [],
        historyClosureIdentities: [], lastContentGeneration: 0,
        compiledOperations: nil, materialFunctionTargets: [],
        topologySignature: nil, planSignature: nil
    )

    /// Invalidates an uncommitted framebuffer candidate after a whole-effect
    /// visual fallback. Non-persistent graphs discard their target state so
    /// the next frame reparses normally. Persistent graphs keep only the
    /// already committed/rehydrated mapping that existed before this frame's
    /// authored intents; skipped initialization, writes, copies and swaps are
    /// never promoted to history.
    static func discardingUncommittedVisualFailure(
        _ candidate: Transition,
        previous: Self,
        historyRehydration: [PhysicalToken: PhysicalToken] = [:]
    ) -> Transition? {
        guard candidate.transaction.allocationGeneration > 0 else { return nil }
        if !candidate.nextState.historyClosureIdentities.isEmpty {
            let preservesPriorGeneration = previous.allocationGeneration != nil
                && previous.effectGeneration
                    == candidate.transaction.effectGeneration
                && previous.resetGeneration
                    == candidate.transaction.resetGeneration
            let mapping: [Identity: VersionedResource]
            if historyRehydration.isEmpty {
                mapping = candidate.transaction.mappingBefore
            } else {
                guard preservesPriorGeneration,
                      let rebased = rebase(
                          previous.logicalMapping,
                          from: previous.authoredResources,
                          to: candidate.nextState.authoredResources,
                          rehydrating: historyRehydration
                      ) else { return nil }
                mapping = rebased
            }
            guard !candidate.nextState.historyLogicalIdentities.isEmpty,
                  candidate.nextState.historyLogicalIdentities.isSubset(
                      of: candidate.nextState.historyClosureIdentities
                  ), mappingIsPermutation(
                      mapping,
                      of: candidate.nextState.authoredResources
                  ) else { return nil }
            let committedTokens = Set(mapping.values.compactMap {
                $0.contentGeneration > 0 ? $0.token : nil
            })
            let projection = persistentProjection(
                mapping: mapping,
                initialized: committedTokens,
                historyClosure: candidate.nextState.historyClosureIdentities
            )
            let readableHistory = Set(projection.mapping.compactMap {
                identity, resource in
                candidate.nextState.historyClosureIdentities.contains(identity)
                    && resource.contentGeneration > 0 ? identity : nil
            })
            guard readableHistory
                    == candidate.nextState.historyClosureIdentities else {
                return discardingAllTargetState(candidate)
            }
            let lastGeneration: UInt64
            if preservesPriorGeneration {
                guard previous.lastContentGeneration
                        >= (mapping.values.map(\.contentGeneration).max() ?? 0)
                else { return nil }
                lastGeneration = previous.lastContentGeneration
            } else {
                guard mapping.values.allSatisfy({
                    $0.contentGeneration == 0
                }) else { return nil }
                lastGeneration = 0
            }
            let transaction = Transaction(
                intents: [],
                mappingBefore: projection.mapping,
                mappingAfter: projection.mapping,
                allocationGeneration: candidate.transaction.allocationGeneration,
                effectGeneration: candidate.transaction.effectGeneration,
                resetGeneration: candidate.transaction.resetGeneration
            )
            let next = Self(
                effectGeneration: candidate.transaction.effectGeneration,
                resetGeneration: candidate.transaction.resetGeneration,
                allocationGeneration: candidate.transaction.allocationGeneration,
                authoredResources: candidate.nextState.authoredResources,
                logicalMapping: projection.mapping,
                initializedPhysicalTokens: projection.initialized,
                historyLogicalIdentities:
                    candidate.nextState.historyLogicalIdentities,
                historyClosureIdentities:
                    candidate.nextState.historyClosureIdentities,
                lastContentGeneration: lastGeneration,
                compiledOperations: candidate.nextState.compiledOperations,
                materialFunctionTargets:
                    candidate.nextState.materialFunctionTargets,
                topologySignature: candidate.nextState.topologySignature,
                planSignature: candidate.nextState.planSignature
            )
            return .init(nextState: next, transaction: transaction)
        }
        guard candidate.nextState.historyLogicalIdentities.isEmpty else {
            return nil
        }
        return discardingAllTargetState(candidate)
    }

    private static func discardingAllTargetState(
        _ candidate: Transition
    ) -> Transition {
        let transaction = Transaction(
            intents: [],
            mappingBefore: [:],
            mappingAfter: [:],
            allocationGeneration: candidate.transaction.allocationGeneration,
            effectGeneration: candidate.transaction.effectGeneration,
            resetGeneration: candidate.transaction.resetGeneration
        )
        let next = Self(
            effectGeneration: nil,
            resetGeneration: nil,
            allocationGeneration: candidate.transaction.allocationGeneration,
            authoredResources: [:],
            logicalMapping: [:],
            initializedPhysicalTokens: [],
            historyLogicalIdentities: [],
            historyClosureIdentities: [],
            lastContentGeneration: 0,
            compiledOperations: nil,
            materialFunctionTargets: [],
            topologySignature: nil,
            planSignature: nil
        )
        return .init(nextState: next, transaction: transaction)
    }

    static func reduce(
        graph: Graph,
        targetPlan: Plan,
        pairStep: PairStep,
        allocation: Allocation,
        effectGeneration: UInt64,
        resetGeneration: UInt64,
        previous: Self = .empty,
        historyRehydration: [PhysicalToken: PhysicalToken] = [:],
        historyReads: [Identity: VersionedResource] = [:],
        materialFunctionInvocations:
            [MaterialFunctionInvocation] = []
    ) -> Result<Transition, Failure> {
        reduce(graph: graph, targetPlan: targetPlan, pairStep: pairStep,
            allocation: allocation, effectGeneration: effectGeneration, resetGeneration: resetGeneration,
            previous: previous, historyRehydration: historyRehydration,
            historyReads: historyReads,
            materialFunctionInvocations: materialFunctionInvocations, preparedExecution: nil)
    }

    static func reduce(
        preparedExecution: PreparedExecution, allocation: Allocation,
        effectGeneration: UInt64, resetGeneration: UInt64, previous: Self = .empty,
        historyRehydration: [PhysicalToken: PhysicalToken] = [:],
        historyReads: [Identity: VersionedResource] = [:],
        materialFunctionInvocations: [MaterialFunctionInvocation] = []
    ) -> Result<Transition, Failure> {
        reduce(graph: preparedExecution.graph, targetPlan: preparedExecution.plan, pairStep: preparedExecution.pairStep,
            allocation: allocation, effectGeneration: effectGeneration, resetGeneration: resetGeneration,
            previous: previous, historyRehydration: historyRehydration,
            historyReads: historyReads,
            materialFunctionInvocations: materialFunctionInvocations, preparedExecution: preparedExecution)
    }

    private static func reduce(
        graph: Graph, targetPlan: Plan, pairStep: PairStep, allocation: Allocation,
        effectGeneration: UInt64, resetGeneration: UInt64, previous: Self,
        historyRehydration: [PhysicalToken: PhysicalToken],
        historyReads: [Identity: VersionedResource],
        materialFunctionInvocations: [MaterialFunctionInvocation], preparedExecution: PreparedExecution?
    ) -> Result<Transition, Failure> {
        let materialFunctionTargets = Set(materialFunctionInvocations.flatMap(\.targets))
        if let preparedExecution {
            guard materialFunctionTargets == preparedExecution.materialFunctionTargets else {
                return .failure(.functionUnavailable)
            }
        } else {
            let plannedTargets = Set(targetPlan.logicalTargets.map(\.identity))
            guard materialFunctionTargets.isSubset(of: plannedTargets) else {
                return .failure(.functionUnavailable)
            }
        }
        guard generationsDoNotRegress(
            effect: effectGeneration,
            reset: resetGeneration,
            allocation: allocation.generation,
            from: previous
        ) else { return .failure(.generationRegression) }

        let reparsed = previous.effectGeneration != effectGeneration
            || previous.allocationGeneration == nil
        let reset = reparsed || previous.resetGeneration != resetGeneration
        let allocationChanged = previous.allocationGeneration != allocation.generation
        let freshAllocation = !reset && allocationChanged
        let reusesStaticPlan = !reparsed && !allocationChanged
            && previous.materialFunctionTargets == materialFunctionTargets
        let operations: [Operation]
        let signatures: ExecutionSignatures?
        let historyClosure: Set<Identity>
        if let preparedExecution {
            operations = preparedExecution.operations
            signatures = preparedExecution.signatures
            historyClosure = preparedExecution.historyClosureIdentities
            // A matching complete plan and immutable resource map were
            // already admitted. New or changed maps keep the full fail order.
            if reparsed || allocationChanged
                || previous.planSignature != signatures?.complete
                || signatures == nil || previous.authoredResources != allocation.resources {
                if case let .failure(failure) = validateAllocation(
                    allocation, expected: preparedExecution.expectedAllocation
                ) { return .failure(failure) }
            }
        } else if reusesStaticPlan {
            guard let cachedOperations = previous.compiledOperations,
                  allocation.resources == previous.authoredResources else {
                return .failure(.stateMismatch)
            }
            operations = cachedOperations
            if let topology = previous.topologySignature,
               let complete = previous.planSignature {
                signatures = .init(topology: topology, complete: complete)
            } else if let value = executionSignatures(
                graph: graph,
                plan: targetPlan
            ) {
                // A reused state may carry compiled operations without
                // signatures when the earlier redaction could prove nobody
                // would read them. Recompute here instead of failing, so the
                // carried-state contract stays identical.
                signatures = value
            } else {
                return .failure(.stateMismatch)
            }
            historyClosure = previous.historyClosureIdentities
        } else {
            switch compile(
                graph: graph,
                targetPlan: targetPlan,
                pairStep: pairStep
            ) {
            case .failure(let failure): return .failure(failure)
            case .success(let value): operations = value
            }
            switch validateAllocation(
                graph: graph,
                plan: targetPlan,
                allocation: allocation,
                materialFunctionTargets: materialFunctionTargets
            ) {
            case .failure(let failure): return .failure(failure)
            case .success: break
            }
            guard let closure = Self.historyClosure(in: targetPlan) else {
                return .failure(.stateMismatch)
            }
            historyClosure = closure
            if reparsed, closure.isEmpty {
                // No previous state to compare against, and a state without a
                // history closure is never retained in a tail (both tail
                // builders drop it), so these signatures can never be read.
                // Do not serialize the whole graph for a value nobody consumes.
                // executionSignatures only fails on an encoder error, which is
                // unreachable for this total Codable payload, so the skipped
                // call had no observable failure path here.
                signatures = nil
            } else if let value = executionSignatures(
                graph: graph,
                plan: targetPlan
            ) {
                signatures = value
            } else {
                return .failure(.stateMismatch)
            }
        }
        if allocationChanged,
           freshAllocationReusesToken(previous: previous, allocation: allocation) {
            return .failure(.freshAllocationTokenReuse)
        }
        if previous.allocationGeneration != nil,
           allocationChanged,
           !allocation.resources.isEmpty,
           previous.authoredResources == allocation.resources {
            return .failure(.allocationGenerationMismatch)
        }
        if !reset, !allocationChanged,
           previous.authoredResources != allocation.resources {
            return .failure(.allocationGenerationMismatch)
        }
        // Before this redaction, reparsed == false implied the previous state
        // carried both signatures, so binding them here removes no detection
        // that could previously fire; it only tolerates a carried state whose
        // signatures were deliberately skipped.
        if !reparsed, let previousTopology = previous.topologySignature,
           previousTopology != signatures?.topology {
            return .failure(.stateMismatch)
        }
        if !reparsed, !allocationChanged,
           let previousComplete = previous.planSignature,
           previousComplete != signatures?.complete {
            return .failure(.stateMismatch)
        }

        let history = preparedExecution?.historyLogicalIdentities ?? Set(targetPlan.logicalTargets.compactMap {
            $0.lifetime.requiresHistorySeed ? $0.identity : nil
        })
        guard reset || (
            previous.historyLogicalIdentities == history
                && previous.historyClosureIdentities == historyClosure
        ) else { return .failure(.stateMismatch) }
        guard validHistoryRehydration(
            historyRehydration,
            closure: historyClosure,
            previous: previous,
            allocation: allocation,
            reset: reset,
            freshAllocation: freshAllocation
        ) else { return .failure(.historyRehydrationMismatch) }

        let mapping: [Identity: VersionedResource]
        if reset {
            mapping = allocation.resources.mapValues { $0.versioned() }
        } else if freshAllocation {
            guard let rebased = rebase(
                previous.logicalMapping,
                from: previous.authoredResources,
                to: allocation.resources,
                rehydrating: historyRehydration
            ) else { return .failure(.stateMismatch) }
            mapping = rebased
        } else {
            mapping = previous.logicalMapping
        }
        guard mappingIsPermutation(mapping, of: allocation.resources) else {
            return .failure(.stateMismatch)
        }

        // Only writes in this candidate or its initial committed seeds mark a
        // physical token initialized. A read also requires a live generation;
        // historyReads never promote an external binding into this set.
        var initialized = reset ? Set<PhysicalToken>()
            : freshAllocation ? Set(historyRehydration.values)
            : previous.initializedPhysicalTokens
        var currentMapping = mapping
        var contentGeneration = previous.lastContentGeneration
        var intents: [Intent] = []
        intents.reserveCapacity(operations.count)

        for target in preparedExecution?.initializationTargets ?? targetPlan.logicalTargets.sorted(by: targetOrder) {
            guard let current = currentMapping[target.identity] else {
                return .failure(.missingIdentity)
            }
            if historyReads[target.identity] != nil { continue }
            let reason = target.initialClear.map(InitializationReason.authoredClear)
                ?? (target.lifetime.requiresHistorySeed
                    ? .transparentHistorySeed : nil)
            if let reason, !initialized.contains(current.token) {
                guard let initializedResource = advanced(
                    current,
                    generation: &contentGeneration
                ) else { return .failure(.contentGenerationOverflow) }
                currentMapping[target.identity] = initializedResource
                initialized.insert(initializedResource.token)
                intents.append(.initialize(
                    identity: target.identity,
                    resource: initializedResource,
                    reason: reason
                ))
            }
        }

        for (invocationOrdinal, invocation) in
            materialFunctionInvocations.enumerated() {
            guard !invocation.name.isEmpty,
                  invocation.name
                    == invocation.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  !invocation.targets.isEmpty else {
                return .failure(.functionUnavailable)
            }
            for (targetOrdinal, identity) in invocation.targets.enumerated() {
                guard identity.kind == .framebuffer,
                      let current = currentMapping[identity],
                      let cleared = advanced(
                          current,
                          generation: &contentGeneration
                      ) else {
                    return .failure(.functionUnavailable)
                }
                currentMapping[identity] = cleared
                initialized.insert(cleared.token)
                intents.append(.initialize(
                    identity: identity,
                    resource: cleared,
                    reason: .materialFunctionClear(
                        functionName: invocation.name,
                        invocationOrdinal: invocationOrdinal,
                        targetOrdinal: targetOrdinal
                    )
                ))
            }
        }

        for operation in operations {
            switch operation {
            case .material(let node):
                var bindings: [MaterialBinding] = []
                let framebufferBindings = preparedExecution?.framebufferBindingsByNode[node.nodeIndex]
                    ?? node.bindings.filter { $0.texture.kind == .framebuffer }
                        .sorted { ($0.slot ?? Int.max) < ($1.slot ?? Int.max) }
                if !framebufferBindings.isEmpty { bindings.reserveCapacity(framebufferBindings.count) }
                for binding in framebufferBindings {
                    guard let slot = binding.slot,
                          let current = currentMapping[binding.texture] else {
                        return .failure(.missingIdentity)
                    }
                    let resource: VersionedResource
                    if current.contentGeneration > 0, initialized.contains(current.token) {
                        resource = current
                    } else if let prior = historyReads[binding.texture],
                              prior.contentGeneration > 0 {
                        resource = prior
                    } else {
                        return .failure(.readBeforeWrite)
                    }
                    bindings.append(.init(
                        slot: slot,
                        identity: binding.texture,
                        resource: resource
                    ))
                }
                let target: MaterialTarget?
                if let identity = node.target, identity.kind == .framebuffer {
                    guard let current = currentMapping[identity] else {
                        return .failure(.missingIdentity)
                    }
                    guard bindings.allSatisfy({ $0.resource.token != current.token }) else {
                        return .failure(.readWriteHazard)
                    }
                    guard let written = advanced(
                        current,
                        generation: &contentGeneration
                    ) else { return .failure(.contentGenerationOverflow) }
                    currentMapping[identity] = written
                    initialized.insert(written.token)
                    target = .init(identity: identity, resource: written)
                } else {
                    target = nil
                }
                guard let ordinal = node.materialOrdinal else {
                    return .failure(.ordinalMismatch)
                }
                intents.append(.material(
                    nodeIndex: node.nodeIndex,
                    materialOrdinal: ordinal,
                    bindings: bindings,
                    target: target
                ))
            case .copy(let node, let ordinal):
                guard let source = node.commandSource,
                      let target = node.commandTarget,
                      let sourceResource = currentMapping[source],
                      let currentTarget = currentMapping[target] else {
                    return .failure(.missingIdentity)
                }
                guard sourceResource.contentGeneration > 0,
                      initialized.contains(sourceResource.token) else {
                    return .failure(.readBeforeWrite)
                }
                guard let targetResource = advanced(
                    currentTarget,
                    generation: &contentGeneration
                ) else { return .failure(.contentGenerationOverflow) }
                currentMapping[target] = targetResource
                initialized.insert(targetResource.token)
                intents.append(.copy(
                    nodeIndex: node.nodeIndex,
                    commandOrdinal: ordinal,
                    source: source,
                    sourceResource: sourceResource,
                    target: target,
                    targetResource: targetResource
                ))
            case .swap(let node, let ordinal):
                guard let source = node.commandSource,
                      let target = node.commandTarget,
                      let sourceResource = currentMapping[source],
                      let targetResource = currentMapping[target] else {
                    return .failure(.missingIdentity)
                }
                guard sourceResource.contentGeneration > 0,
                      targetResource.contentGeneration > 0,
                      initialized.contains(sourceResource.token),
                      initialized.contains(targetResource.token) else {
                    return .failure(.readBeforeWrite)
                }
                intents.append(.swap(
                    nodeIndex: node.nodeIndex,
                    commandOrdinal: ordinal,
                    source: source,
                    sourceResource: sourceResource,
                    target: target,
                    targetResource: targetResource
                ))
                currentMapping[source] = targetResource
                currentMapping[target] = sourceResource
            }
        }

        let projection = persistentProjection(
            mapping: currentMapping,
            initialized: initialized,
            historyClosure: historyClosure
        )
        let next = Self(
            effectGeneration: effectGeneration,
            resetGeneration: resetGeneration,
            allocationGeneration: allocation.generation,
            authoredResources: allocation.resources,
            logicalMapping: projection.mapping,
            initializedPhysicalTokens: projection.initialized,
            historyLogicalIdentities: history,
            historyClosureIdentities: historyClosure,
            lastContentGeneration: contentGeneration,
            compiledOperations: operations,
            materialFunctionTargets: materialFunctionTargets,
            topologySignature: signatures?.topology,
            planSignature: signatures?.complete
        )
        return .success(.init(
            nextState: next,
            transaction: .init(
                intents: intents,
                mappingBefore: mapping,
                mappingAfter: currentMapping,
                allocationGeneration: allocation.generation,
                effectGeneration: effectGeneration,
                resetGeneration: resetGeneration
            )
        ))
    }
}
