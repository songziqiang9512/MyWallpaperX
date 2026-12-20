import AppKit
import Combine

@MainActor final class OnlineImageBrowserController: NSViewController {
    let session: OnlineImageBrowserSession
    private let library: OnlineImageLibrary
    private let empty = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyState = WallpaperLibraryControlStyle.gridState(symbol: "square.grid.2x2", label: empty)
    private var subscriptions = Set<AnyCancellable>()
    private let currentSelection: () -> WallpaperLibrarySelectionState
    private let commitSelection: (WallpaperLibrarySelectionState) -> UUID?
    private var anchor: (WallpaperReference?, Double?, Bool?) = (nil, nil, true)
    private var returnAnchor: ((WallpaperReference?, Double?, Bool?), Int)?
    private var scrollReceipt: UUID?
    private var shown = false
    private var permitsDisplay = true
    private final class Prefetch {
        let source: String
        let revision: String?
        let request: ThumbnailRequest
        let cancel: () -> Void
        var isWarm: () -> Bool = { true }
        init(source: String, revision: String?, request: ThumbnailRequest, cancel: @escaping () -> Void) {
            self.source = source; self.revision = revision; self.request = request; self.cancel = cancel
        }
    }
    private let localThumbnails = SILThumbnailProvider()
    private var prefetched: [WallpaperReference: Prefetch] = [:]
    private var autoLoadedCursor: (request: OnlineImagePageRequest, beganDuringScroll: Bool)?
    private var autoLoadRequestInFlight = false
    private var browseRenderPending = false
    private var projectedItems: [WallpaperContentItem] = []
    private var projectedArtworks: [OnlineImageArtwork] = []
    // Share one offset index unless a local record has a byte-distinct source ID.
    private var artworkPositions: [WallpaperReference: Int] = [:]
    private var contentPositions: [WallpaperReference: Int] = [:]
    private var localRevision: UInt64?
    private var projectedLocal: OnlineImageLocalSnapshot.BrowserProjectionFacts?
    private var cardTransitions: GridCardTransitionController { grid.cardTransitionController }
    private var previousAuthorIdentifier: String?
    private var authorTransitionTicket: GridCardTransitionController.Ticket?
    private var authorRouteRevision = 0
    private let registeredCollections = NSHashTable<NSCollectionView>.weakObjects()
    let listThumbnailTintSource = ListThumbnailTintSource()
    var preferredColumns = WallpaperLibraryGridMetrics.defaultColumns {
        didSet {
            // The window refreshes the visible grid immediately after presentation.
            // Preserve the pre-mount and pre-hide layout for visibility changes.
            if preferredColumns != oldValue, !shown || !shouldShow { render() }
        }
    }
    var animatesAuthorTransitions = true
    var opensDetailsOnSingleClick: () -> Bool = { false }
    var onInspect: ((OnlineImageArtwork) -> Void)?
    var onSelectionChange: ((WallpaperContentItem?) -> Void)?
    var onPreview: ((WallpaperContentItem) -> Void)?
    var isPreviewLoading: ((WallpaperReference) -> Bool)?
    var onEscape: (() -> Void)?
    var onRestoreColumns: ((Int) -> Void)?
    var makePrimary: ((WallpaperContentItem) -> (() -> Void)?)?
    var makeMenu: ((WallpaperContentItem?) -> NSMenu?)?
    var isPlaying: ((WallpaperReference) -> Bool)?
    var isSwitching: ((WallpaperReference) -> Bool)?
    var onClipWidthChange: ((CGFloat) -> Void)?
    var onStateChange: (() -> Void)?
    private lazy var grid = WallpaperLibraryGridController { [weak self] collection, path, content, state in
        if self?.registeredCollections.contains(collection) == false {
            collection.register(OnlineImageGridItem.self, forItemWithIdentifier: OnlineImageGridItem.reuseIdentifier)
            self?.registeredCollections.add(collection)
        }
        let cell = collection.makeItem(withIdentifier: OnlineImageGridItem.reuseIdentifier, for: path)
        if let card = cell as? OnlineImageGridItem { self?.configure(card, content: content, state: state) }
        return cell
    }
    var clipWidth: CGFloat { grid.isViewLoaded ? grid.scrollView.contentView.bounds.width : 0 }
    func scrollToTop() { if grid.isViewLoaded { grid.scrollToTop() } }
    var selectedContent: WallpaperContentItem? {
        let state = currentSelection()
        guard !state.isSelecting, state.references.count == 1, let reference = state.references.first else { return nil }
        return contentPositions[reference].map { projectedItems[$0] }
    }
    var orderedSelection: [WallpaperReference] {
        let references = currentSelection().references
        return Array(projectedItems.lazy.map(\.providerReference).filter(references.contains))
    }
    init(session: OnlineImageBrowserSession, library: OnlineImageLibrary,
         selection: WallpaperLibrarySelectionBinding) {
        self.session = session; self.library = library
        currentSelection = selection.current; commitSelection = selection.commit
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = OnlineImageBrowserRootView(tint: listThumbnailTintSource)
        root.onWillDraw = { [weak self] in self?.revealAuthorGridIfReady() }
        view = root
            addChild(grid); grid.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(grid.view)
        root.addSubview(emptyState)
        NSLayoutConstraint.activate([
            grid.view.leadingAnchor.constraint(equalTo: root.leadingAnchor), grid.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            grid.view.topAnchor.constraint(equalTo: root.topAnchor), grid.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: grid.view.centerXAnchor), emptyState.centerYAnchor.constraint(equalTo: grid.view.centerYAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 28),
            emptyState.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -28)
        ])
        grid.updateCell = { [weak self] cell, content, state in
            if let card = cell as? OnlineImageGridItem { self?.configure(card, content: content, state: state) }
        }
        grid.setCellVisible = { cell, state in
            (cell as? OnlineImageGridItem)?.setThumbnailVisible(state != nil, thumbnailRequest: state?.thumbnailRequest)
        }
        grid.opensDetailsOnSingleClick = { [weak self] in self?.opensDetailsOnSingleClick() == true }
        grid.onInspect = { [weak self] in self?.inspect($0) }
        grid.scrollView.onRefresh = { [weak self] in
            guard let self, acceptsInput else { return }
            session.refresh()
        }
        grid.onQuickLook = { [weak self] content in
            guard let self, acceptsInput, !currentSelection().isSelecting else { return }; onPreview?(content)
        }
        grid.onPrimaryAction = { [weak self] content in
            guard let self, acceptsInput else { return }; primary(content)?()
        }
        grid.onEscape = { [weak self] in
            guard let self, acceptsInput else { return }
            let current = currentSelection()
            if current.isSelecting {
                _ = commitSelection(.init(sessionID: current.sessionID))
            } else { onEscape?() }
        }
        grid.onSelection = { [weak self] next in
            guard let self, acceptsInput, let receipt = commitSelection(next) else { return nil }
            onSelectionChange?(selectedContent)
            return receipt
        }
        grid.onScrollAnchor = { [weak self] _, reference, offset, top in self?.anchor = (reference, offset, top) }
        grid.onClipWidthChange = { [weak self] in self?.onClipWidthChange?($0) }
        grid.onScrollSettled = { [weak self] in
            guard let self else { return }
            // The gesture that requested a page is not a retry, even if it failed before settling.
            if autoLoadedCursor?.beganDuringScroll == true {
                autoLoadedCursor?.beganDuringScroll = false
                return
            }
            guard acceptsInput, !session.state.isLoading else { return }
            autoLoadedCursor = nil
            session.retryFirstPage()
        }
        grid.onViewport = { [weak self] visible, prefetch, request in
            if self?.shown == true { self?.revealAuthorGridIfReady() }
            self?.viewport(visible, prefetch, request: request)
        }
        grid.menuProvider = { [weak self] values in
            guard let self, acceptsInput else { return nil }
            return makeMenu?(values.first)
        }
        session.onBrowseContextChange = { [weak self] in
            guard let self else { return }
            let current = currentSelection()
            guard current.isSelecting || !current.references.isEmpty || current.focusedReference != nil else { return }
            if commitSelection(.init(sessionID: current.sessionID)) != nil { onSelectionChange?(nil) }
        }
        session.onResetScroll = { [weak self] in
            self?.scrollReceipt = UUID(); self?.anchor = (nil, nil, true); self?.autoLoadedCursor = nil
            self?.cancelPrefetch()
        }
        session.onCaptureReturnScroll = { [weak self] in
            guard let self else { return }; returnAnchor = (anchor, preferredColumns)
        }
        session.onRestoreReturnScroll = { [weak self] in
            guard let self else { return }
            anchor = returnAnchor?.0 ?? (nil, nil, true)
            let columns = returnAnchor?.1
            returnAnchor = nil; scrollReceipt = UUID(); autoLoadedCursor = nil
            if let columns { onRestoreColumns?(columns) }
        }
        observeBrowseState()
        library.$snapshot.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }.store(in: &subscriptions)
        library.$progress.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshVisibleTransfers() }.store(in: &subscriptions)
        render()
    }

    override func viewDidAppear() {
        super.viewDidAppear(); setShown(shouldShow)
    }
    override func viewWillDisappear() {
        super.viewWillDisappear(); setShown(false)
    }

    func setPageVisible(_ visible: Bool) { permitsDisplay = visible; setShown(shouldShow) }
    private var shouldShow: Bool {
        permitsDisplay && view.window?.isVisible == true && view.window?.isMiniaturized == false
    }
    private func setShown(_ value: Bool) {
        guard shown != value else { return }
        shown = value
        if value { session.enter(); render(); return }
        let canceledAutoLoad = autoLoadRequestInFlight && session.state.isLoading
        session.leave()
        if canceledAutoLoad { autoLoadedCursor = nil }
        autoLoadRequestInFlight = false
        cancelPrefetch()
    }

    func refreshOrganization() { render() }
    private var acceptsInput: Bool { shown && WallpaperLibrarySheetPresentation.permitsInput(in: view.window) }
    func requestFocus() {
        guard acceptsInput else { return }
        view.window?.makeFirstResponder(grid.collection)
    }
    func moveSelection(with event: NSEvent) { if acceptsInput { grid.collection.keyDown(with: event) } }

    private var page: WallpaperLibraryPage { session.source == .wallhaven ? .wallhaven : .pixiv }
    private func values() -> [WallpaperContentItem] {
        let rows = session.state.items, snapshot = library.snapshot
        let localInputsChanged = localRevision != snapshot.revision
            && (projectedLocal?.matches(snapshot) != true)
        if localInputsChanged || !matchesProjectedArtworks(rows) {
            var artworks = Dictionary<WallpaperReference, Int>(minimumCapacity: rows.count)
            var distinctContents: [WallpaperReference: Int]?
            let items = rows.enumerated().map { offset, artwork in
                let item = library.localBrowserContent(for: artwork) ?? OnlineImageContentProjection.remote(artwork)
                let key = artwork.firstAssetID.reference
                if distinctContents == nil, key != item.reference { distinctContents = artworks }
                artworks[key] = offset
                distinctContents?[item.reference] = offset
                return item
            }
            projectedArtworks = rows; projectedItems = items
            // The default page is small; only a long session benefits
            // from carrying extra local facts to avoid rebuilding old cards.
            let source = session.source
            projectedLocal = rows.count >= 128
                ? snapshot.browserProjectionFacts(source: source, includesBoth: rows.contains { $0.source != source }) : nil
            artworkPositions = artworks
            contentPositions = distinctContents ?? artworks
        }
        localRevision = snapshot.revision
        return projectedItems
    }

    private func observeBrowseState() {
        session.$state.sink { [weak self] _ in
            self?.scheduleBrowseRender()
        }.store(in: &subscriptions)
    }

    private func scheduleBrowseRender() {
        // The session publishes accepted rows before resetting scroll, then
        // publishes completion. Both must be observable synchronously, but a
        // deferred grid update only reads the final, current state.
        guard !browseRenderPending else { return }
        browseRenderPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.browseRenderPending = false
            if !self.session.state.isLoading { self.autoLoadRequestInFlight = false }
            self.render(); self.onStateChange?()
        }
    }

    private func render() {
        guard isViewLoaded else { return }
        let state = session.state, items = values()
        let authorIdentifier = state.query.authorIdentifier
        if authorIdentifier != previousAuthorIdentifier {
            previousAuthorIdentifier = authorIdentifier
            guard beginAuthorTransition() else { return }
        }
        let transition = authorTransitionTicket
        grid.scrollView.applyRefreshLoading(state.isLoading)
        var selection = currentSelection()
        let retained = selection.references.filter { contentPositions[$0] != nil }
        let focus = selection.focusedReference.flatMap { contentPositions[$0] != nil ? $0 : nil }
        if retained != selection.references || focus != selection.focusedReference {
            selection.references = retained
            selection.focusedReference = focus ?? items.first { retained.contains($0.reference) }?.reference
            if let receipt = commitSelection(selection) {
                selection.sessionID = receipt
                onSelectionChange?(selectedContent)
            }
        }
        let receipt = scrollReceipt, previousItems = grid.items
        let isAppend = receipt == nil && !previousItems.isEmpty && items.count > previousItems.count
            && items.prefix(previousItems.count).elementsEqual(previousItems, by: { $0.reference == $1.reference })
        let oldDocumentHeight = grid.scrollView.documentView?.bounds.height ?? 0
        let oldViewportHeight = grid.scrollView.contentView.bounds.height
        let oldOriginY = grid.scrollView.contentView.bounds.origin.y
        let didApply: (() -> Void)? = receipt.map { intent in
            { [weak self] in
                guard self?.scrollReceipt == intent else { return }
                self?.scrollReceipt = nil
            }
        }
        grid.update(page: page, items: items, selection: selection, preferredColumns: preferredColumns,
            permitsDragging: false, scrollAnchor: anchor.0, scrollOffset: anchor.1, scrollAtTop: anchor.2,
            resetScroll: receipt != nil, footerText: footerText(state, count: items.count),
            animatesStructure: !cardTransitions.isActive && !isAppend, onApplied: didApply)
        if isAppend {
            grid.scrollView.clampOverscrollToOldBottom(oldDocumentHeight: oldDocumentHeight, oldViewportHeight: oldViewportHeight, oldOriginY: oldOriginY)
            DispatchQueue.main.async { [weak self] in
                self?.grid.scrollView.clampOverscrollToOldBottom(oldDocumentHeight: oldDocumentHeight, oldViewportHeight: oldViewportHeight, oldOriginY: oldOriginY)
            }
        }
        if let ticket = transition, authorTransitionTicket == ticket {
            if state.error != nil {
                cancelAuthorTransition(ticket)
            } else if !items.isEmpty {
                revealAuthorGridIfReady()
                if authorTransitionTicket == ticket, revealDeadlineTicket != ticket {
                    revealDeadlineTicket = ticket
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, self.authorTransitionTicket == ticket else { return }
                        self.revealAuthorGridIfReady()
                        self.cancelAuthorTransition(ticket)
                    }
                }
            } else if state.hasLoaded, !state.isLoading {
                cancelAuthorTransition(ticket)
            }
        }
        emptyState.isHidden = !items.isEmpty
        emptyState.arrangedSubviews.first?.isHidden = state.isLoading
        empty.stringValue = state.isLoading ? String(localized: "Loading…") : (state.error ?? (state.next != nil
            ? String(localized: "No matching items on this page\nScroll down to load more") : (state.hasLoaded ? String(localized: "No items to show\nTry different keywords or filters") : String(localized: "Preparing to browse…"))))
        updateTint()
    }

    private var revealDeadlineTicket: GridCardTransitionController.Ticket?

    // Ready rows reveal during render; a queued native batch gets another
    // chance before drawing and on the existing viewport delivery, not a poll.
    private func revealAuthorGridIfReady() {
        guard let ticket = authorTransitionTicket, authorQueryIsCurrent, !projectedItems.isEmpty else { return }
        let artworks = session.state.items, displayed = grid.items
        guard matchesProjectedArtworks(artworks), sameAuthorRows(displayed, projectedItems) else { return }
        let visible = grid.collection.visibleItems()
        // Compare to the inputs that just confirmed the reveal. The usual
        // unchanged native read compares buffer identities, not the rows twice.
        guard authorTransitionTicket == ticket, !visible.isEmpty, authorQueryIsCurrent else { return }
        let latest = session.state.items
        guard (artworks.span.isIdentical(to: latest.span) || artworks == latest),
              sameAuthorRows(displayed, grid.items) else { return }
        authorTransitionTicket = nil
        cardTransitions.commit(ticket, visibleItems: visible)
    }

    private var authorQueryIsCurrent: Bool {
        session.state.error == nil && previousAuthorIdentifier == session.state.query.authorIdentifier
    }

    private func sameAuthorRows(_ lhs: [WallpaperContentItem], _ rhs: [WallpaperContentItem]) -> Bool {
        lhs.span.isIdentical(to: rhs.span) || lhs.elementsEqual(rhs, by: { $0.reference == $1.reference })
    }

    private func beginAuthorTransition() -> Bool {
        authorRouteRevision &+= 1
        let revision = authorRouteRevision
        authorTransitionTicket = nil
        let ticket = cardTransitions.begin(.routeChange, collection: grid.collection,
            overlayHost: view, policy: .online(animated: animatesAuthorTransitions))
        guard authorRouteRevision == revision else { return false }
        cardTransitions.prepareVisible(in: grid.collection, for: ticket)
        guard authorRouteRevision == revision else { return false }
        authorTransitionTicket = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            self?.cancelAuthorTransition(ticket)
        }
        return true
    }

    private func cancelAuthorTransition(_ ticket: GridCardTransitionController.Ticket) {
        guard authorTransitionTicket == ticket else { return }
        authorTransitionTicket = nil
        cardTransitions.cancel(ticket)
    }

    private func matchesProjectedArtworks(_ rows: [OnlineImageArtwork]) -> Bool {
        projectedArtworks.span.isIdentical(to: rows.span) || projectedArtworks == rows
    }

    private func artwork(_ content: WallpaperContentItem) -> OnlineImageArtwork? {
        artworkPositions[content.providerReference].map { projectedArtworks[$0] }
    }

    /// App commands follow the session already published, even before its queued grid render.
    func currentArtwork(for reference: WallpaperReference) -> OnlineImageArtwork? {
        let rows = session.state.items
        if projectedArtworks.span.isIdentical(to: rows.span), artworkPositions.count == rows.count {
            return artworkPositions[reference].map { rows[$0] }
        }
        return rows.first { $0.firstAssetID.reference == reference }
    }
    private func inspect(_ content: WallpaperContentItem) {
        guard acceptsInput, let artwork = artwork(content) else { return }
        onInspect?(artwork)
    }
    private func primary(_ content: WallpaperContentItem) -> (() -> Void)? {
        guard isSwitching?(content.reference) != true else { return nil }
        if content.publishedAvailability.isPublishedLocally { return makePrimary?(content) }
        guard content.capabilities.contains(.download), let artwork = artwork(content) else { return nil }
        return { [weak self] in
            guard let self, acceptsInput else { return }
            library.downloadArtwork(artwork)
        }
    }
    private func configure(_ card: OnlineImageGridItem, content: WallpaperContentItem, state: WallpaperLibraryGridController.CellState) {
        let artwork = artwork(content)
        let request = artwork.flatMap { value in
            (value.thumbnailURL ?? value.previewURL).map { library.thumbnailRequest(url: $0, source: value.source) }
        }
        card.configure(content: content, request: request, selected: state.isSelected, selecting: state.isSelecting,
            playing: isPlaying?(content.reference) == true,
            switching: isSwitching?(content.reference) == true,
            busy: artwork.map { library.progress[$0.firstAssetID] != nil } == true,
            fraction: artwork.flatMap { library.progress[$0.firstAssetID] }, refreshToken: session.state.refreshToken, thumbnailRequest: state.thumbnailRequest,
            onPrimary: primary(content), onInspect: { [weak self] in
                guard let self, acceptsInput, let position = contentPositions[content.reference] else { return }
                let current = projectedItems[position]
                guard grid.select([current.reference], focus: current.reference) else { return }
                inspect(current)
            })
        card.setOriginalPreviewLoading(isPreviewLoading?(content.providerReference) == true)
    }

    func refreshPreviewLoading() {
        guard isViewLoaded else { return }
        for case let card as OnlineImageGridItem in grid.collection.visibleItems() {
            card.setOriginalPreviewLoading(card.reference.map { isPreviewLoading?($0) == true } == true)
        }
    }

    private func refreshVisibleTransfers() {
        guard isViewLoaded, shown else { return }
        for case let card as OnlineImageGridItem in grid.collection.visibleItems() {
            guard let reference = card.reference, let position = artworkPositions[reference] else { continue }
            let fraction = library.progress[projectedArtworks[position].firstAssetID]
            card.applyTransfer(busy: fraction != nil, fraction: fraction)
        }
    }

    private func viewport(_ visible: [WallpaperContentItem], _ nearby: [WallpaperContentItem], request: ThumbnailRequest) {
        guard shown else { cancelPrefetch(); return }
        let nearbyReferences = Set(nearby.lazy.map(\.reference))
        if !prefetched.isEmpty {
            var retained = nearbyReferences
            // Include only visible keys that actually have an existing lease.
            // Copy keys, not leases: cancellation still releases each entry now.
            let before = Array(prefetched.keys)
            for row in visible where prefetched[row.reference] != nil { retained.insert(row.reference) }
            for key in before where !retained.contains(key) { prefetched.removeValue(forKey: key)?.cancel() }
        }
        // Neighbor order determines start priority. A visible copy of the
        // same reference still processes its own current facts afterwards.
        for content in nearby { refreshPrefetch(content, request: request, startsIfMissing: true) }
        if !prefetched.isEmpty || !nearbyReferences.isEmpty {
            for content in visible {
                refreshPrefetch(content, request: request, startsIfMissing: nearbyReferences.contains(content.reference))
            }
        }
        if !session.state.isLoading, !session.state.hasFirstPageFailure,
           let next = session.state.next, autoLoadedCursor?.request != next {
            if let last = session.state.items.last {
                let reference = last.firstAssetID.reference
                guard visible.contains(where: { $0.reference == reference }) else { return }
            }
            autoLoadedCursor = (next, grid.scrollView.isGridScrolling)
            autoLoadRequestInFlight = true
            session.loadMore()
        }
    }

    private func refreshPrefetch(_ content: WallpaperContentItem, request: ThumbnailRequest, startsIfMissing: Bool) {
        let reference = content.reference, existing = prefetched[reference]
        guard startsIfMissing || existing != nil else { return }
        if content.publishedAvailability.isAvailable, let path = content.locator.path {
            let revision = content.metadata.resourceRevision
            if let old = existing, old.source.utf8.elementsEqual(path.utf8),
               old.revision == revision, old.request == request, !startsIfMissing || old.isWarm() { return }
            prefetched.removeValue(forKey: reference)?.cancel()
            guard startsIfMissing else { return }
            let cancellation = ThumbnailCacheRequestCancellation()
            let demand = Prefetch(source: path, revision: revision, request: request, cancel: { cancellation.cancel() })
            prefetched[reference] = demand
            localThumbnails.load(path: path, request: request, priority: .prefetch, cancellation: cancellation) { [weak demand, cache = localThumbnails.cache] result in
                if case .image = result {
                    demand?.isWarm = { !cancellation.cancelled && cache.hasCachedResult(forKey: path, request: request) }
                }
            }
        } else if !content.publishedAvailability.isAvailable, let art = artwork(content), let url = art.thumbnailURL ?? art.previewURL {
            let remote = library.thumbnailRequest(url: url, source: art.source)
            if let old = existing, old.source == remote.cacheURL.absoluteString,
               old.request == request, !startsIfMissing || old.isWarm() { return }
            prefetched.removeValue(forKey: reference)?.cancel()
            guard startsIfMissing else { return }
            let task = Task { [weak self] in
                let image = await OnlineImageThumbnailCache.shared.image(for: remote, request: request, priority: .prefetch)
                guard !Task.isCancelled, image != nil else { return }
                self?.prefetched[reference]?.isWarm = {
                    OnlineImageThumbnailCache.shared.hasReadyImage(for: remote, request: request)
                }
            }
            prefetched[reference] = Prefetch(source: remote.cacheURL.absoluteString, revision: nil,
                request: request, cancel: { task.cancel() })
        } else {
            prefetched.removeValue(forKey: reference)?.cancel()
        }
    }

    private func updateTint() {
        guard let first = session.state.items.first, let url = first.thumbnailURL ?? first.previewURL else {
            listThumbnailTintSource.update(id: nil); return
        }
        let request = library.thumbnailRequest(url: url, source: first.source)
        listThumbnailTintSource.update(id: first.id, assets: [request.cacheURL.absoluteString]) { completion in
            let task = Task {
                let image = await OnlineImageThumbnailCache.shared.image(for: request, request: .init(width: 256, height: 256, mode: .fit), priority: .prefetch)
                if !Task.isCancelled { completion(image) }
            }
            return { task.cancel() }
        }
    }

    private func cancelPrefetch() {
        prefetched.values.forEach { $0.cancel() }; prefetched.removeAll()
    }

    private func footerText(_ state: OnlineImageBrowserSession.State, count: Int) -> String? {
        guard count > 0 else { return nil }
        if state.isLoading { return String(localized: "Loading more items") }
        if state.error != nil { return String(localized: "No more content yet. Scroll down to retry.") }
        if let notice = state.notice { return notice }
        return state.hasLoaded ? String(localized: "Loaded \(count) items") : nil
    }
}

private final class OnlineImageBrowserRootView: NSView, ListThumbnailTintProviding {
    let listThumbnailTintSource: ListThumbnailTintSource
    var onWillDraw: (() -> Void)?
    override func viewWillDraw() {
        super.viewWillDraw()
        onWillDraw?()
    }
    init(tint: ListThumbnailTintSource) { listThumbnailTintSource = tint; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
}
