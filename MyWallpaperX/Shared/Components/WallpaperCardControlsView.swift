import AppKit
import QuartzCore

@objc protocol WallpaperInspectorCardSource {
    var inspectorCardButton: NSButton { get }
    var inspectorCardID: String? { get }
    func openInspectorFromCard()
}

@objc protocol WallpaperInspectorCardActionHandling {
    func toggleInspectorFromCard(_ sender: NSView)
}

/// Presentation only. The source adapter supplies current state and commands;
/// this view does not resolve identities, select items or write user data.
final class WallpaperCardControlsView: NSView, WallpaperInspectorCardSource {
    enum PrimaryState { case apply, switching, playing, download, cancelDownload }

    let glass = WallpaperCardGlassBarView()
    let titleView = WallpaperCardMarqueeTextView()
    let detailButton = NSButton()
    let playButton = NSButton()
    @objc var inspectorCardID: String?
    var onPlay: (() -> Void)?
    var onInspect: (() -> Void)? {
        didSet { detailButton.isEnabled = onInspect != nil }
    }
    var primaryState: PrimaryState = .apply { didSet { if oldValue != primaryState { updateSymbols() } } }
    /// Sources can name an existing action such as cancelling a pending transfer.
    var primaryActionTitle: String? { didSet { if oldValue != primaryActionTitle { updateActionDescription() } } }
    private var metrics = WallpaperCardBarMetrics(cardWidth: 250)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 20
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        addSubview(glass)
        for button in [detailButton, playButton] {
            button.title = ""
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.focusRingType = .none
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            glass.addSubview(button)
        }
        (playButton.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        glass.addSubview(titleView)
        detailButton.target = self
        detailButton.action = #selector(inspect)
        detailButton.isEnabled = false
        playButton.target = self
        playButton.action = #selector(play)
        updateSymbols()
    }

    required init?(coder: NSCoder) { nil }

    func apply(title: String, metadata: String) {
        titleView.text = title
        toolTip = nil
        titleView.toolTip = nil
        titleView.setAccessibilityLabel(title)
        titleView.setAccessibilityHelp(metadata.isEmpty ? nil : metadata)
    }

    func apply(metrics: WallpaperCardBarMetrics) {
        let symbolsChanged = self.metrics.iconButtonSize != metrics.iconButtonSize
        self.metrics = metrics
        titleView.font = metrics.titleFont
        if symbolsChanged { updateSymbols() }
        needsLayout = true
    }

    func setActive(_ active: Bool) {
        titleView.setActive(active)
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
        let radius = max(8, min(14, floor((metrics.barHeight - 4) * 0.5)))
        glass.layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let size = metrics.iconButtonSize
        let y = floor((bounds.height - size) * 0.5)
        detailButton.frame = NSRect(x: metrics.barEdgeInset, y: y, width: size, height: size)
        playButton.frame = NSRect(x: bounds.width - size - metrics.barEdgeInset, y: y, width: size, height: size)
        let x = detailButton.frame.maxX + metrics.barSpacing + metrics.marqueeSideInset
        titleView.frame = NSRect(x: x, y: 0,
            width: max(0, playButton.frame.minX - metrics.barSpacing - metrics.marqueeSideInset - x), height: bounds.height)
    }

    private func updateSymbols() {
        let configuration = NSImage.SymbolConfiguration(pointSize: max(11, metrics.iconButtonSize * 0.56), weight: .medium)
        detailButton.image = NSImage(systemSymbolName: "info.circle",
            accessibilityDescription: String(localized: "Detailed Information"))?.withSymbolConfiguration(configuration)
        detailButton.contentTintColor = .labelColor
        detailButton.toolTip = String(localized: "Detailed Information")
        detailButton.setAccessibilityLabel(String(localized: "Detailed Information"))
        let playSymbol: String
        let playColor: NSColor
        switch primaryState {
        case .apply:
            playSymbol = "play.fill"; playColor = .labelColor
        case .playing:
            playSymbol = "stop.fill"; playColor = .controlAccentColor
        case .switching:
            playSymbol = "hourglass"; playColor = .labelColor
        case .download:
            playSymbol = "square.and.arrow.down"; playColor = .labelColor
        case .cancelDownload:
            playSymbol = "xmark.circle"; playColor = .labelColor
        }
        playButton.image = NSImage(systemSymbolName: playSymbol,
            accessibilityDescription: primaryTitle)?.withSymbolConfiguration(configuration)
        playButton.contentTintColor = playColor
        updateActionDescription()
    }

    private var primaryTitle: String {
        if let primaryActionTitle { return primaryActionTitle }
        switch primaryState {
        case .apply: return String(localized: "Set as Wallpaper")
        case .switching: return String(localized: "Switching Wallpaper")
        case .playing: return String(localized: "Stop Playback")
        case .download: return String(localized: "Download Wallpaper")
        case .cancelDownload: return String(localized: "Cancel Download")
        }
    }

    private func updateActionDescription() {
        playButton.toolTip = primaryTitle
        playButton.setAccessibilityLabel(primaryTitle)
    }

    @objc private func play() { onPlay?() }
    var inspectorCardButton: NSButton { detailButton }
    func openInspectorFromCard() { onInspect?() }

    @objc private func inspect() {
        if !NSApp.sendAction(#selector(WallpaperInspectorCardActionHandling.toggleInspectorFromCard(_:)), to: nil, from: self) {
            openInspectorFromCard()
        }
    }
}
