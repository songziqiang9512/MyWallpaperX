import AppKit

/// The local pages share selection, keyboard, layout and drag semantics. Cells
/// and thumbnail requests remain with their original provider; this controller
/// receives a value projection and never reads files or edits relationships.
@MainActor final class WallpaperLibraryGridController: NSViewController,
    NSCollectionViewDataSource, NSCollectionViewDelegate, NSGestureRecognizerDelegate {
    struct CellState {
        let isSelected: Bool
        let isSelecting: Bool
        let isFocused: Bool
        let thumbnailRequest: ThumbnailRequest
    }
    typealias CellFactory = (NSCollectionView, IndexPath, WallpaperContentItem, CellState) -> NSCollectionViewItem
    typealias Header = (view: NSView, heightForWidth: (CGFloat) -> CGFloat)
    private let makeCell: CellFactory
    var updateCell: ((NSCollectionViewItem, WallpaperContentItem, CellState) -> Void)?
    var needsCellReplacement: ((NSCollectionViewItem, WallpaperContentItem) -> Bool)?
    /// A current state grants display demand; nil revokes it.
    var setCellVisible: ((NSCollectionViewItem, CellState?) -> Void)?
    /// Value-only viewport demand. Source owners retain pixels, scheduling and
    /// file freshness; this grid owns geometry and the mounted visibility lease.
    var onViewport: (([WallpaperContentItem], [WallpaperContentItem], ThumbnailRequest) -> Void)?
    /// Returns the presentation's accepted session receipt. Its asynchronous
    /// view echo can then be distinguished from a reset or a later page visit.
    var onSelection: ((WallpaperLibrarySelectionState) -> UUID?)?
    var allowsRangeSelection = true
    var onSelectAll: (() -> Void)?
    var onInspect: ((WallpaperContentItem) -> Void)?
    var opensDetailsOnSingleClick: () -> Bool = { false }
    var onPrimaryAction: ((WallpaperContentItem) -> Void)?
    var onQuickLook: ((WallpaperContentItem) -> Void)?
    var onDelete: (([WallpaperContentItem]) -> Void)?
    var onEscape: (() -> Void)?
    var onScrollAnchor: ((WallpaperLibraryPage, WallpaperReference?, Double, Bool) -> Void)?
    var onClipWidthChange: ((CGFloat) -> Void)?
    var onScrollSettled: (() -> Void)?
    var onImportFiles: (([URL]) -> Bool)?
    var menuProvider: (([WallpaperContentItem]) -> NSMenu?)?
    static let referencesType = NSPasteboard.PasteboardType("com.songziqiang.MyWallpaperX.wallpaper-references")
    private static let playlistSessionType = NSPasteboard.PasteboardType("com.songziqiang.MyWallpaperX.wallpaper-drag-session")

    let collection = WallpaperLibraryCollectionView()
    let scrollView = WallpaperGridScrollView()
    private let layout = NSCollectionViewFlowLayout()
    var headerContent: Header?
    private var headerHeight: CGFloat = 0
    private let footerLabel = NSTextField(labelWithString: "")
    private static let footerID = NSUserInterfaceItemIdentifier("WallpaperLibraryPageFooter")
    private static let headerID = NSUserInterfaceItemIdentifier("WallpaperLibraryPageHeader")
    private(set) var items: [WallpaperContentItem] = []
    // Lazily index the installed order; metadata-only changes keep positions.
    private var itemPositions: [WallpaperReference: Int]?
    private var positions: [WallpaperReference: Int] {
        if let itemPositions { return itemPositions }
        let next = Self.positions(in: items); itemPositions = next; return next
    }
    private func firstPosition(_ reference: WallpaperReference) -> Int? { positions[reference] }
    private(set) var selection = WallpaperLibrarySelectionState()
    private var rangeAnchor: WallpaperReference?
    private var preferredColumns = 5
    private var lastClipWidth: CGFloat = 0
    private var acceptsScrollReceipts = true
    private var pendingScroll: (reference: WallpaperReference?, offset: Double?, atTop: Bool?)?
    private var pendingCenter: (reference: WallpaperReference, page: WallpaperLibraryPage, session: UUID)?
    private var permitsDragging = false
    private var applying = false
    private(set) var isAnimatingChanges = false
    private var queuedUpdate: (page: WallpaperLibraryPage, sessionID: UUID, animatesStructure: Bool, apply: () -> Void)?
    private var inputLeaseIsCurrent: Bool {
        queuedUpdate.map { $0.page == page && $0.sessionID == selection.sessionID } ?? true
    }
    private var boxSelection: BoxSelectionState<WallpaperReference>?
    private var gestureSessionID: UUID?
    private var mouseDownSelectionReceipt: (reference: WallpaperReference, page: WallpaperLibraryPage, sessionID: UUID)?
    private var pendingRangeClick = false
    private var selectionOrigin: NSPoint?
    private var scrollObserver: NSObjectProtocol?
    private var viewportWork: DispatchWorkItem?
    private var lastViewportOffsetY: CGFloat?
    private weak var viewportWindow: NSWindow?
    private var viewportWindowVisibility: NSKeyValueObservation?
    private var viewportWindowObservers: [NSObjectProtocol] = []
    private var isPageDisplayed = true
    private var hasViewportDemand = false
    private(set) var page: WallpaperLibraryPage?
    private(set) var appliedUpdateGeneration: UInt64 = 0
    var pageTransitionUpdate: (ticket: GridCardTransitionController.Ticket, schedule: () -> Void, deadline: DispatchWorkItem)?
    var isPageTransitioning = false
    let cardTransitionController = GridCardTransitionController()
    var onCardWillDisplay: ((NSCollectionViewItem) -> Void)?
    var onPageTransitionFinished: (() -> Void)?
    private lazy var coverClick = NSClickGestureRecognizer(target: self, action: #selector(clickCover(_:)))
    private lazy var selectionPan = NSPanGestureRecognizer(target: self, action: #selector(panSelection(_:)))

    init(makeCell: @escaping CellFactory) {
        self.makeCell = makeCell
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = WallpaperLibraryGridRootView()
        root.onVisibilityChanged = { [weak self] in self?.synchronizeViewportVisibility() }
        view = root
        collection.collectionViewLayout = layout
        collection.backgroundColors = [.clear]
        collection.isSelectable = true
        collection.allowsEmptySelection = true
        collection.dataSource = self
        collection.delegate = self
        collection.register(WallpaperLibraryGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: Self.headerID)
        collection.register(WallpaperLibraryGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionFooter,
            withIdentifier: Self.footerID)
        footerLabel.font = .systemFont(ofSize: 12)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.alignment = .center
        footerLabel.lineBreakMode = .byTruncatingTail
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask(.copy, forLocal: true)
        collection.setDraggingSourceOperationMask([], forLocal: false)
        coverClick.numberOfClicksRequired = 1
        coverClick.delaysPrimaryMouseButtonEvents = false
        coverClick.delegate = self
        selectionPan.delegate = self
        selectionPan.delaysPrimaryMouseButtonEvents = false
        collection.addGestureRecognizer(coverClick)
        collection.addGestureRecognizer(selectionPan)
        collection.onBoxSelection = { [weak self] path, rect, finished in self?.boxSelect(path, rect: rect, finished: finished) }
        collection.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        collection.onSelectAll = { [weak self] in
            guard let self, self.inputLeaseIsCurrent else { return }
            if let action = self.onSelectAll { action() }
            else { self.selectAllInSelectionMode() }
        }
        collection.permitsSelectAll = { [weak self] in
            guard let self else { return false }
            return self.inputLeaseIsCurrent && (self.onSelectAll != nil || self.selection.isSelecting)
        }
        collection.onMouseDownSelection = { [weak self] path, event in self?.selectOnMouseDown(at: path, event: event) ?? false }
        collection.onSelectionTrackingEnded = { [weak self] in
            guard let self, self.pendingRangeClick, !self.selection.isSelecting, self.permitsDragging else { return }
            self.applyNativeSelection()
        }
        collection.contextMenuProvider = { [weak self] path in self?.menu(at: path) }
        scrollView.documentView = collection
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.applying else { return }
                    if !self.scrollView.isGridScrolling { self.reportScrollAnchor() }
                    self.scheduleViewport()
                }
            }
        scrollView.onScrollSettled = { [weak self] in
            self?.reportScrollAnchor(); self?.onScrollSettled?(); self?.scheduleViewport()
        }
    }
    deinit {
        viewportWork?.cancel()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        viewportWindowObservers.forEach(NotificationCenter.default.removeObserver)
    }
    override func viewWillLayout() {
        // Native resizing can reflow the old item size before didLayout. Keep
        // the last real viewport in the existing pending position first.
        if !applying, !isAnimatingChanges, pendingScroll == nil, !scrollView.isAnimatingScroll,
           acceptsScrollReceipts, page != nil, hasRestorableViewport {
            let anchor = visibleAnchor(), atTop = scrollView.isGridAtTop
            if anchor != nil || atTop {
                pendingScroll = (anchor?.reference, anchor.map { Double($0.offset) }, atTop)
            }
        }
        super.viewWillLayout()
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        guard !applying, !isAnimatingChanges else { return }
        applying = true
        // Complete the scroll view's native tiling as well as the document's
        // flow layout before consuming a saved position.
        scrollView.layoutSubtreeIfNeeded()
        let geometryChanged = updateLayout()
        collection.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        applyPendingScroll()
        applying = false
        if geometryChanged { refreshVisibleCells() }
        scheduleViewport()
    }
    override func viewWillDisappear() {
        super.viewWillDisappear()
        reportScrollAnchor()
        isPageDisplayed = false
        cancelViewport()
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        isPageDisplayed = true
        synchronizeViewportVisibility()
    }
    /// onApplied acknowledges grid ownership of the projection, not a finished scroll.
    func update(page: WallpaperLibraryPage, items: [WallpaperContentItem], selection: WallpaperLibrarySelectionState,
                preferredColumns: Int, permitsDragging: Bool, scrollAnchor: WallpaperReference?,
                scrollOffset: Double? = nil, scrollAtTop: Bool? = nil, resetScroll: Bool = false,
                header: Header? = nil, footerText: String? = nil, animatesStructure: Bool = true, onApplied: (() -> Void)? = nil) {
        loadViewIfNeeded()
        let orderChanged = self.items.count != items.count || (!self.items.span.isIdentical(to: items.span)
            && items.indices.contains { self.items[$0].reference != items[$0].reference })
        let zoomChanged = self.preferredColumns != preferredColumns
        let headerChanged = headerContent?.view !== header?.view
        let footerChanged = footerLabel.stringValue.isEmpty != (footerText?.isEmpty != false)
        let entering = self.page != page || resetScroll || !acceptsScrollReceipts
        if self.page != page || !acceptsScrollReceipts {
            rangeAnchor = nil
        } else if let anchor = rangeAnchor, self.selection.sessionID != selection.sessionID {
            let reconciled = orderChanged && selection.isSelecting && selection.references.contains(anchor)
                && selection.references.isSubset(of: self.selection.references)
            let changedFocus = selection.focusedReference != self.selection.focusedReference
            if !reconciled || (changedFocus && items.contains { $0.reference == self.selection.focusedReference }) {
                rangeAnchor = nil
            }
        }
        if gestureSessionID != nil, entering || orderChanged || zoomChanged || gestureSessionID != selection.sessionID
            || self.selection.isSelecting != selection.isSelecting {
            boxSelection = nil
            gestureSessionID = nil
            mouseDownSelectionReceipt = nil
            pendingRangeClick = false
            selectionOrigin = nil
            collection.cancelSelectionTracking = true
            coverClick.isEnabled = false
            selectionPan.isEnabled = false
            coverClick.isEnabled = true
            selectionPan.isEnabled = true
        }
        if isAnimatingChanges {
            let indices = orderChanged ? Self.positions(in: items) : positions
            let replacesCell = (0..<min(self.items.count, items.count)).contains {
                self.items[$0].reference == items[$0].reference && self.items[$0].providerReference.provider != items[$0].providerReference.provider
            } || collection.visibleItems().contains { cell in
                guard let reference = cell.representedObject as? WallpaperReference, let index = indices[reference] else { return false }
                return needsCellReplacement?(cell, items[index]) == true
            }
            let animateQueued = animatesStructure && (queuedUpdate?.page != page || queuedUpdate?.animatesStructure != false)
            queuedUpdate = nil
            if self.page != page || resetScroll || orderChanged || zoomChanged || headerChanged || footerChanged || replacesCell {
                queuedUpdate = (page, selection.sessionID, animateQueued, { [weak self] in
                    self?.update(page: page, items: items, selection: selection, preferredColumns: preferredColumns,
                        permitsDragging: permitsDragging, scrollAnchor: scrollAnchor, scrollOffset: scrollOffset,
                        scrollAtTop: scrollAtTop, resetScroll: resetScroll, header: header, footerText: footerText, animatesStructure: animateQueued, onApplied: onApplied)
                })
                if self.page == page, !resetScroll {
                    // Keep native counts fixed until the batch completes, but
                    // project live switch/stop feedback onto surviving cells.
                    let previous = self.items
                    self.items = previous.indices.map { old in
                        guard let index = indices[previous[old].reference],
                              items[index].providerReference.provider == previous[old].providerReference.provider else { return previous[old] }
                        return items[index]
                    }
                    self.selection = selection
                    applyNativeSelection()
                } else { cancelViewport() }
                return
            }
        }
        if orderChanged { lastViewportOffsetY = nil }
        if entering {
            if !resetScroll { reportScrollAnchor() }
            cancelViewport()
            pendingScroll = (scrollAnchor, scrollOffset, scrollAtTop)
        }

        let oldAnchor = visibleAnchor()
        let wasAtTop = scrollView.isGridAtTop
        let reloadTopology = orderChanged || entering || headerChanged || footerChanged
        var replacedCells = Set<IndexPath>()
        if !reloadTopology {
            // Recheck after callbacks. Even identical rows can require another cell class.
            let ownerChecks = self.items.span.isIdentical(to: items.span) ? 0..<0 : items.indices
            for index in ownerChecks where self.items[index].providerReference.provider != items[index].providerReference.provider {
                replacedCells.insert(IndexPath(item: index, section: 0))
            }
            if let needsCellReplacement {
                for path in collection.indexPathsForVisibleItems() where items.indices.contains(path.item) {
                    if let cell = collection.item(at: path), needsCellReplacement(cell, items[path.item]) {
                        replacedCells.insert(path)
                    }
                }
            }
        }

        var animateStructure = animatesStructure && orderChanged && !entering && !zoomChanged && !headerChanged && !footerChanged
            && !self.items.isEmpty && viewportIsVisible
        var incoming: [WallpaperReference: Int] = [:]
        if animateStructure {
            incoming = Self.positions(in: items)
            animateStructure = !self.items.indices.contains { old in
                guard let index = incoming[self.items[old].reference] else { return false }
                return self.items[old].providerReference.provider != items[index].providerReference.provider
            }
            if animateStructure, let needsCellReplacement {
                animateStructure = !collection.visibleItems().contains { cell in
                    guard let reference = cell.representedObject as? WallpaperReference, let index = incoming[reference] else { return false }
                    return needsCellReplacement(cell, items[index])
                }
            }
        }
        let difference = animateStructure ? items.map(\.reference).difference(from: self.items.map(\.reference)).inferringMoves() : nil
        footerLabel.stringValue = footerText ?? ""
        applying = true
        defer { applying = false }
        if animateStructure {
            for cell in collection.visibleItems() where (cell.representedObject as? WallpaperReference).flatMap({ incoming[$0] }) == nil {
                invalidateAccessibilityActivation(cell); setCellVisible?(cell, nil)
            }
        } else if reloadTopology {
            collection.visibleItems().forEach { invalidateAccessibilityActivation($0); setCellVisible?($0, nil) }
        } else if !replacedCells.isEmpty {
            replacedCells.compactMap { collection.item(at: $0) }.forEach(invalidateAccessibilityActivation)
        }

        if !animateStructure {
            itemPositions = orderChanged ? nil : itemPositions; self.items = items
        }
        headerContent = header
        acceptsScrollReceipts = true
        self.page = page
        self.selection = selection
        self.preferredColumns = preferredColumns
        self.permitsDragging = permitsDragging
        // AppKit can request cells synchronously while changing selection or
        // tiling the scroll view. Replace its old count/layout topology before
        // any such call can observe the newly installed value projection.
        if let difference {
            isAnimatingChanges = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                collection.animator().performBatchUpdates({
                    self.items = items; self.itemPositions = incoming
                    for change in difference {
                        switch change {
                        case .remove(let source, _, let destination):
                            if let destination {
                                self.collection.moveItem(at: IndexPath(item: source, section: 0), to: IndexPath(item: destination, section: 0))
                            } else { self.collection.deleteItems(at: [IndexPath(item: source, section: 0)]) }
                        case .insert(let destination, _, nil):
                            self.collection.insertItems(at: [IndexPath(item: destination, section: 0)])
                        default: break
                        }
                    }
                }, completionHandler: { [weak self] _ in
                    guard let self else { return }
                    self.isAnimatingChanges = false
                    if let queued = self.queuedUpdate {
                        self.queuedUpdate = nil
                        queued.apply()
                        return
                    }

                    self.applying = true
                    self.applyNativeSelection()
                    self.scrollView.layoutSubtreeIfNeeded()
                    _ = self.updateLayout(measureHeader: true)
                    self.collection.layoutSubtreeIfNeeded()
                    if self.pendingScroll != nil {
                        self.applyPendingScroll()
                    } else if !self.scrollView.isGridScrolling, let oldAnchor {
                        _ = self.restoreScroll(reference: oldAnchor.reference, offset: Double(oldAnchor.offset), atTop: wasAtTop)
                    }
                    self.applying = false
                    self.centerPendingSelection()
                    self.lastViewportOffsetY = nil
                    self.scheduleViewport()
                    self.pageTransitionUpdate?.schedule()
                })
            }
        } else if reloadTopology {
            collection.reloadData()
        } else if !replacedCells.isEmpty {
            collection.reloadItems(at: replacedCells)
        }
        scrollView.layoutSubtreeIfNeeded()
        let geometryChanged = updateLayout(measureHeader: true)
        applyNativeSelection()
        collection.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        if !isAnimatingChanges, orderChanged || entering || zoomChanged || headerChanged || footerChanged || geometryChanged {
            if pendingScroll != nil {
                applyPendingScroll()
            } else if let oldAnchor {
                _ = restoreScroll(reference: oldAnchor.reference, offset: Double(oldAnchor.offset), atTop: wasAtTop)
            }
        }
        centerPendingSelection()
        scheduleViewport()
        appliedUpdateGeneration &+= 1; onApplied?()
        pageTransitionUpdate?.schedule()
    }
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let isFooter = kind == NSCollectionView.elementKindSectionFooter
        let host = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: isFooter ? Self.footerID : Self.headerID, for: indexPath)
        let headerView = isFooter ? footerLabel : headerContent?.view
        (host as? WallpaperLibraryGridHeader)?.setContent(headerView)
        if let headerView {
            headerView.wantsLayer = true
            headerView.layer?.removeAllAnimations()
            headerView.layer?.opacity = 1
            headerView.layer?.transform = CATransform3DIdentity
        }
        return host
    }
    @discardableResult private func updateLayout(measureHeader: Bool = false) -> Bool {
        let width = scrollView.contentView.bounds.width
        guard width.isFinite, width > 0 else { return false }
        let widthChanged = lastClipWidth != width
        if headerContent == nil { headerHeight = 0 }
        else if measureHeader || widthChanged { headerHeight = max(0, headerContent!.heightForWidth(width)) }
        let metrics = WallpaperLibraryGridMetrics(clipWidth: width, preferredColumns: preferredColumns)
        let size = NSSize(width: metrics.coverSide, height: metrics.coverSide)
        let headerSize = NSSize(width: width, height: headerHeight)
        let footerSize = NSSize(width: width, height: footerLabel.stringValue.isEmpty ? 0 : 40)
        var changed = layout.headerReferenceSize != headerSize || layout.footerReferenceSize != footerSize
        if changed {
            layout.headerReferenceSize = headerSize; layout.footerReferenceSize = footerSize; layout.invalidateLayout()
        }
        if layout.itemSize != size || layout.sectionInset.left != metrics.horizontalInset {
            changed = true
            layout.itemSize = size
            layout.sectionInset = NSEdgeInsets(top: WallpaperLibraryGridMetrics.topInset, left: metrics.horizontalInset,
                bottom: WallpaperLibraryGridMetrics.bottomInset, right: metrics.horizontalInset)
            layout.minimumInteritemSpacing = WallpaperLibraryGridMetrics.horizontalSpacing
            layout.minimumLineSpacing = WallpaperLibraryGridMetrics.verticalSpacing
            layout.invalidateLayout()
        }
        if widthChanged {
            lastClipWidth = width
            onClipWidthChange?(width)
        }
        if changed || widthChanged { lastViewportOffsetY = nil }
        return changed
    }
    private var hasRestorableViewport: Bool {
        let viewport = scrollView.gridViewportRect
        guard !viewport.isEmpty else { return false }
        guard let window = view.window else { return true }
        return !collection.convert(viewport, to: nil).intersection(window.contentLayoutRect).isEmpty
    }
    private func restoreScroll(reference: WallpaperReference?, offset: Double?, atTop: Bool?) -> Bool {
        let width = scrollView.contentView.bounds.width
        guard width.isFinite, width > 0, hasRestorableViewport else { return false }
        let index = reference.flatMap(firstPosition)
        // An empty initial source snapshot must not consume a saved position.
        if reference != nil, index == nil, items.isEmpty { return false }
        let legacyTop = atTop == nil && offset == nil && (index ?? 0) == 0
        var y = scrollView.gridDocumentTopY
        if atTop != true, !legacyTop, let index {
            layout.prepare()
            guard let attributes = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return false }
            y = attributes.frame.minY - CGFloat(offset ?? 0) - scrollView.contentInsets.top
        }
        scrollView.scrollGrid(to: NSPoint(x: 0, y: max(scrollView.gridDocumentTopY, y)), animated: false) {}
        return true
    }
    private func applyPendingScroll() {
        guard let pendingScroll else { return }
        let previousApplying = applying
        applying = true
        defer { applying = previousApplying }
        if restoreScroll(reference: pendingScroll.reference, offset: pendingScroll.offset, atTop: pendingScroll.atTop) {
            self.pendingScroll = nil
        }
    }
    private func reportScrollAnchor() {
        guard acceptsScrollReceipts, !applying, isPageDisplayed, !scrollView.isAnimatingScroll,
              let page, !items.isEmpty, pendingScroll == nil, boxSelection == nil else { return }
        let anchor = visibleAnchor()
        onScrollAnchor?(page, anchor?.reference, Double(anchor?.offset ?? 0), scrollView.isGridAtTop)
    }
    /// The existing reset owner revoked the old projection. A native scroll
    /// settlement after detachment must not recreate its saved view position.
    func invalidateScrollReceipt() { acceptsScrollReceipts = false }

    private var thumbnailRequest: ThumbnailRequest {
        let side = WallpaperLibraryGridMetrics(clipWidth: scrollView.contentView.bounds.width, preferredColumns: preferredColumns).coverSide
        return scrollView.gridThumbnailRequest(coverSide: side)
    }
    private func state(for item: WallpaperContentItem, request: ThumbnailRequest? = nil) -> CellState {
        CellState(isSelected: selection.references.contains(item.reference), isSelecting: selection.isSelecting,
            isFocused: selection.focusedReference == item.reference,
            thumbnailRequest: request ?? thumbnailRequest)
    }
    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let value = items[indexPath.item]
        let cell = makeCell(collectionView, indexPath, value, state(for: value))
        cell.representedObject = value.reference
        bindAccessibilityActivation(cell, content: value)
        return cell
    }
    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        if cardTransitionController.isActive != true {
            item.view.layer?.removeAllAnimations(); item.view.layer?.opacity = 1; item.view.layer?.transform = CATransform3DIdentity
        }
        cardTransitionController.prepare(item)
        onCardWillDisplay?(item)
        let frame = layout.layoutAttributesForItem(at: indexPath)?.frame ?? .zero
        let matches = self.item(at: indexPath)?.reference == (item.representedObject as? WallpaperReference)
        if matches, let value = self.item(at: indexPath) {
            bindAccessibilityActivation(item, content: value)
            setCellVisible?(item, viewportIsVisible && frame.intersects(collection.visibleRect) ? state(for: value) : nil)
        } else { setCellVisible?(item, nil) }
        scheduleViewport()
    }
    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        invalidateAccessibilityActivation(item)
        setCellVisible?(item, nil)
    }
    private func item(at index: IndexPath?) -> WallpaperContentItem? {
        guard let index, items.indices.contains(index.item) else { return nil }
        return items[index.item]
    }
    private static func positions(in rows: [WallpaperContentItem]) -> [WallpaperReference: Int] {
        Dictionary(rows.indices.lazy.map { (rows[$0].reference, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private func refreshVisibleCells() {
        // During a native move, paths can lag and callbacks may update items.
        let (snapshot, indices) = isAnimatingChanges ? (items, positions) : ([], [:])
        for path in collection.indexPathsForVisibleItems() {
            guard let cell = collection.item(at: path) else { continue }
            let value = isAnimatingChanges ? (cell.representedObject as? WallpaperReference)
                .flatMap { indices[$0] }.map { snapshot[$0] } : item(at: path)
            guard let value else { continue }
            if isAnimatingChanges, needsCellReplacement?(cell, value) == true { continue }
            updateCell?(cell, value, state(for: value))
            bindAccessibilityActivation(cell, content: value)
        }
    }
    private func invalidateAccessibilityActivation(_ cell: NSCollectionViewItem) {
        guard let root = cell.view as? WallpaperCardInteractionView else { return }
        root.onAccessibilityActivate = { false }
    }
    private func bindAccessibilityActivation(_ cell: NSCollectionViewItem, content: WallpaperContentItem) {
        guard let root = cell.view as? WallpaperCardInteractionView, let page, !page.isRemoteBrowse || page == .wallhaven || page == .pixiv else { return }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(content.title)
        let reference = content.reference, sessionID = selection.sessionID
        root.onAccessibilityActivate = { [weak self, weak root, weak cell] in
            guard let self, let root, let cell, cell.view === root,
                  !self.applying, self.viewportIsVisible, self.page == page, self.selection.sessionID == sessionID,
                  let path = self.collection.indexPath(for: cell), self.collection.item(at: path) === cell,
                  let current = self.item(at: path), current.reference == reference,
                  self.layout.layoutAttributesForItem(at: path)?.frame.intersects(self.collection.gridVisibleRect) == true else { return false }
            return self.activateCover(current)
        }
    }
    var viewportIsVisible: Bool {
        inputLeaseIsCurrent && isViewLoaded && isPageDisplayed && view.window?.isVisible == true
            && view.window?.isMiniaturized == false && !view.isHiddenOrHasHiddenAncestor
    }
    private func synchronizeViewportVisibility() {
        guard isViewLoaded else { return }
        if viewportWindow !== view.window {
            viewportWindowVisibility?.invalidate()
            viewportWindowVisibility = nil
            viewportWindowObservers.forEach(NotificationCenter.default.removeObserver)
            viewportWindowObservers.removeAll()
            viewportWindow = view.window
            if let window = view.window {
                viewportWindowVisibility = window.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.synchronizeViewportVisibility() }
                }
                for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                             NSWindow.didChangeBackingPropertiesNotification] {
                    viewportWindowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.synchronizeViewportVisibility() }
                    })
                }
            }
        }
        if viewportIsVisible {
            refreshVisibleCells()
            scheduleViewport()
        } else { cancelViewport() }
    }
    private func scheduleViewport() {
        guard viewportIsVisible else { cancelViewport(); return }
        // Leading coalescing retains one deadline while continued scrolling
        // supplies newer geometry. It never defers a whole gesture to its end.
        guard viewportWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.viewportWork = nil
            self.publishViewport()
        }
        viewportWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
    }
    private func cancelViewport() {
        scrollView.cancelAnimatedScroll()
        viewportWork?.cancel()
        viewportWork = nil
        lastViewportOffsetY = nil
        collection.visibleItems().forEach { invalidateAccessibilityActivation($0); setCellVisible?($0, nil) }
        if hasViewportDemand {
            hasViewportDemand = false
            onViewport?([], [], thumbnailRequest)
        }
    }
    private func publishViewport() {
        guard viewportIsVisible else { cancelViewport(); return }
        let indices = scrollView.gridItemIndices(in: collection, itemCount: items.count)
        let visible = Set(indices), request = thumbnailRequest
        for cell in collection.visibleItems() {
            if let path = collection.indexPath(for: cell), path.section == 0, visible.contains(path.item),
               let content = item(at: path), content.reference == (cell.representedObject as? WallpaperReference) {
                bindAccessibilityActivation(cell, content: content)
                setCellVisible?(cell, state(for: content, request: request))
            } else {
                invalidateAccessibilityActivation(cell); setCellVisible?(cell, nil)
            }
        }
        // Scroll distance comes from clip bounds; intersection may be null.
        let offset = scrollView.gridViewportRect.minY
        let deltaY = lastViewportOffsetY.map { offset - $0 } ?? 0
        let direction = deltaY == 0 ? 0 : deltaY > 0 ? 1 : -1
        lastViewportOffsetY = offset
        let metrics = WallpaperLibraryGridMetrics(clipWidth: scrollView.contentView.bounds.width, preferredColumns: preferredColumns)
        let recentCrossedItems = Int(ceil(abs(deltaY) / (metrics.coverSide + WallpaperLibraryGridMetrics.verticalSpacing)))
            * metrics.columns
        let isRemote = page?.isRemoteBrowse == true
        let neighborLimit = isRemote ? min(24, metrics.columns * 2)
            : min(96, max(max(metrics.columns * 2, indices.count * 2), recentCrossedItems * 3))
        let predicted = isRemote || direction == 0 || indices.isEmpty ? []
            : scrollView.gridPredictedItemIndices(in: collection, deltaY: deltaY, itemCount: items.count)
        let nearby = GridThumbnailPrefetchDemand.indices(visibleIndices: indices, predictedIndices: predicted, itemCount: items.count,
            neighborLimit: neighborLimit, direction: direction, forwardBias: isRemote ? 1 : 2)
        hasViewportDemand = !indices.isEmpty || !nearby.isEmpty
        onViewport?(indices.map { items[$0] }, nearby.map { items[$0] }, request)
    }
    func scrollToTop(animated: Bool = true) {
        pendingScroll = nil
        scrollView.scrollGridToTop(animated: animated) { [weak self] in
            self?.reportScrollAnchor(); self?.scheduleViewport()
        }
    }
    func centerSelection(_ reference: WallpaperReference, page: WallpaperLibraryPage, session: UUID,
                         transitioning: Bool) {
        if transitioning && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            view.wantsLayer = true
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            view.layer?.add(fade, forKey: "locateWallpaper")
        }
        pendingCenter = (reference, page, session)
        centerPendingSelection()
    }
    private func centerPendingSelection() {
        guard let pendingCenter, !isAnimatingChanges else { return }
        defer { self.pendingCenter = nil }
        guard collection.window != nil, page == pendingCenter.page, selection.sessionID == pendingCenter.session,
              let index = firstPosition(pendingCenter.reference) else { return }
        view.layoutSubtreeIfNeeded()
        layout.prepare()
        guard let item = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return }
        let clip = scrollView.contentView
        var target = clip.bounds
        target.origin.y += item.frame.midY - scrollView.gridViewportRect.midY
        scrollView.scrollGrid(to: clip.constrainBoundsRect(target).origin,
                              animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] in
            self?.reportScrollAnchor(); self?.scheduleViewport()
        }
        collection.window?.makeFirstResponder(collection)
    }
    @discardableResult
    func select(_ references: Set<WallpaperReference>, focus: WallpaperReference?, extendingFrom anchor: WallpaperReference? = nil) -> Bool {
        guard inputLeaseIsCurrent else { return false }
        let previous = selection
        let previousPage = page
        selection.references = references
        selection.focusedReference = focus
        if anchor != nil { selection.isSelecting = true }
        if let onSelection {
            let receipt = onSelection(selection)
            // A callback may synchronously install a reset or another page.
            // Rejection must not roll that newer input back to this gesture.
            guard inputLeaseIsCurrent, selection.sessionID == previous.sessionID, page == previousPage else {
                applyNativeSelection()
                return false
            }
            guard let receipt else {
                selection = previous
                applyNativeSelection()
                return false
            }
            selection.sessionID = receipt
            if gestureSessionID != nil { gestureSessionID = receipt }
        }
        rangeAnchor = anchor
        if selection != previous { applyNativeSelection() }
        if let window = collection.window, window.firstResponder !== collection { window.makeFirstResponder(collection) }
        return true
    }
    private func extendSelection(to index: Int) -> Bool {
        let range = selection.range(to: index, in: items.lazy.map(\.reference), from: rangeAnchor)
        return select(range.references, focus: items[index].reference, extendingFrom: range.anchor)
    }
    private func selectOnMouseDown(at path: IndexPath?, event: NSEvent) -> Bool {
        guard !applying, inputLeaseIsCurrent else { return false }
        mouseDownSelectionReceipt = nil
        pendingRangeClick = allowsRangeSelection && event.wallpaperSelectionModifiers == .shift
        if pendingRangeClick {
            if !selection.isSelecting, permitsDragging, let path, item(at: path) != nil {
                // AppKit snapshots the drag index on press. Admit the real
                // source only if it later asks for its pasteboard payload.
                applying = true
                collection.selectionIndexPaths = [path]
                applying = false
            }
            return true
        }
        guard !selection.isSelecting, let value = item(at: path), let page else { return true }
        if selection.references == [value.reference], selection.focusedReference == value.reference { return true }
        guard select([value.reference], focus: value.reference) else { return false }
        mouseDownSelectionReceipt = (value.reference, page, selection.sessionID)
        return true
    }
    private func applyNativeSelection() {
        let previousApplying = applying
        applying = true
        collection.allowsMultipleSelection = selection.isSelecting
        let selected = selection.references
        var paths = Set<IndexPath>()
        if selected.count == 1, let first = selected.first.flatMap(firstPosition), positions.count == items.count {
            paths.insert(IndexPath(item: first, section: 0))
        } else if !selected.isEmpty {
            for i in items.indices where selected.contains(items[i].reference) { paths.insert(IndexPath(item: i, section: 0)) }
        }
        collection.selectionIndexPaths = paths
        applying = previousApplying
        refreshVisibleCells()
    }
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard inputLeaseIsCurrent else { return false }
        if gestureRecognizer === selectionPan, event.type == .leftMouseDown,
           allowsRangeSelection, event.wallpaperSelectionModifiers == .shift { return false }
        guard gestureRecognizer !== selectionPan || selection.isSelecting else { return false }
        guard let parent = collection.superview else { return false }
        var hit = collection.hitTest(parent.convert(event.locationInWindow, from: nil))
        while let target = hit, target !== collection {
            if WallpaperCardInteractionView.isInteractiveControl(target) { return false }
            hit = target.superview
        }
        if event.type == .leftMouseDown {
            gestureSessionID = selection.sessionID
            selectionOrigin = collection.convert(event.locationInWindow, from: nil)
            collection.cancelSelectionTracking = false
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        selection.isSelecting && gestureRecognizer === coverClick && otherGestureRecognizer === selectionPan
    }
    @objc private func clickCover(_ sender: NSClickGestureRecognizer) {
        guard sender.state == .ended else { return }
        defer { gestureSessionID = nil; mouseDownSelectionReceipt = nil; selectionOrigin = nil; pendingRangeClick = false }
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
        guard !collection.cancelSelectionTracking, gestureSessionID == selection.sessionID else { return }
        let point = sender.location(in: collection)
        let index = collection.indexPathForItem(at: point)
        if pendingRangeClick {
            guard collection.window?.isKeyWindow == true else { applyNativeSelection(); return }
            if let index, item(at: index) != nil { _ = extendSelection(to: index.item) }
            return
        }
        if selection.isSelecting {
            collection.window?.makeFirstResponder(collection)
            if let value = item(at: index) { _ = activateCover(value) }
            else { boxSelect(index, rect: NSRect(origin: point, size: .zero), finished: true) }
            return
        }
        guard let value = item(at: index) else { select([], focus: nil); return }
        if let receipt = mouseDownSelectionReceipt {
            // Native drag admission already selected this target on mouseDown.
            // Reuse only that same gesture's accepted value, never a previous
            // click's selected state or a receipt from another page/session.
            guard receipt.reference == value.reference, receipt.page == page, receipt.sessionID == selection.sessionID,
                  selection.references == [value.reference], selection.focusedReference == value.reference else { return }
            if opensDetailsOnSingleClick() { onInspect?(value) }
        } else {
            _ = activateCover(value, opensDetails: opensDetailsOnSingleClick())
        }
    }
    @discardableResult
    private func activateCover(_ content: WallpaperContentItem, opensDetails: Bool = true) -> Bool {
        if selection.isSelecting {
            return select(selection.references.symmetricDifference([content.reference]), focus: content.reference)
        }
        guard select([content.reference], focus: content.reference) else { return false }
        if opensDetails { onInspect?(content) }
        return true
    }
    @objc private func panSelection(_ sender: NSPanGestureRecognizer) {
        guard selection.isSelecting, !collection.cancelSelectionTracking,
              gestureSessionID == selection.sessionID else { return }
        let point = sender.location(in: collection)
        if sender.state == .began { collection.window?.makeFirstResponder(collection) }
        guard let origin = selectionOrigin else { return }
        switch sender.state {
        case .began, .changed, .ended:
            let rect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            collection.onBoxSelection?(collection.indexPathForItem(at: origin), rect, sender.state == .ended)
            if sender.state == .changed, let event = NSApp.currentEvent { collection.autoscroll(with: event) }
            if sender.state == .ended { gestureSessionID = nil; selectionOrigin = nil }
        case .cancelled, .failed:
            boxSelection = nil; gestureSessionID = nil; selectionOrigin = nil
            reportScrollAnchor()
        default: break
        }
    }
    func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        !applying && (selection.isSelecting || trackingShiftRange) ? [] : indexPaths
    }
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !applying else { return }
        let references = Set(collectionView.selectionIndexPaths.compactMap { item(at: $0)?.reference })
        let focus = indexPaths.max().flatMap { item(at: $0)?.reference }
        select(references, focus: focus)
    }
    func collectionView(_ collectionView: NSCollectionView, shouldDeselectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        guard !applying else { return indexPaths }
        if selection.isSelecting || trackingShiftRange { return [] }
        // mouseDown already admitted the sole target before native tracking.
        // Its programmatic update clears the previous item while applying is
        // true; keep the new focused cover selected during Command tracking too.
        // NSApp.currentEvent can change inside that native tracking loop.
        return Set(indexPaths.filter { item(at: $0)?.reference != selection.focusedReference })
    }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        guard !applying else { return }
        let references = Set(collectionView.selectionIndexPaths.compactMap { item(at: $0)?.reference })
        select(references, focus: selection.focusedReference.flatMap { references.contains($0) ? $0 : nil })
    }
    private func boxSelect(_ index: IndexPath?, rect: NSRect, finished: Bool) {
        guard selection.isSelecting, !collection.cancelSelectionTracking else { return }
        if boxSelection == nil {
            let deselect = item(at: index).map { selection.references.contains($0.reference) } ?? false
            // Keep the storage-key decoder's exclusion of empty IDs, but
            // don't serialize and parse every reference on each drag event.
            boxSelection = BoxSelectionState(mode: deselect ? .deselect : .select,
                initialIDs: selection.references.filter { !$0.sourceID.isEmpty })
            gestureSessionID = selection.sessionID
        }
        guard gestureSessionID == selection.sessionID else { return }
        let query = NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: max(1, rect.height))
        let touched = Set(layout.layoutAttributesForElements(in: query).compactMap { attribute -> WallpaperReference? in
            guard attribute.representedElementCategory == .item,
                  let reference = item(at: attribute.indexPath)?.reference, !reference.sourceID.isEmpty else { return nil }
            return reference
        })
        if let resolved = boxSelection?.resolve(touching: touched) {
            select(resolved, focus: item(at: index)?.reference)
        }
        if finished {
            boxSelection = nil; gestureSessionID = nil
            reportScrollAnchor()
        }
    }
    private func menu(at index: IndexPath?) -> NSMenu? {
        guard inputLeaseIsCurrent else { return nil }
        if let value = item(at: index), !selection.references.contains(value.reference) {
            guard select([value.reference], focus: value.reference) else { return nil }
        }
        let targets = index == nil ? [] : items.filter { selection.references.contains($0.reference) }
        return menuProvider?(targets)
    }
    private func selectAllInSelectionMode() {
        guard selection.isSelecting else { return }
        select(Set(items.map(\.reference)), focus: selection.focusedReference)
    }
    private var trackingShiftRange: Bool { pendingRangeClick && collection.isTrackingShiftPress }
    private func handleKey(_ event: NSEvent) -> Bool {
        guard inputLeaseIsCurrent else { return true }
        let modifiers = event.wallpaperSelectionModifiers
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a", selection.isSelecting {
            selectAllInSelectionMode()
            return true
        }
        let extending = allowsRangeSelection && modifiers == .shift && (123...126).contains(event.keyCode)
        guard modifiers.isEmpty || extending else { return false }
        switch event.keyCode {
        case 123, 124, 125, 126:
            guard !items.isEmpty else { return true }
            let metrics = WallpaperLibraryGridMetrics(clipWidth: scrollView.contentView.bounds.width, preferredColumns: preferredColumns)
            let current = selection.focusedReference.flatMap(firstPosition)
            let delta = event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : event.keyCode == 125 ? metrics.columns : -metrics.columns
            let index = current.map { min(items.count - 1, max(0, $0 + delta)) } ?? 0
            let value = items[index]
            let accepted = extending ? extendSelection(to: index)
                : select(selection.isSelecting ? selection.references : [value.reference], focus: value.reference)
            guard accepted else { return true }
            if let frame = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame {
                collection.scrollToVisible(frame)
            }
        case 36, 76:
            if selection.isSelecting {
                if let button = collection.window?.defaultButtonCell, button.isEnabled { button.performClick(nil) }
                return true
            }
            guard selection.references.count == 1, let index = selection.references.first.flatMap(firstPosition) else { return true }
            onPrimaryAction?(items[index])
        case 49:
            if selection.references.count == 1,
               let index = selection.references.first.flatMap(firstPosition) { onQuickLook?(items[index]) }
        case 51, 117: onDelete?(items.filter { selection.references.contains($0.reference) })
        case 53: onEscape?()
        default: return false
        }
        return true
    }
    private func visibleAnchor() -> (reference: WallpaperReference, offset: CGFloat)? {
        let viewport = scrollView.gridViewportRect
        let paths = layout.layoutAttributesForElements(in: collection.visibleRect.intersection(viewport)).compactMap { attribute -> (IndexPath, NSRect)? in
            guard attribute.representedElementCategory == .item, let path = attribute.indexPath else { return nil }
            return (path, attribute.frame)
        }.sorted { $0.1.minY == $1.1.minY ? $0.1.minX < $1.1.minX : $0.1.minY < $1.1.minY }
        guard let first = paths.first, let value = item(at: first.0) else { return nil }
        return (value.reference, first.1.minY - viewport.minY)
    }
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard inputLeaseIsCurrent, permitsDragging, let page, !page.isRemoteBrowse, page != .playlists,
              !selection.isSelecting, let value = item(at: indexPath), value.capabilities.contains(.organize) else { return nil }
        if pendingRangeClick {
            guard select([value.reference], focus: value.reference) else { return nil }
            pendingRangeClick = false
        }
        let pasteboard = NSPasteboardItem()
        pasteboard.setString(value.reference.storageKey, forType: Self.referencesType)
        pasteboard.setString(selection.sessionID.uuidString, forType: Self.playlistSessionType)
        return pasteboard
    }
    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        mouseDownSelectionReceipt = nil
        // The live card and its thumbnail demand stay mounted. A second native
        // flyback image would briefly cover that source after cancellation.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    /// The native source object and its current page/session must both match.
    /// A bare copied reference cannot grant local relationship capabilities.
    func referencesForPlaylistDrop(from info: NSDraggingInfo) -> [WallpaperReference]? {
        guard inputLeaseIsCurrent, permitsDragging, info.draggingSource as? NSCollectionView === collection,
              let page, !page.isRemoteBrowse, page != .playlists, !selection.isSelecting,
              info.draggingPasteboard.string(forType: Self.playlistSessionType) == selection.sessionID.uuidString,
              let raw = info.draggingPasteboard.string(forType: Self.referencesType),
              let reference = WallpaperReference(storageKey: raw),
              let content = items.first(where: { $0.reference == reference }), content.capabilities.contains(.organize) else { return nil }
        return [reference]
    }
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard draggingInfo.draggingSource as? NSCollectionView !== collection else { return [] }
        return onImportFiles != nil && !fileURLs(from: draggingInfo).isEmpty ? .copy : []
    }
    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard draggingInfo.draggingSource as? NSCollectionView !== collection else { return false }
        let files = fileURLs(from: draggingInfo)
        guard !files.isEmpty, let onImportFiles else { return false }
        return onImportFiles(files)
    }
    private func fileURLs(from draggingInfo: NSDraggingInfo) -> [URL] {
        (draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
