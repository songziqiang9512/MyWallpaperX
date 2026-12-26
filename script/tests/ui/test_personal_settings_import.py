"""Real schema codec, SQLite owners and recovered source/preferences import.

Only application-support URLs, preference domain and unrelated playback leaves
are replaced. Source patch/save bodies and SQLite transactions are production.
No App window, media decode, product launch or user data is used.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]


class PersonalSettingsImportTests(unittest.TestCase):
    def test_schema_eight_and_recovered_cross_owner_import(self):
        self.run_profile_harness()

    def test_video_sort_profile_bridges_live_view_and_recovers_without_overwriting_later_edits(self):
        self.run_profile_harness("video-sort")

    def test_repeated_paths_and_alias_retarget_use_each_import_snapshot(self):
        self.run_profile_harness("path-reuse")

    def test_only_declared_source_owners_write_and_equal_patches_still_acknowledge(self):
        self.run_profile_harness("source-persistence")

    def test_portable_quality_import_recovers_with_independent_before_and_target_receipts(self):
        self.run_profile_harness("quality-recovery")

    def test_explicit_reset_can_finish_before_superseded_profile_read(self):
        self.run_profile_harness("pre-journal-reset")

    def run_profile_harness(self, *arguments):
        sources = [ROOT / 'MyWallpaperX' / path for path in (
            'Models/WallpaperKeyboardShortcut.swift', 'Models/WallpaperControls.swift', 'Models/WallpaperSettings.swift',
            'Models/ScreenSaverPreferences.swift',
            'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift',
            'Models/PersonalSettingsPayload.swift', 'Models/VideoWallpaper.swift',
            'Core/LibraryCollections/WallpaperLibraryQuery.swift', 'Shell/WallpaperLibraryPresentation.swift',
            'Core/LibraryCollections/LibraryPersonalSettings.swift',
            'Core/LibraryCollections/UserCollectionsStore.swift', 'Core/LibraryCollections/UserCollectionsController.swift',
            'Modules/VideoLibrary/Core/WallpaperManager+ProfileSettings.swift',
            'Modules/VideoLibrary/Core/VideoLibraryPathLookup.swift',
            'Modules/VideoLibrary/Core/VideoLibraryIndex+Metadata.swift', 'Shared/WallpaperVideoTrackDetails.swift',
            'Modules/StaticImageLibrary/Core/SILService+PersonalSettings.swift',
            'Core/Playback/SystemMedia/SceneMediaSourcePreference.swift',
            'Core/PlaybackControl/PlaybackPerformanceProfile.swift',
            'Core/PlaybackControl/PlaybackCommandMultiplexer.swift', 'Core/PlaybackControl/PlaybackEngineControlling.swift',
            'Core/PlaybackControl/WallpaperEngineCommand.swift', 'Core/PlaybackControl/ScenePlaybackShortcut.swift',
            'Core/SteamWorkshopStorage/ScenePlaybackSource.swift',
            'Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift',
            'App/PersonalSettingsImportCoordinator.swift')]
        coordinator_path = sources.pop()
        persistence_path = ROOT / 'MyWallpaperX/Modules/VideoLibrary/Core/WallpaperManager+Persistence.swift'
        images_path = ROOT / 'MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift'
        index_path = ROOT / 'MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStore.swift'
        video_index_path = index_path.with_name('VideoLibraryIndex.swift')
        sources.append(ROOT / 'MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStartupChanges.swift')
        fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsImportHarness.swift'
        quality_fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsQualityChecks.swift'
        sort_fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsVideoSortHarness.swift'
        screen_saver_fixture_path = ROOT / 'script/tests/fixtures/playback/ScreenSaverPreferencesChecks.swift'
        source_fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsSourcePersistenceChecks.swift'
        playlist_fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsPlaylistMetadataChecks.swift'
        inputs = sources + [coordinator_path, persistence_path, images_path, index_path, video_index_path, fixture_path,
                            sort_fixture_path, quality_fixture_path, screen_saver_fixture_path, source_fixture_path, playlist_fixture_path]
        app_entry = ROOT / 'MyWallpaperX/App/MyWallpaperXApplication.swift'
        reset_fixture_path = ROOT / 'script/tests/fixtures/ui/PersonalSettingsResetChecks.swift'
        inputs.extend((app_entry, reset_fixture_path))
        identities = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
        persistence, images = persistence_path.read_text(), images_path.read_text()
        fixture = fixture_path.read_text()
        fixture = fixture.replace('// PRODUCTION_IMAGE_MODEL', declaration(images, 'struct SILWallpaper:'))
        fixture = fixture.replace('// PRODUCTION_IMAGE_SAVE', '\n'.join(declaration(images, marker) for marker in (
            '    func save()', '    func persistWallpaperMetadata(')))
        image_write = '        let data = try JSONEncoder().encode(values)'
        self.assertEqual(fixture.count(image_write), 1)
        fixture = fixture.replace(image_write, '        PersonalSettingsSourceWrites.shared.record("images")\n' + image_write)
        fixture = fixture.replace('// PRODUCTION_VIDEO_SAVE', declaration(persistence, '    func persistSettingsNow('))
        fixture += '\n' + video_index_path.read_text().replace("private(set) ", "").replace("    private ", "    ")
        index = index_path.read_text()
        index = index.replace(declaration(index, '    private init('), '''
    private init() {
        dbURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MWX_PROFILE_TEST_ROOT"]!).appendingPathComponent("video.sqlite3")
    }
''')
        video_write = '    private func saveWallpapersInternal(_ wallpapers: [VideoWallpaper]) throws {'
        self.assertEqual(index.count(video_write), 1)
        index = index.replace(video_write, video_write + '\n        PersonalSettingsSourceWrites.shared.record("video")')
        index += '''
extension WallpaperIndexStore {
    func profileQueryOnly(_ enabled: Bool) throws {
        try queue.sync { try openIfNeeded(); try exec("PRAGMA query_only=" + (enabled ? "ON" : "OFF")) }
    }
    func profileHold(entered: DispatchSemaphore, release: DispatchSemaphore) {
        queue.async { entered.signal(); release.wait() }
    }
}
'''
        with tempfile.TemporaryDirectory(prefix='mwx-personal-settings-', dir='/private/tmp') as directory:
            work = Path(directory)
            actual = work / 'Checks.swift'; actual.write_text(fixture)
            raw_coordinator = coordinator_path.read_text()
            resolve = '                normalized[path] = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path'
            self.assertEqual(raw_coordinator.count(resolve), 1)
            if arguments == ("pre-journal-reset",):
                read = "            let payload = try LibraryPersonalSettings.decode(Data(contentsOf: url))"
                self.assertEqual(raw_coordinator.count(read), 1)
                raw_coordinator = raw_coordinator.replace(
                    read, "            ResetProfileReadGate.pauseForFixture()\n" + read)
            reset_scope = reset_fixture_path.read_text()
            marker = "    // APP_RESET_BODY"
            self.assertEqual(reset_scope.count(marker), 1)
            reset_scope_path = work / 'PersonalSettingsResetChecks.swift'
            reset_scope_path.write_text(reset_scope.replace(marker,
                declaration(app_entry.read_text(), "    @MainActor private static func resetLibrary()")))
            observed = work / 'PersonalSettingsImportCoordinator.swift'
            observed.write_text('import Synchronization\n' + raw_coordinator.replace(
                resolve, '                _ = PersonalSettingsPathReads.count.wrappingAdd(1, ordering: .relaxed)\n' + resolve))
            store = work / 'WallpaperIndexStore.swift'; store.write_text(index)
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *map(str, sources), str(observed), str(store), str(actual), str(sort_fixture_path), str(screen_saver_fixture_path),
                str(source_fixture_path), str(playlist_fixture_path), str(reset_scope_path), str(quality_fixture_path),
                '-module-cache-path', str(work / 'modules'),
                '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / 'home'; home.mkdir()
            run = subprocess.run([str(binary), str(work), *arguments], capture_output=True, text=True, timeout=50,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                         MWX_PROFILE_TEST_ROOT=str(work), MWX_PROFILE_TEST_DOMAIN='MWX.Profile.' + uuid.uuid4().hex))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            if arguments == ("path-reuse",):
                checks = checks["checks"]
                self.assertGreaterEqual(len(checks), 10)
            elif arguments == ("source-persistence",):
                self.assertGreaterEqual(len(checks), 12)
            elif arguments == ("quality-recovery",):
                self.assertIn("MixedBeforeAndTargetReplayDrainsWithoutRetakingCompletedWeb", checks)
                self.assertIn("LaterIndependentQualityEditKeepsTrueJournalBytes", checks)
            elif arguments == ("pre-journal-reset",):
                self.assertEqual(len(checks), 16)
            else:
                self.assertGreaterEqual(len(checks), 25)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))
        self.assertEqual(identities, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs})


if __name__ == '__main__':
    unittest.main()
