// Actual reveal/commit methods and Steam bindings are filled in by the runner.
// Collection/view and input models are recording leaves, not AppKit emulation.
import Foundation

#if canImport(Combine)
import Combine
#else
// Use real DispatchQueue delivery with the willSet/current-value semantics of
// the few publisher operations used by this fixture.
struct AnyCancellable: Hashable {
    let id = UUID()
    func store(in subscriptions: inout Set<Self>) { subscriptions.insert(self) }
}
struct AnyPublisher<Value, Failure: Error> {
    let subscribe: (@escaping (Value) -> Void) -> Void
    func map<Mapped>(_ map: @escaping (Value) -> Mapped) -> AnyPublisher<Mapped, Failure> {
        .init { downstream in subscribe { downstream(map($0)) } }
    }
    func eraseToAnyPublisher() -> Self { self }
    func receive(on queue: DispatchQueue) -> Self {
        .init { downstream in subscribe { value in queue.async { downstream(value) } } }
    }
    func sink(_ downstream: @escaping (Value) -> Void) -> AnyCancellable {
        subscribe(downstream)
        return AnyCancellable()
    }
}
enum Publishers {
    static func MergeMany<Value, Failure>(_ sources: [AnyPublisher<Value, Failure>]) -> AnyPublisher<Value, Failure> {
        .init { downstream in sources.forEach { $0.subscribe(downstream) } }
    }
}
@propertyWrapper final class Published<Value> {
    private var listeners: [(Value) -> Void] = []
    var wrappedValue: Value { willSet { for listener in listeners { listener(newValue) } } }
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    var projectedValue: AnyPublisher<Value, Never> {
        .init { [weak self] listener in
            guard let self else { return }
            listeners.append(listener)
            listener(wrappedValue)
        }
    }
}
#endif

#if os(Linux)
extension String {
    init(localized: String) { self = localized }
}
#endif

class NSView: Hashable {
    let id: Int
    weak var parent: NSView?
    var window: Bool?
    var subviews: [NSView] = []
    var isHidden = false
    var alphaValue = 1.0
    var translatesAutoresizingMaskIntoConstraints = true
    var superview: NSView? { parent }
    let leadingAnchor = Anchor(), trailingAnchor = Anchor(), topAnchor = Anchor(), bottomAnchor = Anchor()
    var onMount: (() -> Void)?
    var onRemove: (() -> Void)?
    var onLayout: (() -> Void)?
    struct Anchor { func constraint(equalTo _: Self) -> NSLayoutConstraint { .init() } }
    enum Order { case below }
    func addSubview(_ child: NSView) { addSubview(child, positioned: .below, relativeTo: nil) }
    func addSubview(_ child: NSView, positioned _: Order, relativeTo other: NSView?) {
        child.removeFromSuperview()
        subviews.insert(child, at: other.flatMap { view in subviews.firstIndex { $0 === view } } ?? subviews.count)
        child.parent = self
        child.setWindow(window)
        child.onMount?()
    }
    private func setWindow(_ value: Bool?) {
        window = value
        subviews.forEach { $0.setWindow(value) }
    }
    func removeFromSuperview() {
        parent?.subviews.removeAll { $0 === self }
        parent = nil
        setWindow(nil)
        let callback = onRemove; onRemove = nil; callback?()
    }
    func layoutSubtreeIfNeeded() { onLayout?() }
    init(_ id: Int) { self.id = id }
    nonisolated static func == (lhs: NSView, rhs: NSView) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    func isDescendant(of root: NSView) -> Bool { parent.map { $0 === root || $0.isDescendant(of: root) } ?? false }
}
struct NSLayoutConstraint { static func activate(_: [Self]) {} }
final class NSCollectionViewItem {
    private let card: NSView
    var onLoadView: (() -> Void)?
    var view: NSView {
        let callback = onLoadView; onLoadView = nil; callback?()
        return card
    }
    init(_ id: Int) { card = NSView(id) }
}
final class NSCollectionView: NSView {
    var nativeItems: [NSCollectionViewItem] = []
    var queries = 0
    var onReadVisible: (() -> Void)?
    func visibleItems() -> [NSCollectionViewItem] {
        queries += 1
        let callback = onReadVisible; onReadVisible = nil; callback?()
        return nativeItems
    }
}
final class GridCardTransitionController {
    struct Ticket: Equatable { let id: UInt64; var raw: UInt64 { id }; init(id: UInt64) { self.id = id }; init(raw: UInt64) { id = raw } }
    enum Intent { case firstLoad, routeChange }
    struct Policy {
        var animated = true
        var snapshotOutgoing = true
        var resolved: Self { self }
        var durationOut = 0.16
        var durationIn = 0.2
        static func online(animated: Bool) -> Self { .init(animated: animated, durationOut: 0.12, durationIn: 0.16) }
    }
    struct Prepared {
        var allObjects: [NSView] = []
        func contains(_ card: NSView) -> Bool { allObjects.contains(card) }
        mutating func add(_ card: NSView) { allObjects.append(card) }
        mutating func removeAllObjects() { allObjects.removeAll() }
    }
    var active: Ticket?
    var nextTicket: UInt64 = 0
    var snapshot: NSView?
    var traces: ((String) -> Void)?
    var onCapture: (() -> Void)?
    var onCancel: (() -> Void)?
    // ACTUAL_TRANSITION_BEGIN
    private func captureSnapshot(from collection: NSCollectionView, in host: NSView, for ticket: Ticket) {
        guard collection.window != nil else { return }
        traces?("snapshot:\(collection.id)")
        let overlay = NSView(-100)
        host.addSubview(overlay)
        guard active == ticket else { overlay.removeFromSuperview(); return }
        snapshot = overlay
        onCapture?()
    }
    // ACTUAL_TRANSITION_PREPARE_VISIBLE
    // ACTUAL_TRANSITION_CANCEL_ALL
    // ACTUAL_TRANSITION_PREPARE_ITEM
    // ACTUAL_TRANSITION_PREPARE_SCOPED
    // ACTUAL_TRANSITION_RETIRE
    var cleanup: DispatchWorkItem?
    // ACTUAL_TRANSITION_CLEAR
    private func restorePrepared() {
        for card in prepared.allObjects { restore(card) }
        prepared.removeAllObjects()
    }
    // ACTUAL_MOUNT_INCOMING
    var policy = Policy()
    var prepared = Prepared()
    var animations: [Int] = []
    var restorations: [Int] = []
    var cancellations: [Int] = []
    func prepare(_ card: NSView) { prepared.add(card) }
    func addIncomingAnimation(to card: NSView) { animations.append(card.id) }
    func restore(_ card: NSView) { restorations.append(card.id) }
    func cancel(_ ticket: Ticket) {
        guard active == ticket else { return }
        cancellations.append(Int(ticket.id))
        cancelAll()
        let callback = onCancel; onCancel = nil; callback?()
    }
    // ACTUAL_COMMIT
}

final class ShellProbe {
    struct Hosted { let view: NSView }
    let currentTransitionController = GridCardTransitionController()
    var contentRevealGeneration = 0
    var transitionTicket: GridCardTransitionController.Ticket?
    var shouldAnimateIncoming = true
    var hostedController: Hosted?
    var pendingDisplayedItems: [NSCollectionViewItem] = []
    var pendingCollection: NSCollectionView?
    var pendingCommitScheduled = false
    var contentRevealTimer: Timer?
    var discover: NSCollectionView?
    var hostDiscoveries = 0
    func firstCollection(in root: NSView) -> NSCollectionView? { hostDiscoveries += 1; return discover }
    func check() { commitIncomingCardsIfReadyFromHostDisplay() }
    // ACTUAL_SHELL_METHODS
}

final class AuthorProbe {
    struct Row: Equatable { let reference: Int; var metadata: Int = 0 }
    typealias OnlineImageArtwork = Row
    typealias WallpaperContentItem = Row
    struct Query { var authorIdentifier: Int? }
    struct State { var error: String?; var query = Query(authorIdentifier: 9); var items: [Row] = [] }
    struct Session { var state = State() }
    struct Grid { var items: [Row] = []; let collection = NSCollectionView(-1) }
    let cardTransitions = GridCardTransitionController()
    let view = NSView(154)
    var animatesAuthorTransitions = true
    // ACTUAL_AUTHOR_ROUTE_FIELDS
    // ACTUAL_AUTHOR_ROUTE_METHODS
    // ACTUAL_AUTHOR_BEGIN_ENTRY
    // ACTUAL_AUTHOR_CANCEL_ENTRY
    var authorTransitionTicket: GridCardTransitionController.Ticket?
    var previousAuthorIdentifier: Int? = 9
    var session = Session()
    var projectedItems: [Row] = []
    var projectedArtworks: [Row] = []
    var grid = Grid()
    func reveal() { revealAuthorGridIfReady() }
    // ACTUAL_AUTHOR_REVEAL
}

final class SteamServiceStub {
    enum Load: Equatable { case idle, loading, loaded, failed(String) }
    struct Option { var displayName: String }
    final class Auth {
        @Published var steamId: String?
        var isOnline: Bool { steamId != nil }
    }
    let steamAuth = Auth()
    @Published var displayedBrowserItems: [Int] = []
    @Published var browserState = Load.idle
    @Published var isRefreshingBrowserFeed = false
    @Published var isLoadingMoreBrowserItems = false
    @Published var hasMoreBrowserItems = true
    @Published var browserContentMode = Option(displayName: "popular")
    @Published var browserQuery = ""
    @Published var source = Option(displayName: "featured")
    @Published var currentPageTitle = ""
    @Published var isBrowsingAuthorWorkshop = false
    @Published var activeAuthorWorkshopName: String?
    var browseHasRows = false
    var shouldUseSteamKitPersonal: Bool { source.displayName == "subscriptions" && !isBrowsingAuthorWorkshop }
    var browserItems: [Int] { browseHasRows ? [1] : [] }
    var hasVisibleBrowserItems: Bool { !displayedBrowserItems.isEmpty }
}
final class SteamProbe {
    enum ContentState: Equatable { case loading(String), error(String), empty(symbolName: String, message: String), grid }
    let service = SteamServiceStub()
    var cancellables = Set<AnyCancellable>()
    var contentSyncPending = false
    var reads = 0
    var states: [ContentState] = []
    func syncContent() {
        reads += 1
        let state = contentState()
        if state != states.last { states.append(state) }
    }
    func bind() {
        // ACTUAL_STEAM_BINDINGS
    }
    // ACTUAL_STEAM_METHODS
}

@main struct GridRevealWorkHarness {
    static func main() {
        let t1 = GridCardTransitionController.Ticket(id: 1), t2 = GridCardTransitionController.Ticket(id: 2)
        let item1 = NSCollectionViewItem(10), item2 = NSCollectionViewItem(20), outgoing = NSCollectionViewItem(30)
        var checks: [String] = []
        var work: [String: Int] = [:]
        func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
            guard condition() else { fatalError(label) }
            precondition(!checks.contains(label)); checks.append(label)
        }
        // The original and current production actions run the same behavior checks.
        let host = ShellProbe(), collection = NSCollectionView(-1), child = NSView(-2)
        collection.parent = child
        host.hostedController = .init(view: child)
        host.discover = collection
        host.transitionTicket = t1
        host.currentTransitionController.active = t1
        host.check()
        expect(collection.queries == 0 && host.transitionTicket == t1, "window not mounted does not reveal")
        child.window = true
        let otherCollection = NSCollectionView(-3)
        otherCollection.nativeItems = [item1]
        host.pendingCollection = otherCollection
        host.check()
        expect(otherCollection.queries == 0 && host.transitionTicket == t1, "foreign collection does not reveal")
        host.pendingCollection = collection
        host.check()
        expect(collection.queries == 1 && host.transitionTicket == t1, "empty native snapshot holds ticket")

        collection.nativeItems = [item1]
        host.pendingDisplayedItems = [item2, item1, item2]
        host.pendingCommitScheduled = true
        let shell = host.currentTransitionController
        shell.prepare(outgoing.view)
        let beforeShell = collection.queries
        host.check()
        work["shellVisibleQueries"] = collection.queries - beforeShell
        expect(shell.animations == [10, 20] && shell.restorations == [30], "visible order then distinct willDisplay, restore outgoing")
        expect(host.transitionTicket == nil && shell.active == nil && host.pendingCollection == nil && !host.pendingCommitScheduled, "clear exactly the completed handoff")
        expect(shell.prepared.allObjects.isEmpty, "consumed preparation")

        host.transitionTicket = t1
        shell.active = t2
        host.check()
        expect(host.transitionTicket == nil && shell.active == t2 && shell.animations == [10, 20], "stale local ticket clears without touching other transition")

        host.transitionTicket = t2
        host.shouldAnimateIncoming = false
        let beforeMotion = collection.queries
        host.check()
        expect(collection.queries == beforeMotion && shell.cancellations == [2] && shell.active == nil, "reduced motion does not touch visibility")

        host.shouldAnimateIncoming = true
        host.transitionTicket = t2
        shell.active = t2
        host.pendingCollection = collection
        host.pendingDisplayedItems = [item2]
        collection.nativeItems = []
        let beforeObserved = collection.queries
        host.check()
        work["shellObservedQueries"] = collection.queries - beforeObserved
        expect(shell.animations == [10, 20, 20] && host.transitionTicket == nil, "same collection delegate-only first card reveals")

        let routes = routeChecks()
        for (label, result) in routes.checks.sorted(by: { $0.key < $1.key }) { expect(result, label) }
        work.merge(routes.work) { old, _ in old }

        let author = AuthorProbe()
        let rows = [AuthorProbe.Row(reference: 1), .init(reference: 2)]
        author.authorTransitionTicket = t1
        author.cardTransitions.active = t1
        author.session.state.items = rows
        author.projectedItems = rows
        author.projectedArtworks = rows
        author.grid.items = [.init(reference: 2)]
        author.grid.collection.nativeItems = [item1]
        author.reveal()
        expect(author.grid.collection.queries == 0 && author.authorTransitionTicket == t1, "deferred native snapshot must not reveal outgoing identity")
        author.grid.items = [.init(reference: 1, metadata: 4), rows[1]]
        author.session.state.query.authorIdentifier = 8
        author.reveal()
        author.session.state.query.authorIdentifier = 9
        author.session.state.error = "offline"
        author.reveal()
        author.session.state.error = nil
        author.session.state.items[0].metadata = 8
        author.reveal()
        expect(author.grid.collection.queries == 0 && author.authorTransitionTicket == t1, "stale author, error, stale artwork metadata reject")
        author.session.state.items = rows
        author.grid.collection.nativeItems = []
        author.reveal()
        expect(author.grid.collection.queries == 1 && author.authorTransitionTicket == t1, "native author layout must be ready")
        author.grid.collection.nativeItems = [item1, item2]
        let beforeAuthor = author.grid.collection.queries
        author.reveal()
        work["authorVisibleQueries"] = author.grid.collection.queries - beforeAuthor
        expect(author.authorTransitionTicket == nil && author.cardTransitions.animations == [10, 20], "equal ordered IDs in detached buffer permit reveal once")

        let direct = GridCardTransitionController()
        let beforeDirect = collection.queries
        direct.active = t2
        // ACTUAL_DIRECT_STALE
        direct.policy.animated = false
        // ACTUAL_DIRECT_DISABLED
        expect(collection.queries == beforeDirect && direct.active == nil && direct.animations.isEmpty, "direct callers preserve lazy inactive and reduced motion path")

        let steam = SteamProbe()
        func drain() {
            var ended = false
            DispatchQueue.main.async { ended = true }
            while !ended { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        }
        steam.bind()
        expect(steam.reads == 0, "steam bindings do not synchronously read willSet state")
        drain()
        work["steamInitialContentReads"] = steam.reads
        expect(steam.states.count == 1, "one initial presentation")
        let startRead = steam.reads
        steam.service.source = .init(displayName: "subscriptions")
        steam.service.browserContentMode = .init(displayName: "latest")
        steam.service.browserState = .loading
        steam.service.browserQuery = "example"
        steam.service.isBrowsingAuthorWorkshop = true
        steam.service.activeAuthorWorkshopName = "Destination"
        steam.service.currentPageTitle = "Unused title"
        steam.service.isRefreshingBrowserFeed = true
        steam.service.isLoadingMoreBrowserItems = true
        steam.service.hasMoreBrowserItems = false
        steam.service.displayedBrowserItems = [1, 2]
        steam.service.browserState = .loaded
        expect(steam.reads == startRead, "steam queue reads only after all values commit")
        drain()
        work["steamNavigationContentReads"] = steam.reads - startRead
        expect(steam.states.count == 2 && steam.states.last == .grid, "author destination displays directly, not an intermediate overlay")
        var next = steam.reads
        steam.service.currentPageTitle = "Toolbar only"; steam.service.isRefreshingBrowserFeed = false
        steam.service.isLoadingMoreBrowserItems = false
        drain()
        work["steamOtherOwnerContentReads"] = steam.reads - next
        expect(steam.states.count == 2, "footer, pulldown and toolbar cannot alter outer content")

        steam.service.isBrowsingAuthorWorkshop = false
        steam.service.displayedBrowserItems = []
        drain()
        let signedOut = steam.states.last
        guard case let .empty(symbol, message)? = signedOut else { fatalError("personal login empty view") }
        expect(symbol == "person.crop.circle" && message.contains("Sign in to Steam"), "account guidance from current signed-out identity")
        next = steam.reads
        steam.service.steamAuth.steamId = "public-fixture"
        drain()
        expect(steam.reads == next + 1 && steam.states.last != signedOut, "account change updates outer feedback without feed changes")
        steam.service.browserState = .failed("offline")
        drain()
        expect(steam.states.last == .error("offline"), "terminal error not dropped by coalescing")
        steam.service.browserState = .loaded; steam.service.hasMoreBrowserItems = true
        drain()
        expect(steam.states.last == .grid, "empty first page may still have further results")

        let report = try! JSONSerialization.data(withJSONObject: ["checks": checks, "work": work,
            "steamRouteReceipts": steamRouteReceiptChecks(), "onlineRouteReceipts": onlineAuthorRouteChecks(),
            "localGridRouteLifecycle": LocalGridRouteLifecycle.checks()], options: [.sortedKeys])
        print(String(decoding: report, as: UTF8.self))
    }
}
