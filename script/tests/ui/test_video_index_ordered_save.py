"""Exercise real SQLite transactions and the product manager's bounded save owner."""
from contextlib import closing
import hashlib
import json
import os
import shutil
import sqlite3
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import THUMBNAIL_CACHE, thumbnail_cache_key
from script.tests.ui.test_wallpaper_library_import import video_import_cache_methods


ROOT = Path(__file__).resolve().parents[3]
def prepare_asset_path_publication_sources(tree, work, cache_assets_override=None, fixture_tree=None, *, published_assets=True):
    """Same real storage assembly; optional actual Combine/cache publication mode.

    Overrides select only the source-under-test, never replace its algorithm.
    All generated files belong to the caller's explicit work directory.
    """
    tree, work = Path(tree), Path(work)
    fixture_tree = Path(fixture_tree) if fixture_tree is not None else tree
    core = tree / "MyWallpaperX/Modules/VideoLibrary/Core"
    persistence = (core / "WallpaperManager+Persistence.swift").read_text()
    manager = (tree / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text()
    store = (core / "WallpaperIndexStore.swift").read_text()
    startup = (tree / "MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStartupChanges.swift").read_text() + "\n" + (core / "VideoLibraryIndex.swift").read_text()
    fixture_path = fixture_tree / "script/tests/fixtures/library/VideoIndexOrderedSaveHarness.swift"
    failure_fixture = fixture_path.with_name("VideoIndexExplicitSaveFailureChecks.swift")
    fixture = fixture_path.read_text() + "\n" + failure_fixture.read_text() + "\n" + thumbnail_cache_key(tree)
    # Only widen access for controlled state seeding and queue observations.
    startup = startup.replace("private(set) ", "").replace("    private ", "    ")
    methods = "\n".join(declaration(persistence, signature) for signature in [
        "    func reconcileInitialVideoSelection(", "    func flushPersistentState(",
    ])
    imports = (core / "WallpaperManager+ImportProcessing.swift").read_text()
    for signature in ["    enum VideoImport", "    private struct PreparedImportEntry",
                      "    private struct ImportPreparationResult", "    private func applyPreparedImportResult(",
                      "    private func makePreparedWallpaper("]:
        methods += "\n" + declaration(imports, signature)
    methods += "\n" + video_import_cache_methods(tree)
    still_frame = tree / "MyWallpaperX/Shared/VideoStillFrame.swift"
    import_types = still_frame.read_text()
    playback = tree / "MyWallpaperX/Core/PlaybackControl"
    import_types += "\n" + (playback / "PlaybackResourceLifetime.swift").read_text()
    import_types += "\n" + (tree / "MyWallpaperX/Models/WallpaperReference.swift").read_text()
    import_types += "\n" + (tree / "MyWallpaperX/Models/WallpaperContent.swift").read_text()
    import_types += "\n" + (tree / "MyWallpaperX/Models/WallpaperSourceImportResult.swift").read_text()
    for name in ["WallpaperRuntimeSwitch.swift", "PlaybackSwitchTransaction.swift", "ImportedVideoPlaybackAdmission.swift", "ImportedVideoAutoplayGate.swift"]:
        import_types += "\n" + (playback / name).read_text()
    # Isolate the filesystem and CFPreferences leaves explicitly; HOME alone
    # does not define a macOS application's preferences domain.
    store = store.replace(declaration(store, "    private init("),
                          '    private init() { dbURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!).appendingPathComponent("index.sqlite3") }')
    # Observe transaction entry and control only the storage queue / SQLite
    # connection in the test copy. The production transaction body is intact.
    marker = "    private func saveWallpapersInternal(_ wallpapers: [VideoWallpaper]) throws {"
    if store.count(marker) != 1:
        raise AssertionError("one actual SQLite transaction entry required")
    store = store.replace("    private var db: OpaquePointer?", "    private var db: OpaquePointer?\n    private var auditSaves: [[String]] = []")
    store = store.replace(marker, marker + "\n        auditSaves.append(wallpapers.map(\\.id))")
    store = store.replace("    private var auditSaves:", "    private var auditReadRows = 0\n    private var auditSelectDenied = false\n    private var auditProgressTicks = 0\n    private var auditProgressLimit = 0\n    private var auditSaves:")
    store = store.replace("        while step == SQLITE_ROW {", "        while step == SQLITE_ROW {\n            auditReadRows += 1")
    store += r'''
extension WallpaperIndexStore {
    func holdQueueForAudit(entered: DispatchSemaphore, release: DispatchSemaphore) {
        queue.async { entered.signal(); release.wait() }
    }
    func setReadOnlyForAudit(_ enabled: Bool) throws {
        try queue.sync { try exec("PRAGMA query_only=" + (enabled ? "ON" : "OFF") + ";") }
    }
    func savedIDsForAudit() -> [[String]] { queue.sync { auditSaves } }
    func clearAudit() { queue.sync { auditSaves = [] } }
    func denySelectForAudit(_ denied: Bool) throws {
        try queue.sync {
            try openIfNeeded()
            auditSelectDenied = denied
            sqlite3_set_authorizer(db, { raw, action, _, _, _, _ in
                let store = Unmanaged<WallpaperIndexStore>.fromOpaque(raw!).takeUnretainedValue()
                return store.auditSelectDenied && action == SQLITE_SELECT ? SQLITE_DENY : SQLITE_OK
            }, Unmanaged.passUnretained(self).toOpaque())
        }
    }
    func interruptReadForAudit(after ticks: Int) {
        queue.sync {
            auditReadRows = 0; auditProgressTicks = 0; auditProgressLimit = ticks
            sqlite3_progress_handler(db, ticks == 0 ? 0 : 1, { raw in
                let store = Unmanaged<WallpaperIndexStore>.fromOpaque(raw!).takeUnretainedValue()
                store.auditProgressTicks += 1
                return store.auditProgressTicks > store.auditProgressLimit ? 1 : 0
            }, Unmanaged.passUnretained(self).toOpaque())
        }
    }
    func readRowsForAudit() -> Int { queue.sync { auditReadRows } }
}
'''
    asset_path = Path(cache_assets_override) if cache_assets_override is not None else core.parent / "Preview" / "WallpaperManager+CacheAssets.swift"
    fixture = fixture.replace(declaration(fixture, "    func normalizedPath("), declaration(manager, "    func normalizedPath("))
    if published_assets:
        start = "            let (sizes, media) = await Self.initialFileSizes(rows, startingAt: first)"
        if startup.count(start) != 1:
            raise AssertionError("one initial metadata task required")
        startup = startup.replace(start, "            defer { self?.auditInitialSizeCallbacks += 1 }\n" + start)
        fixture = fixture.replace("@MainActor final class WallpaperManager {", "@MainActor final class WallpaperManager: ObservableObject {")
        current_field = next(line for line in manager.splitlines() if "    @Published var currentWallpaper:" in line)
        fixture = fixture.replace("    var currentWallpaper: VideoWallpaper?", current_field)
        methods += "\n" + declaration(asset_path.read_text(), "    func updateWallpaperAssetPaths(")
        startup = startup.replace("    func scheduleWallpapersAutoPersist() {", "    func scheduleWallpapersAutoPersist() {\n        auditScheduleEntries += 1")
        startup = startup.replace("    var didLoad:", """    var auditScheduleEntries = 0
    var auditInitialSizeCallbacks = 0
    var didLoad:""")
    source = startup + "\n" + import_types + "\n" + fixture.replace("// PRODUCTION_METHODS", methods)
    swift = work / "Checks.swift"
    actual_store = work / "WallpaperIndexStore.swift"
    swift.write_text(source)
    actual_store.write_text(store)
    model = tree / "MyWallpaperX/Models/VideoWallpaper.swift"
    inputs = [core / name for name in (
        "WallpaperManager+Persistence.swift", "WallpaperIndexStore.swift",
        "VideoLibraryIndex.swift", "WallpaperManager+ImportProcessing.swift")]
    inputs += [tree / "MyWallpaperX/App/Playback/WallpaperManager.swift", still_frame, tree / THUMBNAIL_CACHE, core.parent / "Preview" / "WallpaperManager+CachePipeline.swift",
        core.parent / "Preview" / "WallpaperManager+StaticFramePipeline.swift",
        Path(__file__).resolve(), fixture_path, failure_fixture, model, tree / "MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStartupChanges.swift",
        tree / "MyWallpaperX/Models/WallpaperReference.swift", tree / "MyWallpaperX/Models/WallpaperContent.swift",
        tree / "MyWallpaperX/Models/WallpaperSourceImportResult.swift"]
    inputs += [playback / name for name in (
        "PlaybackResourceLifetime.swift", "WallpaperRuntimeSwitch.swift", "PlaybackSwitchTransaction.swift",
        "ImportedVideoPlaybackAdmission.swift", "ImportedVideoAutoplayGate.swift")]
    if published_assets:
        inputs.append(asset_path)
    metadata = [core / "VideoLibraryIndex+Metadata.swift", core / "VideoLibraryPathLookup.swift",
                tree / "MyWallpaperX/Shared/WallpaperVideoTrackDetails.swift"]
    inputs.extend(metadata)
    return [actual_store, model, swift, *metadata], {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}


class VideoIndexOrderedSaveTests(unittest.TestCase):
    def test_opaque_wallpaper_ids_survive_sqlite_and_process_restart(self):
        index = ROOT / "MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStore.swift"
        fixture = ROOT / "script/tests/fixtures/library/VideoOpaqueIndexChecks.swift"
        model = ROOT / "MyWallpaperX/Models/VideoWallpaper.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-video-index-opaque-", dir="/private/tmp") as folder:
            work = Path(folder)
            source = index.read_text()
            initializer = declaration(source, "    private init(")
            self.assertEqual(source.count(initializer), 1)
            source = source.replace(initializer,
                '    private init() { dbURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_VIDEO_INDEX_TEST_ROOT"]!).appendingPathComponent("index.sqlite3") }', 1)
            store = work / index.name; store.write_text(source)
            binary = work / "checks"
            build = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
                str(store), str(model), str(fixture), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            for mode in ("write", "read"):
                run = subprocess.run([str(binary), mode], env=dict(os.environ, MWX_VIDEO_INDEX_TEST_ROOT=folder),
                                     capture_output=True, text=True, timeout=20)
                self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                result = json.loads(run.stdout)
                self.assertEqual(len(result), 5 if mode == "write" else 2, run.stdout)
                for name, passed in result.items():
                    with self.subTest(mode=mode, name=name):
                        self.assertIs(passed, True, run.stdout + run.stderr)

    def test_ordered_snapshots_fallback_flush_reset_and_process_restart(self):
        with tempfile.TemporaryDirectory(prefix="mwx-video-index-", dir="/private/tmp") as directory:
            work = Path(directory)
            sources, _ = prepare_asset_path_publication_sources(ROOT, work, published_assets=False)
            actual_store, _, swift, *_ = sources
            binary = work / "checks"
            if evidence := os.environ.get("MWX_VIDEO_INDEX_EVIDENCE"):
                retained = Path(evidence)
                retained.mkdir(parents=True, exist_ok=True)
                (retained / "Checks.swift").write_bytes(swift.read_bytes())
                (retained / "WallpaperIndexStore.swift").write_bytes(actual_store.read_bytes())
            build = subprocess.run(["xcrun", "swiftc", "-parse-as-library", *map(str, sources),
                                    "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                                   capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            for modes in [["startup"], ["offline", "reconnected"], ["startup-alias"], ["bounded"], ["callbacks"], ["fallback-write", "fallback-read"],
                          ["empty-write", "empty-read"], ["bad-fallback"], ["startup-merge"],
                          ["startup-failure-write", "startup-failure-read"], ["startup-retry"],
                          ["startup-open-retry-wal"], ["startup-open-retry-rollback"],
                          ["startup-global"], ["startup-import-context"], ["startup-size"], ["startup-corrupt"], ["read-interrupt"],
                          ["first-indexed"], ["first-indexed-sql-write", "first-indexed-sql-read"],
                          ["tag-json-write", "tag-json-read"], ["wide-duration-write", "wide-duration-read"],
                          ["first-indexed-fallback-write", "first-indexed-fallback-read"],
                          ["explicit-current-recovered"], ["explicit-replacement-recovered"],
                          ["explicit-in-flight-recovered"], ["explicit-failed-clean"], ["explicit-success"],
                          ["explicit-current-locked-write", "explicit-failed-save-reboot-read"],
                          ["explicit-replacement-locked-write", "explicit-failed-save-reboot-read"],
                          ["explicit-in-flight-locked-write", "explicit-failed-save-reboot-read"]]:
                home = work / modes[0]
                home.mkdir()
                env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           MWX_VIDEO_INDEX_TEST_ROOT=str(home), MWX_VIDEO_INDEX_TEST_DOMAIN="MWX.VideoIndex.Test." + uuid.uuid4().hex)
                for mode in modes:
                    env["MWX_VIDEO_INDEX_TEST_CLEANUP"] = "1" if mode == modes[-1] else "0"
                    run = subprocess.run([str(binary), mode], env=env,
                                         capture_output=True, text=True, timeout=30)
                    self.assertEqual(run.returncode, 0, mode + "\n" + run.stdout + run.stderr)
                    if mode == "tag-json-write":
                        with closing(sqlite3.connect(home / "index.sqlite3")) as db:
                            self.assertEqual(db.execute("SELECT tags_json FROM wallpapers WHERE sort_index = 0").fetchone(), ("[]",))
                            db.execute("UPDATE wallpapers SET tags_json = 'malformed' WHERE sort_index = 1")
                            db.commit()
                    checks = json.loads(run.stdout)
                    self.assertTrue(checks)
                    print(json.dumps({"mode": mode, "checks": checks}, sort_keys=True))
                    for name, passed in checks.items():
                        with self.subTest(mode=mode, name=name):
                            self.assertTrue(passed)

    def test_actual_combine_asset_publication_and_sqlite_save(self):
        results = []
        expected = {
            "sameValue": (0, 0, 0, 0), "nilInputs": (0, 0, 0, 0),
            "changedBatch": (2, 2, 2, 1), "pendingThenNoop": (1, 1, 1, 1),
            "currentOnly": (0, 1, 0, 0), "absentRowCurrent": (0, 1, 0, 0),
            "removedBeforeCallback": (1, 0, 1, 1), "aliasFirstMatch": (1, 1, 1, 1),
            "emptyString": (1, 1, 1, 1), "initialLoad": (2, 2, 1, 1),
            "initialSizeBatch": (1, 0, 1, 1), "initialSizeCurrentRows": (1, 0, 1, 1),
            "initialSizeMetadataWins": (0, 0, 0, 0), "initialSizeRemoved": (0, 0, 0, 0),
            "initialSizeRevoked": (0, 0, 0, 0),
            "initialSizeReverseBatch": (1, 0, 1, 1), "initialSizeFirstRow": (1, 0, 1, 1),
            "initialSizeTypedPairs": (1, 0, 0, 0),
        }
        with tempfile.TemporaryDirectory(prefix="mwx-video-assets-", dir="/private/tmp") as directory:
            root = Path(directory)
            # Both configurations use identical absolute source and database paths.
            runtime = root / "runtime"
            for configuration, flags in [("debug", ["-D", "DEBUG"]),
                                          ("release", ["-O", "-whole-module-optimization"])]:
                work = root / configuration
                work.mkdir()
                sources, inputs = prepare_asset_path_publication_sources(ROOT, work)
                binary = work / "checks"
                build = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "VIDEO_INDEX_ASSET_PUBLICATION",
                    *flags, *map(str, sources), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                    capture_output=True, text=True, timeout=120)
                retained = None
                if evidence := os.environ.get("MWX_VIDEO_INDEX_EVIDENCE"):
                    retained = Path(evidence) / "asset-publication" / configuration
                    retained.mkdir(parents=True, exist_ok=True)
                    for source in sources:
                        (retained / source.name).write_bytes(source.read_bytes())
                    (retained / "inputs.json").write_text(json.dumps(inputs, indent=2) + "\n")
                    (retained / "compile.stdout").write_text(build.stdout)
                    (retained / "compile.stderr").write_text(build.stderr)
                self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
                runtime.mkdir()
                env = dict(os.environ, HOME=str(runtime), CFFIXED_USER_HOME=str(runtime),
                    MWX_VIDEO_INDEX_TEST_ROOT=str(runtime), MWX_VIDEO_INDEX_TEST_DOMAIN="MWX.VideoAssets.Test." + uuid.uuid4().hex,
                    MWX_VIDEO_INDEX_TEST_CLEANUP="1")
                run = subprocess.run([str(binary), "asset-publication"], env=env,
                    capture_output=True, text=True, timeout=30)
                if retained:
                    (retained / "runtime.stdout").write_text(run.stdout)
                    (retained / "runtime.stderr").write_text(run.stderr)
                self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                result = json.loads(run.stdout)
                self.assertEqual(set(result), {"functional", "work"})
                self.assertEqual(set(result["functional"]), set(expected))
                self.assertEqual(set(result["work"]), set(expected))
                for phase, counters in expected.items():
                    for name, passed in result["functional"][phase]["checks"].items():
                        with self.subTest(configuration=configuration, phase=phase, check=name):
                            self.assertIs(passed, True, run.stdout)
                    actual = result["work"][phase]
                    self.assertEqual(tuple(actual[key] for key in (
                        "publications", "currentPublications", "scheduleEntries", "saveEntries")), counters, phase + run.stdout)
                self.assertEqual(result["work"]["pendingThenNoop"]["retainedPendingTimer"], 1)
                self.assertEqual(inputs, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in inputs})
                results.append(result)
                print(json.dumps({"configuration": configuration, **result}, sort_keys=True))
                exit_run = subprocess.run([str(binary), "exit-index"], env=env,
                                          capture_output=True, text=True, timeout=30)
                self.assertEqual(exit_run.returncode, 0, exit_run.stdout + exit_run.stderr)
                exit_result = json.loads(exit_run.stdout)
                print(json.dumps({"configuration": configuration, "exitIndex": exit_result}, sort_keys=True))
                for name, passed in exit_result["checks"].items():
                    with self.subTest(configuration=configuration, exitCheck=name):
                        self.assertIs(passed, True)
                self.assertEqual(exit_result["writes"], {
                    "clean": 0, "debounced": 1, "afterOrdinarySave": 0, "retryFailure": 1, "reset": 1})
                # Runtime is wholly test-owned; neither user media nor standard prefs are used.
                shutil.rmtree(runtime)
        self.assertEqual(results[0], results[1])


if __name__ == "__main__":
    unittest.main()
