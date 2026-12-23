import Foundation
import AppKit

extension SteamWorkshopService {
    func requestDownloadForBrowserItem(_ item: SteamWorkshopBrowserItem) {
        downloadWorkshopItem(id: item.id, pageTitle: item.title, item: item)
    }

    func requestMissingDependencyDownload(for record: SteamWorkshopDownloadRecord) {
        guard record.isStartupSnapshot != true || hasCompletedInstalledLibraryLoad,
              let rawItemID = record.requiredDependencyID else { return }

        let itemID = rawItemID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidWorkshopItemID(itemID), itemID != record.id else {
            let message = String(localized: "`\(record.title)` declares an invalid dependency ID and can’t be downloaded.")
            downloadError = message
            statusMessage = message
            return
        }

        downloadWorkshopItem(
            id: itemID,
            pageTitle: browserItemForDownload(id: itemID)?.title
        )
    }

    func downloadWorkshopItem(id: String, pageTitle: String? = nil, item: SteamWorkshopBrowserItem? = nil) {
        guard !removingDownloadIDs.contains(id) else {
            statusMessage = String(localized: "This wallpaper is being deleted. Try again later.")
            return
        }
        guard downloadAdmissionAccount() != nil else { return }
        let title = pageTitle ?? "Workshop #\(id)"
        let requestItem = item ?? browserItemForDownload(id: id)

        guard canRequestDownload(id: id) else {
            // SK4.1：目标仍在 queued 且执行器空闲（如重启恢复的任务）时，
            // 本次点击直接推活出队，而不是让任务永远不可见地滞留。
            if downloadJobStore.activeJob(forWorkshopItemId: id)?.state == .queued {
                processNextQueuedDownloadIfPossible()
            }
            if !activeDownloadItemIDs.contains(id) {
                statusMessage = String(localized: "\(title) already has an active download.")
            }
            return
        }
        let request = SteamWorkshopPendingDownloadRequest(id: id, pageTitle: pageTitle, item: requestItem,
            libraryRestoration: prepareExplicitLibraryRestoration?(.init(provider: .steamWorkshop, sourceID: id)))

        guard !isDownloadWorkflowBusy else {
            enqueueDownloadRequest(request)
            return
        }

        // SK4.1：执行器空闲但同账号还有更早的 queued 意图（持久化恢复场景）
        // 时先按 FIFO 出队，本次点击排在被出队任务之后——持久化队列不能被
        // 新点击永久饿死。
        processNextQueuedDownloadIfPossible()
        if activeDownloadTasks.count >= maximumConcurrentDownloads {
            enqueueDownloadRequest(request)
            return
        }
        startDownloadRequest(request)
    }

    /// 同步准入必须发生在 JobStore、瞬态卡片及执行器副作用之前。
    /// 只读新账号 owner，不读旧密码/网页登录，也不触发恢复或登录 UI。
    private func downloadAdmissionAccount() -> String? {
        guard steamAuth.isOnline, let account = steamAuth.steamId, !account.isEmpty else {
            presentSteamLoginForUserAction(context: String(localized: "Downloads"))
            return nil
        }
        return account
    }

    func canRequestDownload(id: String) -> Bool {
        downloadProgressStore.snapshot(for: id)?.phase != .saving && !isQueuedDownloadRequest(id: id)
    }

    func isValidWorkshopItemID(_ itemID: String) -> Bool {
        itemID.count >= 6
            && itemID.unicodeScalars.allSatisfy { scalar in
                scalar.value >= 48 && scalar.value <= 57
            }
    }

    /// SK4.1：执行器占用/认证忙碌判定。queued 任务不算忙碌——持久化队列
    /// 的排空只走 processNextQueuedDownloadIfPossible（含上面 downloadWorkshopItem
    /// 的 FIFO 推活），否则重启恢复的 queued 任务会永久堵死新下载。
    private var isDownloadWorkflowBusy: Bool {
        activeDownloadTasks.count >= maximumConcurrentDownloads
            || libraryCopyJobKey != nil
    }

    func startDownloadRequest(_ request: SteamWorkshopPendingDownloadRequest) {
        guard let account = downloadAdmissionAccount() else { return }
        let job: SteamDownloadJob
        if let active = downloadJobStore.activeJob(forWorkshopItemId: request.id) {
            guard active.accountSteamId == account else { return }
            if active.state == .queued {
                guard let started = downloadJobStore.apply(.started, toID: active.id) else { return }
                job = started
            } else {
                guard active.state == .running else { return }
                job = active
            }
        } else if let failed = downloadJobStore.failedJob(
            forWorkshopItemId: request.id,
            accountSteamId: account
        ) {
            // Explicit retry keeps one logical job and advances its attempt. A
            // different account can never adopt the failed intent.
            let event: SteamDownloadJobEvent = failed.stagingPath != nil
                && failed.stagingManifestId != nil
                && failed.stagingLeaseIdentity?.isComplete == true
                ? .resumed : .started
            guard let retried = downloadJobStore.apply(event, toID: failed.id) else {
                statusMessage = String(localized: "The download retry task couldn’t be saved, so the download didn’t start.")
                return
            }
            job = retried
        } else {
            // SK4.1：直接点击与出队续跑共用同一入队/启动语义——
            // 已在队列/执行中的任务不会被重复入队或二次 started。
            let (enqueued, _) = downloadJobStore.enqueue(
                workshopItemId: request.id,
                title: request.pageTitle ?? "Workshop #\(request.id)",
                accountSteamId: account
            )
            guard downloadJobStore.lastSaveSucceeded else {
                statusMessage = String(localized: "The download task couldn’t be saved, so the download didn’t start.")
                return
            }
            guard enqueued.accountSteamId == account else { return }
            if enqueued.state == .queued {
                guard let started = downloadJobStore.apply(.started, toID: enqueued.id) else { return }
                job = started
            } else {
                job = enqueued
            }
        }
        guard job.accountSteamId == account else { return }
        guard downloadJobStore.lastSaveSucceeded else {
            statusMessage = String(localized: "The download task couldn’t be saved, so the download didn’t start.")
            return
        }
        beginDownloadWorkflow(request)
    }

    private func beginDownloadWorkflow(_ request: SteamWorkshopPendingDownloadRequest) {
        guard activeDownloadTasks.count < maximumConcurrentDownloads,
              let job = downloadJobStore.activeJob(forWorkshopItemId: request.id), job.state == .running,
              downloadJobStore.lastSaveSucceeded else { return }
        let epoch = steamServiceClient.accountEpoch
        let key = "\(job.id)-\(job.attempt)"
        downloadProgressStore.begin(itemID: request.id, jobKey: key, attempt: job.attempt)
        activeDownloadItemIDs.insert(request.id)
        activeDownloadJobKeysByItemID[request.id] = key
        statusMessage = String(localized: "Downloading \(job.title) via Steam…")
        upsertTransientRecord(id: request.id, title: job.title, status: .downloading,
                              accountSteamID: job.accountSteamId, sizeText: downloadStatusSizeText(for: request.id))
        let observer = steamServiceClient.addEventObserver { [weak self] frame in
            guard let self, self.activeDownloadJobKeysByItemID[request.id] == key,
                  self.steamServiceClient.accountEpoch == epoch,
                  frame.event == "downloadProgress", frame.jobId == key else { return }
            guard frame.accountEpoch == epoch else {
                self.activeDownloadTasks[key]?.cancel()
                return
            }
            let stage = frame.root["stage"]?.stringValue ?? ""
            if let path = frame.root["stagingPath"]?.stringValue,
               let manifestId = frame.root["manifestId"]?.stringValue {
                guard let deviceText = frame.root["stagingDevice"]?.stringValue,
                      let device = UInt64(deviceText),
                      let inodeText = frame.root["stagingInode"]?.stringValue,
                      let inode = UInt64(inodeText), inode > 0,
                      let birthSecondsText = frame.root["stagingBirthSeconds"]?.stringValue,
                      let birthSeconds = Int64(birthSecondsText), birthSeconds > 0,
                      let birthNanosecondsText = frame.root["stagingBirthNanoseconds"]?.stringValue,
                      let birthNanoseconds = Int64(birthNanosecondsText),
                      (0..<1_000_000_000).contains(birthNanoseconds),
                      let stagingURL = SteamWorkshopStagedReceipt.validatedStagingURL(
                    path: path,
                    stagingRoot: self.steamDownloadStagingRootURL.path
                      ), let current = self.downloadJobStore.job(id: job.id) else {
                    self.activeDownloadTasks[key]?.cancel()
                    return
                }
                let helperIdentity = SteamWorkshopStagingLeaseIdentity(
                    device: device,
                    inode: inode,
                    birthSeconds: birthSeconds,
                    birthNanoseconds: birthNanoseconds
                )
                guard let localIdentity = try? SteamWorkshopLibraryTransaction.stagingLeaseIdentity(
                    stagingURL: stagingURL,
                    stagingRoot: self.steamDownloadStagingRootURL
                ), localIdentity == helperIdentity else {
                    self.activeDownloadTasks[key]?.cancel()
                    return
                }
                if current.stagingPath != stagingURL.path
                    || current.stagingManifestId != manifestId
                    || current.stagingLeaseIdentity != helperIdentity {
                    guard self.downloadJobStore.apply(
                        .stagingAllocated(
                            path: stagingURL.path,
                            manifestId: manifestId,
                            leaseIdentity: helperIdentity
                        ),
                        toID: job.id
                    ) != nil else {
                        self.activeDownloadTasks[key]?.cancel()
                        return
                    }
                }
                if stage == "allocated" {
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.activeDownloadJobKeysByItemID[request.id] == key,
                              self.steamServiceClient.accountEpoch == epoch,
                              self.downloadStopByJobKey[key]?.cancellationFeedback == nil,
                              let current = self.downloadJobStore.job(id: job.id),
                              current.isActive, current.attempt == job.attempt else { return }
                        do {
                            try await self.steamWorkshopQueryClient.acknowledgeStagedDownload(
                                jobId: key,
                                stagingPath: stagingURL.path,
                                manifestId: manifestId,
                                stagingLeaseIdentity: helperIdentity
                            )
                        } catch {
                            self.activeDownloadTasks[key]?.cancel()
                        }
                    }
                }
            }
            // Progress remains item scoped and never enters the service-wide
            // ObservableObject stream. A helper event never establishes success.
            if let sequence = frame.sequence {
                _ = self.downloadProgressStore.receiveHelperEvent(
                    itemID: request.id,
                    jobKey: key,
                    attempt: job.attempt,
                    sequence: sequence,
                    stage: stage,
                    totalBytes: frame.root["totalBytes"]?.intValue.map(Int64.init),
                    verifiedBytes: frame.root["verifiedBytes"]?.intValue.map(Int64.init)
                )
            }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.steamServiceClient.removeEventObserver(observer)
                self.activeDownloadTasks[key] = nil
                self.downloadStopByJobKey.removeValue(forKey: key)
                if self.libraryCopyJobKey == key {
                    self.libraryCopyJobKey = nil
                    for waiter in self.libraryCopyWaiters.values { waiter.finish() }
                }
                if self.activeDownloadJobKeysByItemID[request.id] == key {
                    self.activeDownloadJobKeysByItemID[request.id] = nil
                    self.activeDownloadItemIDs.remove(request.id)
                }
                self.scheduleTerminalDownloadCleanup()
                self.processNextQueuedDownloadIfPossible()
            }
            @MainActor func checkCurrent() throws {
                try Task.checkCancellation()
                guard self.activeDownloadJobKeysByItemID[request.id] == key,
                      self.steamServiceClient.accountEpoch == epoch,
                      self.steamAuth.steamId == job.accountSteamId,
                      let current = self.downloadJobStore.job(id: job.id), current.isActive,
                      current.attempt == job.attempt else { throw CancellationError() }
            }
            do {
                try checkCurrent()
                let staging = self.steamDownloadStagingRootURL
                let allocation = Task.detached(priority: .utility) {
                    _ = try SteamWorkshopLibraryTransaction.absoluteDirectory(staging, create: true)
                }
                _ = try await withTaskCancellationHandler { try await allocation.value } onCancel: { allocation.cancel() }
                try checkCurrent()
                var resumePath = job.stagingPath
                var resumeManifestId = job.stagingManifestId
                var resumeIdentity = job.stagingLeaseIdentity
                if resumePath != nil || resumeManifestId != nil || resumeIdentity != nil {
                    let persistedIdentityIsCurrent: Bool
                    if let path = resumePath,
                       resumeManifestId != nil,
                       let expectedIdentity = resumeIdentity, expectedIdentity.isComplete,
                       let stagingURL = SteamWorkshopStagedReceipt.validatedStagingURL(
                        path: path,
                        stagingRoot: staging.path
                       ) {
                        persistedIdentityIsCurrent = (try? SteamWorkshopLibraryTransaction.stagingLeaseIdentity(
                            stagingURL: stagingURL,
                            stagingRoot: staging
                        )) == expectedIdentity
                    } else {
                        persistedIdentityIsCurrent = false
                    }
                    if !persistedIdentityIsCurrent {
                        guard self.downloadJobStore.apply(.recoveryInvalidated, toID: job.id) != nil else {
                            throw SteamWorkshopLibraryTransaction.Failure(
                                message: String(localized: "Couldn’t save the invalidated download staging identity. The download wasn’t started.")
                            )
                        }
                        resumePath = nil
                        resumeManifestId = nil
                        resumeIdentity = nil
                    }
                }
                let receipt = try await self.steamWorkshopQueryClient.startStagedDownload(
                    jobId: key,
                    workshopId: request.id,
                    accountSteamId: job.accountSteamId,
                    stagingRoot: staging.path,
                    resumeStagingPath: resumePath,
                    resumeManifestId: resumeManifestId,
                    resumeStagingLeaseIdentity: resumeIdentity
                )
                try checkCurrent()
                guard let helperIdentity = receipt.stagingLeaseIdentity,
                      let allocatedIdentity = self.downloadJobStore.job(id: job.id)?.stagingLeaseIdentity,
                      helperIdentity == allocatedIdentity else {
                    throw SteamWorkshopLibraryTransaction.Failure(
                        message: String(localized: "The download staging identity wasn’t persisted before writing content, so adopting the final path was refused.")
                    )
                }
                let localIdentity = try SteamWorkshopLibraryTransaction.stagingLeaseIdentity(
                    stagingURL: receipt.stagingURL,
                    stagingRoot: staging
                )
                guard localIdentity == helperIdentity else {
                    throw SteamWorkshopLibraryTransaction.Failure(
                        message: String(localized: "The download staging directory was replaced after the helper finished.")
                    )
                }
                guard self.downloadJobStore.apply(.staged(receipt), toID: job.id) != nil else {
                    throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "Couldn’t save the download receipt. Nothing was imported."))
                }
                self.downloadProgressStore.markSaving(itemID: request.id, jobKey: key)
                try await self.claimLibraryCopy(jobKey: key)
                try checkCurrent()
                let library = self.steamDownloadLibraryRootURL
                let preparation = Task.detached(priority: .utility) {
                    try Task.checkCancellation()
                    let available = try SteamWorkshopLibraryTransaction.availableDiskBytes(at: library)
                    guard SteamWorkshopLibraryTransaction.hasDiskSpaceForCopy(
                        required: Int64(receipt.verifiedBytes), available: available
                    ) else {
                        throw SteamWorkshopLibraryTransaction.Failure(
                            message: String(localized: "Not enough disk space. The download staging data has been kept; free up space and try again.")
                        )
                    }
                    return try SteamWorkshopLibraryTransaction.prepare(receipt: receipt, attempt: job.attempt, libraryRoot: library)
                }
                let commit = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
                try checkCurrent()
                guard self.downloadJobStore.apply(.committing(try SteamWorkshopLibraryTransaction.canonicalCommit(commit)), toID: job.id) != nil else {
                    throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "Couldn’t save the import transaction. The previous version is unchanged."))
                }
                // No suspension between the final identity check and the metadata rename.
                try checkCurrent()
                let published = try self.publishDownloadedVersion(request, commit: commit, libraryRoot: library)
                let publishedGeneration = self.installedLibraryScanGeneration
                // Seal the committed job before the background projection can yield to sign-out or deletion.
                let recorded = self.downloadJobStore.apply(.completed, toID: job.id) != nil
                request.libraryRestoration?()
                let installed = await self.preparePublishedDownloadRecord(published, verifiedBytes: Int64(receipt.verifiedBytes))
                // A cancelled transfer can still own an already-published local version.
                await Task { @MainActor [self] in
                    defer { self.downloadProgressStore.clear(itemID: request.id, jobKey: key) }
                    guard self.steamDownloadLibraryRootURL == library else { return }
                    let stillPublished = !self.removingDownloadIDs.contains(request.id)
                        && (self.installedLibraryScanGeneration == publishedGeneration
                            || (try? self.loadManagedDownloadSnapshots(requireComplete: false, matchingItemID: request.id)[request.id]?.commit) == published.commit)
                    if let installed, stillPublished { self.upsertInstalledDownloadRecord(installed) }
                    DispatchQueue.main.async { [weak self] in self?.reloadInstalledItems() }
                    guard self.activeDownloadJobKeysByItemID[request.id] == key else { return }
                    self.removeTransientRecord(id: request.id)
                    guard stillPublished, self.steamServiceClient.accountEpoch == epoch else { return }
                    self.statusMessage = recorded ? String(localized: "Finished downloading \(job.title)")
                        : String(localized: "The content was added to the library, but the task record couldn’t be saved; it will be reconciled at the next launch.")
                    if recorded, commit.contentType == "scene" {
                        NotificationCenter.default.post(name: .steamWorkshopSceneDownloadCompleted, object: nil)
                    }
                }.value
                // Publish UI while the account/attempt check is still current.
                // Cleanup can suspend; it must not project an old account afterwards.
                if recorded { await self.cleanupTerminalDownload(job.id) }
            } catch {
                guard self.activeDownloadJobKeysByItemID[request.id] == key else { return }
                let stop = self.downloadStopByJobKey[key]
                let invalidRecovery: Bool = {
                    guard case let .helperError(code, _) = error as? SteamServiceClient.RequestError else {
                        return false
                    }
                    return code == "integrity" || code == "unsupportedContent" || code == "protocolMismatch"
                }()
                // A helper rejection can already be in flight when Pause is clicked. Never queue an invalid lease.
                if case .pause = stop, !invalidRecovery, let owner = self.downloadJobStore.job(id: job.id),
                   owner.attempt == job.attempt, owner.accountSteamId == job.accountSteamId,
                   owner.state == .running,
                   self.settlePause(request, job: owner, epoch: epoch, after: error) {
                    return
                }
                var terminalError: Error = error
                let cancellationShowsFeedback = stop?.cancellationFeedback ?? true
                let wasDurablyCancelled = self.downloadJobStore.job(id: job.id)?.state == .cancelled
                var cancellationCleanupFailed = false
                var cancelled = error is CancellationError
                    || stop?.cancellationFeedback != nil
                    || (error as? SteamServiceClient.RequestError) == .cancelled
                if cancelled || invalidRecovery,
                   let cleanupJob = self.downloadJobStore.job(id: job.id),
                   cleanupJob.stagingPath != nil {
                    // The helper has stopped, but JobStore can still say running until cleanup returns.
                    if stop == nil { self.downloadStopByJobKey[key] = .settling }
                    do {
                        try await self.removeOwnedDownloadStaging(cleanupJob)
                        if invalidRecovery, self.downloadJobStore.job(id: job.id)?.attempt == job.attempt {
                            _ = self.downloadJobStore.apply(.recoveryInvalidated, toID: job.id)
                        }
                    } catch {
                        terminalError = SteamWorkshopLibraryTransaction.Failure(
                            message: String(localized: "The download stopped, but the staging directory can’t be cleaned up safely: \(error.localizedDescription)")
                        )
                        if wasDurablyCancelled {
                            cancellationCleanupFailed = true
                        } else {
                            cancelled = false
                        }
                    }
                }
                // Physical cleanup belongs to the captured lease even after
                // a new request is admitted. Its late result must not settle a
                // newer attempt or project into another account's current row.
                guard self.downloadJobStore.job(id: job.id)?.attempt == job.attempt else { return }
                let failureMessage = self.downloadFailureMessage(terminalError)
                let settled = self.downloadJobStore.apply(
                    cancelled ? .cancelled : .failed(failureMessage),
                    toID: job.id
                ) != nil
                guard self.activeDownloadJobKeysByItemID[request.id] == key,
                      self.steamServiceClient.accountEpoch == epoch,
                      self.steamAuth.steamId == job.accountSteamId else { return }
                if cancelled {
                    guard settled || self.downloadJobStore.job(id: job.id)?.state == .cancelled else {
                        let diagnostic = String(localized: "The cancellation queue couldn’t be saved. Task execution has stopped; check the disk and try again.")
                        self.downloadProgressStore.clear(itemID: request.id, jobKey: key)
                        self.downloadError = diagnostic
                        if cancellationShowsFeedback { self.statusMessage = diagnostic }
                        return
                    }
                    self.removeTransientRecord(id: request.id)
                    self.downloadProgressStore.clear(itemID: request.id, jobKey: key)
                    if cancellationCleanupFailed {
                        self.downloadError = failureMessage
                    }
                } else {
                    self.upsertTransientRecord(
                        id: request.id,
                        title: job.title,
                        status: .failed(failureMessage),
                        accountSteamID: job.accountSteamId,
                        sizeText: self.downloadStatusSizeText(for: request.id)
                    )
                    self.downloadError = failureMessage
                    self.downloadProgressStore.fail(itemID: request.id, jobKey: key, message: failureMessage)
                }
                self.reloadInstalledItems()
                if cancelled {
                    if cancellationShowsFeedback { self.statusMessage = String(localized: "Download canceled.") }
                } else {
                    self.statusMessage = failureMessage
                }
            }
        }
        activeDownloadTasks[key] = task
    }

    private func removeOwnedDownloadStaging(_ job: SteamDownloadJob) async throws {
        let stagingRoot = steamDownloadStagingRootURL
        guard let path = job.stagingPath,
              let leaseIdentity = job.stagingLeaseIdentity,
              leaseIdentity.isComplete else {
            throw SteamWorkshopLibraryTransaction.Failure(
                message: String(localized: "The download staging area has no stable identity, so path-based cleanup was refused.")
            )
        }
        guard let stagingURL = SteamWorkshopStagedReceipt.validatedStagingURL(
            path: path,
            stagingRoot: stagingRoot.path
        ) else {
            throw SteamWorkshopLibraryTransaction.Failure(message: String(localized: "The download staging identity is invalid."))
        }
        try await Task.detached(priority: .utility) {
            try SteamWorkshopLibraryTransaction.removeStagingLease(
                stagingURL: stagingURL,
                stagingRoot: stagingRoot,
                expectedIdentity: leaseIdentity
            )
        }.value
    }

    /// Terminal cleanup is durable and independent of login. A published ready
    /// pointer is never rolled back because deleting its staging lease failed.
    @discardableResult
    private func cleanupTerminalDownload(_ jobID: String) async -> Bool {
        guard let job = downloadJobStore.job(id: jobID),
              job.state == .completed || job.state == .cancelled else { return false }
        do {
            if job.stagingPath != nil { try await removeOwnedDownloadStaging(job) }
            return downloadJobStore.apply(.resourcesReleased, toID: jobID) != nil
        } catch {
            downloadError = String(localized: "The content state was saved, but cleaning up the download staging area failed. It will be retried later: \(error.localizedDescription)")
            return false
        }
    }

    func scheduleTerminalDownloadCleanup() {
        guard terminalDownloadCleanupTask == nil else { return }
        terminalDownloadCleanupTask = Task { [weak self] in
            guard let self else { return }
            // Drain terminals arriving while filesystem work suspends this actor.
            // A failed deletion is attempted only once per drain, avoiding a spin.
            var attempted: Set<String> = []
            while let job = self.downloadJobStore.jobs.first(where: {
                ($0.state == .completed || $0.state == .cancelled)
                    && ($0.stagingPath != nil || $0.preparedCommit != nil)
                    && !attempted.contains($0.id)
                    && self.activeDownloadJobKeysByItemID[$0.workshopItemId] != "\($0.id)-\($0.attempt)"
            }) {
                attempted.insert(job.id)
                await self.cleanupTerminalDownload(job.id)
            }
            self.terminalDownloadCleanupTask = nil
        }
    }

    @discardableResult
    func discardFailedDownload(jobID: String) -> Bool {
        guard let job = downloadJobStore.job(id: jobID), job.state == .failed,
              job.accountSteamId == steamAuth.steamId else { return false }
        // Old releases could persist duplicate failed intents for the same item.
        // Abandon all matching failures so an older record cannot reappear.
        let failures = downloadJobStore.jobs.filter {
            $0.state == .failed && $0.workshopItemId == job.workshopItemId
                && $0.accountSteamId == job.accountSteamId
        }
        for failure in failures {
            guard downloadJobStore.cancel(id: failure.id) != nil else {
                downloadError = String(localized: "Couldn’t save the abandoned download task. Try again.")
                scheduleTerminalDownloadCleanup()
                return false
            }
            downloadProgressStore.clear(itemID: failure.workshopItemId, jobKey: "\(failure.id)-\(failure.attempt)")
        }
        removeTransientRecord(id: job.workshopItemId)
        scheduleTerminalDownloadCleanup()
        return true
    }

    private func claimLibraryCopy(jobKey: String) async throws {
        // Each copy measures the volume after the preceding copy has finished writing.
        while libraryCopyJobKey != nil {
            // Registration and release share MainActor. Cancellation ends only this wait.
            let release = AsyncStream<Void>.makeStream()
            libraryCopyWaiters[jobKey] = release.continuation
            var waiter = release.stream.makeAsyncIterator()
            _ = await waiter.next()
            libraryCopyWaiters[jobKey] = nil
            try Task.checkCancellation()
        }
        libraryCopyJobKey = jobKey
    }

    private func downloadFailureMessage(_ error: Error) -> String {
        if case let .helperError(code, _) = error as? SteamServiceClient.RequestError,
           code == "diskFull" {
            return String(localized: "Not enough disk space. The download staging data has been kept; free up space and try again.")
        }
        return error.localizedDescription
    }

    func cancelDownload(itemID: String) {
        guard let job = currentAccountDownloadJob(for: itemID) else { return }
        cancelDownloadImmediately(itemID: itemID, showFeedback: true, expectedJob: job)
    }

    /// 用户暂停：helper 侧复用 CancelDownload 收口在途传输；staging 与已下载
    /// 字节保留，任务回 queued。恢复走 resumeDownload → 既有出队路径。
    func pauseDownload(itemID: String) {
        guard let job = currentAccountDownloadJob(for: itemID), job.state == .running else { return }
        let key = "\(job.id)-\(job.attempt)"
        if activeDownloadJobKeysByItemID[itemID] == nil {
            // A failed pause write leaves a stopped, still-running record. Retry the write only.
            guard let request = steamJobItemPayloads[itemID], request.unsavedPauseKey == key else { return }
            _ = settlePause(request, job: job, epoch: steamServiceClient.accountEpoch)
            return
        }
        guard activeDownloadJobKeysByItemID[itemID] == key,
              let task = activeDownloadTasks[key], !task.isCancelled, downloadStopByJobKey[key] == nil else { return }
        downloadStopByJobKey[key] = .pause
        task.cancel()
        statusMessage = String(localized: "Pausing \(job.title)…")
    }

    private func settlePause(
        _ request: SteamWorkshopPendingDownloadRequest, job: SteamDownloadJob, epoch: Int, after error: Error? = nil
    ) -> Bool {
        let saved = downloadJobStore.apply(.paused, toID: job.id) != nil
        // Only a physical pause can leave a retryable write. Preserve the original
        // failure and cleanup policy for integrity errors and other helper failures.
        if !saved, let error, !(error is CancellationError) {
            switch error as? SteamServiceClient.RequestError {
            case .cancelled, .helperError("cancelled", _): break
            default: return false
            }
        }
        let key = "\(job.id)-\(job.attempt)"
        var pending = request
        pending.unsavedPauseKey = saved ? nil : key
        steamJobItemPayloads[request.id] = pending
        if saved { pausedDownloadItemIDs.insert(request.id) }
        downloadProgressStore.clear(itemID: request.id, jobKey: key)
        guard steamServiceClient.accountEpoch == epoch, steamAuth.steamId == job.accountSteamId else { return true }
        guard saved else {
            let message = String(localized: "The download task couldn’t be saved, so it wasn’t queued.")
            statusMessage = message
            downloadError = message
            return true
        }
        upsertTransientRecord(id: request.id, title: job.title, status: .queued, accountSteamID: job.accountSteamId,
                              sizeText: downloadStatusSizeText(for: request.id))
        statusMessage = String(localized: "Paused \(job.title); you can resume later.")
        return true
    }

    /// 用户恢复：移出暂停集合并推活既有出队路径；下载槽位忙时任务保持
    /// queued，队首（原序）在下一个空槽自动续跑。旧 Task 未退出时拒绝提前恢复。
    func resumeDownload(itemID: String) {
        guard activeDownloadJobKeysByItemID[itemID] == nil,
              pausedDownloadItemIDs.remove(itemID) != nil else { return }
        processNextQueuedDownloadIfPossible()
    }

    func isDownloadPaused(itemID: String) -> Bool {
        pausedDownloadItemIDs.contains(itemID)
    }

    /// 用户插队：把 queued 任务调到队首（不改在途任务与状态机终态）。
    func promoteQueuedDownload(itemID: String) {
        guard let account = steamAuth.steamId,
              downloadJobStore.promote(workshopItemId: itemID, forAccount: account) != nil else { return }
        if let job = downloadJobStore.activeJob(forWorkshopItemId: itemID) {
            statusMessage = String(localized: "Set \(job.title) to download next.")
        }
    }

    func cancelDownloadImmediately(itemID: String? = nil, showFeedback: Bool, expectedJob: SteamDownloadJob? = nil) {
        let keys: [String]
        if let itemID {
            // Terminal cleanup can still occupy the previous worker slot.
            let expectedKey = expectedJob.map { "\($0.id)-\($0.attempt)" }
            if let key = activeDownloadJobKeysByItemID[itemID], expectedKey == nil || key == expectedKey {
                keys = [key]
            } else {
                if let job = expectedJob ?? downloadJobStore.activeJob(forWorkshopItemId: itemID) {
                    guard downloadJobStore.cancel(id: job.id) != nil else {
                        // 保留暂停标记，避免队列推进时意外续传。
                        downloadError = String(localized: "Couldn’t save the abandoned download task. Try again.")
                        return
                    }
                    steamJobItemPayloads.removeValue(forKey: itemID)
                    removeTransientRecord(id: itemID)
                    scheduleTerminalDownloadCleanup()
                    if showFeedback { statusMessage = String(localized: "Removed from the download queue.") }
                }
                keys = []
            }
            pausedDownloadItemIDs.remove(itemID)
        } else {
            keys = Array(activeDownloadTasks.keys)
        }
        guard !keys.isEmpty else { return }
        for key in keys {
            downloadStopByJobKey[key] = .cancel(showFeedback: showFeedback)
            activeDownloadTasks[key]?.cancel()
        }
        if showFeedback {
            statusMessage = keys.count == 1 ? String(localized: "Canceling current download…") : String(localized: "Canceling \(keys.count) downloads…")
        }
    }

    private func enqueueDownloadRequest(_ request: SteamWorkshopPendingDownloadRequest) {
        guard let account = downloadAdmissionAccount() else { return }
        let id = request.id, pageTitle = request.pageTitle
        let title = pageTitle ?? "Workshop #\(id)"
        // SK4.1：入队真值在 JobStore——同项去重，重复点击/跨来源点击只一个任务。
        let (job, isNew) = downloadJobStore.enqueue(
            workshopItemId: id,
            title: title,
            accountSteamId: account
        )
        guard downloadJobStore.lastSaveSucceeded else {
            statusMessage = String(localized: "The download task couldn’t be saved, so it wasn’t queued.")
            return
        }
        guard isNew else {
            statusMessage = String(localized: "\(title) is already in the download queue.")
            return
        }
        downloadProgressStore.clear(itemID: id, jobKey: "\(job.id)-\(job.attempt)")
        // The existing request payload lifetime also carries the admitted
        // restoration receipt. Nothing is reconstructed by scans or restart.
        steamJobItemPayloads[id] = request
        upsertTransientRecord(
            id: id,
            title: title,
            status: .queued,
            accountSteamID: account,
            sizeText: downloadStatusSizeText(for: id)
        )
        statusMessage = String(localized: "Added \(title) to the download queue.")
    }

    func processNextQueuedDownloadIfPossible() {
        guard libraryCopyJobKey == nil else { return }

        // 恢复任务只按当前在线账号出队。无账号时保持队列原样，不制造匿名任务。
        // 用户暂停中的任务不参与自动出队（resumeDownload 显式接管）。
        guard steamAuth.isOnline, let account = steamAuth.steamId else { return }
        while activeDownloadTasks.count < maximumConcurrentDownloads,
              let next = downloadJobStore.popNextQueued(
                forAccount: account,
                excluding: pausedDownloadItemIDs
              ) {
            let before = activeDownloadTasks.count
            let request = steamJobItemPayloads.removeValue(forKey: next.workshopItemId)
            startDownloadRequest(request ?? SteamWorkshopPendingDownloadRequest(
                id: next.workshopItemId,
                pageTitle: next.title,
                item: nil
            ))
            if activeDownloadTasks.count == before { break }
        }
    }

    private func isQueuedDownloadRequest(id: String) -> Bool {
        downloadJobStore.isQueuedOrRunning(workshopItemId: id)
    }

    private func downloadStatusSizeText(for id: String) -> String {
        if let existing = latestDownloadRecord(for: id)?.sizeText, !existing.isEmpty {
            return existing
        }
        if let browserSize = browserItemForDownload(id: id)?.fileSizeText, !browserSize.isEmpty {
            return browserSize
        }
        return ""
    }

    func removeTransientRecord(id: String) {
        downloads.removeAll { record in
            record.id == id && record.status != .ready
        }
    }
}
