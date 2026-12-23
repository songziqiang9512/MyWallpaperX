import AppKit
import Combine
private final class SteamWorkshopBrowserFlowLayout: NSCollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    override func invalidationContext(forBoundsChange newBounds: NSRect) -> NSCollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if newBounds.width != collectionView?.bounds.width,
           let flowContext = context as? NSCollectionViewFlowLayoutInvalidationContext {
            // Width changes must discard cached delegate footer widths before
            // AppKit lays out the narrowed collection, not on the next run loop.
            flowContext.invalidateFlowLayoutDelegateMetrics = true
        }
        return context
    }
}

final class AppKitSteamWorkshopBrowserContainerView: NSView, ModuleFocusable, NSCollectionViewDelegateFlowLayout, ListThumbnailTintProviding {
    let listThumbnailTintSource = ListThumbnailTintSource()
    private func publishListThumbnailTint() {
        let first = orderedIDs.first.flatMap { itemsByID[$0] }
        SteamWorkshopListThumbnailTint.publish(to: listThumbnailTintSource,
            item: first, record: first.flatMap { service.latestDownloadRecord(for: $0.id) }, refreshToken: service.previewReloadToken)
    }

    private enum Section {
        case main
        case status
    }

    private let service: SteamWorkshopService
    private let selection: WallpaperLibrarySelectionBinding
    var onOpen: (SteamWorkshopBrowserItem) -> Void
    var onDownload: (SteamWorkshopBrowserItem) -> Void
    var onSetAsWallpaper: (SteamWorkshopDownloadRecord) -> Void
    var onCancelDownload: (SteamWorkshopBrowserItem) -> Void
    var opensDetailsOnSingleClick: () -> Bool = { false }
    let cardTransitions = GridCardTransitionController()
    var allowsHitTesting = true
    // A nil ticket in a present route means its native begin/retirement is
    // still on the stack. An unrelated snapshot completion cannot settle it.
    private var routeTransition: (id: UUID, ticket: GridCardTransitionController.Ticket?)?
    private var cardTransitionTicket: GridCardTransitionController.Ticket? { routeTransition?.ticket }
    var onContentCommitted: (() -> Void)?
    var makeOrganization: ((SteamWorkshopBrowserItem) -> AppKitSteamWorkshopBrowserItem.OrganizationPresentation?)? {
        didSet { refreshLibraryActions() }
    }
    var makeOrganizationMenu: ((SteamWorkshopBrowserItem) -> NSMenu?)?
    var makeSelectionMenu: (() -> NSMenu?)?
    var preferredColumns = 5 {
        didSet { if preferredColumns != oldValue { scheduleLayoutItemSizeUpdate() } }
    }
    var clipWidth: CGFloat { scrollView.contentView.bounds.width }
    func scrollToTop() {
        service.consumePendingBrowserScrollRestoreOffset()
        scrollView.scrollGridToTop { [weak self] in self?.updateBrowserScrollMetrics() }
    }
    var onClipWidthChange: ((CGFloat) -> Void)?
    private var lastReportedClipWidth: CGFloat?

    /// Relationships/playback are supplied by App. Source metadata and the
    /// original thumbnail demand remain unchanged by this presentation refresh.
    func refreshLibraryActions() {
        for path in collectionView.indexPathsForVisibleItems() {
            guard let cell = collectionView.item(at: path) as? AppKitSteamWorkshopBrowserItem,
                  let id = dataSource.itemIdentifier(for: path) else { continue }
            configureCell(cell, for: id)
        }
    }
    private var cancellables = Set<AnyCancellable>()
    private var itemsByID = SteamWorkshopGridItems()
    private var orderedIDs: [String] { itemsByID.orderedIDs }
    private var keyboardFocusedID: String? { selection.current().focusedReference?.sourceID }
    var selectedItem: SteamWorkshopBrowserItem? {
        selection.current().isSelecting ? nil : keyboardFocusedID.flatMap { itemsByID[$0] }
    }
    var orderedSelection: [WallpaperReference] { collectionView.selectedReferences(in: orderedIDs.lazy.map(Self.reference)) }
    var selectedPrimaryAction: (title: String, action: () -> Void)? {
        selectedItem.flatMap { primaryAction(for: $0.id) }
    }
    private var currentColumnCount = 1
    private var footerState: SteamWorkshopBrowserFooterSupport.State = .hidden
    private var applyingSnapshotCount = 0
    private var isApplyingSnapshot: Bool { applyingSnapshotCount > 0 }
    private var isItemsApplyScheduled = false
    private var moduleActivationObserver: NSObjectProtocol?
    private let previewPrefetch = SteamWorkshopPreviewPrefetchController()
    private var previewPrefetchWorkItem: DispatchWorkItem?
    private var lastPrefetchOffsetY: CGFloat?
    private var thumbnailWindowVisibilityObservation: NSKeyValueObservation?
    private var thumbnailDemandIsVisible: Bool {
        window?.isVisible == true && window?.isMiniaturized == false && !isHiddenOrHasHiddenAncestor && !NSApp.isHidden
    }
    private var pendingLayoutItemSizeUpdate = false
    private var pendingItems: [SteamWorkshopBrowserItem]?

    private let scrollView: WallpaperGridScrollView = {
        let scrollView = WallpaperGridScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()
    private lazy var collectionView: SteamWorkshopKeyboardCollectionView = {
        let collectionView = SteamWorkshopKeyboardCollectionView(selection: selection)
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.keyboardDelegate = self
        collectionView.referenceAt = { [weak self] path in
            guard let self, let id = dataSource.itemIdentifier(for: path), itemsByID[id] != nil else { return nil }
            return Self.reference(id)
        }
        collectionView.onSelectionChanged = { [weak self] in self?.refreshSelection() }
        collectionView.accessibleItemsProvider = { [weak self] in
            guard let self else { return [] }
            return self.collectionView.indexPathsForVisibleItems().sorted().compactMap {
                self.collectionView.item(at: $0)?.view
            }
        }
        collectionView.contextMenuProvider = { [weak self] path in
            guard let self, let path, let id = self.dataSource.itemIdentifier(for: path),
                  let item = self.itemsByID[id] else { return nil }
            if self.selection.current().isSelecting { return self.makeSelectionMenu?() }
            guard self.openItem(withID: id, opensDetails: false) else { return nil }
            return self.itemMenu(for: item)
        }
        collectionView.primaryClickHandler = { [weak self] reference, clickCount, modifiers in
            guard let self else { return false }
            return self.openItem(withID: reference.sourceID, opensDetails: clickCount != 1 || self.opensDetailsOnSingleClick(),
                extending: modifiers.intersection([.shift, .command, .control, .option]) == .shift)
        }
        return collectionView
    }()
    private func itemMenu(for item: SteamWorkshopBrowserItem) -> NSMenu {
        if selection.current().isSelecting { return makeSelectionMenu?() ?? NSMenu() }
        let menu = SteamWorkshopItemMenu.make(item: item, service: service, navigationVersion: service.navigationVersion)
        if let organization = makeOrganizationMenu?(item), !organization.items.isEmpty {
            menu.addItem(.separator())
            for entry in organization.items {
                organization.removeItem(entry)
                menu.addItem(entry)
            }
        }
        let receipt = selection.current().sessionID
        menu.requireAppActionPermission { [weak self] in self?.selection.current().sessionID == receipt }
        return menu
    }
    private lazy var flowLayout: NSCollectionViewFlowLayout = {
        let layout = SteamWorkshopBrowserFlowLayout()
        layout.minimumInteritemSpacing = WallpaperLibraryGridMetrics.horizontalSpacing
        layout.minimumLineSpacing = WallpaperLibraryGridMetrics.verticalSpacing
        layout.sectionInset = SteamWorkshopGridLayoutSupport.sectionInset
        return layout
    }()
    private lazy var dataSource: NSCollectionViewDiffableDataSource<Section, String> = {
        let dataSource = NSCollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) { [weak self] _, indexPath, id in
            guard let self else { return nil }
            if id == SteamWorkshopBrowserFooterSupport.itemID {
                let item = AppKitSteamWorkshopBrowserFooterItem()
                self.configureFooter(item)
                return item
            }
            guard self.itemsByID[id] != nil else { return nil }
            guard let cell = self.collectionView.makeItem(
                withIdentifier: AppKitSteamWorkshopBrowserItem.reuseIdentifier, for: indexPath) as? AppKitSteamWorkshopBrowserItem else { return nil }
            self.configureCell(cell, for: id)
            return cell
        }
        return dataSource
    }()

    init(
        service: SteamWorkshopService,
        selection: WallpaperLibrarySelectionBinding,
        onOpen: @escaping (SteamWorkshopBrowserItem) -> Void,
        onDownload: @escaping (SteamWorkshopBrowserItem) -> Void,
        onSetAsWallpaper: @escaping (SteamWorkshopDownloadRecord) -> Void,
        onCancelDownload: @escaping (SteamWorkshopBrowserItem) -> Void
    ) {
        self.service = service
        self.selection = selection
        self.onOpen = onOpen
        self.onDownload = onDownload
        self.onSetAsWallpaper = onSetAsWallpaper
        self.onCancelDownload = onCancelDownload
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        previewPrefetchWorkItem?.cancel()
        if let moduleActivationObserver {
            NotificationCenter.default.removeObserver(moduleActivationObserver)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { allowsHitTesting ? super.hitTest(point) : nil }
    func requestFocus() {
        ensureKeyboardFocus()
        window?.makeFirstResponder(collectionView)
    }

    override func layout() {
        super.layout()
        scheduleLayoutItemSizeUpdate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { reportClipWidth(0) }
        thumbnailWindowVisibilityObservation = nil
        if let window {
            thumbnailWindowVisibilityObservation = window.observe(\.isVisible, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self, self.window === window else { return }
                    self.syncVisiblePreviewAnimationStates(isVisible: self.thumbnailDemandIsVisible)
                    self.prioritizeVisibleItemsForHydration()
                }
            }
        }
        if window != nil { needsLayout = true }
        syncVisiblePreviewAnimationStates(isVisible: thumbnailDemandIsVisible)
        prioritizeVisibleItemsForHydration()
    }

    override func viewDidHide() {
        super.viewDidHide(); cancelPreviewPrefetch(); syncVisiblePreviewAnimationStates(isVisible: false)
    }
    override func viewDidUnhide() {
        super.viewDidUnhide(); syncVisiblePreviewAnimationStates(isVisible: thumbnailDemandIsVisible); prioritizeVisibleItemsForHydration()
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        collectionView.collectionViewLayout = flowLayout
        collectionView.register(AppKitSteamWorkshopBrowserItem.self, forItemWithIdentifier: AppKitSteamWorkshopBrowserItem.reuseIdentifier)
        collectionView.dataSource = dataSource
        collectionView.delegate = self
        scrollView.documentView = collectionView
        scrollView.onScrollSettled = { [weak self] in self?.checkLoadMore(userInitiated: true) }
        scrollView.contentView.postsBoundsChangedNotifications = true

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        scrollView.permitsPullCountInput = { [weak self] in
            WallpaperLibrarySheetPresentation.permitsInput(in: self?.window)
        }
        scrollView.onRefresh = { [weak self] in self?.service.refresh() }

        service.$displayedBrowserItems
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyItems($0) }
            .store(in: &cancellables)

        service.$activeDownloadItemIDs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadVisibleItems()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(service.downloadJobStore.$jobs, service.steamAuth.$steamId)
            .map { jobs, account in
                Set(jobs.lazy.filter { $0.state == .queued && $0.accountSteamId == account }.map(\.workshopItemId))
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] queuedIDs in
                guard let self, !self.isApplyingSnapshot else { return }
                for visible in self.collectionView.visibleItems() {
                    guard let cell = visible as? AppKitSteamWorkshopBrowserItem,
                          let path = self.collectionView.indexPath(for: cell),
                          let id = self.dataSource.itemIdentifier(for: path) else { continue }
                    cell.setQueuedForDownload(queuedIDs.contains(id))
                }
            }
            .store(in: &cancellables)

        service.$downloads
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadVisibleItems()
                self?.publishListThumbnailTint()
                self?.prioritizeVisibleItemsForHydration()
            }
            .store(in: &cancellables)

        service.$launchPendingRecordID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadVisibleItems()
            }
            .store(in: &cancellables)

        service.$previewReloadToken
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.previewPrefetch.cancelAll()
                self?.forceReloadVisiblePreviews()
                self?.publishListThumbnailTint()
                self?.prioritizeVisibleItemsForHydration()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            service.$isLoadingMoreBrowserItems,
            service.$hasMoreBrowserItems,
            service.$browserLoadMoreFailureMessage
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in
            self?.refreshFooterState()
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self else { return }
            self.updateBrowserScrollMetrics()
            self.prioritizeVisibleItemsForHydration()
            self.checkLoadMore()
        }
        .store(in: &cancellables)

        service.$pendingBrowserScrollRestoreOffset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restorePendingScrollOffsetIfReady() }
            .store(in: &cancellables)

        // Only the original feed's real terminal fact ends the native pull,
        // including synchronous failure or login guidance.
        service.$isRefreshingBrowserFeed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRefreshing in
                self?.scrollView.applyRefreshLoading(isRefreshing)
            }
            .store(in: &cancellables)

        moduleActivationObserver = NotificationCenter.default.addObserver(
            forName: .moduleDidBecomeActive,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let module = notification.userInfo?["module"] as? String,
                  module == ModuleIdentifier.steamWorkshop.rawValue else { return }
            self?.requestFocus()
        }

        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] notification in
                    guard let self, let window = notification.object as? NSWindow, self.window === window else { return }
                    self.syncVisiblePreviewAnimationStates(isVisible: self.thumbnailDemandIsVisible)
                    self.prioritizeVisibleItemsForHydration()
                }.store(in: &cancellables)
        }
        applyItems(service.displayedBrowserItems)
    }

    private func applyItems(_ items: [SteamWorkshopBrowserItem]) {
        let current = service.displayedBrowserItems
        guard SteamWorkshopGridItems.hasSameOrderedIDs(items, as: current) else { return }
        // Accepted publications queue the current rows, never stale metadata.
        // Warm Back can still hand them straight to the native layout gates.
        let ready = (cardTransitionTicket != nil || service.pendingBrowserScrollRestoreOffset != nil)
            && !current.isEmpty && service.browserState == .loaded
        pendingItems = current
        guard !isItemsApplyScheduled else { return }
        if ready { applyPendingItemsIfReady(); return }
        isItemsApplyScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isItemsApplyScheduled = false
            self.applyPendingItemsIfReady()
        }
    }
    private func applyPendingItemsIfReady() {
        guard !isItemsApplyScheduled, !isApplyingSnapshot,
              updateLayoutItemSize(),
              let items = pendingItems else { return }
        pendingItems = nil
        if SteamWorkshopGridItems.sharesRows(items, service.displayedBrowserItems) { commitItems(items) }
    }

    private func commitItems(_ items: [SteamWorkshopBrowserItem]) {
        let applyTicket = cardTransitionTicket
        let previousItemsByID = itemsByID
        let previousOrderedIDs = orderedIDs
        let previousFocusIndex = keyboardFocusedID.flatMap { previousItemsByID.indexByID[$0] }
        itemsByID = SteamWorkshopGridItems(items, replacing: previousItemsByID)
        publishListThumbnailTint()
        let fallback = previousFocusIndex.flatMap { orderedIDs.isEmpty ? nil : Self.reference(orderedIDs[min($0, orderedIDs.count - 1)]) }
        collectionView.reconcileSelection(contains: { itemsByID.indexByID[$0.sourceID] != nil }, fallbackFocus: fallback)
        footerState = SteamWorkshopBrowserFooterSupport.resolvedState(
            failureMessage: service.browserLoadMoreFailureMessage,
            isLoadingMore: service.isLoadingMoreBrowserItems,
            hasMore: service.hasMoreBrowserItems,
            itemIDs: orderedIDs
        )
        let footerWasVisible = dataSource.indexPath(for: SteamWorkshopBrowserFooterSupport.itemID) != nil
        let structureUnchanged = previousOrderedIDs == orderedIDs && footerWasVisible == (footerState != .hidden)
        if structureUnchanged {
            reloadVisibleMetadata(from: previousItemsByID)
            if footerState != .hidden { configureVisibleFooterIfNeeded() }
            updateBrowserScrollMetrics()
            prioritizeVisibleItemsForHydration()
            checkLoadMore()
            ensureKeyboardFocus()
            restorePendingScrollOffsetIfReady()
            finishContentCommit(applyTicket)
            return
        }

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        snapshot.appendSections([.main])
        snapshot.appendItems(orderedIDs, toSection: .main)
        if footerState != .hidden {
            snapshot.appendSections([.status])
            snapshot.appendItems([SteamWorkshopBrowserFooterSupport.itemID], toSection: .status)
        }
        applyingSnapshotCount += 1
        let isPaginationAppend = applyTicket == nil && !previousOrderedIDs.isEmpty && orderedIDs.count > previousOrderedIDs.count && orderedIDs.prefix(previousOrderedIDs.count).elementsEqual(previousOrderedIDs)
        let animate = !isPaginationAppend && !cardTransitions.isActive
            && SteamWorkshopGridLayoutSupport.shouldAnimateChange(
                from: previousItemsByID, to: itemsByID, visibleCount: collectionView.indexPathsForVisibleItems().count,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let oldDocumentHeight = scrollView.documentView?.bounds.height ?? collectionView.bounds.height
        let oldViewportHeight = scrollView.contentView.bounds.height
        let oldOriginY = scrollView.contentView.bounds.origin.y
        dataSource.apply(snapshot, animatingDifferences: animate) { [weak self] in
            guard let self else { return }
            self.applyingSnapshotCount = max(0, applyingSnapshotCount - 1)
            self.updateLayoutItemSize()
            self.reloadVisibleItems()
            self.refreshFooterState(forceReload: true)
            self.updateBrowserScrollMetrics()
            self.prioritizeVisibleItemsForHydration()
            self.checkLoadMore()
            self.ensureKeyboardFocus()
            if isPaginationAppend { scrollView.clampOverscrollToOldBottom(oldDocumentHeight: oldDocumentHeight, oldViewportHeight: oldViewportHeight, oldOriginY: oldOriginY) }
            self.restorePendingScrollOffsetIfReady()
            self.finishContentCommit(applyTicket)
            self.applyPendingItemsIfReady()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.collectionView.collectionViewLayout?.invalidateLayout(); self.collectionView.layoutSubtreeIfNeeded()
                self.updateBrowserScrollMetrics(); self.checkLoadMore()
            }
        }
    }

    private func finishContentCommit(_ ticket: GridCardTransitionController.Ticket?) {
        guard let route = routeTransition else {
            if ticket == nil { onContentCommitted?() }
            return
        }
        guard let ticket, route.ticket == ticket,
              !orderedIDs.isEmpty || service.browserState == .loaded else { return }
        // Native visibility/display and teardown can enter a newer route.
        routeTransition?.ticket = nil
        if orderedIDs.isEmpty { cardTransitions.cancel(ticket) }
        else { cardTransitions.commit(ticket, visibleItems: collectionView.visibleItems()) }
        guard routeTransition?.id == route.id else { return }
        routeTransition = nil
        onContentCommitted?()
    }

    @discardableResult
    func beginRouteTransition(overlayHost: NSView, animated: Bool = true) -> Bool {
        pendingItems = nil
        let route = UUID()
        routeTransition = (route, nil)
        let ticket = cardTransitions.begin(.routeChange, collection: collectionView,
            overlayHost: overlayHost, policy: .online(animated: animated))
        guard routeTransition?.id == route else { return false }
        routeTransition?.ticket = ticket
        cardTransitions.prepareVisible(in: collectionView, for: ticket)
        return routeTransition?.id == route
    }

    func cancelRouteTransition() {
        guard routeTransition != nil else { return }
        routeTransition = nil
        cardTransitions.cancelAll()
    }
    func clearForRouteTransition() {
        pendingItems = nil; itemsByID = SteamWorkshopGridItems()
        var empty = NSDiffableDataSourceSnapshot<Section, String>(); empty.appendSections([.main])
        applyingSnapshotCount += 1
        dataSource.apply(empty, animatingDifferences: false) { [weak self] in
            self?.applyingSnapshotCount = max(0, (self?.applyingSnapshotCount ?? 0) - 1)
            self?.applyPendingItemsIfReady()
        }
    }
    private func reloadVisibleMetadata(from previous: SteamWorkshopGridItems) {
        guard !previous.sharesRowStorage(with: itemsByID) else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  let index = itemsByID.indexByID[id], let oldIndex = previous.indexByID[id],
                  previous.rows[oldIndex] != itemsByID.rows[index],
                  let cell = collectionView.item(at: indexPath) as? AppKitSteamWorkshopBrowserItem else { continue }
            configureCell(cell, for: id)
        }
    }

    private func reloadVisibleItems() {
        guard !isApplyingSnapshot else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath) else { continue }
            if id == SteamWorkshopBrowserFooterSupport.itemID {
                guard let footerItem = collectionView.item(at: indexPath) as? AppKitSteamWorkshopBrowserFooterItem else { continue }
                configureFooter(footerItem)
                continue
            }
            guard let cell = collectionView.item(at: indexPath) as? AppKitSteamWorkshopBrowserItem else { continue }
            configureCell(cell, for: id)
        }
    }
    private func forceReloadVisiblePreviews() {
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath), id != SteamWorkshopBrowserFooterSupport.itemID else { continue }
            guard let cell = collectionView.item(at: indexPath) as? AppKitSteamWorkshopBrowserItem else { continue }
            guard itemsByID[id] != nil else { continue }
            cell.forceReloadPreview()
        }
    }
    private func syncVisiblePreviewAnimationStates(isVisible: Bool) {
        for visibleItem in collectionView.visibleItems() {
            guard let item = visibleItem as? AppKitSteamWorkshopBrowserItem else { continue }
            item.setPreviewVisible(isVisible && thumbnailDemandIsVisible)
        }
    }

    private func configureCell(_ cell: AppKitSteamWorkshopBrowserItem, for id: String) {
        guard let item = itemsByID[id] else { return }
        let organization = makeOrganization?(item)
        let jobState = service.currentAccountDownloadJob(for: id)?.state
        let record = service.gridDownloadRecord(for: id)
        let state = selection.current()
        cell.configure(
            displayContext: .browser,
            isPlaying: organization?.isPlaying ?? false,
            item: item,
            downloadRecord: record,
            downloadProgressStore: service.downloadProgressStore,
            isDownloading: jobState == .running,
            isQueued: jobState == .queued,
            isDownloaded: record?.status == .ready,
            isMultiSelectMode: state.isSelecting,
            isKeyboardFocused: isHighlighted(id, in: state),
            organization: organization,
            makeMenu: { [weak self] in
                guard let self, let current = self.itemsByID[id] else { return nil }
                return self.itemMenu(for: current)
            },
            onOpen: { [weak self] in _ = self?.openItem(withID: id) },
            onDownload: { [weak self] in
                guard let self, let current = self.itemsByID[id] else { return }
                self.onDownload(current)
            },
            onSetAsWallpaper: { [weak self] in _ = self?.performPrimaryAction(for: id) },
            onCancelDownload: { [weak self] in self?.onCancelDownload(item) }
        )
    }

    @discardableResult
    private func openItem(withID id: String, opensDetails: Bool = true, extending: Bool = false,
                          togglesDetails: Bool = true) -> Bool {
        guard let index = itemIndex(for: id) else { return false }
        let item = itemsByID.rows[index]
        guard WallpaperLibrarySheetPresentation.permitsInput(in: window) else { return false }
        let selecting = selection.current().isSelecting
        let action: SteamWorkshopKeyboardCollectionView.SelectionAction = extending ? .extend : selecting ? .toggle : .single
        guard collectionView.select(at: index, in: orderedIDs.lazy.map(Self.reference), action: action) else { return false }
        window?.makeFirstResponder(collectionView)
        if opensDetails, !extending, !selecting {
            if togglesDetails { onOpen(item) }
            else { service.presentItemDetail(item) }
        }
        return true
    }

    private func checkLoadMore(userInitiated: Bool = false) {
        guard thumbnailDemandIsVisible, !isApplyingSnapshot, !isItemsApplyScheduled, pendingItems == nil,
              service.pendingBrowserScrollRestoreOffset == nil,
              service.hasMoreBrowserItems, !service.isLoadingMoreBrowserItems else { return }
        // Author search covers loaded pages only; even a single match must not
        // shrink the grid into repeatedly preloading the rest of the catalog.
        guard userInitiated || service.allowsAutomaticBrowserContinuation else { return }
        guard let documentView = scrollView.documentView else { return }
        let contentHeight = documentView.frame.height
        let viewport = scrollView.gridViewportRect
        guard contentHeight > 0, !viewport.isEmpty else { return }
        let preloadDistance = flowLayout.itemSize.height + flowLayout.minimumLineSpacing
        if contentHeight - viewport.maxY < preloadDistance {
            if userInitiated { service.retryLoadingMoreBrowserItems() }
            else { service.loadMoreBrowserItemsIfNeeded() }
        }
    }

    private func handleEscapeKey() -> Bool {
        if selection.current().isSelecting { resetSelection(); return true }
        guard service.selectedBrowserItem != nil else { return false }
        InspectorHostActions.postClose()
        return true
    }

    private func ensureKeyboardFocus() {
        guard !orderedIDs.isEmpty, keyboardFocusedID == nil, !selection.current().isSelecting else { return }
        focusItem(at: 0, action: .focus)
    }

    private func focusItem(at index: Int, action: SteamWorkshopKeyboardCollectionView.SelectionAction) {
        guard index >= 0, index < orderedIDs.count else { return }
        if collectionView.select(at: index, in: orderedIDs.lazy.map(Self.reference), action: action) {
            scrollToItem(orderedIDs[index])
        }
    }

    private func handleArrowKey(_ keyCode: UInt16, extending: Bool) -> Bool {
        let currentIndex = keyboardFocusedID.flatMap { itemIndex(for: $0) }
        guard let destination = SteamWorkshopGridKeyboardNavigation.destinationIndex(
            keyCode: keyCode,
            currentIndex: currentIndex,
            itemCount: orderedIDs.count,
            columnCount: currentColumnCount
        ) else { return false }
        focusItem(at: destination, action: extending ? .extend : .focus)
        return true
    }

    private func primaryAction(for id: String) -> (title: String, action: () -> Void)? {
        guard let item = itemsByID[id] else { return nil }
        let organization = makeOrganization?(item)
        guard organization?.isSwitching != true, !service.isLaunchPending(id) else { return nil }
        if let organization, organization.isPlaying {
            guard organization.canPlay, let action = organization.onPrimary else { return nil }
            return (String(localized: "Stop Playback"), action)
        }
        guard !service.isDownloading(itemID: id), !service.isQueuedForDownload(itemID: id) else { return nil }
        let download: () -> Void = { [weak self] in self?.onDownload(item) }
        if let progress = service.downloadProgressStore.snapshot(for: id) {
            guard progress.phase == .failed, organization?.canDownload != false else { return nil }
            return (String(localized: "Retry Download"), download)
        }
        if let record = service.downloadRecord(for: id) {
            if record.requiredDependencyID != nil {
                return (String(localized: "Open Details"), { [weak self] in self?.service.presentItemDetail(item) })
            }
            if let organization {
                guard organization.canPlay, let action = organization.onPrimary else { return nil }
                return (String(localized: "Set as Wallpaper"), action)
            }
            return (String(localized: "Set as Wallpaper"), { [weak self] in self?.onSetAsWallpaper(record) })
        }
        guard organization?.canDownload != false else { return nil }
        return (String(localized: "Download Wallpaper"), download)
    }

    @discardableResult
    private func performPrimaryAction(for id: String) -> Bool {
        guard thumbnailDemandIsVisible, WallpaperLibrarySheetPresentation.permitsInput(in: window),
              let primary = primaryAction(for: id) else { return false }
        primary.action()
        return true
    }

    @discardableResult
    func performSelectedPrimaryAction() -> Bool {
        guard let item = selectedItem else { return false }
        return performPrimaryAction(for: item.id)
    }

    @discardableResult
    func inspectSelectedItem() -> Bool {
        guard thumbnailDemandIsVisible, WallpaperLibrarySheetPresentation.permitsInput(in: window),
              let item = selectedItem else { return false }
        return openItem(withID: item.id, togglesDetails: false)
    }

    private func scrollToItem(_ id: String) {
        guard let indexPath = indexPathForItemID(id),
              let attributes = flowLayout.layoutAttributesForItem(at: indexPath) else { return }
        let itemFrame = attributes.frame
        let visibleRect = scrollView.gridViewportRect
        guard !visibleRect.contains(itemFrame) else { return }
        let targetY = itemFrame.minY < visibleRect.minY
            ? max(0, itemFrame.minY - 4)
            : itemFrame.maxY - visibleRect.height + 4
        let top = scrollView.gridDocumentTopY
        let bottom = max(top, collectionView.bounds.height - scrollView.contentView.bounds.height + scrollView.contentInsets.bottom)
        let nativeY = min(bottom, max(top, targetY - scrollView.contentInsets.top))
        scrollView.contentView.setBoundsOrigin(NSPoint(x: scrollView.contentView.bounds.origin.x, y: nativeY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func resetSelection() { collectionView.clearSelection() }

    private nonisolated static func reference(_ id: String) -> WallpaperReference { .init(provider: .steamWorkshop, sourceID: id) }

    private func isHighlighted(_ id: String, in state: WallpaperLibrarySelectionState) -> Bool {
        state.isSelecting ? state.references.contains(Self.reference(id)) : state.focusedReference?.sourceID == id
    }

    private func refreshSelection() {
        let state = selection.current()
        for path in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: path),
                  let card = collectionView.item(at: path) as? AppKitSteamWorkshopBrowserItem else { continue }
            card.updateBrowseSelection(highlighted: isHighlighted(id, in: state), selecting: state.isSelecting)
        }
    }

    private func itemIndex(for id: String) -> Int? {
        orderedIDs.count <= 32 ? orderedIDs.firstIndex(of: id) : itemsByID.indexByID[id] // Avoid hashing short lists.
    }

    private func indexPathForItemID(_ id: String) -> IndexPath? {
        guard let index = itemIndex(for: id) else { return nil }
        return IndexPath(item: index, section: 0)
    }
    private func cancelPreviewPrefetch() {
        previewPrefetchWorkItem?.cancel()
        previewPrefetchWorkItem = nil
        lastPrefetchOffsetY = nil
        previewPrefetch.cancelAll()
    }
    private func prioritizeVisibleItemsForHydration() {
        guard thumbnailDemandIsVisible else {
            cancelPreviewPrefetch(); return
        }
        guard previewPrefetchWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.previewPrefetchWorkItem = nil
            self.prefetchCurrentViewport()
        }
        previewPrefetchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
    }
    private func prefetchCurrentViewport() {
        guard thumbnailDemandIsVisible else {
            cancelPreviewPrefetch(); return
        }
        let offset = scrollView.contentView.bounds.minY
        let direction = lastPrefetchOffsetY.map { offset == $0 ? 0 : (offset > $0 ? 1 : -1) } ?? 0
        lastPrefetchOffsetY = offset
        let visible = collectionView.indexPathsForVisibleItems().filter { $0.section == 0 }.map(\.item)
        let indices = GridThumbnailPrefetchDemand.indices(visibleIndices: visible, itemCount: orderedIDs.count,
            neighborLimit: min(24, currentColumnCount * 2), direction: direction)
        let rows = itemsByID.rows
        let demand = (indices + visible).filter(rows.indices.contains)
        let hasDownloads = !service.downloads.isEmpty
        let candidates = demand.map { index -> SteamWorkshopPreviewPrefetchController.Candidate in
            let item = rows[index]
            return .init(id: item.id, item: item, record: hasDownloads ? service.gridDownloadRecord(for: item.id, prefetch: true) : nil,
                         startsIfMissing: !visible.contains(index))
        }
        let pixels = min(800, GridThumbnailDecoder.pixelLimit(width: flowLayout.itemSize.width,
            scale: window?.backingScaleFactor ?? 2))
        previewPrefetch.replace(with: candidates, maxPixelSize: pixels)
    }

    @discardableResult
    private func updateLayoutItemSize() -> Bool {
        guard !isApplyingSnapshot else { return false }
        guard let layoutWidth = resolvedLayoutWidth() else { reportClipWidth(0); return false }
        let viewportWidthChanged = lastReportedClipWidth != layoutWidth
        reportClipWidth(layoutWidth)
        let metrics = WallpaperLibraryGridMetrics(clipWidth: layoutWidth, preferredColumns: preferredColumns)
        currentColumnCount = metrics.columns
        let newSize = NSSize(width: metrics.coverSide, height: metrics.coverSide)
        guard viewportWidthChanged || flowLayout.itemSize != newSize
                || flowLayout.minimumInteritemSpacing != WallpaperLibraryGridMetrics.horizontalSpacing
                || flowLayout.minimumLineSpacing != WallpaperLibraryGridMetrics.verticalSpacing else { return true }
        flowLayout.minimumInteritemSpacing = WallpaperLibraryGridMetrics.horizontalSpacing
        flowLayout.minimumLineSpacing = WallpaperLibraryGridMetrics.verticalSpacing
        flowLayout.itemSize = newSize
        flowLayout.invalidateLayout()
        prioritizeVisibleItemsForHydration()
        return true
    }

    private func reportClipWidth(_ width: CGFloat) {
        guard width.isFinite, width >= 0, lastReportedClipWidth != width else { return }
        lastReportedClipWidth = width
        onClipWidthChange?(width)
    }
    private func scheduleLayoutItemSizeUpdate() {
        guard pendingLayoutItemSizeUpdate == false else { return }
        pendingLayoutItemSizeUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingLayoutItemSizeUpdate = false
            self.updateLayoutItemSize()
            self.applyPendingItemsIfReady()
            self.restorePendingScrollOffsetIfReady()
        }
    }

    private func resolvedLayoutWidth() -> CGFloat? {
        let width = scrollView.contentView.bounds.width
        guard window != nil, width.isFinite, width > 1 else { return nil }
        return width
    }

    private func restorePendingScrollOffsetIfReady() {
        guard let offsetY = service.pendingBrowserScrollRestoreOffset else { return }
        restoreScrollOffset(offsetY)
    }

    private func restoreScrollOffset(_ offsetY: CGFloat) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.restoreScrollOffset(offsetY)
            }
            return
        }
        // Independent publishers can deliver an old offset before the current
        // feed reaches this view. Keep the source token for its actual layout.
        guard window != nil, !isItemsApplyScheduled, !isApplyingSnapshot, !pendingLayoutItemSizeUpdate, pendingItems == nil,
              let documentView = scrollView.documentView else { return }
        let viewport = scrollView.gridViewportRect
        guard viewport.width > 1, viewport.height > 0,
              SteamWorkshopGridItems.hasSameOrderedIDs(itemsByID.rows, as: service.displayedBrowserItems),
              footerState == SteamWorkshopBrowserFooterSupport.resolvedState(
                failureMessage: service.browserLoadMoreFailureMessage,
                isLoadingMore: service.isLoadingMoreBrowserItems,
                hasMore: service.hasMoreBrowserItems, itemIDs: orderedIDs) else { return }
        collectionView.layoutSubtreeIfNeeded()
        // Source snapshots persist the uncovered document viewport, not the
        // native clip origin (whose true top is negative below a toolbar).
        let top = scrollView.gridDocumentTopY
        let maxOffsetY = max(top, documentView.bounds.height - scrollView.contentView.bounds.height + scrollView.contentInsets.bottom)
        let clampedOffsetY = min(max(top, offsetY - scrollView.contentInsets.top), maxOffsetY)
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clampedOffsetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateBrowserScrollMetrics()
        service.consumePendingBrowserScrollRestoreOffset()
    }

    private func updateBrowserScrollMetrics() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.updateBrowserScrollMetrics()
            }
            return
        }
        guard window != nil, let documentView = scrollView.documentView else { return }
        let viewport = scrollView.gridViewportRect
        guard !viewport.isEmpty else { return }
        service.updateBrowserScrollMetrics(
            offsetY: max(0, viewport.minY),
            contentHeight: documentView.frame.height,
            viewportHeight: viewport.height
        )
    }

    private func refreshFooterState(forceReload: Bool = false) {
        guard !isApplyingSnapshot else {
            applyItems(service.displayedBrowserItems)
            return
        }
        let previousState = footerState
        let newState = SteamWorkshopBrowserFooterSupport.resolvedState(
            failureMessage: service.browserLoadMoreFailureMessage,
            isLoadingMore: service.isLoadingMoreBrowserItems,
            hasMore: service.hasMoreBrowserItems,
            itemIDs: orderedIDs
        )
        let stateChanged = newState != footerState
        footerState = newState
        if previousState != .hidden, newState != .hidden,
           SteamWorkshopBrowserFooterSupport.size(for: previousState, boundsWidth: collectionView.bounds.width,
                sectionInset: flowLayout.sectionInset).height != SteamWorkshopBrowserFooterSupport.size(
                    for: newState, boundsWidth: collectionView.bounds.width, sectionInset: flowLayout.sectionInset).height {
            flowLayout.invalidateLayout()
        }
        scheduleLayoutItemSizeUpdate()
        guard stateChanged || forceReload else { return }
        let visibilityChanged = previousState == .hidden || newState == .hidden
        if stateChanged && visibilityChanged {
            applyItems(service.displayedBrowserItems)
            return
        }
        configureVisibleFooterIfNeeded()
    }

    private func configureVisibleFooterIfNeeded() {
        collectionView.visibleItems().compactMap { $0 as? AppKitSteamWorkshopBrowserFooterItem }.forEach {
            configureFooter($0)
        }
    }

    private func configureFooter(_ item: AppKitSteamWorkshopBrowserFooterItem) {
        SteamWorkshopBrowserFooterSupport.configure(item, state: footerState, itemCount: orderedIDs.count)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        // A live resize can narrow the viewport during an animated snapshot.
        // Keep its old card metrics inside the new bounds until the transaction
        // completes and updateLayoutItemSize installs the final square size.
        let availableWidth = min(collectionView.bounds.width, scrollView.contentView.bounds.width)
            - flowLayout.sectionInset.left - flowLayout.sectionInset.right
        let width = max(1, min(flowLayout.itemSize.width, availableWidth))
        let cardSize = NSSize(width: width, height: width)
        guard let id = dataSource.itemIdentifier(for: indexPath) else {
            return cardSize
        }
        if id == SteamWorkshopBrowserFooterSupport.itemID {
            return SteamWorkshopBrowserFooterSupport.size(
                for: footerState,
                boundsWidth: min(collectionView.bounds.width, scrollView.contentView.bounds.width),
                sectionInset: flowLayout.sectionInset
            )
        }
        return cardSize
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        willDisplay item: NSCollectionViewItem,
        forRepresentedObjectAt indexPath: IndexPath
    ) {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        if id == SteamWorkshopBrowserFooterSupport.itemID {
            if let footerItem = item as? AppKitSteamWorkshopBrowserFooterItem {
                configureFooter(footerItem)
            }
            return
        }

        guard let item = item as? AppKitSteamWorkshopBrowserItem else { return }
        cardTransitions.prepare(item)
        let state = selection.current()
        item.updateBrowseSelection(highlighted: isHighlighted(id, in: state), selecting: state.isSelecting)
        item.setPreviewVisible(thumbnailDemandIsVisible)
        prioritizeVisibleItemsForHydration()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        didEndDisplaying item: NSCollectionViewItem,
        forRepresentedObjectAt indexPath: IndexPath
    ) {
        guard let item = item as? AppKitSteamWorkshopBrowserItem else { return }
        item.setPreviewVisible(false)
    }
}

extension AppKitSteamWorkshopBrowserContainerView: SteamWorkshopKeyboardDelegate {
    func steamWorkshopCollectionView(_ collectionView: SteamWorkshopKeyboardCollectionView, handleKey event: NSEvent) -> Bool {
        if event.keyCode == 96 && event.modifierFlags.contains(.shift),
           let id = keyboardFocusedID, let item = itemsByID[id],
           let path = indexPathForItemID(id), let frame = flowLayout.layoutAttributesForItem(at: path)?.frame {
            let menu = itemMenu(for: item)
            scrollView.beginContextMenu(at: collectionView.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil))
            defer { scrollView.endContextMenu() }
            menu.popUp(positioning: nil, at: NSPoint(x: frame.midX, y: frame.midY), in: collectionView)
            return true
        }
        let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(disallowedModifiers).isEmpty else { return false }
        switch event.keyCode {
        case 123, 124, 125, 126:
            return handleArrowKey(event.keyCode, extending: event.modifierFlags.contains(.shift))
        case 36, 76:
            guard !event.isARepeat, !selection.current().isSelecting else { return true }
            return performSelectedPrimaryAction()
        case 53:
            return handleEscapeKey()
        default:
            return false
        }
    }
}
