"""Run the production spectrum payload and delivery with delayed WebKit replies."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

HARNESS = r'''
import Foundation

struct SystemMediaSnapshot {}
@MainActor final class WKFrameInfo {
    let id: Int
    init(_ id: Int) { self.id = id }
}
enum WKContentWorld { case page }
@MainActor final class WKWebView {
    struct Delivery {
        let script: String
        let frame: WKFrameInfo
        let finish: (Result<Any?, Error>) -> Void
    }
    var sent: [Delivery] = []
    var pending: [Delivery] = []
    func evaluateJavaScript(_ script: String, in frame: WKFrameInfo, in world: WKContentWorld,
                            completionHandler: @escaping (Result<Any?, Error>) -> Void) {
        let delivery = Delivery(script: script, frame: frame, finish: completionHandler)
        sent.append(delivery)
        pending.append(delivery)
    }
    func finish(_ frameID: Int) {
        let index = pending.firstIndex { $0.frame.id == frameID }!
        pending.remove(at: index).finish(.success(nil))
    }
}

@MainActor var formattedValueCount = 0
@MainActor var formattingCalls = 0
@MainActor func recordSpectrum(format: String, arguments: [CVarArg]) -> String {
    // Reject a reintroduced batch before reaching platform-dependent Foundation.
    precondition(arguments.count == 1, "format exactly one spectrum bin per Foundation call")
    formattingCalls += 1
    formattedValueCount += 1
    return String(format: format, arguments: arguments)
}
@MainActor func recordSpectrum(format: String, _ value: Float) -> String {
    formattingCalls += 1
    formattedValueCount += 1
    return String(format: format, value)
}

// PRODUCTION_TYPES

@MainActor final class Adapter {
    let frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    var subscriptionRefreshes = 0
    func refreshSystemMediaSubscription() { subscriptionRefreshes += 1 }
    func refreshAudioSpectrumDemand() {}
    // PRODUCTION_METHODS
}

@main struct SpectrumDeliveryChecks {
    @MainActor static func expect(_ condition: @autoclosure () -> Bool, _ reason: String) {
        precondition(condition(), reason)
    }
    @MainActor static func settle() async {
        for _ in 0..<8 { await Task.yield() }
    }
    @MainActor static func expectedScalarCalls(_ levels: [Float]) -> Int {
        var previous: UInt32?
        return levels.reduce(into: 0) { count, value in
            let bits = value.bitPattern
            if bits != 0 && previous != bits { count += 1 }
            previous = bits
        }
    }
    @MainActor static func checkBridgeLiterals() {
        let path = "A\\B\"C\r\n\u{2028}\u{2029}"
        let quoted = #""A\\B\"C\r\n\u2028\u2029""#
        let title = "图集 🌿\tCafé/e\u{301} — 1"
        let expected = "[\"\",\"" + title + "\"," + quoted + "," + quoted + "]"
        expect(WebWallpaperHostSupport.javaScriptQuotedString(path).utf8.elementsEqual(quoted.utf8),
               "retain the six ordered escapes for individual frame values")
        let ascii = String(repeating: "A\\B\"C /&", count: 30)
        expect(WebWallpaperHostSupport.javaScriptQuotedString(ascii).utf8.elementsEqual(
            ("\"" + String(repeating: "A\\\\B\\\"C /&", count: 30) + "\"").utf8),
            "ASCII backslash and quote escape in one buffer without changing bytes")
        let unicode = "\u{2028}\u{20E3}e\u{301}\"\u{301} 🎵\n"
        let original = unicode.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        expect(WebWallpaperHostSupport.javaScriptQuotedString(unicode).utf8.elementsEqual(("\"" + original + "\"").utf8),
               "Unicode combining behavior remains the same as Foundation at the host")
        expect(WebWallpaperHostSupport.javaScriptArrayLiteral(from: []) == "[]", "no phantom empty path")
        expect(WebWallpaperHostSupport.javaScriptArrayLiteral(from: [""]) == "[\"\"]", "one empty path")
        let files = WebWallpaperHostSupport.javaScriptArrayLiteral(from: ["", title, path, path])
        expect(files.utf8.elementsEqual(expected.utf8), "keep directory order, spelling, escapes and duplicates")
    }
    @MainActor static func checkRegistryLifetime() {
        let registry = WebWallpaperFrameEndpointRegistry()
        let first = WKWebView(), second = WKWebView()
        let entries = (0..<WebWallpaperFrameEndpointRegistry.endpointCapacityPerWebView).map { id in
            registry.register(documentNonce: String(id), frameInfo: WKFrameInfo(id), in: first)!
        }
        let before = registry.endpoints(in: first)
        let retained = entries.last!
        expect(registry.register(documentNonce: "overflow", frameInfo: WKFrameInfo(500), in: first) == nil,
               "full view refuses new registration")
        expect(registry.register(documentNonce: retained.documentNonce, frameInfo: WKFrameInfo(501), in: first) === retained
                   && retained.routingGeneration == 1 && retained.frameInfo.id == 501,
               "a repeated document keeps its token but renews its route at capacity")
        let sibling = registry.register(documentNonce: retained.documentNonce, frameInfo: WKFrameInfo(502), in: second)!
        for endpoint in before { registry.revoke(token: endpoint.token, in: first) }
        expect(before.count == entries.count && registry.endpoints(in: first).isEmpty
                   && registry.hasAnyEndpoints && registry.contains(sibling, in: second),
               "revocation while iterating is isolated to the original view")
        let next = registry.register(documentNonce: retained.documentNonce, frameInfo: WKFrameInfo(503), in: first)!
        registry.revoke(token: retained.token, in: first)
        expect(!registry.contains(retained, in: first) && registry.contains(next, in: first),
               "the previous token cannot retire a new registration")
        registry.revokeAll(in: first)
        registry.revoke(token: sibling.token, in: second)
        expect(!registry.hasAnyEndpoints, "the last revocation empties the registry")
    }
    @MainActor static func checkLateReplyLifetime() async {
        var host: Adapter? = Adapter()
        var view: WKWebView? = WKWebView()
        var endpoint = host!.frameEndpointRegistry.register(
            documentNonce: "discarded", frameInfo: WKFrameInfo(30), in: view!
        )
        endpoint?.audioDemandActive = true
        host!.pushAudioSpectrum(WebWallpaperSpectrumPush([0.2]), to: view!)
        var latest: WebWallpaperSpectrumPush? = WebWallpaperSpectrumPush([0.7])
        host!.pushAudioSpectrum(latest!, to: view!)
        weak var goneLatest = latest
        weak var goneEndpoint = endpoint
        weak var goneView = view
        weak var goneHost = host
        let late = view!.pending.removeFirst().finish
        view!.sent.removeAll()
        host!.frameEndpointRegistry.revokeAll(in: view!)
        latest = nil
        endpoint = nil
        view = nil
        host = nil
        expect(goneView == nil && goneHost == nil && goneEndpoint == nil && goneLatest == nil,
               "a delayed WebKit spectrum reply must not keep a retired view, host or queued spectrum alive")
        late(.success(nil))
        await settle()
        expect(goneView == nil && goneHost == nil && goneEndpoint == nil && goneLatest == nil,
               "delayed completion cannot restore retired ownership")
    }

    @MainActor static func main() async {
        checkRegistryLifetime()
        checkBridgeLiterals()
        let adapter = Adapter(), first = WKWebView(), second = WKWebView()
        let endpoint1 = adapter.frameEndpointRegistry.register(documentNonce: "one", frameInfo: WKFrameInfo(1), in: first)!
        let endpoint2 = adapter.frameEndpointRegistry.register(documentNonce: "two", frameInfo: WKFrameInfo(2), in: first)!
        let endpoint3 = adapter.frameEndpointRegistry.register(documentNonce: "three", frameInfo: WKFrameInfo(3), in: second)!
        for endpoint in [endpoint1, endpoint2, endpoint3] { endpoint.audioDemandActive = true }
        let passive = adapter.frameEndpointRegistry.register(documentNonce: "passive", frameInfo: WKFrameInfo(6), in: first)!
        let levels = (0..<128).map { Float($0) / 127 }
        let expectedBody = "window.__myWallpaperPushAudioSpectrum(["
            + levels.map { String(format: "%.6f", $0) }.joined(separator: ",") + "]);"
        let initial = WebWallpaperSpectrumPush(levels)
        expect(formattedValueCount == 0, "constructing a push must not format its values")
        adapter.pushAudioSpectrum(initial, to: first)
        adapter.pushAudioSpectrum(initial, to: second)
        expect(formattedValueCount == 127 && formattingCalls == 127, "all endpoints/screens share one safe formatting pass; positive zero is literal")
        expect(passive.pushSequence == 0, "a registered frame without audio demand receives no periodic push")
        expect(first.sent.count == 2 && second.sent.count == 1, "every endpoint receives the push")
        for delivery in first.sent + second.sent {
            expect(delivery.script.contains(expectedBody), "retain exact six-decimal values")
            expect(delivery.script.contains("const sequence = 1;"), "endpoint sequence starts independently")
        }
        let superseded = WebWallpaperSpectrumPush(Array(repeating: 0.75, count: 128))
        let silence = WebWallpaperSpectrumPush(Array(repeating: 0, count: 128))
        for view in [first, second] {
            adapter.pushAudioSpectrum(superseded, to: view)
            adapter.pushAudioSpectrum(silence, to: view)
        }
        expect(formattedValueCount == 127, "all-busy endpoints retain latest values without formatting")
        _ = endpoint1.advancePushSequence() // An ordered control advances this document only.
        first.finish(1)
        await settle()
        expect(first.sent.count == 3 && formattedValueCount == 127, "first available endpoint delivers exact silence without Foundation formatting")
        expect(first.sent.last!.script.contains("const sequence = 3;"), "a spectrum cannot reuse the prior control sequence")
        expect(first.sent.last!.script.contains(silence.scriptBody()), "pending silence replaces superseded values")
        first.finish(2)
        second.finish(3)
        await settle()
        expect(first.sent.count == 4 && second.sent.count == 2, "both slower endpoints receive latest silence")
        expect(formattedValueCount == 127 && formattingCalls == 127, "delayed deliveries reuse the already prepared body")
        expect(endpoint2.pushSequence == 2 && endpoint3.pushSequence == 2, "other documents keep their own sequences")

        let afterNavigation = WebWallpaperSpectrumPush(levels)
        adapter.pushAudioSpectrum(afterNavigation, to: first)
        let beforeRevoke = first.sent.count
        adapter.frameEndpointRegistry.revokeAll(in: first)
        let replacement = adapter.frameEndpointRegistry.register(documentNonce: "replacement", frameInfo: WKFrameInfo(5), in: first)!
        replacement.audioDemandActive = true
        let retiredMaximum = max(endpoint1.pushSequence, endpoint2.pushSequence)
        expect(replacement.pushSequence == retiredMaximum, "new route must start past all retired pushes")
        let replacementInitial = WebWallpaperSpectrumPush(Array(repeating: 0.5, count: 128))
        adapter.pushAudioSpectrum(replacementInitial, to: first)
        adapter.pushAudioSpectrum(silence, to: first)
        expect(first.sent.count == beforeRevoke + 1 && formattedValueCount == 128,
               "a new endpoint in the same view accepts its own initial push")
        first.finish(1)
        first.finish(2)
        await settle()
        expect(first.sent.count == beforeRevoke + 1, "retired document completions must not flush pending values")
        expect(formattedValueCount == 128, "retired documents must not prepare their pending body")
        expect(replacement.isSpectrumDeliveryInFlight && replacement.pendingSpectrumPush != nil,
               "retired completions cannot clear the current endpoint's in-flight or pending state")
        first.finish(5)
        await settle()
        expect(first.sent.count == beforeRevoke + 2 && first.sent.last!.script.contains(silence.scriptBody()),
               "the current endpoint still flushes its own latest values")
        expect(replacement.pushSequence == retiredMaximum + 2 && formattedValueCount == 128,
               "current endpoint sequence and shared prepared body remain independent")
        adapter.frameEndpointRegistry.revokeAll(in: first)
        let beforeExpired = first.sent.count
        let expired = adapter.frameEndpointRegistry.register(documentNonce: "expired", frameInfo: WKFrameInfo(4), in: first)!
        expired.leaseExpiresAt = 0
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush(levels), to: first)
        expect(adapter.frameEndpointRegistry.endpoints(in: first).isEmpty, "expired endpoints are revoked")
        expect(adapter.subscriptionRefreshes == 1, "lease revocation refreshes current media demand")
        expect(first.sent.count == beforeExpired, "expired endpoint receives no new spectrum")
        let disabled = adapter.frameEndpointRegistry.register(documentNonce: "disabled", frameInfo: WKFrameInfo(7), in: first)!
        disabled.audioDemandActive = true
        adapter.pushAudioSpectrum(WebWallpaperSpectrumPush(levels), to: first)
        adapter.pushAudioSpectrum(silence, to: first)
        let beforeDisabledReply = first.sent.count
        disabled.audioDemandActive = false
        first.finish(7)
        await settle()
        expect(first.sent.count == beforeDisabledReply && disabled.pendingSpectrumPush == nil,
               "an old completion cannot flush a document whose audio demand was withdrawn")
        let edges: [Float] = [-0.0, .leastNonzeroMagnitude, 1 / 128, 3 / 128, -1.25, 1.5, .greatestFiniteMagnitude]
        for count in [0, 1, 127, 128, 129] {
            let values = (0..<count).map { edges[$0 % edges.count] }
            let expected = "window.__myWallpaperPushAudioSpectrum(["
                + values.map { String(format: "%.6f", $0) }.joined(separator: ",") + "]);"
            let prior = formattedValueCount
            let body = WebWallpaperSpectrumPush(values).scriptBody()
            expect(body.utf8.elementsEqual(expected.utf8) && formattedValueCount - prior == expectedScalarCalls(values),
                   "fixed precision, sign, order and non-frame lengths must match individual conversions")
        }
        let signedRuns: [Float] = [0, 0, -0.0, -0.0, 0, 0.125, 0.125, 0, 0.125, 0.125]
        let scalarBeforeSigned = formattedValueCount
        let exactSigned = signedRuns.map { String(format: "%.6f", $0) }.joined(separator: ",")
        expect(WebWallpaperSpectrumPush(signedRuns).arrayLiteral().utf8.elementsEqual(("[" + exactSigned + "]").utf8)
               && formattedValueCount - scalarBeforeSigned == 3,
               "negative zero is not the positive-zero literal; duplicate runs stay exact")
        for length in [0, 127, 128, 129] {
            let values = (0..<length).map { edges[$0 % edges.count] }
            let expected = "[" + values.map { String(format: "%.6f", $0) }.joined(separator: ",") + "]"
            let initial = formattedValueCount
            let liveFirst = WebWallpaperSpectrumPush(values)
            let liveBody = liveFirst.scriptBody()
            let replayFirst = WebWallpaperSpectrumPush(values)
            expect(liveFirst.arrayLiteral().utf8.elementsEqual(expected.utf8), "live-to-replay preserves literal")
            expect(replayFirst.arrayLiteral().utf8.elementsEqual(expected.utf8), "replay-first literal")
            expect(replayFirst.scriptBody().utf8.elementsEqual(liveBody.utf8), "replay and live share the same value")
            expect(liveFirst.levels.map(\.bitPattern) == values.map(\.bitPattern),
                   "debug and IPC-side original Float bits are not reconstructed from the formatted literal")
            for _ in 0..<64 {
                expect(liveFirst.arrayLiteral() == expected && replayFirst.scriptBody() == liveBody, "both caches are stable")
            }
            expect(formattedValueCount == initial + 2 * expectedScalarCalls(values), "each observed run formats once, in either order")
        }
        await checkLateReplyLifetime()
        print("spectrum delivery checks passed")
    }
}
'''


class WebSpectrumDeliveryTests(unittest.TestCase):
    def test_shared_body_latest_values_sequences_and_retired_documents(self):
        endpoints = (HOST / "WebWallpaperFrameEndpointRegistry.swift").read_text()
        payload = source_block(endpoints, "final class WebWallpaperSpectrumPush")
        # Count actual formatting calls without adding a product diagnostic seam.
        payload = payload.replace("String(format:", "recordSpectrum(format:")
        registry = source_block(endpoints, "final class WebWallpaperFrameEndpointRegistry")
        delivery = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        methods = "\n".join(method(delivery, marker) for marker in [
            "func sequencedPushScript(", "func pushAudioSpectrum(", "private func deliverAudioSpectrum(",
        ])
        support = HOST.parent / "Support/WebWallpaperHostSupport.swift"
        harness = HARNESS.replace("// PRODUCTION_TYPES", "@MainActor\n" + payload + "\n@MainActor\n" + registry)
        harness = harness.replace("// PRODUCTION_METHODS", methods)
        with tempfile.TemporaryDirectory(prefix="mwx-web-spectrum-delivery-") as temporary:
            source = Path(temporary) / "Harness.swift"
            binary = Path(temporary) / "harness"
            source.write_text(harness)
            compiler = ["swiftc"] if sys.platform.startswith("linux") else ["xcrun", "swiftc"]
            compiled = subprocess.run([*compiler, "-parse-as-library", str(support), str(source), "-o", str(binary)],
                                      capture_output=True, text=True, timeout=90)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
