import Foundation
import AppKit

extension WallpaperEngine {
    /// Runtime projection only. Manual intent and system policy live in the shared control plane.
    func applyPlaybackPaused(_ paused: Bool) {
        guard playbackPaused != paused else { return }
        playbackPaused = paused
        dispatchWebRuntimeCommand(paused ? .pause : .resume(playbackRate: targetPlaybackRate))
        // A preparing Web surface may still retain the previous video sessions.
        // Every live surface obeys the same result throughout the transition.
        for session in displaySessions.values where session.process.isRunning {
            sendPlaybackPaused(paused, to: session)
        }
        refreshSystemAudioSpectrumCapture()
        if !paused { replayDeferredVideoEndIfNeeded() }
    }

    /// Also sent after every play request, so a new/restarted helper cannot miss
    /// a policy transition that happened before it existed.
    func sendPlaybackPaused(_ paused: Bool, to session: DisplayDaemonSession) {
        send(DaemonCommand(action: paused ? "pause" : "resume", videoPath: nil,
            framePath: nil, propertiesJSON: nil, fillMode: nil,
            shouldLoopCurrentItem: nil, volume: nil, playbackRate: targetPlaybackRate,
            spectrumEnabled: nil, spectrumLevels: nil, spectrumBarCount: nil,
            spectrumColorHex: nil, spectrumOffsetX: nil, spectrumOffsetY: nil,
            spectrumPeakCapsEnabled: nil, requestID: nil), to: session)
    }

    @objc func handleScreenParametersChanged() {
        let previousDisplays = videoDisplays
        guard scanDisplays() else { return }
        if videoCandidate == nil, deferredVideoPreparation != nil {
            runDeferredVideoPreparationIfPossible()
            return
        }
        if let candidate = videoCandidate, candidate.hasCompleteVisibility {
            candidate.lostDisplayDuringHandoff = candidate.lostDisplayDuringHandoff
                || candidate.sessions.keys.contains { id in !videoDisplays.contains { $0.id == id } }
            return
        }
        let activeTargetsChanged = activeVideoExecution.map { active in
            let owned = Set(active.sessions.keys)
            return owned != Set(videoTargetDisplayIDs(multiDisplayEnabled: active.multiDisplayEnabled))
                || !owned.allSatisfy { id in previousDisplays.contains { $0.id == id } }
        } ?? false
        if let candidate = videoCandidate {
            let targets = videoTargetDisplayIDs(multiDisplayEnabled: candidate.multiDisplayEnabled)
            let sameGeometry = targets.allSatisfy { id in
                guard let previous = previousDisplays.first(where: { $0.id == id }) else { return false }
                return previous.frame == videoDisplays.first(where: { $0.id == id })?.frame
            }
            // An in-flight visibility confirmation belongs to its original screen geometry.
            let targetsChanged = Set(candidate.sessions.keys) != Set(targets)
            guard activeTargetsChanged || targetsChanged || !sameGeometry else { return }
            switchFailed?(candidate.ticket, "Video display topology changed during preparation")
            cancelVideoExecution(candidate, completion: {})
        }
        guard currentPlaybackContentKind == .video, let active = activeVideoExecution, videoCandidate == nil else { return }
        if !activeTargetsChanged,
           active.sessions.allSatisfy({ display, session in
               displaySessions[display] === session && session.process.isRunning
           }) {
            return
        }
        prepareVideoSwitch(active.wallpaper, ticket: active.ticket, multiDisplayEnabled: active.multiDisplayEnabled,
            videoFillMode: active.fillMode, shouldLoopCurrentItem: active.shouldLoop)
    }
}
