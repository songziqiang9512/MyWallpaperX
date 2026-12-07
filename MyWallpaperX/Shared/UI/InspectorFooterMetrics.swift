//
//  InspectorFooterMetrics.swift
//  MyWallpaperX
//

import CoreGraphics
import AppKit

enum InspectorFooterMetrics {
    static let height: CGFloat = 38
    static let iconWidth: CGFloat = height
    static let textMinWidth: CGFloat = 96
    static let textInset: CGFloat = 10
    static let textIconWidth: CGFloat = 16
    static let textIconSpacing: CGFloat = 6
}

enum InspectorFooterButtonKind {
    case primary
    case secondary
    case danger
}

final class InspectorFooterButton: NSControl {
    private let kind: InspectorFooterButtonKind
    private let centersContent: Bool
    private var rawTitle: String
    private var rawImage: NSImage?
    private let contentStack = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let progressFillLayer = CALayer()
    private var progressFraction: Double?
    private var isPressed = false
    private var isHovering = false

    init(
        title: String,
        image: NSImage?,
        kind: InspectorFooterButtonKind = .secondary,
        target: AnyObject?,
        action: Selector?,
        centersContent: Bool = false
    ) {
        self.kind = kind
        self.centersContent = centersContent
        self.rawTitle = title
        self.rawImage = image
        super.init(frame: .zero)
        self.target = target
        self.action = action
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isEnabled: Bool {
        didSet { updateStyle() }
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        if isEnabled, let key = event.charactersIgnoringModifiers, key == " " || key == "\r" {
            _ = accessibilityPerformPress()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action else { return false }
        return NSApp.sendAction(action, to: target, from: self)
    }

    override var allowsVibrancy: Bool {
        false
    }

    override var intrinsicContentSize: NSSize {
        let iconWidth = rawImage == nil
            ? 0
            : InspectorFooterMetrics.textIconWidth + InspectorFooterMetrics.textIconSpacing
        let textWidth = rawTitle.isEmpty ? 0 : ceil(titleLabel.intrinsicContentSize.width
            + 2 * InspectorFooterMetrics.textInset + iconWidth)
        return NSSize(
            width: rawTitle.isEmpty ? InspectorFooterMetrics.iconWidth : max(textWidth, InspectorFooterMetrics.textMinWidth),
            height: InspectorFooterMetrics.height
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateStyle()
    }

    override func layout() {
        super.layout()
        layoutProgressFill()
    }

    /// 进度填充：非 nil 时在按钮背景上从左到右铺一层高亮色。
    func setProgressFill(_ fraction: Double?) {
        progressFraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        guard progressFraction != nil else {
            progressFillLayer.removeFromSuperlayer()
            return
        }
        if progressFillLayer.superlayer == nil {
            layer?.insertSublayer(progressFillLayer, at: 0)
        }
        layoutProgressFill()
    }

    private func layoutProgressFill() {
        guard let progressFraction else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        progressFillLayer.frame = CGRect(
            x: 0, y: 0,
            width: bounds.width * CGFloat(progressFraction),
            height: bounds.height
        )
        CATransaction.commit()
    }

    private func setup() {
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        if !rawTitle.isEmpty {
            setAccessibilityLabel(rawTitle)
            toolTip = rawTitle
        }
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.7
        progressFillLayer.backgroundColor = NSColor.white.withAlphaComponent(0.26).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self
        ))
        setupContentViews()
        updateStyle()
    }

    private func setupContentViews() {
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let showsIcon = rawImage != nil || rawTitle.isEmpty

        updateIconImage()
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        if showsIcon {
            contentStack.addSubview(iconView)
        }

        if rawTitle.isEmpty {
            titleLabel.isHidden = true
        } else {
            titleLabel.stringValue = rawTitle
            titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            titleLabel.alignment = .center
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addSubview(titleLabel)
        }

        addSubview(contentStack)
        let inset: CGFloat = rawTitle.isEmpty ? 0 : InspectorFooterMetrics.textInset
        let iconWidth = rawTitle.isEmpty ? 18 : InspectorFooterMetrics.textIconWidth
        if centersContent {
            NSLayoutConstraint.activate([
                contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: inset),
                contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
                contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
                contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
                contentStack.heightAnchor.constraint(equalToConstant: 22)
            ])
        } else {
            NSLayoutConstraint.activate([
                contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
                contentStack.heightAnchor.constraint(equalToConstant: 22)
            ])
        }
        if showsIcon {
            NSLayoutConstraint.activate([
                iconView.centerYAnchor.constraint(equalTo: contentStack.centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: iconWidth),
                iconView.heightAnchor.constraint(equalToConstant: iconWidth)
            ])
        }
        if rawTitle.isEmpty {
            iconView.centerXAnchor.constraint(equalTo: contentStack.centerXAnchor).isActive = true
        } else {
            let titleLeading = showsIcon
                ? titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor,
                                                       constant: InspectorFooterMetrics.textIconSpacing)
                : titleLabel.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor)
            NSLayoutConstraint.activate([
                titleLeading,
                titleLabel.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
                titleLabel.centerYAnchor.constraint(equalTo: contentStack.centerYAnchor)
            ])
            if showsIcon {
                iconView.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor).isActive = true
            }
        }
    }

    func setImage(_ image: NSImage?, rounded: Bool = false) {
        rawImage = image
        iconView.image = image
        iconView.image?.isTemplate = false
        iconView.contentTintColor = nil
        iconView.wantsLayer = rounded
        iconView.layer?.cornerRadius = rounded ? (InspectorFooterMetrics.textIconWidth / 2) : 0
        iconView.layer?.masksToBounds = rounded
        invalidateIntrinsicContentSize()
    }

    func setSymbol(_ symbolName: String, accessibilityDescription: String?) {
        rawImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)
        updateIconImage()
        updateStyle()
    }

    func setTitle(_ title: String) {
        rawTitle = title
        titleLabel.stringValue = title
        setAccessibilityLabel(title)
        toolTip = title
        invalidateIntrinsicContentSize()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isEnabled ? super.hitTest(point) : nil
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { isHovering = false; updateStyle() }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateStyle()

        var shouldSendAction = false
        while let nextEvent = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let localPoint = convert(nextEvent.locationInWindow, from: nil)
            let inside = bounds.contains(localPoint)
            isPressed = inside
            updateStyle()

            if nextEvent.type == .leftMouseUp {
                shouldSendAction = inside
                break
            }
        }

        isPressed = false
        updateStyle()
        if shouldSendAction, let action {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let enabledAlpha: CGFloat = isEnabled ? 1 : 0.45
            let pressedFactor: CGFloat = isPressed ? 0.88 : 1
            let isDarkMode = resolvedIsDarkMode()
            let fill: NSColor
            let text: NSColor
            let border: NSColor

            switch kind {
            case .primary:
                fill = NSColor.controlAccentColor.withAlphaComponent((isDarkMode ? 0.95 : 0.88) * enabledAlpha * pressedFactor)
                text = .white.withAlphaComponent(enabledAlpha)
                border = NSColor.controlAccentColor.withAlphaComponent(0.42 * enabledAlpha)
            case .secondary:
                fill = isDarkMode
                    ? NSColor.black.withAlphaComponent(0.26 * enabledAlpha * pressedFactor)
                    : NSColor.black.withAlphaComponent(0.06 * enabledAlpha * pressedFactor)
                text = (isDarkMode ? NSColor.white : NSColor.black)
                    .withAlphaComponent(enabledAlpha)
                border = (isDarkMode ? NSColor.white : NSColor.black)
                    .withAlphaComponent((isDarkMode ? 0.16 : 0.08) * enabledAlpha)
            case .danger:
                fill = NSColor.systemRed.withAlphaComponent((isDarkMode ? 0.74 : 0.66) * enabledAlpha * pressedFactor)
                text = .white.withAlphaComponent(enabledAlpha)
                border = NSColor.systemRed.withAlphaComponent(0.26 * enabledAlpha)
            }

            iconView.contentTintColor = text
            iconView.symbolConfiguration = NSImage.SymbolConfiguration(
                pointSize: rawTitle.isEmpty ? 17 : 14,
                weight: .semibold
            )
            titleLabel.textColor = text
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = (isHovering && isEnabled ? NSColor.controlAccentColor.withAlphaComponent(0.5) : border).cgColor
        }
    }

    private func updateIconImage() {
        iconView.image = rawImage?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(
                pointSize: rawTitle.isEmpty ? 17 : 14,
                weight: rawTitle.isEmpty ? .regular : .semibold
            )
        )
        iconView.image?.isTemplate = true
    }

    private func resolvedIsDarkMode() -> Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
