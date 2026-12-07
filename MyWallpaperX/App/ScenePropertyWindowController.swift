import AppKit

/// Retains the existing Scene entry point; all property windows share one glass host.
@MainActor
final class ScenePropertyWindowController {
    static let shared = ScenePropertyWindowController()
    func show(record: SteamWorkshopDownloadRecord, context: SteamWorkshopScenePropertyContext) {
        let panel = SteamWorkshopPropertyPanelController.shared
        if let current = panel.sceneEditor,
           current.record.id == record.id, current.record.title == record.title,
           current.record.updatedAt == record.updatedAt,
           current.record.folderURL.standardizedFileURL == record.folderURL.standardizedFileURL,
           current.displayLanguageVersion == WorkshopPropertyDisplayResolver.languageVersion,
           current.context.hasSameEditorProjection(as: context) { return }
        let editor = SteamWorkshopScenePropertyEditorView(record: record, context: context)
        panel.show(title: String(localized: "Scene Property Adjustments"), subtitle: record.title, content: editor)
    }
}

@MainActor
final class SteamWorkshopPropertyPanelController: NSWindowController, NSWindowDelegate {
    static let shared = SteamWorkshopPropertyPanelController()
    private let card = InspectorHostCardView()
    private(set) var presentationID: UUID?
    fileprivate var sceneEditor: SteamWorkshopScenePropertyEditorView? {
        (window as? PropertyPanel)?.keyTraversal as? SteamWorkshopScenePropertyEditorView
    }
    private var retainedController: AnyObject?
    private var cardHeightConstraint: NSLayoutConstraint?
    private weak var mainWindow: NSWindow?
    private var resizeObserver: NSObjectProtocol?

    private init() {
        let panel = PropertyPanel(contentRect: NSRect(x: 0, y: 0, width: InspectorHostRequest.defaultPreferredWidth, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.level = .normal
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: InspectorHostRequest.defaultPreferredWidth, height: 620)
        panel.maxSize = panel.minSize
        card.drawsShadow = false
        card.panelCornerRadius = 14
        card.stretchesHostedContent = true
        // Clip the window's backing surface as well as the inner glass. The
        // shadow belongs to NSWindow and is not clipped by this content layer.
        card.layer?.masksToBounds = true
        panel.contentView = card
        cardHeightConstraint = card.heightAnchor.constraint(equalToConstant: 620)
        cardHeightConstraint?.isActive = true
        card.compactHeader = true
        super.init(window: panel)
        panel.delegate = self
        card.onClose = { [weak self] in self?.close() }
    }
    required init?(coder: NSCoder) { nil }
    @discardableResult
    func showMessage(title: String, subtitle: String, message: String, retaining controller: AnyObject? = nil) -> UUID {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        return show(title: title, subtitle: subtitle, content: label, centersContent: true, retaining: controller)
    }
    @discardableResult
    func show(title: String, subtitle: String, content: NSView, centersContent: Bool = false,
              retaining controller: AnyObject? = nil) -> UUID {
        let id = UUID()
        presentationID = id
        retainedController = controller
        (window as? PropertyPanel)?.keyTraversal = content as? WorkshopPropertyKeyTraversal
        let body = NSStackView()
        body.orientation = .vertical
        // The title keeps its natural height; the editor fills the remaining
        // window instead of stopping at its 400pt intrinsic height.
        body.distribution = .fill
        body.setHuggingPriority(.defaultLow, for: .vertical)
        body.alignment = .leading
        body.spacing = 6
        let itemTitle = NSTextField(wrappingLabelWithString: subtitle)
        itemTitle.alignment = .center
        itemTitle.font = .systemFont(ofSize: 12)
        itemTitle.textColor = .secondaryLabelColor
        itemTitle.maximumNumberOfLines = 2
        itemTitle.setContentHuggingPriority(.required, for: .vertical)
        itemTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        body.addArrangedSubview(itemTitle)
        let separator = NSBox()
        separator.boxType = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        separator.setAccessibilityIdentifier("property-header-separator")
        body.addArrangedSubview(separator)
        let contentHost: NSView
        if centersContent {
            contentHost = NSView()
            content.translatesAutoresizingMaskIntoConstraints = false
            contentHost.addSubview(content)
        } else {
            contentHost = content
        }
        body.addArrangedSubview(contentHost)
        for child in [itemTitle, separator, contentHost] {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        card.headerTitleOverride = title
        card.configure(request: InspectorHostRequest(token: InspectorCardToken(module: .steamWorkshop, cardID: "properties"), title: title, subtitle: subtitle, chromeStyle: .infoPanel), hostedContentView: body)
        if centersContent {
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                content.widthAnchor.constraint(equalTo: contentHost.widthAnchor),
                content.topAnchor.constraint(greaterThanOrEqualTo: contentHost.topAnchor),
                content.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor)
            ])
        }
        guard let window else { return id }
        window.title = title
        if mainWindow == nil {
            mainWindow = NSApp.windows.first { $0.identifier?.rawValue == "MainWindow" }
        }
        layoutBesideMainWindow()
        installResizeObserver()
        focus()
        return id
    }

    /// The property panel fills the measured space between the toolbar and the
    /// playback bar, instead of copying the docked Inspector's full height.
    private func layoutBesideMainWindow() {
        guard let window, let main = mainWindow, let root = main.contentView,
              let detail = inspector(in: root) else {
            window?.center()
            return
        }
        let contentFrame = main.convertToScreen(main.contentLayoutRect)
        let detailFrame = main.convertToScreen(detail.convert(detail.bounds, to: nil))
        let width = detailFrame.width
        let top = contentFrame.maxY - 12
        let playbackBar = find(identifier: "WallpaperPlaybackBar", in: root)
        let playbackFrame = playbackBar.map { main.convertToScreen($0.convert($0.bounds, to: nil)) }
        let bottom = (playbackFrame?.maxY ?? contentFrame.minY + 84) + 12
        let height = max(160, top - bottom)
        let size = NSSize(width: width, height: height)
        cardHeightConstraint?.constant = height
        window.minSize = size
        window.maxSize = size
        let screen = main.screen?.visibleFrame ?? detailFrame
        let origin = NSPoint(
            x: max(screen.minX, detailFrame.minX - width - 12),
            y: max(screen.minY, min(bottom, screen.maxY - height)))
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func installResizeObserver() {
        guard resizeObserver == nil, let mainWindow else { return }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: mainWindow, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutBesideMainWindow() }
        }
    }

    private func inspector(in view: NSView) -> InspectorHostCardView? {
        if let card = view as? InspectorHostCardView, !card.isHidden { return card }
        return view.subviews.lazy.compactMap { self.inspector(in: $0) }.first
    }

    private func find(identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        for child in view.subviews {
            if let found = self.find(identifier: identifier, in: child) { return found }
        }
        return nil
    }
    func focus() { window?.makeKeyAndOrderFront(nil) }

    func windowWillClose(_ notification: Notification) {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        mainWindow = nil
        window?.makeFirstResponder(nil)
        card.configure(request: nil, hostedContentView: nil)
        retainedController = nil
        presentationID = nil
        (window as? PropertyPanel)?.keyTraversal = nil
    }
    private final class PropertyPanel: NSPanel {
        weak var keyTraversal: WorkshopPropertyKeyTraversal?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { close() }
        override func sendEvent(_ event: NSEvent) {
            // Native controls can consume Tab without calling selectNextKeyView.
            if event.type == .keyDown,
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               event.charactersIgnoringModifiers == "\t" || event.charactersIgnoringModifiers == "\u{19}",
               (firstResponder as? NSTextView)?.hasMarkedText() != true,
               keyTraversal?.focusNextPropertyControl(from: firstResponder, reverse: event.modifierFlags.contains(.shift)) == true {
                return
            }
            super.sendEvent(event)
        }
        override func selectNextKeyView(_ sender: Any?) {
            if keyTraversal?.focusNextPropertyControl(from: firstResponder, reverse: false) != true {
                super.selectNextKeyView(sender)
            }
        }
        override func selectPreviousKeyView(_ sender: Any?) {
            if keyTraversal?.focusNextPropertyControl(from: firstResponder, reverse: true) != true {
                super.selectPreviousKeyView(sender)
            }
        }
    }
}
