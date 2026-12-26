import Combine
import Foundation
import SQLite3

nonisolated final class ResetProfileReadGate: Sendable {
    private static let condition = NSLock()
    nonisolated(unsafe) private static var next: ResetProfileReadGate?
    private let arrived = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)

    static func arm() -> ResetProfileReadGate {
        let gate = ResetProfileReadGate()
        Self.condition.lock()
        defer { Self.condition.unlock() }
        precondition(Self.next == nil)
        Self.next = gate
        return gate
    }
    static func pauseForFixture() {
        let gate = Self.condition.withLock { () -> ResetProfileReadGate? in
            defer { Self.next = nil }
            return Self.next
        }
        guard let gate else { return }
        gate.arrived.signal()
        precondition(gate.release.wait(timeout: .now() + .seconds(15)) == .success)
    }
    func waitUntilEntered() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: self.arrived.wait(timeout: .now() + .seconds(3)) == .success)
            }
        }
    }
    func finish() { release.signal() }
}

@MainActor final class FixtureWorkspace {
    let collections: UserCollectionsController?
    let presentation: WallpaperLibraryPresentation
    var ready: [Bool] = []
    init(_ collections: UserCollectionsController, presentation: WallpaperLibraryPresentation) {
        self.collections = collections
        self.presentation = presentation
    }
    func setPersonalSettingsReady(_ value: Bool) {
        ready.append(value)
        presentation.setEditingAllowed(value)
    }
}
@MainActor final class ScreenSaverCoordinator {
    static let shared = ScreenSaverCoordinator()
    var clears = 0, cancels = 0
    var failure: CocoaError?
    func cancel() { cancels += 1 }
    func clear(_ completion: (Result<Void, Error>) -> Void) {
        clears += 1
        if let failure { completion(.failure(failure)); return }
        completion(.success(()))
    }
}
@MainActor final class WallpaperInterfaceSettings {
    static let shared = WallpaperInterfaceSettings()
    var resets = 0
    func reset() { resets += 1 }
}
@MainActor final class AppUpdateController {
    static let shared = AppUpdateController()
    var changes: [Bool] = []
    func setAutomaticUpdateChecksEnabled(_ value: Bool) { changes.append(value) }
    func setAutomaticUpdateDownloadsEnabled(_ value: Bool) { changes.append(value) }
}
@MainActor enum MainWindowCoordinator { static func mainWindow() -> Bool { true } }
@MainActor func makeAppAlert(title: String, message: String) -> [String] { [title, message] }
@MainActor func presentAppAlert(_ alert: [String], in host: Bool) { ResetAppEntry.alerts.append(alert) }

@MainActor extension WallpaperManager {
    static var shared: WallpaperManager { ResetAppEntry.manager! }
    func resetToFreshInstallState() {
        ResetAppEntry.managerResets += 1
        videoLibrary.initialIndexInternalPublication = true
        videoLibrary.wallpapers = []
        videoLibrary.initialIndexInternalPublication = false
        try! videoLibrary.persistWallpaperIndexNow([])
        settings = WallpaperSettings()
        try! persistSettingsNow(settings)
    }
}
@MainActor enum ResetAppEntry {
    static var libraryWorkspace: FixtureWorkspace?
    static var personalSettings: PersonalSettingsImportCoordinator?
    static var manager: WallpaperManager?
    static var managerResets = 0
    static var alerts: [[String]] = []
    // APP_RESET_BODY
    static var isPreparingLibraryTermination = false
    static func run() { resetLibrary() }
}

@MainActor extension PersonalSettingsImportHarness {
    static func checkResetBeforeProfileJournal(
        root: URL, storeURL: URL, controller: UserCollectionsController,
        manager: WallpaperManager, presentation: WallpaperLibraryPresentation, makeCoordinator: (URL) -> PersonalSettingsImportCoordinator
    ) async throws -> [String: Bool] {
        let journal = root.appendingPathComponent("reset-recovery.json")
        let fixtureInput = root.appendingPathComponent("profile-input.json")
        let playlistID = WallpaperPlaylist(name: "Must not enter reset epoch", sidebarRank: 0)
        let before = WallpaperPlaylist(name: "Old relationship", sidebarRank: 0)
        _ = try await controller.perform([.createPlaylist(before)])
        var prefs = PersonalSettingsPreferences(from: manager.settings)
        prefs.volume = 17
        try write(.init(exportedAt: Date(timeIntervalSince1970: 123), preferences: prefs,
            sources: [source("reset-revoked", root.appendingPathComponent("offline-video.mp4").path, "Revoked")],
            collections: .init(playlists: [playlistID])), to: fixtureInput)
        let resetEpoch = controller.snapshot.resetEpoch
        let fixture = makeCoordinator(journal)
        let workspace = FixtureWorkspace(controller, presentation: presentation)
        ResetAppEntry.libraryWorkspace = workspace
        ResetAppEntry.personalSettings = fixture
        ResetAppEntry.manager = manager
        var liveViewEditingValues: [Bool] = []
        let publication = presentation.$state.map(\.allowsEditing).sink { liveViewEditingValues.append($0) }
        defer { publication.cancel() }
        var checks: [String: Bool] = [:]
        let activeGate = ResetProfileReadGate.arm()
        let inFlight = Task { try await fixture.importPersonalSettings(from: fixtureInput) }
        guard await activeGate.waitUntilEntered() else { fatalError("did not enter detached read") }
        checks["active-read-holds-editing-without-journal"] = fixture.isApplying && !fixture.allowsEditing && !FileManager.default.fileExists(atPath: journal.path)
        do {
            try fixture.clearRecoveryAfterReset()
            checks["same-epoch-explicit-cleanup-rejects-current-import"] = false
        } catch PersonalSettingsError.importInProgress {
            checks["same-epoch-explicit-cleanup-rejects-current-import"] = true
        }
        liveViewEditingValues.removeAll()
        ResetAppEntry.run()
        for _ in 0..<300 {
            if !workspace.ready.isEmpty { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let reopen = try await UserCollectionsStore(url: storeURL).snapshot()
        let durableVideosAfterReset = try WallpaperIndexStore.shared.loadWallpapers()
        checks["relationship-reset-already-durable-before-worker-returns"] = reopen.resetEpoch != resetEpoch
            && reopen.resetEpoch == controller.snapshot.resetEpoch && reopen.playlists.isEmpty && !controller.isResetting
            && ResetAppEntry.managerResets == 1 && ScreenSaverCoordinator.shared.clears == 1
            && ScreenSaverCoordinator.shared.cancels == 1 && durableVideosAfterReset.isEmpty
        checks["successful-reset-reaches-interface-and-updater-without-false-alert"] =
            WallpaperInterfaceSettings.shared.resets == 1 && AppUpdateController.shared.changes == [true, true]
            && ResetAppEntry.alerts.isEmpty
        checks["editing-stays-closed-until-existing-import-settles"] = workspace.ready == [false]
            && fixture.isApplying && !fixture.allowsEditing && !presentation.canEditCollections
            && !FileManager.default.fileExists(atPath: journal.path)
        checks["organize-never-publishes-transient-true-while-import-still-running"] =
            !liveViewEditingValues.isEmpty && !liveViewEditingValues.contains(true)
        do {
            _ = try await fixture.importPersonalSettings(from: fixtureInput)
            checks["second-import-remains-serialized"] = false
        } catch PersonalSettingsError.importInProgress {
            checks["second-import-remains-serialized"] = true
        }
        activeGate.finish()
        do {
            _ = try await inFlight.value
            checks["retired-preparation-does-not-create-a-journal-or-apply"] = false
        } catch UserCollectionsError.staleResetEpoch {
            let after = try await UserCollectionsStore(url: storeURL).snapshot()
            let durableVideosAfterLateRead = try WallpaperIndexStore.shared.loadWallpapers()
            checks["retired-preparation-does-not-create-a-journal-or-apply"] = fixture.allowsEditing && fixture.recoveryMessage == nil
                && after.resetEpoch == reopen.resetEpoch && after.playlists.isEmpty && manager.settings == WallpaperSettings()
                && !FileManager.default.fileExists(atPath: journal.path)
                && durableVideosAfterLateRead.isEmpty
        }

        // Ordinary fresh read still does the full real persistence stage after
        // the revocation, with the original relationship epoch and exact row.
        let summary = try await fixture.importPersonalSettings(from: fixtureInput)
        let accepted = try await UserCollectionsStore(url: storeURL).snapshot()
        checks["fresh-explicit-import-continues-on-committed-epoch"] = fixture.allowsEditing
            && accepted.resetEpoch == reopen.resetEpoch && accepted.playlists.map(\.id) == [playlistID.id]
            && summary.createdWallpaperCount == 1 && manager.settings.volume == 17
            && manager.videoLibrary.wallpapers.first?.id == "reset-revoked"
            && !FileManager.default.fileExists(atPath: journal.path)

        // Durable reset's failure still prevents cleanup; its old profile must
        // not become a successful import or turn its absent file into a receipt.
        let failingURL = root.appendingPathComponent("not-a-profile.json")
        let invalid = Data("invalid profile".utf8)
        try invalid.write(to: failingURL, options: .atomic)
        let terminalRead = ResetProfileReadGate.arm()
        let invalidImport = Task { try await fixture.importPersonalSettings(from: failingURL) }
        guard await terminalRead.waitUntilEntered() else { fatalError("invalid input did not enter read") }
        ScreenSaverCoordinator.shared.failure = CocoaError(.fileWriteNoPermission)
        let alertsBefore = ResetAppEntry.alerts.count
        ResetAppEntry.run()
        for _ in 0..<300 {
            if ResetAppEntry.alerts.count > alertsBefore { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        ScreenSaverCoordinator.shared.failure = nil
        checks["screen-saver-clear-failure-retains-original-no-reset-semantics"] =
            ResetAppEntry.alerts.count == alertsBefore + 1
            && WallpaperInterfaceSettings.shared.resets == (checks["successful-reset-reaches-interface-and-updater-without-false-alert"] == true ? 1 : 0)
            && ResetAppEntry.managerResets == 1 && controller.snapshot.resetEpoch == reopen.resetEpoch
        terminalRead.finish()
        do { _ = try await invalidImport.value; checks["invalid-load-before-accepted-reset-preserves-error"] = false }
        catch is DecodingError { checks["invalid-load-before-accepted-reset-preserves-error"] = fixture.allowsEditing }

        // Same confirmed reset with no busy import should still permit editing
        // after resetting view state and leave the new durable relationship epoch.
        let priorResets = WallpaperInterfaceSettings.shared.resets
        let updatersBefore = AppUpdateController.shared.changes.count
        let priorErrs = ResetAppEntry.alerts.count
        let beforeOrdinary = controller.snapshot.resetEpoch
        liveViewEditingValues.removeAll()
        workspace.ready.removeAll()
        ResetAppEntry.run()
        for _ in 0..<300 {
            if !workspace.ready.isEmpty { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let ordinary = try await UserCollectionsStore(url: storeURL).snapshot()
        checks["ordinary-confirmed-reset-reopens-editing-and-defaults"] =
            ordinary.playlists.isEmpty && ordinary.resetEpoch != beforeOrdinary
            && WallpaperInterfaceSettings.shared.resets == priorResets + 1
            && AppUpdateController.shared.changes.count == updatersBefore + 2 && ResetAppEntry.alerts.count == priorErrs
            && workspace.ready == [true] && liveViewEditingValues.last == true && presentation.canEditCollections

        // Two additional reset-read edges: unreadable bytes must remain intact
        // rather than being asserted absent; active same-epoch tasks are checked
        // first even when no file exists (covered above).
        let malformed = Data("invalid recovery bytes".utf8)
        try malformed.write(to: journal, options: .atomic)
        var malformedWasRejected = false
        do { try fixture.clearRecoveryAfterReset() } catch is DecodingError { malformedWasRejected = true }
        checks["malformed-journal-retained-with-original-decode-error"] =
            malformedWasRejected && (try? Data(contentsOf: journal)) == malformed
        try FileManager.default.removeItem(at: journal)

        // Real writer is already at .images before suspending on a SQLite
        // transaction. Hold its DB lock *after opening*; the journal case
        // cannot be called a no-journal preparation even if later superseded.
        var sqlite: OpaquePointer?
        guard sqlite3_open(storeURL.path, &sqlite) == SQLITE_OK else { fatalError("fixture cannot open SQLite lock") }
        guard sqlite3_exec(sqlite, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { fatalError("fixture cannot hold SQLite lock") }
        let journalingImport = Task { try await fixture.importPersonalSettings(from: fixtureInput) }
        for _ in 0..<300 {
            if let bytes = try? Data(contentsOf: journal),
               let status = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
               status["stage"] as? Int == 2 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let existingBytes = try Data(contentsOf: journal)
        var inProgressWasRejected = false
        do { try fixture.clearRecoveryAfterReset() } catch PersonalSettingsError.importInProgress { inProgressWasRejected = true }
        checks["active-journal-refuses-cleanup-without-touching-bytes"] =
            inProgressWasRejected && fixture.isApplying && (try? Data(contentsOf: journal)) == existingBytes
        fixture.prepareForTermination()
        guard sqlite3_exec(sqlite, "COMMIT", nil, nil, nil) == SQLITE_OK else { fatalError("fixture cannot release SQLite lock") }
        sqlite3_close(sqlite)
        do { _ = try await journalingImport.value } catch UserCollectionsError.staleResetEpoch {}
        let afterTermination = try Data(contentsOf: journal)
        do { try fixture.clearRecoveryAfterReset(); checks["valid-journal-for-current-epoch-never-deleted"] = false }
        catch UserCollectionsError.staleResetEpoch {
            checks["valid-journal-for-current-epoch-never-deleted"] = (try? Data(contentsOf: journal)) == afterTermination
        }
        try await controller.reset { fixture.cancelForReset() }
        try fixture.clearRecoveryAfterReset()
        checks["valid-old-journal-can-retire-after-durable-reset"] =
            fixture.allowsEditing && !FileManager.default.fileExists(atPath: journal.path)
        return checks
    }
}
