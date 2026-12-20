//
//  SteamWorkshopBrowseControls.swift
//  MyWallpaperX
//

import AppKit
import Combine

extension NSToolbarItem.Identifier {
    static let steamAuthorBack = NSToolbarItem.Identifier("ToolbarSteamAuthorBack")
    static let steamSort = NSToolbarItem.Identifier("ToolbarSteamSort")
    static let steamPersonalList = NSToolbarItem.Identifier("ToolbarSteamPersonalList")
    static let steamTrendingWindow = NSToolbarItem.Identifier("ToolbarSteamTrendingWindow")
    static let steamFilter = NSToolbarItem.Identifier("ToolbarSteamFilter")
    static let steamAccount = NSToolbarItem.Identifier("ToolbarSteamAccount")
    static let steamZoom = NSToolbarItem.Identifier("ToolbarSteamZoom")
    static let steamSearch = NSToolbarItem.Identifier("ToolbarSteamSearch")
}

final class SteamWorkshopBrowseControls: NSObject, NSSearchFieldDelegate {

    weak var window: NSWindow?
    var titleUpdateHandler: ((String) -> Void)?
    var makeZoomAction: ((Int) -> (() -> Void)?)?

    /// 筛选面板（分面复选）的 popover 容器，配置一次复用。
    let filterPanelPopover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        return popover
    }()
    private(set) lazy var filterScrollDismissal = ToolbarPopoverScrollDismissal(popover: filterPanelPopover)
    private(set) lazy var filterPanelController = SteamWorkshopFilterPanelController(service: .shared,
        apply: { [weak self] edit in self?.applyQueryEdit(edit) })

    private(set) var isSteamWorkshopMode = false
    /// One field owns one unsubmitted draft and deadline. Page exit cancels
    /// the deadline; returning to the same navigation can consume the draft.
    var searchDebounceWorkItem: DispatchWorkItem?
    var pendingSearchInput: (text: String, navigation: Int, account: String?)?
    private var cancellables = Set<AnyCancellable>()

    private let discoveryBrowserIdentifiers: [NSToolbarItem.Identifier] = [
        .steamAccount, NSToolbarItem.Identifier("downloadTasks"),
        .space,
        .steamTrendingWindow,
        .space,
        .steamSort, .steamFilter,
        .space,
        .steamZoom,
        .space,
        .steamSearch
    ]

    private let authorWorkshopBrowserIdentifiers: [NSToolbarItem.Identifier] = [
        .steamAuthorBack,
        .space,
        .steamAccount, NSToolbarItem.Identifier("downloadTasks"),
        .space,
        .steamZoom,
        .space,
        .steamSearch
    ]

    var browserIdentifiers: [NSToolbarItem.Identifier] {
        if SteamWorkshopService.shared.isBrowsingAuthorWorkshop {
            return authorWorkshopBrowserIdentifiers
        }
        return SteamWorkshopService.shared.source.isPersonal
            ? personalBrowserIdentifiers
            : discoveryBrowserIdentifiers
    }

    init(window: NSWindow?) {
        self.window = window
        super.init()
        installObservers()
    }

    deinit {
        searchDebounceWorkItem?.cancel()
    }

    private func installObservers() {
        // SK2.2：账号按钮随新登录路线状态刷新。
        SteamWorkshopService.shared.steamAuth.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureAuthItems()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.steamAuth.$steamId
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureAuthItems()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.steamAuth.$expired
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureAuthItems()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$browsingNeedsSignIn
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureAuthItems()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$source
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncSortPopup()
                self?.syncPersonalListPopup()
                self?.syncTrendingWindowPopup()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$browserContentMode
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureFilterItem()
                self?.syncSearchField()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$trendingWindow
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncTrendingWindowPopup()
            }
            .store(in: &cancellables)

        Publishers.Merge(
            SteamWorkshopService.shared.$browserQuery.removeDuplicates().map { _ in () },
            SteamWorkshopService.shared.$discoverySearchOrder.removeDuplicates().map { _ in () }
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isSteamWorkshopMode else { return }
                self.syncSortPopup()
                self.syncTrendingWindowPopup()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$browserSectionTitle
            .receive(on: RunLoop.main)
            .sink { [weak self] title in
                guard let self, self.isSteamWorkshopMode else { return }
                self.titleUpdateHandler?(title)
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$isBrowsingAuthorWorkshop
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncBrowserContextControls()
            }
            .store(in: &cancellables)

        SteamWorkshopService.shared.$facetFilters
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.configureFilterItem()
            }
            .store(in: &cancellables)
    }

    func windowVisibilityChanged(canSubmit: Bool) {
        guard isSteamWorkshopMode else { return }
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        if canSubmit { submitPendingSearch() }
    }

    func setActive(_ enabled: Bool) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        guard enabled else {
            filterPanelPopover.close()
            isSteamWorkshopMode = false
            return
        }
        isSteamWorkshopMode = true
        submitPendingSearch()
        syncBrowserContextControls()
        configureAuthItems()
        zoomToolbarItem.menuFormRepresentation = zoomControl.menuRepresentation()
    }

    /// 按钮展示当前值与下拉指示，菜单生命周期由 NSMenu 管理。
    private func makePullDownButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        button.imagePosition = .imageTrailing
        return button
    }

    lazy var personalListButton = makePullDownButton(
        title: SteamWorkshopSource.mySubscriptions.displayName,
        action: #selector(handlePersonalListAction(_:))
    )

    lazy var personalListToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamPersonalList)
        item.label = String(localized: "List")
        item.paletteLabel = String(localized: "Personal List")
        item.toolTip = String(localized: "Switch Steam Personal List")
        item.autovalidates = false
        item.view = personalListButton
        return item
    }()

    lazy var zoomControl: WallpaperLibraryZoomControl = {
        let control = WallpaperLibraryZoomControl()
        control.makeAction = { [weak self] delta in
            guard let self, self.isSteamWorkshopMode else { return nil }
            return self.makeZoomAction?(delta)
        }
        return control
    }()

    lazy var zoomToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamZoom)
        item.label = String(localized: "Zoom")
        item.paletteLabel = String(localized: "Zoom")
        item.toolTip = String(localized: "Resize Item Cards")
        item.autovalidates = false
        item.view = zoomControl
        item.visibilityPriority = .low
        return item
    }()

    lazy var authorBackButton: NSButton = {
        let button = NSButton(title: String(localized: "Back"), target: self, action: #selector(handleBackToDiscovery))
        WallpaperLibraryControlStyle.capsule(button)
        button.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: String(localized: "Back"))
        button.imagePosition = .imageLeading
        return button
    }()

    lazy var authorBackToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamAuthorBack)
        item.label = String(localized: "Back")
        item.paletteLabel = String(localized: "Back")
        item.toolTip = String(localized: "Back to the Previous Workshop Page")
        item.autovalidates = false
        item.view = authorBackButton
        return item
    }()

    lazy var sortButton: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(handleSortAction(_:)))
        button.image = NSImage(systemSymbolName: WallpaperLibraryControlStyle.sortSymbol, accessibilityDescription: String(localized: "Sort"))
        WallpaperLibraryControlStyle.capsule(button)
        return button
    }()

    lazy var sortToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamSort)
        item.label = String(localized: "Browse Sources")
        item.paletteLabel = String(localized: "Browse Sources")
        item.toolTip = String(localized: "Switch Workshop Browsing Source")
        item.autovalidates = false
        item.view = sortButton
        return item
    }()

    lazy var trendingWindowButton = makePullDownButton(
        title: SteamWorkshopTrendingWindow.week.displayName,
        action: #selector(handleTrendingWindowAction(_:))
    )

    lazy var trendingWindowToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamTrendingWindow)
        item.label = String(localized: "Time Range")
        item.paletteLabel = String(localized: "Time Range")
        item.toolTip = String(localized: "Change Most Popular Time Range")
        item.autovalidates = false
        item.view = trendingWindowButton
        return item
    }()

    lazy var filterButton: NSButton = {
        let button = NSButton(title: String(localized: "Filter"), target: self, action: #selector(handleFilterMenu))
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: WallpaperLibraryControlStyle.filterSymbol, accessibilityDescription: String(localized: "Filter"))
        button.imagePosition = .imageLeading
        return button
    }()

    lazy var filterToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamFilter)
        item.label = String(localized: "Filter")
        item.paletteLabel = String(localized: "Filter")
        item.toolTip = String(localized: "Choose type, age rating, and resolution filter rules")
        item.autovalidates = false
        item.view = filterButton
        return item
    }()

    lazy var searchField: NSSearchField = {
        let field = NSSearchField(frame: .zero)
        field.delegate = self
        field.placeholderString = String(localized: "Search")
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.recentsAutosaveName = nil
        field.maximumRecents = 0
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }()

    lazy var searchToolbarItem: NSSearchToolbarItem = {
        let item = NSSearchToolbarItem(itemIdentifier: .steamSearch)
        item.label = String(localized: "Search Workshop")
        item.paletteLabel = String(localized: "Search Workshop")
        item.toolTip = String(localized: "Search Workshop")
        item.autovalidates = false
        item.searchField = searchField
        searchField.widthAnchor.constraint(equalToConstant: WallpaperLibraryControlStyle.toolbarSearchWidth).isActive = true
        item.preferredWidthForSearchField = WallpaperLibraryControlStyle.toolbarSearchWidth
        item.visibilityPriority = .high
        return item
    }()

    lazy var accountButton: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(handleAccountMenu))
        button.bezelStyle = .texturedRounded
        button.setButtonType(.momentaryPushIn)
        button.isBordered = true
        WallpaperLibraryControlStyle.toolbarAccountButton(button)
        return button
    }()

    lazy var accountToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .steamAccount)
        item.label = String(localized: "Account")
        item.paletteLabel = String(localized: "Steam Account")
        item.toolTip = String(localized: "Open Steam Sign-In Page")
        item.autovalidates = false
        item.view = accountButton
        return item
    }()

}

extension SteamWorkshopBrowseControls {
    func makeItem(for identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        switch identifier {
        case .steamAuthorBack:
            configureAuthorBackItem()
            return authorBackToolbarItem
        case .steamSort:
            syncSortPopup()
            return sortToolbarItem
        case .steamPersonalList:
            syncPersonalListPopup()
            return personalListToolbarItem
        case .steamTrendingWindow:
            syncTrendingWindowPopup()
            return trendingWindowToolbarItem
        case .steamFilter:
            configureFilterItem()
            return filterToolbarItem
        case .steamAccount:
            configureAuthItems()
            return accountToolbarItem
        case .steamZoom: return zoomToolbarItem
        case .steamSearch:
            syncSearchField()
            return searchToolbarItem
        default: return nil
        }
    }

    var personalBrowserIdentifiers: [NSToolbarItem.Identifier] {
        [
            .steamAuthorBack,
            .space,
            .steamAccount, NSToolbarItem.Identifier("downloadTasks"),
            .space,
            .steamPersonalList,
            .space,
            .steamSort, .steamFilter,
            .space,
            .steamZoom,
            .space,
            .steamSearch
        ]
    }

}
