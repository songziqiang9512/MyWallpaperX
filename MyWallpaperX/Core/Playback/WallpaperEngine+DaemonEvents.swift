//
//  WallpaperEngine+DaemonEvents.swift
//  MyWallpaperX
//

import Foundation
import AppKit
import CoreGraphics

extension WallpaperEngine {
    // The adapter can retain recovery input even while its process is gone.
    func dispatchWebRuntimeCommand(_ command: WebWallpaperRuntimeCommand) {
        dedicatedWebHostAdapter.handle(command)
    }

    func send(_ command: DaemonCommand, to session: DisplayDaemonSession) {
        guard !session.isClosingVideoInput, let data = try? DaemonNewlineJSON.encode(command) else { return }
        if command.action == "setSpectrumLevels" {
            session.transport.sendLatest(data)
        } else {
            session.transport.sendRequired(data)
        }
    }

    /// A shared control is the same wire frame for every live Video helper.
    func sendVideoControl(_ command: DaemonCommand) {
        var packet: Data?
        for session in displaySessions.values where session.process.isRunning && !session.isClosingVideoInput {
            if packet == nil { packet = try? DaemonNewlineJSON.encode(command) }
            guard let packet else { return }
            session.transport.sendRequired(packet)
        }
    }

    func consumeDaemonEvents(from data: Data, for session: DisplayDaemonSession) {
        guard displaySessions[session.displayID] === session else { return }
        for line in session.outputFrames.append(data) {
            do {
                let event = try JSONDecoder().decode(DaemonEvent.self, from: line)
                handleDaemonEvent(event, for: session)
            } catch {
            }
        }
    }

    private func handleDaemonEvent(_ event: DaemonEvent, for session: DisplayDaemonSession) {
        switch event.type {
#if DEBUG
        case "launched": session.launched = true
        case "accepted":
            if event.requestID == session.latestRequestedPlayRequestID {
                session.latestAcceptedPlayRequestID = event.requestID
            }
#endif
        case "prepared": videoDidPrepare(event, session: session)
        case "ready": videoDidBecomeVisible(event, session: session)
        case "activationDeferred": videoActivationDeferred(event, session: session)
        case "cancelled": videoDidCancel(event, session: session)
        case "outputActivityChanged": videoDidChangeOutputActivity(event, session: session)
        case "failed":
            guard let (execution, _) = videoExecution(for: event, session: session),
                  !execution.cancelling, !execution.retired else { return }
            if execution.finalized {
                switchLost?(execution.ticket, event.message ?? "Video playback failed")
            } else {
                recordVideoRecoveryFailureBeforePreparation(execution)
                switchFailed?(execution.ticket, event.message ?? "Video playback failed")
                cancelVideoExecution(execution, completion: {})
            }
        case "ended": handlePlaybackEndedEvent(event, for: session)
        default: break
        }
    }

    private func handlePlaybackEndedEvent(_ event: DaemonEvent, for session: DisplayDaemonSession) {
        if let candidate = videoCandidate, candidate.activated, !candidate.cancelling,
           let request = candidate.displayRequests[session.displayID], request.session === session,
           request.id == event.requestID,
           event.videoPath.map(normalizedPath) == candidate.path {
            candidate.ended = true
            return
        }
        guard let active = activeVideoExecution, let path = event.videoPath,
              normalizedPath(path) == active.path,
              let requestID = event.requestID,
              requestID == session.latestFinalizedPlayRequestID,
              videoEndState?.playbackID != active.id else { return }
        // A retained video can end while another intent is still preparing.
        // Preserve that terminal for rollback without letting it steal selection.
        videoEndState = (active.id, false)
        replayDeferredVideoEndIfNeeded()
    }

    func replayDeferredVideoEndIfNeeded() {
        guard let end = videoEndState, !end.delivered else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let active = self.activeVideoExecution,
                  self.videoEndState?.playbackID == end.playbackID,
                  self.videoEndState?.delivered == false,
                  // Pause can arrive after EOF was queued on the main thread.
                  !self.playbackPaused,
                  active.id == end.playbackID,
                  self.currentPlaybackContentKind == .video,
                  self.currentContentPath == active.path,
                  self.videoEndDeliveryAdmission?() != false,
                  self.videoCandidate == nil,
                  (self.dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.hasPendingRequest != true else { return }
            self.videoEndState = (active.id, true)
            NotificationCenter.default.post(name: Self.playbackEndedNotification,
                object: self, userInfo: ["videoPath": active.path, "contentKind": "video",
                    "executionID": self.activeVideoExecution?.id as Any,
                    "ticket": self.activeVideoExecution?.ticket as Any])
        }
    }

    @discardableResult func scanDisplays() -> Bool {
        let displays = NSScreen.screens.compactMap { screen -> VideoDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey(rawValue: "NSScreenNumber")] as? NSNumber else { return nil }
            return VideoDisplay(id: number.uint32Value, frame: screen.frame)
        }
        guard videoDisplays != displays else { return false }
        videoDisplays = displays
        return true
    }
}
