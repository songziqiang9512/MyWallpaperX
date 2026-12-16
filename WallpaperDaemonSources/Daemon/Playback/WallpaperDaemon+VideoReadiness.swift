import Foundation
import AVFoundation
import CoreGraphics

extension WallpaperDaemon {
    func waitUntilPlayerReady(_ player: AVQueuePlayer, token: Int, requestID: Int?) {
        guard switchToken == token else { return }

        let itemDeadline = videoReadiness == nil ? DispatchTime.now() + 8 : nil
        let currentItem = player.currentItem
        let status = currentItem?.status
        if let itemDeadline, status == nil || status == .unknown {
            armVideoReadiness(.item, deadline: itemDeadline, token: token, requestID: requestID)
        }
        guard let currentItem, let status else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, self.videoReadiness?.stage == .item else { return }
                self.waitUntilPlayerReady(player, token: token, requestID: requestID)
            }
            return
        }

        switch status {
        case .readyToPlay:
            prepareIncomingVideoDisplay(requestID: requestID)
        case .failed:
            daemonLog("current item failed token=\(token) error=\(currentItem.error?.localizedDescription ?? "unknown")")
            failVideoPreparation(token: token, requestID: requestID, message: "item_failed")
        case .unknown:
            videoReadiness?.observation = currentItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                DispatchQueue.main.async {
                    guard let self, self.switchToken == token,
                          self.videoReadiness?.stage == .item else { return }
                    switch item.status {
                    case .readyToPlay:
                        self.prepareIncomingVideoDisplay(requestID: requestID)
                    case .failed:
                        daemonLog("observed item failed token=\(token) error=\(item.error?.localizedDescription ?? "unknown")")
                        self.failVideoPreparation(token: token, requestID: requestID, message: "item_failed")
                    default:
                        break
                    }
                }
            }
        @unknown default:
            daemonLog("unknown player item status token=\(token)")
            failVideoPreparation(token: token, requestID: requestID, message: "video_item_status_unsupported")
        }
    }

    private func armVideoReadiness(_ stage: VideoReadiness.Stage, deadline: DispatchTime,
                                   token: Int, requestID: Int?) {
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.videoReadiness?.stage == stage else { return }
            self.failVideoPreparation(token: token, requestID: requestID,
                message: stage == .item ? "video_item_timeout" : "video_frame_timeout")
        }
        videoReadiness = .init(stage: stage, timeout: timeout)
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: timeout)
    }

    func waitUntilIncomingVideoFrameIsReady(incomingLayer: AVPlayerLayer, targetFrame: CGRect, requestID: Int?) {
        let token = switchToken
        armVideoReadiness(.frame, deadline: .now() + 3, token: token, requestID: requestID)
        // AVPlayerLayer can prepare the current item's first frame at rate zero.
        videoReadiness?.observation = incomingLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async {
                guard let self, self.switchToken == token, self.videoReadiness?.stage == .frame,
                      self.videoPreparation?.media.requestID == requestID,
                      self.videoPreparation?.isPrepared == false, incomingLayer.isReadyForDisplay else { return }
                self.videoReadiness = nil
                self.videoPreparation?.targetFrame = targetFrame
                self.videoPreparation?.isPrepared = true
                self.emitVideoPreparation(type: "prepared")
            }
        }
    }
}
