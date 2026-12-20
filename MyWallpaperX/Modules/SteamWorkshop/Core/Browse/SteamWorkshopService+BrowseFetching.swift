import Foundation

extension SteamWorkshopService {
    func navigateToBrowse() {
        browserFetchTask?.cancel()
        cancelSelectedItemDetailRefresh()
        currentWorkshopItemID = nil
        navigationVersion += 1
        currentPageTitle = browseContext.isAuthorWorkshop ? browseContext.title : source.pageTitle
        fetchBrowserItems()
    }

    func refresh() {
        fetchBrowserItems(forceRefresh: true)
    }

    func prepareForBrowserEntry() {
        guard !isLoadingMoreBrowserItems, browserFetchTask == nil else { return }
        let staleAccount = usesSteamKitPersonalFeed
            && (!steamAuth.isOnline || steamKitBrowseStore.currentKey?.accountSteamID != steamAuth.steamId)
        if browserState == .idle || browserState == .loading || staleAccount {
            fetchBrowserItems(forceRefresh: true)
        } else if browserState == .loaded,
                  !steamKitBrowseStore.isFresh(maxAge: source.isPersonal ? 120 : 300) {
            fetchBrowserItems(forceRefresh: true)
        }
    }
}
