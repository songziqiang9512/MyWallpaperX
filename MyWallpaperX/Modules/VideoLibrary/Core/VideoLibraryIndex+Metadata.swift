import AVFoundation
import Foundation

extension VideoLibraryIndex {
    nonisolated struct RowKey: Hashable, Sendable {
        let id: String
        let path: String

        init(_ row: VideoWallpaper) {
            id = row.id
            path = row.path
        }
    }

    nonisolated struct Metadata: Sendable {
        var size: Int64?
        var duration: Int?
        var resolution: String?
    }

    // Publish sizes for sorting before waiting for AVFoundation. The same stat
    // excludes offline rows from the slower track reads.
    @concurrent
    nonisolated static func initialFileSizes(_ rows: [VideoWallpaper], startingAt first: Int = 0) async
        -> ([(RowKey, Metadata)], [Int]) {
        var sizes: [(RowKey, Metadata)] = []
        var media: [Int] = []
        for index in first..<rows.endIndex {
            guard !Task.isCancelled else { break }
            let row = rows[index]
            let needsMedia = row.duration == nil || row.resolution == nil
            guard row.fileSize == nil || needsMedia, let size = fileSize(row.path) else { continue }
            if row.fileSize == nil { sizes.append((RowKey(row), Metadata(size: size))) }
            if needsMedia { media.append(index) }
        }
        return (sizes, media)
    }

    @concurrent
    nonisolated static func readInitialMetadata(_ rows: [VideoWallpaper], offsets: [Int]) async -> [(RowKey, Metadata)] {
        var updates: [(RowKey, Metadata)] = []
        for index in offsets {
            guard !Task.isCancelled else { break }
            let row = rows[index]
            let url = URL(fileURLWithPath: row.path, isDirectory: false)
            let facts = await readMedia(url, needsDuration: row.duration == nil, needsResolution: row.resolution == nil)
            if facts.duration != nil || facts.resolution != nil { updates.append((RowKey(row), facts)) }
        }
        return updates
    }

    func updateImportedMetadata(for urls: [URL], epoch: UInt64, notify: (String) -> Void) async {
        guard wallpaperIndexSaveEpoch == epoch else { return }
        let updates = await Self.readImportedMetadata(urls)
        guard wallpaperIndexSaveEpoch == epoch else { return }
        applyImportedAssetMetadataUpdates(updates, notify: notify)
    }

    @concurrent
    nonisolated static func readImportedMetadata(_ urls: [URL]) async -> [ImportedAssetMetadataUpdate] {
        var updates: [ImportedAssetMetadataUpdate] = []
        updates.reserveCapacity(urls.count)
        for url in urls {
            guard !Task.isCancelled else { break }
            guard let size = fileSize(url.path) else { continue }
            let facts = await readMedia(url, needsDuration: true, needsResolution: true)
            updates.append(.init(path: url.path, size: size, duration: facts.duration, resolution: facts.resolution))
        }
        return updates
    }

    nonisolated private static func fileSize(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64
    }

    nonisolated private static func readMedia(_ url: URL, needsDuration: Bool, needsResolution: Bool) async -> Metadata {
        let asset = AVURLAsset(url: url)
        var facts = Metadata()
        if needsDuration, let time = try? await asset.load(.duration) {
            facts.duration = Int(exactly: time.seconds.rounded())
        }
        if needsResolution, let track = try? await asset.loadTracks(withMediaType: .video).first,
           let displaySize = await WallpaperVideoTrackDetails.displaySize(for: track) {
            facts.resolution = WallpaperVideoTrackDetails.resolutionText(for: displaySize)
        }
        return facts
    }
}
