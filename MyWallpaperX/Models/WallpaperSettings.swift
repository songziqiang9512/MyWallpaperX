//
//  WallpaperSettings.swift
//  MyWallpaperX
//
//  设置面板持久化的全部字段与其词汇类型（时间单位/填充模式/
//  频谱风格/灵敏度）。
//
//  Models/ 是全 App 的底层共享值类型层：WallpaperSettings 同时被
//  Core（策略控制器）、Modules（管理器/库）与 Shared（设置面板）
//  下行引用，自身不依赖任何产品层——新增跨层值类型放本目录，不放
//  进 Core/Modules（会制造上行依赖）。
//

import Foundation

public struct WallpaperSettings: Codable, Equatable {
    var loopPlayback: Bool = true
    var randomPlayback: Bool = false
    var sequentialPlayback: Bool = false // 顺序播放
    var autoSwitchEnabled: Bool = false // 自动切换间隔
    var randomInterval: Int = 30 // 切换间隔
    var timeUnit: TimeUnit = .seconds // 时间单位
    var volume: Double = 50.0
    var startOnBoot: Bool = true
    var restorePlaybackOnLaunch: Bool = true // 启动时恢复上次播放的壁纸（video/web/scene；静态图由系统层自保留）
    var pauseWhenOtherAppFullscreen: Bool = true // 其他应用全屏时暂停
    var idleTimeoutMinutes: Int = 10 // 不活跃超时时间（分钟）
    var pauseWhenOtherAppFocused: Bool = false // 其他应用焦点时暂停（默认关：对齐官方 Wallpaper Engine"仅全屏暂停"的默认语义）
    var multiDisplayEnabled: Bool = true // 多屏适配
    var videoFillMode: VideoFillMode = .aspectFill // Video 与 Scene 共用，保留原持久化键
    var syncSystemWallpaper: Bool = false // 同步改变系统壁纸
    var pauseWhenUnplugged: Bool = false // 未连接电源时暂停播放
    var pauseWhenIdle: Bool = false // 电脑不活跃时暂停播放
    var previousWallpaperHotkey: WallpaperKeyboardShortcut = .f7
    var nextWallpaperHotkey: WallpaperKeyboardShortcut = .f9
    var togglePlaybackHotkey: WallpaperKeyboardShortcut = .f8
    var toggleMuteHotkey: WallpaperKeyboardShortcut = .f10
    var menuShortcutOverrides: [String: WallpaperKeyboardShortcut] = [:]
    var playbackRate: Double = 1.0 // 播放速率（0.5 慢速 / 1.0 正常 / 3.0 快速）
    var playbackRateEnabled: Bool = false // 是否启用播放速率控制
    var systemAudioSpectrumEnabled: Bool = false // 是否显示系统音频频谱（实验功能）
    var systemAudioSpectrumStyle: SystemAudioSpectrumStyle = .balanced
    var systemAudioSpectrumSensitivity: SystemAudioSpectrumSensitivity = .normal
    var systemAudioSpectrumColorHex: String = "#F4FBFF"
    var systemAudioSpectrumOffsetX: Double = 0.0
    var systemAudioSpectrumOffsetY: Double = 0.0
    var systemAudioSpectrumBarCount: Int = 28
    var systemAudioSpectrumPeakCapsEnabled: Bool = true
    var libraryBackgroundStyle: LibraryBackgroundStyle = .macOSNative
    var libraryListTransitions: Bool = true
    var libraryCardClickAction: LibraryCardClickAction = .selectOnly
    var keepDockIconVisible = true
    var webWallpaperAudioListening = true
    var sceneWallpaperAudioListening = true
    var screenSaver = ScreenSaverPreferences()

    init() {}

    /// 全字段默认值单点（重置/缺 key 回退共用）。
    static let defaults = WallpaperSettings()

    /// A repeated non-none key belongs to the first action in this fixed priority.
    nonisolated static func normalizedHotkeyBindings(
        previous: WallpaperKeyboardShortcut, next: WallpaperKeyboardShortcut,
        playPause: WallpaperKeyboardShortcut, muteToggle: WallpaperKeyboardShortcut
    ) -> (previous: WallpaperKeyboardShortcut, next: WallpaperKeyboardShortcut,
          playPause: WallpaperKeyboardShortcut, muteToggle: WallpaperKeyboardShortcut) {
        var used = Set<UInt32>()
        func unique(_ shortcut: WallpaperKeyboardShortcut) -> WallpaperKeyboardShortcut {
            guard let identity = shortcut.hardwareIdentity else { return .none }
            return used.insert(identity).inserted ? shortcut : .none
        }
        return (unique(previous), unique(next), unique(playPause), unique(muteToggle))
    }

    /// 升级兼容解码：每个字段缺 key 时回退字段默认值，新增设置字段
    /// 不再使旧持久化整体解码失败（那会让升级用户一次性丢掉全部设置）。
    /// 历史遗留别名 key 仍然废弃：旧别名在此解码为默认值，不做错乱映射。
    public init(from decoder: Decoder) throws {
        let defaults = Self.defaults
        let container = try decoder.container(keyedBy: CodingKeys.self)
        loopPlayback = try container.decodeIfPresent(Bool.self, forKey: .loopPlayback) ?? defaults.loopPlayback
        randomPlayback = try container.decodeIfPresent(Bool.self, forKey: .randomPlayback) ?? defaults.randomPlayback
        sequentialPlayback = try container.decodeIfPresent(Bool.self, forKey: .sequentialPlayback) ?? defaults.sequentialPlayback
        autoSwitchEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoSwitchEnabled) ?? defaults.autoSwitchEnabled
        randomInterval = try container.decodeIfPresent(Int.self, forKey: .randomInterval) ?? defaults.randomInterval
        timeUnit = try container.decodeIfPresent(TimeUnit.self, forKey: .timeUnit) ?? defaults.timeUnit
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? defaults.volume
        startOnBoot = try container.decodeIfPresent(Bool.self, forKey: .startOnBoot) ?? defaults.startOnBoot
        restorePlaybackOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .restorePlaybackOnLaunch) ?? defaults.restorePlaybackOnLaunch
        pauseWhenOtherAppFullscreen = try container.decodeIfPresent(Bool.self, forKey: .pauseWhenOtherAppFullscreen) ?? defaults.pauseWhenOtherAppFullscreen
        idleTimeoutMinutes = try container.decodeIfPresent(Int.self, forKey: .idleTimeoutMinutes) ?? defaults.idleTimeoutMinutes
        pauseWhenOtherAppFocused = try container.decodeIfPresent(Bool.self, forKey: .pauseWhenOtherAppFocused) ?? defaults.pauseWhenOtherAppFocused
        multiDisplayEnabled = try container.decodeIfPresent(Bool.self, forKey: .multiDisplayEnabled) ?? defaults.multiDisplayEnabled
        videoFillMode = try container.decodeIfPresent(VideoFillMode.self, forKey: .videoFillMode) ?? defaults.videoFillMode
        syncSystemWallpaper = try container.decodeIfPresent(Bool.self, forKey: .syncSystemWallpaper) ?? defaults.syncSystemWallpaper
        pauseWhenUnplugged = try container.decodeIfPresent(Bool.self, forKey: .pauseWhenUnplugged) ?? defaults.pauseWhenUnplugged
        pauseWhenIdle = try container.decodeIfPresent(Bool.self, forKey: .pauseWhenIdle) ?? defaults.pauseWhenIdle
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        if try legacy.decodeIfPresent(Bool.self, forKey: .systemHotkeysEnabled) != false {
            previousWallpaperHotkey = try container.decodeIfPresent(WallpaperKeyboardShortcut.self, forKey: .previousWallpaperHotkey) ?? defaults.previousWallpaperHotkey
            nextWallpaperHotkey = try container.decodeIfPresent(WallpaperKeyboardShortcut.self, forKey: .nextWallpaperHotkey) ?? defaults.nextWallpaperHotkey
            togglePlaybackHotkey = try container.decodeIfPresent(WallpaperKeyboardShortcut.self, forKey: .togglePlaybackHotkey) ?? defaults.togglePlaybackHotkey
            toggleMuteHotkey = try container.decodeIfPresent(WallpaperKeyboardShortcut.self, forKey: .toggleMuteHotkey) ?? defaults.toggleMuteHotkey
        } else {
            previousWallpaperHotkey = .none
            nextWallpaperHotkey = .none
            togglePlaybackHotkey = .none
            toggleMuteHotkey = .none
        }
        menuShortcutOverrides = try container.decodeIfPresent([String: WallpaperKeyboardShortcut].self, forKey: .menuShortcutOverrides) ?? [:]
        playbackRate = try container.decodeIfPresent(Double.self, forKey: .playbackRate) ?? defaults.playbackRate
        playbackRateEnabled = try container.decodeIfPresent(Bool.self, forKey: .playbackRateEnabled) ?? defaults.playbackRateEnabled
        systemAudioSpectrumEnabled = try container.decodeIfPresent(Bool.self, forKey: .systemAudioSpectrumEnabled) ?? defaults.systemAudioSpectrumEnabled
        systemAudioSpectrumStyle = try container.decodeIfPresent(SystemAudioSpectrumStyle.self, forKey: .systemAudioSpectrumStyle) ?? defaults.systemAudioSpectrumStyle
        systemAudioSpectrumSensitivity = try container.decodeIfPresent(SystemAudioSpectrumSensitivity.self, forKey: .systemAudioSpectrumSensitivity) ?? defaults.systemAudioSpectrumSensitivity
        systemAudioSpectrumColorHex = try container.decodeIfPresent(String.self, forKey: .systemAudioSpectrumColorHex) ?? defaults.systemAudioSpectrumColorHex
        systemAudioSpectrumOffsetX = try container.decodeIfPresent(Double.self, forKey: .systemAudioSpectrumOffsetX) ?? defaults.systemAudioSpectrumOffsetX
        systemAudioSpectrumOffsetY = try container.decodeIfPresent(Double.self, forKey: .systemAudioSpectrumOffsetY) ?? defaults.systemAudioSpectrumOffsetY
        systemAudioSpectrumBarCount = try container.decodeIfPresent(Int.self, forKey: .systemAudioSpectrumBarCount) ?? defaults.systemAudioSpectrumBarCount
        systemAudioSpectrumPeakCapsEnabled = try container.decodeIfPresent(Bool.self, forKey: .systemAudioSpectrumPeakCapsEnabled) ?? defaults.systemAudioSpectrumPeakCapsEnabled
        libraryBackgroundStyle = (try? container.decode(String.self, forKey: .libraryBackgroundStyle))
            .flatMap(LibraryBackgroundStyle.init(rawValue:)) ?? defaults.libraryBackgroundStyle
        libraryListTransitions = try container.decodeIfPresent(Bool.self, forKey: .libraryListTransitions) ?? defaults.libraryListTransitions
        libraryCardClickAction = (try? container.decode(String.self, forKey: .libraryCardClickAction))
            .flatMap(LibraryCardClickAction.init(rawValue:)) ?? defaults.libraryCardClickAction
        keepDockIconVisible = try container.decodeIfPresent(Bool.self, forKey: .keepDockIconVisible) ?? defaults.keepDockIconVisible
        webWallpaperAudioListening = try container.decodeIfPresent(Bool.self, forKey: .webWallpaperAudioListening) ?? defaults.webWallpaperAudioListening
        sceneWallpaperAudioListening = try container.decodeIfPresent(Bool.self, forKey: .sceneWallpaperAudioListening) ?? defaults.sceneWallpaperAudioListening
        screenSaver = try container.decodeIfPresent(ScreenSaverPreferences.self, forKey: .screenSaver) ?? defaults.screenSaver
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case systemHotkeysEnabled
    }

    enum CodingKeys: String, CodingKey {
        // JSON key 与字段名保持一致，避免语义漂移。
        // 解码走 init(from:)：缺 key 回退字段默认值（升级兼容）；
        // 历史遗留别名 key（pauseOnBattery / inactivityTimeout /
        // performanceOptimization / pauseOnBatteryPower / pauseOnInactivity）
        // 仍然废弃——旧别名解码为默认值，不保留错乱映射。
        case loopPlayback
        case randomPlayback
        case sequentialPlayback
        case autoSwitchEnabled
        case randomInterval
        case timeUnit
        case volume
        case startOnBoot
        case restorePlaybackOnLaunch
        case pauseWhenOtherAppFullscreen
        case idleTimeoutMinutes
        case pauseWhenOtherAppFocused
        case multiDisplayEnabled
        case videoFillMode
        case syncSystemWallpaper
        case pauseWhenUnplugged
        case pauseWhenIdle
        case previousWallpaperHotkey
        case nextWallpaperHotkey
        case togglePlaybackHotkey
        case toggleMuteHotkey
        case menuShortcutOverrides
        case playbackRate
        case playbackRateEnabled
        case systemAudioSpectrumEnabled
        case systemAudioSpectrumStyle
        case systemAudioSpectrumSensitivity
        case systemAudioSpectrumColorHex
        case systemAudioSpectrumOffsetX
        case systemAudioSpectrumOffsetY
        case systemAudioSpectrumBarCount
        case systemAudioSpectrumPeakCapsEnabled
        case libraryBackgroundStyle
        case libraryListTransitions
        case libraryCardClickAction
        case keepDockIconVisible
        case webWallpaperAudioListening
        case sceneWallpaperAudioListening
        case screenSaver
    }
}

public enum LibraryBackgroundStyle: String, Codable, CaseIterable, Sendable {
    case macOSNative
    case listCoverTint
    case currentPlaybackTint

    var title: String {
        switch self {
        case .listCoverTint: return String(localized: "Pick Colors from List")
        case .currentPlaybackTint: return String(localized: "Pick Colors from Current Wallpaper")
        case .macOSNative: return String(localized: "Native macOS")
        }
    }
}

public enum LibraryCardClickAction: String, Codable, CaseIterable, Sendable {
    case selectOnly, openDetails

    var title: String { self == .selectOnly ? String(localized: "Selected Only") : String(localized: "Open Details") }
}

public enum TimeUnit: String, Codable, CaseIterable, Identifiable {
    case seconds = "秒"
    case minutes = "分"
    case hours = "时"
    case days = "天"
    public var id: String { rawValue }
    public var secondsValue: Int {
        switch self {
        case .seconds: return 1
        case .minutes: return 60
        case .hours: return 3600
        case .days: return 86400
        }
    }
}

public enum VideoFillMode: String, Codable, CaseIterable, Identifiable {
    case aspectFit = "保持原尺寸"
    case aspectFill = "填充屏幕"
    public var id: String { rawValue }
    public var description: String {
        return rawValue
    }

    /// 用于主进程 ↔ daemon IPC 传输的稳定 ASCII 标识符。
    /// rawValue 保留历史持久化值。IPC 使用此属性提供的语言无关标识。
    public var ipcValue: String {
        switch self {
        case .aspectFit:  return "aspectFit"
        case .aspectFill: return "aspectFill"
        }
    }


}


public enum SystemAudioSpectrumStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case balanced
    case banded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .balanced: return String(localized: "Balanced Response")
        case .banded: return String(localized: "Boosted Response")
        }
    }
}

public enum SystemAudioSpectrumSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case soft
    case normal
    case lively

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .soft: return String(localized: "Soft")
        case .normal: return String(localized: "Standard")
        case .lively: return String(localized: "Enhanced")
        }
    }
}
