
import AppKit
import Foundation
import WebKit

enum WallpaperEngine { struct WebWallpaperLaunchRequest { var propertiesJSON: String? } }

enum WebWallpaperHostSupport {
    static func javaScriptQuotedString(_ value: String) -> String {
        String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
    }
}

// RUNTIME_HELPERS

final class Adapter {
    var outputActivityAllowed = true
    weak var propertyFixtureView: WKWebView?
    func forEachWebView(_ action: (WKWebView) -> Void) {
        if let propertyFixtureView { action(propertyFixtureView) }
    }

    func generalPropertiesPushBody(for webView: WKWebView) -> String { "" }
    func refreshSystemMediaSubscription() {}
    func refreshAudioSpectrumDemand() {}
    /// D5：与产品 adapter 同名的 frame endpoint 登记桩（同表面），供提取出的
    /// deliverStatePush/applyVolume 在 harness 内编译与运行。
    var frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    // ADAPTER_METHODS
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

/// D5 frame endpoint 登记桩：与产品 WebWallpaperFrameEndpointRegistry 同表面
/// （同 nonce 续租复用、per-webView 存储、逐 endpoint 单调序号），供提取出的
/// deliverStatePush/applyVolume 在 harness 内编译与运行。
final class WebWallpaperFrameEndpointRegistry {
    final class Endpoint {
        let token: String
        let documentNonce: String
        var frameInfo: WKFrameInfo
        private(set) var pushSequence: Int64 = 0

        init(token: String, documentNonce: String, frameInfo: WKFrameInfo) {
            self.token = token
            self.documentNonce = documentNonce
            self.frameInfo = frameInfo
        }

        func isLeaseValid(now: TimeInterval) -> Bool { true }

        func advancePushSequence() -> Int64 {
            pushSequence += 1
            return pushSequence
        }
    }

    private var endpointsByWebView: [ObjectIdentifier: [String: Endpoint]] = [:]

    func register(documentNonce: String, frameInfo: WKFrameInfo, in webView: WKWebView) -> Endpoint? {
        let key = ObjectIdentifier(webView)
        var endpoints = endpointsByWebView[key] ?? [:]
        if let existing = endpoints.first(where: { $0.value.documentNonce == documentNonce }) {
            existing.value.frameInfo = frameInfo
            return existing.value
        }
        let endpoint = Endpoint(token: UUID().uuidString, documentNonce: documentNonce, frameInfo: frameInfo)
        endpoints[endpoint.token] = endpoint
        endpointsByWebView[key] = endpoints
        return endpoint
    }

    func endpoints(in webView: WKWebView) -> [Endpoint] {
        Array(endpointsByWebView[ObjectIdentifier(webView)]?.values ?? [:].values)
    }

    func revoke(token: String, in webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        guard var endpoints = endpointsByWebView[key] else { return }
        endpoints.removeValue(forKey: token)
        endpointsByWebView[key] = endpoints
    }
}

/// D5 frame endpoint hello 桩：与宿主 Lifecycle.handleFrameEndpointHello 同形状
/// ——登记后向发送 frame 定向回写 ack（token + 可达标志），不重放快照。
final class FrameEndpointHelloStub: NSObject, WKScriptMessageHandler {
    weak var adapter: Adapter?
    weak var webView: WKWebView?
    private(set) var ackedFrameCount = 0
    /// 定向 ack 的失败记录（frame 已失效/求值异常等），供场景断言消息取证。
    private(set) var ackErrors: [String] = []
    /// ack 后按同 frame 回读标志位的结果（true=落在存活文档）。
    private(set) var ackReadbacks: [Bool] = []

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let adapter = adapter,
              let webView = webView,
              let body = message.body as? [String: Any],
              let nonce = body["nonce"] as? String,
              nonce.isEmpty == false else { return }
        guard let endpoint = adapter.frameEndpointRegistry.register(
            documentNonce: nonce,
            frameInfo: message.frameInfo,
            in: webView
        ) else { return }
        webView.evaluateJavaScript(
            "(() => { window.__myWallpaperHostFrameEndpointToken = 'pending'; })();",
            in: message.frameInfo,
            in: .page
        ) { [weak self] result in
            if case let .failure(error) = result {
                self?.ackErrors.append("pre-ack: \(error.localizedDescription)")
                return
            }
            let tokenLiteral = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.token)
            webView.evaluateJavaScript(
                "(() => { window.__myWallpaperHostFrameEndpointToken = \(tokenLiteral); window.__myWallpaperHostFrameEndpointAck = true; })();",
                in: message.frameInfo,
                in: .page
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    // 回读验证：确认 ack 落在「当前存活文档」而非已被替换的旧上下文。
                    webView.evaluateJavaScript(
                        "window.__myWallpaperHostFrameEndpointAck === true",
                        in: message.frameInfo,
                        in: .page
                    ) { [weak self] readback in
                        guard let self else { return }
                        switch readback {
                        case let .success(value):
                            self.ackedFrameCount += 1
                            self.ackReadbacks.append((value as? Bool) == true)
                        case let .failure(error):
                            self.ackErrors.append("readback: \(error.localizedDescription)")
                        }
                    }
                case let .failure(error):
                    self.ackErrors.append("ack: \(error.localizedDescription)")
                }
            }
        }
    }
}

/// 兼容脚本的宿主侧观测点：记录 wallpaperHostLog 类型序列与交互区域登记次数，
/// 用于断言多 frame 注入面（dom.ready 唯一、子 frame 登记被丢弃并出诊断）。
final class HostProbeRecorder: NSObject, WKScriptMessageHandler {
    var readyMessages = 0

    var logTypes: [String] = []
    var interactiveRegionMessageCount = 0

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if message.name == "wallpaperHostInteractiveRegions" {
            interactiveRegionMessageCount += 1
            return
        }
        if message.name == "wallpaperHostReady" { readyMessages += 1; return }
        guard message.name == "wallpaperHostLog", let body = message.body as? [String: Any] else { return }
        logTypes.append(body["type"] as? String ?? "")
    }
}

/// 跨源子 frame 的本地内容源：自定义 scheme 与顶层不同源（因此收不到宿主回包
/// 中继），但仍是正常文档、会收到 document-start 注入——用来验证不可达 frame
/// 的请求回落原生，而不是落进只会等桥超时的代理路径。
final class ProbeChildSchemeHandler: NSObject, WKURLSchemeHandler {
    private let html: String
    private(set) var pendingParserScript: WKURLSchemeTask?

    init(html: String) {
        self.html = html
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "WebCompatibilityParity", code: 3))
            return
        }
        if url.path == "/hold.js" {
            pendingParserScript = urlSchemeTask
            return
        }
        finish(urlSchemeTask, url: url, content: html, mimeType: "text/html")
    }

    func releaseParser() {
        guard let task = pendingParserScript, let url = task.request.url else { return }
        pendingParserScript = nil
        finish(task, url: url, content: "", mimeType: "text/javascript")
    }

    private func finish(_ task: WKURLSchemeTask, url: URL, content: String, mimeType: String) {
        let body = Data(content.utf8)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "\(mimeType); charset=utf-8",
                "Cache-Control": "no-store",
                "Content-Length": String(body.count)
            ]
        ) else {
            task.didFailWithError(NSError(domain: "WebCompatibilityParity", code: 3))
            return
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        if let script = pendingParserScript, script === urlSchemeTask {
            pendingParserScript = nil
        }
    }
}

@MainActor
final class PageHost {
    let view: WKWebView
    let adapter: Adapter
    let recorder = HostProbeRecorder()
    /// 方案处理器由配置持有的是弱引用不可依赖：这里显式持有，避免子 frame 加载失败。
    let crossOriginSchemeHandler: ProbeChildSchemeHandler?
    let endpointStub = FrameEndpointHelloStub()
    private let window: NSWindow
    /// 新文档代际哨兵（document-start 注入）：`loadHTMLString` 是异步导航，旧文档
    /// （about:blank）的 readyState 可能已经是 complete，只等 readyState 会在页面
    /// 脚本执行前返回，令断言把"页面脚本还没跑"误判成"页面脚本没执行"。哨兵只由
    /// 新文档的 document-start 脚本写出，因此可精确判定导航已提交。
    private let generationToken: String

    init(
        html: String,
        stubNativeFetch: Bool = false,
        networkStub: NetworkBridgeStub? = nil,
        crossOriginChildHTML: String? = nil,
        adapter: Adapter? = nil,
        diagnosticsEnabled: Bool = true,
        beforeCompatibilityScript: String? = nil,
        initialVolume: Float = 1,
        initialPlaybackRate: Float = 1,
        documentURL: URL? = nil,
        initialGeneralPropertiesJSON: String = "{}",
        awaitCurrentGeneralProperties: Bool = false,
        initiallyPaused: Bool = false,
        enableCanvasFilters: Bool = false
    ) {
        let configuration = WKWebViewConfiguration()
        if enableCanvasFilters {
            Adapter.enableCanvasFilters(configuration.preferences)
        }
        let generationToken = "mwx-parity-\(UUID().uuidString)"
        self.generationToken = generationToken
        self.adapter = adapter ?? Adapter()
        endpointStub.adapter = self.adapter
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__mwxParityGeneration = '\(generationToken)';",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(recorder, name: "wallpaperHostReady")
        if diagnosticsEnabled {
        configuration.userContentController.add(recorder, name: "wallpaperHostLog")
        }
        configuration.userContentController.add(recorder, name: "wallpaperHostInteractiveRegions")
        // D5：frame endpoint hello 通道（每个注入文档一条），与宿主消息面同名。
        configuration.userContentController.add(endpointStub, name: "wallpaperHostFrameEndpoint")
        if let networkStub = networkStub {
            configuration.userContentController.add(networkStub, name: "wallpaperHostNetworkRequest")
        }
        if let crossOriginChildHTML = crossOriginChildHTML {
            let schemeHandler = ProbeChildSchemeHandler(html: crossOriginChildHTML)
            crossOriginSchemeHandler = schemeHandler
            configuration.setURLSchemeHandler(schemeHandler, forURLScheme: "mwx-probe")
        } else {
            crossOriginSchemeHandler = nil
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__mwxNativeXHR = { Constructor: XMLHttpRequest, open: XMLHttpRequest.prototype.open, send: XMLHttpRequest.prototype.send, abort: XMLHttpRequest.prototype.abort };",
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__mwxNativeFetch = window.fetch.bind(window);",
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__mwxNativeMediaVolume = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'volume');",
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if let beforeCompatibilityScript {
            configuration.userContentController.addUserScript(WKUserScript(source: beforeCompatibilityScript,
                injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        if stubNativeFetch {
            // 生产里 fetch 代理的触发点是原生 fetch 的跨域失败；这里用同样必然
            // 失败的桩替换原生 fetch，令用例完全不发真实网络请求。
            configuration.userContentController.addUserScript(WKUserScript(
                source: "window.fetch = function() { return Promise.reject(new TypeError('Load failed')); };",
                injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: webWallpaperPlaybackScript.replacingOccurrences(of: "__MWX_INITIAL_PAUSED__", with: initiallyPaused ? "true" : "false"),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.addUserScript(WKUserScript(
            source: Adapter.webCompatibilityScript(for: nil, generalPropertiesJSON: initialGeneralPropertiesJSON,
                volume: initialVolume, playbackRate: initialPlaybackRate, paused: initiallyPaused,
                awaitCurrentGeneralProperties: awaitCurrentGeneralProperties),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: configuration)
        window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        endpointStub.webView = view
        networkStub?.webView = view
        if let documentURL { view.load(URLRequest(url: documentURL)) }
        else { view.loadHTMLString(html, baseURL: nil) }
    }

    func script(_ source: String) async throws -> Any {
        try await view.evaluateJavaScript(source) as Any
    }

    func wait(_ seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    func open() async throws {
        // 先等新文档的 document-start 哨兵（导航已提交），再等解析完成。
        try await waitUntil(
            "window.__mwxParityGeneration === '\(generationToken)'",
            label: "document-start injection"
        )
        try await waitUntil("document.readyState === 'complete'", label: "document ready")
    }

    func waitUntil(_ source: String, seconds: Double = 10, label: String) async throws {
        var last: Any?
        var lastError: String?
        for _ in 0..<Int(seconds * 10) {
            do {
                let value = try await script(source)
                if (value as? Bool) == true { return }
                last = value
            } catch {
                lastError = String(describing: error)
            }
            try await wait(0.1)
        }
        throw NSError(domain: "WebCompatibilityParity", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "waiting for \(label); last=\(String(describing: last)) error=\(lastError ?? "none")"
        ])
    }

    func close() { window.orderOut(nil) }
}

@MainActor
enum Scenarios {
    static func run(_ name: String) async throws {
        switch name {
        case "property-listener-handoff": try await livePropertyListenerHandoff()
        case "property-scheduler-forwarding": try await propertyReplayForwardsAuthorSchedulerCalls()
        case "general-properties-receipt": try await synchronousGeneralPropertiesReceipt()
        case "host-pause-receipt": try await reentrantHostPauseKeepsLatestReceipt()
        case "directory-notification-isolation": try await directoryNotificationFailureIsolation()
        case "directory-replay-isolation": try await lateDirectoryReplayFailureIsolation()
        case "empty-source": try await emptySourceLateAssignment()
        case "f01": try await shadowRootMediaTakeover()
        case "early-shadow-media": try await earlyShadowMediaTakeover()
        case "f40": try await domContentLoadedListenerIdentity()
        case "dcl-event-type": try await domListenerTypeConversion()
        case "ordinary-inline-hover": try await ordinaryInlineHoverStyles()
        case "pointer-compatibility-round": try await canceledPointerKeepsActivation()
        case "retired-pointer-target": try await retiredPointerTargetsDoNotActivate()
        case "drag-start-cancellation": try await dragStartCancellationEndsOnlyTheDrag()
        case "canvas-filters": try await canvasFilterPixels()
        case "rgb-placeholder": try await rgbPlaceholderKeepsCanvasAnimating()
        case "f29": try await dynamicMediaVolumeBackfill()
        case "dynamic-wrapper": try await dynamicWrapperScaffold()
        case "inline-document-size": try await preserveInlineDocumentSize()
        case "audio-output": try await audioOutputVolume()
        case "f19": try await networkBridgeBinaryRestore()
        case "native-abort-matrix": try await nativeAbortMatrix()
        case "native-xhr-lifecycle": try await nativeXHRLifecycle()
        case "native-xhr-abort": try await nativeXHRAbort()
        case "frames":
            try await frameInjectionBoundaries()
            try await desktopUtilitiesAtDocumentStart()
        case "release-diagnostics": try await releaseWithoutDiagnosticBridge()
        case "text-media-demand": try await textMutationMediaDemand()
        case "deferred-font-import-media": try await deferredFontImportMedia()
        case "bridge-budget": try await bridgeBudgetConservation()
        default:
            throw NSError(domain: "WebCompatibilityParity", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "unknown scenario: \(name)"
            ])
        }
        print("web-compat-parity-pass: \(name)")
    }

    static func canvasFilterPixels() async throws {
        let host = PageHost(html: "<canvas width='320' height='192'></canvas>", enableCanvasFilters: true)
        defer { host.close() }
        try await host.open()
        let passed = try await host.script("""
        (() => {
            const canvas = document.querySelector('canvas');
            const context = canvas.getContext('2d');
            const source = document.createElement('canvas');
            source.width = 320; source.height = 192;
            const paint = source.getContext('2d');
            paint.fillStyle = 'black'; paint.fillRect(0, 0, 160, 192);
            paint.fillStyle = 'white'; paint.fillRect(160, 0, 160, 192);
            const sample = x => context.getImageData(x, 96, 1, 1).data[0];

            context.save();
            context.filter = 'blur(36px) brightness(0.9) saturate(1.2)';
            context.filter = 'not-a-filter';
            context.drawImage(source, 0, 0);
            const left = sample(150);
            const right = sample(170);
            context.restore();
            context.clearRect(0, 0, 320, 192);
            context.drawImage(source, 0, 0);
            return left > 70 && right < 165 && right > left
                && context.filter === 'none' && sample(150) === 0 && sample(170) === 255;
        })()
        """) as? Bool
        expect(passed == true, "Canvas filters must change the edge pixels and restore unfiltered drawing")
    }

    static func emptySourceLateAssignment() async throws {
        let host = PageHost(html: """
        <html><body><audio id="lateMedia" muted loop><source id="lateSource"></audio>
        <video id="direct" muted playsinline src=""></video>
        <video id="child" muted playsinline><source src=""></video>
        <script>
        const direct = document.getElementById('direct'), child = document.getElementById('child');
        const canvas = document.createElement('canvas'), paint = canvas.getContext('2d');
        canvas.width = canvas.height = 16;
        paint.fillRect(0, 0, 16, 16);
        const stream = canvas.captureStream(20);
        let frame = 0;
        const repaint = setInterval(() => {
          paint.fillStyle = ++frame % 2 ? 'white' : 'black'; paint.fillRect(0, 0, 16, 16);
        }, 40);
        let providerResets = 0;
        for (const video of [direct, child]) {
          const nativeLoad = video.load;
          video.load = function() { ++providerResets; return nativeLoad.call(this); };
          video.srcObject = stream;
          video.play().catch(() => {});
        }
        document.addEventListener('DOMContentLoaded', () => {
          window.parserProvidersKeptPlaying = providerResets === 0 && !direct.paused && !child.paused
            && !direct.hasAttribute('src') && !child.firstElementChild.hasAttribute('src');
          setTimeout(() => { clearInterval(repaint); stream.getTracks().forEach(track => track.stop()); }, 500);
        });
        window.retainedSource = document.getElementById('lateSource');
        window.lateMedia = document.getElementById('lateMedia');
        document.addEventListener('DOMContentLoaded', () => {
          window.emptySourceWasRetained = retainedSource.parentElement === lateMedia;
          retainedSource.src = 'data:audio/wav;base64,__MEDIA__';
          window.latePlayError = '';
          lateMedia.play().catch(error => { window.latePlayError = String(error); });
        });
        </script></body></html>
        """)
        defer { host.close() }
        try await host.open()
        let retained = try await host.script("window.emptySourceWasRetained === true") as? Bool
        expect(retained == true, "DCL must preserve the author's empty source node/reference")
        let providers = try await host.script("window.parserProvidersKeptPlaying === true") as? Bool
        expect(providers == true, "DCL removes empty declarations without restarting parser-started media providers")
        try await host.waitUntil("lateMedia.readyState >= 2 && !lateMedia.paused && lateMedia.currentTime > 0.02",
            label: "late assignment to retained source plays actual WAV")
        let error = try await host.script("window.latePlayError") as? String
        expect(error == "", "late source play promise must not reject: \(error ?? "unknown")")
        let result = try await host.script("JSON.stringify({retained:emptySourceWasRetained,readyState:lateMedia.readyState,paused:lateMedia.paused,time:lateMedia.currentTime})") as? String
        print("web-empty-source-late-assignment=\(result ?? "null")")
    }

    /// A Release document has no diagnostic handler. Readiness and author audio
    /// callbacks must still work, including repeated dispatch after a listener throws.
    static func releaseWithoutDiagnosticBridge() async throws {
        let host = PageHost(html: "<html><body>release</body></html>", diagnosticsEnabled: false)
        defer { host.close() }
        try await host.waitUntil("typeof window.__myWallpaperPushAudioSpectrum === 'function'", label: "release bridge")
        _ = try await host.script("""
            window.releaseAudioCount = 0;
            window.wallpaperRegisterAudioListener(() => { throw new Error('author failure'); });
            window.wallpaperRegisterAudioListener((levels) => { window.releaseAudioCount++; window.releaseLastAudio = levels; });
            for (let i = 0; i < 90; i++) window.__myWallpaperPushAudioSpectrum([0.1, 0.4, 0.9, 0.2]);
            """)
        try await host.waitUntil("window.releaseAudioCount === 90 && window.releaseLastAudio.length === 4", label: "release audio dispatch")
        expect(host.recorder.readyMessages == 1, "Release readiness must be independent of diagnostics")
        expect(host.recorder.logTypes.isEmpty, "Release must not emit diagnostics")
    }

    /// D5 frame 定向投递合同：每个注入文档（主 frame、同源子 frame、跨源子
    /// frame）hello 登记并 ack 后，宿主逐 endpoint 定向推送直达全部 frame（无
    /// 主 frame 中继），网络回包按发送 frame 定向送达；dom.ready 只由顶层 frame
    /// 发出，子 frame 交互区域登记仍被丢弃。跨源子 frame 探针指向 IPv6 环回
    /// 未监听端口，实际请求由桩接收，用例不向外部网络发出请求。
    static func frameInjectionBoundaries() async throws {
        let sameOriginChildPage = "<html><body><script>"
            + "window.startProxyProbe = function (url) {"
            + "  const xhr = new XMLHttpRequest();"
            + "  xhr.open('GET', url);"
            + "  xhr.send();"
            + "  window.__mwxProxyProbe = { proxied: xhr.__mwx_proxied === true, status: null, length: 0 };"
            + "  xhr.onload = function () {"
            + "    window.__mwxProxyProbe.status = xhr.status;"
            + "    window.__mwxProxyProbe.length = String(xhr.responseText || '').length;"
            + "  };"
            + "  return true;"
            + "};"
            + "</script></body></html>"
        let escapedSameOriginChildPage = sameOriginChildPage
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let crossOriginChildPage = "<html><body><script>"
            // D5：探测挂在 wallpaper-volume-changed 上触发——该事件本身即宿主
            // 定向推送（仅在 hello ack 后可达），时序上必然处于「ack 后」；跨源
            // 子 frame 的 DOM timer 可能被 WebKit 挂起，不能依赖 setInterval 轮询。
            // 注意：Swift 拼接产出的脚本是单行 JS，JS 侧不得使用 `//` 行注释。
            + "(function () {"
            + "  window.__mwxPostProbe = function (extra) {"
            + "    var state = {"
            + "      ack: window.__myWallpaperHostFrameEndpointAck === true,"
            + "      reachable: window.__mwxHostReplyReachable === true"
            + "        || (typeof window.__mwxHostReplyReachable === 'function' && window.__mwxHostReplyReachable() === true),"
            + "      nonce: String(window.__myWallpaperHostFrameDocumentNonce || '')"
            + "    };"
            + "    if (extra) { for (var key in extra) { state[key] = extra[key]; } }"
            + "    parent.postMessage({ mwxFrameProbe: state }, '*');"
            + "  };"
            + "  window.addEventListener('wallpaper-volume-changed', function (event) {"
            + "    var probe = { volume: event.detail, proxied: null };"
            + "    try {"
            + "      var xhr = new XMLHttpRequest();"
            + "      xhr.open('GET', 'http://[::1]:9/mwx-probe');"
            + "      xhr.send();"
            + "      probe.proxied = xhr.__mwx_proxied === true;"
            + "    } catch (_) {"
            + "      probe.proxied = false;"
            + "    }"
            + "    window.__mwxPostProbe(probe);"
            + "  });"
            + "})();"
            + "</script></body></html>"
        let page = """
        <html><body>
        <iframe id="same-origin" srcdoc="\(escapedSameOriginChildPage)"></iframe>
        <iframe id="cross-origin" src="mwx-probe://child/index.html"></iframe>
        <script>
        window.__mwxFrameProbe = null;
        window.addEventListener('message', function (event) {
          if (event.data && event.data.mwxFrameProbe) {
            window.__mwxFrameProbe = Object.assign({}, window.__mwxFrameProbe || {}, event.data.mwxFrameProbe);
          }
        });
        </script>
        </body></html>
        """
        let networkStub = NetworkBridgeStub()
        let adapter = Adapter()
        let host = PageHost(
            html: page,
            networkStub: networkStub,
            crossOriginChildHTML: crossOriginChildPage,
            adapter: adapter
        )
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("frames.length === 2", label: "two child frames")
        // D5：主 frame 与同源子 frame 的 ack 直接断言（同源可访问）；跨源子
        // frame 不能从主 frame JS 读取（SecurityError），其登记由宿主侧
        // 登记表计数覆盖、其 ack+定向送达由下方音量回传断言覆盖。
        try await host.waitUntil(
            "window.__myWallpaperHostFrameEndpointAck === true"
                + " && frames[0].__myWallpaperHostFrameEndpointAck === true",
            label: "frame endpoint acks in main and same-origin child"
        )
        expect(
            adapter.frameEndpointRegistry.endpoints(in: host.view).count == 3,
            "三个 frame 都应登记 endpoint，实际 \(adapter.frameEndpointRegistry.endpoints(in: host.view).count)"
        )
        // D5 定向推送：经宿主投递面推音量，子 frame 不经主 frame 中继即收到。
        // 计数基线取推送前：跨源子 frame 的探测 XHR 随本次推送立即发出。
        let bridgeRequestsBeforePush = networkStub.receivedRequestCount
        adapter.applyVolume(0.25, to: host.view)
        try await host.waitUntil(
            "window.__myWallpaperLastHostVolume === 0.25"
                + " && frames[0].__myWallpaperLastHostVolume === 0.25",
            label: "directed volume push reaches main and same-origin child"
        )
        do {
            try await host.waitUntil(
                "window.__mwxFrameProbe !== null && window.__mwxFrameProbe.volume === 0.25",
                seconds: 3,
                label: "directed volume push reaches cross-origin child"
            )
        } catch {
            // 宿主特权取证：定向求值进每个已登记 frame，读兼容面状态。
            var diagnostics: [String] = []
            for endpoint in adapter.frameEndpointRegistry.endpoints(in: host.view) {
                let value = try await host.view.evaluateJavaScript(
                    "JSON.stringify({ ack: window.__myWallpaperHostFrameEndpointAck === true,"
                        + " hasSetVolume: typeof window.__myWallpaperSetGlobalVolume,"
                        + " hasPostProbe: typeof window.__mwxPostProbe,"
                        + " volume: String(window.__myWallpaperLastHostVolume) })",
                    in: endpoint.frameInfo,
                    in: .page
                )
                diagnostics.append(String(describing: value))
            }
            let merged = try? await host.script("JSON.stringify(window.__mwxFrameProbe)")
            throw NSError(domain: "WebCompatibilityParity", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "directed volume push missing; frames=\(diagnostics) merged=\(String(describing: merged)) underlying=\(error)"
            ])
        }
        try await host.waitUntil(
            "typeof frames[0].startProxyProbe === 'function'",
            label: "same-origin child proxy probe ready"
        )
        _ = try await host.script("frames[0].startProxyProbe('https://bridge.example.com/primary')")
        try await host.waitUntil(
            "frames[0].__mwxProxyProbe && frames[0].__mwxProxyProbe.proxied === true"
            + " && frames[0].__mwxProxyProbe.status === 200 && frames[0].__mwxProxyProbe.length > 0",
            label: "same-origin child proxied response"
        )
        expect(
            networkStub.receivedRequestCount > bridgeRequestsBeforePush,
            "定向推送触发的代理请求（跨源探测 + 同源探测）应到达宿主网络桥"
        )
        try await host.waitUntil("window.__mwxFrameProbe.proxied !== null", label: "cross-origin child probe")
        // D5 反转：跨源子 frame hello ack 后同样可达、可代理，回包按发送 frame
        // 定向送达（不再「恒不可达原生回落」）。
        let crossOriginAcked = try await host.script("window.__mwxFrameProbe.ack === true") as? Bool
        expect(
            crossOriginAcked == true,
            "跨源子 frame 应已收到 hello ack；acked=\(host.endpointStub.ackedFrameCount) readbacks=\(host.endpointStub.ackReadbacks) errors=\(host.endpointStub.ackErrors)"
        )
        let crossOriginReachable = try await host.script("window.__mwxFrameProbe.reachable === true") as? Bool
        expect(
            crossOriginReachable == true,
            "跨源子 frame ack 后应被判定为可收到宿主定向回包；probe=\(String(describing: try await host.script("JSON.stringify(window.__mwxFrameProbe)")))"
        )
        let crossOriginProxied = try await host.script("window.__mwxFrameProbe.proxied === true") as? Bool
        expect(crossOriginProxied == true, "ack 后跨源子 frame 的跨域 XHR 应进入宿主定向代理")
        let regionMessagesBefore = host.recorder.interactiveRegionMessageCount
        _ = try await host.script("""
        (function () {
          const frame = document.getElementById('same-origin');
          if (frame && frame.contentWindow) {
            frame.contentWindow.__myWallpaperRegisterInteractiveRegions({
              source: 'dom-auto',
              regions: [{ id: 'child-region', x: 0.1, y: 0.1, width: 0.5, height: 0.5 }]
            });
          }
        })();
        """)
        try await host.wait(0.3)
        expect(
            host.recorder.interactiveRegionMessageCount == regionMessagesBefore,
            "子 frame 的交互区域登记不应到达宿主"
        )
        expect(
            host.recorder.logTypes.contains("interactive-regions.subframe-ignored"),
            "子 frame 的交互区域登记被丢弃时应留诊断"
        )
        let domReadyCount = host.recorder.logTypes.filter { $0 == "dom.ready" }.count
        expect(domReadyCount == 1, "dom.ready 应由顶层 frame 唯一发出，实际 \(domReadyCount) 次")
        expect(host.recorder.readyMessages == 1, "Product ready channel must be main-frame only")
    }

    /// D5 网络桥接在飞预算守恒：换代整桶作废不得挤压新世代预算（旧世代残余
    /// 计数不计入 owner 派生总量）、256 总预算打满拒绝、释放后完整归还。
    /// 只操作内存中的登记表（owner 用一次性 WKWebView 弱引用），无网络请求。
    static func bridgeBudgetConservation() async throws {
        let registry = WebNetworkBridgeInflightRegistry()
        let oldGenerationView = WKWebView(frame: .zero)
        let newGenerationView = WKWebView(frame: .zero)
        let perFrameLimit = 8
        // 旧世代单桶打满并确认超限拒绝
        for _ in 0..<perFrameLimit {
            expect(
                registry.admit(1, frameKey: "frame:a", owner: oldGenerationView, limit: perFrameLimit),
                "旧世代准入应成功"
            )
        }
        expect(
            registry.admit(1, frameKey: "frame:a", owner: oldGenerationView, limit: perFrameLimit) == false,
            "旧世代单桶打满后应拒绝"
        )
        // 换代：同桶新 owner 触发整桶作废，旧世代幽灵计数不得挤压新世代预算
        for _ in 0..<perFrameLimit {
            expect(
                registry.admit(1, frameKey: "frame:a", owner: newGenerationView, limit: perFrameLimit),
                "换代后准入不应受旧世代残余计数影响"
            )
        }
        // 新世代打满 256 总预算（32 桶 × 8）
        var admittedKeys = ["frame:a"]
        while admittedKeys.count < 32 {
            let key = "frame:b\(admittedKeys.count)"
            var filled = 0
            while filled < perFrameLimit {
                guard registry.admit(1, frameKey: key, owner: newGenerationView, limit: perFrameLimit) else { break }
                filled += 1
            }
            expect(filled == perFrameLimit, "新桶应能打满：key=\(key) filled=\(filled)")
            admittedKeys.append(key)
        }
        expect(
            registry.admit(1, frameKey: "frame:overflow", owner: newGenerationView, limit: perFrameLimit) == false,
            "256 总预算打满后应拒绝"
        )
        // 释放对称归还：全部释放后同 owner 可重新准入（守恒）
        for key in admittedKeys {
            for _ in 0..<perFrameLimit {
                registry.release(1, frameKey: key, owner: newGenerationView)
            }
        }
        expect(
            registry.admit(1, frameKey: "frame:after-release", owner: newGenerationView, limit: perFrameLimit),
            "总预算应随释放完整归还（跨世代守恒）"
        )
        // release 的 owner 不匹配是 no-op，不误减新世代预算
        registry.release(1, frameKey: "frame:after-release", owner: oldGenerationView)
        expect(
            registry.admit(1, frameKey: "frame:mismatch-release", owner: newGenerationView, limit: perFrameLimit),
            "异世代 release 不应影响新世代预算"
        )
    }

    /// F01：解析期的 attachShadow 必须返回真实 shadow root 且页面脚本继续执行；
    /// 解析后创建的 shadow root 内媒体必须被宿主接管——新增媒体节点上唯一会写
    /// volume 的路径是 attachWallpaperMediaNode，故以宿主音量是否回填为接管证据。
    static func shadowRootMediaTakeover() async throws {
        let page = """
        <html><body>
        <div id="f01-root"></div>
        <script>
        window.__f01 = { attachShadowError: null, shadowRootReceived: false, pageContinued: false };
        class MWXShadowHost extends HTMLElement {
          constructor() {
            super();
            let root = null;
            try {
              root = this.attachShadow({ mode: 'open' });
            } catch (error) {
              window.__f01.attachShadowError = String((error && error.message) || error);
              throw error;
            }
            window.__f01.shadowRootReceived = !!root;
            const audio = document.createElement('audio');
            audio.setAttribute('loop', '');
            audio.src = 'data:audio/wav;base64,__MEDIA__';
            root.appendChild(audio);
          }
        }
        customElements.define('mwx-shadow-host', MWXShadowHost);
        const hostElement = document.createElement('mwx-shadow-host');
        hostElement.id = 'f01-parse-host';
        document.getElementById('f01-root').appendChild(hostElement);
        window.__f01.pageContinued = true;
        </script>
        </body></html>
        """
        let host = PageHost(html: page)
        defer { host.close() }
        try await host.open()
        let attachShadowError = try await host.script(
            "window.__f01.attachShadowError === null ? '' : String(window.__f01.attachShadowError)"
        ) as? String
        expect(attachShadowError == "", "解析期 attachShadow 抛错: \(attachShadowError ?? "nil")")
        let parseFlags = try await host.script(
            "window.__f01.shadowRootReceived === true && window.__f01.pageContinued === true"
        ) as? Bool
        expect(parseFlags == true, "解析期 attachShadow 未返回 shadow root 或页面脚本未继续执行")
        try await host.waitUntil(
            "typeof window.__mwxInstallWallpaperShadowObserver === 'function'",
            label: "shadow observer holder"
        )
        // 解析期宿主的挂接证据（红→绿判别器）：本页唯一媒体节点就是解析期
        // shadow audio，挂接它才会上报 first-media-node-found——音量回填与
        // timeline 非空都不构成判别（前者走 shadow 穿透 setter，后者 8s 全量
        // 刷新也写）。检查点先于晚建宿主创建，消息只可能来自解析期节点。
        try await host.waitUntil(
            "(() => { try { document.getElementById('f01-parse-host').shadowRoot.querySelector('audio').dispatchEvent(new Event('canplay')); return true; } catch (_) { return false; } })()",
            label: "parse-host event dispatch"
        )
        let attachmentDeadline = Date().addingTimeInterval(5.0)
        while Date() < attachmentDeadline && host.recorder.logTypes.contains("first-media-node-found") == false {
            try await Task.sleep(for: .milliseconds(100))
        }
        expect(
            host.recorder.logTypes.contains("first-media-node-found"),
            "解析期 shadow 宿主的媒体节点未被挂接（first-media-node-found 缺失）"
        )
        _ = try await host.script("window.__myWallpaperSetGlobalVolume(0.25);")
        try await host.waitUntil(
            "window.__myWallpaperLastHostVolume === 0.25",
            label: "host volume push"
        )
        _ = try await host.script(
            "(() => { const late = document.createElement('mwx-shadow-host'); late.id = 'f01-late-host'; document.getElementById('f01-root').appendChild(late); })();"
        )
        try await host.waitUntil(
            "window.__mwxNativeMediaVolume.get.call(document.getElementById('f01-late-host').shadowRoot.querySelector('audio')) === 0.25",
            label: "shadow root media takeover"
        )
    }

    static func earlyShadowMediaTakeover() async throws {
        let page = """
        <html><body><script>
        window.earlyShadowMedia = (() => {
          const create = (mode) => {
            const host = document.createElement('div');
            const root = host.attachShadow({ mode });
            const audio = document.createElement('audio');
            root.append(audio);
            return { host, root, audio };
          };
          const open = create('open'), closed = create('closed'), nested = create('closed');
          open.root.append(nested.host);
          document.body.append(open.host, closed.host);
          const later = create('open');
          return { open, closed, nested, later, create };
        })();
        </script></body></html>
        """
        let host = PageHost(html: page, initialVolume: 0.25, initialPlaybackRate: 1.5)
        defer { host.close() }
        try await host.open()
        try await host.waitUntil("""
        (() => {
          const state = window.earlyShadowMedia;
          const met = record => __mwxNativeMediaVolume.get.call(record.audio) === 0.25
            && record.audio.playbackRate === 1.5;
          return !!state && met(state.open) && met(state.closed) && met(state.nested)
            && state.closed.host.shadowRoot === null && state.nested.host.shadowRoot === null;
        })()
        """, label: "parse-time open, closed and nested media take over before mount callbacks")
        _ = try await host.script("""
        const { later, closed, create } = earlyShadowMedia;
        const wrapper = document.createElement('div');
        wrapper.append(later.host);
        document.body.append(wrapper);
        earlyShadowMedia.added = document.createElement('audio');
        closed.root.append(earlyShadowMedia.added);
        earlyShadowMedia.latest = create('closed');
        document.body.append(earlyShadowMedia.latest.host);
        true;
        """)
        try await host.waitUntil("""
        (() => {
          const state = window.earlyShadowMedia;
          const matches = audio => __mwxNativeMediaVolume.get.call(audio) === 0.25 && audio.playbackRate === 1.5;
          return matches(state.later.audio) && matches(state.added) && matches(state.latest.audio);
        })()
        """, label: "late mount and later mutations remain on the existing observer path")
    }

    /// F40：DCL 包装器必须保持监听器同一性——fire 前 removeEventListener 后不得
    /// 再回调，同一监听器双注册也只能跑一次。
    static func domContentLoadedListenerIdentity() async throws {
        let page = """
        <html><body>
        <script>
        window.__f40 = { removed: 0, twice: 0, registered: false };
        const removedListener = () => { window.__f40.removed += 1; };
        document.addEventListener('DOMContentLoaded', removedListener);
        document.removeEventListener('DOMContentLoaded', removedListener);
        const duplicateListener = () => { window.__f40.twice += 1; };
        document.addEventListener('DOMContentLoaded', duplicateListener);
        document.addEventListener('DOMContentLoaded', duplicateListener);
        window.__f40.registered = true;
        </script>
        </body></html>
        """
        let host = PageHost(html: page)
        defer { host.close() }
        try await host.open()
        let registered = try await host.script("window.__f40.registered === true") as? Bool
        expect(registered == true, "页面 DCL 注册脚本未执行")
        let removed = try await host.script("window.__f40.removed") as? Int
        let twice = try await host.script("window.__f40.twice") as? Int
        expect(removed == 0, "removeEventListener 未按同一性命中包装监听器，已卸载的回调仍被调用 \(removed ?? -1) 次")
        expect(twice == 1, "同一监听器重复注册被原生去重，实际触发 \(twice ?? -1) 次")
    }

    static func dynamicWrapperScaffold() async throws {
        let host = PageHost(html: """
        <body class="wrapper"><section id="initial" class="wrapper"></section>
        <section id="authored" class="wrapper"><div class="windowTopBar">author toolbar</div></section></body>
        """)
        defer { host.close() }
        try await host.open()
        _ = try await host.script("""
        (() => {
          const direct = (id, css) => Object.assign(document.createElement('section'), {id, className: css});
          const light = direct('light', 'wrapper'), shadow = direct('shadow', 'wrapper');
          const outer = direct('outer', ''), nested = direct('nested', 'wrapper');
          const ordinary = direct('ordinary', ''), own = direct('own', 'wrapper');
          own.innerHTML = '<div class="windowTopBar">original</div>';
          const anchor = document.createElement('div'), root = anchor.attachShadow({mode:'open'});
          root.append(shadow); outer.append(nested);
          document.body.append(light, outer, ordinary, own, anchor);
          const bars = node => [...node.children].filter(child => child.className === 'windowTopBar');
          window.wrapperReceipt = () => {
            const scaffold = node => bars(node).length === 1 && bars(node)[0].style.display === 'none'
              && bars(node)[0].querySelectorAll('.windowTopBarButton').length === 3;
            return [document.body, document.querySelector('#initial'), light, shadow, nested].every(scaffold)
              && bars(ordinary).length === 0 && bars(own).length === 1 && bars(own)[0].textContent === 'original'
              && document.querySelector('#authored .windowTopBar').textContent === 'author toolbar';
          };
        })();
        """)
        try await host.waitUntil("window.wrapperReceipt()", label: "inserted wrapper roots and existing controls")
        _ = try await host.script("document.body.prepend(document.querySelector('#light'));")
        try await host.waitUntil("window.wrapperReceipt()", label: "moving a decorated wrapper does not duplicate its toolbar")
    }

    /// F29：宿主音量置 0 后动态插入的媒体节点必须继承宿主音量，而不是默认音量 1。
    static func dynamicMediaVolumeBackfill() async throws {
        let page = """
        <html><body>
        <div id="f29-root"></div>
        </body></html>
        """
        // D5：推送面按 endpoint 登记表投递——必须用 PageHost 同一 adapter 实例，
        // 否则登记表为空、推送无处可去。
        let adapter = Adapter()
        let host = PageHost(html: page, adapter: adapter)
        defer { host.close() }
        try await host.open()
        adapter.applyVolume(0, to: host.view)
        try await host.waitUntil(
            "window.__myWallpaperLastHostVolume === 0",
            label: "host volume 0 push"
        )
        _ = try await host.script("""
        (() => {
          const audio = document.createElement('audio');
          audio.id = 'f29-late-media';
          audio.autoplay = true;
          audio.setAttribute('loop', '');
          audio.src = 'data:audio/wav;base64,__MEDIA__';
          document.getElementById('f29-root').appendChild(audio);
        })();
        """)
        try await host.waitUntil(
            "document.getElementById('f29-late-media') !== null && window.__mwxNativeMediaVolume.get.call(document.getElementById('f29-late-media')) === 0",
            label: "dynamic media volume backfill"
        )
    }


}

@main
enum Harness {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let name = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
        Task { @MainActor in
            do {
                try await Scenarios.run(name)
                exit(0)
            } catch {
                print("web-compat-parity-failed: \(name) \(error)")
                exit(1)
            }
        }
        app.run()
    }
}
