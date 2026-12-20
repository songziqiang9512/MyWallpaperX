"""Replay Web daemon diagnostics using the real store and observer body."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.web.test_web_compat_parity import source_block


ROOT = Path(__file__).resolve().parents[3]
WEB = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb"
HARNESS = r"""
import Foundation

@MainActor final class Runtime {
    struct Host { var currentRequest: Request? }
    struct Request { var recordID: String }
    struct Diagnostic: Equatable {
        let type, severity, message: String
        let screenID: UInt32?
        let url: String?
    }
    enum Outbound { case diagnostics([Diagnostic]) }
    var host = Host()
    var pendingDiagnostics: [Diagnostic] = []
    var output: [[Diagnostic]] = []
    var diagnosticFlushScheduled = false
    var diagnosticObserver: NSObjectProtocol?
    init() {
        // OBSERVER
    }
    // FLUSH
    func emit(_ event: Outbound) {
        if case .diagnostics(let batch) = event { output.append(batch) }
    }
    func drain() { flushDiagnostics() }
    func stop() {
        if let diagnosticObserver { NotificationCenter.default.removeObserver(diagnosticObserver) }
    }
}

@main struct Probe {
    @MainActor static func main() {
        let store = WebRuntimeDiagnosticsStore.shared
        let runtime = Runtime()
        let inactive = Runtime()
        inactive.stop()
        var expected: [Runtime.Diagnostic] = []
        for step in 0..<1_970 {
            let source = step % 17 == 0 ? nil : "sample-\(step % 23)"
            runtime.host.currentRequest = step % 6 == 0 ? nil :
                .init(recordID: step % 11 == 0 ? "unavailable" : (source ?? "sample-0"))
            if step % 23 == 0 {
                store.clear(recordID: step % 47 == 0 ? nil : source)
            } else {
                store.record(type: "type-\(step)", severity: step % 9 == 0 ? .warning : .info,
                             message: "画面\(step)", recordID: source, screenID: step % 7 == 0 ? 2 : nil,
                             url: step % 8 == 0 ? "local://sample/\(step)" : nil)
            }
            if let event = store.recentEvents(recordID: runtime.host.currentRequest?.recordID, limit: 1).last {
                expected.append(.init(type: event.type, severity: event.severity.rawValue,
                                      message: event.message, screenID: event.screenID, url: event.url))
                if expected.count > 500 { expected.removeFirst() }
            }
            precondition(runtime.pendingDiagnostics == expected, "observer selected a different record")
            if step == 850 || step == 1_969 {
                runtime.drain()
                precondition(runtime.output.last == expected && runtime.pendingDiagnostics.isEmpty &&
                             !runtime.diagnosticFlushScheduled, "flush must preserve order and reset scheduling")
                precondition(expected.count == 500, "exercise bounded delivery")
                expected.removeAll()
            }
        }
        precondition(runtime.output.count == 2 && inactive.pendingDiagnostics.isEmpty)
        runtime.stop()
        print("diagnostic-delivery-pass")
    }
}
"""


SURFACE_LIFETIME = r"""
import Foundation
final class NativeView {}
final class NativeWindow {}
struct Surface { let screenID: UInt32; let window: NativeWindow; let webView: NativeView }
enum DispatchQueue {
    final class Scheduler {
        private var callbacks: [(DispatchTime, ()->Void)] = []
        private(set) var now = DispatchTime(uptimeNanoseconds: 0)
        var count: Int { callbacks.count }
        func asyncAfter(deadline: DispatchTime, execute: @escaping ()->Void) { callbacks.append((deadline, execute)) }
        func runNext() {
            let index = callbacks.indices.min { callbacks[$0].0 < callbacks[$1].0 }!
            let (deadline, execute) = callbacks.remove(at: index)
            now = deadline
            execute()
        }
        func drain() { while count > 0 { runNext() } }
    }
    @MainActor static let main = Scheduler()
}
struct DispatchTime: Comparable {
    let uptimeNanoseconds: UInt64
    @MainActor static func now() -> Self { DispatchQueue.main.now }
    static func + (base: Self, seconds: Double) -> Self {
        Self(uptimeNanoseconds: base.uptimeNanoseconds + UInt64(seconds * 1_000_000_000))
    }
    static func < (left: Self, right: Self) -> Bool { left.uptimeNanoseconds < right.uptimeNanoseconds }
}
struct ProcessInfo {
    @MainActor static var processInfo = Self()
    var arguments: [String] = ["fixture"]
}
@MainActor final class Host {
    static let webNavigationProbeArgument = "--mwx-debug-web-nav-probe"
    var surfaces: [UInt32:Surface] = [:]
    var called: [String] = []
    var capturesEnabled = false
    func debugEvidenceOutputDirectory() -> URL? { capturesEnabled ? URL(fileURLWithPath: "/test") : nil }
    private func record(_ event: String, _ webView: NativeView, _ screenID: UInt32) {
        precondition(surfaces[screenID]?.webView === webView, "a stale view passed the original endpoint guard")
        called.append("\(screenID):\(event)")
    }
    func collectDebugDOMEvidence(from: NativeView, screenID: UInt32, reason: String) { record(reason, from, screenID) }
    func captureDebugWebSnapshot(from: NativeView, screenID: UInt32, reason: String, outputDirectory: URL) { record("snapshot "+reason, from, screenID) }
    func dispatchDebugInteractionEvidence(to: NativeView, screenID: UInt32) { record("interaction", to, screenID) }
    func runNavigationProbeClickStage(from: NativeView, screenID: UInt32) { record("navigation", from, screenID) }
    PRODUCTION
}
@main enum Check {
    @MainActor static func main() {

        let h = Host()
        let scheduler = DispatchQueue.main
        func install(_ id: UInt32) {
            h.surfaces[id] = .init(screenID:id, window:NativeWindow(), webView:NativeView())
        }
        install(4)
        h.scheduleDebugEvidenceIfNeeded()
        h.scheduleWebNavigationProbeIfNeeded()
        precondition(scheduler.count == 0, "opt-out unexpectedly scheduled diagnostics")
        h.capturesEnabled = true
        ProcessInfo.processInfo.arguments.append(Host.webNavigationProbeArgument)
        weak let oldView = h.surfaces[4]!.webView
        weak let oldWindow = h.surfaces[4]!.window
        h.scheduleDebugEvidenceIfNeeded()
        let scheduledEvidence = scheduler.count
        h.surfaces[4] = nil
        let evidenceRetired = oldView == nil && oldWindow == nil
        install(4)
        scheduler.drain()

        weak let probeView = h.surfaces[4]!.webView
        weak let probeWindow = h.surfaces[4]!.window
        h.scheduleWebNavigationProbeIfNeeded()
        let scheduledNavigation = scheduler.count
        h.surfaces[4] = nil
        let navigationRetired = probeView == nil && probeWindow == nil
        install(4)
        scheduler.drain()
        precondition(h.called.isEmpty, "old evidence or navigation ran on the replacement")
        h.scheduleDebugEvidenceIfNeeded()
        h.scheduleWebNavigationProbeIfNeeded()
        scheduler.drain()
        precondition(scheduledEvidence == 2 && scheduledNavigation == 1)
        precondition(h.called == ["4:ready","4:snapshot ready","4:navigation","4:interaction","4:after-interaction","4:snapshot after-interaction"])
        h.called.removeAll()
        h.scheduleDebugEvidenceIfNeeded()
        scheduler.runNext()
        scheduler.runNext()
        weak let stageTwoView = h.surfaces[4]!.webView
        weak let stageTwoWindow = h.surfaces[4]!.window
        h.surfaces[4] = nil
        let stageTwoRetired = stageTwoView == nil && stageTwoWindow == nil
        install(4)
        scheduler.drain()
        precondition(h.called == ["4:ready","4:snapshot ready","4:interaction"], "stale Stage 2 evidence was emitted")
        h.called.removeAll()
        install(2)
        let externallyRetained = h.surfaces[4]!.webView
        h.scheduleDebugEvidenceIfNeeded()
        h.scheduleWebNavigationProbeIfNeeded()
        install(4)
        withExtendedLifetime(externallyRetained) { scheduler.drain() }
        precondition(h.called == ["2:ready","2:snapshot ready","2:navigation","2:interaction",
                                  "2:after-interaction","2:snapshot after-interaction"],
                     "a still-alive retired view interfered with the unchanged screen")
        print("debug-retire", evidenceRetired, navigationRetired, stageTwoRetired)
    }
}
"""


class WebDiagnosticDeliveryTests(unittest.TestCase):
    def test_delayed_debug_evidence_does_not_retain_replaced_native_surfaces(self):
        swift = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not swift:
            self.skipTest("swiftc unavailable")
        methods = (
            ("DebugEvidence", "func scheduleDebugEvidenceIfNeeded()"),
            ("NavigationProbe", "func scheduleWebNavigationProbeIfNeeded()"),
        )
        parent = os.environ.get("MWX_WEB_DIAGNOSTIC_COMPARE_WITH")
        with tempfile.TemporaryDirectory(prefix="mwx-web-debug-evidence-") as raw:
            folder = Path(raw)
            for revision in (None, parent) if parent else (None,):
                extracted = []
                for leaf, signature in methods:
                    path = WEB / ("Host" if revision else "Diagnostics") / f"DedicatedWebWallpaperHostPlaceholderAdapter+{leaf}.swift"
                    text = path.read_text() if revision is None else subprocess.check_output(
                        ["git", "show", f"{revision}:{path.relative_to(ROOT).as_posix()}"], cwd=ROOT, text=True
                    )
                    extracted.append(source_block(text, signature))
                (folder / "Harness.swift").write_text(SURFACE_LIFETIME.replace("PRODUCTION", "\n".join(extracted)))
                for mode in ("-Onone", "-O"):
                    with self.subTest(revision=revision, mode=mode):
                        flags = ["-D", "DEBUG"]
                        compile = subprocess.run([swift, "-swift-version", "6", mode, "-parse-as-library",
                                                  *flags, "Harness.swift", "-o", "probe"],
                                                 cwd=raw, capture_output=True, text=True, timeout=80)
                        self.assertEqual(compile.returncode, 0, compile.stderr)
                        run = subprocess.run(["./probe"], cwd=raw, capture_output=True, text=True, timeout=20)
                        self.assertEqual(run.returncode, 0, run.stderr)
                        expected = "debug-retire false false false" if revision else "debug-retire true true true"
                        self.assertEqual(run.stdout.strip(), expected)
                        print("historical" if revision else "candidate", mode, run.stdout.strip())

    @unittest.skipUnless(os.uname().sysname == "Darwin", "AppKit bitmap")
    def test_snapshot_luma_and_motion_use_the_same_pixel_order(self):
        evidence = (WEB / "Diagnostics/DedicatedWebWallpaperHostPlaceholderAdapter+DebugEvidence.swift").read_text()
        metrics = source_block(evidence, "static func snapshotMetrics(")
        motion = source_block(evidence, "static func snapshotMotionMetrics(")
        fixture = """
import AppKit
@main enum Check {
    METRICS
    MOTION
    static func main() {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 8, bitsPerPixel: 32)!
        let rgba = image.bitmapData!
        rgba.update(from: [0, 0, 0, 255, 255, 255, 255, 255], count: 8)
        let first = snapshotMetrics(image)
        precondition(first.samples.count == 2 && first.samples[0] == 0 && first.samples[1] > 0.99)
        precondition(abs(first.averageLuma - 0.5) < 0.01 && abs(first.lumaStdDev - 0.5) < 0.01)
        precondition(first.nonBlackRatio == 0.5 && first.whiteRatio == 0.5 && first.coloredRatio == 0)
        rgba[0] = 255
        let next = snapshotMetrics(image)
        precondition(next.coloredRatio == 0.5 && next.nonBlackRatio == 1)
        precondition(snapshotMotionMetrics(from: first.samples, to: next.samples)?.changedRatio == 0.5)
        precondition(snapshotMotionMetrics(from: first.samples, to: []) == nil)
    }
}
""".replace("METRICS", metrics).replace("MOTION", motion)
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "Snapshot.swift").write_text(fixture)
            subprocess.run([os.environ.get("SWIFTC") or "swiftc", "-parse-as-library", "Snapshot.swift", "-o", "probe"],
                           cwd=directory, check=True, timeout=80)
            subprocess.run(["./probe"], cwd=directory, check=True, timeout=20)

    def test_release_compiles_probe_files_without_any_host_or_surface_types(self):
        swift = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not swift:
            self.skipTest("swiftc unavailable")
        sources = sorted((WEB / "Diagnostics").glob("*.swift"))
        self.assertTrue(sources)
        subprocess.run([swift, "-typecheck", *sources], check=True, timeout=80)

    def test_latest_record_and_bounded_delivery_match_the_debug_history(self):
        swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not swiftc:
            self.skipTest("swiftc unavailable")
        store = (WEB / "Diagnostics/WebRuntimeDiagnosticsStore.swift").read_text()
        if os.uname().sysname == "Linux":
            store = store.replace("import CoreGraphics", "typealias CGDirectDisplayID = UInt32")
        runtime = (WEB / "Process/WebDaemonRuntime.swift").read_text()
        start = runtime.index("        diagnosticObserver = NotificationCenter.default.addObserver(")
        observer = runtime[start:runtime.index("\n#endif", start)]
        harness = HARNESS.replace("// OBSERVER", observer)
        harness = harness.replace("// FLUSH", source_block(runtime, "    private func flushDiagnostics()"))
        with tempfile.TemporaryDirectory(prefix="mwx-web-diagnostic-delivery-") as tmp:
            directory = Path(tmp)
            (directory / "Harness.swift").write_text(harness)
            (directory / "Store.swift").write_text(store)
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    compile_result = subprocess.run([
                        swiftc, "-swift-version", "6", "-D", "DEBUG", mode, "-parse-as-library",
                        "Harness.swift", "Store.swift", "-o", "probe"
                    ], cwd=tmp, capture_output=True, text=True, timeout=90)
                    self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
                    probe = subprocess.run(["./probe"], cwd=tmp, capture_output=True, text=True, timeout=20)
                    self.assertEqual(probe.returncode, 0, probe.stderr)
                    self.assertIn("diagnostic-delivery-pass", probe.stdout)
