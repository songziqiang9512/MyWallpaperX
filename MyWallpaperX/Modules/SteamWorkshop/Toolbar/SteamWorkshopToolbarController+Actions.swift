//
//  SteamWorkshopToolbarController+Actions.swift
//  MyWallpaperX
//

import AppKit

extension SteamWorkshopToolbarController {
    enum PublicQueryScope {
        case browse, keywords, item
    }

    var publicQueryScope: PublicQueryScope {
        let service = SteamWorkshopService.shared
        guard !service.source.isPersonal, !service.isBrowsingAuthorWorkshop else { return .browse }
        let draft = pendingSearchInput.flatMap { input in
            input.navigation == service.navigationVersion && input.account == service.steamAuth.steamId ? input.text : nil
        }
        let text = (draft ?? service.browserQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .browse }
        return SteamWorkshopService.workshopItemIDSearchID(from: text) == nil ? .keywords : .item
    }

    var activeTrendingWindow: SteamWorkshopTrendingWindow? {
        let service = SteamWorkshopService.shared
        guard !service.isBrowsingAuthorWorkshop else { return nil }
        switch publicQueryScope {
        case .browse: return service.source.supportsTimeRange ? service.trendingWindow : nil
        case .keywords: return service.discoverySearchOrder.source == .featured
            ? service.discoverySearchOrder.trendingWindow : nil
        case .item: return nil
        }
    }

    @objc func handleSortAction(_ sender: NSButton) {
        guard !SteamWorkshopService.shared.isBrowsingAuthorWorkshop, publicQueryScope != .item else {
            syncBrowserContextControls()
            return
        }
        ToolbarMenu.popUp(anchor: sender, rows: sortRows())
    }

    func sortRows() -> [ToolbarMenu.Row] {
        let service = SteamWorkshopService.shared
        let enabled = !service.isBrowsingAuthorWorkshop
        if service.source.isPersonal {
            return SteamWorkshopPersonalSort.allCases.map { sort in
                .init(title: sort.displayName, kind: .action, isChecked: service.personalSort == sort, isEnabled: enabled,
                    handler: { [weak self] in
                        guard let self, self.isSteamWorkshopMode,
                              !service.isBrowsingAuthorWorkshop, service.source.isPersonal else { return }
                        self.applyQueryEdit { service.personalSort = sort }
                        self.syncSortPopup()
                    })
            }
        }
        let scope = publicQueryScope
        let sources = SteamWorkshopSource.publicSources.map(Optional.some)
        let choices = scope == .keywords ? [nil] + sources : sources
        let selected = scope == .keywords ? service.discoverySearchOrder.source : service.source
        return choices.map { source in
            .init(title: source?.displayName ?? String(localized: "Relevance"), kind: .action,
                isChecked: selected == source, isEnabled: enabled && scope != .item,
                handler: { [weak self] in
                    guard let self, self.isSteamWorkshopMode,
                          !service.isBrowsingAuthorWorkshop, !service.source.isPersonal,
                          scope != .item, self.publicQueryScope == scope else { return }
                    self.applyQueryEdit {
                        if scope == .keywords { service.discoverySearchOrder.source = source }
                        else if let source { service.source = source }
                    }
                    self.syncSortPopup()
                    self.syncTrendingWindowPopup()
                })
        }
    }

    @objc func handlePersonalListAction(_ sender: NSButton) {
        guard !SteamWorkshopService.shared.isBrowsingAuthorWorkshop else { return }
        ToolbarMenu.popUp(anchor: sender, rows: personalListRows())
    }

    func personalListRows() -> [ToolbarMenu.Row] {
        let service = SteamWorkshopService.shared
        return SteamWorkshopSource.personalSources.map { source in
            .init(title: source == .myFavorites ? String(localized: "Steam Favorites") : source.toolbarDisplayName, kind: .action, isChecked: service.source == source,
                isEnabled: service.source.isPersonal && !service.isBrowsingAuthorWorkshop,
                handler: { [weak self] in
                    guard let self, self.isSteamWorkshopMode,
                          service.source.isPersonal, !service.isBrowsingAuthorWorkshop else { return }
                    self.discardPendingSearch()
                    service.source = source
                    self.syncPersonalListPopup()
                    self.syncSortPopup()
                })
        }
    }

    @objc func handleTrendingWindowAction(_ sender: NSButton) {
        guard activeTrendingWindow != nil else {
            syncBrowserContextControls()
            return
        }
        ToolbarMenu.popUp(anchor: sender, rows: trendingWindowRows())
    }

    func trendingWindowRows() -> [ToolbarMenu.Row] {
        let service = SteamWorkshopService.shared
        let active = activeTrendingWindow
        return SteamWorkshopTrendingWindow.allCases.map { window in
            .init(title: window.displayName, kind: .action, isChecked: active == window,
                isEnabled: active != nil,
                handler: { [weak self] in
                    guard let self, self.isSteamWorkshopMode, self.activeTrendingWindow != nil else { return }
                    self.applyQueryEdit {
                        if self.publicQueryScope == .keywords { service.discoverySearchOrder.trendingWindow = window }
                        else { service.trendingWindow = window }
                    }
                    self.syncTrendingWindowPopup()
                })
        }
    }

    @objc func handleBackToDiscovery() {
        guard isSteamWorkshopMode, SteamWorkshopService.shared.canReturnFromBrowse else { return }
        SteamWorkshopService.shared.returnFromBrowseSubpage()
    }

    @objc func handleAccountMenu() {
        guard isSteamWorkshopMode, accountActionsEnabled else { return }
        ToolbarMenu.popUp(anchor: accountButton, rows: accountRows())
    }

    func accountRows() -> [ToolbarMenu.Row] {
        let auth = SteamWorkshopService.shared.steamAuth
        let accountID = auth.steamId
        var rows: [ToolbarMenu.Row] = []
        // Personal browsing is an authenticated subpage of this same browser.
        if auth.isOnline {
            let accountTitle = auth.accountName.map { String(localized: "Signed in: \($0)") } ?? String(localized: "Steam Account")
            rows.append(ToolbarMenu.Row(
                title: accountTitle,
                kind: .info
            ))
            if let steamId = auth.steamId {
                rows.append(ToolbarMenu.Row(title: String(localized: "Steam ID: \(steamId)"), kind: .info))
            }
            rows.append(.separator())
            rows.append(ToolbarMenu.Row(title: String(localized: "My Subscriptions"), kind: .action, handler: { [weak self] in
                guard let self, self.isSteamWorkshopMode, auth.isOnline, auth.steamId == accountID else { return }
                SteamWorkshopService.shared.showMySubscriptions()
            }))
            rows.append(.separator())
            rows.append(ToolbarMenu.Row(
                title: String(localized: "Switch Account"),
                kind: .action,
                handler: { [weak self] in
                    guard auth.isOnline, auth.steamId == accountID else { return }
                    self?.handlePresentLogin()
                }
            ))
            rows.append(ToolbarMenu.Row(
                title: String(localized: "Sign Out"),
                kind: .action,
                handler: { [weak self] in
                    guard auth.isOnline, auth.steamId == accountID else { return }
                    self?.handleLogout()
                }
            ))
        } else {
            rows.append(ToolbarMenu.Row(
                title: auth.expired ? String(localized: "Sign In Again") : String(localized: "Sign In to Steam"),
                kind: .action,
                handler: { [weak self] in
                    guard !auth.isOnline, auth.steamId == accountID else { return }
                    self?.handlePresentLogin()
                }
            ))
        }
        return rows
    }

    @objc func handleFilterMenu() {
        guard isSteamWorkshopMode else { return }
        let service = SteamWorkshopService.shared
        guard !service.isBrowsingAuthorWorkshop else {
            syncBrowserContextControls()
            return
        }
        if filterPanelPopover.isShown {
            filterPanelPopover.performClose(nil)
            return
        }
        guard let window, let toolbar = filterToolbarItem.toolbar,
              toolbar === window.toolbar, let contentView = window.contentView else { return }
        filterPanelPopover.contentViewController = filterPanelController
        // 面板高度按分面内容拟合；先确保 loadView 已跑，否则读到的是默认值。
        filterPanelController.loadViewIfNeeded()
        filterPanelPopover.contentSize = NSSize(
            width: SteamWorkshopFilterPanelController.panelWidth,
            height: filterPanelController.preferredPanelHeight
        )
        filterScrollDismissal.watch(relativeTo: contentView)
        filterPanelPopover.show(relativeTo: filterToolbarItem)
    }

    @objc func handlePresentLogin() {
        guard isSteamWorkshopMode, accountActionsEnabled else { return }
        // SK2.2：唯一登录入口 = 模块持有的登录面板（二维码/账号密码）。
        SteamWorkshopService.shared.showLoginPanel()
    }

    @objc func handleLogout() {
        guard isSteamWorkshopMode, accountActionsEnabled, SteamWorkshopService.shared.steamAuth.isOnline else { return }
        SteamWorkshopService.shared.signOutEverywhere()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard isSteamWorkshopMode,
              let field = obj.object as? NSSearchField, field === searchField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        let service = SteamWorkshopService.shared
        let previousScope = publicQueryScope
        pendingSearchInput = (text, service.navigationVersion, service.steamAuth.steamId)
        if publicQueryScope != previousScope {
            syncSortPopup()
            syncTrendingWindowPopup()
        }
        searchDebounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.submitPendingSearch()
        }
        searchDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    /// A same-route page return consumes the retained input once. Author/feed
    /// navigation retires it because that same field now has a different scope.
    func submitPendingSearch() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        guard let input = pendingSearchInput else { return }
        let service = SteamWorkshopService.shared
        guard service.navigationVersion == input.navigation, service.steamAuth.steamId == input.account else {
            pendingSearchInput = nil
            syncSearchField()
            syncSortPopup()
            syncTrendingWindowPopup()
            return
        }
        guard isBrowserVisible else { return }
        pendingSearchInput = nil
        if service.browserQuery != input.text { service.browserQuery = input.text }
    }

    var isBrowserVisible: Bool {
        isSteamWorkshopMode && window?.isVisible == true && window?.isMiniaturized == false && !NSApp.isHidden
    }

    func discardPendingSearch() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        pendingSearchInput = nil
    }

    /// Same-page choices consume the field's draft before one navigation.
    /// The service remains the query owner; suppression only batches its setters.
    func applyQueryEdit(_ edit: () -> Void) {
        guard isBrowserVisible else { return }
        let service = SteamWorkshopService.shared
        guard !service.isBrowsingAuthorWorkshop else { return }
        let input = pendingSearchInput
        discardPendingSearch()
        let wasSuppressed = service.suppressAutomaticBrowseNavigation
        service.suppressAutomaticBrowseNavigation = true
        if let input, input.navigation == service.navigationVersion, input.account == service.steamAuth.steamId {
            service.setBrowserQuery(input.text)
        }
        edit()
        service.suppressAutomaticBrowseNavigation = wasSuppressed
        if !wasSuppressed { service.navigateToBrowse() }
    }

}
