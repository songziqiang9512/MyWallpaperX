import AppKit

@MainActor func checkSteamKeywordToolbar(_ steam: SteamWorkshopToolbarController, service: SteamWorkshopService,
                                        menu: (NSToolbarItem) -> NSMenu, checks: inout [String: Bool]) {
    menu(steam.trendingWindowToolbarItem).performActionForItem(at: SteamWorkshopTrendingWindow.allCases.firstIndex(of: .month)!)
    checks["steam-native-overflow-chooses-the-original-time-window-enum"] = service.trendingWindow == .month
    let requestCountBeforeSearchSort = service.requestQueries.count
    steam.searchField.stringValue = "城市 Night"
    steam.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: steam.searchField))
    let keywordMenu = menu(steam.sortToolbarItem)
    checks["steam-uncommitted-keywords-show-relevance-in-native-overflow"] =
        keywordMenu.items.first?.title == String(localized: "Relevance") && keywordMenu.items.first?.state == .on
    keywordMenu.performActionForItem(at: keywordMenu.indexOfItem(withTitle: SteamWorkshopSource.updated.displayName))
    checks["steam-keyword-sort-consumes-the-draft-once-and-keeps-the-feed"] =
        service.requestQueries.count == requestCountBeforeSearchSort + 1
        && service.requestQueries.last == "城市 Night" && service.source == .featured
        && service.discoverySearchOrder.source == .updated && steam.pendingSearchInput == nil
    menu(steam.sortToolbarItem).performActionForItem(at: 1)
    menu(steam.trendingWindowToolbarItem).performActionForItem(at: 0)
    checks["steam-keyword-trend-window-is-independent-of-the-feed"] =
        service.discoverySearchOrder.source == .featured && service.discoverySearchOrder.trendingWindow == .today
        && service.trendingWindow == .month
    steam.searchField.stringValue = ""
    steam.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: steam.searchField))
    steam.submitPendingSearch()
    checks["steam-clearing-search-restores-source-and-resets-search-order"] =
        service.browserQuery.isEmpty && service.discoverySearchOrder == .init()
        && service.source == .featured && service.trendingWindow == .month
        && menu(steam.sortToolbarItem).items.count == SteamWorkshopSource.publicSources.count
    let accountBeforeItemDraft = service.steamAuth.steamId
    let requestsBeforeItemDraft = service.requestQueries.count
    steam.searchField.stringValue = "123456789"
    steam.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: steam.searchField))
    checks["steam-exact-item-draft-does-not-offer-rankings"] = !steam.sortButton.isEnabled && !steam.trendingWindowButton.isEnabled
    service.steamAuth.steamId = "different-account"
    steam.submitPendingSearch()
    checks["steam-revoked-item-draft-restores-the-public-controls-without-requesting"] =
        steam.sortButton.isEnabled && steam.trendingWindowButton.isEnabled && steam.searchField.stringValue.isEmpty
        && service.requestQueries.count == requestsBeforeItemDraft
    service.steamAuth.steamId = accountBeforeItemDraft
}
