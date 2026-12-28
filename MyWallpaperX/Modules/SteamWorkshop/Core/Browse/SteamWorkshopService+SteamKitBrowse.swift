//
//  SteamWorkshopService+SteamKitBrowse.swift
//  MyWallpaperX
//

import Foundation

// SK6.2：SteamKit 统一查询是唯一浏览执行权，没有双后端设置或同请求
// fallback。
// 合同（§4.1）：
// - QueryKey（排序/标签/搜索/时间窗）+ generation：条件变化重置分页；
//   逆序/迟到响应按 generation 丢弃，已有页不清空。
// - 同 key 刷新不闪回空白（保留旧页，轻量刷新状态）。
// - 追加页失败保留已有页、冷却后滑动重试；三页以上按 ID 去重。
// - `days` 是 trend 排序的远端排名区间，不是发布时间过滤；由 QueryKey
//   贯穿 Swift IPC 到 helper，不得按 timeCreated 删除已返回作品。分面筛选
//   （类型/分级/分辨率/分类）已于 2026-09-16 经 `taggroups` 实测开放：discovery 服务端执行（面内 OR、
//   跨面 AND），personal 由 steamKitPersonalPostProcess 客户端后筛；作者页显示全部类型。
// - 详情批条目自带网格所需字段（标题/预览/标签/大小/更新时间），
//   打开详情面板仍走既有按 ID 补全路径。
extension SteamWorkshopService {
    /// The personal toolbar context is distinct from a strict public ID lookup within it.
    var shouldUseSteamKitPersonal: Bool { source.isPersonal && !browseContext.isAuthorWorkshop }

    var usesSteamKitPersonalFeed: Bool {
        shouldUseSteamKitPersonal && Self.workshopItemIDSearchID(from: browserQuery) == nil
    }

    func fetchBrowserItems(forceRefresh: Bool = false) {
        let key: SteamKitBrowseStore.Key
        if case .authorWorkshop(_, let workshopURL) = browseContext {
            guard let creatorSteamID = Self.creatorID(from: workshopURL) else {
                browserFetchTask?.cancel()
                browserFetchTask = nil
                browserItems = []
                browserState = .failed(String(localized: "Author ID unavailable"))
                hasMoreBrowserItems = false
                isLoadingMoreBrowserItems = false
                browserLoadMoreFailureMessage = nil
                isRefreshingBrowserFeed = false
                statusMessage = String(localized: "Couldn’t resolve this creator’s SteamID. Open the creator Workshop again from the item details.")
                return
            }
            key = steamKitBrowseStore.makeAuthorKey(creatorSteamID: creatorSteamID)
        } else if let itemID = Self.workshopItemIDSearchID(from: browserQuery) {
            key = steamKitBrowseStore.makeDetailsKey(itemID: itemID)
            currentWorkshopItemID = itemID
        } else if source.isPersonal {
            guard steamAuth.isOnline else {
                browserFetchTask?.cancel()
                browserFetchTask = nil
                steamKitBrowseStore.clear()
                browserItems = []
                browserState = .loaded
                browsingNeedsSignIn = false
                hasMoreBrowserItems = false
                isLoadingMoreBrowserItems = false
                browserLoadMoreFailureMessage = nil
                isRefreshingBrowserFeed = false
                browsingNeedsSignIn = true
                statusMessage = String(localized: "Sign in to Steam to browse the Workshop.")
                return
            }
            key = steamKitBrowseStore.makePersonalKey(
                source: source,
                accountSteamID: steamAuth.steamId,
                contentMode: browserContentMode,
                filters: facetFilters,
                search: browserQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                window: trendingWindow,
                personalSort: personalSort
            )
        } else {
            key = steamKitBrowseStore.makeKey(
                source: source,
                contentMode: browserContentMode,
                filters: facetFilters,
                search: browserQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                window: trendingWindow,
                searchOrder: discoverySearchOrder
            )
        }
        let personal = key.route == .personal
        let keyChanged = steamKitBrowseStore.currentKey != key
        if keyChanged {
            steamKitBrowseStore.resetFor(key: key)
        }
        let generation = steamKitBrowseStore.bumpGeneration()
        let expectedNavigationVersion = navigationVersion

        browserFetchTask?.cancel()
        isLoadingMoreBrowserItems = false
        browserLoadMoreFailureMessage = nil
        isRefreshingBrowserFeed = forceRefresh
        browserLoadMoreRetryAfter = .distantPast
        consecutiveEmptyLoadMorePages = 0
        if keyChanged || browserItems.isEmpty {
            browserState = .loading
            browserItems = []
            hasMoreBrowserItems = true
            switch key.route {
            case .author: statusMessage = String(localized: "Loading author's Workshop list…")
            case .details(let itemID): statusMessage = String(localized: "Loading Workshop item \(itemID) by ID…")
            case .discovery: statusMessage = String(localized: "Loading Steam Workshop…")
            case .personal:
                statusMessage = source == .mySubscriptions
                    ? String(localized: "Loading “My Subscriptions”…")
                    : String(localized: "Loading “My Favorites”…")
            }
        } else {
            // §4.1：同 key 刷新不闪回空白，旧页上方轻量状态。保留既有
            // hasMore，避免已到底的 feed 在刷新期间再次触发 loadMore。
            statusMessage = String(localized: "Refreshing…")
        }

        browserFetchTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.requestSteamKitPage(1, generation: generation, personal: personal, replacing: true)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.navigationVersion == expectedNavigationVersion,
                          generation == self.steamKitBrowseStore.generation,
                          personal ? self.shouldUseSteamKitPersonal : !self.usesSteamKitPersonalFeed else { return }
                    self.browserFetchTask = nil
                    let filtered = self.projectSteamKitPage(result)
                    self.browserItems = filtered
                    self.browserState = .loaded
                    self.browsingNeedsSignIn = false
                    self.hasMoreBrowserItems = result.hasMore
                    self.isRefreshingBrowserFeed = false
                    self.statusMessage = result.total > 0
                        ? String(localized: "Loaded \(filtered.count) of \(result.total) items.")
                        : String(localized: "Loaded \(filtered.count) items.")
                    self.appendSteamKitPartialNotice()
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.navigationVersion == expectedNavigationVersion,
                          generation == self.steamKitBrowseStore.generation else { return }
                    self.browserFetchTask = nil
                    if self.browserItems.isEmpty {
                        self.browserState = .failed(String(localized: "Loading failed: \(error.localizedDescription)"))
                    }
                    self.statusMessage = String(localized: "Loading failed. Try again later.")
                    self.isRefreshingBrowserFeed = false
                }
            }
        }
    }

    /// 稀疏交叉筛选下自动续载的上限：连续多页无新增可见项即停止自动
    /// 加载，保留远端 hasMore 与再次下滑继续入口；刷新/改键时归零。
    static let maxConsecutiveEmptyLoadMorePages = 3

    func loadMoreBrowserItemsIfNeeded() {
        guard !isLoadingMoreBrowserItems,
              // A same-key navigation keeps its old rows without the refresh
              // spinner. The first-page task still owns this generation.
              browserFetchTask == nil, !isRefreshingBrowserFeed,
              hasMoreBrowserItems,
              browserState == .loaded,
              consecutiveEmptyLoadMorePages < Self.maxConsecutiveEmptyLoadMorePages,
              Date() >= browserLoadMoreRetryAfter else {
            return
        }
        let personal = usesSteamKitPersonalFeed
        let page = steamKitBrowseStore.nextPage
        let generation = steamKitBrowseStore.bumpGeneration()
        let expectedNavigationVersion = navigationVersion
        let previousVisibleCount = browserItems.count
        browserLoadMoreFailureMessage = nil
        isLoadingMoreBrowserItems = true
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.requestSteamKitPage(page, generation: generation, personal: personal, replacing: false)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.navigationVersion == expectedNavigationVersion,
                          generation == self.steamKitBrowseStore.generation,
                          personal ? self.shouldUseSteamKitPersonal : !self.usesSteamKitPersonalFeed else { return }
                    let filtered = self.projectSteamKitPage(result)
                    self.browserItems = filtered
                    self.hasMoreBrowserItems = result.hasMore
                    if filtered.count <= previousVisibleCount {
                        self.consecutiveEmptyLoadMorePages += 1
                        if self.consecutiveEmptyLoadMorePages >= Self.maxConsecutiveEmptyLoadMorePages {
                            self.statusMessage = String(localized: "No more content yet. Scroll further or adjust the filters.")
                        }
                    } else {
                        self.consecutiveEmptyLoadMorePages = 0
                    }
                    self.isLoadingMoreBrowserItems = false
                    self.browserLoadMoreFailureMessage = self.hasMoreBrowserItems
                        && self.consecutiveEmptyLoadMorePages >= Self.maxConsecutiveEmptyLoadMorePages
                        ? String(localized: "No more content yet — keep scrolling to load more") : nil
                    self.browserLoadMoreRetryAfter = .distantPast
                    if self.hasMoreBrowserItems {
                        self.statusMessage = result.total > 0
                            ? String(localized: "Loaded \(self.browserItems.count) of \(result.total) items.")
                            : String(localized: "Loaded \(self.browserItems.count) items.")
                        self.appendSteamKitPartialNotice()
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.navigationVersion == expectedNavigationVersion,
                          generation == self.steamKitBrowseStore.generation else { return }
                    self.isLoadingMoreBrowserItems = false
                    self.hasMoreBrowserItems = true
                    self.browserLoadMoreFailureMessage = String(localized: "Load Failed · Retry")
                    self.browserLoadMoreRetryAfter = Date().addingTimeInterval(
                        Constants.loadMoreRetryCooldown
                    )
                    self.statusMessage = String(localized: "Loading the next page failed. Scrolling down again will retry.")
                }
            }
        }
    }

    private typealias BrowsePage = (items: [SteamWorkshopQueryItem], total: Int, hasMore: Bool,
                                    membership: (SteamWorkshopSubscriptionStore.MembershipObservation, [String])?)

    private func requestSteamKitPage(
        _ page: Int, generation: Int, personal: Bool, replacing: Bool
    ) async throws -> BrowsePage {
        if personal {
            let observation = steamSubscriptions.beginMembershipObservation()
            // A continuation may replay page one after a removal. Only a
            // personal initial load or refresh can ask to replace cached rows.
            let result = try await steamKitBrowseStore.fetchPersonal(
                page: page, generation: generation, replacingLoadedItems: replacing)
            return (result.items, result.total, result.hasMore, (observation, result.observedSubscribedIDs))
        }
        let result = try await steamKitBrowseStore.fetch(page: page, generation: generation)
        return (result.items, result.total, result.hasMore, nil)
    }

    private func projectSteamKitPage(_ result: BrowsePage) -> [SteamWorkshopBrowserItem] {
        if let (observation, ids) = result.membership, source == .mySubscriptions {
            steamSubscriptions.observeSubscribedIDs(ids, observation: observation)
        }
        return steamKitPostProcess(result.items).map(SteamWorkshopBrowserItem.make(from:))
    }

    /// Product detail owner after SK6.1. The helper is the only semantic data
    /// source; preview MIME probing remains a bounded media request and cannot
    /// change item identity, author, tags or subscription metadata.
    func fetchWorkshopItemViaSteamKit(
        fallback: SteamWorkshopBrowserItem
    ) async throws -> SteamWorkshopBrowserItem {
        let navigation = navigationVersion
        let page = try await steamWorkshopQueryClient.details(ids: [fallback.id])
        guard let item = page.items.first(where: { $0.publishedFileId == fallback.id }) else {
            throw SteamServiceClient.RequestError.itemUnavailable
        }
        let detailed = SteamWorkshopBrowserItem.makeDetailed(from: item, fallback: fallback)
        // Preview decoding has its own cache/loader. A MIME probe must not
        // delay semantic details or the author navigation button.
        if !Task.isCancelled, navigationVersion == navigation { Self.saveDetailCache(item: detailed) }
        return detailed
    }

    private func appendSteamKitPartialNotice() {
        if browseContext.isAuthorWorkshop {
            statusMessage += String(localized: " Search applies only to loaded items.")
        }
        if steamKitBrowseStore.currentKey?.route == .personal {
            statusMessage += String(localized: " Sorting and filtering apply only to loaded items.")
        }
        let errors = steamKitBrowseStore.partialErrors
        guard !errors.isEmpty else { return }
        let ids = errors.prefix(5).map(\.publishedFileId).joined(separator: "、")
        statusMessage += String(localized: " \(errors.count) more items are temporarily unavailable (\(ids)); refresh to retry.")
    }

    private func steamKitPostProcess(
        _ items: [SteamWorkshopQueryItem]
    ) -> [SteamWorkshopQueryItem] {
        // Discovery already applies facets on the server; author and strict ID
        // reads must not inherit discovery filters. Only personal plans filter here.
        steamKitBrowseStore.currentKey?.route == .personal ? steamKitPersonalPostProcess(items) : items
    }

    /// 个人来源按原行号筛选并稳定排序，只在最终顺序确定后取出完整条目。
    private func steamKitPersonalPostProcess(
        _ items: [SteamWorkshopQueryItem]
    ) -> [SteamWorkshopQueryItem] {
        let key = steamKitBrowseStore.currentKey
        let isSubscriptionList = key?.source == .mySubscriptions
        if isSubscriptionList { steamSubscriptions.synchronizeAccount() }
        let membership = isSubscriptionList ? steamSubscriptions.states : [:]
        let contentTypes = key?.contentTypeTags ?? []
        let search = key?.search ?? ""
        let accepts = key?.filters.personalTagFilter()
        let allVisible = membership.isEmpty && contentTypes.isEmpty && accepts == nil && search.isEmpty
        if allVisible {
            let ordered: Bool
            let remaining = items.indices.dropFirst()
            switch personalSort {
            case .subscriptionDate:
                ordered = remaining.allSatisfy { (items[$0 - 1].timeSubscribed ?? 0) >= (items[$0].timeSubscribed ?? 0) }
            case .lastUpdated:
                ordered = remaining.allSatisfy { (items[$0 - 1].timeUpdated ?? 0) >= (items[$0].timeUpdated ?? 0) }
            case .fileSize:
                ordered = remaining.allSatisfy { (items[$0 - 1].fileSize ?? 0) >= (items[$0].fileSize ?? 0) }
            case .name:
                ordered = false
            }
            if ordered { return items }
        }
        var positions = allVisible ? Array(items.indices) : items.indices.filter { index in
            if isSubscriptionList && membership[items[index].publishedFileId] == .known(false) { return false }
            if !contentTypes.isEmpty, !contentTypes.contains(where: { mode in
                items[index].tags.contains { steamWorkshopTagMatches($0, mode) }
            }) { return false }
            if let accepts, !accepts(items[index].tags) { return false }
            return search.isEmpty || items[index].title.localizedStandardContains(search)
        }
        switch personalSort {
        case .subscriptionDate:
            positions.sort { (items[$0].timeSubscribed ?? 0) > (items[$1].timeSubscribed ?? 0) }
        case .lastUpdated:
            positions.sort { (items[$0].timeUpdated ?? 0) > (items[$1].timeUpdated ?? 0) }
        case .fileSize:
            positions.sort { (items[$0].fileSize ?? 0) > (items[$1].fileSize ?? 0) }
        case .name:
            positions.sort { items[$0].title.localizedStandardCompare(items[$1].title) == .orderedAscending }
        }
        if positions.count == items.count && positions.elementsEqual(items.indices) { return items }
        return positions.map { items[$0] }
    }

}

/// 查询条目 → 网格模型：新 route 条目自带网格所需字段；缺失的详情
/// 字段（作者/描述等）在打开详情面板时由既有按 ID 补全路径填充。
extension SteamWorkshopBrowserItem {
    @MainActor static func make(from item: SteamWorkshopQueryItem) -> SteamWorkshopBrowserItem {
        let updatedDate = item.timeUpdated.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        // 复用产品唯一的大小文本，不随本机 locale 变化；不用
        // ByteCountFormatter 的本地化输出。
        let sizeText = item.fileSize.map {
            SteamWorkshopService.fileSizeText(forBytes: Int64($0))
        }
        let updatedText = updatedDate.map {
            Self.relativeFormatter.localizedString(for: $0, relativeTo: Date())
        }
        return SteamWorkshopBrowserItem(
            id: item.publishedFileId,
            title: item.title,
            author: item.creatorName ?? "",
            authorProfileURL: item.links.authorProfileURL,
            authorWorkshopURL: item.links.authorWorkshopURL,
            hasAdultContent: SteamWorkshopContentRatingSupport.hasAdultContent(tags: item.tags),
            summary: "",
            descriptionText: "",
            tags: item.tags,
            workshopTypeText: nil,
            ageRatingText: nil,
            genreText: nil,
            categoryText: nil,
            dependencyIDs: item.dependencyIds,
            previewImageURL: item.links.previewImageURL,
            previewVideoURL: nil,
            previewAssetKind: .stillImage,
            fileSizeText: sizeText,
            // 复用唯一分辨率 tag 判定（含无空格/× 变体），不新增第二套 matcher。
            resolutionText: item.tags.first(where: { SteamWorkshopService.isResolutionTag($0) }),
            postedText: nil,
            updatedText: updatedText,
            favoritesText: nil,
            subscriptionsText: nil,
            scoreText: nil,
            lifetimeFavoritesText: nil,
            lifetimeSubscriptionsText: nil,
            visibilityText: nil,
            moderationText: nil,
            detailFields: [],
            detailURL: item.links.detailURL,
            authorAvatarURL: item.links.authorAvatarURL
        )
    }

    @MainActor static func makeDetailed(
        from item: SteamWorkshopQueryItem,
        fallback: SteamWorkshopBrowserItem
    ) -> SteamWorkshopBrowserItem {
        let tags = item.tags
        let description = item.description?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = description.isEmpty ? fallback.summary : description
        let creator = item.creatorSteamId
        let authorProfileURL = item.links.authorProfileURL ?? fallback.authorProfileURL
        let authorWorkshopURL = item.links.authorWorkshopURL ?? fallback.authorWorkshopURL
        let sameCreator = creator == nil || SteamWorkshopService.creatorID(from: fallback.authorProfileURL) == creator
        let author = item.creatorName ?? (sameCreator ? fallback.author : "")
        let authorAvatarURL = item.links.authorAvatarURL
            ?? (sameCreator ? fallback.authorAvatarURL : nil)
        let workshopType = SteamWorkshopService.preferredTag(
            in: tags,
            matching: SteamWorkshopBrowserContentMode.allCases.map(\.requiredTagValue)
        )
        let ageRating = SteamWorkshopService.preferredTag(
            in: tags,
            matching: SteamWorkshopAgeRatingFilter.ratingTagValues
        )
        let category = SteamWorkshopService.preferredTag(
            in: tags,
            matching: SteamWorkshopCategoryFilter.allCases.dropFirst().map(\.rawValue)
        )
        let resolution = tags.first(where: SteamWorkshopService.isResolutionTag)
        let genre = tags.first(where: { !SteamWorkshopService.isSystemWorkshopTag($0) })
        let fileSizeText = item.fileSize.map { SteamWorkshopService.fileSizeText(forBytes: Int64($0)) }
        let postedText = SteamWorkshopService.formatSteamTimestamp(item.timeCreated.map(Int64.init))
        let updatedText = SteamWorkshopService.formatSteamTimestamp(item.timeUpdated.map(Int64.init))
        lazy var countFormatter: NumberFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            return formatter
        }()
        func formatCount(_ value: Int) -> String {
            countFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
        }
        let favoritesText = item.favorited.map(formatCount)
        let subscriptionsText = item.subscriptions.map(formatCount)
        let lifetimeFavoritesText = item.lifetimeFavorited.map(formatCount)
        let lifetimeSubscriptionsText = item.lifetimeSubscriptions.map(formatCount)
        let visibilityText = SteamWorkshopService.visibilityText(for: item.visibility)
        let moderationText = SteamWorkshopService.moderationText(
            banned: item.banned.map { $0 ? 1 : 0 },
            banReason: item.banReason
        )
        return SteamWorkshopBrowserItem(
            id: item.publishedFileId,
            title: item.title,
            author: author,
            authorProfileURL: authorProfileURL,
            authorWorkshopURL: authorWorkshopURL,
            hasAdultContent: fallback.hasAdultContent || SteamWorkshopContentRatingSupport.hasAdultContent(tags: tags),
            summary: summary,
            descriptionText: description.isEmpty ? summary : description,
            tags: tags,
            workshopTypeText: workshopType,
            ageRatingText: ageRating,
            genreText: genre,
            categoryText: category,
            dependencyIDs: item.dependencyIds,
            previewImageURL: item.links.previewImageURL ?? fallback.previewImageURL,
            previewVideoURL: fallback.previewVideoURL,
            previewAssetKind: fallback.previewAssetKind,
            fileSizeText: fileSizeText,
            resolutionText: resolution,
            postedText: postedText,
            updatedText: updatedText,
            favoritesText: favoritesText,
            subscriptionsText: subscriptionsText,
            scoreText: item.views.map { String(localized: "Browse \($0)") },
            lifetimeFavoritesText: lifetimeFavoritesText,
            lifetimeSubscriptionsText: lifetimeSubscriptionsText,
            visibilityText: visibilityText,
            moderationText: moderationText,
            detailFields: SteamWorkshopService.buildOfficialDetailFields(
                fileSizeText: fileSizeText,
                resolutionText: resolution,
                postedText: postedText,
                updatedText: updatedText,
                subscriptionsText: subscriptionsText,
                favoritesText: favoritesText,
                lifetimeSubscriptionsText: lifetimeSubscriptionsText,
                lifetimeFavoritesText: lifetimeFavoritesText,
                visibilityText: visibilityText,
                moderationText: moderationText,
                tags: tags
            ),
            detailURL: fallback.detailURL,
            authorAvatarURL: authorAvatarURL,
            detailLoaded: true
        )
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

/// 分页与代际状态（SK3.2 QueryKey/generation）。UI 缓存仍以服务侧
/// browserItems 为 UI 投影；本类保留同键原始已加载集合，后置过滤与排序只对整集合执行。
@MainActor
final class SteamKitBrowseStore {
    enum Route: Equatable {
        case discovery
        case personal
        case author(creatorSteamID: String)
        case details(itemID: String)
    }

    struct Key: Equatable {
        let route: Route
        let sort: SteamWorkshopQuerySort
        /// 服务端 AND requiredtag（内容模式）。面内多选分面在 `filters`。
        let contentTypeTags: [String]
        /// 分面筛选组合参与键：任一面变化必然换键重置分页。
        let filters: SteamWorkshopBrowseFacetFilters
        let search: String
        /// RankedByTrend interval. This changes remote ordering only and must
        /// never be interpreted as a local publication-date cutoff.
        let trendDays: Int?
        /// SK3.3 个人来源：来源与个人排序参与键；discovery 键两者为 nil。
        let source: SteamWorkshopSource?
        let personalSortRaw: String?
        /// §4.1/§3.3：账号身份参与个人来源键；discovery 键为 nil。
        let accountSteamID: String?
    }

    struct Snapshot {
        let key: Key?
        fileprivate(set) var nextPage: Int
        fileprivate(set) var hasMore: Bool
        private(set) var rawItems: [SteamWorkshopQueryItem]
        private(set) var partialErrors: [SteamWorkshopQueryPage.SteamWorkshopPartialError]
        fileprivate(set) var refreshedAt: TimeInterval?
        fileprivate(set) var firstPageIDs: [String]
        fileprivate(set) var remoteTotal: Int
        // Retained in-memory pages carry their matching offsets, never
        // independently interpreting older rows with the current index.
        private var rawOffsets: [String: Int]

        init(key: Key? = nil, nextPage: Int = 1, hasMore: Bool = false,
             rawItems: [SteamWorkshopQueryItem] = [],
             partialErrors: [SteamWorkshopQueryPage.SteamWorkshopPartialError] = [],
             refreshedAt: TimeInterval? = nil, firstPageIDs: [String] = [], remoteTotal: Int = 0) {
            self.key = key
            self.nextPage = nextPage
            self.hasMore = hasMore
            self.rawItems = rawItems
            self.partialErrors = partialErrors
            self.refreshedAt = refreshedAt
            self.firstPageIDs = firstPageIDs
            self.remoteTotal = remoteTotal
            self.rawOffsets = SteamKitBrowseStore.makeRawOffsets(rawItems)
        }

        fileprivate mutating func merge(_ items: [SteamWorkshopQueryItem], replacing: Bool,
                                        errors: [SteamWorkshopQueryPage.SteamWorkshopPartialError]) -> [SteamWorkshopQueryItem] {
            if replacing { resetRawItems() }
            for item in items {
                if let offset = rawOffsets[item.publishedFileId] { rawItems[offset] = item }
                else { rawOffsets[item.publishedFileId] = rawItems.count; rawItems.append(item) }
            }
            partialErrors.append(contentsOf: errors)
            return rawItems
        }

        private mutating func resetRawItems() {
            rawItems = []
            rawOffsets = [:]
            partialErrors = []
        }

        mutating func invalidateFreshness() { refreshedAt = nil }

        fileprivate mutating func removeSubscription(_ id: String) {
            if let offset = rawOffsets.removeValue(forKey: id) {
                rawItems.remove(at: offset)
                for shifted in offset..<rawItems.count { rawOffsets[rawItems[shifted].publishedFileId] = shifted }
            }
            firstPageIDs.removeAll { $0 == id }
            refreshedAt = nil
            partialErrors.removeAll { $0.publishedFileId == id }
            nextPage = max(1, nextPage - 1)
        }

        fileprivate mutating func removeSubscriptions(_ ids: Set<String>) {
            var first = rawItems.count
            for id in ids {
                if let offset = rawOffsets[id], offset < first { first = offset }
            }
            if first < rawItems.count {
                // Keep the untouched prefix and compact the affected suffix;
                // rebuild the offset for each moved survivor once.
                var destination = first
                for source in first..<rawItems.count {
                    let id = rawItems[source].publishedFileId
                    if ids.contains(id) {
                        rawOffsets.removeValue(forKey: id)
                    } else {
                        if source != destination {
                            rawItems[destination] = rawItems[source]
                        }
                        rawOffsets[id] = destination
                        destination += 1
                    }
                }
                rawItems.removeSubrange(destination...)
            }
            firstPageIDs.removeAll { ids.contains($0) }
            partialErrors.removeAll { ids.contains($0.publishedFileId) }
            refreshedAt = nil
            nextPage = max(1, nextPage - ids.count)
        }
    }

    // Requests belong to the live store, never to a saved page value.
    private(set) var generation = 0
    private var pageState = Snapshot()

    var currentKey: Key? { pageState.key }
    var nextPage: Int { pageState.nextPage }
    var hasMore: Bool { pageState.hasMore }
    var rawItems: [SteamWorkshopQueryItem] { pageState.rawItems }
    var partialErrors: [SteamWorkshopQueryPage.SteamWorkshopPartialError] { pageState.partialErrors }

    private let queryClient: SteamWorkshopQueryClient
    private let now: () -> TimeInterval
    private static let freshnessOrigin = ContinuousClock.now

    private static func freshnessTime() -> TimeInterval {
        let elapsed = freshnessOrigin.duration(to: ContinuousClock.now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    init(queryClient: SteamWorkshopQueryClient, now: (() -> TimeInterval)? = nil) {
        self.queryClient = queryClient
        self.now = now ?? { Self.freshnessTime() }
    }

    func isFresh(maxAge: TimeInterval) -> Bool {
        guard let refreshedAt = pageState.refreshedAt else { return false }
        let age = now() - refreshedAt
        return age >= 0 && age < maxAge
    }

    func invalidateFreshness() { pageState.invalidateFreshness() }

    func makeKey(
        source: SteamWorkshopSource,
        contentMode: SteamWorkshopBrowserContentMode,
        filters: SteamWorkshopBrowseFacetFilters,
        search: String,
        window: SteamWorkshopTrendingWindow,
        searchOrder: SteamWorkshopSearchOrder = .init()
    ) -> Key {
        let sort = search.isEmpty ? Self.sort(for: source) : searchOrder.source.map(Self.sort(for:)) ?? .relevance
        let rankingWindow = search.isEmpty ? window : searchOrder.trendingWindow
        return Key(
            route: .discovery,
            sort: sort,
            contentTypeTags: contentMode.queryTags,
            filters: filters,
            search: search,
            trendDays: sort == .trend ? rankingWindow.rankingDays : nil,
            source: nil,
            personalSortRaw: nil,
            accountSteamID: nil
        )
    }

    /// SK3.3 个人来源键（已订阅/收藏）。accountSteamID 参与键：换号后键必然
    /// 变化（§4.1 QueryKey 含账号；§3.3 旧账号私有数据不展示给新账号）。
    /// 服务端无 tag 筛选能力，contentTypeTags/filters 仅由客户端后置执行。
    func makePersonalKey(
        source: SteamWorkshopSource,
        accountSteamID: String?,
        contentMode: SteamWorkshopBrowserContentMode,
        filters: SteamWorkshopBrowseFacetFilters,
        search: String,
        window: SteamWorkshopTrendingWindow,
        personalSort: SteamWorkshopPersonalSort
    ) -> Key {
        Key(
            route: .personal,
            sort: .subscriptions,
            contentTypeTags: contentMode.queryTags,
            filters: filters,
            search: search,
            trendDays: source.supportsTimeRange ? window.rankingDays : nil,
            source: source,
            personalSortRaw: personalSort.rawValue,
            accountSteamID: accountSteamID
        )
    }

    func makeAuthorKey(
        creatorSteamID: String
    ) -> Key {
        Key(
            route: .author(creatorSteamID: creatorSteamID),
            sort: .newest,
            contentTypeTags: [],
            filters: .none,
            search: "",
            trendDays: nil,
            source: nil,
            personalSortRaw: nil,
            accountSteamID: nil
        )
    }

    func makeDetailsKey(itemID: String) -> Key {
        Key(
            route: .details(itemID: itemID),
            sort: .newest,
            contentTypeTags: [],
            filters: .none,
            search: "",
            trendDays: nil,
            source: nil,
            personalSortRaw: nil,
            accountSteamID: nil
        )
    }

    func resetFor(key: Key) {
        pageState = Snapshot(key: key, hasMore: true)
    }

    func bumpGeneration() -> Int {
        generation += 1
        return generation
    }

    func snapshot() -> Snapshot { pageState }

    func restore(_ snapshot: Snapshot) {
        generation += 1
        pageState = snapshot
    }

    func clear() {
        generation += 1
        pageState = Snapshot()
    }

    private func acceptPage(_ items: [SteamWorkshopQueryItem], total: Int, more: Bool, page: Int,
                            replacing: Bool, errors: [SteamWorkshopQueryPage.SteamWorkshopPartialError]) -> [SteamWorkshopQueryItem] {
        let ids = page == 1 ? items.map(\.publishedFileId) : []
        // An unchanged first page need not collapse an already loaded feed.
        // Tail pages remain cached, not newly revalidated remote evidence.
        let keepTail = replacing && page == 1 && pageState.nextPage > 2 && more && !ids.isEmpty
            && pageState.firstPageIDs == ids && pageState.remoteTotal == total && pageState.partialErrors.isEmpty && errors.isEmpty
        if !keepTail { pageState.nextPage = page + 1; pageState.hasMore = more }
        if page == 1 { pageState.refreshedAt = now(); pageState.firstPageIDs = ids }
        pageState.remoteTotal = total
        return pageState.merge(items, replacing: replacing && !keepTail, errors: errors)
    }

    nonisolated private static func makeRawOffsets(_ rows: [SteamWorkshopQueryItem]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: rows.indices.lazy.map { (rows[$0].publishedFileId, $0) })
    }

    func fetch(
        page: Int,
        generation: Int
    ) async throws -> (items: [SteamWorkshopQueryItem], total: Int, hasMore: Bool) {
        guard let key = pageState.key else {
            throw SteamServiceClient.RequestError.notReady
        }
        let result: SteamWorkshopQueryPage
        switch key.route {
        case .discovery:
            result = try await queryClient.browse(
                sort: key.sort,
                page: page,
                tags: key.contentTypeTags.count == 1 ? key.contentTypeTags : [],
                tagGroups: (key.contentTypeTags.count > 1 ? [key.contentTypeTags] : []) + key.filters.tagGroups,
                search: key.search,
                trendDays: key.trendDays
            )
        case .author(let creatorSteamID):
            result = try await queryClient.author(creatorSteamId: creatorSteamID, page: page)
        case .details(let itemID):
            guard page == 1 else {
                throw SteamServiceClient.RequestError.helperError(
                    code: "unsupportedQuery", message: "detail lookup has one page")
            }
            let details = try await queryClient.details(ids: [itemID])
            result = SteamWorkshopQueryPage(
                page: page,
                total: details.total,
                hasMore: false,
                items: details.items,
                wrongAppDropped: details.wrongAppDropped,
                partialErrors: details.partialErrors
            )
        case .personal:
            throw SteamServiceClient.RequestError.notReady
        }
        // 迟到/被取代的响应不得提交分页状态：否则旧页回包会把 nextPage
        // 推过头造成跳页缺数据。上层按代际丢弃合并，这里对齐提交语义。
        guard generation == self.generation, key == pageState.key else {
            return (result.items, result.total, result.hasMore)
        }
        let items = acceptPage(result.items, total: result.total, more: result.hasMore, page: page,
                               replacing: page == 1, errors: result.partialErrors)
        return (items, result.total, pageState.hasMore)
    }

    /// SK3.3：个人来源取页。已订阅直接结构化分页；收藏为 ID 分页 +
    /// 详情批补全（30 个/批，符合 helper queryDetails 上限）。
    /// 与 fetch 相同：非当前代际的迟到回包不提交分页状态。
    func fetchPersonal(
        page: Int,
        generation: Int,
        replacingLoadedItems: Bool = false
    ) async throws -> (items: [SteamWorkshopQueryItem], total: Int, hasMore: Bool, observedSubscribedIDs: [String]) {
        guard let key = pageState.key, key.route == .personal, let source = key.source else {
            throw SteamServiceClient.RequestError.notReady
        }
        switch source {
        case .mySubscriptions:
            let result = try await queryClient.subscriptions(page: page)
            guard generation == self.generation, key == pageState.key else {
                return (result.items, result.total, result.hasMore, [])
            }
            // Only this response proves membership. Merged/restored pages are
            // cached content and must never turn a newer negative back positive.
            let items = acceptPage(result.items, total: result.total, more: result.hasMore, page: page,
                                   replacing: replacingLoadedItems, errors: result.partialErrors)
            return (items, result.total, pageState.hasMore, result.items.map(\.publishedFileId))
        case .myFavorites:
            let (ids, total, hasMore) = try await queryClient.favoriteIds(page: page)
            var items: [SteamWorkshopQueryItem] = []
            var errors: [SteamWorkshopQueryPage.SteamWorkshopPartialError] = []
            for chunkStart in stride(from: 0, to: ids.count, by: 30) {
                // A retired page can never consume another details batch.
                guard generation == self.generation, key == pageState.key else {
                    return (items, total, hasMore, [])
                }
                let chunk = Array(ids[chunkStart..<min(chunkStart + 30, ids.count)])
                let details = try await queryClient.details(ids: chunk)
                items.append(contentsOf: details.items)
                errors.append(contentsOf: details.partialErrors)
            }
            guard generation == self.generation, key == pageState.key else {
                return (items, total, hasMore, [])
            }
            let merged = acceptPage(items, total: total, more: hasMore, page: page,
                                    replacing: replacingLoadedItems, errors: errors)
            return (merged, total, pageState.hasMore, [])
        default:
            throw SteamServiceClient.RequestError.helperError(
                code: "unsupportedQuery", message: "unsupported personal source")
        }
    }

    @discardableResult
    func removeSubscribedItem(_ id: String) -> Bool {
        guard pageState.key?.route == .personal, pageState.key?.source == .mySubscriptions else { return false }
        generation += 1
        pageState.removeSubscription(id)
        return true
    }

    /// Reconcile confirmed membership only when restoring a personal list.
    /// Small feeds and a few removals keep the existing single-entry owner.
    func removeRestoredSubscriptions(_ ids: Set<String>) {
        if ids.count < 4 || pageState.rawItems.count < 64 {
            for id in ids { removeSubscribedItem(id) }
            return
        }
        guard pageState.key?.route == .personal, pageState.key?.source == .mySubscriptions else { return }
        // Retire as many overlapping pages as the former per-ID replay,
        // including IDs present only in partial errors or display rows.
        generation += ids.count
        pageState.removeSubscriptions(ids)
    }

    /// 来源 → 统一排序键（SK0.1 实测可用的四个排序）。
    static func sort(for source: SteamWorkshopSource) -> SteamWorkshopQuerySort {
        switch source {
        case .featured: return .trend
        case .recent: return .newest
        case .mostSubscribed: return .subscriptions
        case .updated: return .updated
        case .mySubscriptions, .myFavorites: return .subscriptions
        }
    }
}
