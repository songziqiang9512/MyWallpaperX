import AppKit

struct VideoWallpaper {
    let id: String
    let path: String
    let thumbnailPath: String?
    var displayTitle: String { id }
    var fileSize: Int? { nil }
    var duration: Int? { nil }
    var resolution: String? { nil }
}

/// The fixture controls the real provider's existing derived-asset boundary.
/// ImageIO, image cache, consumer leases and disk publication stay production.
final class WallpaperManager {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var counts: [Data: Int] = [:]
    var wallpapers: [VideoWallpaper] = []
    var preparedIDs: [String] = []
    var blockedID: String?
    func count(_ id: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[Data(id.utf8), default: 0] }
    func normalizedPath(_ path: String) -> String { path }
    func pathExists(_ path: String) -> Bool { !path.contains("absent") }
    func isThumbnailGenerationInFlight(for path: String) -> Bool { false }
    func hasRecentThumbnailGenerationFailure(for path: String) -> Bool { false }
    func currentCacheGeneration() -> UInt64 { 0 }
    var videoLibrary: WallpaperManager { self }
    var wallpaperIndexSaveEpoch: UInt64 { 0 }
    func ensurePreviewAssetsForWallpaper(_ wallpaper: VideoWallpaper, request: ThumbnailRequest? = nil, expectedGeneration: UInt64? = nil, expectedIndexEpoch: UInt64, completion: ((VideoThumbnailAsset?) -> Void)? = nil) { preparedIDs.append(wallpaper.id); completion?(nil) }
    func lookupThumbnail(for wallpaper: VideoWallpaper) -> (asset: VideoThumbnailAsset?, canGenerate: Bool) {
        lock.lock(); counts[Data(wallpaper.id.utf8), default: 0] += 1
        let block = blockedID == wallpaper.id
        if block { blockedID = nil }
        lock.unlock()
        if block { entered.signal(); release.wait() }
        guard let path = wallpaper.thumbnailPath, FileManager.default.fileExists(atPath: path) else { return (nil, pathExists(wallpaper.path)) }
        return (VideoThumbnailAsset(path: path, nativeSize: nil, isGenerated: false), false)
    }
}

@main struct VideoThumbnailPrefetchChecks {
    @MainActor static func main() throws {
        let root = ProcessInfo.processInfo.environment["VIDEO_DEMAND_ROOT"]!
        let path = root + "/thumb.png"
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        let a = VideoWallpaper(id: "A", path: root + "/a.mp4", thumbnailPath: path)
        let b = VideoWallpaper(id: "B", path: root + "/b.mp4", thumbnailPath: path + ".missing")
        let manager = WallpaperManager()
        manager.blockedID = a.id
        let provider = AppKitThumbnailProvider(wallpaperManager: manager)
        var checks: [String: Bool] = [:]
        func pump(_ test: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(5)
            while !test(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            return test()
        }
        provider.replacePrefetch(with: [a, a])
        checks["controlledSourceValidationEntered"] = manager.entered.wait(timeout: .now() + 2) == .success
        // A's visible card still has to validate its source. Preserve its
        // already-started prefetch until that consumer actually joins.
        provider.replacePrefetch(with: [], retainingVisible: [a])
        provider.replacePrefetch(with: [b], retainingVisible: [a])
        // Drive removal through the same next-viewport update as the grid.
        provider.replacePrefetch(with: [], retainingVisible: [a])
        manager.release.signal()
        checks["nearToVisibleHandoffKeepsCurrentProducer"] = pump {
            VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: path) != nil
        }
        checks["removedDemandSkipsQueuedSourceValidation"] = manager.count(b.id) == 0
        // Published pixels can still be held by the producer until its disk write retires.
        checks["prefetchRetiredBeforeMemoryRelease"] = pump {
            provider.hasFinishedPrefetch(a.id) && VideoLibraryThumbnailStore.sharedCache.isIdle
        }
        VideoLibraryThumbnailStore.sharedCache.releaseDecodedImages()
        provider.replacePrefetch(with: [a])
        checks["completedNearbyLeaseRewarmsAfterMemoryRelease"] = pump {
            VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: path) != nil
        } && manager.count(a.id) == 2
        // A's validation on the same serial queue drains any accidental
        // prefetch of B, which is visible but was not requested as a neighbor.
        provider.replacePrefetch(with: [], retainingVisible: [a, b])
        var image: NSImage?
        provider.loadThumbnail(for: a) { image = $0 }
        checks["visibleConsumerReusesReadyPixelsAfterValidation"] = pump { image != nil } && manager.count(a.id) == 3
        checks["visibleOnlyDoesNotStartNewPrefetch"] = manager.count(b.id) == 0
        let countBeforeRevision = manager.count(a.id)
        provider.replacePrefetch(with: [a], sourceRevisions: [Data(a.id.utf8): "replacement"])
        checks["changedSourceRevisionRevalidatesOtherwiseUnchangedPrefetch"] =
            pump { manager.count(a.id) == countBeforeRevision + 1 }
        let card = VideoCardProbe()
        func configure(_ wallpaper: VideoWallpaper) {
            card.configure(wallpaper: wallpaper, isSelected: false, isPlaying: false,
                multiSelectMode: false, wallpaperManager: manager, thumbnailProvider: provider)
        }
        let readyBeforeConfigure = VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: path)
        configure(a)
        checks["warmCardDisplaysReadyPixelsInConfigureTurn"] = readyBeforeConfigure != nil && card.thumbnailImageView.image === readyBeforeConfigure
        checks["warmCardDoesNotFlashLoadingLabel"] = card.placeholderLabel.isHidden && pump { card.thumbnailImageView.image != nil }
        let warmValidationFinished = pump { !card.thumbnailRequestIsPending }
        VideoLibraryThumbnailStore.sharedCache.remove(forKey: path)
        let clearedCard = VideoCardProbe()
        clearedCard.setThumbnailVisible(false)
        clearedCard.configure(wallpaper: a, isSelected: false, isPlaying: false,
            multiSelectMode: false, wallpaperManager: manager, thumbnailProvider: provider)
        checks["explicitCacheRemovalCannotProvideWarmPixelsToANewCard"] = warmValidationFinished
            && VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: path) == nil
            && clearedCard.thumbnailImageView.image == nil && clearedCard.thumbnailRequestIsPending
        let slow = VideoWallpaper(id: "slow", path: root + "/slow.mp4", thumbnailPath: path + ".slow")
        try FileManager.default.copyItem(atPath: path, toPath: slow.thumbnailPath!)
        manager.blockedID = slow.id
        configure(slow)
        checks["differentResourceClearsPreviousPixelsImmediately"] = card.thumbnailImageView.image == nil
            && manager.entered.wait(timeout: .now() + 2) == .success
        checks["coldCardStartsWithoutLoadingFlash"] = card.placeholderLabel.isHidden
        RunLoop.main.run(until: Date().addingTimeInterval(0.14))
        checks["realSlowRequestShowsLoadingAfterDelay"] = !card.placeholderLabel.isHidden
        configure(a)
        manager.release.signal()
        checks["fastReturnRejectsOldDelayedCardAndTimer"] = pump { card.thumbnailImageView.image != nil }
            && card.currentWallpaperID == a.id && card.placeholderLabel.isHidden
        manager.blockedID = slow.id
        configure(slow)
        _ = manager.entered.wait(timeout: .now() + 2)
        let offscreenLease = card.imageCancellation!
        card.setThumbnailVisible(false)
        checks["offscreenCardReleasesItsPendingConsumer"] = offscreenLease.cancelled
        configure(a)
        manager.release.signal()
        checks["hiddenCardDoesNotStartNewSourceValidation"] = card.currentWallpaperID == a.id && card.imageCancellation == nil
        card.setThumbnailVisible(true)
        checks["reshowResumesLatestUnfinishedCard"] = pump { card.thumbnailImageView.image != nil } && card.currentWallpaperID == a.id
        let beforeReadyHide = manager.count(a.id)
        card.setThumbnailVisible(false); card.setThumbnailVisible(true)
        checks["readyCardDoesNotReloadOnHideReshow"] = manager.count(a.id) == beforeReadyHide
        configure(VideoWallpaper(id: "absent", path: root + "/absent.mp4", thumbnailPath: nil))
        let missingFileLabel = String(localized: "Check the file path")
        checks["actualFailureAppearsImmediately"] = pump { card.placeholderLabel.stringValue == missingFileLabel }
            && !card.placeholderLabel.isHidden && card.thumbnailImageView.image == nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.14))
        checks["failureCannotBeOverwrittenByDelayedLoading"] = card.placeholderLabel.stringValue == missingFileLabel
        let unicodeA = VideoWallpaper(id: "é", path: root + "/nfc.mp4", thumbnailPath: path + ".nfc")
        let unicodeB = VideoWallpaper(id: "e\u{301}", path: root + "/nfd.mp4", thumbnailPath: path + ".nfd")
        try FileManager.default.copyItem(atPath: path, toPath: unicodeA.thumbnailPath!)
        try FileManager.default.copyItem(atPath: path, toPath: unicodeB.thumbnailPath!)
        manager.blockedID = unicodeA.id
        provider.replacePrefetch(with: [unicodeA])
        checks["opaquePrefetchFirstValidationStarts"] = manager.entered.wait(timeout: .now() + 2) == .success
        provider.replacePrefetch(with: [unicodeA, unicodeB])
        manager.release.signal()
        checks["opaqueUnicodePrefetchLeasesDoNotCancelEachOther"] = pump {
            VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: unicodeA.thumbnailPath!) != nil
                && VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: unicodeB.thumbnailPath!) != nil
        } && manager.count(unicodeA.id) == 1 && manager.count(unicodeB.id) == 1
        try FileManager.default.removeItem(atPath: path)
        var finished = false
        provider.loadThumbnail(for: a) { image = $0; finished = true }
        checks["deletedDerivedAssetCannotReviveReadyMemoryImage"] = pump { finished } && image == nil
        provider.cancelAllPrefetch()
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
