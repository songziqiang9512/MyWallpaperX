import Foundation

extension SILService {
    func libraryContentItems(from values: [SILWallpaper],
        reusing snapshot: (confirmed: [Bool?], positions: [WallpaperReference: [Int]])? = nil
    ) async -> [WallpaperContentItem] {
        // Only immutable paths and checked flags leave the SIL actor, in source order.
        let paths = values.map(\.path)
        let confirmed = snapshot?.confirmed ?? []
        let aligned = confirmed.count == paths.count
        let worker = Task.detached(priority: .utility) {
            var receipts: [(available: Bool, url: URL)] = []
            receipts.reserveCapacity(paths.count)
            for index in paths.indices {
                guard !Task.isCancelled else { return receipts }
                let path = paths[index]
                let available: Bool
                if aligned, let checked = confirmed[index] {
                    available = checked
                } else {
                    var directory: ObjCBool = false
                    available = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                        && !directory.boolValue && FileManager.default.isReadableFile(atPath: path)
                }
                receipts.append((available, URL(fileURLWithPath: path)))
            }
            return receipts
        }
        let receipts = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, receipts.count == values.count else { return [] }

        // Only full catalog refreshes own an existing positions table. On a repeated ID
        // keep each row's metadata but take the last file receipt, as before.
        let positions = snapshot?.positions ?? Dictionary(grouping: values.indices) {
            WallpaperReference(provider: .staticImageLibrary, sourceID: values[$0].id)
        }
        let unique = positions.count == values.count
        return values.indices.map { index in
            let value = values[index]
            let source = unique ? index
                : positions[WallpaperReference(provider: .staticImageLibrary, sourceID: value.id)]?.last ?? index
            let (available, url) = receipts[source]
            return StaticImageLibraryContentProjection.project(value, facts: .init(isPublishedLocally: true,
                isAvailable: available, canPlay: available, canDelete: true, canQuickLook: true, localURL: url))
        }
    }
}
