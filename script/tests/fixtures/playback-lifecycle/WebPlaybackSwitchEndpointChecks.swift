import AppKit
import Foundation

@MainActor
func checkWebPlaybackSwitchEndpoints() throws {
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
        adapter.prepareSwitch(ticket: endpointFixtureTicket(.web), request: request,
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
        adapter.receive(.activationConfirmed(session.activationIdentity!, [endpointFixtureEvidence(display: 1, pid: session.transport.process.processIdentifier)]), from: session)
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
    invalidTelemetryAdapter.prepareSwitch(ticket: endpointFixtureTicket(.web), request: wa.request, runtimeState: wa.state)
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
    let queuedWebTicket = endpointFixtureTicket(.web)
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
    let delayedTicket = endpointFixtureTicket(.web)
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
    let policyBeforeOutputHold = wd.state
    precondition(policyBeforeOutputHold.volume == 0.31 && policyBeforeOutputHold.playbackRate == 1.25
        && !policyBeforeOutputHold.paused, "live WD lost the latest runtime policy")
    var outputDone: Bool? = nil
    webD.setOutputActive(false) { outputDone = $0 }
    let activity = wd.outputActivityCompletions.keys.first!
    adapter.receive(.outputActivityChanged(activity, false), from: wd)
    precondition(outputDone == true && wd.state.volume == policyBeforeOutputHold.volume
        && wd.state.playbackRate == policyBeforeOutputHold.playbackRate
        && wd.state.paused == policyBeforeOutputHold.paused,
        "confirming a hidden output mutated its playback policy")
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
    let originalTicket = endpointFixtureTicket(.web)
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
    recoveryAdapter.prepareSwitch(ticket: endpointFixtureTicket(.web), request: wd.request, runtimeState: wd.state)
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
        [endpointFixtureEvidence(display: 1, pid: committedA.transport.process.processIdentifier)]), from: committedA)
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
        [endpointFixtureEvidence(display: 1, pid: oldToggle.transport.process.processIdentifier)])
    toggleAdapter.consume(try DaemonNewlineJSON.encode(WebDaemonEnvelope(
        requestID: oldToggle.request.id, payload: delayedB)), from: oldToggle)
    precondition(!transaction.cancellations.isEmpty && !nextC.activationSent)
    oldToggle.transport.end()
    precondition(transaction.cancellations.isEmpty && nextC.activationSent
        && toggleAdapter.candidate === nextC && toggleAdapter.displayRebuildSource == nil,
        "old display rebuild stole C after its cancellation barrier completed")
    toggleAdapter.receive(.activationConfirmed(nextC.activationIdentity!,
        [endpointFixtureEvidence(display: 1, pid: nextC.transport.process.processIdentifier)]), from: nextC)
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
        let selected = endpointFixtureTicket(.web)
        host.prepareSwitch(ticket: selected, request: request, runtimeState: wa.state)
        let candidate = host.candidate!
        feedPrepared(host, candidate)
        endpoint!.activate()
        host.receive(.activationConfirmed(candidate.activationIdentity!,
            [endpointFixtureEvidence(display: 1, pid: candidate.transport.process.processIdentifier)]), from: candidate)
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
    let rebuildTicket = endpointFixtureTicket(.web)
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
    restartAdapter.prepareSwitch(ticket: endpointFixtureTicket(.web), request: duplicate, runtimeState: wd.state)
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
    checkWebAuthorPreparationRecovery()
    try checkExitedWebCandidateRecovery()
    try checkWebOffSpaceActivation()
    try checkInvalidatedWebCandidateExitBarrier()
}

@MainActor
final class WebExitRecoveryTrace {
    let adapter = WebDaemonHostAdapter(spectrumDelivery: .init())
    var tx = PlaybackSwitchTransaction()
    var endpoints: [UUID: PlaybackSwitchEndpoint] = [:]
    var failed: [PlaybackSwitchTicket] = [], lost: [PlaybackSwitchTicket] = []
    var commits: [(PlaybackSwitchTicket, Bool)] = []
    var nextWindow: UInt32 = 40

    init() {
        adapter.switchPrepared = { [weak self] ticket, endpoint in
            guard let self else { return }
            self.endpoints[endpoint.id] = endpoint
            self.apply(self.tx.prepared(ticket, executionID: endpoint.id))
        }
        adapter.switchVisible = { [weak self] ticket, id in
            guard let self else { return }
            self.apply(self.tx.visible(ticket, executionID: id))
        }
        adapter.switchFailed = { [weak self] ticket, reason in
            guard let self else { return }
            self.apply(self.tx.failed(ticket, reason: reason))
        }
        adapter.switchLost = { [weak self] ticket, reason in
            guard let self else { return }
            self.apply(self.tx.lost(ticket, reason: reason))
        }
    }

    func apply(_ effects: [PlaybackSwitchTransaction.Effect]) {
        for effect in effects {
            switch effect {
            case let .cancel(barrier, selection):
                let done = {
                    if let id = selection.executionID { self.endpoints.removeValue(forKey: id) }
                    self.apply(self.tx.cancelled(barrier))
                }
                if let id = selection.executionID, let ep = endpoints[id] { ep.cancel(done) }
                else { adapter.cancelSwitch(ticket: selection.ticket, completion: done) }
            case let .output(operation):
                if let ep = endpoints[operation.executionID] {
                    ep.setOutputActive(operation.active) { self.apply(self.tx.activityCompleted(operation, succeeded: $0)) }
                } else {
                    apply(tx.activityCompleted(operation, succeeded: false))
                }
            case let .activate(selection):
                endpoints[selection.executionID!]!.activate()
            case let .finalize(selection):
                endpoints[selection.executionID!]!.finalize()
            case let .retire(barrier, selection):
                retire(barrier, selection: selection, next: nil)
            case let .handoff(barrier, old, replacement):
                retire(barrier, selection: old, next: replacement.ticket)
            case let .commit(selection, recovery):
                commits.append((selection.ticket, recovery))
            case let .failed(ticket, _):
                failed.append(ticket)
            case let .lost(ticket, _):
                lost.append(ticket)
            }
        }
    }

    func retire(_ barrier: UUID, selection: PlaybackSwitchTransaction.Selection, next: PlaybackSwitchTicket?) {
        let done = {
            if let id = selection.executionID { self.endpoints.removeValue(forKey: id) }
            self.apply(self.tx.retired(barrier))
        }
        if let id = selection.executionID, let ep = endpoints[id] { ep.retire(next, done) }
        else { done() }
    }

    func start(_ name: String) -> WebDaemonHostAdapter.Session {
        let (ticket, effects) = tx.begin(.web)
        apply(effects)
        let root = URL(fileURLWithPath: "/fixture/"+name, isDirectory: true)
        adapter.prepareSwitch(ticket: ticket, request: .init(entryURL: root.appendingPathComponent("index.html"),
            rootURL: root, propertiesJSON: "{}", source: .steamWorkshop,
            recordID: name, language: "en", runtimeProfile: .standard, multiDisplayEnabled: false),
            runtimeState: .init(paused: false, volume: 0.74, playbackRate: 1.25, spectrumLevels: nil,
                                frameRateSuggestion: 60))
        let candidate = adapter.candidate!
        precondition(candidate.ticket == ticket)
        adapter.receive(.hello, from: candidate)
        return candidate
    }

    func present(_ session: WebDaemonHostAdapter.Session) {
        nextWindow += 1
        let window = nextWindow
        let surface = WebDaemonSurfaceIdentity(displayID: 1, surfaceID: UUID(), navigationGeneration: 1, windowID: window)
        adapter.receive(.preparationCohort(.init(generation: 1, surfaces: [surface])), from: session)
        let identity = session.activationIdentity!
        let frame = PlaybackSurfaceVisibility.Rect(CGRect(x: 0, y: 0, width: 200, height: 100))
        let pid = session.transport.process.processIdentifier
        adapter.receive(.activationConfirmed(identity, [
            .init(displayID: 1, windowID: window, expectedPID: pid, expectedLevel: 3,
                displayExists: true, localFrame: frame, screenFrame: frame, displayFrame: frame,
                localLevel: 3, localAlpha: 1, visible: true, miniaturized: false, onActiveSpace: true,
                serverPID: pid, serverFrame: frame, serverLevel: 3, serverAlpha: 1, onscreen: true)
        ]), from: session)
        precondition(adapter.active === session && tx.committed?.ticket == session.ticket)
    }

    func stoppedAWhilePreparingB() -> (WebDaemonHostAdapter.Session, WebDaemonHostAdapter.Session) {
        let a = start("A")
        present(a)
        let b = start("B")
        a.transport.end()
        precondition(adapter.active == nil && adapter.pendingRecovery?.session === a
            && adapter.candidate === b && adapter.recoveryWorkItem == nil
            && tx.committed?.ticket == a.ticket && tx.pending?.selection.ticket == b.ticket)
        return (a,b)
    }
}

@MainActor
private func checkExitedWebCandidateRecovery() throws {
    for scheduled in [false, true] {
        let trace = WebExitRecoveryTrace(), host = trace.adapter
        let a = trace.start("A")
        trace.present(a)
        if scheduled { a.transport.end() }
        let b = trace.start("B")
        host.updateDisplayConfiguration(multiDisplayEnabled: true)
        if !scheduled { a.transport.end() }
        precondition((host.recoveryWorkItem != nil) == scheduled)
        if let work = host.recoveryWorkItem { work.perform(); work.cancel() }
        precondition(host.candidate == nil && host.pendingRecovery?.session === a && host.displayRebuildSource === b)
        DaemonProcessTransport.failNextStart = scheduled
        b.transport.end()
        if scheduled {
            precondition(trace.failed == [b.ticket] && host.recoveryWorkItem != nil && host.pendingRecovery?.session === a)
        } else {
            precondition(host.candidate?.ticket == b.ticket && host.candidate?.executionID != b.executionID)
        }
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (a, b) = trace.stoppedAWhilePreparingB()
        b.transport.end()
        guard let recoveryWork = trace.adapter.recoveryWorkItem else {
            preconditionFailure("the failed candidate's confirmed exit left committed A without a recovery")
        }
        b.transport.end()
        precondition(trace.failed == [b.ticket] && trace.adapter.recoveryWorkItem === recoveryWork
            && trace.tx.committed?.ticket == a.ticket && trace.tx.pending == nil,
            "the same confirmed exit must not schedule A twice")
        recoveryWork.perform(); recoveryWork.cancel()
        let recovered = trace.adapter.candidate!
        precondition(recovered.ticket == a.ticket && recovered.executionID != a.executionID
            && recovered.recoveryAttempt == 1 && recovered.request.id == a.request.id,
            "recovery is the same selection on a new physical endpoint")
        trace.adapter.receive(.hello, from: recovered)
        let envelope = try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: recovered.transport.sent[0])
        guard case let .launch(input) = envelope.payload else { preconditionFailure("missing Web recovery launch") }
        precondition(!input.state.paused && input.state.volume == 0.74 && input.state.playbackRate == 1.25
            && input.state.frameRateSuggestion == 60, "recovery must use A's original runtime policy")
        trace.present(recovered)
        a.transport.end(); b.transport.end()
        precondition(trace.commits.count == 2 && trace.commits.last?.0 == a.ticket && trace.commits.last?.1 == true
            && trace.adapter.active === recovered && trace.adapter.candidate == nil && trace.adapter.pendingRecovery == nil,
            "stale exits cannot replace or restart a committed recovery")
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (_, b) = trace.stoppedAWhilePreparingB()
        trace.present(b)
        precondition(trace.adapter.active === b && trace.adapter.recoveryWorkItem == nil
            && trace.adapter.pendingRecovery == nil, "successful B must not restart retired A")
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (_, b) = trace.stoppedAWhilePreparingB()
        b.transport.end()
        let recoveryWork = trace.adapter.recoveryWorkItem!
        let c = trace.start("C")
        recoveryWork.perform(); recoveryWork.cancel()
        precondition(trace.adapter.candidate === c && trace.tx.pending?.selection.ticket == c.ticket,
            "a newer C must win over a scheduled recovery")
        trace.present(c)
        precondition(trace.adapter.pendingRecovery == nil)
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (_, b) = trace.stoppedAWhilePreparingB()
        b.transport.end()
        let recoveryWork = trace.adapter.recoveryWorkItem!
        trace.apply(trace.tx.stop())
        trace.adapter.handle(.stop)
        precondition(recoveryWork.isCancelled && trace.adapter.recoveryWorkItem == nil
            && trace.adapter.candidate == nil && trace.adapter.pendingRecovery == nil && trace.tx.committed == nil,
            "Stop revokes the exited ticket and its scheduled recovery")
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (a, b) = trace.stoppedAWhilePreparingB()
        b.transport.end()
        let recoveryWork = trace.adapter.recoveryWorkItem!
        recoveryWork.perform(); recoveryWork.cancel()
        let recovered = trace.adapter.candidate!
        precondition(recovered.ticket == a.ticket)
        recovered.transport.end()
        precondition(trace.lost == [a.ticket] && trace.tx.committed == nil && trace.adapter.candidate == nil
            && trace.adapter.pendingRecovery == nil && trace.adapter.recoveryWorkItem == nil,
            "a recovery that fails before visibility is terminal; do not loop")
    }
    do {
        let trace = WebExitRecoveryTrace()
        let (a, b) = trace.stoppedAWhilePreparingB()
        trace.apply(trace.tx.withdraw(b.ticket))
        precondition(b.isCancelling && trace.adapter.recoveryWorkItem == nil,
            "ordinary cancel must wait for physical exit")
        b.transport.end()
        let recoveryWork = trace.adapter.recoveryWorkItem!
        recoveryWork.perform(); recoveryWork.cancel()
        precondition(trace.adapter.candidate?.ticket == a.ticket && trace.adapter.candidate?.recoveryAttempt == 1,
            "ordinary cancellation should still allow committed A to recover")
    }
}

@MainActor
private func checkWebOffSpaceActivation() throws {
    func prepare(_ trace: WebExitRecoveryTrace, _ session: WebDaemonHostAdapter.Session) -> WebDaemonActivationIdentity {
        trace.nextWindow += 1
        let surface = WebDaemonSurfaceIdentity(displayID: 1, surfaceID: UUID(), navigationGeneration: 1, windowID: trace.nextWindow)
        trace.adapter.receive(.preparationCohort(.init(generation: 1, surfaces: [surface])), from: session)
        return session.activationIdentity!
    }
    func reply(_ trace: WebExitRecoveryTrace, _ session: WebDaemonHostAdapter.Session, active: Bool) {
        guard let id = session.outputActivityCompletions.first(where: { $0.value.desired == active })?.key else {
            preconditionFailure("missing old-output activity request")
        }
        trace.adapter.receive(.outputActivityChanged(id, active), from: session)
    }
    func deferred(_ session: WebDaemonHostAdapter.Session, _ id: WebDaemonActivationIdentity) throws {
        let data = try DaemonNewlineJSON.encode(WebDaemonEnvelope(
            requestID: session.request.id, payload: WebDaemonEvent.activationDeferred(id, "inactive-space")))
        session.transport.onOutput?(data)
    }
    func staged() -> (WebExitRecoveryTrace, WebDaemonHostAdapter.Session, WebDaemonHostAdapter.Session, WebDaemonActivationIdentity) {
        let trace = WebExitRecoveryTrace()
        let old = trace.start("A"); trace.present(old)
        let next = trace.start("B")
        return (trace, old, next, prepare(trace, next))
    }
    do {
        let (trace, old, next, identity) = staged()
        try deferred(next, identity)
        precondition(!next.activationSent && trace.failed.isEmpty && trace.adapter.candidate === next,
            "off-Space before the activation command cannot cancel the candidate")
        reply(trace, old, active: false)
        precondition(next.activationSent && !next.visibilityConfirmed && !trace.tx.committedOutputActive)
        let stale = WebDaemonActivationIdentity(generation: identity.generation, activationID: UUID())
        let staleGeneration = WebDaemonActivationIdentity(generation: identity.generation - 1, activationID: identity.activationID)
        try deferred(next, stale)
        try deferred(next, staleGeneration)
        precondition(trace.failed.isEmpty && trace.adapter.candidate === next)
        try deferred(next, identity)
        precondition(trace.failed == [next.ticket] && next.isCancelling && !next.didObserveExit
            && trace.adapter.active === old && trace.tx.pending == nil && !trace.tx.cancellations.isEmpty,
            "the real off-Space reply must fail preparation immediately without manufacturing exit")
        try deferred(next, identity)
        trace.adapter.receive(.activationCancelled(stale), from: next)
        precondition(trace.failed == [next.ticket] && old.outputActivityCompletions.isEmpty && !trace.tx.cancellations.isEmpty,
            "duplicates and a stale cancellation cannot restore the old output")
        trace.adapter.receive(.activationCancelled(identity), from: next)
        precondition(!next.didObserveExit && next.transport.stopRequested && trace.tx.cancellations.isEmpty,
            "the real cancellation acknowledgement, not off-Space, closes the output barrier")
        reply(trace, old, active: true)
        next.transport.end()
        precondition(trace.tx.committedOutputActive && trace.adapter.active === old && trace.tx.committed?.ticket == old.ticket
            && old.state.volume == 0.74 && old.state.playbackRate == 1.25 && !old.state.paused,
            "old wallpaper resumes without changing its authored playback policy")
        let retried = trace.start("B-reselected")
        precondition(retried.ticket != next.ticket && trace.adapter.candidate === retried)
    }
    do {
        let (trace, old, next, identity) = staged()
        reply(trace, old, active: false)
        let engine = WallpaperEngine()
        engine.dedicatedWebHostAdapter = trace.adapter
        let start = next.transport.sent.count
        for volume: Float in [0, 37.5, 0] { engine.setVolume(volume) }
        let latest = try next.transport.sent.dropFirst(start).map {
            try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: $0)
        }
        let volumes = latest.compactMap { message -> Float? in
            guard message.requestID == next.request.id,
                  case let .runtime(.setVolume(volume)) = message.payload else { return nil }
            return volume
        }
        precondition(next.activationSent && !next.visibilityConfirmed && !trace.tx.committedOutputActive
            && latest.count == 3 && volumes == [0, 0.375, 0]
            && next.state.volume == 0 && old.state.volume == 0,
            "latest user volume must reach the exact activating wallpaper without authorizing output")
        trace.adapter.receive(.outputActivityChanged(UUID(), true), from: old)
        precondition(!trace.tx.committedOutputActive && !next.visibilityConfirmed)
        let surface = next.preparedCohort!.surfaces[0]
        let visible = WebDaemonEvent.activationConfirmed(identity,
            [endpointFixtureEvidence(display: 1, window: surface.windowID, pid: next.transport.process.processIdentifier)])
        trace.adapter.receive(visible, from: next)
        trace.adapter.receive(visible, from: next)
        precondition(next.visibilityConfirmed && trace.adapter.candidate === next && old.transport.stopRequested)
        try deferred(next, identity)
        precondition(trace.failed.isEmpty && trace.adapter.candidate === next,
            "late off-Space cannot downgrade an already proven visible candidate")
        old.transport.end()
        precondition(trace.adapter.active === next && next.state.volume == 0)
    }
    do {
        let (trace, old, next, identity) = staged()
        reply(trace, old, active: false)
        let replacement = trace.start("C")
        try deferred(next, identity)
        precondition(trace.failed.isEmpty && trace.adapter.candidate === replacement
            && trace.tx.pending?.selection.ticket == replacement.ticket)
    }
    do {
        let (trace, old, next, identity) = staged()
        reply(trace, old, active: false)
        try deferred(next, identity)
        precondition(!next.didObserveExit && !trace.tx.cancellations.isEmpty)
        next.transport.end()
        precondition(next.didObserveExit && trace.tx.cancellations.isEmpty)
        reply(trace, old, active: true)
        precondition(trace.adapter.active === old && trace.tx.committedOutputActive,
            "actual exit also restores A when the cancelled helper sends no acknowledgement")
    }
    do {
        let (trace, old, next, identity) = staged()
        reply(trace, old, active: false)
        try deferred(next, identity)
        trace.apply(trace.tx.stop())
        trace.adapter.handle(.stop)
        next.transport.end(); old.transport.end()
        try deferred(next, identity)
        precondition(trace.tx.committed == nil && trace.adapter.active == nil && trace.adapter.candidate == nil
            && trace.adapter.pendingRecovery == nil && trace.adapter.recoveryWorkItem == nil,
            "Stop or an old terminal receipt must not resurrect playback")
    }
}

@MainActor
private func checkInvalidatedWebCandidateExitBarrier() throws {
    func stage() throws -> (WebExitRecoveryTrace, WebDaemonHostAdapter.Session, WebDaemonHostAdapter.Session) {
        let trace=WebExitRecoveryTrace()
        let a=trace.start("old"); trace.present(a)
        let b=trace.start("reload-during-candidate")
        let surface=WebDaemonSurfaceIdentity(displayID:1,surfaceID:UUID(),navigationGeneration:5,windowID:104)
        trace.adapter.receive(.preparationCohort(.init(generation:9,surfaces:[surface])),from:b)
        let removal = a.outputActivityCompletions.first(where:{!$0.value.desired})!.key
        trace.adapter.receive(.outputActivityChanged(removal,false),from:a)
        precondition(b.activationSent && !b.visibilityConfirmed && !trace.tx.committedOutputActive)
        let id=b.activationIdentity!
        for e: WebDaemonEvent in [.activationFailed(id,"web-presentation-invalidated"), .error("web-presentation-invalidated")] {
            b.transport.onOutput?(try DaemonNewlineJSON.encode(WebDaemonEnvelope(requestID:b.request.id,payload:e)))
        }
        precondition(trace.tx.pending==nil && trace.failed==[b.ticket] && trace.tx.cancellations.count==1)
        precondition(trace.adapter.active === a && trace.tx.committed?.ticket==a.ticket
            && a.outputActivityCompletions.isEmpty && b.isCancelling && !b.transport.stopRequested)
        let cancel=try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self,from:b.transport.sent.last!)
        guard case let .cancelActivation(requestID) = cancel.payload, requestID==id else {
            preconditionFailure("parent must cancel exact activation")
        }
        return (trace,a,b)
    }
    do {
        let (trace,a,b) = try stage()
        precondition(!b.didObserveExit && trace.tx.cancellations.count==1 && a.outputActivityCompletions.isEmpty)
        b.transport.end()
        precondition(b.didObserveExit && trace.tx.cancellations.isEmpty && !b.transport.stopRequested)
        let resume=a.outputActivityCompletions.first(where:{$0.value.desired})!.key
        trace.adapter.receive(.outputActivityChanged(resume,true),from:a)
        precondition(trace.tx.committed?.ticket==a.ticket && trace.tx.committedOutputActive)
        b.transport.end()
        precondition(trace.failed==[b.ticket] && trace.commits.count==1)
    }
    do {
        let (trace,a,b) = try stage()
        let c=trace.start("new-C")
        let surface=WebDaemonSurfaceIdentity(displayID:1,surfaceID:UUID(),navigationGeneration:1,windowID:110)
        trace.adapter.receive(.preparationCohort(.init(generation:1,surfaces:[surface])),from:c)
        precondition(!c.activationSent && !b.didObserveExit && a.outputActivityCompletions.isEmpty)
        b.transport.end(); b.transport.end()
        precondition(trace.tx.committed?.ticket==a.ticket && trace.tx.pending?.selection.ticket==c.ticket
                     && c.activationSent && a.outputActivityCompletions.isEmpty && trace.failed==[b.ticket])
        trace.apply(trace.tx.stop())
        trace.adapter.handle(.stop)
        c.transport.end(); a.transport.end()
        precondition(trace.tx.committed==nil && trace.adapter.active==nil && trace.adapter.candidate==nil)
        print("new C and Stop keep physical boundaries and cannot resurrect A")
    }
}
