import Foundation
import SQLite3

@main struct UserCollectionsStoreHarness {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let store = UserCollectionsStore(url: root.appendingPathComponent("relations.sqlite3"))
        var checks: [String: Bool] = [:]
        let initial = try await store.snapshot()
        let epoch = initial.resetEpoch
        checks["freshDatabaseHasNoMigrationOrRelationships"] = initial.revision == 0 && initial.playlists.isEmpty
        var schemaDB: OpaquePointer?, schemaStatement: OpaquePointer?
        precondition(sqlite3_open_v2(root.appendingPathComponent("relations.sqlite3").path, &schemaDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        precondition(sqlite3_prepare_v2(schemaDB, "PRAGMA user_version", -1, &schemaStatement, nil) == SQLITE_OK)
        precondition(sqlite3_step(schemaStatement) == SQLITE_ROW)
        checks["freshDatabaseUsesCurrentSchema2"] = sqlite3_column_int(schemaStatement, 0) == 2
        sqlite3_finalize(schemaStatement); sqlite3_close(schemaDB)
        let a = WallpaperReference(provider: .videoLibrary, sourceID: "42")
        let b = WallpaperReference(provider: .steamWorkshop, sourceID: "42")
        let synthetic = WallpaperReference(provider: .steamWorkshop, sourceID: "video:风景:α/part")
        let decoded = try JSONDecoder().decode(WallpaperReference.self, from: JSONEncoder().encode(synthetic))
        checks["opaqueIdentityRoundTripsAndNamespacesDoNotCollide"] = a != b
            && WallpaperReference(storageKey: synthetic.storageKey) == synthetic
            && decoded == synthetic
        let nfc = WallpaperReference(provider: .steamWorkshop, sourceID: "video:é")
        let nfd = WallpaperReference(provider: .steamWorkshop, sourceID: "video:e\u{301}")
        checks["opaqueIDHashAndStorageUseTheSameExactUTF8Identity"] = nfc != nfd && Set([nfc,nfd]).count == 2
            && nfc.storageKey != nfd.storageKey && WallpaperReference(storageKey: nfc.storageKey) == nfc
            && WallpaperReference(storageKey: nfd.storageKey) == nfd
        checks["noncanonicalStorageKeysAreRejected"] = WallpaperReference(storageKey: "videoLibrary:YR==") == nil
        let embeddedNull = WallpaperReference(provider: .videoLibrary, sourceID: "part\u{0}two")
        let bomBytes = Data([0xEF, 0xBB, 0xBF, 0x61])
        let bomKey = "videoLibrary:" + bomBytes.base64EncodedString()
        let bomReference = String(data: bomBytes, encoding: .utf8).map {
            WallpaperReference(provider: .videoLibrary, sourceID: $0)
        }
        // Foundation's decoded text must reproduce the exact original key.
        checks["persistent-reference-byte-roundtrip-preserves-utf8-and-canonical-padding"] =
            WallpaperReference(storageKey: embeddedNull.storageKey) == embeddedNull
            && WallpaperReference(storageKey: bomKey) == bomReference.flatMap { $0.storageKey == bomKey ? $0 : nil }
            && ["videoLibrary:/w==", "videoLibrary:YQ=", "videoLibrary:YQ==\n", "videoLibrary:YR=="]
                .allSatisfy { WallpaperReference(storageKey: $0) == nil }
        checks["persistent-reference-separator-does-not-consume-neighboring-text"] =
            ["videoLibrary:\u{301}YQ==", "videoLibrary\u{600}:YQ==", "videoLibrary::YQ=="]
                .allSatisfy { WallpaperReference(storageKey: $0) == nil }
            && WallpaperProvider.allCases.allSatisfy { provider in
                let reference = WallpaperReference(provider: provider, sourceID: "景:é:e\u{301}:🎧")
                return WallpaperReference(storageKey: reference.storageKey) == reference
            }
        let date = Date(timeIntervalSince1970: 100)
        let playlist = WallpaperPlaylist(name: "混合列表", createdAt: date, sidebarRank: 0)
        let duplicateName = WallpaperPlaylist(name: "混合列表", createdAt: date, sidebarRank: 1)
        _ = try await store.apply(.createPlaylist(playlist), expectedEpoch: epoch)
        var state = try await store.apply(.createPlaylist(duplicateName), expectedEpoch: epoch)
        checks["sameNamePlaylistsHaveIndependentUUIDs"] = state.playlists.count == 2 && state.playlists[0].id != state.playlists[1].id
        let originalMetadata = state.playlists.first { $0.id == playlist.id }!.metadata
        var invalidMetadata = originalMetadata; invalidMetadata.name = " \n "
        do {
            _ = try await store.apply(.editPlaylistMetadata(id: playlist.id, expected: originalMetadata,
                replacement: invalidMetadata, coverAsset: nil, at: date), expectedEpoch: epoch)
            checks["invalidNameIsAtomic"] = false
        } catch UserCollectionsError.invalidName { checks["invalidNameIsAtomic"] = try await store.snapshot() == state }
        func item(_ ref: WallpaperReference, available: Bool = true) -> WallpaperOrganizationItem {
            WallpaperOrganizationItem(reference: ref, locator: WallpaperLocator(path: "/offline/\(ref.sourceID)", titleHint: ref.sourceID, mediaKind: .video), isPublishedLocally: true, isAvailable: available)
        }
        do {
            _ = try await store.apply(.addMembers(playlist.id, [item(a), item(b, available: false)], date), expectedEpoch: epoch)
            checks["mixedEligibilityRollsBackEveryMemberAndLocator"] = false
        } catch UserCollectionsError.unavailableForOrganization {
            checks["mixedEligibilityRollsBackEveryMemberAndLocator"] = try await store.snapshot() == state
        }
        state = try await store.apply(.addMembers(playlist.id, [item(a), item(b), item(a)], date), expectedEpoch: epoch)
        checks["memberDedupPreservesProviderIdentityAndInsertionOrder"] = state.members.map(\.reference) == [a,b] && state.members.map(\.position) == [0,1]
        let remote = WallpaperOrganizationItem(reference: synthetic, locator: WallpaperLocator(), isPublishedLocally: false, isAvailable: true)
        do {
            _ = try await store.apply(.setFavorite(remote, true, date), expectedEpoch: epoch)
            checks["remoteFavoriteCannotBypassDownloadRequirement"] = false
        } catch UserCollectionsError.unavailableForOrganization { checks["remoteFavoriteCannotBypassDownloadRequirement"] = try await store.snapshot() == state }
        _ = try await store.apply(.setFavorite(item(a), true, Date(timeIntervalSince1970: 50)), expectedEpoch: epoch)
        _ = try await store.apply(.setFavorite(item(b), true, date), expectedEpoch: epoch)
        let token = try await store.startHistorySession(expectedEpoch: epoch)
        _ = try await store.recordSuccessfulUse(a, locator: nil, token: token, sequence: 1, at: date)
        _ = try await store.recordSuccessfulUse(b, locator: nil, token: token, sequence: 2, at: Date(timeIntervalSince1970: 20))
        state = try await store.apply(.linkAlias(WallpaperReferenceAlias(alias: a, canonical: b, proof: .publishedDownload), Date(timeIntervalSince1970: 200)), expectedEpoch: epoch)
        checks["aliasMembershipMergeUpdatesModifiedTime"] = state.playlists.first(where: { $0.id == playlist.id })?.modifiedAt == Date(timeIntervalSince1970: 200)
        checks["lateAliasMergesMembershipAtEarliestPosition"] = state.members.count == 1 && state.members[0].reference == b && state.members[0].position == 0
        checks["lateAliasPreservesEarliestKnownFavorite"] = state.favorites.count == 1 && state.favorites[0].reference == b && state.favorites[0].favoritedAt == Date(timeIntervalSince1970: 50)
        checks["lateAliasPreservesLatestSuccessEvenWhenClockMovesBack"] = state.recent.count == 1 && state.recent[0].reference == b && state.recent[0].commitSequence == 2 && state.recent[0].lastSuccessfulUseAt == Date(timeIntervalSince1970: 20)
        checks["canonicalLocatorIsNotOverwrittenByBackingHint"] = state.locators.count == 1 && state.locators[0].reference == b
        state = try await store.apply(.linkAlias(WallpaperReferenceAlias(alias: a, canonical: b, proof: .publishedDownload), Date(timeIntervalSince1970: 300)), expectedEpoch: epoch)
        checks["duplicateAliasDoesNotChangePlaylistModificationTime"] = state.playlists.first(where: { $0.id == playlist.id })?.modifiedAt == Date(timeIntervalSince1970: 200)
        _ = try await store.apply(.linkAlias(WallpaperReferenceAlias(alias: synthetic, canonical: a, proof: .restoredSourceRecord), date), expectedEpoch: epoch)
        state = try await store.apply(.addMembers(playlist.id, [item(synthetic)], date), expectedEpoch: epoch)
        checks["aliasChainsDoNotCreateDuplicateMembers"] = state.members.count == 1 && state.members[0].reference == b
        let beforeCanonicalRepeat = state
        state = try await store.apply(.addMembers(playlist.id, [item(a), item(b)], date), expectedEpoch: epoch)
        checks["addingMultipleAliasesCannotDuplicateCanonicalIdentity"] = state.members == beforeCanonicalRepeat.members
            && state.playlists == beforeCanonicalRepeat.playlists
        state = try await store.apply(.setFavorite(item(a, available: false), false, date), expectedEpoch: epoch)
        checks["offlineExistingFavoriteCanBeRemovedByAlias"] = state.favorites.isEmpty
        for sequence in 3...53 {
            _ = try await store.recordSuccessfulUse(WallpaperReference(provider: .staticImageLibrary, sourceID: String(sequence)), locator: nil,
                token: token, sequence: UInt64(sequence), at: Date(timeIntervalSince1970: Double(100-sequence)))
        }
        state = try await store.snapshot()
        checks["recentIsBoundedToFiftyByCommitOrder"] = state.recent.count == 50 && state.recent.first?.reference.sourceID == "53" && state.recent.last?.reference.sourceID == "4"
        let duplicate = try await store.recordSuccessfulUse(a, locator: nil, token: token, sequence: 53, at: Date())
        let stale = try await store.recordSuccessfulUse(a, locator: nil, token: token, sequence: 2, at: Date())
        let afterDuplicate = try await store.snapshot()
        checks["duplicateAndLateSuccessAreNoOps"] = !duplicate && !stale && afterDuplicate == state
        let replacement = try await store.startHistorySession(expectedEpoch: epoch)
        let oldPublisher = try await store.recordSuccessfulUse(a, locator: nil, token: token, sequence: 54, at: Date())
        checks["replacementSubscriberRevokesOldMetadataPublisher"] = !oldPublisher
        _ = try await store.recordSuccessfulUse(a, locator: nil, token: replacement, sequence: 1, at: date)
        state = try await store.apply(.deletePlaylist(playlist.id), expectedEpoch: epoch)
        checks["deletePlaylistCascadesOnlyItsMembers"] = state.playlists.count == 1 && state.members.isEmpty && !state.recent.isEmpty
        let reopened = UserCollectionsStore(url: root.appendingPathComponent("relations.sqlite3"))
        checks["durableReopenMatchesThePublishedSnapshot"] = try await reopened.snapshot() == state
        let reset = try await reopened.reset(expectedEpoch: epoch)
        checks["resetRevokesEpochWithoutWritingMigrationMarker"] = reset.resetEpoch != epoch && reset.playlists.isEmpty && reset.recent.isEmpty && reset.aliases.isEmpty
        do {
            _ = try await store.apply(.createPlaylist(playlist), expectedEpoch: epoch)
            checks["otherConnectionCannotWriteUsingPreResetEpoch"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["otherConnectionCannotWriteUsingPreResetEpoch"] = true }
        do {
            _ = try await store.recordSuccessfulUse(a, locator: nil, token: replacement, sequence: 2, at: date)
            checks["resetRejectsLateHistory"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["resetRejectsLateHistory"] = true }
        let atomicStore = UserCollectionsStore(url: root.appendingPathComponent("atomic-batch.sqlite3"))
        let atomicStart = try await atomicStore.snapshot()
        do {
            _ = try await atomicStore.apply([.createPlaylist(playlist), .addMembers(UUID(), [item(a)], date)], expectedEpoch: atomicStart.resetEpoch)
            checks["failedCurrentBatchPublishesNeitherPlaylistNorMembers"] = false
        } catch UserCollectionsError.missingPlaylist {
            checks["failedCurrentBatchPublishesNeitherPlaylistNorMembers"] = try await atomicStore.snapshot() == atomicStart
        }
        let pair = try await atomicStore.apply([.createPlaylist(playlist), .createPlaylist(duplicateName)], expectedEpoch: atomicStart.resetEpoch)
        let order = [duplicateName.id, playlist.id]
        let removalDate = date.addingTimeInterval(60)
        let batch: [UserCollectionsCommand] = [
            .reorderPlaylists(order),
            .addMembers(playlist.id, [item(nfc), item(nfd), item(nfc), item(a), item(b)], date),
            .removeMembers(playlist.id, [nfc, a, nfc], removalDate)
        ]
        let batchURL = root.appendingPathComponent("atomic-batch.sqlite3")
        let reader = UserCollectionsStore(url: batchURL, allowCreate: false)
        var batchDB: OpaquePointer?
        precondition(sqlite3_open(batchURL.path, &batchDB) == SQLITE_OK)
        for (label, event) in [
            ("rank", "UPDATE OF sidebar_rank ON playlists WHEN NEW.sidebar_rank=1"),
            ("locator", "INSERT ON locators WHEN NEW.ref_key='\(nfd.storageKey)'"),
            ("add", "INSERT ON members WHEN NEW.position=1"),
            ("remove", "DELETE ON members WHEN OLD.position=2")
        ] {
            let trigger = "CREATE TRIGGER block_batch BEFORE \(event) BEGIN SELECT RAISE(ABORT,'blocked \(label)'); END"
            precondition(sqlite3_exec(batchDB, trigger, nil, nil, nil) == SQLITE_OK)
            let check = "secondRowFailureRollsBackWholeBatch_\(label)"
            do {
                _ = try await atomicStore.apply(batch, expectedEpoch: pair.resetEpoch)
                checks[check] = false
            } catch UserCollectionsError.database(let message) {
                let durable = try await reader.snapshot()
                checks[check] = message.contains("blocked \(label)") && durable == pair
            }
            precondition(sqlite3_exec(batchDB, "DROP TRIGGER block_batch", nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(batchDB)
        let committed = try await atomicStore.apply(batch, expectedEpoch: pair.resetEpoch)
        let durableBatch = try await reader.snapshot()
        checks["retryRebindsRanksAndDistinctKeysAndCommitsOnce"] = committed == durableBatch && committed.revision == pair.revision + 1
            && committed.playlists.map(\.id) == order && committed.playlists.map(\.sidebarRank) == [0, 1]
            && committed.playlists.map(\.modifiedAt) == [date, removalDate] && committed.members.map(\.reference) == [nfd, b]
            && committed.members.map(\.position) == [0, 1] && committed.members.map(\.addedAt) == [date, date]
        // Repeated input must see a new alias written after the first insert, not a cached answer.
        let liveURL = root.appendingPathComponent("live-lookup.sqlite3")
        let live = UserCollectionsStore(url: liveURL)
        let liveStart = try await live.snapshot()
        var liveDB: OpaquePointer?
        precondition(sqlite3_open(liveURL.path, &liveDB) == SQLITE_OK)
        let redirect = """
            CREATE TRIGGER redirect AFTER INSERT ON members WHEN NEW.position=0 BEGIN
                INSERT INTO aliases VALUES('\(a.storageKey)','\(b.storageKey)','publishedDownload');
            END
            """
        precondition(sqlite3_exec(liveDB, redirect, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(liveDB)
        let secondHint = WallpaperOrganizationItem(reference: a, locator: .init(), isPublishedLocally: true, isAvailable: true)
        let redirected = try await live.apply([.createPlaylist(playlist), .addMembers(playlist.id, [item(a), secondHint, item(b)], date)],
                                              expectedEpoch: liveStart.resetEpoch)
        checks["repeatedKeySeesAnAliasAddedDuringTheBatch"] = redirected.members.map(\.reference) == [a, b]
            && redirected.locators.first { $0.reference == b }?.locator == secondHint.locator
        checks.merge(try await referenceWrites(root: root, a: a, b: b, date: date)) { _, second in second }
        let concurrent = UserCollectionsStore(url: root.appendingPathComponent("concurrent.sqlite3"))
        let concurrentEpoch = try await concurrent.snapshot().resetEpoch
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<40 {
                group.addTask {
                    let s = try await concurrent.apply(.createPlaylist(WallpaperPlaylist(name: "\(i)", sidebarRank: i)), expectedEpoch: concurrentEpoch)
                    return s.revision == Int64(s.playlists.count)
                }
            }
            var consistent = true
            for try await value in group { consistent = consistent && value }
            let afterConcurrent = try await concurrent.snapshot()
            checks["concurrentCommandsReturnTheirOwnConsistentRevision"] = consistent && afterConcurrent.playlists.count == 40
        }
        let edits = UserCollectionsStore(url: root.appendingPathComponent("edits.sqlite3"))
        let editsEpoch = try await edits.snapshot().resetEpoch
        let t0 = Date(timeIntervalSince1970: 10)
        let t1 = Date(timeIntervalSince1970: 20)
        let t2 = Date(timeIntervalSince1970: 30)
        let t3 = Date(timeIntervalSince1970: 40)
        let named = WallpaperPlaylist(name: "左\u{0000}右", createdAt: t0, sidebarRank: 0)
        var edited = try await edits.apply(.createPlaylist(named), expectedEpoch: editsEpoch)
        checks["embeddedNULInNameIsPreservedRatherThanRejectedOrTruncated"] = edited.playlists[0].name == named.name
        let namedMetadata = edited.playlists[0].metadata
        var renamedMetadata = namedMetadata; renamedMetadata.name = "新\u{0000}名字"
        edited = try await edits.apply(.editPlaylistMetadata(id: named.id, expected: namedMetadata,
            replacement: renamedMetadata, coverAsset: nil, at: t1), expectedEpoch: editsEpoch)
        let reopenedNames = UserCollectionsStore(url: root.appendingPathComponent("edits.sqlite3"), allowCreate: false)
        let nameSnapshot = try await reopenedNames.snapshot()
        checks["renamedNULSurvivesDurableReopen"] = nameSnapshot.playlists[0].name == "新\u{0000}名字"
        edited = try await edits.apply(.addMembers(named.id, [item(a),item(b)], t1), expectedEpoch: editsEpoch)
        checks["memberInsertionUpdatesPlaylistModificationTime"] = edited.playlists[0].modifiedAt == t1
        let beforeRepeat = edited.members
        edited = try await edits.apply(.addMembers(named.id, [item(a)], t2), expectedEpoch: editsEpoch)
        checks["duplicateInsertionPreservesModificationAndAddedTimes"] = edited.playlists[0].modifiedAt == t1 && edited.members == beforeRepeat
        edited = try await edits.apply([.removeMembers(named.id, [a], t2), .addMembers(named.id, [item(a)], t2)], expectedEpoch: editsEpoch)
        checks["removeAndAppendPreservePersistedMemberOrderAndModificationTime"] = edited.playlists[0].modifiedAt == t2
            && edited.members.map(\.reference) == [b,a] && edited.members.map(\.position) == [0,1]
        edited = try await edits.apply(.removeMembers(named.id, [a], t3), expectedEpoch: editsEpoch)
        checks["removalUpdatesModificationTimeAndKeepsSurvivorPosition"] = edited.playlists[0].modifiedAt == t3 && edited.members.map(\.reference) == [b] && edited.members[0].position == 0
        let beforeRenumber = try await edits.apply(.addMembers(named.id, [item(a), item(nfc), item(nfd)], t3), expectedEpoch: editsEpoch)
        var renumberDB: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent("edits.sqlite3").path, &renumberDB) == SQLITE_OK)
        let failSecond = """
            CREATE TRIGGER stop_renumber BEFORE UPDATE OF position ON members WHEN NEW.position=1
            BEGIN SELECT RAISE(ABORT,'renumber blocked'); END
            """
        precondition(sqlite3_exec(renumberDB, failSecond, nil, nil, nil) == SQLITE_OK)
        do {
            _ = try await edits.apply(.removeMembers(named.id, [b], t3), expectedEpoch: editsEpoch)
            checks["secondPositionUpdateFailureRollsBackRemovalAndFirstUpdate"] = false
        } catch UserCollectionsError.database(let message) {
            let durable = try await reopenedNames.snapshot()
            checks["secondPositionUpdateFailureRollsBackRemovalAndFirstUpdate"] = message.contains("renumber blocked") && durable == beforeRenumber
        }
        precondition(sqlite3_exec(renumberDB, "DROP TRIGGER stop_renumber", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(renumberDB)
        let retried = try await edits.apply(.removeMembers(named.id, [b], t3), expectedEpoch: editsEpoch)
        checks["positionRetryRebindsEachOpaqueKeyInOrder"] = retried.members.map(\.reference) == [a, nfc, nfd]
            && retried.members.map(\.position) == [0, 1, 2] && retried.revision == beforeRenumber.revision + 1
        let aliasStore = UserCollectionsStore(url: root.appendingPathComponent("alias-members.sqlite3"))
        let aliasEpoch = try await aliasStore.snapshot().resetEpoch
        let x = WallpaperReference(provider: .videoLibrary, sourceID: "x")
        _ = try await aliasStore.apply([.createPlaylist(playlist),
            .addMembers(playlist.id, [item(b)], t1), .addMembers(playlist.id, [item(x)], t2),
            .addMembers(playlist.id, [item(a)], t0)], expectedEpoch: aliasEpoch)
        let canonical = try await aliasStore.apply(.linkAlias(.init(alias: a, canonical: b, proof: .publishedDownload), t3), expectedEpoch: aliasEpoch)
        checks["currentAliasMergesEarliestPositionAndAddedTime"] = canonical.members.map(\.reference) == [b,x]
            && canonical.members[0].addedAt == t0
        let emptyURL = root.appendingPathComponent("empty-existing.sqlite3")
        try Data().write(to: emptyURL)
        do {
            _ = try await UserCollectionsStore(url: emptyURL, allowCreate: false).snapshot()
            checks["existingEmptyFinalIsNotInitializedOrOverwritten"] = false
        } catch { checks["existingEmptyFinalIsNotInitializedOrOverwritten"] = try Data(contentsOf: emptyURL).isEmpty }
        let absent = root.appendingPathComponent("does-not-exist.sqlite3")
        do {
            _ = try await UserCollectionsStore(url: absent, allowCreate: false).snapshot()
            checks["existingOnlyOpenDoesNotCreateAbsentFile"] = false
        } catch { checks["existingOnlyOpenDoesNotCreateAbsentFile"] = !FileManager.default.fileExists(atPath: absent.path) }
        let unicodeAlias = UserCollectionsStore(url: root.appendingPathComponent("unicode.sqlite3"))
        let unicodeEpoch = try await unicodeAlias.snapshot().resetEpoch
        _ = try await unicodeAlias.apply(.linkAlias(WallpaperReferenceAlias(alias: nfc, canonical: a, proof: .publishedDownload), date), expectedEpoch: unicodeEpoch)
        _ = try await unicodeAlias.apply(.linkAlias(WallpaperReferenceAlias(alias: nfd, canonical: b, proof: .publishedDownload), date), expectedEpoch: unicodeEpoch)
        let unicodeReopened = UserCollectionsStore(url: root.appendingPathComponent("unicode.sqlite3"), allowCreate: false)
        let unicodeState = try await unicodeReopened.snapshot()
        checks["unicodeDistinctAliasesReopenWithoutDictionaryTrap"] = unicodeState.aliases.count == 2 && Set(unicodeState.aliases.map(\.alias)).count == 2
        let groupsURL = root.appendingPathComponent("member-groups.sqlite3")
        let groups = UserCollectionsStore(url: groupsURL)
        let groupEpoch = try await groups.snapshot().resetEpoch
        let grouped = try await groups.apply([.createPlaylist(playlist), .createPlaylist(duplicateName),
            .addMembers(playlist.id, [item(a), item(b)], date),
            .addMembers(duplicateName.id, [item(b), item(a)], date)], expectedEpoch: groupEpoch)
        let ids = [playlist.id, duplicateName.id].sorted { $0.uuidString < $1.uuidString }
        checks["adjacentMemberRowsRespectPlaylistBoundaries"] = grouped.members.map(\.playlistID) == [ids[0], ids[0], ids[1], ids[1]]
            && grouped.members.filter { $0.playlistID == duplicateName.id }.map(\.reference) == [b, a]
        var groupDB: OpaquePointer?
        precondition(sqlite3_open(groupsURL.path, &groupDB) == SQLITE_OK)
        let brokenID = ids[1].uuidString.dropLast() + "Z"
        let breakLastRow = "PRAGMA foreign_keys=OFF; UPDATE members SET playlist_id='\(brokenID)' WHERE playlist_id='\(ids[1].uuidString)' AND position=1"
        precondition(sqlite3_exec(groupDB, breakLastRow, nil, nil, nil) == SQLITE_OK && sqlite3_changes(groupDB) == 1)
        sqlite3_close(groupDB)
        do {
            _ = try await groups.snapshot()
            checks["invalidMemberPlaylistAfterValidRowsIsRejected"] = false
        } catch UserCollectionsError.corruptData("member playlist") { checks["invalidMemberPlaylistAfterValidRowsIsRejected"] = true }
        let locatorURL = root.appendingPathComponent("locator-decode.sqlite3")
        let locatorStore = UserCollectionsStore(url: locatorURL)
        let locatorEpoch = try await locatorStore.snapshot().resetEpoch
        let firstLocator = WallpaperOrganizationItem(reference: a, locator: .init(path: "/offline/a", mediaKind: .video),
            isPublishedLocally: true, isAvailable: true)
        let lastLocator = WallpaperOrganizationItem(reference: b, locator: .init(path: "/offline/b", titleHint: "封面", mediaKind: .image),
            isPublishedLocally: true, isAvailable: true)
        let originalLocators = try await locatorStore.apply([.setFavorite(firstLocator, true, date),
            .setFavorite(lastLocator, true, date)], expectedEpoch: locatorEpoch)
        var locatorDB: OpaquePointer?
        precondition(sqlite3_open(locatorURL.path, &locatorDB) == SQLITE_OK)
        defer { sqlite3_close(locatorDB) }
        let corruptLocator = "UPDATE locators SET payload=x'313233' WHERE ref_key='\(a.storageKey)'"
        precondition(sqlite3_exec(locatorDB, corruptLocator, nil, nil, nil) == SQLITE_OK && sqlite3_changes(locatorDB) == 1)
        do {
            _ = try await locatorStore.snapshot()
            checks["corrupt-locator-after-valid-row-rejects-the-whole-snapshot"] = false
        } catch UserCollectionsError.corruptData("locator payload") {
            checks["corrupt-locator-after-valid-row-rejects-the-whole-snapshot"] = true
        }
        let repairedPayload = try JSONEncoder().encode(firstLocator.locator).map { String(format: "%02x", $0) }.joined()
        let restore = "UPDATE locators SET payload=x'\(repairedPayload)' WHERE ref_key='\(a.storageKey)'"
        precondition(sqlite3_exec(locatorDB, restore, nil, nil, nil) == SQLITE_OK && sqlite3_changes(locatorDB) == 1)
        checks["repaired-locator-snapshot-restores-original-fields-on-the-same-store"] =
            try await locatorStore.snapshot() == originalLocators
            && originalLocators.locators.map(\.reference) == [b, a]
        let cycleURL = root.appendingPathComponent("cycle.sqlite3")
        let cycleStore = UserCollectionsStore(url: cycleURL)
        _ = try await cycleStore.snapshot()
        var cycleDB: OpaquePointer?
        precondition(sqlite3_open(cycleURL.path, &cycleDB) == SQLITE_OK)
        for (source, target) in [(nfc, a), (nfd, a), (a, b)] {
            let sql = "INSERT INTO aliases VALUES('\(source.storageKey)','\(target.storageKey)','publishedDownload')"
            precondition(sqlite3_exec(cycleDB, sql, nil, nil, nil) == SQLITE_OK)
        }
        let shared = try await cycleStore.snapshot()
        let edges = Dictionary(uniqueKeysWithValues: shared.aliases.map { ($0.alias, $0.canonical) })
        checks["distinctAliasBranchesMayShareAValidatedTail"] = edges == [nfc: a, nfd: a, a: b]
        let cycleSQL = "INSERT INTO aliases VALUES('\(b.storageKey)','\(a.storageKey)','publishedDownload')"
        precondition(sqlite3_exec(cycleDB, cycleSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(cycleDB)
        do {
            _ = try await cycleStore.snapshot()
            checks["snapshotRejectsAliasCycleBeforePublishingValues"] = false
        } catch UserCollectionsError.corruptData("alias cycle") { checks["snapshotRejectsAliasCycleBeforePublishingValues"] = true }
        let previous = root.appendingPathComponent("schema1.sqlite3")
        var previousDB: OpaquePointer?
        precondition(sqlite3_open(previous.path, &previousDB) == SQLITE_OK)
        precondition(sqlite3_exec(previousDB, "CREATE TABLE keep(value TEXT); INSERT INTO keep VALUES('retain'); PRAGMA user_version=1", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(previousDB)
        let previousBytes = try Data(contentsOf: previous)
        do {
            _ = try await UserCollectionsStore(url: previous).snapshot()
            checks["schema1IsRejectedWithoutRewritingOriginalDatabase"] = false
        } catch UserCollectionsError.unsupportedSchema(1) {
            checks["schema1IsRejectedWithoutRewritingOriginalDatabase"] = try Data(contentsOf: previous) == previousBytes
        }
        let future = root.appendingPathComponent("future.sqlite3")
        var db: OpaquePointer?
        sqlite3_open(future.path, &db)
        sqlite3_exec(db, "CREATE TABLE keep(value TEXT); INSERT INTO keep VALUES('retain'); PRAGMA user_version=999", nil, nil, nil)
        sqlite3_close(db)
        let bytes = try Data(contentsOf: future)
        do {
            _ = try await UserCollectionsStore(url: future).snapshot()
            checks["unknownSchemaDoesNotOverwriteOriginalDatabase"] = false
        } catch UserCollectionsError.unsupportedSchema(999) { checks["unknownSchemaDoesNotOverwriteOriginalDatabase"] = try Data(contentsOf: future) == bytes }
        let repeatedURL = root.appendingPathComponent("repeated-members.sqlite3")
        let repeatedStore = UserCollectionsStore(url: repeatedURL)
        let repeatedEpoch = try await repeatedStore.snapshot().resetEpoch
        let repeatedList = WallpaperPlaylist(id: UUID(uuidString: "0E729DC9-D6BB-4CE2-AD28-30928B10F798")!,
            name: "Repeated owner", createdAt: date, sidebarRank: 0)
        let otherList = WallpaperPlaylist(id: UUID(uuidString: "AAA9989D-D6BB-4CE2-AD28-30928B10F799")!,
            name: "Next owner", createdAt: date, sidebarRank: 1)
        let saved = try await repeatedStore.apply([.createPlaylist(repeatedList), .createPlaylist(otherList),
            .addMembers(repeatedList.id, [firstLocator, lastLocator], date),
            .addMembers(otherList.id, [firstLocator], date)], expectedEpoch: repeatedEpoch)
        var repeatedDB: OpaquePointer?
        precondition(sqlite3_open(repeatedURL.path, &repeatedDB) == SQLITE_OK)
        defer { sqlite3_close(repeatedDB) }
        let updateMember = "UPDATE members SET playlist_id="
        let lastMember = " WHERE ref_key='\(b.storageKey)' AND position=1"
        let idBytes = Data(repeatedList.id.uuidString.utf8)
        func hexText(_ data: Data) -> String {
            "CAST(x'" + data.map { String(format: "%02x", $0) }.joined() + "' AS TEXT)"
        }
        var invalidBytes = idBytes; invalidBytes.append(0xFF)
        precondition(sqlite3_exec(repeatedDB, updateMember + hexText(invalidBytes) + lastMember, nil, nil, nil) == SQLITE_OK)
        do {
            _ = try await repeatedStore.snapshot()
            checks["member-after-byte-identical-group-still-rejects-invalid-utf8"] = false
        } catch UserCollectionsError.corruptData("invalid UTF-8 text") {
            checks["member-after-byte-identical-group-still-rejects-invalid-utf8"] = true
        }
        let trailingNull = idBytes + Data([0])
        precondition(sqlite3_exec(repeatedDB, updateMember + hexText(trailingNull) + lastMember, nil, nil, nil) == SQLITE_OK)
        let expectedTrailing = UUID(uuidString: String(decoding: trailingNull, as: UTF8.self))
        do {
            let reread = try await repeatedStore.snapshot()
            checks["nonidentical-length-member-owner-reaches-the-original-uuid-parser"] =
                expectedTrailing == repeatedList.id && reread == saved
        } catch UserCollectionsError.corruptData("member playlist") {
            checks["nonidentical-length-member-owner-reaches-the-original-uuid-parser"] = expectedTrailing == nil
        }
        precondition(sqlite3_exec(repeatedDB, updateMember + hexText(idBytes) + lastMember, nil, nil, nil) == SQLITE_OK)
        checks["unchanged-member-owners-restore-ordered-snapshot-after-a-rejected-read"] =
            try await repeatedStore.snapshot() == saved
            && saved.members.map(\.playlistID) == [repeatedList.id, repeatedList.id, otherList.id]
        let corrupt = root.appendingPathComponent("corrupt.sqlite3")
        try Data("invalid database".utf8).write(to: corrupt)
        do {
            _ = try await UserCollectionsStore(url: corrupt).snapshot()
            checks["corruptDatabaseIsNotReinterpretedAsEmpty"] = false
        } catch { checks["corruptDatabaseIsNotReinterpretedAsEmpty"] = try Data(contentsOf: corrupt) == Data("invalid database".utf8) }
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
    static func referenceWrites(root: URL, a: WallpaperReference, b: WallpaperReference, date: Date) async throws -> [String: Bool] {
        var checks: [String: Bool] = [:]
        let keyURL = root.appendingPathComponent("reference-writes.sqlite3")
        let keys = UserCollectionsStore(url: keyURL)
        let keyStart = try await keys.snapshot()
        let keyToken = try await keys.startHistorySession(expectedEpoch: keyStart.resetEpoch)
        _ = try await keys.recordSuccessfulUse(a, locator: nil, token: keyToken, sequence: 1, at: date)
        _ = try await keys.recordSuccessfulUse(b, locator: nil, token: keyToken, sequence: 2, at: date)
        var keyDB: OpaquePointer?
        precondition(sqlite3_open(keyURL.path, &keyDB) == SQLITE_OK)
        defer { sqlite3_close(keyDB) }
        func keySQL(_ statement: String) {
            precondition(sqlite3_exec(keyDB, statement, nil, nil, nil) == SQLITE_OK)
        }
        for (index, entry) in [
            (UserCollectionsCommand.removeRecent([a, a]), "recent", "DELETE", "OLD"),
            (.setLibraryExcluded([a, a], true), "library_exclusions", "INSERT", "NEW")
        ].enumerated() {
            let (command, table, action, row) = entry
            // First write changes the exact lookup for the duplicate second input.
            keySQL("CREATE TRIGGER redirect_key AFTER \(action) ON \(table) WHEN \(row).ref_key='\(a.storageKey)' BEGIN INSERT INTO aliases VALUES('\(a.storageKey)','\(b.storageKey)','publishedDownload'); END")
            keySQL("CREATE TRIGGER fail_second BEFORE \(action) ON \(table) WHEN \(row).ref_key='\(b.storageKey)' BEGIN SELECT RAISE(ABORT,'blocked after redirect'); END")
            let before = try await keys.snapshot()
            do {
                _ = try await keys.apply(command, expectedEpoch: before.resetEpoch)
                checks["live-key-write-rolls-back-an-earlier-write-and-alias-\(index)"] = false
            } catch UserCollectionsError.database(let message) {
                let durable = try await UserCollectionsStore(url: keyURL, allowCreate: false).snapshot()
                checks["live-key-write-rolls-back-an-earlier-write-and-alias-\(index)"] =
                    message.contains("blocked after redirect") && durable == before
            }
            keySQL("DROP TRIGGER fail_second")
            let result = try await keys.apply(command, expectedEpoch: before.resetEpoch)
            checks["live-key-write-rebinds-duplicate-after-trigger-redirect-\(index)"] =
                result.revision == before.revision + 1 && result.aliases.count == 1
                && (index == 0 ? result.recent.isEmpty : Set(result.excludedLibraryReferences.map(\.reference)) == [a,b])
            keySQL("DROP TRIGGER redirect_key")
            keySQL("DELETE FROM aliases")
        }

        // Import completion may carry one valid hide revision and one nil
        // receipt captured before another wallpaper was hidden.
        let list = WallpaperPlaylist(name: "Imported", createdAt: date, sidebarRank: 0)
        let beforeImport = try await keys.apply(.createPlaylist(list), expectedEpoch: keyStart.resetEpoch)
        let hides = Dictionary(uniqueKeysWithValues: beforeImport.excludedLibraryReferences.map { ($0.reference, $0.revision) })
        guard let aRevision = hides[a], let bRevision = hides[b] else {
            throw UserCollectionsError.corruptData("fixture import hide receipts")
        }
        let ordered = [b, a].map { WallpaperOrganizationItem(reference: $0, locator: .init(),
            isPublishedLocally: true, isAvailable: true) }
        let importCommands: [UserCollectionsCommand] = [
            .clearLibraryExclusion(b, expectedRevision: nil),
            .clearLibraryExclusion(a, expectedRevision: aRevision),
            .addMembers(list.id, ordered, date)
        ]

        keySQL("UPDATE library_exclusions SET revision=0 WHERE ref_key='\(b.storageKey)'")
        var rejected = false
        do {
            _ = try await keys.apply(importCommands, expectedEpoch: keyStart.resetEpoch)
        } catch UserCollectionsError.corruptData("exclusion revision") { rejected = true }
        keySQL("UPDATE library_exclusions SET revision=\(bRevision) WHERE ref_key='\(b.storageKey)'")
        let reopened = UserCollectionsStore(url: keyURL, allowCreate: false)
        checks["corrupt-exclusion-in-import-keeps-entire-transaction-from-durable-storage"] =
            try await reopened.snapshot() == beforeImport && rejected

        let imported = try await keys.apply(importCommands, expectedEpoch: keyStart.resetEpoch)
        checks["mixed-import-clear-receipts-preserve-late-hide-and-commit-ordered-members-once"] =
            imported.revision == beforeImport.revision + 1
            && imported.excludedLibraryReferences == [.init(reference: b, revision: bRevision)]
            && imported.members.map(\.reference) == [b, a] && imported.members.map(\.position) == [0, 1]
            && imported.locators.count == 2
        return checks
    }

}
