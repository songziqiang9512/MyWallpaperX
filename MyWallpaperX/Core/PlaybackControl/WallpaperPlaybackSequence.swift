import Foundation

nonisolated enum WallpaperPlaybackCause: String, Codable, Sendable {
    case userSelection, manualNavigation, timer, ended, failureRecovery, restore, recovery, settingsReload
    var shouldRecordRecent: Bool {
        switch self {
        case .userSelection, .manualNavigation, .timer, .ended, .failureRecovery: return true
        case .restore, .recovery, .settingsReload: return false
        }
    }
}

/// Pure navigation state inside the existing product owner. It never accepts a
/// product intent, resolves a provider, owns a renderer or writes relationships.
nonisolated struct WallpaperPlaybackSequence: Sendable {
    enum Source: Hashable, Codable, Sendable {
        case page(WallpaperLibraryPage), global, single(WallpaperReference)
    }
    enum Direction: Sendable { case previous, next }
    enum Mode: Sendable { case loop, sequential, random }
    enum NavigationPolicy: Sendable { case adjacent, randomHistory }
    enum SourceUpdateReason: Sendable { case explicitMembers, availability, recentSuccessReorder, sourceDeleted }
    struct Entry: Equatable, Sendable {
        let reference: WallpaperReference
        let runtime: WallpaperRuntimeKind?
        let isPlayable: Bool
        let resourceRevision: String?

        /// Converts a content fact without resolving it or deciding readiness.
        /// The caller owns the literal reference carried by its source.
        static func projecting(_ item: WallpaperContentItem, as reference: WallpaperReference) -> Self {
            let runtime: WallpaperRuntimeKind?
            switch item.kind {
            case .video: runtime = .video
            case .image: runtime = .systemStill
            case .web: runtime = .web
            case .scene: runtime = .scene
            case .unknown: runtime = nil
            }
            return .init(reference: reference, runtime: runtime,
                isPlayable: item.capabilities.contains(.play) && runtime != nil,
                resourceRevision: item.metadata.resourceRevision)
        }

        init(reference: WallpaperReference, runtime: WallpaperRuntimeKind?, isPlayable: Bool, resourceRevision: String? = nil) {
            self.reference = reference
            self.runtime = runtime
            self.isPlayable = isPlayable
            self.resourceRevision = resourceRevision
        }
    }
    struct Snapshot: Equatable, Sendable {
        let source: Source
        let revision: UInt64
        let entries: [Entry]
        /// The accepted page query, without view-only density/scroll settings.
        /// Later UI browsing must not silently expand this playback source.
        let sourceQuery: WallpaperLibraryQueryState?

        /// Reissue authority for the same immutable membership without revalidating it.
        func atRevision(_ revision: UInt64) -> Snapshot {
            Snapshot(source: source, revision: revision, sourceQuery: sourceQuery, validatedEntries: entries)
        }

        init(source: Source, revision: UInt64, entries: [Entry],
             sourceQuery: WallpaperLibraryQueryState? = nil, previous: Snapshot? = nil) throws {
            if case .page(let page) = source, page.isRemoteBrowse || page == .playlists { throw Failure.invalidSource }
            if case .single(let reference) = source, reference.sourceID.isEmpty { throw Failure.invalidSource }
            // A prior snapshot proves uniqueness only, never admission or
            // playability. Still validate every incoming entry in order.
            let sameOrder = previous.map { old in
                old.entries.count == entries.count && entries.indices.allSatisfy { old.entries[$0].reference == entries[$0].reference }
            } ?? false
            func validate(_ entry: Entry) throws {
                guard !entry.reference.sourceID.isEmpty, !entry.isPlayable || entry.runtime != nil else { throw Failure.invalidSnapshot }
                if case .single(let reference) = source, reference != entry.reference { throw Failure.invalidSource }
            }

            var result = entries
            var seen = Set<WallpaperReference>()
            if !sameOrder, case .page = source { seen.reserveCapacity(entries.count) }
            for index in entries.indices {
                let entry = entries[index]
                try validate(entry)
                guard !sameOrder, !seen.insert(entry.reference).inserted else { continue }
                // The entire prefix is already valid and distinct.
                var unique = Array(entries[..<index])
                for later in entries[(index + 1)...] {
                    try validate(later)
                    if seen.insert(later.reference).inserted { unique.append(later) }
                }
                result = unique
                break
            }
            if sourceQuery != nil, case .page = source {} else if sourceQuery != nil { throw Failure.invalidSource }
            self.source = source
            self.revision = revision
            self.entries = result
            self.sourceQuery = sourceQuery?.sourceOnly
        }
    }
    struct Proposal: Equatable, Sendable {
        let entry: Entry
        let snapshot: Snapshot
        let rotationGeneration: UInt64
        let cause: WallpaperPlaybackCause
        fileprivate let history: HistoryChange
        fileprivate let position: Int?
    }
    struct Pending: Equatable, Sendable {
        let proposal: Proposal
        let ticket: PlaybackSwitchTicket
    }
    fileprivate struct RemovedOrder: Equatable, Sendable {
        var next: [WallpaperReference] = []
        // nil means the same admitted ring in reverse. A separate order is
        // needed only after the directions acquire different insertion bounds.
        var explicitPrevious: [WallpaperReference]?

        func target(in direction: Direction, position: (WallpaperReference) -> Int?) -> Int? {
            func first(_ order: some Swift.Sequence<WallpaperReference>) -> Int? {
                for reference in order { if let target = position(reference) { return target } }
                return nil
            }
            switch direction {
            case .next: return first(next)
            case .previous:
                if let explicitPrevious { return first(explicitPrevious) }
                return first(next.reversed())
            }
        }
    }
    struct Session: Equatable, Sendable {
        fileprivate(set) var snapshot: Snapshot
        let reference: WallpaperReference
        let ticket: PlaybackSwitchTicket
        var isDetached = false
        // A position in this immutable source snapshot, not a resource admission.
        fileprivate(set) var cursor: Int?
        fileprivate var removedOrder = RemovedOrder()
    }
    struct Commit: Equatable, Sendable {
        let reference: WallpaperReference
        let ticket: PlaybackSwitchTicket
        let source: Source
        let cause: WallpaperPlaybackCause
        let isRecovery: Bool
        var shouldRecordRecent: Bool { !isRecovery && cause.shouldRecordRecent }
    }
    enum Failure: Error { case invalidSource, invalidSnapshot }
    fileprivate enum HistoryChange: Equatable, Sendable { case reset, append, back(Int), forward(Int), preserve }
    private struct Traversal: Sendable {
        let snapshot: Snapshot
        let direction: Direction
        let mode: Mode
        let policy: NavigationPolicy
        let cause: WallpaperPlaybackCause
        var visited: Set<WallpaperReference> = []
        var after: Int?
        var randomRetries: (positions: [Int], chosen: Int)?
    }
    // A proposal is either awaiting a product ticket or being prepared by
    // that ticket. Only a preparing attempt can own revised source facts.
    private enum Attempt: Sendable {
        case idle
        case reserved(Proposal)
        case preparing(Preparation)
    }
    private struct Preparation: Sendable {
        let pending: Pending
        var revised: Snapshot? = nil
        var isDetached: Bool
        var snapshot: Snapshot { revised ?? pending.proposal.snapshot }
    }

    static let historyLimit = 10
    private(set) var committed: Session?
    var pending: Pending? {
        if case .preparing(let preparation) = attempt { return preparation.pending }
        return nil
    }
    private(set) var rotationGeneration: UInt64 = 0
    private(set) var backHistory: [WallpaperReference] = []
    private(set) var forwardHistory: [WallpaperReference] = []
    private(set) var isExhausted = false
    private var attempt = Attempt.idle
    private var traversal: Traversal?

    /// Explicit selection/approved restore supplies the entire bounded source.
    /// An absent/empty source never falls back to a different library here.
    mutating func proposeSelection(_ reference: WallpaperReference, from snapshot: Snapshot,
                                   cause: WallpaperPlaybackCause = .userSelection,
                                   expectedGeneration: UInt64? = nil) -> Proposal? {
        guard expectedGeneration == nil || expectedGeneration == rotationGeneration else { return nil }
        var selectedSnapshot = snapshot
        let target: Entry, position: Int?
        switch cause {
        case .timer, .ended, .failureRecovery, .recovery: return nil
        case .settingsReload:
            guard let committed, committed.reference == reference, committed.snapshot.source == snapshot.source,
                  case .idle = attempt else { return nil }
            selectedSnapshot = committed.snapshot
            // A playing item can leave its captured list. The source dispatcher
            // still resolves the committed identity and admits the actual file.
            position = selectedSnapshot.entries.firstIndex {
                $0.reference == reference && $0.runtime == committed.ticket.runtime && $0.isPlayable
            }
            target = position.map { selectedSnapshot.entries[$0] }
                ?? Entry(reference: reference, runtime: committed.ticket.runtime, isPlayable: true)
        case .userSelection, .manualNavigation, .restore:
            guard let index = selectedSnapshot.entries.firstIndex(where: { $0.reference == reference && $0.isPlayable }) else { return nil }
            position = index
            target = selectedSnapshot.entries[index]
        }
        rotationGeneration &+= 1
        traversal = nil
        isExhausted = false
        let preserve = cause == .settingsReload
        let proposal = Proposal(entry: target, snapshot: selectedSnapshot, rotationGeneration: rotationGeneration,
                                cause: cause, history: preserve ? .preserve : .reset, position: position)
        attempt = .reserved(proposal)
        return proposal
    }

    /// Only one reservation/prepare may advance. Explicit adjacent navigation
    /// preserves list order; randomHistory consumes successful visits only.
    mutating func proposeAdvance(_ direction: Direction = .next, policy: NavigationPolicy = .adjacent,
                                 mode: Mode, cause: WallpaperPlaybackCause = .manualNavigation,
                                 expectedGeneration: UInt64? = nil, chooseIndex: (Int) -> Int) -> Proposal? {
        guard expectedGeneration == nil || expectedGeneration == rotationGeneration,
              let committed, case .idle = attempt else { return nil }
        let automatic = cause == .timer || cause == .ended || cause == .failureRecovery
        guard cause == .manualNavigation || automatic,
              !automatic || mode != .loop || cause == .failureRecovery,
              !automatic || !isExhausted else { return nil }
        if cause == .ended, committed.ticket.runtime != .video { return nil }
        rotationGeneration &+= 1
        if !automatic { isExhausted = false }
        traversal = Traversal(snapshot: committed.snapshot, direction: direction, mode: mode, policy: policy,
                              cause: cause, after: committed.cursor)
        let proposal = nextProposal(chooseIndex: chooseIndex)
        attempt = proposal.map(Attempt.reserved) ?? .idle
        if proposal == nil { traversal = nil; if automatic { isExhausted = true } }
        return proposal
    }

    /// The caller first obtains the original Manager ticket and verifies that it
    /// remains admitted. No epoch or product ticket is minted by this value.
    @discardableResult
    mutating func stage(_ proposal: Proposal, ticket: PlaybackSwitchTicket) -> Bool {
        guard case .reserved(let reserved) = attempt, reserved == proposal, proposal.rotationGeneration == rotationGeneration,
              proposal.entry.runtime == ticket.runtime, ticket != committed?.ticket else { return false }
        attempt = .preparing(.init(pending: .init(proposal: proposal, ticket: ticket),
            isDetached: proposal.cause == .settingsReload && committed?.isDetached == true))
        return true
    }

    /// Recovery is a new execution of the same committed selection. It neither
    /// consumes a newer pending selection nor creates another recent/history row.
    mutating func commit(_ ticket: PlaybackSwitchTicket, recovery: Bool = false) -> Commit? {
        if recovery {
            guard let committed, committed.ticket == ticket else { return nil }
            return Commit(reference: committed.reference, ticket: ticket, source: committed.snapshot.source,
                          cause: .recovery, isRecovery: true)
        }
        guard case .preparing(let preparation) = attempt, preparation.pending.ticket == ticket else { return nil }
        let proposal = preparation.pending.proposal
        let latest = preparation.snapshot
        updateHistory(proposal.history, target: proposal.entry.reference, snapshot: latest)
        var session = Session(snapshot: proposal.snapshot, reference: proposal.entry.reference, ticket: ticket,
                              isDetached: preparation.isDetached, cursor: proposal.position)
        if proposal.cause == .settingsReload, let committed {
            session.removedOrder = committed.removedOrder
        }
        replaceSnapshot(&session, with: latest)
        committed = session
        clearAttempt()
        rotationGeneration &+= 1
        isExhausted = false
        return Commit(reference: proposal.entry.reference, ticket: ticket, source: latest.source,
                      cause: proposal.cause, isRecovery: false)
    }

    @discardableResult
    mutating func fail(_ ticket: PlaybackSwitchTicket) -> Bool {
        guard pending?.ticket == ticket else { return false }
        clearAttempt()
        rotationGeneration &+= 1
        return true
    }

    @discardableResult
    mutating func cancel(_ ticket: PlaybackSwitchTicket) -> Bool { fail(ticket) }

    /// Used for an accepted automatic/explicit navigation attempt, not an
    /// unrelated provider failure. Visited belongs to this generation/revision.
    mutating func retryAfterFailure(_ ticket: PlaybackSwitchTicket, chooseIndex: (Int) -> Int) -> Proposal? {
        guard let pending, pending.ticket == ticket else { return nil }
        guard traversal?.snapshot.revision == pending.proposal.snapshot.revision,
              pending.proposal.rotationGeneration == rotationGeneration else {
            _ = fail(ticket)
            return nil
        }
        if let rank = traversal?.randomRetries?.chosen {
            traversal?.randomRetries?.positions.remove(at: rank)
        } else {
            traversal?.visited.insert(pending.proposal.entry.reference)
        }
        traversal?.after = pending.proposal.position
        attempt = .idle
        let proposal = nextProposal(chooseIndex: chooseIndex)
        attempt = proposal.map(Attempt.reserved) ?? .idle
        if proposal == nil {
            self.traversal = nil
            isExhausted = true
            rotationGeneration &+= 1
        }
        return proposal
    }

    /// Resource refreshes do not append/reorder members. Explicit edits update
    /// the next boundary; an admitted ticket can settle against the latest list.
    mutating func updateSource(_ snapshot: Snapshot, reason: SourceUpdateReason,
                               targetTicket: PlaybackSwitchTicket? = nil) {
        guard reason != .recentSuccessReorder else { return }
        func matches(_ previous: Snapshot?) -> Bool {
            guard let previous, previous.source == snapshot.source else { return false }
            return reason != .explicitMembers || previous.sourceQuery == snapshot.sourceQuery
        }
        let affectsCommitted = (targetTicket == nil || committed?.ticket == targetTicket) && matches(committed?.snapshot)
        let oldCommitted = affectsCommitted ? committed?.snapshot : nil
        let oldPending: Snapshot?, oldReserved: Snapshot?
        switch attempt {
        case .preparing(let preparation) where targetTicket == nil || preparation.pending.ticket == targetTicket:
            let previous = preparation.snapshot
            oldPending = matches(previous) ? previous : nil
            oldReserved = nil
        case .reserved(let proposal) where targetTicket == nil && matches(proposal.snapshot):
            // A reservation has no product ticket; old targeted updates cannot claim it.
            oldPending = nil
            oldReserved = proposal.snapshot
        default:
            oldPending = nil
            oldReserved = nil
        }
        guard affectsCommitted || oldPending != nil || oldReserved != nil else { return }
        let revision = max(oldPending?.revision ?? 0, oldCommitted?.revision ?? 0, oldReserved?.revision ?? 0)
        guard snapshot.revision >= revision else { return }
        if reason == .sourceDeleted {
            if affectsCommitted { committed?.isDetached = true }
            if oldPending != nil, case .preparing(var prepared) = attempt {
                prepared.isDetached = true
                attempt = .preparing(prepared)
            }
            if oldReserved != nil {
                attempt = .idle
                traversal = nil
                rotationGeneration &+= 1
            }
            return
        }
        var improved = false
        if reason == .availability {
            var facts: [WallpaperReference: Entry]?
            func refresh(_ previous: Snapshot?) -> (snapshot: Snapshot, changed: Bool)? {
                previous.map { availability(snapshot, retaining: $0, facts: &facts) }
            }
            let refreshedPending = refresh(oldPending), refreshedCommitted = refresh(oldCommitted)
            guard refreshedPending?.changed == true || refreshedCommitted?.changed == true || refresh(oldReserved)?.changed == true else { return }
            let nextPending = refreshedPending?.snapshot, nextCommitted = refreshedCommitted?.snapshot
            // Only an exhausted round can be rearmed by a resource improvement.
            if let oldCommitted, let nextCommitted {
                improved = isExhausted && resourceImproved(from: oldCommitted, to: nextCommitted)
                // Availability keeps exactly the original identities and order,
                // including any removal boundary already captured by the session.
                committed?.snapshot = nextCommitted
            }
            if let oldPending, let nextPending, case .preparing(var prepared) = attempt {
                improved = improved || (isExhausted && resourceImproved(from: oldPending, to: nextPending))
                prepared.revised = nextPending
                attempt = .preparing(prepared)
            }
        } else {
            if affectsCommitted, var session = committed, !session.isDetached {
                replaceSnapshot(&session, with: snapshot)
                committed = session
            }
            if oldPending != nil, case .preparing(var prepared) = attempt, !prepared.isDetached {
                prepared.revised = snapshot
                attempt = .preparing(prepared)
            }
        }
        // Any old retry/queued tick is revoked, but the original product ticket
        // is not cancelled here. Its success still selects only its fixed ID.
        if case .reserved = attempt { attempt = .idle }
        traversal = nil
        rotationGeneration &+= 1
        if reason == .explicitMembers || improved { isExhausted = false }
    }

    mutating func stop() {
        clearAttempt()
        committed = nil
        backHistory.removeAll()
        forwardHistory.removeAll()
        rotationGeneration &+= 1
        isExhausted = false
    }

    private mutating func clearAttempt() {
        attempt = .idle
        traversal = nil
    }

    func upcomingReferences(mode: Mode) -> [WallpaperReference] {
        guard let committed else { return [] }
        let snapshot = committed.snapshot
        let admitted = pending.flatMap { value -> WallpaperReference? in
            let prepared = value.proposal.snapshot
            return prepared.source == snapshot.source && prepared.sourceQuery == snapshot.sourceQuery
                ? value.proposal.entry.reference : nil
        }
        if mode == .loop {
            if let admitted, admitted != committed.reference { return [admitted] }
            return []
        }
        var references: [WallpaperReference] = []
        if let admitted, admitted != committed.reference { references.append(admitted) }
        if committed.removedOrder.next.isEmpty, let start = committed.cursor {
            for index in orderedIndices(after: start, count: snapshot.entries.count, direction: .next) {
                let entry = snapshot.entries[index]
                guard entry.isPlayable, entry.reference != committed.reference, entry.reference != admitted else { continue }
                references.append(entry.reference)
            }
        } else {
            var eligible = Set<WallpaperReference>(minimumCapacity: snapshot.entries.count)
            for entry in snapshot.entries where entry.isPlayable { eligible.insert(entry.reference) }
            for reference in committed.removedOrder.next where reference != admitted && eligible.contains(reference) {
                references.append(reference)
            }
        }
        return references
    }

    private mutating func nextProposal(chooseIndex: (Int) -> Int) -> Proposal? {
        guard let traversal, let committed else { return nil }
        func eligible(_ entry: Entry) -> Bool {
            entry.isPlayable && entry.reference != committed.reference && !traversal.visited.contains(entry.reference)
        }
        let historical = traversal.cause == .manualNavigation && traversal.policy == .randomHistory && traversal.mode == .random
        let random = traversal.mode == .random && (traversal.cause == .timer || traversal.cause == .ended || traversal.cause == .failureRecovery
            || historical && traversal.direction == .next)
        let entries = traversal.snapshot.entries
        var target: Int?, history: HistoryChange = .append
        if historical, traversal.randomRetries == nil {
            let values = traversal.direction == .previous ? backHistory : forwardHistory
            if !values.isEmpty {
                // A repeated visit uses its newest history position. Index the
                // bounded history, not the entire playback source.
                let ranks = Dictionary(values.indices.map { (values[$0], $0) }, uniquingKeysWith: max)
                var best = -1
                for position in entries.indices {
                    let entry = entries[position]
                    guard let index = ranks[entry.reference], index > best, eligible(entry) else { continue }
                    best = index
                    target = position
                    history = traversal.direction == .previous ? .back(index) : .forward(index)
                    if index == values.count - 1 { break }
                }
            }
        }
        if target == nil, random {
            let options = traversal.randomRetries?.positions ?? entries.indices.filter { eligible(entries[$0]) }
            guard !options.isEmpty else { return nil }
            let index = chooseIndex(options.count)
            guard options.indices.contains(index) else { return nil }
            // A failed prepare can only remove choices from this fixed snapshot.
            // Once history falls through, it cannot regain an eligible entry.
            if !traversal.visited.isEmpty { self.traversal?.randomRetries = (options, index) }
            target = options[index]
        } else if target == nil {
            if let start = traversal.after {
                let indices = orderedIndices(after: start, count: entries.count, direction: traversal.direction)
                target = indices.first(where: { eligible(entries[$0]) })
            } else {
                let owners = Dictionary(uniqueKeysWithValues: entries.indices.lazy.map { (entries[$0].reference, $0) })
                target = committed.removedOrder.target(in: traversal.direction) { reference in
                    guard let index = owners[reference], eligible(entries[index]) else { return nil }
                    return index
                }
            }
        }
        guard let target else { return nil }
        return Proposal(entry: entries[target], snapshot: traversal.snapshot, rotationGeneration: rotationGeneration,
                        cause: traversal.cause, history: history, position: target)
    }

    private mutating func updateHistory(_ change: HistoryChange, target: WallpaperReference, snapshot: Snapshot) {
        let sameSource = committed?.snapshot.source == snapshot.source
        let old = committed?.reference
        if !sameSource || change == .reset {
            backHistory.removeAll()
            forwardHistory.removeAll()
            // No visit from the prior source can belong to these new stacks.
            if !sameSource { return }
        }
        let members = historyMembers(in: snapshot, previous: old)
        var appendPrevious = true
        switch change {
        case .preserve: appendPrevious = false
        case .reset: break
        case .back(let index):
            appendPrevious = false
            backHistory = Array(backHistory.prefix(index))
            if let old, old != target, members.contains(old) { forwardHistory.append(old) }
        case .forward(let index): forwardHistory = Array(forwardHistory.prefix(index))
        case .append: forwardHistory.removeAll()
        }
        if appendPrevious, let old, old != target, sameSource, members.contains(old) { backHistory.append(old) }
        backHistory = Array(backHistory.filter { members.contains($0) }.suffix(Self.historyLimit))
        forwardHistory = Array(forwardHistory.filter { members.contains($0) }.suffix(Self.historyLimit))
    }

    /// At most ten visits each way. For short sources, indexing the entries
    /// directly is cheaper than building a second table of visits.
    private func historyMembers(in snapshot: Snapshot, previous: WallpaperReference?) -> Set<WallpaperReference> {
        if backHistory.isEmpty, forwardHistory.isEmpty {
            guard let previous, snapshot.entries.contains(where: { $0.reference == previous }) else { return [] }
            return [previous]
        }
        if snapshot.entries.count <= 64 { return Set(snapshot.entries.lazy.map(\.reference)) }
        var wanted = Set(backHistory)
        wanted.formUnion(forwardHistory)
        if let previous { wanted.insert(previous) }
        var found = Set<WallpaperReference>()
        for entry in snapshot.entries where wanted.contains(entry.reference) {
            found.insert(entry.reference)
            if found.count == wanted.count { break }
        }
        return found
    }

    private func replaceSnapshot(_ session: inout Session, with snapshot: Snapshot) {
        let position: Int?
        if let cursor = session.cursor, snapshot.entries.indices.contains(cursor),
           snapshot.entries[cursor].reference == session.reference {
            position = cursor
        } else {
            position = snapshot.entries.firstIndex { $0.reference == session.reference }
        }
        if !snapshot.entries.isEmpty, position == nil {
            let members = Set(snapshot.entries.lazy.map(\.reference))
            func surviving(_ order: some Swift.Sequence<WallpaperReference>) -> ([WallpaperReference], Set<WallpaperReference>) {
                var unplaced = members
                var result: [WallpaperReference] = []
                for reference in order where unplaced.remove(reference) != nil {
                    result.append(reference)
                    if unplaced.isEmpty { break }
                }
                return (result, unplaced)
            }
            var next: [WallpaperReference]
            let nextNew: Set<WallpaperReference>
            if let cursor = session.cursor {
                let old = session.snapshot.entries
                (next, nextNew) = surviving(orderedIndices(after: cursor, count: old.count, direction: .next).lazy.map {
                    old[$0].reference
                })
            } else {
                (next, nextNew) = surviving(session.removedOrder.next)
            }
            let split = session.cursor == nil ? session.removedOrder.explicitPrevious : nil
            // With no survivors, or no new entries in a mirrored ring,
            // there is no independent backward boundary to materialize.
            var previous = next.isEmpty || (split == nil && nextNew.isEmpty) ? nil
                : split?.filter { members.contains($0) } ?? Array(next.reversed())
            if !nextNew.isEmpty {
                if previous != nil {
                    for entry in snapshot.entries.reversed() where nextNew.contains(entry.reference) { previous?.append(entry.reference) }
                }
                for entry in snapshot.entries where nextNew.contains(entry.reference) { next.append(entry.reference) }
            } else if previous?.elementsEqual(next.reversed()) == true { previous = nil }
            session.removedOrder = .init(next: next, explicitPrevious: previous)
        } else { session.removedOrder = .init() }
        session.snapshot = snapshot
        session.cursor = position
    }

    private func availability(_ update: Snapshot, retaining old: Snapshot,
                              facts: inout [WallpaperReference: Entry]?) -> (snapshot: Snapshot, changed: Bool) {
        // Compare playback facts while validating unchanged positional receipts.
        // The aligned branch already knows the opaque references match.
        func sameFacts(_ before: Entry, _ after: Entry) -> Bool {
            before.isPlayable == after.isPlayable && before.runtime == after.runtime
                && before.resourceRevision == after.resourceRevision
        }
        let before = old.entries, after = update.entries
        if before.span.isIdentical(to: after.span) {
            return (old.atRevision(update.revision), false)
        }
        var changed = false
        if before.count == after.count {
            var index = 0
            while index < before.count, before[index].reference == after[index].reference {
                if !changed { changed = !sameFacts(before[index], after[index]) }
                index += 1
            }
            if index == before.count { return (Snapshot(source: old.source, revision: update.revision, sourceQuery: old.sourceQuery, validatedEntries: after), changed) }
        }
        if facts == nil { facts = Dictionary(uniqueKeysWithValues: after.lazy.map { ($0.reference, $0) }) }
        changed = false
        let entries = before.map { entry in
            let current = facts?[entry.reference] ?? Entry(reference: entry.reference, runtime: entry.runtime,
                isPlayable: false, resourceRevision: entry.resourceRevision)
            if !changed { changed = !sameFacts(entry, current) }
            return current
        }
        return (Snapshot(source: old.source, revision: update.revision, sourceQuery: old.sourceQuery,
            validatedEntries: entries), changed)
    }

    private func resourceImproved(from old: Snapshot, to next: Snapshot) -> Bool {
        zip(old.entries, next.entries).contains { before, entry in
            guard entry.reference != committed?.reference, entry.isPlayable else { return false }
            return !before.isPlayable || entry.resourceRevision != nil && entry.resourceRevision != before.resourceRevision
        }
    }

    /// Only visit as far as the first eligible row when navigating. The queue
    /// and removal boundary use the same wrap order but consume the whole pass.
    private func orderedIndices(after start: Int, count: Int, direction: Direction) -> some Swift.Sequence<Int> {
        (1...count).lazy.map { step in
            (start + (direction == .next ? step : -step) + count) % count
        }
    }
}

extension WallpaperPlaybackSequence.Snapshot {
    fileprivate nonisolated init(source: WallpaperPlaybackSequence.Source, revision: UInt64, sourceQuery: WallpaperLibraryQueryState?, validatedEntries: [WallpaperPlaybackSequence.Entry]) {
        self.source = source
        self.revision = revision
        self.entries = validatedEntries
        self.sourceQuery = sourceQuery
    }
}
