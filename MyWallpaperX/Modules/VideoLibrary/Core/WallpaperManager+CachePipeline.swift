//
//  WallpaperManager+CachePipeline.swift
//  MyWallpaperX
//

import Foundation
import AVFoundation
import AppKit
import CryptoKit
import Darwin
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
}

nonisolated final class VideoThumbnailGeneration: @unchecked Sendable {
    nonisolated final class Consumer: @unchecked Sendable {
        let request: ThumbnailRequest?
        let completion: (VideoThumbnailAsset?) -> Void

        init(request: ThumbnailRequest?, completion: @escaping (VideoThumbnailAsset?) -> Void) {
            self.request = request
            self.completion = completion
        }
    }

    let path: String
    let revision: String
    let generation: UInt64
    let outputURL: URL
    // Accessed only under the cache generation lock.
    var consumers: [Consumer]

    init(path: String, revision: String, generation: UInt64, outputURL: URL, consumer: Consumer) {
        self.path = path
        self.revision = revision
        self.generation = generation
        self.outputURL = outputURL
        consumers = [consumer]
    }
}

extension WallpaperManager {
    func currentCacheGeneration() -> UInt64 {
        cacheGenerationLock.withLock { cacheGeneration }
    }

    // Called by clear and single-source removal under the publication lock.
    func clearThumbnailInFlight() {
        let consumers = thumbnailInFlight.values.flatMap(\.consumers)
        thumbnailInFlight.removeAll()
        thumbnailGenerationFailures.removeAll()
        DispatchQueue.main.async { consumers.forEach { $0.completion(nil) } }
    }

    nonisolated func removeThumbnailInFlight(for normalizedPath: String) {
        if let retired = thumbnailInFlight.removeValue(forKey: normalizedPath) {
            let consumers = retired.consumers
            DispatchQueue.main.async { consumers.forEach { $0.completion(nil) } }
        }
        thumbnailGenerationFailures.removeValue(forKey: normalizedPath)
    }

    func isThumbnailGenerationInFlight(for normalizedPath: String) -> Bool {
        cacheGenerationLock.withLock { thumbnailInFlight[normalizedPath] != nil }
    }

    func hasRecentThumbnailGenerationFailure(for normalizedPath: String, sourceRevision: String? = nil) -> Bool {
        cacheGenerationLock.withLock {
            thumbnailFailureIsRecent(for: normalizedPath, sourceRevision: sourceRevision)
        }
    }

    private func thumbnailFailureIsRecent(for normalizedPath: String, sourceRevision: String?) -> Bool {
        guard let failure = thumbnailGenerationFailures[normalizedPath],
              sourceRevision == nil || failure.revision == sourceRevision else { return false }
        return Date().timeIntervalSince(failure.date) < thumbnailFailureRetryCooldown
    }

    private func observeThumbnailRevision(at normalizedPath: String) -> String? {
        let revision = VideoStillFrame.sourceRevision(at: normalizedPath)
        if let active = thumbnailInFlight[normalizedPath], active.revision != revision {
            removeThumbnailInFlight(for: normalizedPath)
        } else if let failure = thumbnailGenerationFailures[normalizedPath], failure.revision != revision {
            thumbnailGenerationFailures.removeValue(forKey: normalizedPath)
        }
        return revision
    }

    private nonisolated func isCurrentThumbnailGeneration(_ source: VideoThumbnailGeneration) -> Bool {
        cacheGenerationLock.withLock { thumbnailInFlight[source.path] === source }
    }

    func beginStaticFrameSchedule(for normalizedPath: String) -> Bool {
        staticFrameScheduleLock.lock()
        defer { staticFrameScheduleLock.unlock() }
        if scheduledStaticFramePaths.contains(normalizedPath) {
            return false
        }
        scheduledStaticFramePaths.insert(normalizedPath)
        return true
    }

    func finishStaticFrameSchedule(for normalizedPath: String) {
        staticFrameScheduleLock.lock()
        scheduledStaticFramePaths.remove(normalizedPath)
        staticFrameScheduleLock.unlock()
    }

    func clearStaticFrameSchedule() {
        staticFrameScheduleLock.lock()
        scheduledStaticFramePaths.removeAll()
        staticFrameScheduleLock.unlock()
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
        return cacheGenerationLock.withLock {
            guard let revision = observeThumbnailRevision(at: normalized),
                  let path = existingThumbnailPath(forKey: key, sourceRevision: revision) else { return nil }
            return VideoThumbnailAsset(path: path, nativeSize: nil)
        }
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

    enum ThumbnailPreparation {
        case missingSource
        case ready
        case pending
        case retired
    }

    @discardableResult
    func generateThumbnail(forNormalizedPath normalized: String, key: String, request: ThumbnailRequest?,
                           expectedGeneration: UInt64, completion: @escaping (VideoThumbnailAsset?) -> Void) -> ThumbnailPreparation {
        cacheGenerationLock.lock()
        guard cacheGeneration == expectedGeneration else {
            cacheGenerationLock.unlock()
            completion(nil)
            return .retired
        }
        guard let revision = observeThumbnailRevision(at: normalized) else {
            cacheGenerationLock.unlock()
            completion(nil)
            return .missingSource
        }
        let outputURL = thumbnailOutputURL(forKey: key, revision: revision)
        let existing = VideoThumbnailAsset(path: outputURL.path, nativeSize: nil)
        if request == nil, pathExists(outputURL.path) {
            cacheGenerationLock.unlock()
            completion(existing)
            return .ready
        }
        let consumer = VideoThumbnailGeneration.Consumer(request: request, completion: completion)
        if let active = thumbnailInFlight[normalized] {
            active.consumers.append(consumer)
            cacheGenerationLock.unlock()
            if let request, let stored = thumbnailPixelSize(at: outputURL.path), request.isCovered(by: stored) {
                let claimed = cacheGenerationLock.withLock {
                    guard thumbnailInFlight[normalized] === active,
                          let index = active.consumers.firstIndex(where: { $0 === consumer }) else { return false }
                    active.consumers.remove(at: index)
                    return true
                }
                if claimed {
                    completion(existing)
                    return .ready
                }
            }
            return .pending
        }
        if thumbnailFailureIsRecent(for: normalized, sourceRevision: revision) {
            cacheGenerationLock.unlock()
            if let request, let stored = thumbnailPixelSize(at: outputURL.path), request.isCovered(by: stored) {
                completion(existing)
                return .ready
            }
            completion(nil)
            return .pending
        }
        let source = VideoThumbnailGeneration(path: normalized, revision: revision, generation: cacheGeneration,
                                              outputURL: outputURL, consumer: consumer)
        thumbnailInFlight[normalized] = source
        cacheGenerationLock.unlock()

        generateThumbnailAsset(source, request: request)
        return .pending
    }

    nonisolated func thumbnailPixelSize(at path: String) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    private nonisolated func generateThumbnailAsset(_ source: VideoThumbnailGeneration, request: ThumbnailRequest?,
                                        storedPixels: CGSize? = nil, asset: AVURLAsset? = nil, nativeSize: CGSize? = nil) {
        thumbnailQueue.async {
            guard self.isCurrentThumbnailGeneration(source) else { return }
            let storedPixels = asset == nil && request != nil ? self.thumbnailPixelSize(at: source.outputURL.path) : storedPixels
            let avAsset = asset ?? AVURLAsset(url: URL(filePath: source.path, directoryHint: .notDirectory))
            if let request, let storedPixels, request.isCovered(by: storedPixels, nativeSize: nativeSize) {
                self.finishThumbnailAsset(source, asset: avAsset, nativeSize: nativeSize, pixels: storedPixels)
                return
            }
            if let request, nativeSize == nil {
                self.thumbnailGenerationLimiter.wait()
                guard self.isCurrentThumbnailGeneration(source) else {
                    self.thumbnailGenerationLimiter.signal()
                    return
                }
                Task {
                    defer { self.thumbnailGenerationLimiter.signal() }
                    guard let native = await self.thumbnailNativeSize(for: avAsset) else {
                        self.thumbnailQueue.async {
                            self.finishThumbnailAsset(source, asset: avAsset, nativeSize: nil, pixels: nil)
                        }
                        return
                    }
                    self.generateThumbnailAsset(source, request: request, storedPixels: storedPixels, asset: avAsset, nativeSize: native)
                }
                return
            }
            self.thumbnailGenerationLimiter.wait()
            defer { self.thumbnailGenerationLimiter.signal() }
            guard self.isCurrentThumbnailGeneration(source) else { return }
            autoreleasepool {
                let imageGenerator = AVAssetImageGenerator(asset: avAsset)
                imageGenerator.appliesPreferredTrackTransform = true
                if let request, let nativeSize {
                    imageGenerator.maximumSize = request.decodedSize(for: nativeSize, minimumLongestSide: 400)
                } else {
                    imageGenerator.maximumSize = CGSize(width: 400, height: 400)
                }
                let candidateTimes = [
                    CMTime(seconds: 1, preferredTimescale: 600),
                    CMTime(seconds: 0.2, preferredTimescale: 600),
                    CMTime(seconds: 2, preferredTimescale: 600),
                    CMTime(seconds: 3, preferredTimescale: 600),
                    CMTime.zero
                ]
                for time in candidateTimes {
                    guard self.isCurrentThumbnailGeneration(source) else { return }
                    if let image = VideoStillFrame.image(using: imageGenerator, at: time,
                        isCancelled: { !self.isCurrentThumbnailGeneration(source) }),
                       let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
                        self.finishThumbnailAsset(source, asset: avAsset, nativeSize: nativeSize,
                                                  pixels: CGSize(width: image.width, height: image.height), jpeg: data)
                        return
                    }
                }
                self.finishThumbnailAsset(source, asset: avAsset, nativeSize: nativeSize, pixels: nil)
            }
        }
    }

    private nonisolated func thumbnailNativeSize(for asset: AVAsset) async -> CGSize? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let transformed = CGRect(origin: .zero, size: size).applying(transform).size
        let native = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        return native.width.isFinite && native.height.isFinite && native.width > 0 && native.height > 0 ? native : nil
    }

    func thumbnailForDelivery(_ asset: VideoThumbnailAsset?, forSource path: String,
                              generation: UInt64) -> VideoThumbnailAsset? {
        guard let asset, currentCacheGeneration() == generation else { return nil }
        if asset.isGenerated, VideoStillFrame.currentCachedPath(asset.path, forSource: path) == nil { return nil }
        return asset
    }

    private nonisolated func finishThumbnailAsset(_ source: VideoThumbnailGeneration, asset: AVURLAsset, nativeSize: CGSize?,
                                      pixels: CGSize?, jpeg: Data? = nil) {
        let staged = jpeg.map { _ in
            thumbnailCacheDirectory.appendingPathComponent(".thumbnail-\(UUID().uuidString).pending", isDirectory: false)
        }
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        let readyToPublish: Bool
        if let jpeg, let staged {
            readyToPublish = (try? jpeg.write(to: staged)) != nil
        } else {
            readyToPublish = pixels != nil
        }

        cacheGenerationLock.lock()
        guard thumbnailInFlight[source.path] === source else { cacheGenerationLock.unlock(); return }
        // An AV decode can outlive both the file at its path and the active slot.
        guard VideoStillFrame.sourceRevision(at: source.path) == source.revision else {
            removeThumbnailInFlight(for: source.path)
            cacheGenerationLock.unlock()
            return
        }
        let published = readyToPublish && (staged.map { publishThumbnailJPEG($0, source: source) } ?? true)
        let output = published ? VideoThumbnailAsset(path: source.outputURL.path, nativeSize: nativeSize) : nil
        var completed: [VideoThumbnailGeneration.Consumer] = []
        var remaining: [VideoThumbnailGeneration.Consumer] = []
        if published, let pixels {
            thumbnailGenerationFailures.removeValue(forKey: source.path)
            for consumer in source.consumers {
                if consumer.request?.isCovered(by: pixels, nativeSize: nativeSize) ?? true {
                    completed.append(consumer)
                } else {
                    remaining.append(consumer)
                }
            }
        } else {
            thumbnailGenerationFailures[source.path] = (source.revision, Date())
            completed = source.consumers
        }
        source.consumers = remaining
        if remaining.isEmpty { thumbnailInFlight.removeValue(forKey: source.path) }
        cacheGenerationLock.unlock()

        let deliveries = completed
        let wroteJPEG = published && staged != nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let current = self.thumbnailForDelivery(output, forSource: source.path, generation: source.generation)
                if wroteJPEG, current != nil { self.notifyThumbnailReady(forPath: source.path) }
                deliveries.forEach { $0.completion(current) }
            }
        }
        if let pixels, let request = remaining.compactMap(\.request).max(by: {
            $0.scale(for: nativeSize ?? pixels) < $1.scale(for: nativeSize ?? pixels)
        }) {
            generateThumbnailAsset(source, request: request, storedPixels: pixels, asset: asset, nativeSize: nativeSize)
        }
    }

    private nonisolated func publishThumbnailJPEG(_ staged: URL, source: VideoThumbnailGeneration) -> Bool {
        let files = FileManager.default
        let slot = source.outputURL.deletingLastPathComponent()
        do { try files.createDirectory(at: slot, withIntermediateDirectories: true) }
        catch { return false }
        guard rename(staged.path, source.outputURL.path) == 0 else { return false }
        if let previous = try? files.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil) {
            for file in previous where file.lastPathComponent != source.outputURL.lastPathComponent { try? files.removeItem(at: file) }
        }
        return true
    }
}
