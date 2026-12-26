#!/usr/bin/env python3
"""F02 导航策略：主框架决策全分支 + loopback origin 内部链接不得外拉浏览器。

官方语义取证结论（docs.wallpaperengine.io 公开 web 章节抓取：web/overview、
web/first/gettingstarted、web/customization/properties、web/audio/media、
web/performance、web/api/index、web/debug/debug）没有任何关于主框架导航或链接
外跳的记载，官方行为无法定案，因此保持 cancel 分支并在本用例锁定保守语义：
项目内部链接解析到宿主自己的 loopback origin 时必须取消，绝不转交系统浏览器。
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from script.tests.web.test_web_compat_parity import source_block


ROOT = Path(__file__).resolve().parents[3]
NAVIGATION_SOURCE = (
    ROOT
    / "MyWallpaperX/Core/SteamWorkshopWeb/Host/DedicatedWebWallpaperHostPlaceholderAdapter+NavigationDelegate.swift"
)



RECOVERY_METHODS = ("static func allowsWebContentRecovery(", "func handleWebContentTermination(",
    "func finishWebContentRecovery(", "func failWebContentRecovery(", "func resetWebContentRecoveryState(")
RECOVERY_SUPPORT = r"""
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct WallpaperEngine { struct WebWallpaperLaunchRequest { var id = UUID() } }
final class WKNavigation {}
enum WKError {
    static let errorDomain = "WKErrorDomain"
    enum Code: Int { case webContentProcessTerminated = 2 }
}
final class WKWebView {
    let name: String
    var url: URL? { nil }
    init(_ name: String) { self.name = name }
}
final class Host {
    // HOST SURFACE
    struct NavigationOwnership { let requestID: UUID; let navigation: WKNavigation }
    var navigationOwnershipByScreen: [UInt32: NavigationOwnership] = [:]
    var admittedDesktopGestureScreenByButton: [Int: UInt32] = [:]
    var lastPassivePointerLocation: (surfaceID: UUID, normalizedPoint: CGPoint)?
    enum Severity { case info, warning, error }
    enum Phase { case ready, launching }
    static let webContentRecoveryCoolingWindow: TimeInterval = 5 * 60
    var phase = Phase.ready
    var surfaces: [UInt32: HostSurface] = [:]
    var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest? = .init()
    var readyScreenIDs: Set<UInt32> = [1, 2]
    var now: TimeInterval = 1_000
    var queue: [DispatchWorkItem] = []
    var receipts: [String] = []
    var allowReload = true
    var debugStartupSurfaceTimings: [UInt32: Timing]? = [:]
    struct Timing { var readySource: String? }
    func applyCompatibilityState(to webView: WKWebView) { receipts.append("apply:"+webView.name) }
    func startSyntheticInputForwardingIfNeeded() {}
    func markScreenReady(_ id: UInt32) {
        readyScreenIDs.insert(id)
        if readyScreenIDs.count == surfaces.count { phase = .ready }
    }
    // FIELDS

    func screenID(for webView: WKWebView) -> UInt32? {
        surfaces.first { $0.value.webView === webView }?.key
    }
    func invalidatePresentation(on surface: HostSurface) { receipts.append("invalidate:\(surface.webView.name)") }
    func clearAudioSpectrumDemand(for screenID: UInt32) { receipts.append("audio:\(screenID)") }
    func resetInteractionState(for screenID: UInt32) { receipts.append("interaction:\(screenID)") }
    func recordDiagnostic(type: String, severity: Severity, message: String, screenID: UInt32?, url: String?) {
        receipts.append("\(type):\(screenID ?? 0):\(message)")
    }
    func reloadTrackedNavigation(on surface: HostSurface, requestID: UUID) -> Bool {
        precondition(currentRequest?.id == requestID)
        receipts.append("reload:\(surface.webView.name)")
        if allowReload, let id = screenID(for: surface.webView) {
            navigationOwnershipByScreen[id] = .init(requestID: requestID, navigation: WKNavigation())
        }
        return allowReload
    }
    func failCurrentLaunch(message: String) {
        receipts.append("fail:\(message)")
        resetWebContentRecoveryState()
        surfaces.removeAll()
        navigationOwnershipByScreen.removeAll()
        readyScreenIDs.removeAll()
        currentRequest = nil
    }
    func enqueue(_ work: DispatchWorkItem, delay _: TimeInterval = 0.15) { queue.append(work) }
    func performOne() { if !queue.isEmpty { queue.removeFirst().perform() } }
    func snapshot() -> String {
        let stages = [UInt32(1), 2].map(stage)
        return "\(stages)|\(readyScreenIDs.sorted())|\(phase)|\(currentRequest != nil)|\(receipts)"
    }
    // METHODS
}

@main struct Harness {
    static func main() {
        func make() -> (Host, WKWebView, WKWebView) {
            let host = Host()
            let first = WKWebView("first"), second = WKWebView("second")
            host.surfaces = [1: .init(webView: first), 2: .init(webView: second)]
            return (host, first, second)
        }
        do {
            let (host, first, second) = make()
            host.handleWebContentTermination(for: first)
            host.handleWebContentTermination(for: first)
            precondition(host.stage(1) == "waiting" && host.stage(2) == "none" && host.queue.count == 1)
            host.handleWebContentTermination(for: second)
            precondition(host.stage(1) == "waiting" && host.stage(2) == "waiting" && host.queue.count == 2)
            host.performOne()
            precondition(host.stage(1) == "reloading" && host.stage(2) == "waiting")
            host.finishWebContentRecovery(for: 1, webView: second)
            precondition(host.stage(1) == "reloading")
            host.finishWebContentRecovery(for: 1, webView: first)
            precondition(host.stage(1) == "cooldown" && host.stage(2) == "waiting")
            host.resetWebContentRecoveryState(for: 2)
            host.performOne()
            precondition(host.receipts.filter { $0.hasPrefix("reload:") } == ["reload:first"])
            host.now += Host.webContentRecoveryCoolingWindow
            host.handleWebContentTermination(for: first)
            precondition(host.stage(1) == "waiting")
            print(host.snapshot())
        }
        do {
            let (host, first, _) = make()
            host.handleWebContentTermination(for: first)
            host.performOne()
            host.handleWebContentTermination(for: first)
            precondition(host.currentRequest == nil && host.stage(1) == "none" && host.stage(2) == "none")
            print(host.snapshot())
        }
        do {
            let (host, first, _) = make()
            host.handleWebContentTermination(for: first)
            host.currentRequest = .init()
            host.performOne()
            precondition(!host.receipts.contains("reload:first"))
            host.resetWebContentRecoveryState()
            host.handleWebContentTermination(for: first)
            host.allowReload = false
            host.performOne()
            precondition(host.currentRequest == nil && host.receipts.filter { $0.hasPrefix("fail:") }.count == 1)
            print(host.snapshot())
        }
        var seed: UInt64 = 41
        func next(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Int((seed >> 32) % UInt64(n))
        }
        for _ in 0..<160 {
            let (host, first, second) = make()
            let stale = WKWebView("stale")
            for _ in 0..<64 {
                let id = UInt32(next(2) + 1)
                let view = id == 1 ? first : second
                switch next(12) {
                case 0: host.handleWebContentTermination(for: view)
                case 1: host.performOne()
                case 2: host.finishWebContentRecovery(for: id, webView: view)
                case 3: host.finishWebContentRecovery(for: id, webView: stale)
                case 4:
                    host.resetWebContentRecoveryState(for: id)
                    host.surfaces.removeValue(forKey: id)
                case 5: host.surfaces[id] = .init(webView: view)
                case 6: host.now += 5
                case 7: host.now += 300
                case 8:
                    host.resetWebContentRecoveryState()
                    host.currentRequest = .init()
                case 9: host.currentRequest = .init()
                case 10: host.allowReload.toggle()
                default: host.handleWebContentTermination(for: stale)
                }
                print(host.snapshot())
                host.receipts.removeAll(keepingCapacity: true)
            }
            host.resetWebContentRecoveryState()
        }
        print("web-content-recovery-pass")
    }
}
"""

def recovery_program(navigation: str, types: str, previous: bool, *, input_capture: bool = False) -> str:
    methods = "\n".join(source_block(navigation, fragment) for fragment in RECOVERY_METHODS)
    methods = methods.replace("ProcessInfo.processInfo.systemUptime", "now")
    methods = methods.replace("DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)",
                              "enqueue(workItem)")
    if previous:
        fields = "\n".join(line for line in types.splitlines() if line.strip().startswith((
            "var webContentRecoveryAttemptsByScreen:", "var lastWebContentTerminationAtByScreen:",
            "var recoveringWebContentScreenIDs =", "var webContentRecoveryReloadStartedScreenIDs =",
            "var webContentRecoveryWorkItems:")))
        fields += r"""
        func stage(_ screen: UInt32) -> String {
            if recoveringWebContentScreenIDs.contains(screen) {
                return webContentRecoveryReloadStartedScreenIDs.contains(screen) ? "reloading" : "waiting"
            }
            return lastWebContentTerminationAtByScreen[screen] == nil ? "none" : "cooldown"
        }
        """
    else:
        fields = source_block(types, "struct WebContentRecovery {")
        fields += r"""
        var webContentRecoveryByScreen: [UInt32: WebContentRecovery] = [:]
        func stage(_ screen: UInt32) -> String {
            guard let recovery = webContentRecoveryByScreen[screen] else { return "none" }
            return recovery.isActive ? (recovery.pendingReload == nil ? "reloading" : "waiting") : "cooldown"
        }
        """
    host_surface = (RECOVERY_INPUT_CAPTURE if input_capture else
                    "struct HostSurface { let id = UUID(); let webView: WKWebView }")
    return (RECOVERY_SUPPORT.replace("// HOST SURFACE", host_surface)
            .replace("// FIELDS", fields.replace("CGDirectDisplayID", "UInt32"))
            .replace("// METHODS", methods.replace("CGDirectDisplayID", "UInt32")))

RECOVERY_INPUT_CAPTURE = r"""
    struct HostSurface {
        let id = UUID()
        let webView: WKWebView
        let screenID: UInt32
        let window = InputWindow()
        let contentView = InputContentView()
        init(webView: WKWebView, screenID: UInt32 = 1) { self.webView = webView; self.screenID = screenID }
    }
    final class InputWindow { var ignoresMouseEvents = true }
    final class InputContentView { var blocksUnderlyingMouseInput = false }
    static let transientCaptureDuration = 0.03
    var interactiveRegionsByScreen: [UInt32: [InteractiveRegion]] = [:]
    var transientCaptureActiveScreenID: UInt32?
    var transientCaptureReleaseWorkItems: [UInt32: DispatchWorkItem] = [:]
    let outputActivityAllowed = true
    let defersPresentation = false
"""

RECOVERY_NAVIGATION_CHECKS = r"""
    static let ignoredNavigationFailureDomains: Set<String> = []
    var ignoredNavigationFailureCodes: Set<Int> { [] }
}
@main struct Harness {
    static func main() {
        func expect(_ value: Bool, _ failure: String) {
            if !value {
                FileHandle.standardError.write(Data((failure + "\n").utf8))
                exit(1)
            }
        }
        do {
            let h = Host(), first = WKWebView("first"), second = WKWebView("second")
            h.surfaces = [1: .init(webView: first), 2: .init(webView: second, screenID: 2)]
            let retired = WKNavigation(), current = WKNavigation(), request = h.currentRequest!.id
            h.navigationOwnershipByScreen[1] = .init(requestID: request, navigation: current)
            h.admittedDesktopGestureScreenByButton = [0: 1, 1: 2, 2: 1]
            let a = h.surfaces[1]!, b = h.surfaces[2]!
            let rect = CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2)
            let region = Host.InteractiveRegion(normalizedRect: rect, preheatRect: rect, allowsClick: true, allowsDrag: true)
            h.interactiveRegionsByScreen = [1: [region], 2: [region]]
            h.beginTransientMouseCapture(for: a)
            h.scheduleTransientMouseCaptureRelease(for: 1, delay: 0.12)
            let retiredCapture = h.queue.last!
            h.beginTransientMouseCapture(for: b)
            h.scheduleTransientMouseCaptureRelease(for: 2)
            let liveCapture = h.queue.last!
            let point = CGPoint(x: 0.25, y: 0.25)
            let firstSurfaceID = h.surfaces[1]!.id, secondSurfaceID = h.surfaces[2]!.id
            h.lastPassivePointerLocation = (firstSurfaceID, point)
            h.webView(first, didCommit: retired)
            h.webView(second, didCommit: current)
            expect(h.admittedDesktopGestureScreenByButton == [0: 1, 1: 2, 2: 1],
                   "obsolete or foreign commit took the live document's gestures")
            expect(h.lastPassivePointerLocation?.surfaceID == firstSurfaceID
                   && h.lastPassivePointerLocation?.normalizedPoint == point,
                   "obsolete or foreign commit must not reopen stationary input")
            expect(!retiredCapture.isCancelled && !a.window.ignoresMouseEvents && h.interactiveRegionsByScreen[1]?.count == 1,
                   "obsolete or provisional navigation cannot retire the visible document's capture")
            h.webView(first, didCommit: current)
            expect(h.lastPassivePointerLocation == nil, "new document must not inherit the old hover position")
            h.updateHoverPreheat(for: a, normalizedPoint: point)
            expect(h.interactiveRegionsByScreen[1] == nil && a.window.ignoresMouseEvents
                   && !a.contentView.blocksUnderlyingMouseInput && retiredCapture.isCancelled,
                   "committed replacement cannot keep or re-preheat the previous document's hit regions")
            expect(h.interactiveRegionsByScreen[2]?.count == 1 && !b.window.ignoresMouseEvents
                   && h.transientCaptureActiveScreenID == 2 && !liveCapture.isCancelled,
                   "retiring one document preserves the peer window and timer")
            h.interactiveRegionsByScreen[1] = [region]
            h.updateHoverPreheat(for: a, normalizedPoint: point)
            retiredCapture.perform()
            expect(!a.window.ignoresMouseEvents && a.contentView.blocksUnderlyingMouseInput
                   && h.queue.last! !== retiredCapture && h.transientCaptureActiveScreenID == 1,
                   "a new region can acquire capture and the retired release cannot disable it")
            h.queue.last!.perform()
            expect(h.admittedDesktopGestureScreenByButton == [1: 2] && h.receipts.isEmpty,
                   "replacement inherited old buttons or changed a peer/retirement path")
            h.lastPassivePointerLocation = (secondSurfaceID, point)
            h.webView(first, didCommit: current)
            expect(h.lastPassivePointerLocation?.surfaceID == secondSurfaceID
                   && h.lastPassivePointerLocation?.normalizedPoint == point,
                   "this replacement must not reopen stationary input on another screen")
        }
        for lateFailure in [false, true] {
            let h = Host(), first = WKWebView("first"), second = WKWebView("second")
            h.surfaces = [1: .init(webView: first), 2: .init(webView: second)]
            let old = WKNavigation(), other = WKNavigation(), request = h.currentRequest!.id
            h.navigationOwnershipByScreen = [
                1: .init(requestID: request, navigation: old),
                2: .init(requestID: request, navigation: other)
            ]
            h.handleWebContentTermination(for: first)
            h.handleWebContentTermination(for: first)
            expect(h.stage(1) == "waiting" && h.readyScreenIDs == [2] && h.queue.count == 1,
                   "one delayed recovery on only the terminated display")
            h.webView(second, didFinish: other)
            expect(h.receipts.contains("apply:second") && h.stage(1) == "waiting",
                   "other display remains able to finish")
            let error = NSError(domain: "test.retired", code: 123)
            if lateFailure { h.handleNavigationFailure(error, navigation: old, webView: first) }
            else { h.webView(first, didFinish: old) }
            expect(h.stage(1) == "waiting" && !h.receipts.contains("apply:first") &&
                   h.readyScreenIDs == [2] && h.phase == .launching, "old navigation ended live recovery")
            h.performOne()
            expect(h.receipts.filter { $0 == "reload:first" }.count == 1 && h.stage(1) == "reloading",
                   "the scheduled reload still runs once")
            let current = h.navigationOwnershipByScreen[1]!.navigation
            h.webView(first, didFinish: old)
            h.handleNavigationFailure(error, navigation: old, webView: first)
            expect(h.stage(1) == "reloading", "stale callback settled the new reload")
            h.webView(first, didFinish: current)
            expect(h.stage(1) == "cooldown" && h.readyScreenIDs == [1,2] && h.phase == .ready,
                   "the new document alone finishes recovery")
        }
        print("retired-navigation-pass")
    }
}
"""


class WebNavigationPolicyTests(unittest.TestCase):
    def test_recovery_routes_queued_reload_completion_and_scope(self) -> None:
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        host_types = NAVIGATION_SOURCE.with_name("WebWallpaperHostTypes.swift")
        base = os.environ.get("MWX_WEB_RECOVERY_BASE")
        mode = os.environ.get("MWX_WEB_RECOVERY_OPT", "-Onone")
        flags = ("-D", "DEBUG") if os.environ.get("MWX_WEB_RECOVERY_DEBUG", "1") == "1" else ()

        def at_base(path: Path) -> str:
            return subprocess.check_output(["git", "show", f"{base}:{path.relative_to(ROOT)}"], cwd=ROOT, text=True)

        with tempfile.TemporaryDirectory(prefix="mwx-web-recovery-") as raw:
            folder = Path(raw)
            main = folder / "main.swift"
            binary = folder / "probe"
            programs = [recovery_program(NAVIGATION_SOURCE.read_text(), host_types.read_text(), False)]
            if base:
                programs.insert(0, recovery_program(at_base(NAVIGATION_SOURCE), at_base(host_types), True))
            results = []
            for program in programs:
                main.write_text(program, encoding="utf-8")
                built = subprocess.run([compiler, "-swift-version", "6", "-parse-as-library",
                                        *flags, mode, str(main), "-o", str(binary)],
                                       capture_output=True, text=True, timeout=90)
                self.assertEqual(built.returncode, 0, built.stderr)
                result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=25)
                self.assertEqual(result.returncode, 0, result.stdout[-2500:] + result.stderr)
                self.assertEqual(len(result.stdout.splitlines()), 10244)
                self.assertTrue(result.stdout.endswith("web-content-recovery-pass\n"))
                results.append(result.stdout)
            if base:
                self.assertEqual(results[0], results[1])

    @unittest.skipUnless(shutil.which("swiftc"), "swiftc unavailable")
    def test_terminated_document_cannot_finish_or_fail_the_delayed_reload(self) -> None:
        host_types = NAVIGATION_SOURCE.with_name("WebWallpaperHostTypes.swift").read_text()
        identity = NAVIGATION_SOURCE.with_name(
            "DedicatedWebWallpaperHostPlaceholderAdapter+NavigationIdentity.swift"
        ).read_text()
        source = NAVIGATION_SOURCE.read_text()
        surface = NAVIGATION_SOURCE.with_name("DedicatedWebWallpaperHostPlaceholderAdapter+Surface.swift").read_text()
        interaction = NAVIGATION_SOURCE.with_name(
            "DedicatedWebWallpaperHostPlaceholderAdapter+InputForwarding.swift"
        ).read_text()
        regions = NAVIGATION_SOURCE.with_name(
            "DedicatedWebWallpaperHostPlaceholderAdapter+InteractiveRegions.swift"
        ).read_text()
        capture = source_block(surface, "func scheduleTransientMouseCaptureRelease(").replace(
            "DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDelay, execute: workItem)",
            "enqueue(workItem, delay: effectiveDelay)")
        capture_program = "\n".join([source_block(host_types, "struct InteractiveRegion {"), capture, *(
            source_block(surface, marker) for marker in ("func retireTransientMouseCapture(",
                "func beginTransientMouseCapture(", "func setTransientMouseCaptureEnabled(")),
            source_block(regions, "func interactiveRegionPreheatHit("),
            source_block(interaction, "func updateHoverPreheat(")])
        program = (recovery_program(source, host_types, False, input_capture=True).split("@main struct Harness", 1)[0]
                   + "\nextension Host {\n" + source_block(identity, "func screenIDForCurrentNavigation(")
                   + "\n" + capture_program
                   + "\n" + source_block(source, "func webView(_ webView: WKWebView, didCommit")
                   + "\n" + source_block(source, "func webView(_ webView: WKWebView, didFinish")
                   + "\n" + source_block(source, "func handleNavigationFailure(")
                   + RECOVERY_NAVIGATION_CHECKS).replace("CGDirectDisplayID", "UInt32")
        with tempfile.TemporaryDirectory(prefix="mwx-web-old-navigation-") as raw:
            root = Path(raw)
            (root / "Probe.swift").write_text(program)
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    built = subprocess.run(
                        ["swiftc", "-swift-version", "6", "-D", "DEBUG", "-parse-as-library", mode,
                         "Probe.swift", "-o", "probe"], cwd=root, capture_output=True, text=True, timeout=90)
                    self.assertEqual(built.returncode, 0, built.stderr)
                    ran = subprocess.run(["./probe"], cwd=root, capture_output=True, text=True, timeout=20)
                    self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
                    self.assertIn("retired-navigation-pass", ran.stdout)

    def test_main_frame_decisions_block_loopback_internal_and_handoff_external(self) -> None:
        if shutil.which("swiftc") is None:
            self.skipTest("swiftc is unavailable")

        harness = textwrap.dedent(
            r'''
            import AppKit
            import Foundation
            import WebKit

            enum WallpaperEngine {
                struct WebWallpaperLaunchRequest { let id: UUID }
            }

            enum WebRuntimeDiagnosticEvent {
                enum Severity { case info, warning, error }
            }

            /// 产品侧 WebWallpaperHostSupport 只提供 JS 字面量转义；决策测试
            /// 不覆盖转义细节，这里给出等价的保守转义占位。
            enum WebWallpaperHostSupport {
                static func javaScriptQuotedString(_ value: String) -> String {
                    let escaped = value
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                    return "\"\(escaped)\""
                }
            }

            /// 产品类的依赖桩：只补 NavigationDelegate 扩展引用、而产品其他文件
            /// 定义的成员（状态容器、诊断、surface 查询、启动失败上报）。
            final class DedicatedWebWallpaperHostPlaceholderAdapter: NSObject {
                struct HostSurface {
                    let id = UUID()
                    let screenID: CGDirectDisplayID
                    let webView: WKWebView
                }

                static let webContentRecoveryCoolingWindow: TimeInterval = 5 * 60

                enum Phase { case launching }
                var phase = Phase.launching
                var surfaces: [CGDirectDisplayID: HostSurface] = [:]
                var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest?
                // ACTUAL_RECOVERY_STATE
                var webContentRecoveryByScreen: [CGDirectDisplayID: WebContentRecovery] = [:]
                struct NavigationOwnership { let requestID: UUID; let navigation: WKNavigation }
                var navigationOwnershipByScreen: [CGDirectDisplayID: NavigationOwnership] = [:]
                var admittedDesktopGestureScreenByButton: [Int: CGDirectDisplayID] = [:]
                var lastPassivePointerLocation: (surfaceID: UUID, normalizedPoint: CGPoint)?
                var interactiveRegionsByScreen: [CGDirectDisplayID: [CGRect]] = [:]
                var transientCaptureActiveScreenID: CGDirectDisplayID?
                var transientCaptureReleaseWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
                func retireTransientMouseCapture(for screenID: CGDirectDisplayID) {}
                var readyScreenIDs = Set<CGDirectDisplayID>()
                var launchFailureMessages: [String] = []

                /// D5 定向回包的 endpoint 登记（产品在 WebWallpaperFrameEndpointRegistry.swift
                /// 定义）；主导航开始与进程终止路径只消费 revokeAll。
                final class FrameEndpointRegistryStub {
                    var revokeAllCallCount = 0
                    func revokeAll(in webView: WKWebView) { revokeAllCallCount += 1 }
                }
                var frameEndpointRegistry = FrameEndpointRegistryStub()

                func recordDiagnostic(
                    type: String,
                    severity: WebRuntimeDiagnosticEvent.Severity,
                    message: String,
                    screenID: CGDirectDisplayID?,
                    url: String?
                ) {}

                func screenID(for webView: WKWebView) -> CGDirectDisplayID? { nil }
                func installDocumentStartScripts(in controller: WKUserContentController, screenID: CGDirectDisplayID) {}
                func screenIDForStartedNavigation(_ navigation: WKNavigation?, webView: WKWebView) -> CGDirectDisplayID? { nil }
                func screenIDForCurrentNavigation(_ navigation: WKNavigation?, webView: WKWebView) -> CGDirectDisplayID? { nil }
                func clearAudioSpectrumDemand(for screenID: CGDirectDisplayID) {}
                func refreshSystemMediaSubscription() {}
                func invalidatePresentation(on surface: HostSurface) {}
                func applyCompatibilityState(to webView: WKWebView) {}
                func startSyntheticInputForwardingIfNeeded() {}
                func markScreenReady(_ screenID: CGDirectDisplayID) {}
                func resetInteractionState(for screenID: CGDirectDisplayID) {}
                func reloadTrackedNavigation(on surface: HostSurface, requestID: UUID) -> Bool { true }
                func failCurrentLaunch(message: String) { launchFailureMessages.append(message) }
            }

            func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
                guard condition() else {
                    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
                    exit(1)
                }
            }

            typealias Decision = DedicatedWebWallpaperHostPlaceholderAdapter.NavigationDecision

            func decision(
                _ target: String?,
                current: String?,
                isMainFrame: Bool = true,
                isReload: Bool = false,
                isLinkActivated: Bool = true
            ) -> Decision {
                DedicatedWebWallpaperHostPlaceholderAdapter.navigationDecision(
                    targetURL: target.flatMap(URL.init(string:)),
                    currentURL: current.flatMap(URL.init(string:)),
                    isMainFrame: isMainFrame,
                    isReload: isReload,
                    isLinkActivated: isLinkActivated
                )
            }

            @main
            enum Harness {
                static func main() {
                    let entry = "http://127.0.0.1:51820/mwx-token/index.html"
                    let internalPage = "http://127.0.0.1:51820/mwx-token/pages/second.html"
                    let external = "https://example.com/help"

                    // 1) httpLoopback 档的项目内部链接解析到宿主自己的 loopback
                    //    origin：必须按内部资源取消，绝不转交系统浏览器。
                    expect(
                        decision(internalPage, current: entry) == .cancel(reason: "internal_link_cancelled"),
                        "loopback 内部链接必须按内部资源取消"
                    )
                    expect(
                        decision("http://127.0.0.1:9/other", current: entry) == .cancel(reason: "internal_link_cancelled"),
                        "任意环回主机都不得转交系统浏览器"
                    )
                    expect(
                        decision("http://localhost:51820/mwx-token/a.html", current: entry) == .cancel(reason: "internal_link_cancelled"),
                        "localhost 别名按内部资源取消"
                    )
                    expect(
                        decision("http://[::1]:51820/mwx-token/a.html", current: entry) == .cancel(reason: "internal_link_cancelled"),
                        "IPv6 环回按内部资源取消"
                    )

                    // 2) 用户点击的 http(s) 外链：取消当前导航并转交系统浏览器。
                    expect(
                        decision(external, current: entry) == .handoffExternal(URL(string: external)!),
                        "外部 https 点击转交系统浏览器"
                    )
                    let plainHTTP = "http://10.1.2.3/doc"
                    expect(
                        decision(plainHTTP, current: entry) == .handoffExternal(URL(string: plainHTTP)!),
                        "非环回 http 点击同样转交"
                    )

                    // 3) 页面 JS 的 location 外跳不是 linkActivated：只取消，不转交。
                    expect(
                        decision(external, current: entry, isLinkActivated: false) == .cancel(reason: "in_page_navigation_cancelled"),
                        "页面 JS 外跳只取消"
                    )
                    // 4) 非 http(s) 的链接点击（导航探针的自定义 scheme）只取消。
                    expect(
                        decision("mwx-nav-probe:link", current: entry) == .cancel(reason: "link_navigation_cancelled"),
                        "自定义 scheme 点击只取消"
                    )
                    // 5) 子框架导航属于页面内容，放行。
                    expect(
                        decision(external, current: entry, isMainFrame: false) == .allow,
                        "子框架导航放行"
                    )
                    // 6) reload 与同文档（仅 fragment 差异）放行。
                    expect(decision(entry, current: entry, isReload: true) == .allow, "reload 放行")
                    expect(
                        decision(entry + "#section", current: entry, isLinkActivated: false) == .allow,
                        "同文档 fragment 放行"
                    )
                    // 7) query 变化不是同文档导航。
                    expect(
                        decision(entry + "?a=1", current: entry, isLinkActivated: false) == .cancel(reason: "in_page_navigation_cancelled"),
                        "query 变化按跨文档取消"
                    )
                    // 8) 宿主首载（webView.url 尚未建立）与缺失目标。
                    expect(decision(entry, current: nil) == .allow, "宿主首载放行")
                    expect(
                        decision(nil, current: entry) == .cancel(reason: "missing_target"),
                        "缺失目标取消"
                    )

                    // 9) WebContent 恢复预算：无终止记录或已超出冷却窗才给预算，
                    //    窗内的再次终止 fail-fast。
                    let window = DedicatedWebWallpaperHostPlaceholderAdapter.webContentRecoveryCoolingWindow
                    expect(
                        DedicatedWebWallpaperHostPlaceholderAdapter.allowsWebContentRecovery(
                            lastTerminationAt: nil, now: 1_000
                        ),
                        "无终止记录时重新武装"
                    )
                    expect(
                        DedicatedWebWallpaperHostPlaceholderAdapter.allowsWebContentRecovery(
                            lastTerminationAt: 1_000, now: 1_000 + window - 1
                        ) == false,
                        "冷却窗内的再次终止不再给恢复预算"
                    )
                    expect(
                        DedicatedWebWallpaperHostPlaceholderAdapter.allowsWebContentRecovery(
                            lastTerminationAt: 1_000, now: 1_000 + window
                        ),
                        "超出冷却窗的终止重新武装"
                    )

                    print("Web navigation policy tests passed")
                }
            }
            '''
        )

        with tempfile.TemporaryDirectory(prefix="mwx-web-navigation-") as directory:
            harness_path = Path(directory) / "main.swift"
            types = NAVIGATION_SOURCE.with_name("WebWallpaperHostTypes.swift").read_text()
            harness_path.write_text(harness.replace("// ACTUAL_RECOVERY_STATE",
                source_block(types, "struct WebContentRecovery {")), encoding="utf-8")
            subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    str(NAVIGATION_SOURCE),
                    "main.swift",
                    "-framework",
                    "AppKit",
                    "-framework",
                    "WebKit",
                    "-o",
                    "WebNavigationPolicyTests",
                ],
                check=True,
                cwd=directory,
                timeout=180,
            )
            subprocess.run(
                ["./WebNavigationPolicyTests"],
                check=True,
                cwd=directory,
                timeout=30,
            )


if __name__ == "__main__":
    unittest.main()
