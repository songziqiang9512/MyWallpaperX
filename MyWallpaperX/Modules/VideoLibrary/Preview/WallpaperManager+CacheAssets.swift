//
//  WallpaperManager+CacheAssets.swift
//  MyWallpaperX
//

import Foundation

extension WallpaperManager {
    func clearPreviewCacheArtifacts(completion: (@Sendable () -> Void)? = nil) {
        let retired = previewTasks.clear(thumbnails: thumbnailCacheDirectory, frames: staticFrameCacheDirectory,
                                         keeping: systemDesktop.protectedCacheEntries)
        deletionQueue.async {
            if let retired { try? FileManager.default.removeItem(at: retired) }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    func clearAllCaches(completion: (@Sendable () -> Void)? = nil) {
        clearPreviewCacheArtifacts(completion: completion)
        videoLibrary.clearPreviews()
        if var currentWallpaper {
            currentWallpaper.staticFramePath = nil
            self.currentWallpaper = currentWallpaper
        }
    }

    func updateWallpaperAssetPaths(forPath path: String, thumbnailPath: String? = nil, staticFramePath: String? = nil) {
        let normalized = normalizedPath(path)

        videoLibrary.updateAssetPaths(for: normalized, thumbnailPath: thumbnailPath, staticFramePath: staticFramePath)

        if var current = currentWallpaper, normalizedPath(current.path) == normalized {
            let didChangeCurrent = VideoLibraryIndex.applyAssetPaths(
                to: &current,
                thumbnailPath: thumbnailPath,
                staticFramePath: staticFramePath
            )
            if didChangeCurrent {
                currentWallpaper = current
            }
        }
    }

    func ensurePreviewAssetsForWallpaper(_ wallpaper: VideoWallpaper, request: ThumbnailRequest? = nil,
                                        expectedGeneration: UInt64? = nil, expectedIndexEpoch: UInt64,
                                        completion: ((VideoThumbnailAsset?) -> Void)? = nil) {
        let generation = expectedGeneration ?? currentCacheGeneration()
        previewTasks.thumbnailQueue.async {
            guard self.currentCacheGeneration() == generation else {
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            let normalized = self.normalizedPath(wallpaper.path)
            let key = self.cacheKey(forNormalizedPath: normalized)
            if let configured = self.configuredThumbnailAsset(for: wallpaper, key: key) {
                DispatchQueue.main.async {
                    completion?(self.previewTasks.thumbnailForDelivery(configured, forSource: normalized, generation: generation))
                }
                return
            }

            let preparation = self.generateThumbnail(forNormalizedPath: normalized, key: key, request: request, expectedGeneration: generation) { asset in
                if Thread.isMainThread {
                    completion?(asset)
                } else {
                    DispatchQueue.main.async {
                        completion?(self.previewTasks.thumbnailForDelivery(asset, forSource: normalized, generation: generation))
                    }
                }
            }
            switch preparation {
            case .ready, .retired:
                break
            case .pending:
                let sourceURL = URL(filePath: normalized, directoryHint: .notDirectory)
                self.scheduleStaticFrameGeneration(for: sourceURL, preparation: .thumbnailFallback(request), generation: generation)
            case .missingSource:
                DispatchQueue.main.async {
                    guard self.videoLibrary.wallpaperIndexSaveEpoch == expectedIndexEpoch else { return }
                    self.reportMissingIndexedFile(path: normalized, displayTitle: wallpaper.displayTitle)
                }
            }
        }
    }
}
