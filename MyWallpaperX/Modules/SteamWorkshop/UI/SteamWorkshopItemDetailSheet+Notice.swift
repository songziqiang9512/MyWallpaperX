import AppKit

/// Notice/footer builders and the retry button for the item detail sheet.
/// Split from the sheet body so that file stays within the per-file budget.
extension AppKitSteamWorkshopItemDetailView {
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
        let button = ClosureButton(title: String(localized: "Retry"), actionHandler: retry)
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


    @objc func openProperties() {
        guard service.hasCompletedInstalledLibraryLoad else { return }
        guard let record = latestDownloadRecord, record.status == .ready else { return }
        switch record.contentType {
        case .unknown: return
        case .scene:
            SteamWorkshopSceneInspectionController.requestPropertyEditor(for: record)
        case .web:
            let editor = SteamWorkshopWebPropertyEditorView(record: record)
            if editor.presentsOnlyMessage, let message = editor.emptyStateMessage {
                SteamWorkshopPropertyPanelController.shared.showMessage(title: String(localized: "Web Property Adjustments"), subtitle: record.title, message: message)
            } else {
                SteamWorkshopPropertyPanelController.shared.show(title: String(localized: "Web Property Adjustments"), subtitle: record.title, content: editor)
            }
        case .video:
            SteamWorkshopPropertyPanelController.shared.showMessage(
                title: String(localized: "Video Properties"),
                subtitle: record.title,
                message: String(localized: "Video wallpapers have no author-adjustable properties. Volume, playback speed, and playback mode use the app’s playback settings."))
        }
    }
}

private final class ClosureButton: NSButton {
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
