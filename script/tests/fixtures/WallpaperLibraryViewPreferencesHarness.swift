import Foundation

@main struct WallpaperLibraryViewPreferencesHarness {
    @MainActor static func main() throws {
        var checks: [String: Bool] = [:]
        func ref(_ id: String) -> WallpaperReference { .init(provider: .videoLibrary, sourceID: id) }
        let a = ref("a"), b = ref("b"), new = ref("new")
        let shared = UUID(), imageOnly = UUID()
        let mixed = WallpaperPlaylist(id: shared, name: "Mixed", sidebarRank: 0)
        func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
        let relationships = UserCollectionsSnapshot(revision: 1, resetEpoch: UUID(), playlists: [], members: [], favorites: [], recent: [], aliases: [], locators: [])
        func item(_ reference: WallpaperReference, date: TimeInterval) -> WallpaperContentItem {
            .init(reference: reference, providerReference: reference, locator: .init(), title: reference.sourceID, kind: .video,
                publishedAvailability: .available, capabilities: [.play, .organize], metadata: .init(createdAt: Date(timeIntervalSince1970: date)),
                acquisition: .idle, update: .idle, aliases: [])
        }
        let catalog = WallpaperLibraryCatalog(videos: [item(a, date: 500), item(b, date: 1000), item(new, date: 1)])
        let suite = "mwx.view-preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        _ = model.update(catalog: catalog, relationships: relationships)
        let videoQuery = WallpaperLibraryQueryState(search: "video", sort: .name, ascending: false, preferredColumns: 3)
        _ = model.setQueryState(videoQuery)
        _ = model.switchPage(.downloads)
        let downloadQuery = WallpaperLibraryQueryState(providers: [.pixabay], kinds: [.video], ratings: [.unknown],
            resolutions: [.fhd, .other], sort: .createdAt, preferredColumns: 6)
        _ = model.setQueryState(downloadQuery)
        _ = model.switchPage(.videos)
        checks["current-page-sessions-retain-independent-query-sort-and-density"] = model.queryState == videoQuery
        let reopened = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        checks["current-cache-reopens-the-selected-page-and-its-query"] = reopened.page == .videos && reopened.queryState == videoQuery
        _ = reopened.switchPage(.downloads)
        checks["current-cache-retains-the-other-pages-query"] = reopened.queryState == downloadQuery
        let first = ref("fixture-first-941"), second = ref("fixture-second-525")
        let playlistCatalog = WallpaperLibraryCatalog(videos: [item(first, date: 500), item(second, date: 1000)])
        let playlistRelations = UserCollectionsSnapshot(revision: 2, resetEpoch: relationships.resetEpoch,
            playlists: [mixed], members: [first, second].enumerated().map {
                .init(playlistID: shared, reference: $0.element, position: $0.offset, addedAt: .now)
            }, favorites: [], recent: [], aliases: [], locators: [])
        _ = model.update(catalog: playlistCatalog, relationships: playlistRelations)
        _ = model.switchPage(.playlist(shared))
        _ = model.setQueryState(.init(search: first.sourceID, sort: .name, ascending: false))
        let firstOnly = model.queryResult.items.map(\.reference) == [first]
        let located = model.locate(second, on: .playlist(shared),
            playbackQuery: .init(search: second.sourceID, sort: .createdAt, ascending: true))
        let reopenedPlaylist = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        _ = reopenedPlaylist.update(catalog: playlistCatalog, relationships: playlistRelations)
        checks["locating-from-an-old-playback-query-keeps-the-new-playlist-sort-after-reopening"] = firstOnly && located
            && reopenedPlaylist.page == .playlist(shared) && reopenedPlaylist.queryState.sort == .name
            && !reopenedPlaylist.queryState.ascending && reopenedPlaylist.queryResult.items.map(\.reference) == [second]
        model.resetViewState()
        checks["reset-persists-current-empty-page-preferences"] = WallpaperLibraryPresentation(collections: nil, defaults: defaults).queryState == .init()
        for version in 0..<4 {
            let old = try data(["version": version, "page": "old page", "queries": "old shape"] as [String: Any])
            defaults.set(old, forKey: WallpaperLibraryPresentation.settingsKey)
            let ignored = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
            checks["old-cache-version-is-ignored-before-current-payload-decode-\(version)"] = ignored.page == .videos
                && ignored.queryState == .init() && ignored.lastError == nil && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == old
            _ = ignored.setQueryState(.init(preferredColumns: 6))
            let written = try JSONSerialization.jsonObject(with: defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)!) as! [String: Any]
            checks["explicit-current-preference-replaces-ignored-cache-with-v4-\(version)"] = written["version"] as? Int == 4
                && WallpaperLibraryPresentation(collections: nil, defaults: defaults).queryState.preferredColumns == 6
        }
        let invalid = Data("unsupported bytes".utf8)
        defaults.set(invalid, forKey: WallpaperLibraryPresentation.settingsKey)
        let recovery = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        _ = recovery.setQueryState(.init(preferredColumns: 3))
        checks["corrupt-current-cache-is-preserved-with-warning"] = recovery.lastError != nil
            && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == invalid

        func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
        let geometryQuery = WallpaperLibraryQueryState(search: "preserve all fields", providers: [.steamWorkshop, .pixabay], kinds: [.scene, .video],
            ratings: [.sensitive, .unknown], resolutions: [.portrait4k, .unknown], sort: .name, ascending: false, preferredColumns: 3,
            scrollAnchor: b, scrollOffset: -27.5, scrollAtTop: false)
        var allDensitiesRoundTrip = true
        for columns in 3...6 {
            var state = geometryQuery; state.preferredColumns = columns
            let decoded = try JSONDecoder().decode(WallpaperLibraryQueryState.self, from: JSONEncoder().encode(state))
            allDensitiesRoundTrip = allDensitiesRoundTrip && decoded == state
        }
        checks["all-explicit-column-preferences-round-trip-with-independent-query-fields"] = allDensitiesRoundTrip
        let queryObject = try object(geometryQuery) as! [String: Any]
        checks["current-query-encodes-one-column-preference-and-no-retired-zoom"] = queryObject["preferredColumns"] as? Int == 3 && queryObject["zoomOffset"] == nil
        checks["current-query-persists-all-filter-sets-without-retired-single-value-fields"] =
            Set(queryObject["providers"] as! [String]) == Set([WallpaperProvider.steamWorkshop.rawValue, WallpaperProvider.pixabay.rawValue])
            && Set(queryObject["kinds"] as! [String]) == Set([WallpaperMediaKind.scene.rawValue, WallpaperMediaKind.video.rawValue])
            && queryObject["ratings"] as? [String] == ["sensitive", "unknown"]
            && queryObject["resolutions"] as? [String] == ["2160 x 3840", "unknown"]
            && queryObject["provider"] == nil && queryObject["kind"] == nil && queryObject["status"] == nil
            && queryObject["statuses"] == nil && queryObject["showsAdultContent"] == nil
        let pageObject = try object(WallpaperLibraryPage.videos)
        defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
        let geometryModel = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        _ = geometryModel.setQueryState(geometryQuery)
        geometryModel.setDirectoryScrollAnchor(imageOnly, offset: -19.25, atTop: false)
        let preciseBytes = defaults.data(forKey: WallpaperLibraryPresentation.settingsKey)!
        let precise = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        checks["current-v4-restores-finite-negative-query-and-directory-offsets-exactly"] = precise.queryState == geometryQuery
            && precise.directoryScrollAnchor == imageOnly && precise.directoryScrollOffset == -19.25 && precise.directoryScrollAtTop == false
            && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == preciseBytes
        precise.setDirectoryScrollAnchor(imageOnly, offset: -19.25, atTop: true)
        let atTop = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        checks["directory-explicit-top-is-not-confused-with-same-first-card-and-offset"] = atTop.directoryScrollAnchor == imageOnly
            && atTop.directoryScrollOffset == -19.25 && atTop.directoryScrollAtTop == true
        let anchoredRelations = UserCollectionsSnapshot(revision: 10, resetEpoch: relationships.resetEpoch, playlists: [.init(id: imageOnly, name: "Images", sidebarRank: 0)], members: [], favorites: [], recent: [], aliases: [], locators: [])
        _ = atTop.update(catalog: catalog, relationships: anchoredRelations)
        let removedRelations = UserCollectionsSnapshot(revision: 11, resetEpoch: relationships.resetEpoch, playlists: [], members: [], favorites: [], recent: [], aliases: [], locators: [])
        _ = atTop.update(catalog: catalog, relationships: removedRelations)
        checks["deleted-directory-reference-retires-its-offset-but-preserves-explicit-true-top"] = atTop.directoryScrollAnchor == nil
            && atTop.directoryScrollOffset == nil && atTop.directoryScrollAtTop == true
        // Off-page sessions survived the temporary unknown relationship snapshot.
        // A definitive later deletion still retires only the missing playlist.
        let retainedSuite = "mwx.view-list-validity." + UUID().uuidString
        let retainedDefaults = UserDefaults(suiteName: retainedSuite)!
        defer { retainedDefaults.removePersistentDomain(forName: retainedSuite) }
        let retained = WallpaperLibraryPresentation(collections: nil, defaults: retainedDefaults)
        let visited = WallpaperLibraryPage.playlist(imageOnly)
        let visitedQuery = WallpaperLibraryQueryState(search: "saved", preferredColumns: 6)
        precondition(retained.update(catalog: catalog, relationships: anchoredRelations)
            && retained.switchPage(visited) && retained.setQueryState(visitedQuery) && retained.switchPage(.videos))
        retained.setDirectoryScrollAnchor(imageOnly, offset: 23, atTop: false)
        let original = retainedDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey)
        let known = UserCollectionsSnapshot(revision: 12, resetEpoch: relationships.resetEpoch,
            playlists: anchoredRelations.playlists, members: [], favorites: [], recent: [], aliases: [], locators: [])
        checks["unknown-library-snapshot-never-prunes-offpage-playlists-or-directory-anchor"] =
            retained.update(catalog: catalog, relationships: removedRelations, relationshipsKnown: false)
            && retainedDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == original
            && retained.directoryScrollAnchor == imageOnly && retained.directoryScrollOffset == 23
        checks["later-known-snapshot-restores-prior-offpage-query"] =
            retained.update(catalog: catalog, relationships: known) && retained.switchPage(visited)
            && retained.queryState == visitedQuery
        let empty = UserCollectionsSnapshot(revision: 13, resetEpoch: relationships.resetEpoch,
            playlists: [], members: [], favorites: [], recent: [], aliases: [], locators: [])
        checks["known-deletion-prunes-saved-visited-list-and-directory-anchor"] =
            retained.update(catalog: catalog, relationships: empty) && retained.page == .playlists
            && retained.directoryScrollAnchor == nil && retained.directoryScrollOffset == nil
            && retainedDefaults.data(forKey: WallpaperLibraryPresentation.settingsKey) != original
        let currentEnvelope = try JSONSerialization.jsonObject(with: preciseBytes) as! [String: Any]
        func invalidEnvelope(_ query: [String: Any], version: Int = 4) throws -> Data {
            var envelope = currentEnvelope; envelope["version"] = version
            envelope["queries"] = [["page": pageObject, "query": query]]
            return try data(envelope)
        }
        var pagePayloadsRejected = true
        for payload in [42, NSNull(), []] as [Any] {
            let bytes = try data(["workshop": payload])
            pagePayloadsRejected = pagePayloadsRejected && (try? JSONDecoder().decode(WallpaperLibraryPage.self, from: bytes)) == nil
        }
        checks["current-page-codec-rejects-nonobject-enum-payloads"] = pagePayloadsRejected
        checks["retired-workshop-page-alias-is-not-accepted"] = (try? JSONDecoder().decode(WallpaperLibraryPage.self,
            from: data(["workshopSubscriptions": [:] as [String: Any]]))) == nil
        var currentPagesRoundTrip = true
        for page in [WallpaperLibraryPage.videos, .images, .downloads, .recent, .workshop, .pixabay, .wallhaven, .pixiv, .playlists, .favorites, .playlist(shared)] {
            let decoded = try JSONDecoder().decode(WallpaperLibraryPage.self, from: JSONEncoder().encode(page))
            currentPagesRoundTrip = currentPagesRoundTrip && decoded == page
        }
        checks["all-current-page-cases-keep-the-original-associated-value-codec"] = currentPagesRoundTrip
        let currentEntry: [String: Any] = ["page": pageObject, "query": queryObject]
        let duplicateBytes = try data(["version": 4, "page": pageObject, "queries": [currentEntry, currentEntry]])
        defaults.set(duplicateBytes, forKey: WallpaperLibraryPresentation.settingsKey)
        let duplicate = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        checks["current-ui-cache-rejects-duplicate-page-records"] = duplicate.lastError != nil
            && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == duplicateBytes
        var invalidStatesStayReadOnly = true
        for badValue in [2, 7, "5", true] as [Any] {
            var invalidQuery = queryObject; invalidQuery["preferredColumns"] = badValue
            let bytes = try invalidEnvelope(invalidQuery)
            defaults.set(bytes, forKey: WallpaperLibraryPresentation.settingsKey)
            let refused = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
            _ = refused.setQueryState(.init(preferredColumns: 6))
            invalidStatesStayReadOnly = invalidStatesStayReadOnly && refused.lastError != nil
                && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == bytes
        }
        checks["known-invalid-column-count-or-type-preserves-original-bytes-during-browsing"] = invalidStatesStayReadOnly
        var missingColumns = queryObject; missingColumns.removeValue(forKey: "preferredColumns")
        checks["missing-column-key-decodes-new-five-column-default-without-other-loss"] = try JSONDecoder().decode(
            WallpaperLibraryQueryState.self, from: data(missingColumns)).preferredColumns == 5
        var nonFiniteObject = queryObject; nonFiniteObject["scrollOffset"] = "NaN"
        let nonFiniteDecoder = JSONDecoder()
        nonFiniteDecoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        checks["query-codec-refuses-nonfinite-offset-even-with-custom-float-decoding"] = (try? nonFiniteDecoder.decode(
            WallpaperLibraryQueryState.self, from: data(nonFiniteObject))) == nil
        let futureGeometryBytes = try invalidEnvelope(queryObject, version: 5)
        defaults.set(futureGeometryBytes, forKey: WallpaperLibraryPresentation.settingsKey)
        let futureGeometry = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        futureGeometry.setScrollAnchor(a, offset: 0, atTop: true)
        futureGeometry.setDirectoryScrollAnchor(shared, offset: 0, atTop: true)
        checks["future-version-geometry-is-never-rewritten-through-scroll-setters"] = futureGeometry.lastError != nil
            && defaults.data(forKey: WallpaperLibraryPresentation.settingsKey) == futureGeometryBytes

        defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
        let facets = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        func facet(_ id: String, provider: WallpaperProvider, kind: WallpaperMediaKind, title: String,
                   rating: WallpaperContentRating, resolution: String, available: Bool = true) -> WallpaperContentItem {
            let ref = WallpaperReference(provider: provider, sourceID: id)
            return .init(reference: ref, providerReference: ref, locator: .init(mediaKind: kind), title: title, kind: kind,
                publishedAvailability: available ? .available : .unavailable, capabilities: available ? [.inspect, .play] : [.inspect],
                metadata: .init(contentRating: rating, resolutionText: resolution), acquisition: .idle, update: .idle, aliases: [])
        }
        let facetCatalog = WallpaperLibraryCatalog(downloads: [
            facet("video", provider: .steamWorkshop, kind: .video, title: "needle", rating: .safe, resolution: "1920 x 1080"),
            facet("scene", provider: .steamWorkshop, kind: .scene, title: "needle", rating: .sensitive, resolution: "1440x2560", available: false),
            facet("web", provider: .steamWorkshop, kind: .web, title: "background", rating: .safe, resolution: "1920 x 1080"),
            facet("stock", provider: .pixabay, kind: .video, title: "needle", rating: .safe, resolution: "1920×1080"),
            facet("wrong-rating", provider: .steamWorkshop, kind: .video, title: "needle", rating: .adult, resolution: "1920×1080"),
            facet("wrong-size", provider: .steamWorkshop, kind: .video, title: "needle", rating: .safe, resolution: "2560×1440")])
        _ = facets.update(catalog: facetCatalog, relationships: relationships)
        _ = facets.switchPage(.downloads)
        let facetQuery = WallpaperLibraryQueryState(search: "needle", providers: [.steamWorkshop], kinds: [.scene],
            ratings: [.safe], resolutions: [.fhd], sort: .name, ascending: false)
        _ = facets.setQueryState(facetQuery)
        checks["type-counts-remove-only-kind-filter-and-preserve-search-provider-rating-resolution"] = facets.mediaKindCounts == [.video: 1]
            && facets.queryResult.items.isEmpty && facets.queryState == facetQuery
        var mixedFacetQuery = facetQuery
        mixedFacetQuery.providers.insert(.pixabay)
        mixedFacetQuery.kinds = [.scene, .web]
        mixedFacetQuery.ratings = [.safe, .sensitive]
        mixedFacetQuery.resolutions = [.fhd, .portrait2k]
        _ = facets.setQueryState(mixedFacetQuery)
        checks["type-facet-counts-ignore-all-selected-kinds-without-clearing-other-facets-or-search"] =
            facets.mediaKindCounts == [.video: 2, .scene: 1] && facets.queryState == mixedFacetQuery
            && facets.queryResult.items.map(\.reference.sourceID) == ["scene"]
        func facetCounts(_ view: WallpaperLibraryPresentation, _ label: String, ceiling: Int = 0) -> [WallpaperMediaKind: Int] {
            let before = WallpaperLibraryQuery.fullResolverInitializations
            let counts = view.mediaKindCounts
            FileHandle.standardError.write(Data("FACET PREPARATIONS \(label) \(ceiling) \(WallpaperLibraryQuery.fullResolverInitializations - before)\n".utf8))
            return counts
        }
        _ = facetCounts(facets, "active-kinds")
        var otherKinds = mixedFacetQuery
        otherKinds.kinds = [.video]
        otherKinds.sort = .sourceOrder
        checks["type-switch-keeps-counts-but-replaces-visible-results-in-current-order"] =
            facets.setQueryState(otherKinds) && facetCounts(facets, "changed-kinds") == [.video: 2, .scene: 1]
            && facets.queryResult.items.map(\.reference.sourceID) == ["video", "stock"]
        otherKinds.search = "background"
        checks["active-type-counts-follow-search-even-when-selected-type-has-no-matches"] =
            facets.setQueryState(otherKinds) && facetCounts(facets, "changed-search", ceiling: 1) == [.web: 1]
            && facets.queryResult.items.isEmpty
        for (index, original) in [facetQuery, mixedFacetQuery].enumerated() {
            var query = original
            query.kinds = []; query.sort = index == 0 ? .fileSize : .name; query.ascending = index == 0
            let expected: [WallpaperMediaKind: Int] = index == 0 ? [.video: 1] : [.video: 2, .scene: 1]
            let accepted = facets.setQueryState(query), items = facets.queryResult.items
            checks["unselected-kinds-count-accepted-sort-search-and-other-facets-\(index)"] = accepted
                && facetCounts(facets, "known-\(index)") == expected && facets.queryState == query
                && facets.queryResult.items == items && items.count == expected.values.reduce(0, +)
        }
        var updated = facetCatalog
        updated.revision = 1
        updated.downloads.append(facet("new-image", provider: .pixabay, kind: .image, title: "needle", rating: .safe, resolution: "1920x1080"))
        let acceptedQuery = facets.queryState
        checks["type-counts-follow-the-next-accepted-catalog-without-reusing-old-members"] = facets.update(catalog: updated, relationships: relationships)
            && facetCounts(facets, "updated-catalog") == [.image: 1, .video: 2, .scene: 1]
            && facets.queryState == acceptedQuery && facets.queryResult.items.count == 4
        let beforeFailure = facets.queryResult.items
        let badRelationships = UserCollectionsSnapshot(revision: 2, resetEpoch: relationships.resetEpoch, playlists: [], members: [], favorites: [], recent: [], aliases: [
                .init(alias: facetCatalog.downloads[0].reference, canonical: facetCatalog.downloads[1].reference, proof: .publishedDownload),
                .init(alias: facetCatalog.downloads[1].reference, canonical: facetCatalog.downloads[0].reference, proof: .publishedDownload)], locators: [])
        checks["failed-projection-keeps-visible-error-query-items-and-accepted-type-counts"] = !facets.update(catalog: updated, relationships: badRelationships)
            && facets.lastError == UserCollectionsError.corruptData("alias cycle").localizedDescription
            && facets.queryState == acceptedQuery && facets.queryResult.items == beforeFailure
            && facetCounts(facets, "failed-update") == [.image: 1, .video: 2, .scene: 1]
        updated.revision += 1
        let hidden = facet("hidden", provider: .pixabay, kind: .image, title: "needle", rating: .safe, resolution: "1920×1080")
        updated.downloads += [facetCatalog.downloads[0], hidden,
            facet("other", provider: .steamWorkshop, kind: .unknown, title: "needle", rating: .safe, resolution: "1920×1080")]
        updated.sessionHiddenDownloadReferences = [hidden.reference]
        let allKinds: [WallpaperMediaKind: Int] = [.video: 2, .image: 1, .scene: 1, .unknown: 1]
        checks["counts-deduplicate-and-exclude-hidden-while-preserving-unknown-kind"] =
            facets.update(catalog: updated, relationships: relationships) && facets.mediaKindCounts == allKinds
            && facets.queryResult.items.count == 5 && facets.queryResult.unfilteredCount == 8
        checks["counts-with-active-kinds-use-same-admitted-members-as-unrestricted-kinds"] =
            facets.setQueryState(mixedFacetQuery) && facets.mediaKindCounts == allKinds
            && facets.queryResult.items.map(\.reference.sourceID) == ["scene"] && facets.queryResult.unfilteredCount == 8
        updated.revision += 1
        updated.sessionHiddenDownloadReferences.insert(facetCatalog.downloads[1].reference)
        checks["active-type-counts-drop-newly-hidden-source-after-catalog-publication"] =
            facets.update(catalog: updated, relationships: relationships)
            && facetCounts(facets, "active-update", ceiling: 1) == [.video: 2, .image: 1, .unknown: 1]
            && facets.queryResult.items.isEmpty && facets.queryResult.unfilteredCount == 7
        defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
        let unknown = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        let unknownRelationships = UserCollectionsSnapshot(revision: 1, resetEpoch: relationships.resetEpoch, playlists: [mixed], members: Array(facetCatalog.downloads.prefix(2)).enumerated().map {
                .init(playlistID: shared, reference: $0.element.reference, position: $0.offset, addedAt: Date())
            }, favorites: [], recent: [], aliases: [], locators: [])
        checks["unknown-relationships-keep-main-playlist-empty-but-preserve-original-facet-query"] = unknown.update(
            catalog: facetCatalog, relationships: unknownRelationships, relationshipsKnown: false)
            && unknown.switchPage(.playlist(shared)) && unknown.queryResult.items.isEmpty
            && facetCounts(unknown, "unknown-playlist", ceiling: 1) == [.video: 1, .scene: 1]
            && unknown.page == .playlist(shared) && unknown.queryState == .init() && unknown.lastError == nil
        let missing = WallpaperLibraryPage.playlist(UUID())
        checks["unknown-missing-playlist-facet-failure-stays-empty-without-changing-main-state"] = unknown.switchPage(missing)
            && facetCounts(unknown, "unknown-missing", ceiling: 1).isEmpty && unknown.page == missing
            && unknown.queryState == .init() && unknown.queryResult.items.isEmpty && unknown.lastError == nil
        for (index, page) in [WallpaperLibraryPage.playlists, .workshop, .pixabay, .wallhaven, .pixiv].enumerated() {
            checks["directory-or-remote-type-counts-stay-empty-\(index)"] = unknown.switchPage(page)
                && facetCounts(unknown, "empty-\(index)").isEmpty && unknown.page == page && unknown.queryResult.items.isEmpty
        }
        defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
        let uninitialized = WallpaperLibraryPresentation(collections: nil, defaults: defaults)
        checks["type-counts-without-accepted-inputs-stay-empty"] = facetCounts(uninitialized, "uninitialized").isEmpty
            && uninitialized.queryResult.items.isEmpty && uninitialized.queryState == .init()
        let other = WallpaperPlaylist(id: imageOnly, name: "Other", sidebarRank: 1)
        let directoryRows = UserCollectionsSnapshot(revision: 1, resetEpoch: relationships.resetEpoch,
            playlists: [other, mixed], members: [
                .init(playlistID: shared, reference: second, position: 7, addedAt: .now),
                .init(playlistID: imageOnly, reference: new, position: 0, addedAt: .now),
                .init(playlistID: shared, reference: first, position: 0, addedAt: .now),
                .init(playlistID: shared, reference: second, position: 0, addedAt: .now)
            ], favorites: [], recent: [], aliases: [], locators: [])
        var coverCatalog = facetCatalog
        coverCatalog.videos = [.init(reference: first, providerReference: a, locator: .init(), title: "Backing",
            kind: .video, publishedAvailability: .available, capabilities: [.play], metadata: .init(), acquisition: .idle, update: .idle, aliases: [])]
        let directory = uninitialized
        checks["directory-honors-sidebar-order-interleaved-members-ties-and-missing-first-owner"] =
            directory.update(catalog: coverCatalog, relationships: directoryRows) && directory.switchPage(.playlists)
            && directory.directoryEntries.map(\.id) == [shared, imageOnly] && directory.directoryEntries.map(\.count) == [2, 1]
            && directory.directoryEntries.map(\.coverReference) == [a, new]
        coverCatalog.videos.append(item(first, date: 2))
        coverCatalog.revision += 1
        checks["directory-search-keeps-canonical-cover-after-native-publication"] =
            directory.setQueryState(.init(search: "mixed")) && directory.update(catalog: coverCatalog, relationships: directoryRows)
            && directory.directoryEntries.map(\.coverReference) == [first] && directory.directoryEntries.first?.count == 2
        let linked = UserCollectionsSnapshot(revision: 2, resetEpoch: relationships.resetEpoch,
            playlists: directoryRows.playlists, members: directoryRows.members, favorites: [], recent: [],
            aliases: [.init(alias: first, canonical: b, proof: .publishedDownload),
                      .init(alias: b, canonical: ref("owner"), proof: .publishedDownload)], locators: [])
        coverCatalog.videos += [item(ref("extra1"), date: 0), item(ref("extra2"), date: 0)]
        coverCatalog.revision += 1
        checks["sparse-directory-finds-original-backing-through-an-alias-chain"] =
            directory.update(catalog: coverCatalog, relationships: linked)
            && directory.directoryEntries.map(\.coverReference) == [a] && directory.directoryEntries.first?.count == 2
        let acceptedEntries = directory.directoryEntries
        checks["empty-directory-still-rejects-catalog-alias-cycles-and-keeps-accepted-entries"] =
            !directory.update(catalog: coverCatalog, relationships: badRelationships)
            && directory.lastError == UserCollectionsError.corruptData("alias cycle").localizedDescription
            && directory.directoryEntries == acceptedEntries
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
}
