import AppKit
import Combine

/// One App-lifetime consumer of terminal receipts and one read projection for
/// the native panel. All execution, progress and publication stay in sources.
@MainActor final class DownloadTasksController {
    private let steam: SteamWorkshopService
    private let pixabay: PixabayService
    private let images: OnlineImageLibrary
    private let historyURL: URL?
    private enum HistoryRead {
        case unopened, loaded(DownloadHistoryStore), failed(canRetry: Bool)
    }
    private var historyRead: HistoryRead = .unopened
    private var didRequestHistorySources = false
    private var historyError: String?
    private var history: DownloadHistoryStore? { openHistory() }

    private func openHistory(retry: Bool = false) -> DownloadHistoryStore? {
        let requiresExisting: Bool
        switch historyRead {
        case .unopened: requiresExisting = false
        case .loaded(let history): return history
        case .failed(let canRetry):
            guard retry && canRetry else { return nil }
            requiresExisting = true
        }
        do {
            let history = try DownloadHistoryStore(persistenceURL: historyURL, requiresExisting: requiresExisting)
            historyRead = .loaded(history)
            historyError = nil
            if requiresExisting, didRequestHistorySources { prepareHistorySources(history.entries) }
            return history
        } catch {
            // Retry storage I/O only; do not keep parsing corrupt history.
            historyRead = .failed(canRetry: error is CocoaError)
            historyError = String(localized: "Couldn’t read download history:") + error.localizedDescription
            return nil
        }
    }

    private var subscriptions = Set<AnyCancellable>()
    private let changed = PassthroughSubject<Void, Never>()
    private let localThumbnails = SILThumbnailProvider()

    var changes: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }
    var unfinishedCount: Int {
        steam.downloadJobStore.jobs.lazy.filter { !$0.isTerminal }.count + pixabay.activeDownloadCount + images.activeDownloadCount
    }

    init(steam: SteamWorkshopService, pixabay: PixabayService, images: OnlineImageLibrary,
         historyURL: URL? = nil) {
        self.steam = steam; self.pixabay = pixabay; self.images = images
        self.historyURL = historyURL
        Publishers.Merge(pixabay.downloadTerminals, images.downloadTerminals).sink { [weak self] in self?.recordDownloadTerminal($0) }
            .store(in: &subscriptions)
        steam.$downloadError.compactMap { $0 }.filter { !$0.isEmpty }
            .receive(on: DispatchQueue.main).sink { [weak self] message in
                guard let self else { return }
                self.steam.downloadError = nil
                guard !NSApp.isHidden, let window = MainWindowCoordinator.mainWindow(),
                      window.isVisible, !window.isMiniaturized else { return }
                presentAppAlert(makeAppAlert(title: String(localized: "Action Failed"), message: message, style: .warning),
                    in: window, useProvidedWindowAsHost: true)
            }.store(in: &subscriptions)
        let publishers: [AnyPublisher<Void, Never>] = [
            steam.$downloads.map { _ in () }.eraseToAnyPublisher(),
            steam.downloadJobStore.$jobs.map { _ in () }.eraseToAnyPublisher(),
            steam.downloadJobStore.$history.map { _ in () }.eraseToAnyPublisher(),
            steam.steamAuth.$phase.map { _ in () }.eraseToAnyPublisher(),
            steam.steamAuth.$steamId.map { _ in () }.eraseToAnyPublisher(),
            pixabay.downloadTasksDidChange.eraseToAnyPublisher(),
            pixabay.$downloadedContent.map { _ in () }.eraseToAnyPublisher(),
            images.downloadTasksDidChange.eraseToAnyPublisher(),
            images.$snapshot.map { _ in () }.eraseToAnyPublisher(),
            images.$wallhavenCredentialRevision.map { _ in () }.eraseToAnyPublisher(),
            images.$pixivSession.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(publishers).receive(on: RunLoop.main).sink { [weak self] in
            self?.changed.send()
        }.store(in: &subscriptions)
    }

    private func recordDownloadTerminal(_ receipt: DownloadTerminalReceipt) {
        guard let history = openHistory(retry: true) else { return }
        do { try history.record(receipt); historyError = nil }
        catch {
            historyError = String(localized: "The download was finalized, but the history couldn’t be saved:") + error.localizedDescription
            changed.send()
        }
    }

    private func prepareHistorySources(_ entries: [DownloadTerminalReceipt]) {
        var sources = Set<OnlineImageSource>()
        for receipt in entries {
            if let id = OnlineImageAssetID(reference: receipt.id.reference) { sources.insert(id.source) }
            if sources.count == OnlineImageSource.allCases.count { break }
        }
        images.prepareLocal(sources)
    }

    func makePopoverController() -> DownloadTasksPopoverController {
        didRequestHistorySources = true
        prepareHistorySources(history?.entries ?? [])
        return DownloadTasksPopoverController(snapshot: { [weak self] in self?.snapshot() ?? .init() }, changes: changes,
            bindings: .init(
                perform: { [weak self] row, action in
                    guard let self, self.perform(row, action: action) else { return }
                    self.changed.send()
                },
                loadThumbnail: { [weak self] row, request, receive in self?.loadThumbnail(row, request: request, receive: receive) },
                observeProgress: { [weak self] row, receive in self?.observeProgress(row, receive: receive) }),
            retryAllFailed: { [weak self] rows in
                guard let self else { return }
                // Each command rechecks its source; only the panel echo is shared.
                var needsRefresh = false
                for row in rows where perform(row, action: .retry) { needsRefresh = true }
                if needsRefresh { changed.send() }
            }, clearHistory: { [weak self] in self?.clearHistory() })
    }

    private func snapshot() -> DownloadTaskSnapshot {
        let jobs = SteamWorkshopDownloadTaskProjection.currentJobs(from: steam.downloadJobStore.jobs)
        let pixabayTasks = pixabay.downloadActivities, imageTasks = images.downloadActivities
        // Capture publications before preview callbacks. Index each source on first
        // use, keeping the earliest duplicate without copying whole records.
        let downloads = steam.downloads
        lazy var steamIndices = Dictionary(downloads.indices.lazy.map {
            (WallpaperReference(provider: .steamWorkshop, sourceID: downloads[$0].id), $0)
        }, uniquingKeysWith: { first, _ in first })
        var steamPreviewURLs: [WallpaperReference: URL?] = [:]
        func steamPreview(for reference: WallpaperReference) -> URL? {
            if let cached = steamPreviewURLs[reference] { return cached }
            let publishedURL = steamIndices[reference].flatMap { downloads[$0].previewURL }
            let url = steamPreviewURL(id: reference.sourceID, publishedPreviewURL: publishedURL)
            // Keep the first resolved result, including nil, for this snapshot.
            steamPreviewURLs[reference] = .some(url)
            return url
        }
        let pixabayContent = pixabay.downloadedContent
        let imageSnapshot = images.snapshot
        var current = jobs.map { job -> DownloadTaskRow in
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: job.workshopItemId)
            let phase = steamPhase(job)
            var actions: Set<DownloadTaskAction> = []
            if job.accountSteamId == steam.steamAuth.steamId {
                if SteamWorkshopDownloadTaskProjection.isCancellable(job) { actions.insert(.cancel) }
                if phase == .paused { actions.insert(.resume) }
                else if job.state == .running { actions.insert(.pause) }
                else if job.state == .queued { actions.insert(.promote) }
            }
            let url = steamPreview(for: reference)
            let progressKey = SteamWorkshopDownloadTaskProjection.jobKey(for: job)
            return .init(id: .init(reference: reference,
                attemptID: progressKey ?? "\(job.id)-0"), title: job.title, phase: phase,
                recordedAt: job.createdAt, progress: progressKey.flatMap { steamProgress(id: job.workshopItemId, attempt: $0) },
                thumbnailKey: url.map { $0.absoluteString + ":\(steam.previewReloadToken)" }, actions: actions)
        }
        current += pixabayTasks.map { task in
            .init(id: .init(reference: .init(provider: .pixabay, sourceID: String(task.itemID)), attemptID: task.attemptID.uuidString),
                title: task.title, phase: task.phase, recordedAt: task.createdAt,
                progress: .init(phase: task.phase, fraction: pixabay.downloadProgressByID[task.itemID]),
                thumbnailKey: task.previewURL?.absoluteString, actions: [.cancel])
        }
        current += imageTasks.map { task in
            .init(id: .init(reference: task.assetID.reference, attemptID: task.attemptID.uuidString), title: task.title,
                phase: task.phase, recordedAt: task.createdAt,
                progress: .init(phase: task.phase, fraction: images.progress[task.assetID]),
                thumbnailKey: task.previewURL.map { $0.absoluteString + images.requestScope(task.assetID.source) }, actions: [.cancel])
        }
        let activeReferences = Set(current.map { $0.id.reference })
        var terminal = SteamWorkshopDownloadHistoryProjection.latestEntries(from: steam.downloadJobStore.history).map { entry -> DownloadTaskRow in
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: entry.workshopItemId)
            let phase: DownloadTaskPhase = entry.outcome == .completed ? .completed
                : entry.outcome == .failed ? .failed : .cancelled
            var actions: Set<DownloadTaskAction> = [.removeHistory]
            let isReady = steamIndices[reference].map { downloads[$0].status == .ready } ?? false
            if entry.accountSteamId == steam.steamAuth.steamId, !activeReferences.contains(reference) {
                if phase == .failed || phase == .cancelled || !isReady { actions.insert(.retry) }
            }
            if isReady { actions.insert(.revealFile) }
            return .init(id: .init(reference: reference,
                attemptID: "\(entry.jobID)-\(entry.attempt)"), title: entry.title, phase: phase,
                statusText: entry.failureMessage, recordedAt: entry.terminalAt,
                thumbnailKey: steamPreview(for: reference)
                    .map { $0.absoluteString + ":\(steam.previewReloadToken)" }, actions: actions)
        }
        terminal += (history?.entries ?? []).map { receipt in
            let reference = receipt.id.reference
            let localKey: String?
            let available: Bool
            if reference.provider == .pixabay, let id = Int(reference.sourceID), let record = pixabayContent.entry(id: id) {
                available = record.isAvailable; localKey = record.thumbnailSourceKey ?? record.localURL.absoluteString
            } else if let id = OnlineImageAssetID(reference: reference), let entry = imageSnapshot.firstRecord(for: id) {
                available = !images.snapshot.unavailable.contains(id)
                localKey = entry.revision.uuidString
            } else { available = false; localKey = nil }
            var actions: Set<DownloadTaskAction> = [.removeHistory]
            if available { actions.insert(.revealFile) }
            let canRetryReplacement = receipt.outcome != .completed && receipt.pixabayReplacedRevision.map { $0 == localKey } == true
            if !activeReferences.contains(reference),
               !available || canRetryReplacement {
                actions.insert(.retry)
            }
            return .init(id: receipt.id, title: receipt.title, phase: receipt.outcome.phase,
                statusText: receipt.outcome == .existingLocal ? String(localized: "Already Local") : receipt.failureMessage,
                recordedAt: receipt.recordedAt, thumbnailKey: available ? localKey : nil, actions: actions)
        }
        var value = DownloadTaskProjection.snapshot(current: current, history: terminal)
        value.notice = historyError
        return value
    }

    private func perform(_ row: DownloadTaskRow, action: DownloadTaskAction) -> Bool {
        let reference = row.id.reference
        if reference.provider == .steamWorkshop {
            switch action {
            case .cancel, .pause, .resume, .promote:
                // The latest rendered row can lag the source's next attempt.
                guard let job = steam.downloadJobStore.activeJob(forWorkshopItemId: reference.sourceID),
                      job.accountSteamId == steam.steamAuth.steamId,
                      "\(job.id)-\(job.attempt)" == row.id.attemptID else { return false }
                switch action {
                case .cancel:
                    if SteamWorkshopDownloadTaskProjection.isCancellable(job) {
                        steam.cancelDownloadImmediately(itemID: reference.sourceID, showFeedback: false, expectedJob: job)
                    }
                case .pause: steam.pauseDownload(itemID: reference.sourceID)
                case .resume: steam.resumeDownload(itemID: reference.sourceID)
                case .promote: steam.promoteQueuedDownload(itemID: reference.sourceID)
                default: break
                }
            case .revealFile:
                if let record = steam.downloadRecord(for: reference.sourceID) { steam.revealItem(record) }
            case .retry, .removeHistory:
                let job = steam.downloadJobStore.jobs.first { "\($0.id)-\($0.attempt)" == row.id.attemptID }
                let terminal = steam.downloadJobStore.history.first { $0.id == row.id.attemptID }
                if action == .removeHistory, let terminal {
                    if let job, job.state == .failed, job.accountSteamId == steam.steamAuth.steamId,
                       !steam.discardFailedDownload(jobID: job.id) { return false }
                    updateSteamHistory {
                        try steam.downloadJobStore.removeHistory(forJobID: terminal.jobID, accountSteamId: terminal.accountSteamId)
                    }
                } else {
                    guard let account = job?.accountSteamId ?? terminal?.accountSteamId,
                          account == steam.steamAuth.steamId else { return false }
                    if action == .retry { steam.downloadWorkshopItem(id: reference.sourceID, pageTitle: row.title) }
                }
            }
        } else if action == .removeHistory {
            do { try history?.remove(row.id); if history != nil { historyError = nil } }
            catch { historyError = String(localized: "Couldn’t clear download history:") + error.localizedDescription }
        } else if reference.provider == .pixabay, let id = Int(reference.sourceID) {
            switch action {
            case .retry:
                if let receipt = history?.entries.first(where: { $0.id == row.id }) {
                    pixabay.retryDownload(id: id, tierCode: receipt.pixabayTier,
                                          replacedRevision: receipt.pixabayReplacedRevision)
                }
            case .cancel: if let attempt = UUID(uuidString: row.id.attemptID) { pixabay.cancelDownload(id: id, attemptID: attempt) }
            case .revealFile:
                if let record = pixabay.downloadedContent.entry(id: id, requiringAvailability: true) {
                    FinderRevealCoordinator.shared.reveal([record.localURL])
                }
            default: break
            }
        } else if let id = OnlineImageAssetID(reference: reference) {
            switch action {
            case .retry: images.retryDownload(reference, title: row.title)
            case .cancel: if let attempt = UUID(uuidString: row.id.attemptID) { images.cancel(id, attemptID: attempt) }
            case .revealFile:
                if let record = images.record(for: reference), !images.snapshot.unavailable.contains(id), let url = images.localURL(for: record) {
                    FinderRevealCoordinator.shared.reveal([url])
                }
            default: break
            }
        }
        return true
    }

    private func clearHistory() {
        do { try history?.clear(); if history != nil { historyError = nil } }
        catch { historyError = String(localized: "Couldn’t clear download history:") + error.localizedDescription }
        updateSteamHistory { try steam.downloadJobStore.clearHistory() }
        changed.send()
    }

    private func updateSteamHistory(_ mutation: () throws -> Int) {
        do { _ = try mutation() }
        catch { steam.downloadError = String(localized: "Couldn’t clear download history:") + " " + error.localizedDescription }
    }

    private func steamPhase(_ job: SteamDownloadJob) -> DownloadTaskPhase {
        switch job.state {
        case .queued: return steam.isDownloadPaused(itemID: job.workshopItemId) ? .paused : .queued
        case .running: return .preparing
        case .staged, .committing: return .saving
        case .completed: return .completed
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private func steamProgress(id: String, attempt: String) -> DownloadTaskProgress? {
        guard let snapshot = steam.downloadProgressStore.snapshot(for: id), snapshot.jobKey == attempt else { return nil }
        let phase: DownloadTaskPhase
        switch snapshot.phase {
        case .connecting, .preparing: phase = .preparing
        case .transferring: phase = .transferring
        case .validating, .saving: phase = .saving
        case .waiting: phase = .queued
        case .failed: phase = .failed
        }
        return .init(phase: phase, statusText: snapshot.statusText(compact: true), fraction: snapshot.fraction,
                     verifiedBytes: snapshot.verifiedBytes, totalBytes: snapshot.totalBytes, sequence: snapshot.sequence)
    }

    private func observeProgress(_ row: DownloadTaskRow, receive: @escaping (DownloadTaskProgress) -> Void) -> (() -> Void)? {
        let reference = row.id.reference
        if reference.provider == .steamWorkshop {
            let store = steam.downloadProgressStore
            let id = store.addObserver(for: reference.sourceID, owner: self) { [weak self] _ in
                if let progress = self?.steamProgress(id: reference.sourceID, attempt: row.id.attemptID) { receive(progress) }
            }
            return { store.removeObserver(id) }
        }
        let subscription: AnyCancellable
        if reference.provider == .pixabay, let id = Int(reference.sourceID) {
            subscription = pixabay.$downloadProgressByID.compactMap { $0[id] }.removeDuplicates().sink { [weak pixabay] fraction in
                guard let activity = pixabay?.downloadActivity(for: id), activity.attemptID.uuidString == row.id.attemptID else { return }
                receive(.init(phase: activity.phase, fraction: fraction))
            }
        } else if let id = OnlineImageAssetID(reference: reference) {
            subscription = images.$progress.compactMap { $0[id] }.removeDuplicates().sink { [weak images] fraction in
                guard let activity = images?.downloadActivity(for: id), activity.attemptID.uuidString == row.id.attemptID else { return }
                receive(.init(phase: activity.phase, fraction: fraction))
            }
        } else { return nil }
        return { subscription.cancel() }
    }

    private func steamPreviewURL(id: String, publishedPreviewURL: URL?) -> URL? {
        publishedPreviewURL ?? steam.browserItemForDownload(id: id)?.previewImageURL
    }

    private func loadThumbnail(_ row: DownloadTaskRow, request: ThumbnailRequest, receive: @escaping (NSImage?) -> Void) -> (() -> Void)? {
        let reference = row.id.reference
        if reference.provider == .steamWorkshop,
           let url = steamPreviewURL(id: reference.sourceID, publishedPreviewURL: steam.latestDownloadRecord(for: reference.sourceID)?.previewURL) {
            let cancellation = SteamWorkshopPreviewLoadCancellation()
            steamWorkshopLoadPreviewImage(from: url,
                maxPixelSize: min(800, GridThumbnailDecoder.pixelLimit(width: CGFloat(request.width), scale: 1)),
                cancellation: cancellation, completion: receive)
            return { cancellation.cancel() }
        }
        if reference.provider == .pixabay, let id = Int(reference.sourceID) {
            if let entry = pixabay.downloadedContent.entry(id: id, requiringAvailability: true) {
                let cancellation = ThumbnailCacheRequestCancellation()
                PixabayDownloadedThumbnailStore.loadThumbnail(entry, request: request, priority: .visible, cancellation: cancellation) { _, image in receive(image) }
                return { cancellation.cancel() }
            }
            if let url = pixabay.downloadActivity(for: id)?.previewURL { return loadRemoteThumbnail(.init(url: url), request: request, receive: receive) }
        } else if let id = OnlineImageAssetID(reference: reference) {
            if let record = images.record(for: reference), !images.snapshot.unavailable.contains(id), let url = images.localURL(for: record) {
                let cancellation = ThumbnailCacheRequestCancellation()
                localThumbnails.load(path: url.path, request: request, cancellation: cancellation) { result in
                    if case .image(let image) = result { receive(image) } else { receive(nil) }
                }
                return { cancellation.cancel() }
            }
            if let url = images.downloadActivity(for: id)?.previewURL {
                return loadRemoteThumbnail(images.thumbnailRequest(url: url, source: id.source), request: request, receive: receive)
            }
        }
        return nil
    }

    private func loadRemoteThumbnail(_ source: OnlineImageThumbnailRequest, request: ThumbnailRequest, receive: @escaping (NSImage?) -> Void) -> (() -> Void)? {
        let cache = OnlineImageThumbnailCache.shared
        if let ready = cache.readyImage(for: source, request: request) { receive(ready); return nil }
        let task = Task {
            let image = await cache.image(for: source, request: request, priority: .visible)
            if !Task.isCancelled { receive(image) }
        }
        return { task.cancel() }
    }
}
