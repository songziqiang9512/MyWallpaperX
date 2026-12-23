import AppKit
import AVFoundation
import CryptoKit
import Foundation
import Synchronization
import ImageIO

// Complete production cache/static-frame methods are compiled beside this
// state shell. Desktop application records its argument; NSWorkspace is never
// called. Original AV generation, queues, epochs and sync callback bodies run.
nonisolated final class WallpaperManager: @unchecked Sendable {
    var systemDesktop: WallpaperManager { self }
    var protectedCacheEntries = Set<String>()
    // ACTUAL_CACHE_FIELDS
    let thumbnailCacheDirectory: URL
    let staticFrameCacheDirectory: URL
    struct Settings { var syncSystemWallpaper = true }
    struct SwitchState { var committed: Int? = 1 }
    // ACTUAL_SETTINGS
    var desktopFrameSync: DesktopFrameSync?
    var playbackSwitch = SwitchState()
    var currentWallpaper: VideoWallpaper?
    let importStages = ThumbnailCompletions()
    var updates: [(String, String?, Bool)] = []
    var applied: [String] = []
    init(root: URL) throws {
        thumbnailCacheDirectory = root.appendingPathComponent("thumbnails", isDirectory: true)
        staticFrameCacheDirectory = root.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staticFrameCacheDirectory, withIntermediateDirectories: true)
    }
    func updateWallpaperAssetPaths(forPath path: String, thumbnailPath: String? = nil, staticFramePath: String? = nil) {
        updates.append((path, staticFramePath, Thread.isMainThread))
    }
    func notifyThumbnailReady(forPath path: String) { importStages.record("ready-" + path, nil) }
    enum Source { case videoPreview(URL), capture(URL) }
    func apply(_ source: Source) throws {
        precondition(Thread.isMainThread)
        if case .videoPreview(let url) = source { applied.append(url.path) }
    }
    // ACTUAL_PATH_METHODS
    // ACTUAL_CLEAR_METHOD
    var videoLibrary: WallpaperManager { self }
    private let indexEpoch = Atomic<UInt64>(0)
    var wallpaperIndexSaveEpoch: UInt64 { indexEpoch.load(ordering: .relaxed) }
    func resetIndexAndPreviewsForProbe() {
        _ = indexEpoch.wrappingAdd(1, ordering: .relaxed)
        clearPreviewCacheArtifacts()
    }
    func updateImportedMetadata(for urls: [URL], epoch: UInt64, notify: @escaping (String) -> Void) async {}
    // ACTUAL_IMPORT_BATCH
    // ACTUAL_SYNC_METHOD
}


typealias SystemDesktopWallpaper = WallpaperManager
@MainActor enum WallpaperEngine {
    static var shared: Self { fatalError("Unexpected Web capture") }
    func captureWebWallpaperFrame(completion: @escaping (NSImage?) -> Void) {}
}
@MainActor enum SceneDaemonClient {
    static var shared: Self { fatalError("Unexpected Scene capture") }
    func captureSurfaceFrame(completion: @escaping (URL?) -> Void) {}
}

@main enum VideoStaticFramePipelineChecks {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        let a = root.appendingPathComponent("a.mp4"), b = root.appendingPathComponent("b.mp4")
        let invalid = root.appendingPathComponent("invalid.mp4"), missing = root.appendingPathComponent("missing.mp4")
        let observed = VideoThumbnailObservations.shared, callbacks = ThumbnailCompletions()
        var checks: [String: Bool] = [:], work: [String: [String: Int]] = [:]
        var preparationFacts: [String: [String: Int]] = [:]
        func pump(seconds: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.003)) }
            return condition()
        }
        func owner(_ name: String, source: URL? = nil) throws -> WallpaperManager {
            let value = try WallpaperManager(root: root.appendingPathComponent(name))
            value.currentWallpaper = .init(title: name, path: (source ?? a).path)
            return value
        }
        func expected(_ owner: WallpaperManager, _ url: URL, suffix: String = "_frame.jpg") -> URL {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
            if suffix == "_thumb.jpg" { return owner.thumbnailCacheDirectory.appendingPathComponent(key + suffix) }
            return owner.staticFrameCacheSlot(forKey: key)
                .appendingPathComponent(VideoStillFrame.cacheFileName(for: VideoStillFrame.sourceRevision(at: path)!))
        }
        func expectedThumbnail(_ owner: WallpaperManager, _ url: URL) -> URL {
            let path = owner.normalizedPath(url.path)
            return owner.thumbnailOutputURL(forKey: owner.cacheKey(forNormalizedPath: path),
                revision: VideoStillFrame.sourceRevision(at: path)!)
        }
        func signature(_ path: String?) -> String? {
            guard let path, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  CGImageSourceGetType(source) as String? == "public.jpeg",
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == 512, image.height == 288 else { return nil }
            var bytes = [UInt8](repeating: 0, count: 16 * 9 * 4)
            let valid = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: 16, height: 9,
                    bitsPerComponent: 8, bytesPerRow: 16 * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
                return true
            }
            guard valid else { return nil }
            return SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        }
        func request(_ manager: WallpaperManager, _ url: URL, _ name: String) {
            manager.generateStaticFrameIfNeeded(for: url) { callbacks.record(name, $0) }
        }
        func generate(_ manager: WallpaperManager, _ url: URL, _ name: String) -> String? {
            manager.previewTasks.staticFrameQueue.async {
                let path = manager.generateStaticFrame(for: url)
                DispatchQueue.main.async { callbacks.record(name, path) }
            }
            precondition(pump { callbacks.count(name) == 1 }, "direct AV worker did not finish")
            return callbacks.path(name)
        }
        func hold(_ manager: WallpaperManager) -> DispatchSemaphore {
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            manager.previewTasks.staticFrameQueue.async {
                entered.signal()
                precondition(release.wait(timeout: .now() + 12) == .success, "owned queue gate timed out")
            }
            precondition(entered.wait(timeout: .now() + 3) == .success)
            return release
        }
        let reference = try owner("reference")
        let referenceA = generate(reference, a, "reference-a")
        let referenceB = generate(reference, b, "reference-b")
        let pixelsA = signature(referenceA), pixelsB = signature(referenceB)
        precondition(pixelsA != nil && pixelsB != nil && pixelsA != pixelsB, "distinct real JPEG controls required")

        let basic = try owner("basic")
        request(basic, a, "cold")
        checks["coldRealAVJPEGAndMainCallback"] = pump { callbacks.count("cold") == 1 }
            && signature(callbacks.path("cold")) == pixelsA
            && callbacks.path("cold") == expected(basic, a).path
        let decodes = observed.count(a)
        request(basic, a, "cached")
        checks["cacheHitCompletesSynchronouslyWithoutDecode"] = callbacks.count("cached") == 1
            && callbacks.path("cached") == callbacks.path("cold") && observed.count(a) == decodes
        try fm.removeItem(at: expected(basic, a))
        request(basic, a, "repaired")
        checks["deletedOutputRegeneratesActualJPEG"] = pump { callbacks.count("repaired") == 1 }
            && signature(callbacks.path("repaired")) == pixelsA && observed.count(a) == decodes + 1
        request(basic, missing, "missing"); request(basic, invalid, "invalid")
        checks["missingAndCorruptCompleteOnceWithNil"] = pump {
            callbacks.count("missing") == 1 && callbacks.count("invalid") == 1
        } && callbacks.path("missing") == nil && callbacks.path("invalid") == nil

        do {
            let value = try owner("import-and-playback")
            var ready = false
            value.generateThumbnail(for: a) { ready = $0 != nil }
            precondition(pump { ready })
            let decoding = observed.holdNext(a), before = observed.count(a)
            value.scheduleImportedAssetsProcessing([a])
            precondition(pump { decoding.didEnter })
            request(value, b, "other-during-import")
            checks["unrelatedSourceFinishesWhileImportIsHeld"] = pump { callbacks.count("other-during-import") == 1 }
                && signature(callbacks.path("other-during-import")) == pixelsB
            request(value, a, "play-during-import")
            // Give an independent worker the opportunity to reach AV while the first decode is held.
            let queued = DispatchSemaphore(value: 0)
            value.previewTasks.staticFrameQueue.async { queued.signal() }
            _ = queued.wait(timeout: .now() + 0.5)
            decoding.release.signal()
            let imported = DecodeHold()
            value.importAssetPipelineQueue.async { DispatchQueue.main.async { imported.arrive() } }
            checks["importAndPlaybackShareOneActualDecode"] = pump {
                imported.didEnter && callbacks.count("play-during-import") == 1
            } && observed.count(a) == before + 1 && signature(callbacks.path("play-during-import")) == pixelsA
        }
        do {
            let value = try owner("clear-during-import")
            var ready = false
            value.generateThumbnail(for: a) { ready = $0 != nil }
            precondition(pump { ready })
            let old = observed.holdNext(a)
            value.scheduleImportedAssetsProcessing([a])
            precondition(pump { old.didEnter })
            value.clearPreviewCacheArtifacts()
            request(value, a, "rebuild-after-clear")
            let fresh = pump { callbacks.count("rebuild-after-clear") == 1 }
            let updated = callbacks.path("rebuild-after-clear")
            let originalFile = updated.flatMap { try? fm.attributesOfItem(atPath: $0)[.systemFileNumber] as? NSNumber }
            old.release.signal()
            let drained = DecodeHold()
            value.importAssetPipelineQueue.async { DispatchQueue.main.async { drained.arrive() } }
            checks["newGenerationNeverWaitsForOrGetsReplacedByOldImport"] = try fresh && pump { drained.didEnter }
                && originalFile != nil && fm.attributesOfItem(atPath: expected(value, a).path)[.systemFileNumber] as? NSNumber == originalFile
                && value.updates.count == 1 && signature(updated) == pixelsA
        }
        do {
            let value = try owner("clear-unblocks-static-frame-coalescing")
            let oldDecode = observed.holdNext(a)
            let waits = observed.staticFrameWaitCount
            let oldGeneration = value.previewTasks.generation
            let direct = ThumbnailCompletions()
            // Exercise the real queue's blocking path plus an independent
            // producer. Observe entry only; no semaphore or callback is mocked.
            value.importAssetPipelineQueue.async {
                let frame = value.generateStaticFrame(for: a, generation: oldGeneration)
                DispatchQueue.main.async { direct.record("producer", frame) }
            }
            precondition(pump { oldDecode.didEnter }, "the old AV owner must be held")
            request(value, a, "old-coalesced-playback")
            precondition(pump { observed.staticFrameWaitCount > waits },
                "the old playback waiter must join the original JPEG")
            value.clearPreviewCacheArtifacts()
            request(value, a, "rebuild-while-old-AV-is-held")
            var oldReturnedBeforeAV = false
            let freshBeforeOld = pump(seconds: 6) {
                oldReturnedBeforeAV = callbacks.count("old-coalesced-playback") == 1
                    && callbacks.path("old-coalesced-playback") == nil && direct.count("producer") == 0
                return oldReturnedBeforeAV && callbacks.count("rebuild-while-old-AV-is-held") == 1
            }
            oldDecode.release.signal()
            checks["clearWakesCoalescedPlaybackBeforeOldAVReturns"] = freshBeforeOld && oldReturnedBeforeAV
                && signature(callbacks.path("rebuild-while-old-AV-is-held")) == pixelsA
            let rebuilt = pump {
                direct.count("producer") == 1 && callbacks.count("rebuild-while-old-AV-is-held") == 1
            }
            checks["oldStaticFrameOwnerCannotAffectRebuiltGeneration"] = rebuilt
                && direct.path("producer") == nil
                && callbacks.count("old-coalesced-playback") == 1
                && callbacks.path("old-coalesced-playback") == nil
                && value.updates.count == 1 && signature(callbacks.path("rebuild-while-old-AV-is-held")) == pixelsA
        }
        do {
            let first = root.appendingPathComponent("reset-first.mp4")
            let retired = root.appendingPathComponent("reset-retired.mp4")
            let fresh = root.appendingPathComponent("reset-fresh.mp4")
            for source in [first, retired, fresh] { try fm.copyItem(at: a, to: source) }
            let value = try owner("index-reset", source: first)
            let blocked = observed.holdNext(first), before = observed.count(retired)
            value.scheduleImportedAssetsProcessing([first, retired])
            precondition(pump { blocked.didEnter })
            value.resetIndexAndPreviewsForProbe()
            let oldDrained = DecodeHold()
            value.importAssetPipelineQueue.async { oldDrained.arrive() }
            let drainedWhileOldAVStillHeld = pump { oldDrained.didEnter }
            blocked.release.signal()
            let retiredThumbnail = expectedThumbnail(value, retired)
            checks["indexResetRetiresRemainingImportThumbnailsAndFrames"] = drainedWhileOldAVStillHeld
                && observed.count(retired) == before && !fm.fileExists(atPath: retiredThumbnail.path)
                && !fm.fileExists(atPath: expected(value, first).path) && !fm.fileExists(atPath: expected(value, retired).path)
                && value.updates.isEmpty
            value.scheduleImportedAssetsProcessing([fresh])
            checks["newImportStillProducesAfterIndexReset"] = pump { value.updates.count == 1 }
                && value.updates.first?.0 == value.normalizedPath(fresh.path)
                && signature(expected(value, fresh).path) == pixelsA
        }
        for kind in ["import", "fallback"] {
            let source = root.appendingPathComponent("late-" + kind + ".mp4")
            try fm.copyItem(at: a, to: source)
            let value = try owner("late-" + kind, source: source)
            var ready = false
            value.generateThumbnail(for: source) { ready = $0 != nil }
            precondition(pump { ready })
            let old = expected(value, source)
            let queued = DispatchSemaphore(value: 0)
            if kind == "import" {
                value.scheduleImportedAssetsProcessing([source])
                value.importAssetPipelineQueue.async { queued.signal() }
            } else {
                value.scheduleStaticFrameGeneration(for: source, preparation: .thumbnailFallback(ThumbnailRequest(width: 1200, height: 900, mode: .fill)))
                value.previewTasks.staticFrameQueue.asyncAfter(deadline: .now() + 1.7) { queued.signal() }
            }
            // Replace the source after JPEG publication while main delivery is still queued.
            precondition(queued.wait(timeout: .now() + 6) == .success && fm.fileExists(atPath: old.path))
            try fm.removeItem(at: source)
            try fm.copyItem(at: b, to: source)
            let delivered = DecodeHold()
            DispatchQueue.main.async { delivered.arrive() }
            checks[kind + "DoesNotAttachPreviousRevisionOnMain"] = pump { delivered.didEnter }
                && value.updates.isEmpty && value.previewTasks.noScheduledFrames
            request(value, source, kind + "-new")
            checks[kind + "ReplacementCanRegenerate"] = pump { callbacks.count(kind + "-new") == 1 }
                && signature(callbacks.path(kind + "-new")) == pixelsB && !fm.fileExists(atPath: old.path)
        }

        let queuedAlias = root.appendingPathComponent("queued-alias.mp4")
        try fm.createSymbolicLink(at: queuedAlias, withDestinationURL: a)
        let queued = try owner("queued", source: queuedAlias)
        let releaseQueued = hold(queued)
        request(queued, queuedAlias, "retargeted")
        try fm.removeItem(at: queuedAlias)
        try fm.createSymbolicLink(at: queuedAlias, withDestinationURL: b)
        releaseQueued.signal()
        checks["queuedWorkerResolvesRetargetAndLabelsCurrentBytes"] = pump { callbacks.count("retargeted") == 1 }
            && callbacks.path("retargeted") == expected(queued, b).path
            && signature(callbacks.path("retargeted")) == pixelsB
            && !fm.fileExists(atPath: expected(queued, a).path)

        let scheduledAlias = root.appendingPathComponent("scheduled-alias.mp4")
        try fm.createSymbolicLink(at: scheduledAlias, withDestinationURL: a)
        let scheduled = try owner("scheduled", source: scheduledAlias)
        let beforeSchedule = observed.count(b)
        observed.resetWork()
        scheduled.scheduleStaticFrameGeneration(for: scheduledAlias)
        scheduled.scheduleStaticFrameGeneration(for: scheduledAlias)
        work["scheduleTwoSynchronousMisses"] = observed.work
        try fm.removeItem(at: scheduledAlias)
        try fm.createSymbolicLink(at: scheduledAlias, withDestinationURL: b)
        checks["delayedWorkerRetargetAndOriginalScheduleRetirement"] = pump { scheduled.updates.count == 1 }
            && scheduled.updates.first?.0 == scheduledAlias.path
            && scheduled.updates.first?.1 == expected(scheduled, b).path
            && signature(scheduled.updates.first?.1) == pixelsB
            && observed.count(b) == beforeSchedule + 1 && scheduled.previewTasks.noScheduledFrames
            && !fm.fileExists(atPath: expected(scheduled, a).path)

        let fourK = root.appendingPathComponent("four-k.mp4")
        let covered = ThumbnailRequest(width: 128, height: 128, mode: .fill)
        let larger = ThumbnailRequest(width: 800, height: 800, mode: .fill)
        for name in ["current-default-ready", "four-k-ready", "default-full", "undersized", "bad-header", "legacy-only"] {
            let source = name == "four-k-ready" ? fourK : a
            let value = try owner("preparation-" + name, source: source)
            let release = hold(value)
            var released = false
            defer { if !released { release.signal() } }
            if name == "default-full" { value.scheduleStaticFrameGeneration(for: source) }
            else {
                let request = name == "four-k-ready" ? covered : name == "undersized" ? larger : nil
                value.scheduleStaticFrameGeneration(for: source, preparation: .thumbnailFallback(request))
            }
            precondition(!value.previewTasks.noScheduledFrames)
            let thumbnailURL = expectedThumbnail(value, source)
            var thumbnail: VideoThumbnailAsset?
            if name == "bad-header" {
                try fm.createDirectory(at: thumbnailURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("not a JPEG".utf8).write(to: thumbnailURL)
            } else if name == "legacy-only" {
                try fm.copyItem(atPath: referenceA!, toPath: expected(value, source, suffix: "_thumb.jpg").path)
            } else {
                value.generateThumbnail(for: source, request: covered) { thumbnail = $0 }
                precondition(pump { thumbnail != nil }, "owned thumbnail did not complete")
            }
            let thumbnailPixels = VideoThumbnailAsset.pixelSize(at: thumbnailURL.path)
            if name == "four-k-ready" {
                checks["fallbackUsesActual4KSourceAndCoveredDecodedThumbnail"] = thumbnail?.nativeSize == CGSize(width: 3840, height: 2160)
                    && thumbnailPixels.map { covered.isCovered(by: $0) } == true
            }
            let beforeStatic = observed.count(source)
            released = true; release.signal()
            let settled = pump { value.previewTasks.noScheduledFrames }
            let frame = expected(value, source)
            let framePixels = VideoThumbnailAsset.pixelSize(at: frame.path)
            let needsFull = ["default-full", "undersized", "bad-header", "legacy-only"].contains(name)
            checks["preparation-" + name + "-preserves-required-work"] = settled
                && observed.count(source) == beforeStatic + (needsFull ? 1 : 0)
                && value.updates.count == (needsFull ? 1 : 0)
                && (needsFull ? signature(frame.path) == pixelsA : !fm.fileExists(atPath: frame.path))
            preparationFacts[name] = ["additionalAVCalls": observed.count(source) - beforeStatic,
                "modelUpdates": value.updates.count, "thumbnailWidth": Int(thumbnailPixels?.width ?? 0),
                "thumbnailHeight": Int(thumbnailPixels?.height ?? 0), "fullFrameWidth": Int(framePixels?.width ?? 0),
                "fullFrameHeight": Int(framePixels?.height ?? 0)]
        }
        do {
            let value = try owner("fallback-existing-static")
            let frame = expected(value, a)
            try fm.createDirectory(at: frame.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(atPath: referenceA!, toPath: frame.path)
            let before = observed.count(a)
            value.scheduleStaticFrameGeneration(for: a, preparation: .thumbnailFallback(larger))
            checks["fallbackReusesExistingStaticWithoutThumbnailOrAVDecode"] = pump { value.updates.count == 1 }
                && value.updates.first?.1 == frame.path && signature(frame.path) == pixelsA
                && !fm.fileExists(atPath: expectedThumbnail(value, a).path)
                && value.previewTasks.noScheduledFrames && observed.count(a) == before
        }
        do {
            let value = try owner("fallback-cleared-before-worker")
            let release = hold(value)
            var released = false
            defer { if !released { release.signal() } }
            let before = observed.count(a)
            value.scheduleStaticFrameGeneration(for: a, preparation: .thumbnailFallback(nil))
            // Keep the real delayed work queued behind the existing gate;
            // clear's empty schedule set alone is not a worker completion.
            let deadline = Date().addingTimeInterval(1.6)
            precondition(pump { Date() >= deadline })
            value.clearPreviewCacheArtifacts()
            released = true; release.signal()
            let drained = DecodeHold()
            value.previewTasks.staticFrameQueue.async { DispatchQueue.main.async { drained.arrive() } }
            checks["clearRejectsQueuedFallbackWithoutAVOrModelPublication"] = pump { drained.didEnter }
                && observed.count(a) == before && value.updates.isEmpty
                && value.previewTasks.noScheduledFrames && !fm.fileExists(atPath: expected(value, a).path)
        }

        do {
            let value = try owner("retired-before-reservation")
            let retired = value.currentCacheGeneration()
            value.clearPreviewCacheArtifacts()
            value.scheduleStaticFrameGeneration(for: a, generation: retired)
            let rejected = value.previewTasks.noScheduledFrames
            value.scheduleStaticFrameGeneration(for: a)
            checks["obsoleteFallbackCannotBlockFreshFrameAfterClear"] = rejected && pump { value.updates.count == 1 }
                && value.updates.first?.1 == expected(value, a).path && value.previewTasks.noScheduledFrames
        }

        let cleared = try owner("cleared")
        let releaseClear = hold(cleared), beforeClear = observed.count(a)
        request(cleared, a, "cleared-before-worker")
        cleared.clearPreviewCacheArtifacts(); releaseClear.signal()
        checks["clearBeforeQueueRejectsWithoutDecodeOrUpdate"] = pump { callbacks.count("cleared-before-worker") == 1 }
            && callbacks.path("cleared-before-worker") == nil && cleared.updates.isEmpty
            && observed.count(a) == beforeClear && !fm.fileExists(atPath: expected(cleared, a).path)
        let late = try owner("late")
        let decodeHold = observed.holdNext(a)
        request(late, a, "cleared-during-decode")
        precondition(pump { decodeHold.didEnter })
        late.clearPreviewCacheArtifacts(); decodeHold.release.signal()
        checks["startedOldWorkerCannotPublishCurrentGeneration"] = pump { callbacks.count("cleared-during-decode") == 1 }
            && callbacks.path("cleared-during-decode") == nil && late.updates.isEmpty
            && !fm.fileExists(atPath: expected(late, a).path)
        request(late, a, "new-generation")
        checks["newGenerationCanUseActualCurrentOutput"] = pump { callbacks.count("new-generation") == 1 }
            && signature(callbacks.path("new-generation")) == pixelsA

        let synced = try owner("synced")
        let releaseSync = hold(synced)
        observed.resetWork()
        synced.updateCommittedVideoStill(with: synced.currentWallpaper!)
        work["systemSyncSynchronousMiss"] = observed.work
        releaseSync.signal()
        checks["systemSyncMissUsesActualGeneratedCallback"] = pump { synced.applied.count == 1 }
            && signature(synced.applied.first) == pixelsA && synced.updates.count == 1
        synced.applied = []; synced.updates = []
        synced.updateCommittedVideoStill(with: synced.currentWallpaper!)
        checks["systemSyncDiskHitUpdatesAndAppliesOnceSynchronously"] = synced.applied == [expected(synced, a).path]
            && synced.updates.count == 1 && synced.updates.first?.1 == expected(synced, a).path
        for change in ["execution", "selection", "setting", "offThenOn", "bulkSettings", "replacedSync"] {
            let stopped = try owner("stopped-" + change)
            let release = hold(stopped)
            stopped.updateCommittedVideoStill(with: stopped.currentWallpaper!)
            if change == "execution" { stopped.playbackSwitch.committed = 2 }
            if change == "selection" { stopped.currentWallpaper = .init(title: "other", path: b.path) }
            if change == "setting" { stopped.settings.syncSystemWallpaper = false }
            if change == "offThenOn" {
                stopped.setSyncSystemWallpaperEnabled(false)
                stopped.setSyncSystemWallpaperEnabled(true)
            }
            if change == "bulkSettings" {
                stopped.settings = .init(syncSystemWallpaper: false)
                stopped.settings = .init(syncSystemWallpaper: true)
            }
            if change == "replacedSync" { stopped.updateCommittedVideoStill(with: stopped.currentWallpaper!) }
            release.signal()
            if change == "replacedSync" {
                checks["repeatedSyncForSameExecutionAppliesOnlyOnce"] = pump { stopped.updates.count == 2 }
                    && stopped.applied == [expected(stopped, a).path]
            } else {
                checks["systemSyncRejectsChanged-" + change] = pump { stopped.updates.count == 1 } && stopped.applied.isEmpty
            }
        }
        let replaced = root.appendingPathComponent("same-path.mp4")
        let staged = root.appendingPathComponent("staged-replacement.mp4")
        let paddedSize = try [a, b].map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize! }.max()! + 1
        func replaceSource(with original: URL) throws {
            try fm.copyItem(at: original, to: staged)
            let handle = try FileHandle(forWritingTo: staged)
            try handle.truncate(atOffset: UInt64(paddedSize))
            try handle.close()
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 4)], ofItemAtPath: staged.path)
            guard rename(staged.path, replaced.path) == 0 else { throw POSIXError(.EIO) }
        }
        let replacement = try owner("replacement", source: replaced)
        try replaceSource(with: a)
        let sourceKey = replacement.cacheKey(forNormalizedPath: replacement.normalizedPath(replaced.path))
        let legacy = replacement.staticFrameCacheDirectory.appendingPathComponent("\(sourceKey)_frame.jpg")
        try fm.copyItem(atPath: referenceB!, toPath: legacy.path)
        checks["legacyFrameIsIgnoredForTheCurrentSource"] = replacement.existingStaticFramePath(for: replaced) == nil
            && VideoStillFrame.currentCachedPath(legacy.path, forSource: replaced.path) == nil
        let oldFrame = generate(replacement, replaced, "before")!
        let staleWallpaper = VideoWallpaper(title: "old", path: replaced.path, staticFramePath: oldFrame)
        try replaceSource(with: b)
        checks["samePathNewInodeRejectsOldPosterBeforeGeneration"] =
            VideoStillFrame.currentCachedPath(oldFrame, forSource: replaced.path) == nil
            && replacement.existingStaticFramePath(for: replaced) == nil
            && signature(oldFrame) == pixelsA && fm.fileExists(atPath: legacy.path)
        replacement.updateCommittedVideoStill(with: staleWallpaper)
        checks["desktopSyncUsesNewPixelsAndRetiresOnlyOldVersion"] = replacement.applied.isEmpty
            && pump { replacement.applied.count == 1 } && signature(replacement.applied.first) == pixelsB
            && replacement.applied.first == expected(replacement, replaced).path && !fm.fileExists(atPath: oldFrame)
        let warmed = observed.count(replaced)
        replacement.updateCommittedVideoStill(with: staleWallpaper)
        checks["desktopSyncReusesCurrentRevisionWithoutDecode"] = replacement.applied.count == 2
            && Set(replacement.applied).count == 1 && observed.count(replaced) == warmed

        try replaceSource(with: a)
        let inFlight = observed.holdNext(replaced)
        request(replacement, replaced, "replace-during-decode")
        precondition(pump { inFlight.didEnter })
        try replaceSource(with: b)
        inFlight.release.signal()
        checks["replacementDuringDecodeCannotPublishOldFrame"] = pump { callbacks.count("replace-during-decode") == 1 }
            && callbacks.path("replace-during-decode") == nil
        replacement.settings.syncSystemWallpaper = false
        let preRefresh = replacement.updates.count
        replacement.updateCommittedVideoStill(with: staleWallpaper)
        checks["playbackWithSystemSyncDisabledRepairsThePosterOffMain"] = pump { replacement.updates.count > preRefresh }
            && replacement.applied.count == 2 && signature(replacement.updates.last?.1) == pixelsB
        let slot = expected(replacement, replaced).deletingLastPathComponent()
        checks["retainsOnlyCurrentSourceFrame"] = signature(replacement.updates.last?.1) == pixelsB
            && (try? fm.contentsOfDirectory(atPath: slot.path)) == [expected(replacement, replaced).lastPathComponent]
            && Set((try? fm.contentsOfDirectory(atPath: replacement.staticFrameCacheDirectory.path)) ?? [])
                == [slot.lastPathComponent, legacy.lastPathComponent]

        checks["allCallbacksOnceOnMainAndUpdatesOnMain"] = callbacks.onceOnMain
            && [basic, queued, scheduled, cleared, late, synced, replacement].allSatisfy { $0.updates.allSatisfy { $0.2 } }
        checks["realDecodeOffMainAndNoOutstandingDecode"] = observed.boundedOffMain
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["checks": checks, "work": work,
            "referencePixels": [pixelsA!, pixelsB!], "preparation": preparationFacts], options: [.sortedKeys]), as: UTF8.self))
    }
}
