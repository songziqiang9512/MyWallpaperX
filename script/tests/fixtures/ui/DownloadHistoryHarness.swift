import Foundation

@main @MainActor struct DownloadHistoryHarness {
    static func receipt(_ provider: WallpaperProvider, _ sourceID: String, _ attempt: String,
                        _ outcome: DownloadTerminalOutcome, _ date: TimeInterval? = nil) -> DownloadTerminalReceipt {
        .init(id: .init(reference: .init(provider: provider, sourceID: sourceID), attemptID: attempt),
              title: provider.rawValue + sourceID, outcome: outcome,
              recordedAt: date.map(Date.init(timeIntervalSince1970:)), failureMessage: outcome == .failed ? "real failure" : nil)
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let url = root.appendingPathComponent("history.json")
        let history = try DownloadHistoryStore(persistenceURL: url)
        var success = receipt(.pixabay, "7", "actual-first", .completed, 300)
        success.pixabayTier = "small"
        let failed = receipt(.pixiv, "7:p2", "failed-first", .failed, 200)
        try history.record(success)
        try history.record(failed)
        try history.record(failed)
        precondition(history.entries.count == 2, "same terminal receipt cannot duplicate an attempt")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        precondition(Set(object.keys) == ["entries"], "current history writes only real entries")
        let stored = object["entries"] as! [[String: Any]]
        precondition(stored[0]["pixabayTier"] as? String == "small" && stored[1]["pixabayTier"] == nil)
        let reloaded = try DownloadHistoryStore(persistenceURL: url)
        precondition(reloaded.entries == history.entries)
        try reloaded.remove(failed.id)
        precondition(reloaded.entries == [success])
        try reloaded.record(failed)
        try reloaded.clear()
        let cleared = try DownloadHistoryStore(persistenceURL: url)
        precondition(cleared.entries.isEmpty)
        let clearedBytes = try Data(contentsOf: url)
        try cleared.clear()
        let unchangedClear = try Data(contentsOf: url)
        precondition(unchangedClear == clearedBytes)

        let earlyClear = try DownloadHistoryStore(persistenceURL: root.appendingPathComponent("early-clear.json"))
        try earlyClear.clear()
        try earlyClear.record(failed)
        precondition(earlyClear.entries == [failed])
        let emptyURL = root.appendingPathComponent("empty.json")
        try Data().write(to: emptyURL)
        do { _ = try DownloadHistoryStore(persistenceURL: emptyURL); preconditionFailure("empty bytes are not current history") }
        catch { let retainedBytes = try Data(contentsOf: emptyURL); precondition(retainedBytes.isEmpty) }

        let manyURL = root.appendingPathComponent("many.json")
        let retained = receipt(.wallhaven, "kept", "existing-local", .existingLocal)
        let currentEntries = [retained] + (0..<150).map { receipt(.pixabay, String($0), "real-attempt", .completed, Double($0)) }
        let bytes = try JSONEncoder().encode(currentEntries)
        try (Data("{\"entries\":".utf8) + bytes + Data("}".utf8)).write(to: manyURL)
        let many = try DownloadHistoryStore(persistenceURL: manyURL)
        precondition(many.entries == currentEntries, "current stored entries remain intact without a source seed")
        let durable = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do { try cleared.record(success); preconditionFailure("directory cannot become history") }
        catch { precondition(cleared.entries.isEmpty, "failed atomic persistence must not publish a phantom terminal") }
        try FileManager.default.removeItem(at: url)
        try durable.write(to: url)
        let corruptURL = root.appendingPathComponent("corrupt.json"), corrupt = Data("not-json".utf8)
        try corrupt.write(to: corruptURL)
        do { _ = try DownloadHistoryStore(persistenceURL: corruptURL); preconditionFailure("corrupt history was replaced") }
        catch { let retained = try Data(contentsOf: corruptURL); precondition(retained == corrupt) }

        let replacementURL = root.appendingPathComponent("replacement.json")
        let nextAttempt = receipt(.pixabay, "7", "actual-next", .completed, 100)
        let tiedProvider = receipt(.wallhaven, "7", "actual-first", .completed, 100)
        let unknownFirst = receipt(.pixiv, "7:p3", "unknown-first", .failed)
        let unknownSecond = receipt(.wallhaven, "8", "unknown-second", .completed)
        let duplicates = [success, tiedProvider, nextAttempt,
            receipt(.pixabay, "7", "actual-first", .cancelled, 999), unknownFirst, unknownSecond,
            receipt(.pixabay, "7", "actual-next", .failed, 999)]
        let encodedEntries = try JSONEncoder().encode(duplicates)
        let storedJSON = "{\"entries\":" + String(decoding: encodedEntries, as: UTF8.self) + "}"
        try Data(storedJSON.utf8).write(to: replacementURL)
        let replacement = try DownloadHistoryStore(persistenceURL: replacementURL)
        // Loading, replaying the first receipt or failing a write must not normalize
        // unrelated entries. A later successful write must still repair the raw list.
        try replacement.record(success)
        try replacement.remove(unknownSecond.id)
        let afterRemoval = duplicates.filter { $0.id != unknownSecond.id }
        precondition(replacement.entries == afterRemoval)
        try replacement.remove(unknownSecond.id)
        let beforeFailure = try Data(contentsOf: replacementURL)
        try FileManager.default.removeItem(at: replacementURL)
        try FileManager.default.createDirectory(at: replacementURL, withIntermediateDirectories: false)
        do { try replacement.record(unknownSecond); preconditionFailure("failed normalization cannot publish") }
        catch { precondition(replacement.entries == afterRemoval) }
        try FileManager.default.removeItem(at: replacementURL)
        try beforeFailure.write(to: replacementURL)
        try replacement.record(unknownSecond)
        let updated = DownloadTerminalReceipt(id: success.id, title: "updated terminal", outcome: .failed,
            recordedAt: nextAttempt.recordedAt, failureMessage: "updated failure")
        try replacement.record(updated)
        let expected = [updated, tiedProvider, nextAttempt, unknownSecond, unknownFirst]
        precondition(replacement.entries == expected,
                     "the new identity value wins; other attempts/providers and tied/unknown date order survive deduplication")
        let replacementReloaded = try DownloadHistoryStore(persistenceURL: replacementURL)
        precondition(replacementReloaded.entries == expected, "replacement must persist the complete winning terminal values")

        // Change the timestamp in both directions, including nil. New equal dates
        // insert first, but replaying the identical receipt retains its position.
        try replacement.record(success)
        precondition(replacement.entries == [success, tiedProvider, nextAttempt, unknownSecond, unknownFirst])
        let undated = receipt(.pixabay, "7", "actual-first", .cancelled)
        try replacement.record(undated)
        try replacement.record(unknownFirst)
        precondition(replacement.entries == [tiedProvider, nextAttempt, undated, unknownSecond, unknownFirst])
        let final = try DownloadHistoryStore(persistenceURL: replacementURL)
        precondition(final.entries == replacement.entries)

        let pixabayID = success.id, wallhavenID = receipt(.wallhaven, "7", "actual-first", .completed).id
        let pixivID = failed.id
        let active = DownloadTaskRow(id: pixabayID, title: "active", phase: .transferring, actions: [.cancel])
        let old = DownloadTaskRow(id: pixabayID, title: "old", phase: .completed, recordedAt: Date(timeIntervalSince1970: 10))
        let wallhaven = DownloadTaskRow(id: wallhavenID, title: "Wallhaven", phase: .completed, recordedAt: Date(timeIntervalSince1970: 20))
        let pixiv = DownloadTaskRow(id: pixivID, title: "Pixiv page 2", phase: .failed)
        let steamID = receipt(.steamWorkshop, "7", "actual-first", .completed).id
        let steam = DownloadTaskRow(id: steamID, title: "Steam", phase: .queued)
        let projection = DownloadTaskProjection.snapshot(current: [active, steam], history: [old, pixiv, wallhaven])
        precondition(projection.active.map(\.id) == [pixabayID, steamID] && projection.history.map(\.id) == [wallhavenID, pixivID])
        precondition(projection.count == 4 && projection.active[0].title == "active",
                     "namespaced source identities, current precedence and unknown-date ordering must survive aggregation")

        let currentTerminal = DownloadTaskRow(id: wallhavenID, title: "current terminal", phase: .completed,
            recordedAt: nextAttempt.recordedAt)
        let shadowCurrent = DownloadTaskRow(id: wallhavenID, title: "shadow current", phase: .failed,
            recordedAt: Date(timeIntervalSince1970: 999))
        let retry = DownloadTaskRow(id: nextAttempt.id, title: "next attempt", phase: .completed,
            recordedAt: nextAttempt.recordedAt)
        let shadowHistory = DownloadTaskRow(id: retry.id, title: "shadow history", phase: .failed,
            recordedAt: Date(timeIntervalSince1970: 999))
        let unknown = DownloadTaskRow(id: unknownSecond.id, title: "last unknown", phase: .cancelled)
        let grouped = DownloadTaskProjection.snapshot(current: [active, old, steam, currentTerminal, shadowCurrent],
            history: [old, wallhaven, retry, shadowHistory, pixiv, pixiv, unknown])
        precondition(grouped.active.map(\.id) == [pixabayID, steamID] && grouped.active[0].title == "active",
                     "first current rows win within current and across history, including a terminal shadow")
        precondition(grouped.history.map(\.id) == [wallhavenID, retry.id, pixivID, unknown.id]
                     && grouped.history.map(\.title) == ["current terminal", "next attempt", "Pixiv page 2", "last unknown"],
                     "terminal duplicates keep first values before sorting, with stable equal and missing dates")
        let emptyProjection = DownloadTaskProjection.snapshot(current: [], history: [])
        precondition(emptyProjection.active.isEmpty && emptyProjection.history.isEmpty && emptyProjection.count == 0)
        try checkHistoryReopen(root)
        print("download-history-pass")
    }
}

/// The assembly supplies the actual App history owner and terminal sink.
@MainActor private func checkHistoryReopen(_ root: URL) throws {
    let old = DownloadHistoryHarness.receipt(.pixiv, "saved:p0", "retained", .completed, 100)
    let missed = DownloadHistoryHarness.receipt(.wallhaven, "during", "blocked", .failed, 200)
    let fresh = DownloadHistoryHarness.receipt(.pixabay, "42", "after", .completed, 300)
    let manager = FileManager.default
    let path = root.appendingPathComponent("blocked-history.json")
    let original = root.appendingPathComponent("held-history.json")
    try DownloadHistoryStore(persistenceURL: path).record(old)
    try manager.moveItem(at: path, to: original)
    try manager.createDirectory(at: path, withIntermediateDirectories: false)
    let owner = DownloadHistoryOwner(historyURL: path)
    precondition(owner.projectedHistory().isEmpty)
    owner.deliver(missed)
    precondition(owner.projectedHistory().isEmpty && owner.notice != nil)
    try manager.removeItem(at: path)
    owner.deliver(missed)
    precondition(!manager.fileExists(atPath: path.path), "failed initial read cannot create an empty replacement")
    try manager.moveItem(at: original, to: path)
    precondition(owner.projectedHistory().isEmpty, "ordinary projection cannot retry a failed read")
    owner.deliver(fresh)
    let reopened = try DownloadHistoryStore(persistenceURL: path).entries
    precondition(owner.projectedHistory() == [fresh, old] && reopened == [fresh, old] && owner.notice == nil)

    let corrupt = root.appendingPathComponent("corrupt-history-owner.json")
    let originalBytes = Data("invalid-history".utf8)
    try originalBytes.write(to: corrupt)
    let rejected = DownloadHistoryOwner(historyURL: corrupt)
    rejected.deliver(missed)
    let retained = try Data(contentsOf: corrupt)
    precondition(retained == originalBytes && rejected.notice != nil)
    let recovered = try Data(contentsOf: path)
    try recovered.write(to: corrupt)
    rejected.deliver(fresh)
    precondition(rejected.projectedHistory().isEmpty && rejected.notice != nil,
                 "terminal I/O recovery must not reopen a previously corrupt history")
}
