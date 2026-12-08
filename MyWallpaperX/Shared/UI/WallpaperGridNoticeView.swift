import AppKit
import QuartzCore

/// One grid notice. Re-rendering the same source message does not
/// restart its lifetime; source commands remain with the caller.
@MainActor final class WallpaperGridNoticeView: NSGlassEffectView {
    private let stack = NSStackView()
    private let row = NSStackView()
    private let labels = NSStackView()
    private let buttons = NSStackView()
    private var shownMessages: [String] = []
    private var actionTitles: [String] = []
    private var actionIdentities: [AnyHashable] = []
    private var event: UInt64 = 0
    private var centerConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var bottomConstraint: NSLayoutConstraint?
    private var commands: [() -> Void] = []
    private var onDismiss: (() -> Void)?
    private var dismissal: Task<Void, Never>?
    private var fadeGeneration: UInt64 = 0
    private var isDismissing = false
    private var mouseInside = false
    private var focusedActionCount = 0
    private var trailingOcclusion: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .regular
        cornerRadius = 24
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(labels)
        stack.addArrangedSubview(row)
        stack.addArrangedSubview(buttons)
        let content = NSView()
        content.addSubview(stack)
        contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    isolated deinit { dismissal?.cancel() }

    func attach(to host: NSView) {
        host.addSubview(self)
        centerConstraint = centerXAnchor.constraint(equalTo: host.centerXAnchor)
        trailingConstraint = trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -24)
        bottomConstraint = bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -20)
        NSLayoutConstraint.activate([
            centerConstraint!, trailingConstraint!, bottomConstraint!,
            leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 24),
            widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        ])
    }

    func setBottomClearance(_ clearance: CGFloat) { bottomConstraint?.constant = -20 - clearance }

    func setTrailingOcclusion(_ width: CGFloat) {
        guard trailingOcclusion != width else { return }
        trailingOcclusion = width
        centerConstraint?.constant = -width / 2
        trailingConstraint?.constant = -24 - width
    }

    func update(messages: [String], actions: [(String, () -> Void)] = [],
                event: UInt64 = 0, actionIdentities: [AnyHashable]? = nil,
                onDismiss: (() -> Void)? = nil) {
        let messages = messages.filter { !$0.isEmpty }
        commands = actions.map(\.1)
        self.onDismiss = onDismiss
        let titles = actions.map(\.0)
        let identities: [AnyHashable]
        if let actionIdentities, actionIdentities.count == actions.count {
            identities = actionIdentities
        } else {
            identities = actions.map { AnyHashable($0.0) }
        }
        let actionsChanged = titles != actionTitles || identities != self.actionIdentities
        guard messages != shownMessages || actionsChanged || event != self.event else { return }
        self.event = event
        shownMessages = messages
        actionTitles = titles
        self.actionIdentities = identities
        labels.arrangedSubviews.forEach { labels.removeArrangedSubview($0); $0.removeFromSuperview() }
        let font = NSFont.systemFont(ofSize: 12)
        for message in messages {
            let label = NSTextField(wrappingLabelWithString: message)
            label.font = font
            label.textColor = .labelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.toolTip = message
            label.setAccessibilityLabel(message)
            labels.addArrangedSubview(label)
            let idealWidth = ceil((message as NSString).size(withAttributes: [.font: font]).width) + 4
            let preferredWidth = label.widthAnchor.constraint(greaterThanOrEqualToConstant: idealWidth)
            // Let the text wrap before Auto Layout tries to widen the window.
            preferredWidth.priority = .dragThatCannotResizeWindow
            NSLayoutConstraint.activate([label.widthAnchor.constraint(equalTo: labels.widthAnchor), preferredWidth])
        }
        var existingButtons: [AnyHashable: FocusAwareActionButton] = [:]
        for case let button as FocusAwareActionButton in buttons.arrangedSubviews {
            if let identity = button.actionIdentity { existingButtons[identity] = button }
        }
        var retainedIdentities = Set<AnyHashable>()
        var orderedButtons: [FocusAwareActionButton] = []
        for (index, action) in actions.enumerated() {
            let identity = identities[index]
            let button: FocusAwareActionButton
            if let existing = existingButtons[identity], !retainedIdentities.contains(identity) {
                button = existing
            } else {
                button = FocusAwareActionButton(title: action.0, target: self, action: #selector(invoke(_:)))
                WallpaperLibraryControlStyle.capsule(button, bezelStyle: .glass)
                button.onFocusChange = { [weak self] focused in self?.actionFocusDidChange(focused) }
            }
            button.actionIdentity = identity
            button.title = action.0
            button.tag = index
            retainedIdentities.insert(identity)
            orderedButtons.append(button)
        }
        let obsolete = buttons.arrangedSubviews.compactMap { $0 as? FocusAwareActionButton }.filter { button in
            guard let identity = button.actionIdentity else { return true }
            return !retainedIdentities.contains(identity)
        }
        for button in obsolete {
            if window?.firstResponder === button { window?.makeFirstResponder(nil) }
            button.removeFromSuperview()
        }
        buttons.arrangedSubviews.forEach { buttons.removeArrangedSubview($0) }
        for button in orderedButtons { buttons.addArrangedSubview(button) }
        buttons.isHidden = actions.isEmpty
        fadeGeneration &+= 1
        isDismissing = false
        alphaValue = 1
        isHidden = messages.isEmpty && actions.isEmpty
        dismissal?.cancel()
        if !isHidden {
            if let window, window.isVisible {
                NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                    .announcement: messages.joined(separator: "\n"), .priority: NSAccessibilityPriorityLevel.high.rawValue
                ])
            }
            if !isDismissalPaused { scheduleDismissal(after: 5) }
        }
    }

    func clear(message: String) {
        guard shownMessages.first == message else { return }
        update(messages: [])
    }

    private var isDismissalPaused: Bool { mouseInside || focusedActionCount > 0 }

    func permitsInteraction(at windowPoint: NSPoint) -> Bool {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor, !isDismissing else { return false }
        return buttons.arrangedSubviews.contains { child in
            guard let button = child as? NSButton, button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return false }
            return button.bounds.intersection(button.visibleRect).contains(button.convert(windowPoint, from: nil))
        }
    }

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        dismissal?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        if !isHidden, !isDismissing, !isDismissalPaused {
            scheduleDismissal(after: 1.5)
        }
    }

    private func actionFocusDidChange(_ focused: Bool) {
        if focused {
            focusedActionCount += 1
            dismissal?.cancel()
        } else {
            focusedActionCount = max(0, focusedActionCount - 1)
            if !isHidden, !isDismissing, !isDismissalPaused {
                scheduleDismissal(after: 5)
            }
        }
    }

    private func scheduleDismissal(after seconds: Double) {
        dismissal?.cancel()
        dismissal = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.closeNotice()
        }
    }
    private func closeNotice() {
        dismissal?.cancel(); dismissal = nil
        guard !isHidden, !isDismissing, !isDismissalPaused else { return }
        isDismissing = true
        fadeGeneration &+= 1
        let generation = fadeGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.fadeGeneration == generation else { return }
                self.isHidden = true
                self.alphaValue = 1
                self.isDismissing = false
                let finished = self.onDismiss
                self.onDismiss = nil
                finished?()
            }
        }
    }
    @objc private func invoke(_ button: NSButton) {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor, !isDismissing, button.isEnabled,
              buttons.arrangedSubviews.contains(where: { $0 === button }), commands.indices.contains(button.tag) else { return }
        commands[button.tag]()
    }
}

private final class FocusAwareActionButton: NSButton {
    var actionIdentity: AnyHashable?
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }
}
