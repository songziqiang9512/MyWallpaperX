import Foundation
import Darwin

// Observations live only at real resolver/projection entries in copied source.
nonisolated final class LegacyDiscoveryObservation: @unchecked Sendable {
    static let shared = LegacyDiscoveryObservation()
    private let lock = NSLock()
    private var calls: [[String: String]] = []
    func entered(_ kind: String, directory: URL?, preferred: String?) {
        lock.lock(); defer { lock.unlock() }
        calls.append(["kind": kind, "directory": directory?.path ?? "<nil>", "preferred": preferred ?? "<nil>"])
    }
    func exists(_ kind: String, directory: URL, path: String) -> Bool {
        entered("exists-" + kind, directory: directory, preferred: nil)
        return FileManager.default.fileExists(atPath: path)
    }
    func take() -> [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        let value = calls; calls.removeAll(); return value
    }
}

@main enum SteamLibraryLegacyDiscoveryChecks {
    static let packageID = "99001"
    static let hostID = "49011"
    static let managedID = "99101"
    static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let mode = CommandLine.arguments[2]
        let expectedHome = root.deletingLastPathComponent().appendingPathComponent("home", isDirectory: true)
        precondition(fm.homeDirectoryForCurrentUser.standardizedFileURL.path == expectedHome.standardizedFileURL.path,
                     "real detail-cache fallback must use this fixture's isolated HOME")
        let library = root.appendingPathComponent("library", isDirectory: true)
        let web = library.appendingPathComponent("Web", isDirectory: true)
        let scene = library.appendingPathComponent("Scene", isDirectory: true)
        let metadataIndex = library.appendingPathComponent(".mywallpaperx-steam-metadata", isDirectory: true)
        func directory(_ name: String) -> URL { web.appendingPathComponent(name, isDirectory: true) }
        func put(_ relative: String, _ bytes: Data) throws {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            try fm.setAttributes([.modificationDate: fixedDate], ofItemAtPath: url.path)
        }
        func text(_ relative: String, _ value: String) throws { try put(relative, Data(value.utf8)) }
        func json(_ relative: String, _ value: [String: Any]) throws {
            try put(relative, JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
        }
        func item(_ id: String, workshopType: String? = nil) -> SteamWorkshopBrowserItem {
            SteamWorkshopBrowserItem(id: id, title: "Browser \(id)", author: "fixture author",
                authorProfileURL: nil, authorWorkshopURL: nil, hasAdultContent: false,
                summary: "summary", descriptionText: "browser description", tags: ["fixture"],
                workshopTypeText: workshopType, ageRatingText: nil, genreText: nil, categoryText: "Wallpaper",
                dependencyIDs: [], previewImageURL: nil, previewVideoURL: nil, previewAssetKind: .stillImage,
                fileSizeText: nil, resolutionText: nil, postedText: nil, updatedText: nil,
                favoritesText: nil, subscriptionsText: nil, scoreText: nil, lifetimeFavoritesText: nil,
                lifetimeSubscriptionsText: nil, visibilityText: nil, moderationText: nil, detailFields: [],
                detailURL: URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")!)
        }
        let generation = "11111111-2222-4333-8444-555555555555"
        let managedRoot = web.appendingPathComponent(managedID, isDirectory: true)
        let managedCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: managedID, jobId: "owned-job",
            attempt: 1, directoryName: managedID, manifestId: "77", contentDigest: String(repeating: "a", count: 64),
            contentType: "web", entryPath: "index.html", committedAt: fixedDate, generation: generation)
        let otherID = "99012"
        let otherPath = "Other/\(otherID)"
        let otherRoot = library.appendingPathComponent(otherPath, isDirectory: true)
        let otherCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: otherID, jobId: "other-job",
            attempt: 1, directoryName: otherID, manifestId: "22", contentDigest: String(repeating: "b", count: 64),
            contentType: "unknown", entryPath: nil, committedAt: fixedDate, generation: generation)
        func snapshot(_ id: String, folder: URL, source: String? = nil, exported: URL? = nil,
                      commit: SteamWorkshopLibraryCommit? = nil) -> SteamWorkshopDownloadMetadataSnapshot {
            SteamWorkshopDownloadMetadataSnapshot(fetchedAt: fixedDate, item: item(id), sourceVideoRelativePath: source,
                previewRelativePath: nil, exportedVideoURL: exported, legacyFolderURL: folder,
                commit: commit, firstDownloadedAt: fixedDate)
        }
        if mode == "setup" {
            for path in [web, scene, library.appendingPathComponent("Video"), metadataIndex] {
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
            }
            try json("library/Web/project-web/project.json", ["type": "web", "file": "nested/preferred.htm",
                "title": "Authored title", "description": "Authored description", "tags": ["authored"], "preview": "preview.png"])
            try text("library/Web/project-web/nested/preferred.htm", "<html>preferred</html>")
            try text("library/Web/project-web/index.html", "<html>index fallback</html>")
            try text("library/Web/project-web/preview.png", "owned preview path; no image-decode claim")
            try json("library/Web/project-scene/project.json", ["type": "scene"])
            try text("library/Web/project-scene/scene.json", "{}")
            try json("library/Web/nested-loose-scene/project.json", ["type": "scene", "file": "  content\\main.json  "])
            try text("library/Web/nested-loose-scene/content/main.json", "{}")
            try json("library/Web/declared-package-scene/project.json", ["type": "scene", "file": "authored.json"])
            try text("library/Web/declared-package-scene/authored.pkg", "named author package presence")
            try json("library/Web/declared-package-directory/project.json", ["type": "scene", "file": "not-a-file.json"])
            try fm.createDirectory(at: directory("declared-package-directory").appendingPathComponent("not-a-file.pkg"),
                withIntermediateDirectories: true)
            try text("library/Web/metadata-video/clips/picked.mov", "small owned movie path")
            try text("library/Web/metadata-video/big.mp4", String(repeating: "v", count: 100))
            let local = snapshot("metadata-video", folder: directory("metadata-video"), source: "clips/picked.mov")
            try put("library/.mywallpaperx-steam-metadata/metadata-video.json", JSONEncoder().encode(local))
            try json("library/Web/metadata-video/project.json", [:])
            try text("library/Web/\(packageID)/scene.pkg", "owned package presence, not a Scene decoder fixture")
            try text("library/Web/html-only/index.html", "<html>root</html>")
            try text("library/Web/html-only/nested/default.html", "<html>secondary</html>")
            try text("library/Web/video-only/clip.mp4", "owned video path")
            try fm.createDirectory(at: directory("empty"), withIntermediateDirectories: true)
            try json("library/Web/project-ghost/project.json", ["type": "web", "file": "missing.html"])
            try put("library/.mywallpaperx-steam-metadata/metadata-ghost.json",
                    JSONEncoder().encode(snapshot("metadata-ghost", folder: directory("metadata-ghost"))))
            try fm.createDirectory(at: directory("package-ghost").appendingPathComponent("scene.pkg"), withIntermediateDirectories: true)
            try text("library/Web/malformed-project/project.json", "not JSON")
            try text("library/Web/malformed-project/index.html", "<html>valid despite bad optional metadata</html>")
            try json("library/Web/preferred-video/project.json", ["type": "video", "file": "clips/wanted.mov"])
            try text("library/Web/preferred-video/clips/wanted.mov", "picked")
            try text("library/Web/preferred-video/big.mp4", String(repeating: "b", count: 100))
            try json("library/Web/video-with-dependency/project.json", ["type": "video", "file": "clip.mp4",
                "dependency": "49999", "general": ["properties": ["volume": ["type": "slider", "value": 40]]]])
            try text("library/Web/video-with-dependency/clip.mp4", "owned video path")
            try json("library/Web/missing-preferred/project.json", ["type": "web", "file": "missing.htm"])
            try text("library/Web/missing-preferred/index.html", "<html>current fallback</html>")
            try json("library/Web/\(hostID)/project.json", ["type": "web", "file": "index.html"])
            try text("library/Web/\(hostID)/index.html", "<html>dependency host</html>")
            try json("library/Web/shell/project.json", ["type": "web", "dependency": hostID])
            try json("library/Web/missing-shell/project.json", ["type": "web", "dependency": "49999"])
            try json("library/Web/49021/project.json", ["type": "web", "dependency": "49022"])
            try json("library/Web/49022/project.json", ["type": "web", "dependency": "49021"])
            for name in ["shared-shell-a", "shared-shell-b"] {
                try json("library/Web/\(name)/project.json", ["type": "web", "dependency": hostID])
            }
            try text("library/Web/\(hostID)/preview.png", "host preview survives row projection")
            try json("library/Web/transitive-shell/project.json", ["type": "web", "dependency": "49042"])
            try json("library/Web/49042/project.json", ["type": "web", "dependency": hostID])
            for (shell, host) in [("package-shell", packageID), ("video-shell", "49051"),
                                  ("loose-scene-shell", "49052"), ("scene-html-shell", "49061"),
                                  ("video-html-shell", "49062"), ("priority-shell", "49063"),
                                  ("fallback-shell", "49064"), ("relocated-shell", "49065"),
                                  ("browser-scene-shell", "49066"), ("ghost-host-shell", "49067"),
                                  ("managed-shell", managedID)] {
                try json("library/Web/\(shell)/project.json", ["type": "web", "dependency": host])
            }
            try text("library/Web/49051/clip.mp4", "admitted video without HTML")
            try json("library/Scene/49052/project.json", ["type": "scene", "file": "scene.json"])
            try text("library/Scene/49052/scene.json", "{}")
            try json("library/Web/49061/project.json", ["type": "scene", "file": "scene.json"])
            try text("library/Web/49061/scene.json", "{}")
            try text("library/Web/49061/index.html", "Scene-labelled host with HTML")
            try json("library/Web/49062/project.json", ["type": "video", "file": "clip.mp4"])
            try text("library/Web/49062/clip.mp4", "video-labelled host")
            try text("library/Web/49062/index.html", "Video-labelled host with HTML")
            try text("library/Web/49063/clip.mp4", "admitted Web-root host without HTML")
            try text("library/Scene/49063/index.html", "must not replace admitted Web-root host")
            try json("library/Web/49064/project.json", ["type": "web", "file": "missing.html"])
            try text("library/Scene/49064/index.html", "actual Scene-root fallback")
            try text("library/Web/49065/index.html", "unselected root alias")
            try json("library/Web/relocated-host/project.json", ["type": "web", "file": "index.html"])
            try text("library/Web/relocated-host/index.html", "metadata-selected actual host")
            try put("library/.mywallpaperx-steam-metadata/49065.json",
                    JSONEncoder().encode(snapshot("49065", folder: directory("relocated-host"))))
            try json("library/Web/49066/project.json", ["file": "authored.json"])
            try text("library/Web/49066/authored.json", "browser Scene classification admits actual loose entry")
            try json("library/Web/49067/project.json", ["type": "web", "file": "missing.html"])
            try json("library/Web/self-shell/project.json", ["type": "web", "dependency": "self-shell"])
            try json("library/Scene/\(managedID)/project.json", ["type": "web", "file": "alias.html"])
            try text("library/Scene/\(managedID)/alias.html", "<html>unselected legacy alias</html>")
            try put("library/Web/\(managedID)/project.json",
                    JSONSerialization.data(withJSONObject: ["type": "web", "file": "index.html"]))
            try text("library/Web/\(managedID)/index.html", "<html>managed source</html>")
            try put("library/Web/\(managedID)/" + SteamWorkshopLibraryTransaction.ownershipMarkerName, JSONEncoder().encode(managedCommit))
            try text("library/\(otherPath)/index.html", "<html>published host without a declaration</html>")
            try put("library/\(otherPath)/" + SteamWorkshopLibraryTransaction.ownershipMarkerName, JSONEncoder().encode(otherCommit))
            try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(snapshot(otherID, folder: otherRoot,
                commit: otherCommit)), itemID: otherID, libraryRoot: library)
            try json("library/Web/other-host-shell/project.json", ["type": "web", "dependency": otherID])
            try put("library/Web/sidecar-only/.mywallpaperx-steam-metadata.json",
                    JSONEncoder().encode(snapshot("sidecar-only", folder: directory(hostID))))
            try json("library/Web/escape-web/project.json", ["type": "web", "file": "escape.html"])
            try text("outside.html", "owned out-of-root HTML must not be selected")
            try fm.createSymbolicLink(at: directory("escape-web").appendingPathComponent("escape.html"),
                                      withDestinationURL: root.appendingPathComponent("outside.html"))
            try text("library/Web/exported-video/source.mov", "owned original video path")
            try text("library/Exports/exported.mov", "owned current exported video path")
            let exported = snapshot("exported-video", folder: directory("exported-video"), source: "source.mov",
                                    exported: library.appendingPathComponent("Exports/exported.mov"))
            try put("library/.mywallpaperx-steam-metadata/exported-video.json", JSONEncoder().encode(exported))
            print("{\"setup\":true}")
            return
        }
        if mode == "mutate" {
            for path in ["library/Web/project-web/nested/preferred.htm", "library/Web/metadata-video/clips/picked.mov",
                         "library/Web/\(hostID)/index.html", "library/Exports/exported.mov"] {
                try fm.removeItem(at: root.appendingPathComponent(path))
            }
            print("{\"mutation\":true}")
            return
        }
        precondition(mode == "initial" || mode == "changed" || mode == "scan-errors")
        let changed = mode == "changed"
        let context = SteamWorkshopInstalledLibraryScanContext(libraryRoot: library, fallbackLibraryRoot: library,
            videoRoot: library.appendingPathComponent("Video"), webRoot: web, sceneRoot: scene,
            metadataIndexDirectory: metadataIndex, fallbackItemsByID: ["49066": item("49066", workshopType: "Scene")])
        if mode == "scan-errors" {
            func scanContext(_ source: URL) -> SteamWorkshopInstalledLibraryScanContext {
                .init(libraryRoot: source, fallbackLibraryRoot: source, videoRoot: source.appendingPathComponent("Video"),
                    webRoot: source.appendingPathComponent("Web"), sceneRoot: source.appendingPathComponent("Scene"),
                    metadataIndexDirectory: source.appendingPathComponent(".metadata"), fallbackItemsByID: [:])
            }
            var scanChecks: [String: Bool] = [:]
            let absent = scanContext(root.appendingPathComponent("absent-library"))
            scanChecks["firstInstallAllowsMissingRoot"] = try SteamWorkshopService.scanInstalledLibraryRecords(
                managed: [:], context: absent, allowMissingRoot: true).isEmpty
            do {
                _ = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: absent)
                scanChecks["missingKnownRootThrows"] = false
            } catch let error as POSIXError { scanChecks["missingKnownRootThrows"] = error.code == .ENOENT }
            let sparse = scanContext(root.appendingPathComponent("sparse-library"))
            try fm.createDirectory(at: sparse.libraryRoot, withIntermediateDirectories: true)
            scanChecks["missingTypeDirectoriesAreEmpty"] = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: sparse).isEmpty
            try fm.createDirectory(at: sparse.videoRoot, withIntermediateDirectories: true)
            let ownedVideo = sparse.videoRoot.appendingPathComponent("owned.mp4")
            try Data("owned".utf8).write(to: ownedVideo)
            let scanned = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: sparse)
            scanChecks["readableLegacyVideoIsEnumerated"] = scanned.map(\.id) == ["video:owned"]
                && scanned.first?.exportedVideoURL == ownedVideo && scanned.first?.sizeBytes == 5
            for (name, stamp) in [("old", 5), ("fresh", 100), ("owned", 30)] {
                let file = sparse.videoRoot.appendingPathComponent(name + ".mp4")
                if name != "owned" { try Data(name.utf8).write(to: file) }
                let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(stamp))
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            }
            let ordered = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: sparse)
            scanChecks["localVideosNewestFirst"] = ordered.map(\.id) == ["video:fresh", "video:owned", "video:old"]
            scanChecks.merge(try managedMetadataScanChecks(in: root)) { _, value in value }

            let sidecars = scanContext(root.appendingPathComponent("alternate-sidecars"))
            let target = "781011"
            let host = sidecars.webRoot.appendingPathComponent(target, isDirectory: true)
            try fm.createDirectory(at: host, withIntermediateDirectories: true)
            let html = host.appendingPathComponent("index.html")
            try Data("<html>owned alternate fixture</html>".utf8).write(to: html)
            try fm.createDirectory(at: sidecars.metadataIndexDirectory, withIntermediateDirectories: true)
            for name in 0..<5 {
                try Data().write(to: sidecars.metadataIndexDirectory.appendingPathComponent("sidecar-\(name).json"))
            }
            // Derive the order from the same directory enumeration used by the scanner.
            let paths = try fm.contentsOfDirectory(at: sidecars.metadataIndexDirectory,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            precondition(paths.count == 5)
            func writeSidecar(_ path: URL, id: String, title: String, version: Int? = nil) throws {
                let item = SteamWorkshopBrowserItem.placeholder(id: id, title: title, detailURL: host,
                    categoryText: "Wallpaper", description: "Recovered legacy details", tags: ["legacy"])
                let commit = version.map { SteamWorkshopLibraryCommit(version: $0, workshopId: id, jobId: "sidecar-fixture",
                    attempt: 1, directoryName: id, manifestId: "1", contentDigest: String(repeating: "a", count: 64),
                    contentType: "web", entryPath: "index.html", committedAt: fixedDate) }
                let value = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: fixedDate, item: item,
                    sourceVideoRelativePath: nil, previewRelativePath: nil, exportedVideoURL: nil,
                    legacyFolderURL: host, commit: commit, firstDownloadedAt: fixedDate)
                try JSONEncoder().encode(value).write(to: path)
            }
            try writeSidecar(paths[0], id: "781012", title: "Not this item")
            try Data(#"{"item":{"id":"781011","title":"Incomplete"}}"#.utf8).write(to: paths[1])
            try writeSidecar(paths[2], id: target, title: "Wrong commit version", version: 2)
            try writeSidecar(paths[3], id: target, title: "First usable alternate", version: 3)
            try writeSidecar(paths[4], id: target, title: "Renamed legacy sidecar")
            func sidecarEntry() -> (url: URL, snapshot: SteamWorkshopDownloadMetadataSnapshot)? {
                SteamWorkshopService.scanLoadDownloadMetadataEntry(forItemID: target,
                    metadataIndexDirectory: sidecars.metadataIndexDirectory)
            }
            let first = sidecarEntry()
            scanChecks["alternateUsesFirstFullyValidSidecar"] = first?.url == paths[3]
                && first?.snapshot.item.title == "First usable alternate" && first?.snapshot.commit?.version == 3
            let direct = sidecars.metadataIndexDirectory.appendingPathComponent(target + ".json")
            try writeSidecar(direct, id: target, title: "Direct index entry")
            let exact = sidecarEntry()
            scanChecks["directSidecarStillOutranksAlternates"] = exact?.url == direct && exact?.snapshot.item.title == "Direct index entry"
            try fm.removeItem(at: direct)
            try fm.removeItem(at: paths[3])
            let record = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: sidecars).first
            scanChecks["renamedSidecarSuppliesInstalledRecord"] = record?.id == target && record?.title == "Renamed legacy sidecar"
                && record?.description == "Recovered legacy details" && record?.tags == ["legacy"]
                && record?.createdAt == fixedDate && record?.entryHTMLURL?.standardizedFileURL == html.standardizedFileURL
            let fileRoot = scanContext(root.appendingPathComponent("file-library"))
            try Data("file, not directory".utf8).write(to: fileRoot.libraryRoot)
            do {
                _ = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: fileRoot, allowMissingRoot: true)
                scanChecks["fileRootThrowsENOTDIR"] = false
            } catch let error as POSIXError { scanChecks["fileRootThrowsENOTDIR"] = error.code == .ENOTDIR }
            for name in ["Video", "Web", "Scene"] {
                let invalid = scanContext(root.appendingPathComponent("type-file-" + name))
                try fm.createDirectory(at: invalid.libraryRoot, withIntermediateDirectories: true)
                try Data("file, not directory".utf8).write(to: invalid.libraryRoot.appendingPathComponent(name))
                do {
                    _ = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: invalid)
                    scanChecks["typeFile-\(name)"] = false
                } catch { scanChecks["typeFile-\(name)"] = true }
            }
            let denied = scanContext(root.appendingPathComponent("denied-library"))
            try fm.createDirectory(at: denied.libraryRoot, withIntermediateDirectories: true)
            precondition(geteuid() != 0, "permission classification requires the ordinary non-root test account")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.libraryRoot.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.libraryRoot.path) }
            do {
                _ = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [:], context: denied)
                scanChecks["unreadableRootThrowsPermission"] = false
            } catch let error as POSIXError { scanChecks["unreadableRootThrowsPermission"] = error.code == .EACCES || error.code == .EPERM }
            print(String(data: try JSONSerialization.data(withJSONObject: ["scanChecks": scanChecks,
                "scope": "real filesystem scan and record construction; no video decoder or account/network"], options: [.sortedKeys]), encoding: .utf8)!)
            return
        }
        var checks: [String: Bool] = [:], workChecks: [String: Bool] = [:]
        var records: [String: Any] = [:], observations: [String: [[String: String]]] = [:]
        func recordValue(_ record: SteamWorkshopDownloadRecord?) throws -> Any {
            guard let record else { return NSNull() }
            func path(_ value: URL?) -> Any { value.map { $0.absoluteString as Any } ?? NSNull() }
            func date(_ value: Date?) -> Any { value.map { $0.timeIntervalSince1970 as Any } ?? NSNull() }
            let browser: Any = try record.browserItem.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull()
            let dependency: [String: String]
            switch record.dependencyStatus {
            case .none: dependency = ["status": "none"]
            case .available(let id): dependency = ["status": "available", "itemID": id]
            case .missing(let id): dependency = ["status": "missing", "itemID": id]
            }
            let status: String
            switch record.status {
            case .queued: status = "queued"
            case .downloading: status = "downloading"
            case .ready: status = "ready"
            case .failed(let message): status = "failed:" + message
            }
            return ["id": record.id, "title": record.title, "description": record.description, "tags": record.tags,
                "folderURL": path(record.folderURL), "projectFileURL": path(record.projectFileURL),
                "ownEntryHTMLURL": path(record.ownEntryHTMLURL), "dependencyHostEntryHTMLURL": path(record.dependencyHostEntryHTMLURL),
                "dependencyHostFolderURL": path(record.dependencyHostFolderURL), "entryHTMLURL": path(record.entryHTMLURL),
                "resolvedWebRootURL": path(record.resolvedWebRootURL), "previewURL": path(record.previewURL),
                "sourceVideoURL": path(record.sourceVideoURL), "exportedVideoURL": path(record.exportedVideoURL),
                "updatedAt": record.updatedAt.timeIntervalSince1970, "sizeText": record.sizeText, "status": status,
                "browserItem": browser, "contentType": record.contentType.rawValue,
                "dependencyItemID": record.dependencyItemID.map { $0 as Any } ?? NSNull(),
                "dependencyStatus": dependency, "createdAt": date(record.createdAt),
                "sizeBytes": record.sizeBytes.map { $0 as Any } ?? NSNull(),
                "intentAccountSteamID": record.intentAccountSteamID.map { $0 as Any } ?? NSNull()] as [String: Any]
        }
        func build(_ name: String, folder: String? = nil,
                   managed: [String: SteamWorkshopDownloadMetadataSnapshot] = [:],
                   from metadata: SteamWorkshopDownloadMetadataSnapshot? = nil, root: URL? = nil) throws -> SteamWorkshopDownloadRecord? {
            _ = LegacyDiscoveryObservation.shared.take()
            let record: SteamWorkshopDownloadRecord?
            if let metadata {
                record = SteamWorkshopService.scanBuildInstalledRecord(from: metadata,
                    legacyDirectory: directory(folder ?? name), fallbackProject: nil,
                    fallbackIdentifier: name, resolvingIDs: [], managedSnapshots: managed, context: context)
            } else {
                record = SteamWorkshopService.scanBuildInstalledRecord(at: root ?? directory(folder ?? name),
                    resolvingIDs: [], managedSnapshots: managed, context: context)
            }
            records[name] = try recordValue(record)
            observations[name] = LegacyDiscoveryObservation.shared.take()
            return record
        }
        func samePath(_ lhs: URL?, _ rhs: URL) -> Bool {
            lhs?.resolvingSymlinksInPath().standardizedFileURL.path == rhs.resolvingSymlinksInPath().standardizedFileURL.path
        }
        func count(_ name: String, _ kind: String, at directory: URL? = nil) -> Int {
            (observations[name] ?? []).filter { $0["kind"] == kind && (directory == nil || $0["directory"] == directory!.path) }.count
        }
        let authored = try build("project-web")
        checks["projectPreferredHTMLAndPreviewSurvive"] = authored?.title == "Authored title"
            && authored?.description == "Authored description" && authored?.tags == ["authored"]
            && samePath(authored?.entryHTMLURL, directory("project-web").appendingPathComponent(changed ? "index.html" : "nested/preferred.htm"))
            && samePath(authored?.previewURL, directory("project-web").appendingPathComponent("preview.png"))
            && authored?.contentType == .web
        let loose = try build("project-scene")
        checks["projectSceneKeepsLooseEntry"] = loose?.contentType == .scene && loose?.status == .ready
        let nestedScene = try build("nested-loose-scene")
        checks["projectSceneKeepsExplicitNestedLooseEntry"] = nestedScene?.contentType == .scene && nestedScene?.status == .ready
        let namedPackage = try build("declared-package-scene")
        checks["projectSceneKeepsDeclaredPackageEntry"] = namedPackage?.contentType == .scene && namedPackage?.status == .ready
        checks["packageDirectoryIsNotAFile"] = try build("declared-package-directory") == nil
        let metadata = try build("metadata-video")
        checks["metadataKeepsSourceAndBrowserFields"] = metadata?.title == "Browser metadata-video"
            && metadata?.browserItem == item("metadata-video") && metadata?.createdAt == fixedDate
            && samePath(metadata?.sourceVideoURL, directory("metadata-video").appendingPathComponent(changed ? "big.mp4" : "clips/picked.mov"))
        checks["packageOnlyRemainsScene"] = try build(packageID)?.contentType == .scene
        let htmlOnly = try build("html-only")
        checks["HTMLOnlyDirectoryStillDiscovered"] = htmlOnly?.contentType == .web
            && samePath(htmlOnly?.entryHTMLURL, directory("html-only").appendingPathComponent("index.html"))
        let videoOnly = try build("video-only")
        checks["videoOnlyDirectoryStillDiscovered"] = videoOnly?.contentType == .video
            && samePath(videoOnly?.sourceVideoURL, directory("video-only").appendingPathComponent("clip.mp4"))
        checks["emptyDirectoryStaysAbsent"] = try build("empty") == nil
        checks["projectGhostStaysAbsent"] = try build("project-ghost") == nil
        checks["metadataGhostStaysAbsent"] = try build("metadata-ghost") == nil
        checks["directoryNamedPackageStaysAbsent"] = try build("package-ghost") == nil
        checks["malformedProjectStillFindsActualHTML"] = try build("malformed-project")?.contentType == .web
        let video = try build("preferred-video")
        checks["preferredVideoOutranksLargerAlternative"] = samePath(video?.sourceVideoURL, directory("preferred-video").appendingPathComponent("clips/wanted.mov"))
        let videoWithDependency = try build("video-with-dependency")
        checks["declaredVideoKeepsActualVideoBesideMissingWebDependency"] = videoWithDependency?.contentType == .video
            && samePath(videoWithDependency?.videoURL, directory("video-with-dependency").appendingPathComponent("clip.mp4"))
        let missingPreferred = try build("missing-preferred")
        checks["missingPreferredFallsBackToCurrentIndex"] = samePath(missingPreferred?.entryHTMLURL, directory("missing-preferred").appendingPathComponent("index.html"))
        let shell = try build("shell")
        checks["dependencyShellKeepsHostAndStatus"] = shell?.dependencyItemID == hostID && shell?.ownEntryHTMLURL == nil
            && (changed ? shell?.dependencyStatus == .missing(itemID: hostID) && shell?.entryHTMLURL == nil
                : shell?.dependencyStatus == .available(itemID: hostID)
                    && samePath(shell?.entryHTMLURL, directory(hostID).appendingPathComponent("index.html"))
                    && samePath(shell?.resolvedWebRootURL, directory(hostID)))
        let missingShell = try build("missing-shell")
        checks["missingDependencyKeepsLocalShell"] = missingShell?.status == .ready
            && missingShell?.dependencyStatus == .missing(itemID: "49999") && missingShell?.entryHTMLURL == nil
        let cycle = try build("49021")
        checks["dependencyCycleStopsWithoutInventingEntry"] = cycle?.status == .ready
            && cycle?.dependencyStatus == .missing(itemID: "49022") && cycle?.entryHTMLURL == nil
        let managed = snapshot(managedID, folder: managedRoot, commit: managedCommit)
        let alias = scene.appendingPathComponent(managedID, isDirectory: true)
        let selected = try build("managed", folder: managedID, managed: [managedID: managed], root: alias)
        checks["managedSnapshotReturnsBeforeLegacyProbe"] = SteamWorkshopLibraryTransaction.isAvailable(managedCommit, libraryRoot: library)
            && samePath(selected?.folderURL, managedRoot) && samePath(selected?.entryHTMLURL, managedRoot.appendingPathComponent("index.html"))
            && selected?.publishedRevision == SteamWorkshopLibraryTransaction.storageIdentity(for: managedCommit)
        let opaqueID = "99102"
        let opaque = library.appendingPathComponent("Other/\(opaqueID)", isDirectory: true)
        let opaqueCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: opaqueID, jobId: "opaque-job",
            attempt: 1, directoryName: opaqueID, manifestId: "78", contentDigest: String(repeating: "b", count: 64),
            contentType: "unknown", entryPath: nil, committedAt: Date(), generation: "11111111-1111-4111-8111-111111111111")
        try fm.createDirectory(at: opaque, withIntermediateDirectories: true)
        try Data("retained authored data".utf8).write(to: opaque.appendingPathComponent("payload.txt"))
        try JSONEncoder().encode(opaqueCommit).write(to: opaque.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        let opaqueMetadata = snapshot(opaqueID, folder: opaque, commit: opaqueCommit)
        let installed = try SteamWorkshopService.scanInstalledLibraryRecords(managed: [opaqueID: opaqueMetadata], context: context)
        let opaqueRecord = installed.first { $0.id == opaqueID }
        checks["managedOpaqueDownloadRemainsReadyWithoutPlayback"] = opaqueRecord?.status == .ready
            && opaqueRecord?.contentType == .unknown && opaqueRecord?.videoURL == nil
            && samePath(opaqueRecord?.folderURL, opaque)
            && opaqueRecord?.publishedRevision == SteamWorkshopLibraryTransaction.storageIdentity(for: opaqueCommit)

        let missingEntryID = "99103"
        let missingEntryPath = "library/Scene/\(missingEntryID)"
        let missingEntryRoot = root.appendingPathComponent(missingEntryPath, isDirectory: true)
        let publishedSceneEntry = "scenes/authored.json"
        let missingEntryCommit = SteamWorkshopLibraryCommit(version: 3, workshopId: missingEntryID,
            jobId: "scene-job", attempt: 1, directoryName: missingEntryID, manifestId: "79",
            contentDigest: String(repeating: "c", count: 64), contentType: "scene", entryPath: publishedSceneEntry,
            committedAt: fixedDate, generation: generation)
        try json(missingEntryPath + "/project.json", ["type": "scene", "file": "missing.json", "dependency": "49999"])
        try text(missingEntryPath + "/assets/video.mp4", "video asset")
        try text(missingEntryPath + "/index.html", "HTML for a dependent Web wallpaper")
        try put(missingEntryPath + "/" + SteamWorkshopLibraryTransaction.ownershipMarkerName,
                JSONEncoder().encode(missingEntryCommit))
        let missingEntryMetadata = [missingEntryID: snapshot(missingEntryID, folder: missingEntryRoot, commit: missingEntryCommit)]
        let missingEntry = try build("managed-scene-without-entry", folder: missingEntryID,
            managed: missingEntryMetadata, root: missingEntryRoot)
        checks["managedSceneWithoutEntryStaysDownloadedWithoutPlayback"] = missingEntry?.status == .ready
            && missingEntry?.contentType == .unknown && missingEntry?.videoURL == nil
            && samePath(missingEntry?.folderURL, missingEntryRoot)
        try json("library/Web/scene-missing-entry-shell/project.json", ["type": "web", "dependency": missingEntryID])
        let dependent = try build("scene-missing-entry-shell", managed: missingEntryMetadata)
        checks["webShellKeepsHTMLInManagedSceneWithoutEntry"] = dependent?.contentType == .web
            && dependent?.dependencyStatus == .available(itemID: missingEntryID)
            && samePath(dependent?.entryHTMLURL, missingEntryRoot.appendingPathComponent("index.html"))

        let oversizedProject = "{\"type\":\"scene\",\"unused\":\"" + String(repeating: "x", count: 1024 * 1024) + "\"}"
        var sidecarsRemainUnplayable = true
        for (name, project) in [("damaged", "unreadable metadata"), ("untyped", #"{"file":"index.html"}"#)] {
            if name == "untyped" { try text(missingEntryPath + "/" + publishedSceneEntry, "{}") }
            try text(missingEntryPath + "/project.json", project)
            let record = try build("managed-scene-\(name)", folder: missingEntryID, managed: missingEntryMetadata, root: missingEntryRoot)
            sidecarsRemainUnplayable = sidecarsRemainUnplayable && record?.status == .ready
                && record?.contentType == .unknown && record?.videoURL == nil
        }
        try fm.removeItem(at: missingEntryRoot.appendingPathComponent("project.json"))
        let missingProject = try build("managed-scene-missing-project", folder: missingEntryID,
            managed: missingEntryMetadata, root: missingEntryRoot)
        checks["managedSceneWithoutReadableTypeDoesNotLaunchSidecars"] = sidecarsRemainUnplayable
            && missingProject?.status == .ready && missingProject?.contentType == .unknown && missingProject?.videoURL == nil
        try text(missingEntryPath + "/project.json", oversizedProject.replacingOccurrences(
            of: "\"type\":\"scene\",", with: "\"type\":\"scene\",\"file\":\"\(publishedSceneEntry)\","))
        let restoredLoose = try build("managed-scene-oversized-project", folder: missingEntryID,
            managed: missingEntryMetadata, root: missingEntryRoot)
        checks["managedSceneWithOversizedProjectKeepsLooseEntryBesideSidecars"] = restoredLoose?.contentType == .scene
        try fm.removeItem(at: missingEntryRoot.appendingPathComponent(publishedSceneEntry))
        try json(missingEntryPath + "/project.json", ["type": "video", "file": "assets/video.mp4"])
        let declaredVideo = try build("managed-scene-readable-video-project", folder: missingEntryID,
            managed: missingEntryMetadata, root: missingEntryRoot)
        checks["managedSceneStorageDefersToReadableAuthorType"] = declaredVideo?.contentType == .video
            && samePath(declaredVideo?.videoURL, missingEntryRoot.appendingPathComponent("assets/video.mp4"))

        try Data(oversizedProject.utf8).write(to: opaque.appendingPathComponent("project.json"))
        let oversized = try build("oversized-managed-project", folder: opaqueID,
            managed: [opaqueID: opaqueMetadata], root: opaque)
        checks["oversizedManagedMetadataIsOptional"] = oversized?.status == .ready && oversized?.contentType == .unknown
        let looseOtherEntry = opaque.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: looseOtherEntry)
        let looseOther = try build("oversized-managed-project", folder: opaqueID,
            managed: [opaqueID: opaqueMetadata], root: opaque)
        checks["oversizedProjectKeepsLooseSceneInOther"] = looseOther?.contentType == .scene && looseOther?.status == .ready
            && samePath(looseOther?.folderURL, opaque)
        let html = opaque.appendingPathComponent("index.html")
        try Data("<html>scene.json is Web data</html>".utf8).write(to: html)
        let webOther = try build("oversized-managed-project", folder: opaqueID,
            managed: [opaqueID: opaqueMetadata], root: opaque)
        checks["untypedWebKeepsHTMLEntryBesideLooseSceneData"] = webOther?.contentType == .web
            && samePath(webOther?.entryHTMLURL, html)
        try fm.removeItem(at: html)
        try fm.removeItem(at: looseOtherEntry)

        try Data(#"{"type":"web","dependency":"../Web/99101"}"#.utf8)
            .write(to: opaque.appendingPathComponent("project.json"))
        let invalidDependency = try build("unsafe-dependency", folder: opaqueID,
            managed: [opaqueID: opaqueMetadata], root: opaque)
        checks["unsafeDependencyDoesNotEscapeLibraryType"] = invalidDependency?.status == .ready
            && invalidDependency?.dependencyItemID == nil && invalidDependency?.entryHTMLURL == nil
        var removedCommit = managedCommit; removedCommit.removed = true
        checks["removedManagedSnapshotDoesNotReviveAlias"] = try build("removed-managed", folder: managedID,
            managed: [managedID: snapshot(managedID, folder: managedRoot, commit: removedCommit)], root: alias) == nil
        checks["managedWithoutCommitDoesNotReviveAlias"] = try build("uncommitted-managed", folder: managedID,
            managed: [managedID: snapshot(managedID, folder: managedRoot)], root: alias) == nil
        let oldSidecar = directory("sidecar-only").appendingPathComponent(".mywallpaperx-steam-metadata.json")
        let oldSidecarBytes = try Data(contentsOf: oldSidecar)
        checks["oldSidecarCannotCreateRecordAndRemainsUntouched"] = try build("sidecar-only") == nil
            && Data(contentsOf: oldSidecar) == oldSidecarBytes
        checks["outsideHTMLSymlinkRemainsUnavailable"] = try build("escape-web") == nil
        let exported = try build("exported-video")
        checks["exportedVideoUsesCurrentExistingFile"] = changed
            ? exported?.exportedVideoURL == nil && samePath(exported?.sourceVideoURL, directory("exported-video").appendingPathComponent("source.mov"))
            : samePath(exported?.exportedVideoURL, library.appendingPathComponent("Exports/exported.mov"))
        let sharedA = try build("shared-shell-a"), sharedB = try build("shared-shell-b")
        let transitive = try build("transitive-shell")
        let publishedHost = try build("published-host", folder: hostID)
        checks["sharedHostRowsAndTransitiveEntryStayIdentical"] = [sharedA, sharedB, transitive].allSatisfy { row in
            guard let row, let dependencyID = row.dependencyItemID else { return false }
            return row.dependencyStatus == (changed ? .missing(itemID: dependencyID) : .available(itemID: dependencyID))
                && (changed ? row.entryHTMLURL == nil
                    : samePath(row.entryHTMLURL, directory(hostID).appendingPathComponent("index.html")))
        } && samePath(transitive?.dependencyHostFolderURL, directory("49042"))
        var admittedNoHTML = true
        for (name, expectedRoot) in [("package-shell", directory(packageID)),
                                     ("video-shell", directory("49051")),
                                     ("loose-scene-shell", scene.appendingPathComponent("49052"))] {
            let row = try build(name)
            admittedNoHTML = admittedNoHTML
                && row?.dependencyStatus == .missing(itemID: row?.dependencyItemID ?? "")
                && row?.entryHTMLURL == nil && samePath(row?.dependencyHostFolderURL, expectedRoot)
        }
        checks["admittedHostsWithoutHTMLKeepTheirFolders"] = admittedNoHTML
        let sceneHTML = try build("scene-html-shell"), videoHTML = try build("video-html-shell")
        let actualSceneHost = try build("scene-html-host", folder: "49061")
        let actualVideoHost = try build("video-html-host", folder: "49062")
        checks["declaredSceneAndVideoCanStillHostHTML"] = actualSceneHost?.contentType == .scene
            && actualVideoHost?.contentType == .video
            && samePath(sceneHTML?.entryHTMLURL, directory("49061").appendingPathComponent("index.html"))
            && samePath(videoHTML?.entryHTMLURL, directory("49062").appendingPathComponent("index.html"))
        let priority = try build("priority-shell"), fallback = try build("fallback-shell")
        checks["admittedWebRootOutranksSceneAndGhostFallsThrough"] = priority?.entryHTMLURL == nil
            && samePath(priority?.dependencyHostFolderURL, directory("49063"))
            && samePath(fallback?.entryHTMLURL, scene.appendingPathComponent("49064/index.html"))
            && samePath(fallback?.dependencyHostFolderURL, scene.appendingPathComponent("49064"))
        let relocated = try build("relocated-shell")
        checks["metadataSelectedHostRootOutranksAlias"] = samePath(relocated?.dependencyHostFolderURL, directory("relocated-host"))
            && samePath(relocated?.entryHTMLURL, directory("relocated-host").appendingPathComponent("index.html"))
        let browserScene = try build("browser-scene-shell")
        checks["browserClassificationStillAdmitsLooseSceneHost"] = browserScene?.entryHTMLURL == nil
            && samePath(browserScene?.dependencyHostFolderURL, directory("49066"))
        let managedShell = try build("managed-shell", managed: [managedID: managed])
        let removedShell = try build("removed-managed-shell", folder: "managed-shell",
            managed: [managedID: snapshot(managedID, folder: managedRoot, commit: removedCommit)])
        let uncommittedShell = try build("uncommitted-managed-shell", folder: "managed-shell",
            managed: [managedID: snapshot(managedID, folder: managedRoot)])
        checks["managedDependencyKeepsCommitAndNoAliasRules"] = samePath(managedShell?.dependencyHostFolderURL, managedRoot)
            && samePath(managedShell?.entryHTMLURL, managedRoot.appendingPathComponent("index.html"))
            && [removedShell, uncommittedShell].allSatisfy { $0?.entryHTMLURL == nil && $0?.dependencyHostFolderURL == nil }
        let otherShell = directory("other-host-shell")
        let targeted = SteamWorkshopService.scanBuildInstalledRecord(from: snapshot("other-host-shell", folder: otherShell),
            legacyDirectory: otherShell, fallbackProject: nil, fallbackIdentifier: "other-host-shell",
            managedSnapshots: nil, context: context)
        checks["singlePublishedItemFindsManagedDependencyOutsideTypeRoots"] = targeted?.dependencyStatus == .available(itemID: otherID)
            && samePath(targeted?.entryHTMLURL, otherRoot.appendingPathComponent("index.html"))
        let ghostHost = try build("ghost-host-shell"), selfHost = try build("self-shell")
        checks["ghostAndSelfDependencyDoNotInventHosts"] = [ghostHost, selfHost].allSatisfy {
            $0?.status == .ready && $0?.entryHTMLURL == nil && $0?.dependencyHostFolderURL == nil
        }
        let directMetadata = try build("direct-metadata", folder: "empty",
            from: snapshot("metadata-video", folder: directory("metadata-video"), source: "clips/picked.mov"))
        checks["directMetadataBuilderKeepsSelectedRootAndFields"] = directMetadata?.id == "metadata-video"
            && directMetadata?.browserItem == item("metadata-video") && directMetadata?.createdAt == fixedDate
            && samePath(directMetadata?.folderURL, directory("metadata-video"))
            && samePath(directMetadata?.sourceVideoURL,
                        directory("metadata-video").appendingPathComponent(changed ? "big.mp4" : "clips/picked.mov"))
        let expectedBytes = try fm.contentsOfDirectory(at: directory("project-web"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "nested" }.reduce(Int64(0)) { partial, url in
                partial + Int64((try fm.attributesOfItem(atPath: url.path)[.size] as! NSNumber).int64Value)
            } + (changed ? 0 : Int64(Data("<html>preferred</html>".utf8).count))
        checks["recordBytesAndDatesArePreparedFromRealInputs"] = authored?.sizeBytes == expectedBytes
            && authored?.createdAt != nil && (authored?.updatedAt.timeIntervalSince1970 ?? 0) > 0
        let marked = ["project-web", "project-scene", packageID, "project-ghost", "metadata-ghost", "package-ghost",
                      "malformed-project", "preferred-video", "missing-preferred", "escape-web"]
        workChecks["markedDirectoriesHaveOnlyActualResolverCalls"] = marked.allSatisfy { count($0, "HTML") == 1 && count($0, "Video") == 1 }
        workChecks["HTMLOnlySkipsUnusedVideoPreflight"] = count("html-only", "HTML") == 2 && count("html-only", "Video") == 1
        workChecks["videoOnlyRetainsNecessaryDiscovery"] = count("video-only", "HTML") == 2 && count("video-only", "Video") == 2
        workChecks["emptyRetainsNecessaryDiscovery"] = count("empty", "HTML") == 1 && count("empty", "Video") == 1
        workChecks["metadataSourceAvoidsVideoDiscoveryUntilMissing"] = count("metadata-video", "HTML") == 1
            && count("metadata-video", "Video") == (changed ? 1 : 0)
        workChecks["managedAliasNeverProbesLegacyDirectory"] = count("managed", "HTML", at: alias) == 0
            && count("managed", "Video", at: alias) == 0
            && observations["removed-managed"]?.isEmpty == true && observations["uncommitted-managed"]?.isEmpty == true
        let preferredCalls = (observations["project-web"] ?? []).filter { $0["kind"] == "HTML" || $0["kind"] == "Video" }
        workChecks["preferredNameReachesActualResolvers"] = preferredCalls.count == 2
            && preferredCalls.allSatisfy { $0["preferred"] == "nested/preferred.htm" }
        workChecks["dependencyHostStillResolvesOnce"] = count("shell", "HTML", at: directory(hostID)) == 1
            && count("shell", "Video", at: directory(hostID)) == 1
        workChecks["markerExistsShortCircuitsInOrder"] = ["project-web", "project-ghost", "malformed-project", "metadata-video"].allSatisfy {
            count($0, "exists-project") == 1 && count($0, "exists-package") == 0
        } && ["metadata-ghost", packageID, "html-only", "video-only", "empty"].allSatisfy {
            count($0, "exists-project") == 1 && count($0, "exists-package") == 1
        }
        workChecks["dependencyEdgesDoNotProjectHostRows"] = ["shell", "shared-shell-a", "shared-shell-b"].allSatisfy {
            count($0, "Preview", at: directory(hostID)) == 0 && count($0, "Statistics", at: directory(hostID)) == 0
                && count($0, "Statistics") == 1
        }
        workChecks["publishedHostStillProjectsAllDisplayFields"] = changed
            ? publishedHost == nil && count("published-host", "Preview") == 0 && count("published-host", "Statistics") == 0
            : samePath(publishedHost?.previewURL, directory(hostID).appendingPathComponent("preview.png"))
                && publishedHost?.sizeBytes != nil && publishedHost?.createdAt != nil
                && count("published-host", "Preview") == 1 && count("published-host", "Statistics") == 1
        workChecks["transitiveEdgesDoNotProjectIntermediateRows"] = [directory("49042"), directory(hostID)].allSatisfy {
            count("transitive-shell", "Preview", at: $0) == 0 && count("transitive-shell", "Statistics", at: $0) == 0
        } && count("transitive-shell", "Statistics") == 1
        if !changed {
            for host in [packageID, "49999"] {
                let path = "library/Other/92929"
                try json(path + "/project.json", ["preset": ["speed": 2], "dependency": host])
                let preset = SteamWorkshopService.scanBuildInstalledRecord(
                    at: web.deletingLastPathComponent().appendingPathComponent("Other/92929"),
                    resolvingIDs: [], managedSnapshots: [:], context: context)
                if host == packageID {
                    precondition(preset?.scenePresetHost?.id == host && preset?.id == "92929")
                    precondition(samePath(preset?.scenePresetHost?.folder, directory(host)))
                } else {
                    precondition(preset?.requiredDependencyID == host && preset?.scenePresetHost == nil)
                }
            }
            try fm.removeItem(at: web.deletingLastPathComponent().appendingPathComponent("Other/92929"))
        }
        print(String(data: try JSONSerialization.data(withJSONObject: ["phase": mode, "checks": checks,
            "workChecks": workChecks, "records": records, "resolverCalls": observations], options: [.sortedKeys]), encoding: .utf8)!)
    }
    private static func managedMetadataScanChecks(in root: URL) throws -> [String: Bool] {
        typealias Transaction = SteamWorkshopLibraryTransaction
        let fm = FileManager.default
        let library = root.appendingPathComponent("typed-metadata-scan", isDirectory: true)
        let index = library.appendingPathComponent(Transaction.metadataName, isDirectory: true)
        try fm.createDirectory(at: index, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 5)
        let generation = "11111111-1111-4111-8111-111111111111"
        func write(_ filenameID: String, contentID: String, removed: Bool = false,
                   writesCommit: Bool = false, legacyRemoved: Bool? = nil) throws {
            let commit = SteamWorkshopLibraryCommit(version: 3, workshopId: contentID, jobId: "job",
                attempt: 1, directoryName: contentID, manifestId: "test", contentDigest: String(repeating: "a", count: 64),
                contentType: "web", entryPath: nil, committedAt: now, removed: removed, generation: generation)
            let item = SteamWorkshopBrowserItem.placeholder(id: contentID, title: "Test " + contentID,
                detailURL: library, categoryText: nil)
            let value = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: now, item: item, sourceVideoRelativePath: nil,
                previewRelativePath: nil, exportedVideoURL: nil, legacyFolderURL: try Transaction.contentURL(for: commit, libraryRoot: library),
                legacyRemoved: legacyRemoved, commit: writesCommit ? commit : nil)
            try JSONEncoder().encode(value).write(to: index.appendingPathComponent(filenameID + ".json"))
        }
        try write("810001", contentID: "810001", writesCommit: true)
        try write("810002", contentID: "810002", removed: true, writesCommit: true)
        try write("810003", contentID: "810003", legacyRemoved: true)
        try write("810004", contentID: "810004")
        try write("810005", contentID: "820005", writesCommit: true)
        let bad = index.appendingPathComponent("810006.json")
        try Data("not JSON".utf8).write(to: bad)
        let outside = root.appendingPathComponent("no-follow-metadata.json")
        try Data("not authorized".utf8).write(to: outside)
        let symlink = index.appendingPathComponent("810007.json")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: outside)
        func scan(_ complete: Bool, _ id: String? = nil, includeLegacy: Bool = false) throws
            -> [String: SteamWorkshopDownloadMetadataSnapshot] {
            try SteamWorkshopService.scanManagedDownloadSnapshots(requireComplete: complete, matchingItemID: id,
                includeLegacy: includeLegacy, libraryRoot: library)
        }
        func failure(_ complete: Bool, _ id: String? = nil) -> String? {
            do { _ = try scan(complete, id); return nil }
            catch { return error.localizedDescription }
        }
        let ordinary = try scan(false), wholeError = failure(true), linkError = failure(true, "810007")
        try fm.removeItem(at: symlink)
        let decoding = failure(true, "810006"), mixed = failure(true)
        try fm.removeItem(at: bad)
        let invalidIdentity = failure(true, "810005"), identityOnly = failure(true)
        return [
            "scannerRetainsBothKindsOfTombstone": Set(ordinary.keys) == ["810001", "810002", "810003"]
                && ordinary["810002"]?.commit?.removed == true && ordinary["810003"]?.legacyRemoved == true,
            "legacyReadRequiresCallerOptIn": try scan(true, "810004").isEmpty && scan(true, "810004", includeLegacy: true).count == 1,
            "selectedMetadataIgnoresBadNeighbors": try scan(true, "810001").count == 1 && scan(true, "810099").isEmpty,
            "wholeStrictMetadataChecksDescriptorBeforeDTO": wholeError != nil && wholeError == linkError
                && decoding != nil && mixed == decoding && decoding != linkError,
            "strictMetadataKeepsIdentityErrorWhenNoDecodeFailure": invalidIdentity != nil && invalidIdentity == identityOnly
                && invalidIdentity != decoding && invalidIdentity != linkError
        ]
    }

}
