import AppKit

/// A view of the committed source and the existing Recently Used collection.
@MainActor final class WallpaperPlaybackQueuePanel: NSView, NSTableViewDelegate {
    private static let preferredWidth = TrailingPanelMetrics.queuePreferredWidth
    private static let rowHeight: CGFloat = 46
    private enum RowID: Hashable {
        case history(WallpaperReference), upcoming(WallpaperReference), message
    }

    private enum Row: Equatable {
        case wallpaper(WallpaperContentItem, Placement)
        case message(String)

        var id: RowID {
            switch self {
            case .wallpaper(let item, .history): return .history(item.reference)
            case .wallpaper(_, .upcoming(let reference, _)): return .upcoming(reference)
            case .message: return .message
            }
        }

        var height: CGFloat {
            switch self {
            case .wallpaper: return WallpaperPlaybackQueuePanel.rowHeight
            case .message: return 33
            }
        }
    }

    private enum Placement: Equatable {
        case history
        case upcoming(WallpaperReference, preparing: Bool)

        var isSelectable: Bool {
            switch self {
            case .upcoming(_, preparing: true): false
            case .history, .upcoming: true
            }
        }
    }

    private struct ResolverRevision: Equatable {
        let catalog: UInt64
        let relationships: Int64
        let resetEpoch: UUID
    }

    private struct Revision: Equatable {
        let ticket: PlaybackSwitchTicket
        let pending: PlaybackSwitchTicket?
        let source: UInt64
        let playbackSource: WallpaperPlaybackSequence.Source
        let sourceQuery: WallpaperLibraryQueryState?
        let catalog: UInt64
        let relationships: Int64
        let resetEpoch: UUID
        let mode: WallpaperPlaybackSequence.Mode
    }

    var onClose: ((Bool) -> Void)?
    var onOcclusionChange: ((CGFloat) -> Void)?
    private(set) var isOpen = false
    private var acceptsInput = false
    private var reveal: CGFloat = 0
    private var slide: (start: CGFloat, time: CFTimeInterval, duration: CFTimeInterval)?
    private var slideClock: CADisplayLink?
    private var isTrailingMotionBroadcast = false
    private var transitionCompletions: [() -> Void] = []
    private let manager: WallpaperManager
    private let workspace: WallpaperLibraryWorkspace
    private let loadArtwork: WallpaperLibraryArtworkProvider.Loader
    let header = TrailingPanelHeaderView()
    private let sectionTitle = NSTextField(labelWithString: "")
    private let sourceLabel = NSTextField(labelWithString: "")
    private var sectionHeight: NSLayoutConstraint!
    private var sectionTitleTop: NSLayoutConstraint!
    private let scroll = WallpaperPlaybackQueueScrollView(pullDistance: 2 * WallpaperPlaybackQueuePanel.rowHeight)
    private let table = WallpaperPlaybackQueueTable()
    private lazy var dataSource = NSTableViewDiffableDataSource<Int, RowID>(tableView: table) { [weak self] table, _, _, id in
        self?.cell(for: id, in: table) ?? NSView()
    }
    private var rows: [Row] = []
    private var rowOffsets: [RowID: Int] = [:]
    private var revision: Revision?
    private var resolverRevision: ResolverRevision?
    private var resolver: WallpaperLibraryQuery.Resolver?
    private var upcomingExtent: CGFloat = 0

    init(manager: WallpaperManager, workspace: WallpaperLibraryWorkspace, artwork: @escaping WallpaperLibraryArtworkProvider.Loader) {
        self.manager = manager
        self.workspace = workspace
        self.loadArtwork = artwork
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityLabel(String(localized: "Playback Queue"))

        let backdrop = WallpaperPanelSurface(cornerRadius: 0)
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        header.configure(title: String(localized: "Playback Queue"),
                         closeHelp: String(localized: "Hide Playback Queue"))
        header.onClose = { [weak self] in self?.dismiss() }
        sectionTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        sourceLabel.font = .systemFont(ofSize: 12)
        sourceLabel.textColor = .secondaryLabelColor
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let section = NSView()
        sectionHeight = section.heightAnchor.constraint(equalToConstant: 34)
        sectionTitleTop = sectionTitle.topAnchor.constraint(equalTo: section.topAnchor, constant: 8)
        for label in [sectionTitle, sourceLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            section.addSubview(label)
            label.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: 16).isActive = true
            label.trailingAnchor.constraint(lessThanOrEqualTo: section.trailingAnchor, constant: -12).isActive = true
        }
        scroll.onSectionChange = { [weak self] in self?.updateSectionHeading(showsHistory: $0) }
        updateSectionHeading(showsHistory: false)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("wallpaper"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        _ = dataSource
        table.delegate = self
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.onReturn = { [weak self] index in self?.play(at: index) }
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .allowed
        scroll.documentView = table
        let divider = NSBox()
        divider.boxType = .separator
        let body = NSStackView(views: [section, divider, scroll])
        body.orientation = .vertical
        body.alignment = .width
        body.spacing = 0
        body.translatesAutoresizingMaskIntoConstraints = false
        let edge = NSBox()
        edge.boxType = .separator
        edge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        addSubview(edge)
        NSLayoutConstraint.activate([
            sectionHeight, sectionTitleTop,
            sourceLabel.topAnchor.constraint(equalTo: sectionTitle.bottomAnchor, constant: 2),
            body.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), body.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor), body.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 1)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return acceptsInput ? hit : self
    }

    override func cancelOperation(_ sender: Any?) { onClose?(true) }

    override func layout() {
        super.layout()
        if isOpen { updateBottomInset() }
    }

    @objc private func dismiss() {
        guard acceptsInput, WallpaperLibrarySheetPresentation.permitsInput(in: window) else { return }
        onClose?(NSApp.currentEvent?.type == .keyDown)
    }

    func setOpen(_ open: Bool, animated: Bool, completion: (() -> Void)? = nil) {
        guard superview != nil else { completion?(); return }
        if let completion { transitionCompletions.append(completion) }
        if open == isOpen {
            if slide != nil { return }
            settleTransition()
            return
        }
        // A reversal keeps earlier completions: those callers are already
        // superseded and guard their own token/generation.
        isOpen = open
        acceptsInput = false
        if open {
            placePanel()
            isHidden = false
            layoutSubtreeIfNeeded()
            synchronize()
            scroll.showUpcoming()
            window?.makeFirstResponder(table)
        } else {
            scroll.cancelPull()
        }
        superview?.refreshLibraryGridHover()
        let target: CGFloat = open ? 1 : 0
        guard animated, window != nil, reveal != target, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            settleTransition()
            return
        }
        let duration = max(0.06, TrailingPanelMetrics.motionDuration * Double(abs(target - reveal)))
        slide = (reveal, CACurrentMediaTime(), duration)
        if !isTrailingMotionBroadcast {
            isTrailingMotionBroadcast = true
            TrailingPanelMotion.begin()
        }
        if slideClock == nil {
            let clock = displayLink(target: self, selector: #selector(advanceSlide(_:)))
            slideClock = clock
            clock.add(to: .main, forMode: .common)
        }
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        if !isHidden { placePanel() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, slide != nil { settleTransition() }
    }

    @objc private func advanceSlide(_ clock: CADisplayLink) {
        guard let slide else { return }
        let elapsed = (clock.timestamp - slide.time) / slide.duration
        guard elapsed < 1 else { settleTransition(); return }
        let target: CGFloat = isOpen ? 1 : 0
        reveal = slide.start + (target - slide.start) * playbackControlEase(CGFloat(elapsed), from: 0, to: 1)
        placePanel()
    }

    private func placePanel() {
        guard let bounds = superview?.bounds else { return }
        let width = panelWidth(in: bounds.width)
        let visible = width * reveal
        let next = NSRect(x: bounds.maxX - visible, y: bounds.minY, width: width, height: bounds.height)
        let edgeChanged = frame.minX != next.minX || frame.maxX != next.maxX
        if frame != next { frame = next }
        if header.frame.width != width { header.setFrameSize(NSSize(width: width, height: header.frame.height)) }
        if edgeChanged { onOcclusionChange?(visible) }
    }

    private func panelWidth(in width: CGFloat) -> CGFloat {
        TrailingPanelMetrics.width(preferred: Self.preferredWidth, available: width)
    }

    private func settleTransition() {
        if isTrailingMotionBroadcast {
            isTrailingMotionBroadcast = false
            TrailingPanelMotion.end()
        }
        slideClock?.invalidate()
        slideClock = nil
        slide = nil
        reveal = isOpen ? 1 : 0
        placePanel()
        acceptsInput = isOpen
        if !isOpen { isHidden = true }
        superview?.refreshLibraryGridHover()
        guard !isOpen else {
            drainTransitionCompletions()
            return
        }
        revision = nil
        resolver = nil
        resolverRevision = nil
        scroll.resetViewport()
        rows.removeAll()
        rowOffsets.removeAll()
        dataSource.apply(NSDiffableDataSourceSnapshot<Int, RowID>(), animatingDifferences: false)
        drainTransitionCompletions()
    }

    private func drainTransitionCompletions() {
        let completions = transitionCompletions
        transitionCompletions.removeAll()
        completions.forEach { $0() }
    }

    func synchronize() {
        guard isOpen, let session = manager.libraryPlaybackSequence.committed,
              session.ticket == manager.playbackSwitch.committed?.ticket else { return }
        let sequence = manager.libraryPlaybackSequence
        let mode = manager.librarySequenceMode
        let catalog = workspace.catalog.catalog
        let relationships = workspace.relationships
        let nextRevision = Revision(ticket: session.ticket, pending: sequence.pending?.ticket,
                                    source: session.snapshot.revision,
                                    playbackSource: session.snapshot.source,
                                    sourceQuery: session.snapshot.sourceQuery,
                                    catalog: catalog.revision,
                                    relationships: relationships.revision, resetEpoch: relationships.resetEpoch, mode: mode)
        let previousRevision = revision
        guard revision != nextRevision else { return }
        let pendingReference = sequence.pending?.proposal.entry.reference
        if let previousRevision, previousRevision.ticket == nextRevision.ticket,
           previousRevision.source == nextRevision.source,
           previousRevision.playbackSource == nextRevision.playbackSource,
           previousRevision.sourceQuery == nextRevision.sourceQuery,
           previousRevision.catalog == nextRevision.catalog,
           previousRevision.relationships == nextRevision.relationships,
           previousRevision.resetEpoch == nextRevision.resetEpoch, previousRevision.mode == nextRevision.mode,
           previousRevision.pending != nextRevision.pending {
            let identifiers = dataSource.snapshot().itemIdentifiers
            var firstUpcoming: RowID?
            var firstUpcomingReference: WallpaperReference?
            for identifier in identifiers {
                guard case .wallpaper(_, .upcoming(let reference, _))? = queueRow(for: identifier) else { continue }
                firstUpcoming = identifier
                firstUpcomingReference = reference
                break
            }
            if let firstUpcoming, let firstUpcomingReference,
               previousRevision.pending == nil, pendingReference == firstUpcomingReference {
                revision = nextRevision
                let selected = itemIdentifier(at: table.selectedRow)
                if let offset = rowOffsets[firstUpcoming],
                   case .wallpaper(let item, .upcoming(_, let wasPreparing)) = rows[offset],
                   wasPreparing != true {
                    rows[offset] = .wallpaper(item, .upcoming(firstUpcomingReference, preparing: true))
                    if let index = dataSource.row(forItemIdentifier: firstUpcoming) {
                        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
                    }
                }
                if let selected, let index = dataSource.row(forItemIdentifier: selected),
                   !tableView(table, shouldSelectRow: index) {
                    table.deselectAll(nil)
                }
                return
            }
        }
        let goToUpcoming = previousRevision == nil
            || previousRevision?.playbackSource != session.snapshot.source
            || previousRevision?.sourceQuery != session.snapshot.sourceQuery
        let scrollOrigin = scroll.contentView.bounds.origin
        let restoringHistory = !goToUpcoming && scroll.showsHistory
        let previousSelection = goToUpcoming ? nil : itemIdentifier(at: table.selectedRow)
        let visibleRows = table.rows(in: table.visibleRect)
        let visibleRow = visibleRows.length > 0 ? visibleRows.location : -1
        let anchor = goToUpcoming ? nil : itemIdentifier(at: visibleRow)
        let anchorOffset = anchor == nil ? 0 : scrollOrigin.y - table.rect(ofRow: visibleRow).minY
        let resolverKey = ResolverRevision(catalog: catalog.revision, relationships: relationships.revision,
                                           resetEpoch: relationships.resetEpoch)
        if resolverRevision != resolverKey {
            resolver = try? WallpaperLibraryQuery.Resolver(catalog: catalog, relationships: relationships, scope: .allRowPositions)
            resolverRevision = resolverKey
        }
        let resolver = resolver
        let history = resolver.flatMap { index in
            try? WallpaperLibraryQuery.recentReferences(relationships, resolver: index).map(index.resolve)
        } ?? []
        sourceLabel.stringValue = workspace.playbackSourceTitle(for: session.snapshot.source)
            .map { String(localized: "From: \($0)") } ?? ""
        let references = sequence.upcomingReferences(mode: mode)
        let current = resolver.flatMap { try? $0.canonical(session.reference) } ?? session.reference
        let (nextRows, historyCount) = Self.queueRows(history: history, references: references, current: current,
                                                      pending: pendingReference, mode: mode, resolver: resolver)
        revision = nextRevision
        let previousIdentifiers = applyRows(nextRows, animatingAfter: anchor == nil ? nil : visibleRow)
        let selection = previousSelection.flatMap { dataSource.row(forItemIdentifier: $0) }
            .flatMap { tableView(table, shouldSelectRow: $0) ? $0 : nil }
        if table.selectedRow != (selection ?? -1) {
            if let selection {
                table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
        }
        table.layoutSubtreeIfNeeded()
        let upcomingOrigin = historyCount == 0 ? 0 : table.rect(ofRow: historyCount).minY
        upcomingExtent = table.rect(ofRow: table.numberOfRows - 1).maxY - upcomingOrigin
        let headerHeight: CGFloat = sourceLabel.stringValue.isEmpty ? 34 : 48
        if sectionHeight.constant != headerHeight {
            sectionHeight.constant = headerHeight
            layoutSubtreeIfNeeded()
        }
        updateBottomInset()
        let restoredAnchor: RowID?
        if let anchor, dataSource.row(forItemIdentifier: anchor) != nil {
            restoredAnchor = anchor
        } else if let anchor, let oldIndex = previousIdentifiers.firstIndex(of: anchor) {
            let history = isHistorySection(anchor)
            let next = previousIdentifiers[(oldIndex + 1)...].first {
                isHistorySection($0) == history && dataSource.row(forItemIdentifier: $0) != nil
            }
            let previous = previousIdentifiers[..<oldIndex].reversed().first {
                isHistorySection($0) == history && dataSource.row(forItemIdentifier: $0) != nil
            }
            restoredAnchor = next ?? previous
        } else {
            restoredAnchor = nil
        }
        let anchorRow = goToUpcoming ? nil : restoredAnchor.flatMap { dataSource.row(forItemIdentifier: $0) }
        let anchorOrigin = anchorRow.map { table.rect(ofRow: $0).minY + (anchor == nil ? 0 : anchorOffset) }
        let fallbackOrigin = restoringHistory ? scrollOrigin.y : upcomingOrigin + max(0, scrollOrigin.y - scroll.upcomingOrigin)
        scroll.position(upcomingOrigin: upcomingOrigin, restoring: goToUpcoming ? nil : anchorOrigin ?? fallbackOrigin,
                        inHistory: restoringHistory)
        updateSectionHeading(showsHistory: scroll.showsHistory)
    }

    private static func queueRows(history: [WallpaperContentItem], references: [WallpaperReference],
                                  current: WallpaperReference, pending: WallpaperReference?,
                                  mode: WallpaperPlaybackSequence.Mode,
                                  resolver: WallpaperLibraryQuery.Resolver?) -> ([Row], Int) {
        let past: [Row] = history.reversed().compactMap {
            $0.reference == current ? nil : .wallpaper($0, .history)
        }
        var next = past
        if let resolver, !references.isEmpty {
            // Without aliases each admitted reference contributes one row.
            if resolver.preservesSourceRows {
                next.reserveCapacity(past.count + references.count + (mode == .random ? 1 : 0))
            }
            do {
                for reference in references {
                    let item = try resolver.resolve(reference)
                    guard item.reference != current else { continue }
                    if mode == .random, next.count == past.count {
                        next.append(.message(String(localized: "Shuffle Candidates")))
                    }
                    next.append(.wallpaper(item, .upcoming(reference, preparing: reference == pending)))
                }
            } catch {
                // A bad alias invalidates the entire upcoming segment, not history.
                next = past
            }
        }
        if next.count == past.count {
            next.append(.message(mode == .loop ? String(localized: "Current Wallpaper Repeats")
                                              : String(localized: "No Upcoming Wallpapers")))
        }
        return (next, past.count)
    }

    private func applyRows(_ next: [Row], animatingAfter anchor: Int?) -> [RowID] {
        let nextIDs = next.indices.map { next[$0].id }
        let previousIDs = dataSource.snapshot().itemIdentifiers
        let sameOrder = nextIDs == previousIDs
        // Only animate a small visible update whose prefix cannot move the reading position.
        let animate = acceptsInput && window?.isVisible == true && table.bounds.width > 0
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && max(nextIDs.count, previousIDs.count) <= 32
            && anchor.map { index in
                nextIDs.prefix(index + 1).elementsEqual(previousIDs.prefix(index + 1))
            } == true
        var changed = IndexSet()
        var reusesOffsets = sameOrder && rows.count == next.count
        if reusesOffsets {
            for index in next.indices {
                guard rows[index].id == nextIDs[index] else {
                    reusesOffsets = false
                    changed.removeAll()
                    break
                }
                if rows[index] != next[index] { changed.insert(index) }
            }
        }
        if !reusesOffsets && (sameOrder || animate) {
            for index in next.indices {
                guard let offset = rowOffsets[nextIDs[index]], rows[offset] != next[index] else { continue }
                changed.insert(index)
            }
        }
        // Retain one contiguous copy of the cards. Offsets belong to this
        // generation, even while AppKit is still applying the new snapshot.
        if !reusesOffsets { rowOffsets = Dictionary(uniqueKeysWithValues: zip(nextIDs, next.indices)) }
        rows = next
        if sameOrder {
            if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0)) }
            return previousIDs
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, RowID>()
        snapshot.appendSections([0])
        snapshot.appendItems(nextIDs, toSection: 0)
        if animate && !changed.isEmpty { snapshot.reloadItems(changed.map { nextIDs[$0] }) }
        dataSource.apply(snapshot, animatingDifferences: animate)
        return previousIDs
    }

    private func queueRow(for id: RowID) -> Row? {
        rowOffsets[id].map { rows[$0] }
    }

    private func itemIdentifier(at index: Int) -> RowID? {
        index >= 0 ? dataSource.itemIdentifier(forRow: index) : nil
    }

    private func isHistorySection(_ identifier: RowID) -> Bool {
        if case .history = identifier { return true }
        return false
    }

    private func updateSectionHeading(showsHistory: Bool) {
        let hasSource = !sourceLabel.stringValue.isEmpty
        sectionTitle.stringValue = showsHistory ? String(localized: "Playback History") : String(localized: "Up Next")
        sourceLabel.isHidden = showsHistory || !hasSource
        sectionTitleTop.constant = hasSource ? (showsHistory ? 15 : 5) : 8
    }

    private func updateBottomInset() {
        let bottom = max(12, scroll.bounds.height - upcomingExtent)
        if scroll.contentInsets.bottom != bottom { scroll.contentInsets.bottom = bottom }
    }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        itemIdentifier(at: index).flatMap { queueRow(for: $0)?.height } ?? tableView.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        if let id = itemIdentifier(at: index), case .wallpaper(let item, let placement)? = queueRow(for: id) {
            return placement.isSelectable && item.capabilities.contains(.play)
        }
        return false
    }

    private func cell(for rowID: RowID, in tableView: NSTableView) -> NSView? {
        guard let value = queueRow(for: rowID) else { return nil }
        let id = NSUserInterfaceItemIdentifier("queue-row")
        let row = tableView.makeView(withIdentifier: id, owner: nil) as? WallpaperPlaybackQueueCell
            ?? WallpaperPlaybackQueueCell(identifier: id)
        switch value {
        case .message(let message):
            row.showMessage(message)
        case .wallpaper(let item, let placement):
            let status: String?
            switch placement {
            case .upcoming(_, preparing: true): status = String(localized: "Switching Wallpaper")
            default: status = nil
            }
            row.showWallpaper(item, status: status, load: loadArtwork)
        }
        return row
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        (rowView.view(atColumn: 0) as? WallpaperPlaybackQueueCell)?.cancelArtwork()
    }

    @objc private func playClicked() { play(at: table.clickedRow) }

    private func play(at index: Int) {
        guard acceptsInput, WallpaperLibrarySheetPresentation.permitsInput(in: window),
              let id = itemIdentifier(at: index),
              case .wallpaper(let item, let placement)? = queueRow(for: id), placement.isSelectable,
              item.capabilities.contains(.play),
              let session = manager.libraryPlaybackSequence.committed, session.ticket == revision?.ticket else { return }
        let reference: WallpaperReference
        if case .upcoming(let captured, _) = placement { reference = captured }
        else {
            let eligible = session.snapshot.entries.lazy.filter(\.isPlayable).map(\.reference)
            if eligible.contains(item.reference) || workspace.relationships.aliases.isEmpty { reference = item.reference }
            else {
                let identities = try? WallpaperLibraryQuery.canonicalReferences(Set(eligible), relationships: workspace.relationships)
                reference = eligible.first { identities?[$0] == item.reference } ?? item.reference
            }
        }
        guard manager.libraryPlaybackSequence.pending?.proposal.entry.reference != reference else { return }
        if session.snapshot.entries.contains(where: { $0.reference == reference && $0.isPlayable }) {
            workspace.play(reference, from: session.snapshot, cause: .manualNavigation)
        } else if placement == .history {
            workspace.requestSingle(item.reference)
        }
    }
}

/// One native document contains the history before the upcoming queue. The
/// upcoming boundary acts like a scroll edge until the user pulls past it.
@MainActor private final class WallpaperPlaybackQueueScrollView: NSScrollView {
    private let pullDistance: CGFloat
    var onSectionChange: ((Bool) -> Void)?
    private(set) var upcomingOrigin: CGFloat = 0
    private(set) var showsHistory = false
    private var permitsHistoryPull = true
    private var pullBeyondTop: CGFloat = 0
    private var pendingReturn: DispatchWorkItem?
    private var returnAnimation: UUID?

    init(pullDistance: CGFloat) {
        self.pullDistance = pullDistance
        super.init(frame: .zero)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateSection),
            name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleReturn),
            name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func scrollWheel(with event: NSEvent) {
        guard upcomingOrigin > 0 else { super.scrollWheel(with: event); return }
        let direct = event.momentumPhase.isEmpty
        let ending = !event.phase.intersection([.ended, .cancelled]).isEmpty
        permitsHistoryPull = direct && !ending
        defer { permitsHistoryPull = true }
        if permitsHistoryPull {
            cancelPull()
            // A short history can hit its physical top before the pull threshold.
            if !showsHistory, upcomingOrigin <= pullDistance {
                let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : verticalLineScroll)
                pullBeyondTop = max(0, pullBeyondTop + delta - max(0, contentView.bounds.minY))
            }
        }
        if !direct, !showsHistory, event.scrollingDeltaY > 0,
           contentView.bounds.minY - event.scrollingDeltaY < upcomingOrigin {
            if contentView.bounds.minY > upcomingOrigin { move(to: upcomingOrigin) }
        } else {
            super.scrollWheel(with: event)
        }
        updateSection()
        if ending || direct && event.phase.isEmpty { scheduleReturn() }
    }

    func position(upcomingOrigin: CGFloat, restoring previousOrigin: CGFloat?, inHistory: Bool) {
        cancelPull()
        pullBeyondTop = 0
        self.upcomingOrigin = upcomingOrigin
        setShowsHistory(inHistory)
        let acceptedPull = permitsHistoryPull
        permitsHistoryPull = false
        move(to: previousOrigin ?? upcomingOrigin)
        updateSection()
        permitsHistoryPull = acceptedPull
        scheduleReturn()
    }

    func showUpcoming() {
        cancelPull()
        pullBeyondTop = 0
        move(to: upcomingOrigin)
        setShowsHistory(false)
    }

    func resetViewport() {
        upcomingOrigin = 0
        showUpcoming()
    }

    private func move(to y: CGFloat) {
        let clip = contentView
        var target = clip.bounds
        target.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        reflectScrolledClipView(clip)
    }

    @objc private func updateSection() {
        let origin = contentView.bounds.minY
        if upcomingOrigin == 0 || origin >= upcomingOrigin - 0.5 {
            setShowsHistory(false)
        } else if permitsHistoryPull, returnAnimation == nil,
                  upcomingOrigin - origin > pullDistance || (origin <= 0.5 && upcomingOrigin + pullBeyondTop > pullDistance) {
            setShowsHistory(true)
        }
    }

    private func setShowsHistory(_ active: Bool) {
        guard showsHistory != active else { return }
        showsHistory = active
        onSectionChange?(active)
    }

    @objc private func scheduleReturn() {
        guard !showsHistory, upcomingOrigin > 0, contentView.bounds.minY < upcomingOrigin - 0.5 else { return }
        pendingReturn?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingReturn = nil
            self?.returnToUpcoming()
        }
        pendingReturn = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func returnToUpcoming() {
        pullBeyondTop = 0
        guard !showsHistory, contentView.bounds.minY < upcomingOrigin - 0.5 else { return }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            move(to: upcomingOrigin)
            return
        }
        let id = UUID()
        returnAnimation = id
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.21
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contentView.animator().setBoundsOrigin(NSPoint(x: contentView.bounds.minX, y: upcomingOrigin))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.returnAnimation == id else { return }
                self.returnAnimation = nil
                self.reflectScrolledClipView(self.contentView)
            }
        }
    }

    func cancelPull() {
        pendingReturn?.cancel()
        pendingReturn = nil
        guard returnAnimation != nil else { return }
        returnAnimation = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            contentView.animator().setBoundsOrigin(contentView.bounds.origin)
        }
    }
}

private final class WallpaperPlaybackQueueTable: NSTableView {
    var onReturn: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if selectedRow >= 0, event.keyCode == 36 || event.keyCode == 76 { onReturn?(selectedRow) }
        else { super.keyDown(with: event) }
    }
}

@MainActor private final class WallpaperPlaybackQueueCell: NSTableCellView {
    private let art = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let divider = NSBox()
    private var demand: WallpaperLibraryArtworkProvider.Cancellation?
    private var generation = 0

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        art.imageScaling = .scaleProportionallyUpOrDown
        art.wantsLayer = true
        art.layer?.cornerRadius = 6
        art.layer?.masksToBounds = true
        art.widthAnchor.constraint(equalToConstant: 34).isActive = true
        art.heightAnchor.constraint(equalTo: art.widthAnchor).isActive = true

        let labels = NSStackView(views: [name, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for label in [name, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        let row = NSStackView(views: [art, labels])
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(divider)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    isolated deinit { demand?() }

    func cancelArtwork() {
        generation += 1
        demand?()
        demand = nil
    }

    func showMessage(_ title: String) {
        cancelArtwork()
        art.image = nil
        art.isHidden = true
        divider.isHidden = true
        name.stringValue = title
        name.textColor = .secondaryLabelColor
        name.font = .systemFont(ofSize: 12)
        detail.isHidden = true
        toolTip = title
    }

    func showWallpaper(_ item: WallpaperContentItem, status: String?,
                       load: WallpaperLibraryArtworkProvider.Loader) {
        cancelArtwork()
        art.isHidden = false
        divider.isHidden = false
        art.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        let captured = generation
        demand = load(item) { [weak self] image in
            guard let self, self.generation == captured, let image else { return }
            self.art.image = image
        }
        name.stringValue = item.title
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.textColor = .labelColor
        detail.stringValue = status ?? item.kind.wallpaperTypeTitle
        detail.isHidden = false
        toolTip = item.title
    }
}
