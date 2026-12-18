import Foundation

nonisolated struct SceneResolvedMaterialAdmittedLayer {
    typealias Graph = SceneAuthoredEffectRenderPlan

    typealias SourceRoute = SceneResolvedMaterialExecutionCapabilityCatalog.SourceRoute

    nonisolated struct DirectDrawGeometryRole: Equatable {
        let effect: Graph.EffectKey
        let nodeIndex: Int
        let materialKeys: [String]
    }
    typealias DirectDrawGeometryFallback = SceneResolvedMaterialFrameInputContract.DirectDrawGeometryFallback

    let layerID: Int
    let products: [SceneGraphAdmissionProduct]
    let pairPlan: SceneLayerFullFramePairPlan
    let dependencyOwnership: SceneResolvedMaterialDependencyOwnership
    let potentialExternalPrimaryBindings: [SceneDependencyRenderPlan.Binding]
    let initiallyInactiveEffectKeys: Set<Graph.EffectKey>
    let sourceRoute: SourceRoute
    let isTopLevelTextSource: Bool
    let isVisibleExecutionRoot: Bool
    let isGraphOutputProvider: Bool
    /// Launch preparation demand from a direct model material. This preserves
    /// the provider capability without making either layer a visible graph root.
    let isStaticModelGraphOutputPreparationRoot: Bool
    let terminalReplayBlendMode: Int
    let isTransparentCompositionRoot: Bool
    let directDrawGeometryRole: DirectDrawGeometryRole?
    let directDrawGeometryFallback: DirectDrawGeometryFallback?

    init(
        layerID: Int,
        products: [SceneGraphAdmissionProduct],
        pairPlan: SceneLayerFullFramePairPlan,
        dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
        potentialExternalPrimaryBindings: [SceneDependencyRenderPlan.Binding] = [],
        initiallyInactiveEffectKeys: Set<Graph.EffectKey> = [],
        sourceRoute: SourceRoute,
        isTopLevelTextSource: Bool = false,
        isVisibleExecutionRoot: Bool,
        isGraphOutputProvider: Bool,
        isStaticModelGraphOutputPreparationRoot: Bool = false,
        terminalReplayBlendMode: Int = 0,
        isTransparentCompositionRoot: Bool = false,
        directDrawGeometryRole: DirectDrawGeometryRole? = nil,
        directDrawGeometryFallback: DirectDrawGeometryFallback? = nil
    ) {
        self.layerID = layerID
        self.products = products
        self.pairPlan = pairPlan
        self.dependencyOwnership = dependencyOwnership
        self.potentialExternalPrimaryBindings = potentialExternalPrimaryBindings
        self.initiallyInactiveEffectKeys = initiallyInactiveEffectKeys
        self.sourceRoute = sourceRoute
        self.isTopLevelTextSource = isTopLevelTextSource
        self.isVisibleExecutionRoot = isVisibleExecutionRoot
        self.isGraphOutputProvider = isGraphOutputProvider
        self.isStaticModelGraphOutputPreparationRoot =
            isStaticModelGraphOutputPreparationRoot
        self.terminalReplayBlendMode = terminalReplayBlendMode
        self.isTransparentCompositionRoot = isTransparentCompositionRoot
        self.directDrawGeometryRole = directDrawGeometryRole
        self.directDrawGeometryFallback = directDrawGeometryFallback
    }
}

/// A dynamic visibility owner prepares its supported subtree without making
/// it visible or changing child visibility. Fixed source groups reuse
/// their existing source route; unsupported utilities or changing hierarchy
/// still require rebuild. The frame snapshot remains the visibility authority.
nonisolated enum SceneDynamicLayerVisibilityRouteAdmission {
    static func targets(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>,
        hasScriptLayerAccess: Bool = false
    ) -> Set<SceneDynamicTarget> {
        var admitted: Set<SceneDynamicTarget> = []
        visitTargets(in: descriptor, candidates: candidates, hasScriptLayerAccess: hasScriptLayerAccess) {
            target, _, _ in admitted.insert(target)
        }
        return admitted
    }

    private static func visitTargets(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>,
        hasScriptLayerAccess: Bool = false,
        admitted: (SceneDynamicTarget, Int, Set<Int>?) -> Void
    ) {
        guard !candidates.isEmpty || hasScriptLayerAccess else { return }
        let utilityRoutes = SceneUtilityLayerSourceRoute.Resolver(descriptor)
        let descriptorGroups = Dictionary(grouping: descriptor.layers, by: \.id)
        let children = childrenByParent(in: descriptor)
        // A malformed identity must not reach the visibility owner's unique-ID
        // map. Ordinary targets still validate their own tree below.
        lazy var hasUniqueLayerIDs = descriptorGroups.values.allSatisfy { $0.count == 1 }
        // SceneScript can resolve a layer by a computed name or index. Prepare
        // supported roots without guessing JavaScript source reachability;
        // their committed visibility still gates actual frame execution.
        let reachable = hasScriptLayerAccess
            ? candidates.union(descriptor.layers.lazy.map {
                SceneDynamicTarget.layer(layerID: $0.id, field: .visibility)
            }) : candidates
        for target in reachable {
            guard case let .layer(layerID, .visibility) = target,
                  let layers = descriptorGroups[layerID],
                  layers.count == 1,
                  let layer = layers.first else { continue }
            if let subtree = visibilitySubtree(
                layerID: layerID, groups: descriptorGroups, children: children, utilityRoutes: utilityRoutes
            ) {
                admitted(target, layerID, subtree)
                continue
            }
            guard layer.parentID == nil, layer.childLayerIDs.isEmpty,
                  children[layerID, default: []].isEmpty else { continue }
            // A childless utility with prepared dependencies can become visible later.
            // This retains only its preparation identity; the dependency plan
            // and MaterialProgram still prove its complete provider contract.
            guard (layer.contentKind == "composition"
                    && hasUniqueLayerIDs
                    && layer.utilityLayer?.kind == .composition)
                || (layer.contentKind == "fullscreen"
                    && layer.utilityLayer?.kind == .fullscreen)
                || (layer.contentKind == "project"
                    && layer.utilityLayer?.kind == .project
                    && layer.dependencyLayerIDs.isEmpty
                    && layer.authoredDependencies.isEmpty)
            else { continue }
            guard case .success = utilityRoutes.resolve(layer: layer) else { continue }
            admitted(target, layerID, nil)
        }
    }

    /// Preparation includes descendants a parent can reveal. This does not
    /// publish child visibility values or override a child's authored false.
    static func preparationLayerIDs(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>
    ) -> Set<Int> {
        var preparation: Set<Int> = []
        visitTargets(in: descriptor, candidates: candidates) { _, layerID, subtree in
            if let subtree { preparation.formUnion(subtree) }
            else { preparation.insert(layerID) }
        }
        return preparation
    }

    /// Launch-only resource requirements for each visibility target. Frame
    /// admission reads this relation instead of rebuilding descendant trees.
    static func particleRequirements(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>
    ) -> [Int: Set<Int>] {
        guard !candidates.isEmpty else { return [:] }
        let particleIDs = Set(descriptor.layers.lazy.filter { $0.contentKind == "particle" }.map(\.id))
        guard !particleIDs.isEmpty else { return [:] }
        let groups = Dictionary(grouping: descriptor.layers, by: \.id)
        let children = childrenByParent(in: descriptor)
        let utilityRoutes = SceneUtilityLayerSourceRoute.Resolver(descriptor)
        return Dictionary(uniqueKeysWithValues: candidates.compactMap { target in
            guard case let .layer(layerID, .visibility) = target,
                  let subtree = visibilitySubtree(
                    layerID: layerID, groups: groups, children: children, utilityRoutes: utilityRoutes
                  ) else { return nil }
            let required = subtree.intersection(particleIDs)
            return required.isEmpty ? nil : (layerID, required)
        })
    }

    private static func childrenByParent(
        in descriptor: SceneRenderDescriptor
    ) -> [Int: [Int]] {
        descriptor.layers.reduce(into: [:]) { children, layer in
            if let parent = layer.parentID {
                children[parent, default: []].append(layer.id)
            }
        }
    }

    private static func visibilitySubtree(
        layerID: Int,
        groups: [Int: [SceneRenderDescriptor.Layer]],
        children: [Int: [Int]],
        utilityRoutes: SceneUtilityLayerSourceRoute.Resolver
    ) -> Set<Int>? {
        func supportedLayer(_ id: Int) -> SceneRenderDescriptor.Layer? {
            guard let group = groups[id], group.count == 1,
                  let layer = group.first else { return nil }
            if let utility = layer.utilityLayer {
                // Resolve each nested group too: a valid outer member list
                // does not prove a nested group's dependency/source contract.
                guard utility.kind != .fullscreen || (id == layerID && layer.parentID == nil),
                      layer.dependencyLayerIDs.isEmpty,
                      layer.authoredDependencies.isEmpty,
                      case let .success(sourceRoute) = utilityRoutes.resolve(layer: layer),
                      !utility.passthrough || sourceRoute.usesAuthoredLocalSource
                else { return nil }
            } else {
                let particleLeaf = layer.contentKind == "particle"
                    && layer.particlePath != nil
                    && (layer.parentID == nil || layer.effects.isEmpty)
                    && layer.childLayerIDs.isEmpty && children[id, default: []].isEmpty
                // Light leaves need no display resource preparation. They
                // retain the same authored hierarchy and Boolean publication
                // rules as the supported container that can reveal them.
                let lightLeaf = ["pointLight", "spotLight", "directionalLight", "tubeLight"].contains(layer.contentKind)
                    && layer.effects.isEmpty && layer.authoredDependencies.isEmpty
                    && layer.dependencyLayerIDs.isEmpty
                    && layer.childLayerIDs.isEmpty && children[id, default: []].isEmpty
                // A source-less procedural quad reuses its prepared direct-draw
                // Program. This admits preparation only; the Host still needs
                // the actual capability before advertising a live consumer.
                let quadLeaf = layer.contentKind == "quad"
                    && layer.childLayerIDs.isEmpty && children[id, default: []].isEmpty
                    && layer.dependencyLayerIDs.isEmpty && layer.authoredDependencies.isEmpty
                // A model is a structural preparation demand here. Actual
                // resource availability remains with the consuming host/draw.
                let modelLeaf = layer.staticModelPath != nil
                    && layer.effects.isEmpty
                    && layer.dependencyLayerIDs.isEmpty && layer.authoredDependencies.isEmpty
                    && layer.childLayerIDs.isEmpty && children[id, default: []].isEmpty
                guard ["container", "image", "solid", "text"].contains(layer.contentKind)
                    || particleLeaf || lightLeaf || quadLeaf || modelLeaf else { return nil }
            }
            let childIDs = children[id, default: []]
            guard Set(layer.childLayerIDs) == Set(childIDs),
                  layer.childLayerIDs.count == childIDs.count else { return nil }
            return layer
        }
        // Validate ancestry even for a leaf edit; specialized members retain
        // the composition source resolver's supported subtree contract.
        var ancestors: Set<Int> = []
        var current: Int? = layerID
        while let id = current {
            guard ancestors.insert(id).inserted, let layer = supportedLayer(id)
            else { return nil }
            current = layer.parentID
        }
        var pending = children[layerID, default: []]
        var result: Set<Int> = [layerID]
        while let id = pending.popLast() {
            guard result.insert(id).inserted, supportedLayer(id) != nil
            else { return nil }
            let childIDs = children[id, default: []]
            pending.append(contentsOf: childIDs)
        }
        return result
    }

    static func layerIDs(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>
    ) -> Set<Int> {
        Set(targets(in: descriptor, candidates: candidates).compactMap {
            guard case let .layer(layerID, .visibility) = $0 else { return nil }
            return layerID
        })
    }

}

/// Raw-graph conservation and condition/function admission for one launch.
/// It never consumes a secondary renderer route or a recovery subset.
nonisolated enum SceneResolvedMaterialExecutionCapabilityAdmission {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated struct DynamicEffectVisibilityOwner: Hashable {
        let layerID: Int
        let effectIndex: Int
    }

    /// Bounds all layer-wide work before pair planning, target allocation, or
    /// per-frame executor preparation; these are launch-work bounds.
    static let maximumEffectsPerLayer = 512
    static let maximumNodesPerLayer = 65_536
    static let maximumRenderTargetsPerLayer = 65_536

    nonisolated struct Failure: Error {
        let code: String
    }

    nonisolated struct Candidate {
        let layerID: Int
        let result: Result<SceneResolvedMaterialAdmittedLayer, Failure>

        init(
            layerID: Int,
            result: Result<SceneResolvedMaterialAdmittedLayer, Failure>
        ) {
            self.layerID = layerID
            self.result = result
        }
    }

    static func compile(
        descriptor: SceneRenderDescriptor,
        authoredPlans: [Graph],
        dynamicEffectVisibilityOwners: Set<DynamicEffectVisibilityOwner> = [],
        dynamicLayerVisibilityOwnerTargets: Set<SceneDynamicTarget> = [],
        startupInactiveEffectVisibilityTargets: Set<SceneDynamicTarget> = [],
        scriptOwnedStartupInactiveEffectVisibilityTargets:
            Set<SceneDynamicTarget> = [],
        conditionSchemaEvidence: [Graph.EffectKey: SceneGraphConditionSchemaEvidence] = [:]
    ) -> [Candidate] {
        let utilityRoutes = SceneUtilityLayerSourceRoute.Resolver(descriptor)
        let descriptorGroups = Dictionary(grouping: descriptor.layers, by: \.id)
        let rawGroups = Dictionary(grouping: authoredPlans, by: \.layerID)
        let visibleLayerIDs = SceneLayerVisibility.visibleLayerIDs(in: descriptor)
        let dynamicVisibleRootLayerIDs =
            SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
                in: descriptor,
                candidates: dynamicLayerVisibilityOwnerTargets
            )
        // Typed visibility owners and script-addressable roots prepare a
        // launch-time execution candidate, not a visible compositor root. The
        // committed frame snapshot still decides whether its graph and
        // dependency closure run.
        let executableVisibleRootLayerIDs = visibleLayerIDs.union(
            dynamicVisibleRootLayerIDs
        )
        let structuralUtilityDependencyConsumerLayerIDs =
            SceneResolvedMaterialDependencyOwnershipCompiler
                .structuralUtilityConsumerLayerIDs(in: descriptor)
        let namedReferences = SceneDependencyGraphAnalysis.preparationReferences(in: descriptor.layers)
        let dependencyPlan = SceneDependencyRenderPlan(
            descriptor: descriptor,
            visibleLayerIDs: executableVisibleRootLayerIDs,
            executableUtilityConsumerLayerIDs:
                structuralUtilityDependencyConsumerLayerIDs,
            admittedResolvedMaterialReferences: Set(namedReferences.direct),
            scannedReferences: namedReferences
        )
        lazy var definitionsByPath = Dictionary(grouping: descriptor.effectDefinitions) { normalized($0.relativePath) }
        let potentialBindingsByConsumerLayerID = SceneDependencyRenderPlan
            .potentialNamedBindings(
            descriptor: descriptor,
            authoredPlans: authoredPlans,
            visibleLayerIDs: executableVisibleRootLayerIDs,
            scannedReferences: namedReferences
        )
        var graphOutputProviderLayerIDs =
            dependencyPlan.requiredGraphOutputProviderLayerIDs
        var pendingProviders = Array(executableVisibleRootLayerIDs.union(graphOutputProviderLayerIDs))
        var visitedConsumers: Set<Int> = []
        while let consumerID = pendingProviders.popLast() {
            guard visitedConsumers.insert(consumerID).inserted else { continue }
            for binding in potentialBindingsByConsumerLayerID[consumerID] ?? [] {
                guard let providers = descriptorGroups[binding.providerLayerID],
                      providers.count == 1, let provider = providers.first,
                      provider.effects.contains(where: { $0.visible != false }),
                      graphOutputProviderLayerIDs.insert(provider.id).inserted else { continue }
                pendingProviders.append(provider.id)
            }
        }
        let staticModelGraphOutputProviderLayerIDs = Set(
            dependencyPlan.staticModelBindingsByConsumerLayerID.values
                .map(\.providerLayerID)
        ).intersection(graphOutputProviderLayerIDs)
        let safeStartupInactiveTargets =
            SceneDirectBoolEffectVisibilityRouteAdmission.startupInactiveTargets(
                in: descriptor,
                candidates: startupInactiveEffectVisibilityTargets,
                visibleLayerIDs: executableVisibleRootLayerIDs,
                dependencyPlan: dependencyPlan,
                scriptOwnedCandidates:
                    scriptOwnedStartupInactiveEffectVisibilityTargets
            )
        let activeLayerIDs = Set(descriptor.layers.compactMap { layer in
            layer.effects.contains(where: { $0.visible != false }) ? layer.id : nil
        })
        let dynamicLayerIDs = Set(dynamicEffectVisibilityOwners.map {
            $0.layerID
        })
        let candidateLayerIDs = activeLayerIDs.union(rawGroups.keys).union(dynamicLayerIDs)
        let matchingMaterial = SceneGraphAdmissionCompiler.materialLookup(
            descriptor.materialPasses,
            expectedGraphSize: max(candidateLayerIDs.count, authoredPlans.lazy.map { $0.nodes.count }.max() ?? 0)
        )
        lazy var referencesByConsumerID = Dictionary(grouping: dependencyPlan.references, by: \.consumerLayerID)
        return candidateLayerIDs.sorted().map { layerID in
            let layers = descriptorGroups[layerID] ?? []
            guard layers.count == 1, let layer = layers.first else {
                return .init(
                    layerID: layerID,
                    result: .failure(failure("descriptor-layer-count"))
                )
            }
            let binding = dependencyPlan.bindingsByConsumerLayerID[layerID]
            // Candidates prepare sources, not reads. Program compilation decides
            // which of these slots actually needs an external publication.
            let potentialExternalPrimaryBindings =
                potentialBindingsByConsumerLayerID[layerID] ?? []
            let compiledDependencyOwnership =
                SceneResolvedMaterialDependencyOwnershipCompiler
                .compile(
                    layer: layer,
                    graph: (rawGroups[layerID]?.count == 1)
                        ? rawGroups[layerID]?.first : nil,
                    references: candidateLayerIDs.count == 1
                        ? dependencyPlan.references.filter { $0.consumerLayerID == layerID }
                        : referencesByConsumerID[layerID] ?? [],
                    binding: binding,
                    aggregate: dependencyPlan
                        .multiProviderAggregatesByConsumerLayerID[layerID]
                )
            let dependencyOwnership = compiledDependencyOwnership
                ?? SceneResolvedMaterialDependencyOwnership.none
            let sourceRoute: SceneResolvedMaterialAdmittedLayer.SourceRoute
            switch executionSourceRoute(
                layer,
                utilityRoutes: utilityRoutes,
                visibleLayerIDs: executableVisibleRootLayerIDs,
                graphOutputProviderLayerIDs: graphOutputProviderLayerIDs
            ) {
            case let .success(route):
                sourceRoute = route
            case let .failure(reason):
                return .init(
                    layerID: layerID,
                    result: .failure(reason)
                )
            }
            // A script or Timeline effect-visibility owner no longer rejects
            // the whole layer. Until a typed producer publishes that target,
            // the effect keeps its authored value; the prepared pair chain is
            // unchanged because activation never edits topology.
            let graphs = rawGroups[layerID] ?? []
            guard graphs.count == 1, let graph = graphs.first else {
                return .init(
                    layerID: layerID,
                    result: .failure(failure("raw-graph-count"))
                )
            }
            let graphKeys = Set(graph.effects.map(\.key))
            let plannedEffects = layer.effects.enumerated().filter {
                effectIndex, effect in
                if effect.visible != false { return true }
                return graphKeys.contains(.init(
                    layerID: layerID,
                    effectIndex: effectIndex,
                    descriptorID: effect.id
                ))
            }
            let initiallyInactiveEffectKeys: Set<Graph.EffectKey> = Set(
                plannedEffects.compactMap { effectIndex, effect -> Graph.EffectKey? in
                    guard effect.visible == false else { return nil }
                    let target = SceneDynamicTarget.effectVisibility(
                        layerID: layerID,
                        effectIndex: effectIndex
                    )
                    guard safeStartupInactiveTargets.contains(target)
                    else { return nil }
                    return Graph.EffectKey(
                        layerID: layerID,
                        effectIndex: effectIndex,
                        descriptorID: effect.id
                    )
                }
            )
            guard !plannedEffects.isEmpty,
                  plannedEffects.filter({ $0.element.visible == false }).count
                    == initiallyInactiveEffectKeys.count else {
                return .init(
                    layerID: layerID,
                    result: .failure(failure("active-effect-conservation"))
                )
            }
            return .init(
                layerID: layerID,
                result: compileLayer(
                    graph: graph,
                    layer: layer,
                    plannedEffects: plannedEffects,
                    material: matchingMaterial,
                    definitionsByPath: definitionsByPath,
                    dependencyOwnership: dependencyOwnership,
                    potentialExternalPrimaryBindings:
                        potentialExternalPrimaryBindings,
                    initiallyInactiveEffectKeys:
                        initiallyInactiveEffectKeys,
                    sourceRoute: sourceRoute,
                    isVisibleExecutionRoot:
                        executableVisibleRootLayerIDs.contains(layerID),
                    isGraphOutputProvider:
                        graphOutputProviderLayerIDs.contains(layerID),
                    isStaticModelGraphOutputPreparationRoot:
                        staticModelGraphOutputProviderLayerIDs.contains(layerID),
                    conditionSchemaEvidence: conditionSchemaEvidence
                )
            )
        }
    }

    private static func executionSourceRoute(
        _ layer: SceneRenderDescriptor.Layer,
        utilityRoutes: SceneUtilityLayerSourceRoute.Resolver,
        visibleLayerIDs: Set<Int>,
        graphOutputProviderLayerIDs: Set<Int>
    ) -> Result<SceneResolvedMaterialAdmittedLayer.SourceRoute, Failure> {
        guard visibleLayerIDs.contains(layer.id)
                || graphOutputProviderLayerIDs.contains(layer.id) else {
            return .failure(failure("execution-route-layer-hidden"))
        }
        if let _ = layer.utilityLayer {
            switch utilityRoutes.resolve(layer: layer) {
            case .success:
                return .success(.capturedMainTargetTexture)
            case let .failure(routeFailure):
                return .failure(failure("execution-route-\(routeFailure.rawValue)"))
            }
        }
        switch layer.contentKind {
        case "image", "solid", "text":
            return .success(.capturedLayerTexture)
        case "quad":
            return .success(.transparentDirectDraw)
        default:
            return .failure(failure("execution-route-content-kind"))
        }
    }

    private static func compileLayer(
        graph: Graph,
        layer: SceneRenderDescriptor.Layer,
        plannedEffects: [(offset: Int, element: SceneRenderDescriptor.EffectDescriptor)],
        material: (String) -> SceneRenderDescriptor.MaterialPassDescriptor?,
        definitionsByPath: [String: [SceneEffectDefinition]],
        dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
        potentialExternalPrimaryBindings: [SceneDependencyRenderPlan.Binding],
        initiallyInactiveEffectKeys: Set<Graph.EffectKey>,
        sourceRoute: SceneResolvedMaterialAdmittedLayer.SourceRoute,
        isVisibleExecutionRoot: Bool,
        isGraphOutputProvider: Bool,
        isStaticModelGraphOutputPreparationRoot: Bool,
        conditionSchemaEvidence: [Graph.EffectKey: SceneGraphConditionSchemaEvidence]
    ) -> Result<SceneResolvedMaterialAdmittedLayer, Failure> {
        do {
            guard graph.effects.count <= maximumEffectsPerLayer,
                  graph.nodes.count <= maximumNodesPerLayer,
                  graph.renderTargets.count <= maximumRenderTargetsPerLayer else {
                throw failure("layer-capacity")
            }
            try validateOuterGraph(
                graph,
                layer: layer,
                plannedEffects: plannedEffects
            )
            var products: [SceneGraphAdmissionProduct] = []
            var directDrawGeometryRole: SceneResolvedMaterialAdmittedLayer.DirectDrawGeometryRole?
            var directDrawGeometryFallback: SceneResolvedMaterialAdmittedLayer.DirectDrawGeometryFallback?
            let nodesByIndex = Dictionary(grouping: graph.nodes, by: \.nodeIndex)
            let targetsByEffect = Dictionary(grouping: graph.renderTargets, by: \.texture.effect)
            let blockersByEffect = Dictionary(grouping: graph.blockers, by: \.effect)
            for effect in graph.effects {
                let definitions = definitionsByPath[normalized(effect.definitionPath)] ?? []
                guard definitions.count == 1, let definition = definitions.first else {
                    throw failure("effect-definition-count")
                }
                let stage = try extractStage(effect, from: graph, nodesByIndex: nodesByIndex,
                    targets: targetsByEffect[effect.key] ?? [], blockers: blockersByEffect[effect.key] ?? [])
                if sourceRoute == .transparentDirectDraw {
                    switch definition.perspectiveUVRole {
                    case .absent: break
                    case .invalid:
                        directDrawGeometryRole = nil
                        directDrawGeometryFallback = .roleInvalid
                    case let .quad(materialKeys):
                        // This first domain capability has one source emitter.
                        // A later generator/filter needs its own graph role;
                        // do not choose a material by ordinal or path guessing.
                        if directDrawGeometryFallback == nil,
                           graph.effects.count == 1, stage.nodes.count == 1,
                           let node = stage.nodes.first, node.kind == .material,
                           directDrawGeometryRole == nil {
                            directDrawGeometryRole = .init(
                                effect: node.effect, nodeIndex: node.nodeIndex,
                                materialKeys: materialKeys
                            )
                        } else {
                            directDrawGeometryRole = nil
                            directDrawGeometryFallback = directDrawGeometryFallback ?? .sourceAmbiguous
                        }
                    }
                }
                let result = SceneGraphAdmissionCompiler.compile(
                    graph: stage,
                    layer: { layer },
                    material: material,
                    functions: definition.functions,
                    schemaEvidence: conditionSchemaEvidence[effect.key] ?? .unavailable
                )
                switch result {
                case let .success(product):
                    try validateAdmittedStructure(product.graph)
                    products.append(product)
                case let .failure(rejection):
                    throw failure("graph-admission-\(rejection.code.rawValue)")
                }
            }
            guard products.count == graph.effects.count else {
                throw failure("active-effect-conservation")
            }
            let pairResult = SceneLayerFullFramePairPlan.make(
                conditionPrunedGraphs: products.map(\.graph)
            )
            let pair: SceneLayerFullFramePairPlan
            switch pairResult {
            case let .success(value): pair = value
            case let .failure(rejection):
                throw failure("pair-plan-\(rejection.rawValue)")
            }
            guard pair.effects.map(\.effect) == graph.effects.map(\.key),
                  pair.terminalOutputIdentity == graph.finalOutput else {
                throw failure("active-effect-conservation")
            }
            return .success(.init(
                layerID: graph.layerID,
                products: products,
                pairPlan: pair,
                dependencyOwnership: dependencyOwnership,
                potentialExternalPrimaryBindings:
                    potentialExternalPrimaryBindings,
                initiallyInactiveEffectKeys: initiallyInactiveEffectKeys,
                sourceRoute: sourceRoute,
                isTopLevelTextSource: layer.contentKind == "text" && layer.parentID == nil,
                isVisibleExecutionRoot: isVisibleExecutionRoot,
                isGraphOutputProvider: isGraphOutputProvider,
                isStaticModelGraphOutputPreparationRoot:
                    isStaticModelGraphOutputPreparationRoot,
                terminalReplayBlendMode: layer.colorBlendMode ?? 0,
                isTransparentCompositionRoot: layer.utilityLayer?.kind == .composition
                    && layer.utilityLayer?.copyBackground == false && layer.utilityLayer?.framebufferSource == nil
                    && layer.childLayerIDs.isEmpty && layer.parentID == nil,
                directDrawGeometryRole: directDrawGeometryRole,
                directDrawGeometryFallback: directDrawGeometryFallback
            ))
        } catch let rejection as Failure {
            return .failure(rejection)
        } catch {
            return .failure(failure("unexpected-admission-failure"))
        }
    }

    private static func validateOuterGraph(
        _ graph: Graph,
        layer: SceneRenderDescriptor.Layer,
        plannedEffects: [(offset: Int, element: SceneRenderDescriptor.EffectDescriptor)]
    ) throws {
        guard graph.layerID == layer.id,
              graph.effects.count == plannedEffects.count,
              !graph.effects.isEmpty else {
            throw failure("active-effect-conservation")
        }
        var expectedInput = Graph.TextureIdentity.layerSource(
            layerID: layer.id
        )
        var seenKeys = Set<Graph.EffectKey>()
        var seenNodeIndices = Set<Int>()
        for (effect, active) in zip(graph.effects, plannedEffects) {
            let expectedKey = Graph.EffectKey(
                layerID: layer.id,
                effectIndex: active.offset,
                descriptorID: active.element.id
            )
            guard effect.key == expectedKey,
                  normalized(effect.definitionPath)
                    == normalized(active.element.file),
                  seenKeys.insert(effect.key).inserted else {
                throw failure("active-effect-identity")
            }
            guard effect.input == expectedInput else {
                throw failure("effect-input-continuity")
            }
            let expectedOutput = Graph.TextureIdentity(
                kind: .effectOutput,
                layerID: layer.id,
                effect: effect.key,
                name: nil
            )
            guard effect.output == expectedOutput, !effect.nodeIndices.isEmpty else {
                throw failure("active-effect-output")
            }
            for nodeIndex in effect.nodeIndices {
                guard seenNodeIndices.insert(nodeIndex).inserted else {
                    throw failure("outer-node-conservation")
                }
            }
            expectedInput = effect.output
        }
        let authoredNodeOrder = graph.effects.flatMap(\.nodeIndices)
        guard graph.finalOutput == expectedInput,
              authoredNodeOrder == graph.nodes.map(\.nodeIndex),
              seenNodeIndices.count == graph.nodes.count else {
            throw failure("outer-node-conservation")
        }
        let ownerByNode = Dictionary(uniqueKeysWithValues: graph.effects.flatMap { effect in
            effect.nodeIndices.map { ($0, effect.key) }
        })
        guard graph.nodes.allSatisfy({
                  ownerByNode[$0.nodeIndex] == $0.effect
              }), graph.renderTargets.allSatisfy({ target in
                  target.texture.effect.map(seenKeys.contains) == true
              }), graph.blockers.allSatisfy({ seenKeys.contains($0.effect) }) else {
            throw failure("outer-resource-conservation")
        }
    }

    private static func extractStage(
        _ effect: Graph.Effect,
        from graph: Graph,
        nodesByIndex: [Int: [Graph.Node]],
        targets: [Graph.RenderTarget], blockers: [Graph.Blocker]
    ) throws -> Graph {
        var nodes: [Graph.Node] = []
        for index in effect.nodeIndices {
            let matches = nodesByIndex[index] ?? []
            guard matches.count == 1, let node = matches.first,
                  node.effect == effect.key else {
                throw failure("stage-extraction")
            }
            nodes.append(node)
        }
        return Graph(
            layerID: graph.layerID,
            effects: [effect],
            renderTargets: targets,
            nodes: nodes,
            finalOutput: effect.output,
            blockers: blockers
        )
    }

    private static func validateAdmittedStructure(_ graph: Graph) throws {
        guard graph.nodes.contains(where: { node in
                  if case .material = node.kind { return true }
                  return false
              }), graph.renderTargets.allSatisfy({ target in
                  SceneGraphRenderTargetPlan.targetDescriptor(
                      target,
                      inputWidth: 1,
                      inputHeight: 1
                  ) != nil
              }), graph.nodes.allSatisfy({ node in
                  switch node.kind {
                  case .material, .copy, .swap: return true
                  case .unknownCommand: return false
                  }
              }) else {
            throw failure("admitted-graph-structure")
        }
        guard SceneGraphRenderTargetPlan.authoredSwapDescriptorsAreCompatible(in: graph) else {
            throw failure("swap-target-descriptor-incompatible")
        }
    }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").lowercased()
    }

    private static func failure(_ code: String) -> Failure {
        .init(code: code)
    }
}
