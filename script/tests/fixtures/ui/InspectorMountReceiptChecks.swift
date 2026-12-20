import AppKit

// Observe the store boundary without replacing its real AppKit observer.
@MainActor func checkInspectorMountReceipts(_ store: InspectorHostStore, host: NSView,
    window: NSWindow, mounted: NSView, stale: NSView, checks: inout [String: Bool]) {
    guard let original = store.currentRequest else {
        checks["attached-detail-echo-keeps-the-current-native-host-without-reconfiguring"] = false
        return
    }
    let installChrome = store.onChange
    var hostConfigurations = 0
    store.onChange = { hostConfigurations += 1; installChrome?() }
    defer { store.onChange = installChrome }
    let container = mounted.superview
    let frame = mounted.frame
    let responder = window.firstResponder
    for _ in 0..<10 { store.mountContent(.init(token: original.token, hostedView: mounted)) }
    checks["attached-detail-echo-keeps-the-current-native-host-without-reconfiguring"] =
        hostConfigurations == 0 && container != nil && mounted.superview === container
        && mounted.frame == frame && window.firstResponder === responder
    let staleToken = InspectorCardToken(module: .pixabay, cardID: original.token.cardID)
    store.mountContent(.init(token: staleToken, hostedView: stale))
    checks["duplicate-fast-path-still-rejects-a-stale-module-token"] =
        hostConfigurations == 0 && store.hostedContentView === mounted && stale.superview == nil
    store.present(.init(token: original.token, title: "Updated details", preferredWidth: 380, chromeStyle: .infoPanel))
    store.mountContent(.init(token: original.token, hostedView: mounted))
    checks["same-detail-remount-after-explicit-present-keeps-the-new-header-receipt"] =
        hostConfigurations == 2 && store.currentRequest?.title == "Updated details"
        && mounted.superview === container && store.currentRequest?.preferredWidth == 380
    store.present(original)
    store.mountContent(.init(token: original.token, hostedView: mounted))
    host.layoutSubtreeIfNeeded()
}
