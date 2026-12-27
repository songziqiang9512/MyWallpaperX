import AppKit
import UniformTypeIdentifiers

nonisolated private struct PreparedImport: Sendable {
    let imageURLs: [URL]
    let videoURLs: [URL]
    let rejectedURLs: [URL]
    let fileRanks: [String: Int]
    let directoryRanks: [String: Int]
}

/// Organizes only the actual successful receipts of the existing importers.
/// A page change cannot redirect a command to a different list or favorite set.
@MainActor final class WallpaperLibraryImportCoordinator {
    private let workspace: WallpaperLibraryWorkspace
    private let manager: WallpaperManager
    private let images: SILService
    private let hostWindow: () -> NSWindow?
    private var relocationGeneration: UInt64 = 0

    init(workspace: WallpaperLibraryWorkspace, manager: WallpaperManager, images: SILService,
         hostWindow: @escaping () -> NSWindow?) {
        self.workspace = workspace; self.manager = manager; self.images = images; self.hostWindow = hostWindow
    }

    nonisolated private enum ImportSources {
        case videos, images, mixed

        init?(_ page: WallpaperLibraryPage) {
            switch page {
            case .videos, .recent: self = .videos
            case .images: self = .images
            case .favorites, .playlist: self = .mixed
            case .downloads, .workshop, .pixabay, .wallhaven, .pixiv, .playlists: return nil
            }
        }
    }

    static func permitsImport(to page: WallpaperLibraryPage) -> Bool { ImportSources(page) != nil }

    func chooseFiles(to page: WallpaperLibraryPage) {
        guard let sources = ImportSources(page), workspace.presentation.canEditCollections else { return }
        let epoch = workspace.relationships.resetEpoch
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        switch sources {
        case .videos:
            panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
            panel.message = String(localized: "Choose a video or a folder; videos inside the folder will be imported.")
            panel.title = String(localized: "Import Videos")
        case .images:
            panel.allowedContentTypes = SILService.allowedUTTypes
            panel.message = String(localized: "Choose an image or a folder; images inside the folder will be imported.")
            panel.title = String(localized: "Import Images")
        case .mixed:
            panel.allowedContentTypes = [.movie, .video, .image]
            panel.message = String(localized: "Only images are imported from folders; select videos as individual files.")
            panel.title = String(localized: "Import Wallpapers")
        }
        let accept: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, self.workspace.relationships.resetEpoch == epoch else { return }
            self.importFiles(panel.urls, to: page, sources: sources)
        }
        if let window = hostWindow() { panel.beginSheetModal(for: window, completionHandler: accept) }
        else { accept(panel.runModal()) }
    }

    func importFiles(_ urls: [URL], to page: WallpaperLibraryPage) {
        guard let sources = ImportSources(page) else { return }
        importFiles(urls, to: page, sources: sources)
    }

    // The chooser and direct URLs carry the same admitted source route. The
    // page separately keeps its original organization destination.
    private func importFiles(_ urls: [URL], to page: WallpaperLibraryPage, sources: ImportSources) {
        guard workspace.presentation.canEditCollections, let collections = workspace.collections, !urls.isEmpty else { return }
        let epoch = collections.snapshot.resetEpoch
        let admitted = collections.snapshot
        Task { @MainActor [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) {
                Self.prepare(urls, sources: sources)
            }.value
            guard let self else { return }
            self.beginImport(prepared, page: page, collections: collections, epoch: epoch, admitted: admitted)
        }
    }

    private func beginImport(_ prepared: PreparedImport, page: WallpaperLibraryPage,
                             collections: UserCollectionsController, epoch: UUID,
                             admitted: UserCollectionsSnapshot) {
        guard let current = workspace.collections, current === collections,
              collections.snapshot.resetEpoch == epoch, !collections.isResetting,
              workspace.presentation.canEditCollections else { return }
        let rejected = prepared.rejectedURLs.map {
            WallpaperSourceImportResult.Item(sourceURL: $0, disposition: .failed, organizationItem: nil,
                failureMessage: String(localized: "This page doesn’t accept this file type"))
        }
        let batch = Batch(fileRanks: prepared.fileRanks, directoryRanks: prepared.directoryRanks,
                          remaining: (prepared.imageURLs.isEmpty ? 0 : 1) + (prepared.videoURLs.isEmpty ? 0 : 1),
                          admittedRelationships: admitted)
        batch.results = [WallpaperSourceImportResult(items: rejected)]
        guard batch.remaining > 0 else {
            finish(batch, page: page, collections: collections, epoch: epoch)
            return
        }
        let accept: (WallpaperSourceImportResult) -> Void = { [self] result in
            guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            batch.results.append(result)
            batch.remaining -= 1
            guard batch.remaining == 0 else { return }
            self.finish(batch, page: page, collections: collections, epoch: epoch)
        }
        if !prepared.videoURLs.isEmpty {
            manager.processImportedVideos(.library(prepared.videoURLs, completion: accept))
        }
        if !prepared.imageURLs.isEmpty {
            images.importImages(from: prepared.imageURLs, presentingIn: hostWindow(), presentsSummary: false, completion: accept)
        }
    }

    nonisolated private static func prepare(_ urls: [URL], sources: ImportSources) -> PreparedImport {
        let acceptsImages = sources != .videos, acceptsVideo = sources != .images
        var imageURLs: [URL] = [], videoURLs: [URL] = [], rejectedURLs: [URL] = []
        var fileRanks: [String: Int] = [:], directoryRanks: [String: Int] = [:]
        imageURLs.reserveCapacity(urls.count); videoURLs.reserveCapacity(urls.count)
        for (index, url) in urls.enumerated() {
            guard url.isFileURL else { continue }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let normalized = url.resolvingSymlinksInPath().standardizedFileURL.path
            if isDirectory {
                directoryRanks[normalized] = min(directoryRanks[normalized] ?? Int.max, index)
                if acceptsImages { imageURLs.append(url) } else { videoURLs.append(url) }
                continue
            }
            fileRanks[normalized] = min(fileRanks[normalized] ?? Int.max, index)
            let type = UTType(filenameExtension: url.pathExtension)
            if acceptsImages, type?.conforms(to: .image) == true {
                imageURLs.append(url)
            } else if acceptsVideo, type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
                videoURLs.append(url)
            } else {
                rejectedURLs.append(url)
            }
        }
        return PreparedImport(imageURLs: imageURLs, videoURLs: videoURLs, rejectedURLs: rejectedURLs,
            fileRanks: fileRanks, directoryRanks: directoryRanks)
    }

    static func canRelocate(_ content: WallpaperContentItem, relationships: UserCollectionsSnapshot) -> Bool {
        guard content.publishedAvailability == .unavailable, content.reference == content.providerReference else { return false }
        switch (content.reference.provider, content.kind) {
        case (.videoLibrary, .video), (.videoLibrary, .unknown),
             (.staticImageLibrary, .image), (.staticImageLibrary, .unknown): break
        default: return false
        }
        return (try? WallpaperLibraryQuery.hasRetainedRelationship(content.reference, in: relationships)) == true
    }

    /// Only an explicit single-file choice can repair a retained local
    /// relationship. Neither a filename match nor a new import claims it.
    func chooseReplacement(for reference: WallpaperReference) {
        guard workspace.presentation.canEditCollections, workspace.collections != nil,
              let content = try? workspace.content(for: reference), content.reference == reference,
              Self.canRelocate(content, relationships: workspace.relationships) else { return }
        relocationGeneration &+= 1
        let generation = relocationGeneration, epoch = workspace.relationships.resetEpoch, page = workspace.presentation.page
        let admittedRelationships = workspace.relationships
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = reference.provider == .staticImageLibrary ? SILService.allowedUTTypes
            : [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.title = String(localized: "Relocate Wallpaper File")
        panel.prompt = String(localized: "Associate This File")
        panel.message = String(localized: "Choose a new location for this wallpaper. Its playlists, Favorites, and recent use are kept. No files are moved or deleted.")
        let accept: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.importReplacement(url, for: reference, epoch: epoch, generation: generation, page: page,
                                   admittedRelationships: admittedRelationships)
        }
        if let window = hostWindow() { panel.beginSheetModal(for: window, completionHandler: accept) }
        else { accept(panel.runModal()) }
    }

    private func importReplacement(_ url: URL, for reference: WallpaperReference, epoch: UUID, generation: UInt64,
                                   page: WallpaperLibraryPage, admittedRelationships: UserCollectionsSnapshot) {
        guard workspace.presentation.canEditCollections, workspace.relationships.resetEpoch == epoch,
              relocationGeneration == generation, workspace.presentation.page == page, url.isFileURL,
              let latest = try? workspace.content(for: reference), latest.reference == reference,
              Self.canRelocate(latest, relationships: workspace.relationships) else { return }
        let type = UTType(filenameExtension: url.pathExtension)
        guard reference.provider == .staticImageLibrary ? SILService.isSupportedImage(url)
            : type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true else { return }
        let accept: (WallpaperSourceImportResult) -> Void = { [self] result in
            Task { @MainActor [self] in
                guard let collections = self.workspace.collections,
                      self.relocationGeneration == generation, collections.snapshot.resetEpoch == epoch,
                      !collections.isResetting, self.workspace.presentation.canEditCollections,
                      self.workspace.presentation.page == page else { return }
                do {
                    let selectedPath = Data(url.resolvingSymlinksInPath().standardizedFileURL.path.utf8)
                    guard result.items.count == 1, let receipt = result.items.first,
                          receipt.disposition != .failed,
                          Data(receipt.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path.utf8) == selectedPath,
                          let replacement = receipt.organizationItem, replacement.reference.provider == reference.provider,
                          replacement.isPublishedLocally, replacement.isAvailable else {
                        throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: result.items.first(where: \.isFailure)?.failureMessage ?? String(localized: "The selected file couldn’t be added to the library; the original link is unchanged.")])
                    }
                    let recovered = replacement.reference != reference ? await self.originalIsAvailable(reference) : false
                    guard self.relocationGeneration == generation, collections.snapshot.resetEpoch == epoch,
                          !collections.isResetting, self.workspace.presentation.canEditCollections,
                          self.workspace.presentation.page == page else { return }
                    guard let current = try? self.workspace.content(for: reference), current.reference == reference,
                          current.providerReference == reference,
                          !recovered, replacement.reference == reference || current.publishedAvailability != .available else {
                        throw UserCollectionsError.organizationConflict
                    }
                    // Video's normal writer is debounced; this explicit repair
                    // waits for its existing serial index owner before linking.
                    if reference.provider == .videoLibrary { try self.manager.videoLibrary.persistCurrentIndex() }
                    let revisions = try WallpaperLibraryQuery.libraryExclusionRevisions(for: [reference, replacement.reference],
                        relationships: admittedRelationships)
                    // Link and clear share one SQL transaction. A later hide on
                    // either identity wins over this already-admitted repair.
                    _ = try await collections.perform([
                        .relocateLocalReference(reference, replacement, Date()),
                        .clearLibraryExclusion(replacement.reference, expectedRevision: revisions.values.max())
                    ], expectedEpoch: epoch)
                    guard self.relocationGeneration == generation, collections.snapshot.resetEpoch == epoch else { return }
                    self.workspace.catalog.refreshAvailability()
                } catch {
                    guard self.relocationGeneration == generation, collections.snapshot.resetEpoch == epoch,
                          !collections.isResetting, self.workspace.presentation.page == page else { return }
                    let alert = makeAppAlert(title: String(localized: "File Not Linked"), message: error.localizedDescription
                        + String(localized: "\nImported content and the existing list are both kept."))
                    presentAppAlert(alert, in: self.hostWindow())
                }
            }
        }
        if reference.provider == .staticImageLibrary {
            images.importImages(from: [url], presentingIn: hostWindow(), presentsSummary: false, completion: accept)
        } else {
            manager.processImportedVideos(.library([url], completion: accept))
        }
    }

    private func originalIsAvailable(_ reference: WallpaperReference) async -> Bool {
        switch reference.provider {
        case .videoLibrary:
            guard let value = manager.wallpapers.first(where: { $0.id.utf8.elementsEqual(reference.sourceID.utf8) }) else { return false }
            return await VideoLibraryLocalFiles.isAvailable(at: value.path)
        case .staticImageLibrary:
            guard let value = images.wallpapers.first(where: { $0.id.utf8.elementsEqual(reference.sourceID.utf8) }) else { return false }
            return await images.libraryContentItems(from: [value]).first?.publishedAvailability.isAvailable == true
        default: return false
        }
    }

    private final class Batch {
        let fileRanks: [String: Int]
        let directoryRanks: [String: Int]
        let admittedRelationships: UserCollectionsSnapshot
        var remaining: Int
        var results: [WallpaperSourceImportResult] = []
        init(fileRanks: [String: Int], directoryRanks: [String: Int], remaining: Int,
             admittedRelationships: UserCollectionsSnapshot) {
            self.fileRanks = fileRanks; self.directoryRanks = directoryRanks
            self.remaining = remaining; self.admittedRelationships = admittedRelationships
        }
    }

    nonisolated static func rank(for path: String?, fileRanks: [String: Int],
                                 directoryRanks: [String: Int], firstDirectoryRank: Int) -> Int {
        guard let path else { return Int.max }
        let normalized = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        var rank = fileRanks[normalized] ?? Int.max
        // No ancestor can precede the earliest selected folder.
        guard rank > firstDirectoryRank else { return rank }
        var prefix = normalized
        while let slash = prefix.lastIndex(of: "/") {
            prefix = String(prefix[..<slash])
            if let directoryRank = directoryRanks[prefix] {
                rank = min(rank, directoryRank)
                if rank == firstDirectoryRank { return rank }
            }
        }
        // The ancestor walk drops the leading empty component; a selected
        // filesystem root is still an ancestor of every absolute path.
        if normalized.hasPrefix("/"), let rootRank = directoryRanks["/"] {
            rank = min(rank, rootRank)
        }
        return rank
    }

    private func finish(_ batch: Batch, page: WallpaperLibraryPage, collections: UserCollectionsController, epoch: UUID) {
        let results = batch.results
        let fileRanks = batch.fileRanks
        let directoryRanks = batch.directoryRanks
        Task { @MainActor [self] in
            let (ordered, summary) = await Task.detached(priority: .userInitiated) {
                let (imported, summary) = WallpaperSourceImportResult.summarized(results, failureLimit: 8)
                guard imported.count > 1 else { return (imported, summary) }
                let firstDirectoryRank = directoryRanks.values.min() ?? Int.max
                let ranks = imported.map {
                    Self.rank(for: $0.locator.path, fileRanks: fileRanks,
                              directoryRanks: directoryRanks, firstDirectoryRank: firstDirectoryRank)
                }
                guard ranks.indices.dropFirst().contains(where: { ranks[$0 - 1] > ranks[$0] }) else { return (imported, summary) }
                let ordered = ranks.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { imported[$0] }
                return (ordered, summary)
            }.value
            guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            do {
                if !ordered.isEmpty {
                let revisions = try WallpaperLibraryQuery.libraryExclusionRevisions(for: Set(ordered.map(\.reference)),
                    relationships: batch.admittedRelationships)
                var commands = ordered.map { UserCollectionsCommand.clearLibraryExclusion($0.reference, expectedRevision: revisions[$0.reference]) }
                var undoName: String?
                switch page {
                case .playlist(let id):
                    guard collections.snapshot.playlists.contains(where: { $0.id == id }) else {
                        throw UserCollectionsError.missingPlaylist
                    }
                    commands.append(.addMembers(id, ordered, Date())); undoName = String(localized: "Import and Add to Playlist")
                case .favorites:
                    commands += ordered.map { .setFavorite($0, true, Date()) }; undoName = String(localized: "Import and Add to Favorites")
                default: break
                }
                try await collections.perform(commands, undoName: undoName, expectedEpoch: epoch)
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self.workspace.didEditMembers(of: page)
                }
                guard collections.snapshot.resetEpoch == epoch else { return }
                let (added, existing, failed, examples) = summary
                var lines = [String(localized: "Added to library: \(added)"), String(localized: "Already in Library: \(existing)"), String(localized: "Not completed: \(failed)")]
                lines += examples.map { $0.sourceURL.lastPathComponent + "：" + ($0.failureMessage ?? String(localized: "Incomplete")) }
                if failed > examples.count { lines.append(String(localized: "\(failed - examples.count) more not shown")) }
                let alert = makeAppAlert(title: String(localized: "Import Results"), message: lines.joined(separator: "\n"))
                presentAppAlert(alert, in: self.hostWindow())
            } catch {
                guard collections.snapshot.resetEpoch == epoch else { return }
                let alert = makeAppAlert(title: String(localized: "Import Organizing Incomplete"), message: error.localizedDescription + String(localized: "\nOriginal wallpapers that were imported successfully remain in your library."))
                presentAppAlert(alert, in: self.hostWindow())
            }
        }
    }
}
