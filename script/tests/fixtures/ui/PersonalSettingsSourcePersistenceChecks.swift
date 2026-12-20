import Combine
import Foundation

// Only the temporary copies' real SQLite/JSON writer entries are observed.
// Counts include failed attempts; storage, ACK and recovery remain production.
nonisolated final class PersonalSettingsSourceWrites: @unchecked Sendable {
    static let shared = PersonalSettingsSourceWrites()
    private let lock = NSLock()
    private var entries: [String: Int] = [:]
    func record(_ owner: String) { lock.lock(); entries[owner, default: 0] += 1; lock.unlock() }
    func reset() { lock.lock(); entries.removeAll(); lock.unlock() }
    var counts: (video: Int, images: Int) {
        lock.lock(); defer { lock.unlock() }
        return (entries["video", default: 0], entries["images", default: 0])
    }
}

extension PersonalSettingsImportHarness {
    @MainActor static func runSourcePersistenceChecks(root: URL, manager: WallpaperManager, images: SILService,
        controller: UserCollectionsController, presentation: WallpaperLibraryPresentation) async throws -> [String: Bool] {
        var checks: [String: Bool] = [:]
        let writes = PersonalSettingsSourceWrites.shared
        let profile = root.appendingPathComponent("source-writes-profile.json")
        let recovery = root.appendingPathComponent("source-writes-recovery.json")
        let date = Date(timeIntervalSince1970: 50)
        let video = manager.personalSettingsSources[0]
        let image = source("source-writes-image", root.appendingPathComponent("offline-image.png").path,
            "Original image", .staticImageLibrary)
        try images.applyPersonalSettingsSources([.init(before: nil, target: image)], at: date)
        let originalImages = images.wallpapers
        var playbackBarriers = 0
        func coordinator() -> PersonalSettingsImportCoordinator {
            PersonalSettingsImportCoordinator(manager: manager, images: images, collections: controller, recoveryURL: recovery,
                readVideoSort: { try presentation.videoSortPreference() },
                validateVideoSort: { try presentation.validateVideoSortPatch($0, resetEpoch: $1) },
                applyVideoSort: { try presentation.applyVideoSortPatch($0, resetEpoch: $1) },
                beforeApply: { playbackBarriers += 1 })
        }
        func prepare(_ sources: [PersonalSettingsLocalSource], collections: LibraryCollectionsPersonalSettingsImport = .init(),
                     preferences: PersonalSettingsPreferences? = nil) throws {
            try write(.init(exportedAt: date, preferences: preferences ?? .init(from: manager.settings),
                sources: sources, collections: collections), to: profile)
            writes.reset()
        }
        var importer = coordinator()
        let loginChanges = manager.loginChanges
        let policyUpdates = PlaybackPolicyController.shared.updates
        var quality = PersonalSettingsPreferences(from: manager.settings)
        let fps = PlaybackQualityPreference.current.animationFrameRate.rawValue == 25 ? 24 : 25
        quality.animationFramesPerSecond = fps
        quality.videoLibrarySort = try presentation.videoSortPreference()
        try prepare([], preferences: quality)
        _ = try await importer.importPersonalSettings(from: profile)
        _ = try await importer.importPersonalSettings(from: profile)
        checks["QualityOnlyAndEqualViewSortDoNotStopPlayback"] = playbackBarriers == 0
            && PlaybackQualityPreference.current.animationFrameRate.rawValue == fps && writes.counts == (0, 0)
        checks["EqualWallpaperSettingsDoNotRepublishOrTouchLoginItems"] = manager.loginChanges == loginChanges
            && PlaybackPolicyController.shared.updates == policyUpdates

        quality.animationFramesPerSecond = 29
        try prepare([], preferences: quality)
        manager.defaults.failSynchronization = true
        do {
            _ = try await importer.importPersonalSettings(from: profile)
            checks["QualityOnlyFailureRetainsRecoveryWithoutStoppingPlayback"] = false
        } catch {
            checks["QualityOnlyFailureRetainsRecoveryWithoutStoppingPlayback"] = playbackBarriers == 0
                && !importer.allowsEditing && FileManager.default.fileExists(atPath: recovery.path)
        }
        manager.defaults.failSynchronization = false
        importer = coordinator()
        _ = try await importer.resumeIfNeeded()
        checks["QualityOnlyRecoveryAlsoPreservesPlayback"] = playbackBarriers == 0 && importer.allowsEditing
            && PlaybackQualityPreference.current.animationFrameRate.rawValue == 29

        let unavailable = ref("undeclared-offline-video")
        try prepare([], collections: .init(favoriteStates: [.init(reference: unavailable, isFavorite: true, favoritedAt: date)]))
        _ = try await importer.importPersonalSettings(from: profile)
        checks["EmptySourcePlanSkipsBothWriters"] = writes.counts == (0, 0)
        checks["RelationshipImportUsesOriginalPlaybackBarrier"] = playbackBarriers == 1
        checks["UndeclaredUnavailableRelationCommitsWithoutSourceFlush"] = controller.snapshot.favorites.contains { $0.reference == unavailable }
            && importer.allowsEditing && !FileManager.default.fileExists(atPath: recovery.path)
        checks["EmptySourcePlanPreservesExistingDurableSources"] = try WallpaperIndexStore.shared.loadWallpapers() == manager.videoLibrary.wallpapers
            && JSONDecoder().decode([SILWallpaper].self, from: Data(contentsOf: images.persistenceURL)) == originalImages

        try prepare([video])
        _ = try await importer.importPersonalSettings(from: profile)
        checks["VideoOnlyPlanSkipsImageWriter"] = writes.counts == (1, 0)
        try prepare([image])
        _ = try await importer.importPersonalSettings(from: profile)
        checks["ImageOnlyPlanSkipsVideoWriter"] = writes.counts == (0, 1)
        let oldSort = try presentation.videoSortPreference()
        quality.videoLibrarySort = .init(mode: oldSort.mode, ascending: !oldSort.ascending)
        try prepare([video, image], preferences: quality)
        _ = try await importer.importPersonalSettings(from: profile)
        checks["RelatedEqualPatchesStillAcknowledgeBothWriters"] = writes.counts == (1, 1)
        checks["RelatedEqualSourcePatchesAndChangedSortUseOriginalPlaybackBarrier"] = try playbackBarriers == 4
            && presentation.videoSortPreference() == quality.videoLibrarySort
        var startupChange = PersonalSettingsPreferences(from: manager.settings)
        startupChange.startOnBoot = !manager.settings.startOnBoot
        try prepare([], preferences: startupChange)
        _ = try await importer.importPersonalSettings(from: profile)
        checks["ExplicitLoginItemChangeUsesOriginalBarrierAndSync"] = playbackBarriers == 5
            && manager.loginChanges == loginChanges + 1 && manager.settings.startOnBoot == startupChange.startOnBoot

        startupChange.startOnBoot = !manager.settings.startOnBoot
        try prepare([], preferences: startupChange)
        manager.defaults.failSynchronization = true
        var retainedPlannedLoginItem = false
        do { _ = try await importer.importPersonalSettings(from: profile) }
        catch {
            retainedPlannedLoginItem = manager.loginChanges == loginChanges + 1
                && FileManager.default.fileExists(atPath: recovery.path)
        }
        manager.defaults.failSynchronization = false
        manager.settings = try JSONDecoder().decode(WallpaperSettings.self,
            from: manager.defaults.data(forKey: manager.settingsKey)!)
        let targetAlreadyLoaded = manager.settings.startOnBoot == startupChange.startOnBoot
        importer = coordinator()
        _ = try await importer.resumeIfNeeded()
        checks["RecoveryRetriesPlannedLoginSyncWhenTheTargetIsAlreadyLoaded"] = retainedPlannedLoginItem
            && targetAlreadyLoaded && manager.loginChanges == loginChanges + 2 && importer.allowsEditing
        let renamedVideo = source(video.reference.sourceID, video.path, "Renamed video", firstIndexedAt: video.firstIndexedAt)
        let renamedImage = source(image.reference.sourceID, image.path, "Renamed image", .staticImageLibrary)
        try prepare([renamedVideo, renamedImage])
        _ = try await importer.importPersonalSettings(from: profile)
        checks["MixedChangesPersistThroughBothOriginalWriters"] = try writes.counts == (1, 1)
            && WallpaperIndexStore.shared.loadWallpapers()[0].title == renamedVideo.title
            && JSONDecoder().decode([SILWallpaper].self, from: Data(contentsOf: images.persistenceURL))[0].title == renamedImage.title

        try WallpaperIndexStore.shared.profileQueryOnly(true)
        try prepare([renamedImage])
        do {
            _ = try await importer.importPersonalSettings(from: profile)
            checks["UnrequestedVideoWriteFailureDoesNotBlockImageImport"] = writes.counts == (0, 1) && importer.allowsEditing
        } catch { checks["UnrequestedVideoWriteFailureDoesNotBlockImageImport"] = false }
        try WallpaperIndexStore.shared.profileQueryOnly(false)
        _ = try await importer.resumeIfNeeded()

        let imageBytes = try Data(contentsOf: images.persistenceURL)
        try FileManager.default.removeItem(at: images.persistenceURL)
        try FileManager.default.createDirectory(at: images.persistenceURL, withIntermediateDirectories: false)
        try prepare([renamedVideo])
        do {
            _ = try await importer.importPersonalSettings(from: profile)
            checks["UnrequestedImageWriteFailureDoesNotBlockVideoImport"] = writes.counts == (1, 0) && importer.allowsEditing
        } catch { checks["UnrequestedImageWriteFailureDoesNotBlockVideoImport"] = false }
        try FileManager.default.removeItem(at: images.persistenceURL)
        try imageBytes.write(to: images.persistenceURL)
        _ = try await importer.resumeIfNeeded()

        try WallpaperIndexStore.shared.profileQueryOnly(true)
        try prepare([renamedVideo])
        do {
            _ = try await importer.importPersonalSettings(from: profile)
            checks["RelatedEqualVideoPatchStillReportsWriteFailure"] = false
        } catch {
            checks["RelatedEqualVideoPatchStillReportsWriteFailure"] = writes.counts.video == 1
                && !importer.allowsEditing && FileManager.default.fileExists(atPath: recovery.path)
        }
        try WallpaperIndexStore.shared.profileQueryOnly(false)
        writes.reset()
        _ = try await importer.resumeIfNeeded()
        checks["RelatedEqualVideoPatchRetriesOriginalWriter"] = try writes.counts.video == 1 && importer.allowsEditing
            && WallpaperIndexStore.shared.loadWallpapers() == manager.videoLibrary.wallpapers

        try FileManager.default.removeItem(at: images.persistenceURL)
        try FileManager.default.createDirectory(at: images.persistenceURL, withIntermediateDirectories: false)
        try prepare([renamedImage])
        do {
            _ = try await importer.importPersonalSettings(from: profile)
            checks["RelatedEqualImagePatchStillReportsWriteFailure"] = false
        } catch {
            checks["RelatedEqualImagePatchStillReportsWriteFailure"] = writes.counts.images == 1
                && !importer.allowsEditing && FileManager.default.fileExists(atPath: recovery.path)
        }
        try FileManager.default.removeItem(at: images.persistenceURL)
        try imageBytes.write(to: images.persistenceURL)
        writes.reset()
        _ = try await importer.resumeIfNeeded()
        checks["RelatedEqualImagePatchRetriesOriginalWriter"] = writes.counts.images == 1 && importer.allowsEditing

        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        WallpaperIndexStore.shared.profileHold(entered: entered, release: release)
        precondition(entered.wait(timeout: .now() + 3) == .success)
        manager.videoLibrary.scheduleWallpapersAutoPersist()
        manager.videoLibrary.saveWallpapers(); manager.videoLibrary.saveWallpapers()
        let timer = manager.videoLibrary.wallpapersAutoSaveWorkItem
        let revision = manager.videoLibrary.wallpaperIndexSaveRevision
        let inFlight = manager.videoLibrary.wallpaperIndexSaveInFlight?.revision
        let pending = manager.videoLibrary.pendingWallpaperIndexSave?.revision
        DispatchQueue.global().async { release.signal() }
        try manager.applyPersonalSettingsSources([.init(before: renamedImage, target: renamedImage)])
        checks["UndeclaredVideoOwnerDoesNotRevokePendingOrInflightLocalSave"] = inFlight != nil && pending != nil
            && manager.videoLibrary.wallpaperIndexSaveRevision == revision
            && manager.videoLibrary.wallpaperIndexSaveInFlight?.revision == inFlight && manager.videoLibrary.pendingWallpaperIndexSave?.revision == pending
            && timer != nil && timer === manager.videoLibrary.wallpapersAutoSaveWorkItem && timer?.isCancelled == false
        manager.videoLibrary.wallpapersAutoSaveWorkItem?.cancel(); manager.videoLibrary.wallpapersAutoSaveWorkItem = nil
        for _ in 0..<600 {
            if manager.videoLibrary.wallpaperIndexSaveInFlight == nil && manager.videoLibrary.pendingWallpaperIndexSave == nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        checks["UndeclaredOwnerExistingSaveCompletesNormally"] = try manager.videoLibrary.wallpaperIndexSaveInFlight == nil
            && manager.videoLibrary.pendingWallpaperIndexSave == nil && WallpaperIndexStore.shared.loadWallpapers() == manager.videoLibrary.wallpapers

        // Drive both real writers past sparse lookup, then address an appended
        // row again in the same application. Canonically equal IDs are distinct.
        let ids = ["bulk-\u{e9}", "bulk-e\u{301}"] + (0..<24).map { "bulk-\($0)" }
        var additions: [PersonalSettingsSourcePatch] = []
        var changes: [PersonalSettingsSourcePatch] = []
        for provider in [WallpaperProvider.videoLibrary, .staticImageLibrary] {
            for (i, id) in ids.enumerated() {
                let path = root.appendingPathComponent("\(provider.rawValue)-\(i)").path
                let old = source(id, path, "Old \(i)", provider)
                additions.append(.init(before: nil, target: old))
                changes.append(.init(before: old, target: source(id, path, "New \(i)", provider)))
            }
        }
        try manager.applyPersonalSettingsSources(additions)
        try images.applyPersonalSettingsSources(additions, at: date)
        changes.reverse()
        for provider in [WallpaperProvider.videoLibrary, .staticImageLibrary] {
            let path = root.appendingPathComponent("\(provider.rawValue)-last").path
            let last = source("bulk-last", path, "Appended", provider)
            changes.append(.init(before: nil, target: last))
            changes.append(.init(before: last, target: source("bulk-last", path, "Updated", provider)))
        }
        try manager.applyPersonalSettingsSources(changes)
        try images.applyPersonalSettingsSources(changes, at: date)
        let expected = ids.indices.map { "New \($0)" } + ["Updated"]
        let videosOnDisk = try WallpaperIndexStore.shared.loadWallpapers()
        let imagesOnDisk = try JSONDecoder().decode([SILWallpaper].self, from: Data(contentsOf: images.persistenceURL))
        checks["BulkVideoSourcesRetainByteIdentityAndObserveAppends"] = videosOnDisk.suffix(expected.count).map(\.title) == expected
            && videosOnDisk == manager.videoLibrary.wallpapers
        checks["BulkImageSourcesRetainByteIdentityAndObserveAppends"] = imagesOnDisk.suffix(expected.count).map(\.title) == expected
            && imagesOnDisk == images.wallpapers
        checks.merge(try checkProfileAppendPaths(root: root, manager: manager, images: images, date: date)) { _, latest in latest }
        return checks
    }

    @MainActor static func checkProfileAppendPaths(root: URL, manager: WallpaperManager, images: SILService, date: Date) throws -> [String: Bool] {
        let media = root.appendingPathComponent("append-paths", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let actual = media.appendingPathComponent("same file")
        let alias = media.appendingPathComponent("alias")
        try Data([1]).write(to: actual)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        var checks: [String: Bool] = [:]
        let writes = PersonalSettingsSourceWrites.shared
        for provider in [WallpaperProvider.videoLibrary, .staticImageLibrary] {
            let beforeVideos = manager.videoLibrary.wallpapers, beforeImages = images.wallpapers
            writes.reset()
            func apply(_ patches: [PersonalSettingsSourcePatch]) throws {
                if provider == .videoLibrary { try manager.applyPersonalSettingsSources(patches) }
                else { try images.applyPersonalSettingsSources(patches, at: date) }
            }
            let a = source("path-conflict-first", actual.path, "first append", provider)
            let b = source("path-conflict-alias", alias.path, "alias append", provider)
            let first = PersonalSettingsSourcePatch(before: nil, target: a)
            let collision = PersonalSettingsSourcePatch(before: nil, target: b)
            do {
                try apply([first, collision])
                checks["AppendAliasRejectsWholeBatch-\(provider.rawValue)"] = false
            } catch PersonalSettingsError.sourceChanged {
                checks["AppendAliasRejectsWholeBatch-\(provider.rawValue)"] =
                    writes.counts == (0, 0) && manager.videoLibrary.wallpapers == beforeVideos && images.wallpapers == beforeImages
            }
            // A fresh command must discover the alias's current target; neither
            // the preceding rejection nor the other provider authorizes a path.
            let target = media.appendingPathComponent("other \(provider.rawValue)")
            try Data([2]).write(to: target)
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
            try apply([first, collision])
            let values = provider == .videoLibrary ? manager.personalSettingsSources : images.personalSettingsSources
            checks["FreshAppendProbeKeepsProviderAndRawPaths-\(provider.rawValue)"] =
                Array(values.suffix(2).map(\.path)) == [actual.path, alias.path]
                && writes.counts == (provider == .videoLibrary ? (1, 0) : (0, 1))
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        }
        return checks
    }
}
