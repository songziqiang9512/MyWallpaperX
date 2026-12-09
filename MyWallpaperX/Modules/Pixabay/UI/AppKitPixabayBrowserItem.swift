//
//  AppKitPixabayBrowserItem.swift
//  MyWallpaperX — Modules/Pixabay/UI
//
//  Pixabay 搜索结果网格卡片。内部元素全部用相对卡片宽度的手动 frame 布局。
//

import AppKit
import QuartzCore

final class AppKitPixabayBrowserItem: NSCollectionViewItem, WallpaperGridHoverItem {
    private struct LayoutInputs: Equatable {
        let size: NSSize
        let title: String
        let metadata: String
        let duration: String
        let backingScale: CGFloat
    }
    private var lastLayoutInputs: LayoutInputs?

    static let reuseIdentifier = NSUserInterfaceItemIdentifier("AppKitPixabayBrowserItem")
    private static var hoverTrackingActivated = false
    static func resetHoverTrackingActivation() { hoverTrackingActivated = false }

    private let imageContainer     = AppearanceAwareContainerView()
    private let hoverTracking = WallpaperGridHoverTracking()
    private let thumbnailView      = NSImageView()
    private let placeholderView    = NSView()
    private let placeholderLabel = NSTextField(labelWithString: String(localized: "Loading"))
    private let hoverOutlineView   = NSView()
    private let durationBadgeView  = NSView()
    private let selectionBadgeView = NSView()
    private let selectionCheckmark = WallpaperLibraryControlStyle.selectionCheckmark()
    private let durationBadgeTextLayer = CATextLayer()
    private var currentTitle = ""
    private var currentMetadata = ""
    private let controlBar = WallpaperCardControlsView()
    private var currentDownloadProgress: Double?
    private var barVisibilityRevision: UInt64 = 0
    private var organization: WallpaperInspectorActions?
    // A UI binding survives same-item status/metadata echoes, but never native
    // reuse or display retirement. It is independent of thumbnail requests.
    private var contextMenuBindingID = UUID()
    private var isHovering        = false
    private var isHoverOutlineVis = false
    private var isDownloadingState = false
    private var isSelecting = false
    private var isDownloadedState = false
    private var presentedItem: PixabayVideoItem?
    private var currentItemID     = -1
    private var currentPageURL:   String? = nil
    private var currentThumbnailURL: URL?
    private var thumbnailRequest: ThumbnailRequest?
    private var thumbnailRequestFinished = false
    private var thumbnailRequestID = UUID()
    private var thumbnailTask:    Task<Void, Never>?
    private var terminalThumbnailFailureGeneration: Int?
    private var isThumbnailDemandActive = true
    private var onInspect: (() -> Void)?
    private var onDownload:       (() -> Void)?
    private var onSetAsWallpaper: (() -> Void)?
    private var hoverVisible      = false

    override init(nibName: NSNib.Name?, bundle: Bundle?) { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    override func loadView() { view = WallpaperCardInteractionView(); buildViewHierarchy() }

    // MARK: - 复用
    override func prepareForReuse() {
        super.prepareForReuse()
        contextMenuBindingID = UUID()
        lastLayoutInputs = nil
        thumbnailRequestID = UUID()
        thumbnailTask?.cancel(); thumbnailTask = nil
        terminalThumbnailFailureGeneration = nil
        isThumbnailDemandActive = true
        presentedItem = nil
        currentItemID = -1
        currentThumbnailURL = nil
        thumbnailRequest = nil; thumbnailRequestFinished = false
        currentPageURL = nil
        thumbnailView.image = nil
        placeholderView.isHidden = true
        currentTitle = ""
        durationBadgeTextLayer.string = nil
        currentMetadata = ""
        setDownloadState(isDownloading: false, isDownloaded: false, downloadProgress: nil)
        isHovering = false; hoverVisible = false
        isDownloadedState = false
        updateBrowseSelection(highlighted: false, selecting: false)
        hoverOutlineView.alphaValue = 0
        isHoverOutlineVis = false
        onInspect = nil; onDownload = nil; onSetAsWallpaper = nil
        organization = nil
        updateControlBarContent()
        applyHoverVisibility(false, animated: false)
        refreshTheme()
    }

    // MARK: - 配置
    func configure(
        item: PixabayVideoItem,
        isDownloading: Bool, isDownloaded: Bool, downloadProgress: Double?,
        thumbnailRequest: ThumbnailRequest?,
        thumbnailDemandActive: Bool? = nil,
        organization: WallpaperInspectorActions? = nil,
        onInspect: (() -> Void)? = nil,
        onDownload: @escaping () -> Void,
        onSetAsWallpaper: @escaping () -> Void
    ) {
        let resized = self.thumbnailRequest != thumbnailRequest
        self.thumbnailRequest = thumbnailRequest
        let wasActive = isThumbnailDemandActive
        if let thumbnailDemandActive { isThumbnailDemandActive = thumbnailDemandActive }
        if !isThumbnailDemandActive { endDisplayingThumbnail() }
        self.onInspect = onInspect
        self.onDownload = onDownload
        self.onSetAsWallpaper = onSetAsWallpaper
        self.organization = organization
        if item.id != currentItemID { contextMenuBindingID = UUID() }
        let imageChanged = item.id != currentItemID || currentThumbnailURL != item.previewThumbnailURL
        currentItemID = item.id
        if presentedItem != item {
            presentedItem = item
            currentPageURL = item.pageURL
            currentTitle = item.displayTitle
            let durationText = Self.formatDuration(item.duration)
            durationBadgeTextLayer.string = durationText
            let preferred = item.preferredVideoDownload
            var metaParts: [String] = []
            if let size = preferred?.fileSizeString {
                metaParts.append(size)
            }
            metaParts.append(durationText)
            if let res = preferred?.resolutionString {
                metaParts.append(res)
            }
            currentMetadata = metaParts.joined(separator: "  ")
            view.needsLayout = true
        }
        if imageChanged {
            thumbnailTask?.cancel(); thumbnailTask = nil
            terminalThumbnailFailureGeneration = nil
            thumbnailRequestID = UUID()
            currentThumbnailURL = item.previewThumbnailURL
            thumbnailRequestFinished = false
            thumbnailView.image = nil
            placeholderView.isHidden = true
            if isThumbnailDemandActive { loadThumbnail(url: item.previewThumbnailURL) }
        } else if resized {
            thumbnailTask?.cancel(); thumbnailTask = nil
            terminalThumbnailFailureGeneration = nil
            thumbnailRequestID = UUID(); thumbnailRequestFinished = false
            if isThumbnailDemandActive { loadThumbnail(url: item.previewThumbnailURL) }
        } else if isThumbnailDemandActive && !wasActive { beginDisplayingThumbnail(request: thumbnailRequest) }
        setDownloadState(
            isDownloading: isDownloading,
            isDownloaded: isDownloaded,
            downloadProgress: downloadProgress
        )
        // Callbacks arrive before configure; rebuild the bar with the new id.
        updateControlBarContent()
    }

    func updateOrganization(_ actions: WallpaperInspectorActions?, for itemID: Int) {
        // A relationship echo may arrive while a diffable source update still
        // displays the old item at this path. Never attach B's actions to A.
        guard currentItemID == itemID else { return }
        organization = actions
        updateControlBarContent()
        applyHoverVisibility(hoverVisible, animated: false)
    }

    func setKeyboardFocus(_ focused: Bool) {
        isSelected = focused
        refreshTheme()
        applyHoverOutline(isHovering, duration: 0, timing: UIInteractionAnimation.cardEnterTiming)
    }

    func updateBrowseSelection(highlighted: Bool, selecting: Bool) {
        guard isSelected != highlighted || isSelecting != selecting else { return }
        if isSelecting != selecting { contextMenuBindingID = UUID() }
        isSelecting = selecting
        selectionBadgeView.isHidden = !selecting
        selectionCheckmark.isHidden = !selecting || !highlighted
        setKeyboardFocus(highlighted)
        updateControlBarContent()
        applyHoverVisibility(hoverVisible, animated: false)
    }

    private static func formatDuration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let remain = seconds % 60
        if minutes > 0, remain > 0 { return "\(minutes)m\(remain)s" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(max(0, seconds))s"
    }

    private func setDownloadState(isDownloading: Bool, isDownloaded: Bool, downloadProgress: Double?) {
        isDownloadingState = isDownloading
        isDownloadedState = isDownloaded
        currentDownloadProgress = downloadProgress
        refreshTheme()
        updateControlBarContent()
        applyHoverVisibility(hoverVisible, animated: false)
        view.needsLayout = true
    }

    private func updateControlBarContent() {
        controlBar.apply(title: currentTitle, metadata: currentMetadata)
        let isSwitching = organization?.state.isSwitching == true
        let isPlaying = organization?.state.isPlaying == true
        controlBar.primaryState = isSwitching ? .switching : isPlaying ? .playing
            : isDownloadingState ? .switching : isDownloadedState ? .apply : .download
        controlBar.primaryActionTitle = isDownloadingState && !isPlaying && !isSwitching ? String(localized: "Downloading")
            : controlBar.primaryState == .download ? String(localized: "Download to Mac") : nil
        let canPerformPrimary = isDownloadedState || isPlaying
            ? (organization?.state.canPerformPrimary ?? (onSetAsWallpaper != nil)) : onDownload != nil
        controlBar.playButton.isEnabled = !isSelecting && canPerformPrimary && !isSwitching && (isPlaying || !isDownloadingState)
        let id = currentItemID, binding = contextMenuBindingID
        let primary = isPlaying ? organization?.onPrimary : isDownloadedState ? onSetAsWallpaper : onDownload
        controlBar.onPlay = primary.map { action in { [weak self] in
            guard let self, self.currentItemID == id, id >= 0, self.contextMenuBindingID == binding,
                  self.controlBar.playButton.isEnabled else { return }
            action()
        } }
        controlBar.onInspect = isSelecting ? nil : onInspect.map { action in { [weak self] in
            guard let self, self.currentItemID == id, id >= 0, self.contextMenuBindingID == binding,
                  self.controlBar.detailButton.isEnabled else { return }
            action()
        } }
        controlBar.glass.applyProgress(style: isDownloadingState ? .downloading : .neutral,
            fraction: isDownloadingState ? currentDownloadProgress : nil,
            indeterminate: isDownloadingState && currentDownloadProgress == nil, animated: false)
        view.toolTip = nil
    }

    private func loadThumbnail(url: URL?) {
        guard isThumbnailDemandActive, let request = thumbnailRequest else { return }
        thumbnailTask?.cancel()
        terminalThumbnailFailureGeneration = nil
        let requestID = UUID()
        thumbnailRequestID = requestID
        thumbnailRequestFinished = false
        guard let url else {
            placeholderLabel.stringValue = String(localized: "No Thumbnail")
            placeholderView.isHidden = false
            return
        }
        if let ready = OnlineImageThumbnailCache.shared.readyImage(for: url, request: request) {
            thumbnailRequestFinished = true
            thumbnailView.image = ready
            layoutThumbnail()
            placeholderView.isHidden = true
            return
        }
        if thumbnailView.image == nil {
            placeholderLabel.stringValue = String(localized: "Loading")
            placeholderView.isHidden = false
        }
        let id = currentItemID
        thumbnailTask = Task { [weak self] in
            let generation = await OnlineImageThumbnailCache.shared.publicationGeneration()
            guard !Task.isCancelled else { return }
            guard let img = await OnlineImageThumbnailCache.shared.image(for: url, request: request, priority: .visible) else {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.currentItemID == id, self.thumbnailRequestID == requestID else { return }
                    self.thumbnailRequestFinished = true
                    self.terminalThumbnailFailureGeneration = generation
                    if self.thumbnailView.image == nil { self.placeholderView.isHidden = false }
                    self.placeholderLabel.stringValue = String(localized: "No Thumbnail")
                }
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.currentItemID == id, self.thumbnailRequestID == requestID else { return }
                self.thumbnailRequestFinished = true
                self.thumbnailView.image = img
                self.layoutThumbnail()
                self.placeholderView.isHidden = true
            }
        }
    }

    func endDisplayingThumbnail() {
        // Called by the original Grid's didEndDisplaying/hide/detach paths.
        contextMenuBindingID = UUID()
        isThumbnailDemandActive = false
        controlBar.setActive(false)
        controlBar.glass.setProgressAnimationVisible(false)
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailRequestID = UUID()
    }

    func beginDisplayingThumbnail(request: ThumbnailRequest?) {
        if let request, thumbnailRequest != request {
            thumbnailRequest = request
            thumbnailTask?.cancel(); thumbnailTask = nil
            terminalThumbnailFailureGeneration = nil
            thumbnailRequestID = UUID(); thumbnailRequestFinished = false
        }
        isThumbnailDemandActive = true
        updateControlBarContent()
        applyHoverVisibility(hoverVisible, animated: false)
        guard !thumbnailRequestFinished || thumbnailView.image == nil else { return }
        guard thumbnailTask == nil, let url = currentThumbnailURL else { return }
        if let failedGeneration = terminalThumbnailFailureGeneration {
            let requestID = thumbnailRequestID
            thumbnailTask = Task { [weak self] in
                let generation = await OnlineImageThumbnailCache.shared.publicationGeneration()
                guard !Task.isCancelled, let self, self.thumbnailRequestID == requestID else { return }
                if generation != failedGeneration { self.loadThumbnail(url: url) }
            }
        } else { loadThumbnail(url: url) }
    }

    // MARK: - 右键菜单（UI-4）

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = buildContextMenu() else { super.rightMouseDown(with: event); return }
        let scroll = view.enclosingScrollView as? WallpaperGridScrollView
        scroll?.beginContextMenu(at: event.locationInWindow)
        defer { scroll?.endContextMenu() }
        NSMenu.popUpContextMenu(menu, with: event, for: imageContainer)
    }

    func buildContextMenu() -> NSMenu? {
        guard currentItemID != -1, !isSelecting else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let downloadTitle = isDownloadedState ? String(localized: "Change Download Quality") : String(localized: "Download to Mac")
        let canDownload = !isDownloadingState && (!isDownloadedState || presentedItem?.preferredVideoDownload != nil)
        menu.addItem(
            makeContextMenuItem(
                title: downloadTitle,
                symbolName: "arrow.down.circle",
                action: canDownload ? onDownload : nil
            )
        )

        // 设为壁纸
        menu.addItem(
            makeContextMenuItem(
                title: String(localized: "Set as Wallpaper"),
                symbolName: "display",
                action: isDownloadingState ? nil : onSetAsWallpaper
            )
        )

        menu.addItem(.separator())

        // 在 Pixabay 上查看
        let openPage: (() -> Void)? = currentPageURL.flatMap { URL(string: $0) }.map { url in
            { _ = NSWorkspace.shared.open(url) }
        }
        menu.addItem(
            makeContextMenuItem(
                title: String(localized: "View on Pixabay"),
                symbolName: "arrow.up.right.square",
                action: openPage
            )
        )

        if let organization {
            let id = currentItemID, bindingID = contextMenuBindingID
            menu.addItem(.separator())
            let favorite = ActionMenuItem(title: organization.state.isFavorite ? String(localized: "Unfavorite") : String(localized: "Add to Favorites"),
                symbol: organization.state.isFavorite ? "heart.fill" : "heart") { [weak self] in
                    guard let self, self.currentItemID == id, self.contextMenuBindingID == bindingID,
                          self.organization?.state.canFavorite == true, organization.state.canFavorite else { return }
                    organization.onToggleFavorite()
                }
            favorite.isEnabled = organization.state.canFavorite
            menu.addItem(favorite)
            let playlist = NSMenuItem(title: String(localized: "Add to Playlist"), action: nil, keyEquivalent: "")
            playlist.image = NSImage(systemSymbolName: WallpaperLibrarySymbols.playlist, accessibilityDescription: nil)
            playlist.submenu = organization.makePlaylistMenu?({ [weak self] in
                guard let self else { return false }
                return self.currentItemID == id && self.contextMenuBindingID == bindingID &&
                    self.organization?.state.canOrganize == true && organization.state.canOrganize
            })
            playlist.isEnabled = organization.state.canOrganize && playlist.submenu != nil
            menu.addItem(playlist)
            if let restore = organization.onRestoreLibrary {
                menu.addItem(makeContextMenuItem(title: String(localized: "Add Back to My Downloads"), symbolName: "arrow.down.to.line", action: restore))
            }
        }

        if let activity = PixabayService.shared.downloadActivity(for: currentItemID) {
            let id = activity.itemID, attemptID = activity.attemptID
            menu.addItem(.separator())
            menu.addItem(makeContextMenuItem(title: String(localized: "Cancel Download"), symbolName: "xmark", action: {
                PixabayService.shared.cancelDownload(id: id, attemptID: attemptID)
            }))
        }
        if let local = PixabayService.shared.downloadedContent.entries.first(where: { $0.id == currentItemID && $0.isAvailable }) {
            let id = currentItemID, binding = contextMenuBindingID
            if let openWith = WallpaperOpenWithMenu.make(for: [local.localURL], permitsAction: { [weak self] in
                self?.currentItemID == id && self?.contextMenuBindingID == binding
            }) { menu.addItem(openWith) }
        }
        return menu
    }

    private func makeContextMenuItem(
        title: String,
        symbolName: String,
        action: (() -> Void)?
    ) -> NSMenuItem {
        let id = currentItemID, bindingID = contextMenuBindingID
        let item = ActionMenuItem(title: title, symbol: symbolName) { [weak self] in
            guard let self, self.currentItemID == id, self.contextMenuBindingID == bindingID else { return }
            action?()
        }
        item.image = item.image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        item.isEnabled = action != nil
        return item
    }

    // MARK: - 构建层级（只设固定属性，尺寸全在 layout 里算）
    private func buildViewHierarchy() {
        view.clipsToBounds = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor

        imageContainer.wantsLayer = true
        imageContainer.layer?.masksToBounds = true
        imageContainer.layer?.borderWidth = 1

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown

        placeholderView.wantsLayer = true
        placeholderView.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        WallpaperLibraryControlStyle.thumbnailPlaceholder(placeholderLabel)
        placeholderView.addSubview(placeholderLabel)


        hoverOutlineView.wantsLayer = true
        hoverOutlineView.layer?.borderWidth = 1
        hoverOutlineView.layer?.backgroundColor = NSColor.clear.cgColor
        hoverOutlineView.alphaValue = 0

        durationBadgeView.wantsLayer = true
        durationBadgeView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor

        durationBadgeTextLayer.alignmentMode = .center
        durationBadgeTextLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        durationBadgeTextLayer.truncationMode = .none
        durationBadgeTextLayer.isWrapped = false
        durationBadgeView.layer?.addSublayer(durationBadgeTextLayer)


        view.addSubview(imageContainer)
        imageContainer.addSubview(thumbnailView)
        imageContainer.addSubview(placeholderView)
        imageContainer.addSubview(hoverOutlineView)
        view.addSubview(controlBar)
        imageContainer.addSubview(durationBadgeView)
        selectionBadgeView.wantsLayer = true
        selectionBadgeView.isHidden = true
        selectionBadgeView.addSubview(selectionCheckmark)
        imageContainer.addSubview(selectionBadgeView)

        hoverTracking.update(in: imageContainer, owner: self)
        imageContainer.appearanceDidChangeHandler = { [weak self] in self?.refreshTheme() }
        applyHoverVisibility(false, animated: false)
        refreshTheme()
    }

    // MARK: - 手动 Frame 布局
    // 所有元素尺寸均相对卡片宽度，彻底解决列数变化时布局混乱

    private func fontSizeForWidth(_ w: CGFloat) -> (title: CGFloat, meta: CGFloat, badge: CGFloat) {
        // 三档字号：小卡(w<160) / 中卡(160-260) / 大卡(>260)
        switch w {
        case ..<160:      return (9,  8,  9)
        case 160..<260:  return (11, 10, 11)
        default:          return (13, 11, 12)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        hoverTracking.update(in: imageContainer, owner: self)
        let inputs = LayoutInputs(size: view.bounds.size, title: currentTitle,
            metadata: currentMetadata, duration: (durationBadgeTextLayer.string as? String) ?? "", backingScale: view.window?.backingScaleFactor ?? 2)
        guard lastLayoutInputs != inputs else {
            checkInitialHoverState()
            return
        }
        lastLayoutInputs = inputs
        let w = view.bounds.width
        guard w > 0 else { return }
        let h = w

        // Square preview; the original image stays unchanged for other consumers.
        imageContainer.frame = NSRect(x: 0, y: view.bounds.height - h, width: w, height: h)

        let radius: CGFloat = 14
        imageContainer.layer?.cornerRadius = radius

        hoverOutlineView.layer?.cornerRadius = max(5, radius - 1)

        layoutThumbnail()
        placeholderView.frame = imageContainer.bounds
        placeholderLabel.frame = NSRect(x: 12, y: (h - 16) / 2, width: max(0, w - 24), height: 16)
        hoverOutlineView.frame = NSRect(x: 1, y: 1, width: w-2, height: h-2)
        let checkSize = max(22, min(28, w * 0.12))
        selectionBadgeView.frame = NSRect(x: w - checkSize - 10, y: h - checkSize - 10, width: checkSize, height: checkSize)
        selectionBadgeView.layer?.cornerRadius = checkSize / 2
        selectionCheckmark.frame = selectionBadgeView.bounds.insetBy(dx: 5, dy: 5)

        let (_, _, badgeSz) = fontSizeForWidth(w)
        let pad = max(6, w * 0.05)
        // 时长角标（左上角，非 hover）
        let badgeHPad = max(7, w * 0.040)
        let badgeVPad = max(4, w * 0.020)
        let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: badgeSz, weight: .semibold)
        let badgeText = (durationBadgeTextLayer.string as? String) ?? ""
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor.white
        ]
        let badgeTextSz = (badgeText as NSString).size(withAttributes: badgeAttrs)
        let bw = ceil(badgeTextSz.width + badgeHPad * 2)
        let bh = ceil(badgeTextSz.height + badgeVPad * 2)
        durationBadgeView.frame = NSRect(x: pad, y: h - pad - bh, width: bw, height: bh)
        durationBadgeView.layer?.cornerRadius = bh * 0.35
        durationBadgeTextLayer.font = badgeFont
        durationBadgeTextLayer.fontSize = badgeFont.pointSize
        durationBadgeTextLayer.foregroundColor = NSColor.white.cgColor
        durationBadgeTextLayer.frame = CGRect(
            x: badgeHPad,
            y: floor((bh - badgeTextSz.height) / 2.0) - 1,
            width: max(0, bw - badgeHPad * 2),
            height: ceil(badgeTextSz.height) + 2
        )

        let metrics = WallpaperCardBarMetrics(cardWidth: w)
        controlBar.frame = imageContainer.convert(NSRect(x: metrics.barHorizontalInset, y: metrics.barBottomInset,
            width: max(0,w-metrics.barHorizontalInset*2), height: metrics.barHeight), to: view)
        controlBar.apply(metrics: metrics)
        controlBar.layoutSubtreeIfNeeded()
        updateControlBarContent()

        // 检查当前鼠标是否已经在卡片范围内（解决导入新文件时不显示 meta 的问题）
        checkInitialHoverState()
    }

    private func checkInitialHoverState() {
        let isHoveringNow = view.isGridPointerInside
        if isHoveringNow != isHovering {
            isHovering = isHoveringNow
            applyHoverVisibility(isHoveringNow, animated: false)
        }
    }





    private func applyHoverVisibility(_ visible: Bool, animated: Bool) {
        imageContainer.applyGridHoverScale(isHovering, animated: animated)
        hoverVisible = visible
        let show = isDownloadingState || (!isSelecting &&
            (visible || organization?.state.isSwitching == true || organization?.state.isPlaying == true))
        barVisibilityRevision &+= 1
        let revision = barVisibilityRevision
        if show {
            if controlBar.superview == nil { view.addSubview(controlBar) }
            controlBar.isHidden = false
        }
        controlBar.setActive(show && visible && isThumbnailDemandActive)
        controlBar.glass.setProgressAnimationVisible(show && isThumbnailDemandActive)
        let finish = { [weak self] in
            guard let self, self.barVisibilityRevision == revision, !show else { return }
            self.controlBar.isHidden = true
            self.controlBar.removeFromSuperview()
        }
        if animated && controlBar.superview != nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = visible ? UIInteractionAnimation.cardHoverExpandDuration : UIInteractionAnimation.cardHoverCollapseDuration
                context.timingFunction = visible ? UIInteractionAnimation.cardEnterTiming : UIInteractionAnimation.cardExitTiming
                controlBar.animator().alphaValue = show ? 1 : 0
                durationBadgeView.animator().alphaValue = visible ? 0 : 1
            } completionHandler: { DispatchQueue.main.async(execute: finish) }
        } else {
            controlBar.alphaValue = show ? 1 : 0
            durationBadgeView.alphaValue = visible ? 0 : 1
            finish()
        }
    }

    private func layoutThumbnail() {
        let bounds = imageContainer.bounds
        guard let size = thumbnailView.image?.size, size.width > 0, size.height > 0 else {
            thumbnailView.frame = bounds
            return
        }
        let scale = max(bounds.width/size.width, bounds.height/size.height)
        let fitted = NSSize(width: size.width*scale, height: size.height*scale)
        thumbnailView.frame = NSRect(x: (bounds.width-fitted.width)/2, y: (bounds.height-fitted.height)/2,
                                     width: fitted.width, height: fitted.height)
    }

    // MARK: - Hover
    func refreshGridHover(isScrolling: Bool) {
        hoverTracking.update(in: imageContainer, owner: self, isScrolling: isScrolling)
        let hovered = !isScrolling && view.isGridPointerInside
        guard hovered != isHovering else {
            imageContainer.applyGridHoverScale(hovered, animated: false)
            return
        }
        isHovering = hovered
        applyHoverState(hovered)
    }

    override func mouseEntered(with event: NSEvent) {
        guard Self.hoverTrackingActivated, view.isGridPointerInside(at: event.locationInWindow) else { return }
        isHovering = true; applyHoverState(true)
    }
    override func mouseExited(with event: NSEvent) {
        guard !view.isGridHoverSuppressed else { return }
        guard Self.hoverTrackingActivated else { return }
        isHovering = false; applyHoverState(false)
    }
    override func mouseMoved(with event: NSEvent) {
        guard !view.isGridHoverSuppressed else { return }
        if !Self.hoverTrackingActivated { Self.hoverTrackingActivated = true }
        let now = view.isGridPointerInside(at: event.locationInWindow)
        guard now != isHovering else { return }
        isHovering = now; applyHoverState(now)
    }

    private func applyHoverState(_ hovered: Bool) {
        let dur = hovered ? UIInteractionAnimation.cardHoverExpandDuration : UIInteractionAnimation.cardHoverCollapseDuration
        let tim = hovered ? UIInteractionAnimation.cardEnterTiming : UIInteractionAnimation.cardExitTiming
        applyHoverOutline(hovered, duration: dur, timing: tim)
        applyHoverVisibility(hovered, animated: true)
    }

    private func applyHoverOutline(_ hovered: Bool, duration: CFTimeInterval, timing: CAMediaTimingFunction) {
        let target: CGFloat = hovered || isSelected ? 1 : 0
        guard isHoverOutlineVis != hovered || abs(hoverOutlineView.alphaValue - target) > 0.0001 else { return }
        isHoverOutlineVis = hovered
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration; ctx.timingFunction = timing
            hoverOutlineView.animator().alphaValue = target
        }
    }

    // MARK: - 主题
    private func refreshTheme() {
        guard let layer = imageContainer.layer else { return }
        imageContainer.effectiveAppearance.performAsCurrentDrawingAppearance {
            WallpaperLibraryControlStyle.selectionBadge(selectionBadgeView, selected: isSelected)
            layer.borderColor = NSColor.separatorColor.cgColor
            placeholderView.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            durationBadgeView.layer?.backgroundColor = (isDownloadedState
                ? NSColor.systemGreen.blended(withFraction: 0.38, of: .black)?.withAlphaComponent(0.82)
                    ?? NSColor.systemGreen.withAlphaComponent(0.82)
                : NSColor.black.withAlphaComponent(0.55)).cgColor
            hoverOutlineView.layer?.borderColor = WallpaperLibraryControlStyle.cardOutlineColor(selected: isSelected, in: imageContainer.effectiveAppearance).cgColor
            hoverOutlineView.layer?.borderWidth = isSelected ? WallpaperLibraryControlStyle.cardSelectionBorderWidth : 1
        }
    }
}
