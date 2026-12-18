import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// PRODUCTION_PROTOCOL
struct WindowLevel { let rawValue = 0 }
@MainActor final class Window {
    var visible = false
    var onActiveSpace = true
    var windowNumber = 0

    private(set) var outCalls = 0
    func orderOut(_ ignored: Any?) { outCalls += 1 }
}
typealias NSRect=CGRect
final class WKSnapshotConfiguration { var rect=CGRect.zero; var afterScreenUpdates=false }
@MainActor final class WebView {
    let bounds=CGRect(x:0,y:0,width:10,height:10)
    var pending: [((Int?,Error?)->Void)] = []
    var volumeCommands: [String] = []
    let endpoint = FrameEndpoint()
    func takeSnapshot(with config:WKSnapshotConfiguration, completion: @escaping (Int?,Error?)->Void) {
        precondition(config.afterScreenUpdates)
        pending.append(completion)
    }
}
typealias WKWebView = WebView
@MainActor final class Surface {
    let screenID: UInt32
    let window=Window()
    let webView=WebView()
    let id = UUID()
    let mediaPlaybackGate = NativeMediaArming()
    init(_ screenID: UInt32) { self.screenID = screenID; window.windowNumber = Int(screenID) + 99 }
}
nonisolated enum PlaybackSurfaceVisibility {
    struct Evidence { let display: UInt32; let visible: Bool; let onSpace: Bool }
    enum Decision: Equatable { case confirmed, deferredOffSpace, retry(String) }
    @MainActor static var observedDisplays: [UInt32] = []
    @MainActor static func observe(window: Window, displayID: UInt32, expectedLevel: Int) -> Evidence {
        observedDisplays.append(displayID)
        return .init(display: displayID, visible: window.visible, onSpace: window.onActiveSpace)
    }
    static func evaluate(_ e: Evidence) -> Decision {
        if !e.visible { return .retry("controlled-window-awaiting-visible") }
        return e.onSpace ? .confirmed : .deferredOffSpace
    }
}
// HostActivity tests initiation separately from the held process receipt.
@MainActor final class NativeMediaArming {
    private(set) var calls: [Bool] = []
    func setSuspended(_ value: Bool) { calls.append(value) }
}
typealias WebRuntimeCommand = WallpaperEngine.WebWallpaperRuntimeCommand
enum WallpaperEngine {
    struct WebWallpaperPropertyUpdate: Codable {}
    // PRODUCTION_RUNTIME_STATE
    // PRODUCTION_RUNTIME_COMMAND
}
struct WebDaemonLaunch: Codable {
    var entryURL = URL(fileURLWithPath: "/fixture/index.html")
    var rootURL = URL(fileURLWithPath: "/fixture", isDirectory: true)
    let state: WallpaperEngine.WebWallpaperRuntimeState
    func request(id: UUID) -> UUID { id }
}
enum WebWallpaperHostSupport {
    static func javaScriptQuotedString(_ value: String) -> String { "\"" + value + "\"" }
}
struct WebDaemonMediaSnapshot: Codable {
    func resolve(previous: Int?) -> Int? { previous }
}
@MainActor final class FrameEndpoint {
    let documentNonce = "current-test-document"
    private var sequence: Int64 = 0
    func advancePushSequence() -> Int64 { sequence &+= 1; return sequence }
}
@MainActor final class Host {
    enum Phase { case ready, launching }
    var surfaces = [UInt32(1):Surface(1), UInt32(2):Surface(2)]
    struct Nav { var generation: UInt64 }
    var navigationOwnershipByScreen: [UInt32: Nav] = [1: .init(generation: 3), 2: .init(generation: 4)]
#if DEBUG
    var debugStartupSurfaceTimings: [UInt32: WebDaemonStartupSurfaceTimingObservation]?
#endif
    // PRODUCTION_SURFACE_IDENTITIES
    var presentationInvalidationHandler:(()->Void)?
    var phase=Phase.ready
    var defersPresentation = true
    var usesActivationWindowLevel = false
    var outputActivityAllowed = false { didSet { outputLog.append(outputActivityAllowed) } }
    var outputActivityRevision: UInt64 = 0
    var currentVolume: Float = 0
    var requiresMediaSuspension = true
    var effectiveMediaSuspended: Bool { paused || requiresMediaSuspension }
    var currentRequest: UUID?
    var paused = false
    let systemMediaSubscriptionNeedsContent: Bool? = nil
    let currentSystemMediaSnapshot: Int? = nil
    // PRODUCTION_EFFECTIVE_VOLUME
    var surfaceWindowLevel = WindowLevel()
    var outputLog:[Bool]=[]
    var stops=0
    var holdMedia=true
    var media:[(Bool)->Void]=[]
    func handle(_ command: WebRuntimeCommand) {
        switch command {
            // PRODUCTION_VOLUME_COMMAND
        case .stop: stops += 1; outputActivityAllowed = false
        case .pause: paused = true
        case .resume: paused = false
        default: break
        }
    }
    func launch(_ id: UUID, runtimeState: WallpaperEngine.WebWallpaperRuntimeState) {
        currentRequest = id; currentVolume = runtimeState.volume; paused = runtimeState.paused
    }
    func updateDisplayConfiguration(multiDisplayEnabled: Bool) {}
    func receiveSystemMediaSnapshot(_ value: Int) {}
    func forEachWebView(_ body: (WebView) -> Void) { for surface in surfaces.values { body(surface.webView) } }
    func reassertSurfaceVisibilityAndRuntimeState(orderFront: Bool) {}
    func startSyntheticInputForwardingIfNeeded() {}
    func resetTransientMouseCaptureState() {}
    func stopGlobalMouseForwarding() {}
    func setTransientMouseCaptureEnabled(_ enabled: Bool, for surface: Surface) {}
    func deliverStatePush(to view: WebView, _ script: (FrameEndpoint) -> String) {
        view.volumeCommands.append(script(view.endpoint))
    }
    // The outer reply wrapper is extracted from production. This leaf
    // represents only the window's screen-dependent general-property data.
    // PRODUCTION_SEQUENCED_PUSH
    func generalPropertiesPushBody(for view: WebView) -> String {
        "window.__myWallpaperReceiveGeneralProperties({volume:\(effectiveVolume)});"
    }
    func applyGeneralProperties(to view: WebView) {
        view.volumeCommands.append(generalPropertiesPushBody(for: view))
    }
    // PRODUCTION_HOST_ACTIVITY
    // PRODUCTION_APPLY_VOLUME
    func awaitNativeMediaPolicy(completion: @escaping (Bool) -> Void) {
        let revision = outputActivityRevision
        let identities = presentationSurfaceIdentities
        if holdMedia {
            media.append { [weak self] accepted in
                completion(accepted && self?.outputActivityRevision == revision && self?.presentationSurfaceIdentities == identities)
            }
        } else { completion(true) }
    }
}
@MainActor enum CATransaction { static func flush() {} }
@MainActor final class Lifetime {
    static let shared=Lifetime()
    var requested=0
    func requestShutdown() { requested+=1 }
}
typealias DaemonParentLifetime = Lifetime
@MainActor final class TestApp { var terminated=0; func terminate(_ sender:Any?) { terminated += 1 } }
@MainActor let NSApp=TestApp()
final class IO { var closed=false; func close() {closed=true} }
enum Event {
    case preparationCohort(WebDaemonPreparedCohort)
    case activationFailed(WebDaemonActivationIdentity,String)
    case activationDeferred(WebDaemonActivationIdentity,String)
    case activationConfirmed(WebDaemonActivationIdentity,[PlaybackSurfaceVisibility.Evidence])
    case activationCancelled(WebDaemonActivationIdentity)
    case outputActivityChanged(UUID, Bool)
    case mediaReplayRequested
    case error(String)
}
@MainActor final class Child {
    var didPrepare=true, stopping=false, committed=false, finalized=false
    var pendingCancellation:WebDaemonActivationIdentity?
    var mediaConfirmationRevision:UInt64=0
    var activityID:UUID?
    var activation:WebDaemonActivationRequest?
    var invalidatedActivationAwaitingRetirement:WebDaemonActivationIdentity?
    var activationMediaReady=false
    var preparedSurfaces:[WebDaemonSurfaceIdentity]=[]
    var preparationGeneration:UInt64=9
    var preparationSnapshotReady=true
    var desiredVolume:Float=0.3
    var activationPoll:DispatchWorkItem?
    var activationDeadline:DispatchWorkItem?
    let host=Host()
    let requestID=UUID()
    let inbox=WebDaemonMailbox<WebDaemonCommand>(), outbox=IO()
    var mediaReplayPending=false
#if DEBUG
    let startupTimingEnabled = true
    var startupTiming: WebDaemonStartupTimingObservation?
    var preparationTiming: WebDaemonPreparationTimingObservation?
    var preparedStartupTiming: WebDaemonPreparationTimingObservation?
    var pendingHostReadyObservedAt: TimeInterval?
    var debugPauseTransitions = 0
    var diagnosticObserver: NSObjectProtocol?
    var debugSpectrumFrames = 0
    var debugNonSilentSpectrumFrames = 0
    func emitObservation() {}
    func measureDebugContinuity() {}
    func exerciseDebugFailure() {}
#endif
    var events:[Event]=[]
    @discardableResult func enqueue(_ command: WebDaemonCommand, requestID: UUID? = nil) -> Bool {
        let encoded = try! JSONEncoder().encode(WebDaemonEnvelope(requestID: requestID ?? self.requestID, payload: command))
        let envelope = try! JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: encoded)
        guard envelope.version == WebDaemonProtocol.version, envelope.requestID == self.requestID else { return false }
        return inbox.submit(envelope.payload, byteCount: encoded.count, latest: envelope.payload.isLatestValue, schedule: {})
    }
    func deliver(_ command: WebDaemonCommand) { precondition(enqueue(command)); drainInbox() }
    func consumeQueued() { drainInbox() }
    func captureFrame(_ id: UUID) { preconditionFailure("an unrelated command reached the activation harness") }
    func emitUsage() {}
    func forcePrepare() { preparePresentation() }
    func userStop() { shutdown() }
    // PRODUCTION_PREPARATION
    func emit(_ event:Event) {events.append(event)}
    init() {
        preparedSurfaces=host.presentationSurfaceIdentities
        // PRODUCTION_INVALIDATION
    }
    func start(_ id:WebDaemonActivationIdentity) { activate(.init(identity:id,surfaces:preparedSurfaces)) }
    func cancel(_ id:WebDaemonActivationIdentity) { cancelActivation(id) }
    // PRODUCTION_CONTROL
}

@main @MainActor enum Test {
    static func main() {
        let matcher = Host()
        let identities = matcher.presentationSurfaceIdentities
        precondition(matcher.matchesPresentationSurfaces(identities), "same prepared cohort")
        precondition(!matcher.matchesPresentationSurfaces(Array(identities.reversed())), "cohort order remains canonical")
        precondition(!matcher.matchesPresentationSurfaces([identities[0], identities[0]]), "duplicates cannot replace a screen")
        matcher.navigationOwnershipByScreen[2]?.generation += 1
        precondition(!matcher.matchesPresentationSurfaces(identities), "a changed navigation rejects a prepared cohort")
        matcher.navigationOwnershipByScreen[2]?.generation -= 1
        matcher.surfaces[2]?.window.windowNumber += 1
        precondition(!matcher.matchesPresentationSurfaces(identities), "a reused screen with a different window rejects")
        matcher.surfaces[2]?.window.windowNumber -= 1
        matcher.surfaces[2] = Surface(2)
        precondition(!matcher.matchesPresentationSurfaces(identities), "a replacement surface UUID is not admitted")
        matcher.surfaces.removeValue(forKey: 2)
        precondition(!matcher.matchesPresentationSurfaces(identities), "a removed screen invalidates previously prepared work")
        let child=Child()
        let id=WebDaemonActivationIdentity(generation:9,activationID:UUID())
        child.start(id)
        precondition(child.activation?.identity==id && child.host.outputActivityAllowed)
        child.host.phase = .launching
        child.host.presentationInvalidationHandler?()
        guard case let .activationFailed(token,reason) = child.events.first, token==id,
              reason=="web-presentation-invalidated" else {fatalError("expected exact failed old token")}
        precondition(child.preparationGeneration==10 && child.activation==nil
            && !child.host.outputActivityAllowed && child.host.outputLog == [true,false])
        print("invalidated old activation sent failure for",token.generation,"child now at",child.preparationGeneration)
        child.cancel(.init(generation:9,activationID:UUID()))
        precondition(child.pendingCancellation==nil && !child.stopping && !child.outbox.closed)
        child.cancel(id)
        print("old exact cancellation delivery: shutdown",child.stopping,"pending",child.pendingCancellation != nil,"physical withdrawal calls",child.host.surfaces.values.map{$0.window.outCalls}.sorted())
        precondition(child.pendingCancellation==nil && child.stopping && !child.enqueue(.runtime(.setVolume(0.25)))
                     && child.outbox.closed && NSApp.terminated==1 && child.host.stops==1 && child.events.count==2,
                     "the invalidated identity must request real shutdown, not wait or acknowledge cancellation")
        child.cancel(id)
        precondition(NSApp.terminated==1 && child.events.count==2)
        print("exact invalidated cancel requests physical termination once without cancellation ACK")

        // A subsequent preparation really starts, snapshots the new surfaces,
        // and can activate; the retired token must never stop that execution.
        let next=Child(); next.start(id)
        next.host.phase = .launching
        next.host.presentationInvalidationHandler?()
        next.host.phase = .ready
        next.forcePrepare()
        precondition(next.preparationGeneration==11 && next.invalidatedActivationAwaitingRetirement==nil)
        next.cancel(id)
        precondition(!next.stopping && next.host.stops==0 && next.events.count==2)
        for surface in next.host.surfaces.values {
            for reply in surface.webView.pending {reply(1,nil)}
        }
        for reply in next.host.media {reply(true)}
        precondition(next.didPrepare)
        let fresh=WebDaemonActivationIdentity(generation:11,activationID:UUID())
        next.start(fresh)
        next.cancel(id)
        precondition(!next.stopping && next.activation?.identity==fresh && next.host.outputActivityAllowed)
        next.host.phase = .launching
        next.host.presentationInvalidationHandler?()
        let beforeOlderCancel = NSApp.terminated
        next.cancel(id)
        precondition(!next.stopping && next.invalidatedActivationAwaitingRetirement==fresh
                     && NSApp.terminated==beforeOlderCancel)
        next.cancel(fresh)
        precondition(next.stopping && NSApp.terminated==beforeOlderCancel+1
                     && next.pendingCancellation==nil && next.events.count==5
                     && next.events.contains(where:{ if case .activationCancelled = $0 {return true}; return false })==false)
        print("new preparation and new active identity survive the old cancellation; only its own invalidation can retire it")

        let stopped=Child(); stopped.start(id)
        stopped.host.phase = .launching
        stopped.host.presentationInvalidationHandler?()
        stopped.userStop(); stopped.cancel(id); stopped.cancel(id)
        precondition(stopped.stopping && stopped.invalidatedActivationAwaitingRetirement==nil
                    && stopped.host.stops==1 && stopped.events.count==2 && NSApp.terminated==3)
        print("user Stop clears identity and cannot emit ACK or stop twice")

        let repeated=Child(); repeated.start(id)
        repeated.host.phase = .launching
        repeated.host.presentationInvalidationHandler?()
        repeated.host.presentationInvalidationHandler?()
        repeated.cancel(id)
        precondition(!repeated.stopping && repeated.preparationGeneration==11
                    && repeated.invalidatedActivationAwaitingRetirement==nil
                    && repeated.events.count==2)
        print("second invalidation cannot consume the former token")

        // Uninvalidated cancellation still orders the windows out and waits for
        // media proof; it does not send native changed state optimistically.
        let normal=Child()
        let live=WebDaemonActivationIdentity(generation:9,activationID:UUID())
        normal.start(live)
        normal.cancel(live)
        precondition(!normal.stopping && normal.pendingCancellation==live
            && normal.events.isEmpty && normal.host.surfaces.values.allSatisfy{$0.window.outCalls==1})
        let callbacks=normal.host.media
        for cb in callbacks {cb(true)}
        guard case let .activationCancelled(got) = normal.events.last, got==live else {fatalError("normal media acknowledgement")}
        print("normal cancel waits for native receipt")
        checkActivationVolume()
        checkVisibilityCohortOrder()
    }

    static func checkVisibilityCohortOrder() {
        func prepare(_ child: Child) {
            // Populate dictionary in noncanonical order; the real snapshot
            // owner imposes display order, not hash or insertion order.
            child.host.surfaces = [5: Surface(5), 1: Surface(1), 9: Surface(9)]
            child.forcePrepare()
            for surface in child.host.surfaces.values {
                for reply in surface.webView.pending { reply(1, nil) }
            }
            let ready = child.host.media
            child.host.media.removeAll()
            for receipt in ready { receipt(true) }
        }
        let deferred = Child(); prepare(deferred)
        deferred.host.surfaces[5]!.window.visible = true
        deferred.host.surfaces[5]!.window.onActiveSpace = false
        PlaybackSurfaceVisibility.observedDisplays.removeAll()
        let wanted = WebDaemonActivationIdentity(generation: deferred.preparationGeneration, activationID: UUID())
        deferred.start(wanted)
        guard case let .activationDeferred(identity, reason) = deferred.events.last,
              identity == wanted && reason == "inactive-space" else { fatalError("one off-Space display wins over a pending display") }
        precondition(PlaybackSurfaceVisibility.observedDisplays == [1, 5, 9],
                     "collect full ordered per-display evidence even when one defers")
#if DEBUG
        precondition(deferred.startupTiming?.firstVisibilityRetryReason == "controlled-window-awaiting-visible"
                     && deferred.startupTiming?.firstVisibilityRetryAt != nil
                     && deferred.startupTiming?.visibilityFirstConfirmedAt == nil)
#endif

        let ready = Child(); prepare(ready)
        for surface in ready.host.surfaces.values { surface.window.visible = true }
        let id = WebDaemonActivationIdentity(generation: ready.preparationGeneration, activationID: UUID())
        PlaybackSurfaceVisibility.observedDisplays.removeAll()
        ready.start(id)
        precondition(!ready.committed && PlaybackSurfaceVisibility.observedDisplays == [1, 5, 9],
                     "window visibility alone cannot grant media activation")
#if DEBUG
        let firstObservation = ready.startupTiming?.visibilityFirstConfirmedAt
        precondition(firstObservation != nil && ready.startupTiming?.nativePolicyAcceptedAt == nil)
#endif
        for receipt in ready.host.media { receipt(true) }
        guard case let .activationConfirmed(identity, evidence) = ready.events.last,
              identity == id && evidence.map(\.display) == [1, 5, 9]
        else { fatalError("confirmation carries the same prepared display order") }
        precondition(PlaybackSurfaceVisibility.observedDisplays == [1, 5, 9, 1, 5, 9])
#if DEBUG
        precondition(ready.startupTiming?.visibilityFirstConfirmedAt == firstObservation
                     && ready.startupTiming?.nativePolicyAcceptedAt != nil
                     && ready.startupTiming?.firstVisibilityRetryReason == nil)
#endif
    }

    static func checkActivationVolume() {
        let child = Child()
        let id = WebDaemonActivationIdentity(generation: 9, activationID: UUID())
        let launch = WebDaemonLaunch(state: .init(paused: false, volume: 0.75, playbackRate: 1, spectrumLevels: nil))
        child.deliver(.launch(launch))
        child.deliver(.runtime(.setVolume(0.625)))
        precondition(child.host.currentVolume == 0 && child.desiredVolume == 0.625
                     && child.host.surfaces.values.allSatisfy { $0.webView.volumeCommands.isEmpty }
                     && !child.host.outputActivityAllowed)
        child.deliver(.activate(.init(identity: id, surfaces: child.preparedSurfaces)))
        precondition(!child.committed && child.host.outputActivityAllowed && child.host.currentVolume == 0.625)

        let activatorMedia = child.host.media
        precondition(activatorMedia.count == 1
            && child.host.surfaces.values.allSatisfy { $0.mediaPlaybackGate.calls == [false] },
            "activation arms all screens and installs one process policy proof")
        for volume: Float in [0, 0.375, 0] {
            child.deliver(.runtime(.setVolume(volume)))
        }
        func anyView(_ child: Child) -> WebView { child.host.surfaces[1]!.webView }
        func commands(_ volumes: [Float]) -> [String] {
            volumes.map { String(format: "window.__myWallpaperSetGlobalVolume(%.6f);", $0) }
        }
        func hasSuffix(_ child: Child, _ volumes: [Float]) -> Bool {
            child.host.surfaces.values.allSatisfy { surface in
                let actual = surface.webView.volumeCommands.suffix(volumes.count)
                return actual.count == volumes.count && zip(actual, commands(volumes)).allSatisfy { script, volume in
                    guard let v = script.range(of: volume),
                          let g = script.range(of: "window.__myWallpaperReceiveGeneralProperties") else { return false }
                    return v.lowerBound < g.lowerBound && script.contains(surface.webView.endpoint.documentNonce)
                }
            }
        }
        precondition(child.host.currentVolume == 0 && hasSuffix(child, [0, 0.375, 0])
                     && !child.committed && child.events.isEmpty,
                     "latest volume must be projected under the existing grant before visibility confirmation")
        for surface in child.host.surfaces.values { surface.window.visible = true }
        activatorMedia.forEach { $0(true) }; activatorMedia.forEach { $0(true) }
        child.deliver(.finalize(id)); child.deliver(.finalize(id))
        let confirmed = child.events.filter { if case .activationConfirmed = $0 { return true }; return false }
        precondition(confirmed.count == 1 && child.finalized && child.host.currentVolume == 0
                     && hasSuffix(child, [0, 0.375, 0]))
        print("typed activation volume 0 -> 0.375 -> 0 reaches both outputs before confirmation and remains mute")

        let revoked = Child()
        let live = WebDaemonActivationIdentity(generation: 9, activationID: UUID())
        revoked.deliver(.launch(launch))
        revoked.deliver(.activate(.init(identity: live, surfaces: revoked.preparedSurfaces)))
        // Same ordered batch: first an audible volume, then revoke, then a
        // newer volume. The final command is only stored, never projected.
        precondition(revoked.enqueue(.runtime(.setVolume(0.875))))
        let revokeID = UUID()
        precondition(revoked.enqueue(.setOutputActivity(false, revokeID)))
        precondition(revoked.enqueue(.runtime(.setVolume(0))))
        revoked.consumeQueued()
        precondition(!revoked.host.outputActivityAllowed && revoked.host.requiresMediaSuspension
                     && revoked.host.currentVolume == 0.875 && revoked.desiredVolume == 0
                     && hasSuffix(revoked, [0.875, 0]))
        let withheld = revoked.host.media
        precondition(withheld.count == 2
            && revoked.host.surfaces.values.allSatisfy { $0.mediaPlaybackGate.calls == [false, true] },
            "revoke starts native suspension but has just one pending process receipt")
        let count = anyView(revoked).volumeCommands.count
        revoked.deliver(.runtime(.setVolume(0.5)))
        revoked.deliver(.runtime(.setVolume(0)))
        withheld.forEach { $0(false) }
        precondition(!revoked.host.outputActivityAllowed && anyView(revoked).volumeCommands.count == count)
        // Only a fresh explicit grant may open the gate, and its first volume
        // push must adopt the last raw value before releasing media.
        let grantID = UUID()
        revoked.deliver(.setOutputActivity(true, grantID))
        let grantedCallbacks = revoked.host.media.dropFirst(withheld.count)
        withheld.forEach { $0(true) }
        precondition(revoked.host.outputActivityAllowed && !revoked.host.requiresMediaSuspension
                     && revoked.host.currentVolume == 0 && anyView(revoked).volumeCommands.count == count + 1
                     && hasSuffix(revoked, [0]),
                     "an explicit restored output grant must project the newest raw value on its first push")
        grantedCallbacks.forEach { $0(true) }
        let receipts = revoked.events.compactMap { event -> UUID? in
            if case let .outputActivityChanged(id, true) = event { return id }
            return nil
        }
        precondition(receipts == [grantID])
        revoked.deliver(.finalize(.init(generation: 8, activationID: live.activationID)))
        precondition(!revoked.finalized)
        revoked.deliver(.cancelActivation(live))
        precondition(revoked.activation == nil && !revoked.host.outputActivityAllowed)
        let afterCancel = anyView(revoked).volumeCommands.count
        revoked.deliver(.runtime(.setVolume(1)))
        revoked.deliver(.setOutputActivity(true, UUID()))
        revoked.deliver(.finalize(live))
        precondition(!revoked.host.outputActivityAllowed && anyView(revoked).volumeCommands.count == afterCancel)
        grantedCallbacks.forEach { $0(true) }
        precondition(!revoked.host.outputActivityAllowed && !revoked.committed && !revoked.finalized)
        precondition(revoked.enqueue(.shutdown) && revoked.enqueue(.runtime(.setVolume(1))))
        revoked.consumeQueued()
        precondition(!revoked.host.outputActivityAllowed && !revoked.enqueue(.runtime(.setVolume(1))))
        precondition(anyView(revoked).volumeCommands.count == afterCancel)
        print("closed gate ignores late volume and stale callbacks; only fresh grant uses the latest raw mute")
    }
}
