import AppKit
import QuartzCore

enum SceneFrameDriverAttempt {
    case rendered
    case busy
    case dropped
    case inactive
    case waitingForTexture
}

// Session owns submission transactions and its startup-only surface cohort.
extension SceneDesktopWallpaperSession {
    struct SurfaceQualityStatus {
        struct Use: Hashable {
            let samples: Int?
            let requestedSamples: Int?
            let didFailPreparation: Bool
            let shadow: SceneShadowUse?
            let shadowTier: SceneShadowQuality?
            let volume: SceneVolumeUse?
            var textures: SceneTextureUseSample?
            let postProcessing: ScenePostProcessingUse?
            let reflection: SceneReflectionUse?
            let localSamples: Int?
        }

        struct Observation {
            let use: Use
            fileprivate let revision: UInt64
        }

        private(set) var completed: Use?
        // A completed hide can clear the visible sample without restarting warmup.
        private(set) var witnessedOrdinaryTexture = false
        private(set) var witnessedReducedTexture = false
        private var inFlight: [Use: Int] = [:]
        private var latestSubmission: UInt64 = 0
        private var latestCompletion: UInt64 = 0

        mutating func observe(
            _ samples: Int?, didFailPreparation: Bool = false, shadow: SceneShadowUse? = nil,
            shadowTier: SceneShadowQuality? = nil, volume: SceneVolumeUse? = nil, textures: SceneTextureUseSample? = nil,
            postProcessing: ScenePostProcessingUse? = nil, reflection: SceneReflectionUse? = nil,
            localSamples: Int? = nil, requestedSamples: Int? = nil
        ) -> Observation? {
            guard samples != nil || shadow != nil || volume != nil || textures != nil
                    || postProcessing != nil || reflection != nil else { return nil }
            let use = Use(samples: samples, requestedSamples: requestedSamples, didFailPreparation: samples == 1 && didFailPreparation,
                          shadow: shadow, shadowTier: shadowTier, volume: volume, textures: textures, postProcessing: postProcessing,
                          reflection: reflection, localSamples: localSamples)
            var comparison = use
            comparison.textures = textures ?? completed?.textures
            if comparison == completed, inFlight.isEmpty || (inFlight.count == 1 && inFlight[use] != nil) { return nil }
            inFlight[use, default: 0] += 1
            latestSubmission &+= 1
            return .init(use: use, revision: latestSubmission)
        }

        mutating func complete(_ observation: Observation, succeeded: Bool) -> Bool {
            let count = inFlight[observation.use, default: 0] - 1
            inFlight[observation.use] = count > 0 ? count : nil
            guard succeeded, observation.revision > latestCompletion else { return false }
            latestCompletion = observation.revision
            var use = observation.use
            if let textures = use.textures {
                if textures.revision != completed?.textures?.revision {
                    witnessedOrdinaryTexture = false
                    witnessedReducedTexture = false
                }
                witnessedOrdinaryTexture = witnessedOrdinaryTexture
                    || textures.bindings.reduced != nil || textures.bindings.retained != nil
                witnessedReducedTexture = witnessedReducedTexture || textures.bindings.reduced != nil
            }
            use.textures = use.textures ?? completed?.textures
            guard completed != use else { return false }
            completed = use
            return true
        }
    }

    var rasterDisplayStatuses: [SceneRasterDisplayStatus] {
        let deviceSamples = launchContext?.rasterSamples.device
        return surfaces.sorted { $0.key < $1.key }.map { displayID, surface in
            let use = surface.qualityStatus.completed
            let fallback: SceneRasterDisplayStatus.Fallback?
            if let use, let samples = use.samples, let requested = use.requestedSamples,
               max(samples, use.localSamples ?? 1) < requested {
                if let deviceSamples, deviceSamples < requested { fallback = .deviceUnsupported }
                else if use.didFailPreparation { fallback = .preparationFailed }
                else { fallback = .compatiblePathUnavailable }
            } else {
                fallback = nil
            }
            return .init(displayID: displayID, samples: use?.samples, fallback: fallback,
                         shadow: use?.shadow, volume: use?.volume, textures: use?.textures?.bindings,
                         postProcessing: use?.postProcessing, reflection: use?.reflection,
                         localSamples: use?.localSamples, shadowTier: use?.shadowTier, requestedSamples: use?.requestedSamples)
        }
    }

    func renderSurfaces() -> SceneFrameDriverAttempt {
        if waitingForScriptMip {
            hasHeldScriptMipFrame = true
            return .waitingForTexture
        }
        let attempt = awaitsInitialPresentation ? initialPresentationCohort.beginAttempt(
            members: Set(surfaces.keys) == preparedSurfaceIDs
                ? surfaces.mapValues { ObjectIdentifier($0) } : [:]
        ) : nil
        var qualifiedSubmitted: [UInt32: ObjectIdentifier] = [:]
#if DEBUG
        var pendingVideoLayerIDs: Set<Int> = []
#endif
        var frameOutcomes: [SceneMetalRenderer.FrameOutcome] = []
        frameOutcomes.reserveCapacity(surfaces.count)
        let dynamicTextSnapshot = dynamicTextTextures?.snapshot()
#if DEBUG
        let performanceTelemetry = SceneDesktopWallpaperHost.usesDebugEvidenceWindow
            ? SceneFramePerformanceTelemetry.debugEvidence
            : SceneFramePerformanceTelemetry.productEvidence(sessionID: lifecycleID)
#else
        let performanceTelemetry: SceneFramePerformanceTelemetry? = SceneFramePerformanceTelemetry.debugEvidence
#endif
        let authoredBloom = launchContext?.runtimeInput.renderDescriptor.camera.bloom ?? .disabled
        let outputBloom = scenePostProcessing.appliesBloom ? authoredBloom : authoredBloom.suppressed
        let shadowTier = sceneShadowQuality
        let rasterSamples = requestedRasterSamples
        let volumeLighting = sceneVolumeLighting
        let frozenUserValues = sceneClock.isPaused ? launchContext?.liveState.userValues : nil
        for (displayID, surface) in surfaces {
            if sceneClock.isPaused && surface.didSubmitSimulationFrame && !awaitsInitialPresentation { continue }
            if surface.waitsForQualityQueue {
                frameOutcomes.append(.deferred(reasonCode: "previous-quality-attachments"))
                continue
            }
#if DEBUG
            let simulationFrameIndex = surface.simulationFrame?.timing.frameIndex ?? 0
            let mainFrameStart = ProcessInfo.processInfo.systemUptime
#endif
            let textureRevision = surface.metalView.ordinaryTextureRevision
            let propertyRevision = surface.simulationFrame?.propertyRevision
            let confirmedTextures = surface.qualityStatus.completed?.textures
            let needsFirstBinding = !surface.qualityStatus.witnessedOrdinaryTexture
                && (surface.metalView.hasPreparedOrdinaryTexture || surface.particlePlayback?.hasPreparedOrdinaryColor == true)
            let needsFirstReducedBinding = !surface.qualityStatus.witnessedReducedTexture
                && (surface.metalView.hasPreparedSmallerTexture || surface.particlePlayback?.hasPreparedReducedColor == true)
            let observesTextures = onDisplayQualityChanged != nil
                && (confirmedTextures?.revision != textureRevision || confirmedTextures?.propertyRevision != propertyRevision
                    || needsFirstBinding || needsFirstReducedBinding)
            let bloom = surface.simulationFrame.map {
                outputBloom.resolving($0.context.dynamicValues, frozenUserValues: frozenUserValues)
            } ?? outputBloom
            let frameOutcome = surface.metalView.renderFrame(
                simulationFrame: surface.simulationFrame, bloom: bloom,
                shadowTier: shadowTier, volumeLighting: volumeLighting, usesPreparedMSAA: rasterSamples > 1,
                sceneReflectionEnabled: sceneReflectionEnabled,
                onReflectionSnapshotPublished: surface.onReflectionSnapshotPublished,
                dynamicTextSnapshot: dynamicTextSnapshot,
                collectsInitialVideoReadiness: true,
                textureUseRevision: observesTextures ? textureRevision : nil,
                performanceTelemetry: performanceTelemetry
            )
#if DEBUG
            if case let .prepared(candidate) = frameOutcome {
                if let readiness = candidate.initialVideoPresentation {
                    pendingVideoLayerIDs.formUnion(readiness.pendingLayerIDs)
                }
            }
#endif
            frameOutcomes.append(frameOutcome)
#if DEBUG
            if case let .prepared(candidate) = frameOutcome {
                candidate.observeGPUStageSurface(frameIndex: simulationFrameIndex, surfaceID: displayID)
                candidate.observeCompositionSurface(displayID: displayID, identity: ObjectIdentifier(surface))
            }
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
               simulationFrameIndex <= 2,
               case let .prepared(candidate) = frameOutcome {
                candidate.observeCompletion(frameIndex: simulationFrameIndex, surfaceID: displayID)
            }
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
               debugRejectPreparedFrameOnce == simulationFrameIndex,
               frameOutcomes.count == surfaces.count {
                debugRejectPreparedFrameOnce = nil
                if case let .prepared(candidate) = frameOutcome { candidate.cancel() }
                frameOutcomes[frameOutcomes.count - 1] = .dropped(
                    reasonCode: "debug-evidence-prepared-surface-rejected"
                )
                NSLog("MWX DEBUG SCENE: phase=surface-submission state=rejected frame=%llu surface=%u totalSurfaces=%d", simulationFrameIndex, displayID, surfaces.count)
            }
            performanceTelemetry?.recordMainFrame(duration: ProcessInfo.processInfo.systemUptime - mainFrameStart)
#endif
            let outcomeIndex = frameOutcomes.count - 1
            var presentsFrame = true
            var hasPendingVideo = false
            var awaitsRunningReflectionSnapshot = false
            var readySources: Set<UUID> = []
            if case let .prepared(candidate) = frameOutcomes[outcomeIndex], candidate.isReady {
                awaitsRunningReflectionSnapshot = surface.onReflectionSnapshotPublished != nil && !sceneClock.isPaused
                    && candidate.renderUse?.reflection == .waitingForHistory
                readySources = videoTextureSourceRegistry?.sourceIncarnations(
                    for: candidate.initialVideoPresentation?.readyLayerIDs ?? [],
                    deviceRegistryID: surface.metalView.metalDevice.registryID
                ) ?? []
                let pendingLayerIDs = candidate.initialVideoPresentation?.pendingSurfaceLayerIDs ?? []
                hasPendingVideo = !pendingLayerIDs.isEmpty
                let pendingSources = videoTextureSourceRegistry?.sourceIncarnations(
                    for: pendingLayerIDs,
                    deviceRegistryID: surface.metalView.metalDevice.registryID
                ) ?? []
#if DEBUG
                let previousDeadline = surface.videoSwitchDeadline
#endif
                let hostTime = CACurrentMediaTime()
                presentsFrame = candidate.shouldPresentVideoFrame(
                    readySources: readySources, pendingSources: pendingSources,
                    lastSubmittedPresentationSources: surface.lastSubmittedPresentationSources,
                    switchDeadline: &surface.videoSwitchDeadline, hostTime: hostTime
                )
#if DEBUG
                if SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
                   !presentsFrame || previousDeadline != nil {
                    NSLog("MWX DEBUG SCENE: phase=video-switch-presentation frame=%llu surface=%u present=%@ ready=%d pending=%d hostTime=%.6f deadline=%.6f",
                        simulationFrameIndex, displayID, presentsFrame ? "true" : "false",
                        readySources.count, pendingSources.count, hostTime, surface.videoSwitchDeadline ?? 0)
                }
#endif
                observeSurfaceCompletion(
                    candidate, surface: surface, displayID: displayID, attempt: attempt, presentsFrame: presentsFrame,
                    shadowTier: shadowTier, requestedSamples: rasterSamples
                )
            }
            let submitted = SceneMetalRenderer.submitPreparedFrame(
                frameOutcomes[outcomeIndex], present: presentsFrame
            )
            frameOutcomes[outcomeIndex] = submitted
            if submitted.isSubmitted {
                if case let .prepared(candidate) = frameOutcome,
                   candidate.initialVideoPresentation?.isComplete == true {
                    qualifiedSubmitted[displayID] = ObjectIdentifier(surface)
                }
                if presentsFrame {
                    surface.lastSubmittedPresentationSources = readySources
                    surface.videoSwitchDeadline = nil
                }
                // Pending video needs paused retries even after presentation times out.
                surface.didSubmitSimulationFrame = presentsFrame && !hasPendingVideo
                    && !awaitsRunningReflectionSnapshot
                surface.metalView.commitPreparedMaterialAssetFrame()
                surface.metalView.commitPreparedFrameTexturePublication()
                surface.metalView.commitPreparedDynamicTextFrame()
            } else {
                if frameOutcome.isPrepared { surface.pendingPausedFrame = nil }
                if !submitted.isDeferred, let deadline = surface.videoSwitchDeadline {
                    surface.videoSwitchDeadline = min(deadline, CACurrentMediaTime())
                }
                surface.metalView.discardPreparedMaterialAssetFrame()
                surface.metalView.discardPreparedFrameTexturePublication()
                surface.metalView.discardPreparedDynamicTextFrame()
            }
        }
        // The shared provider version is resolved once. A failed surface may
        // not roll back a source already referenced by another submitted GPU.
        if frameOutcomes.contains(where: \.isSubmitted) {
            videoTextureSourceRegistry?.commitPreparedFrame()
            if let pendingProviderUpdate {
                self.pendingProviderUpdate = nil
                dynamicTextTextures?.update(
                    from: pendingProviderUpdate.dynamicValues,
                    dynamicLayers: pendingProviderUpdate.dynamicLayers,
                    destroyedAuthoredLayerIDs: pendingProviderUpdate.destroyedAuthoredLayerIDs,
                    dynamicTextFieldsByLayerID: pendingProviderUpdate.dynamicTextFieldsByLayerID,
                    topologyRevision: pendingProviderUpdate.textTopologyRevision
                )
                mediaThumbnailTextures?.update(from: pendingProviderUpdate.mediaInput)
            }
        } else {
            videoTextureSourceRegistry?.discardPreparedFrame()
        }
        if let attempt {
            initialPresentationCohort.finishAttempt(token: attempt, qualifiedSubmitted: qualifiedSubmitted)
#if DEBUG
            if SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
                NSLog("MWX DEBUG SCENE: phase=initial-video-presentation attempt=%llu frame=%llu surfaces=%d qualified=%d held=%@ pending=%@",
                    attempt.rawValue, surfaces.values.first?.simulationFrame?.timing.frameIndex ?? 0,
                    surfaces.count, qualifiedSubmitted.count, initialPresentationCohort.isHeld ? "true" : "false",
                    pendingVideoLayerIDs.sorted().prefix(8).map(String.init).joined(separator: ","))
            }
#endif
            deliverInitialPresentationCohort(initialPresentationCohort.takeCompletedCohort())
        }
        if sceneClock.isPaused && !surfaces.values.allSatisfy(\.didSubmitSimulationFrame) {
            return frameOutcomes.contains(where: \.isDeferred) ? .busy : .dropped
        }
        let submitted = frameOutcomes.contains(where: \.isSubmitted)
        if hasHeldScriptMipFrame, !submitted || awaitsInitialPresentation,
           frameOutcomes.contains(where: \.isDeferred) { return .busy }
        return submitted ? .rendered : .dropped
    }
    var awaitsInitialPresentation: Bool { !isVisible && onFirstFrameCompletion != nil }

    private func observeSurfaceCompletion(
        _ candidate: SceneMetalRenderer.PreparedFrame,
        surface: Surface, displayID: CGDirectDisplayID,
        attempt: SceneInitialPresentationCohort.AttemptToken?, presentsFrame: Bool, shadowTier: SceneShadowQuality,
        requestedSamples: Int
    ) {
        let bloomRetirement = presentsFrame && candidate.renderUse?.postProcessing?.bloom == .disabled
            ? surface.metalView.renderer.bloomPostProcess?.pendingStandardTargetRetirement : nil
        let qualityAttempt = onDisplayQualityChanged != nil && presentsFrame
            ? candidate.renderUse.flatMap { use in
                var textures = use.textures
                textures?.propertyRevision = surface.simulationFrame?.propertyRevision
                return surface.qualityStatus.observe(use.rasterSampleCount,
                    didFailPreparation: use.didFailMultisamplePreparation,
                    shadow: use.shadow.map { shadowTier == .disabled ? .disabled : $0 },
                    shadowTier: use.shadow.map { _ in shadowTier },
                    volume: use.volume, textures: textures,
                    postProcessing: use.postProcessing, reflection: use.reflection,
                    localSamples: use.terminalRasterSampleCount, requestedSamples: use.rasterSampleCount.map { _ in requestedSamples })
            }
            : nil
        guard awaitsInitialPresentation || sceneClock.isPaused
            || surface.videoSwitchDeadline != nil || qualityAttempt != nil || bloomRetirement != nil else { return }
        if sceneClock.isPaused { surface.pendingPausedFrame = candidate }
        candidate.whenCompleted { [weak self, weak surface, weak candidate] succeeded in
            DispatchQueue.main.async {
                guard let self, let surface, self.surfaces[displayID] === surface else { return }
                if succeeded, let bloomRetirement {
                    surface.metalView.renderer.bloomPostProcess?.completeStandardTargetRetirement(bloomRetirement)
                }
                if let qualityAttempt, surface.qualityStatus.complete(qualityAttempt, succeeded: succeeded) {
                    self.onDisplayQualityChanged?()
                }
                if !succeeded, let deadline = surface.videoSwitchDeadline {
                    surface.videoSwitchDeadline = min(deadline, CACurrentMediaTime())
                }
                if self.awaitsInitialPresentation {
                    if !succeeded {
                        // A live candidate's old/pending attempt may still fail.
                        // Success tokens must never suppress that GPU failure.
                        self.onFirstFrameCompletion?(displayID, false)
                    } else if let attempt {
                        self.deliverInitialPresentationCohort(self.initialPresentationCohort.complete(
                            token: attempt, surface: displayID, identity: ObjectIdentifier(surface)
                        ))
                    }
                }
                guard self.surfaces[displayID] === surface,
                      let candidate, surface.pendingPausedFrame === candidate else { return }
                surface.pendingPausedFrame = nil
                guard self.sceneClock.isPaused, !succeeded else { return }
                surface.didSubmitSimulationFrame = false
                self.scheduleFrameDriver(after: .dropped, scheduledDeadline: CACurrentMediaTime())
            }
        }
    }

    private func deliverInitialPresentationCohort(_ screens: [CGDirectDisplayID]?) {
        guard let screens else { return }
        for screen in screens {
            guard awaitsInitialPresentation, initialPresentationCohort.isHeld else { return }
            onFirstFrameCompletion?(screen, true)
        }
    }
}
