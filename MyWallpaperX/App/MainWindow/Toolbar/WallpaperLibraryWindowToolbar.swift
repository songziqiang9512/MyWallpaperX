import AppKit
import Combine

/// The window owns exactly one NSToolbar. Remote providers supply their
/// existing controls; local controls consume the same page value as the grid.
@MainActor final class WallpaperLibraryWindowToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    var onFilterEdited: (() -> Void)?
    private enum Action: String, CaseIterable {
        case title = "ToolbarTitle", importFiles, select, remove, favorite, addToPlaylist
        case back, downloadTasks, more, filter, sort, zoom, zoomOut, zoomIn, search
        var id: NSToolbarItem.Identifier { .init(rawValue) }
    }
    private let workspace: WallpaperLibraryWorkspace
    private let commands: WallpaperLibraryCommands
    private let gridWidth: () -> CGFloat
    private let makeDirectoryReturnAction: () -> (() -> Void)?
    private weak var window: NSWindow?
    private var subscription: AnyCancellable?
    private var availabilitySubscription: AnyCancellable?
    private var downloadSubscription: AnyCancellable?
    private let downloads: DownloadTasksController
    private lazy var downloadPopover = downloads.makePopoverController()
    private let filterPopover: NSPopover = { let value = NSPopover(); value.behavior = .transient; return value }()
    private lazy var filterScrollDismissal = ToolbarPopoverScrollDismissal(popover: filterPopover)
    private var filterPage: WallpaperLibraryPage?
    private var searchVisibility: AnyCancellable?
    private var browserObserver: NSObjectProtocol?
    private var layoutObservers: [NSObjectProtocol] = []
    private let titleLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private let panelInset = NSTitlebarAccessoryViewController()
    private weak var installedPanelHeader: NSView?
    private var headerCrossfadeGeneration = 0
    private var isHeaderCrossfading = false
    private var lastIdentifiers: [NSToolbarItem.Identifier] = []
    private var items: [Action: NSToolbarItem] = [:]
    private var menuActions: [ObjectIdentifier: Action] = [:]
    let toolbar: NSToolbar
    private let steam: SteamWorkshopBrowseControls
    private let pixabay: PixabayBrowseControls
    private let imageTools: OnlineImageToolbarController
    private let onlineImages: WallpaperLibraryOnlineImages
    private lazy var zoomControl: WallpaperLibraryZoomControl = {
        let control = WallpaperLibraryZoomControl()
        control.makeAction = { [weak self] in self?.makeZoomAction(delta: $0) }
        return control
    }()

    init(window: NSWindow, workspace: WallpaperLibraryWorkspace, commands: WallpaperLibraryCommands,
         gridWidth: @escaping () -> CGFloat, makeDirectoryReturnAction: @escaping () -> (() -> Void)? = { nil },
         onlineImages: WallpaperLibraryOnlineImages, downloads: DownloadTasksController) {
        self.window = window; self.workspace = workspace; self.commands = commands
        self.onlineImages = onlineImages
        self.downloads = downloads
        self.gridWidth = gridWidth
        self.makeDirectoryReturnAction = makeDirectoryReturnAction
        let toolbar = NSToolbar(identifier: .init("MainWindowToolbar"))
        self.toolbar = toolbar
        steam = SteamWorkshopBrowseControls(window: window)
        pixabay = PixabayBrowseControls(window: window)
        imageTools = OnlineImageToolbarController(images: onlineImages, workspace: workspace, window: window)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.sizeMode = .regular
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.wantsLayer = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let minimumTitleWidth = titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 100)
        minimumTitleWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([minimumTitleWidth, titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 280)])
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        steam.titleUpdateHandler = { [weak self] _ in
            guard let self, [.workshop].contains(self.workspace.presentation.page) else { return }
            self.refresh()
        }
        searchVisibility = observeBrowseSearchVisibility(in: window, steam: steam, pixabay: pixabay)
        onlineImages.onChange = { [weak self] in self?.refresh() }
        steam.makeZoomAction = { [weak self] in self?.makeZoomAction(delta: $0) }
        pixabay.makeZoomAction = { [weak self] in self?.makeZoomAction(delta: $0) }
        // Native scroll receipts and page notices do not change toolbar commands.
        // Keep zoom and the source revisions that change titles or capabilities.
        struct RefreshInput: Equatable {
            let page: WallpaperLibraryPage
            let query: WallpaperLibraryQueryState
            let items: [WallpaperContentItem]
            let count: Int
            let directoryCount: Int
            let selection: WallpaperLibrarySelectionState
            let editing: Bool
            let revision: Int64?
            let epoch: UUID?
            let catalogRevision: UInt64?
        }
        subscription = workspace.presentation.$state.map { [weak workspace] (state: WallpaperLibraryPresentationState) -> RefreshInput in
            var query = state.query
            query.scrollAnchor = nil; query.scrollOffset = nil; query.scrollAtTop = nil
            let revision: Int64? = workspace?.relationships.revision
            let epoch: UUID? = workspace?.relationships.resetEpoch
            let catalogRevision: UInt64? = workspace?.catalog.catalog.revision
            return RefreshInput(page: state.page, query: query, items: state.queryResult.items,
                count: state.queryResult.unfilteredCount, directoryCount: state.directoryEntries.count,
                selection: state.selectionState, editing: state.allowsEditing, revision: revision,
                epoch: epoch, catalogRevision: catalogRevision)
        }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }
        availabilitySubscription = commands.availabilityChanges.sink { [weak self] _ in self?.refresh() }
        browserObserver = NotificationCenter.default.addObserver(forName: .steamWorkshopBrowseContextDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.workspace.presentation.page == .workshop else { return }
                self.steam.syncBrowserContextControls()
                self.refresh()
            }
        }
        layoutObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSourceLayout() }
        })
        layoutObservers.append(NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: nil, queue: .main) { [weak self, weak window] note in
            MainActor.assumeIsolated {
                guard let window, (note.object as? NSSplitView)?.window === window else { return }
                self?.refreshSourceLayout()
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            layoutObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        downloadSubscription = downloads.changes.sink { [weak self] in self?.updateDownloads() }
        refresh()
    }

    deinit {
        if let browserObserver { NotificationCenter.default.removeObserver(browserObserver) }
        layoutObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// One titlebar slot is shared by the playback queue and the Inspector.
    /// The active panel supplies its header; switching panels swaps the view
    /// instead of stacking two headers.
    func setTrailingPanelInset(_ width: CGFloat, header: NSView?, headerAlpha: CGFloat? = nil) {
        guard let window else { return }
        if width == 0, !panelInset.isViewLoaded { return }
        if width > 0, !panelInset.isViewLoaded {
            panelInset.layoutAttribute = .right
            panelInset.view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: TrailingPanelMetrics.headerHeight))
            panelInset.view.clipsToBounds = true
            window.addTitlebarAccessoryViewController(panelInset)
        }
        let host = panelInset.view
        if host.frame.width != width {
            host.setFrameSize(NSSize(width: width, height: host.frame.height))
        }
        if let header, width >= TrailingPanelMetrics.headerMinimumWidth {
            if let headerAlpha {
                headerCrossfadeGeneration &+= 1
                isHeaderCrossfading = false
                installedPanelHeader?.layer?.removeAllAnimations()
                if installedPanelHeader !== header {
                    installedPanelHeader?.removeFromSuperview()
                    installedPanelHeader = header
                    header.autoresizingMask = [.height]
                    header.setFrameSize(NSSize(width: width, height: host.bounds.height))
                    host.addSubview(header)
                }
                header.layer?.removeAllAnimations()
                header.alphaValue = headerAlpha
                header.isHidden = headerAlpha <= 0.01
                header.setFrameSize(NSSize(width: width, height: host.bounds.height))
                return
            }
            if installedPanelHeader !== header {
                let generation = headerCrossfadeGeneration &+ 1
                headerCrossfadeGeneration = generation
                isHeaderCrossfading = true
                let outgoing = installedPanelHeader
                installedPanelHeader = header
                header.autoresizingMask = [.height]
                header.setFrameSize(NSSize(width: width, height: host.bounds.height))
                header.isHidden = false
                if let outgoing {
                    header.alphaValue = 0
                    host.addSubview(header, positioned: .above, relativeTo: outgoing)
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        outgoing.animator().alphaValue = 0
                        header.animator().alphaValue = 1
                    } completionHandler: { [weak self, weak outgoing, weak header] in
                        MainActor.assumeIsolated {
                            guard let self, generation == self.headerCrossfadeGeneration else { return }
                            self.isHeaderCrossfading = false
                            outgoing?.removeFromSuperview()
                            header?.alphaValue = 1
                        }
                    }
                } else {
                    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    header.alphaValue = reducedMotion ? 1 : 0
                    host.addSubview(header)
                    if !reducedMotion {
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0.16
                            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            header.animator().alphaValue = 1
                        } completionHandler: { [weak self, weak header] in
                            MainActor.assumeIsolated {
                                guard let self, generation == self.headerCrossfadeGeneration else { return }
                                self.isHeaderCrossfading = false
                                header?.alphaValue = 1
                            }
                        }
                    } else {
                        isHeaderCrossfading = false
                    }
                }
            } else if !isHeaderCrossfading {
                header.alphaValue = 1
            }
            header.setFrameSize(NSSize(width: width, height: host.bounds.height))
            header.isHidden = false
        } else {
            installedPanelHeader?.isHidden = true
            if width == 0 {
                installedPanelHeader?.removeFromSuperview()
                installedPanelHeader = nil
            }
        }
    }

    private var title: String {
        let page = workspace.presentation.page
        if case .playlist(let id) = page { return page.title(playlistName: workspace.relationships.playlists.first { $0.id == id }?.name) }
        if page == .workshop { return SteamWorkshopService.shared.browserSectionTitle }
        if let author = onlineImages.session(for: page)?.state.author { return author.displayName }
        return page.title()
    }

    private var identifiers: [NSToolbarItem.Identifier] {
        let page = workspace.presentation.page
        var prefix: [NSToolbarItem.Identifier] = [.sidebarTrackingSeparator, Action.title.id, .flexibleSpace]
        if page.isRemoteBrowse {
            let selection: [[Action]] = workspace.presentation.selectionState.isSelecting
                ? [[.select], [.favorite, .addToPlaylist]] : [[.select]]
            prefix += grouped(selection) + [.space]
        }
        if page == .workshop {
            return prefix + steam.browserIdentifiers
        }
        if page == .pixabay {
            return prefix + pixabay.pixabayIdentifiers
        }
        if page == .wallhaven || page == .pixiv { return prefix + imageTools.identifiers }
        let groups: [[Action]]
        switch page {
        case .videos, .images: groups = [[.importFiles, .select], [.remove, .favorite, .more], [.sort], [.zoom], [.search]]
        case .downloads:
            return prefix + [Action.downloadTasks.id, .space]
                + grouped([[.select], [.remove, .favorite, .more], [.filter, .sort], [.zoom], [.search]])
        case .recent: groups = [[.select], [.remove, .favorite, .more], [.filter], [.zoom], [.search]]
        case .favorites: groups = [[.select, .addToPlaylist], [.remove, .more], [.filter, .sort], [.zoom], [.search]]
        case .playlist: groups = [[.select], [.remove, .favorite, .more], [.filter, .sort], [.zoom], [.search]]
        case .playlists: groups = [[.zoom], [.search]]
        default: groups = []
        }
        let returnGroup: [[Action]] = makeDirectoryReturnAction() == nil ? [] : [[.back]]
        return prefix + grouped(returnGroup + groups)
    }

    private func grouped(_ groups: [[Action]]) -> [NSToolbarItem.Identifier] {
        groups.filter { !$0.isEmpty }.enumerated().flatMap { index, group in
            (index == 0 ? [] : [.space]) + group.map(\.id)
        }
    }

    func activateBrowseControls(for page: WallpaperLibraryPage?) {
        steam.setActive(page == .workshop)
        pixabay.setActive(page == .pixabay)
    }

    func refresh() {
        if filterPage != nil, filterPage != workspace.presentation.page || !permitsInput {
            filterPopover.performClose(nil); filterPage = nil
        }
        if filterPopover.isShown { (filterPopover.contentViewController as? WallpaperFilterPanelController)?.synchronize() }
        imageTools.refresh()
        let state = workspace.presentation.selectionState
        let requested = identifiers
        if requested != lastIdentifiers {
            for change in requested.difference(from: toolbar.items.map(\.itemIdentifier)) {
                switch change {
                case .remove(let index, _, _): toolbar.removeItem(at: index)
                case .insert(let index, let id, _): toolbar.insertItem(withItemIdentifier: id, at: index)
                }
            }
            lastIdentifiers = requested
        }
        updateTitle(state.isSelecting ? String(localized: "\(title) · \(state.references.count) selected") : title)
        let model = workspace.presentation
        if searchField.stringValue != model.queryState.search { searchField.stringValue = model.queryState.search }
        searchField.placeholderString = String(localized: "Search in \(title)")
        searchField.setAccessibilityLabel(searchField.placeholderString)
        if let select = items[.select] {
            let title = label(.select)
            select.label = title
            select.paletteLabel = title
            select.toolTip = title
            select.image = NSImage(systemSymbolName: symbol(.select), accessibilityDescription: nil)
        }
        items[.remove]?.label = commands.removalTitle
        items[.remove]?.toolTip = commands.removalTitle
        items[.remove]?.image = NSImage(systemSymbolName: symbol(.remove), accessibilityDescription: commands.removalTitle)
        let selection = commands.selection
        let favorite = commands.favoriteActionState(for: selection)
        items[.favorite]?.label = favorite.title
        items[.favorite]?.paletteLabel = favorite.title
        items[.favorite]?.toolTip = favorite.title
        items[.favorite]?.image = NSImage(systemSymbolName: favorite.isRemoving ? "heart.fill" : "heart", accessibilityDescription: favorite.title)
        for (action, item) in items {
            item.isEnabled = enabled(action, selection: selection, favoriteEnabled: favorite.canExecute)
            (item.view as? NSControl)?.isEnabled = item.isEnabled
            if action != .title, action == .back || action == .filter || item.action == #selector(invoke(_:)) {
                item.menuFormRepresentation = actionMenuRepresentation(action, title: action == .favorite ? favorite.title : label(action),
                    symbol: action == .favorite ? (favorite.isRemoving ? "heart.fill" : "heart") : symbol(action),
                    enabled: item.isEnabled, selection: selection,
                    favorite: action == .favorite ? commands.makeFavoriteAction(resolved: (selection, favorite)) : nil)
            }
        }
        updateDownloads()
        refreshQueryDescriptions()
        refreshSourceLayout()
    }

    private func updateDownloads() {
        guard let item = items[.downloadTasks] else { return }
        let count = downloads.unfinishedCount
        let title = count > 0 ? String(localized: "Downloads · \(count) in progress") : String(localized: "Downloads")
        item.label = title; item.paletteLabel = title; item.toolTip = title
        item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: title)
        item.menuFormRepresentation = actionMenuRepresentation(.downloadTasks, title: title,
            symbol: "arrow.down.circle", enabled: permitsInput, selection: [])
    }

    private func updateTitle(_ value: String) {
        let model = workspace.presentation
        let summary: String?
        if model.page.isRemoteBrowse { summary = nil }
        else if model.page == .playlists {
            summary = String(localized: "Showing \(model.directoryEntries.count) of \(workspace.relationships.playlists.count) playlists")
        } else {
            summary = String(localized: "Showing \(model.queryResult.items.count) of \(model.queryResult.unfilteredCount) wallpapers")
        }
        if titleLabel.stringValue != value {
            if !titleLabel.stringValue.isEmpty, titleLabel.window?.occlusionState.contains(.visible) == true,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = UIInteractionAnimation.selectionFadeDuration
                titleLabel.layer?.add(transition, forKey: "title-change")
            }
            titleLabel.stringValue = value
        }
        titleLabel.setAccessibilityLabel(value)
        titleLabel.setAccessibilityHelp(summary)
        items[.title]?.label = value
        items[.title]?.paletteLabel = value
        items[.title]?.toolTip = summary.map { "\(value)\n\($0)" } ?? value
    }

    func refreshSourceLayout() {
        let columns = workspace.presentation.queryState.preferredColumns, width = gridWidth()
        zoomControl.update(preferredColumns: columns, clipWidth: width, canDispatch: width.isFinite && width > 0)
        items[.zoom]?.isEnabled = width.isFinite && width > 0 && permitsInput
        items[.zoom]?.menuFormRepresentation = zoomControl.menuRepresentation()
        switch workspace.presentation.page {
        case .pixabay: pixabay.configureZoom(preferredColumns: columns, clipWidth: width)
        case .workshop: steam.configureZoom(preferredColumns: columns, clipWidth: width)
        default: break
        }
    }

    func canZoom(delta: Int) -> Bool { enabled(delta > 0 ? .zoomIn : .zoomOut) }

    private var permitsInput: Bool { WallpaperLibrarySheetPresentation.permitsInput(in: window) }

    private func enabled(_ action: Action, selection: [WallpaperContentItem]? = nil,
                         favoriteEnabled: Bool? = nil) -> Bool {
        guard action == .title || permitsInput else { return false }
        switch action {
        case .back: return makeDirectoryReturnAction() != nil
        case .importFiles: return commands.canImport
        case .select: return commands.canToggleSelection
        case .more: return !(selection ?? commands.selection).isEmpty
        case .remove: return commands.canOrganize && !(selection ?? commands.selection).isEmpty
        case .favorite: return favoriteEnabled ?? commands.canFavorite
        case .addToPlaylist:
            let items = selection ?? commands.selection
            return commands.canOrganize && !items.isEmpty && items.allSatisfy { $0.capabilities.contains(.organize) }
        case .zoom: return gridWidth() > 0
        case .zoomOut, .zoomIn:
            let availability = WallpaperLibraryGridMetrics.zoomAvailability(
                preferredColumns: workspace.presentation.queryState.preferredColumns, clipWidth: gridWidth())
            return gridWidth() > 0 && (action == .zoomOut ? availability.canZoomOut : availability.canZoomIn)
        default: return true
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let action = Action(rawValue: id.rawValue) else { return steam.makeItem(for: id) ?? pixabay.makeItem(for: id) ?? imageTools.makeItem(for: id) }
        if let existing = items[action] { return existing }
        let item: NSToolbarItem
        if action == .back {
            item = NSToolbarItem(itemIdentifier: id)
            let button = NSButton(title: String(localized: "Back"), target: self, action: #selector(returnToDirectory))
            WallpaperLibraryControlStyle.capsule(button)
            button.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            item.view = button
        } else if action == .zoom {
            item = NSToolbarItem(itemIdentifier: id)
            item.view = zoomControl
        } else if action == .search {
            let search = NSSearchToolbarItem(itemIdentifier: id)
            search.searchField = searchField
            searchField.translatesAutoresizingMaskIntoConstraints = false
            searchField.widthAnchor.constraint(equalToConstant: WallpaperLibraryControlStyle.toolbarSearchWidth).isActive = true
            search.preferredWidthForSearchField = WallpaperLibraryControlStyle.toolbarSearchWidth
            item = search
        } else if action == .filter {
            item = NSToolbarItem(itemIdentifier: id)
            let button = NSButton(title: "", target: self, action: #selector(toggleFilter))
            WallpaperLibraryControlStyle.capsule(button)
            button.image = NSImage(systemSymbolName: symbol(action), accessibilityDescription: String(localized: "Filter"))
            button.imagePosition = .imageOnly
            item.view = button
        } else if [.more, .sort, .addToPlaylist].contains(action) {
            let menuItem = NSToolbarItem(itemIdentifier: id)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            menuActions[ObjectIdentifier(menu)] = action
            menuItem.image = NSImage(systemSymbolName: symbol(action), accessibilityDescription: nil)
            let button = NSButton(title: "", target: self, action: #selector(showToolbarMenu(_:)))
            WallpaperLibraryControlStyle.capsule(button)
            button.image = menuItem.image
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(label(action))
            button.menu = menu
            menuItem.view = button
            let overflow = NSMenuItem(title: label(action), action: nil, keyEquivalent: "")
            overflow.submenu = menu
            menuItem.menuFormRepresentation = overflow
            item = menuItem
        } else {
            item = NSToolbarItem(itemIdentifier: id)
            item.target = self; item.action = #selector(invoke(_:))
            item.isBordered = action != .title
            if action == .title {
                let title = NSStackView(views: [titleLabel])
                title.edgeInsets = NSEdgeInsets(top: 0, left: WallpaperLibraryGridMetrics.edgeInset, bottom: 0, right: 0)
                item.view = title
            }
            else { item.image = NSImage(systemSymbolName: symbol(action), accessibilityDescription: nil) }
        }
        item.label = label(action)
        item.paletteLabel = item.label
        item.toolTip = item.label
        item.autovalidates = false
        item.visibilityPriority = [.title, .search, .importFiles].contains(action) ? .high
            : ([.zoom, .favorite, .addToPlaylist, .more].contains(action) ? .low : .standard)
        items[action] = item
        return item
    }

    private func label(_ action: Action) -> String {
        switch action {
        case .title: return title
        case .back: return String(localized: "Back to All Playlists")
        case .importFiles: return String(localized: "Import")
        case .select: return workspace.presentation.selectionState.isSelecting ? String(localized: "Done") : String(localized: "Select")
        case .remove: return commands.removalTitle
        case .favorite: return commands.favoriteActionState.title
        case .addToPlaylist: return String(localized: "Add to Playlist")
        case .downloadTasks: return String(localized: "Downloads")
        case .more: return String(localized: "More")
        case .filter: return String(localized: "Filter")
        case .sort: return String(localized: "Sort")
        case .zoom: return String(localized: "Zoom")
        case .zoomOut: return String(localized: "Zoom Out")
        case .zoomIn: return String(localized: "Zoom In")
        case .search: return String(localized: "Search")
        }
    }

    private func symbol(_ action: Action) -> String {
        switch action {
        case .back: return "chevron.backward"
        case .importFiles: return "plus"
        case .select: return workspace.presentation.selectionState.isSelecting ? "checkmark.circle.fill" : "checkmark.circle"
        case .remove: return "trash"
        case .favorite: return commands.favoriteActionState.isRemoving ? "heart.fill" : "heart"
        case .addToPlaylist: return "text.badge.plus"
        case .downloadTasks: return "arrow.down.circle"
        case .more: return "ellipsis.circle"
        case .filter: return WallpaperLibraryControlStyle.filterSymbol
        case .sort: return WallpaperLibraryControlStyle.sortSymbol
        case .zoomOut: return "minus.magnifyingglass"
        case .zoomIn: return "plus.magnifyingglass"
        default: return "square.grid.2x2"
        }
    }

    @objc private func returnToDirectory() {
        guard permitsInput else { return }; makeDirectoryReturnAction()?()
    }

    @objc private func invoke(_ sender: NSToolbarItem) {
        guard let action = Action(rawValue: sender.itemIdentifier.rawValue), enabled(action) else { return }
        perform(action)
    }

    @objc private func showToolbarMenu(_ sender: NSButton) {
        guard let menu = sender.menu, let action = menuActions[ObjectIdentifier(menu)], enabled(action) else { return }
        ToolbarMenu.popUp(anchor: sender, menu: menu)
    }

    @objc private func toggleFilter() {
        guard enabled(.filter), let item = items[.filter], let anchor = window?.contentView else { return }
        if filterPopover.isShown { filterPopover.performClose(nil); return }
        filterPage = workspace.presentation.page
        let panel = makeFilterPanel()
        filterPopover.contentViewController = panel; panel.loadViewIfNeeded()
        filterPopover.contentSize = panel.preferredContentSize
        filterScrollDismissal.watch(relativeTo: anchor)
        filterPopover.show(relativeTo: item)
    }

    private func actionMenuRepresentation(_ action: Action, title: String, symbol: String,
                                          enabled: Bool, selection: [WallpaperContentItem], favorite: (() -> Void)? = nil) -> NSMenuItem {
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let back = action == .back ? makeDirectoryReturnAction() : nil
        let removedItems = action == .remove ? selection : []
        let selectionSession = workspace.presentation.selectionState.sessionID
        let item = ActionMenuItem(title: title, symbol: symbol) { [weak self] in
            guard let self, self.workspace.presentation.page == page, self.workspace.relationships.resetEpoch == epoch,
                  self.enabled(action) else { return }
            if action == .back { back?() }
            else if action == .favorite { favorite?() }
            else if action == .remove {
                guard self.commands.canOrganize, self.workspace.presentation.selectionState.sessionID == selectionSession else { return }
                self.commands.remove(removedItems, from: page)
            } else { self.perform(action) }
        }
        item.isEnabled = action == .favorite ? favorite != nil : enabled
        return item
    }

    private func perform(_ action: Action) {
        switch action {
        case .back: makeDirectoryReturnAction()?()
        case .importFiles: commands.importFiles()
        case .select: commands.toggleSelectionMode()
        case .remove: commands.remove()
        case .favorite: commands.toggleFavorite()
        case .filter: toggleFilter()
        case .downloadTasks:
            if let item = items[.downloadTasks], let window { downloadPopover.toggle(relativeTo: item, in: window) }
        case .zoomOut, .zoomIn: performZoom(delta: action == .zoomIn ? 1 : -1)
        default: break
        }
    }

    func performZoom(delta: Int) {
        makeZoomAction(delta: delta)?()
    }

    private func makeZoomAction(delta: Int) -> (() -> Void)? {
        guard delta != 0, canZoom(delta: delta) else { return nil }
        let page = workspace.presentation.page
        let epoch = workspace.relationships.resetEpoch
        return { [weak self] in
            guard let self, self.workspace.presentation.page == page,
                  self.workspace.relationships.resetEpoch == epoch, self.canZoom(delta: delta) else { return }
            var query = self.workspace.presentation.queryState
            query.preferredColumns = WallpaperLibraryGridMetrics.zoomedColumns(
                preferredColumns: query.preferredColumns, delta: delta, clipWidth: self.gridWidth())
            _ = self.workspace.presentation.setQueryState(query)
        }
    }

    func focusSearch() {
        let page = workspace.presentation.page
        if page == .workshop { steam.focusSearch(); return }
        if page == .pixabay { pixabay.focusSearch(); return }
        if page == .wallhaven || page == .pixiv { imageTools.focusSearch(); return }
        (items[.search] as? NSSearchToolbarItem)?.beginSearchInteraction()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard permitsInput, notification.object as? NSSearchField === searchField else { return }
        var query = workspace.presentation.queryState; query.search = searchField.stringValue
        _ = workspace.presentation.setQueryState(query)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let action = menuActions[ObjectIdentifier(menu)] else { return }
        let source: NSMenu
        switch action {
        case .more: source = makeMoreMenu()
        case .sort: source = makeSortMenu()
        case .addToPlaylist: source = commands.makePlaylistMenu() ?? NSMenu()
        default: return
        }
        menu.removeAllItems()
        // These private factories all enter through this gate. Their handlers
        // retain the fixed page/epoch checks without repeating modal admission.
        source.requireAppActionPermission { [weak self] in self?.permitsInput == true }
        for item in source.items { source.removeItem(item); menu.addItem(item) }
    }

    private func makeMoreMenu() -> NSMenu {
        let menu = NSMenu()
        if let context = commands.contextMenu(for: commands.selection, includeFavorite: false) {
            for item in context.items { context.removeItem(item); menu.addItem(item) }
        }
        if let recent = commands.makeRecentMenu() {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for item in recent.items { recent.removeItem(item); menu.addItem(item) }
        }
        if case .playlist(let id) = workspace.presentation.page {
            let epoch = workspace.relationships.resetEpoch
            for (title, symbol, action) in [(String(localized: "Add Wallpaper…"), "plus", 0), (String(localized: "Edit Playlist…"), "pencil", 1), (String(localized: "Duplicate Playlist"), "doc.on.doc", 2), (String(localized: "Delete Playlist…"), "trash", 3)] {
                menu.addItem(ActionMenuItem(title: title, symbol: symbol) { [weak commands] in
                    guard let commands, commands.canOrganize, commands.workspace.relationships.resetEpoch == epoch else { return }
                    switch action { case 0: commands.onAddWallpapers?(id); case 1: commands.playlists?.handle(.rename(id))
                    case 2: commands.playlists?.handle(.duplicate(id)); default: commands.playlists?.handle(.delete(id)) }
                })
            }
        }
        return menu
    }

    private func sortOptions(page: WallpaperLibraryPage, query: WallpaperLibraryQueryState) -> [(WallpaperLibrarySort, String)] {
        var sorts: [(WallpaperLibrarySort, String)]
        switch page {
        case .playlist: sorts = [(.createdAt, String(localized: "Date Created")), (.name, String(localized: "File Name")), (.fileSize, String(localized: "File Size")), (.lastUsed, String(localized: "Recently Used")), (.addedAt, String(localized: "Date Added"))]
        case .favorites: sorts = [(.favoritedAt, String(localized: "Date Favorited")), (.name, String(localized: "File Name")), (.lastUsed, String(localized: "Recently Used")), (.fileSize, String(localized: "File Size"))]
        case .downloads: sorts = [(.createdAt, String(localized: "Date Created")), (.name, String(localized: "File Name")), (.fileSize, String(localized: "File Size")), (.lastUsed, String(localized: "Recently Used"))]
        default: sorts = [(.sourceOrder, String(localized: "Default Order")), (.name, String(localized: "File Name")), (.fileSize, String(localized: "File Size")), (.createdAt, String(localized: "Date Created")), (.lastUsed, String(localized: "Recently Used"))]
        }
        return sorts
    }

    private func refreshQueryDescriptions() {
        let page = workspace.presentation.page, query = workspace.presentation.queryState
        let description = String(localized: "Filter:") + filterSummary
        items[.filter]?.toolTip = description
        items[.filter]?.image = NSImage(systemSymbolName: WallpaperLibraryControlStyle.filterSymbol,
            accessibilityDescription: description)
        if let button = items[.filter]?.view as? NSButton {
            button.toolTip = description; button.setAccessibilityLabel(description)
        }
        let (sort, ascending) = WallpaperLibraryQuery.resolvedSort(page: page, state: query)
        let name = sortOptions(page: page, query: query).first { $0.0 == sort }?.1 ?? String(localized: "Default Order")
        items[.sort]?.toolTip = String(localized: "Sort: \(name)") + (sort == .sourceOrder ? "" : (ascending ? String(localized: ", ascending") : String(localized: ", descending")))
    }

    private var filterSummary: String {
        let query = workspace.presentation.queryState
        guard query.hasFacets else { return String(localized: "All Content") }
        return (WallpaperProvider.allCases.filter(query.providers.contains).map(\.libraryDisplayName)
            + Self.filterKinds.filter(query.kinds.contains).map(Self.filterTitle)
            + WallpaperContentRating.allCases.filter(query.ratings.contains).map(\.displayName)
            + WallpaperContentResolution.allCases.filter(query.resolutions.contains).map(\.displayName)).joined(separator: "、")
    }

    private static let filterKinds: [WallpaperMediaKind] = [.image, .video, .web, .scene, .unknown]

    private static func filterTitle(_ kind: WallpaperMediaKind) -> String {
        switch kind {
        case .image: String(localized: "Images")
        case .video: String(localized: "Videos")
        case .web, .scene, .unknown: kind.wallpaperTypeTitle
        }
    }

    private func makeSortMenu() -> NSMenu {
        let page = workspace.presentation.page, captured = workspace.presentation.queryState
        let sorts = sortOptions(page: page, query: captured)
        let (effective, ascending) = WallpaperLibraryQuery.resolvedSort(page: page, state: captured)
        let epoch = workspace.relationships.resetEpoch
        let menu = NSMenu()
        for (sort, title) in sorts {
            let item = ActionMenuItem(title: title, symbol: "") { [weak workspace] in
                guard let workspace, workspace.presentation.page == page, workspace.relationships.resetEpoch == epoch else { return }
                var query = workspace.presentation.queryState
                if sort == effective { return }
                query.sort = sort
                if sort == .addedAt { query.ascending = false }
                else if captured.sort == nil { query.ascending = ascending }
                _ = workspace.presentation.setQueryState(query)
            }
            item.state = effective == sort ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let direction = ActionMenuItem(title: ascending ? String(localized: "Switch to Descending") : String(localized: "Switch to Ascending"), symbol: "arrow.up.arrow.down") { [weak workspace] in
            guard let workspace, workspace.presentation.page == page, workspace.relationships.resetEpoch == epoch else { return }
            var query = workspace.presentation.queryState; query.sort = effective; query.ascending = !ascending
            _ = workspace.presentation.setQueryState(query)
        }
        direction.isEnabled = effective != .sourceOrder
        menu.addItem(direction)
        menu.autoenablesItems = false
        return menu
    }

    private func editFilter(page: WallpaperLibraryPage, epoch: UUID, _ mutate: (inout WallpaperLibraryQueryState) -> Void) {
        guard permitsInput, workspace.presentation.page == page, workspace.relationships.resetEpoch == epoch else { return }
        var query = workspace.presentation.queryState
        mutate(&query)
        if workspace.presentation.setQueryState(query) { onFilterEdited?() }
    }

    private func filterSections(page: WallpaperLibraryPage, epoch: UUID) -> [WallpaperFilterPanelController.Section] {
        let workspace = workspace
        func options<Value: Hashable>(_ values: [Value], key: WritableKeyPath<WallpaperLibraryQueryState, Set<Value>>,
                                      all: String, title: (Value) -> String) -> [WallpaperFilterPanelController.Option] {
            func option(_ title: String, value: Value?) -> WallpaperFilterPanelController.Option {
                .init(title: title, isSelected: { [weak workspace] in
                    guard let current = workspace?.presentation.queryState[keyPath: key] else { return false }
                    return value.map(current.contains) ?? current.isEmpty
                }, toggle: { [weak self] in
                    self?.editFilter(page: page, epoch: epoch) { query in
                        if let value { query[keyPath: key].formSymmetricDifference([value]) }
                        else { query[keyPath: key].removeAll() }
                    }
                })
            }
            return [option(all, value: nil)] + values.map { option(title($0), value: $0) }
        }
        let providers: [WallpaperProvider] = page == .downloads ? [.steamWorkshop, .wallhaven, .pixiv, .pixabay] : WallpaperProvider.allCases
        let counts = workspace.presentation.mediaKindCounts
        let sources = options(providers, key: \.providers, all: String(localized: "All Sources"), title: \.libraryDisplayName)
        let kinds = options(Self.filterKinds, key: \.kinds, all: String(localized: "All Types (\(counts.values.reduce(0, +)))")) {
            "\(Self.filterTitle($0))（\(counts[$0, default: 0])）"
        }
        let ratings = options(WallpaperContentRating.allCases, key: \.ratings, all: String(localized: "All Ages"), title: \.displayName)
        let resolutions = options(WallpaperContentResolution.allCases, key: \.resolutions,
            all: String(localized: "All Resolutions"), title: \.displayName)
        return [
            .init(title: String(localized: "Source"), columns: 2, options: sources),
            .init(title: String(localized: "Type"), columns: 2, options: kinds),
            .init(title: String(localized: "Rating"), columns: 1, options: ratings),
            .init(title: String(localized: "Resolution"), columns: 2, options: resolutions)
        ]
    }

    private func makeFilterPanel() -> WallpaperFilterPanelController {
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        return WallpaperFilterPanelController(sections: { [weak self] in
            self?.filterSections(page: page, epoch: epoch) ?? []
        }, summary: { [weak self] in self?.filterSummary ?? String(localized: "All Content") },
            canClear: { [weak self] in self?.workspace.presentation.queryState.hasFacets == true }, clear: { [weak self] in
                self?.editFilter(page: page, epoch: epoch) { $0.clearFacets() }
            })
    }
}
