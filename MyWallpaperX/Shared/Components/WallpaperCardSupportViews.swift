import AppKit
import QuartzCore

final class WallpaperCardMarqueeTextView: NSView {
    private let clippingView = NSView()
    private let containerLayer = CALayer()
    private let leadingTextLayer = CATextLayer()
    private let trailingTextLayer = CATextLayer()
    private let fadeMaskLayer = CAGradientLayer()
    private var displayText = ""
    private var marqueeSegmentWidth: CGFloat = 0
    private var isActive = false
    private var isPerformingLayout = false
    private let repeatedGap = "     "
    var usesPlaybackLayout = false

    override var intrinsicContentSize: NSSize {
        usesPlaybackLayout ? NSSize(width: measuredWidth(for: displayText), height: ceil(font.pointSize + 4))
            : super.intrinsicContentSize
    }

    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            updateDisplayedText()
        }
    }

    var font: NSFont = .systemFont(ofSize: 13, weight: .semibold) {
        didSet {
            guard font != oldValue else { return }
            measuredTextWidths.removeAll()
            updateTextLayerAppearance()
            updateDisplayedText()
        }
    }

    var textColor: NSColor = .labelColor {
        didSet {
            updateTextLayerAppearance()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    override func layout() {
        super.layout()
        isPerformingLayout = true
        defer { isPerformingLayout = false }
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            clippingView.frame = .zero
            containerLayer.frame = .zero
            containerLayer.removeAnimation(forKey: "steam.marquee")
            return
        }
        clippingView.frame = bounds
        updateFadeMask()
        layoutTextLayers()
        updateAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTextLayerAppearance()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTextLayerAppearance()
    }

    func setActive(_ active: Bool) {
        if isActive == active {
            if active {
                updateAnimation()
            }
            return
        }
        isActive = active
        updateAnimation()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.mask = fadeMaskLayer

        clippingView.wantsLayer = true
        clippingView.layer?.backgroundColor = NSColor.clear.cgColor
        clippingView.layer?.masksToBounds = true
        addSubview(clippingView)

        clippingView.layer?.addSublayer(containerLayer)
        [leadingTextLayer, trailingTextLayer].forEach { layer in
            layer.alignmentMode = .left
            layer.isWrapped = false
            layer.truncationMode = .none
            layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            containerLayer.addSublayer(layer)
        }
        updateTextLayerAppearance()
    }

    private func updateDisplayedText() {
        displayText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        marqueeSegmentWidth = 0
        leadingTextLayer.string = displayText
        trailingTextLayer.string = displayText
        if usesPlaybackLayout {
            stopMarqueeAnimation()
            invalidateIntrinsicContentSize()
        }
        if !isPerformingLayout {
            needsLayout = true
        }
    }

    private func updateTextLayerAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let cgColor = textColor.cgColor
            let fontRef = font as CTFont
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [leadingTextLayer, trailingTextLayer] {
                layer.font = fontRef
                layer.fontSize = font.pointSize
                layer.foregroundColor = cgColor
            }
            CATransaction.commit()
        }
    }

    private func layoutTextLayers() {
        let height = max(0, bounds.height.isFinite ? bounds.height : 0)
        let textHeight = ceil(font.pointSize + 4)
        let y = floor((height - textHeight) * 0.5)
        let baseWidth = measuredWidth(for: displayText)
        if shouldScroll(baseWidth: baseWidth) {
            marqueeSegmentWidth = baseWidth + measuredWidth(for: repeatedGap)
            containerLayer.frame = CGRect(x: 0, y: y.isFinite ? y : 0, width: max(0, marqueeSegmentWidth + baseWidth), height: textHeight)
            leadingTextLayer.isHidden = false
            trailingTextLayer.isHidden = false
            leadingTextLayer.frame = CGRect(x: 0, y: 0, width: max(0, baseWidth), height: textHeight)
            trailingTextLayer.frame = CGRect(x: marqueeSegmentWidth, y: 0, width: max(0, baseWidth), height: textHeight)
        } else {
            marqueeSegmentWidth = 0
            let centeredX = usesPlaybackLayout ? 0 : floor((bounds.width - baseWidth) * 0.5)
            containerLayer.frame = CGRect(x: centeredX.isFinite ? centeredX : 0, y: y.isFinite ? y : 0, width: max(0, baseWidth), height: textHeight)
            leadingTextLayer.isHidden = false
            trailingTextLayer.isHidden = true
            leadingTextLayer.frame = CGRect(x: 0, y: 0, width: max(0, baseWidth), height: textHeight)
            trailingTextLayer.frame = .zero
        }
    }

    private func updateFadeMask() {
        fadeMaskLayer.frame = bounds
        fadeMaskLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
        let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        if usesPlaybackLayout {
            fadeMaskLayer.colors = [opaque, opaque, shouldScroll(baseWidth: measuredWidth(for: displayText)) ? clear : opaque]
            fadeMaskLayer.locations = [0, NSNumber(value: Double(max(0, 1 - 10 / bounds.width))), 1]
        } else {
            fadeMaskLayer.colors = [clear, opaque, opaque, clear]
            fadeMaskLayer.locations = [0, 0.09, 0.91, 1]
        }
    }

    /// Desired marquee state. The scroll distance keeps the value from the
    /// run that started the animation: progress ticks rewrite the text (and
    /// its width by a few pixels) several times a second, and restarting the
    /// animation for each of those would visibly reset the scroll. The stale
    /// distance only costs a few milliseconds of loop period until the next
    /// genuine state change.
    private var runningMarqueeState: (isScrolling: Bool, isActive: Bool)?
    private var measuredTextWidths: [String: CGFloat] = [:]

    private func updateAnimation() {
        let baseWidth = measuredWidth(for: displayText)
        let isScrolling = shouldScroll(baseWidth: baseWidth)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let desired = (isScrolling: isScrolling && isActive && !reduceMotion && !displayText.isEmpty, isActive: isActive)
        guard bounds.width.isFinite, bounds.height.isFinite else {
            stopMarqueeAnimation()
            return
        }
        // Keep a matching animation running: layout passes and text-only
        // changes arrive several times a second during downloads.
        if let running = runningMarqueeState,
           running == desired,
           (desired.isScrolling || containerLayer.animation(forKey: "steam.marquee") == nil) {
            if !desired.isScrolling {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                containerLayer.transform = CATransform3DIdentity
                CATransaction.commit()
            }
            return
        }
        stopMarqueeAnimation()
        guard desired.isScrolling else { return }

        marqueeSegmentWidth = marqueeSegmentWidth > 0
            ? marqueeSegmentWidth
            : (baseWidth + measuredWidth(for: repeatedGap))
        guard marqueeSegmentWidth.isFinite, marqueeSegmentWidth > 8 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.transform = CATransform3DIdentity
        CATransaction.commit()

        let animation: CAPropertyAnimation
        if usesPlaybackLayout {
            let cycle = CAKeyframeAnimation(keyPath: "transform.translation.x")
            let duration = 3 + Double(marqueeSegmentWidth / 33)
            cycle.values = [0, 0, -marqueeSegmentWidth]
            cycle.keyTimes = [0, NSNumber(value: 3 / duration), 1]
            cycle.duration = duration
            animation = cycle
        } else {
            let cycle = CABasicAnimation(keyPath: "transform.translation.x")
            cycle.fromValue = 0
            cycle.toValue = -marqueeSegmentWidth
            cycle.duration = max(7, Double(marqueeSegmentWidth / 22))
            animation = cycle
        }
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        containerLayer.add(animation, forKey: "steam.marquee")
        runningMarqueeState = desired
    }

    /// Observation surface for behavior probes: the in-flight marquee
    /// animation instance, or nil. Probes assert instance identity across
    /// text-only updates to lock the "progress ticks never restart the
    /// scroll" contract.
    var activeMarqueeAnimation: CAAnimation? {
        containerLayer.animation(forKey: "steam.marquee")
    }

    private func stopMarqueeAnimation() {
        if containerLayer.animation(forKey: "steam.marquee") != nil
            || !CATransform3DEqualToTransform(containerLayer.transform, CATransform3DIdentity) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            containerLayer.removeAnimation(forKey: "steam.marquee")
            containerLayer.transform = CATransform3DIdentity
            CATransaction.commit()
        }
        runningMarqueeState = nil
    }

    private func shouldScroll(baseWidth: CGFloat) -> Bool {
        guard baseWidth.isFinite, bounds.width.isFinite else { return false }
        return usesPlaybackLayout ? baseWidth > bounds.width : baseWidth > max(24, bounds.width - 8)
    }

    private func measuredWidth(for text: String) -> CGFloat {
        if let cached = measuredTextWidths[text] { return cached }
        guard !text.isEmpty else { return 0 }
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        guard measured.isFinite else { return 0 }
        let width = ceil(measured)
        if measuredTextWidths.count > 8 {
            measuredTextWidths.removeAll()
        }
        measuredTextWidths[text] = width
        return width
    }
}

enum WallpaperCardProgressPalette {
    enum Tone {
        case neutral
        case transfer
        case queued
        case waiting
        case failure
    }

    static func color(for tone: Tone, darkMode: Bool) -> NSColor {
        switch tone {
        case .neutral:
            return darkMode
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.10)
        case .transfer:
            return .systemGreen
        case .queued:
            return .controlAccentColor
        case .waiting:
            return .systemOrange
        case .failure:
            return .systemRed
        }
    }
}

final class WallpaperCardGlassBarView: NSGlassEffectView {
    enum AccentStyle {
        case neutral
        case downloading
        case queued
        case waiting
        case failed
        case ready
    }

    private let glossLayer = CAGradientLayer()
    private let fillClipLayer = CALayer()
    private let fillLayer = CAGradientLayer()
    private var accentStyle: AccentStyle = .neutral
    private var progressFraction: CGFloat?
    private var showsIndeterminateProgress = false
    private var progressAnimationVisible = false
    /// Material rebuild inputs; rebuilds only when one of them actually moves.
    private var materialKey: (style: AccentStyle, isDarkMode: Bool)?
    /// Parameters of the in-flight indeterminate animation; `nil` when none.
    /// Keeping this lets repeat ticks leave a running animation untouched
    /// instead of removing and re-adding it every progress update.
    private var runningIndeterminateHostWidth: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.backgroundColor = NSColor.clear.cgColor
        fillClipLayer.masksToBounds = true
        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillClipLayer.addSublayer(fillLayer)
        layer?.addSublayer(fillClipLayer)
        glossLayer.colors = [
            NSColor.white.withAlphaComponent(0.14).cgColor,
            NSColor.white.withAlphaComponent(0.04).cgColor,
            NSColor.clear.cgColor
        ]
        glossLayer.locations = [0.0, 0.12, 0.46]
        glossLayer.startPoint = CGPoint(x: 0.18, y: 0.98)
        glossLayer.endPoint = CGPoint(x: 0.82, y: 0.08)
        layer?.addSublayer(glossLayer)
        updateMaterial()
    }

    override func layout() {
        super.layout()
        glossLayer.frame = bounds
        updateProgressFrames(animated: false)
        updateProgressAnimation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        materialKey = nil
        updateMaterial()
    }

    private func updateMaterial() {
        let isDarkMode = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let materialKey, materialKey.style == accentStyle, materialKey.isDarkMode == isDarkMode {
            return
        }
        materialKey = (accentStyle, isDarkMode)
        let tone: WallpaperCardProgressPalette.Tone = {
            switch accentStyle {
            case .neutral, .ready: return .neutral
            case .downloading: return .transfer
            case .queued: return .queued
            case .waiting: return .waiting
            case .failed: return .failure
            }
        }()
        let usesStatusFill = accentStyle != .neutral && accentStyle != .ready

        style = .regular
        tintColor = isDarkMode
            ? NSColor(calibratedWhite: 0.10, alpha: 0.82)
            : NSColor(calibratedWhite: 1.0, alpha: 0.72)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.clear.cgColor
            let neutral = WallpaperCardProgressPalette.color(for: .neutral, darkMode: isDarkMode)
            layer?.borderColor = neutral.withAlphaComponent(isDarkMode ? 0.34 : 0.22).cgColor
            let accentBaseColor = WallpaperCardProgressPalette.color(for: tone, darkMode: isDarkMode)
            fillLayer.colors = [
                accentBaseColor.withAlphaComponent(usesStatusFill ? 0.88 : 0.34).cgColor,
                accentBaseColor.withAlphaComponent(usesStatusFill ? 0.72 : 0.18).cgColor,
                accentBaseColor.withAlphaComponent(usesStatusFill ? 0.84 : 0.08).cgColor
            ]
        }
        fillLayer.locations = [0, 0.55, 1]

        glossLayer.isHidden = false
        updateProgressFrames(animated: false)
        updateProgressAnimation()
    }

    func applyProgress(
        style: AccentStyle,
        fraction: Double?,
        indeterminate: Bool,
        animated: Bool
    ) {
        let clampedFraction = fraction.flatMap { $0.isFinite ? CGFloat(min(1, max(0, $0))) : nil }
        let materialChanged = style != accentStyle
        let progressChanged = clampedFraction != progressFraction || indeterminate != showsIndeterminateProgress
        guard materialChanged || progressChanged else { return }
        accentStyle = style
        progressFraction = clampedFraction
        showsIndeterminateProgress = indeterminate
        if materialChanged {
            updateMaterial()
        } else {
            // Fraction/indeterminate moves only need geometry and animation
            // state; the material rebuild (glass tint, gradients, border) is
            // keyed separately and skipped here so per-tick progress updates
            // stay cheap.
            updateProgressFrames(animated: animated)
            updateProgressAnimation()
        }
    }

    func setProgressAnimationVisible(_ visible: Bool) {
        guard visible != progressAnimationVisible else { return }
        progressAnimationVisible = visible
        updateProgressAnimation()
    }

    private func updateProgressFrames(animated: Bool) {
        let width: CGFloat
        if let progressFraction {
            width = bounds.width * progressFraction
        } else if showsIndeterminateProgress {
            width = max(24, bounds.width * 0.24)
        } else if accentStyle == .queued || accentStyle == .waiting || accentStyle == .failed {
            width = min(10, bounds.width)
        } else {
            width = 0
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.18 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        fillClipLayer.frame = CGRect(x: 0, y: 0, width: max(0, width), height: bounds.height)
        fillClipLayer.cornerRadius = layer?.cornerRadius ?? 0
        fillLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        CATransaction.commit()
    }

    private func updateProgressAnimation() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let desiredHostWidth: CGFloat? = {
            guard showsIndeterminateProgress,
                  progressAnimationVisible,
                  !reduceMotion,
                  bounds.width > fillClipLayer.bounds.width else { return nil }
            return bounds.width
        }()
        // Repeat ticks with unchanged inputs must not restart the sweep: an
        // add-after-remove resets the visible progress-bar animation every
        // progress update. Leave a matching animation in place.
        if desiredHostWidth == runningIndeterminateHostWidth {
            if desiredHostWidth == nil, fillClipLayer.animation(forKey: "steam.bar.indeterminate") != nil {
                fillClipLayer.removeAnimation(forKey: "steam.bar.indeterminate")
            }
            return
        }
        fillClipLayer.removeAnimation(forKey: "steam.bar.indeterminate")
        runningIndeterminateHostWidth = desiredHostWidth
        guard let hostWidth = desiredHostWidth else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = -fillClipLayer.bounds.width
        animation.toValue = hostWidth
        animation.duration = 1.45
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
        fillClipLayer.add(animation, forKey: "steam.bar.indeterminate")
    }

    /// Observation surface for behavior probes: the in-flight indeterminate
    /// animation instance, or nil. Probes assert instance identity across
    /// repeated progress updates to lock the "never restart a running
    /// sweep" contract.
    var activeIndeterminateAnimation: CAAnimation? {
        fillClipLayer.animation(forKey: "steam.bar.indeterminate")
    }
}

/// The existing Steam bar geometry, shared without download/playback ownership.
struct WallpaperCardBarMetrics {
    let scale: CGFloat
    let barHorizontalInset: CGFloat
    let barBottomInset: CGFloat
    let barHeight: CGFloat
    let iconButtonSize: CGFloat
    let badgeSize: CGFloat
    let barEdgeInset: CGFloat
    let barSpacing: CGFloat
    let marqueeSideInset: CGFloat
    let titleFont: NSFont

    init(cardWidth: CGFloat) {
        scale = max(0.68, min(1.18, cardWidth / 250))
        barHorizontalInset = round(8 * scale)
        barBottomInset = round(11 * scale)
        barHeight = max(30, round(34 * scale))
        iconButtonSize = max(26, round(30 * scale))
        badgeSize = iconButtonSize
        barEdgeInset = round(8 * scale)
        barSpacing = round(8 * scale)
        marqueeSideInset = round(2 * scale)
        titleFont = .systemFont(ofSize: max(11, 12.5 * scale), weight: .medium)
    }
}
