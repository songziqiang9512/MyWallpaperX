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

    override func loadView() {
        let root = PageTransitionHostView()
        root.onWillDraw = { [weak self] in self?.commitIncomingCardsIfReadyFromHostDisplay() }
        view = root
    }

    func present(_ controller: NSViewController) {
        loadViewIfNeeded()
        guard hostedController !== controller else { return }
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
        contentRevealGeneration &+= 1
        // A committed transition clears its ticket but may leave the outgoing
        // snapshot in the host. The next page starts from a clean host.
        currentTransitionController.clearSnapshots()
        if let ticket = transitionTicket {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
        }
        let outgoing = hostedController
        (outgoing as? WallpaperLibraryGridController)?.onCardWillDisplay = nil
        let outgoingCollection = outgoing.flatMap { collectionViews(in: $0.view).first }
        let animated = shouldAnimateIncoming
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
        // A local grid already owns its card transition controller. Reusing it
        // makes the grid's willDisplay prepare incoming cards before the first
        // frame instead of the outer host polling after they have been drawn.
        transitionController = (controller as? WallpaperLibraryGridController)?.cardTransitionController
            ?? (outgoing as? WallpaperLibraryGridController)?.cardTransitionController
            ?? cardTransitions
        transitionTicket = currentTransitionController.begin(outgoingCollection == nil ? .firstLoad : .routeChange,
            collection: outgoingCollection, overlayHost: view,
            policy: .init(animated: animated))
        if let outgoingCollection {
            currentTransitionController.prepareVisible(in: outgoingCollection, for: transitionTicket!)
        }
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        if let incomingCollection = collectionViews(in: child).first {
            currentTransitionController.prepareVisible(in: incomingCollection, for: transitionTicket!)
        }
        if let grid = controller as? WallpaperLibraryGridController {
            grid.onCardWillDisplay = { [weak self, weak grid] in
                guard let self, let grid else { return }
                self.commitIncomingCardsIfReady(collection: grid.collection)
            }
        }
        if animated { monitorIncomingContent(in: child) }
        else { finishTransition(in: child) }
    }

    private func collectionViews(in root: NSView) -> [NSCollectionView] {
        var result = root.subviews.flatMap(collectionViews)
        if let collection = root as? NSCollectionView { result.insert(collection, at: 0) }
        return result
    }

    private var shouldAnimateIncoming: Bool {
        animatesPageTransitions && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Local grids drive this from `willDisplay`, before their first card is
    /// drawn. Other sources use the host's pre-draw callback below.
    private func commitIncomingCardsIfReady(collection: NSCollectionView? = nil) {
        guard let ticket = transitionTicket else { return }
        guard shouldAnimateIncoming else {
            currentTransitionController.cancel(ticket)
            transitionTicket = nil
            contentRevealTimer?.invalidate(); contentRevealTimer = nil
            return
        }
        guard let root = hostedController?.view, root.window != nil else { return }
        let collection = collection ?? collectionViews(in: root).first
        guard let collection, !collection.visibleItems().isEmpty else { return }
        currentTransitionController.prepareVisible(in: collection, for: ticket)
        currentTransitionController.commit(ticket, collection: collection)
        transitionTicket = nil
        contentRevealTimer?.invalidate(); contentRevealTimer = nil
    }

    private func commitIncomingCardsIfReadyFromHostDisplay() {
        guard !(hostedController is WallpaperLibraryGridController) else { return }
        commitIncomingCardsIfReady()
    }

    private func monitorIncomingContent(in root: NSView) {
        guard animatesPageTransitions else { finishTransition(in: root); return }
        contentRevealGeneration &+= 1
        let generation = contentRevealGeneration
        contentRevealTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            guard let self, generation == self.contentRevealGeneration,
                  let ticket = self.transitionTicket else { return }
            self.currentTransitionController.cancel(ticket)
            self.transitionTicket = nil
            self.contentRevealTimer = nil
        }
    }

    private func finishTransition(in root: NSView) {
        contentRevealTimer?.invalidate(); contentRevealTimer = nil
        guard let ticket = transitionTicket else { return }
        if !shouldAnimateIncoming {
            currentTransitionController.cancel(ticket)
        } else if let collection = collectionViews(in: root).first {
            currentTransitionController.prepareVisible(in: collection, for: ticket)
            currentTransitionController.commit(ticket, collection: collection)
        } else {
            currentTransitionController.cancel(ticket)
        }
        transitionTicket = nil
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
