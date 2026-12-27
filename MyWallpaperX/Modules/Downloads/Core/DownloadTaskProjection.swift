import Foundation

nonisolated enum DownloadTaskAction: CaseIterable, Hashable, Sendable {
    case promote, pause, resume, retry, revealFile, cancel, removeHistory
}

/// A delivered progress sample, never another progress store. Sequence and
/// verified bytes come from the source so a row can preserve its speed sample.
nonisolated struct DownloadTaskProgress: Sendable {
    let phase: DownloadTaskPhase
    var statusText: String? = nil
    var fraction: Double? = nil
    var verifiedBytes: Int64? = nil
    var totalBytes: Int64? = nil
    var sequence: Int = 0
}

/// Prepared display values. Capabilities and commands still belong to the
/// source; a history record never supplies a playable path or access lease.
nonisolated struct DownloadTaskRow: Identifiable, Sendable {
    let id: DownloadTaskIdentity
    let title: String
    let phase: DownloadTaskPhase
    var statusText: String? = nil
    var recordedAt: Date? = nil
    var progress: DownloadTaskProgress? = nil
    var thumbnailKey: String? = nil
    var actions: Set<DownloadTaskAction> = []
}

nonisolated struct DownloadTaskSnapshot: Sendable {
    var active: [DownloadTaskRow] = []
    var history: [DownloadTaskRow] = []
    var notice: String? = nil

    var count: Int { active.count + history.count }
}

/// A read projection only. The caller supplies native queue order; current
/// facts win over the same attempt's history during a terminal publication.
nonisolated enum DownloadTaskProjection {
    static func activeOnlineRow<ItemID>(_ activity: OnlineDownloadActivity<ItemID>,
                                        reference: WallpaperReference, fraction: Double?,
                                        thumbnailKey: String?) -> DownloadTaskRow {
        .init(id: .init(reference: reference, attemptID: activity.attemptID.uuidString),
            title: activity.title, phase: activity.phase, recordedAt: activity.createdAt,
            progress: .init(phase: activity.phase, fraction: fraction), thumbnailKey: thumbnailKey, actions: [.cancel])
    }

    static func snapshot(current: [DownloadTaskRow], history: [DownloadTaskRow]) -> DownloadTaskSnapshot {
        var seen = Set<DownloadTaskIdentity>(minimumCapacity: current.count + history.count)
        var active: [DownloadTaskRow] = []
        var terminal: [DownloadTaskRow] = []
        for rows in [current, history] {
            for row in rows where seen.insert(row.id).inserted {
                if row.phase.isTerminal { terminal.append(row) }
                else { active.append(row) }
            }
        }
        // Swift's stable sort keeps delivery order for tied or missing dates.
        terminal.sort { lhs, rhs in
            switch (lhs.recordedAt, rhs.recordedAt) {
            case let (left?, right?): return left > right
            case (_?, nil): return true
            default: return false
            }
        }
        return DownloadTaskSnapshot(active: active, history: terminal)
    }
}
