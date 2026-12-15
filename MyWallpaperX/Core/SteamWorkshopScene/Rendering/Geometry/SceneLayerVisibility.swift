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
        return isEffectivelyVisible(layer, layersByID: layersByID, snapshot: snapshot)
    }

    /// Source passthrough consumes the same highest-priority committed Boolean
    /// as the normal layer walk. A SceneScript display owner still requires an
    /// actual SceneScript publication and the unsupported alpha owner remains
    /// fail closed.
    nonisolated static func hasCurrentSourceDisplayAuthority(
        for layer: SceneRenderDescriptor.Layer,
        snapshot: SceneDynamicSnapshot?
    ) -> Bool {
        let resolved = snapshot?[
            .layer(layerID: layer.id, field: .visibility)
        ]
        if let ownership = layer.displayScriptOwnership,
           !ownership.isEmpty {
            guard ownership.alpha != true,
                  ownership.visible == true else { return false }
            if let resolved, case let .bool(value) = resolved.value {
                return value
            }
            if snapshot == nil {
                // Launch admission runs before any script: the authored value
                // is only the seed a visibility script may override. Treat the
                // script-owned field as visible so routes and plans are not
                // frozen dead by the seed; every per-frame consumer passes a
                // snapshot and keeps gating by the published value.
                return true
            }
            return layer.visible != false
        }
        if let resolved, case let .bool(value) = resolved.value {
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
