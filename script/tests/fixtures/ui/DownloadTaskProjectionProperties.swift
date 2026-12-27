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
        var unstableTies = 0
        for iteration in 0..<120 {
            // Keep the original seed sequence, then force more ties and duplicate attempts.
            let crowded = iteration >= 60
            let currentCount = random.int(6)
            let historyCount = random.int(6)
            func input(_ index: Int, _ source: String) -> DownloadTaskRow {
                let id = crowded ? random.int(4) : index
                let phase = phases[random.int(phases.count)]
                let date = random.int(2) == 0 ? nil : Date(timeIntervalSince1970: Double(random.int(crowded ? 2 : 100)))
                return row(id, phase, "\(source)-\(index)", date)
            }
            let current = (0..<currentCount).map { input($0, "current") }
            let history = (0..<historyCount).map { input($0, "history") }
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
            let unique = (current + history).filter { seenIDs.insert($0.id).inserted }
            let nonTerminalInput = unique.filter { !$0.phase.isTerminal }
            if snapshot.active.map(\.id) != nonTerminalInput.map(\.id) { activeOrder += 1 }
            let delivered = Dictionary(grouping: unique.filter { $0.phase.isTerminal }, by: \.recordedAt)
            let displayed = Dictionary(grouping: snapshot.history, by: \.recordedAt)
            if delivered.mapValues({ $0.map(\.id) }) != displayed.mapValues({ $0.map(\.id) }) { unstableTies += 1 }
        }
        let attempt = UUID(uuidString: "2A4D7C3A-25C5-4123-B911-4C5CC0ADC111")!
        let now = Date(timeIntervalSince1970: 148)
        let remoteURL = URL(string: "https://assets.example.invalid/preview")!
        let video = OnlineDownloadActivity(itemID: 123, attemptID: attempt, title: "Video",
            phase: .preparing, previewURL: remoteURL, createdAt: now)
        let image = OnlineDownloadActivity(itemID: "sample:p4", attemptID: attempt, title: "Image",
            phase: .saving, previewURL: nil, createdAt: now)
        let videoRef = WallpaperReference(provider: .pixabay, sourceID: "123")
        let imageRef = WallpaperReference(provider: .pixiv, sourceID: image.itemID)
        let videoRow = DownloadTaskProjection.activeOnlineRow(video, reference: videoRef, fraction: nil,
            thumbnailKey: video.previewURL?.absoluteString)
        let imageRow = DownloadTaskProjection.activeOnlineRow(image, reference: imageRef, fraction: 1,
            thumbnailKey: "scoped-key-from-provider")
        let online = DownloadTaskProjection.snapshot(current: [videoRow, imageRow], history: [])
        let checks = [
            "onlineDisplayProjectionKeepsTypedSourceAndSameAttemptSeparated": online.active.map(\.id) == [
                .init(reference: videoRef, attemptID: attempt.uuidString), .init(reference: imageRef, attemptID: attempt.uuidString)
            ] && online.history.isEmpty,
            "onlineDisplayProjectionKeepsActualLabelsAndProgress": videoRow.title == "Video" && imageRow.title == "Image"
                && videoRow.recordedAt == now && imageRow.recordedAt == now && videoRow.phase == .preparing && imageRow.phase == .saving
                && videoRow.progress?.phase == .preparing && videoRow.progress?.fraction == nil
                && imageRow.progress?.phase == .saving && imageRow.progress?.fraction == 1,
            "onlineDisplayProjectionUsesCallerThumbnailKeysAndOriginalActions": videoRow.thumbnailKey == remoteURL.absoluteString
                && imageRow.thumbnailKey == "scoped-key-from-provider" && videoRow.actions == [.cancel] && imageRow.actions == [.cancel],
            "downloadProjectionKeepsOneRowPerIdentity": duplicateIDs == 0,
            "downloadProjectionKeepsEveryInputIdentity": missingIDs == 0,
            "downloadProjectionSplitsByTerminalPhase": wrongSection == 0,
            "downloadProjectionPrefersCurrentFacts": currentLost == 0,
            "downloadProjectionSortsHistoryNewestFirst": terminalOrder == 0,
            "downloadProjectionKeepsActiveInputOrder": activeOrder == 0,
            "downloadProjectionPreservesTiedAndUnknownDateOrder": unstableTies == 0,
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
