import Combine
import Foundation

/// M0.3：设置面板动作集（闭包注入——Shared 层不感知具体模块类型）。
/// SettingsWindowController 构造时从 WallpaperManager 捕获实现。
struct AppSettingsActions {
    var applyEngineSettings: (_ reloadWallpaper: Bool) -> Void = { _ in }
    var reapplySceneQuality: () -> Void = {}
    var reapplyEditedSceneQuality: () -> Void = {}
    var clearAllCaches: () async -> Void = {}
    var exportPersonalSettings: (_ url: URL) async throws -> PersonalSettingsExportSummary = { _ in
        throw PersonalSettingsError.recoveryRequired(String(localized: "Settings export isn’t ready yet"))
    }
    var importPersonalSettings: (_ url: URL) async throws -> PersonalSettingsImportSummary = { _ in
        throw PersonalSettingsError.recoveryRequired(String(localized: "Settings import isn’t ready yet"))
    }
    var refreshAutoSwitchTimerIfNeeded: () -> Void = {}
    var resetToFreshInstallState: () -> Void = {}
    var setLoopPlaybackEnabled: (_ enabled: Bool) -> Void = { _ in }
    var setRandomPlaybackEnabled: (_ enabled: Bool) -> Void = { _ in }
    var setSequentialPlaybackEnabled: (_ enabled: Bool) -> Void = { _ in }
    var setSyncSystemWallpaperEnabled: (_ enabled: Bool) -> Void = { _ in }
    var startAutoSwitchTimer: () -> Void = {}
    var stopAutoSwitchTimer: () -> Void = {}
    var updateLoginItemStatus: () -> Void = {}
    var openScreenSaverSettings: () -> Void = {}
    var updateVolume: (_ volume: Double) -> Void = { _ in }
    var checkForUpdates: (_ sender: Any?) -> Void = { _ in }
    var automaticUpdateChecksEnabled: () -> Bool? = { nil }
    var automaticUpdateDownloadsEnabled: () -> Bool = { false }
    var setAutomaticUpdateDownloadsEnabled: (Bool) -> Void = { _ in }
    var setAutomaticUpdateChecksEnabled: (_ enabled: Bool) -> Void = { _ in }
}

/// M0.3：设置面板可绑定依赖——settings 值 + 动作闭包集。
/// ObservableObject 让视图订阅 objectWillChange 刷新 UI。
final class AppSettingsPanelDependency: ObservableObject {
    @Published var settings: WallpaperSettings
    let actions: AppSettingsActions
    let menuShortcuts: () -> [WallpaperMenuShortcut]

    init(settings: WallpaperSettings, actions: AppSettingsActions, menuShortcuts: @escaping () -> [WallpaperMenuShortcut] = { [] }) {
        self.settings = settings
        self.actions = actions
        self.menuShortcuts = menuShortcuts
    }
}
