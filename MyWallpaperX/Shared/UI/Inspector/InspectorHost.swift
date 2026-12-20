//
//  InspectorHost.swift
//  MyWallpaperX
//

import AppKit

enum InspectorHostChromeStyle: String {
    case standard
    case infoPanel
}

struct InspectorCardToken: Hashable, Identifiable {
    let module: ModuleIdentifier
    let cardID: String

    var id: String {
        "\(module.rawValue):\(cardID)"
    }
}

struct InspectorHostRequest: Equatable {
    static let defaultPreferredWidth: CGFloat = 360
    static let minimumPreferredWidth: CGFloat = 300
    static let maximumPreferredWidth: CGFloat = 460

    let token: InspectorCardToken
    let title: String
    let subtitle: String?
    let preferredWidth: CGFloat
    let chromeStyle: InspectorHostChromeStyle

    init(
        token: InspectorCardToken,
        title: String,
        subtitle: String? = nil,
        preferredWidth: CGFloat = InspectorHostRequest.defaultPreferredWidth,
        chromeStyle: InspectorHostChromeStyle = .standard
    ) {
        self.token = token
        self.title = title
        self.subtitle = subtitle
        self.preferredWidth = min(
            max(preferredWidth, Self.minimumPreferredWidth),
            Self.maximumPreferredWidth
        )
        self.chromeStyle = chromeStyle
    }


}

struct InspectorHostDismissRequest {
    let module: ModuleIdentifier?
    let cardID: String?

    init(module: ModuleIdentifier? = nil, cardID: String? = nil) {
        self.module = module
        self.cardID = cardID
    }

    func matches(_ token: InspectorCardToken) -> Bool {
        if let module, module != token.module {
            return false
        }
        if let cardID, cardID != token.cardID {
            return false
        }
        return true
    }
}

struct InspectorHostMountRequest {
    let token: InspectorCardToken
    let hostedView: NSView

    init(token: InspectorCardToken, hostedView: NSView) {
        self.token = token
        self.hostedView = hostedView
    }
}

@MainActor
final class InspectorHostStore {
    private(set) var currentRequest: InspectorHostRequest?
    private(set) var hostedContentView: NSView?
    private var hasMountedCurrentRequest = false
    var onChange: (() -> Void)?

    var isPresented: Bool {
        currentRequest != nil
    }

    func present(_ request: InspectorHostRequest) {
        // Keep the previous view mounted until the coordinator posts the next
        // mount. Clearing here exposes an empty frame between two cards.
        hasMountedCurrentRequest = false
        currentRequest = request
        onChange?()
    }

    func mountContent(_ request: InspectorHostMountRequest) {
        guard currentRequest?.token == request.token else { return }
        // Content metadata can change without remounting an attached child.
        // Keep the first mount after every presentation, even for a reused view.
        if hasMountedCurrentRequest, hostedContentView === request.hostedView,
           request.hostedView.superview != nil { return }
        hasMountedCurrentRequest = true
        hostedContentView = request.hostedView
        onChange?()
    }


    func dismiss() {
        hasMountedCurrentRequest = false
        hostedContentView = nil
        currentRequest = nil
        onChange?()
    }

    func finalizeDismiss() {
        hasMountedCurrentRequest = false
        hostedContentView = nil
        currentRequest = nil
        onChange?()
    }
}

extension Notification.Name {
    /// The docked Inspector surface is mid slide. Hosted detail views use this
    /// to defer expensive body rebuilds until the surface has settled.
    static let inspectorHostMotionDidBegin = Notification.Name("InspectorHostMotionDidBegin")
    static let inspectorHostMotionDidEnd = Notification.Name("InspectorHostMotionDidEnd")
}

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
