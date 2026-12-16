import AppKit
import Foundation

func endpointFixtureTicket(_ kind: WallpaperRuntimeKind) -> PlaybackSwitchTicket { .init(epoch: 1, id: UUID(), runtime: kind) }
func endpointFixtureEvidence(display: UInt32, window: UInt32 = 10, pid: Int32) -> PlaybackSurfaceVisibility.Evidence {
    let rect = PlaybackSurfaceVisibility.Rect(CGRect(x: 0, y: 0, width: 200, height: 100))
    return .init(displayID: display, windowID: window, expectedPID: pid, expectedLevel: 2,
        displayExists: true, localFrame: rect, screenFrame: rect, displayFrame: rect,
        localLevel: 2, localAlpha: 1, visible: true, miniaturized: false, onActiveSpace: true,
        serverPID: pid, serverFrame: rect, serverLevel: 2, serverAlpha: 1, onscreen: true)
}

@MainActor
func checkMixedVideoDisplayScope() throws {
    for mode in ["cold", "rollback", "handoff", "stale-scope", "exit-before-cancel", "cancel-before-exit"] {
        let engine = WallpaperEngine()
        let host = WebDaemonHostAdapter(spectrumDelivery: .init())
        engine.dedicatedWebHostAdapter = host
        host.eventHandler = { [weak engine] event in engine?.handleWebHostEvent(event) }
        let path = "/controlled-scope.mp4"
        var endpoints: [UUID: PlaybackSwitchEndpoint] = [:]
        var transaction = PlaybackSwitchTransaction()
        var failures: [PlaybackSwitchTicket] = []
        engine.videoDisplays = displaySamples([1])
        func apply(_ effects: [PlaybackSwitchTransaction.Effect]) {
            for effect in effects {
                switch effect {
                case let .activate(selection): endpoints[selection.executionID!]!.activate()
                case let .cancel(barrier, selection):
                    if let id = selection.executionID {
                        endpoints[id]!.cancel { apply(transaction.cancelled(barrier)) }
                    } else { engine.cancelSwitch(ticket: selection.ticket) { apply(transaction.cancelled(barrier)) } }
                case let .output(activity):
                    endpoints[activity.executionID]!.setOutputActive(activity.active) { apply(transaction.activityCompleted(activity, succeeded: $0)) }
                case let .handoff(barrier, old, replacement):
                    endpoints[old.executionID!]!.retire(replacement.ticket) { apply(transaction.retired(barrier)) }
                case let .finalize(selection): endpoints[selection.executionID!]!.finalize()
                case let .failed(ticket, _): failures.append(ticket)
                default: break
                }
            }
        }
        engine.switchPrepared = { ticket, endpoint in
            endpoints[endpoint.id] = endpoint
            apply(transaction.prepared(ticket, executionID: endpoint.id))
        }
        engine.switchVisible = { ticket, id in apply(transaction.visible(ticket, executionID: id)) }
        engine.switchFailed = { ticket, reason in apply(transaction.failed(ticket, reason: reason)) }
        host.switchPrepared = engine.switchPrepared
        host.switchVisible = engine.switchVisible
        func screen(_ ids: [UInt32]) {
            engine.nextDisplays = displaySamples(ids)
            engine.handleScreenParametersChanged()
        }
        func videoEvent(_ type: String, _ execution: WallpaperEngine.VideoSwitchExecution,
                        _ peer: WallpaperEngine.DisplayDaemonSession) -> DaemonEvent {
            var value = DaemonEvent(type: type, displayID: peer.displayID, requestID: execution.requests[peer.displayID],
                                     message: nil, videoPath: path, contentKind: "video")
            value.cohortID = execution.id
            value.activationID = execution.activationID
            value.preparationGeneration = 1
            value.visibility = [endpointFixtureEvidence(display: peer.displayID, pid: peer.process.processIdentifier)]
            return value
        }
        let (ticket, _) = transaction.begin(.video)
        engine.prepareVideoSwitch(.init(path: path), ticket: ticket, multiDisplayEnabled: false,
                                  videoFillMode: "fit", shouldLoopCurrentItem: false)
        let old = engine.videoCandidate!, peer = old.sessions[1]!
        if mode == "cold" {
            screen([2])
            precondition(failures == [ticket] && engine.activeVideoExecution == nil && engine.videoCandidate == nil
                && engine.currentPlaybackContentKind != .video && !transaction.retirements.values.contains { $0.ticket == ticket })
            do {
                // The old path must not admit a synthetic recovery ticket.
                var cancelled = videoEvent("cancelled", old, peer); cancelled.preparationGeneration = nil
                try engine.consumeDaemonEvents(from: DaemonNewlineJSON.encode(cancelled), for: peer)
                screen([1,2])
                precondition(engine.videoCandidate == nil && engine.videoExecutions.isEmpty)
            }
            continue
        }
        engine.videoDidPrepare(videoEvent("prepared", old, peer), session: peer)
        engine.videoDidBecomeVisible(videoEvent("ready", old, peer), session: peer)
        precondition(old.finalized && engine.currentPlaybackContentKind == .video && engine.currentContentPath == path && engine.activeVideoExecution === old)
        let (webTicket, _) = transaction.begin(.web)
        let req = WallpaperEngine.WebWallpaperLaunchRequest(id: UUID(), entryURL: URL(fileURLWithPath: "/controlled-web"),
            rootURL: URL(fileURLWithPath: "/"), propertiesJSON: "{}", source: .steamWorkshop,
            recordID: "controlled-web", language: "zh", runtimeProfile: .standard, multiDisplayEnabled: true)
        host.prepareSwitch(ticket: webTicket, request: req,
            runtimeState: .init(paused: false, volume: 0.8, playbackRate: 1, spectrumLevels: nil))
        let next = host.candidate!
        if mode == "rollback" {
            engine.setFillMode("aspectFill")
            engine.setLoopCurrentItem(true)
            engine.updatePreparedVideoDisplayScope(true)
            engine.updateWebDisplayConfiguration(multiDisplayEnabled: false)
            // Changing settings while Web has a candidate must not mutate
            // active A until that attempted selection settles.
            precondition(!old.multiDisplayEnabled && !next.request.multiDisplayEnabled)
            screen([1,2])
            precondition(engine.videoCandidate == nil)
            apply(transaction.failed(webTicket, reason: "controlled launch failure"))
            next.transport.end()
            precondition(failures == [webTicket] && transaction.pending == nil)
            engine.applyActiveVideoDisplayScope(true, executionID: old.id)
            let recovery = engine.videoCandidate!
            precondition(recovery.ticket == ticket && recovery.id != old.id
                && Set(recovery.sessions.keys) == [1,2] && recovery.sessions[1] === peer && old.multiDisplayEnabled
                && recovery.fillMode == "aspectFill" && recovery.shouldLoop)
            continue
        }
        host.receive(.hello, from: next)
        host.receive(.preparationCohort(.init(generation: 1, surfaces: [
            .init(displayID: 1, surfaceID: UUID(), navigationGeneration: 1, windowID: 10)
        ])), from: next)
        let control = try JSONDecoder().decode(DaemonCommand.self, from: peer.transport.sent.last!)
        var ack = videoEvent("outputActivityChanged", old, peer)
        ack.activityID = control.activityID; ack.outputActive = false
        engine.videoDidChangeOutputActivity(ack, session: peer)
        precondition(next.activationSent)
        host.receive(.activationConfirmed(next.activationIdentity!,
            [endpointFixtureEvidence(display: 1, pid: next.transport.process.processIdentifier)]), from: next)
        precondition(old.retired && engine.activeVideoExecution === old && engine.currentPlaybackContentKind == .video && engine.currentContentPath == path && host.active == nil)
        if mode == "exit-before-cancel" || mode == "cancel-before-exit" {
            screen([2])
            let recovery = engine.videoCandidate!, newPeer = recovery.sessions[2]!
            precondition(recovery.ticket == ticket && recovery.id != old.id)
            if mode == "exit-before-cancel" { peer.transport.end() }
            engine.videoDidPrepare(videoEvent("prepared", recovery, newPeer), session: newPeer)
            precondition(recovery.cancelling && engine.videoCandidate == nil && !recovery.activated)
            engine.videoDidCancel(videoEvent("cancelled", recovery, newPeer), session: newPeer)
            if mode == "cancel-before-exit" { peer.transport.end() }
            newPeer.transport.end()
            precondition(host.active === next && engine.currentPlaybackContentKind == .web
                && engine.videoExecutions.isEmpty && engine.displaySessions.isEmpty
                && !peer.process.isRunning && !newPeer.process.isRunning)

            screen([3, 4])
            let (later, _) = transaction.begin(.video)
            engine.prepareVideoSwitch(.init(path: "/later"), ticket: later, multiDisplayEnabled: false,
                videoFillMode: "fit", shouldLoopCurrentItem: false)
            let laterVideo = engine.videoCandidate!
            let targetFrame = engine.videoDisplays[0].frame
            let unaffectedDisplay = CGRect(x: 0, y: 0, width: 300, height: 100)
            engine.nextDisplays = [.init(id: 3, frame: targetFrame), .init(id: 4, frame: unaffectedDisplay)]
            engine.handleScreenParametersChanged()
            precondition(!laterVideo.cancelling && engine.videoCandidate === laterVideo
                && !failures.contains(later) && engine.activeVideoExecution == nil,
                "a retired Video cannot make an unrelated display invalidate a new intent")
            engine.nextDisplays = [.init(id: 3, frame: targetFrame.insetBy(dx: 1, dy: 0)), .init(id: 4, frame: unaffectedDisplay)]
            engine.handleScreenParametersChanged()
            precondition(laterVideo.cancelling && failures == [later] && host.active === next,
                "the candidate must still cancel if its target really changes")
            continue
        }
        if mode == "stale-scope" {
            // The existing behavior can still make an old-ticket attempt
            // before retirement completes; it cannot become Web or a new intent.
            screen([2])
            let recovery = engine.videoCandidate!
            precondition(recovery.ticket == ticket && recovery.id != old.id && Set(recovery.sessions.keys) == [2])
            engine.cancelVideoExecution(recovery, completion: {})
            let other = recovery.sessions[2]!
            var cancelled = videoEvent("cancelled", recovery, other); cancelled.preparationGeneration = nil
            engine.videoDidCancel(cancelled, session: other)
            precondition(engine.videoCandidate == nil)
        }
        peer.transport.end()
        precondition(engine.activeVideoExecution == nil && engine.currentPlaybackContentKind == .web && host.active === next)
        engine.updateWebDisplayConfiguration(multiDisplayEnabled: false)
        screen([3])
        precondition(engine.videoCandidate == nil && engine.videoExecutions.isEmpty
            && host.active === next && next.request.multiDisplayEnabled == false && failures.isEmpty)
    }
}

@main enum Harness {
    @MainActor static func main() throws {
        func videoEvent(_ type: String, _ execution: WallpaperEngine.VideoSwitchExecution,
                        _ session: WallpaperEngine.DisplayDaemonSession, prepared: Bool = true,
                        requestID: Int? = nil, videoPath: String? = nil) -> DaemonEvent {
            var event = DaemonEvent(type: type, displayID: session.displayID,
                requestID: requestID ?? execution.requests[session.displayID], message: nil, videoPath: videoPath, contentKind: "video")
            event.cohortID = execution.id; event.activationID = execution.activationID
            event.preparationGeneration = prepared ? 1 : nil
            event.visibility = [endpointFixtureEvidence(display: session.displayID, pid: session.process.processIdentifier)]
            return event
        }
        for mode in ["early", "resize", "remove", "exit", "reconnect", "newer", "headless", "scope-toggle", "scope-equivalent"] {
            let owner = WallpaperEngine()
            var transaction = PlaybackSwitchTransaction()
            let (oldTicket, _) = transaction.begin(.web)
            let oldID = UUID()
            _ = transaction.prepared(oldTicket, executionID: oldID)
            _ = transaction.visible(oldTicket, executionID: oldID)
            let (videoTicket, _) = transaction.begin(.video)
            var endpoints: [UUID: PlaybackSwitchEndpoint] = [:]
            var handoff: UUID?
            var failures: [PlaybackSwitchTicket] = []
            owner.playbackPaused = true
            func apply(_ effects: [PlaybackSwitchTransaction.Effect]) {
                for effect in effects {
                    switch effect {
                    case .activate(let selection):
                        endpoints[selection.executionID!]!.activate()
                    case .output(let activity):
                        if activity.executionID == oldID {
                            apply(transaction.activityCompleted(activity, succeeded: true))
                        } else {
                            endpoints[activity.executionID]!.setOutputActive(activity.active) { succeeded in
                                apply(transaction.activityCompleted(activity, succeeded: succeeded))
                            }
                        }
                    case .handoff(let barrier, let old, let new):
                        if old.executionID == oldID { handoff = barrier }
                        else {
                            endpoints[old.executionID!]!.retire(new.ticket) { apply(transaction.retired(barrier)) }
                        }
                    case .finalize(let selection):
                        endpoints[selection.executionID!]!.finalize()
                    default: break
                    }
                }
            }
            owner.switchPrepared = { ticket, endpoint in
                endpoints[endpoint.id] = endpoint
                apply(transaction.prepared(ticket, executionID: endpoint.id))
            }
            owner.switchVisible = { ticket, id in apply(transaction.visible(ticket, executionID: id)) }
            owner.switchFailed = { ticket, reason in
                failures.append(ticket)
                _ = transaction.failed(ticket, reason: reason)
            }
            owner.prepareVideoSwitch(.init(path: "/topology"), ticket: videoTicket, multiDisplayEnabled: true,
                videoFillMode: "fit", shouldLoopCurrentItem: true)
            let joining = owner.videoCandidate!
            let sessions = joining.sessions.values.sorted { $0.displayID < $1.displayID }
            for session in sessions { owner.videoDidPrepare(videoEvent("prepared", joining, session), session: session) }
            let visibleSessions = mode == "early" ? sessions.prefix(1) : sessions.prefix(2)
            for session in visibleSessions {
                owner.videoDidBecomeVisible(videoEvent("ready", joining, session), session: session)
            }
            func configure(_ ids: [UInt32], width: CGFloat = 200) {
                owner.nextDisplays = displaySamples(ids, width: width)
                owner.handleScreenParametersChanged()
            }
            if mode == "early" {
                configure([1])
                precondition(handoff == nil && failures == [videoTicket] && joining.cancelling)
                continue
            }
            precondition(handoff != nil && transaction.committed?.executionID == joining.id && !joining.finalized)
            switch mode {
            case "resize": configure([1, 2], width: 400)
            case "exit": sessions[1].transport.end()
            case "reconnect": configure([1]); configure([1, 2])
            case "headless": configure([])
            case "scope-toggle": owner.updatePreparedVideoDisplayScope(false)
            case "scope-equivalent":
                owner.updatePreparedVideoDisplayScope(false)
                owner.updatePreparedVideoDisplayScope(true)
            case "newer":
                configure([1])
                let (next, _) = transaction.begin(.video)
                owner.prepareVideoSwitch(.init(path: "/next"), ticket: next, multiDisplayEnabled: true,
                    videoFillMode: "fill", shouldLoopCurrentItem: false)
                precondition(owner.deferredVideoPreparation?.ticket == next)
            default: configure([1])
            }
            precondition(owner.videoCandidate === joining && !joining.cancelling && failures.isEmpty,
                "display change cancelled fully visible Video still waiting for retirement")
            apply(transaction.retired(handoff!))
            precondition(owner.activeVideoExecution === joining && joining.finalized)
            if mode == "resize" || mode == "scope-equivalent" {
                precondition(owner.videoCandidate == nil, "geometry alone rebuilt the video")
                continue
            }
            if mode == "headless" {
                precondition(owner.videoCandidate == nil && failures.isEmpty)
                configure([1])
            }
            let replacement = owner.videoCandidate!
            precondition(replacement.requests[1] != joining.requests[1])
            let expectedDisplays = mode == "scope-toggle" ? [UInt32(1)] : owner.videoDisplays.map(\.id)
            precondition(Set(replacement.sessions.keys) == Set(expectedDisplays))
            if mode == "newer" {
                precondition(replacement.path == "/next" && replacement.ticket == transaction.pending?.selection.ticket)
            } else {
                precondition(replacement.ticket == videoTicket && replacement.path == joining.path
                    && replacement.fillMode == "fit" && replacement.shouldLoop)
                let session = replacement.sessions[1]!
                let command = try JSONDecoder().decode(DaemonCommand.self, from: Data(session.transport.sent.last!.dropLast()))
                precondition(command.action == "pause")
            }
            if mode == "exit" {
                precondition(replacement.sessions[2] !== sessions[1], "dead helper was reused")
            }
            if mode == "remove" {
                let shared = sessions[0]
                owner.videoDidPrepare(videoEvent("prepared", replacement, shared), session: shared)
                for session in sessions {
                    let sent = try JSONDecoder().decode(DaemonCommand.self, from: Data(session.transport.sent.last!.dropLast()))
                    precondition(sent.action == "setOutputActivity" && sent.outputActive == false)
                    var event = videoEvent("outputActivityChanged", joining, session)
                    event.activityID = sent.activityID
                    event.outputActive = false
                    owner.videoDidChangeOutputActivity(event, session: session)
                }
                owner.videoDidBecomeVisible(videoEvent("ready", replacement, shared), session: shared)
                precondition(transaction.committed?.executionID == replacement.id && !replacement.finalized)
                precondition(sessions[1].transport.stopRequested && !shared.transport.stopRequested)
                sessions[1].transport.end()
                precondition(owner.activeVideoExecution === replacement && replacement.finalized
                    && owner.videoCandidate == nil && transaction.retirements.isEmpty
                    && shared.latestFinalizedPlayRequestID == replacement.requests[1] && !shared.transport.stopRequested)
            }
        }
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("prepared-path-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let a = root.appendingPathComponent("a.mp4"), b = root.appendingPathComponent("b.mp4")
            let alias = root.appendingPathComponent("alias.mp4")
            try Data([1]).write(to: a); try Data([2]).write(to: b)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: a)
            let owner = WallpaperEngine()
            var endpoint: PlaybackSwitchEndpoint?, visible = false
            owner.switchPrepared = { _, value in endpoint = value }
            owner.switchVisible = { _, _ in visible = true }
            owner.prepareVideoSwitch(.init(path: alias.path), ticket: endpointFixtureTicket(.video), multiDisplayEnabled: true,
                videoFillMode: "fill", shouldLoopCurrentItem: false)
            let execution = owner.videoCandidate!, sessions = execution.sessions.values.sorted { $0.displayID < $1.displayID }
            let first = sessions[0]
            precondition(owner.normalizedPathCalls == 1)
            let capturedPath = a.resolvingSymlinksInPath().standardizedFileURL.path
            precondition(execution.path == capturedPath)
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b)
            func consume(_ event: DaemonEvent, _ session: WallpaperEngine.DisplayDaemonSession) throws {
                owner.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event), for: session)
            }
            var rejected = videoEvent("prepared", execution, first)
            rejected.cohortID = UUID(); try consume(rejected, first)
            rejected = videoEvent("prepared", execution, first, requestID: first.nextRequestID + 100)
            try consume(rejected, first)
            rejected = videoEvent("prepared", execution, first)
            rejected.preparationGeneration = nil; try consume(rejected, first)
            let otherSession = WallpaperEngine.DisplayDaemonSession(displayID: first.displayID,
                transport: .init(executableURL: URL(fileURLWithPath: "/unused"), arguments: []))
            try consume(videoEvent("prepared", execution, first), otherSession)
            let otherDisplay = owner.ensureSession(for: 999)!
            try consume(videoEvent("prepared", execution, otherDisplay), otherDisplay)
            execution.cancelling = true
            try consume(videoEvent("prepared", execution, first), first)
            execution.cancelling = false
            precondition(execution.generations.isEmpty && endpoint == nil,
                "foreign cohort/request/session/display or cancelled preparation was adopted")
            for (index, session) in sessions.enumerated() {
                let event = videoEvent("prepared", execution, session,
                    videoPath: index == 0 ? nil : "/unrelated-diagnostic-path")
                try consume(event, session)
            }
            precondition(endpoint != nil && owner.normalizedPathCalls == 1 && execution.path == capturedPath,
                "prepared payload path caused IO, rejected readiness or replaced the execution authority")
            endpoint!.activate()
            var wrongGeneration = videoEvent("ready", execution, first)
            wrongGeneration.preparationGeneration = 2
            try consume(wrongGeneration, first)
            precondition(execution.visibleDisplays.isEmpty && !visible)
            for session in sessions {
                try consume(videoEvent("ready", execution, session), session)
            }
            precondition(visible && execution.path == capturedPath && owner.normalizedPathCalls == 1)
            endpoint!.finalize()
            precondition(owner.currentContentPath == capturedPath)
        }
        do {
            let owner = WallpaperEngine()
            owner.videoDisplays = displaySamples([1])
            let videoTicket = endpointFixtureTicket(.video)
            owner.prepareVideoSwitch(.init(path: "/single-screen"), ticket: videoTicket, multiDisplayEnabled: true,
                videoFillMode: "fit", shouldLoopCurrentItem: true)
            let active = owner.videoCandidate!
            let primary = active.sessions[1]!
            var endpoint: PlaybackSwitchEndpoint?
            owner.switchPrepared = { _, value in endpoint = value }
            owner.videoDidPrepare(videoEvent("prepared", active, primary), session: primary)
            endpoint?.activate()
            owner.videoDidBecomeVisible(videoEvent("ready", active, primary), session: primary)
            precondition(owner.activeVideoExecution === active)
            owner.applyActiveVideoDisplayScope(false, executionID: active.id)
            precondition(!active.multiDisplayEnabled && owner.videoCandidate == nil,
                "a single-screen display-scope change must keep the original Video")
            owner.videoDisplays = displaySamples([1, 2])
            owner.applyActiveVideoDisplayScope(true, executionID: UUID())
            precondition(owner.videoCandidate == nil)
            owner.applyActiveVideoDisplayScope(true, executionID: active.id)
            let replacement = owner.videoCandidate!
            precondition(replacement.ticket == videoTicket && Set(replacement.sessions.keys) == [1, 2])
            owner.applyActiveVideoDisplayScope(true, executionID: active.id)
            precondition(owner.videoCandidate === replacement)
        }

        let engine = WallpaperEngine()
        engine.playbackPaused = true
        var videoEndpoints: [UUID: PlaybackSwitchEndpoint] = [:], videoVisible: [UUID] = []
        engine.switchPrepared = { _, endpoint in videoEndpoints[endpoint.id] = endpoint }
        engine.switchVisible = { _, id in videoVisible.append(id) }
        engine.switchFailed = { _, _ in }
        func prepareVideo(_ path: String) -> WallpaperEngine.VideoSwitchExecution {
            engine.prepareVideoSwitch(.init(path: path), ticket: endpointFixtureTicket(.video), multiDisplayEnabled: true,
                videoFillMode: "fill", shouldLoopCurrentItem: false)
            return engine.videoCandidate!
        }
        func preparedVideo(_ execution: WallpaperEngine.VideoSwitchExecution) {
            for session in execution.sessions.values {
                engine.consumeDaemonEvents(from: try! DaemonNewlineJSON.encode(videoEvent("prepared", execution, session)), for: session)
            }
        }
        func visibleVideo(_ execution: WallpaperEngine.VideoSwitchExecution) {
            for session in execution.sessions.values {
                engine.consumeDaemonEvents(from: try! DaemonNewlineJSON.encode(videoEvent("ready", execution, session)), for: session)
            }
        }
        let a = prepareVideo("/A")
        for session in a.sessions.values {
            let fields = Set(Mirror(reflecting: session).children.compactMap(\.label))
            precondition(fields.contains("nextRequestID") && fields.contains("latestFinalizedPlayRequestID"))
            precondition(!fields.contains("latestPreparedPlayRequestID") && !fields.contains("latestCommittedPlayRequestID"))
            let diagnostics: Set<String> = ["launched", "latestRequestedPlayRequestID", "latestAcceptedPlayRequestID", "latestReadyPlayRequestID"]
#if DEBUG
            precondition(diagnostics.isSubset(of: fields))
            precondition(session.latestRequestedPlayRequestID == a.requests[session.displayID]
                && session.latestAcceptedPlayRequestID == nil && session.latestReadyPlayRequestID == nil && !session.launched)
#else
            precondition(diagnostics.isDisjoint(with: fields), "Release retained diagnostic session storage")
#endif
            let requests = a.requests
            let sent = session.transport.sent.count
            let launched = DaemonEvent(type: "launched", displayID: session.displayID,
                requestID: nil, message: nil, videoPath: nil, contentKind: nil)
            let staleAccepted = DaemonEvent(type: "accepted", displayID: session.displayID,
                requestID: session.nextRequestID + 1, message: nil, videoPath: a.path, contentKind: "video")
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(launched)
                + DaemonNewlineJSON.encode(staleAccepted), for: session)
#if DEBUG
            precondition(session.launched && session.latestAcceptedPlayRequestID == nil)
#endif
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(videoEvent("accepted", a, session)), for: session)
#if DEBUG
            precondition(session.latestAcceptedPlayRequestID == a.requests[session.displayID])
#endif
            precondition(a.requests == requests && a.generations.isEmpty && a.visibleDisplays.isEmpty
                && engine.videoCandidate === a && videoEndpoints.isEmpty && videoVisible.isEmpty
                && session.transport.sent.count == sent, "diagnostic events changed real playback state")
        }
        preparedVideo(a)
        for session in a.sessions.values {
            let command = try JSONDecoder().decode(DaemonCommand.self, from: Data(session.transport.sent.last!.dropLast()))
            precondition(command.action == "pause", "new Video request lost current user pause")
        }
        precondition(videoEndpoints.count == 1 && !a.activated && engine.currentContentPath == nil)
        let endpointA = videoEndpoints[a.id]!
        endpointA.activate(); visibleVideo(a)
#if DEBUG
        precondition(a.sessions.values.allSatisfy { $0.latestReadyPlayRequestID == a.requests[$0.displayID] })
#endif
        precondition(videoVisible == [a.id] && engine.currentContentPath == nil)
        endpointA.finalize(); precondition(engine.currentContentPath == "/A")
        let b = prepareVideo("/B"); preparedVideo(b)
        precondition(engine.currentContentPath == "/A", "preparation overwrote committed Video facts")
        let endpointB = videoEndpoints[b.id]!
        endpointB.activate(); visibleVideo(b)
        let queuedVideoTicket = endpointFixtureTicket(.video)
        engine.prepareVideoSwitch(.init(path: "/queued"), ticket: queuedVideoTicket,
            multiDisplayEnabled: true, videoFillMode: "fill", shouldLoopCurrentItem: false)
        precondition(engine.videoCandidate === b && engine.deferredVideoPreparation?.ticket == queuedVideoTicket && !b.cancelling)
        var queueCancelled = false
        engine.cancelSwitch(ticket: queuedVideoTicket) { queueCancelled = true }
        precondition(queueCancelled && engine.deferredVideoPreparation == nil && engine.videoCandidate === b)
        var sameTypeRetired = false
        endpointA.retire(nil) { sameTypeRetired = true }
        precondition(sameTypeRetired)
        endpointB.finalize()
        precondition(engine.currentContentPath == "/B")
        precondition(engine.displaySessions.count == 2 && engine.displaySessions.values.allSatisfy { !$0.transport.stopRequested },
            "old same-kind retire stopped the successor's shared helper")
        let c = prepareVideo("/C"); var cancelled = false
        engine.cancelSwitch(ticket: c.ticket) { cancelled = true }
        precondition(!cancelled)
        let d = prepareVideo("/D")
        for session in c.sessions.values {
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(videoEvent("cancelled", c, session, prepared: false)), for: session)
        }
        precondition(cancelled && engine.videoCandidate === d && engine.currentContentPath == "/B")
        visibleVideo(c); precondition(engine.currentContentPath == "/B")
        var videoActivity: Bool? = nil
        endpointB.setOutputActive(false) { videoActivity = $0 }
        for session in b.sessions.values {
            let command = try JSONDecoder().decode(DaemonCommand.self, from: Data(session.transport.sent.last!.dropLast()))
            var ack = videoEvent("outputActivityChanged", b, session)
            ack.activityID = command.activityID; ack.outputActive = false
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(ack), for: session)
        }
        precondition(videoActivity == true && engine.playbackPaused)

        func prepareEarlyVideo(_ owner: WallpaperEngine, _ path: String) -> WallpaperEngine.VideoSwitchExecution {
            owner.prepareVideoSwitch(.init(path: path), ticket: endpointFixtureTicket(.video), multiDisplayEnabled: false,
                videoFillMode: "fill", shouldLoopCurrentItem: false)
            return owner.videoCandidate!
        }
        let failedEngine = WallpaperEngine()
        failedEngine.videoDisplays = displaySamples([1])
        let failed = prepareEarlyVideo(failedEngine, "/failed")
        let failedSession = failed.sessions[1]!
        var failures = 0
        failedEngine.switchFailed = { candidate, message in
            precondition(candidate == failed.ticket && message == "cannot decode")
            failures += 1
        }
        var failure = DaemonEvent(type: "failed", displayID: 1,
            requestID: failed.requests[1], message: "cannot decode", videoPath: failed.path, contentKind: "video")
        failure.cohortID = UUID()
        failedEngine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(failure), for: failedSession)
        precondition(failures == 0 && !failed.cancelling, "unowned failure changed current playback")
        failure.cohortID = failed.id
        failedEngine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(failure), for: failedSession)
        precondition(failures == 1 && failed.cancelling)
        failedEngine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(
            videoEvent("cancelled", failed, failedSession, prepared: false)), for: failedSession)
        precondition(failedEngine.videoCandidate == nil && failedSession.transport.stopRequested)
        failedSession.transport.end()

        let orphanEngine = WallpaperEngine()
        orphanEngine.videoDisplays = displaySamples([1])
        let orphan = prepareEarlyVideo(orphanEngine, "/orphan")
        let orphanSession = orphan.sessions[1]!
        var orphanCancelled = false
        orphanEngine.cancelSwitch(ticket: orphan.ticket) { orphanCancelled = true }
        precondition(!orphanCancelled && !orphanSession.transport.stopRequested)
        orphanEngine.videoDidCancel(videoEvent("cancelled", orphan, orphanSession, prepared: false), session: orphanSession)
        precondition(orphanCancelled && orphanEngine.displaySessions.isEmpty && orphanSession.transport.stopRequested,
            "cancelled first candidate left an ownerless helper in the display table")
        precondition(orphanSession.process.isRunning, "cancellation ACK was mistaken for physical exit")
        orphanSession.transport.end()
        precondition(orphanEngine.displaySessions.isEmpty && orphanEngine.videoCandidate == nil)

        let retainedEngine = WallpaperEngine()
        retainedEngine.videoDisplays = displaySamples([1])
        var retainedEndpoint: PlaybackSwitchEndpoint?
        retainedEngine.switchPrepared = { _, endpoint in retainedEndpoint = endpoint }
        let retainedA = prepareEarlyVideo(retainedEngine, "/retained-A")
        let retainedSession = retainedA.sessions[1]!
        retainedEngine.videoDidPrepare(videoEvent("prepared", retainedA, retainedSession), session: retainedSession)
        retainedEndpoint!.activate()
        retainedEngine.videoDidBecomeVisible(videoEvent("ready", retainedA, retainedSession), session: retainedSession)
        retainedEndpoint!.finalize()
        let cancelledB = prepareEarlyVideo(retainedEngine, "/cancelled-B")
        retainedEngine.setFillMode("aspectFit")
        retainedEngine.setLoopCurrentItem(true)
        retainedEngine.cancelSwitch(ticket: cancelledB.ticket) {}
        retainedEngine.videoDidCancel(videoEvent("cancelled", cancelledB, retainedSession, prepared: false), session: retainedSession)
        precondition(retainedEngine.activeVideoExecution === retainedA
            && retainedEngine.displaySessions[1] === retainedSession && !retainedSession.transport.stopRequested,
            "cancelling B stopped the helper still owned by committed A")
        retainedEngine.nextDisplays = displaySamples([2])
        retainedEngine.handleScreenParametersChanged()
        let topologyRecovery = retainedEngine.videoCandidate!
        let topologyPlay = try JSONDecoder().decode(DaemonCommand.self,
            from: topologyRecovery.sessions[2]!.transport.sent.first!)
        precondition(topologyRecovery.ticket == retainedA.ticket && topologyRecovery.path == retainedA.path
            && topologyPlay.fillMode == "aspectFit" && topologyPlay.shouldLoopCurrentItem == true,
            "a screen change after B rolls back must use A's latest settings")

        let successorEngine = WallpaperEngine()
        successorEngine.videoDisplays = displaySamples([1])
        let obsoleteB = prepareEarlyVideo(successorEngine, "/obsolete-B")
        successorEngine.cancelSwitch(ticket: obsoleteB.ticket) {}
        let successorC = prepareEarlyVideo(successorEngine, "/successor-C")
        let successorSession = successorC.sessions[1]!
        successorEngine.videoDidCancel(videoEvent("cancelled", obsoleteB, successorSession, prepared: false), session: successorSession)
        precondition(successorEngine.videoCandidate === successorC
            && successorEngine.displaySessions[1] === successorSession && !successorSession.transport.stopRequested,
            "late B cancellation stopped the helper now owned by C")

        for mode in ["exit", "failed", "launch", "survivor", "no-display"] {
            let owner = WallpaperEngine()
            owner.nextDisplays = displaySamples([1, 2])
            var endpoint: PlaybackSwitchEndpoint?
            var losses: [PlaybackSwitchTicket] = []
            owner.switchPrepared = { _, value in endpoint = value }
            owner.switchFailed = { _, _ in }
            owner.switchLost = { ticket, _ in
                losses.append(ticket)
                endpoint?.retire(nil) {}
            }
            let ticket = endpointFixtureTicket(.video)
            owner.prepareVideoSwitch(.init(path: "/recover"), ticket: ticket,
                multiDisplayEnabled: true, videoFillMode: "fit", shouldLoopCurrentItem: true)
            let active = owner.videoCandidate!
            for session in active.sessions.values {
                owner.videoDidPrepare(videoEvent("prepared", active, session), session: session)
            }
            endpoint!.activate()
            for session in active.sessions.values {
                owner.videoDidBecomeVisible(videoEvent("ready", active, session), session: session)
            }
            precondition(active.finalized && owner.activeVideoExecution === active)
            if mode == "launch" { DaemonProcessTransport.failNextStart = true }
            active.sessions[2]!.transport.end()
            if mode != "survivor" { active.sessions[1]!.transport.end() }
            owner.setFillMode("aspectFill")
            owner.setLoopCurrentItem(false)
            let deadline = Date().addingTimeInterval(1)
            while owner.videoCandidate == nil && losses.isEmpty && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            if mode == "launch" {
                precondition(losses == [ticket] && owner.activeVideoExecution == nil,
                    "a failed recovery launch left its physically absent committed output")
                continue
            }
            let recovery = owner.videoCandidate!
            precondition(recovery.ticket == ticket && recovery.id != active.id)
            let replacement = recovery.sessions[2]!
            precondition(replacement !== active.sessions[2])
            let retryPlay = try JSONDecoder().decode(DaemonCommand.self, from: replacement.transport.sent.first!)
            precondition(retryPlay.action == "play" && retryPlay.fillMode == "aspectFill"
                && retryPlay.shouldLoopCurrentItem == false, "scheduled recovery must read policy changed after helper exit")
            if mode == "no-display" { owner.nextDisplays = [] }
            if mode == "exit" { replacement.transport.end() }
            else {
                let event = videoEvent("failed", recovery, replacement)
                owner.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event), for: replacement)
            }
            precondition(losses.isEmpty && recovery.cancelling, "recovery had not settled its cancellation")
            for session in recovery.sessions.values where session.process.isRunning {
                let ack = videoEvent("cancelled", recovery, session, prepared: false)
                owner.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(ack), for: session)
            }
            precondition(recovery.retired)
            if mode == "survivor" || mode == "no-display" {
                precondition(losses.isEmpty && owner.activeVideoExecution === active)
                if mode == "survivor" {
                    precondition(owner.displaySessions[1] === active.sessions[1]
                        && !active.sessions[1]!.transport.stopRequested)
                }
            } else {
                precondition(losses == [ticket] && owner.activeVideoExecution == nil,
                    "exhausted recovery left a committed Video with no old helper")
                replacement.transport.end()
                precondition(losses == [ticket], "old exit repeated Video loss")
            }
        }

        try checkMixedVideoDisplayScope()
        try checkWebPlaybackSwitchEndpoints()

        print("playback-switch-endpoints-pass")
    }
}
