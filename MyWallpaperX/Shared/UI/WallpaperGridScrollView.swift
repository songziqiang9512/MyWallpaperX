import AppKit

/// Cards keep their existing click, selection and playback owners. Only hover
/// presentation yields while the user moves the grid beneath the pointer.
protocol WallpaperGridHoverItem: NSCollectionViewItem {
    func refreshGridHover(isScrolling: Bool)
}

/// The existing grid scroll phase owns suppression. Removing the tracking area
/// also removes AppKit's hover bookkeeping, rather than only ignoring callbacks.
/// Collection selection, button hits, menus and keyboard input stay untouched.
final class WallpaperGridHoverTracking {
    private weak var trackedView: NSView?
    private var area: NSTrackingArea?

    func update(in view: NSView, owner: NSResponder, isScrolling: Bool? = nil) {
        if isScrolling ?? view.isGridHoverSuppressed {
            detach()
            return
        }
        guard trackedView !== view || area == nil else { return }
        detach()
        let next = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: owner, userInfo: nil)
        trackedView = view
        area = next
        view.addTrackingArea(next)
    }

    private func detach() {
        if let area { trackedView?.removeTrackingArea(area) }
        area = nil
        trackedView = nil
    }
}

@MainActor protocol WallpaperGridScrollHost: AnyObject {
    /// Zero marks a direct gesture boundary, not an elastic-only change.
    var onDirectGridScroll: ((WallpaperGridScrollView, CGFloat, TimeInterval) -> Void)? { get }
}

final class WallpaperGridScrollView: NSScrollView {
    // The wheel override observes phases and forwards the original event.
    // Keep AppKit's responsive scrolling, which overrides otherwise opt out of.
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    private(set) var isGridScrolling = false
    private var contextMenuPointer: NSPoint?
    var isTrackingContextMenu: Bool { contextMenuPointer != nil }
    var contextMenuPointerLocation: NSPoint? { contextMenuPointer }
    /// Sources own the request; this scroll view only owns the native control.
    var onRefresh: (() -> Void)? { didSet { updateRefreshController() } }
    /// Existing page/source facts only; this view neither counts nor queries.
    var pullCountText: String? {
        didSet {
            guard pullCountText != oldValue else { return }
            pullCountLabel.stringValue = pullCountText ?? ""
            setAccessibilityHelp(pullCountText)
            updatePullCount()
        }
    }
    var permitsPullCountInput: (() -> Bool)?
    private let pullCountLabel = WallpaperGridPullCountLabel(labelWithString: "")
    /// AppKit's overlapping toolbar owns these insets. A flipped document's
    /// true top can have a negative native clip origin.
    var gridDocumentTopY: CGFloat { -contentInsets.top }
    var isGridAtTop: Bool { contentView.bounds.minY <= gridDocumentTopY + 0.5 }
    var gridViewportRect: NSRect {
        guard let documentView else { return .zero }
        let rect = contentView.convert(contentView.bounds, to: documentView)
        let insets = contentInsets
        return NSRect(x: rect.minX + insets.left, y: rect.minY + insets.top,
            width: max(0, rect.width - insets.left - insets.right),
            height: max(0, rect.height - insets.top - insets.bottom))
    }
    /// Consumers persist the settled native viewport using this existing
    /// scroll-phase owner, rather than serializing preferences on every pixel.
    var onScrollSettled: (() -> Void)?
    private var wheelEndWork: DispatchWorkItem?
    private var directWheel: (origin: CGFloat, time: TimeInterval)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observeLiveScroll()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeLiveScroll()
    }

    deinit { wheelEndWork?.cancel() }

    func beginContextMenu(at point: NSPoint) {
        guard !isTrackingContextMenu, window != nil else { return }
        contextMenuPointer = point
        wheelEndWork?.cancel()
        wheelEndWork = nil
        // A native context gesture replaces the preceding scroll gesture. Its
        // modal loop may consume the wheel end; settle the existing owner now.
        if isGridScrolling { setScrolling(false) }
        else { resampleVisibleHover() }
    }

    func endContextMenu() {
        let wasTracking = isTrackingContextMenu
        contextMenuPointer = nil
        guard wasTracking, !isGridScrolling, window != nil else { return }
        resampleVisibleHover()
    }

    private func updateRefreshController() {
        // The symbol is absent from the Xcode 26 SDK even on a newer runtime.
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            guard onRefresh != nil else {
                refreshController?.endRefreshing()
                refreshController = nil
                return
            }
            guard refreshController == nil else { return }
            let controller = NSRefreshController()
            controller.target = self
            controller.action = #selector(handleRefresh)
            refreshController = controller
        }
        #endif
    }

    /// A source's real terminal fact ends a native pull. Ordinary loading does
    /// not start a second refresh presentation or store another loading flag.
    func applyRefreshLoading(_ isLoading: Bool) {
        guard !isLoading else { return }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { refreshController?.endRefreshing() }
        #endif
    }

    @objc private func handleRefresh() {
        guard permitsPullCountInput?() != false, let onRefresh else {
            applyRefreshLoading(false)
            return
        }
        onRefresh()
    }

    private func observeLiveScroll() {
        verticalScrollElasticity = .allowed
        pullCountLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pullCountLabel.textColor = .secondaryLabelColor
        pullCountLabel.alignment = .center
        pullCountLabel.lineBreakMode = .byTruncatingTail
        pullCountLabel.isHidden = true
        pullCountLabel.setAccessibilityElement(false)
        addSubview(pullCountLabel)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updatePullCount),
            name: NSView.boundsDidChangeNotification, object: contentView)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowInputChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted),
            name: NSScrollView.willStartLiveScrollNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded),
            name: NSScrollView.didEndLiveScrollNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(reportDirectVerticalMotion),
            name: NSScrollView.didLiveScrollNotification, object: self)
    }

    @objc private func windowInputChanged(_ notification: Notification) {
        guard let changed = notification.object as? NSWindow, changed === window else { return }
        updatePullCount()
        resampleVisibleHover()
    }

    @objc private func liveScrollStarted() {
        wheelEndWork?.cancel()
        wheelEndWork = nil
        setScrolling(true)
    }

    @objc private func liveScrollEnded() {
        scheduleScrollEnd()
    }

    private var scrollAnimation: UUID?
    var isAnimatingScroll: Bool { scrollAnimation != nil }

    /// Content growth during pagination can turn a bottom rubber-band offset
    /// into a valid deeper scroll position. Keep the pre-growth bottom edge.
    func clampOverscrollToOldBottom(oldDocumentHeight: CGFloat, oldViewportHeight: CGFloat, oldOriginY: CGFloat) {
        guard !isAnimatingScroll, contentView.bounds.height > 0 else { return }
        let oldBottom = max(gridDocumentTopY, oldDocumentHeight - oldViewportHeight + contentInsets.bottom)
        guard oldOriginY >= oldBottom - 1, contentView.bounds.origin.y > oldBottom + 1 else { return }
        contentView.setBoundsOrigin(NSPoint(x: contentView.bounds.origin.x, y: oldBottom))
        reflectScrolledClipView(contentView)
    }

    func scrollGridToTop(animated: Bool = true, settled: @escaping () -> Void = {}) {
        scrollGrid(to: NSPoint(x: 0, y: gridDocumentTopY),
                   animated: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, settled: settled)
    }

    func scrollGrid(to origin: NSPoint, animated: Bool, settled: @escaping () -> Void) {
        cancelAnimatedScroll()
        guard contentView.bounds.origin != origin else { settled(); return }
        if animated {
            let id = UUID()
            scrollAnimation = id
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                contentView.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.scrollAnimation == id else { return }
                    self.scrollAnimation = nil
                    self.reflectScrolledClipView(self.contentView)
                    settled()
                }
            }
        } else {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
            settled()
        }
    }

    func cancelAnimatedScroll() {
        guard scrollAnimation != nil else { return }
        scrollAnimation = nil
        // A direct scroll(to:) leaves AppKit's old bounds animation running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            contentView.animator().setBoundsOrigin(contentView.bounds.origin)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard permitsPullCountInput?() != false else { pullCountLabel.isHidden = true; return }
        cancelAnimatedScroll()
        // Also cancel the finger-end settlement when momentum starts. There
        // must be no transient hover/GIF restart between those two phases.
        wheelEndWork?.cancel()
        wheelEndWork = nil
        setScrolling(true)
        let observer = event.momentumPhase.isEmpty ? directScrollObserver : nil
        if event.phase.contains(.began) { observer?(self, 0, event.timestamp) }
        let ending = !event.phase.intersection([.ended, .cancelled]).isEmpty
        directWheel = observer != nil && !ending && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
            ? (clampedVerticalOrigin, event.timestamp) : nil
        super.scrollWheel(with: event)
        // A plain wheel can move in this call. Responsive scrolling can move
        // later and calls the same observer with the remaining displacement.
        if directWheel != nil { reportDirectVerticalMotion() }
        if ending { observer?(self, 0, event.timestamp) }
        if (event.phase.isEmpty && event.momentumPhase.isEmpty)
            || !event.phase.intersection([.ended, .cancelled]).isEmpty
            || !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty {
            scheduleScrollEnd()
        }
    }

    @objc private func reportDirectVerticalMotion() {
        guard let wheel = directWheel, let observer = directScrollObserver else { return }
        let origin = clampedVerticalOrigin
        guard origin != wheel.origin else { return }
        directWheel = (origin, wheel.time)
        observer(self, (origin - wheel.origin) * (contentView.isFlipped ? 1 : -1), wheel.time)
    }

    private var directScrollObserver: ((WallpaperGridScrollView, CGFloat, TimeInterval) -> Void)? {
        var ancestor = superview
        while let view = ancestor {
            if let host = view as? WallpaperGridScrollHost { return host.onDirectGridScroll }
            ancestor = view.superview
        }
        return nil
    }

    private var clampedVerticalOrigin: CGFloat {
        let lower = -(contentView.isFlipped ? contentInsets.top : contentInsets.bottom)
        let upper = max(lower, (documentView?.frame.maxY ?? 0) - contentView.bounds.height
                        + (contentView.isFlipped ? contentInsets.bottom : contentInsets.top))
        return min(upper, max(lower, contentView.bounds.minY))
    }

    private func scheduleScrollEnd() {
        wheelEndWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.wheelEndWork = nil
            self?.setScrolling(false)
        }
        wheelEndWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelAnimatedScroll()
            endContextMenu()
            wheelEndWork?.cancel()
            wheelEndWork = nil
            setScrolling(false)
        }
        updatePullCount()
    }

    override func layout() {
        super.layout()
        updatePullCount()
    }

    @objc private func updatePullCount() {
        let gap = gridDocumentTopY - contentView.bounds.minY
        guard isGridScrolling, gap >= 24, let text = pullCountText, !text.isEmpty,
              permitsPullCountInput?() != false, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else {
            pullCountLabel.isHidden = true
            return
        }
        let clip = convert(contentView.bounds, from: contentView)
        let height = pullCountLabel.intrinsicContentSize.height
        let top = isFlipped ? clip.minY + contentInsets.top : clip.maxY - contentInsets.top
        let middle = top + (isFlipped ? gap * 0.5 : -gap * 0.5)
        pullCountLabel.frame = NSRect(x: clip.minX + contentInsets.left + 8, y: middle - height * 0.5,
            width: max(0, clip.width - contentInsets.left - contentInsets.right - 16), height: height)
        pullCountLabel.isHidden = false
    }

    /// Retain AppKit's first item for a tie. Each caller maps that exact slot,
    /// including its own missing or synthetic item, against its current page.
    func gridScrollAnchor(in collection: NSCollectionView, layout: NSCollectionViewLayout) -> (path: IndexPath, offset: CGFloat)? {
        let viewport = gridViewportRect
        let attributes = layout.layoutAttributesForElements(in: collection.visibleRect.intersection(viewport))
        let candidates = attributes.lazy.compactMap { item -> (path: IndexPath, frame: NSRect)? in
            guard item.representedElementCategory == .item, let path = item.indexPath else { return nil }
            return (path, item.frame)
        }
        func precedes(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
            lhs.minY == rhs.minY ? lhs.minX < rhs.minX : lhs.minY < rhs.minY
        }
        var first: (path: IndexPath, frame: NSRect)?
        for candidate in candidates {
            if candidate.frame.minX.isNaN || candidate.frame.minY.isNaN {
                // An unordered custom layout coordinate has no minimum.
                return candidates.sorted { precedes($0.frame, $1.frame) }.first.map { ($0.path, $0.frame.minY - viewport.minY) }
            }
            if first.map({ precedes(candidate.frame, $0.frame) }) != false { first = candidate }
        }
        return first.map { ($0.path, $0.frame.minY - viewport.minY) }
    }

    // Display demand includes toolbar underlap; the safe interaction rect does not.
    func gridItemIndices(in collectionView: NSCollectionView, viewport: NSRect? = nil, itemCount: Int) -> [Int] {
        let rect = viewport ?? collectionView.visibleRect
        guard !rect.isEmpty, let layout = collectionView.collectionViewLayout else { return [] }
        return layout.layoutAttributesForElements(in: rect).compactMap { attribute -> Int? in
            guard attribute.representedElementCategory == .item, attribute.frame.intersects(rect),
                  let path = attribute.indexPath, path.section == 0, (0..<itemCount).contains(path.item) else { return nil }
            return path.item
        }.sorted()
    }

    func gridPredictedItemIndices(in collectionView: NSCollectionView, deltaY: CGFloat, itemCount: Int) -> [Int] {
        let predictedBounds = contentView.constrainBoundsRect(contentView.bounds.offsetBy(dx: 0, dy: deltaY))
        let viewport = collectionView.convert(predictedBounds, from: contentView).intersection(collectionView.bounds)
        return gridItemIndices(in: collectionView, viewport: viewport, itemCount: itemCount)
    }

    func gridThumbnailRequest(coverSide: CGFloat) -> ThumbnailRequest {
        let pixels = (documentView ?? self).convertToBacking(NSSize(width: coverSide, height: coverSide))
        let side = min(4096, Int(ceil(max(pixels.width, pixels.height) / 64)) * 64)
        return ThumbnailRequest(width: side, height: side, mode: .fill)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // A window can move to a Retina screen without changing card sizes.
        // Image consumers must get a chance to request the required pixel tier.
        (documentView as? NSCollectionView)?.visibleItems().forEach { $0.view.needsLayout = true }
    }

    private func setScrolling(_ scrolling: Bool) {
        guard isGridScrolling != scrolling else { return }
        isGridScrolling = scrolling
        if !scrolling { directWheel = nil }
        updatePullCount()
        resampleVisibleHover()
        if !scrolling { onScrollSettled?() }
    }

    fileprivate func resampleVisibleHover() {
        for case let item as WallpaperGridHoverItem in (documentView as? NSCollectionView)?.visibleItems() ?? [] {
            item.refreshGridHover(isScrolling: isGridScrolling)
        }
    }
}

private final class WallpaperGridPullCountLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSView {
    /// A visual-only transform around the cover centre; collection layout and
    /// pointer sampling remain with their existing owners.
    func applyGridHoverScale(_ hovered: Bool, animated: Bool) {
        guard let layer else { return }
        let menuPoint = (enclosingScrollView as? WallpaperGridScrollView)?.contextMenuPointerLocation
        let keepMenuScale = menuPoint.map { bounds.intersection(gridVisibleRect).contains(convert($0, from: nil)) } == true
        let hovered = hovered || keepMenuScale
        let moving = isGridHoverSuppressed
        let reduced = hovered && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scale: CGFloat = hovered && !moving && !reduced ? 1.025 : 1
        let target = CATransform3DMakeAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: (1 - scale) * bounds.width * (0.5 - layer.anchorPoint.x),
            ty: (1 - scale) * bounds.height * (0.5 - layer.anchorPoint.y)))
        let key = "wallpaper.card.hover.scale"
        let animate = animated && !moving && !reduced
        guard !CATransform3DEqualToTransform(layer.transform, target) else {
            if !animate, scale == 1 { layer.removeAnimation(forKey: key) }
            return
        }
        let previous = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.transform = target
        CATransaction.commit()
        if animate {
            let transition = CABasicAnimation(keyPath: "transform")
            transition.fromValue = NSValue(caTransform3D: previous)
            transition.toValue = NSValue(caTransform3D: target)
            transition.duration = hovered ? 0.18 : 0.16
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(transition, forKey: key)
        } else { layer.removeAnimation(forKey: key) }
    }

    var gridVisibleRect: NSRect {
        guard let scroll = enclosingScrollView as? WallpaperGridScrollView,
              let document = scroll.documentView else { return visibleRect }
        return visibleRect.intersection(convert(scroll.gridViewportRect, from: document))
    }

    var isGridHoverSuppressed: Bool {
        (enclosingScrollView as? WallpaperGridScrollView)?.isGridScrolling == true
    }

    var isGridPointerInside: Bool {
        guard let window else { return false }
        return isGridPointerInside(at: window.mouseLocationOutsideOfEventStream)
    }

    func isGridPointerInside(at windowPoint: NSPoint) -> Bool {
        guard !isGridHoverSuppressed, !isHiddenOrHasHiddenAncestor,
              bounds.intersection(gridVisibleRect).contains(convert(windowPoint, from: nil)),
              let hit = libraryHoverHit(at: windowPoint) else { return false }
        // Some source grids keep decorative clicks on the collection itself.
        let document = (enclosingScrollView as? WallpaperGridScrollView)?.documentView
        return hit === self || hit.isDescendant(of: self) || hit === document
    }

    /// Tracking rectangles can overlap even when only one view owns the pointer.
    func libraryHoverHit(at windowPoint: NSPoint) -> NSView? {
        guard NSApp.isActive, let window, window.isKeyWindow, window.isVisible, !window.isMiniaturized,
              window.attachedSheet == nil, NSApp.modalWindow == nil, let content = window.contentView else { return nil }
        return content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint)
    }

    func refreshLibraryGridHover() {
        guard !isHidden else { return }
        if let grid = self as? WallpaperGridScrollView { grid.resampleVisibleHover() }
        else { subviews.forEach { $0.refreshLibraryGridHover() } }
    }
}
