import AppKit
import CoreGraphics
import Foundation
import OSLog
import QuartzCore

final class SceneDesktopWallpaperSession {
#if DEBUG
    private static let performanceLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "MyWallpaperX",
        category: "ScenePerformance"
    )

#endif
    final class HostWindow: NSWindow {
        override var canBecomeKey: Bool {
            SceneDesktopWallpaperHost.usesDebugEvidenceWindow && !SceneDesktopWallpaperHost.usesBackgroundEvidenceWindow
        }
        override var canBecomeMain: Bool {
            SceneDesktopWallpaperHost.usesDebugEvidenceWindow && !SceneDesktopWallpaperHost.usesBackgroundEvidenceWindow
        }
    }

    final class Surface {
        let window: NSWindow
        let metalView: SceneMetalView
        let scriptGeneration: UInt64
        var particlePlayback: SceneParticlePlaybackState?
        var puppetPlaybackStates: [Int: ScenePuppetPlaybackState] = [:]
        var dynamicPuppetTopologyRevision: UInt64?
        var dynamicPuppetLayerIDs: Set<Int> = []
#if DEBUG
        var recordedPuppetPoseLayerIDs: Set<Int> = []
#endif
        var simulationFrame: SceneMetalView.SimulationFrame?
        var didSubmitSimulationFrame = false
        var pendingPausedFrame: SceneMetalRenderer.PreparedFrame?
        var waitsForQualityQueue = false
        var onReflectionSnapshotPublished: (() -> Void)?
        var lastSubmittedPresentationSources: Set<UUID> = []
        var videoSwitchDeadline: TimeInterval?
        var qualityStatus = SurfaceQualityStatus()

        init(
            window: NSWindow,
            metalView: SceneMetalView,
            scriptGeneration: UInt64,
            particlePlayback: SceneParticlePlaybackState? = nil
        ) {
            self.window = window
            self.metalView = metalView
            self.scriptGeneration = scriptGeneration
            self.particlePlayback = particlePlayback
        }
    }

    struct PendingDeferredLayerVisibilityUpdate {
        let generation: UInt64
        let replacements: [String: SceneUserPropertyValue]
        let changedPropertyKeys: Set<String>
        let layerIDs: Set<Int>
        let hasConditionalAtlases: Bool
        let recordID: String?
    }

    let lifecycleID = UUID()
    var retiringSurfaces: [ObjectIdentifier: Surface] = [:]
    var isVisible = false
    var isOutputActive = true
    var audioDemand = (spectrum: false, currentProcess: false)
    var onAudioDemandChanged: (() -> Void)?
    var onDisplayQualityChanged: (() -> Void)?
    var onFirstFrameCompletion: ((CGDirectDisplayID, Bool) -> Void)?
    var initialPresentationCohort = SceneInitialPresentationCohort()
    var drainCallbacks: [@MainActor (Bool) -> Void] = []
    let retiringSurfaceDrain = DispatchGroup()
    var surfaceDrainFailed = false
    var drainStarted = false
    var drainResult: Bool?
    var surfaces: [CGDirectDisplayID: Surface] = [:] {
        didSet { onDisplayQualityChanged?() }
    }
    var preparedSurfaceIDs: Set<CGDirectDisplayID> = []
    var launchContext: SceneDesktopWallpaperLaunchContext?
    var sceneScriptPuppetPoseSurface: ObjectIdentifier?
    private var activeSpaceObserver: NSObjectProtocol?
    var localPointerEventMonitor: Any?
    let userShortcutOpener: (URL) -> Bool
    var userShortcutInput = SceneUserShortcutInputState()
    var userShortcutURLs: [String: URL] = [:]
    var userShortcutScopedKeys: Set<String> = []
    var globalPointerEventMonitor: Any?
    var frameTimer: Timer?
    var frameDriverDeadline: CFTimeInterval?
    var pendingParticleFrameInterval: TimeInterval = 0
    var pausedFrameRetryDeadline: CFTimeInterval?
    var hasHeldScriptMipFrame = false
    var screenReconciliationWorkItem: DispatchWorkItem?
    var screenTopology: [SceneScreenTopology] = []
    var evaluationTransaction = SceneEvaluationTransaction()
    var sceneClock = SceneClock(hostTime: CACurrentMediaTime())
    var videoTextureSourceRegistry: SceneVideoTextureSourceRegistry?
    var soundPlaybackRegistry: SceneSoundPlaybackRegistry?
    var nextVideoProviderEpoch: UInt64 = 0
    var nextSoundPlaybackEpoch: UInt64 = 0
    var firstFramePresentationRegistration:
        SceneFirstFramePresentationRegistration?
    var launchRequestID: UUID?
    var nextDeferredPropertyGeneration: UInt64 = 0
    var pendingDeferredLayerVisibilityUpdate:
        PendingDeferredLayerVisibilityUpdate?
    var userPropertyTextureLoad: SceneUserPropertyTextureLoadResult = .empty
    var dynamicTextTextures: SceneDynamicTextTextureStore?
    var mediaThumbnailTextures: SceneMediaThumbnailTextureStore?
    var pendingProviderUpdate: (
        dynamicValues: SceneDynamicSnapshot,
        dynamicLayers: [SceneRenderDescriptor.Layer],
        destroyedAuthoredLayerIDs: Set<Int>,
        dynamicTextFieldsByLayerID: [Int: Set<SceneDynamicTextField>],
        mediaInput: SceneMediaThumbnailInbox.Snapshot
    )?
    var pendingUserTextureUpdates: [UInt64: PendingUserTextureUpdate] = [:]
    var latestUserTextureRevisions: [String: UInt64] = [:]
    var nextUserTextureGeneration: UInt64 = 1
    var initialVideoPreparation: Task<Void, Never>?
    let userTexturePreparationQueue = DispatchQueue(
        label: "com.mywallpaperx.scene-user-textures",
        qos: .userInitiated
    )
    let textureDecodeCacheBudget: SceneTextureDecodeCacheBudget
    let surfacePreparationQueue: DispatchQueue
    var pendingSurfacePreparation: PendingSurfacePreparation?
#if DEBUG
    var debugRejectPreparedFrameOnce: UInt64? = ProcessInfo.processInfo.environment[
        "MWX_SCENE_DEBUG_REJECT_PREPARED_FRAME_ONCE"
    ].flatMap(UInt64.init)
    var debugPointerOverride: SceneSurfacePointerInput?
    var debugSurfaceReferenceFrames: [CGDirectDisplayID: NSRect] = [:]
    var debugDropDynamicValuesFrameIndex: UInt64?
    var debugDidDropDynamicValues = false
    var debugDidLogDynamicValuesRecovery = false
    var debugDynamicLayerVisibilitySignature: String?
#endif
    var activeRecordID: String? { launchContext?.recordID }
    var isPlaybackActive: Bool {
        launchContext != nil && !sceneClock.isPaused
    }

    private(set) var animationFrameRate: AnimationFrameRate = .standard
    private var displayCadenceLimit = SceneScreenTopology.conservativeCadenceLimit
    private(set) var scenePostProcessing: ScenePostProcessingMode
    private(set) var inPlacePostProcessingSupport: ScenePostProcessingInPlaceSupport = .none
    let preparedVolumeLighting: SceneVolumeLightingQuality
    private(set) var sceneVolumeLighting: SceneVolumeLightingQuality
    private(set) var inPlaceVolumeSupport: SceneVolumeInPlaceSupport = .none
    private(set) var sceneShadowQuality: SceneShadowQuality
    private(set) var requestedRasterSamples = 1
    private(set) var canSwitchPreparedMSAA = false
    private(set) var inPlaceShadowSupport: SceneShadowInPlaceSupport = .none
    var hasNoPotentialShadowMaps: Bool {
        surfaces.values.allSatisfy { $0.metalView.renderer.staticModelResources.hasNoPotentialShadowMaps }
    }
    private(set) var inPlaceReflectionSupport: SceneReflectionInPlaceSupport
    private(set) var sceneReflectionEnabled: Bool
    var fitsCanvas = false {
        didSet {
            guard presentation.fitsCanvas(systemFit: oldValue) != presentation.fitsCanvas(systemFit: fitsCanvas) else { return }
            updateSurfaceFraming()
        }
    }

    var effectiveAnimationFPS: Double { min(Double(animationFrameRate.rawValue), displayCadenceLimit) }

    func applyAnimationFrameRate(_ frameRate: AnimationFrameRate, displayLimit: Double) {
        let previousFPS = effectiveAnimationFPS
        animationFrameRate = frameRate
        displayCadenceLimit = displayLimit
        let nextFPS = effectiveAnimationFPS
        guard nextFPS != previousFPS else { return }
        if nextFPS > previousFPS, frameTimer != nil, !sceneClock.isPaused {
            pendingParticleFrameInterval = max(pendingParticleFrameInterval, 1 / previousFPS)
        }
        retuneFrameDriver()
    }

    func applySceneRenderQuality(_ quality: SceneRenderQuality) {
        let postProcessing = quality.postProcessing
        let changesPostProcessing = postProcessing != scenePostProcessing
            && inPlacePostProcessingSupport.satisfies(postProcessing, prepared: scenePostProcessing)
        let changesBloom = changesPostProcessing && inPlacePostProcessingSupport == .standardBloom
        let changesDisplayHDR = changesPostProcessing && postProcessing.usesHDRWorkingDomain
        if changesPostProcessing { scenePostProcessing = postProcessing }
        let changesVolume = quality.volumeLighting != sceneVolumeLighting
            && inPlaceVolumeSupport.satisfies(quality.volumeLighting, prepared: preparedVolumeLighting)
        let switchesVolumeOrder = inPlaceVolumeSupport == .pointBothOrders
        let changesVolumeOutput = changesVolume && inPlaceVolumeSupport != .noProducer
            && (switchesVolumeOrder || quality.volumeLighting.isEnabled != sceneVolumeLighting.isEnabled)
        let retiresPointVolumeDepth = changesVolumeOutput && !quality.volumeLighting.isEnabled
            && (switchesVolumeOrder || inPlaceVolumeSupport == .pointLight)
        if changesVolume { sceneVolumeLighting = quality.volumeLighting }
        let reflectionEnabled = quality.reflections == .enabled
        let changesReflectionIntent = inPlaceReflectionSupport != .none && reflectionEnabled != sceneReflectionEnabled
        let changesReflection = changesReflectionIntent && inPlaceReflectionSupport == .prepared
        if changesReflectionIntent { sceneReflectionEnabled = reflectionEnabled }
        let changesShadowTier = quality.shadows != sceneShadowQuality && inPlaceShadowSupport.permits(quality.shadows)
        let reducedShadowLimit: Int?
        if changesShadowTier {
            let previousLimit = sceneShadowQuality.directionalDimensionLimit ?? 0
            sceneShadowQuality = quality.shadows
            let limit = sceneShadowQuality.directionalDimensionLimit ?? 0
            reducedShadowLimit = limit < previousLimit ? limit : nil
        } else { reducedShadowLimit = nil }
        let nextRasterSamples = quality.antiAliasing.sampleCount
        let changesRaster = canSwitchPreparedMSAA && nextRasterSamples != requestedRasterSamples
            && (nextRasterSamples == 1 || nextRasterSamples == launchContext?.rasterSamples.requested)
        if changesRaster { requestedRasterSamples = nextRasterSamples }
        let changesRenderedEffects = changesBloom || changesVolumeOutput || changesReflection || changesShadowTier || changesRaster
        guard changesRenderedEffects || changesDisplayHDR else { return }


        let canRedrawEffects = sceneClock.isPaused && isVisible && isOutputActive
        var redraw = false
        for (displayID, surface) in surfaces {
            if let reducedShadowLimit {
                surface.metalView.retireOversizedModelShadows(faceLimit: reducedShadowLimit)
            }
            let hasRetiredVolumePins = retiresPointVolumeDepth && surface.metalView.retirePointVolumeDepth()
            if (hasRetiredVolumePins || (changesShadowTier && canRedrawEffects)), !surface.waitsForQualityQueue,
               let barrier = surface.metalView.renderer.commandQueue.makeCommandBuffer() {
                // Finish prior GPU leases before a paused reopen can allocate again.
                surface.waitsForQualityQueue = true
                barrier.addCompletedHandler { [weak self, weak surface] _ in
                    DispatchQueue.main.async {
                        guard let self, let surface, self.surfaces[displayID] === surface else { return }
                        surface.waitsForQualityQueue = false
                        if self.sceneClock.isPaused, self.isVisible, self.isOutputActive { self.startFrameDriver() }
                    }
                }
                barrier.commit()
            }
            if changesBloom {
                surface.metalView.renderer.bloomPostProcess?.setStandardTargetsRetiring(postProcessing == .disabled)
            }
            if changesReflection {
                if reflectionEnabled {
                    surface.onReflectionSnapshotPublished = { [weak self, weak surface] in
                        guard let self, let surface, surface.onReflectionSnapshotPublished != nil,
                              self.surfaces[displayID] === surface else { return }
                        surface.onReflectionSnapshotPublished = nil
                        surface.didSubmitSimulationFrame = false
                        if self.sceneClock.isPaused, self.isVisible, self.isOutputActive {
                            self.startFrameDriver()
                        }
                    }
                } else {
                    surface.onReflectionSnapshotPublished = nil
                    surface.metalView.retireReflectionSnapshots()
                }
            }
            if changesDisplayHDR, surface.metalView.setDisplayHDRRequested(postProcessing.requestsDisplayHDR),
               invalidatePausedDisplayOutput(for: surface) {
                redraw = redraw || !surface.waitsForQualityQueue
            } else if changesRenderedEffects, surface.simulationFrame != nil {
                // Pausing may stop the timer before it submits these modes.
                surface.didSubmitSimulationFrame = false
                if canRedrawEffects && !surface.waitsForQualityQueue { redraw = true }
            }
        }
        if redraw { startFrameDriver() }
    }

    func refreshPausedBloom(previousUserValues: [SceneDynamicTarget: SceneDynamicValue],
                                    in context: SceneDesktopWallpaperLaunchContext) {
        guard scenePostProcessing.appliesBloom, sceneClock.isPaused, isVisible else { return }
        let authored = context.runtimeInput.renderDescriptor.camera.bloom
        guard authored.allowsBloom else { return }
        var redraw = false
        for surface in surfaces.values {
            guard let snapshot = surface.simulationFrame?.context.dynamicValues else { continue }
            let previous = authored.resolving(snapshot, frozenUserValues: previousUserValues)
            let current = authored.resolving(snapshot, frozenUserValues: context.liveState.userValues)
            if (previous.enabled || current.enabled), previous != current,
               invalidatePausedDisplayOutput(for: surface) {
                redraw = true
            }
        }
        if redraw, isOutputActive { startFrameDriver() }
    }

    func invalidatePausedDisplayOutput(for surface: Surface) -> Bool {
        guard isVisible, sceneClock.isPaused else { return false }
        surface.didSubmitSimulationFrame = false
        return true
    }

    var presentation = ScenePlaybackPresentation() {
        didSet {
            guard presentation != oldValue else { return }
            updateSurfaceFraming()
            if presentation.volume != oldValue.volume { setMasterVolume(Double(PlaybackVolumeState.shared.normalizedVolume)) }
            if presentation.rate != oldValue.rate {
                sceneClock.setPlaybackRate(Double(presentation.rate) / 100, hostTime: CACurrentMediaTime())
            }
            if presentation.listensToAudio != oldValue.listensToAudio { onAudioDemandChanged?() }
        }
    }

    var effectiveFraming: SceneCameraProjection.Adjustment {
        presentation.cameraAdjustment(systemFit: fitsCanvas)
    }

    private func updateSurfaceFraming() {
        let framing = effectiveFraming
        for surface in surfaces.values {
            surface.metalView.applyPresentation(adjustment: framing,
                flipped: presentation.flippedHorizontally, allowsMouseParallax: presentation.allowsMouseParallax,
                freeBackdropRGB: presentation.freeBackdropRGB)
        }
    }

    func setMasterVolume(_ volume: Double) {
        soundPlaybackRegistry?.setMasterVolume(volume * (Double(presentation.volume) / 100))
    }

    /// A host is process-local runtime state. SceneDaemonRuntime owns the
    /// product instance; the explicit DEBUG evidence runner owns its own.
    init(textureDecodeCacheBudget: SceneTextureDecodeCacheBudget,
         surfacePreparationQueue: DispatchQueue,
         scenePostProcessing: ScenePostProcessingMode,
         sceneShadowQuality: SceneShadowQuality = .adaptive,
         preparedVolumeLighting: SceneVolumeLightingQuality = .enabled,
         allowsSceneReflection: Bool = true,
         inPlaceReflectionSupport: SceneReflectionInPlaceSupport = .none,
         userShortcutOpener: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.userShortcutOpener = userShortcutOpener
        self.textureDecodeCacheBudget = textureDecodeCacheBudget
        self.surfacePreparationQueue = surfacePreparationQueue
        self.scenePostProcessing = scenePostProcessing
        self.preparedVolumeLighting = preparedVolumeLighting
        self.sceneVolumeLighting = preparedVolumeLighting
        self.sceneShadowQuality = sceneShadowQuality
        self.inPlaceReflectionSupport = inPlaceReflectionSupport
        self.sceneReflectionEnabled = allowsSceneReflection
        installObservers()
    }

    deinit {
        releaseUserShortcutScopes()
        removePointerEventMonitors()
        if let activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(
                activeSpaceObserver
            )
        }
    }

    func activate(
        _ context: SceneDesktopWallpaperLaunchContext,
        preparedSurfaces: [PreparedSurface],
        userPropertyTextureLoad: SceneUserPropertyTextureLoadResult
    ) throws {
        // Preparation has completed and relinquished the shared VM domain.
        // Rebase QuickJS's stack guard before any main-thread provider/VM call.
        context.propertyVectorScriptProgram.domain?.adoptCurrentThread()
        precondition(launchContext == nil, "a session owns exactly one launch")
        nextVideoProviderEpoch &+= 1
        videoTextureSourceRegistry = SceneVideoTextureSourceRegistry(
            epoch: nextVideoProviderEpoch,
            capturesLifecycleObservations: context.capturesExecutionObservations,
            pausedHostTime: sceneClock.isPaused ? CACurrentMediaTime() : nil
        )
        sceneScriptPuppetPoseSurface = nil
        launchContext = context
        requestedRasterSamples = context.rasterSamples.requested
        mediaThumbnailTextures = SceneMediaThumbnailTextureStore(
            device: context.preparedDeviceResources.device,
            textureUploadCommandQueue: context.preparedDeviceResources.baseImages.textureLoader.uploadCommandQueue,
            onPublication: { [weak self] store in
                Task { @MainActor [weak self] in self?.enqueueMediaThumbnailPublication(store) }
            }
        )
        installUserShortcuts(context.userShortcuts)
        self.userPropertyTextureLoad = userPropertyTextureLoad
        evaluationTransaction = .init()
#if DEBUG
        let activateStageStart = CACurrentMediaTime()
        debugDynamicLayerVisibilitySignature = nil
#endif
        // Sound sources must be installed before video preparation releases
        // the first script frame.
        nextSoundPlaybackEpoch &+= 1
        let soundPlaybackRegistry = SceneSoundPlaybackRegistry(
            program: context.soundPlaybackProgram,
            epoch: nextSoundPlaybackEpoch
        )
        self.soundPlaybackRegistry = soundPlaybackRegistry
        // 新注册表继承公共静音意图（M0.2）。
        if !isVisible || PlaybackMuteState.shared.isMuted {
            soundPlaybackRegistry.setMuted(true)
        }
        setMasterVolume(Double(PlaybackVolumeState.shared.normalizedVolume))
        soundPlaybackRegistry.start(
            paused: !isVisible || sceneClock.isPaused,
            userValues: context.liveState.userValues
        )
        updateAudioSpectrumDemand(context, hasParticleAudioConsumer: nil)
        guard installInitialSurfaces(preparedSurfaces) else {
            stop()
            throw SceneDesktopWallpaperHostLaunchError.noSurface
        }
        let descriptor = context.runtimeInput.renderDescriptor
        inPlacePostProcessingSupport = if context.canKeepOrdinaryPostProcessingWithoutBloom {
            .noBloom
        } else if scenePostProcessing == .enabled, descriptor.camera.clearEnabled, !descriptor.hdrEnabled,
                  !context.sceneScriptScalarProgram.hasBloomOwner,
                  surfaces.values.allSatisfy({ surface in
                      surface.metalView.requiresReadableDrawableWithoutBloomOrReflection
                          && surface.metalView.renderer.bloomPostProcess != nil
                  }) {
            .standardBloom
        } else {
            .none
        }
        if context.hasNoReflectionReceivers {
            inPlaceReflectionSupport = .noReceiver
        }
        let renderers = surfaces.values.lazy.map { $0.metalView.renderer }
        canSwitchPreparedMSAA = requestedRasterSamples > 1 && requestedRasterSamples == context.rasterSamples.device
            && descriptor.camera.clearEnabled && !context.mayReadSourceSceneEnvironment
            && renderers.allSatisfy { $0.multisampleTargets != nil
                && !$0.hasPreparedReflectionConsumers && !$0.mayKeepRenderedColorHistory }
        inPlaceShadowSupport = if descriptor.camera.clearEnabled, sceneShadowQuality.isEnabled,
           context.preparedDeviceResources.staticModels.pipeline?.supportsShadowTiers == true,
           !context.mayReadSourceSceneEnvironment,
           renderers.allSatisfy({ !$0.hasPreparedReflectionConsumers && !$0.mayKeepRenderedColorHistory }) {
            context.materialAssetCatalog.modelAlbedoSurvivesShadowToggle ? .allTiers : .enabledTiers
        } else {
            .none
        }
        var hasPotentialPointVolume = false
        var hasPotentialSpotVolume = false
        for layer in descriptor.layers {
            hasPotentialPointVolume = hasPotentialPointVolume
                || layer.pointLight?.volumeContribution(withoutOccluders: true) != nil
            hasPotentialSpotVolume = hasPotentialSpotVolume || layer.spotLight?.castsVolumetrics == true
            if hasPotentialPointVolume && hasPotentialSpotVolume { break }
        }
        if !hasPotentialPointVolume && !hasPotentialSpotVolume {
            inPlaceVolumeSupport = .noProducer
        } else if preparedVolumeLighting.isEnabled {
            let pointCount = preparedVolumeLighting == .ultra ? 6 : 4
            let volumeSupport: SceneVolumeInPlaceSupport
            if renderers.allSatisfy({ $0.pointVolumePipelines?.supportsBothOrders == true }) {
                volumeSupport = .pointBothOrders
            } else if renderers.allSatisfy({
                $0.pointVolumePipelines?.pipeline(for: preparedVolumeLighting)?.quadraturePointCount == pointCount
            }) {
                volumeSupport = .pointLight
            } else if descriptor.camera.clearEnabled,
                      renderers.allSatisfy(\.hasPreparedSpotlight),
                      !hasPotentialPointVolume {
                volumeSupport = .spotlight
            } else {
                volumeSupport = .none
            }
            // Mixed point and cone preparation keeps its single-sample boundary.
            let allowsSpotlightEdit = volumeSupport == .spotlight || context.rasterSamples.requested == 1
            if volumeSupport != .none, renderers.allSatisfy({
                !$0.hasPreparedReflectionConsumers
                    && (!$0.hasPreparedSpotlight || (allowsSpotlightEdit && !$0.mayKeepRenderedColorHistory))
            }) {
                inPlaceVolumeSupport = volumeSupport
            }
        }
#if DEBUG
        NSLog("MWX LAUNCH-STAGE: stage=activate-surfaces elapsedMs=%.0f", (CACurrentMediaTime() - activateStageStart) * 1000)
#endif
        installPointerEventMonitorsIfNeeded()
#if DEBUG
        NSLog(
            "MWX LAUNCH-STAGE: stage=activate-end elapsedMs=%.0f",
            (CACurrentMediaTime() - activateStageStart) * 1000
        )
#endif
    }

    func promote(firstPresentation: SceneFirstFramePresentationRegistration?) {
        let heldInitialFrame = initialPresentationCohort.isHeld
        initialPresentationCohort.reset()
        isVisible = true
        reconcileSystemMediaDemand(requestID: firstPresentation?.requestID)
        firstFramePresentationRegistration = firstPresentation
        for surface in surfaces.values {
            surface.metalView.registerFirstPresentation { [weak firstPresentation] drawable in
                firstPresentation?.arm(on: drawable) ?? false
            }
            surface.window.alphaValue = 1
            Self.orderSurfaceWindow(surface.window)
        }
        soundPlaybackRegistry?.setMuted(!isOutputActive || PlaybackMuteState.shared.isMuted)
        if isOutputActive, !sceneClock.isPaused { soundPlaybackRegistry?.resume() }
        installPointerEventMonitorsIfNeeded()
        // A paused candidate already rendered its frame while transparent.
        // Present it once visibly without rerunning its simulation.
        surfaces.values.forEach { $0.didSubmitSimulationFrame = false }
        if sceneClock.isPaused, let mediaThumbnailTextures {
            _ = refreshPausedMediaPublications(mediaThumbnailTextures.snapshot())
        }
        if sceneClock.isPaused || heldInitialFrame { startFrameDriver() }
    }

    func reconcileSystemMediaDemand(requestID: UUID? = nil) {
        let retired = launchContext?.sceneScriptDynamicLayerRuntime.snapshot().destroyedAuthoredLayerIDs ?? []
        var usesSystemMedia = launchContext?.requiresSystemMedia(excludingLayerIDs: retired) == true
#if DEBUG
        if (SceneDesktopWallpaperHost.usesDebugEvidenceWindow
            || ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-root")),
           ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_SYSTEM_MEDIA"] != "1" {
            usesSystemMedia = false
        }
#endif
        if usesSystemMedia, isVisible, isOutputActive, let requestID = requestID ?? launchRequestID {
            SceneSystemMediaDemandRegistry.shared.acquire(lifecycleID, requestID: requestID)
        } else {
            SceneSystemMediaDemandRegistry.shared.release(lifecycleID)
        }
    }

    /// Keep the previous frame/resources available until the parent accepts the
    /// replacement's real presentation. A revoked candidate can restore it.
    func suspendPresentationForHandoff() {
        isVisible = false
        surfaces.values.forEach { $0.window.alphaValue = 0 }
        soundPlaybackRegistry?.setMuted(true)
        setPlaybackPaused(true)
        removePointerEventMonitors()
        SceneSystemMediaDemandRegistry.shared.release(lifecycleID)
    }

    func setOutputActive(_ active: Bool, playbackPaused: Bool) {
        let reactivatesOutput = active && !isOutputActive
        isOutputActive = active
        setPlaybackPaused(playbackPaused || !active)
        soundPlaybackRegistry?.setMuted(!active || !isVisible || PlaybackMuteState.shared.isMuted)
        if active, isVisible {
            installPointerEventMonitorsIfNeeded()
        } else {
            removePointerEventMonitors()
        }
        reconcileSystemMediaDemand()
        if reactivatesOutput, isVisible, sceneClock.isPaused,
           surfaces.values.contains(where: { $0.simulationFrame != nil && !$0.didSubmitSimulationFrame }) {
            startFrameDriver()
        }
    }


    func stop() {
        teardownSurfaces(clearContext: true, reason: .surfaceStop)
    }
#if DEBUG
    func debugSnapshot(captureSurfaceState: Bool = false) -> SceneDesktopWallpaperHost.DebugSnapshot {
        let committed = evaluationTransaction.committedSnapshot
        let committedTopology = captureSurfaceState
            ? launchContext?.sceneScriptDynamicLayerRuntime.snapshot() : nil
        return SceneDesktopWallpaperHost.DebugSnapshot(
            surfaceCount: surfaces.count,
            windowNumbers: surfaces.values.map { $0.window.windowNumber }.sorted(),
            sessionID: lifecycleID,
            requestID: launchRequestID,
            sceneTime: sceneClock.currentSceneTime(hostTime: CACurrentMediaTime()),
            committedFrameIndex: committed?.frameIndex,
            committedGeneration: committed?.generation,
            committedTopologyRevision: committedTopology?.topologyRevision,
            committedDestroyedLayerIDs: committedTopology?.destroyedAuthoredLayerIDs.sorted() ?? [],
            surfacesByDisplay: captureSurfaceState ? debugSurfaceSnapshots() : [:],
            spriteAnimationLayerIDsByDisplay: surfaces.mapValues { $0.metalView.spriteAnimationLayerIDs.sorted() },
            isPlaybackPaused: sceneClock.isPaused,
            isFrameDriverActive: frameTimer?.isValid == true
        )
    }

    private func debugSurfaceSnapshots() -> [CGDirectDisplayID: SceneDesktopWallpaperHost.DebugSurfaceSnapshot] {
        typealias Snapshot = SceneDesktopWallpaperHost.DebugSurfaceSnapshot
        let targetFrames = Dictionary(uniqueKeysWithValues: Self.surfaceScreens(topology: screenTopology).map {
            ($0.1, $0.0.frame)
        })
        return Dictionary(uniqueKeysWithValues: surfaces.map { displayID, surface in
            let view = surface.metalView
            let frame = surface.simulationFrame
            let graph = view.renderer.imageCompositor.resolvedMaterialRuntime?.submissions
            return (displayID, Snapshot(
                surfaceIdentity: String(UInt(bitPattern: ObjectIdentifier(surface))),
                viewIdentity: String(UInt(bitPattern: ObjectIdentifier(view))),
                rendererTextureRegistryIdentity: String(UInt(bitPattern: ObjectIdentifier(view.renderer.textureRegistry))),
                graphRuntimeIdentity: graph?.runtimeInstanceIdentity,
                windowNumber: surface.window.windowNumber,
                windowFrame: Snapshot.rectangle(surface.window.frame),
                viewBounds: Snapshot.rectangle(view.bounds),
                drawableSize: [Double(view.metalLayer.drawableSize.width), Double(view.metalLayer.drawableSize.height)],
                contentsScale: Double(view.metalLayer.contentsScale),
                targetFrame: targetFrames[displayID].map(Snapshot.rectangle),
                simulationFrameIndex: frame?.timing.frameIndex,
                dynamicGeneration: frame?.context.dynamicValues.generation,
                sceneTime: frame?.timing.sceneTime,
                topologyRevision: frame?.topology.topologyRevision,
                destroyedLayerIDs: frame?.topology.destroyedAuthoredLayerIDs.sorted() ?? [],
                spriteTimes: frame?.spriteTimes ?? [:],
                particleStateIdentity: surface.particlePlayback?.lifecycleIdentity.uuidString,
                particleLayers: surface.particlePlayback?.debugLayerSnapshots() ?? []
            ))
        })
    }

    @discardableResult
    func requestDebugSnapshot(
        windowNumber: Int,
        reason: String,
        outputDirectory: URL,
        kind: SceneDebugFrameCapture.RequestClass
    ) -> SceneDebugFrameCapture.Admission {
        guard let surface = surfaces.values.first(where: {
            $0.window.windowNumber == windowNumber
        }) else {
            SceneDebugFrameCapture.reportRejected(reason: reason, stage: "surface-lookup")
            return .rejected("surface-lookup")
        }
        let admission = surface.metalView.requestDebugSnapshot(
            reason: reason,
            outputDirectory: outputDirectory, kind: kind
        )
        if case .accepted = admission, sceneClock.isPaused {
            surface.didSubmitSimulationFrame = false
            startFrameDriver()
        }
        return admission
    }

    /// DEBUG evidence: the current particle load report lines, captured at
    /// request time so bursty/short-lifetime child systems are represented by
    /// their live state instead of the launch-time zero-particle summary.
    func debugParticleLoadReportLines() -> [String] {
        surfaces.values.sorted { $0.window.windowNumber < $1.window.windowNumber }
            .compactMap { $0.particlePlayback?.loadReportLines(descriptor: $0.metalView.renderer.renderDescriptor) }
            .flatMap { $0 }
    }

    func setDebugPointerOverride(_ input: SceneSurfacePointerInput?) {
        debugPointerOverride = input
        updateMouseLocations()
    }

    @discardableResult
    func debugResizeSurfaces(scale: CGFloat) -> Bool {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
              scale.isFinite,
              scale > 0,
              scale <= 1,
              !surfaces.isEmpty else { return false }
        for (screenID, surface) in surfaces {
            let reference = debugSurfaceReferenceFrames[screenID]
                ?? surface.window.frame
            debugSurfaceReferenceFrames[screenID] = reference
            let size = CGSize(
                width: max(1, reference.width * scale),
                height: max(1, reference.height * scale)
            )
            let frame = NSRect(
                x: reference.midX - size.width / 2,
                y: reference.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            surface.window.setFrame(frame, display: true, animate: false)
        }
        return true
    }

    func debugRetainSurfaces(_ count: Int) -> Bool {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow, let context = launchContext else { return false }
        let topology = screenTopology.isEmpty ? SceneScreenTopology.capture() : screenTopology
        let screens = Self.surfaceScreens(topology: topology).filter { surfaces[$0.1] != nil }
        guard count > 0, count < surfaces.count, count <= screens.count else { return false }
        let selected = Array(screens.prefix(count))
        let retainedIDs = Set(selected.map(\.1))
        screenTopology = topology.filter { retainedIDs.contains($0.displayID) }
        reconcileSurfaceScreens(selected, context: context)
        return surfaces.count == count
    }

    func debugSelectSurfaces(indices: [Int]) -> Bool {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow, let context = launchContext else { return false }
        let pool = Self.debugSurfacePool()
        guard !indices.isEmpty, Set(indices).count == indices.count,
              indices.allSatisfy({ pool.indices.contains($0) }) else { return false }
        screenTopology = indices.map { pool[$0] }
        reconcileSurfaceScreens(Self.surfaceScreens(topology: screenTopology), context: context)
        return true
    }

    @discardableResult
    func debugInvalidateResolvedMaterialRuntimes(
        reason: SceneGraphExecutionResetReason
    ) -> Bool {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
              !surfaces.isEmpty else { return false }
        surfaces.values.forEach {
            $0.metalView.invalidateResolvedMaterialRuntime(reason: reason)
        }
        return true
    }

    @discardableResult
    func setDebugDropDynamicValuesFrameIndex(_ frameIndex: UInt64?) -> Bool {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow else { return false }
        debugDropDynamicValuesFrameIndex = frameIndex
        debugDidDropDynamicValues = false
        debugDidLogDynamicValuesRecovery = false
        return true
    }
#endif
    private func installObservers() {
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reassertSurfaceVisibility()
        }
    }

    func applyDisplayConfiguration(_ topology: [SceneScreenTopology]) {
        guard !topology.isEmpty else { return }
        // 主 App 裁决目标屏；实际几何在协调时取对应 live screen。
        screenTopology = topology
        scheduleScreenConfigurationReconciliation(topology)
    }

    private func scheduleScreenConfigurationReconciliation(
        _ topology: [SceneScreenTopology]
    ) {
        guard launchContext != nil else { return }
        screenReconciliationWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let launchContext = self.launchContext else { return }
            self.reconcileSurfaceScreens(Self.surfaceScreens(topology: topology), context: launchContext)
        }
        screenReconciliationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }

    func reassertSurfaceVisibility() {
        guard isVisible else { return }
        guard launchContext != nil else { return }
        for surface in surfaces.values {
            surface.window.level = Self.wallpaperWindowLevel
            if !surface.window.isVisible {
                Self.orderSurfaceWindow(surface.window)
            }
        }
        updateMouseLocations()
    }

    func textTexturePublicationDidChange(_ store: SceneDynamicTextTextureStore) {
        guard dynamicTextTextures === store, !initialPresentationCohort.isHeld else { return }
        for surface in surfaces.values { surface.didSubmitSimulationFrame = false }
        if sceneClock.isPaused || awaitsInitialPresentation { startFrameDriver() }
    }

    func enqueueMediaThumbnailPublication(_ store: SceneMediaThumbnailTextureStore) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.mediaThumbnailTextures === store,
                  !self.initialPresentationCohort.isHeld, self.sceneClock.isPaused,
                  self.refreshPausedMediaPublications(store.snapshot()) else { return }
            self.startFrameDriver()
        }
    }

    static func screenID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey(rawValue: "NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    nonisolated static func sceneScriptStorageScreenIdentity(
        _ displayID: CGDirectDisplayID
    ) -> String? {
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let serial = CGDisplaySerialNumber(displayID)
        guard vendor != 0, model != 0, serial != 0 else { return nil }
        return "display-v1-\(vendor)-\(model)-\(serial)"
    }

    static var wallpaperWindowLevel: NSWindow.Level {
        if SceneDesktopWallpaperHost.usesBackgroundEvidenceWindow { return .normal }
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
            return .floating
        }
        return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
    }

    static func orderSurfaceWindow(_ window: NSWindow, makesKey: Bool = false) {
        if SceneDesktopWallpaperHost.usesBackgroundEvidenceWindow {
            window.orderBack(nil)
        } else if makesKey {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    static var windowCollectionBehavior: NSWindow.CollectionBehavior {
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
            return [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        }
        return [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }


}


extension ScenePlaybackPresentation {
    func cameraAdjustment(systemFit: Bool) -> SceneCameraProjection.Adjustment {
        let layout: SceneCameraProjection.Layout = switch resolvedAlignment(systemFit: systemFit) {
        case .system, .cover: .cover
        case .fit: .fit
        case .center: .center
        case .stretch: .stretch
        case .free: .free
        }
        return .init(position: position, zoom: zoom, layout: layout,
                     horizontalPosition: horizontalPosition, verticalPosition: verticalPosition)
    }
}

extension SceneCameraProjection.Adjustment {
    func automaticMipDensity(camera: SceneRenderDescriptor.CameraDescriptor, drawable: CGSize,
                             zoomUpperBound: Float) -> Double {
        guard camera.authoredOrthographicProjectionActive == true,
              let width = camera.orthoWidth, let height = camera.orthoHeight,
              width.isFinite, height.isFinite, width > 0, height > 0,
              drawable.width > 0, drawable.height > 0 else { return 0 }
        return automaticMipDensity(canvas: SIMD2(width, height), drawable: drawable,
                                   authoredZoom: zoomUpperBound)
    }
}
