import AppKit
import Combine

@MainActor protocol ModuleFocusable { func requestFocus() }
enum ModuleIdentifier: String { case steamWorkshop }
extension Notification.Name { static let moduleDidBecomeActive = Notification.Name("moduleActive") }
enum InspectorHostActions { @MainActor static func postClose() {} }
struct SteamWorkshopBrowserItem: Equatable { let id: String; var title = "Wallpaper" }
struct SteamWorkshopDownloadRecord {
    let id: String
    var requiredDependencyID: String? = nil
}
enum SteamGridProgressPhase { case saving, failed }
struct SteamGridProgress { let phase: SteamGridProgressPhase }
@MainActor final class SteamGridProgressStore: NSObject {
    func snapshot(for id: String) -> SteamGridProgress? { nil }
}
enum SteamWorkshopItemMenu {
    @MainActor static func make(item: SteamWorkshopBrowserItem, service: SteamWorkshopService, navigationVersion: Int? = nil) -> NSMenu { NSMenu() }
}
@MainActor final class SteamGridJobStore {
    enum State { case queued, running }
    struct Job {
        let workshopItemId: String
        var state: State = .queued
        var accountSteamId = "A"
    }
    @Published var jobs: [Job] = []
    func activeJob(forWorkshopItemId id: String) -> Job? { jobs.first { $0.workshopItemId == id } }
}
@MainActor final class SteamGridAuth {
    @Published var steamId: String? = "A"
}
@MainActor final class SteamWorkshopService {
    enum BrowserState { case loading, loaded }
    var browserState = BrowserState.loaded
    var navigationVersion = 0
    @Published var displayedBrowserItems: [SteamWorkshopBrowserItem] = []
    @Published var activeDownloadItemIDs: Set<String> = []
    // PRODUCTION_DOWNLOAD_PROJECTION
    func refreshDownloadIntentProjection() {}
    @Published var launchPendingRecordID: String?
    @Published var previewReloadToken = 0
    @Published var isRefreshingBrowserFeed = false
    @Published var isLoadingMoreBrowserItems = false
    @Published var hasMoreBrowserItems = false
    @Published var browserLoadMoreFailureMessage: String?
    @Published var pendingBrowserScrollRestoreOffset: CGFloat?
    var selectedBrowserItem: SteamWorkshopBrowserItem?
    func presentItemDetail(_ item: SteamWorkshopBrowserItem) { selectedBrowserItem = item }
    var allowsAutomaticBrowserContinuation = false
    func downloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { latestDownloadRecord(for: id) }
    let downloadProgressStore = SteamGridProgressStore()
    let steamAuth = SteamGridAuth()
    let downloadJobStore = SteamGridJobStore()
    func currentAccountDownloadJob(for id: String) -> SteamGridJobStore.Job? {
        guard let job = downloadJobStore.activeJob(forWorkshopItemId: id),
              job.accountSteamId == steamAuth.steamId else { return nil }
        return job
    }
    func isDownloading(itemID: String) -> Bool { false }
    func isQueuedForDownload(itemID: String) -> Bool { false }
    func isLaunchPending(_ id: String) -> Bool { launchPendingRecordID == id }
    func isDownloaded(itemID: String) -> Bool { false }
    var continuationCalls = 0
    var lastScrollOffset: CGFloat = 0
    func loadMoreBrowserItemsIfNeeded() { continuationCalls += 1 }
    func retryLoadingMoreBrowserItems() { continuationCalls += 1 }
    func consumePendingBrowserScrollRestoreOffset() { pendingBrowserScrollRestoreOffset = nil }
    func updateBrowserScrollMetrics(offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) { lastScrollOffset = offsetY }
    var refreshCalls = 0
    func refresh() { refreshCalls += 1; isRefreshingBrowserFeed = true }
}
@MainActor final class SteamWorkshopPreviewPrefetchController {
    struct Candidate {
        let id: String
        let item: SteamWorkshopBrowserItem
        let record: SteamWorkshopDownloadRecord?
        var startsIfMissing = true
    }
    var replacements = 0
    func replace(with candidates: [Candidate], maxPixelSize: Int) { replacements += 1 }
    func cancelAll() {}
}
@MainActor final class AppKitSteamWorkshopBrowserItem: NSCollectionViewItem {
    struct OrganizationPresentation: Equatable {
        let value: Int
        var isPlaying = false, isSwitching = false, canPlay = true, canDownload = true
        var onPrimary: (() -> Void)?
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.value == rhs.value && lhs.isPlaying == rhs.isPlaying && lhs.isSwitching == rhs.isSwitching
                && lhs.canPlay == rhs.canPlay && lhs.canDownload == rhs.canDownload
        }
    }
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("SteamProbeCard")
    enum Context { case browser }
    var id = ""
    var keyboardFocused = false
    private(set) var queued = false
    var organization: OrganizationPresentation?
    var playing = false
    override func loadView() {
        let label = NSTextField(labelWithString: "")
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.5).cgColor
        view = label
    }
    func configure(displayContext: Context, isPlaying: Bool = false, item: SteamWorkshopBrowserItem,
                   downloadRecord: SteamWorkshopDownloadRecord?, downloadProgressStore: NSObject,
                   isDownloading: Bool, isQueued: Bool = false, isDownloaded: Bool, isMultiSelectMode: Bool = false,
                   isKeyboardFocused: Bool, organization: OrganizationPresentation? = nil,
                   makeMenu: (() -> NSMenu?)? = nil,
                   onOpen: @escaping () -> Void, onDownload: @escaping () -> Void,
                   onSetAsWallpaper: @escaping () -> Void, onCancelDownload: @escaping () -> Void) {
        id = item.id; (view as! NSTextField).stringValue = item.id
        updateBrowseSelection(highlighted: isKeyboardFocused)
        self.organization = organization
        playing = isPlaying
        queued = isQueued
    }
    func setQueuedForDownload(_ value: Bool) { queued = value }
    func updateBrowseSelection(highlighted: Bool) {
        keyboardFocused = highlighted
    }
    func forceReloadPreview() {}
    func setPreviewVisible(_ value: Bool) {}
}

@MainActor private final class SteamInsetToolbar: NSObject, NSToolbarDelegate {
    private let titleID = NSToolbarItem.Identifier("steam-insets-title")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [titleID, .flexibleSpace] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "Steam 原生顶部回归"
        item.view = NSTextField(labelWithString: item.label)
        return item
    }
}

/// Controlled native clip geometry for the metrics boundary only. It is not
/// evidence that hardware coarse-wheel events produce elastic overscroll.
private final class SteamTopGapClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect { proposedBounds }
}

@main struct GridHarness {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let service = SteamWorkshopService()
        let reference = WallpaperReference(provider: .steamWorkshop, sourceID: "é")
        let alternate = WallpaperReference(provider: .steamWorkshop, sourceID: "e\u{301}")
        service.downloads = [.init(id: alternate.sourceID, requiredDependencyID: "alternate"),
                             .init(id: reference.sourceID, requiredDependencyID: "first"),
                             .init(id: reference.sourceID, requiredDependencyID: "later"),
                             .init(id: "unrequested")]
        func preview(_ id: String) -> String? { service.gridDownloadRecord(for: id, prefetch: true)?.requiredDependencyID }
        precondition(preview(alternate.sourceID) == "alternate")
        precondition(service.gridDownloadRecord(for: reference.sourceID)?.requiredDependencyID == "first")
        let targets = [reference.sourceID, alternate.sourceID, reference.sourceID, "missing"]
        precondition(targets.map(preview) == ["first", "alternate", "first", nil])
        precondition(service.latestDownloadRecord(for: reference.sourceID)?.requiredDependencyID == "first")
        precondition(service.latestDownloadRecord(for: alternate.sourceID)?.requiredDependencyID == "alternate")
        precondition(service.latestDownloadRecord(for: "missing") == nil)
        service.downloads.remove(at: 1)
        precondition(service.latestDownloadRecord(for: reference.sourceID)?.requiredDependencyID == "later")
        precondition(service.gridDownloadRecord(for: reference.sourceID)?.requiredDependencyID == "later")
        precondition(preview(reference.sourceID) == "later")
        service.downloads = [.init(id: "123", requiredDependencyID: "old"),
                             .init(id: "0123", requiredDependencyID: "leading"),
                             .init(id: "123", requiredDependencyID: "duplicate")]
        precondition(preview("123") == "old")
        precondition(service.gridDownloadRecord(for: "0123")?.requiredDependencyID == "leading")
        precondition(preview("123\0") == nil && preview("123") == "old")
        service.downloads.swapAt(0, 1)
        precondition(service.gridDownloadRecord(for: "123")?.requiredDependencyID == "old")
        precondition(preview("0123") == "leading")
        service.downloads[0].requiredDependencyID = "edited"
        precondition(preview("0123") == "edited")
        service.downloads = []
        precondition(preview(reference.sourceID) == nil && service.gridDownloadRecord(for: "0123") == nil)
        precondition(service.latestDownloadRecord(for: reference.sourceID) == nil)
        var window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 1150, height: 680),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var grid: AppKitSteamWorkshopBrowserContainerView!
        var widthReports: [CGFloat] = []
        var requestedDownloads: [String] = []
        var requestedPlayback: [String] = []
        func mount() {
            grid = AppKitSteamWorkshopBrowserContainerView(service: service, selection: WallpaperLibrarySelectionProbe().binding,
                onOpen: { _ in }, onDownload: { requestedDownloads.append($0.id) },
                onSetAsWallpaper: { requestedPlayback.append($0.id) }, onCancelDownload: { _ in })
            grid.onClipWidthChange = { widthReports.append($0) }
            window.contentView = grid
        }
        mount(); window.orderFront(nil)
        func settle(until ready: () -> Bool = { true }, line: UInt = #line) {
            // The Combine sinks run on the main queue. Until they run, even a stale grid looks idle.
            var inputsDelivered = false
            DispatchQueue.main.async { inputsDelivered = true }
            let until = Date().addingTimeInterval(2)
            repeat {
                precondition(Date() < until, "Steam grid did not settle at line \(line)")
                RunLoop.main.run(until: Date().addingTimeInterval(0.003))
                window.contentView?.layoutSubtreeIfNeeded()
            } while !inputsDelivered || grid.isApplyingSnapshot || grid.isItemsApplyScheduled || grid.pendingItems != nil
                || grid.pendingLayoutItemSizeUpdate || !ready()
            window.displayIfNeeded()
        }
        let all = (1...150).map { SteamWorkshopBrowserItem(id: String(format: "%03d", $0)) }
        var failures: [String] = []
        var checks = 0
        func verify(_ phase: String) {
            settle()
            let collection = grid.collectionView
            let visible = grid.scrollView.contentView.bounds
            let metrics = WallpaperLibraryGridMetrics(clipWidth: visible.width, preferredColumns: grid.preferredColumns)
            if grid.currentColumnCount != metrics.columns || grid.flowLayout.itemSize != NSSize(width: metrics.coverSide, height: metrics.coverSide) {
                failures.append("\(phase): source grid differs from shared column/card geometry")
            }
            if grid.flowLayout.minimumInteritemSpacing != 8 || grid.flowLayout.minimumLineSpacing != 10 {
                failures.append("\(phase): source grid spacing differs from shared geometry")
            }
            if widthReports.last != visible.width { failures.append("\(phase): actual clip width not delivered") }
            let attributes = grid.flowLayout.layoutAttributesForElements(in: visible).filter {
                $0.representedElementCategory == .item && $0.indexPath?.section == 0 && $0.frame.intersects(visible)
            }
            if attributes.isEmpty && !grid.orderedIDs.isEmpty { failures.append("\(phase): missing visible attributes") }
            if grid.orderedIDs != service.displayedBrowserItems.map(\.id) { failures.append("\(phase): ordered identities") }
            for attr in attributes {
                let expected = grid.dataSource.itemIdentifier(for: attr.indexPath!)!
                guard let cell = collection.item(at: attr.indexPath!) as? AppKitSteamWorkshopBrowserItem else {
                    failures.append("\(phase): empty slot \(attr.indexPath!)"); continue
                }
                if cell.id != expected { failures.append("\(phase): identity \(cell.id) vs \(expected)") }
                if abs(cell.view.frame.minX - attr.frame.minX) > 1 || abs(cell.view.frame.minY - attr.frame.minY) > 1 {
                    failures.append("\(phase): displaced \(expected): \(cell.view.frame) vs \(attr.frame)")
                }
            }
            if grid.footerState != .hidden,
               let footer = grid.flowLayout.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)) {
                let expected = SteamWorkshopBrowserFooterSupport.size(for: grid.footerState,
                    boundsWidth: collection.bounds.width, sectionInset: grid.flowLayout.sectionInset)
                if abs(footer.frame.height - expected.height) > 1 { failures.append("\(phase): stale footer height") }
            }
            checks += 1
        }
        service.displayedBrowserItems = Array(all.prefix(60)); verify("initial")
        if grid.currentColumnCount != 5 { failures.append("default source grid must request five columns") }
        let queue = service.downloadJobStore
        let queuedIDs = Set(all[1..<45].map(\.id))
        queue.jobs = all[1..<45].map { .init(workshopItemId: $0.id) }
        func verifyQueue(_ ids: Set<String>, phase: String, minimumQueued: Int) {
            func matchesQueue() -> Bool {
                let cards = grid.collectionView.visibleItems().compactMap { $0 as? AppKitSteamWorkshopBrowserItem }
                return !cards.isEmpty && cards.filter(\.queued).count >= minimumQueued
                    && cards.allSatisfy { $0.queued == ids.contains($0.id) }
            }
            settle(until: matchesQueue)
            if !matchesQueue() {
                failures.append("\(phase): visible cards diverged from job membership")
            }
        }
        verifyQueue(queuedIDs, phase: "queued without library record updates", minimumQueued: 2)
        grid.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 520))
        verifyQueue(queuedIDs, phase: "previously offscreen queue members", minimumQueued: 2)
        grid.scrollView.contentView.scroll(to: .zero)
        queue.jobs[0].state = .running
        queue.jobs.remove(at: 1)
        verifyQueue(queuedIDs.subtracting([all[1].id, all[2].id]), phase: "start and cancellation", minimumQueued: 2)
        service.steamAuth.steamId = nil
        verifyQueue([], phase: "signed-out hides durable queue", minimumQueued: 0)
        service.steamAuth.steamId = "B"
        verifyQueue([], phase: "different account does not inherit durable queue", minimumQueued: 0)
        queue.jobs.append(.init(workshopItemId: all[0].id, accountSteamId: "B"))
        verifyQueue([all[0].id], phase: "second account sees only its accepted task", minimumQueued: 1)
        service.steamAuth.steamId = "A"
        verifyQueue(queuedIDs.subtracting([all[1].id, all[2].id]), phase: "original queue returns on account change", minimumQueued: 2)
        queue.jobs = []
        verifyQueue([], phase: "queue drained", minimumQueued: 0)
        let reportsBeforeSameLayout = widthReports.count
        grid.needsLayout = true; settle()
        if widthReports.count != reportsBeforeSameLayout { failures.append("same clip width must not republish") }
        for n in 0..<30 {
            service.isLoadingMoreBrowserItems = n % 3 == 0
            service.hasMoreBrowserItems = n % 4 != 0
            service.displayedBrowserItems = n % 2 == 0 ? Array(all.reversed()) : all
            window.setContentSize(NSSize(width: [1150, 820, 1400, 620][n % 4], height: 680))
            grid.requestFocus()
            verify("sort-resize-\(n)")
            grid.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: CGFloat(n % 5) * 210))
            verify("scroll-\(n)")
            if n % 3 == 0 {
                window.contentView = nil; mount()
                service.displayedBrowserItems = Array(all.prefix(90)); verify("remount-\(n)")
            }
        }
        // Change geometry while an actual native snapshot is still applying.
        window.setContentSize(NSSize(width: 2800, height: 680))
        grid.preferredColumns = 3
        service.displayedBrowserItems = all
        verify("before-inflight")
        let reduced = Array(all.dropFirst())
        service.displayedBrowserItems = reduced
        grid.commitItems(reduced)
        if !grid.isApplyingSnapshot { failures.append("no in-flight snapshot observed") }
        window.setContentSize(NSSize(width: 620, height: 680))
        grid.preferredColumns = 6
        verify("resize-during-snapshot")
        service.isLoadingMoreBrowserItems = false
        service.hasMoreBrowserItems = true
        service.browserLoadMoreFailureMessage = "retry"
        verify("failed-footer-52")
        service.browserLoadMoreFailureMessage = nil
        verify("ready-footer-40")

        let detached = grid!
        window.contentView = nil
        service.pendingBrowserScrollRestoreOffset = 420
        detached.restorePendingScrollOffsetIfReady()
        detached.updateBrowserScrollMetrics()
        if service.pendingBrowserScrollRestoreOffset != 420 { failures.append("detached view consumed restore") }
        mount(); verify("restore-after-remount")
        if service.pendingBrowserScrollRestoreOffset != nil || abs(service.lastScrollOffset - 420) > 1 {
            failures.append("mounted grid failed scroll restoration")
        }
        service.allowsAutomaticBrowserContinuation = true
        let before = service.continuationCalls
        // Set directly in the same main turn: the publisher has not restored it yet.
        service.pendingBrowserScrollRestoreOffset = 420
        grid.checkLoadMore()
        if service.continuationCalls != before { failures.append("continuation before restore") }
        settle { service.pendingBrowserScrollRestoreOffset == nil }
        let nativeBottom = grid.collectionView.bounds.height - grid.scrollView.contentView.bounds.height
            + grid.scrollView.contentInsets.bottom
        grid.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: nativeBottom))
        grid.checkLoadMore()
        if service.continuationCalls <= before { failures.append("continuation failed after restore") }
        service.allowsAutomaticBrowserContinuation = false
        let beforeHiddenScroll = service.continuationCalls
        grid.isHidden = true; grid.checkLoadMore(userInitiated: true)
        if service.continuationCalls != beforeHiddenScroll { failures.append("hidden grid continued pagination after a late scroll completion") }
        grid.isHidden = false
        let beforeExplicitScroll = service.continuationCalls
        grid.scrollView.onScrollSettled?()
        if service.continuationCalls != beforeExplicitScroll + 1 { failures.append("explicit scroll cannot resume filtered continuation") }
        let focusPath = IndexPath(item: 140, section: 0)
        grid.focusItem(at: 140)
        settle { (grid.collectionView.item(at: focusPath) as? AppKitSteamWorkshopBrowserItem)?.keyboardFocused == true }
        verify("offscreen-keyboard-focus")
        if (grid.collectionView.item(at: focusPath) as? AppKitSteamWorkshopBrowserItem)?.keyboardFocused != true {
            failures.append("offscreen keyboard focus missing on display")
        }
        grid.makeOrganization = { _ in .init(value: 7, isPlaying: true) }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            precondition(grid.scrollView.refreshController != nil, "Workshop browser must install native refresh")
            let refresh = grid.scrollView.refreshController!
            refresh.beginRefreshing()
            _ = NSApp.sendAction(refresh.action!, to: refresh.target, from: refresh)
            settle()
            precondition(service.refreshCalls == 1 && refresh.isRefreshing, "native pull must refresh its current Workshop source")
            service.isRefreshingBrowserFeed = false
            settle()
            precondition(!refresh.isRefreshing, "Workshop source terminal must end native refresh")
        }
        #endif
        let originalCards = grid.collectionView.visibleItems().compactMap { $0 as? AppKitSteamWorkshopBrowserItem }
        if originalCards.isEmpty || !originalCards.allSatisfy({ $0.organization?.value == 7 && $0.playing }) {
            failures.append("injected organization did not reach current original cards")
        }
        grid.makeOrganization = { _ in .init(value: 8) }
        grid.refreshLibraryActions()
        if !originalCards.allSatisfy({ $0.organization?.value == 8 && !$0.playing }) || !originalCards.allSatisfy({ old in grid.collectionView.visibleItems().contains(where: { $0 === old }) }) {
            failures.append("organization refresh replaced native cards or missed new actions")
        }
        grid.makeOrganization = nil
        if !originalCards.allSatisfy({ $0.organization == nil }) { failures.append("removed organization factory retained old actions") }
        FileHandle.standardError.write(Data("SteamOriginalChecks \(checks) failures=\(failures.count)\n".utf8))

        var selectionFacts: [String: Bool] = [:]
        service.displayedBrowserItems = Array(all.prefix(4))
        grid.resetSelection()
        settle()
        _ = grid.openItem(withID: all[1].id, opensDetails: false)
        grid.selectedPrimaryAction?.action()
        service.downloads = [.init(id: all[1].id)]
        grid.selectedPrimaryAction?.action()
        selectionFacts["single primary downloads the remote item and plays its published record"] =
            requestedDownloads == [all[1].id] && requestedPlayback == [all[1].id]
        let receipt = grid.collectionView.selectionState.sessionID
        service.displayedBrowserItems = Array(all.prefix(8))
        settle()
        selectionFacts["page append keeps the single-item receipt"] = grid.collectionView.selectionState.sessionID == receipt
        let shifted = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
        _ = grid.steamWorkshopCollectionView(grid.collectionView, handleKey: shifted)
        selectionFacts["shift-arrow moves only the single focus"] = grid.selectedItem?.id == all[2].id
            && !grid.collectionView.selectionState.isSelecting && grid.collectionView.selectionState.references.count <= 1
        _ = grid.openItem(withID: all[3].id, opensDetails: false)
        settle()
        let selectedCards = grid.collectionView.visibleItems().compactMap { $0 as? AppKitSteamWorkshopBrowserItem }
        selectionFacts["new single selection replaces previous focus"] = selectedCards.filter(\.keyboardFocused).map(\.id) == [all[3].id]
            && grid.selectedPrimaryAction != nil && grid.collectionView.selectionState.references.map(\.sourceID) == [all[3].id]
        let collection = grid.collectionView
        let card = collection.item(at: IndexPath(item: 1, section: 0))!.view
        let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = NSEvent.mouseEvent(with: type, location: point, modifierFlags: .shift, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { collection.mouseDown(with: click) } else { collection.mouseUp(with: click) }
        }
        selectionFacts["shift click on a downloaded item stays single"] = !collection.selectionState.isSelecting
            && collection.selectionState.references.map(\.sourceID) == [all[1].id] && grid.selectedPrimaryAction != nil
        grid.resetSelection()
        selectionFacts["reset discards the previous card action"] = collection.selectionState.references.isEmpty && grid.selectedPrimaryAction == nil
        service.downloads = []
        failures += selectionFacts.filter { !$0.value }.map(\.key)
        let selectionData = try! JSONSerialization.data(withJSONObject: selectionFacts, options: [.sortedKeys])
        FileHandle.standardError.write(Data("SteamSelectionFacts \(String(decoding: selectionData, as: UTF8.self))\n".utf8))

        // Preserve the original 77 checks above. These use the actual full-size
        // window and automatic native insets, never a fabricated toolbar height.
        var insetFacts: [String: Bool] = [:]
        var safeViewport: NSRect {
            let scroll: NSScrollView = grid.scrollView
            return (scroll as! WallpaperGridScrollView).gridViewportRect
        }
        func insetCheck(_ name: String, _ value: Bool) {
            insetFacts[name] = value
            if !value { failures.append(name) }
        }
        window.contentView = nil
        window.close()
        service.displayedBrowserItems = all
        service.pendingBrowserScrollRestoreOffset = 0
        window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 1150, height: 680),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        let toolbarDelegate = SteamInsetToolbar()
        let toolbar = NSToolbar(identifier: "steam-native-insets")
        toolbar.delegate = toolbarDelegate
        window.toolbar = toolbar
        window.setContentSize(NSSize(width: 1150, height: 680))
        mount(); window.orderFrontRegardless(); settle()
        func firstCardIsBelowToolbar() -> Bool {
            guard let cell = grid.collectionView.item(at: IndexPath(item: 0, section: 0)) else { return false }
            return abs(cell.view.convert(cell.view.bounds, to: nil).maxY - (window.contentLayoutRect.maxY - 8)) < 1
        }
        let nativeInset = grid.scrollView.contentInsets.top
        insetCheck("realToolbarHasUsableCurrentFeedViewport", safeViewport.width > 1 && safeViewport.height > 0
            && grid.orderedIDs == all.map(\.id))
        FileHandle.standardError.write(Data("SteamInsetGeometry root=\(grid.bounds) clip=\(grid.scrollView.contentView.bounds) viewport=\(safeViewport) document=\(grid.collectionView.frame) ids=\(grid.orderedIDs.count) pending=\(String(describing: service.pendingBrowserScrollRestoreOffset)) applying=\(grid.isApplyingSnapshot) layout=\(grid.pendingLayoutItemSizeUpdate)\n".utf8))
        insetCheck("realToolbarProducesAutomaticInset", nativeInset > 0 && grid.scrollView.automaticallyAdjustsContentInsets)
        insetCheck("logicalZeroAfterLateMountKeepsEightPointSafeTop", firstCardIsBelowToolbar()
            && abs(safeViewport.minY) < 1 && service.pendingBrowserScrollRestoreOffset == nil)
        grid.scrollView.contentView.setBoundsOrigin(.zero)
        grid.updateBrowserScrollMetrics()
        insetCheck("rawClipZeroRecordsLogicalInsetInsteadOfTop", abs(service.lastScrollOffset - nativeInset) < 1)
        service.pendingBrowserScrollRestoreOffset = 420
        settle { service.pendingBrowserScrollRestoreOffset == nil }
        insetCheck("logicalMiddleRoundTripsWithToolbar", abs(service.lastScrollOffset - 420) < 1
            && abs(safeViewport.minY - 420) < 1)
        let savedLogical = service.lastScrollOffset
        toolbar.isVisible = false; settle()
        insetCheck("fixtureChangesActualNativeInset", abs(grid.scrollView.contentInsets.top - nativeInset) > 1)
        service.pendingBrowserScrollRestoreOffset = savedLogical
        settle { service.pendingBrowserScrollRestoreOffset == nil }
        insetCheck("sameSourceSnapshotRestoresAcrossDifferentInsets", abs(safeViewport.minY - 420) < 1
            && abs(service.lastScrollOffset - 420) < 1)
        toolbar.isVisible = true; settle()
        grid.focusItem(at: 140); settle()
        grid.focusItem(at: 0); settle()
        if let frame = grid.flowLayout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame {
            insetCheck("keyboardFirstCardIsNotCoveredByToolbar", safeViewport.contains(frame))
        } else { insetCheck("keyboardFirstCardIsNotCoveredByToolbar", false) }
        service.allowsAutomaticBrowserContinuation = false
        let viewport = safeViewport
        let threshold = grid.flowLayout.itemSize.height + grid.flowLayout.minimumLineSpacing
        let outside = grid.collectionView.frame.height - viewport.height - threshold - 2
        grid.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: outside - grid.scrollView.contentInsets.top)); settle()
        let outsideCalls = service.continuationCalls
        service.allowsAutomaticBrowserContinuation = true
        grid.checkLoadMore()
        insetCheck("paginationUsesUncoveredViewportBeforeThreshold", service.continuationCalls == outsideCalls)
        service.allowsAutomaticBrowserContinuation = false
        grid.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: outside + 4 - grid.scrollView.contentInsets.top)); settle()
        let insideCalls = service.continuationCalls
        service.allowsAutomaticBrowserContinuation = true
        grid.checkLoadMore()
        insetCheck("paginationUsesUncoveredViewportInsideThreshold", service.continuationCalls == insideCalls + 1)
        service.allowsAutomaticBrowserContinuation = false
        // Controlled bottom inset is a separate boundary case after proving
        // real automatic toolbar geometry above. Product never sets insets.
        grid.scrollView.automaticallyAdjustsContentInsets = false
        grid.scrollView.contentInsets = NSEdgeInsets(top: 37, left: 0, bottom: 19, right: 0)
        service.pendingBrowserScrollRestoreOffset = 1_000_000; settle()
        let bottom = max(-37, grid.collectionView.bounds.height - grid.scrollView.contentView.bounds.height + 19)
        insetCheck("restoreClampsToNativeBottomIncludingBottomInset", abs(grid.scrollView.contentView.bounds.minY - bottom) < 1)
        service.pendingBrowserScrollRestoreOffset = 0; settle()
        insetCheck("restoreClampsToNativeTopWithDifferentInsets", abs(grid.scrollView.contentView.bounds.minY + 37) < 1)
        let resizeHost = NSView(frame: window.contentView!.bounds)
        window.contentView = resizeHost
        resizeHost.addSubview(grid)
        grid.frame = NSRect(x: 0, y: 0, width: 0, height: resizeHost.bounds.height)
        grid.layoutSubtreeIfNeeded()
        insetCheck("zeroWidthFixtureReallyHasNoUsableViewport", safeViewport.width <= 1)
        service.pendingBrowserScrollRestoreOffset = 300
        grid.restorePendingScrollOffsetIfReady()
        insetCheck("zeroWidthDoesNotConsumePending", service.pendingBrowserScrollRestoreOffset == 300)
        grid.frame = resizeHost.bounds
        grid.needsLayout = true; settle()
        FileHandle.standardError.write(Data("SteamInsetRecoveredGeometry host=\(resizeHost.bounds) root=\(grid.bounds) scroll=\(grid.scrollView.frame) clip=\(grid.scrollView.contentView.bounds) viewport=\(safeViewport) document=\(grid.collectionView.frame) pending=\(String(describing: service.pendingBrowserScrollRestoreOffset)) flags=\(grid.isItemsApplyScheduled)/\(grid.isApplyingSnapshot)/\(grid.pendingLayoutItemSizeUpdate) window=\(grid.window != nil)\n".utf8))
        insetCheck("sameFeedLayoutRetriesPendingAfterZeroWidth", service.pendingBrowserScrollRestoreOffset == nil
            && abs(safeViewport.minY - 300) < 1)
        grid.scrollView.automaticallyAdjustsContentInsets = true
        grid.needsLayout = true; settle()
        service.pendingBrowserScrollRestoreOffset = 0; settle()
        insetCheck("originalIDsAndFooterSurviveRestoration", grid.orderedIDs == all.map(\.id) && grid.footerState != .hidden)
        let originalClip = grid.scrollView.contentView, preservedInsets = grid.scrollView.contentInsets
        let gapClip = SteamTopGapClip(frame: originalClip.frame)
        grid.scrollView.contentView = gapClip
        grid.scrollView.documentView = grid.collectionView
        grid.scrollView.automaticallyAdjustsContentInsets = false
        grid.scrollView.contentInsets = preservedInsets
        gapClip.setBoundsOrigin(NSPoint(x: 0, y: -preservedInsets.top - 64))
        let actualGapViewport = grid.scrollView.gridViewportRect
        grid.updateBrowserScrollMetrics()
        insetCheck("controlledNativeTopGapNeverPublishesNegativeLogicalScrollAnchor", preservedInsets.top > 0
            && actualGapViewport.minY < -24 && service.lastScrollOffset == 0
            && grid.scrollView.contentView.bounds.minY < grid.scrollView.gridDocumentTopY)
        grid.scrollView.contentView = originalClip
        grid.scrollView.documentView = grid.collectionView
        grid.scrollView.automaticallyAdjustsContentInsets = true
        withExtendedLifetime(toolbarDelegate) {}
        FileHandle.standardError.write(Data(("SteamInsetFacts " + String(data: try! JSONSerialization.data(withJSONObject: insetFacts, options: [.sortedKeys]), encoding: .utf8)! + "\n").utf8))
        if let directory = ProcessInfo.processInfo.environment["MWX_STEAM_GRID_PROOF_DIR"] {
            grid.scrollView.contentView.setBoundsOrigin(.zero)
            settle()
            grid.displayIfNeeded()
            if let bitmap = grid.bitmapImageRepForCachingDisplay(in: grid.bounds) {
                grid.cacheDisplay(in: grid.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: directory).appendingPathComponent("native-grid.png"))
            }
        }
        service.browserState = .loading
        var authorContentCommitted = false
        grid.onContentCommitted = { authorContentCommitted = true }
        grid.beginRouteTransition(overlayHost: resizeHost)
        grid.clearForRouteTransition()
        service.displayedBrowserItems = []
        service.hasMoreBrowserItems = true
        service.isLoadingMoreBrowserItems = true
        settle()
        let loadingFooter = grid.collectionView.visibleItems().first { $0 is AppKitSteamWorkshopBrowserFooterItem }
        if !grid.cardTransitions.isActive || authorContentCommitted
            || loadingFooter == nil || loadingFooter?.view.layer?.opacity == 0 {
            failures.append("loading placeholder must preserve the route transition and keep the pagination footer visible")
        }
        service.browserState = .loaded
        service.isLoadingMoreBrowserItems = false
        service.browserLoadMoreFailureMessage = "empty author-page continuation failed"
        service.displayedBrowserItems = []
        settle()
        let failedFooter = grid.collectionView.visibleItems().first { $0 is AppKitSteamWorkshopBrowserFooterItem }
        if grid.cardTransitions.isActive || !authorContentCommitted
            || grid.footerState != .failed("empty author-page continuation failed")
            || failedFooter == nil || failedFooter?.view.layer?.opacity == 0 {
            failures.append("a loaded author page with only pagination failure must settle and leave its feedback visible")
        }
        grid.onContentCommitted = nil
        service.displayedBrowserItems = all
        service.browserLoadMoreFailureMessage = nil
        settle()

        let prefetchBeforeOrderOut = grid.previewPrefetch.replacements
        window.orderOut(nil)
        grid.prioritizeVisibleItemsForHydration()
        grid.prefetchCurrentViewport()
        if grid.previewPrefetchWorkItem != nil || grid.previewPrefetch.replacements != prefetchBeforeOrderOut {
            failures.append("ordered-out window admitted prefetch")
        }
        print("checks", checks, "failures", failures.count)
        precondition(failures.isEmpty, failures.prefix(20).joined(separator: "\n"))
        window.close()
    }
}
