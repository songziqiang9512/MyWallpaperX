import AppKit

enum InspectorHostActions {
    static func postOpen(module: ModuleIdentifier, presentation: InspectorHostPresentation) {
        let request = InspectorHostRequest(
            token: InspectorCardToken(module: module, cardID: presentation.cardID),
            title: presentation.title,
            subtitle: presentation.subtitle,
            preferredWidth: presentation.preferredWidth,
            chromeStyle: presentation.chromeStyle
        )
        NotificationCenter.default.post(name: .inspectorHostOpenRequested, object: request)
    }

    static func postClose(module: ModuleIdentifier? = nil, cardID: String? = nil) {
        NotificationCenter.default.post(
            name: .inspectorHostCloseRequested,
            object: InspectorHostDismissRequest(module: module, cardID: cardID)
        )
    }

    static func postMount(module: ModuleIdentifier, cardID: String, hostedView: NSView) {
        NotificationCenter.default.post(
            name: .inspectorHostMountContentRequested,
            object: InspectorHostMountRequest(
                token: InspectorCardToken(module: module, cardID: cardID),
                hostedView: hostedView
            )
        )
    }
}

extension InspectorHostPresentation {
    static func standard(
        cardID: String,
        title: String,
        subtitle: String? = nil,
        preferredWidth: CGFloat = InspectorHostRequest.defaultPreferredWidth,
    ) -> InspectorHostPresentation {
        InspectorHostPresentation(
            cardID: cardID,
            title: title,
            subtitle: subtitle,
            preferredWidth: preferredWidth,
            chromeStyle: .standard
        )
    }

    static func infoPanel(
        cardID: String,
        title: String,
        subtitle: String? = nil,
        preferredWidth: CGFloat = InspectorHostRequest.defaultPreferredWidth,
    ) -> InspectorHostPresentation {
        InspectorHostPresentation(
            cardID: cardID,
            title: title,
            subtitle: subtitle,
            preferredWidth: preferredWidth,
            chromeStyle: .infoPanel
        )
    }
}
