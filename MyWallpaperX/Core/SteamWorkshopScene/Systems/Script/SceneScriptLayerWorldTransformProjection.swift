import simd

/// Launch-prepared projection of the renderer's canonical layer world frames
/// into the public SceneScript Mat4 ABI. This type never owns transforms: it
/// reuses the render descriptor and the shared world-frame resolvers, then
/// exposes their column-major result to the existing layer snapshot.
nonisolated struct SceneScriptLayerWorldTransformProjection: Sendable {
    let catalogSignature: String

    private let descriptor: SceneRenderDescriptor
    private let isInstalledCatalogInput: Bool
    let layersByID: [Int: SceneRenderDescriptor.Layer]
    private let staticWorldFrames: [Int: simd_float4x4]

    init?(
        descriptor: SceneRenderDescriptor,
        catalogSignature: String,
        isInstalledCatalogInput: Bool = false
    ) {
        var layersByID: [Int: SceneRenderDescriptor.Layer] = [:]
        layersByID.reserveCapacity(descriptor.layers.count)
        for layer in descriptor.layers {
            guard layersByID.updateValue(layer, forKey: layer.id) == nil else {
                return nil
            }
        }
        let staticWorldFrames = SceneLayerWorldFrameResolver.compute(
            descriptor: descriptor,
            byID: layersByID
        )
        guard staticWorldFrames.count == descriptor.layers.count,
              descriptor.layers.allSatisfy({ layer in
                  guard let matrix = staticWorldFrames[layer.id] else {
                      return false
                  }
                  return Self.columnMajorValues(matrix).allSatisfy(\.isFinite)
              }) else {
            return nil
        }
        self.catalogSignature = catalogSignature
        self.descriptor = descriptor
        self.isInstalledCatalogInput = isInstalledCatalogInput
        self.layersByID = layersByID
        self.staticWorldFrames = staticWorldFrames
    }

    /// Only the projection installed with the authored catalog can prove
    /// sameness. A topology replacement can carry that token with new layers.
    func sharesValidatedCatalogInput(with candidate: SceneRenderDescriptor) -> Bool {
        guard isInstalledCatalogInput,
              descriptor.camera.orthoHeight?.bitPattern == candidate.camera.orthoHeight?.bitPattern,
              descriptor.layers.count == candidate.layers.count else { return false }
        if descriptor.layers.isEmpty { return true }
        return descriptor.layers.withUnsafeBufferPointer { original in
            candidate.layers.withUnsafeBufferPointer { other in
                original.baseAddress == other.baseAddress
            }
        }
    }

    func worldFrames(
        for snapshot: SceneDynamicSnapshot,
        puppetAttachmentFrames: ScenePuppetAttachmentFrameSnapshot = .empty
    ) -> [Int: simd_float4x4] {
        SceneLayerDynamicWorldFrameResolver.resolve(
            descriptor: descriptor,
            byID: layersByID,
            snapshot: snapshot,
            staticFrames: staticWorldFrames,
            puppetAttachmentFrames: puppetAttachmentFrames
        )
    }

    func defaultsToPerspective(
        for snapshot: SceneDynamicSnapshot
    ) -> Bool {
        let override = SceneParticleCameraFrame.nativePerspectiveOverride(
            descriptor: descriptor, layersByID: layersByID,
            worldFrames: staticWorldFrames, dynamicValues: snapshot
        )
        return SceneParticleCameraFrame.usesNativePerspective(
            camera: descriptor.camera, nativePerspectiveOverride: override
        )
    }

    static func columnMajorValues(_ matrix: simd_float4x4) -> [Double] {
        [
            Double(matrix.columns.0.x), Double(matrix.columns.0.y),
            Double(matrix.columns.0.z), Double(matrix.columns.0.w),
            Double(matrix.columns.1.x), Double(matrix.columns.1.y),
            Double(matrix.columns.1.z), Double(matrix.columns.1.w),
            Double(matrix.columns.2.x), Double(matrix.columns.2.y),
            Double(matrix.columns.2.z), Double(matrix.columns.2.w),
            Double(matrix.columns.3.x), Double(matrix.columns.3.y),
            Double(matrix.columns.3.z), Double(matrix.columns.3.w),
        ]
    }
}
