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
    var pageTransitionGeneration: UInt64 = 0
    var pageTransitionUpdate: (ticket: GridCardTransitionController.Ticket, schedule: () -> Void, deadline: DispatchWorkItem)?
    var isPageTransitioning = false
    var isAnimatingChanges = false
    var appliedUpdateGeneration: UInt64 = 0
    var headerAnimations = 0
    var onPageTransitionFinished: (() -> Void)?
    func finishNative() { isAnimatingChanges = false; pageTransitionUpdate?.schedule() }
    func flip() { appliedUpdateGeneration &+= 1 }
    var onHeaderCapture: (() -> Void)?
    func makeHeaderSnapshot(generation: UInt64? = nil) -> NSView? {
        guard let onHeaderCapture else { return nil }
        let snapshot = NSView(-50)
        onHeaderCapture()
        view.addSubview(snapshot)
        return snapshot
    }
    func animateHeaderSnapshotOut(_ _: NSView?) {}
    var reducesMotion = false
    func animateHeaderIn(generation: UInt64? = nil) { if !reducesMotion { headerAnimations += 1 } }
    // ACTUAL_LOCAL_PAGE_TRANSITION
    func complete(ticket: GridCardTransitionController.Ticket, start: UInt64, timedOut: Bool = false) {
        finishPageTransition(ticket, startingUpdate: start, timedOut: timedOut)
    }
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

final class SteamMountProbe {
    enum Load: Equatable { case idle, loading, loaded, failed(String) }
    struct Service { var browserState: Load = .idle }
    var service = Service()
    var orderedIDs: [String] = []
    let collectionView = NSCollectionView(1)
    let cardTransitions = GridCardTransitionController()
    // ACTUAL_STEAM_RECEIPT
    var pendingItems: [Int]?
    var onContentCommitted: (() -> Void)?
    let root = NSView(6)
    init() { collectionView.window = true }
    func finish(_ ticket: GridCardTransitionController.Ticket?) { finishContentCommit(ticket) }
    @discardableResult
    func begin(_ animated: Bool = true) -> Bool {
        // ACTUAL_STEAM_TEST_BEGIN
    }
    // ACTUAL_STEAM_GRID_ROUTE
}
final class SteamWrapperProbe {
    let gridView = SteamMountProbe()
    let contentHost = NSView(900)
    let animatesContentAppearance = true
    var authorTransitionWatchdog: DispatchWorkItem?
    var authorTransitionPending = false
    var clears: [Bool] = []
    var syncs = 0
    func syncContent() { syncs += 1 }
    func clearGridForAuthorTransition(allowRestoredRows: Bool, watchdog: DispatchWorkItem) {
        clears.append(allowRestoredRows)
    }
    func beginReturning(_ returning: Bool) {
        beginAuthorRoute(Notification(name: .init("Fixture route entry"), userInfo: ["returnsToBrowse": returning]))
    }
    // ACTUAL_STEAM_WRAPPER_ROUTE
}

func steamRouteReceiptChecks() -> [String: Bool] {
    var checks: [String:Bool] = [:]
    let item = NSCollectionViewItem(100)
    let probe = SteamMountProbe()
    var commits = 0
    probe.onContentCommitted = { commits += 1 }

    probe.begin()
    let initial=probe.cardTransitionTicket!
    probe.service.browserState = .loading
    probe.finish(initial)
    checks["loading_empty_is_not_terminal"] = probe.cardTransitionTicket == initial && commits == 0
    probe.service.browserState = .failed("offline")
    probe.finish(initial)
    checks["failed_empty_is_left_to_feedback_owner"] = probe.cardTransitionTicket == initial && commits == 0
    probe.cancelRouteTransition()

    probe.begin(false)
    let disabled = probe.cardTransitionTicket!
    probe.orderedIDs = ["one"]
    probe.service.browserState = .loaded
    probe.collectionView.nativeItems = [item]
    let beforeDisabled = probe.collectionView.queries
    probe.finish(disabled)
    checks["reduced_motion_no_read_or_animation_but_success"] = probe.collectionView.queries == beforeDisabled
        && probe.cardTransitions.animations.isEmpty && probe.cardTransitionTicket == nil && commits == 1

    probe.begin()
    let first = probe.cardTransitionTicket!
    probe.collectionView.onReadVisible = { probe.begin() }
    probe.finish(first)
    let replacement = probe.cardTransitions.active
    checks["native_read_new_route_keeps_new_ticket_and_old_suppressed"] =
        replacement != nil && replacement != first && probe.cardTransitionTicket == replacement && commits == 1
    checks["native_read_old_animation_has_not_used_new_cards"] = probe.cardTransitions.animations.isEmpty
    if let replacement { probe.finish(replacement) }
    checks["replacement_commits_once_only"] = commits == 2 && probe.cardTransitionTicket == nil
        && probe.cardTransitions.animations == [100]

    let empty = SteamMountProbe()
    var emptyCommits = 0
    empty.onContentCommitted = { emptyCommits += 1 }
    empty.begin()
    let emptyTicket = empty.cardTransitionTicket!
    empty.service.browserState = .loaded
    empty.cardTransitions.onCancel = { empty.begin() }
    empty.finish(emptyTicket)
    checks["empty_cancel_reentry_does_not_notify_or_clear_new_owner"] =
        empty.cardTransitions.active != nil && empty.cardTransitionTicket == empty.cardTransitions.active && emptyCommits == 0
    if let new = empty.cardTransitions.active { empty.finish(new) }
    checks["new_terminal_empty_notifies_once"] = emptyCommits == 1 && empty.cardTransitionTicket == nil

    let cancel = SteamMountProbe()
    cancel.begin()
    let oldCancel = cancel.cardTransitionTicket
    cancel.cardTransitions.snapshot?.onRemove = { cancel.begin() }
    cancel.cancelRouteTransition()
    checks["explicit_cancel_cannot_clear_nested_ticket"] = cancel.cardTransitionTicket != nil
        && cancel.cardTransitionTicket == cancel.cardTransitions.active && cancel.cardTransitionTicket != oldCancel

    let setup = SteamMountProbe()
    setup.cardTransitions.onCapture = { setup.cardTransitions.onCapture = nil; setup.begin() }
    setup.begin()
    checks["begin_capture_reentry_cannot_install_old_ticket"] = setup.cardTransitionTicket == setup.cardTransitions.active
        && setup.cardTransitionTicket?.id == 2

    let beforeTransient = setup.cardTransitionTicket
    setup.finish(nil)
    checks["older_unscoped_ordinary_completion_cannot_notify_live_transition"] = setup.cardTransitionTicket == beforeTransient
    let wrapper = SteamWrapperProbe()
    wrapper.gridView.cardTransitions.onCapture = {
        wrapper.gridView.cardTransitions.onCapture = nil
        wrapper.beginReturning(true)
    }
    wrapper.beginReturning(false)
    checks["superseded_wrapper_does_not_clear_after_restored_route"] = wrapper.clears == [true]
        && wrapper.authorTransitionPending && wrapper.syncs == 0

    let prepare = SteamMountProbe()
    prepare.collectionView.nativeItems = [item]
    prepare.collectionView.onReadVisible = { prepare.begin(false) }
    let didBegin = prepare.begin()
    checks["prepare_native_read_does_not_modify_new_reduced_motion_route"] =
        !didBegin && prepare.cardTransitionTicket == prepare.cardTransitions.active
        && prepare.cardTransitions.prepared.allObjects.isEmpty

    let beginCanceled = SteamMountProbe()
    beginCanceled.cardTransitions.onCapture = { beginCanceled.cancelRouteTransition() }
    let canceled = beginCanceled.begin()
    checks["cancel_during_capture_retires_both_outer_owners"] =
        !canceled && beginCanceled.cardTransitionTicket == nil && beginCanceled.cardTransitions.active == nil
    let teardown = SteamMountProbe()
    teardown.collectionView.nativeItems = [item]
    teardown.begin()
    teardown.cardTransitions.snapshot?.onRemove = {
        teardown.begin()
        precondition(teardown.cardTransitionTicket != nil)
    }
    let outer = teardown.begin()
    checks["old_overlay_teardown_cannot_override_or_clear_nested_preparation"] =
        !outer && teardown.cardTransitionTicket == teardown.cardTransitions.active
        && teardown.cardTransitions.prepared.allObjects.count == 1
        && teardown.cardTransitions.snapshot?.superview === teardown.root
    for animated in [true, false] {
        let overlayCancel = SteamMountProbe()
        overlayCancel.begin()
        overlayCancel.cardTransitions.snapshot?.onRemove = { overlayCancel.cancelRouteTransition() }
        let accepted = overlayCancel.begin(animated)
        checks[animated ? "explicit_overlay_cancel_revokes_animated_begin" : "explicit_overlay_cancel_revokes_reduced_motion_begin"] =
            !accepted && overlayCancel.cardTransitionTicket == nil && overlayCancel.cardTransitions.active == nil
            && overlayCancel.cardTransitions.snapshot == nil && overlayCancel.root.subviews.isEmpty
    }

    let loadDuringPrepare = SteamMountProbe()
    let preparedOnLoad = NSCollectionViewItem(200)
    loadDuringPrepare.collectionView.nativeItems = [preparedOnLoad]
    preparedOnLoad.onLoadView = { loadDuringPrepare.begin(false) }
    let preparedOuter = loadDuringPrepare.begin()
    checks["prepare_card_native_view_load_must_keep_new_ticket_clean"] =
        !preparedOuter && loadDuringPrepare.cardTransitionTicket == loadDuringPrepare.cardTransitions.active
        && loadDuringPrepare.cardTransitions.prepared.allObjects.isEmpty

    let loadDuringCommit = SteamMountProbe()
    let visibleOnLoad = NSCollectionViewItem(300)
    loadDuringCommit.begin()
    loadDuringCommit.collectionView.nativeItems = [visibleOnLoad]
    loadDuringCommit.orderedIDs = ["native"]
    let beforeLoad = loadDuringCommit.cardTransitionTicket!
    visibleOnLoad.onLoadView = { loadDuringCommit.begin(false) }
    var commitsAfterLoad = 0
    loadDuringCommit.onContentCommitted = { commitsAfterLoad += 1 }
    loadDuringCommit.finish(beforeLoad)
    checks["commit_card_native_view_load_must_not_animate_new_ticket"] =
        commitsAfterLoad == 0 && loadDuringCommit.cardTransitionTicket == loadDuringCommit.cardTransitions.active
        && loadDuringCommit.cardTransitionTicket != nil && loadDuringCommit.cardTransitions.animations.isEmpty
    return checks
}

func onlineAuthorRouteChecks() -> [String: Bool] {
    let author = AuthorProbe(); author.grid.collection.window = true
    let old = NSCollectionViewItem(1), fresh = NSCollectionViewItem(2)
    let rows = [AuthorProbe.Row(reference: 1), .init(reference: 2)]
    author.session.state.items = rows
    author.projectedItems = rows
    author.projectedArtworks = rows
    author.grid.items = rows
    author.grid.collection.nativeItems = [old, fresh]
    var checks: [String:Bool] = [:]
    author.begin()
    let first = author.authorTransitionTicket!
    author.grid.collection.onReadVisible = {
        author.session.state.query.authorIdentifier = 10
        author.previousAuthorIdentifier = 10
        author.begin()
    }
    author.reveal()
    let second = author.cardTransitions.active
    checks["replacement during native rows"] = second != nil && second != first && author.authorTransitionTicket == second
        && author.cardTransitions.animations.isEmpty
    author.reveal()
    checks["replacement can reveal exactly once"] = author.authorTransitionTicket == nil
        && author.cardTransitions.animations == [1, 2]

    author.begin()
    let third = author.authorTransitionTicket!
    author.grid.collection.onReadVisible = {
        author.session.state.query.authorIdentifier = 11
        // The next state has published but rendering has not installed it.
    }
    author.reveal()
    checks["synchronous next author publication cannot animate old rows"] = author.cardTransitions.animations == [1, 2]
        && author.authorTransitionTicket == third
    author.previousAuthorIdentifier = 11
    author.session.state.items[0].metadata = 9
    author.reveal()
    checks["new pending artwork still cannot expose old cells"] = author.authorTransitionTicket == third
    author.projectedArtworks = author.session.state.items
    author.reveal()
    checks["accepted new artwork advertises current ticket"] = author.authorTransitionTicket == nil
        && author.cardTransitions.animations == [1, 2, 1, 2]

    let nested = AuthorProbe(); nested.grid.collection.window = true
    nested.grid.collection.nativeItems = [old]
    nested.cardTransitions.onCapture = {
        nested.cardTransitions.onCapture = nil
        nested.begin()
    }
    let shouldInstall = nested.begin()
    checks["capture cannot install superseded author ticket"] =
        !shouldInstall && nested.cardTransitions.active?.id == 2 && nested.authorTransitionTicket == nested.cardTransitions.active

    let preparing = AuthorProbe()
    preparing.grid.collection.nativeItems = [old, fresh]
    preparing.grid.collection.onReadVisible = { preparing.begin() }
    let shouldPrepare = preparing.begin()
    checks["prepare cannot install superseded author ticket"] =
        !shouldPrepare && preparing.cardTransitions.active?.id == 2
        && preparing.authorTransitionTicket == preparing.cardTransitions.active

    let unchanged = AuthorProbe()
    unchanged.session.state.items = rows
    unchanged.projectedItems = rows
    unchanged.projectedArtworks = rows
    unchanged.grid.items = rows
    unchanged.grid.collection.nativeItems = [old, fresh]
    unchanged.grid.collection.onReadVisible = { unchanged.reveal() }
    let shouldRender = unchanged.begin()
    checks["native card preparation does not reveal before render installs data"] =
        shouldRender && unchanged.cardTransitions.animations.isEmpty && unchanged.authorTransitionTicket != nil
    // Same author, new metadata and no new animation ticket. A live reload
    // must not make old artwork appear ready from inside a native row read.
    let update = AuthorProbe()
    update.grid.collection.window = true
    update.session.state.items = rows
    update.projectedItems = rows
    update.projectedArtworks = rows
    update.grid.items = rows
    update.grid.collection.nativeItems = [old, fresh]
    update.begin()
    let updating = update.authorTransitionTicket!
    update.grid.collection.onReadVisible = { update.session.state.items[1].metadata = 15 }
    update.reveal()
    checks["same-author metadata publication while querying still waits"] =
        update.authorTransitionTicket == updating && update.cardTransitions.animations.isEmpty

    update.projectedArtworks = update.session.state.items
    update.grid.collection.onReadVisible = { update.grid.items = [rows[0]] }
    update.reveal()
    checks["same-author native row replacement must not animate stale rows"] =
        update.authorTransitionTicket == updating && update.cardTransitions.animations.isEmpty
    update.grid.items = rows
    update.reveal()
    checks["matching metadata and native rows reveal even after two waits"] =
        update.authorTransitionTicket == nil && update.cardTransitions.animations == [1, 2]

    let replaced = AuthorProbe()
    replaced.session.state.items = rows
    replaced.projectedArtworks = rows
    replaced.projectedItems = rows
    replaced.grid.items = rows
    replaced.grid.collection.nativeItems = [old, fresh]
    replaced.begin()
    let stillMatching = replaced.authorTransitionTicket!
    replaced.grid.collection.onReadVisible = {
        let latest = [AuthorProbe.Row(reference: 3)]
        replaced.session.state.items = latest
        replaced.projectedArtworks = latest
        replaced.projectedItems = latest
        replaced.grid.items = latest
    }
    replaced.reveal()
    checks["same-author full installation cannot validate an obsolete native read"] =
        replaced.authorTransitionTicket == stillMatching && replaced.cardTransitions.animations.isEmpty
    replaced.grid.collection.nativeItems = [.init(3)]
    replaced.reveal()
    checks["full installation reveals only the replacement native rows"] =
        replaced.authorTransitionTicket == nil && replaced.cardTransitions.animations == [3]

    let same = AuthorProbe()
    same.session.state.items = rows
    same.projectedArtworks = rows
    same.projectedItems = rows
    same.grid.items = rows
    same.grid.collection.nativeItems = [old, fresh]
    same.begin()
    let independentlyAllocated = rows.map { AuthorProbe.Row(reference: $0.reference, metadata: $0.metadata) }
    precondition(!independentlyAllocated.span.isIdentical(to: rows.span))
    same.grid.collection.onReadVisible = {
        same.session.state.items = independentlyAllocated
        same.grid.items = independentlyAllocated
    }
    same.reveal()
    checks["equal replacement buffers retain the semantic reveal fallback"] =
        same.authorTransitionTicket == nil && same.cardTransitions.animations == [1, 2]
    checks["stable visible path needs only one native query after prepare"] = same.grid.collection.queries == 2

    let canceling = AuthorProbe()
    canceling.grid.collection.window = true
    canceling.begin()
    let canceled = canceling.authorTransitionTicket!
    canceling.cardTransitions.snapshot?.onRemove = { canceling.begin() }
    canceling.cancel(canceled)
    let preservedReplacement = canceling.cardTransitions.active
    checks["cancel teardown cannot erase the ticket installed by a nested begin"] =
        preservedReplacement != nil && preservedReplacement != canceled
        && canceling.authorTransitionTicket == preservedReplacement

    let reduced = AuthorProbe()
    reduced.animatesAuthorTransitions = false
    reduced.session.state.items = rows
    reduced.projectedItems = rows
    reduced.projectedArtworks = rows
    reduced.grid.items = rows
    reduced.grid.collection.nativeItems = [old, fresh]
    reduced.begin()
    let older = reduced.authorTransitionTicket!
    reduced.begin()
    let newer = reduced.authorTransitionTicket!
    reduced.cancel(older)
    checks["old timeout leaves a newer reduced-motion ticket intact"] =
        newer != older && reduced.authorTransitionTicket == newer && reduced.cardTransitions.active == newer
    reduced.reveal()
    checks["reduced motion consumes matching rows without adding animations"] =
        reduced.authorTransitionTicket == nil && reduced.cardTransitions.active == nil && reduced.cardTransitions.animations.isEmpty

    let failing = AuthorProbe()
    failing.projectedItems = rows
    failing.projectedArtworks = rows
    failing.session.state.items = rows
    failing.grid.items = rows
    failing.grid.collection.nativeItems = [old, fresh]
    failing.begin()
    let beforeError = failing.authorTransitionTicket!
    failing.grid.collection.onReadVisible = { failing.session.state.error = "offline" }
    failing.reveal()
    checks["native query must not reveal a newly failing author"] =
        failing.authorTransitionTicket == beforeError && failing.cardTransitions.animations.isEmpty
    return checks
}

enum LocalGridRouteLifecycle {
    static func singleRoute(_ reducedMotion: Bool, _ coldOnline: Bool) -> [String: Bool] {
        let shell = DetailRouteProbe(), sidebar = RouteSidebarProbe(), grid = WallpaperLibraryGridController(1)
        let workshopGrid = NSCollectionView(4), workshop = NSViewController(workshopGrid)
        let a = NSCollectionViewItem(10), b = NSCollectionViewItem(20), online = NSCollectionViewItem(30)
        grid.collection.nativeItems = [a]
        shell.present(grid)
        if !coldOnline { workshopGrid.nativeItems = [online] }
        shell.reducesMotion = reducedMotion
        grid.reducesMotion = reducedMotion
        var finishes = 0
        grid.onPageTransitionFinished = { finishes += 1 }
        sidebar.workspace.presentation.onChange = { page in
            switch page {
            case .playlist:
                if shell.hostedController === grid { grid.transitionPage { grid.flip(); grid.collection.nativeItems = [b] } }
                else { grid.flip(); grid.collection.nativeItems = [b]; shell.present(grid) }
            case .workshop: shell.present(workshop, online: true)
            case .downloads:
                grid.collection.nativeItems = [a]; grid.flip(); shell.present(grid)
            default: break
            }
        }
        grid.isAnimatingChanges = true
        let start = grid.appliedUpdateGeneration
        sidebar.click(.playlist)
        let receipt = grid.pageTransitionUpdate!
        let returned = { grid.complete(ticket: receipt.ticket, start: start, timedOut: true) }
        let oldGridSnapshot = grid.cardTransitionController.snapshot
        var detachedBeforeSnapshotTeardown = false
        oldGridSnapshot?.onRemove = { detachedBeforeSnapshotTeardown = !grid.isPageTransitioning }
        sidebar.click(.workshop)
        let onlineTicket = shell.transitionTicket
        let crossRouteSnapshotBeforeMount = !reducedMotion && grid.cardTransitionController.snapshot?.superview === shell.view
        let canceled = !grid.isPageTransitioning && grid.pageTransitionUpdate == nil && receipt.deadline.isCancelled
        let visibleCalls = grid.collection.queries
        let headerCalls = grid.headerAnimations
        grid.finishNative()
        returned()
        var checks = ["detail-captures-outgoing-grid-with-original-online-timing": reducedMotion ||
                        crossRouteSnapshotBeforeMount && grid.cardTransitionController.policy.durationOut == 0.12
                        && grid.cardTransitionController.policy.durationIn == 0.16,
                      "shared-snapshot-teardown-observes-local-receipt-already-revoked": detachedBeforeSnapshotTeardown,
                      "detach-retires-local-receipt-before-online-mount": canceled,
                      "old-local-batch-and-watchdog-cannot-finish-hidden-route":
                        finishes == 0 && grid.collection.queries == visibleCalls && grid.headerAnimations == headerCalls,
                      "late-local-receipt-does-not-cancel-online-owner": shell.hostedController === workshop && shell.transitionTicket == onlineTicket
                        && (coldOnline && !reducedMotion ? onlineTicket != nil : onlineTicket == nil)]
        if coldOnline && !reducedMotion {
            workshopGrid.nativeItems = [online]
            shell.displayHost()
            checks["cold-workshop-still-reveals-own-cards"] = shell.transitionTicket == nil && grid.cardTransitionController.animations.last == 30
        }
        sidebar.click(.downloads)
        returned()
        checks["return-to-original-grid-does-not-revive-departed-completion"] =
            shell.hostedController === grid && shell.children.count == 1 && shell.children.first === grid && !grid.isPageTransitioning && finishes == 0
        sidebar.click(.playlist)
        let fresh = grid.pageTransitionUpdate!
        grid.complete(ticket: fresh.ticket, start: grid.appliedUpdateGeneration - 1)
        checks["on-screen-local-route-still-publishes-one-completion"] =
            !grid.isPageTransitioning && finishes == 1 && grid.headerAnimations == (reducedMotion ? 0 : 1)
        return checks
    }

    static func nativeReadReentry() -> [String: Bool] {
        let shell = DetailRouteProbe(), grid = WallpaperLibraryGridController(2)
        let workshop = NSViewController(NSCollectionView(7))
        grid.collection.nativeItems = [NSCollectionViewItem(10)]
        shell.present(grid)
        var finished = 0
        grid.onPageTransitionFinished = { finished += 1 }
        grid.transitionPage { grid.flip() }
        let receipt = grid.pageTransitionUpdate!
        grid.collection.onReadVisible = { [weak shell, weak workshop] in
            if let workshop { shell?.present(workshop, online: true) }
        }
        grid.complete(ticket: receipt.ticket, start: 0)
        return ["native-visibility-can-leave-and-not-finish-old-header-or-route":
            grid.headerAnimations == 0 && finished == 0 && shell.hostedController === workshop && shell.transitionTicket != nil]
    }

    static func timeoutWithoutDetachment() -> [String: Bool] {
        let host = DetailRouteProbe(), grid = WallpaperLibraryGridController(80)
        grid.collection.nativeItems = [NSCollectionViewItem(190)]
        host.present(grid)
        var finishes = 0
        grid.onPageTransitionFinished = { finishes += 1 }
        grid.isAnimatingChanges = true
        grid.transitionPage { grid.flip() }
        let ticket = grid.pageTransitionUpdate!.ticket
        grid.complete(ticket: ticket, start: 0)
        let waits = grid.isPageTransitioning && finishes == 0
        grid.complete(ticket: ticket, start: 0, timedOut: true)
        grid.complete(ticket: ticket, start: 0, timedOut: true)
        return ["watchdog-still-completes-the-mounted-local-page-once": waits && !grid.isPageTransitioning && finishes == 1
            && grid.pageTransitionUpdate == nil && host.hostedController === grid && grid.headerAnimations == 0]
    }

    static func staleTimeoutCannotClearNewLocalRoute() -> [String: Bool] {
        let host = DetailRouteProbe(), grid = WallpaperLibraryGridController(81)
        grid.collection.nativeItems = [NSCollectionViewItem(191)]
        host.present(grid)
        var finishes = 0
        grid.onPageTransitionFinished = { finishes += 1 }
        grid.isAnimatingChanges = true
        grid.transitionPage { grid.flip() }
        let first = grid.pageTransitionUpdate!.ticket
        grid.cardTransitionController.onCancel = { [weak grid] in
            guard let grid else { return }
            grid.transitionPage { grid.flip() }
        }
        grid.complete(ticket: first, start: 0, timedOut: true)
        let newest = grid.pageTransitionUpdate?.ticket
        let newerWasPreserved = newest != nil && newest != first && finishes == 0 && grid.isPageTransitioning
        if let newest { grid.finishNative(); grid.complete(ticket: newest, start: 1) }
        return ["old-cancel-cannot-complete-a-synchronously-installed-local-route":
            newerWasPreserved && finishes == 1 && !grid.isPageTransitioning && grid.headerAnimations == 1]
    }

    static func synchronousMountReturnsWithLatestReceipt() -> [String: Bool] {
        let shell = DetailRouteProbe(), grid = WallpaperLibraryGridController(9), online = NSViewController(NSCollectionView(8))
        grid.collection.nativeItems = [NSCollectionViewItem(1)]
        shell.present(grid)
        grid.isAnimatingChanges = true
        var finishes = 0
        grid.onPageTransitionFinished = { finishes += 1 }
        grid.transitionPage { grid.flip() }
        let departed = grid.pageTransitionUpdate!
        online.view.onMount = { [weak shell, weak grid] in
            guard let shell, let grid else { return }
            shell.present(grid)
        }
        shell.present(online, online: true)
        let kept = shell.hostedController === grid && shell.children.count == 1 && grid.parent === shell
            && online.parent == nil && shell.transitionTicket == nil && !grid.isPageTransitioning
        grid.transitionPage { grid.flip() }
        let newest = grid.pageTransitionUpdate!.ticket
        let count = grid.headerAnimations
        grid.complete(ticket: departed.ticket, start: 0, timedOut: true)
        let oldCannotTouchNew = grid.pageTransitionUpdate?.ticket == newest && finishes == 0 && grid.headerAnimations == count
        grid.finishNative(); grid.complete(ticket: newest, start: 1)
        return ["synchronous-online-mount-return-retires-old-but-keeps-new-local-receipt":
                    kept && oldCannotTouchNew && finishes == 1 && shell.hostedController === grid]
    }

    static func nativePreparationCanReplaceRoute() -> [String: Bool] {
        func attempt(_ source: Int) -> Bool {
            let host = DetailRouteProbe(), grid = WallpaperLibraryGridController(60)
            let onlineGrid = NSCollectionView(61), workshop = NSViewController(onlineGrid)
            grid.collection.nativeItems = [NSCollectionViewItem(200)]
            host.present(grid)
            var updates = 0
            var finishes = 0
            grid.onPageTransitionFinished = { finishes += 1 }
            let depart: () -> Void = { [weak host, weak workshop] in
                if let workshop { host?.present(workshop, online: true) }
            }
            if source == 0 {
                grid.onHeaderCapture = depart
            } else if source == 1 {
                grid.cardTransitionController.onCapture = { [weak grid] in
                    grid?.cardTransitionController.onCapture = nil
                    depart()
                }
            } else {
                grid.collection.onReadVisible = depart
            }
            grid.transitionPage { updates += 1; grid.flip() }
            let newest = host.transitionTicket
            let present = host.hostedController === workshop && newest != nil
                && newest == host.currentTransitionController.active
            let oldRetired = grid.pageTransitionUpdate == nil && !grid.isPageTransitioning
                && grid.view.subviews.allSatisfy { $0.id != -50 }
            onlineGrid.nativeItems = [NSCollectionViewItem(201)]; host.displayHost()
            return present && oldRetired && updates == 0 && finishes == 0 && host.transitionTicket == nil
                && grid.cardTransitionController.animations.last == 201
        }
        return ["header-capture", "card-capture", "visible-prepare"].enumerated().reduce(into: [:]) { checks, row in
            checks[row.element] = attempt(row.offset)
        }
    }

    static func compositionPresentationTail() -> [String: Bool] {
        let host = DetailRouteProbe(), grid = WallpaperLibraryGridController(65)
        let visiting = NSViewController(NSCollectionView(66))
        let scope = LocalGridCompositionTail(host, grid)
        grid.collection.nativeItems = [NSCollectionViewItem(250)]
        host.present(grid)
        scope.workspace.presentation.page = .playlist
        grid.onHeaderCapture = { [weak host, weak visiting, weak scope] in
            guard let host, let visiting, let scope else { return }
            scope.workspace.presentation.page = .workshop
            host.present(visiting, online: true)
        }
        scope.render(.init(page: .playlist), entering: true)
        let obsoleteCannotRestoreGrid = scope.selectionOrTintWrites == 0 && scope.localUpdates == 0
            && host.hostedController === visiting
        grid.onHeaderCapture = nil

        // A picker-driven page value may change immediately, while Combine
        // schedules its own later App render on the main queue.
        scope.workspace.presentation.page = .downloads
        scope.duringUpdate = { [weak scope] in scope?.workspace.presentation.page = .workshop }
        scope.render(.init(page: .downloads), entering: true)
        let noStaleMount = scope.selectionOrTintWrites == 0 && scope.localUpdates == 1
            && host.hostedController === visiting
        scope.duringUpdate = nil
        scope.workspace.presentation.page = .downloads
        grid.view.onMount = { [weak host, weak visiting, weak scope] in
            guard let host, let visiting, let scope else { return }
            scope.workspace.presentation.page = .workshop
            host.present(visiting, online: true)
        }
        scope.render(.init(page: .downloads), entering: true)
        let noStaleFeedback = scope.selectionOrTintWrites == 0 && scope.localUpdates == 2 && host.hostedController === visiting
        grid.view.onMount = nil
        // Untainted operation for the equal-output control, not an aggregate
        // whose result depends on how many earlier stale side effects ran.
        let oldFeedback = scope.selectionOrTintWrites, oldUpdates = scope.localUpdates
        scope.workspace.presentation.page = .downloads
        scope.render(.init(page: .downloads), entering: true)
        return ["aborted-native-preparation-cannot-remount-grid-or-publish-tint": obsoleteCannotRestoreGrid,
                "unmounted-changed-local-page-cannot-override-current-page": noStaleMount,
                "native-mount-supersession-cannot-publish-old-selection-or-tint": noStaleFeedback,
                "accepted-local-detail-still-mounts-and-updates-feedback": scope.selectionOrTintWrites == oldFeedback + 1
                    && scope.localUpdates == oldUpdates + 1 && host.hostedController === grid]
    }

    static func checks() -> [String: [String: Bool]] {
        ["cold": singleRoute(false, true), "warm": singleRoute(false, false), "reduce": singleRoute(true, true),
         "native": nativeReadReentry(), "timeout": timeoutWithoutDetachment(),
         "newTimeout": staleTimeoutCannotClearNewLocalRoute(), "syncReturn": synchronousMountReturnsWithLatestReceipt(),
         "front": nativePreparationCanReplaceRoute(), "composition": compositionPresentationTail()]
    }
}

final class LocalGridCompositionTail {
    struct State { let page: RoutePage }
    struct Workspace { let presentation = RouteSelection() }
    let workspace = Workspace()
    let detail: DetailRouteProbe
    let grid: WallpaperLibraryGridController
    var duringUpdate: (() -> Void)?
    var localUpdates = 0
    var selectionOrTintWrites = 0
    init(_ detail: DetailRouteProbe, _ grid: WallpaperLibraryGridController) {
        self.detail = detail; self.grid = grid
    }
    func render(_ state: State, entering: Bool) {
        let updateHeaderAndGrid = { [self] in localUpdates += 1; grid.flip(); duringUpdate?() }
        // ACTUAL_LOCAL_PRESENTATION_TAIL
        selectionOrTintWrites += 1
    }
}
