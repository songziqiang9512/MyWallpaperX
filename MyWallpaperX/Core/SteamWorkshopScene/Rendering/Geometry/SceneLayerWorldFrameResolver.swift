import simd

nonisolated enum SceneLayerWorldFrameResolver {
    nonisolated struct TransformOverride {
        let origin: SIMD3<Float>?
        let scale: SIMD3<Float>?
        let angles: SIMD3<Float>?
    }

    nonisolated static func compute(
        descriptor: SceneRenderDescriptor,
        byID: [Int: SceneRenderDescriptor.Layer]
    ) -> [Int: simd_float4x4] {
        compute(
            layers: descriptor.layers,
            byID: byID,
            sceneOrthoHeight: descriptor.camera.orthoHeight
        )
    }

    nonisolated static func compute(
        layers: [SceneRenderDescriptor.Layer],
        byID: [Int: SceneRenderDescriptor.Layer],
        sceneOrthoHeight: Float?
    ) -> [Int: simd_float4x4] {
        compute(
            layers: layers,
            byID: byID,
            sceneOrthoHeight: sceneOrthoHeight,
            transformOverrides: [:]
        )
    }

    nonisolated static func compute(
        layers: [SceneRenderDescriptor.Layer],
        byID: [Int: SceneRenderDescriptor.Layer],
        sceneOrthoHeight: Float?,
        transformOverrides: [Int: TransformOverride],
        puppetAttachmentFrames: ScenePuppetAttachmentFrameSnapshot = .empty,
        prepareLayerAttachments: ((SceneRenderDescriptor.Layer, [Int: simd_float4x4]) -> [String: simd_float4x4]?)? = nil
    ) -> [Int: simd_float4x4] {
        var cache: [Int: simd_float4x4] = [:]
        cache.reserveCapacity(layers.count)
        var ancestors = Set<Int>()
        var attachments = puppetAttachmentFrames.framesByParentLayerID

        func attachmentFrame(_ layer: SceneRenderDescriptor.Layer) -> simd_float4x4? {
            if let parentID = layer.parentID,
               let name = layer.attachmentName,
               let current = attachments[parentID]?[name], isFinite(current) {
                return current
            }
            guard let values = layer.parentAttachmentBindFrame,
                  values.count == 16,
                  values.allSatisfy(\.isFinite) else {
                return nil
            }
            return simd_float4x4(columns: (
                SIMD4(values[0], values[1], values[2], values[3]),
                SIMD4(values[4], values[5], values[6], values[7]),
                SIMD4(values[8], values[9], values[10], values[11]),
                SIMD4(values[12], values[13], values[14], values[15])
            ))
        }

        func isFinite(_ matrix: simd_float4x4) -> Bool {
            [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
                .allSatisfy { column in
                    column.x.isFinite && column.y.isFinite
                        && column.z.isFinite && column.w.isFinite
                }
        }

        // Reuse one scratch path, then publish parent before child in
        // authored traversal order without recursion or copied ancestor sets.
        var pending: [SceneRenderDescriptor.Layer] = []
        for layer in layers {
            guard cache[layer.id] == nil else { continue }
            var current = layer
            var parentWorld: simd_float4x4?
            while true {
                pending.append(current)
                guard let parentID = current.parentID, !ancestors.contains(parentID),
                      let parent = byID[parentID] else { break }
                if let prepared = cache[parent.id] {
                    parentWorld = prepared
                    break
                }
                ancestors.insert(current.id)
                current = parent
            }
            while let entry = pending.popLast() {
                let local = localFrame(entry, sceneOrthoHeight: sceneOrthoHeight, transform: transformOverrides[entry.id])
                let world: simd_float4x4
                if let parentWorld {
                    world = if let attachment = attachmentFrame(entry) {
                        parentWorld * attachment * local
                    } else {
                        parentWorld * local
                    }
                } else {
                    world = local
                }
                cache[entry.id] = world
                if let current = prepareLayerAttachments?(entry, cache) {
                    attachments[entry.id] = current
                }
                parentWorld = world
            }
            if !ancestors.isEmpty { ancestors.removeAll(keepingCapacity: true) }
        }
        return cache
    }

    nonisolated static func localFrame(
        _ layer: SceneRenderDescriptor.Layer,
        sceneOrthoHeight: Float?,
        transform: TransformOverride? = nil
    ) -> simd_float4x4 {
        var origin = transform?.origin ?? SIMD3(layer.originXYZ ?? [], fill: 0)
        let scale = transform?.scale ?? SIMD3(layer.scaleXYZ ?? [], fill: 1)
        var angles = transform?.angles ?? SIMD3(layer.anglesXYZ ?? [], fill: 0)
        if let sceneOrthoHeight, sceneOrthoHeight > 0 {
            if layer.parentID == nil {
                origin.y = sceneOrthoHeight - origin.y
            } else {
                origin.y = -origin.y
            }
            // Reflect the complete rotation basis through Y (F * R * F).
            // Both X and Z change handedness; Y retains its authored sign.
            angles.x = -angles.x
            angles.z = -angles.z
        }
        return SceneMatrix.translation(origin)
            * SceneMatrix.eulerXYZ(angles)
            * SceneMatrix.scale(scale)
    }
}
