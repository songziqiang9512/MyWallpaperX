// Compiles the actual sidebar target method and detail host. Only the native
// view tree, collection and animation/snapshot leaves record their calls.
class NSViewController {
    private let content: NSView
    var view: NSView { let callback = onLoad; onLoad = nil; callback?(); return content }
    var onLoad: (() -> Void)?
    var onChildAdd: ((NSViewController) -> Void)?
    weak var parent: NSViewController?
    var children: [NSViewController] = []
    init(_ view: NSView) { content = view }
    func loadViewIfNeeded() {}
    func addChild(_ child: NSViewController) { child.parent = self; children.append(child); onChildAdd?(child) }
    func removeFromParent() { parent?.children.removeAll { $0 === self }; parent = nil }
}
final class WallpaperLibraryGridController: NSViewController {
    let collection: NSCollectionView
    let cardTransitionController = GridCardTransitionController()
    var onCardWillDisplay: ((NSCollectionViewItem) -> Void)?
    init(_ id: Int) { collection = .init(id); super.init(collection) }
    func display(_ item: NSCollectionViewItem) {
        cardTransitionController.prepare(item)
        onCardWillDisplay?(item)
    }
}
final class DetailRouteProbe: NSViewController {
    var hostedController: NSViewController?
    var animatesPageTransitions = true
    var reducesMotion = false
    var shouldAnimateIncoming: Bool { animatesPageTransitions && !reducesMotion }
    let cardTransitions = GridCardTransitionController()
    var transitionTicket: GridCardTransitionController.Ticket?
    var transitionController: GridCardTransitionController?
    var currentTransitionController: GridCardTransitionController { transitionController ?? cardTransitions }
    var contentRevealTimer: Timer?
    var contentRevealGeneration = 0
    var pendingDisplayedItems: [NSCollectionViewItem] = []
    var pendingCollection: NSCollectionView?
    var pendingCommitScheduled = false
    var hostsOnlinePage = false
    // ACTUAL_PENDING_PRESENTATION
    var watchdogs = 0
    init() { super.init(NSView(0)); view.window = true }
    func monitorIncomingContent(in root: NSView) { watchdogs += 1 }
    func displayHost() { commitIncomingCardsIfReadyFromHostDisplay() }
    // ACTUAL_DETAIL_ROUTE
}

enum RoutePage: Equatable { case workshop, pixabay, wallhaven, pixiv, playlists, downloads, playlist }
final class RouteSelection {
    var page: RoutePage = .downloads
    var onChange: ((RoutePage) -> Void)?
    func switchPage(_ page: RoutePage) -> Bool {
        self.page = page
        onChange?(page)
        return true
    }
}
final class RouteSidebarProbe {
    struct ScrollLeaf { func scrollToTop() {} }
    struct ImagesLeaf { func browser(for _: RoutePage) -> ScrollLeaf? { .init() } }
    struct Workspace { let presentation = RouteSelection() }
    typealias WallpaperLibraryPage = RoutePage
    let workspace = Workspace()
    let steamBrowserContent = ScrollLeaf(), pixabayBrowserContent = ScrollLeaf(), directory = ScrollLeaf(), grid = ScrollLeaf()
    let onlineImages = ImagesLeaf()
    func click(_ page: RoutePage) { navigatePage(to: page, reselectedFromSidebar: true) }
    // ACTUAL_NAVIGATE_PAGE
}

func routeChecks() -> (checks: [String: Bool], work: [String: Int]) {
    var checks: [String: Bool] = [:]
    let host = DetailRouteProbe(), sidebar = RouteSidebarProbe(), local = WallpaperLibraryGridController(1)
    let source = NSViewController(NSView(2)), steam = NSCollectionView(3)
    let old = NSCollectionViewItem(1), ready = NSCollectionViewItem(2), later = NSCollectionViewItem(3)
    var trace: [String] = []
    local.cardTransitionController.traces = { trace.append($0) }
    host.cardTransitions.traces = { trace.append($0) }
    source.view.addSubview(steam)
    local.collection.nativeItems = [old]
    steam.nativeItems = [ready]
    source.view.onMount = { trace.append("mount:workshop") }
    local.view.onMount = { trace.append("mount:local") }
    host.present(local)
    sidebar.workspace.presentation.onChange = { page in
        switch page {
        case .workshop: host.present(source, online: true)
        case .downloads, .playlist: host.present(local)
        default: break
        }
    }
    trace.removeAll()
    let beforeLocal = local.collection.queries
    sidebar.click(.workshop)
    let toWorkshop = trace.firstIndex(of: "snapshot:1").map { $0 == 0 } == true
    let localExtra = local.collection.queries - beforeLocal
    checks["sidebar Downloads→Workshop mounts grid under departing snapshot"] =
        host.hostedController === source && source.view.parent === host.view && local.parent == nil
        && host.view.subviews.last === local.cardTransitionController.snapshot
        && local.cardTransitionController.animations.last == 2
        && local.cardTransitionController.policy.durationOut == 0.12
        && local.cardTransitionController.policy.durationIn == 0.16
    let count = trace.count
    sidebar.click(.workshop)
    checks["sidebar reselect does not remount or resnapshot"] = trace.count == count

    trace.removeAll()
    let beforeSteam = steam.queries
    sidebar.click(.playlist)
    let toPlaylist = trace.firstIndex(of: "snapshot:3").map { $0 == 0 } == true
    let steamExtra = steam.queries - beforeSteam
    checks["sidebar Workshop→custom playlist returns to same local grid"] =
        host.hostedController === local && source.parent == nil && host.view.subviews.first === local.view
        && local.cardTransitionController.animations.last == 1
    sidebar.click(.workshop); sidebar.click(.downloads); sidebar.click(.workshop)
    checks["rapid round trips finish with only the selected controller"] =
        host.hostedController === source && host.children.count == 1 && host.children.first === source
        && host.transitionTicket == nil && host.view.subviews.count == 2

    sidebar.click(.downloads)
    steam.nativeItems = []
    sidebar.click(.workshop)
    checks["cold loading route stays displayed without a completed card receipt"] =
        host.hostedController === source && host.transitionTicket != nil && host.watchdogs == 1
    let watchdogs = host.watchdogs
    steam.isHidden = true // A retained collection stays behind the provider's error overlay.
    steam.nativeItems = [ready]
    host.displayHost()
    let hiddenHeld = host.transitionTicket != nil
    steam.isHidden = false
    steam.nativeItems = [later]
    host.displayHost()
    checks["window draw resolves one pending route on real rows"] =
        host.transitionTicket == nil && local.cardTransitionController.animations.last == 3
        && host.watchdogs == watchdogs
    if !hiddenHeld {
        // A historical host already consumed the ticket. Keep the behavior
        // receipt comparable, while the separate work counter exposes it.
        checks["window draw resolves one pending route on real rows"] =
            host.transitionTicket == nil && host.hostedController === source && host.watchdogs == watchdogs
    }
    sidebar.click(.downloads)
    local.collection.nativeItems = []
    local.view.onMount = { local.display(later) }
    sidebar.click(.workshop); sidebar.click(.playlist)
    let attachReceipt = host.transitionTicket == nil && local.cardTransitionController.animations.last == 3
    local.view.onMount = nil; local.collection.nativeItems = [old]
    host.reducesMotion = true
    trace.removeAll()
    sidebar.click(.workshop); sidebar.click(.downloads)
    checks["Reduce Motion mounts immediately with neither snapshot nor card animation"] =
        trace == ["mount:workshop"] && host.view.subviews == [local.view]
        && host.transitionTicket == nil && !local.cardTransitionController.policy.animated

    host.reducesMotion = false
    let doubleHost = DetailRouteProbe(), home = WallpaperLibraryGridController(7), arriving = NSViewController(NSView(8))
    home.collection.nativeItems = [old]
    let arrivalGrid = NSCollectionView(9); arrivalGrid.nativeItems = [ready]
    arriving.view.addSubview(arrivalGrid)
    doubleHost.present(home)
    arriving.view.onMount = { [weak doubleHost] in doubleHost?.present(home) }
    doubleHost.present(arriving, online: true)
    arriving.view.onMount = nil
    let returnWasPreserved = doubleHost.hostedController === home && doubleHost.children.count == 1 && doubleHost.children.first === home
        && home.view.superview === doubleHost.view && arriving.view.superview == nil

    func immediatelySupersedes(install: (DetailRouteProbe, NSViewController, @escaping () -> Void) -> Void,
                               finishesAtArrival: Bool = false) -> Bool {
        let owner = DetailRouteProbe()
        let first = NSViewController(NSCollectionView(10))
        let arrival = NSViewController(NSCollectionView(11))
        let last = NSViewController(NSCollectionView(12))
        for page in [first, arrival, last] {
            (page.view as? NSCollectionView)?.nativeItems = [ready]
        }
        owner.present(first)
        install(owner, arrival) { [weak owner, weak last, weak arrival] in
            guard let owner, let last else { return }
            owner.present(last)
            if finishesAtArrival, let arrival { owner.present(arrival, online: true) }
        }
        owner.present(arrival, online: true)
        owner.onChildAdd = nil
        let expected = finishesAtArrival ? arrival : last
        return owner.hostedController === expected && owner.children.count == 1 && owner.children.first === expected
            && owner.view.subviews.filter { $0.id != -100 } == [expected.view]
            && owner.cardTransitions.snapshot?.superview === owner.view
            && owner.transitionTicket == nil
    }
    let loadSuperseded = immediatelySupersedes { _, incoming, request in incoming.onLoad = request }
    let childSuperseded = immediatelySupersedes { owner, incoming, request in
        owner.onChildAdd = { [weak incoming] child in if child === incoming { request() } }
    }
    let captureSuperseded = immediatelySupersedes { owner, _, request in
        owner.cardTransitions.onCapture = { [weak owner] in owner?.cardTransitions.onCapture = nil; request() }
    }
    let currentCanceledQueued = immediatelySupersedes(install: { _, incoming, request in
        incoming.view.onMount = { [weak incoming] in incoming?.view.onMount = nil; request() }
    }, finishesAtArrival: true)

    let readsOwner = DetailRouteProbe()
    let waiting = NSViewController(NSCollectionView(13)), newLoading = NSViewController(NSCollectionView(14))
    readsOwner.present(waiting, online: true)
    let waitingGrid = waiting.view as! NSCollectionView
    waitingGrid.nativeItems = [ready]
    waitingGrid.onReadVisible = { [weak readsOwner, weak newLoading] in
        if let newLoading { readsOwner?.present(newLoading, online: true) }
    }
    readsOwner.displayHost()
    let newReceiptIntact = readsOwner.hostedController === newLoading && readsOwner.transitionTicket != nil
        && readsOwner.transitionTicket == readsOwner.currentTransitionController.active

    let cancelsOwner = DetailRouteProbe()
    let previous = NSViewController(NSCollectionView(15)), next = NSViewController(NSCollectionView(16))
    cancelsOwner.present(previous, online: true)
    cancelsOwner.reducesMotion = true
    cancelsOwner.cardTransitions.onCancel = { [weak cancelsOwner, weak next] in
        guard let cancelsOwner, let next else { return }
        cancelsOwner.reducesMotion = false
        cancelsOwner.present(next, online: true)
    }
    cancelsOwner.displayHost()
    let cancellationPreserved = cancelsOwner.hostedController === next && cancelsOwner.transitionTicket != nil
        && cancelsOwner.transitionTicket == cancelsOwner.currentTransitionController.active

    return (checks, ["receiptAfterCancellationReentry": cancellationPreserved ? 1 : 0,
        "receiptAfterNativeReentry": newReceiptIntact ? 1 : 0, "loadSuperseded": loadSuperseded ? 1 : 0, "childSuperseded": childSuperseded ? 1 : 0,
        "captureSuperseded": captureSuperseded ? 1 : 0, "currentCanceledQueued": currentCanceledQueued ? 1 : 0,
        "synchronousBackToOutgoing": returnWasPreserved ? 1 : 0, "snapshotBeforeWorkshopMount": toWorkshop ? 1 : 0, "snapshotBeforePlaylistMount": toPlaylist ? 1 : 0,
        "outgoingVisibilityQueries": localExtra + steamExtra, "hiddenGridHeld": hiddenHeld ? 1 : 0,
        "attachWillDisplayReveals": attachReceipt ? 1 : 0])
}
