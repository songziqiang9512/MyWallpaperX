import Metal
import simd

/// Prepared geometry whose vertex positions remain in authored model space.
/// The encoder consumes the caller's live model-to-clip transform directly;
/// auxiliary coverage never replaces its atlas or color output.
nonisolated struct SceneGeometryProduct {
    typealias AuxiliaryRetainer = (@escaping () -> Void) -> Void
    typealias ColorBlendBinder = (
        MTLRenderCommandEncoder,
        MTLTexture,
        simd_float4x4
    ) -> Void

    let encode: (
        MTLRenderCommandEncoder,
        MTLTexture,
        MTLTexture?,
        simd_float4x4,
        SceneLayerFragmentUniforms,
        ColorBlendBinder?
    ) -> Bool
    /// Optional geometry auxiliaries, encoded before the consuming color pass.
    /// Uses the same pose as encode; no color output or source identity changes.
    /// Their release callbacks belong to the caller's submission/cancel owner.
    let prepare: ((MTLCommandBuffer, SIMD2<Int>, simd_float4x4, AuxiliaryRetainer) -> Void)?
    /// Exact authored owner and atlas identity. `resourceGeneration` is
    /// assigned only when the base-image store installs the atlas and mesh as
    /// one resource atom; an uninstalled product cannot publish cross-layer.
    let ownerLayerID: Int
    let samplingTexture: MTLTexture
    let resourceGeneration: UInt64
    let isPreparedForPublication: (MTLCommandBuffer) -> Bool
    /// Local XY min/max of the vertices selected by the current publication.
    let backgroundBounds: (() -> SIMD4<Float>?)?
    let authoredSize: SIMD2<Float>
    let encodeAtlasMesh: ((MTLRenderCommandEncoder, Bool) -> Bool)?
    /// Fixed when this source product is prepared. Effects process the atlas
    /// before the mesh samples it, so changing its extent changes the product.
    let effectSourceExtentContract: SceneEffectSourceExtentContract

    init(
        ownerLayerID: Int,
        samplingTexture: MTLTexture,
        resourceGeneration: UInt64 = 0,
        prepare: ((MTLCommandBuffer, SIMD2<Int>, simd_float4x4, AuxiliaryRetainer) -> Void)? = nil,
        isPreparedForPublication: @escaping (MTLCommandBuffer) -> Bool = { _ in true },
        backgroundBounds: (() -> SIMD4<Float>?)? = nil,
        encodeAtlasMesh: ((MTLRenderCommandEncoder, Bool) -> Bool)? = nil,
        encode: @escaping (
            MTLRenderCommandEncoder,
            MTLTexture,
            MTLTexture?,
            simd_float4x4,
            SceneLayerFragmentUniforms,
            ColorBlendBinder?
        ) -> Bool,
        authoredSize: SIMD2<Float>,
        effectSourceExtentContract: SceneEffectSourceExtentContract
    ) {
        self.prepare = prepare
        self.ownerLayerID = ownerLayerID
        self.samplingTexture = samplingTexture
        self.resourceGeneration = resourceGeneration
        self.isPreparedForPublication = isPreparedForPublication
        self.backgroundBounds = backgroundBounds
        self.encodeAtlasMesh = encodeAtlasMesh
        self.encode = encode
        self.authoredSize = authoredSize
        self.effectSourceExtentContract = effectSourceExtentContract
    }

    func installing(resourceGeneration: UInt64, samplingTexture replacement: MTLTexture? = nil) -> Self {
        Self(
            ownerLayerID: ownerLayerID,
            samplingTexture: replacement ?? samplingTexture,
            resourceGeneration: resourceGeneration,
            prepare: prepare,
            isPreparedForPublication: isPreparedForPublication,
            backgroundBounds: backgroundBounds,
            encodeAtlasMesh: encodeAtlasMesh,
            encode: encode,
            authoredSize: authoredSize,
            effectSourceExtentContract: effectSourceExtentContract
        )
    }

    func matchesInstalledSource(
        layerID: Int,
        texture: MTLTexture
    ) -> Bool {
        ownerLayerID == layerID
            && resourceGeneration > 0
            && samplingTexture === texture
            && authoredSize.x.isFinite
            && authoredSize.y.isFinite
            && authoredSize.x >= 1
            && authoredSize.y >= 1
    }

}
