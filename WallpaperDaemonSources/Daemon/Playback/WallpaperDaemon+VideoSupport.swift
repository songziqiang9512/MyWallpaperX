import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

extension WallpaperDaemon {
    func updateLayerFrames(on screen: NSScreen) {
        guard let contentBounds = window.contentView?.bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutFallbackLayer(fillMode: currentFillMode, in: contentBounds, visibleFrame: screen.visibleFrame)
        inactiveLayer.frame = contentBounds
        inactiveLayer.opacity = 0
        CATransaction.commit()
        updateSpectrumLayout(on: screen)
    }

    func layerFrameForFillMode(_ fillMode: String, in bounds: CGRect, sourceLayer: AVPlayerLayer? = nil,
                               visibleFrame: () -> CGRect?) -> CGRect {
        guard fillMode == "aspectFit",
              let size = naturalVideoSize(from: sourceLayer ?? activeLayer) else { return bounds }
        return aspectFitFrame(for: size, in: bounds, visibleFrame: visibleFrame)
    }

    private func aspectFitFrame(for size: CGSize, in bounds: CGRect, visibleFrame: () -> CGRect?) -> CGRect {
        let fit = AVMakeRect(aspectRatio: size, insideRect: bounds)
        let windowFrame = window.frame
        guard let visible = visibleFrame()?.intersection(windowFrame),
              fit.height <= visible.height else { return fit }
        let centerY = bounds.minY + visible.midY - windowFrame.minY
        return fit.offsetBy(dx: 0, dy: centerY - fit.midY)
    }

    func showFallback(framePath: String?, fillMode: String, screen: NSScreen) {
        let image = framePath.flatMap {
            NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallbackLayer.contents = image
        fallbackLayer.opacity = image == nil ? 0 : 1
        if let bounds = window.contentView?.bounds {
            layoutFallbackLayer(fillMode: fillMode, in: bounds, visibleFrame: screen.visibleFrame)
        }
        CATransaction.commit()
    }

    func layoutFallbackLayer(fillMode: String, in bounds: CGRect, visibleFrame: @autoclosure () -> CGRect?) {
        guard let contents = fallbackLayer.contents else { return }
        if fillMode == "aspectFit" {
            // showFallback stores a decoded CGImage, which survives fill changes.
            let image = contents as! CGImage
            fallbackLayer.contentsGravity = .resizeAspect
            fallbackLayer.frame = aspectFitFrame(for: CGSize(width: image.width, height: image.height),
                                                 in: bounds, visibleFrame: visibleFrame)
        } else {
            fallbackLayer.contentsGravity = .resizeAspectFill
            fallbackLayer.frame = bounds
        }
    }

    func failVideoPreparation(token: Int, requestID: Int?, message: String) {
        guard switchToken == token, let preparation = videoPreparation,
              preparation.token == token, preparation.media.requestID == requestID else { return }
        cancelVideoPreparation(requestID: requestID)
        emitVideoPreparation(type: "failed", message: message, preparation: preparation)
    }

    @objc func handleScreenParametersChanged() {
        guard let screen = Self.screen(for: displayID) else { return }
        let windowChanged = window.frame != screen.frame
        let layout = (frame: screen.frame, visibleFrame: screen.visibleFrame)
        guard windowChanged || videoScreenLayout != layout else { return }
        // AppKit can resize the window before it delivers the screen notification.
        videoScreenLayout = layout
        if windowChanged { window.setFrame(layout.frame, display: true) }
        guard let bounds = window.contentView?.bounds else { return }

        let preparation = videoPreparation
        let activeFillMode = preparation.flatMap { $0.isCommitted ? nil : $0.previousFillMode } ?? currentFillMode
        let visibleFrame = screen.visibleFrame
        let frame = layerFrameForFillMode(activeFillMode, in: bounds) { visibleFrame }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeLayer.removeAnimation(forKey: "position")
        activeLayer.removeAnimation(forKey: "bounds")
        activeLayer.frame = frame
        if let preparation, preparation.isCommitted, !preparation.transitionComplete {
            let retained = inactiveLayer
            let retainedFrame = layerFrameForFillMode(preparation.previousFillMode, in: bounds, sourceLayer: retained) { visibleFrame }
            retained.removeAnimation(forKey: "position")
            retained.removeAnimation(forKey: "bounds")
            retained.frame = frame.isEmpty || retainedFrame.isEmpty
                ? retainedFrame : AVMakeRect(aspectRatio: retainedFrame.size, insideRect: frame)
        }
        layoutFallbackLayer(fillMode: currentFillMode, in: bounds, visibleFrame: visibleFrame)
        CATransaction.commit()
        updateSpectrumLayout(on: screen)
    }

    static func makeQueuePlayer() -> AVQueuePlayer {
        let player = AVQueuePlayer()
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.isMuted = false
        return player
    }

    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            guard let screenNumber = $0.deviceDescription[NSDeviceDescriptionKey(rawValue: "NSScreenNumber")] as? NSNumber else {
                return false
            }
            return screenNumber.uint32Value == displayID
        }
    }

    static var desktopWindowLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
    }
    func applyVideoOutputVolume(to slot: Slot) {
        let video = videoSlot(slot)
        let player = video.player
        let item = player.currentItem
        let suppressesAudio = outputActivityAllowed && currentVolume == 0 && video.endObservation?.reportsEnd == true
        if let muted = audioTrackMutedByVolume, !suppressesAudio || muted.item !== item {
            muted.track.isEnabled = true
            audioTrackMutedByVolume = nil
        }
        player.volume = outputActivityAllowed ? currentVolume : 0
        guard suppressesAudio, audioTrackMutedByVolume == nil, let item, item.status == .readyToPlay else { return }
        // Disabling one of several audio tracks can change AVFoundation's selection.
        let audioTracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        guard audioTracks.count == 1, let track = audioTracks.first, track.isEnabled else { return }
        track.isEnabled = false
        audioTrackMutedByVolume = (item, track)
    }

    /// Policy changes apply to both the candidate and the retained slot. A
    /// rollback must keep the latest user policy, rather than its load snapshot.
    func updateVideoLoopPolicy(_ shouldLoop: Bool) {
        for slot in Slot.allCases {
            let video = videoSlot(slot)
            let player = video.player
            guard let item = player.currentItem else { continue }
            let media = if let preparation = videoPreparation {
                slot == preparation.incomingSlot ? preparation.media : retainedVideo
            } else {
                slot == activeSlot ? retainedVideo : nil
            }
            guard let media else { continue }
            if shouldLoop, video.looper != nil { continue }
            video.clearEndObservation()
            if !shouldLoop {
                video.clearLooper()
                // disableLooping stops replenishment; queued replicas must also
                // leave so a newly disabled loop ends at the current item.
                for queued in player.items() where queued !== item { player.remove(queued) }
                player.actionAtItemEnd = .pause
                observePlaybackEnd(for: item, requestID: media.requestID, videoPath: media.path, slot: slot)
            } else {
                player.actionAtItemEnd = .pause
                let observation = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                    object: item, queue: .main) { [weak self, weak player, weak item] _ in
                    guard let self, let player, let item, player.currentItem === item else { return }
                    player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    if self.activeSlot == slot && !self.paused && self.outputActivityAllowed {
                        player.rate = self.playbackRate
                    }
                }
                video.endObservation = .init(token: observation, reportsEnd: false)
            }
        }
        applyVideoOutputVolume(to: activeSlot)
    }

}
