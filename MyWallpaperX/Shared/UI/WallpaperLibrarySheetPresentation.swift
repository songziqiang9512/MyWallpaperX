import AppKit

/// Presentation rules only. AppKit owns the sheet's modal input and backdrop;
/// drafts, accepted asynchronous work and source permissions stay with their owners.
@MainActor enum WallpaperLibrarySheetPresentation {
    static func present(_ panel: WallpaperLibraryModalPanel, in host: NSWindow?) -> Bool {
        guard let host, host.isVisible, host.canBecomeMain || host is WallpaperLibraryModalPanel,
              permitsInput(in: host), panel.parent == nil, panel.sheetParent == nil else { return false }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.setAccessibilityModal(true)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.observeHost(host)
        host.beginSheet(panel)
        return true
    }

    static func permitsInput(in window: NSWindow?) -> Bool {
        guard let window, window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        var branch = window
        while let parent = branch.sheetParent ?? branch.parent {
            if let active = parent.attachedSheet, active !== branch { return false }
            branch = parent
        }
        return true
    }

    static func dismiss(_ panel: NSPanel) { panel.close() }

    static func topWindow(in window: NSWindow) -> NSWindow {
        if let sheet = window.attachedSheet { return topWindow(in: sheet) }
        return window
    }

    static func dismissNestedSheets(in window: NSWindow) {
        guard let sheet = window.attachedSheet else { return }
        if let panel = sheet as? WallpaperLibraryModalPanel {
            panel.close()
        } else {
            dismissNestedSheets(in: sheet)
            window.endSheet(sheet, returnCode: .cancel)
            sheet.orderOut(nil)
        }
    }
}

/// Owns the lifetime of one native sheet, without a second input monitor.
@MainActor class WallpaperLibraryModalPanel: NSPanel {
    private var isClosing = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    fileprivate func observeHost(_ host: NSWindow) {
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillClose(_:)), name: NSWindow.willCloseNotification, object: host)
    }

    @objc private func hostWillClose(_ notification: Notification) { close() }

    override func performClose(_ sender: Any?) {
        guard WallpaperLibrarySheetPresentation.permitsInput(in: self) else { return }
        if delegate?.windowShouldClose?(self) ?? true { close() }
    }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func close() {
        // Controller cleanup may synchronously dismiss this same sheet again.
        guard !isClosing else { return }
        isClosing = true
        defer { isClosing = false }
        let host = sheetParent
        WallpaperLibrarySheetPresentation.dismissNestedSheets(in: self)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: host)
        setAccessibilityModal(false)
        host?.endSheet(self, returnCode: .cancel)
        super.close()
    }
}

/// Native glass owns the shape; the presenting owner controls window transparency and shadow.
@MainActor class WallpaperPanelSurface: NSGlassEffectView {
    let bodyView = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 20
        setup()
    }

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        self.cornerRadius = cornerRadius
        setup()
    }

    required init?(coder: NSCoder) { nil }

    private func setup() {
        style = .regular
        bodyView.wantsLayer = true
        contentView = bodyView
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        refreshMaterial()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshMaterial() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refreshMaterial() }

    @objc private func refreshMaterial() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            tintColor = dark ? .black.withAlphaComponent(0.10) : .controlBackgroundColor.withAlphaComponent(0.15)
            bodyView.layer?.backgroundColor = (opaque ? NSColor.windowBackgroundColor
                : (dark ? NSColor.black.withAlphaComponent(0.18) : NSColor.white.withAlphaComponent(0.82))).cgColor
        }
    }
}

/// Shared geometry for the main window's right-edge panels. The queue and the
/// Inspector use the same surface, header and titlebar slot, so only one of
/// them can own the trailing edge at a time.
@MainActor enum TrailingPanelMetrics {
    static let headerHeight: CGFloat = 36
    /// Below this visible width the title and close control cannot lay out
    /// without a negative title gap; the header is installed once the slide
    /// has room for it.
    static let headerMinimumWidth: CGFloat = 80
    static let queuePreferredWidth: CGFloat = 270
    /// The docked Inspector is intentionally narrower than the floating host.
    static let inspectorPreferredWidth: CGFloat = 300
    /// The expanded playback capsule needs this much content width beside a
    /// panel. A panel that would cross it is narrowed instead of covering the
    /// capsule.
    static let minimumPlaybackArea: CGFloat = 436
    /// The queue's native slide: a smoothstep reveal driven by the display
    /// link. The Inspector uses the same motion so both panels feel identical.
    static let motionDuration: CFTimeInterval = 0.4

    static func width(preferred: CGFloat, available: CGFloat) -> CGFloat {
        min(preferred, max(0, available - minimumPlaybackArea))
    }

    static func motionEase(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}

/// A hosted controller that can expose a titlebar header without the shell
/// linking directly to its concrete class.
@MainActor protocol TrailingPanelHeaderProviding: AnyObject {
    var panelHeaderView: NSView? { get }
}

/// Title and close control for a right-edge panel. The host reparents this view
/// into the window's titlebar accessory so the toolbar yields to the panel.
@MainActor final class TrailingPanelHeaderView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton(frame: .zero)
    var onClose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(false)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        closeButton.bezelStyle = .glass
        closeButton.borderShape = .capsule
        closeButton.imagePosition = .imageOnly
        closeButton.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalTo: closeButton.widthAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor)
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: TrailingPanelMetrics.headerHeight)
    }

    func configure(title: String, closeHelp: String) {
        titleLabel.stringValue = title
        titleLabel.setAccessibilityLabel(title)
        closeButton.toolTip = closeHelp
        closeButton.setAccessibilityLabel(closeHelp)
    }

    @objc private func close() { onClose?() }
}

/// Shared animation demand for the trailing queue/Inspector surfaces. Steam
/// GIF cards sample this to pause decode/display while a panel is sliding.
@MainActor enum TrailingPanelMotion {
    static let didChange = Notification.Name("TrailingPanelMotionDidChange")
    private static var depth = 0
    private(set) static var isMoving = false

    static func begin() {
        depth += 1
        publish()
    }

    static func end() {
        depth = max(0, depth - 1)
        publish()
    }

    private static func publish() {
        let next = depth > 0
        guard next != isMoving else { return }
        isMoving = next
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
