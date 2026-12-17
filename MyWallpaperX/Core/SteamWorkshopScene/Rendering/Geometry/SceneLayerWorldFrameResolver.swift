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
        staticFrames: [Int: simd_float4x4] = [:],
        puppetAttachmentFrames: ScenePuppetAttachmentFrameSnapshot = .empty,
        prepareLayerAttachments: ((SceneRenderDescriptor.Layer, [Int: simd_float4x4]) -> [String: simd_float4x4]?)? = nil
    ) -> [Int: simd_float4x4] {
        // The caller's authored frames must belong to the same hierarchy. A
        // preparation callback instead consumes the actual publication prefix.
        let reusesStatic = prepareLayerAttachments == nil && !staticFrames.isEmpty
        var cache: [Int: simd_float4x4] = [:]
        cache.reserveCapacity(layers.count)
        var ancestors = Set<Int>()
        var attachments = puppetAttachmentFrames.framesByParentLayerID

        func liveAttachment(_ layer: SceneRenderDescriptor.Layer) -> simd_float4x4? {
            guard let parentID = layer.parentID, let name = layer.attachmentName,
                  let current = attachments[parentID]?[name], isFinite(current) else { return nil }
            return current
        }

        func bindAttachment(_ layer: SceneRenderDescriptor.Layer) -> simd_float4x4? {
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
            func finite(_ column: SIMD4<Float>) -> Bool {
                column.x.isFinite && column.y.isFinite && column.z.isFinite && column.w.isFinite
            }
            return finite(matrix.columns.0) && finite(matrix.columns.1)
                && finite(matrix.columns.2) && finite(matrix.columns.3)
        }

        // Reuse one scratch path, then publish parent before child in
        // authored traversal order without recursion or copied ancestor sets.
        var pending: [SceneRenderDescriptor.Layer] = []
        var rebuilt: Set<Int> = []
        for layer in layers {
            guard cache[layer.id] == nil else { continue }
            var current = layer
            var parentWorld: simd_float4x4?
            var rebuildChain = false
            while true {
                pending.append(current)
                guard let parentID = current.parentID, let parent = byID[parentID] else { break }
                if ancestors.contains(parentID) {
                    rebuildChain = true
                    break
                }
                if let prepared = cache[parent.id] {
                    parentWorld = prepared
                    rebuildChain = reusesStatic && rebuilt.contains(parent.id)
                    break
                }
                ancestors.insert(current.id)
                current = parent
            }
            while let entry = pending.popLast() {
                let transform = transformOverrides[entry.id]
                let live = parentWorld == nil ? nil : liveAttachment(entry)
                let world: simd_float4x4
                if reusesStatic, !rebuildChain, transform == nil, live == nil,
                   let prepared = staticFrames[entry.id] {
                    world = prepared
                } else {
                    let local = localFrame(entry, sceneOrthoHeight: sceneOrthoHeight, transform: transform)
                    if let parentWorld {
                        world = if let attachment = live ?? bindAttachment(entry) {
                            parentWorld * attachment * local
                        } else {
                            parentWorld * local
                        }
                    } else {
                        world = local
                    }
                    if reusesStatic {
                        rebuilt.insert(entry.id)
                        rebuildChain = true
                    }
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
