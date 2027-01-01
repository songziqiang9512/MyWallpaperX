import Foundation
import Metal
import simd

/// Prepares one already-finalized material Program before any commands are
/// encoded. A graph executor can therefore prepare every pass first and only
/// start its command buffer after the complete transaction is admissible.
nonisolated final class SceneResolvedMaterialPassEncoder: @unchecked Sendable {
    nonisolated struct PreparedPass {
        let fragmentOutput: SceneShaderColorRepresentation?
        let storedContent: SceneTextureContent
        let role: SceneResolvedMaterialProgram.PassRole
        let preserveTarget: Bool
        let attachmentReadSlot: Int?
        var localRaster: (pipeline: MTLRenderPipelineState, projection: simd_float4x4, samples: Int)?
#if DEBUG
        var programCacheKey = ""
        var placementEffectGeneration: UInt64?
        var compositionTrace: SceneEffectExecutionFrameTrace?
        var compositionRows: [SceneCompositionObservationRow] = []

        mutating func observeComposition(program: SceneResolvedMaterialProgram, layerID: Int,
                                         effectIndex: Int? = nil, nodeIndex: Int? = nil,
                                         materialOrdinal: Int? = nil,
                                         dependencyEffects: [SceneDependencyEffectInput] = []) {
            compositionRows = program.semanticIdentity.shader.textureSlots.compactMap { index in
                guard let slot = program.textureSlots[index] else { return nil }
                var source = SceneCompositionTextureObservation(slot.resource.publication.candidate,
                    role: "program-input")
                switch slot.reference {
                case let .asset(path): source.logical = "asset:" + path.value
                case let .userProperty(request): source.logical = "user-property:" + request.key
                case let .provider(request): source.logical = "provider:" + String(describing: request)
                case let .graph(identity): source.logical = "graph:" + String(describing: identity)
                }
                switch slot.diagnosticSelectionProvenance {
                case let .authored(origin): source.provenance = "authored." + origin.rawValue
                case .shaderDefault: source.provenance = "shader-default"
                case .implicitFramebuffer: source.provenance = "implicit-framebuffer"
                case .materialGraphInputAlias: source.provenance = "material-graph-input-alias"
                case .dormantUnresolvedMaterialGraphInput: source.provenance = "dormant-unresolved-material-graph-input"
                }
                source.generation = slot.resource.resourceGeneration
                source.contentGeneration = slot.resource.publication.contentGeneration
                var details: [String: String]?
                if case let .provider(.namedLayerTarget(reference)) = slot.reference,
                   let dependency = dependencyEffects.first(where: {
                       $0.namedReference == reference
                           && $0.texture === slot.resource.publication.texture
                   }) {
                    details = ["producerFrameEpoch": String(dependency.producerFrameEpoch),
                               "consumerFrameEpoch": String(dependency.frameEpoch)]
                }
                return .init(kind: "material", layerID: layerID, effectIndex: effectIndex,
                    nodeIndex: nodeIndex, materialOrdinal: materialOrdinal, slot: index, source: source,
                    details: details)
            }
            if compositionRows.isEmpty {
                compositionRows = [.init(kind: "material", layerID: layerID, effectIndex: effectIndex,
                    nodeIndex: nodeIndex, materialOrdinal: materialOrdinal, access: "no-texture-input")]
            }
        }
#endif

        fileprivate let ownerToken: UUID
        fileprivate let resetGeneration: UInt64
        fileprivate let pipeline: MTLRenderPipelineState
        fileprivate let target: MTLTexture
        var writtenTexture: MTLTexture { target }
        var sampledTextures: [MTLTexture] { bindings.map(\.texture) }
        fileprivate var bindings: [Binding]
        fileprivate let recordEnvironmentSample: (() -> Void)?
        fileprivate let uniformBytes: Data
        let usesPuppetAtlas: Bool
        fileprivate let readsBones: Bool
        fileprivate let uniformBufferIndex: Int
    }

    nonisolated fileprivate struct Binding {
        let slot: Int
        let texture: MTLTexture
        let sampler: MTLSamplerState
    }

    nonisolated enum PipelineEntry {
        case ready(MTLRenderPipelineState)
        case failed(PreparationFailure)
    }

    nonisolated private enum MetalLibraryEntry {
        case ready(MTLLibrary)
        case failed(PreparationFailure)
    }

    let device: MTLDevice
    private let samplers: SceneTextureSamplerStateSet
    private let canvasSamplers: (clamp: MTLSamplerState, repeating: MTLSamplerState)
    private let ownerToken = UUID()
    private let libraryCondition = NSCondition()
    private var librariesByMetalSource: [String: MetalLibraryEntry] = [:]
    private var compilingMetalSources = Set<String>()
#if DEBUG || SCENE_GRAPH_TESTING
    private var libraryCompilationAttempts = 0
#endif
    let lock = NSLock()
    var entries: [SceneResolvedMaterialProgram.MetalCompileStateKey: PipelineEntry] = [:]
    var resetGeneration: UInt64 = 0
#if DEBUG || SCENE_GRAPH_TESTING
    var compilationAttempts = 0
    var failedPipelines = 0
    var launchWarmupHits = 0
    var launchWarmupFailureHits = 0
    var consumedLaunchWarmupKeys = Set<SceneResolvedMaterialProgram.MetalCompileStateKey>()
    var consumedLaunchWarmupFailureKeys = Set<SceneResolvedMaterialProgram.MetalCompileStateKey>()
#endif
    #if SCENE_GRAPH_TESTING
    var testingPreparationFailuresByPreparedKey: [String: PreparationFailure] = [:]
    #endif

#if DEBUG || SCENE_GRAPH_TESTING
    var cachedPipelineCount: Int { withLock { entries.count } }
    var pipelineCompilationAttemptCount: Int { withLock { compilationAttempts } }
    var failedPipelineCount: Int { withLock { failedPipelines } }
    var launchWarmupHitCount: Int { withLock { launchWarmupHits } }
    var launchWarmupFailureHitCount: Int { withLock { launchWarmupFailureHits } }
    var metalLibraryCompilationAttemptCount: Int {
        libraryCondition.lock()
        defer { libraryCondition.unlock() }
        return libraryCompilationAttempts
    }

#endif

    init?(device: MTLDevice) {
        guard let samplers = SceneTextureSamplerStateSet(device: device),
              let canvasClamp = SceneTextureSamplerStateSet.makeState(
                  device: device, filter: .linear, addressMode: .clampToEdge, anisotropic: false
              ), let canvasRepeat = SceneTextureSamplerStateSet.makeState(
                  device: device, filter: .linear, addressMode: .repeatWrap, anisotropic: false
              ) else {
            return nil
        }
        self.device = device
        self.samplers = samplers
        self.canvasSamplers = (canvasClamp, canvasRepeat)
    }

    /// Returns an immutable pass only after all Program, resource, attachment,
    /// sampler, uniform and pipeline facts are ready. No Metal command is
    /// encoded by this operation.
    func prepare(
        program: SceneResolvedMaterialProgram,
        target: MTLTexture
    ) -> PreparedPass? {
        try? prepareResult(program: program, target: target).get()
    }

    func prepareResult(
        program: SceneResolvedMaterialProgram,
        target: MTLTexture
    ) -> Result<PreparedPass, PreparationFailure> {
        prepareAuthorizedResult(
            program: program,
            target: target,
            attachmentStorage: .color, role: program.preparedAssembly.sourcePassRole
        )
    }

    /// The storage kind must come from the admitted material capability. The
    /// ordinary overload above deliberately authorizes color only.
    func prepareResult(
        program: SceneResolvedMaterialProgram,
        target: MTLTexture,
        attachmentStorage: SceneResolvedMaterialAttachmentKind,
        partialCoverage: Bool = false, preserveTarget: Bool = false
    ) -> Result<PreparedPass, PreparationFailure> {
        prepareAuthorizedResult(
            program: program,
            target: target,
            attachmentStorage: attachmentStorage,
            partialCoverage: partialCoverage, preserveTarget: preserveTarget
        )
    }

    func prepareCaptureTail(program: SceneResolvedMaterialProgram, target: MTLTexture) -> PreparedPass? {
        guard case let .success(pass) = prepareAuthorizedResult(program: program, target: target,
            attachmentStorage: .color, role: .offscreenAttachmentOverwrite) else { return nil }
        return pass
    }

    private func prepareAuthorizedResult(
        program: SceneResolvedMaterialProgram,
        target: MTLTexture,
        attachmentStorage: SceneResolvedMaterialAttachmentKind,
        partialCoverage: Bool = false, preserveTarget: Bool = false,
        role: SceneResolvedMaterialProgram.PassRole = .offscreenOverwrite
    ) -> Result<PreparedPass, PreparationFailure> {
        guard let output = SceneResolvedMaterialAttachmentStorage.storedOutput(
            program.outputContract,
            attachmentStorage: attachmentStorage,
            partialCoverage: partialCoverage
        ) else { return .failure(.fragmentOutputRejected) }
        if (role == .terminalSourceOver || role == .terminalAdditive
                || role == .terminalAttachmentSourceOver),
           output.colorRepresentation != .premultipliedAlpha,
           output.colorRepresentation != .opaque {
            return .failure(.fragmentOutputRejected)
        }
        if (role == .terminalStraightSourceOver || role == .terminalStraightAdditive
                || role == .terminalAttachmentStraightSourceOver),
           output.colorRepresentation != .straightAlpha {
            return .failure(.fragmentOutputRejected)
        }
        let storedContent: SceneTextureContent = role == .offscreenMeshSourceOver
            ? .color(.resolved(.premultipliedAlpha)) : output.content
        guard SceneResolvedMaterialAttachmentStorage.target(
            target,
            belongsTo: device,
            stores: storedContent,
            role: role
        ) else {
            return .failure(.targetRejected)
        }
        // Keep logical source resources and samplers: another physical texture
        // may share the lowered texture's sampler after its read becomes color(0).
        let read = role.readsCurrentAttachment ? program.frontendProgram.attachmentReadVariant : nil
        if let read {
            let source = program.textureSlots[read.sourceSlot]?.resource.publication.texture
            guard (source === target) == (read.usesSceneProjection == true) else {
                return .failure(.bindingsRejected)
            }
        }
        var recordEnvironmentSample: (() -> Void)?
        guard let bindings = validatedBindings(program, target: target,
                attachmentReadSlot: read?.sourceSlot, recordEnvironmentSample: &recordEnvironmentSample) else {
            return .failure(.bindingsRejected)
        }
        #if SCENE_GRAPH_TESTING
        if let failure = withLock({
            testingPreparationFailuresByPreparedKey[program.preparedShader.cacheKey]
        }) {
            return .failure(failure)
        }
        #endif
        let writeMask = SceneResolvedMaterialAttachmentStorage.writeMask(
            for: storedContent
        )
        guard let key = program.metalCompileStateKey(
            attachmentPixelFormat: target.pixelFormat,
            sampleCount: target.sampleCount,
            colorWriteMask: writeMask,
            passRole: role,
            device: device
        ) else { return .failure(.compileStateKeyRejected) }
        let cached: (
            pipeline: MTLRenderPipelineState,
            generation: UInt64
        )
        switch pipeline(for: key) {
        case let .success(value): cached = value
        case let .failure(failure): return .failure(failure)
        }
#if DEBUG || SCENE_GRAPH_TESTING
        recordLaunchWarmupConsumption(
            key: key,
            preparedKey: program.preparedShader.cacheKey
        )
#endif
#if DEBUG
        var prepared: PreparedPass
#else
        let prepared: PreparedPass
#endif
        prepared = PreparedPass(
            fragmentOutput: output.colorRepresentation,
            storedContent: storedContent,
            role: role, preserveTarget: preserveTarget,
            attachmentReadSlot: read?.sourceSlot,
            ownerToken: ownerToken,
            resetGeneration: cached.generation,
            pipeline: cached.pipeline,
            target: target,
            bindings: bindings,
            recordEnvironmentSample: recordEnvironmentSample,
            uniformBytes: program.uniformBytes,
            usesPuppetAtlas: program.frontendProgram.vertexPositionInput?.usesMesh == true,
            readsBones: program.frontendProgram.vertexPositionInput?.readsBones == true,
            uniformBufferIndex: program.frontendProgram.uniformBufferIndex
        )
#if DEBUG
        prepared.programCacheKey = program.preparedShader.cacheKey
#endif
        return .success(prepared)
    }

    func prepareTerminalReplay(
        program: SceneResolvedMaterialProgram,
        target: MTLTexture,
        unitModelViewProjection: simd_float4x4,
        blendMode: Int = 0,
        readsCurrentAttachment: Bool = false,
        terminalSamples: Int = 1
    ) -> Result<PreparedPass, PreparationFailure> {
        guard (blendMode == 0 || blendMode == 31),
              !readsCurrentAttachment || blendMode == 0 else {
            return .failure(.renderStateRejected)
        }
        guard let replay = program.terminalReplay(
                unitModelViewProjection: unitModelViewProjection)
        else { return .failure(.uniformsRejected) }
        let output = SceneResolvedMaterialAttachmentStorage.storedOutput(
            program.outputContract, attachmentStorage: .color)
        let role: SceneResolvedMaterialProgram.PassRole
        if readsCurrentAttachment {
            role = output?.colorRepresentation == .straightAlpha
                ? .terminalAttachmentStraightSourceOver : .terminalAttachmentSourceOver
        } else if blendMode == 31 {
            role = output?.colorRepresentation == .straightAlpha
                ? .terminalStraightAdditive : .terminalAdditive
        } else {
            role = output?.colorRepresentation == .straightAlpha
                ? .terminalStraightSourceOver : .terminalSourceOver
        }
        let original = prepareAuthorizedResult(program: replay, target: target,
            attachmentStorage: .color, role: role)
        guard terminalSamples > 1, program.supportsLocalTerminalRaster,
              (role == .terminalSourceOver || role == .terminalStraightSourceOver),
              case var .success(pass) = original,
              let key = replay.metalCompileStateKey(attachmentPixelFormat: target.pixelFormat,
                  sampleCount: terminalSamples, colorWriteMask: .all, passRole: role, device: device),
              case let .success((pipeline, _)) = pipeline(for: key) else { return original }
        pass.localRaster = (pipeline, unitModelViewProjection, terminalSamples)
        return .success(pass)
    }

    /// Exact-copy snapshots change storage only; the prepared Program's
    /// sampling, companion uniforms and pipeline identity remain unchanged.
    func replacingTerminalInputs(
        _ pass: PreparedPass,
        copies: [ObjectIdentifier: MTLTexture]
    ) -> PreparedPass? {
        guard !pass.role.isOffscreen,
              pass.ownerToken == ownerToken,
              pass.resetGeneration == withLock({ resetGeneration }) else { return nil }
        var result = pass
        result.bindings = pass.bindings.map { binding in
            Binding(slot: binding.slot,
                texture: copies[ObjectIdentifier(binding.texture)] ?? binding.texture,
                sampler: binding.sampler)
        }
        return result
    }

    func drawInsideExistingEncoder(
        _ pass: PreparedPass,
        target: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> ((MTLRenderCommandEncoder) -> Void)? {
        guard !pass.role.isOffscreen || pass.role.readsCurrentAttachment,
              target === pass.target,
              isValid(pass, commandBuffer: commandBuffer) else {
#if DEBUG
            recordComposition(pass, encoded: false, reason: "shared-encoder-draw-rejected")
#endif
            return nil
        }
        return { [self] encoder in encodeDraw(pass, encoder: encoder) }
    }

    func preparedTerminalDraw(_ pass: PreparedPass, mainPass: SceneMainPassEncoder,
                              commandBuffer: MTLCommandBuffer) -> ((MTLRenderCommandEncoder) -> Void)? {
        guard let original = drawInsideExistingEncoder(pass, target: mainPass.colorTarget,
                                                       commandBuffer: commandBuffer) else { return nil }
        guard let raster = pass.localRaster else { return original }
#if DEBUG
        let layerID = pass.compositionRows.first?.layerID
#else
        let layerID: Int? = nil
#endif
        return mainPass.prepareLocalTerminal?(raster.projection, raster.samples, layerID, { encoder, target in
            self.encodeDraw(pass, encoder: encoder, pipeline: raster.pipeline, physicalTarget: target)
        }) ?? original
    }

    #if SCENE_GRAPH_TESTING
    func installTestingPreparationFailure(
        _ failure: PreparationFailure,
        preparedKey: String
    ) {
        withLock {
            testingPreparationFailuresByPreparedKey[preparedKey] = failure
        }
    }
    #endif

    /// `true` means the render commands were appended. GPU completion remains
    /// the transaction owner's responsibility; this method never reports a
    /// completed or committed graph transaction.
    func encode(
        _ pass: PreparedPass,
        commandBuffer: MTLCommandBuffer, atlasMesh: ((MTLRenderCommandEncoder, Bool) -> Bool)? = nil
    ) -> Bool {
        guard pass.role.isOffscreen, !pass.role.readsCurrentAttachment,
              pass.usesPuppetAtlas == (atlasMesh != nil),
              isValid(pass, commandBuffer: commandBuffer) else {
#if DEBUG
            recordComposition(pass, encoded: false, reason: "material-pass-rejected")
#endif
            return false
        }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = pass.target
        // Admission proves a full-channel overwrite pipeline state, not that
        // authored geometry rasterizes every target pixel: vertex displacement
        // (e.g. perspective effects) leaves regions unrasterized, and those
        // regions must compose as premultiplied transparent instead of
        // undefined attachment memory.
        if pass.preserveTarget {
            descriptor.colorAttachments[0].loadAction = .load
        } else if pass.storedContent.isColorContent {
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = MTLClearColor(
                red: 0,
                green: 0,
                blue: 0,
                alpha: 0
            )
        } else {
            descriptor.colorAttachments[0].loadAction = .dontCare
        }
        descriptor.colorAttachments[0].storeAction = .store
        #if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: "resolved-material")
        #else
        let timestampEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        #endif
        guard let encoder = timestampEncoder else {
#if DEBUG
            recordComposition(pass, encoded: false, reason: "material-encoder-unavailable")
#endif
            return false
        }
        encoder.label = "Scene resolved material pass"
#if DEBUG
        SceneGPUCensus.recordOffscreenRender(.resolvedMaterial)
#endif
        encodeDraw(pass, encoder: encoder)
        let drawn = atlasMesh?(encoder, pass.readsBones) ?? true
        encoder.endEncoding()
        return drawn
    }

    private func isValid(_ pass: PreparedPass, commandBuffer: MTLCommandBuffer) -> Bool {
        pass.ownerToken == ownerToken
            && withLock { pass.resetGeneration == resetGeneration }
            && commandBuffer.status == .notEnqueued
            && commandBuffer.commandQueue.device.registryID == device.registryID
            && SceneResolvedMaterialAttachmentStorage.target(
                pass.target, belongsTo: device, stores: pass.storedContent, role: pass.role)
            && pass.bindings.allSatisfy {
                valid($0, target: pass.target, attachmentReadSlot: pass.attachmentReadSlot)
            }
    }

    private func encodeDraw(_ pass: PreparedPass, encoder: MTLRenderCommandEncoder,
                            pipeline: MTLRenderPipelineState? = nil, physicalTarget: MTLTexture? = nil) {
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.pipelineStateBinds)
#endif
        encoder.setRenderPipelineState(pipeline ?? pass.pipeline)
        encoder.setCullMode(.none)
        if pass.role == .offscreenAttachmentOverwrite {
            encoder.setFrontFacing(.clockwise)
        }
        if !pass.uniformBytes.isEmpty {
            pass.uniformBytes.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else { return }
                encoder.setVertexBytes(
                    baseAddress,
                    length: bytes.count,
                    index: pass.uniformBufferIndex
                )
                encoder.setFragmentBytes(
                    baseAddress,
                    length: bytes.count,
                    index: pass.uniformBufferIndex
                )
            }
        }
        for binding in pass.bindings {
            if binding.slot != pass.attachmentReadSlot {
                encoder.setVertexTexture(binding.texture, index: binding.slot)
                encoder.setFragmentTexture(binding.texture, index: binding.slot)
            }
            encoder.setVertexSamplerState(binding.sampler, index: binding.slot)
            encoder.setFragmentSamplerState(binding.sampler, index: binding.slot)
        }
        if !pass.usesPuppetAtlas { encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4) }
        pass.recordEnvironmentSample?()
#if DEBUG
        recordComposition(pass, encoded: true, physicalTarget: physicalTarget)
#endif
        #if DEBUG
        SceneGPUStageTimestampHook.drew(encoder)
                ScenePerformanceCounterHub.shared.recordDraw(usesGeometry: false)
#endif
    }

#if DEBUG
    private func recordComposition(_ pass: PreparedPass, encoded: Bool, reason: String? = nil,
                                   physicalTarget: MTLTexture? = nil) {
        if let trace = pass.compositionTrace {
            for var row in pass.compositionRows {
                row.kind = pass.role.isOffscreen ? "material" : "terminal-material-replay"
                row.target = .init(physicalTarget ?? pass.target, role: physicalTarget != nil
                    ? "terminal-msaa-color" : (pass.role.isOffscreen ? "graph-material-target" : "terminal-replay-target"))
                if let slot = row.slot, let binding = pass.bindings.first(where: { $0.slot == slot }) {
                    let readsAttachment = slot == pass.attachmentReadSlot
                    let actual = readsAttachment ? pass.target : binding.texture
                    let token = String(UInt(bitPattern: ObjectIdentifier(actual)))
                    if row.source?.textureToken != token {
                        row.details = ["preparedTextureToken": row.source?.textureToken ?? "unknown",
                            "selectionMetadataRole": "prepared-logical-origin",
                            "physicalBinding": readsAttachment ? "current-attachment" : "replacement-copy"]
                    }
                    row.source?.textureToken = token
                    row.source?.width = actual.width
                    row.source?.height = actual.height
                    row.source?.pixelFormat = actual.pixelFormat.rawValue
                    row.access = readsAttachment ? "color-attachment-read" : "texture-bind"
                }
                row.outcome = encoded ? "draw-encoded" : "failed"
                row.reason = reason
                trace.recordComposition(row)
            }
        }
    }
#endif

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        // Prepared commands belong to one reset generation. The immutable
        // compile-state entries are content/device keyed and remain valid for
        // this encoder's lifetime, including negative compiler results.
        resetGeneration &+= 1
    }

    private func validatedBindings(
        _ program: SceneResolvedMaterialProgram,
        target: MTLTexture,
        attachmentReadSlot: Int?,
        recordEnvironmentSample: inout (() -> Void)?
    ) -> [Binding]? {
        let slots = program.semanticIdentity.shader.textureSlots
        var result: [Binding] = []
        for slotIndex in slots {
            guard let slot = program.textureSlots[slotIndex] else { return nil }
            let candidate = slot.resource.publication.candidate
            let texture = candidate.texture
            guard texture.device.registryID == device.registryID,
                  slotIndex == attachmentReadSlot || texture !== target else {
                return nil
            }
            let sampler: MTLSamplerState
            if case .provider(.graph) = candidate.identity {
                // A published graph canvas already has one mip and linear sampling.
                sampler = candidate.sampling.addressMode == .repeatWrap
                    ? canvasSamplers.repeating : canvasSamplers.clamp
            } else {
                sampler = samplers.state(for: candidate.sampling)
            }
            if slotIndex != attachmentReadSlot, let observe = slot.resource.recordEnvironmentSample {
                recordEnvironmentSample = observe
            }
            result.append(.init(slot: slotIndex, texture: texture, sampler: sampler))
        }
        return result
    }

    private func valid(_ binding: Binding, target: MTLTexture, attachmentReadSlot: Int?) -> Bool {
        binding.texture.device.registryID == device.registryID
            && binding.texture.textureType == .type2D
            && binding.texture.width > 0
            && binding.texture.height > 0
            && binding.texture.sampleCount == 1
            && binding.texture.usage.contains(.shaderRead)
            && (binding.slot == attachmentReadSlot || binding.texture !== target)
    }

    func pipeline(
        for key: SceneResolvedMaterialProgram.MetalCompileStateKey
    ) -> Result<
        (
            pipeline: MTLRenderPipelineState,
            generation: UInt64
        ),
        PreparationFailure
    > {
        lock.lock()
        defer { lock.unlock() }
        if let entry = entries[key] {
            switch entry {
            case let .ready(pipeline):
                return .success((pipeline, resetGeneration))
            case let .failed(failure):
#if DEBUG || SCENE_GRAPH_TESTING
                if consumedLaunchWarmupFailureKeys.insert(key).inserted {
                    launchWarmupFailureHits += 1
#if DEBUG
                    NSLog(
                        "MWX resolved material pipeline consumption phase=frame-preparation source=launch-warmup outcome=negative-cache reason=%@ attempts=%d hits=%d",
                        failure.code,
                        compilationAttempts,
                        launchWarmupFailureHits
                    )
#endif
                }
#endif
                return .failure(failure)
            }
        }
        return .failure(.pipelineNotPrepared)
    }

    /// Creates one immutable pipeline without touching cache or generation
    /// state. Preparation workers compile deduplicated keys before publication;
    /// ordinary frames only consume the resulting cache.
    func compileUncachedPipeline(
        frontend: SceneAuthoredShaderProgram,
        renderState: SceneMaterialRenderState,
        pixelFormat: MTLPixelFormat,
        sampleCount: Int,
        writeMask: MTLColorWriteMask,
        passRole: SceneResolvedMaterialProgram.PassRole = .offscreenOverwrite,
        binaryArchiveSession: SceneResolvedMaterialPipelineBinaryArchive.Session? = nil
    ) -> Result<MTLRenderPipelineState, PreparationFailure> {
        guard renderState.supportsResolvedMaterialFullscreenOverwrite else {
            return .failure(.renderStateRejected)
        }
        let metalSource: String
        if passRole.readsCurrentAttachment {
            guard SceneResolvedMaterialProgram.PassRole.supportsAttachmentReadTarget(
                pixelFormat: pixelFormat, sampleCount: sampleCount, device: device
            ) else { return .failure(.targetRejected) }
            guard let variant = frontend.attachmentReadVariant else {
                return .failure(.compileStateKeyRejected)
            }
            metalSource = variant.metalSource
        } else {
            metalSource = frontend.metalSource
        }
        let library: MTLLibrary
        switch metalLibrary(for: metalSource) {
        case let .success(value): library = value
        case let .failure(failure): return .failure(failure)
        }
        guard let vertex = library.makeFunction(
            name: frontend.vertexFunctionName
        ) else {
            return .failure(.vertexFunctionRejected)
        }
        guard let fragment = library.makeFunction(
            name: frontend.fragmentFunctionName
        ) else {
            return .failure(.fragmentFunctionRejected)
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Scene resolved material pass"
        descriptor.vertexFunction = vertex
        if frontend.vertexPositionInput?.usesMesh == true {
            let layout = MTLVertexDescriptor()
            layout.attributes[0].format = .float2
            layout.attributes[1].format = .float2
            layout.attributes[1].offset = MemoryLayout<SceneQuadVertex>.offset(of: \.texcoord)!
            layout.layouts[0].stride = MemoryLayout<SceneQuadVertex>.stride
            if frontend.vertexPositionInput?.readsBones == true {
                typealias Bind = ScenePuppetAnimationEvaluator.PreparedVertex
                layout.attributes[0].format = .float3
                layout.attributes[2].format = .uint4
                layout.attributes[2].offset = MemoryLayout<Bind>.offset(of: \.boneIndices)!
                layout.attributes[3].format = .float4
                layout.attributes[3].offset = MemoryLayout<Bind>.offset(of: \.normalizedWeights)!
                typealias Surface = ScenePuppetAnimationEvaluator.SurfaceVertex
                layout.attributes[4].format = .float3
                layout.attributes[4].offset = MemoryLayout<Surface>.offset(of: \.basis.normal)!
                layout.attributes[5].format = .float4
                layout.attributes[5].offset = MemoryLayout<Surface>.offset(of: \.basis.tangent)!
                for slot in [0, 2, 3, 4, 5] { layout.attributes[slot].bufferIndex = 1 }
                layout.layouts[1].stride = MemoryLayout<Surface>.stride
            }
            descriptor.vertexDescriptor = layout
        }
        descriptor.fragmentFunction = fragment
        descriptor.rasterSampleCount = sampleCount
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        let meshOver = passRole == .offscreenMeshSourceOver
        descriptor.colorAttachments[0].isBlendingEnabled = meshOver || !passRole.isOffscreen
        if descriptor.colorAttachments[0].isBlendingEnabled {
            let additive = passRole.terminalReplayBlendMode == 31
            let straight = (meshOver && frontend.colorBoundary?.outputRepresentation == .straightAlpha)
                || passRole == .terminalStraightSourceOver
                || passRole == .terminalStraightAdditive
                || passRole == .terminalAttachmentStraightSourceOver
            descriptor.colorAttachments[0].rgbBlendOperation = .add
            descriptor.colorAttachments[0].sourceRGBBlendFactor =
                straight ? .sourceAlpha : .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor =
                additive ? .one : .oneMinusSourceAlpha
            descriptor.colorAttachments[0].alphaBlendOperation = .add
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = additive ? .zero : .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor =
                additive ? .one : .oneMinusSourceAlpha
        }
        descriptor.colorAttachments[0].writeMask = writeMask
        if let binaryArchiveSession {
            binaryArchiveSession.attach(to: descriptor)
        }
        do {
            let pipeline = try device.makeRenderPipelineState(
                descriptor: descriptor
            )
            if let binaryArchiveSession {
                binaryArchiveSession.recordReadyOutcome(descriptor: descriptor)
            }
            return .success(pipeline)
        } catch {
            // An attached archive that cannot serve this identity (stale or
            // corrupted entry) must degrade to the ordinary source compile,
            // never fail the pass. Frame preparation has no session and
            // keeps the single-attempt contract.
            guard let binaryArchiveSession else {
                let failure = PreparationFailure.pipelineCompilationRejected(
                    diagnostic: String(describing: error)
                )
#if DEBUG
                NSLog("MWX resolved material Metal pipeline rejection: %@", String(describing: error))
#endif
                return .failure(failure)
            }
            descriptor.binaryArchives = nil
#if DEBUG
            NSLog(
                "MWX resolved material pipeline binary archive"
                    + " phase=launch-preparation outcome=retry-without-archive"
                    + " reason=%@",
                String(describing: error)
            )
#endif
            do {
                let pipeline = try device.makeRenderPipelineState(
                    descriptor: descriptor
                )
                binaryArchiveSession.republishAfterRetry(descriptor: descriptor)
                return .success(pipeline)
            } catch {
                let failure = PreparationFailure.pipelineCompilationRejected(
                    diagnostic: String(describing: error)
                )
#if DEBUG
                NSLog("MWX resolved material Metal pipeline rejection: %@", String(describing: error))
#endif
                return .failure(failure)
            }
        }
    }

    /// Different attachment/state variants can share the same authored MSL.
    /// Concurrent launch warmup callers rendezvous on one source compilation.
    private func metalLibrary(
        for metalSource: String
    ) -> Result<MTLLibrary, PreparationFailure> {
        libraryCondition.lock()
        while compilingMetalSources.contains(metalSource) {
            libraryCondition.wait()
        }
        if let cached = librariesByMetalSource[metalSource] {
            libraryCondition.unlock()
            switch cached {
            case let .ready(library): return .success(library)
            case let .failed(failure): return .failure(failure)
            }
        }
        compilingMetalSources.insert(metalSource)
#if DEBUG || SCENE_GRAPH_TESTING
        libraryCompilationAttempts += 1
#endif
        libraryCondition.unlock()

        let result: Result<MTLLibrary, PreparationFailure>
        do {
            result = .success(try device.makeLibrary(
                source: metalSource,
                options: nil
            ))
        } catch {
            let failure = PreparationFailure.libraryCompilationRejected(
                diagnostic: String(describing: error)
            )
#if DEBUG
            NSLog(
                "MWX resolved material Metal library rejection: %@",
                String(describing: error)
            )
#endif
            result = .failure(failure)
        }

        libraryCondition.lock()
        switch result {
        case let .success(library):
            librariesByMetalSource[metalSource] = .ready(library)
        case let .failure(failure):
            librariesByMetalSource[metalSource] = .failed(failure)
        }
        compilingMetalSources.remove(metalSource)
        libraryCondition.broadcast()
        libraryCondition.unlock()
        return result
    }

    func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

#if DEBUG
nonisolated extension SceneCompositionTextureObservation {
    init(_ candidate: SceneTextureCandidate, role: String) {
        self.init(candidate.texture, role: role)
        candidateIdentity = String(describing: candidate.identity)
        candidateGeneration = String(describing: candidate.generation)
        purpose = String(describing: candidate.purpose)
        content = String(describing: candidate.content)
        provenance = "candidate"
        uv = [candidate.uvTransform.origin.x, candidate.uvTransform.origin.y,
              candidate.uvTransform.xAxis.x, candidate.uvTransform.xAxis.y,
              candidate.uvTransform.yAxis.x, candidate.uvTransform.yAxis.y]
        sampling = "\(candidate.sampling.filter.rawValue)/\(candidate.sampling.addressMode.rawValue)"
    }

}
#endif
