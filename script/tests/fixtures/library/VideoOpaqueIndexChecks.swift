import Foundation
import SQLite3

@main @MainActor enum VideoOpaqueIndexChecks {
    static func main() throws {
        let mode = CommandLine.arguments[1]
        let store = WallpaperIndexStore.shared
        let date = Date(timeIntervalSince1970: 1_700_000_000.375)
        func item(_ id: String, _ path: String, _ title: String = "") -> VideoWallpaper {
            .init(id: id, title: title, path: path, thumbnailPath: nil, staticFramePath: "/frame",
                  isFavorite: true, lastUsed: date, tags: ["first", "🐈"], fileSize: 91,
                  duration: Int.max, resolution: "1920×1080", firstIndexedAt: date)
        }
        let plain = item("seed", "/seed.mov", "Baseline")
        let empty = item("", "/empty.mov")
        let composed = item("古\u{e9}", "/composed.mov", "NFC")
        let decomposed = item("古e\u{301}", "/decomposed.mov", "NFD")
        let withNul = item("same-prefix\u{0}猫", "/different-a.mov", "First")
        let otherNul = item("same-prefix\u{0}🐈", "/different-b.mov", "Second")
        let leadingNul = item("\u{0}begin\u{0}", "/leading-nul.mov")
        let values = [otherNul, plain, composed, withNul, empty, decomposed, leadingNul]
        var checks: [String: Bool] = [:]
        func sameIDs(_ a: [VideoWallpaper], _ b: [VideoWallpaper]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.id.utf8.elementsEqual($1.id.utf8) }
        }
        func rawIDs() throws -> [String] {
            var database: OpaquePointer?
            let root = ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!
            let file = URL(fileURLWithPath: root).appendingPathComponent("index.sqlite3")
            guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                if let database { sqlite3_close(database) }
                throw CocoaError(.fileReadUnknown)
            }
            defer { sqlite3_close(database) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT hex(id), typeof(id) FROM wallpapers ORDER BY sort_index", -1, &statement, nil) == SQLITE_OK else {
                throw CocoaError(.fileReadUnknown)
            }
            defer { sqlite3_finalize(statement) }
            var values: [String] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let text = sqlite3_column_text(statement, 0), let type = sqlite3_column_text(statement, 1),
                      String(cString: type) == "text" else { throw CocoaError(.fileReadCorruptFile) }
                values.append(String(cString: text))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw CocoaError(.fileReadCorruptFile) }
            return values
        }
        switch mode {
        case "write":
            // No canonical normalization and no placeholder database seed is
            // allowed to conceal an accidentally truncated literal ID.
            try store.saveWallpapers([plain, composed, decomposed])
            let initial = try store.loadWallpapers()
            checks["legacyPlainDistinctUnicodeAndMetadataRemain"] = initial == [plain, composed, decomposed]
                && sameIDs(initial, [plain, composed, decomposed])
            do {
                try store.saveWallpapers([plain, withNul])
                let rows = try store.loadWallpapers()
                checks["oneOpaqueIDCanRoundTrip"] = sameIDs(rows, [plain, withNul])
            } catch { checks["oneOpaqueIDCanRoundTrip"] = false }
            do {
                try store.saveWallpapers(values)
                let rows = try store.loadWallpapers()
                checks["opaqueIDsSharingAPrefixRemainDistinct"] = rows == values && sameIDs(rows, values)
                checks["fullIDsAreStillNativeSQLiteText"] = try rawIDs() == values.map {
                    $0.id.utf8.map { String(format: "%02X", $0) }.joined()
                }
            } catch {
                checks["opaqueIDsSharingAPrefixRemainDistinct"] = false
                checks["fullIDsAreStillNativeSQLiteText"] = false
            }
            let before = try store.loadWallpapers()
            var duplicateFailed = false
            do { try store.saveWallpapers([plain, item(plain.id, "/another-path.mov")]) }
            catch { duplicateFailed = true }
            let after = try store.loadWallpapers()
            checks["exactDuplicateIDRollsBackOriginalTransaction"] = duplicateFailed && before == after && sameIDs(before, after)
        case "read":
            let previous = try store.loadInitialIndex()
            checks["restartRestoresOriginalOrderAndExactBytes"] = previous.initialized
                && previous.wallpapers == values && sameIDs(previous.wallpapers, values)
            checks["storedTextRetainsExactOriginalCodeUnitsAfterRestart"] = try rawIDs() == values.map {
                $0.id.utf8.map { String(format: "%02X", $0) }.joined()
            }
        default: throw CocoaError(.fileReadCorruptFile)
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), as: UTF8.self))
    }
}
