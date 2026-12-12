//
//  WallpaperManager+StaticFramePipeline.swift
//  MyWallpaperX
//

import Darwin
import Foundation

nonisolated enum StaticFramePreparation: Sendable {
    case full
    case thumbnailFallback(ThumbnailRequest?)
}

extension WallpaperManager {
    func staticFrameCacheSlot(forKey key: String) -> URL {
        staticFrameCacheDirectory.appendingPathComponent(key, isDirectory: true)
    }

    func legacyStaticFrameURL(forKey key: String) -> URL {
        staticFrameCacheDirectory.appendingPathComponent("\(key)_frame.jpg")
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
                if let outputPath { self.updateWallpaperAssetPaths(forPath: url.path, staticFramePath: outputPath) }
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
                guard self.currentCacheGeneration() == capturedGeneration,
                      let currentPath = VideoStillFrame.currentCachedPath(outputPath, forSource: url.path) else {
                    completion(nil)
                    return
                }
                self.updateWallpaperAssetPaths(forPath: url.path, staticFramePath: currentPath)
                completion(currentPath)
            }
        }
    }

    func generateStaticFrame(for url: URL, generation: UInt64? = nil,
                             preparation: StaticFramePreparation = .full) -> String? {
        let generation = generation ?? currentCacheGeneration()
        let normalized = normalizedPath(url.path)
        guard let revision = VideoStillFrame.sourceRevision(at: normalized) else { return nil }
        let key = cacheKey(forNormalizedPath: normalized)
        let slot = staticFrameCacheSlot(forKey: key)
        let output = slot.appendingPathComponent(VideoStillFrame.cacheFileName(for: revision))
        if pathExists(output.path) { return output.path }
        if case .thumbnailFallback(let request) = preparation,
           let thumbnailPath = existingThumbnailPath(forKey: key, sourceRevision: revision),
           let pixels = VideoThumbnailAsset.pixelSize(at: thumbnailPath),
           request?.isCovered(by: pixels) ?? true { return nil }

        let staged = staticFrameCacheDirectory.appendingPathComponent(".frame-\(UUID().uuidString).jpg")
        let files = FileManager.default
        defer { try? files.removeItem(at: staged) }
        do { try VideoStillFrame.writeJPEG(from: URL(fileURLWithPath: normalized), to: staged) }
        catch { return nil }

        // A decode can outlive both the source inode and the cache generation.
        return previewTasks.publishFrame(generation: generation) {
            guard VideoStillFrame.sourceRevision(at: url.path) == revision else { return nil }
            if pathExists(output.path) { return output.path }
            do { try files.createDirectory(at: slot, withIntermediateDirectories: true) }
            catch { return nil }
            guard rename(staged.path, output.path) == 0 else { return nil }
            if let previous = try? files.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil) {
                for old in previous where old.lastPathComponent != output.lastPathComponent { try? files.removeItem(at: old) }
            }
            return output.path
        }
    }
}
