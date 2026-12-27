import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated enum QueueObservation {
    nonisolated(unsafe) static var owners = 0
    nonisolated(unsafe) static var preparations = 0
}

private final class NSWorkspace {
    static let shared = NSWorkspace()
    var accessibilityDisplayShouldReduceMotion = false
}
private struct VisibleWindow { var isVisible = true }
private struct TableBounds { var width: CGFloat = 200 }
private final class TestTable {
    let bounds = TableBounds()
    let visibleRect = CGRect(x: 0, y: 0, width: 200, height: 180)
    var selectedRow = -1
    var count: (() -> Int)?
    var numberOfRows: Int { count?() ?? 0 }
    var reloads = [IndexSet]()
    var onReload: (() -> Void)?
    func reloadData(forRowIndexes indexes: IndexSet, columnIndexes: IndexSet) {
        precondition(columnIndexes == IndexSet(integer: 0))
        reloads.append(indexes)
        onReload?()
    }
    func rows(in rect: CGRect) -> NSRange { NSRange(location: 0, length: min(numberOfRows, 2)) }
    func rect(ofRow index: Int) -> CGRect { CGRect(x: 0, y: index * 46, width: 200, height: 46) }
    func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection: Bool) { selectedRow = indexes.first ?? -1 }
    func deselectAll(_ sender: Any?) { selectedRow = -1 }
    func layoutSubtreeIfNeeded() {}
}

private struct NSDiffableDataSourceSnapshot<Section, ID> {
    var itemIdentifiers: [ID] = []
    var reloaded: [ID] = []
    mutating func appendSections(_ sections: [Section]) { precondition(sections.count == 1) }
    mutating func appendItems(_ values: [ID], toSection section: Section) { itemIdentifiers += values }
    mutating func reloadItems(_ values: [ID]) { reloaded += values }
}
private final class TestDataSource<ID: Equatable> {
    var value = NSDiffableDataSourceSnapshot<Int, ID>()
    var applies: [(animated: Bool, items: [ID])] = []
    var beforeApply: (() -> Void)?
    func snapshot() -> NSDiffableDataSourceSnapshot<Int, ID> { value }
    func row(forItemIdentifier id: ID) -> Int? { value.itemIdentifiers.firstIndex(of: id) }
    func itemIdentifier(forRow row: Int) -> ID? { value.itemIdentifiers.indices.contains(row) ? value.itemIdentifiers[row] : nil }
    func apply(_ snapshot: NSDiffableDataSourceSnapshot<Int, ID>, animatingDifferences: Bool) {
        beforeApply?()
        applies.append((animatingDifferences, snapshot.reloaded))
        value = snapshot
    }
}

private final class QueueManager {
    var libraryPlaybackSequence = WallpaperPlaybackSequence()
    var librarySequenceMode: WallpaperPlaybackSequence.Mode = .sequential
    var playbackSwitch: (committed: WallpaperPlaybackSequence.Session?, observed: Bool) {
        (libraryPlaybackSequence.committed, true)
    }
}
private final class QueueWorkspace {
    var catalog = (catalog: WallpaperLibraryCatalog(), observed: true)
    var relationships = UserCollectionsSnapshot(revision: 0, resetEpoch: UUID(), playlists: [], members: [],
        favorites: [], recent: [], aliases: [], locators: [])
    func playbackSourceTitle(for source: WallpaperPlaybackSequence.Source) -> String? { nil }
}
private final class QueueScroll {
    let contentView = TestClipView()
    var showsHistory = false
    var upcomingOrigin: CGFloat = 0
    func position(upcomingOrigin: CGFloat, restoring: CGFloat?, inHistory: Bool) {
        self.upcomingOrigin = upcomingOrigin
        showsHistory = inHistory
        contentView.bounds.origin.y = restoring ?? upcomingOrigin
    }
}
private final class TestClipView { var bounds = CGRect.zero }
private final class TestLabel { var stringValue = "" }
private final class TestHeight { var constant: CGFloat = 34 }

@MainActor private final class WallpaperPlaybackQueuePanel {
    // PRODUCTION_QUEUE_PANEL
    private var rows: [Row] = []
    private var rowOffsets: [RowID: Int] = [:] {
        didSet { offsetSets += 1 }
    }
    private var offsetSets = 0
    private let dataSource = TestDataSource<RowID>()
    private let window: VisibleWindow? = .init()
    private let table = TestTable()
    private let acceptsInput = true
    private var resolverRevision: ResolverRevision?
    private var resolver: WallpaperLibraryQuery.Resolver?
    private var revision: Revision?
    private var isOpen = true
    private let manager = QueueManager()
    private let workspace = QueueWorkspace()
    private let scroll = QueueScroll()
    private let sourceLabel = TestLabel()
    private let sectionHeight = TestHeight()
    private var upcomingExtent: CGFloat = 0
    private func layoutSubtreeIfNeeded() {}
    private func updateBottomInset() {}
    private func updateSectionHeading(showsHistory: Bool) {}
    private func itemIdentifier(at index: Int) -> RowID? { dataSource.itemIdentifier(forRow: index) }
    private func isHistorySection(_ identifier: RowID) -> Bool {
        if case .history = identifier { return true }; return false
    }
    private func tableView(_ table: TestTable, shouldSelectRow index: Int) -> Bool {
        guard let id = itemIdentifier(at: index), case .wallpaper(let item, let placement)? = queueRow(for: id) else { return false }
        return placement.isSelectable && item.capabilities.contains(.play)
    }

    init() { table.count = { [weak self] in self?.dataSource.value.itemIdentifiers.count ?? 0 } }

    static func verify() throws -> [String: Any] {
        func ref(_ id: String, _ provider: WallpaperProvider = .videoLibrary) -> WallpaperReference {
            .init(provider: provider, sourceID: id)
        }
        let a = ref("a"), b = ref("b"), c = ref("c", .staticImageLibrary), d = ref("d", .steamWorkshop)
        let missing = ref("offline"), currentOnly = ref("current-only"), outsider = ref("absent")
        func item(_ reference: WallpaperReference, _ title: String? = nil, from backing: WallpaperReference? = nil)
            -> WallpaperContentItem {
            .init(reference: reference, providerReference: backing ?? reference,
                  locator: .init(titleHint: title, mediaKind: .video), title: title ?? reference.sourceID,
                  kind: .video, publishedAvailability: .available, capabilities: [.inspect, .play],
                  metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
        }
        var library = WallpaperLibraryCatalog()
        library.revision = 21
        library.videos = (0..<11_996).map { item(ref("video-\($0)")) } + [item(a), item(b, "old backing", from: d)]
        library.images = [item(c), item(b, "later native")]
        library.downloads = [item(d), item(b, "later hidden backing", from: a)]
        func recent(_ id: WallpaperReference, _ order: Int64) -> WallpaperRecentUse {
            .init(reference: id, lastSuccessfulUseAt: nil, commitSequence: order, migrationOrder: nil)
        }
        func state(epoch: UUID = UUID(), aliases: [WallpaperReferenceAlias] = [],
                   history: [WallpaperRecentUse]? = nil) -> UserCollectionsSnapshot {
            .init(revision: 16, resetEpoch: epoch, playlists: [], members: [], favorites: [],
                  recent: history ?? [recent(c, 4), recent(missing, 6), recent(a, 3), recent(c, 7)],
                  aliases: aliases,
                  locators: [.init(reference: missing, locator: .init(titleHint: "preserved locator", mediaKind: .video)),
                             .init(reference: currentOnly, locator: .init(titleHint: "playing locator"))])
        }
        func alias(_ from: WallpaperReference, _ to: WallpaperReference) -> WallpaperReferenceAlias {
            .init(alias: from, canonical: to, proof: .explicitUserRelocation)
        }
        func resolver(_ library: WallpaperLibraryCatalog, _ state: UserCollectionsSnapshot) -> WallpaperLibraryQuery.Resolver? {
            #if ORIGINAL_PANEL
            try? .init(catalog: library, relationships: state)
            #else
            try? .init(catalog: library, relationships: state, scope: .allRowPositions)
            #endif
        }
        let base = state()
        QueueObservation.owners = 0
        let index = resolver(library, base)!
        let sliceWrites = QueueObservation.owners
        let unknown = try index.resolve(outsider)
        var checks: [String: Bool] = [:]
        checks["missingUsesStoredLocator"] = try index.resolve(missing).title == "preserved locator"
        checks["currentIsAdmittedWithoutUpcomingOrRecent"] = try index.resolve(currentOnly).title == "playing locator"
        checks["laterNativeBeatsLaterBacking"] = try index.resolve(b).title == "later native"
        checks["unknownRemainsUnavailable"] = unknown.publishedAvailability == .unavailable && unknown.capabilities == [.inspect]

        func outcome(_ catalog: WallpaperLibraryCatalog, _ relations: UserCollectionsSnapshot, _ requested: [WallpaperReference],
                     _ current: WallpaperReference, _ pending: WallpaperReference?, _ mode: WallpaperPlaybackSequence.Mode) throws -> [String] {
            let index = resolver(catalog, relations)
            let history = try index.map { i in
                try WallpaperLibraryQuery.recentReferences(relations, resolver: i).map(i.resolve)
            } ?? []
            let selected = try index?.canonical(current) ?? current
            let projected = queueRows(history: history, references: requested, current: selected, pending: pending,
                                      mode: mode, resolver: index)
            return [String(projected.1)] + projected.0.map { row in
                switch row {
                case .wallpaper(let item, let place):
                    return "\(row.id)|\(item.providerReference.sourceID)|\(item.title)|\(item.publishedAvailability.rawValue)|\(place.isSelectable)"
                case .message(let value): return value
                }
            }
        }
        var tiny = WallpaperLibraryCatalog()
        tiny.videos = [item(a), item(b), item(d)]
        var badLibrary = library
        let badOne = ref("cycle-1"), badTwo = ref("cycle-2")
        badLibrary.downloads.append(item(badOne))
        let bad = state(aliases: [alias(badOne, badTwo), alias(badTwo, badOne)])
        let exactA = ref("e\u{301}"), exactB = ref("\u{e9}"), backupOnly = ref("backing-only")
        var identityCatalog = library
        identityCatalog.videos += [item(exactA, "decomposed"), item(backupOnly, "first backing", from: a)]
        identityCatalog.images += [item(exactB, "composed")]
        identityCatalog.downloads += [item(backupOnly, "late backing", from: b)]
        let duplicateLocators = UserCollectionsSnapshot(revision: base.revision, resetEpoch: base.resetEpoch,
            playlists: [], members: [], favorites: [], recent: [], aliases: [],
            locators: [.init(reference: missing, locator: .init(titleHint: "previous")),
                       .init(reference: b, locator: .init(titleHint: "must not override native")),
                       .init(reference: missing, locator: .init(titleHint: "last wins"))])
        let exactIndex = resolver(identityCatalog, duplicateLocators)!
        checks["exactDistinctIDsAndEarliestBackingPreserveOriginalOwnership"] =
            try [exactA, exactB, backupOnly].map { try exactIndex.resolve($0).title } == ["decomposed", "composed", "first backing"]
        checks["storedLocatorWinsLastOnlyWhenNeitherSourceOwnsReference"] =
            try [missing, b].map { try exactIndex.resolve($0).title } == ["last wins", "later native"]
        checks["presentationNeverInventsARecordForUnloadedProvider"] =
            try exactIndex.resolveForPresentation(missing, loadedProviders: []) == nil
            && exactIndex.resolveForPresentation(missing, loadedProviders: [.videoLibrary])?.title == "last wins"
        let originalAlias = ref("old-b")
        let healthyAliases = state(aliases: [alias(originalAlias, b)])
        checks["unrelatedCatalogAliasCycleStillRefusesFullResolver"] = resolver(badLibrary, bad) == nil
        checks["unrelatedLocatorAliasCycleStillRefusesFullResolver"] = resolver(library,
            .init(revision: base.revision, resetEpoch: base.resetEpoch, playlists: [], members: [], favorites: [],
                  recent: [], aliases: bad.aliases, locators: [.init(reference: badOne, locator: .init())])) == nil
        let projection = try [
            "small": outcome(library, base, [b, d], a, b, .sequential),
            "changedOrder": outcome(library, base, [d, b, a], c, nil, .sequential),
            "dense": outcome(tiny, base, [b, d, c], a, nil, .sequential),
            "random": outcome(library, base, [b, d], a, d, .random),
            "loop": outcome(library, base, [], a, nil, .loop),
            "failedWholeAlias": outcome(badLibrary, bad, [b, d], a, nil, .sequential),
            "healthyAlias": outcome(library, healthyAliases, [originalAlias, missing, d], b, d, .random),
            "onlyBackingAndUnicodeBytes": outcome(identityCatalog, duplicateLocators, [exactA, exactB, backupOnly], a, nil, .sequential),
            "duplicateLocator": outcome(identityCatalog, duplicateLocators, [missing, b], a, missing, .sequential),
            "recentLimit": outcome(library, state(history: (0..<59).map { recent(ref("video-\($0)"), Int64($0)) }
                + [recent(missing, 100)]), [b, d], a, nil, .sequential)
        ]
        checks["nextAfterCurrentAndOriginalHistoryOrder"] = projection["small"]?.first == "2"
            && projection["small"]?[1].contains("preserved locator") == true
            && projection["small"]?[2].contains("|c|c|") == true
            && projection["small"]?[3].hasSuffix("|false") == true
        checks["historyStillCapsAtFifty"] = projection["recentLimit"]?.first == "50"
        checks["randomAndLoopMessagesUnchanged"] = projection["random"]?.contains("Shuffle Candidates") == true
            && projection["loop"]?.last == "Current Wallpaper Repeats"

        let sessions = Self()
        sessions.workspace.catalog.catalog = library
        sessions.workspace.relationships = base
        let queueSource = WallpaperPlaybackSequence.Source.page(.playlist(UUID()))
        func playing(_ present: WallpaperReference, upcoming: [WallpaperReference], revision: UInt64,
                     source: WallpaperPlaybackSequence.Source) throws {
            let entries = ([present] + upcoming).map {
                WallpaperPlaybackSequence.Entry(reference: $0, runtime: .video, isPlayable: true)
            }
            let snapshot = try WallpaperPlaybackSequence.Snapshot(source: source, revision: revision, entries: entries)
            let ticket = PlaybackSwitchTicket(epoch: revision, id: UUID(), runtime: .video)
            if let proposal = sessions.manager.libraryPlaybackSequence.proposeSelection(present, from: snapshot) {
                precondition(sessions.manager.libraryPlaybackSequence.stage(proposal, ticket: ticket))
                precondition(sessions.manager.libraryPlaybackSequence.commit(ticket) != nil)
            } else { preconditionFailure("could not start selection") }
            sessions.synchronize()
        }
        QueueObservation.preparations = 0
        try playing(a, upcoming: [b], revision: 1, source: queueSource)
        checks["actualSynchronizePreparesRowsAndSkipsUnchangedReceipt"] =
            sessions.queueRow(for: .upcoming(b)).map { $0.id } == .upcoming(b)
        let beforeUnchanged = sessions.dataSource.applies.count + sessions.table.reloads.count
        sessions.synchronize()
        checks["actualSynchronizePreparesRowsAndSkipsUnchangedReceipt"] =
            checks["actualSynchronizePreparesRowsAndSkipsUnchangedReceipt"] == true
            && sessions.dataSource.applies.count + sessions.table.reloads.count == beforeUnchanged
        let nextSource = WallpaperPlaybackSequence.Source.page(.playlist(UUID()))
        try playing(a, upcoming: [d], revision: 2, source: nextSource)
        checks["actualNewSmallPlaylistDoesNotReuseScopeBoundToPreviousList"] = sessions.queueRow(for: .upcoming(d)) != nil
            && sessions.queueRow(for: .upcoming(b)) == nil
        checks["sameCatalogAndHistoryUseExactlyOneFullPreparationAcrossTwoPlaylists"] = QueueObservation.preparations == 1
        let afterHistory = UserCollectionsSnapshot(revision: base.revision + 1, resetEpoch: base.resetEpoch,
            playlists: [], members: [], favorites: [], recent: [recent(b, 11), recent(missing, 10)],
            aliases: [], locators: base.locators)
        sessions.workspace.relationships = afterHistory
        sessions.synchronize()
        checks["actualRecentPublicationKeepsOrderAndOffDiskHint"] =
            Array(sessions.dataSource.value.itemIdentifiers.prefix(2)) == [.history(missing), .history(b)]
            && sessions.queueRow(for: .history(missing)).map { $0.id } == .history(missing)
        checks["newRecentRevisionPreparesExactlyOnce"] = QueueObservation.preparations == 2
        #if !ORIGINAL_PANEL
        sessions.workspace.relationships = .init(revision: afterHistory.revision, resetEpoch: UUID(),
            playlists: [], members: [], favorites: [], recent: [], aliases: [], locators: [])
        sessions.synchronize()
        checks["actualResetWithReusedRevisionDropsStaleHistory"] =
            sessions.dataSource.value.itemIdentifiers == [.upcoming(d)] && QueueObservation.preparations == 3
        #endif

        let panel = Self()
        func row(_ id: WallpaperReference, _ title: String? = nil, preparing: Bool = false) -> Row {
            .wallpaper(item(id, title), .upcoming(id, preparing: preparing))
        }
        let original = [row(a), row(b)], changed = [row(a), row(b, "new metadata", preparing: true)]
        _ = panel.applyRows(original, animatingAfter: nil)
        let previousSets = panel.offsetSets
        var sameOrderSynchronous = false
        panel.table.onReload = { [unowned panel] in
            sameOrderSynchronous = panel.dataSource.snapshot().itemIdentifiers == changed.map(\.id)
                && panel.queueRow(for: changed[1].id) == changed[1]
        }
        _ = panel.applyRows(changed, animatingAfter: 0)
        let sameRowsOffsetSets = panel.offsetSets - previousSets
        checks["matchingIDsReloadOnlyChangedRowWithNewMetadata"] = panel.table.reloads == [IndexSet(integer: 1)]
            && panel.dataSource.applies.count == 1 && sameOrderSynchronous
        panel.table.onReload = nil

        let reordered = [row(b, "reordered"), row(a)]
        var inApply = false
        panel.dataSource.beforeApply = { [unowned panel] in
            inApply = panel.dataSource.snapshot().itemIdentifiers == changed.map(\.id)
                && panel.queueRow(for: reordered[0].id) == reordered[0]
                && panel.queueRow(for: reordered[1].id) == reordered[1]
        }
        let previous = panel.applyRows(reordered, animatingAfter: 0)
        panel.dataSource.beforeApply = nil
        checks["newRowsVisibleDuringNativeApplyWhileOldIDsStillVisible"] = inApply && previous == changed.map(\.id)
            && panel.dataSource.applies.last?.animated == false

        panel.dataSource.value.itemIdentifiers = changed.map(\.id)
        _ = panel.applyRows(changed, animatingAfter: 0)
        checks["nativeSnapshotAheadOfInstalledModelUsesIDFallback"] = panel.table.reloads.last == IndexSet(integer: 1)
            && panel.queueRow(for: changed[0].id) == changed[0] && panel.queueRow(for: changed[1].id) == changed[1]

        let added = [changed[0], row(b, "changed again"), row(c)]
        _ = panel.applyRows(added, animatingAfter: 0)
        checks["stablePrefixStillAnimatesAndReloadsSurvivor"] = panel.dataSource.applies.last?.animated == true
            && panel.dataSource.applies.last?.items == [changed[1].id]
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion = true
        _ = panel.applyRows(changed, animatingAfter: 0)
        checks["reduceMotionStillSuppressesDiffAnimation"] = panel.dataSource.applies.last?.animated == false
        _ = panel.applyRows([], animatingAfter: nil)
        checks["emptyDropsOldOffsetsAndRows"] = panel.dataSource.snapshot().itemIdentifiers.isEmpty
            && panel.queueRow(for: original[0].id) == nil
        return ["checks": checks, "projection": projection,
                "counts": ["sliceWrites": sliceWrites, "sameRowsOffsetSets": sameRowsOffsetSets]]
    }
}

@main private enum RunPlaybackQueueRefreshChecks {
    static func main() throws {
        let receipt = try WallpaperPlaybackQueuePanel.verify()
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
