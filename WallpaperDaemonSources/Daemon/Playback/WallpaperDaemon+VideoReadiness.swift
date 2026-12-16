import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore
import Darwin
import UniformTypeIdentifiers

extension WallpaperDaemon {
    func waitUntilIncomingVideoFrameIsReady(incomingLayer: AVPlayerLayer, targetFrame: CGRect, requestID: Int?) {
        let token = switchToken
        pendingDisplayObservation = nil
        pendingDisplayFallbackWorkItem?.cancel()

        let markPrepared = { [weak self] in
            guard let self, self.switchToken == token,
                  self.videoPreparation?.media.requestID == requestID,
                  self.videoPreparation?.isPrepared == false,
                  incomingLayer.isReadyForDisplay else { return }
            self.pendingDisplayObservation = nil
            self.pendingDisplayFallbackWorkItem?.cancel()
            self.pendingDisplayFallbackWorkItem = nil
            self.videoPreparation?.targetFrame = targetFrame
            self.videoPreparation?.isPrepared = true
            self.emitVideoPreparation(type: "prepared")
        }

        let fallbackWorkItem = DispatchWorkItem { [weak self] in
            guard let self, self.switchToken == token,
                  self.videoPreparation?.isPrepared == false else { return }
            self.failVideoPreparation(token: token, requestID: requestID, message: "video_frame_timeout")
        }
        pendingDisplayFallbackWorkItem = fallbackWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: fallbackWorkItem)

        // AVPlayerLayer can prepare the current item's first frame at rate zero.
        pendingDisplayObservation = incomingLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async { markPrepared() }
        }

    }
}
