#!/usr/bin/env python3
"""Run current product transaction, timer, termination and deferred EOF owners."""
import subprocess
import tempfile
import unittest
from pathlib import Path
from script.tests.steam.test_steam_library_interactions import method

REPO_ROOT = Path(__file__).resolve().parents[3]
CONTROL = REPO_ROOT / "MyWallpaperX/Core/PlaybackControl"
MANAGER = REPO_ROOT / "MyWallpaperX/Modules/VideoLibrary/Core"
GATE_SOURCES = [CONTROL / name for name in (
    "PlaybackResourceLifetime.swift", "ImportedVideoAutoplayGate.swift", "WallpaperRuntimeSwitch.swift",
    "PlaybackSwitchTransaction.swift", "ImportedVideoPlaybackAdmission.swift",
    "WallpaperPlaybackSequence.swift", "WallpaperRotationDeadline.swift", "PlaybackPerformanceProfile.swift",
)] + [REPO_ROOT / "MyWallpaperX/Models/WallpaperReference.swift",
     REPO_ROOT / "MyWallpaperX/Models/WallpaperContent.swift",
     REPO_ROOT / "MyWallpaperX/Models/WallpaperLibraryPage.swift"]

# Storage, persistence, native endpoint actions and process IPC are leaves.
# Selection, commit, failure, timer policy and EOF delivery are production code.
SUPPORT = r'''
import Foundation
import Combine
import QuartzCore
@MainActor enum Trace {static var values:[String]=[]}
struct VideoWallpaper {let path:String;var id:String{path}}
@MainActor final class PlaybackCommandMultiplexer {
    static let shared=PlaybackCommandMultiplexer();var isPlaybackPaused=false
}
@MainActor final class WebDaemonHostAdapter {var hasPendingRequest=false}
@MainActor final class SceneDaemonClient {
    static let shared=SceneDaemonClient()
    struct Execution {
        let ticket: PlaybackSwitchTicket
        let renderPreparation: SceneRenderPreparation?
        let presented: Bool
        var id = UUID()
    }
    var activeSwitchExecution: Execution?, pendingSwitchExecution: Execution?
    var activeRenderPreparation: SceneRenderPreparation? { activeSwitchExecution?.renderPreparation }
    func stop() {}
    func repreparePendingSwitch(_ ticket: PlaybackSwitchTicket) {}
    func cancelSwitch(ticket:PlaybackSwitchTicket,completion:@escaping()->Void){completion()}
}
@MainActor final class WallpaperEngine {
    static let shared=WallpaperEngine()
    static let playbackFailedNotification=Notification.Name("failed")
    static let playbackReadyNotification=Notification.Name("legacy-ready")
    enum Kind {case video,web}
    struct Execution {let id:UUID;let ticket:PlaybackSwitchTicket;let path:String}
    var activeVideoExecution:Execution?
    var videoEndState:(playbackID:UUID,delivered:Bool)?
    var videoEndDeliveryAdmission:(()->Bool)?
    var videoPlaybackEnded:((String)->Void)?
    var playbackPaused = false
    var currentPlaybackContentKind:Kind = .video
    var currentContentPath:String?
    var videoCandidate:Int?
    let dedicatedWebHostAdapter:Any=WebDaemonHostAdapter()
    var lastPreparedVideoTicket:PlaybackSwitchTicket?
    var videoPreparations=0
    var epoch:UInt64=0,cleanups=0
    var cancellation:((PlaybackSwitchTicket)->Void)?
    var displayScopeRequests: [(Bool, UUID)] = []
    func applyActiveVideoDisplayScope(_ enabled: Bool, executionID: UUID) {
        displayScopeRequests.append((enabled, executionID))
    }
    func prepareVideoSwitch(_ wallpaper:VideoWallpaper,ticket:PlaybackSwitchTicket,
        multiDisplayEnabled:Bool,videoFillMode:String,shouldLoopCurrentItem:Bool) {
        lastPreparedVideoTicket=ticket;videoPreparations += 1
    }
    func cancelSwitch(ticket:PlaybackSwitchTicket,completion:@escaping()->Void) {
        Trace.values.append("cancelEndpoint");cancellation?(ticket);completion()
    }
    func adoptIntentEpoch(_ value:UInt64){epoch=value;Trace.values.append("adopt")}
    func stopPlayback() { activeVideoExecution = nil; videoEndState = nil }
    func cleanup(){cleanups += 1;Trace.values.append("cleanup")}
    // ENGINE_METHOD
}
extension Notification.Name {static let wallpaperSwitchDidFail=Self("switch-failed")}
@MainActor final class WallpaperManager: ObservableObject {
    static let shared=WallpaperManager()
    let objectWillChange=ObservableObjectPublisher()
    var playbackIntentDidAdvance:((WallpaperRuntimeKind?)->Void)?
    // WORKSHOP_COMMIT_PROPERTY
    init() { wireVideoEnd(WallpaperEngine.shared) }
    // SELECTION
    struct Settings {
        enum Unit {case seconds;var secondsValue:Int{1}}
        enum Fill {case fill;var ipcValue:String{"fill"}}
        var autoSwitchEnabled=true,randomInterval=3600,syncSystemWallpaper=false,multiDisplayEnabled=true
        var timeUnit=Unit.seconds,videoFillMode=Fill.fill
    }
    var settings=Settings()
    var libraryPlaybackSequence=WallpaperPlaybackSequence()
    var libraryRotationDeadline=WallpaperRotationDeadline()
    var libraryPlaybackSnapshotProvider:((WallpaperReference?,WallpaperPlaybackSequence.Source,WallpaperPlaybackCause)->WallpaperPlaybackSequence.Snapshot?)?
    var libraryPlaybackDispatcher:((WallpaperPlaybackSequence.Pending)->Bool)?
    var libraryPlaybackCommitted:((WallpaperPlaybackSequence.Commit)->Void)?
    var libraryPlaybackPendingChanged:(()->Void)?
    var libraryPlaybackStopped:(()->Void)?
    var libraryPlaybackFailed:((WallpaperPlaybackSequence.Pending)->Void)?
    var playbackSwitch=PlaybackSwitchTransaction()
    var sceneQualityReload: SceneQualityReload?
    var switchEndpoints:[UUID:PlaybackSwitchEndpoint]=[:]
    var switchSelections:[UUID:RuntimeSwitchSelection]=[:]
    var switchDeadline:DispatchWorkItem?, desktopFrameSync: AnyObject?
    var switchEffectQueue:[(effect:PlaybackSwitchTransaction.Effect,originEpoch:UInt64)]=[]
    var drainingSwitchEffects=false
    var switchSettlementObservers:[PlaybackSwitchTicket:[()->Void]]=[:]
    var playbackIntentEpoch:UInt64{playbackSwitch.epoch}
    var requestedRuntime:WallpaperRuntimeKind?{playbackSwitch.requestedRuntime}
    @Published var pendingWallpaper:VideoWallpaper?
    var currentWallpaper:VideoWallpaper?
    var effectiveCurrentWallpaper:VideoWallpaper?{pendingWallpaper ?? currentWallpaper}
    var activeWallpaperRuntime=WallpaperRuntimeKind.video
    var lastWorkshopPlaybackRecordID:String?
    var isPlaying=false
    var wallpapers=[VideoWallpaper(path:"/old-video"),VideoWallpaper(path:"/new-video")]
    // ROTATION_TIMER_STORAGE
    var timerFires=0
    var endedPaths:[String]=[],failedPaths:[String]=[]
    var onFlush:(()->Void)?
    func isSwitchingPlaybackMode()->Bool{true}
    var librarySequenceMode: WallpaperPlaybackSequence.Mode { .sequential }
    func shouldLoopCurrentItemInEngine()->Bool{true}
    func normalizedPath(_ path:String)->String{path}
    func timerDidFire(){timerFires += 1}
    @discardableResult func advanceLibraryPlayback(cause:WallpaperPlaybackCause)->Bool{timerFires += 1;return false}
    var videoLibrary: WallpaperManager { self }
    func recordInitialIndexUserSelection(_ wallpaper:VideoWallpaper){}
    func updateCommittedVideoStill(with wallpaper:VideoWallpaper){}
    func scheduleRuntimeFrameSystemWallpaperSync(kind:WallpaperRuntimeKind,recordID:String){}
    func handlePlaybackEnded(forPath path:String){endedPaths.append(path)}
    func handlePlaybackFailure(forPath path:String){failedPaths.append(path)}
    func flushPersistentState(){onFlush?();Trace.values.append("flush")}
    func restoreSystemDesktopWallpaperOnTermination(){Trace.values.append("restoreDesktop")}
    // MANAGER_METHODS
}
@MainActor final class NativeEndpoint {
    let id=UUID(),ticket:PlaybackSwitchTicket
    var activations=0,finalizations=0,cancellations=0,retirements=0
    var replacements:[PlaybackSwitchTicket?]=[]
    var onCancel:(()->Void)?,onFinalize:(()->Void)?
    var onRetire: ((@escaping () -> Void) -> Void)?
    var onActivity: ((Bool, @escaping (Bool) -> Void) -> Void)?
    init(_ ticket:PlaybackSwitchTicket){self.ticket=ticket}
    var endpoint:PlaybackSwitchEndpoint {
        .init(id:id,activate:{[self] in activations += 1},finalize:{[self] in
            finalizations += 1;onFinalize?()
        },cancel:{[self] done in cancellations += 1;onCancel?();done()},
        setOutputActive:{[self] active, done in
            if let onActivity { onActivity(active, done) } else { done(true) }
        },retire:{[self] replacement,done in
            replacements.append(replacement);retirements += 1
            if let onRetire { onRetire(done) } else { done() }
        })
    }
    func show(_ manager:WallpaperManager){manager.switchVisible(ticket,executionID:id)}
}
@MainActor func candidate(_ manager:WallpaperManager,_ runtime:WallpaperRuntimeKind,
                          path:String="/new-video")->NativeEndpoint {
    let reference=WallpaperReference(provider:runtime == .video ? .videoLibrary : runtime == .systemStill ? .staticImageLibrary : .steamWorkshop,
        sourceID:runtime.rawValue + path)
    let videoEntries=manager.wallpapers.map { WallpaperPlaybackSequence.Entry(
        reference:.init(provider:.videoLibrary,sourceID:"video" + $0.path),runtime:.video,isPlayable:true) }
    let snapshot=try! WallpaperPlaybackSequence.Snapshot(source:.global,revision:1,
        entries:videoEntries + [.init(reference:reference,runtime:runtime,isPlayable:true)])
    manager.libraryPlaybackDispatcher={ pending in
        if runtime == .video {
            manager.pendingWallpaper = .init(path:path)
            manager.prepareVideoSwitch(.init(path:path),libraryPending:pending)
        } else if runtime == .web {manager.switchSelections[pending.ticket.id] = .web("web")}
        else {manager.switchSelections[pending.ticket.id] = .scene("scene")}
        return true
    }
    let ticket=manager.requestLibraryPlayback(reference:reference,from:snapshot)!
    let native=NativeEndpoint(ticket)
    if runtime == .video {
        native.onFinalize={
            let engine=WallpaperEngine.shared
            engine.activeVideoExecution = .init(id:native.id,ticket:ticket,path:path)
            engine.videoEndState=nil;engine.currentPlaybackContentKind = .video;engine.currentContentPath=path
        }
    }
    manager.switchPrepared(ticket,endpoint:native.endpoint)
    return native
}
@MainActor func drainMainQueue() async {
    await withCheckedContinuation{continuation in DispatchQueue.main.async{continuation.resume()}}
}
'''


def product_harness():
    manager = (REPO_ROOT / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text()
    routing = (REPO_ROOT / "MyWallpaperX/App/Playback/WallpaperManager+RuntimeSwitching.swift").read_text()
    settings = (REPO_ROOT / "MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift").read_text()
    methods = [method(manager, signature) for signature in (
        "func beginPlaybackIntent(runtime: WallpaperRuntimeKind? = nil) -> UInt64",
    )]
    control = (REPO_ROOT / "MyWallpaperX/App/Playback/WallpaperManager+PlaybackControl.swift").read_text()
    methods.append(method(control, "func stopCurrentPlayback("))
    application = (MANAGER / "WallpaperManager+WallpaperApplication.swift").read_text()
    methods += [method(application, signature) for signature in (
        "func hasSettledVideoSelection(", "func admitImportedVideoPlayback(", "func acceptsImportedVideoPlayback(",
        "func failImportedVideoPlayback(", "func prepareVideoSwitch(",
    )]
    methods += [method(routing, signature) for signature in (
        "func requestLibraryPlayback(reference: WallpaperReference, from snapshot:",
        "func requestLibraryPlayback(reference: WallpaperReference, source:",
        "func dispatchLibraryPlayback(", "func acceptsLibraryPlayback(",
        "private func retireOutput(", "func switchPrepared(", "func switchVisible(", "func switchFailed(",
        "func scheduleSwitchDeadline(", "func runSwitchEffects(", "private func commitSwitch(",
        "private func pruneSwitchSelection(", "private func finishSwitchSettlementObservers(",
    )]
    methods += [method(settings, signature) for signature in (
        "func settleVideoDisplayScope(", "var libraryRotationInterval:", "var libraryRotationEligible:", "func stopAutoSwitchTimer()",
        "func refreshAutoSwitchTimerIfNeeded(",
        "struct SceneQualityReload", "func reapplyEditedSceneQuality()", "func acceptsSceneQualityReload(",
        "func finishSceneQualitySelection(", "func discardDeferredSceneQualityEdit()",
        "private func withdrawSceneQualityReload(", "private func startSceneQualityReload(",
        "private var sceneQualityReloadSession:", "private func reloadLibrarySession(",
    )]
    methods.append("func wireVideoEnd(_ engine: WallpaperEngine) {\n" + "\n".join(
        method(routing, edge) for edge in (
            "engine.videoEndDeliveryAdmission =", "engine.videoPlaybackEnded ="
        )) + "\n}")
    engine = (REPO_ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+DaemonEvents.swift").read_text()
    timer_storage = next(line for line in manager.splitlines() if 'var autoSwitchTimerArm:' in line)
    timer_storage += '\n' + method(manager, 'var autoSwitchTimer: Timer?').replace(': Timer?', ':Timer?')
    commit_property = next(line for line in manager.splitlines() if 'var workshopPlaybackCommitted:' in line)
    return SUPPORT.replace("// WORKSHOP_COMMIT_PROPERTY", commit_property) \
        .replace("// ROTATION_TIMER_STORAGE", timer_storage) \
        .replace("// SELECTION", method(routing, "enum RuntimeSwitchSelection")) \
        .replace("// MANAGER_METHODS", "\n".join(methods)) \
        .replace("// ENGINE_METHOD", method(engine, "func replayDeferredVideoEndIfNeeded()"))


class ImportedVideoAutoplayGateTests(unittest.TestCase):
    def run_product_harness(self, program, expected):
        with tempfile.TemporaryDirectory(prefix="mwx-autoplay-transaction-") as directory:
            folder=Path(directory)
            source,binary=folder / "Harness.swift",folder / "harness"
            source.write_text(product_harness() + program)
            # Snapshot shared sources so another lane's integration save cannot
            # invalidate an in-progress Swift compilation.
            sources=[]
            for original in GATE_SOURCES:
                copy=folder / original.name
                copy.write_bytes(original.read_bytes());sources.append(str(copy))
            built=subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",
                *sources,str(source),"-o",str(binary)],capture_output=True,text=True,timeout=60)
            self.assertEqual(built.returncode,0,built.stdout+built.stderr)
            result=subprocess.run([str(binary)],capture_output=True,text=True,timeout=10)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn(expected,result.stdout)

    def test_stop_revokes_pending_selection_once_and_disarms_rotation(self):
        self.run_product_harness(r'''
@main enum StopChecks {
    @MainActor static func main() {
        let manager = WallpaperManager()
        let current = candidate(manager, .video, path: "/old-video")
        current.show(manager)
        let timer = manager.autoSwitchTimer!
        let pending = candidate(manager, .video, path: "/new-video")
        precondition(manager.pendingWallpaper != nil)
        var cleared = 0, stopped = 0
        let subscription = manager.$pendingWallpaper.dropFirst().sink { if $0 == nil { cleared += 1 } }
        manager.libraryPlaybackStopped = { stopped += 1 }
        manager.stopCurrentPlayback()
        pending.show(manager)
        withExtendedLifetime(subscription) {}
        print("cleared=\(cleared) stopped=\(stopped)")
        precondition(manager.currentWallpaper == nil && manager.pendingWallpaper == nil && !manager.isPlaying)
        precondition(manager.playbackSwitch.pending == nil && manager.playbackSwitch.committed == nil)
        precondition(!timer.isValid && manager.autoSwitchTimer == nil && !manager.libraryRotationDeadline.isRunning)
    }
}
''', "cleared=1 stopped=1")

    def test_preparation_revoke_and_failed_intent_restore(self):
        self.run_product_harness(r'''
@main enum Check {
    @MainActor static func main() {
        let manager=WallpaperManager()
        let committed=candidate(manager,.video,path:"/old-video");committed.show(manager)
        precondition(manager.libraryPlaybackSequence.committed?.ticket == committed.ticket
            && manager.libraryPlaybackSequence.pending == nil && manager.playbackSwitch.pending == nil
            && manager.libraryRotationDeadline.isRunning && manager.autoSwitchTimer?.isValid == true)
        let scene=candidate(manager,.scene)
        let oldAutoplay=ImportedVideoAutoplayGate.shared.claim(),oldEpoch=manager.playbackIntentEpoch
        var installedBeforeCancel=false
        scene.onCancel={installedBeforeCancel=manager.requestedRuntime == .web
            && manager.playbackIntentEpoch == oldEpoch+1}
        let epoch=manager.beginPlaybackIntent(runtime:.web)
        precondition(epoch == oldEpoch+1 && installedBeforeCancel && scene.cancellations == 1)
        precondition(!ImportedVideoAutoplayGate.shared.isCurrent(oldAutoplay))
        precondition(manager.pendingWallpaper == nil && manager.autoSwitchTimer == nil)
        manager.refreshAutoSwitchTimerIfNeeded()
        precondition(manager.playbackSwitch.pending?.selection.ticket.runtime == .web
            && !manager.libraryRotationDeadline.isRunning && manager.autoSwitchTimer == nil,
            "settings refresh cannot restart retained Video timer while Web is pending")
        let engine = WallpaperEngine.shared
        engine.displayScopeRequests.removeAll()
        manager.settings.multiDisplayEnabled = false
        manager.settleVideoDisplayScope()
        precondition(engine.displayScopeRequests.isEmpty)
        manager.switchFailed(manager.playbackSwitch.pending!.selection.ticket,reason:"controlled cancellation")
        precondition(engine.displayScopeRequests.count == 1
            && engine.displayScopeRequests.first?.0 == false
            && engine.displayScopeRequests.first?.1 == manager.playbackSwitch.committed?.executionID)
        precondition(manager.requestedRuntime == .video && manager.activeWallpaperRuntime == .video
            && manager.currentWallpaper?.path == "/old-video" && manager.autoSwitchTimer != nil)
        let failedVideo=candidate(manager,.video)
        manager.refreshAutoSwitchTimerIfNeeded()
        precondition(manager.playbackSwitch.pending?.selection.ticket == failedVideo.ticket
            && !manager.libraryRotationDeadline.isRunning && manager.autoSwitchTimer == nil)
        manager.switchFailed(failedVideo.ticket,reason:"video failed")
        precondition(manager.pendingWallpaper == nil && manager.autoSwitchTimer != nil
            && manager.currentWallpaper?.path == "/old-video")
        let committedScene=candidate(manager,.scene);committedScene.show(manager)
        _=manager.beginPlaybackIntent(runtime:.web);manager.switchFailed(manager.playbackSwitch.pending!.selection.ticket,reason:"controlled cancellation")
        precondition(manager.requestedRuntime == .scene && manager.autoSwitchTimer != nil
            && manager.libraryPlaybackSequence.committed?.ticket.runtime == .scene,
            "Scene now receives the same source-bound automatic rotation clock")
        manager.stopAutoSwitchTimer()

        for rollback in ["failed", "withdrawn", "rejected-output"] {
            let isolated=WallpaperManager()
            let active=candidate(isolated,.video,path:"/retained")
            active.show(isolated)
            let engine=WallpaperEngine.shared
            engine.displayScopeRequests.removeAll()
            var restore: ((Bool) -> Void)?
            active.onActivity={ enabled, done in
                if enabled { restore=done } else { done(true) }
            }
            let pending=candidate(isolated,.web)
            precondition(!isolated.playbackSwitch.committedOutputActive && pending.activations == 1)
            isolated.settings.multiDisplayEnabled=false
            if rollback == "withdrawn" {
                isolated.runSwitchEffects(isolated.playbackSwitch.withdraw(pending.ticket))
            } else {
                isolated.switchFailed(pending.ticket,reason:"injected Web failure after activation")
            }
            precondition(restore != nil && engine.displayScopeRequests.isEmpty)
            restore?(rollback != "rejected-output")
            if rollback == "rejected-output" {
                precondition(engine.displayScopeRequests.isEmpty)
            } else {
                precondition(engine.displayScopeRequests.count == 1
                    && engine.displayScopeRequests[0].0 == false && engine.displayScopeRequests[0].1 == active.id)
            }
            isolated.stopAutoSwitchTimer()
        }
        print("preparation-intent-restore-pass")
    }
}
''', "preparation-intent-restore-pass")

    def test_scene_quality_edits_reuse_only_qualified_preparations(self):
        self.run_product_harness(r'''
final class PreferenceWrites: UserDefaults {
    var values: [String: Any] = [:]

    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
    }
}

@main enum Check {
    @MainActor static func main() {
        let writes = PreferenceWrites()
        func apply(_ quality: PlaybackQualityPreference) {
            quality.write(to: writes)
            UserDefaults.standard.register(defaults: writes.values)
            precondition(PlaybackQualityPreference.current == quality)
        }

        let manager = WallpaperManager(), daemon = SceneDaemonClient.shared
        let active = candidate(manager, .scene); active.show(manager)
        var requested = PlaybackQualityPreference.defaults
        let enabledQuality = requested.scene
        daemon.activeSwitchExecution = .init(ticket: active.ticket, renderPreparation:
            .init(quality: enabledQuality, inPlaceReflectionSupport: .prepared), presented: true)
        requested.scene.reflections = .disabled
        apply(requested)
        manager.reapplyEditedSceneQuality()
        precondition(manager.playbackSwitch.committed?.ticket == active.ticket
            && manager.playbackSwitch.pending == nil && manager.sceneQualityReload == nil
            && manager.playbackIntentEpoch == active.ticket.epoch,
            "a qualified active Scene must keep its ticket after a reflection-only edit")

        let textureIndependent = SceneRenderPreparation(quality: enabledQuality,
            inPlaceReflectionSupport: .prepared, hasNoTierSensitiveTextures: true)
        daemon.activeSwitchExecution = .init(ticket: active.ticket, renderPreparation: textureIndependent, presented: true)
        requested.scene.reflections = .enabled
        for tier in SceneTextureQuality.allCases {
            requested.scene.textures = tier
            apply(requested)
            manager.reapplyEditedSceneQuality()
            precondition(manager.playbackSwitch.committed?.ticket == active.ticket
                && manager.playbackSwitch.pending == nil && manager.sceneQualityReload == nil,
                "a texture-independent preparation must keep its current execution for any texture tier")
        }
        daemon.activeSwitchExecution = .init(ticket: active.ticket, renderPreparation:
            .init(quality: enabledQuality, inPlaceReflectionSupport: .prepared), presented: true)
        requested.scene.textures = .performance
        apply(requested)
        manager.reapplyEditedSceneQuality()
        let coldTicket = manager.playbackSwitch.pending!.selection.ticket
        precondition(coldTicket != active.ticket && manager.sceneQualityReload?.candidate == coldTicket,
            "a texture change in the same preparation vector must prepare a candidate")
        daemon.pendingSwitchExecution = .init(ticket: coldTicket, renderPreparation:
            .init(quality: requested.scene, inPlaceReflectionSupport: .prepared), presented: false)
        requested.scene.reflections = .disabled
        apply(requested)
        manager.reapplyEditedSceneQuality()
        precondition(manager.playbackSwitch.pending?.selection.ticket == coldTicket
            && manager.sceneQualityReload?.quality == requested.scene.preparationQuality
            && manager.acceptsSceneQualityReload(coldTicket),
            "a capable pending receipt must survive a reflection edit with unchanged cold fields")

        let stale = NativeEndpoint(coldTicket)
        daemon.pendingSwitchExecution = .init(ticket: coldTicket, renderPreparation:
            .init(quality: enabledQuality, inPlaceReflectionSupport: .prepared), presented: false)
        manager.switchPrepared(coldTicket, endpoint: stale.endpoint)
        precondition(stale.activations == 0 && manager.playbackSwitch.pending == nil
            && manager.playbackSwitch.committed?.ticket == active.ticket,
            "a stale cold quality receipt must not displace the active Scene")

        daemon.activeSwitchExecution = .init(ticket: active.ticket, renderPreparation:
            .init(quality: enabledQuality, inPlaceReflectionSupport: .none), presented: true)
        requested.scene = enabledQuality
        requested.scene.reflections = .disabled
        apply(requested)
        manager.reapplyEditedSceneQuality()
        precondition(manager.playbackSwitch.pending?.selection.ticket == manager.sceneQualityReload?.candidate
            && manager.sceneQualityReload != nil,
            "a legacy active receipt without the capability must prepare a replacement")
        manager.stopAutoSwitchTimer()

        enum LastAction { case auto, finalizing, revert, importRoundTrip, newerSelection, fail }
        for action in [LastAction.auto, .finalizing, .revert, .importRoundTrip, .newerSelection, .fail] {
            let host = WallpaperManager()
            let prior = candidate(host, .video)
            prior.show(host)
            var retirePrior: (() -> Void)?
            prior.onRetire = { retirePrior = $0 }
            let selected = candidate(host, .scene)
            requested.scene = enabledQuality
            apply(requested)

            let prepared = SceneDaemonClient.Execution(ticket: selected.ticket,
                renderPreparation: .init(quality: enabledQuality, inPlaceReflectionSupport: .none),
                presented: false, id: selected.id)
            daemon.pendingSwitchExecution = prepared
            selected.onFinalize = {
                daemon.pendingSwitchExecution = nil
                daemon.activeSwitchExecution = prepared
                if action == .finalizing {
                    requested.scene.textures = .automatic
                    apply(requested)
                    host.reapplyEditedSceneQuality()
                }
            }
            let originalProposal = host.libraryPlaybackSequence.pending!.proposal
            precondition(host.playbackSwitch.pending?.phase == .activating)
            requested.scene.textures = .performance
            apply(requested)
            host.reapplyEditedSceneQuality()
            precondition(host.playbackSwitch.pending?.selection.ticket == selected.ticket
                && host.acceptsSceneQualityReload(selected.ticket))

            if action == .fail {
                host.switchFailed(selected.ticket, reason: "candidate lost")
                precondition(host.sceneQualityReload == nil && host.playbackSwitch.committed?.ticket == prior.ticket)
                host.stopAutoSwitchTimer()
                continue
            }

            selected.show(host)
            precondition(selected.finalizations == 0 && retirePrior != nil
                && host.playbackSwitch.pending == nil && host.playbackSwitch.committed?.ticket == selected.ticket)
            switch action {
            case .auto, .revert:
                requested.scene.textures = action == .auto ? .automatic : .full
                apply(requested)
                host.reapplyEditedSceneQuality()
            case .importRoundTrip:
                host.discardDeferredSceneQualityEdit()
                requested.scene.textures = .automatic
                apply(requested)
                requested.scene.textures = .performance
                apply(requested)
            case .newerSelection:
                _ = candidate(host, .web)
            case .finalizing:
                break
            case .fail:
                preconditionFailure("failure already settled")
            }

            retirePrior?()
            if action == .auto || action == .finalizing {
                let replacement = host.libraryPlaybackSequence.pending
                precondition(selected.finalizations == 1
                    && replacement?.ticket != selected.ticket
                    && replacement?.proposal.entry.reference == originalProposal.entry.reference
                    && replacement?.proposal.snapshot == originalProposal.snapshot
                    && replacement?.proposal.cause == .settingsReload
                    && host.sceneQualityReload?.quality?.textures == .automatic)
            } else {
                precondition(host.sceneQualityReload == nil
                    && host.playbackSwitch.pending?.selection.ticket.runtime != .scene)
            }
            host.stopAutoSwitchTimer()
        }
        print("scene-quality-reuse-pass")
    }
}
''', "scene-quality-reuse-pass")

    def test_termination_revokes_delayed_web_completion_before_cleanup(self):
        service=(REPO_ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService.swift").read_text()
        delegate=(REPO_ROOT / "MyWallpaperX/App/AppDelegate.swift").read_text()
        program=r'''
@MainActor final class SteamWorkshopService {
    static let shared=SteamWorkshopService()
    var webLaunchIntentGeneration:UInt64=0
    var webLaunchPreparationTask:Task<Void,Never>?
    var cancelWebProcessPreparation:(()->Void)?
    // SERVICE
}
@MainActor final class ScreenSaverCoordinator {
    static let shared=ScreenSaverCoordinator()
    func cancel(){Trace.values.append("screenSaverCancel")}
}
@MainActor final class ScreenSaverActivityMonitor {
    static let shared=ScreenSaverActivityMonitor()
    func stop(){Trace.values.append("screenSaverMonitorStop")}
}
@MainActor final class AppDelegate {
    var didPrepareProductTermination=false
    var pendingInitialWindowOpen:DispatchWorkItem?,statusBarController:Int?
    // DELEGATE
}
@main enum Check {
    @MainActor static func main() async {
        let manager=WallpaperManager.shared,service=SteamWorkshopService.shared,engine=WallpaperEngine.shared
        let pendingEpoch=manager.beginPlaybackIntent(runtime:.web)
        let pendingGeneration=service.advanceWebLaunchIntentGeneration()
        let importToken=ImportedVideoAutoplayGate.shared.claim()
        var cancellations=0
        Trace.values=[]
        engine.cancellation={_ in precondition(manager.playbackIntentEpoch > pendingEpoch
            && manager.requestedRuntime == nil,"stop must install revoked epoch before endpoint cancellation")}
        service.cancelWebProcessPreparation={
            precondition(manager.playbackIntentEpoch > pendingEpoch && manager.requestedRuntime == nil)
            precondition(!ImportedVideoAutoplayGate.shared.isCurrent(importToken))
            Trace.values.append("steamCancel");cancellations += 1
        }
        manager.onFlush={precondition(cancellations == 1 && service.webLaunchIntentGeneration > pendingGeneration
            && manager.requestedRuntime == nil,"flush follows product and asynchronous Steam revocation")}
        service.webLaunchPreparationTask = Task { @MainActor in
            await Task.yield()
            precondition(Task.isCancelled, "termination cancels the producer before it resumes")
        }
        let pendingTask=service.webLaunchPreparationTask!
        let app=AppDelegate();app.prepareProductTermination();await pendingTask.value
        precondition(pendingTask.isCancelled && service.webLaunchPreparationTask == nil)
        precondition(cancellations == 1 && engine.epoch == manager.playbackIntentEpoch)
        precondition(Trace.values == ["screenSaverCancel","cancelEndpoint","adopt","steamCancel","restoreDesktop","flush","cleanup","screenSaverMonitorStop"])
        app.prepareProductTermination()
        precondition(engine.cleanups == 1 && cancellations == 1 && Trace.values.count == 8)
        print("termination-revoke-pass")
    }
}
'''
        program=program.replace("// SERVICE",method(service,"func advanceWebLaunchIntentGeneration() -> UInt64"))
        program=program.replace("// DELEGATE",method(delegate,"private func prepareProductTermination()"))
        self.run_product_harness(program,"termination-revoke-pass")

    def test_video_ready_rearms_timer_after_candidate_commits(self):
        self.run_product_harness(r'''
@main enum Check {
    @MainActor static func main() async {
        let manager=WallpaperManager(),engine=WallpaperEngine.shared
        var commits:[PlaybackSwitchTicket]=[]
        manager.libraryPlaybackCommitted={commits.append($0.ticket)}
        let web=candidate(manager,.web);web.show(manager)
        let video=candidate(manager,.video)
        precondition(video.activations == 1 && manager.currentWallpaper == nil
            && manager.activeWallpaperRuntime == .web && manager.autoSwitchTimer == nil)
        NotificationCenter.default.post(name:WallpaperEngine.playbackReadyNotification,
            object:nil,userInfo:["videoPath":"/new-video"])
        manager.switchVisible(video.ticket,executionID:UUID())
        precondition(manager.autoSwitchTimer == nil,"legacy ready and wrong native identity cannot commit")
        let installVideo=video.onFinalize
        video.onFinalize={
            precondition(manager.playbackSwitch.committed?.ticket == video.ticket
                && manager.currentWallpaper?.path == "/new-video" && manager.pendingWallpaper == nil
                && manager.autoSwitchTimer != nil,"product commit and timer rearm precede native finalize")
            installVideo?()
        }
        video.show(manager)
        let timer=manager.autoSwitchTimer!
        precondition(video.finalizations == 1 && web.retirements == 1 && commits == [web.ticket,video.ticket])
        video.show(manager)
        NotificationCenter.default.post(name:WallpaperEngine.playbackReadyNotification,
            object:nil,userInfo:["videoPath":"/new-video"])
        precondition(manager.autoSwitchTimer === timer && video.finalizations == 1,
            "duplicate proof cannot restart committed Video timer")
        let retainedID=engine.activeVideoExecution!.id
        NotificationCenter.default.post(name:.init("WallpaperEnginePlaybackEndedNotification"),
            object:nil,userInfo:["videoPath":"/new-video"])
        precondition(manager.endedPaths.isEmpty && engine.videoEndState == nil,
            "unrelated legacy notification must not drive Video EOF")
        let pendingWeb=candidate(manager,.web)
        let adapter=engine.dedicatedWebHostAdapter as! WebDaemonHostAdapter
        adapter.hasPendingRequest=true
        pendingWeb.onCancel={adapter.hasPendingRequest=false}
        engine.videoEndState=(retainedID,false);engine.replayDeferredVideoEndIfNeeded()
        await drainMainQueue()
        precondition(manager.endedPaths.isEmpty && engine.videoEndState?.delivered == false,
            "retained Video EOF cannot steal pending Web selection")
        manager.switchFailed(pendingWeb.ticket,reason:"web preparation failed")
        await drainMainQueue()
        precondition(manager.requestedRuntime == .video && manager.autoSwitchTimer != nil
            && manager.endedPaths == ["/new-video"] && engine.videoEndState?.delivered == true)
        engine.replayDeferredVideoEndIfNeeded();await drainMainQueue()
        precondition(manager.endedPaths.count == 1,"deferred EOF must be delivered once")
        manager.endedPaths=[]
        let pendingScene=candidate(manager,.scene)
        engine.videoEndState=(retainedID,false);engine.replayDeferredVideoEndIfNeeded()
        await drainMainQueue()
        precondition(manager.endedPaths.isEmpty && engine.videoEndState?.delivered == false,
            "Scene preparation consumed an EOF that the product owner cannot accept")
        manager.switchFailed(pendingScene.ticket,reason:"scene preparation failed")
        await drainMainQueue()
        precondition(manager.endedPaths == ["/new-video"] && engine.videoEndState?.delivered == true,
            "Scene rollback lost retained Video EOF")
        let previousPreparations=engine.videoPreparations
        let explicitSameVideo=candidate(manager,.video)
        precondition(explicitSameVideo.ticket != video.ticket && engine.videoPreparations == previousPreparations+1
            && manager.pendingWallpaper != nil,"same URL is a new typed execution, including an ended slot")
        explicitSameVideo.show(manager)
        precondition(manager.pendingWallpaper == nil && manager.autoSwitchTimer != nil
            && engine.activeVideoExecution?.id != retainedID && engine.videoEndState == nil)
        manager.stopAutoSwitchTimer()
        print("video-ready-timer-pass")
    }
}
''',"video-ready-timer-pass")

    def test_workshop_commit_settles_only_its_loading_projection(self):
        manager = (REPO_ROOT / "MyWallpaperX/App/MyWallpaperXApplication.swift").read_text()
        service = (REPO_ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService.swift").read_text()
        assembly = method(manager, 'WallpaperManager.shared.workshopPlaybackCommitted =')
        projection = "\n".join(method(service, signature) for signature in (
            "func markLaunchPending(", "func clearLaunchPending("))
        program = r'''
@MainActor final class SteamWorkshopService {
    static let shared = SteamWorkshopService()
    @Published var launchPendingRecordID: String?
    // PROJECTION
}
@main enum WorkshopCommitChecks {
    @MainActor static func main() {
        let manager = WallpaperManager.shared
        let workshop = SteamWorkshopService.shared
        // ASSEMBLY
        var recordTransitions: [String?] = []
        var acceptDuringClear: (() -> Void)?
        let observer = workshop.$launchPendingRecordID.dropFirst().sink { value in
            recordTransitions.append(value)
            if value == nil { acceptDuringClear?() }
        }
        let video = candidate(manager, .video, path: "/old-video")
        workshop.markLaunchPending(recordID: "web")
        let unrelatedImport = ImportedVideoAutoplayGate.shared.claim()
        video.show(manager)
        precondition(workshop.launchPendingRecordID == "web"
            && ImportedVideoAutoplayGate.shared.isCurrent(unrelatedImport))
        let web = candidate(manager, .web)
        let token = ImportedVideoAutoplayGate.shared.claim()
        precondition(workshop.launchPendingRecordID == "web" && web.finalizations == 0)
        var settledBeforeFinalize = false
        web.onFinalize = {
            settledBeforeFinalize = workshop.launchPendingRecordID == nil
                && manager.lastWorkshopPlaybackRecordID == "web"
        }
        web.show(manager)
        precondition(settledBeforeFinalize && web.finalizations == 1
            && recordTransitions == ["web", nil] && ImportedVideoAutoplayGate.shared.isCurrent(token))
        web.show(manager)
        precondition(recordTransitions.count == 2 && web.finalizations == 1)

        workshop.markLaunchPending(recordID: "web")
        let recovery = NativeEndpoint(web.ticket)
        manager.switchPrepared(web.ticket, endpoint: recovery.endpoint)
        recovery.show(manager)
        precondition(workshop.launchPendingRecordID == "web" && recordTransitions.count == 3
            && recovery.finalizations == 1 && manager.playbackSwitch.committed?.executionID == recovery.id)

        let scene = candidate(manager, .scene, path: "not-current-workshop-mark")
        scene.show(manager)
        precondition(workshop.launchPendingRecordID == "web" && recordTransitions.count == 3)
        let failure = candidate(manager, .web)
        manager.switchFailed(failure.ticket, reason: "fixture")
        failure.show(manager)
        precondition(workshop.launchPendingRecordID == "web" && recordTransitions.count == 3
            && failure.finalizations == 0)

        let still = candidate(manager, .systemStill)
        manager.switchSelections[still.ticket.id] = .systemStill(URL(fileURLWithPath: "/not-read"))
        still.show(manager)
        precondition(workshop.launchPendingRecordID == "web" && recordTransitions.count == 3)

        let next = candidate(manager, .web, path: "/reentrant")
        var reentry: NativeEndpoint?
        acceptDuringClear = {
            acceptDuringClear = nil
            precondition(manager.lastWorkshopPlaybackRecordID == "web"
                && manager.playbackSwitch.committed?.ticket == next.ticket && next.finalizations == 0)
            reentry = candidate(manager, .scene, path: "/new-during-presentation")
        }
        next.show(manager)
        guard let reentry else { fatalError("Original loading projection must deliver before finalize") }
        precondition(workshop.launchPendingRecordID == nil
            && manager.playbackSwitch.pending?.selection.ticket == reentry.ticket)
        workshop.markLaunchPending(recordID: "scene")
        next.show(manager)
        precondition(workshop.launchPendingRecordID == "scene")
        reentry.show(manager)
        precondition(workshop.launchPendingRecordID == nil
            && manager.playbackSwitch.committed?.ticket == reentry.ticket
            && recordTransitions == ["web", nil, "web", nil, "scene", nil])
        withExtendedLifetime(observer) {}
        print("workshop-commit-projection-pass")
    }
}
'''
        self.run_product_harness(program.replace("// ASSEMBLY", assembly).replace("// PROJECTION", projection),
                                 "workshop-commit-projection-pass")

    def test_latest_runtime_intent_controls_autoplay(self) -> None:
        program = """
        import Foundation

        let gate = ImportedVideoAutoplayGate.shared
        final class TestLifetime: PlaybackResourceLifetime {}

        let firstRequest = gate.claim()
        let latestRequest = gate.claim()
        precondition(!gate.isCurrent(firstRequest))
        precondition(gate.isCurrent(latestRequest))

        // A delayed import cannot replace the latest explicit playback intent.
        precondition(!gate.isCurrent(firstRequest))

        let staleAfterNewIntent = gate.claim()
        gate.invalidate() // Accepted product intent revokes before preparation.
        precondition(!gate.isCurrent(staleAfterNewIntent))

        let replacedSameItem = gate.claim()
        let currentSameItem = gate.claim()
        precondition(!gate.isCurrent(replacedSameItem))
        precondition(gate.isCurrent(currentSameItem))

        let lifetime = TestLifetime()
        let reference = WallpaperReference(provider: .pixabay, sourceID: "42")
        let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 1,
            entries: [.init(reference: reference, runtime: .video, isPlayable: true)])
        var sequence = WallpaperPlaybackSequence()
        let proposal = sequence.proposeSelection(reference, from: snapshot)!
        let ticket = PlaybackSwitchTicket(epoch: 1, id: UUID(), runtime: .video)
        precondition(sequence.stage(proposal, ticket: ticket))
        let pending = sequence.pending!
        let admission = ImportedVideoPlaybackAdmission(
            autoplayToken: currentSameItem, reference: reference, libraryPending: pending)
        let request = ImportedVideoPlaybackRequest(
            localURL: URL(fileURLWithPath: "/tmp/latest.mp4"),
            admission: admission,
            resourceLifetime: lifetime
        )
        precondition(request.localURL.path == "/tmp/latest.mp4")
        precondition(request.admission == admission)
        precondition(request.admission.libraryPending == pending && request.admission.ticket == ticket)
        precondition(request.admission.autoplayToken == currentSameItem)
        precondition(request.resourceLifetime === lifetime)

        print("imported-video-autoplay-gate-pass")
        """
        with tempfile.TemporaryDirectory() as directory:
            directory_path = Path(directory)
            main_source = directory_path / "main.swift"
            executable = directory_path / "gate-test"
            main_source.write_text(program, encoding="utf-8")
            subprocess.run(
                [
                    "/usr/bin/xcrun",
                    "swiftc",
                    *(str(source) for source in GATE_SOURCES),
                    str(main_source),
                    "-o",
                    str(executable),
                ],
                cwd=REPO_ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            result = subprocess.run(
                [str(executable)],
                check=True,
                capture_output=True,
                text=True,
            )
        self.assertEqual(result.stdout.strip(), "imported-video-autoplay-gate-pass")

    def test_reentrant_commit_revokes_only_stale_handoff_retention(self):
        self.run_product_harness(r'''
@main enum Check {
    @MainActor static func main() {
        let cases:[(String,Bool,WallpaperRuntimeKind?)]=[
            ("current",false,nil),("web",true,.web),("video",true,.video),
            ("scene",true,.scene),("stop",true,nil)]
        for (name,reenters,runtime) in cases {
            let manager=WallpaperManager()
            let old=candidate(manager,.scene);old.show(manager)
            let successor=candidate(manager,.web)
            var latestEpoch:UInt64?
            manager.libraryPlaybackCommitted={_ in
                manager.libraryPlaybackCommitted=nil
                if reenters {latestEpoch=manager.beginPlaybackIntent(runtime:runtime)}
            }
            successor.show(manager)
            precondition(old.retirements == 1 && old.replacements.count == 1,
                "old handoff and barrier must not be dropped: "+name)
            let expected=(!reenters || runtime == .scene) ? successor.ticket : nil
            precondition(old.replacements[0] == expected,
                "only current successor or newer Scene may retain the old helper: "+name)
            precondition(manager.playbackSwitch.retirements.isEmpty
                && manager.switchEndpoints[old.id] == nil,
                "optional retention refusal still completes exact old retirement: "+name)
            if let latestEpoch {
                precondition(manager.playbackIntentEpoch == latestEpoch
                    && manager.requestedRuntime == runtime)
            }
            manager.stopAutoSwitchTimer()
        }
        print("reentrant-handoff-retention-pass")
    }
}
''',"reentrant-handoff-retention-pass")


if __name__ == "__main__":
    unittest.main()
