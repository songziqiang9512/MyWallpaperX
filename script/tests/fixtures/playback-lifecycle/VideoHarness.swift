import AppKit
import AVFoundation
import CoreVideo
import Foundation

@main enum Harness {
    static func writeFixture(to fixture: URL) throws {
        let writer = try AVAssetWriter(outputURL: fixture, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input); precondition(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        for index in 0..<60 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.001) }
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), 0x55, CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            precondition(adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }
        precondition(done.wait(timeout: .now() + 5) == .success && writer.status == .completed)
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.screens.first,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let daemon = WallpaperDaemon(displayID: display.uint32Value) else { fatalError("display unavailable") }
        defer { daemon.window.orderOut(nil); [daemon.activePlayer, daemon.inactivePlayer].forEach { $0.pause(); $0.removeAllItems() } }
        let checksAudio = CommandLine.arguments.dropFirst(2).first == "--audio"
        let selectedDownload = checksAudio ? nil : CommandLine.arguments.dropFirst(2).first
        let fixture = URL(fileURLWithPath: selectedDownload ?? CommandLine.arguments[1])
        if selectedDownload == nil {
            do { try writeFixture(to: fixture) }
            catch { fatalError("fixture: \(error)") }
        }
        func until(_ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(8)
            while !predicate() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(predicate(), "bounded child state did not settle")
        }
        func command(_ action: String, request: Int, cohort: UUID?, generation: UInt64? = nil,
                     activation: UUID? = nil, active: Bool? = nil, activity: UUID? = nil) -> DaemonCommand {
            var value = DaemonCommand(action: action, videoPath: nil, framePath: nil, propertiesJSON: nil,
                fillMode: nil, shouldLoopCurrentItem: nil, volume: nil, playbackRate: nil, spectrumEnabled: nil,
                spectrumLevels: nil, spectrumBarCount: nil, spectrumColorHex: nil, spectrumOffsetX: nil,
                spectrumOffsetY: nil, spectrumPeakCapsEnabled: nil, requestID: request)
            value.cohortID = cohort; value.preparationGeneration = generation; value.activationID = activation
            value.outputActive = active; value.activityID = activity
            return value
        }
        daemon.paused = true
        if !checksAudio && selectedDownload == nil {
            let empty = UUID()
            daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill",
                shouldLoopCurrentItem: true, requestID: 100, cohortID: empty)
            until { daemon.videoPreparation?.isPrepared == true }
            daemon.handle(command("cancelVideoPreparation", request: 100, cohort: empty, generation: UInt64(daemon.switchToken)))
            precondition(daemon.currentVideo?.path == nil && daemon.videoPreparation == nil
                && [daemon.activePlayer, daemon.inactivePlayer].allSatisfy { $0.currentItem == nil && $0.rate == 0 }
                && daemon.activeLayer.opacity == 0 && daemon.inactiveLayer.opacity == 0)
        }
        let cohortA = UUID(), activationA = UUID()
        daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill", shouldLoopCurrentItem: true, requestID: 1, cohortID: cohortA)
        until { daemon.videoPreparation?.isPrepared == true }
        let generationA = UInt64(daemon.switchToken)
        daemon.handle(command("commitVideo", request: 1, cohort: cohortA, generation: generationA, activation: activationA))
        precondition(daemon.videoPreparation?.visibilityConfirmed == false, "immediate ready before WindowServer check")
        until { daemon.videoPreparation?.visibilityConfirmed == true }
        precondition(daemon.window.level == PlaybackSurfaceVisibility.activationLevel(normal: WallpaperDaemon.desktopWindowLevel))
        daemon.handle(command("finalizeVideo", request: 1, cohort: cohortA, generation: generationA, activation: UUID()))
        precondition(daemon.videoPreparation != nil, "stale finalize retired state")
        daemon.handle(command("finalizeVideo", request: 1, cohort: cohortA, generation: generationA, activation: activationA))
        precondition(daemon.videoPreparation == nil && daemon.window.level == WallpaperDaemon.desktopWindowLevel
            && daemon.currentVideo?.cohortID == cohortA)
        if checksAudio {
            func setVolume(_ value: Float) {
                let data = Data("{\"action\":\"setVolume\",\"volume\":\(value)}".utf8)
                daemon.handle(try! JSONDecoder().decode(DaemonCommand.self, from: data))
            }
            func audioTracks(_ player: AVQueuePlayer) -> [AVPlayerItemTrack] {
                player.currentItem?.tracks.filter { $0.assetTrack?.mediaType == .audio } ?? []
            }
            func prepare(_ path: String, _ request: Int, loop: Bool) {
                daemon.play(videoPath: path, framePath: nil, fillMode: "aspectFill",
                            shouldLoopCurrentItem: loop, requestID: request)
                until { daemon.videoPreparation?.isPrepared == true }
            }
            func commit(_ request: Int) {
                daemon.commitVideoPreparation(requestID: request)
                until { daemon.videoPreparation?.visibilityConfirmed == true }
            }
            daemon.updateVideoLoopPolicy(false)
            setVolume(0)
            precondition(audioTracks(daemon.activePlayer).isEmpty && daemon.activePlayer.volume == 0)

            let single = CommandLine.arguments[3]
            prepare(single, 2, loop: false)
            let track = audioTracks(daemon.inactivePlayer).first!
            precondition(track.isEnabled, "muted preroll changed the candidate's track")
            commit(2)
            daemon.finalizeVideoPreparation(requestID: 2)
            let selected = daemon.activePlayer.currentItem
            precondition(!track.isEnabled && daemon.activePlayer.volume == 0)
            daemon.handle(command("setOutputActivity", request: 2, cohort: nil, active: false, activity: UUID()))
            setVolume(0.4)
            precondition(track.isEnabled && daemon.activePlayer.volume == 0)
            daemon.handle(command("setOutputActivity", request: 2, cohort: nil, active: true, activity: UUID()))
            precondition(track.isEnabled && daemon.activePlayer.volume == 0.4)
            setVolume(0)
            daemon.updateVideoLoopPolicy(true)
            precondition(track.isEnabled && daemon.activePlayer.volume == 0, "manual loop changed audio selection")
            daemon.updateVideoLoopPolicy(false)
            precondition(!track.isEnabled && daemon.activePlayer.currentItem === selected)

            prepare(single, 3, loop: true)
            let replica = audioTracks(daemon.inactivePlayer).first!
            commit(3)
            precondition(replica.isEnabled && track.isEnabled && daemon.inactivePlayer.volume == 0)
            daemon.cancelVideoPreparation(requestID: 3)
            precondition(daemon.activePlayer.currentItem === selected && !track.isEnabled)

            prepare(CommandLine.arguments[4], 4, loop: false)
            let alternate = audioTracks(daemon.inactivePlayer)
            let authoredSelection = alternate.map(\.isEnabled)
            precondition(alternate.count == 2 && authoredSelection.contains(true))
            commit(4)
            precondition(alternate.map(\.isEnabled) == authoredSelection && daemon.activePlayer.volume == 0)
            daemon.finalizeVideoPreparation(requestID: 4)

            prepare(single, 5, loop: false)
            let authoredDuration = daemon.inactivePlayer.currentItem!.duration.seconds
            precondition(abs(authoredDuration - 2) < 0.05, "fixture needs the audio tail past video")
            commit(5)
            daemon.finalizeVideoPreparation(requestID: 5)
            let ending = daemon.activePlayer.currentItem!
            precondition(audioTracks(daemon.activePlayer).first?.isEnabled == false)
            daemon.handle(command("resume", request: 5, cohort: nil))
            until { WallpaperDaemon.Slot.allCases.allSatisfy { daemon.videoSlot($0).endObservation == nil } }
            precondition(daemon.activePlayer.currentItem === ending
                && abs(daemon.activePlayer.currentTime().seconds - authoredDuration) < 0.05)
            print("video-selected-audio-pass")
            return
        }
        if selectedDownload != nil {
            let item = daemon.activePlayer.currentItem!
            precondition((item.asset as? AVURLAsset)?.url.standardizedFileURL == fixture.standardizedFileURL)
            let duration = CMTimeGetSeconds(item.duration)
            precondition(duration.isFinite && duration > 1 && duration <= 2.1)
            daemon.handle(command("resume", request: 1, cohort: cohortA))
            var lastTime = 0.0, loops = 0
            until {
                guard daemon.activeLayer.isReadyForDisplay else { return false }
                let seconds = CMTimeGetSeconds(daemon.activePlayer.currentTime())
                guard seconds.isFinite else { return false }
                if lastTime > duration * 0.8, seconds < duration * 0.2 { loops += 1 }
                lastTime = seconds
                return loops == 2
            }
            precondition(daemon.outputActivityAllowed && daemon.activePlayer.rate > 0)
            print("selected-video-playback loops=\(loops) duration=\(duration) layerReady=\(daemon.activeLayer.isReadyForDisplay)")
            return
        }
        // A candidate stamped against different geometry must roll back before
        // any window evidence can authorize its otherwise-ready output.
        let mismatched = UUID()
        daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill",
            shouldLoopCurrentItem: false, requestID: 91, cohortID: mismatched)
        until { daemon.videoPreparation?.isPrepared == true }
        let screenFrame = WallpaperDaemon.screen(for: daemon.displayID)!.frame
        daemon.videoPreparation?.targetScreenFrame = screenFrame.offsetBy(dx: 2, dy: 0)
        let beforeTopologyFailure = daemon.activePlayer.currentItem
        daemon.handle(command("commitVideo", request: 91, cohort: mismatched,
            generation: UInt64(daemon.switchToken), activation: UUID()))
        precondition(daemon.videoPreparation == nil && daemon.currentVideo?.cohortID == cohortA
            && daemon.activePlayer.currentItem === beforeTopologyFailure && !daemon.outputActivityAllowed)
        daemon.handle(command("setOutputActivity", request: 1, cohort: cohortA, active: true, activity: UUID()))
        // An uncommitted candidate has not acquired sound or a media clock.
        // Its cancellation must neither withdraw nor restore the retained grant.
        for revoked in [false, true] {
            let interrupted = UUID()
            daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill",
                shouldLoopCurrentItem: true, requestID: 101, cohortID: interrupted)
            until { daemon.videoPreparation?.isPrepared == true }
            precondition(daemon.inactivePlayer.rate == 0 && daemon.inactivePlayer.volume == 0)
            if revoked {
                daemon.handle(command("setOutputActivity", request: 1, cohort: cohortA, active: false, activity: UUID()))
            }
            daemon.handle(command("resume", request: 1, cohort: cohortA))
            let retained = daemon.activePlayer.currentItem
            daemon.handle(command("cancelVideoPreparation", request: 101, cohort: interrupted, generation: UInt64(daemon.switchToken)))
            precondition(daemon.currentVideo?.requestID == 1 && daemon.activePlayer.currentItem === retained
                && daemon.videoPreparation == nil && daemon.inactivePlayer.currentItem == nil
                && daemon.outputActivityAllowed == !revoked)
            if revoked {
                precondition(daemon.activePlayer.rate == 0 && daemon.activePlayer.volume == 0)
                daemon.handle(command("setOutputActivity", request: 1, cohort: cohortA, active: true, activity: UUID()))
            }
            let position = daemon.activePlayer.currentTime().seconds
            until { daemon.activePlayer.rate > 0 && daemon.activePlayer.volume > 0
                && abs(daemon.activePlayer.currentTime().seconds - position) > 0.05 }
            daemon.handle(command("pause", request: 1, cohort: cohortA))
        }
        let original = daemon.activePlayer.currentItem
        let originalLayer = daemon.activeLayer
        func spectrum(_ value: Float, action: String = "setSpectrumLevels") {
            let json = #"{"action":"\#(action)","spectrumEnabled":true,"spectrumLevels":[\#(value)]}"#
            daemon.handle(try! JSONDecoder().decode(DaemonCommand.self, from: Data(json.utf8)))
        }
        spectrum(0.4, action: "setSpectrumEnabled")
        let overlay = daemon.spectrumColumns.first!.bar
        precondition(overlay.opacity > 0)
        spectrum(0)
        let cohortB = UUID(), activationB = UUID()
        daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill", shouldLoopCurrentItem: true, requestID: 2, cohortID: cohortB)
        until { daemon.videoPreparation?.isPrepared == true }
        let generationB = UInt64(daemon.switchToken)
        precondition(daemon.currentVideo?.cohortID == cohortA && daemon.activePlayer.currentItem === original)
        let retained = daemon.videoSlot(daemon.activeSlot)
        let candidate = daemon.videoSlot(daemon.inactiveSlot)
        precondition(retained.player === daemon.activePlayer && retained.layer === originalLayer
            && candidate.player === daemon.inactivePlayer && candidate.layer === daemon.inactiveLayer)
        daemon.updateVideoLoopPolicy(false)
        precondition(retained.looper == nil && candidate.looper == nil
            && retained.player.items().count == 1 && candidate.player.items().count == 1)
        precondition(retained.endObservation?.reportsEnd == true && candidate.endObservation?.reportsEnd == true,
            "loop policy did not reach candidate and rollback slot")
        daemon.updateVideoLoopPolicy(true)
        precondition(retained.endObservation?.reportsEnd == false && candidate.endObservation?.reportsEnd == false)
        let activity = UUID()
        daemon.handle(command("setOutputActivity", request: 1, cohort: cohortA, active: false, activity: activity))
        precondition(!daemon.outputActivityAllowed && daemon.activePlayer.volume == 0)
        daemon.handle(command("commitVideo", request: 2, cohort: cohortB, generation: generationB, activation: activationB))
        precondition(originalLayer.opacity == 1 && daemon.activeLayer.zPosition > originalLayer.zPosition,
            "incoming fade must cover the full-strength outgoing picture")
        until { daemon.videoPreparation?.visibilityConfirmed == true }
        precondition(originalLayer.opacity == 0 && daemon.activeLayer.opacity == 1,
            "only the new picture should be visible before finalize")
        precondition(daemon.inactivePlayer.currentItem === original, "previous item released before finalize")
        spectrum(0.7)
        daemon.handle(command("cancelVideoPreparation", request: 2, cohort: cohortB, generation: generationB, activation: UUID()))
        precondition(daemon.currentVideo?.requestID == 2 && daemon.currentVideo?.cohortID == cohortB,
            "stale cancel affected candidate")
        precondition(daemon.spectrumColumns.first?.bar === overlay && overlay.opacity > 0,
            "switching or a stale media cancellation discarded current overlay levels")
        spectrum(0)
        precondition(overlay.opacity == 0 && daemon.spectrumColumns.allSatisfy { $0.cap.opacity == 0 })
        let clearedAt = daemon.lastSpectrumPresentationAt
        spectrum(-0.0)
        precondition(daemon.lastSpectrumPresentationAt == clearedAt,
            "after switching the second silence frame still needs no presentation work")
        daemon.handle(command("cancelVideoPreparation", request: 2, cohort: cohortB, generation: generationB, activation: activationB))
        precondition(daemon.currentVideo?.requestID == 1 && daemon.currentVideo?.cohortID == cohortA
            && daemon.activePlayer.currentItem === original)
        precondition(originalLayer.opacity == 1 && daemon.inactiveLayer.opacity == 0)
        precondition(retained.player === daemon.activePlayer && retained.endObservation?.reportsEnd == false
            && candidate.player.currentItem == nil && candidate.looper == nil && candidate.endObservation == nil,
            "rollback must only retire the candidate's playback resources")
        precondition(!daemon.outputActivityAllowed && daemon.activePlayer.volume == 0)
        daemon.handle(command("setOutputActivity", request: 1, cohort: cohortA, active: true, activity: UUID()))
        precondition(daemon.outputActivityAllowed && daemon.activePlayer.rate == 0, "restore overwrote paused policy")
        spectrum(0.6)
        precondition(daemon.spectrumColumns.first?.bar === overlay && overlay.opacity > 0,
            "retained video must receive new levels after rollback")
        let cohortC = UUID()
        daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill", shouldLoopCurrentItem: true, requestID: 3, cohortID: cohortC)
        daemon.handle(command("cancelVideoPreparation", request: 3, cohort: cohortC, activation: UUID()))
        precondition(daemon.videoPreparation == nil && daemon.currentVideo?.requestID == 1, "early cancel lost retained slot")
        let cohortD = UUID(), activationD = UUID()
        daemon.play(videoPath: fixture.path, framePath: nil, fillMode: "aspectFill", shouldLoopCurrentItem: true, requestID: 4, cohortID: cohortD)
        until { daemon.videoPreparation?.isPrepared == true }
        let generationD = UInt64(daemon.switchToken)
        daemon.window.alphaValue = 0.2
        daemon.handle(command("commitVideo", request: 4, cohort: cohortD, generation: generationD, activation: activationD))
        until { daemon.videoPreparation == nil }
        precondition(daemon.currentVideo?.requestID == 1 && daemon.activePlayer.currentItem === original,
            "low-alpha timeout destroyed retained output")
        precondition(!daemon.outputActivityAllowed)
        daemon.handle(command("cancelVideoPreparation", request: 4, cohort: cohortD, generation: generationD, activation: activationD))
        daemon.window.alphaValue = 1
        print("video-visible-cancellation-pass")
    }
}
