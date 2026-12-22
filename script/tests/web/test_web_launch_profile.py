"""The launch profile consumes descriptor facts without an inspector model."""
from pathlib import Path
import json
import subprocess
import tempfile
import unittest

from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]

STORE_HARNESS = r'''
import Foundation
import CryptoKit
import Darwin
typealias CGDirectDisplayID = UInt32
enum WallpaperEngine {}
// PROFILE_DECLARATIONS
nonisolated struct SteamWorkshopDownloadRecord: Sendable {
    let id: String
    let folderURL: URL
    var projectFileURL: URL? = nil
    var entryHTMLURL: URL? = nil
    var ownEntryHTMLURL: URL? = nil
    var dependencyHostEntryHTMLURL: URL? = nil
    var resolvedWebRootURL: URL? = nil
    var dependencyHostFolderURL: URL? = nil
}
nonisolated extension SteamWorkshopDownloadRecord {
    // RECORD_ROOT_PROPERTIES
}
@MainActor final class SteamWorkshopService {
    static let shared = SteamWorkshopService()
    // EFFECTIVE_WEB_ROOT
}
@MainActor enum MyWallpaperXApplication {
    static var rootPathPreparations = 0
    // APP_ROOT_PRODUCER
}
@MainActor final class DedicatedWebWallpaperHostPlaceholderAdapter {
    static var derivations = 0
    static var surfaceRootReads = 0
    // STORE_DECLARATIONS
}
nonisolated extension WallpaperEngine {
    struct WebWallpaperLaunchRequest {
        let recordID: String?
        let rootURL: URL
        let runtimeProfile: WebRuntimeProfile
    }
}
@MainActor final class WKWebsiteDataStore {
    static let instance = WKWebsiteDataStore()
    static var identifiers = Set<UUID>()
    static var removed = Set<UUID>()
    static var fetches = 0
    static var defersCompletion = false
    static var pending: [(Set<UUID>) -> Void] = []
    static var afterOpen: (() -> Void)?
    let identifier: UUID?
    init() { identifier = nil }
    init(forIdentifier identifier: UUID) {
        self.identifier = identifier
        Self.afterOpen?()
    }
    static func `default`() -> WKWebsiteDataStore { instance }
    static func nonPersistent() -> WKWebsiteDataStore { WKWebsiteDataStore() }
    static func fetchAllDataStoreIdentifiers(_ completion: @escaping (Set<UUID>) -> Void) {
        fetches += 1
        if defersCompletion { pending.append(completion) } else { completion(identifiers) }
    }
    static func remove(forIdentifier identifier: UUID, completionHandler: (Error?) -> Void) {
        removed.insert(identifier)
        completionHandler(nil)
    }
    static func finishNext() { pending.removeFirst()(identifiers) }
    static func reset() {
        identifiers = []; removed = []; fetches = 0
        defersCompletion = false; pending = []
    }
}
// REAL_RECLAIMER
@main enum StoreHarness {
    @MainActor static func main() throws {
        typealias Adapter = DedicatedWebWallpaperHostPlaceholderAdapter
        typealias Reclaimer = WebWallpaperDataStoreReclaimer
        typealias Store = WKWebsiteDataStore
        let a = Adapter.WebPersistentDataStoreRecord(recordID: "a", rootPaths: ["/first"])
        let b = Adapter.WebPersistentDataStoreRecord(recordID: "b", rootPaths: ["/second"])
        let changed = Adapter.WebPersistentDataStoreRecord(recordID: "a", rootPaths: ["/changed"])
        func identifiers(_ record: Adapter.WebPersistentDataStoreRecord, _ screens: [UInt32]) -> Set<UUID> {
            Adapter.persistentDataStoreIdentifiers(for: record, screenIDs: screens)
        }
        func update(_ owner: Reclaimer, _ records: [Adapter.WebPersistentDataStoreRecord],
                    screens: [UInt32] = [1], removal: Set<String> = []) {
            owner.updateLiveRecords(records, screenIDs: screens, removalIntent: removal,
                activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: [])
        }
        func wait(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !condition(), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            precondition(condition(), "scheduled reclaimer deadline")
        }
        func advance() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }

        let changedIDs = identifiers(changed, [2, 3])
        let firstIDs = identifiers(a, [1])
        let liveIDs = identifiers(b, [3])
        let host = Adapter()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let first = scratch.appendingPathComponent("first")
        let second = scratch.appendingPathComponent("second")
        let link = scratch.appendingPathComponent("root-link")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        let request = WallpaperEngine.WebWallpaperLaunchRequest(recordID: "106", rootURL: link,
            runtimeProfile: .standard)
        let expected = Adapter.persistentDataStoreIdentifier(for: Adapter.workshopDataStoreIdentity(
            recordID: "106", rootPath: first.resolvingSymlinksInPath().standardizedFileURL.path,
            profileID: request.runtimeProfile.id))
        let replacement = Adapter.persistentDataStoreIdentifier(for: Adapter.workshopDataStoreIdentity(
            recordID: "106", rootPath: second.resolvingSymlinksInPath().standardizedFileURL.path,
            profileID: request.runtimeProfile.id))
        precondition(expected != replacement)
        Store.afterOpen = {
            try! FileManager.default.removeItem(at: link)
            try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
        }
        let opened = host.websiteDataStore(for: request, screenID: 3)
        Store.afterOpen = nil
        let reopened = host.websiteDataStore(for: request, screenID: 4)
        precondition(opened.store.identifier == expected && opened.identifier == expected
            && reopened.store.identifier == replacement && reopened.identifier == replacement)
        let scoped = WallpaperEngine.WebWallpaperLaunchRequest(recordID: "scoped", rootURL: second,
            runtimeProfile: .highCompatibility)
        let screenA = host.websiteDataStore(for: scoped, screenID: 3)
        let screenB = host.websiteDataStore(for: scoped, screenID: 4)
        precondition(screenA.identifier == screenA.store.identifier
                     && screenB.identifier == screenB.store.identifier && screenA.identifier != screenB.identifier)
        for policy: WallpaperEngine.WebRuntimeProfile.DataStorePolicy in [.sharedPersistent, .ephemeral] {
            let profile = WallpaperEngine.WebRuntimeProfile(id: "custom", originMode: .customScheme,
                dataStorePolicy: policy, strictLocalResourcePolicy: false)
            let value = host.websiteDataStore(for: .init(recordID: nil, rootURL: link, runtimeProfile: profile), screenID: 3)
            precondition(value.identifier == nil && value.store.identifier == nil)
            precondition((value.store === Store.instance) == (policy == .sharedPersistent))
        }
        let defaultStore = host.websiteDataStore(for: nil, screenID: 0)
        precondition(defaultStore.store === Store.instance && defaultStore.identifier == nil)
        precondition(Adapter.surfaceRootReads == 4, "one path resolution per named store, none for unscoped stores")
        print("web-surface-store-receipt-pass")
        Adapter.derivations = 0
        let owner = Reclaimer()
        update(owner, [a, b])
        for _ in 0..<50 { update(owner, [a, b]) }
        update(owner, [changed, b], screens: [2, 3])
        precondition(Adapter.derivations == 0 && Store.fetches == 0,
            "ordinary projections and root/screen changes must not hash store UUIDs")
        // The deleted record keeps the previous screen cohort; the remaining
        // live record is protected using the current one at actual reclamation.
        Store.identifiers = changedIDs.union(liveIDs).union(firstIDs)
        update(owner, [b], screens: [3], removal: ["a"])
        precondition(Adapter.derivations == 1, "only confirmed deletion expands the removed record")
        wait { Store.fetches == 1 }
        precondition(Adapter.derivations == 2 && changedIDs.isSubset(of: Store.removed)
            && Store.removed.isDisjoint(with: liveIDs),
            "latest live cohort is derived once and remains protected")

        Store.reset(); Adapter.derivations = 0
        let projection = Reclaimer()
        update(projection, [a, b])
        update(projection, []) // cache reset or incomplete projection
        advance()
        precondition(Adapter.derivations == 0 && Store.fetches == 0,
            "projection absence without removal intent cannot reclaim or hash")
        update(projection, [a, b])
        update(projection, [b], removal: ["a"])
        update(projection, [a, b]) // restore inside the grace period
        advance()
        precondition(Store.fetches == 0, "restoring a record cancels its delayed deletion")

        Store.reset()
        let usageOwner = Reclaimer()
        var usage = Reclaimer.LiveUsage(activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: [])
        var usageReads = 0
        usageOwner.liveUsageProvider = { usageReads += 1; return usage }
        update(usageOwner, [a, b])
        update(usageOwner, [b], removal: ["a"])
        // A surface started after projection must be re-read by the work item.
        usage = .init(activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: firstIDs)
        wait { usageReads > 0 }
        precondition(Store.fetches == 0, "live usage at grace-period expiry postpones deletion")
        usage = .init(activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: [])
        wait { Store.fetches == 1 }
        precondition(Store.removed == firstIDs, "a later retry re-reads released surface usage")

        Store.reset()
        let retiring = Reclaimer()
        var retiringReads = 0
        retiring.liveUsageProvider = {
            retiringReads += 1
            return .init(activeRecordIDs: ["a"], inUsePersistentDataStoreIdentifiers: [])
        }
        update(retiring, [a, b])
        update(retiring, [b], removal: ["a"])
        wait { retiringReads == Reclaimer.maxRemovalAttempts }
        precondition(Store.fetches == 0 && Store.removed.isEmpty,
            "an active record remains protected through all bounded retries")

        Store.reset(); Adapter.derivations = 0
        let restoredDuringEnumeration = Reclaimer()
        Store.defersCompletion = true
        update(restoredDuringEnumeration, [a, b])
        update(restoredDuringEnumeration, [b], removal: ["a"])
        wait { Store.pending.count == 1 }
        update(restoredDuringEnumeration, [changed, b], screens: [2, 3])
        Store.finishNext()
        precondition(Store.removed.isEmpty && Adapter.derivations == 1,
            "restoration before asynchronous enumeration completion cancels deletion without live UUID expansion")

        Store.reset(); Adapter.derivations = 0
        let newSurfaceDuringEnumeration = Reclaimer()
        var asynchronousUsage = Reclaimer.LiveUsage(activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: [])
        newSurfaceDuringEnumeration.liveUsageProvider = { asynchronousUsage }
        Store.defersCompletion = true
        update(newSurfaceDuringEnumeration, [a, b])
        update(newSurfaceDuringEnumeration, [b], removal: ["a"])
        wait { Store.pending.count == 1 }
        asynchronousUsage = .init(activeRecordIDs: ["a"], inUsePersistentDataStoreIdentifiers: firstIDs)
        Store.finishNext()
        precondition(Store.removed.isEmpty && Adapter.derivations == 1,
            "a new active surface before enumeration completion is protected by current usage")
        Store.defersCompletion = false
        asynchronousUsage = .init(activeRecordIDs: [], inUsePersistentDataStoreIdentifiers: [])
        wait { Store.fetches == 2 }
        precondition(Store.removed == firstIDs && Adapter.derivations == 2,
            "the existing retry rechecks usage and expands the current live projection only once")

        Store.reset(); Adapter.derivations = 0
        let repeatedDeletion = Reclaimer()
        Store.defersCompletion = true
        update(repeatedDeletion, [a, b])
        update(repeatedDeletion, [b], removal: ["a"])
        wait { Store.pending.count == 1 }
        update(repeatedDeletion, [changed, b], screens: [2, 3])
        update(repeatedDeletion, [b], screens: [3], removal: ["a"])
        // An old enumeration can return while the newly deleted record is
        // again absent. It must not consume the replacement's grace or sweep.
        Store.identifiers = firstIDs.union(changedIDs).union(liveIDs)
        Store.finishNext()
        precondition(Store.removed.isEmpty && Adapter.derivations == 2,
            "a superseded enumeration must not authorize either cohort's deletion")
        wait { Store.pending.count == 1 }
        Store.finishNext()
        precondition(firstIDs.union(changedIDs).isSubset(of: Store.removed)
            && Store.removed.isDisjoint(with: liveIDs) && Adapter.derivations == 3,
            "the new cohort alone can reclaim while protecting the current live store")

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("web-store-roots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let root = temporary.resolvingSymlinksInPath().standardizedFileURL
        let roots = ["a", "b", "c", "d"].map { root.appendingPathComponent($0, isDirectory: true) }
        for directory in roots {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("<html></html>".utf8).write(to: directory.appendingPathComponent("index.html"))
        }
        let aliases = ["alias-a", "other-alias-a"].map { root.appendingPathComponent($0) }
        for alias in aliases { try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: roots[0]) }
        let missing = root.appendingPathComponent("missing")
        let cases: [(String, SteamWorkshopDownloadRecord, [URL])] = [
            ("shared", .init(id: "shared", folderURL: roots[0], entryHTMLURL: roots[0].appendingPathComponent("index.html"),
                ownEntryHTMLURL: roots[0].appendingPathComponent("index.html"), resolvedWebRootURL: roots[0]), [roots[0]]),
            ("aliases", .init(id: "aliases", folderURL: aliases[1], entryHTMLURL: aliases[0].appendingPathComponent("index.html"),
                ownEntryHTMLURL: aliases[1].appendingPathComponent("index.html"), resolvedWebRootURL: aliases[0]), [roots[0]]),
            ("independent", .init(id: "independent", folderURL: roots[2], projectFileURL: roots[1].appendingPathComponent("project.json"),
                entryHTMLURL: roots[0].appendingPathComponent("index.html"), ownEntryHTMLURL: roots[1].appendingPathComponent("index.html"),
                dependencyHostEntryHTMLURL: roots[3].appendingPathComponent("index.html"), resolvedWebRootURL: roots[0],
                dependencyHostFolderURL: roots[3]), [roots[0], roots[1], roots[3], roots[2]]),
            ("missing", .init(id: "missing", folderURL: roots[2], entryHTMLURL: missing,
                ownEntryHTMLURL: missing, dependencyHostEntryHTMLURL: missing, resolvedWebRootURL: missing), [roots[2]]),
        ]
        var preparations: [String: Int] = [:]
        for (name, record, expected) in cases {
            let before = MyWallpaperXApplication.rootPathPreparations
            let actual = MyWallpaperXApplication.webPersistentDataStoreRecord(for: record)
            preparations[name] = MyWallpaperXApplication.rootPathPreparations - before
            precondition(actual.recordID == record.id && actual.rootPaths == expected.map(\.path),
                "actual root producer changed roots or order: \(name)")
        }
        print("web-store-reclaimer-pass")
        print("WEB_ROOT_PREPARATIONS " + String(data: try JSONEncoder().encode(preparations), encoding: .utf8)!)
    }
}
'''


class WebLaunchProfileTests(unittest.TestCase):
    def test_descriptor_only_profile_preserves_compatibility_policy(self):
        source = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopWebResolvedRuntimeRiskFlags.swift"
        fixture = ROOT / "script/tests/fixtures/web/WebLaunchProfileChecks.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-web-launch-profile-") as raw:
            directory = Path(raw)
            binary = directory / "check"
            compiled = subprocess.run(
                ["xcrun", "swiftc", "-parse-as-library", str(source), str(fixture),
                 "-module-cache-path", str(directory / "modules"), "-o", str(binary)],
                capture_output=True, text=True,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("web-launch-profile-pass", run.stdout)

    def test_reclaimer_expands_store_identities_only_for_real_deletion(self):
        host = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"
        types = (host / "WebWallpaperHostTypes.swift").read_text()
        surface = (host / "DedicatedWebWallpaperHostPlaceholderAdapter+Surface.swift").read_text()
        profiles = "extension WallpaperEngine {\n" + "\n".join(
            source_block(types, marker) for marker in
            ("enum WebRuntimeOriginMode", "struct WebRuntimeProfile")) + "\n}"
        markers = ("struct WebPersistentDataStoreRecord", "static let persistableWebRuntimeProfiles:",
            "static func persistentDataStoreIdentifiers(", "static func persistentDataStoreIdentifier(for identity:",
            "static func workshopDataStoreIdentity(", "static func scopedDataStoreIdentity(",
            "static func resolvedRootPath(", "func websiteDataStore(for request:")
        # The immutable profile array has no brace body; copy its exact statement.
        profile_start = surface.index(markers[1])
        profile_end = surface.index("    ]", profile_start) + len("    ]")
        declarations = "\n".join(surface[profile_start:profile_end] if marker == markers[1]
            else source_block(surface, marker) for marker in markers)
        declarations = declarations.replace("        var identifiers = Set<UUID>()",
            "        derivations += 1\n        var identifiers = Set<UUID>()", 1)
        declarations = declarations.replace(
            '        rootURL?.resolvingSymlinksInPath().standardizedFileURL.path ?? "root"',
            '        surfaceRootReads += 1\n        return rootURL?.resolvingSymlinksInPath().standardizedFileURL.path ?? "root"', 1)
        # Shorten only the existing scheduling interval; run the real deletion,
        # restoration, usage-provider and orphan logic against a fake WebKit leaf.
        reclaimer = source_block(types, "final class WebWallpaperDataStoreReclaimer")
        reclaimer = reclaimer.replace("static let removalGracePeriod: TimeInterval = 30",
                                      "static let removalGracePeriod: TimeInterval = 0.015")
        web = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core"
        record = (web / "SteamWorkshopDownloadRecord+Web.swift").read_text()
        properties = "\n".join(source_block(record, marker) for marker in (
            "var webEntryURL:", "var webHostRootURL:", "var webOwnEntryURL:", "var webDependencyHostEntryURL:"))
        effective_root = source_block((web / "SteamWorkshopService+WebProjectSupport.swift").read_text(),
                                      "nonisolated func effectiveWebRootURL(")
        producer = source_block((ROOT / "MyWallpaperX/App/MyWallpaperXApplication.swift").read_text(),
                                "private static func webPersistentDataStoreRecord(")
        producer = producer.replace("private static func", "static func", 1)
        preparation = "            let path = url.resolvingSymlinksInPath().standardizedFileURL.path"
        self.assertEqual(producer.count(preparation), 1)
        producer = producer.replace(preparation, "            rootPathPreparations += 1\n" + preparation)
        source = STORE_HARNESS.replace("// PROFILE_DECLARATIONS", profiles).replace(
            "// STORE_DECLARATIONS", declarations).replace("// REAL_RECLAIMER", "@MainActor\n" + reclaimer).replace(
            "// RECORD_ROOT_PROPERTIES", properties).replace("// EFFECTIVE_WEB_ROOT", effective_root).replace(
            "// APP_ROOT_PRODUCER", producer)
        with tempfile.TemporaryDirectory(prefix="mwx-web-store-reclaimer-") as raw:
            directory = Path(raw)
            harness = directory / "Harness.swift"; harness.write_text(source)
            binary = directory / "check"
            compiled = subprocess.run(["xcrun", "swiftc", "-parse-as-library",
                "-default-isolation", "MainActor", str(harness),
                "-module-cache-path", str(directory / "modules"), "-o", str(binary)],
                capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("web-store-reclaimer-pass", run.stdout)
            self.assertIn("web-surface-store-receipt-pass", run.stdout)
            preparations = json.loads(next(line.removeprefix("WEB_ROOT_PREPARATIONS ")
                for line in run.stdout.splitlines() if line.startswith("WEB_ROOT_PREPARATIONS ")))
            budgets = {"shared": 1, "aliases": 3, "independent": 4, "missing": 1}
            self.assertEqual(set(preparations), set(budgets))
            for name, budget in budgets.items():
                with self.subTest(name=name):
                    self.assertGreaterEqual(preparations[name], 0)
                    self.assertLessEqual(preparations[name], budget)


if __name__ == "__main__":
    unittest.main()
