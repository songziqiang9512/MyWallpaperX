import AppKit

protocol SteamWorkshopKeyboardDelegate: AnyObject {
    func steamWorkshopCollectionView(_ collectionView: SteamWorkshopKeyboardCollectionView, handleKey event: NSEvent) -> Bool
}

final class SteamWorkshopKeyboardCollectionView: NSCollectionView {

    private let selection: WallpaperLibrarySelectionBinding
    var selectionState: WallpaperLibrarySelectionState { selection.current() }
    var onSelectionChanged: (() -> Void)?
    weak var keyboardDelegate: SteamWorkshopKeyboardDelegate?
    var onBackgroundLeftClick: (() -> Void)?
    var accessibleItemsProvider: (() -> [Any])?
    override func accessibilityChildren() -> [Any]? { accessibleItemsProvider?() ?? super.accessibilityChildren() }
    override func isAccessibilityElement() -> Bool { accessibleItemsProvider != nil || super.isAccessibilityElement() }
    override func accessibilityRole() -> NSAccessibility.Role? { accessibleItemsProvider != nil ? .list : super.accessibilityRole() }
    var contextMenuProvider: ((IndexPath?) -> NSMenu?)?
    var referenceAt: ((IndexPath) -> WallpaperReference?)?
    var primaryClickHandler: ((WallpaperReference, Int) -> Bool)?
    private var pressed: (reference: WallpaperReference?, sessionID: UUID)?

    init(selection: WallpaperLibrarySelectionBinding) {
        self.selection = selection
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @discardableResult
    func select(_ reference: WallpaperReference, focusOnly: Bool = false) -> Bool {
        var next = selectionState
        if !focusOnly { next.references = [reference] }
        next.focusedReference = reference
        return publishSelection(next)
    }

    func reconcileSelection(contains: (WallpaperReference) -> Bool, fallbackFocus: WallpaperReference? = nil) {
        var next = selectionState
        next.references = next.references.filter(contains)
        if let focus = next.focusedReference, !contains(focus) { next.focusedReference = fallbackFocus }
        _ = publishSelection(next)
    }

    func clearSelection() {
        _ = publishSelection(.init(sessionID: selectionState.sessionID))
    }

    private func publishSelection(_ next: WallpaperLibrarySelectionState) -> Bool {
        let previous = selectionState
        guard let receipt = selection.commit(next) else { return false }
        if receipt != previous.sessionID { onSelectionChanged?() }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown else {
            super.mouseDown(with: event)
            return
        }
        let path = cardIndexPath(at: convert(event.locationInWindow, from: nil))
        pressed = (path.flatMap { referenceAt?($0) }, selectionState.sessionID)
        // Selection is owned by the grid. Do not enter NSCollectionView's
        // selection tracking loop, which may consume mouseUp internally.
    }

    override func mouseUp(with event: NSEvent) {
        guard event.type == .leftMouseUp, let pressed else {
            super.mouseUp(with: event)
            return
        }
        self.pressed = nil
        guard pressed.sessionID == selectionState.sessionID else { return }
        let path = cardIndexPath(at: convert(event.locationInWindow, from: nil))
        let released = path.flatMap { referenceAt?($0) }
        guard released == pressed.reference else { return }
        if let released {
            _ = primaryClickHandler?(released, event.clickCount)
        } else if path == nil {
            onBackgroundLeftClick?()
        }
    }

    /// indexPathForItem(at:) uses hit testing. Our hitTest intentionally returns
    /// the collection for card content, so resolve identity from layout instead.
    func cardIndexPath(at point: NSPoint) -> IndexPath? {
        let rect = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        return collectionViewLayout?.layoutAttributesForElements(in: rect).first {
            $0.representedElementCategory == .item && $0.frame.contains(point)
        }?.indexPath
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var candidate: NSView? = hit
        while let view = candidate, view !== self {
            // Card images/labels must reach the collection's single click owner.
            // Embedded action buttons and editable controls keep native tracking.
            if view is NSButton || (view as? NSTextField)?.isEditable == true {
                return hit
            }
            candidate = view.superview
        }
        return self
    }

    override func keyDown(with event: NSEvent) {
        if keyboardDelegate?.steamWorkshopCollectionView(self, handleKey: event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = cardIndexPath(at: point)
        return contextMenuProvider?(indexPath)
    }

    override func rightMouseDown(with event: NSEvent) {
        let scroll = enclosingScrollView as? WallpaperGridScrollView
        scroll?.beginContextMenu(at: event.locationInWindow)
        defer { scroll?.endContextMenu() }
        super.rightMouseDown(with: event)
    }

}
