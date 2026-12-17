import Combine
import Foundation
import SQLite3

@_silgen_name("mwx_playlist_fail_next_commit") nonisolated private func failNextCommit()
@_silgen_name("mwx_playlist_commit_failure_count") nonisolated private func commitFailureCount() -> Int32

@main enum LibraryPlaylistMetadataHarness {
    nonisolated static func sql(_ url: URL, _ sql: String) throws -> [[String]] {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        var tail: UnsafePointer<CChar>?
        // Statements in fixture setup intentionally use sqlite3_exec; rows use
        // prepare/step so assertions observe real persisted schema and values.
        if sql.contains(";") {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            return []
        }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, &tail) == SQLITE_OK, let statement else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { index in
                sqlite3_column_text(statement, index).map { String(cString: $0) } ?? "NULL"
            })
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw CocoaError(.fileReadUnknown) }
        return rows
    }

    nonisolated static func legacyDatabase(_ url: URL, epoch: UUID, playlist: WallpaperPlaylist) throws {
        let source = WallpaperReference(provider: .videoLibrary, sourceID: "legacy-backing").storageKey
        let canonical = WallpaperReference(provider: .steamWorkshop, sourceID: "42").storageKey
        let locator = try JSONEncoder().encode(WallpaperLocator(path: "/offline/legacy", mediaKind: .scene))
            .map { String(format: "%02x", $0) }.joined()
        _ = try sql(url, """
            PRAGMA application_id=1297569859; PRAGMA user_version=1;
            CREATE TABLE collections_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
            CREATE TABLE playlists(id TEXT PRIMARY KEY,name TEXT NOT NULL,created_at REAL NOT NULL,modified_at REAL NOT NULL,sidebar_rank INTEGER NOT NULL);
            CREATE TABLE members(playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,ref_key TEXT NOT NULL,position INTEGER NOT NULL,added_at REAL NOT NULL,PRIMARY KEY(playlist_id,ref_key));
            CREATE TABLE favorites(ref_key TEXT PRIMARY KEY,favorited_at REAL,migration_order INTEGER);
            CREATE TABLE recent(ref_key TEXT PRIMARY KEY,last_success_at REAL,commit_sequence INTEGER NOT NULL,migration_order INTEGER);
            CREATE TABLE aliases(alias_key TEXT PRIMARY KEY,canonical_key TEXT NOT NULL,proof TEXT NOT NULL);
            CREATE TABLE locators(ref_key TEXT PRIMARY KEY,payload BLOB NOT NULL);
            INSERT INTO collections_meta VALUES('revision','7'),('reset_epoch','\(epoch.uuidString)'),('recent_sequence','3'),('migration_manifest','legacy-kept');
            INSERT INTO playlists VALUES('\(playlist.id.uuidString)','Legacy',100,120,4);
            INSERT INTO members VALUES('\(playlist.id.uuidString)','\(canonical)',0,110);
            INSERT INTO favorites VALUES('\(canonical)',90,NULL);
            INSERT INTO recent VALUES('\(canonical)',115,3,NULL);
            INSERT INTO aliases VALUES('\(source)','\(canonical)','publishedDownload');
            INSERT INTO locators VALUES('\(canonical)',X'\(locator)');
            """
        )
    }

    nonisolated static func item(_ reference: WallpaperReference) -> WallpaperOrganizationItem {
        .init(reference: reference, locator: .init(path: "/isolated/\(reference.sourceID)", mediaKind: .video),
              isPublishedLocally: true, isAvailable: true)
    }

    static func coverReadScope(in root: URL) async throws -> [String: Bool] {
        let url = root.appendingPathComponent("cover-read-scope.sqlite")
        let store = UserCollectionsStore(url: url)
        let epoch = try await store.snapshot().resetEpoch
        let date = Date(timeIntervalSince1970: 352.125)
        let keys = ["00000000-0000-0000-0000-00000000000A", "00000000-0000-0000-0000-00000000000B",
                    "00000000-0000-0000-0000-00000000000D"]
        let ids = keys.map { UUID(uuidString: $0)! }
        let covers = ids.prefix(2).enumerated().map {
            WallpaperPlaylistCoverAsset(id: $0.element, imageData: Data([UInt8($0.offset + 1)]), pixelWidth: 2, pixelHeight: 3)
        }
        let rows = (0..<12).map { i in
            WallpaperPlaylist(name: "List \(i)", createdAt: date, sidebarRank: i,
                customCoverAssetID: i == 3 ? nil : covers[i % 2].id)
        }
        let state = try await store.apply(rows.enumerated().map { index, row in
            index < 2 ? .createPlaylistWithCover(row, covers[index]) : .createPlaylist(row)
        }, expectedEpoch: epoch)
        let read = try await store.playlistCoverAssets(ids: Set(ids.reversed()), expectedEpoch: epoch)
        let none = try await store.playlistCoverAssets(ids: [], expectedEpoch: epoch)
        var result = ["shared-cover-reads-retain-exact-metadata-and-sort-by-original-key": state.playlists == rows
            && read == covers && none.isEmpty]
        do {
            _ = try await store.playlistCoverAssets(ids: [], expectedEpoch: ids[2])
            result["empty-cover-request-still-validates-reset-epoch"] = false
        } catch UserCollectionsError.staleResetEpoch { result["empty-cover-request-still-validates-reset-epoch"] = true }
        // A held, prior snapshot must not trust an old existence result on the
        // next transaction, even with this actor and exact same cover IDs.
        _ = try sql(url, "DELETE FROM playlist_cover_assets WHERE id='\(keys[0])';")
        do {
            _ = try await store.snapshot()
            result["cover-existence-is-never-reused-across-snapshots"] = false
        } catch UserCollectionsError.invalidCoverAsset { result["cover-existence-is-never-reused-across-snapshots"] = true }
        _ = try sql(url, "INSERT INTO playlist_cover_assets VALUES('\(keys[0])',X'01',2,3);")
        let restored = try await store.snapshot()
        result["valid-snapshot-can-reopen-after-prior-foreign-asset-reference-failure"] = restored == state
        _ = try sql(url, "UPDATE playlist_cover_assets SET pixel_height=0 WHERE id='\(keys[1])';")
        do {
            _ = try await store.playlistCoverAssets(ids: Set(ids), expectedEpoch: epoch)
            result["batch-never-hides-a-later-corrupt-cover"] = false
        } catch UserCollectionsError.corruptData(let field) { result["batch-never-hides-a-later-corrupt-cover"] = field == "cover data" }
        _ = try sql(url, "UPDATE playlist_cover_assets SET pixel_height=3 WHERE id='\(keys[1])';")
        let again = try await store.playlistCoverAssets(ids: Set(ids), expectedEpoch: epoch)
        result["new-cover-read-retries-cleanly-after-a-corrupt-row"] = again == covers
        return result
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let date = Date(timeIntervalSince1970: 100)
        var checks = try await coverReadScope(in: root)
        let legacyURL = root.appendingPathComponent("legacy.sqlite")
        let legacyEpoch = UUID(), old = WallpaperPlaylist(name: "Legacy", createdAt: date,
            modifiedAt: date.addingTimeInterval(20), sidebarRank: 4)
        try legacyDatabase(legacyURL, epoch: legacyEpoch, playlist: old)
        let legacy = UserCollectionsStore(url: legacyURL, allowCreate: false)
        let originalDatabase = try Data(contentsOf: legacyURL)
        do {
            _ = try await legacy.snapshot()
            checks["old-schema-is-unsupported"] = false
        } catch UserCollectionsError.unsupportedSchema { checks["old-schema-is-unsupported"] = true }
        checks["unsupported-schema-is-not-rewritten"] = try Data(contentsOf: legacyURL) == originalDatabase

        let budgetStore = UserCollectionsStore(url: root.appendingPathComponent("cover-budget.sqlite"))
        let budgetEpoch = try await budgetStore.snapshot().resetEpoch
        let boundedCover = WallpaperPlaylistCoverAsset(imageData: Data([1]), pixelWidth: 512, pixelHeight: 256)
        let budgetPlaylist = WallpaperPlaylist(name: "Bounded copy", createdAt: date, sidebarRank: 0,
            customCoverAssetID: boundedCover.id)
        let budgetState = try await budgetStore.apply(.createPlaylistWithCover(budgetPlaylist, boundedCover), expectedEpoch: budgetEpoch)
        let persistedBoundedCover = try await budgetStore.playlistCoverAsset(id: boundedCover.id, expectedEpoch: budgetEpoch)
        checks["controlled-copy-budget-keeps-normal-512-by-256-metadata-and-bytes"] = persistedBoundedCover == boundedCover
            && budgetState.playlists == [budgetPlaylist]
        for (name, invalid) in [
            ("empty-data", WallpaperPlaylistCoverAsset(imageData: Data(), pixelWidth: 1, pixelHeight: 1)),
            ("zero-width", WallpaperPlaylistCoverAsset(imageData: Data([1]), pixelWidth: 0, pixelHeight: 1)),
            ("zero-height", WallpaperPlaylistCoverAsset(imageData: Data([1]), pixelWidth: 1, pixelHeight: 0)),
            ("oversized-width", WallpaperPlaylistCoverAsset(imageData: Data([1]), pixelWidth: 8192, pixelHeight: 1)),
            ("oversized-height", WallpaperPlaylistCoverAsset(imageData: Data([1]), pixelWidth: 1, pixelHeight: 8192)),
            ("oversized-encoded-bytes", WallpaperPlaylistCoverAsset(imageData: Data(repeating: 0,
                count: WallpaperPlaylistCoverAsset.maxEncodedBytes + 1), pixelWidth: 1, pixelHeight: 1))
        ] {
            let rejected = WallpaperPlaylist(name: "Rejected", createdAt: date, sidebarRank: 1, customCoverAssetID: invalid.id)
            do {
                _ = try await budgetStore.apply(.createPlaylistWithCover(rejected, invalid), expectedEpoch: budgetEpoch)
                checks["store-rejects-" + name + "-without-asset-or-playlist-publication"] = false
            } catch UserCollectionsError.invalidCoverAsset {
                let retained = try await budgetStore.snapshot()
                let absent = try await budgetStore.playlistCoverAsset(id: invalid.id, expectedEpoch: budgetEpoch)
                checks["store-rejects-" + name + "-without-asset-or-playlist-publication"] = retained == budgetState && absent == nil
            }
        }

        let url = root.appendingPathComponent("metadata.sqlite")
        let store = UserCollectionsStore(url: url)
        let initial = try await store.snapshot(), epoch = initial.resetEpoch
        let controller = UserCollectionsController(store: store, snapshot: initial)
        var undoEvents: [(LibraryCollectionsOrganizationState, LibraryCollectionsOrganizationState, String)] = []
        controller.onOrganizationTransaction = { before, after, name, _ in undoEvents.append((before, after, name)) }
        // This gate owns copied bytes and durability, not the App's ImageIO
        // preparation. The native editor gate verifies real image decoding.
        let original = root.appendingPathComponent("selected-copy.data")
        try Data([1,2,3,4]).write(to: original)
        let firstCover = WallpaperPlaylistCoverAsset(imageData: try Data(contentsOf: original), pixelWidth: 2, pixelHeight: 2)
        let id = try await controller.createPlaylist(metadata: .init(name: "  List  ", descriptionText: "  Notes\n  ", customCoverAssetID: firstCover.id),
            coverAsset: firstCover, at: date, expectedEpoch: epoch)
        try FileManager.default.removeItem(at: original)
        var state = controller.snapshot
        checks["create-commits-trimmed-name-description-and-cover-in-one-publication"] = state.playlists[0].id == id
            && state.playlists[0].name == "List" && state.playlists[0].descriptionText == "Notes"
            && state.playlists[0].customCoverAssetID == firstCover.id && undoEvents.count == 1
        checks["controlled-cover-copy-remains-readable-after-original-input-is-removed"] = try await controller.playlistCoverAsset(id: firstCover.id, expectedEpoch: epoch) == firstCover
        let a = WallpaperReference(provider: .videoLibrary, sourceID: "42")
        let b = WallpaperReference(provider: .steamWorkshop, sourceID: "42")
        let expected = state.playlists[0].metadata
        let beforeEdit = try await controller.perform(.addMembers(id, [item(a)], date.addingTimeInterval(1)))
        let secondCover = WallpaperPlaylistCoverAsset(imageData: Data([5,6,7]), pixelWidth: 3, pixelHeight: 1)
        state = try await controller.editPlaylistMetadata(id: id, expected: expected,
            replacement: .init(name: "Renamed", descriptionText: "\n ", customCoverAssetID: secondCover.id),
            coverAsset: secondCover, at: date.addingTimeInterval(2), expectedEpoch: epoch)
        checks["member-change-does-not-invalidate-an-otherwise-current-metadata-draft"] = state.members.map(\.reference) == [a]
            && state.playlists[0].name == "Renamed" && state.playlists[0].descriptionText == nil
        let editEvent = undoEvents.last!
        checks["metadata-edit-emits-one-original-organization-undo-transaction"] = undoEvents.count == 2
            && editEvent.2 == String(localized: "Edit Playlist")
            && editEvent.0 == beforeEdit.organizationState && editEvent.1 == state.organizationState
        let restored = try await controller.restoreOrganization(expected: editEvent.1, replacement: editEvent.0, expectedEpoch: epoch)
        let retainedSecondCover = try await controller.playlistCoverAsset(id: secondCover.id, expectedEpoch: epoch)
        checks["metadata-undo-restores-original-description-and-asset-with-members-intact"] = restored.playlists[0].metadata == expected
            && restored.members.map(\.reference) == [a] && retainedSecondCover == secondCover
        let copiedID = try await controller.duplicatePlaylist(id, at: date.addingTimeInterval(3))
        state = controller.snapshot
        checks["duplicate-shares-immutable-cover-and-copies-description-with-new-uuid"] = state.playlists.first { $0.id == copiedID }?.customCoverAssetID == firstCover.id
            && state.playlists.first { $0.id == copiedID }?.descriptionText == "Notes"
            && state.members.filter { $0.playlistID == copiedID }.map(\.reference) == [a]
        let beforeFailure = state
        let conflicting = WallpaperPlaylistCoverAsset(id: firstCover.id, imageData: Data([9]), pixelWidth: 1, pixelHeight: 1)
        do {
            _ = try await controller.editPlaylistMetadata(id: id, expected: expected,
                replacement: .init(name: "Wrong", customCoverAssetID: firstCover.id), coverAsset: conflicting, expectedEpoch: epoch)
            checks["same-asset-id-with-different-bytes-cannot-reinterpret-duplicates"] = false
        } catch UserCollectionsError.invalidCoverAsset {
            let unchangedCover = try await controller.playlistCoverAsset(id: firstCover.id, expectedEpoch: epoch)
            checks["same-asset-id-with-different-bytes-cannot-reinterpret-duplicates"] = controller.snapshot == beforeFailure
                && unchangedCover == firstCover
        }
        let thirdCover = WallpaperPlaylistCoverAsset(imageData: Data([8,9]), pixelWidth: 1, pixelHeight: 2)
        failNextCommit()
        do {
            _ = try await controller.editPlaylistMetadata(id: id, expected: expected,
                replacement: .init(name: "Unacknowledged", customCoverAssetID: thirdCover.id), coverAsset: thirdCover, expectedEpoch: epoch)
            checks["commit-failure-rolls-back-new-asset-metadata-and-published-snapshot"] = false
        } catch {
            let disk = try await store.snapshot()
            let missing = try await store.playlistCoverAsset(id: thirdCover.id, expectedEpoch: epoch)
            checks["commit-failure-rolls-back-new-asset-metadata-and-published-snapshot"] = disk == beforeFailure && controller.snapshot == beforeFailure && missing == nil
        }
        let newerMetadata = controller.snapshot.playlists.first { $0.id == id }!.metadata
        var newerReplacement = newerMetadata; newerReplacement.name = "Newer"
        _ = try await controller.perform(.editPlaylistMetadata(id: id, expected: newerMetadata,
            replacement: newerReplacement, coverAsset: nil, at: date))
        let newer = controller.snapshot
        do {
            _ = try await controller.editPlaylistMetadata(id: id, expected: expected, replacement: .init(name: "Stale"), expectedEpoch: epoch)
            checks["competing-metadata-edit-is-rejected-without-overwriting-newer-fields"] = false
        } catch UserCollectionsError.playlistMetadataConflict { checks["competing-metadata-edit-is-rejected-without-overwriting-newer-fields"] = controller.snapshot == newer }

        state = try await controller.perform(.setLibraryExcluded([a,b], true))
        let aRevision = state.excludedLibraryReferences.first { $0.reference == a }!.revision
        checks["same-opaque-id-in-different-providers-has-independent-hide-records"] = state.excludedLibraryReferences.count == 2
        state = try await controller.perform(.clearLibraryExclusion(a, expectedRevision: nil))
        checks["originally-visible-late-restore-cannot-clear-a-new-hide"] = state.excludedLibraryReferences.contains { $0.reference == a }
        state = try await controller.perform(.setLibraryExcluded([a], true))
        let renewed = state.excludedLibraryReferences.first { $0.reference == a }!.revision
        state = try await controller.perform(.clearLibraryExclusion(a, expectedRevision: aRevision))
        checks["repeated-hide-revokes-an-earlier-success-receipt"] = renewed > aRevision
            && state.excludedLibraryReferences.first { $0.reference == a }?.revision == renewed
        state = try await controller.perform(.setLibraryExcluded([b], true))
        let bRevision = state.excludedLibraryReferences.first { $0.reference == b }!.revision
        state = try await controller.perform(.linkAlias(.init(alias: a, canonical: b, proof: .publishedDownload), date))
        checks["alias-or-merges-hide-records-and-keeps-the-newer-hide-identity"] = state.excludedLibraryReferences == [.init(reference: b, revision: bRevision)]
        state = try await controller.perform(.clearLibraryExclusion(a, expectedRevision: renewed))
        checks["old-backing-restore-cannot-clear-a-later-canonical-hide"] = state.excludedLibraryReferences == [.init(reference: b, revision: bRevision)]
        state = try await controller.perform(.clearLibraryExclusion(a, expectedRevision: bRevision))
        checks["matching-explicit-restore-clears-current-canonical-hide-through-alias"] = state.excludedLibraryReferences.isEmpty
        let nfc = WallpaperReference(provider: .staticImageLibrary, sourceID: "é")
        let nfd = WallpaperReference(provider: .staticImageLibrary, sourceID: "e\u{301}")
        state = try await controller.perform(.setLibraryExcluded([nfc,nfd], true))
        checks["exclusion-primary-keys-retain-exact-utf8-source-identity"] = Set(state.excludedLibraryReferences.map(\.reference)) == [nfc,nfd]
        let beforeUndo = state
        state = try await controller.perform(.deletePlaylist(copiedID))
        let expectedUndo = state.organizationState
        state = try await controller.perform(.setLibraryExcluded([b], true))
        state = try await controller.restoreOrganization(expected: expectedUndo, replacement: beforeUndo.organizationState, expectedEpoch: epoch)
        checks["organization-undo-restores-cover-without-undoing-independent-library-hides"] = state.playlists == beforeUndo.playlists
            && state.excludedLibraryReferences.count == 3
        var profile = LibraryCollectionsPersonalSettingsImport(playlists: [WallpaperPlaylist(id: id, name: "Explicit automatic", createdAt: date, sidebarRank: 0)],
            libraryExclusionStates: [.init(reference: b, isExcluded: false)],
            expectedLibraryExclusions: state.excludedLibraryReferences)
        _ = try await controller.perform(.setLibraryExcluded([b], true))
        let laterHide = controller.snapshot
        do {
            _ = try await controller.applyPersonalSettings(profile, commandID: UUID(), expectedOrganization: state.organizationState, expectedEpoch: epoch)
            checks["profile-recovery-cannot-clear-an-intervening-explicit-hide"] = false
        } catch UserCollectionsError.personalSettingsConflict { checks["profile-recovery-cannot-clear-an-intervening-explicit-hide"] = controller.snapshot == laterHide }
        profile.expectedLibraryExclusions = laterHide.excludedLibraryReferences
        state = try await controller.applyPersonalSettings(profile, commandID: UUID(), expectedOrganization: laterHide.organizationState, expectedEpoch: epoch)
        checks["new-profile-explicit-auto-and-false-hide-clear-only-declared-fields"] = state.playlists.first { $0.id == id }?.customCoverAssetID == nil
            && state.playlists.first { $0.id == id }?.descriptionText == nil
            && Set(state.excludedLibraryReferences.map(\.reference)) == [nfc,nfd]
            && state.playlists.first { $0.id == copiedID }?.customCoverAssetID == firstCover.id
        let reopened = UserCollectionsStore(url: url, allowCreate: false)
        let reopenedState = try await reopened.snapshot()
        let reopenedCover = try await reopened.playlistCoverAsset(id: firstCover.id, expectedEpoch: epoch)
        checks["reopen-preserves-metadata-assets-and-hidden-record-identities"] = reopenedState == state && reopenedCover == firstCover
        var skippedPublications = 0
        let skipped = controller.$snapshot.dropFirst().sink { _ in skippedPublications += 1 }
        try await controller.pruneUnreferencedPlaylistCoverAssets(expectedEpoch: epoch)
        skipped.cancel()
        checks["undo-protected-gc-does-not-republish-relationships"] = skippedPublications == 0
        let retainedForRedo = try await controller.playlistCoverAsset(id: secondCover.id, expectedEpoch: epoch)
        checks["gc-fifo-guard-skips-after-a-real-organization-undo-transaction"] = retainedForRedo == secondCover
        // Simulate the documented next-startup/no-Undo safe point. The shared
        // live cover remains; the replaced, now unreferenced copy can leave.
        let nextStartup = UserCollectionsController(store: reopened, snapshot: state)
        var revisions: [Int64] = []
        let observed = nextStartup.$snapshot.dropFirst().sink { revisions.append($0.revision) }
        _ = try sql(url, "CREATE TRIGGER deny_prune BEFORE DELETE ON playlist_cover_assets BEGIN SELECT RAISE(ABORT,'prune failed'); END;")
        do {
            try await nextStartup.pruneUnreferencedPlaylistCoverAssets(expectedEpoch: epoch)
            checks["failed-gc-reports-without-changing-relationships"] = false
        } catch UserCollectionsError.database {
            let retained = try await reopened.playlistCoverAsset(id: secondCover.id, expectedEpoch: epoch)
            checks["failed-gc-reports-without-changing-relationships"] = nextStartup.lastError != nil
                && retained == secondCover && nextStartup.snapshot == state && revisions.isEmpty
        }
        _ = try sql(url, "DROP TRIGGER deny_prune;")
        try await nextStartup.pruneUnreferencedPlaylistCoverAssets(expectedEpoch: epoch)
        checks["startup-gc-clears-error-without-republishing-relationships"] = nextStartup.lastError == nil && revisions.isEmpty
        let afterGC = try await reopened.snapshot()
        let retainedLiveCover = try await reopened.playlistCoverAsset(id: firstCover.id, expectedEpoch: epoch)
        let removedOldCover = try await reopened.playlistCoverAsset(id: secondCover.id, expectedEpoch: epoch)
        checks["startup-safe-gc-removes-only-unreferenced-copies-without-changing-relationships"] = afterGC == state
            && retainedLiveCover == firstCover && removedOldCover == nil
        let updated = try await nextStartup.perform([.setLibraryExcluded([b], true), .setLibraryExcluded([a], true)])
        observed.cancel()
        checks["next-atomic-edit-publishes-once-after-gc"] = updated.revision == state.revision + 1
            && revisions == [updated.revision] && updated == nextStartup.snapshot
            && updated.excludedLibraryReferences.contains { $0.reference == b }
        try await controller.reset()
        let resetState = controller.snapshot
        let resetCover = try await store.playlistCoverAsset(id: firstCover.id, expectedEpoch: resetState.resetEpoch)
        checks["reset-clears-cover-copies-exclusions-and-old-epoch-actions"] = resetState.excludedLibraryReferences.isEmpty && resetState.playlists.isEmpty
            && resetCover == nil
        do {
            _ = try await controller.editPlaylistMetadata(id: id, expected: expected, replacement: .init(name: "Late"), expectedEpoch: epoch)
            checks["late-editor-after-reset-cannot-recreate-a-deleted-playlist"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["late-editor-after-reset-cannot-recreate-a-deleted-playlist"] = controller.snapshot == resetState }
        checks["injected-current-commit-failure-reaches-real-rollback-boundary"] = commitFailureCount() == 1
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
}
