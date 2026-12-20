import Foundation

nonisolated enum SceneLayerVisibility {
    nonisolated static func visibleLayerIDs(in descriptor: SceneRenderDescriptor) -> Set<Int> {
        guard !descriptor.layers.isEmpty else { return [] }
        let layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
        return visibleLayerIDs(in: descriptor, layersByID: layersByID, snapshot: nil)
    }

    nonisolated static func visibleLayerIDs(
        in descriptor: SceneRenderDescriptor,
        snapshot: SceneDynamicSnapshot
    ) -> Set<Int> {
        let layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
        return visibleLayerIDs(in: descriptor, layersByID: layersByID, snapshot: snapshot)
    }

    nonisolated static func visibleLayerIDs(
        in descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        snapshot: SceneDynamicSnapshot
    ) -> Set<Int> {
        visibleLayerIDs(in: descriptor, layersByID: layersByID, snapshot: Optional(snapshot))
    }

    private nonisolated static func visibleLayerIDs(
        in descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        snapshot: SceneDynamicSnapshot?
    ) -> Set<Int> {
        guard !descriptor.layers.isEmpty else { return [] }
        var result = Set<Int>()
        result.reserveCapacity(descriptor.layers.count)
        if descriptor.layers.allSatisfy({ $0.parentID == nil }) {
            for layer in descriptor.layers where hasCurrentSourceDisplayAuthority(
                for: layer, snapshot: snapshot
            ) {
                result.insert(layer.id)
            }
            return result
        }
        // Mark the in-progress chain false to break cycles. Promote exactly
        // those entries to true once a visible ancestor or root is reached.
        // No decision survives a call or bypasses current display authority.
        var memo: [Int: Bool] = [:]
        memo.reserveCapacity(descriptor.layers.count)
        var chain: [Int] = []
        for layer in descriptor.layers {
            if let known = memo[layer.id] {
                if known { result.insert(layer.id) }
                continue
            }
            chain.removeAll(keepingCapacity: true)
            var chainVisible = true
            var candidate = layer
            while true {
                guard hasCurrentSourceDisplayAuthority(for: candidate, snapshot: snapshot) else {
                    memo[candidate.id] = false
                    chainVisible = false
                    break
                }
                guard let parent = candidate.parentID.flatMap({ layersByID[$0] }) else {
                    memo[candidate.id] = true
                    break
                }
                if let known = memo[parent.id] {
                    memo[candidate.id] = known
                    chainVisible = known
                    break
                }
                memo[candidate.id] = false
                chain.append(candidate.id)
                candidate = parent
            }
            if chainVisible {
                for layerID in chain { memo[layerID] = true }
                result.insert(layer.id)
            }
        }
        return result
    }

    nonisolated static func reportLines(
        in descriptor: SceneRenderDescriptor
    ) -> [String] {
        descriptor.layers.compactMap { layer in
            guard let ownership = layer.displayScriptOwnership,
                  !ownership.isEmpty else { return nil }
            let keepsPreviousCurrent = ownership.visible && !ownership.alpha
            return "scene layer display-state: layer=\(layer.id)"
                + " fields=\(ownership.fields.joined(separator: ","))"
                + (keepsPreviousCurrent
                    ? " disposition=previous-current"
                        + " reason=awaiting-scenescript-publication"
                    : " disposition=suppressed"
                        + " reason=unproven-inline-scenescript-alpha")
        }
    }

    /// Check one candidate and its parent chain without materializing the
    /// complete visible-layer set. Camera hit projection calls this for a
    /// single candidate on every input sample; the full set remains available
    /// for composition and publication paths.
    nonisolated static func isEffectivelyVisible(
        layerID: Int,
        in descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        snapshot: SceneDynamicSnapshot
    ) -> Bool {
        guard let layer = layersByID[layerID] else { return false }
        guard layer.id == layerID else {
            return isEffectivelyVisible(layer, layersByID: layersByID, snapshot: snapshot)
        }
        // Check the current layer and each parent once on an acyclic path.
        // The anchor changes at doubling intervals, detecting revisits without
        // building a Set on every camera or particle visibility query.
        var anchorID = layer.id
        var strideLimit = 1, remaining = 1
        var unvisitedKeyBudget = layersByID.count
        var candidate = layer
        while hasCurrentSourceDisplayAuthority(for: candidate, snapshot: snapshot) {
            guard let parentID = candidate.parentID, let parent = layersByID[parentID] else { return true }
            if parent.id == layerID || parent.id == anchorID { return false }
            // Preserve the original repeated-row identity rule even if a
            // caller supplied an index whose key and row identity disagree.
            guard parent.id == parentID else {
                return isEffectivelyVisible(layer, layersByID: layersByID, snapshot: snapshot)
            }
            // Every accepted hop uses its actual dictionary identity. A
            // path longer than the index necessarily revisits a row.
            unvisitedKeyBudget -= 1
            if unvisitedKeyBudget == 0 { return false }
            remaining -= 1
            if remaining == 0 {
                anchorID = parentID
                strideLimit = strideLimit <= Int.max / 2 ? strideLimit * 2 : Int.max
                remaining = strideLimit
            }
            candidate = parent
        }
        return false
    }

    /// Source passthrough consumes the same highest-priority committed Boolean
    /// as the normal layer walk. A SceneScript display owner still requires an
    /// actual SceneScript publication and the unsupported alpha owner remains
    /// fail closed.
    nonisolated static func hasCurrentSourceDisplayAuthority(
        for layer: SceneRenderDescriptor.Layer,
        snapshot: SceneDynamicSnapshot?
    ) -> Bool {
        if let ownership = layer.displayScriptOwnership, !ownership.isEmpty {
            guard ownership.visible && !ownership.alpha else { return false }
            // Before the first script publication the authored value is a seed,
            // not a reason to exclude this layer from startup admission.
            if snapshot == nil { return true }
        }
        if case let .bool(value)? = snapshot?[.layer(layerID: layer.id, field: .visibility)]?.value {
            return value
        }
        return layer.visible != false
    }

    nonisolated private static func isEffectivelyVisible(
        _ layer: SceneRenderDescriptor.Layer,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        snapshot: SceneDynamicSnapshot?
    ) -> Bool {
        var current: SceneRenderDescriptor.Layer? = layer
        var visited: Set<Int> = []
        while let candidate = current {
            guard hasCurrentSourceDisplayAuthority(
                for: candidate,
                snapshot: snapshot
            ),
                  visited.insert(candidate.id).inserted else {
                return false
            }
            current = candidate.parentID.flatMap { layersByID[$0] }
        }
        return true
    }
}
