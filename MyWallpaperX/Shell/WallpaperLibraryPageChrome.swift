import AppKit

enum PageChromeEmptyActionIdentity: Hashable {
    case importPage(WallpaperLibraryPage)
    case clearFilters(WallpaperLibraryPage)
    case clearSearch
}

/// Standard native labels and buttons around the content. No media, query or
/// relationship owner lives here; every action is an injected fixed command.
final class WallpaperLibraryPageChrome: NSViewController {
    let content: NSViewController
    private let notice = WallpaperGridNoticeView()
    private let empty = WallpaperLibraryEmptyStackView()
    private let emptyIcon = NSImageView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let actions = NSStackView()
    private let actionRow = NSView()
    private var handlers: [() -> Void] = []

    init(content: NSViewController) { self.content = content; super.init(nibName: nil, bundle: nil) }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = WallpaperLibraryChromeView()
        addChild(content)
        let child = content.view
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 14
        empty.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.distribution = .fill
        actions.setHuggingPriority(.required, for: .horizontal)
        actions.spacing = 12
        actions.translatesAutoresizingMaskIntoConstraints = false
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.addSubview(actions)
        empty.addArrangedSubview(emptyIcon)
        empty.addArrangedSubview(emptyLabel)
        empty.addArrangedSubview(actionRow)
        view.addSubview(empty)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor), child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: child.safeAreaLayoutGuide.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: child.safeAreaLayoutGuide.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: child.safeAreaLayoutGuide.widthAnchor, constant: -48),
            emptyIcon.widthAnchor.constraint(equalToConstant: 44), emptyIcon.heightAnchor.constraint(equalToConstant: 44),
            actionRow.widthAnchor.constraint(equalTo: empty.widthAnchor),
            actions.centerXAnchor.constraint(equalTo: actionRow.centerXAnchor),
            actions.topAnchor.constraint(equalTo: actionRow.topAnchor),
            actions.bottomAnchor.constraint(equalTo: actionRow.bottomAnchor),
            actions.leadingAnchor.constraint(greaterThanOrEqualTo: actionRow.leadingAnchor),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: actionRow.trailingAnchor)
        ])
        notice.attach(to: view)
    }

    func update(notices messages: [String], empty message: String?, symbol: String = "photo.on.rectangle",
                noticeActions noticeCommands: [(String, () -> Void)] = [], actions commands: [(String, () -> Void)] = [],
                errorEvent: UInt64 = 0, noticeActionIdentities: [AnyHashable]? = nil,
                actionIdentities: [AnyHashable]? = nil) {
        loadViewIfNeeded()
        notice.update(messages: messages, actions: noticeCommands, event: errorEvent,
                      actionIdentities: noticeActionIdentities)
        empty.isHidden = message == nil
        emptyLabel.stringValue = message ?? ""
        emptyIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        handlers = commands.map(\.1)
        replaceButtons(in: actions, commands: commands, action: #selector(invoke(_:)),
                       identities: actionIdentities)
    }

    private func replaceButtons(in stack: NSStackView, commands: [(String, () -> Void)], action: Selector,
                                identities: [AnyHashable]? = nil) {
        let identities = identities?.count == commands.count ? identities! : commands.map { AnyHashable($0.0) }
        var existing: [AnyHashable: IdentifiedActionButton] = [:]
        for case let button as IdentifiedActionButton in stack.arrangedSubviews {
            if let identity = button.actionIdentity { existing[identity] = button }
        }
        var retained = Set<AnyHashable>()
        var ordered: [IdentifiedActionButton] = []
        for (index, command) in commands.enumerated() {
            let identity = identities[index]
            let button: IdentifiedActionButton
            if let old = existing[identity], !retained.contains(identity) {
                button = old
            } else {
                button = IdentifiedActionButton(title: command.0, target: self, action: action)
                if stack === actions {
                    WallpaperLibraryControlStyle.capsule(button, bezelStyle: .glass)
                } else {
                    button.bezelStyle = .rounded
                }
            }
            button.title = command.0
            button.actionIdentity = identity
            button.tag = index
            retained.insert(identity)
            ordered.append(button)
        }
        for case let button as IdentifiedActionButton in stack.arrangedSubviews
        where button.actionIdentity.map({ !retained.contains($0) }) ?? true {
            if view.window?.firstResponder === button { view.window?.makeFirstResponder(nil) }
            button.removeFromSuperview()
        }
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0) }
        for button in ordered { stack.addArrangedSubview(button) }
    }

    /// The queue and the Inspector share one trailing slot; whichever panel is
    /// visible owns the notice's avoidance inset.
    func setTrailingPanelOcclusion(_ width: CGFloat) {
        notice.setTrailingOcclusion(width)
    }

    func setNoticeBottomClearance(_ clearance: CGFloat) { notice.setBottomClearance(clearance) }
    var onDirectGridScroll: ((WallpaperGridScrollView, CGFloat, TimeInterval) -> Void)? {
        get { (view as? WallpaperLibraryChromeView)?.onDirectGridScroll }
        set { (view as? WallpaperLibraryChromeView)?.onDirectGridScroll = newValue }
    }

    /// Only the current enabled notice controls may stay interactive beside the
    /// Inspector panel. Content, empty-state actions and removed controls do not.
    func permitsNoticeInteraction(at windowPoint: NSPoint) -> Bool {
        notice.permitsInteraction(at: windowPoint)
    }

    @objc private func invoke(_ sender: NSButton) {
        guard view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor, sender.isEnabled,
              !empty.isHidden, actions.arrangedSubviews.contains(where: { $0 === sender }), handlers.indices.contains(sender.tag) else { return }
        handlers[sender.tag]()
    }

}

private final class WallpaperLibraryChromeView: NSView, WallpaperGridScrollHost {
    var onDirectGridScroll: ((WallpaperGridScrollView, CGFloat, TimeInterval) -> Void)?
}

final class WallpaperPlaylistHeaderView: NSView {
    private let cover = WallpaperPlaylistHeaderCoverView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let titleRow = NSStackView()
    private let descriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let text = NSStackView()
    private let buttons = NSStackView()
    private let content = NSStackView()
    private var actions: [() -> Void] = []
    private var coverWidth: NSLayoutConstraint!
    private static let verticalInset: CGFloat = 16
    private static let imageTextSpacing: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 12
        cover.layer?.masksToBounds = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.maximumNumberOfLines = 1
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 8
        titleRow.setHuggingPriority(.required, for: .horizontal)
        titleRow.addArrangedSubview(title)
        titleRow.addArrangedSubview(countLabel)
        descriptionLabel.font = .systemFont(ofSize: 13)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.maximumNumberOfLines = 3
        descriptionLabel.lineBreakMode = .byWordWrapping
        descriptionLabel.cell?.truncatesLastVisibleLine = true
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descriptionLabel.isHidden = true
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 8
        text.translatesAutoresizingMaskIntoConstraints = false
        buttons.spacing = 10
        text.addArrangedSubview(titleRow)
        text.addArrangedSubview(descriptionLabel)
        text.addArrangedSubview(buttons)
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = Self.imageTextSpacing
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(cover)
        content.addArrangedSubview(text)
        addSubview(content)
        coverWidth = cover.widthAnchor.constraint(equalToConstant: 72)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: WallpaperLibraryGridMetrics.edgeInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -WallpaperLibraryGridMetrics.edgeInset),
            content.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInset),
            coverWidth, cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleRow.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
            descriptionLabel.widthAnchor.constraint(equalTo: text.widthAnchor)
        ])
        cover.updateBackground()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// The grid supplies its actual clip width before applying any new header
    /// geometry. Measuring the native stack avoids inheriting the old host's
    /// fixed height, and the image never contributes a changing intrinsic size.
    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        coverWidth.constant = width < 600 ? 64 : 72
        let textWidth = max(1, width - WallpaperLibraryGridMetrics.edgeInset * 2
            - coverWidth.constant - Self.imageTextSpacing)
        title.preferredMaxLayoutWidth = max(1, textWidth - countLabel.intrinsicContentSize.width - titleRow.spacing)
        descriptionLabel.preferredMaxLayoutWidth = textWidth
        return ceil(content.fittingSize.height + Self.verticalInset * 2)
    }

    func update(name: String, summary: String, image: NSImage?, canPlay: Bool, canAdd: Bool,
                descriptionText: String? = nil, playableCount: Int? = nil,
                play: @escaping () -> Void, random: @escaping () -> Void, add: @escaping () -> Void) {
        title.stringValue = name
        title.toolTip = name
        countLabel.stringValue = summary
        countLabel.setAccessibilityLabel(summary)
        let description = descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        descriptionLabel.stringValue = description
        descriptionLabel.isHidden = description.isEmpty
        descriptionLabel.setAccessibilityLabel(description)
        cover.image = image ?? NSImage(systemSymbolName: WallpaperLibrarySymbols.playlist, accessibilityDescription: String(localized: "Playlist Cover"))
        cover.contentTintColor = image == nil ? .controlAccentColor : nil
        actions = [play, random, add]
        if buttons.arrangedSubviews.isEmpty {
            for (tag, label, symbol, accessible) in [(1, "", "shuffle", String(localized: "Shuffle")), (0, String(localized: "Play"), "play.fill", String(localized: "Play")), (2, "", "plus", String(localized: "Add Wallpaper"))] {
                let button = NSButton(title: label, target: self, action: #selector(invoke(_:)))
                WallpaperLibraryControlStyle.capsule(button, bezelStyle: .flexiblePush)
                button.controlSize = .large
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                button.imagePosition = label.isEmpty ? .imageOnly : .imageLeading
                button.contentTintColor = .controlAccentColor
                button.setAccessibilityLabel(accessible)
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: tag == 0 ? 112 : 36).isActive = true
                button.heightAnchor.constraint(equalToConstant: 28).isActive = true
                button.tag = tag
                buttons.addArrangedSubview(button)
            }
        }
        for case let button as NSButton in buttons.arrangedSubviews {
            button.isEnabled = button.tag == 2 ? canAdd : canPlay
            let scope = playableCount.map { String(localized: " the \($0) playable wallpapers in the current results") } ?? String(localized: " the currently displayed wallpaper")
            let help = button.tag == 2 ? String(localized: "Add wallpapers from local files or downloads") : (button.tag == 1 ? String(localized: "Shuffle") : String(localized: "Play")) + scope
            button.toolTip = help
            button.setAccessibilityHelp(help)
        }
    }
    @objc private func invoke(_ sender: NSButton) { if actions.indices.contains(sender.tag) { actions[sender.tag]() } }
}

private final class WallpaperPlaylistHeaderCoverView: NSImageView {
    // A template symbol's alignment metrics must not grow the actual cover
    // beyond the square selected by the header's native layout.
    override var alignmentRectInsets: NSEdgeInsets { .init() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
    }
}

private final class IdentifiedActionButton: NSButton {
    var actionIdentity: AnyHashable?
}
