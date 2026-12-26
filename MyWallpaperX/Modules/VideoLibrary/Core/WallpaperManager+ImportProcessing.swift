//
//  WallpaperManager+ImportProcessing.swift
//  MyWallpaperX
//

import Foundation
import UniformTypeIdentifiers

extension WallpaperManager {
    enum VideoImport {
        case library([URL], completion: ((WallpaperSourceImportResult) -> Void)? = nil)
        case playback(ImportedVideoPlaybackRequest, source: WallpaperProvider)
    }

    private enum ImportSourceValidationResult {
        case valid(URL)
        case missing(String)
        case unreadable(String)
    }

    private struct PreparedImportEntry {
        let sourceURL: URL
        let title: String
        let normalizedPath: String
        let cachedThumbnailPath: String?
        let cachedStaticFramePath: String?
    }

    private struct ImportPreparationResult {
        let requestedCount: Int
        let orderedPaths: [String]
        let preparedImports: [PreparedImportEntry]
        let existingPathsToLink: [String]
        let failures: [String: String]
    }

    func submitImportedVideo(_ reference: WallpaperReference, from source: WallpaperProvider,
                             localURL: URL, pending: WallpaperPlaybackSequence.Pending,
                             lifetime: PlaybackResourceLifetime?) -> Bool {
        guard let admission = admitImportedVideoPlayback(reference: reference, libraryPending: pending) else { return false }
        processImportedVideos(.playback(.init(localURL: localURL, admission: admission, resourceLifetime: lifetime), source: source))
        return true
    }

    func processImportedVideos(_ command: VideoImport) {
        let urls: [URL]
        let recordsResults: Bool
        switch command {
        case .library(let sources, let completion):
            guard !sources.isEmpty else { return }
            urls = sources
            recordsResults = completion != nil
        case .playback(let request, _):
            urls = [request.localURL]
            recordsResults = false
        }

        let indexEpoch = videoLibrary.wallpaperIndexSaveEpoch
        let existingRows = wallpapers
        importPreparationQueue.async { [weak self] in
            guard let self else { return }
            let prepared = self.prepareImportEntries(urls, existingRows: existingRows, recordsResults: recordsResults)
            DispatchQueue.main.async { [weak self] in
                self?.applyPreparedImportResult(prepared, command: command, indexEpoch: indexEpoch)
            }
        }
    }

    private func scheduleImportedAssetsProcessing(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let indexEpoch = videoLibrary.wallpaperIndexSaveEpoch
        let normalizedURLs = urls.map { URL(fileURLWithPath: normalizedPath($0.path)) }

        importAssetPipelineQueue.async { [weak self, videoLibrary] in
            guard let self else { return }

            // Full reset advances the index epoch before clearing. Capture the
            // cache generation first; old work cannot borrow the reset's new
            // generation or publish into it. A cache-only clear keeps the import.
            // 阶段1：优先全量生成缩略图，保证列表可视体验。
            for url in normalizedURLs {
                let generation = self.currentCacheGeneration()
                guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
                autoreleasepool {
                    let semaphore = DispatchSemaphore(value: 0)
                    self.generateThumbnail(for: url, expectedGeneration: generation) { _ in semaphore.signal() }
                    semaphore.wait()
                }
            }

            // 阶段2：缩略图全部完成后，再串行提取静帧（静默后台）。
            for url in normalizedURLs {
                let generation = self.currentCacheGeneration()
                guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
                autoreleasepool {
                    guard let frame = self.generateStaticFrame(for: url, generation: generation) else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.videoLibrary.wallpaperIndexSaveEpoch == indexEpoch,
                              self.currentCacheGeneration() == generation else { return }
                        self.deliverStaticFrame(frame, for: url)
                    }
                }
            }

            guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
            Task { @MainActor in
                await self.videoLibrary.updateImportedMetadata(for: normalizedURLs, epoch: indexEpoch,
                                                               notify: self.notifyThumbnailReady)
            }
        }
    }

    private func prepareImportEntries(
        _ sources: [URL],
        existingRows: [VideoWallpaper],
        recordsResults: Bool
    ) -> ImportPreparationResult {
        // Folder expansion belongs to this existing background worker. The
        // source importer filters video files; the image importer owns images.
        var urls: [URL] = []
        var folderFailures: [String: String] = [:]
        for source in sources {
            guard (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                urls.append(source); continue
            }
            guard let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) else {
                folderFailures[source.path] = String(localized: "Couldn’t read the folder"); urls.append(source); continue
            }
            let first = urls.count
            for candidate in enumerator {
                guard let file = candidate as? URL,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let type = UTType(filenameExtension: file.pathExtension),
                      type.conforms(to: .movie) || type.conforms(to: .video) else { continue }
                urls.append(file)
            }
            if urls.count == first {
                folderFailures[source.path] = String(localized: "No supported videos found in the folder"); urls.append(source)
            }
        }
        let chunkSize = 96
        var failures: [String: String] = [:]
        var existing = VideoLibraryPathLookup(existingRows)
        var seen = Set<String>()
        var preparedImports: [PreparedImportEntry] = []
        preparedImports.reserveCapacity(urls.count)
        var existingPathsToLink: [String] = []
        existingPathsToLink.reserveCapacity(urls.count)
        var orderedPaths: [String] = []
        if recordsResults { orderedPaths.reserveCapacity(urls.count) }

        for start in stride(from: 0, to: urls.count, by: chunkSize) {
            let end = min(start + chunkSize, urls.count)
            autoreleasepool {
                for url in urls[start..<end] {
                    if let failure = folderFailures[url.path] {
                        if recordsResults {
                            let path = normalizedPath(url.path)
                            failures[path] = failure
                            orderedPaths.append(path)
                        }
                        continue
                    }
                    let fileName = url.lastPathComponent
                    switch validateImportSourceURL(url) {
                    case .valid(let resolvedURL):
                        let normalizedURLPath = resolvedURL.path
                        if recordsResults { orderedPaths.append(normalizedURLPath) }
                        if !seen.insert(normalizedURLPath).inserted ||
                            existing.firstIndex(for: normalizedURLPath, normalize: normalizedPath) != nil {
                            existingPathsToLink.append(normalizedURLPath)
                            continue
                        }
                        let key = cacheKey(forNormalizedPath: normalizedURLPath)
                        let revision = VideoStillFrame.sourceRevision(at: normalizedURLPath)
                        let cachedThumbnailPath = revision.flatMap { existingThumbnailPath(forKey: key, sourceRevision: $0) }
                        let cachedStaticFramePath = revision.flatMap { existingStaticFramePath(forKey: key, sourceRevision: $0) }
                        preparedImports.append(
                            PreparedImportEntry(
                                sourceURL: resolvedURL,
                                title: fileName,
                                normalizedPath: normalizedURLPath,
                                cachedThumbnailPath: cachedThumbnailPath,
                                cachedStaticFramePath: cachedStaticFramePath
                            )
                        )
                    case .missing(let path):
                        if recordsResults {
                            failures[path] = String(localized: "File not found")
                            orderedPaths.append(path)
                        }
                    case .unreadable(let path):
                        if recordsResults {
                            failures[path] = String(localized: "Couldn’t read the file")
                            orderedPaths.append(path)
                        }
                    }
                }
            }
        }

        return ImportPreparationResult(
            requestedCount: urls.count,
            orderedPaths: orderedPaths,
            preparedImports: preparedImports,
            existingPathsToLink: existingPathsToLink,
            failures: failures
        )
    }

    private func applyPreparedImportResult(_ prepared: ImportPreparationResult, command: VideoImport, indexEpoch: UInt64) {
        guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
        var playableExistingPaths = prepared.existingPathsToLink
        var current = VideoLibraryPathLookup(wallpapers)
        var newWallpapers: [VideoWallpaper] = []
        newWallpapers.reserveCapacity(prepared.preparedImports.count)
        var insertedURLs: [URL] = []
        insertedURLs.reserveCapacity(prepared.preparedImports.count)

        for entry in prepared.preparedImports {
            if current.firstIndex(for: entry.normalizedPath, normalize: normalizedPath) != nil {
                playableExistingPaths.append(entry.normalizedPath)
                continue
            }

            let wallpaper = makePreparedWallpaper(entry)
            newWallpapers.append(wallpaper)
            insertedURLs.append(entry.sourceURL)
        }

        videoLibrary.append(newWallpapers)
        guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }

        if case .playback(let request, let source) = command {
            // Stop revokes autoplay, but a completed download still supplies its backing.
            let admission = request.admission
            if prepared.requestedCount == 1, admission.reference.provider == source,
               let backing = newWallpapers.first ?? playableExistingPaths.first.flatMap({ path in
                   wallpapers.first(where: { normalizedPath($0.path) == path })
               }) {
                libraryBackingPublished?(WallpaperContentBackingPublication(backingVideoID: backing.id,
                    publishedReference: admission.reference, proof: .publishedDownload))
                guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
            }
            if acceptsImportedVideoPlayback(admission) {
                if let first = newWallpapers.first {
                    setAsWallpaper(first, admission: admission)
                } else if let path = playableExistingPaths.first,
                          let existing = wallpapers.first(where: { normalizedPath($0.path) == path }) {
                    setAsWallpaper(existing, admission: admission)
                } else {
                    failImportedVideoPlayback(admission, reason: String(localized: "The video couldn’t be imported or is no longer available; the original wallpaper was kept"))
                }
            } else {
                // Silent import remains valid after Stop/a newer choice, but its
                // old admission never gets a fresh ticket or starts playback.
                failImportedVideoPlayback(admission, reason: String(localized: "Video playback request canceled"))
            }
            guard videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
        }

        scheduleImportedAssetsProcessing(insertedURLs)
        // Keep Steam's version lease until the index protects the accepted paths.
        withExtendedLifetime(command) {}
        guard case .library(_, let completion?) = command, videoLibrary.wallpaperIndexSaveEpoch == indexEpoch else { return }
        let added = Set(newWallpapers.map { normalizedPath($0.path) })
        let accepted = Set(playableExistingPaths).union(added)
        let currentWallpapers = wallpapers
        var receipt = VideoLibraryPathLookup(currentWallpapers)
        var reportedNew = Set<String>()
        let results = prepared.orderedPaths.map { path -> WallpaperSourceImportResult.Item in
            let url = URL(fileURLWithPath: path)
            guard accepted.contains(path),
                  let matchedIndex = receipt.firstIndex(for: path, normalize: normalizedPath) else {
                return .init(sourceURL: url, disposition: .failed, organizationItem: nil,
                             failureMessage: prepared.failures[path] ?? String(localized: "Library contents changed; the import didn’t complete"))
            }
            let item = currentWallpapers[matchedIndex]
            let disposition: WallpaperSourceImportResult.Disposition = added.contains(path) && reportedNew.insert(path).inserted ? .added : .existing
            return .init(sourceURL: url, disposition: disposition,
                organizationItem: .init(reference: .init(provider: .videoLibrary, sourceID: item.id),
                    locator: .init(path: item.path, titleHint: item.title, mediaKind: .video),
                    isPublishedLocally: true, isAvailable: true), failureMessage: nil)
        }
        completion(.init(items: results))
    }

    private func validateImportSourceURL(_ url: URL) -> ImportSourceValidationResult {
        let normalizedURL = URL(fileURLWithPath: normalizedPath(url.path))
        let normalizedPath = normalizedURL.path
        guard pathExists(normalizedPath) else {
            return .missing(normalizedPath)
        }
        guard isReadablePath(normalizedPath) else {
            return .unreadable(normalizedPath)
        }
        return .valid(normalizedURL)
    }

    private func makePreparedWallpaper(_ entry: PreparedImportEntry) -> VideoWallpaper {
        let wallpaper = VideoWallpaper(
            title: entry.title,
            path: entry.sourceURL.path,
            thumbnailPath: entry.cachedThumbnailPath,
            staticFramePath: entry.cachedStaticFramePath,
            firstIndexedAt: Date()
        )
        return wallpaper
    }
}
