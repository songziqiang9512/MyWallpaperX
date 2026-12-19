"""DEBUG observation receives real resource-gauge samples without changing retirement."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from script.tests.scene.test_scene_wallpaper_async_launch import function_body

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = r"""
import Foundation

private struct Device { let currentAllocatedSize: Int }
private struct Renderer { let device: Device }
private struct MetalView { let renderer: Renderer; let renderTargetResidentByteCost: Int }
private final class Surface {
    let metalView: MetalView
    init(metalView: MetalView) { self.metalView = metalView }
}
private final class SceneDesktopWallpaperSession {
    let surfaces: [Int: Surface]
    let retiringSurfaces: [Int: Surface]
    init(surfaces: [Int: Surface] = [:], retiringSurfaces: [Int: Surface] = [:]) {
        self.surfaces = surfaces
        self.retiringSurfaces = retiringSurfaces
    }
}
private final class SceneResourceBudget {
    static let shared = SceneResourceBudget()
    var snapshot = (residentBytes: 0, decodedBytes: 0, rejectionCount: 0)
}
private final class Host {
    var activeSession: SceneDesktopWallpaperSession?
    var candidateSession: SceneDesktopWallpaperSession?
    var unconfirmedPromotion: (requestID: UUID, previous: SceneDesktopWallpaperSession?)?
    var retiringSessions: [Int: SceneDesktopWallpaperSession] = [:]
    // ACTUAL_HOST_SAMPLE
}
private final class SceneDaemonRuntime {
    let host = Host()
    var isShuttingDown = false
    var statsTimer: DebugTimer?
    let writer = Writer()
    static func encode(_ event: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: event) }
    func productPerformanceReceipt() -> [String: Any]? { nil }
    func emit(_ event: [String: Any]) { fatalError("non-test transport") }
    // ACTUAL_STATS_TIMER
}
private enum SceneDaemonProtocol { static let version = 2 }
private struct Clock {
    static func now() -> Self { Self() }
    static func + (lhs: Self, rhs: Int) -> Self { lhs }
}
private final class DebugTimer {
    var sample: (() -> Void)?
    func setEventHandler(handler: @escaping () -> Void) { sample = handler }
    func schedule(deadline: Clock, repeating: Int) { precondition(repeating == 1) }
    func resume() {}
}
private enum DispatchSource {
    static func makeTimerSource(queue: DispatchQueue) -> DebugTimer {
        return DebugTimer()
    }
}
private final class Writer {
    var data: Data?
    func sendLatestStats(_ data: Data) { self.data = data }
}

@main private enum MemoryReceipt {
    static func main() throws {
        let daemon = SceneDaemonRuntime()
        let host = daemon.host
        daemon.installStatsTimer()
        func sample() throws -> [String: Any] {
            daemon.statsTimer?.sample?()
            return try JSONSerialization.jsonObject(with: daemon.writer.data!) as! [String: Any]
        }
        let baseline = try sample()
        SceneResourceBudget.shared.snapshot = (residentBytes: 512, decodedBytes: 16, rejectionCount: 2)
        let device = Device(currentAllocatedSize: 640)
        let active = Surface(metalView: MetalView(renderer: .init(device: device), renderTargetResidentByteCost: 32))
        let retiring = Surface(metalView: MetalView(renderer: .init(device: device), renderTargetResidentByteCost: 48))
        let standby = Surface(metalView: MetalView(renderer: .init(device: device), renderTargetResidentByteCost: 24))
        host.activeSession = .init(surfaces: [1: active])
        host.candidateSession = .init()
        host.unconfirmedPromotion = (UUID(), .init(surfaces: [3: standby]))
        host.retiringSessions[1] = .init(retiringSurfaces: [2: retiring])
        let overlap = try sample()
        // A nested callback during promotion may see the active object twice.
        // Native surface identity also guards an overlapping retired slot.
        host.candidateSession = host.activeSession
        host.retiringSessions[7] = host.unconfirmedPromotion?.previous
        host.retiringSessions[1] = .init(retiringSurfaces: [2: retiring, 3: standby])
        let promoting = try sample()
        host.candidateSession = nil
        host.unconfirmedPromotion = nil
        host.retiringSessions.removeAll()
        SceneResourceBudget.shared.snapshot = (residentBytes: 110, decodedBytes: 8, rejectionCount: 2)
        let light = try sample()
        host.activeSession = nil
        // With no Surface, a budget-held asynchronous resource is still observable.
        SceneResourceBudget.shared.snapshot = (residentBytes: 8, decodedBytes: 3, rejectionCount: 2)
        let draining = try sample()
        let data = try JSONSerialization.data(withJSONObject: [baseline, overlap, promoting, light, draining])
        print(String(decoding: data, as: UTF8.self))
    }
}
"""


class SceneMemoryResidencyReceiptTests(unittest.TestCase):
    def test_stats_distinguish_resource_accounting_from_missing_device(self):
        host = (SCENE / "Runtime/Session/SceneDesktopWallpaperHost.swift").read_text()
        runtime = (SCENE / "Runtime/IPC/SceneDaemonRuntime.swift").read_text()
        methods = {
            "// ACTUAL_HOST_SAMPLE": (
                "func refreshPerformanceResourceGauges() -> [String: UInt64]", host),
            "// ACTUAL_STATS_TIMER": ("func installStatsTimer()", runtime),
        }
        source = FIXTURE
        for marker, (signature, product) in methods.items():
            source = source.replace(marker, signature + " " + function_body(product, signature))
        compiler = [os.environ["SWIFTC"]] if "SWIFTC" in os.environ else (
            ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"]
        )
        hub = SCENE / "Diagnostics/ScenePerformanceCounterHub.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-scene-memory-receipt-") as folder:
            target = Path(folder) / "Fixture.swift"
            binary = Path(folder) / "test"
            target.write_text(source)
            for flags in ("-Onone", "-O"):
                with self.subTest(flags=flags):
                    compile = subprocess.run([*compiler, flags, "-D", "DEBUG", "-parse-as-library", "-warnings-as-errors",
                        str(hub), str(target), "-o", str(binary)], capture_output=True, text=True, timeout=60)
                    self.assertEqual(compile.returncode, 0, compile.stdout + compile.stderr)
                    result = subprocess.run([binary], text=True, capture_output=True, timeout=15)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    idle, overlap, promoting, light, draining = json.loads(result.stdout)
                    self.assertTrue(all(x["event"] == "frameStats" and x["daemonPID"] > 0 for x in (idle, overlap, promoting, light, draining)))
                    self.assertNotIn("metalDeviceAllocatedBytes", idle["resourceResidency"])
                    self.assertEqual(idle["gpuAllocatedBytes"], 0)
                    self.assertEqual(overlap["resourceResidency"], {
                        "sceneResidentBytes": 512, "sceneDecodedBytes": 16, "renderTargetPoolBytes": 104,
                        "admissionRejections": 2, "activeSessions": 1,
                        "candidateSessions": 1, "standbySessions": 1, "retiringSessions": 1, "metalDeviceAllocatedBytes": 640})
                    self.assertEqual(overlap["renderTargetPoolBytes"], 104)
                    self.assertEqual(promoting["renderTargetPoolBytes"], 104)
                    self.assertEqual(promoting["resourceResidency"], dict(overlap["resourceResidency"], candidateSessions=0))
                    self.assertEqual(light["resourceResidency"], {
                        "sceneResidentBytes": 110, "sceneDecodedBytes": 8, "renderTargetPoolBytes": 32,
                        "admissionRejections": 2, "activeSessions": 1,
                        "candidateSessions": 0, "standbySessions": 0, "retiringSessions": 0, "metalDeviceAllocatedBytes": 640})
                    self.assertEqual(light["renderTargetPoolBytes"], 32)
                    self.assertNotIn("metalDeviceAllocatedBytes", draining["resourceResidency"])
                    self.assertEqual(draining["resourceResidency"]["sceneResidentBytes"], 8)
                    self.assertEqual(draining["resourceResidency"]["sceneDecodedBytes"], 3)
                    self.assertEqual(draining["renderTargetPoolBytes"], 0)
                    print(flags, "actual 1Hz producer: 5 accounting/overlap/no-device contexts")
