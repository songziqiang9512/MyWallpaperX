import Foundation
#if os(Linux)
extension String {
    nonisolated init(localized: String) { self = localized }
    nonisolated init(localized: String, defaultValue: String, comment: String) { self = defaultValue }
}
#endif
class NSView {}
class Label { var stringValue = "" }
class Gesture {
    var changed: (() -> Void)?
    var isEnabled = false { didSet { changed?() } }
}
struct Card { let representedObject: Any? }
class Collection {
    var cancelSelectionTracking = false
    var visibleReads = 0
    var rows: [Card] = []
    var didRead: (() -> Void)?
    func visibleItems() -> [Card] { visibleReads += 1; didRead?(); return rows }
}
final class Adapter {
    typealias Header = (view: NSView, heightForWidth: (CGFloat) -> CGFloat)
    var items: [WallpaperContentItem] = []
    var page: WallpaperLibraryPage? = .videos
    var preferredColumns = 5
    var headerContent: Header?
    var footerLabel = Label()
    var acceptsScrollReceipts = true
    var rangeAnchor: WallpaperReference?
    var gestureSessionID: UUID?
    var selection = WallpaperLibrarySelectionState()
    var boxSelection: Int?
    var mouseDownSelectionReceipt: Int?
    var pendingRangeClick = false
    var selectionOrigin: Int?
    var collection = Collection()
    var coverClick = Gesture()
    var selectionPan = Gesture()
    var isAnimatingChanges = true
    var needsCellReplacement: ((Card, WallpaperContentItem) -> Bool)?
    var queuedUpdate: (page: WallpaperLibraryPage, sessionID: UUID, animatesStructure: Bool, apply: () -> Void)?
    var application = [String]()
    var lastAnchor: WallpaperReference?
    var lastOffset: Double?
    var lastTop: Bool?
    var probeCanceled = 0
    var probeNativeSelection = 0
    static var indexBuilds = 0
    var positions: [WallpaperReference: Int] { Self.positions(in: items) }
    func loadViewIfNeeded() {}
    func applyNativeSelection() { probeNativeSelection += 1 }
    func cancelViewport() { probeCanceled += 1 }
    func traceApplied(_ page: WallpaperLibraryPage, _ rows: [WallpaperContentItem],
                      _ selection: WallpaperLibrarySelectionState, _ reset: Bool, _ anchor: WallpaperReference?,
                      _ offset: Double?, _ top: Bool?) {
        application.append(page.persistenceKey)
        lastAnchor = anchor
        lastOffset = offset
        lastTop = top
    }
    // PRODUCTION_POSITIONS
    // ACTUAL_PREFIX
}
@main enum QueuedGridRouteWorkChecks {
    static func main() throws {
        let adapter = Adapter(), olderSession = adapter.selection.sessionID
        func rows(_ start: Int, _ count: Int, mark: Int = 0) -> [WallpaperContentItem] {
            (start..<(start + count)).map { index in
                let key = WallpaperReference(provider: .videoLibrary, sourceID: String(index))
                return WallpaperContentItem(reference: key, providerReference: .init(
                    provider: index % 2 == 0 ? .videoLibrary : .steamWorkshop, sourceID: String(index)),
                    locator: .init(mediaKind: .video), title: "\(mark)-\(index)", kind: .video,
                    publishedAvailability: .available, capabilities: [.play], metadata: .init(),
                    acquisition: .idle, update: .idle, aliases: [])
            }
        }
        adapter.page = .videos
        adapter.items = rows(1, 12_000)
        adapter.collection.rows = adapter.items.prefix(48).map { Card(representedObject: $0.reference) }
        adapter.gestureSessionID = olderSession
        adapter.rangeAnchor = adapter.items.first?.reference
        let downloads = rows(1, 12_000, mark: 10)
        let custom = rows(3, 12_000, mark: 20)
        let last = rows(1, 12_000, mark: 30)
        let selected = last[13].reference
        let selection = WallpaperLibrarySelectionState(references: [selected], focusedReference: selected)
        let stale = WallpaperLibrarySelectionState()
        let seedAnchor = last[24].reference
        var adapterCalls = 0, receipts: [String] = []
        adapter.needsCellReplacement = { _, _ in adapterCalls += 1; return false }
        adapter.update(page: .downloads, items: downloads, selection: stale, preferredColumns: 5,
                       permitsDragging: true, scrollAnchor: downloads[0].reference) { receipts.append("downloads") }
        adapter.update(page: .playlist(UUID()), items: custom, selection: stale, preferredColumns: 6,
                       permitsDragging: true, scrollAnchor: custom[8].reference) { receipts.append("custom") }
        adapter.update(page: .images, items: last, selection: selection, preferredColumns: 5,
                       permitsDragging: true, scrollAnchor: seedAnchor, scrollOffset: 17, scrollAtTop: false) { receipts.append("images") }
        var checks: [String: Bool] = [:]
        checks["replacementDoesNotAcknowledgeBeforeNativeBatchCompletes"] = receipts.isEmpty && adapter.application.isEmpty
        checks["olderRowsAndSelectionStayOwnedUntilNativeBatchCompletes"] =
            adapter.page == .videos && adapter.items[0].title == "0-1" && adapter.items.count == 12000
            && adapter.selection.sessionID == olderSession && adapter.probeNativeSelection == 0
        checks["foreignRoutesCancelOldViewportAndRetireRangeGesture"] = adapter.probeCanceled == 3
            && adapter.rangeAnchor == nil && adapter.gestureSessionID == nil && adapter.collection.cancelSelectionTracking
        checks["pendingReceiptIsTheLatestPageAndSession"] =
            adapter.queuedUpdate?.page == .images && adapter.queuedUpdate?.sessionID == selection.sessionID
        checks["supersededForeignRequestsDoNoPositionsOrAdapterWork"] =
            Adapter.indexBuilds == 0 && adapter.collection.visibleReads == 0 && adapterCalls == 0
        let foreignWork = [Adapter.indexBuilds, adapter.collection.visibleReads, adapterCalls]

        adapter.isAnimatingChanges = false
        let settled = adapter.queuedUpdate
        adapter.queuedUpdate = nil
        settled?.apply()
        checks["latestRouteAppliesOriginalScrollAndSelectionOnce"] =
            receipts == ["images"] && adapter.items[0].title == "30-1" && adapter.selection.references == [selected]
            && adapter.lastAnchor == seedAnchor && adapter.lastOffset == 17 && adapter.lastTop == false

        let preReset = (Adapter.indexBuilds, adapter.collection.visibleReads, adapterCalls)
        adapter.isAnimatingChanges = true
        adapter.update(page: .images, items: last, selection: stale, preferredColumns: 5,
                       permitsDragging: true, scrollAnchor: nil, resetScroll: true) { receipts.append("reset") }
        checks["sameRouteResetStillWaitsAndRevokesExistingViewport"] =
            adapter.probeCanceled == 4 && adapter.queuedUpdate?.sessionID == stale.sessionID && receipts == ["images"]
        checks["resetThatDoesNotKeepCellsSkipsReplacementChecks"] =
            preReset == (Adapter.indexBuilds, adapter.collection.visibleReads, adapterCalls)
        let resetWork = [Adapter.indexBuilds - preReset.0, adapter.collection.visibleReads - preReset.1, adapterCalls - preReset.2]

        // In contrast, ordinary same-page reorder feeds live metadata and
        // selection to existing native positions while admitting the next batch.
        let samePage = rows(2, 12_000, mark: 50)
        adapter.update(page: .images, items: samePage, selection: selection, preferredColumns: 5,
                       permitsDragging: true, scrollAnchor: nil) { receipts.append("feedback") }
        checks["ordinarySamePageFeedbackStillTracksSurvivingIDAndOldTopology"] = adapter.probeNativeSelection == 1
            && adapter.items.count == 12_000 && adapter.items[0].title == "30-1"
            && adapter.items[1].title == "50-2" && adapter.selection.sessionID == selection.sessionID
        checks["ordinarySamePageCanUseReplacementAdapter"] =
            Adapter.indexBuilds > preReset.0 && adapter.collection.visibleReads > preReset.1 && adapterCalls > preReset.2

        adapter.needsCellReplacement = { _, _ in true }
        let priorNative = adapter.probeNativeSelection
        adapter.update(page: .images, items: adapter.items, selection: selection, preferredColumns: 5,
                       permitsDragging: true, scrollAnchor: nil) { receipts.append("kind") }
        checks["samePageContentClassChangeStillQueuesWithoutEarlyNativeApply"] =
            adapter.probeNativeSelection == priorNative + 1 && receipts == ["images"]
        // AppKit gesture settlement can synchronously install the current
        // requested page; the replacement decision must not use pre-gesture page.
        let nested = Adapter()
        nested.items = rows(1, 24)
        nested.collection.rows = nested.items.prefix(8).map { Card(representedObject: $0.reference) }
        nested.gestureSessionID = nested.selection.sessionID
        let afterSettlement = nested.items
        var samples = 0
        nested.needsCellReplacement = { _, _ in samples += 1; return true }
        var didSettle = false
        nested.coverClick.changed = {
            guard !didSettle else { return }
            didSettle = true
            nested.isAnimatingChanges = false
            nested.update(page: .downloads, items: afterSettlement, selection: selection, preferredColumns: 5,
                          permitsDragging: true, scrollAnchor: nil)
            nested.isAnimatingChanges = true
        }
        nested.update(page: .downloads, items: afterSettlement, selection: selection, preferredColumns: 5,
                      permitsDragging: true, scrollAnchor: nil)
        nested.coverClick.changed = nil
        checks["synchronousNativeGestureSettlementUsesTheActualCurrentPage"] =
            didSettle && nested.page == .downloads && nested.queuedUpdate?.page == .downloads && samples == 1

        let returnHome = Adapter()
        let homeRows = rows(1, 24)
        returnHome.items = homeRows
        returnHome.collection.rows = homeRows.prefix(10).map { Card(representedObject: $0.reference) }
        returnHome.needsCellReplacement = { _, _ in false }
        returnHome.update(page: .downloads, items: homeRows, selection: stale, preferredColumns: 5,
                          permitsDragging: true, scrollAnchor: nil, animatesStructure: false)
        let reorganized = Array(homeRows.reversed())
        returnHome.update(page: .videos, items: reorganized, selection: selection, preferredColumns: 5,
                          permitsDragging: true, scrollAnchor: homeRows[1].reference, animatesStructure: true)
        checks["returnToStillMountedPageUsesItsSelectionAndOwnAnimationFlag"] =
            returnHome.page == .videos && returnHome.queuedUpdate?.page == .videos && returnHome.queuedUpdate?.animatesStructure == true
            && returnHome.selection.sessionID == selection.sessionID && returnHome.probeNativeSelection == 1
        returnHome.acceptsScrollReceipts = false
        returnHome.update(page: .videos, items: reorganized, selection: selection, preferredColumns: 5,
                          permitsDragging: true, scrollAnchor: nil, animatesStructure: false)
        returnHome.update(page: .videos, items: reorganized, selection: selection, preferredColumns: 5,
                          permitsDragging: true, scrollAnchor: nil, animatesStructure: true)
        checks["scrollReceiptInvalidationDoesNotSuppressSamePageMetadataAndKeepsDisabledAnimation"] =
            returnHome.probeNativeSelection == 3 && returnHome.probeCanceled == 1
            && returnHome.queuedUpdate?.animatesStructure == false && !returnHome.acceptsScrollReceipts

        struct Report: Encodable { let checks: [String: Bool]; let foreign, reset: [Int] }
        print(String(decoding: try JSONEncoder().encode(Report(checks: checks, foreign: foreignWork, reset: resetWork)), as: UTF8.self))
    }
}
