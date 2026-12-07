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
    private var contentRevealTimer: Timer?
    private var contentRevealGeneration = 0

    override func loadView() { view = NSView() }

    func present(_ controller: NSViewController) {
        loadViewIfNeeded()
        guard hostedController !== controller else { return }
        contentRevealTimer?.invalidate()
        contentRevealTimer = nil
        contentRevealGeneration &+= 1
        let outgoing = hostedController
        let outgoingCollection = outgoing.flatMap { collectionViews(in: $0.view).first }
        let animated = animatesPageTransitions && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        transitionTicket = cardTransitions.begin(outgoingCollection == nil ? .firstLoad : .routeChange,
            collection: outgoingCollection, overlayHost: view,
            policy: .init(animated: animated))
        if let outgoingCollection {
            cardTransitions.prepareVisible(in: outgoingCollection, for: transitionTicket!)
        }
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        if let incomingCollection = collectionViews(in: child).first {
            cardTransitions.prepareVisible(in: incomingCollection, for: transitionTicket!)
        }
        if animated { monitorIncomingContent(in: child) }
        else { finishTransition(in: child) }
    }

    private func collectionViews(in root: NSView) -> [NSCollectionView] {
        var result = root.subviews.flatMap(collectionViews)
        if let collection = root as? NSCollectionView { result.insert(collection, at: 0) }
        return result
    }

    private func monitorIncomingContent(in root: NSView) {
        guard animatesPageTransitions else { finishTransition(in: root); return }
        contentRevealGeneration &+= 1
        let generation = contentRevealGeneration
        let deadline = Date().addingTimeInterval(4)
        func poll() {
            guard generation == contentRevealGeneration else { return }
            guard root.window != nil else {
                if let ticket = transitionTicket { cardTransitions.cancel(ticket) }
                transitionTicket = nil
                return
            }
            guard animatesPageTransitions else { finishTransition(in: root); return }
            view.layoutSubtreeIfNeeded()
            if let collection = collectionViews(in: root).first,
               !collection.visibleItems().isEmpty {
                cardTransitions.prepareVisible(in: collection, for: transitionTicket!)
                cardTransitions.commit(transitionTicket!, collection: collection)
                transitionTicket = nil
                return
            }
            guard Date() < deadline else {
                if let ticket = transitionTicket { cardTransitions.cancel(ticket) }
                transitionTicket = nil
                return
            }
            contentRevealTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { _ in
                poll()
            }
        }
        poll()
    }

    private func finishTransition(in root: NSView) {
        guard let ticket = transitionTicket else { return }
        if let collection = collectionViews(in: root).first {
            cardTransitions.prepareVisible(in: collection, for: ticket)
            cardTransitions.commit(ticket, collection: collection)
        } else {
            cardTransitions.cancel(ticket)
        }
        transitionTicket = nil
    }
}

final class WallpaperLibraryViewController: NSViewController {
    init(_ content: NSView) { super.init(nibName: nil, bundle: nil); view = content }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
