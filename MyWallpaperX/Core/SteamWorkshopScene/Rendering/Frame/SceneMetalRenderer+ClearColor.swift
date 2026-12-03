import CoreGraphics
import Metal

extension SceneMetalRenderer {
    final class MainMultisampleTargets {
        private struct Target: Equatable {
            let width: Int
            let height: Int
            let format: MTLPixelFormat
        }

        let sampleCount: Int
        private var currentTarget: Target?
        private var current: SceneMainPassEncoder.MultisampleAttachments?
        private var terminalTarget: Target?
        private var terminalColor: MTLTexture?

        init(sampleCount: Int) {
            self.sampleCount = sampleCount
        }

        func terminalExtent(for region: MTLRegion, on target: MTLTexture) -> (Int, Int)? {
            let next = Target(width: target.width, height: target.height, format: target.pixelFormat)
            if next != terminalTarget {
                terminalTarget = next
                terminalColor = nil
            }
            let width = min(target.width, (region.size.width + 31) / 32 * 32)
            let height = min(target.height, (region.size.height + 31) / 32 * 32)
            let grown = (max(width, terminalColor?.width ?? 0), max(height, terminalColor?.height ?? 0))
            return grown.0 * grown.1 <= target.width * target.height / 4 ? grown : nil
        }

        func colorForTerminal(_ target: MTLTexture) -> MTLTexture? {
            if let terminalColor, terminalColor.width == target.width,
               terminalColor.height == target.height, terminalColor.pixelFormat == target.pixelFormat {
                return terminalColor
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat,
                width: target.width, height: target.height, mipmapped: false)
            descriptor.storageMode = .memoryless
            descriptor.usage = .renderTarget
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = sampleCount
            terminalColor = target.device.makeTexture(descriptor: descriptor)
            return terminalColor
        }

        func forTarget(_ target: MTLTexture) -> SceneMainPassEncoder.MultisampleAttachments? {
            let next = Target(width: target.width, height: target.height, format: target.pixelFormat)
            guard next != currentTarget else { return current }
            currentTarget = next
            // These two attachments live in tile memory and cannot be read
            // from outside the open pass. The original output is their resolve.
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat,
                width: target.width, height: target.height, mipmapped: false)
            descriptor.storageMode = .memoryless
            descriptor.usage = .renderTarget
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = sampleCount
            guard let color = target.device.makeTexture(descriptor: descriptor) else {
                current = nil
                return nil
            }
            descriptor.pixelFormat = .depth32Float
            current = target.device.makeTexture(descriptor: descriptor).flatMap {
                .init(color: color, depth: $0)
            }
            return current
        }
    }

    enum RootMultisamplePlan {
        case clear(localOutput: Int?, resolvesBeforeUtility: Int?)
        case afterColor(layerID: Int, targets: MainMultisampleTargets)
        case leadingOrdinary(resolvesBefore: Int, targets: MainMultisampleTargets)
    }

    func clearRootMultisamplePlan(
        orderedLayers: [SceneRenderDescriptor.Layer], visible: Set<Int>, graphLayers: Set<Int>,
        utility: SceneUtilityLayerRuntimePlanner.Execution, layersByID: [Int: SceneRenderDescriptor.Layer],
        allowsOrdinaryLayer: (SceneRenderDescriptor.Layer) -> Bool,
        canPrepareLocalOutput: (SceneRenderDescriptor.Layer) -> Bool,
        firstModelIndex: () -> Int?,
        tailUsesCameraDepth: (SceneRenderDescriptor.Layer) -> Bool
    ) -> RootMultisamplePlan? {
        let cut = orderedLayers.firstIndex { layer in
            utility.plansByTriggerLayerID[layer.id]?.contains {
                graphLayers.contains($0.layerID) || Self.executesUtilityPlan($0, framePlans: [:], layers: layersByID)
            } == true
        }
        let rootEnd = cut.map { $0 + 1 } ?? orderedLayers.count
        let geometry = orderedLayers.prefix(rootEnd)
        var localOutput: Int?
        for layer in geometry where layer.utilityLayer == nil && graphLayers.contains(layer.id) {
            guard localOutput == nil, canPrepareLocalOutput(layer) else { return nil }
            localOutput = layer.id
        }
        if let localOutput,
           orderedLayers.first(where: { graphLayers.contains($0.id) })?.id != localOutput { return nil }
        guard mainLayersAllowMultisampling(geometry, visible: visible, allowsOrdinaryLayer: allowsOrdinaryLayer),
              let firstModel = firstModelIndex(), firstModel < rootEnd else { return nil }
        if let cut, orderedLayers.dropFirst(cut + 1).contains(where: tailUsesCameraDepth) { return nil }
        return .clear(localOutput: localOutput, resolvesBeforeUtility: cut.map { orderedLayers[$0].id })
    }

    func mainLayersAllowMultisampling(
        _ orderedLayers: some Collection<SceneRenderDescriptor.Layer>, visible: Set<Int>,
        allowsOrdinaryLayer: (SceneRenderDescriptor.Layer) -> Bool
    ) -> Bool {
        orderedLayers.allSatisfy {
            mainLayerAllowsMultisampling($0, visible: visible, allowsOrdinaryLayer: allowsOrdinaryLayer)
        }
    }

    func mainLayerAllowsMultisampling(
        _ layer: SceneRenderDescriptor.Layer, visible: Set<Int>,
        allowsOrdinaryLayer: (SceneRenderDescriptor.Layer) -> Bool
    ) -> Bool {
        guard visible.contains(layer.id) else { return true }
        switch layer.contentKind {
        case "model", "container", "sound", "pointLight", "directionalLight", "tubeLight", "project", "fullscreen":
            return true
        case "image", "solid", "text", "particle":
            return allowsOrdinaryLayer(layer)
        case "spotLight" where spotLightRuntime?.plansByLayerID[layer.id] == nil:
            return true
        default:
            return false
        }
    }

    /// One submission's optional environment and the mandatory scratch it may
    /// not evict. Prepared source payloads reference only this frame's resolver.
    final class ReflectionFrame {
        private let pool: SceneOffscreenTexturePool?
        private let mainPass: SceneMainPassEncoder
        private let groupRuntime: SceneCompositionGroupFrameRuntime?
        private let commandBuffer: MTLCommandBuffer
        private let frameEpoch: UInt64
        private var pins: [SceneGraphRenderTargetResidencyPin] = []
        private var attempted = false
        private var resource: SceneFrameTextureResource?
        private var history: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?
        private(set) var scratchReady = false
        var mainSourceCompleted = false
        var use: SceneReflectionUse = .inactive
        var preparedEnvironment: SceneFrameTextureResource? { resource }

        var snapshot: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation? {
            history?.intent == .snapshot && history?.requiresDraw == true ? history : nil
        }

        init(pool: SceneOffscreenTexturePool?, mainPass: SceneMainPassEncoder,
             groupRuntime: SceneCompositionGroupFrameRuntime?, commandBuffer: MTLCommandBuffer,
             frameEpoch: UInt64) {
            self.pool = pool; self.mainPass = mainPass; self.groupRuntime = groupRuntime
            self.commandBuffer = commandBuffer; self.frameEpoch = frameEpoch
        }

        func admit(_ targets: [SceneOffscreenTexturePool.PinnedTexture],
                   sceneColor: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?) {
            pins.append(contentsOf: targets.map(\.pin))
            history = sceneColor
            scratchReady = true
        }

        func resolve(_ actual: MTLCommandBuffer) -> SceneFrameTextureResource? {
            guard actual === commandBuffer, scratchReady else { return nil }
            if attempted { return resource }
            attempted = true
            guard let history else { return nil }
            guard let source = history.previous, let sourceIdentity = history.previousReceipt else {
                use = .waitingForHistory
                return nil
            }
            let target: MTLTexture, generation: UInt64
            if history.intent == .snapshot {
                target = source
                generation = history.lease.submission.generation
            } else {
                let extent = mainPass.targetExtent
                guard let reserved = pool?.reserveEnvironment(width: extent.width, height: extent.height,
                    commandBuffer: commandBuffer) else { return nil }
                pins.append(reserved.pin)
                target = reserved.texture
                generation = reserved.pin.generation
                groupRuntime?.closeAllGroupEncoders()
                let encoded = mainPass.encodeOffscreen { buffer in
#if DEBUG
                    let encoder = SceneGPUStageTimestampHook.blit(buffer, role: "reflection-copy")
#else
                    let encoder = buffer.makeBlitCommandEncoder()
#endif
                    guard let blit = encoder else { return false }
                    blit.copy(from: source, sourceSlice: 0, sourceLevel: 0,
                        sourceOrigin: MTLOriginMake(0, 0, 0),
                        sourceSize: MTLSizeMake(source.width, source.height, 1),
                        to: target, destinationSlice: 0, destinationLevel: 0,
                        destinationOrigin: MTLOriginMake(0, 0, 0))
#if DEBUG
                    SceneGPUCensus.recordTextureCopy(texture: source)
#endif
                    if target.mipmapLevelCount > 1 { blit.generateMipmaps(for: target) }
                    blit.endEncoding()
                    return true
                }
                guard encoded else { return nil }
            }
            resource = .sameFrameEnvironment(frameEpoch: frameEpoch,
                allocationGeneration: generation, texture: target, source: sourceIdentity)
            if resource != nil {
                use = .inactive
                resource?.recordEnvironmentSample = { [weak self] in self?.use = .live }
            }
            return resource
        }

        func prepareClearedEnvironment() -> SceneFrameTextureResource? {
            let extent = mainPass.targetExtent
            guard let reserved = pool?.reserveEnvironment(width: extent.width, height: extent.height,
                commandBuffer: commandBuffer, cleared: true) else { return nil }
            pins.append(reserved.pin)
            var cleared = SceneFrameTextureResource.clearedFrameEnvironment(frameEpoch: frameEpoch,
                allocationGeneration: reserved.pin.generation, texture: reserved.texture)
            cleared?.recordEnvironmentSample = { [weak self] in self?.use = .cleared }
            return cleared
        }

        func arm() {
            let submittedPins = pins
            commandBuffer.addCompletedHandler { _ in submittedPins.forEach { $0.release() } }
            pins.removeAll(); resource = nil; history = nil; scratchReady = false
        }

        func cancel() {
            pins.forEach { $0.release() }
            pins.removeAll(); resource = nil; history = nil; scratchReady = false
        }
    }

    /// Establish the current raw main pass and group encoders before preparing
    /// source payloads; optional reflection resolves completed history separately.
    func makeScenePass(target: MTLTexture, clearEnabled: Bool,
                       dynamicValues: SceneDynamicSnapshot,
                       pool: SceneOffscreenTexturePool?,
                       viewportSize: CGSize, commandBuffer: MTLCommandBuffer,
                       utilityExecution: SceneUtilityLayerRuntimePlanner.Execution,
                       sourceGeometriesByRootID: [Int: SceneCompositionSourceGeometry] = [:],
                       imagePipeline: SceneImageLayerPipeline? = nil)
        -> (SceneMainPassEncoder, SceneCompositionGroupFrameRuntime?) {
        let mainPass = SceneMainPassEncoder(commandBuffer: commandBuffer,
            target: target, clearColor: sceneClearColor(dynamicValues: dynamicValues), clearEnabled: clearEnabled)
        var groups: SceneCompositionGroupFrameRuntime?
        if let pool, !utilityExecution.membersByRootID.isEmpty {
            groups = SceneCompositionGroupFrameRuntime(parentPass: mainPass,
                commandBuffer: commandBuffer, offscreenTexturePool: pool,
                memberRootsByLayerID: utilityExecution.memberRootsByLayerID,
                membersByRootID: utilityExecution.membersByRootID, viewportSize: viewportSize,
                backgroundSourcesByRootID: utilityExecution.backgroundSourcesByRootID,
                localSourceRootIDs: utilityExecution.localSourceRootIDs,
                sourceGeometriesByRootID: sourceGeometriesByRootID,
                captureBackground: { [imagePipeline] source, target, mvp, commandBuffer in
                    guard source !== target, source.pixelFormat == target.pixelFormat,
                          let pipeline = imagePipeline,
                          pipeline.pixelFormat == target.pixelFormat,
                          let geometry = SceneCaptureGeometryResolver.resolve(
                            kind: .composition, layerMVP: mvp,
                            viewportSize: CGSize(width: source.width, height: source.height))
                    else { return false }
                    let uv = geometry.sourceUV
                    return SceneOffscreenEffectRenderer.captureSource(
                        sourceTexture: source, target: target,
                        sourceUniforms: SceneLayerFragmentUniforms(
                            time: 0, alpha: 1, dependencyBlendMode: 0, usesDependencyBlend: 0,
                            cursorUV: .zero, sourceSampling: .zero,
                            tint: .init(repeating: 1), textureFrame0: uv.uniform0,
                            textureFrame1: uv.uniform1),
                        pipeline: pipeline, commandBuffer: commandBuffer)
                })
        }
        return (mainPass, groups)
    }

    func prepareLocalTerminalRaster(on mainPass: SceneMainPassEncoder, pool: SceneOffscreenTexturePool,
        pipeline: SceneImageLayerPipeline, commandBuffer: MTLCommandBuffer,
        reservesRequiredCapacity: @escaping () -> Bool) {
        guard let targets = multisampleTargets else { return }
        let target = mainPass.colorTarget
        var scratch: MTLTexture?
        var pixelsRemaining = target.width * target.height / 4
        var hasCapacity: Bool?
        mainPass.prepareLocalTerminal = { [unowned mainPass] projection, samples, layerID, draw in
            Self.prepareTerminalRaster(mainPass: mainPass, target: target, targets: targets,
                pool: pool, pipeline: pipeline, commandBuffer: commandBuffer,
                projection: projection, samples: samples, layerID: layerID,
                scratch: &scratch, pixelsRemaining: &pixelsRemaining, reserveCapacity: {
                    if let hasCapacity { return hasCapacity }
                    let admitted = reservesRequiredCapacity()
                    hasCapacity = admitted
                    return admitted
                }, draw: draw)
        }
    }

    /// Resolve only the current author terminal, then consume it before the
    /// next graph can overwrite its input or reuse this scratch.
    private static func prepareTerminalRaster(mainPass: SceneMainPassEncoder, target: MTLTexture,
        targets: MainMultisampleTargets, pool: SceneOffscreenTexturePool, pipeline: SceneImageLayerPipeline,
        commandBuffer: MTLCommandBuffer, projection: simd_float4x4, samples: Int, layerID: Int?,
        scratch: inout MTLTexture?, pixelsRemaining: inout Int, reserveCapacity: () -> Bool,
        draw: SceneMainPassEncoder.DrawLocalTerminal) -> ((MTLRenderCommandEncoder) -> Void)? {
        guard pixelsRemaining > 0, mainPass.rasterSampleCount == 1,
              targets.sampleCount == samples, pipeline.pixelFormat == target.pixelFormat,
              let shape = SceneLayerSourcePassthroughPlan.projectedGeometry(for: projection),
              shape.cutsPixelCoverage(width: target.width, height: target.height),
              let region = shape.pixelRegion(width: target.width, height: target.height) else { return nil }
        let pixels = region.size.width * region.size.height
        guard pixels <= pixelsRemaining,
              let (width, height) = targets.terminalExtent(for: region, on: target),
              reserveCapacity() else { return nil }
        let resolved: MTLTexture
        let pin: SceneGraphRenderTargetResidencyPin?
        if let scratch, scratch.width == width, scratch.height == height {
            resolved = scratch
            pin = nil
        } else {
            guard let reserved = pool.compositionTarget(width: width, height: height, commandBuffer: commandBuffer,
                extentPolicy: .init(maximumDimensionClass: .poolLimit, requiresExactInputExtent: true),
                isTerminalResolve: true) else { return nil }
            resolved = reserved.texture
            pin = reserved.pin
        }
        guard let color = targets.colorForTerminal(resolved) else { return nil }
        let descriptor = MTLRenderPassDescriptor()
        let attachment = descriptor.colorAttachments[0]!
        attachment.texture = color
        attachment.resolveTexture = resolved
        attachment.loadAction = .clear
        attachment.storeAction = .multisampleResolve
        attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
        descriptor.renderTargetWidth = region.size.width
        descriptor.renderTargetHeight = region.size.height
        mainPass.closeForOffscreen()
#if DEBUG
        let local = SceneGPUStageTimestampHook.render(commandBuffer, descriptor, role: "terminal-msaa")
#else
        let local = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
#endif
        guard let local else { return nil }
        pixelsRemaining -= pixels
        scratch = resolved
        mainPass.retainCompositionPin(pin)
#if DEBUG
        SceneGPUCensus.recordOffscreenRender(.resolvedMaterial)
#endif
        local.setViewport(.init(originX: -Double(region.origin.x), originY: -Double(region.origin.y),
            width: Double(target.width), height: Double(target.height), znear: 0, zfar: 1))
        local.setScissorRect(.init(x: 0, y: 0, width: region.size.width, height: region.size.height))
        draw(local, color)
        local.endEncoding()

        let size = SIMD2(Float(target.width), Float(target.height))
        let extent = SIMD2(Float(width), Float(height))
        let origin = SIMD2(Float(region.origin.x), Float(region.origin.y))
        let scale = 2 * extent / size
        let center = (2 * origin + extent) / size - 1
        let mvp = simd_float4x4(columns: (
            SIMD4(scale.x, 0, 0, 0), SIMD4(0, scale.y, 0, 0),
            SIMD4(0, 0, 1, 0), SIMD4(center.x, -center.y, 0, 1)))
        let clipWidth = region.size.width
        let clipHeight = region.size.height
        return { [unowned mainPass] root in
            root.setScissorRect(.init(x: region.origin.x, y: region.origin.y, width: clipWidth, height: clipHeight))
            pipeline.bind(encoder: root)
            let uv = SceneTextureUVTransform.identity
            pipeline.drawLayer(texture: resolved, mvp: mvp,
                uniforms: .init(time: 0, alpha: 1, dependencyBlendMode: 0, usesDependencyBlend: 0,
                    cursorUV: .zero, sourceSampling: SIMD2(2, 0), tint: .init(repeating: 1),
                    textureFrame0: uv.uniform0, textureFrame1: uv.uniform1), encoder: root)
            root.setScissorRect(.init(x: 0, y: 0, width: target.width, height: target.height))
            mainPass.localTerminalSampleCount = samples
#if DEBUG
            if let trace = mainPass.compositionTrace, trace.isCompositionSelected {
                trace.recordComposition(.init(kind: "terminal-msaa-composite", layerID: layerID,
                    source: .init(resolved, role: "terminal-msaa-resolve"), target: mainPass.compositionTarget,
                    access: "texture-bind", outcome: "draw-encoded",
                    details: ["sampleCount": String(samples), "x": String(region.origin.x), "y": String(region.origin.y),
                              "width": String(clipWidth), "height": String(clipHeight)]))
            }
#endif
        }
    }

    func sceneClearColor(dynamicValues: SceneDynamicSnapshot) -> MTLClearColor {
        let color = renderDescriptor.camera.clearColor
        var red = Double(color.count > 0 ? color[0] : 0.7)
        var green = Double(color.count > 1 ? color[1] : 0.7)
        var blue = Double(color.count > 2 ? color[2] : 0.7)
        if case let .vector3(r, g, b)? = dynamicValues[.scene(.clearColor)]?.value {
            // Match the launch descriptor's authored-number narrowing without
            // changing the existing clear/Bloom/terminal color interpretation.
            red = Double(SceneDocumentLoader.saturatingFloat(r))
            green = Double(SceneDocumentLoader.saturatingFloat(g))
            blue = Double(SceneDocumentLoader.saturatingFloat(b))
        }
        return MTLClearColorMake(red, green, blue, 1)
    }

    func copySceneColor(_ source: MTLTexture, to target: MTLTexture,
                        commandBuffer: MTLCommandBuffer, generatesMipmaps: Bool = false) -> Bool {
        guard source !== target, source.width == target.width,
              source.height == target.height, source.pixelFormat == target.pixelFormat else { return false }
#if DEBUG
        let timestampEncoder = SceneGPUStageTimestampHook.blit(commandBuffer, role: "scene-color-copy")
#else
        let timestampEncoder = commandBuffer.makeBlitCommandEncoder()
#endif
        guard let encoder = timestampEncoder else { return false }
        encoder.copy(from: source, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOriginMake(0, 0, 0),
            sourceSize: MTLSizeMake(source.width, source.height, 1),
            to: target, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOriginMake(0, 0, 0))
#if DEBUG
            SceneGPUCensus.recordTextureCopy(texture: source)
#endif
        if generatesMipmaps, target.mipmapLevelCount > 1 { encoder.generateMipmaps(for: target) }
        encoder.endEncoding()
        return true
    }

    /// Reserve and seed raw color before any authored draw. The caller keeps
    /// the frame's existing cancellation/submit barrier for both outcomes.
    func encodeSceneColorStart(pool: SceneOffscreenTexturePool?, target: MTLTexture,
                               frameIndex: UInt64, clearEnabled: Bool,
                               commandBuffer: MTLCommandBuffer)
        -> (reservation: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?, failure: FrameOutcome?) {
        guard renderDescriptor.persistsSceneColor && !clearEnabled else { return (nil, nil) }
        guard let pool,
              let value = imageCompositor.resolvedMaterialRuntime?.reserveSceneColor(
                pool: pool, width: target.width, height: target.height,
                frameIndex: frameIndex, commandBuffer: commandBuffer) else {
            return (nil, .deferred(reasonCode: "scene-color-target-unavailable"))
        }
        if value.requiresDraw, let previous = value.previous,
           !copySceneColor(previous, to: value.raw, commandBuffer: commandBuffer) {
            return (nil, .dropped(reasonCode: "scene-color-seed-encoder-unavailable"))
        }
        return (value, nil)
    }

    func prepareTerminalCapacity(
        sceneColor: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?,
        target: MTLTexture, dynamicValues: SceneDynamicSnapshot
    ) -> Bool {
        bloomPostProcess?.prepareCapacity(
            configuration: renderDescriptor.camera.bloom.resolving(dynamicValues),
            source: sceneColor?.display ?? target) ?? true
    }

    func encodeTerminalColor(sourceCompleted: Bool,
                             sceneColor: SceneResolvedMaterialSubmissionCoordinator.SceneColorReservation?,
                             target: MTLTexture, offscreenTexturePool: SceneOffscreenTexturePool?,
                             dynamicValues: SceneDynamicSnapshot, commandBuffer: MTLCommandBuffer,
                             output: SceneDisplayMappingPostProcess.Output = .sRGB,
                             input: SceneDisplayMappingPostProcess.Input = .textureSource,
                             displayHDRRequest: SceneDisplayMappingPostProcess.HDRRequest = .off,
                             renderUse: SceneFrameRenderUse? = nil,
                             compositionGroupRuntime: SceneCompositionGroupFrameRuntime? = nil,
                             executionTrace: SceneEffectExecutionFrameTrace? = nil,
                             observePostProcessing: (ScenePostProcessingUse) -> Void = { _ in }) -> FrameOutcome? {
        // Consume the existing main-pass completion fact (or completed paused
        // raw). Neither Bloom nor either display input may read an unsafe source.
        guard sourceCompleted else {
            return .dropped(reasonCode: "scene-color-main-encoder-unavailable")
        }
        let authoredBloom = renderDescriptor.camera.bloom
        let bloom = authoredBloom.allowsBloom && (bloomPostProcess != nil || authoredBloom.enabled
            || dynamicValues[.scene(.bloomEnabled)] != nil) ? authoredBloom.resolving(dynamicValues) : authoredBloom
        let emptyHDRPyramid = bloom.hdr.map { (0..<2).contains($0.iterations) } == true
        let linearSDRSource = bloom.enabled && emptyHDRPyramid && displayHDRRequest != .enabled
        var drewBloom = false
        var mapped = false
        if let sceneColor, let display = sceneColor.display {
            // Only display scratch sees Bloom or the nonlinear output curve.
            // A paused export reuses raw without traversing authored layers.
            let copied = copySceneColor(sceneColor.raw, to: display, commandBuffer: commandBuffer)
#if DEBUG
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "scene-color-copy",
                    source: .init(sceneColor.raw, role: sceneColor.requiresDraw ? "scene-raw-current" : "scene-raw-completed"),
                    target: .init(display, role: "scene-display"), access: "copy-source",
                    outcome: copied ? "encoded" : "failed",
                    details: ["reusesCompletedRaw": String(!sceneColor.requiresDraw),
                        "producerFrameIndex": String(sceneColor.producerReceipt.frameIndex),
                        "producerFrameEpoch": String(sceneColor.producerReceipt.frameEpoch),
                        "producerExecutionEpoch": String(sceneColor.producerReceipt.executionEpoch),
                        "producerCommandBufferObservationID": sceneColor.producerReceipt.commandBufferObservationID.uuidString,
                        "producerAllocationGeneration": String(sceneColor.producerReceipt.allocationGeneration),
                        "producerResetEpoch": sceneColor.producerReceipt.resetEpoch.uuidString]))
            }
#endif
            if copied {
                drewBloom = bloomPostProcess?.encode(configuration: bloom, source: display,
                    commandBuffer: commandBuffer) == true
            }
            mapped = copied && displayMappingPostProcess?.encode(
                source: display, target: target,
                commandBuffer: commandBuffer, output: output, linearSDRSource: linearSDRSource) == true
            if !mapped && output.isLinear {
                return .dropped(reasonCode: "scene-linear-display-export-unavailable")
            }
            if !mapped && !copySceneColor(sceneColor.raw, to: target, commandBuffer: commandBuffer) {
                return .dropped(reasonCode: "scene-color-display-export-unavailable")
            }
            // Raw fallback leaves the processed display scratch unpublished.
            drewBloom = drewBloom && mapped
#if DEBUG
            if let executionTrace, executionTrace.isCompositionSelected {
                executionTrace.recordComposition(.init(kind: "export",
                    source: .init(mapped ? display : sceneColor.raw, role: mapped ? "scene-display" : "scene-raw-fallback"),
                    target: .init(target, role: "drawable"), access: mapped ? "texture-bind" : "copy-source",
                    outcome: "exported", details: ["mapped": String(mapped)]))
            }
#endif
            guard imageCompositor.resolvedMaterialRuntime?.markSceneColorOutput(
                on: commandBuffer, mapped: mapped, renderUse: renderUse) == true else {
                return .dropped(reasonCode: "scene-color-output-identity-rejected")
            }
        } else {
            if let sceneColor {
                guard copySceneColor(sceneColor.raw, to: target, commandBuffer: commandBuffer) else {
                    return .dropped(reasonCode: "scene-color-display-export-unavailable")
                }
                guard imageCompositor.resolvedMaterialRuntime?.markSceneColorOutput(
                    on: commandBuffer, mapped: false, renderUse: renderUse) == true else {
                    return .dropped(reasonCode: "scene-color-output-identity-rejected")
                }
            }
            let attachment = input == .colorAttachment
                ? displayMappingPostProcess?.attachmentDraw(
                    for: target, output: output, linearSDRSource: linearSDRSource) : nil
            if let bloomPostProcess {
                if let attachment, bloomPostProcess.usesHDR {
                    drewBloom = bloomPostProcess.encodeHDR(configuration: bloom, source: target,
                        commandBuffer: commandBuffer, combineRole: "bloom-hdr-combine-display-mapping") { encoder in
                            attachment.encode(on: encoder)
                        }
                    mapped = drewBloom
                } else {
                    drewBloom = bloomPostProcess.encode(configuration: bloom, source: target, commandBuffer: commandBuffer)
                }
            }
            if input == .colorAttachment {
                if !mapped {
                    mapped = attachment?.encodePass(target: target, commandBuffer: commandBuffer) == true
                }
#if DEBUG
                if let executionTrace, executionTrace.isCompositionSelected {
                    executionTrace.recordComposition(.init(kind: "export",
                        source: .init(target, role: "main-color"), target: .init(target, role: "drawable"),
                        access: "color-attachment-read", outcome: mapped ? "exported" : "unmapped",
                        reason: mapped ? nil : "display-mapping-not-encoded"))
                }
#endif
            } else if let displayMappingPostProcess,
               let offscreenTexturePool,
               let scratch = compositionGroupRuntime?.terminalScratch(matching: target, on: commandBuffer)
                    ?? imageCompositor.resolvedMaterialRuntime?.reserveDisplayScratch(
                pool: offscreenTexturePool, width: target.width,
                height: target.height, commandBuffer: commandBuffer),
               copySceneColor(target, to: scratch, commandBuffer: commandBuffer) {
                mapped = displayMappingPostProcess.encode(source: scratch, target: target,
                    commandBuffer: commandBuffer, output: output, linearSDRSource: linearSDRSource)
#if DEBUG
                if let executionTrace, executionTrace.isCompositionSelected {
                    executionTrace.recordComposition(.init(kind: "display-scratch-copy",
                        source: .init(target, role: "main-color"), target: .init(scratch, role: "display-scratch"),
                        access: "copy-source", outcome: "encoded"))
                    executionTrace.recordComposition(.init(kind: "export",
                        source: .init(scratch, role: "display-scratch"), target: .init(target, role: "drawable"),
                        outcome: mapped ? "exported" : "unmapped",
                        reason: mapped ? nil : "display-mapping-not-encoded"))
                }
#endif
            }
            if !mapped && output.isLinear {
                return .dropped(reasonCode: "scene-linear-display-export-unavailable")
            }
        }
        guard imageCompositor.endResolvedMaterialFrame(on: commandBuffer) else {
            return .dropped(reasonCode: "resolved-material-frame-seal-rejected")
        }
#if DEBUG
        if let executionTrace, executionTrace.isCompositionSelected {
            executionTrace.recordComposition(.init(kind: "frame-seal", target: .init(target, role: "drawable"),
                access: "terminal-output", outcome: "sealed"))
        }
#endif
        let bloomUse: ScenePostProcessingUse.Bloom
        if drewBloom {
            bloomUse = bloom.hdr == nil ? .standard : .hdr
        } else if !authoredBloom.allowsBloom {
            bloomUse = .disabled
        } else if !bloom.enabled || emptyHDRPyramid
                    || (bloom.hdr.map { $0.strength <= 0 } ?? (bloom.strength == 0)) {
            bloomUse = .inactive
        } else if let hdr = bloom.hdr, hdr.iterations < 2 {
            bloomUse = .unsupported
        } else {
            bloomUse = .unavailable
        }
        let hdrWorkingSpace = renderDescriptor.hdrEnabled
        let displayUse: ScenePostProcessingUse.Display = if hdrWorkingSpace && !mapped {
            .unmapped
        } else {
            switch displayHDRRequest {
            case .off: .sdr
            case _ where !hdrWorkingSpace: .noHDRContent
            case .targetUnavailable: .targetUnavailable
            case .enabled: output.uniform > 1 ? .edr : .limitedHeadroom
            }
        }
        observePostProcessing(.init(hdrWorkingSpace: hdrWorkingSpace, bloom: bloomUse, display: displayUse))
        return nil
    }

    /// Optional capture shares the original completion owner. A failed copy
    /// keeps the ordinary terminal output and cannot promote this candidate.
    func encodeReflectionSnapshot(_ reflection: ReflectionFrame?, source: MTLTexture,
                                  commandBuffer: MTLCommandBuffer) -> FrameOutcome? {
        guard let reflection, let snapshot = reflection.snapshot else { return nil }
        let copied = reflection.mainSourceCompleted
            && copySceneColor(source, to: snapshot.raw, commandBuffer: commandBuffer, generatesMipmaps: true)
        if copied, imageCompositor.resolvedMaterialRuntime?.markSceneColorSnapshot(on: commandBuffer) == true {
            return nil
        }
        guard imageCompositor.resolvedMaterialRuntime?.detachPreparedSceneColorSnapshot(on: commandBuffer) == true else {
            return .dropped(reasonCode: "scene-color-snapshot-identity-rejected")
        }
        return nil
    }
}
