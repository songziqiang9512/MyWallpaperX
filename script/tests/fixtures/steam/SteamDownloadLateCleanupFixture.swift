import Foundation

/// Test-only suspension at the real executor's original asynchronous cleanup
/// boundary. The product method still performs the descriptor-bound deletion.
@MainActor final class SteamDownloadCleanupBarrier {
    var heldJobID: String?
    private(set) var enteredJob: SteamDownloadJob?
    private var continuation: CheckedContinuation<Void, Never>?

    func wait(for job: SteamDownloadJob) async {
        guard job.id == heldJobID else { return }
        enteredJob = job
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        heldJobID = nil
        continuation?.resume()
        continuation = nil
    }
}

extension SteamWorkshopService {
    func runUnsavedCancellationFixtureIfNeeded(mode: String, transport: Transport) async throws -> Bool {
        let pausing = mode.hasPrefix("unsaved-pause-")
        guard pausing || mode.hasPrefix("unsaved-cancel-") else { return false }
        let id = "123456", store = downloadJobStore
        transport.hold = true
        var restored = 0
        if pausing { prepareExplicitLibraryRestoration = { _ in { restored += 1 } } }
        downloadWorkshopItem(id: id)
        while !transport.observedPersistedIdentityBeforeAcknowledgement { await Task.yield() }
        let running = store.activeJob(forWorkshopItemId: id)!
        let key = "\(running.id)-\(running.attempt)"
        let url = transport.jobStoreURL!, backup = url.appendingPathExtension("before-cancellation")
        let pointer = downloadMetadataIndexDirectoryURL().appendingPathComponent(id + ".json")
        let originalPointer = try Data(contentsOf: pointer)
        try FileManager.default.moveItem(at: url, to: backup)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let showFeedback = mode == "unsaved-cancel-feedback"
        statusMessage = "original status"
        if pausing { pauseDownload(itemID: id) }
        else { cancelDownloadImmediately(itemID: id, showFeedback: showFeedback) }
        while !transport.commands.contains(where: { $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == key }) {
            await Task.yield()
        }
        if mode == "unsaved-pause-success" { transport.finishHeldSuccess(jobId: key) }
        else { transport.finishHeldCancellation(jobId: key) }
        while !activeDownloadTasks.isEmpty || terminalDownloadCleanupTask != nil { await Task.yield() }
        precondition(!store.lastSaveSucceeded && store.job(id: running.id) == running && store.history.isEmpty)
        precondition(downloadProgressStore.snapshot(for: id) == nil)
        precondition(downloadError?.contains("couldn’t be saved") == true,
                     "physical stop without durable settlement must report the write failure")
        precondition(statusMessage == (pausing || showFeedback ? downloadError : "original status"))
        if pausing {
            pauseDownload(itemID: id) // Still unwritable, not a successful pause.
            precondition(!store.lastSaveSucceeded && store.job(id: running.id) == running)
            precondition(!isDownloadPaused(itemID: id) && !canRequestDownload(id: id) && restored == 0)
            precondition(FileManager.default.fileExists(atPath: running.stagingPath!))
        }
        precondition(downloads.contains { $0.id == id }, "unsettled job must not be retired as cancelled")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: backup, to: url)
        processNextQueuedDownloadIfPossible()
        precondition(activeDownloadTasks.isEmpty && transport.commands.filter { $0["command"] as? String == "startDownload" }.count == 1)
        if pausing && mode != "unsaved-pause-abandon" {
            pauseDownload(itemID: id)
            processNextQueuedDownloadIfPossible()
            let queued = store.job(id: running.id)!
            precondition(queued.state == .queued && queued.attempt == running.attempt && isDownloadPaused(itemID: id))
            precondition(queued.stagingLeaseIdentity == running.stagingLeaseIdentity && restored == 0)
            precondition(activeDownloadTasks.isEmpty && store.history.isEmpty)
            transport.observedPersistedIdentityBeforeAcknowledgement = false
            resumeDownload(itemID: id)
            while !transport.observedPersistedIdentityBeforeAcknowledgement { await Task.yield() }
            let starts = transport.commands.filter { $0["command"] as? String == "startDownload" }
            precondition(starts.count == 2 && store.job(id: running.id)?.attempt == running.attempt + 1)
            let payload = starts.last!["payload"] as! [String: Any]
            precondition(payload["resumeStagingPath"] as? String == running.stagingPath)
            transport.finishHeldSuccess()
            while !activeDownloadTasks.isEmpty { await Task.yield() }
            precondition(store.job(id: running.id)?.state == .completed && restored == 1 && steamJobItemPayloads.isEmpty)
            await steamServiceClient.stop(shutdownTimeout: 0)
            print("EXECUTION PASS: \(mode)")
            return true
        }
        cancelDownloadImmediately(itemID: id, showFeedback: false)
        await terminalDownloadCleanupTask?.value
        precondition(store.job(id: running.id)?.state == .cancelled && steamJobItemPayloads.isEmpty && restored == 0)
        let reloaded = SteamDownloadJobStore(persistenceURL: url)
        precondition(reloaded.history.filter { $0.jobID == running.id }.map(\.outcome) == [.cancelled])
        precondition(!FileManager.default.fileExists(atPath: running.stagingPath!))
        let finalPointer = try Data(contentsOf: pointer)
        precondition(originalPointer == finalPointer, "cancelling must not modify the old publication")
        await steamServiceClient.stop(shutdownTimeout: 0)
        print("EXECUTION PASS: \(mode)")
        return true
    }

    func runLateCleanupFixtureIfNeeded(mode: String, transport: Transport) async throws -> Bool {
        guard mode.hasPrefix("late-cleanup-") else { return false }
        let decided = mode.hasPrefix("late-cleanup-decided-")
        let invalidRecovery = decided || mode == "late-cleanup-pause-integrity"
        let sameAttemptOwner = mode == "late-cleanup-new-attempt" || invalidRecovery
        let changeAccount = mode == "late-cleanup-new-account"
        func wait(_ predicate: () -> Bool) async throws {
            for _ in 0..<100_000 {
                if predicate() { return }
                await Task.yield()
            }
            throw SteamWorkshopLibraryTransaction.Failure(message: "late-cleanup fixture boundary timed out")
        }
        downloadWorkshopItem(id: "123456", pageTitle: "A original")
        try await wait {
            transport.observedPersistedIdentityBeforeAcknowledgement
                && self.downloadJobStore.activeJob(forWorkshopItemId: "123456")?.stagingPath != nil
        }
        let original = downloadJobStore.activeJob(forWorkshopItemId: "123456")!
        let originalKey = "\(original.id)-\(original.attempt)"
        let originalPath = original.stagingPath!
        stagingCleanupBarrier.heldJobID = original.id
        let draining = mode == "late-cleanup-pause-drain"
        let cleanupPause = mode == "late-cleanup-pause-cancel" || invalidRecovery
        let supersededPause = mode == "late-cleanup-cancel-pause"
        if invalidRecovery {
            let code = decided ? String(mode.dropFirst("late-cleanup-decided-".count)) : "integrity"
            transport.finishHeldFailure(jobId: originalKey, code: code, message: "invalid content")
            // Deliver the terminal first, then tap Pause before the executor resumes on the main actor.
            if decided { pauseDownload(itemID: "123456") }
        } else {
            if supersededPause { pauseDownload(itemID: "123456") }
            cancelDownloadImmediately(itemID: "123456", showFeedback: draining)
            try await wait {
                transport.commands.contains { $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == originalKey }
            }
            if draining {
                pauseDownload(itemID: "123456")
                precondition(!isDownloadPaused(itemID: "123456"), "pause must not override an explicit cancellation")
            }
            transport.finishHeldCancellation(jobId: originalKey)
        }
        try await wait { self.stagingCleanupBarrier.enteredJob != nil || self.activeDownloadTasks.isEmpty }
        precondition(stagingCleanupBarrier.enteredJob?.stagingLeaseIdentity == original.stagingLeaseIdentity)
        precondition(FileManager.default.fileExists(atPath: originalPath), "captured lease must still exist while cleanup is held")

        let retryAfterCleanup = cleanupPause || draining || supersededPause
        if retryAfterCleanup {
            let priorStatus = statusMessage
            if cleanupPause { pauseDownload(itemID: "123456") }
            stagingCleanupBarrier.release()
            try await wait { self.activeDownloadTasks.isEmpty && self.terminalDownloadCleanupTask == nil }
            let expected: SteamDownloadJobState = invalidRecovery ? .failed : .cancelled
            precondition(downloadJobStore.job(id: original.id)?.state == expected)
            precondition(!isDownloadPaused(itemID: "123456") && steamJobItemPayloads.isEmpty,
                "late pause cannot strand the next explicit retry in the queue")
            if !invalidRecovery { precondition(statusMessage == (draining ? String(localized: "Download canceled.") : priorStatus)) }
            let reloaded = SteamDownloadJobStore(persistenceURL: transport.jobStoreURL!)
            precondition(reloaded.history.count == 1 && reloaded.activeJobs.isEmpty)
            if invalidRecovery {
                precondition(reloaded.job(id: original.id)?.stagingPath == nil && downloadError != nil)
            }
            precondition(transport.commands.filter { $0["command"] as? String == "startDownload" }.count == 1)
            libraryCopyJobKey = "busy"
        } else if sameAttemptOwner {
            // A legitimate JobStore transition can invalidate an old recovery
            // lease and admit a new attempt while the captured physical cleanup
            // is suspended. The old attempt's terminal history remains durable.
            precondition(downloadJobStore.apply(.recoveryInvalidated, toID: original.id) != nil)
            precondition(downloadJobStore.apply(.failed("old attempt settled externally"), toID: original.id) != nil)
        } else {
            precondition(downloadJobStore.apply(.cancelled, toID: original.id) != nil)
        }
        if changeAccount {
            steamAuth.steamId = "76561198000000001"
            steamServiceClient.accountEpoch &+= 1
        }
        transport.receipt["stagingPath"] = transport.receipt["secondStagingPath"]
        transport.receipt["stagingDevice"] = transport.receipt["secondStagingDevice"]
        transport.receipt["stagingInode"] = transport.receipt["secondStagingInode"]
        transport.receipt["stagingBirthSeconds"] = transport.receipt["secondStagingBirthSeconds"]
        transport.receipt["stagingBirthNanoseconds"] = transport.receipt["secondStagingBirthNanoseconds"]
        transport.receipt["accountSteamId"] = steamAuth.steamId!
        downloadWorkshopItem(id: "123456", pageTitle: "B replacement")
        if retryAfterCleanup {
            precondition(downloadJobStore.activeJob(forWorkshopItemId: "123456")?.state == .queued)
            libraryCopyJobKey = nil
            processNextQueuedDownloadIfPossible()
            precondition(activeDownloadTasks.count == 1 && !isDownloadPaused(itemID: "123456"))
        }
        try await wait {
            guard let current = self.downloadJobStore.activeJob(forWorkshopItemId: "123456") else { return false }
            return current.stagingPath == transport.receipt["stagingPath"] as? String
                && self.activeDownloadJobKeysByItemID["123456"] != originalKey
        }
        let replacement = downloadJobStore.activeJob(forWorkshopItemId: "123456")!
        let replacementKey = "\(replacement.id)-\(replacement.attempt)"
        precondition(replacementKey != originalKey && replacement.state == .running)
        if invalidRecovery {
            let start = transport.commands.first { $0["command"] as? String == "startDownload" && $0["jobId"] as? String == replacementKey }
            let payload = start?["payload"] as! [String: Any]
            precondition(payload["resumeStagingPath"] == nil, "an explicit retry must not reuse rejected staging")
        }
        precondition(sameAttemptOwner ? replacement.id == original.id && replacement.attempt > original.attempt : replacement.id != original.id)
        let before = downloads.first { $0.id == "123456" }!
        let progressBefore = downloadProgressStore.snapshot(for: "123456")
        let reloadsBefore = reloads
        statusMessage = "B current status"
        downloadError = "B current diagnostic"
        if !retryAfterCleanup {
            stagingCleanupBarrier.release()
            try await wait { self.activeDownloadTasks[originalKey] == nil }
        }
        let after = downloads.first { $0.id == "123456" }
        precondition(after?.title == before.title && after?.status == before.status && after?.sizeText == before.sizeText,
            "old cleanup may not remove or overwrite the replacement row")
        precondition(statusMessage == "B current status" && downloadError == "B current diagnostic" && reloads == reloadsBefore)
        precondition(activeDownloadJobKeysByItemID["123456"] == replacementKey && activeDownloadTasks[replacementKey] != nil)
        precondition(downloadProgressStore.snapshot(for: "123456") == progressBefore)
        let stillCurrent = downloadJobStore.job(id: replacement.id)!
        precondition(stillCurrent.state == .running && stillCurrent.attempt == replacement.attempt
            && stillCurrent.stagingPath == replacement.stagingPath && stillCurrent.stagingLeaseIdentity == replacement.stagingLeaseIdentity,
            "old terminal/recoveryInvalidated writes may not settle the replacement attempt")
        precondition(!FileManager.default.fileExists(atPath: originalPath), "original captured lease still needs physical cleanup")
        precondition(FileManager.default.fileExists(atPath: replacement.stagingPath!), "replacement lease must remain intact")
        let oldOutcome: SteamDownloadHistoryOutcome = sameAttemptOwner ? .failed : .cancelled
        precondition(downloadJobStore.history.contains { $0.jobID == original.id && $0.attempt == original.attempt && $0.outcome == oldOutcome },
            "stale UI receipts do not roll back the old attempt's durable settlement")
        if !sameAttemptOwner { precondition(downloadJobStore.job(id: original.id)?.state == .cancelled) }

        if retryAfterCleanup { pauseDownload(itemID: "123456") }
        else { cancelDownloadImmediately(itemID: "123456", showFeedback: false) }
        try await wait {
            transport.commands.contains { $0["command"] as? String == "cancelDownload" && $0["jobId"] as? String == replacementKey }
        }
        transport.finishHeldCancellation(jobId: replacementKey)
        try await wait { self.activeDownloadTasks.isEmpty && self.terminalDownloadCleanupTask == nil }
        if retryAfterCleanup {
            precondition(isDownloadPaused(itemID: "123456") && downloadJobStore.job(id: replacement.id)?.state == .queued)
            precondition(FileManager.default.fileExists(atPath: replacement.stagingPath!))
        }
        await steamServiceClient.stop(shutdownTimeout: 0)
        print("EXECUTION PASS: \(mode)")
        return true
    }
}
