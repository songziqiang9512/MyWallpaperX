import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore
import Darwin
import UniformTypeIdentifiers

extension WallpaperDaemon {
    func play(videoPath: String, framePath: String?, fillMode: String, shouldLoopCurrentItem: Bool, requestID: Int?, cohortID: UUID? = nil) {
        cancelVideoPreparation()
        switchToken += 1
        let token = switchToken
        // Even a request rejected before AVFoundation work has a preparation
        // identity, so its failure and later cancellation remain correlated.
        videoPreparation = VideoPreparation(token: token,
            media: .init(path: videoPath, requestID: requestID, cohortID: cohortID),
            incomingSlot: inactiveSlot, previousFillMode: currentFillMode)
        guard FileManager.default.fileExists(atPath: videoPath) else {
            daemonLog("video not found \(videoPath)")
            failVideoPreparation(token: token, requestID: requestID, message: "video_not_found")
            return
        }

        guard let screen = WallpaperDaemon.screen(for: displayID) else {
            daemonLog("screen disappeared \(displayID)")
            failVideoPreparation(token: token, requestID: requestID, message: "screen_not_found")
            shutdown()
            return
        }


        videoPreparation?.targetScreenFrame = screen.frame

        window.setFrame(screen.frame, display: true)
        currentFillMode = fillMode
        updateLayerFrames(on: screen)
        if currentVideo == nil {
            showFallback(framePath: framePath, fillMode: fillMode, screen: screen)
        } else {
            window.level = WallpaperDaemon.desktopWindowLevel
            window.orderFrontRegardless()
        }

        let slot = inactiveSlot
        let incoming = videoSlot(slot)
        let incomingPlayer = incoming.player
        incoming.clearLooper()
        incomingPlayer.pause()
        incomingPlayer.removeAllItems()
        incomingPlayer.actionAtItemEnd = shouldLoopCurrentItem ? .advance : .none
        incoming.clearEndObservation()

        let item = AVPlayerItem(url: URL(fileURLWithPath: videoPath))
        item.preferredForwardBufferDuration = 1.5

        incomingPlayer.volume = 0
        if shouldLoopCurrentItem {
            incoming.looper = AVPlayerLooper(player: incomingPlayer, templateItem: item)
        } else {
            incomingPlayer.insert(item, after: nil)
            observePlaybackEnd(for: item, requestID: requestID, videoPath: videoPath, slot: slot)
        }
        waitUntilPlayerReady(incomingPlayer, token: token, requestID: requestID)
    }

    func animateLayerFrameForFillMode(_ fillMode: String) {
        guard let contentBounds = window.contentView?.bounds else { return }
        let incoming = activeLayer
        let retained = inactiveLayer
        // Sample only when a layer actually needs fit. Retain a missing
        // screen result too, without carrying it into the next layout.
        var visibleFrame: CGRect??
        func currentVisibleFrame() -> CGRect? {
            if visibleFrame == nil { visibleFrame = .some(Self.screen(for: displayID)?.visibleFrame) }
            return visibleFrame ?? nil
        }
        let incomingFrame = layerFrameForFillMode(fillMode, in: contentBounds, sourceLayer: incoming,
                                                 visibleFrame: currentVisibleFrame)
        var retainedFrame = layerFrameForFillMode(fillMode, in: contentBounds, sourceLayer: retained,
                                                  visibleFrame: currentVisibleFrame)
        var duration: CFTimeInterval = 0.42
        if let preparation = videoPreparation, preparation.isCommitted, !preparation.transitionComplete,
           retained.opacity > 0, !incomingFrame.isEmpty, !retainedFrame.isEmpty {
            retainedFrame = AVMakeRect(aspectRatio: retainedFrame.size, insideRect: incomingFrame)
            let animation = incoming.animation(forKey: "opacity")
            let end = animation.map { $0.beginTime + $0.duration } ?? CACurrentMediaTime()
            duration = min(duration, max(0, end - CACurrentMediaTime()))
        }
        let layouts = [(incoming, incoming.presentation()?.frame ?? incoming.frame, incomingFrame),
                       (retained, retained.presentation()?.frame ?? retained.frame, retainedFrame)]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutFallbackLayer(fillMode: fillMode, in: contentBounds, visibleFrame: currentVisibleFrame())
        for (layer, from, target) in layouts {
            layer.removeAnimation(forKey: "position")
            layer.removeAnimation(forKey: "bounds")
            layer.frame = layer.opacity > 0 ? from : target
        }
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0))
        for (layer, _, target) in layouts where layer.opacity > 0 {
            layer.frame = target
        }
        CATransaction.commit()
    }

    func naturalVideoSize(from layer: AVPlayerLayer) -> CGSize? {
        guard let item = layer.player?.currentItem else { return nil }
        let size = item.presentationSize
        guard size.width > 0, size.height > 0 else { return nil }
        return size
    }

    func prepareIncomingVideoDisplay(requestID: Int?) {
        let incomingLayer = inactiveLayer

        let targetFrame: CGRect
        if let contentBounds = window.contentView?.bounds {
            targetFrame = layerFrameForFillMode(currentFillMode, in: contentBounds, sourceLayer: incomingLayer) {
                Self.screen(for: displayID)?.visibleFrame
            }
        } else {
            targetFrame = .zero
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if targetFrame != .zero { incomingLayer.frame = targetFrame }
        incomingLayer.opacity = 0
        CATransaction.commit()

        waitUntilIncomingVideoFrameIsReady(incomingLayer: incomingLayer, targetFrame: targetFrame, requestID: requestID)
    }
}
