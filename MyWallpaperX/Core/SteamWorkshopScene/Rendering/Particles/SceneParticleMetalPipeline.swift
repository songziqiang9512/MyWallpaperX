import Metal
import simd

nonisolated struct SceneParticleAutomaticColor {
    let texture: MTLTexture
    let uvScale: SIMD2<Float>
    let sampling: SceneParticleTextureSampling
    let ordinaryTextureUse: SceneTextureUse.Binding
    let originalAspect: Float
    let authoredAspect: Float

    init?(candidate: SceneTextureCandidate, originalAspect: Float) {
        guard !candidate.isSpriteSheet, originalAspect.isFinite, originalAspect > 0,
              let mappedUV = candidate.axisAlignedMappedUVScale(expectedPurpose: .straightAlbedo),
              let texture = SceneParticleColorTextureAdapter.adapt(candidate.texture) else { return nil }
        let physicalUV = SIMD2<Float>(repeating: 1)
        self.texture = texture
        self.uvScale = physicalUV
        sampling = candidate.sampling
        ordinaryTextureUse = candidate.ordinaryTextureUse ?? .init(width: texture.width, height: texture.height,
            baseMip: candidate.authoredBaseMip, mipCount: texture.mipmapLevelCount, reason: .projection)
        self.originalAspect = originalAspect
        authoredAspect = mappedUV == physicalUV ? originalAspect : Float(texture.width) / Float(texture.height)
    }
}

nonisolated struct SceneParticleDrawBatch {
    let layerID: Int
    let particlePath: String
    var texture: MTLTexture
    var colorUVScale: SIMD2<Float>
    let colorSampling: SceneParticleTextureSampling
    let refraction: SceneParticleRefractionBinding?
    var renderState: SceneParticlePipelineRenderState
    let childTemplateIndex: Int?
    let instances: [SceneParticleGPUInstance]
    let orientation: SceneParticleOrientation
    let orientationAxis: SIMD3<Float>?
    let usesPerspective: Bool
    var rendererIndex: Int = 0
    var usesSceneCamera: Bool = false
    var usesPerspectiveTrailEye: Bool = false
    /// Existing root RopeTrail admission, independent of Sprite material state.
    var inheritsNativeSceneCamera: Bool = false
    var referenceWorldFrame: simd_float4x4? = nil
    var sizeIsWorldSpace: Bool = false
    var spriteYScale: Float = 1
    var ignoresNativeSceneDepthWrite = false
    var ordinaryTextureUse: SceneTextureUse.Binding? = nil
    var usesAutomaticColor = false

    var readsSceneDepth: Bool {
        childTemplateIndex == nil
            && renderState.readsSceneDepth(usesSceneCamera: usesSceneCamera, isRefraction: refraction != nil)
    }

#if DEBUG
    var debugRendererComponentIndex: Int? = nil
    var debugRendererKind: String? = nil
#endif
}

nonisolated extension Array where Element == SceneParticleDrawBatch {
    @discardableResult
    mutating func replaceAutomaticColors(_ updates: [Int: SceneParticleAutomaticColor]) -> Bool {
        guard !updates.isEmpty else { return false }
        var changed = false
        for index in indices where self[index].usesAutomaticColor {
            guard let color = updates[self[index].layerID], self[index].texture !== color.texture
                    || self[index].ordinaryTextureUse != color.ordinaryTextureUse else { continue }
            self[index].texture = color.texture
            self[index].colorUVScale = color.uvScale
            self[index].ordinaryTextureUse = color.ordinaryTextureUse
            changed = true
        }
        return changed
    }
}

nonisolated private struct SceneParticleQuadVertex {
    var position: SIMD2<Float>
    var texcoord: SIMD2<Float>
}

nonisolated final class SceneParticleMetalPipeline {
    nonisolated struct PreparedBatch {
        let draw: SceneParticleDrawBatch
        let instanceBuffer: SceneParticleMetalInstanceBuffer
    }

    nonisolated private struct RefractionFragmentUniforms {
        let material: SIMD4<Float>
        let uvScales: SIMD4<Float>
        var ambientLighting: SIMD4<Float> = .zero
        var cutout: SIMD4<Float> = .zero
    }

    nonisolated private struct InstanceBufferKey: Hashable {
        let layerID: Int
        let childTemplateIndex: Int?
        let rendererIndex: Int
    }

    nonisolated struct BlendConfiguration {
        let sourceRGB: MTLBlendFactor
        let destinationRGB: MTLBlendFactor
        let sourceAlpha: MTLBlendFactor
        let destinationAlpha: MTLBlendFactor
    }

    private let device: MTLDevice
    let pipelineStates: [SceneParticlePipelineVariant: MTLRenderPipelineState]
    private let depthStates: [Int: MTLDepthStencilState]
    private let samplerStates: SceneParticleSamplerStateSet
    let framebufferSnapshot: SceneFramebufferSnapshot
    private let depthTargetPool = SceneParticleDepthTargetPool()
    private var instanceBuffers: [InstanceBufferKey: SceneParticleMetalInstanceBuffer] = [:]

    var renderTargetResidentByteCost: Int {
        framebufferSnapshot.residentByteCost + depthTargetPool.residentByteCost
    }

    private static let unitQuad: [SceneParticleQuadVertex] = [
        .init(position: SIMD2(-0.5, -0.5), texcoord: SIMD2(0, 1)),
        .init(position: SIMD2( 0.5, -0.5), texcoord: SIMD2(1, 1)),
        .init(position: SIMD2(-0.5,  0.5), texcoord: SIMD2(0, 0)),
        .init(position: SIMD2( 0.5,  0.5), texcoord: SIMD2(1, 0))
    ]

    init?(
        device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm,
        requiredVariants: Set<SceneParticlePipelineVariant> = SceneParticlePipelineVariant.standaloneDefaults,
        sceneDepthVariants: Set<SceneParticlePipelineVariant> = [],
        rasterSampleCount: Int = 1
    ) {
        let library: MTLLibrary?
        let coverageLibrary: MTLLibrary?
        if requiredVariants.contains(where: { $0.blendMode == .alphaToCoverage }) {
            let candidate = try? device.makeLibrary(
                source: sceneParticleShaderSource + sceneParticleCoverageShaderSource,
                options: nil
            )
            coverageLibrary = candidate
            // An optional coverage function failure must not retire healthy
            // ordinary particles. All compilation stays in launch preparation.
            library = candidate ?? (try? device.makeLibrary(source: sceneParticleShaderSource, options: nil))
        } else {
            coverageLibrary = nil
            library = try? device.makeLibrary(source: sceneParticleShaderSource, options: nil)
        }
        guard let library,
              let samplerStates = SceneParticleSamplerStateSet(device: device),
              let depthStates = Self.makeDepthStates(device: device,
                  sceneDepth: sceneDepthVariants.contains(where: \.usesDepthAttachment)) else {
            return nil
        }
        let vertex = library.makeFunction(name: "sceneParticleVert")
        var normalizedTarget = pixelFormat == .bgra8Unorm || pixelFormat == .rgba8Unorm
        let fragmentConstants = MTLFunctionConstantValues()
        fragmentConstants.setConstantValue(&normalizedTarget, type: .bool, index: 0)
        let fragment = try? library.makeFunction(name: "sceneParticleFrag", constantValues: fragmentConstants)
        let variants = requiredVariants.union(sceneDepthVariants)
        func refractionFragment(replacesRGB: Bool) -> MTLFunction? {
            guard variants.contains(where: {
                $0.isRefraction && ($0.blendMode == .normal) == replacesRGB
            }) else { return nil }
            let constants = MTLFunctionConstantValues()
            var replaces = replacesRGB
            constants.setConstantValue(&replaces, type: .bool, index: 1)
            return try? library.makeFunction(name: "sceneParticleRefractFrag", constantValues: constants)
        }
        let refractFragment = refractionFragment(replacesRGB: false)
        let replaceRefractFragment = refractionFragment(replacesRGB: true)
        let refractionVertex = refractFragment != nil || replaceRefractFragment != nil
            ? library.makeFunction(name: "sceneParticleRefractVert") : nil
        let coverageVertex = coverageLibrary?.makeFunction(name: "sceneParticleCoverageVert")
        let coverageFragment = coverageLibrary?.makeFunction(name: "sceneParticleCoverageFrag")
        var states: [SceneParticlePipelineVariant: MTLRenderPipelineState] = [:]
        for variant in variants {
            let usesCoverage = variant.blendMode == .alphaToCoverage
            if usesCoverage && variant.isRefraction { continue }
            let variantVertex = if usesCoverage {
                coverageVertex
            } else {
                variant.isRefraction ? refractionVertex : vertex
            }
            let variantFragment = if usesCoverage {
                coverageFragment
            } else if variant.isRefraction {
                variant.blendMode == .normal ? replaceRefractFragment : refractFragment
            } else {
                fragment
            }
            if let variantVertex, let variantFragment,
               let state = Self.makeState(
                   device: device, vertex: variantVertex, fragment: variantFragment,
                   pixelFormat: pixelFormat, blendMode: variant.blendMode,
                   depthPixelFormat: variant.usesDepthAttachment ? .depth32Float : .invalid
               ) {
                states[variant] = state
            } else if !usesCoverage && requiredVariants.contains(variant) {
                return nil
            }
        }
        if rasterSampleCount > 1 {
            for variant in variants where !variant.isRefraction && !variant.usesDepthAttachment {
                let blend = variant.blendMode
                guard blend != .normal else { continue }
                let coverage = blend == .alphaToCoverage
                guard let rootVertex = coverage ? coverageVertex : vertex,
                      let rootFragment = coverage ? coverageFragment : fragment else { continue }
                let key = SceneParticlePipelineVariant(blendMode: blend, usesDepthAttachment: true,
                    rasterSampleCount: rasterSampleCount)
                states[key] = Self.makeState(device: device, vertex: rootVertex, fragment: rootFragment,
                    pixelFormat: pixelFormat, blendMode: blend, depthPixelFormat: .depth32Float,
                    rasterSampleCount: rasterSampleCount)
            }
        }
        self.device = device
        pipelineStates = states
        self.depthStates = depthStates
        self.samplerStates = samplerStates
        framebufferSnapshot = SceneFramebufferSnapshot(
            device: device,
            label: "Scene particle refraction background"
        )
    }

    func retire(layerIDs: Set<Int>) {
        for key in instanceBuffers.keys.filter({ layerIDs.contains($0.layerID) }) {
            instanceBuffers.removeValue(forKey: key)
        }
    }

    func prepare(
        _ batches: [SceneParticleDrawBatch], isNativeRoot: (Int) -> Bool = { _ in false }
    ) -> [PreparedBatch] {
        batches.compactMap { batch in
            let key = InstanceBufferKey(layerID: batch.layerID,
                                        childTemplateIndex: batch.childTemplateIndex,
                                        rendererIndex: batch.rendererIndex)
            let buffer: SceneParticleMetalInstanceBuffer
            if let existing = instanceBuffers[key] {
                buffer = existing
            } else {
                buffer = SceneParticleMetalInstanceBuffer()
                instanceBuffers[key] = buffer
            }
            guard buffer.update(device: device, instances: batch.instances),
                  buffer.currentDrawState() != nil else { return nil }
            var draw = batch
            if batch.ignoresNativeSceneDepthWrite,
               pipelineStates[.init(blendMode: .translucent, usesDepthAttachment: false)] != nil,
               isNativeRoot(batch.layerID) {
                draw.renderState.depthWriteEnabled = false
            }
            return PreparedBatch(draw: draw, instanceBuffer: buffer)
        }
    }

    func cancel(_ batches: [PreparedBatch], on commandBuffer: MTLCommandBuffer) {
        guard commandBuffer.status == .notEnqueued else { return }
        for batch in batches {
            batch.instanceBuffer.cancelUncommittedSubmission(on: commandBuffer)
            batch.instanceBuffer.cancelPending()
        }
    }

    static func blendConfiguration(
        for mode: SceneParticlePipelineBlendMode
    ) -> BlendConfiguration {
        switch mode {
        case .translucent:
            BlendConfiguration(sourceRGB: .one, destinationRGB: .oneMinusSourceAlpha,
                sourceAlpha: .one, destinationAlpha: .oneMinusSourceAlpha)
        case .additive:
            BlendConfiguration(sourceRGB: .one, destinationRGB: .one,
                sourceAlpha: .one, destinationAlpha: .oneMinusSourceAlpha)
        case .normal:
            // Replace color in the existing associated destination without
            // altering the coverage owned by the preceding composition.
            BlendConfiguration(sourceRGB: .destinationAlpha, destinationRGB: .zero,
                sourceAlpha: .zero, destinationAlpha: .one)
        case .alphaToCoverage:
            BlendConfiguration(sourceRGB: .one, destinationRGB: .zero,
                sourceAlpha: .one, destinationAlpha: .zero)
        }
    }

    @discardableResult
    func draw(
        texture: MTLTexture,
        instances: SceneParticleMetalInstanceBuffer,
        uniforms: SceneParticleLayerUniforms,
        renderState: SceneParticlePipelineRenderState,
        colorUVScale: SIMD2<Float> = SIMD2(repeating: 1),
        colorSampling: SceneParticleTextureSampling,
        usesDepthAttachment: Bool = false,
        readsReverseDepth: Bool = false,
        rasterSampleCount: Int = 1,
        encoder: MTLRenderCommandEncoder,
        observeBindings: ((MTLTexture, SceneParticleRefractionBinding.NormalArguments?, MTLTexture?, Int) -> Void)? = nil
    ) -> Bool {
        let variant = SceneParticlePipelineVariant(
            blendMode: renderState.blendMode, usesDepthAttachment: usesDepthAttachment || rasterSampleCount > 1,
            rasterSampleCount: rasterSampleCount
        )
        guard let state = pipelineStates[variant],
              let drawState = instances.currentDrawState() else { return false }
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(state)
        if readsReverseDepth {
            encoder.setDepthStencilState(depthStates[Self.reverseReadDepthKey])
        } else if rasterSampleCount > 1 {
            encoder.setDepthStencilState(depthStates[0])
        } else if usesDepthAttachment {
            encoder.setDepthStencilState(depthState(for: renderState))
        }
        configureCull(renderState.cullMode, encoder: encoder)
        defer { encoder.setCullMode(.none) }
        var quad = Self.unitQuad
        encoder.setVertexBytes(
            &quad,
            length: quad.count * MemoryLayout<SceneParticleQuadVertex>.stride,
            index: 0
        )
        encoder.setVertexBuffer(drawState.buffer, offset: 0, index: 1)
        var uniformCopy = uniforms
        encoder.setVertexBytes(
            &uniformCopy,
            length: MemoryLayout<SceneParticleLayerUniforms>.stride,
            index: 2
        )
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: colorSampling),
            index: 0
        )
        var parameters = SIMD3<Float>(
            colorUVScale.x,
            colorUVScale.y,
            renderState.overbright
        )
        encoder.setFragmentBytes(
            &parameters,
            length: MemoryLayout<SIMD3<Float>>.stride,
            index: 0
        )
        encoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: Self.unitQuad.count,
            instanceCount: drawState.count
        )
        #if DEBUG
        observeBindings?(texture, nil, nil, drawState.count)
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        return true
    }

    func acquireDepthTarget(width: Int, height: Int,
                            on commandBuffer: MTLCommandBuffer) -> SceneParticleDepthTargetPool.Acquisition {
        depthTargetPool.acquire(device: device, width: width, height: height, on: commandBuffer)
    }

    func snapshot(
        target: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        framebufferSnapshot.capture(target: target, commandBuffer: commandBuffer)
    }

    @discardableResult
    func drawRefraction(
        texture: MTLTexture,
        binding: SceneParticleRefractionBinding,
        background: MTLTexture,
        instances: SceneParticleMetalInstanceBuffer,
        uniforms: SceneParticleLayerUniforms,
        renderState: SceneParticlePipelineRenderState,
        colorUVScale: SIMD2<Float>,
        colorSampling: SceneParticleTextureSampling,
        ambient: SIMD3<Float>? = nil,
        hdrEnabled: Bool = false,
        usesDepthAttachment: Bool = false,
        encoder: MTLRenderCommandEncoder,
        observeBindings: ((MTLTexture, SceneParticleRefractionBinding.NormalArguments?, MTLTexture?, Int) -> Void)? = nil
    ) -> Bool {
        let variant = SceneParticlePipelineVariant(
            isRefraction: true, blendMode: renderState.blendMode,
            usesDepthAttachment: usesDepthAttachment
        )
        guard let state = pipelineStates[variant],
              let drawState = instances.currentDrawState(),
              let normal = binding.resolvedNormalArguments() else { return false }
        var fragmentUniforms = RefractionFragmentUniforms(
            material: SIMD4(
                binding.amount, binding.overbright, Float(binding.colorEncoding.rawValue),
                (normal.usesParticleFrames ? 1 : 0)
                    + (normal.authoredFormat == .dxt5 ? 2 : 0)
                    + (normal.authoredFormat == nil ? 4 : 0)
            ),
            uvScales: SIMD4(colorUVScale.x, colorUVScale.y, normal.uvScale.x, normal.uvScale.y)
        )
        if binding.usesAmbientLighting {
            guard let ambient else { return false }
            fragmentUniforms.ambientLighting = SIMD4(ambient, hdrEnabled ? 2 : 1)
        }
        if let cutout = binding.cutout {
            fragmentUniforms.cutout = SIMD4(cutout, 1)
        }
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(state)
        if usesDepthAttachment {
            encoder.setDepthStencilState(depthState(for: renderState))
        }
        configureCull(renderState.cullMode, encoder: encoder)
        defer { encoder.setCullMode(.none) }
        bindGeometry(
            drawState: drawState,
            uniforms: uniforms,
            encoder: encoder
        )
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentTexture(normal.texture, index: 1)
        encoder.setFragmentTexture(background, index: 2)
        encoder.setFragmentSamplerState(
            samplerStates.state(for: colorSampling),
            index: 0
        )
        encoder.setFragmentSamplerState(
            samplerStates.state(for: normal.sampling),
            index: 1
        )
        encoder.setFragmentBytes(
            &fragmentUniforms,
            length: MemoryLayout<RefractionFragmentUniforms>.stride,
            index: 0
        )
        encoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: Self.unitQuad.count,
            instanceCount: drawState.count
        )
        #if DEBUG
        observeBindings?(texture, normal, background, drawState.count)
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: true)
#endif
        return true
    }

    private func bindGeometry(
        drawState: (buffer: MTLBuffer, count: Int),
        uniforms: SceneParticleLayerUniforms,
        encoder: MTLRenderCommandEncoder
    ) {
        var quad = Self.unitQuad
        encoder.setVertexBytes(
            &quad,
            length: quad.count * MemoryLayout<SceneParticleQuadVertex>.stride,
            index: 0
        )
        encoder.setVertexBuffer(drawState.buffer, offset: 0, index: 1)
        var uniformCopy = uniforms
        encoder.setVertexBytes(
            &uniformCopy,
            length: MemoryLayout<SceneParticleLayerUniforms>.stride,
            index: 2
        )
    }

    private func configureCull(
        _ mode: SceneParticlePipelineCullMode,
        encoder: MTLRenderCommandEncoder
    ) {
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(mode == .back ? .back : .none)
    }

    private func depthState(
        for state: SceneParticlePipelineRenderState
    ) -> MTLDepthStencilState? {
        depthStates[(state.depthTestEnabled ? 2 : 0) | (state.depthWriteEnabled ? 1 : 0)]
    }

    private static let reverseReadDepthKey = 4

    func supportsSceneDepth(for blend: SceneParticlePipelineBlendMode) -> Bool {
        depthStates[Self.reverseReadDepthKey] != nil
            && pipelineStates[.init(blendMode: blend, usesDepthAttachment: true)] != nil
    }

    func supportsMultisampleRoot(
        _ batches: [PreparedBatch], samples: Int, allowsAlphaCoverage: Bool = false
    ) -> Bool {
        batches.allSatisfy { prepared in
            let draw = prepared.draw
            let blend = draw.renderState.blendMode
            return draw.refraction == nil && !draw.renderState.depthWriteEnabled
                && (blend != .alphaToCoverage || (allowsAlphaCoverage
                    && !draw.renderState.depthTestEnabled && !draw.usesPerspective))
                && pipelineStates[.init(blendMode: blend, usesDepthAttachment: true,
                    rasterSampleCount: samples)] != nil
        }
    }

    private static func makeState(
        device: MTLDevice,
        vertex: MTLFunction,
        fragment: MTLFunction,
        pixelFormat: MTLPixelFormat,
        blendMode: SceneParticlePipelineBlendMode,
        depthPixelFormat: MTLPixelFormat = .invalid,
        rasterSampleCount: Int = 1
    ) -> MTLRenderPipelineState? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.depthAttachmentPixelFormat = depthPixelFormat
        descriptor.rasterSampleCount = rasterSampleCount
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        switch blendMode {
        case .normal, .translucent, .additive:
            attachment.isBlendingEnabled = true
        case .alphaToCoverage:
            attachment.isBlendingEnabled = false
            descriptor.isAlphaToCoverageEnabled = true
            descriptor.isAlphaToOneEnabled = true
        }
        let blend = blendConfiguration(for: blendMode)
        attachment.sourceRGBBlendFactor = blend.sourceRGB
        attachment.destinationRGBBlendFactor = blend.destinationRGB
        attachment.sourceAlphaBlendFactor = blend.sourceAlpha
        attachment.destinationAlphaBlendFactor = blend.destinationAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func makeDepthStates(
        device: MTLDevice, sceneDepth: Bool
    ) -> [Int: MTLDepthStencilState]? {
        var states: [Int: MTLDepthStencilState] = [:]
        for depthTest in [false, true] {
            for depthWrite in [false, true] {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = depthTest ? .lessEqual : .always
                descriptor.isDepthWriteEnabled = depthWrite
                let key = (depthTest ? 2 : 0) | (depthWrite ? 1 : 0)
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    return nil
                }
                states[key] = state
            }
        }
        if sceneDepth {
            let readOnlyScene = MTLDepthStencilDescriptor()
            readOnlyScene.depthCompareFunction = .greaterEqual
            states[reverseReadDepthKey] = device.makeDepthStencilState(descriptor: readOnlyScene)
        }
        return states
    }
}
