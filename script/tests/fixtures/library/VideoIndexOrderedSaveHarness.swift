import AppKit
import Combine
import CryptoKit
import Foundation
import SQLite3

// This storage gate does not accept a playback Pending. Actual sequence/ticket
// behavior is covered by its focused gate; only the typed boundary is needed.
nonisolated enum WallpaperPlaybackSequence {
    struct Pending: Equatable, Sendable { let ticket: PlaybackSwitchTicket }
}

/// Only unrelated settings/playback leaves are replaced.
/// Save/load/flush/revocation bodies and the SQLite store come from production.
@MainActor final class WallpaperManager {
    let videoLibrary: VideoLibraryIndex
    let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_DOMAIN"]!)!
    var wallpapers: [VideoWallpaper] { videoLibrary.wallpapers }
    init() {
        videoLibrary = VideoLibraryIndex(defaults: defaults)
        videoLibrary.didLoad = { [weak self] paths in self?.reconcileInitialVideoSelection(removed: paths) }
        videoLibrary.unreadableRecovery = { [weak self] in self?.unreadableRecoveryCount += 1 }
    }
    enum RuntimeSwitchSelection { case video(VideoWallpaper); case other }
    var switchSelections: [UUID: RuntimeSwitchSelection] = [:]
    var currentWallpaper: VideoWallpaper?
    var pendingWallpaper: VideoWallpaper?
    let recentWallpapersKey = "RecentWallpapers"
    var unreadableRecoveryCount = 0
    var scheduledImportURLs: [URL] = []
    var autoplayRequests = 0
    var libraryBackingPublished: ((WallpaperContentBackingPublication) -> Void)?
    let wallpapersKey = "Wallpapers"
    var settingsAutoSaveWorkItem: DispatchWorkItem?
#if VIDEO_INDEX_ASSET_PUBLICATION
    var cancellables = Set<AnyCancellable>()
    var auditPublications = 0
    var auditCurrentPublications = 0
    func observeAssetPublication() {
        videoLibrary.$wallpapers.dropFirst().sink { [weak self] _ in self?.auditPublications += 1 }.store(in: &cancellables)
        $currentWallpaper.dropFirst().sink { [weak self] _ in self?.auditCurrentPublications += 1 }.store(in: &cancellables)
    }
#endif
    // PRODUCTION_METHODS

    func normalizedPath(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
    func startInitialLoad() { videoLibrary.loadWallpapers() }
    func pathExists(_ path: String) -> Bool { true }
    func refreshAutoSwitchTimerIfNeeded() {}
    func scheduleImportedAssetsProcessing(_ urls: [URL]) { scheduledImportURLs.append(contentsOf: urls) }
    func setAsWallpaper(_ value: VideoWallpaper, userInitiated: Bool = true, admission: ImportedVideoPlaybackAdmission? = nil) { autoplayRequests += 1 }
    func acceptsImportedVideoPlayback(_ admission: ImportedVideoPlaybackAdmission) -> Bool { false }
    func failImportedVideoPlayback(_ admission: ImportedVideoPlaybackAdmission, reason: String) {}
    func applyExistingImportForAudit(path: String, source: WallpaperProvider, preparedBranch: Bool) {
        let entry = PreparedImportEntry(sourceURL: URL(fileURLWithPath: path), title: "filename",
                                       normalizedPath: path, cachedThumbnailPath: nil, cachedStaticFramePath: nil)
        let result = ImportPreparationResult(requestedCount: 1, orderedPaths: [path],
                                             preparedImports: preparedBranch ? [entry] : [],
                                             existingPathsToLink: preparedBranch ? [] : [path], failures: [:])
        let command: VideoImport
        if source == .videoLibrary {
            command = .library([entry.sourceURL])
        } else {
            let pending = WallpaperPlaybackSequence.Pending(ticket: .init(epoch: 1, id: UUID(), runtime: .video))
            let admission = ImportedVideoPlaybackAdmission(autoplayToken: ImportedVideoAutoplayGate.shared.claim(),
                reference: .init(provider: source, sourceID: "1"), libraryPending: pending)
            command = .playback(.init(localURL: entry.sourceURL, admission: admission), source: source)
        }
        applyPreparedImportResult(result, command: command, indexEpoch: videoLibrary.wallpaperIndexSaveEpoch)
    }
    private var previewRoot: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!, isDirectory: true)
    }
    var thumbnailCacheDirectory: URL { previewRoot.appendingPathComponent("thumbnails", isDirectory: true) }
    var staticFrameCacheDirectory: URL { previewRoot.appendingPathComponent("frames", isDirectory: true) }
    func saveSettings() {}
    func resetIndexForAudit() { videoLibrary.reset() }
    var idle: Bool { videoLibrary.wallpaperIndexSaveInFlight == nil && videoLibrary.pendingWallpaperIndexSave == nil }
    var fallback: [VideoWallpaper]? { defaults.data(forKey: wallpapersKey).flatMap { try? JSONDecoder().decode([VideoWallpaper].self, from: $0) } }

}

@main enum VideoIndexOrderedSaveChecks {
    static func record(_ id: String, path: String? = nil) -> VideoWallpaper {
        VideoWallpaper(id: id, title: id, path: path ?? "/fixture/\(id).mp4", lastUsed: .distantPast, fileSize: 1)
    }
    @MainActor static func wait(_ reason: String, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            precondition(Date() < deadline, reason)
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }
    @MainActor static func checkOpenRetry(index: VideoLibraryIndex, store: WallpaperIndexStore, journal: String,
                                          checks: inout [String: Bool]) throws {
        let root = ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!
        var blocker: OpaquePointer?
        precondition(sqlite3_open(URL(fileURLWithPath: root).appendingPathComponent("index.sqlite3").path, &blocker) == SQLITE_OK)
        defer { sqlite3_close(blocker) }
        func sql(_ command: String) { precondition(sqlite3_exec(blocker, command, nil, nil, nil) == SQLITE_OK, command) }
        sql("PRAGMA journal_mode=\(journal)")
        sql("CREATE TABLE preserved(value TEXT)")
        sql("INSERT INTO preserved VALUES ('untouched')")
        sql("BEGIN IMMEDIATE")
        index.loadWallpapers()
        wait("first open did not return an error") { !index.initialIndexLoadInFlight }
        let row = record("queued-after-open-failure", path: root + "/queued.mp4")
        index.append([row]); index.saveWallpapers()
        wait("second open did not return an error") { !index.initialIndexLoadInFlight }
        checks["failedOpenDoesNotPublishAnEmptySuccessfulBaseline"] = !index.didFinishInitialIndexLoad
            && index.wallpapers == [row] && index.defaults.data(forKey: index.initialIndexChangesKey) != nil
            && store.savedIDsForAudit().isEmpty
        sql("ROLLBACK")
        index.saveWallpapers()
        wait("releasing the writer did not allow the same owner to initialize and persist")
            { index.didFinishInitialIndexLoad && index.wallpaperIndexSaveInFlight == nil && index.pendingWallpaperIndexSave == nil }
        let durable = try store.loadInitialIndex()
        checks["releasedWriterLetsSameStoreCommitStartupChangesOnce"] = durable.initialized && durable.wallpapers == [row]
            && index.defaults.data(forKey: index.initialIndexChangesKey) == nil && store.savedIDsForAudit() == [[row.id]]
        var preserved: OpaquePointer?
        precondition(sqlite3_prepare_v2(blocker, "SELECT value FROM preserved", -1, &preserved, nil) == SQLITE_OK)
        defer { sqlite3_finalize(preserved) }
        checks["reopeningLeavesExistingUnrelatedBytesUntouched"] = sqlite3_step(preserved) == SQLITE_ROW
            && sqlite3_column_text(preserved, 0).map { String(cString: $0) } == "untouched"
            && sqlite3_step(preserved) == SQLITE_DONE
    }
    @MainActor static func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
    @MainActor static func main() throws {
        let mode = CommandLine.arguments[1]
        let store = WallpaperIndexStore.shared
        let manager = WallpaperManager()
        defer {
            if ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_CLEANUP"] == "1" {
                manager.defaults.removePersistentDomain(forName: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_DOMAIN"]!)
            }
        }
#if VIDEO_INDEX_ASSET_PUBLICATION
        if mode == "exit-index" {
            try exitIndex(manager, store: store)
            return
        }
        if mode == "asset-publication" {
            try assetPublication(manager, store: store)
            return
        }
#endif
        let a = record("A"), b = record("B"), c = record("C")
        var checks: [String: Bool] = [:]
        // Source persistence must not resurrect retired relationship/view
        // writers. Settings/runtime save methods above remain controlled
        // unrelated leaves; this does not forbid their legitimate App owners.
        let retiredKeys = ["WallpaperTags", "RecentWallpapers", "PerSelectionSortStates", "gridZoomOffset",
                           "SILTags", "SILSortState", "SILGridZoomOffset"]
        let frozenKeys = ["WallpaperSettings", "PerSelectionSortStates", "SILSortState", "gridZoomOffset", "SILGridZoomOffset",
                          "CurrentWallpaper", "PlaybackState", "ActiveWallpaperRuntime", "LastWorkshopPlaybackRecordID"]
        let sentinelKeys = Set(retiredKeys + frozenKeys)
        for key in sentinelKeys { manager.defaults.set(Data(("raw sentinel " + key).utf8), forKey: key) }
        var sentinelValues = Dictionary(uniqueKeysWithValues: sentinelKeys.map { ($0, manager.defaults.data(forKey: $0)!) })
        if !mode.hasPrefix("startup") && !mode.hasSuffix("-read") && !["bad-fallback", "offline", "reconnected"].contains(mode) {
            manager.videoLibrary.didFinishInitialIndexLoad = true
        }
        switch mode {
        case let mode where mode.hasPrefix("explicit-"):
            try explicitSaveFailure(mode, manager: manager, store: store, a: a, b: b, c: c, checks: &checks)

        case "first-indexed":
            let date = Date(timeIntervalSince1970: 1_700_000_000.375)
            var dated = record("dated"); dated.firstIndexedAt = date
            let oldJSON = try JSONEncoder().encode(a)
            checks["legacyCodableWithoutAdmissionTimeStaysUnknown"] = try JSONDecoder().decode(VideoWallpaper.self, from: oldJSON).firstIndexedAt == nil
                && (JSONSerialization.jsonObject(with: oldJSON) as! [String: Any])["firstIndexedAt"] == nil
            try store.saveWallpapers([a, dated])
            checks["originalSQLitePersistsKnownAdmissionAndNullIndependentlyOfLastUsed"] = try store.loadWallpapers() == [a, dated]
                && dated.lastUsed != date
            let before = Date()
            manager.videoLibrary.wallpapers = []
            manager.applyExistingImportForAudit(path: "/fixture/new-admission.mp4", source: .videoLibrary, preparedBranch: true)
            let imported = manager.videoLibrary.wallpapers[0], after = Date()
            checks["realPreparedImportRecordsItsAdmissionClock"] = imported.firstIndexedAt.map { $0 >= before && $0 <= after } == true
            manager.applyExistingImportForAudit(path: imported.path, source: .videoLibrary, preparedBranch: true)
            checks["duplicatePreparedImportPreservesOriginalAdmission"] = manager.videoLibrary.wallpapers.count == 1
                && manager.videoLibrary.wallpapers[0].firstIndexedAt == imported.firstIndexedAt
            manager.videoLibrary.wallpapers = [dated, a]
            manager.videoLibrary.updateAssetPaths(for: dated.path, thumbnailPath: "a.jpg", staticFramePath: nil)
            manager.videoLibrary.updateAssetPaths(for: a.path, thumbnailPath: "b.jpg", staticFramePath: nil)
            checks["derivedUpdatesKeepKnownAndUnknownAdmission"] = manager.videoLibrary.wallpapers.map(\.firstIndexedAt) == [date, nil]
            var early = record("provisional", path: a.path); early.firstIndexedAt = date
            var journal = WallpaperIndexStartupChanges(); journal.record(path: a.path, old: nil, new: early)
            journal = try JSONDecoder().decode(WallpaperIndexStartupChanges.self, from: JSONEncoder().encode(journal))
            checks["unseenLegacyBaselineCannotBeDatedByProvisionalDuplicate"] = journal.merged(with: [a], normalize: manager.normalizedPath).first?.firstIndexedAt == nil
                && journal.merged(with: [a], normalize: manager.normalizedPath).first?.id == a.id
            checks["journalKeepsAdmissionForTrulyNewPath"] = journal.merged(with: [], normalize: manager.normalizedPath).first?.firstIndexedAt == date
            var knownBaseline = a; knownBaseline.firstIndexedAt = Date(timeIntervalSince1970: 40)
            checks["persistedJournalCannotReplaceKnownBaselineAdmission"] = journal.merged(with: [knownBaseline], normalize: manager.normalizedPath).first?.firstIndexedAt == knownBaseline.firstIndexedAt
            var explicit = a; explicit.firstIndexedAt = date
            var patch = WallpaperIndexStartupChanges(); patch.record(path: a.path, old: a, new: explicit)
            checks["explicitUnknownMetadataPatchKeepsJournalAdmission"] = patch.merged(with: [a], normalize: manager.normalizedPath).first?.firstIndexedAt == date
            // Exercise the original queued initial-load merge, not only the pure journal.
            try store.saveWallpapers([a])
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            store.holdQueueForAudit(entered: entered, release: release)
            precondition(entered.wait(timeout: .now() + 3) == .success)
            let loading = WallpaperManager(); loading.startInitialLoad()
            loading.applyExistingImportForAudit(path: a.path, source: .videoLibrary, preparedBranch: true)
            checks["provisionalImportBeforeSQLiteHasItsOwnUncommittedClock"] = loading.videoLibrary.wallpapers.first?.firstIndexedAt != nil
            release.signal()
            wait("admission merge did not finish") { loading.videoLibrary.didFinishInitialIndexLoad && loading.idle }
            checks["realInitialLoadPreservesUnseenLegacyUnknownAndIdentity"] = try loading.videoLibrary.wallpapers.first?.id == a.id
                && loading.videoLibrary.wallpapers.first?.firstIndexedAt == nil && store.loadWallpapers().first?.firstIndexedAt == nil
        case "tag-json-write", "tag-json-read":
            var middle = b, last = c
            middle.tags = ["first", "second"]
            last.tags = ["a\0b", "é", "e\u{301}", "重复", "重复", "a/b"]
            if mode == "tag-json-write" {
                try store.saveWallpapers([a, middle, last])
            } else {
                // The harness corrupts only the middle row between processes.
                middle.tags = []
            }
            let loaded = try store.loadWallpapers()
            checks["tagCodecKeepsRowOrderAndIsolatesMalformedJSON"] = loaded == [a, middle, last]
            checks["followingTagsKeepExactUnicodeBytesAndDuplicates"] =
                loaded.last?.tags.map { Array($0.utf8) } == last.tags.map { Array($0.utf8) }
        case "wide-duration-write", "wide-duration-read":
            let values: [Int?] = [nil, Int(Int32.min) - 1, Int(Int32.max), Int(Int32.max) + 1, Int.min, Int.max]
            let expected = values.enumerated().map { index, duration in
                var row = record("duration-\(index)")
                row.duration = duration
                row.tags = ["ordinary", "é", "e\u{301}"]
                return row
            }
            if mode == "wide-duration-write" { try store.saveWallpapers(expected) }
            let actual = try store.loadWallpapers()
            checks["durableSQLitePreservesFullWidthDurationAndOtherValues"] = actual == expected
            checks["durableSQLiteRetainsRowOrderAndDistinctUnicodeTagSpellings"] =
                actual.map(\.id) == expected.map(\.id) && actual.last?.tags.map { Array($0.utf8) } == expected.last?.tags.map { Array($0.utf8) }
        case "first-indexed-sql-write":
            var dated = b; dated.firstIndexedAt = Date(timeIntervalSinceReferenceDate: 800_000_000.0000001)
            try store.saveWallpapers([a, dated])
            checks["durableSQLiteContainsMixedKnownAndUnknownAdmission"] = try store.loadWallpapers() == [a, dated]
        case "first-indexed-sql-read":
            var dated = b; dated.firstIndexedAt = Date(timeIntervalSinceReferenceDate: 800_000_000.0000001)
            checks["processRestartRetainsSQLiteAdmissionWithOddReferenceDateULP"] = try store.loadWallpapers() == [a, dated]
        case "first-indexed-fallback-write":
            try store.saveWallpapers([a]); try store.setReadOnlyForAudit(true)
            var dated = record("dated"); dated.firstIndexedAt = Date(timeIntervalSince1970: 1_700_000_000.375)
            manager.videoLibrary.wallpapers = [dated]; manager.videoLibrary.saveWallpapers(); manager.flushPersistentState()
            checks["failedSaveFallbackRetainsAdmissionTimestamp"] = manager.fallback == [dated]
            manager.defaults.synchronize()
        case "first-indexed-fallback-read":
            let expected = Date(timeIntervalSince1970: 1_700_000_000.375)
            checks["processRestartDecodesAdmissionFromCompleteFallback"] = manager.fallback?.first?.firstIndexedAt == expected
            manager.startInitialLoad()
            wait("admission fallback did not commit") { manager.idle && manager.fallback == nil }
            checks["completeFallbackAdmissionSurvivesSQLitePublication"] = try store.loadWallpapers().first?.firstIndexedAt == expected
                && manager.videoLibrary.wallpapers.first?.firstIndexedAt == expected
        case "startup":
            try store.saveWallpapers([a])
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            store.holdQueueForAudit(entered: entered, release: release)
            precondition(entered.wait(timeout: .now() + 3) == .success)
            manager.startInitialLoad()
            manager.videoLibrary.wallpapers.append(b)
            manager.videoLibrary.saveWallpapers()
            checks["unsettledSaveReturnsWithoutWaitingForSQLite"] = !manager.videoLibrary.didFinishInitialIndexLoad
                && manager.fallback == nil && manager.defaults.data(forKey: manager.videoLibrary.initialIndexChangesKey) != nil
            var mainRan = false
            DispatchQueue.main.async { mainRan = true }
            wait("main not responsive while initial read held") { mainRan }
            release.signal()
            wait("initial merge did not finish") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            checks["unseenOldLibraryAndNewImportBothSurvive"] = try store.loadWallpapers() == [a, b]
            checks["startupDeltaClearsOnlyAfterCompleteSave"] = manager.defaults.data(forKey: manager.videoLibrary.initialIndexChangesKey) == nil

        case "bounded":
            try store.saveWallpapers([a])
            let duplicate = record("duplicate", path: a.path)
            do { try store.saveWallpapers([a, duplicate]); checks["constraintFailureIsRejected"] = false }
            catch { checks["constraintFailureIsRejected"] = true }
            checks["failedReplacementRollsBackDeleteAndPartialInsert"] = try store.loadWallpapers() == [a]
            store.clearAudit()
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            store.holdQueueForAudit(entered: entered, release: release)
            precondition(entered.wait(timeout: .now() + 3) == .success)
            manager.videoLibrary.wallpapers = [a]
            manager.videoLibrary.saveWallpapers()
            manager.videoLibrary.wallpapers[0].tags.append("changed after submission")
            for index in 0..<20 {
                manager.videoLibrary.wallpapers = [record("pending-\(index)")]
                manager.videoLibrary.saveWallpapers()
            }
            checks["oneInFlightAndOnlyNewestPendingSnapshot"] = manager.videoLibrary.wallpaperIndexSaveInFlight?.wallpapers == [a]
                && manager.videoLibrary.pendingWallpaperIndexSave?.wallpapers.map(\.id) == ["pending-19"]
            var mainRan = false
            DispatchQueue.main.async { mainRan = true }
            wait("main queue blocked behind ordinary save") { mainRan }
            checks["ordinarySaveReturnsWhileStoreQueueIsBlocked"] = mainRan && !manager.idle
            release.signal()
            wait("bounded saves did not finish") { manager.idle }
            checks["middleVersionsNeverReachSQLite"] = store.savedIDsForAudit() == [["A"], ["pending-19"]]
            checks["latestSnapshotIsDurable"] = try store.loadWallpapers().map(\.id) == ["pending-19"]
            manager.videoLibrary.wallpapers = [b]
            manager.videoLibrary.saveWallpapers()
            manager.videoLibrary.wallpapers = [c]
            manager.flushPersistentState()
            checks["exitFlushCommitsLatestWithoutMainCallback"] = try store.loadWallpapers() == [c]
                && manager.idle && manager.fallback == nil
            pump()
            checks["oldCompletionAfterExitFlushCannotReplaceLatest"] = try store.loadWallpapers() == [c]
                && manager.fallback == nil

        case "callbacks":
            manager.videoLibrary.wallpapers = [a]
            manager.videoLibrary.saveWallpapers()
            _ = try store.loadWallpapers() // complete IO, leave the main callback queued
            try store.setReadOnlyForAudit(true)
            manager.videoLibrary.wallpapers = [b]
            manager.flushPersistentState()
            checks["failedSynchronousFlushPersistsLatestFallback"] = manager.fallback == [b]
            pump()
            checks["oldSuccessDoesNotClearNewFailureFallback"] = manager.fallback == [b]
            try store.setReadOnlyForAudit(false)
            manager.videoLibrary.wallpapers = [a, record("duplicate", path: a.path)]
            manager.videoLibrary.saveWallpapers()
            _ = try store.loadWallpapers()
            manager.videoLibrary.wallpapers = [c]
            manager.flushPersistentState()
            pump()
            let afterNewSuccess = try store.loadWallpapers()
            checks["oldFailureDoesNotReviveFallbackAfterNewSuccess"] = manager.fallback == nil
                && afterNewSuccess == [c]

            store.clearAudit()
            manager.videoLibrary.wallpapers = [a]
            manager.videoLibrary.saveWallpapers()
            manager.videoLibrary.wallpapers = [b]
            manager.videoLibrary.saveWallpapers()
            manager.resetIndexForAudit()
            manager.videoLibrary.wallpapers = [c]
            manager.videoLibrary.saveWallpapers()
            wait("reset saves did not finish") { manager.idle }
            let afterResetSave = try store.loadWallpapers()
            checks["resetDropsPendingOldEpochAndKeepsOrderedNewSave"] = store.savedIDsForAudit() == [["A"], ["C"]]
                && afterResetSave == [c] && manager.fallback == nil
            manager.startInitialLoad()
            _ = try store.loadWallpapers()
            manager.resetIndexForAudit()
            manager.videoLibrary.wallpapers = [b]
            manager.videoLibrary.saveWallpapers()
            wait("reset during load did not finish") { manager.idle }
            pump()
            let afterResetDuringLoad = try store.loadWallpapers()
            checks["oldLoadCannotResurrectResetLibrary"] = manager.videoLibrary.wallpapers == [b]
                && afterResetDuringLoad == [b]

        case "fallback-write", "empty-write":
            try store.saveWallpapers([a])
            try store.setReadOnlyForAudit(true)
            manager.videoLibrary.wallpapers = mode == "empty-write" ? [] : [b]
            manager.videoLibrary.saveWallpapers()
            wait("read-only save did not complete") { manager.idle }
            checks["readOnlyOrdinarySaveKeepsLatestFallback"] = manager.fallback == manager.videoLibrary.wallpapers
            manager.flushPersistentState()
            let afterFailedFlush = try store.loadWallpapers()
            checks["readOnlyExitFlushKeepsLatestFallback"] = manager.fallback == manager.videoLibrary.wallpapers
                && afterFailedFlush == [a]
            manager.defaults.synchronize() // test process handoff; not a product flush policy

        case "fallback-read", "empty-read":
            let expected = mode == "empty-read" ? [] : [b]
            checks["restartBeginsWithPreviousProcessFallback"] = manager.fallback == expected
            manager.startInitialLoad()
            checks["fallbackIncludingEmptyIsVisibleBeforeOldSQLiteReply"] = manager.videoLibrary.wallpapers == expected
            wait("fallback migration did not complete") { manager.idle && manager.fallback == nil }
            let migrated = try store.loadWallpapers()
            checks["restartDoesNotReplaceFallbackWithOldDatabase"] = manager.videoLibrary.wallpapers == expected
                && migrated == expected
            checks["onlySuccessfulMigrationClearsFallback"] = manager.fallback == nil

        case "bad-fallback":
            try store.saveWallpapers([a])
            manager.defaults.set(Data("not json".utf8), forKey: manager.wallpapersKey)
            manager.startInitialLoad()
            wait("valid database did not load") { manager.videoLibrary.wallpapers == [a] }
            let afterCorruptFallback = try store.loadWallpapers()
            checks["corruptFallbackIsNotAnEmptyLibrary"] = manager.videoLibrary.wallpapers == [a]
                && afterCorruptFallback == [a]
        case "startup-merge":
            var stored = a
            stored.isFavorite = true; stored.tags = ["old", "preserved"]
            stored.duration = 45; stored.thumbnailPath = "/existing/thumb"
            try store.saveWallpapers([stored, c])
            manager.startInitialLoad()
            _ = try store.loadWallpapers() // original successful read is queued on main
            var temporary = record("temporary", path: a.path)
            temporary.duration = 12
            manager.videoLibrary.wallpapers = [temporary]
            manager.currentWallpaper = temporary; manager.pendingWallpaper = temporary
            let ticket = UUID(); manager.switchSelections[ticket] = .video(temporary)
            wait("same-path merge did not finish") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            let samePath = manager.videoLibrary.wallpapers.first { $0.path == a.path }!
            checks["samePathImportPreservesStableIDTitleFavoriteTagsAndMetadata"] = samePath == stored
            if case .video(let selected) = manager.switchSelections[ticket] {
                checks["futureCommitUsesStableIdentity"] = selected.id == a.id
            }
            checks["allVisibleReferencesRebindWithoutPlayback"] = manager.currentWallpaper?.id == a.id
                && manager.pendingWallpaper?.id == a.id && manager.autoplayRequests == 0

            let subject = WallpaperManager()
            subject.startInitialLoad(); _ = try store.loadWallpapers()
            var imported = record("profile-id", path: a.path)
            imported = VideoWallpaper(id: imported.id, title: "user title", path: imported.path, tags: ["new"])
            subject.videoLibrary.wallpapers = [imported]
            // A persisted old explicit-edit journal still has a live decoder
            // and merger, although the former UI write producer is retired.
            subject.videoLibrary.initialIndexChanges.record(path: a.path, old: imported, new: imported,
                fields: [.favorite, .title], tags: ["new": true])
            subject.videoLibrary.wallpapers[0].isFavorite = true
            subject.videoLibrary.wallpapers[0].isFavorite = false // final equals provisional baseline; still an explicit edit
            wait("explicit preferences did not merge") { subject.videoLibrary.didFinishInitialIndexLoad && subject.idle }
            let edited = subject.videoLibrary.wallpapers.first { $0.path == a.path }!
            checks["explicitFalseTitleAndAddedTagsOverrideOnlyTheirFields"] = edited.id == a.id
                && !edited.isFavorite && edited.title == "user title"
                && edited.tags == ["old", "preserved", "new"] && edited.duration == 45

            let exiting = WallpaperManager()
            exiting.startInitialLoad(); _ = try store.loadWallpapers()
            exiting.videoLibrary.wallpapers.append(b)
            exiting.flushPersistentState() // the earlier main callback has not run
            checks["exitReadsAndMergesWithoutMainCallback"] = try store.loadWallpapers().map(\.id) == [a.id, c.id, b.id]
            pump()
            checks["lateReadCannotOverwriteExitMerge"] = exiting.videoLibrary.wallpapers.map(\.id) == [a.id, c.id, b.id]

            let external = record("external-playback")
            let outside = WallpaperManager()
            outside.currentWallpaper = external; outside.pendingWallpaper = external
            outside.startInitialLoad()
            wait("external snapshot merge did not finish") { outside.videoLibrary.didFinishInitialIndexLoad && outside.idle }
            checks["nonmemberCurrentAndPendingKeepPlaybackChoice"] = outside.currentWallpaper == external && outside.pendingWallpaper == external

            let deleted = WallpaperManager()
            deleted.startInitialLoad(); _ = try store.loadWallpapers()
            deleted.videoLibrary.wallpapers = [a]; deleted.currentWallpaper = a; deleted.pendingWallpaper = a
            deleted.videoLibrary.wallpapers.removeAll()
            wait("known removal did not settle") { deleted.videoLibrary.didFinishInitialIndexLoad && deleted.idle }
            checks["explicitTombstoneDoesNotRebindDeletedSnapshot"] = deleted.currentWallpaper == nil && deleted.pendingWallpaper == nil
                && !deleted.videoLibrary.wallpapers.contains { $0.path == a.path }

        case "startup-failure-write":
            try store.saveWallpapers([a, c])
            try store.denySelectForAudit(true)
            manager.videoLibrary.loadWallpapers()
            manager.videoLibrary.wallpapers = [a] // current snapshot recovery during synchronous bootstrap
            manager.videoLibrary.wallpapers.removeAll { $0.id == a.id }
            manager.videoLibrary.wallpapers.append(b)
            manager.videoLibrary.saveWallpapers()
            wait("failed initial read never returned") { !manager.videoLibrary.initialIndexLoadInFlight }
            manager.flushPersistentState()
            checks["unknownBaselineFailurePersistsDeltaNotFullFallback"] = !manager.videoLibrary.didFinishInitialIndexLoad
                && manager.fallback == nil && manager.defaults.data(forKey: manager.videoLibrary.initialIndexChangesKey) != nil
            try store.denySelectForAudit(false)
            checks["failedReadAndExitLeaveUnseenSQLiteUntouched"] = try store.loadWallpapers() == [a, c]
            manager.defaults.synchronize()

        case "startup-failure-read":
            manager.startInitialLoad()
            wait("restart did not replay pending delete/import") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            checks["restartReplaysTombstoneAndImportAgainstOldDB"] = try store.loadWallpapers() == [c, b]
            checks["restartClearsJournalOnlyAfterDurableMerge"] = manager.defaults.data(forKey: manager.videoLibrary.initialIndexChangesKey) == nil

        case "startup-open-retry-wal", "startup-open-retry-rollback":
            try checkOpenRetry(index: manager.videoLibrary, store: store,
                               journal: mode.hasSuffix("wal") ? "WAL" : "DELETE", checks: &checks)

        case "startup-retry":
            try store.saveWallpapers([a])
            try store.denySelectForAudit(true)
            manager.startInitialLoad(); manager.videoLibrary.wallpapers.append(b); manager.videoLibrary.saveWallpapers()
            wait("failed retry did not finish") { !manager.videoLibrary.initialIndexLoadInFlight }
            try store.denySelectForAudit(false)
            manager.videoLibrary.saveWallpapers()
            wait("later save did not retry") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            checks["existingSaveRetriesWithoutTimerOrLostActions"] = try store.loadWallpapers() == [a, b]

        case "startup-global":
            var old = a; old.tags = ["old", "z"]; old.thumbnailPath = "/old/thumb"
            var unseen = c; unseen.tags = ["old"]; unseen.staticFramePath = "/old/frame"; unseen.thumbnailPath = "/unseen/cover"
            try store.saveWallpapers([old, unseen])
            manager.startInitialLoad(); _ = try store.loadWallpapers()
            manager.videoLibrary.wallpapers = [old]
            let recentBytes = try JSONEncoder().encode([old, unseen])
            manager.defaults.set(recentBytes, forKey: manager.recentWallpapersKey)
            sentinelValues[manager.recentWallpapersKey] = recentBytes
            manager.videoLibrary.saveWallpapers()
            checks["unresolvedSourceSaveCannotPruneRetiredRecentBytes"] = manager.defaults.data(forKey: manager.recentWallpapersKey) == recentBytes
            manager.videoLibrary.withInitialIndexGlobalMutation(.renameTag("old", "new")) { manager.videoLibrary.wallpapers[0].tags = ["new", "z"] }
            manager.videoLibrary.wallpapers[0].tags.append("old")
            manager.videoLibrary.withInitialIndexGlobalMutation(.removeTag("z")) { manager.videoLibrary.wallpapers[0].tags.removeAll { $0 == "z" } }
            manager.videoLibrary.withInitialIndexGlobalMutation(.clearPreviews) { manager.videoLibrary.wallpapers[0].staticFramePath = nil }
            wait("ordered global merge did not finish") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            let merged = manager.videoLibrary.wallpapers
            checks["globalActionsReachUnseenRowsAndKeepLaterTagAddition"] = merged[0].tags == ["new", "old"]
                && merged[1].tags == ["new"] && merged.allSatisfy { $0.staticFramePath == nil }
            checks["startupClearKeepsTheTwoConfiguredThumbnails"] =
                merged.map(\.thumbnailPath) == ["/old/thumb", "/unseen/cover"]
            checks["retiredRecentBytesSurviveCompleteSourceMerge"] = manager.defaults.data(forKey: manager.recentWallpapersKey) == recentBytes
            let deleting = WallpaperManager()
            deleting.startInitialLoad(); _ = try store.loadWallpapers()
            deleting.videoLibrary.wallpapers = [old]
            deleting.videoLibrary.wallpapers.removeAll()
            deleting.videoLibrary.wallpapers.append(b)
            deleting.videoLibrary.wallpapers.removeAll()
            var readded = record("fresh-A", path: a.path); readded.tags = ["last addition"]
            deleting.videoLibrary.wallpapers.append(readded)
            wait("delete/readd did not settle") { deleting.videoLibrary.didFinishInitialIndexLoad && deleting.idle }
            checks["deleteThenReaddPreservesLatestActionAndUnseenRows"] = try store.loadWallpapers() == [merged[1], readded]

        case "startup-import-context":
            for preparedBranch in [false, true] {
                for source in [WallpaperProvider.videoLibrary, .pixabay, .steamWorkshop] {
                    var stored = a; stored.tags = ["kept"]
                    try store.saveWallpapers([stored])
                    let subject = WallpaperManager()
                    subject.videoLibrary.loadWallpapers()
                    var provisional = record("temporary", path: a.path)
                    provisional.isFavorite = true; provisional.tags = ["import-tag", "stale-snapshot-tag"]
                    subject.videoLibrary.wallpapers = [provisional] // restored current snapshot, before bootstrap finishes
                    _ = try store.loadWallpapers() // leave the complete SQLite baseline callback queued
                    var published: [WallpaperContentBackingPublication] = []
                    subject.libraryBackingPublished = { published.append($0) }
                    subject.applyExistingImportForAudit(path: a.path, source: source, preparedBranch: preparedBranch)
                    subject.videoLibrary.saveWallpapers()
                    wait("no-op import context did not settle") { subject.videoLibrary.didFinishInitialIndexLoad && subject.idle }
                    let merged = subject.videoLibrary.wallpapers[0]
                    let label = (preparedBranch ? "preparedExisting" : "existingLink") + "-" + source.rawValue
                    checks[label + "SourceImportPreservesStableLegacyValuesWithoutRelationshipWrite"] = merged.id == a.id
                        && merged.title == a.title && !merged.isFavorite && merged.tags == ["kept"]
                    checks[label + "NoDuplicateAssetsOrAutoplay"] = subject.videoLibrary.wallpapers.count == 1
                        && subject.scheduledImportURLs.isEmpty && subject.autoplayRequests == 0
                    checks[label + "OnlyDownloadsPublishBacking"] = source == .videoLibrary ? published.isEmpty
                        : published.count == 1 && published.first?.backingVideoID == provisional.id
                            && published.first?.publishedReference.provider == source
                }
            }

        case "startup-size":
            let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!).appendingPathComponent("metadata.bin")
            try Data(repeating: 7, count: 19).write(to: file)
            let sized = VideoWallpaper(id: "sized", title: "sized", path: file.path, duration: 12, resolution: "1x1")
            try store.saveWallpapers([sized])
            manager.startInitialLoad()
            wait("existing metadata record did not receive missing size") { manager.videoLibrary.didFinishInitialIndexLoad && manager.videoLibrary.wallpapers.first?.fileSize == 19 }
            checks["sizeOnlyMissingStillBackfillsWithoutFullMetadataScan"] = manager.videoLibrary.wallpapers.first?.duration == 12
                && manager.videoLibrary.wallpapers.first?.resolution == "1x1"

        case "offline", "reconnected":
            let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!).appendingPathComponent("removable.mp4")
            var original = record("stable", path: file.path)
            original.thumbnailPath = file.path + ".jpg"
            if mode == "offline" {
                try Data([1]).write(to: URL(fileURLWithPath: original.thumbnailPath!))
                try store.saveWallpapers([original])
            } else {
                try Data([2]).write(to: file)
            }
            store.clearAudit()
            manager.startInitialLoad()
            wait("index not loaded") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            manager.flushPersistentState()
            checks["sourcePresenceMatchesLaunch"] = FileManager.default.fileExists(atPath: file.path) == (mode == "reconnected")
            checks["offlineIndexKeepsIdentityAndPreviewAcrossLaunch"] = try store.loadWallpapers() == [original]
                && manager.wallpapers == [original] && FileManager.default.fileExists(atPath: original.thumbnailPath!)
            checks["unchangedIndexNeedsNoStartupOrExitTransaction"] = store.savedIDsForAudit().isEmpty

        case "startup-alias":
            let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!)
            let file = root.appendingPathComponent("target.mp4"), alias = root.appendingPathComponent("alias.mp4")
            try Data([1]).write(to: file)
            let first = record("first", path: file.path), second = record("second", path: alias.path)
            try store.saveWallpapers([first, second])
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
            var journal = WallpaperIndexStartupChanges(), changed = first
            changed.isFavorite.toggle()
            journal.record(path: manager.normalizedPath(first.path), old: first, new: changed)
            var resolved: [String] = []
            let recovered = journal.merged(with: [first, second]) { path in
                resolved.append(path)
                return manager.normalizedPath(path)
            }
            checks["startupJournalStopsAtFirstMatchingAlias"] = recovered == [changed, second] && resolved == [first.path]
            var batched = WallpaperIndexStartupChanges()
            let witness = record("later", path: root.appendingPathComponent("later.mp4").path)
            let added = record("added", path: root.appendingPathComponent("added.mp4").path)
            var refreshed = witness
            refreshed.staticFramePath = "new-frame.png"
            let loading = VideoLibraryIndex(defaults: manager.defaults)
            loading.recordInitialIndexChanges(from: [first, witness], to: [refreshed, added])
            batched = loading.initialIndexChanges
            let before = try JSONEncoder().encode(batched)
            batched.steps.append(.clearPreviews)
            loading.initialIndexChanges = batched
            loading.recordInitialIndexChanges(from: [refreshed, added], to: [refreshed, added])
            let encoded = try JSONEncoder().encode(loading.initialIndexChanges)
            let decoded = try JSONDecoder().decode(WallpaperIndexStartupChanges.self, from: encoded)
            if case .changes(let tail)? = try JSONDecoder().decode(WallpaperIndexStartupChanges.self, from: before).steps.last {
                checks["startupVisibleBulkPublicationKeepsRemovalAndEditOrder"] =
                    tail.order == [first, witness, added].map { manager.normalizedPath($0.path) }
            }
            checks["emptyPublicationDoesNotAddABatchAcrossGlobalStep"] =
                decoded.steps.count == 2 && decoded.removedPaths == [manager.normalizedPath(first.path)]
                && decoded.merged(with: [first, witness], normalize: manager.normalizedPath) == [witness, added]
            var global = WallpaperIndexStartupChanges()
            global.steps = [.clearPreviews]
            var preview = first
            preview.staticFramePath = "derived.png"
            let cleared = global.merged(with: [preview]) { path in resolved.append(path); return manager.normalizedPath(path) }
            checks["startupGlobalOnlyDoesNotResolvePaths"] = cleared == [first] && resolved == [first.path]
            var mixed = WallpaperIndexStartupChanges()
            var tagged = first; tagged.tags = ["erase", "keep"]; tagged.staticFramePath = "retire"
            var replacement = added; replacement.tags = ["rename", "erase"]; replacement.staticFramePath = "keep-after-clear"
            let aliasedDuplicate = record("second-copy", path: alias.path)
            let play = manager.normalizedPath(first.path)
            mixed.record(path: play, old: tagged, new: nil)
            mixed.steps.append(.clearPreviews)
            mixed.record(path: play, old: nil, new: replacement)
            mixed.steps += [.renameTag("rename", "renamed"), .removeTag("erase")]
            replacement.tags = ["renamed"]
            let after = mixed.merged(with: [tagged, aliasedDuplicate, witness], normalize: manager.normalizedPath)
            checks["mixedReplayDropsFirstAliasAndPreservesTailInsertWithLaterGlobalEdits"] = after == [aliasedDuplicate, witness, replacement]
                && mixed.removedPaths.isEmpty
            store.clearAudit()
            manager.startInitialLoad()
            manager.currentWallpaper = second
            wait("alias load") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            manager.flushPersistentState()
            checks["cleanLoadPreservesBothIDsAndSelectionAfterLinkRetarget"] = try manager.wallpapers == [first, second]
                && manager.currentWallpaper == second && store.loadWallpapers() == [first, second] && store.savedIDsForAudit().isEmpty
            try store.saveWallpapers([first, second])
            store.clearAudit()
            let importing = WallpaperManager()
            importing.startInitialLoad()
            importing.videoLibrary.append([b])
            wait("alias merge") { importing.videoLibrary.didFinishInitialIndexLoad && importing.idle }
            importing.flushPersistentState()
            checks["earlyImportRetainsIndependentIDsAndCommitsOnce"] = try store.loadWallpapers() == [first, second, b]
                && store.savedIDsForAudit().count == 1

        case "startup-corrupt":
            try store.saveWallpapers([a])
            let invalid = Data("{bad journal}".utf8)
            manager.defaults.set(invalid, forKey: manager.videoLibrary.initialIndexChangesKey)
            manager.startInitialLoad()
            wait("corrupt journal blocked valid database") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
            let afterCorruptJournal = try store.loadWallpapers()
            checks["corruptJournalPreservesRawBytesAndWarnsWithoutEmptyOverwrite"] = manager.unreadableRecoveryCount == 1
                && manager.defaults.data(forKey: manager.videoLibrary.unreadableInitialIndexChangesKey) == invalid
                && afterCorruptJournal == [a]

        case "read-interrupt":
            try store.saveWallpapers((0..<200).map { record("row-\($0)") })
            store.interruptReadForAudit(after: 150)
            do { _ = try store.loadWallpapers(); checks["midReadInterruptIsRejected"] = false }
            catch { checks["midReadInterruptIsRejected"] = true }
            let rows = store.readRowsForAudit()
            checks["interruptOccurredAfterSomeButNotAllRows"] = rows > 0 && rows < 200
            store.interruptReadForAudit(after: 0)
            checks["interruptedReadDoesNotMutateCompleteDatabase"] = try store.loadWallpapers().count == 200

        default: fatalError("unknown scenario")
        }
        checks["sourcePersistenceLeavesRetiredPreferencesAndFrozenAuxiliarySentinelsUntouched"] = sentinelValues.allSatisfy {
            manager.defaults.data(forKey: $0.key) == $0.value
        }
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
    }
}

#if VIDEO_INDEX_ASSET_PUBLICATION
extension VideoIndexOrderedSaveChecks {
    @MainActor static func exitIndex(_ manager: WallpaperManager, store: WallpaperIndexStore) throws {
        let rows = (0..<1_200).map { record("video-\($0)") }
        manager.videoLibrary.didFinishInitialIndexLoad = true
        manager.videoLibrary.initialIndexInternalPublication = true
        manager.videoLibrary.wallpapers = rows
        manager.videoLibrary.initialIndexInternalPublication = false
        try store.saveWallpapers(rows)
        manager.observeAssetPublication()
        var checks: [String: Bool] = [:], writes: [String: Int] = [:]
        store.clearAudit()
        manager.flushPersistentState()
        writes["clean"] = store.savedIDsForAudit().count
        checks["cleanExitPreservesAll1200Rows"] = try store.loadWallpapers() == rows

        manager.videoLibrary.wallpapers.reverse()
        manager.videoLibrary.wallpapers.removeLast()
        manager.videoLibrary.wallpapers[0].tags.append("Edited immediately before exit")
        let edited = manager.videoLibrary.wallpapers
        checks["realCombineMutationSchedulesDebouncedSave"] = manager.videoLibrary.wallpapersAutoSaveWorkItem != nil
        store.clearAudit()
        manager.flushPersistentState()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        writes["debounced"] = store.savedIDsForAudit().count
        checks["exitBeforeDebounceRetainsOrderDeletionAndEdit"] = try store.loadWallpapers() == edited

        manager.videoLibrary.wallpapers[0].thumbnailPath = "late-thumbnail.jpg"
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        wait("ordinary save did not settle") { manager.idle }
        store.clearAudit()
        manager.flushPersistentState()
        writes["afterOrdinarySave"] = store.savedIDsForAudit().count
        checks["settledSaveRetainsLatestThumbnail"] = try store.loadWallpapers() == manager.videoLibrary.wallpapers

        try store.setReadOnlyForAudit(true)
        manager.videoLibrary.wallpapers[0].tags.append("Retained failed save")
        manager.videoLibrary.saveWallpapers()
        wait("failed save did not settle") { manager.idle }
        checks["failedSaveRetainsFallback"] = manager.fallback == manager.videoLibrary.wallpapers
        try store.setReadOnlyForAudit(false)
        store.clearAudit()
        manager.flushPersistentState()
        writes["retryFailure"] = store.savedIDsForAudit().count
        checks["exitRetriesFallbackAndClearsOnlyAfterSuccess"] = try manager.fallback == nil
            && store.loadWallpapers() == manager.videoLibrary.wallpapers

        manager.resetIndexForAudit()
        store.clearAudit()
        manager.flushPersistentState()
        writes["reset"] = store.savedIDsForAudit().count
        checks["resetPersistsAnEmptyLibrary"] = try store.loadWallpapers().isEmpty
        let result: [String: Any] = ["checks": checks, "writes": writes]
        print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
    }

    @MainActor static func assetPublication(_ manager: WallpaperManager, store: WallpaperIndexStore) throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!)
        let source = root.appendingPathComponent("source.mp4"), alias = root.appendingPathComponent("source-alias.mp4")
        try Data("owned path fixture".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        var a = record("A", path: source.path), b = record("B", path: root.appendingPathComponent("other.mp4").path)
        a.thumbnailPath = "thumb-A"; a.staticFramePath = "frame-A"
        a.tags = ["retained"]; a.isFavorite = true; a.firstIndexedAt = Date(timeIntervalSinceReferenceDate: 123)
        b.tags = ["peer"]
        var functional: [String: Any] = [:], work: [String: Any] = [:]
        func seed(_ rows: [VideoWallpaper], current: VideoWallpaper?) throws {
            manager.cancellables.removeAll()
            manager.videoLibrary.wallpapersAutoSaveWorkItem?.cancel(); manager.videoLibrary.wallpapersAutoSaveWorkItem = nil
            manager.videoLibrary.didFinishInitialIndexLoad = true
            manager.videoLibrary.initialIndexChanges = WallpaperIndexStartupChanges()
            manager.videoLibrary.initialIndexLoadInFlight = false
            manager.videoLibrary.initialIndexInternalPublication = true
            manager.videoLibrary.wallpapers = rows; manager.currentWallpaper = current
            manager.videoLibrary.initialIndexInternalPublication = false
            try store.saveWallpapers(rows); store.clearAudit()
            manager.auditPublications = 0; manager.auditCurrentPublications = 0; manager.videoLibrary.auditScheduleEntries = 0
            manager.videoLibrary.auditInitialSizeCallbacks = 0
            manager.observeAssetPublication()
        }
        func settle() {
            // Exercise the original 250ms scheduling, not a manually invoked save.
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            wait("asset persistence drained") { manager.idle }
        }
        func json<Value: Encodable>(_ value: Value) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
        }
        func capture(_ phase: String, expectedRows: [VideoWallpaper], expectedCurrent: VideoWallpaper?,
                     expectedDatabase: [VideoWallpaper]? = nil, extra: [String: Bool] = [:],
                     extraWork: [String: Int] = [:]) throws {
            settle()
            let database = try store.loadWallpapers()
            var checks = extra
            checks["rows"] = manager.videoLibrary.wallpapers == expectedRows
            checks["current"] = manager.currentWallpaper == expectedCurrent
            checks["database"] = database == (expectedDatabase ?? expectedRows)
            checks["mainThread"] = Thread.isMainThread
            functional[phase] = ["rows": try json(manager.videoLibrary.wallpapers), "current": try json(manager.currentWallpaper),
                "database": try json(database), "checks": checks]
            var counts = extraWork
            counts["publications"] = manager.auditPublications
            counts["currentPublications"] = manager.auditCurrentPublications
            counts["scheduleEntries"] = manager.videoLibrary.auditScheduleEntries
            counts["saveEntries"] = store.savedIDsForAudit().count
            work[phase] = counts
        }
        try seed([a, b], current: a)
        manager.updateWallpaperAssetPaths(forPath: a.path, thumbnailPath: a.thumbnailPath, staticFramePath: a.staticFramePath)
        try capture("sameValue", expectedRows: [a, b], expectedCurrent: a)
        try seed([a, b], current: a)
        manager.updateWallpaperAssetPaths(forPath: a.path)
        try capture("nilInputs", expectedRows: [a, b], expectedCurrent: a)

        try seed([a, b], current: a)
        var changed = a; changed.thumbnailPath = "thumb-B"; changed.staticFramePath = "frame-B"
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: changed.staticFramePath)
        manager.updateWallpaperAssetPaths(forPath: a.path, thumbnailPath: changed.thumbnailPath)
        try capture("changedBatch", expectedRows: [changed, b], expectedCurrent: changed)

        try seed([a, b], current: a)
        var frameChanged = a; frameChanged.staticFramePath = "frame-B"
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: frameChanged.staticFramePath)
        let originalTimer = manager.videoLibrary.wallpapersAutoSaveWorkItem
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: frameChanged.staticFramePath)
        let retainedTimer = originalTimer != nil && originalTimer === manager.videoLibrary.wallpapersAutoSaveWorkItem
            && originalTimer?.isCancelled == false
        try capture("pendingThenNoop", expectedRows: [frameChanged, b], expectedCurrent: frameChanged,
            extraWork: ["retainedPendingTimer": retainedTimer ? 1 : 0])

        var unpreparedCurrent = a; unpreparedCurrent.thumbnailPath = nil; unpreparedCurrent.staticFramePath = nil
        try seed([a, b], current: unpreparedCurrent)
        manager.updateWallpaperAssetPaths(forPath: a.path, thumbnailPath: a.thumbnailPath, staticFramePath: a.staticFramePath)
        try capture("currentOnly", expectedRows: [a, b], expectedCurrent: a)
        try seed([b], current: unpreparedCurrent)
        manager.updateWallpaperAssetPaths(forPath: a.path, thumbnailPath: a.thumbnailPath, staticFramePath: a.staticFramePath)
        try capture("absentRowCurrent", expectedRows: [b], expectedCurrent: a)

        try seed([a, b], current: b)
        DispatchQueue.main.async { manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: "late-frame") }
        manager.videoLibrary.wallpapers.removeAll { $0.id == a.id }
        try capture("removedBeforeCallback", expectedRows: [b], expectedCurrent: b)

        var duplicate = record("alias-peer", path: alias.path); duplicate.staticFramePath = "peer-frame"
        var duplicateCurrent = duplicate; duplicateCurrent.staticFramePath = "alias-frame"
        var aliasChanged = a; aliasChanged.staticFramePath = "alias-frame"
        try seed([a, duplicate, b], current: duplicate)
        manager.updateWallpaperAssetPaths(forPath: alias.path, staticFramePath: "alias-frame")
        // Distinct stored spellings resolve to one source. The original
        // first-match lookup must update only the first indexed row.
        try capture("aliasFirstMatch", expectedRows: [aliasChanged, duplicate, b], expectedCurrent: duplicateCurrent)

        try seed([a, b], current: a)
        var empty = a; empty.staticFramePath = ""
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: "")
        try capture("emptyString", expectedRows: [empty, b], expectedCurrent: empty)

        try seed([a, b], current: a)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        store.holdQueueForAudit(entered: entered, release: release)
        precondition(entered.wait(timeout: .now() + 5) == .success)
        manager.videoLibrary.didFinishInitialIndexLoad = false
        manager.videoLibrary.retryInitialIndexLoadIfNeeded()
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: a.staticFramePath)
        let noFalseDelta = manager.videoLibrary.initialIndexChanges.isEmpty
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: frameChanged.staticFramePath)
        let trueDelta = !manager.videoLibrary.initialIndexChanges.isEmpty
        manager.updateWallpaperAssetPaths(forPath: a.path, staticFramePath: frameChanged.staticFramePath)
        release.signal()
        wait("real initial reply merged") { manager.videoLibrary.didFinishInitialIndexLoad && manager.idle }
        try capture("initialLoad", expectedRows: [frameChanged, b], expectedCurrent: frameChanged,
            extra: ["sameValueCreatesNoDelta": noFalseDelta, "changedValueCreatesDelta": trueDelta,
                "journalClearedAfterDurableSave": manager.defaults.data(forKey: manager.videoLibrary.initialIndexChangesKey) == nil])

        try Data(repeating: 3, count: 19).write(to: source)
        try Data(repeating: 5, count: 31).write(to: URL(fileURLWithPath: b.path))
        let thirdURL = root.appendingPathComponent("third.mp4")
        try Data(repeating: 7, count: 41).write(to: thirdURL)
        var missingA = a, missingB = b, missingC = record("C", path: thirdURL.path)
        missingA.fileSize = nil; missingA.duration = 12; missingA.resolution = "9x9"
        missingB.fileSize = nil; missingC.fileSize = nil
        var filledA = missingA, filledB = missingB
        filledA.fileSize = 19; filledB.fileSize = 31
        var absent = record("absent", path: root.appendingPathComponent("absent.mp4").path); absent.fileSize = nil
        let missing = [missingA, missingB, absent]
        try seed(missing, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: missing, initialized: true))
        // Main has not yielded, so these setup publications precede the real callback.
        try seed(missing, current: missingA)
        wait("initial size batch callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeBatch", expectedRows: [filledA, filledB, absent], expectedCurrent: missingA)

        let original = [missingA, missingB, missingC]
        try seed(original, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: original, initialized: true))
        let editedA = VideoWallpaper(id: missingA.id, title: "Changed while size worker ran", path: missingA.path,
            thumbnailPath: missingA.thumbnailPath, staticFramePath: missingA.staticFramePath,
            isFavorite: missingA.isFavorite, lastUsed: missingA.lastUsed, tags: ["new tag"],
            duration: missingA.duration, resolution: missingA.resolution, firstIndexedAt: missingA.firstIndexedAt)
        var movedB = record(missingB.id, path: root.appendingPathComponent("moved.mp4").path); movedB.fileSize = nil
        var replacement = record("replacement-C", path: missingC.path); replacement.fileSize = nil
        let added = record("added", path: root.appendingPathComponent("new.mp4").path)
        let currentRows = [replacement, movedB, editedA, added]
        try seed(currentRows, current: movedB)
        wait("initial size current-row callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        var editedFilledA = editedA; editedFilledA.fileSize = 19
        try capture("initialSizeCurrentRows", expectedRows: [replacement, movedB, editedFilledA, added], expectedCurrent: movedB)

        try seed(missing, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: missing, initialized: true))
        var metadataA = missingA, metadataB = missingB
        metadataA.fileSize = 77; metadataA.duration = 88; metadataA.resolution = "77x88"
        metadataB.fileSize = 99; metadataB.thumbnailPath = "metadata-thumb"
        let metadataRows = [metadataA, metadataB, absent]
        try seed(metadataRows, current: metadataA)
        wait("initial size earlier-metadata callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeMetadataWins", expectedRows: metadataRows, expectedCurrent: metadataA)

        try seed(missing, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: missing, initialized: true))
        try seed([added], current: added)
        wait("initial size removed-row callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeRemoved", expectedRows: [added], expectedCurrent: added)

        try seed(missing, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: missing, initialized: true))
        manager.resetIndexForAudit()
        try seed([added], current: added)
        wait("initial size revoked-epoch callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeRevoked", expectedRows: [added], expectedCurrent: added)
        let batch = try (0..<128).map { index -> VideoWallpaper in
            let file = root.appendingPathComponent("size-\(index).mp4")
            try Data(repeating: 9, count: index + 1).write(to: file)
            var row = record("size-\(index)", path: file.path); row.fileSize = nil
            return row
        }
        let filledBatch = batch.enumerated().map { index, row in
            var filled = row; filled.fileSize = Int64(index + 1); return filled
        }
        try seed(batch, current: batch[0])
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: batch, initialized: true))
        try seed(Array(batch.reversed()), current: batch[0])
        wait("reversed long size batch callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeReverseBatch", expectedRows: Array(filledBatch.reversed()), expectedCurrent: batch[0])

        let firstRows = [missingA] + batch
        try seed(firstRows, current: missingA)
        _ = manager.videoLibrary.settleInitialIndex(.init(wallpapers: [missingA], initialized: true))
        try seed(firstRows, current: missingA)
        wait("single first-row size callback") { manager.videoLibrary.auditInitialSizeCallbacks == 1 }
        try capture("initialSizeFirstRow", expectedRows: [filledA] + batch, expectedCurrent: missingA,
            extra: ["unrequestedTailStaysMissing": manager.videoLibrary.wallpapers.dropFirst().allSatisfy { $0.fileSize == nil }])

        let duplicateA = missingA
        var knownB = missingB; knownB.fileSize = 77
        var idFirst = record("shared-id", path: root.appendingPathComponent("pair-first.mp4").path)
        var idSecond = record("shared-id", path: root.appendingPathComponent("pair-second.mp4").path)
        let sharedPath = root.appendingPathComponent("shared-path.mp4").path
        var pathFirst = record("path-first", path: sharedPath), pathSecond = record("path-second", path: sharedPath)
        var unicodeFirst = record("caf\u{e9}", path: root.appendingPathComponent("caf\u{e9}.mp4").path)
        var unicodeSecond = record("cafe\u{301}", path: root.appendingPathComponent("cafe\u{301}.mp4").path)
        var wrongID = record("wrong-id", path: missingA.path)
        var wrongPath = record(missingA.id, path: root.appendingPathComponent("wrong-path.mp4").path)
        idFirst.fileSize = nil; idSecond.fileSize = nil; pathFirst.fileSize = nil; pathSecond.fileSize = nil
        unicodeFirst.fileSize = nil; unicodeSecond.fileSize = nil; wrongID.fileSize = nil; wrongPath.fileSize = nil
        let typedRows = [missingA, duplicateA, knownB, missingB, idFirst, idSecond,
            pathFirst, pathSecond, unicodeFirst, unicodeSecond, wrongID, wrongPath]
        var typedA = missingA, typedIDFirst = idFirst, typedIDSecond = idSecond
        var typedPathFirst = pathFirst, typedPathSecond = pathSecond, typedUnicode = unicodeFirst
        typedA.fileSize = 101; typedIDFirst.fileSize = 11; typedIDSecond.fileSize = 12
        typedPathFirst.fileSize = 13; typedPathSecond.fileSize = 14; typedUnicode.fileSize = 515
        let expectedTyped = [typedA, duplicateA, knownB, missingB, typedIDFirst, typedIDSecond,
            typedPathFirst, typedPathSecond, typedUnicode, unicodeSecond, wrongID, wrongPath]
        try seed([a, b], current: a)
        // This typed callback boundary deliberately contains rows SQLite's
        // id/path constraints reject. Keep its original legal database and
        // suppress persistence only during this synthetic publication.
        manager.cancellables.removeAll()
        manager.videoLibrary.initialIndexInternalPublication = true
        manager.videoLibrary.wallpapers = typedRows
        let receipts: [(VideoWallpaper, Int64)] = [(missingA, 101), (missingA, 202), (missingB, 303), (missingB, 404),
            (idSecond, 12), (idFirst, 11), (pathSecond, 14), (pathFirst, 13), (unicodeSecond, 515), (unicodeFirst, 616)]
        manager.videoLibrary.$wallpapers.dropFirst().sink { [weak manager] _ in manager?.auditPublications += 1 }.store(in: &manager.cancellables)
        manager.$currentWallpaper.dropFirst().sink { [weak manager] _ in manager?.auditCurrentPublications += 1 }.store(in: &manager.cancellables)
        manager.videoLibrary.applyInitialMetadata(receipts.map { (.init($0.0), .init(size: $0.1)) })
        manager.videoLibrary.initialIndexInternalPublication = false
        try capture("initialSizeTypedPairs", expectedRows: expectedTyped, expectedCurrent: a, expectedDatabase: [a, b],
            extra: ["unicodeStringsUseOriginalEquality": unicodeFirst.id == unicodeSecond.id && unicodeFirst.path == unicodeSecond.path])
        print(String(data: try JSONSerialization.data(withJSONObject: ["functional": functional, "work": work],
            options: [.sortedKeys]), encoding: .utf8)!)
    }
}
#endif
