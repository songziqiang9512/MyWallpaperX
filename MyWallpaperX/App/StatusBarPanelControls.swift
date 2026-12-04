import AppKit

/// Standard buttons retain AppKit keyboard/AX behavior; only their surface and
/// SF Symbol sizing are customized to match the compact control panel.
class StatusBarPanelSymbolButton: NSButton {
    enum Surface { case plain, favorite, subtle, overlay, primary, glassWell }
    let surface: Surface

    init(symbol: String, help: String, surface: Surface = .plain, size: CGFloat = 16) {
        self.surface = surface
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size * StatusBarPanelPresentation.scale, weight: .medium)
        toolTip = help
        setAccessibilityLabel(help)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch surface {
        case .plain:
            layer?.backgroundColor = NSColor.clear.cgColor
            contentTintColor = .labelColor
        case .favorite:
            layer?.backgroundColor = NSColor.clear.cgColor
            contentTintColor = state == .on ? .systemRed : .labelColor
        case .subtle, .glassWell:
            let outlined = surface == .glassWell
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(outlined ? 0.10 : 0.07).cgColor
            if outlined {
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
                layer?.borderWidth = 0.75
            }
            contentTintColor = .labelColor
        case .overlay:
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.50).cgColor
            contentTintColor = .white
        case .primary:
            layer?.backgroundColor = (dark ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.18, alpha: 1)).cgColor
            contentTintColor = dark ? .black : .white
        }
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        layer?.opacity = isEnabled ? 1 : 0.38
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class StatusBarPlaybackButton: StatusBarPanelSymbolButton {
    private static let previewDelay = 0.5
    private static let stopDelay = 2.0
    private let progress = CAShapeLayer()
    private var restingSymbol = "pause.fill"
    private var pressedAt: TimeInterval?
    private var hold: Task<Void, Never>?
    var onStop: ((UUID) -> Bool)?
    var stopTarget: UUID? {
        didSet {
            guard oldValue != stopTarget else { return }
            finishPress()
            setAccessibilityCustomActions(stopTarget.map { id in [
                NSAccessibilityCustomAction(name: String(localized: "Stop Playback")) { [weak self] in
                    self?.onStop?(id) == true
                }
            ] } ?? [])
        }
    }

    init() {
        super.init(symbol: restingSymbol, help: String(localized: "Pause Wallpaper"), surface: .primary, size: 18)
        progress.fillColor = nil
        progress.lineWidth = 1.6
        progress.lineCap = .round
    }

    required init?(coder: NSCoder) { nil }

    func updatePlaybackSymbol(_ symbol: String) {
        restingSymbol = symbol
        if progress.superlayer == nil {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let id = stopTarget else { super.mouseDown(with: event); return }
        pressedAt = event.timestamp
        animateScale(0.94, release: false)
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .seconds(Self.stopDelay))
        hold = Task { [weak self] in
            try? await Task.sleep(until: start.advanced(by: .seconds(Self.previewDelay)), clock: .continuous)
            guard !Task.isCancelled else { return }
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let secondsLeft = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            if secondsLeft > 0 { self?.showProgress(secondsLeft: secondsLeft) }
            try? await Task.sleep(until: deadline, clock: .continuous)
            // A release already waiting in the AppKit queue still owns its event timestamp.
            guard !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0, let self, let window,
                  bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
            finishPress()
            _ = onStop?(id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if pressedAt != nil && !bounds.contains(convert(event.locationInWindow, from: nil)) {
            finishPress()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressedAt else { super.mouseUp(with: event); return }
        let elapsed = event.timestamp - pressedAt
        finishPress()
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if elapsed < Self.previewDelay {
            sendAction(action, to: target)
        } else if elapsed >= Self.stopDelay, let id = stopTarget {
            _ = onStop?(id)
        }
    }

    private func showProgress(secondsLeft: TimeInterval) {
        image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        path.addArc(center: center, radius: min(bounds.width, bounds.height) / 2 - 2.4,
                    startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
        progress.path = path
        progress.strokeColor = NSColor.controlAccentColor.cgColor
        progress.strokeEnd = 1
        layer?.addSublayer(progress)
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 1 - secondsLeft / (Self.stopDelay - Self.previewDelay)
        fill.duration = secondsLeft
        fill.timingFunction = CAMediaTimingFunction(name: .linear)
        progress.add(fill, forKey: "stop-progress")
    }

    private func finishPress() {
        guard pressedAt != nil else { return }
        pressedAt = nil
        hold?.cancel()
        hold = nil
        if progress.superlayer != nil {
            progress.removeAllAnimations()
            progress.removeFromSuperlayer()
            updatePlaybackSymbol(restingSymbol)
        }
        animateScale(1, release: true)
    }

    private func animateScale(_ scale: CGFloat, release: Bool) {
        guard let layer else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer.removeAnimation(forKey: "playback-press")
            layer.transform = CATransform3DIdentity
            return
        }
        let from = layer.presentation()?.transform ?? layer.transform
        let to = CATransform3DMakeScale(scale, scale, 1)
        let animation: CABasicAnimation
        if release {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.damping = 15
            spring.stiffness = 240
            animation = spring
            animation.duration = 0.32
        } else {
            animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.11
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: to)
        layer.transform = to
        layer.add(animation, forKey: "playback-press")
    }
}

final class StatusBarPanelCoverView: NSView {
    static let transitionKey = kCATransition
    private let imageView = NSImageView()
    private let placeholder = NSImageView()
    let properties = StatusBarPanelSymbolButton(symbol: "paintbrush", help: String(localized: "Adjust Properties"), surface: .overlay, size: 14)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10 * StatusBarPanelPresentation.scale
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.animates = false
        imageView.wantsLayer = true
        placeholder.image = NSImage(systemSymbolName: "photo", accessibilityDescription: String(localized: "No Wallpaper Preview"))
        placeholder.contentTintColor = .tertiaryLabelColor
        placeholder.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 28 * StatusBarPanelPresentation.scale, weight: .light)
        addSubview(imageView)
        addSubview(placeholder)
        addSubview(properties)
    }

    required init?(coder: NSCoder) { nil }

    func setImage(_ image: NSImage?) {
        guard imageView.image !== image else { return }
        let crossfade = image != nil && imageView.image != nil && window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        imageView.layer?.removeAnimation(forKey: Self.transitionKey)
        if crossfade {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.25
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            imageView.layer?.add(transition, forKey: Self.transitionKey)
        }
        imageView.image = image
        placeholder.isHidden = image != nil
        needsLayout = true
        // Commit the new AppKit contents within this transition, rather than
        // leaving a later display pass to replace an independently animated layer.
        layoutSubtreeIfNeeded()
        imageView.displayIfNeeded()
    }

    override func layout() {
        super.layout()
        if let image = imageView.image, image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            imageView.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                     width: size.width, height: size.height)
        } else { imageView.frame = bounds }
        placeholder.frame = bounds
        let scale = StatusBarPanelPresentation.scale
        properties.frame = NSRect(x: bounds.width - 42 * scale, y: bounds.height - 42 * scale,
                                  width: 30 * scale, height: 30 * scale)
        properties.needsDisplay = true
    }
}
