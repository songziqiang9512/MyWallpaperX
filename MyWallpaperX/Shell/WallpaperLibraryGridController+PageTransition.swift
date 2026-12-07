import AppKit

@MainActor extension WallpaperLibraryGridController {
    /// Page changes animate the playlist header and every visible card around
    /// its own center. Incoming content still animates when the outgoing grid
    /// is empty; a fade-in is not conditional on a fade-out existing.
    func transitionPage(_ update: @escaping () -> Void) {
        loadViewIfNeeded()
        pageTransitionGeneration &+= 1
        let generation = pageTransitionGeneration
        resetPageTransitionCards()
        isPageTransitioning = true
        let outgoing = collection.visibleItems().map(\.view)
            + [headerContent?.view].compactMap { view in
                guard let view, view.superview != nil else { return nil }
                return view
            }
        if outgoing.isEmpty || !viewportIsVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !viewportIsVisible {
                isPageTransitioning = false
                update()
                return
            }
            updateAndAnimateIncoming(update, generation: generation)
            return
        }
        for view in outgoing {
            view.wantsLayer = true
            view.layer?.removeAllAnimations()
            view.layer?.opacity = 1
            view.layer?.transform = CATransform3DIdentity
            let shrunk = pageTransitionScale(for: view, scale: 0.92)
            addCardAnimation(view.layer, key: "opacity", from: 1, to: 0, duration: 0.16)
            addCardAnimation(view.layer, key: "transform",
                             from: NSValue(caTransform3D: CATransform3DIdentity),
                             to: NSValue(caTransform3D: shrunk),
                             duration: 0.16)
            view.layer?.opacity = 0
            view.layer?.transform = shrunk
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, generation == self.pageTransitionGeneration else { return }
            self.updateAndAnimateIncoming(update, generation: generation)
        }
    }

    private func updateAndAnimateIncoming(_ update: @escaping () -> Void, generation: UInt64) {
        preparesCardsForPageTransition = true
        update()
        view.layoutSubtreeIfNeeded()
        collection.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.pageTransitionGeneration else {
                self?.preparesCardsForPageTransition = false
                self?.isPageTransitioning = false
                self?.resetPageTransitionCards()
                return
            }
            self.preparesCardsForPageTransition = false
            var incoming = self.collection.visibleItems().map(\.view)
            incoming += self.pageTransitionPreparedCells.map(\.view)
            self.pageTransitionPreparedCells.removeAll()
            if let header = self.headerContent?.view, header.superview != nil {
                incoming.append(header)
            }
            var seen = Set<ObjectIdentifier>()
            for view in incoming where seen.insert(ObjectIdentifier(view)).inserted {
                view.wantsLayer = true
                view.layer?.removeAllAnimations()
                view.layer?.opacity = 0
                view.layer?.transform = self.pageTransitionScale(for: view, scale: 0.92)
                self.addCardAnimation(view.layer, key: "opacity", from: 0, to: 1, duration: 0.2)
                self.addCardAnimation(view.layer, key: "transform",
                                      from: NSValue(caTransform3D: self.pageTransitionScale(for: view, scale: 0.92)),
                                      to: NSValue(caTransform3D: CATransform3DIdentity),
                                      duration: 0.2)
                view.layer?.opacity = 1
                view.layer?.transform = CATransform3DIdentity
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, generation == self.pageTransitionGeneration else { return }
                self.isPageTransitioning = false
                self.onPageTransitionFinished?()
            }
        }
    }

    private func resetPageTransitionCards() {
        let views = Set((collection.visibleItems() + pageTransitionPreparedCells).map(\.view))
        for view in views {
            view.layer?.removeAllAnimations()
            view.layer?.opacity = 1
            view.layer?.transform = CATransform3DIdentity
        }
        pageTransitionPreparedCells.removeAll()
        if let header = headerContent?.view {
            header.layer?.removeAllAnimations()
            header.layer?.opacity = 1
            header.layer?.transform = CATransform3DIdentity
        }
    }

    private func pageTransitionScale(for view: NSView, scale: CGFloat) -> CATransform3D {
        let rect = view === headerContent?.view ? pageTransitionVisualRect(of: view) : view.bounds
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -center.x, -center.y, 0)
    }

    private func pageTransitionVisualRect(of view: NSView) -> NSRect {
        var rect: NSRect?
        func collect(_ current: NSView) {
            guard !current.isHidden else { return }
            if current is NSImageView || current is NSButton || current is NSTextField {
                let candidate = current.convert(current.bounds, to: view)
                if !candidate.isEmpty {
                    rect = rect.map { $0.union(candidate) } ?? candidate
                }
            }
            current.subviews.forEach(collect)
        }
        collect(view)
        return rect ?? view.bounds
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
