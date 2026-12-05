import AppKit

@MainActor
final class SteamWorkshopSceneCommonPropertyRows: NSStackView {
    var onDisclosureChanged: (() -> Void)?
    var onEdit: (((inout ScenePlaybackPresentation) -> Void) -> Void)?
    var isExpanded: Bool { disclosure.state == .on }

    let disclosure = NSButton(title: "", target: nil, action: nil)
    private let alignmentMenu = NSPopUpButton()
    private let listen = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let flip = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let parallax = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let backdrop = NSColorWell()
    private lazy var alignmentRow = WorkshopPropertyRowView(
        style: .choice, title: String(localized: "Scene Framing"), control: alignmentMenu)
    private lazy var crop = SliderRow(String(localized: "Crop Position"), range: 0...100,
        target: self, action: #selector(changeCrop))
    private lazy var horizontal = SliderRow(String(localized: "Horizontal Position"), range: 0...100,
        target: self, action: #selector(changeHorizontal))
    private lazy var vertical = SliderRow(String(localized: "Vertical Position"), range: 0...100,
        target: self, action: #selector(changeVertical))
    private lazy var backdropRow = WorkshopPropertyRowView(
        style: .inline, title: String(localized: "Margin Color"), control: backdrop)
    private lazy var zoom = SliderRow(String(localized: "Camera Zoom"), range: 50...200,
        target: self, action: #selector(changeZoom), displaysPercentage: true)
    private lazy var rate = SliderRow(String(localized: "Playback Speed"), range: 10...200,
        target: self, action: #selector(changeRate), displaysPercentage: true)
    private lazy var listenRow = WorkshopPropertyRowView(
        style: .inline, title: String(localized: "Audio Listening"), control: listen)
    private lazy var flipRow = WorkshopPropertyRowView(
        style: .inline, title: String(localized: "Flip Horizontally"), control: flip)
    private lazy var parallaxRow = WorkshopPropertyRowView(
        style: .inline, title: String(localized: "Mouse Parallax"), control: parallax)
    private lazy var volume = SliderRow(String(localized: "Volume"), range: 0...100,
        target: self, action: #selector(changeVolume), displaysPercentage: true)

    init(reset: NSButton) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = WorkshopPropertyPanelLayout.rowSpacing
        detachesHiddenViews = true
        translatesAutoresizingMaskIntoConstraints = false

        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.onOff)
        let disclosureRow = WorkshopPropertyRowView(
            style: .groupDisclosure, title: String(localized: "Common Adjustments"), control: disclosure)
        for row in [WorkshopPropertyPanelLayout.resetRow(reset, centered: true), disclosureRow, alignmentRow, crop,
                    horizontal, vertical, backdropRow, zoom, rate, flipRow, parallaxRow, listenRow, volume] {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }

        for option in ScenePlaybackPresentation.Alignment.allCases {
            let title = switch option {
            case .system: String(localized: "Follow System Setting")
            case .cover: String(localized: "Cover Screen")
            case .fit: String(localized: "Show Entire Scene")
            case .center: String(localized: "Center")
            case .stretch: String(localized: "Stretch")
            case .free: String(localized: "Free")
            }
            alignmentMenu.addItem(withTitle: title)
        }
        alignmentMenu.lineBreakMode = .byTruncatingTail
        alignmentMenu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        backdrop.supportsAlpha = false
        backdrop.setAccessibilityLabel(String(localized: "Margin Color"))
        for (control, action) in [(disclosure as NSControl, #selector(changeDisclosure)),
                                  (alignmentMenu, #selector(changeAlignment)),
                                  (flip, #selector(changeFlip)), (parallax, #selector(changeParallax)),
                                  (listen, #selector(changeListen)), (backdrop, #selector(changeBackdrop))] {
            control.target = self
            control.action = action
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ value: ScenePlaybackPresentation, canvasAspect: CGFloat?, screens: [NSScreen],
                   systemFit: Bool, freeBackdropBase: [Float]?,
                   hasParallax: Bool, hasAudio: Bool, hasSound: Bool) -> Bool {
        let mode = ScenePlaybackPresentation.Alignment.allCases.firstIndex(of: value.alignment)!
        if alignmentMenu.indexOfSelectedItem != mode { alignmentMenu.selectItem(at: mode) }
        crop.setValue(value.position)
        horizontal.setValue(value.horizontalPosition)
        vertical.setValue(value.verticalPosition)
        zoom.setValue(value.zoom)
        rate.setValue(value.rate)
        volume.setValue(value.volume)
        listen.state = value.listensToAudio ? .on : .off
        flip.state = value.flippedHorizontally ? .on : .off
        parallax.state = value.allowsMouseParallax ? .on : .off

        let expanded = isExpanded
        let hasCanvas = canvasAspect != nil
        var showsCrop = false
        var showsHorizontalFit = false
        var showsVerticalFit = false
        if expanded, let aspect = canvasAspect {
            switch value.resolvedAlignment(systemFit: systemFit) {
            case .cover:
                showsCrop = screens.contains { abs($0.frame.width - $0.frame.height * aspect) > 1 }
            case .fit:
                for screen in screens {
                    let widthDifference = screen.frame.width - screen.frame.height * aspect
                    showsHorizontalFit = showsHorizontalFit || widthDifference > 1
                    showsVerticalFit = showsVerticalFit || widthDifference < -aspect
                }
            default: break
            }
        }
        let showsFree = expanded && hasCanvas && value.alignment == .free
        let showsBackdrop = showsFree && freeBackdropBase != nil
        if showsFree, let base = freeBackdropBase {
            if let rgb = value.freeBackdropRGB {
                backdrop.color = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                    green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            } else {
                backdrop.color = NSColor(srgbRed: CGFloat(base.count > 0 ? base[0] : 0.7),
                    green: CGFloat(base.count > 1 ? base[1] : 0.7), blue: CGFloat(base.count > 2 ? base[2] : 0.7),
                    alpha: 1)
            }
        } else {
            cancelBackdropEditing()
        }
        var layoutChanged = false
        func show(_ row: NSView, when visible: Bool) {
            guard row.isHidden == visible else { return }
            row.isHidden = !visible
            layoutChanged = true
        }
        show(alignmentRow, when: expanded && hasCanvas)
        show(crop, when: showsCrop)
        show(horizontal, when: showsFree || showsHorizontalFit)
        show(vertical, when: showsFree || showsVerticalFit)
        show(backdropRow, when: showsBackdrop)
        show(zoom, when: expanded)
        show(rate, when: expanded)
        show(flipRow, when: expanded)
        show(parallaxRow, when: expanded && hasParallax)
        show(listenRow, when: expanded && hasAudio)
        show(volume, when: expanded && hasSound)
        return layoutChanged
    }

    func height(for width: CGFloat) -> CGFloat {
        arrangedSubviews.filter { !$0.isHidden }.reduce(0) { total, row in
            let height = (row as? WorkshopPropertyRowView).map {
                WorkshopPropertyRowView.height(style: $0.style, content: $0.title.presentation, rowWidth: width)
            } ?? row.fittingSize.height
            return total + height + spacing
        }
    }

    var keyboardControls: [NSControl] {
        arrangedSubviews.filter { !$0.isHidden }.flatMap { row in
            let views = (row as? WorkshopPropertyRowView)?.content.arrangedSubviews ?? row.subviews
            return views.compactMap { $0 as? NSControl }.filter {
                ($0 is NSButton || $0 is NSSlider || $0 is NSColorWell) && $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor
            }
        }
    }

    func cancelBackdropEditing() {
        if backdrop.isActive { backdrop.deactivate() }
    }

    @objc private func changeDisclosure() { onDisclosureChanged?() }
    @objc private func changeAlignment() {
        edit(\.alignment, ScenePlaybackPresentation.Alignment.allCases[alignmentMenu.indexOfSelectedItem])
    }
    @objc private func changeCrop(_ slider: NSSlider) { edit(\.position, slider.integerValue) }
    @objc private func changeHorizontal(_ slider: NSSlider) { edit(\.horizontalPosition, slider.integerValue) }
    @objc private func changeVertical(_ slider: NSSlider) { edit(\.verticalPosition, slider.integerValue) }
    @objc private func changeBackdrop(_ sender: NSColorWell) {
        guard let color = sender.color.usingColorSpace(.sRGB) else { return }
        let red = UInt32((min(1, max(0, color.redComponent)) * 255).rounded())
        let green = UInt32((min(1, max(0, color.greenComponent)) * 255).rounded())
        let blue = UInt32((min(1, max(0, color.blueComponent)) * 255).rounded())
        edit(\.freeBackdropRGB, (red << 16) | (green << 8) | blue)
    }
    @objc private func changeZoom(_ slider: NSSlider) { edit(\.zoom, slider.integerValue) }
    @objc private func changeRate(_ slider: NSSlider) { edit(\.rate, slider.integerValue) }
    @objc private func changeVolume(_ slider: NSSlider) { edit(\.volume, slider.integerValue) }
    @objc private func changeFlip() { edit(\.flippedHorizontally, flip.state == .on) }
    @objc private func changeParallax() { edit(\.allowsMouseParallax, parallax.state == .on) }
    @objc private func changeListen() { edit(\.listensToAudio, listen.state == .on) }

    private func edit<T>(_ key: WritableKeyPath<ScenePlaybackPresentation, T>, _ value: T) {
        onEdit? { $0[keyPath: key] = value }
    }

    private final class SliderRow: WorkshopPropertyRowView {
        private let slider: WorkshopPropertySlider
        private let summary = NSTextField(labelWithString: "")
        private let displaysPercentage: Bool

        init(_ title: String, range: ClosedRange<Int>, target: AnyObject, action: Selector,
             displaysPercentage: Bool = false) {
            slider = WorkshopPropertySlider(value: Double(range.lowerBound), minValue: Double(range.lowerBound),
                maxValue: Double(range.upperBound), target: target, action: action)
            self.displaysPercentage = displaysPercentage
            super.init(style: .inlineSlider)
            self.title.stringValue = title
            slider.setAccessibilityLabel(title)
            addSlider(slider, summary: summary)
        }

        required init?(coder: NSCoder) { nil }

        func setValue(_ value: Int) {
            if !slider.isTrackingMouse { slider.integerValue = value }
            summary.stringValue = displaysPercentage ? (Double(value) / 100).formatted(.percent) : value.formatted()
        }
    }
}
