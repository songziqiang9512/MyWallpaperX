import Foundation

extension SILService {
    /// With a supplied receipt, nil positions mean the caller proved distinct IDs.
    func libraryContentItems(from values: [SILWallpaper],
        reusing snapshot: (confirmed: [Bool?], positions: [WallpaperReference: [Int]]?)? = nil
    ) async -> [WallpaperContentItem] {
        let worker = Task.detached(priority: .utility) { () -> [WallpaperContentItem] in
            let confirmed = snapshot?.confirmed ?? []
            let aligned = confirmed.count == values.count
            func receipt(at index: Int) -> (available: Bool, url: URL) {
                let path = values[index].path
                let available: Bool
                if aligned, let checked = confirmed[index] {
                    available = checked
                } else {
                    var directory: ObjCBool = false
                    available = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                        && !directory.boolValue && FileManager.default.isReadableFile(atPath: path)
                }
                return (available, URL(fileURLWithPath: path))
            }
            let positions = snapshot == nil ? Dictionary(grouping: values.indices) {
                WallpaperReference(provider: .staticImageLibrary, sourceID: values[$0].id)
            } : snapshot?.positions
            // Only repeated IDs need a separate file pass; they share the last receipt, not the row metadata.
            var repeated: [(available: Bool, url: URL)] = []
            if let positions, positions.count != values.count {
                repeated.reserveCapacity(values.count)
                for index in values.indices {
                    guard !Task.isCancelled else { return [] }
                    repeated.append(receipt(at: index))
                }
            }
            var items: [WallpaperContentItem] = []
            items.reserveCapacity(values.count)
            for index in values.indices {
                guard !Task.isCancelled else { return [] }
                let value = values[index]
                let file: (available: Bool, url: URL)
                if repeated.isEmpty {
                    file = receipt(at: index)
                } else {
                    let key = WallpaperReference(provider: .staticImageLibrary, sourceID: value.id)
                    file = repeated[positions?[key]?.last ?? index]
                }
                items.append(StaticImageLibraryContentProjection.project(value, facts: .init(isPublishedLocally: true,
                    isAvailable: file.available, canPlay: file.available, canDelete: true, canQuickLook: true, localURL: file.url)))
            }
            return items
        }
        let items = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return Task.isCancelled ? [] : items
    }
}
