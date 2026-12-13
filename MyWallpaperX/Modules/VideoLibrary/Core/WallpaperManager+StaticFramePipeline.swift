//
//  WallpaperManager+StaticFramePipeline.swift
//  MyWallpaperX
//

import Foundation

nonisolated enum StaticFramePreparation: Sendable {
    case full
    case thumbnailFallback(ThumbnailRequest?)
}

extension WallpaperManager {
    func staticFrameCacheSlot(forKey key: String) -> URL {
        staticFrameCacheDirectory.appendingPathComponent(key, isDirectory: true)
    }

    func existingStaticFramePath(for url: URL) -> String? {
        let normalized = normalizedPath(url.path)
        guard let revision = VideoStillFrame.sourceRevision(at: normalized) else { return nil }
        return existingStaticFramePath(forKey: cacheKey(forNormalizedPath: normalized), sourceRevision: revision)
    }

    func existingStaticFramePath(forKey key: String, sourceRevision revision: String) -> String? {
        let output = staticFrameCacheSlot(forKey: key).appendingPathComponent(VideoStillFrame.cacheFileName(for: revision))
        return pathExists(output.path) ? output.path : nil
    }

    func scheduleStaticFrameGeneration(for url: URL, preparation: StaticFramePreparation = .full, generation: UInt64? = nil) {
        let capturedGeneration = generation ?? currentCacheGeneration()
        let normalized = normalizedPath(url.path)
        guard previewTasks.reserveFrame(normalized, generation: capturedGeneration) else { return }

        previewTasks.staticFrameQueue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.currentCacheGeneration() == capturedGeneration else { return }
            let outputPath = self.generateStaticFrame(for: url, generation: capturedGeneration, preparation: preparation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewTasks.finishFrame(normalized, generation: capturedGeneration) else { return }
                self.deliverStaticFrame(outputPath, for: url)
            }
        }
    }

    func generateStaticFrameIfNeeded(for url: URL, completion: @escaping (String?) -> Void) {
        let capturedGeneration = currentCacheGeneration()
        if let cachedPath = existingStaticFramePath(for: url) {
            updateWallpaperAssetPaths(forPath: url.path, staticFramePath: cachedPath)
            completion(cachedPath)
            return
        }

        previewTasks.staticFrameQueue.async { [weak self] in
            guard let self else { return }
            guard self.currentCacheGeneration() == capturedGeneration else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let outputPath = self.generateStaticFrame(for: url, generation: capturedGeneration)
            DispatchQueue.main.async {
                let current = self.currentCacheGeneration() == capturedGeneration
                completion(current ? self.deliverStaticFrame(outputPath, for: url) : nil)
            }
        }
    }

    @discardableResult
    func deliverStaticFrame(_ path: String?, for url: URL) -> String? {
        guard let current = VideoStillFrame.currentCachedPath(path, forSource: url.path) else { return nil }
        updateWallpaperAssetPaths(forPath: url.path, staticFramePath: current)
        return current
    }

    func generateStaticFrame(for url: URL, generation: UInt64? = nil,
                             preparation: StaticFramePreparation = .full) -> String? {
        let generation = generation ?? currentCacheGeneration()
        let normalized = normalizedPath(url.path)
        guard let revision = VideoStillFrame.sourceRevision(at: normalized) else { return nil }
        let key = cacheKey(forNormalizedPath: normalized)
        if case .thumbnailFallback(let request) = preparation {
            if let cached = existingStaticFramePath(forKey: key, sourceRevision: revision) { return cached }
            if let thumbnailPath = existingThumbnailPath(forKey: key, sourceRevision: revision),
               let pixels = VideoThumbnailAsset.pixelSize(at: thumbnailPath),
               request?.isCovered(by: pixels) ?? true { return nil }
        }
        return previewTasks.staticFrame(from: url, revision: revision, in: staticFrameCacheSlot(forKey: key),
                                        generation: generation)
    }
}
