import Metal
import simd

// Quad vertex laid out to match the MSL struct QuadVertex below.
// Position is in model space (unit quad centered at origin); the model
// matrix scales it to the layer's size and places it in world space.
nonisolated struct SceneQuadVertex {
    var position: SIMD2<Float>
    var texcoord: SIMD2<Float>
    var vertexCoverage: Float = 1
    var modelZ: Float = 0
}

nonisolated enum SceneLayerBlendMode {
    case sourceOver
    case alphaWeightedAdditive
}

// Only visible world-space composition receives Fog; raw/source captures
// retain this disabled value. Layout matches SceneDistanceFog.metalh.
nonisolated struct SceneImageDistanceFogUniforms {
    var color: SIMD4<Float> = .zero
    var range: SIMD4<Float> = .zero
    var cameraRelativeOrigin: SIMD4<Float> = .zero
    var modelX: SIMD4<Float> = .zero
    var modelY: SIMD4<Float> = .zero
}

// Per-layer uniform packed for setFragmentBytes. Layout matches MSL struct
// LayerFragmentUniforms below; all vector fields stay 16-byte aligned.
nonisolated struct SceneLayerFragmentUniforms {
    var time: Float
    var alpha: Float
    var dependencyBlendMode: UInt32
    var usesDependencyBlend: UInt32
    var cursorUV: SIMD2<Float>   // Reserved by the existing fragment layout; built-in draws use zero.
    /// x: bit 0 repeats; bit 1 selects nearest; mode 4 filters a single-level mesh color.
    /// y: straight input, preserve straight RGB, glyph prefix, and projective source bits.
    var sourceSampling: SIMD2<UInt32>
    var tint: SIMD4<Float>
    var textureFrame0: SIMD4<Float>
    var textureFrame1: SIMD4<Float>
    var distanceFog: SceneImageDistanceFogUniforms = .init()
    var sourceCaptureProjection: simd_float4x4 = matrix_identity_float4x4
}

nonisolated struct ScenePuppetReflectionBinding {
    nonisolated struct Uniforms {
        let model: simd_float4x4
        let viewProjection: simd_float4x4
        let normalAxis: SIMD4<Float>
        let view: SIMD4<Float>
        let normalFrame0: SIMD4<Float>
        let normalFrame1: SIMD4<Float>
        let mapFrame0: SIMD4<Float>
        let mapFrame1: SIMD4<Float>
        let material: SIMD4<Float>
        let sampling: SIMD4<UInt32>
    }

    nonisolated struct Material {
        let pipeline: MTLRenderPipelineState
        let normal: MTLTexture
        let map: MTLTexture?
        let uniforms: Uniforms

    }

    let pipeline: MTLRenderPipelineState
    let normal: MTLTexture
    let materialMap: MTLTexture?
    let environment: MTLTexture
    let observeSample: (() -> Void)?
    let uniforms: Uniforms
#if DEBUG
    var observedProducer: (frameIndex: UInt64, commandBufferObservationID: UUID)? = nil
#endif

    func bind(encoder: MTLRenderCommandEncoder, texture: MTLTexture, mvp: simd_float4x4,
              layer: SceneLayerFragmentUniforms) {
        encoder.setRenderPipelineState(pipeline)
        var mvp = mvp
        var layer = layer
        var uniforms = uniforms
        encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 1)
        encoder.setFragmentBytes(&layer, length: MemoryLayout<SceneLayerFragmentUniforms>.size, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 2)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentTexture(normal, index: 3)
        encoder.setFragmentTexture(materialMap ?? texture, index: 4)
        encoder.setFragmentTexture(environment, index: 5)
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
    }
}

nonisolated struct SceneImageLayerPipeline {
    let pixelFormat: MTLPixelFormat
    let state: MTLRenderPipelineState
    private let multisampleState: (sampleCount: Int, pipeline: MTLRenderPipelineState)?
    private let multisampleColorOnlyState: (sampleCount: Int, pipeline: MTLRenderPipelineState)?
    private let multisampleSeedState: MTLRenderPipelineState?
    nonisolated private enum DepthMode: Hashable {
        case readOnly, readWrite, writeOnly
    }
    private let multisampleDepthWriter: MTLRenderPipelineState?
    private let depthBindings: [DepthMode: (pipeline: MTLRenderPipelineState, stencil: MTLDepthStencilState)]
    private let additiveMaterialState: MTLRenderPipelineState?
    private let normalDepthMaterialState: MTLRenderPipelineState?
    private let disabledDepthStencilState: MTLDepthStencilState
    private let supportsTranslucentMaterialState: Bool
    var multisampleRasterSampleCount: Int { multisampleState?.sampleCount ?? 1 }
    var supportsMultisampleColorSeed: Bool { multisampleSeedState != nil }
    var supportsReadOnlyDepth: Bool {
        depthBindings[.readOnly] != nil
    }

    // Unit quad centered at origin, +Y up. The vertex MVP scales/translates it
    // into world space. UV convention: top-left (0,0) -> matches the flip done
    // by SceneTextureLoader.
    //
    // triangleStrip order: BL → BR → TL → TR.
    private static let unitQuadVertices: [SceneQuadVertex] = [
        SceneQuadVertex(position: SIMD2(-0.5, -0.5), texcoord: SIMD2(0, 1)),
        SceneQuadVertex(position: SIMD2( 0.5, -0.5), texcoord: SIMD2(1, 1)),
        SceneQuadVertex(position: SIMD2(-0.5,  0.5), texcoord: SIMD2(0, 0)),
        SceneQuadVertex(position: SIMD2( 0.5,  0.5), texcoord: SIMD2(1, 0))
    ]

    init?(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        blendMode: SceneLayerBlendMode = .sourceOver,
        library injectedLibrary: MTLLibrary? = nil,
        preparesDepth: Bool = false,
        preparesReadOnlyDepth: Bool = false,
        preparesAdditive: Bool = false,
        preparesNormalDepth: Bool = false,
        rasterSampleCount: Int = 1,
        preparesMultisampleSeed: Bool = true,
        preparesMultisampleColorOnly: Bool = false
    ) {
        guard let library = injectedLibrary ?? device.makeDefaultLibrary(),
              let vertFn = library.makeFunction(name: "sceneImageLayerVert") else { return nil }
        let constants = MTLFunctionConstantValues()
        var weightsSourceAlpha = blendMode == .alphaWeightedAdditive
        constants.setConstantValue(&weightsSourceAlpha, type: .bool, index: 0)
        guard let fragFn = try? library.makeFunction(
            name: "sceneImageLayerFrag", constantValues: constants
        ) else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertFn
        descriptor.fragmentFunction = fragFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        // The image fragment associates straight input exactly once. Additive
        // drawing independently weights source RGB by authored coverage before
        // layer opacity; both use ONE for source RGB here.
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = blendMode == .alphaWeightedAdditive ? .one : .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        // Metal API validation requires an explicit state even without a depth
        // attachment. Match the model pipeline's no-test/no-write reset.
        let disabledDepthDescriptor = MTLDepthStencilDescriptor()
        disabledDepthDescriptor.depthCompareFunction = .always
        disabledDepthDescriptor.isDepthWriteEnabled = false
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor),
              let disabledDepthState = device.makeDepthStencilState(descriptor: disabledDepthDescriptor)
        else { return nil }
        self.state = state
        disabledDepthStencilState = disabledDepthState
        self.pixelFormat = pixelFormat
        supportsTranslucentMaterialState = blendMode == .sourceOver
        if rasterSampleCount > 1, blendMode == .sourceOver,
           device.supportsTextureSampleCount(rasterSampleCount) {
            descriptor.rasterSampleCount = rasterSampleCount
            descriptor.depthAttachmentPixelFormat = .depth32Float
            multisampleState = (try? device.makeRenderPipelineState(descriptor: descriptor))
                .map { (rasterSampleCount, $0) }
            if preparesMultisampleSeed, let seedFragment = library.makeFunction(name: "sceneMainColorSeed") {
                descriptor.fragmentFunction = seedFragment
                descriptor.colorAttachments[0].isBlendingEnabled = false
                multisampleSeedState = try? device.makeRenderPipelineState(descriptor: descriptor)
                descriptor.fragmentFunction = fragFn
                descriptor.colorAttachments[0].isBlendingEnabled = true
            } else { multisampleSeedState = nil }
            descriptor.depthAttachmentPixelFormat = .invalid
            multisampleColorOnlyState = preparesMultisampleColorOnly
                ? (try? device.makeRenderPipelineState(descriptor: descriptor)).map { (rasterSampleCount, $0) }
                : nil
            descriptor.rasterSampleCount = 1
        } else {
            multisampleState = nil
            multisampleSeedState = nil
            multisampleColorOnlyState = nil
        }
        if preparesAdditive && blendMode == .sourceOver {
            // This uses the ordinary fragment: straight input is associated
            // once, while an already-associated graph output stays unchanged.
            // Only RGB background retention changes; alpha writing is the
            // same as the existing source-over pipeline.
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
            additiveMaterialState = try? device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        } else {
            additiveMaterialState = nil
        }
        if (preparesDepth || preparesReadOnlyDepth) && blendMode == .sourceOver {
            descriptor.depthAttachmentPixelFormat = .depth32Float
            func makeDepthPipeline(samples: Int) -> MTLRenderPipelineState? {
                descriptor.rasterSampleCount = samples
                return try? device.makeRenderPipelineState(descriptor: descriptor)
            }
            let depthSamples = multisampleState?.sampleCount ?? 1
            let readOnlyPipeline = makeDepthPipeline(samples: 1)
            var discardsEmptyDepthWrites = true
            constants.setConstantValue(&discardsEmptyDepthWrites, type: .bool, index: 1)
            let writingPipeline: MTLRenderPipelineState?
            if preparesDepth, let writer = try? library.makeFunction(
                name: "sceneImageLayerFrag", constantValues: constants
            ) {
                descriptor.fragmentFunction = writer
                writingPipeline = makeDepthPipeline(samples: 1)
                multisampleDepthWriter = depthSamples > 1 ? makeDepthPipeline(samples: depthSamples) : nil
            } else {
                writingPipeline = nil
                multisampleDepthWriter = nil
            }
            descriptor.rasterSampleCount = 1
            var bindings: [DepthMode: (MTLRenderPipelineState, MTLDepthStencilState)] = [:]
            for mode in preparesDepth ? [DepthMode.readOnly, .readWrite, .writeOnly] : [.readOnly] {
                guard let pipeline = mode == .readOnly ? readOnlyPipeline : writingPipeline else { continue }
                let depthDescriptor = MTLDepthStencilDescriptor()
                depthDescriptor.depthCompareFunction = mode == .writeOnly ? .always : .greaterEqual
                depthDescriptor.isDepthWriteEnabled = mode != .readOnly
                if let stencil = device.makeDepthStencilState(descriptor: depthDescriptor) {
                    bindings[mode] = (pipeline, stencil)
                }
            }
            depthBindings = bindings
            if preparesNormalDepth {
                var overwritesStraightRGB = true
                constants.setConstantValue(&overwritesStraightRGB, type: .bool, index: 2)
                descriptor.colorAttachments[0].isBlendingEnabled = false
                descriptor.colorAttachments[0].writeMask = [.red, .green, .blue]
                if let fragment = try? library.makeFunction(
                    name: "sceneImageLayerFrag", constantValues: constants
                ) {
                    descriptor.fragmentFunction = fragment
                    normalDepthMaterialState = try? device.makeRenderPipelineState(descriptor: descriptor)
                } else { normalDepthMaterialState = nil }
            } else { normalDepthMaterialState = nil }
        } else {
            depthBindings = [:]
            multisampleDepthWriter = nil
            normalDepthMaterialState = nil
        }
    }

    func supports(_ renderState: SceneMaterialRenderState, rasterSampleCount: Int = 1) -> Bool {
        if rasterSampleCount != 1 {
            guard multisampleState?.sampleCount == rasterSampleCount,
                  renderState.supportsImageTranslucent else { return false }
            guard let mode = Self.depthMode(for: renderState) else { return true }
            return depthBindings[mode] != nil
                && (mode == .readOnly || multisampleDepthWriter != nil)
        }
        if renderState.supportsImageAdditiveRGB { return additiveMaterialState != nil }
        if renderState.supportsImageNormalDepth, let mode = Self.depthMode(for: renderState) {
            return normalDepthMaterialState != nil && depthBindings[mode] != nil
        }
        guard supportsTranslucentMaterialState, renderState.supportsImageTranslucent else { return false }
        guard let mode = Self.depthMode(for: renderState) else { return true }
        return depthBindings[mode] != nil
    }

    private static func depthMode(for state: SceneMaterialRenderState) -> DepthMode? {
        if state.depthTest == .enabled {
            return state.depthWrite == .enabled ? .readWrite : .readOnly
        }
        return state.depthWrite == .enabled ? .writeOnly : nil
    }

    func bind(encoder: MTLRenderCommandEncoder) {
        bind(state, encoder: encoder)
    }

    func bind(encoder: MTLRenderCommandEncoder, rasterSampleCount: Int) -> Bool {
        if rasterSampleCount == 1 {
            bind(encoder: encoder)
        } else {
            guard let multisampleState,
                  multisampleState.sampleCount == rasterSampleCount else { return false }
            bind(multisampleState.pipeline, encoder: encoder)
        }
        return true
    }

    var multisampleColorOnlyBinding: (samples: Int, bind: (MTLRenderCommandEncoder) -> Void)? {
        guard let multisampleColorOnlyState else { return nil }
        return (multisampleColorOnlyState.sampleCount, { bind(multisampleColorOnlyState.pipeline, encoder: $0) })
    }

    private func bind(_ pipelineState: MTLRenderPipelineState, encoder: MTLRenderCommandEncoder) {
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(disabledDepthStencilState)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.none)
        Self.bindQuad(encoder: encoder)
    }

    func seedMultisampleColor(from source: MTLTexture, origin: MTLOrigin = .init(),
                              encoder: MTLRenderCommandEncoder) {
        guard let multisampleSeedState else { return }
        bind(multisampleSeedState, encoder: encoder)
        var clipQuad = simd_float4x4(diagonal: SIMD4<Float>(2, 2, 1, 1))
        encoder.setVertexBytes(&clipQuad, length: MemoryLayout<simd_float4x4>.size, index: 1)
        encoder.setFragmentTexture(source, index: 0)
        var pixelOffset = SIMD2(UInt32(origin.x), UInt32(origin.y))
        encoder.setFragmentBytes(&pixelOffset, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
#if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
#endif
    }

    func bindReadOnlyDepth(encoder: MTLRenderCommandEncoder) -> Bool {
        guard supportsReadOnlyDepth else { return false }
        return bindDepth(encoder: encoder, mode: .readOnly, cullMode: .none)
    }

    static func preparePuppetReflection(device: MTLDevice, pixelFormat: MTLPixelFormat,
                                        atlas: Bool = false) -> MTLRenderPipelineState? {
        guard pixelFormat == .bgra8Unorm, let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: atlas
                ? "scenePuppetAtlasReflectionVert" : "sceneImageLayerVert") else { return nil }
        let fragment = if atlas {
            library.makeFunction(name: "scenePuppetAtlasReflectionFrag")
        } else {
            try? library.makeFunction(name: "scenePuppetReflectionFrag", constantValues: MTLFunctionConstantValues())
        }
        guard let fragment else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        if atlas {
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
            descriptor.colorAttachments[0].writeMask = [.red, .green, .blue]
        } else {
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    func bind(encoder: MTLRenderCommandEncoder, renderState: SceneMaterialRenderState,
              rasterSampleCount: Int = 1) -> Bool {
        guard supports(renderState, rasterSampleCount: rasterSampleCount) else { return false }
        if renderState.supportsImageAdditiveRGB {
            guard let additiveMaterialState else { return false }
            bind(additiveMaterialState, encoder: encoder)
            return true
        }
        let cullMode: MTLCullMode = renderState.cullMode == .normal ? .back : .none
        guard let mode = Self.depthMode(for: renderState) else {
            guard bind(encoder: encoder, rasterSampleCount: rasterSampleCount) else { return false }
            encoder.setCullMode(cullMode)
            return true
        }
        let pipeline = rasterSampleCount == 1
            ? (renderState.supportsImageNormalDepth ? normalDepthMaterialState : nil)
            : (mode == .readOnly ? multisampleState?.pipeline : multisampleDepthWriter)
        return bindDepth(encoder: encoder, mode: mode, cullMode: cullMode, pipeline: pipeline)
    }

    private func bindDepth(
        encoder: MTLRenderCommandEncoder, mode: DepthMode, cullMode: MTLCullMode,
        pipeline: MTLRenderPipelineState? = nil
    ) -> Bool {
        guard let binding = depthBindings[mode] else { return false }
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(pipeline ?? binding.pipeline)
        encoder.setDepthStencilState(binding.stencil)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(cullMode)
        Self.bindQuad(encoder: encoder)
        return true
    }

    static func bindQuad(encoder: MTLRenderCommandEncoder) {
        var vertices = Self.unitQuadVertices
        encoder.setVertexBytes(
            &vertices,
            length: vertices.count * MemoryLayout<SceneQuadVertex>.stride,
            index: 0
        )
    }

    /// Zero scale disables clipping. Ordinary draws bind a source placeholder
    /// so a previous mesh part cannot leave its mask state on this encoder.
    static func bindClipMask(
        encoder: MTLRenderCommandEncoder,
        texture: MTLTexture,
        transform: SIMD4<Float> = .zero
    ) {
        var transformCopy = transform
        encoder.setFragmentTexture(texture, index: 2)
        encoder.setFragmentBytes(&transformCopy, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
    }

    func drawLayer(
        texture: MTLTexture,
        dependencyTexture: MTLTexture? = nil,
        mvp: simd_float4x4,
        uniforms: SceneLayerFragmentUniforms,
        encoder: MTLRenderCommandEncoder
    ) {
        var mvpCopy = mvp
        encoder.setVertexBytes(&mvpCopy, length: MemoryLayout<simd_float4x4>.size, index: 1)
        var uniformsCopy = uniforms
        encoder.setFragmentBytes(&uniformsCopy, length: MemoryLayout<SceneLayerFragmentUniforms>.size, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentTexture(dependencyTexture ?? texture, index: 1)
        Self.bindClipMask(encoder: encoder, texture: texture)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: false)
#endif
    }
}
