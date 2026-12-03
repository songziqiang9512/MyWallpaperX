import AppKit

/// Preserve native item hit testing and dragging. The controller's native click
/// and selection-only pan recognizers own the product's explicit selection mode.
@MainActor final class WallpaperLibraryCollectionView: NSCollectionView, NSMenuItemValidation {
    var onBoxSelection: ((IndexPath?, NSRect, Bool) -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    var onSelectAll: (() -> Void)?
    var permitsSelectAll: (() -> Bool)?
    var onMouseDownSelection: ((IndexPath?, NSEvent) -> Bool)?
    var onSelectionTrackingEnded: (() -> Void)?
    private(set) var isTrackingShiftPress = false
    var contextMenuProvider: ((IndexPath?) -> NSMenu?)?
    var cancelSelectionTracking = false

    override func mouseDown(with event: NSEvent) {
        // Admit the ordinary single target before AppKit snapshots selection
        // for a drag. Inspection
        // remains with the click recognizer after a completed non-drag click.
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        guard onMouseDownSelection?(path, event) != false else { return }
        isTrackingShiftPress = event.wallpaperSelectionModifiers == .shift
        defer {
            if isTrackingShiftPress {
                isTrackingShiftPress = false
                onSelectionTrackingEnded?()
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?(indexPathForItem(at: convert(event.locationInWindow, from: nil)))
    }
    override func rightMouseDown(with event: NSEvent) {
        let scroll = enclosingScrollView as? WallpaperGridScrollView
        scroll?.beginContextMenu(at: event.locationInWindow)
        defer { scroll?.endContextMenu() }
        super.rightMouseDown(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    private var canSelectAll: Bool {
        isSelectable && onSelectAll != nil && permitsSelectAll?() != false
            && numberOfSections > 0 && numberOfItems(inSection: 0) > 0
            && window?.isKeyWindow == true && window?.attachedSheet == nil
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectAll(_:)) { return canSelectAll }
        return menuItem.action == #selector(deselectAll(_:)) && isSelectable
    }
    override func selectAll(_ sender: Any?) { if canSelectAll { onSelectAll?() } }
}

final class WallpaperLibraryGridHeader: NSView, NSCollectionViewElement {
    func setContent(_ content: NSView?) {
        guard subviews.first !== content else { return }
        subviews.forEach { $0.removeFromSuperview() }
        guard let content else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

/// Native visibility callbacks include ancestor hiding and reparenting; they
/// revoke viewport consumers even when no collection display event occurs.
final class WallpaperLibraryGridRootView: NSView {
    var onVisibilityChanged: (() -> Void)?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); onVisibilityChanged?() }
    override func viewDidHide() { super.viewDidHide(); onVisibilityChanged?() }
    override func viewDidUnhide() { super.viewDidUnhide(); onVisibilityChanged?() }
}

extension NSEvent {
    var wallpaperSelectionModifiers: ModifierFlags {
        modifierFlags.intersection([.command, .control, .option, .shift])
    }
}
