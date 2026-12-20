import AppKit
import QuartzCore

/// Shared card transition owner for every grid. A transition is a route-scoped
/// ticket: the caller begins it before replacing data, `willDisplay` prepares
/// new cells, and the data owner commits only the matching ticket.
@MainActor
final class GridCardTransitionController {
    enum Intent {
        case firstLoad
        case routeChange
    }

    struct Policy {
        var animated = true
        var snapshotOutgoing = true
        var scale: CGFloat = 0.92
        var durationOut: CFTimeInterval = 0.16
        var durationIn: CFTimeInterval = 0.2
        var timing: CAMediaTimingFunctionName = .easeInEaseOut

        static func online(animated: Bool) -> Self {
            .init(animated: animated, durationOut: 0.12, durationIn: 0.16, timing: .easeOut)
        }

        var resolved: Policy {
            var value = self
            value.animated = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            return value
        }
    }

    struct Ticket: Hashable {
        fileprivate let raw: UInt64
    }

    private let animationPrefix = "grid-transition-\(UUID().uuidString)"
    private var nextTicket: UInt64 = 0
    private var active: Ticket?
    private var policy = Policy()
    private var snapshot: NSView?
    private var prepared = NSHashTable<NSView>.weakObjects()
    private var cleanup: DispatchWorkItem?

    var isActive: Bool { active != nil }

    @discardableResult
    func begin(_ intent: Intent, collection: NSCollectionView?,
               overlayHost: NSView, policy: Policy? = nil) -> Ticket {
        nextTicket &+= 1
        let ticket = Ticket(raw: nextTicket)
        retireTransition()
        guard nextTicket == ticket.raw else { return ticket }
        active = ticket
        self.policy = (policy ?? Policy()).resolved
        guard self.policy.animated else { return ticket }
        if intent != .firstLoad, self.policy.snapshotOutgoing, let collection {
            captureSnapshot(from: collection, in: overlayHost, for: ticket)
        }
        return ticket
    }

    /// The outgoing view is detached by the host, so only its bitmap
    /// remains in front of the incoming child. No outgoing cells are hidden.
    func mountIncoming(_ child: NSView, in host: NSView) {
        if let snapshot, snapshot.superview === host {
            host.addSubview(child, positioned: .below, relativeTo: snapshot)
        } else {
            host.addSubview(child)
        }
    }

    func prepareVisible(in collection: NSCollectionView, for ticket: Ticket) {
        guard active == ticket, policy.animated else { return }
        for item in collection.visibleItems() {
            guard active == ticket else { return }
            prepare(item, for: ticket)
        }
    }

    func prepare(_ item: NSCollectionViewItem) {
        guard let ticket = active, policy.animated else { return }
        prepare(item, for: ticket)
    }

    private func prepare(_ item: NSCollectionViewItem, for ticket: Ticket) {
        let view = item.view
        guard active == ticket else { return }
        prepare(view)
    }

    func commit(_ ticket: Ticket, visibleItems: @autoclosure () -> [NSCollectionViewItem],
                displayedItems: [NSCollectionViewItem] = []) {
        guard active == ticket else { return }
        guard policy.animated else { active = nil; return }
        var candidates = visibleItems()
        guard active == ticket else { return }
        for item in displayedItems where !candidates.contains(where: { $0 === item }) {
            candidates.append(item)
        }
        let cards = candidates.map(\.view)
        guard active == ticket else { return }
        active = nil
        let visible = Set(cards)
        for card in cards {
            if !prepared.contains(card) { prepare(card) }
            addIncomingAnimation(to: card)
        }
        for card in prepared.allObjects where !visible.contains(card) {
            restore(card)
        }
        prepared.removeAllObjects()
    }

    func cancel(_ ticket: Ticket) {
        guard active == ticket else { return }
        cancelAll()
    }

    func clearSnapshots() {
        cleanup?.cancel()
        cleanup = nil
        let outgoing = snapshot
        snapshot = nil
        outgoing?.removeFromSuperview()
    }

    func cancelAll() {
        nextTicket &+= 1
        retireTransition()
    }

    private func retireTransition() {
        active = nil
        let ticket = nextTicket
        clearSnapshots()
        guard ticket == nextTicket else { return }
        restorePrepared()
    }

    private func captureSnapshot(from collection: NSCollectionView, in host: NSView, for ticket: Ticket) {
        guard collection.window != nil else { return }
        let visible = collection.visibleRect
        let frame = collection.convert(visible, to: host)
        guard frame.width > 1, frame.height > 1,
              let representation = collection.bitmapImageRepForCachingDisplay(in: visible)
        else { return }
        collection.cacheDisplay(in: visible, to: representation)
        guard active == ticket else { return }
        let image = NSImage(size: visible.size)
        image.addRepresentation(representation)
        let snapshot = GridTransitionSnapshotView(image: image)
        snapshot.frame = frame
        snapshot.wantsLayer = true
        snapshot.setAccessibilityElement(false)
        host.addSubview(snapshot)
        guard active == ticket else { snapshot.removeFromSuperview(); return }
        let shrunk = centeredScale(for: NSRect(origin: .zero, size: visible.size), scale: policy.scale)
        addAnimation(snapshot.layer, key: "\(animationPrefix)-out-opacity",
                     from: 1, to: 0, duration: policy.durationOut)
        addAnimation(snapshot.layer, key: "\(animationPrefix)-out-transform",
                     from: NSValue(caTransform3D: CATransform3DIdentity),
                     to: NSValue(caTransform3D: shrunk), duration: policy.durationOut)
        snapshot.layer?.opacity = 0
        snapshot.layer?.transform = shrunk
        self.snapshot = snapshot
        let work = DispatchWorkItem { [weak self, weak snapshot] in
            guard let self, let snapshot, self.snapshot === snapshot else { return }
            self.clearSnapshots()
        }
        cleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + policy.durationOut, execute: work)
    }

    private func prepare(_ card: NSView) {
        card.wantsLayer = true
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-opacity")
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-transform")
        card.layer?.opacity = 0
        card.layer?.transform = centeredScale(for: card.bounds, scale: policy.scale)
        prepared.add(card)
    }

    private func addIncomingAnimation(to card: NSView) {
        card.wantsLayer = true
        let shrunk = centeredScale(for: card.bounds, scale: policy.scale)
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-opacity")
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-transform")
        addAnimation(card.layer, key: "\(animationPrefix)-in-opacity",
                     from: 0, to: 1, duration: policy.durationIn)
        addAnimation(card.layer, key: "\(animationPrefix)-in-transform",
                     from: NSValue(caTransform3D: shrunk),
                     to: NSValue(caTransform3D: CATransform3DIdentity), duration: policy.durationIn)
        card.layer?.opacity = 1
        card.layer?.transform = CATransform3DIdentity
    }

    private func restore(_ card: NSView) {
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-opacity")
        card.layer?.removeAnimation(forKey: "\(animationPrefix)-in-transform")
        card.layer?.opacity = 1
        card.layer?.transform = CATransform3DIdentity
    }

    private func restorePrepared() {
        for card in prepared.allObjects { restore(card) }
        prepared.removeAllObjects()
    }

    private func centeredScale(for bounds: NSRect, scale: CGFloat) -> CATransform3D {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -center.x, -center.y, 0)
    }

    private func addAnimation(_ layer: CALayer?, key: String, from: Any, to: Any,
                              duration: CFTimeInterval) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: keyPath(for: key))
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: policy.timing)
        layer.add(animation, forKey: key)
    }

    private func keyPath(for key: String) -> String {
        key.contains("opacity") ? "opacity" : "transform"
    }
}

private final class GridTransitionSnapshotView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
