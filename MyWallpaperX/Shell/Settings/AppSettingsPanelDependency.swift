import Combine
import Foundation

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
