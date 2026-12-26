"""Actual download click -> typed submission -> async import -> original Video ticket."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid

from script.tests.ui.test_imported_video_autoplay_gate import GATE_SOURCES, MANAGER, product_harness
from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS, thumbnail_cache_key
from script.tests.ui.test_wallpaper_library_import import video_import_cache_methods
from script.tests.steam.test_steam_library_transaction import SOURCES as STEAM_TRANSACTION_SOURCES

ROOT = Path(__file__).resolve().parents[3]


class ImportedVideoAdmissionTests(unittest.TestCase):
    def test_admission_async_import_stop_failure_and_new_intents(self):
        source = product_harness().replace('struct VideoWallpaper {let path:String;var id:String{path}}', '')
        source = source.replace('import Foundation', 'import AppKit\nimport QuartzCore\nimport CryptoKit\nimport UniformTypeIdentifiers\nimport Foundation', 1)
        source = source.replace('var autoSwitchEnabled=true,randomInterval=', 'var volume: Double = 100\n        var autoSwitchEnabled=true,randomInterval=')
        normalized = declaration((ROOT / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text(), '    func normalizedPath(')
        source = source.replace('func normalizedPath(_ path:String)->String{path}', normalized.strip(), 1)
        fields = '''
    var wallpaperIndexSaveEpoch: UInt64 = 0
    var libraryBackingPublished: ((WallpaperContentBackingPublication) -> Void)?
    var backingPublications: [WallpaperContentBackingPublication] = []
    let importPreparationQueue = DispatchQueue(label: "mwx.admission.test-import")
    let thumbnailCacheDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent("thumbnails")
    let staticFrameCacheDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent("static-frames")
    var recentRequests = 0, historyRequests = 0, unexpectedMissingFallbacks = 0
    var timerRefreshAudit = 0
    var importedAssetRequests: [URL] = []
'''
        marker = '@MainActor final class WallpaperManager: ObservableObject {'
        self.assertEqual(source.count(marker), 1)
        source = source.replace(marker, marker.removeprefix('@MainActor ') + fields)
        # Observe refresh calls in the test copy, retaining the actual policy body.
        refresh = "func refreshAutoSwitchTimerIfNeeded() {"
        self.assertEqual(source.count(refresh), 1)
        source = source.replace(refresh, refresh + "\n        timerRefreshAudit += 1")
        imports = (MANAGER / 'WallpaperManager+ImportProcessing.swift').read_text()
        application = (MANAGER / 'WallpaperManager+WallpaperApplication.swift').read_text()
        methods = '\n'.join(declaration(imports, sig) for sig in [
            '    enum VideoImport', '    private enum ImportSourceValidationResult',
            '    private struct PreparedImportEntry', '    private struct ImportPreparationResult',
            '    func submitImportedVideo(', '    func processImportedVideos(', '    private func prepareImportEntries(',
            '    private func applyPreparedImportResult(',
            '    private func makePreparedWallpaper(',
            '    private func validateImportSourceURL(',
        ])
        methods += '\n' + declaration((MANAGER / 'VideoLibraryIndex.swift').read_text(), '    func append(')
        methods += '\n' + declaration(application, '    func setAsWallpaper(')
        persistence = (MANAGER / 'WallpaperManager+Persistence.swift').read_text()
        methods += '\n' + declaration(persistence, '    func saveCodableValue<')
        methods += '\n' + declaration(persistence, '    private func encode<')
        pixabay = (ROOT / 'MyWallpaperX/Modules/Pixabay/Core/PixabayService.swift').read_text()
        online_methods = '\n'.join(declaration(pixabay, sig) for sig in [
            'func downloadAndSet(', '    @discardableResult\n    private func postReadyToPlay(',
            '    @discardableResult\n    func setLocalFileAsWallpaper(',
            'private func existingDownloadedURL(', 'private func publishDownloadedContent(',
        ])
        support = (ROOT / 'script/tests/fixtures/library/ImportedVideoAdmissionSupport.swift').read_text()
        support = support.replace('// IMPORT_AND_APPLY_METHODS', methods).replace('// ONLINE_METHODS', online_methods)
        support = support.replace('// IMPORT_CACHE_METHODS', video_import_cache_methods(ROOT))
        steam = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core'
        records = (steam / 'SteamWorkshopModels.swift').read_text()
        models = '\n'.join(declaration(records, signature) for signature in (
            'nonisolated enum SteamWorkshopDownloadContentType:', 'nonisolated enum SteamWorkshopPreviewAssetKind:',
            'nonisolated struct SteamWorkshopDetailField:', 'nonisolated struct SteamWorkshopBrowserItem:',
            'nonisolated struct SteamWorkshopDownloadRecord:',
        ))
        dependency_status = steam.parent / 'Web/Core/SteamWorkshopWebValidationModels.swift'
        models += '\n' + declaration(dependency_status.read_text(), 'nonisolated enum SteamWorkshopWebDependencyStatus:')
        source += '\n' + models
        steam_playback = (steam / 'SteamWorkshopService+Playback.swift').read_text()
        reclamation = (steam / 'Library/SteamWorkshopService+LibraryReclamation.swift').read_text()
        steam_methods = '\n'.join([declaration(steam_playback, '    func setAsWallpaper('),
                                    declaration(reclamation, '    func libraryVersionLifetime(')])
        support = support.replace('// WORKSHOP_METHODS', steam_methods)
        app = (ROOT / 'MyWallpaperX/App/MyWallpaperXApplication.swift').read_text()
        submit = declaration(app, '            func videoImport(from source:')
        support = support.replace('// WORKSHOP_SUBMISSION', submit + '\n        submitImportedVideo = videoImport(from: .steamWorkshop)')
        program = (ROOT / 'script/tests/fixtures/library/ImportedVideoAdmissionHarness.swift').read_text()
        program += '\n' + thumbnail_cache_key(ROOT)
        with tempfile.TemporaryDirectory(prefix='mwx-import-admission-', dir='/private/tmp') as temporary:
            work = Path(temporary)
            harness = work / 'Checks.swift'
            harness.write_text(source + '\n' + support + '\n' + program)
            originals = [*dict.fromkeys([*GATE_SOURCES, *STEAM_TRANSACTION_SOURCES]),
                         MANAGER / 'VideoLibraryPathLookup.swift',
                         ROOT / 'MyWallpaperX/Modules/Pixabay/Core/PixabayDownloadedContent.swift',
                         ROOT / 'MyWallpaperX/Shared/WallpaperVideoTrackDetails.swift',
                         ROOT / 'MyWallpaperX/Shared/VideoStillFrame.swift',
                         ROOT / 'MyWallpaperX/Models/VideoWallpaper.swift', ROOT / 'MyWallpaperX/Models/WallpaperSourceImportResult.swift',
                         ROOT / 'MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStartupChanges.swift']
            copied = []
            for original in originals:
                target = work / original.name
                target.write_bytes(original.read_bytes())
                copied.append(str(target))
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *copied, str(harness), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / 'home'
            home.mkdir()
            run = subprocess.run([str(binary), str(home)], capture_output=True, text=True, timeout=30,
                                 env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                                          MWX_IMPORT_ADMISSION_DOMAIN="MWX.ImportAdmission." + uuid.uuid4().hex))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 9)
            self.assertTrue({
                'actualCacheLookupReachesImportedAndPreparedWallpaper',
                'uncachedLatestSourceDoesNotBorrowPreviousAssetPaths',
                'unwiredSteamCannotEnqueueOrRetainAFile',
                'steamOwnsExactVersionWithoutStartingSecondIntent',
                'steamVersionIsStillPinnedAfterStopWhileImportWorkerWaits',
                'steamStopKeepsBackingAndReleasesVersionAfterIndexAdopts',
                'steamRetiredVersionCannotGrantNewImport',
                'healthySteamRetryReusesCapturedTicketAndOriginalLocalFile',
            }.issubset(checks), checks)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))


if __name__ == '__main__':
    unittest.main()
