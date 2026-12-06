import AppKit
import Combine

/// The App layer joins the value-based Shell with the existing source owners.
/// It never mirrors selection into four services or owns playback transactions.
@MainActor final class WallpaperLibraryWindowComposition {
    let workspace: WallpaperLibraryWorkspace
    private let manager: WallpaperManager
    private let images: SILService
    private let steam: SteamWorkshopService
    private let pixabay: PixabayService
    private let sidebar = WallpaperLibrarySidebarController()
    private let detail = AppKitDetailHostViewController()
    private let directory = AppKitPlaylistDirectoryController()
    private let header = WallpaperPlaylistHeaderView()
    private let creationNotice = WallpaperPlaylistCreationNotice()
    private var subscriptions = Set<AnyCancellable>()
    private var windowVisibility: NSKeyValueObservation?
    private var windowObservers: [NSObjectProtocol] = []
    private var lastPage: WallpaperLibraryPage?
    private var isSuspended = false
    private var lastDirectoryRevision: (UInt64, Int64, UUID)?
    private var allEntries: [WallpaperPlaylistDirectoryEntry] = []
    private var covers: [UUID: WallpaperPlaylistArtwork] = [:]
    private let sidebarDemand = UUID(), directoryDemand = UUID(), gridDemand = UUID(), headerDemand = UUID()
    private var sourceSnapshot: WallpaperPlaybackSequence.Snapshot?
    private var cardState: WallpaperLibraryCardStateProjection?
    private var downloadedContent: [WallpaperReference: WallpaperContentItem] = [:]
    private var playlistNames: [WallpaperReference: [String]] = [:]
    private var lastRenderSignature: WallpaperLibraryRenderSignature?
    private var picker: WallpaperPlaylistPickerController?
    private var backgroundStyle = WallpaperSettings.defaults.libraryBackgroundStyle
    private weak var listTintSource: ListThumbnailTintSource?
    var onGridLayoutChanged, onNavigationContextChanged: (() -> Void)?
    private struct DirectoryReturnContext: Equatable {
        let playlistID: UUID
        let resetEpoch: UUID
        let admission = UUID()
    }
    private var directoryReturnContext: DirectoryReturnContext? {
        didSet { if oldValue != directoryReturnContext { onNavigationContextChanged?() } }
    }

    func makeDirectoryReturnAction() -> (() -> Void)? {
        guard let context = directoryReturnContext,
              workspace.presentation.page == .playlist(context.playlistID),
              workspace.relationships.resetEpoch == context.resetEpoch,
              workspace.relationships.playlists.contains(where: { $0.id == context.playlistID }) else { return nil }
        return { [weak self] in
            guard let self, self.directoryReturnContext == context,
                  self.makeDirectoryReturnAction() != nil, self.permitsInput else { return }
            self.navigate(to: .playlists)
        }
    }

    private func invalidateDirectoryReturnContext() {
        guard let context = directoryReturnContext else { return }
        if workspace.presentation.page != .playlist(context.playlistID)
            || workspace.relationships.resetEpoch != context.resetEpoch
            || !workspace.relationships.playlists.contains(where: { $0.id == context.playlistID }) {
            directoryReturnContext = nil
        }
    }

    private var permitsInput: Bool { WallpaperLibrarySheetPresentation.permitsInput(in: split.view.window) }

    var gridClipWidth: CGFloat {
        switch workspace.presentation.page {
        case .workshop: return steamBrowserContent.clipWidth
        case .pixabay: return pixabayBrowserContent.clipWidth
        case .wallhaven, .pixiv: return onlineImages.browser(for: workspace.presentation.page)?.clipWidth ?? 0
        case .playlists: return directory.clipWidth
        default: return grid.isViewLoaded ? grid.scrollView.contentView.bounds.width : 0
        }
    }

    lazy var split: AppKitMainSplitViewController = {
        let controller = AppKitMainSplitViewController(sidebar: sidebar, content: chrome, sidebarTintHost: sidebar.backgroundTintHost)
        controller.onInspectorWillOpen = { [weak self] preferredWidth, proceed in
            guard let self else { proceed(); return }
            // An explicit Inspector open supersedes a queue open that is still
            // waiting for the Inspector to close.
            self.playbackBar.cancelPendingQueueOpen()
            let outgoingStart = max(self.lastQueueWidth, max(0, self.appliedTrailingWidth))
            guard self.playbackBar.isQueuePresented else {
                if outgoingStart > self.lastInspectorWidth + 0.5 {
                    self.beginHandoff(incoming: .inspector, preferredWidth: preferredWidth,
                                      outgoingStart: outgoingStart)
                } else {
                    self.handoff = nil
                }
                proceed()
                return
            }
            if outgoingStart > 0.5 {
                self.beginHandoff(incoming: .inspector, preferredWidth: preferredWidth,
                                  outgoingStart: outgoingStart)
            } else {
                self.handoff = nil
            }
            self.playbackBar.closeQueue(animated: true, completion: proceed)
        }
        controller.onInspectorPanelGeometryChange = { [weak self] width, header in
            self?.applyTrailingPanelOcclusion(width: width, header: header, fromInspector: true)
        }
        controller.onInspectorDidFinalizeClose = { [weak self] in
            self?.handleInspectorFinalizedClose()
        }
        controller.permitsOutsideInteraction = { [weak self] point in
            guard let self else { return false }
            return self.chrome.permitsNoticeInteraction(at: point)
                || self.playbackBar.containsPlaybackControl(at: point)
        }
        return controller
    }()
    private var trailingPanelInsetHandler: ((CGFloat, NSView?) -> Void)?
    private enum TrailingPanelSide { case queue, inspector }
    private struct TrailingPanelHandoff {
        let id: UInt64
        let incoming: TrailingPanelSide
        let incomingPreferredWidth: CGFloat
        let outgoingStartWidth: CGFloat
        var lastIncomingWidth: CGFloat = 0
        var header: NSView?
        var outgoingClosed = false
        var drainFrom: CGFloat?
        var drainPanelWidth: CGFloat = 0
    }
    private var handoff: TrailingPanelHandoff?
    private var handoffSequence: UInt64 = 0
    private var lastQueueWidth: CGFloat = 0
    private var lastInspectorWidth: CGFloat = 0
    private var appliedTrailingWidth: CGFloat = -1
    private var appliedTrailingHeader: NSView?
    lazy var commands = WallpaperLibraryCommands(workspace: workspace, manager: manager, images: images,
        steam: steam, pixabay: pixabay, hostWindow: { [weak self] in self?.split.view.window })
    lazy var inspector = WallpaperLibraryInspectorCoordinator(workspace: workspace, manager: manager, images: images,
        steam: steam, pixabay: pixabay,
        makePrimaryAction: { [weak self] content in
            guard let self else { return nil }
            return self.commands.makePrimaryAction(for: content, from: self.sourceSnapshot)
        }, makeFavoriteAction: { [weak self] item, tracks in tracks ? self?.makeCardFavoriteAction(item) : self?.commands.makeFavoriteAction([item.reference], tracksSelection: false) },
        canOrganize: { [weak self] in self?.commands.canOrganize == true },
        availabilityChanges: commands.availabilityChanges,
        onChoosePlaylist: { [weak self] ref, anchor, tracks in self?.commands.choosePlaylist([ref], anchor: anchor, tracksSelection: tracks) })
    private lazy var adapter: WallpaperLibraryCellAdapter = WallpaperLibraryCellAdapter(manager: manager, images: images, steam: steam, pixabay: pixabay,
        isPlaying: { [weak self] in self?.cardState?.isPlaying($0) ?? false },
        isSwitching: { [weak self] in self?.cardState?.isSwitching($0) ?? false },
        makePrimaryAction: { [weak self] in self?.makeCardPrimaryAction($0) },
        onInspect: { [weak self] content in
            guard let self, self.grid.select([content.reference], focus: content.reference) else { return }
            self.inspector.inspect(content: content)
        })
    private lazy var grid: WallpaperLibraryGridController = WallpaperLibraryGridController { [weak self] collection, path, content, state in
        guard let self else { return NSCollectionViewItem() }
        return self.adapter.makeCell(collection: collection, indexPath: path, content: content, state: state)
    }
    private lazy var chrome = WallpaperLibraryPageChrome(content: detail)
    private(set) lazy var playbackBar = WallpaperLibraryPlaybackBar(manager: manager, steam: steam, workspace: workspace, commands: commands)
    private lazy var steamBrowserContent: AppKitSteamWorkshopBrowserView = {
        let view = AppKitSteamWorkshopBrowserView(selection: workspace.presentation.selectionBinding(for: .workshop))
        view.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        view.makeOrganization = { [weak self] in self?.remoteOrganization(for: $0) }
        view.makeInspectorActions = { [weak self] in self?.remoteInspectorActions(for: $0) }
        view.makeOrganizationMenu = { [weak self] in self?.remoteOrganizationMenu(for: $0) }
        view.makeSelectionMenu = commands.browseSelectionMenu(for: .workshop, order: { [weak view] in view?.orderedSelection ?? [] })
        return view
    }()
    private lazy var steamBrowser = WallpaperLibraryViewController(steamBrowserContent)
    private lazy var pixabayBrowserContent: PixabayBrowserView = {
        let view = PixabayBrowserView(selection: workspace.presentation.selectionBinding(for: .pixabay))
        view.makeOrganization = { [weak self] in self?.pixabayOrganization(for: $0) }
        view.onInspect = { [weak self] in self?.inspector.inspectPixabayItem($0) }
        view.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        view.onSelectionChange = { [weak self] in self?.inspector.syncPixabaySelection($0) }
        view.makeSelectionMenu = commands.browseSelectionMenu(for: .pixabay, order: { [weak view] in view?.orderedSelection ?? [] })
        return view
    }()
    private lazy var pixabayBrowser = WallpaperLibraryViewController(pixabayBrowserContent)
    lazy var onlineImages: WallpaperLibraryOnlineImages = {
        let value = WallpaperLibraryOnlineImages(workspace: workspace, commands: commands, inspector: inspector)
        value.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        value.isPlaying = { [weak self] in self?.cardState?.isPlaying($0) == true }
        value.isSwitching = { [weak self] in self?.cardState?.isSwitching($0) == true }
        return value
    }()
    private lazy var artwork = WallpaperLibraryArtworkProvider(manager: manager, images: images, steam: steam, pixabay: pixabay)

    init(workspace: WallpaperLibraryWorkspace, manager: WallpaperManager, images: SILService,
         steam: SteamWorkshopService, pixabay: PixabayService) {
        self.workspace = workspace; self.manager = manager; self.images = images; self.steam = steam; self.pixabay = pixabay
    }

    var canDeleteSelectedPlaylist: Bool {
        permitsInput && workspace.presentation.page == .playlists && commands.canOrganize && directory.canDeleteSelectedPlaylist
    }

    func deleteSelectedPlaylist() {
        guard canDeleteSelectedPlaylist else { return }
        directory.deleteSelectedPlaylist()
    }

    func start(onTrailingPanelOcclusionChange: @escaping (CGFloat, NSView?) -> Void = { _, _ in }) {
        split.loadViewIfNeeded()
        trailingPanelInsetHandler = onTrailingPanelOcclusionChange
        playbackBar.onLocate = { [weak self] in self?.locatePlayingWallpaper() }
        playbackBar.onTrailingPanelIdle = { [weak self] in self?.handleTrailingPanelIdle() }
        playbackBar.install(in: chrome, onTrailingPanelOcclusionChange: { [weak self] width, header in
            self?.applyTrailingPanelOcclusion(width: width, header: header, fromInspector: false)
        }) { [weak self] proceed in
            guard let self else { proceed(); return }
            let outgoingStart = max(self.lastInspectorWidth, max(0, self.appliedTrailingWidth))
            guard self.split.isInspectorOccupyingTrailingEdge else {
                if outgoingStart > self.lastQueueWidth + 0.5 {
                    self.beginHandoff(incoming: .queue,
                                      preferredWidth: TrailingPanelMetrics.queuePreferredWidth,
                                      outgoingStart: outgoingStart)
                } else {
                    self.handoff = nil
                }
                proceed()
                return
            }
            if outgoingStart > 0.5 {
                self.beginHandoff(incoming: .queue,
                                  preferredWidth: TrailingPanelMetrics.queuePreferredWidth,
                                  outgoingStart: outgoingStart)
            } else {
                self.handoff = nil
            }
            self.split.closeInspector { proceed() }
        }
        configureActions()
        let tint = AppKitListBackgroundTint.shared
        tint.onDemandChange = { [weak self] active in self?.artwork.setDirectoryTintDemanded(active) }
        artwork.setDirectoryTintDemanded(tint.isActive)
        manager.$settings.map(\.libraryBackgroundStyle).removeDuplicates()
            .sink { [weak self] style in self?.applyBackgroundStyle(style) }
            .store(in: &subscriptions)
        if let window = split.view.window {
            windowVisibility = window.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.render() }
            }
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.render() }
                })
            }
        }
        workspace.presentation.$state.receive(on: DispatchQueue.main).sink { [weak self] state in
            self?.workspace.prepareSources(for: state.page, query: state.query)
            self?.render()
        }
            .store(in: &subscriptions)
        workspace.catalog.visibleLocalFactsRefreshed.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.adapter.repairVisiblePreviews()
        }.store(in: &subscriptions)
        workspace.playbackChanges.sink { [weak self] in self?.render() }
            .store(in: &subscriptions)
        commands.availabilityChanges.sink { [weak self] in self?.render() }.store(in: &subscriptions)
        steam.$navigationVersion.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.workspace.presentation.page == .workshop else { return }
                self.steamBrowserContent.refreshLibraryActions()
            }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .appKitSelectItemRequested).receive(on: DispatchQueue.main)
            .compactMap { WallpaperLibraryPage(navigationSelectionKey: $0.userInfo?["selectedItem"] as? String) }
            .sink { [weak self] in self?.navigate(to: $0) }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .appOpenSettingsRequested).receive(on: DispatchQueue.main)
            .sink { _ in SettingsWindowController.shared.showWindow() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .wallpaperManagerDidResetToFreshInstallState).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sidebar.resetSidebarState() }.store(in: &subscriptions)
        render()
    }

    deinit { windowObservers.forEach(NotificationCenter.default.removeObserver) }

    private var isVisible: Bool { split.view.window?.isVisible == true && split.view.window?.isMiniaturized == false }

    private func configureActions() {
        let permitsPullCountInput = { [weak self] in self?.permitsInput == true }
        grid.scrollView.permitsPullCountInput = permitsPullCountInput
        directory.permitsPullCountInput = permitsPullCountInput
        sidebar.makeRecentMenu = { [weak self] in
            guard let self, self.permitsInput else { return nil }
            return self.commands.makeRecentMenu(for: .recent)
        }
        commands.playlists?.coverPreview = { [weak self] id in
            guard let cover = self?.covers[id], !cover.isCustom else { return nil }
            return cover.image
        }
        commands.playlists?.permitsEditing = { [weak self] in self?.commands.canOrganize == true }
        commands.playlists?.availabilityChanges = commands.availabilityChanges
            .merge(with: workspace.presentation.$state.map { _ in () })
            .eraseToAnyPublisher()
        commands.playlists?.onWillPresent = { [weak self] in self?.inspector.closePreview() }
        commands.playlists?.onOpen = { [weak self] id in
            guard let self else { return }
            self.openPlaylist(id, fromDirectory: self.workspace.presentation.page == .playlists)
        }
        sidebar.onNavigate = { [weak self] page in
            guard let self, self.permitsInput else { return }; self.navigate(to: page, reselectedFromSidebar: true)
        }
        sidebar.onPlaylistAction = { [weak self] in self?.performPlaylistAction($0) }
        sidebar.onAddReferences = { [weak self] refs, id in
            guard let self, self.permitsInput, self.commands.canOrganize else { return false }
            return self.workspace.addReferences(refs, to: id)
        }
        directory.onScrollAnchor = { [weak self] id, offset, atTop in
            self?.workspace.presentation.setDirectoryScrollAnchor(id, offset: offset, atTop: atTop)
        }
        grid.onClipWidthChange = { [weak self] _ in self?.onGridLayoutChanged?() }
        directory.onClipWidthChange = { [weak self] _ in self?.onGridLayoutChanged?() }
        steamBrowserContent.onClipWidthChange = { [weak self] _ in self?.onGridLayoutChanged?() }
        pixabayBrowserContent.onClipWidthChange = { [weak self] _ in self?.onGridLayoutChanged?() }
        sidebar.onReorder = { [weak self] ids, completion in
            self?.reorderPlaylists(ids, completion: completion) ?? completion(.failure(UserCollectionsError.staleResetEpoch))
        }
        directory.onAction = { [weak self] in self?.performPlaylistAction($0, fromDirectory: true) }
        directory.onReorder = { [weak self] ids, completion in
            self?.reorderPlaylists(ids, completion: completion) ?? completion(.failure(UserCollectionsError.staleResetEpoch))
        }
        sidebar.onCoverDemand = { [weak self] ids in guard let self else { return }; self.artwork.setDemand(sourceToken: self.sidebarDemand, playlistIDs: ids) }
        directory.onCoverDemand = { [weak self] ids in guard let self else { return }; self.artwork.setDemand(sourceToken: self.directoryDemand, playlistIDs: ids) }
        artwork.loadCustomCover = { [weak workspace] id, completion in
            guard let collections = workspace?.collections else { completion(nil); return {} }
            let epoch = collections.snapshot.resetEpoch
            let task = Task { @MainActor in
                let asset = try? await collections.playlistCoverAsset(id: id, expectedEpoch: epoch)
                guard !Task.isCancelled, collections.snapshot.resetEpoch == epoch else { return }
                completion(asset.flatMap { NSImage(data: $0.imageData) })
            }
            return { task.cancel() }
        }
        artwork.onCoversChanged = { [weak self] covers in
            guard let self else { return }
            self.covers = covers
            if !isSuspended { renderCovers() }
        }
        commands.onInspect = { [weak self] in self?.inspector.inspect(content: $0, tracksSelection: $1) }
        commands.onPreview = { [weak self] in _ = self?.inspector.preview(content: $0, tracksSelection: $1) }
        commands.onCloseInspector = { [weak self] in self?.inspector.closeInspector(); self?.inspector.closePreview() }
        commands.onAddWallpapers = { [weak self] in self?.showPicker(for: $0) }
        commands.playlists?.onCreatedFromMembers = { [weak self] id in self?.showCreatedPlaylistNotice(id) }
        grid.updateCell = { [weak self] in self?.adapter.updateCell($0, content: $1, state: $2) }
        grid.needsCellReplacement = { [weak self] in self?.adapter.needsCellReplacement($0, content: $1) ?? false }
        grid.setCellVisible = { [weak self] in self?.adapter.setVisible($0, $1) }
        grid.onViewport = { [weak self] visible, prefetch, request in
            guard let self else { return }
            self.adapter.updateViewport(visible: visible, prefetch: prefetch, request: request)
            self.workspace.catalog.setVisibleReferences(Set(visible.map(\.providerReference)), sourceToken: self.gridDemand)
        }
        grid.onSelection = { [weak self] selection in
            guard let self, self.permitsInput else { return nil }
            return self.workspace.presentation.acceptSelection(selection)
        }
        grid.onSelectAll = { [weak self] in
            guard let self, self.permitsInput else { return }
            self.commands.selectAll()
        }
        grid.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        grid.onInspect = { [weak self] content in
            guard let self, self.permitsInput else { return }
            self.inspector.inspect(content: content)
        }
        grid.onPrimaryAction = { [weak self] in self?.makeCardPrimaryAction($0)?() }
        grid.onQuickLook = { [weak self] in _ = self?.inspector.preview(content: $0) }
        grid.onDelete = { [weak self] in self?.commands.remove($0) }
        grid.onEscape = { [weak self] in self?.escape() }
        grid.onScrollAnchor = { [weak self] page, reference, offset, atTop in
            self?.workspace.presentation.setScrollAnchor(reference, offset: offset, atTop: atTop, page: page)
        }
        grid.menuProvider = { [weak self] items in
            guard let self, self.permitsInput, let menu = self.commands.contextMenu(for: items) else { return nil }
            menu.requireAppActionPermission { [weak self] in self?.permitsInput == true }
            return menu
        }
        inspector.isSwitching = { [weak self] in self?.cardState?.isSwitching($0) == true }
        inspector.onMoveSelection = { [weak self] key in
            guard let self, self.permitsInput, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: self.split.view.window?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key) else { return }
            if let browser = self.onlineImages.browser(for: self.workspace.presentation.page) { browser.moveSelection(with: event) }
            else { self.grid.collection.keyDown(with: event) }
        }
        onlineImages.onNavigate = { [weak self] page in
            guard let self, self.permitsInput else { return }
            if case .playlist(let id) = page, !self.workspace.relationships.playlists.contains(where: { $0.id == id }) {
                self.navigate(to: .playlists)
            } else { self.navigate(to: page) }
        }
        inspector.onOnlineImageAuthor = { [weak self] id in
            guard let self, self.permitsInput else { return }
            self.onlineImages.openAuthor(id, from: self.workspace.presentation.page)
        }
        inspector.makeSteamAuthorReturnDestination = { [weak self] in self?.makeSteamAuthorReturnDestination() }
        split.onRestoreContentFocus = { [weak self] in self?.restoreContentFocus() }
    }

    func navigate(to page: WallpaperLibraryPage, reselectedFromSidebar: Bool = false) {
        directoryReturnContext = nil
        navigatePage(to: page, reselectedFromSidebar: reselectedFromSidebar)
    }

    private func locatePlayingWallpaper() {
        guard permitsInput else { return }
        let model = workspace.presentation
        let previousPage = model.page
        guard let reference = workspace.locatePlayingWallpaper() else { return }
        directoryReturnContext = nil
        render()
        detail.view.layoutSubtreeIfNeeded()
        grid.centerSelection(reference, page: model.page, session: model.selectionState.sessionID,
                             transitioning: model.page != previousPage)
    }

    private func navigatePage(to page: WallpaperLibraryPage, reselectedFromSidebar: Bool = false) {
        // Provider navigation retains its author, query and scroll context.
        if page == workspace.presentation.page {
            switch page {
            case .workshop where reselectedFromSidebar: steamBrowserContent.scrollToTop()
            case .pixabay where reselectedFromSidebar: pixabayBrowserContent.scrollToTop()
            case .wallhaven where reselectedFromSidebar, .pixiv where reselectedFromSidebar: onlineImages.browser(for: page)?.scrollToTop()
            case .workshop, .pixabay, .wallhaven, .pixiv: break
            case .playlists: directory.scrollToTop()
            default: grid.scrollToTop()
            }
            return
        }
        _ = workspace.presentation.switchPage(page)
    }

    private func openPlaylist(_ id: UUID, fromDirectory: Bool) {
        guard workspace.relationships.playlists.contains(where: { $0.id == id }) else { return }
        directoryReturnContext = fromDirectory && workspace.presentation.page == .playlists
            ? DirectoryReturnContext(playlistID: id, resetEpoch: workspace.relationships.resetEpoch) : nil
        navigatePage(to: .playlist(id))
    }

    private func performPlaylistAction(_ action: PlaylistOrganizationAction, fromDirectory: Bool = false) {
        guard permitsInput else { return }
        if case .open(let id) = action { openPlaylist(id, fromDirectory: fromDirectory); return }
        guard commands.canOrganize else { return }
        commands.playlists?.handle(action)
    }

    private func reorderPlaylists(_ ids: [UUID], completion: @escaping (Result<Int64, Error>) -> Void) {
        guard permitsInput, commands.canOrganize, let actions = commands.playlists else {
            completion(.failure(UserCollectionsError.staleResetEpoch)); return
        }
        actions.reorder(ids, completion: completion)
    }

    func makeSteamAuthorReturnDestination() -> SteamWorkshopAuthorReturnDestination? {
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch, directoryContext = directoryReturnContext
        guard page != .workshop else { return steam.isBrowsingAuthorWorkshop ? nil : (steam.source.isPersonal ? .personal : .discovery) }
        return .library(title: page == .downloads ? String(localized: "Back to Downloaded") : String(localized: "Back")) { [weak self] in
            guard let self, workspace.presentation.page == .workshop else { return }
            guard workspace.relationships.resetEpoch == epoch else { navigate(to: .playlists); return }
            if case .playlist(let id) = page, !workspace.relationships.playlists.contains(where: { $0.id == id }) { navigate(to: .playlists); return }
            directoryReturnContext = directoryContext.map { DirectoryReturnContext(playlistID: $0.playlistID, resetEpoch: epoch) }
            navigatePage(to: page)
        }
    }

    private func applyTrailingPanelOcclusion(width: CGFloat, header: NSView?, fromInspector: Bool) {
        let side: TrailingPanelSide = fromInspector ? .inspector : .queue
        if fromInspector {
            lastInspectorWidth = width
        } else {
            lastQueueWidth = width
        }
        if fromInspector, playbackBar.isQueueOpen, handoff == nil { return }

        var effectiveWidth = width
        var effectiveHeader = header
        if var state = handoff {
            let target = trailingTarget(for: state)
            if side == state.incoming {
                applyIncomingReport(&state, width: width, header: header, target: target,
                                    effectiveWidth: &effectiveWidth, effectiveHeader: &effectiveHeader)
            } else {
                applyOutgoingReport(&state, width: width, header: header,
                                    effectiveWidth: &effectiveWidth, effectiveHeader: &effectiveHeader)
            }
        }
        broadcastTrailingPanel(width: effectiveWidth, header: effectiveHeader)
    }

    /// The outgoing surface leaves while the shared slot holds its width. The
    /// incoming surface then moves the slot to its own width in step with its
    /// slide, so the playback bar, notice and titlebar move once instead of
    /// collapsing and reopening.
    private func applyOutgoingReport(_ state: inout TrailingPanelHandoff, width: CGFloat, header: NSView?,
                                     effectiveWidth: inout CGFloat, effectiveHeader: inout NSView?) {
        if state.outgoingClosed {
            if width > 0.5 {
                // A gate normally supersedes this handoff before a reopen. If
                // it did not, let the reopened panel own the slot directly.
                handoff = nil
                effectiveWidth = width
                effectiveHeader = header
            } else {
                effectiveWidth = state.outgoingStartWidth
                if let header { state.header = header }
                if let held = state.header { effectiveHeader = effectiveHeader ?? held }
                handoff = state
            }
            return
        }
        if width > state.outgoingStartWidth + 0.5 {
            // The outgoing surface restarted before it finished leaving.
            effectiveWidth = width
            if let header { state.header = header }
            if let held = state.header { effectiveHeader = effectiveHeader ?? held }
            handoff = nil
            return
        }
        effectiveWidth = state.outgoingStartWidth
        if let header { state.header = header }
        if let held = state.header { effectiveHeader = effectiveHeader ?? held }
        if width > 0.5 {
            handoff = state
            return
        }
        state.outgoingClosed = true
        handoff = state
        let stateID = state.id
        DispatchQueue.main.async { [weak self] in
            self?.releaseHandoffIfIncomingAbsent(id: stateID)
        }
    }

    private func applyIncomingReport(_ state: inout TrailingPanelHandoff, width: CGFloat, header: NSView?,
                                     target: CGFloat, effectiveWidth: inout CGFloat,
                                     effectiveHeader: inout NSView?) {
        guard target > 0.5 else {
            handoff = nil
            effectiveWidth = width
            effectiveHeader = header
            return
        }
        if let drainFrom = state.drainFrom {
            if width > state.drainPanelWidth + 0.5 {
                handoff = nil
                effectiveWidth = width
                effectiveHeader = header
                return
            }
            let ratio = state.drainPanelWidth > 0 ? min(1, max(0, width / state.drainPanelWidth)) : 0
            effectiveWidth = drainFrom * ratio
            if let header { effectiveHeader = header }
            if width <= 0.5 {
                handoff = nil
                effectiveWidth = 0
                effectiveHeader = nil
            } else {
                handoff = state
            }
            return
        }
        if width + 0.5 < state.lastIncomingWidth {
            // The incoming surface reversed. Drain the held slot with it
            // instead of snapping to the new visible width.
            state.drainFrom = appliedTrailingWidth >= 0 ? appliedTrailingWidth : state.outgoingStartWidth
            state.drainPanelWidth = max(0.5, state.lastIncomingWidth)
            handoff = state
            let ratio = state.drainPanelWidth > 0 ? min(1, max(0, width / state.drainPanelWidth)) : 0
            effectiveWidth = state.drainFrom! * ratio
            if let header { effectiveHeader = header }
            return
        }
        state.lastIncomingWidth = width
        if let header { state.header = header }
        let progress = target > 0 ? min(1, max(0, width / target)) : 0
        effectiveWidth = state.outgoingStartWidth + (target - state.outgoingStartWidth) * progress
        if let held = state.header { effectiveHeader = effectiveHeader ?? held }
        if target <= 0 || width >= target - 0.5 {
            handoff = nil
        } else {
            handoff = state
        }
    }

    private func trailingTarget(for state: TrailingPanelHandoff) -> CGFloat {
        let preferred = state.incoming == .queue
            ? TrailingPanelMetrics.queuePreferredWidth
            : state.incomingPreferredWidth
        return TrailingPanelMetrics.width(preferred: preferred, available: chrome.view.bounds.width)
    }

    private func beginHandoff(incoming: TrailingPanelSide, preferredWidth: CGFloat, outgoingStart: CGFloat) {
        handoffSequence &+= 1
        handoff = TrailingPanelHandoff(
            id: handoffSequence, incoming: incoming, incomingPreferredWidth: preferredWidth,
            outgoingStartWidth: max(0, outgoingStart), header: appliedTrailingHeader)
    }

    private func releaseHandoffIfIncomingAbsent(id: UInt64) {
        guard let state = handoff, state.id == id else { return }
        switch state.incoming {
        case .queue:
            guard !playbackBar.isQueuePresented else { return }
        case .inspector:
            guard !split.isInspectorOccupyingTrailingEdge else { return }
        }
        // The outgoing surface may have reopened while this check was queued.
        guard !playbackBar.isQueuePresented, !split.isInspectorOccupyingTrailingEdge else { return }
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    private func handleInspectorFinalizedClose() {
        if handoff?.incoming == .inspector { handoff = nil }
        guard !playbackBar.isQueuePresented else { return }
        // The close completion drains before this callback, so a queue that
        // was meant to follow is already presented. Otherwise no panel owns
        // the edge and any waiting handoff is stale.
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    private func handleTrailingPanelIdle() {
        if handoff?.incoming == .queue { handoff = nil }
        guard !split.isInspectorOccupyingTrailingEdge, !playbackBar.isQueuePresented else {
            return
        }
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    private func broadcastTrailingPanel(width: CGFloat, header: NSView?) {
        let available = max(0, chrome.view.bounds.width)
        let visible = min(max(0, width), available)
        guard abs(visible - appliedTrailingWidth) > 0.5 || header !== appliedTrailingHeader else { return }
        appliedTrailingWidth = visible
        appliedTrailingHeader = header
        playbackBar.setTrailingOcclusion(visible)
        chrome.setTrailingPanelOcclusion(visible)
        trailingPanelInsetHandler?(visible, header)
    }

    func render() {
        let model = workspace.presentation, state = model.state
        if isSuspended {
            if state.page == .playlists && backgroundStyle == .listCoverTint { updateDirectoryFacts() }
            bindLocalTint(state)
            return
        }
        let relationships = workspace.relationships, catalog = workspace.catalog.catalog
        var query = state.query
        query.scrollAnchor = nil
        query.scrollOffset = nil
        query.scrollAtTop = nil
        let committed = manager.libraryPlaybackSequence.committed
        let pending = manager.libraryPlaybackSequence.pending
        let signature = WallpaperLibraryRenderSignature(page: state.page, query: query, items: state.queryResult.items, selection: state.selectionState,
            catalogRevision: catalog.revision, projectionRevision: workspace.projectionRevision,
            relationshipsRevision: relationships.revision, resetEpoch: relationships.resetEpoch,
            sequenceReference: committed?.reference, sequenceTicket: committed?.ticket,
            ticket: manager.playbackSwitch.committed?.ticket,
            pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
            pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket, canEdit: commands.canOrganize,
            recoveryNotice: workspace.recoveryMessage, operationError: state.lastError, operationErrorEvent: state.lastErrorEvent, visible: isVisible)
        // A scroll anchor is a receipt from the already-scrolled native view.
        // Its echo persists the anchor without rebuilding every visible card.
        guard signature != lastRenderSignature else { return }
        if signature.visible != lastRenderSignature?.visible { playbackBar.setWindowVisible(signature.visible) }
        let previousSignature = lastRenderSignature
        let didReset = lastRenderSignature.map { $0.resetEpoch != relationships.resetEpoch } ?? false
        if didReset { grid.invalidateScrollReceipt(); directory.invalidateScrollReceipt() }
        invalidateDirectoryReturnContext()
        if state.page != lastPage || didReset { creationNotice.dismiss() }
        lastRenderSignature = signature
        configureFileDrop(for: state.page)
        let entering = state.page != lastPage || didReset
        if entering {
            playbackBar.clearScrollGesture(); inspector.closeInspector(); inspector.closePreview()
            NotificationCenter.default.post(name: .inspectorHostCloseRequested, object: nil)
            lastPage = state.page
            publishRemoteMode(state.page)
        }
        updateDirectoryFacts()
        let headerIDs: Set<UUID>
        if case .playlist(let id) = state.page, isVisible { headerIDs = [id] } else { headerIDs = [] }
        artwork.setDemand(sourceToken: headerDemand, playlistIDs: headerIDs)
        renderCovers()
        updatePageChrome(state)
        if state.page == .playlists {
            detail.present(directory)
            if entering {
                directory.restoreScrollAnchor(state.directoryScrollAnchor, offset: state.directoryScrollOffset,
                    atTop: state.directoryScrollAtTop)
            }
            bindLocalTint(state)
            return
        }
        prepareCardState(state, catalog: catalog, relationships: relationships, signature: signature, previousSignature: previousSignature)
        if state.page.isRemoteBrowse {
            if let browser = onlineImages.browser(for: state.page) {
                onlineImages.window = split.view.window
                onlineImages.onClipWidthChange = { [weak self] in self?.onGridLayoutChanged?() }
                browser.preferredColumns = state.query.preferredColumns
                detail.present(browser)
                onlineImages.setVisible(isVisible, page: state.page)
                browser.refreshOrganization()
                bindTint(browser.listThumbnailTintSource)
                return
            }
            if state.page == .pixabay { pixabayBrowserContent.preferredColumns = state.query.preferredColumns }
            else { steamBrowserContent.preferredColumns = state.query.preferredColumns }
            let browser = state.page == .pixabay ? pixabayBrowser : steamBrowser
            detail.present(browser)
            if state.page == .pixabay { pixabayBrowserContent.refreshOrganization() }
            else { steamBrowserContent.refreshLibraryActions() }
            bindTint(ListThumbnailTintSource.mounted(in: browser.view))
            return
        }
        let hasHeader = if case .playlist = state.page { true } else { false }
        grid.update(page: state.page, items: state.queryResult.items, selection: state.selectionState,
            preferredColumns: state.query.preferredColumns, permitsDragging: commands.canOrganize,
            scrollAnchor: state.query.scrollAnchor, scrollOffset: state.query.scrollOffset, scrollAtTop: state.query.scrollAtTop,
            resetScroll: didReset, header: hasHeader ? (header, header.preferredHeight(forWidth:)) : nil,
            animatesStructure: previousSignature?.query.hasSameFacets(as: state.query) != false)
        detail.present(grid)
        let selected = state.selectionState.references.count == 1 ? state.queryResult.items.first { state.selectionState.references.contains($0.reference) } : nil
        inspector.syncSelection(content: state.selectionState.isSelecting ? nil : selected)
        bindLocalTint(state)
    }
    private func bindLocalTint(_ state: WallpaperLibraryPresentationState) {
        guard !state.page.isRemoteBrowse else { return }
        if state.page == .playlists {
            artwork.updateCurrentDirectory(firstPlaylistID: backgroundStyle == .listCoverTint ? state.directoryEntries.first?.id : nil)
        } else { artwork.updateCurrentList(first: state.queryResult.items.first) }
        bindTint(artwork.currentListTintSource)
    }

    private func bindTint(_ source: ListThumbnailTintSource?) {
        listTintSource = source
        if backgroundStyle == .listCoverTint { split.bindTint(source) }
    }

    private func applyBackgroundStyle(_ style: LibraryBackgroundStyle) {
        backgroundStyle = style
        let usesTint = style != .macOSNative
        sidebar.setUsesThumbnailTint(usesTint)
        split.setUsesThumbnailTint(usesTint)
        if workspace.presentation.page == .playlists {
            artwork.updateCurrentDirectory(firstPlaylistID: style == .listCoverTint ? workspace.presentation.state.directoryEntries.first?.id : nil)
        }
        workspace.onCommittedArtwork = nil
        switch style {
        case .macOSNative: split.bindTint(nil)
        case .listCoverTint: split.bindTint(listTintSource)
        case .currentPlaybackTint:
            workspace.onCommittedArtwork = { [weak self] in self?.artwork.updatePlaybackTint($0) }
            refreshPlaybackTint()
            split.bindTint(artwork.currentPlaybackTintSource)
        }
    }

    private func refreshPlaybackTint() {
        guard backgroundStyle == .currentPlaybackTint else { return }
        let playback = manager.libraryPlaybackSequence.committed
        let content = playback.flatMap { playback in
            playback.ticket == manager.playbackSwitch.committed?.ticket ? try? workspace.content(for: playback.reference) : nil
        }
        artwork.updatePlaybackTint(content)
    }

    private func configureFileDrop(for page: WallpaperLibraryPage) {
        grid.onImportFiles = nil
        switch page {
        case .videos, .images, .playlist: break
        default: return
        }
        guard commands.canOrganize else { return }
        let epoch = workspace.relationships.resetEpoch
        grid.onImportFiles = { [weak self] urls in
            guard let self, self.permitsInput, self.workspace.presentation.page == page,
                  self.workspace.relationships.resetEpoch == epoch, self.commands.canImport else { return false }
            self.commands.importFiles(urls)
            return true
        }
    }

    private func prepareCardState(_ state: WallpaperLibraryPresentationState, catalog: WallpaperLibraryCatalog,
                                  relationships: UserCollectionsSnapshot, signature: WallpaperLibraryRenderSignature, previousSignature: WallpaperLibraryRenderSignature?) {
        do {
            let committed = manager.libraryPlaybackSequence.committed
            let pending = manager.libraryPlaybackSequence.pending
            if cardState != nil, let previousSignature, signature.hasSameSourceInputs(as: previousSignature) {
                if signature.hasSamePlaybackInputs(as: previousSignature) { return }
                let references = Set([committed?.reference, pending?.proposal.entry.reference].compactMap { $0 })
                let canonical = try references.isEmpty ? [:] : WallpaperLibraryQuery.canonicalReferences(references, relationships: relationships)
                cardState?.updatePlayback(committedReference: committed?.reference,
                    sequenceTicket: committed?.ticket, runtimeTicket: manager.playbackSwitch.committed?.ticket,
                    pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
                    pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket, canonical: canonical)
                return
            }
            var seen = Set<WallpaperReference>()
            let references = (state.queryResult.items.map(\.reference) + catalog.downloads.map(\.reference)).filter { seen.insert($0).inserted }
            let resolved = try WallpaperLibraryQuery.resolve(references, catalog: catalog, relationships: relationships)
            let byReference = Dictionary(zip(references, resolved), uniquingKeysWith: { first, _ in first })
            downloadedContent = Dictionary(catalog.downloads.compactMap { item in
                byReference[item.reference].map { (item.providerReference, $0) }
            }, uniquingKeysWith: { first, _ in first })
            let projection = try WallpaperLibraryCardStateProjection(items: state.queryResult.items + resolved, relationships: relationships,
                committedReference: committed?.reference, sequenceTicket: committed?.ticket, runtimeTicket: manager.playbackSwitch.committed?.ticket,
                additionalReferences: relationships.members.map(\.reference),
                pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
                pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket)
            cardState = projection
            let names = Dictionary(relationships.playlists.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            playlistNames = [:]
            for member in relationships.members {
                if let name = names[member.playlistID] { playlistNames[projection.canonical(member.reference), default: []].append(name) }
            }
            let sourceItems = state.queryResult.items.compactMap { byReference[$0.reference] }
            sourceSnapshot = try state.page.isRemoteBrowse ? nil : sourceItems.first.map {
                try workspace.capturePlaybackSnapshot(for: $0.reference,
                    resolvedProjection: (catalog.revision, relationships.revision, relationships.resetEpoch, sourceItems))
            }
        } catch {
            cardState = nil; sourceSnapshot = nil; downloadedContent = [:]; playlistNames = [:]
            workspace.presentation.report(error)
        }
    }

    private func makeCardPrimaryAction(_ content: WallpaperContentItem) -> (() -> Void)? {
        guard let cardState, !cardState.isSwitching(content.reference) else { return nil }
        return commands.makePrimaryAction(for: content, from: sourceSnapshot,
            renderedPlaying: cardState.isPlaying(content.reference), renderedTicket: cardState.committedTicket)
    }

    private func makeCardFavoriteAction(_ content: WallpaperContentItem) -> (() -> Void)? {
        guard let cardState else { return nil }
        let action = cardState.favoriteActionState(for: content, canEdit: commands.canOrganize)
        guard action.canExecute else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let sessionID = workspace.presentation.selectionState.sessionID
        return { [weak self] in
            guard let self, self.permitsInput, self.workspace.presentation.page == page,
                  self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.selectionState.sessionID == sessionID else { return }
            self.commands.toggleFavorite([content.reference], expectingRemoval: action.isRemoving)
        }
    }

    private func pixabayOrganization(for item: PixabayVideoItem) -> WallpaperInspectorActions? {
        guard workspace.presentation.page == .pixabay else { return nil }
        let provider = WallpaperReference(provider: .pixabay, sourceID: String(item.id))
        guard let content = downloadedContent[provider], content.publishedAvailability.isPublishedLocally, let cardState else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let sessionID = workspace.presentation.selectionState.sessionID
        let primary = remotePrimaryAction(content, page: page, epoch: epoch, sessionID: sessionID)
        let favorite = makeCardFavoriteAction(content)
        return .init(state: .init(isPlaying: cardState.isPlaying(content.reference),
            isSwitching: cardState.isSwitching(content.reference), isFavorite: cardState.isFavorite(content.reference),
            canPerformPrimary: primary != nil, canFavorite: favorite != nil,
            canOrganize: commands.canOrganize && content.capabilities.contains(.organize),
            playlistNames: playlistNames[cardState.canonical(content.reference)] ?? []),
            onPrimary: { primary?() }, onToggleFavorite: { favorite?() }, onChoosePlaylist: { [weak self] anchor in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID) else { return }
                self.commands.choosePlaylist([content.reference], anchor: anchor)
            }, makePlaylistMenu: { [weak self] permitsAction in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID) else { return nil }
                return self.commands.makePlaylistMenu([content.reference], permitsAction: permitsAction)
            }, onRestoreLibrary: commands.makeRestoreLibraryAction(for: content))
    }

    private func remoteOrganization(for item: SteamWorkshopBrowserItem) -> AppKitSteamWorkshopBrowserItem.OrganizationPresentation? {
        guard workspace.presentation.page == .workshop else { return nil }
        let provider = WallpaperReference(provider: .steamWorkshop, sourceID: item.id)
        guard let content = downloadedContent[provider], content.publishedAvailability.isPublishedLocally, let cardState else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let sessionID = workspace.presentation.selectionState.sessionID
        let navigationVersion = steam.navigationVersion
        let primary = remotePrimaryAction(content, page: page, epoch: epoch, sessionID: sessionID, navigationVersion: navigationVersion)
        let favorite = makeCardFavoriteAction(content)
        return .init(isFavorite: cardState.isFavorite(content.reference),
            canFavorite: favorite != nil,
            isPlaying: cardState.isPlaying(content.reference), isSwitching: cardState.isSwitching(content.reference), canPlay: primary != nil,
            canDownload: !content.capabilities.intersection([.download, .retryDownload, .retryUpdate]).isEmpty,
            canCancel: content.capabilities.contains(.cancelDownload), onFavorite: { [weak self] in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID,
                    navigationVersion: navigationVersion) else { return }
                favorite?()
            }, onPrimary: primary)
    }

    private func remoteOrganizationMenu(for item: SteamWorkshopBrowserItem) -> NSMenu? {
        let provider = WallpaperReference(provider: .steamWorkshop, sourceID: item.id)
        guard let content = downloadedContent[provider], content.publishedAvailability.isPublishedLocally,
              let organization = remoteOrganization(for: item) else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let sessionID = workspace.presentation.selectionState.sessionID
        let navigationVersion = steam.navigationVersion
        let menu = NSMenu()
        menu.autoenablesItems = false
        let favorite = ActionMenuItem(title: organization.isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite"), symbol: "heart") {
            organization.onFavorite?()
        }
        favorite.isEnabled = organization.canFavorite
        menu.addItem(favorite)
        let playlist = NSMenuItem(title: String(localized: "Add to Playlist"), action: nil, keyEquivalent: "")
        playlist.image = NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil)
        playlist.submenu = commands.makePlaylistMenu([content.reference], permitsAction: { [weak self] in
            self?.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID, navigationVersion: navigationVersion) == true
        })
        playlist.isEnabled = commands.canOrganize && content.capabilities.contains(.organize) && playlist.submenu != nil
        menu.addItem(playlist)
        if let restore = commands.makeRestoreLibraryAction(for: content) {
            menu.addItem(ActionMenuItem(title: String(localized: "Add Back to My Downloads"), symbol: "arrow.down.to.line") { [weak self] in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID,
                    navigationVersion: navigationVersion) else { return }
                restore()
            })
        }
        return menu
    }

    private var selectedBrowserReference: WallpaperReference? {
        switch workspace.presentation.page {
        case .workshop: return steamBrowserContent.selectedItem.map { .init(provider: .steamWorkshop, sourceID: $0.id) }
        case .pixabay: return pixabayBrowserContent.selectedItem.map { .init(provider: .pixabay, sourceID: String($0.id)) }
        case .wallhaven, .pixiv: return onlineImages.selectedContent?.reference
        default: return nil
        }
    }
    private func bindSelectedBrowserAction(_ action: @escaping () -> Void) -> (() -> Void)? {
        guard let reference = selectedBrowserReference else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch, navigation = steam.navigationVersion
        let session = workspace.presentation.selectionState.sessionID
        return { [weak self] in
            guard let self, self.isVisible, self.permitsInput, self.workspace.presentation.page == page,
                  self.workspace.relationships.resetEpoch == epoch, self.workspace.presentation.selectionState.sessionID == session,
                  self.selectedBrowserReference == reference, page != .workshop || self.steam.navigationVersion == navigation else { return }
            action()
        }
    }
    func selectedBrowserPrimaryAction() -> (title: String, action: () -> Void)? {
        let title: String, action: () -> Void
        switch workspace.presentation.page {
        case .workshop:
            guard let primary = steamBrowserContent.selectedPrimaryCommand else { return nil }
            title = primary.title; action = primary.action
        case .pixabay:
            guard let primary = pixabayBrowserContent.selectedPrimaryAction, let reference = selectedBrowserReference else { return nil }
            title = workspace.isPlaying(reference) ? String(localized: "Stop Playback") : downloadedContent[reference]?.publishedAvailability.isPublishedLocally == true ? String(localized: "Set as Wallpaper") : String(localized: "Download Video")
            action = primary
        default:
            guard let primary = onlineImages.selectedPrimaryAction() else { return nil }
            title = primary.title; action = primary.action
        }
        return bindSelectedBrowserAction(action).map { (title, $0) }
    }
    func selectedBrowserInfoAction() -> (() -> Void)? {
        switch workspace.presentation.page {
        case .workshop: return bindSelectedBrowserAction { [weak self] in _ = self?.steamBrowserContent.inspectSelectedItem() }
        case .pixabay: return bindSelectedBrowserAction { [weak self] in _ = self?.pixabayBrowserContent.inspectSelectedItem() }
        case .wallhaven, .pixiv: return bindSelectedBrowserAction { [weak self] in self?.onlineImages.inspectSelected() }
        default: return nil
        }
    }
    func selectedBrowserPreviewAction() -> (() -> Void)? {
        guard onlineImages.selectedContent?.capabilities.contains(.quickLook) == true else { return nil }
        return bindSelectedBrowserAction { [weak self] in self?.onlineImages.previewSelected() }
    }
    func selectedBrowserOrganizationActions() -> WallpaperInspectorActions? {
        if workspace.presentation.page == .wallhaven || workspace.presentation.page == .pixiv {
            return onlineImages.selectedOrganizationActions()
        }
        let actions: WallpaperInspectorActions?
        switch workspace.presentation.page {
        case .workshop: actions = steamBrowserContent.selectedItem.flatMap { remoteInspectorActions(for: $0, requiresInspectedItem: false) }
        case .pixabay: actions = pixabayBrowserContent.selectedItem.flatMap { pixabayOrganization(for: $0) }
        default: actions = nil
        }
        guard let actions, let reference = selectedBrowserReference else { return nil }
        // Source actions already own page/epoch/ticket checks. Only the grid
        // identity is added here; an Inspector's selection is a different slot.
        return .init(state: actions.state, onPrimary: actions.onPrimary, onToggleFavorite: { [weak self] in
            guard self?.selectedBrowserReference == reference else { return }
            actions.onToggleFavorite()
        }, onChoosePlaylist: { [weak self] anchor in
            guard self?.selectedBrowserReference == reference else { return }
            actions.onChoosePlaylist(anchor)
        })
    }

    private func acceptsRemoteAction(page: WallpaperLibraryPage, epoch: UUID, sessionID: UUID, selectedID: String? = nil, navigationVersion: Int? = nil) -> Bool {
        guard permitsInput, workspace.presentation.page == page, page.isRemoteBrowse,
              workspace.relationships.resetEpoch == epoch, workspace.presentation.selectionState.sessionID == sessionID else { return false }
        if let navigationVersion, steam.navigationVersion != navigationVersion { return false }
        return selectedID.map { steam.selectedBrowserItem?.id.utf8.elementsEqual($0.utf8) == true } ?? true
    }

    private func remotePrimaryAction(_ content: WallpaperContentItem, page: WallpaperLibraryPage, epoch: UUID, sessionID: UUID,
                                     selectedID: String? = nil, navigationVersion: Int? = nil) -> (() -> Void)? {
        guard let cardState, !cardState.isSwitching(content.reference) else { return nil }
        if cardState.isPlaying(content.reference), let ticket = cardState.committedTicket {
            return { [weak self] in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID, selectedID: selectedID, navigationVersion: navigationVersion) else { return }
                self.commands.stop(content.reference, expectedTicket: ticket)
            }
        }
        guard content.capabilities.contains(.play) else { return nil }
        return { [weak self] in
            guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID, selectedID: selectedID, navigationVersion: navigationVersion) else { return }
            self.workspace.requestSingle(content.reference)
        }
    }

    private func remoteInspectorActions(for item: SteamWorkshopBrowserItem, requiresInspectedItem: Bool = true) -> WallpaperInspectorActions? {
        guard workspace.presentation.page == .workshop else { return nil }
        let provider = WallpaperReference(provider: .steamWorkshop, sourceID: item.id)
        guard let content = downloadedContent[provider], content.publishedAvailability.isPublishedLocally, let cardState else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let sessionID = workspace.presentation.selectionState.sessionID
        let navigationVersion = steam.navigationVersion
        let selectedID = requiresInspectedItem ? item.id : nil
        let primary = remotePrimaryAction(content, page: page, epoch: epoch, sessionID: sessionID, selectedID: selectedID, navigationVersion: navigationVersion)
        let favorite = makeCardFavoriteAction(content)
        return .init(state: .init(isPlaying: cardState.isPlaying(content.reference),
            isSwitching: cardState.isSwitching(content.reference), isFavorite: cardState.isFavorite(content.reference),
            canPerformPrimary: primary != nil, canFavorite: favorite != nil,
            canOrganize: commands.canOrganize && content.capabilities.contains(.organize),
            playlistNames: playlistNames[cardState.canonical(content.reference)] ?? []), onPrimary: { primary?() },
            onToggleFavorite: { [weak self] in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID, selectedID: selectedID, navigationVersion: navigationVersion) else { return }
                favorite?()
            }, onChoosePlaylist: { [weak self] anchor in
                guard let self, self.acceptsRemoteAction(page: page, epoch: epoch, sessionID: sessionID, selectedID: selectedID, navigationVersion: navigationVersion) else { return }
                self.commands.choosePlaylist([content.reference], anchor: anchor)
            })
    }

    private func updateDirectoryFacts() {
        let revision = (workspace.catalog.catalog.revision, workspace.relationships.revision, workspace.relationships.resetEpoch)
        guard lastDirectoryRevision?.0 != revision.0 || lastDirectoryRevision?.1 != revision.1
                || lastDirectoryRevision?.2 != revision.2 else { return }
        lastDirectoryRevision = revision
        do {
            allEntries = try WallpaperLibraryQuery.directory(state: .init(), catalog: workspace.catalog.catalog, relationships: workspace.relationships)
            artwork.update(entries: allEntries, resetEpoch: workspace.relationships.resetEpoch,
                customCovers: Dictionary(uniqueKeysWithValues: workspace.relationships.playlists.compactMap { row in
                row.customCoverAssetID.map { (row.id, $0) }
            }), resolve: { [weak workspace] refs in
                guard let workspace else { return [] }
                workspace.prepareSources(Set(refs.map(\.provider)))
                return (try? WallpaperLibraryQuery.resolve(refs, catalog: workspace.catalog.catalog, relationships: workspace.relationships)) ?? []
            })
        } catch { workspace.presentation.report(error) }
    }

    private func renderCovers() {
        let state = workspace.presentation.state
        let count = state.page == .playlists ? workspace.relationships.playlists.count : state.queryResult.unfilteredCount
        sidebar.update(page: state.page, playlists: workspace.relationships.playlists, counts: state.page.isRemoteBrowse ? [:] : [state.page: count],
            covers: covers.compactMapValues(\.image), canEdit: commands.canOrganize, resetEpoch: workspace.relationships.resetEpoch, relationshipsRevision: workspace.relationships.revision)
        if state.page == .playlists {
            directory.update(entries: state.directoryEntries, covers: covers, preferredColumns: state.query.preferredColumns,
                permitsReordering: commands.canOrganize && workspace.presentation.permitsDirectoryReordering, canEdit: commands.canOrganize, resetEpoch: workspace.relationships.resetEpoch, relationshipsRevision: workspace.presentation.relationshipsRevision)
        }
        if case .playlist = state.page { updateHeader(state) }
    }

    private func updateHeader(_ state: WallpaperLibraryPresentationState) {
        guard case .playlist(let id) = state.page, let entry = allEntries.first(where: { $0.id == id }) else { return }
        let playable = state.queryResult.items.filter { $0.capabilities.contains(.play) }.count
        let query = state.query
        let filtered = !query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || query.hasFacets
        let summary = filtered ? String(localized: "Showing \(state.queryResult.items.count) of \(entry.count) wallpapers") : String(localized: "\(entry.count) wallpapers")
        header.update(name: entry.name, summary: summary, image: covers[id]?.image, canPlay: playable > 0, canAdd: commands.canOrganize,
            descriptionText: workspace.relationships.playlists.first(where: { $0.id == id })?.descriptionText, playableCount: playable,
            play: { [weak self] in
                guard let self, self.permitsInput else { return }
                self.commands.playDisplayed()
            }, random: { [weak self] in
                guard let self, self.permitsInput else { return }
                self.commands.playDisplayed(random: true)
            },
            add: { [weak self] in self?.showPicker(for: id) })
    }

    private func updatePageChrome(_ state: WallpaperLibraryPresentationState) {
        let page = state.page, epoch = workspace.relationships.resetEpoch
        func action(_ title: String, _ perform: @escaping (WallpaperLibraryWindowComposition) -> Void) -> (String, () -> Void) {
            (title, { [weak self] in
                guard let self, self.permitsInput, self.workspace.presentation.page == page,
                      self.workspace.relationships.resetEpoch == epoch else { return }
                perform(self)
            })
        }
        let filtered = !state.query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.query.hasFacets
        var message: String?, actions: [(String, () -> Void)] = []
        var notices = [workspace.recoveryMessage, state.lastError].compactMap { $0 }.filter { !$0.isEmpty }
        var noticeActions: [(String, () -> Void)] = []
        let dependencies = (try? WallpaperLibraryQuery.requiredProviders(page: state.page, state: state.query, relationships: workspace.relationships)) ?? []
        if state.page == .playlists {
            let total = workspace.relationships.playlists.count, visible = state.directoryEntries.count
            directory.setPullCountText(visible == total ? String(localized: "\(total) playlists") : String(localized: "Showing \(visible) of \(total) playlists"))
        } else if case .playlist = page {
            grid.scrollView.pullCountText = nil
        } else if !state.page.isRemoteBrowse {
            let total = state.queryResult.unfilteredCount, visible = state.queryResult.items.count
            let fullCountKnown: Bool
            switch page {
            case .videos, .images, .downloads:
                // The total precedes provider filtering. Keep the original
                // filtered dependencies below for empty/loading feedback.
                let allProviders = (try? WallpaperLibraryQuery.requiredProviders(page: page, state: .init(), relationships: workspace.relationships)) ?? []
                fullCountKnown = allProviders.isSubset(of: workspace.catalog.catalog.loadedProviders)
            default:
                // Relation pages include unresolved canonical placeholders.
                fullCountKnown = true
            }
            if fullCountKnown {
                grid.scrollView.pullCountText = visible == total ? String(localized: "\(total) wallpapers") : String(localized: "Showing \(visible) of \(total) wallpapers")
            } else {
                grid.scrollView.pullCountText = total > 0 ? (filtered ? String(localized: "Showing \(visible) of \(total) loaded wallpapers") : String(localized: "Loaded \(total) wallpapers")) : nil
            }
        }
        var failedProviders: Set<WallpaperProvider> = []
        for provider in [.pixabay] + OnlineImageSource.allCases.map(\.provider) where dependencies.contains(provider) {
            guard let scan = workspace.catalog.catalog.sourceScanStatuses[provider] else { continue }
            let notice: String
            switch scan.phase {
            case .loading where scan.hasSuccessfulScan:
                notice = provider == .pixabay ? String(localized: "Refreshing downloaded Pixabay wallpapers…") : String(localized: "Refreshing downloaded online images…")
            case .ready(let warnings) where !warnings.isEmpty:
                let title = provider == .pixabay ? String(localized: "Downloaded from Pixabay:") : String(localized: "Online images:")
                notice = ([title] + warnings).joined(separator: "\n")
            case .failed(let reason):
                failedProviders.insert(provider)
                notice = scan.hasSuccessfulScan ? String(localized: "Refresh failed. The current content was kept.") + "\n" + reason : reason
            case .loading, .ready: continue
            }
            if !notices.contains(notice) { notices.append(notice) }
        }
        let scanFailed = !failedProviders.isEmpty
        if failedProviders.contains(.pixabay) {
            noticeActions.append(action(String(localized: "Retry Loading")) { $0.pixabay.refreshDownloadedContent() })
        }
        let failedSources = Set(OnlineImageSource.allCases.filter { failedProviders.contains($0.provider) })
        if !failedSources.isEmpty {
            noticeActions.append(action(String(localized: "Retry Loading Online Image")) { _ in OnlineImageLibrary.shared.refreshLocal(failedSources) })
        }
        if state.page == .playlists {
            if state.directoryEntries.isEmpty, !state.query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                message = String(localized: "No playlists match the filters")
                actions = [action(String(localized: "Clear Search")) { composition in
                    var query = composition.workspace.presentation.queryState
                    query.search = ""
                    _ = composition.workspace.presentation.setQueryState(query)
                }]
            }
        } else if !state.page.isRemoteBrowse, state.queryResult.items.isEmpty {
            if scanFailed { message = String(localized: "No wallpapers to show right now") }
            else if !dependencies.isSubset(of: workspace.catalog.catalog.loadedProviders) { message = String(localized: "Loading wallpaper…") }
            else if filtered {
                message = String(localized: "No wallpapers match the filters")
                actions = [action(String(localized: "Clear Filters")) { composition in
                    var query = composition.workspace.presentation.queryState
                    query.search = ""; query.clearFacets()
                    _ = composition.workspace.presentation.setQueryState(query)
                }]
            } else {
                switch state.page {
                case .videos, .images:
                    message = state.page == .images ? String(localized: "Import images to build your wallpaper library") : String(localized: "Import videos to build your wallpaper library")
                    if commands.canImport { actions = [action(String(localized: "Import")) { $0.commands.importFiles() }] }
                case .downloads:
                    message = String(localized: "Downloaded wallpapers will appear here")
                case .recent: message = String(localized: "Wallpapers you’ve played will appear here")
                case .favorites: message = String(localized: "Wallpapers marked as Favorites will appear here")
                case .playlist:
                    message = String(localized: "Add wallpapers from the top to start building this playlist.")
                default: break
                }
            }
        }
        chrome.update(notices: notices, empty: message, noticeActions: noticeActions, actions: actions,
                      errorEvent: state.lastErrorEvent, hasError: state.lastError != nil || scanFailed)
    }

    private func publishRemoteMode(_ page: WallpaperLibraryPage) {
        NotificationCenter.default.post(name: .steamWorkshopModeDidChange, object: nil,
            userInfo: ["enabled": page == .workshop])
        NotificationCenter.default.post(name: .pixabayModeDidChange, object: nil, userInfo: ["enabled": page == .pixabay])
    }

    private func showPicker(for id: UUID) {
        guard permitsInput, commands.canOrganize, picker == nil else { return }
        let picker = WallpaperPlaylistPickerController(workspace: workspace, manager: manager, images: images, steam: steam,
            pixabay: pixabay, destination: .playlist(id), hostWindow: { [weak self] in self?.split.view.window })
        self.picker = picker
        picker.onClose = { [weak self] in self?.picker = nil }
        inspector.closePreview()
        picker.show()
    }

    private func showCreatedPlaylistNotice(_ id: UUID) {
        guard let playlist = workspace.relationships.playlists.first(where: { $0.id == id }),
              let window = split.view.window else { return }
        let epoch = workspace.relationships.resetEpoch
        let page = workspace.presentation.page
        creationNotice.show(name: playlist.name, in: window) { [weak self] in
            guard let self, self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.collections?.isResetting != true, self.workspace.presentation.page == page,
                  self.workspace.relationships.playlists.contains(where: { $0.id == id }) else { return }
            self.navigate(to: .playlist(id))
        }
    }

    func restoreContentFocus() {
        if let browser = onlineImages.browser(for: workspace.presentation.page) { browser.requestFocus(); return }
        guard !workspace.presentation.page.isRemoteBrowse, workspace.presentation.page != .playlists else { return }
        grid.collection.window?.makeFirstResponder(grid.collection)
    }

    func escape() {
        if inspector.previewReference != nil { inspector.closePreview() }
        else if inspector.inspectedReference != nil { inspector.closeInspector() }
        else if !playbackBar.closeQueue(animated: true, restoringFocus: true), workspace.presentation.selectionState.isSelecting { commands.toggleSelectionMode() }
    }

    /// The window is hidden, not retired: release transient surfaces and visible
    /// image demand, then resume the same composition on reopen. Keep the
    /// subscriptions; reviving a closed window without them leaves its stale
    /// grid visible while every action renders nothing.
    func suspendForWindowClose() {
        isSuspended = true; playbackBar.setWindowVisible(false)
        onlineImages.close(); creationNotice.dismiss()
        inspector.closeInspector(); inspector.closePreview()
        for token in [sidebarDemand, directoryDemand, headerDemand] { artwork.setDemand(sourceToken: token, playlistIDs: []) }
        workspace.catalog.setVisibleReferences([], sourceToken: gridDemand)
        adapter.updateViewport(visible: [], prefetch: [])
        picker?.close(); commands.playlists?.close()
    }

    func resumeAfterWindowOpen() {
        guard isSuspended else { return }
        isSuspended = false; lastRenderSignature = nil
        publishRemoteMode(workspace.presentation.page); render()
    }
}
