import AppKit

extension NSColor {
    static let playbackBarForeground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .labelColor
    }
}

/// Retains the native slider's keyboard and accessibility value. The visible
/// fill has its own presentation width so feedback can ease to an immediate value.
final class PlaybackBarVolumeTrack: NSSlider {
    private let track = CALayer()
    private let fill = CALayer()
    private(set) var isTrackingPointer = false
    var onPointerRelease: ((NSPoint) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        minValue = 0
        maxValue = 100
        doubleValue = 50
        isContinuous = true
        focusRingType = .none
        wantsLayer = true
        track.cornerRadius = 3.5
        fill.cornerRadius = track.cornerRadius
        layer?.addSublayer(track)
        track.addSublayer(fill)
        updateTrackColors()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 26) }

    override func draw(_ dirtyRect: NSRect) {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTrackColors()
    }

    private func updateTrackColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = NSColor.playbackBarForeground.withAlphaComponent(0.25).cgColor
            fill.backgroundColor = NSColor.playbackBarForeground.cgColor
        }
    }

    override func layout() {
        super.layout()
        let rect = NSRect(x: 0, y: bounds.midY - 3.5, width: bounds.width, height: 7)
        guard track.frame != rect else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = rect
        fill.anchorPoint = NSPoint(x: 0, y: 0.5)
        fill.position = NSPoint(x: 0, y: track.bounds.midY)
        showValue(doubleValue, animated: false)
        CATransaction.commit()
    }

    func showValue(_ percent: Double, animated: Bool) {
        if doubleValue != percent { doubleValue = percent }
        let width = track.bounds.width * doubleValue / 100
        guard width != fill.bounds.width || fill.bounds.height != 7 else { return }
        let current = fill.presentation()?.bounds.width ?? fill.bounds.width
        fill.removeAnimation(forKey: "volume")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.bounds.size = NSSize(width: width, height: 7)
        CATransaction.commit()
        if animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let motion = CABasicAnimation(keyPath: "bounds.size.width")
            motion.fromValue = current
            motion.toValue = width
            motion.duration = 0.22
            motion.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fill.add(motion, forKey: "volume")
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isTrackingPointer = true
        window?.makeFirstResponder(self)
        fill.removeAnimation(forKey: "volume")
        updateFromPointer(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isTrackingPointer { updateFromPointer(event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingPointer else { return }
        updateFromPointer(event)
        isTrackingPointer = false
        onPointerRelease?(event.locationInWindow)
    }

    private func updateFromPointer(_ event: NSEvent) {
        guard bounds.width > 0 else { return }
        let fraction = convert(event.locationInWindow, from: nil).x / bounds.width
        let value = (min(max(fraction, 0), 1) * 100).rounded()
        guard value != doubleValue else { return }
        showValue(value, animated: false)
        sendAction(action, to: target)
    }
}


/// The right-hand controls keep their slots while the glass overlays them.
final class PlaybackBarVolumeDisclosure: NSView {
    static let height: CGFloat = 34
    static let buttonWidth: CGFloat = 26
    static let controlSpacing: CGFloat = 8
    static let width = 3 * buttonWidth + 2 * controlSpacing
    let track = PlaybackBarVolumeTrack()
    weak var outerGlass: NSGlassEffectView?
    private(set) var isOpen = false
    var onDisclosureChange: (() -> Void)?
    private let coveredControls: NSStackView
    private let speaker: NSButton
    private let capsule = NSGlassEffectView()
    private var phase: CGFloat = 0
    private var motion: (from: CGFloat, began: CFTimeInterval, duration: CFTimeInterval)?
    private var displayClock: CADisplayLink?

    init(leading: NSButton, queue: NSButton, speaker: NSButton) {
        coveredControls = NSStackView(views: [leading, queue])
        self.speaker = speaker
        super.init(frame: .zero)

        coveredControls.alignment = .centerY
        coveredControls.spacing = Self.controlSpacing
        coveredControls.wantsLayer = true
        let surface = NSView()
        surface.clipsToBounds = true
        surface.addSubview(track)
        capsule.contentView = surface
        updateCapsuleAppearance()
        capsule.isHidden = true
        addSubview(coveredControls)
        addSubview(capsule)
        addSubview(speaker)
        coveredControls.translatesAutoresizingMaskIntoConstraints = false
        track.translatesAutoresizingMaskIntoConstraints = false
        speaker.translatesAutoresizingMaskIntoConstraints = false
        for button in [leading, queue, speaker] {
            button.widthAnchor.constraint(equalToConstant: Self.buttonWidth).isActive = true
            button.heightAnchor.constraint(equalToConstant: button === speaker ? Self.height : Self.buttonWidth).isActive = true
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width), heightAnchor.constraint(equalToConstant: Self.height),
            coveredControls.leadingAnchor.constraint(equalTo: leadingAnchor),
            coveredControls.centerYAnchor.constraint(equalTo: centerYAnchor),
            speaker.trailingAnchor.constraint(equalTo: trailingAnchor),
            speaker.centerYAnchor.constraint(equalTo: centerYAnchor),
            track.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            track.trailingAnchor.constraint(equalTo: speaker.leadingAnchor, constant: -Self.controlSpacing),
            track.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
        track.onPointerRelease = { [weak self] point in self?.dismissIfOutside(point) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCapsuleAppearance()
    }

    private func updateCapsuleAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        capsule.style = dark ? .clear : .regular
        capsule.tintColor = dark ? .white.withAlphaComponent(0.20) : nil
    }

    override func layout() {
        super.layout()
        presentPhase()
    }

    override func mouseExited(with event: NSEvent) {
        updatePointer(at: event.locationInWindow)
    }

    func updatePointer(at point: NSPoint) {
        if isOpen && !track.isTrackingPointer { dismissIfOutside(point) }
    }

    private func dismissIfOutside(_ point: NSPoint) {
        if !bounds.union(capsule.frame).contains(convert(point, from: nil)) { setOpen(false, animated: true) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === speaker { return speaker }
        if isOpen {
            return hit === track && track.alphaValue >= 0.5 ? track : self
        }
        if hit.isDescendant(of: capsule) || coveredControls.alphaValue < 0.5 { return self }
        return hit
    }

    func setOpen(_ open: Bool, animated: Bool, restoringFocus: Bool = false) {
        guard open != isOpen || !animated && motion != nil else { return }
        let changed = open != isOpen
        isOpen = open
        coveredControls.setAccessibilityHidden(open)
        track.setAccessibilityHidden(!open)
        if changed { onDisclosureChange?() }
        if !open, let focus = window?.firstResponder as? NSView, focus === speaker || focus.isDescendant(of: capsule) {
            window?.makeFirstResponder(restoringFocus ? speaker : nil)
        }
        let end: CGFloat = open ? 1 : 0
        guard animated, window != nil, phase != end, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishMotion()
            return
        }
        capsule.isHidden = false
        motion = (phase, CACurrentMediaTime(), max(0.055, 0.25 * Double(abs(end - phase))))
        if displayClock == nil {
            let clock = displayLink(target: self, selector: #selector(advanceMotion(_:)))
            displayClock = clock
            clock.add(to: .main, forMode: .common)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, motion != nil { finishMotion() }
    }

    @objc private func advanceMotion(_ clock: CADisplayLink) {
        guard let motion else { return }
        let fraction = max(0, (clock.timestamp - motion.began) / motion.duration)
        guard fraction < 1 else { finishMotion(); return }
        phase = motion.from + ((isOpen ? 1 : 0) - motion.from) * CGFloat(fraction)
        presentPhase()
    }

    private func finishMotion() {
        displayClock?.invalidate()
        displayClock = nil
        motion = nil
        phase = isOpen ? 1 : 0
        capsule.isHidden = !isOpen
        presentPhase()
    }

    private func presentPhase() {
        let growth = playbackControlEase(phase, from: 0.20, to: 1)
        let trailing = outerGlass.map { glass in
            let inset = max(0, (glass.bounds.height - bounds.height) / 2)
            return convert(NSPoint(x: glass.bounds.maxX - inset, y: glass.bounds.midY), from: glass).x
        } ?? bounds.maxX
        let edge = bounds.maxX + (trailing - bounds.maxX) * growth
        let size = NSSize(width: edge - (bounds.maxX - Self.buttonWidth) * (1 - growth), height: bounds.height)
        let rect = NSRect(x: edge - size.width, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        if capsule.frame != rect { capsule.frame = rect }
        let radius = size.height / 2
        if capsule.cornerRadius != radius { capsule.cornerRadius = radius }
        capsule.alphaValue = playbackControlEase(phase, from: 0.16, to: 0.65)
        track.alphaValue = playbackControlEase(phase, from: 0.38, to: 0.93)
        // Individual buttons update their layer opacity for the enabled state.
        let remaining = 1 - playbackControlEase(phase, from: 0.01, to: 0.28)
        coveredControls.alphaValue = remaining
        coveredControls.isHidden = remaining == 0
    }
}

func playbackControlEase(_ value: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
    let t = min(1, max(0, (value - start) / (end - start)))
    return t * t * (3 - 2 * t)
}
