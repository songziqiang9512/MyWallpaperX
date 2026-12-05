import AppKit
import Combine

@MainActor final class AppKitShortcutSettingsForm: NSObject {
    private enum Command: Hashable {
        case playback(SystemHotkeyAction)
        case application(String)
    }

    private let dependency: AppSettingsPanelDependency
    private lazy var menuShortcuts = dependency.menuShortcuts()
    private let workshopCardMenu = WallpaperKeyboardShortcut(key: WallpaperKeyboardShortcut.f5.key, modifiers: .shift)
    private var buttons: [Command: ShortcutRecordingButton] = [:]
    private var recording: Command?
    private var monitor: Any?
    private var subscription: AnyCancellable?

    init(dependency: AppSettingsPanelDependency) {
        self.dependency = dependency
    }

    func install(in form: SettingsFormView) {
        form.addSection(String(localized: "Playback Controls"))
        for (action, symbol) in [(SystemHotkeyAction.previous, "backward.end"), (.next, "forward.end"),
                                 (.playPause, "playpause"), (.muteToggle, "speaker.slash")] {
            addRecorder(.playback(action), title: action.displayName, symbol: symbol, to: form)
        }
        let functionKeyHint = SettingsFormView.detail(String(localized:
            "If the top row controls macOS, hold Fn to send the function key."))
        form.addArrangedSubview(functionKeyHint)
        functionKeyHint.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true

        form.addSection(String(localized: "Application Shortcuts"))
        for shortcut in menuShortcuts {
            guard let id = shortcut.commandID else { continue }
            addRecorder(.application(id), title: shortcut.title, to: form)
        }
        let reset = NSButton(title: String(localized: "Restore Default Shortcuts"), target: self, action: #selector(resetBindings))
        form.addGroup("", controls: [reset])
        form.addDivider()
        for shortcut in menuShortcuts where shortcut.commandID == nil {
            addFixed(shortcut.title, keys: shortcut.defaultBinding.displayName, to: form)
        }
        addFixed(String(localized: "Move or Extend Grid Selection"), keys: "← ↑ ↓ →   ⇧← ↑ ↓ →", to: form)
        addFixed(String(localized: "Move Keyboard Focus"), keys: "⇥  ⇧⇥", to: form)
        addFixed(String(localized: "Cancel or Close"), keys: "⎋", to: form)
        addFixed(String(localized: "Open Workshop Card Menu"), keys: workshopCardMenu.displayName, to: form)

        subscription = dependency.$settings.map { settings in
            (SystemHotkeyAction.allCases.map { settings[keyPath: $0.settingsKeyPath] }, settings.menuShortcutOverrides)
        }.removeDuplicates(by: ==).sink { [weak self] playback, menu in
            self?.refresh(playback: playback, menu: menu)
        }
    }

    private func addFixed(_ title: String, keys: String, to form: SettingsFormView) {
        let label = NSTextField(labelWithString: keys)
        label.textColor = .secondaryLabelColor
        form.addGroup(title, controls: [label])
    }

    private func addRecorder(_ command: Command, title: String, symbol: String? = nil, to form: SettingsFormView) {
        let button = ShortcutRecordingButton()
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(startRecording(_:))
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        button.toolTip = String(localized: "Click and press a shortcut. Press Escape to cancel or Delete to clear.")
        button.onFocusDeparture = { [weak self] in
            if self?.recording == command { self?.finishRecording() }
        }
        buttons[command] = button
        form.addGroup(title, controls: [button], symbol: symbol)
    }

    private func refresh(playback: [WallpaperKeyboardShortcut], menu: [String: WallpaperKeyboardShortcut]) {
        for (action, binding) in zip(SystemHotkeyAction.allCases, playback) where recording != .playback(action) {
            buttons[.playback(action)]?.title = binding.displayName
        }
        for shortcut in menuShortcuts {
            guard let id = shortcut.commandID, recording != .application(id) else { continue }
            buttons[.application(id)]?.title = shortcut.binding(using: menu).displayName
        }
    }

    @objc private func startRecording(_ sender: ShortcutRecordingButton) {
        guard let command = buttons.first(where: { $0.value === sender })?.key,
              let window = sender.window else { return }
        if recording == command { finishRecording(); return }
        finishRecording()
        guard window.makeFirstResponder(sender) else { return }
        recording = command
        sender.title = String(localized: "Press Shortcut…")
        GlobalHotkeyManager.shared.setRecording(true)
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, event.window === window else { return event }
            self.record(event)
            return nil
        }
    }

    private func record(_ event: NSEvent) {
        guard let command = recording, !event.isARepeat else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, flags.isEmpty { finishRecording(); return }

        let global: Bool
        if case .playback = command { global = true } else { global = false }
        let shortcut: WallpaperKeyboardShortcut
        if (event.keyCode == 51 || event.keyCode == 117), flags.isEmpty {
            shortcut = .none
        } else if let binding = WallpaperKeyboardShortcut(event: event, global: global) {
            shortcut = binding
        } else {
            announce(String(localized: "Use a function key or a key combination."))
            return
        }
        var settings = dependency.settings
        if shortcut != .none {
            let occupiedPlayback = SystemHotkeyAction.allCases.contains { action in
                guard command != .playback(action) else { return false }
                let assigned = settings[keyPath: action.settingsKeyPath]
                return assigned.menuBinding == shortcut.menuBinding ||
                    (shortcut.hardwareIdentity != nil && assigned.hardwareIdentity == shortcut.hardwareIdentity)
            }
            let occupiedMenu = menuShortcuts.contains { definition in
                if let id = definition.commandID, command == .application(id) { return false }
                return definition.binding(using: settings.menuShortcutOverrides).menuBinding == shortcut.menuBinding
            }
            if occupiedPlayback || occupiedMenu || workshopCardMenu == shortcut.menuBinding {
                announce(String(localized: "That shortcut is already in use."))
                return
            }
            if global, !GlobalHotkeyManager.shared.canRegister(shortcut) {
                announce(String(localized: "That shortcut is reserved by macOS or another app."))
                return
            }
        }
        switch command {
        case .playback(let action):
            settings[keyPath: action.settingsKeyPath] = shortcut
        case .application(let id):
            let original = menuShortcuts.first { $0.commandID == id }?.defaultBinding
            settings.menuShortcutOverrides[id] = shortcut == original ? nil : shortcut
        }
        dependency.settings = settings
        finishRecording()
    }

    private func announce(_ message: String) {
        if let recording, let button = buttons[recording] {
            button.title = message
            NSAccessibility.post(element: button, notification: .announcementRequested, userInfo: [
                .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
        NSSound.beep()
    }

    @objc private func windowResignedKey(_ notification: Notification) { finishRecording() }

    private func finishRecording() {
        guard recording != nil else { return }
        recording = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        GlobalHotkeyManager.shared.setRecording(false)
        let settings = dependency.settings
        refresh(playback: SystemHotkeyAction.allCases.map { settings[keyPath: $0.settingsKeyPath] },
                menu: settings.menuShortcutOverrides)
    }

    @objc private func resetBindings() {
        finishRecording()
        var value = dependency.settings
        for action in SystemHotkeyAction.allCases {
            let key = action.settingsKeyPath
            value[keyPath: key] = WallpaperSettings.defaults[keyPath: key]
        }
        value.menuShortcutOverrides.removeAll()
        dependency.settings = value
    }
}

private final class ShortcutRecordingButton: NSButton {
    var onFocusDeparture: (() -> Void)?
    override var acceptsFirstResponder: Bool { isEnabled }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusDeparture?()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onFocusDeparture?() }
    }
}
