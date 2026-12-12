import CryptoKit
import Foundation
import ImageIO

nonisolated struct VideoThumbnailAsset: Sendable {
    let path: String
    let nativeSize: CGSize?
    let isGenerated: Bool

    init(path: String, nativeSize: CGSize?, isGenerated: Bool = true) {
        self.path = path
        self.nativeSize = nativeSize
        self.isGenerated = isGenerated
    }

    static func pixelSize(at path: String) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }
}

extension WallpaperManager {
    func currentCacheGeneration() -> UInt64 { previewTasks.generation }

    func hasRecentThumbnailGenerationFailure(for normalizedPath: String) -> Bool {
        previewTasks.hasRecentThumbnailGenerationFailure(for: normalizedPath)
    }

    func cacheKey(forNormalizedPath normalized: String) -> String {
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func thumbnailOutputURL(forKey key: String) -> URL {
        thumbnailCacheDirectory.appendingPathComponent("\(key)_thumb.jpg", isDirectory: false)
    }

    func thumbnailCacheSlot(forKey key: String) -> URL {
        thumbnailCacheDirectory.appendingPathComponent(key, isDirectory: true)
    }

    func thumbnailOutputURL(forKey key: String, revision: String) -> URL {
        thumbnailCacheSlot(forKey: key).appendingPathComponent(VideoStillFrame.cacheFileName(for: revision), isDirectory: false)
    }

    func isGeneratedThumbnailPath(_ path: String, forKey key: String) -> Bool {
        let url = URL(filePath: path, directoryHint: .notDirectory)
        return url.path == thumbnailOutputURL(forKey: key).path
            || url.deletingLastPathComponent().path == thumbnailCacheSlot(forKey: key).path
    }

    func existingThumbnailPath(forKey key: String, sourceRevision revision: String) -> String? {
        let path = thumbnailOutputURL(forKey: key, revision: revision).path
        return pathExists(path) ? path : nil
    }

    func configuredThumbnailAsset(for wallpaper: VideoWallpaper, key: String) -> VideoThumbnailAsset? {
        guard let path = wallpaper.thumbnailPath, !isGeneratedThumbnailPath(path, forKey: key), pathExists(path) else {
            return nil
        }
        return VideoThumbnailAsset(path: path, nativeSize: nil, isGenerated: false)
    }

    func resolvedThumbnailAsset(for wallpaper: VideoWallpaper) -> VideoThumbnailAsset? {
        let normalized = normalizedPath(wallpaper.path)
        let key = cacheKey(forNormalizedPath: normalized)
        if let configured = configuredThumbnailAsset(for: wallpaper, key: key) { return configured }
        guard let revision = previewTasks.revision(at: normalized),
              let path = existingThumbnailPath(forKey: key, sourceRevision: revision) else { return nil }
        return VideoThumbnailAsset(path: path, nativeSize: nil)
    }

    func resolvedThumbnailPath(for wallpaper: VideoWallpaper) -> String? {
        resolvedThumbnailAsset(for: wallpaper)?.path
    }

    func generateThumbnail(for url: URL, request: ThumbnailRequest? = nil, completion: @escaping (VideoThumbnailAsset?) -> Void) {
        let generation = currentCacheGeneration()
        let normalized = normalizedPath(url.path)
        let key = cacheKey(forNormalizedPath: normalized)
        generateThumbnail(forNormalizedPath: normalized, key: key, request: request, expectedGeneration: generation,
                          completion: completion)
    }

    @discardableResult
    func generateThumbnail(forNormalizedPath normalized: String, key: String, request: ThumbnailRequest?,
                           expectedGeneration: UInt64, completion: @escaping (VideoThumbnailAsset?) -> Void) -> VideoPreviewTasks.ThumbnailPreparation {
        previewTasks.generateThumbnail(for: normalized, request: request, expectedGeneration: expectedGeneration,
            output: { thumbnailOutputURL(forKey: key, revision: $0) },
            onReady: { [weak self] in self?.notifyThumbnailReady(forPath: $0) }, completion: completion)
    }
}
