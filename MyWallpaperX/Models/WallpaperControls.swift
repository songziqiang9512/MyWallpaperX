//
//  WallpaperControls.swift
//  MyWallpaperX
//

import Foundation

public enum SystemHotkeyAction: String, CaseIterable, Identifiable {
    case previous
    case next
    case playPause
    case muteToggle

    public var id: String { rawValue }

    var settingsKeyPath: WritableKeyPath<WallpaperSettings, WallpaperKeyboardShortcut> {
        switch self {
        case .previous: \.previousWallpaperHotkey
        case .next: \.nextWallpaperHotkey
        case .playPause: \.togglePlaybackHotkey
        case .muteToggle: \.toggleMuteHotkey
        }
    }

    public var displayName: String {
        switch self {
        case .previous: return String(localized: "Previous Wallpaper")
        case .next: return String(localized: "Next Wallpaper")
        case .playPause: return String(localized: "Play/Pause")
        case .muteToggle: return String(localized: "Mute/Unmute")
        }
    }
}
