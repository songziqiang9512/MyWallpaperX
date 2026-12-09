import Foundation

/// Seeded random operation sequences over the real playback switch state
/// machine. The oracle restates documented ownership rules: unknown tickets
/// change nothing, every emitted effect names a ticket the transaction knows,
/// the epoch only grows, and stop leaves no selection, pending or activity.
@main struct PlaybackSwitchTransactionProperties {
    static func main() {
        var random = SwitchTransactionSeededRandom(seed: 0x5EED_2027)
        let runtimes: [WallpaperRuntimeKind] = [.video, .web, .scene, .systemStill]
        var epochRegressions = 0
        var staleMutations = 0
        var orphanEffects = 0
        var stopLeftState = 0
        var activityBreaks = 0
        var staleActivityBreaks = 0
        var lostBreaks = 0
        for _ in 0..<40 {
            var transaction = PlaybackSwitchTransaction()
            var tickets: [PlaybackSwitchTicket] = []
            var known = Set<PlaybackSwitchTicket>()
            var barriers: [UUID] = []
            for _ in 0..<30 {
                let beforeEpoch = transaction.epoch
                switch random.int(10) {
                case 0:
                    let (ticket, effects) = transaction.begin(runtimes[random.int(runtimes.count)])
                    known.insert(ticket)
                    tickets.append(ticket)
                    record(effects, known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                case 1:
                    if let ticket = tickets.last {
                        let effects = transaction.prepared(ticket, executionID: UUID())
                        record(effects, known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 2:
                    if let pending = transaction.pending, let execution = pending.selection.executionID {
                        let effects = transaction.visible(pending.selection.ticket, executionID: execution)
                        record(effects, known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 3:
                    if let ticket = tickets.randomElement() {
                        record(transaction.failed(ticket, reason: "random"),
                               known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 4:
                    if let ticket = tickets.randomElement() {
                        record(transaction.withdraw(ticket),
                               known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 5:
                    if let committed = transaction.committed {
                        let effects = transaction.lost(committed.ticket, reason: "random")
                        record(effects, known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                        if !effects.isEmpty, transaction.committed != nil { lostBreaks += 1 }
                    }
                case 6:
                    if !barriers.isEmpty {
                        record(transaction.cancelled(barriers.removeFirst()),
                               known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 7:
                    if !barriers.isEmpty {
                        record(transaction.retired(barriers.removeFirst()),
                               known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                    }
                case 8:
                    if let activity = transaction.activity {
                        let staleOperation = PlaybackSwitchTransaction.Activity(
                            id: UUID(), executionID: activity.executionID, active: !activity.active)
                        let staleEffects = transaction.activityCompleted(staleOperation, succeeded: false)
                        if !staleEffects.isEmpty || transaction.activity != activity { staleActivityBreaks += 1 }
                        if transaction.activity != nil {
                            let clears = transaction.committed?.executionID == activity.executionID
                            let effects = transaction.activityCompleted(activity, succeeded: random.int(2) == 0)
                            record(effects, known: known, barriers: &barriers, orphanEffects: &orphanEffects)
                            if clears, transaction.activity != nil { activityBreaks += 1 }
                            if !clears, transaction.activity != activity { activityBreaks += 1 }
                        }
                    }
                default:
                    let stale = PlaybackSwitchTicket(epoch: 9_999, id: UUID(), runtime: .video)
                    let effects = transaction.failed(stale, reason: "stale")
                        + transaction.withdraw(stale)
                        + transaction.lost(stale, reason: "stale")
                    if !effects.isEmpty { staleMutations += 1 }
                }
                if transaction.epoch < beforeEpoch { epochRegressions += 1 }
            }
            _ = transaction.stop()
            if transaction.committed != nil || transaction.pending != nil || transaction.activity != nil {
                stopLeftState += 1
            }
        }
        let checks = [
            "switchTransactionEpochIsMonotonic": epochRegressions == 0,
            "switchTransactionIgnoresUnknownTickets": staleMutations == 0,
            "switchTransactionEffectsNameKnownTickets": orphanEffects == 0,
            "switchTransactionStopClearsState": stopLeftState == 0,
            "switchTransactionIgnoresStaleActivity": staleActivityBreaks == 0,
            "switchTransactionCompletesOwnActivity": activityBreaks == 0,
            "switchTransactionLostClearsCommitted": lostBreaks == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }

    private static func record(
        _ effects: [PlaybackSwitchTransaction.Effect],
        known: Set<PlaybackSwitchTicket>,
        barriers: inout [UUID],
        orphanEffects: inout Int
    ) {
        for effect in effects {
            switch effect {
            case let .cancel(barrier, selection):
                barriers.append(barrier)
                if !known.contains(selection.ticket) { orphanEffects += 1 }
            case let .retire(barrier, selection):
                barriers.append(barrier)
                if !known.contains(selection.ticket) { orphanEffects += 1 }
            case let .activate(selection), let .finalize(selection):
                if !known.contains(selection.ticket) { orphanEffects += 1 }
            case let .commit(selection, _):
                if !known.contains(selection.ticket) { orphanEffects += 1 }
            case let .handoff(_, old, next):
                if !known.contains(old.ticket) || !known.contains(next.ticket) { orphanEffects += 1 }
            case let .failed(ticket, _), let .lost(ticket, _):
                if !known.contains(ticket) { orphanEffects += 1 }
            case .output:
                break
            }
        }
    }
}

private struct SwitchTransactionSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
