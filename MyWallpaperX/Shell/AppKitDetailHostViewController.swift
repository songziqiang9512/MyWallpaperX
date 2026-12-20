import AppKit

/// A transparent, full-size child host. Providers keep their existing browser
/// and scroll behavior; local pages receive the shared grid controller.
final class AppKitDetailHostViewController: NSViewController {
    private(set) var hostedController: NSViewController?
    /// Deterministic fixtures can opt out; the product host keeps the page
    /// transition so switching sources never hard-cuts the grid.
    var animatesPageTransitions = true
    private let cardTransitions = GridCardTransitionController()
    private var transitionTicket: GridCardTransitionController.Ticket?
    private var transitionController: GridCardTransitionController?
    private var currentTransitionController: GridCardTransitionController {
        transitionController ?? cardTransitions
    }
    private var contentRevealTimer: Timer?
    private var contentRevealGeneration = 0
    private var pendingDisplayedItems: [NSCollectionViewItem] = []
    private var pendingCollection: NSCollectionView?
    private var pendingCommitScheduled = false

    override func loadView() {
        let root = PageTransitionHostView()
        root.onWillDraw = { [weak self] in self?.commitIncomingCardsIfReadyFromHostDisplay() }
        view = root
    }

    private var hostsOnlinePage = false
    private var isPresenting = false
    private var pendingPresentation: (NSViewController, Bool)?

    func present(_ controller: NSViewController, online: Bool = false) {
        // Native layout and provider lifecycle can request another page on
        // this stack. Finish this hierarchy before presenting the latest one.
        pendingPresentation = (controller, online)
        guard !isPresenting else { return }
        isPresenting = true
        defer { isPresenting = false }
        while let (next, online) = pendingPresentation {
            pendingPresentation = nil
            replaceHostedController(next, online: online)
        }
    }

    private func replaceHostedController(_ controller: NSViewController, online: Bool) {
        loadViewIfNeeded()
        guard hostedController !== controller else { return }
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
        contentRevealGeneration &+= 1
        let generation = contentRevealGeneration
        clearPendingHandoff()
        let outgoing = hostedController
        if let grid = outgoing as? WallpaperLibraryGridController {
            grid.onCardWillDisplay = nil
            grid.leavePageTransition()
        }
        // A committed transition clears its ticket but may leave the outgoing
        // snapshot in the host. The next page starts from a clean host.
        currentTransitionController.clearSnapshots()
        if let ticket = transitionTicket {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
        }
        let animated = shouldAnimateIncoming
        let outgoingCollection = animated ? outgoing.flatMap { firstCollection(in: $0.view) } : nil
        let crossesOnlinePage = online || hostsOnlinePage
        // Capture while only the outgoing child is mounted. Mounting the next
        // provider can run entry work and deliver willDisplay synchronously.
        let transitions = (controller as? WallpaperLibraryGridController)?.cardTransitionController
            ?? (outgoing as? WallpaperLibraryGridController)?.cardTransitionController
            ?? cardTransitions
        transitionController = transitions
        let ticket = transitions.begin(outgoingCollection == nil ? .firstLoad : .routeChange, collection: outgoingCollection,
            overlayHost: view, policy: crossesOnlinePage ? .online(animated: animated) : .init(animated: animated))
        transitionTicket = ticket
        hostsOnlinePage = online
        hostedController = controller
        addChild(controller)
        let child = controller.view
        child.translatesAutoresizingMaskIntoConstraints = false
        if let grid = controller as? WallpaperLibraryGridController {
            grid.onCardWillDisplay = { [weak self, weak grid] item in
                guard let self, let grid, generation == self.contentRevealGeneration else { return }
                self.incomingCardWillDisplay(item, collection: grid.collection)
            }
        }
        transitions.mountIncoming(child, in: view)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        view.layoutSubtreeIfNeeded()
        guard animated else { finishTransition(in: child); return }
        if let incomingCollection = firstCollection(in: child) {
            commitIncomingCardsIfReady(collection: incomingCollection, displayedItems: pendingDisplayedItems)
        }
        if transitionTicket != nil { monitorIncomingContent(in: child) }
    }

    private func firstCollection(in root: NSView) -> NSCollectionView? {
        guard !root.isHidden, root.alphaValue > 0 else { return nil }
        if let collection = root as? NSCollectionView { return collection }
        for child in root.subviews {
            if let collection = firstCollection(in: child) { return collection }
        }
        return nil
    }

    private func isVisibleCollection(_ collection: NSCollectionView, in root: NSView) -> Bool {
        var view: NSView? = collection
        while let current = view, !current.isHidden, current.alphaValue > 0 {
            if current === root { return true }
            view = current.superview
        }
        return false
    }

    private var shouldAnimateIncoming: Bool {
        animatesPageTransitions && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Local grids drive this from `willDisplay`, before their first card is
    /// drawn. Other sources use the host's pre-draw callback below.
    func incomingCardWillDisplay(_ item: NSCollectionViewItem, collection: NSCollectionView) {
        receiveIncomingDisplay(item, collection: collection)
    }

    private func receiveIncomingDisplay(_ item: NSCollectionViewItem, collection: NSCollectionView) {
        guard let ticket = transitionTicket else { return }
        guard let root = hostedController?.view, isVisibleCollection(collection, in: root) else { return }
        guard shouldAnimateIncoming else {
            cancelReveal(ticket)
            return
        }
        if pendingCollection !== collection {
            pendingCollection = collection
            pendingDisplayedItems.removeAll()
            pendingCommitScheduled = false
        }
        // A local grid's willDisplay already prepared the cell on the shared
        // controller. Pixabay's grid does not, so prepare only for non-grid hosts.
        if !(hostedController is WallpaperLibraryGridController) {
            currentTransitionController.prepare(item)
        }
        if !pendingDisplayedItems.contains(where: { $0 === item }) {
            pendingDisplayedItems.append(item)
        }
        guard !pendingCommitScheduled else { return }
        pendingCommitScheduled = true
        let scheduledCollection = collection
        let generation = contentRevealGeneration
        DispatchQueue.main.async { [weak self, weak scheduledCollection] in
            guard let self, let scheduledCollection,
                  generation == self.contentRevealGeneration,
                  self.pendingCollection === scheduledCollection else { return }
            self.pendingCommitScheduled = false
            self.commitIncomingCardsIfReady(collection: scheduledCollection,
                                            displayedItems: self.pendingDisplayedItems)
        }
    }

    private func clearPendingHandoff() {
        pendingDisplayedItems.removeAll()
        pendingCollection = nil
        pendingCommitScheduled = false
    }

    // Native layer/overlay work may invoke view callbacks. Remove the old
    // receipt before asking the old owner to touch the hierarchy.
    private func retireReveal() {
        transitionTicket = nil
        clearPendingHandoff()
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
    }

    private func cancelReveal(_ ticket: GridCardTransitionController.Ticket) {
        let transitions = currentTransitionController
        retireReveal()
        transitions.cancel(ticket)
    }

    private func commitIncomingCardsIfReady(collection: NSCollectionView? = nil,
                                            displayedItems: [NSCollectionViewItem] = []) {
        guard let ticket = transitionTicket else { return }
        guard shouldAnimateIncoming else {
            cancelReveal(ticket)
            return
        }
        guard let root = hostedController?.view, root.window != nil else { return }
        let collection = collection ?? pendingCollection ?? firstCollection(in: root)
        guard let collection, isVisibleCollection(collection, in: root) else { return }
        let generation = contentRevealGeneration
        let transitions = currentTransitionController
        let displayed = pendingCollection === collection ? displayedItems : []
        let visible = collection.visibleItems()
        guard generation == contentRevealGeneration, transitionTicket == ticket,
              !visible.isEmpty || !displayed.isEmpty else { return }
        retireReveal()
        transitions.commit(ticket, visibleItems: visible, displayedItems: displayed)
    }

    private func commitIncomingCardsIfReadyFromHostDisplay() {
        guard transitionTicket != nil else { return }
        guard let root = hostedController?.view, root.window != nil else { return }
        let collection = pendingCollection ?? firstCollection(in: root)
        guard let collection, isVisibleCollection(collection, in: root) else { return }
        let displayed = pendingCollection === collection ? pendingDisplayedItems : []
        commitIncomingCardsIfReady(collection: collection, displayedItems: displayed)
    }

    private func monitorIncomingContent(in root: NSView) {
        guard animatesPageTransitions else { finishTransition(in: root); return }
        let generation = contentRevealGeneration
        contentRevealTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, generation == self.contentRevealGeneration,
                      let ticket = self.transitionTicket else { return }
                self.cancelReveal(ticket)
            }
        }
    }

    private func finishTransition(in root: NSView) {
        contentRevealTimer?.invalidate(); contentRevealTimer = nil
        guard let ticket = transitionTicket else {
            clearPendingHandoff()
            return
        }
        if shouldAnimateIncoming,
           let collection = pendingCollection ?? firstCollection(in: root),
           isVisibleCollection(collection, in: root) {
            let displayed = pendingCollection === collection ? pendingDisplayedItems : []
            let transitions = currentTransitionController
            retireReveal()
            transitions.commit(ticket, visibleItems: collection.visibleItems(), displayedItems: displayed)
        } else {
            cancelReveal(ticket)
        }
    }
}

final class WallpaperLibraryViewController: NSViewController {
    init(_ content: NSView) { super.init(nibName: nil, bundle: nil); view = content }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

private final class PageTransitionHostView: NSView {
    var onWillDraw: (() -> Void)?

    override func viewWillDraw() {
        super.viewWillDraw()
        onWillDraw?()
    }
}
