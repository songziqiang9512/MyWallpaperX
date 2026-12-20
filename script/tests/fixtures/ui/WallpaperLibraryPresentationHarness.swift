import Combine
import Foundation

@main struct WallpaperLibraryPresentationHarness {
    @MainActor static func cachedLocateSortChecks() throws -> [String: Bool] {
        let key = "mwx-locate-cache-" + UUID().uuidString
        let coldDefaults = UserDefaults(suiteName: key)!
        let staleDefaults = UserDefaults(suiteName: key + "-stale")!
        defer {
            coldDefaults.removePersistentDomain(forName: key)
            staleDefaults.removePersistentDomain(forName: key + "-stale")
        }
        let date = Date(timeIntervalSince1970: 15)
        let playlist = WallpaperPlaylist(name: "Playback list", createdAt: date, sidebarRank: 0)
        let page = WallpaperLibraryPage.playlist(playlist.id)
        let target = WallpaperReference(provider: .videoLibrary, sourceID: "target")
        let ids = (0..<360).map { WallpaperReference(provider: .videoLibrary, sourceID: "item-\($0)") } + [target]
        func rows(_ prefix: String) -> [WallpaperContentItem] {
            ids.enumerated().map { pos, reference in
                let label = reference == target ? "Target" : (pos % 2 == 0 ? "Alpha" : "Beta")
                let spelling = pos % 3 == 0 ? "Café" : "Cafe\u{301}"
                let title = "\(label) \(spelling) \((pos * 71) % 29) \(prefix)"
                return .init(reference: reference, providerReference: reference,
                    locator: .init(titleHint: title, mediaKind: .video), title: title, kind: .video,
                    publishedAvailability: .available,
                    capabilities: pos % (prefix == "new" ? 5 : 3) == 0 ? [.inspect] : [.play, .inspect],
                    metadata: .init(createdAt: date.addingTimeInterval(Double(pos % 7))),
                    acquisition: .idle, update: .idle, aliases: [])
            }
        }
        let relationships = UserCollectionsSnapshot(revision: 1, resetEpoch: UUID(), playlists: [playlist],
            members: ids.enumerated().map { pos, reference in
                .init(playlistID: playlist.id, reference: reference, position: pos, addedAt: date)
            }, favorites: [], recent: [], aliases: [], locators: [])
        let current = WallpaperLibraryCatalog(videos: rows("new"), revision: 2, loadedProviders: [.videoLibrary])
        let previous = WallpaperLibraryCatalog(videos: rows("old"), revision: 1, loadedProviders: [.videoLibrary])
        let alpha = WallpaperLibraryQueryState(search: "Alpha", sort: .name, ascending: false, preferredColumns: 3, scrollOffset: 12)
        var beta = alpha; beta.search = "Beta"
        var all = alpha; all.clearFacets(); all.search = ""
        let expectedAlpha = try WallpaperLibraryQuery.project(page: page, state: alpha, catalog: current, relationships: relationships)
        let expectedBeta = try WallpaperLibraryQuery.project(page: page, state: beta, catalog: current, relationships: relationships)
        let expectedAll = try WallpaperLibraryQuery.project(page: page, state: all, catalog: current, relationships: relationships)
        let cold = WallpaperLibraryPresentation(collections: nil, defaults: coldDefaults)
        precondition(cold.update(catalog: previous, relationships: relationships) && cold.switchPage(page)
            && cold.setQueryState(alpha) && cold.switchPage(.images) && cold.update(catalog: current, relationships: relationships))
        var publications = 0
        var reentered: [WallpaperContentItem] = []
        // Observe locate, not setup or later filter changes.
        let observation = cold.$state.dropFirst().sink { state in
            publications += 1
            if state.selectionState.focusedReference == target { reentered = state.queryResult.items }
        }
        let didLocate = cold.locate(target, on: page, playbackQuery: beta)
        observation.cancel()
        let focused = didLocate && cold.queryState == all && cold.selectionState.focusedReference == target
            && cold.queryResult.items == expectedAll.items && reentered == expectedAll.items && publications == 1
        let allCount = cold.queryResult.playlistPlayableCount == 288
        func playableMatches(_ result: WallpaperLibraryPageResult) -> Bool {
            result.playlistPlayableCount == result.items.indices.count { result.items[$0].capabilities.contains(.play) }
        }
        let cachedAlpha = cold.setQueryState(alpha) && cold.queryResult.items == expectedAlpha.items
            && cold.queryResult.unfilteredCount == expectedAlpha.unfilteredCount && playableMatches(cold.queryResult)
        let cachedBeta = cold.setQueryState(beta) && cold.queryResult.items == expectedBeta.items
            && cold.queryResult.unfilteredCount == expectedBeta.unfilteredCount && playableMatches(cold.queryResult)

        // A same-revision unfiltered cache must not overwrite independently projected filtered rows.
        var historical = previous; historical.revision = current.revision
        let stale = WallpaperLibraryPresentation(collections: nil, defaults: staleDefaults)
        precondition(stale.update(catalog: historical, relationships: relationships) && stale.switchPage(page)
            && stale.setQueryState(alpha) && stale.setQueryState(all) && stale.setQueryState(beta)
            && stale.switchPage(.images))
        // Leave the new Alpha query uncached by varying only its facets.
        var freshAlpha = alpha; freshAlpha.kinds = [.video]
        let expectedFresh = try WallpaperLibraryQuery.project(page: page, state: freshAlpha, catalog: current, relationships: relationships)
        precondition(stale.update(catalog: current, relationships: relationships))
        let sameRevision = stale.locate(target, on: page, playbackQuery: freshAlpha)
            && stale.setQueryState(freshAlpha) && stale.queryResult.items == expectedFresh.items && playableMatches(stale.queryResult)
        let selected = cold.setSelection([expectedBeta.items[0].reference], focused: expectedBeta.items[0].reference)
            && cold.queryResult.items == expectedBeta.items && playableMatches(cold.queryResult)
        return [
            "locate-cold-filter-fallback-publishes-original-full-order-and-focus-once": focused,
            "locate-cold-fallback-retains-both-filtered-sorted-cache-pages": cachedAlpha && cachedBeta,
            "locate-does-not-replace-fresh-filtered-rows-with-a-same-revision-warm-superset": sameRevision,
            "playlist-playable-receipt-matches-the-accepted-filtered-and-located-rows": allCount && selected,
        ]
    }

    @MainActor static func main() async throws {
        var checks = try cachedLocateSortChecks()
        let suite = "mwx.presentation." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func ref(_ provider: WallpaperProvider, _ id: String) -> WallpaperReference { .init(provider: provider, sourceID: id) }
        func persistedQueryPages(_ defaults: UserDefaults) throws -> [WallpaperLibraryPage] {
            let object = try JSONSerialization.jsonObject(with: defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)!) as! [String: Any]
            return try (object["queries"] as! [[String: Any]]).map {
                try JSONDecoder().decode(WallpaperLibraryPage.self, from: JSONSerialization.data(withJSONObject: $0["page"]!))
            }
        }
        func item(_ reference: WallpaperReference, title: String? = nil, kind: WallpaperMediaKind = .video,
                  available: Bool = true, thumbnail: String? = "/isolated/cover.png", owner: WallpaperReference? = nil) -> WallpaperContentItem {
            .init(reference: reference, providerReference: owner ?? reference,
                  locator: .init(path: "/isolated/media", titleHint: title ?? reference.sourceID, mediaKind: kind),
                  title: title ?? reference.sourceID, kind: kind, publishedAvailability: available ? .available : .unavailable,
                  capabilities: available ? [.play, .organize, .inspect] : [.inspect],
                  metadata: .init(thumbnailPath: thumbnail), acquisition: .idle, update: .idle, aliases: [])
        }
        let store = UserCollectionsStore(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        let initial = try await store.snapshot()
        let controller = UserCollectionsController(store: store, snapshot: initial)
        let model = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        var deliveries: [WallpaperLibraryPresentationState] = []
        let observation = model.$state.sink { deliveries.append($0) }
        defer { observation.cancel() }
        let a = ref(.videoLibrary, "a"), b = ref(.videoLibrary, "b"), image = ref(.staticImageLibrary, "a")
        let steam = ref(.steamWorkshop, "a"), backing = ref(.videoLibrary, "backing")
        let missing = ref(.pixabay, "missing"), noCover = ref(.pixabay, "no-cover")
        let nfc = ref(.videoLibrary, "\u{E9}"), nfd = ref(.videoLibrary, "e\u{301}")
        var catalog = WallpaperLibraryCatalog(videos: [item(a, title: "Alpha"), item(b, title: "Beta"), item(backing), item(nfc), item(nfd)],
            images: [item(image, kind: .image, thumbnail: nil)],
            downloads: [item(steam, kind: .scene), item(noCover, thumbnail: nil)], loadedProviders: Set(WallpaperProvider.allCases))
        let first = try await controller.createPlaylist(name: "Zulu", at: Date(timeIntervalSince1970: 100))
        let second = try await controller.createPlaylist(name: "Alpha list", at: Date(timeIntervalSince1970: 200))
        let refs = [missing, backing, steam, noCover, image, a, b, nfc, nfd]
        try await controller.perform(.addMembers(first, refs.map { .init(reference: $0, locator: .init(titleHint: $0.sourceID), isPublishedLocally: true, isAvailable: true) }, Date(timeIntervalSince1970: 300)))
        try await controller.perform(.linkAlias(.init(alias: backing, canonical: steam, proof: .publishedDownload), Date(timeIntervalSince1970: 400)))
        var relations = controller.snapshot
        do {
            let name = suite + ".locate", defaults = UserDefaults(suiteName: suite + ".locate")!
            defer { defaults.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
            _ = view.update(catalog: catalog, relationships: relations)
            _ = view.switchPage(.playlist(first))
            _ = view.setQueryState(.init(search: "Beta", preferredColumns: 3))
            _ = view.switchPage(.downloads)
            var publications = 0
            let observation = view.$state.dropFirst().sink { _ in publications += 1 }
            defer { observation.cancel() }
            checks["locate-keeps-saved-filter-and-publishes-one-selection"] = view.locate(b, on: .playlist(first))
                && view.page == .playlist(first) && view.queryState.search == "Beta"
                && view.selectionState.references == [b] && view.selectionState.focusedReference == b && publications == 1
            checks["locate-uses-playback-filter-when-saved-filter-hides-target"] = view.locate(a, on: .playlist(first),
                playbackQuery: .init(search: "Alpha"))
                && view.queryState.search == "Alpha" && view.queryState.preferredColumns == 3
                && view.selectionState.references == [a] && publications == 2
            checks["locate-unavailable-list-leaves-current-selection-intact"] = !view.locate(a, on: .playlist(second))
                && view.page == .playlist(first) && view.selectionState.references == [a] && publications == 2
        }
        do {
            let loadingDefaults = UserDefaults(suiteName: suite + ".loading")!
            defer { loadingDefaults.removePersistentDomain(forName: suite + ".loading") }
            let loadingView = WallpaperLibraryPresentation(collections: controller, defaults: loadingDefaults)
            var loadingCatalog = WallpaperLibraryCatalog(revision: 1)
            _ = loadingView.update(catalog: loadingCatalog, relationships: relations)
            _ = loadingView.switchPage(.playlist(first))
            loadingView.setQueryState(.init(sort: .sourceOrder))
            var loadingStates: [WallpaperLibraryPresentationState] = []
            let loadingObservation = loadingView.$state.sink { loadingStates.append($0) }
            defer { loadingObservation.cancel() }
            checks["startup-empty-provider-relationships-do-not-create-unavailable-cards"] = loadingView.queryResult.items.isEmpty
                && loadingView.queryResult.unfilteredCount == 0 && loadingView.queryResult.playlistPlayableCount == 0 && loadingView.lastError == nil
            loadingCatalog.revision += 1
            loadingCatalog.videos = [item(a, title: "Warm Alpha"), item(backing, title: "Warm backing")]
            _ = loadingView.update(catalog: loadingCatalog, relationships: relations)
            checks["startup-warm-real-rows-show-with-their-original-provider-owner"] = loadingView.queryResult.items.map(\.reference) == [steam, a]
                && loadingView.queryResult.items.first?.providerReference == backing && loadingView.queryResult.playlistPlayableCount == 2 && loadingCatalog.loadedProviders.isEmpty
            _ = loadingView.setQueryState(.init(kinds: [.image], sort: .sourceOrder))
            checks["startup-type-facets-share-the-pending-member-policy"] = loadingView.queryResult.items.isEmpty
                && loadingView.queryResult.playlistPlayableCount == 0 && loadingView.mediaKindCounts == [.video: 2]
            _ = loadingView.setQueryState(.init(sort: .sourceOrder))
            checks["startup-raw-page-publications-never-flash-fabricated-unavailable-members"] = loadingStates.allSatisfy {
                $0.queryResult.items.allSatisfy { $0.publishedAvailability != .unavailable }
            }
            loadingCatalog.revision += 1; loadingCatalog.loadedProviders = [.pixabay]
            _ = loadingView.update(catalog: loadingCatalog, relationships: relations)
            checks["startup-completed-empty-provider-now-shows-its-real-missing-members"] =
                loadingView.queryResult.items.map(\.reference) == [missing, steam, noCover, a]
                && loadingView.queryResult.items.filter { $0.publishedAvailability == .unavailable }.map(\.reference) == [missing, noCover]
            loadingCatalog.revision += 1; loadingCatalog.loadedProviders = Set(WallpaperProvider.allCases)
            _ = loadingView.update(catalog: loadingCatalog, relationships: relations)
            checks["startup-final-source-completion-restores-all-relationship-members"] = loadingView.queryResult.items.count == 8
                && loadingView.queryResult.items.filter { $0.publishedAvailability == .unavailable }.count == 6 && loadingView.queryResult.playlistPlayableCount == 2
                && controller.snapshot == relations
        }
        let filterEdits: [(String, (inout WallpaperLibraryQueryState) -> Void)] = [
            ("source", { $0.providers = [.steamWorkshop] }), ("kind", { $0.kinds = [.scene] }),
            ("rating", { $0.ratings = [.adult] }), ("resolution", { $0.resolutions = [.fhd] }),
            ("search", { $0.search = "Alpha" })]
        for page in [WallpaperLibraryPage.videos, .images, .downloads, .recent, .favorites, .playlist(first)] {
            let name = "mwx.filter-selection." + UUID().uuidString
            let isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            _ = view.update(catalog: catalog, relationships: relations); _ = view.switchPage(page)
            var publications = 0
            let subscription = view.$state.sink { _ in publications += 1 }
            for (filter, edit) in filterEdits {
                _ = view.setQueryState(.init())
                let selected = view.queryResult.items.first?.reference
                _ = view.setSelection(selected.map { [$0] } ?? [], focused: selected, isSelecting: true)
                let lease = view.selectionState.sessionID, before = publications
                var query = view.queryState; edit(&query)
                checks["filter-\(page)-\(filter)-ends-multiselect-in-one-publication"] = view.setQueryState(query)
                    && !view.selectionState.isSelecting && view.selectionState.references.isEmpty
                    && view.selectionState.focusedReference == nil && view.selectionState.sessionID != lease
                    && publications == before + 1
            }
            _ = view.setSelection([], isSelecting: true)
            checks["filter-\(page)-clear-also-ends-multiselect"] = view.setQueryState(.init()) && !view.selectionState.isSelecting
            _ = view.setSelection([], isSelecting: true)
            let lease = view.selectionState.sessionID
            var geometry = view.queryState; geometry.preferredColumns = 3
            _ = view.setQueryState(geometry); view.setScrollAnchor(nil, offset: 30, atTop: false)
            checks["filter-\(page)-zoom-and-scroll-preserve-multiselect"] = view.selectionState.isSelecting && view.selectionState.sessionID == lease
            var invalid = view.queryState; invalid.search = "Rejected filter"; invalid.preferredColumns = 9
            checks["filter-\(page)-rejected-query-preserves-selection"] = !view.setQueryState(invalid)
                && view.selectionState.isSelecting && view.selectionState.sessionID == lease
            _ = view.switchPage(page == .videos ? .downloads : .videos)
            _ = view.switchPage(page)
            checks["filter-\(page)-return-visit-does-not-restore-multiselect"] = !view.selectionState.isSelecting && view.selectionState.references.isEmpty
            subscription.cancel()
        }
        checks["injectedControllerIsOnlyRelationshipWriter"] = model.canEditCollections && model.collections === controller
        checks["publishedCatalogIsOnlyQueryInput"] = model.update(catalog: catalog, relationships: relations) && model.queryResult.items.map(\.reference) == [a, b, nfc, nfd]
        checks["relationshipRevisionIsDerivedFromTheAcceptedQuerySnapshot"] = model.relationshipsRevision == relations.revision
        model.setSelection([image], focused: nfd, isSelecting: true)
        checks["off-page-selection-cannot-clear-an-independent-visible-focus"] =
            model.selectionState.references.isEmpty && model.selectionState.focusedReference == nfd
        model.setSelection([nfc], focused: nfd, isSelecting: true)
        checks["single-selection-and-unselected-focus-resolve-byte-exactly"] =
            model.selectionState.references == [nfc] && model.selectionState.focusedReference == nfd
        model.setSelection([nfd], focused: image, isSelecting: true)
        checks["off-page-focus-is-not-kept-just-because-the-selection-is-visible"] =
            model.selectionState.references == [nfd] && model.selectionState.focusedReference == nil
        model.setSelection([a, nfc, nfd], focused: a, isSelecting: true)
        let originalSelection = model.selectionState
        model.setSelection([a, nfc, nfd], focused: a, isSelecting: true)
        checks["idempotentSelectionDoesNotRevokeActionSession"] = model.selectionState.sessionID == originalSelection.sessionID
        model.switchPage(.videos)
        checks["choosingTheCurrentPageDoesNotEndItsSelectionSession"] = model.selectionState == originalSelection
        var videoQuery = model.queryState
        videoQuery.preferredColumns = 4
        videoQuery.scrollAnchor = a
        videoQuery.scrollOffset = -14.5
        videoQuery.scrollAtTop = false
        model.setQueryState(videoQuery)
        let validSettingsBeforeBadAnchor = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        model.setScrollAnchor(ref(.videoLibrary, ""))
        checks["invalidAnchorCannotPoisonOwnPersistedSettings"] = model.queryState == videoQuery && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == validSettingsBeforeBadAnchor && model.lastError != nil
        model.setQueryState(videoQuery)
        checks["opaqueUnicodeSelectionsRemainDistinct"] = model.selectionState.references.count == 3
        let beforeSwitchDeliveries = deliveries.count
        model.switchPage(.images)
        checks["pagePublisherDeliversOneConsistentNavigationSnapshot"] = deliveries.count == beforeSwitchDeliveries + 1 && deliveries.last?.page == .images && deliveries.last?.queryResult.items.map(\.reference) == [image] && deliveries.last?.selectionState.references.isEmpty == true
        model.setSelection([image], focused: image)
        model.setQueryState(.init(search: "a", preferredColumns: 6, scrollAnchor: image, scrollOffset: 21, scrollAtTop: false))
        model.switchPage(.videos)
        checks["returnVisitRestoresQueryAndScrollWithoutOldSelectionMode"] = model.queryState == videoQuery
            && model.selectionState.references.isEmpty && model.selectionState.focusedReference == nil && !model.selectionState.isSelecting
        checks["returnVisitRevokesOldActionSession"] = model.selectionState.sessionID != originalSelection.sessionID && !model.setSelection([], expectedSessionID: originalSelection.sessionID)
        let visibleBeforeLateScroll = model.queryState
        let selectionBeforeLateScroll = model.selectionState
        let publicationsBeforeLateScroll = deliveries.count
        model.setScrollAnchor(image, offset: -22.5, atTop: false, page: .images)
        checks["settledScrollForDepartedPageDoesNotPublishOverCurrentPageOrRevokeItsAction"] = model.queryState == visibleBeforeLateScroll
            && model.selectionState == selectionBeforeLateScroll && deliveries.count == publicationsBeforeLateScroll
        let lateScrollRestored = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        _ = lateScrollRestored.switchPage(.images)
        checks["departedPageScrollIsPersistedForItsOwnReturnVisit"] = lateScrollRestored.queryState.scrollAnchor == image
            && lateScrollRestored.queryState.scrollOffset == -22.5 && lateScrollRestored.queryState.scrollAtTop == false
        // Restore the earlier independent-page geometry for the remaining
        // selection/alias/removal checks below.
        model.setScrollAnchor(image, offset: 21, atTop: false, page: .images)
        let currentSession = model.selectionState.sessionID
        model.setSelection([b], focused: b)
        checks["newSelectionRevokesLateCompletionInSamePage"] = !model.setSelection([], expectedSessionID: currentSession) && model.selectionState.references == [b]
        model.setQueryState(.init(search: "Alpha", preferredColumns: 4))
        checks["filterPrunesInvisibleSelectionWithoutRelationshipEdits"] = model.selectionState.references.isEmpty && controller.snapshot == relations
        model.setQueryState(videoQuery)
        model.switchPage(.playlist(first))
        model.setSelection([image], focused: image)
        model.setQueryState(.init(sort: .name, ascending: false, preferredColumns: 3, scrollAnchor: image, scrollOffset: -10, scrollAtTop: false))
        let memberQuery = model.queryState
        model.switchPage(.playlists)
        checks["directoryExcludesCreateCardAndKeepsSidebarRank"] = model.directoryEntries.map(\.id) == [first, second]
        let firstEntry = model.directoryEntries.first!
        checks["directoryCanonicalCountIncludesUnavailableMembers"] = firstEntry.count == 8
        checks["firstUnavailableCanonicalMemberIsCoverCandidateWithoutBorrowingHealthySecond"] = firstEntry.coverReference == missing
            && model.queryResult.items.isEmpty
        func withFirstMember(_ reference: WallpaperReference) -> UserCollectionsSnapshot {
            let reordered = relations.members.map { member -> WallpaperPlaylistMember in
                var copy = member
                if member.playlistID == first { copy.position = member.reference == reference ? -1 : member.position }
                return copy
            }
            return .init(revision: relations.revision, resetEpoch: relations.resetEpoch, playlists: relations.playlists, members: reordered, favorites: relations.favorites, recent: relations.recent,
                aliases: relations.aliases, locators: relations.locators)
        }
        // The real Store has already merged the alias member into its
        // canonical identity. Reorder that stored member, not the retired key.
        checks["aliasStoreSnapshotUsesCanonicalMemberBeforeCoverOwnerProbe"] = relations.members.contains { $0.playlistID == first && $0.reference == steam }
            && !relations.members.contains { $0.playlistID == first && $0.reference == backing }
        let backingFirst = withFirstMember(steam)
        let canonicalDirectory = try WallpaperLibraryQuery.directory(state: .init(), catalog: catalog, relationships: backingFirst)
        checks["firstCanonicalAliasUsesRealPublishedProviderOwnerAndDeduplicatesCount"] = canonicalDirectory.first?.coverReference == steam
            && canonicalDirectory.first?.count == 8
        var backingOnly = catalog
        backingOnly.downloads.removeAll { $0.reference == steam }
        let fallbackDirectory = try WallpaperLibraryQuery.directory(state: .init(), catalog: backingOnly, relationships: backingFirst)
        checks["firstAliasBackingUsesRealThumbnailOwnerNotCanonicalProvider"] = fallbackDirectory.first?.coverReference == backing
            && fallbackDirectory.first?.count == firstEntry.count
        let videoPreviewOnly = WallpaperContentItem(reference: noCover, providerReference: noCover, locator: .init(), title: "Only moving preview", kind: .video,
            publishedAvailability: .available, capabilities: [.inspect], metadata: .init(previewVideoURL: URL(string: "https://example.invalid/preview.mp4")),
            acquisition: .idle, update: .idle, aliases: [])
        var movingOnly = catalog
        movingOnly.downloads = [videoPreviewOnly]
        checks["movingPreviewFirstRetainsIdentityInsteadOfBorrowingLaterStaticCover"] = try WallpaperLibraryQuery.directory(state: .init(), catalog: movingOnly, relationships: withFirstMember(noCover)).first?.coverReference == noCover
        checks["temporaryMemberSortDoesNotChangeManualFirstCoverIdentity"] = firstEntry.coverReference == missing && memberQuery.sort == .name
        model.setDirectoryScrollAnchor(first, offset: -6, atTop: false)
        for sort in [WallpaperLibrarySort.name, .createdAt, .modifiedAt, .fileSize] {
            let query = WallpaperLibraryQueryState(sort: sort, ascending: false, preferredColumns: 4)
            checks["retiredDirectorySortCannotReplaceRankOrder-\(sort.rawValue)"] = model.setQueryState(query)
                && model.directoryEntries.map(\.id) == [first, second] && model.permitsDirectoryReordering
                && model.queryState == query
        }
        let entries = model.directoryEntries
        let validDirectoryQuery = model.queryState
        checks["directoryDoesNotSilentlyIgnoreUnsupportedMediaFilter"] = !model.setQueryState(.init(kinds: [.scene])) && model.directoryEntries == entries && model.queryState == validDirectoryQuery
        model.setQueryState(.init(search: "alpha"))
        checks["directorySearchFiltersOnlyDirectoryNotMembers"] = model.directoryEntries.map(\.id) == [second] && controller.snapshot == relations
        do {
            let directoryDefaults = UserDefaults(suiteName: suite + ".directory-search")!
            defer { directoryDefaults.removePersistentDomain(forName: suite + ".directory-search") }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: directoryDefaults)
            let date = Date(timeIntervalSince1970: 130)
            let extras = (0..<4).map { WallpaperPlaylist(name: "Gallery \($0)", createdAt: date, sidebarRank: $0) }
            let lists = [
                WallpaperPlaylist(id: first, name: "Library duplicate", createdAt: date, sidebarRank: 9),
                WallpaperPlaylist(id: first, name: "Café Horizon", createdAt: date, sidebarRank: 0),
                WallpaperPlaylist(id: second, name: "Café Moon", createdAt: date, sidebarRank: 5)
            ] + extras
            var rows = [WallpaperPlaylistMember(playlistID: first, reference: steam, position: Int.max, addedAt: date),
                        .init(playlistID: first, reference: steam, position: Int.max, addedAt: date),
                        .init(playlistID: second, reference: missing, position: 1, addedAt: date)]
            rows += extras.flatMap { playlist in
                    refs.map { WallpaperPlaylistMember(playlistID: playlist.id, reference: $0, position: 0, addedAt: date) }
                }
            let sparse = UserCollectionsSnapshot(revision: 2, resetEpoch: relations.resetEpoch, playlists: lists,
                members: rows, favorites: [], recent: [], aliases: [], locators: [])
            var backingCatalog = catalog
            backingCatalog.videos.insert(item(steam, owner: backing), at: 0)
            backingCatalog.downloads.removeAll { $0.reference == steam }
            checks["directory-search-preserves-first-rank-of-a-hidden-duplicate-id"] =
                view.update(catalog: backingCatalog, relationships: sparse) && view.switchPage(.playlists)
                && view.setQueryState(.init(search: "  cafe  "))
                && view.directoryEntries.map(\.id) == [second, first] && view.directoryEntries.map(\.count) == [1, 1]
            checks["no-match-directory-search-does-not-become-a-load-error"] =
                view.setQueryState(.init(search: "No playlist")) && view.directoryEntries.isEmpty && view.lastError == nil
            checks["single-hit-directory-search-resolves-the-current-backing-cover"] =
                view.setQueryState(.init(search: "HORIZON")) && view.directoryEntries.count == 1
                && view.directoryEntries.first?.coverReference == backing
            backingCatalog.revision += 1
            backingCatalog.downloads.append(item(steam, kind: .scene))
            checks["single-hit-directory-search-uses-published-native-cover-on-next-receipt"] =
                view.update(catalog: backingCatalog, relationships: sparse) && view.directoryEntries.count == 1
                && view.directoryEntries.first?.coverReference == steam && view.directoryEntries.first?.count == 1
            let current = WallpaperLibraryPresentationState.DirectoryRevision(backingCatalog, sparse)
            checks["filtered-directory-cannot-supply-full-artwork-facts"] =
                view.state.unfilteredDirectoryEntries(matching: current) == nil
            let full = try WallpaperLibraryQuery.directory(state: .init(), catalog: backingCatalog, relationships: sparse)
            let blank = view.setQueryState(.init(search: "  \n", sort: .fileSize, ascending: false, preferredColumns: 6))
            view.setDirectoryScrollAnchor(second, offset: -9, atTop: false)
            checks["complete-directory-artwork-facts-share-current-count-order-and-cover"] =
                blank && view.state.unfilteredDirectoryEntries(matching: current) == full && view.directoryEntries == full
                && view.directoryScrollAnchor == second && view.directoryScrollOffset == -9
            let accepted = view.directoryEntries
            checks["warm-directory-layout-retains-existing-rows-and-offset"] =
                view.setQueryState(.init(search: " ", sort: .name, preferredColumns: 4))
                && view.directoryEntries.span.isIdentical(to: accepted.span)
                && view.directoryScrollAnchor == second && view.directoryScrollOffset == -9
            checks["warm-cross-site-directory-return-retains-existing-rows-and-offset"] =
                view.switchPage(.pixiv) && view.switchPage(.playlists)
                && view.directoryEntries.span.isIdentical(to: accepted.span)
                && view.directoryScrollAnchor == second && view.directoryScrollOffset == -9
            checks["warm-directory-reuse-does-not-admit-facets"] =
                !view.setQueryState(.init(search: " ", kinds: [.scene]))
                && view.directoryEntries == full && view.lastError != nil
            var replacement = backingCatalog
            replacement.downloads.removeAll { $0.reference == steam }
            checks["same-revision-input-off-directory-revokes-existing-rows"] =
                view.switchPage(.wallhaven) && view.update(catalog: replacement, relationships: sparse)
                && view.switchPage(.playlists) && view.directoryEntries.first { $0.id == first && $0.coverReference == backing } != nil
            checks["same-revision-input-on-directory-replaces-existing-rows"] =
                view.update(catalog: backingCatalog, relationships: sparse) && view.directoryEntries == full
            precondition(view.setQueryState(.init(search: "HORIZON")) && view.directoryEntries.count == 1)
            let filtered = view.directoryEntries
            precondition(view.switchPage(.wallhaven) && view.switchPage(.playlists))
            checks["filtered-warm-return-reuses-rows-but-not-unfiltered-artwork-facts"] =
                view.directoryEntries.span.isIdentical(to: filtered.span)
                && view.state.unfilteredDirectoryEntries(matching: current) == nil
            precondition(view.setQueryState(.init()) && view.directoryEntries == full)
            var newerCatalog = backingCatalog; newerCatalog.revision += 1
            let differentEpoch = UserCollectionsSnapshot(revision: sparse.revision, resetEpoch: UUID(), playlists: [],
                members: [], favorites: [], recent: [], aliases: [], locators: [])
            let bad = UserCollectionsSnapshot(revision: sparse.revision + 1, resetEpoch: sparse.resetEpoch, playlists: lists,
                members: rows, favorites: [], recent: [], aliases: [
                    .init(alias: steam, canonical: missing, proof: .explicitUserRelocation),
                    .init(alias: steam, canonical: backing, proof: .explicitUserRelocation)
                ], locators: [])
            checks["directory-artwork-rejects-different-catalog-or-reset-even-before-render"] =
                view.state.unfilteredDirectoryEntries(matching: .init(newerCatalog, sparse)) == nil
                && view.state.unfilteredDirectoryEntries(matching: .init(backingCatalog, differentEpoch)) == nil
            checks["failed-directory-receipt-keeps-only-previously-accepted-artwork-facts"] =
                !view.update(catalog: newerCatalog, relationships: bad) && view.lastError != nil
                && view.state.unfilteredDirectoryEntries(matching: .init(backingCatalog, bad)) == nil
                && view.state.unfilteredDirectoryEntries(matching: current) == full
            checks["directory-facts-are-not-admitted-from-the-inactive-page"] =
                view.switchPage(.videos) && view.directoryEntries == full
                && view.state.unfilteredDirectoryEntries(matching: current) == nil
            checks["empty-accepted-reset-directory-is-a-complete-artwork-result"] =
                view.update(catalog: newerCatalog, relationships: differentEpoch) && view.switchPage(.playlists)
                && view.state.unfilteredDirectoryEntries(matching: .init(newerCatalog, differentEpoch)) == []
                && view.state.unfilteredDirectoryEntries(matching: current) == nil && view.directoryScrollAnchor == nil
        }
        model.switchPage(.playlist(first))
        checks["directoryQueryDoesNotLeakIntoMemberPage"] = model.queryState == memberQuery && model.queryResult.items.count == 8
        model.setSelection([image], focused: image)
        let renameSession = model.selectionState.sessionID
        let renameMetadata = controller.snapshot.playlists.first { $0.id == first }!.metadata
        var renamedMetadata = renameMetadata; renamedMetadata.name = "Renamed"
        try await controller.perform(.editPlaylistMetadata(id: first, expected: renameMetadata,
            replacement: renamedMetadata, coverAsset: nil, at: Date(timeIntervalSince1970: 500)))
        relations = controller.snapshot
        model.update(catalog: catalog, relationships: relations)
        checks["renamePreservesPageQueryAnchorAndSelectionSession"] = model.page == .playlist(first) && model.queryState == memberQuery && model.selectionState.sessionID == renameSession && model.selectionState.references == [image]
        // Alias redirection changes relationship identity, never the source command.
        model.switchPage(.videos)
        model.setSelection([b], focused: b)
        model.setScrollAnchor(b, offset: -17.25, atTop: false)
        try await controller.perform(.linkAlias(.init(alias: b, canonical: a, proof: .explicitUserRelocation), Date(timeIntervalSince1970: 600)))
        relations = controller.snapshot
        model.update(catalog: catalog, relationships: relations)
        checks["aliasUpdateCanonicalizesSelectionAndScrollAnchor"] = model.selectionState.references == [a] && model.selectionState.focusedReference == a && model.queryState.scrollAnchor == a
            && model.queryState.scrollOffset == -17.25 && model.queryState.scrollAtTop == false
        let beforeItems = model.queryResult.items
        let beforeSelection = model.selectionState
        let invalid = UserCollectionsSnapshot(revision: relations.revision + 5, resetEpoch: relations.resetEpoch, playlists: relations.playlists, members: relations.members, favorites: [], recent: [],
            aliases: [.init(alias: b, canonical: a, proof: .explicitUserRelocation), .init(alias: b, canonical: image, proof: .explicitUserRelocation)], locators: [])
        checks["queryFailureKeepsLastValidItemsPageAndSelection"] = !model.update(catalog: .init(), relationships: invalid)
            && model.relationshipsRevision == relations.revision && model.queryResult.items == beforeItems && model.selectionState == beforeSelection && model.page == .videos
        checks["failedInputDoesNotReplaceLastValidQueryAuthority"] = model.setQueryState(videoQuery) && model.queryResult.items == beforeItems && model.lastError == nil
        catalog.videos.removeAll { $0.reference == a || $0.reference == b }
        catalog.revision += 1 // A published row removal advances the catalog projection key.
        checks["samePageRemovalPrunesSelectionButRetainsOtherPageSession"] = model.update(catalog: catalog, relationships: relations)
            && model.queryResult.items.map(\.reference) == [nfc, nfd] && model.selectionState.references.isEmpty
            && model.selectionState.focusedReference == nil && model.selectionState.sessionID != beforeSelection.sessionID
        model.switchPage(.images)
        checks["otherPageDensityAndScrollGeometryRestoreWithoutRetiredSelection"] = model.selectionState.references.isEmpty
            && !model.selectionState.isSelecting
            && model.queryState.preferredColumns == 6 && model.queryState.scrollOffset == 21 && model.queryState.scrollAtTop == false
        model.switchPage(.workshop)
        model.setSelection([steam], focused: steam)
        model.update(catalog: catalog, relationships: relations)
        checks["remoteSelectionNotErasedByAbsentLocalCatalog"] = model.selectionState.references == [steam]
        model.switchPage(.playlist(first))
        try await controller.perform(.deletePlaylist(first))
        model.update(catalog: catalog, relationships: controller.snapshot)
        checks["deletingCurrentPlaylistReturnsDirectoryNotAnotherSource"] = model.page == .playlists && model.directoryEntries.map(\.id) == [second]
        checks["deletedDirectoryAnchorAndItsOffsetAreRetired"] = model.directoryScrollAnchor == nil
            && model.directoryScrollOffset == nil && model.directoryScrollAtTop == nil
        let afterPlaylistDeletion = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        let stateAfterPlaylistDeletion = model.queryState
        model.setScrollAnchor(image, offset: -10, atTop: false, page: .playlist(first))
        let pagesAfterDeletedReceipt = try persistedQueryPages(defaults)
        checks["lateScrollForDeletedPlaylistCannotRecreateItsRetiredQuery"] = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == afterPlaylistDeletion
            && model.page == .playlists && model.queryState == stateAfterPlaylistDeletion
            && pagesAfterDeletedReceipt.contains(.playlist(first)) == false
        model.setDirectoryScrollAnchor(second, offset: 11.5, atTop: true)
        model.setQueryState(.init(search: "Alpha", sort: .name, preferredColumns: 4))
        let restored = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        checks["settingsRestorePageQueryAndIndependentDirectoryAnchor"] = restored.page == .playlists && restored.queryState == model.queryState && restored.directoryScrollAnchor == second
            && restored.directoryScrollOffset == 11.5 && restored.directoryScrollAtTop == true
        model.switchPage(.playlist(second))
        model.setQueryState(.init(search: "preserve on recovery", preferredColumns: 4))
        let recoverySettings = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        let recovering = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        recovering.update(catalog: catalog, relationships: initial, relationshipsKnown: false)
        checks["unreadableRelationshipsCannotEraseSavedPlaylistPageOrQuery"] = recovering.page == .playlist(second)
            && recovering.queryState.search == "preserve on recovery" && recovering.queryResult.items.isEmpty
            && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == recoverySettings
        recovering.update(catalog: catalog, relationships: controller.snapshot)
        checks["laterKnownRelationshipsRestoreSavedPlaylistWithoutFalseDeletion"] = recovering.page == .playlist(second)
            && recovering.queryState.search == "preserve on recovery"
        model.switchPage(.playlists)
        for version in [1, 2, 3] {
            let isolated = UserDefaults(suiteName: suite + ".obsolete-ui-\(version)")!
            defer { isolated.removePersistentDomain(forName: suite + ".obsolete-ui-\(version)") }
            let page = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WallpaperLibraryPage.playlist(second)))
            let oldQuery = WallpaperLibraryQueryState(search: "obsolete", sort: .sourceOrder, preferredColumns: 4)
            let query = try JSONSerialization.jsonObject(with: JSONEncoder().encode(oldQuery))
            let bytes = try JSONSerialization.data(withJSONObject: ["version": version, "page": page,
                "queries": [["page": page, "query": query]]])
            isolated.set(bytes, forKey: WallpaperLibraryPresentation.settingsKey)
            let fresh = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            checks["obsolete-v\(version)-ui-cache-is-not-migrated"] = fresh.page == .videos && fresh.queryState == .init()
                && fresh.lastError == nil && isolated.data(forKey: WallpaperLibraryPresentation.settingsKey) == bytes
            fresh.switchPage(.playlist(second))
            fresh.setQueryState(.init(sort: .addedAt, ascending: true, preferredColumns: 4))
            let reopened = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            checks["current-ui-cache-keeps-explicit-join-time-ascending-after-obsolete-v\(version)"] = reopened.page == .playlist(second)
                && reopened.queryState == .init(sort: .addedAt, ascending: true, preferredColumns: 4)
        }
        let raw = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)!
        let mixedFilter = WallpaperLibraryQueryState(search: "mixed filters", providers: [.steamWorkshop, .pixabay], kinds: [.video, .scene],
            sort: .name, preferredColumns: 4, scrollOffset: -7, scrollAtTop: false)
        let mixedDownloadsPage = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WallpaperLibraryPage.downloads))
        let mixedPlaylistPage = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WallpaperLibraryPage.playlist(second)))
        var mixedQueryObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mixedFilter)) as! [String: Any]
        mixedQueryObject.removeValue(forKey: "ratings")
        mixedQueryObject.removeValue(forKey: "resolutions")
        mixedQueryObject["statuses"] = ["playable", "retired-value"]
        mixedQueryObject["showsAdultContent"] = false
        let mixedState: [String: Any] = ["version": 4, "page": mixedDownloadsPage,
            "queries": [["page": mixedDownloadsPage, "query": mixedQueryObject], ["page": mixedPlaylistPage, "query": mixedQueryObject]]]
        defaults.set(try JSONSerialization.data(withJSONObject: mixedState), forKey: WallpaperLibraryPresentation.settingsKey)
        let migratedMixed = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        migratedMixed.update(catalog: catalog, relationships: controller.snapshot)
        var expectedDownloads = mixedFilter; expectedDownloads.ratings = [.safe, .sensitive, .unknown]
        checks["v4-downloads-migrate-hidden-adult-and-ignore-retired-status-values"] =
            migratedMixed.queryState == expectedDownloads && migratedMixed.lastError == nil
        migratedMixed.switchPage(.playlist(second))
        checks["v4-custom-playlist-ignores-legacy-download-adult-switch"] = migratedMixed.queryState == mixedFilter
        var expectedPlaylist = mixedFilter
        expectedPlaylist.ratings = [.adult, .unknown]
        expectedPlaylist.resolutions = [.portrait4k, .other]
        _ = migratedMixed.setQueryState(expectedPlaylist)
        let reopenedMixed = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        checks["current-multiselect-page-settings-retain-all-facets-after-reopening"] =
            reopenedMixed.page == .playlist(second) && reopenedMixed.queryState == expectedPlaylist
            && reopenedMixed.switchPage(.downloads) && reopenedMixed.queryState == expectedDownloads
        let migratedBytes = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)!
        let migratedEnvelope = try JSONSerialization.jsonObject(with: migratedBytes) as! [String: Any]
        let migratedQueries = migratedEnvelope["queries"] as! [[String: Any]]
        checks["v4-save-emits-only-current-facets-after-migration"] = migratedEnvelope["version"] as? Int == 4
            && migratedQueries.count == 2 && migratedQueries.allSatisfy {
                guard let query = $0["query"] as? [String: Any] else { return false }
                return query["ratings"] != nil && query["resolutions"] != nil
                    && query["statuses"] == nil && query["showsAdultContent"] == nil
            }
        mixedQueryObject["ratings"] = [String]()
        let explicitRatings: [String: Any] = ["version": 4, "page": mixedDownloadsPage,
            "queries": [["page": mixedDownloadsPage, "query": mixedQueryObject]]]
        defaults.set(try JSONSerialization.data(withJSONObject: explicitRatings), forKey: WallpaperLibraryPresentation.settingsKey)
        checks["explicit-unrestricted-ratings-take-precedence-over-legacy-adult-switch"] =
            WallpaperLibraryPresentation(collections: controller, defaults: defaults).queryState == mixedFilter
        defaults.set(raw, forKey: WallpaperLibraryPresentation.settingsKey)
        var saved = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        checks["settingsPersistNoMediaOrRelationshipSnapshot"] = Set(saved.keys).isSubset(of: ["version", "page", "queries", "directoryScrollAnchor", "directoryScrollOffset", "directoryScrollAtTop"]) && saved["relationships"] == nil
        saved["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: saved)
        defaults.set(future, forKey: WallpaperLibraryPresentation.settingsKey)
        let unsupported = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        unsupported.switchPage(.images)
        unsupported.setQueryState(.init(search: "local browsing"))
        unsupported.update(catalog: catalog, relationships: controller.snapshot)
        checks["futureSettingsRemainByteIdenticalDuringReadOnlyRecovery"] = !unsupported.canEditCollections && unsupported.page == .images && unsupported.lastError != nil && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == future
        let corrupt = Data([0xFF, 0x00, 0x2A])
        defaults.set(corrupt, forKey: WallpaperLibraryPresentation.settingsKey)
        let brokenJSON = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        brokenJSON.switchPage(.downloads)
        checks["corruptSettingsDataNotReplacedByFreshPage"] = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == corrupt && brokenJSON.lastError != nil
        defaults.set("bad original raw", forKey: WallpaperLibraryPresentation.settingsKey)
        let damaged = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        damaged.switchPage(.favorites)
        checks["damagedSettingsTypeNotOverwrittenWithEmptyDefaults"] = defaults.string(forKey: WallpaperLibraryPresentation.settingsKey) == "bad original raw" && damaged.lastError != nil
        checks["viewOperationsNeverChangeStoreOrPlaybackMetadata"] = try await store.snapshot() == controller.snapshot && controller.snapshot.recent.isEmpty
        let resetSuite = "mwx.presentation.reset." + UUID().uuidString
        let resetDefaults = UserDefaults(suiteName: resetSuite)!
        defer { resetDefaults.removePersistentDomain(forName: resetSuite) }
        let resetModel = WallpaperLibraryPresentation(collections: controller, defaults: resetDefaults)
        resetModel.update(catalog: catalog, relationships: controller.snapshot)
        resetModel.switchPage(.playlist(second))
        resetModel.setQueryState(.init(search: "must not revive after reset", preferredColumns: 3,
            scrollAnchor: image, scrollOffset: -31, scrollAtTop: false))
        resetModel.switchPage(.videos)
        resetModel.setSelection([nfc], focused: nfc, isSelecting: true)
        resetModel.setScrollAnchor(nfc, offset: -15, atTop: false)
        resetModel.setDirectoryScrollAnchor(second, offset: 23, atTop: false)
        let oldVideoSession = resetModel.selectionState.sessionID
        resetModel.switchPage(.workshop)
        resetModel.setSelection([steam], focused: steam, isSelecting: true)
        resetModel.setScrollAnchor(steam, offset: 8, atTop: true)
        let oldRemoteSession = resetModel.selectionState.sessionID
        try await controller.reset()
        // A source may publish its old catalog after relationship reset. Those
        // unchanged IDs cannot restore a selection receipt from the old epoch.
        resetModel.update(catalog: catalog, relationships: controller.snapshot)
        checks["realStoreResetClearsRemoteSelectionAndRevokesReceipt"] = resetModel.selectionState.references.isEmpty
            && !resetModel.selectionState.isSelecting && resetModel.selectionState.sessionID != oldRemoteSession
            && resetModel.queryState.scrollAnchor == nil && resetModel.queryState.scrollOffset == nil && resetModel.queryState.scrollAtTop == nil
            && resetModel.directoryScrollAnchor == nil && resetModel.directoryScrollOffset == nil && resetModel.directoryScrollAtTop == nil
        let afterResetSettings = resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        let afterResetQuery = resetModel.queryState
        resetModel.setScrollAnchor(image, offset: -31, atTop: false, page: .playlist(second))
        let pagesAfterResetReceipt = try persistedQueryPages(resetDefaults)
        checks["lateScrollForResetDeletedPlaylistCannotRecreateItsPreviousQueryOrGeometry"] = resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == afterResetSettings
            && resetModel.queryState == afterResetQuery && pagesAfterResetReceipt.contains(.playlist(second)) == false
        resetModel.setSelection([steam], focused: steam)
        checks["oldRemoteCompletionCannotClearNewEpochSelection"] = !resetModel.setSelection([], expectedSessionID: oldRemoteSession)
            && resetModel.selectionState.references == [steam]
        resetModel.switchPage(.videos)
        checks["resetRevokesInactivePageSelectionDespiteLateCatalog"] = resetModel.selectionState.references.isEmpty
            && resetModel.selectionState.sessionID != oldVideoSession
            && resetModel.queryState.scrollAnchor == nil && resetModel.queryState.scrollOffset == nil && resetModel.queryState.scrollAtTop == nil
        resetModel.setSelection([nfc], focused: nfc)
        let newVideoSession = resetModel.selectionState.sessionID
        resetModel.update(catalog: catalog, relationships: controller.snapshot)
        checks["oldVideoCompletionCannotClearStableNewEpochSelection"] = !resetModel.setSelection([], expectedSessionID: oldVideoSession)
            && resetModel.selectionState.references == [nfc] && resetModel.selectionState.sessionID == newVideoSession
        resetModel.setScrollAnchor(nfc, offset: -12, atTop: false)
        let stableAnchorData = resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        var anchorPublications = 0
        let anchorSubscription = resetModel.$state.dropFirst().sink { _ in anchorPublications += 1 }
        for _ in 0..<20 { resetModel.setScrollAnchor(nfc, offset: -12, atTop: false) }
        checks["identicalScrollGeometryDoesNotRepublishPageOrPersist"] = anchorPublications == 0
            && resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == stableAnchorData
        resetModel.setScrollAnchor(nfc, offset: -13, atTop: false)
        checks["withinRowOffsetChangeIsRetainedWithoutChangingSelection"] = anchorPublications == 1
            && resetModel.queryState.scrollOffset == -13 && resetModel.selectionState.references == [nfc]
        resetModel.setScrollAnchor(nfc, offset: -13, atTop: true)
        checks["trueTopIsDistinctFromFirstReferenceWithSameOffset"] = anchorPublications == 2 && resetModel.queryState.scrollAtTop == true
        resetModel.setScrollAnchor(steam, offset: 0, atTop: false)
        checks["crossingToAnotherFirstVisibleRowPublishesOneNewAnchor"] = anchorPublications == 3
            && resetModel.queryState.scrollAnchor == steam && resetModel.queryState.scrollOffset == 0 && resetModel.queryState.scrollAtTop == false
        anchorSubscription.cancel()
        let validGeometry = resetModel.queryState
        let validGeometryData = resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        resetModel.setScrollAnchor(steam, offset: .nan, atTop: false)
        resetModel.setDirectoryScrollAnchor(second, offset: .infinity, atTop: false)
        checks["nonFiniteScrollUpdatesCannotPoisonPersistedViewState"] = resetModel.queryState == validGeometry
            && resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == validGeometryData
            && resetModel.directoryScrollOffset == nil && resetModel.lastError != nil
        var invalidDensity = validGeometry; invalidDensity.preferredColumns = 2
        checks["outOfRangeDensityCannotReplaceValidPageState"] = !resetModel.setQueryState(invalidDensity)
            && resetModel.queryState == validGeometry && resetDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == validGeometryData
        resetModel.switchPage(.images)
        resetModel.setQueryState(.init(search: "no result", preferredColumns: 3))
        resetModel.setEditingAllowed(false)
        resetModel.resetViewState()
        checks["explicitViewResetReprojectsLastAcceptedCatalogWithoutWaitingForPublisher"] = resetModel.page == .videos
            && resetModel.queryState == .init() && resetModel.queryResult.items.map(\.reference) == [backing, nfc, nfd]
            && resetModel.selectionState.references.isEmpty && !resetModel.selectionState.isSelecting
        let resetBadInput = UserCollectionsSnapshot(revision: controller.snapshot.revision, resetEpoch: controller.snapshot.resetEpoch,
            playlists: [], members: [], favorites: [], recent: [],
            aliases: [.init(alias: nfc, canonical: nfd, proof: .explicitUserRelocation),
                      .init(alias: nfc, canonical: image, proof: .explicitUserRelocation)], locators: [])
        _ = resetModel.update(catalog: .init(), relationships: resetBadInput)
        resetModel.resetViewState()
        checks["explicitViewResetNeverPromotesLastRejectedQueryInput"] = resetModel.queryResult.items.map(\.reference) == [backing, nfc, nfd]
        let one = ref(.steamWorkshop, "one"), two = ref(.pixabay, "two"), three = ref(.steamWorkshop, "three")
        func removalCatalog(_ revision: UInt64, _ references: [WallpaperReference]) -> WallpaperLibraryCatalog {
            let names = [one: "A", two: "B-Test-Playable", three: "C"]
            return .init(videos: [item(nfc)], downloads: references.map { item($0, title: names[$0]) }, revision: revision)
        }
        func deletionModel(_ catalog: WallpaperLibraryCatalog) -> WallpaperLibraryPresentation {
            defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
            let view = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
            view.update(catalog: catalog, relationships: controller.snapshot)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name))
            return view
        }
        do {
            let old = removalCatalog(10, [one, two, three]), view = deletionModel(old)
            view.setSelection([one, two], focused: one, isSelecting: true)
            let receipt = view.beginRemoval([one, two], from: .downloads)
            let original = view.selectionState
            view.completeRemoval(receipt, succeeded: [one])
            checks["deletionReceiptDoesNotInventCatalogOrPruneBeforeSourcePublication"] = view.queryResult.items.map(\.reference) == [one, two, three]
                && view.selectionState == original
            view.update(catalog: removalCatalog(11, [two, three]), relationships: controller.snapshot)
            checks["mixedPartialRemovalRetainsFailedSelectionFocusAndMultiselect"] = view.queryResult.items.map(\.reference) == [two, three]
                && view.selectionState.references == [two] && view.selectionState.focusedReference == two && view.selectionState.isSelecting
            checks["lateOldCatalogCannotResurrectRemovedCardOrClearFailedSelection"] = !view.update(catalog: old, relationships: controller.snapshot)
                && view.queryResult.items.map(\.reference) == [two, three] && view.selectionState.references == [two]
            let failed = view.beginRemoval([two], from: .downloads), before = view.selectionState
            view.completeRemoval(failed, succeeded: [])
            checks["allRemovalFailuresPreserveSelectionSessionFocusAndMode"] = view.selectionState == before
            view.setSelection([two], focused: two)
            let single = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(single, succeeded: [two])
            view.update(catalog: removalCatalog(12, [three]), relationships: controller.snapshot)
            checks["successfulSingleDeleteRestoresAdjacentCardInUnifiedOwner"] = view.queryResult.items.map(\.reference) == [three]
                && view.selectionState.references == [three] && view.selectionState.focusedReference == three && !view.selectionState.isSelecting
        }
        do {
            let view = deletionModel(removalCatalog(20, [one, two, three]))
            view.setSelection([three], focused: three)
            let receipt = view.beginRemoval([three], from: .downloads)
            view.update(catalog: removalCatalog(21, [one, two]), relationships: controller.snapshot)
            checks["sourceCanPruneBeforeAsynchronousRemovalCallback"] = view.selectionState.references.isEmpty
            view.completeRemoval(receipt, succeeded: [three])
            checks["lateSuccessUsesOriginalPredecessorAfterAutomaticPruning"] = view.selectionState.references == [two]
                && view.selectionState.focusedReference == two
        }
        do {
            let view = deletionModel(removalCatalog(30, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.setQueryState(.init(sort: .name, ascending: false))
            view.completeRemoval(receipt, succeeded: [one])
            view.update(catalog: removalCatalog(31, [two, three]), relationships: controller.snapshot)
            checks["deletionNeighborUsesCapturedDisplayOrderInsteadOfLaterSortIndex"] = view.queryResult.items.map(\.reference) == [three, two]
                && view.selectionState.references == [two]
        }
        do {
            let view = deletionModel(removalCatalog(40, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            view.setQueryState(.init(search: "B-Test-Playable", sort: .name))
            checks["searchHidingADeletedTargetIsNotSourceDeletionEvidence"] = view.selectionState.references.isEmpty
                && view.queryResult.items.map(\.reference) == [two]
            view.setQueryState(.init(sort: .name))
            view.update(catalog: removalCatalog(41, [two, three]), relationships: controller.snapshot)
            checks["receiptSurvivesOnlyAutomaticFilterPruningUntilRealAbsence"] = view.selectionState.references == [two]
        }
        do {
            let name = suite + ".download-presence", isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            let input = UserCollectionsSnapshot(revision: 5, resetEpoch: relations.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [], locators: [])
            var current = removalCatalog(45, [one, two, three])
            current.downloads.append(item(one, title: "A", owner: backing))
            view.update(catalog: current, relationships: input)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name, scrollAnchor: two, scrollOffset: -12))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            view.setQueryState(.init(sort: .name, ascending: false, scrollAnchor: two, scrollOffset: -12))
            current.revision += 1
            current.excludedDownloadReferences = [one]
            view.update(catalog: current, relationships: input)
            checks["download-removal-keeps-waiting-if-another-provider-still-admits-the-reference"] =
                view.selectionState.focusedReference == one && view.queryResult.items.contains { $0.reference == one }
            current.revision += 1
            current.sessionHiddenDownloadReferences = [one]
            view.update(catalog: current, relationships: input)
            checks["download-removal-uses-real-hide-and-captured-neighbor-with-original-anchor"] =
                view.queryResult.items.map(\.reference) == [three, two] && view.selectionState.focusedReference == two
                    && view.queryState.scrollAnchor == two && view.queryState.scrollOffset == -12
        }
        do {
            let name = suite + ".receipt-cycle", isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            let empty = UserCollectionsSnapshot(revision: 30, resetEpoch: relations.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [], locators: [])
            view.update(catalog: removalCatalog(46, [one, two, three]), relationships: empty)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            let ghost = ref(.pixabay, "cycle outside current catalog")
            let cycle = UserCollectionsSnapshot(revision: 31, resetEpoch: empty.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [.init(alias: two, canonical: ghost, proof: .explicitUserRelocation),
                    .init(alias: ghost, canonical: two, proof: .explicitUserRelocation)], locators: [])
            let accepted = view.update(catalog: removalCatalog(47, [one, three]), relationships: cycle)
            let previous = view.selectionState
            view.completeRemoval(receipt, succeeded: [one])
            checks["waiting-download-receipt-still-validates-captured-aliases-before-existence"] =
                accepted && view.lastError != nil && view.selectionState == previous && view.queryResult.items.map(\.reference) == [one, three]
        }
        do {
            let view = deletionModel(removalCatalog(50, [one, two, three]))
            view.setSelection([three], focused: three)
            let receipt = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(receipt, succeeded: [two])
            view.update(catalog: removalCatalog(51, [one, three]), relationships: controller.snapshot)
            checks["contextDeleteOfUnselectedCardDoesNotStealExistingSelection"] = view.selectionState.references == [three]
                && view.selectionState.focusedReference == three
            view.setSelection([])
            let noSelection = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(noSelection, succeeded: [one])
            view.update(catalog: removalCatalog(52, [three]), relationships: controller.snapshot)
            checks["contextDeleteWithoutSelectionDoesNotInventAdjacentSelection"] = view.selectionState.references.isEmpty
        }
        do {
            let view = deletionModel(removalCatalog(60, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.update(catalog: removalCatalog(61, [two, three]), relationships: controller.snapshot)
            view.setSelection([three], focused: three)
            view.completeRemoval(receipt, succeeded: [one])
            checks["newUserSelectionRevokesOldDeletionAfterAutomaticPruning"] = view.selectionState.references == [three]
            let later = view.beginRemoval([three], from: .downloads)
            view.switchPage(.videos)
            view.setSelection([nfc], focused: nfc)
            view.completeRemoval(later, succeeded: [three])
            checks["oldPageDeletionCompletionCannotChangeNewPageSelection"] = view.page == .videos && view.selectionState.references == [nfc]
            view.switchPage(.downloads)
            view.update(catalog: removalCatalog(62, [two]), relationships: controller.snapshot)
            checks["returnVisitDoesNotReactivateOldDeletionReceipt"] = view.selectionState.references.isEmpty
        }
        do {
            let view = deletionModel(removalCatalog(70, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            var reimported = removalCatalog(71, [one, two, three])
            reimported.downloads[0] = item(one, title: "A reimported")
            view.update(catalog: reimported, relationships: controller.snapshot)
            checks["sameIDReimportWithoutObservedAbsenceDoesNotForceNeighborOrHideSource"] = view.selectionState.references == [one]
                && view.queryResult.items.contains { $0.reference == one && $0.title == "A reimported" }
            view.setSelection([three], focused: three)
            view.update(catalog: removalCatalog(72, [two, three]), relationships: controller.snapshot)
            checks["explicitSelectionEndsWaitingReceiptAfterSameIDReimport"] = view.selectionState.references == [three]
        }
        do {
            let view = deletionModel(removalCatalog(80, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            let oldRelationships = controller.snapshot
            try await controller.reset()
            view.update(catalog: removalCatalog(81, [one, two, three]), relationships: controller.snapshot)
            view.setSelection([three], focused: three)
            view.completeRemoval(receipt, succeeded: [one])
            view.update(catalog: removalCatalog(82, [two, three]), relationships: controller.snapshot)
            checks["resetRevokesDeletionReceiptBeforeLaterSourceAbsence"] = view.selectionState.references == [three]
            checks["lateRelationshipSnapshotCannotRestorePreResetSelectionAuthority"] = !view.update(catalog: removalCatalog(83, [one, two, three]), relationships: oldRelationships)
                && view.selectionState.references == [three] && view.queryResult.items.map(\.reference) == [two, three]
        }
        do {
            let view = deletionModel(removalCatalog(90, [one, two, three]))
            view.setSelection([one], focused: one)
            let old = view.beginRemoval([one], from: .downloads)
            let latest = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(old, succeeded: [one])
            view.update(catalog: removalCatalog(91, [two, three]), relationships: controller.snapshot)
            view.completeRemoval(latest, succeeded: [])
            checks["newExplicitRemovalRetiresOlderWaitingSelectionAdjustment"] = view.selectionState.references.isEmpty
                && view.queryResult.items.map(\.reference) == [two, three]
        }
        do {
            let name = suite + ".same-selection", defaults = UserDefaults(suiteName: suite + ".same-selection")!
            defer { defaults.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
            let rows = (0..<5000).map { item(.init(provider: .videoLibrary, sourceID: "repeat-\($0)")) }
            _ = view.update(catalog: .init(videos: rows, revision: 1), relationships: controller.snapshot)
            let target = rows.last!.reference
            view.setSelection([target], focused: target)
            let lease = view.selectionState.sessionID
            var publications = 0
            let observation = view.$state.dropFirst().sink { _ in publications += 1 }
            defer { observation.cancel() }
            let accepted = (0..<100).allSatisfy { _ in view.setSelection([target], focused: target, expectedSessionID: lease) }
            checks["sameSelectionReusesLeaseWithoutRepublishingLargePage"] = accepted && publications == 0
                && view.selectionState.sessionID == lease && view.selectionState.focusedReference == target
            publications = 0
            checks["sameSelectionStillRejectsStaleSession"] = !view.setSelection([target], focused: target, expectedSessionID: UUID())
                && publications == 0
            let missing = WallpaperReference(provider: .videoLibrary, sourceID: "not-visible")
            view.setSelection([missing], focused: missing)
            checks["changedSelectionStillPrunesUnknownReferencesAndPublishes"] = publications == 1
                && view.selectionState.references.isEmpty && view.selectionState.focusedReference == nil
            var gesture = view.selectionState
            let pair: Set<WallpaperReference> = [rows[0].reference, rows[1].reference]
            gesture.isSelecting = true
            gesture.references = pair
            gesture.focusedReference = target
            let acceptedID = view.acceptSelection(gesture)
            checks["early-multi-hit-does-not-drop-late-unselected-focus"] = acceptedID == view.selectionState.sessionID
                && view.selectionState.references == pair && view.selectionState.focusedReference == target && publications == 2
            gesture.references.insert(missing)
            checks["old-selection-cannot-replace-the-new-gesture"] = view.acceptSelection(gesture) == nil && publications == 2
            gesture.sessionID = view.selectionState.sessionID
            checks["invisible-multi-extras-do-not-revoke-the-same-gesture"] = view.acceptSelection(gesture) == acceptedID && publications == 2
            let reduced = WallpaperLibraryCatalog(videos: Array(rows.prefix(2)), revision: 2)
            checks["refresh-can-prune-only-the-independent-focus"] = view.update(catalog: reduced, relationships: controller.snapshot)
                && view.selectionState.references == pair && view.selectionState.focusedReference == nil
                && view.selectionState.isSelecting && view.selectionState.sessionID != acceptedID && publications == 3

            view.setScrollAnchor(missing)
            let prior = view.selectionState, snapshot = controller.snapshot
            let cycle = UserCollectionsSnapshot(revision: snapshot.revision + 1, resetEpoch: snapshot.resetEpoch,
                playlists: [], members: [], favorites: [], recent: [], aliases: [
                    .init(alias: missing, canonical: target, proof: .explicitUserRelocation),
                    .init(alias: target, canonical: missing, proof: .explicitUserRelocation)], locators: [])
            checks["cycle-only-reachable-from-scroll-anchor-still-rejects-refresh"] =
                !view.update(catalog: reduced, relationships: cycle) && view.selectionState == prior
                && view.queryState.scrollAnchor == missing && view.relationshipsRevision == snapshot.revision && view.lastError != nil
        }
        do {
            let name = suite + ".settings-bytes", local = UserDefaults(suiteName: name)!
            defer { local.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: nil, defaults: local)
            var query = WallpaperLibraryQueryState(search: "caf\u{e9}", scrollAnchor: a, scrollOffset: 0)
            _ = view.setQueryState(query)
            query.search = "cafe\u{301}"
            _ = view.setQueryState(query)
            let spelling = WallpaperLibraryPresentation(collections: nil, defaults: local)
            checks["equal-looking-search-preserves-the-latest-utf8-spelling"] =
                spelling.queryState.search.utf8.elementsEqual(query.search.utf8)
            query.scrollOffset = -0.0
            _ = view.setQueryState(query)
            let bytes = local.data(forKey: WallpaperLibraryPresentation.settingsKey)
            local.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
            let fresh = WallpaperLibraryPresentation(collections: nil, defaults: local)
            _ = fresh.setQueryState(query)
            checks["offset-only-edit-writes-the-same-bytes-as-a-fresh-save"] =
                bytes != nil && bytes == local.data(forKey: WallpaperLibraryPresentation.settingsKey)
        }
        do {
            let name = suite + ".page-revisions", local = UserDefaults(suiteName: name)!
            defer { local.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: nil, defaults: local)
            func history(_ revision: Int64, _ target: WallpaperReference) -> UserCollectionsSnapshot {
                .init(revision: revision, resetEpoch: initial.resetEpoch, playlists: [], members: [], favorites: [],
                      recent: [.init(reference: target, lastSuccessfulUseAt: nil, commitSequence: revision)], aliases: [], locators: [])
            }
            let old = WallpaperLibraryCatalog(videos: [item(a), item(b)], revision: 1)
            let firstVisit = history(1, a), nextVisit = history(2, b)
            _ = view.update(catalog: old, relationships: firstVisit)
            _ = view.switchPage(.recent)
            let held = view.queryResult
            let published = WallpaperLibraryCatalog(videos: [item(a), item(b, title: "New title")], revision: 2)
            checks["recent-rejects-each-late-owner-even-when-the-other-advanced"] =
                view.update(catalog: old, relationships: nextVisit) && view.queryResult.items == [item(b)]
                && view.update(catalog: published, relationships: nextVisit)
                && !view.update(catalog: old, relationships: history(3, a))
                && !view.update(catalog: .init(revision: 3), relationships: firstVisit)
                && view.queryResult.items == [item(b, title: "New title")] && held.items == [item(a)]
            checks["revisiting-recent-after-both-advances-keeps-the-current-owner"] =
                view.switchPage(.videos) && view.switchPage(.recent)
                && view.queryResult.items == [item(b, title: "New title")] && view.lastError == nil
            let lateOwner = item(b, title: "Last native row")
            var scan = WallpaperLibraryCatalog(videos: [item(b)], downloads: [lateOwner], revision: 3)
            checks["video-page-accepts-the-last-native-row-in-another-source"] =
                view.switchPage(.videos) && view.update(catalog: scan, relationships: nextVisit)
                && view.queryResult.items == [lateOwner] && view.queryResult.unfilteredCount == 1
            view.setScrollAnchor(b, offset: -17.25, atTop: false)
            scan.revision += 1
            scan.sourceScanStatuses[.pixiv] = .init(phase: .ready(warnings: []), hasSuccessfulScan: true)
            checks["unrelated-image-scan-preserves-the-video-projection-and-anchor"] =
                view.update(catalog: scan, relationships: nextVisit) && view.queryResult.items == [lateOwner]
                && view.queryState.scrollAnchor == b && view.queryState.scrollOffset == -17.25
            scan.revision += 1
            scan.downloads.removeAll()
            checks["next-catalog-does-not-use-the-resolved-owner-from-an-older-scan"] =
                view.update(catalog: scan, relationships: nextVisit) && view.queryResult.items == [item(b)]
        }
        let priorErrorEvent = model.state.lastErrorEvent
        let repeated = NSError(domain: "notice-test", code: 1, userInfo: [NSLocalizedDescriptionKey: "重复错误"])
        model.report(repeated)
        let firstErrorEvent = model.state.lastErrorEvent
        model.report(repeated)
        checks["eachExplicitReportCreatesANewErrorEventWithoutDuplicatingMessageState"] = model.lastError == "重复错误"
            && firstErrorEvent == priorErrorEvent &+ 1 && model.state.lastErrorEvent == firstErrorEvent &+ 1
        let joined = try await controller.createPlaylist(name: "Join time regression")
        _ = try await controller.perform(.addMembers(joined, [item(a).organizationItem], Date(timeIntervalSince1970: 100)))
        _ = try await controller.perform(.addMembers(joined, [item(b).organizationItem], Date(timeIntervalSince1970: 200)))
        _ = try await controller.perform(.addMembers(joined, [item(a).organizationItem], Date(timeIntervalSince1970: 250)))
        let persistedMembers = try await store.snapshot()
        checks["actual-sql-join-date-is-original-operation-not-duplicate-or-file-date"] = persistedMembers.members.first {
            $0.playlistID == joined && $0.reference == a
        }?.addedAt == Date(timeIntervalSince1970: 100)
        checks["actual-sql-newest-join-first"] = try WallpaperLibraryQuery.project(page: .playlist(joined), state: .init(),
            catalog: catalog, relationships: persistedMembers).items.map(\.reference) == [b, a]
        _ = try await controller.perform(.removeMembers(joined, [a], Date(timeIntervalSince1970: 275)))
        _ = try await controller.perform(.addMembers(joined, [item(a).organizationItem], Date(timeIntervalSince1970: 300)))
        let rejoined = try await store.snapshot()
        checks["actual-sql-remove-and-rejoin-gets-current-join-time"] = rejoined.members.first {
            $0.playlistID == joined && $0.reference == a
        }?.addedAt == Date(timeIntervalSince1970: 300)
        checks["actual-sql-rejoined-member-sorts-first"] = try WallpaperLibraryQuery.project(page: .playlist(joined), state: .init(),
            catalog: catalog, relationships: rejoined).items.map(\.reference) == [a, b]
        let downloadScrollCatalog = WallpaperLibraryCatalog(downloads: [item(steam)], revision: catalog.revision + 1,
            loadedProviders: Set(WallpaperProvider.allCases))
        let downloadScrollRelations = try await store.snapshot()
        checks["next-download-projection-is-accepted"] = model.update(catalog: downloadScrollCatalog, relationships: downloadScrollRelations)
        _ = model.switchPage(.downloads)
        model.setQueryState(.init(preferredColumns: 4, scrollAnchor: steam, scrollOffset: -19.25, scrollAtTop: false))
        let downloadQuery = model.queryState
        _ = model.switchPage(.workshop)
        _ = model.switchPage(.downloads)
        checks["downloads-return-restores-real-page-session-scroll-and-density"] = model.queryState == downloadQuery
            && model.queryResult.items.map(\.reference) == [steam] && model.queryState.scrollAnchor == steam
            && model.queryState.scrollOffset == -19.25 && model.queryState.scrollAtTop == false
        let restoredDownloads = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
        _ = restoredDownloads.update(catalog: downloadScrollCatalog, relationships: downloadScrollRelations)
        _ = restoredDownloads.switchPage(.downloads)
        checks["downloads-scroll-restores-from-current-page-preferences"] = restoredDownloads.queryState == downloadQuery
            && restoredDownloads.queryResult.items.map(\.reference) == [steam]
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}
