import AppKit
import QuartzCore

// Native batch execution remains intact; only its completed delivery and the
// existing Reduce Motion preference are controlled in the compiled test copy.
@MainActor enum WallpaperLibraryGridAnimationProbe {
    static var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    static var holding = false
    static var arrivals = 0
    private(set) static var inFlight = 0
    static var pending: [() -> Void] = []
    static func wrap(_ completion: @escaping (Bool) -> Void) -> (Bool) -> Void {
        inFlight += 1
        return { finished in
            arrivals += 1
            let deliver = { completion(finished); inFlight -= 1 }
            if holding { pending.append(deliver) }
            else { deliver() }
        }
    }
    static func release() {
        holding = false
        let callbacks = pending
        pending = []
        callbacks.forEach { $0() }
    }
}

private final class GridAnimationCell: NSCollectionViewItem {
    let label = NSTextField(labelWithString: "")
    override func loadView() {
        view = WallpaperCardInteractionView()
        view.wantsLayer = true
        view.addSubview(label)
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        label.frame = view.bounds.insetBy(dx: 12, dy: 12)
    }
}
private final class GridAnimationUnavailableCell: NSCollectionViewItem {
    override func loadView() { view = WallpaperCardInteractionView() }
}

@MainActor enum WallpaperLibraryGridAnimationChecks {
    static func settleNativeChanges(_ grid: WallpaperLibraryGridController) {
        CATransaction.flush()
        let deadline = Date().addingTimeInterval(3)
        while WallpaperLibraryGridAnimationProbe.inFlight > 0, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(WallpaperLibraryGridAnimationProbe.inFlight == 0, "native collection batch did not finish")
        grid.view.layoutSubtreeIfNeeded(); grid.collection.layoutSubtreeIfNeeded()
    }
    static func run(values: [WallpaperContentItem]) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        let systemMotion = WallpaperLibraryGridAnimationProbe.reduceMotion
        defer { WallpaperLibraryGridAnimationProbe.reduceMotion = systemMotion }
        WallpaperLibraryGridAnimationProbe.reduceMotion = false
        let initial = Array(values.prefix(9)), reuse = NSUserInterfaceItemIdentifier("grid-reflow-proof")
        let unavailable = NSUserInterfaceItemIdentifier("grid-reflow-unavailable")
        var leases: [ObjectIdentifier: WallpaperReference] = [:]
        var demand: [WallpaperReference] = []
        let grid = WallpaperLibraryGridController { collection, path, item, _ in
            if item.publishedAvailability == .unavailable { return collection.makeItem(withIdentifier: unavailable, for: path) }
            let cell = collection.makeItem(withIdentifier: reuse, for: path) as! GridAnimationCell
            cell.label.stringValue = item.title
            return cell
        }
        grid.loadViewIfNeeded()
        grid.collection.register(GridAnimationCell.self, forItemWithIdentifier: reuse)
        grid.collection.register(GridAnimationUnavailableCell.self, forItemWithIdentifier: unavailable)
        var probed = Set<WallpaperReference>(), focused = Set<WallpaperReference>()
        grid.needsCellReplacement = { cell, item in
            probed.insert(item.reference)
            return (cell is GridAnimationUnavailableCell) != (item.publishedAvailability == .unavailable)
        }
        grid.updateCell = { cell, item, state in
            if state.isFocused { focused.insert(item.reference) }
            (cell as? GridAnimationCell)?.label.stringValue = item.title
        }
        grid.setCellVisible = { cell, state in
                let visible = state != nil
            if visible, let ref = cell.representedObject as? WallpaperReference { leases[ObjectIdentifier(cell)] = ref }
            else { leases.removeValue(forKey: ObjectIdentifier(cell)) }
        }
        grid.onViewport = { visible, nearby, _ in demand = (visible + nearby).map(\.reference) }
        let window = NSWindow(contentViewController: grid)
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 900, height: 700))
        window.contentView?.wantsLayer = true
        window.makeKeyAndOrderFront(nil)
        defer { WallpaperLibraryGridAnimationProbe.release(); window.orderOut(nil); window.close() }
        func settle(_ seconds: TimeInterval = 0.3) {
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            grid.collection.layoutSubtreeIfNeeded()
        }
        var selection = WallpaperLibrarySelectionState(references: [initial[2].reference], focusedReference: initial[2].reference)
        selection.isSelecting = true
        func publish(_ items: [WallpaperContentItem], page: WallpaperLibraryPage = .recent) {
            grid.update(page: page, items: items, selection: selection, preferredColumns: 5,
                permitsDragging: true, scrollAnchor: nil)
        }
        func cells() -> [WallpaperReference: NSCollectionViewItem] {
            Dictionary(uniqueKeysWithValues: grid.collection.visibleItems().compactMap { cell in
                (cell.representedObject as? WallpaperReference).map { ($0, cell) }
            })
        }
        func frames(_ cells: [WallpaperReference: NSCollectionViewItem]) -> [WallpaperReference: NSRect] {
            cells.mapValues { cell in
                if let frame = cell.view.layer?.presentation()?.frame { return grid.collection.convert(frame, from: cell.view.superview) }
                return grid.collection.convert(cell.view.bounds, from: cell.view)
            }
        }
        func identitiesMatch(_ expected: [WallpaperContentItem]) -> Bool {
            grid.collection.numberOfItems(inSection: 0) == expected.count && grid.items == expected
                && grid.collection.visibleItems().allSatisfy { cell in
                    guard let path = grid.collection.indexPath(for: cell), expected.indices.contains(path.item) else { return false }
                    return cell.representedObject as? WallpaperReference == expected[path.item].reference
                }
        }
        publish(initial); settle(0.05)
        let mounted = cells(), startFrames = frames(mounted), initialArrivals = WallpaperLibraryGridAnimationProbe.arrivals
        checks["reflow-first-publication-does-not-animate-or-create-another-state-owner"] = mounted.count == initial.count && initialArrivals == 0
        let originalSelection = selection
        selection = .init(references: [initial[1].reference], focusedReference: initial[1].reference)
        probed.removeAll(); focused.removeAll()
        publish(initial)
        checks["shared-rows-still-probe-visible-classes-and-refresh-focus"] = probed == Set(mounted.keys)
            && focused == selection.references && grid.selection == selection
            && grid.collection.selectionIndexPaths == [IndexPath(item: 1, section: 0)]
        selection = originalSelection
        publish(initial)
        let reordered = [initial.last!] + Array(initial.dropLast())
        WallpaperLibraryGridAnimationProbe.holding = true
        publish(reordered)
        let updated = reordered.map { item in
            WallpaperContentItem(reference: item.reference, providerReference: item.providerReference, locator: item.locator,
                title: "切换中 " + item.title, kind: item.kind, publishedAvailability: item.publishedAvailability,
                capabilities: item.capabilities, metadata: item.metadata, acquisition: item.acquisition, update: item.update, aliases: item.aliases)
        }
        publish(updated)
        checks["reflow-pending-action-feedback-is-immediate-while-native-move-is-running"] = cells().count == mounted.count && cells().allSatisfy { ref, cell in
            cell === mounted[ref] && (cell as? GridAnimationCell)?.label.stringValue.hasPrefix("切换中 ") == true
        }
        var intermediate = false
        CATransaction.flush()
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            for (ref, cell) in mounted {
                guard let before = startFrames[ref], let current = frames([ref: cell])[ref],
                      let path = grid.collection.indexPath(for: cell),
                      let final = grid.collection.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame else { continue }
                let dx = final.midX - before.midX, dy = final.midY - before.midY
                let distance = dx * dx + dy * dy
                let progress = distance > 1 ? ((current.midX - before.midX) * dx + (current.midY - before.midY) * dy) / distance : 0
                if progress > 0.01, progress < 0.99 { intermediate = true }
            }
        }
        checks["reflow-recent-success-has-a-real-intermediate-native-frame"] = intermediate
        settle(0.2)
        checks["reflow-native-completion-can-be-held-after-appkit-finishes"] = WallpaperLibraryGridAnimationProbe.pending.count == 1
        grid.collection.cancelSelectionTracking = false
        let panFrame = grid.collection.collectionViewLayout!.layoutAttributesForItem(at: .init(item: 0, section: 0))!.frame
        grid.collection.onBoxSelection?(.init(item: 0, section: 0), panFrame, false)
        selection = .init(); selection.isSelecting = true
        publish(Array(updated.dropFirst()))
        grid.collection.onBoxSelection?(.init(item: 0, section: 0), panFrame, true)
        checks["reflow-foreign-session-retires-live-pan-before-queued-topology-finishes"] = grid.collection.cancelSelectionTracking
            && grid.selection == selection && WallpaperLibraryGridAnimationProbe.pending.count == 1
        publish(updated) // Undo before completion must supersede the queued deletion.
        WallpaperLibraryGridAnimationProbe.release(); settle()
        checks["reflow-delete-undo-during-move-keeps-latest-model-and-surviving-cells"] = identitiesMatch(updated)
            && cells().allSatisfy { $0.value === mounted[$0.key] }
            && grid.selection.references == selection.references
        let reverse = Array(updated.reversed())
        let replaceReference = updated[0].reference
        let replacement = reverse.map { item in
            WallpaperContentItem(reference: item.reference, providerReference: item.providerReference, locator: item.locator,
                title: item.title, kind: item.kind, publishedAvailability: item.reference == replaceReference ? .unavailable : item.publishedAvailability,
                capabilities: item.capabilities, metadata: item.metadata, acquisition: item.acquisition, update: item.update, aliases: item.aliases)
        }
        WallpaperLibraryGridAnimationProbe.holding = true
        publish(reverse); settle()
        let changedOwner = reverse[1].reference
        let pendingRows = reverse.reversed().map { item in
            WallpaperContentItem(reference: item.reference,
                providerReference: item.reference == changedOwner ? reverse[2].providerReference : item.providerReference,
                locator: item.locator, title: "Queued " + item.title, kind: item.kind,
                publishedAvailability: item.publishedAvailability, capabilities: item.capabilities,
                metadata: item.metadata, acquisition: item.acquisition, update: item.update, aliases: item.aliases)
        }
        publish(pendingRows)
        let pendingCells = cells()
        checks["reflow-queued-order-keeps-native-positions-and-owner-until-completion"] =
            grid.items.count == reverse.count && zip(grid.items, reverse).allSatisfy {
                $0.reference == $1.reference && $0.providerReference == $1.providerReference
            }
        checks["reflow-queued-feedback-follows-surviving-reference-not-incoming-index"] = reverse.allSatisfy { previous in
            let expected = previous.reference == changedOwner ? previous.title : "Queued " + previous.title
            return (pendingCells[previous.reference] as? GridAnimationCell)?.label.stringValue == expected
        }
        publish(replacement)
        checks["reflow-real-cell-replacement-does-not-nest-reload-inside-running-batch"] = cells()[replaceReference] is GridAnimationCell
            && WallpaperLibraryGridAnimationProbe.pending.count == 1
        WallpaperLibraryGridAnimationProbe.release(); settle()
        checks["reflow-queued-real-cell-replacement-installs-the-current-provider-view"] = identitiesMatch(replacement)
            && cells()[replaceReference] is GridAnimationUnavailableCell
        publish(updated); settle()
        let beforeMutation = cells()
        let inserted = values[9]
        let changed = Array(updated.dropFirst(2)) + [inserted]
        WallpaperLibraryGridAnimationProbe.holding = true
        publish(changed); settle()
        checks["reflow-add-remove-uses-native-batch-without-reloading-survivors"] = identitiesMatch(changed)
            && changed.dropLast().allSatisfy { cells()[$0.reference] === beforeMutation[$0.reference] }
        let final = Array(values[20..<24])
        selection = .init(references: [final[1].reference], focusedReference: final[1].reference)
        let staleActivation = (grid.collection.item(at: .init(item: 0, section: 0))!.view as! WallpaperCardInteractionView).onAccessibilityActivate!
        publish([], page: .favorites)
        checks["reflow-queued-foreign-page-immediately-revokes-old-input-and-thumbnail-lease"] = !staleActivation()
            && !grid.select([changed[0].reference], focus: changed[0].reference)
            && grid.collectionView(grid.collection, pasteboardWriterForItemAt: .init(item: 0, section: 0)) == nil
            && leases.isEmpty && demand.isEmpty
        publish(final, page: .images)
        WallpaperLibraryGridAnimationProbe.release(); settle()
        checks["reflow-old-completion-never-overwrites-latest-page-selection-count-or-leases"] = identitiesMatch(final)
            && grid.collection.selectionIndexPaths == [IndexPath(item: 1, section: 0)]
            && Set(leases.values).isSubset(of: Set(final.map(\.reference)))
            && Set(demand).isSubset(of: Set(final.map(\.reference)))
        WallpaperLibraryGridAnimationProbe.reduceMotion = true
        grid.update(page: .images, items: Array(final.reversed()), selection: selection, preferredColumns: 5,
            permitsDragging: true, scrollAnchor: nil)
        settle(0.04)
        checks["reflow-reduce-motion-settles-native-order-without-delayed-callback"] = identitiesMatch(Array(final.reversed()))
            && WallpaperLibraryGridAnimationProbe.pending.isEmpty
        grid.update(page: .images, items: [], selection: .init(), preferredColumns: 5, permitsDragging: true, scrollAnchor: nil)
        settle(0.04)
        checks["reflow-empty-deletion-retires-all-native-cells-and-thumbnail-demand"] = identitiesMatch([])
            && leases.isEmpty && demand.isEmpty
        let destination = values[38].reference
        let located = WallpaperLibrarySelectionState(references: [destination], focusedReference: destination)
        grid.update(page: .downloads, items: values, selection: located, preferredColumns: 5,
                    permitsDragging: false, scrollAnchor: nil)
        settle(0.04)
        let initialViewport = grid.scrollView.gridViewportRect
        grid.centerSelection(destination, page: .downloads, session: located.sessionID, transitioning: true)
        settle(0.35)
        let path = IndexPath(item: 38, section: 0)
        let targetCenter = grid.collection.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame.midY
        let centeredViewport = grid.scrollView.gridViewportRect
        checks["locate-centers-the-selected-card-in-the-native-viewport"] = grid.collection.selectionIndexPaths == [path]
            && centeredViewport.midY > initialViewport.midY
            && targetCenter.map { abs($0 - centeredViewport.midY) < 2 } == true

        WallpaperLibraryGridAnimationProbe.reduceMotion = false
        selection = .init()
        publish(values, page: .pixiv); settle(0.04)
        WallpaperLibraryGridAnimationProbe.holding = true
        publish(Array(values.reversed()), page: .pixiv); settle()
        let anchor = values[20].reference
        var scrollIntent: UUID? = UUID(), receipts: [String] = []
        func restore(_ intent: UUID?, name: String) {
            grid.update(page: .pixiv, items: values, selection: selection, preferredColumns: 5,
                permitsDragging: false, scrollAnchor: anchor, scrollOffset: 37,
                scrollAtTop: false, resetScroll: intent != nil, animatesStructure: false) {
                    receipts.append(name)
                    if scrollIntent == intent { scrollIntent = nil }
                }
        }
        restore(scrollIntent, name: "superseded")
        restore(scrollIntent, name: "accepted")
        checks["queued-scroll-intent-is-not-acknowledged-before-native-apply"] =
            WallpaperLibraryGridAnimationProbe.pending.count == 1 && scrollIntent != nil && receipts.isEmpty
        WallpaperLibraryGridAnimationProbe.release(); settle(0.05)
        let anchorTop = grid.collection.collectionViewLayout?.layoutAttributesForItem(at: .init(item: 20, section: 0))?.frame.minY
        checks["latest-queued-scroll-intent-is-acknowledged-once-and-restored"] =
            receipts == ["accepted"] && scrollIntent == nil && identitiesMatch(values)
            && anchorTop.map { abs($0 - grid.scrollView.gridViewportRect.minY - 37) < 2 } == true

        func verifyRouteHandoff(supersede: Bool) {
            publish(values, page: .pixiv); settle(0.04)
            WallpaperLibraryGridAnimationProbe.holding = true
            publish(Array(values.reversed()), page: .pixiv); settle()
            var settledPages: [WallpaperLibraryPage] = []
            grid.onPageTransitionFinished = { [weak grid] in
                if let page = grid?.page { settledPages.append(page) }
            }
            defer { grid.onPageTransitionFinished = nil }
            let imageRows = Array(values.prefix(7)), downloadRows = Array(values.suffix(8))
            func route(_ page: WallpaperLibraryPage, _ items: [WallpaperContentItem]) {
                grid.transitionPage {
                    grid.update(page: page, items: items, selection: .init(), preferredColumns: 5,
                                permitsDragging: false, scrollAnchor: nil, scrollAtTop: true,
                                resetScroll: true, animatesStructure: false)
                }
            }
            route(.images, imageRows)
            if supersede { route(.downloads, downloadRows) }
            // Waiting while the native receipt remains held also lets the old
            // first poll run; the route cannot install any rows at this point.
            settle(0.03)
            let wasWaitingForNativeReceipt = WallpaperLibraryGridAnimationProbe.pending.count == 1
                && grid.isPageTransitioning && settledPages.isEmpty && grid.page == .pixiv
            let expected: WallpaperLibraryPage = supersede ? .downloads : .images
            var observedNextMainTurn: Bool?
            WallpaperLibraryGridAnimationProbe.release()
            DispatchQueue.main.async {
                observedNextMainTurn = !grid.isPageTransitioning && settledPages == [expected]
                    && identitiesMatch(supersede ? downloadRows : imageRows)
            }
            settle(0.12)
            let name = supersede ? "superseded" : "single"
            checks["route-handoff-" + name + "-waits-for-native-receipt"] = wasWaitingForNativeReceipt
            checks["route-handoff-" + name + "-settles-on-next-main-turn"] =
                observedNextMainTurn == true && settledPages == [expected]
        }
        verifyRouteHandoff(supersede: false)
        verifyRouteHandoff(supersede: true)

        let opaque = [
            WallpaperReference(provider: .videoLibrary, sourceID: "é"),
            WallpaperReference(provider: .videoLibrary, sourceID: "e\u{301}"),
            WallpaperReference(provider: .staticImageLibrary, sourceID: "é"),
            WallpaperReference(provider: .videoLibrary, sourceID: "a\0z"),
            WallpaperReference(provider: .videoLibrary, sourceID: "")
        ]
        let cards = opaque.map { ref in
            WallpaperContentItem(reference: ref, providerReference: ref, locator: .init(mediaKind: .video),
                title: "Box", kind: .video, publishedAvailability: .available,
                capabilities: [.inspect], metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
        }
        selection = .init(references: [opaque[2], opaque[4]], isSelecting: true)
        publish(cards, page: .images)
        settle(0.04)
        grid.collection.cancelSelectionTracking = false
        let first = IndexPath(item: 0, section: 0)
        let third = IndexPath(item: 2, section: 0)
        let hit = grid.collection.collectionViewLayout!.layoutAttributesForItem(at: first)!.frame.insetBy(dx: 4, dy: 4)
        let full = opaque.indices.reduce(hit) { area, i in
            area.union(grid.collection.collectionViewLayout!.layoutAttributesForItem(at: .init(item: i, section: 0))!.frame)
        }
        grid.collection.onBoxSelection?(first, full, false)
        checks["box-preserves-provider-and-opaque-identity-but-rejects-empty-ids"] =
            grid.selection.references == Set(opaque.prefix(4))
        grid.collection.onBoxSelection?(first, hit, true)
        checks["narrow-box-reuses-initial-selection-instead-of-accumulating"] =
            grid.selection.references == [opaque[0], opaque[2]] && grid.collection.selectionIndexPaths == [first, third]
        grid.collection.onBoxSelection?(first, hit, true)
        checks["subtractive-box-keeps-focus-distinct-from-single-native-selection"] =
            grid.selection.references == [opaque[2]] && grid.selection.focusedReference == opaque[0]
            && grid.collection.selectionIndexPaths == [third]
        return checks
    }
}
