import Foundation

// Not exercised: collection mutation/store I/O. Real snapshot value types,
// projection, index construction, preferences, and render admission run below.
final class UserCollectionsController {
    var isResetting = false
    let snapshot: UserCollectionsSnapshot
    init(_ snapshot: UserCollectionsSnapshot) { self.snapshot = snapshot }
}
final class ProjectionWork {
    let presentation: WallpaperLibraryPresentation
    var catalog: WallpaperLibraryCatalog
    var relationships: UserCollectionsSnapshot
    var projectionRevision: UInt64 = 1
    init(defaults: UserDefaults, catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot) {
        presentation = .init(collections: nil, defaults: defaults)
        self.catalog = catalog; self.relationships = relationships
    }
    func capturePlaybackSnapshot(for reference: WallpaperReference,
        resolvedProjection: (catalogRevision: UInt64, relationshipsRevision: Int64, resetEpoch: UUID, entries: [WallpaperPlaybackSequence.Entry])?
    ) throws -> WallpaperPlaybackSequence.Snapshot {
        try .init(source: .page(presentation.page), revision: projectionRevision,
                  entries: resolvedProjection?.entries ?? [], sourceQuery: presentation.queryState)
    }
    // PRODUCTION_ENTRIES
}
final class ProjectionManager {
    var libraryPlaybackSequence = WallpaperPlaybackSequence()
    var playbackSwitch = PlaybackSwitchTransaction()
}
nonisolated struct PlaybackSwitchTransaction {
    struct Selection { let ticket: PlaybackSwitchTicket }
    struct Pending { let selection: Selection }
    var committed: Selection?
    var pending: Pending?
}
final class NavigationProjection {
    let workspace: ProjectionWork
    let manager = ProjectionManager()
    var cardState: WallpaperLibraryCardStateProjection?
    // PRODUCTION_PREPARATION_RECEIPT
    var sourceSnapshot: WallpaperPlaybackSequence.Snapshot?
    var downloadWrites = 0
    var labelWrites = 0
    var downloadedContent: [WallpaperReference: WallpaperContentItem] = [:] { didSet { downloadWrites += 1 } }
    var playlistNames: [WallpaperReference: [String]] = [:] { didSet { labelWrites += 1 } }
    var lastSignature: WallpaperLibraryRenderSignature?
    struct DummyScroll { func scrollToTop() {} }
    struct DummyImages { func browser(for _: WallpaperLibraryPage) -> DummyScroll? { .init() } }
    let steamBrowserContent = DummyScroll(), pixabayBrowserContent = DummyScroll(), directory = DummyScroll(), grid = DummyScroll()
    let onlineImages = DummyImages()
    init(_ workspace: ProjectionWork) { self.workspace = workspace }
    // PRODUCTION_NAVIGATE
    // PRODUCTION_CARD_STATE
    // PRODUCTION_MENU_SOURCE
    func menuSource() -> WallpaperPlaybackSequence.Snapshot? { currentGridMenuSource() }
    var lastRenderSignature: WallpaperLibraryRenderSignature? { lastSignature }
    func click(_ page: WallpaperLibraryPage) { navigatePage(to: page, reselectedFromSidebar: true); render() }
    func render() {
        let state = workspace.presentation.state
        let now = WallpaperLibraryRenderSignature(page: state.page, query: state.query, selection: state.selectionState,
            catalogRevision: workspace.catalog.revision, projectionRevision: workspace.projectionRevision,
            relationshipsRevision: workspace.relationships.revision, resetEpoch: workspace.relationships.resetEpoch,
            sequenceReference: nil, sequenceTicket: nil, ticket: nil, pendingReference: nil, pendingSequenceTicket: nil,
            pendingRuntimeTicket: nil, canEdit: true, recoveryNotice: nil, operationError: state.lastError, operationErrorEvent: state.lastErrorEvent,
            visible: true, items: state.queryResult.items)
        guard now != lastSignature else { return }
        let previous = lastSignature; lastSignature = now
        if state.page != .playlists {
            prepareCardState(state, catalog: workspace.catalog, relationships: workspace.relationships, signature: now, previousSignature: previous)
        }
    }
    func reload() -> Bool {
        workspace.projectionRevision &+= 1
        return workspace.presentation.update(catalog: workspace.catalog, relationships: workspace.relationships)
    }
}

@main struct GridSwitchProjectionHarness {
    static func main() throws {
        let suite = "mwx-grid-routes-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let playlist = WallpaperPlaylist(name: "Travel", sidebarRank: 0)
        let epoch = UUID()
        func row(_ provider: WallpaperProvider, _ id: String, title: String? = nil) -> WallpaperContentItem {
            let ref = WallpaperReference(provider: provider, sourceID: id)
            return .init(reference: ref, providerReference: ref, locator: .init(mediaKind: .video), title: title ?? id,
                kind: .video, publishedAvailability: .available, capabilities: [.play, .organize],
                metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
        }
        let videos = (0..<2_000).map { row(.videoLibrary, "video-\($0)") }
        let downloads = (0..<8_192).map { row(.steamWorkshop, "download-\($0)") }
        let allProviders = Set(WallpaperProvider.allCases)
        let catalog = WallpaperLibraryCatalog(videos: videos, downloads: downloads, revision: 1, loadedProviders: allProviders)
        let members = videos.enumerated().map {
            WallpaperPlaylistMember(playlistID: playlist.id, reference: $0.element.reference, position: $0.offset, addedAt: .distantPast)
        }
        func facts(_ name: String = "Travel", revision: Int64 = 1, reset: UUID? = nil, aliases: [WallpaperReferenceAlias] = []) -> UserCollectionsSnapshot {
            .init(revision: revision, resetEpoch: reset ?? epoch,
                  playlists: [.init(id: playlist.id, name: name, sidebarRank: 0)], members: members,
                  favorites: [.init(reference: videos[20].reference)], recent: [], aliases: aliases, locators: [])
        }
        let work = ProjectionWork(defaults: defaults, catalog: catalog, relationships: facts())
        let app = NavigationProjection(work)
        var checks: [String: Bool] = [:]
        checks["actual source publication accepted"] = app.reload()
        app.click(.workshop)
        checks["cold Workshop resolves all download action owners without capturing a local sequence"] =
            app.downloadedContent[downloads.last!.reference] == downloads.last && app.sourceSnapshot == nil
        // Prime the actual query projection for both warm destinations; warm
        // counters then isolate App preparation instead of initial query/sort.
        app.click(.downloads); app.click(.playlist(playlist.id)); app.click(.workshop)
        let baseDownloads = app.downloadWrites, baseLabels = app.labelWrites
        let baseResolvers = WallpaperLibraryQuery.fullResolverInitializations
        var downloadsMatch = true, playlistsMatch = true, returnsMatch = true
        for _ in 0..<6 {
            app.click(.downloads)
            downloadsMatch = downloadsMatch && app.sourceSnapshot?.entries.count == downloads.count
                && app.sourceSnapshot?.entries.map(\.reference) == work.presentation.queryResult.items.map(\.reference)
            app.click(.workshop)
            returnsMatch = returnsMatch && app.sourceSnapshot == nil && work.presentation.queryResult.items.isEmpty
            app.click(.playlist(playlist.id))
            let visiblePlaylist = work.presentation.queryResult.items.map(\.reference)
            playlistsMatch = playlistsMatch && app.sourceSnapshot?.entries.map(\.reference) == visiblePlaylist
                && Set(visiblePlaylist) == Set(videos.map(\.reference))
                && app.cardState?.isFavorite(videos[20].reference) == true
            app.click(.workshop)
        }
        let counters = ["warmDownloadWrites": app.downloadWrites - baseDownloads, "warmLabelWrites": app.labelWrites - baseLabels,
                        "warmResolverEntries": WallpaperLibraryQuery.fullResolverInitializations - baseResolvers]
        checks["Downloads sequence remains in visible order after each switch"] = downloadsMatch
        checks["Custom playlist retains favorites and entry identities"] = playlistsMatch
        checks["Returning to Workshop clears page-specific sequence every time"] = returnsMatch
        checks["warm transitions keep owner and playlist metadata"] =
            app.downloadedContent[downloads[10].reference] == downloads[10] && app.playlistNames[videos[10].reference] == ["Travel"]
        work.relationships = facts("Renamed", revision: 2)
        work.catalog.downloads[0] = row(.steamWorkshop, "download-0", title: "Updated after publication")
        work.catalog.revision += 1
        let refreshed = app.reload()
        // A new source may already have a directory render receipt, but the
        // directory never installs the card dictionaries.
        app.click(.playlists)
        app.click(.downloads)
        checks["changed same-ID metadata and labels invalidate shared facts"] = refreshed
            && app.downloadedContent[downloads[0].reference]?.title == "Updated after publication"
            && app.playlistNames[videos[10].reference] == ["Renamed"]
        let unavailable = WallpaperReference(provider: .videoLibrary, sourceID: "missing")
        work.relationships = facts("Reset", revision: 3, reset: UUID(), aliases: [
            .init(alias: videos[20].reference, canonical: unavailable, proof: .explicitUserRelocation)])
        work.catalog.loadedProviders = []
        let reset = app.reload()
        app.click(.playlists); app.click(.playlist(playlist.id)); app.click(.workshop)
        checks["directory and reset with aliases preserve current canonical favorites and labels"] = reset
            && app.cardState?.isFavorite(unavailable) == true && app.playlistNames[unavailable] == ["Reset"] && app.sourceSnapshot == nil
        work.catalog.downloads = []; work.catalog.revision += 1
        let empty = app.reload()
        app.click(.downloads); app.click(.workshop)
        checks["source loss retires old downloads and leaves Workshop navigable"] = empty
            && app.downloadedContent.isEmpty && work.presentation.page == .workshop && app.sourceSnapshot == nil
        // Exercise the same current source receipt selected by the native menu closure.
        app.click(.playlist(playlist.id))
        let warmMenuSource = app.menuSource()
        let currentRows = work.presentation.queryResult.items
        let picksCurrentRows = warmMenuSource != nil && warmMenuSource == app.sourceSnapshot
            && warmMenuSource?.entries.map(\.reference) == currentRows.map(\.reference)
        var query = work.presentation.queryState
        query.preferredColumns = 6
        query.scrollAnchor = currentRows.last?.reference
        query.scrollOffset = -7
        query.scrollAtTop = false
        let changedDensity = work.presentation.setQueryState(query)
        let densityMenuSource = app.menuSource()
        query.search = "video-4"
        let changedSearch = work.presentation.setQueryState(query)
        let undeliveredSearch = app.menuSource()
        app.render()
        let newSearch = app.menuSource()
        work.catalog.revision += 1
        let undeliveredCatalog = app.menuSource()
        _ = app.reload()
        let undeliveredProjection = app.menuSource()
        app.render()
        let freshCatalog = app.menuSource()
        work.relationships = facts(revision: 3, reset: UUID())
        let staleEpoch = app.menuSource()
        let sourceReceipt = [
            "warm-reuses-borrowed-order": picksCurrentRows,
            "view-only-query-does-not-invalidate-borrow": changedDensity && densityMenuSource != nil && densityMenuSource == warmMenuSource,
            "search-ahead-of-render-rejects-borrow": changedSearch && undeliveredSearch == nil && newSearch?.sourceQuery?.search == "video-4",
            "catalog-or-workspace-ahead-of-render-rejects-borrow": undeliveredCatalog == nil && undeliveredProjection == nil && freshCatalog != nil,
            "reset-epoch-mismatch-rejects-borrow": staleEpoch == nil,
        ]
        let result = try JSONSerialization.data(withJSONObject: ["checks": checks, "work": counters, "menuSource": sourceReceipt], options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
    }
}
