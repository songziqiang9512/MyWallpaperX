import Foundation

extension SceneDesktopWallpaperLaunchContext {
    func configurePreparedPuppetBones() throws {
        for layer in renderDescriptor.layers
        where layer.puppetMeshPath != nil || layer.staticModelPath != nil {
            if layer.staticModelPath != nil {
                if let bones = preparedDeviceResources.staticModels.animation(for: layer.id)?.initialBones {
                    _ = try configurePuppetBones(
                        layerID: layer.id, names: bones.names,
                        parents: bones.parentIndices,
                        impulseUnavailable: bones.impulseUnavailable
                    ) { (bones.localMatrices, nil, Self.identityPuppetWorld) }
                }
                continue
            }
            guard let meshPath = layer.puppetMeshPath,
                  case let .ready(asset)? = preparedDeviceResources.baseImages.puppets.assetsByMeshPath[meshPath.lowercased()],
                  let bones = ScenePuppetLayerLoad.boneConfiguration(for: asset, layerID: layer.id)
            else { continue }
            if let domain = propertyVectorScriptProgram.domain,
               let rig = mwx_scene_quickjs_rig(domain.handle, Int64(layer.id),
                    UInt32(bones.localMatrices.count / 16), bones.localMatrices) {
                for (index, name) in bones.names.enumerated() {
                    mwx_scene_quickjs_rig_name(rig, UInt32(index), name)
                }
            }
            _ = try configurePuppetBones(
                layerID: layer.id, names: bones.names,
                parents: bones.parentIndices,
                impulseUnavailable: bones.impulseUnavailable
            ) { (bones.localMatrices, nil, Self.identityPuppetWorld) }
        }
    }

    private static var identityPuppetWorld: [Double] { [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1] }

    /// Installs rig metadata once per existing VM, regardless of its return
    /// type or whether cursor callbacks borrow that VM.
    @discardableResult
    func configurePuppetBones(
        layerID: Int,
        names: [String],
        parents: [Int32]? = nil,
        impulseUnavailable: [UInt8]? = nil,
        queryWorldAnchor: Int? = nil,
        pose: () -> (query: [Double], render: [Double]?, world: [Double])
    ) throws -> Bool {
        // Capture all current bindings before configuring any owner. A later
        // family can retire bindings during publication; the old flattened
        // snapshot still visited its admitted owners in original order.
        let vector = propertyVectorScriptProgram.bindings
        let scalar = sceneScriptScalarProgram.bindings
        let string = sceneScriptStringProgram.bindings
        let cursor = sceneScriptCursorProgram.bindings
        var first: SceneScriptValueOwner?
        var seen: Set<ObjectIdentifier> = []
        var preparedPose: (query: [Double], render: [Double]?, world: [Double])?
        func configure(_ owner: SceneScriptValueOwner) throws {
            guard owner.layerID == layerID else { return }
            if let first {
                guard owner !== first, seen.insert(ObjectIdentifier(owner)).inserted else { return }
            } else {
                first = owner
            }
            let input: (query: [Double], render: [Double]?, world: [Double])
            if let preparedPose {
                input = preparedPose
            } else {
                input = pose()
                preparedPose = input
            }
            try owner.configurePuppetBones(
                layerID: layerID, localMatrices: input.query,
                renderLocalMatrices: input.render, queryWorldAnchor: queryWorldAnchor, names: names,
                parents: parents, impulseUnavailable: impulseUnavailable,
                layerToWorld: input.world
            )
        }
        for binding in vector { try configure(binding.owner) }
        for owner in scalar { try configure(owner) }
        for owner in string { try configure(owner) }
        for binding in cursor { try configure(binding.owner) }
        return first != nil
    }
}
