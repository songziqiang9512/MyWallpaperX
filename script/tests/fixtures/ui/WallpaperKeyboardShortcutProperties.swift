import AppKit
import Foundation

/// Seeded checks for the persisted keyboard shortcut contract. Raw values are
/// stored in user settings, so assignment rules and round-trips are
/// user-visible compatibility boundaries.
@main struct WallpaperKeyboardShortcutProperties {
    static func main() {
        var random = ShortcutValueSeededRandom(seed: 0x5EED_2032)
        var noneBreaks = 0
        var functionBreaks = 0
        var roundTripBreaks = 0
        var nonAssignableAccepted = 0
        var malformedAccepted = 0
        var displayBreaks = 0

        if WallpaperKeyboardShortcut(rawValue: "none") != WallpaperKeyboardShortcut.none { noneBreaks += 1 }
        if WallpaperKeyboardShortcut.none.rawValue != "none" { noneBreaks += 1 }

        let functionShortcuts = [
            WallpaperKeyboardShortcut.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
        ]
        for (index, shortcut) in functionShortcuts.enumerated() {
            if shortcut.rawValue != "f\(index + 1)" { functionBreaks += 1 }
            if WallpaperKeyboardShortcut(rawValue: shortcut.rawValue) != shortcut { functionBreaks += 1 }
            if shortcut.displayName != "F\(index + 1)" { displayBreaks += 1 }
        }

        let flagsPool: [NSEvent.ModifierFlags] = [[], [.command], [.shift], [.option, .control],
                                                  [.command, .shift], [.capsLock, .command, .function]]
        let keys = ["a", "b", "1", "+", "?", "\u{8}", "\u{7f}", "\r", " "]
        for _ in 0..<300 {
            let flags = flagsPool[random.int(flagsPool.count)]
            let key = keys[random.int(keys.count)]
            let shortcut = WallpaperKeyboardShortcut(key: key, modifiers: flags)
            let assignable = !flags.intersection([.command, .control, .option]).isEmpty
            if assignable {
                if WallpaperKeyboardShortcut(rawValue: shortcut.rawValue) != shortcut { roundTripBreaks += 1 }
            } else if WallpaperKeyboardShortcut(rawValue: shortcut.rawValue) != nil {
                nonAssignableAccepted += 1
            }
        }

        for malformed in ["f0", "f21", "abc", "0:a", "1:2:ab", ":" ] {
            if WallpaperKeyboardShortcut(rawValue: malformed) != nil { malformedAccepted += 1 }
        }

        if WallpaperKeyboardShortcut(key: "a", modifiers: [.command]).displayName != "⌘A" { displayBreaks += 1 }
        if WallpaperKeyboardShortcut(key: "\u{8}", modifiers: []).displayName != "⌫" { displayBreaks += 1 }
        if WallpaperKeyboardShortcut(key: "\u{7f}", modifiers: []).displayName != "⌦" { displayBreaks += 1 }
        if WallpaperKeyboardShortcut(key: "\r", modifiers: []).displayName != "↩" { displayBreaks += 1 }
        if WallpaperKeyboardShortcut(key: " ", modifiers: []).displayName != "␣" { displayBreaks += 1 }

        let checks = [
            "shortcutNoneRawValueIsStable": noneBreaks == 0,
            "shortcutFunctionRawValuesRoundTrip": functionBreaks == 0,
            "shortcutAssignableRawValuesRoundTrip": roundTripBreaks == 0,
            "shortcutRejectsUnassignableBindings": nonAssignableAccepted == 0,
            "shortcutRejectsMalformedRawValues": malformedAccepted == 0,
            "shortcutDisplayNameFollowsSymbols": displayBreaks == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct ShortcutValueSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
