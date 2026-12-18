//
//  AppKitSteamWorkshopBrowserView.swift
//  MyWallpaperX
//

import AppKit
import Combine

final class AppKitSteamWorkshopBrowserView: NSView, ListThumbnailTintProviding {
    let listThumbnailTintSource = ListThumbnailTintSource()
    var preferredColumns = 5 {
        didSet { if currentState == .grid { gridView.preferredColumns = preferredColumns } }
    }
    var animatesContentAppearance = true
    var clipWidth: CGFloat { currentState == .grid && gridView.window != nil ? gridView.clipWidth : 0 }
    func scrollToTop() { if currentState == .grid { gridView.scrollToTop() } }
    var selectedItem: SteamWorkshopBrowserItem? { gridView.selectedItem }
    var orderedSelection: [WallpaperReference] { gridView.orderedSelection }
    var selectedPrimaryCommand: (title: String, action: () -> Void)? { gridView.selectedPrimaryAction }
    @discardableResult func inspectSelectedItem() -> Bool { gridView.inspectSelectedItem() }
    var onClipWidthChange: ((CGFloat) -> Void)? {
        didSet { onClipWidthChange?(clipWidth) }
    }
    var makeOrganization: ((SteamWorkshopBrowserItem) -> AppKitSteamWorkshopBrowserItem.OrganizationPresentation?)? {
        didSet { gridView.makeOrganization = makeOrganization }
    }
    var makeInspectorActions: ((SteamWorkshopBrowserItem) -> WallpaperInspectorActions?)? {
        didSet { refreshInspectorActions() }
    }
    var makeOrganizationMenu: ((SteamWorkshopBrowserItem) -> NSMenu?)? {
        didSet { gridView.makeOrganizationMenu = makeOrganizationMenu }
    }
    var makeSelectionMenu: (() -> NSMenu?)? {
        didSet { gridView.makeSelectionMenu = makeSelectionMenu }
    }

    func refreshLibraryActions() {
        gridView.refreshLibraryActions()
        refreshInspectorActions()
    }

    private func refreshInspectorActions() {
        if selection.current().isSelecting {
            if service.selectedBrowserItem != nil { service.dismissItemDetail() }
            if latestInspectorItem != nil { syncSelectedInspectorItem(nil) }
            return
        }
        guard let item = latestInspectorItem else { return }
        inspectorDetailView?.updateLibraryActions(makeInspectorActions?(item))
    }
    private enum ContentState: Equatable {
        case loading(String)
        case error(String)
        case empty(symbolName: String, message: String)
        case grid
    }

    private let service = SteamWorkshopService.shared
    private let selection: WallpaperLibrarySelectionBinding
    private let contentHost = NSView()
    private var cancellables = Set<AnyCancellable>()
    private var currentState: ContentState?
    private var contentSyncPending = false
    private var authorTransitionPending = false
    private var authorTransitionWatchdog: DispatchWorkItem?
    private var overlayView: NSView?
    private var gridInstalled = false
    private var inspectorDetailView: AppKitSteamWorkshopItemDetailView?
    private var lastRequestedCardID: String?
    private var visibleCardID: String?
    private var latestInspectorItem: SteamWorkshopBrowserItem?
    private var isHandlingHostClose = false
    /// One visible demand per view, balanced across hiding, minimization and detachment.
    private var isBrowsePanelActive = false
    private var visibilitySubscription: AnyCancellable?

    var opensDetailsOnSingleClick: () -> Bool = { false }
    private lazy var gridView = AppKitSteamWorkshopBrowserContainerView(
        service: service, selection: selection,
        onOpen: { [weak self] item in
            self?.service.toggleItemDetail(item)
        },
        onDownload: { [weak self] item in
            self?.service.requestDownloadForBrowserItem(item)
        },
        onSetAsWallpaper: { [weak self] record in
            self?.service.setAsWallpaper(record)
        },
        onCancelDownload: { [weak self] item in
            self?.service.cancelDownload(itemID: item.id)
        }
    )

    init(selection: WallpaperLibrarySelectionBinding) {
        self.selection = selection
        super.init(frame: .zero)
        setup()
        observeService()
        observeInspectorHost()
        syncContent(force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let wasAttached = visibilitySubscription != nil
        visibilitySubscription = nil
        guard let window else {
            updateBrowsePanelVisibility()
            if wasAttached {
                InspectorHostActions.postClose(module: .steamWorkshop)
                service.dismissItemDetail()
            }
            return
        }
        let changes = [window.publisher(for: \.isVisible, options: [.new]).map { _ in () }.eraseToAnyPublisher()]
            + [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification].map {
                NotificationCenter.default.publisher(for: $0, object: window).map { _ in () }.eraseToAnyPublisher()
            } + [NSApplication.didHideNotification, NSApplication.didUnhideNotification].map {
                NotificationCenter.default.publisher(for: $0, object: NSApp).map { _ in () }.eraseToAnyPublisher()
            }
        visibilitySubscription = Publishers.MergeMany(changes).sink { [weak self] in
            MainActor.assumeIsolated { self?.updateBrowsePanelVisibility() }
        }
        updateBrowsePanelVisibility(isEntry: true)
    }

    override func viewDidHide() { super.viewDidHide(); updateBrowsePanelVisibility() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateBrowsePanelVisibility() }

    private func updateBrowsePanelVisibility(isEntry: Bool = false) {
        let active = window?.isVisible == true && window?.isMiniaturized == false
            && !NSApp.isHidden && !isHiddenOrHasHiddenAncestor
        guard active != isBrowsePanelActive else { return }
        isBrowsePanelActive = active
        guard active else { service.noteBrowsePanelDetached(); return }
        service.noteBrowsePanelAttached()
        gridView.opensDetailsOnSingleClick = { [weak self] in self?.opensDetailsOnSingleClick() == true }
        if isEntry || service.browserState == .idle || service.browserState == .loading { service.prepareForBrowserEntry() }
        syncContent(force: true)
        syncSelectedInspectorItem(service.selectedBrowserItem)
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        translatesAutoresizingMaskIntoConstraints = false

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentHost)
        NSLayoutConstraint.activate([
            contentHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentHost.topAnchor.constraint(equalTo: topAnchor),
            contentHost.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        installGridIfNeeded()
    }

    private func installGridIfNeeded() {
        guard !gridInstalled else { return }
        gridInstalled = true
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.alphaValue = 0
        contentHost.addSubview(gridView)
        NSLayoutConstraint.activate([
            gridView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            gridView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            gridView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor)
        ])
        gridView.onContentCommitted = { [weak self] in
            guard let self, self.authorTransitionPending, self.service.browserState == .loaded else { return }
            self.authorTransitionPending = false
            self.authorTransitionWatchdog?.cancel()
            self.authorTransitionWatchdog = nil
            self.syncContent()
        }
    }

    private func observeService() {
        service.$navigationVersion.combineLatest(service.$browserQuery)
            .map { [weak service] version, query in (version, service?.isBrowsingAuthorWorkshop == true ? query : "") }
            .removeDuplicates(by: ==)
            .dropFirst()
            .sink { [weak self] _ in self?.gridView.resetSelection() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: Notification.Name("SteamWorkshopAuthorTransitionWillBegin"), object: service)
            .sink { [weak self] notification in
                guard let self else { return }
                self.authorTransitionPending = true
                self.authorTransitionWatchdog?.cancel()
                let watchdog = DispatchWorkItem { [weak self] in
                    guard let self, self.authorTransitionPending else { return }
                    self.authorTransitionPending = false
                    self.gridView.cancelRouteTransition()
                    self.syncContent()
                }
                self.authorTransitionWatchdog = watchdog
                DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: watchdog)
                self.gridView.beginRouteTransition(overlayHost: self.contentHost, animated: self.animatesContentAppearance)
                self.clearGridForAuthorTransition(allowRestoredRows: notification.userInfo?["returnsToBrowse"] as? Bool == true,
                    watchdog: watchdog)
            }
            .store(in: &cancellables)
        let syncPublishers: [AnyPublisher<Void, Never>] = [
            service.$displayedBrowserItems.map { _ in () }.eraseToAnyPublisher(),
            service.$browserState.map { _ in () }.eraseToAnyPublisher(),
            service.$hasMoreBrowserItems.map { _ in () }.eraseToAnyPublisher(),
            service.$browserContentMode.map { _ in () }.eraseToAnyPublisher(),
            service.$browserQuery.map { _ in () }.eraseToAnyPublisher(),
            service.$source.map { _ in () }.eraseToAnyPublisher(),
            service.$isBrowsingAuthorWorkshop.map { _ in () }.eraseToAnyPublisher(),
            service.$activeAuthorWorkshopName.map { _ in () }.eraseToAnyPublisher(),
            service.steamAuth.$steamId.map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(syncPublishers)
            .sink { [weak self] in self?.scheduleContentSync() }
            .store(in: &cancellables)

        service.$selectedBrowserItem
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.syncSelectedInspectorItem(self.service.selectedBrowserItem)
            }
            .store(in: &cancellables)
    }

    // MainActor publishers can emit several facts for one navigation. Read
    // them once after that turn, not separately for every willSet.
    private func scheduleContentSync() {
        guard !contentSyncPending else { return }
        contentSyncPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.contentSyncPending = false
            self.syncContent()
        }
    }

    private func clearGridForAuthorTransition(allowRestoredRows: Bool, watchdog: DispatchWorkItem) {
        guard allowRestoredRows else { gridView.clearForRouteTransition(); return }
        let destinationVersion = service.navigationVersion + 1
        // The service restores Back synchronously. Read its result before
        // committing an empty AppKit snapshot in front of ready rows.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.authorTransitionPending, self.authorTransitionWatchdog === watchdog,
                  self.service.navigationVersion == destinationVersion,
                  !self.service.isBrowsingAuthorWorkshop else { return }
            if self.service.browserState == .loaded, !self.service.displayedBrowserItems.isEmpty { return }
            self.gridView.clearForRouteTransition()
        }
    }

    private func observeInspectorHost() {
        NotificationCenter.default.publisher(for: .inspectorHostDidPresent)
            .sink { [weak self] notification in self?.handleInspectorDidPresent(notification) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .inspectorHostDidClose)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in self?.handleInspectorDidClose(notification) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .inspectorHostCloseRequested)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in self?.handleInspectorCloseRequested(notification) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .moduleDidBecomeActive)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in self?.handleModuleActivation(notification) }
            .store(in: &cancellables)
    }

    private func contentState() -> ContentState {
        switch service.browserState {
        case .idle, .loading:
            return .loading(loadingText)
        case .failed(let message):
            return .error(message)
        case .loaded:
            // A locally filtered page does not exhaust the remote collection.
            if service.hasVisibleBrowserItems || service.hasMoreBrowserItems {
                return .grid
            }
            if let message = personalLoginGuidance {
                return .empty(symbolName: "person.crop.circle", message: message)
            }
            return .empty(symbolName: "square.grid.2x2", message: emptyStateMessage)
        }
    }

    private var loadingText: String {
        service.isBrowsingAuthorWorkshop
            ? String(localized: "Fetching the Workshop list for \(service.activeAuthorWorkshopName ?? String(localized: "Author"))…")
            : String(localized: "Fetching Workshop \(service.browserContentMode.displayName) list...")
    }

    private var emptyStateMessage: String {
        let trimmedQuery = service.browserQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if service.isBrowsingAuthorWorkshop,
           !trimmedQuery.isEmpty,
           !service.browserItems.isEmpty {
            return String(localized: "No matches among the loaded artwork by this author")
        }
        return service.isBrowsingAuthorWorkshop
            ? String(localized: "\(service.activeAuthorWorkshopName ?? String(localized: "Unknown Author")) has no accessible items")
            : String(localized: "No \(service.browserContentMode.displayName) items were fetched with the current filters")
    }

    /// The account route remains the sole authentication authority. This view
    /// only derives the personal-feed presentation from that live identity;
    /// it neither stores a second login flag nor starts authentication.
    private var personalLoginGuidance: String? {
        guard service.shouldUseSteamKitPersonal,
              !service.steamAuth.isOnline else {
            return nil
        }
        return String(localized: "Sign in to Steam to view “\(service.source.displayName)” for the current account. Use “Sign In to Steam” in the toolbar.")
    }

    private func syncContent(force: Bool = false) {
        installGridIfNeeded()
        if authorTransitionPending {
            switch service.browserState {
            case .failed:
                authorTransitionPending = false
                authorTransitionWatchdog?.cancel()
                gridView.cancelRouteTransition()
            case .loaded where service.displayedBrowserItems.isEmpty
                && (!service.hasMoreBrowserItems || !service.allowsAutomaticBrowserContinuation):
                authorTransitionPending = false
                authorTransitionWatchdog?.cancel()
                gridView.cancelRouteTransition()
            case .idle, .loading, .loaded: break
            }
        }
        let nextState = authorTransitionPending ? .loading(loadingText) : contentState()
        guard force || nextState != currentState else { return }
        listThumbnailTintSource.forward(from: nextState == .grid ? gridView.listThumbnailTintSource : nil)
        currentState = nextState
        overlayView?.removeFromSuperview()
        overlayView = nil
        if nextState != .grid { onClipWidthChange?(0) }
        gridView.allowsHitTesting = nextState == .grid

        guard nextState != .grid else {
            gridView.preferredColumns = preferredColumns
            gridView.onClipWidthChange = { [weak self] width in
                guard let self, self.currentState == .grid else { return }
                self.onClipWidthChange?(width)
            }
            gridView.alphaValue = 1
            return
        }

        gridView.alphaValue = 0
        let contentView: NSView
        switch nextState {
        case .loading(let message):
            contentView = WallpaperLibraryControlStyle.gridState(label: NSTextField(labelWithString: message))
        case .error(let message):
            contentView = makeErrorStateView(message: message)
        case .empty(let symbolName, let message):
            contentView = WallpaperLibraryControlStyle.gridState(symbol: symbolName, label: NSTextField(wrappingLabelWithString: message))
        case .grid:
            return
        }
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
            contentView.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
            contentView.leadingAnchor.constraint(greaterThanOrEqualTo: contentHost.leadingAnchor, constant: 32),
            contentView.trailingAnchor.constraint(lessThanOrEqualTo: contentHost.trailingAnchor, constant: -32),
            contentView.topAnchor.constraint(greaterThanOrEqualTo: contentHost.topAnchor, constant: 32),
            contentView.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor, constant: -32)
        ])
        overlayView = contentView
    }

    private func makeErrorStateView(message: String) -> NSView {
        let stack = WallpaperLibraryControlStyle.gridState(symbol: "wifi.exclamationmark",
            label: NSTextField(labelWithString: service.isBrowsingAuthorWorkshop ? String(localized: "Couldn’t Fetch Creator Workshop Info") : String(localized: "Couldn’t Fetch Workshop Info")), message: message)
        let retryButton = NSButton(title: String(localized: "Retry"), target: self, action: #selector(retryBrowserFetch))
        WallpaperLibraryControlStyle.capsule(retryButton, bezelStyle: .glass)
        stack.addArrangedSubview(retryButton)
        return stack
    }





    private func syncSelectedInspectorItem(_ item: SteamWorkshopBrowserItem?) {
        if item != nil, selection.current().isSelecting {
            service.dismissItemDetail()
            return
        }
        latestInspectorItem = item
        guard !isHandlingHostClose else { return }

        guard let item else {
            if let cardID = visibleCardID ?? lastRequestedCardID {
                InspectorHostActions.postClose(module: .steamWorkshop, cardID: cardID)
            } else {
                removeInspectorContent()
            }
            return
        }

        let presentation = makePresentation(for: item)
        lastRequestedCardID = presentation.cardID
        if visibleCardID == presentation.cardID {
            installInspectorContent(for: item)
            return
        }
        InspectorHostActions.postOpen(module: .steamWorkshop, presentation: presentation)
    }

    private func makePresentation(for item: SteamWorkshopBrowserItem) -> InspectorHostPresentation {
        .infoPanel(
            cardID: item.id,
            title: item.title,
            subtitle: item.author.isEmpty ? service.currentPageTitle : item.author,
            preferredWidth: TrailingPanelMetrics.inspectorPreferredWidth
        )
    }

    private func handleInspectorDidPresent(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostRequest,
              request.token.module == .steamWorkshop,
              let item = latestInspectorItem,
              request.token.cardID == makePresentation(for: item).cardID else {
            return
        }

        visibleCardID = request.token.cardID
        installInspectorContent(for: item)
    }

    private func handleInspectorCloseRequested(_ notification: Notification) {
        guard let dismissRequest = notification.object as? InspectorHostDismissRequest,
              let visibleCardID,
              dismissRequest.matches(.init(module: .steamWorkshop, cardID: visibleCardID)) else { return }
        self.visibleCardID = nil
    }

    private func handleInspectorDidClose(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostRequest,
              request.token.module == .steamWorkshop,
              request.token.cardID == (lastRequestedCardID ?? visibleCardID) else {
            return
        }

        isHandlingHostClose = true
        visibleCardID = nil
        lastRequestedCardID = nil
        removeInspectorContent()
        if service.selectedBrowserItem?.id == request.token.cardID { service.dismissItemDetail() }
        isHandlingHostClose = false
    }

    private func handleModuleActivation(_ notification: Notification) {
        guard let moduleRawValue = notification.userInfo?["module"] as? String,
              moduleRawValue != ModuleIdentifier.steamWorkshop.rawValue,
              latestInspectorItem != nil else {
            return
        }

        InspectorHostActions.postClose(module: .steamWorkshop, cardID: visibleCardID ?? lastRequestedCardID)
        visibleCardID = nil
        lastRequestedCardID = nil
        removeInspectorContent()
        service.dismissItemDetail()
    }

    private func installInspectorContent(for item: SteamWorkshopBrowserItem) {
        let detailView: AppKitSteamWorkshopItemDetailView
        if let existing = inspectorDetailView {
            existing.update(item: item)
            existing.updateLibraryActions(makeInspectorActions?(item))
            detailView = existing
        } else {
            let created = AppKitSteamWorkshopItemDetailView(item: item, service: service, libraryActions: makeInspectorActions?(item))
            inspectorDetailView = created
            detailView = created
        }

        InspectorHostActions.postMount(
            module: .steamWorkshop,
            cardID: makePresentation(for: item).cardID,
            hostedView: detailView
        )
    }

    private func removeInspectorContent() {
        inspectorDetailView?.removeFromSuperview()
        inspectorDetailView = nil
    }

    @objc private func retryBrowserFetch() {
        service.refresh()
    }
}
