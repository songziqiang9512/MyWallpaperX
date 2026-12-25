import AppKit
import Combine
import Foundation
import ImageIO
import SQLite3
import Synchronization

nonisolated enum PersonalSettingsPathReads {
    static let count = Atomic<Int>(0)
}

final class QualityCommandProbe: PlaybackEngineControlling {
    let engineKind: PlaybackEngineKind
    var commands: [WallpaperEngineCommand] = []
    init(_ kind: PlaybackEngineKind) { engineKind = kind }
    func handle(_ command: WallpaperEngineCommand) -> Bool {
        commands.append(command)
        return true
    }
}

// PRODUCTION_IMAGE_MODEL

@MainActor final class SILService {
    var wallpapers: [SILWallpaper] = []
    var selectedIDs = Set<String>()
    var selectedID: String?, inspectedWallpaperID: String?
    let persistenceURL: URL
    init(_ url: URL) { persistenceURL = url }
    // PRODUCTION_IMAGE_SAVE
}

@MainActor final class PlaybackPolicyController {
    static let shared = PlaybackPolicyController()
    var updates = 0
    func updateSettings(_ settings: WallpaperSettings) { updates += 1 }
}
final class ProfileDefaults: UserDefaults {
    var failSynchronization = false
    override func synchronize() -> Bool { failSynchronization ? false : super.synchronize() }
}
@MainActor final class WallpaperManager {
    let videoLibrary: VideoLibraryIndex
    var wallpapers: [VideoWallpaper] { videoLibrary.wallpapers }
    var settings = WallpaperSettings()
    let defaults: ProfileDefaults
    let settingsKey = "WallpaperSettings"
    var settingsAutoSaveWorkItem: DispatchWorkItem?
    var recentlyUsedWallpapers: [VideoWallpaper] = []
    var selectedWallpaperId: String?
    var selectedWallpaperIds = Set<String>()
    var recentWrites = 0, timerRefreshes = 0, loginChanges = 0
    var deferredQualityDiscards = 0
    init() {
        defaults = ProfileDefaults(suiteName: ProcessInfo.processInfo.environment["MWX_PROFILE_TEST_DOMAIN"]!)!
        videoLibrary = VideoLibraryIndex(defaults: defaults)
        videoLibrary.didFinishInitialIndexLoad = true
    }
    func normalizedPath(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    func constrainRecentWallpapersToLibrary() { recentWrites += 1 }
    func saveRecentWallpapers() { recentWrites += 1 }
    func refreshAutoSwitchTimerIfNeeded() { timerRefreshes += 1 }
    func updateLoginItemStatus() { loginChanges += 1 }
    func discardDeferredSceneQualityEdit() { deferredQualityDiscards += 1 }
    // PRODUCTION_VIDEO_SAVE
}
extension Notification.Name {
    static let wallpaperManagerDidImportPersonalSettings = Notification.Name("ProfileImported")
}

@main struct PersonalSettingsImportHarness {
    static func ref(_ id: String, _ provider: WallpaperProvider = .videoLibrary) -> WallpaperReference {
        .init(provider: provider, sourceID: id)
    }
    static func sql(_ url: URL, _ statement: String) throws {
        var db: OpaquePointer?
        precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK)
    }
    static func write(_ payload: PersonalSettingsPayload, to url: URL) throws {
        try LibraryPersonalSettings.encode(payload).write(to: url)
    }
    static func stage(_ url: URL, _ value: Int) throws {
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        object["stage"] = value
        try JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)
    }
    static func source(_ id: String, _ path: String, _ title: String, _ provider: WallpaperProvider = .videoLibrary,
                       firstIndexedAt: Date? = nil) -> PersonalSettingsLocalSource {
        .init(reference: ref(id, provider), path: path, title: title, firstIndexedAt: firstIndexedAt)
    }
    static func checkOrderedImport(_ existing: WallpaperPlaylist, state: UserCollectionsSnapshot,
                                   preferences: PersonalSettingsPreferences, checks: inout [String: Bool]) throws {
        let originalDate = existing.createdAt
        let locator = WallpaperLocator(path: "/explicit/hint", titleHint: "Hint", mediaKind: .video)
        let declared = source("incoming", "/alias/movie", "First")
        let retained = source("local", "/original/movie", "Original", firstIndexedAt: originalDate)
        let unrelated = source("unrelated", "/other", "Other")
        let intent = declared.reference
        var selected = preferences
        selected.screenSaver = .init(reference: intent)
        let relations = LibraryCollectionsPersonalSettingsImport(playlists: [existing],
            members: [.init(playlistID: existing.id, reference: intent, position: 2, addedAt: originalDate)],
            favoriteStates: [.init(reference: intent, isFavorite: true, favoritedAt: originalDate)],
            locators: [.init(reference: intent, locator: locator)],
            aliases: [.init(alias: ref("alias"), canonical: intent, proof: .publishedDownload)],
            libraryExclusionStates: [.init(reference: intent, isExcluded: true)])
        for remap in [false, true] {
            let expected = remap ? retained.reference : intent
            let input = PersonalSettingsPayload(exportedAt: originalDate, preferences: selected,
                sources: remap ? [declared, unrelated, declared, source("last", retained.path, "Final")]
                               : [declared, unrelated, declared], collections: relations)
            let planned = try LibraryPersonalSettings.plan(input, sources: remap ? [retained] : [],
                beforePreferences: preferences, targetPreferences: preferences,
                state: state, normalizedPaths: [declared.path: retained.path], missingPathCount: 0)
            let output = planned.collections
            checks["OrderedSourcePatchesAndPreImportValue-\(remap)"] = planned.sourcePatches.map { $0.target.reference } == [expected, unrelated.reference]
                && planned.sourcePatches.first?.before == (remap ? retained : nil)
                && planned.sourcePatches.first?.target.title == (remap ? "Final" : "First")
                && planned.sourcePatches.first?.target.firstIndexedAt == (remap ? originalDate : nil)
            checks["ProfileReferencesAndProofFollowPlannedIdentity-\(remap)"] = output.members.map(\.reference) == [expected]
                && output.favoriteStates.map(\.reference) == [expected] && output.libraryExclusionStates.map(\.reference) == [expected]
                && output.locators.first == .init(reference: expected, locator: locator)
                && output.aliases == [.init(alias: ref("alias"), canonical: expected, proof: .restoredSourceRecord)]
                && planned.targetPreferences.screenSaver?.reference == expected
        }
    }
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let manager = WallpaperManager()
        defer { manager.defaults.removePersistentDomain(forName: ProcessInfo.processInfo.environment["MWX_PROFILE_TEST_DOMAIN"]!) }
        var checks: [String: Bool] = [:]
        var nativeBackground = WallpaperSettings()
        nativeBackground.libraryBackgroundStyle = .macOSNative
        nativeBackground.volume = 73
        let restoredBackground = try JSONDecoder().decode(WallpaperSettings.self, from: JSONEncoder().encode(nativeBackground))
        checks["BackgroundStylePersistsWithoutChangingOtherSettings"] = restoredBackground == nativeBackground
        for value in ["{}", "{\"libraryBackgroundStyle\":\"future-style\",\"volume\":31}", "{\"libraryBackgroundStyle\":42,\"volume\":31}"] {
            let decoded = try JSONDecoder().decode(WallpaperSettings.self, from: Data(value.utf8))
            checks["MissingOrUnknownBackgroundStyleDefaultsLocally-\(value)"] = decoded.libraryBackgroundStyle == .macOSNative
                && decoded.volume == (value == "{}" ? 50 : 31)
        }
        let partialPreferences = try JSONDecoder().decode(PersonalSettingsPreferences.self, from: Data("{}".utf8))
        checks["CurrentPartialProfilePreservesLocalBackgroundStyle"] = partialPreferences.applying(to: nativeBackground).libraryBackgroundStyle == .macOSNative
        let exportedBackground = try JSONDecoder().decode(PersonalSettingsPreferences.self,
            from: JSONEncoder().encode(PersonalSettingsPreferences(from: nativeBackground)))
        checks["ProfileRoundTripRestoresExplicitBackgroundStyle"] = exportedBackground.applying(to: WallpaperSettings()).libraryBackgroundStyle == .macOSNative
        let futurePreferences = try JSONDecoder().decode(PersonalSettingsPreferences.self,
            from: Data("{\"libraryBackgroundStyle\":\"future-style\",\"volume\":19}".utf8))
        let futureApplied = futurePreferences.applying(to: nativeBackground)
        checks["UnknownProfileBackgroundStylePreservesLocalStyleAndOtherChanges"] = futureApplied.libraryBackgroundStyle == .macOSNative && futureApplied.volume == 19
        let originalDate = Date(timeIntervalSince1970: 30)
        var clickSettings = WallpaperSettings()
        checks["FreshSettingsUseNativeBackgroundAndSelectionOnly"] = clickSettings.libraryBackgroundStyle == .macOSNative
            && LibraryBackgroundStyle.macOSNative.rawValue == "macOSNative" && clickSettings.libraryCardClickAction == .selectOnly
        clickSettings.libraryBackgroundStyle = .listCoverTint; clickSettings.libraryCardClickAction = .openDetails
        let decodedClicks = try JSONDecoder().decode(WallpaperSettings.self, from: JSONEncoder().encode(clickSettings))
        checks["ExplicitBackgroundAndCardClickChoicesRoundTripWithoutOtherSettingLoss"] = decodedClicks == clickSettings
        for raw in ["{}", "{\"libraryCardClickAction\":\"future-action\",\"volume\":31}", "{\"libraryCardClickAction\":42,\"volume\":31}"] {
            let decoded = try JSONDecoder().decode(WallpaperSettings.self, from: Data(raw.utf8))
            checks["MissingOrUnknownCardClickActionDefaultsLocally-\(raw)"] = decoded.libraryCardClickAction == .selectOnly
                && decoded.volume == (raw == "{}" ? 50 : 31)
        }
        let clickProfile = try JSONDecoder().decode(PersonalSettingsPreferences.self,
            from: JSONEncoder().encode(PersonalSettingsPreferences(from: clickSettings)))
        checks["ProfileRestoresExplicitCardClickChoice"] = clickProfile.applying(to: WallpaperSettings()).libraryCardClickAction == .openDetails
        var laterClickSettings = clickSettings; laterClickSettings.libraryCardClickAction = .selectOnly
        checks["ExplicitCardClickRecoverySnapshotStillRejectsLaterLocalEdit"] = clickProfile != .init(from: laterClickSettings)
        var incompleteClickSnapshot = clickProfile; incompleteClickSnapshot.libraryCardClickAction = nil
        checks["IncompleteRecoverySnapshotDoesNotBorrowTheCurrentCardClickField"] = incompleteClickSnapshot != .init(from: laterClickSettings)
        checks["CurrentPartialProfilePreservesLocalCardClickChoice"] = partialPreferences.applying(to: clickSettings).libraryCardClickAction == .openDetails
        var shortcutSettings = clickSettings
        shortcutSettings.previousWallpaperHotkey = .f2; shortcutSettings.nextWallpaperHotkey = .f4
        shortcutSettings.togglePlaybackHotkey = .f6; shortcutSettings.toggleMuteHotkey = .f8
        shortcutSettings.menuShortcutOverrides["importFiles"] = .init(key: "e", modifiers: [.command, .option])
        let shortcutProfile = try JSONDecoder().decode(PersonalSettingsPreferences.self,
            from: JSONEncoder().encode(PersonalSettingsPreferences(from: shortcutSettings)))
        let shortcutRestored = shortcutProfile.applying(to: WallpaperSettings())
        checks["PortableShortcutBindingsRoundTripThroughTheOriginalPreferences"] = shortcutProfile.systemHotkeysEnabled == true
            && shortcutRestored.previousWallpaperHotkey == .f2 && shortcutRestored.nextWallpaperHotkey == .f4
            && shortcutRestored.togglePlaybackHotkey == .f6 && shortcutRestored.toggleMuteHotkey == .f8
            && shortcutRestored.menuShortcutOverrides == shortcutSettings.menuShortcutOverrides
        checks["BadLegacyFunctionKeyNumberDoesNotTrap"] = WallpaperKeyboardShortcut(rawValue: "f\(Int.min)") == nil
        checks["ShortcutProfileCannotRegisterAnUnmodifiedLetter"] =
            WallpaperKeyboardShortcut(rawValue: "0:0:a") == nil && WallpaperKeyboardShortcut(rawValue: "0:-:a") == nil
        var localRemaps = WallpaperSettings()
        localRemaps.menuShortcutOverrides["importFiles"] = .f2.menuBinding
        localRemaps.menuShortcutOverrides["search"] = .init(key: "o", modifiers: .command)
        var legacyRebinds = partialPreferences
        legacyRebinds.previousWallpaperHotkey = "f2"
        let rebinds = legacyRebinds.applying(to: localRemaps)
        checks["GlobalImportCollisionDoesNotRestoreAReassignedDefault"] =
            rebinds.menuShortcutOverrides["importFiles"] == WallpaperKeyboardShortcut.none
            && rebinds.menuShortcutOverrides["search"] == localRemaps.menuShortcutOverrides["search"]
        checks["ShiftedHelpKeyAndMenuDefaultCollide"] =
            WallpaperKeyboardShortcut(key: "?", modifiers: [.command, .shift]).menuBinding
            == WallpaperKeyboardShortcut(key: "?", modifiers: .command).menuBinding
        checks["FreshPlaybackDefaultsMatchTheKeyboard"] = WallpaperSettings.defaults.previousWallpaperHotkey == .f7
            && WallpaperSettings.defaults.nextWallpaperHotkey == .f9 && WallpaperSettings.defaults.togglePlaybackHotkey == .f8
            && WallpaperSettings.defaults.toggleMuteHotkey == .f10
        checks["CurrentPartialProfilesDoNotClaimExistingShortcutPreferences"] = partialPreferences.applying(to: shortcutSettings).previousWallpaperHotkey == .f2
            && partialPreferences.applying(to: shortcutSettings).toggleMuteHotkey == .f8
        let importedEnginePrefs = try JSONDecoder().decode(PersonalSettingsPreferences.self, from: Data("""
            {"keepDockIconVisible":true,"webWallpaperAudioListening":false,"sceneWallpaperAudioListening":false}
            """.utf8))
        let explicitEngineSettings = importedEnginePrefs.applying(to: WallpaperSettings())
        checks["EngineControlsRoundTripWithDockPreference"] = try JSONDecoder().decode(WallpaperSettings.self,
            from: JSONEncoder().encode(explicitEngineSettings)) == explicitEngineSettings
            && explicitEngineSettings.keepDockIconVisible
            && !explicitEngineSettings.webWallpaperAudioListening && !explicitEngineSettings.sceneWallpaperAudioListening
        checks["OlderSettingsDefaultToBothEngineListenersAndActivityBasedDock"] = try JSONDecoder().decode(WallpaperSettings.self,
            from: Data("{}".utf8)) == WallpaperSettings()
            && partialPreferences.applying(to: explicitEngineSettings).keepDockIconVisible
            && !partialPreferences.applying(to: explicitEngineSettings).webWallpaperAudioListening
            && !partialPreferences.applying(to: explicitEngineSettings).sceneWallpaperAudioListening
        let defaultSettings = WallpaperSettings()
        let currentShortcutData = try JSONEncoder().encode(shortcutSettings)
        checks["OneStoredBindingSettingPerAction"] = try JSONDecoder().decode(WallpaperSettings.self, from: currentShortcutData) == shortcutSettings
            && (JSONSerialization.jsonObject(with: currentShortcutData) as? [String: Any])?["systemHotkeysEnabled"] == nil
        var legacyShortcutData = try JSONSerialization.jsonObject(with: currentShortcutData) as! [String: Any]
        legacyShortcutData["systemHotkeysEnabled"] = true
        checks["LegacyEnabledShortcutsKeepTheirAssignments"] = try JSONDecoder().decode(
            WallpaperSettings.self, from: JSONSerialization.data(withJSONObject: legacyShortcutData)
        ) == shortcutSettings
        legacyShortcutData["systemHotkeysEnabled"] = false
        let legacyDisabledSettings = try JSONDecoder().decode(
            WallpaperSettings.self, from: JSONSerialization.data(withJSONObject: legacyShortcutData)
        )
        checks["LegacyDisabledShortcutsStayInactiveAfterUpgrade"] = SystemHotkeyAction.allCases.allSatisfy {
            legacyDisabledSettings[keyPath: $0.settingsKeyPath] == .none
        }
        var legacyDisabledProfile = shortcutProfile
        legacyDisabledProfile.systemHotkeysEnabled = false
        checks["LegacyDisabledProfilesKeepFKeysReleased"] = legacyDisabledProfile.applying(to: shortcutSettings) == legacyDisabledSettings
        var legacyPartial = try JSONDecoder().decode(PersonalSettingsPreferences.self, from: Data("""
            {"systemHotkeysEnabled":false,"volume":61}
            """.utf8))
        let legacyPartialApplied = legacyPartial.applying(to: shortcutSettings)
        checks["LegacyExplicitDisableInPartialProfileClearsOnlyHotkeys"] = legacyPartialApplied.volume == 61
            && legacyPartialApplied.libraryCardClickAction == shortcutSettings.libraryCardClickAction
            && SystemHotkeyAction.allCases.allSatisfy { legacyPartialApplied[keyPath: $0.settingsKeyPath] == .none }
        legacyPartial.normalizeLegacyShortcutSnapshot()
        checks["LegacyNormalizationDoesNotFillInMissingRecoveryFields"] = legacyPartial.previousWallpaperHotkey == nil
            && legacyPartial != .init(from: defaultSettings)
        var incompleteShortcutSnapshot = shortcutProfile; incompleteShortcutSnapshot.toggleMuteHotkey = nil
        checks["IncompleteRecoverySnapshotCannotMatchACompleteCurrentPreferenceSnapshot"] = incompleteShortcutSnapshot != .init(from: shortcutSettings)
        let unknownClickProfile = try JSONDecoder().decode(PersonalSettingsPreferences.self,
            from: Data("{\"libraryCardClickAction\":\"future-action\",\"volume\":19}".utf8))
        let unknownApplied = unknownClickProfile.applying(to: clickSettings)
        checks["UnknownProfileCardClickChoicePreservesLocalAndOtherChanges"] = unknownApplied.libraryCardClickAction == .openDetails
            && unknownApplied.libraryBackgroundStyle == .listCoverTint && unknownApplied.volume == 19
        let a = VideoWallpaper(id: "A", title: "Original", path: root.appendingPathComponent("missing-A.mp4").path,
            thumbnailPath: "/derived/thumbnail", isFavorite: true, lastUsed: originalDate, tags: ["retired"], duration: 50,
            firstIndexedAt: Date(timeIntervalSinceReferenceDate: 800_000_000.0000001))
        manager.videoLibrary.initialIndexInternalPublication = true; manager.videoLibrary.wallpapers = [a]; manager.videoLibrary.initialIndexInternalPublication = false
        try WallpaperIndexStore.shared.saveWallpapers(manager.videoLibrary.wallpapers)
        let imageURL = root.appendingPathComponent("images.json")
        let images = SILService(imageURL)
        let storeURL = root.appendingPathComponent("relations.sqlite3")
        let store = UserCollectionsStore(url: storeURL)
        let initial = try await store.snapshot()
        checks.merge(try screenSaverPreferenceChecks(state: initial)) { _, next in next }
        let controller = UserCollectionsController(store: store, snapshot: initial)
        let presentation = WallpaperLibraryPresentation(collections: controller, defaults: manager.defaults)
        _ = presentation.update(catalog: .init(), relationships: controller.snapshot)
        func makeCoordinator(_ recoveryURL: URL) -> PersonalSettingsImportCoordinator {
            PersonalSettingsImportCoordinator(manager: manager, images: images, collections: controller, recoveryURL: recoveryURL,
                readVideoSort: { try presentation.videoSortPreference() },
                validateVideoSort: { try presentation.validateVideoSortPatch($0, resetEpoch: $1) },
                applyVideoSort: { try presentation.applyVideoSortPatch($0, resetEpoch: $1) })
        }
        if CommandLine.arguments.dropFirst(2).contains("pre-journal-reset") {
            let receipt = try await checkResetBeforeProfileJournal(root: root, storeURL: storeURL, controller: controller,
                manager: manager, presentation: presentation, makeCoordinator: makeCoordinator)
            print(String(data: try JSONEncoder().encode(receipt), encoding: .utf8)!)
            return
        }
        if CommandLine.arguments.dropFirst(2).contains("video-sort") {
            try await runVideoSortProfileChecks(root: root, manager: manager, images: images, controller: controller,
                presentation: presentation)
            return
        }
        if CommandLine.arguments.dropFirst(2).contains("source-persistence") {
            let sourceChecks = try await runSourcePersistenceChecks(root: root, manager: manager, images: images,
                controller: controller, presentation: presentation)
            print(String(data: try JSONEncoder().encode(sourceChecks), encoding: .utf8)!)
            return
        }
        if CommandLine.arguments.dropFirst(2).contains("path-reuse") {
            let firstDirectory = root.appendingPathComponent("first", isDirectory: true)
            let secondDirectory = root.appendingPathComponent("second", isDirectory: true)
            for directory in [firstDirectory, secondDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try Data("local media".utf8).write(to: directory.appendingPathComponent("movie.mp4"))
            }
            let alias = root.appendingPathComponent("alias", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: firstDirectory)
            let aliasPath = alias.appendingPathComponent("movie.mp4").path
            let firstPath = firstDirectory.appendingPathComponent("movie.mp4").resolvingSymlinksInPath().standardizedFileURL.path
            let secondPath = secondDirectory.appendingPathComponent("movie.mp4").resolvingSymlinksInPath().standardizedFileURL.path
            let recovery = root.appendingPathComponent("path-recovery.json"), profile = root.appendingPathComponent("path-profile.json")
            let importer = makeCoordinator(recovery)
            let declared = source("duplicate-path", aliasPath, "First resolution")
            var incoming = LibraryCollectionsPersonalSettingsImport()
            incoming.locators = [.init(reference: declared.reference, locator: .init(path: aliasPath))]
            try write(.init(exportedAt: originalDate, preferences: .init(from: manager.settings),
                sources: [declared, declared, source("direct-alias", firstPath, "First resolution")], collections: incoming), to: profile)
            let firstSummary = try await importer.importPersonalSettings(from: profile)
            let firstRows = try WallpaperIndexStore.shared.loadWallpapers()
            checks["RepeatedAndAliasPathsMergeToOriginalFirstReference"] = firstRows == manager.videoLibrary.wallpapers
                && firstRows.count == 2 && firstRows[1].id == declared.reference.sourceID && firstRows[1].path == firstPath
                && firstSummary.createdWallpaperCount == 1 && firstSummary.missingPathCount == 0
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secondDirectory)
            let next = source("next-import", aliasPath, "Fresh resolution")
            incoming.locators = [.init(reference: next.reference, locator: .init(path: aliasPath))]
            try write(.init(exportedAt: originalDate, preferences: .init(from: manager.settings),
                sources: [next, next], collections: incoming), to: profile)
            let secondSummary = try await importer.importPersonalSettings(from: profile)
            let secondRows = try WallpaperIndexStore.shared.loadWallpapers()
            checks["NextImportResolvesRetargetedAliasAgain"] = secondRows == manager.videoLibrary.wallpapers && secondRows.count == 3
                && secondRows[1] == firstRows[1] && secondRows[2].id == next.reference.sourceID && secondRows[2].path == secondPath
                && secondSummary.createdWallpaperCount == 1 && secondSummary.missingPathCount == 0
            checks["DeclaredLocatorsKeepBothCurrentSourceIdentities"] = controller.snapshot.locators.contains { $0.reference == declared.reference && $0.locator.path == aliasPath }
                && controller.snapshot.locators.contains { $0.reference == next.reference && $0.locator.path == aliasPath }
            checks["SuccessfulRepeatedImportsLeaveNoRecoveryOrPlaybackSideEffects"] = importer.allowsEditing
                && !FileManager.default.fileExists(atPath: recovery.path) && manager.recentWrites == 0 && manager.timerRefreshes == 0
            var pathless = LibraryCollectionsPersonalSettingsImport(locators: [
                .init(reference: ref("title-only"), locator: .init(titleHint: "Still offline"))])
            func importOnlyRelations(_ relations: LibraryCollectionsPersonalSettingsImport) async throws -> PersonalSettingsImportSummary {
                try write(.init(exportedAt: originalDate, preferences: .init(from: manager.settings),
                    sources: [], collections: relations), to: profile)
                PersonalSettingsPathReads.count.store(0, ordering: .relaxed)
                return try await importer.importPersonalSettings(from: profile)
            }
            let preferencesOnly = try await importOnlyRelations(.init())
            let noPreferencePathReads = PersonalSettingsPathReads.count.load(ordering: .relaxed) == 0
            let titlesOnly = try await importOnlyRelations(pathless)
            checks["NoProfilePathsAvoidResolvingExistingSourcePaths"] = noPreferencePathReads
                && PersonalSettingsPathReads.count.load(ordering: .relaxed) == 0
                && preferencesOnly.missingPathCount == 0 && titlesOnly.missingPathCount == 0
            let missing = root.appendingPathComponent("still-offline.mp4").path
            pathless.locators.append(.init(reference: ref("source-missing"), locator: .init(path: missing)))
            let missingHint = try await importOnlyRelations(pathless)
            let persistedAfterHint = try WallpaperIndexStore.shared.loadWallpapers()
            checks["AnImportedPathHintStillUsesTheExistingSourcesAndReportsMissing"] = missingHint.missingPathCount == 1
                && PersonalSettingsPathReads.count.load(ordering: .relaxed) == secondRows.count + 1
                && controller.snapshot.locators.contains { $0.reference == ref("source-missing") && $0.locator.path == missing }
                && persistedAfterHint == secondRows
            func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
            let result: [String: Any] = ["checks": checks, "projection": ["firstRows": try object(firstRows),
                "secondRows": try object(secondRows), "firstSummary": try object(firstSummary), "secondSummary": try object(secondSummary),
                "locators": try object(controller.snapshot.locators)]]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
            return
        }
        let existing = WallpaperPlaylist(name: "Same name", createdAt: originalDate, sidebarRank: 0)
        let local = WallpaperOrganizationItem(reference: ref("A"), locator: .init(path: a.path), isPublishedLocally: true, isAvailable: true)
        let other = WallpaperOrganizationItem(reference: ref("keep"), locator: .init(), isPublishedLocally: true, isAvailable: true)
        _ = try await controller.perform([.createPlaylist(existing), .addMembers(existing.id, [local], originalDate),
            .setFavorite(local, true, originalDate), .setFavorite(other, true, originalDate),
            .rememberLocator(.init(reference: ref("plain", .pixabay), locator: .init(titleHint: "Plain")))])
        controller.recordSuccessfulUse(ref("A"), locator: nil, sequence: 1, at: originalDate); _ = await controller.flush()
        let history = controller.snapshot.recent
        let patchSources = (0..<300).map { source("patch-\($0)", "/offline/patch-\($0).mp4", "Patch \($0)") }
            + [source("\u{e9}", "/offline/nfc.mp4", "NFC"), source("e\u{301}", "/offline/nfd.mp4", "NFD")]
        let declaredLocator = WallpaperReferenceLocator(reference: patchSources[0].reference,
            locator: .init(path: "/explicit/keep.mp4", titleHint: "Keep declared locator", mediaKind: .video))
        let patchPayload = PersonalSettingsPayload(exportedAt: originalDate, preferences: .init(from: manager.settings),
            sources: patchSources + [source("same-path-new-id", patchSources[0].path, "Merged source")],
            collections: .init(locators: [declaredLocator]))
        let patchPlan = try LibraryPersonalSettings.plan(patchPayload, sources: [],
            beforePreferences: .init(from: manager.settings), targetPreferences: .init(from: manager.settings),
            state: initial, normalizedPaths: [:], missingPathCount: patchSources.count)
        checks["SourcePatchLocatorMembershipPreservesDeclaredValuesAndAppendOrder"] = patchPlan.collections.locators.first == declaredLocator
            && patchPlan.collections.locators.map(\.reference) == patchSources.map(\.reference)
            && patchPlan.sourcePatches.map { $0.target.reference } == patchSources.map(\.reference)
        checks["SourcePatchLocatorMembershipDeduplicatesRemappedPathsWithoutCollapsingOpaqueIDs"] = patchPlan.collections.locators.count == 302
            && patchPlan.collections.locators.suffix(2).map(\.reference) == patchSources.suffix(2).map(\.reference)
        checks["MergedNewSourceKeepsNilBeforeAndLastTitle"] = patchPlan.sourcePatches.first?.before == nil
            && patchPlan.sourcePatches.first?.target.title == "Merged source"
            && patchPlan.summary.createdWallpaperCount == patchSources.count && patchPlan.summary.mergedWallpaperCount == 0
        try checkOrderedImport(existing, state: initial, preferences: patchPayload.preferences, checks: &checks)
        let onlineRefs = [ref("Ab001", .wallhaven), ref("001234:p0", .pixiv), ref("001234:p2", .pixiv)]
        let onlineList = WallpaperPlaylist(name: "Offline online images", sidebarRank: 0)
        let onlineMembers = onlineRefs.enumerated().map {
            WallpaperPlaylistMember(playlistID: onlineList.id, reference: $0.element, position: $0.offset, addedAt: originalDate)
        }
        let onlineLocators = onlineRefs.map { WallpaperReferenceLocator(reference: $0,
            locator: .init(path: "/offline/" + $0.storageKey, titleHint: "Saved image", mediaKind: .image)) }
        let onlineState = UserCollectionsSnapshot(revision: 1, resetEpoch: UUID(), playlists: [onlineList], members: onlineMembers,
            favorites: onlineRefs.map { .init(reference: $0, favoritedAt: originalDate) }, recent: [], aliases: [], locators: onlineLocators)
        let onlinePayload = try LibraryPersonalSettings.export(sources: [], preferences: .init(from: manager.settings), state: onlineState)
        let onlineBytes = try LibraryPersonalSettings.encode(onlinePayload)
        let onlineDecoded = try LibraryPersonalSettings.decode(onlineBytes)
        let onlinePlan = try LibraryPersonalSettings.plan(onlineDecoded, sources: [],
            beforePreferences: .init(from: manager.settings), targetPreferences: .init(from: manager.settings),
            state: initial, normalizedPaths: [:], missingPathCount: onlineRefs.count)
        checks["SchemaEightPreservesOpaqueOnlineImagePageRelationsWithoutCreatingSILSources"] = onlineDecoded.schemaVersion == 8
            && onlinePlan.sourcePatches.isEmpty && onlinePlan.collections.members == onlineMembers
            && onlinePlan.collections.favoriteStates.map(\.reference) == onlineRefs && onlinePlan.collections.locators == onlineLocators
        var credentialObject = try JSONSerialization.jsonObject(with: onlineBytes) as! [String: Any]
        credentialObject["pixivCookie"] = "fixture-cookie-must-not-export"
        credentialObject["wallhavenAPIKey"] = "fixture-key-must-not-export"
        let withoutCredentials = try LibraryPersonalSettings.encode(LibraryPersonalSettings.decode(JSONSerialization.data(withJSONObject: credentialObject)))
        checks["OnlineCredentialsHaveNoPersonalSettingsRepresentation"] = !String(decoding: withoutCredentials, as: UTF8.self).contains("fixture-cookie-must-not-export")
            && !String(decoding: withoutCredentials, as: UTF8.self).contains("fixture-key-must-not-export")
        credentialObject["schemaVersion"] = 9
        do {
            _ = try LibraryPersonalSettings.decode(JSONSerialization.data(withJSONObject: credentialObject))
            checks["NextPersonalSettingsSchemaIsRejected"] = false
        } catch PersonalSettingsError.unsupportedSchema(9) { checks["NextPersonalSettingsSchemaIsRejected"] = true }
        manager.settings.previousWallpaperHotkey = .f3
        manager.settings.restorePlaybackOnLaunch = false
        let partialPayload = PersonalSettingsPayload(exportedAt: originalDate,
            preferences: try JSONDecoder().decode(PersonalSettingsPreferences.self, from: Data("{\"volume\":17}".utf8)),
            sources: [], collections: .init())
        let partialBytes = try LibraryPersonalSettings.encode(partialPayload)
        let partial = try LibraryPersonalSettings.decode(partialBytes).preferences.applying(to: manager.settings)
        checks["CurrentPartialPreferencesPreserveUnselectedValues"] = partial.volume == 17
            && !partial.restorePlaybackOnLaunch && partial.previousWallpaperHotkey == .f3
        for version in 1...7 {
            var old = try JSONSerialization.jsonObject(with: partialBytes) as! [String: Any]
            old["schemaVersion"] = version
            let bytes = try JSONSerialization.data(withJSONObject: old), file = root.appendingPathComponent("unsupported-\(version).json")
            try bytes.write(to: file)
            let sourceBefore = manager.videoLibrary.wallpapers, organizationBefore = controller.snapshot, settingsBefore = manager.settings
            do { _ = try await makeCoordinator(root.appendingPathComponent("unsupported-recovery.json")).importPersonalSettings(from: file); checks["Schema\(version)RejectsWithoutMutation"] = false }
            catch PersonalSettingsError.unsupportedSchema(let found) {
                checks["Schema\(version)RejectsWithoutMutation"] = try Data(contentsOf: file) == bytes
                    && found == version && manager.videoLibrary.wallpapers == sourceBefore && controller.snapshot == organizationBefore && manager.settings == settingsBefore
            }
        }
        let extreme = try JSONDecoder().decode(PersonalSettingsPreferences.self, from: Data("""
            {"idleTimeoutMinutes":-9223372036854775808,"systemAudioSpectrumBarCount":9223372036854775807,
            "volume":900,"playbackRate":99,"systemAudioSpectrumOffsetX":9,"systemAudioSpectrumOffsetY":-9}
            """.utf8)).applying(to: manager.settings)
        checks["ExternalPreferenceBoundsHaveNoIntegerOverflow"] = extreme.idleTimeoutMinutes == 5 && extreme.systemAudioSpectrumBarCount == 48
            && extreme.volume == 100 && extreme.playbackRate == 2 && extreme.systemAudioSpectrumOffsetX == 0.3 && extreme.systemAudioSpectrumOffsetY == -0.2
        let exportURL = root.appendingPathComponent("export.json")
        let recoveryURL = root.appendingPathComponent("pending.json")
        let coordinator = makeCoordinator(recoveryURL)
        _ = try await coordinator.exportPersonalSettings(to: exportURL)
        let exported = try LibraryPersonalSettings.decode(Data(contentsOf: exportURL))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: exportURL)) as! [String: Any]
        let exportedPreferences = object["preferences"] as? [String: Any]
        let exportedJSON = String(decoding: try Data(contentsOf: exportURL), as: UTF8.self)
        checks["SchemaEightExportExcludesRuntimeHistoryCredentialsAndWallpaperMedia"] = exported.schemaVersion == 8
            && object["recent"] == nil && object["currentWallpaper"] == nil && object["session"] == nil
            && (exportedPreferences?["systemHotkeysEnabled"] as? Bool) == true
            && object["pixivCookie"] == nil && object["wallhavenAPIKey"] == nil
            && !exportedJSON.contains("/derived/thumbnail")
        checks["ExportIncludesExplicitFalseForUnfavoritedReferences"] = exported.collections.favoriteStates.contains { $0.reference == ref("plain", .pixabay) && !$0.isFavorite } == true
        checks["SourceAdmissionExportsSeparatelyFromPlaybackHistory"] = exported.sources.first?.firstIndexedAt == a.firstIndexedAt
            && exported.sources.first?.firstIndexedAt != a.lastUsed
            && ((object["sources"] as? [[String: Any]])?.first?["firstIndexedAtReferenceDate"] as? Double) == a.firstIndexedAt?.timeIntervalSinceReferenceDate
        let exactSource = manager.personalSettingsSources[0]
        checks["SourceRecoveryCodecPreservesOddReferenceDateULP"] = try JSONDecoder().decode(PersonalSettingsLocalSource.self,
            from: JSONEncoder().encode(exactSource)) == exactSource
        let second = WallpaperPlaylist(name: existing.name, createdAt: originalDate, sidebarRank: 1)
        var incoming = LibraryCollectionsPersonalSettingsImport()
        incoming.playlists = [second]
        incoming.members = [.init(playlistID: second.id, reference: ref("video:offline-scene", .steamWorkshop), position: 0, addedAt: originalDate),
            .init(playlistID: second.id, reference: ref("77", .pixabay), position: 1, addedAt: originalDate)]
        incoming.favoriteStates = [.init(reference: ref("A"), isFavorite: false)]
        incoming.locators = [.init(reference: ref("video:offline-scene", .steamWorkshop), locator: .init(path: "/offline/scene", mediaKind: .scene))]
        var prefs = PersonalSettingsPreferences(from: manager.settings)
        prefs.volume = 71; prefs.randomPlayback = true; prefs.autoSwitchEnabled = true
        let incomingImage = source("image-I", root.appendingPathComponent("offline.png").path, "Offline image", .staticImageLibrary)
        let payload = PersonalSettingsPayload(exportedAt: originalDate, preferences: prefs,
            sources: [source("A", a.path, "Imported"), incomingImage], collections: incoming)
        let profile = root.appendingPathComponent("profile.json"); try write(payload, to: profile)
        let profileBytes = try Data(contentsOf: profile)
        let unwritableRecoveryParent = root.appendingPathComponent("unwritable-recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: unwritableRecoveryParent, withIntermediateDirectories: false)
        let unwritableRecovery = makeCoordinator(unwritableRecoveryParent.appendingPathComponent("prepared.json"))
        let sourcesBeforeFailedPreparation = manager.videoLibrary.wallpapers
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: unwritableRecoveryParent.path)
        do {
            _ = try await unwritableRecovery.importPersonalSettings(from: profile)
            checks["FailedRecoveryPreparationDoesNotClaimAnImportOrMutateOwners"] = false
        } catch {
            checks["FailedRecoveryPreparationDoesNotClaimAnImportOrMutateOwners"] = unwritableRecovery.allowsEditing
                && unwritableRecovery.recoveryMessage == nil && manager.videoLibrary.wallpapers == sourcesBeforeFailedPreparation
                && !FileManager.default.fileExists(atPath: unwritableRecoveryParent.appendingPathComponent("prepared.json").path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unwritableRecoveryParent.path)
        let modeBefore = PlaybackQualityPreference.current.scene.postProcessing
        let importedShadows: SceneShadowQuality = .high
        let importedPointVolume: SceneVolumeLightingQuality = .ultra
        let importedReflections: SceneReflectionQuality = .disabled
        let importedMode: ScenePostProcessingMode = modeBefore.requestsDisplayHDR ? .ultra : .ultraDisplayHDR
        let mediaBefore = SceneMediaSourcePreference.isEnabled
        let frameRateBefore = PlaybackQualityPreference.current.animationFrameRate
        let keepsLegacyCache = PlaybackQualityPreference.current.keepsLegacySceneDecodeLimit
        let customFPS = AnimationFrameRate(rawValue: 25)!
        let sceneQuality = QualityCommandProbe(.scene), webQuality = QualityCommandProbe(.web)
        PlaybackCommandMultiplexer.shared.register(sceneQuality)
        PlaybackCommandMultiplexer.shared.register(webQuality)
        var completePreferences = prefs
        completePreferences.sceneHDRDisplayEnabled = importedMode.requestsDisplayHDR
        completePreferences.sceneShadowQuality = importedShadows.rawValue
        completePreferences.scenePointVolumeQuality = importedPointVolume.rawValue
        completePreferences.sceneReflectionQuality = importedReflections.rawValue
        let importedTextureQuality = SceneTextureQuality.automatic
        completePreferences.sceneTextureQuality = importedTextureQuality.rawValue
        let importedAntiAliasing = SceneAntiAliasingMode.msaa4
        completePreferences.sceneAntiAliasingMode = importedAntiAliasing.rawValue
        completePreferences.sceneMediaInfoEnabled = !mediaBefore
        completePreferences.playbackPerformanceProfile = frameRateBefore == .standard ? 30 : 60
        completePreferences.webFrameRateMode = WebFrameRateMode.followAnimationFrameRate.rawValue
        let completeProfile = root.appendingPathComponent("all-portable-preferences.json")
        let discardsBefore = manager.deferredQualityDiscards
        try write(.init(exportedAt: originalDate, preferences: completePreferences, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["ExternalPortablePreferencesApplyThroughTheirOriginalOwnersWithoutPlayback"] = PlaybackQualityPreference.current.scene.postProcessing == importedMode
            && PlaybackQualityPreference.current.scene.shadows == importedShadows
            && PlaybackQualityPreference.current.scene.volumeLighting == importedPointVolume
            && PlaybackQualityPreference.current.scene.reflections == importedReflections
            && PlaybackQualityPreference.current.scene.textures == importedTextureQuality
            && PlaybackQualityPreference.current.scene.antiAliasing == importedAntiAliasing
            && SceneMediaSourcePreference.isEnabled == !mediaBefore
            && PlaybackQualityPreference.current.animationFrameRate.rawValue == completePreferences.playbackPerformanceProfile
            && Array(sceneQuality.commands.suffix(2)) == [.setAnimationFrameRate(PlaybackQualityPreference.current.animationFrameRate), .setSceneRenderQuality(.init(postProcessing: importedMode, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing))]
            && webQuality.commands.last == .setWebFrameRateSuggestion(PlaybackQualityPreference.current.animationFrameRate.rawValue)
            && manager.recentWrites == 0 && manager.deferredQualityDiscards == discardsBefore + 1
        let portableBackup = root.appendingPathComponent("all-portable-backup.json")
        _ = try await coordinator.exportPersonalSettings(to: portableBackup)
        let portableExport = try LibraryPersonalSettings.decode(Data(contentsOf: portableBackup)).preferences
        checks["ExternalPortablePreferencesAreIncludedInTheOriginalProfileExport"] = portableExport.sceneHDRDisplayEnabled == importedMode.requestsDisplayHDR
            && portableExport.scenePostProcessingMode == importedMode.rawValue && portableExport.sceneShadowQuality == importedShadows.rawValue
            && portableExport.scenePointVolumeQuality == importedPointVolume.rawValue
            && portableExport.sceneReflectionQuality == importedReflections.rawValue
            && portableExport.sceneTextureQuality == importedTextureQuality.rawValue
            && portableExport.sceneAntiAliasingMode == importedAntiAliasing.rawValue
            && portableExport.sceneMediaInfoEnabled == !mediaBefore && portableExport.playbackPerformanceProfile == PlaybackQualityPreference.current.animationFrameRate.rawValue
            && portableExport.animationFramesPerSecond == PlaybackQualityPreference.current.animationFrameRate.rawValue
            && portableExport.webFrameRateMode == WebFrameRateMode.followAnimationFrameRate.rawValue
        var precedence = prefs
        precedence.animationFramesPerSecond = customFPS.rawValue
        precedence.playbackPerformanceProfile = completePreferences.playbackPerformanceProfile
        precedence.scenePostProcessingMode = modeBefore.rawValue
        precedence.sceneHDRDisplayEnabled = importedMode.requestsDisplayHDR
        try write(.init(exportedAt: originalDate, preferences: precedence, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] = PlaybackQualityPreference.current
            == .init(animationFrameRate: customFPS, webFrameRateMode: .followAnimationFrameRate, scene: .init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing), keepsLegacySceneDecodeLimit: keepsLegacyCache)
            && Array(sceneQuality.commands.suffix(2)) == [.setAnimationFrameRate(customFPS), .setSceneRenderQuality(.init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing))]
            && webQuality.commands.last == .setWebFrameRateSuggestion(customFPS.rawValue)
        checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] =
            checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] == true
                && manager.deferredQualityDiscards == discardsBefore + 1
        let sceneCount = sceneQuality.commands.count, webCount = webQuality.commands.count
        precedence.animationFramesPerSecond = 9
        precedence.webFrameRateMode = "futureMode"
        precedence.scenePostProcessingMode = "futureDisplayMode"
        precedence.sceneShadowQuality = "futureShadowMode"
        precedence.scenePointVolumeQuality = "futureVolumeMode"
        precedence.sceneReflectionQuality = "futureReflectionsMode"
        precedence.sceneTextureQuality = "futureTextureMode"
        precedence.sceneAntiAliasingMode = "futureAntialiasing"
        try write(.init(exportedAt: originalDate, preferences: precedence, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["UnsupportedExplicitFrameRateDoesNotFallBackToLegacy"] = PlaybackQualityPreference.current
            == .init(animationFrameRate: customFPS, webFrameRateMode: .followAnimationFrameRate, scene: .init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing), keepsLegacySceneDecodeLimit: keepsLegacyCache)
            && sceneQuality.commands.count == sceneCount && webQuality.commands.count == webCount
        let result = try await coordinator.importPersonalSettings(from: profile)
        checks["CurrentPartialProfilesLeaveUnselectedExternalPreferencesWithTheirOwners"] = PlaybackQualityPreference.current.scene.postProcessing == modeBefore
            && PlaybackQualityPreference.current.scene.shadows == importedShadows
            && PlaybackQualityPreference.current.scene.volumeLighting == importedPointVolume
            && PlaybackQualityPreference.current.scene.reflections == importedReflections
            && PlaybackQualityPreference.current.scene.textures == importedTextureQuality
            && PlaybackQualityPreference.current.scene.antiAliasing == importedAntiAliasing
            && SceneMediaSourcePreference.isEnabled == !mediaBefore && PlaybackQualityPreference.current.animationFrameRate == customFPS
            && PlaybackQualityPreference.current.webFrameRateMode == .followAnimationFrameRate
        var legacyVolumePreferences = PersonalSettingsPreferences(from: manager.settings)
        legacyVolumePreferences.scenePointVolumeQuality = "enabled"
        var expectedLegacyVolume = PlaybackQualityPreference.current
        expectedLegacyVolume.scene.volumeLighting = .enabled
        let sceneCountBeforeLegacyVolume = sceneQuality.commands.count
        let webCountBeforeLegacyVolume = webQuality.commands.count
        try write(.init(exportedAt: originalDate, preferences: legacyVolumePreferences, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["LegacyPortableVolumeValueSelectsHighThroughItsOriginalOwner"] = PlaybackQualityPreference.current == expectedLegacyVolume
            && sceneQuality.commands.count == sceneCountBeforeLegacyVolume + 1
            && sceneQuality.commands.last == .setSceneRenderQuality(expectedLegacyVolume.scene)
            && webQuality.commands.count == webCountBeforeLegacyVolume
        let sceneCountBeforeFixedWeb = sceneQuality.commands.count
        let webCountBeforeFixedWeb = webQuality.commands.count
        var fixedWeb = PersonalSettingsPreferences(from: manager.settings)
        fixedWeb.webFrameRateMode = "fixed:17"
        try write(.init(exportedAt: originalDate, preferences: fixedWeb, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        _ = try await coordinator.exportPersonalSettings(to: portableBackup)
        let fixedWebExport = try LibraryPersonalSettings.decode(Data(contentsOf: portableBackup)).preferences
        checks["FixedWebFPSRoundTripsThroughTheOriginalPortableOwner"] = fixedWebExport.webFrameRateMode == "fixed:17"
            && PlaybackQualityPreference.current.webFrameRateSuggestion == 17
            && PlaybackQualityPreference.current.animationFrameRate == customFPS
            && sceneQuality.commands.count == sceneCountBeforeFixedWeb
            && Array(webQuality.commands.dropFirst(webCountBeforeFixedWeb)) == [.setWebFrameRateSuggestion(17)]
        fixedWeb.webFrameRateMode = "fixed:121"
        try write(.init(exportedAt: originalDate, preferences: fixedWeb, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["AnOutOfRangeImportedWebFPSKeepsTheCurrentValue"] = PlaybackQualityPreference.current.webFrameRateSuggestion == 17
            && webQuality.commands.count == webCountBeforeFixedWeb + 1
        checks["SameNameDifferentUUIDAndMixedOfflineMembersSurvive"] = controller.snapshot.playlists.count == 2
            && controller.snapshot.members.filter { $0.playlistID == second.id }.map(\.reference) == [ref("video:offline-scene", .steamWorkshop), ref("77", .pixabay)]
        checks["ExplicitFalseOnlyClearsItsCanonicalFavorite"] = !controller.snapshot.favorites.contains { $0.reference == ref("A") }
            && controller.snapshot.favorites.contains { $0.reference == ref("keep") }
        checks["OriginalSourcePersistenceReceivesMetadataNotRetiredRelationships"] = try WallpaperIndexStore.shared.loadWallpapers().first?.title == "Imported"
            && manager.videoLibrary.wallpapers[0].isFavorite && manager.videoLibrary.wallpapers[0].tags == ["retired"] && manager.videoLibrary.wallpapers[0].lastUsed == originalDate
            && manager.videoLibrary.wallpapers[0].duration == 50
        checks["MissingProfileAdmissionDoesNotClearKnownSourceTime"] = try manager.videoLibrary.wallpapers[0].firstIndexedAt == a.firstIndexedAt
            && WallpaperIndexStore.shared.loadWallpapers().first?.firstIndexedAt == a.firstIndexedAt
        let writtenImages = try JSONDecoder().decode([SILWallpaper].self, from: Data(contentsOf: imageURL))
        checks["OfflineImageRestoresWithoutMediaProbeOrPlaybackHistory"] = writtenImages.first?.id == "image-I"
            && writtenImages.first?.pixelWidth == nil && writtenImages.first?.fileSize == nil && writtenImages.first?.lastUsed == .distantPast
            && controller.snapshot.recent == history && manager.recentWrites == 0 && manager.timerRefreshes == 0
        let afterProfileBytes = try Data(contentsOf: profile)
        checks["ImportCompletesAllOwnersBeforeSummaryAndNeverRewritesBackup"] = result.createdWallpaperCount == 1 && result.mergedWallpaperCount == 1
            && result.missingPathCount == 3 && manager.settings.volume == 71 && manager.settings.previousWallpaperHotkey == .f3
            && coordinator.allowsEditing && !FileManager.default.fileExists(atPath: recoveryURL.path)
            && afterProfileBytes == profileBytes
        let count = manager.videoLibrary.wallpapers.count
        _ = try await coordinator.importPersonalSettings(from: profile)
        checks["RepeatedSchemaEightImportDoesNotDuplicateSourcePlaylistOrMembers"] = manager.videoLibrary.wallpapers.count == count
            && images.wallpapers.count == 1 && controller.snapshot.playlists.count == 2 && controller.snapshot.members.count == 3
        let beforeUnknown = manager.videoLibrary.wallpapers
        let future = root.appendingPathComponent("future.json")
        let futureBytes = Data("{\"schemaVersion\":99,\"unreadableFuture\":\"retained\"}".utf8); try futureBytes.write(to: future)
        do { _ = try await coordinator.importPersonalSettings(from: future); checks["FutureSchemaRejectedBeforeAnyOwnerWrite"] = false }
        catch PersonalSettingsError.unsupportedSchema(99) {
            let afterFutureBytes = try Data(contentsOf: future)
            checks["FutureSchemaRejectedBeforeAnyOwnerWrite"] = manager.videoLibrary.wallpapers == beforeUnknown
                && afterFutureBytes == futureBytes && !FileManager.default.fileExists(atPath: recoveryURL.path)
        }
        manager.videoLibrary.didFinishInitialIndexLoad = false
        do { _ = try await coordinator.importPersonalSettings(from: root.appendingPathComponent("does-not-exist")); checks["PendingCurrentIndexDeniesBeforeReadingProfile"] = false }
        catch PersonalSettingsError.indexLoading { checks["PendingCurrentIndexDeniesBeforeReadingProfile"] = true }
        manager.videoLibrary.didFinishInitialIndexLoad = true

        // Real original IndexStore fails; the source array is not published and
        // the prepared recovery remains retryable, with no fallback fake commit.
        var changed = payload.sources; changed[0] = source("A", a.path, "After failure")
        let failingPayload = PersonalSettingsPayload(exportedAt: originalDate, preferences: prefs, sources: changed, collections: incoming)
        try write(failingPayload, to: profile)
        try WallpaperIndexStore.shared.profileQueryOnly(true)
        do { _ = try await coordinator.importPersonalSettings(from: profile); checks["RealVideoWriteFailureLeavesOldMemoryAndRecovery"] = false }
        catch { checks["RealVideoWriteFailureLeavesOldMemoryAndRecovery"] = manager.videoLibrary.wallpapers[0].title == "Imported"
            && FileManager.default.fileExists(atPath: recoveryURL.path) && !coordinator.allowsEditing }
        try WallpaperIndexStore.shared.profileQueryOnly(false)
        _ = try await coordinator.resumeIfNeeded()
        checks["RealVideoFailureResumesThroughOriginalOwner"] = manager.videoLibrary.wallpapers[0].title == "After failure" && coordinator.allowsEditing
            && manager.videoLibrary.wallpapers[0].firstIndexedAt == a.firstIndexedAt

        // The original image writer fails at its real filesystem leaf, after
        // Video committed. Recreate the path and restart the App coordinator.
        try FileManager.default.removeItem(at: imageURL); try FileManager.default.createDirectory(at: imageURL, withIntermediateDirectories: false)
        changed[0] = source("A", a.path, "Before image recovery")
        try write(.init(exportedAt: originalDate, preferences: prefs, sources: changed, collections: incoming), to: profile)
        do { _ = try await coordinator.importPersonalSettings(from: profile); checks["RealImageWriteFailureRetainsPreviousOwnerAndStage"] = false }
        catch { checks["RealImageWriteFailureRetainsPreviousOwnerAndStage"] = manager.videoLibrary.wallpapers[0].title == "Before image recovery"
            && !coordinator.allowsEditing && FileManager.default.fileExists(atPath: recoveryURL.path) }
        try FileManager.default.removeItem(at: imageURL)
        // Emulate durable Video commit followed by a crash before its stage
        // acknowledgement. A new source owner loads the real SQLite value,
        // then recovery retries the exact before/target admission precondition.
        try stage(recoveryURL, 0)
        manager.videoLibrary.initialIndexInternalPublication = true
        manager.videoLibrary.wallpapers = try WallpaperIndexStore.shared.loadWallpapers()
        manager.videoLibrary.initialIndexInternalPublication = false
        let restarted = makeCoordinator(recoveryURL)
        checks["StartupPendingRecoveryBlocksNewEditing"] = !restarted.allowsEditing
        _ = try await restarted.resumeIfNeeded()
        checks["RestartResumesHalfImportAndPreservesRelationshipHistory"] = restarted.allowsEditing
            && controller.snapshot.recent == history && images.wallpapers.count == 1
        checks["SQLiteReloadAndPreAckStageReplayKeepOddSourceTimeULP"] = try manager.videoLibrary.wallpapers[0].firstIndexedAt == a.firstIndexedAt
            && WallpaperIndexStore.shared.loadWallpapers()[0].firstIndexedAt == a.firstIndexedAt

        let beforeFailedRelationship = controller.snapshot.organizationState
        try sql(storeURL, "CREATE TRIGGER reject_profile BEFORE INSERT ON playlists BEGIN SELECT RAISE(ABORT,'profile fixture');END;")
        changed[0] = source("A", a.path, "Before relationship recovery")
        try write(.init(exportedAt: originalDate, preferences: prefs, sources: changed, collections: incoming), to: profile)
        do { _ = try await restarted.importPersonalSettings(from: profile); checks["RealRelationshipFailureRetainsRecoveryAfterSourceCommit"] = false }
        catch { checks["RealRelationshipFailureRetainsRecoveryAfterSourceCommit"] = manager.videoLibrary.wallpapers[0].title == "Before relationship recovery"
            && controller.snapshot.organizationState == beforeFailedRelationship && !restarted.allowsEditing }
        try sql(storeURL, "DROP TRIGGER reject_profile")
        _ = try await restarted.resumeIfNeeded()
        checks["RealRelationshipFailureResumesWithoutSourceDuplication"] = restarted.allowsEditing
            && manager.videoLibrary.wallpapers.count == 1 && images.wallpapers.count == 1 && controller.snapshot.members.count == 3

        // A failed preference acknowledgement happens after a real SQLite
        // commit; emulate a crash before that commit's stage record persisted.
        manager.defaults.failSynchronization = true
        var newPrefs = prefs; newPrefs.volume = 23
        try write(.init(exportedAt: originalDate, preferences: newPrefs, sources: changed, collections: incoming), to: profile)
        do { _ = try await restarted.importPersonalSettings(from: profile); checks["PreferenceDurabilityFailureDoesNotReportSuccess"] = false }
        catch { checks["PreferenceDurabilityFailureDoesNotReportSuccess"] = manager.settings.volume == 71 && !restarted.allowsEditing }
        manager.defaults.failSynchronization = false
        try stage(recoveryURL, 2)
        let laterMetadata = controller.snapshot.playlists.first { $0.id == second.id }!.metadata
        var laterReplacement = laterMetadata; laterReplacement.name = "Later edit"
        _ = try await controller.perform(.editPlaylistMetadata(id: second.id, expected: laterMetadata,
            replacement: laterReplacement, coverAsset: nil, at: Date()))
        _ = try await restarted.resumeIfNeeded()
        checks["CommittedCommandMarkerPreservesLaterOrganizationEditsOnReplay"] = controller.snapshot.playlists.contains { $0.id == second.id && $0.name == "Later edit" }
            && manager.settings.volume == 23 && restarted.allowsEditing

        // Conflict evidence remains byte-for-byte, never rolling back a later
        // title or preferences edit merely to finish an old command.
        manager.defaults.failSynchronization = true
        newPrefs.volume = 35
        try write(.init(exportedAt: originalDate, preferences: newPrefs, sources: changed, collections: incoming), to: profile)
        do { _ = try await restarted.importPersonalSettings(from: profile) } catch {}
        manager.defaults.failSynchronization = false
        let recoveryBytes = try Data(contentsOf: recoveryURL)
        manager.settings.volume = 88
        do { _ = try await restarted.resumeIfNeeded(); checks["LaterPreferencesEditRejectsResumeWithoutOverwrite"] = false }
        catch PersonalSettingsError.preferencesChanged {
            let afterRecoveryBytes = try Data(contentsOf: recoveryURL)
            checks["LaterPreferencesEditRejectsResumeWithoutOverwrite"] = manager.settings.volume == 88 && afterRecoveryBytes == recoveryBytes
        }
        restarted.cancelForReset()
        try await controller.reset()
        try restarted.clearRecoveryAfterReset()
        checks["ResetEpochRetiresOldRecoveryWithoutReimport"] = restarted.allowsEditing
            && !FileManager.default.fileExists(atPath: recoveryURL.path) && controller.snapshot.playlists.isEmpty

        // Current recovery owns complete per-owner snapshots. A missing field
        // is corruption, not permission to borrow a later local preference.
        do {
            let originalSettings = manager.settings
            defer { manager.settings = originalSettings; manager.defaults.failSynchronization = false }
            let journalURL = root.appendingPathComponent("background-recovery.json")
            let inputURL = root.appendingPathComponent("background-profile.json")
            manager.settings.libraryBackgroundStyle = .macOSNative
            let beforeStyleEdit = PersonalSettingsPreferences(from: manager.settings)
            let importer = makeCoordinator(journalURL)
            var target = beforeStyleEdit; target.volume = 25
            try write(.init(exportedAt: originalDate, preferences: target, sources: [], collections: .init()), to: inputURL)
            manager.defaults.failSynchronization = true
            do { _ = try await importer.importPersonalSettings(from: inputURL) } catch {}
            manager.defaults.failSynchronization = false
            let intact = try Data(contentsOf: journalURL)
            var object = try JSONSerialization.jsonObject(with: intact) as! [String: Any]
            var plan = object["plan"] as! [String: Any]
            for key in ["beforePreferences", "targetPreferences"] {
                var preferences = plan[key] as! [String: Any]
                preferences.removeValue(forKey: "libraryBackgroundStyle")
                preferences.removeValue(forKey: "libraryCardClickAction")
                plan[key] = preferences
            }
            object["plan"] = plan
            let incomplete = try JSONSerialization.data(withJSONObject: object)
            try incomplete.write(to: journalURL)
            let incompleteOwner = makeCoordinator(journalURL)
            do { _ = try await incompleteOwner.resumeIfNeeded(); checks["IncompleteCurrentJournalCannotBorrowMissingFields"] = false }
            catch PersonalSettingsError.preferencesChanged {
                checks["IncompleteCurrentJournalCannotBorrowMissingFields"] = try Data(contentsOf: journalURL) == incomplete
                    && manager.settings.volume == originalSettings.volume && !incompleteOwner.allowsEditing
            }
            try intact.write(to: journalURL)
            manager.settings.libraryBackgroundStyle = .listCoverTint
            let explicitOwner = makeCoordinator(journalURL)
            do { _ = try await explicitOwner.resumeIfNeeded(); checks["ExplicitJournalRejectsLaterBackgroundEditWithoutChangingRecovery"] = false }
            catch PersonalSettingsError.preferencesChanged {
                checks["ExplicitJournalRejectsLaterBackgroundEditWithoutChangingRecovery"] = try Data(contentsOf: journalURL) == intact
                    && manager.settings.volume == originalSettings.volume && !explicitOwner.allowsEditing
            }
            do { try manager.applyPersonalSettingsPreferences(expected: beforeStyleEdit, target: target); checks["DirectPreferenceOwnerAlsoRejectsExplicitLaterBackgroundEdit"] = false }
            catch PersonalSettingsError.preferencesChanged { checks["DirectPreferenceOwnerAlsoRejectsExplicitLaterBackgroundEdit"] = manager.settings.libraryBackgroundStyle == .listCoverTint }
            manager.settings.libraryBackgroundStyle = .macOSNative
            _ = try await explicitOwner.resumeIfNeeded()
            checks["CurrentJournalResumesAfterItsExactBackgroundChoiceIsRestored"] = explicitOwner.allowsEditing
                && manager.settings.libraryBackgroundStyle == .macOSNative && manager.settings.volume == 25
        }

        let fresh = makeCoordinator(recoveryURL)
        do {
            let journalURL = root.appendingPathComponent("legacy-hdr-recovery.json")
            let inputURL = root.appendingPathComponent("legacy-hdr-profile.json")
            let originalSettings = manager.settings, originalQuality = PlaybackQualityPreference.current
            defer { manager.settings = originalSettings; originalQuality.write(to: .standard) }
            UserDefaults.standard.removeObject(forKey: "sceneHDRDisplayEnabled")
            UserDefaults.standard.set([
                "animationFramesPerSecond": originalQuality.animationFrameRate.rawValue,
                "webFrameRateMode": originalQuality.webFrameRateMode.rawValue,
            ], forKey: PlaybackQualityPreference.userDefaultsKey)
            var preferences = PersonalSettingsPreferences(from: manager.settings)
            preferences.volume = 17
            try write(.init(exportedAt: originalDate, preferences: preferences, sources: [], collections: .init()), to: inputURL)
            manager.defaults.failSynchronization = true
            do { _ = try await makeCoordinator(journalURL).importPersonalSettings(from: inputURL) } catch {}
            manager.defaults.failSynchronization = false
            var journal = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as! [String: Any]
            var plan = journal["plan"] as! [String: Any]
            for key in ["beforePreferences", "targetPreferences"] {
                var snapshot = plan[key] as! [String: Any]
                snapshot.removeValue(forKey: "scenePostProcessingMode")
                snapshot.removeValue(forKey: "sceneShadowQuality")
                snapshot.removeValue(forKey: "scenePointVolumeQuality")
                snapshot.removeValue(forKey: "sceneReflectionQuality")
                snapshot.removeValue(forKey: "sceneTextureQuality")
                snapshot.removeValue(forKey: "sceneAntiAliasingMode")
                snapshot["sceneHDRDisplayEnabled"] = true
                plan[key] = snapshot
            }
            journal["plan"] = plan
            try JSONSerialization.data(withJSONObject: journal).write(to: journalURL)
            let restarted = makeCoordinator(journalURL)
            _ = try await restarted.resumeIfNeeded()
            checks["LegacyNoOpHDRSnapshotResumesWithoutRequestingDisplayHDR"] = restarted.allowsEditing
                && manager.settings.volume == 17 && PlaybackQualityPreference.current.scene.postProcessing == .ultra
        }
        var retainedRelations = incoming
        retainedRelations.playlists.insert(existing, at: 0)
        retainedRelations.members.insert(.init(playlistID: existing.id, reference: ref("A"), position: 0, addedAt: originalDate), at: 0)
        let retainedProfile = root.appendingPathComponent("retained-current-relations.json")
        try write(.init(exportedAt: originalDate, preferences: .init(from: manager.settings), sources: [], collections: retainedRelations), to: retainedProfile)
        _ = try await fresh.importPersonalSettings(from: retainedProfile)
        let firstIDs = controller.snapshot.playlists.map(\.id)
        _ = try await fresh.importPersonalSettings(from: retainedProfile)
        checks["RepeatedCurrentRelationImportPreservesUUIDsAndMemberCount"] = controller.snapshot.playlists.map(\.id) == firstIDs
            && controller.snapshot.members.count == 3
        let nfc = source("é", "/opaque/NFC.mp4", "First"), nfd = source("é", "/opaque/NFD.mp4", "Second")
        let emptyCollections = LibraryCollectionsPersonalSettingsImport()
        let opaquePlan = try LibraryPersonalSettings.plan(
            .init(exportedAt: originalDate, preferences: prefs, sources: [nfc, nfd], collections: emptyCollections),
            sources: [], beforePreferences: prefs, targetPreferences: prefs, state: controller.snapshot,
            normalizedPaths: [:], missingPathCount: 2)
        checks["OpaqueNFCAndNFDSourceIDsRemainDistinct"] = opaquePlan.sourcePatches.count == 2
            && opaquePlan.sourcePatches[0].target.reference != opaquePlan.sourcePatches[1].target.reference
            && opaquePlan.sourcePatches.allSatisfy { $0.before == nil }
        do {
            _ = try LibraryPersonalSettings.plan(.init(exportedAt: originalDate, preferences: prefs,
                sources: [nfc, source("é", "/different.mp4", "Conflict")], collections: emptyCollections),
                sources: [], beforePreferences: prefs, targetPreferences: prefs, state: controller.snapshot,
                normalizedPaths: [:], missingPathCount: 0)
            checks["ConflictingSourceDeclarationsRejectBeforeOwnerApplication"] = false
        } catch { checks["ConflictingSourceDeclarationsRejectBeforeOwnerApplication"] = true }

        let alias = WallpaperReferenceAlias(alias: ref("alias", .steamWorkshop), canonical: ref("canonical", .pixabay), proof: .publishedDownload)
        _ = try await controller.perform(.linkAlias(alias, Date()))
        var conflicting = LibraryCollectionsPersonalSettingsImport()
        conflicting.aliases = [.init(alias: alias.canonical, canonical: ref("redirect", .steamWorkshop), proof: .restoredSourceRecord)]
        try write(.init(exportedAt: originalDate, preferences: prefs, sources: [source("A", a.path, "Must not apply")],
                        collections: conflicting), to: profile)
        let beforeInvalidAlias = manager.videoLibrary.wallpapers
        do { _ = try await fresh.importPersonalSettings(from: profile); checks["OldBackupCannotRedirectEstablishedAliasBeforeSourceWrites"] = false }
        catch { checks["OldBackupCannotRedirectEstablishedAliasBeforeSourceWrites"] = manager.videoLibrary.wallpapers == beforeInvalidAlias
            && !FileManager.default.fileExists(atPath: recoveryURL.path) }

        // Exercise the original bounded save owner with an old request in
        // flight and a second stale pending slot, then a synchronous import.
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        WallpaperIndexStore.shared.profileHold(entered: entered, release: release)
        precondition(entered.wait(timeout: .now() + 3) == .success)
        manager.videoLibrary.saveWallpapers()
        manager.videoLibrary.wallpaperIndexSaveRevision &+= 1
        manager.videoLibrary.pendingWallpaperIndexSave = .init(wallpapers: [a], revision: manager.videoLibrary.wallpaperIndexSaveRevision, epoch: manager.videoLibrary.wallpaperIndexSaveEpoch)
        DispatchQueue.global().async { release.signal() }
        let before = manager.personalSettingsSources[0]
        try manager.applyPersonalSettingsSources([.init(before: before, target: source("A", a.path, "After old completions"))])
        try await Task.sleep(nanoseconds: 80_000_000)
        checks["OldAsyncCompletionCannotResubmitStaleSnapshotAfterImport"] = try WallpaperIndexStore.shared.loadWallpapers()[0].title == "After old completions"
            && manager.videoLibrary.pendingWallpaperIndexSave == nil && manager.videoLibrary.wallpaperIndexSaveInFlight == nil
            && manager.recentWrites == 0 && manager.timerRefreshes == 0

        // Profiles supply source metadata, never a new admission event. A
        // restored unknown remains unknown; explicit metadata can fill it once.
        let unknown = source("restored-unknown", "/offline/restored-unknown.mp4", "Unknown")
        let dated = source("restored-dated", "/offline/restored-dated.mp4", "Dated", firstIndexedAt: Date(timeIntervalSince1970: 80.375))
        let currentPreferences = PersonalSettingsPreferences(from: manager.settings)
        let sourceOnly = root.appendingPathComponent("source-times.json")
        try write(.init(exportedAt: originalDate, preferences: currentPreferences,
            sources: [unknown, dated, source("A", a.path, "After old completions", firstIndexedAt: Date(timeIntervalSince1970: 999))],
            collections: .init()), to: sourceOnly)
        _ = try await fresh.importPersonalSettings(from: sourceOnly)
        checks["RestoredSourcesKeepProvidedOrUnknownAdmissionWithoutUsingNow"] = manager.videoLibrary.wallpapers.first { $0.id == unknown.reference.sourceID }?.firstIndexedAt == nil
            && manager.videoLibrary.wallpapers.first { $0.id == dated.reference.sourceID }?.firstIndexedAt == dated.firstIndexedAt
            && manager.videoLibrary.wallpapers.first { $0.id == "A" }?.firstIndexedAt == a.firstIndexedAt
        let filled = source(unknown.reference.sourceID, unknown.path, unknown.title, firstIndexedAt: Date(timeIntervalSince1970: 70))
        try write(.init(exportedAt: originalDate, preferences: currentPreferences,
            sources: [filled, source(dated.reference.sourceID, dated.path, dated.title)], collections: .init()), to: sourceOnly)
        _ = try await fresh.importPersonalSettings(from: sourceOnly)
        _ = try await fresh.importPersonalSettings(from: sourceOnly)
        let persistedTimes = try WallpaperIndexStore.shared.loadWallpapers()
        checks["ExplicitProfileAdmissionFillsUnknownOnceAndPersistsIdempotently"] = persistedTimes.first { $0.id == filled.reference.sourceID }?.firstIndexedAt == filled.firstIndexedAt
            && persistedTimes.first { $0.id == dated.reference.sourceID }?.firstIndexedAt == dated.firstIndexedAt
            && persistedTimes.count == 3
        let staleBefore = manager.personalSettingsSources.first { $0.reference == filled.reference }!
        let staleTarget = source(filled.reference.sourceID, filled.path, "Stale pending metadata", firstIndexedAt: filled.firstIndexedAt)
        let laterIndex = manager.videoLibrary.wallpapers.firstIndex { $0.id == filled.reference.sourceID }!
        manager.videoLibrary.initialIndexInternalPublication = true
        manager.videoLibrary.wallpapers[laterIndex].firstIndexedAt = Date(timeIntervalSince1970: 71)
        manager.videoLibrary.initialIndexInternalPublication = false
        try manager.videoLibrary.persistWallpaperIndexNow(manager.videoLibrary.wallpapers)
        let laterTimes = try WallpaperIndexStore.shared.loadWallpapers()
        do {
            try manager.applyPersonalSettingsSources([.init(before: staleBefore, target: staleTarget)])
            checks["LaterSourceTimeEditRejectsStaleProfilePatchWithoutOverwrite"] = false
        } catch PersonalSettingsError.sourceChanged {
            checks["LaterSourceTimeEditRejectsStaleProfilePatchWithoutOverwrite"] = try WallpaperIndexStore.shared.loadWallpapers() == laterTimes
                && manager.videoLibrary.wallpapers[laterIndex].title == filled.title
        }

        let beforeDeferredVideo = try WallpaperIndexStore.shared.loadWallpapers()
        let beforeDeferredImages = try Data(contentsOf: imageURL)
        try Data("broken-recovery".utf8).write(to: recoveryURL)
        let broken = makeCoordinator(recoveryURL)
        do { _ = try await broken.resumeIfNeeded(); checks["CorruptRecoveryNeverBecomesFakeEmptySuccess"] = false }
        catch { checks["CorruptRecoveryNeverBecomesFakeEmptySuccess"] = !broken.allowsEditing
            && (try? Data(contentsOf: recoveryURL)) == Data("broken-recovery".utf8) }
        let deferredVideo = try WallpaperIndexStore.shared.loadWallpapers()
        let deferredImages = try Data(contentsOf: imageURL)
        checks["FailedRecoveryKeepsOfflineSources"] = manager.videoLibrary.wallpapers == beforeDeferredVideo
            && deferredVideo == beforeDeferredVideo && deferredImages == beforeDeferredImages
            && images.wallpapers.count == 1
        try FileManager.default.removeItem(at: recoveryURL)
        _ = try await broken.resumeIfNeeded()
        checks["RecoveryCompletionLeavesOfflineSourcesAndIdentityIntact"] = try manager.videoLibrary.wallpapers == beforeDeferredVideo
            && WallpaperIndexStore.shared.loadWallpapers() == beforeDeferredVideo
            && Data(contentsOf: imageURL) == beforeDeferredImages && images.wallpapers.count == 1
        checks["RecoveryPreservesRelationships"] = controller.snapshot.playlists.map(\.id) == firstIDs
            && controller.snapshot.members.count == 3

        // Hold the actual relationship database while import awaits its FIFO
        // turn. Reset revokes the same command before it may apply preferences.
        let latePlaylist = WallpaperPlaylist(name: "Must be reset", sidebarRank: 0)
        var lateCollections = LibraryCollectionsPersonalSettingsImport()
        lateCollections.playlists = [latePlaylist]
        var latePreferences = PersonalSettingsPreferences(from: manager.settings); latePreferences.volume = 12
        try write(.init(exportedAt: originalDate, preferences: latePreferences,
            sources: [source("late", "/offline/late.mp4", "Late import")], collections: lateCollections), to: profile)
        let cancellation = makeCoordinator(recoveryURL)
        let oldVolume = manager.settings.volume
        var lock: OpaquePointer?
        precondition(sqlite3_open(storeURL.path, &lock) == SQLITE_OK)
        precondition(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        let importing = Task { try await cancellation.importPersonalSettings(from: profile) }
        for _ in 0..<100 {
            if let data = try? Data(contentsOf: recoveryURL),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["stage"] as? Int == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        cancellation.cancelForReset()
        let resetting = Task { try await controller.reset {
            manager.videoLibrary.initialIndexInternalPublication = true
            manager.videoLibrary.wallpapers = []; manager.videoLibrary.initialIndexInternalPublication = false
            images.wallpapers = []
            try? manager.videoLibrary.persistWallpaperIndexNow([])
            try? images.persistWallpaperMetadata([])
        } }
        await Task.yield()
        precondition(sqlite3_exec(lock, "COMMIT", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(lock)
        try await resetting.value
        do { _ = try await importing.value; checks["ResetRevokesImportAwaitingRealRelationshipTransaction"] = false }
        catch UserCollectionsError.staleResetEpoch {
            checks["ResetRevokesImportAwaitingRealRelationshipTransaction"] = manager.videoLibrary.wallpapers.isEmpty && images.wallpapers.isEmpty
                && controller.snapshot.playlists.isEmpty && manager.settings.volume == oldVolume
        }
        try cancellation.clearRecoveryAfterReset()
        checks["ResetCleanupDoesNotResumeCurrentPartialProfileOrRetainPendingMarker"] = cancellation.allowsEditing
            && !FileManager.default.fileExists(atPath: recoveryURL.path)

        try write(.init(exportedAt: originalDate, preferences: latePreferences,
            sources: [source("termination", "/offline/termination.mp4", "Interrupted by exit")], collections: lateCollections), to: profile)
        let termination = makeCoordinator(recoveryURL)
        var exitLock: OpaquePointer?
        precondition(sqlite3_open(storeURL.path, &exitLock) == SQLITE_OK)
        precondition(sqlite3_exec(exitLock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        let atExit = Task { try await termination.importPersonalSettings(from: profile) }
        for _ in 0..<100 {
            if let data = try? Data(contentsOf: recoveryURL),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["stage"] as? Int == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        termination.prepareForTermination()
        precondition(sqlite3_exec(exitLock, "COMMIT", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(exitLock)
        _ = await controller.flush()
        do { _ = try await atExit.value; checks["TerminationRevokesLatePreferencesButKeepsRecoveryBarrier"] = false }
        catch UserCollectionsError.staleResetEpoch {
            checks["TerminationRevokesLatePreferencesButKeepsRecoveryBarrier"] = manager.settings.volume == oldVolume
                && FileManager.default.fileExists(atPath: recoveryURL.path)
        }
        let nextLaunch = makeCoordinator(recoveryURL)
        _ = try await nextLaunch.resumeIfNeeded()
        checks["NextLaunchCanResumeSameEpochImportAfterTermination"] = nextLaunch.allowsEditing
            && manager.settings.volume == 12 && controller.snapshot.playlists.contains { $0.id == latePlaylist.id }
        try await runPlaylistMetadataChecks(root: root, manager: manager, images: images, checks: &checks)
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
    }
}
