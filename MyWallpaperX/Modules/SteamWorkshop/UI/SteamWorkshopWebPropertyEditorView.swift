import AppKit
import UniformTypeIdentifiers
import ObjectiveC

/// Author controls reuse the existing Web property persistence and preview owners.
final class SteamWorkshopWebPropertyEditorView: NSView {
    /// 颜色属性最后一个 colorChanged 后的提交去抖窗（覆盖色板 popover 路径，
    /// 见 WebPropertyActionTarget.schedulePendingColorCommit）。
    static let colorCommitDebounceInterval: TimeInterval = 0.6

    private let service = SteamWorkshopService.shared
    private let record: SteamWorkshopDownloadRecord
    private let contentStack = NSStackView()
    private let scrollView = WorkshopPropertyScrollView()
    private let reset = NSButton(title: String(localized: "Restore Defaults"), target: nil, action: nil)
    private lazy var resetRow = WorkshopPropertyPanelLayout.resetRow(reset)
    private(set) var emptyStateMessage: String?
    var presentsOnlyMessage: Bool { reset.isHidden && emptyStateMessage != nil }
    private let emptyMessage = NSTextField(wrappingLabelWithString: "")
    /// 当前在树行控件的 action target（rebuild 时随控件一并退役）：
    /// 「恢复默认」需要先冲刷它们的挂起颜色，否则 reset 后 0.6s 去抖/deinit
    /// 会把旧值重新提交，部分回滚恢复默认。
    private var actionTargets: [WebPropertyActionTarget] = []

    init(record: SteamWorkshopDownloadRecord) {
        self.record = record
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = WorkshopPropertyPanelLayout.rowSpacing
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let document = PropertyDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)
        scrollView.documentView = document
        setContentHuggingPriority(.defaultLow, for: .vertical)
        reset.target = self
        reset.action = #selector(resetProperties)
        reset.toolTip = String(localized: "Restore Default Properties for This Web Wallpaper")
        WorkshopPropertyPanelLayout.install(in: self, scrollView: scrollView)
        emptyMessage.alignment = .center
        emptyMessage.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyMessage)
        NSLayoutConstraint.activate([
            emptyMessage.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyMessage.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyMessage.widthAnchor.constraint(equalTo: widthAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: document.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        rebuild()
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 400) }

    private func rebuild(preservingScrollPosition: Bool = true) {
        defer {
            emptyMessage.stringValue = emptyStateMessage ?? ""
            emptyMessage.isHidden = emptyStateMessage == nil
            scrollView.isHidden = emptyStateMessage != nil
        }
        let origin = scrollView.contentView.bounds.origin
        // 提交触发的全量重建会销毁所有行控件；正在被键盘/VoiceOver 调节的滑块以
        // definition.key 为 identifier，重建后据此恢复第一响应者，连续调节不中断。
        let editingSliderIdentifier: NSUserInterfaceItemIdentifier?
        if let slider = window?.firstResponder as? WorkshopPropertySlider,
           slider.isDescendant(of: contentStack) {
            editingSliderIdentifier = slider.identifier
        } else {
            editingSliderIdentifier = nil
        }
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        // 旧 target 随控件退役；数组清空避免强持有跨越 rebuild。正确性不
        // 依赖销毁时序：reset 路径的 pending 已提前废弃，普通 rebuild 的
        // deinit 冲刷兜底与批十三语义一致。
        actionTargets.removeAll()
        emptyStateMessage = nil
        guard let descriptor = service.resolvedWebProjectDescriptor(for: record) else {
            reset.isHidden = true
            emptyStateMessage = String(localized: "Properties for this wallpaper are unavailable.\nDownload its dependencies first.")
            return
        }
        let values = service.effectiveWebPropertyValues(for: record, descriptor: descriptor)
        let definitions = descriptor.propertyDefinitions.filter {
            service.shouldRenderWebPropertyControl($0, staticContentSummary: descriptor.staticContentSummary)
                && service.shouldDisplayWebProperty($0, values: values, definitions: descriptor.propertyDefinitions)
        }
        reset.isHidden = !descriptor.propertyDefinitions.contains {
            $0.kind != .label && $0.kind != .group
                && service.shouldRenderWebPropertyControl($0, staticContentSummary: descriptor.staticContentSummary)
        }
        if definitions.isEmpty {
            emptyStateMessage = String(localized: "This Web wallpaper has no adjustable supported properties,\nor its property model couldn’t be parsed.")
        }
        for definition in definitions {
            let titleContent = displayContent(definition)
            if (definition.kind == .label || definition.kind == .group) && titleContent.isEmpty { continue }
            let row = webPropertyControl(definition: definition, titleContent: titleContent, value: values[definition.key] ?? definition.defaultValue,
                visibleOptions: service.visibleWebPropertyOptions(for: definition, values: values, definitions: descriptor.propertyDefinitions), record: record)
            contentStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        if !reset.isHidden {
            // Conditions may hide their own controller. Defaults must remain
            // reachable even when the current projection has no author rows.
            emptyStateMessage = nil
            contentStack.insertArrangedSubview(resetRow, at: 0)
            resetRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        } else if contentStack.arrangedSubviews.isEmpty {
            emptyStateMessage = String(localized: "This Web wallpaper has no adjustable supported properties,\nor its property model couldn’t be parsed.")
        }
        layoutSubtreeIfNeeded()
        if preservingScrollPosition { scrollView.contentView.scroll(to: origin) }
        if let editingSliderIdentifier,
           let restored = slider(withIdentifier: editingSliderIdentifier, in: contentStack) {
            window?.makeFirstResponder(restored)
        }
    }

    private func slider(withIdentifier identifier: NSUserInterfaceItemIdentifier, in view: NSView) -> WorkshopPropertySlider? {
        if let slider = view as? WorkshopPropertySlider, slider.identifier == identifier { return slider }
        for child in view.subviews {
            if let match = slider(withIdentifier: identifier, in: child) { return match }
        }
        return nil
    }
    @objc private func resetProperties() {
        // 先废弃全部挂起颜色（含去抖 workItem）：reset 后任何迟到提交都会
        // 部分回滚「恢复默认」。
        for target in actionTargets {
            target.discardPendingColor()
        }
        service.resetWebPropertyValues(for: record)
        rebuild()
    }
    private func label(_ text: String, font: NSFont, color: NSColor, lines: Int) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font; label.textColor = color; label.maximumNumberOfLines = lines
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    private func spacer() -> NSView {
        let view = NSView(); view.setContentHuggingPriority(.defaultLow, for: .horizontal); return view
    }
    private func webPropertyControl(
        definition: SteamWorkshopWebPropertyDefinition,
        titleContent: WorkshopPropertyTextContent,
        value: SteamWorkshopWebPropertyValue,
        visibleOptions: [SteamWorkshopWebPropertyOption],
        record: SteamWorkshopDownloadRecord
    ) -> NSView {
        let style: WorkshopPropertyRowView.Style = switch definition.kind {
        case .label: .note
        case .group: .group
        case .toggle, .color: .inline
        case .combo: .choice
        case .file, .directory: .resource
        default: .stacked
        }
        let row = WorkshopPropertyRowView(style: style)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.title.setPresentation(titleContent)
        guard definition.kind != .label && definition.kind != .group else { return row }
        let titleText = row.title.stringValue
        let summary = definition.kind == .slider ? label(valueSummary(value, definition: definition),
            font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor, lines: 1) : nil
        let control = controlView(definition: definition, titleText: titleText, value: value, visibleOptions: visibleOptions,
            record: record, summaryLabel: summary)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(titleText)
        if definition.kind == .toggle { row.content.addArrangedSubview(spacer()) }
        row.content.addArrangedSubview(control)
        if let summary {
            summary.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            row.content.addArrangedSubview(summary)
        }
        return row
    }

    private func displayContent(_ definition: SteamWorkshopWebPropertyDefinition) -> WorkshopPropertyTextContent {
        let content = definition.displayTitleMarkup.map { WorkshopPropertyTextContent(markup: $0) }
            ?? definition.displayTitle.map { WorkshopPropertyTextContent(text: $0) }
            ?? WorkshopPropertyTextContent(markup: WorkshopPropertyDisplayResolver().string(definition.title))
        return content.isEmpty && definition.kind != .label && definition.kind != .group ? .init(text: String(localized: "Unnamed Property")) : content
    }

    private func controlView(
        definition: SteamWorkshopWebPropertyDefinition,
        titleText: String,
        value: SteamWorkshopWebPropertyValue,
        visibleOptions: [SteamWorkshopWebPropertyOption],
        record: SteamWorkshopDownloadRecord,
        summaryLabel: NSTextField?
    ) -> NSView {
        switch definition.kind {
        case .slider:
            let target = makeActionTarget(record: record, definition: definition, summaryLabel: summaryLabel)
            let slider = WorkshopPropertySlider(value: value.numberValue ?? definition.defaultValue.numberValue ?? definition.minimumValue ?? 0,
                                           minValue: definition.minimumValue ?? 0,
                                           maxValue: definition.maximumValue ?? max((definition.minimumValue ?? 0) + 1, value.numberValue ?? 1),
                                           target: target,
                                           action: #selector(WebPropertyActionTarget.sliderChanged(_:)))
            slider.isContinuous = true
            slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
            slider.identifier = NSUserInterfaceItemIdentifier(definition.key)
            slider.translatesAutoresizingMaskIntoConstraints = false
            if let step = definition.stepValue,
               slider.setAuthoredStep(step, allowsFractional: definition.allowsFractionalValues) {
                target.lastSteppedValue = slider.doubleValue
                slider.onTrackingBegan = { [weak target] _ in
                    target?.stepTrackingStart = target?.lastSteppedValue
                }
            }
            slider.onTrackingEnded = { [weak target] slider in
                target?.sliderTrackingEnded(slider)
            }
            retainActionTarget(target, for: slider)
            return slider
        case .toggle:
            let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            checkbox.state = (value.boolValue ?? definition.defaultValue.boolValue ?? false) ? .on : .off
            let target = makeActionTarget(record: record, definition: definition)
            checkbox.target = target
            checkbox.action = #selector(WebPropertyActionTarget.toggleChanged(_:))
            retainActionTarget(target, for: checkbox)
            return checkbox
        case .combo:
            let popup = NSPopUpButton()
            popup.lineBreakMode = .byTruncatingTail
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if visibleOptions.isEmpty {
                popup.addItem(withTitle: String(localized: "No options available"))
                popup.isEnabled = false
            } else {
                var selectedValueID: String?
                if visibleOptions.contains(where: { $0.value == value }) == false {
                    popup.addItem(withTitle: String(localized: "Current value: \(valueSummary(value, definition: definition)) (not selectable)"))
                    popup.lastItem?.isEnabled = false
                    popup.selectItem(at: 0)
                }
                visibleOptions.forEach { option in
                    let display = option.displayLabel ?? WorkshopPropertyDisplayResolver.plainText(
                        WorkshopPropertyDisplayResolver().string(option.label)) ?? option.label
                    let item = NSMenuItem(title: display, action: nil, keyEquivalent: "")
                    item.representedObject = option.id as NSString
                    popup.menu?.addItem(item)
                    if option.value == value {
                        selectedValueID = option.id
                    }
                }
                if let selectedValueID,
                   let item = popup.itemArray.first(where: { ($0.representedObject as? String) == selectedValueID }) {
                    popup.select(item)
                }
            }
            let target = makeActionTarget(record: record, definition: definition, visibleOptions: visibleOptions)
            popup.target = target
            popup.action = #selector(WebPropertyActionTarget.popupChanged(_:))
            retainActionTarget(target, for: popup)
            return popup
        case .file, .directory:
            let row = NSStackView()
            row.orientation = .vertical
            row.alignment = .trailing
            row.spacing = 8
            let path = value.stringValue ?? ""
            let name = label(path.isEmpty ? (definition.kind == .directory ? String(localized: "No Folder Selected") : String(localized: "No File Selected")) : URL(fileURLWithPath: path).lastPathComponent,
                font: .systemFont(ofSize: 13), color: .secondaryLabelColor, lines: 1)
            name.lineBreakMode = .byTruncatingMiddle
            let buttons = NSStackView()
            buttons.orientation = .horizontal
            buttons.spacing = 8
            let target = makeActionTarget(record: record, definition: definition, summaryLabel: summaryLabel)
            let choose = NSButton(title: definition.kind == .directory ? String(localized: "Choose Folder") : String(localized: "Choose File"), target: target,
                action: #selector(WebPropertyActionTarget.choosePath(_:)))
            choose.bezelStyle = .rounded
            choose.controlSize = .small
            choose.image = NSImage(systemSymbolName: definition.kind == .directory ? "folder.badge.plus" : "photo.badge.plus", accessibilityDescription: nil)
            choose.imagePosition = .imageLeading
            retainActionTarget(target, for: choose)
            if !path.isEmpty {
                let clear = NSButton(title: "", target: target, action: #selector(WebPropertyActionTarget.clearPath(_:)))
                clear.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: String(localized: "Clear Selection"))
                clear.isBordered = false
                clear.toolTip = String(localized: "Clear Selection")
                buttons.addArrangedSubview(clear)
            }
            buttons.addArrangedSubview(choose)
            row.addArrangedSubview(name)
            row.addArrangedSubview(buttons)
            name.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
            return row
        case .label, .group:
            return label(definition.title, font: definition.kind == .group ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 12), color: .labelColor, lines: 0)
        case .color:
            return colorControl(value: value, definition: definition, record: record, summaryLabel: summaryLabel)
        case .text, .unknown:
            let target = makeActionTarget(record: record, definition: definition, summaryLabel: summaryLabel)
            let text = textValue(value, definition: definition)
            target.committedText = (text, value)
            let stringInput = value.stringValue != nil && definition.defaultValue.stringValue != nil
            let field = textField(text, placeholder: titleText,
                stringInput: stringInput, target: target, action: #selector(WebPropertyActionTarget.textChanged(_:)))
            guard stringInput else { return field }
            field.setAccessibilityLabel(titleText)
            return WallpaperFormFieldStyle.wrapping(field)
        }
    }

    private func colorControl(
        value: SteamWorkshopWebPropertyValue,
        definition: SteamWorkshopWebPropertyDefinition,
        record: SteamWorkshopDownloadRecord,
        summaryLabel: NSTextField?
    ) -> NSView {
        let target = makeActionTarget(record: record, definition: definition, summaryLabel: summaryLabel)
        let colorWell = NSColorWell(frame: NSRect(x: 0, y: 0, width: 42, height: 26))
        colorWell.supportsAlpha = false
        colorWell.color = color(from: value.stringValue ?? definition.defaultValue.stringValue ?? "0 0 0")
        colorWell.target = target
        colorWell.action = #selector(WebPropertyActionTarget.colorChanged(_:))
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        retainActionTarget(target, for: colorWell)
        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 42),
            colorWell.heightAnchor.constraint(equalToConstant: 26)
        ])
        return colorWell
    }

    private func retainActionTarget(_ target: WebPropertyActionTarget, for control: NSControl) {
        objc_setAssociatedObject(control, "[\(Unmanaged.passUnretained(control).toOpaque())].target", target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func makeActionTarget(
        record: SteamWorkshopDownloadRecord,
        definition: SteamWorkshopWebPropertyDefinition,
        visibleOptions: [SteamWorkshopWebPropertyOption] = [],
        summaryLabel: NSTextField? = nil
    ) -> WebPropertyActionTarget {
        let target = WebPropertyActionTarget(
            view: self,
            record: record,
            definition: definition,
            visibleOptions: visibleOptions,
            summaryLabel: summaryLabel
        )
        actionTargets.append(target)
        return target
    }

    private func updateWebProperty(_ value: SteamWorkshopWebPropertyValue, definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord, preview: Bool = false) {
        if preview {
            service.previewWebPropertyValue(value, for: definition, record: record)
            return
        } else {
            service.updateWebPropertyValue(value, for: definition, record: record)
        }
        DispatchQueue.main.async { [weak self] in self?.rebuild(preservingScrollPosition: true) }
    }

    private func textField(_ value: String, placeholder: String, stringInput: Bool, target: AnyObject, action: Selector) -> NSTextField {
        let field: NSTextField = stringInput ? WallpaperFormTextField(string: value) : NSTextField(string: value)
        field.placeholderString = placeholder
        field.target = target
        field.action = action
        field.delegate = target as? NSTextFieldDelegate
        field.translatesAutoresizingMaskIntoConstraints = false
        retainActionTarget(target as! WebPropertyActionTarget, for: field)
        return field
    }

    private func textValue(_ value: SteamWorkshopWebPropertyValue, definition: SteamWorkshopWebPropertyDefinition) -> String {
        if let stringValue = value.stringValue { return stringValue }
        if let numberValue = value.numberValue { return formattedNumber(numberValue, allowsFractional: true, precision: definition.fractionalPrecision) }
        if let boolValue = value.boolValue { return boolValue ? "true" : "false" }
        return ""
    }

    private func color(from raw: String) -> NSColor {
        guard let components = SteamWorkshopService.parseWebColorComponents(from: raw) else {
            return .black
        }
        return NSColor(
            deviceRed: components.red,
            green: components.green,
            blue: components.blue,
            alpha: 1
        )
    }

    private func colorString(from color: NSColor) -> String {
        let resolved = color.usingColorSpace(.deviceRGB) ?? .black
        return String(
            format: "%.6f %.6f %.6f",
            resolved.redComponent,
            resolved.greenComponent,
            resolved.blueComponent
        )
    }

    private func valueSummary(_ value: SteamWorkshopWebPropertyValue, definition: SteamWorkshopWebPropertyDefinition) -> String {
        if let stringValue = value.stringValue { return SteamWorkshopService.normalizedWebDisplayText(stringValue) }
        if let numberValue = value.numberValue {
            if definition.stepValue != nil, definition.allowsFractionalValues {
                return numberValue.formatted(.number.grouping(.never).precision(.fractionLength(0...15)))
            }
            return formattedNumber(numberValue, allowsFractional: definition.allowsFractionalValues,
                                   precision: definition.fractionalPrecision)
        }
        if let boolValue = value.boolValue { return boolValue ? String(localized: "On") : String(localized: "Off") }
        return "-"
    }

    private func formattedNumber(_ value: Double, allowsFractional: Bool, precision: Int?) -> String {
        if !allowsFractional {
            return String(Int(value.rounded()))
        }
        let digits = max(precision ?? 2, 0)
        return String(format: "%.\(digits)f", value)
    }

    private func normalizedSliderValue(_ value: Double, definition: SteamWorkshopWebPropertyDefinition) -> Double {
        if definition.allowsFractionalValues {
            let precision = SteamWorkshopService.effectiveWebSliderPrecision(for: definition) ?? 2
            guard precision >= 0 else { return value }
            let scale = pow(10.0, Double(precision))
            return (value * scale).rounded() / scale
        }
        return value.rounded()
    }

    private func allowedContentTypes(for fileType: String?) -> [UTType] {
        guard let normalized = fileType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else { return [] }
        switch normalized {
        case "image": return [.image]
        case "video": return [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        case "audio", "music": return [.audio, .mp3, .mpeg4Audio]
        case "font": return [.font]
        default: return []
        }
    }

    private final class WebPropertyActionTarget: NSObject, NSTextFieldDelegate {
        weak var view: SteamWorkshopWebPropertyEditorView?
        let record: SteamWorkshopDownloadRecord
        let definition: SteamWorkshopWebPropertyDefinition
        let visibleOptions: [SteamWorkshopWebPropertyOption]
        weak var summaryLabel: NSTextField?
        var committedText: (text: String, value: SteamWorkshopWebPropertyValue)?
        private var previewedText: String?
        private var pendingColorString: String?
        private var colorPanelCloseObserver: NSObjectProtocol?
        private var pendingColorCommitWorkItem: DispatchWorkItem?
        var lastSteppedValue: Double?
        var stepTrackingStart: Double?

        init(
            view: SteamWorkshopWebPropertyEditorView,
            record: SteamWorkshopDownloadRecord,
            definition: SteamWorkshopWebPropertyDefinition,
            visibleOptions: [SteamWorkshopWebPropertyOption] = [],
            summaryLabel: NSTextField? = nil
        ) {
            self.view = view
            self.record = record
            self.definition = definition
            self.visibleOptions = visibleOptions
            self.summaryLabel = summaryLabel
        }

        deinit {
            if let colorPanelCloseObserver {
                NotificationCenter.default.removeObserver(colorPanelCloseObserver)
            }
            // rebuild 销毁行控件时（例如色板挂起期间提交了另一个属性）冲刷
            // 未提交的颜色：否则挂起值随 target 释放无声丢失（改了 A 丢 B）。
            commitPendingColor()
        }

        @objc func toggleChanged(_ sender: NSButton) {
            view?.updateWebProperty(.bool(sender.state == .on), definition: definition, record: record)
        }

        @objc func popupChanged(_ sender: NSPopUpButton) {
            guard let selectedID = sender.selectedItem?.representedObject as? String,
                  let option = visibleOptions.first(where: { $0.id == selectedID }) else { return }
            view?.updateWebProperty(option.value, definition: definition, record: record)
        }

        @objc func sliderChanged(_ sender: NSSlider) {
            let tracking = (sender as? WorkshopPropertySlider)?.isTrackingMouse ?? sender.isHighlighted
            let raw = sender.doubleValue
            let normalized: Double
            if let slider = sender as? WorkshopPropertySlider, let lastSteppedValue {
                guard raw != lastSteppedValue else { return }
                normalized = slider.snappedValue(raw)
                sender.doubleValue = normalized
                guard normalized != lastSteppedValue else { return }
                self.lastSteppedValue = normalized
            } else {
                normalized = view?.normalizedSliderValue(raw, definition: definition) ?? raw
                sender.doubleValue = normalized
            }
            summaryLabel?.stringValue = view?.valueSummary(.number(normalized), definition: definition) ?? String(normalized)
            view?.updateWebProperty(.number(normalized), definition: definition, record: record, preview: tracking)
        }

        func sliderTrackingEnded(_ sender: NSSlider) {
            guard let start = stepTrackingStart else {
                sliderChanged(sender)
                return
            }
            stepTrackingStart = nil
            guard let value = lastSteppedValue, value != start else { return }
            view?.updateWebProperty(.number(value), definition: definition, record: record)
        }

        @objc func textChanged(_ sender: NSTextField) {
            commitTextFieldValue(sender.stringValue)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            previewTextFieldValue(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commitTextFieldValue(field.stringValue)
        }

        @objc func colorChanged(_ sender: NSColorWell) {
            guard let colorString = view?.colorString(from: sender.color) else { return }
            observeColorPanelCloseIfNeeded()
            pendingColorString = colorString
            summaryLabel?.stringValue = view?.valueSummary(.string(colorString), definition: definition) ?? colorString
            view?.updateWebProperty(.string(colorString), definition: definition, record: record, preview: true)
            schedulePendingColorCommit()
        }

        @objc func choosePath(_ sender: NSButton) {
            let panel = NSOpenPanel()
            let selectsDirectories = definition.kind == .directory
            panel.canChooseFiles = !selectsDirectories
            panel.canChooseDirectories = selectsDirectories
            panel.allowsMultipleSelection = false
            panel.resolvesAliases = true
            panel.canCreateDirectories = selectsDirectories
            panel.prompt = selectsDirectories ? String(localized: "Choose Folder") : String(localized: "Choose File")
            if !selectsDirectories {
                panel.allowedContentTypes = view?.allowedContentTypes(for: definition.fileType) ?? []
            }
            if panel.runModal() == .OK, let url = panel.url {
                view?.updateWebProperty(.string(url.path), definition: definition, record: record)
            }
        }

        @objc func clearPath(_ sender: NSButton) {
            view?.updateWebProperty(.string(""), definition: definition, record: record)
        }

        private func observeColorPanelCloseIfNeeded() {
            guard colorPanelCloseObserver == nil else { return }
            colorPanelCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: NSColorPanel.shared,
                queue: .main
            ) { [weak self] _ in
                self?.commitPendingColor()
            }
        }

        private func previewTextFieldValue(_ rawValue: String) {
            pendingColorString = nil
            let value: SteamWorkshopWebPropertyValue
            if let committedText, committedText.text.utf8.elementsEqual(rawValue.utf8) {
                value = committedText.value
            } else {
                value = webPropertyValue(from: rawValue)
            }
            summaryLabel?.stringValue = view?.valueSummary(value, definition: definition) ?? rawValue
            guard let view else { return }
            view.updateWebProperty(value, definition: definition, record: record, preview: true)
            previewedText = rawValue
        }

        private func commitTextFieldValue(_ rawValue: String) {
            pendingColorString = nil
            guard let view else { return }
            if let committedText, rawValue.utf8.elementsEqual(committedText.text.utf8) {
                // Canceling editing can restore the original field value
                // without a final change notification. Retire only that preview.
                if let previewedText, !previewedText.utf8.elementsEqual(rawValue.utf8) {
                    view.updateWebProperty(committedText.value, definition: definition, record: record, preview: true)
                }
                previewedText = nil
                return
            }
            let value = webPropertyValue(from: rawValue)
            view.updateWebProperty(value, definition: definition, record: record)
            committedText = (rawValue, value)
            previewedText = nil
        }

        /// 颜色提交的去抖窗：NSColorWell 在 macOS 12+ 弹的是内建色板
        /// popover（非 NSColorPanel，willClose 永不触发），面板关闭观察者
        /// 覆盖不了这条路径——最后一个 colorChanged 后 0.6s 静默即提交，
        /// 拖动期间持续重置（连续 preview，不触发 rebuild 打断交互）。
        private func schedulePendingColorCommit() {
            pendingColorCommitWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.commitPendingColor()
            }
            pendingColorCommitWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + SteamWorkshopWebPropertyEditorView.colorCommitDebounceInterval, execute: workItem)
        }

        private func commitPendingColor() {
            pendingColorCommitWorkItem?.cancel()
            pendingColorCommitWorkItem = nil
            guard let pendingColorString else { return }
            self.pendingColorString = nil
            view?.updateWebProperty(.string(pendingColorString), definition: definition, record: record)
        }

        /// 「恢复默认」用：废弃挂起颜色与去抖（不提交）——reset 后的迟到
        /// 提交会部分回滚恢复默认。
        func discardPendingColor() {
            pendingColorCommitWorkItem?.cancel()
            pendingColorCommitWorkItem = nil
            pendingColorString = nil
        }

        private func webPropertyValue(from rawValue: String) -> SteamWorkshopWebPropertyValue {
            if definition.kind == .slider, let value = Double(rawValue) {
                return .number(value)
            }
            return .string(rawValue)
        }
    }
}

private final class PropertyDocumentView: NSView {
    override var isFlipped: Bool { true }
}
