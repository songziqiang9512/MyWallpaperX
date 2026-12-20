private final class PullCountDocument: NSView {
    override var isFlipped: Bool { true }
}

/// Only the controlled geometry mode selects this before the original product
/// observers attach. Native input and every older mode use AppKit's normal clip.
enum GridScrollClipProbe { static var usesControlledGeometry = false }
final class GridScrollGeometryClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect { proposedBounds }
}

private final class PullCountToolbar: NSObject, NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("count")] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("count")] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = NSButton(title: "Native toolbar", target: nil, action: nil)
        return item
    }
}

private final class PullCountFixture {
    let window = PointerWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 320),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    let scroll = WallpaperGridScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
    let document: PullCountDocument
    let toolbarDelegate = PullCountToolbar()
    var permitsInput = true

    init(height: CGFloat, scrollHost: GridWheelObservationHost? = nil) throws {
        document = PullCountDocument(frame: NSRect(x: 0, y: 0, width: 400, height: height))
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "pull-count-native")
        toolbar.delegate = toolbarDelegate
        window.toolbar = toolbar
        if let scrollHost {
            scrollHost.addSubview(scroll)
            scroll.autoresizingMask = [.width, .height]
        }
        window.contentView = scrollHost ?? scroll
        window.setContentSize(NSSize(width: 420, height: 320))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = document
        scroll.permitsPullCountInput = { [weak self] in self?.permitsInput == true }
        scroll.pullCountText = "共 42 张壁纸"
        window.orderFrontRegardless(); window.makeKey(); NSApp.activate()
        pump(0.1)
        scroll.layoutSubtreeIfNeeded()
        guard window.screen != nil, label != nil else { throw FixtureFailure.unavailable("native pull-count surface") }
    }

    var label: NSTextField? { scroll.subviews.compactMap { $0 as? NSTextField }.first }
    func cleanup() { scroll.removeFromSuperview(); window.orderOut(nil); window.close() }
}

private final class GridWheelObservationHost: NSView, WallpaperGridScrollHost {
    var onDirectGridScroll: ((WallpaperGridScrollView, CGFloat, TimeInterval) -> Void)?
}

extension Checks {
    mutating func playbackBarWheel() throws {
        let host = GridWheelObservationHost(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let fixture = try PullCountFixture(height: 1400, scrollHost: host)
        defer { fixture.cleanup() }
        let scroll = fixture.scroll
        var distances: [CGFloat] = []
        var native: [String] = []
        let token = NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification,
            object: scroll, queue: nil) { _ in
                MainActor.assumeIsolated { native.append("live:\(scroll.contentView.bounds.minY)") }
            }
        defer { NotificationCenter.default.removeObserver(token) }
        host.onDirectGridScroll = { source, distance, _ in
            if source === scroll { distances.append(distance) }
        }
        scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        expect("programmatic-origin-does-not-report-wheel", distances.isEmpty)
        func packet(_ y: Int32, x: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0, continuous: Bool = true) throws {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line,
                wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0) else { throw FixtureFailure.unavailable("playback bar wheel") }
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            guard let event = NSEvent(cgEvent: cg) else { throw FixtureFailure.unavailable("playback bar NSEvent") }
            native.append("begin:\(y)/\(phase)@\(scroll.contentView.bounds.minY)")
            scroll.scrollWheel(with: event)
            native.append("returned@\(scroll.contentView.bounds.minY)")
            pump(0.025)
            native.append("pumped@\(scroll.contentView.bounds.minY)")
        }
        let initial = scroll.contentView.bounds.minY
        try packet(-40, phase: 1)
        try packet(-40, phase: 2)
        try packet(0, phase: 4)
        let direct = distances
        expect("phased-down-moves-content-and-reports-positive-between-boundaries",
            direct.first == 0 && direct.last == 0 && direct.contains { $0 > 0 }
                && scroll.contentView.bounds.minY > initial, "packets=\(direct), AppKit=\(native)")
        try packet(-50, momentum: 1)
        try packet(-50, momentum: 2)
        try packet(0, momentum: 3)
        try packet(1, x: 60)
        expect("inertia-and-horizontal-do-not-notify", distances == direct)
        distances.removeAll()
        try packet(4, continuous: false)
        try packet(4, continuous: false)
        expect("ordinary-mouse-wheel-reports-upward", distances.contains { $0 < 0 }, "packets=\(distances)")
        scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: scroll.gridDocumentTopY))
        scroll.reflectScrolledClipView(scroll.contentView)
        distances.removeAll()
        try packet(40, phase: 1)
        try packet(40, phase: 2)
        try packet(0, phase: 4)
        expect("at-top-elastic-wheel-reports-boundaries-but-no-displacement", distances == [0, 0], "packets=\(distances)")

        var oldSettled = false
        let restored = NSPoint(x: 0, y: 160)
        scroll.scrollGrid(to: NSPoint(x: 0, y: 500), animated: true) { oldSettled = true }
        pump(0.05)
        scroll.scrollGrid(to: restored, animated: false) {}
        pump(0.3)
        expect("restoring-a-page-cancels-the-old-scroll-animation",
               !oldSettled && !scroll.isAnimatingScroll && scroll.contentView.bounds.origin == restored)

        scroll.scrollGrid(to: NSPoint(x: 0, y: 500), animated: true) { oldSettled = true }
        pump(0.05)
        try packet(-40, continuous: false)
        let wheelOrigin = scroll.contentView.bounds.origin
        pump(0.3)
        expect("direct-wheel-scrolling-is-not-overwritten-by-an-old-reveal",
               !oldSettled && !scroll.isAnimatingScroll && scroll.contentView.bounds.origin == wheelOrigin)
    }
}
