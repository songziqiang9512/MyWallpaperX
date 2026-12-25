"""Exercise production endpoint audio demand, retirement, and ordered silence.

WebKit delivery is delayed by the harness. The real registry, surface message
handler, demand reducer, goodbye branch, lease work, and spectrum methods execute;
no CoreAudio device or App is started. A separate JS check runs actual registration
and hello-ACK source for pre-ACK and re-registration ordering. Media-control JS
also preserves author setters/notifications while deduplicating each target list.
"""
from pathlib import Path
import json
import subprocess
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import early_media_methods, host_pause_script, source_block
from script.tests.web.test_web_spectrum_delivery import HARNESS as DELIVERY_HARNESS

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

ADAPTER_STATE = r'''
    struct Request {
        let id = UUID()
        var propertiesJSON: String? = "{}"
        var rootURL = URL(fileURLWithPath: "/a")
        var resourceGrants: [WebWallpaperResourceGrant] = []
    }
    // DIRECTORY TYPES
    var directorySnapshotsByProperty: [String: DirectorySnapshot] = [:]
    var directoryAccessErrorsByProperty: [String: String] = [:]
    struct Surface { let webView: WKWebView; let audioDemandMessageHandler: WebAudioDemandMessageHandler }
    enum Event { case audioSpectrumDemandChanged(Bool, requestID: UUID) }
    var surfaces: [CGDirectDisplayID: Surface] = [:]
    var cachedResourceProperties: ResourceProperties?
    var currentRequest: Request? = Request() { didSet { cachedResourceProperties = nil } }
    var lastPublishedAudioSpectrumDemand = false
    var events: [Bool] = []
    var eventHandler: ((Event) -> Void)?
    init() {
        eventHandler = { [weak self] event in
            if case let .audioSpectrumDemandChanged(active, _) = event { self?.events.append(active) }
        }
    }
    func screenID(for view: WKWebView) -> CGDirectDisplayID? {
        surfaces.first { $0.value.webView === view }?.key
    }
    func screenIDForStartedNavigation(_ navigation: WKNavigation?, webView: WKWebView) -> CGDirectDisplayID? {
        screenID(for: webView)
    }
    func forEachWebView(_ action: (WKWebView) -> Void) { surfaces.values.forEach { action($0.webView) } }
    func stopFrameEndpointLeaseRenewalTimer() {}
    func ensureFrameEndpointLeaseRenewalTimer() {}
    var currentSpectrumPush: WebWallpaperSpectrumPush?
    var effectiveVolume = 1.0
    var outputActivityAllowed = true
    var currentPlaybackRate = 1.0
    var paused = false
    var resourceRefreshes = 0
    var directoryScans = 0
    var directoryWatchTimerRunning = false
    func reconfigureDirectoryWatchers(with paths: Set<String>) {}
    func startDirectoryWatchTimer() { directoryWatchTimerRunning = true }
    func stopAllDirectoryWatchers() {}
    func stopDirectoryWatchTimer() { directoryWatchTimerRunning = false }
    var generalPropertyPushes = 0
    func applyGeneralProperties(to webView: WKWebView) {
        generalPropertyPushes += 1
        let body = generalPropertiesPushBody(for: webView)
        deliverStatePush(to: webView) { endpoint in
            sequencedPushScript(body, sequence: endpoint.advancePushSequence(), documentNonce: endpoint.documentNonce)
        }
    }
    func refreshReadableResourceRoots() { resourceRefreshes += 1 }
    func syncFetchAllDirectoryProperties() { directoryScans += 1 }
    static func screenID(for screen: NSScreen) -> CGDirectDisplayID { 1 }
    func currentGeneralPropertiesJSON(for screen: NSScreen?, screenID: CGDirectDisplayID?) -> String { "{}" }
    var currentSystemMediaSnapshot: SystemMediaSnapshot?
    func isSystemMediaEndpointCurrent(_ endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, in view: WKWebView) -> Bool { false }
    func deliverSystemMedia(_ snapshot: SystemMediaSnapshot, to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, webView: WKWebView) {}
'''
NATIVE_STUBS = r'''
typealias CGDirectDisplayID = UInt32
@MainActor protocol WKScriptMessageHandler {}
@MainActor final class WKUserContentController {}
@MainActor final class WKNavigation {}
@MainActor struct WKScriptMessage { let name: String; let body: Any }
@MainActor final class NSScreen {
    static let screens: [NSScreen] = []
    static let main: NSScreen? = nil
}
extension WKWebView {
    func evaluateJavaScript(_ script: String, completionHandler: ((Any?, Error?) -> Void)?) {
        sent.append(.init(script: script, frame: WKFrameInfo(-1), finish: { _ in }))
    }
}

'''
CHECKS = r'''
@main struct EndpointAudioChecks {
    @MainActor static func expect(_ value: @autoclosure () -> Bool, _ reason: String) {
        precondition(value(), reason)
    }
    @MainActor static func payload(_ endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, _ active: Bool = true) -> [String: Any] {
        ["token": endpoint.token, "nonce": endpoint.documentNonce, "active": active]
    }
    @MainActor static func send(_ adapter: Adapter, _ screen: UInt32, _ body: [String: Any]) {
        adapter.surfaces[screen]!.audioDemandMessageHandler.userContentController(
            WKUserContentController(), didReceive: WKScriptMessage(name: "wallpaperHostAudioDemand", body: body))
    }
    @MainActor static func checkLateChallengeLifetime() async {
        var owner: Adapter? = Adapter()
        var view: WKWebView? = WKWebView()
        owner!.surfaces[1] = .init(webView: view!, audioDemandMessageHandler: WebAudioDemandMessageHandler(adapter: owner!, screenID: 1))
        var endpoint = owner!.frameEndpointRegistry.register(
            documentNonce: "retired-challenge", frameInfo: WKFrameInfo(42), in: view!
        )
        owner!.renewFrameEndpointLeases()
        weak var goneOwner = owner
        weak var goneView = view
        weak var goneEndpoint = endpoint
        let reply = view!.pending.removeFirst().finish
        view!.sent.removeAll()
        owner!.frameEndpointRegistry.revokeAll(in: view!)
        owner!.surfaces.removeAll()
        endpoint = nil
        view = nil
        owner = nil
        expect(goneOwner == nil && goneView == nil && goneEndpoint == nil,
               "an unanswered challenge must not keep a retired document or host alive")
        reply(.success(true))
        for _ in 0..<8 { await Task.yield() }
        expect(goneOwner == nil && goneView == nil && goneEndpoint == nil,
               "a late challenge cannot restore the retired route")
    }

    @MainActor static func main() async {
        await checkLateChallengeLifetime()
        let adapter = Adapter(), first = WKWebView(), second = WKWebView()
        let firstHandler = WebAudioDemandMessageHandler(adapter: adapter, screenID: 1)
        adapter.surfaces[1] = .init(webView: first, audioDemandMessageHandler: firstHandler)
        adapter.surfaces[2] = .init(webView: second, audioDemandMessageHandler: WebAudioDemandMessageHandler(adapter: adapter, screenID: 2))
        for _ in 0..<2 {
            adapter.applyCompatibilityState(to: first)
            adapter.applyCompatibilityState(to: second)
        }
        expect(adapter.resourceRefreshes == 0 && adapter.directoryScans == 0,
               "per-surface DOM-ready/didFinish state replay must not repeat global resource work")
        expect(first.sent.count == 2 && second.sent.count == 2, "every surface retains compatibility-state replay")
        first.sent.removeAll(); second.sent.removeAll()
        _ = adapter.frameEndpointRegistry.register(documentNonce: "volume-top", frameInfo: WKFrameInfo(55), in: first)!
        _ = adapter.frameEndpointRegistry.register(documentNonce: "volume-child", frameInfo: WKFrameInfo(56), in: first)!
        _ = adapter.frameEndpointRegistry.register(documentNonce: "other-surface", frameInfo: WKFrameInfo(57), in: second)!
        adapter.applyVolume(0.375, to: first)
        let initialControls = first.sent
        adapter.outputActivityAllowed = false
        adapter.applyVolume(0.875, to: first)
        let mutedControls = Array(first.sent.dropFirst(initialControls.count))
        expect(initialControls.count == 2 && mutedControls.count == 2 && second.sent.isEmpty,
               "a volume update submits exactly one combined delivery per frame of the selected surface")
        print("combined-volume=" + String(data: try! JSONEncoder().encode(
            [initialControls, mutedControls].map { $0.map(\.script) }), encoding: .utf8)!)
        adapter.frameEndpointRegistry.revokeAll(in: first)
        adapter.frameEndpointRegistry.revokeAll(in: second)
        adapter.outputActivityAllowed = true
        first.sent.removeAll(); first.pending.removeAll(); adapter.generalPropertyPushes = 0
        let propertyJSON = #"{"speed":{"value":4},"enabled":{"value":true}}"#
        let initialQuotes = WebWallpaperHostSupport.propertyFormattingCount
        adapter.applyProperties(propertyJSON)
        expect(WebWallpaperHostSupport.propertyFormattingCount == initialQuotes &&
               first.sent.isEmpty && second.sent.isEmpty, "no recipient does not prepare a property body")
        let propertyFrame = adapter.frameEndpointRegistry.register(documentNonce: "property-only", frameInfo: WKFrameInfo(30), in: first)!
        let otherPropertyFrame = adapter.frameEndpointRegistry.register(
            documentNonce: "second-display", frameInfo: WKFrameInfo(31), in: second)!
        _ = otherPropertyFrame.advancePushSequence()
        adapter.applyProperties(propertyJSON)
        expect(WebWallpaperHostSupport.propertyFormattingCount == initialQuotes + 1,
               "both displays share one property body")
        expect(adapter.generalPropertyPushes == 0 && first.sent.count == 1 && first.sent[0].frame.id == 30,
               "user property changes deliver the full payload without repeating unchanged general properties")
        expect(second.sent.count == 1 && second.sent[0].frame.id == 31 &&
               otherPropertyFrame.pushSequence > propertyFrame.pushSequence,
               "each display receives the shared update with its own frame sequence")
        print("property-push=" + String(data: try! JSONEncoder().encode(first.sent[0].script), encoding: .utf8)!)
        print("property-push-second=" + String(data: try! JSONEncoder().encode(second.sent[0].script), encoding: .utf8)!)
        adapter.frameEndpointRegistry.revoke(token: otherPropertyFrame.token, in: second)
        second.sent.removeAll(); second.pending.removeAll()
        adapter.frameEndpointRegistry.revoke(token: propertyFrame.token, in: first)
        first.sent.removeAll(); first.pending.removeAll()
        let only = adapter.frameEndpointRegistry.register(documentNonce: "only-audio", frameInfo: WKFrameInfo(1), in: first)!
        let passive = adapter.frameEndpointRegistry.register(documentNonce: "passive", frameInfo: WKFrameInfo(2), in: first)!
        let idleSequence = passive.pushSequence
        send(adapter, 1, ["active": true])
        var wrong = payload(only); wrong["nonce"] = "old-document"
        send(adapter, 1, wrong)
        send(adapter, 2, payload(only))
        adapter.goodbye(payload(only), nonce: passive.documentNonce, webView: first)
        adapter.goodbye(payload(only), nonce: only.documentNonce, webView: second)
        expect(adapter.events.isEmpty && adapter.frameEndpointRegistry.contains(only, in: first),
               "a token is valid only for its own document and web view, for both demand and goodbye")
        send(adapter, 1, payload(only)); send(adapter, 1, payload(only))
        expect(adapter.events == [true], "duplicate hello/demand reports acquire only one aggregate lease")
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([0.5]), to: first)
        expect(first.sent.count == 1 && passive.pushSequence == idleSequence, "only the declared audio frame receives periodic spectrum")
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([0.8]), to: first)
        adapter.goodbye(payload(only), nonce: only.documentNonce, webView: first)
        expect(adapter.events == [true, false], "the real goodbye branch releases the sole audio consumer")
        expect(adapter.frameEndpointRegistry.endpoints(in: first).count == 1, "passive document remains registered")
        expect(first.sent.count == 2 && first.sent.last!.frame.id == 2 && first.sent.last!.script.contains("fill(0)"),
               "last withdrawal preserves one ordered silence for retained passive documents")
        let afterGoodbye = first.sent.count
        first.finish(1)
        for _ in 0..<8 { await Task.yield() }
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([0.9]), to: first)
        send(adapter, 1, payload(only))
        expect(first.sent.count == afterGoodbye && adapter.events == [true, false], "old completions and old demand cannot revive retired audio")

        let next = adapter.frameEndpointRegistry.register(documentNonce: "new-audio", frameInfo: WKFrameInfo(3), in: first)!
        let other = adapter.frameEndpointRegistry.register(documentNonce: "other-display", frameInfo: WKFrameInfo(4), in: second)!
        send(adapter, 1, payload(next)); send(adapter, 2, payload(other))
        expect(adapter.events == [true, false, true], "two displays share one published capture demand")
        let beforePartialWithdrawal = first.sent.count
        send(adapter, 1, payload(next, false))
        expect(adapter.lastPublishedAudioSpectrumDemand && first.sent.count == beforePartialWithdrawal + 1
               && first.sent.last!.frame.id == 3 && first.sent.last!.script.contains("fill(0)"),
               "withdrawing one live consumer preserves the other and clears only its own bars")
        send(adapter, 1, payload(next))
        adapter.goodbye(payload(next), nonce: next.documentNonce, webView: first)
        expect(adapter.lastPublishedAudioSpectrumDemand, "removing one display consumer preserves the other")
        adapter.goodbye(payload(other), nonce: other.documentNonce, webView: second)
        expect(adapter.events.last == false, "removing the final display consumer releases capture")

        let a = adapter.frameEndpointRegistry.register(documentNonce: "new-main", frameInfo: WKFrameInfo(5), in: first)!
        let b = adapter.frameEndpointRegistry.register(documentNonce: "survivor", frameInfo: WKFrameInfo(6), in: second)!
        send(adapter, 1, payload(a)); send(adapter, 2, payload(b))
        adapter.clearAudioSpectrumDemand(for: 1)
        expect(adapter.lastPublishedAudioSpectrumDemand && !a.audioDemandActive && b.audioDemandActive,
               "surface withdrawal preserves the other display's consumer")
        send(adapter, 1, payload(a))
        adapter.webView(first, didStartProvisionalNavigation: WKNavigation())
        expect(adapter.lastPublishedAudioSpectrumDemand && adapter.frameEndpointRegistry.endpoints(in: first).isEmpty,
               "real main-navigation branch retires only its own display")
        adapter.webView(second, didStartProvisionalNavigation: WKNavigation())
        expect(!adapter.lastPublishedAudioSpectrumDemand, "navigation of the last consumer releases capture")

        let expiring = adapter.frameEndpointRegistry.register(documentNonce: "lease", frameInfo: WKFrameInfo(7), in: first)!
        send(adapter, 1, payload(expiring)); expiring.leaseExpiresAt = 0
        adapter.renewFrameEndpointLeases()
        expect(!adapter.lastPublishedAudioSpectrumDemand, "lease expiry releases audio without page goodbye")
        send(adapter, 1, payload(expiring))
        expect(!adapter.lastPublishedAudioSpectrumDemand, "expired producer cannot reacquire its retired endpoint")

        let old = adapter.frameEndpointRegistry.register(documentNonce: "challenge-old", frameInfo: WKFrameInfo(8), in: first)!
        send(adapter, 1, payload(old)); adapter.renewFrameEndpointLeases()
        adapter.goodbye(payload(old), nonce: old.documentNonce, webView: first)
        let current = adapter.frameEndpointRegistry.register(documentNonce: "challenge-new", frameInfo: WKFrameInfo(9), in: first)!
        send(adapter, 1, payload(current))
        let pendingChallenge = first.pending.first { $0.frame.id == 8 }!
        pendingChallenge.finish(.failure(NSError(domain: "old-frame", code: 1)))
        for _ in 0..<8 { await Task.yield() }
        expect(adapter.lastPublishedAudioSpectrumDemand && current.audioDemandActive,
               "a late old-frame challenge failure cannot withdraw replacement demand")
        let activeEvents = adapter.events.count
        adapter.handleAudioSpectrumDemand(payload(old, false), nonce: old.documentNonce, webView: first)
        expect(adapter.events.count == activeEvents && current.audioDemandActive, "old false cannot clear new document")

        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([1]), to: first)
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([0.8]), to: first)
        let beforeWithdraw = first.sent.count
        send(adapter, 1, payload(current, false))
        expect(first.sent.count == beforeWithdraw + 1 && first.sent.last!.script.contains("fill(0)"),
               "live last consumer receives one newer ordered clear")
        let clearSequence = current.pushSequence
        first.finish(9)
        for _ in 0..<8 { await Task.yield() }
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush([1]), to: first)
        expect(current.pushSequence == clearSequence && current.pendingSpectrumPush == nil,
               "late in-flight completion cannot flush pending bars after withdrawal")
        send(adapter, 1, payload(current, false))
        expect(current.pushSequence == clearSequence, "duplicate false does not stream silence")

        adapter.surfaces[1] = .init(webView: WKWebView(), audioDemandMessageHandler: WebAudioDemandMessageHandler(adapter: adapter, screenID: 1))
        firstHandler.userContentController(WKUserContentController(), didReceive: .init(name: "wallpaperHostAudioDemand", body: payload(current)))
        expect(!adapter.lastPublishedAudioSpectrumDemand, "retired surface handler cannot grant new surface demand")
        let replacementView = adapter.surfaces[1]!.webView
        adapter.handleFrameEndpointHello(nonce: "ack-old", frameInfo: WKFrameInfo(10), webView: replacementView)
        let ackOld = adapter.frameEndpointRegistry.endpoints(in: replacementView).first { $0.documentNonce == "ack-old" }!
        send(adapter, 1, payload(ackOld))
        adapter.goodbye(payload(ackOld), nonce: ackOld.documentNonce, webView: replacementView)
        adapter.handleFrameEndpointHello(nonce: "ack-current", frameInfo: WKFrameInfo(11), webView: replacementView)
        adapter.handleFrameEndpointHello(nonce: "ack-current", frameInfo: WKFrameInfo(11), webView: replacementView)
        let ackCurrent = adapter.frameEndpointRegistry.endpoints(in: replacementView).first { $0.documentNonce == "ack-current" }!
        send(adapter, 1, payload(ackCurrent))
        replacementView.pending.first { $0.frame.id == 10 }!.finish(.failure(NSError(domain: "old-ack", code: 1)))
        for _ in 0..<8 { await Task.yield() }
        expect(adapter.lastPublishedAudioSpectrumDemand && ackCurrent.audioDemandActive && adapter.frameEndpointRegistry.endpoints(in: replacementView).count == 1,
               "old ACK failure cannot revoke a replacement; repeated hello shares one current endpoint")
        let duplicateAcks = replacementView.pending.filter { $0.frame.id == 11 && $0.script.contains("stale-frame-hello") }
        duplicateAcks[0].finish(.failure(NSError(domain: "superseded-ack", code: 1)))
        duplicateAcks[1].finish(.success(true))
        for _ in 0..<8 { await Task.yield() }
        expect(adapter.lastPublishedAudioSpectrumDemand && adapter.frameEndpointRegistry.contains(ackCurrent, in: replacementView),
               "a superseded ACK failure cannot withdraw the same token's newer hello")
        adapter.renewFrameEndpointLeases()
        let oldRouteChallenge = replacementView.pending.last { $0.frame.id == 11 }!
        adapter.handleFrameEndpointHello(nonce: "ack-current", frameInfo: WKFrameInfo(12), webView: replacementView)
        oldRouteChallenge.finish(.failure(NSError(domain: "superseded-challenge", code: 1)))
        for _ in 0..<8 { await Task.yield() }
        expect(adapter.lastPublishedAudioSpectrumDemand && adapter.frameEndpointRegistry.contains(ackCurrent, in: replacementView),
               "a challenge sent before repeated hello cannot retire its newer frame route")
        adapter.clearAudioSpectrumDemand()
        expect(!adapter.lastPublishedAudioSpectrumDemand, "whole-host demand withdrawal releases aggregate")
        send(adapter, 1, payload(ackCurrent))
        replacementView.pending.first { $0.frame.id == 12 }!.finish(.failure(NSError(domain: "current-ack", code: 1)))
        for _ in 0..<8 { await Task.yield() }
        expect(!adapter.lastPublishedAudioSpectrumDemand && !adapter.frameEndpointRegistry.contains(ackCurrent, in: replacementView),
               "the current ACK failure still retires its own endpoint and capture demand")
        let failedChallenge = adapter.frameEndpointRegistry.register(documentNonce: "failed-challenge", frameInfo: WKFrameInfo(13), in: replacementView)!
        send(adapter, 1, payload(failedChallenge)); adapter.renewFrameEndpointLeases()
        replacementView.pending.first { $0.frame.id == 13 }!.finish(.failure(NSError(domain: "current-challenge", code: 1)))
        for _ in 0..<8 { await Task.yield() }
        expect(!adapter.lastPublishedAudioSpectrumDemand && !adapter.frameEndpointRegistry.contains(failedChallenge, in: replacementView),
               "the current challenge failure still retires its own endpoint and capture demand")

        let snapshotAdapter = Adapter(), snapshotView = WKWebView()
        snapshotAdapter.surfaces[1] = .init(webView: snapshotView, audioDemandMessageHandler: WebAudioDemandMessageHandler(adapter: snapshotAdapter, screenID: 1))
        let listening = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "snapshot-audio", frameInfo: WKFrameInfo(20), in: snapshotView)!
        let retained = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "snapshot-passive", frameInfo: WKFrameInfo(21), in: snapshotView)!
        send(snapshotAdapter, 1, payload(listening))
        snapshotAdapter.currentSpectrumPush = WebWallpaperSpectrumPush([0.75])
        snapshotAdapter.goodbye(payload(listening), nonce: listening.documentNonce, webView: snapshotView)
        snapshotAdapter.applyCompatibilitySnapshot(to: retained, webView: snapshotView)
        var snapshots = [snapshotView.sent.last!.script]
        // Reproduce a late in-flight runtime command overwriting the cache;
        // the actual hello -> snapshot projection must still publish silence.
        snapshotAdapter.currentSpectrumPush = WebWallpaperSpectrumPush([0.9])
        snapshotAdapter.handleFrameEndpointHello(nonce: "late-passive", frameInfo: WKFrameInfo(22), webView: snapshotView)
        snapshots.append(snapshotView.sent.last!.script)
        snapshotAdapter.handleFrameEndpointHello(nonce: retained.documentNonce, frameInfo: WKFrameInfo(21), webView: snapshotView)
        snapshots.append(snapshotView.sent.last!.script)
        let renewed = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "snapshot-renewed-audio", frameInfo: WKFrameInfo(23), in: snapshotView)!
        send(snapshotAdapter, 1, payload(renewed))
        snapshotAdapter.currentSpectrumPush = WebWallpaperSpectrumPush((0..<128).map { Float($0) / 1000 })
        snapshotAdapter.applyCompatibilitySnapshot(to: renewed, webView: snapshotView)
        snapshots.append(snapshotView.sent.last!.script)
        let resumedSpectrum = snapshotAdapter.currentSpectrumPush!
        snapshotAdapter.pushAudioSpectrum(resumedSpectrum, to: snapshotView)
        let sentSpectrum = snapshotView.sent.last!.script
        expect(sentSpectrum.contains(resumedSpectrum.scriptBody())
               && snapshots.last!.contains(resumedSpectrum.arrayLiteral()),
               "fresh snapshot and running endpoint receive the same precise spectrum")
        renewed.leaseExpiresAt = 0
        snapshotAdapter.applyCompatibilitySnapshot(to: retained, webView: snapshotView)
        snapshots.append(snapshotView.sent.last!.script)
        let otherSnapshotView = WKWebView()
        snapshotAdapter.surfaces[2] = .init(webView: otherSnapshotView, audioDemandMessageHandler: WebAudioDemandMessageHandler(adapter: snapshotAdapter, screenID: 2))
        let otherScreenListener = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "other-screen-audio", frameInfo: WKFrameInfo(24), in: otherSnapshotView)!
        send(snapshotAdapter, 2, payload(otherScreenListener))
        snapshotAdapter.currentSpectrumPush = WebWallpaperSpectrumPush([0.85])
        snapshotAdapter.applyCompatibilitySnapshot(to: retained, webView: snapshotView)
        snapshots.append(snapshotView.sent.last!.script)
        snapshotAdapter.currentRequest!.propertiesJSON = #"{"slides":{"type":"directory","mode":"fetchall","value":"/a"},"blocked":{"type":"directory","mode":"fetchall","value":"/a/blocked"}}"#
        snapshotAdapter.directorySnapshotsByProperty = ["slides": .init(sourceDirectoryPath: "/a", filesByPath: ["/a/photo.jpg": 1, "/a/next.jpg": 2])]
        snapshotAdapter.directoryAccessErrorsByProperty = ["blocked": "permission denied", "obsolete": "unrelated error"]
        let formatsBeforeDirectory = WebWallpaperHostSupport.arrayFormattingCount
        snapshotAdapter.handleFrameEndpointHello(nonce: "late-directory-child", frameInfo: WKFrameInfo(25), webView: snapshotView)
        let directorySnapshot = snapshotView.sent.last!
        expect(directorySnapshot.frame.id == 25, "late child receives its own current resource snapshot")
        print("directory-snapshot=" + String(data: try! JSONEncoder().encode(directorySnapshot.script), encoding: .utf8)!)
        // The main document can register after the directory scan completes.
        // Its ordinary DOM-ready playback replay intentionally has no directory list.
        let mainFrame = WKFrameInfo(28); mainFrame.isMainFrame = true
        let initial = snapshotView.sent.count
        snapshotAdapter.handleFrameEndpointHello(nonce: "late-main", frameInfo: mainFrame, webView: snapshotView)
        snapshotAdapter.handleFrameEndpointHello(nonce: "late-main", frameInfo: mainFrame, webView: snapshotView)
        expect(snapshotView.sent.count == initial + 2, "directory replay must share main ACK, not add an evaluation")
        let beforePageHide = snapshotAdapter.frameEndpointRegistry.endpoints(in: snapshotView)
            .first { $0.documentNonce == "late-main" }!
        var previousPageCeiling = beforePageHide.pushSequence
        for _ in 0..<9 { previousPageCeiling = beforePageHide.advancePushSequence() }
        print("retired-page-ceiling=\(previousPageCeiling)")
        let lateOld = snapshotAdapter.sequencedPushScript("window.control = 'obsolete';", sequence: previousPageCeiling)
        print("old-control=" + String(data: try! JSONEncoder().encode(lateOld), encoding: .utf8)!)
        snapshotAdapter.frameEndpointRegistry.revoke(token: beforePageHide.token, in: snapshotView) // pagehide
        snapshotAdapter.handleFrameEndpointHello(nonce: "late-main", frameInfo: mainFrame, webView: snapshotView)
        expect(snapshotView.sent.count == initial + 3, "re-registration must not add a separate directory evaluation")
        expect(WebWallpaperHostSupport.arrayFormattingCount == formatsBeforeDirectory + 1,
               "the unchanged selected directory produces one sorted array for child, main and returned documents")
        let returned = snapshotAdapter.frameEndpointRegistry.endpoints(in: snapshotView)
            .first { $0.documentNonce == "late-main" }!
        let firstNew = snapshotAdapter.sequencedPushScript("window.control = 'current';", sequence: returned.advancePushSequence())
        print("new-control=" + String(data: try! JSONEncoder().encode(firstNew), encoding: .utf8)!)
        print("main-directory=" + String(data: try! JSONEncoder().encode(snapshotView.sent[initial...].map(\.script)), encoding: .utf8)!)
        let directoryDelta = Adapter.FetchAllDirectoryNotification(propertyName: "slides",
            addedOrChangedFiles: ["/a/b.jpg", "/a/彩📷\".png"], removedFiles: ["/a/photo.jpg"])
        let directoryViews = [snapshotView, otherSnapshotView]
        let counts = directoryViews.map { $0.sent.count }
        for (changes, error) in [([directoryDelta], "offline" as String?), ([], "offline"), ([], nil)] {
            snapshotAdapter.applyFetchAllDirectorySyncResult(.init(
                watchedDirectoryPaths: [], snapshotsByProperty: snapshotAdapter.directorySnapshotsByProperty,
                accessNotifications: [.init(propertyName: "slides", errorMessage: error)],
                changeNotifications: changes, hasFetchAllDirectory: false))
        }
        let directoryPushes = zip(directoryViews, counts).enumerated().map { index, pair in
            pair.0.sent.dropFirst(pair.1).filter { $0.frame.id == (index == 0 ? 21 : 24) }.map(\.script)
        }
        expect(directoryPushes.allSatisfy { $0.count == 3 }, "each screen gets a delta and its own two access transitions")
        print("directory-delta=" + String(data: try! JSONEncoder().encode(directoryPushes), encoding: .utf8)!)
        snapshotAdapter.currentRequest!.propertiesJSON = #"{"slides":{"type":"directory","mode":"fetchall","value":"/a/new-selection"}}"#
        let lateReplacement = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "late-directory-replacement", frameInfo: WKFrameInfo(26), in: snapshotView)!
        snapshotAdapter.applyCompatibilitySnapshot(to: lateReplacement, webView: snapshotView)
        var notReadySnapshots = [snapshotView.sent.last!.script]
        snapshotAdapter.currentRequest!.propertiesJSON = #"{"slides":{"type":"directory","mode":"fetchall","value":"/outside"}}"#
        snapshotAdapter.currentRequest!.resourceGrants = [.init(kind: .directory, url: URL(fileURLWithPath: "/outside"))]
        snapshotAdapter.directorySnapshotsByProperty = ["slides": .init(sourceDirectoryPath: "/outside", filesByPath: ["/outside/private.jpg": 1])]
        snapshotAdapter.currentRequest!.resourceGrants = []
        let lateRevoked = snapshotAdapter.frameEndpointRegistry.register(documentNonce: "late-directory-revoked", frameInfo: WKFrameInfo(27), in: snapshotView)!
        snapshotAdapter.applyCompatibilitySnapshot(to: lateRevoked, webView: snapshotView)
        notReadySnapshots.append(snapshotView.sent.last!.script)
        print("directory-not-ready=" + String(data: try! JSONEncoder().encode(notReadySnapshots), encoding: .utf8)!)
        // A newly added display does not start another directory scan.
        let lateDirectory = Adapter()
        let initialDirectoryView = WKWebView()
        lateDirectory.surfaces[1] = .init(webView: initialDirectoryView,
            audioDemandMessageHandler: .init(adapter: lateDirectory, screenID: 1))
        let directoryRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: directoryRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directoryRoot) }
        lateDirectory.currentRequest!.rootURL = directoryRoot
        lateDirectory.currentRequest!.propertiesJSON = #"{ "photos": { "type":"directory", "mode":"fetchall", "value":"" } }"#
        let firstDocument = WKFrameInfo(39); firstDocument.isMainFrame = true
        lateDirectory.handleFrameEndpointHello(nonce: "original-main", frameInfo: firstDocument, webView: initialDirectoryView)
        let emptyInitial = lateDirectory.computeFetchAllDirectorySyncResult(
            using: lateDirectory.currentResourceProperties().fetchAll, previousSnapshots: [:],
            rootURL: lateDirectory.currentRequest!.rootURL, grants: [])
        lateDirectory.applyFetchAllDirectorySyncResult(emptyInitial)
        let addedDirectoryView = WKWebView()
        lateDirectory.surfaces[2] = .init(webView: addedDirectoryView,
            audioDemandMessageHandler: .init(adapter: lateDirectory, screenID: 2))
        let newMain = WKFrameInfo(40); newMain.isMainFrame = true
        lateDirectory.handleFrameEndpointHello(nonce: "added-main", frameInfo: newMain, webView: addedDirectoryView)
        lateDirectory.handleFrameEndpointHello(nonce: "added-child", frameInfo: WKFrameInfo(41), webView: addedDirectoryView)
        expect(!lateDirectory.directoryWatchTimerRunning && lateDirectory.directoryScans == 0,
               "late directory replay neither scans nor starts polling for an empty selection")
        expect(initialDirectoryView.sent.map { $0.frame.id } == [39, 39] &&
               addedDirectoryView.sent.map { $0.frame.id } == [40, 41, 41],
               "new display replays only to the actual targeted main and child")
        print("added-display-directory=" + String(data: try! JSONEncoder().encode(addedDirectoryView.sent.map(\.script)), encoding: .utf8)!)
        let restoredFile = directoryRoot.appendingPathComponent("restored.png")
        try! Data([1]).write(to: restoredFile)
        let changed = ["photos": ["type": "directory", "mode": "fetchall", "value": directoryRoot.path]]
        lateDirectory.currentRequest!.propertiesJSON = String(decoding: try! JSONEncoder().encode(changed), as: UTF8.self)
        let restored = lateDirectory.computeFetchAllDirectorySyncResult(
            using: lateDirectory.currentResourceProperties().fetchAll, previousSnapshots: lateDirectory.directorySnapshotsByProperty,
            rootURL: directoryRoot, grants: [])
        let count = addedDirectoryView.sent.count
        lateDirectory.applyFetchAllDirectorySyncResult(restored)
        let afterRestore = addedDirectoryView.sent.count
        lateDirectory.applyFetchAllDirectorySyncResult(lateDirectory.computeFetchAllDirectorySyncResult(
            using: lateDirectory.currentResourceProperties().fetchAll, previousSnapshots: lateDirectory.directorySnapshotsByProperty,
            rootURL: directoryRoot, grants: []))
        expect(addedDirectoryView.sent.count == afterRestore, "an unchanged follow-up does not repeat file or access changes")
        let replayedChanges = [39, 40, 41].enumerated().map { index, id in
            (index == 0 ? initialDirectoryView.sent.dropFirst() : addedDirectoryView.sent.dropFirst(count))
                .filter { $0.frame.id == id }.map(\.script)
        }
        print("restored-display-directory=" + String(data: try! JSONEncoder().encode(replayedChanges), encoding: .utf8)!)
        print("snapshots=" + String(data: try! JSONEncoder().encode(snapshots), encoding: .utf8)!)
        print("endpoint audio demand checks passed")
    }
}
'''


class WebAudioDemandTests(unittest.TestCase):
    def test_legacy_media_demand_retains_getter_and_callback_order(self):
        bootstrap = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        opening = bootstrap.index("  let wallpaperLastMediaDemand = '';")
        ending = bootstrap.index("  window.addEventListener('pagehide'", opening)
        property_opening = bootstrap.index("  let wallpaperPropertyListenerValue =", 0, opening)
        property_ending = bootstrap.index("  const wallpaperHostVolume =", property_opening)
        setter_opening = bootstrap.index("  try {\n    Object.defineProperty(window, 'wallpaperPropertyListener',", ending)
        setter_ending = bootstrap.index("  window.wallpaperSetPlaybackStateListener =", setter_opening)
        production = (bootstrap[property_opening:property_ending] + bootstrap[opening:ending]
                      + bootstrap[setter_opening:setter_ending])
        fixture = ROOT / "script/tests/fixtures/web/WebLegacyMediaDemandChecks.js"
        program = fixture.read_text(encoding="utf-8").replace("PRODUCTION", json.dumps(production))
        result = subprocess.run(["node", "-e", program], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("legacy-media-demand-equivalence-pass", result.stdout)

    def test_media_sources_follow_values_and_actual_failures_not_url_names(self):
        resource = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapResourceRewriting.swift").read_text()
        interaction = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+InteractionAndRuntimeMedia.swift").read_text()
        bridge = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
        observers = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+MediaObservers.swift").read_text()
        foundation = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        blocks = [foundation[foundation.index("  const wallpaperHostVolume ="):foundation.index("  const nativeAudioConnect =")]]
        blocks.append(source_block(resource, "  const wallpaperHasAssignedMediaProvider =") + ")();")
        blocks += [source_block(resource, marker) + ";" for marker in (
            "  window.__myWallpaperRewriteLocalFileURL = function",
            "  const myWallpaperIsMediaOrSourceElement =",
            "  window.__myWallpaperIsInvalidMediaSourceValue = function",
            "  const myWallpaperClearInvalidMediaSource =",
            "  const myWallpaperMediaSourceDidChange =",
            "  const patchURLBackedProperty =",
        )]
        blocks += [
            "patchURLBackedProperty(HTMLMediaElement.prototype, 'src');",
            "patchURLBackedProperty(HTMLSourceElement.prototype, 'src');",
            "const originalSetAttribute = Element.prototype.setAttribute;",
            source_block(resource, "      Element.prototype.setAttribute = function") + ";",
            early_media_methods(interaction), "wallpaperMediaObserversReady = true;",
            source_block(observers, "    if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.play === 'function')"),
            source_block(observers, "    if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.pause === 'function')"),
            host_pause_script(bridge),
            source_block(resource, "    const sanitizePlaceholderMediaSources =") + ";",
        ]
        scheme = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler.swift").read_text()
        failure = method(scheme, "    func silenceFailedMediaRequestIfNeeded(")
        failure = failure.split('let script = """', 1)[1].split('"""', 1)[0]
        failure = failure.replace('\\(escapedRequestURL)', 'mwx-local://wallpaper/failed.mp4')
        script = r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
const nodes = [], notifications = [], parserPlaceholders = [];
class Element {
  constructor(tag) { this.tagName = tag; this.attributes = new Map(); this.children = []; this.parentElement = null; }
  setAttribute(name, value) { this.attributes.set(name, String(value)); }
  getAttribute(name) { return this.attributes.get(name) ?? null; }
  hasAttribute(name) { return this.attributes.has(name); }
  removeAttribute(name) { this.attributes.delete(name); }
  querySelectorAll(selector) { assert.equal(selector, 'source'); return this.children; }
}
const location = {href: 'mwx-local://wallpaper/index.html'};
class Media extends Element {
  #provider = null;
  constructor() { super('video'); this.playCalls = 0; this.pauseCalls = 0; this.loads = 0; this.paused = false; }
  get srcObject() { return this.#provider; }
  set srcObject(provider) { this.#provider = provider; }
  get src() { const value = this.getAttribute('src'); return value ? new URL(value, location.href).href : ''; }
  set src(value) { this.attributes.set('src', String(value)); }
  get currentSrc() { return this.selectedSource ?? ''; }
  play() { this.playCalls++; this.paused = false; return Promise.resolve(); }
  pause() { this.pauseCalls++; this.paused = true; }
  load() { this.loads++; }
}
class Source extends Element {
  constructor() { super('source'); }
  get src() { const value = this.getAttribute('src'); return value ? new URL(value, location.href).href : ''; }
  set src(value) { this.attributes.set('src', String(value)); }
}
const context = {URL, Element, HTMLMediaElement: Media, HTMLSourceElement: Source,
  document: {location, querySelectorAll(selector) {
    if (selector === 'audio,video,source,link') return parserPlaceholders;
    assert.equal(selector, 'audio,video'); return nodes;
  }},
  hostLogger: null, rewriteStyleValue: value => value, audioContextInstances: [], audioStreams: new Set(),
  playbackStateListeners: [paused => notifications.push(paused)],
  dispatchEvent() {}, __myWallpaperSetPagePaused() {},
  CustomEvent: function(type, init) { this.type = type; this.detail = init.detail; }};
context.window = context; vm.createContext(context);
vm.runInContext(PRODUCTION, context);
let validSources = 0;
const legal = ['null', 'undefined', '(null)', 'index.html', 'about:blank', location.href,
  'renamed/video.mp4', 'media/null', 'media/undefined', 'media/(null)', 'media/index.html',
  '/media/null', 'mwx-local://wallpaper/media/null',
  'https://example.invalid/media/null', 'https://example.invalid/media/index.html?variant=2',
  'file:///tmp/renamed/null', '/private/tmp/renamed/null'];
for (const value of legal) {
  assert.equal(context.__myWallpaperIsInvalidMediaSourceValue(value), false, value);
  const rewritten = context.__myWallpaperRewriteLocalFileURL(value);
  assert.ok(rewritten, value);
  if (value.startsWith('file:///') || value.startsWith('/private/')) assert.ok(rewritten.startsWith('mwx-local://wallpaper/__absolute__/'));
  for (const attribute of [false, true]) {
    const media = new Media();
    if (attribute) media.setAttribute('src', value); else media.src = value;
    assert.equal(media.getAttribute('src'), rewritten);
    media.play(); assert.equal(media.playCalls, 1, 'original media play receives ' + value);
    const source = new Source(); source.src = value;
    assert.equal(source.getAttribute('src'), rewritten, 'source element preserves same URL semantics');
    validSources++;
  }
}
for (const value of [null, undefined, '', '   ']) {
  assert.equal(context.__myWallpaperIsInvalidMediaSourceValue(value), true);
  assert.equal(context.__myWallpaperRewriteLocalFileURL(value), '');
  const media = new Media(); media.src = value;
  assert.equal(media.getAttribute('src'), null); media.play();
  assert.equal(media.playCalls, 1, 'native play owns resource selection and no-source failure');
}
const freshParent = new Media(), freshChild = new Source(); freshChild.src = 'media/null';
freshChild.parentElement = freshParent; freshParent.children = [freshChild];
assert.equal(freshParent.currentSrc || '', ''); assert.equal(freshParent.src || '', '');
freshParent.play(); assert.equal(freshParent.playCalls, 1, 'fresh source may be selected by native play');
const objectMedia = new Media(); objectMedia.srcObject = {};
assert.equal(objectMedia.src, ''); assert.equal(objectMedia.currentSrc, '');
objectMedia.play(); assert.equal(objectMedia.playCalls, 1, 'srcObject is handed to native play without a URL');
objectMedia.pause(); assert.equal(objectMedia.__myWallpaperAuthorPaused, true);
objectMedia.play(); assert.equal(objectMedia.__myWallpaperAuthorPaused, false);
assert.equal(objectMedia.playCalls, 2, 'author resume still delegates through both actual wrappers');
// Raw parser attributes do not go through the author setter wrappers before DCL.
for (const childSource of [false, true]) {
  for (const assigned of [false, true]) {
    const video = new Media(), source = new Source();
    source.parentElement = video;
    const declaration = childSource ? source : video;
    declaration.attributes.set('src', '');
    if (assigned) video.srcObject = {};
    let reads = 0;
    Object.defineProperty(video, 'srcObject', { get() { reads++; return assigned ? null : {}; } });
    parserPlaceholders.splice(0, parserPlaceholders.length, declaration);
    vm.runInContext('sanitizePlaceholderMediaSources()', context);
    assert.deepEqual([declaration.hasAttribute('src'), video.loads, reads], [false, assigned ? 0 : 1, 0]);
    declaration.setAttribute('src', '');
    assert.equal(video.loads, assigned ? 1 : 2, 'explicit author operation remains unchanged');
  }
}
const knownMissing = new Media(); knownMissing.src = 'media/null'; knownMissing.__mwxMissingSource = knownMissing.src;
knownMissing.play(); assert.equal(knownMissing.playCalls, 0, 'actual failed-source marker still controls play');
for (const attribute of [false, true]) {
  const changed = new Media(); changed.src = 'failed.mp4';
  changed.__mwxMissingSource = changed.src; changed.selectedSource = changed.src;
  if (attribute) changed.setAttribute('src', 'media/null'); else changed.src = 'media/null';
  assert.equal(changed.__mwxMissingSource, undefined, 'accepted source invalidates only its old failed marker');
  changed.play(); assert.equal(changed.playCalls, 1);
}
for (const attribute of [false, true]) {
  const parent = new Media(), child = new Source(); child.src = 'failed.mp4';
  child.parentElement = parent; parent.children = [child]; parent.selectedSource = child.src;
  parent.__mwxMissingSource = child.src; child.__mwxMissingSource = child.src;
  if (attribute) child.setAttribute('src', 'media/undefined'); else child.src = 'media/undefined';
  assert.equal(child.__mwxMissingSource, undefined); assert.equal(parent.__mwxMissingSource, undefined);
  parent.play(); assert.equal(parent.playCalls, 1);
}
const replaced = new Media(), attachedLater = new Source();
replaced.__mwxMissingSource = 'mwx-local://wallpaper/failed.mp4'; replaced.selectedSource = replaced.__mwxMissingSource;
attachedLater.src = 'media/index.html'; replaced.children = [attachedLater]; attachedLater.parentElement = replaced;
replaced.play(); assert.equal(replaced.playCalls, 1, 'replacement before parent attachment invalidates stale failure at consumption');
const running = new Media(), authorPaused = new Media();
running.src = 'media/null'; authorPaused.src = 'media/renamed.mp4'; authorPaused.__myWallpaperAuthorPaused = true;
nodes.push(running, authorPaused);
context.__myWallpaperSetPaused(true); context.__myWallpaperSetPaused(false);
assert.equal(running.pauseCalls, 1); assert.equal(running.playCalls, 1, 'host resume uses legal named URL');
assert.equal(authorPaused.playCalls, 0, 'host does not resume an author-paused media element');
assert.deepEqual(notifications, [true, false]);
const failed = new Media(), failedSource = new Source(), alternative = new Source(), empty = new Source();
failed.src = 'failed.mp4'; failed.selectedSource = failed.src;
failedSource.src = 'failed.mp4'; alternative.src = 'media/null';
failed.children = [failedSource, alternative, empty]; nodes.length = 0; nodes.push(failed);
vm.runInContext(FAILURE, context);
assert.equal(failed.__mwxMissingSource, 'mwx-local://wallpaper/failed.mp4');
assert.equal(failed.getAttribute('src'), null); assert.equal(failedSource.getAttribute('src'), null);
assert.equal(alternative.getAttribute('src'), 'media/null', 'one real failure does not remove an unrelated valid fallback');
failed.play(); assert.equal(failed.playCalls, 1, 'remaining authored fallback can be consumed');
for (const childOnly of [false, true]) {
  const late = new Media(); late.selectedSource = 'mwx-local://wallpaper/failed.mp4';
  if (childOnly) { const next = new Source(); next.src = 'media/null'; next.parentElement = late; late.children = [next]; }
  else late.src = 'media/null';
  nodes.length = 0; nodes.push(late); vm.runInContext(FAILURE, context);
  assert.equal(late.__mwxMissingSource, undefined); assert.equal(late.pauseCalls, 0, 'late A failure cannot pause B');
  late.play(); assert.equal(late.playCalls, 1);
}
for (const authorPaused of [false, true]) {
  const replacing = new Media(); replacing.src = 'failed.mp4'; replacing.selectedSource = replacing.src;
  nodes.length = 0; nodes.push(replacing);
  context.__myWallpaperSetPaused(true);
  if (authorPaused) replacing.pause();
  vm.runInContext(FAILURE, context);
  assert.equal(replacing.__mwxMissingSource, 'mwx-local://wallpaper/failed.mp4');
  assert.equal(replacing.loads, 1);
  replacing.src = 'recovered.mp4'; replacing.selectedSource = replacing.src;
  context.__myWallpaperSetPaused(false);
  assert.equal(replacing.playCalls, authorPaused ? 0 : 1, 'failure cleanup must not masquerade as authored pause');
}
// A noisy failed resource must not enumerate alternate children on all
// unrelated declared media. A matching sibling still needs its real cleanup.
const unrelated = new Media(); unrelated.src = 'other.mp4'; unrelated.selectedSource = unrelated.src;
let unrelatedQueries = 0;
unrelated.querySelectorAll = () => { unrelatedQueries++; throw new Error('unrelated author children'); };
Object.defineProperty(unrelated, 'srcObject', { get() { unrelatedQueries++; throw new Error('unrelated provider getter'); } });
const sibling = new Media(); sibling.src = 'failed.mp4'; sibling.selectedSource = sibling.src;
const siblingFallback = new Source(); siblingFallback.src = 'valid.mp4';
sibling.children = [siblingFallback]; nodes.length = 0; nodes.push(unrelated, sibling);
vm.runInContext(FAILURE, context);
assert.equal(unrelatedQueries, 0);
assert.equal(unrelated.pauseCalls, 0);
assert.equal(sibling.pauseCalls, 1, 'unrelated DOM hooks must not block the actual failed resource');
assert.equal(siblingFallback.getAttribute('src'), 'valid.mp4');
const stillFailed = new Media(); stillFailed.src = 'failed.mp4'; stillFailed.selectedSource = stillFailed.src;
nodes.length = 0; nodes.push(stillFailed); vm.runInContext(FAILURE, context);
stillFailed.play(); assert.equal(stillFailed.playCalls, 0, 'actual current failure without a new declaration stays suppressed');
assert.equal(stillFailed.__mwxMissingSource, 'mwx-local://wallpaper/failed.mp4');
stillFailed.srcObject = {};
stillFailed.play(); assert.equal(stillFailed.playCalls, 1, 'a stream replaces the failed URL without a new URL');
assert.equal(stillFailed.__mwxMissingSource, 'mwx-local://wallpaper/failed.mp4', 'using a provider is not evidence that the old URL is usable');
stillFailed.srcObject = null; stillFailed.play();
assert.equal(stillFailed.playCalls, 1, 'unassigning the provider restores the same failed URL policy');
for (const childOnly of [false, true]) {
  const replacing = new Media(), child = new Source();
  if (childOnly) {
    child.src = 'failed.mp4'; child.parentElement = replacing; replacing.children = [child];
  } else replacing.src = 'failed.mp4';
  replacing.srcObject = {};
  nodes.splice(0, nodes.length, replacing); vm.runInContext(FAILURE, context);
  assert.deepEqual([replacing.pauseCalls, replacing.loads, replacing.__mwxMissingSource], [0, 0, undefined],
    'a late request failure cannot pause or reload the active provider');
  assert.equal((childOnly ? child : replacing).getAttribute('src'), 'failed.mp4', 'do not alter inactive URL declarations');
  replacing.play(); assert.equal(replacing.playCalls, 1);
  replacing.srcObject = null;
  vm.runInContext(FAILURE, context);
  assert.equal(replacing.pauseCalls, 1, 'current URL failures still take their existing path');
  assert.equal(replacing.loads, childOnly ? 2 : 1, 'the existing source-element reset also reloads its parent');
}
for (const assignsRealObject of [false, true]) {
  const shadowed = new Media();
  shadowed.src = 'failed.mp4';
  if (assignsRealObject) shadowed.srcObject = {};
  let reads = 0;
  Object.defineProperty(shadowed, 'srcObject', { get() {
    reads++;
    if (assignsRealObject) throw new Error('shadow cannot hide the native provider');
    return {};
  } });
  nodes.splice(0, nodes.length, shadowed); vm.runInContext(FAILURE, context);
  shadowed.play();
  assert.deepEqual([reads, shadowed.pauseCalls, shadowed.playCalls],
    assignsRealObject ? [0, 0, 1] : [0, 1, 0],
    'only the native provider, not an author getter, supersedes the failed URL');
}
const noProbeYet = new Media();
noProbeYet.src = 'failed.mp4';
context.__mwxHasAssignedMediaProvider = null;
nodes.splice(0, nodes.length, noProbeYet); vm.runInContext(FAILURE, context);
assert.equal(noProbeYet.pauseCalls, 1, 'a page waiting for injection still uses the original URL failure path');
console.log(JSON.stringify({validSources, noSourceCases: 4, missingMarker: true, authorPause: true,
  retainedAlternative: true, sourceChanges: true, lateFailure: true, currentFailure: true}));
'''.replace('PRODUCTION', json.dumps("\n".join(blocks))).replace('FAILURE', json.dumps(failure))
        result = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout), {
            "validSources": 34, "noSourceCases": 4, "missingMarker": True,
            "authorPause": True, "retainedAlternative": True,
            "sourceChanges": True, "lateFailure": True, "currentFailure": True,
        })

    def test_resource_urls_and_style_mutations_preserve_local_file_rewriting(self):
        resource = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapResourceRewriting.swift").read_text()
        bootstrap = resource.split('#"""', 1)[1].rsplit('"""#', 1)[0]
        script = r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
let observe;
class Element {
  constructor() { this.attrs = new Map(); this.writes = 0; }
  setAttribute(name, value) { this.attrs.set(name, String(value)); this.writes++; }
  getAttribute(name) { return this.attrs.get(name) ?? null; }
}
class CSSStyleDeclaration {
  setProperty(name, value, priority) { this.last = [name, value, priority]; }
}
const context = {URL, Element, CSSStyleDeclaration,
  MutationObserver: class { constructor(callback) { observe = callback; } observe() {} },
  document: {querySelectorAll: () => [], addEventListener() {}}, setTimeout() {}};
context.window = context;
vm.runInNewContext(PRODUCTION, context);
const element = new Element(), css = new CSSStyleDeclaration();
const raw = 'FiLe:///tmp/蓝%20Sky.jpg', local = 'mwx-local://wallpaper/__absolute__/tmp/%E8%93%9D%20Sky.jpg';
for (const [value, expected] of [[raw, local], ['images/蓝.jpg', 'images/蓝.jpg'],
  ['https://example.invalid/蓝', 'https://example.invalid/蓝'], [local, local],
  ['/tmp/蓝 Sky.jpg', local], ['file:///tmp/%ZZ', 'file:///tmp/%ZZ']]) {
  element.setAttribute('href', '  ' + value + '  ');
  assert.equal(element.getAttribute('href'), expected);
}
const style = 'color:#0ab; background:URL("' + raw + '"), url(cover.jpg);';
const rewritten = 'color:#0ab; background:url("' + local + '"), url(cover.jpg);';
for (const [value, expected] of [[style, rewritten], [raw, local], ['0.5', '0.5'], ['', ''],
  ['url(images/蓝.jpg)', 'url(images/蓝.jpg)'], ['url(other:///a)', 'url(other:///a)']]) {
  css.setProperty('background', value, 'important');
  assert.deepEqual(css.last, ['background', expected, 'important']);
  element.setAttribute('style', value);
  assert.equal(element.getAttribute('style'), expected);
  element.attrs.set('style', value);
  const writes = element.writes;
  observe([{target: element}, {target: element}]);
  assert.equal(element.getAttribute('style'), expected);
  assert.equal(element.writes - writes, value === expected ? 0 : 1);
}
'''.replace("PRODUCTION", json.dumps(bootstrap))
        run = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_native_registration_retirement_multidisplay_and_old_callbacks(self):
        types = (HOST / "WebWallpaperHostTypes.swift").read_text()
        endpoints = (HOST / "WebWallpaperFrameEndpointRegistry.swift").read_text()
        registry = source_block(endpoints, "final class WebWallpaperFrameEndpointRegistry")
        payload = source_block(endpoints, "final class WebWallpaperSpectrumPush")
        delivery = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        lifecycle = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+Lifecycle.swift").read_text()
        navigation = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+NavigationDelegate.swift").read_text()
        methods = "\n".join(method(delivery, marker) for marker in [
            "func sequencedPushScript(", "func pushAudioSpectrum(", "func clearAudioSpectrum(",
            "func screenForGeneralProperties(", "func generalPropertiesPushBody(for webView:",
            "func generalPropertiesPushBody(for screen:",
            "func compatibilityStateScript(", "func directoryReplayScript(", "func applyCompatibilitySnapshot(", "func deliverStatePush(",
            "private func deliverAudioSpectrum(", "private func renewFrameEndpointLeases(",
        ]).replace("private func renewFrameEndpointLeases", "func renewFrameEndpointLeases")
        runtime = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text()
        methods += "\n" + method(runtime, "func applyCompatibilityState(")
        methods += "\n" + method(runtime, "func applyProperties(")
        methods += "\n" + method(runtime, "func applyVolume(")
        directory = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+DirectorySync.swift").read_text()
        methods += "\n" + "\n".join(method(directory, marker) for marker in (
            "func currentResourceProperties(", "func computeFetchAllDirectorySyncResult(",
            "func applyFetchAllDirectorySyncResult(", "func directorySyncStatus("))
        watchers = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+DirectoryWatchers.swift").read_text()
        methods += "\n" + method(watchers, "func pushDirectoryState(")
        support_source = (HOST.parent / "Support/WebWallpaperHostSupport.swift").read_text()
        # Count encoding calls at the bridge without replacing its implementation.
        support = support_source.replace("enum WebWallpaperHostSupport {",
            "enum WebWallpaperHostSupport {\n    @MainActor static var arrayFormattingCount = 0\n    @MainActor static var propertyFormattingCount = 0", 1)
        support = support.replace("    static func javaScriptArrayLiteral(from strings: [String]) -> String {",
            "    @MainActor static func javaScriptArrayLiteral(from strings: [String]) -> String {\n        arrayFormattingCount += 1", 1)
        quoted = r'        "\"\(javaScriptEscaped(raw))\""'
        self.assertEqual(support.count(quoted), 1)
        support = support.replace("    static func javaScriptQuotedString", "    @MainActor static func javaScriptQuotedString", 1
        ).replace(quoted, "        propertyFormattingCount += 1\n        return " + quoted.lstrip(), 1)
        goodbye = lifecycle.split('            case "goodbye":', 1)[1].split('            case "hello", nil:', 1)[0]
        methods += '\nfunc goodbye(_ body: [String: Any], nonce: String, webView: WKWebView) {\n' + goodbye + '\n}\n'
        methods += method(navigation, "func webView(_ webView: WKWebView, didStartProvisionalNavigation")
        methods += "\n" + method(lifecycle, "func handleFrameEndpointHello(")
        base = DELIVERY_HARNESS.split("@main struct SpectrumDeliveryChecks", 1)[0]
        base = base.replace("    func refreshAudioSpectrumDemand() {}\n", "")
        base = base.replace("    let id: Int\n", "    let id: Int\n    var isMainFrame = false\n")
        directory_types = "\n".join(source_block(types, marker) for marker in [
            "class DirectorySnapshot", "struct FetchAllDirectoryProperty", "struct FetchAllDirectoryNotification",
            "struct FetchAllDirectoryAccessNotification", "struct FetchAllDirectorySyncResult", "struct DirectorySyncStatus"])
        # The real code can encode on the worker. This harness's format counter
        # belongs to the controlled main actor, so keep its one initializer there.
        directory_types = directory_types.replace("nonisolated struct FetchAllDirectoryNotification",
                                                  "@MainActor struct FetchAllDirectoryNotification")
        directory_types += "\n" + source_block(directory, "struct ResourceProperties")
        state = ADAPTER_STATE.replace("// DIRECTORY TYPES", directory_types)
        base = base.replace("    let frameEndpointRegistry", state + "\n    let frameEndpointRegistry")
        scheme = (HOST.parent / "Support/WebWallpaperLocalSchemeHandler.swift").read_text()
        cancellation = "\nenum WebWallpaperLocalSchemeHandler {\n" + source_block(scheme, "class RequestCancellation") + "\n}\n"
        base = base.replace("// PRODUCTION_TYPES", NATIVE_STUBS + "\n" + source_block(types, "struct WebWallpaperResourceGrant") + cancellation + "\n@MainActor\n" + registry + "\n@MainActor\n" + payload)
        base = base.replace("// PRODUCTION_METHODS", methods)
        audio = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+AudioDemand.swift").read_text()
        audio = "\n".join(x for x in audio.splitlines() if not x.startswith("import "))
        audio = audio.replace("DedicatedWebWallpaperHostPlaceholderAdapter", "Adapter")
        audio = audio.replace("final class WebAudioDemandMessageHandler", "@MainActor final class WebAudioDemandMessageHandler")
        with tempfile.TemporaryDirectory(prefix="mwx-web-audio-demand-") as temporary:
            source, binary = Path(temporary) / "Harness.swift", Path(temporary) / "harness"
            source.write_text(base + support + audio + CHECKS)
            compiled = subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(source), "-o", str(binary)],
                                      capture_output=True, text=True, timeout=90)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            volume_payload = json.loads(next(line.removeprefix("combined-volume=") for line in result.stdout.splitlines()
                                             if line.startswith("combined-volume=")))
            for nonce in ("volume-top", "volume-child"):
                base = ("const controls=[];const window={__myWallpaperHostFrameDocumentNonce:"
                        + json.dumps(nonce) + ",__myWallpaperSetGlobalVolume:v=>controls.push(v),"
                        "__myWallpaperReceiveGeneralProperties:p=>controls.push('general')};\n")
                live, muted = next((scripts for scripts in zip(*volume_payload) if nonce in scripts[0]), (None, None))
                self.assertIsNotNone(live, nonce)
                self.assertIsNotNone(muted, nonce)
                # A single message must apply both actions in author-observed
                # order; a newer general state cannot erase this volume update.
                result_js = subprocess.run(["node", "-e", base + live + muted + "\nconsole.log(JSON.stringify(controls));"],
                                           capture_output=True, text=True, timeout=15)
                self.assertEqual(result_js.returncode, 0, result_js.stderr)
                self.assertEqual(json.loads(result_js.stdout), [0.375, "general", 0, "general"])
                stale = subprocess.run(["node", "-e", base.replace(json.dumps(nonce), "'retired'") + live
                                        + "\nconsole.log(JSON.stringify(controls));"], capture_output=True, text=True, timeout=15)
                self.assertEqual(stale.returncode, 0, stale.stderr)
                self.assertEqual(json.loads(stale.stdout), [])
            snapshots = json.loads(next(line.removeprefix("snapshots=") for line in result.stdout.splitlines()
                                        if line.startswith("snapshots=")))
            for label in ("property-push=", "property-push-second="):
                property_push = json.loads(next(line.removeprefix(label) for line in result.stdout.splitlines()
                                                if line.startswith(label)))
                projection = (
                    "const values=[];const window={__myWallpaperApplyProperties:p=>values.push(p)};\n"
                    + property_push + property_push + "\nconsole.log(JSON.stringify(values));"
                )
                projected = subprocess.run(["node", "-e", projection], capture_output=True, text=True, timeout=15)
                self.assertEqual(projected.returncode, 0, projected.stderr)
                self.assertEqual(json.loads(projected.stdout), [{"speed": {"value": 4}, "enabled": {"value": True}}])
            directory_snapshot = json.loads(next(line.removeprefix("directory-snapshot=") for line in result.stdout.splitlines()
                                                  if line.startswith("directory-snapshot=")))
            bridge = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
            projection = method(bridge, "  window.__myWallpaperNotifyDirectoryFilesChanged =") + ";\n"
            projection += method(bridge, "  window.__myWallpaperNotifyDirectoryAccessError =") + ";\n"
            script = r'''
            const events=[], hostLogger=null, window={};
            const CustomEvent=function(type,init){this.type=type;this.detail=init.detail};
            for (const name of ['__myWallpaperNotifyPluginLoaded', '__myWallpaperApplyProperties',
                                '__myWallpaperApplyGeneralProperties', '__myWallpaperSetGlobalVolume',
                                '__myWallpaperSetPlaybackRate', '__myWallpaperApplyInitialPausedState',
                                '__myWallpaperPushAudioSpectrum']) window[name]=()=>{};
            window.dispatchEvent=e=>events.push(e);
            window.wallpaperPropertyListener={userDirectoryFilesAddedOrChanged:(name,files)=>events.push({type:'files',name,files})};
            '''

            script += projection + directory_snapshot
            script += "\nconsole.log(JSON.stringify({state:window.__myWallpaperDirectoryState,events}));"
            projected = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
            self.assertEqual(projected.returncode, 0, projected.stderr)
            current = json.loads(projected.stdout)
            self.assertEqual(current["state"], {"slides": ["/a/next.jpg", "/a/photo.jpg"]})
            self.assertEqual([e for e in current["events"] if e["type"] == "files"],
                             [{"type": "files", "name": "slides", "files": ["/a/next.jpg", "/a/photo.jpg"]}])
            self.assertEqual([e["detail"] for e in current["events"] if e["type"] == "wallpaper-directory-access-error"],
                             [{"propertyName": "blocked", "errorMessage": "permission denied"}])
            frozen_delta = json.loads(next(line.removeprefix("directory-delta=") for line in result.stdout.splitlines()
                                            if line.startswith("directory-delta=")))
            self.assertEqual(len(frozen_delta), 2)
            for pushes in frozen_delta:
                calls = ("const calls=[]; const window={__myWallpaperNotifyDirectoryFilesChanged:"
                         "(...args)=>calls.push(args),__myWallpaperNotifyDirectoryAccessError:(...args)=>calls.push(args)};")
                code = calls + "\n".join(pushes) + "\n".join(pushes) + "\nconsole.log(JSON.stringify(calls));"
                run_delta = subprocess.run(["node", "-e", code], capture_output=True, text=True, timeout=15)
                self.assertEqual(run_delta.returncode, 0, run_delta.stderr)
                self.assertEqual(json.loads(run_delta.stdout),
                    [["slides", ["/a/b.jpg", '/a/彩📷".png'], ["/a/photo.jpg"]], ["slides", "offline"], ["slides", ""]])
            main_scripts = json.loads(next(line.removeprefix("main-directory=") for line in result.stdout.splitlines()
                                           if line.startswith("main-directory=")))
            for nonce in ("late-main", "different-document"):
                # Execute the initial and replacement-token ACKs in one document. All
                # unrelated playback hooks throw to expose accidental double delivery.
                fixture = ("const events=[], hostLogger=null, window={};"
                           "const CustomEvent=function(type,init){this.type=type;this.detail=init.detail};"
                           "window.dispatchEvent=e=>events.push(e);window.__myWallpaperReceiveGeneralProperties=()=>{};"
                           "window.wallpaperPropertyListener={userDirectoryFilesAddedOrChanged:(name,files)=>events.push({type:'files',name,files})};"
                           "window.__myWallpaperHostFrameDocumentNonce=" + json.dumps(nonce) + ";")
                run_main = fixture + projection + "\n".join("try {" + ack + "} catch(e) { if(e.message!=='stale-frame-hello') throw e; }"
                                                           for ack in main_scripts)
                if nonce == "late-main":
                    ceiling = int(next(line.split("=")[1] for line in result.stdout.splitlines()
                                       if line.startswith("retired-page-ceiling=")))
                    before = "\nwindow.__mwxHostPushSequence=" + str(ceiling) + ";window.__myWallpaperHostFrameEndpointAck=false;window.__myWallpaperHostFrameEndpointToken=null;\n"
                    run_main = fixture + projection + main_scripts[0] + main_scripts[1] + before + main_scripts[2]
                    run_main += "\nif(window.__mwxHostPushSequence<=" + str(ceiling) + ") throw Error('restored page discarded its current ACK state');"
                    for key in ("new-control=", "old-control="):
                        run_main += "\n" + json.loads(next(v.removeprefix(key) for v in result.stdout.splitlines() if v.startswith(key)))
                    run_main += "\nif(window.control!=='current') throw Error('delayed retired control replaced current value');"
                run_main += "\nconsole.log(JSON.stringify({state:window.__myWallpaperDirectoryState,events}));"
                main = subprocess.run(["node", "-e", run_main], capture_output=True, text=True, timeout=15)
                self.assertEqual(main.returncode, 0, main.stderr)
                self.assertEqual(json.loads(main.stdout), current if nonce == "late-main" else {"events": []},
                                 "late main document receives exactly one directory snapshot and scoped error; stale document none")
            added = json.loads(next(line.removeprefix("added-display-directory=") for line in result.stdout.splitlines()
                                    if line.startswith("added-display-directory=")))
            for nonce, scripts in [("added-main", added[:1]), ("added-child", added[1:])]:
                page = script.split(projection, 1)[0] + projection
                page += "window.__myWallpaperReceiveGeneralProperties=()=>{};window.__myWallpaperHostFrameDocumentNonce=" + json.dumps(nonce) + ";\n"
                page += "\n".join(scripts) + "\nconsole.log(JSON.stringify(events));"
                projected = subprocess.run(["node", "-e", page], capture_output=True, text=True, timeout=15)
                self.assertEqual(projected.returncode, 0, projected.stderr)
                self.assertEqual(json.loads(projected.stdout), [{"type": "wallpaper-directory-access-error",
                    "detail": {"propertyName": "photos", "errorMessage": "directory_path_empty"}}])
            recovered = json.loads(next(line.removeprefix("restored-display-directory=") for line in result.stdout.splitlines()
                                        if line.startswith("restored-display-directory=")))
            for index, pushes in enumerate(recovered):
                calls = ("const calls=[];const window={__myWallpaperNotifyDirectoryFilesChanged:"
                         "(name,files,removed)=>calls.push([name,files.map(p=>p.split('/').pop()),removed]),"
                         "__myWallpaperNotifyDirectoryAccessError:(...args)=>calls.push(args)};")
                code = calls + "\n".join(pushes) + "\nconsole.log(JSON.stringify(calls));"
                projected = subprocess.run(["node", "-e", code], capture_output=True, text=True, timeout=15)
                self.assertEqual(projected.returncode, 0, projected.stderr)
                expected = [["photos", ["restored.png"], []], ["photos", ""]]
                if index == 0:
                    expected.insert(0, ["photos", "directory_path_empty"])
                self.assertEqual(json.loads(projected.stdout), expected,
                                 "real directory recovery sends files before clear once per already admitted document")
            not_ready_snapshots = json.loads(next(line.removeprefix("directory-not-ready=") for line in result.stdout.splitlines()
                                                 if line.startswith("directory-not-ready=")))
            for pending_snapshot in not_ready_snapshots:
                fixture = "const directoryCalls=[]; const window={};\n"
                fixture += "for(const name of ['__myWallpaperNotifyPluginLoaded','__myWallpaperApplyProperties','__myWallpaperApplyGeneralProperties','__myWallpaperSetGlobalVolume','__myWallpaperSetPlaybackRate','__myWallpaperApplyInitialPausedState','__myWallpaperPushAudioSpectrum']) window[name]=()=>{};\n"
                fixture += "window.__myWallpaperNotifyDirectoryFilesChanged=(...args)=>directoryCalls.push(args);\n"
                fixture += pending_snapshot + "\nconsole.log(JSON.stringify(directoryCalls));"
                pending = subprocess.run(["node", "-e", fixture], capture_output=True, text=True, timeout=15)
                self.assertEqual(pending.returncode, 0, pending.stderr)
                self.assertEqual(json.loads(pending.stdout), [], "new paths and revoked grants must not replay an old directory")
            live_levels = [value / 1000 for value in range(128)]
            for index, snapshot in enumerate(snapshots):
                # Execute every native-generated script in a fresh page so the
                # actual visible levels, rather than its source shape, decide.
                script = "const window=new Proxy({levels:null},{get:(o,k)=>k in o?o[k]:(()=>{}),set:(o,k,v)=>(o[k]=v,true)}); window.__myWallpaperPushAudioSpectrum=x=>{window.levels=x};\n"
                script += snapshot + "\nconsole.log(JSON.stringify(window.levels));"
                page = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
                self.assertEqual(page.returncode, 0, page.stderr)
                self.assertEqual(json.loads(page.stdout), live_levels if index == 3 else [0] * 128,
                                 f"snapshot case {index}")

    def test_js_pre_ack_registration_and_document_reack(self):
        foundation = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        registration = foundation.split("  window.__myWallpaperReportAudioDemand =", 1)[1]
        registration = "window.__myWallpaperReportAudioDemand =" + registration.split("  window.wallpaperRegisterVolumeListener", 1)[0]
        lifecycle = method((HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+Lifecycle.swift").read_text(), "func handleFrameEndpointHello(")
        ack = lifecycle.split('webView.evaluateJavaScript(', 1)[1].split('"""', 2)[1]
        def ack_for(nonce, token):
            return (ack.replace(r"\(nonceLiteral)", json.dumps(nonce))
                    .replace(r"\(tokenLiteral)", json.dumps(token)).replace(r"\(generalProperties)", ""))
        script = "const audioListeners=[]; const reports=[]; const hostLogger=null; const window={webkit:{messageHandlers:{wallpaperHostAudioDemand:{postMessage:x=>reports.push(x)}}}};\n"
        script += registration
        script += "\nwindow.__myWallpaperHostFrameDocumentNonce='document-a'; window.wallpaperRegisterAudioListener(()=>{}); if(reports.length) throw Error('pre-ACK must wait');\n"
        script += ack_for("document-a", "token-a")
        script += "\nif(reports.length!==1 || !reports[0].active || reports[0].token!=='token-a' || reports[0].nonce!=='document-a') throw Error('ACK must replay early registration');\n"
        script += "window.__myWallpaperHostFrameEndpointToken=null;\n" + ack_for("document-a", "token-b")
        script += "\nif(reports.length!==2 || reports[1].token!=='token-b' || !reports[1].active) throw Error('BFCache/reack must bind current token');\n"
        script += "window.__myWallpaperHostFrameDocumentNonce='document-new'; try {\n" + ack_for("document-a", "old-token") + "\n} catch(_){} if(reports.length!==2) throw Error('old document ACK must not report demand');\n"
        script += "audioListeners.length=0; window.__myWallpaperHostFrameEndpointToken=null;\n" + ack_for("document-new", "token-new")
        script += "\nif(reports.length!==3 || reports[2].active) throw Error('passive ACK must not acquire capture'); window.wallpaperRegisterAudioListener(()=>{}); if(reports.length!==4 || !reports[3].active || reports[3].token!=='token-new') throw Error('late registration must use current ACK');\n"
        delivery = method((HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text(), "func sequencedPushScript(")
        sequenced = delivery.split('"""', 2)[1]
        def push(body, sequence):
            return (sequenced.replace(r"\(documentCheck)", "")
                    .replace(r"\(sequence)", str(sequence)).replace(r"\(body)", body))
        script += "window.__myWallpaperPushAudioSpectrum=x=>{window.lastLevels=x};\n"
        script += push("window.__myWallpaperPushAudioSpectrum(new Array(128).fill(0));", 2)
        script += push("window.__myWallpaperPushAudioSpectrum([0.8]);", 1)
        script += "\nif(window.lastLevels.length!==128 || window.lastLevels.some(x=>x!==0)) throw Error('old evaluation must not override withdrawal silence');\n"
        result = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_media_control_deduplicates_objects_and_preserves_author_setters(self):
        bridge = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
        discovery = source_block((HOST / "DedicatedWebWallpaperHostCompatibilityScript+MediaDiscovery.swift").read_text(),
                                 "const wallpaperMediaNodes = () =>")
        foundation = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        volume_helpers = foundation[foundation.index("  const wallpaperHostVolume ="):foundation.index("  const nativeAudioConnect =")]
        production = volume_helpers + discovery + ";\n" + source_block(foundation, "window.wallpaperRegisterAudioStream = function(audio)")
        for marker in ["window.__myWallpaperSetGlobalVolume = function(value)",
                       "window.__myWallpaperSetPlaybackRate = function("]:
            production += ";\n" + source_block(bridge, marker)
        script = r"""
const vm = require('node:vm'), assert = require('node:assert/strict');
function media(name, throwingGetter = false) {
  const state = { name, volume: 1, rate: 1, volumeWrites: 0, rateWrites: 0, reads: 0 };
  const node = {
    get volume() { state.reads++; if (throwingGetter) throw Error('author volume getter'); return state.volume; },
    set volume(value) { state.volume = value; state.volumeWrites++; },
    get playbackRate() { state.reads++; if (throwingGetter) throw Error('author rate getter'); return state.rate; },
    set playbackRate(value) { state.rate = value; state.rateWrites++; }
  };
  return { node, state };
}
function root(nodes, elements = []) {
  return { querySelectorAll(selector) {
    if (selector === 'audio,video') return nodes;
    assert.equal(selector, '*'); return elements;
  } };
}
function page(document) {
  const events = [], volumeCalls = [];
  const context = { document, audioStreams: new Set(), audioContextInstances: [], volumeListeners: [value => volumeCalls.push(value)],
    CustomEvent: class { constructor(type, options) { this.type = type; this.detail = options.detail; } },
    dispatchEvent(event) { events.push(event); } };
  context.window = context; vm.createContext(context); vm.runInContext(PRODUCTION, context);
  return { context, events, volumeCalls,
    register: node => context.wallpaperRegisterAudioStream(node),
    volume: value => context.__myWallpaperSetGlobalVolume(value),
    rate: value => context.__myWallpaperSetPlaybackRate(value) };
}
const shared = media('DOM-and-stream'), shadow = media('shadow'), child = media('iframe');
const detached = media('registered-only'), accessor = media('author-accessor', true);
const childNodes = [child.node], mainNodes = [shared.node];
const childRoot = root(childNodes);
const mainRoot = root(mainNodes, [
  { shadowRoot: root([shadow.node]) }, { tagName: 'IFRAME', contentDocument: childRoot }
]);
const main = page(mainRoot), frame = page(childRoot);
for (let i = 0; i < 4; i++) main.register(shared.node);
main.register(detached.node); main.register(detached.node);
main.register(accessor.node); main.register(accessor.node);
main.volume(0.25); main.rate(1.5);
for (const target of [shared, shadow, child, detached, accessor]) {
  assert.equal(target.state.volume, 0.25, target.state.name);
  assert.equal(target.state.rate, 1.5, target.state.name);
  assert.equal(target.state.volumeWrites, 1, 'one object is written once per volume invocation: ' + target.state.name);
  assert.equal(target.state.rateWrites, 1, 'one object is written once per rate invocation: ' + target.state.name);
}
assert.equal(accessor.state.reads, 0, 'author writeable properties do not gain a getter prerequisite');
for (let n = 0; n < 32768; n++) main.register(detached.node);
assert.equal(main.context.audioStreams.size ?? main.context.audioStreams.length, 3,
             'repeat registration keeps only unique objects, not one slot per author call');

assert.deepEqual(main.volumeCalls, [0.25]);
assert.deepEqual(main.events.map(event => [event.type, event.detail]), [
  ['wallpaper-volume-changed', 0.25], ['wallpaper-playback-rate-changed', 1.5]
]);

// The parent retains coverage of a same-origin child before that child's
// endpoint update; the child also keeps its own notifications/control call.
frame.volume(0.25); frame.rate(1.5);
assert.equal(child.state.volumeWrites, 2); assert.equal(child.state.rateWrites, 2);
assert.deepEqual(frame.volumeCalls, [0.25]);
assert.deepEqual(frame.events.map(event => event.type), ['wallpaper-volume-changed', 'wallpaper-playback-rate-changed']);

// Author edits and new/detached/iframe media are rediscovered on every control
// event. No last-host-value early return may bypass them.
child.node.playbackRate = 0.75;
shared.node.volume = 0.9;
const late = media('new-DOM'), lateChild = media('new-iframe'), lateRegistered = media('new-stream');
mainNodes.push(late.node); childNodes.push(lateChild.node);
main.register(lateRegistered.node); main.register(lateRegistered.node);
main.volume(0.25); main.rate(1.5);
for (const target of [shared, shadow, child, detached, accessor, late, lateChild, lateRegistered]) {
  assert.equal(target.state.volume, 0.25, 'current volume reaches ' + target.state.name);
  assert.equal(target.state.rate, 1.5, 'current rate reaches ' + target.state.name);
}
assert.equal(child.state.rateWrites, 4, 'author-edited rate receives the later host value');
for (const target of [late, lateChild, lateRegistered]) {
  assert.equal(target.state.volumeWrites, 1); assert.equal(target.state.rateWrites, 1);
}
assert.equal(accessor.state.reads, 0);
main.volume(0.25); main.rate(1.5);
assert.deepEqual(main.volumeCalls, [0.25, 0.25, 0.25], 'same-value control calls retain author listeners');
assert.equal(main.events.filter(event => event.type === 'wallpaper-volume-changed').length, 3);
assert.equal(main.events.filter(event => event.type === 'wallpaper-playback-rate-changed').length, 3);
assert.equal(shared.state.rateWrites, 3, 'local deduplication does not alter subsequent control events');
assert.equal(detached.state.rateWrites, 3);
console.log('web-media-control-object-deduplication-pass');
""".replace("PRODUCTION", json.dumps(production))
        result = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("web-media-control-object-deduplication-pass", result.stdout)


def property_replay_behavior_script(properties: str, scheduling: str, debug: bool,
                                    listener_registration: str) -> str:
    """Exercise actual Swift-composed replay JS in Debug and Release.

    The Release isolation gate supplies product strings. Keep the scheduling and
    late-registration fixture here without interpreting Swift interpolation.
    """
    return r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
function page(listener, registration = "let wallpaperPropertyListenerRevision = 0;") {
  let nextID = 0, rafCount = 0;
  const timers = new Map(), frames = [], events = [], logs = [];
  const context = { hostLogger: DEBUG ? { post(type, message) { logs.push({type, message}); } } : undefined,
    document: { readyState: 'complete' },
    setTimeout(fn, delay) { const id = ++nextID; timers.set(id, { fn, delay }); return id; },
    clearTimeout(id) { timers.delete(id); },
    requestAnimationFrame(fn) { rafCount++; frames.push(fn); return ++nextID; },
    dispatchEvent(event) { events.push(event); },
    CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init.detail; } },
    Event: class { constructor(type) { this.type = type; } },
    wallpaperPropertyListener: listener,
    __myWallpaperNormalizePropertyBag: value => value
  };
  context.window = context;
  vm.createContext(context);
  vm.runInContext(registration + "\n" + PRODUCTION, context);
  const runTimer = delay => {
    const entry = Array.from(timers).find(([id, timer]) => timer.delay === delay);
    assert.ok(entry, 'expected timer delay=' + delay);
    timers.delete(entry[0]); entry[1].fn();
  };
  const settled = () => {
    while (frames.length) frames.shift()(0);
    runTimer(0);
  };
  return { context, logs, events, timers, frames, runTimer, settled, rafCount: () => rafCount };
}
const delivered = [];
const main = page({ applyUserProperties: value => delivered.push(value.speed.value) });
main.context.__myWallpaperApplyProperties({ speed: { value: 1 } });
main.runTimer(0);
assert.equal(main.frames.length, 1);
for (let value = 2; value <= 20; value++) {
  main.context.__myWallpaperApplyProperties({ speed: { value } });
}
assert.equal(main.frames.length, 1, 'updates while frames settle share the existing timer owner');
assert.equal(main.timers.size, 1, 'only the one existing settled-frame fallback remains');
main.settled();
assert.deepEqual(delivered, [20], 'one complete callback consumes the current property bag');
assert.equal(main.context.__myWallpaperPropertyReplayState.pending, null);
assert.equal(main.timers.size, 0);

for (const whileSettling of [false, true]) {
  const scale = [], slider = page({ applyUserProperties: bag => scale.push(bag.renderScale.value) });
  const apply = value => slider.context.__myWallpaperApplyProperties({ renderScale: { value } });
  apply(1);
  slider.runTimer(0); slider.settled();
  apply(0.5);
  if (whileSettling) slider.runTimer(0);
  apply(1);
  if (!whileSettling && slider.timers.size) slider.runTimer(0);
  if (slider.frames.length) slider.settled();
  assert.deepEqual(scale, [1], 'returning to the live scale supersedes the pending preview');
  assert.equal(slider.timers.size, 0);
  apply(0.5);
  slider.runTimer(0); slider.settled();
  assert.deepEqual(scale, [1, 0.5], 'a subsequent independently selected scale still reaches the author');
}
const edits = [];
function receive(properties) {
  const original = JSON.parse(JSON.stringify(properties));
  edits.push([this.mode, original]);
  if (properties.rendering) properties.rendering.value.width = 0;
}
const editor = page({ mode: 'first', applyUserProperties: receive });
function edit(snapshot) {
  editor.context.__myWallpaperApplyProperties(snapshot);
}
const rendering = { value: {width: 900, height: 580}, text: 'Resolution' };
const initial = { rendering, color: { value: 'blue' }, enabled: { value: false } };
edit(initial);
editor.runTimer(0); editor.settled();
assert.equal(rendering.value.width, 900, 'author callbacks must not mutate the native property mirror');
edit({ ...initial, color: { value: 'green' } });
edit({ ...initial, color: { value: 'green' }, enabled: { value: true } });
editor.runTimer(0); editor.settled();
assert.deepEqual(edits.map(x => Object.keys(x[1])), [['rendering', 'color', 'enabled'], ['color', 'enabled']]);
assert.deepEqual(JSON.parse(JSON.stringify(editor.events.at(-1).detail.rendering)), rendering,
  'the legacy applied event retains the complete author snapshot');
edit({ rendering: { text: 'Quality', value: {height: 580, width: 900} },
       enabled: { value: true }, color: { value: 'green' } });
editor.runTimer(0); editor.settled();
assert.deepEqual(Object.keys(edits.at(-1)[1]), ['rendering'], 'metadata changes are delivered');
const same = { rendering: { value: {width: 900, height: 580}, text: 'Quality' },
               color: { value: 'green' }, enabled: { value: true } };
edit(same);
assert.equal(editor.timers.size, 0, 'reordering metadata and property keys does not enqueue another callback');
editor.context.wallpaperPropertyListener = { mode: 'second', applyUserProperties: receive };
edit(same);
editor.runTimer(0); editor.settled();
assert.equal(edits.at(-1)[0], 'second');
assert.deepEqual(Object.keys(edits.at(-1)[1]), ['rendering', 'color', 'enabled'],
  'a new listener object sharing the previous function consumes the complete latest snapshot');


const retained = [], large = page({ applyUserProperties: value => retained.push(Object.keys(value)) });
const unchanged = Object.fromEntries(Array.from({length: 45}, (_, i) =>
  ['option' + i, {value: i, text: 'original'}]));
function changeLarge(last) { large.context.__myWallpaperApplyProperties({ ...unchanged, value: { value: last } }); }
changeLarge(1); large.runTimer(0); large.settled();
vm.runInContext('globalThis.decodeCount = 0; const originalParse = JSON.parse; ' +
  'JSON.parse = value => { decodeCount++; return originalParse(value); };', large.context);
changeLarge(2); large.runTimer(0); large.settled();
assert.deepEqual(retained.map(keys => keys.length), [46, 1]);
assert.equal(retained[1][0], 'value');
assert.equal(large.context.decodeCount, 1, 'only changed values are decoded after signature comparison');
assert.equal(Object.keys(large.events.at(-1).detail).length, 46, 'the event still sees the complete property bag');

const names = ['\u{10000}', '\uE000'], reads = [], metadata = {};
for (const key of names.slice().reverse()) {
  Object.defineProperty(metadata, key, { enumerable: true, get() { reads.push(key); return key; } });
}
editor.context.__myWallpaperStablePropertySignature([metadata]);
assert.deepEqual(reads, names, 'two keys retain UTF-16 sort order before reading values');

const choices = [], menu = page({ applyUserProperties: bag => choices.push(Object.keys(bag)) });
function update(options) {
  menu.context.__myWallpaperApplyProperties({ enabled: { value: true }, mode: { value: 1, options } });
}
update([{ value: 1, label: '蓝' }]);
menu.runTimer(0); menu.settled();
update([{ label: '蓝', value: 1 }]);
assert.equal(menu.timers.size, 0, 'reordered choice keys retain the same signature');
update([{ label: '青', value: 1 }]);
menu.runTimer(0); menu.settled();
assert.deepEqual(choices, [['enabled', 'mode'], ['mode']], 'a later key changing only metadata is still delivered');

const alreadyConsumed = [];
const empty = page({ applyUserProperties: value => alreadyConsumed.push(value.speed.value) });
empty.context.__myWallpaperApplyProperties({ speed: { value: 7 } });
empty.context.__myWallpaperDrainPendingProperties();
assert.deepEqual(alreadyConsumed, [7]);
empty.runTimer(0);
assert.equal(empty.rafCount(), 0, 'an emptied pending queue creates no RAF or fallback chain');
assert.equal(empty.timers.size, 0);

const alias = {}, late = [], waiting = page(alias);
waiting.context.__myWallpaperApplyProperties({ renamedSetting: { value: 'current' } });
waiting.runTimer(0); waiting.settled();
for (let attempt = 0; attempt < 3; attempt++) {
  waiting.runTimer(80); waiting.settled();
}
assert.equal(waiting.context.__myWallpaperPropertyReplayState.pending.signatures.size > 0, true);
Object.defineProperty(alias, 'applyUserProperties', {
  configurable: true, value: value => late.push(value.renamedSetting.value)
});
waiting.runTimer(80); waiting.settled();
assert.deepEqual(late, ['current'], 'late defineProperty on a captured alias remains supported');
assert.equal(waiting.timers.size, 0);
assert.equal(waiting.context.__myWallpaperPropertyReplayState.pending, null);

const stalledCalls = [], stalled = page({ applyUserProperties: value => stalledCalls.push(value.mode.value) });
stalled.context.__myWallpaperApplyProperties({ mode: { value: 'fallback' } });
stalled.runTimer(0); stalled.runTimer(250);
assert.deepEqual(stalledCalls, ['fallback'], 'stalled author RAF retains the existing fallback');

const isolatedCalls = [];
let brokenCalls = 0;
const isolated = page({ applyUserProperties(value) {
  if (Object.keys(value).length !== 1) throw new Error('Cannot read properties of undefined');
  const [key, property] = Object.entries(value)[0];
  if (key === 'broken') { brokenCalls++; throw new Error('author isolated failure'); }
  if (key === 'tint' && !Array.isArray(property.value)) throw new Error('push is not a function');
  isolatedCalls.push([key, property.value]);
} });
isolated.context.__myWallpaperApplyProperties({
  speed: { value: 0.75 }, broken: { value: true }, tint: { type: 'color', value: '0.1 0.2 0.3' }
});
isolated.runTimer(0); isolated.settled();
for (const delay of [80, 140, 220, 340, 520, 780, 1100, 1400, 1800, 2200, 2600, 3000]) {
  isolated.runTimer(delay); isolated.settled();
}
assert.deepEqual(JSON.parse(JSON.stringify(isolatedCalls)), [['speed', 0.75], ['tint', [0.1, 0.2, 0.3]]],
  'exhausted initialization retries still isolate properties and preserve color-array compatibility');
assert.equal(isolated.context.__myWallpaperPropertyReplayState.pending, null);
assert.equal(isolated.timers.size, 0);
assert.equal(isolated.events.filter(event => event.type === 'wallpaper-properties-applied').length, 1);
assert.equal(isolated.logs.filter(log => log.type === 'properties.skipped').length, DEBUG ? 1 : 0);
assert.equal(isolated.logs.some(log => log.type === 'properties.applied.partial' && log.message === 'applied=2 skipped=1'), DEBUG);
assert.equal(Object.hasOwn(isolated.context.__myWallpaperPropertyReplayState, 'reportedSkips'), DEBUG,
  'Release has no diagnostic history even after a real isolated callback failure');
vm.runInContext('myWallpaperApplyPropertiesIndividually({broken:{value:true}}, window.wallpaperPropertyListener,' +
  'window.wallpaperPropertyListener.applyUserProperties, window.__myWallpaperPropertyReplayState.applied.signatures, () => true);' +
  'myWallpaperApplyPropertiesIndividually({broken:{value:true}}, window.wallpaperPropertyListener,' +
  'window.wallpaperPropertyListener.applyUserProperties, window.__myWallpaperPropertyReplayState.applied.signatures, () => true);', isolated.context);
assert.equal(brokenCalls, 3, 'diagnostic deduplication cannot gate author callbacks');
assert.equal(isolated.logs.filter(log => log.type === 'properties.skipped').length, DEBUG ? 1 : 0);

const colorCalls = [];
const color = page({ applyUserProperties(value) {
  colorCalls.push(value.tint.value);
  if (!Array.isArray(value.tint.value)) throw new Error('push is not a function');
} });
color.context.__myWallpaperApplyProperties({ tint: { type: 'color', value: '0.2 0.4 0.6' } });
color.runTimer(0); color.settled();
assert.deepEqual(JSON.parse(JSON.stringify(colorCalls)), ['0.2 0.4 0.6', [0.2, 0.4, 0.6]]);
assert.equal(color.timers.size, 0, 'color compatibility does not start initialization retries');
assert.equal(color.events.filter(event => event.type === 'wallpaper-properties-applied').length, 1);

let sideEffects = 0, asynchronousCalls = 0;
const asynchronous = page({ applyUserProperties() {
  asynchronousCalls++;
  asynchronous.context.setTimeout(() => { sideEffects++; }, 17);
  throw new Error('Cannot read properties of undefined');
} });
asynchronous.context.__myWallpaperApplyProperties({ delayed: { value: true } });
asynchronous.runTimer(0); asynchronous.settled(); asynchronous.runTimer(17);
assert.equal(sideEffects, 1);
assert.equal(asynchronousCalls, 1, 'initialization failure after scheduling work cannot repeat author side effects');
assert.equal(asynchronous.timers.size, 0);
assert.equal(asynchronous.context.__myWallpaperPropertyReplayState.pending, null);

let failedCalls = 0;
const failed = page({ applyUserProperties() { failedCalls++; throw new Error('author property failed'); } });
failed.context.__myWallpaperApplyProperties({ renamedMode: { value: true } });
failed.runTimer(0); failed.settled(); failed.settled();
assert.equal(failedCalls, 1, 'non-initialization failure does not loop callbacks');
assert.equal(failed.events.filter(event => event.type === 'resize').length, 1,
  'resize compatibility survives diagnostic stripping');
assert.equal(failed.timers.size, 0);
// Test the public registration setter and ordinary queued drain together.
for (const mode of ['ordinary', 'first', 'second', 'back-and-repeat', 'already-started']) {
  const calls = [];
  let armed = false, reads = 0;
  const owner = mode => function(bag) { calls.push([mode, this === A, bag.tone?.value]); };
  const B = { applyUserProperties: owner('B') };
  const old = owner('A');
  const A = { get applyUserProperties() {
    if (!armed) return old;
    reads++;
    if ((mode === 'first' && reads === 1) || (mode === 'second' && reads === 2)) {
      real.context.wallpaperRegisterPropertyListener(B);
    } else if (mode === 'back-and-repeat' && reads % 2 === 0) {
      real.context.wallpaperRegisterPropertyListener(B);
      real.context.wallpaperRegisterPropertyListener(A);
    }
    return mode === 'already-started' ? active : old;
  } };
  function active(bag) {
    old.call(this, bag);
    real.context.wallpaperRegisterPropertyListener(B);
  }
  const real = page(A, REGISTRATION);
  const update = value => real.context.__myWallpaperApplyProperties({ tone: {value} });
  const run = () => {
    for (let turn = 0; real.timers.size || real.frames.length; turn++) {
      assert.ok(turn < 12, 'property handoff cannot keep rescheduling the active listener');
      if (real.frames.length) real.settled();
      else { real.runTimer(0); real.settled(); }
    }
  };
  update('first'); run();
  calls.length = 0; real.events.length = 0;
  update('edited'); armed = true; run();
  const expected = mode === 'already-started' ? [['A',true,'edited'],['B',false,'edited']]
    : mode === 'ordinary' || mode === 'back-and-repeat' ? [['A',true,'edited']] : [['B',false,'edited']];
  assert.deepEqual(calls, expected, 'only the listener at the start of delivery receives it: ' + mode);
  assert.deepEqual(real.events.filter(event => event.type === 'wallpaper-properties-applied')
    .map(event => event.detail.tone.value), expected.map(row => row[2]));
}
// A listener that retires during an error fallback must not receive more keys or publish an old receipt.
for (const mode of ['replace-on-first-key', 'replace-and-throw', 'replace-before-color-retry', 'replace-on-color-error-read', 'replace-away-and-back', 'newer-applied-synchronously']) {
  const calls = [];
  const bag = {tone:{value:'twilight'}, tint:{type:'color',value:'0.2 0.4 0.6'}, caption:{value:'meridian'}};
  const B = {applyUserProperties(values) { calls.push(['B', Object.keys(values).join(','), this === B]); }};
  let moved = false, oldReplay = false;
  const replace = () => { if (!moved) { moved = true; real.context.wallpaperRegisterPropertyListener(B); } };
  const A = {applyUserProperties(values) {
    const keys = Object.keys(values);
    if (!keys.length) return;
    if (keys.length > 1) {
      if (oldReplay || values.tone.value === 'midnight') {
        calls.push(['A', values.tone.value, this === A]); return;
      }
      if (mode === 'replace-on-color-error-read') {
        if (Array.isArray(values.tint.value)) { calls.push(['stale color array']); return; }
        throw { get message() { replace(); return 'push is not a function'; } };
      }
      throw Error('Cannot read properties of undefined');
    }
    const key = keys[0];
    calls.push(['A', key, this === A, Array.isArray(values[key].value)]);
    if (key === 'tone' && (mode === 'replace-on-first-key' || mode === 'replace-and-throw')) {
      replace();
      if (mode === 'replace-and-throw') throw Error('old author callback threw after replacing itself');
    }
    if (key === 'tone' && mode === 'replace-away-and-back') {
      replace(); oldReplay = true; real.context.wallpaperRegisterPropertyListener(A);
    }
    if (key === 'tone' && mode === 'newer-applied-synchronously') {
      real.context.__myWallpaperApplyProperties({...bag, tone:{value:'midnight'}});
      real.context.__myWallpaperDrainPendingProperties();
    }
    if (key === 'tint' && mode === 'replace-before-color-retry' && !Array.isArray(values.tint.value)) {
      replace();
      throw Error('push is not a function');
    }
  }};
  const real = page(A, REGISTRATION);
  real.context.__myWallpaperApplyProperties(bag);
  for (let turn = 0; real.timers.size || real.frames.length; turn++) {
    assert.ok(turn < 36, 'error fallback and listener replacement settle without a new timer');
    if (real.frames.length) real.settled();
    else real.runTimer(Math.min(...Array.from(real.timers.values(), timer => timer.delay)));
  }
  const expected = mode === 'replace-on-color-error-read' ? [] : [['A', 'tone', true, false]];
  if (mode === 'replace-before-color-retry') expected.push(['A', 'tint', true, false]);
  if (mode === 'replace-away-and-back') expected.push(['A', 'twilight', true]);
  else if (mode === 'newer-applied-synchronously') expected.push(['A', 'midnight', true]);
  else expected.push(['B', 'tone,tint,caption', true]);
  assert.deepEqual(calls, expected, 'no more author callbacks belong to the retired fallback: ' + mode);
  const publications = real.events.filter(event => event.type === 'wallpaper-properties-applied');
  const accepted = mode === 'newer-applied-synchronously' ? 'midnight' : 'twilight';
  assert.deepEqual(publications.map(event => event.detail.tone.value), [accepted], mode);
  assert.equal(real.context.__myWallpaperPropertyReplayState.applied.listener,
    mode === 'replace-away-and-back' || mode === 'newer-applied-synchronously' ? A : B, mode);
}
console.log('web-pending-property-replay-pass');
'''.replace("REGISTRATION", json.dumps(listener_registration)).replace(
        "PRODUCTION", json.dumps(scheduling + ";\n" + properties)).replace("DEBUG", json.dumps(debug))
