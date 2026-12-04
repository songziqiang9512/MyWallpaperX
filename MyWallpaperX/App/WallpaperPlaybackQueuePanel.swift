import AppKit

/// A view of the committed source and the existing Recently Used collection.
@MainActor final class WallpaperPlaybackQueuePanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let preferredWidth: CGFloat = 270
    // Full playback controls and the dock's 18 pt margins fit in the remaining area.
    private static let minimumPlaybackArea: CGFloat = 416
    private enum Section: Equatable { case history, upcoming }
    private enum RowID: Equatable {
        case heading(Section), history(WallpaperReference), current(WallpaperReference), upcoming(WallpaperReference), message
    }

    private enum Row {
        case heading(Section, String?)
        case wallpaper(WallpaperContentItem, Placement)
        case message(String)

        var id: RowID {
            switch self {
            case .heading(let section, _): return .heading(section)
            case .wallpaper(let item, .history): return .history(item.reference)
            case .wallpaper(let item, .current): return .current(item.reference)
            case .wallpaper(_, .upcoming(let reference, _)): return .upcoming(reference)
            case .message: return .message
            }
        }
    }

    private enum Placement: Equatable {
        case history, current
        case upcoming(WallpaperReference, preparing: Bool)

        var isSelectable: Bool {
            switch self {
            case .current, .upcoming(_, preparing: true): false
            case .history, .upcoming: true
            }
        }
    }

    private struct Revision: Equatable {
        let ticket: PlaybackSwitchTicket
        let pending: PlaybackSwitchTicket?
        let source: UInt64
        let catalog: UInt64
        let relationships: Int64
        let mode: WallpaperPlaybackSequence.Mode
    }

    var onClose: ((Bool) -> Void)?
    var onOcclusionChange: ((CGFloat) -> Void)?
    private(set) var isOpen = false
    private var acceptsInput = false
    private var reveal: CGFloat = 0
    private var slide: (start: CGFloat, time: CFTimeInterval, duration: CFTimeInterval)?
    private var slideClock: CADisplayLink?
    private let manager: WallpaperManager
    private let workspace: WallpaperLibraryWorkspace
    private let loadArtwork: WallpaperLibraryArtworkProvider.Loader
    private let backdrop = NSVisualEffectView()
    private let lightTint = NSView()
    private let scroll = NSScrollView()
    private let table = WallpaperPlaybackQueueTable()
    private let close = StatusBarPanelSymbolButton(symbol: "xmark", help: String(localized: "Close"), size: 12)
    private var rows: [Row] = []
    private var revision: Revision?
    private var isPlaybackPaused = false
    private var upcomingExtent: CGFloat = 0

    init(manager: WallpaperManager, workspace: WallpaperLibraryWorkspace, artwork: @escaping WallpaperLibraryArtworkProvider.Loader) {
        self.manager = manager
        self.workspace = workspace
        self.loadArtwork = artwork
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityLabel(String(localized: "Playback Queue"))

        backdrop.material = .sidebar
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        lightTint.frame = backdrop.bounds
        lightTint.autoresizingMask = [.width, .height]
        lightTint.wantsLayer = true
        lightTint.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        backdrop.addSubview(lightTint)
        addSubview(backdrop)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()

        let heading = NSTextField(labelWithString: String(localized: "Playback Queue"))
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let header = NSStackView(views: [heading, NSView(), close])
        header.alignment = .centerY
        header.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 8)
        close.widthAnchor.constraint(equalToConstant: 32).isActive = true
        close.heightAnchor.constraint(equalTo: close.widthAnchor).isActive = true
        close.target = self
        close.action = #selector(dismiss)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("wallpaper"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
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
        scroll.documentView = table
        let divider = NSBox()
        divider.boxType = .separator
        let body = NSStackView(views: [header, divider, scroll])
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
            header.heightAnchor.constraint(equalToConstant: 38),
            body.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), body.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor), body.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 1)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    @objc private func updateMaterial() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        backdrop.alphaValue = opaque ? 1 : 0.96
        lightTint.isHidden = opaque || effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .aqua
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return acceptsInput ? hit : self
    }

    override func cancelOperation(_ sender: Any?) { onClose?(true) }

    override func layout() {
        super.layout()
        if isOpen { updateBottomInset() }
    }

    @objc private func dismiss() { onClose?(NSApp.currentEvent?.type == .keyDown) }

    func setOpen(_ open: Bool, animated: Bool) {
        guard superview != nil, open != isOpen || (!animated && slide != nil) else { return }
        isOpen = open
        acceptsInput = false
        if open {
            placePanel()
            isHidden = false
            layoutSubtreeIfNeeded()
            synchronize()
            window?.makeFirstResponder(table)
        }
        let target: CGFloat = open ? 1 : 0
        guard animated, window != nil, reveal != target, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            settleTransition()
            return
        }
        slide = (reveal, CACurrentMediaTime(), max(0.06, 0.26 * Double(abs(target - reveal))))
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
        let width = min(Self.preferredWidth, max(0, bounds.width - Self.minimumPlaybackArea))
        let visible = width * reveal
        let next = NSRect(x: bounds.maxX - visible, y: bounds.minY, width: width, height: bounds.height)
        let edgeChanged = frame.minX != next.minX || frame.maxX != next.maxX
        if frame != next { frame = next }
        if edgeChanged { onOcclusionChange?(visible) }
    }

    private func settleTransition() {
        slideClock?.invalidate()
        slideClock = nil
        slide = nil
        reveal = isOpen ? 1 : 0
        placePanel()
        acceptsInput = isOpen
        guard !isOpen else { return }
        isHidden = true
        revision = nil
        rows.removeAll()
        table.reloadData()
    }

    func synchronize() {
        guard isOpen, let session = manager.libraryPlaybackSequence.committed,
              session.ticket == manager.playbackSwitch.committed?.ticket else { return }
        let sequence = manager.libraryPlaybackSequence
        let mode = manager.librarySequenceMode
        let catalog = workspace.catalog.catalog
        let relationships = workspace.relationships
        let nextRevision = Revision(ticket: session.ticket, pending: sequence.pending?.ticket,
                                    source: session.snapshot.revision, catalog: catalog.revision,
                                    relationships: relationships.revision, mode: mode)
        let paused = PlaybackCommandMultiplexer.shared.isPlaybackPaused
        let pauseChanged = isPlaybackPaused != paused
        isPlaybackPaused = paused
        guard revision != nextRevision else {
            if pauseChanged, let index = rows.firstIndex(where: {
                if case .wallpaper(_, .current) = $0 { return true }
                return false
            }),
               let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? WallpaperPlaybackQueueCell {
                cell.setStatus(currentStatus)
            }
            return
        }
        let goToUpcoming = revision?.ticket != session.ticket
        let scrollOrigin = scroll.contentView.bounds.origin
        let previousSelection = goToUpcoming ? nil : rowID(at: table.selectedRow)
        let visibleRow = table.row(at: NSPoint(x: 0, y: max(0, scrollOrigin.y)))
        let anchor = goToUpcoming ? nil : rowID(at: visibleRow)
        let anchorOffset = anchor == nil ? 0 : scrollOrigin.y - table.rect(ofRow: visibleRow).minY
        let resolver = try? WallpaperLibraryQuery.Resolver(catalog: catalog, relationships: relationships)
        let history = resolver.flatMap { index in
            try? WallpaperLibraryQuery.recentReferences(relationships, resolver: index).map(index.resolve)
        } ?? []
        let sourceTitle: String?
        switch session.snapshot.source {
        case .page(.playlist(let id)):
            sourceTitle = WallpaperLibraryPage.playlist(id).title(playlistName: relationships.playlists.first { $0.id == id }?.name)
        case .page(let page): sourceTitle = page.title()
        case .global: sourceTitle = String(localized: "Library")
        case .single: sourceTitle = nil
        }
        let references = [session.reference] + sequence.upcomingReferences(mode: mode)
        let playingAndNext = resolver.flatMap { try? references.map($0.resolve) } ?? []
        let current = playingAndNext.first
        let historyItems = history.reversed().filter { $0.reference != current?.reference }
        table.deselectAll(nil)
        rows = []
        if !historyItems.isEmpty {
            rows.append(.heading(.history, nil))
            rows += historyItems.map { .wallpaper($0, .history) }
        }
        let upcoming = rows.count
        rows.append(.heading(.upcoming, sourceTitle))
        if let current { rows.append(.wallpaper(current, .current)) }
        if playingAndNext.count <= 1 {
            rows.append(.message(mode == .loop ? String(localized: "Current Wallpaper Repeats")
                                               : String(localized: "No Upcoming Wallpapers")))
        } else {
            if mode == .random { rows.append(.message(String(localized: "Shuffle Candidates"))) }
            rows += zip(references.dropFirst(), playingAndNext.dropFirst()).map { reference, item in
                .wallpaper(item, .upcoming(reference, preparing: reference == sequence.pending?.proposal.entry.reference))
            }
        }
        revision = nextRevision
        table.reloadData()
        if let previousSelection, let index = rows.firstIndex(where: { $0.id == previousSelection }),
           tableView(table, shouldSelectRow: index) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        table.layoutSubtreeIfNeeded()
        let upcomingOrigin = table.rect(ofRow: upcoming).minY
        upcomingExtent = table.rect(ofRow: rows.count - 1).maxY - upcomingOrigin
        updateBottomInset()
        let anchorOrigin = anchor.flatMap { id in rows.firstIndex { $0.id == id } }
            .map { table.rect(ofRow: $0).minY + anchorOffset }
        let clip = scroll.contentView
        var viewport = clip.bounds
        viewport.origin.y = goToUpcoming ? upcomingOrigin : anchorOrigin ?? scrollOrigin.y
        clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func rowID(at index: Int) -> RowID? {
        rows.indices.contains(index) ? rows[index].id : nil
    }

    private var currentStatus: String {
        isPlaybackPaused ? String(localized: "Paused") : String(localized: "Now Playing")
    }

    private func updateBottomInset() {
        let bottom = max(82, scroll.bounds.height - upcomingExtent)
        if scroll.contentInsets.bottom != bottom { scroll.contentInsets.bottom = bottom }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        switch rows[index] {
        case .heading(_, let subtitle): return subtitle == nil ? 40 : 51
        case .wallpaper: return 46
        case .message: return 33
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        if case .wallpaper(let item, let placement) = rows[index] {
            return placement.isSelectable && item.capabilities.contains(.play)
        }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("queue-row")
        let row = tableView.makeView(withIdentifier: id, owner: nil) as? WallpaperPlaybackQueueCell
            ?? WallpaperPlaybackQueueCell(identifier: id)
        switch rows[index] {
        case .heading(let section, let subtitle):
            row.showText(section == .history ? String(localized: "Playback History") : String(localized: "Up Next"),
                         subtitle: subtitle, section: true)
        case .message(let message):
            row.showText(message, subtitle: nil, section: false)
        case .wallpaper(let item, let placement):
            let status: String?
            switch placement {
            case .current: status = currentStatus
            case .upcoming(_, preparing: true): status = String(localized: "Switching Wallpaper")
            default: status = nil
            }
            row.showWallpaper(item, current: placement == .current, status: status, load: loadArtwork)
        }
        return row
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        (rowView.view(atColumn: 0) as? WallpaperPlaybackQueueCell)?.cancelArtwork()
    }

    @objc private func playClicked() { play(at: table.clickedRow) }

    private func play(at index: Int) {
        guard acceptsInput, WallpaperLibrarySheetPresentation.permitsInput(in: window),
              rows.indices.contains(index),
              case .wallpaper(let item, let placement) = rows[index], placement.isSelectable,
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
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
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

    func showText(_ title: String, subtitle: String?, section: Bool) {
        cancelArtwork()
        art.image = nil
        art.isHidden = true
        divider.isHidden = true
        name.stringValue = title
        name.textColor = section ? .labelColor : .secondaryLabelColor
        name.font = .systemFont(ofSize: section ? 15 : 12, weight: section ? .semibold : .regular)
        detail.stringValue = subtitle ?? ""
        detail.isHidden = subtitle == nil
        toolTip = subtitle ?? title
    }

    func showWallpaper(_ item: WallpaperContentItem, current: Bool, status: String?,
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
        name.font = .systemFont(ofSize: 13, weight: current ? .semibold : .medium)
        name.textColor = current ? .controlAccentColor : .labelColor
        let kind: String
        switch item.kind {
        case .video: kind = String(localized: "Video Wallpaper")
        case .image: kind = String(localized: "Static Wallpaper")
        case .web: kind = String(localized: "Web Wallpaper")
        case .scene: kind = String(localized: "Scene Wallpaper")
        case .unknown: kind = String(localized: "Unknown Type")
        }
        setStatus(status ?? kind)
        toolTip = item.title
    }

    func setStatus(_ value: String) {
        detail.stringValue = value
        detail.isHidden = false
    }
}
