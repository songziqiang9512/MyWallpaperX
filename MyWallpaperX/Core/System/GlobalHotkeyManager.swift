//
//  GlobalHotkeyManager.swift
//  MyWallpaperX
//

import Foundation
import AppKit
import Carbon

final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    /// E2d: 热键动作由 App 装配注入——Core 不再直呼 Modules 的选择权威。
    var systemHotkeyActionHandler: (@MainActor (SystemHotkeyAction) -> Void)?

    private struct RegisteredHotkey {
        let id: UInt32
        let action: SystemHotkeyAction
        let ref: EventHotKeyRef
    }

    private var registeredHotkeys: [RegisteredHotkey] = []
    private var assignments: [WallpaperKeyboardShortcut] = []
    private var isRecording = false
    private var eventHandlerRef: EventHandlerRef?
    private let hotkeySignature: OSType = 0x4D575858 // MWXX

    private init() {
        installEventHandlerIfNeeded()
    }

    func update(with settings: WallpaperSettings) {
        assignments = SystemHotkeyAction.allCases.map { settings[keyPath: $0.settingsKeyPath] }
        if !isRecording { registerAssignments() }
    }

    func setRecording(_ recording: Bool) {
        isRecording = recording
        if recording { unregisterAll() }
        else { registerAssignments() }
    }

    func canRegister(_ shortcut: WallpaperKeyboardShortcut) -> Bool {
        guard let ref = reserve(shortcut, id: 0) else { return false }
        UnregisterEventHotKey(ref)
        return true
    }

    private func registerAssignments() {
        unregisterAll()
        for (index, (action, shortcut)) in zip(SystemHotkeyAction.allCases, assignments).enumerated() {
            let id = UInt32(index + 1)
            guard let ref = reserve(shortcut, id: id) else { continue }
            registeredHotkeys.append(RegisteredHotkey(id: id, action: action, ref: ref))
        }
    }

    private func reserve(_ shortcut: WallpaperKeyboardShortcut, id: UInt32) -> EventHotKeyRef? {
        guard let code = shortcut.keyCode else { return nil }
        let flags = shortcut.modifierFlags
        let modifiers: [(NSEvent.ModifierFlags, Int)] = [
            (.command, cmdKey), (.shift, shiftKey), (.option, optionKey), (.control, controlKey)
        ]
        let mask = modifiers.reduce(0) { flags.contains($1.0) ? $0 | UInt32($1.1) : $0 }
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: hotkeySignature, id: id)
        let status = RegisterEventHotKey(UInt32(code), mask, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        return status == noErr ? hotKeyRef : nil
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                guard let event else { return noErr }

                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )

                guard status == noErr, hotKeyID.signature == GlobalHotkeyManager.shared.hotkeySignature,
                      let action = GlobalHotkeyManager.shared.action(for: hotKeyID.id) else {
                    return noErr
                }

                DispatchQueue.main.async {
                    GlobalHotkeyManager.shared.systemHotkeyActionHandler?(action)
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
    }

    private func unregisterAll() {
        for hotkey in registeredHotkeys {
            UnregisterEventHotKey(hotkey.ref)
        }
        registeredHotkeys.removeAll()
    }

    private func action(for id: UInt32) -> SystemHotkeyAction? {
        registeredHotkeys.first(where: { $0.id == id })?.action
    }

}
