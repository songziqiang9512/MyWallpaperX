import Darwin
import Foundation

nonisolated enum VideoLibraryLocalFiles {
    @concurrent static func isAvailable(at path: String) async -> Bool {
        readableFile(at: path) != nil
    }

    @concurrent static func items(for values: [VideoWallpaper]) async -> [WallpaperContentItem] {
        var items: [WallpaperContentItem] = []
        items.reserveCapacity(values.count)
        for value in values {
            guard !Task.isCancelled else { return [] }
            let file = readableFile(at: value.path)
            let facts = WallpaperContentLocalFacts(isPublishedLocally: true, isAvailable: file != nil,
                canPlay: file != nil, canDelete: true, canQuickLook: true,
                resourceRevision: file.map { VideoStillFrame.sourceRevision(of: $0) })
            items.append(VideoLibraryContentProjection.project(value, facts: facts))
        }
        return items
    }

    private static func readableFile(at path: String) -> stat? {
        var file = stat()
        guard stat(path, &file) == 0, file.st_mode & S_IFMT != S_IFDIR,
              FileManager.default.isReadableFile(atPath: path) else { return nil }
        return file
    }
}
