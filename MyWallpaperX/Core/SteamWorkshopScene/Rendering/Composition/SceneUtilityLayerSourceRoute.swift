import Foundation

/// Selects the prepared source and authored capture point for a utility.
/// Isolated groups collect their descendants; Fullscreen can read a child
/// block already drawn into the enclosing main target.
nonisolated enum SceneUtilityLayerSourceRoute {
    nonisolated enum Failure: String, Error, Equatable {
        case utilityShape = "utility-shape"
        case compositionSubtreeShape = "utility-composition-subtree-shape"
    }

    nonisolated struct Resolution: Equatable {
        let triggerLayerID: Int
        let capturesCompositionSubtree: Bool
        let orderedCompositionSubtreeLayerIDs: [Int]
        var usesIsolatedGroupTarget: Bool = false
        var usesAuthoredLocalSource: Bool = false
        // nil keeps the legacy route. Only active effects require a Program.
        var nestedReplayLayerIDs: Set<Int>? = nil

        var allowsPerspectiveReplay: Bool { nestedReplayLayerIDs != nil }
    }

    /// Frozen only for one preparation pass. Child counts are sufficient:
    /// traversal also requires every distinct declared child to point back.
    nonisolated private struct Topology {
        let layers: [Int: SceneRenderDescriptor.Layer]
        let childrenCount: [Int: Int]
        let order: [Int]
        let ranks: [Int: Int]

        init?(_ descriptor: SceneRenderDescriptor) {
            let order = descriptor.renderOrderLayerIDs
            guard order.count == descriptor.layers.count else { return nil }
            var layers: [Int: SceneRenderDescriptor.Layer] = [:]
            var childrenCount: [Int: Int] = [:]
            layers.reserveCapacity(order.count)
            for layer in descriptor.layers {
                guard layers.updateValue(layer, forKey: layer.id) == nil else { return nil }
                if let parent = layer.parentID { childrenCount[parent, default: 0] += 1 }
            }
            var ranks: [Int: Int] = [:]
            ranks.reserveCapacity(order.count)
            for (index, id) in order.enumerated() {
                guard layers[id] != nil, ranks.updateValue(index, forKey: id) == nil else { return nil }
            }
            self.layers = layers
            self.childrenCount = childrenCount
            self.order = order
            self.ranks = ranks
        }

        func ordered(_ descendants: Set<Int>) -> [Int] {
            // Small groups are normally sparse relative to the entire scene.
            // Dense groups prefer a single linear read of the authored order.
            if descendants.count <= order.count / 4 {
                return descendants.sorted { ranks[$0]! < ranks[$1]! }
            }
            return order.filter { descendants.contains($0) }
        }
    }

    /// A synchronous preparation can resolve multiple layers against one descriptor.
    nonisolated final class Resolver {
        private let descriptor: SceneRenderDescriptor
        // Outer nil is not checked; .some(nil) is a checked rejection.
        private var checkedTopology: Topology??

        init(_ descriptor: SceneRenderDescriptor) { self.descriptor = descriptor }

        func resolve(layer: SceneRenderDescriptor.Layer) -> Result<Resolution, Failure> {
            SceneUtilityLayerSourceRoute.resolve(layer: layer, descriptor: descriptor, topology: topology())
        }

        private func topology() -> Topology? {
            if let checkedTopology { return checkedTopology }
            let result = Topology(descriptor)
            checkedTopology = .some(result)
            return result
        }
    }

    static func preparedResolutions(
        in descriptor: SceneRenderDescriptor,
        resolvedMaterialLayerIDs: Set<Int>
    ) -> [Int: Resolution] {
        var routes: [Int: Resolution] = [:]
        let resolver = Resolver(descriptor)
        for layer in descriptor.layers where layer.utilityLayer != nil {
            guard var route = try? resolver.resolve(layer: layer).get() else {
                continue
            }
            if let nestedIDs = route.nestedReplayLayerIDs,
               !resolvedMaterialLayerIDs.isSuperset(of: nestedIDs)
                || (!resolvedMaterialLayerIDs.contains(layer.id)
                    && layer.effects.contains { $0.visible != false }) {
                route.nestedReplayLayerIDs = nil
            }
            routes[layer.id] = route
        }
        return routes
    }

    static func resolve(
        layer: SceneRenderDescriptor.Layer,
        descriptor: SceneRenderDescriptor
    ) -> Result<Resolution, Failure> {
        resolve(layer: layer, descriptor: descriptor, topology: Topology(descriptor))
    }

    private static func resolve(
        layer: SceneRenderDescriptor.Layer,
        descriptor: SceneRenderDescriptor,
        topology: @autoclosure () -> Topology?
    ) -> Result<Resolution, Failure> {
        guard let utility = layer.utilityLayer,
              layer.contentKind == utility.kind.rawValue else {
            return .failure(.utilityShape)
        }
        // Background capture is an authored source choice. Named sampler
        // dependencies do not request a copy of the enclosing main target.
        if layer.childLayerIDs.isEmpty,
           utility.kind != .composition || utility.copyBackground {
            return .success(.init(
                triggerLayerID: layer.id,
                capturesCompositionSubtree: false,
                orderedCompositionSubtreeLayerIDs: []
            ))
        }
        guard let topology = topology() else { return .failure(.compositionSubtreeShape) }
        let layersByID = topology.layers
        // A descriptor layer contributes one actual parent row. Equal counts
        // plus distinct declared IDs with matching parent prove the same set.
        var descendants = Set<Int>()
        var pending = [layer.id]
        while let parentID = pending.popLast() {
            guard let parent = layersByID[parentID],
                  parent.childLayerIDs.count == topology.childrenCount[parentID, default: 0] else {
                return .failure(.compositionSubtreeShape)
            }
            for childID in parent.childLayerIDs {
                guard childID != layer.id,
                      let child = layersByID[childID],
                      child.parentID == parentID,
                      descendants.insert(childID).inserted else {
                    return .failure(.compositionSubtreeShape)
                }
                pending.append(childID)
            }
        }
        if utility.kind == .fullscreen {
            guard layer.parentID == nil,
                  descriptor.camera.authoredOrthographicProjectionActive == true,
                  !utility.passthrough,
                  layer.dependencyLayerIDs.isEmpty, layer.authoredDependencies.isEmpty,
                  descendants.count == layer.childLayerIDs.count,
                  descendants.allSatisfy({
                      layersByID[$0]?.utilityLayer == nil && layersByID[$0]?.usesPerspective != true
                  }) else { return .failure(.compositionSubtreeShape) }
            guard let rootRank = topology.ranks[layer.id] else { return .failure(.compositionSubtreeShape) }
            var first = rootRank
            var last = rootRank
            for id in descendants {
                let rank = topology.ranks[id]!
                first = min(first, rank)
                last = max(last, rank)
            }
            guard last - first == descendants.count else {
                return .failure(.compositionSubtreeShape)
            }
            return .success(.init(
                triggerLayerID: topology.order[last],
                capturesCompositionSubtree: false,
                orderedCompositionSubtreeLayerIDs: []
            ))
        }
        // A composition's local canvas belongs to its admitted structure,
        // independently of root effect declarations or visibility. Keep the
        // same source when an effect is inactive. Nested passthroughs retain
        // structural membership instead of adding source/output owners.
        let flatMembers = descriptor.camera.authoredOrthographicProjectionActive == true
            && !descendants.isEmpty && descendants.allSatisfy {
                layersByID[$0]?.usesPerspective != true
            }
        let localSource = flatMembers && layer.usesPerspective != true
            && descendants.allSatisfy {
                guard let child = layersByID[$0] else { return false }
                return child.utilityLayer?.passthrough == true
                    || child.utilityLayer?.copyBackground != true
                    || child.childLayerIDs.isEmpty
            }
        guard !utility.passthrough || layer.childLayerIDs.isEmpty
                || (layer.parentID == nil && localSource) else {
            return .failure(.compositionSubtreeShape)
        }
        var replayGroupIDs: Set<Int>? = flatMembers && layer.parentID == nil
            && (descriptor.camera.orthoWidth ?? 0) > 0
            && (descriptor.camera.orthoHeight ?? 0) > 0
            && supportsLocalCompositionReplay(layer, utility: utility) ? [] : nil
        for childID in descendants {
            guard let child = layersByID[childID] else {
                return .failure(.compositionSubtreeShape)
            }
            if let childUtility = child.utilityLayer {
                // Newly admitted passthrough roots contain plain producers.
                // Nested utilities retain their original group/preparation
                // policy until their effect-visibility closure is qualified.
                guard !utility.passthrough, childUtility.kind != .fullscreen,
                      child.contentKind == childUtility.kind.rawValue,
                      !childUtility.passthrough || (localSource
                        && (child.childLayerIDs.isEmpty || child.effects.isEmpty)) else {
                    return .failure(.compositionSubtreeShape)
                }
                if child.parentID == layer.id,
                   !childUtility.copyBackground || utility.copyBackground,
                   supportsLocalCompositionReplay(child, utility: childUtility) {
                    if child.effects.contains(where: { $0.visible != false }) {
                        replayGroupIDs?.insert(childID)
                    }
                } else {
                    replayGroupIDs = nil
                }
            }
        }
        return .success(.init(
            triggerLayerID: layer.id,
            capturesCompositionSubtree: !descendants.isEmpty,
            orderedCompositionSubtreeLayerIDs: topology.ordered(descendants),
            usesIsolatedGroupTarget: true,
            usesAuthoredLocalSource: localSource,
            nestedReplayLayerIDs: replayGroupIDs
        ))
    }

    private static func supportsLocalCompositionReplay(
        _ layer: SceneRenderDescriptor.Layer,
        utility: SceneUtilityLayer
    ) -> Bool {
        guard utility.kind == .composition && !utility.passthrough
            && utility.framebufferSource == nil
            && layer.dependencyLayerIDs.isEmpty && layer.authoredDependencies.isEmpty,
              let size = layer.renderSizeWH, size.count == 2 else { return false }
        return size.allSatisfy { $0.isFinite && $0 > 0 }
    }
}
