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
    private var onQueueWillOpen: (() -> Void)?
    private var onQueueOcclusionChange: ((CGFloat) -> Void)?
    private weak var chrome: WallpaperLibraryPageChrome?
    private let glass = PlaybackBarGlassView()
    private lazy var dock = PlaybackBarDockView(glass: glass)
    private let compact = NSButton()
    private let coverImage = NSButton()
    private let title = NSTextField(labelWithString: "")
    private let type = NSTextField(labelWithString: "")
    private let previous = PlaybackBarTransportButton(symbol: "backward.fill", help: String(localized: "Previous Wallpaper"), size: 18)
    private let playback = PlaybackBarTransportButton(symbol: "pause.fill", help: String(localized: "Pause Wallpaper"), size: 21)
    private let next = PlaybackBarTransportButton(symbol: "forward.fill", help: String(localized: "Next Wallpaper"), size: 18)
    private let mode = StatusBarPanelSymbolButton(symbol: "repeat.1", help: String(localized: "Playback Method"), size: 17)
    private let favorite = StatusBarPanelSymbolButton(symbol: "heart", help: String(localized: "Add to Favorites"), surface: .favorite, size: 18)
    private let more = StatusBarPanelSymbolButton(symbol: "ellipsis", help: String(localized: "More"), size: 20)
    private let queue = StatusBarPanelSymbolButton(symbol: "list.bullet", help: String(localized: "Playback Queue"), surface: .selection, size: 18)
    private let volume = StatusBarPanelSymbolButton(symbol: "speaker.wave.2.fill", help: String(localized: "Volume"), size: 17)
    private var queuePanel: WallpaperPlaybackQueuePanel?
    private let row = NSStackView()
    private var volumeMuted = false
    private lazy var volumeDisclosure = PlaybackBarVolumeDisclosure(leading: favorite, queue: queue, speaker: volume)
    private var volumeSlider: PlaybackBarVolumeTrack { volumeDisclosure.track }
    private var focusDeparture: NSKeyValueObservation?
    private lazy var cover = CurrentWallpaperCoverRequest(manager: manager, maxPixelSize: 112,
        videoRequest: ThumbnailRequest(width: 92, height: 92, mode: .fill)) { [weak self] in
        if self?.expanded == true { self?.setCover($0) }
    }
    private var subscriptions = Set<AnyCancellable>()
    private var options = WallpaperInterfacePreferences.PlaybackBar()
    private var windowVisible = false
    private var showing = false
    private var expanded = false
    private var hovering = false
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

    func install(in chrome: WallpaperLibraryPageChrome, onQueueOcclusionChange: @escaping (CGFloat) -> Void,
                 onQueueWillOpen: @escaping () -> Void) {
        self.chrome = chrome
        self.onQueueWillOpen = onQueueWillOpen
        self.onQueueOcclusionChange = onQueueOcclusionChange
        let host = chrome.view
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

        let labels = NSStackView(views: [title, type])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.setHuggingPriority(.defaultLow, for: .horizontal)
        for label in [title, type] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        type.font = .systemFont(ofSize: 11)
        type.textColor = .secondaryLabelColor
        coverImage.isBordered = false
        coverImage.focusRingType = .none
        coverImage.imagePosition = .imageOnly
        coverImage.target = self
        coverImage.action = #selector(locateWallpaper)
        coverImage.toolTip = String(localized: "Show Wallpaper in Library")
        coverImage.setAccessibilityLabel(coverImage.toolTip)
        coverImage.wantsLayer = true
        coverImage.layer?.cornerRadius = 6
        coverImage.layer?.masksToBounds = true
        coverImage.imageScaling = .scaleProportionallyUpOrDown
        setCover(nil)

        let transport = NSStackView(views: [previous, playback, next, mode])
        volumeSlider.target = self
        volumeSlider.action = #selector(changeVolume)
        volumeSlider.setAccessibilityLabel(String(localized: "Volume"))
        volumeDisclosure.onDisclosureChange = { [weak self] in self?.updateVolumeHelp() }
        let actions = NSStackView(views: [more, volumeDisclosure])
        transport.spacing = 4
        actions.spacing = 4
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
            let size: CGFloat = button === playback ? 34 : 30
            button.widthAnchor.constraint(equalToConstant: size).isActive = true
            button.heightAnchor.constraint(equalToConstant: size).isActive = true
        }
        for view in [transport, coverImage, labels, actions] { row.addArrangedSubview(view) }
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 10
        row.setCustomSpacing(18, after: transport)
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)

        glass.contentView = content
        glass.wantsLayer = true
        glass.isHidden = true
        glass.installContents(compact: compact, expanded: row)
        glass.onHover = { [weak self] over in
            guard let self else { return }
            self.hovering = over
            if !over, !self.volumeSlider.isTrackingPointer { self.volumeDisclosure.setOpen(false, animated: true) }
            self.updateExpansion()
        }
        glass.onEscape = { [weak self] in self?.collapseFromKeyboard() }
        glass.onCollapse = { [weak self] in
            self?.coverTicket = nil
            self?.setCover(nil)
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
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor, constant: 4),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            coverImage.widthAnchor.constraint(equalToConstant: 34), coverImage.heightAnchor.constraint(equalTo: coverImage.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor), type.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor)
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

    private func userScrolled(in source: WallpaperGridScrollView, by distance: CGFloat, at time: TimeInterval) {
        guard windowVisible else { return }
        guard distance != 0 else { clearScrollGesture(); return }
        if let focus = glass.window?.firstResponder as? NSView, focus.isDescendant(of: glass) { return }
        if lastScrollView !== source || time - lastScrollTime > 0.18 || scrollDistance.sign != distance.sign {
            scrollDistance = 0
        }
        lastScrollView = source
        lastScrollTime = time
        scrollDistance += distance
        guard abs(scrollDistance) >= 22 else { return }
        scrollDistance = 0
        let hidden = distance > 0
        guard hidden != scrollHidden else { return }
        scrollHidden = hidden
        refresh(animated: true)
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

    private func refresh(animated: Bool) {
        guard windowVisible, options.enabled, !scrollHidden else { setShowing(false, animated: animated); return }
        let state = StatusBarPanelPresentation.capture(manager: manager, service: steam)
        let active = state.content != .none
        guard active || !options.requiresWallpaper else { setShowing(false, animated: animated); return }
        let ticket = manager.playbackSwitch.committed?.ticket
        reference = manager.libraryPlaybackSequence.committed.flatMap { $0.ticket == ticket ? $0.reference : nil }
        if reference == nil { closeQueue(animated: animated) }
        var name = state.content.title
        if case let .video(video) = state.content {
            let suffix = URL(fileURLWithPath: video.path).pathExtension
            if !suffix.isEmpty, name.lowercased().hasSuffix("." + suffix.lowercased()) { name = String(name.dropLast(suffix.count + 1)) }
        } else if ticket?.runtime == .systemStill, let reference,
                  let record = OnlineImageLibrary.shared.record(for: reference) {
            name = record.title
        }
        title.stringValue = name
        title.toolTip = name
        type.stringValue = state.content.kind
        updateCompact(name: name, state: state)
        glass.sizeContents(compact: compactWidth, expanded: expandedWidth)
        setShowing(true, animated: animated)
        guard expanded else {
            if let coverTicket, coverTicket != ticket?.id { setCover(nil) }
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
        favoriteState = item.map { commands.favoriteActionState(for: [$0]) } ?? .unavailable
        favorite.isEnabled = favoriteState.canExecute
        favorite.state = favoriteState.isRemoving ? .on : .off
        setSymbol(favoriteState.isRemoving ? "heart.fill" : "heart",
                  label: favoriteState.isRemoving ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"), on: favorite)
        favorite.needsDisplay = true
        more.isEnabled = item != nil
        queue.isEnabled = reference != nil
        if queuePanel?.isOpen == true { queuePanel?.synchronize() }
        coverImage.isEnabled = reference != nil
        volume.isEnabled = state.content.isDynamic
        if volume.isEnabled { applyVolume(state.displayedVolume, muted: state.isMuted) }
        else { volumeDisclosure.setOpen(false, animated: false) }
        cover.update(state.content, refreshToken: steam.previewReloadToken)
    }

    private var compactWidth: CGFloat {
        min(358, max(120, ceil(compact.attributedTitle.size().width) + 36))
    }

    private var expandedWidth: CGFloat {
        min(550, max(486, ceil(title.intrinsicContentSize.width) + 392))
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
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor
        ]))
        compact.attributedTitle = text
        compact.toolTip = name
        compact.setAccessibilityLabel(name)
        compact.setAccessibilityValue(state.content == .none ? nil
            : playing ? String(localized: "Playing") : String(localized: "Paused"))
    }

    private func updateExpansion() {
        let focused = (glass.window?.firstResponder as? NSView).map { $0.isDescendant(of: row) } == true
        let pointerOrPanel = hovering || menuTracking || queuePanel?.isOpen == true
        if showing, focused, !pointerOrPanel, focusDeparture == nil, let window = glass.window {
            focusDeparture = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateExpansion() }
            }
        } else if !focused || pointerOrPanel || !showing {
            focusDeparture = nil
        }
        setExpanded(showing && (pointerOrPanel || focused), animated: true)
    }

    private func setExpanded(_ value: Bool, animated: Bool) {
        let changed = expanded != value
        guard changed || !animated else { return }
        expanded = value
        if value {
            if changed { refresh(animated: false) }
        } else if changed {
            focusDeparture = nil
            cover.releasePreview()
        }
        glass.setExpanded(value, animated: animated)
    }

    private func setShowing(_ visible: Bool, animated: Bool) {
        guard showing != visible || (!animated && glass.isHidden == visible) else { return }
        showing = visible
        if visible { chrome?.setNoticeBottomClearance(PlaybackBarGlassView.expandedHeight + 10) }
        else {
            hovering = false
            closeQueue(animated: animated && windowVisible)
        }
        glass.setPresented(visible, animated: animated && windowVisible)
        if visible { updateExpansion() }
    }

    private func setSymbol(_ symbol: String, label: String, on button: NSButton) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func setCover(_ image: NSImage?) {
        coverImage.image = image ?? NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)
        coverImage.contentTintColor = image == nil ? .secondaryLabelColor : nil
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
        setExpanded(true, animated: false)
        let first = [playback, previous, mode, favorite, more, queue, volume].first(where: \.isEnabled) as NSView?
        glass.window?.makeFirstResponder(first ?? glass)
        updateExpansion()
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
        hovering = false
        setExpanded(false, animated: false)
        glass.window?.makeFirstResponder(compact)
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
        let cell = NSPopUpButtonCell(textCell: "", pullsDown: true)
        cell.preferredEdge = .maxY
        cell.usesItemFromMenu = false
        cell.menu = menu
        cell.autoenablesItems = false
        let button = more.convert(more.bounds, to: glass)
        let anchor = NSRect(x: button.minX, y: glass.bounds.maxY, width: button.width, height: 4)
        menuTracking = true
        cell.performClick(withFrame: anchor, in: glass)
        menuTracking = false
        updateExpansion()
    }

    @objc private func toggleQueue() {
        guard permitsInput, !volumeDisclosure.isOpen, queue.isEnabled, let host = chrome?.view else { return }
        if queuePanel?.isOpen == true {
            closeQueue(animated: true, restoringFocus: NSApp.currentEvent?.type == .keyDown)
            return
        }
        onQueueWillOpen?()
        if queuePanel == nil {
            let panel = WallpaperPlaybackQueuePanel(manager: manager, workspace: workspace,
                artwork: WallpaperLibraryArtworkProvider.liveLoader(manager: manager, images: SILService.shared, steam: steam, pixabay: PixabayService.shared))
            panel.onClose = { [weak self] restoreFocus in self?.closeQueue(animated: true, restoringFocus: restoreFocus) }
            panel.onOcclusionChange = { [weak self] width in
                self?.glass.setTrailingOcclusion(width)
                self?.chrome?.setQueueTrailingOcclusion(width)
                self?.onQueueOcclusionChange?(width)
            }
            panel.autoresizingMask = [.minXMargin, .height]
            host.addSubview(panel, positioned: .below, relativeTo: dock)
            queuePanel = panel
        }
        queuePanel?.setOpen(true, animated: true)
        updateQueueButton(open: true)
        updateExpansion()
    }

    @discardableResult
    func closeQueue(animated: Bool, restoringFocus: Bool = false) -> Bool {
        guard let queuePanel, queuePanel.isOpen || (!animated && !queuePanel.isHidden) else { return false }
        let window = queuePanel.window
        if let focus = window?.firstResponder as? NSView, focus === queue || focus.isDescendant(of: queuePanel) {
            window?.makeFirstResponder(showing && restoringFocus ? queue : nil)
        }
        queuePanel.setOpen(false, animated: animated)
        updateQueueButton(open: false)
        updateExpansion()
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

private final class PlaybackBarTransportButton: StatusBarPanelSymbolButton {
    private var trackingPress = false
    private var playbackSymbol = "pause.fill"

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { super.mouseDown(with: event); return }
        trackingPress = true
        animateScale(0.92, release: false)
        defer {
            trackingPress = false
            animateScale(1, release: true)
        }
        super.mouseDown(with: event)
    }

    func confirmActivation() {
        guard !trackingPress, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        let current = layer?.presentation()?.transform.m11 ?? 1
        pulse.values = [current, 0.92, 1.025, 1]
        pulse.keyTimes = [0, 0.22, 0.68, 1]
        pulse.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        pulse.duration = 0.28
        layer?.add(pulse, forKey: "playback-press")
    }

    func showSymbol(_ symbol: String, label: String) {
        if toolTip != label {
            toolTip = label
            setAccessibilityLabel(label)
        }
        guard symbol != playbackSymbol else { return }
        playbackSymbol = symbol
        if window != nil, !isHiddenOrHasHiddenAncestor, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let swap = CATransition()
            swap.type = .fade
            swap.duration = 0.13
            layer?.add(swap, forKey: "playback-symbol")
        }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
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
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

private final class PlaybackBarGlassView: NSGlassEffectView {
    static let expandedHeight: CGFloat = 50
    private static let compactHeight: CGFloat = 29
    var onHidden: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onEscape: (() -> Void)?
    var onCollapse: (() -> Void)?
    private var compactContent: NSView!
    private var expandedContent: NSView!
    private var compactContentWidth: NSLayoutConstraint!
    private var expandedContentWidth: NSLayoutConstraint!
    private var compactWidth: CGFloat = 140
    private var expandedWidth: CGFloat = 452
    private var trailingOcclusion: CGFloat = 0
    private var expanded = false
    private var phase: CGFloat = 0
    private var motion: (phase: CGFloat, began: CFTimeInterval, duration: CFTimeInterval)?
    private var motionClock: CADisplayLink?
    private var pointerInside = false
    private(set) var presented = false
    private var transition = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .clear
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInActiveApp], owner: self, userInfo: nil))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    private func updatePointer(at windowPoint: NSPoint) {
        let inside = presented && bounds.contains(convert(windowPoint, from: nil))
        guard pointerInside != inside else { return }
        pointerInside = inside
        onHover?(inside)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard presented, NSApp.currentEvent?.type != .scrollWheel, let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: expandedContent), !expanded || expandedContent.alphaValue < 0.5 { return self }
        if hit.isDescendant(of: compactContent), expanded || compactContent.alphaValue < 0.5 { return self }
        return hit
    }

    func installContents(compact: NSView, expanded: NSView) {
        compactContent = compact
        expandedContent = expanded
        compactContentWidth = compact.widthAnchor.constraint(equalToConstant: compactWidth - 26)
        expandedContentWidth = expanded.widthAnchor.constraint(equalToConstant: expandedWidth - 40)
        NSLayoutConstraint.activate([compactContentWidth, expandedContentWidth])
        contentView?.wantsLayer = true
        updateBackdropColor()
        updateContentOpacity()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdropColor()
    }

    private func updateBackdropColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentView?.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.58).cgColor
        }
    }

    func sizeContents(compact: CGFloat, expanded: CGFloat) {
        guard compactWidth != compact || expandedWidth != expanded else { return }
        compactWidth = compact
        expandedWidth = expanded
        layoutCapsule()
    }

    func setTrailingOcclusion(_ width: CGFloat) {
        trailingOcclusion = width
        layoutCapsule()
    }

    func layoutCapsule() {
        guard var guide = superview?.bounds, guide.width > trailingOcclusion else { return }
        guide.size.width -= trailingOcclusion
        let small = min(compactWidth, guide.width)
        let large = min(expandedWidth, guide.width)
        let smallContent = max(0, small - 26)
        let largeContent = max(0, large - 40, min(large - 16, 392))
        if compactContentWidth.constant != smallContent { compactContentWidth.constant = smallContent }
        if expandedContentWidth.constant != largeContent { expandedContentWidth.constant = largeContent }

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
        let duration = (value ? 0.34 : 0.28) * Double(abs(destination - phase))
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
        if window == nil, motionClock != nil { finishMotion() }
    }

    private func finishMotion() {
        motionClock?.invalidate()
        motionClock = nil
        motion = nil
        phase = expanded ? 1 : 0
        layoutCapsule()
        updateContentOpacity()
        if !expanded { onCollapse?() }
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
        if !visible { pointerInside = false }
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
    }
}
