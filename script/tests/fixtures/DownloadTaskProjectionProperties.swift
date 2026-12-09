import Foundation

/// Seeded random current/history rows over the real download projection.
/// Oracles restate the documented contract: one row per identity with current
/// facts winning, terminal rows in the history sorted newest first with nil
/// dates last, and non-terminal rows kept in input order.
@main struct DownloadTaskProjectionProperties {
    static func main() {
        var random = ProjectionSeededRandom(seed: 0x5EED_2028)
        let phases: [DownloadTaskPhase] = [
            .queued, .preparing, .transferring, .saving, .paused, .completed, .failed, .cancelled,
        ]
        var duplicateIDs = 0
        var missingIDs = 0
        var wrongSection = 0
        var currentLost = 0
        var terminalOrder = 0
        var activeOrder = 0
        for _ in 0..<60 {
            let currentCount = random.int(6)
            let historyCount = random.int(6)
            var current: [DownloadTaskRow] = []
            var history: [DownloadTaskRow] = []
            for index in 0..<currentCount {
                current.append(row(index, phases[random.int(phases.count)], "current-\(index)", random.int(2) == 0 ? nil : Date(timeIntervalSince1970: Double(random.int(100)))))
            }
            for index in 0..<historyCount {
                history.append(row(index, phases[random.int(phases.count)], "history-\(index)", random.int(2) == 0 ? nil : Date(timeIntervalSince1970: Double(random.int(100)))))
            }
            let snapshot = DownloadTaskProjection.snapshot(current: current, history: history)
            let rows = snapshot.active + snapshot.history
            if Set(rows.map(\.id)).count != rows.count { duplicateIDs += 1 }
            if Set(rows.map(\.id)).count != Set((current + history).map(\.id)).count { missingIDs += 1 }
            if !snapshot.active.allSatisfy({ !$0.phase.isTerminal }) { wrongSection += 1 }
            if !snapshot.history.allSatisfy({ $0.phase.isTerminal }) { wrongSection += 1 }
            let currentByID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for row in rows {
                if let currentRow = currentByID[row.id], currentRow.title != row.title { currentLost += 1 }
            }
            let dates = snapshot.history.map(\.recordedAt)
            for index in 1..<max(dates.count, 1) where index < dates.count {
                if let previous = dates[index - 1], let next = dates[index], previous < next { terminalOrder += 1 }
                if dates[index - 1] == nil && dates[index] != nil { terminalOrder += 1 }
            }
            var seenIDs = Set<DownloadTaskIdentity>()
            let nonTerminalInput = (current + history)
                .filter { seenIDs.insert($0.id).inserted }
                .filter { !$0.phase.isTerminal }
            if snapshot.active.map(\.id) != nonTerminalInput.map(\.id) { activeOrder += 1 }
        }
        let checks = [
            "downloadProjectionKeepsOneRowPerIdentity": duplicateIDs == 0,
            "downloadProjectionKeepsEveryInputIdentity": missingIDs == 0,
            "downloadProjectionSplitsByTerminalPhase": wrongSection == 0,
            "downloadProjectionPrefersCurrentFacts": currentLost == 0,
            "downloadProjectionSortsHistoryNewestFirst": terminalOrder == 0,
            "downloadProjectionKeepsActiveInputOrder": activeOrder == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }

    private static func row(_ index: Int, _ phase: DownloadTaskPhase, _ title: String, _ recordedAt: Date?) -> DownloadTaskRow {
        DownloadTaskRow(
            id: DownloadTaskIdentity(
                reference: WallpaperReference(provider: .videoLibrary, sourceID: "id-\(index)"),
                attemptID: "attempt-\(index)"
            ),
            title: title,
            phase: phase,
            recordedAt: recordedAt
        )
    }
}

private struct ProjectionSeededRandom {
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
