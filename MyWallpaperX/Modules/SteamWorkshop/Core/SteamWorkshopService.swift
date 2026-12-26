//
//  SteamWorkshopService.swift
//  MyWallpaperX
//

import Foundation
import AppKit
import Combine
@MainActor
final class SteamWorkshopService: ObservableObject {
    static let shared = SteamWorkshopService()

    // MARK: - Browser feed state

    @Published var browserItems: [SteamWorkshopBrowserItem] = [] {
        didSet { updateDisplayedBrowserItems() }
    }
    @Published var displayedBrowserItems: [SteamWorkshopBrowserItem] = []
    @Published var pendingBrowserScrollRestoreOffset: CGFloat?
    @Published var browserState: SteamWorkshopBrowserLoadState = .idle
    /// SK-helper-idle-reap：浏览面板可见需求计数——「浏览 UI 活跃」的唯一 owner。
    /// AppKitSteamWorkshopBrowserView 按窗口显隐、最小化与挂载变化经
    /// noteBrowsePanelAttached/Detached 配对增减；> 0 即面板对用户可见，空闲回收绝不
    /// 触发。加载态 browserState 只反映取页进度（.loaded/.failed 停留在最后值，
    /// 仅 clearAllCachedState 回置 .idle），不得用作面板可见性代理。
    private(set) var browsePanelAttachmentCount = 0

    /// 浏览面板当前是否对用户可见。
    var isBrowsePanelOpen: Bool { browsePanelAttachmentCount > 0 }

    /// 浏览视图获得可见需求（AppKitSteamWorkshopBrowserView 唯一产生者）。
    func noteBrowsePanelAttached() {
        browsePanelAttachmentCount += 1
    }

    /// 浏览视图撤销可见需求（同上唯一产生者）。无配对撤销不得把计数推负——负数会让
    /// 下一次真实进窗停在 0，面板可见却被判休眠（fail-deadly 方向）。
    func noteBrowsePanelDetached() {
        browsePanelAttachmentCount = max(0, browsePanelAttachmentCount - 1)
    }
    @Published var isRefreshingBrowserFeed = false
    @Published var previewReloadToken: Int = 0
    @Published var isLoadingMoreBrowserItems = false
    @Published var hasMoreBrowserItems = true
    /// 追加页失败只发布展示状态；已加载页、页码与查询 generation 仍由
    /// `SteamKitBrowseStore` 唯一持有。非 nil 时网格底部提供显式重试。
    @Published var browserLoadMoreFailureMessage: String?
    // The viewport builds only positions, never records or file/access facts.
    // Invalidate before intent reconciliation, which can publish again.
    private var gridDownloadPositions: [String: Int] = [:]
    private var indexedDownloadCount = 0
    @Published var downloads: [SteamWorkshopDownloadRecord] = [] {
        didSet {
            gridDownloadPositions = [:]
            indexedDownloadCount = 0
            refreshDownloadIntentProjection()
        }
    }

    /// Library cards, covers and inspectors may borrow an already-warm
    /// browser position, never build the prefix or cache a source record.
    @inline(__always)
    func libraryDownloadRecord(for reference: WallpaperReference) -> SteamWorkshopDownloadRecord? {
        // For a short prefix the original byte scan is as cheap as probing.
        if indexedDownloadCount >= 128, let index = gridDownloadPositions[reference.sourceID],
           reference.matchesSourceID(downloads[index].id) {
            return downloads[index]
        }
        return reference.firstMatchingSource(in: downloads, id: { $0.id })
    }

    /// Visible cards never wait for, or pay to build, the prefetch index.
    func gridDownloadRecord(for itemID: String, prefetch: Bool = false) -> SteamWorkshopDownloadRecord? {
        if !prefetch, indexedDownloadCount == 0 { return latestDownloadRecord(for: itemID) }
        let rows = downloads
        // Swift String equality can fold distinct UTF-8 spellings. On a
        // collision, search from the beginning for the first exact row.
        if let index = gridDownloadPositions[itemID] {
            return rows[index].id.utf8.elementsEqual(itemID.utf8) ? rows[index] : latestDownloadRecord(for: itemID)
        }
        guard indexedDownloadCount < rows.count else { return nil }
        guard prefetch else { return latestDownloadRecord(for: itemID) }
        let remaining = indexedDownloadCount..<rows.count
        let found = remaining.first { rows[$0].id == itemID && rows[$0].id.utf8.elementsEqual(itemID.utf8) }
        let end = found.map { $0 + 1 } ?? rows.count
        gridDownloadPositions.reserveCapacity(end)
        let inspected = (indexedDownloadCount..<end).lazy.map { (rows[$0].id, $0) }
        gridDownloadPositions.merge(inspected, uniquingKeysWith: { first, _ in first })
        indexedDownloadCount = end
        return found.map { rows[$0] }
    }
    var removingDownloadIDs: Set<String> = []
    /// M0.5：最近一次"设为壁纸/播放"pending 的记录 ID。点击立即置位
    /// （≤1 runloop turn 渲染加载态）；新选择或 Stop 撤销上一条。
    /// 原 Scene launch 终态、带记录的 runtime 切换和 video/web 发送兜底仍清除。
    @Published private(set) var launchPendingRecordID: String?
    /// Cancelling or replacing a launch also retires its pending UI updates.
    private(set) var webLaunchIntentGeneration: UInt64 = 0
    @Published var hasCompletedInstalledLibraryLoad = false
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    var prepareWebPlaybackProcess: ((WallpaperPlaybackSequence.Pending) -> WebPlaybackProcessPreparation?)?
    var cancelWebProcessPreparation: (() -> Void)?
    var webLaunchPreparationTask: Task<Void, Never>?
    /// App injects the existing product Video ticket before import preparation.
    var prepareVideoPlaybackIntent: ((WallpaperReference, WallpaperPlaybackSequence.Pending?) -> ImportedVideoPlaybackAdmission?)?
    /// Claims the product selection before asynchronous Scene resource lookup.
    /// Waits for exact product tickets to release Scene download resources.
    var prepareSceneDownloadRemoval: ((String, @escaping (Bool) -> Void) -> Void)?
    var prepareScenePlaybackIntent: ((String, Bool, WallpaperPlaybackSequence.Pending?) -> (intentEpoch: UInt64, isCurrent: () -> Bool, cancel: () -> Void)?)?

    @discardableResult
    func advanceWebLaunchIntentGeneration() -> UInt64 {
        webLaunchPreparationTask?.cancel()
        webLaunchPreparationTask = nil
        cancelWebProcessPreparation?()
        cancelWebProcessPreparation = nil
        webLaunchIntentGeneration &+= 1
        return webLaunchIntentGeneration
    }

    func isLaunchPending(_ recordID: String) -> Bool {
        launchPendingRecordID == recordID
    }

    func markLaunchPending(recordID: String) {
        launchPendingRecordID = recordID
    }

    func clearLaunchPending(matching recordID: String? = nil) {
        if let recordID, launchPendingRecordID != recordID { return }
        launchPendingRecordID = nil
    }
    @Published var browserContentMode: SteamWorkshopBrowserContentMode = .all {
        didSet { if !suppressAutomaticBrowseNavigation { navigateToBrowse() } }
    }
    @Published var source: SteamWorkshopSource = .featured {
        didSet {
            if !browseContext.isAuthorWorkshop {
                currentPageTitle = source.pageTitle
                browserSectionTitle = source.pageTitle
            }
            NotificationCenter.default.post(
                name: .steamWorkshopBrowseContextDidChange,
                object: nil,
                userInfo: ["isAuthorWorkshop": browseContext.isAuthorWorkshop, "title": source.pageTitle]
            )
            if !suppressAutomaticBrowseNavigation { navigateToBrowse() }
        }
    }
    @Published var personalSort: SteamWorkshopPersonalSort = .subscriptionDate {
        didSet { if !suppressAutomaticBrowseNavigation { navigateToBrowse() } }
    }
    @Published var discoverySearchOrder = SteamWorkshopSearchOrder()
    @Published var browserQuery: String = "" {
        didSet {
            if discoverySearchOrder != .init(), browserQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discoverySearchOrder = .init()
            }
            guard !isUpdatingBrowserQueryProgrammatically else { return }
            handleBrowserQueryChanged()
        }
    }
    @Published var trendingWindow: SteamWorkshopTrendingWindow = .week {
        didSet { if !suppressAutomaticBrowseNavigation { navigateToBrowse() } }
    }
    /// 浏览分面筛选唯一 Owner（类型/分级/分辨率/分类）。空值 = 不筛选；
    /// 任一变化重置浏览键并重取第一页。
    @Published var facetFilters: SteamWorkshopBrowseFacetFilters = .none {
        didSet { if !suppressAutomaticBrowseNavigation { navigateToBrowse() } }
    }
    @Published var statusMessage: String = String(localized: "The Browse page uses SteamKit structured data to show Wallpaper Engine Workshop content.")
    /// Browsing was refused because the account is not signed in; drives toolbar attention.
    @Published var browsingNeedsSignIn: Bool = false
    @Published var currentWorkshopItemID: String?
    @Published var currentPageTitle: String = String(localized: "Steam Workshop")
    @Published var browserSectionTitle: String = String(localized: "Steam Workshop")
    @Published var isBrowsingAuthorWorkshop = false
    @Published var activeAuthorWorkshopName: String?
    @Published var navigationVersion: Int = 0

    /// SK1.2：Steam helper 生命周期客户端。模块统一持有；spawn 由首次结构化
    /// 公开查询、用户登录动作或已授权恢复触发。本地库启动不预取、不产生
    /// helper 进程；不接 playback multiplexer，不承担播放控制。
    private(set) var steamServiceClient = SteamServiceClient()

    /// SK2.2：新登录路线（SteamKit）权威。登录面板与工具栏账号状态的数据源。
    private(set) lazy var steamAuth = SteamAuthRoute(client: steamServiceClient)

    /// SK3.2：新浏览 route 的键控取页状态（QueryKey/generation）。
    private(set) lazy var steamKitBrowseStore = SteamKitBrowseStore(
        queryClient: steamWorkshopQueryClient
    )

    /// SK3.3：统一查询消费入口（个人列表、订阅状态与写入、详情批）。
    private(set) lazy var steamWorkshopQueryClient = SteamWorkshopQueryClient(
        client: steamServiceClient
    )

    private(set) lazy var steamSubscriptions: SteamWorkshopSubscriptionStore = {
        let store = SteamWorkshopSubscriptionStore(
            identity: { [weak self] in
                guard let self, self.steamAuth.isOnline else { return nil }
                return self.steamServiceClient.accountEpoch
            },
            read: { [weak self] id in
                guard let self else { throw CancellationError() }
                let states = try await self.steamWorkshopQueryClient.subscriptionStates(ids: [id])
                guard let value = states[id] else { throw SteamServiceClient.RequestError.helperError(code: "protocolMismatch", message: String(localized: "Subscription status is missing.")) }
                return value
            },
            write: { [weak self] id, desired in
                guard let self else { throw CancellationError() }
                try await self.steamWorkshopQueryClient.setSubscription(workshopId: id, subscribe: desired)
            }
        )

        store.didReconcileWrite = { [weak self] id, subscribed in
            self?.reconcileSubscriptionWrite(itemID: id, isSubscribed: subscribed)
        }
        return store
    }()

    /// SK4.1：下载任务单一权威（队列/去重/状态机/持久化）。旧 queued/
    /// pending 数组真值已移除，各入口读同一投影。
    private(set) lazy var downloadJobStore = SteamDownloadJobStore()

    /// SK-helper-idle-reap：空闲回收策略。internal setter 供同模块唯一装配方
    /// （SteamWorkshopService+HelperIdleReaping.swift）写入。
    var helperIdleReaper: SteamHelperIdleReaper?

    /// SK4.1：出队重建执行请求所需的内存载荷映射（不入任务文件）。
    var steamJobItemPayloads: [String: SteamWorkshopPendingDownloadRequest] = [:]

    /// SK2.3：唯一登录面板入口。重复调用聚焦同一面板，不产生第二个认证流。
    func showLoginPanel() {
        SteamLoginPanelController.shared.show(auth: steamAuth)
    }

    /// SK2.3：记住登录偏好开启时的启动静默恢复（有界、无 UI、无弹窗）。
    /// 恢复到不同账号立即登出（不存错账号）；明确拒绝才标过期并删令牌；
    /// 网络失败保留令牌下次再试。
    func restoreSavedSteamSessionIfAuthorized() {
        guard UserDefaults.standard.bool(forKey: SteamWorkshopTokenStore.rememberPreferenceKey),
              SteamWorkshopTokenStore.isRestoreAuthorized,
              let saved = SteamWorkshopTokenStore.load() else { return }
        let scheduledEpoch = steamAuth.client.accountEpoch
        Task { @MainActor [weak self] in
            guard let self, self.steamAuth.client.accountEpoch == scheduledEpoch else { return }
            let restoreEpoch = scheduledEpoch + 1
            do {
                let steamId = try await self.steamAuth.restore(
                    refreshToken: saved.refreshToken,
                    accountName: saved.accountName,
                    expectedSteamId: saved.steamId
                )
                guard self.steamAuth.client.accountEpoch == restoreEpoch else { return }
                if saved.accountName.isEmpty == false {
                    self.statusMessage = String(localized: "Steam sign-in restored (\(saved.accountName)).")
                }
                _ = steamId
            } catch is CancellationError {
                return
            } catch {
                guard self.steamAuth.client.accountEpoch == restoreEpoch ||
                    (self.steamAuth.client.accountEpoch == restoreEpoch + 1 && self.steamAuth.expired) else { return }
                // 账号不一致与过期都删令牌+标过期，但文案区分（不能匹配
                // localizedDescription——Swift 枚举错误默认不含关联 message）。
                var mismatch = false
                if case let .helperError(code, _) = error as? SteamServiceClient.RequestError,
                   code == "accountMismatch" {
                    mismatch = true
                }
                switch SteamAuthRoute.disposition(for: error) {
                case .deleteToken:
                    self.statusMessage = mismatch
                        ? String(localized: "The saved login doesn’t match the actual account, so restoring stopped. Sign in again.")
                        : String(localized: "The saved Steam login has expired. Sign in again with “Sign In to Steam” in the toolbar.")
                    if self.steamAuth.tokenDeletionFailed {
                        self.statusMessage += String(localized: " Automatic restore has been disabled, but Keychain cleanup failed.")
                    }
                case .keepToken:
                    self.statusMessage = String(localized: "The saved Steam sign-in can’t be restored right now (network issue). Sign-in details are kept and will be retried at next launch.")
                }
            }
        }
    }

    /// SK2.3：退出登录 = 新路线登出（epoch 递增+令牌清理）。
    /// 有活动/排队任务时先说明一次；本地文件与当前壁纸不受影响。
    func signOutEverywhere() {
        let accountEpoch = steamAuth.client.accountEpoch, accountID = steamAuth.steamId
        let hasActiveDownloads = !activeDownloadTasks.isEmpty || downloadJobStore.queuedCount > 0
        if hasActiveDownloads {
            let alert = NSAlert()
            alert.messageText = String(localized: "Sign Out of Steam?")
            alert.informativeText = String(localized: "Downloads in progress and queued will be stopped. Downloaded files and the current wallpaper aren’t affected.")
            alert.addButton(withTitle: String(localized: "Sign Out"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if runAppAlert(alert) != .alertFirstButtonReturn { return }
        }
        guard steamAuth.client.accountEpoch == accountEpoch, steamAuth.steamId == accountID else { return }
        Task { @MainActor [weak self] in
            guard let self, self.steamAuth.client.accountEpoch == accountEpoch,
                  self.steamAuth.steamId == accountID else { return }
            self.cancelDownloadImmediately(showFeedback: false)
            // SK4.1：队列真值在 JobStore——取消全部任务并清理对应投影。
            self.pausedDownloadItemIDs.removeAll()
            for workshopID in self.downloadJobStore.cancelAll() {
                self.removeTransientRecord(id: workshopID)
                self.steamJobItemPayloads.removeValue(forKey: workshopID)
            }
            if !self.downloadJobStore.lastSaveSucceeded {
                self.downloadError = String(localized: "The cancellation queue couldn’t be saved. Task execution has stopped; check the disk and try again.")
            }
            let cleared = await self.steamAuth.signOut()
            guard self.steamAuth.client.accountEpoch == accountEpoch + 1, self.steamAuth.phase == .idle else { return }
            self.statusMessage = cleared ? String(localized: "Signed out of Steam.")
                : String(localized: "Signed out and automatic restore disabled, but the old token couldn’t be removed from Keychain.")
        }
    }

    /// Only explicit protected actions open login; browsing/refresh never do.
    /// The original action is not replayed after authentication.
    func presentSteamLoginForUserAction(context: String) {
        statusMessage = ""
        showLoginPanel()
    }

    // MARK: - Download and Inspector state

    @Published var activeDownloadItemIDs: Set<String> = []
    @Published var downloadError: String?
    @Published var selectedDownloadInspectorItem: SteamWorkshopBrowserItem?
    @Published var selectedDownloadDetailItem: SteamWorkshopBrowserItem?
    @Published var selectedBrowserItem: SteamWorkshopBrowserItem?
    @Published var isRefreshingSelectedDownloadDetailItem = false
    @Published var isRefreshingSelectedBrowserItem = false
    @Published var selectedDownloadDetailError: String?
    @Published var selectedBrowserItemError: String?

    // MARK: - Web runtime state

    var webProjectDescriptorCache: [String: CachedWebProjectDescriptor] = [:]
    var activeWebPropertySecurityScopedURLs: [String: URL] = [:]
    var scenePropertyRenderTask: Task<Void, Never>?
    var scenePropertyCommandRevision: UInt64 = 0
    var scenePropertyEditRevisions: [String: UInt64] = [:]
    var pendingSceneTextureProperties: [String: SceneTexturePropertyPending] = [:]
    var pendingSceneShortcutProperties: [String: SceneShortcutPropertyPending] = [:]

    // MARK: - Runtime tasks and processes

    var browserFetchTask: Task<Void, Never>?
    var browserLoadMoreRetryAfter: Date = .distantPast
    /// 稀疏筛选下连续无新增可见项的自动续载页数（见 maxConsecutiveEmptyLoadMorePages）。
    var consecutiveEmptyLoadMorePages = 0

    // MARK: - Shared infrastructure

    var cancellables = Set<AnyCancellable>()
    /// Shared preference owner for Scene property values and security-scoped
    /// texture bookmarks. This is independent of the retired acquisition
    /// backend and preserves the isolated defaults suite used by runtime gates.
    let defaults: UserDefaults = {
#if DEBUG
        if let suiteName = SteamWorkshopService.isolatedDebugDefaultsSuiteName() {
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                preconditionFailure("Unable to create Debug defaults suite")
            }
            NSLog("MWX DEBUG DEFAULTS: suite=%@", suiteName)
            return defaults
        }
#endif
        return .standard
    }()
    let maximumConcurrentDownloads = 2
    var activeDownloadJobKeysByItemID: [String: String] = [:]
    var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    var downloadStopByJobKey: [String: SteamWorkshopDownloadStop] = [:]
    /// steam-ux-0：已持久写回 queued 的用户暂停项（仅限本次会话）。
    /// 暂停任务以 queued 状态保留完整 staging 恢复身份；出队跳过本集合，
    /// 恢复即移出并复用既有出队路径。重启后按普通 queued 任务自然续跑。
    var pausedDownloadItemIDs: Set<String> = []
    var libraryCopyJobKey: String?
    var libraryCopyWaiters: [String: AsyncStream<Void>.Continuation] = [:]
    let downloadProgressStore = SteamWorkshopDownloadProgressStore()
    let steamLibraryVersionLeaseRegistry = SteamWorkshopLibraryVersionLeaseRegistry()
    var libraryVersionReclamationTask: Task<Void, Never>?
    var terminalDownloadCleanupTask: Task<Void, Never>?
    // A deletion or publication can invalidate a scan without requesting another one.
    var installedLibraryScanGeneration = 0
    var installedLibraryScanTask: Task<Void, Never>?
    var installedLibraryRescanRequested = false
    var selectedItemDetailTask: Task<Void, Never>?
    /// Item ID of the in-flight `selectedItemDetailTask`. A live refresh for
    /// the same item is reused instead of cancelled and re-issued (rapid
    /// detail-panel re-opens re-fetched the same SteamKit details each time).
    var inFlightDetailItemID: String?
    var authorReturnContext: SteamWorkshopAuthorReturnContext?
    var authorWorkshopReturnDestination: SteamWorkshopAuthorReturnDestination? { authorReturnContext?.destination }
    var retainedBrowseSections: [SteamWorkshopBrowseSection: SteamWorkshopDiscoveryBrowseSnapshot] = [:]
    var currentBrowserScrollOffsetY: CGFloat = 0
    var isUpdatingBrowserQueryProgrammatically = false
    var suppressAutomaticBrowseNavigation = false
    var browseContext: SteamWorkshopBrowseContext = .discovery {
        didSet {
            browserSectionTitle = browseContext.isAuthorWorkshop ? browseContext.title : source.pageTitle
            isBrowsingAuthorWorkshop = browseContext.isAuthorWorkshop
            if case let .authorWorkshop(authorName, _) = browseContext {
                activeAuthorWorkshopName = authorName
            } else {
                activeAuthorWorkshopName = nil
            }
            updateDisplayedBrowserItems()
            NotificationCenter.default.post(
                name: .steamWorkshopBrowseContextDidChange,
                object: nil,
                userInfo: [
                    "isAuthorWorkshop": browseContext.isAuthorWorkshop,
                    "title": browseContext.title
                ]
            )
        }
    }

    // MARK: - Lifecycle

    private init() {
#if DEBUG
        let isIsolatedWebSampleRun = ProcessInfo.processInfo.arguments.contains("--mwx-debug-run-web-workshop-id")
            || ProcessInfo.processInfo.arguments.contains("--mwx-debug-web-startup-report")
#else
        let isIsolatedWebSampleRun = false
#endif
        if !isIsolatedWebSampleRun {
            restoreSavedSteamSessionIfAuthorized()
        }
        // 整库扫描（recoverPublications + 三库枚举 + 每条 project.json 读取）
        // 不再在 init 同步执行：启动重放只需要单条记录（走
        // installedRecordForLaunchReplay 快路径），完整扫描由装配层在主窗口
        // 激活后经 performStartupLibraryReloadIfNeeded 补跑。
        restoreInstalledLibrarySnapshot()
        refreshDownloadIntentProjection()
        // Public discovery is demand-loaded by prepareForBrowserEntry(). Keep
        // local-library startup free of helper/network work; an authorized
        // saved-session restore above remains the sole intentional exception.
        installLaunchPendingObservers()
        observeSteamAccountIdentityForPersonalSources()
        observeDownloadJobStoreForProjection()
        installHelperIdleReaping()
    }

    /// D7：JobStore 是失败意图的持久 owner（弹窗清除、删除移除意图、重试推进
    /// attempt 都只改 JobStore），这些变化不经过 `downloads` didSet。历史清除
    /// 与过期修剪也可能只发布 history，因此两类事件合流后刷新同一源投影。
    private func observeDownloadJobStoreForProjection() {
        Publishers.Merge(
            downloadJobStore.$jobs.dropFirst().map { _ in () },
            downloadJobStore.$history.dropFirst().map { _ in () }
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshDownloadIntentProjection()
            }
            .store(in: &cancellables)
    }

    /// 启动重放单记录快路径：按 itemID 定向读取已发布元数据
    /// （publishedMetadata(matchingItemID:) 只读索引里那一条 JSON），复用与
    /// 整库扫描相同的 buildInstalledRecord 构造该条安装记录。命中时把记录
    /// 并入 downloads 投影，重放窗口内 latestDownloadRecord 等既有消费方
    /// （web 网络桥解析、跨引擎轮换）照常工作；miss（未发布/不可用/未安装）
    /// 返回 nil，由调用方走既有降级路径。这里没有完整索引：声明依赖按 ID
    /// 定向读取当前发布指针，缺少托管依赖时沿原遗留目录链解析。
    /// 完整库初次就绪前不为播放递归统计容量，后台扫描回填排序值。
    func installedRecordForLaunchReplay(itemID: String) -> SteamWorkshopDownloadRecord? {
        let snapshots = (try? loadManagedDownloadSnapshots(
            requireComplete: false,
            matchingItemID: itemID
        )) ?? [:]
        guard let snapshot = snapshots[itemID],
              let commit = snapshot.commit,
              SteamWorkshopLibraryTransaction.isAvailable(commit, libraryRoot: steamDownloadLibraryRootURL),
              let record = Self.scanBuildInstalledRecord(from: snapshot, legacyDirectory: snapshot.legacyFolderURL,
                  fallbackProject: nil, fallbackIdentifier: snapshot.item.id,
                  managedSnapshots: nil, context: installedLibraryScanContext(),
                  includeDirectoryBytes: hasCompletedInstalledLibraryLoad) else {
            return nil
        }
        upsertInstalledDownloadRecord(record)
        return record
    }

    func upsertInstalledDownloadRecord(_ record: SteamWorkshopDownloadRecord) {
        if let index = downloads.firstIndex(where: { $0.id.utf8.elementsEqual(record.id.utf8) }) {
            if downloads[index] != record { downloads[index] = record }
        } else {
            var updated = downloads
            // Reserve once before editing the independent result; sorting it
            // in place avoids copying the wide records a second time.
            updated.reserveCapacity(updated.count + 1)
            updated.append(record)
            updated.sort { $0.updatedAt > $1.updatedAt }
            downloads = updated
        }
    }

    /// 完整整库扫描补跑开关：init 已不再同步扫描，装配层在主窗口激活让出
    /// 首帧后调用本方法补跑一次；先到者赢，重复调用为 no-op。
    private var isStartupLibraryReloadPending = true

    func performStartupLibraryReloadIfNeeded() {
        guard isStartupLibraryReloadPending else { return }
        isStartupLibraryReloadPending = false
        reloadInstalledItems()
    }

    private static func isolatedDebugDefaultsSuiteName() -> String? {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--mwx-debug-user-defaults-suite"),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        let suiteName = arguments[index + 1]
        precondition(
            suiteName.hasPrefix("com.songziqiang.MyWallpaperX.Debug."),
            "Debug defaults suite must use the MyWallpaperX Debug namespace"
        )
        return suiteName
#else
        return nil
#endif
    }

    /// SK3.3（§3.3/§3.2）：账号身份变化（登录成功/登出/在线换号）即失效当前
    /// 个人来源视图——旧账号的私有列表与空态不得展示给新账号；在线换号沿
    /// 原来源重读，登出回公共来源。navigateToBrowse 递增 navigationVersion，
    /// 在飞的旧账号取页/追加页按 navigationVersion+generation 双守卫判废。
    private func observeSteamAccountIdentityForPersonalSources() {
        steamAuth.$steamId
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // 账号身份变化即刷新下载页失败投影：合成与历史判定都按现役账号
                // 隔离，旧账号的失败意图不得展示给新账号（D7 跨账号不接管）。
                self.refreshDownloadIntentProjection()
                self.processNextQueuedDownloadIfPossible()
                self.invalidatePersonalBrowseSnapshot(discard: true)
                guard self.source.isPersonal else { return }
                if !self.steamAuth.isOnline {
                    if self.isBrowsingAuthorWorkshop { self.returnToDiscoveryBrowse(selectOrigin: false) }
                    self.enterBrowseSection(.discovery, loadIfNeeded: self.isBrowsePanelOpen)
                } else {
                    self.navigateToBrowse()
                }
            }
            .store(in: &cancellables)
    }

    private func refreshDownloadIntentProjection() {
        // JobStore remains the sole durable intent owner. Publish only changed
        // source facts; unified Query owns page filtering, search and sorting.
        // downloads didSet reentry converges after the merged value is installed.
        let merged = downloadsWithFailedIntents(from: downloads)
        if merged != downloads { downloads = merged }
    }
}
