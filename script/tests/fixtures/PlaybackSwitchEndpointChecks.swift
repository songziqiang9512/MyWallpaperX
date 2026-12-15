
import AppKit
import Foundation
@main enum Harness {
    @MainActor static func main() throws {
        func ticket(_ kind: WallpaperRuntimeKind) -> PlaybackSwitchTicket { .init(epoch: 1, id: UUID(), runtime: kind) }
        func evidence(display: UInt32, window: UInt32 = 10, pid: Int32) -> PlaybackSurfaceVisibility.Evidence {
            let rect = PlaybackSurfaceVisibility.Rect(CGRect(x: 0, y: 0, width: 200, height: 100))
            return .init(displayID: display, windowID: window, expectedPID: pid, expectedLevel: 2,
                displayExists: true, localFrame: rect, screenFrame: rect, displayFrame: rect,
                localLevel: 2, localAlpha: 1, visible: true, miniaturized: false, onActiveSpace: true,
                serverPID: pid, serverFrame: rect, serverLevel: 2, serverAlpha: 1, onscreen: true)
        }
        func videoEvent(_ type: String, _ execution: WallpaperEngine.VideoSwitchExecution,
                        _ session: WallpaperEngine.DisplayDaemonSession, prepared: Bool = true,
                        requestID: Int? = nil, videoPath: String? = nil) -> DaemonEvent {
            var event = DaemonEvent(type: type, displayID: session.displayID,
                requestID: requestID ?? execution.requests[session.displayID], message: nil, videoPath: videoPath, contentKind: "video")
            event.cohortID = execution.id; event.activationID = execution.activationID
            event.preparationGeneration = prepared ? 1 : nil
            event.visibility = [evidence(display: session.displayID, pid: session.process.processIdentifier)]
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
                owner.nextDisplays = (ids, ids.map { _ in CGRect(x: 0, y: 0, width: width, height: 100) })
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
            let expectedDisplays = mode == "scope-toggle" ? [UInt32(1)] : owner.displayIDs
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
            owner.prepareVideoSwitch(.init(path: alias.path), ticket: ticket(.video), multiDisplayEnabled: true,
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
            owner.displayIDs = [1]
            let videoTicket = ticket(.video)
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
            owner.displayIDs = [1, 2]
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
            engine.prepareVideoSwitch(.init(path: path), ticket: ticket(.video), multiDisplayEnabled: true,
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
        let queuedVideoTicket = ticket(.video)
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
            owner.prepareVideoSwitch(.init(path: path), ticket: ticket(.video), multiDisplayEnabled: false,
                videoFillMode: "fill", shouldLoopCurrentItem: false)
            return owner.videoCandidate!
        }
        let failedEngine = WallpaperEngine()
        failedEngine.displayIDs = [1]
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
        orphanEngine.displayIDs = [1]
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
        retainedEngine.displayIDs = [1]
        var retainedEndpoint: PlaybackSwitchEndpoint?
        retainedEngine.switchPrepared = { _, endpoint in retainedEndpoint = endpoint }
        let retainedA = prepareEarlyVideo(retainedEngine, "/retained-A")
        let retainedSession = retainedA.sessions[1]!
        retainedEngine.videoDidPrepare(videoEvent("prepared", retainedA, retainedSession), session: retainedSession)
        retainedEndpoint!.activate()
        retainedEngine.videoDidBecomeVisible(videoEvent("ready", retainedA, retainedSession), session: retainedSession)
        retainedEndpoint!.finalize()
        let cancelledB = prepareEarlyVideo(retainedEngine, "/cancelled-B")
        retainedEngine.cancelSwitch(ticket: cancelledB.ticket) {}
        retainedEngine.videoDidCancel(videoEvent("cancelled", cancelledB, retainedSession, prepared: false), session: retainedSession)
        precondition(retainedEngine.activeVideoExecution === retainedA
            && retainedEngine.displaySessions[1] === retainedSession && !retainedSession.transport.stopRequested,
            "cancelling B stopped the helper still owned by committed A")

        let successorEngine = WallpaperEngine()
        successorEngine.displayIDs = [1]
        let obsoleteB = prepareEarlyVideo(successorEngine, "/obsolete-B")
        successorEngine.cancelSwitch(ticket: obsoleteB.ticket) {}
        let successorC = prepareEarlyVideo(successorEngine, "/successor-C")
        let successorSession = successorC.sessions[1]!
        successorEngine.videoDidCancel(videoEvent("cancelled", obsoleteB, successorSession, prepared: false), session: successorSession)
        precondition(successorEngine.videoCandidate === successorC
            && successorEngine.displaySessions[1] === successorSession && !successorSession.transport.stopRequested,
            "late B cancellation stopped the helper now owned by C")

        let adapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        var webEndpoints: [UUID: PlaybackSwitchEndpoint] = [:], webVisible: [UUID] = []
        var audioDemands: [Bool] = []
        adapter.eventHandler = { event in
            if case let .audioSpectrumDemandChanged(demand, _) = event { audioDemands.append(demand) }
        }
        adapter.switchPrepared = { _, endpoint in webEndpoints[endpoint.id] = endpoint }
        adapter.switchVisible = { _, id in webVisible.append(id) }
        func webLaunch(for session: WebDaemonHostAdapter.Session) -> WebDaemonLaunch {
            let envelope = try! JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: session.transport.sent[0])
            guard case let .launch(input) = envelope.payload else { fatalError("expected launch command") }
            return input
        }
        func checkFrameRateCommand(_ expected: Int?, to session: WebDaemonHostAdapter.Session) throws {
            let envelope = try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: session.transport.sent.last!)
            guard case let .runtime(.setFrameRateSuggestion(value)) = envelope.payload else {
                fatalError("expected a Web frame-rate control")
            }
            precondition(envelope.requestID == session.request.id && value == expected
                && session.state.frameRateSuggestion == expected, "Web control must preserve the request and its latest suggestion")
        }
        func prepareWeb(_ name: String, frameRateBeforeHello: Int? = nil) -> WebDaemonHostAdapter.Session {
            let request = WallpaperEngine.WebWallpaperLaunchRequest(id: UUID(), entryURL: URL(fileURLWithPath: "/" + name),
                rootURL: URL(fileURLWithPath: "/"), propertiesJSON: "{}", source: .steamWorkshop,
                recordID: name, language: "zh", runtimeProfile: .standard, multiDisplayEnabled: false,
                allowedNetworkHosts: ["prepared-author.example"])
            adapter.prepareSwitch(ticket: ticket(.web), request: request,
                runtimeState: .init(paused: false, volume: 0.8, playbackRate: 1, spectrumLevels: nil))
            let session = adapter.candidate!
            if let frameRateBeforeHello { adapter.handle(.setFrameRateSuggestion(frameRateBeforeHello)) }
            adapter.receive(.hello, from: session)
            let input = webLaunch(for: session)
            precondition(input.allowedNetworkHosts == ["prepared-author.example"]
                && session.request.allowedNetworkHosts == request.allowedNetworkHosts
                && input.state.frameRateSuggestion == frameRateBeforeHello,
                "hello uses prepared hosts and the latest frame-rate suggestion")
            return session
        }
        func preparedWeb(_ session: WebDaemonHostAdapter.Session) {
            adapter.receive(.host(.ready(requestID: session.request.id)), from: session)
            precondition(webEndpoints[session.executionID] == nil, "host ready authorized a product switch")
            adapter.receive(.preparationCohort(.init(generation: 1, surfaces: [
                .init(displayID: 1, surfaceID: UUID(), navigationGeneration: 1, windowID: 10)
            ])), from: session)
        }
        func visibleWeb(_ session: WebDaemonHostAdapter.Session) {
            adapter.receive(.activationConfirmed(session.activationIdentity!, [evidence(display: 1, pid: session.transport.process.processIdentifier)]), from: session)
        }
        let abandoned = prepareWeb("abandoned")
        adapter.receive(.host(.audioSpectrumDemandChanged(true, requestID: abandoned.request.id)), from: abandoned)
        adapter.updateAudioListening(false, recordID: abandoned.request.recordID!, silence: [0, 0])
        precondition(!adapter.audioSpectrumRequested && !abandoned.request.listensToAudio
            && !adapter.spectrumDelivery.webTargets.contains { $0.requestID == abandoned.request.id })
        let silenced = try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: abandoned.transport.sent.last!)
        if case let .runtime(.pushAudioSpectrum(levels)) = silenced.payload {
            precondition(levels == [0, 0] && silenced.requestID == abandoned.request.id)
        } else { preconditionFailure("the disabled request must receive one cleared snapshot") }
        adapter.updateAudioListening(true, recordID: abandoned.request.recordID!, silence: [0, 0])
        precondition(abandoned.request.listensToAudio && adapter.audioSpectrumRequested
            && adapter.spectrumDelivery.webTargets.contains { $0.requestID == abandoned.request.id })

        precondition(adapter.audioSpectrumRequested && audioDemands.last == true)
        adapter.cancelSwitch(ticket: abandoned.ticket) {}
        precondition(adapter.active == nil && adapter.candidate == nil
            && !adapter.audioSpectrumRequested && audioDemands.last == false,
            "last uncommitted Web cancellation retained shared audio capture")
        abandoned.transport.end()

        let wa = prepareWeb("WA", frameRateBeforeHello: 30); preparedWeb(wa)
#if DEBUG
        let measuresStartup = ProcessInfo.processInfo.arguments.contains("--mwx-debug-web-startup-report")
        precondition((wa.startupTiming != nil) == measuresStartup)
        precondition(wa.transport.arguments.contains("--mwx-debug-web-startup-timing") == measuresStartup)
        precondition(wa.startupTiming?.preparedCohortAcceptedAt != nil || !measuresStartup)
        precondition(wa.startupTiming?.launchEnqueuedAt != nil || !measuresStartup)
        precondition(wa.startupTiming?.activationSentAt == nil)
#endif
        adapter.receive(.host(.audioSpectrumDemandChanged(true, requestID: wa.request.id)), from: wa)
        let commandsBeforeOtherWork = wa.transport.sent.count
        adapter.updateAudioListening(false, recordID: "another-work", silence: [0])
        precondition(wa.request.listensToAudio && adapter.audioSpectrumRequested && wa.transport.sent.count == commandsBeforeOtherWork)
        let webA = webEndpoints[wa.executionID]!
        precondition(adapter.active == nil)
        webA.activate()
#if DEBUG
        let sentAt = wa.startupTiming?.activationSentAt
        precondition((sentAt != nil) == measuresStartup)
        webA.activate()
        precondition(wa.startupTiming?.activationSentAt == sentAt, "duplicate activation rewrote its event time")
        func startupObservationData(_ timing: WebDaemonStartupTimingObservation, requestID: UUID) throws -> Data {
            let observation = WebDaemonHostObservation(phase: "ready", currentRequest: 1,
                loopbacks: 0, monitors: 0, observers: 0, pointerTimer: 0, surfaces: 1,
                watchTimer: 0, watchers: 0, startupTiming: timing)
            return try DaemonNewlineJSON.encode(WebDaemonEnvelope(
                requestID: requestID, payload: WebDaemonEvent.observation(observation)))
        }
        let identity = wa.activationIdentity!
        let surfaceIdentity = wa.preparedCohort!.surfaces.first!
        let observedSurface = WebDaemonStartupSurfaceTimingObservation(displayID: surfaceIdentity.displayID,
            creationStartedAt: 2.5, surfaceID: surfaceIdentity.surfaceID,
            navigationGeneration: surfaceIdentity.navigationGeneration,
            creationCompletedAt: 3, loadIssuedAt: 3.5, readyObservedAt: 4, readySource: "didFinish")
        precondition(observedSurface.matching(surfaceIdentity) != nil)
        precondition(observedSurface.matching(.init(displayID: surfaceIdentity.displayID,
            surfaceID: UUID(), navigationGeneration: surfaceIdentity.navigationGeneration, windowID: 10)) == nil,
            "replaced surface inherited old preparation telemetry")
        precondition(observedSurface.matching(.init(displayID: surfaceIdentity.displayID,
            surfaceID: surfaceIdentity.surfaceID, navigationGeneration: surfaceIdentity.navigationGeneration + 1, windowID: 10)) == nil,
            "replacement document inherited old load/ready telemetry")
        let wrongActivation = WebDaemonStartupTimingObservation(
            identity: .init(generation: identity.generation, activationID: UUID()), activateReceivedAt: 1)
        adapter.consume(try startupObservationData(wrongActivation, requestID: wa.request.id), from: wa)
        precondition(wa.matchingChildStartupTiming == nil, "stale activation telemetry became matching evidence")
        var preparation = WebDaemonPreparationTimingObservation(launchReceivedAt: 2,
            generation: identity.generation, surfaces: wa.preparedCohort!.surfaces,
            hostReadyAt: 4, snapshotRequestedAt: 5, snapshotCompletedAt: 7,
            policyWaitStartedAt: 7.5, policyAcceptedAt: 8,
            surfaceTimings: [observedSurface])
        let producerTiming = WebDaemonStartupTimingObservation(identity: identity, activateReceivedAt: 10,
            nativePolicyAcceptedAt: 30, visibilityFirstConfirmedAt: 20,
            firstVisibilityRetryAt: 15, firstVisibilityRetryReason: "window-not-onscreen",
            preparation: preparation)
        preparation.snapshotCompletedAt = 999
        adapter.consume(try startupObservationData(producerTiming, requestID: wa.request.id), from: wa)
        precondition(!wa.visibilityConfirmed && webVisible.isEmpty, "diagnostics authorized a product switch")
        if measuresStartup {
            precondition(wa.matchingChildStartupTiming?.activateReceivedAt == 10
                && wa.matchingChildStartupTiming?.nativePolicyAcceptedAt == 30
                && wa.matchingChildStartupTiming?.visibilityFirstConfirmedAt == 20
                && wa.matchingChildStartupTiming?.firstVisibilityRetryAt == 15
                && wa.matchingChildStartupTiming?.firstVisibilityRetryReason == "window-not-onscreen",
                "IPC replaced producer times with receive time or forced media/visibility order")
            let transported = wa.matchingChildStartupTiming!.preparation!
            precondition(transported.generation == identity.generation
                && transported.surfaces == wa.preparedCohort!.surfaces
                && transported.launchReceivedAt == 2 && transported.snapshotCompletedAt == 7
                && transported.policyWaitStartedAt == 7.5 && transported.policyAcceptedAt == 8
                && transported.surfaceTimings.first?.loadIssuedAt == 3.5
                && transported.surfaceTimings.first?.readySource == "didFinish",
                "preparation snapshot lost cohort, producer time or ready semantics in transport")
        } else { precondition(wa.matchingChildStartupTiming == nil) }
        // Execute the actual initial-load, recovery and page-navigation writers.
        let producer = DedicatedWebWallpaperHostPlaceholderAdapter()
        producer.currentRequest = wa.request
        let producerSurface = DedicatedWebWallpaperHostPlaceholderAdapter.HostSurface(screenID: 1, webView: WKWebView())
        producer.surfaces[1] = producerSurface
        func seedCreation() {
            producer.debugStartupSurfaceTimings?[1] = .init(displayID: 1, creationStartedAt: 1,
                surfaceID: producerSurface.id, creationCompletedAt: 2)
        }
        seedCreation()
        producer.loadTrackedNavigation(on: producerSurface, request: wa.request,
            localEntryURL: wa.request.entryURL, stopCurrent: false) { precondition($0) }
        let firstNavigationGeneration = producer.navigationOwnershipByScreen[1]!.generation
        let firstIdentity = WebDaemonSurfaceIdentity(displayID: 1, surfaceID: producerSurface.id,
            navigationGeneration: firstNavigationGeneration, windowID: 10)
        precondition(producer.debugStartupSurfaceTimings?[1]?.loadIssuedAt != nil
            && producer.debugStartupSurfaceTimings?[1]?.matching(firstIdentity) != nil)
        precondition(producer.reloadTrackedNavigation(on: producerSurface, requestID: wa.request.id))
        precondition(producer.debugStartupSurfaceTimings?[1] == nil,
            "WebContent recovery retained initial document preparation times")
        seedCreation()
        producer.loadTrackedNavigation(on: producerSurface, request: wa.request,
            localEntryURL: wa.request.entryURL, stopCurrent: false) { precondition($0) }
        producer.readyScreenIDs.insert(1)
        precondition(producer.screenIDForStartedNavigation(WKNavigation(), webView: producerSurface.webView) == 1)
        precondition(producer.debugStartupSurfaceTimings?[1] == nil,
            "page navigation retained initial document preparation times")
        let invalidTelemetryAdapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        invalidTelemetryAdapter.prepareSwitch(ticket: ticket(.web), request: wa.request, runtimeState: wa.state)
        let invalidTelemetrySession = invalidTelemetryAdapter.candidate!
        invalidTelemetryAdapter.consume(try startupObservationData(producerTiming, requestID: UUID()),
            from: invalidTelemetrySession)
        precondition(invalidTelemetrySession.observation == nil && invalidTelemetryAdapter.candidate == nil,
            "wrong request telemetry bypassed normal protocol rejection")
#endif
        visibleWeb(wa)
        precondition(webVisible == [wa.executionID] && adapter.active == nil)
        webA.finalize(); precondition(adapter.active === wa)
        let wb = prepareWeb("WB"); var earlyCancelled = false
        adapter.cancelSwitch(ticket: wb.ticket) { earlyCancelled = true }
        precondition(!earlyCancelled && wb.transport.stopRequested && adapter.active === wa)
        wb.transport.end(); precondition(earlyCancelled && adapter.active === wa)
        let wc = prepareWeb("WC"); preparedWeb(wc)
        let webC = webEndpoints[wc.executionID]!
        webC.activate(); var webCancelled = false
        webC.cancel { webCancelled = true }
        adapter.receive(.activationCancelled(.init(generation: 1, activationID: UUID())), from: wc)
        precondition(!webCancelled)
        adapter.receive(.activationCancelled(wc.activationIdentity!), from: wc)
        precondition(webCancelled && adapter.active === wa)
        let wd = prepareWeb("WD"); preparedWeb(wd)
        adapter.receive(.host(.audioSpectrumDemandChanged(true, requestID: wd.request.id)), from: wd)
        let previousWDCmdCount = wd.transport.sent.count
        adapter.updateAudioListening(false, recordID: "WD", silence: [0])
        precondition(wa.request.listensToAudio && adapter.audioSpectrumRequested
            && Set(adapter.spectrumDelivery.webTargets.map(\.requestID)) == [wa.request.id],
            "disabling candidate audio must retain the active wallpaper's capture and destination")
        adapter.handle(.pushAudioSpectrum([0.4]))
        precondition(wa.state.spectrumLevels == [0.4] && wd.state.spectrumLevels == nil
            && wd.transport.sent.count == previousWDCmdCount + 1,
            "policy snapshots must not refill the opted-out request")
        adapter.updateAudioListening(true, recordID: "WD", silence: [0])
        precondition(Set(adapter.spectrumDelivery.webTargets.map(\.requestID)) == [wa.request.id, wd.request.id])
        let webD = webEndpoints[wd.executionID]!
        webD.activate(); visibleWeb(wd)
        let queuedWebTicket = ticket(.web)
        adapter.prepareSwitch(ticket: queuedWebTicket, request: wd.request, runtimeState: wd.state)
        precondition(adapter.candidate === wd && !wd.isCancelling && adapter.deferredPreparation?.ticket == queuedWebTicket)
        adapter.handle(.applyProperties(.init(requestID: wd.request.id, revision: 1,
            resourceRevision: 0, propertiesJSON: "{}", resourceGrants: [])))
        precondition(wd.request.propertyRevision == 0
            && adapter.propertyRequests(recordID: "WD", entryURL: nil).map(\.propertyRevision) == [1],
            "lookup and delivery both use the deferred input when an ID is repeated")
        var webQueueCancelled = false
        adapter.cancelSwitch(ticket: queuedWebTicket) { webQueueCancelled = true }
        precondition(webQueueCancelled && adapter.deferredPreparation == nil && adapter.candidate === wd)
        let editEngine = WallpaperEngine()
        editEngine.dedicatedWebHostAdapter = adapter
        editEngine.applyPlaybackPaused(true)
        let delayedTicket = ticket(.web)
        adapter.prepareSwitch(ticket: delayedTicket, request: wc.request, runtimeState: wd.state)
        let delayedTarget = editEngine.webPropertyRequests(recordID: "WC", entryURL: nil)
        precondition(delayedTarget.map(\.id) == [wc.request.id])
        editEngine.updateWebWallpaperProperties("{\"quality\":{\"value\":2}}",
            request: delayedTarget[0], resourceGrants: nil)
        precondition(adapter.deferredPreparation?.request.propertyRevision == 1
            && wa.request.propertyRevision == 0 && wd.request.propertyRevision == 0,
            "an edit of deferred WC modified a different Web request")
        editEngine.setPlaybackRate(1.6)
        editEngine.setVolume(83)
        editEngine.applyPlaybackPaused(false)
        editEngine.setPlaybackRate(1.25)
        editEngine.setVolume(31)
        adapter.handle(.setFrameRateSuggestion(60))
        try checkFrameRateCommand(60, to: wa)
        try checkFrameRateCommand(60, to: wd)
        precondition(adapter.active === wa && !wa.transport.stopRequested)
        var webRetired = false
        webA.retire(nil) { webRetired = true }
        precondition(!webRetired && wa.transport.stopRequested && adapter.candidate === wd && !wd.transport.stopRequested)
        wa.transport.end(); precondition(webRetired)
        precondition(adapter.audioSpectrumRequested && audioDemands.last == true,
            "retiring old Web withdrew the successor's live audio demand")
        editEngine.currentPlaybackContentKind = .web
        let holdingCommands = wd.transport.sent.count
        for enabled in [true, false, true] {
            editEngine.updateWebDisplayConfiguration(multiDisplayEnabled: enabled)
            precondition(adapter.candidate === wd && !wd.isCancelling && wd.transport.sent.count == holdingCommands
                && adapter.deferredPreparation?.request.multiDisplayEnabled == enabled,
                "display setting revoked the already visible Web candidate or missed the next request")
        }
        adapter.eventHandler = { event in
            if case .ready = event {
                precondition(adapter.activeRequest?.multiDisplayEnabled == true, "ready read stale display scope")
            }
        }
        webD.finalize(); precondition(adapter.active === wd)
        let finish = try wd.transport.sent.suffix(2).map {
            try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: $0).payload
        }
        guard case .finalize = finish[0], case .displays(true) = finish[1] else {
            fatalError("the existing window must finalize before applying its new display scope")
        }
        let delayed = adapter.candidate!
        precondition(delayed.ticket == delayedTicket && delayed.request.id == wc.request.id)
        editEngine.updateWebDisplayConfiguration(multiDisplayEnabled: false)
        precondition(adapter.candidate === delayed && delayed.transport.sent.isEmpty && !delayed.transport.stopRequested,
            "scope before hello restarted a process that had not launched content")
        adapter.receive(.hello, from: delayed)
        let delayedLaunch = webLaunch(for: delayed)
        precondition(!delayedLaunch.multiDisplayEnabled && delayedLaunch.state.frameRateSuggestion == 60,
            "delayed launch read its obsolete initial display scope or suggestion")
        precondition(!delayedLaunch.state.paused && delayedLaunch.state.playbackRate == 1.25
            && delayedLaunch.state.volume == 0.31,
            "delayed launch lost resume, the latest rate, or the latest volume during retirement")
        precondition(webLaunch(for: delayed).propertyRevision == 1
            && webLaunch(for: delayed).propertiesJSON?.contains("quality") == true)
        let liveTarget = editEngine.webPropertyRequests(recordID: "WC", entryURL: nil).first!
        editEngine.updateWebWallpaperProperties("{\"scale\":{\"value\":0.5}}",
            request: liveTarget, resourceGrants: nil)
        let envelope = try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: delayed.transport.sent.last!)
        guard case let .runtime(.applyProperties(update)) = envelope.payload else { fatalError("expected candidate property update") }
        precondition(envelope.requestID == delayed.request.id && update.revision == 2
            && update.propertiesJSON.contains("quality") && update.propertiesJSON.contains("scale"),
            "the live candidate receives the complete latest bag on its original process")
        adapter.cancelSwitch(ticket: delayedTicket) {}
        delayed.transport.end()
        var outputDone: Bool? = nil
        webD.setOutputActive(false) { outputDone = $0 }
        let activity = wd.outputActivityCompletions.keys.first!
        adapter.receive(.outputActivityChanged(activity, false), from: wd)
        precondition(outputDone == true && wd.state.volume == 0.8 && !wd.state.paused)
        outputDone = nil
        webD.setOutputActive(false) { outputDone = $0 }
        let deadline = Date().addingTimeInterval(2.2)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(wd.transport.stopRequested && outputDone == nil, "ACK timeout completed before actual exit")
        wd.transport.end(); precondition(outputDone == true)

        // A committed renderer can die while another page is preparing. Its
        // recovery input must survive that candidate and restart the same ticket
        // after cancellation; retiring the old endpoint revokes that recovery.
        let recoveryAdapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        let originalTicket = ticket(.web)
        let dead = WebDaemonHostAdapter.Session(request: wa.request, state: wa.state,
            transport: .init(executableURL: URL(fileURLWithPath: "/unused"), arguments: []),
            recoveryAttempt: 0, ticket: originalTicket)
        dead.committedAt = ProcessInfo.processInfo.systemUptime
        let selectedResource = WebWallpaperResourceGrant(kind: .file, url: URL(fileURLWithPath: "/external/selected.mp3"))
        dead.request.resourceGrants = [selectedResource]
        let propertyEngine = WallpaperEngine()
        propertyEngine.dedicatedWebHostAdapter = recoveryAdapter
        propertyEngine.currentPlaybackContentKind = .web
        propertyEngine.currentWebRequestID = dead.request.id
        recoveryAdapter.active = dead
        recoveryAdapter.prepareSwitch(ticket: ticket(.web), request: wd.request, runtimeState: wd.state)
        let preparing = recoveryAdapter.candidate!
        dead.transport.end(); recoveryAdapter.didExit(dead)
        precondition(recoveryAdapter.pendingRecovery?.session === dead && recoveryAdapter.candidate === preparing)
        recoveryAdapter.handle(.setFrameRateSuggestion(30))
        precondition(propertyEngine.webPropertyRequests(recordID: "WA", entryURL: nil).first?.resourceGrants == [selectedResource], "committed recovery input lost its authority snapshot")
        let unrelatedProperties = preparing.request.propertiesJSON
        let unrelatedGrants = preparing.request.resourceGrants
        propertyEngine.updateWebWallpaperProperties("{\"image\":{\"value\":\"\"}}", request: dead.request, resourceGrants: [])
        precondition(dead.request.resourceGrants.isEmpty && dead.request.resourceRevision == 1 && dead.request.propertyRevision == 1,
            "clear during didExit/pendingRecovery was discarded")
        precondition(preparing.request.propertiesJSON == unrelatedProperties && preparing.request.resourceGrants == unrelatedGrants,
            "committed clear modified a new user selection")
        var failedCandidateCancelled = false
        recoveryAdapter.cancelSwitch(ticket: preparing.ticket) { failedCandidateCancelled = true }
        preparing.transport.end(); precondition(failedCandidateCancelled)
        precondition(recoveryAdapter.liveSessions.isEmpty && recoveryAdapter.pendingRecovery?.session === dead)
        let deadCommands = dead.transport.sent.count
        for enabled in [true, false, true] {
            propertyEngine.updateWebDisplayConfiguration(multiDisplayEnabled: enabled)
            precondition(dead.request.multiDisplayEnabled == enabled && propertyEngine.currentMultiDisplayEnabled == enabled
                && dead.transport.sent.count == deadCommands, "recovery lost display scope or wrote to the exited transport")
        }
        propertyEngine.applyPlaybackPaused(true)
        propertyEngine.setVolume(31)
        propertyEngine.setPlaybackRate(1.35)
        let recoveryDeadline = Date().addingTimeInterval(0.35)
        while Date() < recoveryDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let restarted = recoveryAdapter.candidate!
        precondition(restarted.ticket == originalTicket && restarted.executionID != dead.executionID)
        recoveryAdapter.receive(.hello, from: restarted)
        let recoveredInput = webLaunch(for: restarted)
        precondition(recoveredInput.multiDisplayEnabled, "same-ticket recovery launched with stale display scope")
        let recoveredState = recoveredInput.state
        precondition(recoveredState.frameRateSuggestion == 30 && recoveredState.paused
            && recoveredState.volume == 0.31 && recoveredState.playbackRate == 1.35,
            "recovery must seed current playback controls even when no Web process could receive them")
        precondition(restarted.request.allowedNetworkHosts == dead.request.allowedNetworkHosts,
            "recovery preserves the same author host snapshot")
        precondition(restarted.request.resourceGrants.isEmpty && restarted.request.resourceRevision == 1,
            "recovery resurrected an external grant cleared during its wait")
        propertyEngine.updateWebWallpaperProperties("{\"image\":{\"value\":\"Default\"}}", request: restarted.request, resourceGrants: [])
        precondition(restarted.request.resourceRevision == 2 && restarted.request.propertyRevision == 2,
            "reset while the committed request's recovery candidate prepared was discarded")
        recoveryAdapter.handle(.applyProperties(.init(requestID: dead.request.id, revision: 3, resourceRevision: 0,
            propertiesJSON: "{}", resourceGrants: [selectedResource])))
        precondition(restarted.request.resourceGrants.isEmpty && restarted.request.resourceRevision == 2,
            "stale recovery update expanded current authority")
        precondition(recoveryAdapter.propertyRequests(recordID: "WD", entryURL: nil).isEmpty,
            "cancelled uncommitted selection became a property update target")
        var deadRetired = false
        recoveryAdapter.retireEndpoint(dead) { deadRetired = true }
        precondition(deadRetired && recoveryAdapter.pendingRecovery == nil && recoveryAdapter.candidate == nil
            && restarted.transport.stopRequested, "retired committed endpoint resurrected its recovery")

        // Delay all child processing after B.activate. A display toggle must
        // retain B's endpoint cancellation barrier while C becomes prepared.
        let toggleAdapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        var transaction = PlaybackSwitchTransaction()
        var toggleEndpoints: [UUID: PlaybackSwitchEndpoint] = [:]
        var executeEffects: (([PlaybackSwitchTransaction.Effect]) -> Void)!
        executeEffects = { effects in
            for effect in effects {
                switch effect {
                case let .activate(selection):
                    toggleEndpoints[selection.executionID!]?.activate()
                case let .output(operation):
                    toggleEndpoints[operation.executionID]?.setOutputActive(operation.active) { succeeded in
                        executeEffects(transaction.activityCompleted(operation, succeeded: succeeded))
                    }
                case let .finalize(selection):
                    toggleEndpoints[selection.executionID!]?.finalize()
                case let .cancel(barrier, selection):
                    let finish = { executeEffects(transaction.cancelled(barrier)) }
                    if let id = selection.executionID, let endpoint = toggleEndpoints[id] {
                        endpoint.cancel(finish)
                    } else {
                        toggleAdapter.cancelSwitch(ticket: selection.ticket, completion: finish)
                    }
                default: break
                }
            }
        }
        toggleAdapter.switchPrepared = { ticket, endpoint in
            toggleEndpoints[endpoint.id] = endpoint
            executeEffects(transaction.prepared(ticket, executionID: endpoint.id))
        }
        toggleAdapter.switchVisible = { ticket, executionID in
            executeEffects(transaction.visible(ticket, executionID: executionID))
        }
        func feedPrepared(_ adapter: WebDaemonHostAdapter, _ session: WebDaemonHostAdapter.Session) {
            adapter.receive(.hello, from: session)
            adapter.receive(.preparationCohort(.init(generation: 1, surfaces: [
                .init(displayID: 1, surfaceID: UUID(), navigationGeneration: 1, windowID: 10)
            ])), from: session)
        }
        let (committedTicket, committedEffects) = transaction.begin(.web)
        executeEffects(committedEffects)
        toggleAdapter.prepareSwitch(ticket: committedTicket, request: wa.request, runtimeState: wa.state)
        let committedA = toggleAdapter.candidate!
        feedPrepared(toggleAdapter, committedA)
        toggleAdapter.receive(.activationConfirmed(committedA.activationIdentity!,
            [evidence(display: 1, pid: committedA.transport.process.processIdentifier)]), from: committedA)
        precondition(toggleAdapter.active === committedA && transaction.committed?.ticket == committedTicket)
        let (toggleTicket, initialEffects) = transaction.begin(.web)
        executeEffects(initialEffects)
        toggleAdapter.prepareSwitch(ticket: toggleTicket, request: wb.request, runtimeState: wb.state)
        let oldToggle = toggleAdapter.candidate!
        feedPrepared(toggleAdapter, oldToggle)
        precondition(!oldToggle.activationSent)
#if DEBUG
        precondition(oldToggle.startupTiming?.activationSentAt == nil,
            "prepared telemetry skipped the old output barrier")
#endif
        let deactivateA = committedA.outputActivityCompletions.first!
        precondition(!deactivateA.value.desired)
        toggleAdapter.receive(.outputActivityChanged(deactivateA.key, false), from: committedA)
        precondition(oldToggle.activationSent)
#if DEBUG
        precondition((oldToggle.startupTiming?.activationSentAt != nil) == measuresStartup)
#endif
        let oldExecutionID = oldToggle.executionID, oldActivation = oldToggle.activationIdentity!
        toggleAdapter.updateDisplayConfiguration(multiDisplayEnabled: true)
        precondition(oldToggle.executionID == oldExecutionID && oldToggle.activationIdentity == oldActivation
            && oldToggle.isRetiring && oldToggle.transport.stopRequested,
            "display update replaced the endpoint identity before revoking the original process")
        let (cTicket, cEffects) = transaction.begin(.web)
        executeEffects(cEffects)
        toggleAdapter.prepareSwitch(ticket: cTicket, request: wd.request, runtimeState: wd.state)
        let nextC = toggleAdapter.candidate!
        feedPrepared(toggleAdapter, nextC)
        precondition(!transaction.cancellations.isEmpty && !nextC.activationSent,
            "C activated before delayed B acknowledged cancellation or exited")
        let delayedB = WebDaemonEvent.activationConfirmed(oldActivation,
            [evidence(display: 1, pid: oldToggle.transport.process.processIdentifier)])
        toggleAdapter.consume(try DaemonNewlineJSON.encode(WebDaemonEnvelope(
            requestID: oldToggle.request.id, payload: delayedB)), from: oldToggle)
        precondition(!transaction.cancellations.isEmpty && !nextC.activationSent)
        oldToggle.transport.end()
        precondition(transaction.cancellations.isEmpty && nextC.activationSent
            && toggleAdapter.candidate === nextC && toggleAdapter.displayRebuildSource == nil,
            "old display rebuild stole C after its cancellation barrier completed")
        toggleAdapter.receive(.activationConfirmed(nextC.activationIdentity!,
            [evidence(display: 1, pid: nextC.transport.process.processIdentifier)]), from: nextC)
        // Hold the old renderer in the parent's standby set to test policy delivery.
        toggleEndpoints[nextC.executionID]!.finalize()
        precondition(toggleAdapter.active === nextC && toggleAdapter.standby[ObjectIdentifier(committedA)] === committedA)
        toggleAdapter.handle(.setFrameRateSuggestion(nil))
        try checkFrameRateCommand(nil, to: committedA)
        try checkFrameRateCommand(nil, to: nextC)

        for rejectsScopeWrite in [false, true] {
            let host = WebDaemonHostAdapter(spectrumDelivery: .init())
            var endpoint: PlaybackSwitchEndpoint?
            var reportedReady = false
            host.switchPrepared = { _, value in endpoint = value }
            host.switchVisible = { _, _ in }
            host.eventHandler = { event in if case .ready = event { reportedReady = true } }
            var request = wa.request
            request.multiDisplayEnabled = false
            let selected = ticket(.web)
            host.prepareSwitch(ticket: selected, request: request, runtimeState: wa.state)
            let candidate = host.candidate!
            feedPrepared(host, candidate)
            endpoint!.activate()
            host.receive(.activationConfirmed(candidate.activationIdentity!,
                [evidence(display: 1, pid: candidate.transport.process.processIdentifier)]), from: candidate)
            let initialCommands = candidate.transport.sent.count
            host.updateDisplayConfiguration(multiDisplayEnabled: true)
            if rejectsScopeWrite {
                candidate.transport.requiredWriteLimit = initialCommands + 1
            } else {
                host.updateDisplayConfiguration(multiDisplayEnabled: false)
            }
            endpoint!.finalize()
            if rejectsScopeWrite {
                precondition(!reportedReady && candidate.isRetiring && candidate.request.multiDisplayEnabled,
                    "failed handoff display write published premature ready or lost the latest scope")
                candidate.transport.end()
                precondition(host.pendingRecovery?.session === candidate)
            } else {
                precondition(reportedReady && host.active === candidate && candidate.transport.sent.count == initialCommands + 1
                    && !candidate.request.multiDisplayEnabled, "returning to the original range still wrote a display command")
            }
        }

        // With no superseding intent, the same ticket is rebuilt only after
        // old physical exit, with the latest display and pause/volume policy.
        let rebuildAdapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        let rebuildTicket = ticket(.web)
        rebuildAdapter.switchPrepared = { _, _ in }
        rebuildAdapter.prepareSwitch(ticket: rebuildTicket, request: wa.request, runtimeState: wa.state)
        let beforeRebuild = rebuildAdapter.candidate!
        feedPrepared(rebuildAdapter, beforeRebuild)
        rebuildAdapter.updateDisplayConfiguration(multiDisplayEnabled: true)
        precondition(rebuildAdapter.candidate == nil && rebuildAdapter.displayRebuildSource === beforeRebuild)
        rebuildAdapter.handle(.pause); rebuildAdapter.handle(.setVolume(0.3))
        rebuildAdapter.handle(.setFrameRateSuggestion(30))
        editEngine.dedicatedWebHostAdapter = rebuildAdapter
        let rebuildingTarget = editEngine.webPropertyRequests(recordID: "WA", entryURL: nil).first!
        let outstanding = beforeRebuild.transport.sent.count
        editEngine.updateWebWallpaperProperties("{\"scale\":{\"value\":0.75}}",
            request: rebuildingTarget, resourceGrants: nil)
        precondition(beforeRebuild.transport.sent.count == outstanding,
            "an edit during display rebuilding wrote to the retiring renderer")
        beforeRebuild.transport.end()
        let afterRebuild = rebuildAdapter.candidate!
        precondition(afterRebuild.ticket == rebuildTicket && afterRebuild.executionID != beforeRebuild.executionID
            && afterRebuild.request.multiDisplayEnabled && afterRebuild.state.paused && afterRebuild.state.volume == 0.3
            && afterRebuild.state.frameRateSuggestion == 30)
        precondition(afterRebuild.request.allowedNetworkHosts == beforeRebuild.request.allowedNetworkHosts,
            "display-cohort rebuilding preserves prepared author hosts")
        rebuildAdapter.receive(.hello, from: afterRebuild)
        precondition(webLaunch(for: afterRebuild).propertyRevision == 1
            && webLaunch(for: afterRebuild).propertiesJSON?.contains("scale") == true)


        let restartAdapter = WebDaemonHostAdapter(spectrumDelivery: .init())
        restartAdapter.active = wd
        let duplicate = WallpaperEngine.WebWallpaperLaunchRequest(entryURL: wd.request.entryURL,
            rootURL: wd.request.rootURL, propertiesJSON: "{\"seed\":{\"value\":true}}", source: .steamWorkshop,
            recordID: wd.request.recordID, language: "zh", runtimeProfile: .standard,
            multiDisplayEnabled: false, resourceGrants: [selectedResource])
        restartAdapter.prepareSwitch(ticket: ticket(.web), request: duplicate, runtimeState: wd.state)
        let replacement = restartAdapter.candidate!
        editEngine.dedicatedWebHostAdapter = restartAdapter
        let sameAuthor = editEngine.webPropertyRequests(recordID: "WD", entryURL: nil)
        precondition(Set(sameAuthor.map(\.id)) == Set([wd.request.id, duplicate.id]))
        for input in sameAuthor {
            editEngine.updateWebWallpaperProperties("{\"quality\":{\"value\":1.5}}",
                request: input, resourceGrants: nil)
        }
        precondition(wd.request.propertiesJSON?.contains("quality") == true && wd.request.resourceGrants.isEmpty
            && replacement.transport.sent.isEmpty && replacement.request.resourceGrants == [selectedResource])
        restartAdapter.receive(.hello, from: replacement)
        let replacementLaunch = webLaunch(for: replacement)
        precondition(replacementLaunch.propertyRevision == 1 && replacementLaunch.resourceRevision == 0
            && replacementLaunch.propertiesJSON?.contains("seed") == true
            && replacementLaunch.propertiesJSON?.contains("quality") == true,
            "before hello, same-record edits update each launch from its own property and resource inputs")

        let optional = WebDaemonHostAdapter(spectrumDelivery: .init())
        var mayPrewarm = true
        optional.mayPrepareIdleProcess = { mayPrewarm }
        optional.scheduleIdlePreparation()
        let scheduled = optional.idlePreparationWorkItem!
        optional.active = wa
        mayPrewarm = false
        scheduled.perform()
        precondition(optional.preparedProcess == nil,
            "optional timer must consult current Scene retention at actual admission")
        optional.prepareIdleProcess()
        precondition(optional.preparedProcess == nil)
        let explicitRequest = UUID()
        optional.prepareProcess(requestID: explicitRequest)
        let claimed = optional.preparedProcess!
        precondition(claimed.requestID == explicitRequest && !claimed.isIdle,
            "Scene optional-prewarm predicate cannot block a real Web request")
        optional.cancelIdlePreparation()
        precondition(optional.preparedProcess === claimed && !claimed.transport.stopRequested,
            "non-Web intent cleanup cannot cancel an already claimed real request")
        optional.cancelPreparedProcess(requestID: explicitRequest)
        claimed.transport.end()
        mayPrewarm = true
        optional.prepareIdleProcess()
        let unused = optional.preparedProcess!
        optional.scheduleIdlePreparation()
        optional.cancelIdlePreparation()
        precondition(optional.preparedProcess == nil && optional.idlePreparationWorkItem == nil
            && unused.transport.stopRequested && optional.retiringPrepared[ObjectIdentifier(unused)] === unused)
        unused.transport.end()
        precondition(optional.retiringPrepared.isEmpty)
        optional.active = nil

        print("playback-switch-endpoints-pass")
    }
}
