import AppKit

@MainActor
protocol WorkshopPropertyKeyTraversal: AnyObject {
    func focusNextPropertyControl(from responder: NSResponder?, reverse: Bool) -> Bool
}

/// Shared presentation only; each engine keeps its own values and action targets.
@MainActor
class WorkshopPropertyRowView: NSView {
    enum Style {
        case note, group, groupDisclosure, inline, choice, inlineSlider, stacked, resource

        var isGroup: Bool { self == .group || self == .groupDisclosure }
        var hasTrailingAccessory: Bool { self == .inline || self == .groupDisclosure }
        var trailingWidthLimit: CGFloat? {
            switch self {
            case .choice: 144
            case .inlineSlider: 180
            default: nil
            }
        }
    }
    let title = WorkshopPropertyTitleView()
    let content = NSStackView()
    let style: Style
    private var measuredWidth: CGFloat = 0

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        let isLabel = style == .note || style == .group
        title.font = Self.font(for: style)
        title.textColor = isLabel || style.isGroup ? .secondaryLabelColor : .labelColor
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.translatesAutoresizingMaskIntoConstraints = false
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4).isActive = true
        if style.trailingWidthLimit == nil {
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: style.hasTrailingAccessory ? -64 : -4).isActive = true
        }
        if isLabel {
            title.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        } else {
            addSubview(content)
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4).isActive = true
            if let limit = style.trailingWidthLimit {
                content.distribution = .fill
                NSLayoutConstraint.activate([
                    title.trailingAnchor.constraint(equalTo: content.leadingAnchor, constant: -12),
                    title.centerYAnchor.constraint(equalTo: centerYAnchor),
                    content.centerYAnchor.constraint(equalTo: centerYAnchor),
                    content.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.5, constant: -4),
                    content.widthAnchor.constraint(lessThanOrEqualToConstant: limit)
                ])
                if style == .inlineSlider {
                    let preferredWidth = content.widthAnchor.constraint(equalToConstant: limit)
                    preferredWidth.priority = .init(499)
                    preferredWidth.isActive = true
                }
            } else if style.hasTrailingAccessory {
                NSLayoutConstraint.activate([
                    title.centerYAnchor.constraint(equalTo: centerYAnchor),
                    content.widthAnchor.constraint(equalToConstant: 44),
                    content.centerYAnchor.constraint(equalTo: centerYAnchor)
                ])
            } else {
                NSLayoutConstraint.activate([
                    title.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                    content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                    content.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
                    content.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
                ])
            }
        }
    }
    required init?(coder: NSCoder) { nil }

    convenience init(style: Style, title: String, control: NSControl) {
        self.init(style: style)
        self.title.stringValue = title
        control.setAccessibilityLabel(title)
        control.translatesAutoresizingMaskIntoConstraints = false
        if style.hasTrailingAccessory { addTrailingControl(control) }
        else { content.addArrangedSubview(control) }
    }

    func addTrailingControl(_ control: NSControl) {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(spacer)
        content.addArrangedSubview(control)
    }

    func addSlider(_ slider: NSSlider, summary: NSTextField) {
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        summary.textColor = .secondaryLabelColor
        summary.translatesAutoresizingMaskIntoConstraints = false
        summary.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        content.addArrangedSubview(slider)
        if summary.isEditable {
            summary.cell?.usesSingleLineMode = true
            summary.cell?.isScrollable = true
            let fieldSurface = WallpaperFormFieldStyle.wrapping(summary, height: 20)
            content.addArrangedSubview(fieldSurface)
            fieldSurface.widthAnchor.constraint(equalToConstant: 64).isActive = true
            summary.allowsExpansionToolTips = true
        } else {
            content.addArrangedSubview(summary)
        }
    }

    static func font(for style: Style) -> NSFont {
        .systemFont(ofSize: style == .note || style.isGroup ? 12 : 13,
            weight: style.isGroup ? .semibold : .regular)
    }
    static func titleWidth(style: Style, rowWidth: CGFloat) -> CGFloat {
        if let limit = style.trailingWidthLimit { return max(1, rowWidth - 20 - min(limit, (rowWidth - 8) / 2)) }
        return max(1, rowWidth - (style.hasTrailingAccessory ? 68 : 8))
    }
    static func height(style: Style, text: String, rowWidth: CGFloat) -> CGFloat {
        height(style: style, content: .init(text: text), rowWidth: rowWidth)
    }
    static func height(style: Style, content: WorkshopPropertyTextContent, rowWidth: CGFloat) -> CGFloat {
        let textHeight = WorkshopPropertyTitleView.height(content: content,
            width: titleWidth(style: style, rowWidth: rowWidth), font: font(for: style))
        let controlsHeight: CGFloat = style == .resource ? 62 : (style == .stacked ? 34 : 0)
        return max(style == .note || style.isGroup ? 30 : 40, textHeight + 18 + controlsHeight)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric,
            height: Self.height(style: style, content: title.presentation, rowWidth: bounds.width > 0 ? bounds.width : 324))
    }
    override func layout() {
        title.preferredMaxLayoutWidth = max(1, title.bounds.width)
        if abs(measuredWidth - bounds.width) > 0.5 {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        super.layout()
    }
}

/// Text and authored horizontal rules share the same measurement in both lists.
@MainActor
final class WorkshopPropertyTitleView: NSView {
    private let stack = NSStackView()
    private(set) var presentation = WorkshopPropertyTextContent(text: "")
    var font: NSFont = .systemFont(ofSize: 13)
    var textColor: NSColor = .labelColor
    var stringValue: String {
        get { presentation.text }
        set { setPresentation(.init(text: newValue)) }
    }
    var preferredMaxLayoutWidth: CGFloat = 0 {
        didSet {
            guard abs(oldValue - preferredMaxLayoutWidth) > 0.5 else { return }
            for label in stack.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
                label.preferredMaxLayoutWidth = preferredMaxLayoutWidth
            }
            invalidateIntrinsicContentSize()
        }
    }
    init() {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }
    func setPresentation(_ content: WorkshopPropertyTextContent) {
        guard presentation != content else { return }
        presentation = content
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for segment in content.segments {
            let view: NSView
            switch segment {
            case let .text(text):
                let label = NSTextField(wrappingLabelWithString: text)
                label.font = font
                label.textColor = textColor
                label.preferredMaxLayoutWidth = preferredMaxLayoutWidth
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                view = label
            case .separator:
                let line = NSBox()
                line.boxType = .separator
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                view = line
            }
            view.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        invalidateIntrinsicContentSize()
    }
    static func height(content: WorkshopPropertyTextContent, width: CGFloat, font: NSFont) -> CGFloat {
        content.segments.reduce(CGFloat(max(0, content.segments.count - 1)) * 6) { height, segment in
            switch segment {
            case .separator: return height + 1
            case let .text(text):
                let rect = (text as NSString).boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
                return height + ceil(rect.height)
            }
        }
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric,
            height: Self.height(content: presentation, width: preferredMaxLayoutWidth > 0 ? preferredMaxLayoutWidth : 324, font: font))
    }
}

@MainActor
final class WorkshopPropertyScrollView: NSScrollView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        contentView.wantsLayer = true
        drawsBackground = false
        hasVerticalScroller = true
        let scroller = PropertyScroller()
        scroller.isHidden = true
        verticalScroller = scroller
        hasHorizontalScroller = false
    }
    required init?(coder: NSCoder) { nil }
    private final class PropertyScroller: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }
        override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
        // Collection views require scrolling enabled for content sizing. Hide
        // only the scroller, including after content/clip or system-style changes.
        override var isHidden: Bool {
            get { super.isHidden }
            set { super.isHidden = true }
        }
    }
}

@MainActor
enum WorkshopPropertyPanelLayout {
    static let rowSpacing: CGFloat = 6

    static func disclosureButton(target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: "", target: target, action: action)
        button.bezelStyle = .disclosure
        button.setButtonType(.onOff)
        return button
    }

    static func numericInput(_ raw: String) -> Double? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let number = Double(input), number.isFinite else { return nil }
        return number
    }

    static func resetRow(_ reset: NSButton) -> NSView {
        reset.bezelStyle = .glass
        reset.borderShape = .capsule
        reset.controlSize = .small
        reset.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        reset.imagePosition = .imageLeading
        reset.translatesAutoresizingMaskIntoConstraints = false
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(reset)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 40),
            reset.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            reset.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            reset.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 4)
        ])
        return row
    }

    static func install(in view: NSView, status: NSTextField? = nil, scrollView: NSScrollView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [scrollView] + (status.map { [$0] } ?? []))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        for child in stack.arrangedSubviews { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }
}
