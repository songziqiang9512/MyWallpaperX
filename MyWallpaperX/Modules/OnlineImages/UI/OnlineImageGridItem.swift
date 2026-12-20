import AppKit

/// Both image sources use the existing card metrics, bar, hover tracking and thumbnail owners.
final class OnlineImageGridItem: WallpaperCardCollectionViewItem, WallpaperGridHoverItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OnlineImageGridItem")
    private let surface = AppearanceAwareContainerView()
    private let thumbnail = NSImageView()
    private let placeholder = NSTextField(labelWithString: "")
    private let outline = NSView()
    private var bar: WallpaperCardControlsView?
    private var originalPreviewOverlay: NSView?
    private var originalPreviewSpinner: NSProgressIndicator?
    private var originalPreviewLoading = false
    private let badge = NSView()
    private let badgeIcon = WallpaperLibraryControlStyle.selectionCheckmark()
    private let hover = WallpaperGridHoverTracking()
    private let localThumbnails = SILThumbnailProvider()
    private var content: WallpaperContentItem?
    private var request: OnlineImageThumbnailRequest?
    private var visible = false, hovering = false, selecting = false, playing = false, busy = false
    private var cardSelected = false, switching = false
    private var fraction: Double?
    private var onPrimary: (() -> Void)?
    private var onInspect: (() -> Void)?
    private var barVisibilityRevision: UInt64 = 0
    private var lastLayoutSize: NSSize?
    private var lastChrome: Chrome?
    private struct Chrome: Equatable {
        let dark: Bool
        let hovered: Bool
        let selected: Bool
        let selecting: Bool
    }
    private var task: Task<Void, Never>?
    private var cancellation: ThumbnailCacheRequestCancellation?
    private var requestID = UUID()
    private var thumbnailRequestFinished = false
    private var thumbnailRequest: ThumbnailRequest?
    private var hasFailed = false
    private var refreshToken: UUID?
    var reference: WallpaperReference? { content?.providerReference }

    deinit { task?.cancel(); cancellation?.cancel() }

    override func loadView() {
        view = WallpaperCardInteractionView()
        view.clipsToBounds = false
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 14; surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 0.8
        outline.wantsLayer = true
        outline.layer?.cornerRadius = 14; outline.layer?.masksToBounds = true
        outline.layer?.backgroundColor = NSColor.clear.cgColor
        outline.alphaValue = 0
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        imageView = thumbnail
        WallpaperLibraryControlStyle.thumbnailPlaceholder(placeholder)
        badge.wantsLayer = true; badge.layer?.cornerRadius = 12
        badge.addSubview(badgeIcon)
        view.addSubview(surface)
        [thumbnail, placeholder, outline, badge].forEach(surface.addSubview)
        surface.appearanceDidChangeHandler = { [weak self] in
            self?.lastChrome = nil; self?.updateAppearance()
        }
        updateAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setOriginalPreviewLoading(false)
        retireRequest(); content = nil; request = nil; thumbnailRequestFinished = false; thumbnailRequest = nil; hasFailed = false
        thumbnail.image = nil; visible = false; hovering = false
        cardSelected = false; selecting = false; switching = false; playing = false; busy = false
        onPrimary = nil; onInspect = nil
        bar?.onPlay = nil; bar?.onInspect = nil
        bar?.detailButton.isEnabled = false; bar?.playButton.isEnabled = false
        fraction = nil; lastLayoutSize = nil; lastChrome = nil
        barVisibilityRevision &+= 1
        bar?.setActive(false)
        bar?.glass.setProgressAnimationVisible(false); bar?.removeFromSuperview()
        updateAppearance()
    }

    func configure(content: WallpaperContentItem, request: OnlineImageThumbnailRequest?, selected: Bool, selecting: Bool,
                   playing: Bool, switching: Bool = false, busy: Bool = false, fraction: Double? = nil, refreshToken: UUID? = nil, thumbnailRequest: ThumbnailRequest? = nil,
                   onPrimary: (() -> Void)?, onInspect: (() -> Void)?) {
        loadViewIfNeeded()
        let changed = self.content?.providerReference != content.providerReference
            || self.content?.metadata.resourceRevision != content.metadata.resourceRevision
            || self.content?.locator.path != content.locator.path || self.request?.cacheURL != request?.cacheURL
        let mustClear = self.content?.providerReference != content.providerReference
            || self.request?.cacheURL != request?.cacheURL && self.request?.scopeID != request?.scopeID
        let resized = self.thumbnailRequest != thumbnailRequest
        self.thumbnailRequest = thumbnailRequest
        let explicitRefresh = self.refreshToken != refreshToken
        self.refreshToken = refreshToken
        self.content = content; self.request = request
        self.selecting = selecting; self.playing = playing; self.switching = switching
        self.busy = busy; self.fraction = fraction
        self.cardSelected = selected
        self.onPrimary = onPrimary; self.onInspect = onInspect
        view.setAccessibilityElement(true); view.setAccessibilityRole(.group)
        view.setAccessibilityLabel(content.title)
        updateControls()
        badgeIcon.isHidden = !selected
        updateAppearance()
        if changed {
            retireRequest(); if mustClear { thumbnail.image = nil }; thumbnailRequestFinished = false; hasFailed = false
            placeholder.stringValue = thumbnail.image == nil ? String(localized: "Loading") : ""; loadThumbnail()
        } else if resized {
            retireRequest(); thumbnailRequestFinished = false; hasFailed = false; loadThumbnail()
        } else if explicitRefresh, hasFailed {
            hasFailed = false; thumbnailRequestFinished = false; loadThumbnail()
        }
        updateVisibility(); view.needsLayout = true
    }

    func applyTransfer(busy: Bool, fraction: Double?) {
        guard self.busy != busy || self.fraction != fraction else { return }
        self.busy = busy; self.fraction = fraction
        updateControls()
        updateVisibility()
    }

    func setThumbnailVisible(_ value: Bool, thumbnailRequest: ThumbnailRequest? = nil) {
        let resized = thumbnailRequest != nil && self.thumbnailRequest != thumbnailRequest
        if resized {
            self.thumbnailRequest = thumbnailRequest
            retireRequest(); thumbnailRequestFinished = false; hasFailed = false
        }
        guard visible != value || resized else { return }
        visible = value
        if value { loadThumbnail() }
        else { retireRequest(); hovering = false; updateAppearance() }
        updateOriginalPreview()
        updateVisibility()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if lastLayoutSize != view.bounds.size {
            lastLayoutSize = view.bounds.size
            surface.frame = view.bounds.insetBy(dx: 2, dy: 2)
            outline.frame = surface.bounds
            layoutControls()
            placeholder.frame = .init(x: 8, y: surface.bounds.midY - 10, width: max(0, surface.bounds.width - 16), height: 20)
            badge.frame = .init(x: surface.bounds.midX - 12, y: surface.bounds.midY - 12, width: 24, height: 24)
            badgeIcon.frame = badge.bounds.insetBy(dx: 5, dy: 5)
            layoutImage()
            originalPreviewOverlay?.frame = surface.bounds
            originalPreviewSpinner?.frame = .init(x: surface.bounds.midX - 14, y: surface.bounds.midY - 14, width: 28, height: 28)
        }
        refreshGridHover(isScrolling: view.isGridHoverSuppressed)
        if visible, !thumbnailRequestFinished, task == nil, cancellation == nil, !hasFailed { loadThumbnail() }
    }

    func setOriginalPreviewLoading(_ value: Bool) {
        guard originalPreviewLoading != value else { return }
        originalPreviewLoading = value
        updateOriginalPreview()
    }

    private func updateOriginalPreview() {
        let show = visible && originalPreviewLoading
        if show, originalPreviewOverlay == nil {
            let overlay = OnlineImagePreviewLoadingOverlay()
            overlay.wantsLayer = true
            overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.3).cgColor
            let spinner = NSProgressIndicator()
            spinner.style = .spinning; spinner.controlSize = .regular
            spinner.appearance = NSAppearance(named: .darkAqua)
            overlay.addSubview(spinner)
            surface.addSubview(overlay, positioned: .above, relativeTo: thumbnail)
            originalPreviewOverlay = overlay; originalPreviewSpinner = spinner
            overlay.frame = surface.bounds
            spinner.frame = .init(x: surface.bounds.midX - 14, y: surface.bounds.midY - 14, width: 28, height: 28)
        }
        originalPreviewOverlay?.isHidden = !show
        if show { originalPreviewSpinner?.startAnimation(nil) }
        else { originalPreviewSpinner?.stopAnimation(nil) }
    }

    private func layoutImage() {
        guard let size = thumbnail.image?.size, size.width > 0, size.height > 0 else { thumbnail.frame = surface.bounds; return }
        let scale = max(surface.bounds.width / size.width, surface.bounds.height / size.height)
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        thumbnail.frame = .init(x: (surface.bounds.width - fitted.width) / 2,
            y: (surface.bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    private func loadThumbnail() {
        guard visible, !thumbnailRequestFinished, task == nil, cancellation == nil, !hasFailed,
              let content, let thumbnailRequest else { return }
        let id = UUID(); requestID = id
        if thumbnail.image == nil { placeholder.stringValue = String(localized: "Loading") }
        if content.publishedAvailability.isAvailable, let path = content.locator.path {
            let cancellation = ThumbnailCacheRequestCancellation(); self.cancellation = cancellation
            localThumbnails.load(path: path, request: thumbnailRequest, cancellation: cancellation) { [weak self] result in
                guard let self, requestID == id, !cancellation.cancelled else { return }
                self.cancellation = nil
                if case .image(let image) = result { receive(image) } else { receive(nil) }
            }
        } else if let request {
            if let image = OnlineImageThumbnailCache.shared.readyImage(for: request, request: thumbnailRequest) { receive(image); return }
            task = Task { [weak self] in
                let image = await OnlineImageThumbnailCache.shared.image(for: request, request: thumbnailRequest, priority: .visible)
                guard let self, !Task.isCancelled, requestID == id else { return }
                task = nil; receive(image)
            }
        } else { receive(nil) }
    }

    private func receive(_ image: NSImage?) {
        thumbnailRequestFinished = true
        if let image { thumbnail.image = image }
        hasFailed = image == nil
        placeholder.stringValue = thumbnail.image == nil ? String(localized: "Thumbnail Temporarily Unavailable") : ""
        layoutImage()
    }

    private func retireRequest() {
        requestID = UUID(); task?.cancel(); task = nil; cancellation?.cancel(); cancellation = nil
    }

    func refreshGridHover(isScrolling: Bool) {
        hover.update(in: surface, owner: self, isScrolling: isScrolling)
        let value = !isScrolling && view.isGridPointerInside
        guard hovering != value else {
            surface.applyGridHoverScale(value, animated: false)
            return
        }
        hovering = value; updateAppearance(); updateVisibility()
    }
    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) {
        guard !view.isGridHoverSuppressed else { return }
        hovering = false; updateAppearance(animated: true); updateVisibility(animated: true)
    }
    override func mouseMoved(with event: NSEvent) {
        let inside = view.isGridPointerInside(at: event.locationInWindow)
        guard hovering != inside else { return }
        hovering = inside; updateAppearance(animated: true); updateVisibility(animated: true)
    }

    private func updateVisibility(animated: Bool = false) {
        let show = visible && !selecting && (hovering || playing || switching || busy)
        if show { prepareControls() }
        badge.isHidden = !selecting
        guard let bar else { return }
        barVisibilityRevision &+= 1
        let revision = barVisibilityRevision
        if show, bar.superview == nil { view.addSubview(bar) }
        bar.setActive(show && hovering)
        bar.glass.setProgressAnimationVisible(show)
        let finish = { [weak self, weak bar] in
            guard let self, barVisibilityRevision == revision, !show else { return }
            bar?.removeFromSuperview()
        }
        let alpha: CGFloat = show ? (hovering ? 0.92 : 0.84) : 0
        if animated, bar.superview != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = show ? UIInteractionAnimation.cardHoverExpandDuration : UIInteractionAnimation.cardHoverCollapseDuration
                context.timingFunction = show ? UIInteractionAnimation.cardEnterTiming : UIInteractionAnimation.cardExitTiming
                bar.animator().alphaValue = alpha
            } completionHandler: { DispatchQueue.main.async(execute: finish) }
        } else { bar.alphaValue = alpha; finish() }
    }

    private func prepareControls() {
        guard bar == nil else { return }
        let bar = WallpaperCardControlsView()
        self.bar = bar
        layoutControls(); updateControls()
    }

    private func layoutControls() {
        guard let bar else { return }
        let metrics = WallpaperCardBarMetrics(cardWidth: surface.bounds.width)
        bar.frame = surface.convert(NSRect(x: metrics.barHorizontalInset, y: metrics.barBottomInset,
            width: max(0, surface.bounds.width - 2 * metrics.barHorizontalInset), height: metrics.barHeight), to: view)
        bar.apply(metrics: metrics)
    }

    private func updateControls() {
        guard let bar, let content else { return }
        bar.apply(title: content.title, metadata: [content.metadata.author, content.metadata.resolutionText].compactMap { $0 }.joined(separator: "  "))
        bar.primaryState = switching ? .switching : playing ? .playing : busy ? .switching
            : content.publishedAvailability.isAvailable ? .apply : .download
        bar.primaryActionTitle = busy && !playing && !switching ? String(localized: "Downloading Original")
            : bar.primaryState == .download ? String(localized: "Download Original") : nil
        bar.playButton.isEnabled = onPrimary != nil && !switching && (!busy || playing)
        bar.detailButton.isEnabled = onInspect != nil
        let reference = content.providerReference
        bar.onPlay = onPrimary.map { action in { [weak self] in
            guard let self, self.reference == reference, visible, !selecting,
                  self.bar?.playButton.isEnabled == true,
                  WallpaperLibrarySheetPresentation.permitsInput(in: view.window) else { return }
            action()
        } }
        bar.onInspect = onInspect.map { action in { [weak self] in
            guard let self, self.reference == reference, visible, !selecting,
                  self.bar?.detailButton.isEnabled == true,
                  WallpaperLibrarySheetPresentation.permitsInput(in: view.window) else { return }
            action()
        } }
        bar.glass.applyProgress(style: busy ? .downloading : .neutral, fraction: busy ? fraction : nil,
            indeterminate: busy && fraction == nil, animated: false)
    }

    private func updateAppearance(animated: Bool = false) {
        surface.applyGridHoverScale(hovering, animated: animated)
        let dark = surface.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let chrome = Chrome(dark: dark, hovered: hovering, selected: cardSelected, selecting: selecting)
        guard chrome != lastChrome else { return }
        lastChrome = chrome
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            surface.layer?.backgroundColor = NSColor.clear.cgColor
            surface.layer?.borderColor = NSColor.white.withAlphaComponent(hovering ? 0.12 : 0.028).cgColor
            outline.layer?.borderColor = WallpaperLibraryControlStyle.cardOutlineColor(selected: cardSelected, in: surface.effectiveAppearance).cgColor
            WallpaperLibraryControlStyle.selectionBadge(badge, selected: cardSelected)
        }
        outline.layer?.borderWidth = cardSelected ? WallpaperLibraryControlStyle.cardSelectionBorderWidth : 1
        let alpha: CGFloat = hovering || cardSelected ? 1 : 0
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = hovering ? UIInteractionAnimation.cardHoverExpandDuration : UIInteractionAnimation.cardHoverCollapseDuration
                context.timingFunction = hovering ? UIInteractionAnimation.cardEnterTiming : UIInteractionAnimation.cardExitTiming
                outline.animator().alphaValue = alpha
            }
        } else { outline.alphaValue = alpha }
    }
}

private final class OnlineImagePreviewLoadingOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
