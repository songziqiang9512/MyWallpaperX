import AppKit

/// The docked Inspector surface: overlay, slide motion and outside-click routing.
/// Split from the split-view controller so each owns one job.
final class InspectorDetailContainerViewController: NSViewController {
    let backgroundView = AppKitListTintSurface()
    private let contentController: NSViewController
    private let onNoticeOcclusionChange: ((CGFloat) -> Void)?
    private let overlayController: NSViewController
    private let overlayView = InspectorOverlayPassthroughView()
    private let overlayAnimationHostView = NSView()
    private var didInstallOverlay = false
    private var motionClock: CADisplayLink?
    private var isMotionBroadcast = false
    private struct Motion {
        let from: CGFloat
        let target: CGFloat
        let started: CFTimeInterval
        let duration: CFTimeInterval
        let hidesOnFinish: Bool
        let completion: (() -> Void)?
    }
    private var motion: Motion?
    private var panelWidth: CGFloat = 0
    private var requestedPanelWidth: CGFloat = 0
    /// Before the window has laid out, the overlay bounds are zero. Give the
    /// hosted card a safe layout height instead of solving its constraints in
    /// a 0-height slot; the first real layout replaces it.
    private static let initialPanelLayoutHeight: CGFloat = 200
    private var reveal: CGFloat = 0
    private var visiblePanelWidth: CGFloat = 0
    private var reportedWidth: CGFloat = -1
    var onPanelGeometryChange: ((CGFloat, NSView?) -> Void)?

    var isOverlayPresented: Bool { !overlayView.isHidden && overlayView.isActive }

    private var panelHeader: NSView? {
        (overlayController as? TrailingPanelHeaderProviding)?.panelHeaderView
    }

    /// Final slot width for the panel surface. Kept constant during the slide
    /// so the hosted Auto Layout card never has to reflow or solve its
    /// constraints inside a narrow slot.
    private var panelSurfaceWidth: CGFloat {
        if panelWidth > 0 { return panelWidth }
        let preferred = requestedPanelWidth > 0
            ? requestedPanelWidth
            : TrailingPanelMetrics.inspectorPreferredWidth
        let available = max(overlayView.bounds.width, view.bounds.width)
        guard available > TrailingPanelMetrics.minimumPlaybackArea else { return preferred }
        return max(1, TrailingPanelMetrics.width(preferred: preferred, available: available))
    }

    var onDismissPanel: (() -> Void)?
    var permitsOutsideInteraction: ((NSPoint) -> Bool)?
    private var outsideClickMonitor: Any?

    init(contentController: NSViewController, overlayController: NSViewController,
         onNoticeOcclusionChange: ((CGFloat) -> Void)? = nil) {
        self.contentController = contentController
        self.onNoticeOcclusionChange = onNoticeOcclusionChange
        self.overlayController = overlayController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        motionClock?.invalidate()
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        endMotionBroadcast()
    }

    override func loadView() {
        let containerView = backgroundView
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.clear.cgColor
        view = containerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installContentIfNeeded()
        installOverlayIfNeeded()
        installOutsideClickMonitor()
        setOverlayVisible(false, panelWidth: 0, animated: false)
    }

    /// Hover, tracking areas and scrolling stay on the grid, so the overlay
    /// itself hit-tests through. Clicks on controls that must stay interactive
    /// behind the panel are forwarded; any other outside click dismisses it.
    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.overlayView.isActive, event.window === self.view.window else {
                return event
            }
            let windowPoint = event.locationInWindow
            let overlayFrame = self.overlayView.convert(self.overlayView.bounds, to: nil)
            guard overlayFrame.contains(windowPoint) else { return event }
            let panelFrame = self.overlayView.convert(self.overlayView.panelHitFrame, to: nil)
            if panelFrame.contains(windowPoint) { return event }
            if self.isVisibleCardActionButton(at: windowPoint) { return event }
            if self.permitsOutsideInteraction?(windowPoint) == true { return event }
            self.onDismissPanel?()
            return nil
        }
    }


    /// Only a real, visible, enabled card action button hit through the content
    /// wins over outside-close. Card bodies, title text and grid blanks keep the
    /// existing dismissal behavior; the hit test also excludes any view that
    /// sits above the card.
    private func isVisibleCardActionButton(at windowPoint: NSPoint) -> Bool {
        guard let contentView = view.window?.contentView else { return false }
        let point = contentView.convert(windowPoint, from: nil)
        guard let hit = contentView.hitTest(point), let button = hit as? NSButton else { return false }
        var candidate: NSView? = hit
        while let current = candidate {
            if let controls = current as? WallpaperCardControlsView {
                guard button === controls.detailButton || button === controls.playButton else { return false }
                return button.isEnabled && !button.isHiddenOrHasHiddenAncestor
                    && button.window === view.window
            }
            candidate = current.superview
        }
        return false
    }

    func installOverlayIfNeeded() {
        guard !didInstallOverlay else { return }
        didInstallOverlay = true

        addChild(overlayController)
        let inspectorView = overlayController.view
        inspectorView.translatesAutoresizingMaskIntoConstraints = false
        inspectorView.wantsLayer = true
        inspectorView.layer?.backgroundColor = NSColor.clear.cgColor

        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.wantsLayer = true
        overlayView.layer?.backgroundColor = NSColor.clear.cgColor

        // The panel is frame-driven like the playback queue: its content keeps
        // one final width and the whole surface slides. Animating constraints
        // here would re-lay out the detail body every frame.
        overlayAnimationHostView.translatesAutoresizingMaskIntoConstraints = true
        overlayAnimationHostView.wantsLayer = true
        overlayAnimationHostView.layer?.backgroundColor = NSColor.clear.cgColor
        overlayAnimationHostView.frame = .zero

        view.addSubview(overlayView)
        overlayView.addSubview(overlayAnimationHostView)
        overlayAnimationHostView.addSubview(inspectorView)

        NSLayoutConstraint.activate([
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inspectorView.leadingAnchor.constraint(equalTo: overlayAnimationHostView.leadingAnchor),
            inspectorView.trailingAnchor.constraint(equalTo: overlayAnimationHostView.trailingAnchor),
            inspectorView.topAnchor.constraint(equalTo: overlayAnimationHostView.topAnchor),
            inspectorView.bottomAnchor.constraint(equalTo: overlayAnimationHostView.bottomAnchor)
        ])
        overlayAnimationHostView.frame = NSRect(
            x: overlayView.bounds.maxX - panelSurfaceWidth,
            y: overlayView.bounds.minY,
            width: panelSurfaceWidth,
            height: max(overlayView.bounds.height, view.bounds.height,
                        Self.initialPanelLayoutHeight)
        )
        overlayAnimationHostView.layer?.setAffineTransform(.identity)
        overlayView.panelHitFrame = .zero
    }

    func containsPanelView(_ candidate: NSView) -> Bool {
        candidate === overlayAnimationHostView || candidate.isDescendant(of: overlayAnimationHostView)
    }

    func setOverlayVisible(
        _ isVisible: Bool,
        panelWidth: CGFloat,
        animated: Bool = true,
        completion: (() -> Void)? = nil
    ) {
        requestedPanelWidth = panelWidth
        if isVisible, overlayView.superview != nil {
            view.layoutSubtreeIfNeeded()
        }
        let targetWidth = TrailingPanelMetrics.width(preferred: panelWidth, available: overlayView.bounds.width)
        if isVisible {
            self.panelWidth = targetWidth
            overlayView.isHidden = false
            overlayController.view.isHidden = false
            overlayAnimationHostView.isHidden = false
            overlayView.isActive = true
        } else {
            overlayView.isActive = false
        }

        // A content update while the panel is already sliding in must not
        // restart the smoothstep at zero velocity. Keep the current opening
        // motion and only refresh its width.
        if isVisible, let motion, motion.target == 1 {
            self.panelWidth = targetWidth
            placePanel()
            report()
            completion?()
            return
        }
        // Replacing a slide must not silently drop its completion. A stale
        // close is filtered by the split's transition generation.
        let supersededCompletion = motion?.completion
        let target: CGFloat = isVisible ? 1 : 0
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let canAnimate = animated && view.window != nil && !reducedMotion && abs(target - reveal) > 0.001
        guard canAnimate else {
            motion = nil
            stopMotionClock()
            endMotionBroadcast()
            reveal = target
            placePanel()
            layoutPanelContent()
            report()
            if !isVisible {
                hideOverlay()
            }
            supersededCompletion?()
            completion?()
            return
        }

        let duration = max(0.06, TrailingPanelMetrics.motionDuration * Double(abs(target - reveal)))
        motion = Motion(from: reveal, target: target, started: CACurrentMediaTime(), duration: duration,
                        hidesOnFinish: !isVisible, completion: completion)
        supersededCompletion?()
        beginMotionBroadcast()
        startMotionClock()
        placePanel()
        layoutPanelContent()
        report()
    }

    /// Lay the hosted detail out at its final width before the surface enters
    /// the window. Otherwise the first visible frames show the width-0 build
    /// reflowing into place.
    private func layoutPanelContent() {
        guard max(overlayView.bounds.height, view.bounds.height) > 0 else { return }
        overlayAnimationHostView.layoutSubtreeIfNeeded()
        overlayController.view.layoutSubtreeIfNeeded()
    }

    private func beginMotionBroadcast() {
        guard !isMotionBroadcast else { return }
        isMotionBroadcast = true
        TrailingPanelMotion.begin()
        NotificationCenter.default.post(name: .inspectorHostMotionDidBegin, object: self)
    }

    private func endMotionBroadcast() {
        guard isMotionBroadcast else { return }
        isMotionBroadcast = false
        TrailingPanelMotion.end()
        NotificationCenter.default.post(name: .inspectorHostMotionDidEnd, object: self)
    }

    private func startMotionClock() {
        guard motionClock == nil else { return }
        let clock = overlayAnimationHostView.displayLink(target: self, selector: #selector(advanceMotion(_:)))
        motionClock = clock
        clock.add(to: .main, forMode: .common)
    }

    @objc private func advanceMotion(_ clock: CADisplayLink) {
        guard let motion else { return }
        let elapsed = (clock.timestamp - motion.started) / motion.duration
        guard elapsed < 1 else {
            finishMotion(motion)
            return
        }
        reveal = motion.from + (motion.target - motion.from) * TrailingPanelMetrics.motionEase(CGFloat(elapsed))
        placePanel()
        report()
    }

    private func finishMotion(_ finished: Motion) {
        guard motion != nil else { return }
        motion = nil
        stopMotionClock()
        reveal = finished.target
        placePanel()
        report()
        if finished.hidesOnFinish {
            hideOverlay()
        }
        endMotionBroadcast()
        finished.completion?()
    }

    private func stopMotionClock() {
        motionClock?.invalidate()
        motionClock = nil
    }

    private func placePanel() {
        let width = panelSurfaceWidth
        let visible = max(0, min(width, width * reveal))
        visiblePanelWidth = visible
        let height = max(overlayView.bounds.height, view.bounds.height,
                         Self.initialPanelLayoutHeight)
        // Match the playback queue: keep the hosted content at its final width
        // and slide the fixed-width surface in from the right. The frame
        // extends past the window while partially revealed; only the visible
        // left slice is drawn, hit-tested and reported.
        let frame = NSRect(x: overlayView.bounds.maxX - visible,
                           y: overlayView.bounds.minY,
                           width: width,
                           height: height)
        if overlayAnimationHostView.frame != frame {
            overlayAnimationHostView.frame = frame
        }
        overlayAnimationHostView.layer?.setAffineTransform(.identity)
        overlayView.panelHitFrame = NSRect(x: frame.minX, y: frame.minY,
                                           width: visible, height: frame.height)
    }

    private func hideOverlay() {
        overlayView.isActive = false
        overlayView.isHidden = true
        overlayController.view.isHidden = true
        overlayAnimationHostView.isHidden = true
        overlayAnimationHostView.frame = NSRect(
            x: overlayView.bounds.maxX - panelSurfaceWidth,
            y: overlayView.bounds.minY,
            width: panelSurfaceWidth,
            height: max(overlayView.bounds.height, view.bounds.height,
                        Self.initialPanelLayoutHeight)
        )
        overlayAnimationHostView.layer?.setAffineTransform(.identity)
        overlayView.panelHitFrame = .zero
        visiblePanelWidth = 0
        contentController.view.refreshLibraryGridHover()
        report()
    }

    private func report() {
        let visible = max(0, min(panelWidth, visiblePanelWidth))
        guard abs(visible - reportedWidth) > 0.5 else { return }
        reportedWidth = visible
        onNoticeOcclusionChange?(visible)
        onPanelGeometryChange?(visible, visible > 0 ? panelHeader : nil)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard reveal > 0 else {
            let frame = NSRect(x: overlayView.bounds.maxX - panelSurfaceWidth,
                               y: overlayView.bounds.minY,
                               width: panelSurfaceWidth,
                               height: max(overlayView.bounds.height, view.bounds.height,
                                           Self.initialPanelLayoutHeight))
            if overlayAnimationHostView.frame != frame {
                overlayAnimationHostView.frame = frame
            }
            overlayAnimationHostView.layer?.setAffineTransform(.identity)
            overlayView.panelHitFrame = .zero
            visiblePanelWidth = 0
            report()
            return
        }
        guard requestedPanelWidth > 0 else { return }
        let target = TrailingPanelMetrics.width(preferred: requestedPanelWidth, available: overlayView.bounds.width)
        let height = overlayView.bounds.height
        let expectedX = overlayView.bounds.maxX - visiblePanelWidth
        let widthChanged = abs(panelWidth - target) > 0.5
        let heightChanged = abs(overlayAnimationHostView.frame.height - height) > 0.5
        guard widthChanged || heightChanged
            || abs(overlayAnimationHostView.frame.minX - expectedX) > 0.5 else { return }
        panelWidth = target
        placePanel()
        if widthChanged || heightChanged { layoutPanelContent() }
        report()
    }

    private func installContentIfNeeded() {
        guard contentController.parent == nil else { return }
        addChild(contentController)
        let contentView = contentController.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentView)

        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: view.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }
}

final class InspectorOverlayPassthroughView: NSView {
    var isActive = false
    var panelHitFrame: NSRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActive, !isHiddenOrHasHiddenAncestor else { return nil }
        // Keep hover, tracking areas and scrolling on the grid. The container's
        // mouse monitor dismisses any other outside click, while forwarding the
        // controls that stay interactive behind the panel.
        guard panelHitFrame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
