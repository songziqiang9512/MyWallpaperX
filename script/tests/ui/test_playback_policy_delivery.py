"""Execute production adapters and IPC replay with captured transport boundaries."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from script.tests.steam.test_steam_library_interactions import method

ROOT = Path(__file__).resolve().parents[3]
CORE = ROOT / "MyWallpaperX/Core"

HARNESS = r'''
import Foundation
enum ContentKind { case video, web }
enum WebWallpaperRuntimeCommand { case pause, resume(playbackRate: Float), setFrameRateSuggestion(Int?) }
final class WallpaperManager {
    static let shared = WallpaperManager()
    func stopCurrentPlayback() {}
    func setMuted(_ value: Bool) {}
}
final class WebDaemonHostAdapter { var hasLivePlayback = false }
final class WallpaperEngine {
    static let shared = WallpaperEngine()
    struct RunningProcess { var isRunning = true }
    final class DisplayDaemonSession {
        var process = RunningProcess()
        var isClosingVideoInput = false
        var transport: DisplayDaemonSession { self }
        func sendRequired(_ data: Data) { commands.append(try! JSONDecoder().decode(DaemonCommand.self, from: data)) }
        var nextRequestID = 0
        var latestRequestedPlayRequestID: Int?
        var latestPreparedPlayRequestID: Int?
        var latestCommittedPlayRequestID: Int?
        var latestReadyPlayRequestID: Int?
        var commands: [DaemonCommand] = []
    }
    var playbackPaused = false
    var currentPlaybackContentKind: ContentKind = .video
    let dedicatedWebHostAdapter: AnyObject = WebDaemonHostAdapter()
    var currentWebRequestID: UUID? { didSet { (dedicatedWebHostAdapter as? WebDaemonHostAdapter)?.hasLivePlayback = currentWebRequestID != nil } }
    struct SpectrumDelivery { var currentOverlayLevels: [Float] = [] }
    var spectrumDelivery = SpectrumDelivery()
    var targetPlaybackRate: Float = 1.5
    var displaySessions: [Int: DisplayDaemonSession] = [:]
    var webCommands: [WebWallpaperRuntimeCommand] = []
    var effectiveVolumeNormalized: Float = 0.5
    var currentSystemAudioSpectrumEnabled = false
    var currentSpectrumLevels: [Float] = []
    var currentSystemAudioSpectrumBarCount = 28
    var currentSystemAudioSpectrumColorHex = "FFFFFF"
    var currentSystemAudioSpectrumOffsetX: Float = 0
    var currentSystemAudioSpectrumOffsetY: Float = 0
    var currentSystemAudioSpectrumPeakCapsEnabled = false
    func isPlaying() -> Bool { !playbackPaused }
    func setVolume(_ value: Float) {}
    func refreshSystemAudioSpectrumCapture() {}
    func replayDeferredVideoEndIfNeeded() {}
    func dispatchWebRuntimeCommand(_ command: WebWallpaperRuntimeCommand) { webCommands.append(command) }
    func send(_ command: DaemonCommand, to session: DisplayDaemonSession) { session.commands.append(command) }
    // VIDEO_METHODS
}
enum SceneDaemonProtocolFailure: Error { case invalidPayload(String) }
enum SceneDaemonProtocol {
    static let version = 2
    // SOURCE_ENCODER
}
final class DaemonPlaybackProcessRegistry {
    static let shared = DaemonPlaybackProcessRegistry()
    var acceptsNewProcesses = true
}
final class SceneDaemonClient: PlaybackEngineControlling {
    let engineKind: PlaybackEngineKind = .scene
    var stopPlaybackRequested: (() -> Void)?
    var isPaused = false, endpointReady = false
    var hasRequestRetirementControl = false
    var sessionGeneration: UInt64 = 1
    var scriptStorageResets: [String: ScriptStorageReset] = [:]
    func advanceScriptStorageResets() {}
    // RESET_STATE
    var idleTransport: NSObject?
    var sourceSchemaVersion: Int?
    var localStops=0
    var isPlaying: Bool { activeIntent != nil && !isPaused }
    var activeIntent: ScenePlaybackLoadRequest?, pendingIntent: ScenePlaybackLoadRequest?
    var pendingRequestID: UUID?
    struct Lifetime { let lifetime: Int }
    var pendingResourceLifetime: Lifetime?
    var requestResourceLifetimes: [UUID: Int] = [:]
    var animationFrameRate: AnimationFrameRate = .standard
    var sceneRenderQuality = SceneRenderQuality()
    var commands: [[String: Any]] = []
    var launchFailures: [[String: Any]] = []
    func handleLaunchState(_ payload: [String: Any]) { launchFailures.append(payload) }
    func send(_ command: [String: Any]) { commands.append(command) }
    func sendDisplayConfiguration() {}
    var fitsCanvas = false
    func requestLaunch(_ request: ScenePlaybackLoadRequest) { pendingIntent = request }
    func applyPropertyValues(_ values: [String: SceneUserPropertyValue], revision: UInt64, recordID: String) -> Bool { false }
    func cancelPendingLaunch(recordID: String) -> Bool { false }
    func stop(postsLaunchState: Bool) {localStops += 1}
    // SCENE_METHODS
}
@main enum Harness {
    static func main() {
        let mux = PlaybackCommandMultiplexer.shared
        let video = VideoPlaybackCommandHandler(), scene = SceneDaemonClient()
        mux.register(video); mux.register(video, as: .web); mux.register(scene)
        let engine = WallpaperEngine.shared
        let session = WallpaperEngine.DisplayDaemonSession()
        engine.displaySessions[1] = session
        precondition(mux.dispatch(.setWebFrameRateSuggestion(30), to: .web))
        guard case .setFrameRateSuggestion(30)? = engine.webCommands.last else {
            fatalError("Web settings must reach preparation even while Video is the current kind")
        }
        precondition(session.commands.isEmpty && scene.commands.isEmpty)
        mux.dispatch(.pause)
        precondition(session.commands.last?.action == "pause")
        precondition(scene.isPaused && scene.commands.isEmpty)
        // Actual prepareVideoSwitch + Video pause-command replay is covered by
        // test_playback_switch_endpoints; this harness keeps multiplexer and
        // Scene pre-handshake/restart delivery at their real production owners.
        // Scene handshake / restart replay must retain a pause received before ready.
        scene.fitsCanvas = true
        scene.pendingIntent = ScenePlaybackLoadRequest(rootURL: URL(fileURLWithPath: "/fixture"),
            propertyOverrides: [:], userPropertyTextures: [:], recordID: "fixture",
            presentation: .init(alignment: .cover, zoom: 150))
        precondition(mux.dispatch(.setSceneRenderQuality(.init(postProcessing: .ultraDisplayHDR, shadows: .medium, volumeLighting: .ultra, reflections: .disabled, textures: .automatic, antiAliasing: .msaa2)), to: .scene))
        precondition(mux.dispatch(.setAnimationFrameRate(AnimationFrameRate(rawValue: 25)!), to: .scene))
        precondition(scene.commands.isEmpty)
        scene.endpointReady = true
        scene.hasRequestRetirementControl = true
        scene.replayPendingIntent()
        precondition(scene.commands.isEmpty, "Retiring sessions must not replay a load")
        scene.hasRequestRetirementControl = false
        scene.idleTransport = NSObject()
        scene.replayPendingIntent()
        precondition(scene.commands.isEmpty, "Idle transports must not replay a load")
        scene.idleTransport = nil
        DaemonPlaybackProcessRegistry.shared.acceptsNewProcesses = false
        scene.replayPendingIntent()
        precondition(scene.commands.isEmpty, "App shutdown must not replay a load")
        DaemonPlaybackProcessRegistry.shared.acceptsNewProcesses = true
        scene.scriptStorageResets["fixture"] = .init(transportGeneration: 0, completion: { _ in })
        scene.replayPendingIntent()
        precondition(scene.commands.isEmpty, "Wait for reset delivery on the current transport")
        scene.scriptStorageResets.removeAll()
        scene.replayPendingIntent()
        precondition(scene.commands.first?["cmd"] as? String == "setCanvasFit")
        precondition(scene.commands.first?["fits"] as? Bool == true)
        let load = scene.commands.dropFirst().first
        precondition(load?["cmd"] as? String == "loadScene")
        precondition(load?["profile"] as? Int == 25)
        precondition(load?["scenePostProcessing"] as? String == "displayHDR")
        precondition(load?["shadowQuality"] as? String == "medium")
        precondition(load?["pointVolumeQuality"] as? String == "ultra")
        precondition(load?["reflectionQuality"] as? String == "disabled")
        precondition(load?["textureQuality"] as? String == "auto")
        precondition(load?["antiAliasingMode"] as? String == "msaa2")
        let presentation = load?["presentation"] as? [String: Any]
        precondition(presentation?["alignment"] as? String == "cover" && presentation?["zoom"] as? Int == 150)
        precondition(scene.commands.last?["cmd"] as? String == "pause")
        precondition(mux.dispatch(.setSceneRenderQuality(.init(shadows: .disabled)), to: .scene))
        precondition(scene.commands.last?["cmd"] as? String == "setSceneRenderQuality")
        precondition(scene.commands.last?["scenePostProcessing"] as? String == "ultra")
        precondition(scene.commands.last?["shadowQuality"] as? String == "disabled")
        precondition(scene.commands.last?["pointVolumeQuality"] as? String == "enabled")
        precondition(scene.commands.last?["reflectionQuality"] as? String == "enabled")
        precondition(scene.commands.last?["antiAliasingMode"] as? String == "none")
        // Web preparing alongside retained Video must pause/resume both surfaces.
        engine.currentPlaybackContentKind = .web
        engine.currentWebRequestID = UUID()
        mux.dispatch(.resume)
        precondition(session.commands.last?.action == "resume")
        precondition(scene.commands.last?["cmd"] as? String == "resume")
        guard case let .resume(rate) = engine.webCommands.last else { fatalError("missing Web resume") }
        precondition(rate == 1.5)
        engine.currentPlaybackContentKind = .video // retained Web during Video preparation
        mux.setSystemPaused(true)
        precondition(session.commands.last?.action == "pause")
        precondition(scene.commands.last?["cmd"] as? String == "pause")
        guard case .pause = engine.webCommands.last else { fatalError("missing Web pause") }
        let videoCount = session.commands.count, sceneCount = scene.commands.count
        mux.dispatch(.resume)
        precondition(session.commands.count == videoCount && scene.commands.count == sceneCount)
        mux.setSystemPaused(false)
        precondition(session.commands.last?.action == "resume")
        precondition(scene.commands.last?["cmd"] as? String == "resume")
        var productStops=0
        scene.stopPlaybackRequested={productStops += 1}
        mux.dispatch(.stop,to:.scene)
        precondition(productStops == 1 && scene.localStops == 0,
            "directed Scene stop must recycle product selection through its owner")
        scene.stopPlaybackRequested=nil
        mux.dispatch(.stop,to:.scene)
        precondition(scene.localStops == 1,"standalone Scene keeps its local stop fallback")
        print("delivery-pass: Video/Web/Scene, retained surfaces, pre-ready/restart replay")
    }
}
'''


SCREEN_NOTIFICATION_HARNESS = r'''
import AppKit
struct ScreenData {
    var deviceDescription: [NSDeviceDescriptionKey: Any]
    var frame: CGRect
    var visibleFrame: CGRect
}
enum ScreenLeaf { static var screens: [ScreenData] = [] }
final class Session {
    struct RunningProcess { var isRunning = true }
    var process = RunningProcess()
}
final class WallpaperEngine: NSObject {
    final class Execution {
        struct DisplayRequest { let session: Session }
        let multiDisplayEnabled: Bool
        let displayRequests: [CGDirectDisplayID: DisplayRequest]
        let ticket = UUID()
        let wallpaper = "unchanged-video"
        let fillMode = "aspectFit", shouldLoop = true
        var visibleDisplays: Set<UInt32> = []
        var lostDisplayDuringHandoff = false
        // VISIBILITY
        init(multiDisplayEnabled: Bool, sessions: [CGDirectDisplayID: Session]) {
            self.multiDisplayEnabled = multiDisplayEnabled
            self.displayRequests = sessions.mapValues { DisplayRequest(session: $0) }
        }
    }
    // VIDEO_DISPLAY
    var videoDisplays: [VideoDisplay] = []
    var displaySessions: [CGDirectDisplayID: Session] = [:]
    var activeVideoExecution: Execution?, videoCandidate: Execution?
    var deferredVideoPreparation: String?
    func runDeferredVideoPreparationIfPossible() {}
    enum PlaybackContentKind { case video, web }
    var currentPlaybackContentKind: PlaybackContentKind? = .video
    var cancellations = 0, reloads = 0, failures = 0
    lazy var switchFailed: ((UUID, String) -> Void)? = { [weak self] _, _ in self?.failures += 1 }
    func cancelVideoExecution(_ candidate: Execution, completion: () -> Void) {
        precondition(videoCandidate?.ticket == candidate.ticket)
        videoCandidate = nil
        cancellations += 1
        completion()
    }
    func prepareVideoSwitch(_ wallpaper: String, ticket: UUID, multiDisplayEnabled: Bool,
                            videoFillMode: String, shouldLoopCurrentItem: Bool) {
        precondition(activeVideoExecution?.ticket == ticket && activeVideoExecution?.multiDisplayEnabled == multiDisplayEnabled
            && wallpaper == "unchanged-video" && videoFillMode == "aspectFit" && shouldLoopCurrentItem)
        reloads += 1
    }
    // SCAN
    // TARGETS
    // NOTIFICATION
}
@main enum Checks {
    static func main() {
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        ScreenLeaf.screens = [.init(deviceDescription: [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: 1)],
            frame: frame, visibleFrame: frame.insetBy(dx: 0, dy: 30))]
        let engine = WallpaperEngine()
        engine.scanDisplays()
        let first = Session(), second = Session()
        engine.displaySessions = [1: first]
        engine.activeVideoExecution = .init(multiDisplayEnabled: false, sessions: [1: first])
        engine.videoCandidate = .init(multiDisplayEnabled: false, sessions: [1: first])
        for _ in 0..<8 {
            ScreenLeaf.screens[0].visibleFrame.size.height -= 1
            engine.handleScreenParametersChanged()
        }
        precondition(engine.reloads == 0 && engine.cancellations == 0)
        ScreenLeaf.screens.append(.init(deviceDescription: [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: 2)],
            frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080), visibleFrame: .zero))
        engine.handleScreenParametersChanged()
        ScreenLeaf.screens[1].frame.origin.y = 200
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 0 && engine.cancellations == 0 && engine.videoDisplays.map(\.id) == [1, 2],
                     "An untargeted display did not replace the preparation cohort")
        ScreenLeaf.screens[0].frame.size.width = 1920
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 0 && engine.cancellations == 1 && engine.failures == 1,
                     "An invalid candidate geometry keeps the original finalized playback")
        ScreenLeaf.screens[0].frame.size.width = 1280
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 0 && engine.cancellations == 1,
                     "A same-screen resize does not send a new video request")
        engine.displaySessions[2] = second
        engine.activeVideoExecution = .init(multiDisplayEnabled: true, sessions: [1: first, 2: second])
        engine.videoCandidate = .init(multiDisplayEnabled: true, sessions: [1: first, 2: second])
        ScreenLeaf.screens.swapAt(0, 1)
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 0 && engine.cancellations == 1,
                     "A multi-display candidate survives unchanged target geometry and reordering")
        engine.videoCandidate = nil
        engine.activeVideoExecution = .init(multiDisplayEnabled: false, sessions: [2: second])
        ScreenLeaf.screens.swapAt(0, 1)
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 1 && engine.videoDisplays.map(\.id) == [1, 2],
                     "A change of first target replaces the single-display execution")
        engine.activeVideoExecution = .init(multiDisplayEnabled: true, sessions: [1: first, 2: second])
        second.process.isRunning = false
        ScreenLeaf.screens[1].frame.size.height = 1000
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 2, "An exited exact helper still uses the existing rebuild")
        second.process.isRunning = true
        engine.displaySessions[2] = Session()
        ScreenLeaf.screens[1].frame.size.height = 900
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 3, "A stale execution does not keep a replacement helper")
        engine.displaySessions[2] = second
        engine.videoCandidate = .init(multiDisplayEnabled: false, sessions: [1: first])
        ScreenLeaf.screens.removeLast()
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 4 && engine.cancellations == 2 && engine.videoDisplays.map(\.id) == [1],
                     "Removing an active target also reconciles when the pending single-display target survives")
        engine.activeVideoExecution = .init(multiDisplayEnabled: false, sessions: [1: first])
        let loneDisplay = ScreenLeaf.screens[0]
        ScreenLeaf.screens = []
        engine.handleScreenParametersChanged()
        ScreenLeaf.screens = [loneDisplay]
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 6, "A disconnected target can recover under its old ID")
        engine.currentPlaybackContentKind = nil
        engine.activeVideoExecution = nil
        engine.videoCandidate = .init(multiDisplayEnabled: false, sessions: [1: first])
        ScreenLeaf.screens[0].frame.size.height -= 80
        engine.handleScreenParametersChanged()
        precondition(engine.reloads == 6 && engine.cancellations == 3,
                     "A cold invalidated candidate does not reopen a nonexistent active playback")
        let sample = WallpaperEngine()
        let original = ScreenLeaf.screens[0]
        let missingID = ScreenData(deviceDescription: [:], frame: original.frame, visibleFrame: .zero)
        ScreenLeaf.screens = [missingID, original]
        precondition(sample.scanDisplays() && sample.videoTargetDisplayIDs(multiDisplayEnabled: false) == [1])
        // Preserve the first geometry for a snapshot that temporarily repeats
        // an identification value, instead of indexing the last duplicate.
        var duplicate = original
        duplicate.frame.origin.x += 12
        ScreenLeaf.screens.append(duplicate)
        sample.handleScreenParametersChanged()
        sample.videoCandidate = .init(multiDisplayEnabled: false, sessions: [1: first])
        ScreenLeaf.screens[2].frame.origin.x += 15
        sample.handleScreenParametersChanged()
        precondition(sample.cancellations == 0)
        ScreenLeaf.screens[1].frame.origin.x += 16
        sample.handleScreenParametersChanged()
        precondition(sample.cancellations == 1)
        ScreenLeaf.screens = [original]

        let visible = WallpaperEngine.Execution(multiDisplayEnabled: false, sessions: [1: first])
        visible.visibleDisplays = [1]
        engine.videoCandidate = visible
        ScreenLeaf.screens.removeAll()
        engine.handleScreenParametersChanged()
        precondition(visible.lostDisplayDuringHandoff && engine.videoCandidate === visible && engine.cancellations == 3)
        print("display-notification-checks-passed")
    }
}
'''


class PlaybackPolicyDeliveryTests(unittest.TestCase):
    def test_screen_parameter_notifications_keep_healthy_video_until_targets_change(self):
        events = (CORE / "Playback/WallpaperEngine+DaemonEvents.swift").read_text()
        controls = (CORE / "Playback/WallpaperEngine+PlaybackControl.swift").read_text()
        engine = (CORE / "Playback/WallpaperEngine.swift").read_text()
        execution = (CORE / "Playback/WallpaperEngine+SwitchExecution.swift").read_text()
        harness = SCREEN_NOTIFICATION_HARNESS.replace("    // SCAN", method(events, "func scanDisplays(").replace(
            "NSScreen.screens", "ScreenLeaf.screens")).replace(
            "    // TARGETS", method(execution, "func videoTargetDisplayIDs(")).replace(
            "    // VIDEO_DISPLAY", method(engine, "struct VideoDisplay:")).replace(
            "// VISIBILITY", method(execution, "var hasCompleteVisibility:")).replace(
            "    // NOTIFICATION", method(controls, "@objc func handleScreenParametersChanged("))
        with tempfile.TemporaryDirectory(prefix="mwx-video-displays-") as directory:
            root = Path(directory)
            source = root / "Checks.swift"; source.write_text(harness)
            binary = root / "checks"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(source), "-o", str(binary)],
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("display-notification-checks-passed", result.stdout)

    def test_paused_scene_admission_presents_once_without_running_timer(self):
        driver = (CORE / "SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift").read_text()
        pause = (CORE / "SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+VideoProviders.swift").read_text()
        harness = r'''
import Foundation
import QuartzCore
enum SceneFrameDriverAttempt { case rendered, busy, waitingForTexture, dropped, inactive }
enum Counter { case framesRendered, framesBusy, framesDropped, framesInactive }
enum Phase { case firstVisibleFrame }
enum ScenePerformanceCounterHub {
    static let shared = ScenePerformanceCounterHub()
    func bump(_ counter: Counter) {}
    func recordLaunchPhase(_ phase: Phase, uptimeMicros: UInt64) {}
    static func nowUptimeMicros() -> UInt64 { 0 }
}
struct Clock {
    var isPaused = true
    mutating func pause(hostTime: Double) { isPaused = true }
    mutating func resume(hostTime: Double) { isPaused = false }
    func currentSceneTime(hostTime: Double) -> Double { 0 }
}
final class Providers {
    var paused = false
    func pause(hostTime: Double) { paused = true }
    func resume(hostTime: Double) { paused = false }
}
final class Sounds {
    var paused = false
    func pause() { paused = true }
    func resume() { paused = false }
}
final class Host {
    var sceneClock = Clock()
    struct Cohort { var isHeld = false }
    var initialPresentationCohort = Cohort()
    var initialVideoPreparation: Task<Void, Never>?
    var awaitsInitialPresentation = false
    var isVisible = true
    var isOutputActive = true
    var launchContext: Int? = 1
    var videoTextureSourceRegistry: Providers?
    var soundPlaybackRegistry: Sounds?
    var frameTimer: Timer?
    var frameDriverDeadline: Double?
    var pausedFrameRetryDeadline: Double?
    var surfaces: [Int: Surface] = [:]
    final class Surface {
        var pendingPausedFrame: Int?, simulationFrame: Int?
        var didSubmitSimulationFrame = false
    }
    var sceneFrameInterval: Double = 1.0/60
    var sceneBusyFrameRetryInterval: Double = 0.002
    var frames = 0, timers = 0
    var result: SceneFrameDriverAttempt = .rendered
    func renderFrame() -> SceneFrameDriverAttempt { frames += 1; return result }
    func armFrameDriver(at deadline: Double) { timers += 1 }
    // METHODS
}
@main enum Harness {
    static func main() {
        let heldHost = Host()
        heldHost.initialPresentationCohort.isHeld = true
        heldHost.startFrameDriver()
        precondition(heldHost.frames == 0 && heldHost.timers == 0,
            "An unadmitted presentation cohort must not draw or start a frame timer")
        let host = Host()
        host.startFrameDriver()
        precondition(host.frames == 1 && host.timers == 0 && host.sceneClock.isPaused)
        host.setPlaybackPaused(false)
        precondition(host.frames == 2 && host.timers == 1 && !host.sceneClock.isPaused)
        host.setPlaybackPaused(true)
        precondition(host.frameTimer == nil && host.sceneClock.isPaused)
        host.startFrameDriver() // Display rebuild while paused: one fresh still frame.
        precondition(host.frames == 3 && host.timers == 1 && host.sceneClock.isPaused)
        // Providers may be newly admitted while the clock is already paused.
        host.videoTextureSourceRegistry = Providers()
        host.soundPlaybackRegistry = Sounds()
        let pendingStillFrame = Timer(timeInterval: 1, repeats: false) { _ in }
        host.frameTimer = pendingStillFrame
        host.setPlaybackPaused(true)
        precondition(host.frameTimer === pendingStillFrame, "Repeated pause cancelled static first-frame retry")
        precondition(host.videoTextureSourceRegistry?.paused == true)
        precondition(host.soundPlaybackRegistry?.paused == true)
        let pending = Host()
        pending.sceneClock.isPaused = false
        pending.surfaces[1] = Host.Surface()
        pending.surfaces[1]?.simulationFrame = 1
        pending.setPlaybackPaused(true)
        pending.setPlaybackPaused(true)
        precondition(pending.frames == 1 && pending.timers == 0)
        let busyHost = Host()
        busyHost.result = .busy
        busyHost.startFrameDriver()
        precondition(busyHost.frames == 1 && busyHost.timers == 1)
        busyHost.result = .rendered
        busyHost.scheduleFrameDriver(after: busyHost.renderFrame(), scheduledDeadline: CACurrentMediaTime())
        precondition(busyHost.frames == 2 && busyHost.timers == 1)
        busyHost.pausedFrameRetryDeadline = CACurrentMediaTime() - 1
        busyHost.scheduleFrameDriver(after: .busy, scheduledDeadline: CACurrentMediaTime())
        precondition(busyHost.timers == 1, "Expired paused retry must not keep scheduling")
        print("scene-paused-first-frame-pass")
    }
}
'''.replace("// METHODS", "\n".join([
            method(driver, "func startFrameDriver("),
            method(driver, "func scheduleFrameDriver("),
            method(pause, "func setPlaybackPaused("),
        ])).replace("enum ScenePerformanceCounterHub {", "struct ScenePerformanceCounterHub {")
        with tempfile.TemporaryDirectory(prefix="mwx-scene-pause-admission-") as directory:
            path = Path(directory)
            (path / "Harness.swift").write_text(harness)
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library",
                str(path / "Harness.swift"), "-o", str(path / "harness")],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(path / "harness")], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_production_handlers_and_replay(self):
        video = (CORE / "Playback/WallpaperEngine+PlaybackControl.swift").read_text()
        events = (CORE / "Playback/WallpaperEngine+DaemonEvents.swift").read_text()
        scene = (CORE / "SteamWorkshopScene/Runtime/IPC/SceneDaemonClient.swift").read_text()
        protocol = (CORE / "SteamWorkshopScene/Runtime/IPC/SceneDaemonProtocol.swift").read_text()
        display = (CORE / "SteamWorkshopScene/Runtime/IPC/SceneDaemonClient+DisplayConfiguration.swift").read_text()
        storage = (CORE / "SteamWorkshopScene/Runtime/IPC/SceneDaemonClient+ScriptStorage.swift").read_text()
        harness = HARNESS.replace("// RESET_STATE", method(storage, "struct ScriptStorageReset {")).replace("// VIDEO_METHODS", "\n".join([
            method(video, "func applyPlaybackPaused("), method(video, "func videoPauseCommand("),
            method(events, "func sendVideoControl("),
        ])).replace("// SCENE_METHODS", "\n".join([
            method(scene, "func handle("), method(scene, "func replayPendingIntent("),
            method(scene, "private func sendSimpleCommand("),
            method(display, "func setCanvasFit("),
        ])).replace("// SOURCE_ENCODER", "\n".join([
            method(protocol, "static func sourceObject("), method(protocol, "static func writeRenderQuality("),
            method(protocol, "static func presentationObject("),
        ]))
        with tempfile.TemporaryDirectory(prefix="mwx-pause-delivery-") as directory:
            path = Path(directory)
            (path / "Harness.swift").write_text(harness)
            sources = [CORE / "Playback/DaemonProtocol.swift", CORE / "DaemonKit/DaemonNewlineJSON.swift",
                CORE / "SteamWorkshopStorage/ScenePlaybackSource.swift",
                CORE / "SteamWorkshopScene/Runtime/IPC/SceneDaemonProtocol+UserShortcuts.swift",
                CORE / "PlaybackControl/PlaybackSurfaceVisibility.swift",
                CORE / "SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift",
                ROOT / "MyWallpaperX/Modules/VideoLibrary/Core/VideoPlaybackCommandHandler.swift",
                *[CORE / "PlaybackControl" / name for name in ["ScenePlaybackShortcut.swift", "WallpaperEngineCommand.swift",
                    "PlaybackEngineControlling.swift", "PlaybackCommandMultiplexer.swift", "PlaybackPerformanceProfile.swift"]]]
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", *map(str, sources),
                str(path / "Harness.swift"), "-o", str(path / "harness")],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(path / "harness")], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("delivery-pass", result.stdout)


if __name__ == "__main__":
    unittest.main()
