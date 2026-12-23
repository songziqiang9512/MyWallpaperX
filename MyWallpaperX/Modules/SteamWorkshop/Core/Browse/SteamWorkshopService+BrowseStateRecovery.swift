import Foundation

extension SteamWorkshopService {
    /// Uncovered document viewport coordinates: zero is the real top even
    /// when AppKit places the native clip origin below an overlapping toolbar.
    func updateBrowserScrollMetrics(
        offsetY: CGFloat,
        contentHeight _: CGFloat,
        viewportHeight _: CGFloat
    ) {
        currentBrowserScrollOffsetY = offsetY
    }

    func consumePendingBrowserScrollRestoreOffset() {
        pendingBrowserScrollRestoreOffset = nil
    }

    func clearAllCachedState(completion: (@Sendable () -> Void)? = nil) {
        invalidateInstalledLibrarySnapshot()
        browserFetchTask?.cancel()
        browserFetchTask = nil
        cancelSelectedItemDetailRefresh()
        // 只清浏览态与派生缓存。账号会话（signOut 会删 Keychain 持久
        // 凭据）与进行中的下载不属于"清除缓存"，不得在此隐藏执行；
        // 确认弹窗的清理清单与实际行为保持一致。
        steamAuth.cancelPendingAuthentication()

        SteamWorkshopDownloadThumbnailPipeline.shared.invalidateCachedResults()
        // Retire analysis-memo publication before detaching its disk root.
        retireWebAuthorCachesForClear()
        // ItemDetails is already inside this owned cache root. Detach it once;
        // utility deletion must never revisit the path used by new requests.
        let directory = cacheDirectoryURL
        let retired = directory.appendingPathExtension("clear-" + UUID().uuidString)
        let detached: Bool
        do { try FileManager.default.moveItem(at: directory, to: retired); detached = true }
        catch { detached = false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        SteamWorkshopPreviewImageCache.shared.clearAll {
            DispatchQueue.global(qos: .utility).async {
                if detached { try? FileManager.default.removeItem(at: retired) }
                if let completion { DispatchQueue.main.async(execute: completion) }
            }
        }

        steamKitBrowseStore.clear()
        retainedBrowseSections.removeAll()
        browserItems = []
        displayedBrowserItems = []
        pendingBrowserScrollRestoreOffset = nil
        browserState = .idle
        isRefreshingBrowserFeed = false
        previewReloadToken += 1
        isLoadingMoreBrowserItems = false
        hasMoreBrowserItems = true
        browserLoadMoreFailureMessage = nil
        browserLoadMoreRetryAfter = .distantPast
        selectedBrowserItem = nil
        selectedBrowserItemError = nil
        isRefreshingSelectedBrowserItem = false
        currentWorkshopItemID = nil
        currentPageTitle = String(localized: "Steam Workshop")
        downloads = []
        selectedDownloadInspectorItem = nil
        selectedDownloadDetailItem = nil
        selectedDownloadDetailError = nil
        isRefreshingSelectedDownloadDetailItem = false
        downloadError = nil
        // Progress and active IDs belong to the still-running download, not
        // the browse cache. Its next receipt must keep the same attempt.
        let liveDownloads = liveProgressJobKeys()
        let liveIDs = Set(liveDownloads.keys)
        if activeDownloadItemIDs != liveIDs { activeDownloadItemIDs = liveIDs }
        downloadProgressStore.removeAll(except: liveDownloads)

        browseContext = .discovery
        authorReturnContext = nil
        isUpdatingBrowserQueryProgrammatically = true
        browserQuery = ""
        isUpdatingBrowserQueryProgrammatically = false
        suppressAutomaticBrowseNavigation = true
        browserContentMode = .all
        source = .featured
        personalSort = .subscriptionDate
        trendingWindow = .week
        facetFilters = .none
        suppressAutomaticBrowseNavigation = false

        navigationVersion += 1
        currentPageTitle = browseContext.title
        statusMessage = String(localized: "Steam Workshop has been reset to its initial state.")
        // The unified grid no longer owns a didMoveToWindow reload. Cache
        // clearing is the explicit refresh intent; use the original single-flight
        // source scan once, independently of later queries or page changes.
        reloadInstalledItems()
    }

    private func liveProgressJobKeys() -> [String: String] {
        guard let account = currentSteamDownloadAccount, !activeDownloadTasks.isEmpty else { return [:] }
        var keys: [String: String] = [:]
        for job in downloadJobStore.jobs where job.accountSteamId == account {
            let itemID = job.workshopItemId
            guard !removingDownloadIDs.contains(itemID), let key = activeDownloadJobKeysByItemID[itemID],
                  let worker = activeDownloadTasks[key], key == "\(job.id)-\(job.attempt)" else { continue }
            switch job.state {
            case .running, .staged, .committing:
                if !worker.isCancelled { keys[itemID] = key }
            case .completed:
                // The commit is durable; the worker may still owe the installed row.
                if let progress = downloadProgressStore.snapshot(for: itemID),
                   progress.jobKey == key, progress.phase == .saving { keys[itemID] = key }
            default:
                break
            }
        }
        return keys
    }
}
