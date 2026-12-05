//
//  WallpaperManager+CacheAssets.swift
//  MyWallpaperX
//

import Foundation

extension WallpaperManager {
    func clearAllCaches(completion: (@Sendable () -> Void)? = nil) {
        withInitialIndexGlobalMutation(.clearPreviews) {
            clearPreviewCacheArtifacts(completion: completion)

            wallpapers = wallpapers.map { wallpaper in
                var cleared = wallpaper
                cleared.staticFramePath = nil
                return cleared
            }

            if var currentWallpaper {
                currentWallpaper.staticFramePath = nil
                self.currentWallpaper = currentWallpaper
            }

            saveWallpapers()

        }
    }

    func updateWallpaperAssetPaths(forPath path: String, thumbnailPath: String? = nil, staticFramePath: String? = nil) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.updateWallpaperAssetPaths(forPath: path, thumbnailPath: thumbnailPath, staticFramePath: staticFramePath)
            }
            return
        }

        let normalized = normalizedPath(path)

        // Derived assets update the source index/current runtime; history resolves these facts by reference.
        if let index = wallpapers.firstIndex(where: { normalizedPath($0.path) == normalized }) {
            var wallpaper = wallpapers[index]
            if applyAssetPaths(
                to: &wallpaper,
                thumbnailPath: thumbnailPath,
                staticFramePath: staticFramePath
            ) {
                wallpapers[index] = wallpaper
            }
        }

        if var current = currentWallpaper, normalizedPath(current.path) == normalized {
            let didChangeCurrent = applyAssetPaths(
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
                                        expectedGeneration: UInt64? = nil, completion: ((VideoThumbnailAsset?) -> Void)? = nil) {
        let generation = expectedGeneration ?? currentCacheGeneration()
        thumbnailQueue.async {
            guard self.currentCacheGeneration() == generation else {
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            let normalized = self.normalizedPath(wallpaper.path)
            let key = self.cacheKey(forNormalizedPath: normalized)
            if let configured = self.configuredThumbnailAsset(for: wallpaper, key: key) {
                DispatchQueue.main.async {
                    completion?(self.thumbnailForDelivery(configured, forSource: normalized, generation: generation))
                }
                return
            }

            let preparation = self.generateThumbnail(forNormalizedPath: normalized, key: key, request: request, expectedGeneration: generation) { asset in
                if Thread.isMainThread {
                    completion?(asset)
                } else {
                    DispatchQueue.main.async {
                        completion?(self.thumbnailForDelivery(asset, forSource: normalized, generation: generation))
                    }
                }
            }
            switch preparation {
            case .ready, .retired:
                break
            case .pending:
                guard self.currentCacheGeneration() == generation else { return }
                let sourceURL = URL(filePath: normalized, directoryHint: .notDirectory)
                self.scheduleStaticFrameGeneration(for: sourceURL, preparation: .thumbnailFallback(request))
            case .missingSource:
                DispatchQueue.main.async {
                    self.reportMissingIndexedFile(path: normalized, displayTitle: wallpaper.displayTitle)
                }
            }
        }
    }

    private func applyAssetPaths(
        to wallpaper: inout VideoWallpaper,
        thumbnailPath: String?,
        staticFramePath: String?
    ) -> Bool {
        var didChange = false
        if let thumbnailPath, wallpaper.thumbnailPath != thumbnailPath {
            wallpaper.thumbnailPath = thumbnailPath
            didChange = true
        }
        if let staticFramePath, wallpaper.staticFramePath != staticFramePath {
            wallpaper.staticFramePath = staticFramePath
            didChange = true
        }
        return didChange
    }
}
