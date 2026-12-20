//
//  PixabayBrowseControls.swift
//  MyWallpaperX — Modules/Pixabay/UI
//
//  Pixabay 专用工具栏控制器。
//  缩放度量由 Shared/Components/WallpaperLibraryGridMetrics 计算，偏好与命令由 App 注入。
//

import AppKit
import Combine

// MARK: - Item Identifiers（Pixabay专用，不与视频库 IDs 冲突）

extension NSToolbarItem.Identifier {
    static let pixabayFilter   = NSToolbarItem.Identifier("ToolbarPixabayFilter")
    static let pixabayZoom     = NSToolbarItem.Identifier("ToolbarPixabayZoom")
    static let pixabaySearch   = NSToolbarItem.Identifier("ToolbarPixabaySearch")
    static let pixabayOrder    = NSToolbarItem.Identifier("ToolbarPixabayOrder")
    static let pixabaySettings = NSToolbarItem.Identifier("ToolbarPixabaySettings")  // API Key 设置

}

// MARK: - PixabayBrowseControls

final class PixabayBrowseControls: NSObject, NSSearchFieldDelegate {

    weak var window:  NSWindow?

    private let filterPopover: NSPopover = { let value = NSPopover(); value.behavior = .transient; return value }()
    private lazy var filterScrollDismissal = ToolbarPopoverScrollDismissal(popover: filterPopover)

    var makeZoomAction: ((Int) -> (() -> Void)?)?

    private(set) var isPixabayMode = false
    private var subscriptions = Set<AnyCancellable>()
    /// 搜索防抖 Task，每次输入时取消上一次，延迟 400ms 后真正触发请求
    private var searchDebounceTask: Task<Void, Never>?
    private var pendingSearchAPIKey: String?

    let pixabayIdentifiers: [NSToolbarItem.Identifier] = [
        .pixabaySettings, NSToolbarItem.Identifier("downloadTasks"),
        .space,
        .pixabayOrder,
        .space,
        .pixabayFilter,
        .space,
        .pixabayZoom,
        .space,
        .pixabaySearch
    ]

    // MARK: - Init

    init(window: NSWindow?) {
        self.window  = window
        super.init()
        installObservers()
    }

    deinit {
        searchDebounceTask?.cancel()
    }

    // MARK: - Observers

    private func installObservers() {
        let service = PixabayService.shared
        service.$currentParams.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isPixabayMode else { return }
                self.syncFilterControl()
                self.syncOrderMenu()
            }.store(in: &subscriptions)
        service.$toolbarQuery.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isPixabayMode else { return }
                self.syncSearchField()
            }.store(in: &subscriptions)
    }

    // MARK: - 模式切换

    func windowVisibilityChanged(canSubmit: Bool) {
        guard isPixabayMode else { return }
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        if canSubmit { submitPendingSearch() }
    }

    func setActive(_ pixabay: Bool) {
        isPixabayMode = pixabay
        guard pixabay else {
            searchDebounceTask?.cancel(); searchDebounceTask = nil
            filterPopover.performClose(nil)
            return
        }
        // Preserve a draft left before its debounce fired, but submit it only
        // when the user returns to this source, through the original query owner.
        submitPendingSearch()
        syncFilterControl()
        syncSearchField()
        syncOrderMenu()
        zoomToolbarItem.menuFormRepresentation = zoomControl.menuRepresentation()
    }

    // MARK: - Item Factory

    func makeItem(for identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        switch identifier {
        case .pixabayFilter:   syncFilterControl(); return filterToolbarItem
        case .pixabayZoom:     return zoomToolbarItem
        case .pixabaySearch:   syncSearchField(); return searchToolbarItem
        case .pixabayOrder:    syncOrderMenu(); return orderToolbarItem
        case .pixabaySettings: return settingsToolbarItem
        default:          return nil
        }
    }

    lazy var zoomControl: WallpaperLibraryZoomControl = {
        let c = WallpaperLibraryZoomControl()
        c.makeAction = { [weak self] delta in
            guard let self, self.isPixabayMode else { return nil }
            return self.makeZoomAction?(delta)
        }
        return c
    }()

    lazy var zoomToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .pixabayZoom)
        item.label        = String(localized: "Zoom")
        item.paletteLabel = String(localized: "Zoom")
        item.toolTip      = String(localized: "Resize Pixabay Thumbnails")
        item.autovalidates = false
        item.view = zoomControl
        item.visibilityPriority = .low
        return item
    }()

    lazy var filterToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .pixabayFilter)
        item.label = String(localized: "Filter"); item.paletteLabel = String(localized: "Filter"); item.toolTip = String(localized: "Filter Pixabay")
        item.autovalidates = false
        let button = NSButton(title: String(localized: "Filter"), target: self, action: #selector(handleFilterAction))
        button.image = NSImage(systemSymbolName: WallpaperLibraryControlStyle.filterSymbol, accessibilityDescription: String(localized: "Filter"))
        button.imagePosition = .imageLeading
        WallpaperLibraryControlStyle.capsule(button)
        item.view = button
        return item
    }()

    // MARK: - 排序（主类存储属性）

    lazy var orderToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .pixabayOrder)
        item.label = String(localized: "Sort")
        item.paletteLabel = String(localized: "Sort")
        item.image = NSImage(systemSymbolName: WallpaperLibraryControlStyle.sortSymbol, accessibilityDescription: String(localized: "Sort"))
        let button = NSButton(title: "", target: self, action: #selector(handleOrderAction(_:)))
        WallpaperLibraryControlStyle.capsule(button)
        button.image = item.image
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(String(localized: "Sort"))
        item.view = button
        item.autovalidates = false
        return item
    }()

    // MARK: - 搜索框（NSSearchToolbarItem，与视频库实现对齐）

    lazy var searchField: NSSearchField = {
        let field = NSSearchField(frame: .zero)
        field.delegate = self
        field.placeholderString = String(localized: "Search Pixabay")
        field.setAccessibilityLabel(field.placeholderString)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }()

    lazy var searchToolbarItem: NSSearchToolbarItem = {
        let item = NSSearchToolbarItem(itemIdentifier: .pixabaySearch)
        item.label = String(localized: "Search")
        item.paletteLabel = String(localized: "Search Pixabay")
        item.toolTip = String(localized: "Explore Pixabay")
        item.autovalidates = false
        item.searchField = searchField
        searchField.widthAnchor.constraint(equalToConstant: WallpaperLibraryControlStyle.toolbarSearchWidth).isActive = true
        item.preferredWidthForSearchField = WallpaperLibraryControlStyle.toolbarSearchWidth
        item.visibilityPriority = .high
        return item
    }()

    // MARK: - API Key 设置按钮（view-based NSButton，无箭头，点击弹菜单）

    lazy var settingsButton: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(handleSettingsButtonAction))
        button.bezelStyle = .texturedRounded
        button.isBordered = true
        WallpaperLibraryControlStyle.toolbarAccountButton(button)
        button.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: "API Key")
        button.toolTip = String(localized: "Pixabay API Key Settings")
        return button
    }()

    lazy var settingsToolbarItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .pixabaySettings)
        item.label         = "API Key"
        item.paletteLabel  = String(localized: "API Key Settings")
        item.toolTip       = String(localized: "Change Pixabay API Key")
        item.autovalidates = false
        item.view          = settingsButton
        item.menuFormRepresentation = ToolbarMenu.menuRepresentation(title: "API Key", rows: settingsRows())
        item.visibilityPriority = .low
        return item
    }()
}

// MARK: - Zoom presentation (the page owns its preferred columns)

extension PixabayBrowseControls {

    func configureZoom(preferredColumns: Int, clipWidth: CGFloat) {
        zoomControl.update(preferredColumns: preferredColumns, clipWidth: clipWidth, canDispatch: makeZoomAction != nil)
        zoomToolbarItem.isEnabled = zoomControl.isEnabled
        zoomToolbarItem.menuFormRepresentation = zoomControl.menuRepresentation()
    }

    /// 外部（快捷键）触发搜索框聚焦
    func focusSearch() {
        guard isPixabayMode else { return }
        searchToolbarItem.beginSearchInteraction()
    }
}

// MARK: - Actions

extension PixabayBrowseControls {

    @objc private func handleFilterAction() {
        guard isPixabayMode, WallpaperLibrarySheetPresentation.permitsInput(in: window),
              let toolbar = filterToolbarItem.toolbar, toolbar === window?.toolbar,
              let content = window?.contentView else { return }
        if filterPopover.isShown { filterPopover.performClose(nil); return }
        let panel = makeFilterPanel()
        filterPopover.contentViewController = panel; panel.loadViewIfNeeded()
        filterPopover.contentSize = panel.preferredContentSize
        filterScrollDismissal.watch(relativeTo: content)
        filterPopover.show(relativeTo: filterToolbarItem)
    }

    private func makeFilterPanel() -> WallpaperFilterPanelController {
        let service = PixabayService.shared
        return PixabayFilterPanel.make(service: service) { [weak self] change in
            guard let self, isPixabayMode, WallpaperLibrarySheetPresentation.permitsInput(in: window) else { return }
            searchDebounceTask?.cancel(); searchDebounceTask = nil
            pendingSearchAPIKey = nil
            var query = service.currentParams
            query.query = service.toolbarQuery; query.page = 1
            change(&query)
            guard query != service.currentParams else { return }
            service.toolbarCategory = query.category
            service.search(params: query)
            syncFilterControl()
        }
    }

    private func chooseOrder(_ order: PixabayOrder) {
        guard isPixabayMode else { return }
        searchDebounceTask?.cancel(); searchDebounceTask = nil
        pendingSearchAPIKey = nil
        PixabayService.shared.searchWithCurrentContext(order: order)
        syncOrderMenu()
    }

    @objc private func handleSettingsButtonAction(_ sender: NSButton) {
        guard isPixabayMode, WallpaperLibrarySheetPresentation.permitsInput(in: window) else { return }
        filterPopover.performClose(nil)
        ToolbarMenu.popUp(anchor: sender, rows: settingsRows())
    }

    private func settingsRows() -> [ToolbarMenu.Row] {
        [
            ToolbarMenu.Row(
                title: String(localized: "Change API Key"),
                kind: .action,
                handler: { [weak self] in self?.handleChangeAPIKey() }
            ),
            .separator(),
            ToolbarMenu.Row(
                title: String(localized: "Clear and Return to Sign-In"),
                kind: .action,
                handler: { [weak self] in self?.handleClearAPIKey() }
            )
        ]
    }

    @objc private func handleChangeAPIKey() {
        guard isPixabayMode else { return }
        NotificationCenter.default.post(name: .pixabayShowAPIKeySettings, object: nil)
    }

    @objc private func handleClearAPIKey() {
        guard isPixabayMode else { return }
        NotificationCenter.default.post(name: .pixabayClearAPIKey, object: nil)
    }

    // NSSearchFieldDelegate：与视频库实现对齐，用 delegate 替代 target/action
    func controlTextDidChange(_ obj: Notification) {
        guard isPixabayMode, let field = obj.object as? NSSearchField, field === searchField else { return }
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        let service = PixabayService.shared
        service.toolbarQuery = query
        let apiKey = service.apiKey
        pendingSearchAPIKey = apiKey
        // 防抖：取消上次延迟任务，400ms 内无新输入才真正发起请求
        searchDebounceTask?.cancel()
        searchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            // Clearing or replacing a key revokes an input that was queued
            // under the previous source context, without a second query owner.
            guard let self, !Task.isCancelled else { return }
            self.searchDebounceTask = nil
            guard service.toolbarQuery == query else { return }
            self.submitPendingSearch()
        }
    }

    private func submitPendingSearch() {
        guard isPixabayMode, window?.isVisible == true, window?.isMiniaturized == false, !NSApp.isHidden else { return }
        let service = PixabayService.shared
        let key = service.apiKey
        if let pendingSearchAPIKey, pendingSearchAPIKey != key {
            self.pendingSearchAPIKey = nil
            if !key.trimmingCharacters(in: .whitespaces).isEmpty { service.toolbarQuery = service.currentParams.query }
            return
        }
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty,
              pendingSearchAPIKey != nil || service.hasLoadedOnce else { return }
        pendingSearchAPIKey = nil
        if service.toolbarQuery != service.currentParams.query { service.searchWithCurrentContext() }
    }

    /// 切换到在线模式时同步控件状态，避免重建后选中项丢失
    private func syncFilterControl() {
        filterToolbarItem.menuFormRepresentation = ActionMenuItem(title: String(localized: "Filter"), symbol: WallpaperLibraryControlStyle.filterSymbol) { [weak self] in
            self?.handleFilterAction()
        }
        if filterPopover.isShown { (filterPopover.contentViewController as? WallpaperFilterPanelController)?.synchronize() }
    }

    private func syncSearchField() {
        let query = PixabayService.shared.toolbarQuery
        // A source echo must not remove the separator currently being typed
        // between words or reset the field editor's insertion point.
        if searchField.stringValue.trimmingCharacters(in: .whitespaces) != query {
            searchField.stringValue = query
        }
    }

    private func syncOrderMenu() {
        let current = PixabayService.shared.currentParams.order
        let menu = NSMenu()
        for order in PixabayOrder.allCases {
            let item = ActionMenuItem(title: order.displayName, symbol: "") { [weak self] in self?.chooseOrder(order) }
            item.state = order == current ? .on : .off
            menu.addItem(item)
        }
        (orderToolbarItem.view as? NSButton)?.menu = menu
        let overflow = NSMenuItem(title: String(localized: "Sort"), action: nil, keyEquivalent: "")
        overflow.submenu = menu
        orderToolbarItem.menuFormRepresentation = overflow
        orderToolbarItem.toolTip = String(localized: "Sort: \(current.displayName)")
    }

    @objc private func handleOrderAction(_ sender: NSButton) {
        guard let menu = sender.menu else { return }
        ToolbarMenu.popUp(anchor: sender, menu: menu)
    }

}

// MARK: - 模块内通知名

extension Notification.Name {
    /// 工具栏「API Key」按钮 → 更改面板
    static let pixabayShowAPIKeySettings = Notification.Name("PixabayShowAPIKeySettings")
    /// 工具栏「清空 API Key」→ 返回登录界面
    static let pixabayClearAPIKey        = Notification.Name("PixabayClearAPIKey")
}
