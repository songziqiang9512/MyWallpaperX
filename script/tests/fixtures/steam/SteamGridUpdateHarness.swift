import AppKit
import Combine

struct GridEntry: Equatable { let id: String; var title: String = "Wallpaper" }
typealias SteamWorkshopBrowserItem = GridEntry
typealias SteamWorkshopDownloadRecord = GridEntry
@MainActor final class GridService {
    enum BrowserState { case loading, loaded }
    var browserState = BrowserState.loaded
    var navigationVersion = 0
    var isBrowsingAuthorWorkshop = false
    var previewReloadToken = 0
    func latestDownloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { nil }
    @Published var displayedBrowserItems: [GridEntry] = []
    @Published var browserLoadMoreFailureMessage: String?
    @Published var isLoadingMoreBrowserItems = false
    @Published var hasMoreBrowserItems = false
    @Published var pendingBrowserScrollRestoreOffset: CGFloat?
    var onConsume: (() -> Void)?
    func consumePendingBrowserScrollRestoreOffset() { onConsume?(); pendingBrowserScrollRestoreOffset = nil }
}

enum GridSection { case main, status }
@MainActor final class ProbeDataSource {
    let source: NSCollectionViewDiffableDataSource<GridSection, String>
    var holdCompletions = false
    var heldCompletions: [() -> Void] = []
    var submissions: [[String]] = []
    init(_ source: NSCollectionViewDiffableDataSource<GridSection, String>) { self.source = source }
    func snapshot() -> NSDiffableDataSourceSnapshot<GridSection, String> { source.snapshot() }
    func itemIdentifier(for path: IndexPath) -> String? { source.itemIdentifier(for: path) }
    func indexPath(for id: String) -> IndexPath? { source.indexPath(for: id) }
    func apply(_ snapshot: NSDiffableDataSourceSnapshot<GridSection, String>, animatingDifferences: Bool,
               completion: @escaping () -> Void) {
        submissions.append(snapshot.itemIdentifiers.filter { $0 != SteamWorkshopBrowserFooterSupport.itemID })
        source.apply(snapshot, animatingDifferences: animatingDifferences) { [weak self] in
            if let self, self.holdCompletions { self.heldCompletions.append(completion) }
            else { completion() }
        }
    }
    func release() {
        holdCompletions = false
        let callbacks = heldCompletions
        heldCompletions.removeAll()
        callbacks.forEach { $0() }
    }
}
final class GridCell: NSCollectionViewItem {
    override func loadView() {
        let label = NSTextField(labelWithString: "")
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.5).cgColor
        view = label
    }
}

@MainActor class GridProbe: NSView {
    let listThumbnailTintSource = ListThumbnailTintSource()
    typealias Section = GridSection
    let service = GridService()
    let scrollView = WallpaperGridScrollView()
    let selectionProbe = WallpaperLibrarySelectionProbe()
    lazy var selection = selectionProbe.binding
    lazy var collectionView = SteamWorkshopKeyboardCollectionView(selection: selection)
    let flowLayout: NSCollectionViewFlowLayout = {
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = WallpaperLibraryGridMetrics.horizontalSpacing
        layout.minimumLineSpacing = WallpaperLibraryGridMetrics.verticalSpacing
        layout.sectionInset = SteamWorkshopGridLayoutSupport.sectionInset
        return layout
    }()
    var keyboardFocusedID: String? { selectionProbe.state.focusedReference?.sourceID }
    var focusScrolls = 0
    lazy var dataSource = ProbeDataSource(NSCollectionViewDiffableDataSource<Section, String>(collectionView: collectionView) { _, _, id in
        let cell = GridCell()
        (cell.view as? NSTextField)?.stringValue = id
        return cell
    })
    override init(frame: NSRect) {
        super.init(frame: frame)
        collectionView.collectionViewLayout = flowLayout
        collectionView.dataSource = dataSource.source
        flowLayout.itemSize = NSSize(width: 100, height: 100)
        scrollView.frame = bounds
        scrollView.hasVerticalScroller = false
        scrollView.documentView = collectionView
        addSubview(scrollView)
    }
    required init?(coder: NSCoder) { nil }
    func scrollToItem(_ id: String) { focusScrolls += 1 }
    func actualIDs() -> [String] { dataSource.snapshot().itemIdentifiers.filter { $0 != SteamWorkshopBrowserFooterSupport.itemID } }
    func reflowIsInOrder() -> Bool {
        let frames = actualIDs().enumerated().compactMap { index, _ in
            flowLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
        }
        return frames.count == actualIDs().count && zip(frames, frames.dropFirst()).allSatisfy { a, b in
            b.minY > a.minY || (b.minY == a.minY && b.minX > a.minX)
        }
    }
}

@MainActor final class BrowserProbe: GridProbe, NSCollectionViewDelegateFlowLayout {
    typealias AppKitSteamWorkshopBrowserItem = GridCell
    var itemsByID = SteamWorkshopGridItems()
    var orderedIDs: [String] { itemsByID.orderedIDs }
    var metadataIDs: [String] = []
    var footerState = SteamWorkshopBrowserFooterSupport.State.hidden
    var pendingItems: [GridEntry]?
    var isItemsApplyScheduled = false
    var applyingSnapshotCount = 0
    var isApplyingSnapshot: Bool { applyingSnapshotCount > 0 }
    let cardTransitions = GridCardTransitionController()
    // BROWSER_RECEIPT
    var onContentCommitted: (() -> Void)?
    var pendingLayoutItemSizeUpdate = false
    var hasResolvedInitialItemSize = true
    var cancellables = Set<AnyCancellable>()
    func bind() {
        collectionView.delegate = self
        // BROWSER_BINDINGS
    }
    @discardableResult func updateLayoutItemSize() -> Bool { hasResolvedInitialItemSize }
    func scheduleLayoutItemSizeUpdate() {}
    func updateBrowserScrollMetrics() {}
    func prioritizeVisibleItemsForHydration() {}
    func schedulePreviewPrefetch() {}
    func checkLoadMore() {}
    func configureCell(_ cell: GridCell, for id: String) { metadataIDs.append(id) }
    func reloadVisibleItems() {}
    func configureVisibleFooterIfNeeded() {}
    // BROWSER_METHODS
}

@MainActor final class AuthorReturnProbe {
    let gridView: BrowserProbe
    var service: GridService { gridView.service }
    var authorTransitionPending = true
    var authorTransitionWatchdog: DispatchWorkItem?
    init(_ gridView: BrowserProbe) { self.gridView = gridView }
    func prepare() {
        let watchdog = DispatchWorkItem {}
        authorTransitionWatchdog = watchdog
        clearGridForAuthorTransition(allowRestoredRows: true, watchdog: watchdog)
    }
    // AUTHOR_CLEAR
}

@main struct SteamGridUpdateHarness {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 700, height: 340),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 340))
        window.contentView = root
        window.orderFrontRegardless()
        let browser = BrowserProbe(frame: NSRect(x: 0, y: 0, width: 340, height: 320))
        root.addSubview(browser)
        browser.bind()
        let all = (1...36).map { GridEntry(id: String(format: "%02d", $0)) }
        var checks: [String: Bool] = [:]
        func pump(_ condition: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(4)
            while !condition(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            root.layoutSubtreeIfNeeded()
            return condition()
        }
        func idle() -> Bool {
            !browser.isApplyingSnapshot && !browser.isItemsApplyScheduled && browser.pendingItems == nil
        }
        func update(_ entries: [GridEntry]) {
            browser.service.displayedBrowserItems = entries
        }
        func capture(_ name: String) throws {
            guard let path = ProcessInfo.processInfo.environment["MWX_STEAM_GRID_PROOF_DIR"] else { return }
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            root.layoutSubtreeIfNeeded()
            if let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
        update(Array(all.prefix(3)))
        update(all)
        checks["sameTurnUpdatesCoalesceToLatest"] = browser.actualIDs().isEmpty
            && pump { idle() && browser.actualIDs() == all.map(\.id) }
        // A source publisher can change before a previously scheduled
        // native submission. The older layout must not reach AppKit first.
        let priorSubmissions = browser.dataSource.submissions.count
        let expired = Array(all.prefix(3))
        update(expired)
        browser.applyItems(expired)
        var current = all
        current[0].title = "New authoritative publication"
        update(current)
        checks["differentRowsSupersededBeforeApplyNeverSubmitTheOldTopology"] = pump {
            idle() && browser.itemsByID["01"] == current.first
        } && !browser.dataSource.submissions.dropFirst(priorSubmissions).contains(expired.map(\.id))
        update(all)
        _ = pump { idle() && browser.itemsByID["01"] == all.first }
        browser.metadataIDs.removeAll()
        browser.collectionView.layoutSubtreeIfNeeded()
        let visible = Set(browser.collectionView.indexPathsForVisibleItems().compactMap { browser.dataSource.itemIdentifier(for: $0) })
        let hydration = "sameOrderHydrationPublishesAllRowsButReconfiguresOnlyChangedVisibleCards"
        if let front = all.firstIndex(where: { visible.contains($0.id) }),
           let back = all.lastIndex(where: { !visible.contains($0.id) }) {
            var hydrated = all
            hydrated[front].title = "Visible update"
            hydrated[back].title = "Offscreen update"
            update(hydrated)
            checks[hydration] = pump { idle() && browser.itemsByID[all[back].id] == hydrated[back] }
                && browser.itemsByID[all[front].id] == hydrated[front] && browser.metadataIDs == [all[front].id]
        } else { checks[hydration] = false }
        if let offscreen = all.lastIndex(where: { !visible.contains($0.id) }) {
            var offscreenOnly = browser.itemsByID.rows
            let before = browser.metadataIDs.count
            offscreenOnly[offscreen].title = "Latest while offscreen"
            update(offscreenOnly)
            checks["offscreenHydrationUpdatesRowWithoutReconfiguringAnyCard"] = pump {
                idle() && browser.itemsByID[all[offscreen].id] == offscreenOnly[offscreen]
            } && browser.metadataIDs.count == before
        } else { checks["offscreenHydrationUpdatesRowWithoutReconfiguringAnyCard"] = false }
        browser.focusItem(at: 15, action: .focus)
        browser.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: 330))
        try capture("before-removal")
        let browserScrolls = browser.focusScrolls
        let removed = all.filter { $0.id != "16" }
        update(removed)
        checks["singleRemovalCompletes"] = pump { idle() && browser.actualIDs() == removed.map(\.id) }
        checks["removedFocusMovesToAdjacentSurvivor"] = browser.keyboardFocusedID == "17"
        checks["removalNeverScrollsFocusToFirstCard"] = browser.focusScrolls == browserScrolls
        checks["browserNativeGridReflowsInOriginalOrder"] = browser.reflowIsInOrder()
        try capture("after-removal")
        // Delay the production completion after native completion to exercise
        // latest-pending serialization without substituting the native apply.
        let first = removed.filter { $0.id != "20" }
        browser.dataSource.holdCompletions = true
        update(first)
        checks["nativeApplyCompletionCanArriveLate"] = pump {
            !browser.dataSource.heldCompletions.isEmpty
        }
        let activeBrowserIDs = browser.orderedIDs
        let second = first.filter { $0.id != "21" }
        var latest = second.filter { $0.id != "22" }
        latest[0].title = "Latest metadata"
        update(second); update(latest)
        checks["pendingEventsDoNotMutateActiveSnapshotModel"] = browser.orderedIDs == activeBrowserIDs
        _ = pump { browser.pendingItems == latest && !browser.isItemsApplyScheduled }
        checks["inFlightApplyRetainsLatestPendingUpdate"] = browser.pendingItems == latest
            && browser.orderedIDs == first.map(\.id)
        browser.dataSource.release()
        checks["queuedRemovalUsesLatestSnapshotAndMetadata"] = pump { idle() && browser.actualIDs() == latest.map(\.id) }
            && browser.itemsByID["01"]?.title == "Latest metadata"
        // The old short author document cannot clamp/consume a saved offset
        // before the restored long discovery snapshot has laid out.
        var shortFeed = Array(all.prefix(2))
        shortFeed[0].title = "Before append"
        update(shortFeed)
        _ = pump { idle() && browser.actualIDs().count == 2 }
        let refreshesBeforeAppend = browser.metadataIDs
        browser.service.displayedBrowserItems = all
        browser.service.pendingBrowserScrollRestoreOffset = 700
        checks["restoredOffsetWaitsForLongFeedLayout"] = pump {
            idle() && browser.actualIDs().count == all.count && browser.service.pendingBrowserScrollRestoreOffset == nil
                && abs(browser.scrollView.contentView.bounds.origin.y - 700) < 1
        }
        checks["paginationReplacesPriorMetadataAndKeepsAppendedIDsInOrder"] =
            browser.actualIDs() == all.map(\.id) && browser.itemsByID["01"] == all.first
            && browser.itemsByID["36"] == all.last && browser.metadataIDs == refreshesBeforeAppend
        // The real source can publish a second navigation before the first
        // receive(on:) offset callback has reached this view. Do not infer
        // readiness solely from container flags before new-items delivery.
        update(Array(all.prefix(2)))
        _ = pump { idle() && browser.actualIDs().count == 2 }
        var consumedInCurrentFeed = true
        browser.service.onConsume = { [weak browser] in
            guard let browser else { return }
            consumedInCurrentFeed = consumedInCurrentFeed
                && browser.actualIDs() == browser.service.displayedBrowserItems.map(\.id)
        }
        browser.service.pendingBrowserScrollRestoreOffset = 100
        update(all)
        browser.service.pendingBrowserScrollRestoreOffset = 700
        checks["oldOffsetDeliveryCannotConsumeNewTargetInOldShortDocument"] = pump {
            idle() && browser.actualIDs() == all.map(\.id) && browser.service.pendingBrowserScrollRestoreOffset == nil
                && abs(browser.scrollView.contentView.bounds.minY - 700) < 1
        } && consumedInCurrentFeed
        update(Array(all.prefix(2)))
        _ = pump { idle() && browser.actualIDs().count == 2 }
        consumedInCurrentFeed = true
        browser.service.pendingBrowserScrollRestoreOffset = 650
        update(all)
        checks["pendingBeforeItemsDeliveryWaitsForActualFeedLayout"] = pump {
            idle() && browser.actualIDs() == all.map(\.id) && browser.service.pendingBrowserScrollRestoreOffset == nil
                && abs(browser.scrollView.contentView.bounds.minY - 650) < 1
        } && consumedInCurrentFeed
        browser.service.onConsume = nil
        // A warm author return should start applying before another main-queue
        // turn, but must never use an obsolete same-ID payload or scroll receipt.
        browser.beginRouteTransition(overlayHost: root, animated: false)
        var old = all
        old[0].title = "Superseded"
        update(old); update(all)
        var firstTurn: Bool?
        DispatchQueue.main.async {
            firstTurn = browser.itemsByID["01"] == all.first && browser.cardTransitionTicket == nil
        }
        checks["readyAuthorReturnCommitsLiveMetadataOnFirstDelivery"] = pump { firstTurn != nil && idle() }
            && firstTurn == true
        update(Array(all.prefix(2)))
        let authorSettled = pump { idle() && browser.actualIDs().count == 2 }
        browser.service.isBrowsingAuthorWorkshop = true
        let authorReturn = AuthorReturnProbe(browser)
        browser.beginRouteTransition(overlayHost: root, animated: false)
        let submissionsBeforeBack = browser.dataSource.submissions.count
        authorReturn.prepare()
        browser.service.navigationVersion += 1
        browser.service.isBrowsingAuthorWorkshop = false
        update(Array(all.prefix(2))); update(all)
        browser.service.pendingBrowserScrollRestoreOffset = 650
        let warmBack = pump {
            idle() && browser.actualIDs() == all.map(\.id)
                && browser.service.pendingBrowserScrollRestoreOffset == nil
        }
        checks["warmBackSubmitsOnlyRestoredRowsAndConsumesTheirOffset"] = authorSettled && warmBack
            && Array(browser.dataSource.submissions.dropFirst(submissionsBeforeBack)) == [all.map(\.id)]
            && browser.cardTransitionTicket == nil && abs(browser.scrollView.gridViewportRect.minY - 650) < 1
        browser.service.isBrowsingAuthorWorkshop = true
        browser.beginRouteTransition(overlayHost: root, animated: false)
        let submissionsBeforeColdBack = browser.dataSource.submissions.count
        authorReturn.prepare()
        browser.service.navigationVersion += 1
        browser.service.isBrowsingAuthorWorkshop = false
        browser.service.browserState = .loading
        update([])
        let coldBack = pump { idle() && browser.actualIDs().isEmpty }
        checks["coldBackStillClearsBeforeAnyResponse"] = coldBack
            && Array(browser.dataSource.submissions.dropFirst(submissionsBeforeColdBack)) == [[]]
            && browser.cardTransitionTicket != nil
        browser.service.browserState = .loaded
        update(all)
        _ = pump { idle() && browser.cardTransitionTicket == nil && browser.actualIDs() == all.map(\.id) }
        let visibleForSharedID = browser.collectionView.indexPathsForVisibleItems().first { $0.section == 0 }?.item ?? 0
        var sharedRows = all
        sharedRows[visibleForSharedID].title = "Latest discovery title"
        var oldSelection = browser.selectionProbe.state
        oldSelection.isSelecting = true
        oldSelection.references = [BrowserProbe.reference(all[visibleForSharedID].id)]
        oldSelection.focusedReference = oldSelection.references.first
        _ = browser.selectionProbe.binding.commit(oldSelection)
        browser.service.isBrowsingAuthorWorkshop = true
        browser.beginRouteTransition(overlayHost: root, animated: false)
        let sameIDsBefore = browser.dataSource.submissions.count
        let metadataBefore = browser.metadataIDs.count
        authorReturn.prepare()
        browser.service.navigationVersion += 1
        browser.collectionView.clearSelection() // The parent navigation publisher resets the old route's selection.
        browser.service.isBrowsingAuthorWorkshop = false
        update(all); update(sharedRows)
        browser.service.pendingBrowserScrollRestoreOffset = 650
        checks["warmBackWithSharedIDsUpdatesMetadataSelectionAndOffset"] = pump {
            idle() && browser.cardTransitionTicket == nil && browser.service.pendingBrowserScrollRestoreOffset == nil
        } && browser.dataSource.submissions.count == sameIDsBefore
            && browser.itemsByID[all[visibleForSharedID].id] == sharedRows[visibleForSharedID]
            && browser.metadataIDs.dropFirst(metadataBefore).contains(all[visibleForSharedID].id)
            && browser.selectionProbe.state.references.isEmpty && !browser.selectionProbe.state.isSelecting
            && browser.keyboardFocusedID == all.first?.id && abs(browser.scrollView.gridViewportRect.minY - 650) < 1
        var restored = all
        restored[0].title = "Restored discovery"
        let restoredFirst = restored.first
        update(restored)
        browser.service.pendingBrowserScrollRestoreOffset = 650
        var restoredFirstTurn: Bool?
        DispatchQueue.main.async { restoredFirstTurn = browser.itemsByID["01"] == restoredFirst }
        checks["readyDiscoveryReturnRefreshesRowsOnFirstDelivery"] = pump { restoredFirstTurn != nil && idle() }
            && restoredFirstTurn == true && browser.service.pendingBrowserScrollRestoreOffset == nil
        let reversed = Array(all.reversed())
        update(reversed)
        let installedReversed = pump { idle() && browser.actualIDs() == reversed.map(\.id) }
        consumedInCurrentFeed = true
        browser.service.onConsume = { [weak browser] in
            guard let browser else { return }
            consumedInCurrentFeed = consumedInCurrentFeed && browser.actualIDs() == all.map(\.id)
        }
        browser.service.pendingBrowserScrollRestoreOffset = 650
        update(all)
        checks["sameCountDifferentOrderCannotConsumeReturnOffsetEarly"] = installedReversed && pump {
            idle() && browser.service.pendingBrowserScrollRestoreOffset == nil && browser.actualIDs() == all.map(\.id)
                && abs(browser.scrollView.contentView.bounds.origin.y - 650) < 1
        } && consumedInCurrentFeed
        browser.service.onConsume = nil
        browser.service.hasMoreBrowserItems = true
        browser.service.browserLoadMoreFailureMessage = nil
        update(all)
        _ = pump { idle() && browser.footerState == .ready }
        browser.collectionView.layoutSubtreeIfNeeded()
        let readyHeight = browser.collectionView.bounds.height
        let newFooterTarget = readyHeight - browser.scrollView.contentView.bounds.height + 8
        var consumedWithCurrentFooter = true
        browser.service.onConsume = { [weak browser] in
            guard let browser else { return }
            consumedWithCurrentFooter = consumedWithCurrentFooter
                && browser.footerState == .failed("footer changed")
                && browser.collectionView.bounds.height > readyHeight + 10
        }
        browser.service.pendingBrowserScrollRestoreOffset = 100
        browser.service.browserLoadMoreFailureMessage = "footer changed"
        update(all)
        browser.service.pendingBrowserScrollRestoreOffset = newFooterTarget
        checks["sameIDsWaitForCurrentFooterGeometryBeforeConsumingOffset"] = pump {
            idle() && browser.service.pendingBrowserScrollRestoreOffset == nil
                && abs(browser.scrollView.gridViewportRect.minY - newFooterTarget) < 1
        } && consumedWithCurrentFooter
        browser.service.onConsume = nil
        browser.service.browserLoadMoreFailureMessage = nil
        browser.service.hasMoreBrowserItems = true
        update([])
        checks["emptyFeedCanShowContinuationFooter"] = pump { idle() && browser.dataSource.snapshot().itemIdentifiers == [SteamWorkshopBrowserFooterSupport.itemID] }
        browser.service.hasMoreBrowserItems = false
        browser.refreshFooterState()
        checks["footerRemovalPublishesEvenAfterStateChanged"] = pump { idle() && browser.dataSource.snapshot().itemIdentifiers.isEmpty }
        let policy = SteamWorkshopGridLayoutSupport.shouldAnimateChange
        let original = SteamWorkshopGridItems(all), shorter = SteamWorkshopGridItems(removed)
        let differentSpelling = SteamWorkshopGridItems([GridEntry(id: "e\u{301}")])
        let freshSpelling = SteamWorkshopGridItems([GridEntry(id: "é", title: "New metadata")], replacing: differentSpelling)
        checks["equivalentIDWithNewStorageKeepsOriginalLatestBytesAndMetadata"] =
            freshSpelling.orderedIDs.first?.utf8.elementsEqual("é".utf8) == true && freshSpelling["e\u{301}"]?.title == "New metadata"
        let single = SteamWorkshopGridItems([GridEntry(id: "36")])
        checks["smallDeletionUsesNaturalAnimation"] = policy(original, shorter, 9, false)
        checks["reducedMotionDisablesMovement"] = !policy(original, shorter, 9, true)
        checks["largeRemovalAvoidsAnimationStorm"] = !policy(original, single, 3, false)
        checks["explicitReorderUsesNativeMovementAnimation"] = policy(original, SteamWorkshopGridItems(Array(all.reversed())), 3, false)
        checks["noChangeDoesNotAnimate"] = !policy(single, single, 3, false)
        checks["initialLoadDoesNotAnimate"] = !policy(SteamWorkshopGridItems(), single, 3, false)
        let fresh = (1...13).map { GridEntry(id: "new-\($0)") }
        let exact = SteamWorkshopGridItems(Array(all.dropLast(13)) + fresh.prefix(12))
        let over = SteamWorkshopGridItems(Array(all.dropLast(13)) + fresh)
        checks["thirteenRemovalsAndTwelveAddsMeetLimit"] = policy(original, exact, 5, false) && policy(exact, original, 5, false)
        checks["thirteenReplacementsExceedLimit"] = !policy(original, over, 5, false)
        window.close()
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
