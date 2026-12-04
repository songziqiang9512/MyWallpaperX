"""Actual setAsWallpaper intent/Task cancellation with real preparation IO.

UI, manager callback and notification receiver are controlled. The production
setAsWallpaper and intent advance methods, capture, parser and lease owner run.
"""
from __future__ import annotations
import unittest
from script.tests.web.test_web_author_preparation import CHECKS, CORE, ROOT, WEB, harness_source, run_harness
from script.tests.steam.test_steam_library_interactions import method

ENTRY_SUPPORT = r'''
enum AlertStyle { case warning }
enum AlertResponse { case alertSecondButtonReturn }
func makeAppAlert(title: String, message: String, style: AlertStyle, buttons: [String]) -> Int { 0 }
func presentAppAlert(_ value: Int, in window: Int, completion: (AlertResponse) -> Void) {}
func appModalHostWindow() -> Int { 0 }
nonisolated enum WallpaperEngine { enum WebRuntimeProfile { case standard, highCompatibility } }
extension Notification.Name {
    static let steamWorkshopWebWallpaperReadyToPlay = Notification.Name("isolated-web-ready")
    static let steamWorkshopVideoReadyToPlay = Notification.Name("isolated-video-ready")
}
// A lock-protected receiver merely retains the opaque delivered token. It does
// not read token state or turn it into a Sendable product value.
nonisolated final class ReadyReceiver: @unchecked Sendable {
    let lock = NSLock()
    private var deliveredIDs: [String] = []
    private var tokens: [PlaybackResourceLifetime] = []
    private var hostsByRecord: [String: Set<String>] = [:]
    func receive(_ n: Notification) {
        lock.withLock {
            let id = n.userInfo?["recordID"] as! String
            deliveredIDs.append(id)
            hostsByRecord[id] = n.userInfo?["allowedNetworkHosts"] as? Set<String> ?? []
            if let token = n.userInfo?["resourceLifetime"] as? PlaybackResourceLifetime { tokens.append(token) }
        }
    }
    var ids: [String] { lock.withLock { deliveredIDs } }
    func hosts(_ id: String) -> Set<String> { lock.withLock { hostsByRecord[id] ?? [] } }
    func releaseTokens() { lock.withLock { tokens.removeAll() } }
}
@main enum IntentHarness {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        let service = SteamWorkshopService(); service.steamDownloadLibraryRootURL = root.appendingPathComponent("library")
        let folder = service.steamDownloadLibraryRootURL.appendingPathComponent("Web/123456", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"file":"missing-declaration.html","preset":{"speed":1}}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
        try Data("<html></html>".utf8).write(to: folder.appendingPathComponent("index.html"))
        let managedCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: "123456", jobId: "fixture", attempt: 1,
            directoryName: "123456", manifestId: "1", contentDigest: String(repeating: "a", count: 64), contentType: "web",
            entryPath: "index.html", committedAt: Date(), generation: UUID().uuidString.lowercased())
        try JSONEncoder().encode(managedCommit).write(to: folder.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        let record = SteamWorkshopDownloadRecord(id: "123456", folderURL: folder,
            projectFileURL: folder.appendingPathComponent("project.json"), entryURL: folder.appendingPathComponent("index.html"))
        let receiver = ReadyReceiver()
        let token = NotificationCenter.default.addObserver(forName: .steamWorkshopWebWallpaperReadyToPlay, object: nil, queue: nil) { notification in
            receiver.receive(notification)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        var processCancels = 0
        service.prepareWebPlaybackProcess = { pending in
            // Process preparation may synchronously revoke the prior provider
            // intent. The new request must sample its generation after this.
            service.advanceWebLaunchIntentGeneration()
            return (UUID(), { processCancels += 1 }, { true }, pending.ticket.epoch)
        }
        var sequence = WallpaperPlaybackSequence()
        var transaction = PlaybackSwitchTransaction()
        // The App supplies a staged product selection. Preserve the exact
        // provider record below so its current eligibility is still exercised.
        @MainActor @discardableResult
        func select(_ record: SteamWorkshopDownloadRecord) throws -> Bool {
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: record.id)
            let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .single(reference),
                revision: sequence.rotationGeneration,
                entries: [.init(reference: reference, runtime: .web, isPlayable: true)])
            let proposal = sequence.proposeSelection(reference, from: snapshot)!
            let (ticket, _) = transaction.begin(.web)
            check(sequence.stage(proposal, ticket: ticket), "fixture stages a real product selection")
            return service.setAsWallpaper(record, libraryPending: sequence.pending!)
        }
        // Entry eligibility is genuinely production code and must not read a
        // project or invoke legacy source discovery on the actor.
        trace.reset(); service.builds = []
        check(service.canLaunchDownloadRecord(record) && service.cachedCanLaunchDownloadRecord(record), "real entry eligibility")
        check(trace.rows.isEmpty && service.builds.isEmpty, "synchronous front door has no author reads/source builder")
        let entry = record.entryURL!
        try fm.removeItem(at: entry)
        check(!service.canLaunchDownloadRecord(record) && service.cachedCanLaunchDownloadRecord(record),
            "card projects the published entry while actual launch rejects its current deletion")
        try fm.createDirectory(at: entry, withIntermediateDirectories: true)
        check(!service.canLaunchDownloadRecord(record), "directory cannot masquerade as entry")
        try fm.removeItem(at: entry); try Data("<script>fetch('https://cdn.intent.test/config.json')</script>".utf8).write(to: entry)
        check(service.canLaunchDownloadRecord(record), "restored regular entry re-enables admission")
        try select(record)
        await service.webLaunchPreparationTask!.value
        check(receiver.ids == ["123456"] && service.webLaunchPreparationTask == nil, "new Web survives its own intent callback and releases only its handle")
        check(receiver.hosts("123456") == ["cdn.intent.test"], "actual ready publication carries the prepared author hosts")
        let activeStorage = SteamWorkshopLibraryTransaction.storageIdentity(containing: folder, libraryRoot: service.steamDownloadLibraryRootURL)!
        check(service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().contains(activeStorage), "actual ready notification consumer retains captured-root token after producer exits")
        receiver.releaseTokens()
        check(service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty, "consumer release ends transferred source lifetime")
        let before = service.webLaunchIntentGeneration
        var invalid = record; invalid.status = .queued
        try select(invalid)
        check(service.webLaunchIntentGeneration > before && service.webLaunchPreparationTask == nil, "invalid new request still advances/revokes at product entry")
        service.removeWebRuntimeCaches(for: record.id)
        trace.reset(); let oldGate = Gate(); trace.readGate = oldGate
        try select(record)
        let old = service.webLaunchPreparationTask!
        await oldGate.wait()
        let storage = SteamWorkshopLibraryTransaction.storageIdentity(containing: folder, libraryRoot: service.steamDownloadLibraryRootURL)!
        var next = record; next = SteamWorkshopDownloadRecord(id: "B", folderURL: folder,
            projectFileURL: record.projectFileURL, entryURL: record.entryURL)
        let nextGate = Gate(); trace.readGate = nextGate
        try select(next)
        let current = service.webLaunchPreparationTask!
        await nextGate.wait()
        check(old.isCancelled && service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().contains(storage), "new selection actually cancels stored old preparation while joined read owns lease")
        oldGate.release.signal(); await old.value
        check(service.webLaunchPreparationTask != nil && receiver.ids == ["123456"], "old defer cannot clear new handle or emit stale ready")
        nextGate.release.signal(); await current.value
        check(receiver.ids == ["123456", "B"] && service.webLaunchPreparationTask == nil, "only newest selection publishes real prepared output")
        receiver.releaseTokens()
        service.removeWebRuntimeCaches(for: next.id)
        trace.reset(); let crossGate = Gate(); trace.readGate = crossGate
        try select(next)
        let cross = service.webLaunchPreparationTask!
        await crossGate.wait()
        service.advanceWebLaunchIntentGeneration() // real callback target for non-Web intents/stop
        crossGate.release.signal(); await cross.value
        check(cross.isCancelled && receiver.ids == ["123456", "B"], "non-Web/stop callback target cancels real IO and blocks ready")
        check(service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty && processCancels >= 3,
            "renderer preparation and sole source lease release only after joins")
        NotificationCenter.default.removeObserver(token)
        service.removeWebRuntimeCaches(for: record.id)
        try select(record)
        await service.webLaunchPreparationTask!.value
        check(service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty,
            "ready notification without a consumer releases the sole source token when producer exits")
        service.downloadError = nil
        try Data("<html>new declared entry</html>".utf8).write(to: folder.appendingPathComponent("other.html"))
        try Data(#"{"file":"other.html"}"#.utf8).write(to: record.projectFileURL!)
        try select(record)
        await service.webLaunchPreparationTask!.value
        check(service.downloadError == nil && service.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty,
            "changed declaration does not reject a selected readable entry or retain a source token")
        print("web-preparation-intent-pass")
    }
}
'''


class WebPreparationIntentTests(unittest.TestCase):
    def test_actual_property_merge_and_input_fallback(self):
        engine = (ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Engine/WallpaperEngine+WebWallpaper.swift').read_text()
        methods = '\n'.join(method(engine, name).replace('private func ', 'func ', 1) for name in (
            'private func mergedWebPropertiesJSON(', 'private func jsonObjectDictionary('))
        checks = r'''
@main enum MergeHarness {
    static func main() throws {
        let engine = WallpaperEngine()
        let base = #"{"speed":{"type":"slider","value":1},"extra":{"value":"keep"}}"#
        let delta = #"{"speed":{"type":"slider","value":2,"options":[]}}"#
        func merged(_ base: String?, _ delta: String?) -> String {
            engine.mergedWebPropertiesJSON(baseJSON: base, deltaJSON: delta)
        }
        func object(_ json: String) throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
        }
        let result = try object(merged(base, delta))
        let expected = try object(#"{"speed":{"type":"slider","value":2,"options":[]},"extra":{"value":"keep"}}"#)
        precondition(result == expected, "merge replaces the complete changed property and retains unrelated values")
        for rejected in [nil, "broken", "[]", "42", "null", #"{"value":NaN}"#, #"{"value":Infinity}"#] as [String?] {
            precondition(merged(base, rejected) == base, "invalid/scalar delta returns the original base bytes")
            precondition(merged(nil, rejected) == "{}", "invalid/scalar delta without base keeps empty fallback")
        }
        for invalidBase in [nil, "broken", "[]", "42", "null"] as [String?] {
            let fromDelta = try object(merged(invalidBase, delta))
            let expectedDelta = try object(delta)
            precondition(fromDelta == expectedDelta, "invalid/scalar base still accepts a valid complete delta")
        }
        let overflowing = #"{"unknown":-1e309}"#
        precondition(merged(base, overflowing) == base, "decoded nonfinite delta preserves original fallback")
        precondition(merged(nil, overflowing) == overflowing, "nonfinite data keeps existing fallback bytes")
        precondition(merged(overflowing, delta) == overflowing, "nonfinite unknown base cannot crash re-encoding")
        let cleared = try object(merged(base, #"{"speed":null}"#))
        let expectedClear = try object(#"{"speed":null,"extra":{"value":"keep"}}"#)
        precondition(cleared == expectedClear, "parsed null leaf remains valid data")
        let unchanged = try object(merged(base, "{}"))
        let expectedBase = try object(base)
        precondition(unchanged == expectedBase, "empty delta retains the complete base projection")
        let projection = try JSONSerialization.data(withJSONObject: ["merged": result, "cleared": cleared], options: [.sortedKeys])
        print("web-json-merge-projection:" + String(decoding: projection, as: UTF8.self))
        print("web-property-merge-pass")
    }
}
'''
        run_harness(self, 'import Foundation\nfinal class WallpaperEngine {\n' + methods + '\n}\n' + checks,
                    'web-property-merge-pass', with_library=False)

    def test_real_selection_task_and_callback_generation(self):
        source = harness_source().removesuffix(CHECKS)
        source = source.replace('    var webEntryURL: URL?', '    var title: String { id }\n    var webEntryURL: URL?', 1)
        fields = r'''
    var webLaunchIntentGeneration: UInt64 = 0
    var webLaunchPreparationTask: Task<Void, Never>?
    var cancelWebProcessPreparation: (() -> Void)?
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareWebPlaybackProcess: ((WallpaperPlaybackSequence.Pending) -> (requestID: UUID, cancel: () -> Void, isCurrent: () -> Bool, intentEpoch: UInt64)?)?
    var prepareVideoPlaybackIntent: ((WallpaperReference, WallpaperPlaybackSequence.Pending?) -> ImportedVideoPlaybackAdmission?)?
    var statusMessage = ""
    var downloadError: String?
    func markLaunchPending(recordID: String) {}
    func clearLaunchPending(matching id: String) {}
    func scheduleLaunchPendingFallbackClear(recordID: String) {}
    func requestSceneRender(_ record: SteamWorkshopDownloadRecord, libraryPending: WallpaperPlaybackSequence.Pending?) -> Bool { false }
    func requestMissingDependencyDownload(for record: SteamWorkshopDownloadRecord) {}
'''
        source = source.replace('    var removingDownloadIDs = Set<String>()', fields + '\n    var removingDownloadIDs = Set<String>()', 1)
        core = (CORE / 'SteamWorkshopService.swift').read_text()
        playback = (WEB / 'SteamWorkshopService+WebPlayback.swift').read_text()
        risk = (WEB / 'SteamWorkshopWebResolvedRuntimeRiskFlags.swift').read_text()
        source += '\nextension SteamWorkshopService {\n' + '@discardableResult\n' + method(core, 'func advanceWebLaunchIntentGeneration(') + '\n' + method(playback, 'func setAsWallpaper(') + '\n' + method(risk, 'func recommendedWebRuntimeProfile(for descriptor:') + '\n}\n'
        playback_sources = tuple(ROOT / path for path in (
            'MyWallpaperX/Models/WallpaperReference.swift',
            'MyWallpaperX/Models/WallpaperContent.swift',
            'MyWallpaperX/Models/WallpaperLibraryPage.swift',
            'MyWallpaperX/Core/PlaybackControl/WallpaperRuntimeSwitch.swift',
            'MyWallpaperX/Core/PlaybackControl/PlaybackSwitchTransaction.swift',
            'MyWallpaperX/Core/PlaybackControl/WallpaperPlaybackSequence.swift',
            'MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift',
            'MyWallpaperX/Core/PlaybackControl/ImportedVideoPlaybackAdmission.swift',
        ))
        run_harness(self, source + ENTRY_SUPPORT, 'web-preparation-intent-pass', extra_sources=playback_sources)


if __name__ == '__main__': unittest.main()
