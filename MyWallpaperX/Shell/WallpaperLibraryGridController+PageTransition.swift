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
        if let content = visualContentRect(of: header) {
            let contentInView = header.convert(content, to: view)
            snapshot.contentRect = contentInView.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        snapshot.wantsLayer = true
        snapshot.layer?.opacity = 1
        snapshot.setAccessibilityElement(false)
        view.addSubview(snapshot)
        return snapshot
    }

    private func animateHeaderSnapshotOut(_ snapshot: NSView?) {
        guard let snapshot else { return }
        let contentRect = (snapshot as? PageHeaderSnapshotView)?.contentRect
        let anchor = (contentRect?.isEmpty == false) ? contentRect! : snapshot.bounds
        let transform = centerScale(around: anchor, scale: 0.92)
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

    /// Cover and action buttons define the playlist header's visible span.
    /// A text field can stretch to the full row, so including it would pull
    /// the center into the empty right side of the header.
    private func visualContentRect(of target: NSView) -> NSRect? {
        var rect: NSRect?
        func collect(_ current: NSView) {
            guard !current.isHidden else { return }
            if current is NSImageView || current is NSButton {
                let candidate = current.convert(current.bounds, to: target)
                if !candidate.isEmpty { rect = rect.map { $0.union(candidate) } ?? candidate }
            }
            current.subviews.forEach(collect)
        }
        collect(target)
        return rect
    }

    private func visualCenterScale(of target: NSView, scale: CGFloat) -> CATransform3D {
        let bounds = visualContentRect(of: target) ?? target.bounds
        return centerScale(around: bounds, scale: scale)
    }

    private func centerScale(around rect: NSRect, scale: CGFloat) -> CATransform3D {
        let center = CGPoint(x: rect.midX, y: rect.midY)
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
    /// Visible content span of the header this bitmap was taken from, in the
    /// snapshot's own coordinates. The bitmap is full-width; scaling around its
    /// bounds center would slide the title toward the empty right side.
    var contentRect: NSRect = .zero
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
