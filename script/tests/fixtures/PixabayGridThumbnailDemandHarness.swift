import AppKit
import Foundation

// These leaves control ready pixels and completion, not production viewport
// demand, task ownership, identity checks, or the NSView lifecycle callbacks.
struct PixabayVideoItem {
    let id: Int
    let previewThumbnailURL: URL?
    var thumbnailURLSource: String? = nil
}
// ONLINE_BROWSE_ROWS
enum OnlineImageThumbnailRequestPriority { case visible, prefetch }
@MainActor final class OnlineImageThumbnailCache {
    static let shared = OnlineImageThumbnailCache()
    struct Pending { let url: URL; let continuation: CheckedContinuation<NSImage?, Never> }
    var pending: [UUID: Pending] = [:]
    var ready: [URL: NSImage] = [:]
    var history: [URL: Int] = [:]
    var targets: [URL: ThumbnailRequest] = [:]
    var generation = 0
    func publicationGeneration() async -> Int { generation }
    func readyImage(for url: URL, request: ThumbnailRequest) -> NSImage? { ready[url] }
    func hasReadyImage(for url: URL, request: ThumbnailRequest) -> Bool { ready[url] != nil }
    func image(for url: URL, request: ThumbnailRequest, priority: OnlineImageThumbnailRequestPriority) async -> NSImage? {
        if let value = ready[url] { return value }
        targets[url] = request
        history[url, default: 0] += 1
        return await withCheckedContinuation { pending[UUID()] = Pending(url: url, continuation: $0) }
    }
    func complete(_ url: URL, image: NSImage?) {
        if let image { ready[url] = image }
        let matching = pending.filter { $0.value.url == url }
        for (id, request) in matching { pending.removeValue(forKey: id); request.continuation.resume(returning: image) }
    }
    func drain() {
        let all = pending.values
        pending.removeAll()
        all.forEach { $0.continuation.resume(returning: nil) }
    }
}

@MainActor final class PixabayService {
    private enum Constants { static let visibleThumbnailPrefetchLimit = 18 }
    var browseRows = PixabayBrowseRows()
    var items: [PixabayVideoItem] { browseRows.rows }
    var downloadedContent = DownloadedSnapshot()
    // ONLINE_PREFETCH_STATE
    // ONLINE_PREFETCH_METHODS
    func seed() {
        browseRows.merge((0..<60).map { PixabayVideoItem(id: $0, previewThumbnailURL: URL(string: "https://fixture.test/\($0)")!,
            thumbnailURLSource: "https://fixture.test/\($0)") })
    }
    func requestCount(_ id: Int) -> Int { OnlineImageThumbnailCache.shared.history[items[id].previewThumbnailURL!, default: 0] }
    func requestID(_ id: Int) -> UUID? { thumbnailPrefetches[id]?.id }
    func requestCompleted(_ id: Int) -> Bool { thumbnailPrefetches[id]?.completed == true }
    var pendingCount: Int { thumbnailPrefetches.count }
}

nonisolated final class ThumbnailCacheRequestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}
struct PixabayDownloadedEntry: Equatable {
    let id: Int
    let localURL: URL
    let fileSize: Int
    var thumbnailSourceKey: String?
}
@MainActor final class DownloadedCache {
    var ready: [String: NSImage] = [:]
    var failed: Set<String> = []
    var actualKeys: [String: String] = [:]
    var loads: [String: Int] = [:]
    var generations: [String: Int] = [:]
    var pending: [String: [(ThumbnailCacheRequestCancellation, (NSImage?) -> Void)]] = [:]
    var tokens: [String: ThumbnailCacheRequestCancellation] = [:]
    func cachedImage(forKey key: String) -> NSImage? { ready[key] }
    func hasCachedResult(forKey key: String, request: ThumbnailRequest? = nil) -> Bool { ready[key] != nil || failed.contains(key) }
    func load(_ key: String, cancellation: ThumbnailCacheRequestCancellation, completion: @escaping (NSImage?) -> Void) {
        loads[key, default: 0] += 1
        tokens[key] = cancellation
        if let image = ready[key] { completion(image); return }
        if failed.contains(key) { completion(nil); return }
        generations[key, default: 0] += 1
        pending[key, default: []].append((cancellation, completion))
    }
    func complete(_ key: String, image: NSImage?) {
        if let image { ready[key] = image } else { failed.insert(key) }
        let all = pending.removeValue(forKey: key) ?? []
        for (cancellation, completion) in all where !cancellation.cancelled { completion(image) }
    }
    func invalidate(_ key: String) {
        ready.removeValue(forKey: key); failed.remove(key)
        let all = pending.removeValue(forKey: key) ?? []
        for (cancellation, completion) in all where !cancellation.cancelled { completion(nil) }
    }
}
@MainActor enum PixabayDownloadedThumbnailStore {
    static let sharedCache = DownloadedCache()
    static func cacheKey(for url: URL) -> String { url.path }
    static func loadThumbnail(_ entry: PixabayDownloadedEntry, request: ThumbnailRequest? = nil, priority: ThumbnailCacheRequestPriority,
        cancellation: ThumbnailCacheRequestCancellation,
        completion: @escaping (String, NSImage?) -> Void) {
        let hint = entry.thumbnailSourceKey ?? entry.localURL.path
        let key = sharedCache.actualKeys[hint] ?? hint
        sharedCache.load(key, cancellation: cancellation) { completion(key, $0) }
    }
}
@MainActor class DemandCard: NSCollectionViewItem {
    var begins = 0
    var ends = 0
    var unfinished = true
    override func loadView() { view = NSView() }
    func beginDisplayingThumbnail() { if unfinished { begins += 1 } }
    func endDisplayingThumbnail() { ends += 1 }
}
@MainActor final class AppKitPixabayDownloadsItem: DemandCard { static let reuseIdentifier = NSUserInterfaceItemIdentifier("downloads") }
@MainActor final class AppKitPixabayBrowserItem: DemandCard {
    func beginDisplayingThumbnail(request: ThumbnailRequest?) { super.beginDisplayingThumbnail() }
}
@MainActor final class DemandCollection: NSCollectionView {
    var indexes = Set([IndexPath(item: 25, section: 0), IndexPath(item: 26, section: 0)])
    var cards: [NSCollectionViewItem] = []
    override func indexPathsForVisibleItems() -> Set<IndexPath> { indexes }
    override func visibleItems() -> [NSCollectionViewItem] { cards }
}
// Non-Pixabay providers are leaves; the actual adapter functions below retain
// canonical source lookup and all published-key/cancellation/ready semantics.
struct VideoWallpaper: Equatable { let id: String; let path: String }
struct SILWallpaper: Equatable { let id: String; let path: String }
struct SteamWorkshopBrowserItem: Equatable { let id: String }
struct SteamWorkshopDownloadRecord: Equatable {
    let id: String; var displayItem: SteamWorkshopBrowserItem? = nil; var videoURL: URL? = nil
}
struct DownloadedSnapshot {
    var entries: [PixabayDownloadedEntry] = []
    func entry(id: Int) -> PixabayDownloadedEntry? { entries.first { $0.id == id } }
}
final class WallpaperManager { var wallpapers: [VideoWallpaper] = [] }
final class SILService { var wallpapers: [SILWallpaper] = [] }
final class SteamWorkshopService {
    var downloads: [SteamWorkshopDownloadRecord] = []
    var previewReloadToken = 0
    func libraryDownloadRecord(for reference: WallpaperReference) -> SteamWorkshopDownloadRecord? {
        reference.firstMatchingSource(in: downloads, id: { $0.id })
    }
}
enum AppKitWallpaperItem { static let reuseIdentifier = NSUserInterfaceItemIdentifier("video") }
enum SILGridItem { static let reuseID = NSUserInterfaceItemIdentifier("image") }
enum AppKitSteamWorkshopBrowserItem { static let reuseIdentifier = NSUserInterfaceItemIdentifier("steam") }
enum WallpaperLibraryUnavailableItem { static let reuseIdentifier = NSUserInterfaceItemIdentifier("missing") }
enum ThumbnailCacheRequestPriority { case visible, prefetch }
final class AppKitThumbnailProvider {
    func replacePrefetch(with: [VideoWallpaper], retainingVisible: [VideoWallpaper], request: ThumbnailRequest?,
                         sourceRevisions: [Data: String] = [:]) {}
    func updateVisiblePreviewDemand(with: [VideoWallpaper], sourceRevisions: [Data: String] = [:]) {}
}
enum SILThumbnailLoadResult { case image(NSImage), unavailable }
final class OnlineImageGridItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("fixture-online-image")
}
final class SILThumbnailProvider {
    let cache = DownloadedCache()
    func load(path: String, request: ThumbnailRequest?, priority: ThumbnailCacheRequestPriority, cancellation: ThumbnailCacheRequestCancellation,
              completion: @escaping (SILThumbnailLoadResult) -> Void) { preconditionFailure("non-Pixabay source") }
}
enum SteamWorkshopDownloadGridSupport {
    static func fallbackDisplayItem(for record: SteamWorkshopDownloadRecord) -> SteamWorkshopBrowserItem { .init(id: record.id) }
}
func steamWorkshopPreviewSources(item: SteamWorkshopBrowserItem? = nil, record: SteamWorkshopDownloadRecord) -> (primary: URL?, fallback: URL?) { (nil, nil) }
final class SteamWorkshopPreviewState {
    struct Loaders { static func live(priority: ThumbnailCacheRequestPriority) -> Loaders { .init() } }
    var onChange: (() -> Void)?
    var image: NSImage? { nil }
    init(loaders: Loaders) {}
    func configure(previewURL: URL?, fallbackImageURL: URL?, fallbackVideoURL: URL?, refreshToken: Int, maxPixelSize: Int) {}
    func reset() {}
}
@MainActor final class DownloadsDemandProbe {
    let manager = WallpaperManager(), images = SILService(), steam = SteamWorkshopService(), pixabay = PixabayService()
    let videoThumbnails = AppKitThumbnailProvider(), imageThumbnails = SILThumbnailProvider()
    var prefetches: [WallpaperReference: Prefetch] = [:]
    // ADAPTER_DEMAND_DECLARATIONS
    init() {
        pixabay.downloadedContent.entries = (0..<60).map { id in
            .init(id: id, localURL: URL(fileURLWithPath: "/owned/\(id).mp4"), fileSize: 100, thumbnailSourceKey: "source-\(id)")
        }
    }
    func content() -> [WallpaperContentItem] {
        pixabay.downloadedContent.entries.map { entry in
            let ref = WallpaperReference(provider: .pixabay, sourceID: String(entry.id))
            var metadata = WallpaperContentMetadata(); metadata.resourceRevision = entry.thumbnailSourceKey
            return .init(reference: ref, providerReference: ref, locator: .init(path: entry.localURL.path, mediaKind: .video),
                title: String(entry.id), kind: .video, publishedAvailability: .available, capabilities: [.play],
                metadata: metadata, acquisition: .idle, update: .idle, aliases: [])
        }
    }
    func apply(visible: [Int] = [25, 26], near: [Int] = [27, 24, 28, 23, 29, 22]) {
        let all = content()
        updateViewport(visible: visible.map { all[$0] }, prefetch: near.map { all[$0] })
    }
    func set(_ entry: PixabayDownloadedEntry) { pixabay.downloadedContent.entries[entry.id] = entry }
    func cancellation(_ id: Int) -> ThumbnailCacheRequestCancellation? {
        let entry = pixabay.downloadedContent.entries[id], hint = entry.thumbnailSourceKey ?? entry.localURL.path
        return PixabayDownloadedThumbnailStore.sharedCache.tokens[PixabayDownloadedThumbnailStore.sharedCache.actualKeys[hint] ?? hint]
    }
}
@MainActor final class UnifiedDownloadsDemandView: NSView {
    let demand = DownloadsDemandProbe()
    let controller = WallpaperLibraryGridController { collection, path, _, _ in
        collection.makeItem(withIdentifier: AppKitPixabayDownloadsItem.reuseIdentifier, for: path)
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        controller.loadViewIfNeeded(); controller.view.frame = bounds
        controller.collection.register(AppKitPixabayDownloadsItem.self, forItemWithIdentifier: AppKitPixabayDownloadsItem.reuseIdentifier)
        controller.setCellVisible = { cell, state in
                let visible = state != nil
            guard let card = cell as? AppKitPixabayDownloadsItem else { return }
            if visible { card.beginDisplayingThumbnail() } else { card.endDisplayingThumbnail() }
        }
        controller.onViewport = { [weak self] visible, prefetch, _ in self?.demand.updateViewport(visible: visible, prefetch: prefetch) }
        addSubview(controller.view)
        controller.update(page: .downloads, items: demand.content(), selection: .init(), preferredColumns: 5,
            permitsDragging: false, scrollAnchor: nil)
        controller.view.layoutSubtreeIfNeeded()
    }
    required init?(coder: NSCoder) { nil }
    var cards: [AppKitPixabayDownloadsItem] { controller.collection.visibleItems().compactMap { $0 as? AppKitPixabayDownloadsItem } }
}
@MainActor final class AppKitPixabayBrowserContainerView: NSView {
    let collectionView = DemandCollection()
    let service = PixabayService()
    let flowLayout = NSCollectionViewFlowLayout()
    var orderedIDs = Array(0..<60)
    var lastPrioritizedVisibleIDs: [Int]?
    var lastPrioritizedRequest: ThumbnailRequest?
    var thumbnailRequest: ThumbnailRequest? { .init(width: 512, height: 512, mode: .fill) }
    var isThumbnailDemandUpdateScheduled = false
    var thumbnailWindowObservation: NSKeyValueObservation?
    var thumbnailWindowObservers: [NSObjectProtocol] = []
    // BROWSER_LIFECYCLE
    // BROWSER_DEMAND_METHODS
}

private enum Failure: Error { case assertion(String) }
@MainActor private func expect(_ condition: Bool, _ name: String) throws {
    if !condition { throw Failure.assertion(name) }
}
@MainActor private func pump(_ seconds: TimeInterval = 0.03) {
    let until = Date().addingTimeInterval(seconds)
    while Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.002)) }
}
@MainActor private func eventually(_ name: String, _ condition: () -> Bool) throws {
    for _ in 0..<500 { if condition() { return }; pump(0.002) }
    throw Failure.assertion("timeout: " + name)
}
@main private struct PixabayGridThumbnailDemandHarness {
    @MainActor static func pixabay() throws {
        let service = PixabayService()
        service.seed()
        let cache = OnlineImageThumbnailCache.shared
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 512, height: 512, mode: .fill))
        try eventually("near request") { service.requestCount(27) == 1 }
        try expect(cache.targets[service.items[27].previewThumbnailURL!] == .init(width: 512, height: 512, mode: .fill), "remote preheat lost its grid request")
        let requestID = service.requestID(27)
        service.prioritizeVisibleItemIDs([27, 28], request: .init(width: 512, height: 512, mode: .fill))
        try expect(service.requestID(27) == requestID, "near->visible removed producer lease")
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 512, height: 512, mode: .fill))
        cache.complete(service.items[27].previewThumbnailURL!, image: NSImage(size: NSSize(width: 1, height: 1)))
        try eventually("near completes") { service.requestCompleted(27) }
        cache.ready.removeAll()
        try expect(service.thumbnailPrefetchNeedsRefresh(), "identical viewport failed to notice decoded eviction")
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 512, height: 512, mode: .fill))
        try eventually("evicted ready preheated again") { service.requestCount(27) == 2 }
        cache.complete(service.items[28].previewThumbnailURL!, image: nil)
        try eventually("bad source completes") { service.requestCompleted(28) }
        let failuresBefore = service.requestCount(28)
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 512, height: 512, mode: .fill)); pump()
        try expect(service.requestCount(28) == failuresBefore, "terminal bad source retried without new epoch")
        cache.generation += 1
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 512, height: 512, mode: .fill))
        try eventually("clear permits bad source retry") { service.requestCount(28) == failuresBefore + 1 }
        service.cancelThumbnailPrefetch()
        cache.drain()
        let countBeforeResize = service.requestCount(27)
        service.prioritizeVisibleItemIDs([25, 26], request: .init(width: 320, height: 320, mode: .fill))
        try eventually("new grid target replaces old lease") { service.requestCount(27) == countBeforeResize + 1 }
        try expect(cache.targets[service.items[27].previewThumbnailURL!] == .init(width: 320, height: 320, mode: .fill), "resized preheat retained the old target")
        service.cancelThumbnailPrefetch(); cache.drain()

        // The same Swift String under canonical comparison can produce a
        // different URL. Changing a row must still follow URL identity.
        let original = "https://fixture.test/café.jpg"
        let replacement = "https://fixture.test/cafe\u{0301}.jpg"
        let originalURL = URL(string: original)!
        let replacementURL = URL(string: replacement)!
        let request = ThumbnailRequest(width: 512, height: 512, mode: .fill)
        service.browseRows.merge([.init(id: 27, previewThumbnailURL: originalURL, thumbnailURLSource: original)])
        service.prioritizeVisibleItemIDs([25, 26], request: request)
        try eventually("original source requested") { cache.pending.values.contains { $0.url == originalURL } }
        let originalRequest = service.requestID(27)
        service.prioritizeVisibleItemIDs([25, 26], request: request)
        try expect(service.requestID(27) == originalRequest, "same authored source must retain the producer")
        service.browseRows.merge([.init(id: 27, previewThumbnailURL: replacementURL, thumbnailURLSource: replacement)])
        service.prioritizeVisibleItemIDs([25, 26], request: request)
        try expect((service.requestID(27) == originalRequest) == (replacementURL == originalURL),
            "source edits must keep the original URL equivalence boundary, not Swift String equivalence")
        if replacementURL != originalURL {
            try eventually("replacement source requested") { cache.pending.values.contains { $0.url == replacementURL } }
            cache.complete(originalURL, image: NSImage(size: NSSize(width: 1, height: 1)))
            pump()
            try expect(!service.requestCompleted(27), "old source must not complete the new request")
            cache.complete(replacementURL, image: NSImage(size: NSSize(width: 1, height: 1)))
            try eventually("new source completed") { service.requestCompleted(27) }
        }
        service.cancelThumbnailPrefetch(); cache.drain()
    }

    @MainActor static func lifecycle() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 500, height: 500),
            styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let ancestor = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 500))
        window.contentView = ancestor
        window.orderFront(nil)
        let pixabay = AppKitPixabayBrowserContainerView(frame: ancestor.bounds)
        pixabay.service.seed()
        let pixabayCard = AppKitPixabayBrowserItem()
        pixabay.collectionView.cards = [pixabayCard]
        ancestor.addSubview(pixabay)
        pixabay.viewDidUnhide(); pump()
        try eventually("online mounted demand") { pixabay.service.pendingCount > 0 }
        let oldBegins = pixabayCard.begins
        ancestor.isHidden = true; pump()
        try expect(pixabay.service.pendingCount == 0 && pixabayCard.ends > 0,
            "ancestor hide did not cancel online near and visible")
        let hiddenBegins = pixabayCard.begins
        window.miniaturize(nil)
        try eventually("window miniaturized") { window.isMiniaturized }
        window.deminiaturize(nil)
        try eventually("window restored") { !window.isMiniaturized && window.isVisible }
        pump()
        try expect(pixabay.service.pendingCount == 0 && pixabayCard.begins == hiddenBegins,
            "window restore restarted hidden online category")
        ancestor.isHidden = false; pump()
        try expect(pixabay.service.pendingCount > 0 && pixabayCard.begins > oldBegins,
            "ancestor unhide did not restore online unfinished and near")
        window.orderOut(nil); pump()
        try expect(pixabay.service.pendingCount == 0, "actual orderOut did not pause online")
        let orderedBegins = pixabayCard.begins
        window.orderFront(nil); pump()
        try expect(pixabay.service.pendingCount > 0 && pixabayCard.begins > orderedBegins,
            "actual orderIn did not resume online")
        pixabay.removeFromSuperview(); pump()
        try expect(pixabay.service.pendingCount == 0, "detached online retained leases")
        OnlineImageThumbnailCache.shared.drain()

        let probe = DownloadsDemandProbe(), cache = PixabayDownloadedThumbnailStore.sharedCache
        probe.apply()
        try eventually("download near") { cache.generations["source-27", default: 0] == 1 }
        let token = probe.cancellation(27)!
        probe.apply(visible: [27, 28], near: [29, 26, 30, 25, 31, 24])
        try expect(probe.cancellation(27) === token && !token.cancelled, "download near->visible cancelled old producer")
        probe.apply()
        cache.complete("source-27", image: NSImage(size: NSSize(width: 1, height: 1)))
        cache.ready.removeAll()
        probe.apply()
        try expect(cache.generations["source-27", default: 0] == 2, "evicted downloaded preview not preheated")
        cache.complete("source-28", image: nil)
        let badLoads = cache.loads["source-28", default: 0]
        probe.apply()
        try expect(cache.loads["source-28", default: 0] == badLoads, "terminal failure repeatedly entered the cache")
        probe.set(.init(id: 27, localURL: URL(fileURLWithPath: "/owned/27.mp4"), fileSize: 100, thumbnailSourceKey: "replacement-27"))
        cache.actualKeys["replacement-27"] = "live-27"
        probe.apply()
        try expect(cache.generations["live-27", default: 0] == 1, "source replacement reused scan hint instead of live preview key")
        cache.complete("live-27", image: NSImage(size: NSSize(width: 1, height: 1)))
        probe.apply()
        try expect(cache.loads["live-27", default: 0] == 1, "actual ready key was lost and reloaded every viewport")
        cache.ready.removeValue(forKey: "live-27")
        probe.apply()
        try expect(cache.generations["live-27", default: 0] == 2, "actual key eviction did not reheat")
        let sourceInvalidatedLease = probe.cancellation(27)!
        cache.invalidate("live-27")
        try expect(!sourceInvalidatedLease.cancelled, "source invalidation incorrectly cancelled a consumer")
        probe.apply()
        try expect(cache.generations["live-27", default: 0] == 3 && sourceInvalidatedLease.cancelled,
            "uncached source-invalidated completion did not reheat through the original viewport owner")
        probe.cancellation(27)?.cancel()
        probe.apply()
        try expect(cache.generations["live-27", default: 0] == 4, "cancelled consumer could not retry")
        let unpreparedURL = URL(fileURLWithPath: "/fixture/unprepared-29.mp4")
        probe.set(.init(id: 29, localURL: unpreparedURL, fileSize: 0, thumbnailSourceKey: nil))
        probe.apply()
        try expect(cache.loads[unpreparedURL.path, default: 0] == 1, "missing scan hint could not request")
        let movedURL = URL(fileURLWithPath: "/fixture/moved-29.mp4")
        probe.set(.init(id: 29, localURL: movedURL, fileSize: 0, thumbnailSourceKey: nil))
        probe.apply()
        try expect(cache.loads[movedURL.path, default: 0] == 1, "missing hint hid same-id source path replacement")
        probe.updateViewport(visible: [], prefetch: [])
        let downloads = UnifiedDownloadsDemandView(frame: ancestor.bounds)
        ancestor.addSubview(downloads); pump()
        try eventually("mounted actual unified downloads grid") { !downloads.demand.prefetches.isEmpty && !downloads.cards.isEmpty }
        let downloadedCard = downloads.cards.first!
        let starts = downloadedCard.begins
        let oldTokens = downloads.demand.prefetches.keys.compactMap { Int($0.sourceID) }.compactMap(downloads.demand.cancellation)
        ancestor.isHidden = true; pump()
        try expect(downloads.demand.prefetches.isEmpty && oldTokens.allSatisfy(\.cancelled)
            && downloadedCard.ends > 0, "ancestor hide did not cancel downloaded near and visible")
        ancestor.isHidden = false
        try eventually("unhide restores downloaded near and unfinished visible") {
            !downloads.demand.prefetches.isEmpty && downloadedCard.begins > starts
        }
        window.orderOut(nil); pump()
        try expect(downloads.demand.prefetches.isEmpty, "actual orderOut did not pause downloads")
        let orderedDownloadBegins = downloadedCard.begins
        window.orderFront(nil)
        try eventually("actual orderIn resumes downloads") {
            !downloads.demand.prefetches.isEmpty && downloadedCard.begins > orderedDownloadBegins
        }
        downloads.removeFromSuperview(); pump()
        try expect(downloads.demand.prefetches.isEmpty, "detached downloaded retained interests")
        window.close()
    }
    static func main() async throws {
        try pixabay()
        try lifecycle()
        print("{\"onlineEvictionFailureAndNearVisible\":true,\"downloadEvictionSourceAndNearVisible\":true,\"ancestorHideUnhideAndDetach\":true}")
    }
}
