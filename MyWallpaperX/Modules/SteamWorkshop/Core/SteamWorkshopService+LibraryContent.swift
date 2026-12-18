import Foundation

extension SteamWorkshopService {
    /// A user action can precede the asynchronous catalog projection by one
    /// turn. Resolve that exact publication; an old snapshot must be replayed
    /// against the current storage entry before it can be selected.
    func libraryContentItemForExplicitPlayback(id: String) -> WallpaperContentItem? {
        let current = latestDownloadRecord(for: id)
        let record = current?.isStartupSnapshot == true
            ? installedRecordForLaunchReplay(itemID: id)
            : (current ?? installedRecordForLaunchReplay(itemID: id))
        guard let record, record.id.utf8.elementsEqual(id.utf8),
              record.status == .ready, canLaunchDownloadRecord(record) else { return nil }
        let url = record.contentType == .video ? record.videoURL : record.folderURL
        return SteamWorkshopLibraryContentProjection.project(record: record,
            facts: Self.libraryContentFacts(record: record, available: true, localURL: url))
    }

    func initialLibraryContentItems(from records: [SteamWorkshopDownloadRecord],
                                    jobs: [SteamDownloadJob], account: String?) -> [WallpaperContentItem] {
        let transfers = libraryContentTransfers(from: jobs, account: account)
        return libraryContentRecords(records, account: account).compactMap { record in
            let localURL = record.contentType == .video
                ? (record.exportedVideoURL ?? record.sourceVideoURL ?? record.folderURL) : record.folderURL
            let facts = Self.libraryContentFacts(record: record,
                available: cachedCanLaunchDownloadRecord(record), localURL: localURL)
            let transfer = transfers[Self.libraryContentReference(record.id)]
            guard let item = SteamWorkshopLibraryContentProjection.project(record: record, facts: facts,
                acquisition: facts.isPublishedLocally ? nil : transfer,
                update: facts.isPublishedLocally ? transfer : nil) else { return nil }
            guard record.isStartupSnapshot == true else { return item }
            return WallpaperContentItem(reference: item.reference, providerReference: item.providerReference,
                locator: item.locator, title: item.title, kind: item.kind,
                publishedAvailability: item.publishedAvailability, capabilities: [.inspect], metadata: item.metadata,
                acquisition: item.acquisition, update: item.update, aliases: item.aliases)
        }
    }

    /// Low-frequency local publication projection. Transfer counters remain in
    /// the existing per-visible-card progress observer and never drive this scan.
    func libraryContentItems(from records: [SteamWorkshopDownloadRecord],
                             jobs: [SteamDownloadJob], account: String?,
                             reusing previous: [WallpaperContentItem],
                             previousRecords: [SteamWorkshopDownloadRecord],
                             refreshAvailabilityFor references: Set<WallpaperReference> = [],
                             refreshAll: Bool = false) async -> [WallpaperContentItem] {
        let records = libraryContentRecords(records, account: account)
        // Only live job/progress facts belong to the main actor. The same
        // worker can resolve reuse, check files and finish projecting rows.
        let transfers = libraryContentTransfers(from: jobs, account: account)
        let canReuse = !refreshAll && !previousRecords.isEmpty && !previous.isEmpty
        let worker = Task.detached(priority: .utility) { [self] () -> [WallpaperContentItem] in
            // Previous cards span all providers. Index only Steam positions,
            // only when needed, and keep the first matching card and record.
            lazy var oldItems = Dictionary(previous.indices.lazy
                .filter { previous[$0].providerReference.provider == .steamWorkshop }
                .map { (previous[$0].providerReference, $0) }, uniquingKeysWith: { first, _ in first })
            lazy var oldRecords = Dictionary(previousRecords.indices.lazy.map {
                (Self.libraryContentReference(previousRecords[$0].id), $0)
            }, uniquingKeysWith: { first, _ in first })
            var facts = Dictionary<WallpaperReference, WallpaperContentLocalFacts>(minimumCapacity: records.count)
            for record in records {
                guard !Task.isCancelled else { return [] }
                let reference = Self.libraryContentReference(record.id)
                if canReuse, !references.contains(reference), let itemIndex = oldItems[reference],
                   let recordIndex = oldRecords[reference],
                   Self.sameLibraryContentResource(previousRecords[recordIndex], record) {
                    let item = previous[itemIndex]
                    facts[reference] = Self.libraryContentFacts(record: record, available: item.publishedAvailability.isAvailable,
                        localURL: item.locator.path.map { URL(fileURLWithPath: $0) })
                    continue
                }
                var launchable = false
                var localURL = record.folderURL
                if record.status == .ready {
                    switch record.contentType {
                    case .video:
                        let video = record.videoURL
                        launchable = video != nil
                        localURL = video ?? record.exportedVideoURL ?? record.sourceVideoURL ?? record.folderURL
                    case .web:
                        launchable = webLaunchEntryIsValid(for: record)
                    case .scene:
                        launchable = true
                    case .unknown: break
                    }
                }
                facts[reference] = Self.libraryContentFacts(record: record, available: launchable, localURL: localURL)
            }
            // Repeated references share the last availability receipt, but
            // each card still uses its own metadata and original row order.
            var items: [WallpaperContentItem] = []
            items.reserveCapacity(records.count)
            for record in records {
                guard !Task.isCancelled else { return [] }
                let reference = Self.libraryContentReference(record.id)
                guard let local = facts[reference] else { continue }
                let transfer = transfers[reference]
                if let item = SteamWorkshopLibraryContentProjection.project(record: record, facts: local,
                    acquisition: local.isPublishedLocally ? nil : transfer,
                    update: local.isPublishedLocally ? transfer : nil) {
                    items.append(item)
                }
            }
            return items
        }
        let items = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return Task.isCancelled ? [] : items
    }

    private func libraryContentRecords(_ records: [SteamWorkshopDownloadRecord], account: String?) -> [SteamWorkshopDownloadRecord] {
        // Account publishers precede the deferred intent refresh; local records remain shared.
        func visible(_ record: SteamWorkshopDownloadRecord) -> Bool {
            guard let owner = record.intentAccountSteamID else { return true }
            guard let account, !account.isEmpty else { return false }
            return owner.utf8.elementsEqual(account.utf8)
        }
        guard let firstHidden = records.firstIndex(where: { !visible($0) }) else { return records }
        var result = Array(records[..<firstHidden])
        for index in (firstHidden + 1)..<records.count where visible(records[index]) {
            result.append(records[index])
        }
        return result
    }

    private func libraryContentTransfers(from jobs: [SteamDownloadJob], account: String?)
        -> [WallpaperReference: WallpaperContentTransferState] {
        guard let account, !account.isEmpty else { return [:] }
        // Keep the first active job, otherwise the newest failure (first on ties).
        var selected: [WallpaperReference: Int] = [:]
        for index in jobs.indices {
            guard jobs[index].isActive || jobs[index].state == .failed,
                  jobs[index].accountSteamId.utf8.elementsEqual(account.utf8) else { continue }
            let reference = Self.libraryContentReference(jobs[index].workshopItemId)
            if let current = selected[reference] {
                guard !jobs[current].isActive,
                      jobs[index].isActive || jobs[current].updatedAt < jobs[index].updatedAt else { continue }
            }
            selected[reference] = index
        }
        return selected.compactMapValues { index in
            let job = jobs[index]
            if job.state == .running,
               let progress = downloadProgressStore.snapshot(for: job.workshopItemId),
               progress.jobKey.utf8.elementsEqual(job.id.utf8), progress.attempt == job.attempt {
                return SteamWorkshopLibraryContentProjection.transfer(nil, progress: progress)
            }
            let phase: WallpaperContentTransferState.Phase
            switch job.state {
            case .queued: phase = .queued
            case .running: phase = .transferring
            case .staged, .committing: phase = .publishing
            case .failed: phase = .failed
            case .cancelled, .completed: return nil
            }
            return WallpaperContentTransferState(phase: phase, failureMessage: job.failureMessage,
                jobKey: job.id, attempt: job.attempt)
        }
    }

    nonisolated private static func libraryContentReference(_ id: String) -> WallpaperReference {
        WallpaperReference(provider: .steamWorkshop, sourceID: id)
    }

    nonisolated private static func libraryContentFacts(record: SteamWorkshopDownloadRecord,
                                                       available: Bool, localURL: URL?) -> WallpaperContentLocalFacts {
        let published = record.status == .ready
        let canDelete: Bool
        switch record.status {
        case .ready, .failed: canDelete = true
        case .queued, .downloading: canDelete = false
        }
        return WallpaperContentLocalFacts(isPublishedLocally: published, isAvailable: available,
            canPlay: available, canDelete: canDelete, localURL: localURL, resourceRevision: record.publishedRevision)
    }

    nonisolated private static func sameLibraryContentResource(_ lhs: SteamWorkshopDownloadRecord,
                                                              _ rhs: SteamWorkshopDownloadRecord) -> Bool {
        (lhs.status == .ready) == (rhs.status == .ready) && lhs.contentType == rhs.contentType
            && lhs.folderURL == rhs.folderURL && lhs.projectFileURL == rhs.projectFileURL
            && lhs.sourceVideoURL == rhs.sourceVideoURL && lhs.exportedVideoURL == rhs.exportedVideoURL
            && lhs.entryHTMLURL == rhs.entryHTMLURL && lhs.resolvedWebRootURL == rhs.resolvedWebRootURL
            && lhs.dependencyItemID == rhs.dependencyItemID && lhs.dependencyStatus == rhs.dependencyStatus
            && lhs.updatedAt == rhs.updatedAt && lhs.publishedRevision == rhs.publishedRevision
    }
}
