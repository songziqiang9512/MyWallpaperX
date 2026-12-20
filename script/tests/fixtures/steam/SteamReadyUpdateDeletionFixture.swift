import Foundation

enum SteamWorkshopDownloadContentType { case video, web, scene, unknown }

enum SteamReadyUpdateDeletionFixtureState {
    static var legacyFolderURL = URL(fileURLWithPath: "/private/tmp/unmanaged")
    static var contentType = SteamWorkshopDownloadContentType.web
    static var videoURL: URL?
    static var videoURLs: [Data: URL] = [:]
    static var projectFileURL: URL?
}

extension SteamWorkshopDownloadRecord {
    var contentType: SteamWorkshopDownloadContentType { SteamReadyUpdateDeletionFixtureState.contentType }
    var exportedVideoURL: URL? { SteamReadyUpdateDeletionFixtureState.videoURLs[Data(id.utf8)] ?? SteamReadyUpdateDeletionFixtureState.videoURL }
    var sourceVideoURL: URL? { exportedVideoURL }
    var videoURL: URL? { exportedVideoURL }
    var folderURL: URL { SteamReadyUpdateDeletionFixtureState.legacyFolderURL }
    var projectFileURL: URL? { SteamReadyUpdateDeletionFixtureState.projectFileURL }
}

extension SteamWorkshopService {
    func runReadyUpdateDeletionFixtureIfNeeded(mode: String, transport: Transport) async throws -> Bool {
        guard mode.hasPrefix("ready-update-delete") else { return false }
        try await runReadyUpdateDeletionFixture(mode: mode, transport: transport)
        return true
    }

    func runReadyUpdateDeletionFixture(mode: String, transport: Transport) async throws {
        let legacyVideo = mode.contains("legacy-video")
        let projectVideo = mode.hasSuffix("project-video")
        let numericAlias = mode.hasSuffix("numeric-alias")
        let commitBearingAlias = mode.hasSuffix("commit-bearing-alias")
        let publishFailure = mode.hasSuffix("publish-failure")
        let localOnly = mode.hasSuffix("local-only")
        let legacy = mode.hasSuffix("legacy") || legacyVideo || localOnly || projectVideo
        let versionName = "11111111-1111-4111-8111-111111111111"
        let content = legacyVideo
            ? steamDownloadLibraryRootURL.appendingPathComponent(
                numericAlias ? "Video/2026.mp4" : "Video/renamed-wallpaper.mp4"
            )
            : steamDownloadLibraryRootURL.appendingPathComponent(projectVideo ? "Scene/123456" : "Web/123456", isDirectory: true)
        SteamReadyUpdateDeletionFixtureState.legacyFolderURL = content
        SteamReadyUpdateDeletionFixtureState.contentType = legacyVideo || projectVideo ? .video : .web
        let videoInProject = content.appendingPathComponent("media.mp4")
        let projectFile = content.appendingPathComponent("project.json")
        SteamReadyUpdateDeletionFixtureState.videoURL = legacyVideo ? content : projectVideo ? videoInProject : nil
        SteamReadyUpdateDeletionFixtureState.projectFileURL = projectVideo ? projectFile : nil
        try FileManager.default.createDirectory(
            at: legacyVideo ? content.deletingLastPathComponent() : content,
            withIntermediateDirectories: true
        )
        try Data("old-ready".utf8).write(to: legacyVideo ? content : projectVideo ? videoInProject : content.appendingPathComponent("index.html"))
        if projectVideo { try Data(#"{"type":"video","file":"media.mp4"}"#.utf8).write(to: projectFile) }
        let commit = SteamWorkshopLibraryCommit(
            version: 3,
            workshopId: "123456",
            jobId: "old-ready-job",
            attempt: 1,
            directoryName: "123456",
            manifestId: "123",
            contentDigest: String(repeating: "a", count: 64),
            contentType: "web",
            entryPath: "index.html",
            committedAt: Date(timeIntervalSince1970: 1_700_000_000),
            generation: versionName
        )
        var snapshot = SteamWorkshopDownloadMetadataSnapshot(
            fetchedAt: commit.committedAt,
            item: SteamWorkshopBrowserItem(id: "123456", title: "old ready"),
            sourceVideoRelativePath: projectVideo ? "media.mp4" : nil,
            previewRelativePath: nil,
            exportedVideoURL: legacyVideo ? content : nil,
            legacyFolderURL: legacyVideo ? nil : content
        )
        if !legacy || commitBearingAlias { snapshot.commit = commit }
        if !legacy {
            try JSONEncoder().encode(commit).write(to: content.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        }
        if legacyVideo {
            let canonical = downloadMetadataIndexDirectoryURL().appendingPathComponent("\(commit.workshopId).json")
            try? FileManager.default.removeItem(at: canonical)
            try JSONEncoder().encode(snapshot).write(
                to: downloadMetadataFileURL(forVideoURL: content), options: .atomic
            )
        } else {
            try SteamWorkshopLibraryTransaction.publish(
                metadata: JSONEncoder().encode(snapshot),
                itemID: commit.workshopId,
                libraryRoot: steamDownloadLibraryRootURL
            )
        }
        if publishFailure {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o500],
                ofItemAtPath: downloadMetadataIndexDirectoryURL().path
            )
        }
        if numericAlias {
            let managed = try loadManagedDownloadSnapshots(requireComplete: true)
            precondition(managed.isEmpty,
                "a numeric legacy video alias must not become a managed item identity")
        }
        let currentRevision = legacy ? nil : snapshot.commit.flatMap(SteamWorkshopLibraryTransaction.storageIdentity(for:))
        var ready = SteamWorkshopDownloadRecord(
            id: "123456", title: "old ready", sizeText: "1 KB", status: .ready, publishedRevision: currentRevision
        )
        let path = projectVideo ? videoInProject.path : content.path
        let removalSources = [(id: ready.id, path: path, revision: currentRevision)]
        let detail = Self.detailCacheFileURL(id: ready.id)
        let otherDetail = Self.detailCacheFileURL(id: "654321")
        try Data("this detail".utf8).write(to: detail)
        try Data("unrelated detail".utf8).write(to: otherDetail)
        defer {
            let keptContent = FileManager.default.fileExists(atPath: content.path)
            precondition(FileManager.default.fileExists(atPath: detail.path) == keptContent,
                "only a successful source deletion retires its detail cache")
            precondition(FileManager.default.fileExists(atPath: otherDetail.path),
                "deleting one source cannot remove another item's cached details")
            precondition(retiredWebCacheIDs.contains(ready.id) == !keptContent,
                "web analysis cache retirement follows successful file deletion")
        }
        if mode.hasSuffix("inspector-current") {
            selectedDownloadInspectorItem = .init(id: ready.id, title: ready.title)
            selectedDownloadDetailItem = selectedDownloadInspectorItem
            isRefreshingSelectedDownloadDetailItem = true
        }
        downloads = [ready]
        if mode == "ready-update-delete-stale-revision" {
            var prior = commit
            prior.generation = "22222222-2222-4222-8222-222222222222"
            let staleRevision = SteamWorkshopLibraryTransaction.storageIdentity(for: prior)
            precondition(staleRevision != nil && staleRevision != currentRevision)
            ready.publishedRevision = staleRevision
            downloads = [ready]
            let index = downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json")
            let before = try Data(contentsOf: index)
            let result: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                deleteSourceFiles(sources: [(ready.id, path, staleRevision)]) { continuation.resume(returning: $0) }
            }
            let after = try Data(contentsOf: index)
            precondition(result.items.first?.succeeded == false && result.items.first?.sourceFileDeleted == false
                && result.items.first?.failureMessage?.contains("version changed") == true)
            precondition(before == after && SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: steamDownloadLibraryRootURL),
                "confirming the old generation must not remove the replacement at the same path")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode == "ready-update-delete-legacy-video-stale-path" {
            let replacement = content.deletingLastPathComponent().appendingPathComponent("replacement-wallpaper.mp4")
            let replacementBytes = Data("new path".utf8)
            try replacementBytes.write(to: replacement)
            SteamReadyUpdateDeletionFixtureState.videoURL = replacement
            let result: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                deleteSourceFiles(sources: removalSources) { continuation.resume(returning: $0) }
            }
            let retained = try Data(contentsOf: replacement)
            precondition(result.items.first?.succeeded == false && result.items.first?.sourceFileDeleted == false
                && result.items.first?.failureMessage?.contains("version changed") == true
                && FileManager.default.fileExists(atPath: content.path) && retained == replacementBytes,
                "a confirmed legacy pathname must not delete its same-ID replacement")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode == "ready-update-delete-stale-location" {
            let stale = steamDownloadLibraryRootURL.appendingPathComponent("Scene/123456", isDirectory: true)
            try FileManager.default.createDirectory(at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
            SteamReadyUpdateDeletionFixtureState.legacyFolderURL = stale
            SteamReadyUpdateDeletionFixtureState.contentType = .scene
            let index = downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json")
            let before = try Data(contentsOf: index)
            let result: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                deleteSourceFiles(sources: [(ready.id, stale.path, currentRevision)]) { continuation.resume(returning: $0) }
            }
            let after = try Data(contentsOf: index)
            precondition(result.items.first?.succeeded == false && result.items.first?.sourceFileDeleted == false
                && result.items.first?.failureMessage?.contains("version changed") == true,
                "a stale location must report a version change")
            precondition(before == after && SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: steamDownloadLibraryRootURL),
                "the current publication and source must survive deletion through the stale record")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode == "ready-update-delete-startup" {
            hasCompletedInstalledLibraryLoad = false
            let generation = installedLibraryScanGeneration
            let originalMetadata = try Data(contentsOf: downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json"))
            let result: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                deleteSourceFiles(sources: removalSources) { continuation.resume(returning: $0) }
            }
            let currentMetadata = try Data(contentsOf: downloadMetadataIndexDirectoryURL().appendingPathComponent("123456.json"))
            precondition(result.items.count == 1 && !result.items[0].succeeded && !result.items[0].sourceFileDeleted
                && downloads.count == 1 && FileManager.default.fileExists(atPath: content.path)
                && currentMetadata == originalMetadata && installedLibraryScanGeneration == generation && removingDownloadIDs.isEmpty,
                "warm startup rejection must leave the source, index and deletion generation untouched")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if mode.hasSuffix("inspector-other") {
            let other = SteamWorkshopBrowserItem(id: "654321", title: "Inspector B")
            selectedDownloadInspectorItem = other
            selectedDownloadDetailItem = other
            selectedDownloadDetailError = "B metadata status"
            isRefreshingSelectedDownloadDetailItem = true
            var results: [WallpaperSourceDeletionResult] = []
            deleteSourceFiles(sources: removalSources) { results.append($0) }
            while removingDownloadIDs.contains(ready.id) { await Task.yield() }
            precondition(results.count == 1 && results[0].items.count == 1
                && results[0].items[0].reference == WallpaperReference(provider: .steamWorkshop, sourceID: ready.id)
                && results[0].items[0].succeeded && downloads.isEmpty)
            precondition(!FileManager.default.fileExists(atPath: installedLibrarySnapshotURL.path), "real source deletion invalidates its display baseline")
            precondition(!FileManager.default.fileExists(atPath: content.path))
            precondition(selectedDownloadInspectorItem?.id == other.id && selectedDownloadDetailItem?.id == other.id
                && selectedDownloadDetailError == "B metadata status" && isRefreshingSelectedDownloadDetailItem
                && detailCancellations == 0, "deleting A must not dismiss the current unrelated B inspector")
            installedLibraryScanGeneration = 2
            await finishInstalledLibraryScan(generation: 1, result: .success([ready]), libraryRoot: steamDownloadLibraryRootURL)
            precondition(downloads.isEmpty,
                "a stale source scan must not revive the removed A")
            let current = SteamWorkshopDownloadRecord(id: other.id, title: other.title, sizeText: "2 KB", status: .ready)
            await finishInstalledLibraryScan(generation: 2, result: .success([current]), libraryRoot: steamDownloadLibraryRootURL)
            precondition(downloads.map(\.id) == [other.id] && hasCompletedInstalledLibraryLoad
                && reclamationRequests == 1,
                "a current source reload must keep its original publication/reclamation work")
            precondition(selectedDownloadInspectorItem?.id == other.id && selectedDownloadDetailItem?.id == other.id
                && selectedDownloadDetailError == "B metadata status" && isRefreshingSelectedDownloadDetailItem
                && detailCancellations == 0, "source reload cannot clear a new inspector using retired selection state")
            dismissDownloadInspector()
            precondition(selectedDownloadInspectorItem == nil && selectedDownloadDetailItem == nil
                && selectedDownloadDetailError == nil && !isRefreshingSelectedDownloadDetailItem
                && detailCancellations == 1, "explicit inspector close must still cancel the original detail owner")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if localOnly {
            try FileManager.default.removeItem(at: downloadMetadataIndexDirectoryURL())
            // Missing index means no per-item pointer; it must still block whole-library GC.
            do { _ = try loadManagedDownloadSnapshots(requireComplete: true)
                fatalError("missing full index admitted reclamation") } catch {}
            deleteSourceFiles(sources: removalSources) { _ in }
            while removingDownloadIDs.contains(ready.id) { await Task.yield() }
            precondition(!FileManager.default.fileExists(atPath: content.path), statusMessage)
            precondition(downloads.isEmpty)
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        var playbackLease: PlaybackResourceLifetime?
        if mode.contains("-scene") {
            SteamReadyUpdateDeletionFixtureState.contentType = .scene
            SceneDaemonClient.shared.recordID = ready.id
            if mode.hasSuffix("scene-busy") {
                prepareSceneDownloadRemoval = { _, done in done(false) }
            } else {
                playbackLease = steamLibraryVersionLeaseRegistry.acquire(commit)
                Task { @MainActor in
                    while !SceneDaemonClient.shared.stopped { await Task.yield() }
                    precondition(FileManager.default.fileExists(atPath: content.path))
                    precondition(!self.steamLibraryVersionLeaseRegistry.protectedStorageIdentities().isEmpty)
                    playbackLease = nil
                    SceneDaemonClient.shared.completion?()
                }
            }
        }
        downloadWorkshopItem(id: "123456", pageTitle: "update")
        while !transport.commands.contains(where: { $0["command"] as? String == "startDownload" }) {
            await Task.yield()
        }
        let key = transport.commands.first { $0["command"] as? String == "startDownload" }!["jobId"] as! String
        let jobID = key.split(separator: "-").dropLast().joined(separator: "-")
        downloads = [ready] // A normal reload projects previous-current while its update is active.

        while transport.requireStagingAcknowledgement && !transport.observedPersistedIdentityBeforeAcknowledgement { await Task.yield() }
        if mode == "ready-update-delete-managed-now-failed" {
            downloads = [.init(id: ready.id, title: ready.title, sizeText: "", status: .failed("replacement failed"))]
            let result: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                deleteSourceFiles(sources: removalSources) { continuation.resume(returning: $0) }
            }
            precondition(result.items.first?.succeeded == false && result.items.first?.sourceFileDeleted == false
                && result.items.first?.failureMessage?.contains("version changed") == true
                && downloadJobStore.job(id: jobID)?.state == .running
                && FileManager.default.fileExists(atPath: content.path),
                "the old ready deletion request must not cancel a job represented by a different record")
            try await finishReadyUpdateDeletionFixtureCancellation(key: key, transport: transport)
            print("EXECUTION PASS: \(mode)")
            return
        }
        let jobStoreURL = transport.jobStoreURL!
        let savedJobStoreURL = jobStoreURL.appendingPathExtension("before-delete")
        if mode.hasSuffix("save-failure") {
            try FileManager.default.moveItem(at: jobStoreURL, to: savedJobStoreURL)
            try FileManager.default.createDirectory(at: jobStoreURL, withIntermediateDirectories: false)
            deleteSourceFiles(sources: removalSources) { _ in }
        while removingDownloadIDs.contains("123456") { await Task.yield() }
            let retained = try loadManagedDownloadSnapshots(requireComplete: true)["123456"]?.commit
            precondition(retained?.removed == false && retained?.jobId == commit.jobId,
                "failed durable cancellation must preserve the ready pointer")
            precondition(statusMessage.contains("cancellation state couldn’t be saved"))
            precondition(!transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }), "physical cancellation cannot stand in for the durable deletion fence")
            try FileManager.default.removeItem(at: jobStoreURL)
            try FileManager.default.moveItem(at: savedJobStoreURL, to: jobStoreURL)
            try await finishReadyUpdateDeletionFixtureCancellation(key: key, transport: transport)
            print("EXECUTION PASS: \(mode)")
            return
        }

        if mode.hasSuffix("metadata-failure") {
            let metadata = steamDownloadLibraryRootURL
                .appendingPathComponent(SteamWorkshopLibraryTransaction.metadataName, isDirectory: true)
                .appendingPathComponent("123456.json")
            try Data("broken-json".utf8).write(to: metadata, options: .atomic)
            deleteSourceFiles(sources: removalSources) { _ in }
        while removingDownloadIDs.contains("123456") { await Task.yield() }
            precondition(statusMessage.contains("can't be read safely"))
            precondition(downloadJobStore.job(id: jobID)?.state == .running)
            precondition(!transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }), "unknown metadata must fail before logical or physical cancellation")
            precondition(FileManager.default.fileExists(atPath: content.path))
            try await finishReadyUpdateDeletionFixtureCancellation(key: key, transport: transport)
            print("EXECUTION PASS: \(mode)")
            return
        }

        if commitBearingAlias {
            deleteSourceFiles(sources: removalSources) { _ in }
        while removingDownloadIDs.contains("123456") { await Task.yield() }
            precondition(statusMessage.contains("can't be read safely"))
            precondition(downloadJobStore.job(id: jobID)?.state == .running,
                "invalid alias identity must fail before durable cancellation")
            precondition(!transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }), "invalid alias identity must fail before helper cancellation")
            precondition(FileManager.default.fileExists(atPath: content.path))
            let canonical = try loadManagedDownloadSnapshots(requireComplete: true)["123456"]
            precondition(canonical == nil, "invalid alias identity must fail before tombstone publication")
            try await finishReadyUpdateDeletionFixtureCancellation(key: key, transport: transport)
            print("EXECUTION PASS: \(mode)")
            return
        }

        let removal: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
            deleteSourceFiles(sources: removalSources) { continuation.resume(returning: $0) }
        }
        while removingDownloadIDs.contains("123456") { await Task.yield() }
        if mode.hasSuffix("scene-busy") {
            precondition(statusMessage.contains("still switching"), statusMessage)
            precondition(removal.items.first?.failureMessage?.contains("still switching") == true,
                "each deletion reply must preserve the actual failure shown by the source")
            precondition(downloads.count == 1 && downloads[0].status == .ready)
            precondition(FileManager.default.fileExists(atPath: content.path))
            precondition(!SceneDaemonClient.shared.stopped, "busy cannot stop another Scene ticket")
            let preserved = try loadManagedDownloadSnapshots(requireComplete: true)["123456"]
            precondition(preserved?.commit == snapshot.commit, "busy must preserve ready publication without tombstone")
            try await finishReadyUpdateDeletionFixtureCancellation(key: key, transport: transport)
            print("EXECUTION PASS: \(mode)")
            return
        }
        if publishFailure {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: downloadMetadataIndexDirectoryURL().path
            )
            precondition(statusMessage.contains("Delete failed"))
            precondition(downloadJobStore.job(id: jobID)?.state == .cancelled)
            for _ in 0..<100_000 where !transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }) { await Task.yield() }
            precondition(transport.commands.contains(where: {
                $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
            }), "publish failure must not undo the durable or physical cancellation fence")
            precondition(downloads.count == 1 && downloads[0].status == .ready)
            precondition(FileManager.default.fileExists(atPath: content.path))
            let alias = downloadMetadataFileURL(forVideoURL: content)
            precondition(FileManager.default.fileExists(atPath: alias.path),
                "failed canonical publication must preserve the legacy video pointer")
            transport.finishHeldCancellation(jobId: key)
            while activeDownloadTasks[key] != nil { await Task.yield() }
            await terminalDownloadCleanupTask?.value
            precondition(statusMessage.contains("Delete failed"),
                "silent cancellation must preserve the publication failure feedback")
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return
        }
        precondition(statusMessage == "Deleted 1 wallpapers and their local files", statusMessage)
        let removed = try loadManagedDownloadSnapshots(requireComplete: true)["123456"]
        if legacy {
            precondition(removed?.commit == nil && removed?.legacyRemoved == true,
                "legacy direct ready must publish a scanner tombstone")
        } else {
            precondition(removed?.commit?.removed == true, "managed ready must publish one tombstone")
        }
        precondition(downloadJobStore.job(id: jobID)?.state == .cancelled,
            "delete must durably cancel the logical update before returning")
        for _ in 0..<100_000 where !transport.commands.contains(where: {
            $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
        }) { await Task.yield() }
        precondition(transport.commands.contains(where: {
            $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
        }), "delete must cancel the exact helper task")
        precondition(activeDownloadTasks[key] != nil, "local ownership must wait for helper terminal")

        var replacement: URL?
        if mode.hasSuffix("cleanup-failure") {
            let staging = URL(fileURLWithPath: transport.receipt["stagingPath"] as! String, isDirectory: true)
            let original = staging.deletingLastPathComponent().appendingPathComponent("owned-original")
            try FileManager.default.moveItem(at: staging, to: original)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            try Data("replacement".utf8).write(to: staging.appendingPathComponent("sentinel"))
            replacement = staging
        }
        transport.finishHeldCancellation(jobId: key)
        while activeDownloadTasks[key] != nil { await Task.yield() }
        await terminalDownloadCleanupTask?.value

        let final = try loadManagedDownloadSnapshots(requireComplete: true)["123456"]
        precondition(final?.legacyRemoved == true || final?.commit?.removed == true,
            "a cancelled update must not republish over the tombstone")
        precondition(!FileManager.default.fileExists(atPath: content.path),
            "explicit deletion must remove the exact local content before completing")
        precondition(downloadJobStore.job(id: jobID)?.state == .cancelled)
        precondition(downloads.isEmpty, "durable cancellation must not project an orphan failed card")
        if mode.hasSuffix("inspector-current") {
            precondition(selectedDownloadInspectorItem == nil && selectedDownloadDetailItem == nil
                && !isRefreshingSelectedDownloadDetailItem && detailCancellations == 1,
                "successful deletion cancels this item's in-flight detail writer before clearing its cache")
        }
        precondition(statusMessage == "Deleted 1 wallpapers and their local files", "silent delete cancellation must preserve outer feedback")
        if let replacement {
            precondition(FileManager.default.fileExists(atPath: replacement.appendingPathComponent("sentinel").path))
            precondition(downloadError?.contains("cleanup") == true)
        } else {
            precondition(!FileManager.default.fileExists(atPath: transport.receipt["stagingPath"] as! String),
                "helper terminal must retire the exact staging lease")
        }
        await steamServiceClient.stop(shutdownTimeout: 0)
        withExtendedLifetime(playbackLease) {}
        print("EXECUTION PASS: \(mode)")
    }

    private func finishReadyUpdateDeletionFixtureCancellation(
        key: String,
        transport: Transport
    ) async throws {
        cancelDownload(itemID: "123456")
        while !transport.commands.contains(where: {
            $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key
        }) { await Task.yield() }
        transport.finishHeldCancellation(jobId: key)
        while activeDownloadTasks[key] != nil { await Task.yield() }
        await terminalDownloadCleanupTask?.value
        await steamServiceClient.stop(shutdownTimeout: 0)
    }
}
