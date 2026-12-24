import AppKit
import Combine
import Foundation
import ImageIO
import Synchronization

// STATIC_IMAGE_MODEL
// CONTENT_RATING_SUPPORT
// CATALOG_VALUE
// JOB_STATE
// JOB_VALUE
// HISTORY_OUTCOME
// HISTORY_VALUE
// WEB_PROJECT_GENERAL
// WEB_PROJECT

@MainActor enum CatalogVisibleFilterProbe {
    static var videoScans: Int { CatalogFileProbe.shared.scans.visits["selection-videoLibrary", default: 0] }
    static var imageScans: Int { CatalogFileProbe.shared.scans.visits["selection-staticImageLibrary", default: 0] }
    static var peerDifferences = 0
    static var videoProjections: Int { CatalogFileProbe.shared.scans.visits["video-projection", default: 0] }
    nonisolated static func noteVideoProjection() { CatalogFileProbe.shared.noteScan("video-projection") }
    static var publishEntries = 0
    static var installEntries = 0
}

// Observe real file workers and pure visible scans. Barriers hold their
// actual entry without substituting results.
nonisolated final class CatalogFileProbe: @unchecked Sendable {
    static let shared = CatalogFileProbe()
    private let lock = NSLock()
    private var nextBarrier: DispatchSemaphore?
    private var recording = false
    private var active = 0
    private var maximum = 0
    private var total = 0
    private var stayedOffMain = true
    private var scanVisits: [String: Int] = [:]
    private var mainScans = Set<String>()
    private var nextScanBarrier: (String, DispatchSemaphore)?
    func holdScan(_ key: String) -> DispatchSemaphore {
        lock.lock(); defer { lock.unlock() }
        let barrier = DispatchSemaphore(value: 0)
        nextScanBarrier = (key, barrier)
        return barrier
    }
    func noteScan(_ key: String) {
        lock.lock()
        scanVisits[key, default: 0] += 1
        if Thread.isMainThread { mainScans.insert(key) }
        let barrier = nextScanBarrier.flatMap { $0.0 == key ? $0.1 : nil }
        if barrier != nil { nextScanBarrier = nil }
        lock.unlock()
        barrier?.wait()
    }
    func resetScans(_ key: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let key { scanVisits[key] = 0; mainScans.remove(key) }
        else { scanVisits.removeAll(); mainScans.removeAll() }
    }
    var scans: (visits: [String: Int], onMain: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        return (scanVisits, mainScans)
    }
    func holdNext() -> DispatchSemaphore {
        lock.lock(); defer { lock.unlock() }
        let barrier = DispatchSemaphore(value: 0)
        nextBarrier = barrier; recording = true; maximum = 0; total = 0
        return barrier
    }
    func begin() -> Bool {
        lock.lock()
        guard recording else { lock.unlock(); return false }
        active += 1; total += 1; maximum = max(maximum, active)
        stayedOffMain = stayedOffMain && !Thread.isMainThread
        let barrier = nextBarrier; nextBarrier = nil
        lock.unlock()
        barrier?.wait()
        return true
    }
    func end(_ observed: Bool) {
        guard observed else { return }
        lock.lock(); active -= 1; lock.unlock()
    }
    var snapshot: (active: Int, maximum: Int, total: Int, offMain: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (active, maximum, total, stayedOffMain)
    }
    func stop() { lock.lock(); recording = false; lock.unlock() }
}

nonisolated final class CatalogSteamIOProbe: @unchecked Sendable {
    static let shared = CatalogSteamIOProbe()
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func note(_ entry: String) { lock.lock(); counts[entry, default: 0] += 1; lock.unlock() }
    func reset() { lock.lock(); counts.removeAll(); lock.unlock() }
    var snapshot: [String: Int] { lock.lock(); defer { lock.unlock() }; return counts }
}

// Pure provider leaves only: no live singleton, network, UI or runtime starts.
nonisolated struct SteamWorkshopStagingLeaseIdentity: Codable, Equatable {}
nonisolated struct SteamWorkshopStagedReceipt: Codable, Equatable {}
nonisolated struct SteamWorkshopLibraryCommit: Codable, Equatable {}
final class VideoLibraryIndex {
    @Published var wallpapers: [VideoWallpaper] = []
    @Published var didFinishInitialIndexLoad = false
    // VIDEO_METADATA_RECEIPT
}
nonisolated let catalogHeaderReady = DispatchSemaphore(value: 0)
nonisolated let catalogHeaderRelease = DispatchSemaphore(value: 0)
final class SILService {
    @Published var wallpapers: [SILWallpaper] = []
    var persistenceURL = URL(fileURLWithPath: "/unused-catalog-index")
    var metadataLoadGeneration: UInt64 = 0
    func save() {}
    // IMAGE_METADATA_RECEIPT
}
final class PixabayService {
    @Published var downloadedContent = PixabayDownloadedContentSnapshot(revision: 0, entries: [], status: .initial)
    @Published var items: [PixabayVideoItem] = []
    @Published var downloadProgressByID: [Int: Double] = [:]
    var refreshRequests = 0
    @discardableResult func refreshDownloadedContent() -> Task<Void, Never> {
        refreshRequests += 1
        return Task {}
    }
}
final class CatalogJobs {
    @Published var jobs: [SteamDownloadJob] = []
    @Published var history: [SteamDownloadHistoryEntry] = []
}
final class CatalogAuth { @Published var steamId: String? = "account-A" }
final class SteamWorkshopService {
    @Published var downloads: [SteamWorkshopDownloadRecord] = []
    @Published var hasCompletedInstalledLibraryLoad = false
    @Published var browserItems: [SteamWorkshopBrowserItem] = []
    func latestDownloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { downloads.first { $0.id.utf8.elementsEqual(id.utf8) } }
    var replayRecords: [String: SteamWorkshopDownloadRecord] = [:]
    var replayReads: [String] = []
    func installedRecordForLaunchReplay(itemID: String) -> SteamWorkshopDownloadRecord? {
        replayReads.append(itemID)
        return replayRecords[itemID]
    }
    let downloadJobStore = CatalogJobs()
    let steamAuth = CatalogAuth()
    let downloadProgressStore = SteamWorkshopDownloadProgressStore()
    // DOWNLOAD_EXCLUSION_FACTS
    // DOWNLOAD_FAILURE_HISTORY
    // DOWNLOAD_ACCOUNT
    // WEB_ENTRY_VALIDATION
    // LOAD_WEB_PROJECT
    // STEAM_LAUNCH_ADMISSION
    nonisolated func loadDecodedWebProject(for record: SteamWorkshopDownloadRecord) -> SteamWorkshopProject? {
        Self.loadWorkshopProject(from: record.projectFileURL)
    }
}

nonisolated private func onlineStatuses(_ status: WallpaperSourceScanStatus) -> [OnlineImageSource: WallpaperSourceScanStatus] {
    Dictionary(uniqueKeysWithValues: OnlineImageSource.allCases.map { ($0, status) })
}

/// Exercise a warmed catalog plus real settled file facts in one native turn.
@MainActor
func checkCatalogWarmVideoSlots(_ controller: WallpaperLibraryCatalogController, root: URL) async throws -> [String: Bool] {
    let original = root.appendingPathComponent("warm-video-slots #.mp4")
    let missing = root.appendingPathComponent("not-a-warm-video.mp4")
    try Data([1, 2]).write(to: original)
    let row = VideoWallpaper(id: "é", title: "réel", path: original.path,
        thumbnailPath: "é.jpg", lastUsed: Date(timeIntervalSinceReferenceDate: 1), fileSize: 2,
        duration: 7, resolution: "1920x1080", firstIndexedAt: Date(timeIntervalSinceReferenceDate: 2))
    var other = VideoWallpaper(id: "e\u{301}", title: "opaque peer", path: missing.path)
    let stable = VideoWallpaper(id: "three", title: "third", path: original.path)
    controller.replaceVideos([row, other, stable], loaded: true)
    await controller.videoTask?.value
    let before = controller.catalog.videos, revision = controller.catalog.revision
    var notDisplayed = row
    notDisplayed.staticFramePath = "frame.jpg"
    notDisplayed.tags = ["tag"]
    notDisplayed.isFavorite.toggle()
    CatalogFileProbe.shared.resetScans("video-projection")
    controller.replaceVideos([notDisplayed, other, stable], loaded: true)
    let echo = CatalogVisibleFilterProbe.videoProjections == 0 && controller.videoTask == nil
        && controller.catalog.revision == revision && controller.catalog.videos == before
    let composed = "é", decomposed = "e\u{301}"
    let edited = VideoWallpaper(id: composed, title: "re\u{301}el", path: original.path, thumbnailPath: decomposed + ".jpg",
        lastUsed: row.lastUsed, fileSize: row.fileSize, duration: row.duration,
        resolution: row.resolution, firstIndexedAt: row.firstIndexedAt)
    controller.replaceVideos([edited, other, stable], loaded: true)
    let unpublished = CatalogVisibleFilterProbe.videoProjections == 1 && controller.videoTask == nil
        && controller.catalog.revision == revision && controller.catalog.videos[0].title.utf8.elementsEqual(row.title.utf8)
    other.lastUsed = .distantPast
    CatalogFileProbe.shared.resetScans("video-projection")
    controller.replaceVideos([edited, other, stable], loaded: true)
    let published = CatalogVisibleFilterProbe.videoProjections == 2 && controller.videoTask == nil
        && controller.catalog.videos[0].title.utf8.elementsEqual(edited.title.utf8)
        && controller.catalog.videos[0].metadata.thumbnailPath?.utf8.elementsEqual(edited.thumbnailPath!.utf8) == true
        && controller.catalog.videos.map(\.publishedAvailability) == [.available, .unavailable, .available]
    CatalogFileProbe.shared.resetScans("video-projection")
    controller.replaceVideos([stable, other, edited], loaded: true)
    let reorder = CatalogVisibleFilterProbe.videoProjections == 0 && controller.videoTask == nil
        && controller.catalog.videos.map(\.providerReference.sourceID).map { Array($0.utf8) }
            == [stable.id, other.id, edited.id].map { Array($0.utf8) }
    let duplicate = VideoWallpaper(id: composed, title: "other path", path: missing.path)
    controller.replaceVideos([stable, duplicate, edited], loaded: true)
    await controller.videoTask?.value
    let duplicatesStillIndependent = controller.localPositions[.videoLibrary]?[.init(provider: .videoLibrary, sourceID: composed)] == [1, 2]
        && controller.catalog.videos.map(\.publishedAvailability) == [.available, .unavailable, .available]
    CatalogFileProbe.shared.resetScans("video-projection")
    try FileManager.default.removeItem(at: original)
    controller.refreshVideos = true
    controller.replaceVideos([stable, duplicate, edited], loaded: true)
    await controller.videoTask?.value
    return [
        "video-warm-slots-do-not-reproject-unpublished-fields": echo,
        "video-warm-slot-checks-noncanonical-text-before-same-publication": unpublished && published,
        "video-reordered-original-ids-keep-published-cards-and-rebuild-positions": reorder,
        "video-warm-unique-reuse-never-collapses-repeated-id-or-file-check":
            duplicatesStillIndependent && CatalogVisibleFilterProbe.videoProjections == 6
                && controller.catalog.videos.allSatisfy { !$0.publishedAvailability.isAvailable },
    ]
}

// The provisional catalog is a display receipt, not a finished file check.
@MainActor
func checkCatalogProvisionalImagePaths(_ controller: WallpaperLibraryCatalogController, root: URL) async throws -> [String: Bool] {
    let directory = root.appendingPathComponent("folder é #100%", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let picture = directory.appendingPathComponent("e\u{301} %20.png")
    try Data([1, 2]).write(to: picture)
    let link = root.appendingPathComponent("SIL directory link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
    let missing = directory.appendingPathComponent("missing.png")
    let paths = [picture.path, directory.path, directory.path + "/", link.path, missing.path]
    let decoder = JSONDecoder()
    let values = try paths.enumerated().map { offset, path in
        try decoder.decode(SILWallpaper.self, from: JSONSerialization.data(withJSONObject: [
            "id": "path-kind-\(offset)", "path": path, "title": "same title", "tags": [], "lastUsed": 0, "addedAt": 123,
            "pixelWidth": 40, "pixelHeight": 30]))
    }
    let previousRevision = controller.catalog.revision
    controller.replaceImages(values)
    let provisional = controller.catalog.images
    let sourceRevision = controller.revisions[.staticImageLibrary]
    let keepsProvisionalPaths = controller.catalog.revision == previousRevision &+ 1 && provisional.count == paths.count
        && sourceRevision != controller.publishedRevisions[.staticImageLibrary]
        && provisional.map(\.providerReference.sourceID) == values.map(\.id)
        && provisional.allSatisfy { $0.publishedAvailability == .available }
        && zip(provisional, paths).allSatisfy { item, path in
            item.locator.path?.utf8.elementsEqual(URL(fileURLWithPath: path).path.utf8) == true
        }
    await controller.imageTask?.value
    let checked = controller.catalog.images
    let checkedRevision = controller.publishedRevisions[.staticImageLibrary]
    var edited = values
    edited[0].title = "Warm metadata change"
    edited[0].pixelWidth = 80
    controller.replaceImages(edited)
    let warm = controller.catalog.images
    await controller.imageTask?.value
    let warmPreservesPath = warm[0].title == edited[0].title && warm[0].metadata.resolutionText == "80×30"
        && zip(warm, checked).allSatisfy { lhs, rhs in
            lhs.providerReference == rhs.providerReference
                && lhs.locator.path?.utf8.elementsEqual(rhs.locator.path?.utf8 ?? "".utf8) == true
                && lhs.publishedAvailability == rhs.publishedAvailability
        } && controller.catalog.images == warm
    var earlier = values[4], later = values[0], separate = values[1]
    earlier.id = "\u{e9}"; later.id = earlier.id; separate.id = "e\u{301}"
    earlier.title = "Earlier"; later.title = "Later"; separate.title = "Separate"
    let repeated = [earlier, separate, later]
    controller.replaceImages(repeated)
    await controller.imageTask?.value
    let catalog = controller.catalog.images
    CatalogFileProbe.shared.resetScans("image-projection")
    let subset = await controller.images.libraryContentItems(from: repeated)
    let projections = CatalogFileProbe.shared.scans
    var checks = try await checkCheckedImageCatalogEchoes(controller, seed: values[0], root: root)
    checks.merge(["image-outcomes-project-on-original-file-worker":
                projections.visits["image-projection"] == repeated.count && !projections.onMain.contains("image-projection"),
            "image-repeated-reference-shares-only-last-receipt-in-catalog-and-subset":
                catalog == subset && catalog.map(\.title) == repeated.map(\.title)
                && catalog.map(\.publishedAvailability) == [.available, .unavailable, .available]
                && catalog.map(\.locator.path) == [picture.path, directory.path, picture.path],
            "image-provisional-path-preserves-legacy-url-path-bytes": keepsProvisionalPaths,
            "image-warm-metadata-change-reuses-normalized-path-without-hiding-new-metadata": warmPreservesPath,
            "image-background-still-checks-file-type-and-existence":
                checkedRevision == sourceRevision
                && checked.map(\.providerReference.sourceID) == values.map(\.id)
                && checked.map(\.publishedAvailability) == [.available, .unavailable, .unavailable, .unavailable, .unavailable]
                && checked.map { $0.capabilities.contains(.play) } == [true, false, false, false, false]]) { _, next in next }
    return checks
}

@MainActor
private func checkCheckedImageCatalogEchoes(_ controller: WallpaperLibraryCatalogController,
                                           seed: SILWallpaper, root: URL) async throws -> [String: Bool] {
    var baseline = (0..<48).map { index in
        var value = seed
        value.id = "checked-image-\(index)"
        return value
    }
    baseline[19].path = root.appendingPathComponent("checked-absent.png").path
    controller.replaceImages(baseline)
    await controller.imageTask?.value
    let settled = controller.catalog.images
    var edited = baseline
    edited[35].title = "Warm title"
    CatalogFileProbe.shared.resetScans("image-projection")
    controller.replaceImages(edited)
    let warm = controller.catalog.images
    let checking = controller.publishedRevisions[.staticImageLibrary] != controller.revisions[.staticImageLibrary]
    await controller.imageTask?.value
    let noWorker = CatalogFileProbe.shared.scans.visits["image-projection", default: 0] == 0
    let warmFacts = checking && controller.publishedRevisions[.staticImageLibrary] == controller.revisions[.staticImageLibrary]
        && controller.catalog.images == warm && warm[35].title == edited[35].title
        && warm[19].publishedAvailability == .unavailable && warm[19] == settled[19]
        && warm[34] == settled[34] && warm[36] == settled[36]
    edited[17].path = seed.path + ".removed"
    CatalogFileProbe.shared.resetScans("image-projection")
    controller.replaceImages(edited)
    await controller.imageTask?.value
    let sparseWorker = CatalogFileProbe.shared.scans.visits["image-projection", default: 0] == 1
    let sparse = controller.catalog.images
    let pathChange = sparse[17].locator.path == edited[17].path
        && sparse[17].publishedAvailability == .unavailable
        && sparse[16] == warm[16] && sparse[18] == warm[18]
        && sparse.map(\.providerReference.sourceID) == edited.map(\.id)
    try Data([44]).write(to: URL(fileURLWithPath: baseline[19].path))
    controller.refreshImages = true
    CatalogFileProbe.shared.resetScans("image-projection")
    controller.replaceImages(edited)
    await controller.imageTask?.value
    let explicit = CatalogFileProbe.shared.scans.visits["image-projection", default: 0] == edited.count
        && controller.catalog.images[19].publishedAvailability == .available
        && controller.catalog.images[17].publishedAvailability == .unavailable
    return ["catalog-still-unchanged-file-facts-avoid-a-second-projection": noWorker,
            "catalog-still-warm-metadata-retains-all-other-feed-facts": warmFacts,
            "catalog-still-sparse-work-is-one-exact-changed-row": sparseWorker,
            "catalog-still-sparse-path-receipt-merges-without-reordering": pathChange,
            "catalog-still-explicit-rescan-rechecks-all-and-adopts-returning-media": explicit]
}

@MainActor
func checkCatalogSteamDuplicateFacts(root: URL, video: URL) async -> [String: Bool] {
    let steam = SteamWorkshopService(), probe = "catalog-steam-off-main-fixture"
    let composed = "é", separate = "e\u{301}", missing = root.appendingPathComponent("missing-duplicate.mp4")
    func record(id: String, video: URL, title: String) -> SteamWorkshopDownloadRecord {
        SteamWorkshopDownloadRecord(id: id, title: title, description: "", tags: [],
            folderURL: video.deletingLastPathComponent(), projectFileURL: nil, ownEntryHTMLURL: nil,
            dependencyHostEntryHTMLURL: nil, dependencyHostFolderURL: nil, entryHTMLURL: nil,
            resolvedWebRootURL: nil, previewURL: nil, sourceVideoURL: video, exportedVideoURL: nil,
            updatedAt: Date(timeIntervalSince1970: 30), sizeText: "", status: .ready, browserItem: nil,
            contentType: .video, dependencyItemID: nil, dependencyStatus: .none,
            createdAt: Date(timeIntervalSince1970: 20), sizeBytes: nil, intentAccountSteamID: nil)
    }
    let rows = [record(id: composed, video: video, title: probe),
                record(id: separate, video: video, title: "separate"),
                record(id: composed, video: missing, title: "last")]
    CatalogFileProbe.shared.resetScans(probe)
    let result = await steam.libraryContentItems(from: rows, jobs: [], account: nil, reusing: [], previousRecords: [])
    let scans = CatalogFileProbe.shared.scans
    return ["steam-cards-project-on-original-file-worker":
                scans.visits[probe] == 1 && !scans.onMain.contains(probe),
            "steam-repeated-reference-shares-only-last-facts-and-preserves-byte-distinct-id":
                result.map(\.title) == rows.map(\.title) && result.map(\.providerReference) == rows.map {
                    WallpaperReference(provider: .steamWorkshop, sourceID: $0.id)
                } && result.map(\.publishedAvailability) == [.unavailable, .available, .unavailable]
                && result.map(\.locator.path) == [missing.path, video.path, missing.path]]
}

@MainActor func checkCatalogPixabayStatus(_ statusSource: PixabayService, entry: PixabayDownloadedEntry) -> [String: Bool] {
    var checks: [String: Bool] = [:]
    let statusCatalog = WallpaperLibraryCatalogController(videoLibrary: VideoLibraryIndex(), images: SILService(),
        steam: SteamWorkshopService(), pixabay: statusSource)
    let initialOnlineItems = statusCatalog.catalog.downloads
    checks["entry-only-content-revision-is-playable-but-does-not-claim-a-successful-source-scan"] =
        initialOnlineItems.count == 1 && initialOnlineItems[0].capabilities.contains(.play)
        && !statusCatalog.catalog.loadedProviders.contains(.pixabay)
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == .initial
    let coldError = WallpaperSourceScanStatus(phase: .failed(message: "Cold source failure"), hasSuccessfulScan: false)
    let beforeColdFailure = statusCatalog.catalog.revision
    statusSource.downloadedContent = .init(revision: 1, entries: [entry], status: coldError)
    checks["phase-only-cold-failure-reaches-catalog-without-hiding-direct-local-entries"] =
        statusCatalog.catalog.revision > beforeColdFailure && statusCatalog.catalog.downloads == initialOnlineItems
        && !statusCatalog.catalog.loadedProviders.contains(.pixabay)
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == coldError
    let readyWarnings = WallpaperSourceScanStatus(phase: .ready(warnings: ["Duplicate local filename"]), hasSuccessfulScan: true)
    statusSource.downloadedContent = .init(revision: 1, entries: [entry], status: readyWarnings)
    checks["phase-only-first-success-publishes-warnings-and-real-readiness-without-new-content"] =
        statusCatalog.catalog.downloads == initialOnlineItems && statusCatalog.catalog.loadedProviders.contains(.pixabay)
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == readyWarnings
    let warmLoading = WallpaperSourceScanStatus(phase: .loading, hasSuccessfulScan: true)
    let beforeWarmLoading = statusCatalog.catalog.revision
    func observedPixabayRows() -> Int { CatalogFileProbe.shared.scans.visits["pixabay-published-row", default: 0] }
    let beforePhaseOnly = observedPixabayRows()
    var phaseOnly = statusSource.downloadedContent
    phaseOnly.update(entries: phaseOnly.entries, completedScan: false, status: warmLoading)
    statusSource.downloadedContent = phaseOnly
    checks["same-source-revision-and-new-phase-reuse-pixabay-catalog-rows"] =
        observedPixabayRows() == beforePhaseOnly && phaseOnly.revision == 1
    checks["warm-loading-remains-playable-and-publishes-a-phase-only-catalog-revision"] =
        statusCatalog.catalog.revision > beforeWarmLoading && statusCatalog.catalog.downloads == initialOnlineItems
        && statusCatalog.catalog.loadedProviders.contains(.pixabay)
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == warmLoading
    let beforeDuplicate = statusCatalog.catalog.revision, beforeDuplicateSource = statusCatalog.revisions[.pixabay]
    statusSource.downloadedContent = .init(revision: 2, entries: [entry], status: warmLoading)
    checks["identical-scan-state-and-content-do-not-repeat-projection-or-catalog-publication"] =
        statusCatalog.catalog.revision == beforeDuplicate && statusCatalog.revisions[.pixabay] == beforeDuplicateSource
    let warmError = WallpaperSourceScanStatus(phase: .failed(message: "Warm source failure"), hasSuccessfulScan: true)
    statusSource.downloadedContent = .init(revision: 2, entries: [entry], status: warmError)
    checks["warm-failure-retains-real-success-readiness-and-original-playable-content"] =
        statusCatalog.catalog.downloads == initialOnlineItems && statusCatalog.catalog.loadedProviders.contains(.pixabay)
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == warmError
    statusSource.downloadedContent = .init(revision: 2, entries: [entry],
        status: .init(phase: .ready(warnings: []), hasSuccessfulScan: true))
    checks["retry-ready-clears-prior-warning-or-failure-through-the-single-snapshot"] =
        statusCatalog.catalog.sourceScanStatuses[.pixabay] == .init(phase: .ready(warnings: []), hasSuccessfulScan: true)
        && statusCatalog.catalog.downloads == initialOnlineItems && statusSource.refreshRequests == 0
    let beforeChangedRows = observedPixabayRows()
    var replacement = entry
    replacement.thumbnailSourceKey = "another-inode-same-path"
    replacement.isAvailable = false
    var latestReceipt = statusSource.downloadedContent
    latestReceipt.update(entries: [replacement], completedScan: true, status: warmLoading)
    statusSource.downloadedContent = latestReceipt
    checks["same-path-new-source-revision-reprojects-new-resource-and-availability"] =
        observedPixabayRows() > beforeChangedRows && statusCatalog.catalog.downloads.count == 1
        && statusCatalog.catalog.downloads.first?.locator.path == initialOnlineItems.first?.locator.path
        && statusCatalog.catalog.downloads.first?.metadata.resourceRevision == "another-inode-same-path"
        && statusCatalog.catalog.downloads.first?.publishedAvailability == .unavailable
        && statusCatalog.catalog.sourceScanStatuses[.pixabay] == warmLoading
    let warmSource = PixabayService()
    warmSource.downloadedContent = .init(revision: 9, entries: [entry], status: warmLoading)
    let lateSubscriber = WallpaperLibraryCatalogController(videoLibrary: VideoLibraryIndex(), images: SILService(),
        steam: SteamWorkshopService(), pixabay: warmSource)
    checks["initial-subscription-to-a-warm-refresh-preserves-real-success-without-waiting-for-next-scan"] =
        lateSubscriber.catalog.loadedProviders.contains(.pixabay)
        && lateSubscriber.catalog.sourceScanStatuses[.pixabay] == warmLoading
        && lateSubscriber.catalog.downloads.count == 1
    return checks
}
