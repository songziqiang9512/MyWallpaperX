import AppKit

@MainActor extension WallpaperLibraryGridController {
    /// Update immediately; the shared controller keeps outgoing cards alive as
    /// snapshots while incoming cards scale/fade in. Waiting 160 ms before
    /// `update` made large sidebar switches feel delayed.
    func transitionPage(_ update: @escaping () -> Void) {
        loadViewIfNeeded()
        pageTransitionGeneration &+= 1
        let generation = pageTransitionGeneration
        isPageTransitioning = true
        let oldHeaderSnapshot = makeHeaderSnapshot()
        let ticket = cardTransitionController.begin(.routeChange, collection: collection,
            overlayHost: view, policy: .init(animated: true))
        cardTransitionController.prepareVisible(in: collection, for: ticket)
        animateHeaderSnapshotOut(oldHeaderSnapshot)
        let startingUpdate = appliedUpdateGeneration
        update()
        view.layoutSubtreeIfNeeded()
        collection.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.finishPageTransition(ticket, generation: generation, startingUpdate: startingUpdate, attempt: 0)
        }
    }

    private func makeHeaderSnapshot() -> NSView? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let header = headerContent?.view, header.window != nil,
              let representation = header.bitmapImageRepForCachingDisplay(in: header.bounds) else { return nil }
        header.cacheDisplay(in: header.bounds, to: representation)
        let image = NSImage(size: header.bounds.size)
        image.addRepresentation(representation)
        let frame = header.convert(header.bounds, to: view)
        let snapshot = PageHeaderSnapshotView(image: image)
        snapshot.frame = frame
        snapshot.wantsLayer = true
        snapshot.layer?.opacity = 1
        snapshot.setAccessibilityElement(false)
        view.addSubview(snapshot)
        return snapshot
    }

    private func animateHeaderSnapshotOut(_ snapshot: NSView?) {
        guard let snapshot else { return }
        let transform = visualCenterScale(of: snapshot, scale: 0.92)
        addHeaderAnimation(snapshot.layer, key: "opacity", from: 1, to: 0)
        addHeaderAnimation(snapshot.layer, key: "transform",
            from: NSValue(caTransform3D: CATransform3DIdentity), to: NSValue(caTransform3D: transform))
        snapshot.layer?.opacity = 0
        snapshot.layer?.transform = transform
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak snapshot] in
            snapshot?.removeFromSuperview()
        }
    }

    private func animateHeaderIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let header = headerContent?.view, header.superview != nil else { return }
        header.wantsLayer = true
        let transform = visualCenterScale(of: header, scale: 0.92)
        header.layer?.opacity = 0
        header.layer?.transform = transform
        addHeaderAnimation(header.layer, key: "opacity", from: 0, to: 1)
        addHeaderAnimation(header.layer, key: "transform",
            from: NSValue(caTransform3D: transform), to: NSValue(caTransform3D: CATransform3DIdentity))
        header.layer?.opacity = 1
        header.layer?.transform = CATransform3DIdentity
    }

    private func visualCenterScale(of target: NSView, scale: CGFloat) -> CATransform3D {
        var rect: NSRect?
        func collect(_ current: NSView) {
            guard !current.isHidden else { return }
            if current is NSImageView || current is NSButton || current is NSTextField {
                let candidate = current.convert(current.bounds, to: target)
                if !candidate.isEmpty { rect = rect.map { $0.union(candidate) } ?? candidate }
            }
            current.subviews.forEach(collect)
        }
        collect(target)
        let bounds = rect ?? target.bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -center.x, -center.y, 0)
    }

    private func addHeaderAnimation(_ layer: CALayer?, key: String, from: Any, to: Any) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from; animation.toValue = to; animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "header-transition-\(key)")
    }

    private func finishPageTransition(_ ticket: GridCardTransitionController.Ticket,
                                      generation: UInt64, startingUpdate: UInt64, attempt: Int) {
        guard generation == pageTransitionGeneration else { return }
        if appliedUpdateGeneration != startingUpdate, !isAnimatingChanges {
            cardTransitionController.commit(ticket, collection: collection)
            animateHeaderIn()
            isPageTransitioning = false
            onPageTransitionFinished?()
        } else if attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.finishPageTransition(ticket, generation: generation, startingUpdate: startingUpdate, attempt: attempt + 1)
            }
        } else {
            cardTransitionController.cancel(ticket)
            isPageTransitioning = false
            onPageTransitionFinished?()
        }
    }
}

private final class PageHeaderSnapshotView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
