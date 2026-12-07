import Metal

/// Scene-level bloom post-process configuration parsed from authored
/// `general` bloom keys (user-directed 2026-09-26; reference: the
/// MirageWallpaper `__bloom` LDR post-process chain).
nonisolated struct SceneBloomConfiguration: Codable, Equatable, Sendable {
    nonisolated enum Preparation {
        case disabled, zeroContribution, pipeline
    }

    /// Authored HDR Bloom parameters. Display EDR is a separate terminal policy.
    nonisolated struct HDR: Codable, Equatable, Sendable {
        let strength: Float
        let threshold: Float
        let scatter: Float
        let feather: Float
        let iterations: Float

        var canBuildPyramid: Bool {
            strength > 0 && strength.isFinite && threshold.isFinite && scatter.isFinite
                && feather.isFinite && iterations >= 2 && iterations.isFinite
        }
    }
    let enabled: Bool
    let strength: Float
    let threshold: Float
    let tint: SIMD3<Float>
    var hdr: HDR? = nil
    var suppressedByQuality: Bool? = nil

    var allowsBloom: Bool { suppressedByQuality != true }
    var hdrTintIsBlack: Bool { tint == .zero }

    var suppressed: Self {
        Self(enabled: false, strength: strength, threshold: threshold, tint: tint, suppressedByQuality: true)
    }

    func preparation(for pixelFormat: MTLPixelFormat,
                     definitions: SceneDynamicSnapshotDefinitionIndex) -> Preparation {
        guard allowsBloom, enabled || definitions.contains(.scene(.bloomEnabled)) else { return .disabled }
        guard hdr == nil, pixelFormat == .bgra8Unorm, !standardContributes(to: pixelFormat) else { return .pipeline }
        if definitions.contains(.scene(.bloomStrength)) || definitions.contains(.scene(.bloomThreshold))
            || definitions.contains(.scene(.bloomTint)) {
            return .pipeline
        }
        return .zeroContribution
    }

    func standardContributes(to pixelFormat: MTLPixelFormat) -> Bool {
        guard strength != 0 else { return false }
        guard pixelFormat == .bgra8Unorm, threshold.isFinite else { return true }
        let gainLimit = Float.greatestFiniteMagnitude / 2
        if threshold >= 1 && strength.isFinite && tint.x.isFinite && tint.y.isFinite && tint.z.isFinite {
            // The normalized extraction is zero. Keep any reassociation of the 2× saturation gain finite.
            let strengthMagnitude = max(1, Double(strength.magnitude))
            let tintMagnitude = max(1, Double(tint.x.magnitude), Double(tint.y.magnitude), Double(tint.z.magnitude))
            if strengthMagnitude * tintMagnitude <= Double(gainLimit) { return false }
        }
        // Saturation boost can double a normalized sample before multiplying by tint.
        return tint != .zero || !(strength.magnitude <= gainLimit)
    }

    func consumes(_ field: SceneDynamicSceneField) -> Bool {
        switch field {
        case .clearColor: true
        case .bloomEnabled, .bloomTint: allowsBloom
        case .bloomStrength, .bloomThreshold: allowsBloom && hdr == nil
        case .bloomHDRStrength, .bloomHDRThreshold, .bloomHDRScatter,
             .bloomHDRFeather, .bloomHDRIterations: allowsBloom && hdr != nil
        }
    }

    /// Read the current frame through the existing typed property snapshot.
    /// Absent or non-representable values retain the authored configuration.
    nonisolated func resolving(_ snapshot: SceneDynamicSnapshot,
                               frozenUserValues: [SceneDynamicTarget: SceneDynamicValue]? = nil) -> Self {
        guard allowsBloom else { return self }
        func value(_ field: SceneDynamicSceneField) -> SceneDynamicValue? {
            let target = SceneDynamicTarget.scene(field)
            guard let resolved = snapshot[target] else { return nil }
            guard let frozenUserValues, resolved.source == .authored || resolved.source == .userProperty else {
                return resolved.value
            }
            return frozenUserValues[target] ?? snapshot.authoredValue(for: target)
        }
        let enabledValue = value(.bloomEnabled)
        guard enabled || enabledValue != nil else { return self }
        func scalar(_ field: SceneDynamicSceneField, fallback: Float) -> Float {
            guard case let .scalar(value)? = value(field),
                  Float(value).isFinite else { return fallback }
            return Float(value)
        }
        var resolvedEnabled = enabled
        if case let .bool(value)? = enabledValue {
            resolvedEnabled = value
        }
        var resolvedTint = tint
        if case let .vector3(x, y, z)? = value(.bloomTint) {
            let value = SIMD3<Float>(Float(x), Float(y), Float(z))
            if value.x.isFinite && value.y.isFinite && value.z.isFinite {
                resolvedTint = value
            }
        }
        return Self(
            enabled: resolvedEnabled,
            strength: scalar(.bloomStrength, fallback: strength),
            threshold: scalar(.bloomThreshold, fallback: threshold),
            tint: resolvedTint,
            hdr: hdr.map { configuration in
                HDR(
                    strength: scalar(.bloomHDRStrength, fallback: configuration.strength),
                    threshold: scalar(.bloomHDRThreshold, fallback: configuration.threshold),
                    scatter: scalar(.bloomHDRScatter, fallback: configuration.scatter),
                    feather: scalar(.bloomHDRFeather, fallback: configuration.feather),
                    iterations: scalar(.bloomHDRIterations, fallback: configuration.iterations)
                )
            }
        )
    }

    nonisolated static let disabled = SceneBloomConfiguration(
        enabled: false, strength: 1, threshold: 0.65, tint: SIMD3(1, 1, 1)
    )
}

/// Scene post processing in one owner. Standard Bloom retains its existing
/// quarter/eighth-resolution blur. Authored HDR selects a separate prepared
/// multiscale pipeline, preserving superwhite energy until terminal display.
/// Both routes add to the completed source only after all intermediates succeed.
/// Pipeline and resource failures skip this optional effect.
nonisolated final class SceneBloomPostProcess {
    private let device: MTLDevice
    private let brightPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private let combinePipeline: MTLRenderPipelineState
    private let hdrUpsample: (pipeline: MTLRenderPipelineState, readsAttachment: Bool)?
    private var hdrTargets: HDRTargets?
    private var textureFailureLogged = false
    private var standardTargets: (mip1: MTLTexture, mip2: MTLTexture)?
    private(set) var pendingStandardTargetRetirement: UUID?

    private let pixelFormat: MTLPixelFormat
    var usesHDR: Bool { hdrUpsample != nil }

    /// Prepare the complete pipeline set once at renderer creation. A partial
    /// set is never published and cannot trigger compiler work during encode.
    init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm, hdrEnabled: Bool = false) {
        self.device = device
        self.pixelFormat = pixelFormat
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "sceneBloomVertex"),
              let bright = library.makeFunction(name: hdrEnabled ? "sceneBloomHDRBrightFragment" : "sceneBloomBrightFragment"),
              let blur = library.makeFunction(name: hdrEnabled ? "sceneBloomHDRDownsampleFragment" : "sceneBloomBlurFragment"),
              let combine = library.makeFunction(name: hdrEnabled ? "sceneBloomHDRCombineFragment" : "sceneBloomCombineFragment") else {
#if DEBUG
            NSLog("MWX Scene bloom: default library functions unavailable")
#endif
            return nil
        }
        func descriptor(
            _ fragment: MTLFunction, additive: Bool = false
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            descriptor.colorAttachments[0].isBlendingEnabled = additive
            if additive {
                descriptor.colorAttachments[0].rgbBlendOperation = .add
                descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
                descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
                descriptor.colorAttachments[0].alphaBlendOperation = .add
                descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
                descriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            return descriptor
        }
        do {
            if hdrEnabled {
                guard pixelFormat == .rgba16Float else { return nil }
                if device.supportsFamily(.apple2),
                   let fragment = library.makeFunction(name: "sceneBloomHDRUpsampleAttachmentFragment"),
                   let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor(fragment)) {
                    hdrUpsample = (pipeline, true)
                } else {
                    guard let fragment = library.makeFunction(name: "sceneBloomHDRUpsampleFragment") else {
                        return nil
                    }
                    hdrUpsample = (try device.makeRenderPipelineState(descriptor: descriptor(fragment)), false)
                }
            } else {
                hdrUpsample = nil
            }
            brightPipeline = try device.makeRenderPipelineState(
                descriptor: descriptor(bright)
            )
            blurPipeline = try device.makeRenderPipelineState(
                descriptor: descriptor(blur)
            )
            combinePipeline = try device.makeRenderPipelineState(
                descriptor: descriptor(combine, additive: true)
            )
        } catch {
#if DEBUG
            NSLog(
                "MWX Scene bloom: pipeline state rejected: %@",
                String(describing: error)
            )
#endif
            return nil
        }
    }

    /// Reserve the same physical intermediates used by terminal encode, before
    /// optional shadow consumes the shared GPU quota. No GPU commands are emitted.
    func prepareCapacity(configuration: SceneBloomConfiguration, source: MTLTexture) -> Bool {
        guard configuration.enabled else { return true }
        guard source.pixelFormat == pixelFormat, source.device === device else { return false }
        if usesHDR {
            guard let hdr = configuration.hdr,
                  let plan = hdrPlan(hdr, tintIsBlack: configuration.hdrTintIsBlack, source: source)
            else { return true }
            return prepareHDRTargets(plan.dimensions) != nil
        }
        guard configuration.standardContributes(to: pixelFormat) else { return true }
        return intermediateTargets(matching: source) != nil
    }

    func setStandardTargetsRetiring(_ retiring: Bool) {
        pendingStandardTargetRetirement = retiring && standardTargets != nil ? UUID() : nil
    }

    func completeStandardTargetRetirement(_ marker: UUID) {
        guard pendingStandardTargetRetirement == marker else { return }
        pendingStandardTargetRetirement = nil
        standardTargets = nil
    }

    private func intermediateTargets(matching source: MTLTexture) -> (mip1: MTLTexture, mip2: MTLTexture)? {
        let quarter = SIMD2(max(1, source.width / 4), max(1, source.height / 4))
        if let standardTargets,
           standardTargets.mip1.width == quarter.x, standardTargets.mip1.height == quarter.y {
            return standardTargets
        }
        // Only in-flight commands still need the previous size. Its completed
        // textures must yield their budget before we allocate the replacement.
        standardTargets = nil
        func makeTexture(width: Int, height: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: width, height: height, mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeSceneTexture(descriptor: descriptor)
        }
        let eighth = SIMD2(max(1, quarter.x / 2), max(1, quarter.y / 2))
        guard let mip1 = makeTexture(width: quarter.x, height: quarter.y),
              let mip2 = makeTexture(width: eighth.x, height: eighth.y)
        else {
            if !textureFailureLogged {
                textureFailureLogged = true
#if DEBUG
                NSLog("MWX Scene bloom: intermediate texture allocation failed")
#endif
            }
            return nil
        }
        let entry = (mip1: mip1, mip2: mip2)
        standardTargets = entry
        return entry
    }

    nonisolated private struct BrightUniforms {
        var strength: Float
        var threshold: Float
        var tint: SIMD3<Float>
    }

    nonisolated private struct BlurUniforms {
        var stepUV: SIMD2<Float>
        var pairedHorizontal: UInt32 = 0
    }

    private func encodeQuad(
        _ pipeline: MTLRenderPipelineState,
        target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        loadAction: MTLLoadAction = .dontCare,
        bind: (MTLRenderCommandEncoder) -> Void
    ) -> Bool {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = loadAction
        descriptor.colorAttachments[0].storeAction = .store
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: "bloom-quad")
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else {
            return false
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setTriangleFillMode(.fill)
        bind(encoder)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
        #endif
        encoder.endEncoding()
        return true
    }

    /// Add bloom only after every intermediate pass has encoded. An encoder
    /// failure leaves the completed source unchanged; cached intermediates
    /// are overwritten on the next attempt before they can be consumed.
    @discardableResult
    func encode(
        configuration: SceneBloomConfiguration,
        source: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        if usesHDR {
            return encodeHDR(configuration: configuration, source: source, commandBuffer: commandBuffer)
        }
        guard configuration.enabled, configuration.standardContributes(to: pixelFormat),
              source.pixelFormat == pixelFormat,
              source.device === device,
              let targets = intermediateTargets(matching: source)
        else { return false }

        var brightUniforms = BrightUniforms(
            strength: configuration.strength,
            threshold: configuration.threshold,
            tint: configuration.tint
        )
        guard encodeQuad(brightPipeline, target: targets.mip1, commandBuffer: commandBuffer, bind: { encoder in
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentBytes(
                &brightUniforms, length: MemoryLayout<BrightUniforms>.stride, index: 0
            )
        }) else { return false }

        // Both passes measure their tap spacing in completed-source pixels.
        var blurVertical = BlurUniforms(stepUV: SIMD2(0, 8.0 / Float(source.height)))
        guard encodeQuad(blurPipeline, target: targets.mip2, commandBuffer: commandBuffer, bind: { encoder in
            encoder.setFragmentTexture(targets.mip1, index: 0)
            encoder.setFragmentBytes(
                &blurVertical, length: MemoryLayout<BlurUniforms>.stride, index: 0
            )
        }) else { return false }

        var blurHorizontal = BlurUniforms(
            stepUV: SIMD2(8.0 / Float(source.width), 0),
            pairedHorizontal: source.width.isMultiple(of: 8) ? 1 : 0
        )
        guard encodeQuad(blurPipeline, target: targets.mip1, commandBuffer: commandBuffer, bind: { encoder in
            encoder.setFragmentTexture(targets.mip2, index: 0)
            encoder.setFragmentBytes(
                &blurHorizontal, length: MemoryLayout<BlurUniforms>.stride, index: 0
            )
        }) else { return false }

        // Additive pass straight onto the completed composite (load + RGB
        // add): no full-res combine texture, no blit — half the bandwidth of
        // the combine-and-copy shape.
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = source
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].storeAction = .store
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: "bloom-combine")
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else {
            return false
        }
        encoder.setRenderPipelineState(combinePipeline)
        encoder.setFragmentTexture(targets.mip1, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
        #endif
        encoder.endEncoding()
        return true
    }

    nonisolated private struct HDRTargets {
        let dimensions: [SIMD2<Int>]
        let down: [MTLTexture]
        let up: [MTLTexture]
    }

    /// The logical level count still determines energy when zero scatter
    /// makes the fine attachment an exact reconstruction of the pyramid.
    private func hdrPlan(
        _ hdr: SceneBloomConfiguration.HDR, tintIsBlack: Bool, source: MTLTexture
    ) -> (dimensions: [SIMD2<Int>], logicalLevelCount: Int)? {
        guard !tintIsBlack, hdr.canBuildPyramid else { return nil }
        var size = SIMD2(source.width, source.height)
        let maximumEdge = max(size.x, size.y)
        let maximumLevelCount = max(1, Int.bitWidth - maximumEdge.leadingZeroBitCount - 1)
        let logicalLevelCount = Int(min(Float(maximumLevelCount), hdr.iterations))
        let encodedLevelCount = hdr.scatter <= 0 && hdrUpsample?.readsAttachment == true ? 1 : logicalLevelCount
        var dimensions: [SIMD2<Int>] = []
        dimensions.reserveCapacity(encodedLevelCount)
        for _ in 0..<encodedLevelCount {
            size = SIMD2(max(1, size.x / 2), max(1, size.y / 2))
            dimensions.append(size)
        }
        return (dimensions, logicalLevelCount)
    }

    private func prepareHDRTargets(_ dimensions: [SIMD2<Int>]) -> HDRTargets? {
        if let hdrTargets, hdrTargets.dimensions == dimensions { return hdrTargets }
        var down: [MTLTexture] = [], up: [MTLTexture] = []
        if let hdrTargets, hdrTargets.dimensions.first == dimensions.first {
            down.append(contentsOf: hdrTargets.down.prefix(dimensions.count))
            up.append(contentsOf: hdrTargets.up.prefix(dimensions.count - 1))
        } else {
            // Submitted buffers retain incompatible attachments until completion.
            hdrTargets = nil
        }
        func texture(_ size: SIMD2<Int>) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: size.x, height: size.y, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeSceneTexture(descriptor: descriptor)
        }
        for size in dimensions.dropFirst(down.count) {
            guard let target = texture(size) else { return nil }
            down.append(target)
        }
        if hdrUpsample?.readsAttachment == false {
            for size in dimensions.dropLast().dropFirst(up.count) {
                guard let target = texture(size) else { return nil }
                up.append(target)
            }
        }
        let result = HDRTargets(dimensions: dimensions, down: down, up: up)
        hdrTargets = result
        return result
    }

    nonisolated private struct HDRUniforms {
        var threshold: Float
        var feather: Float
        var reconstructionScale: Float
        var strength: Float
        var tint: SIMD3<Float>
    }

    nonisolated private struct HDRReconstructionUniforms {
        var fineWeight: Float
        var coarseWeight: Float
    }

    /// Independent normalized scale weights, tested against uniform-field
    /// observations. Log-space evaluation avoids computing an overflowing
    /// scatter power and dividing it back down after half storage.
    private func hdrScaleWeights(scatter: Float, count: Int) -> (weights: [Float], scale: Float) {
        let value = Double(max(0, scatter))
        if value == 0 {
            return ([1] + Array(repeating: 0, count: count - 1), count == 2 ? 0.5 : 1)
        }
        let logarithm = log(value)
        let exponent = Double(count - 2) * logarithm
        let denominatorLog = max(0, exponent) + log1p(exp(-abs(exponent)))
        // Each normalized weight is mathematically at most max(1, scatter).
        let upperBound = max(1, value)
        let raw = (0..<count).map {
            min(upperBound, exp(Double($0) * logarithm - denominatorLog))
        }
        // Keep the half-float pyramid a convex reconstruction. Recover the
        // common scale only with strength/tint at the final contribution, so
        // large scatter followed by small strength does not clip in storage.
        let total = raw.reduce(0, +)
        return (raw.map { Float($0 / total) }, Float(total))
    }

    /// The caller may append its prepared display draw to this final pass.
    /// No attachment draw runs here if Bloom is skipped or fails to encode.
    @discardableResult
    func encodeHDR(
        configuration: SceneBloomConfiguration, source: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        combineRole: String = "bloom-hdr-combine",
        afterCombine: (MTLRenderCommandEncoder) -> Void = { _ in }
    ) -> Bool {
        guard configuration.enabled, let hdr = configuration.hdr,
              source.pixelFormat == pixelFormat, source.device === device,
              let upsample = hdrUpsample,
              let plan = hdrPlan(hdr, tintIsBlack: configuration.hdrTintIsBlack, source: source),
              let targets = prepareHDRTargets(plan.dimensions) else { return false }
        var uniforms = HDRUniforms(threshold: hdr.threshold, feather: hdr.feather,
            reconstructionScale: 1, strength: hdr.strength, tint: configuration.tint)
        guard encodeQuad(brightPipeline, target: targets.down[0], commandBuffer: commandBuffer, bind: {
            $0.setFragmentTexture(source, index: 0)
            $0.setFragmentBytes(&uniforms, length: MemoryLayout<HDRUniforms>.stride, index: 0)
        }) else { return false }
        for index in 1..<targets.down.count {
            guard encodeQuad(blurPipeline, target: targets.down[index], commandBuffer: commandBuffer, bind: {
                $0.setFragmentTexture(targets.down[index - 1], index: 0)
            }) else { return false }
        }
        let reconstruction: (weights: [Float], scale: Float) = targets.down.count == 1
            ? ([], plan.logicalLevelCount <= 2 ? 0.5 : 1)
            : hdrScaleWeights(scatter: hdr.scatter, count: plan.logicalLevelCount)
        let weights = reconstruction.weights
        uniforms.reconstructionScale = reconstruction.scale
        var reconstructed = targets.down[targets.down.count - 1]
        // All smaller levels have read the fine pixels before reconstruction
        // overwrites those pixels in reverse order.
        for index in targets.down.indices.dropLast().reversed() {
            let target = upsample.readsAttachment ? targets.down[index] : targets.up[index]
            var reconstruction = HDRReconstructionUniforms(fineWeight: weights[index],
                coarseWeight: index == targets.down.count - 2 ? weights[index + 1] : 1)
            guard encodeQuad(upsample.pipeline, target: target, commandBuffer: commandBuffer,
                             loadAction: upsample.readsAttachment ? .load : .dontCare, bind: {
                $0.setFragmentTexture(reconstructed, index: 0)
                if !upsample.readsAttachment {
                    $0.setFragmentTexture(targets.down[index], index: 1)
                }
                $0.setFragmentBytes(&reconstruction,
                    length: MemoryLayout<HDRReconstructionUniforms>.stride, index: 0)
            }) else { return false }
            reconstructed = target
        }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = source
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].storeAction = .store
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: combineRole)
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else { return false }
        encoder.setRenderPipelineState(combinePipeline)
        encoder.setFragmentTexture(reconstructed, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<HDRUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
        #endif
        afterCombine(encoder)
        encoder.endEncoding()
        return true
    }

}
