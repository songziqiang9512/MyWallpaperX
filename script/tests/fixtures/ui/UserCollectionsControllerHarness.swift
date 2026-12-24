import Foundation
import Combine
import SQLite3

nonisolated final class HistoryFIFOProbe: @unchecked Sendable {
    static let shared = HistoryFIFOProbe()
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var sequence: UInt64?

    var isArmed: Bool { lock.withLock { sequence != nil } }
    func arm(_ sequence: UInt64) { lock.withLock { self.sequence = sequence } }
    func holdIfArmed(_ sequence: UInt64) {
        guard lock.withLock({
            guard self.sequence == sequence else { return false }
            self.sequence = nil
            return true
        }) else { return }
        precondition(release.wait(timeout: .now() + 8) == .success)
    }
}

@main struct UserCollectionsControllerHarness {
    static func sql(_ url: URL, _ statement: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    // Feed only synthetic success receipts. No source owner or file deletion is involved.
    @MainActor static func deletionReceipts(in url: URL) async throws -> [String: Bool] {
        let store = UserCollectionsStore(url: url)
        let controller = UserCollectionsController(store: store, snapshot: try await store.snapshot())
        let date = Date(timeIntervalSince1970: 3), later = date.addingTimeInterval(50)
        let refs = (0..<269).map { WallpaperReference(provider: .videoLibrary, sourceID: "opaque:\($0)") }
        let alias = WallpaperReference(provider: .videoLibrary, sourceID: "alias")
        let items = refs.map { WallpaperOrganizationItem(reference: $0, locator: .init(), isPublishedLocally: true, isAvailable: true) }
        let first = try await controller.createPlaylist(name: "First", members: items, at: date)
        let second = try await controller.createPlaylist(name: "Second", members: Array(items.reversed()), at: date)
        let other = try await controller.createPlaylist(name: "Other", members: [items[0]], at: date)
        try await controller.perform([.linkAlias(.init(alias: alias, canonical: refs[1], proof: .explicitUserRelocation), date)]
            + items.map { .setFavorite($0, true, date) })
        controller.recordSuccessfulUse(alias, locator: nil, sequence: 1, at: date)
        controller.recordSuccessfulUse(refs[0], locator: nil, sequence: 2, at: date)
        let flushError = await controller.flush()
        let before = controller.snapshot
        var publications: [UserCollectionsSnapshot] = []
        let observer = controller.$snapshot.dropFirst().sink { publications.append($0) }
        defer { observer.cancel() }
        var checks: [String: Bool] = [:]
        let deleted = [alias, alias] + Array(refs[2...257]) + [refs[2]]
        let receipt = UserCollectionsCommand.removeDeletedSources(deleted, later)
        let reader = UserCollectionsStore(url: url, allowCreate: false)
        do {
            try await controller.perform([receipt, .addMembers(UUID(), [items[0]], later)])
            checks["laterFailureRollsBackAllSourceReceiptGroups"] = false
        } catch UserCollectionsError.missingPlaylist {
            let persisted = try await reader.snapshot()
            checks["laterFailureRollsBackAllSourceReceiptGroups"] = persisted == before && publications.isEmpty && controller.snapshot == before
        }
        let after = try await controller.perform(receipt)
        let keep = [refs[0]] + Array(refs[258...])
        let forward = after.members.filter { $0.playlistID == first }, reverse = after.members.filter { $0.playlistID == second }
        checks["sharedReceiptsNormalizeOnlyAffectedLists"] = forward.map(\.reference) == keep
            && after.members.filter { $0.playlistID == other } == before.members.filter { $0.playlistID == other }
            && reverse.map(\.reference) == Array(keep.reversed()) && forward.map(\.position) == Array(keep.indices)
            && reverse.map(\.position) == Array(keep.indices) && after.members.allSatisfy { $0.addedAt == date }
            && after.playlists.allSatisfy { $0.modifiedAt == ($0.id == other ? date : later) }
        checks["receiptAliasesDeduplicateWithoutDeletingHintsOrOtherHistory"] = flushError == nil
            && before.recent.map(\.reference) == [refs[0], refs[1]] && after.locators == before.locators
            && after.aliases == before.aliases && after.recent.map(\.reference) == [refs[0]]
            && Set(after.favorites.map(\.reference)) == Set(keep)
            && Set(after.excludedLibraryReferences.map(\.reference)) == Set(refs[1...257])
        checks["groupedReceiptCommitsOneDurablePublication"] = try await reader.snapshot() == after
            && after.revision == before.revision + 1 && publications == [after]
        // Each favorite must be removed immediately after its own memberships, not after all keys.
        try sql(url, """
            CREATE TRIGGER check_order BEFORE DELETE ON favorites
            WHEN (SELECT COUNT(*) FROM favorites) != 1 + (SELECT COUNT(*) FROM members WHERE playlist_id='\(first.uuidString)')
            BEGIN SELECT RAISE(ABORT,'grouped behind trigger'); END
            """)
        let triggered = try await controller.perform(.removeDeletedSources(Array(keep.dropFirst()), later))
        checks["sourceReceiptsPreservePerKeyTriggerOrdering"] = triggered.favorites.map(\.reference) == [refs[0]]
            && triggered.members.count == 3 && publications == [after, triggered]
        return checks
    }

    @MainActor static func historyPartialWrite(in url: URL) async throws -> [String: Bool] {
        let store = UserCollectionsStore(url: url)
        let reopened = UserCollectionsStore(url: url, allowCreate: false)
        let before = try await store.snapshot()
        let controller = UserCollectionsController(store: store, snapshot: before)
        let a = WallpaperReference(provider: .videoLibrary, sourceID: "saved-first")
        let b = WallpaperReference(provider: .videoLibrary, sourceID: "blocked-second")
        let c = WallpaperReference(provider: .pixiv, sourceID: "waiting-last")
        let locator = WallpaperLocator(path: "source.mov", mediaKind: .video)
        let time = Date(timeIntervalSince1970: 123)
        try sql(url, """
            CREATE TRIGGER history_fail_second BEFORE INSERT ON recent WHEN new.ref_key = '\(b.storageKey)'
            BEGIN SELECT RAISE(ABORT,'controlled recent failure'); END
            """)
        var observed: [UserCollectionsSnapshot] = []
        let publication = controller.$snapshot.dropFirst().sink { observed.append($0) }
        defer { publication.cancel() }
        controller.recordSuccessfulUse(a, locator: locator, sequence: 10, at: time)
        controller.recordSuccessfulUse(b, locator: locator, sequence: 11, at: time - 1)
        controller.recordSuccessfulUse(c, locator: nil, sequence: 12, at: time - 2)
        let firstError = await controller.flush()
        let durable = try await reopened.snapshot()
        var checks: [String: Bool] = [
            "partial-history-failure-publishes-only-already-committed-prefix":
                durable.revision == before.revision + 1 && durable.recent.map(\.reference) == [a]
                && durable.locators.map(\.reference) == [a] && controller.snapshot == durable && observed == [durable]
        ]
        let beforeRetry = observed.count
        let stillError = await controller.flush()
        checks["history-retry-does-not-republish-prefix-or-skip-failed-head"] =
            firstError?.contains("controlled recent failure") == true && firstError == stillError
            && observed.count == beforeRetry && controller.lastError == stillError
        try sql(url, "DROP TRIGGER history_fail_second")
        let retryError = await controller.flush()
        let recovered = try await reopened.snapshot()
        checks["history-retry-publishes-failed-head-and-successors-in-original-order"] =
            retryError == nil && recovered == controller.snapshot && recovered.revision == before.revision + 3
            && recovered.recent.map(\.reference) == [c, b, a] && recovered.recent.map(\.commitSequence) == [3, 2, 1]
            && observed.last == recovered
        return checks
    }

    @MainActor static func concurrentHistoryClear(in url: URL) async throws -> [String: Bool] {
        let store = UserCollectionsStore(url: url)
        let controller = UserCollectionsController(store: store, snapshot: try await store.snapshot())
        let old = WallpaperReference(provider: .videoLibrary, sourceID: "just-played")
        let prior = WallpaperReference(provider: .videoLibrary, sourceID: "previous")
        let later = WallpaperReference(provider: .steamWorkshop, sourceID: "played-after-clear")
        controller.recordSuccessfulUse(prior, locator: nil, sequence: 0)
        let initialFlush = await controller.flush()
        let probe = HistoryFIFOProbe.shared
        probe.arm(1)
        controller.recordSuccessfulUse(old, locator: nil, sequence: 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while probe.isArmed {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(1))
        }
        let originalTail = controller.observedHistoryTail
        let clear = Task { @MainActor in try await controller.perform(.clearRecent) }
        while controller.observedHistoryTail == originalTail {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(1))
        }
        controller.recordSuccessfulUse(later, locator: nil, sequence: 2)
        probe.release.signal()
        let cleared = try await clear.value
        let flush = await controller.flush()
        let reopened = try await UserCollectionsStore(url: url, allowCreate: false).snapshot()
        return ["admittedClearCannotConsumePlaybackFromTheNextFIFOTurn": initialFlush == nil && flush == nil
            && cleared.recent.isEmpty && reopened.recent.map(\.reference) == [later] && controller.snapshot == reopened]
    }

    @MainActor static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = UserCollectionsStore(url: url)
        let initial = try await store.snapshot()
        let controller = UserCollectionsController(store: store, snapshot: initial)
        var snapshotPublications = 0
        let observation = controller.$snapshot.dropFirst().sink { _ in snapshotPublications += 1 }
        defer { observation.cancel() }
        let a = WallpaperReference(provider: .videoLibrary, sourceID: "a")
        let b = WallpaperReference(provider: .steamWorkshop, sourceID: "b")
        let local = WallpaperOrganizationItem(reference: a, locator: .init(titleHint: "A", mediaKind: .video), isPublishedLocally: true, isAvailable: true)
        let remote = WallpaperOrganizationItem(reference: b, locator: .init(titleHint: "B", mediaKind: .scene), isPublishedLocally: false, isAvailable: false)
        var checks: [String: Bool] = [:]
        let id = try await controller.createPlaylist(name: "  Mixed / 中文 ⭐️  ", members: [local], at: Date(timeIntervalSince1970: 100))
        checks["createWithMembersPublishesOneAtomicRevision"] = controller.snapshot.revision == 1 && controller.snapshot.playlists.count == 1 && controller.snapshot.members.map(\.reference) == [a]
        checks["sheetNameTrimsOnlyEdgesAndKeepsNonFilenameCharacters"] = controller.snapshot.playlists[0].name == "Mixed / 中文 ⭐️"
        let beforeBad = controller.snapshot
        do {
            _ = try await controller.createPlaylist(name: "Ghost", members: [local, remote])
            checks["badMemberDoesNotLeaveGhostPlaylistOrPartialRows"] = false
        } catch UserCollectionsError.unavailableForOrganization {
            let persisted = try await store.snapshot()
            checks["badMemberDoesNotLeaveGhostPlaylistOrPartialRows"] = controller.snapshot == beforeBad && persisted == beforeBad
        }
        checks["failedUICommandIsReportedWithoutPublishingPhantomState"] = controller.lastError != nil
        let metadata = controller.snapshot.playlists.first { $0.id == id }!.metadata
        var replacement = metadata; replacement.name = "Renamed"
        _ = try await controller.perform(.editPlaylistMetadata(id: id, expected: metadata,
            replacement: replacement, coverAsset: nil, at: Date(timeIntervalSince1970: 101)))
        checks["successfulCommandPublishesOnlyCommittedSnapshot"] = controller.snapshot.playlists[0].name == "Renamed" && controller.lastError == nil
        let tasks = (0..<20).map { index in
            Task { @MainActor in
                try await controller.createPlaylist(name: "Concurrent \(index)")
            }
        }
        for task in tasks { _ = try await task.value }
        let afterConcurrent = try await store.snapshot()
        checks["concurrentCommandsDoNotLoseLaterSnapshotOrRevision"] = controller.snapshot.playlists.count == 21 && controller.snapshot.revision == 22 && controller.snapshot == afterConcurrent
        checks["concurrentCreationAppendsUsingCommittedRankAtItsTurn"] = controller.snapshot.playlists.map(\.sidebarRank) == Array(0..<21)
        try await controller.perform(.deletePlaylist(id))
        let afterDeletion = try await controller.createPlaylist(name: "Appended after deletion")
        checks["creationAfterDeletionAppendsWithoutCollidingRanks"] = controller.snapshot.playlists.last?.id == afterDeletion && controller.snapshot.playlists.map(\.sidebarRank) == Array(0..<21)
        checks["ordinary-commands-without-pending-history-do-not-derive-aliases"] = UserCollectionsController.aliasDerivationCount == 0
        let readsBeforeHistory = UserCollectionsStore.snapshotReadCount, publicationsBeforeHistory = snapshotPublications
        controller.recordSuccessfulUse(a, locator: local.locator, sequence: 1, at: Date(timeIntervalSince1970: 300))
        controller.recordSuccessfulUse(b, locator: remote.locator, sequence: 2, at: Date(timeIntervalSince1970: 200))
        controller.recordSuccessfulUse(a, locator: local.locator, sequence: 3, at: Date(timeIntervalSince1970: 100))
        checks["successQueueFlushReportsNoFailure"] = await controller.flush() == nil
        checks["one-real-history-batch-reads-and-publishes-once-despite-queued-empty-drains"] = UserCollectionsStore.snapshotReadCount == readsBeforeHistory + 1
            && snapshotPublications == publicationsBeforeHistory + 1
        let readsAfterHistory = UserCollectionsStore.snapshotReadCount, publicationsAfterHistory = snapshotPublications
        _ = await controller.flush()
        checks["empty-flush-does-not-read-store-or-republish"] = UserCollectionsStore.snapshotReadCount == readsAfterHistory
            && snapshotPublications == publicationsAfterHistory
        checks["synchronousEnqueuePreservesAllDistinctSuccessfulCommits"] = controller.snapshot.recent.map(\.reference) == [a, b] && controller.snapshot.recent.map(\.lastSuccessfulUseAt) == [Date(timeIntervalSince1970: 100), Date(timeIntervalSince1970: 200)]
        let beforeRepeat = controller.snapshot
        controller.recordSuccessfulUse(a, locator: nil, sequence: 3, at: Date(timeIntervalSince1970: 1000))
        _ = await controller.flush()
        checks["duplicateACKCannotReorderOrRetimestampSuccess"] = controller.snapshot == beforeRepeat
        // Metadata failure stays queued; the next success cannot leap over it.
        let invalid = WallpaperReference(provider: .videoLibrary, sourceID: "")
        controller.recordSuccessfulUse(invalid, locator: nil, sequence: 4)
        controller.recordSuccessfulUse(b, locator: nil, sequence: 5)
        checks["failedMetadataRemainsObservableForExitRetry"] = await controller.flush() != nil
        checks["metadataFailureDoesNotLeapfrogOrEraseCommittedHistory"] = controller.snapshot.recent == beforeRepeat.recent
        let oldEpoch = controller.snapshot.resetEpoch
        let queued = (0..<20).map { index in Task { @MainActor in try await controller.createPlaylist(name: "Before reset \(index)") } }
        let resetting = Task { @MainActor in try await controller.reset() }
        _ = try await resetting.value
        for task in queued { _ = try? await task.value }
        _ = await controller.flush()
        checks["resetRevokesQueuedCommandsAndFailedMetadata"] = controller.snapshot.playlists.isEmpty && controller.snapshot.recent.isEmpty && controller.snapshot.resetEpoch != oldEpoch && controller.lastError == nil
        controller.recordSuccessfulUse(b, locator: nil, sequence: 6)
        _ = await controller.flush()
        checks["newSuccessAfterResetAcquiresFreshPublisher"] = controller.snapshot.recent.map(\.reference) == [b]
        try await controller.reset()
        try await controller.reset()
        checks["repeatedResetsDoNotResurrectHistoryOrRows"] = controller.snapshot.recent.isEmpty && controller.snapshot.playlists.isEmpty
        let reopened = UserCollectionsStore(url: url, allowCreate: false)
        checks["independentReopenSeesExactlyPublishedFinalState"] = try await reopened.snapshot() == controller.snapshot
        let source = try await controller.createPlaylist(name: "Offline mix", members: [local])
        let beforeCopy = controller.snapshot
        let copy = try await controller.duplicatePlaylist(source, at: Date(timeIntervalSince1970: 500))
        checks["duplicateUsesNewUUIDAndCopiesOrderedReferencesWithoutTouchingOtherRelations"] = copy != source
            && controller.snapshot.playlists.last?.id == copy && controller.snapshot.playlists.last?.name == "Offline mix" + String(localized: " Copy")
            && controller.snapshot.members.filter { $0.playlistID == copy }.map(\.reference) == [a]
            && controller.snapshot.recent == beforeCopy.recent && controller.snapshot.favorites == beforeCopy.favorites
            && controller.snapshot.revision == beforeCopy.revision + 1
        let missingSource = UUID(), beforeMissingCopy = controller.snapshot
        do {
            _ = try await controller.duplicatePlaylist(missingSource)
            checks["deletedSourceCannotProduceGhostCopyOrChangeRanks"] = false
        } catch UserCollectionsError.missingPlaylist {
            let persisted = try await store.snapshot()
            checks["deletedSourceCannotProduceGhostCopyOrChangeRanks"] = controller.snapshot == beforeMissingCopy
                && persisted == beforeMissingCopy
        }
        let offlineReferences: [WallpaperReference] = [
            .init(provider: .staticImageLibrary, sourceID: "offline-image"),
            .init(provider: .videoLibrary, sourceID: "offline-video"),
            .init(provider: .steamWorkshop, sourceID: "offline-web"),
            .init(provider: .steamWorkshop, sourceID: "offline-scene")]
        let kinds: [WallpaperMediaKind] = [.image, .video, .web, .scene]
        let missingRoot = url.deletingLastPathComponent().appendingPathComponent("never-created-media")
        let offlineItems = zip(offlineReferences, kinds).map { reference, kind in
            WallpaperOrganizationItem(reference: reference, locator: .init(path: missingRoot.appendingPathComponent(reference.sourceID).path, mediaKind: kind),
                                      isPublishedLocally: true, isAvailable: true)
        }
        // Membership was admitted when the source reported ready. Losing the
        // media later must not turn a metadata-only duplicate into an import.
        let appendOrder = [offlineItems[3], offlineItems[0], offlineItems[2], offlineItems[1]]
        let persistedOrder = appendOrder.map(\.reference)
        let offlineSource = try await controller.createPlaylist(name: "Four missing types", members: appendOrder,
                                                               at: Date(timeIntervalSince1970: 600))
        let beforeOfflineCopy = controller.snapshot
        let offlineCopy = try await controller.duplicatePlaylist(offlineSource, at: Date(timeIntervalSince1970: 700))
        let copied = controller.snapshot.members.filter { $0.playlistID == offlineCopy }
        checks["fourTypeOfflineCopyKeepsPersistedAppendOrderWithoutProbingOrAcquiringMedia"] = copied.map(\.reference) == persistedOrder
            && copied.map(\.position) == [0, 1, 2, 3]
            && offlineItems.allSatisfy { !FileManager.default.fileExists(atPath: $0.locator.path!) }
            && controller.snapshot.locators == beforeOfflineCopy.locators
        checks["copyResetsAddedDateOnlyForNewMembershipAndCommitsOneRevision"] = copied.allSatisfy { $0.addedAt == Date(timeIntervalSince1970: 700) }
            && controller.snapshot.members.filter { $0.playlistID == offlineSource } == beforeOfflineCopy.members.filter { $0.playlistID == offlineSource }
            && controller.snapshot.revision == beforeOfflineCopy.revision + 1
            && controller.snapshot.favorites == beforeOfflineCopy.favorites && controller.snapshot.recent == beforeOfflineCopy.recent
        let aliasURL = url.deletingLastPathComponent().appendingPathComponent("pending-alias.sqlite3")
        let aliasStore = UserCollectionsStore(url: aliasURL)
        let aliasController = UserCollectionsController(store: aliasStore, snapshot: try await aliasStore.snapshot())
        let raw = WallpaperReference(provider: .videoLibrary, sourceID: "raw")
        let target = WallpaperReference(provider: .steamWorkshop, sourceID: "target")
        let retained = WallpaperReference(provider: .staticImageLibrary, sourceID: "retained")
        _ = try await aliasController.perform(.linkAlias(.init(alias: raw, canonical: target, proof: .publishedDownload), Date()))
        try sql(aliasURL, "CREATE TRIGGER history_fail BEFORE INSERT ON recent BEGIN SELECT RAISE(ABORT,'pending history'); END")
        aliasController.recordSuccessfulUse(raw, locator: nil, sequence: 1)
        aliasController.recordSuccessfulUse(retained, locator: nil, sequence: 2)
        let pendingError = await aliasController.flush()
        let beforeOrdinary = UserCollectionsController.aliasDerivationCount
        _ = try await aliasController.perform(.rememberLocator(.init(reference: retained, locator: .init(titleHint: "Retained"))))
        checks["ordinary-command-with-real-pending-history-still-skips-alias-derivation"] = pendingError != nil
            && UserCollectionsController.aliasDerivationCount == beforeOrdinary
        _ = try await aliasController.perform(.removeRecent([target]))
        let derivedOnce = UserCollectionsController.aliasDerivationCount == beforeOrdinary + 1
        try sql(aliasURL, "DROP TRIGGER history_fail")
        let removedError = await aliasController.flush()
        checks["remove-recent-retires-only-admitted-canonical-pending-event"] = derivedOnce && removedError == nil
            && aliasController.snapshot.recent.map(\.reference) == [retained]
        aliasController.recordSuccessfulUse(raw, locator: nil, sequence: 3)
        _ = await aliasController.flush()
        checks["new-success-after-canonical-removal-is-not-suppressed"] = aliasController.snapshot.recent.map(\.reference) == [target, retained]
        let receiptURL = url.deletingLastPathComponent().appendingPathComponent("receipts.sqlite3")
        checks.merge(try await deletionReceipts(in: receiptURL)) { $0 && $1 }
        let concurrentClearURL = url.deletingLastPathComponent().appendingPathComponent("concurrent-clear.sqlite3")
        checks.merge(try await concurrentHistoryClear(in: concurrentClearURL)) { $0 && $1 }
        let partialWriteURL = url.deletingLastPathComponent().appendingPathComponent("partial-history.sqlite3")
        checks.merge(try await historyPartialWrite(in: partialWriteURL)) { $0 && $1 }
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}
