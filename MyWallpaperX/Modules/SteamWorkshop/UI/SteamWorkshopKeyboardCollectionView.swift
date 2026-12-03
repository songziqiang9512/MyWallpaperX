import AppKit

protocol SteamWorkshopKeyboardDelegate: AnyObject {
    func steamWorkshopCollectionView(_ collectionView: SteamWorkshopKeyboardCollectionView, handleKey event: NSEvent) -> Bool
}

final class SteamWorkshopKeyboardCollectionView: NSCollectionView {
    enum SelectionAction { case single, toggle, focus, extend }

    private let selection: WallpaperLibrarySelectionBinding
    private var rangeAnchor: (reference: WallpaperReference, sessionID: UUID)?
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
    var primaryClickHandler: ((WallpaperReference, Int, NSEvent.ModifierFlags) -> Bool)?
    private var pressed: (reference: WallpaperReference?, sessionID: UUID, modifiers: NSEvent.ModifierFlags)?

    init(selection: WallpaperLibrarySelectionBinding) {
        self.selection = selection
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @discardableResult
    func select<C: RandomAccessCollection>(at index: C.Index, in order: C, action: SelectionAction) -> Bool
        where C.Element == WallpaperReference {
        var next = selectionState
        let reference = order[index]
        var anchor: WallpaperReference?
        switch action {
        case .single:
            next.references = [reference]
        case .toggle:
            if next.references.remove(reference) == nil { next.references.insert(reference) }
        case .focus:
            break
        case .extend:
            let start = rangeAnchor.flatMap { $0.sessionID == next.sessionID ? $0.reference : nil }
            let range = next.range(to: index, in: order, from: start)
            next.references = range.references
            next.isSelecting = true
            anchor = range.anchor
        }
        next.focusedReference = reference
        return publishSelection(next, anchor: anchor)
    }

    func reconcileSelection(contains: (WallpaperReference) -> Bool, fallbackFocus: WallpaperReference? = nil) {
        var next = selectionState
        next.references = next.references.filter(contains)
        if let focus = next.focusedReference, !contains(focus) { next.focusedReference = fallbackFocus }
        let anchor = rangeAnchor.flatMap {
            $0.sessionID == next.sessionID && next.references.contains($0.reference) ? $0.reference : nil
        }
        _ = publishSelection(next, anchor: anchor)
    }

    func selectedReferences(in order: some Sequence<WallpaperReference>) -> [WallpaperReference] {
        let references = selectionState.references
        return references.isEmpty ? [] : order.filter(references.contains)
    }

    func clearSelection(keepingMode: Bool = false) {
        let current = selectionState
        _ = publishSelection(.init(sessionID: current.sessionID, isSelecting: keepingMode && current.isSelecting))
    }

    @discardableResult
    private func publishSelection(_ next: WallpaperLibrarySelectionState, anchor: WallpaperReference? = nil) -> Bool {
        let previous = selectionState
        guard let receipt = selection.commit(next) else { return false }
        rangeAnchor = anchor.map { ($0, receipt) }
        if receipt != previous.sessionID { onSelectionChanged?() }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown else {
            super.mouseDown(with: event)
            return
        }
        let path = cardIndexPath(at: convert(event.locationInWindow, from: nil))
        pressed = (path.flatMap { referenceAt?($0) }, selectionState.sessionID, event.modifierFlags)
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
            _ = primaryClickHandler?(released, event.clickCount, pressed.modifiers)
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
