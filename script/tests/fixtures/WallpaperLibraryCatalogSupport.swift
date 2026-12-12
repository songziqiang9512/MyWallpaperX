import AppKit
import Combine
import Foundation
import ImageIO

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
    static var unionBuilds = 0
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
final class WallpaperManager {
    var videoLibrary: WallpaperManager { self }
    @Published var wallpapers: [VideoWallpaper] = []
    @Published var didFinishInitialIndexLoad = false
    var wallpaperIndexSaveEpoch: UInt64 = 0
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
    // DECLARED_WEB_ENTRY
    // LOAD_WEB_PROJECT
    // STEAM_LAUNCH_ADMISSION
    nonisolated func loadDecodedWebProject(for record: SteamWorkshopDownloadRecord) -> SteamWorkshopProject? {
        Self.loadWorkshopProject(from: record.projectFileURL)
    }
}

nonisolated private func onlineStatuses(_ status: WallpaperSourceScanStatus) -> [OnlineImageSource: WallpaperSourceScanStatus] {
    Dictionary(uniqueKeysWithValues: OnlineImageSource.allCases.map { ($0, status) })
}
