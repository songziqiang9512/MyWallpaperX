import Foundation
import Combine
import QuartzCore

@MainActor enum Trace {static var values:[String]=[]}
@MainActor final class PlaybackCommandMultiplexer {
    static let shared=PlaybackCommandMultiplexer();var isPlaybackPaused=false
}
@MainActor final class SceneDaemonClient {
    struct Execution {
        let id: UUID
        let ticket: PlaybackSwitchTicket
        let presented: Bool
        let renderPreparation: SceneRenderPreparation?
    }
    static let shared=SceneDaemonClient()
    let activeSwitchExecution: Execution? = nil
    let pendingSwitchExecution: Execution? = nil
    let activeRenderPreparation: SceneRenderPreparation? = nil
    func repreparePendingSwitch(_ ticket: PlaybackSwitchTicket) { preconditionFailure("No Scene request is pending") }
    func cancelSwitch(ticket:PlaybackSwitchTicket,completion:@escaping()->Void){completion()}
    func stop(){}
}
extension Notification.Name {static let wallpaperSwitchDidFail=Self("switch-failed")}

/// Only the Workspace value lookup is a leaf. The action factory and both
/// product Stop owners below are copied unchanged by the driver.
@MainActor final class StopWorkspace {
    let manager: WallpaperManager
    let snapshot: WallpaperPlaybackSequence.Snapshot
    var unexpectedPlays = 0
    let relationships = (resetEpoch: UUID(), fixture: true)
    let presentation = StopPresentation()
    init(_ manager: WallpaperManager, _ snapshot: WallpaperPlaybackSequence.Snapshot) {
        self.manager = manager; self.snapshot = snapshot
    }
    func isPlaying(_ reference: WallpaperReference) -> Bool {
        manager.libraryPlaybackSequence.committed?.reference == reference
            && manager.libraryPlaybackSequence.committed?.ticket == manager.playbackSwitch.committed?.ticket
    }
    func capturePlaybackSnapshot(for reference: WallpaperReference) throws -> WallpaperPlaybackSequence.Snapshot { snapshot }
    func play(_ reference: WallpaperReference, from snapshot: WallpaperPlaybackSequence.Snapshot) { unexpectedPlays += 1 }
}
@MainActor final class StopPresentation { var page = 0 }
// Unavailable recovery is a separate tested consumer; this fixture exercises
// the real available-video primary action and both original Stop owners.
@MainActor final class WallpaperLibraryImportCoordinator {
    static func canRelocate<T>(_ item: WallpaperContentItem, relationships: T) -> Bool { false }
    func chooseReplacement(for reference: WallpaperReference) { preconditionFailure("Unexpected relocation") }
}
@MainActor enum WallpaperLibraryDownloadRecovery {
    static func makePrimaryAction<W,S,O>(for item: WallpaperContentItem, workspace: W, steam: S, pixabay: O) -> (() -> Void)? { nil }
}

@MainActor final class WallpaperLibraryCommands {
    let workspace: StopWorkspace
    let manager: WallpaperManager
    let imports = WallpaperLibraryImportCoordinator(), steam = (), pixabay = ()
    var canOrganize: Bool { false }
    init(_ workspace: StopWorkspace) { self.workspace = workspace; manager = workspace.manager }
    // ACTUAL_PRIMARY_ACTIONS
}

@main enum PlaybackExplicitStopChecks {
    @MainActor static func main() async throws {
        var checks: [String: Bool] = [:]
        let paths = ["/controlled-first.mp4", "/controlled-second.mp4"]
        let references = paths.map { WallpaperReference(provider: .videoLibrary, sourceID: $0) }
        let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .page(.playlist(UUID())), revision: 1,
            entries: references.map { .init(reference: $0, runtime: .video, isPlayable: true) })
        func content(_ index: Int) -> WallpaperContentItem {
            .init(reference: references[index], providerReference: references[index], locator: .init(mediaKind: .video),
                title: "Controlled video", kind: .video, publishedAvailability: .available,
                capabilities: [.play, .organize], metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
        }
        func setup() -> (WallpaperManager, WallpaperEngine, StopWorkspace, WallpaperLibraryCommands) {
            let engine = WallpaperEngine(); WallpaperEngine.shared = engine
            let manager = WallpaperManager()
            manager.wallpapers = paths.map { VideoWallpaper(path: $0) }
            manager.wireVideoEndpoints(engine)
            engine.switchPrepared = { [weak manager] ticket, endpoint in manager?.switchPrepared(ticket, endpoint: endpoint) }
            engine.switchVisible = { [weak manager] ticket, id in manager?.switchVisible(ticket, executionID: id) }
            engine.switchFailed = { [weak manager] ticket, reason in manager?.switchFailed(ticket, reason: reason) }
            manager.libraryPlaybackDispatcher = { [weak manager] pending in
                guard let manager else { return false }
                let wallpaper = VideoWallpaper(path: pending.proposal.entry.reference.sourceID)
                manager.pendingWallpaper = wallpaper
                manager.prepareVideoSwitch(wallpaper, libraryPending: pending)
                return true
            }
            let workspace = StopWorkspace(manager, snapshot)
            return (manager, engine, workspace, WallpaperLibraryCommands(workspace))
        }
        func event(_ type: String, execution: WallpaperEngine.VideoSwitchExecution,
                   session: WallpaperEngine.DisplayDaemonSession) -> DaemonEvent {
            var value = DaemonEvent(type: type, displayID: session.displayID,
                requestID: execution.displayRequests[session.displayID]?.id, message: nil, videoPath: execution.path, contentKind: "video")
            value.cohortID = execution.id; value.activationID = execution.activationID; value.preparationGeneration = 1
            let rect = PlaybackSurfaceVisibility.Rect(CGRect(x: 0, y: 0, width: 200, height: 100))
            value.visibility = [.init(displayID: session.displayID, windowID: 10,
                expectedPID: session.process.processIdentifier, expectedLevel: 2, displayExists: true,
                localFrame: rect, screenFrame: rect, displayFrame: rect, localLevel: 2, localAlpha: 1,
                visible: true, miniaturized: false, onActiveSpace: true, serverPID: session.process.processIdentifier,
                serverFrame: rect, serverLevel: 2, serverAlpha: 1, onscreen: true)]
            return value
        }
        func prepare(_ manager: WallpaperManager, _ engine: WallpaperEngine, index: Int)
            -> (PlaybackSwitchTicket, WallpaperEngine.VideoSwitchExecution) {
            let ticket = manager.requestLibraryPlayback(reference: references[index], from: snapshot)!
            let execution = engine.videoCandidate!
            for session in execution.displayRequests.values.map(\.session) { engine.videoDidPrepare(event("prepared", execution: execution, session: session), session: session) }
            return (ticket, execution)
        }
        func show(_ engine: WallpaperEngine, _ execution: WallpaperEngine.VideoSwitchExecution) {
            for session in execution.displayRequests.values.map(\.session) { engine.videoDidBecomeVisible(event("ready", execution: execution, session: session), session: session) }
        }
        do {
            let (manager, engine, workspace, commands) = setup()
            let (ticket, execution) = prepare(manager, engine, index: 0); show(engine, execution)
            precondition(manager.playbackSwitch.committed?.ticket == ticket
                && manager.libraryPlaybackSequence.committed?.ticket == ticket && execution.finalized)
            let sessions = execution.displayRequests.values.map(\.session).sorted { $0.displayID < $1.displayID }
            precondition(sessions.count == 2 && sessions.allSatisfy { $0.process.isRunning })
            var settlements = 0
            manager.switchSettlementObservers[ticket] = [{ settlements += 1 }]
            let stop = commands.makePrimaryAction(for: content(0))!
            stop()
            checks["fixed-primary-stop-revokes-sequence-clock-without-playing-again"] = manager.libraryPlaybackSequence.committed == nil
                && manager.playbackSwitch.committed == nil && manager.autoSwitchTimer == nil
                && manager.libraryRotationDeadline.deadline == nil && workspace.unexpectedPlays == 0
            checks["explicit-stop-does-not-ack-before-real-process-exit"] = settlements == 0
                && manager.playbackSwitch.retirements.count == 1 && manager.switchEndpoints[execution.id] != nil
                && engine.displaySessions.isEmpty && sessions.allSatisfy { $0.process.isRunning && $0.transport.stopRequested }
            checks["explicit-stop-keeps-original-execution-owned-before-physical-exit"] = engine.videoExecutions[execution.id] === execution
                && execution.retirementDisplays == Set(sessions.map(\.displayID)) && execution.retirementCompletions.count == 1
            // The same old native action is revoked by its captured ticket.
            stop()
            checks["repeated-old-stop-action-does-not-duplicate-retirement"] = manager.playbackSwitch.retirements.count == 1
                && execution.retirementCompletions.count == 1 && settlements == 0
            // Unlike the revoked captured button, this enters both real Stop
            // bodies again while their first physical retirement is pending.
            let originalBarriers = Set(manager.playbackSwitch.retirements.keys)
            manager.stopCurrentPlayback()
            checks["repeated-generic-stop-keeps-one-live-retirement-owner"] = Set(manager.playbackSwitch.retirements.keys) == originalBarriers
                && engine.videoExecutions[execution.id] === execution
                && execution.retirementCompletions.count == 1 && settlements == 0
            engine.videoSessionDidExit(WallpaperEngine.DisplayDaemonSession(displayID: 99,
                transport: .init(executableURL: URL(fileURLWithPath: "/unused"), arguments: [])), wasCurrent: false)
            sessions[0].transport.end()
            checks["first-display-exit-and-foreign-session-cannot-ack-last-display"] = settlements == 0
                && manager.playbackSwitch.retirements.count == 1 && manager.switchEndpoints[execution.id] != nil
                && sessions[1].process.isRunning
            sessions[1].transport.end()
            sessions[1].transport.end()
            checks["explicit-stop-last-display-exit-settles-transaction-and-endpoint-once"] = settlements == 1
                && manager.playbackSwitch.retirements.isEmpty && manager.switchEndpoints.isEmpty
                && manager.switchSelections.isEmpty && engine.videoExecutions.isEmpty
                && execution.retirementDisplays.isEmpty && execution.retirementCompletions.isEmpty
                && engine.activeVideoExecution == nil
                && manager.libraryPlaybackSequence.committed == nil && manager.autoSwitchTimer == nil
        }
        do {
            let (manager, engine, _, commands) = setup()
            let (old, execution) = prepare(manager, engine, index: 0); show(engine, execution)
            let sessions = execution.displayRequests.values.map(\.session).sorted { $0.displayID < $1.displayID }
            var settlements = 0
            manager.switchSettlementObservers[old] = [{ settlements += 1 }]
            commands.makePrimaryAction(for: content(0))!()
            let (next, candidate) = prepare(manager, engine, index: 1)
            checks["new-pending-waits-for-original-video-retirement"] = manager.playbackSwitch.pending?.selection.ticket == next
                && manager.libraryPlaybackSequence.pending?.ticket == next && !candidate.activated && settlements == 0
            sessions[0].transport.end(); sessions[1].transport.end()
            checks["old-stop-retirement-callback-does-not-clear-new-pending"] = settlements == 1
                && manager.playbackSwitch.retirements.isEmpty && manager.playbackSwitch.pending?.selection.ticket == next
                && manager.libraryPlaybackSequence.pending?.ticket == next && candidate.activated
                && manager.switchEndpoints[execution.id] == nil && manager.switchEndpoints[candidate.id] != nil
                && candidate.displayRequests.values.map(\.session).allSatisfy { $0.process.isRunning && !$0.transport.stopRequested }
            // In the negative control a stuck barrier leaves this unactivated;
            // do not fake visibility to erase the observed failure.
            if candidate.activated {
                show(engine, candidate)
                precondition(manager.playbackSwitch.committed?.ticket == next)
            }
            manager.stopCurrentPlayback()
            for session in candidate.displayRequests.values.map(\.session) { session.transport.end() }
        }
        do {
            let (manager, engine, _, _) = setup()
            let (_, execution) = prepare(manager, engine, index: 0); show(engine, execution)
            let sessions = execution.displayRequests.values.map(\.session)
            // Existing direct Engine callers have no registered Manager
            // retirement. Their original immediate cleanup stays intact.
            engine.stopPlayback()
            checks["direct-engine-stop-without-retirement-keeps-prior-cleanup-semantics"] = engine.videoExecutions.isEmpty
                && engine.activeVideoExecution == nil
                && engine.displaySessions.isEmpty && sessions.allSatisfy { $0.transport.stopRequested }
            for session in sessions { session.transport.end() }
            manager.stopAutoSwitchTimer()
        }
        // The transport's forced stop closes input before physical exit.
        // A fresh selection must not submit a play to that old helper.
        do {
            let (manager, engine, _, _) = setup()
            let (_, old) = prepare(manager, engine, index: 0); show(engine, old)
            let (_, replacement) = prepare(manager, engine, index: 1)
            let screens = replacement.displayRequests.values.map(\.session).sorted { $0.displayID < $1.displayID }
            for screen in screens {
                let sent = try JSONDecoder().decode(DaemonCommand.self, from: screen.transport.sent.last!)
                var ack = event("outputActivityChanged", execution: old, session: screen)
                ack.activityID = sent.activityID; ack.outputActive = false
                engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(ack), for: screen)
            }
            manager.switchFailed(replacement.ticket, reason: "controlled activation failure")
            let first = screens[0], closing = screens[1]
            let report = event("cancelled", execution: replacement, session: first)
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(report), for: first)
            guard let watchdog = replacement.timeout else { fatalError("Missing cancellation deadline") }
            watchdog.perform()
            precondition(closing.transport.stopRequested && closing.process.isRunning)
            let rejectedBefore = closing.transport.rejectedRequired
            let ticket = manager.requestLibraryPlayback(reference: references[0], from: snapshot)!
            checks["closing-video-does-not-admit-new-request-until-exit"] = engine.videoCandidate == nil
                && engine.deferredVideoPreparation?.ticket == ticket && closing.transport.rejectedRequired == rejectedBefore
            let late = event("cancelled", execution: replacement, session: closing)
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(late), for: closing)
            checks["closing-video-does-not-trust-a-late-cancel-ack"] = !replacement.retired && engine.videoCandidate == nil
                && engine.deferredVideoPreparation?.ticket == ticket && closing.process.isRunning
            closing.transport.end()
            checks["closing-video-exit-launches-current-ticket-on-a-fresh-helper"] = replacement.retired
                && engine.deferredVideoPreparation == nil && engine.videoCandidate?.ticket == ticket
                && engine.videoCandidate?.displayRequests[closing.displayID].map { $0.session !== closing } == true
            manager.stopCurrentPlayback()
            for screen in engine.videoExecutions.values.flatMap({ $0.displayRequests.values.map(\.session) }) where screen.process.isRunning {
                screen.transport.end()
            }
        }
        // A is visible on both screens. Its single-display recovery prepares
        // after B obtains an async import ticket but before B starts decoding.
        do {
            let (manager, engine, _, _) = setup()
            let (ticket, old) = prepare(manager, engine, index: 0); show(engine, old)
            manager.settings.multiDisplayEnabled = false
            manager.settleVideoDisplayScope()
            let recovery = engine.videoCandidate!, screen = recovery.displayRequests[1]!.session
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: "async")
            let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 0,
                entries: [.init(reference: reference, runtime: .video, isPlayable: true)])
            let proposal = manager.libraryPlaybackSequence.proposeSelection(reference, from: snapshot)!
            var importedAdmission: ImportedVideoPlaybackAdmission?
            _ = manager.dispatchLibraryPlayback(proposal, prepare: { pending in
                importedAdmission = manager.admitImportedVideoPlayback(reference: reference, libraryPending: pending)
                return importedAdmission != nil
            })
            let admission = importedAdmission!
            func receive(_ value: DaemonEvent) throws {
                engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(value), for: screen)
            }
            try receive(event("prepared", execution: recovery, session: screen))
            precondition(recovery.ticket == ticket && recovery.didReportPrepared && !recovery.activated)
            engine.videoPreparationWithdrawn?(ticket, old.id)
            engine.videoPreparationWithdrawn?(admission.ticket, recovery.id)
            checks["parked-recovery-ignores-other-ticket-or-execution"] = !recovery.cancelling
                && manager.playbackSwitch.cancellations.isEmpty && manager.switchEndpoints[recovery.id] != nil
            manager.prepareVideoSwitch(.init(path: paths[1]), admission: admission)
            let next = engine.videoCandidate!
            let ack = event("cancelled", execution: recovery, session: screen)
            var stale = ack; stale.activationID = UUID()
            try receive(stale)
            checks["parked-recovery-waits-for-exact-cancel-ack"] = recovery.cancelling && !recovery.retired
                && manager.playbackSwitch.cancellations.values.contains { $0.ticket == ticket && $0.executionID == recovery.id }
                && manager.switchEndpoints[recovery.id] != nil && manager.playbackSwitch.pending?.selection.ticket == admission.ticket
            try receive(ack); try receive(ack)
            checks["parked-recovery-released-before-new-video-fails"] = recovery.retired
                && manager.playbackSwitch.cancellations.isEmpty && manager.switchEndpoints[recovery.id] == nil
            var failed = event("failed", execution: next, session: screen)
            failed.preparationGeneration = nil
            try receive(failed)
            var cancelled = event("cancelled", execution: next, session: screen)
            cancelled.preparationGeneration = nil
            try receive(cancelled)
            checks["failed-import-does-not-activate-retired-recovery"] = next.retired && !old.retired
                && engine.activeVideoExecution === old && engine.videoCandidate == nil
                && manager.playbackSwitch.pending == nil && manager.playbackSwitch.activity == nil
                && manager.playbackSwitch.committedOutputActive && manager.playbackSwitch.committed?.executionID == old.id
                && manager.playbackSwitch.cancellations.isEmpty && manager.switchEndpoints.count == 1
            manager.stopCurrentPlayback()
            for session in old.displayRequests.values.map(\.session) { session.transport.end() }
        }
        // The helper has already rolled its own slot back off-Space. This
        // terminal is not the cancellation ACK for either screen.
        for stop in [false, true] {
            let (manager, engine, _, _) = setup()
            let (ticket, old) = prepare(manager, engine, index: 0); show(engine, old)
            let (_, next) = prepare(manager, engine, index: 1)
            let screens = next.displayRequests.values.map(\.session).sorted { $0.displayID < $1.displayID }
            func receive(_ value: DaemonEvent, on screen: WallpaperEngine.DisplayDaemonSession) throws {
                engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(value), for: screen)
            }
            func acknowledgeOutput(_ active: Bool) throws {
                for screen in screens {
                    let command = try JSONDecoder().decode(DaemonCommand.self, from: screen.transport.sent.last!)
                    precondition(command.action == "setOutputActivity" && command.cohortID == old.id && command.outputActive == active)
                    var ack = event("outputActivityChanged", execution: old, session: screen)
                    ack.activityID = command.activityID; ack.outputActive = active
                    try receive(ack, on: screen)
                }
            }
            var deferred = event("activationDeferred", execution: next, session: screens[1])
            deferred.visibility = nil
            try receive(deferred, on: screens[1])
            precondition(!next.activated && !next.cancelling)
            try acknowledgeOutput(false)
            try receive(deferred, on: screens[0])
            try receive(event("ready", execution: next, session: screens[0]), on: screens[0])
            var stale = deferred; stale.preparationGeneration = 2
            try receive(stale, on: screens[1])
            stale = deferred; stale.activationID = UUID()
            try receive(stale, on: screens[1])
            try receive(event("activationDeferred", execution: next, session: screens[0]), on: screens[0])
            precondition(next.visibleDisplays == [screens[0].displayID] && !next.cancelling)
            try receive(deferred, on: screens[1])
            checks["off-space-cancels-without-timeout-stop-\(stop)"] = next.cancelling && engine.videoCandidate == nil
                && manager.playbackSwitch.pending == nil && manager.playbackSwitch.cancellations.count == 1
                && manager.playbackSwitch.committed?.ticket == ticket && engine.activeVideoExecution === old
            guard next.cancelling else { continue }
            for screen in screens {
                let cancel = try JSONDecoder().decode(DaemonCommand.self, from: screen.transport.sent.last!)
                precondition(cancel.action == "cancelVideoPreparation" && cancel.cohortID == next.id
                    && cancel.activationID == next.activationID && cancel.preparationGeneration == 1
                    && cancel.requestID == next.displayRequests[screen.displayID]?.id)
            }
            let writes = screens.map { $0.transport.sent.count }
            try receive(deferred, on: screens[1])
            try receive(event("ready", execution: next, session: screens[1]), on: screens[1])
            try receive(event("cancelled", execution: next, session: screens[0]), on: screens[0])
            precondition(!manager.playbackSwitch.committedOutputActive && manager.playbackSwitch.activity == nil
                && screens.map { $0.transport.sent.count } == writes && !next.retired)
            if stop { manager.stopCurrentPlayback() }
            try receive(event("cancelled", execution: next, session: screens[1]), on: screens[1])
            if stop {
                checks["off-space-stop-revokes-late-restore"] = manager.playbackSwitch.committed == nil
                    && manager.playbackSwitch.activity == nil && engine.activeVideoExecution == nil
                    && screens.allSatisfy { $0.transport.stopRequested }
            } else {
                try acknowledgeOutput(true)
                checks["off-space-last-cancel-ack-restores-original-video"] = next.retired && !old.retired
                    && manager.playbackSwitch.committedOutputActive && manager.playbackSwitch.cancellations.isEmpty
                    && manager.libraryPlaybackSequence.committed?.ticket == ticket && engine.activeVideoExecution === old
                    && screens.allSatisfy { !$0.transport.stopRequested }
                manager.stopCurrentPlayback()
            }
            for screen in screens { screen.transport.end() }
        }
        for mode in ["foreign-index-path", "removed-index-row", "alias-index-row"] {
            let (manager, engine, _, _) = setup()
            manager.settings.autoSwitchEnabled = false
            let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("selected-video-" + UUID().uuidString, isDirectory: true)
            let files = FileManager.default
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: dir) }
            let original = dir.appendingPathComponent("original.mp4")
            let foreign = dir.appendingPathComponent("other.mp4")
            let alias = dir.appendingPathComponent("alias.mp4")
            try Data([1]).write(to: original); try Data([2]).write(to: foreign)
            try files.createSymbolicLink(at: alias, withDestinationURL: original)
            manager.libraryPlaybackDispatcher = { [weak manager] pending in
                guard let manager else { return false }
                manager.prepareVideoSwitch(.init(path: original.path), libraryPending: pending)
                return true
            }
            let (ticket, active) = prepare(manager, engine, index: 0); show(engine, active)
            precondition(manager.playbackSwitch.committed?.ticket == ticket && active.finalized)
            // The file path represented by the library can be reconciled
            // without making a new AV execution or product ticket.
            switch mode {
            case "foreign-index-path": manager.currentWallpaper = .init(path: foreign.path)
            case "removed-index-row": manager.currentWallpaper = nil
            default: manager.currentWallpaper = .init(path: alias.path)
            }
            let session = engine.displaySessions[1]!
            engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("ended", execution: active, session: session)), for: session)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            let accepted = manager.libraryPlaybackSequence.pending?.proposal.cause == .ended
            checks["settled-eof-rechecks-current-\(mode)"] = engine.videoEndState?.delivered == true
                && accepted == (mode == "alias-index-row")
        }
        for mode in ["ended", "timer", "loop", "stop", "successor", "rollback"] {
            let (manager, engine, _, _) = setup()
            manager.settings.autoSwitchEnabled = mode == "timer"
            manager.fixturePlaybackMode = mode == "loop" ? .loop : .sequential
            let mux = PlaybackCommandMultiplexer.shared
            func projectPause(_ paused: Bool) {
                mux.isPlaybackPaused = paused
                manager.handleLibraryPlaybackPause(paused)
                engine.applyPlaybackPaused(paused)
            }
            func drainEvents() async {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            }
            let (ticket, original) = prepare(manager, engine, index: 0); show(engine, original)
            let screens = original.displayRequests.values.map(\.session).sorted { $0.displayID < $1.displayID }
            var deliveries = 0
            let deliver = engine.videoPlaybackEnded
            engine.videoPlaybackEnded = { path in deliveries += 1; deliver?(path) }
            defer { engine.videoPlaybackEnded = nil; mux.isPlaybackPaused = false }
            // Decode a real EOF, then enter system pause before its queued delivery.
            for screen in screens {
                engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("ended", execution: original, session: screen)), for: screen)
            }
            projectPause(true)
            if mode == "stop" {
                manager.stopCurrentPlayback()
            } else if mode == "successor" || mode == "rollback" {
                let (next, successor) = prepare(manager, engine, index: 1)
                func acknowledge(_ type: String, _ execution: WallpaperEngine.VideoSwitchExecution) throws {
                    for screen in screens {
                        let command = try JSONDecoder().decode(DaemonCommand.self, from: screen.transport.sent.last!)
                        var ack = event(type, execution: execution, session: screen)
                        ack.activityID = command.activityID; ack.outputActive = command.outputActive
                        engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(ack), for: screen)
                    }
                }
                try acknowledge("outputActivityChanged", original)
                if mode == "successor" {
                    show(engine, successor)
                } else {
                    manager.switchFailed(next, reason: "controlled failure")
                    try acknowledge("cancelled", successor)
                    projectPause(false); await drainEvents()
                    precondition(manager.playbackSwitch.activity?.active == true
                        && manager.playbackSwitch.committed?.ticket == ticket && manager.playbackSwitch.pending == nil,
                        "end must wait until original output restoration is acknowledged")
                    // Refresh and pause commands may follow the control; ACK its exact identity.
                    for screen in screens {
                        let activity = engine.videoOutputAcknowledgements.keys.first!
                        var ack = event("outputActivityChanged", execution: original, session: screen)
                        ack.activityID = activity; ack.outputActive = true
                        engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(ack), for: screen)
                    }
                }
            }
            await drainEvents()
            if mode == "ended" || mode == "timer" || mode == "loop" {
                checks["paused-end-not-consumed-" + mode] = engine.videoEndState?.delivered == false
                    && manager.libraryPlaybackSequence.pending == nil && !manager.isPlaying && deliveries == 0
            }
            if mode == "ended" {
                projectPause(false); projectPause(true)
                await drainEvents()
                checks["another-pause-before-main-replay-keeps-end"] = deliveries == 0
                    && engine.videoEndState?.delivered == false && manager.libraryPlaybackSequence.pending == nil
            }
            projectPause(false); projectPause(false)
            await drainEvents()
            let pending = manager.libraryPlaybackSequence.pending
            switch mode {
            case "ended", "rollback":
                checks["resumed-end-advances-once-" + mode] = pending?.proposal.cause == .ended
                    && pending?.proposal.entry.reference == references[1]
                    && engine.videoEndState?.delivered == true && manager.playbackSwitch.committed?.ticket == ticket
            case "timer", "loop":
                checks["resumed-end-preserves-policy-" + mode] = pending == nil
                    && engine.videoEndState?.delivered == true && manager.playbackSwitch.committed?.ticket == ticket
            case "successor":
                for screen in screens {
                    engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("ended", execution: original, session: screen)), for: screen)
                }
                await drainEvents()
                checks["new-commit-discards-paused-old-end"] = deliveries == 0
                    && manager.libraryPlaybackSequence.pending == nil && engine.videoEndState == nil
                    && manager.libraryPlaybackSequence.committed?.reference == references[1]
            default:
                checks["stop-discards-paused-end"] = deliveries == 0 && pending == nil && manager.playbackSwitch.committed == nil
            }
            if ["ended", "timer", "loop", "rollback"].contains(mode) {
                for screen in screens {
                    engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("ended", execution: original, session: screen)), for: screen)
                }
                await drainEvents()
                checks["cohort-end-delivered-once-" + mode] = deliveries == 1
                    && manager.libraryPlaybackSequence.pending?.ticket == pending?.ticket
            }
            manager.stopCurrentPlayback()
            for screen in screens { screen.transport.end() }
        }
        for runtime: WallpaperRuntimeKind in [.web, .scene, .systemStill, .video] {
            for phase in ["cold", "prepared", "rapid"] {
                let (manager, engine, _, _) = setup()
                manager.activeWallpaperRuntime = runtime
                manager.settings.autoSwitchEnabled = phase != "cold"
                let (_, execution) = prepare(manager, engine, index: 0)
                let screen = execution.displayRequests[1]!.session
                let writes = screen.transport.sent.count
                if phase != "cold" {
                    for value in (phase == "rapid" ? [false, true, false] : [false]) {
                        // Settings uses the incoming value before @Published's setter.
                        var settings = manager.settings; settings.autoSwitchEnabled = value
                        manager.projectLoopPolicyToEngine(settings: settings)
                        manager.settings = settings
                    }
                }
                show(engine, execution)
                let updates = try screen.transport.sent.dropFirst(writes).map {
                    try JSONDecoder().decode(DaemonCommand.self, from: $0)
                }.filter { $0.action == "setLoop" }.compactMap(\.shouldLoopCurrentItem)
                let expected: [Bool] = phase == "cold" ? [] : phase == "rapid" ? [false, true, false] : [false]
                checks["candidate-loop-\(runtime.rawValue)-\(phase)"] = updates == expected
                    && !execution.shouldLoop && engine.activeVideoExecution === execution
                manager.stopCurrentPlayback()
                for session in execution.displayRequests.values.map(\.session) { session.transport.end() }
            }
        }
        for action in ["idle", "stop", "supersede"] {
            let (manager, engine, _, _) = setup()
            manager.activeWallpaperRuntime = .web
            let process = engine.ensureSession(for: 1)!
            if action != "idle" {
                _ = prepare(manager, engine, index: 0)
                if action == "stop" { manager.stopCurrentPlayback() }
                else { _ = manager.beginPlaybackIntent(runtime: .scene) }
            }
            precondition(engine.videoCandidate == nil)
            let writes = process.transport.sent.count
            var settings = manager.settings; settings.autoSwitchEnabled = true
            manager.projectLoopPolicyToEngine(settings: settings)
            manager.settings = settings
            checks["loop-no-admitted-video-" + action] = process.transport.sent.count == writes
            let (_, next) = prepare(manager, engine, index: 1)
            let controls = try next.displayRequests[1]!.session.transport.sent.map { try JSONDecoder().decode(DaemonCommand.self, from: $0) }
            checks["next-play-uses-actual-settings-" + action] = controls.last { $0.action == "play" }?.shouldLoopCurrentItem == true
                && next.shouldLoop
            manager.stopCurrentPlayback()
            process.transport.end()
            for session in next.displayRequests.values.map(\.session) { session.transport.end() }
        }
        do {
            let (manager, engine, _, _) = setup()
            // An existing handoff can keep a fully visible Video candidate
            // unfinalized. No new play request exists for the deferred ticket yet.
            let (_, old) = prepare(manager, engine, index: 0); show(engine, old)
            engine.switchPrepared = { _, endpoint in endpoint.activate() }
            engine.switchVisible = { _, _ in }
            let (_, visible) = prepare(manager, engine, index: 1); show(engine, visible)
            let ticket = PlaybackSwitchTicket(epoch: visible.ticket.epoch + 1, id: UUID(), runtime: .video)
            engine.prepareVideoSwitch(.init(path: paths[0]), ticket: ticket, multiDisplayEnabled: true,
                videoFillMode: "fill", shouldLoopCurrentItem: false)
            precondition(engine.deferredVideoPreparation?.ticket == ticket && visible.hasCompleteVisibility)
            manager.settings.autoSwitchEnabled = true
            manager.projectLoopPolicyToEngine()
            precondition(engine.deferredVideoPreparation?.shouldLoop == true && old.shouldLoop && visible.shouldLoop)
            manager.settings.autoSwitchEnabled = false
            manager.projectLoopPolicyToEngine()
            checks["loop-last-value-applies-to-retained-video-and-deferred-ticket"] =
                engine.deferredVideoPreparation?.ticket == ticket
                && engine.deferredVideoPreparation?.shouldLoop == false && !old.shouldLoop && !visible.shouldLoop
            manager.stopCurrentPlayback()
            for session in old.displayRequests.values.map(\.session) { session.transport.end() }
        }
        for reason in ["new-ticket", "same-ticket", "retiring-a", "replay-deferred", "old-pipe-tail"] {
            let engine = WallpaperEngine()
            defer {
                engine.stopPlayback()
            }
            engine.videoDisplays = displaySamples([1, 2])
            engine.videoEndDeliveryAdmission = { false }
            var endpoints: [UUID: PlaybackSwitchEndpoint] = [:]
            engine.switchPrepared = { _, value in endpoints[value.id] = value; value.activate() }
            engine.switchVisible = { _, executionID in endpoints[executionID]!.finalize() }
            let aTicket = PlaybackSwitchTicket(epoch: 1, id: UUID(), runtime: .video)
            engine.prepareVideoSwitch(.init(path: paths[0]), ticket: aTicket, multiDisplayEnabled: true,
                videoFillMode: "fit", shouldLoopCurrentItem: false)
            let a = engine.videoCandidate!
            for peer in a.displayRequests.values.map(\.session) { engine.videoDidPrepare(event("prepared", execution: a, session: peer), session: peer) }
            show(engine, a)
            precondition(a.finalized)
            let retained = a.displayRequests[1]!.session, departing = a.displayRequests[2]!.session
            func observeEnd(_ execution: WallpaperEngine.VideoSwitchExecution, on peer: WallpaperEngine.DisplayDaemonSession) throws {
                engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("ended", execution: execution, session: peer)), for: peer)
            }
            func drain() async {
                await withCheckedContinuation { resume in DispatchQueue.main.async { resume.resume() } }
            }
            var notices: [UUID] = []
            engine.videoPlaybackEnded = { [weak engine] _ in
                if let execution = engine?.activeVideoExecution?.id { notices.append(execution) }
            }
            defer { engine.videoPlaybackEnded = nil }
            let aEnd = engine.videoEndState?.playbackID
            if reason != "retiring-a" {
                try observeEnd(a, on: retained)
                precondition(engine.videoEndState?.delivered == false && engine.videoEndState?.playbackID != aEnd)
            }
            let bTicket = reason == "same-ticket" ? aTicket : PlaybackSwitchTicket(epoch: 2, id: UUID(), runtime: .video)
            engine.switchPrepared = { _, value in endpoints[value.id] = value; value.activate() }
            engine.switchVisible = { _, _ in } // Keep an in-flight handoff.
            engine.prepareVideoSwitch(.init(path: paths[0]), ticket: bTicket, multiDisplayEnabled: reason != "retiring-a",
                videoFillMode: "fit", shouldLoopCurrentItem: false)
            let b = engine.videoCandidate!
            for peer in b.displayRequests.values.map(\.session) { engine.videoDidPrepare(event("prepared", execution: b, session: peer), session: peer) }
            precondition(engine.activeVideoExecution === a && b.activated && !b.finalized)
            if reason == "retiring-a" {
                show(engine, b)
                var completed = false
                endpoints[a.id]!.retire(bTicket) { completed = true }
                precondition(a.retired && !completed && engine.activeVideoExecution === a && engine.videoCandidate === b)
                try observeEnd(a, on: retained)
                await drain()
                checks["retiring-a-has-old-eof-until-exact-retirement"] = engine.videoEndState?.delivered == false && notices.isEmpty
                departing.transport.end()
                precondition(completed && !b.finalized && engine.activeVideoExecution === a)
            }
            if reason == "replay-deferred" {
                var finished = false
                endpoints[b.id]!.cancel { finished = true }
                for peer in b.displayRequests.values.map(\.session) {
                    engine.consumeDaemonEvents(from: try DaemonNewlineJSON.encode(event("cancelled", execution: b, session: peer)), for: peer)
                }
                precondition(finished && engine.activeVideoExecution === a)
                engine.videoEndDeliveryAdmission = { true }
                engine.replayDeferredVideoEndIfNeeded()
                try observeEnd(a, on: departing)
                await drain()
                checks["retained-a-eof-resumes-once-after-cancelled-b"] = notices == [a.id]
                continue
            }
            if reason != "retiring-a" { show(engine, b) }
            precondition(!b.finalized && engine.activeVideoExecution === a)
            // Both screens (or the one remaining target) can report the same
            // candidate's same-path EOF before finalize; it remains undelivered.
            if reason != "old-pipe-tail" {
                for peer in b.displayRequests.values.map(\.session) { try observeEnd(b, on: peer) }
            }
            let previousEOF = engine.videoEndState?.playbackID
            endpoints[b.id]!.finalize()
            precondition(engine.activeVideoExecution === b && b.finalized && a.id != b.id)
            checks["same-path-\(reason)-replaces-only-at-finalize"] = reason == "old-pipe-tail"
                ? engine.videoEndState == nil
                : engine.videoEndState?.playbackID != previousEOF && engine.videoEndState?.delivered == false
            try observeEnd(a, on: retained)
            engine.videoEndDeliveryAdmission = { true }
            engine.replayDeferredVideoEndIfNeeded()
            await drain()
            checks["same-path-\(reason)-late-a-cannot-steal-eof"] = notices == (reason == "old-pipe-tail" ? [] : [b.id])
            if let end = b.displayRequests[1]?.session { try observeEnd(b, on: end) }
            await drain()
            checks["same-path-\(reason)-b-eof-is-once"] = notices == [b.id]
        }
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
