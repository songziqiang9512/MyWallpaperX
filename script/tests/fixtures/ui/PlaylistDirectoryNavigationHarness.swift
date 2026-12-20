import Combine
import Foundation

@MainActor private final class NavigationSteamLeaf {
    enum Section: Equatable {
        case personal, discovery
        var isPersonal: Bool { self == .personal }
    }
    var source = Section.discovery
    var isBrowsingAuthorWorkshop = false
    var canReturnFromBrowse: Bool { isBrowsingAuthorWorkshop }
    var events: [String] = []
    func returnToDiscoveryBrowse(selectOrigin: Bool) {
        events.append("return-author-\(selectOrigin)"); isBrowsingAuthorWorkshop = false
    }
    func enterBrowseSection(_ section: Section) {
        events.append(section == .personal ? "enter-personal" : "enter-discovery")
    }
    func prepareForBrowserEntry() { events.append("prepare") }
}

@MainActor private final class NavigationGridLeaf {
    var scrollToTopCalls = 0
    func scrollToTop() { scrollToTopCalls += 1 }
}

@MainActor private final class NavigationInspectorLeaf {
    var onOnlineImageAuthor: ((OnlineImageAuthor) -> Void)?
    func closeInspector() {}
    func closePreview() {}
}

@MainActor private final class NavigationImageSession {
    let source: OnlineImageSource
    var hasReturnContext = false
    init(_ source: OnlineImageSource) { self.source = source }
    func openAuthor(_ author: OnlineImageAuthor) { hasReturnContext = true }
    var entries = 0
    func enter() { entries += 1 }
    func restoreReturnContext() -> Bool {
        defer { hasReturnContext = false }
        return hasReturnContext
    }
}

@MainActor private final class NavigationOnlineGridLeaves {
    let workspace: NavigationWorkspace
    let inspector: NavigationInspectorLeaf
    var onChange: (() -> Void)?
    let sessions = [WallpaperLibraryPage.wallhaven: NavigationImageSession(.wallhaven), .pixiv: NavigationImageSession(.pixiv)]
    init(_ workspace: NavigationWorkspace, _ inspector: NavigationInspectorLeaf) {
        self.workspace = workspace; self.inspector = inspector
    }
    func session(for page: WallpaperLibraryPage) -> NavigationImageSession? { sessions[page] }
    // ACTUAL_IMAGE_NAVIGATION

    let wallhaven = NavigationGridLeaf(), pixiv = NavigationGridLeaf()
    func browser(for page: WallpaperLibraryPage) -> NavigationGridLeaf? {
        switch page {
        case .wallhaven: return wallhaven
        case .pixiv: return pixiv
        default: return nil
        }
    }
}

@MainActor private final class NavigationWorkspace {
    let collections: UserCollectionsController
    let presentation: WallpaperLibraryPresentation
    let catalog: WallpaperLibraryCatalog
    var relationships: UserCollectionsSnapshot { collections.snapshot }
    var playbackRequests: [WallpaperReference] = []
    init(collections: UserCollectionsController, presentation: WallpaperLibraryPresentation, catalog: WallpaperLibraryCatalog) {
        self.collections = collections; self.presentation = presentation; self.catalog = catalog
    }
    func play(_ reference: WallpaperReference) { playbackRequests.append(reference) }
}

/// This shell compiles the product's declarations without editing their bodies.
/// It supplies only the source/input leaves and forwards test entry points to
/// the actual private methods; it owns no additional return/navigation state.
@MainActor private final class CompositionNavigationChecks {
    let workspace: NavigationWorkspace
    let steam = NavigationSteamLeaf()
    let grid = NavigationGridLeaf(), directory = NavigationGridLeaf()
    let steamBrowserContent = NavigationGridLeaf(), pixabayBrowserContent = NavigationGridLeaf()
    let inspector = NavigationInspectorLeaf()
    let onlineImages: NavigationOnlineGridLeaves
    var permitsInput = true
    var onNavigationContextChanged: (() -> Void)?

    init(_ workspace: NavigationWorkspace) {
        self.workspace = workspace
        onlineImages = NavigationOnlineGridLeaves(workspace, inspector)
        // ACTUAL_IMAGE_ACTIONS
    }

    // ACTUAL_DIRECTORY_NAVIGATION

    func openDirectoryCard(_ id: UUID) { openPlaylist(id, fromDirectory: true) }
    func openWithoutDirectoryContext(_ id: UUID) { openPlaylist(id, fromDirectory: false) }
    var storesDirectoryReturnContext: Bool { directoryReturnContext != nil }
    func publishRelationships() {
        workspace.presentation.update(catalog: workspace.catalog, relationships: workspace.relationships)
        invalidateDirectoryReturnContext()
    }
}

@main enum PlaylistDirectoryNavigationHarness {
    @MainActor static func main() async throws {
        var checks: [String: Bool] = [:]
        let store = UserCollectionsStore(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        let initial = try await store.snapshot()
        let collections = UserCollectionsController(store: store, snapshot: initial)
        let suite = "mwx.directory-navigation." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let presentation = WallpaperLibraryPresentation(collections: collections, defaults: defaults)
        let reference = WallpaperReference(provider: .videoLibrary, sourceID: "navigation-video")
        let content = WallpaperContentItem(reference: reference, providerReference: reference,
            locator: .init(path: "/isolated/navigation-video.mp4", mediaKind: .video), title: "Navigation video", kind: .video,
            publishedAvailability: .available, capabilities: [.inspect, .play, .organize], metadata: .init(),
            acquisition: .idle, update: .idle, aliases: [])
        let a = try await collections.createPlaylist(name: "Playlist A", members: [content.organizationItem])
        let b = try await collections.createPlaylist(name: "Playlist B")
        let c = try await collections.createPlaylist(name: "Playlist C")
        _ = try await collections.perform(.reorderPlaylists([b, c, a]))
        let workspace = NavigationWorkspace(collections: collections, presentation: presentation,
            catalog: .init(videos: [content], loadedProviders: [.videoLibrary]))
        let owner = CompositionNavigationChecks(workspace)
        var toolbarContextRefreshes = 0
        owner.onNavigationContextChanged = { toolbarContextRefreshes += 1 }
        owner.publishRelationships()
        owner.navigate(to: .playlists)
        let directoryQuery = WallpaperLibraryQueryState(search: "Playlist", sort: .name, ascending: false, preferredColumns: 4)
        presentation.setQueryState(directoryQuery)
        presentation.setDirectoryScrollAnchor(b, offset: -17.25, atTop: false)
        let directoryIDs = presentation.directoryEntries.map(\.id)
        for (page, grid) in [(WallpaperLibraryPage.workshop, owner.steamBrowserContent), (.pixabay, owner.pixabayBrowserContent),
                             (.wallhaven, owner.onlineImages.wallhaven), (.pixiv, owner.onlineImages.pixiv)] {
            owner.navigate(to: page)
            presentation.setQueryState(.init(search: "retained search"))
            let query = presentation.queryState
            owner.navigate(to: page)
            let programmaticReselectionKeptScroll = grid.scrollToTopCalls == 0
            owner.navigate(to: page, reselectedFromSidebar: true)
            checks["online-sidebar-reselection-scrolls-only-the-mounted-grid-\(page.persistenceKey)"] =
                programmaticReselectionKeptScroll && grid.scrollToTopCalls == 1 && presentation.page == page && presentation.queryState == query
        }
        owner.navigate(to: .playlists)
        let beforeNavigation = try await store.snapshot()
        owner.openDirectoryCard(a)
        let firstReturn = owner.makeDirectoryReturnAction()
        checks["actual-directory-card-open-creates-return-context-for-the-same-uuid"] = presentation.page == .playlist(a)
            && firstReturn != nil && presentation.queryResult.items.map(\.reference) == [reference] && directoryIDs == [b, c, a]
        presentation.setQueryState(.init(search: "different member query", sort: .name, preferredColumns: 3))
        firstReturn?()
        checks["actual-return-restores-directory-query-density-and-uuid-anchor"] = presentation.page == .playlists
            && presentation.queryState == directoryQuery && presentation.directoryEntries.map(\.id) == directoryIDs
            && presentation.directoryScrollAnchor == b && presentation.directoryScrollOffset == -17.25
            && presentation.directoryScrollAtTop == false && owner.makeDirectoryReturnAction() == nil
        let afterNavigation = try await store.snapshot()
        checks["directory-return-does-not-enter-steam-play-scroll-top-or-write-relationships"] = owner.steam.events.isEmpty
            && workspace.playbackRequests.isEmpty
            && owner.grid.scrollToTopCalls == 0 && afterNavigation == beforeNavigation

        owner.openDirectoryCard(a)
        presentation.setQueryState(.init(sort: .name, preferredColumns: 3))
        presentation.setScrollAnchor(reference, offset: -11, atTop: false, page: .playlist(a))
        let memberQuery = presentation.queryState
        guard case .library(_, let authorReturn)? = owner.makeSteamAuthorReturnDestination() else { preconditionFailure("Missing author origin") }
        owner.navigate(to: .workshop)
        authorReturn()
        checks["workshop-return-restores-exact-playlist-query-anchor-and-directory-route"] = presentation.page == .playlist(a)
            && presentation.queryState == memberQuery && presentation.queryState.scrollAnchor == reference
            && owner.makeDirectoryReturnAction() != nil

        for source in OnlineImageSource.allCases {
            let page: WallpaperLibraryPage = source == .wallhaven ? .wallhaven : .pixiv
            let author = OnlineImageAuthor(source: source, id: "123")
            let session = owner.onlineImages.session(for: page)!
            let entryCount = session.entries
            owner.navigate(to: .playlists); owner.openDirectoryCard(a)
            let held = owner.makeDirectoryReturnAction()
            owner.permitsInput = false
            owner.inspector.onOnlineImageAuthor?(author)
            checks["\(source)-modal-prevents-author-detour"] = presentation.page == .playlist(a)
                && !owner.onlineImages.hasReturnContext(for: page) && held != nil
            owner.permitsInput = true
            owner.inspector.onOnlineImageAuthor?(author)
            checks["\(source)-image-author-opens-from-directory-member"] = presentation.page == page
                && owner.onlineImages.hasReturnContext(for: page) && !owner.storesDirectoryReturnContext
            owner.onlineImages.openAuthor(.init(source: source, id: "456"), from: page)
            owner.onlineImages.goBack()
            held?()
            checks["\(source)-author-back-restores-member-with-fresh-directory-admission"] = presentation.page == .playlist(a)
                && presentation.queryState == memberQuery && owner.makeDirectoryReturnAction() != nil
                && !owner.onlineImages.hasReturnContext(for: page) && session.entries == entryCount
            owner.makeDirectoryReturnAction()?()
            checks["\(source)-second-back-restores-directory-and-scroll"] = presentation.page == .playlists
                && presentation.queryState == directoryQuery && presentation.directoryScrollAnchor == b
                && presentation.directoryScrollOffset == -17.25 && presentation.directoryScrollAtTop == false

            owner.navigate(to: .playlist(a))
            owner.inspector.onOnlineImageAuthor?(author); owner.onlineImages.goBack()
            checks["\(source)-sidebar-member-does-not-gain-directory-return"] = presentation.page == .playlist(a)
                && owner.makeDirectoryReturnAction() == nil
            owner.navigate(to: .downloads)
            owner.inspector.onOnlineImageAuthor?(author); owner.onlineImages.goBack()
            checks["\(source)-download-origin-stays-local"] = presentation.page == .downloads && !owner.storesDirectoryReturnContext
            owner.navigate(to: page)
            owner.onlineImages.openAuthor(author, from: page); owner.onlineImages.goBack()
            checks["\(source)-online-origin-stays-online"] = presentation.page == page && !owner.storesDirectoryReturnContext
                && session.entries == entryCount + 1
        }

        owner.navigate(to: .playlist(b))
        checks["actual-sidebar-direct-playlist-navigation-has-no-return-context"] = presentation.page == .playlist(b)
            && owner.makeDirectoryReturnAction() == nil
        owner.navigate(to: .playlists); owner.openDirectoryCard(a)
        let beforeSidebarReselect = owner.grid.scrollToTopCalls
        owner.navigate(to: .playlist(a))
        checks["same-playlist-sidebar-reselection-revokes-directory-return-and-retains-native-top-behavior"] = owner.makeDirectoryReturnAction() == nil
            && owner.grid.scrollToTopCalls == beforeSidebarReselect + 1 && presentation.page == .playlist(a)

        owner.navigate(to: .playlists); owner.openDirectoryCard(a)
        let obsoleteAdmission = owner.makeDirectoryReturnAction()!
        owner.navigate(to: .videos); owner.navigate(to: .playlists); owner.openDirectoryCard(a)
        obsoleteAdmission()
        checks["A-sidebar-directory-A-rejects-old-held-return-despite-same-id-page-and-epoch"] = presentation.page == .playlist(a)
            && owner.makeDirectoryReturnAction() != nil
        owner.makeDirectoryReturnAction()?()
        checks["new-admission-return-still-works-after-old-held-action-is-rejected"] = presentation.page == .playlists

        owner.openDirectoryCard(a)
        let modalHeldReturn = owner.makeDirectoryReturnAction()!
        owner.permitsInput = false
        modalHeldReturn()
        checks["new-held-return-input-is-rejected-while-main-input-leaf-is-blocked"] = presentation.page == .playlist(a)
            && owner.makeDirectoryReturnAction() != nil
        owner.permitsInput = true
        modalHeldReturn()
        checks["ending-modal-input-block-keeps-the-current-return-admission-usable"] = presentation.page == .playlists

        owner.openDirectoryCard(a)
        let renameHeldReturn = owner.makeDirectoryReturnAction()!
        let previousMetadata = collections.snapshot.playlists.first { $0.id == a }!.metadata
        var renamed = previousMetadata; renamed.name = "Playlist A renamed"
        _ = try await collections.editPlaylistMetadata(id: a, expected: previousMetadata, replacement: renamed,
            expectedEpoch: collections.snapshot.resetEpoch)
        owner.publishRelationships()
        checks["ordinary-real-metadata-rename-does-not-clear-directory-return-context"] = presentation.page == .playlist(a)
            && owner.makeDirectoryReturnAction() != nil && owner.storesDirectoryReturnContext
        renameHeldReturn()
        checks["return-after-real-rename-keeps-directory-query-and-original-uuid-anchor"] = presentation.page == .playlists
            && presentation.queryState == directoryQuery && presentation.directoryScrollAnchor == b
            && presentation.directoryScrollOffset == -17.25 && presentation.directoryEntries.contains { $0.id == a && $0.name == renamed.name }

        owner.openDirectoryCard(a)
        owner.inspector.onOnlineImageAuthor?(.init(source: .wallhaven, id: "123"))
        owner.navigate(to: .playlists); owner.openDirectoryCard(a)
        let deletedHeldReturn = owner.makeDirectoryReturnAction()!
        guard case .library(_, let deletedAuthorReturn)? = owner.makeSteamAuthorReturnDestination() else { preconditionFailure("Missing deletion origin") }
        try await collections.perform(.deletePlaylist(a))
        owner.publishRelationships()
        let afterDeletion = try await store.snapshot()
        deletedHeldReturn()
        let afterRejectedDeletionReturn = try await store.snapshot()
        checks["actual-target-deletion-clears-return-context-and-rejects-held-action"] = presentation.page == .playlists
            && owner.makeDirectoryReturnAction() == nil && !owner.storesDirectoryReturnContext
            && !presentation.directoryEntries.contains { $0.id == a }
            && afterRejectedDeletionReturn == afterDeletion
        owner.openDirectoryCard(a)
        checks["deleted-directory-card-cannot-open-a-ghost-playlist"] = presentation.page == .playlists && owner.makeDirectoryReturnAction() == nil
        owner.navigate(to: .workshop)
        deletedAuthorReturn()
        checks["workshop-return-to-a-deleted-playlist-goes-to-directory"] = presentation.page == .playlists

        owner.navigate(to: .wallhaven); owner.onlineImages.goBack()
        checks["image-author-return-to-a-deleted-playlist-goes-to-directory"] = presentation.page == .playlists
            && !owner.storesDirectoryReturnContext

        owner.openDirectoryCard(b)
        owner.inspector.onOnlineImageAuthor?(.init(source: .pixiv, id: "123"))
        owner.navigate(to: .playlists); owner.openDirectoryCard(b)
        let resetHeldReturn = owner.makeDirectoryReturnAction()!
        let originalB = collections.snapshot.playlists.first { $0.id == b }!, oldEpoch = collections.snapshot.resetEpoch
        guard case .library(_, let resetAuthorReturn)? = owner.makeSteamAuthorReturnDestination() else { preconditionFailure("Missing reset origin") }
        try await collections.reset()
        owner.publishRelationships()
        checks["real-reset-invalidates-old-directory-return-context"] = collections.snapshot.resetEpoch != oldEpoch
            && owner.makeDirectoryReturnAction() == nil && !owner.storesDirectoryReturnContext
        try await collections.perform(.createPlaylistWithCover(originalB, nil))
        owner.publishRelationships(); owner.navigate(to: .playlists); owner.openDirectoryCard(b)
        resetHeldReturn()
        checks["same-uuid-recreated-after-real-reset-cannot-revive-old-held-return"] = presentation.page == .playlist(b)
            && owner.makeDirectoryReturnAction() != nil && collections.snapshot.playlists.map(\.id) == [b]
        owner.makeDirectoryReturnAction()?()
        checks["new-epoch-return-remains-usable-after-rejecting-old-epoch-action"] = presentation.page == .playlists
        owner.navigate(to: .workshop)
        resetAuthorReturn()
        checks["workshop-return-rejects-a-recreated-list-from-an-earlier-library-epoch"] = presentation.page == .playlists
        owner.navigate(to: .pixiv); owner.onlineImages.goBack()
        checks["image-author-return-cannot-revive-a-recreated-list-after-reset"] = presentation.page == .pixiv
            && !owner.storesDirectoryReturnContext && !owner.onlineImages.hasReturnContext(for: .pixiv)
        owner.openWithoutDirectoryContext(b)
        checks["non-directory-open-entry-explicitly-keeps-return-context-absent"] = presentation.page == .playlist(b)
            && owner.makeDirectoryReturnAction() == nil

        let beforeSteam = owner.steam.events.count
        owner.navigate(to: .workshop)
        if case .discovery? = owner.makeSteamAuthorReturnDestination() {
            checks["workshop-generic-detail-keeps-public-origin"] = true
        } else { checks["workshop-generic-detail-keeps-public-origin"] = false }
        owner.steam.source = .personal
        if case .personal? = owner.makeSteamAuthorReturnDestination() {
            checks["workshop-generic-detail-keeps-personal-origin"] = true
        } else { checks["workshop-generic-detail-keeps-personal-origin"] = false }
        owner.steam.isBrowsingAuthorWorkshop = true
        checks["workshop-author-generic-detail-does-not-overwrite-existing-origin"] = owner.makeSteamAuthorReturnDestination() == nil
        owner.navigate(to: .videos); owner.navigate(to: .workshop)
        checks["actual-workshop-sidebar-roundtrip-preserves-author-and-scroll-without-source-reset"] =
            owner.steam.events.count == beforeSteam && owner.steam.isBrowsingAuthorWorkshop
            && presentation.page == .workshop
        owner.steam.returnToDiscoveryBrowse(selectOrigin: false)
        owner.steam.enterBrowseSection(.discovery); owner.steam.prepareForBrowserEntry()
        owner.navigate(to: .workshop)
        checks["source-owned-explicit-return-recording-leaves-remain-a-positive-control"] = owner.steam.events.count == beforeSteam + 3
            && owner.steam.events.suffix(3).elementsEqual(["return-author-false", "enter-discovery", "prepare"])
            && !owner.steam.isBrowsingAuthorWorkshop
        checks["actual-context-lifecycle-notifies-toolbar-without-entering-playback"] = workspace.playbackRequests.isEmpty
            && toolbarContextRefreshes > 0
        workspace.play(reference)
        checks["recording-playback-leaf-detects-an-invocation-as-positive-control"] = workspace.playbackRequests == [reference]
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
