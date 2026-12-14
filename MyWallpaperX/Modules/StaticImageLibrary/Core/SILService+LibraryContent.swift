import Foundation

extension SILService {
    func libraryContentItems(from values: [SILWallpaper],
        reusing confirmed: [Bool?] = []) async -> [WallpaperContentItem] {
        // SILWallpaper stays on its actor. Only immutable file inputs cross to the worker.
        // Only this exact ordered snapshot can supply known facts. Unknown slots still require a probe.
        let aligned = confirmed.count == values.count
        let inputs = values.indices.map { index in
            let value = values[index]
            let reference = WallpaperReference(provider: .staticImageLibrary, sourceID: value.id)
            return (reference, value.path, aligned ? confirmed[index] : nil)
        }
        let worker = Task.detached(priority: .utility) {
            var facts: [WallpaperReference: WallpaperContentLocalFacts] = [:]
            for (reference, path, reuse) in inputs {
                guard !Task.isCancelled else { return facts }
                let available: Bool
                if let reuse { available = reuse }
                else {
                    var directory: ObjCBool = false
                    available = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                        && !directory.boolValue && FileManager.default.isReadableFile(atPath: path)
                }
                facts[reference] = WallpaperContentLocalFacts(isPublishedLocally: true,
                    isAvailable: available, canPlay: available, canDelete: true,
                    canQuickLook: true, localURL: URL(fileURLWithPath: path))
            }
            return facts
        }
        let facts = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return [] }
        return values.compactMap { value in
            let reference = WallpaperReference(provider: .staticImageLibrary, sourceID: value.id)
            return facts[reference].map { StaticImageLibraryContentProjection.project(value, facts: $0) }
        }
    }
}
