import AppKit

struct InspectorHostPresentation {
    let cardID: String
    let title: String
    let subtitle: String?
    let preferredWidth: CGFloat
    let chromeStyle: InspectorHostChromeStyle

    init(
        cardID: String,
        title: String,
        subtitle: String? = nil,
        preferredWidth: CGFloat = InspectorHostRequest.defaultPreferredWidth,
        chromeStyle: InspectorHostChromeStyle = .standard
    ) {
        self.cardID = cardID
        self.title = title
        self.subtitle = subtitle
        self.preferredWidth = preferredWidth
        self.chromeStyle = chromeStyle
    }
}
