import AppKit

@MainActor extension WallpaperLibraryGridController {
    /// Update immediately; the shared controller keeps outgoing cards alive as
    /// snapshots while incoming cards scale/fade in. Waiting 160 ms before
    /// `update` made large sidebar switches feel delayed.
    @discardableResult
    func transitionPage(_ update: @escaping () -> Void) -> Bool {
        leavePageTransition()
        isPageTransitioning = true
        let attempt = pageTransitionGeneration
        loadViewIfNeeded()
        guard pageTransitionGeneration == attempt else { return false }
        let oldHeaderSnapshot = makeHeaderSnapshot(generation: attempt)
        var keepHeaderSnapshot = false
        defer { if !keepHeaderSnapshot { oldHeaderSnapshot?.removeFromSuperview() } }
        guard pageTransitionGeneration == attempt else { return false }
        let ticket = cardTransitionController.begin(.routeChange, collection: collection,
            overlayHost: view, policy: .init(animated: true))
        guard pageTransitionGeneration == attempt else { return false }
        cardTransitionController.prepareVisible(in: collection, for: ticket)
        guard pageTransitionGeneration == attempt else { return false }
        animateHeaderSnapshotOut(oldHeaderSnapshot)
        guard pageTransitionGeneration == attempt else { return false }
        let startingUpdate = appliedUpdateGeneration
        let deadline = DispatchWorkItem { [weak self] in
            self?.finishPageTransition(ticket, startingUpdate: startingUpdate, timedOut: true)
        }
        var revealQueued = false
        // The projection and any AppKit batch both have to apply. Reveal on
        // the next main queue turn, never within layout or batch completion.
        pageTransitionUpdate = (ticket, { [weak self] in
            guard let self, !revealQueued, self.isPageReady(after: startingUpdate) else { return }
            revealQueued = true
            DispatchQueue.main.async { [weak self] in
                revealQueued = false
                self?.finishPageTransition(ticket, startingUpdate: startingUpdate)
            }
        }, deadline)
        update()
        guard pageTransitionUpdate?.ticket == ticket else { return false }
        view.layoutSubtreeIfNeeded()
        guard pageTransitionUpdate?.ticket == ticket else { return false }
        pageTransitionUpdate?.schedule()
        // A route without a projection/batch receipt must still unblock the grid.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: deadline)
        keepHeaderSnapshot = true
        return pageTransitionGeneration == attempt
    }

    /// The host may replace the shared card ticket independently. Retire
    /// only the local page receipt; the caller owns any finished callback.
    func leavePageTransition() {
        pageTransitionGeneration &+= 1
        pageTransitionUpdate?.deadline.cancel()
        pageTransitionUpdate = nil
        isPageTransitioning = false
    }

    private func makeHeaderSnapshot(generation: UInt64) -> NSView? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let header = headerContent?.view, header.window != nil,
              let representation = header.bitmapImageRepForCachingDisplay(in: header.bounds) else { return nil }
        header.cacheDisplay(in: header.bounds, to: representation)
        guard pageTransitionGeneration == generation else { return nil }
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
        guard pageTransitionGeneration == generation else { return nil }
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

    private func animateHeaderIn(generation: UInt64) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let header = headerContent?.view, header.superview != nil else { return }
        header.wantsLayer = true
        let transform = visualCenterScale(of: header, scale: 0.92)
        guard pageTransitionGeneration == generation else { return }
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
    private func isPageReady(after startingUpdate: UInt64) -> Bool {
        appliedUpdateGeneration != startingUpdate && !isAnimatingChanges
    }

    private func finishPageTransition(_ ticket: GridCardTransitionController.Ticket,
                                      startingUpdate: UInt64, timedOut: Bool = false) {
        guard let update = pageTransitionUpdate, update.ticket == ticket else { return }
        let ready = isPageReady(after: startingUpdate)
        guard ready || timedOut else { return }
        if ready {
            cardTransitionController.commit(ticket, visibleItems: collection.visibleItems())
            // Visibility and layer calls can synchronously mount a new route.
            guard pageTransitionUpdate?.ticket == ticket else { return }
            animateHeaderIn(generation: pageTransitionGeneration)
        } else { cardTransitionController.cancel(ticket) }
        guard pageTransitionUpdate?.ticket == ticket else { return }
        leavePageTransition()
        onPageTransitionFinished?()
    }
}

private final class PageHeaderSnapshotView: NSImageView {
    /// Visible content span of the header this bitmap was taken from, in the
    /// snapshot's own coordinates. The bitmap is full-width; scaling around its
    /// bounds center would slide the title toward the empty right side.
    var contentRect: NSRect = .zero
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
