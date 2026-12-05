//
//  WallpaperKeyboardShortcut.swift
//  MyWallpaperX
//
//  Persisted bindings for global playback and native application commands.
//

import AppKit
import Carbon

nonisolated struct WallpaperKeyboardShortcut: RawRepresentable, Codable, Hashable, Sendable {
    private static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let functionCodes = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    static let none = Self(key: "", modifiers: [])
    static let f1 = function(1)
    static let f2 = function(2)
    static let f3 = function(3)
    static let f4 = function(4)
    static let f5 = function(5)
    static let f6 = function(6)
    static let f7 = function(7)
    static let f8 = function(8)
    static let f9 = function(9)
    static let f10 = function(10)

    let key: String
    let keyCode: UInt16?
    private let flags: UInt
    var modifierFlags: NSEvent.ModifierFlags { .init(rawValue: flags) }
    var menuBinding: Self {
        Self(key: key, modifiers: key == "+" || key == "?" ? modifierFlags.subtracting(.shift) : modifierFlags)
    }
    var hardwareIdentity: UInt32? { keyCode.map { UInt32($0) | UInt32(flags) } }
    var functionNumber: Int? {
        guard let scalar = key.unicodeScalars.first else { return nil }
        let number = Int(scalar.value) - NSF1FunctionKey + 1
        return Self.functionCodes.indices.contains(number - 1) ? number : nil
    }

    private var isAssignable: Bool {
        if !modifierFlags.intersection([.command, .control, .option]).isEmpty { return true }
        guard let functionNumber else { return false }
        return keyCode == nil || keyCode == UInt16(Self.functionCodes[functionNumber - 1])
    }

    init(key: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16? = nil) {
        self.key = key.lowercased()
        self.keyCode = keyCode
        flags = modifiers.intersection(Self.modifiers).rawValue
    }

    init?(event: NSEvent, global: Bool) {
        // AppKit's menu equivalents use different characters for the delete keys.
        let key: String? = switch Int(event.keyCode) {
        case kVK_Delete: "\u{8}"
        case kVK_ForwardDelete: "\u{7f}"
        default: event.charactersIgnoringModifiers
        }
        guard let key, key.count == 1 else { return nil }
        let binding = Self(key: key, modifiers: event.modifierFlags, keyCode: global ? event.keyCode : nil)
        guard binding.isAssignable else { return nil }
        self = global ? binding : binding.menuBinding
    }

    private static func function(_ number: Int) -> Self {
        Self(key: String(UnicodeScalar(NSF1FunctionKey + number - 1)!), modifiers: [],
             keyCode: UInt16(functionCodes[number - 1]))
    }

    init?(rawValue: String) {
        if rawValue == "none" { self = .none; return }
        if rawValue.hasPrefix("f"), let number = Int(rawValue.dropFirst()),
           (1...Self.functionCodes.count).contains(number) {
            self = Self.function(number)
            return
        }
        let parts = rawValue.split(separator: ":", maxSplits: 2)
        guard parts.count == 3, let rawFlags = UInt(parts[0]), parts[2].count == 1 else { return nil }
        let code = UInt16(parts[1])
        guard parts[1] == "-" || code != nil else { return nil }
        let binding = Self(key: String(parts[2]), modifiers: .init(rawValue: rawFlags), keyCode: code)
        guard binding.isAssignable else { return nil }
        self = binding
    }

    var rawValue: String {
        if key.isEmpty { return "none" }
        if flags == 0, let functionNumber, keyCode == Self.function(functionNumber).keyCode { return "f\(functionNumber)" }
        return "\(flags):\(keyCode.map(String.init) ?? "-"):\(key)"
    }

    var displayName: String {
        if key.isEmpty { return String(localized: "None") }
        let symbols = [
            (NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
        ].compactMap { modifierFlags.contains($0.0) ? $0.1 : nil }.joined()
        if let functionNumber { return symbols + "F\(functionNumber)" }
        let symbol = switch key.unicodeScalars.first.map({ Int($0.value) }) {
        case 0x08: "⌫"
        case 0x7f: "⌦"
        case 0x0d: "↩"
        case 0x20: "␣"
        case NSLeftArrowFunctionKey: "←"
        case NSRightArrowFunctionKey: "→"
        case NSUpArrowFunctionKey: "↑"
        case NSDownArrowFunctionKey: "↓"
        default: key.uppercased()
        }
        return symbols + symbol
    }
}

struct WallpaperMenuShortcut {
    let commandID: String?
    let title: String
    let defaultBinding: WallpaperKeyboardShortcut

    func binding(using overrides: [String: WallpaperKeyboardShortcut]) -> WallpaperKeyboardShortcut {
        commandID.flatMap { overrides[$0] } ?? defaultBinding
    }
}
