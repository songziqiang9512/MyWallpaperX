import AppKit
import Foundation

extension SceneDesktopWallpaperHost {
#if DEBUG
    /// The evidence runner awaits the same request/first-frame transaction as
    /// the daemon. There is no synchronous activation bypass.
    func launch(
        rootURL: URL,
        source: ScenePlaybackSource? = nil,
        propertyOverrides: [String: SceneUserPropertyValue] = [:],
        userPropertyTextureURLs: [String: URL] = [:],
        requiredUserTextureKeys: Set<String> = [],
        logURL: URL? = nil,
        recordID: String? = nil
    ) async throws -> SceneRuntimeModel {
        try await withCheckedThrowingContinuation { continuation in
            requestLaunch(rootURL: rootURL, source: source, propertyOverrides: propertyOverrides,
                userPropertyTextureURLs: userPropertyTextureURLs,
                requiredUserTextureKeys: requiredUserTextureKeys, logURL: logURL,
                recordID: recordID) { continuation.resume(with: $0) }
        }
    }
#endif

    func beginCandidate(
        _ context: SceneDesktopWallpaperLaunchContext,
        sceneRenderQuality: SceneRenderQuality,
        preparedSurfaces: [SceneDesktopWallpaperSession.PreparedSurface],
        userPropertyTextureLoad: SceneUserPropertyTextureLoadResult,
        firstPresentation: SceneFirstFramePresentationRegistration,
        completion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        let allowsSceneReflection = sceneRenderQuality.reflections == .enabled
        let inPlaceReflectionSupport: SceneReflectionInPlaceSupport = allowsSceneReflection
            && !context.runtimeInput.renderDescriptor.keepsSceneColorHistory ? .prepared : .none
        let session = SceneDesktopWallpaperSession(textureDecodeCacheBudget: textureDecodeCacheBudget,
            surfacePreparationQueue: launchPreparationQueue, scenePostProcessing: sceneRenderQuality.postProcessing,
            sceneShadowQuality: sceneRenderQuality.shadows,
            preparedVolumeLighting: sceneRenderQuality.volumeLighting,
            allowsSceneReflection: allowsSceneReflection,
            inPlaceReflectionSupport: inPlaceReflectionSupport)
        session.launchRequestID = firstPresentation.requestID
        session.presentation = pendingPresentation
        configure(session)
        candidateSession = session
        candidateCompletion = completion
#if DEBUG
        NSLog("MWX Scene: phase=session-candidate session=%@ postProcessing=%@ shadowQuality=%@ pointVolumeQuality=%@ reflectionQuality=%@ textureQuality=%@ antiAliasing=%@",
              session.lifecycleID.uuidString, sceneRenderQuality.postProcessing.rawValue,
              sceneRenderQuality.shadows.rawValue, sceneRenderQuality.volumeLighting.rawValue,
              sceneRenderQuality.reflections.rawValue, sceneRenderQuality.textures.rawValue,
              sceneRenderQuality.antiAliasing.rawValue)
#endif
        var pendingScreens: Set<CGDirectDisplayID> = []
        var didPrepare = false
        session.onFirstFrameCompletion = { [weak self, weak session] screen, succeeded in
            guard let self, let session, self.candidateSession === session else { return }
#if DEBUG
            NSLog("MWX Scene: phase=session-first-frame session=%@ surface=%u gpu=%@",
                session.lifecycleID.uuidString, screen, succeeded ? "completed" : "failed")
#endif
            guard succeeded else {
                self.finishCandidate(.failure(SceneDesktopWallpaperHostLaunchError.firstFrameFailed))
                return
            }
#if DEBUG
            if Self.usesDebugEvidenceWindow,
               ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_REJECT_CANDIDATE_GENERATION"] == String(self.nextLaunchRequestGeneration) {
                NSLog("MWX DEBUG SCENE: phase=candidate-rejected-after-gpu session=%@", session.lifecycleID.uuidString)
                self.finishCandidate(.failure(SceneDesktopWallpaperHostLaunchError.firstFrameFailed))
                return
            }
#endif
            guard !didPrepare else { return }
            pendingScreens.remove(screen)
            guard pendingScreens.isEmpty else { return }
            didPrepare = true
            let promote = { [weak self, weak session] in
                guard let self, let session, self.candidateSession === session else { return }
                let previous = self.activeSession
                if self.candidatePreparedHandler != nil {
                    previous?.soundPlaybackRegistry?.setMuted(true)
                    self.unconfirmedPromotion = (firstPresentation.requestID, previous)
                } else {
                    previous?.launchContext?.sceneScriptStorageSession?.retirePersistence()
                    context.sceneScriptStorageSession?.activatePersistence(
                        replacing: previous?.launchContext?.sceneScriptStorageSession)
                }
                self.activeSession = session
                session.promote(firstPresentation: firstPresentation)
                if self.candidatePreparedHandler != nil { previous?.suspendPresentationForHandoff() }
#if DEBUG
                NSLog("MWX Scene: phase=session-activated session=%@ previous=%@ surfaces=%d inPlaceVolumeSupport=%@",
                    session.lifecycleID.uuidString, previous?.lifecycleID.uuidString ?? "none", session.surfaces.count,
                    session.inPlaceVolumeSupport.rawValue)
#endif
                if self.candidatePreparedHandler == nil {
                    session.presentation = self.pendingPresentation
                    if let previous { self.retire(previous) }
                }
                self.finishCandidate(.success(()))
            }
            if let handler = self.candidatePreparedHandler {
                self.candidatePromotion = (firstPresentation.requestID, promote)
                handler(firstPresentation.requestID, .init(quality: sceneRenderQuality,
                    inPlaceReflectionSupport: session.inPlaceReflectionSupport,
                    inPlacePostProcessingSupport: session.inPlacePostProcessingSupport,
                    inPlaceVolumeSupport: session.inPlaceVolumeSupport,
                    hasNoPotentialShadowMaps: session.hasNoPotentialShadowMaps,
                    inPlaceShadowSupport: session.inPlaceShadowSupport,
                    hasNoTierSensitiveTextures: context.hasNoTierSensitiveTextures,
                    canSwitchPreparedMSAA: session.canSwitchPreparedMSAA))
            } else { promote() }
        }
        do {
            try session.activate(context, preparedSurfaces: preparedSurfaces,
                                 userPropertyTextureLoad: userPropertyTextureLoad)
        } catch {
            discardCandidate()
            throw error
        }
        pendingScreens = Set(session.surfaces.keys)
        session.applySceneRenderQuality(self.sceneRenderQuality)
        let deadline = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, self.candidateSession === session else { return }
            self.finishCandidate(.failure(SceneDesktopWallpaperHostLaunchError.firstFrameTimeout))
        }
        candidateDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
    }

    private func finishCandidate(_ result: Result<Void, Error>) {
        let completion = candidateCompletion
        candidateCompletion = nil
        if case .success = result {
            candidateDeadline?.cancel()
            candidateDeadline = nil
            candidateSession?.onFirstFrameCompletion = nil
            candidateSession = nil
            reconcileAudioDemand()
        } else {
            discardCandidate()
        }
        completion?(result)
    }

    func discardCandidate() {
        candidatePromotion = nil
        candidateDeadline?.cancel()
        candidateDeadline = nil
        candidateCompletion = nil
        if let session = candidateSession {
            candidateSession = nil
            session.onFirstFrameCompletion = nil
            retire(session)
        }
        reconcileAudioDemand()
    }

    func retire(_ session: SceneDesktopWallpaperSession) {
        let identity = ObjectIdentifier(session)
        retiringSessions[identity] = session
#if DEBUG
        NSLog("MWX Scene: phase=session-retiring session=%@", session.lifecycleID.uuidString)
#endif
        session.stopAndDrainGPU { [weak self] succeeded in
            if succeeded { self?.retiringSessions.removeValue(forKey: identity) }
            if let requestID = session.launchRequestID {
                self?.requestResourcesReleasedHandler?(requestID, succeeded)
            }
            if !succeeded {
#if DEBUG
            NSLog("MWX Scene: retired session GPU drain failed")
#endif
 }
        }
    }

    func commitCandidate(requestID: UUID) {
        guard let promotion = candidatePromotion, promotion.requestID == requestID else { return }
        candidatePromotion = nil
        promotion.promote()
        guard unconfirmedPromotion?.requestID == requestID else { return }
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.presentationDeadline != nil,
                  self.unconfirmedPromotion?.requestID == requestID else { return }
            let recordID = self.activeSession?.activeRecordID
            self.rollbackUnconfirmedPromotion()
            self.publishLaunchState(.init(requestID: requestID, recordID: recordID,
                phase: .failed, message: String(localized: "The first Scene frame couldn’t be shown; the previous wallpaper was restored.")))
        }
        presentationDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
    }

    /// Physical presentation stops the local watchdog. The parent's finalize
    /// still owns retirement, so a stalled parent cannot cause a false timeout.
    func noteCandidatePresentation(requestID: UUID) {
        guard unconfirmedPromotion?.requestID == requestID else { return }
        presentationDeadline?.cancel()
        presentationDeadline = nil
    }

    func finalizeCandidate(requestID: UUID) {
        guard let promotion = unconfirmedPromotion, promotion.requestID == requestID else { return }
        presentationDeadline?.cancel()
        presentationDeadline = nil
        unconfirmedPromotion = nil
        // A drawable resize would invalidate the candidate's first-frame proof.
        activeSession?.fitsCanvas = fitsCanvas
        activeSession?.presentation = pendingPresentation
        promotion.previous?.launchContext?.sceneScriptStorageSession?.retirePersistence()
        activeSession?.launchContext?.sceneScriptStorageSession?.activatePersistence(
            replacing: promotion.previous?.launchContext?.sceneScriptStorageSession)
        if let previous = promotion.previous { retire(previous) }
    }

    func resetScriptStorage(recordID: String) throws -> Bool {
        let owner = [activeSession, unconfirmedPromotion?.previous].compactMap { $0 }
            .first { $0.activeRecordID == recordID }?.launchContext?.sceneScriptStorageSession
        return try SceneScriptLocalStorageSession.reset(recordID: recordID, owner: owner)
    }

    func retireOutput(requestID: UUID) -> Bool {
        if let previous = unconfirmedPromotion?.previous, previous.launchRequestID == requestID {
            unconfirmedPromotion?.previous = nil
            retire(previous)
        } else if let activeSession, activeSession.launchRequestID == requestID {
            self.activeSession = nil
            retire(activeSession)
        }
        reconcileAudioDemand()
        return activeSession?.launchRequestID != requestID
            && unconfirmedPromotion?.previous?.launchRequestID != requestID
    }

    @discardableResult
    func cancelCandidate(requestID: UUID) -> Bool {
        if unconfirmedPromotion?.requestID == requestID {
            let recordID = activeSession?.activeRecordID
            rollbackUnconfirmedPromotion()
            publishLaunchState(.init(requestID: requestID, recordID: recordID,
                phase: .cancelled, message: String(localized: "Scene wallpaper preparation canceled")))
        } else if launchState?.requestID == requestID {
            cancelPendingLaunch()
        }
        return activeSession?.launchRequestID != requestID
            && candidateSession?.launchRequestID != requestID
            && candidatePromotion?.requestID != requestID
    }

    func rollbackUnconfirmedPromotion() {
        guard let promotion = unconfirmedPromotion else { return }
        presentationDeadline?.cancel()
        presentationDeadline = nil
        unconfirmedPromotion = nil
        let replacement = activeSession
        replacement?.soundPlaybackRegistry?.setMuted(true)
        activeSession = promotion.previous
        if let previous = promotion.previous {
            // A pause/performance change may have arrived while this session
            // was standby. Restore from the same Host policy before revealing.
            configure(previous)
            previous.promote(firstPresentation: nil)
        }
        replacement?.suspendPresentationForHandoff()
        if let replacement { retire(replacement) }
        reconcileAudioDemand()
    }

    /// Presence is captured before withdrawal; absence alone is not a retired request.
    func hasRequestOutput(requestID: UUID) -> Bool {
        activeSession?.launchRequestID == requestID
            || unconfirmedPromotion?.previous?.launchRequestID == requestID
    }

    var isEmptyForRequestRetirement: Bool {
        activeSession == nil && candidateSession == nil && candidatePromotion == nil
            && candidateCompletion == nil && candidateDeadline == nil && presentationDeadline == nil
            && unconfirmedPromotion == nil && retiringSessions.isEmpty
            && launchCancellation == nil && pendingLaunchCompletion == nil
            && launchState?.isInProgress != true
    }

    /// A cancelled preparation may still be unwinding on the original queue.
    /// A false Session terminal cannot authorize release or reuse before real exit.
    func whenRequestResourcesReleased(requestID: UUID, completion: @escaping @MainActor (Bool) -> Void) {
        launchPreparationQueue.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { completion(false); return }
                guard self.activeSession?.launchRequestID != requestID,
                      self.candidateSession?.launchRequestID != requestID,
                      self.unconfirmedPromotion?.previous?.launchRequestID != requestID,
                      !(self.launchState?.requestID == requestID && self.launchState?.isInProgress == true)
                else { completion(false); return }
                let sessions = self.retiringSessions.values.filter { $0.launchRequestID == requestID }
                guard !sessions.isEmpty else { completion(true); return }
                var remaining = sessions.count
                var succeeded = true
                for session in sessions {
                    session.stopAndDrainGPU { result in
                        succeeded = succeeded && result
                        remaining -= 1
                        if remaining == 0 { completion(succeeded) }
                    }
                }
            }
        }
    }

    func reconcileAudioDemand() {
        let sessions = [activeSession, candidateSession].compactMap { $0 }.filter {
            $0.isOutputActive && $0.presentation.listensToAudio
        }
        SceneAudioSpectrumInbox.shared.setDemand(
            sessions.contains { $0.audioDemand.spectrum },
            requiresCurrentProcessAudioCapture: sessions.contains { $0.audioDemand.currentProcess }
        )
    }

    func stopAndDrainGPU(completion: @escaping @MainActor (Bool) -> Void) {
        stop()
        let sessions = Array(retiringSessions.values)
        // A cancelled launch may have no Session but still own a preparation
        // task (and its cleanup). Join the original queue alongside Sessions.
        var remaining = sessions.count + 1
        var succeeded = true
        let finishPart: @MainActor @Sendable (Bool) -> Void = { result in
            succeeded = succeeded && result
            remaining -= 1
            if remaining == 0 { completion(succeeded) }
        }
        launchPreparationQueue.async {
#if DEBUG
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                MainActor.assumeIsolated { finishPart(true) }
            }
#else
            DispatchQueue.main.async { finishPart(true) }
#endif
        }
        for session in sessions {
            session.stopAndDrainGPU(completion: finishPart)
        }
    }
    /// M3.2：launch 阶段 → M1 计数器 hub 的统一映射（同步/异步两条
    /// launch 路径共用，保证 TTFVF 归因口径一致）。
#if DEBUG
    static func recordLaunchPhase(_ phase: SceneWallpaperLaunchState.Phase) {
        let hubPhase: SceneLaunchPhase?
        switch phase {
        case .accepted: hubPhase = .accepted
        case .preparingModel: hubPhase = .preparingModel
        case .preparingPrograms: hubPhase = .preparingPrograms
        case .preparingResources: hubPhase = .preparingResources
        case .preparingSurfaces: hubPhase = .preparingSurfaces
        case .launched: hubPhase = .launched
        case .cancelled, .failed, .stopped: hubPhase = nil
        }
        guard let hubPhase else { return }
        ScenePerformanceCounterHub.shared.recordLaunchPhase(
            hubPhase,
            uptimeMicros: ScenePerformanceCounterHub.nowUptimeMicros()
        )
    }
#endif
    func publishLaunchState(_ state: SceneWallpaperLaunchState) {
        launchState = state
#if DEBUG
        NSLog(
            "MWX SCENE STARTUP: request=%@ record=%@ phase=%@ message=%@",
            state.requestID.uuidString,
            state.recordID ?? "-",
            state.phase.rawValue,
            state.message
        )
        Self.recordLaunchPhase(state.phase)
        SceneSignpost.emitEvent("launch-state", state.phase.rawValue)
#endif
        NotificationCenter.default.post(
            name: .sceneWallpaperLaunchStateDidChange,
            object: state
        )
    }

}
