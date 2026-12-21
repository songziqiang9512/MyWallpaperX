import Foundation
#if canImport(Combine)
import Combine
#endif

@MainActor final class SteamWorkshopService {
    // The owner clears transient read positions in the original didSet.
    var gridDownloadPositions: [String: Int] = ["previous": 0]
    var indexedDownloadCount = 1
    private(set) var commits = 0
    var observer: (([SteamWorkshopDownloadRecord]) -> Void)?

    // DOWNLOADS
    // UPSERT

    func refreshDownloadIntentProjection() { commits += 1 }
}

@main enum SteamInstalledRecordPublicationHarness {
    static let root = URL(fileURLWithPath: "/tmp/steam-installed-record-fixture", isDirectory: true)
    static let preview = root.appendingPathComponent("preview.png")
    static func item(_ id: String, time: Double, title: String = "A full local record") -> SteamWorkshopDownloadRecord {
        let browser = SteamWorkshopBrowserItem.placeholder(id: id, title: title, detailURL: root,
            categoryText: "Wallpaper", tags: ["landscape", "fixture"], previewImageURL: preview)
        return .init(id: id, title: title, description: "Local description", tags: browser.tags,
            folderURL: root, projectFileURL: root.appendingPathComponent("project.json"),
            ownEntryHTMLURL: nil, dependencyHostEntryHTMLURL: nil, dependencyHostFolderURL: nil,
            entryHTMLURL: nil, resolvedWebRootURL: nil, previewURL: preview,
            sourceVideoURL: root.appendingPathComponent("wallpaper.mp4"), exportedVideoURL: nil,
            updatedAt: Date(timeIntervalSinceReferenceDate: time), sizeText: "2 MB", status: .ready,
            browserItem: browser, contentType: .video, dependencyItemID: nil, dependencyStatus: .none,
            createdAt: Date(timeIntervalSinceReferenceDate: 1), sizeBytes: 2_000_000)
    }

    // Compare staging behavior to the original stable sort and exact byte match,
    // including invalid dates (record == cannot identify NaNs).
    static func exact(_ rows: [SteamWorkshopDownloadRecord]) -> [Data] {
        let writer = JSONEncoder()
        writer.outputFormatting = .sortedKeys
        writer.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "+Inf", negativeInfinity: "-Inf", nan: "NaN")
        return rows.map { try! writer.encode($0) }
    }

    static func reference(_ rows: [SteamWorkshopDownloadRecord], _ row: SteamWorkshopDownloadRecord)
        -> (rows: [SteamWorkshopDownloadRecord], publishes: Bool) {
        if let index = rows.firstIndex(where: { $0.id.utf8.elementsEqual(row.id.utf8) }) {
            guard rows[index] != row else { return (rows, false) }
            var next = rows
            next[index] = row
            return (next, true)
        }
        return ((rows + [row]).sorted { $0.updatedAt > $1.updatedAt }, true)
    }

    static func main() {
        var cases = 0
        for count in [0, 1, 2, 5, 7, 16, 63, 64, 65, 257] {
            for shape in 0..<6 {
                var rows = (0..<count).map { item("202696" + String($0), time: Double((count - $0 + 2) / 3)) }
                if count > 3 {
                    switch shape {
                    case 1: rows.swapAt(0, count - 1)
                    case 2: rows[count - 2] = item("date NaN", time: .nan)
                    case 3:
                        rows[1] = item("e\u{301}", time: 6)
                        rows[2] = item("é", time: 4)
                        rows[3] = item("é", time: 2, title: "later exact match")
                    case 4: rows = rows.map { item($0.id, time: 8) }
                    case 5:
                        rows[1].isStartupSnapshot = true
                        rows[2].intentAccountSteamID = "retained until the original didSet policy"
                        rows[3].publishedRevision = "old-revision"
                    default: break
                    }
                }
                let incoming = [
                    item("new", time: .nan), item("new", time: .infinity), item("new", time: -.infinity),
                    item("new", time: 0), item("new", time: Double(count + 1)), item("new", time: 8),
                    item("new", time: Double(count / 6)), item("", time: 1),
                    item("é", time: 9), item("e\u{301}", time: 11),
                    rows.first ?? item("first", time: 1),
                    item(rows.last?.id ?? "last", time: Double(count + 2), title: "replacement"),
                    item(rows.first?.id ?? "single", time: -1), item("date NaN", time: 8),
                    item("tie", time: 8), item("later", time: 5), item("catch-up", time: 2),
                    item("retry", time: 9), item("reset", time: 0), item("final", time: 7),
                ]
                for (position, row) in incoming.enumerated() {
                    let service = SteamWorkshopService()
                    service.downloads = rows
                    service.gridDownloadPositions["previous"] = 0
                    service.indexedDownloadCount = 1
                    let originalCommits = service.commits
                    let expected = reference(rows, row)
                    let previous = exact(rows)
                    var notices: [[Data]] = []
                    let onIncoming: ([SteamWorkshopDownloadRecord]) -> Void = { incoming in
                        precondition(exact(service.downloads) == previous, "read during publication sees the former snapshot")
                        precondition(service.indexedDownloadCount == 1, "former read positions remain valid until commit")
                        notices.append(exact(incoming))
                    }
                    #if canImport(Combine)
                    let token = service.$downloads.dropFirst().sink(receiveValue: onIncoming)
                    defer { token.cancel() }
                    #else
                    service.observer = onIncoming
                    #endif
                    service.upsertInstalledDownloadRecord(row)
                    precondition(exact(service.downloads) == exact(expected.rows), "rows \(count)/\(shape)/\(position)")
                    precondition(notices == (expected.publishes ? [exact(expected.rows)] : []), "publication payload")
                    precondition(service.commits == originalCommits + (expected.publishes ? 1 : 0), "didSet")
                    precondition(service.indexedDownloadCount == (expected.publishes ? 0 : 1), "memo retired after actual publish only")
                    cases += 1
                }
            }
        }
        #if canImport(Combine)
        print("publication payloads: \(cases) scenarios (Combine)")
        #else
        print("publication payloads: \(cases) scenarios (Swift willSet)")
        #endif
    }
}
