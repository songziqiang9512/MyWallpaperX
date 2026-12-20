//
//  SettingsWindowController.swift
//  MyWallpaperX
//

import AppKit
import Combine

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    static let shared = SettingsWindowController()
    private static let titleItemIdentifier = NSToolbarItem.Identifier("SettingsWindowTitle")

    private let contentController = SettingsContentViewController()
    private let titleLabel = NSTextField(labelWithString: "")
    private var titleItem: NSToolbarItem?
    private var hasShownWindow = false
    /// Startup must not build the settings scene. The application hands the
    /// coordinator over here and it lands on the content controller at the
    /// first real presentation.
    private static var pendingPersonalSettings: (
        coordinator: PersonalSettingsImportCoordinator,
        reset: @MainActor () -> Void
    )?

    private init() {
        let window = NSWindow(contentViewController: contentController)
        window.identifier = NSUserInterfaceItemIdentifier("SettingsWindow")
        window.title = AppSettingsSection.system.title
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.contentMinSize = SettingsPanelLayout.minimumSize
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior.remove(.fullScreenAuxiliary)
        window.collectionBehavior.remove(.moveToActiveSpace)
        window.level = .normal

        super.init(window: window)
        contentController.onTitleChange = { [weak self] title in self?.updateTitle(title) }
        window.delegate = self
        shouldCascadeWindows = false
        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = NSToolbar(identifier: "SettingsWindowChrome")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.sizeMode = .regular
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        updateTitle(AppSettingsSection.system.title)
    }

    private func updateTitle(_ title: String) {
        titleLabel.stringValue = title
        titleLabel.setAccessibilityLabel(title)
        titleItem?.label = title
        titleItem?.paletteLabel = title
        titleItem?.toolTip = title
        window?.title = title
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, Self.titleItemIdentifier, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.titleItemIdentifier else { return nil }
        if let titleItem { return titleItem }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        let container = NSStackView(views: [titleLabel])
        container.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        item.view = container
        item.isBordered = false
        item.autovalidates = false
        item.visibilityPriority = .high
        titleItem = item
        return item
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func showWindow() {
        if let pending = Self.pendingPersonalSettings {
            contentController.personalSettings = pending.coordinator
            contentController.resetAction = pending.reset
            Self.pendingPersonalSettings = nil
        }
        contentController.loadViewIfNeeded()
        contentController.refresh()
        NSApp.activate(ignoringOtherApps: true)
        guard let window else { return }
        if !hasShownWindow {
            let size = SettingsPanelLayout.windowSize
            let screen = MainWindowCoordinator.mainWindow()?.screen ?? window.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let width = min(size.width, visible.width - 24)
                let height = min(size.height, visible.height - 24)
                window.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                                       width: width, height: height), display: false)
            } else {
                window.setContentSize(size)
            }
            hasShownWindow = true
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
        guard sheet.identifier == ScreenSaverWindowController.windowIdentifier else { return rect }
        var anchor = rect
        anchor.origin.y = (window.frame.height + sheet.frame.height) / 2
        return anchor
    }

    func windowWillClose(_ notification: Notification) {
        guard let window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
        window.makeFirstResponder(nil)
    }

    /// The App supplies the same recovery owner used during startup/reset.
    /// Deferring the handoff keeps the whole settings scene out of launch.
    static func configurePersonalSettings(_ coordinator: PersonalSettingsImportCoordinator,
                                          reset: @escaping @MainActor () -> Void) {
        pendingPersonalSettings = (coordinator, reset)
    }

}

extension AppSettingsSection {
    var title: String {
        switch self {
        case .playback: String(localized: "Playback")
        case .quality: String(localized: "Quality")
        case .interface: String(localized: "Interface")
        case .system: String(localized: "General Settings")
        case .hotkeys: String(localized: "Shortcuts")
        case .efficiency: String(localized: "Energy Saving")
        case .maintenance: String(localized: "Maintenance")
        case .about: String(localized: "About")
        }
    }

    var sidebarTitle: String {
        switch self {
        case .playback: String(localized: "settings.sidebar.playback", defaultValue: "Playback")
        case .efficiency: String(localized: "Energy")
        case .maintenance: String(localized: "settings.sidebar.maintenance", defaultValue: "Maintenance")
        default: title
        }
    }

    var symbolName: String {
        switch self {
        case .playback: "play.circle"
        case .quality: "slider.horizontal.3"
        case .interface: "macwindow"
        case .system: "gear"
        case .hotkeys: "keyboard"
        case .efficiency: "leaf"
        case .maintenance: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

}

private final class SettingsContentViewController: NSSplitViewController {
    private let navigation = SettingsNavigationSidebar()

    private var cancellables = Set<AnyCancellable>()
    private var isSyncingSettings = false
    var onTitleChange: ((String) -> Void)?
    weak var personalSettings: PersonalSettingsImportCoordinator?
    var resetAction: (@MainActor () -> Void)?

    private lazy var settingsActions: AppSettingsActions = {
        let manager = WallpaperManager.shared
        return AppSettingsActions(
            applyEngineSettings: { manager.applyEngineSettings(reloadWallpaper: $0) },
            reapplySceneQuality: { manager.reapplySceneQuality() },
            reapplyEditedSceneQuality: { manager.reapplyEditedSceneQuality() },
            clearAllCaches: {
                await withCheckedContinuation { continuation in
                    manager.clearAllCaches { continuation.resume() }
                }
                // 清除缓存显式清单：逐 namespace 实例级清空（内存 + 磁盘），
                // 不再依赖共享目录整根互殃；Pixabay两份缩略图缓存一并纳入。
                for cache in [VideoLibraryThumbnailStore.sharedCache, SILThumbnailStore.sharedCache,
                              PixabayDownloadedThumbnailStore.sharedCache] {
                    await withCheckedContinuation { continuation in
                        cache.clearAll { continuation.resume() }
                    }
                }
                await withCheckedContinuation { continuation in
                    SteamWorkshopService.shared.clearAllCachedState { continuation.resume() }
                }
                await OnlineImageThumbnailCache.shared.clearAll()
                let preview = MainWindowCoordinator.mainWindowController?.closePreviewForCacheClear()
                await OnlineImageLibrary.shared.clearOriginalPreviewCache(after: preview).value
            },
            exportPersonalSettings: { [weak self] url in
                guard let coordinator = self?.personalSettings else { throw PersonalSettingsError.recoveryRequired(String(localized: "Settings export isn’t ready yet")) }
                return try await coordinator.exportPersonalSettings(to: url)
            },
            importPersonalSettings: { [weak self] url in
                guard let coordinator = self?.personalSettings else { throw PersonalSettingsError.recoveryRequired(String(localized: "Settings import isn’t ready yet")) }
                return try await coordinator.importPersonalSettings(from: url)
            },
            refreshAutoSwitchTimerIfNeeded: { manager.refreshAutoSwitchTimerIfNeeded() },
            resetToFreshInstallState: { [weak self] in
                ScreenSaverCoordinator.shared.cancel()
                self?.resetAction?()
            },
            setLoopPlaybackEnabled: { manager.setLoopPlaybackEnabled($0) },
            setRandomPlaybackEnabled: { manager.setRandomPlaybackEnabled($0) },
            setSequentialPlaybackEnabled: { manager.setSequentialPlaybackEnabled($0) },
            setSyncSystemWallpaperEnabled: { manager.setSyncSystemWallpaperEnabled($0) },
            stopAutoSwitchTimer: { manager.stopAutoSwitchTimer() },
            updateLoginItemStatus: { manager.updateLoginItemStatus() },
            openScreenSaverSettings: { [weak self] in
                ScreenSaverWindowController.shared.show(relativeTo: self?.view.window)
            },
            updateVolume: { manager.updateVolume($0) },
            checkForUpdates: { AppUpdateController.shared.checkForUpdates($0) },
            automaticUpdateChecksEnabled: { AppUpdateController.shared.automaticUpdateChecksEnabled },
            automaticUpdateDownloadsEnabled: { AppUpdateController.shared.automaticUpdateDownloadsEnabled },
            setAutomaticUpdateDownloadsEnabled: { AppUpdateController.shared.setAutomaticUpdateDownloadsEnabled($0) },
            setAutomaticUpdateChecksEnabled: { AppUpdateController.shared.setAutomaticUpdateChecksEnabled($0) }
        )
    }()

    // E2d: 单一装配（lazy settingsView 复用同一 actions），Steam 缓存
    // 清理由 App 动作层执行——Shared 视图不再直呼 Modules 单例。
    private lazy var settingsView = AppKitSettingsContainerView(
        dependency: AppSettingsPanelDependency(
            settings: WallpaperManager.shared.settings,
            actions: settingsActions,
            menuShortcuts: { MainMenuBuilder.shortcutDefinitions }
        ),
        qualityControls: .live,
        visibleSection: .system
    )

    override func viewDidLoad() {
        super.viewDidLoad()
        let sidebar = NSSplitViewItem(sidebarWithViewController: navigation)
        sidebar.minimumThickness = SettingsPanelLayout.sidebarWidth
        sidebar.maximumThickness = SettingsPanelLayout.sidebarWidth
        sidebar.canCollapse = false
        sidebar.allowsFullHeightLayout = true
        addSplitViewItem(sidebar)

        let body = NSViewController()
        body.view = settingsView
        let detail = NSSplitViewItem(viewController: body)
        detail.minimumThickness = 400
        addSplitViewItem(detail)
        AppKitListBackgroundTint.shared.installSettings(sidebar: navigation.view, main: settingsView)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        navigation.onCategory = { [weak self] in self?.selectCategory($0) }
        navigation.select(settingsView.visibleSection)

        settingsView.interfaceForm.playlists = {
            MyWallpaperXApplication.libraryWorkspace?.relationships.playlists.map { ($0.id, $0.name) } ?? []
        }
        bindSettingsAuthority()
        let manager = WallpaperManager.shared
        settingsView.reapplySceneQualityButton.isEnabled = manager.canReapplySceneQuality
        MyWallpaperXApplication.libraryWorkspace?.playbackChanges
            .sink { [weak self] in self?.settingsView.reapplySceneQualityButton.isEnabled = manager.canReapplySceneQuality }
            .store(in: &cancellables)
    }

    private func selectCategory(_ category: AppSettingsSection) {
        guard settingsView.visibleSection != category else { return }
        if let window = view.window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            window.makeFirstResponder(nil)
        }
        if category == .system { settingsView.interfaceForm.refreshStartupPages() }
        settingsView.showSection(category)
        onTitleChange?(category.title)
    }

    /// M0.3 回归修复：`WallpaperSettings` 是值类型，面板写 dependency 快照
    /// 必须回到 `WallpaperManager.settings` 单点权威（引擎/策略控制器/持久化
    /// 读它）；manager 侧变更（播放模式互斥、音量、导入、重置）必须同步回填
    /// dependency，否则下一次面板写会把整快照旧值推回 manager。两个方向都
    /// 同步投递（不经调度器），handler 随后调用的 actions 才能读到新值；
    /// `@Published` 在 willSet 期属性尚未落盘，朴素的双向相等守卫会读到
    /// 滞后值互相触发，所以用 `isSyncingSettings` 挡住镜像回声。
    private func bindSettingsAuthority() {
        let manager = WallpaperManager.shared
        settingsView.dependency.$settings
            .dropFirst()
            .sink { [weak self] settings in
                dispatchPrecondition(condition: .onQueue(.main))
                guard let self, !self.isSyncingSettings,
                      manager.settings != settings else { return }
                self.isSyncingSettings = true
                manager.settings = settings
                self.isSyncingSettings = false
            }
            .store(in: &cancellables)
        manager.$settings
            .sink { [weak self] settings in
                dispatchPrecondition(condition: .onQueue(.main))
                guard let self, !self.isSyncingSettings else { return }
                let dependency = self.settingsView.dependency
                guard dependency.settings != settings else { return }
                self.isSyncingSettings = true
                dependency.settings = settings
                self.isSyncingSettings = false
            }
            .store(in: &cancellables)
    }

    func refresh() {
        if settingsView.visibleSection == .system { settingsView.interfaceForm.refreshStartupPages() }
        settingsView.refreshFromState()
        settingsView.reapplySceneQualityButton.isEnabled = WallpaperManager.shared.canReapplySceneQuality
        settingsView.refreshUpdaterControls()
    }
}

extension SettingsQualityControls {
    static var live: Self {
        Self(
            apply: { PlaybackCommandMultiplexer.shared.applyQualityPreference($0) },
            preparation: { SceneDaemonClient.shared.activeRenderPreparation },
            displays: { SceneDaemonClient.shared.activeRasterDisplayStatuses },
            supportsDisplayHDR: {
                SceneDaemonClient.shared.configuredWallpaperScreens.contains {
                    $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
                }
            },
            frameRate: { requested in
                let daemon = SceneDaemonClient.shared
                if let active = daemon.activeAnimationCadence, active.requestedFPS.rawValue == requested {
                    return (active.effectiveFPS, true)
                }
                return (min(Double(requested), daemon.configuredAnimationCadenceLimit), false)
            }
        )
    }
}
