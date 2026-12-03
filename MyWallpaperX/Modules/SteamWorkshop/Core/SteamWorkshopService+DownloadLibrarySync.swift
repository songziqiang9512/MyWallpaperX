import Foundation
import Darwin

/// Single-flight state for the installed-library scan. The generation counter
/// alone only discarded stale results; every overlapping reload still ran a
/// full detached scan (three root enumerations plus per-record stats/decodes).
/// Instances are keyed by `ObjectIdentifier` because the service's stored
/// properties belong to the primary declaration file; the registry is
/// main-actor confined together with every accessor below.
@MainActor private final class SteamWorkshopInstalledLibraryScanFlight {
    static var registry: [ObjectIdentifier: SteamWorkshopInstalledLibraryScanFlight] = [:]
    var task: Task<Void, Never>?
    var rescanRequested = false
}

nonisolated private struct SteamWorkshopInstalledLibrarySnapshot: Codable {
    let libraryRoot: URL
    let records: [SteamWorkshopDownloadRecord]
}

extension SteamWorkshopService {
    private var installedLibrarySnapshotURL: URL {
        cacheDirectoryURL.appendingPathComponent("installed-records-v1.json")
    }

    func restoreInstalledLibrarySnapshot() {
        do {
            let snapshot = try JSONDecoder().decode(SteamWorkshopInstalledLibrarySnapshot.self,
                from: Data(contentsOf: installedLibrarySnapshotURL))
            guard snapshot.libraryRoot == steamDownloadLibraryRootURL else { return }
            downloads = snapshot.records.compactMap { value in
                guard value.status == .ready, value.intentAccountSteamID == nil else { return nil }
                var record = value
                record.isStartupSnapshot = true
                return record
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        } catch {
            NSLog("MWX Steam library display snapshot read failed: %@", error.localizedDescription)
        }
    }

    func invalidateInstalledLibrarySnapshot() {
        do { try FileManager.default.removeItem(at: installedLibrarySnapshotURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        catch { NSLog("MWX Steam library display snapshot invalidation failed: %@", error.localizedDescription) }
    }

    private func saveInstalledLibrarySnapshot(_ records: [SteamWorkshopDownloadRecord], libraryRoot: URL,
                                              generation: Int) async {
        guard removingDownloadIDs.isEmpty else { return }
        let output = installedLibrarySnapshotURL
        let staged = output.deletingLastPathComponent().appendingPathComponent(".installed-records-" + UUID().uuidString)
        let snapshot = SteamWorkshopInstalledLibrarySnapshot(libraryRoot: libraryRoot,
            records: records.filter { $0.status == .ready && $0.intentAccountSteamID == nil })
        let result = await Task.detached(priority: .utility) { () -> Result<Void, Error> in
            do {
                try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: staged, options: .atomic)
                return .success(())
            } catch { return .failure(error) }
        }.value
        defer { try? FileManager.default.removeItem(at: staged) }
        guard installedLibraryScanGeneration == generation, removingDownloadIDs.isEmpty else { return }
        do {
            try result.get()
            guard rename(staged.path, output.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch { NSLog("MWX Steam library display snapshot write failed: %@", error.localizedDescription) }
    }

    /// Rebuilds the installed-library index. The filesystem transaction and
    /// the stateful schedulers stay on the main actor; the expensive pure
    /// part (directory enumeration plus per-record construction — several
    /// file stats and JSON decodes per record) runs detached and publishes
    /// back through `applyInstalledLibraryRecords`. Only one scan is in
    /// flight at any time: reloads arriving mid-scan are coalesced into a
    /// single catch-up scan launched from the newest state once the current
    /// scan finishes, and only the newest generation is ever applied.
    @discardableResult
    func reloadInstalledItems() -> Task<Void, Never> {
        do { try SteamWorkshopLibraryTransaction.recoverPublications(libraryRoot: steamDownloadLibraryRootURL,
            retaining: referencedLibraryStorageIdentities()) }
        catch { statusMessage = String(localized: "Failed to restore the library: \(error.localizedDescription)") }
        installedLibraryScanGeneration += 1
        let managed: [String: SteamWorkshopDownloadMetadataSnapshot]
        do { managed = try loadManagedDownloadSnapshots(requireComplete: false) }
        catch {
            statusMessage = String(localized: "Couldn’t load local wallpapers; keeping the current content: \(error.localizedDescription)")
            return installedLibraryScanFlight.task ?? Task { }
        }
        reconcileDownloadCommits(managed)
        scheduleTerminalDownloadCleanup()
        if let task = installedLibraryScanFlight.task {
            installedLibraryScanFlight.rescanRequested = true
            return task
        }
        return startInstalledLibraryScan(managed: managed)
    }

    /// Per-service single-flight holder (see `SteamWorkshopInstalledLibraryScanFlight`).
    private var installedLibraryScanFlight: SteamWorkshopInstalledLibraryScanFlight {
        let key = ObjectIdentifier(self)
        if let flight = SteamWorkshopInstalledLibraryScanFlight.registry[key] { return flight }
        let flight = SteamWorkshopInstalledLibraryScanFlight()
        SteamWorkshopInstalledLibraryScanFlight.registry[key] = flight
        return flight
    }

    private func startInstalledLibraryScan(managed: [String: SteamWorkshopDownloadMetadataSnapshot]) -> Task<Void, Never> {
        let initialGeneration = installedLibraryScanGeneration
        let initialContext = installedLibraryScanContext()
        let task = Task { [weak self] in
            var managed = managed
            var generation = initialGeneration
            var context = initialContext
            while let self {
                let scanInput = managed
                let scanContext = context
                let allowMissingRoot = !self.downloads.contains { $0.status == .ready && $0.intentAccountSteamID == nil }
                let result = await Task.detached(priority: .utility) {
                    Result { try SteamWorkshopService.scanInstalledLibraryRecords(managed: scanInput, context: scanContext,
                        allowMissingRoot: allowMissingRoot) }
                }.value
                await self.finishInstalledLibraryScan(generation: generation, result: result, libraryRoot: scanContext.libraryRoot)
                guard self.installedLibraryScanFlight.rescanRequested else {
                    self.installedLibraryScanFlight.task = nil
                    return
                }
                self.installedLibraryScanFlight.rescanRequested = false
                do { managed = try self.loadManagedDownloadSnapshots(requireComplete: false) }
                catch {
                    self.statusMessage = String(localized: "Couldn’t load local wallpapers; keeping the current content: \(error.localizedDescription)")
                    self.installedLibraryScanFlight.task = nil
                    return
                }
                generation = self.installedLibraryScanGeneration
                context = self.installedLibraryScanContext()
            }
        }
        installedLibraryScanFlight.task = task
        return task
    }

    /// The original flight task includes every coalesced catch-up. Its handle
    /// completes after the newest requested scan publishes, never after a stale
    /// first result. Only the matching generation may replace the local index.
    private func finishInstalledLibraryScan(generation: Int, result: Result<[SteamWorkshopDownloadRecord], Error>,
                                            libraryRoot: URL) async {
        guard installedLibraryScanGeneration == generation else { return }
        switch result {
        case .success(let records):
            applyInstalledLibraryRecords(records)
            await saveInstalledLibrarySnapshot(records, libraryRoot: libraryRoot, generation: generation)
        case .failure(let error):
            statusMessage = String(localized: "Couldn’t load local wallpapers; keeping the current content: \(error.localizedDescription)")
        }
    }

    private func applyInstalledLibraryRecords(_ records: [SteamWorkshopDownloadRecord]) {
        downloads = records
        hasCompletedInstalledLibraryLoad = true
        scheduleLibraryVersionReclamation()
    }

    nonisolated static func scanInstalledLibraryRecords(
        managed: [String: SteamWorkshopDownloadMetadataSnapshot],
        context: SteamWorkshopInstalledLibraryScanContext,
        allowMissingRoot: Bool = false
    ) throws -> [SteamWorkshopDownloadRecord] {
        let root = open(context.libraryRoot.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        guard root >= 0 else {
            let code = errno
            if code == ENOENT, allowMissingRoot { return [] }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { close(root) }
        let videoFiles = try scanDirectVideoFiles(in: context.videoRoot)
        let webDirectories = try scanDirectChildDirectories(in: context.webRoot).filter {
            !SteamWorkshopLibraryTransaction.isReservedManagedPublicDirectory(
                $0, libraryRoot: context.libraryRoot
            )
        }
        let sceneDirectories = try scanDirectChildDirectories(in: context.sceneRoot).filter {
            !SteamWorkshopLibraryTransaction.isReservedManagedPublicDirectory(
                $0, libraryRoot: context.libraryRoot
            )
        }

        var records: [SteamWorkshopDownloadRecord] = managed.values.compactMap { snapshot in
            guard let commit = snapshot.commit,
                  SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: context.libraryRoot) else { return nil }
            return scanBuildInstalledRecord(from: snapshot, legacyDirectory: snapshot.legacyFolderURL,
                fallbackProject: nil, fallbackIdentifier: snapshot.item.id, managedSnapshots: managed, context: context)
        }
        // Tombstones suppress stale legacy aliases; task history never creates a local wallpaper.
        var seenIDs = Set(managed.keys)
        for videoURL in videoFiles {
            let metadata = scanLoadVideoDownloadMetadataSnapshot(for: videoURL, context: context)
            guard let record = scanBuildInstalledVideoRecord(videoURL: videoURL, metadata: metadata, context: context),
                  seenIDs.contains(record.id) == false else { continue }
            records.append(record)
            seenIDs.insert(record.id)
        }
        for directory in webDirectories + sceneDirectories {
            guard let record = scanBuildInstalledRecord(at: directory, resolvingIDs: [], managedSnapshots: managed, context: context),
                  seenIDs.contains(record.id) == false else { continue }
            records.append(record)
            seenIDs.insert(record.id)
        }
        return records.sorted { $0.updatedAt > $1.updatedAt }
    }

    nonisolated static private func scanDirectChildDirectories(in root: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
                .filter(\.hasDirectoryPath)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    nonisolated static private func scanDirectVideoFiles(in root: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
                .filter { !$0.hasDirectoryPath && isSupportedWorkshopVideoFile($0) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    nonisolated static private func isSupportedWorkshopVideoFile(_ url: URL) -> Bool {
        Set(["mp4", "webm", "mov", "m4v"]).contains(url.pathExtension.localizedLowercase)
    }

    nonisolated static private func scanLoadVideoDownloadMetadataSnapshot(
        for videoURL: URL,
        context: SteamWorkshopInstalledLibraryScanContext
    ) -> SteamWorkshopDownloadMetadataSnapshot? {
        let metadataURL = context.metadataIndexDirectory
            .appendingPathComponent(videoURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("json")
        guard let data = try? Data(contentsOf: metadataURL),
              let snapshot = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data),
              snapshot.commit == nil || snapshot.commit?.version == 3 else {
            return nil
        }
        return snapshot
    }

    nonisolated static private func scanBuildInstalledVideoRecord(
        videoURL: URL,
        metadata: SteamWorkshopDownloadMetadataSnapshot?,
        context: SteamWorkshopInstalledLibraryScanContext
    ) -> SteamWorkshopDownloadRecord? {
        guard FileManager.default.fileExists(atPath: videoURL.path) else { return nil }
        let identifier = metadata?.item.id ?? "video:\(videoURL.deletingPathExtension().lastPathComponent)"
        let browserItem = metadata?.item
        let title = browserItem?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = videoURL.deletingPathExtension().lastPathComponent
        let updatedAt = (try? videoURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        let statistics = Self.localDownloadStatistics(metadata: metadata, sampleDirectory: nil, standaloneFile: videoURL)
        return SteamWorkshopDownloadRecord(
            id: identifier,
            title: title?.isEmpty == false ? title! : fallbackTitle,
            description: browserItem?.descriptionText ?? "",
            tags: browserItem?.tags ?? [],
            folderURL: videoURL.deletingLastPathComponent(),
            projectFileURL: nil,
            ownEntryHTMLURL: nil,
            dependencyHostEntryHTMLURL: nil,
            dependencyHostFolderURL: nil,
            entryHTMLURL: nil,
            resolvedWebRootURL: nil,
            previewURL: browserItem?.previewImageURL,
            sourceVideoURL: nil,
            exportedVideoURL: videoURL,
            updatedAt: updatedAt,
            sizeText: statistics.sizeText,
            status: .ready,
            browserItem: browserItem,
            contentType: .video,
            dependencyItemID: nil,
            dependencyStatus: .none,
            createdAt: statistics.createdAt,
            sizeBytes: statistics.bytes
        )
    }

    func publishDownloadedVersion(_ request: SteamWorkshopPendingDownloadRequest,
        commit prepared: SteamWorkshopLibraryCommit, libraryRoot: URL) throws -> SteamWorkshopDownloadMetadataSnapshot {
        guard !removingDownloadIDs.contains(request.id) else {
            throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "This wallpaper is being deleted; importing has stopped."))
        }
        let commit = try SteamWorkshopLibraryTransaction.canonicalCommit(prepared)
        let content = try SteamWorkshopLibraryTransaction.contentURL(for: commit, libraryRoot: libraryRoot)
        let physicalRoot = try SteamWorkshopLibraryTransaction.configuredRoot(libraryRoot)
        let previous = (try? loadManagedDownloadSnapshots(requireComplete: false,
            matchingItemID: request.id, includeLegacy: true, libraryRoot: physicalRoot))?[request.id]
            ?? Self.scanLoadDownloadMetadataEntry(forItemID: request.id,
                metadataIndexDirectory: physicalRoot.appendingPathComponent(SteamWorkshopLibraryTransaction.metadataName))
                .flatMap { $0.snapshot.commit == nil ? $0.snapshot : nil }
        let firstDownloadedAt: Date
        if let date = previous?.firstDownloadedAt ?? previous?.commit?.committedAt {
            firstDownloadedAt = date
        } else {
            let localRecord = latestDownloadRecord(for: request.id).flatMap { record -> SteamWorkshopDownloadRecord? in
                guard let folder = try? SteamWorkshopLibraryTransaction.configuredRoot(record.folderURL),
                      folder.path.hasPrefix(physicalRoot.path + "/") else { return nil }
                return record
            }
            let localCreationDate = localRecord?.createdAt
                ?? Self.localCreationDate(at: previous?.exportedVideoURL ?? previous?.legacyFolderURL ?? content)
                ?? localRecord.flatMap { Self.localCreationDate(at: $0.exportedVideoURL ?? $0.sourceVideoURL ?? $0.folderURL) }
            firstDownloadedAt = previous?.resolvedFirstDownloadDate(fallbackCreationDate: localCreationDate)
                ?? localCreationDate ?? commit.committedAt
        }
        let previousIdentity = SteamWorkshopLibraryTransaction.storageIdentity(containing: content, libraryRoot: libraryRoot)
        if let previousIdentity {
            guard !referencedLibraryStorageIdentities().contains(previousIdentity),
                  steamLibraryVersionLeaseRegistry.beginReclamation(previousIdentity) else {
                throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "This wallpaper is still referenced by the player or video library. Remove the references, then try updating again."))
            }
        }
        defer {
            // Publication only relocates the previous version; GC must be able to
            // acquire its own removal reservation after this synchronous handoff.
            if let previousIdentity { steamLibraryVersionLeaseRegistry.reclamationFailed(previousIdentity) }
        }
        // 无所有权标记的旧版样本占据目标目录时按需收编。事务层对无标记
        // 占用保持失败关闭（未知内容不得被静默覆盖），收编在服务层显式
        // 完成：正在播放的旧样本拒绝更新，其余把旧目录移开，发布成功后
        // 删除旧内容，失败回移。
        installedLibraryScanGeneration += 1
        invalidateInstalledLibrarySnapshot()
        var legacyAsideURL: URL?
        if previousIdentity == nil,
           let occupant = try? SteamWorkshopLibraryTransaction.absoluteDirectory(content),
           (try? SteamWorkshopLibraryTransaction.markerCommit(in: occupant)) == nil {
            if let record = latestDownloadRecord(for: request.id), isRecordCurrentlyPlaying(record) {
                throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "A sample from the previous version is playing. Stop playback before updating."))
            }
            let aside = content.deletingLastPathComponent()
                .appendingPathComponent(".retired-legacy-\(request.id)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: content, to: aside)
            legacyAsideURL = aside
        }
        let item = request.item ?? browserItemForDownload(id: request.id)
            ?? Self.itemByMergingAuthorMetadata(into: nil, id: request.id, title: request.pageTitle,
                author: "", authorProfileURL: nil, authorWorkshopURL: nil)
        var snapshot = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: commit.committedAt, item: item,
            sourceVideoRelativePath: commit.contentType == "video" ? commit.entryPath : nil,
            previewRelativePath: nil,
            exportedVideoURL: commit.contentType == "video" ? commit.entryPath.map { content.appendingPathComponent($0) } : nil,
            legacyFolderURL: content)
        snapshot.commit = commit
        snapshot.firstDownloadedAt = firstDownloadedAt
        do {
            try SteamWorkshopLibraryTransaction.publishCanonical(prepared,
                metadata: JSONEncoder().encode(snapshot), libraryRoot: libraryRoot)
            if let aside = legacyAsideURL {
                try? FileManager.default.removeItem(at: aside)
            }
        } catch {
            if let aside = legacyAsideURL {
                try? FileManager.default.moveItem(at: aside, to: content)
            }
            throw error
        }
        return snapshot
    }

    func preparePublishedDownloadRecord(_ snapshot: SteamWorkshopDownloadMetadataSnapshot,
                                        verifiedBytes: Int64) async -> SteamWorkshopDownloadRecord? {
        let context = installedLibraryScanContext()
        return await Task.detached(priority: .utility) {
            let directoryBytes = snapshot.legacyFolderURL.flatMap {
                Self.localFileSizeBytes(at: $0.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
            }.map { verifiedBytes + $0 }
            return Self.scanBuildInstalledRecord(from: snapshot, legacyDirectory: snapshot.legacyFolderURL,
                fallbackProject: nil, fallbackIdentifier: snapshot.item.id,
                managedSnapshots: nil, context: context, knownDirectoryBytes: directoryBytes)
        }.value
    }

    /// Single current pointer lives in the existing metadata index. Managed version directories are
    /// never inferred as ready by the public legacy scanner.
    func managedDownloadSnapshots() -> [String: SteamWorkshopDownloadMetadataSnapshot] {
        (try? loadManagedDownloadSnapshots(requireComplete: false)) ?? [:]
    }

    /// One-item variant for open-time freshness decisions: reads a single
    /// metadata file instead of the whole index.
    func managedDownloadSnapshots(matchingItemID: String) -> [String: SteamWorkshopDownloadMetadataSnapshot] {
        (try? loadManagedDownloadSnapshots(requireComplete: false, matchingItemID: matchingItemID)) ?? [:]
    }

    func loadManagedDownloadSnapshots(
        requireComplete: Bool,
        matchingItemID: String? = nil,
        includeLegacy: Bool = false,
        libraryRoot: URL? = nil
    ) throws -> [String: SteamWorkshopDownloadMetadataSnapshot] {
        try Self.scanManagedDownloadSnapshots(requireComplete: requireComplete, matchingItemID: matchingItemID,
            includeLegacy: includeLegacy, libraryRoot: libraryRoot ?? steamDownloadLibraryRootURL)
    }

    nonisolated static func scanManagedDownloadSnapshots(requireComplete: Bool, matchingItemID: String?,
        includeLegacy: Bool = false, libraryRoot: URL) throws -> [String: SteamWorkshopDownloadMetadataSnapshot] {
        let entries = try SteamWorkshopLibraryTransaction.publishedMetadata(
            libraryRoot: libraryRoot,
            requireComplete: requireComplete,
            matchingItemID: matchingItemID
        )
        var result: [String: SteamWorkshopDownloadMetadataSnapshot] = [:]
        for (itemID, data) in entries {
            guard let snapshot = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data) else {
                if requireComplete { throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The download index is incomplete, so version reclamation is paused.")) }
                continue
            }
            guard let commit = snapshot.commit else {
                if includeLegacy || snapshot.legacyRemoved == true {
                    guard snapshot.item.id == itemID else {
                        if requireComplete { throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The download index identity is invalid, so version reclamation is paused.")) }
                        continue
                    }
                    result[itemID] = snapshot
                }
                continue
            }
            guard commit.version == 3 else { continue }
            guard commit.workshopId == snapshot.item.id,
                  itemID == commit.workshopId,
                  let content = try? SteamWorkshopLibraryTransaction.contentURL(for: commit, libraryRoot: libraryRoot),
                  snapshot.legacyFolderURL == content else {
                if requireComplete { throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The download index identity is invalid, so version reclamation is paused.")) }
                continue
            }
            result[commit.workshopId] = snapshot
        }
        return result
    }

    func loadLegacyVideoDownloadSnapshot(
        matching record: SteamWorkshopDownloadRecord
    ) throws -> SteamWorkshopDownloadMetadataSnapshot? {
        guard record.contentType == .video,
              let videoURL = record.exportedVideoURL ?? record.sourceVideoURL else { return nil }
        let filename = downloadMetadataFileURL(forVideoURL: videoURL).lastPathComponent
        let entries = try SteamWorkshopLibraryTransaction.publishedMetadata(
            libraryRoot: steamDownloadLibraryRootURL,
            requireComplete: true,
            matchingFilename: filename
        )
        guard let data = entries[String(filename.dropLast(5))] else { return nil }
        guard let snapshot = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data) else {
            throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The legacy video download index is incomplete. Removal refused."))
        }
        guard snapshot.commit == nil else {
            throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The legacy video download index identity is invalid. Removal refused."))
        }
        return snapshot
    }

    /// A crash before metadata publication leaves the old ready pointer; after publication the job
    /// can be completed from that exact commit. Never infer completion from a nonempty directory.
    private func reconcileDownloadCommits(_ snapshots: [String: SteamWorkshopDownloadMetadataSnapshot]) {
        guard activeDownloadTasks.isEmpty else { return }
        let published = snapshots.compactMapValues { snapshot -> SteamWorkshopLibraryCommit? in
            guard let commit = snapshot.commit,
                  SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: steamDownloadLibraryRootURL) else { return nil }
            return commit
        }
        downloadJobStore.reconcileInterruptedCommits(published: published)
    }

    func persistDownloadMetadata(item: SteamWorkshopBrowserItem, id: String, targetURL: URL, fetchedAt: Date = Date()) {
        if let current = managedDownloadSnapshots(matchingItemID: id)[id], let commit = current.commit {
            var updated = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: fetchedAt, item: item,
                sourceVideoRelativePath: current.sourceVideoRelativePath, previewRelativePath: current.previewRelativePath,
                exportedVideoURL: current.exportedVideoURL, legacyFolderURL: current.legacyFolderURL)
            updated.commit = commit
            updated.firstDownloadedAt = current.resolvedFirstDownloadDate()
            do {
                try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(updated),
                    itemID: id, libraryRoot: steamDownloadLibraryRootURL)
            } catch { statusMessage = String(localized: "Couldn’t update download metadata: \(error.localizedDescription)") }
            return
        }
        if let record = latestDownloadRecord(for: id),
           record.contentType == .video,
           let videoURL = record.exportedVideoURL ?? record.sourceVideoURL {
            persistVideoDownloadMetadata(item: item, videoURL: videoURL, fetchedAt: fetchedAt)
            return
        }
        persistProjectDownloadMetadata(item: item, id: id, targetURL: targetURL, fetchedAt: fetchedAt)
    }

    private func persistVideoDownloadMetadata(item: SteamWorkshopBrowserItem, videoURL: URL, fetchedAt: Date = Date()) {
        try? FileManager.default.createDirectory(at: downloadMetadataIndexDirectoryURL(), withIntermediateDirectories: true)
        var snapshot = SteamWorkshopDownloadMetadataSnapshot(
            fetchedAt: fetchedAt,
            item: item,
            sourceVideoRelativePath: nil,
            previewRelativePath: nil,
            exportedVideoURL: videoURL,
            legacyFolderURL: nil
        )
        snapshot.firstDownloadedAt = Self.localCreationDate(at: videoURL) ?? snapshot.fetchedAt
        writeDownloadMetadataSnapshot(snapshot, to: downloadMetadataFileURL(forVideoURL: videoURL))
    }

    private func persistProjectDownloadMetadata(item: SteamWorkshopBrowserItem?, id: String, targetURL: URL, fetchedAt: Date = Date()) {
        guard let item = item ?? browserItemForDownload(id: id) else { return }
        let project = Self.loadWorkshopProject(from: targetURL.appendingPathComponent("project.json"))
        try? FileManager.default.createDirectory(at: downloadMetadataIndexDirectoryURL(), withIntermediateDirectories: true)
        let sourceVideoURL = Self.resolveVideoURL(in: targetURL, preferredFileName: project?.file)
        let previewRelativePath = Self.preferredPreviewRelativePath(in: targetURL, project: project)
        let sourceVideoRelativePath = sourceVideoURL.map { url in
            let basePath = targetURL.standardizedFileURL.path
            let filePath = url.standardizedFileURL.path
            if filePath.hasPrefix(basePath + "/") {
                return String(filePath.dropFirst(basePath.count + 1))
            }
            return url.lastPathComponent
        }
        var snapshot = SteamWorkshopDownloadMetadataSnapshot(
            fetchedAt: fetchedAt,
            item: item,
            sourceVideoRelativePath: sourceVideoRelativePath,
            previewRelativePath: previewRelativePath,
            exportedVideoURL: nil,
            legacyFolderURL: targetURL
        )
        snapshot.firstDownloadedAt = Self.localCreationDate(at: targetURL) ?? snapshot.fetchedAt
        writeDownloadMetadataSnapshot(snapshot, to: downloadMetadataFileURL(for: id))
    }

    private func writeDownloadMetadataSnapshot(_ snapshot: SteamWorkshopDownloadMetadataSnapshot, to url: URL) {
        var snapshot = snapshot
        if let data = try? Data(contentsOf: url),
           let previous = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data),
           previous.item.id == snapshot.item.id {
            snapshot.firstDownloadedAt = previous.resolvedFirstDownloadDate(fallbackCreationDate: snapshot.firstDownloadedAt)
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: Data.WritingOptions.atomic)
    }


    nonisolated static func scanLoadDownloadMetadataEntry(
        forItemID itemID: String,
        metadataIndexDirectory: URL
    ) -> (url: URL, snapshot: SteamWorkshopDownloadMetadataSnapshot)? {
        let directURL = metadataIndexDirectory
            .appendingPathComponent("\(itemID).json")
        if let data = try? Data(contentsOf: directURL),
           let snapshot = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data),
           snapshot.item.id == itemID,
           snapshot.commit == nil || snapshot.commit?.version == 3 {
            return (directURL, snapshot)
        }

        let metadataFiles = (try? FileManager.default.contentsOfDirectory(
            at: metadataIndexDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in metadataFiles where url.pathExtension == "json" && url != directURL {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(SteamWorkshopDownloadMetadataSnapshot.self, from: data),
                  snapshot.item.id == itemID,
                  snapshot.commit == nil || snapshot.commit?.version == 3 else { continue }
            return (url, snapshot)
        }
        return nil
    }

    func downloadMetadataFileURL(forVideoURL videoURL: URL) -> URL {
        downloadMetadataIndexDirectoryURL()
            .appendingPathComponent(videoURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("json")
    }

    func downloadMetadataFileURL(for record: SteamWorkshopDownloadRecord) -> URL {
        if record.contentType == .video,
           let videoURL = record.exportedVideoURL ?? record.sourceVideoURL {
            return downloadMetadataFileURL(forVideoURL: videoURL)
        }
        return downloadMetadataFileURL(for: record.id)
    }

}
