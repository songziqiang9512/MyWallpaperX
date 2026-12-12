import Darwin
import Foundation

extension WallpaperManager {
    /// Resolve only changed local resources off the main actor. Existing catalog
    /// values are the previous projection, not another persistent file index.
    func libraryContentItems(from values: [VideoWallpaper],
        reusing previous: ((WallpaperReference, String) -> WallpaperContentItem?)? = nil) async -> [WallpaperContentItem] {
        let inputs = values.map { value in
            let reference = WallpaperReference(provider: .videoLibrary, sourceID: value.id)
            let reuse = previous?(reference, value.path).map { ($0.publishedAvailability.isAvailable, $0.metadata.resourceRevision) }
            return (reference, value.path, reuse)
        }
        let worker = Task.detached(priority: .utility) {
            var facts: [WallpaperReference: WallpaperContentLocalFacts] = [:]
            for (reference, path, reuse) in inputs {
                guard !Task.isCancelled else { return facts }
                let available: Bool
                let revision: String?
                if let reuse {
                    (available, revision) = reuse
                } else {
                    var file = stat()
                    available = stat(path, &file) == 0 && file.st_mode & S_IFMT != S_IFDIR
                        && FileManager.default.isReadableFile(atPath: path)
                    revision = available
                        ? VideoStillFrame.sourceRevision(of: file)
                        : nil
                }
                facts[reference] = WallpaperContentLocalFacts(isPublishedLocally: true,
                    isAvailable: available, canPlay: available, canDelete: true, canQuickLook: true,
                    localURL: URL(fileURLWithPath: path), resourceRevision: revision)
            }
            return facts
        }
        let facts = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return [] }
        return values.compactMap { value in
            let reference = WallpaperReference(provider: .videoLibrary, sourceID: value.id)
            return facts[reference].map { VideoLibraryContentProjection.project(value, facts: $0) }
        }
    }
}
