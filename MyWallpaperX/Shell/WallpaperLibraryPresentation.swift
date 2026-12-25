import Combine
import Foundation

nonisolated struct WallpaperLibraryPresentationState: Sendable {
    struct DirectoryRevision: Equatable, Sendable {
        let catalog: UInt64
        let relationships: Int64
        let resetEpoch: UUID

        init(_ catalog: WallpaperLibraryCatalog, _ relationships: UserCollectionsSnapshot) {
            self.catalog = catalog.revision
            self.relationships = relationships.revision
            resetEpoch = relationships.resetEpoch
        }
    }

    // Only a successful unfiltered directory result can supply artwork facts.
    var unfilteredDirectoryRevision: DirectoryRevision?
    // Receipt for the existing rows, invalidated by any accepted source update
    // while outside the directory (including same-revision replacement).
    fileprivate(set) var acceptedDirectorySearch: String?
    var page: WallpaperLibraryPage = .videos
    var query = WallpaperLibraryQueryState()
    var queryResult = WallpaperLibraryPageResult(items: [], unfilteredCount: 0)
    var directoryEntries: [WallpaperPlaylistDirectoryEntry] = []
    var selectionState = WallpaperLibrarySelectionState()
    var directoryScrollAnchor: UUID?
    var directoryScrollOffset: Double?
    var directoryScrollAtTop: Bool?
    var lastError: String?
    var lastErrorEvent: UInt64 = 0
    var allowsEditing = true

    func unfilteredDirectoryEntries(matching revision: DirectoryRevision) -> [WallpaperPlaylistDirectoryEntry]? {
        unfilteredDirectoryRevision == revision ? directoryEntries : nil
    }
}

/// Organization may finish after source projection or user navigation. This
/// receipt identifies only the original selection intent, never source truth.
nonisolated struct WallpaperLibrarySelectionReceipt: Sendable {
    fileprivate let id = UUID()
}

/// Page navigation and view sessions only. Catalog/relationships arrive from
/// their existing owners; browsing never changes the playback source or output.
@MainActor final class WallpaperLibraryPresentation: ObservableObject {
    static let settingsKey = "wallpaperLibraryPresentation.v1"
    /// Consumers subscribe to this value once, never assemble several publishers.
    @Published private(set) var state = WallpaperLibraryPresentationState()
    var page: WallpaperLibraryPage { state.page }
    var queryState: WallpaperLibraryQueryState { state.query }
    var queryResult: WallpaperLibraryPageResult { state.queryResult }
    var directoryEntries: [WallpaperPlaylistDirectoryEntry] { state.directoryEntries }
    var selectionState: WallpaperLibrarySelectionState { state.selectionState }
    var lastError: String? { state.lastError }
    var directoryScrollAnchor: UUID? { state.directoryScrollAnchor }
    var directoryScrollOffset: Double? { state.directoryScrollOffset }
    var directoryScrollAtTop: Bool? { state.directoryScrollAtTop }
    // Retain only one successful count, never its projected rows. The selected
    // types, sort order and viewport do not affect this unrestricted count.
    private var unrestrictedCounts: (page: WallpaperLibraryPage, query: WallpaperLibraryQueryState, values: [WallpaperMediaKind: Int])?

    /// Type counts honor the other facets and search. The
    /// active type is removed only for these counts; no source owner is read.
    var mediaKindCounts: [WallpaperMediaKind: Int] {
        guard let catalog, let relationships else { return [:] }
        var result = queryResult
        var query = queryState
        let active = !query.kinds.isEmpty
        if active || !relationshipsKnown {
            query.kinds = []
            query.sort = .sourceOrder
            if let last = unrestrictedCounts, last.page == page,
               last.query.hasSameFacets(as: query), last.query.search.utf8.elementsEqual(query.search.utf8) {
                return last.values
            }
            guard let projected = try? WallpaperLibraryQuery.project(page: page, state: query, catalog: catalog, relationships: relationships, omitsPendingMembers: true) else { return [:] }
            result = projected
        }
        let items = result.items
        var counts: [WallpaperMediaKind: Int] = [:]
        for index in items.indices { counts[items[index].kind, default: 0] += 1 }
        if active, relationshipsKnown {
            query.scrollAnchor = nil
            unrestrictedCounts = (page, query, counts)
        }
        return counts
    }
    /// The injected relationship writer. Recovery can browse without one.
    let collections: UserCollectionsController?
    var canEditCollections: Bool { state.allowsEditing && collections != nil && collections?.isResetting == false }
    var permitsDirectoryReordering: Bool {
        page == .playlists && queryState.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private struct DirectoryProjection {
        let entries: [WallpaperPlaylistDirectoryEntry]
        let search: String
        let unfilteredRevision: WallpaperLibraryPresentationState.DirectoryRevision?

        init(query: WallpaperLibraryQueryState, catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
             previous: WallpaperLibraryPresentationState? = nil) throws {
            search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.hasFacets, let previous, let accepted = previous.acceptedDirectorySearch,
               search.utf8.elementsEqual(accepted.utf8) {
                entries = previous.directoryEntries
            } else {
                entries = try WallpaperLibraryQuery.directory(state: query, catalog: catalog, relationships: relationships)
            }
            unfilteredRevision = search.isEmpty ? .init(catalog, relationships) : nil
        }
    }

    private struct Session {
        var query = WallpaperLibraryQueryState()
        var selection = WallpaperLibrarySelectionState()
    }
    private struct ProjectionKey: Hashable {
        let page: WallpaperLibraryPage
        let search: String
        let providers: Set<WallpaperProvider>
        let kinds: Set<WallpaperMediaKind>
        let ratings: Set<WallpaperContentRating>
        let resolutions: Set<WallpaperContentResolution>
        let sort: WallpaperLibrarySort?
        let ascending: Bool
        let catalogRevision: UInt64
        let relationshipsRevision: Int64
        let relationshipsKnown: Bool

        init(page: WallpaperLibraryPage, query: WallpaperLibraryQueryState,
             catalogRevision: UInt64, relationshipsRevision: Int64, relationshipsKnown: Bool) {
            self.page = page; search = query.search; providers = query.providers
            kinds = query.kinds; ratings = query.ratings; resolutions = query.resolutions
            sort = query.sort; ascending = query.ascending
            self.catalogRevision = catalogRevision
            self.relationshipsRevision = relationshipsRevision
            self.relationshipsKnown = relationshipsKnown
        }
    }
    private final class LocationAttempt {
        var deferredKeys: [ProjectionKey] = []
    }

    private var projectionCache: [ProjectionKey: WallpaperLibraryQuery.PreparedLocation] = [:]
    // Releasing unreachable rows must not extend the eight-insertion window.
    private var projectionInsertions = 0
    private struct PendingSelectionOperation {
        let page: WallpaperLibraryPage
        let resetEpoch: UUID
        let displayed: [WallpaperReference]
        let targets: Set<WallpaperReference>
        let selection: WallpaperLibrarySelectionState
        let waitsForRemoval: Bool
        var expectedSessionID: UUID
        var succeeded: Set<WallpaperReference>?
    }
    private struct SavedQuery: Codable {
        let page: WallpaperLibraryPage
        let query: WallpaperLibraryQueryState

        private enum CodingKeys: String, CodingKey { case page, query }

        init(page: WallpaperLibraryPage, query: WallpaperLibraryQueryState) {
            self.page = page; self.query = query
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            page = try values.decode(WallpaperLibraryPage.self, forKey: .page)
            query = try WallpaperLibraryQueryState(from: values.superDecoder(forKey: .query), migratingAdultFilter: page == .downloads)
        }
    }
    private struct SavedState: Codable {
        let version = 4
        let page: WallpaperLibraryPage
        let queries: [SavedQuery]
        let directoryScrollAnchor: UUID?
        let directoryScrollOffset: Double?
        let directoryScrollAtTop: Bool?

        private enum CodingKeys: String, CodingKey {
            case version, page, queries, directoryScrollAnchor, directoryScrollOffset, directoryScrollAtTop
        }

        init(page: WallpaperLibraryPage, queries: [SavedQuery], directoryScrollAnchor: UUID?, directoryScrollOffset: Double?, directoryScrollAtTop: Bool?) {
            self.page = page; self.queries = queries; self.directoryScrollAnchor = directoryScrollAnchor
            self.directoryScrollOffset = directoryScrollOffset; self.directoryScrollAtTop = directoryScrollAtTop
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let version = try values.decode(Int.self, forKey: .version)
            guard version == 4 else { throw SettingsFailure.unsupportedFormat(version) }
            page = try values.decode(WallpaperLibraryPage.self, forKey: .page)
            queries = try values.decode([SavedQuery].self, forKey: .queries)
            directoryScrollAnchor = try values.decodeIfPresent(UUID.self, forKey: .directoryScrollAnchor)
            directoryScrollOffset = try values.decodeIfPresent(Double.self, forKey: .directoryScrollOffset)
            directoryScrollAtTop = try values.decodeIfPresent(Bool.self, forKey: .directoryScrollAtTop)
        }
    }
    private let defaults: UserDefaults
    private var sessions: [WallpaperLibraryPage: Session] = [:]
    private var mayWriteSettings = true
    private var lastSavedData: Data?
    private var encodedSettings: SavedState?
    private var settingsError: String?
    private var catalog: WallpaperLibraryCatalog?
    var relationshipsRevision: Int64? { relationships?.revision }
    private var relationships: UserCollectionsSnapshot?
    private var relationshipsKnown = true
    private var pendingRemovals: [UUID: PendingSelectionOperation] = [:]

    init(collections: UserCollectionsController?, defaults: UserDefaults) {
        self.collections = collections
        self.defaults = defaults
        restoreSettings()
    }

    /// A failed query leaves the last valid page, items and relationship input
    /// intact. An empty successful result is therefore distinct from failure.
    @discardableResult
    func update(catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot, relationshipsKnown: Bool = true) -> Bool {
        // Queued Combine deliveries cannot replace a later accepted fact with
        // an older snapshot, including one from before a deletion or reset.
        if let previous = self.catalog, catalog.revision < previous.revision { return false }
        if let previous = self.relationships, relationships.revision < previous.revision { return false }
        var nextPage = page
        if relationshipsKnown, case .playlist(let id) = page, !relationships.playlists.contains(where: { $0.id == id }) {
            nextPage = .playlists
        }
        do {
            var nextSessions = sessions
            let didReset = self.relationships.map { $0.resetEpoch != relationships.resetEpoch } ?? false
            if didReset {
                clearProjections()
                // The store's reset epoch is the existing authority. Revoke
                // every view receipt, including remote pages, before any late
                // catalog can make an old reference visible again.
                for key in Array(nextSessions.keys) {
                    nextSessions[key]?.selection = WallpaperLibrarySelectionState()
                    nextSessions[key]?.query.scrollAnchor = nil
                    nextSessions[key]?.query.scrollOffset = nil
                    nextSessions[key]?.query.scrollAtTop = nil
                }
            }
            let query = nextSessions[nextPage]?.query ?? .init()
            let result = try projectCached(page: nextPage, query: query, catalog: catalog, relationships: relationships, relationshipsKnown: relationshipsKnown)
            let directory = nextPage == .playlists
                ? try DirectoryProjection(query: query, catalog: catalog, relationships: relationships) : nil
            var session = nextSessions[nextPage] ?? Session()
            let previousSessionID = session.selection.sessionID
            try reconcile(&session, page: nextPage, items: result.items, relationships: relationships)
            if nextPage != page { session.selection = WallpaperLibrarySelectionState() }
            if didReset || nextPage != page { pendingRemovals.removeAll() }
            else { advanceRemovalSessions(page: nextPage, from: previousSessionID, to: session.selection.sessionID) }
            try settleRemovals(in: &session, page: nextPage, items: result.items, catalog: catalog, relationships: relationships)
            // Every accepted input replaces the count scope, even at the same revision.
            unrestrictedCounts = nil
            let advanced = self.catalog?.revision != catalog.revision || self.relationships?.revision != relationships.revision
            self.catalog = catalog
            self.relationships = relationships
            self.relationshipsKnown = relationshipsKnown
            // Verify only visited lists and the directory anchor. A hit in a
            // small set of demands doesn't justify rebuilding every playlist ID.
            var anchor = didReset ? nil : directoryScrollAnchor
            if relationshipsKnown {
                var unchecked = Set(nextSessions.keys.compactMap { key -> UUID? in
                    if case .playlist(let id) = key { return id }
                    return nil
                })
                if let anchor { unchecked.insert(anchor) }
                if !unchecked.isEmpty {
                    for list in relationships.playlists {
                        if unchecked.remove(list.id) != nil, unchecked.isEmpty { break }
                    }
                    for id in unchecked { nextSessions.removeValue(forKey: .playlist(id)) }
                    if let value = anchor, unchecked.contains(value) { anchor = nil }
                }
            }
            let removedAnchor = directoryScrollAnchor != nil && anchor == nil
            nextSessions[nextPage] = session
            sessions = nextSessions
            state = WallpaperLibraryPresentationState(unfilteredDirectoryRevision: directory?.unfilteredRevision,
                acceptedDirectorySearch: directory?.search, page: nextPage, query: session.query, queryResult: result,
                directoryEntries: directory?.entries ?? directoryEntries, selectionState: session.selection,
                directoryScrollAnchor: anchor,
                directoryScrollOffset: didReset || removedAnchor ? nil : directoryScrollOffset,
                directoryScrollAtTop: didReset ? nil : removedAnchor ? (directoryScrollAtTop == true ? true : nil) : directoryScrollAtTop,
                lastError: settingsError, allowsEditing: state.allowsEditing)
            persistSettings()
            // Retire at most one large page per advance after notifying observers.
            // Newer projections can still be retried after a failed reconciliation.
            if advanced, projectionCache.count > 1 {
                let expired = projectionCache.lazy.filter { key, _ in
                    key.catalogRevision < catalog.revision || key.relationshipsRevision < relationships.revision
                }
                if let key = expired.max(by: { $0.value.result.items.count < $1.value.result.items.count })?.key {
                    projectionCache.removeValue(forKey: key)
                }
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    @discardableResult
    func switchPage(_ newPage: WallpaperLibraryPage) -> Bool {
        guard newPage != page else { return true }
        return present(newPage, query: sessions[newPage]?.query ?? .init(), entering: true)
    }

    func locate(_ reference: WallpaperReference, on destination: WallpaperLibraryPage,
                playbackQuery: WallpaperLibraryQueryState? = nil) -> Bool {
        let saved = sessions[destination]?.query ?? .init()
        var queries = [saved]
        if var captured = playbackQuery {
            captured.sort = saved.sort
            captured.ascending = saved.ascending
            captured.preferredColumns = saved.preferredColumns
            captured.scrollAnchor = saved.scrollAnchor
            captured.scrollOffset = saved.scrollOffset
            captured.scrollAtTop = saved.scrollAtTop
            if captured != saved { queries.append(captured) }
        }
        var unfiltered = saved
        unfiltered.search = ""
        unfiltered.clearFacets()
        if !queries.contains(unfiltered) { queries.append(unfiltered) }
        // A failed attempt can defer ordering only during this locate.
        // Finish any survivor even if no later attempt found the target.
        let attempt = LocationAttempt()
        defer { finishLocationProjections(attempt) }
        return queries.contains { query in
            present(destination, query: query, entering: destination != page, locating: reference, locationAttempt: attempt)
        }
    }

    @discardableResult
    func setQueryState(_ state: WallpaperLibraryQueryState) -> Bool {
        present(page, query: state, entering: false)
    }

    /// Profile settings bridge only the Videos sort. Navigation and every
    /// other query field remain owned by their existing view sessions.
    func videoSortPreference() throws -> WallpaperLibraryVideoSortPreference {
        let query = sessions[.videos]?.query ?? .init()
        guard let mode = WallpaperLibraryVideoSortPreference.Mode(rawValue: (query.sort ?? .sourceOrder).rawValue) else {
            throw WallpaperLibraryVideoSortError.unsupported
        }
        return WallpaperLibraryVideoSortPreference(mode: mode, ascending: query.ascending)
    }

    func validateVideoSortPatch(_ patch: WallpaperLibraryVideoSortPatch, resetEpoch: UUID) throws {
        guard collections?.isResetting == false, collections?.snapshot.resetEpoch == resetEpoch else {
            throw UserCollectionsError.staleResetEpoch
        }
        guard mayWriteSettings else {
            throw WallpaperLibraryVideoSortError.readOnly
        }
        let current = try videoSortPreference()
        guard current == patch.before || current == patch.target else { throw WallpaperLibraryVideoSortError.changed }
    }

    func applyVideoSortPatch(_ patch: WallpaperLibraryVideoSortPatch, resetEpoch: UUID) throws {
        try validateVideoSortPatch(patch, resetEpoch: resetEpoch)
        if try videoSortPreference() != patch.target {
            var session = sessions[.videos] ?? Session()
            session.query.sort = WallpaperLibrarySort(rawValue: patch.target.mode.rawValue)
            session.query.ascending = patch.target.ascending
            if page == .videos {
                guard present(.videos, query: session.query, entering: false) else {
                    throw WallpaperLibraryVideoSortError.unsupported
                }
            } else {
                sessions[.videos] = session
                persistSettings()
            }
        }
        guard defaults.synchronize() else {
            throw WallpaperLibraryVideoSortError.persistenceFailed
        }
    }

    func setScrollAnchor(_ reference: WallpaperReference?, offset: Double? = nil, atTop: Bool? = nil,
                         page targetPage: WallpaperLibraryPage? = nil) {
        guard reference?.sourceID.isEmpty != true else { report(UserCollectionsError.invalidReference); return }
        guard offset?.isFinite != false else { report(SettingsFailure.invalid); return }
        let target = targetPage ?? page
        // A departing native view cannot recreate a session whose UUID was
        // deleted by the latest accepted relationship owner (including reset).
        if relationshipsKnown, case .playlist(let id) = target, let relationships,
           !relationships.playlists.contains(where: { $0.id == id }) { return }
        var session = sessions[target] ?? Session()
        guard session.query.scrollAnchor != reference || session.query.scrollOffset != offset || session.query.scrollAtTop != atTop else { return }
        session.query.scrollAnchor = reference
        session.query.scrollOffset = offset
        session.query.scrollAtTop = atTop
        sessions[target] = session
        // A settled receipt can arrive while leaving its page. Persist that
        // session without projecting it over the newly visible page.
        if target == page {
            var next = state
            next.query = session.query
            state = next
        }
        persistSettings()
    }

    func setDirectoryScrollAnchor(_ id: UUID?, offset: Double? = nil, atTop: Bool? = nil) {
        guard offset?.isFinite != false else { report(SettingsFailure.invalid); return }
        guard directoryScrollAnchor != id || directoryScrollOffset != offset || directoryScrollAtTop != atTop else { return }
        var next = state
        next.directoryScrollAnchor = id
        next.directoryScrollOffset = offset
        next.directoryScrollAtTop = atTop
        state = next
        persistSettings()
    }

    /// Fixed-ID completions use expectedSessionID. A later selection or return
    /// visit cannot be cleared or changed by an earlier asynchronous action.
    @discardableResult
    func setSelection(_ references: Set<WallpaperReference>, focused: WallpaperReference? = nil,
                      isSelecting: Bool = false, expectedSessionID: UUID? = nil) -> Bool {
        if let expectedSessionID, expectedSessionID != selectionState.sessionID { return false }
        if !page.supportsMultipleSelection && (isSelecting || references.count > 1) { return false }
        guard references != selectionState.references || focused != selectionState.focusedReference
                || isSelecting != selectionState.isSelecting else { return true }
        var session = sessions[page] ?? Session()
        var next = session.selection
        next.references = references
        next.focusedReference = focused
        next.isSelecting = isSelecting
        if !page.isRemoteBrowse, catalog != nil {
            (next.references, next.focusedReference) = visibleSelection(references, focus: focused, in: queryResult.items)
        }
        guard next != session.selection else { return true }
        next.sessionID = UUID()
        pendingRemovals.removeAll()
        session.selection = next
        sessions[page] = session
        var snapshot = state
        snapshot.selectionState = next
        state = snapshot
        return true
    }

    func selectionBinding(for page: WallpaperLibraryPage) -> WallpaperLibrarySelectionBinding {
        let inactive = WallpaperLibrarySelectionState()
        return .init(current: { [weak self] in
            guard let self, self.page == page else { return inactive }
            return selectionState
        }, commit: { [weak self] next in
            guard let self, self.page == page else { return nil }
            return acceptSelection(next)
        })
    }

    func acceptSelection(_ next: WallpaperLibrarySelectionState) -> UUID? {
        guard setSelection(next.references, focused: next.focusedReference,
            isSelecting: next.isSelecting, expectedSessionID: next.sessionID) else { return nil }
        return selectionState.sessionID
    }

    /// Capture the displayed order before the confirmation sheet. A context
    /// menu on an unselected card still removes that card, but never borrows
    /// somebody else's selection to force an adjacent selection afterwards.
    func beginRemoval(_ references: Set<WallpaperReference>, from page: WallpaperLibraryPage) -> WallpaperLibrarySelectionReceipt? {
        guard page == self.page, !references.isEmpty, !page.isRemoteBrowse,
              let relationships else { return nil }
        // A newer explicit removal is another user intent. Do not retain a
        // backlog of old selection adjustments while a same-ID row reappears.
        pendingRemovals.removeAll()
        let receipt = WallpaperLibrarySelectionReceipt()
        pendingRemovals[receipt.id] = PendingSelectionOperation(page: page, resetEpoch: relationships.resetEpoch,
            displayed: queryResult.items.map(\.reference), targets: references, selection: selectionState,
            waitsForRemoval: true, expectedSessionID: selectionState.sessionID)
        return receipt
    }

    /// Only an operation on the current multi-selection may finish that mode.
    /// Projection reconciliation advances this same receipt; a new user
    /// selection, page visit or reset revokes it through the existing owner.
    func beginOrganizationOperation(_ references: Set<WallpaperReference>) -> WallpaperLibrarySelectionReceipt? {
        guard selectionState.isSelecting, !references.isEmpty, references == selectionState.references,
              let relationships else { return nil }
        pendingRemovals.removeAll()
        let receipt = WallpaperLibrarySelectionReceipt()
        pendingRemovals[receipt.id] = PendingSelectionOperation(page: page, resetEpoch: relationships.resetEpoch,
            displayed: [], targets: references, selection: selectionState, waitsForRemoval: false,
            expectedSessionID: selectionState.sessionID)
        return receipt
    }

    func completeOrganizationOperation(_ receipt: WallpaperLibrarySelectionReceipt?, succeeded: Bool) {
        guard let receipt, let pending = pendingRemovals.removeValue(forKey: receipt.id),
              !pending.waitsForRemoval, succeeded, pending.page == page,
              pending.resetEpoch == relationships?.resetEpoch,
              pending.expectedSessionID == selectionState.sessionID else { return }
        let selection = selectionState
        let focus = selection.focusedReference.flatMap { selection.references.contains($0) ? $0 : nil }
            ?? queryResult.items.first(where: { selection.references.contains($0.reference) })?.reference
        _ = setSelection(focus.map { [$0] } ?? [], focused: focus, isSelecting: false,
            expectedSessionID: pending.expectedSessionID)
    }

    /// Services/Store report actual successes. Selection waits for their real
    /// projection to omit those references; this does not hide or edit a row.
    func completeRemoval(_ receipt: WallpaperLibrarySelectionReceipt?, succeeded: Set<WallpaperReference>) {
        guard let receipt, var pending = pendingRemovals[receipt.id] else { return }
        guard pending.page == page, pending.resetEpoch == relationships?.resetEpoch,
              pending.expectedSessionID == selectionState.sessionID else {
            pendingRemovals.removeValue(forKey: receipt.id)
            return
        }
        pending.succeeded = succeeded.intersection(pending.targets)
        guard pending.succeeded?.isEmpty == false else {
            pendingRemovals.removeValue(forKey: receipt.id)
            return
        }
        pendingRemovals[receipt.id] = pending
        guard let catalog, let relationships else { return }
        do {
            var session = sessions[page] ?? Session()
            try settleRemovals(in: &session, page: page, items: queryResult.items, catalog: catalog, relationships: relationships)
            guard session.selection != selectionState else { return }
            sessions[page] = session
            var next = state
            next.selectionState = session.selection
            state = next
        } catch { report(error) }
    }

    private func advanceRemovalSessions(page: WallpaperLibraryPage, from previous: UUID, to current: UUID) {
        for id in Array(pendingRemovals.keys) where pendingRemovals[id]?.page == page
            && pendingRemovals[id]?.expectedSessionID == previous {
            pendingRemovals[id]?.expectedSessionID = current
        }
    }

    private func settleRemovals(in session: inout Session, page: WallpaperLibraryPage, items: [WallpaperContentItem],
                                catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot) throws {
        let eligible = pendingRemovals.filter { $0.value.waitsForRemoval && $0.value.page == page && $0.value.resetEpoch == relationships.resetEpoch
            && $0.value.expectedSessionID == session.selection.sessionID && $0.value.succeeded != nil }
        guard !eligible.isEmpty else { return }
        // Filters are not deletion evidence. Check the unfiltered page using
        // the same query owner and normalize any aliases learned while waiting.
        // Download date/title order is only for presentation. Here only
        // presence matters, and adjacency still uses the captured display.
        let presenceQuery = page == .downloads ? WallpaperLibraryQueryState(sort: .sourceOrder) : .init()
        let present = Set(try WallpaperLibraryQuery.project(page: page, state: presenceQuery, catalog: catalog,
            relationships: relationships).items.map(\.reference))
        let aliases: [WallpaperReference: WallpaperReference]?
        if relationships.aliases.isEmpty { aliases = nil }
        else {
            let all = eligible.values.reduce(into: Set<WallpaperReference>()) {
                $0.formUnion($1.displayed); $0.formUnion($1.targets); $0.formUnion($1.selection.references)
                if let focus = $1.selection.focusedReference { $0.insert(focus) }
            }
            aliases = try WallpaperLibraryQuery.canonicalReferences(all, relationships: relationships)
        }
        func canonical(_ reference: WallpaperReference) -> WallpaperReference? {
            if let aliases { return aliases[reference] }
            return reference
        }
        func canonicalSet(_ references: Set<WallpaperReference>) -> Set<WallpaperReference> {
            aliases == nil ? references : Set(references.compactMap(canonical))
        }
        var visibleReferences: Set<WallpaperReference>?
        for (id, pending) in eligible {
            let succeeded = canonicalSet(pending.succeeded!)
            guard succeeded.isDisjoint(with: present) else { continue }
            let visible = visibleReferences ?? Set(items.map(\.reference))
            visibleReferences = visible
            let original = pending.selection
            let selected = canonicalSet(original.references)
            let ordered = aliases == nil ? pending.displayed : pending.displayed.compactMap(canonical)
            var next = session.selection
            next.references = selected.subtracting(succeeded).intersection(visible)
            let originalFocus = original.focusedReference.flatMap(canonical)
            next.focusedReference = originalFocus.flatMap { next.references.contains($0) ? $0 : nil }
                ?? ordered.first(where: { next.references.contains($0) })
            let targets = canonicalSet(pending.targets)
            next.isSelecting = original.isSelecting && (succeeded != targets || targets != selected)
            if !original.isSelecting, pending.targets.count == 1, selected.count == 1,
               let target = pending.targets.first.flatMap(canonical), selected.contains(target),
               succeeded.contains(target), let index = ordered.firstIndex(of: target) {
                let following = ordered.dropFirst(index + 1).first { visible.contains($0) && !succeeded.contains($0) }
                let preceding = ordered.prefix(index).last { visible.contains($0) && !succeeded.contains($0) }
                let adjacent = following ?? preceding
                next.references = adjacent.map { [$0] } ?? []
                next.focusedReference = adjacent
            }
            pendingRemovals.removeValue(forKey: id)
            if next != session.selection {
                next.sessionID = UUID()
                session.selection = next
                // Another in-flight operation cannot take over this completed
                // action's new selection, even if it shared the old token.
                pendingRemovals.removeAll()
                break
            }
        }
    }

    private func present(_ requestedPage: WallpaperLibraryPage, query: WallpaperLibraryQueryState,
                         entering: Bool, locating reference: WallpaperReference? = nil,
                         locationAttempt: LocationAttempt? = nil) -> Bool {
        do {
            guard query.scrollAnchor?.sourceID.isEmpty != true else { throw UserCollectionsError.invalidReference }
            guard (3...6).contains(query.preferredColumns), query.scrollOffset?.isFinite != false else { throw SettingsFailure.invalid }
            let result: WallpaperLibraryPageResult
            var freshlyPrepared = false
            var directory: DirectoryProjection?
            var session = sessions[requestedPage] ?? Session()
            let clearsSelection = entering || reference != nil || session.selection.isSelecting && (
                query.search != session.query.search || !query.hasSameFacets(as: session.query))
            session.query = query
            if let catalog, let relationships {
                guard let located = try prepareCached(page: requestedPage, query: query, catalog: catalog,
                    relationships: relationships, relationshipsKnown: relationshipsKnown, locating: reference,
                    locationAttempt: locationAttempt, freshlyPrepared: &freshlyPrepared) else { return false }
                result = located
                if requestedPage == .playlists {
                    directory = try DirectoryProjection(query: query, catalog: catalog, relationships: relationships, previous: state)
                }
                let previousSessionID = session.selection.sessionID
                try reconcile(&session, page: requestedPage, items: result.items, relationships: relationships)
                if !clearsSelection {
                    advanceRemovalSessions(page: requestedPage, from: previousSessionID, to: session.selection.sessionID)
                    try settleRemovals(in: &session, page: requestedPage, items: result.items, catalog: catalog, relationships: relationships)
                }
            } else {
                guard reference == nil else { return false }
                result = WallpaperLibraryPageResult(items: [], unfilteredCount: 0)
            }
            if let locationAttempt, !locationAttempt.deferredKeys.isEmpty {
                // A cached superset may predate a same-revision update.
                let reusable = freshlyPrepared && !query.hasFacets
                    && query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let key = reusable ? catalog.flatMap { catalog in relationships.map {
                    ProjectionKey(page: requestedPage, query: query, catalogRevision: catalog.revision,
                        relationshipsRevision: $0.revision, relationshipsKnown: relationshipsKnown)
                } } : nil
                finishLocationProjections(locationAttempt, using: key.map { _ in result.items }, key: key)
            }
            if clearsSelection {
                sessions[page]?.selection = WallpaperLibrarySelectionState()
                session.selection = WallpaperLibrarySelectionState()
                if let reference {
                    session.selection.references = [reference]
                    session.selection.focusedReference = reference
                }
                pendingRemovals.removeAll()
            }
            sessions[requestedPage] = session
            state = WallpaperLibraryPresentationState(unfilteredDirectoryRevision: directory?.unfilteredRevision,
                acceptedDirectorySearch: directory?.search ?? state.acceptedDirectorySearch, page: requestedPage, query: session.query, queryResult: result,
                directoryEntries: directory?.entries ?? directoryEntries, selectionState: session.selection,
                directoryScrollAnchor: directoryScrollAnchor, directoryScrollOffset: directoryScrollOffset,
                directoryScrollAtTop: directoryScrollAtTop, lastError: settingsError, allowsEditing: state.allowsEditing)
            persistSettings()
            return true
        } catch {
            // report publishes synchronously and can reenter with new inputs.
            if let locationAttempt { finishLocationProjections(locationAttempt) }
            report(error)
            return false
        }
    }

    private func projectCached(page: WallpaperLibraryPage, query: WallpaperLibraryQueryState,
                               catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                               relationshipsKnown: Bool) throws -> WallpaperLibraryPageResult {
        var freshlyPrepared = false
        return try prepareCached(page: page, query: query, catalog: catalog, relationships: relationships,
            relationshipsKnown: relationshipsKnown, locating: nil, locationAttempt: nil,
            freshlyPrepared: &freshlyPrepared) ?? .init(items: [], unfilteredCount: 0)
    }

    private func prepareCached(page: WallpaperLibraryPage, query: WallpaperLibraryQueryState,
                               catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                               relationshipsKnown: Bool, locating: WallpaperReference?,
                               locationAttempt: LocationAttempt?, freshlyPrepared: inout Bool) throws -> WallpaperLibraryPageResult? {
        let key = ProjectionKey(page: page, query: query, catalogRevision: catalog.revision,
            relationshipsRevision: relationships.revision, relationshipsKnown: relationshipsKnown)
        let prepared: WallpaperLibraryQuery.PreparedLocation
        if let cached = projectionCache[key] {
            prepared = cached
        } else {
            if !relationshipsKnown, case .playlist = page {
                prepared = .init(.init(items: [], unfilteredCount: 0))
            } else {
                let rows = try WallpaperLibraryQuery.prepareLocation(page: page, state: query, catalog: catalog,
                    relationships: relationships, omitsPendingMembers: true, locating: locationAttempt == nil ? nil : locating)
                // The header redraws on selection and artwork changes; only
                // this fresh projection derives a count from the admitted rows.
                if case .playlist = page { prepared = rows.countingPlaylistPlayability() }
                else { prepared = rows }
            }
            if projectionInsertions >= 8 { clearProjections(keepingCapacity: true) }
            projectionCache[key] = prepared
            projectionInsertions += 1
            freshlyPrepared = true
            if prepared.ordering != nil { locationAttempt?.deferredKeys.append(key) }
        }
        if let locating {
            if freshlyPrepared, prepared.ordering != nil { return nil }
            // Deferred rows must be searched again on a later request. They
            // are not missing for a different target in the same query.
            guard prepared.result.items.contains(where: { $0.reference == locating }) else { return nil }
        }
        let result = prepared.materialized()
        if prepared.ordering != nil { projectionCache[key] = .init(result) }
        return result
    }

    private func clearProjections(keepingCapacity: Bool = false) {
        projectionCache.removeAll(keepingCapacity: keepingCapacity)
        projectionInsertions = 0
    }

    private func finishLocationProjections(_ locationAttempt: LocationAttempt,
                                           using allRows: [WallpaperContentItem]? = nil,
                                           key: ProjectionKey? = nil) {
        // The exact base input and sorting settings must match. Filtering an
        // already sorted superset then keeps each admitted row and tie order.
        let pending = locationAttempt.deferredKeys
        locationAttempt.deferredKeys.removeAll()
        for attempt in pending {
            guard let prepared = projectionCache[attempt], prepared.ordering != nil else { continue }
            if let allRows, let key, attempt.sort == key.sort, attempt.ascending == key.ascending,
               attempt.catalogRevision == key.catalogRevision,
               attempt.relationshipsRevision == key.relationshipsRevision,
               attempt.relationshipsKnown == key.relationshipsKnown {
                let target = Set(prepared.result.items.map(\.reference))
                let rows = allRows.filter { target.contains($0.reference) }
                if target.count == prepared.result.items.count, rows.count == target.count {
                    projectionCache[attempt] = .init(.init(items: rows, unfilteredCount: prepared.result.unfilteredCount,
                                                              playlistPlayableCount: prepared.result.playlistPlayableCount))
                    continue
                }
            }
            projectionCache[attempt] = .init(prepared.materialized())
        }
    }

    /// Avoid a page-wide set for sparse selections. A drag can leave focus
    /// on a visible but unselected card, so validate it independently.
    private func visibleSelection(_ references: Set<WallpaperReference>, focus: WallpaperReference?,
                                  in items: [WallpaperContentItem]) -> (Set<WallpaperReference>, WallpaperReference?) {
        if references.count <= 1 {
            let target = references.first
            func visible(_ ref: WallpaperReference) -> Bool {
                items.indices.contains { items[$0].reference == ref }
            }
            let selected = target.map(visible) == true ? references : Set<WallpaperReference>()
            let focused = focus == target ? selected.first : focus.flatMap { visible($0) ? $0 : nil }
            return (selected, focused)
        }
        if references.count <= items.count / 4 {
            // Track sparse targets once; duplicate rows cannot satisfy a missing ID.
            var missing = references
            if let focus { missing.insert(focus) }
            for index in items.indices {
                missing.remove(items[index].reference)
                if missing.isEmpty { return (references, focus) }
            }
            return (references.subtracting(missing), focus.flatMap { missing.contains($0) ? nil : $0 })
        }
        var visible = Set<WallpaperReference>(minimumCapacity: items.count)
        for index in items.indices { visible.insert(items[index].reference) }
        return (references.intersection(visible), focus.flatMap { visible.contains($0) ? $0 : nil })
    }

    private func reconcile(_ session: inout Session, page: WallpaperLibraryPage,
                           items: [WallpaperContentItem], relationships: UserCollectionsSnapshot) throws {
        // Remote pagination/selection belongs to the existing browser owner;
        // its absent local catalog is not evidence that its selection vanished.
        guard !page.isRemoteBrowse else { return }
        var references = session.selection.references
        var focus = session.selection.focusedReference
        if !relationships.aliases.isEmpty {
            let resolver = try WallpaperLibraryQuery.Resolver(aliases: relationships.aliases)
            var canonical = Set<WallpaperReference>(minimumCapacity: references.count)
            for reference in references { canonical.insert(try resolver.canonical(reference)) }
            references = canonical
            focus = try focus.map(resolver.canonical)
            session.query.scrollAnchor = try session.query.scrollAnchor.map(resolver.canonical)
        }
        let (selected, focused) = visibleSelection(references, focus: focus, in: items)
        if selected != session.selection.references || focused != session.selection.focusedReference {
            session.selection.sessionID = UUID()
            session.selection.references = selected
            session.selection.focusedReference = focused
        }
    }

    private func restoreSettings() {
        guard let raw = defaults.object(forKey: Self.settingsKey) else { return }
        do {
            guard let data = raw as? Data else { throw SettingsFailure.invalid }
            let saved = try JSONDecoder().decode(SavedState.self, from: data)
            guard saved.directoryScrollOffset?.isFinite != false else { throw SettingsFailure.invalid }
            var restored: [WallpaperLibraryPage: Session] = [:]
            for item in saved.queries {
                guard item.query.scrollAnchor?.sourceID.isEmpty != true, restored[item.page] == nil else { throw SettingsFailure.invalid }
                restored[item.page] = Session(query: item.query)
            }
            sessions = restored
            lastSavedData = data
            var next = state
            next.page = saved.page
            next.query = sessions[saved.page]?.query ?? .init()
            next.directoryScrollAnchor = saved.directoryScrollAnchor
            next.directoryScrollOffset = saved.directoryScrollOffset
            next.directoryScrollAtTop = saved.directoryScrollAtTop
            state = next
        } catch SettingsFailure.unsupportedFormat(let version) where version < 4 {
            return
        } catch {
            // Keep the original bytes for a future supported reader/recovery.
            mayWriteSettings = false
            settingsError = String(localized: "The interface state couldn't be restored; your original settings were kept.")
            var next = state
            next.lastError = settingsError
            state = next
        }
    }

    private func persistSettings() {
        guard mayWriteSettings else { return }
        var values: [SavedQuery] = []
        if let previous = encodedSettings, previous.queries.count == sessions.count {
            // Carry forward only the page order. Every query comes from the
            // live session, and an equally sized replacement must sort again.
            values.reserveCapacity(sessions.count)
            for prior in previous.queries {
                guard let query = sessions[prior.page]?.query else { break }
                values.append(SavedQuery(page: prior.page, query: query))
            }
        }
        if values.count != sessions.count {
            values = sessions.map { (key: $0.key.persistenceKey, value: SavedQuery(page: $0.key, query: $0.value.query)) }
                .sorted { $0.key < $1.key }.map(\.value)
        }
        let saved = SavedState(page: page, queries: values, directoryScrollAnchor: directoryScrollAnchor,
            directoryScrollOffset: directoryScrollOffset, directoryScrollAtTop: directoryScrollAtTop)
        // Only compare with a successfully encoded state, never the raw
        // settings just restored. Unicode spellings and signed zero matter.
        if let prior = encodedSettings, prior.page == saved.page,
           prior.directoryScrollAnchor == saved.directoryScrollAnchor,
           prior.directoryScrollOffset?.bitPattern == saved.directoryScrollOffset?.bitPattern,
           prior.directoryScrollAtTop == saved.directoryScrollAtTop, prior.queries.count == values.count,
           values.indices.allSatisfy({ index in
               let lhs = values[index], rhs = prior.queries[index]
               return lhs.page == rhs.page && lhs.query == rhs.query
                   && lhs.query.search.utf8.elementsEqual(rhs.query.search.utf8)
                   && lhs.query.scrollOffset?.bitPattern == rhs.query.scrollOffset?.bitPattern
           }) { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(saved)
            if data != lastSavedData {
                defaults.set(data, forKey: Self.settingsKey)
                lastSavedData = data
            }
            encodedSettings = saved
        }
        catch { report(error) }
    }

    func setEditingAllowed(_ allowed: Bool) {
        guard state.allowsEditing != allowed else { return }
        var next = state
        next.allowsEditing = allowed
        state = next
    }

    /// Explicit reinstall owns the replacement of view preferences as well as
    /// source data. Ordinary recovery never overwrites unsupported saved bytes.
    func resetViewState(allowsEditing: Bool = true) {
        sessions.removeAll()
        unrestrictedCounts = nil
        clearProjections()
        pendingRemovals.removeAll()
        mayWriteSettings = true
        settingsError = nil
        lastSavedData = nil
        encodedSettings = nil
        var reset = WallpaperLibraryPresentationState()
        reset.allowsEditing = allowsEditing
        state = reset
        if let catalog, let relationships {
            _ = update(catalog: catalog, relationships: relationships, relationshipsKnown: relationshipsKnown)
        } else { persistSettings() }
    }

    func report(_ error: Error) {
        var next = state
        next.lastError = error.localizedDescription
        next.lastErrorEvent &+= 1
        state = next
    }

    private enum SettingsFailure: Error { case invalid, unsupportedFormat(Int) }
}
