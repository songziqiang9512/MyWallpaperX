import Foundation

extension SteamWorkshopService {
    var canReturnFromBrowse: Bool { isBrowsingAuthorWorkshop || source.isPersonal }

    func showMySubscriptions() {
        guard steamAuth.isOnline else { return }
        dismissDownloadInspector()
        if isBrowsingAuthorWorkshop { returnToDiscoveryBrowse(selectOrigin: false) }
        enterBrowseSection(.personal)
        prepareForBrowserEntry()
        requestSteamWorkshopBrowserSelection()
    }

    func returnFromBrowseSubpage() {
        if isBrowsingAuthorWorkshop {
            returnToDiscoveryBrowse()
        } else if source.isPersonal {
            enterBrowseSection(.discovery)
            prepareForBrowserEntry()
            requestSteamWorkshopBrowserSelection()
        }
    }

    func enterBrowseSection(_ section: SteamWorkshopBrowseSection, loadIfNeeded: Bool = true) {
        guard section != .personal || steamAuth.isOnline else { return }
        let current: SteamWorkshopBrowseSection = source.isPersonal ? .personal : .discovery
        guard current != section else { return }
        dismissItemDetail()
        if steamKitBrowseStore.currentKey != nil,
           !source.isPersonal || (steamAuth.isOnline && steamKitBrowseStore.currentKey?.accountSteamID == steamAuth.steamId) {
            retainedBrowseSections[current] = makeDiscoveryBrowseSnapshot()
        } else {
            retainedBrowseSections.removeValue(forKey: current)
        }
        browserFetchTask?.cancel()
        browserFetchTask = nil
        cancelSelectedItemDetailRefresh()
        selectedBrowserItem = nil
        navigationVersion += 1
        suppressAutomaticBrowseNavigation = true
        defer { suppressAutomaticBrowseNavigation = false }
        if let saved = retainedBrowseSections[section],
           section != .personal || (steamAuth.isOnline && saved.steamKitBrowseSnapshot.key?.accountSteamID == steamAuth.steamId) {
            source = saved.source
            browserContentMode = saved.browserContentMode
            facetFilters = saved.facetFilters
            personalSort = saved.personalSort
            trendingWindow = saved.trendingWindow
            restoreDiscoveryBrowseSnapshot(saved, resumeInterruptedLoad: loadIfNeeded)
            return
        }
        source = section == .personal ? .mySubscriptions : .featured
        browserContentMode = .all
        facetFilters = .none
        setBrowserQuery("")
        steamKitBrowseStore.clear()
        browserItems = []
        browserState = .idle
        currentBrowserScrollOffsetY = 0
        pendingBrowserScrollRestoreOffset = 0
        if loadIfNeeded { navigateToBrowse() }
    }

    func invalidatePersonalBrowseSnapshot(discard: Bool = false) {
        if discard {
            retainedBrowseSections.removeValue(forKey: .personal)
            if case let .snapshot(snapshot)? = authorReturnContext?.browse, snapshot.source.isPersonal {
                authorReturnContext?.browse = .query(snapshot.browserQuery)
            }
            if steamKitBrowseStore.currentKey?.route == .personal { steamKitBrowseStore.clear() }
        } else {
            // Membership changes expire content, not the user's search and filters.
            retainedBrowseSections[.personal]?.steamKitBrowseSnapshot.refreshedAt = nil
            if case var .snapshot(snapshot)? = authorReturnContext?.browse, snapshot.source.isPersonal {
                snapshot.steamKitBrowseSnapshot.refreshedAt = nil
                authorReturnContext?.browse = .snapshot(snapshot)
            }
            if steamKitBrowseStore.currentKey?.route == .personal { steamKitBrowseStore.invalidateFreshness() }
        }
    }

    func showAuthorWorkshop(for item: SteamWorkshopBrowserItem, returningTo origin: SteamWorkshopAuthorReturnDestination? = nil) {
        guard let workshopURL = Self.resolvedAuthorWorkshopURL(for: item) else { return }
        // Capture the visible consumer before dismissing it. Browser source is
        // retained while Downloads is visible, so source alone is not an origin.
        let destination = origin ?? (selectedDownloadInspectorItem != nil
            ? .downloads : (source.isPersonal ? .personal : .discovery))
        if browseContext.isAuthorWorkshop, let origin { authorReturnContext?.destination = origin }
        dismissItemDetail()
        dismissDownloadInspector()
        if case let .authorWorkshop(_, currentURL) = browseContext,
           let creator = Self.creatorID(from: workshopURL),
           Self.creatorID(from: currentURL) == creator,
           browserState == .loaded || browserState == .loading {
            // Reopening the current author is navigation, not a refresh. Keep
            // loaded pages, search, continuation and scroll position intact.
            requestSteamWorkshopBrowserSelection()
            return
        }
        if !browseContext.isAuthorWorkshop {
            authorReturnContext = .init(destination: destination, browse: .snapshot(makeDiscoveryBrowseSnapshot()))
        }
        // A different author starts a new page. Keep the saved origin's offset
        // for Back, but never apply it to the new author's first grid.
        currentBrowserScrollOffsetY = 0
        pendingBrowserScrollRestoreOffset = 0
        // 阻止后续 filter 属性 didSet 触发 navigateToBrowse()，避免在作者工坊语境下误抓取
        suppressAutomaticBrowseNavigation = true
        NotificationCenter.default.post(name: Notification.Name("SteamWorkshopAuthorTransitionWillBegin"), object: self)
        browserItems = []
        browseContext = .authorWorkshop(
            authorName: item.author,
            workshopURL: workshopURL
        )
        setBrowserQuery("")
        navigationVersion += 1
        currentWorkshopItemID = nil
        currentPageTitle = browseContext.isAuthorWorkshop ? browseContext.title : source.pageTitle
        statusMessage = String(localized: "Loading author's Workshop list…")
        fetchBrowserItems()
        requestSteamWorkshopBrowserSelection()
    }

    func returnToDiscoveryBrowse(selectOrigin: Bool = true) {
        guard browseContext.isAuthorWorkshop else { return }
        let destination = authorReturnContext?.destination ?? (source.isPersonal ? .personal : .discovery)
        let returnsToBrowse: Bool
        switch destination {
        case .discovery, .personal: returnsToBrowse = selectOrigin
        case .downloads, .library: returnsToBrowse = false
        }
        NotificationCenter.default.post(name: Notification.Name("SteamWorkshopAuthorTransitionWillBegin"),
            object: self, userInfo: ["returnsToBrowse": returnsToBrowse])
        browserFetchTask?.cancel()
        browserFetchTask = nil
        dismissItemDetail()
        dismissDownloadInspector()
        navigationVersion += 1
        isLoadingMoreBrowserItems = false
        isRefreshingBrowserFeed = false
        browserLoadMoreFailureMessage = nil
        browserLoadMoreRetryAfter = .distantPast
        consecutiveEmptyLoadMorePages = 0
        browseContext = .discovery
        if case let .snapshot(snapshot)? = authorReturnContext?.browse {
            restoreDiscoveryBrowseSnapshot(snapshot, resumeInterruptedLoad: false)
        } else {
            if case let .query(query)? = authorReturnContext?.browse { setBrowserQuery(query) }
            else { setBrowserQuery("") }
            browserItems = []
            steamKitBrowseStore.clear()
            browserState = .idle
        }
        authorReturnContext = nil
        suppressAutomaticBrowseNavigation = false
        guard selectOrigin else { return }
        switch destination {
        case .library(_, let restore): restore()
        case .downloads:
            NotificationCenter.default.post(name: .appKitSelectItemRequested, object: nil, userInfo: ["selectedItem": "steamDownloads"])
        case .discovery, .personal:
            prepareForBrowserEntry()
            requestSteamWorkshopBrowserSelection()
        }
    }

    func handleBrowserQueryChanged() {
        if browseContext.isAuthorWorkshop {
            updateDisplayedBrowserItems()
        } else {
            navigateToBrowse()
        }
    }

    func setBrowserQuery(_ query: String) {
        isUpdatingBrowserQueryProgrammatically = true
        browserQuery = query
        isUpdatingBrowserQueryProgrammatically = false
        updateDisplayedBrowserItems()
    }

    func updateDisplayedBrowserItems() {
        guard browseContext.isAuthorWorkshop else {
            if source == .mySubscriptions {
                steamSubscriptions.synchronizeAccount()
                let membership = steamSubscriptions.states
                let items = browserItems
                guard !membership.isEmpty,
                      let hidden = items.firstIndex(where: { membership[$0.id] == .known(false) }) else {
                    displayedBrowserItems = items
                    return
                }
                // Keep the original rows until the first exclusion. No index
                // array or second traversal is needed for warm personal return.
                var visible = Array(items[..<hidden])
                for item in items[(hidden + 1)...] where membership[item.id] != .known(false) {
                    visible.append(item)
                }
                displayedBrowserItems = visible
            } else {
                displayedBrowserItems = browserItems
            }
            return
        }

        let query = browserQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            displayedBrowserItems = browserItems
            return
        }

        let normalizedQuery = query.localizedLowercase
        let idQuery = Self.workshopItemIDSearchID(from: query)?.localizedLowercase ?? normalizedQuery
        var lastAuthor: (raw: String, matches: Bool)?
        func matchesAuthor(_ raw: String) -> Bool {
            if let lastAuthor, lastAuthor.raw.utf8.elementsEqual(raw.utf8) { return lastAuthor.matches }
            let matches = raw.localizedLowercase.contains(normalizedQuery)
            lastAuthor = (raw, matches)
            return matches
        }
        // Never retain search data between invocations. Stop sampling when
        // tags are mostly novel; the next query starts with a new small budget.
        var tagMatches: [Data: Bool] = [:]
        var tagBudget = 16
        func matchesTag(_ raw: String) -> Bool {
            guard tagBudget > 0, raw.utf8.count <= 64 else { return raw.localizedLowercase.contains(normalizedQuery) }
            let key = Data(raw.utf8)
            if let matches = tagMatches[key] {
                tagBudget = min(tagBudget + 1, 16)
                return matches
            }
            let matches = raw.localizedLowercase.contains(normalizedQuery)
            tagBudget -= 1
            if tagBudget > 0, tagMatches.count < 64 { tagMatches[key] = matches }
            return matches
        }
        func matchesProse(_ raw: String) -> Bool {
            (raw.isEmpty ? raw : raw.localizedLowercase).contains(normalizedQuery)
        }
        displayedBrowserItems = browserItems.filter {
            $0.title.localizedLowercase.contains(normalizedQuery)
                || matchesAuthor($0.author)
                || matchesProse($0.summary)
                || (!$0.descriptionText.utf8.elementsEqual($0.summary.utf8) && matchesProse($0.descriptionText))
                || $0.tags.contains(where: matchesTag)
                || $0.id.localizedLowercase.contains(idQuery)
        }

        // Search is explicitly local to loaded author pages. A no-match query
        // must not silently drain the author's entire collection.
    }

    /// A confirmed removal changes one membership, not the user's loaded feed.
    /// Retire older pages and replay the overlapping remote page on continuation
    /// because offset pagination shifts when an earlier subscription is removed.
    func reconcileSubscriptionWrite(itemID: String, isSubscribed: Bool) {
        invalidatePersonalBrowseSnapshot()
        guard source == .mySubscriptions, shouldUseSteamKitPersonal else { return }
        if isSubscribed {
            if !browserItems.contains(where: { $0.id == itemID }) {
                fetchBrowserItems(forceRefresh: true)
            } else {
                updateDisplayedBrowserItems()
            }
            return
        }
        guard steamKitBrowseStore.removeSubscribedItem(itemID) else {
            updateDisplayedBrowserItems()
            return
        }
        browserFetchTask?.cancel()
        browserFetchTask = nil
        isLoadingMoreBrowserItems = false
        isRefreshingBrowserFeed = false
        browserLoadMoreFailureMessage = nil
        browserLoadMoreRetryAfter = .distantPast
        consecutiveEmptyLoadMorePages = 0
        browserItems.removeAll { $0.id == itemID }
        if browserState == .loading {
            fetchBrowserItems(forceRefresh: true)
            return
        }
        statusMessage = String(localized: "Loaded \(browserItems.count) items. Sorting and filtering apply only to loaded items.")
    }

    func makeDiscoveryBrowseSnapshot() -> SteamWorkshopDiscoveryBrowseSnapshot {
        SteamWorkshopDiscoveryBrowseSnapshot(
            browserContentMode: browserContentMode,
            browserItems: browserItems,
            browserState: browserState,
            hasMoreBrowserItems: hasMoreBrowserItems,
            browserLoadMoreFailureMessage: browserLoadMoreFailureMessage,
            statusMessage: isRefreshingBrowserFeed ? String(localized: "Loaded \(browserItems.count) items.") : statusMessage,
            currentPageTitle: currentPageTitle,
            browserQuery: browserQuery,
            currentWorkshopItemID: currentWorkshopItemID,
            selectedBrowserItem: selectedBrowserItem,
            scrollOffsetY: pendingBrowserScrollRestoreOffset ?? currentBrowserScrollOffsetY,
            steamKitBrowseSnapshot: steamKitBrowseStore.snapshot(),
            source: source,
            facetFilters: facetFilters,
            personalSort: personalSort,
            searchOrder: discoverySearchOrder,
            trendingWindow: trendingWindow,
            consecutiveEmptyLoadMorePages: consecutiveEmptyLoadMorePages,
            browserLoadMoreRetryAfter: browserLoadMoreRetryAfter
        )
    }

    func restoreDiscoveryBrowseSnapshot(
        _ snapshot: SteamWorkshopDiscoveryBrowseSnapshot,
        resumeInterruptedLoad: Bool = true
    ) {
        discoverySearchOrder = snapshot.searchOrder
        let savedKey = snapshot.steamKitBrowseSnapshot.key
        let personalSnapshotIsCurrent = !source.isPersonal || (
            steamAuth.isOnline && savedKey == steamKitBrowseStore.makePersonalKey(
                source: source, accountSteamID: steamAuth.steamId, contentMode: browserContentMode,
                filters: facetFilters, search: snapshot.browserQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                window: trendingWindow, personalSort: personalSort))
        // A detail lookup has no personal key; reload it through the normal
        // route rather than restoring account-unscoped cached personal content.
        guard snapshot.browserContentMode == browserContentMode, personalSnapshotIsCurrent,
              snapshot.browserState == .loaded else {
            setBrowserQuery(snapshot.browserQuery)
            steamKitBrowseStore.clear()
            browserItems = []
            browserState = .idle
            if resumeInterruptedLoad { navigateToBrowse() }
            return
        }
        setBrowserQuery(snapshot.browserQuery)
        selectedBrowserItemError = nil
        isRefreshingSelectedBrowserItem = false
        steamKitBrowseStore.restore(snapshot.steamKitBrowseSnapshot)
        steamSubscriptions.synchronizeAccount()
        var removedIDs = Set<String>()
        if source == .mySubscriptions {
            let membership = steamSubscriptions.states
            if !membership.isEmpty {
                func check(_ id: String) {
                    if membership[id] == .known(false) { removedIDs.insert(id) }
                }
                // Each source may contain IDs absent from the others. Read only the ID fields.
                let cached = snapshot.steamKitBrowseSnapshot
                for i in cached.rawItems.indices { check(cached.rawItems[i].publishedFileId) }
                for i in cached.partialErrors.indices { check(cached.partialErrors[i].publishedFileId) }
                for i in snapshot.browserItems.indices { check(snapshot.browserItems[i].id) }
            }
        }
        if !removedIDs.isEmpty { steamKitBrowseStore.removeRestoredSubscriptions(removedIDs) }
        browserItems = removedIDs.isEmpty
            ? snapshot.browserItems
            : snapshot.browserItems.filter { !removedIDs.contains($0.id) }
        browserState = snapshot.browserState
        hasMoreBrowserItems = snapshot.hasMoreBrowserItems
        isLoadingMoreBrowserItems = false
        isRefreshingBrowserFeed = false
        browserLoadMoreFailureMessage = snapshot.browserLoadMoreFailureMessage
        browserLoadMoreRetryAfter = snapshot.browserLoadMoreRetryAfter
        consecutiveEmptyLoadMorePages = snapshot.consecutiveEmptyLoadMorePages
        statusMessage = snapshot.statusMessage
        currentPageTitle = snapshot.currentPageTitle
        currentWorkshopItemID = snapshot.currentWorkshopItemID
        if let selectedID = snapshot.selectedBrowserItem?.id {
            selectedBrowserItem = snapshot.browserItems.first(where: { $0.id == selectedID }) ?? snapshot.selectedBrowserItem
        } else {
            selectedBrowserItem = nil
        }
        pendingBrowserScrollRestoreOffset = snapshot.scrollOffsetY
    }

    func requestSteamWorkshopBrowserSelection() {
        NotificationCenter.default.post(
            name: .appKitSelectItemRequested,
            object: nil,
            // Personal and author results share Workshop. The bounded return
            // snapshots retain their source state without a second Shell page.
            userInfo: ["selectedItem": "steamWorkshop"]
        )
    }
}
