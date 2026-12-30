import Foundation

/// Immutable CPU model preparation retained by the existing launch resources.
/// Actual authored poses and default creation poses never share a selection.
nonisolated struct ScenePreparedPuppetResources {
    let assetsByMeshPath: [String: ScenePuppetLayerLoad.AssetPreparation]
    let posesByLayerID: [Int: ScenePuppetLayerLoad.PreparedPose]
    private let defaultPosesByMeshPath: [String: ScenePuppetLayerLoad.PreparedPose]

    static func prepare(
        descriptor: SceneRenderDescriptor,
        resourceView: SceneResourceView,
        hasScriptLayerAccess: Bool = false,
        cancellationCheck: () throws -> Void
    ) throws -> Self {
        // Keep the first authored spelling for reads and each original
        // layer's position for pose selection. No Puppet still means no work.
        guard let first = descriptor.layers.firstIndex(where: { $0.puppetMeshPath != nil }) else {
            return .init(assetsByMeshPath: [:], posesByLayerID: [:], defaultPosesByMeshPath: [:])
        }
        var layerKeys: [(index: Int, key: String)] = []
        var demands: [String: (path: String, animationIDs: Set<Int>)] = [:]
        for index in first..<descriptor.layers.endIndex {
            guard let path = descriptor.layers[index].puppetMeshPath else { continue }
            let key = path.lowercased()
            layerKeys.append((index, key))
            demands[key, default: (path, [])].animationIDs.formUnion(
                descriptor.layers[index].puppetAnimationLayers.lazy.compactMap(\.animationID)
            )
        }
        var assets: [String: ScenePuppetLayerLoad.AssetPreparation] = [:]
        for (key, demand) in demands {
            try cancellationCheck()
            assets[key] = try ScenePuppetLayerLoad.prepareAsset(meshPath: demand.path,
                resourceView: resourceView, authoredAnimationIDs: demand.animationIDs,
                cancellationCheck: cancellationCheck)
        }
        var poses: [Int: ScenePuppetLayerLoad.PreparedPose] = [:]
        var defaults: [String: ScenePuppetLayerLoad.PreparedPose] = [:]
        // A controller can address any authored rig through a layer handle.
        for (index, key) in layerKeys {
            try cancellationCheck()
            guard let asset = assets[key] else { continue }
            let layer = descriptor.layers[index]
            poses[layer.id] = ScenePuppetLayerLoad.preparePose(for: layer, asset: asset,
                mayReceiveScriptPose: hasScriptLayerAccess)
            // An unavailable mesh does not qualify a newly created geometry.
            guard defaults[key] == nil, case .ready = asset else { continue }
            defaults[key] = ScenePuppetLayerLoad.preparePose(for: layer, asset: asset,
                usesDefaultConfiguration: true)
        }
        return .init(assetsByMeshPath: assets, posesByLayerID: poses,
            defaultPosesByMeshPath: defaults)
    }

    func defaultPose(for layer: SceneRenderDescriptor.Layer) -> ScenePuppetLayerLoad.PreparedPose? {
        layer.puppetMeshPath.flatMap { defaultPosesByMeshPath[$0.lowercased()] }
    }
}
