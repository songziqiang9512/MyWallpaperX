import AppKit

/// Layout and the existing Inspector host only. Page, selection and source
/// services are injected by App composition, never inferred from module flags.
final class AppKitMainSplitViewController: NSSplitViewController {
    private enum LayoutConstants {
        static let defaultSidebarWidth: CGFloat = 220
        static let splitAutosaveName = "MainSplitViewV2"
        static let splitAutosaveFramesKeyPrefix = "NSSplitView Subview Frames "
    }
    private let sidebarController: NSViewController
    private let sidebarTintHost: AppKitListTintSurface
    private let detailHostController: NSViewController
    private let onNoticeOcclusionChange: ((CGFloat) -> Void)?
    private let inspectorStore = InspectorHostStore()
    private lazy var inspectorController = InspectorHostViewController(store: inspectorStore)
    private lazy var detailContainerController = InspectorDetailContainerViewController(
        contentController: detailHostController, overlayController: inspectorController,
        onNoticeOcclusionChange: onNoticeOcclusionChange)
    private let listBackgroundTint = AppKitListBackgroundTint.shared
    private let sidebarMinWidth: CGFloat = 160
    private let sidebarMaxWidth: CGFloat = 320
    private var notificationObservers: [NSObjectProtocol] = []
    private weak var preservedFirstResponder: NSResponder?
    private var inspectorTransitionGeneration = 0
    var onRestoreContentFocus: (() -> Void)?
    /// The docked Inspector panel owns the trailing edge while visible. The
    /// composition forwards the visible width to the toolbar, the playback bar
    /// and the notice layer on every animation frame.
    var onInspectorPanelGeometryChange: ((CGFloat, NSView?) -> Void)? {
        get { detailContainerController.onPanelGeometryChange }
        set { detailContainerController.onPanelGeometryChange = newValue }
    }
    /// Clicks outside the panel stay interactive for these controls. Everything
    /// else outside the panel dismisses it; hover and scrolling never block.
    var permitsOutsideInteraction: ((NSPoint) -> Bool)? {
        get { detailContainerController.permitsOutsideInteraction }
        set { detailContainerController.permitsOutsideInteraction = newValue }
    }
    /// Called with the request's preferred width and a continuation that starts
    /// the Inspector slide after the queue has fully closed.
    var onInspectorWillOpen: ((CGFloat, @escaping () -> Void) -> Void)?
    /// Runs after the Inspector lease is released, so a trailing-panel handoff
    /// can release a held inset if the incoming Inspector never arrived.
    var onInspectorDidFinalizeClose: (() -> Void)?
    /// Completions that run only after the slide-out and store finalization.
    private var inspectorCloseCompletions: [() -> Void] = []
    /// A pending open request already owns the edge even before its surface is
    /// visible; the queue must still wait for that lease to close.
    var isInspectorOccupyingTrailingEdge: Bool {
        inspectorStore.currentRequest != nil
    }
    init(sidebar: NSViewController, content: NSViewController, sidebarTintHost: AppKitListTintSurface,
         onNoticeOcclusionChange: ((CGFloat) -> Void)? = nil) {
        sidebarController = sidebar
        self.sidebarTintHost = sidebarTintHost
        detailHostController = content
        self.onNoticeOcclusionChange = onNoticeOcclusionChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { notificationObservers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureSplitItems()
        detailContainerController.onDismissPanel = { [weak self] in self?.closeInspector() }
    }

    func bindTint(_ source: ListThumbnailTintSource?) {
        loadViewIfNeeded()
        listBackgroundTint.bind(source)
    }

    func setUsesThumbnailTint(_ enabled: Bool) {
        loadViewIfNeeded()
        listBackgroundTint.setUsesThumbnailTint(enabled)
    }

    private func configureSplitItems() {
        guard splitViewItems.isEmpty else { return }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = sidebarMinWidth
        sidebarItem.maximumThickness = sidebarMaxWidth
        sidebarItem.preferredThicknessFraction = 0.22
        sidebarItem.canCollapse = false
        sidebarItem.isCollapsed = false
        sidebarItem.allowsFullHeightLayout = true

        let detailItem = NSSplitViewItem(viewController: detailContainerController)
        detailItem.allowsFullHeightLayout = false

        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.autosaveName = LayoutConstants.splitAutosaveName
        listBackgroundTint.install(sidebar: sidebarTintHost, main: detailContainerController.backgroundView)

        configureInspectorHostIfNeeded()
        configureInspectorNotificationObserversIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.splitView.subviews.count >= 2 else { return }
            if self.splitViewItems.count > 0 {
                self.splitViewItems[0].isCollapsed = false
            }
            self.applyInitialSidebarWidthIfNeeded()
        }
    }

    private func applyInitialSidebarWidthIfNeeded() {
        let autosaveFramesKey = LayoutConstants.splitAutosaveFramesKeyPrefix + LayoutConstants.splitAutosaveName
        let hasAutosavedFrames = UserDefaults.standard.object(forKey: autosaveFramesKey) != nil
        guard !hasAutosavedFrames else { return }
        splitView.setPosition(LayoutConstants.defaultSidebarWidth, ofDividerAt: 0)
    }

    private func configureInspectorHostIfNeeded() {
        inspectorController.presentsAsDockedPanel = true
        detailContainerController.installOverlayIfNeeded()
        applyInspectorVisibility(isVisible: false, panelWidth: 0)
    }

    private func configureInspectorNotificationObserversIfNeeded() {
        guard notificationObservers.isEmpty else { return }

        let center = NotificationCenter.default
        notificationObservers.append(
            center.addObserver(
                forName: .inspectorHostOpenRequested,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleInspectorOpen(notification)
            }
        )
        notificationObservers.append(
            center.addObserver(
                forName: .inspectorHostCloseRequested,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleInspectorClose(notification)
            }
        )
        notificationObservers.append(
            center.addObserver(
                forName: .inspectorHostMountContentRequested,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleInspectorMountContent(notification)
            }
        )
    }

    private func handleInspectorOpen(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostRequest else { return }
        presentInspector(request)
    }

    func toggleInspector(matching token: InspectorCardToken) -> Bool {
        guard let request = inspectorStore.currentRequest, request.token == token else { return false }
        if detailContainerController.isClosingOverlay { presentInspector(request) }
        else { closeInspector() }
        return true
    }

    private func presentInspector(_ request: InspectorHostRequest) {
        inspectorTransitionGeneration += 1
        // An explicit reopen supersedes any queued "open the queue after the
        // Inspector closes" request. The composition cancels that queue request
        // in `onInspectorWillOpen`; its completion is intentionally dropped.
        inspectorCloseCompletions.removeAll()

        if inspectorStore.currentRequest == nil {
            preservedFirstResponder = view.window?.firstResponder
        }

        inspectorStore.present(request)
        NotificationCenter.default.post(
            name: .inspectorHostDidPresent,
            object: request
        )
        let generation = inspectorTransitionGeneration
        let proceed = { [weak self] in
            guard let self, self.inspectorTransitionGeneration == generation,
                  self.inspectorStore.currentRequest?.token == request.token else { return }
            self.applyInspectorVisibility(isVisible: true, panelWidth: request.preferredWidth)
        }
        // The queue may still be sliding out. The composition closes it first
        // and calls `proceed` only after its close settles.
        if let onInspectorWillOpen {
            onInspectorWillOpen(request.preferredWidth, proceed)
        } else {
            proceed()
        }
    }

    private func handleInspectorClose(_ notification: Notification) {
        guard let currentRequest = inspectorStore.currentRequest,
              let dismissRequest = notification.object as? InspectorHostDismissRequest,
              dismissRequest.matches(currentRequest.token) else { return }

        inspectorTransitionGeneration += 1
        let transitionGeneration = inspectorTransitionGeneration
        applyInspectorVisibility(isVisible: false, panelWidth: currentRequest.preferredWidth) { [weak self] in
            guard let self else { return }
            guard self.inspectorTransitionGeneration == transitionGeneration else { return }
            self.inspectorStore.finalizeDismiss()
            NotificationCenter.default.post(
                name: .inspectorHostDidClose,
                object: currentRequest
            )
            self.restoreFirstResponder(afterClosing: currentRequest)
            self.drainInspectorCloseCompletions()
            self.onInspectorDidFinalizeClose?()
        }
    }

    private func handleInspectorMountContent(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostMountRequest else { return }
        inspectorStore.mountContent(request)
    }

    /// Programmatic close with a completion after the slide-out and store
    /// finalization. The queue open gate waits on this so the two panels never
    /// overlap.
    func closeInspector(completion: (() -> Void)? = nil) {
        if let completion { inspectorCloseCompletions.append(completion) }
        guard let request = inspectorStore.currentRequest else {
            drainInspectorCloseCompletions()
            return
        }
        // A request that is still waiting for the queue also has to close here,
        // otherwise its completion would never run.
        InspectorHostActions.postClose(module: request.token.module, cardID: request.token.cardID)
    }

    private func drainInspectorCloseCompletions() {
        let completions = inspectorCloseCompletions
        inspectorCloseCompletions.removeAll()
        completions.forEach { $0() }
    }

    private func applyInspectorVisibility(
        isVisible: Bool,
        panelWidth: CGFloat,
        completion: (() -> Void)? = nil
    ) {
        // 视图侧 hide completion 与 store 侧共用同一 transition generation：
        // 动画在途时 generation 前进即视为过期，防止重新打开被过期 completion 藏掉。
        let transitionGeneration = inspectorTransitionGeneration
        detailContainerController.setOverlayVisible(
            isVisible,
            panelWidth: panelWidth,
            completion: { [weak self] in
                guard let self, self.inspectorTransitionGeneration == transitionGeneration else { return }
                completion?()
            }
        )
    }

    private func restoreFirstResponder(afterClosing request: InspectorHostRequest) {
        defer { preservedFirstResponder = nil }

        guard let window = view.window else { return }
        // The user may have moved focus to the search field or another control
        // while the panel was sliding out. Do not pull it back into the grid.
        if let current = window.firstResponder as? NSView,
           current.window === window,
           !current.isHiddenOrHasHiddenAncestor,
           !detailContainerController.containsPanelView(current) {
            return
        }
        if let responder = preservedFirstResponder {
            switch responder {
            case let responderView as NSView where responderView.window === window
                && !responderView.isHiddenOrHasHiddenAncestor:
                window.makeFirstResponder(responderView)
                return
            case let textView as NSTextView where textView.window === window
                && !textView.isHiddenOrHasHiddenAncestor:
                window.makeFirstResponder(textView)
                return
            default:
                break
            }
        }

        onRestoreContentFocus?()
    }
}

