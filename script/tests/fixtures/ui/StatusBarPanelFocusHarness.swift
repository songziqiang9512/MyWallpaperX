import AppKit

final class SystemMonitor {
    static let shared = SystemMonitor()
    var stats = 0

    func refreshRuntimeStats(includeNetwork: Bool = false) { stats += 1 }
    func endNetworkSampling() {}
    func refreshApplicationStats(processIdentifiers: [Int32]) {}
}

final class FocusPanelView: NSView {
    final class Playback { var stopTarget: Int? }
    let playback = Playback()
    private(set) var metricSamples: [Int] = []

    override var acceptsFirstResponder: Bool { true }
    func applyMetrics(_ stats: Int) { metricSamples.append(stats) }
}

final class FocusPanelController: NSViewController {
    let panel = FocusPanelView()
    private(set) var releases = 0

    override func loadView() { view = panel }
    func releasePreview() { releases += 1 }
}

final class FocusStatusItem {
    let button = NSButton(title: "panel", target: nil, action: nil)
}

final class FocusStatusBarController: NSObject, NSPopoverDelegate {
    var statusItem: FocusStatusItem? = FocusStatusItem()
    let panelController = FocusPanelController()
    var observing = false
    var panelSamplingActive = false
    var cancellables: [Int] = []
    var presentation: Int? = nil
    private(set) var statsBeforeShowing: [Int] = []
    private(set) var applicationSamples = 0

    lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = panelController
        popover.delegate = self
        return popover
    }()

    func startObserving() { observing = true }
    func refreshApplicationStats() { applicationSamples += 1 }
    func refreshPanel() { panelController.panel.applyMetrics(SystemMonitor.shared.stats) }

    func popoverWillShow(_ notification: Notification) {
        statsBeforeShowing.append(SystemMonitor.shared.stats)
    }

    // PRODUCTION_TOGGLE
    // PRODUCTION_DID_SHOW
    // PRODUCTION_DID_CLOSE
}

@main
struct StatusBarPanelFocusChecks {
    @MainActor
    static func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !condition() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    @MainActor
    static func main() {
        initializeNativeAppHarness()
        var checks: [String: Bool] = [:]

        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                            styleMask: [.titled], backing: .buffered, defer: false)
        let controller = FocusStatusBarController()
        host.contentView?.addSubview(controller.statusItem!.button)
        host.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        controller.togglePanel()
        let panel = controller.panelController.panel
        let first = waitUntil {
            panel.metricSamples.count >= 2 && panel.window?.firstResponder === panel
        }
        checks["panelShown"] = controller.popover.isShown
        checks["appActivatedForFocus"] = NSApp.isActive
        checks["panelOwnsFocus"] = first && panel.window?.firstResponder === panel
        checks["nativeShowStartsWithExistingMetricsOnly"] = controller.statsBeforeShowing == [0]
            && panel.metricSamples == [0, 1] && controller.applicationSamples == 1

        controller.togglePanel()
        let closed = waitUntil { !controller.observing && controller.panelController.releases == 1 }
        checks["nativeCloseEndsVisibleSampling"] = closed && !controller.panelSamplingActive && !controller.popover.isShown

        controller.popover.animates = false
        controller.togglePanel()
        let reopened = waitUntil { panel.metricSamples.count >= 4 && panel.window?.firstResponder === panel }
        checks["unanimatedReopenStillAppliesCachedThenCurrentMetrics"] = reopened
            && controller.statsBeforeShowing == [0, 1] && panel.metricSamples == [0, 1, 1, 2]
            && controller.applicationSamples == 2

        let data = try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
