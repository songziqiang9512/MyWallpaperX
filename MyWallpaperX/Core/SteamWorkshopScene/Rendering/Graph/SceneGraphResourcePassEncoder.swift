import Foundation
import Metal
import simd

nonisolated struct ScenePuppetAtlasSurface {
    typealias Draw = (MTLRenderCommandEncoder, MTLTexture, MTLTexture,
                      SceneLayerFragmentUniforms, SceneEffectExecutionFrameTrace?) -> Void
    let needsEnvironment: Bool
    let prepare: (MTLCommandBuffer, MTLTexture) -> Draw?
}

/// Preflights graph-resource source capture, initialization and exact-copy
/// operations before a transaction starts encoding. Capture remains a real
/// full-target render draw; exact copy deliberately does not resize, scale or
/// convert color.
nonisolated final class SceneGraphResourcePassEncoder {
    typealias Plan = SceneGraphRenderTargetPlan

    nonisolated struct PreparedCommand {
        nonisolated enum Kind: Equatable {
            case sourceCapture
            case initialization
            case copy
        }

        private(set) var kind: Kind
#if DEBUG
        var compositionTrace: SceneEffectExecutionFrameTrace?
        var compositionLayerID: Int?
        var compositionEffectIndex: Int?
#endif

        var writtenTexture: MTLTexture {
            switch operation {
            case let .sourceCapture(_, target, _, _, _, _),
                 let .initialization(target, _), let .copy(_, target): target
            }
        }

        var preservesStraightSourceColor: Bool {
            guard case let .sourceCapture(_, _, uniforms, _, _, _) = operation else { return false }
            return uniforms.sourceSampling.y & 6 != 0
        }

        fileprivate let ownerToken: UUID
        fileprivate let resetGeneration: UInt64
        fileprivate var operation: Operation
        fileprivate var puppetAtlasSurface: ScenePuppetAtlasSurface? = nil

        mutating func replaceScreenCapture(main: MTLTexture, with texture: MTLTexture) -> Bool {
            guard case let .sourceCapture(source, target, _, _, nil, nil) = operation,
                  source === main, puppetAtlasSurface == nil,
                  texture.width == target.width, texture.height == target.height,
                  texture.pixelFormat == target.pixelFormat, texture.pixelFormat == main.pixelFormat else {
                return false
            }
            if texture !== target {
                operation = .copy(source: texture, target: target)
                kind = .copy
            }
            return true
        }

        func retargetingPlainSourceCapture(toEquivalentTarget target: MTLTexture) -> Self? {
            guard case let .sourceCapture(source, _, uniforms, pipeline, nil, nil) = operation,
                  source !== target else { return nil }
            var command = self
            command.operation = .sourceCapture(
                source: source, target: target, uniforms: uniforms, pipeline: pipeline,
                sourceLighting: nil, prefixTexture: nil
            )
            return command
        }
    }

    nonisolated fileprivate enum Operation {
        case sourceCapture(
            source: MTLTexture,
            target: MTLTexture,
            uniforms: SceneLayerFragmentUniforms,
            pipeline: SceneImageLayerPipeline,
            sourceLighting: SceneBaseMaterialLitCapturePayload?,
            prefixTexture: MTLTexture?
        )
        case initialization(target: MTLTexture, clear: Plan.ClearColor)
        case copy(source: MTLTexture, target: MTLTexture)
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let ownerToken = UUID()
    private let lock = NSLock()
    private var resetGeneration: UInt64 = 0

    init(commandQueue: MTLCommandQueue) {
        self.commandQueue = commandQueue
        self.device = commandQueue.device
    }

    /// Returns a complete immutable full-target source draw without creating
    /// an encoder or appending any command to a command buffer. A lit payload
    /// whose pieces do not validate downgrades to the unlit capture command
    /// (failure radius: this layer, this frame) instead of rejecting.
    func prepareSourceCapture(
        source: MTLTexture,
        target: MTLTexture,
        uniforms: SceneLayerFragmentUniforms,
        pipeline: SceneImageLayerPipeline,
        sourceLighting: SceneBaseMaterialLitCapturePayload? = nil,
        puppetAtlasSurface: ScenePuppetAtlasSurface? = nil,
        prefix: (texture: MTLTexture, modelViewProjection: simd_float4x4)? = nil
    ) -> PreparedCommand? {
        withLock {
            guard validSourceCapture(
                source: source,
                target: target,
                pipeline: pipeline
            ) else { return nil }
            let lighting = sourceLighting?.validated(for: target)
            var uniforms = uniforms
            // A text carrier preserves prefix RGB independently of glyph A;
            // the glyph keeps its real input representation during modulation.
            uniforms.sourceSampling.y &= 0b1001
            if let prefix {
                guard lighting == nil, prefix.texture !== target,
                      prefix.texture.device.registryID == device.registryID,
                      prefix.texture.sampleCount == 1,
                      prefix.texture.usage.contains(.shaderRead) else { return nil }
                uniforms.sourceSampling.y |= 4
                uniforms.sourceCaptureProjection = prefix.modelViewProjection
            } else if lighting == nil, (uniforms.sourceSampling.y & 1) != 0 {
                uniforms.sourceSampling.y |= 2
            }
            return PreparedCommand(
                kind: .sourceCapture,
                ownerToken: ownerToken,
                resetGeneration: resetGeneration,
                operation: .sourceCapture(
                    source: source,
                    target: target,
                    uniforms: uniforms,
                    pipeline: pipeline,
                    sourceLighting: lighting,
                    prefixTexture: prefix?.texture
                ),
                puppetAtlasSurface: target.pixelFormat == .bgra8Unorm ? puppetAtlasSurface : nil
            )
        }
    }

    /// Replaces an unencoded prefix capture using its original glyph inputs.
    func prepareOrdinarySourceCapture(_ command: PreparedCommand) -> PreparedCommand? {
        guard case let .sourceCapture(source, target, uniforms, pipeline, lighting, _) = command.operation
        else { return nil }
        return prepareSourceCapture(
            source: source, target: target, uniforms: uniforms,
            pipeline: pipeline, sourceLighting: lighting
        )
    }

    /// Returns a complete immutable clear operation without creating an encoder
    /// or appending any command to a command buffer.
    func prepareInitialization(
        target: MTLTexture,
        clear: Plan.ClearColor
    ) -> PreparedCommand? {
        withLock {
            guard validTarget(target), valid(clear) else { return nil }
            return PreparedCommand(
                kind: .initialization,
                ownerToken: ownerToken,
                resetGeneration: resetGeneration,
                operation: .initialization(target: target, clear: clear)
            )
        }
    }

    /// Returns a complete immutable, exact-copy operation. This clean-room
    /// implementation intentionally makes no claim about the official client's
    /// copy primitive.
    func prepareCopy(
        source: MTLTexture,
        target: MTLTexture
    ) -> PreparedCommand? {
        withLock {
            guard validCopy(source: source, target: target) else { return nil }
            return PreparedCommand(
                kind: .copy,
                ownerToken: ownerToken,
                resetGeneration: resetGeneration,
                operation: .copy(source: source, target: target)
            )
        }
    }

    /// `true` only means the command was appended. GPU completion and graph
    /// transaction commit remain the caller's responsibility.
    func encode(
        _ command: PreparedCommand,
        commandBuffer: MTLCommandBuffer,
        afterCapture: ((MTLRenderCommandEncoder) -> Void)? = nil
    ) -> Bool {
        let encoded = withLock {
            guard command.ownerToken == ownerToken,
                  command.resetGeneration == resetGeneration,
                  ObjectIdentifier(commandBuffer.commandQueue)
                    == ObjectIdentifier(commandQueue),
                  commandBuffer.commandQueue.device.registryID
                    == device.registryID,
                  commandBuffer.status == .notEnqueued else {
                return false
            }

            switch command.operation {
            case let .sourceCapture(source, target, uniforms, pipeline, sourceLighting, prefixTexture):
                guard validSourceCapture(
                    source: source,
                    target: target,
                    pipeline: pipeline
                ) else { return false }
                return encodeSourceCapture(
                    command: command, source: source,
                    target: target,
                    uniforms: uniforms,
                    pipeline: pipeline,
                    sourceLighting: sourceLighting,
                    prefixTexture: prefixTexture,
                    commandBuffer: commandBuffer,
                    afterCapture: afterCapture
                )
            case .initialization(let target, let clear):
                guard validTarget(target), valid(clear) else { return false }
                return encodeInitialization(
                    target: target,
                    clear: clear,
                    commandBuffer: commandBuffer
                )
            case .copy(let source, let target):
                guard validCopy(source: source, target: target) else {
                    return false
                }
                return encodeCopy(
                    source: source,
                    target: target,
                    commandBuffer: commandBuffer
                )
            }
        }
#if DEBUG
        if command.kind != .sourceCapture || !encoded {
            recordComposition(command, encoded: encoded)
        }
#endif
        return encoded
    }

#if DEBUG
    private func recordComposition(_ command: PreparedCommand, encoded: Bool) {
        if let trace = command.compositionTrace {
            let source: MTLTexture?
            let prefix: MTLTexture?
            let access: String
            switch command.operation {
            case let .sourceCapture(texture, _, _, _, _, prefixTexture):
                source = texture; prefix = prefixTexture; access = "texture-bind"
            case let .copy(texture, _):
                source = texture; prefix = nil; access = "copy-source"
            case .initialization:
                source = nil; prefix = nil; access = "attachment-clear"
            }
            let target = SceneCompositionTextureObservation(command.writtenTexture, role: "graph-resource-target")
            trace.recordComposition(.init(kind: String(describing: command.kind),
                layerID: command.compositionLayerID, effectIndex: command.compositionEffectIndex,
                source: source.map { .init($0, role: "graph-resource-source") }, target: target,
                access: access, outcome: encoded ? "encoded" : "failed",
                reason: encoded ? nil : "resource-command-rejected"))
            if let prefix {
                trace.recordComposition(.init(kind: "sourceCapture", layerID: command.compositionLayerID,
                    effectIndex: command.compositionEffectIndex, slot: 1,
                    source: .init(prefix, role: "text-prefix"), target: target,
                    outcome: encoded ? "draw-encoded" : "failed"))
            }
        }
    }
#endif

    private func encodeSourceCapture(
        command: PreparedCommand,
        source: MTLTexture,
        target: MTLTexture,
        uniforms: SceneLayerFragmentUniforms,
        pipeline: SceneImageLayerPipeline,
        sourceLighting: SceneBaseMaterialLitCapturePayload?,
        prefixTexture: MTLTexture?,
        commandBuffer: MTLCommandBuffer,
        afterCapture: ((MTLRenderCommandEncoder) -> Void)?
    ) -> Bool {
        let sourceLighting = sourceLighting?.resolvingEnvironment(
            for: target, commandBuffer: commandBuffer)
        let atlasSurface = command.puppetAtlasSurface?.prepare(commandBuffer, target)
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        #if DEBUG
        let role = afterCapture == nil ? "graph-source-capture" : "graph-source-capture-material"
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: role)
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else {
            return false
        }
        encoder.label = "Scene graph source capture"
#if DEBUG
        SceneGPUCensus.recordOffscreenRender(.graphResourceSourceCapture)
#endif
        if let sourceLighting {
            sourceLighting.pipeline.bind(encoder: encoder)
            sourceLighting.pipeline.drawLayer(
                texture: source,
                normalTexture: sourceLighting.normalTexture,
                materialMapTexture: sourceLighting.materialMapTexture,
                environmentTexture: sourceLighting.environmentTexture,
                mvp: Self.fullTargetMVP,
                uniforms: uniforms,
                litPayload: sourceLighting.lights,
                encoder: encoder
            )
            sourceLighting.recordEnvironmentSample()
        } else {
            pipeline.bind(encoder: encoder)
            pipeline.drawLayer(
                texture: source,
                dependencyTexture: prefixTexture,
                mvp: Self.fullTargetMVP,
                uniforms: uniforms,
                encoder: encoder
            )
        }
#if DEBUG
        recordComposition(command, encoded: true)
        atlasSurface?(encoder, source, target, uniforms, command.compositionTrace)
#else
        atlasSurface?(encoder, source, target, uniforms, nil)
#endif
        afterCapture?(encoder)
        encoder.endEncoding()
        return true
    }

    func reset() {
        withLock { resetGeneration &+= 1 }
    }

    private func encodeInitialization(
        target: MTLTexture,
        clear: Plan.ClearColor,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(
            clear.red,
            clear.green,
            clear.blue,
            clear.alpha
        )
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: "resource-initialization", knownNoDraw: true)
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else {
            return false
        }
        encoder.label = "Scene graph resource initialization"
#if DEBUG
        SceneGPUCensus.recordOffscreenRender(.graphResourceInitialization)
#endif
        encoder.endEncoding()
        return true
    }

    private func encodeCopy(
        source: MTLTexture,
        target: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.blit(commandBuffer, role: "graph-resource-copy")
        #else
        let timestampEncoder = commandBuffer.makeBlitCommandEncoder()
        #endif
        guard let encoder = timestampEncoder else {
            return false
        }
        encoder.label = "Scene graph exact resource copy"
#if DEBUG
        SceneGPUCensus.recordTextureCopy(texture: source)
#endif
        encoder.copy(
            from: source,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: .init(x: 0, y: 0, z: 0),
            sourceSize: .init(
                width: source.width,
                height: source.height,
                depth: 1
            ),
            to: target,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: .init(x: 0, y: 0, z: 0)
        )
        encoder.endEncoding()
        return true
    }

    private func validTarget(_ texture: MTLTexture) -> Bool {
        let supportedFormats: Set<MTLPixelFormat> = [
            .bgra8Unorm, .r8Unorm, .rg8Unorm, .r16Float, .rg16Float,
            .rgba8Unorm, .rgba16Float,
        ]
        return texture.device.registryID == device.registryID
            && texture.textureType == .type2D
            && supportedFormats.contains(texture.pixelFormat)
            && texture.width > 0
            && texture.height > 0
            && texture.mipmapLevelCount == 1
            && texture.sampleCount == 1
            && texture.usage.contains(.renderTarget)
            && texture.usage.contains(.shaderRead)
    }

    private func validSourceCapture(
        source: MTLTexture,
        target: MTLTexture,
        pipeline: SceneImageLayerPipeline
    ) -> Bool {
        validTarget(target)
            && target.pixelFormat == pipeline.pixelFormat
            && source.device.registryID == device.registryID
            && pipeline.state.device.registryID == device.registryID
            && source.textureType == .type2D
            && source.width > 0
            && source.height > 0
            && source.sampleCount == 1
            && source.usage.contains(.shaderRead)
            && ObjectIdentifier(source) != ObjectIdentifier(target)
    }

    private func validCopy(
        source: MTLTexture,
        target: MTLTexture
    ) -> Bool {
        validTarget(target)
            && source.device.registryID == device.registryID
            && source.device.registryID == target.device.registryID
            && source.textureType == .type2D
            && source.width > 0
            && source.height > 0
            && source.mipmapLevelCount == 1
            && source.sampleCount == 1
            && source.usage.contains(.shaderRead)
            && ObjectIdentifier(source) != ObjectIdentifier(target)
            && source.width == target.width
            && source.height == target.height
            && source.pixelFormat == target.pixelFormat
    }

    private func valid(_ clear: Plan.ClearColor) -> Bool {
        clear.red.isFinite
            && clear.green.isFinite
            && clear.blue.isFinite
            && clear.alpha.isFinite
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static let fullTargetMVP = simd_float4x4(
        diagonal: SIMD4<Float>(2, 2, 1, 1)
    )
}
