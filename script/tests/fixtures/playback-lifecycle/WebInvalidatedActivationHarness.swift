import Foundation

// PRODUCTION_PROTOCOL
struct WindowLevel { let rawValue = 0 }
@MainActor final class Window {
    private(set) var outCalls = 0
    func orderOut(_ ignored: Any?) { outCalls += 1 }
}
typealias NSRect=CGRect
final class WKSnapshotConfiguration { var rect=CGRect.zero; var afterScreenUpdates=false }
@MainActor final class WebView {
    let bounds=CGRect(x:0,y:0,width:10,height:10)
    var pending: [((Int?,Error?)->Void)] = []
    func takeSnapshot(with config:WKSnapshotConfiguration, completion: @escaping (Int?,Error?)->Void) {
        precondition(config.afterScreenUpdates)
        pending.append(completion)
    }
}
@MainActor final class Surface {
    let screenID: UInt32
    let window=Window()
    let webView=WebView()
    init(_ screenID: UInt32) {self.screenID=screenID}
}
nonisolated enum PlaybackSurfaceVisibility {
    struct Evidence {}
    enum Decision: Equatable { case confirmed, deferredOffSpace, retry(String) }
    @MainActor static func observe(window: Window, displayID: UInt32, expectedLevel: Int) -> Evidence {.init()}
    static func evaluate(_ e: Evidence) -> Decision { .retry("controlled-window-awaiting-visible") }
}
enum WebRuntimeCommand { case setVolume(Float), stop }
@MainActor final class Host {
    enum Phase { case ready, launching }
    var surfaces = [UInt32(1):Surface(1), UInt32(2):Surface(2)]
    var presentationSurfaceIdentities = [WebDaemonSurfaceIdentity(displayID:1,surfaceID:UUID(),navigationGeneration:3,windowID:100),
                                         WebDaemonSurfaceIdentity(displayID:2,surfaceID:UUID(),navigationGeneration:4,windowID:101)]
    var presentationInvalidationHandler:(()->Void)?
    var phase=Phase.ready
    var defersPresentation = true
    var usesActivationWindowLevel = false
    var outputActivityAllowed = false
    var surfaceWindowLevel = WindowLevel()
    var outputLog:[Bool]=[]
    var stops=0
    var holdMedia=true
    var media:[(Bool)->Void]=[]
    func handle(_ command: WebRuntimeCommand) { if case .stop=command {stops += 1} }
    func reassertSurfaceVisibilityAndRuntimeState(orderFront: Bool) {}
    func setOutputActivity(_ active: Bool, completion: @escaping(Bool)->Void) {
        outputActivityAllowed=active
        outputLog.append(active)
        awaitNativeMediaPolicy(completion:completion)
    }
    func awaitNativeMediaPolicy(completion: @escaping (Bool)->Void) {
        if holdMedia {media.append(completion)} else {completion(true)}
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
    let inbox=IO(), outbox=IO()
    var events:[Event]=[]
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
        precondition(child.pendingCancellation==nil && !child.stopping && !child.inbox.closed)
        child.cancel(id)
        print("old exact cancellation delivery: shutdown",child.stopping,"pending",child.pendingCancellation != nil,"physical withdrawal calls",child.host.surfaces.values.map{$0.window.outCalls}.sorted())
        precondition(child.pendingCancellation==nil && child.stopping && child.inbox.closed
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
    }
}
