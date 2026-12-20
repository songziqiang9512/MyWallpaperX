import Foundation
import SQLite3

@main struct LibraryPersonalSettingsStoreHarness {
    static func sql(_ url: URL, _ text: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, text, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "FixtureSQL", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
        }
    }
    static func item(_ ref: WallpaperReference) -> WallpaperOrganizationItem {
        .init(reference: ref, locator: .init(path: "/offline/\(ref.storageKey)", mediaKind: .video), isPublishedLocally: true, isAvailable: true)
    }
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let date = Date(timeIntervalSince1970: 100)
        let a = WallpaperReference(provider: .videoLibrary, sourceID: "42")
        let b = WallpaperReference(provider: .steamWorkshop, sourceID: "42")
        let c = WallpaperReference(provider: .staticImageLibrary, sourceID: "offline")
        let alias = WallpaperReference(provider: .videoLibrary, sourceID: "backing")
        var checks: [String: Bool] = [:]
        let url = root.appendingPathComponent("profile.sqlite")
        let store = UserCollectionsStore(url: url)
        var state = try await store.snapshot(); let epoch = state.resetEpoch
        let first = WallpaperPlaylist(name: "Original", createdAt: date, sidebarRank: 0)
        let untouched = WallpaperPlaylist(name: "Duplicate name", createdAt: date, sidebarRank: 1)
        state = try await store.apply([.createPlaylist(first), .createPlaylist(untouched), .addMembers(first.id, [item(a), item(b)], date),
            .setFavorite(item(a), true, date), .setFavorite(item(b), true, date),
            .linkAlias(.init(alias: alias, canonical: b, proof: .publishedDownload), date)], expectedEpoch: epoch)
        let token = try await store.startHistorySession(expectedEpoch: epoch)
        _ = try await store.recordSuccessfulUse(a, locator: nil, token: token, sequence: 1, at: date)
        let before = try await store.snapshot()
        let imported = WallpaperPlaylist(id: first.id, name: "Duplicate name", createdAt: date, modifiedAt: date.addingTimeInterval(5), sidebarRank: 2)
        let sameNameNewID = WallpaperPlaylist(name: "Duplicate name", createdAt: date, sidebarRank: 3)
        var payload = LibraryCollectionsPersonalSettingsImport(
            playlists: [imported, sameNameNewID],
            members: [.init(playlistID: first.id, reference: b, position: 0, addedAt: date),
                      .init(playlistID: first.id, reference: c, position: 1, addedAt: date),
                      .init(playlistID: first.id, reference: alias, position: 2, addedAt: date)],
            favoriteStates: [.init(reference: alias, isFavorite: false), .init(reference: c, isFavorite: true)],
            locators: [.init(reference: c, locator: .init(path: "/missing/photo.heic", titleHint: "Offline", mediaKind: .image))])
        let command = UUID()
        state = try await store.applyPersonalSettings(payload, commandID: command, expectedOrganization: before.organizationState, expectedEpoch: epoch)
        checks["profile-upserts-by-uuid-and-retains-same-name-independent-playlists"] = state.playlists.count == 3
            && state.playlists.contains(untouched) && state.playlists.contains(imported) && state.playlists.contains(sameNameNewID)
        checks["profile-keeps-existing-member-order-and-appends-only-new-canonical-references"] = state.members.filter { $0.playlistID == first.id }.map(\.reference) == [a,b,c]
        checks["explicit-false-clears-only-its-canonical-favorite-and-missing-state-is-preserved"] = Set(state.favorites.map(\.reference)) == [a,c]
        checks["explicit-offline-restore-keeps-locator-without-downloading-or-file-admission"] = state.locators.first { $0.reference == c }?.locator.path == "/missing/photo.heic"
        checks["profile-never-replaces-recent-or-identity-aliases"] = state.recent == before.recent && state.aliases == before.aliases
        let laterMetadata = state.playlists.first { $0.id == first.id }!.metadata
        var laterReplacement = laterMetadata; laterReplacement.name = "Later user edit"
        let later = try await store.apply(.editPlaylistMetadata(id: first.id, expected: laterMetadata,
            replacement: laterReplacement, coverAsset: nil, at: date), expectedEpoch: epoch)
        let replay = try await store.applyPersonalSettings(payload, commandID: command, expectedOrganization: before.organizationState, expectedEpoch: epoch)
        checks["repeating-committed-profile-command-preserves-later-edits-and-revision"] = replay == later
        payload.favoriteStates = []
        do {
            _ = try await store.applyPersonalSettings(payload, commandID: command, expectedOrganization: later.organizationState, expectedEpoch: epoch)
            checks["same-command-id-cannot-be-reused-with-a-different-payload"] = false
        } catch UserCollectionsError.personalSettingsConflict { checks["same-command-id-cannot-be-reused-with-a-different-payload"] = try await store.snapshot() == later }
        do {
            _ = try await store.applyPersonalSettings(payload, commandID: UUID(), expectedOrganization: before.organizationState, expectedEpoch: epoch)
            checks["profile-recovery-never-overwrites-an-intervening-organization-edit"] = false
        } catch UserCollectionsError.organizationConflict { checks["profile-recovery-never-overwrites-an-intervening-organization-edit"] = try await store.snapshot() == later }
        let explicitMetadata = WallpaperPlaylist(id: first.id, name: "Current profile metadata", createdAt: date.addingTimeInterval(240),
            modifiedAt: date.addingTimeInterval(250), sidebarRank: 0)
        state = try await store.applyPersonalSettings(.init(playlists: [explicitMetadata]), commandID: UUID(),
            expectedOrganization: replay.organizationState, expectedEpoch: epoch)
        checks["current-profile-same-uuid-applies-explicit-imported-metadata"] = state.playlists.first { $0.id == first.id } == explicitMetadata
        let rollbackPlaylist = WallpaperPlaylist(name: "Rollback", createdAt: date, sidebarRank: 6)
        let failing = LibraryCollectionsPersonalSettingsImport(playlists: [rollbackPlaylist],
            members: [.init(playlistID: rollbackPlaylist.id, reference: a, position: 0, addedAt: date),
                      .init(playlistID: rollbackPlaylist.id, reference: c, position: 0, addedAt: date)],
            favoriteStates: [.init(reference: b, isFavorite: true)],
            locators: [.init(reference: b, locator: .init(path: "/earlier")),
                       .init(reference: c, locator: .init(path: "/new/景", titleHint: "third")),
                       .init(reference: alias, locator: .init())])
        let failureCommand = UUID(), priorFailure = state
        let independent = UserCollectionsStore(url: url, allowCreate: false)
        for (table, condition) in [("locators", "NEW.ref_key='\(c.storageKey)'"), ("members", "NEW.position=1")] {
            try sql(url, "CREATE TRIGGER profile_fail BEFORE INSERT ON \(table) WHEN \(condition) BEGIN SELECT RAISE(ABORT,'blocked \(table)'); END")
            let check = "profile-second-\(table)-write-rolls-back-across-connections"
            do {
                _ = try await store.applyPersonalSettings(failing, commandID: failureCommand, expectedOrganization: state.organizationState, expectedEpoch: epoch)
                checks[check] = false
            } catch UserCollectionsError.database(let message) {
                let visible = try await independent.snapshot()
                checks[check] = visible == priorFailure && message.contains("blocked \(table)")
            }
            try sql(url, "DROP TRIGGER profile_fail")
        }
        try sql(url, "CREATE TRIGGER profile_fail BEFORE INSERT ON favorites BEGIN SELECT RAISE(ABORT,'controlled profile failure'); END")
        do {
            _ = try await store.applyPersonalSettings(failing, commandID: failureCommand, expectedOrganization: state.organizationState, expectedEpoch: epoch)
            checks["profile-sql-failure-rolls-back-rows-and-command-marker"] = false
        } catch { checks["profile-sql-failure-rolls-back-rows-and-command-marker"] = try await store.snapshot() == priorFailure }
        try sql(url, "DROP TRIGGER profile_fail")
        state = try await store.applyPersonalSettings(failing, commandID: failureCommand, expectedOrganization: state.organizationState, expectedEpoch: epoch)
        checks["failed-profile-command-can-retry-and-commit-once"] = state.playlists.contains { $0.id == rollbackPlaylist.id }
        let durableProfile = try await independent.snapshot()
        checks["profile-last-canonical-locator-overrides-and-clears-old-optional-fields"] = state == durableProfile
            && state.revision == priorFailure.revision + 1 && state.locators.first { $0.reference == b }?.locator == WallpaperLocator()
            && state.locators.first { $0.reference == c }?.locator == WallpaperLocator(path: "/new/景", titleHint: "third")
        checks["profile-member-positions-roll-back-and-restart-on-the-same-command-retry"] = state.members.filter { $0.playlistID == rollbackPlaylist.id }.map(\.reference) == [a,c]
            && state.members.filter { $0.playlistID == rollbackPlaylist.id }.map(\.position) == [0,1]
        checks["profile-member-existence-is-read-per-row-and-failure-rolls-back"] =
            try await livePlaylistCheck(url: url, store: store, independent: independent, state: state, a: a, b: b, date: date)
        let chains = UserCollectionsStore(url: root.appendingPathComponent("profile-alias-chains.sqlite3"))
        let chainStart = try await chains.snapshot()
        let chainRefs = (0..<170).map { WallpaperReference(provider: .staticImageLibrary, sourceID: "chain:\($0)") }
        let chain = zip(chainRefs, chainRefs.dropFirst()).map {
            WallpaperReferenceAlias(alias: $0, canonical: $1, proof: .restoredSourceRecord)
        }
        let accepted = LibraryCollectionsPersonalSettingsImport(aliases: Array(chain.reversed()))
        let chainApplied = try await chains.applyPersonalSettings(accepted, commandID: UUID(),
            expectedOrganization: chainStart.organizationState, expectedEpoch: chainStart.resetEpoch)
        checks["profile-long-chain-attaches-every-alias-to-the-original-leaf"] =
            chainApplied.aliases.count == chain.count && chainApplied.aliases.allSatisfy { $0.canonical == chainRefs.last }
        let cycle = LibraryCollectionsPersonalSettingsImport(aliases: [
            .init(alias: chainRefs.last!, canonical: chainRefs[0], proof: .restoredSourceRecord)])
        do {
            _ = try await chains.applyPersonalSettings(cycle, commandID: UUID(),
                expectedOrganization: chainApplied.organizationState, expectedEpoch: chainStart.resetEpoch)
            checks["profile-indirect-chain-cycle-does-not-rewrite-any-prior-alias"] = false
        } catch UserCollectionsError.corruptData("alias cycle") {
            checks["profile-indirect-chain-cycle-does-not-rewrite-any-prior-alias"] = try await chains.snapshot() == chainApplied
        }
        let aliasSafetyBefore = state
        let redirect = LibraryCollectionsPersonalSettingsImport(aliases: [.init(alias: b, canonical: a, proof: .restoredSourceRecord)])
        do {
            _ = try await store.applyPersonalSettings(redirect, commandID: UUID(), expectedOrganization: state.organizationState, expectedEpoch: epoch)
            checks["old-backup-cannot-indirectly-redirect-a-later-canonical-alias"] = false
        } catch UserCollectionsError.personalSettingsConflict { checks["old-backup-cannot-indirectly-redirect-a-later-canonical-alias"] = try await store.snapshot() == aliasSafetyBefore }
        let reverseCycle = LibraryCollectionsPersonalSettingsImport(aliases: [.init(alias: b, canonical: alias, proof: .restoredSourceRecord)])
        do {
            _ = try await store.applyPersonalSettings(reverseCycle, commandID: UUID(), expectedOrganization: state.organizationState, expectedEpoch: epoch)
            checks["backward-backup-alias-cycle-is-rejected-without-changing-current-provenance"] = false
        } catch { checks["backward-backup-alias-cycle-is-rejected-without-changing-current-provenance"] = try await store.snapshot() == aliasSafetyBefore }
        let undoBefore = state.organizationState
        state = try await store.apply(.deletePlaylist(first.id), expectedEpoch: epoch)
        let undoExpected = state.organizationState
        _ = try await store.recordSuccessfulUse(b, locator: .init(path: "/new-hint", mediaKind: .scene), token: token, sequence: 2, at: date)
        let historyAndHints = try await store.snapshot()
        state = try await store.apply(.restoreOrganization(expected: undoExpected, replacement: undoBefore), expectedEpoch: epoch)
        checks["organization-undo-restores-uuid-manual-order-and-offline-relations-despite-new-playback"] = state.organizationState == undoBefore
        checks["organization-undo-preserves-current-history-locators-and-aliases"] = state.recent == historyAndHints.recent && state.locators == historyAndHints.locators && state.aliases == historyAndHints.aliases
        let newerMetadata = state.playlists.first { $0.id == first.id }!.metadata
        var newerReplacement = newerMetadata; newerReplacement.name = "Newer edit"
        let wrong = try await store.apply(.editPlaylistMetadata(id: first.id, expected: newerMetadata,
            replacement: newerReplacement, coverAsset: nil, at: date), expectedEpoch: epoch)
        do {
            _ = try await store.apply(.restoreOrganization(expected: undoBefore, replacement: undoExpected), expectedEpoch: epoch)
            checks["undo-refuses-intervening-organization-edits-atomically"] = false
        } catch UserCollectionsError.organizationConflict { checks["undo-refuses-intervening-organization-edits-atomically"] = try await store.snapshot() == wrong }
        let aliasChanged = try await store.apply(.linkAlias(.init(alias: .init(provider: .pixabay, sourceID: "42"), canonical: b, proof: .explicitUserRelocation), date), expectedEpoch: epoch)
        do {
            _ = try await store.apply(.restoreOrganization(expected: wrong.organizationState, replacement: undoBefore), expectedEpoch: epoch)
            checks["identity-alias-changes-revoke-old-organization-undo"] = false
        } catch UserCollectionsError.organizationConflict { checks["identity-alias-changes-revoke-old-organization-undo"] = try await store.snapshot() == aliasChanged }
        state = try await store.apply(.removeRecent([alias]), expectedEpoch: epoch)
        checks["remove-recent-canonicalizes-alias-and-does-not-change-organization"] = !state.recent.contains { $0.reference == b } && state.organizationState == aliasChanged.organizationState
        state = try await store.apply(.clearRecent, expectedEpoch: epoch)
        let rejected = try await store.recordSuccessfulUse(b, locator: nil, token: token, sequence: 2, at: date)
        checks["clear-recent-never-rolls-back-history-writer-watermark"] = !rejected && state.recent.isEmpty
        _ = try await store.recordSuccessfulUse(b, locator: nil, token: token, sequence: 3, at: date)
        checks["real-new-playback-can-enter-history-after-clear"] = try await store.snapshot().recent.count == 1
        let reset = try await store.reset(expectedEpoch: epoch)
        do {
            _ = try await store.apply(.restoreOrganization(expected: reset.organizationState, replacement: undoBefore), expectedEpoch: epoch)
            checks["old-undo-cannot-restore-relations-after-reset"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["old-undo-cannot-restore-relations-after-reset"] = try await store.snapshot() == reset }
        do {
            _ = try await store.applyPersonalSettings(failing, commandID: failureCommand, expectedOrganization: reset.organizationState, expectedEpoch: epoch)
            checks["old-profile-recovery-cannot-cross-reset-epoch"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["old-profile-recovery-cannot-cross-reset-epoch"] = try await store.snapshot() == reset }
        try await importWriteChecks(root: root, checks: &checks)
        try await controllerChecks(root: root, checks: &checks)
        let positionsURL = root.appendingPathComponent("positions.sqlite"), positionsStore = UserCollectionsStore(url: positionsURL)
        let positionsInitial = try await positionsStore.snapshot()
        let positionLists = (0..<6).map { WallpaperPlaylist(name: "Position-\($0)", createdAt: date, sidebarRank: $0) }
        let seedReference = WallpaperReference(provider: .videoLibrary, sourceID: "position-seed")
        let appendFirst = WallpaperReference(provider: .videoLibrary, sourceID: "append-a")
        let appendSecond = WallpaperReference(provider: .videoLibrary, sourceID: "append-z")
        let appendThird = WallpaperReference(provider: .videoLibrary, sourceID: "append-third")
        let appendAlias = WallpaperReference(provider: .videoLibrary, sourceID: "append-alias")
        var positionCommands: [UserCollectionsCommand] = positionLists.map { .createPlaylist($0) }
        for list in positionLists.dropFirst() { positionCommands.append(.addMembers(list.id, [item(seedReference)], date)) }
        positionCommands.append(.linkAlias(.init(alias: appendAlias, canonical: appendFirst, proof: .publishedDownload), date))
        _ = try await positionsStore.apply(positionCommands, expectedEpoch: positionsInitial.resetEpoch)
        let seeds: [Int64] = [9, .min, .max - 1, .max, 7]
        for (index, position) in seeds.enumerated() {
            try sql(positionsURL, "UPDATE members SET position=\(position) WHERE playlist_id='\(positionLists[index + 1].id.uuidString)'")
        }
        let positionsBefore = try await positionsStore.snapshot()
        var positionPayload = LibraryCollectionsPersonalSettingsImport(playlists: positionLists)
        let targets = positionLists.map(\.id)
        let firstAdded = date.addingTimeInterval(20), secondAdded = date.addingTimeInterval(30), thirdAdded = date.addingTimeInterval(40)
        positionPayload.members.append(.init(playlistID: positionLists[1].id, reference: seedReference, position: 0, addedAt: date.addingTimeInterval(999)))
        for id in targets { positionPayload.members.append(.init(playlistID: id, reference: appendFirst, position: 0, addedAt: firstAdded)) }
        for id in targets { positionPayload.members.append(.init(playlistID: id, reference: appendAlias, position: 0, addedAt: date.addingTimeInterval(999))) }
        for id in targets.dropFirst() { positionPayload.members.append(.init(playlistID: id, reference: seedReference, position: 0, addedAt: date.addingTimeInterval(999))) }
        for id in targets { positionPayload.members.append(.init(playlistID: id, reference: appendSecond, position: 0, addedAt: secondAdded)) }
        positionPayload.members.append(.init(playlistID: positionLists[5].id, reference: appendThird, position: 0, addedAt: thirdAdded))
        let positionsAfter = try await positionsStore.applyPersonalSettings(positionPayload, commandID: UUID(),
            expectedOrganization: positionsBefore.organizationState, expectedEpoch: positionsBefore.resetEpoch)
        let expectedPositions: [[Int]] = [[0,1], [10,11], [-9223372036854775807,-9223372036854775806],
            [9223372036854775807,9223372036854775807], [9223372036854775807,9223372036854775807], [8,9]]
        let expectedCounts = [2,3,3,3,3,4]
        for (index, list) in positionLists.enumerated() {
            let members = positionsAfter.members.filter { $0.playlistID == list.id }
            let addedFirst = members.first { $0.reference == appendFirst }, addedSecond = members.first { $0.reference == appendSecond }
            checks["profile-import-integer-position-boundary-\(index)"] = members.count == expectedCounts[index]
                && addedFirst?.position == expectedPositions[index][0] && addedSecond?.position == expectedPositions[index][1]
                && addedFirst?.addedAt == firstAdded && addedSecond?.addedAt == secondAdded
        }
        checks["profile-import-retains-existing-integer-positions-and-dates"] = positionsBefore.members.allSatisfy { positionsAfter.members.contains($0) }
        checks["profile-import-equal-positions-preserve-input-offset-order"] = [0,1,2].allSatisfy { index in
            positionsAfter.members.filter { $0.playlistID == positionLists[index].id && $0.reference != seedReference }.map(\.reference) == [appendFirst,appendSecond]
        }
        let mergedMembers = positionsAfter.members.filter { $0.playlistID == positionLists[5].id }
        let addedThird = mergedMembers.first { $0.reference == appendThird }
        checks["profile-import-repeated-current-playlist-members-share-one-append-position"] = positionsAfter.playlists.count == positionLists.count
            && mergedMembers.filter { $0.reference != seedReference }.map(\.reference) == [appendFirst,appendSecond,appendThird]
            && addedThird?.position == 10 && addedThird?.addedAt == thirdAdded
            && positionsAfter.playlists.first { $0.id == positionLists[5].id } == positionLists[5]
        let positionsReopened = try await UserCollectionsStore(url: positionsURL, allowCreate: false).snapshot()
        checks["profile-import-integer-positions-survive-reopening-the-real-store"] = positionsReopened == positionsAfter
        let organizationURL = root.appendingPathComponent("organization.sqlite"), organizationStore = UserCollectionsStore(url: organizationURL)
        let organizationInitial = try await organizationStore.snapshot()
        let organizationLists = (0..<4).map { WallpaperPlaylist(name: "Organization-\($0)", createdAt: date, sidebarRank: $0) }
        var organizationCommands: [UserCollectionsCommand] = organizationLists.map { .createPlaylist($0) }
        organizationCommands += [.addMembers(organizationLists[0].id, [item(a)], date), .setFavorite(item(c), true, date),
            .linkAlias(.init(alias: alias, canonical: b, proof: .publishedDownload), date)]
        let organizationBefore = try await organizationStore.apply(organizationCommands, expectedEpoch: organizationInitial.resetEpoch)
        let organizationMembers: [WallpaperPlaylistMember] = [
            .init(playlistID: organizationLists[0].id, reference: b, position: 1, addedAt: date),
            .init(playlistID: organizationLists[1].id, reference: c, position: 0, addedAt: date),
            .init(playlistID: organizationLists[2].id, reference: a, position: 1, addedAt: date),
            .init(playlistID: organizationLists[0].id, reference: a, position: 0, addedAt: date),
            .init(playlistID: organizationLists[2].id, reference: c, position: 0, addedAt: date),
            .init(playlistID: organizationLists[1].id, reference: b, position: 1, addedAt: date)]
        let organizationReplacement = LibraryCollectionsOrganizationState(playlists: organizationLists, members: organizationMembers,
            favorites: organizationBefore.favorites, aliases: organizationBefore.aliases)
        FileHandle.standardError.write(Data("ORGANIZATION READS BEGIN\n".utf8))
        let organizationAfter = try await organizationStore.apply(.restoreOrganization(expected: organizationBefore.organizationState,
            replacement: organizationReplacement), expectedEpoch: organizationBefore.resetEpoch)
        FileHandle.standardError.write(Data("ORGANIZATION READS END\n".utf8))
        let expectedReferences = [[a,b], [c,b], [c,a], []], expectedOrder = [[0,1], [0,1], [0,1], []]
        for (index, list) in organizationLists.enumerated() {
            let members = organizationAfter.members.filter { $0.playlistID == list.id }
            checks["organization-interleaved-member-order-and-empty-list-\(index)"] = organizationAfter.playlists.contains(list)
                && members.map(\.reference) == expectedReferences[index] && members.map(\.position) == expectedOrder[index]
                && members.allSatisfy { $0.addedAt == date }
        }
        var duplicatePosition = organizationMembers; duplicatePosition[0].position = 0
        var gappedPosition = organizationMembers; gappedPosition[0].position = 2
        var extremePosition = organizationMembers; extremePosition[0].position = .max
        var negativePosition = organizationMembers; negativePosition[0].position = -1
        var unknownList = organizationMembers
        unknownList[0] = .init(playlistID: UUID(), reference: b, position: 1, addedAt: date)
        var noncanonical = organizationMembers
        noncanonical[0] = .init(playlistID: organizationLists[0].id, reference: alias, position: 1, addedAt: date)
        var nonfiniteDate = organizationMembers
        nonfiniteDate[0] = .init(playlistID: organizationLists[0].id, reference: b, position: 1,
            addedAt: Date(timeIntervalSince1970: .infinity))
        var conflictingPositionAndDate = duplicatePosition
        conflictingPositionAndDate[4] = .init(playlistID: organizationLists[2].id, reference: c, position: 0,
            addedAt: Date(timeIntervalSince1970: .infinity))
        let invalidMembers: [(String, [WallpaperPlaylistMember], UserCollectionsError)] = [
            ("duplicate-reference", organizationMembers + [organizationMembers[0]], .organizationConflict),
            ("duplicate-position", duplicatePosition, .organizationConflict), ("gapped-position", gappedPosition, .organizationConflict),
            ("extreme-position", extremePosition, .organizationConflict),
            ("date-error-precedes-group-position-conflict", conflictingPositionAndDate, .personalSettingsConflict),
            ("negative-position", negativePosition, .organizationConflict), ("unknown-list", unknownList, .organizationConflict),
            ("noncanonical-reference", noncanonical, .organizationConflict), ("nonfinite-date", nonfiniteDate, .personalSettingsConflict)]
        for (name, members, expectedError) in invalidMembers {
            let invalid = LibraryCollectionsOrganizationState(playlists: organizationLists, members: members,
                favorites: organizationAfter.favorites, aliases: organizationAfter.aliases)
            do {
                _ = try await organizationStore.apply(.restoreOrganization(expected: organizationAfter.organizationState,
                    replacement: invalid), expectedEpoch: organizationAfter.resetEpoch)
                checks["organization-invalid-\(name)-preserves-the-real-snapshot"] = false
            } catch {
                let unchanged = try await organizationStore.snapshot()
                checks["organization-invalid-\(name)-preserves-the-real-snapshot"] = error as? UserCollectionsError == expectedError
                    && unchanged == organizationAfter
            }
        }
        let organizationReopened = try await UserCollectionsStore(url: organizationURL, allowCreate: false).snapshot()
        checks["organization-member-validation-and-order-survive-reopening"] = organizationReopened == organizationAfter
        var editedLists = organizationLists
        editedLists[0].descriptionText = "Updated"
        let restoredFavorites = [WallpaperFavorite(reference: b, favoritedAt: date), WallpaperFavorite(reference: a, migrationOrder: 17)]
        let undo = UserCollectionsCommand.restoreOrganization(expected: organizationAfter.organizationState,
            replacement: .init(playlists: editedLists, members: organizationMembers, favorites: restoredFavorites, aliases: organizationAfter.aliases))
        let reader = UserCollectionsStore(url: organizationURL, allowCreate: false)
        for (table, condition) in [
            ("playlists", "NEW.sidebar_rank=1"),
            ("members", "NEW.playlist_id='\(organizationLists[1].id.uuidString)' AND NEW.position=0"),
            ("favorites", "NEW.migration_order=17")
        ] {
            try sql(organizationURL, "CREATE TRIGGER block_undo BEFORE INSERT ON \(table) WHEN \(condition) BEGIN SELECT RAISE(ABORT,'blocked \(table)'); END")
            let key = "second-\(table)-write-failure-preserves-entire-organization"
            do {
                _ = try await organizationStore.apply(undo, expectedEpoch: organizationAfter.resetEpoch)
                checks[key] = false
            } catch UserCollectionsError.database(let message) {
                let durable = try await reader.snapshot()
                checks[key] = message.contains("blocked \(table)") && durable == organizationAfter
            }
            try sql(organizationURL, "DROP TRIGGER block_undo")
        }
        let retried = try await organizationStore.apply(undo, expectedEpoch: organizationAfter.resetEpoch)
        let durable = try await reader.snapshot()
        checks["organization-retry-rebinds-optional-columns-and-commits-once"] = durable == retried
            && retried.revision == organizationAfter.revision + 1 && retried.playlists == editedLists
            && retried.members == organizationAfter.members && retried.favorites == restoredFavorites
            && retried.aliases == organizationAfter.aliases && retried.locators == organizationAfter.locators
        print(String(decoding: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), as: UTF8.self))
    }

    static func importWriteChecks(root: URL, checks: inout [String: Bool]) async throws {
        let url = root.appendingPathComponent("profile-writes.sqlite")
        let store = UserCollectionsStore(url: url), reader = UserCollectionsStore(url: url, allowCreate: false)
        let date = Date(timeIntervalSince1970: 123)
        let initial = try await store.snapshot()
        let first = WallpaperPlaylist(name: "Control", createdAt: date, sidebarRank: 0)
        let cover = WallpaperPlaylistCoverAsset(imageData: Data([7, 8, 9]), pixelWidth: 2, pixelHeight: 2)
        let covered = WallpaperPlaylist(name: "Cover", createdAt: date, sidebarRank: 1, customCoverAssetID: cover.id)
        let untitled = WallpaperPlaylist(name: "No cover", createdAt: date, sidebarRank: 2)
        let firstFavorite = WallpaperReference(provider: .videoLibrary, sourceID: "before-trigger")
        let alias = WallpaperReference(provider: .pixabay, sourceID: "late-alias")
        let target = WallpaperReference(provider: .videoLibrary, sourceID: "目标\u{0}e\u{301}")
        let separate = WallpaperReference(provider: .videoLibrary, sourceID: "目标\u{0}\u{e9}")
        let remove = WallpaperReference(provider: .wallhaven, sourceID: "remove")
        let baseline = try await store.apply([.setFavorite(item(remove), true, date), .setFavorite(item(target), true, date)], expectedEpoch: initial.resetEpoch)
        let profile = LibraryCollectionsPersonalSettingsImport(playlists: [first, covered, untitled],
            favoriteStates: [
                .init(reference: firstFavorite, isFavorite: true, favoritedAt: date),
                .init(reference: remove, isFavorite: false),
                .init(reference: alias, isFavorite: true, favoritedAt: date.addingTimeInterval(20)),
                .init(reference: separate, isFavorite: true),
                .init(reference: target, isFavorite: true, favoritedAt: date.addingTimeInterval(-10))],
            coverAssets: [cover])
        func apply(_ command: UUID) async throws -> UserCollectionsSnapshot {
            try await store.applyPersonalSettings(profile, commandID: command, expectedOrganization: baseline.organizationState,
                                                 expectedEpoch: baseline.resetEpoch)
        }
        let command = UUID()
        try sql(url, """
            CREATE TRIGGER delete_unreferenced_cover AFTER INSERT ON playlists WHEN NEW.id='\(first.id.uuidString)'
            BEGIN DELETE FROM playlist_cover_assets WHERE id='\(cover.id.uuidString)'; END
            """)
        do {
            _ = try await apply(command)
            checks["profile-next-playlist-checks-live-cover-existence"] = false
        } catch UserCollectionsError.invalidCoverAsset {
            checks["profile-next-playlist-checks-live-cover-existence"] = try await reader.snapshot() == baseline
        }
        try sql(url, "DROP TRIGGER delete_unreferenced_cover")
        try sql(url, """
            CREATE TRIGGER populate_favorite_alias AFTER INSERT ON favorites WHEN NEW.ref_key='\(firstFavorite.storageKey)'
            BEGIN INSERT INTO aliases VALUES ('\(alias.storageKey)', '\(target.storageKey)', '\(WallpaperAliasProof.restoredSourceRecord.rawValue)'); END
            """)
        try sql(url, """
            CREATE TRIGGER abort_late_favorite BEFORE INSERT ON favorites WHEN NEW.ref_key='\(separate.storageKey)'
            BEGIN SELECT RAISE(ABORT, 'late favorite rollback'); END
            """)
        do {
            _ = try await apply(command)
            checks["profile-mixed-favorite-writes-rollback-before-same-command-retry"] = false
        } catch UserCollectionsError.database(let message) {
            checks["profile-mixed-favorite-writes-rollback-before-same-command-retry"] =
                try await reader.snapshot() == baseline && message.contains("late favorite rollback")
        }
        try sql(url, "DROP TRIGGER abort_late_favorite")
        let state = try await apply(command)
        let durable = try await reader.snapshot()
        let favorites = Dictionary(uniqueKeysWithValues: state.favorites.map { ($0.reference, $0) })
        checks["profile-favorites-rebind-null-and-use-alias-installed-by-earlier-write"] = state == durable
            && state.revision == baseline.revision + 1 && favorites.count == 3 && favorites[separate] != nil
            && favorites[separate]?.favoritedAt == nil && favorites[alias] == nil && favorites[remove] == nil
            && favorites[firstFavorite]?.favoritedAt == date && favorites[target]?.favoritedAt == date.addingTimeInterval(-10)
            && state.aliases.first?.alias == alias && state.aliases.first?.canonical == target
        checks["profile-playlists-rebind-optional-covers-and-preserve-durable-order"] =
            state.playlists == [first, covered, untitled]
        let replay = try await apply(command)
        checks["profile-failure-retry-and-committed-replay-share-one-revision"] = replay == state
    }

    @MainActor static func controllerChecks(root: URL, checks: inout [String: Bool]) async throws {
        let url = root.appendingPathComponent("controller.sqlite"), store = UserCollectionsStore(url: root.appendingPathComponent("controller.sqlite"))
        let initial = try await store.snapshot(), controller = UserCollectionsController(store: store, snapshot: try await store.snapshot())
        let date = Date(timeIntervalSince1970: 20), a = WallpaperPlaylist(name: "A", sidebarRank: 0), b = WallpaperPlaylist(name: "B", sidebarRank: 1)
        var receipts: [(LibraryCollectionsOrganizationState,LibraryCollectionsOrganizationState,String,UUID)] = []
        var hookSawCommittedSnapshot = true
        controller.onOrganizationTransaction = { before, after, name, epoch in
            hookSawCommittedSnapshot = hookSawCommittedSnapshot && controller.snapshot.organizationState == after
            receipts.append((before,after,name,epoch))
        }
        var lock: OpaquePointer?
        guard sqlite3_open(url.path, &lock) == SQLITE_OK, let lock else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(lock) }
        guard sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        var firstAdmitted = false
        let first = Task { firstAdmitted = true; return try await controller.perform(.createPlaylist(a), undoName: "First") }
        while !firstAdmitted { await Task.yield() }
        let second = Task { try await controller.perform(.createPlaylist(b), undoName: "Second") }
        try await Task.sleep(for: .milliseconds(40))
        guard sqlite3_exec(lock, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        _ = try await first.value; _ = try await second.value
        checks["undo-receipts-capture-before-inside-the-actual-fifo-turn"] = receipts.count == 2 && receipts[0].0.playlists.isEmpty
            && receipts[1].0.playlists.map(\.id) == [a.id] && receipts[1].1.playlists.map(\.id) == [a.id,b.id]
            && receipts.map { $0.2 } == ["First","Second"] && hookSawCommittedSnapshot
        let ref = WallpaperReference(provider: .videoLibrary, sourceID: "controller")
        _ = try await controller.perform(.rememberLocator(.init(reference: ref, locator: .init(path: "/hint"))), undoName: "Metadata")
        checks["metadata-never-registers-a-phantom-organization-undo"] = receipts.count == 2
        try sql(url, "CREATE TRIGGER history_fail BEFORE INSERT ON recent BEGIN SELECT RAISE(ABORT,'controlled pending history'); END")
        controller.recordSuccessfulUse(ref, locator: nil, sequence: 1, at: date)
        let error = await controller.flush()
        checks["controlled-history-failure-really-leaves-a-retryable-event"] = error != nil && controller.snapshot.recent.isEmpty
        _ = try await controller.perform(.clearRecent)
        try sql(url, "DROP TRIGGER history_fail")
        let afterClear = await controller.flush()
        checks["successful-clear-retires-earlier-failed-history-before-exit-retry"] = afterClear == nil && controller.snapshot.recent.isEmpty
        controller.recordSuccessfulUse(ref, locator: nil, sequence: 2, at: date)
        _ = await controller.flush()
        checks["new-success-after-clear-is-still-published-without-undo"] = controller.snapshot.recent.count == 1 && receipts.count == 2
        let failedPending = WallpaperReference(provider: .staticImageLibrary, sourceID: "failed-clear")
        try sql(url, "CREATE TRIGGER history_fail BEFORE INSERT ON recent BEGIN SELECT RAISE(ABORT,'pending survives failed clear'); END")
        controller.recordSuccessfulUse(failedPending, locator: nil, sequence: 3, at: date)
        _ = await controller.flush()
        try sql(url, "CREATE TRIGGER clear_fail BEFORE DELETE ON recent BEGIN SELECT RAISE(ABORT,'controlled clear failure'); END")
        do {
            _ = try await controller.perform(.clearRecent)
            checks["failed-clear-keeps-old-pending-history-for-a-real-retry"] = false
        } catch {
            try sql(url, "DROP TRIGGER clear_fail; DROP TRIGGER history_fail")
            let retryError = await controller.flush()
            checks["failed-clear-keeps-old-pending-history-for-a-real-retry"] = retryError == nil
                && Set(controller.snapshot.recent.map(\.reference)) == [ref,failedPending]
        }
        let beforeReset = controller.snapshot
        var preparations = 0, preparationSawOldEpoch = false, preparationSawBarrier = false
        try sql(url, "CREATE TRIGGER reset_fail BEFORE DELETE ON playlists BEGIN SELECT RAISE(ABORT,'controlled reset failure'); END")
        do {
            try await controller.reset {
                preparations += 1
                preparationSawOldEpoch = controller.snapshot.resetEpoch == beforeReset.resetEpoch
                preparationSawBarrier = controller.isResetting
                controller.recordSuccessfulUse(ref, locator: nil, sequence: 99, at: date)
            }
            checks["reset-preparation-is-inside-the-old-epoch-barrier-and-failure-is-reported"] = false
        } catch {
            checks["reset-preparation-is-inside-the-old-epoch-barrier-and-failure-is-reported"] = preparations == 1
                && preparationSawOldEpoch && preparationSawBarrier && !controller.isResetting
                && controller.snapshot == beforeReset && controller.lastError != nil
        }
        try sql(url, "DROP TRIGGER reset_fail")
        try await controller.reset {
            preparations += 1
            preparationSawOldEpoch = controller.snapshot.resetEpoch == beforeReset.resetEpoch
            controller.recordSuccessfulUse(ref, locator: nil, sequence: 100, at: date)
        }
        _ = await controller.flush()
        checks["reset-retry-prepares-once-before-new-epoch-and-rejects-reentrant-metadata"] = preparations == 2
            && preparationSawOldEpoch && controller.snapshot.resetEpoch != beforeReset.resetEpoch
            && controller.snapshot.recent.isEmpty && controller.snapshot.playlists.isEmpty
        do {
            _ = try await controller.restoreOrganization(expected: controller.snapshot.organizationState, replacement: beforeReset.organizationState, expectedEpoch: initial.resetEpoch)
            checks["controller-rejects-old-epoch-before-queueing-undo"] = false
        } catch UserCollectionsError.staleResetEpoch { checks["controller-rejects-old-epoch-before-queueing-undo"] = controller.snapshot.playlists.isEmpty }
    }
    static func livePlaylistCheck(url: URL, store: UserCollectionsStore, independent: UserCollectionsStore,
                                  state: UserCollectionsSnapshot, a: WallpaperReference, b: WallpaperReference, date: Date) async throws -> Bool {
        let epoch = state.resetEpoch
        let livePlaylist = WallpaperPlaylist(name: "Live member validation", createdAt: date, sidebarRank: 10)
        let liveMembership = LibraryCollectionsPersonalSettingsImport(playlists: [livePlaylist],
            members: [.init(playlistID: livePlaylist.id, reference: a, position: 0, addedAt: date),
                      .init(playlistID: livePlaylist.id, reference: b, position: 1, addedAt: date)])
        try sql(url, "CREATE TRIGGER remove_live_playlist AFTER INSERT ON members WHEN NEW.playlist_id='\(livePlaylist.id.uuidString)' BEGIN DELETE FROM playlists WHERE id=NEW.playlist_id; END")
        defer { try? sql(url, "DROP TRIGGER remove_live_playlist") }
        do {
            _ = try await store.applyPersonalSettings(liveMembership, commandID: UUID(),
                expectedOrganization: state.organizationState, expectedEpoch: epoch)
            return false
        } catch UserCollectionsError.missingPlaylist {
            return try await independent.snapshot() == state
        }
    }

}
