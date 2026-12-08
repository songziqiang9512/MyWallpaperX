import Foundation
import AppKit

extension SteamWorkshopService {

    func dismissDownloadInspector() {
        if selectedDownloadInspectorItem != nil { cancelSelectedItemDetailRefresh() }
        selectedDownloadInspectorItem = nil
        selectedDownloadDetailItem = nil
        selectedDownloadDetailError = nil
        isRefreshingSelectedDownloadDetailItem = false
    }


    func presentDownloadInspector(_ item: SteamWorkshopBrowserItem) {
        if selectedDownloadInspectorItem?.id != item.id || selectedBrowserItem != nil {
            cancelSelectedItemDetailRefresh()
            selectedBrowserItem = nil
        }
        let metadataSnapshot = (try? loadManagedDownloadSnapshots(
            requireComplete: false, matchingItemID: item.id, includeLegacy: true
        ))?[item.id]
        var resolvedItem = metadataSnapshot?.item ?? item
        var fetchedAt = metadataSnapshot?.fetchedAt
        if let cached = Self.loadDetailCacheSnapshot(id: item.id),
           !SteamWorkshopDetailRefreshSupport.needsRefresh(cached.item),
           SteamWorkshopDetailRefreshSupport.needsRefresh(resolvedItem)
            || cached.fetchedAt > (fetchedAt ?? .distantPast) {
            resolvedItem = cached.item
            fetchedAt = cached.fetchedAt
            // Legacy records do not use the timestamp for periodic refresh.
            if metadataSnapshot?.commit != nil || metadataSnapshot?.item != resolvedItem {
                persistRefreshedDownloadMetadata(resolvedItem, fetchedAt: cached.fetchedAt)
            }
        }
        selectedDownloadInspectorItem = resolvedItem
        selectedDownloadDetailItem = resolvedItem
        selectedDownloadDetailError = nil
        currentWorkshopItemID = resolvedItem.id
        currentPageTitle = resolvedItem.title
        statusMessage = String(localized: "Loaded \(resolvedItem.title)")
        refreshSelectedDownloadInspectorDetailIfNeeded(
            forceRefresh: false,
            metadataIsStale: metadataSnapshot?.commit != nil
                && SteamWorkshopDetailRefreshSupport.isDownloadedMetadataStale(fetchedAt: fetchedAt)
        )
    }


    func deleteSourceFiles(sources: [(id: String, path: String, revision: String?)],
                           completion: @escaping (WallpaperSourceDeletionResult) -> Void) {
        guard hasCompletedInstalledLibraryLoad else {
            completion(.init(items: sources.map { .init(reference: .init(provider: .steamWorkshop, sourceID: $0.id),
                sourceURL: URL(fileURLWithPath: $0.path), succeeded: false, sourceFileDeleted: false,
                failureMessage: String(localized: "Local wallpapers are still loading. Try deleting again later.")) }))
            return
        }
        var seen = Set<WallpaperReference>()
        let targets = sources.filter {
            seen.insert(.init(provider: .steamWorkshop, sourceID: $0.id)).inserted && !removingDownloadIDs.contains($0.id)
        }
        guard !targets.isEmpty else { completion(.init(items: [])); return }
        let ids = targets.map(\.id)
        removingDownloadIDs.formUnion(ids)
        installedLibraryScanGeneration += 1
        invalidateInstalledLibrarySnapshot()
        Task { [weak self] in
            guard let self else { return }
            defer { self.removingDownloadIDs.subtract(ids) }
            var results: [WallpaperSourceDeletionResult.Item] = []
            let changed = String(localized: "The download version changed. Refresh and try deleting again.")
            for (id, path, revision) in targets {
                let record = self.latestDownloadRecord(for: id)
                let failure: String?
                if let record, record.publishedRevision == revision {
                    let currentURL = record.contentType == .video
                        ? (record.videoURL ?? record.exportedVideoURL ?? record.sourceVideoURL ?? record.folderURL) : record.folderURL
                    failure = path.utf8.elementsEqual(currentURL.path.utf8)
                        ? await self.deleteDownloadIfPossible(record) : changed
                } else {
                    failure = changed
                }
                if let failure { self.statusMessage = failure }
                let succeeded = failure == nil
                results.append(.init(reference: .init(provider: .steamWorkshop, sourceID: id), sourceURL: URL(fileURLWithPath: path),
                    succeeded: succeeded, sourceFileDeleted: succeeded && record?.status == .ready,
                    failureMessage: failure))
            }
            self.reloadInstalledItems()
            let removed = results.filter(\.succeeded).count
            if removed == ids.count { self.statusMessage = String(localized: "Deleted \(removed) wallpapers and their local files") }
            completion(.init(items: results))
        }
    }

    private func deleteDownloadIfPossible(_ record: SteamWorkshopDownloadRecord) async -> String? {
        let itemID = record.id
        let library = steamDownloadLibraryRootURL
        let standaloneVideo = record.contentType == .video && record.projectFileURL == nil
            ? (record.exportedVideoURL ?? record.sourceVideoURL) : nil
        var readySnapshot: SteamWorkshopDownloadMetadataSnapshot?
        var identity: String?
        switch record.status {
        case .queued, .downloading:
            NSSound.beep()
            return String(localized: "This wallpaper is still downloading. Cancel the download before deleting it.")
        case .ready:
            do {
                readySnapshot = try loadManagedDownloadSnapshots(
                    requireComplete: true,
                    matchingItemID: itemID,
                    includeLegacy: true,
                    libraryRoot: library
                )[itemID]
                if readySnapshot == nil, let standaloneVideo {
                    readySnapshot = try loadLegacyVideoDownloadSnapshot(for: standaloneVideo, libraryRoot: library)
                }
            } catch {
                return String(localized: "Remove failed: the download record can't be read safely; the content is unchanged.")
                    + " " + error.localizedDescription
            }
            identity = readySnapshot?.commit.flatMap(SteamWorkshopLibraryTransaction.storageIdentity(for:))
            guard record.publishedRevision == identity else {
                return String(localized: "The download version changed. Refresh and try deleting again.")
            }
            if let snapshot = readySnapshot {
                if snapshot.commit != nil {
                    // A type-changing publication can move the item before the displayed row catches up.
                    guard snapshot.legacyFolderURL?.standardizedFileURL == record.folderURL.standardizedFileURL else {
                        return String(localized: "The download version changed. Refresh and try deleting again.")
                    }
                } else if !legacyDownloadSnapshot(snapshot, matches: record, standaloneVideo: standaloneVideo) {
                    return String(localized: "Remove failed: the legacy download identity doesn't match; the content is unchanged.")
                }
            }
        case .failed:
            if let account = steamAuth.steamId,
               let job = downloadJobStore.failedJob(forWorkshopItemId: itemID, accountSteamId: account) {
                discardFailedDownload(jobID: job.id)
                guard downloadJobStore.job(id: job.id)?.state == .cancelled else {
                    return String(localized: "Delete failed: the download cancellation state couldn’t be saved.")
                }
            }
        }

        // Fence new downloads before stopping consumers or touching disk.
        if let activeJob = downloadJobStore.activeJob(forWorkshopItemId: itemID) {
            guard downloadJobStore.cancel(id: activeJob.id) != nil else {
                return String(localized: "Delete failed: the download cancellation state couldn’t be saved.")
            }
            steamJobItemPayloads.removeValue(forKey: itemID)
            cancelDownloadImmediately(itemID: itemID, showFeedback: false)
        }
        if record.contentType == .scene, SceneDaemonClient.shared.hasIntent(for: record.id) {
            guard let prepareSceneDownloadRemoval else {
                return String(localized: "Delete failed: Scene playback controls aren’t ready yet. Try again shortly.")
            }
            let released = await withCheckedContinuation { continuation in
                prepareSceneDownloadRemoval(record.id) { continuation.resume(returning: $0) }
            }
            guard released else {
                return String(localized: "Delete failed: wallpaper resources are still switching. Finish the switch and try again.")
            }
        } else if isRecordCurrentlyPlaying(record) {
            WallpaperManager.shared.stopCurrentPlayback()
        }
        if let identity {
            guard steamLibraryVersionLeaseRegistry.beginReclamation(identity) else {
                return String(localized: "Delete failed: wallpaper resources haven’t been released. Stop playback and try again.")
            }
        }
        var tombstonePublished = false
        do {
            // Consumers have stopped and admission is fenced. Settle any old
            // publication before writing the deletion pointer; cleanup stays in GC.
            try SteamWorkshopLibraryTransaction.recoverPublications(
                libraryRoot: library, matchingItemID: itemID)
            guard try loadManagedDownloadSnapshots(requireComplete: true, matchingItemID: itemID,
                includeLegacy: true, libraryRoot: library)[itemID]?.commit == readySnapshot?.commit else {
                throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The download version changed. Refresh and try deleting again."))
            }
            if var snapshot = readySnapshot {
                if var commit = snapshot.commit {
                    commit.removed = true
                    snapshot.commit = commit
                } else { snapshot.legacyRemoved = true }
                try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(snapshot),
                    itemID: itemID, libraryRoot: library)
                tombstonePublished = true
            }
            if record.status == .ready {
                let target = readySnapshot?.commit == nil ? standaloneVideo ?? record.folderURL : record.folderURL
                let expected = readySnapshot?.commit
                _ = try await Task.detached(priority: .utility) {
                    try SteamWorkshopLibraryTransaction.removeContent(at: target, itemID: itemID,
                        libraryRoot: library, expectedCommit: expected)
                }.value
            }
        } catch {
            if tombstonePublished, let original = readySnapshot {
                try? SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(original),
                    itemID: itemID, libraryRoot: library)
            }
            if let identity { steamLibraryVersionLeaseRegistry.reclamationFailed(identity) }
            return String(localized: "Delete failed: \(error.localizedDescription)")
        }

        if selectedDownloadInspectorItem?.id.utf8.elementsEqual(itemID.utf8) == true {
            dismissDownloadInspector()
        } else if selectedBrowserItem?.id.utf8.elementsEqual(itemID.utf8) == true {
            cancelSelectedItemDetailRefresh()
        }
        if isValidWorkshopItemID(itemID) {
            try? FileManager.default.removeItem(at: Self.detailCacheFileURL(id: itemID))
        }
        removeWebRuntimeCaches(for: itemID)
        downloads.removeAll { $0.id.utf8.elementsEqual(itemID.utf8) }
        return nil
    }

    private func legacyDownloadSnapshot(
        _ snapshot: SteamWorkshopDownloadMetadataSnapshot,
        matches record: SteamWorkshopDownloadRecord,
        standaloneVideo: URL?
    ) -> Bool {
        guard snapshot.commit == nil, snapshot.item.id.utf8.elementsEqual(record.id.utf8) else { return false }
        if let standaloneVideo {
            return snapshot.exportedVideoURL?.standardizedFileURL == standaloneVideo.standardizedFileURL
        }
        return snapshot.legacyFolderURL?.standardizedFileURL == record.folderURL.standardizedFileURL
    }
}
