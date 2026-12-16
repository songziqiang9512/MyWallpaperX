import AppKit
import Darwin
import Foundation

/// Main-App control endpoint. The active and preparing renderer are the only
/// Web processes; every WKWebView and desktop window lives beyond this boundary.
final class WebDaemonHostAdapter: WallpaperEngine.WebWallpaperHostAdapter {
    var eventHandler: ((WallpaperEngine.WebWallpaperHostEvent) -> Void)?
    var switchPrepared: ((PlaybackSwitchTicket, PlaybackSwitchEndpoint) -> Void)?
    var switchVisible: ((PlaybackSwitchTicket, UUID) -> Void)?
    var switchFailed: ((PlaybackSwitchTicket, String) -> Void)?
    var switchLost: ((PlaybackSwitchTicket, String) -> Void)?
    /// App assembly suppresses optional prewarming while Scene is retained or
    /// physically retiring. Actual request preparation never consults this.
    var mayPrepareIdleProcess: (() -> Bool)?

    final class Session {
        let ticket: PlaybackSwitchTicket
        let executionID = UUID()
        var preparedCohort: WebDaemonPreparedCohort?
        var minimumPreparationGeneration: UInt64 = 1
        var activationIdentity: WebDaemonActivationIdentity?
        var didObserveExit = false
        var isCancelling = false
        var cancellingReplacements: [UUID: Session] = [:]
        var shouldRecoverOnExit = false
        var visibilityConfirmed = false
        var displayScopeAfterHandoff: Bool?
        var activationSent = false
        var cancelCompletions: [() -> Void] = []
        var retirementCompletions: [() -> Void] = []
        var outputActivityAwaitingExit: Set<UUID> = []
        var outputActivityCompletions: [UUID: (desired: Bool, completion: (Bool) -> Void)] = [:]
        var request: WallpaperEngine.WebWallpaperLaunchRequest
        let transport: DaemonProcessTransport
        let mediaConsumer = UUID()
        var state: WallpaperEngine.WebWallpaperRuntimeState
        var frames = DaemonNewlineFrameBuffer()
        var usage: Set<UUID> = []
        var hello = false
        var preparationGeneration: UInt64?
        var mediaNeedsContent: Bool?
        var lastMediaArtworkKey: WebDaemonMediaArtworkKey?
        var audioDemand = false
#if DEBUG
        var observation: WebDaemonHostObservation?
        struct StartupTimingObservation {
            var helloReceivedAt: TimeInterval?
            var launchEnqueuedAt: TimeInterval?
            var preparedCohortAcceptedAt: TimeInterval?
            var activationSentAt: TimeInterval?
            var activationConfirmedAcceptedAt: TimeInterval?
        }
        var startupTiming: StartupTimingObservation?

        var matchingChildStartupTiming: WebDaemonStartupTimingObservation? {
            guard startupTiming?.activationSentAt != nil,
                  let value = observation?.startupTiming,
                  value.identity == activationIdentity else { return nil }
            return value
        }
#endif
        var isRetiring = false
        var timeout: DispatchWorkItem?
        var captures: [UUID: (NSImage?) -> Void] = [:]
        var committedAt: TimeInterval?
        let recoveryAttempt: Int
#if DEBUG
        let startedAt = ProcessInfo.processInfo.systemUptime
#endif
        init(request: WallpaperEngine.WebWallpaperLaunchRequest,
             state: WallpaperEngine.WebWallpaperRuntimeState,
             transport: DaemonProcessTransport, recoveryAttempt: Int, ticket: PlaybackSwitchTicket) {
            self.ticket = ticket
            self.request = request; self.state = state; self.transport = transport
            self.recoveryAttempt = recoveryAttempt
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mwx-debug-web-startup-report") {
                startupTiming = StartupTimingObservation()
            }
#endif
        }
    }

    let spectrumDelivery: PlaybackSpectrumDelivery

    init(spectrumDelivery: PlaybackSpectrumDelivery) {
        self.spectrumDelivery = spectrumDelivery
        memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        memoryPressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.memoryPressureAllowsPreparation = self.memoryPressure.data.contains(.normal)
            if !self.memoryPressureAllowsPreparation { self.cancelIdlePreparation() }
        }
        memoryPressure.resume()
    }

    deinit {
        memoryPressure.cancel(); idlePreparationWorkItem?.cancel(); recoveryWorkItem?.cancel()
        for prepared in [preparedProcess].compactMap({ $0 }) + Array(retiringPrepared.values) {
            prepared.timeout?.cancel()
            prepared.transport.requestGracefulStop()
        }
        for session in [active, candidate].compactMap({ $0 }) + Array(standby.values) + Array(cancelling.values) + Array(retiring.values) {
            session.transport.requestGracefulStop()
        }
    }

    func updateSpectrumTargets() {
        spectrumDelivery.setWebTargets(([active, candidate].compactMap { $0 } + Array(standby.values)).compactMap { session in
            guard session.request.listensToAudio, session.hello, !session.isRetiring, !session.isCancelling else { return nil }
            return .init(requestID: session.request.id, transport: session.transport)
        })
    }

    var active: Session?
    var candidate: Session?
    var deferredPreparation: DeferredWebSwitchPreparation?
    // A changed target cohort keeps its original endpoint alive until exact
    // physical exit, then rebuilds this still-current ticket in a new session.
    var displayRebuildSource: Session?
    var pendingRecovery: (session: Session, attempt: Int)?
    var recoveryWorkItem: DispatchWorkItem?
    var standby: [ObjectIdentifier: Session] = [:]
    var cancelling: [ObjectIdentifier: Session] = [:]
    final class PreparedProcess {
        let requestID: UUID
        let transport: DaemonProcessTransport
        var frames = DaemonNewlineFrameBuffer()
        var hello = false
#if DEBUG
        var startupHelloReceivedAt: TimeInterval?
#endif
        var isIdle: Bool
        var timeout: DispatchWorkItem?
        init(requestID: UUID, transport: DaemonProcessTransport, isIdle: Bool) {
            self.requestID = requestID; self.transport = transport; self.isIdle = isIdle
        }
    }
    var preparedProcess: PreparedProcess?
    var retiringPrepared: [ObjectIdentifier: PreparedProcess] = [:]
    // Keep immutable version leases until the actual child has exited.
    var retiring: [ObjectIdentifier: Session] = [:]
    var lastAudioDemand = false
    var lastAudioDemandRequestID: UUID?
    // An empty helper may exit or expire before the accepted request's
    // author IO finishes. Only transfer or Manager cancellation ends this claim.
    var authorPreparation: (ticket: PlaybackSwitchTicket, requestID: UUID)?
    let memoryPressure: DispatchSourceMemoryPressure
    var memoryPressureAllowsPreparation = true
    var idlePreparationWorkItem: DispatchWorkItem?

    /// This UUID becomes the next content request's original identity, never
    /// a rewritten identity on a process that has already loaded author content.
    var availablePreparedRequestID: UUID? {
        guard let preparedProcess, preparedProcess.isIdle,
              preparedProcess.transport.isRunning else { return nil }
        return preparedProcess.requestID
    }

    func prepareIdleProcess() {
        guard memoryPressureAllowsPreparation, candidate == nil, preparedProcess == nil, authorPreparation == nil,
              mayPrepareIdleProcess?() != false else { return }
        startPreparedProcess(requestID: UUID(), isIdle: true)
    }

    func scheduleIdlePreparation() {
        idlePreparationWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idlePreparationWorkItem = nil
            guard self.active != nil else { return }
            self.prepareIdleProcess()
        }
        idlePreparationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func cancelIdlePreparation() {
        idlePreparationWorkItem?.cancel(); idlePreparationWorkItem = nil
        if preparedProcess?.isIdle == true { discardPreparedProcess() }
    }

    /// Overlap AppKit initialization with the existing async project analysis.
    /// A completed empty prewarm can be adopted before or after hello.
    func prepareProcess(requestID: UUID, ticket: PlaybackSwitchTicket? = nil) {
        if let ticket {
            authorPreparation = (ticket, requestID)
            recoveryWorkItem?.cancel(); recoveryWorkItem = nil
        }
        cancelPreparation(preservingPreparedRequestID: requestID)
        if let ticket {
            guard authorPreparation?.ticket == ticket, authorPreparation?.requestID == requestID else { return }
        }
        if let preparedProcess, preparedProcess.requestID == requestID,
           preparedProcess.transport.isRunning {
            preparedProcess.isIdle = false
            armPreparationTimeout(preparedProcess, after: 15)
            return
        }
        discardPreparedProcess()
        startPreparedProcess(requestID: requestID, isIdle: false)
    }

    func startPreparedProcess(requestID: UUID, isIdle: Bool) {
        guard let transport = makeTransport(requestID: requestID) else { return }
        let prepared = PreparedProcess(requestID: requestID, transport: transport, isIdle: isIdle)
        preparedProcess = prepared
        transport.onOutput = { [weak self, weak prepared] data in
            guard let self, let prepared, self.preparedProcess === prepared else { return }
            for frame in prepared.frames.append(data) {
                guard frame.count <= WebDaemonProtocol.maximumFrameBytes,
                      let envelope = try? JSONDecoder().decode(WebDaemonEnvelope<WebDaemonEvent>.self, from: frame),
                      envelope.version == WebDaemonProtocol.version, envelope.requestID == requestID,
                      case .hello = envelope.payload, !prepared.hello else {
                    self.cancelPreparedProcess(requestID: requestID); return
                }
                prepared.hello = true
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--mwx-debug-web-startup-report") {
                    prepared.startupHelloReceivedAt = ProcessInfo.processInfo.systemUptime
                }
#endif
            }
            if prepared.frames.pendingByteCount > WebDaemonProtocol.maximumFrameBytes {
                self.cancelPreparedProcess(requestID: requestID)
            }
        }
        transport.onTermination = { [weak self, weak prepared] _ in
            guard let self, let prepared else { return }
            prepared.timeout?.cancel()
            if self.preparedProcess === prepared { self.preparedProcess = nil }
            self.retiringPrepared.removeValue(forKey: ObjectIdentifier(prepared))
            prepared.transport.closeIO()
        }
        armPreparationTimeout(prepared, after: isIdle ? 30 : 15)
        do { try transport.start() }
        catch { cancelPreparedProcess(requestID: requestID) }
    }

    func armPreparationTimeout(_ prepared: PreparedProcess, after seconds: TimeInterval) {
        prepared.timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak prepared] in
            guard let self, let prepared, self.preparedProcess === prepared else { return }
            self.discardPreparedProcess()
        }
        prepared.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    func cancelPreparedProcess(requestID: UUID) {
        guard preparedProcess?.requestID == requestID else { return }
        discardPreparedProcess()
    }

    func discardPreparedProcess() {
        let prepared = preparedProcess
        preparedProcess = nil
        guard let prepared else { return }
        prepared.timeout?.cancel()
        if prepared.transport.isRunning {
            retiringPrepared[ObjectIdentifier(prepared)] = prepared
        }
        let data = try? DaemonNewlineJSON.encode(WebDaemonEnvelope(
            requestID: prepared.requestID, payload: WebDaemonCommand.shutdown))
        prepared.transport.requestGracefulStop(data, gracePeriod: 1)
    }

#if DEBUG
    var observation: WebDaemonHostObservation? { (candidate ?? active)?.observation }
#endif
    var liveProcessIdentifiers: [Int32] {
        let playback = liveSessions.filter { $0.transport.isRunning }.map { $0.transport.process.processIdentifier }
        let prepared = [preparedProcess].compactMap { $0 } + Array(retiringPrepared.values)
        return playback + prepared.filter { $0.transport.isRunning }.map { $0.transport.process.processIdentifier }
    }
#if DEBUG
    var debugContinuityHandler: (([String: Double]?) -> Void)?
    var debugContinuityStartedHandler: (() -> Void)?
    var debugPreparedProcessReady: Bool { preparedProcess?.hello == true }
    var debugActiveProcessIdentifier: Int32? { active?.transport.process.processIdentifier }
    var debugPreparationFacts: String {
        "memoryAllowed=\(memoryPressureAllowsPreparation) prepared=\(String(describing: preparedProcess?.requestID)) idle=\(String(describing: preparedProcess?.isIdle)) candidate=\(String(describing: candidate?.request.id)) active=\(String(describing: active?.request.id)) pids=\(liveProcessIdentifiers)"
    }
    func debugMeasureContinuity() {
        if let active { send(.debugMeasureContinuity, to: active) }
    }
    func debugTerminateActiveProcess() {
        if let active { kill(active.transport.process.processIdentifier, SIGKILL) }
    }
    var debugNavigationChecksHandler: (([String: Bool]) -> Void)?
    func debugExerciseFailure() {
        if let active { send(.debugExerciseFailure, to: active) }
    }
#endif
    var hasPendingRequest: Bool {
        authorPreparation != nil || candidate != nil || displayRebuildSource != nil || preparedProcess?.isIdle == false
    }
    var activeRequest: WallpaperEngine.WebWallpaperLaunchRequest? { active?.request }

    private var propertySessions: [Session] {
        [active, candidate, displayRebuildSource, pendingRecovery?.session].compactMap { $0 }
    }

    func propertyRequests(recordID: String, entryURL: URL?) -> [WallpaperEngine.WebWallpaperLaunchRequest] {
        var requests = [deferredPreparation?.request].compactMap { $0 }
        requests.append(contentsOf: propertySessions.map(\.request))
        var seen: Set<UUID> = []
        return requests.filter { request in
            guard seen.insert(request.id).inserted else { return false }
            if let owner = request.recordID { return owner == recordID }
            return entryURL.map {
                request.entryURL.resolvingSymlinksInPath().standardizedFileURL == $0.resolvingSymlinksInPath().standardizedFileURL
            } ?? false
        }
    }

    var activeRecordIDs: Set<String> {
        Set(liveSessions.compactMap { $0.request.recordID })
    }
    var inUsePersistentDataStoreIdentifiers: Set<UUID> {
        liveSessions.reduce(into: Set<UUID>()) { $0.formUnion($1.usage) }
    }
    var liveSessions: [Session] {
        var seen: Set<ObjectIdentifier> = []
        return ([active, candidate].compactMap { $0 } + Array(standby.values)
            + Array(cancelling.values) + Array(retiring.values))
            .filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    func launch(_ request: WallpaperEngine.WebWallpaperLaunchRequest,
                runtimeState: WallpaperEngine.WebWallpaperRuntimeState) {
        prepareSwitch(ticket: .init(epoch: 0, id: UUID(), runtime: .web),
            request: request, runtimeState: runtimeState)
    }

    func prepareSwitch(ticket: PlaybackSwitchTicket,
                       request: WallpaperEngine.WebWallpaperLaunchRequest,
                       runtimeState: WallpaperEngine.WebWallpaperRuntimeState) {
        if let candidate, candidate.ticket.epoch > ticket.epoch { return }
        if let active, active.ticket.epoch > ticket.epoch { return }
        if let claim = authorPreparation {
            guard claim.ticket == ticket, claim.requestID == request.id else { return }
            authorPreparation = nil
        }
        displayRebuildSource = nil
        var state = runtimeState
        if !request.listensToAudio { state.spectrumLevels = nil }
        launch(request, state: state, recoveryAttempt: 0, ticket: ticket)
    }

    func launch(_ request: WallpaperEngine.WebWallpaperLaunchRequest,
                state: WallpaperEngine.WebWallpaperRuntimeState, recoveryAttempt: Int,
                ticket: PlaybackSwitchTicket) {
        if let candidate, candidate.visibilityConfirmed, !candidate.isCancelling {
            deferredPreparation = .init(request: request, state: state,
                recoveryAttempt: recoveryAttempt, ticket: ticket)
            return
        }
        idlePreparationWorkItem?.cancel(); idlePreparationWorkItem = nil
        if let candidate { cancelSession(candidate, completion: {}) }
        candidate = nil
        let prepared = preparedProcess
        let reusable = prepared?.requestID == request.id && prepared?.transport.isRunning == true
        if reusable { preparedProcess = nil; prepared?.timeout?.cancel() }
        else { discardPreparedProcess() }
        guard let transport = reusable ? prepared?.transport : makeTransport(requestID: request.id) else {
            switchFailed?(ticket, String(localized: "The web host executable isn’t available"))
            eventHandler?(.failed(message: String(localized: "The web host executable isn’t available"), requestID: request.id))
            schedulePendingRecoveryIfPossible()
            return
        }
        let session = Session(request: request, state: state, transport: transport,
            recoveryAttempt: recoveryAttempt, ticket: ticket)
        if reusable, let prepared { session.frames = prepared.frames }
#if DEBUG
        if reusable { session.startupTiming?.helloReceivedAt = prepared?.startupHelloReceivedAt }
#endif
        candidate = session
        transport.onOutput = { [weak self, weak session] data in
            guard let self, let session else { return }
            self.consume(data, from: session)
        }
        transport.onTermination = { [weak self, weak session] _ in
            guard let self, let session else { return }
            self.didExit(session)
        }
        armSessionTimeout(session, after: 45, message: String(localized: "Web wallpaper preparation timed out; keeping the current wallpaper"))
        publishAudioDemand(force: true)
        if reusable {
            if prepared?.hello == true { receive(.hello, from: session) }
        } else {
            do { try transport.start() }
            catch {
                // A failed Process.run() has no exit receipt. A child that
                // started before a reader failed still owes its normal exit.
                let expectsExit = transport.isRunning
                fail(session, message: error.localizedDescription, expectsExit: expectsExit)
                if !expectsExit { schedulePendingRecoveryIfPossible() }
            }
        }
    }

    func makeTransport(requestID: UUID) -> DaemonProcessTransport? {
        guard DaemonPlaybackProcessRegistry.shared.acceptsNewProcesses,
              let executable = Bundle.main.executableURL else { return nil }
        var arguments = [WebDaemonProtocol.flag, requestID.uuidString]
#if DEBUG
        let inherited = ProcessInfo.processInfo.arguments
        if inherited.contains("--mwx-debug-web-startup-report") {
            arguments.append("--mwx-debug-web-startup-timing")
        }
        for flag in ["--mwx-debug-web-evidence-dir", "--mwx-debug-web-interaction"] {
            if let index = inherited.firstIndex(of: flag), inherited.indices.contains(index + 1) {
                arguments += [flag, inherited[index + 1]]
            }
        }
#endif
        let transport = DaemonProcessTransport(executableURL: executable, arguments: arguments,
                                               playbackRenderer: true)
        transport.onError = { text in
#if DEBUG
        NSLog("MWX WEB HOST: %@", String(text.prefix(2000)))
#endif
 }
        return transport
    }

    func cancelPreparation(preservingPreparedRequestID: UUID? = nil) {
        idlePreparationWorkItem?.cancel(); idlePreparationWorkItem = nil
        if preparedProcess?.requestID != preservingPreparedRequestID { discardPreparedProcess() }
        if deferredPreparation?.request.id != preservingPreparedRequestID { deferredPreparation = nil }
        if displayRebuildSource?.request.id != preservingPreparedRequestID { displayRebuildSource = nil }
        if let candidate, !candidate.visibilityConfirmed { cancelSession(candidate, completion: {}) }
        publishAudioDemand(force: true)
    }

    func captureSurfaceFrame(completion: @escaping (NSImage?) -> Void) {
        guard let session = active else { completion(nil); return }
        let id = UUID()
        session.captures[id] = completion
        send(.captureFrame(id), to: session)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak session] in
            session?.captures.removeValue(forKey: id)?(nil)
        }
    }

    func updateDisplayConfiguration(multiDisplayEnabled: Bool) {
        pendingRecovery?.session.request.multiDisplayEnabled = multiDisplayEnabled
        deferredPreparation?.request.multiDisplayEnabled = multiDisplayEnabled
        displayRebuildSource?.request.multiDisplayEnabled = multiDisplayEnabled
        if let candidate {
            let changed = candidate.request.multiDisplayEnabled != multiDisplayEnabled
            if candidate.visibilityConfirmed {
                candidate.displayScopeAfterHandoff = changed ? multiDisplayEnabled : nil
            } else if changed {
                candidate.request.multiDisplayEnabled = multiDisplayEnabled
                if candidate.hello { rebuildCandidateSession(candidate) }
            }
        }
        for session in [active].compactMap({ $0 }) + Array(standby.values)
            where session.request.multiDisplayEnabled != multiDisplayEnabled {
            session.request.multiDisplayEnabled = multiDisplayEnabled
            if session.hello { send(.displays(multiDisplayEnabled), to: session) }
        }
    }

    func handle(_ command: WallpaperEngine.WebWallpaperRuntimeCommand) {
        if case .stop = command {
            authorPreparation = nil
            idlePreparationWorkItem?.cancel(); idlePreparationWorkItem = nil
            discardPreparedProcess()
            deferredPreparation = nil
            displayRebuildSource = nil
            pendingRecovery = nil; recoveryWorkItem?.cancel(); recoveryWorkItem = nil
            let id = candidate?.request.id ?? active?.request.id
            for session in liveSessions { retire(session) }
            candidate = nil; active = nil; standby.removeAll(); cancelling.removeAll()
            updateSpectrumTargets()
            lastAudioDemand = false
            if let id { eventHandler?(.stopped(requestID: id)) }
            return
        }
        if case let .applyProperties(update) = command {
            if deferredPreparation?.request.id == update.requestID {
                deferredPreparation?.request.apply(update)
            } else if let session = propertySessions.first(where: { $0.request.id == update.requestID }),
                      session.request.apply(update),
                      session.hello, !session.didObserveExit, !session.isCancelling, !session.isRetiring {
                send(.runtime(command), to: session)
            }
            return
        }
        deferredPreparation?.state.applyPlaybackPolicy(command)
        var policySessions = [active, candidate].compactMap { $0 } + Array(standby.values)
        if let displayRebuildSource { policySessions.append(displayRebuildSource) }
        if let pending = pendingRecovery?.session,
           !policySessions.contains(where: { $0 === pending }) { policySessions.append(pending) }
        for session in policySessions {
            if case let .pushAudioSpectrum(levels) = command {
                guard session.request.listensToAudio else { continue }
                session.state.spectrumLevels = levels
            } else {
                session.state.applyPlaybackPolicy(command)
            }
            if session.hello, !session.didObserveExit { send(.runtime(command), to: session) }
        }
    }

    func consume(_ data: Data, from session: Session) {
        guard !session.isRetiring,
              active === session || candidate === session || standby[ObjectIdentifier(session)] != nil
                || cancelling[ObjectIdentifier(session)] != nil else { return }
        for frame in session.frames.append(data) {
            guard frame.count <= WebDaemonProtocol.maximumFrameBytes,
                  let envelope = try? JSONDecoder().decode(WebDaemonEnvelope<WebDaemonEvent>.self, from: frame),
                  envelope.version == WebDaemonProtocol.version,
                  envelope.requestID == session.request.id else {
                fail(session, message: String(localized: "The Web host returned invalid protocol data")); return
            }
            receive(envelope.payload, from: session)
        }
        if session.frames.pendingByteCount > WebDaemonProtocol.maximumFrameBytes {
            fail(session, message: String(localized: "Web host protocol data exceeds the limit"))
        }
    }

    func receive(_ event: WebDaemonEvent, from session: Session) {
        switch event {
#if DEBUG
        case let .observation(value): session.observation = value
        case let .debugNavigationChecks(checks): debugNavigationChecksHandler?(checks)
        case .debugContinuityStarted: debugContinuityStartedHandler?()
        case let .debugContinuity(stats): debugContinuityHandler?(stats)
#endif
        case .hello:
#if DEBUG
            NSLog("MWX WEB STARTUP request=%@ stage=process elapsedMs=%.1f", session.request.id.uuidString,
                  (ProcessInfo.processInfo.systemUptime - session.startedAt) * 1_000)
#endif
            guard !session.hello else { fail(session, message: String(localized: "Duplicate Web host handshake")); return }
            session.hello = true
#if DEBUG
            if session.startupTiming != nil, session.startupTiming?.helloReceivedAt == nil {
                session.startupTiming?.helloReceivedAt = ProcessInfo.processInfo.systemUptime
            }
#endif
#if DEBUG
            session.startupTiming?.launchEnqueuedAt = ProcessInfo.processInfo.systemUptime
#endif
            send(.launch(.init(session.request, state: session.state)), to: session)
            updateSpectrumTargets()
        case let .host(event):
            switch event {
            case let .failed(message, _): fail(session, message: message)
            case let .audioSpectrumDemandChanged(active, _):
                session.audioDemand = active; publishAudioDemand()
            case .accepted:
                if candidate === session { eventHandler?(event) }
            case .ready, .stopped: break
            }
        case let .capturedFrame(id, data):
            session.captures.removeValue(forKey: id)?(data.flatMap(NSImage.init(data:)))
        case let .preparationCohort(cohort): receivePreparedCohort(cohort, from: session)
        case let .activationConfirmed(identity, evidence):
            guard candidate === session, !session.isCancelling, !session.visibilityConfirmed,
                  session.activationIdentity == identity,
                  let cohort = session.preparedCohort,
                  evidence.count == cohort.surfaces.count, !evidence.isEmpty,
                  Set(evidence.map(\.displayID)).count == evidence.count,
                  evidence.allSatisfy({ value in
                      value.expectedPID == session.transport.process.processIdentifier
                        && cohort.surfaces.contains { $0.displayID == value.displayID && $0.windowID == value.windowID }
                        && PlaybackSurfaceVisibility.evaluate(value) == .confirmed
                  }) else { return }
#if DEBUG
            session.startupTiming?.activationConfirmedAcceptedAt = ProcessInfo.processInfo.systemUptime
#endif
            session.visibilityConfirmed = true
            session.timeout?.cancel(); session.timeout = nil
            if let switchVisible { switchVisible(session.ticket, session.executionID) }
            else { finalizeSession(session, identity: identity) }
        case let .activationDeferred(identity, _):
            guard candidate === session, session.activationSent, !session.visibilityConfirmed,
                  !session.isCancelling, !session.isRetiring, !session.didObserveExit,
                  session.activationIdentity == identity else { return }
            // The child abandoned this activation. Let normal cancellation
            // withdraw its output before restoring the previous wallpaper.
            fail(session, message: String(localized: "Wallpaper Switch Failed"))
        case let .activationFailed(identity, message):
            guard session.activationIdentity == identity else { return }
            fail(session, message: message)
        case let .activationCancelled(identity):
            guard session.isCancelling, !session.isRetiring,
                  session.activationIdentity == identity else { return }
            finishSessionCancellation(session)
            retire(session)
        case let .outputActivityChanged(id, actual):
            guard !session.outputActivityAwaitingExit.contains(id),
                  let pending = session.outputActivityCompletions.removeValue(forKey: id) else { return }
            pending.completion(actual == pending.desired)
        case let .usage(ids): session.usage = Set(ids)
        case .mediaReplayRequested:
            guard session.mediaNeedsContent != nil else { return }
            session.lastMediaArtworkKey = nil
            sendMedia(SystemMediaService.shared.currentSnapshot, to: session)
        case let .mediaDemand(needsMedia):
            session.mediaNeedsContent = needsMedia
            session.lastMediaArtworkKey = nil
            guard let needsMedia else {
                SystemMediaService.shared.unsubscribe(session.mediaConsumer); return
            }
            SystemMediaService.shared.subscribe(session.mediaConsumer, needsMedia: needsMedia,
                                               needsWebArtwork: needsMedia) { [weak self, weak session] snapshot in
                guard let self, let session, !session.isRetiring,
                      self.active === session || self.candidate === session else { return }
                self.sendMedia(snapshot, to: session)
            }
#if DEBUG
        case let .diagnostics(values):
            for value in values {
                WebRuntimeDiagnosticsStore.shared.record(type: value.type,
                    severity: .init(rawValue: value.severity) ?? .warning, message: value.message,
                    recordID: session.request.recordID, screenID: value.screenID, url: value.url)
            }
#endif
        case let .error(message): fail(session, message: message)
        }
    }

    func sendMedia(_ snapshot: SystemMediaSnapshot, to session: Session) {
        let web = WebDaemonMediaSnapshot(snapshot, previous: session.lastMediaArtworkKey)
        session.lastMediaArtworkKey = web.artworkKey
        send(.media(web), to: session)
    }

    func updateAudioListening(_ enabled: Bool, recordID: String, silence: [Float]) {
        if deferredPreparation?.request.recordID == recordID {
            deferredPreparation?.request.listensToAudio = enabled
            if !enabled { deferredPreparation?.state.spectrumLevels = nil }
        }
        var changed = false
        var silenceTargets: [Session] = []
        for session in propertySessions + Array(standby.values)
            where session.request.recordID == recordID && session.request.listensToAudio != enabled {
            changed = true
            session.request.listensToAudio = enabled
            if !enabled {
                session.state.spectrumLevels = nil
                if session.hello, !session.didObserveExit, !session.isCancelling, !session.isRetiring {
                    silenceTargets.append(session)
                }
            }
        }
        if changed { publishAudioDemand() }
        // Withdraw targets from the capture worker before sending the final zero.
        for session in silenceTargets { send(.runtime(.pushAudioSpectrum(silence)), to: session) }
    }

    var audioSpectrumRequested: Bool {
        [active, candidate].compactMap { $0 }.contains {
            $0.request.listensToAudio && $0.audioDemand && !$0.isRetiring && !$0.isCancelling && $0.transport.isRunning
        }
    }

    func publishAudioDemand(force: Bool = false) {
        updateSpectrumTargets()
        let demanded = audioSpectrumRequested
        guard force || demanded != lastAudioDemand,
              let requestID = candidate?.request.id ?? active?.request.id ?? lastAudioDemandRequestID else { return }
        lastAudioDemand = demanded
        // Removing the last uncommitted candidate must still withdraw its
        // aggregate demand; no committed session will emit stopped for it.
        lastAudioDemandRequestID = demanded ? requestID : nil
        eventHandler?(.audioSpectrumDemandChanged(demanded, requestID: requestID))
    }

    func send(_ command: WebDaemonCommand, to session: Session) {
        guard !session.isRetiring else { return }
        guard let data = try? DaemonNewlineJSON.encode(WebDaemonEnvelope(requestID: session.request.id, payload: command)),
              data.count <= WebDaemonProtocol.maximumFrameBytes else {
            fail(session, message: String(localized: "Failed to encode the Web host command, or it exceeds the limit")); return
        }
        let sent = command.isLatestValue ? session.transport.sendLatest(data) : session.transport.sendRequired(data)
        if !sent { fail(session, message: String(localized: "The Web host command channel is unavailable")) }
    }

    func fail(_ session: Session, message: String, expectsExit: Bool = true) {
        guard !session.isRetiring, !session.isCancelling else { return }
        let requestID = session.request.id
        if active === session {
            session.shouldRecoverOnExit = true
            switchFailed?(session.ticket, message)
            retire(session)
            return
        }
        withdrawReplacement(session, expectsExit: expectsExit)
        if session.recoveryAttempt > 0 || session.visibilityConfirmed {
            eventHandler?(.stopped(requestID: session.request.id))
            switchLost?(session.ticket, message)
        } else { switchFailed?(session.ticket, message) }
        cancelSession(session, completion: {})
        eventHandler?(.failed(message: message, requestID: requestID))
        publishAudioDemand(force: true)
        runDeferredPreparationIfPossible()
    }

    func retire(_ session: Session) {
        guard !session.didObserveExit else { return }
        // Establish physical retention before consulting Process.isRunning or
        // withdrawing logical references; the exit callback may already be queued.
        retiring[ObjectIdentifier(session)] = session
        guard !session.isRetiring else {
            if !session.transport.isRunning { didExit(session) }
            return
        }
        session.timeout?.cancel(); session.timeout = nil
        let captures = session.captures.values
        session.captures.removeAll()
        captures.forEach { $0(nil) }
        SystemMediaService.shared.unsubscribe(session.mediaConsumer)
        session.isRetiring = true
        updateSpectrumTargets()
        if !session.transport.isRunning { didExit(session); return }
        standby.removeValue(forKey: ObjectIdentifier(session))
        cancelling.removeValue(forKey: ObjectIdentifier(session))
        let data = try? DaemonNewlineJSON.encode(WebDaemonEnvelope(
            requestID: session.request.id, payload: WebDaemonCommand.shutdown))
        session.transport.requestGracefulStop(data, gracePeriod: 1)
    }

    func didExit(_ session: Session) {
        guard !session.didObserveExit else { return }
        session.didObserveExit = true
        session.timeout?.cancel()
        SystemMediaService.shared.unsubscribe(session.mediaConsumer)
        session.transport.closeIO()
        if session.isRetiring, !session.shouldRecoverOnExit, session.committedAt != nil {
            eventHandler?(.stopped(requestID: session.request.id))
        }
        finishSessionCancellation(session)
        let retirements = session.retirementCompletions
        session.retirementCompletions.removeAll()
        retirements.forEach { $0() }
        let outputCallbacks = session.outputActivityCompletions.values
        session.outputActivityCompletions.removeAll()
        outputCallbacks.forEach { $0.completion(!$0.desired) }
        standby.removeValue(forKey: ObjectIdentifier(session))
        cancelling.removeValue(forKey: ObjectIdentifier(session))
        retiring.removeValue(forKey: ObjectIdentifier(session))
        if session.isRetiring && !session.shouldRecoverOnExit { return }
        if candidate === session {
            fail(session, message: String(localized: "The Web wallpaper preparation process exited unexpectedly"))
            // This was the physical-exit callback. Once failure clears the
            // candidate, there won't be a later cancellation exit to recheck recovery.
            schedulePendingRecoveryIfPossible()
            return
        }
        guard active === session else { return }
        active = nil
        updateSpectrumTargets()
        let attempt = session.committedAt.map {
            ProcessInfo.processInfo.systemUptime - $0 >= 15 ? 0 : session.recoveryAttempt
        } ?? session.recoveryAttempt
        guard attempt < 2 else {
            eventHandler?(.stopped(requestID: session.request.id))
            switchLost?(session.ticket, String(localized: "The web host keeps exiting"))
            eventHandler?(.failed(message: String(localized: "The web host keeps exiting"), requestID: session.request.id))
            return
        }
        pendingRecovery = (session, attempt + 1)
        schedulePendingRecoveryIfPossible()
    }
}

private extension WallpaperEngine.WebWallpaperRuntimeState {
    /// The launch seed for a queued replacement follows the same controls as
    /// a live process. Frequency samples are still handled by live sessions.
    mutating func applyPlaybackPolicy(_ command: WallpaperEngine.WebWallpaperRuntimeCommand) {
        switch command {
        case .pause:
            paused = true
        case let .resume(rate):
            paused = false
            playbackRate = rate
        case let .setVolume(value):
            volume = value
        case let .setPlaybackRate(rate):
            playbackRate = rate
        case let .setFrameRateSuggestion(suggestion):
            frameRateSuggestion = suggestion
        case .pushAudioSpectrum, .applyProperties, .stop:
            break
        }
    }
}
