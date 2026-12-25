"""Exercise both production passive input paths with desktop hit-test changes."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

HARNESS = r'''
#if os(Linux)
import Foundation
extension CGFloat { init(truncating number: NSNumber) { self.init(number.doubleValue) } }
#else
import AppKit
#endif
typealias CGDirectDisplayID = UInt32
@MainActor final class NSEvent {
    enum EventType {
        case mouseMoved, leftMouseDown, leftMouseUp, leftMouseDragged
        case rightMouseDown, rightMouseUp, rightMouseDragged, otherMouseDown, otherMouseUp, otherMouseDragged, scrollWheel
        case unrelated
    }
    static var mouseLocation = NSPoint(x: 25, y: 75)
    static var pressedMouseButtons: Int = 0
    let type: EventType
    let buttonNumber: Int
    let scrollingDeltaX: CGFloat = 1
    let scrollingDeltaY: CGFloat = 2
    init(_ type: EventType, buttonNumber: Int = 2) {
        self.type = type; self.buttonNumber = buttonNumber
    }
}
@MainActor final class View {
    static var orderedScripts: [String] = []
    var scripts: [String] = []
    func evaluateJavaScript(_ script: String, completionHandler: ((Any?, Error?) -> Void)?) {
        scripts.append(script)
        Self.orderedScripts.append(script)
    }
}
struct Screen { let frame: NSRect }
@MainActor final class NSWindow {
    static var hitTests = 0
    static var targetNumber = 900
    static var frameReads = 0
    let windowNumber: Int
    let screen: Screen?
    private let bounds: NSRect
    var frame: NSRect { Self.frameReads += 1; return bounds }
    init(index: Int) {
        self.windowNumber = 10 + index
        self.bounds = NSRect(x: 100 * (index - 1), y: 0, width: 100, height: 100)
        self.screen = nil
    }
    static func windowNumber(at _: NSPoint, belowWindowWithWindowNumber _: Int) -> Int {
        hitTests += 1; return targetNumber
    }
}
@MainActor enum PlaybackDesktopInputAdmission {
    static var admits = true
    static var checks = 0
    static func allowsDesktopWindow(windowNumber _: Int) -> Bool { checks += 1; return admits }
}
@MainActor final class HostSurface {
    let id = UUID()
    let screenID: CGDirectDisplayID
    let window: NSWindow
    let webView = View()
    init(_ index: CGDirectDisplayID = 1) { screenID = index; window = NSWindow(index: Int(index)) }
}
@MainActor final class Adapter {
    var surfaces: [CGDirectDisplayID: HostSurface] = [:]
    var lastPassivePointerLocation: (surfaceID: UUID, normalizedPoint: CGPoint)?
    var lastHoveredScreenID: CGDirectDisplayID?
    var cachedDesktopInputWindowNumber: Int?
    var cachedDesktopInputWindowAllowsForwarding = false
    var admittedDesktopGestureScreenByButton: [Int: CGDirectDisplayID] = [:]
    var interactiveRegionsByScreen: [CGDirectDisplayID: [InteractiveRegion]] = [:]
    // PRODUCTION_METHODS
}
@main struct PointerChecks {
    @MainActor static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
    @MainActor static func main() {
        let adapter = Adapter(), surface = HostSurface()
        adapter.surfaces[1] = surface
        let point = CGPoint(x: 0.25, y: 0.25)
        let move = NSEvent(.mouseMoved)
        adapter.forwardPassiveMouseEvent(move, to: surface, normalizedPoint: point)
        // The production native-event caller records hover after passive delivery.
        adapter.lastHoveredScreenID = surface.screenID
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(surface.webView.scripts.count == 1, "event then poll should deliver one passive move")
        let firstMove = surface.webView.scripts[0]
        expect(firstMove == "window.__myWallpaperSetPassiveMouseState(true, 0.250000, 0.250000, 0); " +
               "window.__myWallpaperDispatchMouseEvent('pointermove', 0.250000, 0.250000, 0, 0, 1);",
               "passive state must precede movement in one delivery")
        expect(NSWindow.hitTests == 1, "poll must hit-test before rejecting duplicate position")

        NSWindow.targetNumber = 901
        PlaybackDesktopInputAdmission.admits = false // A window covers a stationary pointer.
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(NSWindow.hitTests == 2 && surface.webView.scripts.count == 2, "covering desktop clears hover at same point")
        expect(surface.webView.scripts.last!.contains("SetPassiveMouseState(false"), "desktop cover emits leave")
        NSWindow.targetNumber = 900
        PlaybackDesktopInputAdmission.admits = true
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(surface.webView.scripts.count == 3, "desktop admission after leave must replay unchanged point")

        adapter.clearSyntheticHoverState()
        surface.webView.scripts.removeAll()
        adapter.forwardPolledPointerLocationToWallpaper()
        adapter.forwardPassiveMouseEvent(move, to: surface, normalizedPoint: point)
        expect(surface.webView.scripts.count == 1, "poll then event should deliver one passive move")
        expect(surface.webView.scripts.first == firstMove, "poll and native movement must produce the same message")
        NSEvent.mouseLocation.x = 25.7
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(surface.webView.scripts.count == 2, "motion beyond half a point is delivered")
        NSEvent.mouseLocation.x = 25.9
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(surface.webView.scripts.count == 2, "subthreshold samples remain coalesced")

        // Polling can discover a display crossing before either native monitor.
        // Leaving the old page must happen first and its hover must not stick.
        let otherScreen = HostSurface(2)
        adapter.surfaces[2] = otherScreen
        View.orderedScripts.removeAll()
        NSEvent.mouseLocation = NSPoint(x: 125, y: 75)
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(View.orderedScripts == [
            "window.__myWallpaperSetPassiveMouseState(false, 0, 0, 0);", firstMove
        ] && adapter.lastHoveredScreenID == 2, "poll crossing sends previous leave then new move exactly once")
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(View.orderedScripts.count == 2, "stable poll sends no repeated leave")
        adapter.clearSyntheticHoverState()
        expect(View.orderedScripts.count == 3 && otherScreen.webView.scripts.last!.contains("SetPassiveMouseState(false"),
               "clear drops only the current screen")
        adapter.surfaces.removeValue(forKey: 2)
        NSEvent.mouseLocation = NSPoint(x: 25.9, y: 75)

        let beforeButtons = surface.webView.scripts.count
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel] {
            NSEvent.pressedMouseButtons = type == .leftMouseUp ? 0 : 1
            adapter.forwardPassiveMouseEvent(NSEvent(type),
                                             to: surface, normalizedPoint: point)
        }
        expect(surface.webView.scripts.count == beforeButtons + 4, "gesture and wheel events cannot be position-coalesced")
        expect(surface.webView.scripts.last == "window.__myWallpaperSetPassiveMouseState(true, 0.250000, 0.250000, 1); " +
               "window.__myWallpaperDispatchWheelEvent(0.250000, 0.250000, 1.000000, 2.000000, 1);",
               "wheel coordinates, deltas and mask must stay in order")
        NSEvent.pressedMouseButtons = 1
        adapter.forwardPolledPointerLocationToWallpaper()
        expect(surface.webView.scripts.count == beforeButtons + 4, "poll cannot turn an external drag into passive input")
        expect(adapter.lastPassivePointerLocation == nil, "buttoned poll invalidates passive position")
        NSEvent.pressedMouseButtons = 0

        // AppKit numbers right/center differently from DOM button (not buttons).
        typealias MouseType = NSEvent.EventType
        let mapped: [(MouseType, MouseType, MouseType, Int, Int)] = [
            (.rightMouseDown, .rightMouseDragged, .rightMouseUp, 1, 2),
            (.otherMouseDown, .otherMouseDragged, .otherMouseUp, 2, 1),
            (.otherMouseDown, .otherMouseDragged, .otherMouseUp, 3, 3),
        ]
        for (down, dragged, up, native, dom) in mapped {
            let presses = [(down, "pointerdown", 1 << native), (dragged, "pointermove", 1 << native), (up, "pointerup", 0)]
            for (event, name, mask) in presses {
                NSEvent.pressedMouseButtons = event == down ? 0 : mask
                adapter.forwardPassiveMouseEvent(NSEvent(event, buttonNumber: native),
                                                 to: surface, normalizedPoint: point)
                expect(surface.webView.scripts.last ==
                    "window.__myWallpaperSetPassiveMouseState(true, 0.250000, 0.250000, \(mask)); " +
                    "window.__myWallpaperDispatchMouseEvent('\(name)', 0.250000, 0.250000, \(dom), \(mask), \(native + 1));",
                    "named DOM button differs from the native slot, not the held mask or pointer ID")
            }
            adapter.admittedDesktopGestureScreenByButton[native] = surface.screenID
            let cancellationPoint = adapter.normalizedPoint(for: NSEvent.mouseLocation, in: surface)
            let cancellationPosition = String(format: "%.6f, %.6f", cancellationPoint.x, cancellationPoint.y)
            adapter.cancelAdmittedDesktopGestures(for: surface.screenID)
            expect(surface.webView.scripts.last ==
                "window.__myWallpaperDispatchMouseEvent('pointercancel', \(cancellationPosition), \(dom), 0, \(native + 1));"
                && adapter.admittedDesktopGestureScreenByButton.isEmpty,
                "cancel the same DOM button without changing gesture ownership")
        }

        NSEvent.pressedMouseButtons = 0x1_8000_0001
        adapter.forwardPassiveMouseEvent(NSEvent(.leftMouseDragged),
                                         to: surface, normalizedPoint: CGPoint(x: 0.1234568, y: 0.875))
        expect(surface.webView.scripts.last == "window.__myWallpaperSetPassiveMouseState(true, 0.123457, 0.875000, -2147483647); " +
               "window.__myWallpaperDispatchMouseEvent('pointermove', 0.123457, 0.875000, 0, -2147483647, 1);",
               "preserve the signed 32-bit button mask and six-place rounding")

        // A later chord sample may still include the physical button named by this release.
        let releases: [(MouseType, Int, Int, Int, Int)] = [
            (.leftMouseUp, 0, 0, 1, 0),
            (.rightMouseUp, 1, 2, 7, 5),
            (.otherMouseUp, 2, 1, 13, 9),
            (.otherMouseUp, 3, 3, 15, 7),
            (.otherMouseUp, 31, 31, 0x8000_0001, 1),
        ]
        for (type, native, dom, sample, expected) in releases {
            NSEvent.pressedMouseButtons = sample
            adapter.forwardPassiveMouseEvent(NSEvent(type, buttonNumber: native),
                                             to: surface, normalizedPoint: point)
            let script = surface.webView.scripts.last!
            expect(script ==
                "window.__myWallpaperSetPassiveMouseState(true, 0.250000, 0.250000, \(expected)); " +
                "window.__myWallpaperDispatchMouseEvent('pointerup', 0.250000, 0.250000, \(dom), \(expected), \(native + 1));",
                "released native slot \(native) must be clear in pointerup and passive state; keep peer buttons")
        }
        NSEvent.pressedMouseButtons = 11
        for invalid in [-1, 0, 1, Int.bitWidth] {
            expect(adapter.eventButtonMask(NSEvent(.otherMouseUp, buttonNumber: invalid)) == 11,
                   "an invalid other-button release cannot clear another bit")
        }
        NSEvent.pressedMouseButtons = Int.min | 9
        expect(adapter.eventButtonMask(NSEvent(.otherMouseUp, buttonNumber: Int.bitWidth - 1)) == 9,
               "a valid high button slot clears only its bit before the wire truncation")
        NSEvent.pressedMouseButtons = 0

        adapter.forwardPassiveMouseEvent(move, to: surface, normalizedPoint: point)
        let replacement = HostSurface()
        adapter.surfaces[1] = replacement
        adapter.forwardPassiveMouseEvent(move, to: replacement, normalizedPoint: point)
        expect(replacement.webView.scripts.count == 1, "same display and position cannot suppress a new surface")
        adapter.surfaces.removeAll()
        adapter.clearSyntheticHoverState()
        expect(adapter.lastPassivePointerLocation == nil && adapter.lastHoveredScreenID == nil,
               "teardown clears passive state even after its surface has gone")
        let second = HostSurface(2)
        adapter.surfaces = [1: replacement, 2: second]
        NSWindow.targetNumber = -1
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.scrollWheel), screenLocation: NSPoint(x: 110, y: 51)) == nil
            && adapter.cachedDesktopInputWindowNumber == nil, "unknown window resets cache and denies delivery")
        let beforeOutside = NSWindow.hitTests
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.scrollWheel), screenLocation: NSPoint(x: 900, y: 51)) == nil
            && NSWindow.hitTests == beforeOutside, "screen miss never asks the window server")
        NSWindow.targetNumber = 1000
        PlaybackDesktopInputAdmission.admits = false
        let beforeExternal = PlaybackDesktopInputAdmission.checks
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseDown), screenLocation: NSPoint(x: 19, y: 31)) == nil,
            "gesture must start on desktop")
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseDown), screenLocation: NSPoint(x: 19, y: 31)) == nil
            && PlaybackDesktopInputAdmission.checks == beforeExternal + 1, "foreign window rejection uses the existing exact cached decision")
        NSWindow.targetNumber = second.window.windowNumber
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseDragged), screenLocation: NSPoint(x: 108, y: 30)) == nil,
            "drag originating outside remains rejected when it crosses onto wallpaper")
        NSWindow.frameReads = 0
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseDown), screenLocation: NSPoint(x: 108, y: 30)) === second
            && NSWindow.frameReads <= 2, "admitted own window chooses the screen once even with two surfaces")
        NSWindow.targetNumber = 1000
        let beforeDrag = NSWindow.hitTests
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseDragged), screenLocation: NSPoint(x: 19, y: 31)) === second
            && NSWindow.hitTests == beforeDrag, "continuation keeps original desktop owner after crossing")
        adapter.surfaces.removeValue(forKey: 2)
        expect(adapter.destinationSurfaceForMouseEvent(NSEvent(.leftMouseUp), screenLocation: NSPoint(x: 19, y: 31)) == nil
            && adapter.admittedDesktopGestureScreenByButton.isEmpty, "removed surface cannot receive the old gesture")

        let regions = adapter.parseInteractiveRegions(from: ["regions": [
            ["id": "first", "x": "0.2", "y": 0.2, "width": 0.1, "height": 0.1, "allowsClick": false, "allowsDrag": "yes"],
            ["id": "second", "x": 0.25, "y": 0.25, "width": 0.1, "height": 0.1],
            ["id": "invalid", "x": 0.5, "y": 0.5, "width": 0.0, "height": "invalid"],
        ]])!
        expect(regions.count == 2, "malformed rows remain ignored")
        adapter.interactiveRegionsByScreen[1] = regions
        expect(adapter.interactiveRegionHit(normalizedX: 0.28, normalizedY: 0.26, screenID: 1)?.allowsClick == false,
            "overlap keeps first region and its original click policy")
        expect(adapter.interactiveRegionPreheatHit(normalizedX: 0.19, normalizedY: 0.25, screenID: 1)?.allowsDrag == true
            && adapter.interactiveRegionHit(normalizedX: 0.19, normalizedY: 0.25, screenID: 1) == nil,
            "preheat margin does not expand true event admission")
        expect(adapter.interactiveRegionPreheatHit(normalizedX: 0.22, normalizedY: 0.22, screenID: 2) == nil,
            "registration is limited to its own display")
        adapter.resetInteractiveRegions()
        expect(adapter.interactiveRegionPreheatHit(normalizedX: 0.22, normalizedY: 0.22, screenID: 1) == nil,
            "reset drops prior preheat geometry")
        print("passive pointer checks passed")
    }
}
'''

MONITOR_HARNESS = r"""
import Foundation

@MainActor final class NSEvent: Sendable {
    enum Mask {
        case mouseMoved, leftMouseDragged, rightMouseDragged, otherMouseDragged, leftMouseDown,
             leftMouseUp, rightMouseDown, rightMouseUp, otherMouseDown, otherMouseUp, scrollWheel
    }
    static var global: ((NSEvent) -> Void)?
    static var local: ((NSEvent) -> NSEvent)?
    static func addLocalMonitorForEvents(matching: [Mask], handler: @escaping (NSEvent) -> NSEvent) -> Any? {
        local = handler
        return 1
    }
    static func addGlobalMonitorForEvents(matching: [Mask], handler: @escaping (NSEvent) -> Void) -> Any? {
        global = handler
        return 2
    }
    static func removeMonitor(_ item: Any) {
        if item as? Int == 1 { local = nil }
        if item as? Int == 2 { global = nil }
    }
}
@MainActor final class Monitor {
    static let pointerMoveThrottleInterval = 100.0
    var defersPresentation = false, outputActivityAllowed = false
    var localMouseMonitor: Any?, globalMouseMonitor: Any?, pointerPollingTimer: Timer?
    var pointerInputInstallationID: UUID?
    var activeInputForwardingStartedAt: TimeInterval?, lastPassivePointerLocation: Int?
    var lastPointerMoveForwardedAt = 0.0
    var forwarded = 0, polled = 0, cancellations = 0
    func forwardMouseEventToWallpaper(_: NSEvent) { forwarded += 1 }
    func forwardPolledPointerLocationToWallpaper() { polled += 1 }
    func cancelAdmittedDesktopGestures() { cancellations += 1 }
    func clearSyntheticHoverState() {}
    func resetDesktopInputEligibilityCache() {}
    // PRODUCTION
}
@main struct Check {
    static func main() async throws {
        let monitor = Monitor()
        monitor.startSyntheticInputForwardingIfNeeded()
        precondition(NSEvent.global == nil && monitor.pointerPollingTimer == nil)
        monitor.outputActivityAllowed = true
        monitor.startSyntheticInputForwardingIfNeeded()
        let timer = monitor.pointerPollingTimer
        monitor.startSyntheticInputForwardingIfNeeded()
        precondition(timer === monitor.pointerPollingTimer, "already active is not a new installation")
        NSEvent.global?(NSEvent())
        monitor.pointerPollingTimer?.fire()
        try await Task.sleep(for: .milliseconds(10))
        precondition(monitor.forwarded == 1 && monitor.polled == 1)
        NSEvent.global?(NSEvent())
        monitor.pointerPollingTimer?.fire()
        monitor.stopGlobalMouseForwarding()
        try await Task.sleep(for: .milliseconds(10))
        let stopped = (monitor.forwarded, monitor.polled)
        monitor.startGlobalMouseForwarding()
        NSEvent.global?(NSEvent())
        monitor.pointerPollingTimer?.fire()
        monitor.startGlobalMouseForwarding()
        NSEvent.global?(NSEvent())
        monitor.pointerPollingTimer?.fire()
        try await Task.sleep(for: .milliseconds(10))
        print(stopped.0, stopped.1, monitor.forwarded, monitor.polled)
        monitor.stopGlobalMouseForwarding()
        precondition(monitor.cancellations == 5 && NSEvent.local == nil && NSEvent.global == nil)
    }
}
"""


class WebPassivePointerDeliveryTests(unittest.TestCase):
    def test_native_stop_and_restart_discard_queued_input_from_the_old_installation(self):
        compiler = shutil.which("swiftc")
        if not compiler:
            self.skipTest("swiftc unavailable")
        path = HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+InputForwardingMonitors.swift"
        compare = os.environ.get("MWX_INPUT_MONITOR_COMPARE_WITH")
        sources = [("current", path.read_text())]
        if compare:
            baseline = subprocess.check_output(
                ["git", "show", f"{compare}:{path.relative_to(ROOT)}"], cwd=ROOT, text=True
            )
            sources.append(("parent", baseline))
        with tempfile.TemporaryDirectory(prefix="mwx-web-input-installation-") as raw:
            root = Path(raw)
            for side, body in sources:
                production = "\n".join(source_block(body, function) for function in (
                    "func startSyntheticInputForwardingIfNeeded(", "func startGlobalMouseForwarding(",
                    "func stopGlobalMouseForwarding(", "func startPointerLocationPolling(",
                ))
                (root / "Monitor.swift").write_text(MONITOR_HARNESS.replace("// PRODUCTION", production))
                for mode in ("-Onone", "-O"):
                    with self.subTest(side=side, mode=mode):
                        result = subprocess.run(
                            [compiler, "-swift-version", "6", "-default-isolation", "MainActor", mode,
                             "-parse-as-library", "Monitor.swift", "-o", "probe"],
                            cwd=root, capture_output=True, text=True, timeout=90
                        )
                        self.assertEqual(result.returncode, 0, result.stderr)
                        checked = subprocess.run(["./probe"], cwd=root, capture_output=True, text=True, timeout=20)
                        self.assertEqual(checked.returncode, 0, checked.stderr)
                        expected = "2 2 4 4" if side == "parent" else "1 1 2 2"
                        self.assertEqual(checked.stdout.strip(), expected)

    def test_event_poll_coalescing_keeps_desktop_admission_and_gestures(self):
        forwarding = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+InputForwarding.swift").read_text()
        hit_testing = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+InputForwardingHitTesting.swift").read_text()
        methods = "\n".join(method(forwarding, marker) for marker in [
            "func forwardPolledPointerLocationToWallpaper(", "func clearSyntheticHoverState(",
            "func sendSyntheticHoverLeave(",
            "func admitPassivePointerMove(", "func forwardPassiveMouseEvent(", "func passiveMouseScript(",
        ])
        methods += "\n" + "\n".join(method(forwarding, marker) for marker in [
            "func destinationSurfaceForMouseEvent(", "func desktopGestureButtonNumber(",
            "func isDesktopGestureStart(", "func isDesktopGestureContinuation(",
            "func domMouseEventType(", "func eventButtonMask(", "func pointerIdentifier(", "func domMouseButton(for event:",
            "func domMouseButton(forNativeButton ", "func cancelAdmittedDesktopGestures(",
        ])
        methods += "\n" + "\n".join(method(hit_testing, marker) for marker in [
            "func targetSurface(", "func normalizedPoint(", "func admittedPointerSurface(",
            "func resetDesktopInputEligibilityCache(",
        ])
        interactive = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+InteractiveRegions.swift").read_text()
        methods += "\n" + "\n".join(method(interactive, marker) for marker in [
            "func resetInteractiveRegions(", "func interactiveRegionHit(", "func interactiveRegionPreheatHit(",
            "func parseInteractiveRegions(", "func normalizedCGFloat(", "func normalizedBool(",
        ])
        declarations = (HOST / "WebWallpaperHostTypes.swift").read_text()
        methods += "\n" + source_block(declarations, "struct InteractiveRegion {")
        methods += "\n" + next(line for line in declarations.splitlines() if "static let hoverPreheatInset:" in line)
        with tempfile.TemporaryDirectory(prefix="mwx-web-passive-pointer-") as temporary:
            source = Path(temporary) / "Harness.swift"
            binary = Path(temporary) / "harness"
            source.write_text(HARNESS.replace("// PRODUCTION_METHODS", methods))
            compiler = ["swiftc"] if sys.platform.startswith("linux") else ["xcrun", "swiftc"]
            result = subprocess.run([*compiler, "-swift-version", "6", "-default-isolation", "MainActor",
                                     "-parse-as-library", str(source), "-o", str(binary)],
                                    capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
