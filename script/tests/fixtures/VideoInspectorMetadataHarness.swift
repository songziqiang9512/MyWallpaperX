import Foundation
import AVFoundation
import CoreGraphics
import ImageIO

// Calls remain real; only their entry thread is observed from either executor.
nonisolated final class InspectorMetadataWorkProbe: @unchecked Sendable {
    static let shared = InspectorMetadataWorkProbe()
    private let lock = NSLock()
    private var entries: [String: [String: [Bool]]] = [:]
    func record(_ path: String, stage: String) {
        let onMain = Thread.isMainThread
        lock.lock(); defer { lock.unlock() }
        entries[path, default: [:]][stage, default: []].append(onMain)
    }
    func snapshot(_ path: String) -> [String: [Bool]] {
        lock.lock(); defer { lock.unlock() }
        return entries[path, default: [:]]
    }
    func avEntries(_ path: String) -> Int { snapshot(path)["av", default: []].count }
}

// Pauses after real AV work, before the original delivery cancellation check.
@MainActor enum InspectorMetadataDeliveryProbe {
    static var heldPaths: Set<String> = []
    static var pending: [String: CheckedContinuation<Void, Never>] = [:]
    static func waitIfHeld(_ path: String) async {
        if heldPaths.contains(path) {
            await withCheckedContinuation { pending[path] = $0 }
        }
    }
    static func release(_ path: String) {
        heldPaths.remove(path)
        pending.removeValue(forKey: path)?.resume()
    }
}

#if CURRENT_IMPORT_METADATA
@MainActor final class VideoLibraryIndex {
    var wallpapers: [VideoWallpaper] = []
    var initialMetadataTask: Task<Void, Never>?
    var wallpaperIndexSaveEpoch: UInt64 = 0
    // ACTUAL_IMPORT_METADATA
}
#endif

@main struct VideoInspectorMetadataHarness {

    static func writePNG(_ url: URL) {
        let context = CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination), "failed to create isolated metadata PNG")
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let invalid = root.appendingPathComponent("invalid-video.mp4")
        try Data(repeating: 0, count: 1024 * 1024).write(to: invalid)
        let png = root.appendingPathComponent("not-a-video.png")
        writePNG(png)
        let h264 = root.appendingPathComponent("real-h264.mov")
        var checks: [String: Bool] = [:]
#if CURRENT_IMPORT_METADATA
        do {
            let index = VideoLibraryIndex()
            let a = VideoWallpaper(id: "shared", title: "A", path: "/fixtures/a.mov", duration: 7)
            let b = VideoWallpaper(id: "shared", title: "B", path: "/fixtures/b.mov")
            let c = VideoWallpaper(id: "other", title: "C", path: b.path)
            var complete = a
            complete.fileSize = 8
            complete.resolution = "HD"
            index.scheduleInitialMetadata([complete])
            checks["complete-snapshot-needs-no-metadata-task"] = index.initialMetadataTask == nil

            index.wallpapers = [a, b, b, c]
            index.applyInitialMetadata([(.init(b), .init(size: 3, duration: 4))])
            var filled = b
            filled.fileSize = 3
            filled.duration = 4
            checks["single-receipt-needs-both-identifiers-and-updates-only-first-match"] =
                index.wallpapers == [a, filled, b, c]

            index.applyInitialMetadata([(.init(b), .init(resolution: "HD")), (.init(c), .init(duration: 9))])
            filled.resolution = "HD"
            var third = c
            third.duration = 9
            checks["same-id-wrong-path-cannot-consume-a-pending-receipt"] =
                index.wallpapers == [a, filled, b, third]

            index.applyInitialMetadata([(.init(a), .init(size: 8, duration: 10)),
                                        (.init(b), .init(size: 11)), (.init(a), .init(size: 12))])
            var first = a
            first.fileSize = 8
            checks["repeated-ids-use-first-receipt-per-path-and-keep-known-fields"] =
                index.wallpapers == [first, filled, b, third]
        }
#endif
        let missing = root.appendingPathComponent("missing-video.mp4")
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .medium
        let reading = String(localized: "Reading…")
        let unknown = String(localized: "Unknown")
        let huge = root.appendingPathComponent("missing-maximum-duration.mp4")
        let negative = root.appendingPathComponent("missing-negative-duration.mp4")
        var cases = [
            ("unknown-video", invalid, Optional<Int>.none, Optional<String>.none, Optional<Int64>.none, reading, reading, unknown, unknown, unknown),
            ("known-fallback-image", png, Optional(65), Optional("32×16"), Optional<Int64>(2 * 1024 * 1024), "2.00 MB", "1:05", "1:05", "32×16", unknown),
            ("missing-video", missing, Optional(17), Optional("160×90"), Optional<Int64>.none, reading, "0:17", "0:17", "160×90", unknown),
            ("largest-cached-duration", huge, Optional(Int.max), Optional("160×90"), Optional<Int64>.none,
                reading, "2562047788015215:30:07", "2562047788015215:30:07", "160×90", unknown),
            ("negative-cached-duration", negative, Optional(Int.min), Optional("160×90"), Optional<Int64>.none,
                reading, "0:00", "0:00", "160×90", unknown)
        ]
        if #available(macOS 26.0, *) {
            let diagonal = root.appendingPathComponent("diagonal.mov")
            try await VideoTrackMetadataFixtures.writeH264(diagonal, rotationAngle: .pi / 4)
            let track = try await WallpaperVideoTrackDetails.load(from: AVURLAsset(url: diagonal))
            checks["non-right-angle-track-matrix-uses-the-transformed-frame-bounds"] = track?.resolutionText == "68 × 68"
            try await VideoTrackMetadataFixtures.writeH264(h264)
#if CURRENT_IMPORT_METADATA
            let opposite = root.appendingPathComponent("diagonal-opposite.mov")
            try await VideoTrackMetadataFixtures.writeH264(opposite, rotationAngle: -.pi / 4)
            let original = root.appendingPathComponent("landscape.mov")
            try await VideoTrackMetadataFixtures.writeH264(original, rotationAngle: 0)
            let audioOnly = root.appendingPathComponent("audio-only.mov")
            try await VideoTrackMetadataFixtures.writeAudioOnlyMOV(audioOnly)
            cases.append(("known-no-video-track", audioOnly, 65, "320×180", nil, reading, "1:05", "0:01", unknown, unknown))
            let sources = [diagonal, opposite, h264, original, audioOnly]
            let index = VideoLibraryIndex()
            index.wallpapers = [
                .init(title: "complete", path: diagonal.path, duration: 3, resolution: "kept"),
                .init(title: "duration", path: opposite.path, duration: 12),
                .init(title: "resolution", path: h264.path, resolution: "original"),
                .init(title: "both missing", path: original.path),
                .init(title: "audio", path: audioOnly.path, duration: 14),
                .init(title: "offline", path: missing.path, resolution: "offline")
            ]
            index.scheduleInitialMetadata(index.wallpapers)
            await index.initialMetadataTask?.value
            let rows = index.wallpapers
            checks["initial-index-preserves-known-fields-and-offline-rows"] = rows.count == 6
                && rows.map(\.duration) == [3, 12, 1, 1, 14, nil]
                && rows.map(\.resolution) == ["kept", "68 × 68", "original", "64 × 32", nil, "offline"]
            let candidates = [
                VideoWallpaper(title: "prefix", path: missing.path, fileSize: 1, duration: 2, resolution: "kept"),
                VideoWallpaper(title: "known-size", path: opposite.path, fileSize: 1, duration: 2),
                VideoWallpaper(title: "size-only", path: h264.path, duration: 2, resolution: "kept"),
                VideoWallpaper(title: "missing", path: missing.path),
                VideoWallpaper(title: "known", path: original.path, fileSize: 3, duration: 2, resolution: "kept"),
                VideoWallpaper(title: "missing-meta", path: audioOnly.path, duration: 14)
            ]
            let (early, offsets) = await VideoLibraryIndex.initialFileSizes(candidates, startingAt: 1)
            checks["startup-size-receipts-and-media-offsets-use-the-captured-snapshot"] =
                early.map { $0.0.id } == [candidates[2].id, candidates[5].id]
                && offsets == [1, 5]
            let work = [diagonal, opposite, h264, original, audioOnly, missing].map { InspectorMetadataWorkProbe.shared.snapshot($0.path) }
            for (stage, counts) in [("library-asset", [0,1,1,1,1,0]), ("library-duration", [0,0,1,1,0,0]),
                                    ("library-track", [0,1,0,1,1,0])] {
                checks["startup-work-" + stage] = work.map { $0[stage, default: []].count } == counts
                    && work.allSatisfy { !$0[stage, default: []].contains(true) }
            }
            index.wallpapers = [.init(title: "edited", path: original.path)]
            index.scheduleInitialMetadata(index.wallpapers)
            index.wallpapers[0].duration = 102
            await index.initialMetadataTask?.value
            checks["startup-late-read-keeps-newer-metadata"] = index.wallpapers[0].duration == 102
                && index.wallpapers[0].resolution == "64 × 32"
            index.scheduleInitialMetadata(index.wallpapers)
            checks["startup-complete-row-schedules-no-track-work"] = index.initialMetadataTask == nil
            index.wallpapers = [.init(title: "retired", path: original.path)]
            index.scheduleInitialMetadata(index.wallpapers)
            let replacement = VideoWallpaper(title: "new", path: original.path)
            index.wallpapers = [replacement]
            await index.initialMetadataTask?.value
            checks["startup-does-not-write-to-reimported-path"] = index.wallpapers == [replacement]
            let imported = await VideoLibraryIndex.readImportedMetadata(sources)
            checks["import-index-reports-display-bounds-for-real-track-matrix-variants"] =
                imported.map(\.resolution) == ["68 × 68", "68 × 68", "32 × 64", "64 × 32", nil]
            checks["import-index-keeps-source-identity-length-and-duration"] = imported.map(\.path) == sources.map(\.path) && imported.allSatisfy {
                let attributes = try? FileManager.default.attributesOfItem(atPath: $0.path)
                return $0.size == attributes?[.size] as? Int64 && $0.duration == 1
            }
#endif
            cases.append(("real-h264", h264, Optional(65), Optional("320×180"), Optional<Int64>(3 * 1024 * 1024), "3.00 MB", "1:05", "0:01", "32 × 64", "H.264"))
        } else {
            FileHandle.standardError.write(Data("H264 positive skipped: pixel-buffer receiver requires macOS 26; original 38 facts still run.\n".utf8))
        }
        for (label, url, duration, resolution, cachedSize, initialSize, initialDuration, finalDuration, finalResolution, finalCodec) in cases {
            let wallpaper = VideoWallpaper(id: label, title: label, path: url.path, fileSize: cachedSize, duration: duration, resolution: resolution)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let expectedSize = String(format: "%.2f MB", Double(attributes?[.size] as? Int64 ?? 0) / (1024 * 1024))
            let creationDate = attributes?[.creationDate] as? Date
            let started = Date()
            var didReturn = false, firstWasSynchronous = false
            var values: [WallpaperInspectorDetails] = []
            var callbackThreads: [Bool] = []
            let preparationsBefore = InspectorMetadataWorkProbe.shared.avEntries(url.path)
            let beforeTemplate = InspectorMetadataWorkProbe.shared.snapshot(url.path)
            let task = loadWallpaperInspectorDetails(for: wallpaper) { value in
                if values.isEmpty { firstWasSynchronous = !didReturn }
                callbackThreads.append(Thread.isMainThread)
                values.append(value)
            }
            didReturn = true
            let first = values.first!
            checks[label + "-first-completion-is-before-function-return"] = firstWasSynchronous && values.count == 1
            checks[label + "-initial-template-already-has-all-layout-fields-and-source-path"] = first.pathText == url.path
                && !first.fileSizeText.isEmpty && !first.formatText.isEmpty && !first.addedDateText.isEmpty
                && !first.durationText.isEmpty && first.codecText == reading && !first.resolutionText.isEmpty
                && first.isLoading && first.nominalFrameRateText == nil
            // The immediate template uses indexed hints; real file facts belong to the terminal.
            checks[label + "-known-facts-and-unknown-placeholders-are-preserved"] = first.durationText == initialDuration
                && first.resolutionText == (resolution ?? reading) && first.formatText == url.pathExtension.uppercased()
            checks[label + "-initial-file-facts-use-cache-or-loading-without-file-work"] = first.fileSizeText == initialSize
                && first.addedDateText == reading && InspectorMetadataWorkProbe.shared.snapshot(url.path) == beforeTemplate
            await task.value
            let terminal = values.last!
            checks[label + "-async-terminal-keeps-source-path-and-prepared-file-facts"] = values.count == 2
                && terminal.pathText == first.pathText && terminal.fileSizeText == expectedSize
                && terminal.formatText == first.formatText && !terminal.isLoading
                && InspectorMetadataWorkProbe.shared.avEntries(url.path) - preparationsBefore == 1
            if let creationDate {
                checks[label + "-terminal-date-matches-real-filesystem-creation-date"] = terminal.addedDateText == dateFormatter.string(from: creationDate)
            } else {
                let decoded = dateFormatter.date(from: terminal.addedDateText)
                checks[label + "-missing-file-terminal-keeps-current-date-fallback"] = terminal.fileSizeText == "0.00 MB"
                    && decoded.map { $0 >= started.addingTimeInterval(-1) && $0 <= Date().addingTimeInterval(1) } == true
            }
            let terminalKey = label == "real-h264" ? "-valid-video-replaces-stale-index-hints" : "-unsupported-media-settles-with-fallback-values"
            checks[label + terminalKey] = terminal.durationText == finalDuration
                && terminal.resolutionText == finalResolution && terminal.codecText == finalCodec
            let nominalRate = Float(29.97).formatted(.number.precision(.fractionLength(0...2)))
            let expectedFPS = label == "real-h264" ? String(localized: "\(nominalRate) FPS") : nil
            checks[label + "-nominal-frame-rate-reports-known-track-only"] = terminal.nominalFrameRateText == expectedFPS
            checks[label + "-both-completions-remain-on-main"] = callbackThreads == [true, true]
            let threads = InspectorMetadataWorkProbe.shared.snapshot(url.path)
            FileHandle.standardError.write(Data(("metadata-work " + label + " " + String(describing: threads) + "\n").utf8))
            for stage in ["attributes", "formatter", "av", "track"] {
                checks[label + "-" + stage + "-initializes-once-off-main"] = threads[stage] == [false]
            }
        }
        let cancelledEntriesBefore = InspectorMetadataWorkProbe.shared.avEntries(invalid.path)
        var cancelledValues: [WallpaperInspectorDetails] = []
        let cancelled = loadWallpaperInspectorDetails(for: .init(id: "cancelled", title: "cancelled", path: invalid.path)) {
            cancelledValues.append($0)
        }
        // Cancel in the same MainActor turn, after the legitimate immediate
        // template but before the Task's AV work can publish a terminal value.
        cancelled.cancel()
        await cancelled.value
        checks["cancelled-before-task-start-does-not-prepare-av-asset"] =
            InspectorMetadataWorkProbe.shared.avEntries(invalid.path) == cancelledEntriesBefore
        checks["cancelled-real-av-task-cannot-publish-a-late-terminal-after-its-template"] = cancelledValues.count == 1
            && cancelledValues[0].pathText == invalid.path && cancelledValues[0].codecText == reading
        var replacementValues: [WallpaperInspectorDetails] = []
        let replacement = loadWallpaperInspectorDetails(for: .init(id: "replacement", title: "replacement", path: png.path)) {
            replacementValues.append($0)
        }
        await replacement.value
        checks["later-independent-source-settles-without-reviving-the-cancelled-path"] = replacementValues.count == 2
            && replacementValues.allSatisfy { $0.pathText == png.path } && cancelledValues.count == 1
        let delayed = root.appendingPathComponent("delivery-pending.png")
        try FileManager.default.copyItem(at: png, to: delayed)
        InspectorMetadataDeliveryProbe.heldPaths.insert(delayed.path)
        var delayedValues: [WallpaperInspectorDetails] = []
        let delayedTask = loadWallpaperInspectorDetails(for: .init(id: "delivery-pending", title: "delivery-pending", path: delayed.path)) {
            delayedValues.append($0)
        }
        let deadline = Date().addingTimeInterval(10)
        while InspectorMetadataDeliveryProbe.pending[delayed.path] == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        precondition(InspectorMetadataDeliveryProbe.pending[delayed.path] != nil, "real AV work did not reach its delivery boundary")
        delayedTask.cancel()
        InspectorMetadataDeliveryProbe.release(delayed.path)
        await delayedTask.value
        checks["cancel-after-real-av-work-before-main-actor-delivery-cannot-publish-final"] = delayedValues.count == 1
            && delayedValues[0].isLoading && delayedValues[0].pathText == delayed.path
        InspectorMetadataDeliveryProbe.heldPaths.insert(delayed.path)
        var resumedValues: [WallpaperInspectorDetails] = []
        let resumedTask = loadWallpaperInspectorDetails(for: .init(id: "delivery-live", title: "delivery-live", path: delayed.path)) {
            resumedValues.append($0)
        }
        let resumedDeadline = Date().addingTimeInterval(10)
        while InspectorMetadataDeliveryProbe.pending[delayed.path] == nil && Date() < resumedDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        precondition(InspectorMetadataDeliveryProbe.pending[delayed.path] != nil, "live AV task did not reach its delivery boundary")
        InspectorMetadataDeliveryProbe.release(delayed.path)
        await resumedTask.value
        checks["same-real-av-delivery-boundary-publishes-final-for-live-consumer"] = resumedValues.count == 2
            && resumedValues[0].isLoading && !resumedValues[1].isLoading && resumedValues[1].pathText == delayed.path
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
