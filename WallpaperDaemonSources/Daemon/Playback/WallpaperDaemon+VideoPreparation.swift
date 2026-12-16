import AppKit
import AVFoundation
import QuartzCore

extension WallpaperDaemon {
    /// The previous slot remains recoverable until the parent acknowledges
    /// this exact visual commit. A newer intent can cancel even after ready.
    func commitVideoPreparation(requestID: Int?, activationID: UUID? = nil,
                                generation: UInt64? = nil, cohortID: UUID? = nil) {
        guard let preparation = videoPreparation,
              preparation.media.requestID == requestID, preparation.isPrepared,
              !preparation.isCommitted,
              generation == nil || generation == UInt64(preparation.token),
              cohortID == nil || cohortID == preparation.media.cohortID else { return }
        if cohortID != nil {
            guard generation == UInt64(preparation.token), activationID != nil,
                  cohortID == preparation.media.cohortID else { return }
        }
        videoPreparation?.activationID = activationID ?? UUID()
        outputActivityAllowed = true
        videoPreparation?.isCommitted = true
        activePlayer.volume = 0
        applyVideoOutputVolume(to: preparation.incomingSlot)
        if paused { inactivePlayer.pause() }
        else { inactivePlayer.rate = playbackRate }
        let targetFrame = window.contentView.map {
            layerFrameForFillMode(currentFillMode, in: $0.bounds, sourceLayer: inactiveLayer) {
                Self.screen(for: displayID)?.visibleFrame
            }
        } ?? preparation.targetFrame
        finishVisualSwitch(targetFrame: targetFrame, requestID: requestID)
    }

    func finalizeVideoPreparation(requestID: Int?) {
        guard let preparation = videoPreparation,
              preparation.media.requestID == requestID, preparation.visibilityConfirmed else { return }
        window.level = Self.desktopWindowLevel
        clearVideoSlot(preparation.incomingSlot.other)
        retainedVideo = preparation.media
        videoPreparation = nil
    }

    func completeVideoTransition(token: Int) {
        guard videoPreparation?.token == token, switchToken == token,
              videoPreparation?.transitionComplete == false else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inactiveLayer.opacity = 0
        CATransaction.commit()
        videoPreparation?.transitionComplete = true
        if activationVisibilityDeadline != nil { checkVideoActivationVisibility(token: token) }
    }

    func cancelVideoPreparation(requestID: Int? = nil) {
        guard let preparation = videoPreparation,
              requestID == nil || preparation.media.requestID == requestID else { return }
        stopActivationVisibilityCheck()
        switchToken += 1
        videoReadiness = nil
        lastVideoCancellation = .init(requestID: preparation.media.requestID, cohortID: preparation.media.cohortID,
            preparationGeneration: UInt64(preparation.token), activationID: preparation.activationID)
        videoPreparation = nil
        if preparation.isCommitted { activeSlot = preparation.incomingSlot.other }
        currentFillMode = preparation.previousFillMode
        window.alphaValue = 1
        let screen = Self.screen(for: displayID)
        if let screen { window.setFrame(screen.frame, display: true) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in Slot.allCases {
            let layer = videoSlot(slot).layer
            layer.removeAllAnimations()
            layer.opacity = layer === activeLayer && currentVideo != nil ? 1 : 0
        }
        if let bounds = window.contentView?.bounds {
            activeLayer.frame = layerFrameForFillMode(currentFillMode, in: bounds) { screen?.visibleFrame }
        }
        fallbackLayer.contents = nil
        fallbackLayer.opacity = 0
        CATransaction.commit()
        clearVideoSlot(preparation.incomingSlot)
        applyVideoOutputVolume(to: activeSlot)
        if paused || !outputActivityAllowed { activePlayer.pause() }
        else { activePlayer.rate = playbackRate }
        window.level = currentVideo == nil
            ? NSWindow.Level(rawValue: Self.desktopWindowLevel.rawValue - 2)
            : Self.desktopWindowLevel
    }

    func clearVideoSlot(_ slot: Slot) {
        let video = videoSlot(slot)
        let player = video.player
        video.clearLooper()
        player.pause()
        if let muted = audioTrackMutedByVolume, muted.item === player.currentItem {
            audioTrackMutedByVolume = nil
        }
        player.removeAllItems()
        player.volume = 0
        video.layer.removeAllAnimations()
        video.layer.opacity = 0
        video.clearEndObservation()
    }
}
