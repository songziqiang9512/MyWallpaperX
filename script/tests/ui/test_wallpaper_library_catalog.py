"""Index-first Combine catalog + held real file facts; UI/renderer leaves excluded."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.support.library_catalog_fixture import assemble_catalog_fixture, write_catalog_sources
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS
from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_sil_metadata_loading import sil_metadata_cancellation_members
from script.tests.steam.test_steam_library_legacy_discovery import prepare_legacy_discovery_sources

ROOT = Path(__file__).resolve().parents[3]


class WallpaperLibraryCatalogTests(unittest.TestCase):
    def test_live_sources_resource_revisions_update_failure_and_namespace(self):
        fixture, controller, paths, inputs = assemble_catalog_fixture()
        size_path = "MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryIndex.swift"
        size_source = (ROOT / size_path).read_text()
        metadata_path = "MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryIndex+Metadata.swift"
        metadata = (ROOT / metadata_path).read_text()
        image_path = "MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift"
        for path in (size_path, metadata_path, image_path, "script/tests/ui/test_wallpaper_library_catalog.py",
                     "script/tests/ui/test_sil_metadata_loading.py", "script/tests/ui/test_ui_library_algorithms.py"):
            inputs[path] = hashlib.sha256((ROOT / path).read_bytes()).hexdigest()
        sizes = "\n".join([declaration(metadata, name) for name in (
            "    nonisolated struct RowKey:", "    nonisolated struct Metadata:",
            "    @concurrent\n    nonisolated static func initialFileSizes(",
            "    nonisolated private static func fileSize(")])
        apply = declaration(size_source, "    private func applyInitialMetadata(")
        fixture = fixture.replace("// VIDEO_METADATA_RECEIPT", sizes + "\n" + apply.replace("private func", "func", 1))
        image_source = (ROOT / image_path).read_text()
        load = declaration(image_source, "    func load()")
        callback = "            DispatchQueue.main.async { [weak self, updates] in"
        self.assertEqual(load.count(callback), 1)
        load = load.replace(callback, "            catalogHeaderReady.signal()\n"
            "            precondition(catalogHeaderRelease.wait(timeout: .now() + 5) == .success)\n" + callback)
        methods = "\n".join([declaration(image_source, "    nonisolated private struct MissingImageDimensions:"),
            load, declaration(image_source, "    func invalidatePendingMetadataLoad()"),
            declaration(image_source, "    private func applyLoadedImageDimensions(")])
        methods += "\n" + sil_metadata_cancellation_members(image_source)
        fixture = fixture.replace("// IMAGE_METADATA_RECEIPT", methods)
        difference = "            var changed = previous.symmetricDifference(local)"
        self.assertEqual(controller.count(difference), 1)
        controller = controller.replace(difference, "            CatalogVisibleFilterProbe.peerDifferences += 1\n" + difference)
        for marker, counter in (("    @discardableResult func publish(", "publishEntries"),
                                ("    func install(", "installEntries")):
            method = declaration(controller, marker)
            self.assertEqual(controller.count(method), 1, marker)
            opening = method.index("{") + 1
            observed = method[:opening] + f"\n        CatalogVisibleFilterProbe.{counter} += 1" + method[opening:]
            controller = controller.replace(method, observed, 1)
        with tempfile.TemporaryDirectory(prefix="mwx-live-catalog-", dir="/private/tmp") as directory:
            work = Path(directory)
            (work / "Checks.swift").write_text(fixture)
            (work / "Controller.swift").write_text(controller)
            compiled_paths = write_catalog_sources(work, paths)
            projected = next(index for index, path in enumerate(compiled_paths) if path.endswith("VideoLibraryContentProjection.swift"))
            original = Path(compiled_paths[projected]).read_text()
            method = declaration(original, "    static func project(")
            opening = method.index("{") + 1
            observed = method[:opening] + "\n        CatalogVisibleFilterProbe.noteVideoProjection()" + method[opening:]
            projection = work / "VideoLibraryContentProjection.swift"
            projection.write_text(original.replace(method, observed, 1))
            compiled_paths[projected] = str(projection)
            pixabay = next(index for index, path in enumerate(compiled_paths) if path.endswith("PixabayLibraryContentProjection.swift"))
            pixabay_projection = Path(compiled_paths[pixabay])
            implementation = pixabay_projection.read_text()
            seam = "        guard let sourceID = download?.id ?? item?.id ?? explicitSourceID,"
            self.assertEqual(implementation.count(seam), 1)
            observed_pixabay = work / pixabay_projection.name
            observed_pixabay.write_text(implementation.replace(seam,
                '        if download != nil { CatalogFileProbe.shared.noteScan("pixabay-published-row") }\n' + seam, 1))
            compiled_paths[pixabay] = str(observed_pixabay)
            binary = work / "checks"
            build = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library",
                *compiled_paths, str(work / "Controller.swift"), str(work / "Checks.swift"),
                "-module-cache-path", str(work / "modules"), "-o", str(binary)], capture_output=True, text=True, timeout=150)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), str(work / "media")], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(work / "home"), CFFIXED_USER_HOME=str(work / "home")))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            self.assertEqual(inputs, {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in inputs})


    def test_targeted_startup_replay_replaces_warm_row_once_without_full_source_readiness(self):
        with tempfile.TemporaryDirectory(prefix="mwx-catalog-replay-", dir="/private/tmp") as directory:
            work = Path(directory)
            sources, proof = prepare_legacy_discovery_sources(ROOT, work)
            owner = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core"
            app_service = (owner / "SteamWorkshopService.swift").read_text()
            sync = (owner / "Library/SteamWorkshopService+DownloadLibrarySync.swift").read_text()
            records = (owner / "Library/SteamWorkshopService+LibraryRecords.swift").read_text()
            content = (owner / "Library/SteamWorkshopService+LibraryContent.swift").read_text()
            access = (owner / "Downloads/SteamWorkshopService+DownloadAccessors.swift").read_text()
            validation = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopService+WebValidation.swift"
            read = declaration(sync, "    nonisolated static func scanManagedDownloadSnapshots(")
            marker = "                                                matchingItemID: matchingItemID) { itemID, data in"
            self.assertEqual(read.count(marker), 1)
            read = read.replace(marker, marker + '\n            LegacyDiscoveryObservation.shared.entered("metadata-decode", directory: libraryRoot, preferred: itemID)', 1)
            members = [declaration(sync, "    func loadManagedDownloadSnapshots("),
                declaration(sync, "    func managedDownloadSnapshots() ->"),
                declaration(sync, "    private func finishInstalledLibraryScan(").replace("private func","func",1),
                declaration(sync, "    private func applyInstalledLibraryRecords("),
                declaration(app_service, "    func performStartupLibraryReloadIfNeeded("),
                declaration(content, "    func initialLibraryContentItems("),
                declaration(content, "    nonisolated private static func libraryContentReference("),
                declaration(app_service, "    func installedRecordForLaunchReplay("),
                declaration(app_service, "    func upsertInstalledDownloadRecord("),
                declaration(records, "    func installedLibraryScanContext("),
                declaration(records, "    func downloadMetadataIndexDirectoryURL("),
                declaration(content, "    func libraryContentItemForExplicitPlayback("),
                declaration(content, "    nonisolated private static func libraryContentFacts("),
                declaration(access, "    func latestDownloadRecord("), declaration(access, "    func downloadRecord(for"),
                declaration(access, "    func canLaunchDownloadRecord("), declaration(access, "    func cachedCanLaunchDownloadRecord("),
                declaration(validation.read_text(), "    nonisolated func webLaunchEntryIsValid(")]
            fields = r"""@MainActor final class SteamWorkshopService {
    var downloads: [SteamWorkshopDownloadRecord] = []
    var hasCompletedInstalledLibraryLoad = false
    var installedLibraryScanGeneration = 0
    var statusMessage = ""
    var startupReloads = 0
    private var isStartupLibraryReloadPending = true
    func reloadInstalledItems() { startupReloads += 1 }
    func saveInstalledLibrarySnapshot(_ records:[SteamWorkshopDownloadRecord], libraryRoot:URL,generation:Int) async {}
    func scheduleLibraryVersionReclamation() {}
    func libraryContentTransfers(from jobs:[SteamDownloadJob], account:String?) -> [WallpaperReference: WallpaperContentTransferState] { precondition(jobs.isEmpty); return [:] }
    func libraryContentRecords(_ rows:[SteamWorkshopDownloadRecord],account:String?) -> [SteamWorkshopDownloadRecord] { rows }
    let libraryRootURL: URL
    init(root: URL) { libraryRootURL = root }
    var steamDownloadLibraryRootURL: URL { libraryRootURL }
    var videoLibraryRootURL: URL { libraryRootURL.appendingPathComponent("Video") }
    var webLibraryRootURL: URL { libraryRootURL.appendingPathComponent("Web") }
    var sceneLibraryRootURL: URL { libraryRootURL.appendingPathComponent("Scene") }
    var browserItems: [SteamWorkshopBrowserItem] = []
    var selectedBrowserItem: SteamWorkshopBrowserItem?
""" + "\n".join(members) + "\n}"
            generated = next(path for path in sources if path.name == "InstalledRecordBuilder.swift")
            builder = generated.read_text()
            stats = "    nonisolated static func directoryTotalBytes(at directory: URL) -> Int64? {"
            self.assertEqual(builder.count(stats), 1)
            builder = builder.replace(stats, stats + '\n        LegacyDiscoveryObservation.shared.entered("DirectoryBytes", directory: directory, preferred: nil)', 1)
            scanner = declaration(sync, "    nonisolated static func scanManagedDownloadSnapshots(")
            self.assertEqual(builder.count(scanner), 1)
            builder = builder.replace(scanner, read, 1)
            self.assertEqual(builder.count("@MainActor final class SteamWorkshopService {}"), 1)
            detail = owner.parent / "UI/SteamWorkshopItemDetailSheet+Observation.swift"
            fields += r"""
@MainActor struct SizeDetail {
    let service: SteamWorkshopService
    let currentItem: SteamWorkshopBrowserItem
""" + declaration(detail.read_text(), "    var resolvedFileSizeText:") + "\n}\n"
            generated.write_text(builder.replace("@MainActor final class SteamWorkshopService {}", fields, 1))
            rating = owner / "Browse/SteamWorkshopAgeRatingSupport.swift"
            generated.write_text(generated.read_text() + "\n" + declaration(rating.read_text(), "nonisolated enum SteamWorkshopContentRatingSupport"))
            index = next(path for path in sources if path.name == "SteamWorkshopLibraryTransaction+FailedVisibility.swift")
            observed_index = work / index.name
            index_source = index.read_text()
            marker = "                visit(itemID, try readData(file, maximumBytes: 4 * 1024 * 1024))"
            self.assertEqual(index_source.count(marker), 1)
            observed_index.write_text(index_source.replace(marker,
                '                LegacyDiscoveryObservation.shared.entered("metadata-read", directory: libraryRoot, preferred: itemID)\n' + marker, 1))
            sources[sources.index(index)] = observed_index
            harness = sources[-1]
            prefix = harness.read_text().split("@main enum SteamLibraryLegacyDiscoveryChecks {", 1)[0]
            catalog_fixture = ROOT / "script/tests/fixtures/library/WallpaperLibraryCatalogHarness.swift"
            browser = declaration(catalog_fixture.read_text(), "    static func browser(")
            harness.write_text(prefix + r"""
@main struct CatalogReplayChecks {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let library = try SteamWorkshopLibraryTransaction.configuredRoot(base.appendingPathComponent("library"))
        let id = "99101", date = Date(timeIntervalSince1970: 1_700_000_000)
        let commit = SteamWorkshopLibraryCommit(version: 3, workshopId: id, jobId: "owned", attempt: 1,
            directoryName: id, manifestId: "77", contentDigest: String(repeating: "a", count: 64),
            contentType: "video", entryPath: "clip.mp4", committedAt: date,
            generation: "11111111-2222-4333-8444-555555555555")
        let folder = try SteamWorkshopLibraryTransaction.contentURL(for: commit, libraryRoot: library)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = folder.appendingPathComponent("clip.mp4")
        try Data([1, 2, 3]).write(to: clip)
        try Data(#"{"type":"video","file":"clip.mp4"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
        try JSONEncoder().encode(commit).write(to: folder.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
        var metadata = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: date, item: try browser(id), sourceVideoRelativePath: "clip.mp4",
            previewRelativePath: nil, exportedVideoURL: clip, legacyFolderURL: folder, commit: commit, firstDownloadedAt: date)
        try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(metadata), itemID: id, libraryRoot: library)
        let service = SteamWorkshopService(root: library)
        let real = SteamWorkshopService.scanBuildInstalledRecord(from: metadata, legacyDirectory: folder,
            fallbackProject: nil, fallbackIdentifier: id, managedSnapshots: [id: metadata],
            context: service.installedLibraryScanContext())!
        func cached(_ id: String) throws -> SteamWorkshopDownloadRecord {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(real)) as! [String: Any]
            object["id"] = id; object["title"] = "cached " + id
            var value = try JSONDecoder().decode(SteamWorkshopDownloadRecord.self, from: JSONSerialization.data(withJSONObject: object))
            value.isStartupSnapshot = true
            return value
        }
        service.downloads = [try cached("before"), try cached(id), try cached("after")]
        _ = LegacyDiscoveryObservation.shared.take()
        let first = service.libraryContentItemForExplicitPlayback(id: id)
        var checks = ["fresh-single-replay-works-before-whole-library-completion": first?.capabilities.contains(.play) == true
            && !service.hasCompletedInstalledLibraryLoad]
        checks["fresh-single-replay-replaces-only-its-exact-row-in-source-order"] = service.downloads.map(\.id) == ["before", id, "after"]
            && service.downloads[1].title == real.title && service.downloads[1].isStartupSnapshot == nil
            && service.downloads[0].isStartupSnapshot == true && service.downloads[2].isStartupSnapshot == true
        var subsequent = true
        for _ in 0..<3 { subsequent = service.libraryContentItemForExplicitPlayback(id: id) == first && subsequent }
        checks["subsequent-single-resolution-keeps-current-source-result"] = subsequent
        let reads = LegacyDiscoveryObservation.shared.take()
        checks["targeted-metadata-read-and-decode-occur-only-on-first-resolution"] =
            reads.filter { $0["kind"] == "metadata-read" }.count == 1
            && reads.filter { $0["kind"] == "metadata-decode" }.count == 1

        checks["before-full-scan-omits-only-display-size"] = first?.metadata.fileSizeBytes == nil
            && first?.metadata.resourceRevision == real.publishedRevision && service.downloads[1].sizeText.isEmpty
            && reads.filter { $0["kind"] == "Statistics" }.count == 1
            && reads.filter { $0["kind"] == "DirectoryBytes" }.isEmpty
        let smallOther = service.initialLibraryContentItems(from: [real], jobs: [], account: nil)[0]
        let relations=UserCollectionsSnapshot(revision:0,resetEpoch:UUID(),playlists:[],members:[],favorites:[],recent:[],aliases:[],locators:[])
        let smallestFirst = WallpaperLibraryQueryState(sort: .fileSize)
        let largestFirst = WallpaperLibraryQueryState(sort: .fileSize, ascending: false)
        let accountA=service.initialLibraryContentItems(from: [service.downloads[1]], jobs: [], account: "a")
        let accountB=service.initialLibraryContentItems(from: [service.downloads[1]], jobs: [], account: "b")
        let small = localComparator(smallOther, id: "99001", bytes: 1)
        let large = localComparator(smallOther, id: "99002", bytes: real.sizeBytes! + 1)
        let pending = accountA + [small,large]
        let before = try WallpaperLibraryQuery.project(pages:[.downloads],state:smallestFirst,catalog:.init(downloads:pending),relationships:relations)
        let descending = try WallpaperLibraryQuery.project(pages: [.downloads], state: largestFirst,
            catalog: .init(downloads: pending), relationships: relations)
        checks["size-unknown-rows-remain-playable-last-and-account-independent"] =
            accountA == accountB && before.map(\.reference.sourceID) == ["99001", "99002", id]
            && descending.map(\.reference.sourceID) == ["99002", "99001", id]
            && before.last?.capabilities.contains(.play) == true && accountA.first?.metadata.fileSizeBytes == nil
        var steamItem = try JSONSerialization.jsonObject(with: JSONEncoder().encode(real.browserItem!)) as! [String: Any]
        steamItem["fileSizeText"] = "Steam estimate"
        let advertised = try JSONDecoder().decode(SteamWorkshopBrowserItem.self, from: JSONSerialization.data(withJSONObject: steamItem))
        let inspector = SizeDetail(service: service, currentItem: advertised)
        let notDownloaded = SizeDetail(service: .init(root: library), currentItem: advertised)
        checks["pending-local-size-is-not-a-remote-estimate"] = inspector.resolvedFileSizeText == nil
            && notDownloaded.resolvedFileSizeText == "Steam estimate"
        // Failure and a stale successful generation cannot wipe the playable provisional row.
        service.installedLibraryScanGeneration += 1
        await service.finishInstalledLibraryScan(generation:0,result:.success([]),libraryRoot:library)
        await service.finishInstalledLibraryScan(generation:1,result:.failure(CocoaError(.fileReadNoPermission)),libraryRoot:library)
        checks["failed-and-stale-scan-keep-playable-provisional-record"] = service.downloads[1].sizeBytes == nil
            && service.libraryContentItemForExplicitPlayback(id:id) == first && !service.hasCompletedInstalledLibraryLoad
        service.performStartupLibraryReloadIfNeeded()
        service.performStartupLibraryReloadIfNeeded()
        let managed = try service.loadManagedDownloadSnapshots(requireComplete:false)
        let context=service.installedLibraryScanContext()
        let computed = try await Task.detached { try SteamWorkshopService.scanInstalledLibraryRecords(managed:managed,context:context) }.value
        service.installedLibraryScanGeneration += 1
        await service.finishInstalledLibraryScan(generation:2,result:.success(computed),libraryRoot:library)
        let loaded = service.libraryContentItemForExplicitPlayback(id:id)!
        let after=try WallpaperLibraryQuery.project(pages:[.downloads],state:smallestFirst,
            catalog:.init(downloads:[small,large,loaded]),relationships:relations)
        checks["exact-size-and-real-order-arrive-through-original-background-owner"] = service.hasCompletedInstalledLibraryLoad
            && service.startupReloads == 1 && loaded.metadata.fileSizeBytes == real.sizeBytes
            && inspector.resolvedFileSizeText == real.sizeText
            && service.downloads.first?.sizeText == real.sizeText
            && after.map{ $0.reference.sourceID } == ["99001",id,"99002"]
        service.downloads.removeAll()
        let late = service.libraryContentItemForExplicitPlayback(id:id)
        checks["loaded-targeted-miss-still-computes-exact-size"] = late == loaded && service.downloads.first?.sizeBytes == real.sizeBytes
        // Simulate a separate launch for the stale cache decision.
        let unloaded = SteamWorkshopService(root: library)
        unloaded.downloads = [try cached("before"), try cached(id), try cached("after")]
        metadata.commit?.removed = true
        try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(metadata), itemID: id, libraryRoot: library)
        unloaded.downloads[1] = try cached(id)
        checks["removed-pointer-cannot-borrow-warm-row-or-leftover-file"] = unloaded.libraryContentItemForExplicitPlayback(id: id) == nil
            && FileManager.default.fileExists(atPath: clip.path) && unloaded.downloads[1].isStartupSnapshot == true
        let index = library.appendingPathComponent(SteamWorkshopLibraryTransaction.metadataName).appendingPathComponent(id + ".json")
        try Data("broken metadata".utf8).write(to: index)
        checks["corrupt-targeted-metadata-cannot-fall-back-to-warm-row"] = unloaded.libraryContentItemForExplicitPlayback(id: id) == nil
            && !unloaded.hasCompletedInstalledLibraryLoad
        func publish(_ id: String, type: String = "web", dependency: String? = nil,
                     withEntry: Bool = false, removed: Bool = false) throws -> SteamWorkshopDownloadMetadataSnapshot {
            var commit = SteamWorkshopLibraryCommit(version: 3, workshopId: id, jobId: "owned-" + id, attempt: 1,
                directoryName: id, manifestId: "77", contentDigest: String(repeating: "a", count: 64),
                contentType: type, entryPath: type == "web" && withEntry ? "index.html" : nil, committedAt: date,
                generation: "11111111-2222-4333-8444-555555555555")
            let folder = try SteamWorkshopLibraryTransaction.contentURL(for: commit, libraryRoot: library)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var project = ["type":"web"]
            if let dependency { project["dependency"] = dependency }
            if withEntry {
                project["file"] = "index.html"
                try Data("owned HTML".utf8).write(to: folder.appendingPathComponent("index.html"))
            }
            try JSONEncoder().encode(project).write(to: folder.appendingPathComponent("project.json"))
            try JSONEncoder().encode(commit).write(to: folder.appendingPathComponent(SteamWorkshopLibraryTransaction.ownershipMarkerName))
            commit.removed = removed
            let snapshot = SteamWorkshopDownloadMetadataSnapshot(fetchedAt: date, item: try browser(id),
                sourceVideoRelativePath: nil, previewRelativePath: nil, exportedVideoURL: nil,
                legacyFolderURL: folder, commit: commit, firstDownloadedAt: date)
            try SteamWorkshopLibraryTransaction.publish(metadata: JSONEncoder().encode(snapshot), itemID: id, libraryRoot: library)
            return snapshot
        }
        _ = try publish("99031", type: "unknown", withEntry: true) // Managed Other is outside legacy Web/Scene dirs.
        _ = try publish("99032", dependency: "99031")
        _ = try publish("99033", dependency: "99032")
        _ = try publish("99034", dependency: "99035", withEntry: true)
        _ = try publish("99036", dependency: "99035")
        _ = try publish("99037", dependency: "99038")
        _ = try publish("99038", dependency: "99037")
        _ = try publish("99039", type: "unknown", withEntry: true, removed: true)
        _ = try publish("99040", dependency: "99039")
        _ = try publish("99041", dependency: "99042")
        _ = try publish("99043", dependency: "../../outside")
        // A real 24-hop chain must be followed without reading unrelated entries.
        for link in 99051...99074 { _ = try publish(String(link), dependency: String(link - 1)) }
        _ = try publish("99050", dependency: "99031")
        _ = try publish("99044", type: "unknown", withEntry: true)
        _ = try publish("99045", dependency: "99044")
        _ = try publish("99044", type: "scene", withEntry: true) // Re-publish without removing the old Other files.
        for legacyID in ["99039", "99042"] {
            let legacy = library.appendingPathComponent("Web/" + legacyID, isDirectory: true)
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
            try Data("legacy".utf8).write(to: legacy.appendingPathComponent("index.html"))
        }
        let complete = try service.loadManagedDownloadSnapshots(requireComplete: false)
        let all = try SteamWorkshopService.scanInstalledLibraryRecords(managed: complete, context: service.installedLibraryScanContext())
        func replay(_ shell: String, reads: [String], resolution: String?) throws -> Bool {
            let cold = SteamWorkshopService(root: library)
            cold.downloads = [try cached(shell)]
            _ = LegacyDiscoveryObservation.shared.take()
            let result = cold.libraryContentItemForExplicitPlayback(id: shell)
            let observed = LegacyDiscoveryObservation.shared.take()
            let read = observed.filter { $0["kind"] == "metadata-read" }.compactMap { $0["preferred"] }
            let decode = observed.filter { $0["kind"] == "metadata-decode" }.compactMap { $0["preferred"] }
            let local = cold.downloads[0].entryHTMLURL?.path
            let disk = all.first { $0.id == shell }?.entryHTMLURL?.path
            func canonical(_ path: String) -> String {
                URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            }
            return read == reads && decode == reads && !cold.hasCompletedInstalledLibraryLoad
                && (result?.capabilities.contains(.play) ?? false) == (resolution != nil)
                && local.map(canonical) == resolution.map { canonical(library.appendingPathComponent($0).path) }
                && disk.map(canonical) == local.map(canonical)
        }
        checks["cold-shell-reads-managed-host-outside-type-roots"] = try replay("99032", reads: ["99032","99031"], resolution: "Other/99031/index.html")
        checks["cold-shell-reads-current-managed-host-not-stale-other"] = try replay("99045", reads: ["99045","99044"], resolution: "Scene/99044/index.html")
        checks["cold-shell-resolves-transitive-host"] = try replay("99033", reads: ["99033","99032","99031"], resolution: "Other/99031/index.html")
        checks["cold-shell-keeps-own-html-with-missing-host"] = try replay("99034", reads: ["99034"], resolution: "Web/99034/index.html")
        checks["cold-shell-does-not-invent-missing-host"] = try replay("99036", reads: ["99036"], resolution: nil)
        checks["cold-shell-cycle-is-bounded"] = try replay("99037", reads: ["99037","99038"], resolution: nil)
        checks["cold-shell-cannot-borrow-alias-from-removed-host"] = try replay("99040", reads: ["99040","99039"], resolution: nil)
        checks["cold-shell-retains-legacy-host-fallback"] = try replay("99041", reads: ["99041"], resolution: "Web/99042/index.html")
        checks["cold-shell-refuses-escaping-dependency"] = try replay("99043", reads: ["99043"], resolution: nil)
        checks["cold-shell-walks-only-the-long-declared-chain"] = try replay("99074",
            reads: (99050...99074).reversed().map(String.init) + ["99031"], resolution: "Other/99031/index.html")
        print(String(decoding: try JSONEncoder().encode(checks), as: UTF8.self))
    }
    static func localComparator(_ item: WallpaperContentItem,id:String,bytes:Int64) -> WallpaperContentItem {
        let reference=WallpaperReference(provider:.steamWorkshop,sourceID:id)
        var metadata=item.metadata;metadata.fileSizeBytes=bytes
        return .init(reference:reference,providerReference:reference,locator:item.locator,title:item.title,kind:item.kind,
            publishedAvailability:item.publishedAvailability,capabilities:item.capabilities,metadata:metadata,
            acquisition:.idle,update:.idle,aliases:[])
    }
""" + browser + "\n}\n")
            extra = [ROOT / "MyWallpaperX" / path for path in (
                "Models/WallpaperReference.swift", "Models/WallpaperContent.swift", "Models/WallpaperLibraryPage.swift",
                "Core/LibraryCollections/WallpaperLibraryQuery.swift",
                "Modules/SteamWorkshop/Core/Library/SteamWorkshopLibraryContentProjection.swift")]
            watched = [owner / name for name in ("SteamWorkshopService.swift", "Library/SteamWorkshopService+DownloadLibrarySync.swift",
                "Library/SteamWorkshopService+LibraryRecords.swift", "Library/SteamWorkshopService+LibraryContent.swift", "Downloads/SteamWorkshopService+DownloadAccessors.swift")]
            watched += [validation, rating, detail, catalog_fixture, Path(__file__), *extra]
            inputs = dict(proof["inputs"])
            inputs.update({str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in watched})
            binary = work / "replay-checks"
            build = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library",
                *map(str, [*sources, *extra]), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=150)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), str(work / "media")], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(work / "home"), CFFIXED_USER_HOME=str(work / "home")))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertEqual(len(checks), 22)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            self.assertEqual(inputs, {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in inputs})


if __name__ == "__main__":
    unittest.main()
