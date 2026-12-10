import CoreGraphics
import Foundation
import Metal
import simd

struct SceneEffectPassSlot: Hashable {
    let effectID: String
    let passIndex: Int
    let slotIndex: Int
}

struct SceneNamedTextureReference: Hashable {
    enum Variant: Hashable { case primary }
    let providerLayerID: Int
    let variant: Variant
}

struct SceneAuthoredEffectRenderPlan {
    struct EffectKey: Hashable {
        let layerID: Int
        let effectIndex: Int
        let descriptorID: String
    }
}

struct SceneUtilityLayer {
    enum Kind { case composition, fullscreen }
    let kind: Kind
    var copyBackground: Bool = true
}

struct SceneRenderDescriptor {
    struct ColorTargetFormat { let metalPixelFormat: MTLPixelFormat = .bgra8Unorm }
    let colorTargetFormat = ColorTargetFormat()
    struct Layer {
        struct Effect { let visible: Bool? }
        let id: Int
        let contentKind: String
        let utilityLayer: SceneUtilityLayer?
        let alpha: Double?
        let colorRGB: [Double]?
        let dependencyLayerIDs: [Int] = []
        var effects: [Effect] = []
        let clampUVs: Bool? = nil
        let noInterpolation: Bool? = nil
    }

    let layers: [Layer]
    let bindings: [Int: SceneDependencyRenderPlan.Binding]
    let graphOutputProviderLayerIDs: Set<Int>
    var aggregates: [Int: SceneDependencyRenderPlan.MultiProviderAggregate] = [:]
    var staticModelConsumerProviders: [Int: Int] = [:]
}

struct SceneStaticModelNamedTextureBinding: Hashable {
    let consumerLayerID: Int
    let providerLayerID: Int
    let materialPath: String
    let passIndex: Int
    let slotIndex: Int
    let variant: SceneNamedTextureReference.Variant
    let requiresForwardCapture: Bool
}

// Already-prepared fixture inputs; admission is exercised by the Plan gate.
// Binding/Aggregate and the projections below are compiled from production.
extension SceneDependencyRenderPlan {
    init(
        descriptor: SceneRenderDescriptor,
        visibleLayerIDs: Set<Int>,
        executableUtilityConsumerLayerIDs: Set<Int>,
        verifiedXRayStageKeys: Set<SceneAuthoredEffectRenderPlan.EffectKey>,
        admittedResolvedMaterialReferences: Set<Reference> = [],
        preparedNamedInputBindingsByConsumerLayerID: [Int: [Binding]] = [:],
        baseMaterialNamedSources: [Int: SceneNamedTextureReference] = [:]
    ) {
        references = []
        namedReferenceConsumerLayerIDs = Set(descriptor.bindings.keys).union(descriptor.aggregates.keys)
        self.executableUtilityConsumerLayerIDs = executableUtilityConsumerLayerIDs
        multiProviderCandidateLayerIDs = Set(descriptor.aggregates.keys)
        bindingsByConsumerLayerID = descriptor.bindings
        multiProviderAggregatesByConsumerLayerID = descriptor.aggregates
        self.baseMaterialNamedSources = baseMaterialNamedSources
        staticModelBindingsByConsumerLayerID = Dictionary(
            uniqueKeysWithValues: descriptor.staticModelConsumerProviders.map { consumer, provider in
                (consumer, SceneStaticModelNamedTextureBinding(
                    consumerLayerID: consumer, providerLayerID: provider,
                    materialPath: "materials/unseen/runtime.json", passIndex: 0,
                    slotIndex: 0, variant: .primary, requiresForwardCapture: true))
            })
        requiredProviderLayerIDs = Set(descriptor.bindings.values.map(\.providerLayerID))
            .union(descriptor.aggregates.values.flatMap { $0.providerLayerIDs })
            .union(descriptor.staticModelConsumerProviders.values)
            .union(baseMaterialNamedSources.values.map(\.providerLayerID))
        requiredGraphOutputProviderLayerIDs = descriptor.graphOutputProviderLayerIDs
        requiredEffectConsumerLayerIDs = Set(descriptor.bindings.keys).union(descriptor.aggregates.keys)
        staticLayerSourcePassthroughBlockedLayerIDs = []
        cyclicLayerIDs = []
        issues = []
    }
}

struct SceneDependencyEffectInput {
    let consumerLayerID: Int
    let providerLayerID: Int
    let variant: SceneNamedTextureReference.Variant
    let slot: SceneEffectPassSlot
    let blendMode: Int
    let frameEpoch: UInt64
    let texture: MTLTexture
    var content: SceneTextureContent = .color(.resolved(.premultipliedAlpha))
    var producerFrameEpoch: UInt64? = nil
}

enum SceneFrameTextureIdentity: Hashable {
    case namedLayerTarget(SceneNamedTextureReference)
}

final class SceneFrameTextureRegistry {
    enum Status { case ready(MTLTexture) }

    var frameEpoch: UInt64
    private(set) var readyPublicationCount = 0
    private(set) var typedPublicationCount = 0
    private var textures: [SceneFrameTextureIdentity: MTLTexture] = [:]
    private var contents: [SceneFrameTextureIdentity: SceneTextureContent] = [:]

    init(frameEpoch: UInt64) {
        self.frameEpoch = frameEpoch
    }

    func texture(for identity: SceneFrameTextureIdentity) -> MTLTexture? {
        textures[identity]
    }

    func completeNamedLayerTargetTexture(
        reference: SceneNamedTextureReference,
        frameEpoch: UInt64
    ) -> MTLTexture? {
        guard frameEpoch == self.frameEpoch else { return nil }
        return texture(for: .namedLayerTarget(reference))
    }

    struct Resource {
        struct Publication {
            struct Candidate { let content: SceneTextureContent }
            let texture: MTLTexture
            let candidate: Candidate
        }
        let publication: Publication
    }
    func completeNamedLayerTargetResource(
        reference: SceneNamedTextureReference,
        frameEpoch: UInt64
    ) -> Resource? {
        guard frameEpoch == self.frameEpoch,
              let texture = texture(for: .namedLayerTarget(reference)) else { return nil }
        return .init(publication: .init(
            texture: texture,
            candidate: .init(content: contents[.namedLayerTarget(reference)]
                ?? .color(.resolved(.premultipliedAlpha)))
        ))
    }

    func set(_ status: Status, for identity: SceneFrameTextureIdentity) {
        switch status {
        case let .ready(texture):
            readyPublicationCount += 1
            textures[identity] = texture
        }
    }

    @discardableResult
    func publishReservedNamedLayerTarget(
        reference: SceneNamedTextureReference,
        frameEpoch: UInt64,
        texture: MTLTexture,
        content: SceneTextureContent = .color(.resolved(.premultipliedAlpha))
    ) -> Bool {
        guard frameEpoch > 0 else { return false }
        typedPublicationCount += 1
        contents[.namedLayerTarget(reference)] = content
        set(.ready(texture), for: .namedLayerTarget(reference))
        return self.texture(
            for: .namedLayerTarget(reference)
        ) === texture
    }
}

final class SceneGPUCompletionTelemetry {
    init(phase: String) { _ = phase }
    func record(layerID: Int, encoded: Bool, on commandBuffer: MTLCommandBuffer) {
        _ = layerID
        _ = encoded
        _ = commandBuffer
    }
    func recordFailure(layerID: Int) { _ = layerID }
}

enum SceneTexturePurpose { case premultipliedColor, straightAlbedo }
enum SceneTextureSampling {
    case linearClamp
    case linearRepeat
    case nearestClamp
    case nearestRepeat
    var isResolvedForMaterialProgram: Bool { true }
    var usesClampBorderFallback: Bool { false }
    private var isNearest: Bool {
        switch self {
        case .nearestClamp, .nearestRepeat: true
        case .linearClamp, .linearRepeat: false
        }
    }
    private var isClamped: Bool {
        switch self {
        case .linearClamp, .nearestClamp: true
        case .linearRepeat, .nearestRepeat: false
        }
    }
    var imageLayerUniformMode: UInt32 {
        switch self {
        case .linearClamp: 0
        case .linearRepeat: 1
        case .nearestClamp: 2
        case .nearestRepeat: 3
        }
    }

    func applying(
        clampUVs: Bool?,
        noInterpolation: Bool?
    ) -> Self {
        let clamped = clampUVs ?? isClamped
        let nearest = noInterpolation ?? isNearest
        switch (nearest, clamped) {
        case (false, true): return .linearClamp
        case (false, false): return .linearRepeat
        case (true, true): return .nearestClamp
        case (true, false): return .nearestRepeat
        }
    }
}
enum StubAlpha: Equatable { case premultipliedAlpha, straightAlpha, opaque }
typealias SceneShaderColorRepresentation = StubAlpha
enum StubColor: Equatable { case resolved(StubAlpha) }
enum SceneTextureContent: Equatable {
    case color(StubColor)
    case data
    init(isResolved: Bool) { self = .color(.resolved(.premultipliedAlpha)) }
    var isResolved: Bool { true }
    var isColorContent: Bool { self != .data }
}

enum StubSourceIdentity { case raw }
typealias SceneTextureResourceIdentity = StubSourceIdentity

struct SceneTextureCandidate {
    let texture: MTLTexture
    let purpose: SceneTexturePurpose
    let content: SceneTextureContent
    let sampling: SceneTextureSampling
    let uvTransform: SceneTextureUVTransform
    var identity: StubSourceIdentity { .raw }
    var isSpriteSheet: Bool { false }
    var pixelFormat: MTLPixelFormat { texture.pixelFormat }
    // This older regression shell uses identity-only prepared candidates.
    // Actual metadata admission is exercised by the native-owner gate below.
    var physicalSize: CGSize { CGSize(width: texture.width, height: texture.height) }
    var mappedSize: CGSize { physicalSize }
    func axisAlignedSourceUVTransform() -> SceneTextureUVTransform? { uvTransform }

    func axisAlignedMappedUVScale(
        expectedPurpose: SceneTexturePurpose
    ) -> SIMD2<Float>? {
        _ = expectedPurpose
        return SIMD2(repeating: 1)
    }
}

struct SceneTextureUVTransform {
    let uniform0: SIMD4<Float>
    let uniform1: SIMD4<Float>
    var origin: SIMD2<Float> { .init(uniform0.x, uniform0.y) }
    var xAxis: SIMD2<Float> { .init(uniform0.z, uniform0.w) }
    var yAxis: SIMD2<Float> { .init(uniform1.x, uniform1.y) }
    var isFiniteAndNondegenerate: Bool { fatalError("sprite frame outside graph-only harness") }
    static let identity = Self(
        uniform0: SIMD4(1, 1, 0, 0),
        uniform1: SIMD4(0, 0, 0, 0)
    )
}

struct SceneLayerFragmentUniforms {
    var textureFrame0 = SIMD4<Float>.zero
    var textureFrame1 = SIMD4<Float>.zero
    var sourceSampling = SIMD2<UInt32>.zero
    var alpha: Float = 1
    var tint = SIMD4<Float>(repeating: 1)
    // The graph output scaffold uses only affine raw sources.
    mutating func projectSourceCapture(_ projection: simd_float4x4?) {}
    mutating func consumeCompletedMaterialSource(_ identity: StubSourceIdentity?) {}
    static func neutral() -> Self { .init() }
}

typealias ColorBlendBinder = () -> Void

enum SceneEffectSourceExtentContract: Equatable {
    case exactSamplingTexture
}

enum SceneMatrix {
    static func ortho(
        left: Float,
        right: Float,
        bottom: Float,
        top: Float,
        near: Float,
        far: Float
    ) -> simd_float4x4 {
        let rl = right - left
        let tb = top - bottom
        let fn = far - near
        return simd_float4x4(columns: (
            SIMD4(2 / rl, 0, 0, 0),
            SIMD4(0, 2 / tb, 0, 0),
            SIMD4(0, 0, -1 / fn, 0),
            SIMD4(-(right + left) / rl, -(top + bottom) / tb, -near / fn, 1)
        ))
    }

    static func scale(_ value: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(value, 1))
    }
}

struct SceneGeometryProduct {
    typealias AuxiliaryRetainer = (@escaping () -> Void) -> Void
    var prepare: ((MTLCommandBuffer, SIMD2<Int>, simd_float4x4, AuxiliaryRetainer) -> Void)? = nil
    let ownerLayerID: Int
    let samplingTexture: MTLTexture
    let resourceGeneration: UInt64
    let isPreparedForPublication: (MTLCommandBuffer) -> Bool
    var backgroundBounds: (() -> SIMD4<Float>?)? = nil
    let encode: (
        MTLRenderCommandEncoder,
        MTLTexture,
        MTLTexture?,
        simd_float4x4,
        SceneLayerFragmentUniforms,
        ColorBlendBinder?
    ) -> Bool
    let authoredSize: SIMD2<Float>
    let effectSourceExtentContract: SceneEffectSourceExtentContract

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

extension SIMD3 where Scalar == Float {
    init(_ values: [Double], fill: Float) {
        self.init(
            values.indices.contains(0) ? Float(values[0]) : fill,
            values.indices.contains(1) ? Float(values[1]) : fill,
            values.indices.contains(2) ? Float(values[2]) : fill
        )
    }
}

enum SceneCaptureGeometryResolver {
    struct Geometry {
        let pixelSize: CGSize
        let sourceUV: SceneTextureUVTransform
        let sourceProjection: simd_float4x4? = nil
    }
    static func resolve(
        kind: SceneUtilityLayer.Kind,
        layerMVP: simd_float4x4,
        viewportSize: CGSize
    ) -> Geometry? {
        return .init(pixelSize: viewportSize, sourceUV: .identity)
    }
}

final class SceneImageLayerPipeline {}

enum SceneOffscreenEffectRenderer {
    static func beginEncoder(commandBuffer: MTLCommandBuffer, target: MTLTexture) -> MTLRenderCommandEncoder? {
        fatalError("raw utility capture requires the native-owner probe")
    }
    static var lastTextureFrame0 = SIMD4<Float>.zero
    static var lastTextureFrame1 = SIMD4<Float>.zero
    static var lastSourceSampling = SIMD2<UInt32>.zero
    static var lastAlpha: Float = 0
    static var lastTint = SIMD4<Float>.zero

    static func captureSource(
        sourceTexture: MTLTexture,
        target: MTLTexture,
        sourceUniforms: SceneLayerFragmentUniforms,
        pipeline: SceneImageLayerPipeline,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        _ = sourceTexture
        _ = target
        lastTextureFrame0 = sourceUniforms.textureFrame0
        lastTextureFrame1 = sourceUniforms.textureFrame1
        lastSourceSampling = sourceUniforms.sourceSampling
        lastAlpha = sourceUniforms.alpha
        lastTint = sourceUniforms.tint
        _ = pipeline
        _ = commandBuffer
        return true
    }
}

final class SceneMainPassEncoder {
    private let texture: MTLTexture
    private let commandBuffer: MTLCommandBuffer

    init(texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        self.texture = texture
        self.commandBuffer = commandBuffer
    }

    func retainAuxiliaryRelease(_ release: @escaping () -> Void) {
        commandBuffer.addCompletedHandler { _ in release() }
    }

    func encodeOffscreen<Result>(
        _ body: (MTLCommandBuffer) -> Result
    ) -> Result {
        body(commandBuffer)
    }

    func withReadableTarget<Result>(
        _ body: (MTLTexture, MTLCommandBuffer) -> Result
    ) -> Result? {
        body(texture, commandBuffer)
    }
}

private func texture(
    _ device: MTLDevice,
    width: Int = 2,
    height: Int = 2,
    label: String
) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm,
        width: width,
        height: height,
        mipmapped: false
    )
    descriptor.usage = [.shaderRead, .renderTarget]
    descriptor.storageMode = .shared
    guard let result = device.makeTexture(descriptor: descriptor) else {
        fatalError("texture unavailable")
    }
    result.label = label
    return result
}
