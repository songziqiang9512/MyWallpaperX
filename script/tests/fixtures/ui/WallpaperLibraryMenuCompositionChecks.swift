import AppKit

// The production library context menu and favorite-action factory run beside
// the real source menu. Controlled business leaves record the chosen targets;
// invoking the shared reveal never opens Finder or touches user media.
private enum WallpaperPlaybackSequence { typealias Snapshot = UUID }
private enum WallpaperProvider: Hashable { case steamWorkshop, videoLibrary }
private struct WallpaperReference: Hashable { let provider: WallpaperProvider; let sourceID: String }
private enum WallpaperMediaKind { case image, video, web, scene }
private struct MenuCapabilities: OptionSet {
    let rawValue: Int
    static let play = Self(rawValue: 1 << 0), organize = Self(rawValue: 1 << 1), reveal = Self(rawValue: 1 << 2)
    static let quickLook = Self(rawValue: 1 << 3), retryDownload = Self(rawValue: 1 << 4), retryUpdate = Self(rawValue: 1 << 5)
}
private struct WallpaperContentItem {
    let reference: WallpaperReference
    var providerReference: WallpaperReference { reference }
    let title: String
    let kind: WallpaperMediaKind
    let capabilities: MenuCapabilities
    struct Locator { let path: String? }
    let fileURL: URL?
    var locator: Locator { .init(path: fileURL?.path) }
    struct Availability { let isAvailable: Bool }
    var publishedAvailability: Availability { .init(isAvailable: fileURL != nil) }
    init(reference: WallpaperReference, title: String, kind: WallpaperMediaKind, capabilities: MenuCapabilities, locator: URL?) {
        self.reference = reference; self.title = title; self.kind = kind; self.capabilities = capabilities; fileURL = locator
    }
}

// ACTUAL_LIBRARY_FAVORITE_STATE

@MainActor private final class LibraryMenuWorkspace {
    enum Page { case downloads, favorites; var isRemoteBrowse: Bool { false } }
    struct Relationships { var resetEpoch = UUID() }
    struct Presentation {
        struct Selection { var sessionID = UUID() }
        var page = Page.downloads
        var selectionState = Selection()
        var errors: [String] = []
        mutating func report(_ error: Error) { errors.append(error.localizedDescription) }
    }
    var relationships = Relationships()
    var presentation = Presentation()
    var playingReference: WallpaperReference?
    var renderedSnapshot = UUID()
    var snapshotCaptures = [WallpaperReference]()
    var plays: [(WallpaperReference, UUID?)] = []
    func isPlaying(_ reference: WallpaperReference) -> Bool { playingReference == reference }
    func capturePlaybackSnapshot(for reference: WallpaperReference) throws -> UUID {
        snapshotCaptures.append(reference)
        return renderedSnapshot
    }
    func play(_ reference: WallpaperReference, from source: UUID?) { plays.append((reference, source)) }
}
@MainActor private final class LibraryMenuManager {
    struct Commit { let ticket: UUID }
    struct PlaybackSwitch { var committed: Commit? }
    var playbackSwitch = PlaybackSwitch()
}
@MainActor private final class LibraryMenuImports { func chooseReplacement(for reference: WallpaperReference) {} }
private enum WallpaperLibraryImportCoordinator {
    static func canRelocate(_ item: WallpaperContentItem, relationships: LibraryMenuWorkspace.Relationships) -> Bool { false }
}
private enum WallpaperLibraryDownloadRecovery {
    static func makeMenu(for item: WallpaperContentItem, workspace: LibraryMenuWorkspace,
                         steam: SteamWorkshopService, pixabay: Int, includeSourcePage: Bool = true) -> NSMenu? { nil }
}
private struct OnlineImageAssetID: Hashable { init?(reference: WallpaperReference) { return nil } }
@MainActor private final class OnlineImageLibrary {
    static let shared = OnlineImageLibrary()
    var progress: [OnlineImageAssetID: Int] = [:]
    func downloadActivity(for id: OnlineImageAssetID) -> (attemptID: UUID, assetID: OnlineImageAssetID)? { nil }
    func cancel(_ id: OnlineImageAssetID, attemptID: UUID) {}
}
private enum SteamWorkshopDownloadGridSupport {
    static func isRetryEligible(_ record: Record) -> Bool { record.status == .failed }
}
typealias SteamWorkshopDownloadRecord = Record
private extension Record {
    var title: String { id }
    var displayItemForToolbar: SteamWorkshopBrowserItem {
        .init(id: id, title: id, detailURL: URL(string: "https://example.invalid/" + id)!)
    }
}
private extension SteamWorkshopService {
    func downloadWorkshopItem(id: String, pageTitle: String) { commands.append("download:" + id) }
}

@MainActor private final class ScreenSaverWindowController {
    static let shared = ScreenSaverWindowController()
    func show(reference: WallpaperReference, relativeTo parent: NSWindow?) {}
}

@MainActor private func makeAppAlert(title: String, message: String) -> NSAlert { NSAlert() }
@MainActor private func presentAppAlert(_ alert: NSAlert, in window: NSWindow?) {}

@MainActor private final class LibraryMenuCommands {
    let workspace = LibraryMenuWorkspace()
    let manager = LibraryMenuManager()
    let imports = LibraryMenuImports()
    let steam = SteamWorkshopService()
    let pixabay = 0
    var canOrganize = true
    func hostWindow() -> NSWindow? { nil }
    var onInspect: ((WallpaperContentItem, Bool) -> Void)?
    var onPreview: ((WallpaperContentItem, Bool) -> Void)?
    var sourceItems: [WallpaperReference: WallpaperContentItem] = [:]
    var favoriteProjectionCalls = 0, resolveCalls = 0
    var favoriteRequests: [([WallpaperReference], Bool?)] = []
    var favoriteTracksSelection: Bool? = nil
    var revealed: [[URL]] = []
    func favoriteActionState(for items: [WallpaperContentItem]) -> WallpaperLibraryFavoriteActionState {
        favoriteProjectionCalls += 1
        return .init(canEdit: canOrganize, hasItems: !items.isEmpty, allFavorite: false,
                     allOrganizable: items.allSatisfy { $0.capabilities.contains(.organize) })
    }
    private func resolveSelection(_ references: [WallpaperReference]?) -> [WallpaperContentItem]? {
        resolveCalls += 1
        return references.map { $0.compactMap { sourceItems[$0] } }
    }
    func toggleFavorite(_ references: [WallpaperReference], expectingRemoval: Bool?, tracksSelection: Bool = true) {
        favoriteRequests.append((references, expectingRemoval))
        favoriteTracksSelection = tracksSelection
    }
    var stops: [(WallpaperReference, UUID)] = []
    func stop(_ reference: WallpaperReference, expectedTicket: UUID) { stops.append((reference, expectedTicket)) }
    func makePlaylistMenu(_ references: [WallpaperReference], tracksSelection: Bool = true) -> NSMenu? { NSMenu() }
    func reveal(_ items: [WallpaperContentItem]) { revealed.append(items.compactMap(\.fileURL)) }
    func removalTitle(for page: LibraryMenuWorkspace.Page) -> String { "移除" }
    func remove(_ items: [WallpaperContentItem], from page: LibraryMenuWorkspace.Page) {}
    // ACTUAL_LIBRARY_FAVORITE_FACTORY
    // ACTUAL_LIBRARY_CONTEXT_MENU
}

@MainActor private func runLibraryMenuCompositionChecks() {
    let commands = LibraryMenuCommands()
    let remote = WallpaperReference(provider: .steamWorkshop, sourceID: "1234567890")
    let local = WallpaperReference(provider: .videoLibrary, sourceID: "local")
    let downloaded = WallpaperContentItem(reference: remote, title: "Downloaded", kind: .video,
        capabilities: [.play, .organize, .reveal], locator: URL(fileURLWithPath: "/owned/library/downloaded.mp4"))
    let video = WallpaperContentItem(reference: local, title: "Local", kind: .video,
        capabilities: [.play, .organize, .reveal], locator: URL(fileURLWithPath: "/owned/library/local.mp4"))
    commands.sourceItems = [remote: downloaded, local: video]
    commands.steam.record = Record(id: remote.sourceID, status: .ready, videoURL: downloaded.fileURL)
    func revealItems(_ menu: NSMenu) -> [NSMenuItem] { menu.items.filter { $0.title == String(localized: "Show in Finder") } }
    func invoke(_ item: NSMenuItem) {
        precondition(item.isEnabled)
        precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
    }

    let ready = commands.contextMenu(for: [downloaded])!
    precondition(ready.items.filter { $0.title == String(localized: "Open With") }.count == 1,
        "embedded Steam source commands never duplicate the shared local file submenu")
    precondition(revealItems(ready).count == 1 && revealItems(ready)[0].isEnabled,
        "a ready Steam library context menu has exactly one shared reveal")
    precondition(ready.items.contains { $0.title == String(localized: "View Author’s Workshop") }
        && ready.items.contains { $0.title == String(localized: "Subscribe") }, "source author and subscription commands remain")
    precondition(commands.favoriteProjectionCalls == 1 && commands.resolveCalls == 0,
        "one context-menu assembly shares its current favorite projection without resolving again")
    commands.steam.record = Record(id: "another", status: .ready)
    invoke(revealItems(ready)[0])
    precondition(commands.revealed == [[downloaded.fileURL!]], "shared reveal keeps the clicked content path")
    invoke(ready.items.first { $0.title == String(localized: "Favorite") }!)
    precondition(commands.favoriteRequests.count == 1 && commands.favoriteRequests[0].0 == [remote]
        && commands.favoriteRequests[0].1 == false, "the pre-resolved favorite action retains its rendered add intent")
    commands.workspace.presentation.page = .favorites
    invoke(revealItems(ready)[0])
    precondition(commands.revealed.count == 1, "a held composite menu cannot act on a later page")
    commands.workspace.presentation.page = .downloads
    let beforeReset = commands.contextMenu(for: [downloaded])!
    commands.workspace.relationships.resetEpoch = UUID()
    invoke(revealItems(beforeReset)[0])
    precondition(commands.revealed.count == 1, "a held composite menu cannot survive reset")
    let beforeSelection = commands.contextMenu(for: [downloaded])!
    commands.workspace.presentation.selectionState.sessionID = UUID()
    invoke(beforeSelection.items.first { $0.title == String(localized: "Favorite") }!)
    precondition(commands.favoriteRequests.count == 1, "the pre-resolved favorite factory keeps selection-session revocation")

    commands.steam.record = Record(id: remote.sourceID, status: .failed, failureMessage: "failed")
    let failed = WallpaperContentItem(reference: remote, title: "Failed", kind: .video,
        capabilities: [.retryDownload], locator: nil)
    let failedMenu = commands.contextMenu(for: [failed])!
    precondition(revealItems(failedMenu).count == 1 && !revealItems(failedMenu)[0].isEnabled,
        "unpublished failed content has one disabled reveal and no source duplicate")
    precondition(failedMenu.items.contains { $0.title == String(localized: "Retry Download") && $0.isEnabled }, "download recovery remains available")
    let localMenu = commands.contextMenu(for: [video])!
    precondition(revealItems(localMenu).count == 1 && revealItems(localMenu)[0].isEnabled
        && !localMenu.items.contains { $0.title == String(localized: "View Author’s Workshop") }, "local video keeps the same single shared reveal")
    let playbackMenu = commands.contextMenu(for: [video], tracksSelection: false)!
    var inspected: (WallpaperReference, Bool)?
    commands.onInspect = { content, tracksSelection in inspected = (content.reference, tracksSelection) }
    invoke(playbackMenu.items.first { $0.title == String(localized: "Get Info") }!)
    precondition(inspected?.0 == local && inspected?.1 == false && !playbackMenu.items.contains { $0.title == "移除" })
    invoke(playbackMenu.items.first { $0.title == String(localized: "Favorite") }!)
    precondition(commands.favoriteRequests.last?.0 == [local] && commands.favoriteTracksSelection == false)
    commands.favoriteRequests.removeLast()
    let beforeMixed = commands.workspace.snapshotCaptures.count
    let mixed = commands.contextMenu(for: [downloaded, video])!
    precondition(commands.workspace.snapshotCaptures.count == beforeMixed
        && !mixed.items.contains { $0.title == String(localized: "Set as Wallpaper") },
        "multi-selection has no playback entry and must not capture the full page")
    precondition(revealItems(mixed).count == 1, "multi-provider selection exposes one shared reveal")
    invoke(revealItems(mixed)[0])
    precondition(commands.revealed.last == [downloaded.fileURL!, video.fileURL!], "multi-selection reveal retains both fixed targets")
    precondition(commands.contextMenu(for: []) == nil, "empty selection never produces a context menu")

    let ticket = UUID()
    commands.workspace.playingReference = local
    commands.manager.playbackSwitch.committed = .init(ticket: ticket)
    let beforeStop = commands.workspace.snapshotCaptures.count
    let stop = commands.contextMenu(for: [video])!.items.first { $0.title == String(localized: "Stop Playback") }!
    precondition(commands.workspace.snapshotCaptures.count == beforeStop, "Stop needs only its current ticket")
    invoke(stop)
    precondition(commands.stops.last?.0 == local && commands.stops.last?.1 == ticket)
    commands.workspace.playingReference = nil
    commands.manager.playbackSwitch.committed = nil

    let snapshot = commands.workspace.renderedSnapshot
    let apply = commands.contextMenu(for: [video])!.items.first { $0.title == String(localized: "Set as Wallpaper") }!
    precondition(commands.workspace.snapshotCaptures.count == beforeStop + 1
        && commands.workspace.snapshotCaptures.last == local, "Apply freezes the page at menu creation")
    commands.workspace.renderedSnapshot = UUID()
    invoke(apply)
    precondition(commands.workspace.plays.last?.0 == local && commands.workspace.plays.last?.1 == snapshot)

    let acceptedPage = UUID()
    let countBeforePrepared = commands.workspace.snapshotCaptures.count
    let prepared = commands.contextMenu(for: [video], preparedSource: { acceptedPage })!.items.first {
        $0.title == String(localized: "Set as Wallpaper")
    }!
    precondition(commands.workspace.snapshotCaptures.count == countBeforePrepared, "the current grid receipt needs no second capture")
    commands.workspace.renderedSnapshot = UUID()
    invoke(prepared)
    precondition(commands.workspace.plays.last?.1 == acceptedPage, "the menu keeps the borrowed receipt fixed until the click")
    let fallback = commands.contextMenu(for: [video], preparedSource: { nil })!
    precondition(commands.workspace.snapshotCaptures.count == countBeforePrepared + 1
        && fallback.items.contains { $0.title == String(localized: "Set as Wallpaper") && $0.isEnabled },
        "a denied grid receipt uses the original fresh capture")
    commands.workspace.playingReference = local
    commands.manager.playbackSwitch.committed = .init(ticket: ticket)
    var askedForSource = false
    _ = commands.contextMenu(for: [video], preparedSource: { askedForSource = true; return acceptedPage })
    _ = commands.contextMenu(for: [video, downloaded], preparedSource: { askedForSource = true; return acceptedPage })
    precondition(!askedForSource, "Stop and multiple targets never ask for a candidate grid receipt")
    commands.workspace.playingReference = nil
    commands.manager.playbackSwitch.committed = nil

    commands.canOrganize = false
    let readOnly = commands.contextMenu(for: [downloaded])!
    precondition(readOnly.items.first { $0.title == String(localized: "Favorite") }?.isEnabled == false,
        "reusing the current projection never enables read-only organization")
    commands.canOrganize = true
    let app = URL(fileURLWithPath: "/Applications/Shared Viewer.app"), io = OpenWithWorkspaceLeaf.shared
    io.handlers = [downloaded.fileURL!: [app], video.fileURL!: [app]]
    io.defaults = [downloaded.fileURL!: app, video.fileURL!: app]
    let openBoth = commands.contextMenu(for: [downloaded, video])!.items.first { $0.title == String(localized: "Open With") }!.submenu!.items[0]
    invoke(openBoth)
    precondition(io.opens.count == 1 && io.opens[0].files == [downloaded.fileURL!, video.fileURL!] && io.opens[0].application == app,
        "the real mixed-source context menu opens both fixed videos with one system application")
    commands.workspace.presentation.selectionState.sessionID = UUID()
    invoke(openBoth)
    precondition(io.opens.count == 1, "a held Open With submenu cannot borrow a new selection session")
    let openBeforeReset = commands.contextMenu(for: [video])!.items.first { $0.title == String(localized: "Open With") }!.submenu!.items[0]
    commands.workspace.relationships.resetEpoch = UUID(); invoke(openBeforeReset)
    precondition(io.opens.count == 1, "a held Open With submenu cannot cross the original reset epoch")
    let image = WallpaperContentItem(reference: local, title: "Image", kind: .image,
        capabilities: [.organize], locator: URL(fileURLWithPath: "/owned/library/image.png"))
    io.handlers[image.fileURL!] = [app]; io.defaults[image.fileURL!] = app
    let openImage = commands.contextMenu(for: [image])!.items.first { $0.title == String(localized: "Open With") }!.submenu!.items[0]
    invoke(openImage)
    precondition(io.opens.count == 2 && io.opens[1].files == [image.fileURL!], "a local image uses the same original menu and application command")
    let openBeforeNavigation = commands.contextMenu(for: [video])!.items.first { $0.title == String(localized: "Open With") }!.submenu!.items[0]
    commands.workspace.presentation.page = .favorites; invoke(openBeforeNavigation)
    precondition(io.opens.count == 2, "a held Open With submenu cannot act on a later page")
    commands.workspace.presentation.page = .downloads
    let web = WallpaperContentItem(reference: remote, title: "Web", kind: .web, capabilities: [.play], locator: downloaded.fileURL)
    let scene = WallpaperContentItem(reference: remote, title: "Scene", kind: .scene, capabilities: [.play], locator: downloaded.fileURL)
    precondition([web, scene].allSatisfy { item in
        commands.contextMenu(for: [item])?.items.contains { $0.title == String(localized: "Open With") } == false
            && commands.contextMenu(for: [video, item])?.items.contains { $0.title == String(localized: "Open With") } == false
    }, "Web and Scene never become file-opening commands, including mixed selections")
    commands.favoriteProjectionCalls = 0; commands.resolveCalls = 0
    let ordinaryFavorite = commands.makeFavoriteAction([local])!
    precondition(commands.resolveCalls == 1 && commands.favoriteProjectionCalls == 1,
        "ordinary callers still resolve and project through the original action factory")
    commands.workspace.relationships.resetEpoch = UUID()
    ordinaryFavorite()
    precondition(commands.favoriteRequests.count == 1, "ordinary favorite actions retain reset revocation")
}
