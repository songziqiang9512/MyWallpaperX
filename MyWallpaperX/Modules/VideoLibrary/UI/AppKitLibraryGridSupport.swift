import AppKit
import Foundation

/// 视频库缩略图共享缓存，模式与 SILThumbnailStore 一致：
/// 有界 LRU 内存缓存 + in-flight 去重 + 磁盘层都由 ThumbnailCache 承担。
nonisolated enum VideoLibraryThumbnailStore {
    static let sharedCache = ThumbnailCache(
        label: "com.mywallpaper.videolibrary.thumbnail",
        countLimit: 4096,
        // 网格 + Inspector 共用，128MB 封顶防止长会话膨胀（预算总表见 ThumbnailCache.init 注释）
        totalCostLimit: 128 * 1024 * 1024,
        namespace: "videolibrary"
    )
}

final class AppKitThumbnailProvider {
    private let wallpaperManager: WallpaperManager
    private let cache = VideoLibraryThumbnailStore.sharedCache
    private let decodeQueue = DispatchQueue(
        label: "com.mywallpaper.videolibrary.thumbnail.provider",
        qos: .userInitiated
    )

    init(wallpaperManager: WallpaperManager) {
        self.wallpaperManager = wallpaperManager
    }

    private struct Prefetch {
        let path: String
        let thumbnailPath: String?
        let sourceRevision: String?
        let request: ThumbnailRequest?
        let cancellation: ThumbnailCacheRequestCancellation
        var readyKey: String?
    }
    private var prefetches: [Data: Prefetch] = [:]

    private final class VisiblePreview {
        let wallpaper: VideoWallpaper
        let sourceRevision: String?
        let cancellation = ThumbnailCacheRequestCancellation()
        var isChecking = false
        init(_ wallpaper: VideoWallpaper, sourceRevision: String?) {
            self.wallpaper = wallpaper
            self.sourceRevision = sourceRevision
        }
    }
    // The cache's decoded NSImage is immutable during delivery.
    private nonisolated struct RepairedPixels: @unchecked Sendable { let image: NSImage }
    private var visiblePreviews: [Data: VisiblePreview] = [:]
    var onVisiblePreviewRepair: ((VideoWallpaper, String?, VideoThumbnailAsset) -> Void)?

    deinit {
        prefetches.values.forEach { $0.cancellation.cancel() }
        visiblePreviews.values.forEach { $0.cancellation.cancel() }
    }

    /// Resolve the first byte-exact ID in the live publication. A later
    /// duplicate must not stand in for a changed or missing first row.
    static func currentVideo(withID id: String, in rows: [VideoWallpaper]) -> VideoWallpaper? {
        var target = id
        return target.withUTF8 { expected in
            for index in rows.indices {
                let candidate = rows[index].id.utf8
                let same = candidate.withContiguousStorageIfAvailable { $0.elementsEqual(expected) }
                if same ?? candidate.elementsEqual(expected) { return rows[index] }
            }
            return nil
        }
    }

    static func hasSameThumbnailSource(_ lhs: VideoWallpaper, _ rhs: VideoWallpaper) -> Bool {
        guard lhs.path.utf8.elementsEqual(rhs.path.utf8) else { return false }
        if let a = lhs.thumbnailPath, let b = rhs.thumbnailPath { return a.utf8.elementsEqual(b.utf8) }
        return lhs.thumbnailPath == nil && rhs.thumbnailPath == nil
    }

    /// Visibility grants this provider permission to repair its derived asset.
    /// Repeated geometry/state input retains the same lease and does no I/O.
    func updateVisiblePreviewDemand(with wallpapers: [VideoWallpaper], sourceRevisions: [Data: String] = [:]) {
        guard !wallpapers.isEmpty || !visiblePreviews.isEmpty else { return }
        let identities = wallpapers.map { Data($0.id.utf8) }
        if !visiblePreviews.isEmpty {
            let wanted = Set(identities)
            for id in Array(visiblePreviews.keys) where !wanted.contains(id) {
                visiblePreviews.removeValue(forKey: id)?.cancellation.cancel()
            }
        }
        for (wallpaper, id) in zip(wallpapers, identities) {
            if let old = visiblePreviews[id], old.wallpaper.path == wallpaper.path,
               old.wallpaper.thumbnailPath == wallpaper.thumbnailPath, old.sourceRevision == sourceRevisions[id] { continue }
            visiblePreviews.removeValue(forKey: id)?.cancellation.cancel()
            let demand = VisiblePreview(wallpaper, sourceRevision: sourceRevisions[id])
            visiblePreviews[id] = demand
            checkVisiblePreview(demand, identity: id)
        }
    }

    /// Catalog's existing visible-source cadence can request another check.
    /// This does not own a timer or broaden the current visible scope.
    func repairVisiblePreviews(requestForRepair: ((VideoWallpaper, String?) -> ThumbnailRequest?)? = nil) {
        for (id, demand) in visiblePreviews {
            checkVisiblePreview(demand, identity: id, requestForRepair: requestForRepair)
        }
    }

    private func checkVisiblePreview(_ demand: VisiblePreview, identity: Data,
                                     requestForRepair: ((VideoWallpaper, String?) -> ThumbnailRequest?)? = nil) {
        guard !demand.isChecking, !demand.cancellation.cancelled else { return }
        demand.isChecking = true
        let manager = wallpaperManager
        let snapshot = demand.wallpaper
        let cancellation = demand.cancellation
        let indexEpoch = manager.videoLibrary.wallpaperIndexSaveEpoch
        let generation = manager.currentCacheGeneration()
        decodeQueue.async { [weak self, weak demand] in
            guard !cancellation.cancelled else { return }
            let lookup = manager.lookupThumbnail(for: snapshot)
            let needsPreview = lookup.canGenerate && lookup.asset == nil
            DispatchQueue.main.async { [weak self, weak demand] in
                guard let self, let demand else { return }
                guard !cancellation.cancelled, self.visiblePreviews[identity] === demand, needsPreview,
                      let current = Self.currentVideo(withID: snapshot.id, in: manager.wallpapers),
                      Self.hasSameThumbnailSource(current, snapshot) else {
                    demand.isChecking = false
                    return
                }
                // The original cache producer settles every admitted consumer,
                // including clear, a vanished source, failure or replacement.
                // Keep this lease in flight until then; the cadence cannot add
                // more consumers to the same repair while AV is still working.
                let request = requestForRepair?(current, demand.sourceRevision)
                manager.ensurePreviewAssetsForWallpaper(current, request: request, expectedGeneration: generation,
                                                        expectedIndexEpoch: indexEpoch) { [weak self, weak demand] asset in
                    demand?.isChecking = false
                    guard let asset, asset.isGenerated, let self, let demand, let onRepair = self.onVisiblePreviewRepair,
                          self.visiblePreviews[identity] === demand, self.wallpaperManager.currentCacheGeneration() == generation,
                          let live = Self.currentVideo(withID: current.id, in: self.wallpaperManager.wallpapers),
                          Self.hasSameThumbnailSource(live, current) else { return }
                    if let revision = demand.sourceRevision,
                       (asset.path as NSString).lastPathComponent != VideoStillFrame.cacheFileName(for: revision) { return }
                    onRepair(live, demand.sourceRevision, asset)
                }
            }
        }
    }

    func cachedThumbnail(for wallpaper: VideoWallpaper, request: ThumbnailRequest? = nil,
                         sourceRevision: String? = nil) -> NSImage? {
        guard wallpaper.thumbnailPath != nil || sourceRevision != nil else { return nil }
        let key = wallpaperManager.cacheKey(forNormalizedPath: wallpaper.path)
        if let configured = wallpaper.thumbnailPath, !wallpaperManager.isGeneratedThumbnailPath(configured, forKey: key) {
            return cache.cachedImage(forKey: configured, request: request)
        }
        guard let sourceRevision else { return nil }
        let output = wallpaperManager.thumbnailOutputURL(forKey: key, revision: sourceRevision)
        return cache.cachedImage(forKey: output.path, request: request)
    }

    @discardableResult
    func loadThumbnail(for wallpaper: VideoWallpaper, request: ThumbnailRequest? = nil, fallbackImagePath: String? = nil,
                       sourceRevision: String? = nil, priority: ThumbnailCacheRequestPriority = .visible,
                       repairedAsset: VideoThumbnailAsset? = nil, completion: @escaping (NSImage?) -> Void) -> ThumbnailCacheRequestCancellation {
        let cancellation = ThumbnailCacheRequestCancellation()
        loadThumbnail(for: wallpaper, request: request, fallbackImagePath: fallbackImagePath, sourceRevision: sourceRevision,
                      priority: priority, cancellation: cancellation, repairedAsset: repairedAsset) { image, _ in completion(image) }
        return cancellation
    }

    private func loadThumbnail(for wallpaper: VideoWallpaper, request: ThumbnailRequest?, fallbackImagePath: String?,
                               sourceRevision: String?, priority: ThumbnailCacheRequestPriority,
                               cancellation: ThumbnailCacheRequestCancellation, repairedAsset: VideoThumbnailAsset? = nil,
                               completion: @escaping (NSImage?, String?) -> Void) {
        let indexEpoch = wallpaperManager.videoLibrary.wallpaperIndexSaveEpoch
        let generation = wallpaperManager.currentCacheGeneration()
        decodeQueue.async { [weak self] in
            guard let self, !cancellation.cancelled else { return }
            let load: (VideoThumbnailAsset?) -> Void = { [weak self] asset in
                guard let self, !cancellation.cancelled else { return }
                guard let asset else {
                    DispatchQueue.main.async { if !cancellation.cancelled { completion(nil, nil) } }
                    return
                }
                let url = URL(filePath: asset.path, directoryHint: .notDirectory)
                let input: ThumbnailInput = asset.isGenerated ? .preparedFile(url, nativeSize: asset.nativeSize) : .sourceFile(url)
                self.cache.load(forKey: asset.path, request: request, priority: priority, cancellation: cancellation,
                    input: input, completion: { [self] image in
                    if repairedAsset != nil, let image {
                        // Decoding can outlive the source and cache generation.
                        let pixels = RepairedPixels(image: image)
                        self.decodeQueue.async { [weak self] in
                            guard let self, !cancellation.cancelled else { return }
                            let path = self.wallpaperManager.normalizedPath(wallpaper.path)
                            let validFile = VideoStillFrame.currentCachedPath(asset.path, forSource: path) != nil
                            DispatchQueue.main.async { [weak self] in
                                guard let self, !cancellation.cancelled else { return }
                                let current = validFile && self.wallpaperManager.currentCacheGeneration() == generation
                                    && Self.currentVideo(withID: wallpaper.id, in: self.wallpaperManager.wallpapers)
                                        .map { Self.hasSameThumbnailSource($0, wallpaper) } == true
                                completion(current ? pixels.image : nil, asset.path)
                            }
                        }
                    } else if Thread.isMainThread {
                        if !cancellation.cancelled { completion(image, asset.path) }
                    } else {
                        DispatchQueue.main.async { if !cancellation.cancelled { completion(image, asset.path) } }
                    }
                })
            }

            guard self.wallpaperManager.currentCacheGeneration() == generation else { load(nil); return }
            if let repairedAsset {
                // A repair receipt grants a read of its existing JPEG only. It
                // cannot start AV if the file vanished or cannot cover this size.
                let path = self.wallpaperManager.normalizedPath(wallpaper.path)
                let current = VideoStillFrame.currentCachedPath(repairedAsset.path, forSource: path)
                    != nil && self.wallpaperManager.currentCacheGeneration() == generation
                load(current ? repairedAsset : nil)
                return
            }
            let lookup = self.wallpaperManager.lookupThumbnail(for: wallpaper)
            if let asset = lookup.asset {
                if !asset.isGenerated || request == nil || self.cache.cachedImage(forKey: asset.path, request: request) != nil
                    || request.map({ demand in
                        VideoThumbnailAsset.pixelSize(at: asset.path).map { demand.isCovered(by: $0) } == true
                    }) == true {
                    load(asset)
                    return
                }
            } else if let fallbackImagePath = VideoStillFrame.currentCachedPath(fallbackImagePath, forSource: wallpaper.path,
                      allowUnavailableSource: true) {
                load(.init(path: fallbackImagePath, nativeSize: nil, isGenerated: false))
                return
            }
            guard priority == .visible, lookup.canGenerate else { load(nil); return }
            if lookup.asset == nil, let sourceRevision {
                let key = self.wallpaperManager.cacheKey(forNormalizedPath: wallpaper.path)
                self.cache.remove(forKey: self.wallpaperManager.thumbnailOutputURL(forKey: key, revision: sourceRevision).path)
            }
            guard !cancellation.cancelled else { return }
            self.wallpaperManager.ensurePreviewAssetsForWallpaper(wallpaper, request: request,
                                                                expectedGeneration: generation, expectedIndexEpoch: indexEpoch,
                                                                completion: load)
        }
    }

    /// A grid owns one desired set. Removed consumers release their lease;
    /// another visible consumer of the same derived path remains unaffected.
    func replacePrefetch(with wallpapers: [VideoWallpaper], retainingVisible visible: [VideoWallpaper] = [],
                         request: ThumbnailRequest? = nil, sourceRevisions: [Data: String] = [:]) {
        guard !wallpapers.isEmpty || !prefetches.isEmpty else { return }
        var identities = wallpapers.map { Data($0.id.utf8) }
        identities.append(contentsOf: visible.lazy.map { Data($0.id.utf8) })
        if !prefetches.isEmpty {
            let wanted = Set(identities)
            for id in Array(prefetches.keys) where !wanted.contains(id) {
                prefetches.removeValue(forKey: id)?.cancellation.cancel()
            }
        }
        for (index, identity) in identities.enumerated() {
            let startsIfMissing = index < wallpapers.count
            let wallpaper = startsIfMissing ? wallpapers[index] : visible[index - wallpapers.count]
            let revision = sourceRevisions[identity]
            if let old = prefetches[identity] {
                if old.path == wallpaper.path, old.thumbnailPath == wallpaper.thumbnailPath,
                   old.sourceRevision == revision, old.request == request,
                   old.readyKey.map({ cache.hasCachedResult(forKey: $0, request: request) }) ?? true { continue }
                prefetches.removeValue(forKey: identity)?.cancellation.cancel()
            }
            guard startsIfMissing else { continue }
            let cancellation = ThumbnailCacheRequestCancellation()
            prefetches[identity] = Prefetch(path: wallpaper.path, thumbnailPath: wallpaper.thumbnailPath,
                                               sourceRevision: revision, request: request,
                                               cancellation: cancellation, readyKey: nil)
            loadThumbnail(for: wallpaper, request: request, fallbackImagePath: nil, sourceRevision: revision, priority: .prefetch, cancellation: cancellation) { [weak self] image, key in
                guard let self, !cancellation.cancelled, image != nil,
                      self.prefetches[identity]?.cancellation === cancellation else { return }
                self.prefetches[identity]?.readyKey = key
            }
        }
    }

    func cancelAllPrefetch() {
        prefetches.values.forEach { $0.cancellation.cancel() }
        prefetches.removeAll()
    }
}
