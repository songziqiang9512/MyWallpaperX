import AppKit
import AVFoundation
import Darwin
import Foundation

nonisolated private final class VideoThumbnailGeneration: @unchecked Sendable {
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
    let onReady: @MainActor (String) -> Void
    // Accessed only under the cache generation lock.
    var consumers: [Consumer]

    // A retired AV worker can keep this generation alive after cancellation is delivered.
    func takeConsumers() -> [Consumer] {
        let pending = consumers
        consumers = []
        return pending
    }

    init(path: String, revision: String, generation: UInt64, outputURL: URL, consumer: Consumer,
         onReady: @escaping @MainActor (String) -> Void) {
        self.onReady = onReady
        self.path = path
        self.revision = revision
        self.generation = generation
        self.outputURL = outputURL
        consumers = [consumer]
    }
}

/// Requests and cache invalidation share one publication boundary. Decoding runs outside the lock.
nonisolated final class VideoPreviewTasks: @unchecked Sendable {
    let thumbnailQueue = DispatchQueue(label: "com.mywallpaper.thumbnail", qos: .utility, attributes: .concurrent)
    let staticFrameQueue = DispatchQueue(label: "com.mywallpaper.staticframe", qos: .background)
    private let thumbnailGenerationLimiter = DispatchSemaphore(value: 2)
    private let lock = NSLock()
    private var cacheGeneration: UInt64 = 0
    private var thumbnailInFlight: [String: VideoThumbnailGeneration] = [:]
    private var thumbnailGenerationFailures: [String: (revision: String, failedAt: ContinuousClock.Instant)] = [:]
    private var scheduledFrames = Set<String>()
    private var framesInFlight: [URL: DispatchGroup] = [:]

    var generation: UInt64 { lock.withLock { cacheGeneration } }

    func clear(thumbnails: URL, frames: URL, keeping protected: Set<String>) -> URL? {
        let retired = thumbnails.appendingPathExtension("clear-" + UUID().uuidString)
        return lock.withLock {
            cacheGeneration &+= 1
            scheduledFrames.removeAll()
            for active in framesInFlight.values { active.leave() }
            framesInFlight.removeAll()
            let consumers = thumbnailInFlight.values.flatMap { $0.takeConsumers() }
            thumbnailInFlight.removeAll()
            thumbnailGenerationFailures.removeAll()
            if !consumers.isEmpty { DispatchQueue.main.async { consumers.forEach { $0.completion(nil) } } }
            let files = FileManager.default
            let detached: URL?
            do { try files.moveItem(at: thumbnails, to: retired); detached = retired }
            catch { detached = nil }
            try? files.createDirectory(at: thumbnails, withIntermediateDirectories: true)
            if protected.isEmpty {
                try? files.removeItem(at: frames)
            } else if let entries = try? files.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil) {
                for entry in entries where !protected.contains(entry.lastPathComponent) {
                    try? files.removeItem(at: entry)
                }
            }
            try? files.createDirectory(at: frames, withIntermediateDirectories: true)
            return detached
        }
    }

    func scheduleFrame(_ path: String, generation: UInt64, prepare: @escaping @Sendable () -> String?,
                       deliver: @escaping @MainActor @Sendable (String?) -> Void) {
        guard lock.withLock({ cacheGeneration == generation && scheduledFrames.insert(path).inserted }) else { return }
        staticFrameQueue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.generation == generation else { return }
            let output = prepare()
            DispatchQueue.main.async {
                guard self.lock.withLock({ self.cacheGeneration == generation && self.scheduledFrames.remove(path) != nil }) else { return }
                deliver(output)
            }
        }
    }

    // Import and playback run on independent workers. Only the same JPEG waits,
    // never under the lock used by cache clearing or thumbnail delivery.
    func staticFrame(from source: URL, revision: String, in slot: URL, generation: UInt64) -> String? {
        let output = slot.appendingPathComponent(VideoStillFrame.cacheFileName(for: revision))
        let files = FileManager.default
        lock.lock()
        guard cacheGeneration == generation else { lock.unlock(); return nil }
        if let active = framesInFlight[output] {
            lock.unlock()
            active.wait()
            return lock.withLock {
                guard cacheGeneration == generation else { return nil }
                return files.fileExists(atPath: output.path) ? output.path : nil
            }
        }
        if files.fileExists(atPath: output.path) {
            lock.unlock()
            return output.path
        }
        let active = DispatchGroup()
        active.enter()
        framesInFlight[output] = active
        lock.unlock()
        defer {
            lock.withLock {
                // Clearing the table has already signalled its old waiters.
                // A new owner's signal must never be consumed by this worker.
                if framesInFlight[output] === active {
                    framesInFlight.removeValue(forKey: output)
                    active.leave()
                }
            }
        }

        let staged = slot.deletingLastPathComponent()
            .appendingPathComponent(".frame-\(UUID().uuidString).jpg")
        defer { try? files.removeItem(at: staged) }
        do {
            try VideoStillFrame.writeJPEG(from: source, to: staged, isCancelled: { self.generation != generation })
        } catch { return nil }

        return lock.withLock {
            guard cacheGeneration == generation, VideoStillFrame.sourceRevision(at: source.path) == revision,
                  publishJPEG(staged, to: output) else { return nil }
            return output.path
        }
    }

    func revision(at path: String) -> String? {
        lock.withLock { observeThumbnailRevision(at: path) }
    }

    private func removeThumbnailInFlight(for normalizedPath: String) {
        if let retired = thumbnailInFlight.removeValue(forKey: normalizedPath) {
            let consumers = retired.takeConsumers()
            DispatchQueue.main.async { consumers.forEach { $0.completion(nil) } }
        }
        thumbnailGenerationFailures.removeValue(forKey: normalizedPath)
    }

    func hasRecentThumbnailGenerationFailure(for normalizedPath: String) -> Bool {
        lock.withLock {
            thumbnailInFlight[normalizedPath] == nil && thumbnailFailureIsRecent(for: normalizedPath, sourceRevision: nil)
        }
    }

    private func thumbnailFailureIsRecent(for normalizedPath: String, sourceRevision: String?) -> Bool {
        guard let failure = thumbnailGenerationFailures[normalizedPath],
              sourceRevision == nil || failure.revision == sourceRevision else { return false }
        return failure.failedAt.duration(to: ContinuousClock.now) < .seconds(12)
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

    private func isCurrentThumbnailGeneration(_ source: VideoThumbnailGeneration) -> Bool {
        lock.withLock { thumbnailInFlight[source.path] === source }
    }

    enum ThumbnailPreparation {
        case missingSource
        case ready
        case pending
        case retired
    }

    @discardableResult
    func generateThumbnail(for normalized: String, request: ThumbnailRequest?, expectedGeneration: UInt64,
                           output: (String) -> URL, onReady: @escaping @MainActor (String) -> Void,
                           completion: @escaping (VideoThumbnailAsset?) -> Void) -> ThumbnailPreparation {
        lock.lock()
        guard cacheGeneration == expectedGeneration else {
            lock.unlock()
            completion(nil)
            return .retired
        }
        guard let revision = observeThumbnailRevision(at: normalized) else {
            lock.unlock()
            completion(nil)
            return .missingSource
        }
        let outputURL = output(revision)
        let existing = VideoThumbnailAsset(path: outputURL.path, nativeSize: nil)
        if request == nil, FileManager.default.fileExists(atPath: outputURL.path) {
            lock.unlock()
            completion(existing)
            return .ready
        }
        let consumer = VideoThumbnailGeneration.Consumer(request: request, completion: completion)
        if let active = thumbnailInFlight[normalized] {
            active.consumers.append(consumer)
            lock.unlock()
            if let request, let stored = VideoThumbnailAsset.pixelSize(at: outputURL.path), request.isCovered(by: stored) {
                let claimed = lock.withLock {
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
            lock.unlock()
            if let request, let stored = VideoThumbnailAsset.pixelSize(at: outputURL.path), request.isCovered(by: stored) {
                completion(existing)
                return .ready
            }
            completion(nil)
            return .pending
        }
        let source = VideoThumbnailGeneration(path: normalized, revision: revision, generation: cacheGeneration,
                                              outputURL: outputURL, consumer: consumer, onReady: onReady)
        thumbnailInFlight[normalized] = source
        lock.unlock()

        generateThumbnailAsset(source, request: request)
        return .pending
    }

    private func generateThumbnailAsset(_ source: VideoThumbnailGeneration, request: ThumbnailRequest?,
                                        storedPixels: CGSize? = nil, asset: AVURLAsset? = nil, nativeSize: CGSize? = nil) {
        thumbnailQueue.async {
            guard self.isCurrentThumbnailGeneration(source) else { return }
            let storedPixels = storedPixels ?? (asset == nil && request != nil
                ? VideoThumbnailAsset.pixelSize(at: source.outputURL.path) : nil)
            if let request, let storedPixels, request.isCovered(by: storedPixels, nativeSize: nativeSize) {
                self.finishThumbnailAsset(source, asset: asset, nativeSize: nativeSize, pixels: storedPixels)
                return
            }
            let avAsset = asset ?? AVURLAsset(url: URL(filePath: source.path, directoryHint: .notDirectory))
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

    private func thumbnailNativeSize(for asset: AVAsset) async -> CGSize? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let transformed = CGRect(origin: .zero, size: size).applying(transform).size
        let native = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        return native.width.isFinite && native.height.isFinite && native.width > 0 && native.height > 0 ? native : nil
    }

    func thumbnailForDelivery(_ asset: VideoThumbnailAsset?, forSource path: String,
                              generation: UInt64) -> VideoThumbnailAsset? {
        guard let asset, self.generation == generation else { return nil }
        if asset.isGenerated, VideoStillFrame.currentCachedPath(asset.path, forSource: path) == nil { return nil }
        return asset
    }

    private func finishThumbnailAsset(_ source: VideoThumbnailGeneration, asset: AVURLAsset?, nativeSize: CGSize?,
                                      pixels: CGSize?, jpeg: Data? = nil) {
        let staged = jpeg.map { _ in
            source.outputURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".thumbnail-\(UUID().uuidString).pending", isDirectory: false)
        }
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        let readyToPublish: Bool
        if let jpeg, let staged {
            readyToPublish = (try? jpeg.write(to: staged)) != nil
        } else {
            readyToPublish = pixels != nil
        }

        lock.lock()
        guard thumbnailInFlight[source.path] === source else { lock.unlock(); return }
        // An AV decode can outlive both the file at its path and the active slot.
        guard VideoStillFrame.sourceRevision(at: source.path) == source.revision else {
            removeThumbnailInFlight(for: source.path)
            lock.unlock()
            return
        }
        let published = readyToPublish && (staged.map { publishJPEG($0, to: source.outputURL) } ?? true)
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
            thumbnailGenerationFailures[source.path] = (source.revision, ContinuousClock.now)
            completed = source.consumers
        }
        source.consumers = remaining
        if remaining.isEmpty { thumbnailInFlight.removeValue(forKey: source.path) }
        lock.unlock()

        let deliveries = completed
        let wroteJPEG = published && staged != nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let current = self.thumbnailForDelivery(output, forSource: source.path, generation: source.generation)
                if wroteJPEG, current != nil { source.onReady(source.path) }
                deliveries.forEach { $0.completion(current) }
            }
        }
        if let pixels, let request = remaining.lazy.compactMap(\.request).max(by: {
            $0.scale(for: nativeSize ?? pixels) < $1.scale(for: nativeSize ?? pixels)
        }) {
            generateThumbnailAsset(source, request: request, storedPixels: pixels, asset: asset, nativeSize: nativeSize)
        }
    }

    private func publishJPEG(_ staged: URL, to output: URL) -> Bool {
        let files = FileManager.default
        let slot = output.deletingLastPathComponent()
        do { try files.createDirectory(at: slot, withIntermediateDirectories: true) }
        catch { return false }
        guard rename(staged.path, output.path) == 0 else { return false }
        if let previous = try? files.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil) {
            for file in previous where file.lastPathComponent != output.lastPathComponent { try? files.removeItem(at: file) }
        }
        return true
    }
}
