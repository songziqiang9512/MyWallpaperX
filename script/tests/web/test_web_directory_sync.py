"""Directory snapshots and shared real filesystem watcher lifetimes; no App."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"

HARNESS = r'''
import Foundation
#if os(macOS)
import Darwin
#endif
// RESOURCE TYPES
typealias CGDirectDisplayID = UInt32
enum WallpaperEngine {
    struct WebWallpaperLaunchRequest {
        let id: UUID
        let rootURL: URL
        let propertiesJSON: String?
        let resourceGrants: [WebWallpaperResourceGrant]
        let resourceRevision: UInt64
    }
}
final class Host {
    enum Phase { case ready, launching }
    var phase = Phase.ready
    var enumerationCount = 0
    var directoryScanState = DirectoryScanState.idle
    var directorySyncRequestID: UInt64 = 0
    var directoryResourceCancellation = WebWallpaperLocalSchemeHandler.RequestCancellation()
    let directorySyncQueue = DispatchQueue(label: "web-directory-sync-test")
    var deferredDirectorySyncWorkItem: DispatchWorkItem?
    var directorySnapshotsByProperty: [String: DirectorySnapshot] = [:]
    var directoryAccessErrorsByProperty: [String: String] = [:]
    var directoryWatchersByDirectory: [String: DirectoryWatcher] = [:]
    var directoryWatchTimer: DispatchSourceTimer?
    var randomFileEnumeratingDirectoryPaths = Set<String>()
    var randomFilePoolsByDirectoryPath: [String: RandomFilePool] = [:]
    static let randomFileSnapshotRefreshInterval: TimeInterval = 10
    var webViews: [Int] = [1]
    func forEachWebView(_ body: (Int) -> Void) { webViews.forEach(body) }
    func pushDirectoryState(_ body: String, webView: Int) {
        if body.hasPrefix("window.__myWallpaperNotifyDirectoryFilesChanged(") {
            delivered.append(body)
        }
    }
    var delivered: [String] = []
    var changes: [ChangeReceipt] { delivered.map(ChangeReceipt.init) }
// PRODUCT
}
// Production now sends one fixed JavaScript body per change. Decode its
// complete argument list to keep the original checks on the actual callback.
struct ChangeReceipt {
    let propertyName: String
    let addedOrChangedFiles: [String]
    let removedFiles: [String]

    init(_ body: String) {
        let prefix = "window.__myWallpaperNotifyDirectoryFilesChanged("
        check(body.hasPrefix(prefix) && body.hasSuffix(");"), "directory callback shape")
        let values = try! JSONSerialization.jsonObject(
            with: Data(("[" + body.dropFirst(prefix.count).dropLast(2) + "]").utf8)
        ) as! [Any]
        propertyName = values[0] as! String
        addedOrChangedFiles = values[1] as! [String]
        removedFiles = values[2] as! [String]
    }
}
extension Host.FetchAllDirectoryNotification {
    var addedOrChangedFiles: [String] { ChangeReceipt(scriptBody).addedOrChangedFiles }
    var removedFiles: [String] { ChangeReceipt(scriptBody).removedFiles }
}
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
@main enum Harness {
    static func spin(_ phase: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        check(condition(), "directory lifecycle \(phase) did not settle")
    }

    static func localSchemeURLs(_ root: URL) throws {
        func expectedPath(_ path: String) -> String {
            path.split(separator: "/").map {
                let raw = String($0)
                return raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
            }.joined(separator: "/")
        }
        let support = WebWallpaperHostSupport.self
        let project = root.appendingPathComponent("scheme-project")
        let folders = project.appendingPathComponent("media.lib/assets_~1")
        let alias = project.appendingPathComponent("entry.alias")
        let fm = FileManager.default
        try fm.createDirectory(at: folders, withIntermediateDirectories: true)
        let ordinary = folders.appendingPathComponent("index-02.html")
        try Data().write(to: ordinary)
        try fm.createSymbolicLink(at: alias, withDestinationURL: ordinary)
        let stem = "mwx-local://wallpaper/"
        for (entry, relative) in [(alias, "media.lib/assets_~1/index-02.html"), (project, ""),
                                  (root.appendingPathComponent("outside%20 file.html"), "outside%20 file.html"),
                                  (folders.appendingPathComponent("背景;🎶%20 #.html"), "media.lib/assets_~1/背景;🎶%20 #.html")] {
            let emitted = support.makeLocalSchemeEntryURL(entryURL: entry, rootURL: project)
            check(emitted.absoluteString.utf8.elementsEqual((stem + expectedPath(relative)).utf8),
                  "entry URL preserves the path spelling and symlink resolution")
        }
        let host = Host()
        for file in [alias, folders.appendingPathComponent("cue%99:#雪.png"), URL(fileURLWithPath: "/")] {
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            check(host.absoluteLocalSchemeURL(for: file).utf8
                .elementsEqual((stem + "__absolute__/" + expectedPath(path)).utf8),
                "random-file URL preserves each admitted path segment")
        }
    }

    @MainActor static func randomPool(_ root: URL) throws {
        let fm = FileManager.default, host = Host()
        let project = root.appendingPathComponent("random-project"), directory = root.appendingPathComponent("random-list")
        for folder in [project, directory] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let allowed = directory.appendingPathComponent("live one.png")
        try Data([9]).write(to: allowed)
        let alias = root.appendingPathComponent("random-alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: directory)
        let id = UUID(), grant = WebWallpaperResourceGrant(kind: .directory, url: directory)
        let bag = ["one": ["type": "directory", "mode": "random", "value": directory.path],
                   "two": ["type": "directory", "mode": "random", "value": alias.path]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: bag), as: UTF8.self)
        func install(_ revision: UInt64, _ grants: [WebWallpaperResourceGrant]) {
            host.currentRequest = .init(id: id, rootURL: project, propertiesJSON: json,
                                        resourceGrants: grants, resourceRevision: revision)
            host.refreshRandomFileSnapshots()
        }
        let gate = DispatchSemaphore(value: 0)
        host.directorySyncQueue.async { gate.wait() }
        install(1, [grant])
        check(host.resolveRandomFilePath(forPropertyNamed: "one") == nil, "cold random pool never blocks for a scan")
        check(host.randomFileEnumeratingDirectoryPaths.count == 1, "aliases share the in-flight directory read")
        gate.signal()
        spin("random pool ready") { host.randomFileEnumeratingDirectoryPaths.isEmpty }
        for key in bag.keys {
            for _ in 0..<32 {
                check(host.resolveRandomFilePath(forPropertyNamed: key) == host.absoluteLocalSchemeURL(for: allowed),
                      "warm random choices preserve exact escaping and alias identity")
            }
        }
        check(host.enumerationCount == 1, "warm hits do not rescan")
        try fm.removeItem(at: allowed)
        check(host.resolveRandomFilePath(forPropertyNamed: "two") == nil, "removed file is not served from a warm list")
        let forbidden = root.appendingPathComponent("outside-random-pool.txt")
        try Data([0]).write(to: forbidden)
        try fm.createSymbolicLink(at: allowed, withDestinationURL: forbidden)
        check(host.resolveRandomFilePath(forPropertyNamed: "one") == nil, "retargeted candidate is checked at use")
        install(2, [])
        check(host.randomFilePoolsByDirectoryPath.isEmpty && host.randomFileEnumeratingDirectoryPaths.isEmpty
              && host.resolveRandomFilePath(forPropertyNamed: "one") == nil, "revocation retires resident paths")
        let late = DispatchSemaphore(value: 0)
        host.directorySyncQueue.async { late.wait() }
        install(3, [grant]); install(4, [])
        // Drain disk work, then drain all main-queue receipts submitted before this sentinel.
        late.signal()
        host.directorySyncQueue.sync {}
        var drained = false
        DispatchQueue.main.async { drained = true }
        spin("retired random scan") { drained }
        check(host.randomFilePoolsByDirectoryPath.isEmpty && host.randomFileEnumeratingDirectoryPaths.isEmpty,
              "a queued old scan cannot restore revoked paths")
    }

    @MainActor static func fetchAllRandomPool(_ root: URL) throws {
        let fm = FileManager.default, host = Host()
        let project = root.appendingPathComponent("fetch-project"), directory = root.appendingPathComponent("fetch-album")
        for folder in [project, directory] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let allowed = (0..<96).map { directory.appendingPathComponent("图片 \($0) 🎞️.png") }
        for file in allowed { try Data([42]).write(to: file) }
        let allPaths = Set(allowed.map { host.absoluteLocalSchemeURL(for: $0) })
        let id = UUID(), grant = WebWallpaperResourceGrant(kind: .directory, url: directory)
        let bag = ["slides": ["type":"directory", "mode":"fetchall", "value":directory.path]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: bag), as: UTF8.self)
        func install(_ revision: UInt64, _ grants: [WebWallpaperResourceGrant]) {
            host.currentRequest = .init(id: id, rootURL: project, propertiesJSON: json,
                                        resourceGrants: grants, resourceRevision: revision)
            host.syncFetchAllDirectoryProperties()
        }
        install(1, [grant])
        spin("fetchall index ready") { host.directorySnapshotsByProperty["slides"]?.filesByPath.count == 96 }
        let snapshot = host.directorySnapshotsByProperty["slides"]!
        for _ in 0..<128 {
            check(host.resolveRandomFilePath(forPropertyNamed: "slides").map(allPaths.contains) == true,
                  "all warm choices are byte-preserving members of the current authorized snapshot")
        }
        check(host.enumerationCount == 1, "repeated draws do not re-enumerate")
        host.syncFetchAllDirectoryProperties()
        spin("unchanged palette settlement") { host.directoryScanState == .idle }
        check(host.directorySnapshotsByProperty["slides"] === snapshot && host.changes.count == 1,
            "an unchanged poll keeps the current snapshot and its prepared values")
        let outside = root.appendingPathComponent("outside-\(id).png")
        try Data([1]).write(to: outside)
        for file in allowed {
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        }
        for _ in 0..<16 {
            check(host.resolveRandomFilePath(forPropertyNamed: "slides") == nil,
                  "cached paths are not grants after symlink retarget")
        }
        install(2, [])
        spin("revoked fetchall settlement") { host.directorySnapshotsByProperty["slides"]?.filesByPath.isEmpty == true }
        check(host.directorySnapshotsByProperty["slides"] !== snapshot
            && host.resolveRandomFilePath(forPropertyNamed: "slides") == nil,
            "a changed or revoked snapshot retires its earlier index")
        host.currentRequest = nil
    }

    // Put an actual serial-queue barrier after the first scan so its publication
    // must reach the page before the coalesced pass is allowed to read the disk.
    static func slowScanAndChurn(_ root: URL) throws {
        let fm = FileManager.default, host = Host()
        let requestID = UUID()
        let folder = root.appendingPathComponent("slow")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("before.png"), next = folder.appendingPathComponent("after.png")
        try Data([1]).write(to: first)
        let bag = ["slides": ["type": "directory", "mode": "fetchall", "value": folder.path]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: bag), as: UTF8.self)
        func install(_ revision: UInt64) {
            host.currentRequest = .init(id: requestID, rootURL: root, propertiesJSON: json,
                                        resourceGrants: [], resourceRevision: revision)
            host.syncFetchAllDirectoryProperties()
        }
        let firstGate = DispatchSemaphore(value: 0), nextGate = DispatchSemaphore(value: 0)
        host.directorySyncQueue.async { firstGate.wait() }
        install(1)
        host.directorySyncQueue.async { nextGate.wait() }
        host.pollFetchAllDirectoryProperties()
        let firstEvent = host.deferredDirectorySyncWorkItem!
        for _ in 0..<96 { host.pollFetchAllDirectoryProperties() }
        check(firstEvent === host.deferredDirectorySyncWorkItem, "continuous churn cannot postpone the first deadline")
        firstEvent.perform()
        firstEvent.cancel()
        for _ in 0..<96 { host.syncFetchAllDirectoryProperties() }
        firstGate.signal()
        spin("publish first result while follow-up is blocked") {
            host.changes.first?.addedOrChangedFiles == [first.path]
        }
        try fm.removeItem(at: first)
        try Data([2]).write(to: next)
        nextGate.signal()
        spin("publish follow-up diff") { host.changes.contains { $0.addedOrChangedFiles == [next.path] && $0.removedFiles == [first.path] } }
        check(host.enumerationCount == 2 && host.changes.count == 2, "a burst costs two scans and two real deltas")
        let stale = folder.appendingPathComponent("stale.png")
        try Data([3]).write(to: stale)
        let cutoverGate = DispatchSemaphore(value: 0)
        host.directorySyncQueue.async { cutoverGate.wait() }
        host.syncFetchAllDirectoryProperties()
        for revision in 2...42 { install(UInt64(revision)) }
        // Final revision deselects the directory. No superseded revision may publish.
        host.currentRequest = .init(id: requestID, rootURL: root, propertiesJSON: "{}", resourceGrants: [], resourceRevision: 43)
        host.syncFetchAllDirectoryProperties()
        cutoverGate.signal()
        spin("latest authority after repeated cutover") { host.directorySnapshotsByProperty.isEmpty }
        check(!host.changes.contains { $0.addedOrChangedFiles.contains(stale.path) } && host.directoryWatchTimer == nil,
              "retired filesystem results do not publish or restart polling")
        host.currentRequest = nil
    }

#if os(macOS)
    static func directoryFDs(_ directory: URL) -> Set<Int32> {
        let expected = directory.resolvingSymlinksInPath().standardizedFileURL.path
        var descriptors = Set<Int32>()
        for fd: Int32 in 0..<512 {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &path) == 0,
               URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().standardizedFileURL.path == expected {
                descriptors.insert(fd)
            }
        }
        return descriptors
    }

    static func watcherReopensReplacedDirectory(_ root: URL) throws {
        let fm = FileManager.default, host = Host()
        let directory = root.appendingPathComponent("watched-replacement")
        let moved = root.appendingPathComponent("retired-directory")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("old.png")
        try Data([1]).write(to: original)
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let bag = ["selected": ["type": "directory", "mode": "fetchall", "value": path]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: bag), as: UTF8.self)
        host.currentRequest = .init(id: UUID(), rootURL: root, propertiesJSON: json, resourceGrants: [], resourceRevision: 1)
        host.syncFetchAllDirectoryProperties()
        spin("publish original and start observing") { host.directoryWatchersByDirectory[path] != nil }
        let retired = host.directoryWatchersByDirectory[path]!
        var originalStat = stat()
        check(fstat(retired.fileDescriptor, &originalStat) == 0, "the first watcher owns an open file descriptor")
        host.stopDirectoryWatchTimer()

        // Wait for the real source to see a normal write before renaming it.
        let written = directory.appendingPathComponent("ordinary.png")
        try Data([2]).write(to: written)
        spin("receive ordinary directory write") { host.changes.contains { $0.addedOrChangedFiles == [written.path] } }
        check(host.directoryWatchersByDirectory[path] === retired, "an ordinary write does not reopen the directory")
        host.stopDirectoryWatchTimer()

        try fm.moveItem(at: directory, to: moved)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let replacement = directory.appendingPathComponent("replacement.png")
        try Data([3]).write(to: replacement)
        spin("publish replacement contents after Darwin rename") {
            host.changes.contains { $0.addedOrChangedFiles == [replacement.path]
                && $0.removedFiles == [original.path, written.path].sorted() }
        }
        check(host.directoryWatchersByDirectory[path].map { $0 !== retired } == true,
              "an unchanged path must reopen after a vnode leaves")
        // A reused descriptor number is valid, but must no longer hold that vnode.
        spin("close the departed vnode") {
            var currentStat = stat()
            return fstat(retired.fileDescriptor, &currentStat) != 0
                || currentStat.st_dev != originalStat.st_dev || currentStat.st_ino != originalStat.st_ino
        }
        check(directoryFDs(directory).count == 1 && directoryFDs(moved).isEmpty,
              "only the replacement directory should own a live watcher")
        host.stopDirectoryWatchTimer()

        let later = directory.appendingPathComponent("after-replacement.png")
        try Data([4]).write(to: later)
        spin("receive new vnode events without fallback polling") { host.changes.contains { $0.addedOrChangedFiles == [later.path] } }
        check(host.changes.filter { $0.addedOrChangedFiles == [later.path] }.count == 1,
              "the new directory should publish its next delta once")
        host.currentRequest = nil
        spin("close the replacement descriptor") { directoryFDs(directory).isEmpty }
    }

    static func watcherLifecycle(_ host: Host, root: URL, directory: URL, alias: URL) throws {
        let fm = FileManager.default
        let project = root.appendingPathComponent("project")
        let other = root.appendingPathComponent("other directory")
        let forbidden = root.appendingPathComponent("ungranted directory")
        for path in [project, other, forbidden] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        try Data([2]).write(to: other.appendingPathComponent("other.png"))
        let secret = forbidden.appendingPathComponent("secret.png")
        try Data([3]).write(to: secret)
        let canonicalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        let canonicalOther = other.resolvingSymlinksInPath().standardizedFileURL
        let grant = WebWallpaperResourceGrant(kind: .directory, url: directory)
        let otherGrant = WebWallpaperResourceGrant(kind: .directory, url: other)
        var requestID = UUID(), resourceRevision: UInt64 = 1
        func install(_ entries: [String: URL], grants: [WebWallpaperResourceGrant]) throws {
            let bag = entries.mapValues { ["type": "directory", "mode": "fetchall", "value": $0.path] }
            let json = String(decoding: try JSONSerialization.data(withJSONObject: bag), as: UTF8.self)
            host.currentRequest = .init(id: requestID, rootURL: project,
                propertiesJSON: json, resourceGrants: grants, resourceRevision: resourceRevision)
            host.syncFetchAllDirectoryProperties()
        }

        try install(["first": directory, "second": alias], grants: [grant])
        spin("initial shared watcher") { host.directorySnapshotsByProperty.count == 2 && directoryFDs(directory).count == 1 }
        let originalFD = directoryFDs(directory).first!
        let sharedWatcher = host.directoryWatchersByDirectory[canonicalDirectory.path]!
        let event = directory.appendingPathComponent("event-for-both.png")
        try Data([4]).write(to: event)
        spin("event fan-out") { Set(host.changes.filter { $0.addedOrChangedFiles.contains(event.path) }.map(\.propertyName)) == ["first", "second"] }
        check(host.changes.filter { $0.addedOrChangedFiles.contains(event.path) }.count == 2,
              "one actual directory event must reach both property consumers once")
        try install(["second": alias], grants: [grant])
        spin("remove one property") { Set(host.directorySnapshotsByProperty.keys) == ["second"] }
        check(directoryFDs(directory) == [originalFD]
            && host.directoryWatchersByDirectory[canonicalDirectory.path] === sharedWatcher,
            "removing one property must retain the same live watcher and FD")
        try install([:], grants: [grant])
        spin("remove last property") { host.directorySnapshotsByProperty.isEmpty && fcntl(originalFD, F_GETFD) == -1 }
        check(directoryFDs(directory).isEmpty && host.directoryWatchTimer == nil,
              "removing the last property must cancel its source and close its actual FD")

        resourceRevision += 1
        try install(["first": directory, "second": alias], grants: [grant, otherGrant])
        spin("reinstall shared watcher") { host.directorySnapshotsByProperty.count == 2 && directoryFDs(directory).count == 1 }
        let retainedFD = directoryFDs(directory).first!
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: other)
        host.pollFetchAllDirectoryProperties()
        spin("retarget alias to granted directory") { host.directorySnapshotsByProperty["second"]?.sourceDirectoryPath == canonicalOther.path
            && directoryFDs(other).count == 1 }
        check(directoryFDs(directory) == [retainedFD], "retargeting one alias retains the other property's source")
        let otherFD = directoryFDs(other).first!
        let otherEvent = other.appendingPathComponent("event-for-second.png")
        try Data([5]).write(to: otherEvent)
        spin("new directory event") { host.changes.contains { $0.propertyName == "second" && $0.addedOrChangedFiles.contains(otherEvent.path) } }
        check(!host.changes.contains { $0.propertyName == "first" && $0.addedOrChangedFiles.contains(otherEvent.path) },
              "the new directory event must not leak into the unchanged property")

        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: forbidden)
        host.pollFetchAllDirectoryProperties()
        spin("retarget alias outside grants") { host.directorySnapshotsByProperty["second"]?.filesByPath.isEmpty == true
            && fcntl(otherFD, F_GETFD) == -1 }
        check(directoryFDs(forbidden).isEmpty && directoryFDs(directory) == [retainedFD],
              "an ungranted alias cancels only its old directory watcher")
        check(host.directoryAccessErrorsByProperty["second"] == "directory_not_authorized"
            && !host.changes.contains { $0.addedOrChangedFiles.contains(secret.path) }, "ungranted files stay undisclosed")

        let gate = DispatchSemaphore(value: 0)
        host.directorySyncQueue.async { gate.wait() }
        host.syncFetchAllDirectoryProperties()
        resourceRevision += 1
        try install(["first": directory, "second": alias], grants: [])
        gate.signal()
        spin("revoke while old synchronization is queued") { host.directorySnapshotsByProperty.values.allSatisfy { $0.filesByPath.isEmpty }
            && fcntl(retainedFD, F_GETFD) == -1 }
        check(directoryFDs(directory).isEmpty && directoryFDs(other).isEmpty,
              "revocation and a late old synchronization must leave no live directory FD")

        host.pollFetchAllDirectoryProperties()
        let oldEvent = host.deferredDirectorySyncWorkItem!
        host.deferredDirectorySyncWorkItem = nil
        requestID = UUID()
        resourceRevision = 1
        try install(["cutover": other], grants: [otherGrant])
        let syncAfterCutover = host.directorySyncRequestID
        oldEvent.perform()
        oldEvent.cancel()
        check(host.directorySyncRequestID == syncAfterCutover, "an already-delivered old event cannot synchronize a new request")
        spin("request cutover") { Set(host.directorySnapshotsByProperty.keys) == ["cutover"] && directoryFDs(other).count == 1 }
        let cutoverFD = directoryFDs(other).first!
        let cutoverEvent = other.appendingPathComponent("event-after-cutover.png")
        try Data([6]).write(to: cutoverEvent)
        spin("new request event") { host.changes.contains { $0.propertyName == "cutover" && $0.addedOrChangedFiles.contains(cutoverEvent.path) } }
        check(!host.changes.contains { $0.propertyName != "cutover" && $0.addedOrChangedFiles.contains(cutoverEvent.path) },
              "new request events cannot reach retired property consumers")
        host.currentRequest = nil
        spin("request teardown") { fcntl(cutoverFD, F_GETFD) == -1 }
        check(directoryFDs(other).isEmpty && host.directoryWatchTimer == nil, "request teardown closes the final watcher")
    }

#endif

    @MainActor static func directoryReplay(_ cwd: URL) throws {
        let fm = FileManager.default, host = Host()
        let root = cwd.appendingPathComponent("replay-root")
        let outside = cwd.appendingPathComponent("replay-outside")
        let active = root.appendingPathComponent("active")
        for directory in [active, outside] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: active)
        let canonical = active.resolvingSymlinksInPath().standardizedFileURL
        let file = canonical.appendingPathComponent("b 彩📷.jpg").path
        let key = "é".decomposedStringWithCanonicalMapping
        let properties = [
            "a": alias.path, "z": active.path, "missing": root.appendingPathComponent("missing").path,
            "empty": " ", "stale": root.appendingPathComponent("elsewhere").path, key: active.path
        ].mapValues { ["type": "directory", "mode": "fetchall", "value": $0] }
        let json = try String(decoding: JSONSerialization.data(withJSONObject: properties), as: UTF8.self)
        host.currentRequest = .init(id: UUID(), rootURL: root, propertiesJSON: json,
                                    resourceGrants: [], resourceRevision: 1)
        let snapshot = Host.DirectorySnapshot(sourceDirectoryPath: canonical.path, filesByPath: [file: 1])
        host.directorySnapshotsByProperty = ["a": snapshot, "z": snapshot, "stale": snapshot,
                                              "empty": Host.DirectorySnapshot(filesByPath: [:])]
        host.directoryAccessErrorsByProperty = ["é": "first", "z": "last", "obsolete": "must not replay"]
        let first = host.directoryReplayScript()
        let deliveredFiles = first.split(separator: "\n")
            .filter { $0.hasPrefix("window.__myWallpaperNotifyDirectoryFilesChanged(") }
            .map { ChangeReceipt(String($0)) }
        check(deliveredFiles.map(\.propertyName) == ["a", "z"] &&
              deliveredFiles.allSatisfy { $0.addedOrChangedFiles == [file] }, "file replay remains ordered and scoped to the committed source")
        check(first.hasSuffix("\nwindow.__myWallpaperNotifyDirectoryAccessError(\"z\", \"last\");" +
                              "\nwindow.__myWallpaperNotifyDirectoryAccessError(\"é\", \"first\");"),
              "errors stay ordered and keep the stored Unicode bytes")
        check(!first.contains("obsolete"), "only current fetchall properties replay an access error")
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        let afterRetarget = host.directoryReplayScript()
        check(!afterRetarget.contains("FilesChanged(\"a\"") && afterRetarget.contains("FilesChanged(\"z\""),
              "replay must still resolve and authorize a property with a committed source on every use")
        host.webViews = []
        host.currentRequest = .init(id: UUID(), rootURL: root, propertiesJSON:
            #"{ "empty": { "type": "directory", "mode": "fetchall", "value": "" } }"#,
            resourceGrants: [], resourceRevision: 1)
        let empty = host.computeFetchAllDirectorySyncResult(
            using: host.currentResourceProperties().fetchAll, previousSnapshots: [:], rootURL: root, grants: [])
        host.applyFetchAllDirectorySyncResult(empty)
        check(host.directoryWatchTimer == nil && host.directoryWatchersByDirectory.isEmpty &&
              host.directoryReplayScript().contains(#"DirectoryAccessError("empty", "directory_path_empty")"#),
              "a failed scan before a display is available still commits its replay without polling")
        let cancellation = WebWallpaperLocalSchemeHandler.RequestCancellation()
        cancellation.cancel()
        let cancelled = host.computeFetchAllDirectorySyncResult(
            using: host.currentResourceProperties().fetchAll, previousSnapshots: [:],
            rootURL: root, grants: [], cancellation: cancellation)
        check(cancelled.watchedDirectoryPaths.isEmpty && !cancelled.hasFetchAllDirectory
              && cancelled.accessNotifications.allSatisfy { $0.errorMessage == "directory_request_cancelled" },
              "a cancelled feed creates no watched paths even with an old committed value")
    }


    @MainActor static func sharedInitialDirectoryPayload(_ cwd: URL) throws {
        let fm = FileManager.default
        let host = Host()
        let folder = cwd.appendingPathComponent("shared-first")
        let other = cwd.appendingPathComponent("shared-other")
        let alias = cwd.appendingPathComponent("shared-first-list-alias")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        var paths = [String]()
        for index in 0..<20 {
            let spelling = ["Café", "Cafe\u{0301}", "双引号\"", "海浪🌊"][index % 4]
            let file = folder.appendingPathComponent("\(19 - index)-\(spelling).png")
            try Data([1, 2]).write(to: file)
            paths.append(file.path)
        }
        let otherPaths = try (0..<16).map { index in
            let file = other.appendingPathComponent("other-\(index).png")
            try Data([3]).write(to: file)
            return file.path
        }.sorted()
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        let a = Host.FetchAllDirectoryProperty(name: "z", path: folder.path)
        let b = Host.FetchAllDirectoryProperty(name: "a\"🌊", path: alias.path)
        let c = Host.FetchAllDirectoryProperty(name: "m", path: other.path)
        func scan(_ properties: [Host.FetchAllDirectoryProperty],
                  previous: [String: Host.DirectorySnapshot] = [:],
                  cancellation: WebWallpaperLocalSchemeHandler.RequestCancellation? = nil)
                -> Host.FetchAllDirectorySyncResult {
            host.computeFetchAllDirectorySyncResult(using: properties, previousSnapshots: previous,
                rootURL: cwd, grants: [], cancellation: cancellation)
        }

        let cold = scan([a, c, b])
        check(host.enumerationCount == 2 && cold.snapshotsByProperty[a.name] === cold.snapshotsByProperty[b.name],
            "initial aliases receive the same actual source snapshot, not another scan")
        check(cold.changeNotifications.map(\.propertyName) == [b.name, c.name, a.name],
            "shared preparation does not collapse or reorder the original per-property notices")
        for notification in cold.changeNotifications {
            let known = notification.propertyName == c.name ? otherPaths : paths.sorted()
            check(notification.addedOrChangedFiles == known && notification.removedFiles.isEmpty,
                  "the complete initial callback still carries the correct ordered paths")
        }
        let repeatedName = Host.FetchAllDirectoryProperty(name: c.name, path: folder.path)
        let both = scan([a, c, repeatedName, c, b])
        check(host.enumerationCount == 4 && both.snapshotsByProperty[c.name]?.sourceDirectoryPath == other.path,
              "two completed scans are still independent and the last same-name source owns its snapshot")
        let sameNamePayloads = both.changeNotifications.filter { $0.propertyName == c.name }
        check(sameNamePayloads.map(\.addedOrChangedFiles) == [otherPaths, paths.sorted(), otherPaths],
              "a duplicate name retains each source's distinct body in the original order")

        let partial = scan([b, c, a], previous: [a.name: cold.snapshotsByProperty[a.name]!])
        check(partial.changeNotifications.map(\.propertyName) == [b.name, c.name],
              "only the property whose prior snapshot is already current suppresses its full replay")
        let quiet = scan([a, c, b], previous: cold.snapshotsByProperty)
        check(quiet.changeNotifications.isEmpty && quiet.snapshotsByProperty[a.name] === cold.snapshotsByProperty[a.name],
              "no changes keeps the last committed replay snapshot")
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: other)
        let changed = scan([c, b, a], previous: cold.snapshotsByProperty)
        check(changed.changeNotifications.map(\.propertyName) == [b.name]
            && changed.changeNotifications[0].addedOrChangedFiles == otherPaths
            && changed.changeNotifications[0].removedFiles == paths.sorted(),
            "retargeted alias publishes only the changed property with its old removals")
        let cancelled = WebWallpaperLocalSchemeHandler.RequestCancellation()
        cancelled.cancel()
        let empty = scan([a, b, c], cancellation: cancelled)
        check(!empty.hasFetchAllDirectory && empty.changeNotifications.isEmpty && empty.watchedDirectoryPaths.isEmpty,
            "an already-cancelled scan never publishes a shared list")
    }

    @MainActor static func main() throws {
        let host = Host()
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        try Data("must not be disclosed".utf8).write(to: cwd.appendingPathComponent("cwd-secret.txt"))
        func payload(_ path: String, key: String = "slides") throws -> String {
            String(data: try JSONSerialization.data(withJSONObject: [key:
                ["type":"directory", "mode":"fetchall", "value":path]]), encoding: .utf8)!
        }
        func scan(_ json: String, previous: [String: Host.DirectorySnapshot] = [:]) -> Host.FetchAllDirectorySyncResult {
            host.computeFetchAllDirectorySyncResult(using: Host.ResourceProperties(json).fetchAll,
                previousSnapshots: previous, rootURL: cwd, grants: [])
        }
        for (index, path) in ["", "  ", "\n\t"].enumerated() {
            let status = host.directorySyncStatus(forPath: path, rootURL: cwd, grants: [])
            check(!status.isAccessible && status.errorMessage == "directory_path_empty", "empty path error")
            check(status.snapshot.filesByPath.isEmpty, "empty path must not expose cwd")
            let result = try scan(payload(path, key: "renamed\(index)"))
            check(result.snapshotsByProperty.values.allSatisfy { $0.filesByPath.isEmpty }, "empty snapshot")
            check(result.watchedDirectoryPaths.isEmpty && !result.hasFetchAllDirectory, "no empty-directory polling")
            check(result.changeNotifications.isEmpty, "no spurious files")
        }
        let directory = cwd.appendingPathComponent("selected directory")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("renamed.png")
        try Data([1]).write(to: file)
        let json = try payload(directory.path)
        let initial = scan(json)
        check(initial.hasFetchAllDirectory && initial.watchedDirectoryPaths.count == 1, "selected directory watched")
        check(initial.changeNotifications.first?.addedOrChangedFiles == [file.path], "initial contents")
        check(initial.snapshotsByProperty["slides"]?.sourceDirectoryPath == directory.path, "snapshot records its canonical source")
        for invalid in ["{", "[]", "{}", #"{"slides":{"type":"directory","mode":"fetchall","value":42}}"#] {
            let lost = scan(invalid, previous: initial.snapshotsByProperty)
            check(lost.changeNotifications.first?.removedFiles == [file.path], "invalid selection retires prior files")
            check(!lost.hasFetchAllDirectory && lost.watchedDirectoryPaths.isEmpty, "invalid bag cannot keep watchers")
        }
        let aliasForSharedScan = cwd.appendingPathComponent("shared-alias")
        try FileManager.default.createSymbolicLink(at: aliasForSharedScan, withDestinationURL: directory)
        let sharedPayload = String(data: try JSONSerialization.data(withJSONObject: [
            "first": ["type":"directory", "mode":"fetchall", "value":directory.path],
            "second": ["type":"directory", "mode":"fetchall", "value":aliasForSharedScan.path]
        ]), encoding: .utf8)!
        let beforeSharedScan = host.enumerationCount
        let shared = scan(sharedPayload)
        check(host.enumerationCount == beforeSharedScan + 1, "same canonical directory enumerates once per synchronization")
        check(shared.snapshotsByProperty.count == 2 && shared.changeNotifications.count == 2, "both authored properties retain their own notifications")
        check(shared.snapshotsByProperty.values.allSatisfy { $0.sourceDirectoryPath == directory.path && $0.filesByPath.count == 1 && $0.filesByPath[file.path] != nil }, "shared value keeps source and files")
        let unchanged = scan(json, previous: initial.snapshotsByProperty)
        check(unchanged.changeNotifications.isEmpty, "unchanged directory sends no duplicate list")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        let modified = scan(json, previous: unchanged.snapshotsByProperty)
        check(unchanged.snapshotsByProperty["slides"] === initial.snapshotsByProperty["slides"],
              "a quiet poll preserves the prepared snapshot")
        check(modified.snapshotsByProperty["slides"] !== initial.snapshotsByProperty["slides"]
              && modified.changeNotifications.first?.addedOrChangedFiles == [file.path],
              "metadata changes replace the snapshot and still report that file")
        let removedFile = directory.appendingPathComponent("new then removed.png")
        let replacement = directory.appendingPathComponent("new then retained 🌊.png")
        try Data([5]).write(to: removedFile)
        let onlyInserted = scan(json, previous: modified.snapshotsByProperty)
        check(onlyInserted.changeNotifications.first?.addedOrChangedFiles == [removedFile.path]
              && onlyInserted.changeNotifications.first?.removedFiles.isEmpty == true, "append-only scan finds additions without removals")
        try FileManager.default.removeItem(at: removedFile)
        try Data([6]).write(to: replacement)
        let equalSize = scan(json, previous: onlyInserted.snapshotsByProperty)
        check(equalSize.changeNotifications.first?.addedOrChangedFiles == [replacement.path]
              && equalSize.changeNotifications.first?.removedFiles == [removedFile.path],
              "equal-sized scan still finds a deleted key when its replacement was inserted")
        try FileManager.default.removeItem(at: replacement)
        let deletionOnly = scan(json, previous: equalSize.snapshotsByProperty)
        check(deletionOnly.changeNotifications.first?.addedOrChangedFiles.isEmpty == true
              && deletionOnly.changeNotifications.first?.removedFiles == [replacement.path], "deletion-only still publishes its sorted keys")
        let alias = cwd.appendingPathComponent("selected-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        let aliasResult = try scan(payload(alias.path), previous: modified.snapshotsByProperty)
        check(aliasResult.changeNotifications.isEmpty, "legal alias uses same canonical file identity without duplicate notifications")
        check(aliasResult.watchedDirectoryPaths == initial.watchedDirectoryPaths, "alias preserves watcher identity")
        let cleared = try scan(payload(""), previous: initial.snapshotsByProperty)
        check(cleared.changeNotifications.first?.removedFiles == [file.path], "clearing removes prior contents")
        check(cleared.changeNotifications.first?.addedOrChangedFiles.isEmpty == true, "clearing never adds cwd")
        check(!cleared.hasFetchAllDirectory && cleared.watchedDirectoryPaths.isEmpty, "clearing stops polling")
        let missing = try scan(payload(directory.appendingPathComponent("missing").path))
        check(missing.hasFetchAllDirectory && missing.watchedDirectoryPaths.isEmpty, "missing explicit directory retains retry")
        try sharedInitialDirectoryPayload(cwd)
        try directoryReplay(cwd)
        try localSchemeURLs(cwd)
        try randomPool(cwd)
        try fetchAllRandomPool(cwd)
        try slowScanAndChurn(cwd)
#if os(macOS)
        try watcherLifecycle(host, root: cwd, directory: directory, alias: aliasForSharedScan)
        try watcherReopensReplacedDirectory(cwd)
#endif
        print("web-directory-sync-pass")
    }
}
'''


class WebDirectorySyncTests(unittest.TestCase):
    def test_random_file_settles_once_even_if_author_reenters_or_throws(self):
        bootstrap = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapFoundation.swift").read_text()
        rewrite = (HOST / "DedicatedWebWallpaperHostCompatibilityScript+BootstrapResourceRewriting.swift").read_text()
        timeout = next(line for line in bootstrap.splitlines() if "const randomFileRequestTimeoutMS =" in line)
        reachability = bootstrap[bootstrap.index("  const wallpaperHostReplyReachable ="):
                                 bootstrap.index("  window.wallpaperMediaIntegration = Object.assign(")]
        production = timeout + "\n" + reachability + rewrite.split('#"""', 1)[1].split('"""#', 1)[0]
        script = r"""
const assert = require('node:assert/strict'), vm = require('node:vm');
const sent = [], timers = new Map(), seen = [];
let token = 0, failTimer = false, failPost = false, failClear = false;
const page = {
  window: null, top: {}, hostLogger: {post() {}},
  webkit: {messageHandlers: {wallpaperHostRandomFile: {postMessage(value) {
    if (failPost) throw Error('post');
    sent.push(value);
  }}}},
  setTimeout(fn, delay) {
    if (delay !== 8000) return; // unrelated legacy setup timers
    if (failTimer) throw Error('timer');
    timers.set(token, fn);
    return token++;
  },
  clearTimeout(id) { if (failClear) throw Error('clear'); timers.delete(id); }
};
page.window = page;
const context = vm.createContext(page);
vm.runInContext(PRODUCTION, context);
const ask = page.wallpaperRequestRandomFileForProperty;
const reply = page.__myWallpaperResolveRandomFile;
const collect = value => seen.push(value);
ask('slides', collect);
assert.deepEqual(seen.splice(0), ['']);
assert.equal(sent.length, 0);
page.__myWallpaperHostFrameEndpointAck = true;
ask('slides', value => { collect(value); throw Error('author'); });
const first = sent.pop();
assert.equal(first.propertyName, 'slides');
reply(first.requestID, 'a');
reply(first.requestID, 'late');
assert.deepEqual(seen.splice(0), ['a']);
assert.equal(timers.size, 0);
ask('next', value => {
  collect(value);
  if (value === 'outer') reply(nested.requestID, 'inner');
});
const nested = sent.pop();
reply(nested.requestID, 'outer');
assert.deepEqual(seen.splice(0), ['outer']);
assert.equal(timers.size, 0);
page.top = page;
page.__myWallpaperHostFrameEndpointAck = false;
ask('expires', collect);
const overdue = sent.pop();
const timer = timers.get(token - 1); timers.delete(token - 1);
timer(); reply(overdue.requestID, 'late');
assert.deepEqual(seen.splice(0), ['']);
failPost = true;
ask('reject', collect);
failPost = false;
failTimer = true;
ask('timer', collect);
failTimer = false;
assert.deepEqual(seen.splice(0), ['', '']);
assert.equal(sent.length, 0);
assert.equal(timers.size, 0);
vm.runInContext('Date.now = () => 1; Math.random = () => 0.25', context);
ask('one', value => collect('one:' + value));
ask('two', value => collect('two:' + value));
const [one, two] = sent.splice(0);
assert.notEqual(one.requestID, two.requestID);
reply(two.requestID, 'b'); reply(one.requestID, 'a');
assert.deepEqual(seen.splice(0), ['two:b', 'one:a']);
assert.equal(timers.size, 0);
failClear = true;
ask('clear failure', collect);
reply(sent.pop().requestID, 'fresh');
timers.get(token - 1)();
assert.deepEqual(seen.splice(0), ['fresh']);
page.webkit = null;
ask('missing', value => { collect(value); throw Error('author'); });
assert.deepEqual(seen.splice(0), ['']);
"""
        result = subprocess.run(["node", "-e", script.replace("PRODUCTION", json.dumps(production))],
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unset_and_selected_directory_semantics(self):
        types = (HOST / "WebWallpaperHostTypes.swift").read_text()
        source = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+DirectorySync.swift").read_text()
        watchers = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+DirectoryWatchers.swift").read_text()
        runtime = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+RuntimeBridge.swift").read_text()
        replies = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        resource_types = source_block(types, "struct WebWallpaperResourceGrant")
        handler = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler.swift").read_text()
        resource_types += "\nenum WebWallpaperLocalSchemeHandler {\n" + source_block(handler, "class RequestCancellation") + "\n}"
        declarations = [source_block(types, "struct " + name) for name in (
            "RandomFilePool", "DirectorySyncStatus", "FetchAllDirectoryProperty",
            "FetchAllDirectoryNotification", "FetchAllDirectoryAccessNotification",
            "FetchAllDirectorySyncResult")]
        declarations += [source_block(types, "class DirectorySnapshot"), source_block(source, "struct ResourceProperties"), "var cachedResourceProperties: ResourceProperties?"]
        declarations += [source_block(types, "enum DirectoryScanState"), source_block(types, "var currentRequest:")]
        declarations += [method(runtime, name) for name in (
            "func resolveRandomFilePath(", "func refreshRandomFileSnapshots(", "func resetRandomFileSnapshots(",
            "private func scheduleRandomFileSnapshotRefresh(", "func absoluteLocalSchemeURL(")]
        declarations += [line.strip() for line in types.splitlines() if "static let directorySyncDebounceInterval:" in line]
        declarations += [method(source, signature) for signature in (
            "func currentResourceProperties(", "func invalidateFetchAllDirectorySync(", "func syncFetchAllDirectoryProperties(",
            "func computeFetchAllDirectorySyncResult(", "func applyFetchAllDirectorySyncResult(",
            "func directorySyncStatus(", "func startDirectoryWatchTimer(", "func stopDirectoryWatchTimer(",
            "func reconfigureDirectoryWatchers(")]
        declarations += ["@MainActor " + method(replies, "func directoryReplayScript(")]
        declarations += [method(watchers, signature) for signature in (
            "func stopAllDirectoryWatchers(", "func pollFetchAllDirectoryProperties(")]
        if sys.platform == "darwin":
            declarations += [source_block(types, "class DirectoryWatcher"),
                             method(watchers, "func startDirectoryWatcher("), method(watchers, "func stopDirectoryWatcher(")]
        else:
            # Linux exercises the real scheduler, file enumeration and publication,
            # not Darwin file-descriptor notification. macOS above uses real watchers.
            declarations += ["final class DirectoryWatcher {}",
                             "func startDirectoryWatcher(at path: String) { directoryWatchersByDirectory[path] = DirectoryWatcher() }",
                             "func stopDirectoryWatcher(at path: String) { directoryWatchersByDirectory[path] = nil }"]
        # Count the real enumeration boundary; product code keeps no counter.
        declarations = [value.replace("        guard let enumerator = FileManager.default.enumerator(",
                                      "        enumerationCount += 1\n        guard let enumerator = FileManager.default.enumerator(")
                        .replace("func resolveRandomFilePath(", "@MainActor func resolveRandomFilePath(")
                        for value in declarations]
        with tempfile.TemporaryDirectory(prefix="mwx-web-directory-sync-") as temporary:
            root = Path(temporary)
            (root / "Harness.swift").write_text(HARNESS.replace("// PRODUCT", "\n".join(declarations)).replace("// RESOURCE TYPES", resource_types))
            compiler = ["xcrun", "swiftc"] if sys.platform == "darwin" else ["swiftc"]
            support = HOST.parent / "Support/WebWallpaperHostSupport.swift"
            compile_result = subprocess.run([*compiler, "-parse-as-library", str(root / "Harness.swift"), str(support),
                "-o", str(root / "harness")], capture_output=True, text=True, timeout=60)
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            run = subprocess.run([str(root / "harness")], cwd=root, capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("web-directory-sync-pass", run.stdout)
