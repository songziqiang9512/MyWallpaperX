"""Real pipe delivery while AppKit main is blocked; product codecs and mailbox."""
import sys as _sys
from pathlib import Path as _Path
_sys.path.insert(0, str(_Path(__file__).resolve().parents[2] / "web"))

import shutil
import importlib.util
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]

with patch.object(sys, "path", [str(ROOT / "script"), str(ROOT / "script/web"), *sys.path]):
    import playback_process_isolation_benchmark as benchmark
    from web_debug_defaults import DEBUG_DEFAULTS_PREFIX, make_debug_defaults_suite

HARNESS = r'''
import Foundation

@main enum Harness {
    static func expect(_ value: Bool, _ reason: String) {
        precondition(value, reason)
    }

    static func main() throws {
        let id = UUID()
        let request = WallpaperEngine.WebWallpaperLaunchRequest(id: id,
            entryURL: URL(fileURLWithPath: "/fixture/index.html"),
            rootURL: URL(fileURLWithPath: "/fixture"), propertiesJSON: "{\"value\":1}",
            source: .steamWorkshop, recordID: "fixture", language: "en-us",
            runtimeProfile: .standard, multiDisplayEnabled: true, allowedNetworkHosts: ["example.com"])
        let state = WallpaperEngine.WebWallpaperRuntimeState(paused: true,
            volume: 0.6, playbackRate: 1.25, spectrumLevels: nil)
        let data = try DaemonNewlineJSON.encode(WebDaemonEnvelope(requestID: id,
            payload: WebDaemonCommand.launch(.init(request, state: state))))
        let decoded = try JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: data)
        guard case let .launch(launch) = decoded.payload else { fatalError("launch roundtrip") }
        expect(decoded.requestID == id && decoded.version == 2, "envelope identity")
        expect(launch.request(id: id).propertiesJSON == request.propertiesJSON
            && launch.state.paused && launch.state.playbackRate == 1.25
            && launch.allowedNetworkHosts == ["example.com"]
            && launch.request(id: id).allowedNetworkHosts == request.allowedNetworkHosts, "immutable launch roundtrip")
        expect(launch.request(id: id).resourceLifetime == nil, "leases stay in parent")

        var song = SystemMediaSnapshot.empty
        song.enabled = true; song.epoch = 1; song.sessionID = "track"; song.sessionGeneration = 1
        song.media.current = Data(repeating: 1, count: 16 * 1_024 * 1_024)
        song.webThumbnail = "data:image/png;base64," + String(repeating: "A", count: 100_000)
        let fullMedia = WebDaemonMediaSnapshot(song, previous: nil)
        let encodedMedia = try JSONEncoder().encode(fullMedia)
        expect(encodedMedia.count < 150_000, "Web must not transport Scene original artwork")
        let resolvedMedia = fullMedia.resolve(previous: nil)!
        expect(resolvedMedia.media.current == nil && resolvedMedia.webThumbnail == song.webThumbnail, "Web projection preserves only its own cover")
        let metadata = WebDaemonMediaSnapshot(song, previous: fullMedia.artworkKey)
        let encodedMetadata = try JSONEncoder().encode(metadata)
        expect(encodedMetadata.count < 2_000, "timeline updates must not reencode the cover")
        expect(metadata.resolve(previous: resolvedMedia)?.webThumbnail == song.webThumbnail, "metadata retains same-identity art")
        var otherTrack = song; otherTrack.sessionGeneration = 2
        expect(metadata.resolve(previous: otherTrack) == nil, "old-track art must not survive ABA")
        expect(metadata.resolve(previous: nil) == nil, "missing complete snapshot requires replay")
        song.webThumbnail = nil
        let clear = WebDaemonMediaSnapshot(song, previous: fullMedia.artworkKey)
        expect(clear.resolve(previous: resolvedMedia)?.webThumbnail == nil, "cover deletion remains an explicit clear")

        let pipe = Pipe()
        let readOne = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            WebDaemonPipeReader.read(from: pipe.fileHandleForReading) { chunk in
                expect(chunk == Data("small-launch".utf8), "fragmented pipe input")
                readOne.signal()
                return false
            }
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data("small-launch".utf8))
        let consumedWhileOpen = readOne.wait(timeout: .now() + 1) == .success
        try pipe.fileHandleForWriting.close()
        expect(consumedWhileOpen, "small controls must not wait for EOF or a full read buffer")

        let mailbox = WebDaemonMailbox<Data>()
        var wakes = 0
        for (text, latest) in [("one", true), ("two", true), ("pause", false), ("three", true), ("four", true)] {
            expect(mailbox.submit(Data(text.utf8), byteCount: text.utf8.count, latest: latest, schedule: { wakes += 1 }), "mailbox admission")
        }
        var controls: [String] = []
        while let item = mailbox.take() { controls.append(String(decoding: item, as: UTF8.self)) }
        expect(controls == ["two", "pause", "four"] && wakes == 1, "control is a latest-value barrier")
        expect(!mailbox.submit(Data(), byteCount: WebDaemonProtocol.maximumFrameBytes + 1, latest: false, schedule: {}), "oversize denied")
        mailbox.close()
        expect(!mailbox.submit(Data(), byteCount: 0, latest: true, schedule: {}), "closed mailbox rejects late work")

        // Commands cross the same mailbox after one successful native decode;
        // the consumer receives that value, including its complete properties.
        let commands = WebDaemonMailbox<WebDaemonCommand>()
        expect(commands.submit(decoded.payload, byteCount: data.count, latest: false, schedule: {}), "typed launch admission")
        expect(commands.submit(.runtime(.pushAudioSpectrum([0.1])), byteCount: 32, latest: true, schedule: {}), "first typed spectrum")
        expect(commands.submit(.runtime(.pushAudioSpectrum([0.2])), byteCount: 32, latest: true, schedule: {}), "latest typed spectrum")
        expect(commands.submit(.runtime(.pause), byteCount: 16, latest: false, schedule: {}), "pause barrier")
        expect(commands.submit(.runtime(.pushAudioSpectrum([0.3])), byteCount: 32, latest: true, schedule: {}), "spectrum after barrier")
        guard case let .launch(current)? = commands.take() else { fatalError("typed launch was lost") }
        expect(current.propertiesJSON == request.propertiesJSON && current.state.playbackRate == 1.25,
               "decoded launch payload reaches the native consumer unchanged")
        guard case let .runtime(.pushAudioSpectrum(spectrumBeforeBarrier))? = commands.take(), spectrumBeforeBarrier == [Float(0.2)],
              case .runtime(.pause)? = commands.take(),
              case let .runtime(.pushAudioSpectrum(spectrumAfterBarrier))? = commands.take(), spectrumAfterBarrier == [Float(0.3)] else {
            fatalError("typed commands lost latest-value/control ordering")
        }
        expect(commands.take() == nil, "typed mailbox drained")
        expect(!commands.submit(.shutdown, byteCount: WebDaemonProtocol.maximumFrameBytes + 1, latest: false, schedule: {}),
               "typed commands retain original byte-count admission")
        commands.close()
        expect(!commands.submit(.shutdown, byteCount: 1, latest: false, schedule: {}), "typed close rejects late commands")

        let path = CommandLine.arguments[1]
        let transport = DaemonProcessTransport(executableURL: URL(fileURLWithPath: "/usr/bin/tee"), arguments: [path])
        try transport.start()
        defer { transport.terminate() }
        let delivery = PlaybackSpectrumDelivery()
        let inbox = SceneAudioSpectrumInbox()
        inbox.setDemand(true)
        inbox.setDemand(false)
        inbox.setDemand(true)
        let demand = inbox.captureDemand
        var route = SceneAudioSpectrumCaptureRoutingState()
        route.update(route: .daemon(demand, generation: 10))
        expect(demand.scopeEpoch != route.scopeEpoch, "daemon and App capture epochs are distinct")
        delivery.configure(overlay: true, web: true, barCount: 28, routing: route,
            scene: .init(generation: 10, demand: demand, transport: transport))
        delivery.setWebTargets([.init(requestID: id, transport: transport)])
        delivery.setVideoTargets([transport])
        let frame = SceneAudioSpectrumRoutedFrame(left: (1...16).map { Float($0) / 32 },
            right: (1...16).map { Float($0) / 64 }, left32: (1...32).map { Float($0) / 64 },
            right32: (1...32).map { Float($0) / 128 }, left64: (1...64).map { Float($0) / 128 },
            right64: (1...64).map { Float($0) / 29 }, captureToken: .init(
                scopeEpoch: route.scopeEpoch, includesCurrentProcessOutput: false))
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            // Separate packets by a control so every engine's payload must reach
            // the real pipe; coalescing uses one latest slot per control segment.
            for _ in 0..<10 {
                delivery.publishOverlay([-0.4, 0.12345679, 1.5, 0.6])
                transport.sendRequired(Data("{}\n".utf8))
                delivery.publishWeb(Array(repeating: 0.4, count: 128))
                transport.sendRequired(Data("{}\n".utf8))
                delivery.publishScene(frame)
                Thread.sleep(forTimeInterval: 0.01)
            }
            finished.signal()
        }
        // Deliberately do not pump the main run loop: parent output callbacks
        // cannot execute here. Capture-to-child publication must still progress.
        Thread.sleep(forTimeInterval: 0.4)
        expect(finished.wait(timeout: .now()) == .success, "worker independent of parent main")
        let lines = try String(contentsOfFile: path, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        expect(lines.contains { $0.contains("setSpectrumLevels") }, "video received during main stall")
        expect(lines.contains { $0.contains("pushAudioSpectrum") }, "web received during main stall")
        expect(lines.contains { $0.contains("publishAudioSpectrum") }, "scene received during main stall")

        // Decode the real producer's pipe bytes, rather than a separately
        // versioned fixture. A protocol bump must not silently sever audio.
        let videoLine = lines.first { $0.contains("setSpectrumLevels") }!
        let video = try JSONDecoder().decode(DaemonCommand.self, from: Data(videoLine.utf8))
        let bars: [Float] = [0, 0.12345679, 1, 0.6]
        expect(video.action == "setSpectrumLevels" && video.spectrumLevels ==
            bars.flatMap { Array(repeating: $0, count: 7) }, "Video keeps clamped and resampled Float levels")

        // The normal Video producer already supplies finished band heights.
        // Preserve signed zero in the snapshot; the wire still uses Foundation.
        let exactBars: [Float] = [0, -0.0, .leastNonzeroMagnitude, 1] + Array(repeating: 0.37, count: 24)
        delivery.publishOverlay(exactBars)
        transport.sendRequired(Data("{}\n".utf8))
        var invalidBars = exactBars
        invalidBars[6] = .infinity
        delivery.publishOverlay(invalidBars)
        expect(delivery.currentOverlayLevels.map(\.bitPattern) == exactBars.map(\.bitPattern),
            "invalid Video frame keeps the last accepted snapshot")
        delivery.configure(overlay: true, web: true, barCount: 12, routing: route,
            scene: .init(generation: 10, demand: demand, transport: transport))
        delivery.publishOverlay(exactBars)
        expect(delivery.currentOverlayLevels.map(\.bitPattern)
            == (0..<12).map { exactBars[$0 * 28 / 12].bitPattern },
            "in-flight old band count still projects to latest Video settings")
        let overlayBarrier = "{\"overlayBarrier\":true}\n"
        transport.sendRequired(Data(overlayBarrier.utf8))
        let overlayDeadline = Date().addingTimeInterval(2)
        var overlayOutput = try String(contentsOfFile: path, encoding: .utf8)
        while !overlayOutput.hasSuffix(overlayBarrier) && Date() < overlayDeadline {
            Thread.sleep(forTimeInterval: 0.01)
            overlayOutput = try String(contentsOfFile: path, encoding: .utf8)
        }
        expect(overlayOutput.hasSuffix(overlayBarrier), "ordered Video overlay barrier must reach the pipe")
        let deliveredVideo = overlayOutput.split(separator: "\n").compactMap { line in
                try? JSONDecoder().decode(DaemonCommand.self, from: Data(line.utf8))
            }.compactMap(\.spectrumLevels)
        expect(deliveredVideo.suffix(2).first == exactBars
            && deliveredVideo.last == delivery.currentOverlayLevels,
            "Video IPC preserves the exact-match and mismatched packets in order")
        delivery.configure(overlay: true, web: true, barCount: 28, routing: route,
            scene: .init(generation: 10, demand: demand, transport: transport))

        let sceneLine = lines.first { $0.contains("publishAudioSpectrum") }!
        let sceneCommand = try SceneDaemonProtocol.decodeCommand(Data(sceneLine.utf8)).get()
        guard case let .publishAudioSpectrum(audio) = sceneCommand else { fatalError("Scene audio command") }
        func publish(_ audio: SceneDaemonAudioSpectrumFrame) -> Bool {
            inbox.publishSystemCapture(left: audio.left, right: audio.right,
                left32: audio.left32, right32: audio.right32,
                left64: audio.left64, right64: audio.right64, token: audio.captureToken)
        }
        expect(audio.captureToken.scopeEpoch == demand.scopeEpoch
            && audio.captureToken.includesCurrentProcessOutput == demand.includesCurrentProcessOutput,
            "Scene receives its demand scope, not the source tap token")
        expect(publish(audio), "current daemon scope accepts the real wire frame")
        let received = inbox.latest()
        expect(received.generation > 0 && received.left == frame.left && received.right == frame.right
            && received.left32 == frame.left32 && received.right32 == frame.right32
            && received.left64 == frame.left64 && received.right64 == frame.right64,
            "all six stereo arrays survive producer, transport, decoder and inbox")
        inbox.setDemand(false)
        expect(inbox.latest().isSilent, "withdrawal clears Scene replay")
        expect(!publish(audio), "late decoded frame cannot refill a withdrawn inbox")
        inbox.setDemand(true)
        expect(!publish(audio), "old decoded scope cannot refill a restarted inbox")
        var legacy = try JSONSerialization.jsonObject(with: Data(sceneLine.utf8)) as! [String: Any]
        legacy["v"] = SceneDaemonProtocol.version - 1
        expect(SceneDaemonProtocol.decodeCommand(try JSONSerialization.data(withJSONObject: legacy))
            == .failure(.unsupportedVersion(SceneDaemonProtocol.version - 1)),
            "repair must not weaken strict protocol admission")

        // A new daemon reuses its local scope. The capture epoch must still
        // reject the old tap's frame (ABA/generation counterexample).
        route.update(route: .daemon(demand, generation: 11))
        delivery.configure(overlay: false, web: false, barCount: 28, routing: route,
            scene: .init(generation: 11, demand: demand, transport: transport))
        Thread.sleep(forTimeInterval: 0.1)
        let pausedLines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        let pausedPackets = pausedLines.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let videoSilence = pausedPackets.last { $0["action"] as? String == "setSpectrumLevels" }
        expect((videoSilence?["spectrumLevels"] as? [Double]) == Array(repeating: 0, count: 28),
            "pause must clear the old Video endpoint")
        let pausedWeb = pausedLines.compactMap {
            try? JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: Data($0.utf8))
        }
        guard case let .runtime(.pushAudioSpectrum(pausedSilence)) = pausedWeb.last?.payload else {
            fatalError("pause must deliver a final Web packet")
        }
        expect(pausedSilence == Array(repeating: 0, count: 128), "pause clears Web replay in child")
        let before = pausedLines.count
        delivery.publishScene(frame)
        delivery.publishWeb(Array(repeating: 0.9, count: 128))
        delivery.publishOverlay([0.9])
        Thread.sleep(forTimeInterval: 0.1)
        let after = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").count
        expect(before == after, "revoked routes cannot publish into replacements")
        // Exercise the sole production Web delivery owner. It preserves
        // every complete snapshot, stereo/spikes, silence and malformed reset.
        delivery.configure(overlay: false, web: true, barCount: 28, routing: route, scene: nil)
        let stereo = Array(repeating: Float(0.2), count: 64) + Array(repeating: Float(1.5), count: 64)
        for index in 0..<120 {
            let levels = index.isMultiple(of: 2) ? stereo : Array(repeating: Float(0.8), count: 128)
            expect(delivery.publishWeb(levels), "valid frame admitted with video overlay off")
            expect(delivery.currentWebLevels == levels, "no second response curve or cadence gate")
        }
        expect(!delivery.publishWeb(Array(repeating: 0.4, count: 127)), "wrong count rejected")
        expect(delivery.currentWebLevels.isEmpty, "wrong count clears replay")
        var invalid = stereo; invalid[7] = .nan
        expect(!delivery.publishWeb(invalid), "nonfinite rejected")
        expect(delivery.currentWebLevels.isEmpty, "nonfinite clears replay")
        transport.sendRequired(Data("{}\n".utf8))
        Thread.sleep(forTimeInterval: 0.1)
        let frames = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        let delivered = frames.compactMap { try? JSONDecoder().decode(WebDaemonEnvelope<WebDaemonCommand>.self, from: Data($0.utf8)) }
        guard case let .runtime(.pushAudioSpectrum(silence)) = delivered.last?.payload else { fatalError("missing Web output") }
        expect(silence.count == 128 && silence.allSatisfy { $0 == 0 }, "malformed capture publishes typed silence")
        expect(delivery.publishWeb(Array(repeating: 0, count: 128)), "silence admitted")
        expect(delivery.currentWebLevels.allSatisfy { $0 == 0 }, "silence retained")
        delivery.configure(overlay: false, web: false, barCount: 28, routing: route, scene: nil)
        expect(!delivery.publishWeb(stereo) && delivery.currentWebLevels.isEmpty, "late disabled callbacks cannot seed the next consumer")
        print("playback-process-isolation-pass")
    }
}
'''


@unittest.skipUnless(shutil.which("swiftc"), "Swift is required")
class PlaybackProcessIsolationTests(unittest.TestCase):
    def test_packaged_roles_are_background_before_runtime_configuration(self):
        project = json.loads(subprocess.check_output([
            "plutil", "-convert", "json", "-o", "-", str(ROOT / "MyWallpaperX.xcodeproj/project.pbxproj")
        ], text=True))["objects"]
        target = next(value for value in project.values()
                      if value.get("isa") == "PBXNativeTarget" and value.get("name") == "MyWallpaperX")
        configs = [project[key] for key in project[target["buildConfigurationList"]]["buildConfigurations"]]
        self.assertEqual({config["name"] for config in configs}, {"Debug", "Release"})
        with tempfile.TemporaryDirectory(prefix="mwx-packaged-launch-role-") as tmp:
            directory = Path(tmp)
            swift = directory / "Probe.swift"
            swift.write_text("import AppKit\nlet app = NSApplication.shared\nprint(app.activationPolicy().rawValue)\n")
            probe = directory / "probe"
            compile_result = subprocess.run(["xcrun", "swiftc", str(swift), "-o", str(probe)],
                text=True, capture_output=True, timeout=120)
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            for config in configs:
                app = directory / (config["name"] + ".app")
                executable = app / "Contents/MacOS/Probe"
                executable.parent.mkdir(parents=True)
                shutil.copy2(probe, executable)
                is_agent = config["buildSettings"].get("INFOPLIST_KEY_LSUIElement") in ("YES", "1", True)
                (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
                    "CFBundleIdentifier": "com.mywallpaperx.tests.launch-role." + config["name"].lower(),
                    "CFBundleExecutable": "Probe", "CFBundlePackageType": "APPL", "LSUIElement": is_agent,
                }))
                result = subprocess.run([str(executable)], text=True, capture_output=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr)
                # This precedes configure(), so hiding the Dock later cannot pass.
                self.assertEqual(result.stdout.strip(), "1", config["name"] + ": ordinary App registration")

    def test_web_renderer_launch_policy_keeps_desktop_window_visible_without_activation(self):
        source = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Process/WebDaemonRuntime.swift").read_text()
        configure = source.split("    func configure() {", 1)[1].split("        NSApp.delegate = self", 1)[0]
        harness = r'''
import AppKit
import Darwin
import Foundation
final class HostWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
let app = NSApplication.shared
CONFIGURE
func expect(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
var activated = false
var window: NSWindow?
let activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
    object: app, queue: .main) { _ in activated = true }
let launchObserver = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
    object: app, queue: .main) { _ in
    // Real Web surfaces arrive through IPC after AppKit has launched.
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in
        window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 2, height: 2),
            styleMask: .borderless, backing: .buffered, defer: false)
        window!.backgroundColor = .clear
        window!.isOpaque = false
        window!.ignoresMouseEvents = true
        window!.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        window!.orderFrontRegardless()
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
            let permitsActivation = CommandLine.arguments.contains("--expect-evidence")
            expect(window!.isVisible, "desktop surface must remain visible")
            expect(app.activationPolicy() == (permitsActivation ? .accessory : .prohibited), "renderer policy")
            if !permitsActivation {
                expect(!activated && !app.isActive, "renderer stole foreground activation")
            }
            print("renderer-focus-pass")
            app.terminate(nil)
        }
    }
}
app.run()
'''.replace("CONFIGURE", configure)
        with tempfile.TemporaryDirectory(prefix="mwx-renderer-focus-") as tmp:
            directory = Path(tmp)
            swift = directory / "Focus.swift"
            swift.write_text(harness)
            app = directory / "Focus.app"
            executable = app / "Contents/MacOS/Focus"
            executable.parent.mkdir(parents=True)
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.mywallpaperx.tests.renderer-focus",
                "CFBundleExecutable": "Focus", "CFBundlePackageType": "APPL", "LSUIElement": False,
            }))
            for debug in [True, False]:
                compile_result = subprocess.run(["xcrun", "swiftc", *(["-D", "DEBUG"] if debug else []),
                    str(swift), "-o", str(executable)], text=True, capture_output=True, timeout=120)
                self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
                cases = [[], ["--mwx-debug-web-evidence-dir"]]
                for arguments in cases:
                    if debug and arguments:
                        arguments += ["--expect-evidence"]
                    result = subprocess.run([str(executable), *arguments], text=True,
                        capture_output=True, timeout=20)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("renderer-focus-pass", result.stdout)

    def test_native_gate_does_not_promote_missing_preconditions_to_pass(self):
        spec = importlib.util.spec_from_file_location("isolation_benchmark", ROOT / "script/web/playback_process_isolation_benchmark.py")
        module = importlib.util.module_from_spec(spec)
        with patch.object(sys, "path", [str(ROOT / "script"), str(ROOT / "script/web"), *sys.path]):
            spec.loader.exec_module(module)
        report = {"checks": {"first": True, "second": True}, "notCovered": {},
                  "outcome": "passed", "passed": True}
        self.assertEqual(module.native_outcome(report, 2), "passed")
        incomplete = {"checks": {"first": True}, "notCovered": {"second": "idle process not created"},
                      "outcome": "incomplete", "passed": False}
        self.assertEqual(module.native_outcome(incomplete, 2), "incomplete")
        for invalid in [
            {**incomplete, "passed": True},
            {**report, "checks": {"first": True}},
            {**report, "checks": {"first": True, "second": 1}},
            {**incomplete, "checks": {"first": False}},
            {**incomplete, "notCovered": {"first": "duplicate"}},
        ]:
            self.assertEqual(module.native_outcome(invalid, 2), "failed")

    def test_capture_follows_live_video_targets_and_retains_web_scene_demand(self):
        source = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+SystemAudioSpectrum.swift").read_text()
        lifecycle = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+DaemonSessionLifecycle.swift").read_text()
        methods = source_block(source, "func refreshSystemAudioSpectrumCapture()") + "\n" + source_block(lifecycle, "func refreshVideoSpectrumTargets()")
        support = r'''
import Foundation
final class PlaybackCommandMultiplexer { static let shared = PlaybackCommandMultiplexer(); var isPlaybackPaused = false }
final class SceneDaemonClient { static let shared = SceneDaemonClient(); var spectrumDeliveryTarget: Int? }
final class Recorder {
    var overlay = false, web = false, scene = false
    func setConsumers(overlayEnabled: Bool, webEnabled: Bool, sceneEnabled: Bool,
                      includeCurrentProcessAudio: Bool, sceneCaptureScopeEpoch: UInt64) {
        overlay = overlayEnabled; web = webEnabled; scene = sceneEnabled
    }
}
final class Delivery {
    var targets: [Int] = []
    func setVideoTargets(_ value: [Int]) { targets = value }
    func configure(overlay: Bool, web: Bool, barCount: Int,
                   routing: SceneAudioSpectrumCaptureRoutingState, scene: Int?) {}
}
final class WallpaperEngine {
    final class ProcessState { var isRunning = true }
    final class Session { let process = ProcessState(); let transport = 1 }
    var displaySessions: [Int: Session] = [:]
    var currentSystemAudioSpectrumEnabled = true, currentWebAudioSpectrumRequested = false
    var webWallpaperAudioListening = true, sceneWallpaperAudioListening = true
    var currentWebRequestID: UUID?
    var currentSystemAudioSpectrumBarCount = 28
    var sceneDaemonAudioSpectrumDemand = SceneAudioSpectrumCaptureDemand.none
    var sceneDaemonAudioSpectrumGeneration: UInt64?
    var sceneAudioSpectrumCaptureRouting = SceneAudioSpectrumCaptureRoutingState()
    let spectrumDelivery = Delivery(), systemAudioSpectrumService = Recorder()
'''
        harness = r'''
}
@main enum Harness {
    static func main() {
        let e = WallpaperEngine(), output = e.systemAudioSpectrumService
        e.refreshSystemAudioSpectrumCapture()
        precondition(!output.overlay && !output.web && !output.scene, "enabled setting alone must not capture")
        let session = WallpaperEngine.Session(); e.displaySessions[1] = session
        e.refreshVideoSpectrumTargets()
        precondition(output.overlay && e.spectrumDelivery.targets == [1], "new Video target starts overlay capture")
        session.process.isRunning = false; e.refreshVideoSpectrumTargets()
        precondition(!output.overlay, "dead Video target must not retain capture")
        session.process.isRunning = true
        e.currentWebAudioSpectrumRequested = true
        e.refreshVideoSpectrumTargets()
        precondition(e.currentWebRequestID == nil && output.overlay && output.web,
            "preparing Web demand must not wait for product adoption")
        e.currentWebRequestID = UUID()
        e.displaySessions.removeAll(); e.refreshVideoSpectrumTargets()
        precondition(!output.overlay && output.web, "Video retirement must retain Web demand")
        e.currentWebAudioSpectrumRequested = false
        e.sceneDaemonAudioSpectrumDemand = .init(requiresSpectrum: true,
            includesCurrentProcessOutput: false, scopeEpoch: 7)
        e.sceneDaemonAudioSpectrumGeneration = 1
        e.refreshVideoSpectrumTargets()
        precondition(!output.overlay && output.scene, "Scene independent demand remains active")
        e.displaySessions[1] = session; e.currentSystemAudioSpectrumEnabled = false
        e.refreshVideoSpectrumTargets()
        precondition(!output.overlay && output.scene, "Video setting must not disable Scene")
        PlaybackCommandMultiplexer.shared.isPlaybackPaused = true
        e.refreshVideoSpectrumTargets()
        precondition(!output.overlay && !output.web && !output.scene, "shared pause releases every consumer")
        print("capture-target-demand-pass")
    }
}
'''
        with tempfile.TemporaryDirectory(prefix="mwx-capture-target-demand-") as tmp:
            directory = Path(tmp); swift = directory / "Harness.swift"; binary = directory / "harness"
            swift.write_text(support + methods + harness)
            compile_result = subprocess.run(["xcrun", "swiftc", "-parse-as-library",
                str(ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Media/SceneAudioSpectrum.swift"),
                str(swift), "-o", str(binary)], text=True, capture_output=True, timeout=60)
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            result = subprocess.run([str(binary)], text=True, capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("capture-target-demand-pass", result.stdout)

    def test_protocol_mailbox_and_background_delivery(self):
        with tempfile.TemporaryDirectory(prefix="mwx-process-isolation-") as tmp:
            directory = Path(tmp)
            types = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift").read_text()
            prefix = "import Foundation\nclass WallpaperEngine {}\nfinal class PlaybackResourceLifetime {}\n"
            # The endpoint's real value declarations, without constructing WKWebView.
            (directory / "Types.swift").write_text(prefix + source_block(types, "struct WebWallpaperResourceGrant")
                + "\n" + source_block(types, "struct WebWallpaperPropertyUpdate")
                + "\n" + source_block(types, "extension WallpaperEngine"))
            (directory / "Harness.swift").write_text(HARNESS)
            sources = [
                "MyWallpaperX/Core/DaemonKit/DaemonProcessTransport.swift",
                "MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift",
                "MyWallpaperX/Core/Playback/DaemonProtocol.swift",
                "MyWallpaperX/Core/Playback/PlaybackSpectrumDelivery.swift",
                "MyWallpaperX/Core/Playback/SystemMedia/SystemMediaSnapshot.swift",
                "MyWallpaperX/Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift",
                "MyWallpaperX/Core/SteamWorkshopWeb/Process/WebDaemonProtocol.swift",
                "MyWallpaperX/Core/SteamWorkshopStorage/ScenePlaybackSource.swift",
                "MyWallpaperX/Core/PlaybackControl/PlaybackSurfaceVisibility.swift",
                "MyWallpaperX/Core/SteamWorkshopWeb/Process/WebDaemonIO.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Systems/Media/SceneAudioSpectrum.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift",
                "MyWallpaperX/Core/PlaybackControl/ScenePlaybackShortcut.swift",
                "MyWallpaperX/Core/PlaybackControl/WallpaperEngineCommand.swift",
                "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneScreenTopology.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Systems/Media/SceneMediaThumbnailInbox.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonMediaProtocol.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonProtocol.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonProtocol+UserShortcuts.swift",
            ]
            binary = directory / "harness"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", *[str(ROOT / p) for p in sources],
                str(directory / "Types.swift"), str(directory / "Harness.swift"), "-o", str(binary)],
                text=True, capture_output=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(directory / "pipe.jsonl")],
                text=True, capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("playback-process-isolation-pass", result.stdout)


class PlaybackProcessIsolationCLITests(unittest.TestCase):
    def test_real_launch_confirms_its_suite_and_preserves_native_outcomes(self):
        with tempfile.TemporaryDirectory(prefix="mwx-isolation-cli-") as temporary:
            cases = [("confirmed", False, False), ("missing", False, False), ("foreign", False, False),
                     ("confirmed", True, False), ("confirmed", True, True)]
            for index, (mode, scene, incomplete) in enumerate(cases):
                with self.subTest(log=mode, scene=scene, incomplete=incomplete):
                    root = Path(temporary) / str(index)
                    root.mkdir()
                    output, home, app = root / "report", root / "home", root / "FakeApp"
                    checks = {f"check-{number}": True for number in range(33 if scene else 25)}
                    not_covered = {}
                    if incomplete:
                        checks.pop("check-0")
                        not_covered["check-0"] = "fixture capability unavailable"
                    native = {"checks": checks, "notCovered": not_covered,
                              "outcome": "incomplete" if incomplete else "passed", "passed": not incomplete}
                    app.write_text(f"""#!{sys.executable}
import json, os, sys, time
from pathlib import Path
args = sys.argv[1:]
suite = args[args.index('--mwx-debug-user-defaults-suite') + 1] if '--mwx-debug-user-defaults-suite' in args else None
report = Path(args[args.index('--mwx-debug-web-process-isolation-report') + 1])
(report.parent / 'launch.json').write_text(json.dumps(dict(argv=args, suite=suite, pid=os.getpid(),
    home=os.environ.get('HOME'), fixed_home=os.environ.get('CFFIXED_USER_HOME'))))
if {mode!r} == 'confirmed' and suite:
    print('MWX DEBUG DEFAULTS: suite=' + suite, flush=True)
elif {mode!r} == 'foreign':
    print('MWX DEBUG DEFAULTS: suite={DEBUG_DEFAULTS_PREFIX}other', flush=True)
temporary = report.with_suffix('.tmp')
temporary.write_text({json.dumps(native)!r})
temporary.replace(report)
while True: time.sleep(1)
""")
                    app.chmod(0o755)
                    video_a = root / "video-a.mp4"; video_a.write_bytes(b"video")
                    video_b = root / "video-b.mp4"; video_b.write_bytes(b"video")
                    argv = ["isolation", "--app", str(app), "--runtime-home", str(home),
                            "--output-dir", str(output), "--video-a", str(video_a),
                            "--video-b", str(video_b), "--timeout", "3"]
                    if scene:
                        scene_root = root / "scene"
                        scene_root.mkdir()
                        argv += ["--scene-root", str(scene_root)]
                    identity = {"fixture": "signature-boundary"}

                    def cleanup(suite, environment):
                        launched = json.loads((output / "launch.json").read_text())
                        self.assertEqual(suite, launched["suite"])
                        self.assertEqual(environment["HOME"], launched["home"])
                        self.assertEqual(environment["CFFIXED_USER_HOME"], launched["fixed_home"])
                        stopped = terminate.call_args.args[0]
                        self.assertEqual(stopped.pid, launched["pid"])
                        self.assertIsNotNone(stopped.poll(), "suite cleanup preceded the owned process exit")

                    with patch.object(sys, "argv", argv), \
                         patch.object(benchmark, "stage_signed_app", return_value=(app, identity)) as stage, \
                         patch.object(benchmark, "verify_staged_app") as verify, \
                         patch.object(benchmark, "discard_staged_app") as discard, \
                         patch.object(benchmark, "make_debug_defaults_suite",
                            wraps=make_debug_defaults_suite, create=True) as make_suite, \
                         patch.object(benchmark, "terminate_process", wraps=benchmark.terminate_process) as terminate, \
                         patch.object(benchmark, "delete_debug_defaults_suite",
                            side_effect=cleanup, create=True) as delete_suite:
                        result = benchmark.main()
                    launched = json.loads((output / "launch.json").read_text())
                    report = json.loads((output / "report.json").read_text())
                    self.assertEqual(launched["argv"].count("--mwx-debug-user-defaults-suite"), 1, launched)
                    self.assertTrue(launched["suite"].startswith(DEBUG_DEFAULTS_PREFIX))
                    make_suite.assert_called_once_with()
                    delete_suite.assert_called_once()
                    terminate.assert_called_once()
                    stage.assert_called_once_with(app, output.resolve())
                    verify.assert_called_once_with(identity)
                    self.assertEqual(launched["home"], str(home.resolve()))
                    self.assertEqual(launched["fixed_home"], launched["home"])
                    if scene:
                        flag = launched["argv"].index("--mwx-debug-isolation-scene-root")
                        self.assertEqual(launched["argv"][flag + 1], str(scene_root.resolve()))
                    self.assertEqual(report["result"], native)
                    confirmed = mode == "confirmed"
                    outcome = ("incomplete" if incomplete else "passed") if confirmed else "failed"
                    self.assertEqual(result, {"passed": 0, "incomplete": 2, "failed": 1}[outcome])
                    self.assertEqual(report["outcome"], outcome)
                    self.assertEqual(report["passed"], outcome == "passed")
                    self.assertEqual(report.get("debug_defaults_suite"), launched["suite"] if confirmed else None)
                    if outcome == "passed":
                        discard.assert_called_once_with(identity)
                    else:
                        discard.assert_not_called()

    def test_failed_popen_cleans_only_its_suite_without_discarding_stage(self):
        with tempfile.TemporaryDirectory(prefix="mwx-isolation-cli-exec-") as temporary:
            root = Path(temporary)
            app, home, output = root / "InvalidApp", root / "home", root / "report"
            app.write_text("not an executable format\n")
            app.chmod(0o755)
            video_a = root / "video-a.mp4"; video_a.write_bytes(b"video")
            video_b = root / "video-b.mp4"; video_b.write_bytes(b"video")
            argv = ["isolation", "--app", str(app), "--runtime-home", str(home), "--output-dir", str(output),
                    "--video-a", str(video_a), "--video-b", str(video_b)]
            with patch.object(sys, "argv", argv), \
                 patch.object(benchmark, "stage_signed_app", return_value=(app, {})) as stage, \
                 patch.object(benchmark, "verify_staged_app") as verify, \
                 patch.object(benchmark, "discard_staged_app") as discard, \
                 patch.object(benchmark, "make_debug_defaults_suite",
                    wraps=make_debug_defaults_suite, create=True) as make_suite, \
                 patch.object(benchmark, "terminate_process", wraps=benchmark.terminate_process) as terminate, \
                 patch.object(benchmark, "delete_debug_defaults_suite", create=True) as delete_suite:
                with self.assertRaises(OSError):
                    benchmark.main()
            make_suite.assert_called_once_with()
            delete_suite.assert_called_once()
            suite, environment = delete_suite.call_args.args
            self.assertTrue(suite.startswith(DEBUG_DEFAULTS_PREFIX))
            self.assertEqual(environment["HOME"], str(home.resolve()))
            self.assertEqual(environment["CFFIXED_USER_HOME"], environment["HOME"])
            stage.assert_called_once_with(app, output.resolve())
            verify.assert_not_called()
            discard.assert_not_called()
            terminate.assert_not_called()
