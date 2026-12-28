"""Run the production pause script in real WKWebView documents and child frames."""
from pathlib import Path
import subprocess
import base64
import io
import json
import wave
import tempfile
import unittest
from script.tests.steam.test_steam_library_interactions import method

from script.tests.web.test_web_compat_parity import early_media_methods, host_pause_script, source_block

ROOT = Path(__file__).resolve().parents[3]
HARNESS = r'''
import AppKit
import WebKit

enum WallpaperEngine { struct WebWallpaperLaunchRequest { var propertiesJSON: String? } }
enum WebWallpaperHostSupport {
    static func javaScriptQuotedString(_ value: String) -> String {
        String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
    }
}
@MainActor final class Adapter {
    var effectiveMediaSuspended = true
    var gates: [ObjectIdentifier: WebMediaPlaybackGate] = [:]
    func mediaPlaybackGate(for view: WKWebView) -> WebMediaPlaybackGate? {
        let key = ObjectIdentifier(view)
        if let gate = gates[key] { return gate }
        let gate = WebMediaPlaybackGate { [weak view] suspended, done in
            guard let view else { done(); return }
            view.setAllMediaPlaybackSuspended(suspended, completionHandler: done)
        }
        gates[key] = gate
        return gate
    }
    func updatePaused(_ paused: Bool, to view: WKWebView) {
        effectiveMediaSuspended = paused
        applyPausedState(paused, to: view)
    }
    func generalPropertiesPushBody(for webView: WKWebView, beforeResume: Bool = false) -> String { "" }
    func refreshSystemMediaSubscription() {}
    func refreshAudioSpectrumDemand() {}
    /// D5：与产品 adapter 同名的 frame endpoint 登记桩（同表面），供提取出的
    /// applyPausedState/deliverStatePush 在 harness 内编译与运行。
    var frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    weak var view: WKWebView?
    func forEachWebView(_ body: (WKWebView) -> Void) { if let view { body(view) } }
    // ADAPTER_METHODS
}
/// D5 frame endpoint 登记桩：与产品 WebWallpaperFrameEndpointRegistry 同表面。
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
        func advancePushSequence() -> Int64 { pushSequence += 1; return pushSequence }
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
/// D5 frame endpoint hello 桩：登记后向发送 frame 定向回写 ack（与宿主同形状）。
final class FrameEndpointHelloStub: NSObject, WKScriptMessageHandler {
    weak var adapter: Adapter?
    weak var webView: WKWebView?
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
        let tokenLiteral = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.token)
        webView.evaluateJavaScript(
            "(() => { window.__myWallpaperHostFrameEndpointToken = \(tokenLiteral); window.__myWallpaperHostFrameEndpointAck = true; })();",
            in: message.frameInfo,
            in: .page,
            completionHandler: nil
        )
    }
}
/// 兼容脚本的宿主侧观测点：记录 wallpaperHostLog 类型序列与交互区域登记次数，
/// 用于断言多 frame 注入面（dom.ready 只来自顶层、子 frame 登记被丢弃）。
final class ProbeRecorder: NSObject, WKScriptMessageHandler {
    var logTypes: [String] = []
    var interactiveRegionMessageCount = 0
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "wallpaperHostInteractiveRegions" {
            interactiveRegionMessageCount += 1
            return
        }
        guard message.name == "wallpaperHostLog", let body = message.body as? [String: Any] else { return }
        logTypes.append(body["type"] as? String ?? "")
    }
}
@main enum Harness {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        let recorder = ProbeRecorder()
        let endpointStub = FrameEndpointHelloStub()
        config.userContentController.add(recorder, name: "wallpaperHostLog")
        config.userContentController.add(recorder, name: "wallpaperHostInteractiveRegions")
        // D5：frame endpoint hello 通道（每个注入文档一条），与宿主消息面同名；
        // adapter/view 引用在两者创建后接线。
        config.userContentController.add(endpointStub, name: "wallpaperHostFrameEndpoint")
        config.userContentController.addUserScript(WKUserScript(
            source: webWallpaperPlaybackScript.replacingOccurrences(of: "__MWX_INITIAL_PAUSED__", with: "true"),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(
            source: Adapter.webCompatibilityScript(
                for: .init(propertiesJSON: #"{"frameProbe":{"value":"seed"}}"#), generalPropertiesJSON: "{}",
                volume: 0, playbackRate: 1, paused: true),
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let adapter = Adapter()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        adapter.view = view
        endpointStub.adapter = adapter
        endpointStub.webView = view
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        let page = #"""
        <style>@keyframes move {to {transform:translateX(100px)}}
        #animated {animation:move 2s linear infinite; width:10px; height:10px; background:red}</style>
        <div id=animated></div><div id=wa></div>
        <audio id=media muted autoplay loop src="data:audio/wav;base64,__MEDIA__"></audio>
        <script>
        window.parserMedia = [new Audio(document.getElementById('media').src), new Audio(document.getElementById('media').src)];
        document.body.appendChild(parserMedia[0]);
        wallpaperRegisterAudioStream(parserMedia[1]);
        parserMedia.forEach(node => { node.autoplay = node.muted = node.loop = true; node.pause(); });
        window.framesSeen=0; window.ticks=0; window.timeouts=0; window.cancelled=0; window.correctThis=0;
        const frame=()=>{framesSeen++;requestAnimationFrame(frame)};requestAnimationFrame(frame);
        setInterval(()=>ticks++,20);setTimeout(()=>timeouts++,250);
        const cancelledID=setTimeout(()=>cancelled++,50);clearInterval(String(cancelledID));
        setTimeout(function(value){if(this===window && value===7) correctThis++}, 0, 7);
        requestAnimationFrame(function(){if(this===window) correctThis++});
        window.wa= document.getElementById('wa').animate([{opacity:0},{opacity:1}],{duration:2000,iterations:Infinity});
        window.authorPaused=document.body.animate([{opacity:1},{opacity:1}],{duration:2000,iterations:Infinity});
        authorPaused.pause();
        // 可控 AudioContext：state/suspend/resume 全部在实例上遮蔽，真实上下文
        // 既不启动渲染线程也不触碰音频硬件；兼容层仍按产品构造器路径采纳本实例
        // （wrapAudioContextConstructor 在构造时把它放进 audioContextInstances）。
        window.__mwxAudio = { state: 'running', suspendCalls: 0, resumeCalls: 0 };
        (() => {
          const ctx = new AudioContext();
          Object.defineProperty(ctx, 'state', {
            configurable: true,
            get: () => window.__mwxAudio.state
          });
          ctx.suspend = () => {
            window.__mwxAudio.suspendCalls++;
            window.__mwxAudio.state = 'suspended';
            return Promise.resolve();
          };
          ctx.resume = () => {
            window.__mwxAudio.resumeCalls++;
            window.__mwxAudio.state = 'running';
            return Promise.resolve();
          };
        })();
        </script>
        """#
        let escaped = page.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        view.loadHTMLString(page + "<iframe srcdoc=\"" + escaped + "\"></iframe>", baseURL: nil)
        Task { @MainActor in
            do {
                func wait(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
                func js(_ script: String) async throws -> Any { try await view.evaluateJavaScript(script) as Any }
                func counters(allowUnresolvedAnimations: Bool = false) async throws -> [Double] {
                    let result = try await js("[framesSeen,ticks,timeouts,cancelled,wa.currentTime,document.getElementById('animated').getAnimations()[0].currentTime,frames[0].framesSeen,frames[0].ticks,document.getElementById('media').currentTime]")
                    guard let values = result as? [Any], values.count == 9 else {
                        throw NSError(domain: "WebPauseFixture", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Invalid counters: \(result)"])
                    }
                    return try values.enumerated().map { index, value in
                        if let number = value as? NSNumber { return number.doubleValue }
                        // A never-started animation has an unresolved currentTime.
                        if allowUnresolvedAnimations && [4, 5].contains(index) && value is NSNull { return 0 }
                        throw NSError(domain: "WebPauseFixture", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "Counter \(index) is not numeric: \(value)"])
                    }
                }
                var ready = false
                for _ in 0..<100 {
                    ready = (try? await js("document.readyState === 'complete' && frames.length === 1 && frames[0].document.readyState === 'complete' && typeof frames[0].framesSeen === 'number' && typeof wa === 'object'")) as? Bool == true
                    if ready { break }
                    try await wait(0.1)
                }
                precondition(ready, "Main document and iframe did not finish loading")
                let adoptedSeed = try await js("""
                    [window, frames[0]].every(frame => frame.__myWallpaperLastUserProperties.frameProbe.value === 'seed'
                      && !Object.hasOwn(frame, '__myWallpaperInitialUserProperties'))
                    """) as? Bool
                precondition(adoptedSeed == true, "Document-start seed was not adopted or kept its redundant owner")
                let initial = try await counters(allowUnresolvedAnimations: true)
                precondition(initial[0] == 0 && initial[1] == 0 && initial[2] == 0)
                precondition(initial[6] == 0 && initial[7] == 0, "Initially paused iframe ran")
                adapter.updatePaused(false, to: view)
                try await wait(0.6)
                var running = try await counters()
                for _ in 0..<100 where running[8] <= 0.1 {
                    try await wait(0.1)
                    running = try await counters()
                }
                precondition(running[0] > 3 && running[1] > 3 && running[2] == 1 && running[3] == 0)
                precondition(running[6] > 3 && running[7] > 3)
                precondition(running[4] > 0 && running[5] > 0, "Animations did not start after resume")
                precondition(running[8] > 0.1, "Native WebKit media did not start")
                let authorParserIntent = try await js("""
                    [window, frames[0]].every(frame => frame.parserMedia.every(node => node.paused && node.currentTime === 0))
                    """) as? Bool
                precondition(authorParserIntent == true, "Explicit parser-time pause must survive the existing host resume")
                print("webkit-parser-media-intent-pass")
                let callbackSemantics = try await js("correctThis") as? Int
                precondition(callbackSemantics == 2, "Native callback this/arguments semantics changed")
                _ = try await js("""
                    window.intervalRoundTrip = { calls: 0, settled: false };
                    const id = setInterval(() => {
                      if (++intervalRoundTrip.calls === 1) {
                        wallpaperSetPaused(true);
                        wallpaperSetPaused(false);
                      } else if (intervalRoundTrip.calls === 2) {
                        clearInterval(id);
                        setTimeout(() => { intervalRoundTrip.settled = true; }, 200);
                      }
                    }, 25);
                    true;
                    """)
                var intervalSettled = false
                for _ in 0..<50 where !intervalSettled {
                    try await wait(0.05)
                    intervalSettled = (try await js("intervalRoundTrip.settled")) as? Bool == true
                }
                let intervalCalls = (try await js("intervalRoundTrip.calls")) as? Int
                precondition(intervalSettled && intervalCalls == 2, "Reentrant pause/resume left a cancelled interval armed")
                _ = try await js("""
                    (() => {
                      const root = document.body.appendChild(document.createElement('div')).attachShadow({mode:'open'});
                      window.freezeRootChild = root.appendChild(document.createElement('div'));
                      root.appendChild(document.createElement('style')).setAttribute('data-mwx-policy-freeze', 'author');
                      return true;
                    })();
                    """)
                adapter.updatePaused(true, to: view)
                try await wait(0.15) // Child postMessage and compositor settle.
                let freezeSheets = try await js("""
                    (() => {
                      const root = freezeRootChild.getRootNode();
                      const sheets = [...root.querySelectorAll('style[data-mwx-policy-freeze]')];
                      root.host.remove(); // Only a child is kept by the author.
                      window.movedFreezeStyle = document.querySelector('style[data-mwx-policy-freeze]');
                      if (movedFreezeStyle) document.body.appendChild(movedFreezeStyle);
                      return sheets.length === 2 && !!movedFreezeStyle;
                    })()
                    """) as? Bool
                precondition(freezeSheets == true, "Missing document or shadow policy style")
                let frozen = try await counters()
                try await wait(0.4)
                let still = try await counters()
                precondition(zip(frozen, still).allSatisfy { abs($0 - $1) < 0.01 }, "Paused RAF/timer/CSS/WA/iframe advanced: \(frozen) -> \(still)")
                // Work scheduled while paused must wait, and cancelled work must stay cancelled.
                _ = try await js("setTimeout(()=>timeouts++,50); wa.play(); document.getElementById('animated').style.animationPlayState='paused'; void document.getElementById('media').play().catch(()=>{});")
                try await wait(0.2)
                let held = try await counters()
                precondition(held[2] == 1)
                precondition(abs(held[8] - still[8]) < 0.01, "Media restarted while native gate was suspended")
                _ = try await js("""
                    (() => {
                      window.thawFailures = 0;
                      const first = document.createElement('span');
                      const second = document.createElement('span');
                      document.body.append(first, second);
                      window.failedThaw = first.animate([{opacity: 0}, {opacity: 1}], {duration: 1000, iterations: Infinity});
                      failedThaw.playbackRate = -1;
                      failedThaw.currentTime = 0;
                      // This second author hook is independent of the native rejection.
                      window.throwingThaw = second.animate([{opacity: 0}, {opacity: 1}], {duration: 1000});
                      throwingThaw.play = () => { ++thawFailures; throw Error('author animation cannot resume'); };
                    })()
                    """)
                adapter.updatePaused(false, to: view)
                var resumed = try await counters()
                // The media clock can advance before the next RAF, the held
                // 50 ms timeout, or the iframe's resume message is delivered.
                for _ in 0..<20 {
                    if resumed[0] > still[0], resumed[1] > still[1], resumed[2] >= 2,
                       resumed[6] > still[6], resumed[7] > still[7], resumed[8] > held[8] + 0.05 { break }
                    try await wait(0.1)
                    resumed = try await counters()
                }
                precondition(resumed[0] > still[0] && resumed[1] > still[1] && resumed[2] == 2,
                             "Main RAF, interval, timeout: \(still.prefix(3)) -> \(resumed.prefix(3))")
                precondition(resumed[6] > still[6] && resumed[7] > still[7],
                             "Iframe RAF, interval: \(still[6...7]) -> \(resumed[6...7])")
                let isolatedThaw = try await js("thawFailures === 1 && wa.playState === 'running' && failedThaw.playState === 'paused'") as? Bool
                precondition(isolatedThaw == true, "One failed animation must not abort healthy animation, frame, or timer recovery")
                let authoredState = try await js("authorPaused.playState") as? String
                precondition(authoredState == "paused")
                precondition(abs(resumed[5] - still[5]) < 0.01, "Author CSS pause was overridden")
                precondition(resumed[8] > held[8] + 0.01, "Native media failed to resume: held=\(held), resumed=\(resumed)")
                let freezeSheetsRemoved = try await js("""
                    (() => {
                      const root = freezeRootChild.getRootNode();
                      document.body.appendChild(root.host);
                      return !movedFreezeStyle.isConnected
                        && root.querySelectorAll('style[data-mwx-policy-freeze]').length === 1
                        && root.querySelector('style[data-mwx-policy-freeze]')?.getAttribute('data-mwx-policy-freeze') === 'author';
                    })()
                    """) as? Bool
                precondition(freezeSheetsRemoved == true, "Resume left a policy style or removed the author’s style")
                let isolatedFreeze = try await js("""
                      (() => {
                        const getter = Object.getOwnPropertyDescriptor(Animation.prototype, 'playState').get;
                        const broken = document.body.animate([{opacity: .3}, {opacity: .8}], {duration:1000, iterations:Infinity});
                        const healthy = document.body.animate([{opacity: .3}, {opacity: .8}], {duration:1000, iterations:Infinity});
                        Object.defineProperty(broken, 'playState', {configurable: true, get() { throw Error('author state read failed'); }});
                        let stopped;
                        try {
                          __myWallpaperSetPagePaused(true);
                          stopped = getter.call(healthy) === 'paused';
                        } catch (_) { stopped = false; }
                        delete broken.playState;
                        broken.cancel();
                        healthy.cancel();
                        __myWallpaperSetPagePaused(false);
                        return stopped;
                      })()
                """) as? Bool
                precondition(isolatedFreeze == true, "One author animation cannot stop healthy animation freeze")
                // 多 frame 注入面（D5）：宿主定向推送直达同源子 frame——属性推送
                // 走 adapter.applyProperties（deliverStatePush 逐 endpoint 投递），
                // 不再经主 frame 中继；dom.ready 只由顶层 frame 发出；子 frame 的
                // 交互区域登记被丢弃并留诊断。
                adapter.applyProperties("{\"frameProbe\":{\"value\":\"child\"}}")
                var childReceivedPropertyPush = false
                for _ in 0..<50 where !childReceivedPropertyPush {
                    childReceivedPropertyPush = (try? await js(
                        "frames[0].__myWallpaperLastUserProperties"
                        + " && frames[0].__myWallpaperLastUserProperties.frameProbe"
                        + " && frames[0].__myWallpaperLastUserProperties.frameProbe.value === 'child'")) as? Bool == true
                    if !childReceivedPropertyPush { try await wait(0.1) }
                }
                precondition(childReceivedPropertyPush, "同源子 frame 未收到 __myWallpaperApplyProperties 推送")
                _ = try await js("""
                    frames[0].wallpaperPropertyListener = {
                      applyUserProperties(values) { frames[0].lateFrameProbe = values.frameProbe.value; }
                    };
                    """)
                var replayedLiveProperty = false
                for _ in 0..<50 where !replayedLiveProperty {
                    replayedLiveProperty = (try? await js("frames[0].lateFrameProbe === 'child'")) as? Bool == true
                    if !replayedLiveProperty { try await wait(0.1) }
                }
                precondition(replayedLiveProperty, "Late frame listener must replay the replacement, not the initial seed")
                let childPaused = try await js("frames[0].wallpaperEngine_paused") as? Bool
                let topPaused = try await js("window.wallpaperEngine_paused") as? Bool
                precondition(childPaused == topPaused, "同源子 frame 的暂停态未随推送更新")
                let domReadyCount = recorder.logTypes.filter { $0 == "dom.ready" }.count
                precondition(domReadyCount == 1, "dom.ready 应由顶层 frame 唯一发出，实际 \(domReadyCount) 次")
                let regionMessagesBefore = recorder.interactiveRegionMessageCount
                _ = try await js("""
                frames[0].__myWallpaperRegisterInteractiveRegions({
                  source: 'dom-auto',
                  regions: [{ id: 'child-region', x: 0.1, y: 0.1, width: 0.5, height: 0.5 }]
                });
                """)
                try await wait(0.3)
                precondition(
                    recorder.interactiveRegionMessageCount == regionMessagesBefore,
                    "子 frame 的交互区域登记不应到达宿主"
                )
                precondition(
                    recorder.logTypes.contains("interactive-regions.subframe-ignored"),
                    "子 frame 的交互区域登记被丢弃时应留诊断"
                )
                // 暂停快照按「回合」记录：同一暂停被重复应用（种子期、dom.ready、
                // DCL/load 重放、applyPausedState）后，宿主自身的 suspend 不得被
                // 记成作者挂起，恢复时必须 resume 可恢复的 AudioContext。
                adapter.updatePaused(true, to: view)
                var audioState = try await js("__mwxAudio.state") as? String
                for _ in 0..<20 where audioState != "suspended" {
                    try await wait(0.1)
                    audioState = try await js("__mwxAudio.state") as? String
                }
                precondition(audioState == "suspended", "宿主暂停未挂起 AudioContext：\(audioState ?? "nil")")
                let resumeCallsBeforeRepeat = try await js("__mwxAudio.resumeCalls") as? Int ?? -1
                adapter.updatePaused(true, to: view) // 同一暂停回合的重复应用
                try await wait(0.2)
                // No second pause event is required: the explicit call itself is the author's choice.
                _ = try await js("""
                window.heldMedia = document.getElementById('media');
                window.resumeAttempts = 0;
                const playHeld = heldMedia.play.bind(heldMedia);
                heldMedia.play = () => { resumeAttempts++; return playHeld(); };
                heldMedia.pause();
                """)
                adapter.updatePaused(false, to: view)
                var resumedAudioState = try await js("__mwxAudio.state") as? String
                for _ in 0..<20 where resumedAudioState != "running" {
                    try await wait(0.1)
                    resumedAudioState = try await js("__mwxAudio.state") as? String
                }
                precondition(
                    resumedAudioState == "running",
                    "重复应用暂停后 AudioContext 未恢复：\(resumedAudioState ?? "nil")"
                )
                let keptPaused = try await js("heldMedia.paused && resumeAttempts === 0") as? Bool
                precondition(keptPaused == true, "Host resumed explicitly paused media")
                _ = try await js("delete heldMedia.play; true")
                let resumeCallsAfterRepeat = try await js("__mwxAudio.resumeCalls") as? Int ?? -1
                precondition(
                    resumeCallsAfterRepeat > resumeCallsBeforeRepeat,
                    "恢复未调用 resume()：before=\(resumeCallsBeforeRepeat) after=\(resumeCallsAfterRepeat)"
                )

                adapter.updatePaused(true, to: view)
                try await wait(0.15)
                _ = try await js("""
                window.rateMedia = document.getElementById('media');
                window.rateLoads = [];
                rateMedia.addEventListener('loadstart', () => rateLoads.push(
                  [rateMedia.playbackRate, rateMedia.defaultPlaybackRate, rateMedia.paused === true]
                ));
                """)
                func nextRateLoad(_ change: String, count: Int) async throws -> [NSNumber] {
                    _ = try await js(change)
                    for _ in 0..<50 {
                        if let result = try await js("rateLoads[\(count - 1)]") as? [NSNumber] { return result }
                        try await wait(0.05)
                    }
                    throw NSError(domain: "Native media load did not finish", code: count)
                }
                let reloaded = try await nextRateLoad("__myWallpaperSetPlaybackRate(0.75); rateMedia.load(); true", count: 1)
                precondition(reloaded.map(\.doubleValue) == [0.75, 1, 1])
                let authored = try await nextRateLoad("rateMedia.load(); rateMedia.playbackRate = 1.5; true", count: 2)
                precondition(authored.map(\.doubleValue) == [1.5, 1, 1])
                let neutral = try await nextRateLoad("__myWallpaperSetPlaybackRate(1); rateMedia.defaultPlaybackRate = 1.25; rateMedia.load(); true", count: 3)
                precondition(neutral.map(\.doubleValue) == [1.25, 1.25, 1])
                let detachedChild = try await nextRateLoad("""
                const childFrame = frames[0];
                childFrame.__myWallpaperSetPlaybackRate(0.5);
                window.childRateAudio = childFrame.document.adoptNode(new Audio());
                childFrame.wallpaperRegisterAudioStream(childRateAudio);
                childRateAudio.addEventListener('loadstart', () => rateLoads.push(
                  [childRateAudio.playbackRate, childRateAudio.defaultPlaybackRate, childRateAudio.paused]
                ));
                childRateAudio.src = rateMedia.currentSrc;
                childRateAudio.load();
                true;
                """, count: 4)
                precondition(detachedChild.map(\.doubleValue) == [0.5, 1, 1])

                adapter.updatePaused(false, to: view)
                try await wait(0.25)
                _ = try await js("""
                window.endedMediaFacts = {ended: 0, errors: []};
                window.endedMedia = [new Audio(rateMedia.currentSrc), new Audio(rateMedia.currentSrc)];
                window.currentMediaEnded = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'ended').get;
                document.body.appendChild(endedMedia[0]);
                wallpaperRegisterAudioStream(endedMedia[1]);
                for (const media of endedMedia) {
                  media.muted = true;
                  media.addEventListener('ended', () => endedMediaFacts.ended++, {once:true});
                  media.play().then(() => { media.currentTime = media.duration - 0.21; })
                    .catch(error => endedMediaFacts.errors.push(String(error)));
                }
                Object.defineProperty(endedMedia[1], 'ended', {get() { throw Error('author shadow'); }});
                true;
                """)
                var bothEnded = false
                for _ in 0..<45 {
                    bothEnded = try await js("endedMediaFacts.ended === 2 && endedMedia.every(node => currentMediaEnded.call(node) && node.paused)") as? Bool == true
                    if bothEnded { break }
                    try await wait(0.06)
                }
                precondition(bothEnded, "Both real one-shot nodes must reach their natural end before the host pause")
                _ = try await js("window.completedPositions = endedMedia.map(node => node.currentTime); true")
                adapter.updatePaused(true, to: view)
                try await wait(0.16)
                adapter.updatePaused(false, to: view)
                try await wait(0.23)
                let didNotReplay = try await js("""
                endedMediaFacts.errors.length === 0 && !window.wallpaperEngine_paused &&
                endedMedia.every((node, index) => currentMediaEnded.call(node) && node.paused && node.currentTime === completedPositions[index])
                """) as? Bool
                precondition(didNotReplay == true, "Host resume must not replay ended DOM or registered detached media")
                _ = try await js("""
                endedMedia[1].play().then(() => { endedMediaFacts.authorReplayed = !currentMediaEnded.call(endedMedia[1]); })
                  .catch(error => endedMediaFacts.errors.push(String(error)));
                true;
                """)
                var authorReplayed = false
                for _ in 0..<35 {
                    authorReplayed = try await js("endedMediaFacts.authorReplayed === true && endedMediaFacts.errors.length === 0") as? Bool == true
                    if authorReplayed { break }
                    try await wait(0.06)
                }
                precondition(authorReplayed, "Explicit author play after the host resume still rewinds naturally ended media")
                _ = try await js("endedMedia.forEach(node => { node.pause(); node.remove(); }); true")
                print("webkit-ended-media-stays-ended-pass")
                print("webkit-media-rate-source-pass")
                print("webkit-pause-pass: initial pause, RAF, timers, CSS, Web Animations, iframe, resume, frames, audio rounds")
                window.orderOut(nil)
                exit(0)
            } catch { print("webkit-pause-failed: \(error)"); exit(1) }
        }
        app.run()
    }
}
'''


class WebPlaybackPauseTests(unittest.TestCase):
    def test_audio_master_retires_only_confirmed_closed_contexts(self):
        host = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"
        foundation = (host / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        bridge = (host / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
        production = foundation[foundation.index("  const audioContextInstances ="):
                                foundation.index("  const randomFileRequestTimeoutMS =")]
        production += foundation[foundation.index("  const wallpaperHostVolume ="):
                                 foundation.index("  const defineVisibilityProperty =")]
        production += "\ninstallWallpaperAudioContexts();\n" + source_block(bridge, "window.__myWallpaperSetGlobalVolume =")
        script = r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
class BaseAudioContext extends EventTarget {
  nativeState = 'running';
  get state() { return this.nativeState; }
  createGain() { return this.output = {gain:{value:1}}; }
  async resume() {
    if (this.nativeState === 'closed') throw Error('closed');
    this.nativeState = 'running';
  }
  async close() {
    if (this.busy) throw Error('busy');
    this.nativeState = 'closed';
    this.dispatchEvent(new Event('statechange'));
  }
}
class AudioNode { get context() { return null; } connect() {} disconnect() {} }
const page = { BaseAudioContext, AudioContext: class extends BaseAudioContext {}, AudioNode, EventTarget,
  wallpaperMediaNodes: () => new Set(), audioStreams: new Set(), volumeListeners: [], hostLogger: null };
page.window = page;
vm.runInNewContext(PRODUCTION, page);
(async () => {
  const live = new page.AudioContext(), paused = new page.AudioContext();
  const retired = new (class extends page.AudioContext { get state() { return 'running'; } })();
  paused.nativeState = 'suspended';
  paused.dispatchEvent(new Event('statechange'));
  live.busy = true;
  await assert.rejects(live.close(), /busy/);
  let notifications = 0;
  const onChange = () => notifications++;
  retired.addEventListener('statechange', onChange);
  const outputs = [live, paused, retired].map(ctx => ctx.output.gain);
  page.__myWallpaperSetGlobalVolume(0.5);
  assert.deepEqual(outputs.map(g => g.value), [0.5,0.5,0.5]);
  await retired.close();
  await assert.rejects(retired.resume(), /closed/);
  page.__myWallpaperSetGlobalVolume(0.25);
  assert.deepEqual(outputs.map(g => g.value), [0.25,0.25,0.5]);
  assert.equal(notifications, 1);
  assert.deepEqual(require('node:events').getEventListeners(retired, 'statechange'), [onChange]);
  await paused.resume();
  await paused.resume();
  page.__myWallpaperSetGlobalVolume(0.75);
  assert.deepEqual(outputs.map(g => g.value), [0.75,0.75,0.5]);
  console.log('audio-retirement-pass');
})();
'''.replace('PRODUCTION', json.dumps(production))
        result = subprocess.run(["node", "--unhandled-rejections=strict", "-e", script],
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), "audio-retirement-pass")

    def test_host_resume_respects_latest_explicit_media_intent(self):
        host = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

        def blocks(name, *markers):
            source = (host / f"DedicatedWebWallpaperHostCompatibilityScript+{name}.swift").read_text()
            return "\n".join(source_block(source, marker) + ";" for marker in markers)

        production = "\n".join([
            blocks("BootstrapFoundation", "window.__myWallpaperIsMediaPlayAbortError =",
                   "window.__myWallpaperIsOptionalAudioPlayError =", "window.__myWallpaperWrapMediaPlayPromise =",
                   "window.wallpaperRegisterAudioStream ="),
            source_block((host / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapResourceRewriting.swift").read_text(),
                         "const wallpaperHasAssignedMediaProvider =") + ")();",
            early_media_methods((host / "DedicatedWebWallpaperHostCompatibilityScript+InteractionAndRuntimeMedia.swift").read_text()),
            "window.parserPlay = HTMLMediaElement.prototype.play;",
            "window.parserMedia = new HTMLMediaElement(); window.parserMedia.pause();",
            "wallpaperMediaObserversReady = true;",
            blocks("MediaObservers", "if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.play",
                   "if (typeof HTMLMediaElement !== 'undefined' && typeof HTMLMediaElement.prototype.pause"),
            host_pause_script((host / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()),
        ])
        script = r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
const nativeTerminal = new WeakSet();
class Media {
  src = 'music.mp3'; paused = false; plays = 0; pauses = 0; pauseEvents = 0;
  get ended() { return nativeTerminal.has(this); }
  play() {
    this.plays++;
    if (this.reject) return Promise.reject(this.reject);
    this.paused = false;
    return Promise.resolve();
  }
  pause() { this.pauses++; if (!this.paused) this.pauseEvents++; this.paused = true; }
}
const nodes = [], errors = [];
const page = { HTMLMediaElement: Media, playbackStateListeners: [], audioContextInstances: [], audioStreams: new Set(),
  wallpaperMediaVolumeRecord: () => null, prepareWallpaperMediaPlayback() {},
  hostLogger: {post(type) { if (type.endsWith('.error')) errors.push(type); }},
  document: {querySelectorAll: () => nodes} };
page.window = page;
vm.runInNewContext(PRODUCTION, page);
const set = page.__myWallpaperSetPaused;
const keep = new Media(), byHook = new Media(), later = new Media(), again = new Media();
nodes.push(page.parserMedia);
set(true); set(false);
assert.equal(page.parserMedia.plays, 0, 'an early authored pause survives DOM readiness and host resume');
page.parserPlay.call(page.parserMedia);
set(true); set(false);
assert.equal(page.parserMedia.plays, 2, 'the saved parser method clears only the earlier pause');
nodes.pop();
nodes.push(keep, byHook, again);
page.wallpaperRegisterAudioStream(again); page.wallpaperRegisterAudioStream(again);
page.__myWallpaperApplyInitialPausedState(false);
assert.equal(again.plays, 0);
later.pause();
page.wallpaperRegisterAudioStream(later);
set(true);
assert.equal(keep.paused, true);
keep.pause();
assert.equal(keep.pauseEvents, 1, 'an explicit pause on an already paused node has no new DOM event');
page.wallpaperPropertyListener = {setPaused(value) { if (!value) byHook.pause(); }};
later.play(); // Native output is separately gated until the host grants it.
nodes.splice(0, 1); nodes.push(keep);
set(false);
assert.equal(keep.plays, 0, 'author pause while held must survive removal and reinsertion');
assert.equal(byHook.plays, 0, 'author pause in the resume callback takes priority');
assert.equal(later.plays, 2, 'updated play intent still gets a host resume on a detached registered node');
assert.deepEqual([again.pauses, again.plays], [1, 1], 'one host operation per node, not per registration');
page.wallpaperPropertyListener = null;
const peer = new Media(), replacement = new Media(), absent = new Media();
nodes.push(absent, peer);
set(true); set(true);
nodes.splice(nodes.indexOf(absent), 1, replacement);
const wrapped = peer.pause;
peer.pause = function() { return wrapped.call(this); };
peer.pause();
set(false);
assert.deepEqual([keep.plays, byHook.plays, peer.plays, again.plays, absent.plays, replacement.plays], [0, 0, 0, 2, 0, 1]);
const completed = new Media(), ready = new Media();
nativeTerminal.add(completed);
completed.paused = true;
let endedReads = 0;
Object.defineProperty(completed, 'ended', {get() { endedReads++; return false; }});
Object.defineProperty(ready, 'ended', {get() { endedReads++; throw Error('author getter'); }});
nodes.push(completed);
page.wallpaperRegisterAudioStream(completed);
page.wallpaperRegisterAudioStream(ready);
set(true); set(false);
assert.deepEqual([completed.plays, ready.plays, endedReads], [0, 1, 0],
 'native terminal state, not the authored property, prevents an automatic rewind');
nativeTerminal.delete(completed); // A seek or source change is not a lasting ban.
set(true); set(false);
assert.deepEqual([completed.plays, ready.plays, endedReads], [1, 2, 0]);
nodes.splice(nodes.indexOf(completed), 1);
const denied = new Media(), aborted = new Media(), next = new Media();
denied.reject = new Error('denied');
aborted.reject = {name: 'AbortError'};
nodes.push(denied, aborted, next);
set(true); set(false);
denied.pause();
setImmediate(() => {
  assert.deepEqual(errors, ['media.play.error']);
  assert.equal(next.plays, 1, 'a rejected play must not block another node');
  denied.reject = null;
  set(true); set(false);
  assert.equal(denied.plays, 1, 'rejection must not clear a later explicit pause');
  assert.equal(next.plays, 2);
  console.log('media-intent-pass');
});
'''.replace('PRODUCTION', json.dumps(production))
        result = subprocess.run(["node", "--unhandled-rejections=strict", "-e", script],
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), "media-intent-pass")

    def test_real_scheduler_clock_remaining_time_and_cancellation(self):
        host = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"
        source = (host / "WebWallpaperPlaybackScript.swift").read_text()
        production = source.split('let webWallpaperPlaybackScript = #"""', 1)[1].rsplit('"""#', 1)[0]
        bridge = (host / "DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
        plugins = (host / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapPlugins.swift").read_text()
        policy = early_media_methods((host / "DedicatedWebWallpaperHostCompatibilityScript+InteractionAndRuntimeMedia.swift").read_text())
        policy += host_pause_script(bridge)
        policy += "\n" + source_block(plugins, "window.wallpaperSetPaused =")
        fixture = r'''
const vm = require('node:vm'), assert = require('node:assert/strict');
function page(initialPaused = false) {
  let clock = 0, clockCalls = 0, nativeID = 1000;
  const timers = new Map(), frames = new Map();
  class Animation {
    playState = 'running';
    pause() { this.playState = 'paused'; }
    play() { this.playState = 'running'; }
  }
  class Element { animate() { return new Animation(); } }
  const visibleAnimations = [];
  const context = {
    CustomEvent: class {}, dispatchEvent() {}, Animation, Element, CSSAnimation: class extends Animation {}, ShadowRoot: class {},
    MutationObserver: class { observe() {} disconnect() {} },
    performance: { now() { clockCalls++; return clock; } },
    document: { head: { appendChild() {} }, querySelectorAll() { return []; },
      createElement() { return { setAttribute() {}, remove() {} }; },
      addEventListener() {}, getAnimations() { return visibleAnimations; } },
    requestAnimationFrame(callback) { const id = ++nativeID; frames.set(id, callback); return id; },
    cancelAnimationFrame(id) { frames.delete(id); },
    setTimeout(callback, delay) {
      const id = ++nativeID; timers.set(id, { callback, deadline: clock + delay }); return id;
    },
    clearTimeout(id) { timers.delete(id); },
    frames: [], addEventListener() {}
  };
  context.window = context; context.parent = context;
  vm.createContext(context);
  vm.runInContext(PRODUCTION.replace('__MWX_INITIAL_PAUSED__', String(initialPaused)), context);
  vm.runInContext('const playbackStateListeners = [], audioContextInstances = [], audioStreams = []; const hostLogger = null;\n'
    + POLICY, context);
  const advance = milliseconds => {
    const target = clock + milliseconds;
    let deliveries = 0;
    while (true) {
      const next = [...timers].filter(([, timer]) => timer.deadline <= target)
        .sort((left, right) => left[1].deadline - right[1].deadline)[0];
      if (!next) break;
      assert.ok(++deliveries < 1000, 'native timer fixture must not loop forever');
      timers.delete(next[0]); clock = next[1].deadline; next[1].callback();
    }
    clock = target;
  };
  return { context, timers, frames, visibleAnimations, advance, clock: () => clock, clockCalls: () => clockCalls,
    remaining: () => [...timers.values()].map(timer => timer.deadline - clock).sort((a,b) => a-b),
    frame(stamp) { const next = frames.entries().next().value; assert.ok(next); frames.delete(next[0]); next[1](stamp); },
    pause: value => context.__myWallpaperSetPagePaused(value) };
}

const raf = page(), stamps = [];
assert.equal(raf.clockCalls(), 0);
function tick(stamp) {
  stamps.push(stamp);
  if (stamps.length < 3) raf.context.requestAnimationFrame(tick);
}
raf.context.requestAnimationFrame(tick);
assert.equal(raf.clockCalls(), 0, 'requestAnimationFrame does not compute a timer age');
for (const stamp of [16, 32, 48]) raf.frame(stamp);
assert.deepEqual(stamps, [16, 32, 48]);
assert.equal(raf.clockCalls(), 0, 'recurrent frames receive native stamps and never sample timer age');
const cancelledRAF = raf.context.requestAnimationFrame(() => assert.fail('cancelled RAF fired'));
const beforeCancel = raf.clockCalls();
raf.context.cancelAnimationFrame(String(cancelledRAF));
assert.equal(raf.frames.size, 0);
assert.equal(raf.clockCalls(), beforeCancel, 'cancellation does not sample a clock');

const timer = page(), delivered = [];
timer.context.setTimeout(value => delivered.push([value, timer.clock()]), 100, 'original');
assert.equal(timer.clockCalls(), 1);
timer.advance(30); timer.pause(true);
assert.equal(timer.clockCalls(), 2, 'pause consumes the actual arm time once');
timer.pause(true);
assert.equal(timer.clockCalls(), 2, 'repeated pause cannot subtract elapsed time twice');
timer.advance(10000);
assert.deepEqual(delivered, [], 'elapsed wall time while paused cannot complete author work');
timer.context.setTimeout(value => delivered.push([value, timer.clock()]), 40, 'paused-new');
const cancelledTimer = timer.context.setTimeout(() => assert.fail('cancelled held timer fired'), 5);
timer.context.clearInterval(String(cancelledTimer));
assert.equal(timer.clockCalls(), 2, 'work created while paused has no scheduling timestamp yet');
timer.pause(false);
assert.equal(timer.clockCalls(), 4, 'resume arms the original and newly created timer exactly once');
assert.deepEqual(timer.remaining(), [40, 70], '100ms timer paused after 30ms retains 70ms');
timer.advance(39); assert.deepEqual(delivered, []);
timer.advance(1); assert.deepEqual(delivered, [['paused-new', 10070]]);
timer.advance(29); assert.equal(delivered.length, 1);
timer.advance(1); assert.deepEqual(delivered, [['paused-new', 10070], ['original', 10100]]);
assert.equal(timer.timers.size, 0);
assert.equal(timer.clockCalls(), 4);

const interval = page(), ticks = [];
let intervalID = interval.context.setInterval(() => {
  ticks.push(interval.clock());
  if (ticks.length === 3) interval.context.clearTimeout(String(intervalID));
}, 50);
interval.advance(20); interval.pause(true); interval.advance(500); interval.pause(false);
assert.deepEqual(interval.remaining(), [30]);
interval.advance(29); assert.deepEqual(ticks, []);
interval.advance(1); interval.advance(100);
assert.deepEqual(ticks, [550, 600, 650], 'resume preserves the first remainder then the authored interval delay');
assert.equal(interval.clockCalls(), 5, 'initial arm, pause, resume and two interval rearms each read once');
assert.equal(interval.timers.size, 0, 'cancel inside an interval callback must prevent its next arm');

const held = page(true), heldCalls = [];
held.context.requestAnimationFrame(stamp => heldCalls.push(['raf', stamp]));
held.context.setTimeout(() => heldCalls.push(['timer']), 25);
assert.equal(held.clockCalls(), 0, 'initially paused work never captures an unused initial clock');
held.advance(1000); assert.deepEqual(heldCalls, []);
held.pause(false);
assert.equal(held.clockCalls(), 1, 'resuming mixed work samples only its one actual timer');
held.frame(1001); held.advance(25);
assert.deepEqual(heldCalls, [['raf', 1001], ['timer']]);
assert.equal(held.timers.size, 0);
const mixed = page(), ordered = [];
mixed.context.requestAnimationFrame(stamp => ordered.push(['raf', stamp]));
mixed.context.setTimeout(() => ordered.push(['timer', mixed.clock()]), 100);
const removedFrame = mixed.context.requestAnimationFrame(() => assert.fail('cancelled held frame fired'));
const removedTimer = mixed.context.setTimeout(() => assert.fail('cancelled timer fired'), 5);
mixed.context.cancelAnimationFrame(String(removedTimer));
mixed.advance(10); mixed.pause(true);
mixed.context.clearTimeout(String(removedFrame));
assert.equal(mixed.clockCalls(), 3, 'two timer arms plus a pause sample for the one live timer');
mixed.advance(150); mixed.pause(false);
assert.equal(mixed.clockCalls(), 4, 'a remaining RAF and a timer sample only once on resume');
mixed.frame(220); mixed.advance(90);
assert.deepEqual(ordered, [['raf', 220], ['timer', 250]]);

for (const mode of ['roundtrip', 'self-clear', 'stay-held', 'throws']) {
  const active = page(), seen = [];
  const authorPause = active.context.wallpaperSetPaused;
  const id = active.context.setInterval(() => {
    seen.push(['interval', active.clock()]);
    if (seen.length !== 1) return;
    authorPause(true);
    if (mode !== 'stay-held') authorPause(false);
    if (mode === 'self-clear') active.context.clearTimeout(String(id));
    if (mode === 'throws') throw Error('author exception');
  }, 50);
  // A same-deadline, independently scheduled timer must keep its own place.
  active.context.setTimeout(() => seen.push(['sibling', active.clock()]), 100);
  if (mode === 'throws') assert.throws(() => active.advance(50), /author exception/);
  else active.advance(50);
  assert.deepEqual(active.remaining(), mode === 'stay-held' ? [1000] : mode === 'self-clear' ? [50] : [50, 50], mode);
  if (mode === 'stay-held') {
    active.advance(200);
    assert.deepEqual(seen, [['interval', 50]]);
    authorPause(false);
  }
  active.advance(50);
  const secondDeadline = mode === 'stay-held' ? 300 : 100;
  const expected = [['interval', 50]];
  if (mode === 'stay-held') expected.push(['interval', secondDeadline]);
  expected.push(['sibling', secondDeadline]);
  if (mode === 'roundtrip' || mode === 'throws') expected.push(['interval', secondDeadline]);
  assert.deepEqual(seen, expected, mode);
  active.context.clearInterval(id);
  active.advance(200);
  assert.deepEqual(seen, expected, mode + ' after clear');
  assert.equal(active.timers.size, 0);
}

const duringResume = page(), resumeTimes = [];
const animation = new duringResume.context.Animation();
animation.playState = 'running';
animation.play = () => {
  animation.playState = 'running';
  duringResume.context.setTimeout(() => resumeTimes.push(['timer', duringResume.clock()]), 35);
  duringResume.context.requestAnimationFrame(stamp => resumeTimes.push(['frame', stamp]));
};
duringResume.context.document.getAnimations = () => [animation];
duringResume.pause(true);
duringResume.pause(false);
assert.deepEqual(duringResume.remaining(), [35], 'a timer started during animation resume is already armed');
assert.equal(duringResume.frames.size, 1, 'a frame requested during animation resume is already armed');
duringResume.frame(16);
duringResume.advance(100);
assert.deepEqual(resumeTimes, [['frame', 16], ['timer', 35]]);

const partial = page(), partialTicks = [];
const partialID = partial.context.setInterval(() => {
  partialTicks.push(partial.clock());
  if (partialTicks.length === 1) {
    partial.context.wallpaperSetPaused(true);
    partial.context.wallpaperSetPaused(false);
  }
}, 50);
partial.advance(20); partial.pause(true); partial.advance(100); partial.pause(false);
partial.advance(30);
assert.deepEqual(partialTicks, [150]);
assert.deepEqual(partial.remaining(), [50], 'a running interval consumes its previous resume remainder only once');
partial.advance(50);
assert.deepEqual(partialTicks, [150, 200]);
partial.context.clearInterval(partialID);

const callable = page(true), observed = [];
callable.context.observeCallable = (name, correctReceiver, ...args) =>
  observed.push([name, correctReceiver, ...args]);
vm.runInContext([
  "const capturedApply = Reflect.apply;",
  "function failLookup() { throw new Error('callable property is not native dispatch'); }",
  "function frame(stamp) { observeCallable('raf', this === window, stamp); }",
  "Object.defineProperty(frame, 'call', {get: failLookup});",
  "function timer(a, b) { observeCallable('timer', this === window, a, b); }",
  "Object.defineProperty(timer, 'apply', {get: failLookup});",
  "const proxy = new Proxy(timer, {",
  "  get() { failLookup(); },",
  "  apply(target, receiver, argumentsList) {",
  "    observeCallable('proxy', receiver === window, argumentsList.length);",
  "    return capturedApply(target, receiver, argumentsList);",
  "  }",
  "});",
  "let count = 0;",
  "function repeat(value) {",
  "  observeCallable('interval', this === window, value);",
  "  if (++count === 2) clearTimeout(interval);",
  "}",
  "Object.defineProperty(repeat, 'apply', {get: failLookup});",
  "requestAnimationFrame(frame);",
  "setTimeout(proxy, 10, 'value', 7);",
  "const interval = setInterval(repeat, 20, 'tick');",
  "const removed = setTimeout(() => observeCallable('cancelled', false), 3);",
  "clearInterval(removed);",
  "Reflect.apply = failLookup;",
].join("\n"), callable.context);
callable.advance(200);
assert.deepEqual(observed, [], 'held callbacks never run while awaiting resume');
callable.pause(false);
callable.frame(123);
callable.advance(40);
assert.deepEqual(observed, [
  ['raf', true, 123], ['proxy', true, 2], ['timer', true, 'value', 7],
  ['interval', true, 'tick'], ['interval', true, 'tick']
], 'callables keep the Window receiver and actual callback args without reading call or apply');
assert.equal(callable.timers.size, 0, 'cancellation and self-cancellation are unchanged');

const animations = page();
const firstAnimation = new animations.context.Animation();
const healthyAnimation = new animations.context.Animation();
const authorHeld = new animations.context.Animation();
authorHeld.pause();
animations.visibleAnimations.push(firstAnimation, healthyAnimation, authorHeld);
animations.pause(true);
let failures = 0, healthyPlays = 0, timerCalls = 0, frameCalls = 0;
firstAnimation.play = () => { ++failures; throw new Error('one animation cannot play'); };
healthyAnimation.play = () => { ++healthyPlays; healthyAnimation.playState = 'running'; };
animations.context.setTimeout(() => ++timerCalls, 0);
animations.context.requestAnimationFrame(() => ++frameCalls);
assert.doesNotThrow(() => animations.pause(false));
animations.advance(1);
animations.frame(123);
assert.deepEqual([failures, healthyPlays, timerCalls, frameCalls], [1,1,1,1]);
assert.deepEqual(animations.visibleAnimations.map(a => a.playState), ['paused','running','paused']);

for (const nested of [false, true]) {
  const freeze = page();
  const first = new freeze.context.Animation();
  const healthy = new freeze.context.Animation();
  const authorHeld = new freeze.context.Animation();
  authorHeld.pause();
  let reads = 0, callbacks = 0;
  Object.defineProperty(first, 'playState', {
    configurable: true,
    get() {
      if (++reads === 1 && nested) freeze.pause(false);
      if (!nested) throw Error('author state getter failed');
      return 'running';
    }
  });
  freeze.visibleAnimations.push(first, healthy, authorHeld);
  freeze.context.setTimeout(() => ++callbacks, 0);
  assert.doesNotThrow(() => freeze.pause(true));
  assert.equal(healthy.playState, nested ? 'running' : 'paused');
  assert.equal(authorHeld.playState, 'paused');
  assert.equal(reads, 1, 'no discarded freeze work after a synchronous resume');
  if (!nested) {
    freeze.advance(40);
    assert.equal(callbacks, 0, 'healthy timer remains paused');
    freeze.pause(false);
  }
  freeze.advance(1);
  assert.equal(callbacks, 1);
  assert.equal(healthy.playState, 'running');
  assert.equal(authorHeld.playState, 'paused');
}

for (const throws of [false,true]) {
  const nextFreeze = page();
  const reentrantAnimation = new nextFreeze.context.Animation();
  const nextAnimation = new nextFreeze.context.Animation();
  nextFreeze.visibleAnimations.push(reentrantAnimation, nextAnimation);
  nextFreeze.pause(true);
  let attempts = 0, laterCalls = 0, stillHeld = 0;
  reentrantAnimation.play = () => {
    if (++attempts === 1) {
      nextFreeze.pause(true);
      if (throws) throw new Error('author synchronously requested a newer freeze');
      return;
    }
    reentrantAnimation.playState = 'running';
  };
  nextAnimation.play = () => { ++laterCalls; nextAnimation.playState = 'running'; };
  nextFreeze.context.setTimeout(() => ++stillHeld, 0);
  nextFreeze.pause(false);
  nextFreeze.advance(50);
  assert.deepEqual([attempts, laterCalls, stillHeld], [1,0,0], 'hold the newer freeze and its work');
  nextFreeze.pause(false);
  nextFreeze.advance(1);
  assert.deepEqual([attempts, laterCalls, stillHeld], [2,1,1]);
  assert.deepEqual(nextFreeze.visibleAnimations.map(a => a.playState), ['running','running']);
}

console.log('web-scheduler-clock-and-pause-pass');
'''.replace("PRODUCTION", json.dumps(production)).replace("POLICY", json.dumps(policy))
        result = subprocess.run(["node", "-e", fixture], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("web-scheduler-clock-and-pause-pass", result.stdout)

    def test_native_media_gate_reentrant_policy_and_navigation(self):
        gate = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebMediaPlaybackGate.swift"
        fixture = ROOT / "script/tests/fixtures/web/WebMediaPlaybackGateChecks.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-native-media-gate-") as directory:
            output = Path(directory) / "harness"
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    compiled = subprocess.run(["swiftc", "-swift-version", "6", mode,
                        "-parse-as-library", str(gate), str(fixture), "-o", str(output)],
                        capture_output=True, text=True, timeout=45)
                    self.assertEqual(compiled.returncode, 0, compiled.stderr)
                    result = subprocess.run([str(output)], capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("web-native-media-policy-pass", result.stdout)

    def test_real_webkit_pause_resume(self):
        with tempfile.TemporaryDirectory(prefix="mwx-webkit-pause-") as directory:
            path = Path(directory)
            host = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"
            adapter = method((host / "WebWallpaperHostTypes.swift").read_text(), "static func webCompatibilityScript(")
            adapter += "\n" + method((host / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text(), "func applyPausedState(")
            # D5：applyPausedState 经推送投递面送达，投递面与序号包装随提取（拆分
            # 后从 FrameReply.swift 提取，sequencedPushScript 已放宽 internal）；
            # 属性推送断言同步改走 adapter.applyProperties 定向投递。
            adapter += "\n" + method((host / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text(), "func deliverStatePush(")
            adapter += "\n" + method((host / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text(), "func sequencedPushScript(")
            adapter += "\n" + method((host / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text(), "func applyProperties(")
            audio = io.BytesIO()
            with wave.open(audio, "wb") as wav:
                wav.setnchannels(1); wav.setsampwidth(1); wav.setframerate(8000)
                wav.writeframes(bytes([128]) * 24000)
            harness = HARNESS.replace("// ADAPTER_METHODS", adapter).replace("__MEDIA__", base64.b64encode(audio.getvalue()).decode())
            (path / "Harness.swift").write_text(harness)
            source = host / "WebWallpaperPlaybackScript.swift"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "DEBUG", str(source), str(host / "WebMediaPlaybackGate.swift"),
                *map(str, sorted(host.glob("DedicatedWebWallpaperHostCompatibilityScript+*.swift"))),
                str(host.parent / "Support/WebWallpaperCSSImportTransformer.swift"),
                str(host.parent / "Support/WebWallpaperTextMatching.swift"),
                str(path / "Harness.swift"), "-o", str(path / "harness")],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(path / "harness")], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("webkit-pause-pass", result.stdout)
            self.assertIn("webkit-media-rate-source-pass", result.stdout)
            self.assertIn("webkit-ended-media-stays-ended-pass", result.stdout)
            self.assertIn("webkit-parser-media-intent-pass", result.stdout)


if __name__ == "__main__":
    unittest.main()
