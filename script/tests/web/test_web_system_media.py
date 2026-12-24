"""Exercise the product system-song reducer and D5 delivery in real WKWebView frames.

Only the platform producer is substituted. Snapshot/store, endpoint registry,
subscription/delivery methods, hello acknowledgement and all JS are product code.
"""
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import HARNESS as PARITY_HARNESS, NETWORK_FIXTURE, source_block

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

SERVICE = r'''
@MainActor final class SystemMediaService {
    static let shared = SystemMediaService()
    var currentSnapshot = SystemMediaSnapshot.empty
    var subscriptions: [UUID: (Bool, (SystemMediaSnapshot) -> Void)] = [:]
    var contentConsumerCount: Int { subscriptions.values.filter { $0.0 }.count }
    func subscribe(_ id: UUID, needsMedia: Bool = true, needsWebArtwork: Bool = false,
                   receive: @escaping (SystemMediaSnapshot) -> Void) {
        subscriptions[id] = (needsMedia, receive)
        receive(currentSnapshot)
    }
    func unsubscribe(_ id: UUID) { subscriptions.removeValue(forKey: id) }
    func publish(_ snapshot: SystemMediaSnapshot) {
        currentSnapshot = snapshot
        for (_, receive) in Array(subscriptions.values) { receive(snapshot) }
    }
}
'''
ADAPTER = r'''
let testPlaybackScript = webWallpaperPlaybackScript
@MainActor final class Adapter: NSObject, WKNavigationDelegate {
    struct Surface {
        let webView: WKWebView
        let screenID: CGDirectDisplayID
        var displayInputs: SurfaceDisplayInputs
    }
    struct MediaGate { func setSuspended(_ suspended: Bool) {} }
    enum Severity { case warning, info }
    var surfaces: [CGDirectDisplayID: Surface] = [:]
    struct WebContentRecovery { let isActive: Bool }
    let webContentRecoveryByScreen: [CGDirectDisplayID: WebContentRecovery] = [:]
    var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest? = .init()
    var paused = false
    var effectiveMediaSuspended: Bool { paused }
    var currentFrameRateSuggestion: Int?
    var appliedFrameRateSuggestion: Int?
    var defersFrameHello = false
    var effectiveVolume: Float = 0.4
    var currentPlaybackRate: Float = 1
    var outputActivityRevision: UInt64 = 0
    var testDisplayFPS: Int?
    var frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    let systemMediaConsumerID = UUID()
    var systemMediaSubscriptionNeedsContent: Bool?
    var currentSystemMediaSnapshot: SystemMediaSnapshot?
    var systemMediaDemandHandler: ((Bool?, UUID) -> Void)?
    func screenID(for view: WKWebView) -> CGDirectDisplayID? { surfaces.first { $0.value.webView === view }?.key }
    static func screenID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    func forEachWebView(_ action: (WKWebView) -> Void) { surfaces.values.forEach { action($0.webView) } }
    func mediaPlaybackGate(for webView: WKWebView) -> MediaGate? { nil }
    func recordDiagnostic(type: String, severity: Severity, message: String, screenID: CGDirectDisplayID?, url: String?) {}
    func ensureFrameEndpointLeaseRenewalTimer() {}
    func refreshAudioSpectrumDemand() {}
    func directoryReplayScript(for webView: WKWebView) -> String { "" }
    func applyCompatibilitySnapshot(to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, webView: WKWebView) {}
    private func publishNavigationDecision(_ decision: NavigationDecision, targetURL: URL?, webView: WKWebView) {}
    static func webWallpaperPlaybackScript(paused: Bool) -> String {
        testPlaybackScript.replacingOccurrences(of: "__MWX_INITIAL_PAUSED__", with: paused ? "true" : "false")
    }
    // ADAPTER_METHODS
}
'''
HANDLER = r'''
@MainActor final class FrameEndpointHelloStub: NSObject, WKScriptMessageHandler {
    weak var adapter: Adapter?
    weak var webView: WKWebView?
    private(set) var pendingHellos: [(String, WKFrameInfo)] = []
    func releaseHellos() {
        guard let adapter, let webView else { return }
        let hellos = pendingHellos
        pendingHellos.removeAll()
        adapter.defersFrameHello = false
        for (nonce, frameInfo) in hellos {
            adapter.handleFrameEndpointHello(nonce: nonce, frameInfo: frameInfo, webView: webView)
        }
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let adapter, let webView, let body = message.body as? [String: Any],
              let nonce = body["nonce"] as? String else { return }
        switch body["type"] as? String {
        case "mediaDemand": adapter.handleSystemMediaDemand(body, nonce: nonce, webView: webView)
        case "goodbye":
            if let token = body["token"] as? String,
               let endpoint = adapter.frameEndpointRegistry.endpoint(token: token, nonce: nonce, in: webView) {
                adapter.frameEndpointRegistry.revoke(token: endpoint.token, in: webView)
                adapter.refreshSystemMediaSubscription()
            }
        default:
            if adapter.defersFrameHello { pendingHellos.append((nonce, message.frameInfo)) }
            else { adapter.handleFrameEndpointHello(nonce: nonce, frameInfo: message.frameInfo, webView: webView) }
        }
    }
}
'''
SCENARIOS = r'''
@MainActor enum Scenarios {
    static let png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=="
    static func snapshot(_ title: String, revision: UInt64, playback: Int = 1, art: Bool = true,
                         enabled: Bool = true, position: Double = 12, session: UInt64 = 1) -> SystemMediaSnapshot {
        let media = SystemMediaSnapshotStore.Snapshot(
            current: art ? Data([1]) : nil, primaryColor: SIMD3(1, 0.5, 0), secondaryColor: SIMD3(0, 0.5, 1),
            generation: session, playbackState: playback, playbackGeneration: revision,
            properties: .init(title: title, artist: "Artist", subTitle: "", albumTitle: "Album",
                              albumArtist: "Album Artist", genres: "Rock", contentType: "music"),
            propertiesGeneration: session, timeline: .init(position: position, duration: 180), timelineGeneration: revision)
        return SystemMediaSnapshot(enabled: enabled, epoch: 1, revision: revision, sourceID: "test.player",
            sessionID: "track-\(session)", sessionGeneration: session, media: media, webThumbnail: art ? png : nil)
    }
    static let listeners = """
      window.events = { status: [], properties: [], thumbnail: [], timeline: [], playback: [] };
      wallpaperRegisterMediaStatusListener(x => events.status.push(x));
      wallpaperRegisterMediaPropertiesListener(x => {
        events.properties.push(x);
        window.atomicTitle = __myWallpaperMediaState.properties.title;
        window.atomicArt = __myWallpaperMediaState.thumbnail.thumbnail;
      });
      wallpaperRegisterMediaThumbnailListener(x => events.thumbnail.push(x));
      wallpaperRegisterMediaTimelineListener(x => events.timeline.push(x));
      wallpaperRegisterMediaPlaybackListener(x => events.playback.push(x));
    """
    static func checkSurfaceDisplayInputs() {
        let prior = Adapter.SurfaceDisplayInputs(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                 scale: 2, defaultFPS: 60)
        let moved = Adapter.SurfaceDisplayInputs(frame: prior.frame.offsetBy(dx: 1512, dy: 0),
                                                 scale: 2, defaultFPS: 60)
        let resized = Adapter.SurfaceDisplayInputs(frame: CGRect(x: 0, y: 0, width: 1296, height: 842),
                                                   scale: 2, defaultFPS: 60)
        let newBacking = Adapter.SurfaceDisplayInputs(frame: prior.frame, scale: 1, defaultFPS: 60)
        let slower = Adapter.SurfaceDisplayInputs(frame: prior.frame, scale: 2, defaultFPS: 48)
        expect(prior.hasSameLayout(as: prior)
               && !prior.changesAuthorProperties(comparedTo: prior, followsDisplay: true),
               "equivalent notification changes neither layout nor the author bag")
        expect(!moved.hasSameLayout(as: prior)
               && !moved.changesAuthorProperties(comparedTo: prior, followsDisplay: true),
               "screen placement does not reissue equivalent author properties")
        for change in [resized, newBacking] {
            expect(!change.hasSameLayout(as: prior)
                   && change.changesAuthorProperties(comparedTo: prior, followsDisplay: false),
                   "size and scale remain visible even with explicit FPS")
        }
        expect(slower.hasSameLayout(as: prior)
               && !slower.changesAuthorProperties(comparedTo: prior, followsDisplay: false)
               && slower.changesAuthorProperties(comparedTo: prior, followsDisplay: true),
               "physical rate updates the author only when following the display")
    }
    static func run(_ name: String) async throws {
        switch name {
        case "surface-display-inputs": checkSurfaceDisplayInputs()
        case "remote": try await remoteProducer()
        case "legacy": try await legacyCallbacksAndEmptySession()
        case "cached-legacy": try await cachedLegacyOriginalObjectMutation()
        case "reentrant-legacy": try await reentrantLegacyListenerReplacement()
        case "live-reentrant-legacy": try await liveReentrantLegacyListenerReplacement()
        case "live-reentrant-modern": try await liveReentrantModernListenerRegistration()
        case "state": try await stateAndLifecycle()
        case "frames": try await framesAndNavigation()
        case "general-fps": try await generalFPSAcrossDocuments()
        case "paused-display-fps": try await followDisplayFPSWhilePaused()
        case "general-fps-no-hello":
            try await generalFPSWithoutHello(initiallyPaused: false, lateFPS: 60)
            try await generalFPSWithoutHello(initiallyPaused: true, lateFPS: 60)
            try await generalFPSWithoutHello(initiallyPaused: false, lateFPS: 25)
        case "general-fps-reload-seed":
            try await generalFPSReloadSeed(authorReload: true)
            try await generalFPSReloadSeed(authorReload: false)
        case "backpressure": try await backpressureAndRevocation()
        default: fatalError("unknown scenario")
        }
        expect(SystemMediaService.shared.subscriptions.isEmpty, "last media endpoint must release shared subscription")
        print("web-system-media-pass: \(name)")
    }
    static func remoteProducer() async throws {
        let host = PageHost(html: "<html><body></body></html>")
        var demands: [Bool?] = []
        host.adapter.systemMediaDemandHandler = { needsMedia, _ in demands.append(needsMedia) }
        defer { host.close() }
        try await host.open()
        _ = try await host.script(listeners)
        try await host.wait(0.2)
        expect(demands.last == true, "child projects one content demand")
        expect(SystemMediaService.shared.subscriptions.isEmpty, "child must not start a second media producer")
        host.adapter.receiveSystemMediaSnapshot(snapshot("IPC song", revision: 1))
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'IPC song'", label: "remote complete snapshot reaches page")
        _ = try await host.script("wallpaperRegisterMediaPropertiesListener(x => window.remoteReplay = x.title); true")
        try await host.waitUntil("window.remoteReplay === 'IPC song'", label: "late listener replays remote snapshot")
        host.close()
        expect(demands.last! == nil, "last endpoint withdraws remote demand")
    }

    static func stateAndLifecycle() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("A", revision: 1))
        let host = PageHost(html: "<html><body><script>wallpaperRegisterMediaStatusListener(x => window.statusValue = x.enabled);</script></body></html>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("window.statusValue === true", label: "status setting replay")
        expect(service.contentConsumerCount == 0 && service.subscriptions.count == 1, "status-only does not capture songs")
        try await host.waitUntil("__myWallpaperMediaState.timeline.available === 'false' && __myWallpaperMediaState.timeline.position === 0 && __myWallpaperMediaState.timeline.duration === 0", label: "status-only projects unavailable numeric timeline, not track progress")
        _ = try await host.script(listeners)
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'A' && __myWallpaperMediaState.thumbnail.thumbnail.startsWith('data:image/png;base64,')", label: "late listeners receive current track")
        expect(service.contentConsumerCount == 1, "all listeners share one producer lease")
        try await host.waitUntil("window.atomicTitle === 'A' && window.atomicArt.startsWith('data:')", label: "atomic full-session publication")
        let colors = try await host.script("__myWallpaperMediaState.thumbnail.primaryColor") as? String
        expect(colors == "#ff8000", "normalized provider colors map to CSS")
        let coverEvents = try await host.script("events.thumbnail.length") as? Int
        let endpoint = host.adapter.frameEndpointRegistry.endpoints(in: host.view).first!
        // The payload builder itself omits the potentially large base64 image.
        let update = snapshot("A", revision: 2, position: 18)
        expect(Adapter.systemMediaPayload(update, needsContent: true, includeArtwork: false)["thumbnail"] == nil,
               "timeline-only updates must not encode artwork")
        service.publish(update)
        try await host.waitUntil("__myWallpaperMediaState.timeline.position === 18 && __myWallpaperMediaState.timeline.duration === 180 && __myWallpaperMediaState.timeline.available === 'true'", label: "timeline delta")
        let coverEventsAfter = try await host.script("events.thumbnail.length") as? Int
        expect(coverEventsAfter == coverEvents, "unchanged cover must not dispatch again")
        // A page's own mediaSession and media nodes must never replace the system song.
        _ = try await host.script("""
          var audio = document.createElement('audio'); audio.src = 'page-background.mp3'; document.body.append(audio);
          if (navigator.mediaSession && window.MediaMetadata) navigator.mediaSession.metadata = new MediaMetadata({title:'Page title'});
          audio.dispatchEvent(new Event('loadedmetadata')); audio.dispatchEvent(new Event('timeupdate')); true;
        """)
        try await host.wait(0.15)
        let afterPageMedia = try await host.script("__myWallpaperMediaState.properties.title") as? String
        expect(afterPageMedia == "A", "page media cannot overwrite system track")
        _ = try await host.script("__myWallpaperSetPaused(true); true")
        service.publish(snapshot("B", revision: 3, art: false, session: 2))
        service.publish(snapshot("C", revision: 4, session: 3))
        try await host.wait(0.2)
        let whilePaused = try await host.script("__myWallpaperMediaState.properties.title") as? String
        expect(whilePaused == "A", "wallpaper pause merges media updates")
        _ = try await host.script("__myWallpaperSetPaused(false); true")
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'C' && __myWallpaperMediaState.thumbnail.thumbnail.startsWith('data:')", label: "resume replays newest complete state")
        service.publish(snapshot("C", revision: 5, playback: 0, session: 3))
        try await host.waitUntil("__myWallpaperMediaState.playback.state === wallpaperMediaIntegration.PLAYBACK_STOPPED", label: "zero-valued stopped state")
        service.publish(snapshot("D", revision: 6, playback: 2, art: false, session: 4))
        try await host.waitUntil("__myWallpaperMediaState.playback.state === wallpaperMediaIntegration.PLAYBACK_PAUSED && __myWallpaperMediaState.thumbnail.thumbnail === ''", label: "missing cover clears previous track")
        _ = try await host.script("__myWallpaperSetPaused(true); true")
        service.publish(snapshot("ignored", revision: 7, enabled: false))
        try await host.waitUntil("__myWallpaperMediaState.status.enabled === false && __myWallpaperMediaState.properties.title === '' && __myWallpaperMediaState.thumbnail.thumbnail === '' && __myWallpaperMediaState.timeline.duration === 0 && __myWallpaperMediaState.timeline.position === 0 && __myWallpaperMediaState.timeline.available === 'false'", label: "switch-off clears even while paused")
        _ = try await host.script("__myWallpaperSetPaused(false); true")
        service.publish(snapshot("E", revision: 8, session: 5))
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'E'", label: "re-enable track")
        // Force an old/ABA provider publication directly into the reducer with a
        // newer transport sequence. Provider revision must still reject it.
        var stale = Adapter.systemMediaPayload(snapshot("old", revision: 6), needsContent: true, includeArtwork: true)
        stale["deliverySequence"] = "999999"
        let staleJSON = String(data: try JSONSerialization.data(withJSONObject: stale), encoding: .utf8)!
        let token = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.token)
        let nonce = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.documentNonce)
        let rejected = try await host.script("__myWallpaperApplySystemMedia(\(staleJSON), \(token), \(nonce))") as? Bool
        expect(rejected == false, "old provider revision must be rejected")
        let wrongDocument = try await host.script("__myWallpaperApplySystemMedia(\(staleJSON), \(token), 'old-document')") as? Bool
        expect(wrongDocument == false, "stale document nonce must be rejected")
        // Exact UInt64 comparison above JS's integer range.
        var large = Adapter.systemMediaPayload(snapshot("UInt64", revision: UInt64.max), needsContent: true, includeArtwork: true)
        large["deliverySequence"] = "999999"
        let largeJSON = String(data: try JSONSerialization.data(withJSONObject: large), encoding: .utf8)!
        let accepted = try await host.script("__myWallpaperApplySystemMedia(\(largeJSON), \(token), \(nonce))") as? Bool
        expect(accepted == true, "UInt64 provider counter must keep exact precision")
        _ = try await host.script("window.dispatchEvent(new Event('pagehide')); true")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "pagehide withdraws media demand immediately")
    }
    static func legacyCallbacksAndEmptySession() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("legacy", revision: 1))
        let host = PageHost(html: "<html><body></body></html>")
        defer { host.close() }
        try await host.open()
        _ = try await host.script("wallpaperPropertyListener.updateMediaProperties = x => window.legacyTitle = x.title; true")
        try await host.waitUntil("window.legacyTitle === 'legacy'", label: "legacy object mutation acquires media")
        expect(service.contentConsumerCount == 1, "legacy callback demand starts one shared reader")
        _ = try await host.script("delete wallpaperPropertyListener.updateMediaProperties; true")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "legacy callback removal withdraws demand")
        _ = try await host.script("wallpaperPropertyListener = { updateMediaStatus: x => window.legacyEnabled = x.enabled }; true")
        try await host.waitUntil("window.legacyEnabled === true", label: "legacy status replay")
        expect(service.contentConsumerCount == 0, "legacy status-only never captures media")
        _ = try await host.script("wallpaperPropertyListener = { updateMediaProperties: x => window.legacyTitle = x.title }; true")
        try await host.waitUntil("window.legacyTitle === 'legacy'", label: "legacy full callback replacement replay")
        var empty = SystemMediaSnapshot.empty
        empty.enabled = true; empty.epoch = 2; empty.revision = 2
        service.publish(empty)
        try await host.waitUntil("window.legacyTitle === '' && __myWallpaperMediaState.status.enabled === true && __myWallpaperMediaState.status.available === 'false'", label: "enabled without session clears fields")
        _ = try await host.script("wallpaperPropertyListener = {}; true")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "empty legacy object releases subscription")
    }
    static func liveReentrantLegacyListenerReplacement() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("track-a", revision: 1))
        let host = PageHost(html: "<html><body></body></html>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "live media endpoint acknowledged")
        _ = try await host.script("""
          window.liveLegacy = { calls: [], reads: 0, armed: false };
          const latest = {
            updateMediaProperties(value) { liveLegacy.calls.push(['new-song', value.title]); },
            updateMediaTimeline(value) { liveLegacy.calls.push(['new-time', value.position]); }
          };
          wallpaperRegisterMediaPropertiesListener(value => liveLegacy.calls.push(['modern', value.title]));
          const originalCallback = value => liveLegacy.calls.push(['old', value.title]);
          wallpaperPropertyListener = {
            get updateMediaProperties() {
              if (liveLegacy.armed && ++liveLegacy.reads === 2) {
                liveLegacy.armed = false;
                wallpaperPropertyListener = latest;
              }
              return originalCallback;
            },
            updateMediaTimeline() {}
          };
          true
        """)
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'track-a'", label: "initial system track")
        try await host.wait(0.15)
        _ = try await host.script("liveLegacy.calls.length = 0; liveLegacy.armed = true; true")
        service.publish(snapshot("track-b", revision: 2, position: 77, session: 2))
        try await host.waitUntil("liveLegacy.calls.some(row => row[0] === 'modern' && row[1] === 'track-b')",
                                 label: "modern listener receives updated track")
        let observed = try await host.script("""
          (() => {
            const expected = [['new-song','track-b'], ['new-time',77], ['modern','track-b']];
            // Split the synchronous legacy replay from the unchanged scheduled
            // registration replay instead of weakening this check to "a callback ran".
            return liveLegacy.reads === 2 && liveLegacy.calls.every(row => row[0] !== 'old')
              && JSON.stringify(liveLegacy.calls.slice(0, 3)) === JSON.stringify(expected);
          })()
        """)
        expect((observed as? Bool) == true, "live replacement replay preserves the current song and does not call retired legacy")
    }
    static func liveReentrantModernListenerRegistration() async throws {
        let host = PageHost(html: "<html><body></body></html>")
        let service = SystemMediaService.shared
        service.publish(snapshot("track-a", revision: 1))
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "live media endpoint acknowledged")
        _ = try await host.script("""
          window.modernCalls = [];
          function remember(label, value) { modernCalls.push([label, value, __myWallpaperMediaState.properties.title]); }
          wallpaperRegisterMediaPropertiesListener(value => {
            if (value.title === 'track-b') {
              wallpaperRegisterMediaPropertiesListener(song => remember('song', song.title));
              wallpaperRegisterMediaTimelineListener(timeline => remember('time', timeline.position));
            }
          });
          true
        """)
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'track-a'", label: "initial system track")
        service.publish(snapshot("track-b", revision: 2, position: 77, session: 2))
        try await host.waitUntil("modernCalls.length >= 2", label: "both author registrations replay the new track immediately")
        let current = try await host.script("JSON.stringify(modernCalls)") as? String
        expect(current == #"[["song","track-b","track-b"],["time",77,"track-b"]]"#,
               "new listeners must not receive the same system delivery again")
        service.publish(snapshot("track-c", revision: 3, position: 89, session: 3))
        try await host.waitUntil("modernCalls.length >= 4", label: "new listeners remain active on the next track")
        let later = try await host.script("JSON.stringify(modernCalls.slice(2))") as? String
        expect(later == #"[["song","track-c","track-c"],["time",89,"track-c"]]"#,
               "later callbacks must preserve the order of the changed channels")
    }

    static func reentrantLegacyListenerReplacement() async throws {
        let host = PageHost(html: "<html><body></body></html>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "legacy endpoint acknowledged")
        var demands: [Bool?] = []
        host.adapter.systemMediaDemandHandler = { needsContent, _ in demands.append(needsContent) }
        _ = try await host.script("""
          window.reentrantLegacy = { reads: 0, retired: 0, currentStatus: 0 };
          const current = { updateMediaStatus() { reentrantLegacy.currentStatus += 1; } };
          wallpaperPropertyListener = {
            get updateMediaProperties() {
              if (++reentrantLegacy.reads === 1) wallpaperPropertyListener = current;
              return () => { reentrantLegacy.retired += 1; };
            }
          };
          true
        """)
        try await host.waitUntil("reentrantLegacy.currentStatus > 0", label: "current listener replays status")
        try await host.wait(0.15)
        let legacy = try await host.script("reentrantLegacy.reads === 2 && reentrantLegacy.retired === 0")
        expect((legacy as? Bool) == true, "original getter count is preserved, but its retired callback is not replayed")
        expect(demands == [false], "status-only replacement never starts a content subscription")
        _ = try await host.script("wallpaperPropertyListener = {}; true")
        try await host.wait(0.15)
        expect(demands == [false, nil], "removing the final status callback withdraws the subscription")
    }
    static func cachedLegacyOriginalObjectMutation() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("cached-legacy", revision: 1))
        let host = PageHost(html: "<html><body></body></html>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "legacy endpoint acknowledged")
        let endpoint = host.adapter.frameEndpointRegistry.endpoints(in: host.view).first!
        let token = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.token)
        // Let the getter's microtask run before the asynchronous write through
        // the cached reference; no window access or DOM event detects this edit.
        _ = try await host.script("window.cachedListener = wallpaperPropertyListener; true")
        try await host.wait(0.15)
        _ = try await host.script("cachedListener.updateMediaProperties = x => window.cachedTitle = x.title; true")
        try await host.waitUntil("window.cachedTitle === 'cached-legacy'", label: "cached getter object assignment activates immediately")
        expect(service.contentConsumerCount == 1, "cached callback starts one shared reader")
        try await host.wait(0.15)
        _ = try await host.script("delete cachedListener.updateMediaProperties; true")
        _ = try await host.script("__myWallpaperHostFrameEndpointChallenge(\(token))")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "cached callback deletion withdraws at lease challenge")
        // A Proxy returned by the getter cannot observe an author's independent
        // original reference, so exercise that separate counterexample too.
        _ = try await host.script("window.originalListener = {}; wallpaperPropertyListener = originalListener; true")
        try await host.wait(0.15)
        _ = try await host.script("originalListener.updateMediaProperties = x => window.originalTitle = x.title; true")
        try await host.waitUntil("window.originalTitle === 'cached-legacy'", label: "independent original object assignment activates immediately")
        expect(service.contentConsumerCount == 1, "independent original callback acquires demand")
        try await host.wait(0.15)
        _ = try await host.script("delete originalListener.updateMediaProperties; true")
        _ = try await host.script("__myWallpaperHostFrameEndpointChallenge(\(token))")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "independent original callback deletion releases demand")
        _ = try await host.script("""
          window.accessorListener = {}; window.accessorCallback = null; window.setterCount = 0;
          Object.defineProperty(accessorListener, 'updateMediaProperties', {
            configurable: true, enumerable: true,
            get() { return window.accessorCallback; },
            set(value) { window.setterCount += 1; window.accessorCallback = value; }
          });
          wallpaperPropertyListener = accessorListener; true;
        """)
        try await host.wait(0.15)
        _ = try await host.script("accessorListener.updateMediaProperties = x => window.accessorTitle = x.title; true")
        try await host.waitUntil("window.accessorTitle === 'cached-legacy' && window.setterCount === 1", label: "original getter/setter preserved")
        // Non-configurable data fields retain their descriptor; subsequent raw
        // writes/deletes cannot be hooked and are reconciled by the same lease.
        _ = try await host.script("Object.defineProperty(accessorListener, 'updateMediaProperties', {configurable:false, writable:true, value:null}); true")
        _ = try await host.script("__myWallpaperHostFrameEndpointChallenge(\(token))")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "non-configurable cleared field withdraws at lease")
        _ = try await host.script("accessorListener.updateMediaProperties = x => window.fixedTitle = x.title; true")
        _ = try await host.script("__myWallpaperHostFrameEndpointChallenge(\(token))")
        try await host.waitUntil("window.fixedTitle === 'cached-legacy' && Object.getOwnPropertyDescriptor(accessorListener,'updateMediaProperties').configurable === false", label: "non-configurable original field stays intact")
        _ = try await host.script("wallpaperPropertyListener = { updateMediaProperties() { wallpaperPropertyListener = {}; } }; true")
        try await host.wait(0.15)
        expect(service.subscriptions.isEmpty, "self-removing callback cannot leave stale outer demand")
    }
    static func framesAndNavigation() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("frames-A", revision: 10))
        let child = "<html><body><script>" + listeners + "</script></body></html>"
        let escaped = child.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let page = "<html><body><iframe srcdoc=\"\(escaped)\"></iframe><iframe src='mwx-probe://child/index.html'></iframe><script>" + listeners + "</script></body></html>"
        let host = PageHost(html: page, crossOriginChildHTML: child)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("frames.length === 2 && frames[0].__myWallpaperMediaState.properties.title === 'frames-A'", label: "same-origin media")
        for _ in 0..<30 {
            if host.adapter.frameEndpointRegistry.endpoints(in: host.view).count == 3 { break }
            try await host.wait(0.1)
        }
        let endpoints = host.adapter.frameEndpointRegistry.endpoints(in: host.view)
        expect(endpoints.count == 3, "main, same-origin, and cross-origin endpoints registered")
        for endpoint in endpoints {
            let value: Any? = try await withCheckedThrowingContinuation { continuation in
                host.view.evaluateJavaScript("__myWallpaperMediaState.properties.title", in: endpoint.frameInfo, in: .page) {
                    continuation.resume(with: $0)
                }
            }
            expect(value as? String == "frames-A", "directed media push must reach each origin")
        }
        expect(service.subscriptions.count == 1 && service.contentConsumerCount == 1, "three frames share one subscription")
        let oldChild = endpoints.first { !$0.frameInfo.isMainFrame }!
        _ = try await host.script("frames[0].dispatchEvent(new Event('pagehide')); document.querySelector('iframe').srcdoc = '<html><body>new document</body></html>'; true")
        try await host.wait(0.3)
        let newNonce = try? await host.script("frames[0].__myWallpaperHostFrameDocumentNonce") as? String
        expect(!host.adapter.isSystemMediaEndpointCurrent(oldChild, in: host.view) || oldChild.documentNonce != newNonce, "child document identity changes")
        // Simulate native navigation/teardown's registry revocation, then deliver
        // a callback already queued for an old endpoint. It cannot reacquire or
        // schedule a push to the replacement document.
        host.adapter.frameEndpointRegistry.revokeAll(in: host.view)
        host.adapter.refreshSystemMediaSubscription()
        host.adapter.deliverSystemMedia(snapshot("stale", revision: 11), to: oldChild, webView: host.view)
        expect(service.subscriptions.isEmpty, "navigation revokes all per-frame demand")
    }
    static func generalFPSAcrossDocuments() async throws {
        let author = """
        <canvas id="delivery" width="1" height="1"></canvas>
        <script>
        window.suggestions = [];
        window.deliveryCanvas = document.getElementById("delivery").getContext("2d");
        wallpaperPropertyListener = {
          applyGeneralProperties(properties) {
            suggestions.push(properties.fps);
            deliveryCanvas.fillStyle = "rgb(" + (suggestions.length * 40) + ", 0, 0)";
            deliveryCanvas.fillRect(0, 0, 1, 1);
          }
        };
        </script>
        """
        let adapter = Adapter()
        adapter.applyFrameRateSuggestion(30)
        let hold = "<script src='mwx-probe://remote/hold.js'></script>"
        let frames = "<iframe srcdoc='\(author)'></iframe><iframe src='mwx-probe://remote/index'></iframe>"
        let host = PageHost(html: author + hold + frames, crossOriginChildHTML: author, adapter: adapter,
                            initialGeneralPropertiesJSON: #"{"fps":60}"#, awaitCurrentGeneralProperties: true)
        defer { host.close() }
        let scheme = host.crossOriginSchemeHandler!
        let parsingWithHello =
            "document.readyState === 'loading' && suggestions.length === 0 && __myWallpaperHostFrameEndpointAck === true"
        try await host.waitUntil(parsingWithHello, label: "live hello while the author document is parsing")
        expect(scheme.pendingParserScript != nil, "fixture holds the parser before DOMContentLoaded")
        scheme.releaseParser()
        try await host.open()
        let settled = "window.__myWallpaperPropertyReplayQueued !== true && window.__myWallpaperDeferredPropertyReplayScheduled !== true"
        try await host.waitUntil(settled, label: "settled listener replay")
        let initialSuggestions = try await host.script("suggestions.slice()") as? [Int]
        expect(initialSuggestions == [30], "initial document expected exactly [30], received \(String(describing: initialSuggestions))")
        let deliveryPixel = try await host.script("deliveryCanvas.getImageData(0, 0, 1, 1).data[0]") as? Int
        expect(deliveryPixel == 40, "one author callback drew the initial canvas marker")
        try await host.waitUntil("frames[0].eval(\(WebWallpaperHostSupport.javaScriptQuotedString(settled)))",
                                 label: "same-origin listener replay settled")
        let child = try await host.script("frames[0].suggestions.slice()") as? [Int]
        expect(child == [30], "same-origin document gets exactly one initial suggestion")
        let endpoints = adapter.frameEndpointRegistry.endpoints(in: host.view)
        expect(endpoints.count == 3, "main, same-origin and cross-origin author frames register independently")
        let main = endpoints.first { $0.frameInfo.isMainFrame }!
        let remote = endpoints.first { $0.frameInfo.request.url?.scheme == "mwx-probe" }!
        func remoteValue(_ source: String) async throws -> Any? {
            try await withCheckedThrowingContinuation { continuation in
                host.view.evaluateJavaScript(source, in: remote.frameInfo, in: .page) {
                    continuation.resume(with: $0)
                }
            }
        }
        for _ in 0..<20 {
            if (try await remoteValue(settled) as? Bool) == true { break }
            try await host.wait(0.1)
        }
        let remoteSettled = try await remoteValue(settled) as? Bool
        let remoteFirst = try await remoteValue("suggestions.slice()") as? [Int]
        expect(remoteSettled == true && remoteFirst == [30], "cross-origin author gets one current FPS callback")
        adapter.applyFrameRateSuggestion(60)
        try await host.waitUntil("suggestions.at(-1) === 60 && frames[0].suggestions.at(-1) === 60", label: "live local-frame FPS changes")
        let remoteLast = try await remoteValue("suggestions.at(-1)") as? Int
        expect(remoteLast == 60, "cross-origin author gets the live update")
        _ = try await host.script("""
        wallpaperPropertyListener = {applyGeneralProperties(properties) {
            window.originalWidth = properties.display.width;
            properties.fps = -1;
            properties.display.width = -2;
        }};
        true
        """)
        try await host.waitUntil("window.originalWidth > 0", label: "late listener receives and mutates its copy")
        _ = try await host.script("""
        window.replacementProperties = [];
        wallpaperPropertyListener.applyGeneralProperties = properties => {
          replacementProperties.push([properties.fps, properties.display.width, properties.volume.value]);
        };
        wallpaperRegisterPropertyListener(wallpaperPropertyListener);
        true
        """)
        try await host.waitUntil("replacementProperties.length === 1 && replacementProperties[0][0] === 60 && replacementProperties[0][1] === originalWidth",
                                 label: "replacement callback receives the original values")
        adapter.effectiveVolume = 0.75
        adapter.applyGeneralProperties(to: host.view)
        try await host.waitUntil("replacementProperties.length === 2 && replacementProperties[1][0] === 60 && replacementProperties[1][2] === 0.75",
                                 label: "changed volume is delivered at the same FPS")

        adapter.applyFrameRateSuggestion(30)
        adapter.frameEndpointRegistry.revokeAll(in: host.view)
        host.view.loadHTMLString(author + hold + "<div id='replacement'></div>", baseURL: nil)
        try await host.waitUntil(parsingWithHello, label: "replacement document gets a fresh hello while parsing")
        expect(scheme.pendingParserScript != nil, "replacement document waits for its own parser script")
        _ = try await host.script("""
        wallpaperPropertyListener.setPaused = paused => {
          if (!paused) window.resumeObservation = [document.readyState, suggestions.at(-1)];
        };
        true
        """)
        adapter.applyPausedState(false, to: host.view, frameRateChanged: true)
        try await host.waitUntil("JSON.stringify(resumeObservation) === '[\"loading\",30]'", label: "pre-DOM resume gets current FPS")
        scheme.releaseParser()
        try await host.waitUntil("document.getElementById('replacement') !== null && (\(settled))",
                                 label: "same view replacement replay settled")
        let replacement = try await host.script("suggestions.slice()") as? [Int]
        expect(replacement == [30], "replacement resume, DOM and listener replay share the first suggestion")
        let late = adapter.sequencedPushScript("window.__myWallpaperReceiveGeneralProperties({fps: 60});",
            sequence: 1000, documentNonce: main.documentNonce)
        _ = try await host.script(late + " true")
        let observed = try await host.script("suggestions.at(-1)") as? Int
        expect(observed == 30, "an evaluation queued for the old document cannot overwrite the new hint")
        adapter.paused = true
        adapter.applyPausedState(true, to: host.view)
        try await host.waitUntil("wallpaperEngine_paused === true", label: "author pause")
        let pausedSuggestions = try await host.script("suggestions.slice()") as! [Int]
        adapter.applyFrameRateSuggestion(nil)
        expect(adapter.currentFrameRateSuggestion == nil && adapter.appliedFrameRateSuggestion == 30,
               "paused mode change stores the request without applying it")
        adapter.applyFrameRateSuggestion(60)
        expect(adapter.currentFrameRateSuggestion == 60 && adapter.appliedFrameRateSuggestion == 30,
               "paused session retains the newest request")
        let afterPausedChanges = try await host.script("suggestions.slice()") as! [Int]
        expect(afterPausedChanges == pausedSuggestions, "paused mode changes send no author callbacks")
        _ = try await host.script("Object.defineProperty(document, 'readyState', {configurable:true, value:'loading'}); true")
        adapter.appliedFrameRateSuggestion = adapter.currentFrameRateSuggestion
        adapter.paused = false
        adapter.applyPausedState(false, to: host.view, frameRateChanged: true)
        try await host.waitUntil("JSON.stringify(resumeObservation) === '[\"loading\",60]'", label: "synchronous resume sees the new FPS during document load")
        _ = try await host.script("delete document.readyState; true")
        let targetScreen = adapter.screenForGeneralProperties(adapter.screenID(for: host.view))
        let displayFPS = adapter.displayFrameRate(for: targetScreen)
        expect(adapter.displayFrameRate(for: nil) == 60, "missing screen retains the display suggestion fallback")
        adapter.applyFrameRateSuggestion(nil)
        try await host.waitUntil("suggestions.at(-1) === \(displayFPS)", label: "return to the display suggestion")
        _ = try await host.script("suggestions.length = 0; true")
        adapter.applyFrameRateSuggestion(displayFPS)
        expect(adapter.currentFrameRateSuggestion == displayFPS && adapter.appliedFrameRateSuggestion == displayFPS,
               "same visible value still adopts explicit mode")
        adapter.applyFrameRateSuggestion(nil)
        expect(adapter.currentFrameRateSuggestion == nil && adapter.appliedFrameRateSuggestion == nil,
               "same visible value still adopts display mode")
        let differentFPS = displayFPS == 30 ? 60 : 30
        adapter.applyFrameRateSuggestion(differentFPS)
        try await host.waitUntil("suggestions.at(-1) === \(differentFPS)", label: "explicit suggestion differs from display")
        adapter.applyFrameRateSuggestion(nil)
        try await host.waitUntil("suggestions.at(-1) === \(displayFPS)", label: "changed suggestion returns to display")
        let modeChangeCallbacks = try await host.script("suggestions.slice()") as! [Int]
        expect(modeChangeCallbacks == [differentFPS, displayFPS],
               "expected only changed suggestions \([differentFPS, displayFPS]), received \(modeChangeCallbacks)")
    }

    static func followDisplayFPSWhilePaused() async throws {
        let adapter = Adapter()
        adapter.testDisplayFPS = 60
        let author = """
        <script>
          window.suggestions = [];
          wallpaperPropertyListener = {
            applyGeneralProperties(p) { suggestions.push([p.fps,p.paused.value,p.volume.value]); },
            setPaused(p) { if (!p) window.resumeFPS = suggestions.at(-1)?.[0]; }
          };
        </script>
        """
        let host = PageHost(html: author, adapter: adapter, initialGeneralPropertiesJSON: #"{"fps":60}"#,
                            awaitCurrentGeneralProperties: true)
        defer { host.close() }
        try await host.open()
        let screen = NSScreen.main!
        let screenID = Adapter.screenID(for: screen)!
        adapter.surfaces.removeAll()
        adapter.surfaces[screenID] = .init(webView: host.view, screenID: screenID,
                                         displayInputs: adapter.displayInputs(for: screen, screenID: screenID))
        adapter.applyGeneralProperties(to: host.view)
        try await host.waitUntil("suggestions.at(-1)?.[0] === 60", label: "author starts at 60")
        adapter.paused = true
        adapter.applyPausedState(true, to: host.view)
        try await host.waitUntil("suggestions.at(-1)?.[1] === true", label: "author receives pause")

        adapter.testDisplayFPS = 48
        let whilePaused = adapter.displayInputs(for: screen, screenID: screenID)
        expect(whilePaused.defaultFPS == 60, "the physical update leaves the adopted paused FPS alone")
        adapter.surfaces[screenID]?.displayInputs = whilePaused
        adapter.effectiveVolume = 0.6
        adapter.applyGeneralProperties(to: host.view)
        try await host.waitUntil("Math.abs(suggestions.at(-1)?.[2] - 0.6) < 0.001", label: "other general properties still update")
        let pausedFPS = try await host.script("suggestions.at(-1)[0]") as? Int
        expect(pausedFPS == 60, "the unchanged paused FPS survives a volume push")
        adapter.frameEndpointRegistry.revokeAll(in: host.view)
        adapter.installDocumentStartScripts(in: host.view.configuration.userContentController, screenID: screenID)
        host.view.loadHTMLString(author + "<div id='paused-reload'></div>", baseURL: nil)
        try await host.waitUntil("document.querySelector('#paused-reload') && suggestions.at(-1)?.[1] === true",
                                 label: "page reload consumes its paused seed")
        let reloadedFPS = try await host.script("suggestions.map(p => p[0])") as? [Int]
        expect(reloadedFPS == [60], "the reloaded author sees the adopted FPS exactly once")

        adapter.resumePlayback(at: 1)
        try await host.waitUntil("resumeFPS === 48 && suggestions.at(-1)?.[1] === false",
                                 label: "resume callback synchronously consumes the fresh display FPS")
        expect(adapter.surfaces[screenID]?.displayInputs.defaultFPS == 48,
               "the retained Surface is updated to the accepted physical FPS")
        _ = try await host.script("suggestions.length = 0; true")
        adapter.applyFrameRateSuggestion(48)
        adapter.applyFrameRateSuggestion(nil)
        try await host.wait(0.15)
        let equalModeDeliveries = try await host.script("suggestions.length") as? Int
        expect(equalModeDeliveries == 0, "equal display and explicit values do not issue a new FPS delivery")
    }

    static func generalFPSWithoutHello(initiallyPaused: Bool, lateFPS: Int) async throws {
        let adapter = Adapter()
        adapter.appliedFrameRateSuggestion = 60
        adapter.defersFrameHello = true
        adapter.paused = initiallyPaused
        let seed = adapter.currentGeneralPropertiesJSON(for: NSScreen.main, screenID: 1)
        let host = PageHost(html: """
            <script>
              window.suggestions = [];
              window.recordFPS = p => {
                suggestions.push(p.fps);
                if (\(initiallyPaused) && p.fps === 60) throw new Error('side effect before author error');
              };
              wallpaperRegisterPropertyListener({ applyGeneralProperties: recordFPS });
            </script>
            """, adapter: adapter, initialGeneralPropertiesJSON: seed, awaitCurrentGeneralProperties: true,
            initiallyPaused: initiallyPaused)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("suggestions.length === 1 && suggestions[0] === 60", label: "unacknowledged document gets the seed")
        _ = try await host.script("__myWallpaperApplyGeneralProperties(); true")
        adapter.appliedFrameRateSuggestion = lateFPS
        host.endpointStub.releaseHellos()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "late hello recovers")
        let expected = lateFPS == 60 ? [60] : [60, lateFPS]
        let helloSuggestions = try await host.script("suggestions.slice()") as? [Int]
        expect(helloSuggestions == expected, "only a changed live value supersedes the fallback seed")
        adapter.appliedFrameRateSuggestion = 30
        if initiallyPaused {
            adapter.paused = false
            adapter.applyPausedState(false, to: host.view, frameRateChanged: true)
        } else {
            adapter.applyGeneralProperties(to: host.view)
        }
        let finalFPS = (expected + [30]).map(String.init).joined(separator: ",")
        try await host.waitUntil("JSON.stringify(suggestions) === '[\(finalFPS)]'", label: "live state applies after hello recovers")
    }

    static func generalFPSReloadSeed(authorReload: Bool) async throws {
        let page = """
        <canvas id="mark" width="1" height="1"></canvas>
        <script>
          window.receipts = [];
          wallpaperPropertyListener = { applyGeneralProperties(value) {
            receipts.push([value.fps, wallpaperEngine_paused]);
            const canvas = document.getElementById('mark').getContext('2d');
            canvas.fillStyle = 'rgb(' + value.fps + ',0,0)';
            canvas.fillRect(0,0,1,1);
          }};
        </script>
        """
        let adapter = Adapter()
        adapter.appliedFrameRateSuggestion = 15
        let host = PageHost(html: page, crossOriginChildHTML: page, adapter: adapter,
                            documentURL: URL(string: "mwx-probe://origin/index"),
                            initialGeneralPropertiesJSON: #"{"fps":15}"#, awaitCurrentGeneralProperties: true)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("receipts[0]?.[0] === 15", label: "original author suggestion")
        let originalNonce = try await host.script("__myWallpaperHostFrameDocumentNonce") as! String
        adapter.applyFrameRateSuggestion(37)
        try await host.waitUntil("receipts.at(-1)?.[0] === 37", label: "effective old-document suggestion")
        adapter.paused = true
        adapter.applyFrameRateSuggestion(43)
        adapter.frameEndpointRegistry.revokeAll(in: host.view)
        adapter.defersFrameHello = true
        host.view.navigationDelegate = adapter
        if authorReload {
            _ = try await host.script("location.reload(); true")
        } else {
            expect(host.view.reload() != nil, "host requests real same-view reload")
        }
        let nonce = WebWallpaperHostSupport.javaScriptQuotedString(originalNonce)
        try await host.waitUntil("__myWallpaperHostFrameDocumentNonce !== \(nonce) && window.__myWallpaperHostFrameEndpointAck !== true && receipts.length > 0",
                                 label: "replacement document renders before delayed hello")
        let initialReceipts = try await host.script("JSON.stringify(receipts)") as? String
        expect(initialReceipts == "[[37,true]]", "reload must seed applied FPS and pause, got \(initialReceipts ?? "missing")")
        let pixel = try await host.script("document.getElementById('mark').getContext('2d').getImageData(0,0,1,1).data[0]") as? Int
        expect(pixel == 37, "fallback draws the current effective suggestion")
        host.endpointStub.releaseHellos()
        try await host.waitUntil("__myWallpaperHostFrameEndpointAck === true", label: "late hello reaches the new document")
        let settled = try await host.script("JSON.stringify(receipts)") as? String
        expect(settled == "[[37,true]]", "equal late value does not replay the author callback")
        adapter.paused = false
        adapter.appliedFrameRateSuggestion = adapter.currentFrameRateSuggestion
        adapter.applyPausedState(false, to: host.view, frameRateChanged: true)
        try await host.waitUntil("receipts.at(-1)?.[0] === 43 && wallpaperEngine_paused === false", label: "resume adopts the pending setting")
    }

    static func backpressureAndRevocation() async throws {
        let service = SystemMediaService.shared
        service.publish(snapshot("start", revision: 20))
        let host = PageHost(html: "<html><body><script>" + listeners + "</script></body></html>")
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'start'", label: "initial media")
        let endpoint = host.adapter.frameEndpointRegistry.endpoints(in: host.view).first!
        expect(host.adapter.isSystemMediaEndpointCurrent(endpoint, in: host.view), "registered endpoint remains current")
        let impostor = WebWallpaperFrameEndpointRegistry.Endpoint(token: endpoint.token,
            documentNonce: endpoint.documentNonce, frameInfo: endpoint.frameInfo,
            now: ProcessInfo.processInfo.systemUptime)
        expect(!host.adapter.isSystemMediaEndpointCurrent(impostor, in: host.view),
               "matching token and nonce never admit a different endpoint object")
        endpoint.leaseExpiresAt = ProcessInfo.processInfo.systemUptime - 1
        expect(!host.adapter.isSystemMediaEndpointCurrent(endpoint, in: host.view), "expired registered endpoint is rejected")
        endpoint.renewLease(now: ProcessInfo.processInfo.systemUptime)
        expect(host.adapter.isSystemMediaEndpointCurrent(endpoint, in: host.view), "current renewed endpoint is accepted")
        let screen = NSScreen.main
        let general = try JSONSerialization.jsonObject(with: Data(
            host.adapter.currentGeneralPropertiesJSON(for: screen, screenID: 7).utf8)) as! NSDictionary
        let frame = screen?.frame ?? .zero
        let expectedGeneral: NSDictionary = [
            "fps": screen.map { max(1, min(60, $0.maximumFramesPerSecond)) } ?? 60,
            "language": "zh-cn", "paused": ["value": false], "volume": ["value": host.adapter.effectiveVolume],
            "display": ["value": "Monitor7", "width": Int(frame.width), "height": Int(frame.height),
                        "scale": screen?.backingScaleFactor ?? 1]
        ]
        expect(general == expectedGeneral, "complete general bag preserves display, language and media values")
        for value: Float in [.nan, .infinity, -.infinity] {
            host.adapter.effectiveVolume = value
            expect(host.adapter.currentGeneralPropertiesJSON(for: screen, screenID: 7) == #"{"fps":60,"language":"en-us"}"#,
                   "nonfinite general value uses the existing fallback without an Objective-C exception")
        }
        host.adapter.effectiveVolume = 0.4
        _ = try await host.script("window.__myWallpaperResolveNetworkRequest = payload => { window.nativeReply = payload; }; true")
        let replies: [[String: Any]] = [
            ["ok": false, "error": "destination_not_allowed"],
            ["ok": false, "error": "authorization_timeout"],
            ["ok": true, "status": 206, "headers": ["Content-Type": "application/octet-stream"],
             "body": Data([0, 255, 128]).base64EncodedString(), "bodyIsBase64": true,
             "responseURL": "https://renamed.example/clip?q=%25"]
        ]
        for (index, payload) in replies.enumerated() {
            let id = "reply-\(index)"
            host.adapter.resolveNetworkRequest(requestID: id, payload: payload, webView: host.view,
                frameInfo: endpoint.frameInfo)
            try await host.waitUntil("window.nativeReply && nativeReply.requestID === '\(id)'", label: "directed native reply")
            let json = try await host.script("JSON.stringify(window.nativeReply)") as! String
            let response = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
            var expected = payload; expected["requestID"] = id
            expect(response == expected as NSDictionary, "native reply preserves every protocol field and binary body")
        }
        let generalProjection = try JSONSerialization.data(withJSONObject: general, options: [.sortedKeys])
        print("web-general-properties-projection:" + String(decoding: generalProjection, as: UTF8.self))
        for _ in 0..<30 {
            if !endpoint.isMediaDeliveryInFlight { break }; try await host.wait(0.05)
        }
        endpoint.isMediaDeliveryInFlight = true
        service.publish(snapshot("B", revision: 21, art: false, session: 2))
        service.publish(snapshot("C", revision: 22, session: 3))
        expect(endpoint.pendingMediaSnapshot?.media.properties?.title == "C", "slow endpoint keeps only latest complete publication")
        endpoint.isMediaDeliveryInFlight = false
        let pending = endpoint.pendingMediaSnapshot!
        endpoint.pendingMediaSnapshot = nil
        host.adapter.deliverSystemMedia(pending, to: endpoint, webView: host.view)
        try await host.waitUntil("__myWallpaperMediaState.properties.title === 'C' && __myWallpaperMediaState.thumbnail.thumbnail.startsWith('data:')", label: "coalesced artwork preserved")
        host.adapter.frameEndpointRegistry.revokeAll(in: host.view)
        expect(!host.adapter.isSystemMediaEndpointCurrent(endpoint, in: host.view), "revoked endpoint immediately loses identity")
        host.adapter.refreshSystemMediaSubscription()
        host.adapter.deliverSystemMedia(snapshot("late", revision: 23), to: endpoint, webView: host.view)
        try await host.wait(0.1)
        expect(endpoint.pendingMediaSnapshot == nil, "revoked endpoint cannot retain/requeue pending media")
    }
}
@main enum Harness {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let name = CommandLine.arguments[1]
        Task { @MainActor in
            do { try await Scenarios.run(name); exit(0) }
            catch { print("web-system-media-failed: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
'''


class WebSystemMediaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="mwx-web-system-media-")
        cls.directory = Path(cls.temporary.name)
        types = (HOST / "WebWallpaperHostTypes.swift").read_text()
        endpoints = (HOST / "WebWallpaperFrameEndpointRegistry.swift").read_text()
        base = PARITY_HARNESS[:PARITY_HARNESS.index("@MainActor\nenum Scenarios")]
        # Keep the real WK layout/run loop away from the user's desktop.
        base = base.replace("        window.orderFrontRegardless()",
                            "        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))\n"
                            "        window.orderFrontRegardless()", 1)
        base = base.replace(source_block(base, "final class Adapter"), ADAPTER)
        base = base.replace("var propertiesJSON: String? }", "var propertiesJSON: String?; var id = UUID(); var language = \"zh-cn\" }")
        base = base.replace(source_block(base, "final class WebWallpaperFrameEndpointRegistry"),
                            source_block(endpoints, "final class WebWallpaperSpectrumPush") + "\n"
                            + source_block(endpoints, "final class WebWallpaperFrameEndpointRegistry"))
        base = base.replace(source_block(base, "final class FrameEndpointHelloStub"), HANDLER)
        base = base.replace("    // RUNTIME_HELPERS", "")
        base = base.replace("// RUNTIME_HELPERS", SERVICE)
        methods = source_block(types, "struct SurfaceDisplayInputs") + "\n"
        methods += method(types, "static func webCompatibilityScript(")
        surface = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+Surface.swift").read_text()
        methods += "\n" + "\n".join(method(surface, name) for name in (
            "func installDocumentStartScripts(", "static func enableCanvasFilters(",
        ))
        lifecycle = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+Lifecycle.swift").read_text()
        methods += "\n" + "\n".join(method(lifecycle, name) for name in (
            "func handleFrameEndpointHello(", "func displayInputs(", "private func resumePlayback(",
        ))
        navigation = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+NavigationDelegate.swift").read_text()
        methods += "\n" + source_block(navigation, "enum NavigationDecision")
        methods += "\n" + "\n".join(method(navigation, name) for name in (
            "func webView(\n        _ webView: WKWebView,\n        decidePolicyFor", "static func navigationDecision(",
            "static func isLoopbackHost(", "func navigationPolicy(", "static func isSameDocumentNavigation("))
        runtime = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text()
        methods += "\n" + "\n".join(method(runtime, name) for name in (
            "func currentGeneralProperties(", "func adoptedDisplayFPS(", "func currentGeneralPropertiesJSON(",
            "func displayFrameRate(", "func applyFrameRateSuggestion(",
            "func applyGeneralProperties(", "func applyPausedState(", "func applyPlaybackRate("))
        methods = methods.replace("max(1, min(60, screen?.maximumFramesPerSecond ?? 60))",
                                  "testDisplayFPS ?? max(1, min(60, screen?.maximumFramesPerSecond ?? 60))")
        reply = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        methods += "\n" + "\n".join(method(reply, name) for name in (
            "func resolveNetworkRequest(", "func sequencedPushScript(",
            "func generalPropertiesPushBody(for webView:", "func generalPropertiesPushBody(for screen:",
            "func screenForGeneralProperties(", "func deliverStatePush("))
        base = base.replace("// ADAPTER_METHODS", methods)
        base = base.replace("        endpointStub.webView = view", """        let screen = self.adapter.screenForGeneralProperties(1)!
        self.adapter.surfaces[1] = .init(webView: view, screenID: 1,
                                         displayInputs: self.adapter.displayInputs(for: screen, screenID: 1))
        endpointStub.webView = view""")
        base = base.replace("    func close() { window.orderOut(nil) }", """    func close() {
            adapter.frameEndpointRegistry.revokeAll(in: view)
            adapter.surfaces.removeAll()
            adapter.refreshSystemMediaSubscription()
            view.stopLoading()
            window.orderOut(nil)
        }""")
        extension = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+SystemMedia.swift").read_text().replace(
            "extension DedicatedWebWallpaperHostPlaceholderAdapter", "extension Adapter")
        network = NETWORK_FIXTURE.read_text()
        (cls.directory / "Harness.swift").write_text(
            base + source_block(network, "final class NetworkBridgeStub") + "\n" + extension + SCENARIOS)
        shared = ROOT / "MyWallpaperX/Core/Playback/SystemMedia"
        result = subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", str(shared / "SystemMediaSnapshotStore.swift"),
            str(shared / "SystemMediaSnapshot.swift"), str(HOST / "WebWallpaperPlaybackScript.swift"),
            *map(str, sorted(HOST.glob("DedicatedWebWallpaperHostCompatibilityScript+*.swift"))),
            str(HOST.parent / "Support/WebWallpaperCSSImportTransformer.swift"),
            str(HOST.parent / "Support/WebWallpaperTextMatching.swift"),
            str(cls.directory / "Harness.swift"), "-o", str(cls.directory / "harness")
        ], text=True, capture_output=True, timeout=180)
        if result.returncode:
            cls.temporary.cleanup()
            raise AssertionError(result.stderr)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def scenario(self, name):
        result = subprocess.run([str(self.directory / "harness"), name], text=True, capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"web-system-media-pass: {name}", result.stdout)

    def test_cached_legacy_original_references_and_delete(self):
        self.scenario("cached-legacy")

    def test_live_reentrant_legacy_listener_replacement(self):
        self.scenario("live-reentrant-legacy")

    def test_live_reentrant_modern_listener_registration(self):
        self.scenario("live-reentrant-modern")

    def test_reentrant_legacy_listener_replacement(self):
        self.scenario("reentrant-legacy")

    def test_legacy_callbacks_and_enabled_empty_session(self):
        self.scenario("legacy")

    def test_system_song_state_and_local_page_independence(self):
        self.scenario("state")

    def test_directed_frames_and_navigation_revoke(self):
        self.scenario("frames")

    def test_display_inputs_only_refresh_affected_consumers(self):
        self.scenario("surface-display-inputs")

    def test_frame_rate_suggestion_first_live_and_reloaded_callbacks(self):
        self.scenario("general-fps")

    def test_paused_display_frame_rate_is_adopted_before_author_resume(self):
        self.scenario("paused-display-fps")

    def test_frame_rate_suggestion_has_document_seed_fallback(self):
        self.scenario("general-fps-no-hello")

    def test_frame_rate_reload_seeds_applied_suggestion_while_paused(self):
        self.scenario("general-fps-reload-seed")

    def test_complete_latest_snapshot_and_endpoint_revocation(self):
        self.scenario("backpressure")

    def test_remote_producer_and_replay_without_local_capture(self):
        self.scenario("remote")
