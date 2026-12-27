"""App bindings with real relationship/query/sequence values and controlled endpoints."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS
from script.tests.ui.test_wallpaper_library_query import instrument_catalog_preparations

ROOT = Path(__file__).resolve().parents[3]


class WallpaperLibraryWorkspaceTests(unittest.TestCase):
    def test_app_bindings_capture_sources_and_commit_metadata_without_owning_playback(self):
        paths = ["MyWallpaperX/Models/WallpaperReference.swift", "MyWallpaperX/Models/WallpaperContent.swift",
                 "MyWallpaperX/Models/WallpaperLibraryPage.swift",
                 "MyWallpaperX/Core/LibraryCollections/UserCollectionsStore.swift",
                 "MyWallpaperX/Core/LibraryCollections/UserCollectionsController.swift",
                 "MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift",
                 "MyWallpaperX/Core/PlaybackControl/WallpaperRuntimeSwitch.swift",
                 "MyWallpaperX/Core/PlaybackControl/PlaybackSwitchTransaction.swift",
                 "MyWallpaperX/Core/PlaybackControl/WallpaperPlaybackSequence.swift",
                 "MyWallpaperX/Core/PlaybackControl/WallpaperRotationDeadline.swift",
                 "MyWallpaperX/Shell/WallpaperLibraryPresentation.swift",
                 "MyWallpaperX/Core/OnlineImages/OnlineImageModels.swift",
                 "MyWallpaperX/Core/OnlineImages/OnlineImageContentProjection.swift",
                 "script/tests/fixtures/library/OnlineImageLibraryAppStub.swift",
                 "MyWallpaperX/Shared/UI/WallpaperInterfaceSettings.swift",
                 "MyWallpaperX/App/Library/WallpaperLibraryWorkspace.swift",
                 "script/tests/fixtures/ui/WallpaperLibraryWorkspaceHarness.swift"]
        extra = ["MyWallpaperX/Core/LibraryCollections/LibraryCollectionsStartupAdmission.swift",
                 "MyWallpaperX/App/Playback/WallpaperManager+PlaybackControl.swift",
                 "MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift",
                 "script/tests/fixtures/ui/WallpaperLibraryRotationSourceChecks.swift",
                 "MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift",
                 "script/tests/ui/test_wallpaper_library_query.py",
                 "MyWallpaperX/Modules/VideoLibrary/Core/WallpaperLibrarySupport.swift"]
        hashes = {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in paths + extra}
        fixture = (ROOT / paths[-1]).read_text().replace("// STARTUP_OUTCOME", declaration((ROOT / extra[0]).read_text(), "nonisolated enum LibraryCollectionsStartupOutcome:"))
        navigation, settings = (ROOT / extra[1]).read_text(), (ROOT / extra[2]).read_text()
        advance_signature = '    @discardableResult\n    func advanceLibraryPlayback('
        self.assertEqual(navigation.count(advance_signature), 1)
        rotation = '\n'.join(declaration(navigation, signature) for signature in (
            '    var librarySequenceMode:', advance_signature, '    func navigateLibraryPlayback('))
        fixture += '\n' + declaration((ROOT / extra[6]).read_text(), 'enum ManualNavigationDirection {')
        rotation += '\n' + '\n'.join(declaration(settings, signature) for signature in (
            '    var libraryRotationInterval:', '    var libraryRotationEligible:',
            '    func stopAutoSwitchTimer(', '    func refreshAutoSwitchTimerIfNeeded('))
        for marker in ('let timer = Timer(timeInterval:', 'RunLoop.main.add(timer, forMode: .common)'):
            self.assertEqual(rotation.count(marker), 1, marker)
        self.assertEqual(fixture.count('// ACTUAL_SOURCE_ROTATION'), 1)
        rotation = rotation.replace('let timer = Timer(timeInterval:', 'let timer = WorkspaceRotationTimer(timeInterval:')
        rotation = rotation.replace('RunLoop.main.add(timer, forMode: .common)', 'WorkspaceRotationTimer.add(timer)')
        rotation = rotation.replace('CACurrentMediaTime()', 'WorkspaceRotationClock.now')
        fixture = fixture.replace('// ACTUAL_SOURCE_ROTATION', rotation)
        fixture += '\n' + (ROOT / extra[3]).read_text()
        fixture = fixture.replace("// IMPORT_GATE", declaration((ROOT / extra[4]).read_text(), "final class ImportedVideoAutoplayGate:"))
        with tempfile.TemporaryDirectory(prefix="mwx-library-workspace-", dir="/private/tmp") as directory:
            work = Path(directory)
            for path in paths[:-1]:
                if path == "MyWallpaperX/App/Library/WallpaperLibraryWorkspace.swift":
                    source = (ROOT / path).read_text()
                    refresh = "    private func refreshPlaybackAvailability()"
                    self.assertEqual(source.count(refresh), 1)
                    source = source.replace(refresh, refresh.replace("private ", ""), 1)
                    marker = "        Task { @MainActor [weak self, weak collections] in"
                    self.assertEqual(source.count(marker), 1, marker)
                    source = source.replace(marker, marker + "\n            defer { WorkspaceBackingProbe.completed += 1 }", 1)
                    start = "                let entries: [WallpaperPlaybackSequence.Entry] = try WallpaperLibraryQuery.project("
                    self.assertEqual(source.count(start), 1)
                    preparation_probe = (
                        "\n                let preparationsBefore = WallpaperLibraryQuery.fullResolverInitializations\n"
                        '                defer { FileHandle.standardError.write(Data("CATALOG PREPARATIONS global 3 '
                        '\\(WallpaperLibraryQuery.fullResolverInitializations - preparationsBefore)\\n".utf8)) }'
                    )
                    source = source.replace(start, preparation_probe + "\n" + start, 1)
                    (work / Path(path).name).write_text(source)
                elif path == "MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift":
                    source = instrument_catalog_preparations((ROOT / path).read_text())
                    marker = "            try self.init(aliases: relationships.aliases)"
                    self.assertEqual(source.count(marker), 1, marker)
                    source = source.replace(marker, "            WorkspaceIdentityQueryProbe.catalogInitializations += 1\n" + marker, 1)
                    (work / Path(path).name).write_text(source)
                else:
                    shutil.copy2(ROOT / path, work / Path(path).name)
            (work / "Checks.swift").write_text(fixture)
            binary = work / "checks"
            build = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library",
                *[str(work / Path(p).name) for p in paths[:-1]], str(work / "Checks.swift"),
                "-module-cache-path", str(work / "modules"), "-o", str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), str(work / "relationships.sqlite3")], capture_output=True, text=True, timeout=45)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for name, passed in checks.items():
                self.assertIs(passed, True, name + "\n" + run.stdout + "\n" + run.stderr)
            print(json.dumps(checks, sort_keys=True))
            preparations = [line.removeprefix('CATALOG PREPARATIONS ').split()
                for line in run.stderr.splitlines() if line.startswith('CATALOG PREPARATIONS ')]
            self.assertTrue(any(scope == 'global' for scope, _, _ in preparations), run.stderr)
            self.assertTrue(any(scope == 'global-not-ready' for scope, _, _ in preparations), run.stderr)
            refresh_costs = {name: int(count) for line in run.stderr.splitlines()
                if line.startswith('AVAILABILITY PREPARATIONS ')
                for name, count in [line.removeprefix('AVAILABILITY PREPARATIONS ').split()]}
            self.assertEqual(refresh_costs, {'shared': 1, 'distinct': 2, 'reentered': 2, 'readiness': 1, 'alias': 1, 'bad-alias': 2}, run.stderr)
            edit_costs = {name: int(count) for line in run.stderr.splitlines()
                if line.startswith('MEMBER EDIT PREPARATIONS ')
                for name, count in [line.removeprefix('MEMBER EDIT PREPARATIONS ').split()]}
            self.assertEqual(edit_costs, {'single': 1, 'shared': 1, 'different-query': 2,
                'different-page': 1, 'search': 2, 'locale-name': 2, 'changed-catalog': 2,
                'alias': 1, 'bad-alias': 2, 'deleted': 0}, run.stderr)
            print(json.dumps({'memberEditPreparations': edit_costs}, sort_keys=True))
            print(json.dumps({'catalogPreparations': preparations}, sort_keys=True))
            for scope, pages, count in preparations:
                with self.subTest(scope=scope, pages=pages):
                    self.assertGreaterEqual(int(count), 0)
                    self.assertLessEqual(int(count), 0 if scope == 'global-not-ready' else 1)
        self.assertEqual(hashes, {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in paths + extra})


if __name__ == "__main__":
    unittest.main()
