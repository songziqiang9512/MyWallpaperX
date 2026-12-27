import AppKit
import Foundation
import Combine

// Thumbnail networking is outside the request being exercised here.
@MainActor final class SteamWorkshopPreviewRequestCoordinator {
    static let shared = SteamWorkshopPreviewRequestCoordinator()
    func resetFailureState(for url: URL) {}
}
@MainActor func steamWorkshopInvalidatePreview(_ url: URL) {}

// Only external leaves (disk publication, Shell and preview networking) are
// inert. Tests compile the production query, conversion, refresh and routing.
@MainActor final class SteamWorkshopService {
    // ACTUAL_WINDOW_NAVIGATION_CHANNEL
    enum Constants { static let detailBase = "https://steamcommunity.com/sharedfiles/filedetails/" }
    let steamWorkshopQueryClient: SteamWorkshopQueryClient
    let steamKitBrowseStore: SteamKitBrowseStore
    var browserItems: [SteamWorkshopBrowserItem] = [] { didSet { updateDisplayedBrowserItems() } }
    var displayedBrowserItems: [SteamWorkshopBrowserItem] = []
    var browserContentMode = SteamWorkshopBrowserContentMode.video
    var facetFilters = SteamWorkshopBrowseFacetFilters.none
    var source = SteamWorkshopSource.featured
    var shouldUseSteamKitPersonal: Bool { source.isPersonal && !browseContext.isAuthorWorkshop }
    var usesSteamKitPersonalFeed: Bool { shouldUseSteamKitPersonal && Self.workshopItemIDSearchID(from: browserQuery) == nil }
    var trendingWindow = SteamWorkshopTrendingWindow.week
    var discoverySearchOrder = SteamWorkshopSearchOrder()
    var personalSort = SteamWorkshopPersonalSort.subscriptionDate
    var browserState = SteamWorkshopBrowserLoadState.loaded
    var browseContext = SteamWorkshopBrowseContext.discovery
    var isBrowsingAuthorWorkshop: Bool { browseContext.isAuthorWorkshop }
    var activeAuthorWorkshopName: String? {
        if case let .authorWorkshop(name, _) = browseContext { return name }
        return nil
    }
    var hasVisibleBrowserItems: Bool { !displayedBrowserItems.isEmpty }
    var retainedBrowseSections: [SteamWorkshopBrowseSection: SteamWorkshopDiscoveryBrowseSnapshot] = [:]
    var browserQuery = "", currentPageTitle = "", statusMessage = ""
    var currentWorkshopItemID: String?
    var selectedBrowserItem: SteamWorkshopBrowserItem?
    var selectedDownloadInspectorItem: SteamWorkshopBrowserItem?
    var selectedDownloadDetailItem: SteamWorkshopBrowserItem?
    var selectedBrowserItemError: String?, selectedDownloadDetailError: String?
    var authorAvatarAttemptedIDs: Set<String> = []
    func cancelSelectedAuthorAvatar() {}
    var isRefreshingSelectedBrowserItem = false, isRefreshingSelectedDownloadDetailItem = false
    var selectedItemDetailTask: Task<Void, Never>?, browserFetchTask: Task<Void, Never>?
    var inFlightDetailItemID: String?
    var navigationVersion = 0
    var authorReturnContext: SteamWorkshopAuthorReturnContext?
    var authorOriginOffset: CGFloat? {
        guard case let .snapshot(snapshot)? = authorReturnContext?.browse else { return nil }
        return snapshot.scrollOffsetY
    }
    var suppressAutomaticBrowseNavigation = false
    var currentBrowserScrollOffsetY: CGFloat = 0
    var pendingBrowserScrollRestoreOffset: CGFloat?
    var hasMoreBrowserItems = false, isLoadingMoreBrowserItems = false, isRefreshingBrowserFeed = false
    var browserLoadMoreFailureMessage: String?
    var browserLoadMoreRetryAfter = Date.distantPast
    var consecutiveEmptyLoadMorePages = 0
    var fetches = 0, focusRequests = 0, publications = 0, continuationRequests = 0
    var savedItem: Data?
    var previewReloadToken = 0
    final class Auth {
        var isOnline = true
        @Published var steamId: String? = "account"
    }
    var cancellables = Set<AnyCancellable>()
    var isBrowsePanelOpen = true
    var intentRefreshes = 0
    func refreshDownloadIntentProjection() { intentRefreshes += 1 }
    func processNextQueuedDownloadIfPossible() {}
    var steamAuth = Auth()
    lazy var steamSubscriptions = SteamWorkshopSubscriptionStore(
        identity: { 1 }, read: { _ in false }, write: { _, _ in })
    enum Status { case ready }
    struct Record {
        var id = "3221354414"
        let status = Status.ready
        let folderURL = URL(fileURLWithPath: "/isolated")
        var browserItem: SteamWorkshopBrowserItem?
        var displayItem: SteamWorkshopBrowserItem? { browserItem }
    }
    var downloads: [Record] = []
    var records: [String: Record] = [:] { didSet { downloads = Array(records.values) } }
    init(_ query: SteamWorkshopQueryClient) {
        steamWorkshopQueryClient = query
        steamKitBrowseStore = SteamKitBrowseStore(queryClient: query)
    }
    func latestDownloadRecord(for id: String) -> Record? { downloads.first { $0.id == id } }
    func persistDownloadMetadata(item: SteamWorkshopBrowserItem, id: String, targetURL: URL, fetchedAt: Date = Date()) {
        metadata[id] = Snapshot(fetchedAt: fetchedAt, item: item, commit: metadata[id]?.commit)
        publications += 1
        savedItem = try! JSONEncoder().encode(item)
    }
    func reloadInstalledItems() {}
    struct Snapshot { let fetchedAt: Date; let item: SteamWorkshopBrowserItem; var commit: Bool? = true }
    var metadata: [String: Snapshot] = [:]
    func loadManagedDownloadSnapshots(requireComplete: Bool, matchingItemID: String, includeLegacy: Bool) throws -> [String: Snapshot] {
        guard let snapshot = metadata[matchingItemID], includeLegacy || snapshot.commit != nil else { return [:] }
        return [matchingItemID: snapshot]
    }
    func setBrowserQuery(_ value: String) { browserQuery = value; updateDisplayedBrowserItems() }
    func fetchBrowserItems(forceRefresh: Bool = false) {
        fetches += 1
        browserState = .loading
        if case let .authorWorkshop(_, url) = browseContext {
            steamKitBrowseStore.resetFor(key: steamKitBrowseStore.makeAuthorKey(creatorSteamID: Self.creatorID(from: url)!))
            browserItems = []
        }
    }
    func loadMoreBrowserItemsIfNeeded() { continuationRequests += 1 }
    nonisolated static func workshopItemIDSearchID(from query: String) -> String? { nil }
    nonisolated static func resolvedAuthorWorkshopURL(for item: SteamWorkshopBrowserItem) -> URL? { item.authorWorkshopURL }
    nonisolated(unsafe) static var detailCacheWrites: [String] = []
    nonisolated static func saveDetailCache(item: SteamWorkshopBrowserItem) { detailCacheWrites.append(item.id) }
    nonisolated(unsafe) static var detailCaches: [String: SteamWorkshopDetailCacheSnapshot] = [:]
    nonisolated static func loadDetailCache(id: String) -> SteamWorkshopBrowserItem? { loadDetailCacheSnapshot(id: id)?.item }
    nonisolated static func loadDetailCacheSnapshot(id: String) -> SteamWorkshopDetailCacheSnapshot? { detailCaches[id] }

}

@MainActor final class GridProbe {
    let service: SteamWorkshopService
    let flowLayout: NSCollectionViewFlowLayout = { let value = NSCollectionViewFlowLayout(); value.itemSize = NSSize(width: 200, height: 200); return value }()
    var window: NSWindow? = NSWindow()
    var thumbnailDemandIsVisible = true
    var isApplyingSnapshot = false, isItemsApplyScheduled = false
    var pendingItems: [SteamWorkshopBrowserItem]?
    var orderedIDs = ["matching-card"]
    let scrollView = WallpaperGridScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    init(_ service: SteamWorkshopService) {
        self.service = service
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 120))
    }
}

@MainActor final class WallpaperLibraryEmptyStackView: NSStackView {}

@MainActor enum WallpaperLibraryControlStyle {
    // ACTUAL_GRID_STATE
}

@MainActor final class BrowserFeedbackProbe {
    let service: SteamWorkshopService
    private let contentHost = NSView()
    private var currentState: ContentState?
    private var overlayView: NSView?
    private let listThumbnailTintSource = Tint()
    private let gridView = Grid()
    private let preferredColumns = 5
    private var onClipWidthChange: ((CGFloat) -> Void)?
    var authorTransitionPending = false
    private var authorTransitionWatchdog: DispatchWorkItem?
    final class Tint { func forward(from: Tint?) {} }
    @MainActor final class Grid: NSView {
        let listThumbnailTintSource = Tint()
        var allowsHitTesting = false, preferredColumns = 0
        var onClipWidthChange: ((CGFloat) -> Void)?
        func cancelRouteTransition() {}
    }
    init(_ service: SteamWorkshopService) { self.service = service }
    func installGridIfNeeded() {}
    func makeErrorStateView(message: String) -> NSView { NSTextField(labelWithString: message) }
    // ACTUAL_BROWSE_FEEDBACK
    func sync() { syncContent() }
    var overlay: NSView? { overlayView }
    var label: String? {
        if let field = overlayView as? NSTextField { return field.stringValue }
        return (overlayView as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField }.first?.stringValue
    }
}

@main struct SteamDetailNavigationHarness {
    @MainActor static func main() async throws {
        let wire = QueryTransport()
        let client = SteamServiceClient(executablePath: "/offline-helper", transportFactory: { _ in wire })
        let query = SteamWorkshopQueryClient(client: client)
        let service = SteamWorkshopService(query)
        func value(_ id: String, kind: String = "Scene") -> [String: Any] {
            ["publishedfileid": id, "creatorSteamId": "76561198389424716", "creatorName": "Author",
             "title": "Work \(id)", "description": "Official description", "consumerAppid": 431960,
             "visibility": 0, "banned": false, "dependencyIds": [], "tags": [kind]]
        }
        func page(_ number: Int, _ items: [[String: Any]], more: Bool = false) -> [String: Any] {
            ["page": number, "total": 9, "hasMore": more, "wrongAppDropped": 0, "items": items]
        }
        var reply = page(0, [value("3221354414")])
        wire.respond = { _ in reply }
        let typed = try await query.details(ids: ["3221354414"]).items[0]
        let brief = SteamWorkshopBrowserItem.make(from: typed)
        precondition(brief.author == "Author" && brief.authorWorkshopURL != nil && brief.detailFields.isEmpty)
        precondition(SteamWorkshopDetailRefreshSupport.needsRefresh(brief),
            "a downloaded list snapshot still needs details when its author is present")
        // A repeated ID replaces its links without changing an earlier page snapshot.
        do {
            let store = SteamKitBrowseStore(queryClient: query)
            store.resetFor(key: store.makeAuthorKey(creatorSteamID: typed.creatorSteamId!))
            let generation = store.bumpGeneration()
            var original = value(brief.id)
            original["previewUrl"] = "https://images.example.test/art%20one?size=2"
            original["creatorAvatarUrl"] = "https://images.example.test/avatar-1"
            reply = page(1, [original], more: true)
            let first = try await store.fetch(page: 1, generation: generation)
            let before = SteamWorkshopBrowserItem.make(from: first.items[0])
            let snapshot = store.snapshot()
            precondition(before.previewImageURL?.absoluteString == original["previewUrl"] as? String
                && before.authorAvatarURL?.lastPathComponent == "avatar-1" && first.items[0] != typed)
            var replacement = original
            replacement["creatorSteamId"] = "76561198389424717"
            replacement["creatorAvatarUrl"] = ""
            replacement["previewUrl"] = "https://images.example.test/art-2"
            reply = page(2, [value("100003"), replacement])
            let next = try await store.fetch(page: 2, generation: generation)
            let cards = next.items.map(SteamWorkshopBrowserItem.make(from:))
            precondition(cards.map(\.id) == [brief.id, "100003"] && cards[0].detailURL == before.detailURL
                && cards[0].authorProfileURL?.lastPathComponent == "76561198389424717"
                && cards[0].authorWorkshopURL?.absoluteString == "https://steamcommunity.com/profiles/76561198389424717/myworkshopfiles/?appid=431960"
                && cards[0].previewImageURL?.lastPathComponent == "art-2" && cards[0].authorAvatarURL == nil)
            let refreshed = SteamWorkshopBrowserItem.makeDetailed(from: next.items[0], fallback: before)
            precondition(refreshed.authorAvatarURL == nil && refreshed.previewImageURL == cards[0].previewImageURL)
            let inherited = SteamWorkshopBrowserItem.makeDetailed(from: typed, fallback: before)
            precondition(inherited.authorAvatarURL == before.authorAvatarURL && inherited.previewImageURL == before.previewImageURL)
            store.restore(snapshot)
            precondition(store.rawItems.map(SteamWorkshopBrowserItem.make(from:)) == [before])
            reply = page(0, [value(brief.id)])
        }
        service.records[brief.id] = .init()
        let cacheScope = SteamWorkshopService(query)
        let writesBeforeScopeChange = SteamWorkshopService.detailCacheWrites.count
        wire.holdsResponses = true
        let staleCacheTask = Task { try await cacheScope.fetchWorkshopItemViaSteamKit(fallback: brief) }
        while wire.deferredResponses.isEmpty { await Task.yield() }
        cacheScope.navigationVersion += 1
        wire.flushResponses()
        let staleCacheResult = try await staleCacheTask.value
        precondition(staleCacheResult.id == brief.id && SteamWorkshopService.detailCacheWrites.count == writesBeforeScopeChange,
            "a helper reply from before cache invalidation cannot refill the newly created detail directory")
        wire.holdsResponses = false
        _ = try await cacheScope.fetchWorkshopItemViaSteamKit(fallback: brief)
        precondition(SteamWorkshopService.detailCacheWrites.count == writesBeforeScopeChange + 1,
            "the current detail scope still publishes its optional cache")
        service.selectedDownloadInspectorItem = brief
        service.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false)
        await service.selectedItemDetailTask?.value
        let detailed = service.selectedDownloadDetailItem!
        precondition(service.selectedDownloadDetailError == nil && detailed.workshopTypeText == "Scene")
        precondition(detailed.descriptionText == "Official description" && service.publications == 1)
        precondition(detailed.resolutionText == nil && detailed.fileSizeText == nil && detailed.previewImageURL == nil)
        precondition(!SteamWorkshopDetailRefreshSupport.needsRefresh(detailed), "optional missing fields are final values")
        precondition(service.browserItems.isEmpty, "download detail refresh cannot add cards to another feed")
        let persisted = try JSONDecoder().decode(SteamWorkshopBrowserItem.self, from: service.savedItem!)
        precondition(service.latestDownloadRecord(for: brief.id)?.browserItem == persisted,
            "accepted details are immediately reusable before any library scan")
        service.dismissDownloadInspector()
        service.openDownload(service.latestDownloadRecord(for: brief.id)!.browserItem!)
        let sends = wire.sends
        service.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false)
        precondition(wire.sends == sends && service.publications == 1, "reopening repaired metadata performs no query")

        // Execute the actual disk-cache reader, including identity and age checks.
        let cacheURL = DiskCacheProbe.detailCacheFileURL(id: brief.id)
        try JSONEncoder().encode(SteamWorkshopDetailCacheSnapshot(fetchedAt: Date(), item: detailed)).write(to: cacheURL)
        precondition(DiskCacheProbe.loadDetailCache(id: brief.id) == detailed)
        try JSONEncoder().encode(SteamWorkshopDetailCacheSnapshot(fetchedAt: Date().addingTimeInterval(-86401), item: detailed)).write(to: cacheURL)
        precondition(DiskCacheProbe.loadDetailCache(id: brief.id) == nil, "expired shared cache is not adopted as fresh")
        try JSONEncoder().encode(SteamWorkshopDetailCacheSnapshot(fetchedAt: Date(), item: detailed))
            .write(to: DiskCacheProbe.detailCacheFileURL(id: "different"))
        precondition(DiskCacheProbe.loadDetailCache(id: "different") == nil, "cache identity must match its requested ID")
        try Data("invalid".utf8).write(to: cacheURL)
        precondition(DiskCacheProbe.loadDetailCache(id: brief.id) == nil)

        // Expiration is a quiet refresh, not an explicit user retry.
        let quiet = SteamWorkshopService(query)
        quiet.records[brief.id] = .init(browserItem: detailed)
        quiet.metadata[brief.id] = .init(fetchedAt: Date().addingTimeInterval(-73 * 3600), item: detailed)
        wire.holdsResponses = true
        quiet.openDownload(detailed)
        precondition(quiet.selectedDownloadDetailItem == detailed && !quiet.isRefreshingSelectedDownloadDetailItem)
        let quietTask = quiet.selectedItemDetailTask!
        quiet.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false, metadataIsStale: true)
        precondition(quiet.selectedItemDetailTask != nil && !quietTask.isCancelled, "quiet refresh deduplicates")
        while wire.deferredResponses.isEmpty { await Task.yield() }
        wire.flushResponses()
        await quietTask.value
        precondition(quiet.selectedDownloadDetailError == nil && quiet.publications == 1)
        wire.holdsResponses = false
        reply = page(0, [])
        quiet.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false, metadataIsStale: true)
        await quiet.selectedItemDetailTask?.value
        precondition(quiet.selectedDownloadDetailError == nil && quiet.selectedDownloadDetailItem != nil,
            "quiet network failure keeps visible cached data without an error notice")
        quiet.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: true)
        precondition(quiet.isRefreshingSelectedDownloadDetailItem, "manual retry remains visible")
        await quiet.selectedItemDetailTask?.value
        precondition(quiet.selectedDownloadDetailError != nil, "manual retry still reports a real failure")
        reply = page(0, [value(brief.id)])
        // A manual retry supersedes an in-flight quiet request for the same
        // download. Deliver the newer success before the older failure.
        reply = page(0, [])
        wire.holdsResponses = true
        quiet.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false, metadataIsStale: true)
        let retiredQuiet = quiet.selectedItemDetailTask!
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let publicationsBeforeRetry = quiet.publications
        let previewBeforeRetry = quiet.previewReloadToken
        reply = page(0, [value(brief.id)])
        quiet.retryInspectorDetailRefresh(for: brief.id)
        precondition(retiredQuiet.isCancelled && quiet.isRefreshingSelectedDownloadDetailItem
            && quiet.previewReloadToken == previewBeforeRetry + 1)
        while wire.deferredResponses.count < 2 { await Task.yield() }
        wire.emit(wire.deferredResponses.removeLast())
        await quiet.selectedItemDetailTask?.value
        precondition(quiet.publications == publicationsBeforeRetry + 1 && !quiet.isRefreshingSelectedDownloadDetailItem)
        wire.flushResponses()
        await retiredQuiet.value
        precondition(quiet.publications == publicationsBeforeRetry + 1 && quiet.selectedDownloadDetailError == nil
            && quiet.selectedDownloadDetailItem?.detailLoaded == true && quiet.inFlightDetailItemID == nil)
        wire.holdsResponses = false
        // A fresh shared detail cache repairs older local metadata without another query.
        let cached = SteamWorkshopService(query)
        cached.records[brief.id] = .init(browserItem: brief)
        cached.metadata[brief.id] = .init(fetchedAt: Date(), item: brief)
        let cacheDate = Date().addingTimeInterval(-3600)
        SteamWorkshopService.detailCaches[brief.id] = .init(fetchedAt: cacheDate, item: detailed)
        let beforeCache = wire.sends
        cached.openDownload(brief)
        precondition(cached.selectedDownloadDetailItem == detailed && cached.selectedItemDetailTask == nil)
        precondition(cached.metadata[brief.id]?.fetchedAt == cacheDate && cached.publications == 1,
            "cache adoption preserves original age rather than extending it")
        precondition(wire.sends == beforeCache, "cache reuse performs no helper or preview request")
        cached.dismissDownloadInspector()
        cached.openDownload(detailed)
        precondition(cached.publications == 1, "equal cache timestamp does not republish")

        let oldLocalDate = Date().addingTimeInterval(-73 * 3600)
        cached.dismissDownloadInspector()
        cached.metadata[brief.id] = .init(fetchedAt: oldLocalDate, item: detailed)
        cached.openDownload(detailed)
        precondition(cached.metadata[brief.id]?.fetchedAt == cacheDate && cached.publications == 2
            && cached.selectedItemDetailTask == nil, "newer identical managed details renew freshness once")

        let legacy = SteamWorkshopService(query)
        legacy.records[brief.id] = .init(browserItem: detailed)
        legacy.metadata[brief.id] = .init(fetchedAt: oldLocalDate, item: detailed, commit: nil)
        legacy.openDownload(brief)
        precondition(legacy.selectedDownloadDetailItem == detailed && legacy.selectedItemDetailTask == nil
            && legacy.publications == 0 && legacy.metadata[brief.id]?.fetchedAt == oldLocalDate,
            "identical legacy details take no disk publication or periodic helper request")

        legacy.dismissDownloadInspector()
        var oldDetailJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(detailed)) as! [String: Any]
        oldDetailJSON["descriptionText"] = "Previous description"
        let oldDetails = try JSONDecoder().decode(SteamWorkshopBrowserItem.self,
            from: JSONSerialization.data(withJSONObject: oldDetailJSON))
        legacy.metadata[brief.id] = .init(fetchedAt: cacheDate, item: oldDetails, commit: nil)
        legacy.openDownload(brief)
        precondition(legacy.selectedDownloadDetailItem == oldDetails && legacy.publications == 0,
            "complete legacy details win when the shared cache is the same age")
        legacy.dismissDownloadInspector()
        legacy.metadata[brief.id] = .init(fetchedAt: oldLocalDate, item: oldDetails, commit: nil)
        legacy.openDownload(brief)
        precondition(legacy.selectedDownloadDetailItem == detailed && legacy.publications == 1
            && legacy.metadata[brief.id]?.fetchedAt == cacheDate && legacy.metadata[brief.id]?.commit == nil,
            "updated legacy details are displayed and persisted with the original cache age")
        legacy.dismissDownloadInspector()
        legacy.openDownload(brief)
        precondition(legacy.selectedDownloadDetailItem == detailed && legacy.selectedItemDetailTask == nil
            && legacy.publications == 1 && wire.sends == beforeCache,
            "reading the same legacy cache again keeps the projection without a new refresh")

        let unindexed = SteamWorkshopService(query)
        unindexed.records[brief.id] = .init(browserItem: brief)
        unindexed.openDownload(brief)
        precondition(unindexed.metadata[brief.id]?.item == detailed && unindexed.publications == 1
            && unindexed.selectedItemDetailTask == nil, "a complete shared cache can publish missing local metadata")
        SteamWorkshopService.detailCaches = [:]

        let failed = SteamWorkshopService(query)
        failed.records[brief.id] = .init()
        failed.selectedDownloadInspectorItem = brief
        reply = page(0, [])
        failed.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: false)
        await failed.selectedItemDetailTask?.value
        precondition(failed.selectedDownloadDetailError != nil && failed.publications == 0,
            "a failed lookup cannot publish the incomplete local snapshot as success")
        reply = page(0, [value(brief.id)])
        failed.refreshSelectedDownloadInspectorDetailIfNeeded(forceRefresh: true)
        await failed.selectedItemDetailTask?.value
        precondition(failed.selectedDownloadDetailError == nil && failed.publications == 1
            && failed.selectedDownloadDetailItem?.workshopTypeText == "Scene", "a previous failure remains retryable")

        // A strict-ID search can expose Web/Scene while discovery remains Video.
        reply = page(0, [value("100002", kind: "Web")])
        var webBrief = brief
        let webTyped = try await query.details(ids: ["100002"]).items[0]
        webBrief = SteamWorkshopBrowserItem.make(from: webTyped)
        service.browserItems = [webBrief]
        let beforeRapidOpen = wire.sends
        service.presentItemDetail(webBrief)
        service.selectedItemDetailTask?.cancel()
        service.presentItemDetail(webBrief)
        service.presentItemDetail(webBrief)
        await service.selectedItemDetailTask?.value
        precondition(service.browserContentMode == .video && service.selectedBrowserItem?.workshopTypeText == "Web")
        precondition(service.selectedBrowserItemError == nil && wire.sends == beforeRapidOpen + 1,
            "the same automatic detail request is shared, not canceled and reissued")

        // Keep A genuinely pending in the real query client, then select a full
        // cached B. Both inspector consumers must retire A and its spinner.
        let cachedWeb = service.selectedBrowserItem!
        let switching = SteamWorkshopService(query)
        switching.browserItems = [brief, cachedWeb]
        wire.holdsResponses = true
        reply = page(0, [value(brief.id)])
        switching.presentItemDetail(brief)
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let obsoleteOnlineTask = switching.selectedItemDetailTask!
        switching.presentItemDetail(cachedWeb)
        precondition(!switching.isRefreshingSelectedBrowserItem && switching.selectedItemDetailTask == nil)
        wire.flushResponses()
        await obsoleteOnlineTask.value
        precondition(switching.selectedBrowserItem?.id == cachedWeb.id && switching.selectedBrowserItemError == nil)
        switching.openDownload(brief)
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let obsoleteDownloadTask = switching.selectedItemDetailTask!
        switching.openDownload(cachedWeb)
        precondition(!switching.isRefreshingSelectedDownloadDetailItem && switching.selectedItemDetailTask == nil)
        wire.flushResponses()
        await obsoleteDownloadTask.value
        precondition(switching.selectedDownloadDetailItem == cachedWeb && switching.selectedDownloadDetailError == nil)
        // Same item, different consumers must transfer ownership, not dedupe
        // against a task that can only publish to the previous consumer.
        switching.openDownload(brief)
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let priorConsumerTask = switching.selectedItemDetailTask!
        switching.presentItemDetail(brief)
        precondition(priorConsumerTask.isCancelled && switching.selectedDownloadInspectorItem == nil
            && switching.isRefreshingSelectedBrowserItem && !switching.isRefreshingSelectedDownloadDetailItem)
        while wire.deferredResponses.count < 2 { await Task.yield() }
        wire.flushResponses()
        await switching.selectedItemDetailTask?.value
        precondition(!switching.isRefreshingSelectedBrowserItem && switching.selectedBrowserItem?.detailFields.isEmpty == false)
        switching.presentItemDetail(brief)
        // The previous success enriched its browser list, so use a fresh lean A.
        switching.browserItems = [brief]
        switching.presentItemDetail(brief)
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let navigationTask = switching.selectedItemDetailTask!
        switching.navigateToBrowse()
        precondition(navigationTask.isCancelled && switching.selectedItemDetailTask == nil
            && switching.inFlightDetailItemID == nil && !switching.isRefreshingSelectedBrowserItem)
        wire.flushResponses()
        await navigationTask.value
        wire.holdsResponses = false

        // Browser retry must keep the selected card on a genuine failure and
        // publish to that browser consumer only when the next retry succeeds.
        let browserRetry = SteamWorkshopService(query)
        browserRetry.browserItems = [brief]
        reply = page(0, [])
        browserRetry.presentItemDetail(brief)
        await browserRetry.selectedItemDetailTask?.value
        precondition(browserRetry.selectedBrowserItemError != nil && browserRetry.selectedBrowserItem == brief
            && browserRetry.selectedDownloadDetailItem == nil && browserRetry.publications == 0)
        let beforeBrowserRetry = wire.sends
        reply = page(0, [value(brief.id)])
        browserRetry.retryInspectorDetailRefresh(for: brief.id)
        precondition(browserRetry.previewReloadToken == 1 && browserRetry.isRefreshingSelectedBrowserItem)
        await browserRetry.selectedItemDetailTask?.value
        precondition(wire.sends == beforeBrowserRetry + 1 && browserRetry.selectedBrowserItem?.detailLoaded == true
            && browserRetry.selectedBrowserItemError == nil && !browserRetry.isRefreshingSelectedBrowserItem
            && browserRetry.selectedDownloadDetailItem == nil && browserRetry.publications == 0)

        // Preserve discovery filters and loaded page identity across author navigation.
        let discoveryKey = service.steamKitBrowseStore.makeKey(source: .featured, contentMode: .video,
            filters: .none, search: "", window: .week)
        service.steamKitBrowseStore.resetFor(key: discoveryKey)
        reply = page(1, [value("100002", kind: "Video")], more: true)
        _ = try await service.steamKitBrowseStore.fetch(page: 1, generation: service.steamKitBrowseStore.bumpGeneration())
        service.browserState = .loaded
        service.facetFilters = .init(themes: [.anime], ageRating: .everyone, resolutions: [.uhd4k])
        let filters = service.facetFilters
        service.currentBrowserScrollOffsetY = 560
        service.pendingBrowserScrollRestoreOffset = 720
        service.showAuthorWorkshop(for: detailed)
        precondition(service.fetches == 1 && service.browserContentMode == .video && service.facetFilters == filters)
        precondition(service.currentBrowserScrollOffsetY == 0 && service.pendingBrowserScrollRestoreOffset == 0
            && service.authorOriginOffset == 720,
            "new author starts at the top without losing the origin's pending restore")
        service.consumePendingBrowserScrollRestoreOffset()
        let authorKey = service.steamKitBrowseStore.currentKey!
        precondition(authorKey.contentTypeTags.isEmpty && authorKey.filters.isEmpty)
        var webResult = value("100002", kind: "Web")
        webResult["tags"] = ["Web", "96x720", "🌃 Wide 3440 × 1440", "1920x1080", "Everyone", "\u{a0}mAtUrE\t"]
        var videoResult = value("100003", kind: "Video")
        videoResult["tags"] = ["Video", "Wallpaper", "1920✕1080", "3840X2160", "Everyone", "QuEsTiOnAbLe"]
        reply = page(1, [value("3221354414"), webResult, videoResult], more: true)
        let author = try await service.steamKitBrowseStore.fetch(page: 1, generation: service.steamKitBrowseStore.bumpGeneration())
        service.browserItems = author.items.map(SteamWorkshopBrowserItem.make(from:))
        precondition(service.browserItems.map(\.resolutionText) == [nil, "🌃 Wide 3440 × 1440", "3840X2160"],
            "resolution keeps the first matching tag verbatim; short dimensions and lookalikes do not count")
        precondition(SteamWorkshopService.isResolutionTag("800x600")
            && SteamWorkshopService.isResolutionTag("１２３４\t×\u{a0}７２０"))
        precondition(service.browserItems.map(\.hasAdultContent) == [false, true, false],
            "Unicode-padded official adult tags still override an earlier general rating")
        precondition(SteamWorkshopContentRatingSupport.contentRating(tags: author.items[2].tags) == .sensitive)
        precondition(SteamWorkshopContentRatingSupport.contentRating(tags: ["Matured", "Nudity!"]) == .unknown)
        precondition(SteamWorkshopContentRatingSupport.contentRating(tags: ["Everyone"], isMarkedAdult: true) == .adult)
        precondition(!SteamWorkshopService.isResolutionTag("Wallpaper")
            && SteamWorkshopService.isResolutionTag("١٢٣ x ٤٥٦"), "Unicode decimal digits stay eligible for ICU")
        service.browserState = .loaded; service.hasMoreBrowserItems = true
        service.setBrowserQuery("no-match")
        let grid = GridProbe(service)
        grid.orderedIDs = []
        grid.check()
        precondition(service.continuationRequests == 0, "local search must not silently fetch all pages")
        service.setBrowserQuery("3221354414")
        grid.orderedIDs = service.displayedBrowserItems.map(\.id)
        precondition(grid.orderedIDs.count == 1)
        grid.check()
        precondition(service.continuationRequests == 0, "a single local match cannot trigger grid preloading")
        service.retryLoadingMoreBrowserItems()
        precondition(service.continuationRequests == 1, "search still allows explicit scroll continuation")
        service.setBrowserQuery("  ")
        grid.check()
        precondition(service.continuationRequests == 2, "clearing author search restores grid preloading")
        service.setBrowserQuery("no-match")
        service.currentBrowserScrollOffsetY = 420
        service.showAuthorWorkshop(for: service.browserItems[0])
        precondition(service.fetches == 1 && service.steamKitBrowseStore.nextPage == 2
            && service.browserQuery == "no-match" && service.currentBrowserScrollOffsetY == 420
            && service.pendingBrowserScrollRestoreOffset == nil,
            "the same author is idempotent and keeps pages, search and scroll")
        service.browserLoadMoreRetryAfter = Date().addingTimeInterval(30)
        service.consecutiveEmptyLoadMorePages = 3
        service.returnToDiscoveryBrowse()
        precondition(service.browserContentMode == .video && service.facetFilters == filters
            && service.browserItems.map(\.id) == [webBrief.id] && service.steamKitBrowseStore.currentKey == discoveryKey)
        precondition(service.pendingBrowserScrollRestoreOffset == 720,
            "Back restores the origin's position instead of the author's position")
        precondition(service.browserLoadMoreRetryAfter == .distantPast && service.consecutiveEmptyLoadMorePages == 0,
            "author page continuation failures cannot pause discovery continuation")
        // A snapshot whose first request was interrupted cannot restore a permanent spinner.
        service.browserState = .loading
        service.showAuthorWorkshop(for: detailed)
        service.returnToDiscoveryBrowse()
        precondition(service.fetches == 3, "an interrupted discovery load is restarted on return")
        service.steamKitBrowseStore.resetFor(key: discoveryKey)
        reply = page(1, [])
        _ = try await service.steamKitBrowseStore.fetch(page: 1, generation: service.steamKitBrowseStore.bumpGeneration())
        service.browserState = .loaded
        service.browserItems = []
        service.prepareForBrowserEntry()
        precondition(service.fetches == 3, "a valid empty result must not reload whenever its view reattaches")
        // Downloads is the first origin even when a personal browser feed is retained.
        let downloadOrigin = SteamWorkshopService(query)
        downloadOrigin.source = .mySubscriptions
        downloadOrigin.selectedDownloadInspectorItem = detailed
        downloadOrigin.browserState = .loading
        var selectedRoute: SteamWorkshopWindowDestination?
        func recordRoutes(from owner: SteamWorkshopService) -> AnyCancellable {
            owner.windowNavigationRequests.sink { selectedRoute = $0 }
        }
        let observer = recordRoutes(from: downloadOrigin)
        downloadOrigin.showAuthorWorkshop(for: detailed)
        guard case .downloads? = downloadOrigin.authorReturnContext?.destination else { preconditionFailure("Downloads origin lost") }
        precondition(selectedRoute == .workshop, "Downloads entered after Subscriptions still hosts author pages in Workshop")
        downloadOrigin.browserState = .loaded
        downloadOrigin.showAuthorWorkshop(for: detailed)
        guard case .downloads? = downloadOrigin.authorReturnContext?.destination else { preconditionFailure("same-author reentry must preserve initial Downloads origin") }
        let authorFetches = downloadOrigin.fetches
        downloadOrigin.isLoadingMoreBrowserItems = true
        downloadOrigin.isRefreshingBrowserFeed = true
        downloadOrigin.returnToDiscoveryBrowse()
        precondition(!downloadOrigin.isLoadingMoreBrowserItems && !downloadOrigin.isRefreshingBrowserFeed)
        precondition(selectedRoute == .downloads)
        precondition(downloadOrigin.fetches == authorFetches && downloadOrigin.browserState == .idle,
            "returning to Downloads does not load an interrupted invisible browser page")
        downloadOrigin.selectedDownloadInspectorItem = detailed
        downloadOrigin.showAuthorWorkshop(for: detailed)
        selectedRoute = nil
        downloadOrigin.returnToDiscoveryBrowse(selectOrigin: false)
        precondition(selectedRoute == nil && downloadOrigin.authorReturnContext == nil,
            "explicit sidebar navigation must not bounce to an old origin")
        downloadOrigin.source = .mySubscriptions
        downloadOrigin.showAuthorWorkshop(for: detailed)
        guard case .personal? = downloadOrigin.authorReturnContext?.destination else { preconditionFailure("Subscription origin lost") }
        precondition(selectedRoute == .workshop, "a direct subscription author entry uses Workshop but remembers subscription origin")
        downloadOrigin.returnToDiscoveryBrowse()
        precondition(selectedRoute == .workshop && downloadOrigin.source.isPersonal,
            "Back restores personal content within the same Workshop host")
        downloadOrigin.selectedDownloadInspectorItem = detailed
        downloadOrigin.openAuthorWorkshopFromLocalDownloadMetadata(for: detailed, returningTo: .personal)
        guard case .personal? = downloadOrigin.authorReturnContext?.destination else { preconditionFailure("Workshop detail lost personal origin") }
        downloadOrigin.returnFromBrowseSubpage()
        precondition(selectedRoute == .workshop && downloadOrigin.source.isPersonal,
            "a generic local inspector does not replace the explicit personal Workshop source")
        downloadOrigin.source = .featured
        downloadOrigin.selectedDownloadInspectorItem = detailed
        downloadOrigin.openAuthorWorkshopFromLocalDownloadMetadata(for: detailed, returningTo: .discovery)
        guard case .discovery? = downloadOrigin.authorReturnContext?.destination else { preconditionFailure("Workshop detail lost public origin") }
        downloadOrigin.returnFromBrowseSubpage()
        precondition(selectedRoute == .workshop && !downloadOrigin.source.isPersonal,
            "a generic local inspector does not replace the explicit public Workshop source")

        let externalOrigin = SteamWorkshopService(query)
        let externalRoutes = recordRoutes(from: externalOrigin)
        let anonymous = SteamWorkshopService.unresolvedDownloadItem(id: brief.id, title: brief.title)
        precondition(anonymous.author.isEmpty && anonymous.categoryText == nil && anonymous.detailLoaded == nil
            && anonymous.authorProfileURL == nil && anonymous.authorWorkshopURL == nil && anonymous.previewAssetKind == .unknown)
        precondition(SteamWorkshopService.unresolvedDownloadItem(id: "123456", title: nil).title == "Workshop #123456")
        externalOrigin.records[brief.id] = .init(browserItem: anonymous)
        externalOrigin.selectedDownloadInspectorItem = anonymous
        var returned: [String] = []
        reply = page(0, [value(brief.id)])
        wire.holdsResponses = true
        externalOrigin.openAuthorWorkshopFromLocalDownloadMetadata(for: anonymous, returningTo: .library(title: "A") { returned.append("A") })
        while wire.deferredResponses.isEmpty { await Task.yield() }
        let pendingAuthor = externalOrigin.selectedItemDetailTask
        wire.holdsResponses = false
        wire.flushResponses()
        await pendingAuthor?.value
        precondition(externalOrigin.isBrowsingAuthorWorkshop && externalOrigin.authorReturnContext?.destination.title == "A",
            "asynchronous author repair must retain the original library return")
        externalOrigin.browserState = .loaded
        let beforeSameAuthor = externalOrigin.fetches
        externalOrigin.selectedDownloadInspectorItem = detailed
        externalOrigin.openAuthorWorkshopFromLocalDownloadMetadata(for: detailed, returningTo: .library(title: "B") { returned.append("B") })
        externalOrigin.showAuthorWorkshop(for: detailed)
        precondition(externalOrigin.fetches == beforeSameAuthor && externalOrigin.authorReturnContext?.destination.title == "B",
            "the same author reuses its grid, updates external origin and preserves it on internal reentry")
        selectedRoute = nil
        externalOrigin.returnFromBrowseSubpage()
        precondition(returned == ["B"] && selectedRoute == nil && externalOrigin.authorReturnContext == nil,
            "toolbar Back must consume the latest exact return action without posting a Downloads route")
        // Read actual AppKit label content after real source Back and author navigations.
        // No native window, timer or rendering is needed to check equal-content reuse.
        let loadingFeedback = SteamWorkshopService(query)
        loadingFeedback.browserState = .loading
        let feedback = BrowserFeedbackProbe(loadingFeedback)
        let publicLoading = String(localized: "Fetching Workshop \(loadingFeedback.browserContentMode.displayName) list...")
        feedback.sync()
        precondition(feedback.label == publicLoading)
        loadingFeedback.showAuthorWorkshop(for: detailed)
        feedback.authorTransitionPending = true
        feedback.sync()
        let authorLoading = String(localized: "Fetching the Workshop list for \(detailed.author)…")
        precondition(feedback.label == authorLoading, "a new author must replace a still-visible public loading label")
        let firstOverlay = feedback.overlay
        let authorFetchCount = loadingFeedback.fetches
        loadingFeedback.showAuthorWorkshop(for: detailed)
        for _ in 0..<15 { feedback.sync() }
        precondition(feedback.overlay === firstOverlay && loadingFeedback.fetches == authorFetchCount,
            "repeated deliveries of the same text do not reinstall loading feedback")
        var otherJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(detailed)) as! [String: Any]
        otherJSON["author"] = "Other creator"
        otherJSON["authorWorkshopURL"] = "https://steamcommunity.com/profiles/76561198389424717/myworkshopfiles/?appid=431960"
        let other = try JSONDecoder().decode(SteamWorkshopBrowserItem.self, from: JSONSerialization.data(withJSONObject: otherJSON))
        loadingFeedback.showAuthorWorkshop(for: other)
        feedback.sync()
        precondition(feedback.label == String(localized: "Fetching the Workshop list for \(other.author)…")
            && feedback.overlay !== firstOverlay && loadingFeedback.fetches == authorFetchCount + 1)
        loadingFeedback.returnFromBrowseSubpage()
        feedback.sync()
        precondition(feedback.label == publicLoading && loadingFeedback.fetches == authorFetchCount + 2,
            "Back retries only the original interrupted feed and replaces the author label")
        let feedbackKey = loadingFeedback.steamKitBrowseStore.makeKey(source: .featured,
            contentMode: loadingFeedback.browserContentMode, filters: .none, search: "", window: .week)
        loadingFeedback.steamKitBrowseStore.resetFor(key: feedbackKey)
        reply = page(1, [value(brief.id)], more: true)
        let loadedFeedback = try await loadingFeedback.steamKitBrowseStore.fetch(page: 1,
            generation: loadingFeedback.steamKitBrowseStore.bumpGeneration())
        loadingFeedback.browserState = .loaded
        loadingFeedback.browserItems = loadedFeedback.items.map(SteamWorkshopBrowserItem.make(from:))
        loadingFeedback.hasMoreBrowserItems = loadedFeedback.hasMore
        feedback.authorTransitionPending = false
        feedback.sync()
        precondition(feedback.overlay == nil)
        loadingFeedback.showAuthorWorkshop(for: detailed)
        feedback.authorTransitionPending = true
        feedback.sync()
        let beforeWarmBack = loadingFeedback.fetches
        loadingFeedback.returnFromBrowseSubpage()
        feedback.sync()
        precondition(feedback.label == publicLoading && loadingFeedback.fetches == beforeWarmBack
            && loadingFeedback.browserItems.map(\.id) == [brief.id],
            "waiting for a retained grid's commit must not say the old author is loading")
        loadingFeedback.browserState = .failed("fixture offline")
        feedback.sync()
        precondition(feedback.label == "fixture offline" && !feedback.authorTransitionPending)

        // Public and personal sections reuse the real store snapshots. Author
        // navigation adds one bounded level, not another Shell page owner.
        let nested = SteamWorkshopService(query)
        let nestedRoutes = recordRoutes(from: nested)
        nested.browserContentMode = .all
        nested.source = .recent
        nested.browserQuery = "public query"
        let publicKey = nested.steamKitBrowseStore.makeKey(source: .recent, contentMode: .all,
            filters: .none, search: nested.browserQuery, window: .month)
        nested.trendingWindow = .month
        nested.steamKitBrowseStore.resetFor(key: publicKey)
        reply = page(1, [value(brief.id)], more: true)
        _ = try await nested.steamKitBrowseStore.fetch(page: 1, generation: nested.steamKitBrowseStore.bumpGeneration())
        nested.browserItems = [brief]; nested.browserState = .loaded; nested.hasMoreBrowserItems = true
        nested.currentBrowserScrollOffsetY = 312
        nested.showMySubscriptions()
        precondition(nested.source == .mySubscriptions && selectedRoute == .workshop && nested.canReturnFromBrowse)
        precondition(nested.pendingBrowserScrollRestoreOffset == 0, "new personal entry requests the real top")
        nested.updateBrowserScrollMetrics(offsetY: 0, contentHeight: 2000, viewportHeight: 600)
        nested.consumePendingBrowserScrollRestoreOffset()
        precondition(nested.pendingBrowserScrollRestoreOffset == nil)
        nested.source = .myFavorites
        nested.personalSort = .fileSize
        nested.facetFilters = filters
        nested.browserQuery = "personal query"
        let personalKey = nested.steamKitBrowseStore.makePersonalKey(source: .myFavorites,
            accountSteamID: nested.steamAuth.steamId, contentMode: .all, filters: filters,
            search: nested.browserQuery, window: .month, personalSort: .fileSize)
        nested.steamKitBrowseStore.resetFor(key: personalKey)
        wire.respond = { request in
            if request["command"] as? String == "listFavorites" {
                return ["page": 1, "total": 9, "hasMore": true, "ids": [brief.id]]
            }
            return page(0, [value(brief.id)])
        }
        _ = try await nested.steamKitBrowseStore.fetchPersonal(page: 1, generation: nested.steamKitBrowseStore.bumpGeneration())
        wire.respond = { _ in reply }
        nested.browserItems = [brief]; nested.browserState = .loaded; nested.hasMoreBrowserItems = true
        // This source-only harness has no mounted Grid. Acknowledge the same
        // restore receipt as the real Grid before publishing a later user scroll.
        nested.updateBrowserScrollMetrics(offsetY: 624, contentHeight: 2000, viewportHeight: 600)
        precondition(nested.currentBrowserScrollOffsetY == 624 && nested.pendingBrowserScrollRestoreOffset == nil)
        nested.showAuthorWorkshop(for: detailed)
        precondition(nested.currentBrowserScrollOffsetY == 0 && nested.pendingBrowserScrollRestoreOffset == 0,
            "author entry from a retained personal section also starts at the top")
        precondition(nested.authorOriginOffset == 624,
            "the consumed top restore cannot override a later user scroll in the retained personal snapshot")
        guard case .personal? = nested.authorReturnContext?.destination else { preconditionFailure("Nested Workshop origin lost") }
        precondition(nested.browseContext.isAuthorWorkshop)
        let afterAuthorFetch = nested.fetches
        nested.returnFromBrowseSubpage()
        let returnFacts: [String] = [
            "source=\(nested.source)", "context=\(nested.browseContext)", "canReturn=\(nested.canReturnFromBrowse)",
            "query=\(nested.browserQuery)", "sort=\(nested.personalSort)", "filtersMatch=\(nested.facetFilters == filters)",
            "keyMatches=\(nested.steamKitBrowseStore.currentKey == personalKey)",
            "pending=\(String(describing: nested.pendingBrowserScrollRestoreOffset))", "current=\(nested.currentBrowserScrollOffsetY)",
            "items=\(nested.browserItems.map(\.id))", "hasMore=\(nested.hasMoreBrowserItems)", "route=\(String(describing: selectedRoute))"
        ]
        FileHandle.standardError.write(Data(("NestedPersonalReturn " + returnFacts.joined(separator: " ") + "\n").utf8))
        precondition(nested.source == .myFavorites && !nested.browseContext.isAuthorWorkshop && nested.canReturnFromBrowse
            && nested.browserQuery == "personal query" && nested.personalSort == .fileSize && nested.facetFilters == filters
            && nested.steamKitBrowseStore.currentKey == personalKey && nested.pendingBrowserScrollRestoreOffset == 624
            && nested.browserItems == [brief] && nested.hasMoreBrowserItems && selectedRoute == .workshop)
        nested.returnFromBrowseSubpage()
        precondition(nested.source == .recent && !nested.canReturnFromBrowse && nested.browserQuery == "public query"
            && nested.facetFilters == .none && nested.steamKitBrowseStore.currentKey == publicKey
            && nested.pendingBrowserScrollRestoreOffset == 312 && nested.fetches == afterAuthorFetch,
            "personal → author → personal → public restores both original feed snapshots without a refetch")
        nested.updateBrowserScrollMetrics(offsetY: 312, contentHeight: 2000, viewportHeight: 600)
        nested.consumePendingBrowserScrollRestoreOffset()
        precondition(nested.currentBrowserScrollOffsetY == 312 && nested.pendingBrowserScrollRestoreOffset == nil)
        nested.steamAuth.isOnline = false
        let offlineVersion = nested.navigationVersion, offlineFetches = nested.fetches
        nested.showMySubscriptions()
        nested.enterBrowseSection(.personal)
        precondition(nested.source == .recent && nested.navigationVersion == offlineVersion && nested.fetches == offlineFetches,
            "signed-out direct entry cannot create a personal page or trigger login/network work")
        nested.steamAuth.isOnline = true
        nested.selectedDownloadInspectorItem = detailed
        nested.showMySubscriptions()
        precondition(nested.source == .myFavorites && nested.browserItems == [brief] && nested.selectedDownloadInspectorItem == nil,
            "explicit personal entry clears a retained Downloads inspector origin")
        nested.observeSteamAccountIdentityForPersonalSources()
        nested.steamAuth.isOnline = false
        nested.steamAuth.steamId = nil
        func deliverAccountPublication() {
            let deadline = Date().addingTimeInterval(1)
            while nested.source.isPersonal && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
        }
        deliverAccountPublication()
        precondition(nested.intentRefreshes == 1 && !nested.source.isPersonal && !nested.canReturnFromBrowse
            && nested.retainedBrowseSections[.personal] == nil && nested.authorReturnContext == nil
            && nested.steamKitBrowseStore.currentKey == publicKey && nested.browserQuery == "public query",
            "real account publisher discards private snapshots and restores the original public feed on logout")
        observer.cancel(); externalRoutes.cancel(); nestedRoutes.cancel()
        print("detail/navigation PASS: full metadata repair, optional fields, sharing, filter isolation, idempotency and restoration")
        await client.stop(shutdownTimeout: 0.1)
    }
}
