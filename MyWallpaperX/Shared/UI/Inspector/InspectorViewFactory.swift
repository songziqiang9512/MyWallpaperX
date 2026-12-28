//
//  InspectorViewFactory.swift
//  MyWallpaperX
//

import AppKit

/// Shared inspector chrome builders used by both the video and static-image
/// libraries. Concrete preview surfaces stay with their owning module.
enum InspectorViewFactory {
    static func makeVerticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    nonisolated static func localMetadataSubtitle(_ first: String?, _ second: String?, _ third: String? = nil) -> String? {
        var result = first ?? ""
        if let second, !second.isEmpty { result = result.isEmpty ? second : result + "  ·  " + second }
        if let third, !third.isEmpty { result = result.isEmpty ? third : result + "  ·  " + third }
        return result.isEmpty ? nil : result
    }

    static func makeSectionTitle(_ text: String) -> NSTextField {
        makeLabel(text, font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
    }

    static func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.backgroundColor = .clear
        label.isBordered = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func makeNotice(icon: String, text: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView()
        imageView.image = NSImage(systemSymbolName: icon, accessibilityDescription: text)
        imageView.contentTintColor = .secondaryLabelColor
        imageView.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(imageView)

        let label = makeLabel(text, font: .systemFont(ofSize: 12, weight: .semibold), color: .secondaryLabelColor)
        label.maximumNumberOfLines = 0
        row.addArrangedSubview(label)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16)
        ])
        row.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }

    static func makeFooterButton(
        title: String,
        symbolName: String,
        target: AnyObject?,
        action: Selector,
        kind: InspectorFooterButtonKind = .secondary
    ) -> InspectorFooterButton {
        let button = InspectorFooterButton(
            title: title,
            image: NSImage(systemSymbolName: symbolName, accessibilityDescription: title),
            kind: kind,
            target: target,
            action: action
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    static func makeIconButton(
        symbolName: String,
        title: String,
        target: AnyObject?,
        action: Selector
    ) -> InspectorFooterButton {
        let button = InspectorFooterButton(
            title: "",
            image: NSImage(systemSymbolName: symbolName, accessibilityDescription: title),
            kind: .secondary,
            target: target,
            action: action
        )
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }
}
