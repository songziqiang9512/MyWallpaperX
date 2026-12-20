import AppKit

/// Demand-lifetime artwork composition. The source pipelines retain ownership
/// of decoded pixels, file identity, scheduling and in-flight request sharing.
@MainActor final class WallpaperLibraryArtworkProvider {
    typealias Cancellation = () -> Void
    typealias Loader = (WallpaperContentItem, @escaping (NSImage?) -> Void) -> Cancellation
    struct Identity: Equatable {
        let reference: WallpaperReference
        private let path: String, thumbnailPath: String, preview: String, video: String, revision: String
        private let availability: WallpaperPublishedAvailability
        private let fileSize: Int64?
        private let dateText: String

        init(_ content: WallpaperContentItem) {
            reference = content.providerReference
            path = content.locator.path ?? ""
            thumbnailPath = content.metadata.thumbnailPath ?? ""
            preview = content.metadata.previewURL?.absoluteString ?? ""
            video = content.metadata.previewVideoURL?.absoluteString ?? ""
            revision = content.metadata.resourceRevision ?? ""
            availability = content.publishedAvailability
            fileSize = content.metadata.fileSizeBytes
            // Keep the existing displayed date identity, including its precision.
            dateText = String(describing: content.metadata.modifiedAt)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.reference == rhs.reference && lhs.availability == rhs.availability && lhs.fileSize == rhs.fileSize
                && WallpaperReference.sameSourceBytes(lhs.path, rhs.path)
                && WallpaperReference.sameSourceBytes(lhs.thumbnailPath, rhs.thumbnailPath)
                && WallpaperReference.sameSourceBytes(lhs.preview, rhs.preview)
                && WallpaperReference.sameSourceBytes(lhs.video, rhs.video)
                && WallpaperReference.sameSourceBytes(lhs.revision, rhs.revision) && lhs.dateText == rhs.dateText
        }

        var tintAssets: [String] {
            [path, thumbnailPath, preview, video, revision, availability.rawValue, String(describing: fileSize), dateText]
                .map { Data($0.utf8).base64EncodedString() }
        }
    }
    private final class Cover {
        let identity: Identity?
        let customAssetID: UUID?
        weak var sourceImage: NSImage?
        var cancellation: Cancellation?
        init(_ identity: Identity?, customAssetID: UUID?) { self.identity = identity; self.customAssetID = customAssetID }
        func cancel() { let pending = cancellation; cancellation = nil; pending?() }
    }
    private enum TintTarget { case none, content(Identity), directory(UUID) }
    private let loader: Loader
    private var entries: [UUID: WallpaperPlaylistDirectoryEntry] = [:]
    private var resolve: ([WallpaperReference]) -> [WallpaperContentItem] = { _ in [] }
    private var demands: [UUID: Set<UUID>] = [:]
    private var covers: [UUID: Cover] = [:]
    private var rendered: [UUID: WallpaperPlaylistArtwork] = [:]
    private var customCovers: [UUID: UUID] = [:]
    private var resetEpoch: UUID?
    var loadCustomCover: ((UUID, @escaping (NSImage?) -> Void) -> Cancellation)?
    private var reconciliation = UUID()
    private var tintTarget = TintTarget.none
    private var tintRevision: UInt64 = 0
    private var directoryTintDemanded = false
    private var lastDirectoryTintImage: NSImage?
    let currentListTintSource = ListThumbnailTintSource()
    let currentPlaybackTintSource = ListThumbnailTintSource()
    var onCoversChanged: (([UUID: WallpaperPlaylistArtwork]) -> Void)?

    init(loader: @escaping Loader) { self.loader = loader }
    isolated deinit { for cover in covers.values { cover.cancel() } }

    convenience init(manager: WallpaperManager, images: SILService, steam: SteamWorkshopService, pixabay: PixabayService) {
        self.init(loader: Self.liveLoader(manager: manager, images: images, steam: steam, pixabay: pixabay))
    }

    static func liveLoader(manager: WallpaperManager, images: SILService, steam: SteamWorkshopService, pixabay: PixabayService) -> Loader {
        let videos = AppKitThumbnailProvider(wallpaperManager: manager)
        let stills = SILThumbnailProvider()
        return { content, completion in
            let reference = content.providerReference
            guard content.publishedAvailability == .available else { completion(nil); return {} }
            switch reference.provider {
            case .videoLibrary:
                guard let row = reference.firstMatchingSource(in: manager.wallpapers, id: { $0.id }) else { completion(nil); return {} }
                let cancellation = videos.loadThumbnail(for: row, priority: .prefetch, completion: completion)
                return { cancellation.cancel() }
            case .staticImageLibrary:
                guard let row = reference.firstMatchingSource(in: images.wallpapers, id: { $0.id }) else { completion(nil); return {} }
                let cancellation = ThumbnailCacheRequestCancellation()
                stills.load(path: row.path, priority: .prefetch, cancellation: cancellation) { result in
                    if case .image(let image) = result { completion(image) } else { completion(nil) }
                }
                return { cancellation.cancel() }
            case .steamWorkshop:
                guard let row = steam.libraryDownloadRecord(for: reference) else { completion(nil); return {} }
                let item = row.displayItem ?? SteamWorkshopDownloadGridSupport.fallbackDisplayItem(for: row)
                let urls = steamWorkshopPreviewSources(item: item, record: row)
                let state = SteamWorkshopPreviewState(loaders: .live(priority: .prefetch))
                state.onChange = { [weak state] in
                    guard let state, let image = state.image else { return }
                    state.onChange = nil
                    state.reset()
                    completion(image)
                }
                state.configure(previewURL: urls.primary, fallbackImageURL: urls.fallback,
                                fallbackVideoURL: row.videoURL, maxPixelSize: 256)
                return { state.onChange = nil; state.reset() }
            case .pixabay:
                guard let id = Int(reference.sourceID), reference.matchesSourceID(String(id)),
                      let row = pixabay.downloadedContent.entry(id: id) else { completion(nil); return {} }
                let cancellation = ThumbnailCacheRequestCancellation()
                PixabayDownloadedThumbnailStore.loadThumbnail(row, priority: .prefetch, cancellation: cancellation) { _, image in completion(image) }
                return { cancellation.cancel() }
            case .wallhaven, .pixiv:
                let library = OnlineImageLibrary.shared
                guard let record = library.record(for: reference), record.revision.uuidString == content.metadata.resourceRevision,
                      let url = library.localURL(for: record) else { completion(nil); return {} }
                let cancellation = ThumbnailCacheRequestCancellation()
                stills.load(path: url.path, priority: .prefetch, cancellation: cancellation) { result in
                    if case .image(let image) = result { completion(image) } else { completion(nil) }
                }
                return { cancellation.cancel() }
            }
        }
    }

    // The prepared unfiltered directory is also the source for the visible page header.
    func directoryEntry(for id: UUID) -> WallpaperPlaylistDirectoryEntry? { entries[id] }

    /// The resolver returns one value per input reference, in that order, using
    /// one current catalog/relationship projection for the entire visible batch.
    func update(entries: [WallpaperPlaylistDirectoryEntry], resetEpoch: UUID? = nil,
                customCovers: [UUID: UUID] = [:], resolve: @escaping ([WallpaperReference]) -> [WallpaperContentItem]) {
        let expected = UUID()
        reconciliation = expected
        self.entries = Dictionary(entries.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.resolve = resolve
        self.customCovers = customCovers
        if self.resetEpoch != resetEpoch {
            self.resetEpoch = resetEpoch
            let retired = Array(covers.values)
            covers.removeAll(); rendered.removeAll()
            lastDirectoryTintImage = nil
            retired.forEach { $0.cancel() }
            guard reconciliation == expected else { return }
            currentListTintSource.invalidate()
            guard reconciliation == expected else { return }
            onCoversChanged?(rendered)
            guard reconciliation == expected else { return }
        }
        reconcile()
    }

    func setDemand(sourceToken: UUID, playlistIDs: Set<UUID>) {
        guard (demands[sourceToken] ?? []) != playlistIDs else { return }
        if playlistIDs.isEmpty { demands.removeValue(forKey: sourceToken) }
        else { demands[sourceToken] = playlistIDs }
        reconcile()
    }

    /// A direct consumer receives an independent lease in the original cache.
    func load(content: WallpaperContentItem, completion: @escaping (NSImage?) -> Void) -> Cancellation {
        loader(content, completion)
    }

    func updateCurrentList(first: WallpaperContentItem?) {
        let identity = first.map(Identity.init)
        if case .content(let previous) = tintTarget, previous == identity { return }
        if identity == nil && isNoTint { return }
        let releasesDirectoryCover = directoryTintDemanded && directoryTintID != nil
        tintRevision &+= 1
        let expected = tintRevision
        tintTarget = identity.map(TintTarget.content) ?? .none
        lastDirectoryTintImage = nil
        // Only a directory tint holds a cover demand. Switching individual
        // wallpaper colors doesn't change the sidebar or directory batch.
        if releasesDirectoryCover { reconcile() }
        guard tintRevision == expected else { return }
        updateTint(currentListTintSource, content: first, identity: identity)
    }

    func updatePlaybackTint(_ content: WallpaperContentItem?) {
        updateTint(currentPlaybackTintSource, content: content, identity: content.map(Identity.init))
    }

    private func updateTint(_ source: ListThumbnailTintSource, content: WallpaperContentItem?, identity: Identity?) {
        source.update(id: identity?.reference.storageKey, assets: identity?.tintAssets ?? []) { [weak self] completion in
            guard let self, let content else { completion(nil); return {} }
            return self.load(content: content, completion: completion)
        }
    }

    func updateCurrentDirectory(firstPlaylistID: UUID?) {
        let previous = directoryTintID
        if firstPlaylistID == previous, firstPlaylistID != nil || isNoTint { return }
        let oldCover = directoryTintDemanded ? previous : nil
        tintRevision &+= 1
        tintTarget = firstPlaylistID.map(TintTarget.directory) ?? .none
        lastDirectoryTintImage = firstPlaylistID.flatMap { rendered[$0]?.image }
        let previousReconciliation = reconciliation
        currentListTintSource.update(id: firstPlaylistID.map { "playlist-cover:" + $0.uuidString }) { [weak self] completion in
            guard let self, let firstPlaylistID else { completion(nil); return {} }
            completion(self.rendered[firstPlaylistID]?.image)
            return {}
        }
        // Publishing can synchronously replace the tint or visibility. Reconcile
        // the latest demand; never leave the departed directory cover leased.
        let currentCover = directoryTintDemanded ? directoryTintID : nil
        guard currentCover != oldCover else { return }
        if currentCover == nil, let oldCover, reconciliation != previousReconciliation, covers[oldCover] == nil { return }
        reconcile()
    }

    func setDirectoryTintDemanded(_ demanded: Bool) {
        guard directoryTintDemanded != demanded else { return }
        directoryTintDemanded = demanded
        if directoryTintID != nil { reconcile() }
    }

    private var directoryTintID: UUID? {
        if case .directory(let id) = tintTarget { return id }
        return nil
    }

    private var isNoTint: Bool { if case .none = tintTarget { return true }; return false }

    private func reconcile() {
        let expected = UUID()
        reconciliation = expected
        var desired = demands.values.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        if directoryTintDemanded, let id = directoryTintID { desired.insert(id) }
        // Visible cards usually need a handful of covers, not the whole directory.
        if desired.count <= entries.count / 2 {
            for id in desired where entries[id] == nil { desired.remove(id) }
        } else {
            desired.formIntersection(entries.keys)
        }
        let candidates = desired.compactMap { id -> (key: String, reference: WallpaperReference)? in
            guard customCovers[id] == nil, let reference = entries[id]?.coverReference else { return nil }
            return (desired.count > 1 ? id.uuidString : "", reference)
        }.sorted { $0.key < $1.key }
        var positions = [WallpaperReference: Int](minimumCapacity: candidates.count)
        var references = [WallpaperReference]()
        references.reserveCapacity(candidates.count)
        for (_, reference) in candidates where positions[reference] == nil {
            positions[reference] = references.count
            references.append(reference)
        }
        let resolved = references.isEmpty ? [] : resolve(references)
        // A failed batch has no optional visual result. Never pair a partial
        // result with another source's input reference.
        let completeBatch = resolved.count == references.count
        let sharedIdentities = completeBatch && references.count < candidates.count ? resolved.map(Identity.init) : []
        var changed = false
        for id in Array(covers.keys) where !desired.contains(id) {
            guard reconciliation == expected else { return }
            let previous = covers.removeValue(forKey: id)
            changed = rendered.removeValue(forKey: id) != nil || changed
            previous?.cancel()
        }
        for id in desired {
            guard reconciliation == expected else { return }
            let assetID = customCovers[id]
            let position = assetID == nil && completeBatch ? entries[id]?.coverReference.flatMap { positions[$0] } : nil
            let content = position.map { resolved[$0] }
            let identity = position.map { sharedIdentities.isEmpty ? Identity(resolved[$0]) : sharedIdentities[$0] }
            if let old = covers[id], old.identity == identity, old.customAssetID == assetID { continue }
            let previous = covers.removeValue(forKey: id)
            changed = rendered.removeValue(forKey: id) != nil || changed
            previous?.cancel()
            guard reconciliation == expected else { return }
            let cover = Cover(identity, customAssetID: assetID)
            covers[id] = cover
            rendered[id] = WallpaperPlaylistArtwork(image: nil, isCustom: assetID != nil)
            changed = true
            let complete: (NSImage?) -> Void = { [weak self, weak cover] image in
                guard let self, let cover, self.covers[id] === cover,
                      cover.sourceImage !== image || (image == nil && self.rendered[id]?.image != nil) else { return }
                cover.sourceImage = image
                self.rendered[id] = WallpaperPlaylistArtwork(image: image.flatMap(Self.square), isCustom: assetID != nil)
                self.publish()
            }
            let cancel: Cancellation
            if let assetID { cancel = loadCustomCover?(assetID, complete) ?? {} }
            else if let content, content.publishedAvailability == .available { cancel = loader(content, complete) }
            else { continue }
            if covers[id] === cover { cover.cancellation = cancel } else { cancel() }

        }
        if reconciliation == expected, changed { publish() }
    }

    private func publish() {
        if case .directory(let id) = tintTarget {
            let next = rendered[id]?.image
            if next !== lastDirectoryTintImage {
                lastDirectoryTintImage = next
                currentListTintSource.invalidate()
            }
        }
        onCoversChanged?(rendered)
    }

    /// Normalize the one selected image without baking in an appearance color.
    private static func square(_ image: NSImage) -> NSImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let size = NSSize(width: 256, height: 256)
        let result = NSImage(size: size)
        result.lockFocus()
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: size).fill(using: .copy)
        let scale = max(size.width / image.size.width, size.height / image.size.height)
        let crop = NSSize(width: size.width / scale, height: size.height / scale)
        let source = NSRect(x: (image.size.width - crop.width) / 2, y: (image.size.height - crop.height) / 2,
                            width: crop.width, height: crop.height)
        image.draw(in: NSRect(origin: .zero, size: size), from: source, operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: nil)
        result.unlockFocus()
        return result
    }
}
