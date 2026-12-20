import Foundation

typealias CGDirectDisplayID = UInt32

enum WallpaperEngine {
    struct WebWallpaperLaunchRequest { let id = UUID() }
}

@MainActor final class WKFrameInfo {
    let isMainFrame: Bool
    init(main: Bool = true) { isMainFrame = main }
}

enum WKContentWorld { case page }

/// Models only WebKit's ability to retain and complete the evaluation later.
@MainActor final class WKWebView {
    typealias Reply = (Result<Any?, Error>) -> Void
    var url: URL?
    var scripts: [String] = []
    var replies: [Reply] = []

    func evaluateJavaScript(_ script: String, in frame: WKFrameInfo, in world: WKContentWorld,
                            completionHandler: @escaping Reply) {
        scripts.append(script)
        replies.append(completionHandler)
    }
}

@MainActor final class Adapter {
    enum Severity { case warning, info }
    let frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest? = .init()
    var views: [WKWebView] = []
    var systemMediaSubscriptionNeedsContent: Bool? = true
    var currentSystemMediaSnapshot: SystemMediaSnapshot?
    var mediaRefreshes = 0
    var audioRefreshes = 0
    var compatibilityReplays = 0
    func screenID(for view: WKWebView) -> CGDirectDisplayID? { views.contains { $0 === view } ? 1 : nil }
    func forEachWebView(_ visit: (WKWebView) -> Void) { views.forEach(visit) }
    func recordDiagnostic(type: String, severity: Severity, message: String, screenID: CGDirectDisplayID?, url: String?) {}
    func ensureFrameEndpointLeaseRenewalTimer() {}
    func refreshSystemMediaSubscription() { mediaRefreshes += 1 }
    func refreshAudioSpectrumDemand() { audioRefreshes += 1 }
    func generalPropertiesPushBody(for view: WKWebView) -> String { "general" }
    func directoryReplayScript(for view: WKWebView) -> String { "directory" }
    func applyCompatibilitySnapshot(to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, webView: WKWebView) {
        compatibilityReplays += 1
    }

    // PRODUCTION_METHODS
}

@main enum FrameCompletionLifetimeChecks {
    enum NativeError: Error { case retired }
    final class AllocationProbe { var releases = 0 }

    @MainActor static func expect(_ condition: @autoclosure () -> Bool, _ reason: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("fixture failure: \(reason)\n".utf8))
            exit(1)
        }
    }

    @MainActor static func settle() async {
        for _ in 0..<12 { await Task.yield() }
    }

    @MainActor static func waitFor(_ check: () -> Bool) async {
        for _ in 0..<200 {
            if check() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    static func snapshot(_ revision: UInt64, art: String, allocation: AllocationProbe? = nil) -> SystemMediaSnapshot {
        var media = SystemMediaSnapshotStore.Snapshot.empty
        if let allocation {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 8)
            media.current = Data(bytesNoCopy: buffer, count: 64 * 1024, deallocator: .custom { pointer, _ in
                pointer.deallocate()
                allocation.releases += 1
            })
        }
        return .init(enabled: true, epoch: 9, revision: revision, sourceID: "player",
                     sessionID: "track", sessionGeneration: 2, media: media, webThumbnail: art)
    }

    @MainActor static func bind(_ nonce: String, _ host: Adapter, _ view: WKWebView)
        -> WebWallpaperFrameEndpointRegistry.Endpoint {
        let endpoint = host.frameEndpointRegistry.register(documentNonce: nonce, frameInfo: WKFrameInfo(), in: view)!
        endpoint.mediaDemandActive = true
        endpoint.mediaDemandNeedsContent = true
        return endpoint
    }

    @MainActor static func sentSnapshotLifetime() async {
        let host = Adapter(), view = WKWebView(), sentBytes = AllocationProbe()
        host.views = [view]
        let endpoint = bind("ready", host, view)
        host.receiveSystemMediaSnapshot(snapshot(1, art: "sent-art", allocation: sentBytes))
        expect(sentBytes.releases == 0 && view.replies.count == 1 && endpoint.isMediaDeliveryInFlight,
               "the current publication is still owned and in flight")
        host.receiveSystemMediaSnapshot(snapshot(2, art: "unchanged-art"))
        host.receiveSystemMediaSnapshot(snapshot(3, art: "unchanged-art"))
        expect(endpoint.pendingMediaSnapshot?.revision == 3 && view.replies.count == 1,
               "a busy route keeps only the newest complete pending publication")
        expect(sentBytes.releases == 1, "an encoded media reply retained the superseded raw snapshot")
        view.replies.removeFirst()(.success(true))
        await waitFor { view.replies.count == 1 }
        expect(endpoint.deliveredMediaEpoch == 9 && endpoint.deliveredMediaRevision == 1,
               "successful ACK records its original epoch and revision")
        expect(view.scripts.count == 2 && view.scripts.last!.contains("\"revision\":\"3\""),
               "the exact latest pending revision flushes once")
        expect(!view.scripts.last!.contains("\"thumbnail\":"),
               "same acknowledged artwork generation is not encoded a second time")
        view.replies.removeFirst()(.failure(NativeError.retired))
        await waitFor { !endpoint.isMediaDeliveryInFlight }
        expect(endpoint.deliveredMediaRevision == 1 && endpoint.pendingMediaSnapshot == nil,
               "a failed reply does not acknowledge an unsent revision")
        host.receiveSystemMediaSnapshot(snapshot(4, art: "unchanged-art"))
        view.replies.removeFirst()(.success(true))
        await waitFor { endpoint.deliveredMediaRevision == 4 }
        expect(endpoint.deliveredMediaRevision == 4 && !endpoint.isMediaDeliveryInFlight,
               "later live updates still finish and release the in-flight slot")
    }

    @MainActor static func retiredMediaEndpointLifetime() async {
        let host = Adapter(), pendingBytes = AllocationProbe()
        var view: WKWebView? = WKWebView()
        host.views = [view!]
        var old: WebWallpaperFrameEndpointRegistry.Endpoint? = bind("prior", host, view!)
        host.receiveSystemMediaSnapshot(snapshot(1, art: "one"))
        host.receiveSystemMediaSnapshot(snapshot(2, art: "pending", allocation: pendingBytes))
        expect(pendingBytes.releases == 0 && old!.pendingMediaSnapshot?.revision == 2,
               "the busy live endpoint legitimately owns the newest payload")
        let late = view!.replies.removeFirst()
        weak var retired = old
        weak var oldView = view
        host.frameEndpointRegistry.revokeAll(in: view!)
        host.views = []
        old = nil
        view = nil
        let replacement = WKWebView()
        host.views = [replacement]
        let current = bind("replacement", host, replacement)
        host.receiveSystemMediaSnapshot(snapshot(3, art: "current"))
        expect(retired == nil && oldView == nil && pendingBytes.releases == 1,
               "a delayed media reply retained the retired endpoint or its pending publication")
        late(.success(true))
        await settle()
        expect(current.isMediaDeliveryInFlight && current.deliveredMediaRevision == nil && replacement.scripts.count == 1,
               "late media completion does not touch the replacement route")
        replacement.replies.removeFirst()(.success(true))
        await waitFor { current.deliveredMediaRevision == 3 }
        expect(current.deliveredMediaRevision == 3, "replacement route keeps its own reply")
    }

    @MainActor static func helloLifetime() async {
        let host = Adapter()
        var view: WKWebView? = WKWebView()
        host.views = [view!]
        host.handleFrameEndpointHello(nonce: "gone", frameInfo: WKFrameInfo(), webView: view!)
        weak var old = host.frameEndpointRegistry.endpoints(in: view!).first
        weak var oldView = view
        let late = view!.replies.removeFirst()
        host.frameEndpointRegistry.revokeAll(in: view!)
        host.views = []
        view = nil
        expect(old == nil && oldView == nil, "delayed hello ACK retained a revoked route or detached view")
        let replacement = WKWebView()
        host.views = [replacement]
        host.handleFrameEndpointHello(nonce: "alive", frameInfo: WKFrameInfo(main: false), webView: replacement)
        let current = host.frameEndpointRegistry.endpoints(in: replacement).first!
        host.handleFrameEndpointHello(nonce: "alive", frameInfo: WKFrameInfo(main: false), webView: replacement)
        late(.failure(NativeError.retired))
        replacement.replies.removeFirst()(.failure(NativeError.retired))
        await settle()
        expect(host.frameEndpointRegistry.contains(current, in: replacement) && current.routingGeneration == 1
                   && host.audioRefreshes == 0 && host.mediaRefreshes == 0 && host.compatibilityReplays == 2,
               "retired and superseded hello failures leave the renewed route intact")
        replacement.replies.removeFirst()(.failure(NativeError.retired))
        await waitFor { !host.frameEndpointRegistry.contains(current, in: replacement) }
        expect(!host.frameEndpointRegistry.contains(current, in: replacement)
                   && host.audioRefreshes == 1 && host.mediaRefreshes == 1,
               "the latest failed hello still revokes and refreshes both demand channels")
        host.currentSystemMediaSnapshot = snapshot(5, art: "replayed")
        host.handleFrameEndpointHello(nonce: "new-main", frameInfo: WKFrameInfo(), webView: replacement)
        replacement.replies.removeFirst()(.success(true))
        await waitFor { replacement.replies.count == 1 }
        expect(replacement.scripts.last!.contains("\"revision\":\"5\""),
               "the live ACK still replays the current full media snapshot")
    }

    @MainActor static func exactMediaPaletteProjection() {
        var selected = snapshot(UInt64.max, art: "same-ast")
        selected.media = .init(current: nil, primaryColor: .init(0.5, 1.5, -1),
                               secondaryColor: .init(-0.0, 0, 1.0 / 255),
                               tertiaryColor: .init(1, .infinity, 0),
                               textColor: .init(.nan, 0, 1),
                               highContrastColor: .init(17.5 / 255, 34.5 / 255, 254.5 / 255),
                               generation: 3, playbackState: nil, playbackGeneration: 0)
        let noArt = Adapter.systemMediaPayload(selected, needsContent: true, includeArtwork: false)
        expect(noArt["thumbnail"] == nil, "timeline-only publications must not project the palette")
        let payload = Adapter.systemMediaPayload(selected, needsContent: true, includeArtwork: true)
        expect(payload["revision"] as? String == String(UInt64.max), "publish the exact decimal identity")
        let art = payload["thumbnail"] as? [String: String]
        expect(art == ["thumbnail": "same-ast", "primaryColor": "#80ff00",
                       "secondaryColor": "#000001", "tertiaryColor": "", "textColor": "",
                       "highContrastColor": "#1223ff"], "all five colors preserve old rounding and invalid handling")
        let cleared = Adapter.systemMediaPayload(selected, needsContent: false, includeArtwork: true)["thumbnail"]
            as? [String: String]
        expect(cleared?.count == 6 && cleared?.values.allSatisfy(\.isEmpty) == true,
               "a content-free observer receives empty artwork and colors")
    }

    @MainActor static func main() async {
        let scenario = CommandLine.arguments[1]
        switch scenario {
        case "media-sent": await sentSnapshotLifetime()
        case "media-retired": await retiredMediaEndpointLifetime()
        case "hello": await helloLifetime()
        case "palette": exactMediaPaletteProjection()
        default: fatalError("unknown completion scenario")
        }
        print("web-frame-completion-pass: \(scenario)")
    }
}
