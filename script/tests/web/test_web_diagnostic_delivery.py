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


class WebDiagnosticDeliveryTests(unittest.TestCase):
    def test_latest_record_and_bounded_delivery_match_the_debug_history(self):
        swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not swiftc:
            self.skipTest("swiftc unavailable")
        store = (WEB / "Host/WebRuntimeDiagnosticsStore.swift").read_text()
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
