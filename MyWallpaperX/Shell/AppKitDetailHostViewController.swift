import AppKit

/// A transparent, full-size child host. Providers keep their existing browser
/// and scroll behavior; local pages receive the shared grid controller.
final class AppKitDetailHostViewController: NSViewController {
    private(set) var hostedController: NSViewController?
    /// Deterministic fixtures can opt out; the product host keeps the page
    /// transition so switching sources never hard-cuts the grid.
    var animatesPageTransitions = true
    private var transitionGeneration = 0
    private var cardTransitionSnapshots: [NSView] = []
    private var preparedTransitionViews: [NSView] = []
    private var contentRevealTimer: Timer?
    private var contentRevealGeneration = 0

    override func loadView() { view = NSView() }

    func present(_ controller: NSViewController) {
        loadViewIfNeeded()
        guard hostedController !== controller else { return }
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
        contentRevealGeneration &+= 1
        for snapshot in cardTransitionSnapshots { snapshot.removeFromSuperview() }
        cardTransitionSnapshots = []
        resetPreparedTransitionViews()
        let outgoing = hostedController
        let shouldAnimate = animatesPageTransitions
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let cardSnapshots = shouldAnimate ? makeCardSnapshots(from: outgoing?.view) : []
        outgoing?.view.alphaValue = 1
        outgoing?.view.layer?.transform = CATransform3DIdentity
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        hostedController = controller
        addChild(controller)
        let child = controller.view
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        view.layoutSubtreeIfNeeded()
        if shouldAnimate { prepareIncomingCards(in: child) }
        if !cardSnapshots.isEmpty {
            for snapshot in cardSnapshots { view.addSubview(snapshot) }
            animateCardTransition(snapshots: cardSnapshots, incoming: child)
        } else if !preparedTransitionViews.isEmpty {
            animateIncomingCards(in: child)
        } else if shouldAnimate {
            monitorIncomingContent(in: child)
        }
    }

    private func collectionViews(in root: NSView) -> [NSCollectionView] {
        var result = root.subviews.flatMap(collectionViews)
        if let collection = root as? NSCollectionView { result.insert(collection, at: 0) }
        return result
    }

    private func makeCardSnapshots(from root: NSView?) -> [NSView] {
        guard let root, root.window != nil else { return [] }
        return collectionViews(in: root).flatMap { collection in
            collection.visibleItems().compactMap { item in
                let source = item.view
                let frame = source.convert(source.bounds, to: view)
                guard frame.width > 1, frame.height > 1,
                      let representation = source.bitmapImageRepForCachingDisplay(in: source.bounds)
                else { return nil }
                source.cacheDisplay(in: source.bounds, to: representation)
                let image = NSImage(size: source.bounds.size)
                image.addRepresentation(representation)
                let snapshot = PageTransitionSnapshotView(image: image)
                snapshot.frame = frame
                snapshot.wantsLayer = true
                snapshot.setAccessibilityElement(false)
                return snapshot
            }
        }
    }

    private func prepareIncomingCards(in root: NSView) {
        for item in collectionViews(in: root).flatMap({ $0.visibleItems() }) {
            let card = item.view
            card.wantsLayer = true
            card.layer?.removeAllAnimations()
            card.layer?.opacity = 0
            card.layer?.transform = centeredScale(for: card, scale: 0.92)
            if !preparedTransitionViews.contains(where: { $0 === card }) {
                preparedTransitionViews.append(card)
            }
        }
    }

    private func monitorIncomingContent(in root: NSView) {
        guard animatesPageTransitions else { return }
        contentRevealGeneration &+= 1
        let generation = contentRevealGeneration
        let deadline = Date().addingTimeInterval(4)
        func poll() {
            guard generation == contentRevealGeneration, animatesPageTransitions,
                  root.window != nil else { return }
            view.layoutSubtreeIfNeeded()
            if !collectionViews(in: root).flatMap({ $0.visibleItems() }).isEmpty {
                prepareIncomingCards(in: root)
                animateIncomingCards(in: root)
                return
            }
            guard Date() < deadline else { return }
            contentRevealTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { _ in
                poll()
            }
        }
        poll()
    }

    private func animateIncomingCards(in root: NSView) {
        let views = preparedTransitionViews
        preparedTransitionViews.removeAll()
        for card in views {
            let layer = card.layer
            let shrunk = centeredScale(for: card, scale: 0.92)
            layer?.opacity = 1
            layer?.transform = CATransform3DIdentity
            addCardAnimation(layer, key: "opacity", from: 0, to: 1, duration: 0.2)
            addCardAnimation(layer, key: "transform",
                             from: NSValue(caTransform3D: shrunk),
                             to: NSValue(caTransform3D: CATransform3DIdentity),
                             duration: 0.2)
        }
    }

    private func resetPreparedTransitionViews() {
        for card in preparedTransitionViews {
            card.layer?.removeAllAnimations()
            card.layer?.opacity = 1
            card.layer?.transform = CATransform3DIdentity
        }
        preparedTransitionViews.removeAll()
    }

    private func animateCardTransition(snapshots: [NSView], incoming: NSView) {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        for snapshot in cardTransitionSnapshots { snapshot.removeFromSuperview() }
        cardTransitionSnapshots = snapshots
        for snapshot in snapshots {
            let shrunk = centeredScale(for: snapshot, scale: 0.92)
            snapshot.layer?.opacity = 1
            snapshot.layer?.transform = CATransform3DIdentity
            addCardAnimation(snapshot.layer, key: "opacity", from: 1, to: 0, duration: 0.16)
            addCardAnimation(snapshot.layer, key: "transform",
                             from: NSValue(caTransform3D: CATransform3DIdentity),
                             to: NSValue(caTransform3D: shrunk),
                             duration: 0.16)
            snapshot.layer?.opacity = 0
            snapshot.layer?.transform = shrunk
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self, weak incoming] in
            guard let self, generation == self.transitionGeneration else {
                self?.resetPreparedTransitionViews()
                return
            }
            for snapshot in self.cardTransitionSnapshots { snapshot.removeFromSuperview() }
            self.cardTransitionSnapshots = []
            guard let incoming else { return }
            if self.preparedTransitionViews.isEmpty {
                self.monitorIncomingContent(in: incoming)
            } else {
                self.animateIncomingCards(in: incoming)
            }
        }
    }

    private func centeredScale(for target: NSView, scale: CGFloat) -> CATransform3D {
        let center = CGPoint(x: target.bounds.midX, y: target.bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -center.x, -center.y, 0)
    }

    private func addCardAnimation(_ layer: CALayer?, key: String, from: Any, to: Any,
                                  duration: CFTimeInterval) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "page-\(key)")
    }

}

private final class PageTransitionSnapshotView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class WallpaperLibraryViewController: NSViewController {
    init(_ content: NSView) { super.init(nibName: nil, bundle: nil); view = content }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
