import AppKit
import QuartzCore
import simd
extension SceneDesktopWallpaperSession {
    private var sceneFrameInterval: TimeInterval {
        1.0 / effectiveAnimationFPS
    }
    private var sceneBusyFrameRetryInterval: TimeInterval {
        max(0.001, sceneFrameInterval / 8.0)
    }
#if DEBUG
    static let debugSceneTimeOverride: TimeInterval? = {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
              let rawValue = ProcessInfo.processInfo.environment[
                "MYWALLPAPERX_SCENE_DEBUG_SCENE_TIME"
              ],
              let value = TimeInterval(rawValue),
              value.isFinite,
              value >= 0 else { return nil }
        return value
    }()
    static let debugWallDateOverride: Date? = {
        guard SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
              let rawValue = ProcessInfo.processInfo.environment[
                "MYWALLPAPERX_SCENE_DEBUG_WALL_DATE"
              ] else { return nil }
        return ISO8601DateFormatter().date(from: rawValue)
    }()
#endif
    func startFrameDriver() {
        guard initialVideoPreparation == nil else { return }
        frameTimer?.invalidate()
        frameTimer = nil
        frameDriverDeadline = nil
#if DEBUG
        ScenePerformanceHUDController.shared.showIfNeeded()
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
            NSLog(
                "MWX DEBUG SCENE: phase=frame-driver-start paused=%@",
                sceneClock.isPaused ? "true" : "false"
            )
        }
#endif
        // A newly loaded or rebuilt paused surface still needs its frozen first
        // frame. scheduleFrameDriver keeps the repeating driver stopped.
        guard !initialPresentationCohort.isHeld else { return }
        let initialDeadline = CACurrentMediaTime()
        pausedFrameRetryDeadline = sceneClock.isPaused ? initialDeadline + 1 : nil
        let attempt = renderFrame()
        scheduleFrameDriver(after: attempt, scheduledDeadline: initialDeadline)
#if DEBUG
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
            NSLog(
                "MWX DEBUG SCENE: phase=frame-driver-ready timer=%@",
                frameTimer?.isValid == true ? "active" : "inactive"
            )
        }
#endif
    }
    func retuneFrameDriver() {
        guard frameTimer != nil, isVisible, !sceneClock.isPaused else { return }
        armFrameDriver(at: CACurrentMediaTime() + sceneFrameInterval)
    }

    func scheduleFrameDriver(
        after attempt: SceneFrameDriverAttempt,
        scheduledDeadline: CFTimeInterval
    ) {
        let now = CACurrentMediaTime()
        // A paused first frame may briefly wait for a drawable or an in-flight
        // GPU transaction. Reuse this driver with a bounded admission deadline.
        let retryPausedFrame = (attempt == .busy || attempt == .dropped)
            && pausedFrameRetryDeadline.map { now < $0 } == true
        guard launchContext != nil, !initialPresentationCohort.isHeld,
              !sceneClock.isPaused || retryPausedFrame || awaitsInitialPresentation else {
            frameTimer?.invalidate()
            frameTimer = nil
            frameDriverDeadline = nil
            return
        }
#if DEBUG
        switch attempt {
        case .rendered:
            ScenePerformanceCounterHub.shared.bump(.framesRendered)
            ScenePerformanceCounterHub.shared.recordLaunchPhase(
                .firstVisibleFrame, uptimeMicros: ScenePerformanceCounterHub.nowUptimeMicros())
        case .busy, .waitingForTexture: ScenePerformanceCounterHub.shared.bump(.framesBusy)
        case .dropped: ScenePerformanceCounterHub.shared.bump(.framesDropped)
        case .inactive: ScenePerformanceCounterHub.shared.bump(.framesInactive)
        }
#endif
        guard attempt != .inactive, attempt != .waitingForTexture else {
            frameTimer?.invalidate()
            frameTimer = nil
            frameDriverDeadline = nil
            return
        }
        let interval = sceneFrameInterval
        let nominal = scheduledDeadline + interval
        let nextDeadline: CFTimeInterval
        if sceneClock.isPaused {
            nextDeadline = attempt == .busy ? now + sceneBusyFrameRetryInterval : max(nominal, now)
        } else if nominal <= now {
            // Keep one future deadline even when rendering consumed several periods.
            let nextSlot = nominal + (floor((now - nominal) / interval) + 1) * interval
            nextDeadline = nextSlot > now ? nextSlot : nextSlot + interval
#if DEBUG
            SceneFramePerformanceTelemetry.productEvidence(sessionID: lifecycleID)?.recordScheduleRealignment()
#endif
        } else {
            nextDeadline = nominal
        }
        armFrameDriver(at: nextDeadline)
    }
    @discardableResult
    private func armFrameDriver(at deadline: CFTimeInterval, waitingForGPU: Bool = false) -> Timer {
        frameTimer?.invalidate()
        frameDriverDeadline = deadline
        let delay = max(0.000_001, deadline - CACurrentMediaTime())
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            guard let self, self.frameTimer === timer else { return }
            let now = CACurrentMediaTime(), interval = self.sceneFrameInterval
#if DEBUG
            // The timer runs on the main RunLoop and is also fired by main-actor admission callbacks.
            let telemetry = MainActor.assumeIsolated {
                SceneFramePerformanceTelemetry.productEvidence(sessionID: self.lifecycleID)
            }
            telemetry?.recordTimerCallback(lateness: now - deadline,
                frameInterval: interval, waitingForGPU: waitingForGPU)
#endif
            self.frameTimer = nil
            if self.waitForFrameAdmission(after: deadline) {
#if DEBUG
                telemetry?.recordAdmissionWait()
#endif
                return
            }
            let cadence = waitingForGPU || now >= deadline + interval ? now : deadline
            let attempt = self.renderFrame()
            self.scheduleFrameDriver(after: attempt, scheduledDeadline: cadence)
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        return timer
    }
    private func waitForFrameAdmission(after deadline: CFTimeInterval) -> Bool {
        guard isVisible, !sceneClock.isPaused, !surfaces.isEmpty,
              surfaces.values.allSatisfy({ $0.metalView.shouldDeferResolvedMaterialFrame }) else { return false }
        let nextCheck = max(deadline, CACurrentMediaTime()) + sceneFrameInterval
        let timer = armFrameDriver(at: nextCheck, waitingForGPU: true)
        for (displayID, surface) in surfaces {
            surface.metalView.renderer.imageCompositor.resolvedMaterialRuntime?.submissions
                .notifyWhenFrameAdmissionOpens { [weak self, weak surface, weak timer] in
                    guard let self, let surface, let timer, self.frameTimer === timer,
                          self.surfaces[displayID] === surface else { return }
                    timer.fire()
                }
        }
        return true
    }
    private func advanceFrameTiming(hostTime: TimeInterval, wallDate: Date)
        -> (SceneFrameTiming, particleInterval: TimeInterval) {
        let timing = sceneClock.advance(hostTime: hostTime, wallDate: wallDate)
        // The elapsed sample may include time under a slower, superseded rate.
        let particleInterval = max(sceneFrameInterval, pendingParticleFrameInterval)
        pendingParticleFrameInterval = 0
        return (timing, particleInterval)
    }
    private func renderFrame() -> SceneFrameDriverAttempt {
        // Always-on counters: bypass-only recording, no control flow change.
#if DEBUG
        ScenePerformanceCounterHub.shared.bump(.frameAttempts)
        let hubCPUFrameStart = ProcessInfo.processInfo.systemUptime
#endif
        defer {
#if DEBUG
            ScenePerformanceCounterHub.shared.add(
                .cpuFrameMicros,
                ScenePerformanceCounterHub.micros(since: hubCPUFrameStart)
            )
#endif
        }
        guard let mediaThumbnailTextures, launchContext != nil, !surfaces.isEmpty,
              !initialPresentationCohort.isHeld else { return .inactive }
        if waitingForScriptMip { return .waitingForTexture }
        if hasHeldScriptMipFrame || (sceneClock.isPaused && surfaces.values.allSatisfy({ $0.simulationFrame != nil })) {
            if sceneClock.isPaused { _ = refreshPausedMediaPublications(mediaThumbnailTextures.snapshot()) }
            let attempt = renderSurfaces()
            if attempt != .busy { hasHeldScriptMipFrame = false }
            return attempt
        }
        promotePendingDeferredLayerVisibilityIfReady()
        guard let launchContext else { return .inactive }
        defer { reconcileSystemInputConsumers(launchContext) }
#if DEBUG
        let performanceTelemetry = SceneDesktopWallpaperHost.usesDebugEvidenceWindow
            ? SceneFramePerformanceTelemetry.debugEvidence
            : SceneFramePerformanceTelemetry.productEvidence(sessionID: lifecycleID)
        performanceTelemetry?.recordDriverCallback()
#else
        let performanceTelemetry: SceneFramePerformanceTelemetry? = SceneFramePerformanceTelemetry.debugEvidence
#endif
        updateMouseLocations()
#if DEBUG
        let wallDate = Self.debugWallDateOverride ?? Date()
#else
        let wallDate = Date()
#endif
        let (advancedTiming, renderFrameInterval) = advanceFrameTiming(
            hostTime: CACurrentMediaTime(), wallDate: wallDate)
#if DEBUG
        let timing: SceneFrameTiming
        if let sceneTime = Self.debugSceneTimeOverride {
            timing = SceneFrameTiming(
                frameIndex: advancedTiming.frameIndex,
                hostTime: advancedTiming.hostTime,
                sceneTime: sceneTime,
                rawFrameTime: advancedTiming.rawFrameTime,
                simulationFrameTime: advancedTiming.simulationFrameTime,
                droppedFrameTime: advancedTiming.droppedFrameTime,
                wallDate: advancedTiming.wallDate
            )
        } else {
            timing = advancedTiming
        }
#else
        let timing = advancedTiming
#endif
#if DEBUG
        performanceTelemetry?.recordFrameDelta(raw: timing.rawFrameTime, dropped: timing.droppedFrameTime)
#endif
        soundPlaybackRegistry?.advance(hostTime: timing.hostTime)
        let definitionIndex = launchContext.dynamicDefinitionIndex
        let audioSpectrumFrame = presentation.listensToAudio ? SceneAudioSpectrumInbox.shared.prepareFrame() : nil
        let audioSpectrum = audioSpectrumFrame?.snapshot ?? .silent
        let timelineSample = launchContext.timelinePlaybackRuntime.sample(
            sceneTime: timing.sceneTime
        )
        let timelineValues = timelineSample.values
        let mediaInput = SceneMediaThumbnailInbox.shared.latest()
        let mediaThumbnailSnapshot = mediaThumbnailTextures.snapshot()
        let mediaThumbnailGenerationIsTerminal =
            mediaThumbnailSnapshot.generation == mediaInput.generation
                && mediaThumbnailSnapshot.pendingGeneration == nil
        let sceneScriptMediaThumbnailEvent = mediaThumbnailGenerationIsTerminal
            ? SceneScriptMediaThumbnailEventInput(snapshot: mediaInput) : nil
        let sceneScriptMediaPlaybackEvent =
            SceneScriptMediaPlaybackEventInput(snapshot: mediaInput)
        let sceneScriptMediaPropertiesEvent =
            SceneScriptMediaPropertiesEventInput(snapshot: mediaInput)
        let sceneScriptMediaTimelineEvent =
            SceneScriptMediaTimelineEventInput(snapshot: mediaInput)
        let sceneScriptMediaEvents = SceneScriptMediaFrameEvents(
            playback: sceneScriptMediaPlaybackEvent,
            properties: sceneScriptMediaPropertiesEvent,
            thumbnail: sceneScriptMediaThumbnailEvent,
            timeline: sceneScriptMediaTimelineEvent
        )
        let layerMutationSnapshot = launchContext.sceneScriptDynamicLayerRuntime
            .snapshot()
        // SceneScript `update(value)` receives the current published value;
        // the authored descriptor is only the seed. Carry forward typed
        // targets according to their user/timeline input contract.
        let frameUserValues = launchContext.sceneScriptDynamicLayerRuntime
            .projectPreparedTextUserValues(from: launchContext.liveState.userValues,
                previousValue: evaluationTransaction.previousValue(for:))
        var commonSceneScriptValues = evaluationTransaction
            .previousValues(for: launchContext.sceneScriptStatefulTargets,
                userValues: frameUserValues, timelineValues: timelineValues)
        let vectorInputTargets = launchContext.propertyVectorScriptProgram.inputTargets
        for (target, committedMutation) in layerMutationSnapshot.authoredLayerValues {
            // A transform callback's previous return also lives in the layer
            // journal. Current timeline and user inputs seed the next callback.
            if (timelineValues[target] != nil || frameUserValues[target] != nil),
               vectorInputTargets.contains(target),
               case let .layer(_, field) = target,
               field == .origin || field == .scale || field == .angles { continue }
            commonSceneScriptValues[target] = committedMutation
        }
        let preliminarySceneScriptResolution = SceneDynamicSnapshotResolver().resolve(
            frameIndex: timing.frameIndex,
            generation: 0,
            index: definitionIndex,
            userValues: frameUserValues,
            timelineValues: timelineValues,
            sceneScriptValues: commonSceneScriptValues
        )
        let preliminaryForSceneScript = preliminarySceneScriptResolution.snapshot
        // Only the already committed topology may create surface geometry. This
        // occurs before the launch clock samples any newly registered instance.
        for surface in surfaces.values {
            surface.synchronizeDynamicPuppets(layerMutationSnapshot,
                preparedResources: launchContext.preparedDeviceResources,
                playbackRuntime: launchContext.puppetAnimationPlaybackRuntime)
        }
        launchContext.puppetAnimationPlaybackRuntime.synchronizeDynamicLayers(
            topologyRevision: layerMutationSnapshot.topologyRevision,
            liveLayerIDs: Set(layerMutationSnapshot.dynamicLayers.lazy
                .filter { $0.puppetMeshPath != nil }.map(\.id)),
            destroyedAuthoredLayerIDs: layerMutationSnapshot.destroyedAuthoredLayerIDs)
        let puppetAnimationFrame = launchContext.puppetAnimationPlaybackRuntime.advance(
            frameIndex: timing.frameIndex, sceneTime: timing.sceneTime,
            dynamicValues: preliminaryForSceneScript)
#if DEBUG
        // Reuse the opt-in bone evidence profile and the already sampled frame;
        // a changing combined mesh alone cannot prove which clip resumed.
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
           timing.frameIndex <= 1200, timing.frameIndex % 30 == 0 {
            for animation in puppetAnimationFrame.animationSnapshots
            where ScenePuppetBoneEvidence.isEnabled(for: animation.identity.layerID) {
                NSLog("MWX DEBUG SCENE: phase=puppet-animation-playback layer=%d index=%@ animationLayer=%@ animation=%d frame=%llu currentFrame=%.6f rate=%.6f playing=%@ visible=%@",
                    animation.identity.layerID, animation.identity.animationLayerIndex.map(String.init)
                        ?? String(describing: animation.identity.instance),
                    animation.identity.animationLayerID.map(String.init) ?? "none", animation.animationID,
                    timing.frameIndex, animation.currentFrame, animation.rate,
                    animation.isPlaying ? "true" : "false", animation.visible ? "true" : "false")
            }
        }
#endif
        let userPropertiesJSON = launchContext.propertyVectorScriptProgram
            .userPropertiesJSON(
                effectiveValues: launchContext.liveState.effectiveValues,
                revision: launchContext.liveState.revision
            )
        // Unavailable storage rejects its own callbacks; unrelated owners still advance.
        _ = launchContext.sceneScriptStorageSession?.beginFrameTransaction()
        let sceneScriptTopology = surfaces.values.first!.metalView.renderer
            .resolveFrameTopology(layerTopology: layerMutationSnapshot)
        // Only Puppet owners supply prepared poses. Cursor fallback worlds
        // remain phase-local; rendering resolves the subsequent snapshot.
        var puppetPoseFrames: [CGDirectDisplayID: ScenePuppetScriptPoseFrame] = [:]
        for (displayID, surface) in surfaces {
            if let pose = surface.prepareSceneScriptPuppetPoseFrame(
                timing: timing, puppetAnimationFrame: puppetAnimationFrame,
                dynamicValues: preliminaryForSceneScript,
                descriptor: sceneScriptTopology.descriptor, layersByID: sceneScriptTopology.layersByID,
                staticWorldFrames: sceneScriptTopology.staticWorldFrames,
                dynamicLayerIDs: sceneScriptTopology.dynamicLayerIDs
            ) {
                if puppetPoseFrames.isEmpty { puppetPoseFrames.reserveCapacity(surfaces.count) }
                puppetPoseFrames[displayID] = pose
            }
        }
        var scriptWorldFrames: [CGDirectDisplayID: [Int: simd_float4x4]] = [:]
        let cursor = prepareSceneScriptCursorBatch(
            launchContext: launchContext, timing: timing,
            preliminaryForSceneScript: preliminaryForSceneScript,
            descriptor: sceneScriptTopology.descriptor, layersByID: sceneScriptTopology.layersByID,
            staticWorldFrames: sceneScriptTopology.staticWorldFrames,
            dynamicLayerIDs: sceneScriptTopology.dynamicLayerIDs,
            perspectiveReplayRootIDs: sceneScriptTopology.utilityExecution.perspectiveReplayRootIDs,
            puppetPoseFrames: puppetPoseFrames,
            worldFramesBySurface: &scriptWorldFrames
        )
        let scriptSurface = cursor.surfaceID.flatMap { surfaces[$0] }
        let sceneScriptPuppetPoseFrame = cursor.surfaceID.flatMap { puppetPoseFrames[$0] } ?? .empty
        let worldFrames = cursor.surfaceID.flatMap { scriptWorldFrames[$0] }
            ?? sceneScriptPuppetPoseFrame.worldFrames
        let sceneScriptFrame = prepareSceneScriptFrame(launchContext, timing: timing, surface: cursor.surface)
        let particleLayerIDs = launchContext.particleLayerIDs
        let particleInstanceLayerIDs = preparedParticleLayers(in: launchContext)
        let particleObservations = particlePlaybackObservations(
            layerIDs: particleInstanceLayerIDs, committed: layerMutationSnapshot.particlePlayback)
        func visibilityResourcesPrepared(_ layerID: Int) -> Bool {
            layerVisibilityResourcesPrepared(layerID: layerID, requirements: launchContext.particleVisibilityRequirements,
                particleLayerIDs: particleLayerIDs, preparedParticles: particleInstanceLayerIDs)
        }
        let sceneScriptLayerSnapshotFailure: SceneScriptScalarRuntimeFailure?
        do {
            launchContext.propertyVectorScriptProgram.domain?.bindPuppetAnimationSources(
                launchContext.puppetAnimationPlaybackRuntime)
            try launchContext.propertyVectorScriptProgram.domain?.publishPuppetAnimationSnapshot(
                puppetAnimationFrame.animationSnapshots)
            try launchContext.propertyVectorScriptProgram.domain?.publishLayerSnapshot(
                    preliminaryForSceneScript,
                    descriptor: launchContext.renderDescriptor,
                    videoSnapshots: videoTextureSourceRegistry?.sceneScriptSnapshots(hostTime: timing.hostTime) ?? .empty,
                    soundPlaybackSnapshots: soundPlaybackRegistry?.sceneScriptSnapshots() ?? [:],
                    textureAnimationSnapshots:
                        launchContext.textureAnimationPlaybackRuntime.snapshots(sceneTime: timing.sceneTime),
                    particlePlaybackObservations: particleObservations,
                    particleInstanceLayerIDs: particleInstanceLayerIDs,
                    puppetAttachmentFrames:
                        surfaces.count == 1 ? sceneScriptPuppetPoseFrame.attachmentFrames : .empty,
                    destroyedAuthoredLayerIDs:
                        layerMutationSnapshot.destroyedAuthoredLayerIDs,
                    catalogToken: launchContext.frameSchema.sceneScriptLayerCatalogToken,
                    runtimeFieldLayerIDs: launchContext.frameSchema.sceneScriptRuntimeFieldLayerIDs,
                    preparedTextValues: launchContext.sceneScriptDynamicLayerRuntime.preparedTextValues(in: preliminaryForSceneScript),
                    awaitingHostFrameOutcome: true
                )
            try launchContext.propertyVectorScriptProgram.domain?.publishAnimationEvents(
                puppetAnimationFrame.animationEvents,
                failures: puppetAnimationFrame.eventFailures,
                timelineEvents: timelineSample.animationEvents)
            launchContext.timelinePlaybackRuntime.acceptPublishedEvents(from: timelineSample)
            try publishSceneScriptPuppetSource(
                scriptSurface, pose: sceneScriptPuppetPoseFrame, context: launchContext,
                timing: timing, dynamicValues: preliminaryForSceneScript,
                descriptor: sceneScriptTopology.descriptor, layersByID: sceneScriptTopology.layersByID,
                worldFrames: worldFrames
            )
            sceneScriptLayerSnapshotFailure = nil
        } catch let failure as SceneScriptScalarRuntimeFailure {
            sceneScriptLayerSnapshotFailure = failure
        } catch {
            sceneScriptLayerSnapshotFailure = .invalidArgument(
                String(describing: error)
            )
        }
        if let failure = sceneScriptLayerSnapshotFailure {
            restoreSceneScriptCursorEvents(cursor.drainedEvents)
#if DEBUG
        NSLog(
                "MWX SceneScript VM: family=shared-domain frame=%llu failure=%@ code=%@ fallback=previous-current",
                timing.frameIndex, String(describing: failure), failure.code
            )
#endif
        }
        let particleEmission = beginParticleEmissionFrame(context: launchContext, timing: timing,
            preliminary: preliminarySceneScriptResolution, topology: layerMutationSnapshot,
            layersByID: sceneScriptTopology.layersByID, definitionIndex: definitionIndex,
            poses: puppetPoseFrames, audio: audioSpectrum)
        defer {
            particleEmission?.discard()
            launchContext.propertyVectorScriptProgram.domain?.endParticlePlaybackFrame()
        }
        let projectedSceneScriptVectorInputs = preliminaryForSceneScript
            .typedValues(
                for: vectorInputTargets,
                valueTypes:
                    launchContext.propertyVectorScriptProgram.inputValueTypes
            )
        let sceneScriptVectorInputs = launchContext.sceneScriptVectorMediaRoute
            .admittedVectorInputs(
                projectedSceneScriptVectorInputs,
                mediaOwnerTargets: launchContext.propertyVectorMediaTargets
            )
        let sceneScriptStringInputs = preliminaryForSceneScript.typedValues(
            for: launchContext.sceneScriptStringProgram.inputTargets,
            valueTypes: launchContext.sceneScriptStringProgram.inputValueTypes
        )
        let sceneScriptInputs = preliminaryForSceneScript.typedValues(
            for: launchContext.sceneScriptScalarProgram.inputTargets,
            valueTypes: launchContext.sceneScriptScalarProgram.inputValueTypes
        )
        let initialization: (failures: [SceneDynamicTarget: SceneScriptScalarRuntimeFailure], effects: [SceneScriptOwnerEffects])
        if sceneScriptLayerSnapshotFailure == nil {
            initialization = launchContext.frameSchema.mediaFrameCoordinator.initialize(
                vectorInputs: sceneScriptVectorInputs, stringInputs: sceneScriptStringInputs,
                scalarInputs: sceneScriptInputs, effectivePropertyValues: launchContext.liveState.effectiveValues,
                frame: sceneScriptFrame, userPropertiesJSON: userPropertiesJSON, audioSpectrum: audioSpectrum)
        } else {
            initialization = ([:], [])
        }
        let sceneScriptProgramFrameState = self.sceneScriptProgramFrameState(
            launchContext
        )
        let cursorResult: SceneScriptCursorFrameResult
        if let failure = sceneScriptLayerSnapshotFailure {
            cursorResult = .init(
                failures: Dictionary(uniqueKeysWithValues:
                    launchContext.sceneScriptCursorProgram.ownerTargets.map {
                        ($0, failure)
                    }
                ),
                materialFunctionMutations: [], animationMutations: [],
                layerMutations: [], inputBatchOverflowed: false
            )
        } else {
            let shortcutDispatch: SceneScriptUserShortcutDispatch = userShortcutDispatch(frameIndex: timing.frameIndex)
            cursorResult = launchContext.sceneScriptCursorProgram.dispatch(
                batch: cursor.batch, frame: sceneScriptFrame,
                userPropertiesJSON: userPropertiesJSON,
                effectivePropertyValues: launchContext.liveState.effectiveValues,
                propertyRevision: launchContext.liveState.revision, audioSpectrum: audioSpectrum,
                userShortcutDispatch: .some(shortcutDispatch),
                initializationFailures: initialization.failures
            )
        }
#if DEBUG
        if cursorResult.inputBatchOverflowed {
            NSLog(
                "MWX SceneScript VM: event=cursor batch=rejected reason=event-budget fallback=previous-current"
            )
        }
        for (target, failure) in cursorResult.failures {
            NSLog(
                "MWX SceneScript VM: target=%@ event=cursor failure=%@ code=%@ fallback=previous-current",
                String(describing: target),
                String(describing: failure),
                failure.code
            )
        }
#endif
        let coordinatedSceneScript: SceneScriptMediaFrameCoordinatorResult
        if let failure = sceneScriptLayerSnapshotFailure {
            coordinatedSceneScript = .init(
                vector: .init(
                    values: [:],
                    failures: Dictionary(uniqueKeysWithValues:
                        launchContext.propertyVectorScriptProgram.bindings.map {
                            ($0.definition.target, failure)
                        }
                    ),
                    materialFunctionMutations: [], animationMutations: [],
                    layerMutations: [], mediaPlaybackCommands: [],
                    videoCommandTargets: []
                ),
                string: .init(
                    values: [:],
                    failures: Dictionary(uniqueKeysWithValues:
                        launchContext.sceneScriptStringProgram.bindings.map {
                            ($0.target, failure)
                        }
                    ),
                    materialFunctionMutations: [], animationMutations: [],
                    layerMutations: []
                ),
                scalar: .init(
                    values: [:],
                    failures: Dictionary(uniqueKeysWithValues:
                        launchContext.sceneScriptScalarProgram.bindings.map {
                            ($0.target, failure)
                        }
                    ),
                    materialFunctionMutations: [], animationMutations: [],
                    layerMutations: []
                )
            )
        } else {
            coordinatedSceneScript = launchContext.frameSchema.mediaFrameCoordinator.evaluate(
                vectorInputs: sceneScriptVectorInputs,
                stringInputs: sceneScriptStringInputs,
                scalarInputs: sceneScriptInputs,
                effectivePropertyValues: launchContext.liveState.effectiveValues,
                frame: sceneScriptFrame,
                userPropertiesJSON: userPropertiesJSON, propertyRevision: launchContext.liveState.revision,
                events: sceneScriptMediaEvents,
                audioSpectrum: audioSpectrum,
                initializationFailures: initialization.failures,
                priorOwnerEffects: cursorResult.ownerEffects
            )
        }
        let sceneScriptVectorResult = coordinatedSceneScript.vector
        let sceneScriptStringResult = coordinatedSceneScript.string
        let sceneScriptResult = coordinatedSceneScript.scalar
#if DEBUG
        for failures in [
            sceneScriptVectorResult.failures,
            sceneScriptStringResult.failures,
            sceneScriptResult.failures,
        ] {
            for (target, failure) in failures {
                NSLog(
                    "MWX SceneScript VM: target=%@ failure=%@ code=%@ fallback=current-frame-lower-priority",
                    String(describing: target),
                    String(describing: failure),
                    failure.code
                )
            }
        }
#endif
        let layerTopology = layerMutationSnapshot
        // Cursor callbacks run before update; preserve that order for writes
        // to the same owner/bone in one frame.
        let ownerEffects = initialization.effects + cursorResult.ownerEffects
            + coordinatedSceneScript.ownerEffects
#if DEBUG
        let layerMutationCount = ownerEffects.reduce(0) { $0 + $1.layerMutations.count }
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow, timing.frameIndex == 0 {
            let effectSummary = ownerEffects.map { effect in
                let dynamicCount = effect.layerMutations.filter(\.isDynamic).count
                return "owner=\(effect.ownerTarget)"
                    + ":layers=\(effect.layerMutations.count)"
                    + ":dynamic=\(dynamicCount)"
            }.joined(separator: ",")
            NSLog(
                "MWX DEBUG SCENE: phase=owner-effects frame=%llu vectorValues=%d vectorFailures=%d vectorLayers=%d vectorOwners=%d cursorOwners=%d totalLayers=%d summary=%@",
                timing.frameIndex,
                sceneScriptVectorResult.values.count,
                sceneScriptVectorResult.failures.count,
                sceneScriptVectorResult.layerMutations.count,
                coordinatedSceneScript.vector.ownerEffects.count,
                cursorResult.ownerEffects.count,
                layerMutationCount,
                effectSummary
            )
        }
        var runtimeValidationFailures: [SceneScriptOwnerEffectsRuntimeFailure] = []
#endif
        // A later callback can fail after this owner has already produced
        // cursor effects. Reject the whole owner result before admission.
        // A pure visible return has no side-effect bundle. Seed its rejection
        // here so its value, any earlier cursor writes and storage readers
        // share the same fixed-point owner decision as an explicit setter.
        var executionFailedOwners = Set(cursorResult.failures.keys)
        executionFailedOwners.formUnion(sceneScriptVectorResult.failures.keys)
        executionFailedOwners.formUnion(sceneScriptStringResult.failures.keys)
        executionFailedOwners.formUnion(sceneScriptResult.failures.keys)
        for values in [sceneScriptVectorResult.values, sceneScriptStringResult.values, sceneScriptResult.values] {
            for (target, value) in values {
                guard case let .layer(layerID, .visibility) = target, case .bool(true) = value,
                      !visibilityResourcesPrepared(layerID) else { continue }
                executionFailedOwners.insert(target)
            }
        }
        // Authored transforms and visibility consume the admitted callback order
        // before the one frame hierarchy is resolved for every surface.
        func frameScriptValues(_ admitted: [SceneScriptOwnerEffects],
                               layerPlan: SceneScriptLayerMutationPlan,
                               excluding rejected: Set<SceneDynamicTarget>,
                               timelineValues: [SceneDynamicTarget: SceneDynamicValue])
            -> [SceneDynamicTarget: SceneDynamicValue] {
            var values: [SceneDynamicTarget: SceneDynamicValue] = [:]
            let layerMutations = admitted.lazy.filter { !rejected.contains($0.ownerTarget) }.flatMap(\.layerMutations)
            for mutation in layerMutations
                where !mutation.isDynamic && mutation.kind == .upsert {
                if mutation.fields.contains(.origin) {
                    let target = SceneScriptDynamicLayerRuntime.authoredTransformTarget(
                        layerID: mutation.layerID, field: .origin,
                        cameraOriginInputLayerID: launchContext.renderDescriptor.camera.default2DOriginInputLayerID)
                    values[target] = layerPlan.authoredLayerValues[target]
                }
                if mutation.fields.contains(.scale) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .scale)
                    values[target] = layerPlan.authoredLayerValues[target]
                }
                if mutation.fields.contains(.angles) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .angles)
                    values[target] = layerPlan.authoredLayerValues[target]
                }
                if mutation.fields.contains(.visibility) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .visibility)
                    values[target] = layerPlan.authoredLayerValues[target]
                }
                if mutation.fields.contains(.imageAlignment) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .imageAlignment)
                    values[target] = layerPlan.authoredLayerValues[target]
                }
                if !mutation.fields.intersection(.particleInstance).isEmpty {
                    let fields: [(SceneScriptLayerMutation.Fields, SceneDynamicParticleField)] = [
                        (.particleAlpha, .alpha), (.particleRate, .rate),
                        (.particleCount, .count), (.particleSize, .size),
                    ]
                    for (field, targetField) in fields where mutation.fields.contains(field) {
                        let target = SceneDynamicTarget.particle(layerID: mutation.layerID, field: targetField)
                        values[target] = layerPlan.authoredLayerValues[target]
                    }
                }
            }
            for (target, value) in sceneScriptStringResult.values where !rejected.contains(target) {
                values[target] = value
            }
            let scalars = sceneScriptResult.valuesForAdmission(timelineValues: timelineValues, excluding: rejected)
            if values.isEmpty {
                values = scalars
            } else {
                values.merge(scalars) { _, current in current }
            }
            let vectors = sceneScriptVectorResult.valuesForAdmission(timelineValues: timelineValues, excluding: rejected)
            guard !values.isEmpty else { return vectors }
            for (target, value) in vectors {
                if sceneScriptVectorResult.timelineInputTargets.contains(target),
                   case let .layer(_, field) = target,
                   (field == .origin || field == .scale || field == .angles), values[target] != nil { continue }
                values[target] = value
            }
            return values
        }
        var settledTimelineValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
        func timelineProjection(_ admitted: [SceneScriptOwnerEffects],
                             excluding rejected: Set<SceneDynamicTarget>)
            -> Result<[SceneDynamicTarget: SceneDynamicValue], SceneTimelinePlaybackFailure> {
            let eligible = admitted.filter { !rejected.contains($0.ownerTarget) }
            return launchContext.timelinePlaybackRuntime.preview(
                SceneScriptAnimationHandleBridge.orderedMutations(in: eligible), sceneTime: timing.sceneTime
            ).map { timeline in
                settledTimelineValues = timeline
                return timeline
            }
        }
        func rejectTimelineProjection(_ failure: SceneTimelinePlaybackFailure,
                                      from admitted: [SceneScriptOwnerEffects]) -> Set<SceneDynamicTarget> {
            let failed = admitted.filter { owner in
                guard !owner.animationMutations.isEmpty else { return false }
                if case let .unknownTarget(target) = failure {
                    return owner.animationMutations.contains { $0.target == target }
                }
                return true
            }
#if DEBUG
            runtimeValidationFailures += failed.map { .init(ownerTarget: $0.ownerTarget,
                subsystem: .animation, commandCount: $0.animationMutations.count,
                reason: String(describing: failure)) }
#endif
            return Set(failed.map(\.ownerTarget))
        }
        let fixedPoint = launchContext.sceneScriptDynamicLayerRuntime
            .preflightOwnerEffectsToFixedPoint(
                ownerEffects, excludingOwners: executionFailedOwners,
                particleObservations: particleObservations,
                validateParticleTransitions: { transitions in
                    transitions.isEmpty || (!self.surfaces.isEmpty
                        && self.surfaces.count == self.preparedSurfaceIDs.count
                        && self.surfaces.keys.allSatisfy(self.preparedSurfaceIDs.contains)
                        && self.surfaces.values.allSatisfy {
                            $0.scriptGeneration == launchContext.propertyVectorScriptProgram.generation
                                && $0.particlePlayback?.validatePlaybackTransitions(transitions) == true
                        })
                },
                rejectingParticleTransitions: { plan, admitted, rejected in
                    let transitions = plan.particleTransitions
                    guard transitions.contains(where: { $0.action == .emit }) else { return [] }
                    guard let particleEmission else {
                        return Set(admitted.filter { !$0.particlePlaybackCommands.isEmpty }.map(\.ownerTarget))
                    }
                    let timeline: [SceneDynamicTarget: SceneDynamicValue]
                    switch timelineProjection(admitted, excluding: rejected) {
                    case let .success(projected): timeline = projected
                    case let .failure(failure):
                        return rejectTimelineProjection(failure, from: admitted)
                    }
                    let resolution = SceneDynamicSnapshotResolver().resolve(
                        frameIndex: timing.frameIndex, generation: 0, index: definitionIndex,
                        base: preliminarySceneScriptResolution, timelineValues: timeline,
                        sceneScriptValues: frameScriptValues(admitted, layerPlan: plan, excluding: rejected, timelineValues: timeline))
                    guard let failed = particleEmission.prepare(transitions, visibility: { instance in
                        self.surfaces[instance.surfaceID]?.particlePlayback?.playbackVisibility(
                            layerID: instance.layerID, dynamicValues: resolution.snapshot)
                    }) else { return [] }
                    return Set(admitted.filter { bundle in
                        bundle.particlePlaybackCommands.contains {
                            $0.callbackEpoch == failed.callbackEpoch && $0.ordinal == failed.ordinal
                        }
                    }.map(\.ownerTarget))
                },
                rejectingDependents: {
                    launchContext.sceneScriptStorageSession?.resolveRejectedOwners($0) ?? $0
                }
            ) { admitted, layerPlan in
                let failures = SceneScriptOwnerEffectsRuntimeValidation
                    .failures(
                        for: admitted,
                        createdVideoConsumers: layerPlan.createdDynamicImageModelPathsByID,
                        timelineRuntime: launchContext.timelinePlaybackRuntime,
                        textureAnimationRuntime:
                            launchContext.textureAnimationPlaybackRuntime,
                        videoRegistry: videoTextureSourceRegistry,
                        soundRegistry: soundPlaybackRegistry,
                        timing: timing,
                        puppetAnimationRuntime: launchContext.puppetAnimationPlaybackRuntime
                    )
#if DEBUG
                runtimeValidationFailures.append(contentsOf: failures)
#endif
                let unpreparedParticleOwners = admitted.compactMap {
                    owner -> SceneDynamicTarget? in
                    guard owner.layerMutations.contains(where: { mutation in
                        guard !mutation.isDynamic, mutation.kind == .upsert else { return false }
                        if !mutation.fields.intersection(.particleInstance).isEmpty,
                           particleLayerIDs.contains(mutation.layerID),
                           !particleInstanceLayerIDs.contains(mutation.layerID) { return true }
                        return mutation.fields.contains(.visibility) && mutation.visible
                            && !visibilityResourcesPrepared(mutation.layerID)
                    }) else { return nil }
                    return owner.ownerTarget
                }
                let rejected = Set(failures.map(\.ownerTarget)).union(unpreparedParticleOwners)
                switch timelineProjection(admitted, excluding: rejected) {
                case .success: break
                case let .failure(failure):
                    return rejected.union(rejectTimelineProjection(failure, from: admitted))
                }
                return rejected
            }
        let admission = fixedPoint.admission
        let admittedOwnerEffects = admission.admittedEffects
        var rejectedOwnerTargets = fixedPoint.externallyRejectedOwners
        rejectedOwnerTargets.formUnion(admission.rejectedOwners.compactMap(
            \.ownerTarget
        ))
#if DEBUG
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow, timing.frameIndex == 0 {
            let admittedLayers = admittedOwnerEffects.reduce(0) {
                $0 + $1.layerMutations.count
            }
            let admittedDynamicLayers = admittedOwnerEffects.reduce(0) {
                $0 + $1.layerMutations.filter(\.isDynamic).count
            }
            NSLog(
                "MWX DEBUG SCENE: phase=owner-effects-admission frame=%llu admittedOwners=%d rejectedOwners=%d externallyRejected=%d admittedLayers=%d admittedDynamic=%d topologyRevision=%llu",
                timing.frameIndex,
                admittedOwnerEffects.count,
                admission.rejectedOwners.count,
                fixedPoint.externallyRejectedOwners.count,
                admittedLayers,
                admittedDynamicLayers,
                launchContext.sceneScriptDynamicLayerRuntime.topologyRevision
            )
        }
        for rejected in admission.rejectedOwners {
            NSLog(
                "MWX SceneScript VM: layerMutations=%d owner=%@ callback=rejected failure=%@ fallback=previous-current",
                layerMutationCount,
                rejected.ownerTarget.map(String.init(describing:))
                    ?? "frame-integrity",
                String(describing: rejected.failure)
            )
        }
        for failure in runtimeValidationFailures {
            NSLog(
                "MWX SceneScript VM: %@=%d owner=%@ callback=rejected failure=%@ fallback=previous-current",
                failure.subsystem.rawValue,
                failure.commandCount,
                String(describing: failure.ownerTarget),
                failure.reason
            )
        }
#endif
        let animationMutations = SceneScriptAnimationHandleBridge.orderedMutations(in: admittedOwnerEffects)
        let puppetBoneMutations = SceneScriptPuppetBoneMutationBridge.orderedMutationsByLayer(in: admittedOwnerEffects)
        let mediaPlaybackCommands = SceneScriptMediaPlaybackCommandBridge.orderedCommands(in: admittedOwnerEffects)
        let textureAnimationCommands = admittedOwnerEffects.flatMap(
            \.textureAnimationCommands
        )
        // The preliminary snapshot already contains authored, user-property,
        // timeline, and stateful SceneScript lanes. Overlay only the current
        // admitted results so surface preparation does not walk every
        // definition a second time on the same frame.
        var admittedScriptValues = frameScriptValues(admittedOwnerEffects, layerPlan: admission.layerPlan,
            excluding: rejectedOwnerTargets, timelineValues: settledTimelineValues)
        admission.layerPlan.overlayCameraValues(into: &admittedScriptValues)
        prepareScriptMips(admission, before: preliminarySceneScriptResolution.snapshot)
        let sharedSurfaceResolution = if settledTimelineValues.isEmpty && admittedScriptValues.isEmpty {
            // This preliminary snapshot was resolved from the same prepared index
            // and frame. No admitted producer changes its values or transform set.
            preliminarySceneScriptResolution
        } else {
            SceneDynamicSnapshotResolver().resolve(
                frameIndex: timing.frameIndex, generation: 0, index: definitionIndex,
                base: preliminarySceneScriptResolution, timelineValues: settledTimelineValues,
                sceneScriptValues: admittedScriptValues,
                candidateDefinitions: admission.layerPlan.authoredDefinitionsByTarget)
        }
        let materialFunctionMutations = admittedOwnerEffects.flatMap(\.materialFunctionMutations)
        let pendingEvaluation = evaluationTransaction.prepare(
            frameIndex: timing.frameIndex, resolution: sharedSurfaceResolution
        )
        let installsEmission = admission.layerPlan.particleTransitions.contains { $0.action == .emit }
        if installsEmission {
            particleEmission?.install()
            let stopped = Set(admission.layerPlan.particleTransitions.filter { $0.action == .stop }.map(\.layerID))
            for (id, surface) in surfaces {
                surface.particlePlayback?.clearStoppedPlaybackCaches(stopped)
#if DEBUG
                surface.logExplicitParticleInstall(admission.layerPlan.particleTransitions,
                    frame: timing.frameIndex, surface: id)
#endif
            }
        }
        let resolvedDynamicValues = pendingEvaluation.resolution.snapshot
#if DEBUG
        let dynamicValues: SceneDynamicSnapshot
        if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
           debugDropDynamicValuesFrameIndex == timing.frameIndex {
            dynamicValues = .empty(
                frameIndex: resolvedDynamicValues.frameIndex,
                generation: resolvedDynamicValues.generation
            )
            if !debugDidDropDynamicValues {
                debugDidDropDynamicValues = true
                NSLog(
                    "MWX DEBUG SCENE: phase=dynamic-snapshot-fault state=dropped frame=%llu generation=%llu resolvedValues=%d",
                    resolvedDynamicValues.frameIndex,
                    resolvedDynamicValues.generation,
                    resolvedDynamicValues.count
                )
            }
        } else {
            dynamicValues = resolvedDynamicValues
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
               debugDidDropDynamicValues,
               !debugDidLogDynamicValuesRecovery,
               let faultFrameIndex = debugDropDynamicValuesFrameIndex,
               timing.frameIndex > faultFrameIndex {
                debugDidLogDynamicValuesRecovery = true
                NSLog(
                    "MWX DEBUG SCENE: phase=dynamic-snapshot-fault state=recovered frame=%llu generation=%llu resolvedValues=%d",
                    resolvedDynamicValues.frameIndex,
                    resolvedDynamicValues.generation,
                    resolvedDynamicValues.count
                )
            }
        }
#else
        let dynamicValues = resolvedDynamicValues
#endif
        pendingProviderUpdate = (
            dynamicValues: dynamicValues,
            dynamicLayers: layerTopology.dynamicLayers,
            destroyedAuthoredLayerIDs: layerTopology.destroyedAuthoredLayerIDs,
            dynamicTextFieldsByLayerID: launchContext.frameSchema.dynamicTextFieldsByLayerID,
            textTopologyRevision: layerTopology.topologyRevision,
            mediaInput: mediaInput
        )
        let animation = launchContext.textureAnimationPlaybackRuntime
        let spriteTimes: [Int: Float]
        if surfaces.count == 1, let surface = surfaces.values.first {
            spriteTimes = animation.playbackTimes(
                layerIDs: surface.metalView.spriteAnimationLayerIDs, sceneTime: timing.sceneTime)
        } else {
            let spriteLayerIDs = surfaces.values.reduce(into: Set<Int>()) {
                $0.formUnion($1.metalView.spriteAnimationLayerIDs)
            }
            spriteTimes = animation.playbackTimes(layerIDs: spriteLayerIDs, sceneTime: timing.sceneTime)
        }
        for (displayID, surface) in surfaces {
#if DEBUG
            logDebugDynamicLayerVisibilityIfChanged(
                descriptor: launchContext.renderDescriptor,
                snapshot: dynamicValues, destroyedAuthoredLayerIDs: layerTopology.destroyedAuthoredLayerIDs
            )
#endif
            surface.particlePlayback?.applyPlaybackTransitions(admission.layerPlan.particleTransitions)
#if DEBUG
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
                for transition in admission.layerPlan.particleTransitions {
                    NSLog("MWX DEBUG SCENE: phase=particle-transition-consumed frame=%llu layer=%d revision=%llu action=%d surface=%u",
                          timing.frameIndex, transition.layerID, transition.revision, transition.action.rawValue, displayID)
                }
            }
#endif
            surface.didSubmitSimulationFrame = false
            surface.updateSimulation(
                timing: timing, renderFrameInterval: renderFrameInterval, dynamicValues: dynamicValues,
                propertyRevision: launchContext.liveState.revision,
                puppetAnimationFrame: puppetAnimationFrame,
                spriteTimes: spriteTimes,
                layerTopology: layerTopology,
                materialFunctionMutations: materialFunctionMutations,
                puppetBoneMutationsByLayer: puppetBoneMutations,
                mediaThumbnail: mediaThumbnailSnapshot,
                mediaInputGeneration: mediaInput.generation,
                audioSpectrum: audioSpectrum,
                performanceTelemetry: performanceTelemetry
            )
        }
        let attempt = renderSurfaces()
        restoreSceneScriptProgramFrameState(
            launchContext, sceneScriptProgramFrameState,
            rejectedOwnerTargets: rejectedOwnerTargets
        )
        commitSimulatedSceneFrame(
            launchContext,
            pendingEvaluation: pendingEvaluation,
            animationMutations: animationMutations,
            mediaPlaybackCommands: mediaPlaybackCommands,
            textureAnimationCommands: textureAnimationCommands,
            puppetAnimationCommands: admittedOwnerEffects.flatMap(\.puppetAnimationCommands),
            scriptFrame: sceneScriptFrame,
            timing: timing,
            layerPlan: admission.layerPlan.retiringConsumedTextSeeds(
                publishedValues: sceneScriptStringResult.values,
                admittedEffects: admittedOwnerEffects, excluding: rejectedOwnerTargets),
            rejectedOwnerTargets: rejectedOwnerTargets
        )
        if let audioSpectrumFrame { SceneAudioSpectrumInbox.shared.commitFrame(audioSpectrumFrame) }
        // This cadence consumed its inputs regardless of GPU availability.
        // A later cadence samples fresh state; it never replays this VM frame.
        return attempt
    }
    /// Refresh the already-consumed cadence only when every current surface
    /// expects this terminal publication. Do not sample a new inbox event.
    @discardableResult
    func refreshPausedMediaPublications(_ publication: SceneMediaThumbnailTextureStore.Snapshot) -> Bool {
        guard !surfaces.isEmpty, Set(surfaces.keys) == preparedSurfaceIDs,
              let frameIndex = surfaces.values.first?.simulationFrame?.timing.frameIndex,
              publication.pendingGeneration == nil,
              surfaces.values.allSatisfy({ surface in
                  guard let frame = surface.simulationFrame else { return false }
                  return frame.timing.frameIndex == frameIndex
                      && frame.mediaInputGeneration == publication.generation
              }) else { return false }
        var changed = false
        for surface in surfaces.values {
            let current = surface.simulationFrame!.mediaThumbnail
            if current.generation != publication.generation || current.pendingGeneration != nil {
                surface.simulationFrame!.mediaThumbnail = publication
                surface.didSubmitSimulationFrame = false
                changed = true
            }
        }
        return changed
    }


}
