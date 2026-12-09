import Foundation
import Metal
import QuartzCore
import simd
nonisolated struct SceneMetalRenderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let renderDescriptor: SceneRenderDescriptor
    let imageCompositor: SceneImageLayerCompositor
    // E2/Q1T: scene-level bloom post process (authored general.bloom).
    // Class instance so the enclosing struct stays value-semantics.
    let bloomPostProcess: SceneBloomPostProcess?
    // Terminal SDR mapping consumes a distinct, unmapped scene color source.
    let displayMappingPostProcess: SceneDisplayMappingPostProcess?
    let stockNoiseTextures: SceneStockNoiseTextureStore
    let pipelineRepository: SceneImageEffectPipelineRepository
    let visibleLayerIDs: Set<Int>
    let authoredLayers: [SceneRenderDescriptor.Layer]
    let orderedLayerIDs: [Int]
    let framebufferSourceLayerIDs: Set<Int>
    let renderLayerIDs: Set<Int>
    // Cached transforms propagate parent pivot/orientation without double-scaling child quads.
    let worldFramesByLayerID: [Int: simd_float4x4]
    let parallaxByLayerID: [Int: SceneLayerParallax.Resolution]
    let layersByID: [Int: SceneRenderDescriptor.Layer]
    let lightLayerIDs: [Int]
    let imageMaterialStateLayerIDs: Set<Int>
    /// Prepared group membership and execution order; passes remain frame-local.
    let utilityExecution: SceneUtilityLayerRuntimePlanner.Execution
    var utilityCaptureLayerIDs: Set<Int> { utilityExecution.captureLayerIDs }
    let baseMaterialProviderBindings: SceneBaseMaterialProviderBindingProgram
    let staticModelResources: ScenePreparedStaticModelResources
    let scriptModelPipeline: SceneScriptModelPipeline?
    let allowsSceneReflection: Bool
    let hasNoReflectionReceivers: Bool
    let spotLightRuntime: SceneSpotLightRuntime?
    let pointVolumePipelines: SceneImageEffectPipelineRepository.PointVolume?
    let drawsCanvasPointVolume: Bool
    let dependencyRuntime: SceneDependencyFrameRuntime
    let textureRegistry = SceneFrameTextureRegistry()
    let utilityCaptureTelemetry = SceneGPUCompletionTelemetry(phase: "utility-capture")
#if DEBUG
    let effectExecutionTelemetry = SceneEffectExecutionTelemetry()
#endif
    let staticModelDepthTargetPool = SceneParticleDepthTargetPool()
    let multisampleTargets: MainMultisampleTargets?
    /// Dynamic layer descriptor projection is invalidated by the runtime's
    /// topology revision, not by every frame that reuses the same snapshot.
    let dynamicLayerTopologyCache = SceneDynamicLayerRenderTopologyCache()
    func renderFrame(
        collectsInitialVideoReadiness: Bool = false,
        textureUseRevision: UInt64? = nil,
        compositionCaptureRequestID: UInt64? = nil,
        imageTextures: SceneBaseImageTextureSnapshot,
        layerTopology: SceneScriptLayerTopologySnapshot? = nil,
        userPropertyTextures: [String: MTLTexture] = [:],
        userPropertyTextureStates: [
            SceneUserPropertyTextureIdentity: SceneTextureProviderState
        ] = [:],
        mediaThumbnail: SceneMediaThumbnailTextureStore.Snapshot = .empty,
        specializedBaseTextureSamplings: [Int: SceneTextureSampling] = [:],
        imagePipeline: SceneImageLayerPipeline?,
        frameProjection: SceneMetalRendererFrameWorldProjection,
        particleBatches preparedParticleBatches: [SceneParticleDrawBatch],
        particlePipeline: SceneParticleMetalPipeline?,
        offscreenTexturePool: SceneOffscreenTexturePool?,
        frameContext: SceneFrameContext,
        bloom: SceneBloomConfiguration,
        shadowDimensionLimit: Int?, volumeLighting: SceneVolumeLightingQuality = .enabled, usesPreparedMSAA: Bool = true,
        sceneReflectionEnabled: Bool? = nil,
        onReflectionSnapshotPublished: (() -> Void)? = nil,
        cameraFrame: SceneParticleCameraFrame,
        freeBackdrop: (rgb: UInt32, texture: MTLTexture)? = nil,
        encodeSourceUpdates: ((
            MTLCommandBuffer, SceneSourceUpdateTransaction, StaticModelFrame
        ) -> Void)? = nil,
        encodeFrameReadback: ((MTLTexture, MTLCommandBuffer) -> Void)? = nil,
        performanceTelemetry: SceneFramePerformanceTelemetry? = nil,
        onDrawableWillPresent: ((CAMetalDrawable) -> Void)? = nil,
        displayOutput: SceneDisplayMappingPostProcess.Output = .sRGB,
        displayHDRRequest: SceneDisplayMappingPostProcess.HDRRequest = .off,
        to drawable: CAMetalDrawable
    ) -> FrameOutcome {
        // Record renderer CPU time across every return path in Debug.
#if DEBUG
        let hubRenderStart = ProcessInfo.processInfo.systemUptime
#endif

#if DEBUG
        defer { ScenePerformanceCounterHub.shared.add(
                .rendererMicros,
                ScenePerformanceCounterHub.micros(since: hubRenderStart)
            ) }
#endif

        var didTransferFrameOwnership = false
#if DEBUG
        let cpuStart = performanceTelemetry.map { _ in ProcessInfo.processInfo.systemUptime }
#endif
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
#if DEBUG
            performanceTelemetry?.recordCommandBufferUnavailable()
#endif

            return .deferred(reasonCode: "command-buffer-unavailable")
        }
#if DEBUG
        SceneGPUStageTimestampHook.begin(commandBuffer, frameIndex: frameContext.frameIndex,
            registryEpochBeforeBegin: textureRegistry.frameEpoch)
        defer {
            if !didTransferFrameOwnership {
                SceneGPUStageTimestampHook.cancel(commandBuffer, reason: "renderer-unsubmitted-return")
            }
        }
#endif
        let sourceUpdateTransaction = SceneSourceUpdateTransaction(on: commandBuffer)
        // Unsubmitted source and registry state roll back together.
        defer {
            if !didTransferFrameOwnership {
                sourceUpdateTransaction.cancel()
                imageCompositor.cancelUnsubmittedResolvedMaterialFrame(on: commandBuffer)
                imageCompositor.resolvedMaterialRuntime?.endFrame()
                discardUnsubmittedFrameResources()
            }
        }
        // Submitted candidates remain provisional until the host barrier.
        var frameDepthLeases: [SceneParticleDepthTargetLease] = []
        defer { if !didTransferFrameOwnership { frameDepthLeases.forEach { $0.cancel() } } }
        // M2 Patch A：effect 执行证据链（每帧 trace + SHA256 cohort）只属于
        // 诊断/基准模式（runtime-architecture §5.5）；正常播放为 nil，
        // 全部 record 调用点为 optional 旁路。
#if DEBUG
        let observesComposition = compositionCaptureRequestID != nil
        let effectExecutionTrace: SceneEffectExecutionFrameTrace? =
            SceneDesktopWallpaperHost.usesDebugEvidenceWindow
            ? effectExecutionTelemetry.makeFrame(frameIndex: frameContext.frameIndex,
                observesComposition: observesComposition,
                commandBufferToken: observesComposition
                    ? String(UInt(bitPattern: ObjectIdentifier(commandBuffer))) : nil,
                captureRequestID: compositionCaptureRequestID)
            : nil
#else
        let effectExecutionTrace: SceneEffectExecutionFrameTrace? = nil
#endif
#if DEBUG
        defer {
            if !didTransferFrameOwnership, let effectExecutionTrace {
                effectExecutionTelemetry.recordCompositionCancellation(for: effectExecutionTrace)
            }
        }
#endif
        let frameVisibleLayerIDs = SceneLayerVisibility.visibleLayerIDs(
            in: frameProjection.descriptor, layersByID: frameProjection.layersByID,
            snapshot: frameContext.dynamicValues
        )
        let dynamicLightColors = Dictionary(uniqueKeysWithValues:
            frameProjection.lightLayerIDs.compactMap { layerID -> (Int, SIMD3<Float>)? in
                guard let layer = frameProjection.layersByID[layerID] else { return nil }
                return (layerID, SceneDynamicLayerValues.color(
                    layerID: layerID, authoredValue: layer.colorRGB,
                    snapshot: frameContext.dynamicValues
                ))
            }
        )
        let volumeLightingEnabled = volumeLighting.isEnabled
        let pointVolumePipeline = pointVolumePipelines?.pipeline(for: volumeLighting)
        let drawsCanvasPointVolume = volumeLightingEnabled && self.drawsCanvasPointVolume
        let activeSpotLight = volumeLightingEnabled ? spotLightRuntime : nil
        let frameLightSnapshot = SceneLightSnapshot.make(
            descriptor: frameProjection.descriptor,
            worldFramesByLayerID: frameProjection.worldFrames,
            dynamicLayerColors: dynamicLightColors,
            dynamicSnapshot: frameContext.dynamicValues,
            candidateLayerIDs: frameProjection.lightLayerIDs,
            layersByID: frameProjection.layersByID,
            visibleLayerIDs: frameVisibleLayerIDs,
            directLightSlots: imageCompositor.resolvedMaterialRuntime?.sourceDirectLightSlots ?? (0, 0),
            pointVolumeWithoutOccluders: drawsCanvasPointVolume,
            includesPointVolume: volumeLightingEnabled
        )
        let needsVolumeOcclusion = volumeLightingEnabled && staticModelResources.requestsPointVolumeDepth
            && frameProjection.descriptor.camera.clearEnabled && cameraFrame.nativeFarPlane != nil
            && frameLightSnapshot.point.contains { $0.volume != nil && $0.color != .zero }
        let modelFrame = StaticModelFrame(
            commandBuffer: commandBuffer,
            shadowDimensionLimit: staticModelResources.preparesShadows ? shadowDimensionLimit : nil,
            volumeOcclusion: needsVolumeOcclusion ? (pointVolumePipeline == nil ? .witness : .replay) : .inactive,
            observesTextureUse: textureUseRevision != nil
        )
        defer { if !didTransferFrameOwnership { modelFrame.cancel() } }
        beginTextureFrame(imageTextures, userPropertyTextures, userPropertyTextureStates,
                          mediaThumbnail, frameContext,
                          lighting: frameLightSnapshot.authoredShaderLighting)
#if DEBUG
        SceneGPUStageTimestampHook.frameEpoch(textureRegistry.frameEpoch, on: commandBuffer)
#endif
        let colorStart = encodeSceneColorStart(pool: offscreenTexturePool, target: drawable.texture,
            frameIndex: frameContext.frameIndex, commandBuffer: commandBuffer)
        if let failure = colorStart.failure { return failure }
        let sceneColor = colorStart.reservation
        let mainTarget = sceneColor?.raw ?? drawable.texture
        var displayMappingInput: SceneDisplayMappingPostProcess.Input = .textureSource
        var volumeUse = SceneVolumeUse.Rendered()
        var particleBatches: [SceneParticleMetalPipeline.PreparedBatch] = []
        var particlePerformanceObservations: [SceneParticlePerformanceObservation]? =
            performanceTelemetry == nil ? nil : []
        defer {
            if !didTransferFrameOwnership {
                particlePipeline?.cancel(particleBatches, on: commandBuffer)
            }
        }
        var initialVideoPresentation: InitialVideoPresentation? = collectsInitialVideoReadiness ? .init() : nil
        var mainPassForSubmission: SceneMainPassEncoder?
        defer { if !didTransferFrameOwnership { mainPassForSubmission?.cancelCompositionPins() } }
        var reflectionFrame: ReflectionFrame?
        defer { if !didTransferFrameOwnership { reflectionFrame?.cancel() } }
        var compositionGroupRuntime: SceneCompositionGroupFrameRuntime?
        defer { if !didTransferFrameOwnership { compositionGroupRuntime?.cancel() } }
        if sceneColor?.requiresDraw != false {
            if let failure = encodeSceneDrawing(
                imageTextures: imageTextures, textureUseRevision: textureUseRevision,
                layerTopology: layerTopology,
                userPropertyTextures: userPropertyTextures,
                userPropertyTextureStates: userPropertyTextureStates,
                mediaThumbnail: mediaThumbnail,
                specializedBaseTextureSamplings: specializedBaseTextureSamplings,
                imagePipeline: imagePipeline,
                frameProjection: frameProjection,
                frameVisibleLayerIDs: frameVisibleLayerIDs,
                frameLightSnapshot: frameLightSnapshot,
                pointVolumePipeline: pointVolumePipeline,
                drawsCanvasPointVolume: drawsCanvasPointVolume, activeSpotLight: activeSpotLight,
                preparedParticleBatches: preparedParticleBatches,
                particlePipeline: particlePipeline,
                offscreenTexturePool: offscreenTexturePool,
                frameContext: frameContext, bloom: bloom,
                allowsSceneReflection: sceneReflectionEnabled ?? allowsSceneReflection,
                cameraFrame: cameraFrame,
                freeBackdrop: freeBackdrop,
                encodeSourceUpdates: encodeSourceUpdates,
                performanceTelemetry: performanceTelemetry,
                drawable: drawable,
                commandBuffer: commandBuffer,
                sourceUpdateTransaction: sourceUpdateTransaction,
                modelFrame: modelFrame,
                effectExecutionTrace: effectExecutionTrace,
                mainTarget: mainTarget, multisampleTargets: usesPreparedMSAA ? multisampleTargets : nil,
                sceneColor: sceneColor,
                displayMappingInput: &displayMappingInput,
                volumeUse: &volumeUse,
                frameDepthLeases: &frameDepthLeases,
                particleBatches: &particleBatches,
                particlePerformanceObservations: &particlePerformanceObservations,
                mainPassForSubmission: &mainPassForSubmission,
                reflectionFrame: &reflectionFrame,
                compositionGroupRuntime: &compositionGroupRuntime,
                initialVideoPresentation: &initialVideoPresentation
            ) { return failure }
        }
#if DEBUG
        performanceTelemetry?.beginStage("compositor-seal")
#endif

#if DEBUG
        let hubCompositorSealStart = ProcessInfo.processInfo.systemUptime
#endif
        if let failure = encodeReflectionSnapshot(reflectionFrame, source: mainTarget,
            commandBuffer: commandBuffer, onPublished: onReflectionSnapshotPublished) { return failure }
        let renderUse = sceneColor?.requiresDraw == false ? sceneColor?.renderUse : SceneFrameRenderUse(
            rasterSampleCount: mainPassForSubmission?.submittedRasterSampleCount,
            didFailMultisamplePreparation: mainPassForSubmission?.didFailMultisamplePreparation == true,
            shadow: modelFrame.shadowUse,
            volume: volumeLightingEnabled ? .rendered(volumeUse) : .disabled,
            textures: mainPassForSubmission?.textureUse,
            reflection: reflectionFrame?.use,
            terminalRasterSampleCount: mainPassForSubmission?.localTerminalSampleCount)
        var outputUse = renderUse ?? SceneFrameRenderUse(
            rasterSampleCount: nil, didFailMultisamplePreparation: false, shadow: nil)
        if let failure = encodeTerminalColor(
            sourceCompleted: sceneColor?.requiresDraw == false || reflectionFrame?.mainSourceCompleted == true,
            sceneColor: sceneColor, target: drawable.texture,
            offscreenTexturePool: offscreenTexturePool, bloom: bloom,
            commandBuffer: commandBuffer, output: displayOutput,
            input: displayMappingInput, displayHDRRequest: displayHDRRequest, renderUse: renderUse,
            compositionGroupRuntime: compositionGroupRuntime,
            executionTrace: effectExecutionTrace, observePostProcessing: { outputUse.postProcessing = $0 }) {
            return failure
        }
        let preparedFrame = makePreparedFrame(
            commandBuffer: commandBuffer,
            drawable: drawable,
            encodeFrameReadback: encodeFrameReadback,
            onDrawableWillPresent: onDrawableWillPresent,
            effectExecutionTrace: effectExecutionTrace,
            particlePerformanceObservations: particlePerformanceObservations,
            performanceTelemetry: performanceTelemetry,
            compositionGroupRuntime: compositionGroupRuntime,
            sourceUpdateTransaction: sourceUpdateTransaction,
            frameDepthLeases: frameDepthLeases,
            reflectionFrame: reflectionFrame,
            modelFrame: modelFrame,
            mainPassForSubmission: mainPassForSubmission, renderUse: outputUse,
            particleBatches: particleBatches,
            particlePipeline: particlePipeline,
            initialVideoPresentation: initialVideoPresentation
        )
        didTransferFrameOwnership = true
#if DEBUG
        performanceTelemetry?.endStage("compositor-seal")
#endif

#if DEBUG
        hubStage(.compositorSealMicros, hubCompositorSealStart)
#endif
#if DEBUG
        if let cpuStart {

performanceTelemetry?.recordCPUFrame(
                duration: ProcessInfo.processInfo.systemUptime - cpuStart
            )

        }
#endif
        return .prepared(preparedFrame)
    }
}
