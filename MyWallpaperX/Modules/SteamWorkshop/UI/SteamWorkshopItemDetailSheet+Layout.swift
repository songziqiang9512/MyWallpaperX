import AppKit

extension AppKitSteamWorkshopItemDetailView {
    func verticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func spacer() -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func label(_ text: String, font: NSFont, color: NSColor, lines: Int) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }





    func notice(icon: String, text: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let imageView = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage())
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        imageView.contentTintColor = .secondaryLabelColor
        row.addArrangedSubview(imageView)
        row.addArrangedSubview(label(text, font: .systemFont(ofSize: 12, weight: .semibold), color: .secondaryLabelColor, lines: 0))
        return row
    }

    func errorNotice(message: String, retry: @escaping () -> Void) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        let textStack = verticalStack(spacing: 4)
        textStack.addArrangedSubview(label(String(localized: "Couldn’t Load Full Details"), font: .systemFont(ofSize: 12, weight: .semibold), color: .labelColor, lines: 1))
        textStack.addArrangedSubview(label(message, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, lines: 2))
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(spacer())
        let button = SteamWorkshopDetailClosureButton(title: String(localized: "Retry"), actionHandler: retry)
        button.bezelStyle = .rounded
        row.addArrangedSubview(button)
        return row
    }

    func footerButton(title: String, symbolName: String, kind: InspectorFooterButtonKind,
                              target: AnyObject?, action: Selector?, centersContent: Bool = false) -> InspectorFooterButton {
        InspectorFooterButton(title: title, image: NSImage(systemSymbolName: symbolName, accessibilityDescription: title),
            kind: kind, target: target, action: action, centersContent: centersContent)
    }

    func footerIconButton(symbolName: String, help: String, action: Selector) -> InspectorFooterButton {
        let button = InspectorFooterButton(title: "", image: NSImage(systemSymbolName: symbolName, accessibilityDescription: help), kind: .secondary, target: self, action: action)
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
    }
}

private final class SteamWorkshopDetailClosureButton: NSButton {
    private let actionHandler: () -> Void

    init(title: String, actionHandler: @escaping () -> Void) {
        self.actionHandler = actionHandler
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(runAction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    @objc private func runAction() {
        actionHandler()
    }
}
