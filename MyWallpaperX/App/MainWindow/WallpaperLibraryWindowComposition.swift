import AppKit
import Combine

/// The App layer joins the value-based Shell with the existing source owners.
/// It never mirrors selection into four services or owns playback transactions.
@MainActor final class WallpaperLibraryWindowComposition {
    let workspace: WallpaperLibraryWorkspace
    let manager: WallpaperManager
    let images: SILService
    let steam: SteamWorkshopService
    let pixabay: PixabayService
    let sidebar = WallpaperLibrarySidebarController()
    private let detail = AppKitDetailHostViewController()
    let directory = AppKitPlaylistDirectoryController()
    let header = WallpaperPlaylistHeaderView()
    let creationNotice = WallpaperPlaylistCreationNotice()
    private var subscriptions = Set<AnyCancellable>()
    private var windowVisibility: NSKeyValueObservation?
    private var windowObservers: [NSObjectProtocol] = []
    private var lastPage: WallpaperLibraryPage?
    var isSuspended = false
    var lastDirectoryRevision: WallpaperLibraryPresentationState.DirectoryRevision?
    var covers: [UUID: WallpaperPlaylistArtwork] = [:]
    let sidebarDemand = UUID(), directoryDemand = UUID(), gridDemand = UUID(), headerDemand = UUID()
    private var sourceSnapshot: WallpaperPlaybackSequence.Snapshot?
    private var cardState: WallpaperLibraryCardStateProjection?
    private var preparedCardSourceRevision: WallpaperLibraryRenderSignature.SourceRevision?
    private var downloadedContent: [WallpaperReference: WallpaperContentItem] = [:]
    private var playlistNames: [WallpaperReference: [String]] = [:]
    var lastRenderSignature: WallpaperLibraryRenderSignature?
    var picker: WallpaperPlaylistPickerController?
    private var backgroundStyle = WallpaperSettings.defaults.libraryBackgroundStyle
    private weak var listTintSource: ListThumbnailTintSource?
    var onBrowsePageChanged: ((WallpaperLibraryPage?) -> Void)?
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

    var permitsInput: Bool { WallpaperLibrarySheetPresentation.permitsInput(in: split.view.window) }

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
    var trailingPanelInsetHandler: ((CGFloat, NSView?, CGFloat?) -> Void)?
    enum TrailingPanelSide { case queue, inspector }
    struct TrailingPanelHandoff {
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
    var handoff: TrailingPanelHandoff?
    var handoffSequence: UInt64 = 0
    var lastQueueWidth: CGFloat = 0
    var lastInspectorWidth: CGFloat = 0
    var appliedTrailingWidth: CGFloat = -1
    var appliedTrailingHeader: NSView?
    var appliedTrailingHeaderAlpha: CGFloat?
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
    lazy var adapter: WallpaperLibraryCellAdapter = WallpaperLibraryCellAdapter(manager: manager, images: images, steam: steam, pixabay: pixabay,
        isPlaying: { [weak self] in self?.cardState?.isPlaying($0) ?? false },
        isSwitching: { [weak self] in self?.cardState?.isSwitching($0) ?? false },
        makePrimaryAction: { [weak self] content in
            guard let action = self?.makeCardPrimaryAction(content) else { return nil }
            return { [weak self] in
                guard let self, self.grid.select([content.reference], focus: content.reference) else { return }
                action()
            }
        },
        onInspect: { [weak self] content in
            guard let self, self.grid.select([content.reference], focus: content.reference) else { return }
            self.inspector.toggleInspect(content: content, toggleCurrent: self.split.toggleInspector)
        })
    lazy var grid: WallpaperLibraryGridController = WallpaperLibraryGridController { [weak self] collection, path, content, state in
        guard let self else { return NSCollectionViewItem() }
        return self.adapter.makeCell(collection: collection, indexPath: path, content: content, state: state)
    }
    lazy var chrome = WallpaperLibraryPageChrome(content: detail)
    private(set) lazy var playbackBar = WallpaperLibraryPlaybackBar(manager: manager, steam: steam, workspace: workspace, commands: commands)
    private lazy var steamBrowserContent: AppKitSteamWorkshopBrowserView = {
        let view = AppKitSteamWorkshopBrowserView(selection: workspace.presentation.selectionBinding(for: .workshop))
        view.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        view.makeOrganization = { [weak self] in self?.remoteOrganization(for: $0) }
        view.makeInspectorActions = { [weak self] in self?.remoteInspectorActions(for: $0) }
        view.makeOrganizationMenu = { [weak self] in self?.remoteOrganizationMenu(for: $0) }
        return view
    }()
    private lazy var steamBrowser = WallpaperLibraryViewController(steamBrowserContent)
    private lazy var pixabayBrowserContent: PixabayBrowserView = {
        let view = PixabayBrowserView(selection: workspace.presentation.selectionBinding(for: .pixabay))
        view.onCardWillDisplay = { [weak self, weak view] item, collection in
            guard let self, let view, workspace.presentation.page == .pixabay,
                  detail.hostedController?.view === view else { return }
            detail.incomingCardWillDisplay(item, collection: collection)
        }
        view.makeOrganization = { [weak self] in self?.pixabayOrganization(for: $0) }
        view.onInspect = { [weak self] in self?.inspector.inspectPixabayItem($0) }
        view.opensDetailsOnSingleClick = { [weak self] in self?.manager.settings.libraryCardClickAction == .openDetails }
        view.onSelectionChange = { [weak self] in self?.inspector.syncPixabaySelection($0) }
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
    lazy var artwork = WallpaperLibraryArtworkProvider(manager: manager, images: images, steam: steam, pixabay: pixabay)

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

    func start(onTrailingPanelOcclusionChange: @escaping (CGFloat, NSView?, CGFloat?) -> Void = { _, _, _ in }) {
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
        manager.$settings.map(\.libraryListTransitions).removeDuplicates()
            .sink { [weak self] enabled in
                self?.detail.animatesPageTransitions = enabled
                self?.steamBrowserContent.animatesContentAppearance = enabled
                self?.onlineImages.animatesContentTransitions = enabled
            }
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
        grid.onPageTransitionFinished = { [weak self] in
            guard let self, !self.isSuspended else { return }
            let state = self.workspace.presentation.state
            self.render()
            if case .playlist = state.page { self.updateHeader(state) }
        }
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
            guard !isSuspended else { return }
            renderCovers()
            guard !grid.isPageTransitioning,
                  case .playlist = workspace.presentation.state.page else { return }
            updateHeader(workspace.presentation.state)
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
            guard let self, self.permitsInput,
                  let menu = self.commands.contextMenu(for: items, preparedSource: self.currentGridMenuSource) else { return nil }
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
        onlineImages.onNavigate = { [weak self] page, fromDirectory in
            guard let self, self.permitsInput else { return }
            guard case .playlist(let id) = page else { self.navigate(to: page); return }
            guard self.workspace.relationships.playlists.contains(where: { $0.id == id }) else {
                self.navigate(to: .playlists); return
            }
            self.directoryReturnContext = fromDirectory
                ? DirectoryReturnContext(playlistID: id, resetEpoch: self.workspace.relationships.resetEpoch) : nil
            self.navigatePage(to: page)
        }
        inspector.onOnlineImageAuthor = { [weak self] id in
            guard let self, self.permitsInput else { return }
            self.onlineImages.openAuthor(id, from: self.workspace.presentation.page,
                                         fromDirectory: self.makeDirectoryReturnAction() != nil)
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
        guard let reference = workspace.locatePlayingWallpaper() else { return }
        let page = workspace.presentation.page
        directoryReturnContext = nil
        render()
        detail.view.layoutSubtreeIfNeeded()
        grid.centerSelection(reference, page: page, session: workspace.presentation.selectionState.sessionID,
                             transitioning: false)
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
        let signature = WallpaperLibraryRenderSignature(page: state.page, query: query, selection: state.selectionState,
            catalogRevision: catalog.revision, projectionRevision: workspace.projectionRevision,
            relationshipsRevision: relationships.revision, resetEpoch: relationships.resetEpoch,
            sequenceReference: committed?.reference, sequenceTicket: committed?.ticket,
            ticket: manager.playbackSwitch.committed?.ticket,
            pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
            pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket, canEdit: commands.canOrganize,
            recoveryNotice: workspace.recoveryMessage, operationError: state.lastError, operationErrorEvent: state.lastErrorEvent, visible: isVisible,
            items: state.queryResult.items)
        // A scroll anchor is a receipt from the already-scrolled native view.
        // Its echo persists the anchor without rebuilding every visible card.
        guard signature != lastRenderSignature else { return }
        // A local page transition owns the midpoint update. Letting a normal
        // render replace its header/items early would expose new content
        // before the outgoing cards finish; refresh once it completes.
        if grid.isPageTransitioning, state.page == lastPage { return }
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
            playbackBar.resetScrollForPageTransition(); inspector.closeInspector(); inspector.closePreview()
            InspectorHostActions.postClose()
            lastPage = state.page
            onBrowsePageChanged?(state.page)
        }
        updateDirectoryFacts()
        let headerIDs: Set<UUID>
        if case .playlist(let id) = state.page, isVisible { headerIDs = [id] } else { headerIDs = [] }
        artwork.setDemand(sourceToken: headerDemand, playlistIDs: headerIDs)
        renderCovers()
        if state.page == .playlists {
            updatePageChrome(state)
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
                updatePageChrome(state)
                onlineImages.window = split.view.window
                onlineImages.onClipWidthChange = { [weak self] in self?.onGridLayoutChanged?() }
                browser.preferredColumns = state.query.preferredColumns
                detail.present(browser, online: true)
                onlineImages.setVisible(isVisible, page: state.page)
                browser.refreshOrganization()
                bindTint(browser.listThumbnailTintSource)
                return
            }
            if state.page == .pixabay { pixabayBrowserContent.preferredColumns = state.query.preferredColumns }
            else { steamBrowserContent.preferredColumns = state.query.preferredColumns }
            updatePageChrome(state)
            let browser = state.page == .pixabay ? pixabayBrowser : steamBrowser
            detail.present(browser, online: true)
            if state.page == .pixabay { pixabayBrowserContent.refreshOrganization() }
            else { steamBrowserContent.refreshLibraryActions() }
            bindTint(ListThumbnailTintSource.mounted(in: browser.view))
            return
        }
        let hasHeader = if case .playlist = state.page { true } else { false }
        let updateGrid = { [self] in
            grid.update(page: state.page, items: state.queryResult.items, selection: state.selectionState,
                preferredColumns: state.query.preferredColumns, permitsDragging: commands.canOrganize,
                scrollAnchor: state.query.scrollAnchor, scrollOffset: state.query.scrollOffset, scrollAtTop: state.query.scrollAtTop,
                resetScroll: didReset, header: hasHeader ? (header, header.preferredHeight(forWidth:)) : nil,
                animatesStructure: !entering && previousSignature?.query.hasSameFacets(as: state.query) != false)
        }
        let updateHeaderAndGrid = { [self] in
            updatePageChrome(state)
            if case .playlist = state.page { updateHeader(state) }
            updateGrid()
        }
        if entering, detail.hostedController === grid, detail.animatesPageTransitions {
            guard grid.transitionPage(updateHeaderAndGrid) else { return }
        } else {
            updateHeaderAndGrid()
        }
        guard workspace.presentation.page == state.page else { return }
        detail.present(grid)
        guard workspace.presentation.page == state.page, detail.hostedController === grid else { return }
        let selection = state.selectionState, items = state.queryResult.items
        let selected: WallpaperContentItem?
        if !selection.isSelecting, selection.references.count == 1, let target = selection.references.first {
            selected = items.indices.first { items[$0].reference == target }.map { items[$0] }
        } else { selected = nil }
        inspector.syncSelection(content: selected)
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
            let sourceRevision = signature.sourceRevision
            let hasPreparedFacts = preparedCardSourceRevision == sourceRevision
            if cardState != nil, hasPreparedFacts, let previousSignature, signature.hasSameSourceInputs(as: previousSignature) {
                if signature.hasSamePlaybackInputs(as: previousSignature) { return }
                let references = Set([committed?.reference, pending?.proposal.entry.reference].compactMap { $0 })
                let canonical = try references.isEmpty ? [:] : WallpaperLibraryQuery.canonicalReferences(references, relationships: relationships)
                cardState?.updatePlayback(committedReference: committed?.reference,
                    sequenceTicket: committed?.ticket, runtimeTicket: manager.playbackSwitch.committed?.ticket,
                    pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
                    pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket, canonical: canonical)
                return
            }
            // Without aliases these facts belong to the source revision, not
            // to a page. Only a successful preparation records that revision.
            let reuseSharedFacts = relationships.aliases.isEmpty && hasPreparedFacts
            // Keep every page position. Only the first row per provider reference supplies
            // actions, but validate conflicting references too, in original order.
            let pageItems = state.queryResult.items
            var references = pageItems.map(\.reference)
            var downloadOwners: [WallpaperReference: WallpaperReference] = [:]
            if !reuseSharedFacts {
                for index in catalog.downloads.indices {
                    let provider = catalog.downloads[index].providerReference
                    let reference = catalog.downloads[index].reference
                    if let first = downloadOwners[provider] {
                        if first == reference { continue }
                    } else {
                        downloadOwners[provider] = reference
                    }
                    references.append(reference)
                }
            }
            // Downloads are included above. If the page is the entire remaining source,
            // every target is present. Keep targeted allocation for repeated download owners.
            let coversCatalog = relationships.aliases.isEmpty && (reuseSharedFacts ? downloadedContent.count : downloadOwners.count) == catalog.downloads.count && (
                (catalog.images.isEmpty && pageItems.span.isIdentical(to: catalog.videos.span))
                || (catalog.videos.isEmpty && pageItems.span.isIdentical(to: catalog.images.span)))
            let sourceEntries: [WallpaperPlaybackSequence.Entry]
            if reuseSharedFacts, references.isEmpty {
                sourceEntries = []
            } else {
                let resolver = try WallpaperLibraryQuery.Resolver(catalog: catalog, relationships: relationships,
                    scope: coversCatalog ? .sourceRows : .references(references))
                sourceEntries = try workspace.playbackEntries(for: references.prefix(pageItems.count), resolver: resolver)
                if !reuseSharedFacts { downloadedContent = try downloadOwners.mapValues { try resolver.resolve($0) } }
            }
            let projection = try WallpaperLibraryCardStateProjection(items: pageItems, relationships: relationships,
                committedReference: committed?.reference, sequenceTicket: committed?.ticket, runtimeTicket: manager.playbackSwitch.committed?.ticket,
                additionalReferences: relationships.aliases.isEmpty ? [] : relationships.members.map(\.reference),
                pendingReference: pending?.proposal.entry.reference, pendingSequenceTicket: pending?.ticket,
                pendingRuntimeTicket: manager.playbackSwitch.pending?.selection.ticket)
            cardState = projection
            if !reuseSharedFacts {
                let names = Dictionary(relationships.playlists.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                playlistNames = [:]
                for member in relationships.members {
                    if let name = names[member.playlistID] { playlistNames[projection.canonical(member.reference), default: []].append(name) }
                }
            }
            sourceSnapshot = try state.page.isRemoteBrowse ? nil : sourceEntries.first.map {
                try workspace.capturePlaybackSnapshot(for: $0.reference,
                    resolvedProjection: (catalog.revision, relationships.revision, relationships.resetEpoch, sourceEntries))
            }
            preparedCardSourceRevision = sourceRevision
        } catch {
            preparedCardSourceRevision = nil
            cardState = nil; sourceSnapshot = nil; downloadedContent = [:]; playlistNames = [:]
            workspace.presentation.report(error)
        }
    }

    private func currentGridMenuSource() -> WallpaperPlaybackSequence.Snapshot? {
        let state = workspace.presentation.state
        let relationships = workspace.relationships
        let live = WallpaperLibraryRenderSignature.SourceRevision(catalog: workspace.catalog.catalog.revision,
            projection: workspace.projectionRevision, relationships: relationships.revision, resetEpoch: relationships.resetEpoch)
        guard let sourceSnapshot, let signature = lastRenderSignature,
              sourceSnapshot.source == .page(state.page), sourceSnapshot.revision == live.projection,
              signature.page == state.page, signature.sourceRevision == live, preparedCardSourceRevision == live,
              signature.items.span.isIdentical(to: state.queryResult.items.span) else { return nil }
        var query = state.query
        query.preferredColumns = 5; query.scrollAnchor = nil; query.scrollOffset = nil; query.scrollAtTop = nil
        guard sourceSnapshot.sourceQuery == query,
              sourceSnapshot.sourceQuery?.search.utf8.elementsEqual(query.search.utf8) == true else { return nil }
        return sourceSnapshot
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


}
