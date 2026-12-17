import Foundation

nonisolated struct PersonalSettingsExportSummary: Sendable {
    let wallpaperCount: Int
    let tagCount: Int
}

nonisolated struct PersonalSettingsImportSummary: Codable, Equatable, Sendable {
    let mergedWallpaperCount: Int
    let createdWallpaperCount: Int
    let missingPathCount: Int
    let tagCount: Int
}

nonisolated enum PersonalSettingsError: Error, LocalizedError, Equatable {
    case unsupportedSchema(Int)
    case invalidPayload(String)
    case importInProgress
    case recoveryRequired(String)
    case sourceChanged
    case preferencesChanged
    case indexLoading

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version): return String(localized: "Personal settings version \(version) isn’t supported; use a file exported by the current version.")
        case .invalidPayload(let field): return String(localized: "Invalid personal settings content: \(field)")
        case .importInProgress: return String(localized: "Personal settings are being imported; wait for it to finish.")
        case .recoveryRequired(let stage): return String(localized: "Personal settings import didn’t finish (\(stage)). Recovery data was kept, so you can’t organize the library yet.")
        case .sourceChanged: return String(localized: "The source data changed after import and can’t be overwritten with the old configuration. Keep the recovery file.")
        case .preferencesChanged: return String(localized: "Settings changed after the import, so the old set can’t overwrite them. Keep the recovery file.")
        case .indexLoading: return String(localized: "The library is still loading. Wait for it to finish before importing or exporting settings.")
        }
    }
}

/// Optional fields describe explicitly selected preferences in the current format.
/// Current playback, history, credentials and window state are not preferences.
nonisolated struct PersonalSettingsPreferences: Codable, Equatable, Sendable {
    var loopPlayback: Bool?
    var randomPlayback: Bool?
    var sequentialPlayback: Bool?
    var autoSwitchEnabled: Bool?
    var randomInterval: Int?
    var timeUnit: String?
    var volume: Double?
    var startOnBoot: Bool?
    var restorePlaybackOnLaunch: Bool?
    var pauseWhenOtherAppFullscreen: Bool?
    var pauseWhenOtherAppFocused: Bool?
    var pauseWhenUnplugged: Bool?
    var pauseWhenIdle: Bool?
    var systemHotkeysEnabled: Bool?
    var previousWallpaperHotkey: String?
    var nextWallpaperHotkey: String?
    var togglePlaybackHotkey: String?
    var toggleMuteHotkey: String?
    var menuShortcutOverrides: [String: WallpaperKeyboardShortcut]?
    var sceneHDRDisplayEnabled: Bool?
    var scenePostProcessingMode: String?
    var sceneShadowQuality: String?
    var scenePointVolumeQuality: String?
    var sceneReflectionQuality: String?
    var sceneTextureQuality: String?
    var sceneAntiAliasingMode: String?
    var sceneMediaInfoEnabled: Bool?
    var playbackPerformanceProfile: Int?
    var animationFramesPerSecond: Int?
    var webFrameRateMode: String?
    var idleTimeoutMinutes: Int?
    var multiDisplayEnabled: Bool?
    var videoFillMode: String?
    var syncSystemWallpaper: Bool?
    var playbackRate: Double?
    var playbackRateEnabled: Bool?
    var libraryBackgroundStyle: String?
    var libraryCardClickAction: String?
    var keepDockIconVisible: Bool?
    var webWallpaperAudioListening: Bool?
    var sceneWallpaperAudioListening: Bool?
    var screenSaver: ScreenSaverPreferences?
    var videoLibrarySort: WallpaperLibraryVideoSortPreference?
    var systemAudioSpectrumEnabled: Bool?
    var systemAudioSpectrumStyle: String?
    var systemAudioSpectrumSensitivity: String?
    var systemAudioSpectrumColorHex: String?
    var systemAudioSpectrumOffsetX: Double?
    var systemAudioSpectrumOffsetY: Double?
    var systemAudioSpectrumBarCount: Int?
    var systemAudioSpectrumPeakCapsEnabled: Bool?

    @MainActor init(from settings: WallpaperSettings) {
        loopPlayback = settings.loopPlayback
        randomPlayback = settings.randomPlayback
        sequentialPlayback = settings.sequentialPlayback
        autoSwitchEnabled = settings.autoSwitchEnabled
        randomInterval = settings.randomInterval
        timeUnit = settings.timeUnit.rawValue
        volume = settings.volume
        startOnBoot = settings.startOnBoot
        restorePlaybackOnLaunch = settings.restorePlaybackOnLaunch
        pauseWhenOtherAppFullscreen = settings.pauseWhenOtherAppFullscreen
        pauseWhenOtherAppFocused = settings.pauseWhenOtherAppFocused
        pauseWhenUnplugged = settings.pauseWhenUnplugged
        pauseWhenIdle = settings.pauseWhenIdle
        // Older importers still expect this wire flag alongside the assignments.
        systemHotkeysEnabled = true
        previousWallpaperHotkey = settings.previousWallpaperHotkey.rawValue
        nextWallpaperHotkey = settings.nextWallpaperHotkey.rawValue
        togglePlaybackHotkey = settings.togglePlaybackHotkey.rawValue
        toggleMuteHotkey = settings.toggleMuteHotkey.rawValue
        menuShortcutOverrides = settings.menuShortcutOverrides
        idleTimeoutMinutes = settings.idleTimeoutMinutes
        multiDisplayEnabled = settings.multiDisplayEnabled
        videoFillMode = settings.videoFillMode.rawValue
        syncSystemWallpaper = settings.syncSystemWallpaper
        playbackRate = settings.playbackRate
        playbackRateEnabled = settings.playbackRateEnabled
        libraryBackgroundStyle = settings.libraryBackgroundStyle.rawValue
        libraryCardClickAction = settings.libraryCardClickAction.rawValue
        keepDockIconVisible = settings.keepDockIconVisible
        webWallpaperAudioListening = settings.webWallpaperAudioListening
        sceneWallpaperAudioListening = settings.sceneWallpaperAudioListening
        screenSaver = settings.screenSaver
        systemAudioSpectrumEnabled = settings.systemAudioSpectrumEnabled
        systemAudioSpectrumStyle = settings.systemAudioSpectrumStyle.rawValue
        systemAudioSpectrumSensitivity = settings.systemAudioSpectrumSensitivity.rawValue
        systemAudioSpectrumColorHex = settings.systemAudioSpectrumColorHex
        systemAudioSpectrumOffsetX = settings.systemAudioSpectrumOffsetX
        systemAudioSpectrumOffsetY = settings.systemAudioSpectrumOffsetY
        systemAudioSpectrumBarCount = settings.systemAudioSpectrumBarCount
        systemAudioSpectrumPeakCapsEnabled = settings.systemAudioSpectrumPeakCapsEnabled
    }

    mutating func upgradeRecoverySettingsV3() {
        keepDockIconVisible = keepDockIconVisible ?? false
        webWallpaperAudioListening = webWallpaperAudioListening ?? true
        sceneWallpaperAudioListening = sceneWallpaperAudioListening ?? true
    }

    mutating func normalizeLegacyShortcutSnapshot() {
        guard systemHotkeysEnabled == false else { return }
        systemHotkeysEnabled = true
        // Preserve missing fields so an incomplete recovery snapshot still cannot match.
        previousWallpaperHotkey? = WallpaperKeyboardShortcut.none.rawValue
        nextWallpaperHotkey? = WallpaperKeyboardShortcut.none.rawValue
        togglePlaybackHotkey? = WallpaperKeyboardShortcut.none.rawValue
        toggleMuteHotkey? = WallpaperKeyboardShortcut.none.rawValue
    }

    @MainActor func applying(to current: WallpaperSettings) -> WallpaperSettings {
        var result = current
        if let loopPlayback { result.loopPlayback = loopPlayback }
        if let randomPlayback { result.randomPlayback = randomPlayback }
        if let sequentialPlayback { result.sequentialPlayback = sequentialPlayback }
        if let autoSwitchEnabled { result.autoSwitchEnabled = autoSwitchEnabled }
        if let randomInterval { result.randomInterval = max(randomInterval, 1) }
        if let timeUnit, let value = TimeUnit(rawValue: timeUnit) { result.timeUnit = value }
        if let volume { result.volume = min(max(volume, 0), 100) }
        if let startOnBoot { result.startOnBoot = startOnBoot }
        if let restorePlaybackOnLaunch { result.restorePlaybackOnLaunch = restorePlaybackOnLaunch }
        if let pauseWhenOtherAppFullscreen { result.pauseWhenOtherAppFullscreen = pauseWhenOtherAppFullscreen }
        if let pauseWhenOtherAppFocused { result.pauseWhenOtherAppFocused = pauseWhenOtherAppFocused }
        if let pauseWhenUnplugged { result.pauseWhenUnplugged = pauseWhenUnplugged }
        if let pauseWhenIdle { result.pauseWhenIdle = pauseWhenIdle }
        func shortcut(_ rawValue: String?, keeping existing: WallpaperKeyboardShortcut) -> WallpaperKeyboardShortcut {
            if systemHotkeysEnabled == false { return .none }
            return rawValue.flatMap(WallpaperKeyboardShortcut.init(rawValue:)) ?? existing
        }
        let hotkeys = WallpaperSettings.normalizedHotkeyBindings(
            previous: shortcut(previousWallpaperHotkey, keeping: current.previousWallpaperHotkey),
            next: shortcut(nextWallpaperHotkey, keeping: current.nextWallpaperHotkey),
            playPause: shortcut(togglePlaybackHotkey, keeping: current.togglePlaybackHotkey),
            muteToggle: shortcut(toggleMuteHotkey, keeping: current.toggleMuteHotkey))
        (result.previousWallpaperHotkey, result.nextWallpaperHotkey,
         result.togglePlaybackHotkey, result.toggleMuteHotkey) = hotkeys
        let playback = [hotkeys.previous, hotkeys.next, hotkeys.playPause, hotkeys.muteToggle]
        let occupied = Set(playback.filter { $0 != .none }.map(\.menuBinding))
        result.menuShortcutOverrides = (menuShortcutOverrides ?? current.menuShortcutOverrides).mapValues { binding in
            occupied.contains(binding.menuBinding) ? .none : binding.menuBinding
        }
        if let idleTimeoutMinutes { result.idleTimeoutMinutes = Self.nearest([5, 10, 15, 20, 30, 60], to: idleTimeoutMinutes) }
        if let multiDisplayEnabled { result.multiDisplayEnabled = multiDisplayEnabled }
        if let videoFillMode, let value = VideoFillMode(rawValue: videoFillMode) { result.videoFillMode = value }
        if let syncSystemWallpaper { result.syncSystemWallpaper = syncSystemWallpaper }
        if let playbackRate { result.playbackRate = min(max(playbackRate, 0.25), 2) }
        if let playbackRateEnabled { result.playbackRateEnabled = playbackRateEnabled }
        if let libraryBackgroundStyle, let value = LibraryBackgroundStyle(rawValue: libraryBackgroundStyle) {
            result.libraryBackgroundStyle = value
        }
        if let libraryCardClickAction, let value = LibraryCardClickAction(rawValue: libraryCardClickAction) {
            result.libraryCardClickAction = value
        }
        if let keepDockIconVisible { result.keepDockIconVisible = keepDockIconVisible }
        if let webWallpaperAudioListening { result.webWallpaperAudioListening = webWallpaperAudioListening }
        if let sceneWallpaperAudioListening { result.sceneWallpaperAudioListening = sceneWallpaperAudioListening }
        if let screenSaver { result.screenSaver = screenSaver }
        if let systemAudioSpectrumEnabled { result.systemAudioSpectrumEnabled = systemAudioSpectrumEnabled }
        if let systemAudioSpectrumStyle, let value = SystemAudioSpectrumStyle(rawValue: systemAudioSpectrumStyle) { result.systemAudioSpectrumStyle = value }
        if let systemAudioSpectrumSensitivity, let value = SystemAudioSpectrumSensitivity(rawValue: systemAudioSpectrumSensitivity) { result.systemAudioSpectrumSensitivity = value }
        if let systemAudioSpectrumColorHex,
           systemAudioSpectrumColorHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil {
            result.systemAudioSpectrumColorHex = systemAudioSpectrumColorHex
        }
        if let systemAudioSpectrumOffsetX { result.systemAudioSpectrumOffsetX = min(max(systemAudioSpectrumOffsetX, -0.30), 0.30) }
        if let systemAudioSpectrumOffsetY { result.systemAudioSpectrumOffsetY = min(max(systemAudioSpectrumOffsetY, -0.20), 0.20) }
        if let systemAudioSpectrumBarCount { result.systemAudioSpectrumBarCount = Self.nearest([16, 20, 28, 36, 48], to: systemAudioSpectrumBarCount) }
        if let systemAudioSpectrumPeakCapsEnabled { result.systemAudioSpectrumPeakCapsEnabled = systemAudioSpectrumPeakCapsEnabled }
        // Preserve the existing import mode precedence without starting playback.
        if result.randomPlayback {
            result.loopPlayback = false; result.sequentialPlayback = false
        } else if result.sequentialPlayback {
            result.loopPlayback = false
        } else {
            result.loopPlayback = true; result.autoSwitchEnabled = false
        }
        return result
    }

    func videoSortPatch(before: WallpaperLibraryVideoSortPreference) -> WallpaperLibraryVideoSortPatch? {
        videoLibrarySort.map { WallpaperLibraryVideoSortPatch(before: before, target: $0) }
    }

    private static func nearest(_ allowed: [Int], to value: Int) -> Int {
        guard let lower = allowed.min(), let upper = allowed.max() else { return value }
        let bounded = min(max(value, lower), upper)
        return allowed.min { abs($0 - bounded) < abs($1 - bounded) } ?? lower
    }
}

/// A declared local source record is recovery metadata, never an instruction to
/// download, decode media or manufacture an alias from a matching filename.
nonisolated struct PersonalSettingsLocalSource: Codable, Equatable, Sendable {
    let reference: WallpaperReference
    let path: String
    let title: String
    /// Video source metadata; unknown values and still images omit it.
    let firstIndexedAt: Date?

    init(reference: WallpaperReference, path: String, title: String, firstIndexedAt: Date? = nil) {
        self.reference = reference
        self.path = path
        self.title = title
        self.firstIndexedAt = firstIndexedAt
    }

    private enum CodingKeys: String, CodingKey { case reference, path, title, firstIndexedAtReferenceDate }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        reference = try values.decode(WallpaperReference.self, forKey: .reference)
        path = try values.decode(String.self, forKey: .path)
        title = try values.decode(String.self, forKey: .title)
        firstIndexedAt = try values.decodeIfPresent(Double.self, forKey: .firstIndexedAtReferenceDate).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(reference, forKey: .reference)
        try values.encode(path, forKey: .path)
        try values.encode(title, forKey: .title)
        // Date stores a reference-date Double. Preserve those exact bits across
        // an interrupted import; adding the Unix epoch offset can lose one ULP
        // and make an unchanged source fail its recovery precondition.
        try values.encodeIfPresent(firstIndexedAt?.timeIntervalSinceReferenceDate, forKey: .firstIndexedAtReferenceDate)
    }
}

nonisolated struct PersonalSettingsSourcePatch: Codable, Equatable, Sendable {
    let before: PersonalSettingsLocalSource?
    let target: PersonalSettingsLocalSource

    /// One synchronous source-owner application; never carries file facts across a retry.
    nonisolated struct AppendPaths {
        private var known = Set<String>()
        private var scanned = 0

        mutating func check(_ path: String, count: Int, pathAt: (Int) -> String,
                            normalize: (String) -> String) throws {
            // Resolve the incoming path once, including an empty-library append.
            let candidate = normalize(path)
            if known.contains(candidate) { throw PersonalSettingsError.sourceChanged }
            while scanned < count {
                let existing = normalize(pathAt(scanned))
                if existing == candidate { throw PersonalSettingsError.sourceChanged }
                known.insert(existing)
                scanned += 1
            }
        }
    }

    /// One owner, one application. Source IDs and offsets are stable: patches
    /// can only edit metadata or append. Never reuse this for path validation.
    nonisolated struct RowLookup {
        private var visits = 0
        private var next = 0
        private var first: [WallpaperReference: Int] = [:]

        mutating func firstIndex(of ref: WallpaperReference, count: Int, idAt: (Int) -> String) -> Int? {
            // Building a table costs several scans. Let sparse edits compare IDs
            // directly, but cap the total scans before indexing incrementally.
            if next == 0 && visits <= count * 8 {
                let match = (0..<count).first { ref.matchesSourceID(idAt($0)) }
                visits += match.map { $0 + 1 } ?? count
                return match
            }
            if let match = first[ref] { return match }
            while next < count {
                let index = next
                next += 1
                let row = WallpaperReference(provider: ref.provider, sourceID: idAt(index))
                if first[row] == nil { first[row] = index }
                if row == ref { return index }
            }
            return nil
        }
    }
}

nonisolated struct PersonalSettingsPayload: Codable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let preferences: PersonalSettingsPreferences
    let sources: [PersonalSettingsLocalSource]
    let collections: LibraryCollectionsPersonalSettingsImport

    init(exportedAt: Date, preferences: PersonalSettingsPreferences,
         sources: [PersonalSettingsLocalSource], collections: LibraryCollectionsPersonalSettingsImport) {
        schemaVersion = 8
        self.exportedAt = exportedAt
        self.preferences = preferences
        self.sources = sources
        var portable = collections
        portable.expectedLibraryExclusions = nil
        self.collections = portable
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 8 else { throw PersonalSettingsError.unsupportedSchema(schemaVersion) }
        exportedAt = try values.decode(Date.self, forKey: .exportedAt)
        preferences = try values.decode(PersonalSettingsPreferences.self, forKey: .preferences)
        sources = try values.decode([PersonalSettingsLocalSource].self, forKey: .sources)
        collections = try values.decode(LibraryCollectionsPersonalSettingsImport.self, forKey: .collections)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, preferences, sources, collections
    }
}
