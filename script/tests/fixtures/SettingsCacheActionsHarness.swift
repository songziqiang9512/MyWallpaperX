import AppKit
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

struct WallpaperSettings { var startOnBoot = true }
extension Notification.Name {
    static let wallpaperManagerDidResetToFreshInstallState = Self("fixture.reset.finished")
    static let wallpaperManagerLoginItemSyncFailed = Self("fixture.login.failed")
}
struct PersonalSettingsExportSummary { var wallpaperCount = 3, tagCount = 2 }
struct PersonalSettingsImportSummary { var mergedWallpaperCount = 1, createdWallpaperCount = 2, tagCount = 3, missingPathCount = 4 }
enum PersonalSettingsError: Error { case recoveryRequired(String) }
@MainActor final class PersonalSettingsImportCoordinator {
    func exportPersonalSettings(to: URL) async throws -> PersonalSettingsExportSummary { .init() }
    func importPersonalSettings(from: URL) async throws -> PersonalSettingsImportSummary { .init() }
}

@MainActor enum Trace {
    static var events: [String] = []
    static var alerts: [String] = []
    static var alertMessages: [String] = []
    static var alertButtons: [[String]] = []
    static var alertHosts: [ObjectIdentifier?] = []
    static var response = NSApplication.ModalResponse.alertFirstButtonReturn
    static func reset() { events = []; alerts = []; alertHosts = []; alertMessages = []; alertButtons = [] }
}
@MainActor final class CacheLeaf {
    let name: String
    var holdsCompletion = false
    var pendingCompletion: (@Sendable () -> Void)?
    init(_ name: String) { self.name = name }
    func clearAll(completion: (@Sendable () -> Void)? = nil) {
        Trace.events.append(name + ".clear")
        if holdsCompletion { pendingCompletion = completion } else { completion?() }
    }
    func finish() { let pending = pendingCompletion; pendingCompletion = nil; holdsCompletion = false; pending?() }
}
@MainActor enum VideoLibraryThumbnailStore { static let sharedCache = CacheLeaf("video") }
@MainActor enum SILThumbnailStore { static let sharedCache = CacheLeaf("image") }
@MainActor enum PixabayDownloadedThumbnailStore { static let sharedCache = CacheLeaf("downloaded") }
@MainActor enum SteamWorkshopPreviewImageCache { static let shared = CacheLeaf("steam") }
@MainActor final class SteamWorkshopService {
    static let shared = SteamWorkshopService()
    func clearAllCachedState(completion: (@Sendable () -> Void)? = nil) {
        Trace.events.append("steam.state")
        SteamWorkshopPreviewImageCache.shared.clearAll(completion: completion)
    }
}
@MainActor final class OnlineImageThumbnailCache {
    static let shared = OnlineImageThumbnailCache()
    var continuation: CheckedContinuation<Void, Never>?
    func clearAll() async {
        Trace.events.append("online.begin")
        await withCheckedContinuation { continuation = $0 }
        Trace.events.append("online.end")
    }
    func finish() { let pending = continuation; continuation = nil; pending?.resume() }
}
@MainActor final class MainWindowController {
    func closePreviewForCacheClear() -> Task<Void, Never>? {
        Trace.events.append("preview.close")
        return Task {}
    }
}
@MainActor enum MainWindowCoordinator { static let mainWindowController: MainWindowController? = .init() }
@MainActor final class OnlineImageLibrary {
    static let shared = OnlineImageLibrary()
    var continuation: CheckedContinuation<Void, Never>?
    func clearOriginalPreviewCache(after preview: Task<Void, Never>?) -> Task<Void, Never> {
        Trace.events.append(preview == nil ? "originals.missing-preview" : "originals.begin")
        return Task {
            await preview?.value
            await withCheckedContinuation { continuation = $0 }
            Trace.events.append("originals.end")
        }
    }
    func finish() { let pending = continuation; continuation = nil; pending?.resume() }
}
@MainActor final class WallpaperManager {
    static let shared = WallpaperManager()
    let defaultSettings = WallpaperSettings()
    var settings = WallpaperSettings()
    func clearAllCaches(completion: (@Sendable () -> Void)? = nil) { Trace.events.append("manager"); completion?() }
    func applyEngineSettings(reloadWallpaper: Bool) {}
    func reapplySceneQuality() { preconditionFailure("Cache and profile actions do not reapply a Scene") }
    func reapplyEditedSceneQuality() { preconditionFailure("Cache and profile actions do not submit a direct edit") }
    func refreshAutoSwitchTimerIfNeeded() {}
    func setLoopPlaybackEnabled(_: Bool) {}
    func setRandomPlaybackEnabled(_: Bool) {}
    func setSequentialPlaybackEnabled(_: Bool) {}
    func setSyncSystemWallpaperEnabled(_: Bool) {}
    func startAutoSwitchTimer() {}
    func stopAutoSwitchTimer() {}
    // ACTUAL_LOGIN_ITEM_SYNC
    // ACTUAL_RESET_LOGIN_SETTLEMENT
    func flushPersistentState() { Trace.events.append("fresh-install.flush") }
    func updateVolume(_: Double) {}
}

@MainActor final class SMAppService {
    typealias Status = ServiceManagement.SMAppService.Status
    static let mainApp = SMAppService()
    var observed: Status = .notRegistered
    var failure: NSError?
    var status: Status {
        Trace.events.append("login.status")
        return observed
    }
    func register() throws {
        Trace.events.append("login.register")
        if let failure { throw failure }
        observed = .enabled
    }
    func unregister() throws {
        Trace.events.append("login.unregister")
        if observed == .notRegistered {
            throw NSError(domain: SMAppServiceErrorDomain, code: kSMErrorJobNotFound)
        }
        if let failure { throw failure }
        observed = .notRegistered
    }
}

@MainActor final class ScreenSaverCoordinator {
    static let shared = ScreenSaverCoordinator()
    func cancel() {}
}
@MainActor final class ScreenSaverWindowController {
    static let shared = ScreenSaverWindowController()
    func show(relativeTo window: NSWindow?) {}
}

@MainActor final class AppUpdateController {
    static let shared = AppUpdateController()
    var automaticUpdateChecksEnabled: Bool? { nil }
    var automaticUpdateDownloadsEnabled: Bool { false }
    func setAutomaticUpdateDownloadsEnabled(_ enabled: Bool) {}
    func checkForUpdates(_ sender: Any?) {}
    func setAutomaticUpdateChecksEnabled(_ enabled: Bool) {}
}

@MainActor final class SettingsContentViewController {
    let view = NSView()
    var personalSettings: PersonalSettingsImportCoordinator?
    var resetAction: (() -> Void)?
    // ACTUAL_ACTION_FACTORY
    var actions: AppSettingsActions { settingsActions }
}

@MainActor final class HostWindow: NSWindow {
    var shown = true
    override var isVisible: Bool { shown }
}
@MainActor func makeAppAlert(title: String, message: String = "", buttons: [String] = ["确定"]) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    buttons.forEach { alert.addButton(withTitle: $0) }
    return alert
}
@MainActor func presentAppAlert(_ alert: NSAlert, in window: NSWindow?,
                               completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
    Trace.alerts.append(alert.messageText)
    Trace.alertMessages.append(alert.informativeText)
    Trace.alertButtons.append(alert.buttons.map(\.title))
    Trace.alertHosts.append(window.map(ObjectIdentifier.init))
    completion?(Trace.response)
}
@MainActor final class AppKitSettingsContainerView: NSObject {
    let dependency: AppSettingsPanelDependency
    let clearCacheButton = NSButton(title: String(localized: "Clear Cache"), target: nil, action: nil)
    let exportProfileButton = NSButton(title: "导出", target: nil, action: nil)
    let importProfileButton = NSButton(title: "导入", target: nil, action: nil)
    private(set) var stateRefreshes = 0
    func refreshFromState() { stateRefreshes += 1 }
    // ACTUAL_RESET_BUTTON
    let host = HostWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    var fallbackHost: HostWindow?
    var selectedSaveURL: URL? = URL(fileURLWithPath: "/unused/export.json")
    var selectedOpenURL: URL? = URL(fileURLWithPath: "/unused/import.json")
    init(actions: AppSettingsActions) {
        dependency = .init(settings: .init(), actions: actions)
        super.init()
        clearCacheButton.target = self
        clearCacheButton.action = #selector(handleClearCache)
        exportProfileButton.target = self; exportProfileButton.action = #selector(handleExportProfile)
        importProfileButton.target = self; importProfileButton.action = #selector(handleImportProfile)
        resetSettingsButton.target = self; resetSettingsButton.action = #selector(handleResetSettings)
    }
    func preferredHostWindow() -> NSWindow? {
        return host.isVisible ? host : fallbackHost
    }
    func presentSavePanel(_ panel: NSSavePanel, completion: @escaping (URL?) -> Void) { completion(selectedSaveURL) }
    func presentOpenPanel(_ panel: NSOpenPanel, completion: @escaping (URL?) -> Void) { completion(selectedOpenURL) }
    // ACTUAL_CLEAR_HANDLER
    // ACTUAL_EXPORT_HANDLER
    // ACTUAL_IMPORT_HANDLER
    // ACTUAL_RESET_HANDLER
}

@MainActor final class ProfileGate {
    enum Failure: Error { case fixture }
    var exportURLs: [URL] = [], importURLs: [URL] = []
    var completedExports = 0, completedImports = 0
    var exportContinuation: CheckedContinuation<PersonalSettingsExportSummary, Error>?
    var importContinuation: CheckedContinuation<PersonalSettingsImportSummary, Error>?
    func export(_ url: URL) async throws -> PersonalSettingsExportSummary {
        exportURLs.append(url)
        return try await withCheckedThrowingContinuation { exportContinuation = $0 }
    }
    func importProfile(_ url: URL) async throws -> PersonalSettingsImportSummary {
        importURLs.append(url)
        return try await withCheckedThrowingContinuation { importContinuation = $0 }
    }
    func finish(export: Bool, failing: Bool) {
        if export {
            let pending = exportContinuation; exportContinuation = nil; completedExports += 1
            if failing { pending?.resume(throwing: Failure.fixture) } else { pending?.resume(returning: .init()) }
        } else {
            let pending = importContinuation; importContinuation = nil; completedImports += 1
            if failing { pending?.resume(throwing: Failure.fixture) } else { pending?.resume(returning: .init()) }
        }
    }
    var actions: AppSettingsActions {
        .init(exportPersonalSettings: { try await self.export($0) },
              importPersonalSettings: { try await self.importProfile($0) })
    }
}

@MainActor struct StartupDefaultsProbe {
    static let domain = "MyWallpaperX.tests.startup-defaults.\(UUID())"
    private enum UserDefaults {
        static let standard = Foundation.UserDefaults(suiteName: domain)!
    }
    static func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }
    // ACTUAL_STARTUP_DEFAULTS
}

@main enum Checks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let controller = SettingsContentViewController()
        let view = AppKitSettingsContainerView(actions: controller.actions)
        var checks: [String: Bool] = [:]
        func check(_ name: String, _ condition: @autoclosure () -> Bool) {
            precondition(condition(), name); checks[name] = true
        }
        func settle(_ predicate: () -> Bool) async {
            for _ in 0..<200 where !predicate() { await Task.yield() }
            precondition(predicate(), "settings async action did not settle")
        }
        controller.resetAction = { Trace.events.append("fresh-install.reset") }
        Trace.response = .alertFirstButtonReturn
        view.resetSettingsButton.performClick(nil)
        check("reset-app-names-the-destructive-scope-and-defaults-to-cancel", view.resetSettingsButton.title == String(localized: "Reset App")
              && Trace.alerts == [String(localized: "Reset App")] && Trace.alertButtons == [[String(localized: "Cancel"), String(localized: "Reset")]] && Trace.events.isEmpty
              && Trace.alertMessages == [String(localized: "This clears the app’s library records, favorites, playlists, recents, and saved screen saver content, and restores default settings. Original media and downloaded files on disk are kept. This can’t be undone.")])
        Trace.reset(); Trace.response = .alertSecondButtonReturn
        view.resetSettingsButton.performClick(nil)
        check("only-explicit-reset-runs-the-existing-fresh-install-owner-once", Trace.events == ["fresh-install.reset"])

        let manager = WallpaperManager.shared
        let service = SMAppService.mainApp
        let loginFailure = NotificationCenter.default.addObserver(
            forName: .wallpaperManagerLoginItemSyncFailed, object: nil, queue: nil
        ) { note in
            MainActor.assumeIsolated {
                guard note.object as? WallpaperManager === manager,
                      let operation = note.userInfo?["operation"] as? String,
                      let error = note.userInfo?["error"] as? NSError else { return }
                Trace.events.append("login.failure.\(operation).\(error.code)")
            }
        }
        let resetFinished = NotificationCenter.default.addObserver(
            forName: .wallpaperManagerDidResetToFreshInstallState, object: nil, queue: nil
        ) { note in
            MainActor.assumeIsolated {
                if note.object as? WallpaperManager === manager { Trace.events.append("fresh-install.finished") }
            }
        }
        controller.resetAction = { manager.finishFreshInstallReset() }
        let finished = ["fresh-install.flush", "fresh-install.finished"]
        manager.settings.startOnBoot = false
        Trace.reset()
        view.resetSettingsButton.performClick(nil)
        check("fresh-reset-registers-a-previously-unregistered-login-item",
              Trace.events == ["login.status", "login.register"] + finished
              && service.observed == .enabled && manager.settings.startOnBoot)

        for status in [SMAppService.Status.enabled, .requiresApproval] {
            service.observed = status
            Trace.reset()
            view.resetSettingsButton.performClick(nil)
            check("fresh-reset-keeps-existing-registration-\(status)",
                  Trace.events == ["login.status"] + finished && service.observed == status
                  && manager.settings.startOnBoot)
        }
        service.failure = NSError(domain: SMAppServiceErrorDomain, code: 1)
        service.observed = .notRegistered
        Trace.reset()
        view.resetSettingsButton.performClick(nil)
        check("register-failure-reconciles-preference-and-is-reported-before-flush",
              Trace.events == ["login.status", "login.register", "login.status", "login.failure.register.1"] + finished
              && !manager.settings.startOnBoot)
        service.failure = nil
        service.observed = .requiresApproval
        Trace.reset()
        manager.updateLoginItemStatus()
        check("explicit-opt-out-still-unregisters-a-pending-login-item",
              Trace.events == ["login.status", "login.unregister"] && service.observed == .notRegistered
              && !manager.settings.startOnBoot)
        Trace.reset()
        manager.updateLoginItemStatus()
        check("explicit-opt-out-of-unregistered-item-is-idempotent", Trace.events == ["login.status"])
        let startup = StartupDefaultsProbe()
        defer { StartupDefaultsProbe.clear() }
        manager.settings.startOnBoot = true
        Trace.reset()
        startup.applyStartupDefaultsIfNeeded()
        check("first-launch-seeds-system-registration",
              Trace.events == ["login.status", "login.register"] && service.observed == .enabled)
        service.observed = .notRegistered
        Trace.reset()
        startup.applyStartupDefaultsIfNeeded()
        check("next-launch-preserves-a-system-opt-out", Trace.events.isEmpty && service.observed == .notRegistered)
        StartupDefaultsProbe.clear()
        service.failure = NSError(domain: SMAppServiceErrorDomain, code: 1)
        Trace.reset()
        startup.applyStartupDefaultsIfNeeded()
        check("first-launch-failure-runs-the-same-reconciliation-as-settings",
              Trace.events == ["login.status", "login.register", "login.status", "login.failure.register.1"]
              && !manager.settings.startOnBoot)
        service.failure = nil
        NotificationCenter.default.removeObserver(loginFailure)
        NotificationCenter.default.removeObserver(resetFinished)
        Trace.reset()
        Trace.response = .alertSecondButtonReturn
        view.clearCacheButton.performClick(nil)
        check("cancel-has-zero-provider-effects", Trace.events.isEmpty)
        check("cancel-keeps-button-and-has-no-success", view.clearCacheButton.isEnabled
              && view.clearCacheButton.title == String(localized: "Clear Cache") && Trace.alerts == [String(localized: "Clear Cache")])

        Trace.reset(); Trace.response = .alertFirstButtonReturn
        VideoLibraryThumbnailStore.sharedCache.holdsCompletion = true
        view.clearCacheButton.performClick(nil)
        await settle { VideoLibraryThumbnailStore.sharedCache.pendingCompletion != nil }
        check("namespace-disk-completion-keeps-the-original-clear-action-pending", Trace.events == ["manager", "video.clear"]
              && Trace.alerts == [String(localized: "Clear Cache")] && !view.clearCacheButton.isEnabled)
        VideoLibraryThumbnailStore.sharedCache.finish()
        await settle { OnlineImageThumbnailCache.shared.continuation != nil }
        check("pending-has-no-success-feedback", Trace.alerts == [String(localized: "Clear Cache")])
        check("pending-button-disabled-with-progress-label", !view.clearCacheButton.isEnabled
              && view.clearCacheButton.title == String(localized: "Cleaning Up…"))
        let expected = ["manager", "video.clear", "image.clear", "downloaded.clear", "steam.state", "steam.clear", "online.begin"]
        check("every-provider-and-steam-namespace-clears-once", Trace.events == expected)
        OnlineImageThumbnailCache.shared.finish()
        await settle { OnlineImageLibrary.shared.continuation != nil }
        check("original-preview-clear-keeps-success-pending-after-thumbnail-clear", !view.clearCacheButton.isEnabled
              && Trace.alerts == [String(localized: "Clear Cache")] && Trace.events == expected + ["online.end", "preview.close", "originals.begin"])
        OnlineImageLibrary.shared.finish()
        await settle { view.clearCacheButton.isEnabled }
        let completed = expected + ["online.end", "preview.close", "originals.begin", "originals.end"]
        check("success-follows-online-completion", Trace.events == completed
              && Trace.alerts == [String(localized: "Clear Cache"), String(localized: "Cache cleared")])
        check("completed-button-restores-original-label", view.clearCacheButton.title == String(localized: "Clear Cache"))

        Trace.reset(); view.clearCacheButton.performClick(nil)
        await settle { OnlineImageThumbnailCache.shared.continuation != nil }
        view.host.shown = false
        OnlineImageThumbnailCache.shared.finish()
        await settle { OnlineImageLibrary.shared.continuation != nil }
        OnlineImageLibrary.shared.finish()
        await settle { view.clearCacheButton.isEnabled }
        check("closed-host-finishes-clear-without-orphan-success-sheet", Trace.events == completed
              && Trace.alerts == [String(localized: "Clear Cache")])
        view.host.shown = true
        Trace.reset(); view.clearCacheButton.performClick(nil)
        await settle { OnlineImageThumbnailCache.shared.continuation != nil }
        OnlineImageThumbnailCache.shared.finish()
        await settle { OnlineImageLibrary.shared.continuation != nil }
        OnlineImageLibrary.shared.finish()
        await settle { view.clearCacheButton.isEnabled }
        check("next-operation-remains-usable-and-clears-once", Trace.events == completed
              && Trace.alerts == [String(localized: "Clear Cache"), String(localized: "Cache cleared")])

        for exporting in [true, false] {
            let operation = exporting ? "export" : "import"
            let cancelledGate = ProfileGate()
            let chooserCancelled = AppKitSettingsContainerView(actions: cancelledGate.actions)
            chooserCancelled.selectedSaveURL = nil; chooserCancelled.selectedOpenURL = nil
            Trace.reset(); Trace.response = .alertFirstButtonReturn
            (exporting ? chooserCancelled.exportProfileButton : chooserCancelled.importProfileButton).performClick(nil)
            check(operation + "-cancelled-chooser-has-no-transaction-or-terminal-alert", cancelledGate.exportURLs.isEmpty
                  && cancelledGate.importURLs.isEmpty && Trace.alerts.isEmpty
                  && chooserCancelled.exportProfileButton.isEnabled && chooserCancelled.importProfileButton.isEnabled)
            if !exporting {
                let confirmationGate = ProfileGate()
                let confirmationCancelled = AppKitSettingsContainerView(actions: confirmationGate.actions)
                Trace.reset(); Trace.response = .alertSecondButtonReturn
                confirmationCancelled.importProfileButton.performClick(nil)
                check("import-cancelled-confirmation-has-no-transaction", confirmationGate.importURLs.isEmpty
                      && Trace.alerts == [String(localized: "Import Personal Settings")] && confirmationCancelled.exportProfileButton.isEnabled
                      && confirmationCancelled.importProfileButton.isEnabled)
            }
            for failing in [false, true] {
                for closing in [false, true] {
                    let gate = ProfileGate()
                    let actual = AppKitSettingsContainerView(actions: gate.actions)
                    let second = HostWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
                    let state = operation + (failing ? "-failure" : "-success") + (closing ? "-closed" : "-visible")
                    Trace.reset(); Trace.response = .alertFirstButtonReturn
                    (exporting ? actual.exportProfileButton : actual.importProfileButton).performClick(nil)
                    await settle { exporting ? gate.exportContinuation != nil : gate.importContinuation != nil }
                    check(state + "-pending-disables-both-buttons", !actual.exportProfileButton.isEnabled && !actual.importProfileButton.isEnabled)
                    let before = Trace.alerts.count
                    actual.fallbackHost = second
                    actual.host.shown = !closing
                    gate.finish(export: exporting, failing: failing)
                    await settle { actual.exportProfileButton.isEnabled && actual.importProfileButton.isEnabled }
                    let completed = exporting ? gate.completedExports : gate.completedImports
                    let urls = exporting ? gate.exportURLs : gate.importURLs
                    let expectedURL = exporting ? actual.selectedSaveURL! : actual.selectedOpenURL!
                    check(state + "-original-transaction-finishes-once", completed == 1 && urls == [expectedURL])
                    if !exporting {
                        check(state + "-refreshes-settings-after-import", actual.stateRefreshes == 1)
                    }
                    let resultTitle = exporting ? (failing ? String(localized: "Export Failed") : String(localized: "Export Complete")) : (failing ? String(localized: "Import Incomplete") : String(localized: "Import Complete"))
                    check(state + "-terminal-feedback-stays-with-the-original-host", closing ? Trace.alerts.count == before :
                            Trace.alerts.count == before + 1 && Trace.alerts.last == resultTitle
                            && Trace.alertHosts.last! == ObjectIdentifier(actual.host))
                    check(state + "-second-host-never-receives-terminal-feedback", !Trace.alertHosts.contains(ObjectIdentifier(second)))
                    actual.host.shown = true
                    Trace.reset()
                    (exporting ? actual.exportProfileButton : actual.importProfileButton).performClick(nil)
                    await settle { exporting ? gate.exportContinuation != nil : gate.importContinuation != nil }
                    gate.finish(export: exporting, failing: false)
                    await settle { actual.exportProfileButton.isEnabled && actual.importProfileButton.isEnabled }
                    check(state + "-next-operation-remains-usable", (exporting ? gate.completedExports : gate.completedImports) == 2
                          && (exporting ? gate.exportURLs : gate.importURLs) == [expectedURL, expectedURL]
                          && Trace.alerts.last == (exporting ? String(localized: "Export Complete") : String(localized: "Import Complete"))
                          && Trace.alertHosts.last! == ObjectIdentifier(actual.host))
                }
            }
        }
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
