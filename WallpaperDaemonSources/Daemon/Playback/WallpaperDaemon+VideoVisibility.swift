import AppKit
import AVFoundation
import Foundation
import QuartzCore

extension WallpaperDaemon {
    func matchesVideoPreparation(_ command: DaemonCommand) -> Bool {
        guard let preparation = videoPreparation, preparation.media.requestID == command.requestID,
              command.cohortID == nil || preparation.media.cohortID == command.cohortID,
              command.preparationGeneration == nil || command.preparationGeneration == UInt64(preparation.token),
              command.activationID == nil || preparation.activationID == nil
                || command.activationID == preparation.activationID else { return false }
        if preparation.isCommitted, preparation.media.cohortID != nil {
            return command.cohortID == preparation.media.cohortID
                && command.preparationGeneration == UInt64(preparation.token)
                && command.activationID == preparation.activationID
        }
        return true
    }

    func emitVideoPreparation(type: String, message: String? = nil,
                              preparation: VideoPreparation? = nil,
                              visibility: [PlaybackSurfaceVisibility.Evidence]? = nil) {
        guard let preparation = preparation ?? videoPreparation else { return }
        var event = DaemonEvent(type: type, displayID: displayID, requestID: preparation.media.requestID,
            message: message, videoPath: nil, contentKind: "video")
        event.activationID = preparation.activationID
        event.preparationGeneration = UInt64(preparation.token)
        event.cohortID = preparation.media.cohortID
        event.visibility = visibility
        write(event)
    }

    func confirmVideoActivationWhenVisible(requestID: Int?) {
        guard let preparation = videoPreparation, preparation.media.requestID == requestID,
              preparation.isCommitted, !preparation.visibilityConfirmed else { return }
        stopActivationVisibilityCheck()
        let token = preparation.token
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.videoPreparation?.token == token else { return }
            self.failVideoActivation(reason: "video_activation_timeout")
        }
        activationVisibilityDeadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
        checkVideoActivationVisibility(token: token)
    }

    func checkVideoActivationVisibility(token: Int) {
        guard let preparation = videoPreparation, preparation.token == token,
              switchToken == token, preparation.isCommitted, !preparation.visibilityConfirmed else { return }
        activationVisibilityWorkItem?.cancel(); activationVisibilityWorkItem = nil
        let screenFrame = Self.screen(for: displayID)?.frame
        if let targetFrame = preparation.targetScreenFrame, screenFrame != targetFrame {
            failVideoActivation(reason: "video_activation_topology_changed"); return
        }
        let expected = PlaybackSurfaceVisibility.activationLevel(normal: Self.desktopWindowLevel)
        let evidence = MainActor.assumeIsolated {
            PlaybackSurfaceVisibility.observe(window: window, displayID: displayID,
                                              expectedLevel: expected.rawValue, screenFrame: screenFrame)
        }
        let decision = PlaybackSurfaceVisibility.evaluate(evidence)
        if decision == .deferredOffSpace {
            failVideoActivation(reason: "video_activation_deferred_inactive_space", deferred: true)
            return
        }
        // The initial observation can reject an inactive Space. The existing
        // transition completion wakes confirmation and any remaining retries.
        guard preparation.transitionComplete else { return }
        if decision == .confirmed, activeLayer.isReadyForDisplay, activeLayer.opacity >= 0.99,
           (activeLayer.presentation()?.opacity ?? activeLayer.opacity) >= 0.99 {
            videoPreparation?.visibilityConfirmed = true
            stopActivationVisibilityCheck()
            emitVideoPreparation(type: "ready", visibility: [evidence])
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.checkVideoActivationVisibility(token: token) }
        activationVisibilityWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func failVideoActivation(reason: String, deferred: Bool = false) {
        guard let preparation = videoPreparation else { return }
        outputActivityAllowed = false
        cancelVideoPreparation(requestID: preparation.media.requestID)
        emitVideoPreparation(type: deferred ? "activationDeferred" : "failed", message: reason,
                             preparation: preparation)
    }

    func stopActivationVisibilityCheck() {
        activationVisibilityWorkItem?.cancel(); activationVisibilityWorkItem = nil
        activationVisibilityDeadline?.cancel(); activationVisibilityDeadline = nil
    }

    func cancelVideoPreparationCommand(_ command: DaemonCommand) {
        if matchesVideoPreparation(command) {
            // Only a committed candidate acquired output. Before commit,
            // preserve the old slot's grant (including an explicit revocation).
            if videoPreparation?.isCommitted == true, command.cohortID != nil || command.activationID != nil {
                outputActivityAllowed = false
            }
            cancelVideoPreparation(requestID: command.requestID)
            lastVideoCancellation = .init(requestID: command.requestID, cohortID: command.cohortID,
                preparationGeneration: command.preparationGeneration, activationID: command.activationID)
        } else if lastVideoCancellation.requestID != command.requestID
                    || lastVideoCancellation.cohortID != command.cohortID
                    || (command.preparationGeneration != nil
                        && lastVideoCancellation.preparationGeneration != command.preparationGeneration)
                    || (lastVideoCancellation.activationID != nil
                        && lastVideoCancellation.activationID != command.activationID) {
            return
        }
        emitVideoCommandAcknowledgement(type: "cancelled", command: command)
    }

    func setOutputActivity(_ command: DaemonCommand) {
        guard let active = command.outputActive, command.activityID != nil else { return }
        let current = currentVideo
        let retained = videoPreparation == nil ? nil : retainedVideo
        let ownsActive = (command.requestID == nil || command.requestID == current?.requestID)
            && (command.cohortID == nil || command.cohortID == current?.cohortID)
        let ownsRetained = !active && command.requestID == retained?.requestID
            && (command.cohortID == nil || command.cohortID == retained?.cohortID)
        guard ownsActive || ownsRetained else { return }
        if ownsActive {
            outputActivityAllowed = active
            for slot in Slot.allCases {
                let player = videoSlot(slot).player
                player.volume = 0
                player.pause()
            }
            if active {
                applyVideoOutputVolume(to: activeSlot)
                if !paused { activePlayer.rate = playbackRate }
            }
            window.ignoresMouseEvents = true
        }
        emitVideoCommandAcknowledgement(type: "outputActivityChanged", command: command)
    }

    private func emitVideoCommandAcknowledgement(type: String, command: DaemonCommand) {
        var event = DaemonEvent(type: type, displayID: displayID, requestID: command.requestID,
            message: nil, videoPath: nil, contentKind: "video")
        event.activationID = command.activationID
        event.preparationGeneration = command.preparationGeneration
        event.cohortID = command.cohortID
        event.outputActive = command.outputActive
        event.activityID = command.activityID
        write(event)
    }
}
