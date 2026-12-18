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

    func present(_ controller: NSViewController, online: Bool = false) {
        loadViewIfNeeded()
        guard hostedController !== controller else { return }
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
        contentRevealGeneration &+= 1
        clearPendingHandoff()
        // A committed transition clears its ticket but may leave the outgoing
        // snapshot in the host. The next page starts from a clean host.
        currentTransitionController.clearSnapshots()
        if let ticket = transitionTicket {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
        }
        let outgoing = hostedController
        (outgoing as? WallpaperLibraryGridController)?.onCardWillDisplay = nil
        let outgoingCollection = outgoing.flatMap { firstCollection(in: $0.view) }
        let animated = shouldAnimateIncoming
        let crossesOnlinePage = online || hostsOnlinePage
        hostsOnlinePage = online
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
        // Register the local-grid and Pixabay display hooks before laying the
        // child out: the whole first-screen willDisplay batch can otherwise fire
        // before the host has a callback and leave prepared cards transparent.
        transitionController = (controller as? WallpaperLibraryGridController)?.cardTransitionController
            ?? (outgoing as? WallpaperLibraryGridController)?.cardTransitionController
            ?? cardTransitions
        transitionTicket = currentTransitionController.begin(outgoingCollection == nil ? .firstLoad : .routeChange,
            collection: outgoingCollection, overlayHost: view,
            policy: crossesOnlinePage ? .online(animated: animated) : .init(animated: animated))
        if let outgoingCollection {
            currentTransitionController.prepareVisible(in: outgoingCollection, for: transitionTicket!)
        }
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        if let grid = controller as? WallpaperLibraryGridController {
            let generation = contentRevealGeneration
            grid.onCardWillDisplay = { [weak self, weak grid] item in
                guard let self, let grid, generation == self.contentRevealGeneration else { return }
                self.incomingCardWillDisplay(item, collection: grid.collection)
            }
        }
        view.layoutSubtreeIfNeeded()
        if let incomingCollection = firstCollection(in: child) {
            commitIncomingCardsIfReady(collection: incomingCollection, displayedItems: pendingDisplayedItems)
        }
        if animated {
            if transitionTicket != nil { monitorIncomingContent(in: child) }
        } else { finishTransition(in: child) }
    }

    private func firstCollection(in root: NSView) -> NSCollectionView? {
        if let collection = root as? NSCollectionView { return collection }
        for child in root.subviews {
            if let collection = firstCollection(in: child) { return collection }
        }
        return nil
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
        guard let root = hostedController?.view,
              collection === root || collection.isDescendant(of: root) else { return }
        guard shouldAnimateIncoming else {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
            clearPendingHandoff()
            contentRevealTimer?.invalidate(); contentRevealTimer = nil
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

    private func commitIncomingCardsIfReady(collection: NSCollectionView? = nil,
                                            displayedItems: [NSCollectionViewItem] = []) {
        guard let ticket = transitionTicket else { return }
        guard shouldAnimateIncoming else {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
            clearPendingHandoff()
            contentRevealTimer?.invalidate(); contentRevealTimer = nil
            return
        }
        guard let root = hostedController?.view, root.window != nil else { return }
        let collection = collection ?? pendingCollection ?? firstCollection(in: root)
        guard let collection, collection === root || collection.isDescendant(of: root) else { return }
        let displayed = pendingCollection === collection ? displayedItems : []
        let visible = collection.visibleItems()
        guard !visible.isEmpty || !displayed.isEmpty else { return }
        currentTransitionController.commit(ticket, visibleItems: visible, displayedItems: displayed)
        transitionTicket = nil
        clearPendingHandoff()
        contentRevealTimer?.invalidate(); contentRevealTimer = nil
    }

    private func commitIncomingCardsIfReadyFromHostDisplay() {
        guard transitionTicket != nil else { return }
        guard let root = hostedController?.view, root.window != nil else { return }
        let collection = pendingCollection ?? firstCollection(in: root)
        guard let collection, collection === root || collection.isDescendant(of: root) else { return }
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
                self.currentTransitionController.cancel(ticket)
                self.transitionTicket = nil
                self.clearPendingHandoff()
                self.contentRevealTimer = nil
            }
        }
    }

    private func finishTransition(in root: NSView) {
        contentRevealTimer?.invalidate(); contentRevealTimer = nil
        guard let ticket = transitionTicket else {
            clearPendingHandoff()
            return
        }
        if !shouldAnimateIncoming {
            currentTransitionController.cancel(ticket)
        } else {
            let collection = pendingCollection ?? firstCollection(in: root)
            if let collection, collection === root || collection.isDescendant(of: root) {
                let displayed = pendingCollection === collection ? pendingDisplayedItems : []
                currentTransitionController.commit(ticket, visibleItems: collection.visibleItems(),
                                                   displayedItems: displayed)
            } else {
                currentTransitionController.cancel(ticket)
            }
        }
        transitionTicket = nil
        clearPendingHandoff()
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
