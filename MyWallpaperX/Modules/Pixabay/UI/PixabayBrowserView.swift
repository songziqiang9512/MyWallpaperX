//
//  PixabayBrowserView.swift
//  MyWallpaperX — Modules/Pixabay/UI
//

import AppKit
import Combine

final class PixabayBrowserView: NSView, ListThumbnailTintProviding {
    let listThumbnailTintSource = ListThumbnailTintSource()
    var preferredColumns = 5 {
        didSet { currentGrid?.preferredColumns = preferredColumns }
    }
    var clipWidth: CGFloat { currentGrid?.window == nil ? 0 : currentGrid?.clipWidth ?? 0 }
    var onClipWidthChange: ((CGFloat) -> Void)? {
        didSet { onClipWidthChange?(clipWidth) }
    }
    var makeOrganization: ((PixabayVideoItem) -> WallpaperInspectorActions?)? {
        didSet { currentGrid?.makeOrganization = makeOrganization }
    }
    var onInspect: ((PixabayVideoItem) -> Void)? {
        didSet { currentGrid?.onInspect = onInspect }
    }
    var onSelectionChange: ((PixabayVideoItem?) -> Void)? {
        didSet { currentGrid?.onSelectionChange = onSelectionChange }
    }
    var makeSelectionMenu: (() -> NSMenu?)? {
        didSet { currentGrid?.makeSelectionMenu = makeSelectionMenu }
    }
    var selectedItem: PixabayVideoItem? { currentGrid?.selectedItem }
    var orderedSelection: [WallpaperReference] { currentGrid?.orderedSelection ?? [] }
    var selectedPrimaryAction: (() -> Void)? { currentGrid?.selectedPrimaryAction }
    @discardableResult func inspectSelectedItem() -> Bool { currentGrid?.inspectSelectedItem() == true }
    var opensDetailsOnSingleClick: () -> Bool = { false } {
        didSet { currentGrid?.opensDetailsOnSingleClick = opensDetailsOnSingleClick }
    }
    func refreshOrganization() { currentGrid?.refreshOrganization() }
    private let service = PixabayService.shared
    private let selection: WallpaperLibrarySelectionBinding
    private let contentHost = NSView()
    private var currentState: PixabayBrowserContentState?
    private weak var currentGrid: AppKitPixabayBrowserContainerView?
    var onCardWillDisplay: ((NSCollectionViewItem, NSCollectionView) -> Void)?
    func scrollToTop() { currentGrid?.scrollToTop() }
    private let notice = WallpaperGridNoticeView()
    private var lastGridError: String?
    private var cancellables = Set<AnyCancellable>()
    private var keyPanel: WallpaperAPIKeyPanelController?

    init(selection: WallpaperLibrarySelectionBinding) {
        self.selection = selection
        super.init(frame: .zero)
        setup()
        observeService()
        triggerInitialSearchIfNeeded()
        syncContent(force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onClipWidthChange?(clipWidth)
        guard window != nil else { return }
        triggerInitialSearchIfNeeded()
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
        notice.attach(to: self)
    }

    private func observeService() {
        service.$currentParams.dropFirst()
            .sink { [weak self] _ in self?.clearSelection() }
            .store(in: &cancellables)
        service.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncContent() }
            .store(in: &cancellables)

        service.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncContent() }
            .store(in: &cancellables)

        service.$searchFailure
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncContent() }
            .store(in: &cancellables)

        service.$downloadError
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let message, !message.isEmpty else { return }
                self?.presentDownloadError(message)
            }
            .store(in: &cancellables)

        service.$downloadSuccessMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let self, let message, !message.isEmpty else { return }
                self.presentDownloadToast(message: message)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .pixabayShowAPIKeySettings)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.presentAPIKeyEdit() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .pixabayClearAPIKey)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.service.clearAPIKeyAndReset()
                self?.syncContent(force: true)
            }
            .store(in: &cancellables)
    }

    private func triggerInitialSearchIfNeeded() {
        guard service.hasValidAPIKey, !service.hasLoadedOnce, !service.isLoading else { return }
        service.searchWithCurrentContext(order: .popular)
    }

    private func clearSelection() {
        if let currentGrid { currentGrid.resetSelection() }
        else { _ = selection.commit(.init(sessionID: selection.current().sessionID)) }
    }

    private func contentState() -> PixabayBrowserContentState {
        if !service.hasValidAPIKey {
            return .apiKeyPrompt
        }
        if service.isLoading && service.items.isEmpty {
            return .loadingInitial
        }
        if let error = service.errorMessage, service.items.isEmpty {
            return .initialError(error)
        }
        if service.items.isEmpty {
            return service.hasLoadedOnce ? .emptyLoaded : .startPrompt
        }
        return .grid
    }

    private func syncContent(force: Bool = false) {
        let nextState = contentState()
        if !force, nextState == currentState {
            updateGridNoticeIfNeeded()
            return
        }

        listThumbnailTintSource.forward(from: nil)
        currentState = nextState
        if currentGrid != nil { clearSelection(); onSelectionChange?(nil) }
        currentGrid = nil
        onClipWidthChange?(0)
        contentHost.subviews.forEach { $0.removeFromSuperview() }

        let contentView: NSView
        let fillsHost: Bool
        switch nextState {
        case .apiKeyPrompt:
            contentView = makeAPIKeyPromptView()
            fillsHost = false
        case .loadingInitial:
            contentView = WallpaperLibraryControlStyle.gridState(label: NSTextField(labelWithString: String(localized: "Loading…")))
            fillsHost = false
        case .initialError(let message):
            contentView = makeErrorStateView(message: message)
            fillsHost = false
        case .emptyLoaded:
            contentView = WallpaperLibraryControlStyle.gridState(
                symbol: "video.slash",
                label: NSTextField(labelWithString: String(localized: "No related videos found")),
                message: String(localized: "Try different keywords or a category")
            )
            fillsHost = false
        case .startPrompt:
            contentView = makeStartPromptView()
            fillsHost = false
        case .grid:
            contentView = makeGridContentView()
            fillsHost = true
        }

        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(contentView)
        if fillsHost {
            NSLayoutConstraint.activate([
                contentView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
                contentView.topAnchor.constraint(equalTo: contentHost.topAnchor),
                contentView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                contentView.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
                contentView.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
                contentView.leadingAnchor.constraint(greaterThanOrEqualTo: contentHost.leadingAnchor, constant: 32),
                contentView.trailingAnchor.constraint(lessThanOrEqualTo: contentHost.trailingAnchor, constant: -32),
                contentView.topAnchor.constraint(greaterThanOrEqualTo: contentHost.topAnchor, constant: 32),
                contentView.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor, constant: -32)
            ])
        }
    }

    private func makeAPIKeyPromptView() -> NSView {
        let stack = PixabayBrowserViews.makeCenteredStack(spacing: 20)
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 40, bottom: 40, right: 40)

        stack.addArrangedSubview(PixabayBrowserViews.makeSymbol("key.fill", pointSize: 44, color: .controlAccentColor))
        stack.addArrangedSubview(InspectorViewFactory.makeLabel(String(localized: "API Key Required"), font: .systemFont(ofSize: 16, weight: .semibold), color: .labelColor))

        let message = InspectorViewFactory.makeLabel(
            String(localized: "Get a free API key from Pixabay to start browsing Pixabay videos."),
            font: .systemFont(ofSize: 13),
            color: .secondaryLabelColor
        )
        message.alignment = .center
        message.maximumNumberOfLines = 0
        stack.addArrangedSubview(message)
        message.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

        let button = PixabayBrowserViews.makeButton(title: String(localized: "Enter API Key"), target: self, action: #selector(presentAPIKeyEdit))
        WallpaperLibraryControlStyle.capsule(button, bezelStyle: .glass)
        button.keyEquivalent = "\r"
        stack.addArrangedSubview(button)
        return stack
    }

    private func makeErrorStateView(message: String) -> NSView {
        let stack = WallpaperLibraryControlStyle.gridState(
            symbol: "wifi.exclamationmark",
            label: NSTextField(wrappingLabelWithString: message),
            message: nil
        )

        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 12
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        if case .apiKey = service.searchFailure {
            buttonRow.addArrangedSubview(PixabayBrowserViews.makeButton(title: String(localized: "Change API Key"), target: self, action: #selector(presentAPIKeyEditFromAction)))
        } else {
            buttonRow.addArrangedSubview(PixabayBrowserViews.makeButton(title: String(localized: "Retry"), target: self, action: #selector(retrySearch)))
        }
        stack.addArrangedSubview(buttonRow)
        return stack
    }

    private func makeStartPromptView() -> NSView {
        let stack = WallpaperLibraryControlStyle.gridState(
            symbol: "play.rectangle.on.rectangle",
            label: NSTextField(wrappingLabelWithString: String(localized: "Explore a huge library of free Pixabay videos")),
            message: nil
        )
        stack.addArrangedSubview(
            PixabayBrowserViews.makeButton(title: String(localized: "Start Browsing"), target: self, action: #selector(startBrowsing))
        )
        return stack
    }

    private func makeGridContentView() -> NSView {
        updateGridNoticeIfNeeded()

        let grid = AppKitPixabayBrowserContainerView(
            service: service, selection: selection,
            onDownload: { [weak self] item in
                guard let self else { return }
                presentPixabayDownload(item, service: self.service, in: self.window)
            },
            onSetAsWallpaper: { [weak self] item in
                guard let self else { return }
                self.service.downloadAndSet(item: item) {
                    presentPixabayDownload(item, service: self.service, in: self.window)
                }
            }
        )
        grid.onCardWillDisplay = { [weak self, weak grid] item, collection in
            guard let self, let grid, self.currentGrid === grid else { return }
            self.onCardWillDisplay?(item, collection)
        }
        grid.makeOrganization = makeOrganization
        grid.onInspect = onInspect
        grid.onSelectionChange = onSelectionChange
        grid.makeSelectionMenu = makeSelectionMenu
        grid.opensDetailsOnSingleClick = opensDetailsOnSingleClick
        grid.preferredColumns = preferredColumns
        grid.onClipWidthChange = { [weak self, weak grid] width in
            guard let self, self.currentGrid === grid else { return }
            self.onClipWidthChange?(width)
        }
        currentGrid = grid
        listThumbnailTintSource.forward(from: grid.listThumbnailTintSource)
        grid.translatesAutoresizingMaskIntoConstraints = false
        return grid
    }

    private func updateGridNoticeIfNeeded() {
        let message = service.items.isEmpty ? nil : service.errorMessage
        guard message != lastGridError else { return }
        let previous = lastGridError
        lastGridError = message
        if let message {
            let action: (String, () -> Void)
            if case .apiKey = service.searchFailure {
                action = (String(localized: "Change API Key"), { [weak self] in self?.presentAPIKeyEditFromAction() })
            } else {
                action = (String(localized: "Retry"), { [weak self] in self?.retrySearch() })
            }
            notice.update(messages: [message], actions: [action])
        } else if let previous { notice.clear(message: previous) }
    }

    @objc private func retrySearch() {
        service.searchWithCurrentContext()
    }

    @objc private func startBrowsing() {
        service.searchWithCurrentContext(order: .popular)
    }

    @objc private func presentAPIKeyEditFromAction() {
        presentAPIKeyEdit()
    }

    @objc private func presentAPIKeyEdit() {
        guard let host = window ?? appModalHostWindow() else { return }
        if keyPanel == nil {
            keyPanel = WallpaperAPIKeyPanelController(title: "Pixabay API Key",
                message: String(localized: "Enter the API key for your Pixabay account to browse and download videos. The current list refreshes after saving."),
                helpURL: URL(string: "https://pixabay.com/api/docs/")!, hasStoredKey: service.hasValidAPIKey) { [weak self] key in
                    guard let self else { return }
                    if let key {
                        service.setAPIKeyAndSearch(key)
                    } else { service.clearAPIKeyAndReset() }
                    syncContent(force: true)
                }
        }
        guard let controller = keyPanel else { return }
        controller.present(in: host) { [weak self, weak controller] in
            guard let self, let controller, keyPanel === controller else { return }
            keyPanel = nil
        }
    }

    private func presentDownloadError(_ message: String) {
        notice.update(messages: [])
        notice.update(messages: [message]) { [weak self] in self?.service.downloadError = nil }
    }

    private func presentDownloadToast(message: String) {
        notice.update(messages: [])
        notice.update(messages: [message], actions: [(String(localized: "Set as Wallpaper"), { [weak self] in
            guard let self else { return }
            if let id = service.lastDownloadedItemID { service.setLocalFileAsWallpaper(id: id) }
            notice.clear(message: message)
            service.downloadSuccessMessage = nil
            service.lastDownloadedItemID = nil
        })]) { [weak self] in
            self?.service.downloadSuccessMessage = nil
            self?.service.lastDownloadedItemID = nil
        }
    }
}
