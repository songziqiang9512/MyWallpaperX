import AppKit
import Combine

/// A compact projection of committed playback. The expanded controls reuse the
/// library commands, cover cache and the menu bar's playback control.
@MainActor final class WallpaperLibraryPlaybackBar: NSObject, NSPopoverDelegate {
    private let manager: WallpaperManager
    private let steam: SteamWorkshopService
    private let workspace: WallpaperLibraryWorkspace
    private let commands: WallpaperLibraryCommands
    private weak var chrome: WallpaperLibraryPageChrome?
    private let glass = PlaybackBarGlassView()
    private let compact = PlaybackBarCompactButton()
    private let coverImage = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let type = NSTextField(labelWithString: "")
    private let previous = StatusBarPanelSymbolButton(symbol: "backward.end.fill", help: String(localized: "Previous Wallpaper"), size: 17)
    private let playback = StatusBarPanelSymbolButton(symbol: "pause.fill", help: String(localized: "Pause Wallpaper"),
                                                       surface: .glassWell, size: 18)
    private let next = StatusBarPanelSymbolButton(symbol: "forward.end.fill", help: String(localized: "Next Wallpaper"), size: 17)
    private let mode = StatusBarPanelSymbolButton(symbol: "repeat.1", help: String(localized: "Playback Method"), size: 17)
    private let favorite = StatusBarPanelSymbolButton(symbol: "heart", help: String(localized: "Add to Favorites"), surface: .favorite, size: 18)
    private let more = StatusBarPanelSymbolButton(symbol: "ellipsis", help: String(localized: "More"), size: 20)
    private let volume = StatusBarPanelSymbolButton(symbol: "speaker.wave.2.fill", help: String(localized: "Volume"), size: 17)
    private let row = NSStackView()
    private var width: NSLayoutConstraint!
    private var height: NSLayoutConstraint!
    private var volumePanel: PlaybackBarVolumePanel?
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

    func install(in chrome: WallpaperLibraryPageChrome) {
        self.chrome = chrome
        let host = chrome.view
        let content = NSView()
        compact.isBordered = false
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
        coverImage.wantsLayer = true
        coverImage.layer?.cornerRadius = 8
        coverImage.layer?.masksToBounds = true
        coverImage.imageScaling = .scaleProportionallyUpOrDown
        coverImage.setAccessibilityElement(false)
        setCover(nil)

        let transport = NSStackView(views: [previous, playback, next, mode])
        let actions = NSStackView(views: [favorite, more, volume])
        transport.spacing = 5
        actions.spacing = 4
        transport.setHuggingPriority(.required, for: .horizontal)
        actions.setHuggingPriority(.required, for: .horizontal)
        for (button, action) in [(previous, #selector(goPrevious)), (playback, #selector(togglePlayback)),
            (next, #selector(goNext)), (mode, #selector(cycleMode)), (favorite, #selector(toggleFavorite)),
            (more, #selector(openMenu)), (volume, #selector(openVolume))] {
            button.target = self
            button.action = action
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
        row.isHidden = true
        content.addSubview(row)

        glass.contentView = content
        glass.style = .regular
        glass.cornerRadius = 16
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.wantsLayer = true
        glass.isHidden = true
        glass.onHover = { [weak self] over in
            guard let self else { return }
            self.hovering = over
            self.updateExpansion()
        }
        glass.onEscape = { [weak self] in self?.collapseFromKeyboard() }
        glass.onHidden = { [weak self] in
            guard let self else { return }
            self.hovering = false
            self.setExpanded(false, animated: false)
            self.chrome?.setNoticeBottomClearance(0)
        }
        host.addSubview(glass)
        width = glass.widthAnchor.constraint(equalToConstant: 140)
        width.priority = .defaultHigh
        height = glass.heightAnchor.constraint(equalToConstant: 32)
        let rowWidth = row.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40)
        rowWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            glass.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -36),
            width, height, glass.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            compact.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 13),
            compact.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -13),
            compact.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor, constant: 4),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor), rowWidth,
            coverImage.widthAnchor.constraint(equalToConstant: 42), coverImage.heightAnchor.constraint(equalTo: coverImage.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor), type.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor)
        ])

        WallpaperInterfaceSettings.shared.publisher(for: \.playbackBar).sink { [weak self] in self?.applyOptions($0) }
            .store(in: &subscriptions)
        workspace.playbackChanges.sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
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

    private var permitsInput: Bool { showing && WallpaperLibrarySheetPresentation.permitsInput(in: glass.window) }

    private func refresh(animated: Bool) {
        guard windowVisible, options.enabled, !scrollHidden else { setShowing(false, animated: animated); return }
        let state = StatusBarPanelPresentation.capture(manager: manager, service: steam)
        let active = state.content != .none
        guard active || !options.requiresWallpaper else { setShowing(false, animated: animated); return }
        let ticket = manager.playbackSwitch.committed?.ticket
        reference = manager.libraryPlaybackSequence.committed.flatMap { $0.ticket == ticket ? $0.reference : nil }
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
        width.constant = expanded ? expandedWidth : compactWidth
        setShowing(true, animated: animated)
        guard expanded else { return }

        if coverTicket != ticket?.id {
            coverTicket = ticket?.id
            cover.releasePreview()
        }
        previous.isEnabled = state.canNavigate
        next.isEnabled = state.canNavigate
        playback.isEnabled = state.canTogglePlayback
        setSymbol(state.isUserPaused || !state.canTogglePlayback ? "play.fill" : "pause.fill",
                  label: state.canTogglePlayback ? state.playbackHelp : String(localized: "Play"), on: playback)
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
        volume.isEnabled = state.content.isDynamic
        let speaker = state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        setSymbol(speaker, label: String(localized: "Volume"), on: volume)
        if volume.isEnabled { applyVolume(state.displayedVolume, muted: state.isMuted) }
        else { volumePanel?.popover.close() }
        cover.update(state.content, refreshToken: steam.previewReloadToken)
    }

    private var compactWidth: CGFloat {
        min(358, max(120, ceil(compact.attributedTitle.size().width) + 36))
    }

    private var expandedWidth: CGFloat { min(516, max(452, ceil(title.intrinsicContentSize.width) + 358)) }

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
        let pointerOrPanel = hovering || menuTracking || volumePanel?.popover.isShown == true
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
        guard expanded != value else { return }
        expanded = value
        compact.isHidden = value
        row.isHidden = !value
        width.constant = value ? expandedWidth : compactWidth
        height.constant = value ? 60 : 32
        glass.cornerRadius = height.constant / 2
        if showing { chrome?.setNoticeBottomClearance(height.constant + 10) }
        if animated, let host = glass.superview, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.allowsImplicitAnimation = true
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                host.layoutSubtreeIfNeeded()
            }
        }
        if value {
            refresh(animated: false)
        } else {
            focusDeparture = nil
            cover.releasePreview()
            coverTicket = nil
            setCover(nil)
        }
    }

    private func setShowing(_ visible: Bool, animated: Bool) {
        guard showing != visible || (!animated && glass.isHidden == visible) else { return }
        showing = visible
        if visible { chrome?.setNoticeBottomClearance(height.constant + 10) }
        else { volumePanel?.popover.close() }
        glass.setPresented(visible, animated: animated && windowVisible)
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
        volumePanel?.update(volume: percent, muted: muted)
    }

    @objc private func openFromKeyboard() {
        guard permitsInput else { return }
        setExpanded(true, animated: true)
        let first = [playback, previous, mode, favorite, more, volume].first(where: \.isEnabled) as NSView?
        glass.window?.makeFirstResponder(first ?? glass)
        updateExpansion()
    }

    private func collapseFromKeyboard() {
        hovering = false
        volumePanel?.popover.close()
        setExpanded(false, animated: true)
        glass.window?.makeFirstResponder(compact)
    }

    @objc private func goPrevious() { if permitsInput { CrossRuntimeWallpaperNavigator.navigate(.previous) } }
    @objc private func goNext() { if permitsInput { CrossRuntimeWallpaperNavigator.navigate(.next) } }
    @objc private func togglePlayback() { if permitsInput { manager.performSystemHotkeyAction(.playPause) } }
    @objc private func cycleMode() { if permitsInput { manager.cyclePlaybackMode(); scheduleRefresh() } }
    @objc private func toggleFavorite() {
        if permitsInput, let reference, coverTicket == manager.playbackSwitch.committed?.ticket.id {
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
        menuTracking = true
        menu.popUp(positioning: nil, at: NSPoint(x: more.bounds.midX, y: more.bounds.maxY), in: more)
        menuTracking = false
        updateExpansion()
    }

    @objc private func openVolume() {
        guard permitsInput else { return }
        let panel = volumePanel ?? PlaybackBarVolumePanel(manager: manager)
        volumePanel = panel
        panel.popover.delegate = self
        if panel.popover.isShown { panel.popover.close(); return }
        let muted = PlaybackMuteState.shared.isMuted
        panel.update(volume: muted ? 0 : manager.settings.volume, muted: muted)
        panel.popover.show(relativeTo: volume.bounds, of: volume, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) { updateExpansion() }
}

@MainActor private final class PlaybackBarVolumePanel: NSObject {
    let popover = NSPopover()
    let manager: WallpaperManager
    private let slider = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let percent = NSTextField(labelWithString: "")
    private let mute = StatusBarPanelSymbolButton(symbol: "speaker.slash.fill", help: String(localized: "Mute"))

    init(manager: WallpaperManager) {
        self.manager = manager
        super.init()
        slider.target = self
        slider.action = #selector(changeVolume)
        slider.isContinuous = true
        slider.setAccessibilityLabel(String(localized: "Volume"))
        mute.target = self
        mute.action = #selector(toggleMute)
        percent.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        percent.alignment = .right
        let row = NSStackView(views: [mute, slider, percent])
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 46))
        view.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            mute.widthAnchor.constraint(equalToConstant: 22), mute.heightAnchor.constraint(equalToConstant: 26),
            percent.widthAnchor.constraint(equalToConstant: 30)
        ])
        let controller = NSViewController()
        controller.view = view
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        popover.behavior = .transient
    }

    func update(volume: Double, muted: Bool) {
        slider.doubleValue = volume
        percent.stringValue = "\(Int(volume.rounded()))%"
        let label = muted ? String(localized: "Unmute") : String(localized: "Mute")
        mute.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: nil)
        mute.toolTip = label
        mute.setAccessibilityLabel(label)
    }

    @objc private func changeVolume() { manager.setPlaybackVolumeFromControl(slider.doubleValue.rounded()) }
    @objc private func toggleMute() { manager.performSystemHotkeyAction(.muteToggle) }
}

private final class PlaybackBarCompactButton: NSButton {
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: -9, dy: -4) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 13, yRadius: 13).fill()
    }
}

private final class PlaybackBarGlassView: NSGlassEffectView {
    var onHidden: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onEscape: (() -> Void)?
    private var pointerInside = false
    private var presented = false
    private var transition = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInActiveApp], owner: self, userInfo: nil))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { updatePointer(inside: true) }
    override func mouseMoved(with event: NSEvent) { updatePointer(inside: true) }
    override func mouseExited(with event: NSEvent) { updatePointer(inside: false) }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    private func updatePointer(inside: Bool) {
        guard pointerInside != inside else { return }
        pointerInside = inside
        onHover?(inside)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        presented && NSApp.currentEvent?.type != .scrollWheel ? super.hitTest(point) : nil
    }

    func setPresented(_ visible: Bool, animated: Bool) {
        presented = visible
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
        isHidden = !visible
        if visible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.transform = CATransform3DIdentity
            layer?.opacity = 1
            CATransaction.commit()
        } else { onHidden?() }
    }
}
