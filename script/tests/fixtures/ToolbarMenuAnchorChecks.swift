import AppKit

// Observe the real shared popup boundary; AppKit still tracks the menu.
@MainActor enum ToolbarMenuAnchorProbe {
    static var last: (point: NSPoint, view: NSView?)?
    static func record(_ point: NSPoint, in view: NSView?) { last = (point, view) }
    static func isBelow(_ view: NSView) -> Bool {
        last?.view === view && last?.point == NSPoint(x: view.bounds.minX,
            y: view.isFlipped ? view.bounds.maxY : view.bounds.minY)
    }
}

@MainActor func toolbarMenuAnchorChecks(buttons: [NSButton]) -> [String: Bool] {
    var checks: [String: Bool] = [:]
    for button in buttons {
        let name = button.accessibilityLabel() ?? "menu"
        ToolbarMenuAnchorProbe.last = nil
        let timer = Timer(timeInterval: 0.03, repeats: false) { _ in
            MainActor.assumeIsolated { button.menu?.cancelTracking() }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        button.performClick(nil)
        timer.invalidate()
        checks["toolbar-\(name)-popup-uses-button-bottom-instead-of-pointer"] = ToolbarMenuAnchorProbe.isBelow(button)
        checks["toolbar-\(name)-popup-keeps-first-real-command"] = button.menu?.items.isEmpty == false
            && button.menu?.items.first?.title != name
    }
    return checks
}

@MainActor func nativeToolbarMenuMatches(_ button: NSButton, expected: NSMenu, copiedMenu: Bool) -> Bool {
    let tracking = ToolbarMenuTrackingReceipt()
    guard let native = tracking.perform(button) else { return false }
    return native.autoenablesItems == expected.autoenablesItems && (native !== expected) == copiedMenu
        && ToolbarMenuAnchorProbe.isBelow(button)
        && native.items.map(\.title) == expected.items.map(\.title)
        && native.items.map(\.state) == expected.items.map(\.state)
        && native.items.map(\.isEnabled) == expected.items.map(\.isEnabled)
}

@MainActor private final class ToolbarMenuTrackingReceipt {
    private var tracked: NSMenu?
    private var ended = false
    private var cancellation: Timer?

    func perform(_ button: NSButton) -> NSMenu? {
        let began = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.tracked == nil, let native = note.object as? NSMenu else { return }
                self.tracked = native
                let timer = Timer(timeInterval: 0.03, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tracked?.cancelTracking() }
                }
                self.cancellation = timer
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        let finished = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let self, let native = note.object as? NSMenu, native === self.tracked { self.ended = true }
            }
        }
        defer {
            cancellation?.invalidate()
            NotificationCenter.default.removeObserver(began)
            NotificationCenter.default.removeObserver(finished)
        }
        button.performClick(nil)
        return ended ? tracked : nil
    }
}
