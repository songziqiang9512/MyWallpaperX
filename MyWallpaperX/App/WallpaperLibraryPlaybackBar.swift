import AppKit
import Combine

/// One visible demand on committed playback. Window and scroll presentation are
/// local to this bar; commands and cover assets remain with the shared owners.
@MainActor final class WallpaperLibraryPlaybackBar: NSObject {
    private let manager: WallpaperManager
    private let steam: SteamWorkshopService
    private weak var chrome: WallpaperLibraryPageChrome?
    private let glass = PlaybackBarGlassView()
    private let coverImage = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let playback = NSButton()
    private let next = NSButton()
    private let mute = NSButton()
    private lazy var cover = CurrentWallpaperCoverRequest(manager: manager, maxPixelSize: 112,
        videoRequest: ThumbnailRequest(width: 84, height: 84, mode: .fill)) { [weak self] in
        guard let self, self.showing else { return }
        self.setCover($0)
    }
    private var subscriptions = Set<AnyCancellable>()
    private var options = WallpaperInterfacePreferences.PlaybackBar()
    private var windowVisible = false
    private var showing = false
    private var refreshScheduled = false
    private var coverTicket: UUID?
    private var scrollHidden = false
    private var scrollDistance: CGFloat = 0
    private weak var lastScrollView: WallpaperGridScrollView?
    private var lastScrollTime: TimeInterval = 0

    init(manager: WallpaperManager, steam: SteamWorkshopService) {
        self.manager = manager
        self.steam = steam
        super.init()
    }

    func install(in chrome: WallpaperLibraryPageChrome, playbackChanges: PassthroughSubject<Void, Never>) {
        self.chrome = chrome
        let host = chrome.view
        let content = NSView()
        let labels = NSStackView(views: [title, status])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for label in [title, status] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.maximumNumberOfLines = 1
        }
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        coverImage.wantsLayer = true
        coverImage.layer?.cornerRadius = 9
        coverImage.layer?.masksToBounds = true
        coverImage.imageScaling = .scaleProportionallyUpOrDown
        coverImage.setAccessibilityElement(false)
        setCover(nil)
        configure(previous, "backward.end.fill", String(localized: "Previous Wallpaper"), #selector(goPrevious))
        configure(playback, "play.fill", String(localized: "Resume Wallpaper"), #selector(togglePlayback))
        configure(next, "forward.end.fill", String(localized: "Next Wallpaper"), #selector(goNext))
        configure(mute, "speaker.wave.2.fill", String(localized: "Mute"), #selector(toggleMute))
        let controls = NSStackView(views: [previous, playback, next])
        controls.spacing = 2
        let row = NSStackView(views: [coverImage, labels, controls, mute])
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)
        glass.contentView = content
        glass.style = .regular
        glass.cornerRadius = 30
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.wantsLayer = true
        glass.isHidden = true
        glass.onHidden = { [weak self] in
            self?.coverTicket = nil
            self?.setCover(nil)
            self?.chrome?.setNoticeBottomClearance(0)
        }
        host.addSubview(glass)
        let preferredWidth = glass.widthAnchor.constraint(equalToConstant: 480)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            glass.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -36),
            preferredWidth, glass.heightAnchor.constraint(equalToConstant: 60),
            glass.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            coverImage.widthAnchor.constraint(equalToConstant: 42),
            coverImage.heightAnchor.constraint(equalTo: coverImage.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor)
        ])

        WallpaperInterfaceSettings.shared.publisher(for: \.playbackBar).sink { [weak self] in self?.applyOptions($0) }
            .store(in: &subscriptions)
        playbackChanges.sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
        PlaybackCommandMultiplexer.shared.pauseSnapshots.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &subscriptions)
        manager.$settings.map { $0.autoSwitchEnabled && ($0.sequentialPlayback || $0.randomPlayback) }
            .removeDuplicates().dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        steam.$launchPendingRecordID.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        steam.$downloads.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        steam.$previewReloadToken.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .playbackMuteStateDidChange).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        manager.thumbnailReadyPublisher.receive(on: DispatchQueue.main)
            .sink { [weak self] path in
                guard let self, self.showing else { return }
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

    private func refresh(animated: Bool) {
        guard windowVisible, options.enabled, !scrollHidden else { setShowing(false, animated: animated); return }
        let state = StatusBarPanelPresentation.capture(manager: manager, service: steam)
        let active = state.content != .none
        let visible = active || !options.requiresWallpaper
        setShowing(visible, animated: animated)
        guard visible else { return }
        let ticket = manager.playbackSwitch.committed?.ticket
        if coverTicket != ticket?.id {
            coverTicket = ticket?.id
            cover.releasePreview()
        }
        var label = state.content.title
        if ticket?.runtime == .systemStill, let session = manager.libraryPlaybackSequence.committed, session.ticket == ticket,
           let record = OnlineImageLibrary.shared.record(for: session.reference) { label = record.title }
        title.stringValue = label
        title.toolTip = label
        status.isHidden = !active && !state.isSwitching
        if !status.isHidden { status.stringValue = state.status; status.toolTip = state.status }
        previous.isEnabled = state.canNavigate
        next.isEnabled = state.canNavigate
        playback.isEnabled = state.canTogglePlayback
        mute.isEnabled = state.content.isDynamic
        setSymbol(state.isUserPaused || !state.canTogglePlayback ? "play.fill" : "pause.fill",
                  label: state.canTogglePlayback ? state.playbackHelp : String(localized: "Play"), on: playback)
        setSymbol(state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                  label: state.isMuted ? String(localized: "Unmute") : String(localized: "Mute"), on: mute)
        cover.update(state.content, refreshToken: steam.previewReloadToken)
    }

    private func setShowing(_ visible: Bool, animated: Bool) {
        // Closing the window must finish an exit that may still be animating.
        guard showing != visible || (!animated && glass.isHidden == visible) else { return }
        showing = visible
        if visible { chrome?.setNoticeBottomClearance(70) }
        else { cover.releasePreview() }
        glass.setPresented(visible, animated: animated && windowVisible)
    }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        setSymbol(symbol, label: label, on: button)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.target = self
        button.action = action
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    private func setSymbol(_ symbol: String, label: String, on button: NSButton) {
        guard button.toolTip != label else { return }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func setCover(_ image: NSImage?) {
        coverImage.image = image ?? NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)
        coverImage.contentTintColor = image == nil ? .secondaryLabelColor : nil
    }

    @objc private func goPrevious() { CrossRuntimeWallpaperNavigator.navigate(.previous) }
    @objc private func goNext() { CrossRuntimeWallpaperNavigator.navigate(.next) }
    @objc private func togglePlayback() { manager.performSystemHotkeyAction(.playPause) }
    @objc private func toggleMute() { manager.performSystemHotkeyAction(.muteToggle) }
}

private final class PlaybackBarGlassView: NSGlassEffectView {
    var onHidden: (() -> Void)?
    private var presented = false
    private var transition = 0

    override func hitTest(_ point: NSPoint) -> NSView? {
        presented && NSApp.currentEvent?.type != .scrollWheel ? super.hitTest(point) : nil
    }

    func setPresented(_ visible: Bool, animated: Bool) {
        presented = visible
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
