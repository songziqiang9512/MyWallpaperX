"""Execute the native parent Video/Web switch owners with controlled IPC peers."""
from pathlib import Path
import fcntl
import hashlib
import json
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_playback_process_isolation import source_block

ROOT = Path(__file__).resolve().parents[3]

SUPPORT = r'''
import AppKit
import Foundation
nonisolated enum WallpaperRuntimeKind: Hashable, Sendable { case video, web, scene, image }
protocol PlaybackResourceLifetime: AnyObject {}
struct VideoWallpaper { let path: String; var staticFramePath: String? = nil }
final class DaemonPlaybackProcessRegistry { static let shared = DaemonPlaybackProcessRegistry(); var acceptsNewProcesses = true }
final class FakeProcess { var isRunning = true; let processIdentifier: Int32; init(_ pid: Int32) { processIdentifier = pid } }
typealias Process = FakeProcess
final class DaemonProcessTransport {
    static var nextPID: Int32 = 1000
    let process: FakeProcess
    let arguments: [String]
    let inputPipe = Pipe(), outputPipe = Pipe(), errorPipe = Pipe()
    var onOutput: ((Data)->Void)?, onError: ((String)->Void)?, onTermination: ((Int32)->Void)?
    var sent: [Data] = []; var stopRequested = false
    var requiredWriteLimit = Int.max
    var rejectedRequired = 0
    var isRunning: Bool { process.isRunning }
    init(executableURL: URL, arguments: [String], playbackRenderer: Bool = false) {
        self.arguments = arguments
        Self.nextPID += 1; process = FakeProcess(Self.nextPID)
    }
    static var failNextStart = false
    func start() throws {
        guard Self.failNextStart else { return }
        Self.failNextStart = false
        process.isRunning = false
        throw NSError(domain: "endpoint.start", code: 1)
    }
    @discardableResult func sendRequired(_ data: Data) -> Bool {
        guard !stopRequested else { rejectedRequired += 1; return false }
        guard sent.count < requiredWriteLimit else { return false }
        sent.append(data)
        return isRunning
    }
    @discardableResult func sendLatest(_ data: Data) -> Bool { sendRequired(data) }
    func requestGracefulStop(_ command: Data? = nil, gracePeriod: TimeInterval = 2) {
        if let command { sent.append(command) }; stopRequested = true
    }
    func closeIO() {}
    func end() { process.isRunning = false; onTermination?(0) }
}
struct DaemonRestartBackoff { static func delay(forConsecutiveFailureCount: Int) -> TimeInterval { 0 } }
final class PlaybackPolicyController { static let shared = PlaybackPolicyController(); func refresh() {} }
final class PlaybackSpectrumDelivery {
    struct Target { let requestID: UUID; let transport: DaemonProcessTransport }
    var currentOverlayLevels: [Float] { [] }
    var currentWebLevels: [Float] { [] }
    var webTargets: [Target] = []
    func setWebTargets(_ values: [Target]) { webTargets = values }
}
final class SystemMediaService {
    static let shared = SystemMediaService(); let currentSnapshot = SystemMediaSnapshot.empty
    func unsubscribe(_ id: UUID) {}
    func subscribe(_ id: UUID, needsMedia: Bool, needsWebArtwork: Bool = false,
                   handler: @escaping (SystemMediaSnapshot)->Void) {}
}
final class WebRuntimeDiagnosticsStore {
    enum Severity: String { case warning }
    static let shared = WebRuntimeDiagnosticsStore()
    func record(type: String, severity: Severity, message: String, recordID: String?, screenID: UInt32?, url: String?) {}
}
func displaySamples(_ ids: [UInt32], width: CGFloat = 200) -> [WallpaperEngine.VideoDisplay] {
    ids.map { .init(id: $0, frame: CGRect(x: 0, y: 0, width: width, height: 100)) }
}

@MainActor final class WallpaperEngine {
    enum PlaybackContentKind { case video, web }
    // REAL_VIDEO_SESSION
    static let playbackReadyNotification = Notification.Name("ready")
    static let playbackFailedNotification = Notification.Name("failed")
    var videoPreparationWithdrawn: ((PlaybackSwitchTicket, UUID) -> Void)?
    var switchPrepared: ((PlaybackSwitchTicket, PlaybackSwitchEndpoint)->Void)?
    var switchVisible: ((PlaybackSwitchTicket, UUID)->Void)?
    var switchFailed: ((PlaybackSwitchTicket, String)->Void)?
    var switchLost: ((PlaybackSwitchTicket, String)->Void)?
    var pendingVideoRecovery: VideoSwitchExecution?
    var deferredVideoPreparation: DeferredVideoSwitchPreparation?
    var videoCandidate: VideoSwitchExecution?, activeVideoExecution: VideoSwitchExecution?
    var videoExecutions: [UUID: VideoSwitchExecution] = [:]
    var videoOutputAcknowledgements: [UUID: VideoOutputAcknowledgement] = [:]
    var videoEndState: (playbackID: UUID, delivered: Bool)?
    var displaySessions: [UInt32: DisplayDaemonSession] = [:]
    // REAL_VIDEO_DISPLAY
    var videoDisplays = displaySamples([1, 2])
    var displayCrashCounts: [UInt32: Int] = [:]
    var currentContentPath: String?, currentPlaybackContentKind: PlaybackContentKind?
    var effectiveVolumeNormalized: Float = 0.7, currentVolumeNormalized: Float = 0.7, targetPlaybackRate: Float = 1
    var currentSystemAudioSpectrumEnabled = false
    var currentSystemAudioSpectrumBarCount = 28, currentSystemAudioSpectrumColorHex = "#ffffff"
    var currentSystemAudioSpectrumOffsetX: Float = 0, currentSystemAudioSpectrumOffsetY: Float = 0
    var currentSystemAudioSpectrumPeakCapsEnabled = false, playbackPaused = false
    let spectrumDelivery = PlaybackSpectrumDelivery()
    lazy var dedicatedWebHostAdapter: WebWallpaperHostAdapter = WebDaemonHostAdapter(spectrumDelivery: spectrumDelivery)
    var currentWebRequestID: UUID?, currentWebRecordID: String?
    func dispatchWebRuntimeCommand(_ command: WebWallpaperRuntimeCommand) { dedicatedWebHostAdapter.handle(command) }
    // REAL_WEB_PROPERTIES
    var normalizedPathCalls = 0
    // REAL_NORMALIZED_PATH
    func adoptIntentEpoch(_ epoch: UInt64) {}
    // REAL_VIDEO_TOPOLOGY
    var nextDisplays: [VideoDisplay]?
    @discardableResult func scanDisplays() -> Bool {
        guard let nextDisplays else { return false }
        self.nextDisplays = nil
        let changed = videoDisplays != nextDisplays
        videoDisplays = nextDisplays
        return changed
    }
    // REAL_VIDEO_PAUSE
    func refreshVideoSpectrumTargets() {}
    func refreshSystemAudioSpectrumCapture() {}
    func replayDeferredVideoEndIfNeeded() {}
    // REAL_VIDEO_EVENTS
    func ensureSession(for display: UInt32) -> DisplayDaemonSession? {
        if let session = displaySessions[display] { return session }
        let session = DisplayDaemonSession(displayID: display,
            transport: .init(executableURL: URL(fileURLWithPath: "/unused"), arguments: []))
        do { try session.transport.start() } catch { return nil }
        displaySessions[display] = session
        session.transport.onTermination = { [weak self, weak session] _ in
            guard let self, let session else { return }
            let current = self.displaySessions[display] === session
            if current { self.displaySessions.removeValue(forKey: display) }
            self.videoSessionDidExit(session, wasCurrent: current)
        }
        return session
    }
    func send(_ command: DaemonCommand, to session: DisplayDaemonSession) {
        session.transport.sendRequired(try! DaemonNewlineJSON.encode(command))
    }
    func terminateSession(for display: UInt32) { displaySessions.removeValue(forKey: display)?.transport.requestGracefulStop() }
}
'''

# Keep diagnostic storage and event dispatch from the actual parent owner in both configurations.
ENGINE_SOURCE = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine.swift").read_text()
SUPPORT = SUPPORT.replace("// REAL_VIDEO_SESSION", source_block(ENGINE_SOURCE, "final class DisplayDaemonSession"))
SUPPORT = SUPPORT.replace("// REAL_VIDEO_DISPLAY", source_block(ENGINE_SOURCE, "struct VideoDisplay:"))
NORMALIZER = source_block((ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine.swift").read_text(), "func normalizedPath(")
NORMALIZE_LEAF = "        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path"
assert NORMALIZER.count(NORMALIZE_LEAF) == 1
SUPPORT = SUPPORT.replace("// REAL_NORMALIZED_PATH", NORMALIZER.replace(NORMALIZE_LEAF,
    "        normalizedPathCalls += 1\n        return " + NORMALIZE_LEAF.strip()))
EVENT_SOURCE = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+DaemonEvents.swift").read_text()
SUPPORT = SUPPORT.replace("// REAL_VIDEO_EVENTS", "\n".join(source_block(EVENT_SOURCE, marker) for marker in (
    "func sendVideoControl(", "func consumeDaemonEvents(", "private func handleDaemonEvent(", "private func handlePlaybackEndedEvent(")))

ASSEMBLY_SUPPORT = r'''
enum VideoFillMode: String { case aspectFill }
final class PlaybackMuteState { static let shared = PlaybackMuteState(); var isMuted = false }
final class PlaybackCommandMultiplexer {
    enum Command { case pause, resume }
    static let shared = PlaybackCommandMultiplexer()
    func dispatch(_ value: Command) {}
}
struct PlaybackIntentEpoch {
    static func adopted(mirror: UInt64, product: UInt64) -> UInt64 { max(mirror, product) }
}
final class SystemAudioSpectrumService {
    init(barCount: Int) {}
    func setConsumers(overlayEnabled: Bool, webEnabled: Bool) {}
}
struct SceneAudioSpectrumCaptureDemand { static let none = SceneAudioSpectrumCaptureDemand() }
struct SceneAudioSpectrumCaptureRoutingState {}
extension PlaybackSpectrumDelivery { func setVideoTargets(_ values: [DaemonProcessTransport]) {} }
extension WallpaperEngine {
    func refreshSystemAudioSpectrumCapture() {}
    static func makeSystemAudioSpectrumService(barCount: Int, delivery: PlaybackSpectrumDelivery) -> SystemAudioSpectrumService { .init(barCount: barCount) }
    func observeSceneAudioSpectrumDemand() {}
    func currentWebSpectrumSnapshot() -> [Float]? { nil }
    func setWebAudioSpectrumRequested(_ active: Bool) { currentWebAudioSpectrumRequested = active }
}
'''

PREPARATION_PRODUCER_SUPPORT = r'''
#if DEBUG
final class WKNavigation {}
final class WKUserContentController {
    var readyForNavigation = false
}
final class WKWebView {
    struct Configuration { let userContentController = WKUserContentController() }
    let configuration = Configuration()
    func load(_ request: URLRequest) -> WKNavigation? { startNavigation() }
    func reload() -> WKNavigation? { startNavigation() }
    private func startNavigation() -> WKNavigation {
        precondition(configuration.userContentController.readyForNavigation)
        configuration.userContentController.readyForNavigation = false
        return WKNavigation()
    }
    func stopLoading() {}
}
final class DedicatedWebWallpaperHostPlaceholderAdapter {
    struct HostSurface {
        struct MediaGate { func resetForNavigation() {} }
        let id = UUID()
        let screenID: UInt32
        let webView: WKWebView
        let mediaPlaybackGate = MediaGate()
    }
    struct NavigationOwnership { let requestID: UUID; let navigation: WKNavigation; let generation: UInt64 }
    enum Phase { case ready, launching }
    var phase = Phase.ready
    var surfaces: [UInt32: HostSurface] = [:]
    var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest?
    var navigationOwnershipByScreen: [UInt32: NavigationOwnership] = [:]
    struct WebContentRecovery { let isActive: Bool }
    var webContentRecoveryByScreen: [UInt32: WebContentRecovery] = [:]
    var readyScreenIDs = Set<UInt32>()
    var debugStartupSurfaceTimings: [UInt32: WebDaemonStartupSurfaceTimingObservation]? = [:]
    var generation: UInt64 = 0
    func advanceNavigationGeneration() -> UInt64 { generation += 1; return generation }
    func invalidatePresentation(on surface: HostSurface) {}
    func installDocumentStartScripts(in controller: WKUserContentController, screenID: UInt32) {
        controller.readyForNavigation = true
    }
    func screenID(for view: WKWebView) -> UInt32? { surfaces.first { $0.value.webView === view }?.key }
    func runtimeEntryURL(for request: WallpaperEngine.WebWallpaperLaunchRequest, localEntryURL: URL,
                         surface: HostSurface, completion: (URL) -> Void) { completion(localEntryURL) }
}
extension DedicatedWebWallpaperHostPlaceholderAdapter {
    // REAL_NAVIGATION_PRODUCERS
}
#endif
'''


HARNESS_PATH = ROOT / "script/tests/fixtures/playback/PlaybackSwitchEndpointChecks.swift"
HARNESS = HARNESS_PATH.read_text()
WEB_HARNESS_PATH = ROOT / "script/tests/fixtures/playback-lifecycle/WebPlaybackSwitchEndpointChecks.swift"


class PlaybackSwitchEndpointTests(unittest.TestCase):
    def test_product_intent_cancels_preparation_after_advancing_epoch(self):
        manager = (ROOT / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text()
        assembly = (ROOT / "MyWallpaperX/App/MyWallpaperXApplication.swift").read_text()
        harness_source = r'''
import Foundation
import QuartzCore
import Combine
protocol PlaybackResourceLifetime: AnyObject {}
@MainActor final class WallpaperManager {
    static let shared = WallpaperManager()
    var playbackSwitch = PlaybackSwitchTransaction()
    var sceneQualityReload: PlaybackSwitchTicket?
    var libraryPlaybackSequence = WallpaperPlaybackSequence()
    var libraryRotationDeadline = WallpaperRotationDeadline()
    var playbackIntentDidAdvance: ((WallpaperRuntimeKind?) -> Void)?
    var playbackIntentEpoch: UInt64 { playbackSwitch.epoch }
    var pendingWallpaper: Int?
    var timerStops = 0
    var onEffects: (() -> Void)?
    func runSwitchEffects(_ effects: [PlaybackSwitchTransaction.Effect]) { onEffects?() }
    func scheduleSwitchDeadline(_ ticket: PlaybackSwitchTicket) {}
    func stopAutoSwitchTimer() { timerStops += 1 }
    // REAL_BEGIN
}
@MainActor final class WebDaemonHostAdapter {
    var mayPrepareIdleProcess: (() -> Bool)?
    var cancellations = 0
    func cancelIdlePreparation() { cancellations += 1 }
}
@MainActor final class WallpaperEngine {
    static let shared = WallpaperEngine()
    let dedicatedWebHostAdapter: Any = WebDaemonHostAdapter()
}
@MainActor final class SceneDaemonClient {
    static let shared = SceneDaemonClient()
    var hasRetainedOrRetiringTransport = false
    var intents: [WallpaperRuntimeKind?] = []
    var onInvalidate: (() -> Void)?
    func invalidateRetainedTransport(for runtime: WallpaperRuntimeKind?) {
        intents.append(runtime)
        let callback = onInvalidate
        onInvalidate = nil
        callback?()
    }
}
@MainActor final class SteamWorkshopService {
    static let shared = SteamWorkshopService()
    @Published var launchPendingRecordID: String?
    var cancelledEpochs: [UInt64] = []
    var cancelledRuntimes: [WallpaperRuntimeKind?] = []
    // REAL_PENDING_PROJECTION
    @discardableResult func advanceWebLaunchIntentGeneration() -> UInt64 {
        cancelledEpochs.append(WallpaperManager.shared.playbackIntentEpoch)
        cancelledRuntimes.append(WallpaperManager.shared.playbackSwitch.requestedRuntime)
        return UInt64(cancelledEpochs.count)
    }
}
@main enum Harness {
    @MainActor static func main() {
        let manager = WallpaperManager.shared
        let service = SteamWorkshopService.shared
        let adapter = WallpaperEngine.shared.dedicatedWebHostAdapter as! WebDaemonHostAdapter
        let scene = SceneDaemonClient.shared
        // REAL_IDLE_ASSEMBLY
        precondition(adapter.mayPrepareIdleProcess?() == true)
        scene.hasRetainedOrRetiringTransport = true
        precondition(adapter.mayPrepareIdleProcess?() == false)
        scene.hasRetainedOrRetiringTransport = false
        precondition(manager.beginPlaybackIntent(runtime: .web) == 1)
        precondition(service.cancelledEpochs.isEmpty)
        // REAL_ASSEMBLY
        for runtime in [WallpaperRuntimeKind.video, .web, .scene, .systemStill] {
            let old = manager.playbackIntentEpoch
            let autoplay = ImportedVideoAutoplayGate.shared.claim()
            let cancellations = adapter.cancellations
            manager.pendingWallpaper = 1
            let epoch = manager.beginPlaybackIntent(runtime: runtime)
            precondition(epoch == old + 1)
            precondition(service.cancelledEpochs.last == epoch, "cancel before product epoch advanced")
            precondition(service.cancelledRuntimes.last! == runtime)
            precondition(scene.intents.last! == runtime)
            precondition(adapter.cancellations == cancellations + (runtime == .web ? 0 : 1))
            precondition(manager.pendingWallpaper == (runtime == .video ? 1 : nil))
            precondition(!ImportedVideoAutoplayGate.shared.isCurrent(autoplay))
        }
        // Exercise the real record projection and its native publisher. A
        // new local intent/Stop does not have a future Workshop commit receipt.
        var loading: [String?] = []
        let subscription = service.$launchPendingRecordID.sink { loading.append($0) }
        service.markLaunchPending(recordID: "123456")
        let stopped = manager.beginPlaybackIntent()
        precondition(service.cancelledEpochs == [2, 3, 4, 5, 6])
        precondition(service.cancelledRuntimes.last! == nil && stopped == 6)

        precondition(service.launchPendingRecordID == nil && loading.suffix(2) == ["123456", nil],
            "Stop must retire the old spinner synchronously without a renderer receipt")
        precondition(manager.playbackSwitch.pending == nil && manager.playbackSwitch.committed == nil)
        let cleared = loading.count
        _ = manager.beginPlaybackIntent(runtime: .video)
        precondition(loading.count == cleared, "do not republish a nil spinner")
        service.markLaunchPending(recordID: "123456")
        _ = manager.beginPlaybackIntent(runtime: .systemStill)
        precondition(service.launchPendingRecordID == nil && loading.suffix(2) == ["123456", nil],
            "local image acceptance has no Workshop record to clear later")
        let notifications = service.cancelledEpochs.count
        manager.onEffects = {
            manager.onEffects = nil
            _ = manager.beginPlaybackIntent(runtime: .scene)
        }
        let superseded = manager.beginPlaybackIntent(runtime: .web)
        precondition(manager.playbackIntentEpoch == superseded + 1)
        precondition(service.cancelledEpochs.count == notifications + 1
            && service.cancelledEpochs.last == superseded + 1
            && scene.intents.last! == .scene,
            "outer stale notification must not revoke the reentrant Scene intent")
        service.markLaunchPending(recordID: "123456")
        scene.onInvalidate = {
            _ = manager.beginPlaybackIntent(runtime: .web)
            service.markLaunchPending(recordID: "123456")
        }
        let older = manager.beginPlaybackIntent(runtime: .video)
        precondition(manager.playbackIntentEpoch == older + 1
            && service.launchPendingRecordID == "123456" && loading.last! == "123456",
            "the stale hook must not unpublish the newer same-record spinner")
        withExtendedLifetime(subscription) {}
        print("product-intent-preparation-cancellation-pass")
    }
}
'''
        workshop = (ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService.swift").read_text()
        harness_source = harness_source.replace("// REAL_PENDING_PROJECTION", "\n".join(
            source_block(workshop, signature) for signature in (
                "func markLaunchPending(", "func clearLaunchPending(")))
        harness_source = harness_source.replace("// REAL_BEGIN", source_block(manager, "func beginPlaybackIntent("))
        harness_source = harness_source.replace("// REAL_ASSEMBLY", source_block(assembly,
            "WallpaperManager.shared.playbackIntentDidAdvance ="))
        harness_source = harness_source.replace("// REAL_IDLE_ASSEMBLY", source_block(assembly,
            "adapter.mayPrepareIdleProcess ="))
        with tempfile.TemporaryDirectory(prefix="mwx-intent-cancellation-") as raw:
            directory = Path(raw)
            harness = directory / "Harness.swift"
            harness.write_text(harness_source)
            binary = directory / "harness"
            sources = ["WallpaperRuntimeSwitch.swift", "PlaybackSwitchTransaction.swift", "ImportedVideoAutoplayGate.swift",
                       "WallpaperPlaybackSequence.swift", "WallpaperRotationDeadline.swift", "ImportedVideoPlaybackAdmission.swift"]
            compilation = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-default-isolation", "MainActor",
                *[str(ROOT / "MyWallpaperX/Core/PlaybackControl" / name) for name in sources],
                str(ROOT / "MyWallpaperX/Models/WallpaperReference.swift"),
                str(ROOT / "MyWallpaperX/Models/WallpaperContent.swift"),
                str(ROOT / "MyWallpaperX/Models/WallpaperLibraryPage.swift"),
                str(harness), "-module-cache-path", str(directory / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(compilation.returncode, 0, compilation.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("product-intent-preparation-cancellation-pass", result.stdout)

    def test_explicit_library_stop_preserves_video_retirement_until_physical_exit(self):
        """Actual action/Manager/Engine Stop, with only IPC peers controlled.

        No NSApplication, window, renderer, media, or child Process is used.
        The negative build removes the guard in a temporary source copy.
        """
        from script.tests.ui.test_imported_video_autoplay_gate import GATE_SOURCES, MANAGER, product_harness
        from script.tests.ui.test_ui_library_algorithms import declaration

        engine_path = ROOT / 'MyWallpaperX/Core/Playback/WallpaperEngine.swift'
        commands_path = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift'
        fixture_path = ROOT / 'script/tests/fixtures/playback/PlaybackExplicitStopHarness.swift'
        event_path = ROOT / 'MyWallpaperX/Core/Playback/WallpaperEngine+DaemonEvents.swift'
        pause_path = ROOT / 'MyWallpaperX/Core/Playback/WallpaperEngine+PlaybackControl.swift'
        types_path = ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift'
        engine_text = engine_path.read_text()
        commands = commands_path.read_text()
        shell = SUPPORT.replace('nonisolated enum WallpaperRuntimeKind: Hashable, Sendable { case video, web, scene, image }', '')
        shell = shell.replace('protocol PlaybackResourceLifetime: AnyObject {}', '')
        shell = shell.replace('struct VideoWallpaper { let path: String; var staticFramePath: String? = nil }',
            'struct VideoWallpaper { let path:String; var id:String{path}; var staticFramePath:String?=nil }')
        shell = shell.replace('@MainActor final class WallpaperEngine {',
            '@MainActor final class WallpaperEngine {\n    static var shared=WallpaperEngine()\n'
            '    var playbackIntentEpoch:UInt64=0\n    var videoEndDeliveryAdmission:(()->Bool)?\n'
            '    var videoPlaybackEnded:((String)->Void)?\n'
            '    func setWebAudioSpectrumRequested(_ value:Bool){}')
        shell = shell.replace('func adoptIntentEpoch(_ epoch: UInt64) {}', declaration(engine_text, '    public func adoptIntentEpoch('))
        shell = shell.replace('    var videoCandidate: VideoSwitchExecution?, activeVideoExecution: VideoSwitchExecution?',
            '    var videoCandidate: VideoSwitchExecution?\n' + declaration(engine_text, '    var activeVideoExecution:'))
        shell = shell.replace('func replayDeferredVideoEndIfNeeded() {}',
            declaration(event_path.read_text(), '    func replayDeferredVideoEndIfNeeded('))
        shell = shell.replace('// REAL_VIDEO_PAUSE', '\n'.join(declaration(pause_path.read_text(), signature) for signature in (
            '    func videoPauseCommand(', '    func applyPlaybackPaused(')))
        shell = shell.replace('// REAL_WEB_PROPERTIES', '')
        shell = shell.replace(source_block(shell, 'func send(_ command:'),
            source_block(event_path.read_text(), 'func send(_ command:'))
        types = types_path.read_text()
        shell += '\n' + '\n'.join(source_block(types, signature) for signature in (
            'struct WebWallpaperResourceGrant', 'struct WebWallpaperPropertyUpdate', 'extension WallpaperEngine'))
        owner = source_block(product_harness(), '@MainActor final class WallpaperManager: ObservableObject')
        owner = owner.replace('var librarySequenceMode: WallpaperPlaybackSequence.Mode { .sequential }', '')
        model = (ROOT / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text()
        owner = owner.replace(source_block(owner, 'func normalizedPath('), source_block(model, 'func normalizedPath('))
        control = (ROOT / "MyWallpaperX/App/Playback/WallpaperManager+PlaybackControl.swift").read_text()
        routing = (ROOT / "MyWallpaperX/App/Playback/WallpaperManager+RuntimeSwitching.swift").read_text()
        owner += '\nextension WallpaperManager {\n    func wireVideoEndpoints(_ engine: WallpaperEngine) {\n' + '\n'.join(
            source_block(routing, edge) for edge in ('engine.videoEndDeliveryAdmission =',
            'engine.videoPlaybackEnded =', 'engine.videoPreparationWithdrawn =')) + '\n    }\n}\n'
        owner = owner.replace(source_block(owner, 'func handlePlaybackEnded('), '\n'.join((
            source_block(control, 'func handlePlaybackEnded('),
            source_block(control, 'func advanceLibraryPlayback('),
            source_block(control, 'var librarySequenceMode:'),
            source_block(routing, 'func handleLibraryPlaybackPause('),
        )))
        owner = owner.replace('@discardableResult func advanceLibraryPlayback(cause:WallpaperPlaybackCause)->Bool{timerFires += 1;return false}',
            'var fixturePlaybackMode: PlaybackMode = .sequential\n    func playbackMode() -> PlaybackMode { fixturePlaybackMode }')
        settings = (ROOT / "MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift").read_text()
        loop_projection = '\n'.join(source_block(settings, signature) for signature in (
            'func projectLoopPolicyToEngine(', 'func shouldLoopCurrentItemInEngine('))
        owner = owner.replace('    func shouldLoopCurrentItemInEngine()->Bool{true}',
            loop_projection.replace('WallpaperSettings', 'Settings'))
        owner = owner.replace('    struct Settings {', '    enum PlaybackMode { case loop, random, sequential }\n    struct Settings {\n'
            '        var loopPlayback = false, randomPlayback = false, sequentialPlayback = true')
        shell += '\nextension WallpaperEngine {\n' + source_block(engine_text, 'public func setLoopCurrentItem(') + '\n}\n'
        owner = owner.replace('var autoSwitchTimer:Timer?',
            '    var autoSwitchTimer:Timer?')
        fixture = fixture_path.read_text().replace('// ACTUAL_PRIMARY_ACTIONS', '\n'.join(declaration(commands, signature) for signature in (
            '    func makePrimaryAction(', '    func makeApplyAction(', '    func stop(')))
        relative = [
            'Core/PlaybackControl/PlaybackIntentEpoch.swift', 'Models/WallpaperContent.swift',
            'Core/PlaybackControl/PlaybackSurfaceVisibility.swift', 'Core/Playback/DaemonProtocol.swift',
            'Core/DaemonKit/DaemonNewlineJSON.swift', 'Core/Playback/WallpaperEngine+SwitchExecution.swift', 'Shared/VideoStillFrame.swift',
            'Core/Playback/SystemMedia/SystemMediaSnapshot.swift', 'Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift',
            'Core/SteamWorkshopWeb/Process/WebDaemonProtocol.swift',
            'Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter.swift',
            'Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter+SwitchExecution.swift',
        ]
        originals = list(dict.fromkeys([*GATE_SOURCES, *[ROOT / 'MyWallpaperX' / name for name in relative]]))
        observed = list(dict.fromkeys([*originals, engine_path, commands_path, fixture_path, event_path,
            pause_path, types_path, Path(__file__), ROOT / 'script/tests/ui/test_imported_video_autoplay_gate.py',
            *MANAGER.glob('WallpaperManager*.swift'), *(ROOT / 'MyWallpaperX/App/Playback').glob('WallpaperManager*.swift')]))
        hashes = {str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in observed}
        stop = declaration(engine_text, '    public func stopPlayback(')
        self.assertEqual(stop.count('guard !execution.retired else { continue }'), 1)
        reports = {}
        with tempfile.TemporaryDirectory(prefix='mwx-explicit-video-stop-', dir='/private/tmp') as raw:
            folder=Path(raw)
            copied=[]
            for path in originals:
                target=folder / path.name;target.write_bytes(path.read_bytes());copied.append(str(target))
            for label,body in [('before',stop.replace('guard !execution.retired else { continue }','')),('fixed',stop)]:
                source=folder / ('Harness-'+label+'.swift')
                source.write_text(shell+'\n'+owner+'\nextension WallpaperEngine {\n'
                    +declaration(engine_text,'    func beginPlaybackIntent(')+'\n'+body+'\n}\n'+fixture)
                binary=folder / ('checks-'+label)
                with open('/private/tmp/mywallpaperx-checkpoint-build.flock','a') as lock:
                    fcntl.flock(lock,fcntl.LOCK_EX)
                    built=subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library',
                        *copied,str(source),'-module-cache-path',str(folder / 'modules'),'-o',str(binary)],
                        capture_output=True,text=True,timeout=150)
                self.assertEqual(built.returncode,0,built.stdout+built.stderr)
                ran=subprocess.run([str(binary)],capture_output=True,text=True,timeout=20)
                self.assertEqual(ran.returncode,0,ran.stdout+ran.stderr)
                reports[label]=json.loads(ran.stdout)
            failed={name for name,passed in reports['before'].items() if not passed}
            self.assertEqual(failed,{'explicit-stop-keeps-original-execution-owned-before-physical-exit',
                'repeated-generic-stop-keeps-one-live-retirement-owner',
                'explicit-stop-last-display-exit-settles-transaction-and-endpoint-once',
                'old-stop-retirement-callback-does-not-clear-new-pending'},reports['before'])
            self.assertTrue(all(reports['fixed'].values()),reports['fixed'])
            print(json.dumps({'negativeControlFailedChecks':sorted(failed),'fixed':reports['fixed']},sort_keys=True))
        self.assertEqual(hashes,{str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in observed})

    def test_parent_endpoints_prepare_activate_finalize_cancel_and_exact_retirement(self):
        with tempfile.TemporaryDirectory(prefix="mwx-switch-endpoints-") as raw:
            directory = Path(raw)
            types = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift").read_text()
            support = directory / "Support.swift"
            pause = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+PlaybackControl.swift").read_text()
            web = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Engine/WallpaperEngine+WebWallpaper.swift").read_text()
            properties = "\n".join(source_block(web, marker) for marker in (
                "func updateWebDisplayConfiguration(", "func webPropertyRequests(", "func updateWebWallpaperProperties(", "private func mergedWebPropertiesJSON(",
                "private func jsonObjectDictionary(", "func handleWebHostEvent("))
            shell = SUPPORT.replace("// REAL_VIDEO_PAUSE", source_block(pause, "func videoPauseCommand(")).replace("// REAL_WEB_PROPERTIES", properties)
            shell = shell.replace(source_block(shell, "func send(_ command:"),
                source_block(EVENT_SOURCE, "func send(_ command:"))
            engine = (ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine.swift").read_text()
            controls = [source_block(pause, "func applyPlaybackPaused("),
                source_block(pause, "func handleScreenParametersChanged(")]
            shell += '\nextension WallpaperEngine {\n' \
                '    static let webPlaybackReadyNotification = Notification.Name("web-ready")\n' \
                '    func setWebAudioSpectrumRequested(_ requested: Bool) {}\n}\n'
            controls.extend(source_block(engine, marker) for marker in ("public func setVolume(", "public func setPlaybackRate(",
                "public func setFillMode(", "public func setLoopCurrentItem("))
            shell += "\n" + source_block(ASSEMBLY_SUPPORT, "final class PlaybackMuteState")
            shell = shell.replace("// REAL_VIDEO_TOPOLOGY", "var playbackIntentEpoch: UInt64 = 0")
            shell += "\nextension WallpaperEngine {\n" + "\n".join(controls) + "\n}\n"
            navigation = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/DedicatedWebWallpaperHostPlaceholderAdapter+NavigationIdentity.swift").read_text()
            producers = "\n".join(source_block(navigation, marker) for marker in (
                "func loadTrackedNavigation(\n", "func reloadTrackedNavigation(on surface:",
                "func screenIDForStartedNavigation("))
            shell += PREPARATION_PRODUCER_SUPPORT.replace("// REAL_NAVIGATION_PRODUCERS", producers)
            support.write_text(shell + "\n" + source_block(types, "struct WebWallpaperResourceGrant")
                + "\n" + source_block(types, "struct WebWallpaperPropertyUpdate")
                + "\n" + source_block(types, "extension WallpaperEngine"))
            harness = directory / "Harness.swift"; harness.write_text(HARNESS)
            sources = [
                "Core/PlaybackControl/PlaybackSwitchTransaction.swift",
                "Core/PlaybackControl/PlaybackSurfaceVisibility.swift",
                "Core/Playback/DaemonProtocol.swift",
                "Core/DaemonKit/DaemonNewlineJSON.swift",
                "Core/Playback/WallpaperEngine+SwitchExecution.swift", "Shared/VideoStillFrame.swift",
                "Core/Playback/SystemMedia/SystemMediaSnapshot.swift",
                "Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonProtocol.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter+SwitchExecution.swift",
            ]
            # This test owns fake display arrivals. Bind the read-only screen
            # leaf to that same input without rewriting any failure/cancel code.
            execution = ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+SwitchExecution.swift"
            code = execution.read_text()
            native = source_block(code, "private func hasVideoTargetScreen()")
            controlled = "private func hasVideoTargetScreen() -> Bool { !(nextDisplays ?? videoDisplays).isEmpty }"
            test_execution = directory / execution.name
            test_execution.write_text(code.replace(native, controlled))
            files = [str(test_execution if item.endswith(execution.name) else ROOT / "MyWallpaperX" / item)
                     for item in sources]
            for debug in (False, True):
                with self.subTest(debug=debug):
                    binary = directory / ("harness-debug" if debug else "harness-release")
                    compilation = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-default-isolation", "MainActor",
                        *(["-D", "DEBUG"] if debug else []),
                        *files,
                        str(support), str(harness), str(WEB_HARNESS_PATH),
                        str(WEB_HARNESS_PATH.with_name("WebAuthorPreparationRecoveryChecks.swift")), "-o", str(binary)],
                        capture_output=True, text=True, timeout=60)
                    self.assertEqual(compilation.returncode, 0, compilation.stderr)
                    modes = ([], ["--mwx-debug-web-startup-report"]) if debug else ([],)
                    for arguments in modes:
                        result = subprocess.run([str(binary), *arguments], capture_output=True, text=True, timeout=20)
                        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertIn("playback-switch-endpoints-pass", result.stdout)

    def test_web_renderer_activation_preserves_exact_cancellation_and_latest_volume(self):
        process = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Process"
        runtime = (process / "WebDaemonRuntime.swift").read_text()
        protocol = (process / "WebDaemonProtocol.swift").read_text()
        daemon_io = (process / "WebDaemonIO.swift").read_text()
        transport = (ROOT / "MyWallpaperX/Core/DaemonKit/DaemonProcessTransport.swift").read_text()
        host = process.parent / "Host"
        host_types = (host / "WebWallpaperHostTypes.swift").read_text()
        frame_reply = (host / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        host_activity = (host / "DedicatedWebWallpaperHostPlaceholderAdapter+MediaActivity.swift").read_text()
        host_bridge = (host / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text()
        host_lifecycle = (host / "DedicatedWebWallpaperHostPlaceholderAdapter+Lifecycle.swift").read_text()
        fixtures = ROOT / "script/tests/fixtures/playback-lifecycle"
        template = (fixtures / "WebInvalidatedActivationHarness.swift").read_text()
        # Only the window, IPC and process boundaries use deterministic leaves.
        # Read the actual runtime functions for each source under test.
        from script.tests.ui.test_ui_library_algorithms import declaration
        declarations = "\n".join(declaration(protocol, f"nonisolated struct {name}") for name in (
            "WebDaemonSurfaceIdentity", "WebDaemonPreparedCohort",
            "WebDaemonActivationIdentity", "WebDaemonActivationRequest",
        ))
        declarations += "\n" + "\n".join(declaration(protocol, signature) for signature in (
            "nonisolated enum WebDaemonProtocol {", "nonisolated struct WebDaemonEnvelope<",
            "nonisolated enum WebDaemonCommand:",
        ))
        declarations += "\n#if DEBUG\n" + "\n".join(
            declaration(protocol, f"nonisolated struct {name}") for name in (
                "WebDaemonStartupTimingObservation", "WebDaemonStartupSurfaceTimingObservation",
                "WebDaemonPreparationTimingObservation",
            )
        ) + "\n#endif\n"
        declarations += "\n" + declaration(daemon_io, "nonisolated final class WebDaemonMailbox<")
        declarations += "\n" + "\n".join(declaration(transport, signature) for signature in (
            "nonisolated struct DaemonCommandBuffer<", "nonisolated enum DaemonCommandBufferLimits",
        ))
        volume_case = host_lifecycle.index("            case let .setVolume(volume):")
        volume_end = host_lifecycle.index("            case let .setPlaybackRate(", volume_case)

        def methods(names):
            return "\n".join(declaration(runtime, f"    private func {name}(") for name in names)

        harness = template.replace("// PRODUCTION_PROTOCOL", declarations).replace(
            "    // PRODUCTION_RUNTIME_STATE", declaration(host_types, "    nonisolated struct WebWallpaperRuntimeState"),
        ).replace("    // PRODUCTION_RUNTIME_COMMAND", declaration(host_types, "    nonisolated enum WebWallpaperRuntimeCommand")).replace(
            "    // PRODUCTION_EFFECTIVE_VOLUME", declaration(host_types, "    var effectiveVolume:"),
        ).replace("            // PRODUCTION_VOLUME_COMMAND", host_lifecycle[volume_case:volume_end]).replace(
            "    // PRODUCTION_SEQUENCED_PUSH", declaration(frame_reply, "    func sequencedPushScript("),
        ).replace(
            "    // PRODUCTION_HOST_ACTIVITY", declaration(host_activity, "    func setOutputActivity("),
        ).replace("    // PRODUCTION_SURFACE_IDENTITIES", "\n".join(
            declaration(host_activity, marker).replace("HostSurface", "Surface")
            for marker in ("    var presentationSurfaceIdentities:", "    func matchesPresentationSurfaces(",
                           "    private func presentationSurfaceIdentity(")
        )).replace("    // PRODUCTION_APPLY_VOLUME", declaration(host_bridge, "    func applyVolume(")).replace(
            "        // PRODUCTION_INVALIDATION",
            declaration(runtime, "        host.presentationInvalidationHandler ="),
        ).replace("    // PRODUCTION_PREPARATION", methods(("preparePresentation", "confirmPreparationMedia"))).replace(
            "    // PRODUCTION_CONTROL", methods((
                "activate", "confirmActivationMedia", "checkActivationVisibility", "stopActivationWork",
                "failActivation", "cancelActivation", "confirmCancellation", "shutdown", "drainInbox",
                "setOutputActivity", "confirmOutputActivity", "finalizeActivation",
            )),
        )
        swift = ["xcrun", "swiftc"] if shutil.which("xcrun") else ["swiftc"]
        with tempfile.TemporaryDirectory(prefix="mwx-invalidated-web-activation-") as temporary:
            directory = Path(temporary)
            source = directory / "Harness.swift"
            source.write_text(harness)
            for optimization, flags in (("-Onone", ["-D", "DEBUG"]), ("-O", [])):
                with self.subTest(optimization=optimization):
                    binary = directory / f"harness{optimization}"
                    built = subprocess.run([*swift, "-parse-as-library", "-default-isolation", "MainActor",
                        optimization, *flags, str(source), "-o", str(binary)], capture_output=True, text=True, timeout=60)
                    self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_actual_engine_assembly_typechecks_against_endpoint_contract(self):
        with tempfile.TemporaryDirectory(prefix="mwx-engine-assembly-") as raw:
            directory = Path(raw)
            prefix = SUPPORT.split("@MainActor final class WallpaperEngine {", 1)[0]
            prefix = prefix.replace("struct VideoWallpaper {", "public struct VideoWallpaper {")
            prefix = (prefix[:prefix.index("final class DaemonPlaybackProcessRegistry")]
                      + prefix[prefix.index("final class PlaybackPolicyController"):])
            types = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift").read_text()
            support = directory / "Support.swift"
            assembly = ASSEMBLY_SUPPORT.replace("    func currentWebSpectrumSnapshot() -> [Float]? { nil }", "")
            support.write_text(prefix + assembly + source_block(types, "struct WebWallpaperResourceGrant")
                + "\n" + source_block(types, "struct WebWallpaperPropertyUpdate")
                + "\n" + source_block(types, "extension WallpaperEngine"))
            sources = [
                "Core/PlaybackControl/PlaybackSwitchTransaction.swift",
                "Core/PlaybackControl/PlaybackSurfaceVisibility.swift",
                "Core/Playback/DaemonProtocol.swift", "Core/DaemonKit/DaemonNewlineJSON.swift",
                "Core/DaemonKit/DaemonProcessTransport.swift",
                "Core/PlaybackControl/PlaybackPerformanceProfile.swift",
                "Core/Playback/WallpaperEngine.swift", "Core/Playback/WallpaperEngine+SwitchExecution.swift", "Shared/VideoStillFrame.swift",
                "Core/Playback/WallpaperEngine+DaemonEvents.swift",
                "Core/Playback/WallpaperEngine+DaemonSessionLifecycle.swift",
                "Core/Playback/WallpaperEngine+PlaybackControl.swift",
                "Core/SteamWorkshopWeb/Engine/WallpaperEngine+WebWallpaper.swift",
                "Core/SteamWorkshopWeb/Engine/WallpaperEngine+WebAudioSpectrum.swift",
                "Core/Playback/SystemMedia/SystemMediaSnapshot.swift",
                "Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonProtocol.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter.swift",
                "Core/SteamWorkshopWeb/Process/WebDaemonHostAdapter+SwitchExecution.swift",
            ]
            result = subprocess.run(["xcrun", "swiftc", "-typecheck", "-default-isolation", "MainActor",
                *[str(ROOT / "MyWallpaperX" / item) for item in sources], str(support)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
