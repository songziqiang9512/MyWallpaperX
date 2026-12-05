import AppKit

final class PlaybackBarTransportButton: StatusBarPanelSymbolButton {
    private let direction: CGFloat?
    private let glyphs = NSView()
    private var front = NSImageView()
    private var alternate = NSImageView()
    private var trackingPress = false
    private var symbol: String
    private var alternateSymbol: String

    init(symbol: String, help: String, direction: CGFloat? = nil) {
        self.symbol = symbol
        alternateSymbol = symbol
        self.direction = direction
        super.init(symbol: symbol, help: help)
        image = nil
        glyphs.wantsLayer = true
        glyphs.frame = bounds
        glyphs.autoresizingMask = [.width, .height]
        glyphs.clipsToBounds = true
        addSubview(glyphs)
        let configuration = NSImage.SymbolConfiguration(pointSize: direction == nil ? 24 : 16,
                                                          weight: direction == nil ? .bold : .medium)
        for glyph in [front, alternate] {
            glyph.wantsLayer = true
            glyph.frame = bounds
            glyph.autoresizingMask = [.width, .height]
            glyph.imageScaling = .scaleNone
            glyph.symbolConfiguration = configuration
            glyph.contentTintColor = .playbackBarForeground
            glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            glyph.setAccessibilityElement(false)
            glyphs.addSubview(glyph)
        }
        alternate.layer?.opacity = 0
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard canAnimate else { super.mouseDown(with: event); return }
        trackingPress = true
        setPressScale(0.96, release: false)
        defer {
            trackingPress = false
            setPressScale(1, release: true)
        }
        super.mouseDown(with: event)
    }

    func confirmActivation() {
        guard canAnimate else { return }
        if let direction { roll(direction) }
        if !trackingPress, let layer = glyphs.layer {
            let pulse = CAKeyframeAnimation(keyPath: "transform")
            pulse.values = [layer.presentation()?.transform ?? layer.transform,
                            layer.centeredPlaybackScale(0.96), layer.centeredPlaybackScale(1.022),
                            CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
            pulse.keyTimes = [0, 0.20, 0.70, 1]
            pulse.duration = 0.28
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: "transport-press")
        }
    }

    func showSymbol(_ next: String, label: String) {
        if toolTip != label {
            toolTip = label
            setAccessibilityLabel(label)
        }
        guard symbol != next else { return }
        let previousSymbol = symbol
        symbol = next
        let nextImage = NSImage(systemSymbolName: next, accessibilityDescription: nil)
        guard canAnimate, let retiring = front.layer, let incoming = alternate.layer else {
            front.image = nextImage
            front.layer?.removeAnimation(forKey: "transport-state")
            alternate.layer?.removeAnimation(forKey: "transport-state")
            return
        }
        let continuing = alternateSymbol == next ? incoming.presentation() : nil
        alternateSymbol = previousSymbol
        alternate.image = nextImage
        fadeGlyph(retiring, scale: 0.8, opacity: 0, entering: false, from: retiring.presentation())
        fadeGlyph(incoming, scale: 0.83, opacity: 1, entering: true, from: continuing)
        let previous = front
        front = alternate
        alternate = previous
    }

    private var canAnimate: Bool {
        isEnabled && window != nil && !isHiddenOrHasHiddenAncestor && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func setPressScale(_ scale: CGFloat, release: Bool) {
        guard let layer = glyphs.layer else { return }
        let start = layer.presentation()?.transform ?? layer.transform
        let end = layer.centeredPlaybackScale(scale)
        let animation: CABasicAnimation
        if release {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.stiffness = 240
            spring.damping = 16
            spring.duration = 0.28
            animation = spring
        } else {
            animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.12
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        animation.fromValue = NSValue(caTransform3D: start)
        animation.toValue = NSValue(caTransform3D: end)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = end
        layer.add(animation, forKey: "transport-press")
        CATransaction.commit()
    }

    private func roll(_ direction: CGFloat) {
        guard let leading = front.layer, let following = alternate.layer, bounds.width > 0 else { return }
        let distance = bounds.width * direction
        let phase = max(0, min(1, (leading.presentation()?.transform.m41 ?? 0) / distance))
        for (glyph, offset) in [(leading, CGFloat(0)), (following, -distance)] {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = distance * phase + offset
            slide.toValue = distance + offset
            slide.duration = 0.19 - 0.07 * phase
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.24, 0.54, 0.32, 1)
            let group = CAAnimationGroup()
            if glyph === following {
                let reveal = CABasicAnimation(keyPath: "opacity")
                reveal.fromValue = 1
                reveal.toValue = 1
                reveal.duration = slide.duration
                group.animations = [slide, reveal]
            } else { group.animations = [slide] }
            group.duration = slide.duration
            glyph.add(group, forKey: "transport-roll")
        }
    }

    private func fadeGlyph(_ glyph: CALayer, scale: CGFloat, opacity: Float, entering: Bool, from: CALayer?) {
        let scaled = glyph.centeredPlaybackScale(scale)
        let movement = CABasicAnimation(keyPath: "transform")
        movement.fromValue = NSValue(caTransform3D: from?.transform ?? (entering ? scaled : CATransform3DIdentity))
        movement.toValue = NSValue(caTransform3D: entering ? CATransform3DIdentity : scaled)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from?.opacity ?? (entering ? 0 : 1)
        fade.toValue = opacity
        let transition = CAAnimationGroup()
        transition.animations = [movement, fade]
        transition.duration = 0.18
        movement.duration = transition.duration
        fade.duration = transition.duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.opacity = opacity
        glyph.add(transition, forKey: "transport-state")
        CATransaction.commit()
    }
}

extension CALayer {
    /// AppKit can use a layer anchor that differs from the visible center.
    func centeredPlaybackScale(_ scale: CGFloat) -> CATransform3D {
        var transform = CATransform3DMakeScale(scale, scale, 1)
        transform.m41 = (1 - scale) * (0.5 - anchorPoint.x) * bounds.width
        transform.m42 = (1 - scale) * (0.5 - anchorPoint.y) * bounds.height
        return transform
    }
}
