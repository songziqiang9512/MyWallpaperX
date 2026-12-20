import AppKit
import Combine

/// A compact projection of committed playback. The expanded controls reuse the
/// library commands, cover cache and the menu bar's playback control.
@MainActor final class WallpaperLibraryPlaybackBar: NSObject {
    var onLocate: (() -> Void)?
    private let manager: WallpaperManager
    private let steam: SteamWorkshopService
    private let workspace: WallpaperLibraryWorkspace
    private let commands: WallpaperLibraryCommands
    private var onQueueWillOpen: ((@escaping () -> Void) -> Void)?
    private var queueOpenPending = false
    private var onTrailingPanelOcclusionChange: ((CGFloat, NSView?) -> Void)?
    /// Called when a queue open request ends without presenting the queue, or
    /// when the queue finishes closing, so a handoff can release its held slot.
    var onTrailingPanelIdle: (() -> Void)?
    private weak var chrome: WallpaperLibraryPageChrome?
    private let glass = PlaybackBarGlassView()
    private lazy var dock = PlaybackBarDockView(glass: glass)
    private let compact = NSButton()
    private let coverImage = PlaybackBarCoverButton()
    private let title = WallpaperCardMarqueeTextView()
    private let subtitle = NSTextField(labelWithString: "")
    private let previous = PlaybackBarTransportButton(symbol: "backward.fill", help: String(localized: "Previous Wallpaper"), direction: -1)
    private let playback = PlaybackBarTransportButton(symbol: "pause.fill", help: String(localized: "Pause Wallpaper"))
    private let next = PlaybackBarTransportButton(symbol: "forward.fill", help: String(localized: "Next Wallpaper"), direction: 1)
    private let mode = StatusBarPanelSymbolButton(symbol: "repeat.1", help: String(localized: "Playback Method"), size: 16)
    private let favorite = StatusBarPanelSymbolButton(symbol: "heart", help: String(localized: "Add to Favorites"), surface: .favorite, size: 18)
    private let more = StatusBarPanelSymbolButton(symbol: "ellipsis", help: String(localized: "More"), size: 16)
    private let queue = StatusBarPanelSymbolButton(symbol: "list.bullet", help: String(localized: "Playback Queue"), surface: .selection, size: 18)
    private let volume = StatusBarPanelSymbolButton(symbol: "speaker.wave.2.fill", help: String(localized: "Volume"), size: 17)
    private var queuePanel: WallpaperPlaybackQueuePanel?
    private let row = NSStackView()
    private var volumeMuted = false
    private lazy var volumeDisclosure = PlaybackBarVolumeDisclosure(leading: favorite, queue: queue, speaker: volume)
    private var volumeSlider: PlaybackBarVolumeTrack { volumeDisclosure.track }
    private lazy var cover = CurrentWallpaperCoverRequest(manager: manager, maxPixelSize: 112,
        videoRequest: ThumbnailRequest(width: 92, height: 92, mode: .fill)) { [weak self] in
        if self?.expanded == true { self?.coverImage.setArtwork($0) }
    }
    private var subscriptions = Set<AnyCancellable>()
    private var options = WallpaperInterfacePreferences.PlaybackBar()
    private var windowVisible = false
    private var showing = false
    private var expanded = false
    private var keyboardFocusDeparture: NSKeyValueObservation?
    private var menuTracking = false
    private var refreshScheduled = false
    private var coverTicket: UUID?
    private var reference: WallpaperReference?
    private var favoriteState = WallpaperLibraryFavoriteActionState.unavailable
    private var scrollHidden = false
    private var scrollDistance: CGFloat = 0
    private weak var lastScrollView: WallpaperGridScrollView?
    private var lastScrollTime: TimeInterval = 0

    init(manager: WallpaperManager, steam: SteamWorkshopService, workspace: WallpaperLibraryWorkspace, commands: WallpaperLibraryCommands) {
        self.manager = manager
        self.steam = steam
        self.workspace = workspace
        self.commands = commands
        super.init()
    }

    func install(in chrome: WallpaperLibraryPageChrome, onTrailingPanelOcclusionChange: @escaping (CGFloat, NSView?) -> Void,
                 onQueueWillOpen: @escaping (@escaping () -> Void) -> Void) {
        self.chrome = chrome
        self.onQueueWillOpen = onQueueWillOpen
        self.onTrailingPanelOcclusionChange = onTrailingPanelOcclusionChange
        let host = chrome.view
        glass.identifier = NSUserInterfaceItemIdentifier("WallpaperPlaybackBar")
        let content = NSView()
        content.clipsToBounds = true
        compact.isBordered = false
        compact.focusRingType = .none
        compact.alignment = .center
        compact.cell?.lineBreakMode = .byTruncatingTail
        compact.translatesAutoresizingMaskIntoConstraints = false
        compact.target = self
        compact.action = #selector(openFromKeyboard)
        content.addSubview(compact)

        let labels = NSStackView(views: [title, subtitle])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        labels.setHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.usesPlaybackLayout = true
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .playbackBarForeground
        title.setAccessibilityElement(true)
        title.setAccessibilityRole(.staticText)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.maximumNumberOfLines = 1
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .playbackBarForeground
        coverImage.target = self
        coverImage.action = #selector(locateWallpaper)
        coverImage.toolTip = String(localized: "Show Wallpaper in Library")
        coverImage.setAccessibilityLabel(coverImage.toolTip)

        let transport = NSStackView(views: [previous, playback, next, mode])
        volumeSlider.target = self
        volumeSlider.action = #selector(changeVolume)
        volumeSlider.setAccessibilityLabel(String(localized: "Volume"))
        volumeDisclosure.onDisclosureChange = { [weak self] in self?.updateVolumeHelp() }
        volumeDisclosure.outerGlass = glass
        volumeSlider.onPointerRelease = { [weak self] point in
            guard let self else { return }
            self.volumeDisclosure.updatePointer(at: point)
            self.glass.updatePointer(at: point)
            self.scheduleRefresh()
        }
        let actions = NSStackView(views: [more, volumeDisclosure])
        transport.spacing = 4
        actions.spacing = PlaybackBarVolumeDisclosure.controlSpacing
        mode.idleTint = .playbackBarForeground
        for (button, pointSize) in [(more, 15.0), (favorite, 16.0), (queue, 16.0), (volume, 16.0)] {
            button.idleTint = .playbackBarForeground
            button.symbolConfiguration = .init(pointSize: pointSize, weight: .bold)
        }
        transport.setHuggingPriority(.required, for: .horizontal)
        actions.setHuggingPriority(.required, for: .horizontal)
        for (button, action) in [(previous, #selector(goPrevious)), (playback, #selector(togglePlayback)),
            (next, #selector(goNext)), (mode, #selector(cycleMode)), (favorite, #selector(toggleFavorite)),
            (more, #selector(openMenu)), (queue, #selector(toggleQueue)), (volume, #selector(activateVolume))] {
            button.target = self
            button.action = action
            button.focusRingType = .none
            button.cell?.focusRingType = .none
        }
        for button in [previous, playback, next, mode, more] {
            let size: CGFloat = button === playback ? 34 : button === more ? PlaybackBarVolumeDisclosure.buttonWidth : 32
            button.widthAnchor.constraint(equalToConstant: size).isActive = true
            button.heightAnchor.constraint(equalToConstant: size).isActive = true
        }
        for view in [transport, coverImage, labels, actions] { row.addArrangedSubview(view) }
        row.alignment = .centerY
        row.distribution = .fill
        glass.onExpandedContentWidthChange = { [weak self] width in
            guard let self else { return }
            let constrained = width < 430
            self.mode.isHidden = width < 405
            transport.spacing = constrained ? 2 : 4
            row.spacing = constrained ? 6 : 8
            row.setCustomSpacing(constrained ? 8 : 18, after: transport)
            row.setCustomSpacing(constrained ? 8 : 16, after: coverImage)
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)

        glass.contentView = content
        glass.wantsLayer = true
        glass.isHidden = true
        glass.installContents(compact: compact, expanded: row)
        glass.onHover = { [weak self] over in
            guard let self else { return }
            self.keyboardFocusDeparture = nil
            if !over, !self.volumeSlider.isTrackingPointer {
                self.volumeDisclosure.setOpen(false, animated: true)
            }
            if self.options.automaticallyCompacts, self.queuePanel?.isOpen != true {
                self.refresh(animated: true)
            }
        }
        glass.onPointerMove = { [weak self] point in self?.volumeDisclosure.updatePointer(at: point) }
        glass.onKeyWindowChange = { [weak self] focused in
            guard let self else { return }
            self.title.setActive(focused && self.showing && self.expanded)
            if !focused {
                let hadKeyboardFocus = self.keyboardFocusDeparture != nil
                self.keyboardFocusDeparture = nil
                self.coverImage.clearHover()
                self.volumeDisclosure.setOpen(false, animated: true)
                if hadKeyboardFocus { self.refresh(animated: true) }
            }
        }
        glass.onEscape = { [weak self] in self?.collapseFromKeyboard() }
        glass.onCollapse = { [weak self] in
            self?.coverTicket = nil
            self?.coverImage.setArtwork(nil)
            self?.volumeDisclosure.setOpen(false, animated: false)
        }
        glass.onHidden = { [weak self] in
            guard let self else { return }
            self.setExpanded(false, animated: false)
            self.chrome?.setNoticeBottomClearance(0)
        }
        dock.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(dock)
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 18),
            dock.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -18),
            dock.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            dock.heightAnchor.constraint(equalToConstant: PlaybackBarGlassView.expandedHeight),
            compact.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            compact.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            coverImage.widthAnchor.constraint(equalToConstant: PlaybackBarCoverButton.sideLength),
            coverImage.heightAnchor.constraint(equalTo: coverImage.widthAnchor),
            title.widthAnchor.constraint(equalTo: labels.widthAnchor), subtitle.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor)
        ])

        WallpaperInterfaceSettings.shared.publisher(for: \.playbackBar).sink { [weak self] in self?.applyOptions($0) }
            .store(in: &subscriptions)
        workspace.playbackChanges.sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
        workspace.catalog.$catalog.map(\.revision).removeDuplicates().dropFirst().sink { [weak self] _ in
            if self?.queuePanel?.isOpen == true { self?.scheduleRefresh() }
        }.store(in: &subscriptions)
        workspace.collections?.objectWillChange.sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
        commands.availabilityChanges.sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
        PlaybackCommandMultiplexer.shared.pauseSnapshots.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &subscriptions)
        manager.$settings.map { ($0.autoSwitchEnabled, $0.sequentialPlayback, $0.randomPlayback) }
            .removeDuplicates(by: ==).dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        manager.$settings.map(\.volume).removeDuplicates().dropFirst().sink { [weak self] volume in
            guard let self, self.expanded else { return }
            let muted = PlaybackMuteState.shared.isMuted
            self.applyVolume(muted ? 0 : volume, muted: muted)
        }.store(in: &subscriptions)
        steam.$launchPendingRecordID.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        steam.$downloads.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        steam.$previewReloadToken.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .playbackMuteStateDidChange).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        manager.thumbnailReadyPublisher.receive(on: DispatchQueue.main)
            .sink { [weak self] path in
                guard let self, self.showing, self.expanded else { return }
                self.cover.thumbnailBecameReady(at: path)
            }.store(in: &subscriptions)
    }

    func setWindowVisible(_ visible: Bool) {
        guard windowVisible != visible else { return }
        windowVisible = visible
        if !visible { resetScroll() }
        refresh(animated: false)
    }

    private func applyOptions(_ options: WallpaperInterfacePreferences.PlaybackBar) {
        self.options = options
        if options.enabled && options.followsScrolling {
            chrome?.onDirectGridScroll = { [weak self] in self?.userScrolled(in: $0, by: $1, at: $2) }
        } else {
            chrome?.onDirectGridScroll = nil
            resetScroll()
        }
        refresh(animated: true)
    }

    private func resetScroll() {
        scrollHidden = false
        clearScrollGesture()
    }

    func clearScrollGesture() {
        scrollDistance = 0
        lastScrollView = nil
    }

    /// A new page must not inherit the previous page's scroll-hidden state.
    /// Short or empty pages have no downward gesture that could reveal the bar.
    func resetScrollForPageTransition() {
        guard scrollHidden else {
            clearScrollGesture()
            return
        }
        scrollHidden = false
        clearScrollGesture()
        refresh(animated: true)
    }

    private func userScrolled(in source: WallpaperGridScrollView, by distance: CGFloat, at time: TimeInterval) {
        guard windowVisible, NSApp.isActive, glass.window?.isKeyWindow == true,
              WallpaperLibrarySheetPresentation.permitsInput(in: glass.window),
              queuePanel?.isOpen != true, !menuTracking, !volumeSlider.isTrackingPointer else { return }
        guard distance != 0 else { clearScrollGesture(); return }
        let wasHidden = scrollHidden
        if lastScrollView !== source || time - lastScrollTime > 0.18 || scrollDistance.sign != distance.sign {
            scrollDistance = 0
        }
        lastScrollView = source
        lastScrollTime = time
        scrollDistance += distance
        if abs(scrollDistance) >= 22 {
            scrollDistance = 0
            scrollHidden = distance > 0
        }
        if scrollHidden != wasHidden { refresh(animated: true) }
    }

    private func scheduleRefresh() {
        guard windowVisible, options.enabled, !scrollHidden, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh(animated: true)
        }
    }

    private var permitsInput: Bool {
        showing && glass.presented && WallpaperLibrarySheetPresentation.permitsInput(in: glass.window)
    }

    private func refresh(animated: Bool, keyboardActivation: Bool = false) {
        guard windowVisible, options.enabled, !scrollHidden else { setShowing(false, animated: animated); return }
        let ticket = manager.playbackSwitch.committed?.ticket
        let state = StatusBarPanelPresentation.capture(manager: manager, service: steam)
        let active = state.content != .none
        guard active || !options.requiresWallpaper else { setShowing(false, animated: animated); return }
        let session = manager.libraryPlaybackSequence.committed.flatMap { $0.ticket == ticket ? $0 : nil }
        reference = session?.reference
        if reference == nil { closeQueue(animated: animated) }
        var name = state.content.title
        if case let .video(video) = state.content {
            let suffix = URL(fileURLWithPath: video.path).pathExtension
            if !suffix.isEmpty, name.lowercased().hasSuffix("." + suffix.lowercased()) { name = String(name.dropLast(suffix.count + 1)) }
        } else if ticket?.runtime == .systemStill, let reference,
                  let record = OnlineImageLibrary.shared.record(for: reference) {
            name = record.title
        }
        title.text = name
        title.toolTip = name
        title.setAccessibilityLabel(name)
        updateCompact(name: name, state: state)
        glass.setCompactWidth(compactWidth)
        let interacting = glass.isPointerInside || menuTracking || volumeSlider.isTrackingPointer
            || queuePanel?.isOpen == true || keyboardActivation || keyboardFocusDeparture != nil
        setExpanded(!active || !options.automaticallyCompacts || interacting, animated: animated && showing)
        setShowing(true, animated: animated)
        if queuePanel?.isOpen == true { queuePanel?.synchronize() }
        guard expanded else {
            if let coverTicket, coverTicket != ticket?.id { coverImage.setArtwork(nil) }
            return
        }

        if coverTicket != ticket?.id {
            coverTicket = ticket?.id
            cover.releasePreview()
        }
        previous.isEnabled = state.canNavigate
        next.isEnabled = state.canNavigate
        playback.isEnabled = state.canTogglePlayback
        playback.showSymbol(state.isUserPaused || !state.canTogglePlayback ? "play.fill" : "pause.fill",
                            label: state.canTogglePlayback ? state.playbackHelp : String(localized: "Play"))
        mode.isEnabled = state.playbackMode != nil
        setSymbol(state.modeSymbol, label: state.modeHelp, on: mode)
        let item = reference.flatMap { try? workspace.content(for: $0) }
        let kind = (state.content.mediaKind ?? item?.kind)?.wallpaperTypeTitle ?? state.content.kind
        let sourceName = session.flatMap { workspace.playbackSourceTitle(for: $0.snapshot.source) }
        subtitle.stringValue = sourceName.map { [kind, $0].filter { !$0.isEmpty }.joined(separator: " · ") } ?? kind
        subtitle.toolTip = subtitle.stringValue
        favoriteState = item.map { commands.favoriteActionState(for: [$0]) } ?? .unavailable
        favorite.isEnabled = favoriteState.canExecute
        favorite.state = favoriteState.isRemoving ? .on : .off
        setSymbol(favoriteState.isRemoving ? "heart.fill" : "heart",
                  label: favoriteState.isRemoving ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"), on: favorite)
        favorite.needsDisplay = true
        more.isEnabled = item != nil
        queue.isEnabled = reference != nil
        coverImage.isEnabled = reference != nil
        volume.isEnabled = state.content.isDynamic
        if volume.isEnabled { applyVolume(state.displayedVolume, muted: state.isMuted) }
        else { volumeDisclosure.setOpen(false, animated: false) }
        cover.update(state.content, refreshToken: steam.previewReloadToken)
    }

    private var compactWidth: CGFloat {
        min(358, max(120, ceil(compact.attributedTitle.size().width) + 36))
    }

    private func updateCompact(name: String, state: StatusBarPanelPresentation) {
        let text = NSMutableAttributedString()
        let playing = state.isPlaying || (!state.content.isDynamic && !state.isUserPaused && !state.isSystemPaused)
        if state.content != .none {
            text.append(NSAttributedString(string: "●", attributes: [
                .font: NSFont.systemFont(ofSize: 9), .foregroundColor: playing ? NSColor.systemGreen : NSColor.systemYellow,
                .baselineOffset: 1
            ]))
            text.append(NSAttributedString(string: "  "))
        }
        text.append(NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.playbackBarForeground
        ]))
        compact.attributedTitle = text
        compact.toolTip = name
        compact.setAccessibilityLabel(name)
        compact.setAccessibilityValue(state.content == .none ? nil
            : playing ? String(localized: "Playing") : String(localized: "Paused"))
    }

    private func setExpanded(_ value: Bool, animated: Bool) {
        guard expanded != value else { return }
        expanded = value
        if !value {
            cover.releasePreview()
            coverImage.clearHover()
            if let focus = glass.window?.firstResponder as? NSView, focus.isDescendant(of: row) {
                glass.window?.makeFirstResponder(nil)
            }
        }
        title.setActive(value && showing && glass.window?.isKeyWindow == true)
        glass.setExpanded(value, animated: animated)
    }

    private func setShowing(_ visible: Bool, animated: Bool) {
        guard showing != visible || (!animated && glass.isHidden == visible) else { return }
        showing = visible
        if visible {
            let clearance = PlaybackBarGlassView.expandedHeight + 10
            chrome?.setNoticeBottomClearance(clearance)
        } else {
            keyboardFocusDeparture = nil
            coverImage.clearHover()
            closeQueue(animated: animated && windowVisible)
        }
        title.setActive(visible && expanded && glass.window?.isKeyWindow == true)
        glass.setPresented(visible, animated: animated && windowVisible)
    }

    private func setSymbol(_ symbol: String, label: String, on button: NSButton) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func applyVolume(_ percent: Double, muted: Bool) {
        volume.setAccessibilityValue("\(Int(percent.rounded()))%")
        let muteChanged = volumeMuted != muted
        volumeSlider.showValue(percent, animated: volumeDisclosure.isOpen && muteChanged && !volumeSlider.isTrackingPointer)
        if muteChanged {
            volumeMuted = muted
            volume.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   accessibilityDescription: nil)
            updateVolumeHelp()
        }
    }

    private func updateVolumeHelp() {
        let label: String
        if volumeDisclosure.isOpen {
            label = volumeMuted ? String(localized: "Unmute") : String(localized: "Mute")
        } else {
            label = String(localized: "Volume")
        }
        volume.toolTip = label
        volume.setAccessibilityLabel(label)
    }

    @objc private func openFromKeyboard() {
        guard permitsInput else { return }
        refresh(animated: false, keyboardActivation: true)
        let first: NSView? = [playback, previous, mode, favorite, more, queue, volume]
            .first { $0.isEnabled && $0.acceptsFirstResponder }
        focusPlaybackControl(first ?? glass)
    }

    private func focusPlaybackControl(_ control: NSView) {
        guard let window = glass.window else { return }
        window.makeFirstResponder(control)
        if !glass.isPointerInside, let focus = window.firstResponder as? NSView,
           focus === glass || focus.isDescendant(of: row) {
            keyboardFocusDeparture = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let focus = window.firstResponder as? NSView, focus === self.glass || focus.isDescendant(of: self.row) { return }
                    self.keyboardFocusDeparture = nil
                    self.refresh(animated: true)
                }
            }
        }
    }

    private func collapseFromKeyboard() {
        if volumeDisclosure.isOpen {
            volumeDisclosure.setOpen(false, animated: true, restoringFocus: true)
            return
        }
        if queuePanel?.isOpen == true {
            closeQueue(animated: true, restoringFocus: true)
            return
        }
        keyboardFocusDeparture = nil
        glass.window?.makeFirstResponder(nil)
        refresh(animated: true)
    }

    @objc private func goPrevious() {
        if permitsInput { previous.confirmActivation(); CrossRuntimeWallpaperNavigator.navigate(.previous) }
    }
    @objc private func goNext() {
        if permitsInput { next.confirmActivation(); CrossRuntimeWallpaperNavigator.navigate(.next) }
    }
    @objc private func togglePlayback() {
        if permitsInput { playback.confirmActivation(); manager.performSystemHotkeyAction(.playPause) }
    }
    @objc private func locateWallpaper() {
        guard permitsInput, coverImage.isEnabled, coverTicket == manager.playbackSwitch.committed?.ticket.id else { return }
        closeQueue(animated: true)
        onLocate?()
    }
    @objc private func cycleMode() { if permitsInput { manager.cyclePlaybackMode(); scheduleRefresh() } }
    @objc private func toggleFavorite() {
        if permitsInput, !volumeDisclosure.isOpen, let reference, coverTicket == manager.playbackSwitch.committed?.ticket.id {
            commands.toggleFavorite([reference], expectingRemoval: favoriteState.isRemoving, tracksSelection: false)
        }
    }

    @objc private func openMenu() {
        guard permitsInput, let reference, let item = try? workspace.content(for: reference),
              let ticket = manager.playbackSwitch.committed?.ticket, coverTicket == ticket.id,
              let menu = commands.contextMenu(for: [item], tracksSelection: false) else { return }
        menu.requireAppActionPermission { [weak self] in
            self?.permitsInput == true && self?.manager.playbackSwitch.committed?.ticket == ticket
        }
        let button = more.convert(more.bounds, to: glass)
        let size = menu.size
        let x = glass.userInterfaceLayoutDirection == .rightToLeft ? button.midX + size.width / 2 : button.midX - size.width / 2
        let y = glass.isFlipped ? glass.bounds.minY - size.height - 5 : glass.bounds.maxY + size.height + 5
        menuTracking = true
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: glass)
        menuTracking = false
        if let window = glass.window { glass.updatePointer(at: window.mouseLocationOutsideOfEventStream) }
        refresh(animated: true)
    }

    var canToggleQueue: Bool { permitsInput && reference != nil }

    /// The Inspector and the queue share this trailing inset; the composition
    /// forwards whichever panel is visible.
    func setTrailingOcclusion(_ width: CGFloat) {
        glass.setTrailingOcclusion(width)
    }

    func containsPlaybackControl(at point: NSPoint) -> Bool {
        guard let host = glass.superview, showing, glass.window?.isVisible == true else { return false }
        return glass.hitTest(host.convert(point, from: nil)) != nil
    }
    var isQueueOpen: Bool { queuePanel?.isOpen == true }
    /// True while the queue is open or still sliding out. The Inspector gate
    /// must wait for the full close, not just `isOpen == false`.
    var isQueuePresented: Bool { queuePanel.map { !$0.isHidden } ?? false }

    /// An explicit Inspector open supersedes a queue open that is still waiting
    /// for that Inspector to close.
    func cancelPendingQueueOpen() { queueOpenPending = false }

    var queueActionTitle: String {
        queuePanel?.isOpen == true ? String(localized: "Hide Playback Queue") : String(localized: "Playback Queue")
    }

    @objc func toggleQueue() {
        guard canToggleQueue, chrome?.view != nil else { return }
        volumeDisclosure.setOpen(false, animated: false)
        if queuePanel?.isOpen == true {
            closeQueue(animated: true, restoringFocus: NSApp.currentEvent?.type == .keyDown)
            return
        }
        guard !queueOpenPending else { return }
        queueOpenPending = true
        let proceed = { [weak self] in
            guard let self, self.queueOpenPending else { return }
            self.queueOpenPending = false
            self.presentQueue()
        }
        if let onQueueWillOpen {
            onQueueWillOpen(proceed)
        } else {
            proceed()
        }
    }

    private func presentQueue() {
        guard canToggleQueue, let host = chrome?.view else {
            onTrailingPanelIdle?()
            return
        }
        if queuePanel == nil {
            let panel = WallpaperPlaybackQueuePanel(manager: manager, workspace: workspace,
                artwork: WallpaperLibraryArtworkProvider.liveLoader(manager: manager, images: SILService.shared, steam: steam, pixabay: PixabayService.shared))
            panel.onClose = { [weak self] restoreFocus in self?.closeQueue(animated: true, restoringFocus: restoreFocus) }
            panel.onOcclusionChange = { [weak self, weak panel] width in
                self?.onTrailingPanelOcclusionChange?(width, panel?.header)
            }
            panel.autoresizingMask = [.minXMargin, .height]
            host.addSubview(panel, positioned: .below, relativeTo: dock)
            queuePanel = panel
        }
        clearScrollGesture()
        queuePanel?.setOpen(true, animated: true)
        updateQueueButton(open: true)
        refresh(animated: true)
    }

    @discardableResult
    func closeQueue(animated: Bool, restoringFocus: Bool = false, completion: (() -> Void)? = nil) -> Bool {
        guard let queuePanel else {
            completion?(); onTrailingPanelIdle?(); return false
        }
        guard queuePanel.isOpen || !queuePanel.isHidden else {
            completion?(); onTrailingPanelIdle?(); return false
        }
        let window = queuePanel.window
        if let focus = window?.firstResponder as? NSView,
           focus === queue || focus.isDescendant(of: queuePanel) || focus.isDescendant(of: queuePanel.header) {
            if showing, restoringFocus { focusPlaybackControl(expanded ? queue : compact) }
            else { window?.makeFirstResponder(nil) }
        }
        queuePanel.setOpen(false, animated: animated) { [weak self] in
            guard let self else { completion?(); return }
            // A reversal must not run the caller's close completion; that
            // caller is waiting to open the other trailing panel.
            guard self.queuePanel?.isOpen == false else { return }
            completion?()
            self.onTrailingPanelIdle?()
        }
        updateQueueButton(open: false)
        scheduleRefresh()
        return true
    }

    private func updateQueueButton(open: Bool) {
        queue.state = open ? .on : .off
        let label = open ? String(localized: "Hide Playback Queue") : String(localized: "Playback Queue")
        queue.toolTip = label
        queue.setAccessibilityLabel(label)
        queue.needsDisplay = true
    }

    @objc private func activateVolume() {
        guard permitsInput else { return }
        if volumeDisclosure.isOpen {
            manager.performSystemHotkeyAction(.muteToggle)
            return
        }
        let muted = PlaybackMuteState.shared.isMuted
        applyVolume(muted ? 0 : manager.settings.volume, muted: muted)
        volumeDisclosure.setOpen(true, animated: true)
        glass.window?.makeFirstResponder(volumeSlider)
    }

    @objc private func changeVolume() {
        if permitsInput, volumeDisclosure.isOpen { manager.setPlaybackVolumeFromControl(volumeSlider.doubleValue.rounded()) }
    }

}

private final class PlaybackBarCoverButton: NSButton {
    static let sideLength: CGFloat = 34

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .none
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        setArtwork(nil)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func setArtwork(_ artwork: NSImage?) {
        guard let artwork, artwork.size.width > 0, artwork.size.height > 0 else {
            image = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)
            contentTintColor = .secondaryLabelColor
            return
        }
        let side = min(artwork.size.width, artwork.size.height)
        let crop = NSRect(x: (artwork.size.width - side) / 2, y: (artwork.size.height - side) / 2,
                          width: side, height: side)
        image = NSImage(size: NSSize(width: Self.sideLength, height: Self.sideLength), flipped: false) { rect in
            artwork.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
            return true
        }
        contentTintColor = nil
    }

    override func mouseEntered(with event: NSEvent) {
        if libraryHoverHit(at: event.locationInWindow) === self { showHover(true) }
    }

    override func mouseExited(with event: NSEvent) { showHover(false) }

    func clearHover() { showHover(false) }

    private func showHover(_ enabled: Bool) {
        guard let layer else { return }
        let scale = enabled && isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.10 : 1.0
        guard layer.transform.m11 != scale else { return }
        let previous = layer.presentation()?.transform ?? layer.transform
        let centered = layer.centeredPlaybackScale(scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = centered
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: previous)
        animation.toValue = NSValue(caTransform3D: centered)
        animation.duration = 0.18
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "coverHover")
    }
}

private final class PlaybackBarDockView: NSView {
    private let glass: PlaybackBarGlassView

    init(glass: PlaybackBarGlassView) {
        self.glass = glass
        super.init(frame: .zero)
        addSubview(glass)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        glass.layoutCapsule()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !glass.isHidden else { return nil }
        let localPoint = convert(point, from: superview)
        if let hit = glass.hitTest(localPoint) { return hit }
        return glass.frame.contains(localPoint) ? glass : nil
    }
}

private final class PlaybackBarGlassView: NSGlassEffectView {
    static let expandedHeight: CGFloat = 50
    private static let compactHeight: CGFloat = 29
    private static let preferredExpandedWidth: CGFloat = 520
    private static let expandedInset: CGFloat = 18
    var onHidden: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onPointerMove: ((NSPoint) -> Void)?
    var onKeyWindowChange: ((Bool) -> Void)?
    var onEscape: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onExpandedContentWidthChange: ((CGFloat) -> Void)?
    private var compactContent: NSView!
    private var expandedContent: NSView!
    private var compactContentWidth: NSLayoutConstraint!
    private var expandedContentWidth: NSLayoutConstraint!
    private var compactWidth: CGFloat = 140
    private var trailingOcclusion: CGFloat = 0
    private var expanded = false
    private var phase: CGFloat = 0
    private var motion: (phase: CGFloat, began: CFTimeInterval, duration: CFTimeInterval)?
    private var motionClock: CADisplayLink?
    private(set) var isPointerInside = false
    private(set) var presented = false
    private var transition = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .clear
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInKeyWindow], owner: self, userInfo: nil))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func updatePointer(at windowPoint: NSPoint) {
        let hit = presented ? libraryHoverHit(at: windowPoint) : nil
        let inside = hit.map { $0 === self || $0.isDescendant(of: self) } == true
        if inside { onPointerMove?(windowPoint) }
        guard isPointerInside != inside else { return }
        isPointerInside = inside
        onHover?(inside)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        if !presented, let layer {
            let drawn = layer.presentation() ?? layer
            return drawn.opacity > 0.05 && frame.offsetBy(dx: 0, dy: drawn.transform.m42).contains(point) ? self : nil
        }
        guard presented, let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: expandedContent), !expanded || expandedContent.alphaValue < 0.5 { return self }
        if hit.isDescendant(of: compactContent), expanded || compactContent.alphaValue < 0.5 { return self }
        return hit
    }

    func installContents(compact: NSView, expanded: NSView) {
        compactContent = compact
        expandedContent = expanded
        compactContentWidth = compact.widthAnchor.constraint(equalToConstant: compactWidth - 26)
        expandedContentWidth = expanded.widthAnchor.constraint(equalToConstant: Self.preferredExpandedWidth - 2 * Self.expandedInset)
        NSLayoutConstraint.activate([compactContentWidth, expandedContentWidth])
        onExpandedContentWidthChange?(expandedContentWidth.constant)
        contentView?.wantsLayer = true
        updateBackdropColor()
        updateContentOpacity()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdropColor()
    }

    private func updateBackdropColor() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentView?.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(dark ? 0.32 : 0.58).cgColor
        }
    }

    func setCompactWidth(_ width: CGFloat) {
        guard compactWidth != width else { return }
        compactWidth = width
        layoutCapsule()
    }

    func setTrailingOcclusion(_ width: CGFloat) {
        guard trailingOcclusion != width else { return }
        trailingOcclusion = width
        layoutCapsule()
    }

    func layoutCapsule() {
        guard var guide = superview?.bounds, guide.width > trailingOcclusion else { return }
        guide.size.width -= trailingOcclusion
        let small = min(compactWidth, guide.width)
        let large = min(Self.preferredExpandedWidth, guide.width)
        let smallContent = max(0, small - 26)
        let largeContent = max(0, large - 2 * Self.expandedInset, min(large - 16, 392))
        if compactContentWidth.constant != smallContent { compactContentWidth.constant = smallContent }
        if expandedContentWidth.constant != largeContent {
            expandedContentWidth.constant = largeContent
            onExpandedContentWidthChange?(largeContent)
        }

        // The native glass changes size around its own center. Both content layouts keep their final sizes.
        let shape = playbackControlEase(phase, from: 0, to: 0.68)
        let width = small + (large - small) * shape
        let height = Self.compactHeight + (Self.expandedHeight - Self.compactHeight) * shape
        let capsule = NSRect(x: guide.midX - width / 2, y: guide.midY - height / 2, width: width, height: height)
        if frame != capsule { frame = capsule }
        if cornerRadius != height / 2 {
            cornerRadius = height / 2
            contentView?.layer?.cornerRadius = cornerRadius
        }
    }

    func setExpanded(_ value: Bool, animated: Bool) {
        expanded = value
        let destination: CGFloat = value ? 1 : 0
        guard animated, window != nil, !isHidden, phase != destination,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishMotion()
            return
        }
        let duration = 0.5 * Double(abs(destination - phase))
        startMotion(duration: max(0.065, duration))
        updateContentOpacity()
    }

    private func startMotion(duration: CFTimeInterval) {
        motion = (phase, CACurrentMediaTime(), duration)
        if motionClock == nil {
            let clock = displayLink(target: self, selector: #selector(advanceMotion(_:)))
            motionClock = clock
            clock.add(to: .main, forMode: .common)
        }
    }

    @objc private func advanceMotion(_ clock: CADisplayLink) {
        guard let motion else { return }
        let fraction = max(0, (clock.timestamp - motion.began) / motion.duration)
        guard fraction < 1 else { finishMotion(); return }
        let destination: CGFloat = expanded ? 1 : 0
        let progress = CGFloat(fraction)
        phase = motion.phase + (destination - motion.phase) * progress
        layoutCapsule()
        updateContentOpacity()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: window) }
        }
        if window == nil, motionClock != nil { finishMotion() }
        keyWindowChanged()
    }

    @objc private func keyWindowChanged(_ notification: Notification? = nil) {
        let focused = window?.isKeyWindow == true && window?.attachedSheet == nil
            && notification?.name != NSWindow.willBeginSheetNotification
        onKeyWindowChange?(focused)
        if focused, let window {
            updatePointer(at: window.mouseLocationOutsideOfEventStream)
        } else if isPointerInside {
            isPointerInside = false
            onHover?(false)
        }
    }

    private func finishMotion() {
        motionClock?.invalidate()
        motionClock = nil
        motion = nil
        phase = expanded ? 1 : 0
        layoutCapsule()
        updateContentOpacity()
        if !expanded { onCollapse?() }
        superview?.superview?.refreshLibraryGridHover()
    }

    private func updateContentOpacity() {
        let compactOpacity = 1 - playbackControlEase(phase, from: 0.06, to: 0.51)
        let expandedOpacity = playbackControlEase(phase, from: 0.55, to: 0.96)
        compactContent.alphaValue = compactOpacity
        compactContent.isHidden = compactOpacity == 0
        expandedContent.alphaValue = expandedOpacity
        expandedContent.isHidden = expandedOpacity == 0
    }

    func setPresented(_ visible: Bool, animated: Bool) {
        presented = false
        if !visible { isPointerInside = false }
        transition &+= 1
        let expected = transition
        guard animated, let layer else {
            layer?.removeAnimation(forKey: "playbackBar")
            finish(visible)
            return
        }
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let offset: CGFloat = (superview?.isFlipped == true ? 1 : -1) * 84
        let current = layer.presentation() ?? layer
        let startOffset = isHidden ? (reducedMotion ? 0 : offset) : current.transform.m42
        let startOpacity = isHidden ? 0 : current.opacity
        let endOffset = visible || reducedMotion ? 0 : offset
        let endOpacity: Float = visible || !reducedMotion ? 1 : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeTranslation(0, endOffset, 0)
        layer.opacity = endOpacity
        CATransaction.commit()

        isHidden = false
        let animation = CABasicAnimation(keyPath: reducedMotion ? "opacity" : "transform.translation.y")
        animation.fromValue = reducedMotion ? NSNumber(value: startOpacity) : NSNumber(value: Double(startOffset))
        animation.toValue = reducedMotion ? NSNumber(value: endOpacity) : NSNumber(value: Double(endOffset))
        animation.duration = reducedMotion ? 0.12 : 0.25
        animation.timingFunction = CAMediaTimingFunction(name: visible ? .easeOut : .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition == expected else { return }
                self.finish(visible)
            }
        }
        layer.add(animation, forKey: "playbackBar")
        CATransaction.commit()
    }

    private func finish(_ visible: Bool) {
        presented = visible
        isHidden = !visible
        if visible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.transform = CATransform3DIdentity
            layer?.opacity = 1
            CATransaction.commit()
            if let window, window.isKeyWindow { updatePointer(at: window.mouseLocationOutsideOfEventStream) }
        } else { onHidden?() }
        superview?.superview?.refreshLibraryGridHover()
    }
}
