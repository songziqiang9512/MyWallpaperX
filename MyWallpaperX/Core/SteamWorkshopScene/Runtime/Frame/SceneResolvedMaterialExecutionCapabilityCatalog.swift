import Foundation

/// Launch-scoped prepared execution capabilities with one claim authority.
nonisolated final class SceneResolvedMaterialExecutionCapabilityCatalog {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias MaterialKey = SceneResolvedMaterialKey
    typealias ExactEffectSubject = SceneEffectExactRuntimeSubject

    nonisolated enum SourceRoute: Equatable {
        case capturedLayerTexture
        case capturedMainTargetTexture
        case transparentDirectDraw
    }

    nonisolated struct Token: Hashable {
        fileprivate let ownerID: UUID
        let capabilityID: UUID
        fileprivate let layerID: Int
    }

    nonisolated struct ClaimedLayer {
        let token: Token
        let layerID: Int
    }

    nonisolated struct SceneBackgroundRequirement: Equatable {
        nonisolated struct Consumer: Equatable {
            let key: MaterialKey
            let slot: Int
        }

        let layerID: Int
        let consumers: [Consumer]
        let textSourceCapture: Consumer?
        var capturesTextSourcePrefixRGB: Bool { textSourceCapture != nil }
    }

    nonisolated struct RuntimeDispositionOwnership {
        let layerID: Int
        let subjects: [ExactEffectSubject]

        fileprivate init(layerID: Int, subjects: [ExactEffectSubject]) {
            self.layerID = layerID
            self.subjects = subjects
        }
    }

    nonisolated struct StageCapability {
        nonisolated enum Execution {
            case resolved(
                materials: [MaterialKey: MaterialCapability],
                activation: SceneResolvedMaterialStageActivationPolicy?
            )
            case visualFailurePassthrough(reasonCode: String)
            case initiallyInactivePassthrough(reasonCode: String)
        }

        nonisolated enum PassthroughTopology: Hashable {
            case dependencyStage
            case preEncodeGraph
        }

        let product: SceneGraphAdmissionProduct
        let execution: Execution
        let passthroughTopologies: Set<PassthroughTopology>
        let preEncodeVisualFailureSlots: [SceneEffectPassSlot]?
        var supportsEffectEntryPassthrough: Bool {
            passthroughTopologies.contains(.dependencyStage)
                || passthroughTopologies.contains(.preEncodeGraph)
        }
    }

    typealias FrameInputContract = SceneResolvedMaterialFrameInputContract

    nonisolated final class LayerCapability {
        let layerID: Int
        let admittedProducts: [SceneGraphAdmissionProduct]
        let stages: [StageCapability]
        let pairPlan: SceneLayerFullFramePairPlan
        let materials: [MaterialKey: MaterialCapability]
        let dependencyOwnership: SceneResolvedMaterialDependencyOwnership
        let sourceRoute: SourceRoute
        let sceneBackgroundRequirement: SceneBackgroundRequirement?
        let sceneEnvironmentDemand: SceneResolvedMaterialVariantCache.SceneEnvironmentDemand
        var requiresSceneEnvironment: Bool { sceneEnvironmentDemand == .required }
        let frameInputContract: FrameInputContract
        let graphFramebufferColorRepresentations: [
            Graph.TextureIdentity: SceneShaderColorRepresentation
        ]
        let isVisibleExecutionRoot: Bool
        let isGraphOutputProvider: Bool
        let supportsSourceSizedSolidEffects: Bool
        let supportsTerminalMaterialReplay: Bool
        let supportsPlacementSpaceTerminalReplay: Bool
        let placementTails: [Graph.EffectKey: MaterialKey]
        let terminalReadsCurrentAttachment: Bool
        let terminalReplayBlendMode: Int
        let effectSubjectsAreConserved: Bool

        fileprivate let capabilityID: UUID

        init(
            capabilityID: UUID,
            layerID: Int,
            admittedProducts: [SceneGraphAdmissionProduct],
            stages: [StageCapability],
            pairPlan: SceneLayerFullFramePairPlan,
            materials: [MaterialKey: MaterialCapability],
            dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
            sourceRoute: SourceRoute,
            sceneBackgroundRequirement: SceneBackgroundRequirement?,
            sceneEnvironmentDemand: SceneResolvedMaterialVariantCache.SceneEnvironmentDemand,
            frameInputContract: FrameInputContract,
            graphFramebufferColorRepresentations: [Graph.TextureIdentity: SceneShaderColorRepresentation],
            isVisibleExecutionRoot: Bool,
            isGraphOutputProvider: Bool,
            supportsSourceSizedSolidEffects: Bool,
            supportsTerminalMaterialReplay: Bool,
            supportsPlacementSpaceTerminalReplay: Bool,
            placementTails: [Graph.EffectKey: MaterialKey] = [:],
            terminalReadsCurrentAttachment: Bool = false,
            terminalReplayBlendMode: Int,
            effectSubjectsAreConserved: Bool
        ) {
            self.capabilityID = capabilityID
            self.layerID = layerID
            self.admittedProducts = admittedProducts
            self.stages = stages
            self.pairPlan = pairPlan
            self.materials = materials
            self.dependencyOwnership = dependencyOwnership
            self.sourceRoute = sourceRoute
            self.sceneBackgroundRequirement = sceneBackgroundRequirement
            self.sceneEnvironmentDemand = sceneEnvironmentDemand
            self.frameInputContract = frameInputContract
            self.graphFramebufferColorRepresentations = graphFramebufferColorRepresentations
            self.isVisibleExecutionRoot = isVisibleExecutionRoot
            self.isGraphOutputProvider = isGraphOutputProvider
            self.supportsSourceSizedSolidEffects = supportsSourceSizedSolidEffects
            self.supportsTerminalMaterialReplay = supportsTerminalMaterialReplay
            self.supportsPlacementSpaceTerminalReplay = supportsPlacementSpaceTerminalReplay
            self.placementTails = placementTails
            self.terminalReadsCurrentAttachment = terminalReadsCurrentAttachment
            self.terminalReplayBlendMode = terminalReplayBlendMode
            self.effectSubjectsAreConserved = effectSubjectsAreConserved
        }

        func material(for node: Graph.Node) -> MaterialCapability? {
            materials[.init(effect: node.effect, nodeIndex: node.nodeIndex)]
        }

        var firstCapturedMaterial: MaterialKey? {
            guard sourceRoute == .capturedMainTargetTexture, !isGraphOutputProvider,
                  let graph = stages.first?.product.graph, graph.renderTargets.isEmpty,
                  graph.nodes.count == 1, let node = graph.nodes.first else { return nil }
            return material(for: node)?.key
        }

        func material(effect: Graph.EffectKey, nodeIndex: Int) -> MaterialCapability? {
            materials[.init(effect: effect, nodeIndex: nodeIndex)]
        }
    }

    private let ownerID: UUID
    private let capabilitiesByLayerID: [Int: LayerCapability]
    let executionLayerIDs: Set<Int>
    let audioConsumerLayerIDs: Set<Int>
    let privateLayerAlphaPreservingIDs: Set<Int>
    let systemProviderConsumerLayerIDs: [SceneSystemProviderTextureIdentity: Set<Int>]
    private let productAuthorityRejectionReasonsByLayerID: [Int: String]
    private let dynamicVisibleRootLayerIDs: Set<Int>
    let reportLines: [String]

    var visibilityOwnedLayerIDs: Set<Int> { dynamicVisibleRootLayerIDs }

    init(
        ownerID: UUID,
        capabilitiesByLayerID: [Int: LayerCapability],
        audioConsumerLayerIDs: Set<Int>,
        privateLayerAlphaPreservingIDs: Set<Int> = [],
        systemProviderConsumerLayerIDs: [SceneSystemProviderTextureIdentity: Set<Int>],
        productAuthorityRejectionReasonsByLayerID: [Int: String],
        dynamicVisibleRootLayerIDs: Set<Int>,
        reportLines: [String]
    ) {
        self.ownerID = ownerID
        self.capabilitiesByLayerID = capabilitiesByLayerID
        executionLayerIDs = Set(capabilitiesByLayerID.keys)
        self.audioConsumerLayerIDs = audioConsumerLayerIDs
        self.privateLayerAlphaPreservingIDs = privateLayerAlphaPreservingIDs
        self.systemProviderConsumerLayerIDs = systemProviderConsumerLayerIDs
        self.productAuthorityRejectionReasonsByLayerID = productAuthorityRejectionReasonsByLayerID
        self.dynamicVisibleRootLayerIDs = dynamicVisibleRootLayerIDs
        self.reportLines = reportLines
    }

    func claim(layerID: Int) -> ClaimedLayer? {
        guard let capability = capabilitiesByLayerID[layerID] else { return nil }
        return .init(
            token: .init(
                ownerID: ownerID,
                capabilityID: capability.capabilityID,
                layerID: layerID
            ),
            layerID: layerID
        )
    }

    func productAuthorityRejectionReason(layerID: Int) -> String? {
        productAuthorityRejectionReasonsByLayerID[layerID]
    }

    func resolve(_ token: Token) -> LayerCapability? {
        guard token.ownerID == ownerID,
              let capability = capabilitiesByLayerID[token.layerID],
              token.capabilityID == capability.capabilityID else { return nil }
        return capability
    }

    func runtimeDispositionOwnership(
        token: Token,
        subjects: [ExactEffectSubject]
    ) -> RuntimeDispositionOwnership? {
        guard let capability = resolve(token),
              capability.effectSubjectsAreConserved else { return nil }
        let expected = capability.stages.compactMap(\.subject)
        let keys = subjects.map(\.key)
        guard !subjects.isEmpty,
              Set(keys).count == keys.count,
              Set(keys) == Set(expected.map(\.key)),
              Dictionary(uniqueKeysWithValues: subjects.map { ($0.key, $0.family) })
                == Dictionary(uniqueKeysWithValues: expected.map { ($0.key, $0.family) }),
              subjects.allSatisfy({ $0.key.layerID == capability.layerID }) else {
            return nil
        }
        return .init(
            layerID: capability.layerID,
            subjects: subjects.sorted {
                if $0.key.effectIndex != $1.key.effectIndex {
                    return $0.key.effectIndex < $1.key.effectIndex
                }
                return $0.key.descriptorID < $1.key.descriptorID
            }
        )
    }

    var runtimeDispositionOwnerships: [RuntimeDispositionOwnership] {
        capabilitiesByLayerID.keys.sorted().compactMap { layerID in
            guard let claim = claim(layerID: layerID),
                  let capability = resolve(claim.token) else { return nil }
            return runtimeDispositionOwnership(
                token: claim.token,
                subjects: capability.stages.compactMap(\.subject)
            )
        }
    }

    var mayKeepCapturedSceneColorHistory: Bool {
        capabilitiesByLayerID.values.contains { capability in
            let canReadSceneColor = capability.sourceRoute == .capturedMainTargetTexture
                || capability.sceneBackgroundRequirement != nil
            let canReadNamedColor: Bool
            switch capability.dependencyOwnership {
            case .externalPrimary, .externalAggregate: canReadNamedColor = true
            case .none, .graphInternal: canReadNamedColor = false
            }
            return (canReadSceneColor || canReadNamedColor) && capability.admittedProducts.contains {
                let graph = $0.graph
                return graph.renderTargets.contains(where: \.declaredUnique)
                    || SceneGraphRenderTargetPlan.boundedFeedbackHistoryProfile(in: graph) != nil
            }
        }
    }

    var scalableEffectColorLayerIDs: Set<Int> {
        Set(capabilitiesByLayerID.values.lazy.filter { $0.capturesOrdinaryLayerColor() }.map(\.layerID))
    }

    var preparedNamedInputBindingsByConsumerLayerID: [Int: [SceneDependencyRenderPlan.Binding]] {
        capabilitiesByLayerID.mapValues { capability in
            switch capability.dependencyOwnership {
            case let .externalPrimary(binding):
                [binding]
            case let .externalAggregate(aggregate):
                aggregate.bindings
            case .none, .graphInternal:
                []
            }
        }
    }

    func requiresSceneEnvironment(layerID: Int) -> Bool {
        capabilitiesByLayerID[layerID]?.requiresSceneEnvironment == true
    }

    var hasPotentialSceneEnvironmentReaders: Bool {
        capabilitiesByLayerID.values.contains { $0.sceneEnvironmentDemand != .absent }
    }

    var sceneBackgroundLayerIDs: Set<Int> {
        Set(capabilitiesByLayerID.values.compactMap {
            $0.sceneBackgroundRequirement?.layerID
        })
    }

    func materialVideoVisibilityTarget(for effect: Graph.EffectKey) -> SceneDynamicTarget? {
        guard let stage = capabilitiesByLayerID[effect.layerID]?.stages.first(where: {
            $0.product.graph.effects.first?.key == effect
        }), stage.supportsEffectEntryPassthrough else { return nil }
        return stage.execution.activationPolicy?.effectVisibilityTarget
    }

    var launchPipelineWarmupCapabilities: [LayerCapability] {
        capabilitiesByLayerID.keys.sorted().compactMap {
            capabilitiesByLayerID[$0]
        }
    }

    /// Dynamic uniforms owned by an admitted resolved graph remain live
    /// property consumers.
    var liveConsumerTargets: Set<SceneDynamicTarget> {
        capabilitiesByLayerID.values.reduce(into: Set<SceneDynamicTarget>()) {
            targets, capability in
            for stage in capability.stages {
                switch stage.execution {
                case .resolved(let materials, let activation):
                    targets.formUnion(activation?.liveConsumerTargets ?? [])
                    for material in materials.values {
                        for dynamic in material.variants.launchEnvelopeCapabilitySnapshot().dynamicUniforms {
                            guard dynamic.valueContributors.count == 1,
                                  case .userProperty = dynamic.valueContributors[0]
                            else { continue }
                            targets.insert(dynamic.target)
                        }
                    }
                case .visualFailurePassthrough, .initiallyInactivePassthrough:
                    break
                }
            }
        }
    }

    /// SceneScript value producers remain live through the shared Program executor.
    var sceneScriptConsumerTargets: Set<SceneDynamicTarget> {
        capabilitiesByLayerID.values.reduce(into: Set<SceneDynamicTarget>()) {
            targets, capability in
            for stage in capability.stages {
                switch stage.execution {
                case .resolved(let materials, _):
                    for material in materials.values {
                        for dynamic in material.variants.launchEnvelopeCapabilitySnapshot().dynamicUniforms
                        where dynamic.primaryValueContributor == .sceneScript {
                            targets.insert(dynamic.target)
                        }
                    }
                case .visualFailurePassthrough, .initiallyInactivePassthrough:
                    break
                }
            }
        }
    }

}
