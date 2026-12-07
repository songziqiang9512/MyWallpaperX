#if DEBUG
import Foundation

/// Converts one terminal executor transition into an immutable telemetry atom.
/// A failed candidate is described against the last committed state and never
/// publishes candidate mapping, pair movement, or output.
nonisolated enum SceneResolvedMaterialGraphObservationBuilder {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias State = SceneGraphExecutionState
    typealias Prepared = SceneResolvedMaterialGraphExecutor.PreparedStage

    nonisolated enum Failure: String, Error {
        case invalidGraph = "invalid-graph"
        case invalidProgram = "invalid-program"
        case invalidFinalPublication = "invalid-final-publication"
    }

    static func make(
        _ value: Prepared,
        runtimeInstanceIdentity: String,
        frameIndex: UInt64,
        transactionID: UInt64,
        executionEpoch: UInt64,
        mappingGeneration: UInt64,
        resetReason: SceneGraphExecutionResetReason?,
        committedBaseState: State? = nil,
        terminalEffect: Graph.EffectKey,
        terminalCompositorConsumed: Bool,
        outcome: SceneGraphExecutionOutcome,
        gpu: SceneGraphExecutionGPUCompletionStatus?,
        dependencyProviders: [Int] = []
    ) throws -> SceneGraphExecutionObservation {
        let transaction = value.transition.transaction
        // This output format is bounded; exceeding it drops diagnostics only.
        // The terminal ledger and history have already been committed.
        guard value.graph.nodes.count <= SceneGraphExecutionObservation.maximumNodeCount,
              transaction.mappingBefore.count <= SceneGraphExecutionObservation.maximumLogicalBindingCount,
              transaction.mappingAfter.count <= SceneGraphExecutionObservation.maximumLogicalBindingCount,
              let effect = value.graph.effects.first?.key,
              effect == value.effect,
              effect == value.pairStep.effect,
              value.graph.effects.count == 1 else {
            throw Failure.invalidGraph
        }
        let failedReason: String? = if case let .failed(reason) = outcome {
            reason
        } else {
            nil
        }
        let nodes = try nodeObservations(
            value,
            rejectedReason: failedReason
                ?? value.effectLocalFailureReasonCode
                ?? value.effectLocalActivationBypassReasonCode
        )
        let programCacheKeys = value.programCacheKeys
        guard nodes.count == value.graph.nodes.count,
              !programCacheKeys.isEmpty else {
            throw Failure.invalidProgram
        }

        let programSequence = SceneShaderStableDigest.hash(
            Data(programCacheKeys.joined(separator: "\n").utf8)
        )
        let failed = failedReason != nil
        let baseMapping = committedBaseState?.logicalMapping ?? [:]
        let mappingBefore = failed ? baseMapping : transaction.mappingBefore
        let mappingAfter = failed ? baseMapping : transaction.mappingAfter
        let allocationGeneration = failed
            ? committedBaseState?.allocationGeneration ?? 0
            : transaction.allocationGeneration
        let effectiveMappingGeneration = failed && committedBaseState == nil
            ? 0 : mappingGeneration
        let final = failed ? nil : try finalPublication(value)

        return try .init(
            runtimeInstanceIdentity: runtimeInstanceIdentity,
            identity: .init(
                layerID: effect.layerID,
                effectIndex: effect.effectIndex,
                descriptorID: effect.descriptorID
            ),
            graphIdentity: SceneShaderStableDigest.hash(value.graph),
            programIdentity: programCacheKeys.first ?? "commands-only",
            programSequenceIdentity: programSequence,
            transactionIdentity: "r4:\(executionEpoch):\(transactionID):\(effect.effectIndex)",
            frameIndex: frameIndex,
            effectGeneration: transaction.effectGeneration,
            allocationGeneration: allocationGeneration,
            mappingGeneration: effectiveMappingGeneration,
            authoredNodeIndices: value.graph.nodes.map(\.nodeIndex),
            nodes: nodes,
            expectedNodeCounts: counts(nodes),
            logicalMappingBefore: mapping(mappingBefore),
            logicalMappingAfter: mapping(mappingAfter),
            inputWidth: value.inputWidth,
            inputHeight: value.inputHeight,
            fullFramePairStorage: failed ? nil
                : (value.fullFramePairIsShared ? .shared : .owned),
            fullFramePairGeneration: failed ? nil : value.fullFramePairGeneration,
            historyRehydrateCopyCount: value.historyRehydrateCopyCount,
            historyContentDiscarded: value.historyContentDiscarded,
            composeSlotBefore: failed ? .none : slot(value.pairStep.inputMember),
            composeSlotAfter: failed ? .none : slot(value.actualOutputMember ?? value.pairStep.outputMember),
            historyState: failed
                ? failedHistoryState(committedBaseState)
                : historyState(value),
            resetReason: failed ? nil : resetReason,
            finalOutput: final,
            compositorConsumed: !failed
                && terminalCompositorConsumed
                && value.effect == terminalEffect,
            outcome: outcome,
            gpuCompletionStatus: gpu,
            dependencyProviders: dependencyProviders
        )
    }

    private static func finalPublication(
        _ value: Prepared
    ) throws -> SceneGraphExecutionFinalOutputPublication {
        let resource = value.effectOutputResource
        let transaction = value.transition.transaction
        guard SceneGraphRenderTargetLease.graphSamplingMatches(
                  resource,
                  expectedSampling: .linearClamp
              ),
              resource.publication.requestIdentity
                == .graph(value.pairStep.outputIdentity),
              resource.resourceGeneration > 0,
              resource.publication.contentGeneration
                == resource.resourceGeneration,
              case let .provider(.graph(allocationGeneration, physicalToken)) =
                resource.publication.candidate.identity,
              allocationGeneration == transaction.allocationGeneration,
              !physicalToken.isEmpty else {
            throw Failure.invalidFinalPublication
        }
        return .init(
            identity: SceneFrameTextureIdentity.graph(
                value.pairStep.outputIdentity
            ).reportToken,
            physicalIdentity: physicalToken,
            publicationIdentity: publicationIdentity(resource.publication),
            publicationGeneration: resource.resourceGeneration
        )
    }

    static func makePlacementTail(
        _ prepared: SceneResolvedMaterialGraphExecutor.PreparedGraph,
        graph: Graph, runtimeInstanceIdentity: String,
        frameIndex: UInt64, transactionID: UInt64, executionEpoch: UInt64
    ) throws -> SceneGraphExecutionObservation {
        guard let effect = prepared.placementTailEffect,
              let node = graph.nodes.first,
              let replay = prepared.terminalMaterialReplay,
              let effectGeneration = replay.placementEffectGeneration,
              let prefix = prepared.stages.last else { throw Failure.invalidGraph }
        return try .init(
            runtimeInstanceIdentity: runtimeInstanceIdentity,
            identity: .init(layerID: effect.layerID, effectIndex: effect.effectIndex,
                descriptorID: effect.descriptorID),
            graphIdentity: SceneShaderStableDigest.hash(graph), programIdentity: replay.programCacheKey,
            programSequenceIdentity: SceneShaderStableDigest.hash(Data(replay.programCacheKey.utf8)),
            transactionIdentity: "r4:\(executionEpoch):\(transactionID):\(effect.effectIndex)",
            frameIndex: frameIndex, effectGeneration: effectGeneration,
            allocationGeneration: prefix.transition.transaction.allocationGeneration, mappingGeneration: 0,
            authoredNodeIndices: [node.nodeIndex],
            nodes: [.init(nodeIndex: node.nodeIndex, kind: .material, materialOrdinal: node.materialOrdinal,
                commandOrdinal: nil, commandSource: nil, commandTarget: nil,
                advancesComposePair: false, disposition: .executed)],
            expectedNodeCounts: .init(authored: 1, material: 1, copy: 0, swap: 0, compose: 0, rejected: 0),
            logicalMappingBefore: [], logicalMappingAfter: [],
            inputWidth: prepared.finalTexture.width, inputHeight: prepared.finalTexture.height,
            fullFramePairStorage: nil, fullFramePairGeneration: nil, historyRehydrateCopyCount: 0,
            historyContentDiscarded: false, composeSlotBefore: .none, composeSlotAfter: .none,
            historyState: .none, finalOutput: nil, compositorConsumed: true,
            outcome: .succeeded, gpuCompletionStatus: .completed
        )
    }

    private static func nodeObservations(
        _ value: Prepared,
        rejectedReason: String?
    ) throws -> [SceneGraphExecutionNodeObservation] {
        let pairIndices = value.pairStep.nodes.map(\.nodeIndex)
        let graphIndices = value.graph.nodes.map(\.nodeIndex)
        guard Set(pairIndices).count == pairIndices.count,
              Set(graphIndices).count == graphIndices.count,
              pairIndices == graphIndices else { throw Failure.invalidGraph }
        let pairNodes = Dictionary(uniqueKeysWithValues:
            value.pairStep.nodes.map { ($0.nodeIndex, $0) })
        let graphNodes = Dictionary(uniqueKeysWithValues:
            value.graph.nodes.map { ($0.nodeIndex, $0) })
        if let rejectedReason {
            var commandOrdinal = 0
            return try value.graph.nodes.map { node in
                guard let pair = pairNodes[node.nodeIndex] else {
                    throw Failure.invalidGraph
                }
                let kindsMatch = switch (pair.kind, node.kind) {
                case (.material, .material), (.copy, .copy), (.swap, .swap):
                    true
                default:
                    false
                }
                guard kindsMatch else { throw Failure.invalidGraph }
                let disposition = SceneGraphExecutionNodeDisposition.rejected(
                    reasonCode: rejectedReason
                )
                switch node.kind {
                case .material:
                    guard let ordinal = node.materialOrdinal else {
                        throw Failure.invalidGraph
                    }
                    return .init(
                        nodeIndex: node.nodeIndex,
                        kind: .material,
                        materialOrdinal: ordinal,
                        commandOrdinal: nil,
                        commandSource: nil,
                        commandTarget: nil,
                        advancesComposePair: false,
                        disposition: disposition
                    )
                case .copy, .swap:
                    guard let source = node.commandSource,
                          let target = node.commandTarget else {
                        throw Failure.invalidGraph
                    }
                    let ordinal = commandOrdinal
                    commandOrdinal += 1
                    return commandObservation(
                        node: node.nodeIndex,
                        ordinal: ordinal,
                        kind: node.kind == .copy ? .copy : .swap,
                        source: source,
                        target: target,
                        disposition: disposition
                    )
                default:
                    throw Failure.invalidGraph
                }
            }
        }
        let disposition = SceneGraphExecutionNodeDisposition.executed
        var visited = Set<Int>()
        var nodes: [SceneGraphExecutionNodeObservation] = []
        for intent in value.transition.transaction.intents {
            switch intent {
            case let .material(node, ordinal, _, _):
                guard let pair = pairNodes[node], let graph = graphNodes[node],
                      visited.insert(node).inserted,
                      pair.kind == .material, graph.kind == .material,
                      graph.materialOrdinal == ordinal else {
                    throw Failure.invalidGraph
                }
                nodes.append(.init(
                    nodeIndex: node, kind: .material,
                    materialOrdinal: ordinal, commandOrdinal: nil,
                    commandSource: nil, commandTarget: nil,
                    advancesComposePair: rejectedReason == nil
                        && pair.rotatesAfterNode,
                    disposition: disposition
                ))
            case let .copy(node, ordinal, source, _, target, _):
                guard let pair = pairNodes[node], let graph = graphNodes[node],
                      visited.insert(node).inserted,
                      pair.kind == .copy, graph.kind == .copy,
                      graph.commandSource == source,
                      graph.commandTarget == target else {
                    throw Failure.invalidGraph
                }
                nodes.append(commandObservation(
                    node: node, ordinal: ordinal, kind: .copy,
                    source: source, target: target, disposition: disposition
                ))
            case let .swap(node, ordinal, source, _, target, _):
                guard let pair = pairNodes[node], let graph = graphNodes[node],
                      visited.insert(node).inserted,
                      pair.kind == .swap, graph.kind == .swap,
                      graph.commandSource == source,
                      graph.commandTarget == target else {
                    throw Failure.invalidGraph
                }
                nodes.append(commandObservation(
                    node: node, ordinal: ordinal, kind: .swap,
                    source: source, target: target, disposition: disposition
                ))
            case .initialize:
                continue
            }
        }
        nodes.sort { $0.nodeIndex < $1.nodeIndex }
        guard nodes.map(\.nodeIndex) == graphIndices,
              visited == Set(graphIndices) else {
            throw Failure.invalidGraph
        }
        return nodes
    }

    private static func commandObservation(
        node: Int,
        ordinal: Int,
        kind: SceneGraphExecutionNodeKind,
        source: Graph.TextureIdentity,
        target: Graph.TextureIdentity,
        disposition: SceneGraphExecutionNodeDisposition
    ) -> SceneGraphExecutionNodeObservation {
        .init(
            nodeIndex: node, kind: kind,
            materialOrdinal: nil, commandOrdinal: ordinal,
            commandSource: SceneFrameTextureIdentity.graph(source).reportToken,
            commandTarget: SceneFrameTextureIdentity.graph(target).reportToken,
            advancesComposePair: false, disposition: disposition
        )
    }

    private static func counts(
        _ nodes: [SceneGraphExecutionNodeObservation]
    ) -> SceneGraphExecutionNodeCounts {
        let executed = nodes.filter {
            if case .executed = $0.disposition { return true }
            return false
        }
        return .init(
            authored: nodes.count,
            material: executed.filter { $0.kind == .material }.count,
            copy: executed.filter { $0.kind == .copy }.count,
            swap: executed.filter { $0.kind == .swap }.count,
            compose: executed.filter(\.advancesComposePair).count,
            rejected: nodes.count - executed.count
        )
    }

    private static func failedHistoryState(
        _ committedBaseState: State?
    ) -> SceneGraphExecutionHistoryState {
        guard let committedBaseState else { return .none }
        return committedBaseState.historyLogicalIdentities.isEmpty
            ? .none : .reused
    }

    private static func historyState(
        _ value: Prepared
    ) -> SceneGraphExecutionHistoryState {
        let history = value.transition.nextState.historyLogicalIdentities
        if history.isEmpty { return .none }
        let seeded = value.transition.transaction.intents.contains { intent in
            guard case let .initialize(identity, _, _) = intent else { return false }
            return history.contains(identity)
        }
        return seeded ? .seeded : .reused
    }

    private static func mapping(
        _ values: [Graph.TextureIdentity: State.VersionedResource]
    ) -> [SceneGraphExecutionLogicalBinding] {
        values.map {
            .init(
                logicalIdentity: SceneFrameTextureIdentity.graph($0.key).reportToken,
                physicalIdentity: $0.value.token.rawValue,
                width: $0.value.descriptor.extent.width,
                height: $0.value.descriptor.extent.height,
                format: $0.value.descriptor.format.rawValue
            )
        }
    }

    private static func slot(
        _ member: SceneLayerFullFramePairPlan.Member
    ) -> SceneGraphExecutionComposeSlot {
        member == .zero ? .primary : .secondary
    }

    private static func publicationIdentity(
        _ publication: SceneTextureProviderPublication
    ) -> String {
        switch publication.candidate.identity {
        case let .provider(identity): return identity.reportToken
        case let .file(path): return "file:\(path)"
        case let .package(entry): return "package:\(entry.packagePath):\(entry.rawEntryPath)"
        case let .builtIn(name): return "built-in:\(name)"
        }
    }
}

#endif
