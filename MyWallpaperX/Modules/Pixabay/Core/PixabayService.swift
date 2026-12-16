//
//  PixabayService.swift
//  MyWallpaperX — Modules/Pixabay/Core
//
//  在线图库数据层：Pixabay API 搜索、分页、分类定义、状态发布。
//  依赖：Foundation、Combine 与共享播放准入值；不直接依赖播放 Manager/renderer。
//  切换其他图库服务只需替换 buildURL / fetchPage / 数据映射部分。
//

import Foundation
import Combine
import Darwin
import AVFoundation

// MARK: - API 响应解码（私有）

private struct PixabayResponse: Decodable {
    let totalHits: Int
    let hits:      [PixabayVideoItem]
}

// MARK: - 服务

@MainActor
final class PixabayService: ObservableObject {
    static let shared = PixabayService()
    /// App owns product intent admission; downloading alone never calls this.
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    var prepareVideoPlaybackIntent: ((WallpaperReference, WallpaperPlaybackSequence.Pending?) -> ImportedVideoPlaybackAdmission?)?
    private enum Constants {
        static let visibleThumbnailPrefetchLimit = 18
    }

    // MARK: 搜索状态
    @Published var items:        [PixabayVideoItem] = []
    @Published var isLoading:    Bool   = false
    enum SearchFailure: Equatable {
        case apiKey(String)
        case request(String)

        var message: String {
            switch self {
            case .apiKey(let message), .request(let message): message
            }
        }
    }
    @Published private(set) var searchFailure: SearchFailure?
    var errorMessage: String? { searchFailure?.message }
    @Published var hasMore:      Bool   = false
    @Published var totalHits:    Int    = 0

    @Published private(set) var currentParams = PixabaySearchParams()
    private var currentPage: Int = 1
    private(set) var hasLoadedOnce: Bool = false

    /// 清空 API Key 并重置所有状态，切回登录界面
    func clearAPIKeyAndReset() {
        searchTask?.cancel()
        apiKey        = ""
        items         = []
        searchFailure  = nil
        isLoading     = false
        hasMore       = false
        hasLoadedOnce = false
        toolbarQuery  = ""
        cancelThumbnailPrefetch()
        itemIndexByID.removeAll()
        objectWillChange.send()
    }

    // MARK: 工具栏驱动状态（工具栏写入，BrowserView 读取）
    @Published var toolbarCategory: PixabayCategory = .all
    @Published var toolbarQuery:    String = ""

    // MARK: API Key
    // Keep the installed preference key when renaming the Pixabay module.
    private static let apiKeyDefaultsKey = "OnlineLibraryAPIKey"
    var apiKey: String {
        get { UserDefaults.standard.string(forKey: Self.apiKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.apiKeyDefaultsKey); objectWillChange.send() }
    }
    var hasValidAPIKey: Bool { !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }

    func setAPIKeyAndSearch(_ value: String) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        apiKey = key
        toolbarQuery = currentParams.query
        search(params: currentParams)
    }

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()
    private var searchTask: Task<Void, Never>?
    private struct ThumbnailPrefetch {
        let id: UUID
        let source: String
        let url: URL
        let request: ThumbnailRequest
        let task: Task<Void, Never>
        var completed = false
        var failed = false
        var generation: Int?
    }
    private var thumbnailPrefetches: [Int: ThumbnailPrefetch] = [:]
    private var itemIndexByID: [Int: Int] = [:]
    private var previousVisibleStart: Int?
    private var downloadedContentTask: Task<Void, Never>?
    private var downloadedContentGeneration: UInt64 = 0
    @Published private(set) var downloadedContent = PixabayDownloadedContentSnapshot(revision: 0, entries: [], status: .initial)

    private init() { refreshDownloadedContent() }

    deinit { downloadedContentTask?.cancel() }

    /// The only directory/AV metadata owner. Presentation and transfer ticks
    /// consume the published value and never request another scan implicitly.
    @discardableResult
    func refreshDownloadedContent() -> Task<Void, Never> {
        downloadedContentTask?.cancel()
        downloadedContentGeneration &+= 1
        let generation = downloadedContentGeneration
        publishDownloadedContent(downloadedContent.entries, status: .init(phase: .loading,
            hasSuccessfulScan: downloadedContent.status.hasSuccessfulScan))
        let directory = Self.downloadDirectory
        let previous = downloadedContent.entries
        let worker = Task.detached(priority: .utility) {
            try await PixabayDownloadedContent.scan(in: directory, reusing: previous)
        }
        let task = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, self.downloadedContentGeneration == generation else { return }
                self.publishDownloadedContent(result, completedScan: true,
                    status: .init(phase: .ready(warnings: []), hasSuccessfulScan: true))
            } catch is CancellationError {
                // A cancelled/replaced scan owns no publication or error.
            } catch {
                guard !Task.isCancelled, let self, self.downloadedContentGeneration == generation else { return }
                // A failed scan preserves the last published source facts.
                self.publishDownloadedContent(self.downloadedContent.entries, status: .init(
                    phase: .failed(message: String(localized: "Couldn’t read downloaded Pixabay content:") + error.localizedDescription),
                    hasSuccessfulScan: self.downloadedContent.status.hasSuccessfulScan))
            }
        }
        downloadedContentTask = task
        return task
    }

    private func publishDownloadedContent(_ entries: [PixabayDownloadedEntry], completedScan: Bool = false,
                                         status: WallpaperSourceScanStatus? = nil) {
        let contentChanged = downloadedContent.entries != entries || (completedScan && downloadedContent.revision == 0)
        let next = PixabayDownloadedContentSnapshot(
            revision: contentChanged ? downloadedContent.revision &+ 1 : downloadedContent.revision,
            entries: entries, status: status ?? downloadedContent.status)
        if downloadedContent != next { downloadedContent = next }
        let availableIDs = Set(entries.compactMap { $0.isAvailable ? $0.id : nil })
        if downloadedIDs != availableIDs { downloadedIDs = availableIDs }
    }

    /// User-action fallback during the first async scan (and after external
    /// changes). This is deliberately not called by rendering or progress.
    private func existingDownloadedURL(id: Int) -> URL? {
        let url = Self.downloadDirectory.appendingPathComponent("online_\(id).mp4")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
           !isDirectory.boolValue, FileManager.default.isReadableFile(atPath: url.path) { return url }
        return nil
    }

    /// Only explicit playback uses this synchronous user-action validation.
    /// Query/cell/progress callers consume the published worker snapshot.
    func libraryContentItemForExplicitPlayback(id: Int) -> WallpaperContentItem? {
        guard let url = existingDownloadedURL(id: id) else { return nil }
        let published = downloadedContent.entries.first {
            $0.id == id && $0.localURL.standardizedFileURL == url.standardizedFileURL
        }
        let facts = WallpaperContentLocalFacts(isPublishedLocally: true, isAvailable: true,
            canPlay: true, canDelete: true, localURL: url, resourceRevision: published?.thumbnailSourceKey)
        return PixabayLibraryContentProjection.project(download: published, sourceID: id, facts: facts)
    }

    // MARK: - 公开接口

    func search(params: PixabaySearchParams) {
        searchTask?.cancel()
        currentParams = params
        currentPage   = 1
        items         = []
        searchFailure  = nil
        hasMore       = false
        hasLoadedOnce = true
        cancelThumbnailPrefetch()
        itemIndexByID.removeAll()
        fetchPage(page: 1, appending: false)
    }

    func loadNextPage() {
        guard searchFailure == nil else { return }
        fetchContinuation()
    }

    func retrySearch() {
        guard !isLoading, case .request = searchFailure else { return }
        if hasMore { fetchContinuation() }
        else { search(params: currentParams) }
    }

    private func fetchContinuation() {
        guard hasMore, !isLoading else { return }
        fetchPage(page: currentPage + 1, appending: true)
    }

    func prioritizeVisibleItemIDs(_ ids: [Int], request: ThumbnailRequest) {
        let visibleIndexes = ids.compactMap { itemIndexByID[$0] }.sorted()
        guard let first = visibleIndexes.first else { cancelThumbnailPrefetch(); return }
        let direction = previousVisibleStart.map { first == $0 ? 0 : (first > $0 ? 1 : -1) } ?? 0
        previousVisibleStart = first
        let indices = GridThumbnailPrefetchDemand.indices(visibleIndices: visibleIndexes,
            itemCount: items.count, neighborLimit: Constants.visibleThumbnailPrefetchLimit, direction: direction)
        prefetchThumbnailImages(for: indices, visibleIDs: Set(ids), request: request)
    }

    func thumbnailPrefetchNeedsRefresh() -> Bool {
        thumbnailPrefetches.values.contains {
            $0.completed && !$0.failed && !OnlineImageThumbnailCache.shared.hasReadyImage(for: $0.url, request: $0.request)
        }
    }

    func cancelThumbnailPrefetch() {
        thumbnailPrefetches.values.forEach { $0.task.cancel() }
        thumbnailPrefetches.removeAll()
        previousVisibleStart = nil
    }

    // MARK: - 下载状态
    @Published var downloadingIDs: Set<Int> = []
    @Published var downloadProgressByID: [Int: Double] = [:]
    let downloadTasksDidChange = PassthroughSubject<Void, Never>()
    let downloadTerminals = PassthroughSubject<DownloadTerminalReceipt, Never>()
    struct DownloadActivity {
        let itemID: Int
        let attemptID: UUID
        let title: String
        let phase: DownloadTaskPhase
        let previewURL: URL?
        let createdAt: Date
    }
    private struct DownloadSlot {
        let attemptID: UUID
        let task: Task<Void, Never>
        var title: String
        var phase: DownloadTaskPhase
        var previewURL: URL?
        let createdAt: Date
    }
    private enum DownloadReplacement {
        case selected
        case retry(String)
    }
    private var downloadSlots: [Int: DownloadSlot] = [:]
    var activeDownloadCount: Int { downloadSlots.count }
    var downloadActivities: [DownloadActivity] {
        downloadSlots.map { id, slot in
            DownloadActivity(itemID: id, attemptID: slot.attemptID, title: slot.title,
                             phase: slot.phase, previewURL: slot.previewURL, createdAt: slot.createdAt)
        }.sorted { $0.createdAt < $1.createdAt }
    }
    func downloadActivity(for id: Int) -> DownloadActivity? {
        guard let slot = downloadSlots[id] else { return nil }
        return DownloadActivity(itemID: id, attemptID: slot.attemptID, title: slot.title,
            phase: slot.phase, previewURL: slot.previewURL, createdAt: slot.createdAt)
    }
    @Published private(set) var downloadedIDs: Set<Int> = []
    @Published var downloadError:  String?  = nil
    /// OL-04：仅下载完成后的成功提示（文件存储路径），UI 层消费后置 nil
    @Published var downloadSuccessMessage: String? = nil
    /// OL-04：最近下载完成的 item ID，供 Toast「设为壁纸」按钮使用
    @Published var lastDownloadedItemID: Int? = nil

    /// 仅下载到本地，不触发播放
    func download(item: PixabayVideoItem, tier: PixabayDownloadTier? = nil, replacingLocal: Bool = false) {
        startDownload(id: item.id, item: item, tierCode: tier?.rawValue, replacement: replacingLocal ? .selected : nil)
    }

    /// 设为壁纸：文件已在本地时立即播放（OL-05 直接用户意图）；未下载时
    /// 仅下载——用户裁决（2026-09-26）：下载完成后不自动切换播放，
    /// 下载只是下载，用户稍后再点一次即播放。通知名
    /// pixabayVideoReadyToPlay 定义在 Shell/ContentViewSupport.swift。
    func downloadAndSet(item: PixabayVideoItem, libraryPending: WallpaperPlaybackSequence.Pending? = nil,
                        downloadIfNeeded: (() -> Void)? = nil) {
        if downloadedIDs.contains(item.id) || existingDownloadedURL(id: item.id) != nil {
            postReadyToPlay(id: item.id, libraryPending: libraryPending)
            return
        }
        if let downloadIfNeeded { downloadIfNeeded() }
        else { download(item: item) }
    }

    /// OL-05：已下载文件直接设为壁纸（从本地路径发通知，无需重新下载）
    @discardableResult
    private func postReadyToPlay(id: Int, libraryPending: WallpaperPlaybackSequence.Pending? = nil) -> Bool {
        guard let libraryPending else {
            requestLibraryPlayback?(WallpaperReference(provider: .pixabay, sourceID: String(id)))
            return false
        }
        guard let local = existingDownloadedURL(id: id) else {
            var entries = downloadedContent.entries
            if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].isAvailable = false }
            publishDownloadedContent(entries)
            refreshDownloadedContent()
            return false
        }
        guard let admission = prepareVideoPlaybackIntent?(
            WallpaperReference(provider: .pixabay, sourceID: String(id)), libraryPending) else {
            downloadError = String(localized: "The video playback entry point isn’t ready yet.")
            return false
        }
        ImportedVideoPlaybackRequest(localURL: local, admission: admission)
            .post(name: .pixabayVideoReadyToPlay)
        return true
    }

    func retryDownload(id: Int, tierCode: String? = nil, replacedRevision: String? = nil) {
        startDownload(id: id, item: nil, tierCode: tierCode, replacement: replacedRevision.map(DownloadReplacement.retry))
    }

    func cancelDownload(id: Int, attemptID: UUID) {
        guard let slot = downloadSlots[id], slot.attemptID == attemptID else { return }
        slot.task.cancel()
    }

    private func startDownload(id: Int, item: PixabayVideoItem?, tierCode: String?, replacement: DownloadReplacement?) {
        guard downloadSlots[id] == nil else { return }
        let restoration = prepareExplicitLibraryRestoration?(.init(provider: .pixabay, sourceID: String(id)))
        let filename = "online_\(id).mp4"
        let replacedRevision: String?
        let restoringMissing: Bool
        if let replacement {
            let destination = Self.downloadDirectory.appendingPathComponent(filename)
            do {
                let current = try PixabayDownloadedFileIdentity.replacementRevision(at: destination)
                switch replacement {
                case .selected:
                    guard let current, tierCode != nil else { throw CocoaError(.fileReadNoSuchFile) }
                    replacedRevision = current
                case let .retry(expected):
                    guard (current == nil || current == expected), tierCode != nil else { throw CocoaError(.fileReadUnknown) }
                    replacedRevision = expected
                }
                restoringMissing = current == nil
            } catch {
                downloadError = replacementSourceChanged().localizedDescription
                refreshDownloadedContent()
                return
            }
        } else if existingDownloadedURL(id: id) != nil {
            restoration?()
            refreshDownloadedContent()
            return
        } else {
            replacedRevision = nil
            restoringMissing = false
        }
        let attempt = UUID()
        let title = item?.displayTitle ?? "Pixabay #\(id)"
        let task = Task { [self] in
            var terminal: DownloadTerminalOutcome?
            var failure: String?
            var terminalTitle = title
            defer {
                downloadSlots.removeValue(forKey: id)
                downloadingIDs.remove(id)
                downloadProgressByID[id] = nil
                if let terminal {
                    downloadTerminals.send(.init(id: .init(reference: .init(provider: .pixabay, sourceID: String(id)),
                        attemptID: attempt.uuidString), title: terminalTitle, outcome: terminal,
                        recordedAt: Date(), failureMessage: failure, pixabayTier: tierCode,
                        pixabayReplacedRevision: replacedRevision))
                }
                downloadTasksDidChange.send()
            }
            do {
                try Task.checkCancellation()
                if replacedRevision == nil, existingDownloadedURL(id: id) != nil { restoration?(); return }
                let resolved: PixabayVideoItem
                if let item { resolved = item }
                else { resolved = try await resolveDownloadItem(id: id) }
                terminalTitle = resolved.displayTitle
                let source: PixabayVideoDownload?
                if let tierCode {
                    source = PixabayDownloadTier(rawValue: tierCode).flatMap { resolved.videoDownload(tier: $0) }
                } else {
                    source = resolved.videoDownload()
                }
                guard let source else {
                    throw downloadFailure(tierCode == nil
                        ? String(localized: "This video has no downloadable file right now.")
                        : String(localized: "The selected video quality is no longer available. Choose another quality in Pixabay."))
                }
                downloadSlots[id]?.title = terminalTitle
                downloadSlots[id]?.previewURL = resolved.previewThumbnailURL
                downloadSlots[id]?.phase = .transferring
                downloadTasksDidChange.send()
                let replacement = try await fetchAndMove(
                    from: source.url,
                    expectedBytes: source.expectedBytes,
                    name: filename, itemID: id, attemptID: attempt,
                    replacedRevision: replacedRevision, restoringMissing: restoringMissing
                )
                // rename is the publication point. A later cancel cannot
                // turn these committed bytes into a cancelled history row.
                terminal = .completed
                if let replacement {
                    var entries = downloadedContent.entries.filter { $0.id != id }
                    entries.append(replacement)
                    publishDownloadedContent(entries.sorted { $0.id < $1.id })
                }
                restoration?()
                refreshDownloadedContent()
                lastDownloadedItemID = id
                downloadSuccessMessage = String(localized: "Saved to \"Movies/MyWallpaperX/Pixabay\"")
            } catch is CancellationError {
                terminal = .cancelled
            } catch let error as URLError where error.code == .cancelled {
                terminal = .cancelled
            } catch {
                terminal = .failed
                failure = error.localizedDescription
                downloadError = error.localizedDescription
            }
        }
        downloadSlots[id] = DownloadSlot(attemptID: attempt, task: task, title: title,
                                        phase: .preparing, previewURL: item?.previewThumbnailURL, createdAt: Date())
        downloadingIDs.insert(id)
        downloadProgressByID[id] = 0
        downloadTasksDidChange.send()
    }

    /// A history retry resolves its fixed ID with the original API/session;
    /// it never edits the browser query, current page or visible item array.
    private func resolveDownloadItem(id: Int) async throws -> PixabayVideoItem {
        guard hasValidAPIKey else { throw downloadFailure(String(localized: "Enter a Pixabay API key first.")) }
        var components = URLComponents(string: "https://pixabay.com/api/videos/")!
        components.queryItems = [.init(name: "key", value: apiKey), .init(name: "id", value: String(id))]
        let (data, response) = try await session.data(from: components.url!)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw downloadFailure(String(localized: "Invalid response.")) }
        guard http.statusCode == 200 else {
            throw downloadFailure(http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 400
                ? String(localized: "The API key is invalid. Enter it again.") : String(localized: "Server Error (\(http.statusCode))"))
        }
        let responseValue = try JSONDecoder().decode(PixabayResponse.self, from: data)
        guard let item = responseValue.hits.first(where: { $0.id == id }) else { throw downloadFailure(String(localized: "This video can’t be accessed right now.")) }
        return item
    }

    private func downloadFailure(_ message: String) -> NSError {
        NSError(domain: "PixabayDownload", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func replacementSourceChanged() -> NSError {
        downloadFailure(String(localized: "The downloaded video changed. Check the file and try again."))
    }

    private func fetchAndMove(from url: URL, expectedBytes: Int64?, name: String, itemID: Int, attemptID: UUID,
                              replacedRevision: String? = nil, restoringMissing: Bool = false) async throws -> PixabayDownloadedEntry? {
        if let expectedBytes, expectedBytes > 0 {
            downloadProgressByID[itemID] = max(downloadProgressByID[itemID] ?? 0, 0.01)
        }
        let dest = Self.downloadDirectory.appendingPathComponent(name)
        let directory = dest.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let staging = directory.appendingPathComponent(".online-\(UUID().uuidString).pending.mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        let tmp = try await downloadFile(from: url, itemID: itemID, attemptID: attemptID,
                                         expectedBytes: expectedBytes, stagingURL: staging)
        let replacement: PixabayDownloadedEntry?
        if replacedRevision != nil {
            let asset = AVURLAsset(url: tmp)
            let metadata: PixabayDownloadedAssetMetadata? = if (try? await asset.load(.isPlayable)) == true {
                await PixabayDownloadedAssetMetadata.load(from: asset)
            } else {
                nil
            }
            try Task.checkCancellation()
            guard let metadata, metadata.displaySize != nil else {
                throw downloadFailure(String(localized: "The selected file cannot be played as a video."))
            }
            let file = try PixabayDownloadedFileIdentity.observe(path: tmp.path)
            let key = PixabayDownloadedFileIdentity.key(path: dest.standardizedFileURL.path, file: file)
            replacement = PixabayDownloadedContent.entry(id: itemID, url: dest, file: file, key: key, metadata: metadata)
        } else {
            replacement = nil
        }
        downloadSlots[itemID]?.phase = .saving
        downloadTasksDidChange.send()
        try Task.checkCancellation()
        if let replacedRevision, !restoringMissing,
           (try? PixabayDownloadedFileIdentity.replacementRevision(at: dest)) != replacedRevision {
            throw replacementSourceChanged()
        }
        let status = restoringMissing ? renamex_np(tmp.path, dest.path, UInt32(RENAME_EXCL)) : rename(tmp.path, dest.path)
        guard status == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return replacement
    }

    private func downloadFile(from url: URL, itemID: Int, attemptID: UUID, expectedBytes: Int64?, stagingURL: URL) async throws -> URL {
        let delegate = WallpaperFileTransfer(
            expectedBytes: expectedBytes ?? 0,
            stagingURL: stagingURL,
            progressHandler: { [weak self] progress in
                guard let self, self.downloadSlots[itemID]?.attemptID == attemptID,
                      self.downloadProgressByID[itemID] != progress else { return }
                self.downloadProgressByID[itemID] = progress
            }
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(from: url) { result in
                    continuation.resume(with: result)
                }
            }
        } onCancel: { delegate.cancel() }
    }

    func refresh() { search(params: currentParams) }

    // MARK: - 下载文件管理

    static var downloadDirectory: URL {
        FileManager.default
            .urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MyWallpaperX", isDirectory: true)
            .appendingPathComponent("Pixabay", isDirectory: true)
    }

    static var downloadRoots: [URL] { [downloadDirectory] }

    /// Revoke the old scan before deletion; only successful removals leave
    /// the local publication. Missing files count as already removed.
    @discardableResult
    func deleteLocalFiles(at urls: [URL], isInUse: ((URL) -> Bool)? = nil) -> [PixabayLocalDeletionResult] {
        downloadedContentTask?.cancel()
        downloadedContentGeneration &+= 1
        var results: [PixabayLocalDeletionResult] = []
        for url in urls {
            let failure: String?
            var deleted = false
            do {
                let directory = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                guard url.isFileURL, PixabayDownloadedContent.itemID(for: url) != nil,
                      Self.downloadRoots.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == directory.path }),
                      isInUse?(url) != true else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: String(localized: "The source file isn't in the current Downloads folder, or it's playing or being prepared. Stop it first, then try again.")])
                }
                do {
                    let prepared = try WallpaperSourceFileDeletion.prepare(url)
                    let outcome = WallpaperSourceFileDeletion.remove(prepared)
                    deleted = outcome.sourceFileDeleted
                    failure = outcome.failureMessage
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(POSIXErrorCode.ENOENT.rawValue) {
                    // A readable, present owner directory distinguishes an
                    // already removed child from an offline/missing volume.
                    let values = try FileManager.default.attributesOfItem(atPath: directory.path)
                    guard values[.type] as? FileAttributeType == .typeDirectory,
                          FileManager.default.isReadableFile(atPath: directory.path) else { throw error }
                    failure = nil
                }
            } catch { failure = error.localizedDescription }
            results.append(.init(localURL: url, id: PixabayDownloadedContent.itemID(for: url), failureMessage: failure,
                sourceFileDeleted: deleted))
        }
        let removed = Set(results.filter(\.succeeded).map { Data($0.localURL.standardizedFileURL.path.utf8) })
        publishDownloadedContent(downloadedContent.entries.filter {
            !removed.contains(Data($0.localURL.standardizedFileURL.path.utf8))
        })
        refreshDownloadedContent()
        return results
    }

    /// 从本地已下载文件直接设为壁纸（下载管理面板调用）
    @discardableResult
    func setLocalFileAsWallpaper(id: Int, libraryPending: WallpaperPlaybackSequence.Pending? = nil) -> Bool {
        postReadyToPlay(id: id, libraryPending: libraryPending)
    }

    /// OL-12：便利搜索方法，用当前状态填充缺省值，消除调用方重复构建 PixabaySearchParams
    func searchWithCurrentContext(order: PixabayOrder? = nil) {
        var params = currentParams
        params.query = toolbarQuery
        params.category = toolbarCategory
        params.order = order ?? currentParams.order
        params.page = 1
        search(params: params)
    }

    // MARK: - 私有

    private func fetchPage(page: Int, appending: Bool) {
        guard hasValidAPIKey else { isLoading = false; searchFailure = .apiKey(String(localized: "Enter your Pixabay API key first")); return }
        let params = currentParams
        guard let url = buildURL(params: params, page: page) else { isLoading = false; searchFailure = .request(String(localized: "URL Construction Failed")); return }

        isLoading    = true
        searchFailure = nil

        searchTask = Task { [weak self] in
            guard let self else { return }
            // Search/reset cancels the prior task before admitting its next
            // request. A cancelled completion must not clear that request's
            // loading state, including URLSession's URLError.cancelled path.
            defer { if !Task.isCancelled { self.isLoading = false } }
            do {
                let (data, response) = try await self.session.data(from: url)
                if Task.isCancelled { return }
                guard let http = response as? HTTPURLResponse else {
                    self.searchFailure = .request(String(localized: "Invalid Response")); return
                }
                switch http.statusCode {
                case 200:
                    let decoded  = try JSONDecoder().decode(PixabayResponse.self, from: data)
                    let newItems = decoded.hits
                    var nextItems: [PixabayVideoItem] = appending ? self.items : []
                    var nextIndex: [Int: Int] = appending ? self.itemIndexByID : [:]
                    // Page overlap and repeated hits share one stable row:
                    // preserve first position, accept the latest metadata.
                    for value in newItems {
                        if let index = nextIndex[value.id] { nextItems[index] = value }
                        else { nextIndex[value.id] = nextItems.count; nextItems.append(value) }
                    }
                    self.currentPage = page
                    self.totalHits   = decoded.totalHits
                    self.hasMore     = (page * params.perPage) < decoded.totalHits
                    // @Published emits in willSet. During that callback both
                    // stored values must still describe the old array; install
                    // its precomputed index immediately after the array setter,
                    // with no suspension before deferred UI delivery.
                    self.items = nextItems
                    self.itemIndexByID = nextIndex
                case 400 where String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("API key"):
                    self.searchFailure = .apiKey(String(localized: "The API key is invalid or incomplete — enter it again"))
                case 401, 403:  self.searchFailure = .apiKey(String(localized: "The API key is invalid — enter it again"))
                case 429:       self.searchFailure = .request(String(localized: "Too many requests, try again later"))
                default:        self.searchFailure = .request(String(localized: "Server Error (\(http.statusCode))"))
                }
            } catch is CancellationError {
                // 正常取消
            } catch {
                if !Task.isCancelled { self.searchFailure = .request(String(localized: "Network error: \(error.localizedDescription)")) }
            }
        }
    }

    private func buildURL(params: PixabaySearchParams, page: Int) -> URL? {
        var c = URLComponents(string: "https://pixabay.com/api/videos/")
        var q: [URLQueryItem] = [
            .init(name: "key",        value: apiKey),
            .init(name: "per_page",   value: "\(params.perPage)"),
            .init(name: "page",       value: "\(page)"),
            .init(name: "order",      value: params.order.rawValue),
            .init(name: "safesearch", value: String(params.safeSearch))
        ]
        if !params.query.trimmingCharacters(in: .whitespaces).isEmpty {
            q.append(.init(name: "q", value: params.query))
        }
        if params.category != .all {
            q.append(.init(name: "category", value: params.category.rawValue))
        }
        if params.videoType != .all { q.append(.init(name: "video_type", value: params.videoType.rawValue)) }
        if params.minWidth > 0 { q.append(.init(name: "min_width", value: String(params.minWidth))) }
        if params.minHeight > 0 { q.append(.init(name: "min_height", value: String(params.minHeight))) }
        if params.editorsChoice { q.append(.init(name: "editors_choice", value: "true")) }
        c?.queryItems = q
        return c?.url
    }

    private func prefetchThumbnailImages(for indices: [Int], visibleIDs: Set<Int>, request target: ThumbnailRequest) {
        var candidates: [(Int, String, URL)] = []
        candidates.reserveCapacity(indices.count)
        // Keep a near->visible lease until it leaves both sets, so its newly
        // visible card has time to join the existing producer.
        var nextIDs = visibleIDs
        nextIDs.reserveCapacity(visibleIDs.count + indices.count)
        for index in indices {
            let item = items[index]
            guard let source = item.thumbnailURLSource else { continue }
            let url: URL?
            // Reuse only the original URL text of this live prefetch.
            if let previous = thumbnailPrefetches[item.id],
               previous.source.utf8.elementsEqual(source.utf8) {
                url = previous.url
            } else {
                url = URL(string: source)
            }
            if let url {
                candidates.append((item.id, source, url))
                nextIDs.insert(item.id)
            }
        }
        for (id, request) in thumbnailPrefetches where !nextIDs.contains(id) {
            request.task.cancel()
            thumbnailPrefetches.removeValue(forKey: id)
        }
        for (id, source, url) in candidates {
            let previous = thumbnailPrefetches[id]
            if let current = previous, current.url == url, current.request == target {
                if !current.completed || OnlineImageThumbnailCache.shared.hasReadyImage(for: url, request: target) { continue }
            }
            previous?.task.cancel()
            let requestID = UUID()
            let task = Task { [weak self] in
                let generation = await OnlineImageThumbnailCache.shared.publicationGeneration()
                // A terminal bad source is retained until source/tier or clear
                // changes; a successfully decoded image can be preheated again
                // after memory eviction without another network fetch.
                let sameSource = previous?.url == url && previous?.request == target
                let suppressFailure = sameSource && previous?.failed == true && previous?.generation == generation
                let failed: Bool
                if suppressFailure { failed = true }
                else { failed = await OnlineImageThumbnailCache.shared.image(for: url, request: target, priority: .prefetch) == nil }
                guard !Task.isCancelled, let self, self.thumbnailPrefetches[id]?.id == requestID else { return }
                self.thumbnailPrefetches[id]?.completed = true
                self.thumbnailPrefetches[id]?.failed = failed
                self.thumbnailPrefetches[id]?.generation = generation
            }
            thumbnailPrefetches[id] = ThumbnailPrefetch(id: requestID, source: source, url: url, request: target, task: task)
        }
    }
}
