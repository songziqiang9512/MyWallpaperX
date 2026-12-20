import CoreGraphics
import Foundation
import Metal
import simd

nonisolated extension SceneMetalRenderer {
    static func executesUtilityPlan(_ plan: SceneUtilityLayerRuntimePlan,
                                    framePlans: [Int: SceneResolvedMaterialFrameTargetPlan],
                                    layers: [Int: SceneRenderDescriptor.Layer]) -> Bool {
        plan.disposition == .projectColorBlend || framePlans[plan.layerID] != nil
            || (plan.usesAuthoredLocalSource
                && layers[plan.layerID]?.effects.contains(where: { $0.visible != false }) == false)
    }

    static func executableUtilityPlans(_ plans: [SceneUtilityLayerRuntimePlan],
                                       framePlans: [Int: SceneResolvedMaterialFrameTargetPlan],
                                       layers: [Int: SceneRenderDescriptor.Layer]) -> [SceneUtilityLayerRuntimePlan] {
        guard let first = plans.first else { return [] }
        if plans.count == 1 {
            return executesUtilityPlan(first, framePlans: framePlans, layers: layers) ? plans : []
        }
        return plans.filter { executesUtilityPlan($0, framePlans: framePlans, layers: layers) }
    }

    func renderUtilityPlans(
        triggeredBy layerID: Int,
        frameVisibleLayerIDs: Set<Int>,
        imagePipeline: SceneImageLayerPipeline?,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameContext: SceneFrameContext,
        worldFramesByLayerID: [Int: simd_float4x4],
        cameraFrame: SceneParticleCameraFrame,
        parallaxConfiguration: SceneLayerParallax.Configuration,
        viewportSize: CGSize,
        time: Float,
        mainPass: SceneMainPassEncoder,
        commandBuffer: MTLCommandBuffer,
        modelFrame: StaticModelFrame,
        effectExecutionTrace: SceneEffectExecutionFrameTrace?,
        resolvedMaterialFrameTargetPlans: [
            Int: SceneResolvedMaterialFrameTargetPlan
        ] = [:],
        compositionGroupRuntime: SceneCompositionGroupFrameRuntime? = nil,
        utilityExecution: SceneUtilityLayerRuntimePlanner.Execution,
        layersByID: [Int: SceneRenderDescriptor.Layer]
    ) -> Bool {
        guard let planned = utilityExecution.plansByTriggerLayerID[layerID],
              let imagePipeline, let offscreenTexturePool else { return true }
        let plans = Self.executableUtilityPlans(planned, framePlans: resolvedMaterialFrameTargetPlans, layers: layersByID)
        guard !plans.isEmpty else { return true }
        // D1: only one render encoder may be active per command buffer, and a
        // utility composite must encode into the
        // main/enclosing pass while member passes are closed.
        compositionGroupRuntime?.closeAllGroupEncoders()
        let encoded = SceneUtilityPlanFrameRenderer.render(
            renderer: self,
            plans: plans,
            frameVisibleLayerIDs: frameVisibleLayerIDs,
            dependencyRuntime: dependencyRuntime,
            imageCompositor: imageCompositor,
            utilityCaptureTelemetry: utilityCaptureTelemetry,
            imagePipeline: imagePipeline,
            offscreenTexturePool: offscreenTexturePool,
            frameContext: frameContext,
            worldFramesByLayerID: worldFramesByLayerID,
            cameraFrame: cameraFrame,
            parallaxConfiguration: parallaxConfiguration,
            viewportSize: viewportSize,
            time: time,
            mainPass: mainPass,
            commandBuffer: commandBuffer,
            modelFrame: modelFrame,
            effectExecutionTrace: effectExecutionTrace,
            resolvedMaterialFrameTargetPlans: resolvedMaterialFrameTargetPlans,
            compositionGroupRuntime: compositionGroupRuntime,
            layersByID: layersByID
        )
        // The composite opened the main/enclosing pass; the layer loop's
        // pass bookkeeping does not track it, so close every encoder the
        // composite may have left open. Re-opening is lazy and cheap.
        mainPass.closeForOffscreen()
        compositionGroupRuntime?.closeAllGroupEncoders()
        return encoded
    }

    func resolvedMaterialUtilitySourceCuts(
        orderedLayers: [SceneRenderDescriptor.Layer], availableExecutionLayerIDs: Set<Int>,
        visibleLayerIDs: Set<Int>, layersByID: [Int: SceneRenderDescriptor.Layer],
        utilityExecution: SceneUtilityLayerRuntimePlanner.Execution
    ) -> (points: [Int: Int], previousEligible: Set<Int>, enclosed: Set<Int>) {
        var points: [Int: Int] = [:]
        var previousEligible = Set<Int>()
        for layer in orderedLayers {
            guard let utility = layer.utilityLayer else { continue }
            if utility.copyBackground || utility.kind == .fullscreen
                || availableExecutionLayerIDs.contains(layer.id)
                || dependencyRuntime.requiresGraphOutputCapture(for: layer.id) {
                points[layer.id] = layer.id
            }
        }
        for plans in utilityExecution.plansByTriggerLayerID.values {
            for plan in plans where availableExecutionLayerIDs.contains(plan.layerID) {
                points[plan.layerID] = plan.triggerLayerID
                if plan.kind == .composition,
                   !visibleLayerIDs.contains(plan.layerID),
                   let layer = layersByID[plan.layerID], supportsPreviousNamedUtilityOutput(layer) {
                    previousEligible.insert(plan.layerID)
                }
            }
        }
        return (points, previousEligible, previousEligible.isEmpty ? []
            : Set(utilityExecution.memberRootsByLayerID.keys))
    }

    var hasPreparedSpotlight: Bool {
        spotLightRuntime?.plansByLayerID.isEmpty == false
    }

    var mayKeepRenderedColorHistory: Bool {
        imageCompositor.resolvedMaterialRuntime?.mayKeepCapturedSceneColorHistory == true
            || renderDescriptor.layers.contains {
                $0.utilityLayer?.kind == .composition && supportsPreviousNamedUtilityOutput($0)
            }
    }

    private func supportsPreviousNamedUtilityOutput(_ layer: SceneRenderDescriptor.Layer) -> Bool {
        layer.parentID == nil && layer.childLayerIDs.isEmpty && layer.utilityLayer?.framebufferSource == nil
            && dependencyRuntime.requiresGraphOutputCapture(for: layer.id)
    }

    func prepareLocalTerminalRaster(on mainPass: SceneMainPassEncoder, targets: MainMultisampleTargets, pool: SceneOffscreenTexturePool,
        pipeline: SceneImageLayerPipeline, commandBuffer: MTLCommandBuffer,
        reservesRequiredCapacity: @escaping () -> Bool) {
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
                use: .terminalResolve) else { return nil }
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
        let solidID = layerID == mainPass.localSolidMultisampleLayerID ? layerID : nil
        let local = SceneGPUStageTimestampHook.render(commandBuffer, descriptor,
            role: solidID == nil ? "terminal-msaa" : "local-solid-msaa", layerID: solidID)
#else
        let local = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
#endif
        guard let local else { return nil }
        pixelsRemaining -= pixels
        scratch = resolved
        mainPass.retainCompositionPin(pin)
#if DEBUG
        SceneGPUCensus.recordOffscreenRender(solidID == nil ? .resolvedMaterial : .offscreenEffectCapture)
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

    func removableDisplayScratchBytes(pool: SceneOffscreenTexturePool?, target: MTLTexture,
        composition: [SceneOffscreenTexturePool.PinnedTexture]?, rootRaster: RootMultisamplePlan?,
        knownLateCapture: @autoclosure () -> Bool) -> Int? {
        if case .afterColor = rootRaster { return nil }
        guard !knownLateCapture(), composition?.contains(where: {
            $0.texture.width == target.width && $0.texture.height == target.height
        }) == false,
              let charge = pool?.colorTargetCharges(width: target.width, height: target.height) else { return nil }
        return min(charge.pool, charge.device)
    }

    static func effectExecutionOrigin(
        for contentKind: String
    ) -> SceneEffectExecutionOrigin {
        switch contentKind {
        case "solid": .solid
        case "text": .text
        default: .image
        }
    }
}
