"""Execute Workshop load/lease and Scene shutdown owners with isolated files and real child processes."""
import pathlib
import subprocess
import tempfile
import unittest
from script.tests.steam.test_steam_library_transaction import SOURCES, CORE, ROOT
from script.tests.steam.test_steam_library_interactions import method


class SteamPlaybackLifetimeTests(unittest.TestCase):
    def test_reload_lease_and_generation_scoped_shutdown(self):
        ipc = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC'
        client = (ipc / 'SceneDaemonClient.swift').read_text()
        events = (ipc / 'SceneDaemonClient+Events.swift').read_text()
        storage = (ipc / 'SceneDaemonClient+ScriptStorage.swift').read_text()
        reclamation = (CORE / 'Library/SteamWorkshopService+LibraryReclamation.swift').read_text()
        scene = CORE.parent / 'Scene/SteamWorkshopService+ScenePlayback.swift'
        harness = r'''
import AppKit
struct SteamWorkshopScenePreset {
    init(record: SteamWorkshopDownloadRecord) {}
    let values: [String:SceneUserPropertyValue] = [:]
    let textures: [String:ScenePlaybackTextureReference] = [:]
}
struct SceneUserPropertyValue {}
enum WallpaperPlaybackSequence { struct Pending {} }
enum WallpaperProvider { case steamWorkshop }
struct WallpaperReference { let provider:WallpaperProvider;let sourceID:String }
struct ScenePlaybackTextureReference {}
struct ScenePlaybackPresentation { init() {} }
// 真实形状见 WallpaperEngineCommand.swift；抽取的 stop/shutdown 路径会构造
// .failed(String) 等分支，stub 枚举必须承接这些调用点。
enum ScenePlaybackTextureUpdateOutcome { case applied, failed(String), superseded, unavailable }
struct ScenePlaybackLoadRequest {
    let rootURL: URL
    let recordID: String?
    var source: ScenePlaybackSource? = nil
}
struct ScenePreparedCallbackPropertyReachability: Decodable {
    struct Source: Decodable { let rootPath: String }
    let source: Source
    let scriptGeneration: UInt64
}
struct SceneFramePresentation { let requestID: UUID; let recordID: String?; let uptimeMicros: UInt64 }
struct SceneWallpaperLaunchState {
    enum Phase: String { case accepted, launched, cancelled, failed, stopped }
    let requestID: UUID
    let recordID: String?
    let phase: Phase
    let message: String
    var callbackPropertyReachability: ScenePreparedCallbackPropertyReachability? = nil
}
enum SceneDaemonProtocol { static let version = 2 }
struct Backoff { mutating func reset() {} }
extension Notification.Name {
    static let sceneWallpaperLaunchStateDidChange = Notification.Name("launch")
    static let sceneWallpaperFirstFrameDidPresent = Notification.Name("first-frame")
    static let steamWorkshopSceneReadyToRender = Notification.Name("render")
}
@MainActor final class SceneDaemonClient {
    var warmSessionPending = false
    var pendingSwitchTicket: Int?, activeSwitchTicket: Int?
    var queuedSwitchPreparation: Int?
    struct CommittedSwitchRecovery { let ticket: Int }
    var committedSwitchRecovery: CommittedSwitchRecovery?
    final class SwitchExecution {
        let generation: UInt64 = 0, requestID = UUID(), id = UUID(), ticket = 0
        var activated = false, presented = false
    }
    var pendingSwitchExecution: SwitchExecution?, activeSwitchExecution: SwitchExecution?
    var switchPrepared: Bool?
    var switchVisible: ((Int, UUID) -> Void)?
    var switchFailed: ((Int, String) -> Void)?
    var switchLost: ((Int, String) -> Void)?
    func finishSwitchControlsAfterExit(generation: UInt64) {}
    func rememberCommittedSwitchForRecovery(){}
    func adoptQueuedSwitchPreparationForRecovery(){}
    func resumeCommittedSwitchRecoveryIfPossible(after ticket:Int?){}
    var transport: DaemonProcessTransport?
    func discardIdleTransport() {}
    var retiringTransports: [UInt64: DaemonProcessTransport] = [:]
    var sessionGeneration: UInt64 = 0
    var expectedTerminationGenerations: Set<UInt64> = []
    var restartWorkItem: DispatchWorkItem?
    var handshakeWorkItem: DispatchWorkItem?
    var scriptStorageResets: [String: ScriptStorageReset] = [:]
    func advanceScriptStorageResets() { precondition(scriptStorageResets.isEmpty) }
    func replayPendingIntent() { fatalError("Shutdown must not replay a stopped selection") }
    var pendingIntent: ScenePlaybackLoadRequest?
    var activeIntent: ScenePlaybackLoadRequest?
    var pendingPresentationRequestID: UUID?
    var pendingPresentationReachability: ScenePreparedCallbackPropertyReachability?
    struct Facts {
        let transportGeneration: UInt64; let requestID: UUID; let recordID: String?
        let reachability: ScenePreparedCallbackPropertyReachability
    }
    var activeCallbackPropertyFacts: Facts?
    var requestResourceLifetimes: [UUID: PlaybackResourceLifetime] = [:]
    var pendingRequestID: UUID?
    var activeRequestID: UUID?
    var activeRecordID: String?
    var pendingPropertyRevisions: [UInt64: String] = [:]
    var endpointReady = false
    var sourceSchemaVersion: Int?
    var requestRetirementSchemaVersion: Int?
    var latestFrameStats: Int?
    var launchState: SceneWallpaperLaunchState?
    // 自截帧回调桩：真实 stop(postsLaunchState:) 方法体被拼接进本桩类，
    // 其中的 failPendingFrameCaptures() 清理调用需要这两个成员。
    var pendingFrameCaptureCompletions: [String: (URL?) -> Void] = [:]
    func failPendingFrameCaptures() {
        let completions = pendingFrameCaptureCompletions.values
        pendingFrameCaptureCompletions.removeAll()
        completions.forEach { $0(nil) }
    }
    var restartBackoff = Backoff()
    struct RetainedResourceLifetime {
        let rootURL: URL
        let recordID: String?
        var source: ScenePlaybackSource? = nil
        let lifetime: PlaybackResourceLifetime
    }
    var pendingResourceLifetime: RetainedResourceLifetime?
    var activeResourceLifetime: RetainedResourceLifetime?
    var retiringResourceLifetimes: [UInt64: [PlaybackResourceLifetime]] = [:]
    var shutdownCompletions: [(generations: Set<UInt64>, completion: () -> Void)] = []
    func revokeAudioSpectrumDemand(generation: UInt64) {}
    func revokeSystemMediaDemand(generation: UInt64) {}
    func resumeDeferredTextureUpdates(recordID: String?, requestID: UUID) {}
    static func double(_ value: Any?) -> Double? { value as? Double }
    func send(_ value: [String: Any]) {}
    // 用户纹理重载管线（真实方法体在 +UserTextures.swift）；抽取的
    // handleTermination/finishShutdownIfPossible 路径引用这些入口，保持
    // 无操作即可——本 harness 的断言不依赖纹理完成回调副作用。
    func bindDeferredTextureUpdates(recordID: String?, requestID: UUID) {}
    func fallbackReplayIntent(requestID: UUID) -> ScenePlaybackLoadRequest? { nil }
    func finishTextureReload(recordID: String?, outcome: ScenePlaybackTextureUpdateOutcome) {}
    func finishPendingTextureUpdates(_ outcome: ScenePlaybackTextureUpdateOutcome) {}
    func finishPendingShortcutUpdates(_ outcome: ScenePlaybackShortcutUpdateOutcome) {}
    func scheduleRestart(reason: String) { fatalError("unexpected restart: " + reason) }
    func publishFailure(code: String, message: String) { fatalError(code + message) }
''' + '\n'.join(method(client, signature) for signature in (
            '    func hasIntent(', '    func retainResourceLifetime(',
            '    func shutdown(', '    func stop(postsLaunchState:',
        )) + '\n' + method(storage, '    struct ScriptStorageReset {') + '\n' + method(
            storage, '    func resumeScriptStorageResets('
        ) + '\n' + '\n'.join(method(events, signature) for signature in (
            '    func handleLaunchState(', '    private func handleFirstFrame(', '    func handleTermination(',
            '    func finishShutdownIfPossible(',
        )) + '\n' + method((ipc / 'SceneDaemonClient+SwitchEndpoint.swift').read_text(), '    func commitPresentedScene(') + r'''
    func startProcess() throws {
        sessionGeneration += 1
        let generation = sessionGeneration
        let process = DaemonProcessTransport(executableURL: URL(fileURLWithPath: "/bin/cat"), arguments: [])
        process.onTermination = { [weak self] status in
            self?.handleTermination(status: status, generation: generation)
        }
        try process.start()
        transport = process
    }
    func launchPending() {
        let requestID = UUID()
        pendingRequestID = requestID
        if let lifetime = pendingResourceLifetime { requestResourceLifetimes[requestID] = lifetime.lifetime }
        let id = requestID.uuidString
        handleLaunchState(["phase": "accepted", "requestID": id,
            "recordID": pendingIntent!.recordID!, "message": "accepted"])
        handleLaunchState(["phase": "launched", "requestID": id,
            "recordID": pendingIntent!.recordID!, "message": "launched"])
        handleFirstFrame(["requestID": id, "recordID": pendingIntent!.recordID!, "uptimeMs": 1.0])
    }
}
enum ContentType { case scene }
struct SteamWorkshopDownloadRecord {
    let id: String
    let title: String
    let folderURL: URL
    let contentType = ContentType.scene
    let scenePresetHost: (id: String, folder: URL)? = nil
    let dependencyItemID: String? = nil
}
struct SteamWorkshopDownloadMetadataSnapshot: Codable {
    var commit: SteamWorkshopLibraryCommit?
    var legacyFolderURL: URL?
    var legacyRemoved: Bool? = nil
}
@MainActor final class SteamWorkshopService {
    var requestLibraryPlayback:((WallpaperReference)->Void)?
    var prepareScenePlaybackIntent:((String,Bool,WallpaperPlaybackSequence.Pending?)->(intentEpoch:UInt64,isCurrent:()->Bool,cancel:()->Void)?)? = { _,_,_ in
        (intentEpoch:1,isCurrent:{true},cancel:{})
    }
    var webLaunchIntentGeneration: UInt64 = 0
    var removingDownloadIDs: Set<String> = []
    let steamLibraryVersionLeaseRegistry = SteamWorkshopLibraryVersionLeaseRegistry()
    let steamDownloadLibraryRootURL: URL
    var downloadError: String?
    var statusMessage = ""
    init(_ root: URL) { steamDownloadLibraryRootURL = root }
    func clearLaunchPending(matching id: String) {}
    func loadManagedDownloadSnapshots(requireComplete: Bool, matchingItemID: String, includeLegacy: Bool)
        throws -> [String:SteamWorkshopDownloadMetadataSnapshot] {
        try SteamWorkshopLibraryTransaction.publishedMetadata(libraryRoot: steamDownloadLibraryRootURL,
            requireComplete: requireComplete, matchingItemID: matchingItemID).mapValues {
                try JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: $0)
            }
    }
    func scenePropertyOverrides(for record: SteamWorkshopDownloadRecord) -> [String: SceneUserPropertyValue] { [:] }
    func scenePresentation(for record: SteamWorkshopDownloadRecord) -> ScenePlaybackPresentation { .init() }
    func sceneShortcutConfiguration(for record: SteamWorkshopDownloadRecord) -> ScenePlaybackShortcutConfiguration { .empty }
    func withResolvedSceneTexturePropertyReferences(for record: SteamWorkshopDownloadRecord,
        completion: ([String: ScenePlaybackTextureReference]) -> Void) { completion([:]) }
''' + '\n'.join(method(reclamation, signature) for signature in (
            '    func libraryVersionLifetime(recordID:',
            '    struct SceneSourceAdmission {', '    func sceneSourceAdmission(')) + r'''
}
@main struct Harness {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        typealias T = SteamWorkshopLibraryTransaction
        let current = SteamWorkshopLibraryCommit(version: 3, workshopId: "123456", jobId: "job",
            attempt: 1, directoryName: "123456", manifestId: "123",
            contentDigest: String(repeating: "a", count: 64), contentType: "scene", entryPath: nil,
            committedAt: Date(), generation: UUID().uuidString.lowercased())
        let folder = try T.contentURL(for: current, libraryRoot: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(current).write(to: folder.appendingPathComponent(T.ownershipMarkerName))
        try T.publish(metadata: JSONEncoder().encode(SteamWorkshopDownloadMetadataSnapshot(
            commit: current, legacyFolderURL: folder)), itemID: current.workshopId, libraryRoot: root)
        let service = SteamWorkshopService(root)
        let leases = service.steamLibraryVersionLeaseRegistry
        let identity = T.storageIdentity(for: current)!
        let record = SteamWorkshopDownloadRecord(id: "123456", title: "fixture", folderURL: folder)
        let daemon = SceneDaemonClient()
        var loads = 0
        let observer = NotificationCenter.default.addObserver(forName: .steamWorkshopSceneReadyToRender,
            object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                let request = note.userInfo!["request"] as! SteamWorkshopScenePlaybackRequest
                daemon.retainResourceLifetime(request.resourceLifetime, rootURL: request.rootURL, recordID: request.recordID, source: request.source)
                daemon.pendingIntent = ScenePlaybackLoadRequest(rootURL: request.rootURL, recordID: request.recordID, source: request.source)
                loads += 1
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try daemon.startProcess()
        service.requestSceneRender(record, libraryPending:.init())
        precondition(leases.protectedStorageIdentities() == [identity])
        daemon.launchPending()
        service.requestSceneRender(record, newSelection:false) // same ticket/resource path used by a texture-property reload
        daemon.launchPending()
        precondition(loads == 2 && leases.protectedStorageIdentities() == [identity])
        precondition(!leases.beginReclamation(identity), "reloaded Scene must still pin its files")
        service.removingDownloadIDs.insert(record.id)
        service.requestSceneRender(record, libraryPending:.init())
        precondition(loads == 2 && service.downloadError != nil, "deletion fences reloading")

        var ended = false
        daemon.shutdown(postsLaunchState: true) { ended = true }
        precondition(!ended && leases.protectedStorageIdentities() == [identity],
            "shutdown request is not physical process completion")
        try daemon.startProcess() // a newer playback must not hold the older stop callback
        while !ended { await Task.yield() }
        precondition(daemon.transport?.isRunning == true)
        precondition(leases.protectedStorageIdentities().isEmpty)
        precondition(leases.beginReclamation(identity))
        leases.reclamationFailed(identity)

        // Stop a load that has not received accepted/launched yet.
        service.removingDownloadIDs.remove(record.id)
        service.requestSceneRender(record, libraryPending:.init())
        precondition(daemon.hasIntent(for: record.id) && daemon.activeRecordID == nil)
        var pendingEnded = false
        daemon.shutdown(postsLaunchState: true) { pendingEnded = true }
        precondition(leases.protectedStorageIdentities() == [identity])
        while !pendingEnded { await Task.yield() }
        precondition(leases.protectedStorageIdentities().isEmpty && !daemon.hasIntent(for: record.id))
        var idleEnded = false
        daemon.shutdown { idleEnded = true }
        while !idleEnded { await Task.yield() }
        precondition(daemon.retiringTransports.isEmpty && daemon.transport == nil)
        print("PASS: reload, deletion fence, pending stop, physical exit, newer generation")
    }
}
'''
        with tempfile.TemporaryDirectory(prefix='mwx-playback-lifetime-', dir='/private/tmp') as temp:
            folder = pathlib.Path(temp)
            source = folder / 'Harness.swift'
            source.write_text(harness)
            binary = folder / 'test'
            subprocess.run(['xcrun', 'swiftc', '-D', 'DEBUG', '-parse-as-library', *map(str, SOURCES),
                            str(ROOT / 'MyWallpaperX/Core/PlaybackControl/ScenePlaybackShortcut.swift'),
                            str(scene), str(source), '-o', str(binary)], check=True, timeout=120)
            result = subprocess.run([str(binary), str(folder / 'library')], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('PASS:', result.stdout)
