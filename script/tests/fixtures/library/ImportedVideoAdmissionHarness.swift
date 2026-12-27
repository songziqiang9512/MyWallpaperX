private func organizationItems(_ receipt: WallpaperSourceImportResult?) -> [WallpaperOrganizationItem]? {
    receipt.map { WallpaperSourceImportResult.summarized([$0], failureLimit: 0).0 }
}

@main enum ImportedVideoAdmissionChecks {
    @MainActor private static func claim(_ manager: WallpaperManager, reference: WallpaperReference) -> ImportedVideoPlaybackAdmission? {
        let snapshot = try! WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 0,
            entries: [.init(reference: reference, runtime: .video, isPlayable: true)])
        guard let proposal = manager.libraryPlaybackSequence.proposeSelection(reference, from: snapshot) else { return nil }
        var result: ImportedVideoPlaybackAdmission?
        _ = manager.dispatchLibraryPlayback(proposal, prepare: { pending in
            result = manager.admitImportedVideoPlayback(reference: reference, libraryPending: pending)
            return result != nil
        })
        return result
    }

    @MainActor private final class FailureObservation {
        var failures = 0
        var newer: ImportedVideoPlaybackAdmission?
        var refreshesAfterCallback = -1
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        PixabayService.downloadDirectory = root
        let firstURL = root.appendingPathComponent("online_1.mp4")
        let secondURL = root.appendingPathComponent("online_2.mp4")
        let oldURL = root.appendingPathComponent("old.mp4")
        for url in [firstURL, secondURL, oldURL] { try Data([1,2,3]).write(to: url) }
        var checks: [String: Bool] = [:]
        let preferencesDomain = ProcessInfo.processInfo.environment["MWX_IMPORT_ADMISSION_DOMAIN"]!
        defer { UserDefaults(suiteName: preferencesDomain)!.removePersistentDomain(forName: preferencesDomain) }

        func setup() -> (WallpaperManager, PixabayService) {
            let manager = WallpaperManager()
            let old = VideoWallpaper(id: "old", title: "Old", path: oldURL.path)
            manager.wallpapers = [old]
            let current = candidate(manager, .video, path: oldURL.path)
            current.show(manager)
            manager.libraryBackingPublished = { [weak manager] in manager?.backingPublications.append($0) }
            let service = PixabayService()
            service.downloadedIDs = [1, 2]
            service.submitImportedVideo = { reference, url, pending, lifetime in
                manager.submitImportedVideo(reference, from: .pixabay, localURL: url, pending: pending, lifetime: lifetime)
            }
            service.requestLibraryPlayback = { reference in
                let snapshot = try! WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 1,
                    entries: [.init(reference: reference, runtime: .video, isPlayable: true)])
                manager.libraryPlaybackDispatcher = { pending in
                    service.setLocalFileAsWallpaper(id: Int(pending.proposal.entry.reference.sourceID)!, libraryPending: pending)
                }
                _ = manager.requestLibraryPlayback(reference: reference, from: snapshot)
            }
            return (manager, service)
        }
        func hold(_ manager: WallpaperManager) -> DispatchSemaphore {
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            manager.importPreparationQueue.async { entered.signal(); release.wait() }
            precondition(entered.wait(timeout: .now() + 3) == .success)
            return release
        }
        func wait(_ condition: @escaping () -> Bool, line: UInt = #line) async {
            let deadline = Date().addingTimeInterval(3)
            while !condition() {
                precondition(Date() < deadline, "Import never reached its expected product state at line \(line)")
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let epoch = manager.playbackIntentEpoch
            for directory in [manager.thumbnailCacheDirectory, manager.staticFrameCacheDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let cacheKey = manager.cacheKey(forNormalizedPath: manager.normalizedPath(firstURL.path))
            let revision = VideoStillFrame.sourceRevision(at: firstURL.path)!
            let thumbnail = manager.thumbnailOutputURL(forKey: cacheKey, revision: revision)
            let slot = manager.staticFrameCacheSlot(forKey: cacheKey)
            try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            let frame = slot.appendingPathComponent(VideoStillFrame.cacheFileName(for: revision))
            try Data("owned cached thumbnail".utf8).write(to: thumbnail)
            try Data("owned cached static frame".utf8).write(to: frame)
            service.downloadedIDs = []
            service.downloadAndSet(item: .init(id: 999))
            checks["downloadOnlyDoesNotAdmitOrPlay"] = service.downloadStarts == 1 && manager.playbackIntentEpoch == epoch
                && manager.playbackSwitch.pending == nil
            service.downloadedIDs = [1]
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.downloadAndSet(item: .init(id: 1))
            let ticket = manager.playbackSwitch.pending!.selection.ticket
            checks["clickAdmitsOriginalVideoTicketBeforeAsyncImport"] = ticket.runtime == .video
                && ticket.epoch == epoch + 1 && WallpaperEngine.shared.videoPreparations == preparations
                && manager.currentWallpaper?.path == oldURL.path
                && manager.backingPublications.isEmpty
            release.signal()
            await wait { WallpaperEngine.shared.videoPreparations == preparations + 1 }
            checks["typedSubmissionImportAndPrepareKeepSameTicket"] = WallpaperEngine.shared.lastPreparedVideoTicket == ticket
                && manager.playbackIntentEpoch == ticket.epoch && manager.playbackSwitch.pending?.selection.ticket == ticket
                && manager.wallpapers.contains(where: { $0.path == firstURL.path })
            checks["successfulImportPublishesExactBackingReceipt"] = manager.backingPublications == [
                WallpaperContentBackingPublication(backingVideoID: manager.pendingWallpaper!.id,
                    publishedReference: .init(provider: .pixabay, sourceID: "1"), proof: .publishedDownload)
            ]
            let imported = manager.wallpapers.first { $0.path == firstURL.path }
            checks["actualCacheLookupReachesImportedAndPreparedWallpaper"] = imported?.thumbnailPath == thumbnail.path
                && imported?.staticFramePath == frame.path && manager.pendingWallpaper?.thumbnailPath == thumbnail.path
                && manager.pendingWallpaper?.staticFramePath == frame.path && WallpaperEngine.shared.lastPreparedVideoTicket == ticket
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.setLocalFileAsWallpaper(id: 1)
            manager.stopCurrentPlayback()
            let stoppedEpoch = manager.playbackIntentEpoch
            release.signal()
            await wait { manager.wallpapers.contains(where: { $0.path == firstURL.path }) }
            checks["stopKeepsSilentImportButNeverResurrectsPlayback"] = WallpaperEngine.shared.videoPreparations == preparations
                && manager.playbackSwitch.pending == nil && manager.currentWallpaper == nil
                && manager.playbackIntentEpoch == stoppedEpoch && !manager.isPlaying
            checks["stopDoesNotDiscardSuccessfulDownloadProvenance"] = manager.backingPublications.count == 1
                && manager.backingPublications[0].backingVideoID == manager.wallpapers.first(where: { $0.path == firstURL.path })?.id
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.setLocalFileAsWallpaper(id: 1)
            _ = manager.beginPlaybackIntent(runtime: .web)
            let newer = manager.playbackSwitch.pending!.selection.ticket
            release.signal()
            await wait { manager.wallpapers.contains(where: { $0.path == firstURL.path }) }
            checks["lateImportCannotCancelOrReplaceNewerWeb"] = WallpaperEngine.shared.videoPreparations == preparations
                && manager.playbackSwitch.pending?.selection.ticket == newer && manager.playbackIntentEpoch == newer.epoch
                && manager.currentWallpaper?.path == oldURL.path
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.setLocalFileAsWallpaper(id: 1)
            try FileManager.default.removeItem(at: firstURL)
            release.signal()
            await wait { manager.playbackSwitch.pending == nil }
            checks["failedImportReturnsPendingAndRetainsHealthyOutput"] = manager.currentWallpaper?.path == oldURL.path
                && manager.playbackSwitch.committed?.ticket.runtime == .video
                && WallpaperEngine.shared.videoPreparations == preparations && manager.unexpectedMissingFallbacks == 0
            try Data([1,2,3]).write(to: firstURL)
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let existing = VideoWallpaper(id: "canonical-backing", title: "Original title", path: firstURL.path,
                                           isFavorite: true, lastUsed: .distantPast, tags: ["Original tag"])
            manager.wallpapers.append(existing)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.setLocalFileAsWallpaper(id: 1)
            let ticket = manager.playbackSwitch.pending!.selection.ticket
            await wait { WallpaperEngine.shared.videoPreparations == preparations + 1 }
            checks["existingBackingKeepsIdentityFavoriteTagsAndSameTicket"] = manager.wallpapers == [manager.wallpapers[0], existing]
                && manager.pendingWallpaper?.id == existing.id && WallpaperEngine.shared.lastPreparedVideoTicket == ticket
                && manager.playbackIntentEpoch == ticket.epoch
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            service.setLocalFileAsWallpaper(id: 1)
            service.setLocalFileAsWallpaper(id: 2)
            let latest = manager.playbackSwitch.pending!.selection.ticket
            release.signal()
            await wait { manager.wallpapers.count == 3 && WallpaperEngine.shared.videoPreparations == preparations + 1 }
            checks["twoQueuedImportsOnlyPrepareLatestOriginalTicket"] = WallpaperEngine.shared.lastPreparedVideoTicket == latest
                && manager.pendingWallpaper?.path == secondURL.path && manager.playbackIntentEpoch == latest.epoch
            checks["uncachedLatestSourceDoesNotBorrowPreviousAssetPaths"] = manager.pendingWallpaper?.thumbnailPath == nil
                && manager.pendingWallpaper?.staticFramePath == nil
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let oldCandidate = candidate(manager, .scene)
            var newer: ImportedVideoPlaybackAdmission?
            var newerDeadline: DispatchWorkItem?
            oldCandidate.onCancel = {
                newer = claim(manager, reference: WallpaperReference(provider: .pixabay, sourceID: "newer"))
                newerDeadline = manager.switchDeadline
                manager.pendingWallpaper = VideoWallpaper(path: secondURL.path)
            }
            let obsolete = claim(manager, reference: WallpaperReference(provider: .steamWorkshop, sourceID: "outer"))
            checks["reentrantCancellationCannotStealTicketOrRevokeNewClaim"] = obsolete == nil && newer != nil
                && manager.playbackSwitch.pending?.selection.ticket == newer?.ticket
                && ImportedVideoAutoplayGate.shared.isCurrent(newer!.autoplayToken)
                && manager.switchDeadline === newerDeadline && manager.switchDeadline?.isCancelled == false
                && manager.pendingWallpaper?.path == secondURL.path
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let oldCandidate = candidate(manager, .scene)
            var newer: ImportedVideoPlaybackAdmission?
            var newerDeadline: DispatchWorkItem?
            oldCandidate.onCancel = {
                newer = claim(manager, reference: WallpaperReference(provider: .pixabay, sourceID: "after-stop"))
                newerDeadline = manager.switchDeadline
                manager.pendingWallpaper = VideoWallpaper(path: secondURL.path)
            }
            manager.stopCurrentPlayback()
            checks["reentrantNewIntentSurvivesOuterStopMirrorsAndDeadline"] = newer != nil
                && manager.playbackSwitch.pending?.selection.ticket == newer?.ticket
                && ImportedVideoAutoplayGate.shared.isCurrent(newer!.autoplayToken)
                && manager.switchDeadline === newerDeadline && manager.switchDeadline?.isCancelled == false
                && manager.pendingWallpaper?.path == secondURL.path
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let oldCandidate = candidate(manager, .scene)
            var newer: ImportedVideoPlaybackAdmission?
            var newerDeadline: DispatchWorkItem?
            oldCandidate.onCancel = {
                newer = claim(manager, reference: WallpaperReference(provider: .pixabay, sourceID: "after-web"))
                newerDeadline = manager.switchDeadline
                manager.pendingWallpaper = VideoWallpaper(path: secondURL.path)
            }
            let obsoleteEpoch = manager.beginPlaybackIntent(runtime: .web)
            checks["outerWebCannotClearNewerVideoPendingOrDeadline"] = newer != nil && newer!.ticket.epoch > obsoleteEpoch
                && manager.playbackSwitch.pending?.selection.ticket == newer?.ticket
                && ImportedVideoAutoplayGate.shared.isCurrent(newer!.autoplayToken)
                && manager.pendingWallpaper?.path == secondURL.path
                && manager.switchDeadline === newerDeadline && manager.switchDeadline?.isCancelled == false
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let oldCandidate = candidate(manager, .scene)
            var newer: ImportedVideoPlaybackAdmission?
            oldCandidate.onCancel = {
                newer = claim(manager, reference: WallpaperReference(provider: .pixabay, sourceID: "after-direct-video"))
            }
            let preparations = WallpaperEngine.shared.videoPreparations
            let reference = WallpaperReference(provider:.videoLibrary,sourceID:"outer-direct-video")
            let source = try WallpaperPlaybackSequence.Snapshot(source:.single(reference),revision:1,
                entries:[.init(reference:reference,runtime:.video,isPlayable:true)])
            manager.libraryPlaybackDispatcher = { pending in
                manager.prepareVideoSwitch(VideoWallpaper(path:firstURL.path),libraryPending:pending)
                return true
            }
            let outer = manager.requestLibraryPlayback(reference:reference,from:source)
            checks["directVideoPreparationCannotBorrowReentrantTicket"] = outer == nil && newer != nil
                && manager.playbackSwitch.pending?.selection.ticket == newer?.ticket
                && ImportedVideoAutoplayGate.shared.isCurrent(newer!.autoplayToken)
                && WallpaperEngine.shared.videoPreparations == preparations
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let failing = claim(manager, reference: WallpaperReference(provider: .steamWorkshop, sourceID: "fails"))!
            var newer: ImportedVideoPlaybackAdmission?
            var newerDeadline: DispatchWorkItem?
            var cancellations = 0
            WallpaperEngine.shared.cancellation = { ticket in
                guard ticket == failing.ticket else { return }
                cancellations += 1
                newer = claim(manager, reference: WallpaperReference(provider: .pixabay, sourceID: "after-failure"))
                newerDeadline = manager.switchDeadline
                manager.pendingWallpaper = VideoWallpaper(path: secondURL.path)
            }
            manager.failImportedVideoPlayback(failing, reason: "Import failed")
            WallpaperEngine.shared.cancellation = nil
            checks["failedEffectCompletesCancelWithoutClearingNewVideoMirrors"] = cancellations == 1 && newer != nil
                && manager.playbackSwitch.cancellations.isEmpty
                && manager.playbackSwitch.pending?.selection.ticket == newer?.ticket
                && manager.pendingWallpaper?.path == secondURL.path
                && manager.switchDeadline === newerDeadline && manager.switchDeadline?.isCancelled == false
                && ImportedVideoAutoplayGate.shared.isCurrent(newer!.autoplayToken)
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let committedTicket = manager.playbackSwitch.committed!.ticket
            let newerSelection = candidate(manager, .scene)
            manager.switchFailed(newerSelection.ticket, reason: "New Scene could not prepare")
            let recovery = NativeEndpoint(committedTicket)
            manager.switchPrepared(committedTicket, endpoint: recovery.endpoint)
            let isOlderRecovery = manager.playbackSwitch.pending?.recovery == true
                && committedTicket.epoch < manager.playbackIntentEpoch
            let observation = FailureObservation()
            let token = NotificationCenter.default.addObserver(forName: .wallpaperSwitchDidFail, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { observation.failures += 1 }
            }
            manager.switchFailed(committedTicket, reason: "Native recovery confirmation failed")
            NotificationCenter.default.removeObserver(token)
            checks["olderCommittedTicketRecoveryStillReportsLegitimateFailure"] = isOlderRecovery && observation.failures == 1
                && manager.playbackSwitch.pending == nil && manager.playbackSwitch.committed?.ticket == committedTicket
                && manager.currentWallpaper?.path == oldURL.path
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let failing = claim(manager, reference: WallpaperReference(provider: .steamWorkshop, sourceID: "notifies"))!
            let observation = FailureObservation()
            let token = NotificationCenter.default.addObserver(forName: .wallpaperSwitchDidFail, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    observation.newer = claim(manager, reference: .init(provider: .pixabay, sourceID: "notification-reentry"))
                    observation.refreshesAfterCallback = manager.timerRefreshAudit
                }
            }
            manager.failImportedVideoPlayback(failing, reason: "Notify before timer policy")
            NotificationCenter.default.removeObserver(token)
            checks["failureNotificationReentryDoesNotApplyOldTimerMirror"] = observation.newer != nil
                && manager.playbackSwitch.pending?.selection.ticket == observation.newer?.ticket
                && observation.refreshesAfterCallback >= 0 && manager.timerRefreshAudit == observation.refreshesAfterCallback
                && manager.switchDeadline?.isCancelled == false
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let actual = WallpaperReference(provider: .pixabay, sourceID: "42")
            let alias = WallpaperReference(provider: .videoLibrary, sourceID: "retained-local-alias")
            let old = claim(manager, reference: alias)!
            let latest = claim(manager, reference: alias)!
            let epoch = manager.playbackIntentEpoch
            let preparations = WallpaperEngine.shared.videoPreparations
            let refused = manager.submitImportedVideo(actual, from: .pixabay, localURL: firstURL,
                pending: old.libraryPending, lifetime: nil)
            let accepted = manager.submitImportedVideo(actual, from: .pixabay, localURL: secondURL,
                pending: latest.libraryPending, lifetime: nil)
            await wait { WallpaperEngine.shared.videoPreparations == preparations + 1 }
            checks["staleSameAliasCannotBorrowNewTicketButLiveAliasKeepsSourceProvenance"] = !refused && accepted
                && manager.playbackIntentEpoch == epoch && WallpaperEngine.shared.lastPreparedVideoTicket == latest.ticket
                && manager.pendingWallpaper?.path == secondURL.path && manager.wallpapers.allSatisfy { $0.path != firstURL.path }
                && manager.backingPublications.map(\.publishedReference) == [actual]
        }
        for admitted in [false, true] {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            let preparations = WallpaperEngine.shared.videoPreparations
            if admitted { service.setLocalFileAsWallpaper(id: 1) }
            else { manager.processImportedVideos(.library([firstURL])) }
            // The real reset owner invalidates this existing index epoch before
            // clearing media. A blocked worker must not cross that boundary.
            manager.wallpaperIndexSaveEpoch &+= 1
            manager.wallpapers.removeAll()
            manager.stopCurrentPlayback()
            let epoch = manager.playbackIntentEpoch
            release.signal()
            await withCheckedContinuation { continuation in
                manager.importPreparationQueue.async { continuation.resume() }
            }
            await drainMainQueue()
            checks[admitted ? "resetRejectsLateAdmittedImportAndReceipt" : "resetRejectsLateNormalImport"] = manager.wallpapers.isEmpty
                && manager.backingPublications.isEmpty && manager.importedAssetRequests.isEmpty
                && manager.playbackIntentEpoch == epoch
                && WallpaperEngine.shared.videoPreparations == preparations && manager.playbackSwitch.pending == nil
        }
        do {
            let (manager, service) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let preparations = WallpaperEngine.shared.videoPreparations
            manager.libraryBackingPublished = { [weak manager] publication in
                guard let manager else { return }
                manager.backingPublications.append(publication)
                manager.wallpaperIndexSaveEpoch &+= 1
                manager.wallpapers.removeAll()
                manager.stopCurrentPlayback()
            }
            service.setLocalFileAsWallpaper(id: 1)
            await wait { manager.backingPublications.count == 1 }
            checks["resetReentryFromBackingPublicationRejectsLateAutoplayAndAssetJobs"] =
                manager.wallpapers.isEmpty && manager.importedAssetRequests.isEmpty
                && WallpaperEngine.shared.videoPreparations == preparations
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            var receipt: WallpaperSourceImportResult?
            let preparations = WallpaperEngine.shared.videoPreparations
            let missing = root.appendingPathComponent("missing-import.mp4")
            manager.processImportedVideos(.library([secondURL, oldURL, missing, secondURL], completion: { receipt = $0 }))
            await wait { receipt != nil }
            checks["explicitImportReceiptPreservesEachInputOutcomeAndStableReference"] = receipt?.items.map(\.disposition) == [.added, .existing, .failed, .existing]
                && receipt?.items[0].organizationItem?.reference == receipt?.items[3].organizationItem?.reference
                && receipt?.items[1].organizationItem?.reference.sourceID == "old"
                && receipt?.items[2].failureMessage == String(localized: "File not found")
                && organizationItems(receipt)?.count == 2
                && WallpaperEngine.shared.videoPreparations == preparations
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            var a: WallpaperSourceImportResult?, b: WallpaperSourceImportResult?
            manager.processImportedVideos(.library([firstURL], completion: { a = $0 }))
            manager.processImportedVideos(.library([secondURL], completion: { b = $0 }))
            release.signal()
            await wait { a != nil && b != nil }
            checks["independentExplicitImportCommandsBothFinishInOriginalSerialQueue"] = organizationItems(a)?.first?.locator.path == firstURL.path
                && organizationItems(b)?.first?.locator.path == secondURL.path && manager.wallpapers.count == 3
                && manager.backingPublications.isEmpty
        }
        do {
            let (manager, _) = setup()
            defer { manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            manager.processImportedVideos(.library([firstURL]))
            manager.processImportedVideos(.library([secondURL]))
            release.signal()
            await withCheckedContinuation { continuation in
                manager.importPreparationQueue.async { continuation.resume() }
            }
            await drainMainQueue()
            checks["libraryImportsWithoutReceiptsDoNotCancelEachOther"] =
                manager.wallpapers.map(\.path) == [oldURL.path, firstURL.path, secondURL.path]
                && manager.importedAssetRequests == [firstURL, secondURL]
        }
        do {
            let manager = WallpaperManager()
            let source = SteamWorkshopServiceForImport(root: root.appendingPathComponent("SteamLibrary", isDirectory: true))
            let fixture = try source.makeRecord()
            let record = fixture.record, lifetime = fixture.identity
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: record.id)
            let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 1,
                entries: [.init(reference: reference, runtime: .video, isPlayable: true)])
            manager.libraryPlaybackDispatcher = { pending in source.setAsWallpaper(record, libraryPending: pending) }
            let existingPaths = manager.wallpapers.map(\.path)
            let existingPreparations = WallpaperEngine.shared.videoPreparations
            let notWired = manager.requestLibraryPlayback(reference: reference, from: snapshot)
            await withCheckedContinuation { continuation in
                manager.importPreparationQueue.async { continuation.resume() }
            }
            await drainMainQueue()
            checks["unwiredSteamCannotEnqueueOrRetainAFile"] = notWired == nil && source.downloadError != nil
                && source.leases.protectedStorageIdentities().isEmpty && manager.wallpapers.map(\.path) == existingPaths
                && WallpaperEngine.shared.videoPreparations == existingPreparations && manager.backingPublications.isEmpty
            source.downloadError = nil
            let connect = source.connect(manager)
            defer { connect(); manager.stopAutoSwitchTimer() }
            let release = hold(manager)
            manager.libraryBackingPublished = { [weak manager] in
                manager?.backingPublications.append($0)
                source.leaseDuringIndexCommit = source.leases.protectedStorageIdentities().contains(lifetime)
            }
            let attempts = WallpaperEngine.shared.videoPreparations
            let ticket = manager.requestLibraryPlayback(reference: reference, from: snapshot)
            checks["steamOwnsExactVersionWithoutStartingSecondIntent"] = ticket != nil
                && manager.playbackSwitch.pending?.selection.ticket == ticket
                && WallpaperEngine.shared.videoPreparations == attempts
                && source.leases.protectedStorageIdentities() == [lifetime]
                && !source.leases.beginReclamation(lifetime)
                && source.lastPendingID == record.id
            manager.stopCurrentPlayback()
            let stopEpoch = manager.playbackIntentEpoch
            checks["steamVersionIsStillPinnedAfterStopWhileImportWorkerWaits"] =
                source.leases.protectedStorageIdentities() == [lifetime]
            release.signal()
            await wait { manager.wallpapers.contains(where: { $0.path == fixture.file.path }) }
            await wait { source.leases.protectedStorageIdentities().isEmpty }
            checks["steamStopKeepsBackingAndReleasesVersionAfterIndexAdopts"] =
                source.leaseDuringIndexCommit && source.leases.beginReclamation(lifetime)
                && manager.backingPublications.count == 1
                && manager.backingPublications.first?.publishedReference == reference
                && WallpaperEngine.shared.videoPreparations == attempts
                && manager.playbackIntentEpoch == stopEpoch && manager.playbackSwitch.pending == nil
            let refused = manager.requestLibraryPlayback(reference: reference, from: snapshot)
            checks["steamRetiredVersionCannotGrantNewImport"] = refused == nil && source.downloadError != nil
                && source.lastPendingID == nil && source.leases.protectedStorageIdentities().isEmpty
            source.leases.reclamationFailed(lifetime)
            source.downloadError = nil
            let warmed = manager.requestLibraryPlayback(reference: reference, from: snapshot)
            await wait { WallpaperEngine.shared.videoPreparations == attempts + 1 }
            await wait { source.leases.protectedStorageIdentities().isEmpty }
            checks["healthySteamRetryReusesCapturedTicketAndOriginalLocalFile"] = warmed != nil
                && WallpaperEngine.shared.lastPreparedVideoTicket == warmed
                && manager.pendingWallpaper?.path == fixture.file.path && source.downloadError == nil
        }
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
}
