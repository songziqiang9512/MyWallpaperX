"""Actual source workers/receipt publishers and App mixed-import consumer.

Cache-key/path queries, preparation, file validation, source model commits and
relationship SQLite are real; thumbnail work and runtime presentation are controlled.
No product App, window, renderer, user media or global service is created.
"""
import hashlib
import json
import os
import re
import shutil
import sys
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_sil_metadata_loading import sil_metadata_cancellation_members
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS, THUMBNAIL_CACHE, thumbnail_cache_key

ROOT = Path(__file__).resolve().parents[3]


def video_import_cache_methods(tree=ROOT):
    """The cache slot and version queries used by the original importer."""
    core = Path(tree) / 'MyWallpaperX/Modules/VideoLibrary/Core'
    cache = (core.parent / "Preview" / 'WallpaperManager+CachePipeline.swift').read_text()
    static = (core.parent / "Preview" / 'WallpaperManager+StaticFramePipeline.swift').read_text()
    return '\n'.join(declaration(cache, marker) for marker in (
        '    func cacheKey(', '    func thumbnailCacheSlot(',
        '    func thumbnailOutputURL(forKey key: String, revision:',
        '    func existingThumbnailPath(forKey key:'
    )) + '\n' + '\n'.join(declaration(static, marker) for marker in (
        '    func staticFrameCacheSlot(', '    func existingStaticFramePath(forKey key:'
    ))



def actual_import_fixture(tree=ROOT, import_processing_override=None, fixture_tree=None, *, observe_request_work=False,
                          sil_service_override=None, observe_image_work=False):
    """Shared unchanged source workers and controlled non-importer leaves."""
    tree = Path(tree)
    fixture_tree = Path(fixture_tree) if fixture_tree is not None else tree
    paths = ['MyWallpaperX/' + p for p in (
        'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/VideoWallpaper.swift',
        'Models/WallpaperLibraryPage.swift', 'Models/WallpaperSourceImportResult.swift', 'Shared/VideoStillFrame.swift',
        'Core/LibraryCollections/WallpaperLibraryQuery.swift', 'Core/LibraryCollections/UserCollectionsStore.swift',
        'Core/LibraryCollections/UserCollectionsController.swift', 'Core/PlaybackControl/PlaybackResourceLifetime.swift',
        'Core/PlaybackControl/WallpaperRuntimeSwitch.swift', 'Core/PlaybackControl/PlaybackSwitchTransaction.swift',
        'Core/PlaybackControl/WallpaperPlaybackSequence.swift',
        'Core/PlaybackControl/ImportedVideoPlaybackAdmission.swift', 'Core/PlaybackControl/ImportedVideoAutoplayGate.swift',
        'App/Library/WallpaperLibraryImportCoordinator.swift',
        'Modules/VideoLibrary/Core/VideoLibraryLocalFiles.swift', 'Modules/VideoLibrary/Core/VideoLibraryPathLookup.swift',
        'Modules/StaticImageLibrary/Core/SILService+LibraryContent.swift',
        'Modules/VideoLibrary/Core/VideoLibraryContentProjection.swift',
        'Modules/StaticImageLibrary/Core/StaticImageLibraryContentProjection.swift')]
    core = tree / 'MyWallpaperX/Modules/VideoLibrary/Core'
    video_path = Path(import_processing_override) if import_processing_override is not None else core / 'WallpaperManager+ImportProcessing.swift'
    image_path = Path(sil_service_override) if sil_service_override is not None else tree / 'MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift'
    fixture_path = fixture_tree / 'script/tests/fixtures/ui/WallpaperLibraryImportHarness.swift'
    manager_path = tree / "MyWallpaperX/App/Playback/WallpaperManager.swift"
    preview = core.parent / 'Preview'
    cache_path = preview / 'WallpaperManager+CachePipeline.swift'
    static_path = preview / 'WallpaperManager+StaticFramePipeline.swift'
    inputs = [tree / p for p in paths] + [Path(__file__).resolve(),
        ROOT / "script/tests/ui/test_sil_metadata_loading.py", video_path, image_path,
        fixture_path, manager_path, cache_path, static_path, tree / THUMBNAIL_CACHE, core / 'VideoLibraryIndex.swift']
    video, image = video_path.read_text(), image_path.read_text()
    fixture = thumbnail_cache_key(tree) + '\n' + fixture_path.read_text()
    image_model = declaration(image, 'struct SILWallpaper:')
    if observe_image_work:
        initializer = declaration(image_model, '    init(path:')
        observed = initializer.replace('{', '{\n        ImageWorkProbe.shared.record("metadataInitializations")', 1)
        observed = observed.replace('FileManager.default.attributesOfItem(atPath: path)',
            'ImageWorkProbe.shared.attributesOfItem(atPath: path)')
        observed = observed.replace('CGImageSourceCreateWithURL(', 'ImageWorkProbe.shared.imageSource(')
        observed = observed.replace('        self.addedAt = Date()', '        self.addedAt = Date()\n'
            '        ImageWorkProbe.shared.model(id: id, path: path, addedAt: addedAt, width: pixelWidth, height: pixelHeight)')
        image_model = image_model.replace(initializer, observed)
    fixture = fixture.replace('// PRODUCTION_IMAGE_MODEL', image_model)
    fixture = fixture.replace('final class SILService {', 'final class SILService: ObservableObject {')
    image_field = next(line for line in image.splitlines() if '    @Published var wallpapers:' in line)
    fixture = fixture.replace('    var wallpapers: [SILWallpaper] = []', image_field)
    image_methods = '\n'.join(declaration(image, marker) for marker in (
        '    static var allowedUTTypes:', '    static func isSupportedImage(', '    func importImages(',
        '    private func finishImport(', '    private static func normalizedPath(',
        '    func persistWallpaperMetadata(', '    func invalidatePendingMetadataLoad(',
))
    image_methods += "\n" + sil_metadata_cancellation_members(image)
    # Hold the original worker before enumeration, not a replacement
    # importer/metadata result, to exercise its actual reset generation.
    worker = 'DispatchQueue.global(qos: .userInitiated).async { [weak self] in'
    if image_methods.count(worker) != 1: raise AssertionError("Image worker injection must be unique")
    image_methods = image_methods.replace(worker, worker + '\n            ImageImportProbe.shared.waitIfHeld()')
    dispatch = '            DispatchQueue.main.async { [weak self] in'
    if image_methods.count(dispatch) != 1: raise AssertionError("One actual image commit dispatch required")
    image_methods = image_methods.replace(dispatch, '            ImageImportProbe.shared.waitBeforeCommit()\n' + dispatch)
    sync = 'try handle.synchronize()'
    if image_methods.count(sync) != 1: raise AssertionError("Image sync fault leaf must be unique")
    image_methods = image_methods.replace(sync, sync + '\n        if ImageImportProbe.shared.consumeSynchronizationFailure() { throw CocoaError(.fileWriteUnknown) }')
    if observe_image_work:
        resolve = 'URL(fileURLWithPath: path).resolvingSymlinksInPath()'
        if image_methods.count(resolve) != 1: raise AssertionError("One actual image path resolution required")
        image_methods = image_methods.replace(resolve,
            'ImageWorkProbe.shared.record("pathNormalizations")\n        return ' + resolve)
        candidate_loop = '            for url in fileURLs {'
        if image_methods.count(candidate_loop) != 1: raise AssertionError("One actual image candidate loop required")
        image_methods = image_methods.replace(candidate_loop,
            candidate_loop + '\n                ImageImportProbe.shared.beforeCandidate(url)')
        fixture = fixture.replace('    var metadataLoadGeneration: UInt64 = 0', '''    private var observedGeneration: UInt64 = 0
    var metadataLoadGeneration: UInt64 {
        get { ImageWorkProbe.shared.record("epochReads"); return observedGeneration }
        set { observedGeneration = newValue }
    }''')
        summary = re.search(r'(?m)^([ \t]*)var lines: \[String\] = \[', image_methods)
        if summary is None: raise AssertionError("Actual image summary construction required")
        image_methods = image_methods[:summary.start()] + summary.group(1) + 'ImageWorkProbe.shared.record("summaryBuilds")\n' + image_methods[summary.start():]
        persistence = declaration(image_methods, '    func persistWallpaperMetadata(')
        observed = persistence.replace('{', '{\n        ImageWorkProbe.shared.record("persistEntries")', 1)
        observed = observed.replace('        try data.write(to: persistenceURL, options: .atomic)',
            '        if ImageImportProbe.shared.consumeWriteFailure() { throw CocoaError(.fileWriteNoPermission) }\n        try data.write(to: persistenceURL, options: .atomic)')
        observed = observed.replace(sync, 'ImageWorkProbe.shared.record("syncEntries")\n        ' + sync)
        image_methods = image_methods.replace(persistence, observed)
        image_methods = image_methods.replace(dispatch, dispatch + '\n                defer { ImageWorkProbe.shared.record("finished") }')
    fixture = fixture.replace('// PRODUCTION_IMAGE_METHODS', image_methods)
    fixture = fixture.replace('// PRODUCTION_VIDEO_METHODS', '\n'.join(declaration(video, marker) for marker in (
        '    enum VideoImport', '    private enum ImportSourceValidationResult',
        '    private struct PreparedImportEntry', '    private struct ImportPreparationResult',
        '    func processImportedVideos(', '    private func prepareImportEntries(',
        '    private func applyPreparedImportResult(',
        '    private func validateImportSourceURL(', '    private func makePreparedWallpaper(',
    )) + '\n' + declaration((core / 'VideoLibraryIndex.swift').read_text(), '    func append('))
    manager = manager_path.read_text()
    leaves = '\n'.join(declaration(manager, marker) for marker in (
        '    func normalizedPath(', '    func pathExists(', '    func isReadablePath(')) + '\n' + video_import_cache_methods(tree)
    if observe_request_work:
        metrics = {'normalizedPath': 'normalize', 'cacheKey': 'key', 'thumbnailCacheSlot': 'thumbnailOutput',
                   'staticFrameCacheSlot': 'staticFrameOutput', 'pathExists': 'exists'}
        for name, metric in metrics.items():
            method = declaration(leaves, '    func ' + name + '(')
            observed = method.replace('{', '{\n        ImportRequestWorkProbe.shared.record("' + metric + '")', 1)
            if name in ('normalizedPath', 'pathExists', 'thumbnailCacheSlot', 'staticFrameCacheSlot'):
                lines = observed.splitlines()
                lines[-2] = lines[-2].replace('        ', '        return ', 1)
                observed = '\n'.join(lines)
            leaves = leaves.replace(method, observed)
    fixture = fixture.replace('// ACTUAL_VIDEO_CACHE_LEAVES', leaves)
    return paths, fixture, inputs


def prepare_video_import_request_sources(tree, work, import_processing_override=None, fixture_tree=None):
    """One existing importer assembly for the gate and task-only before/after."""
    paths, fixture, inputs = actual_import_fixture(tree, import_processing_override, fixture_tree, observe_request_work=True)
    source = Path(work) / 'Checks.swift'
    source.write_text(fixture)
    return [*[Path(tree) / p for p in paths], source], {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}


def prepare_sil_import_work_sources(tree, work, sil_service_override=None, fixture_tree=None):
    """Original image worker/JSON/receipt chain with test-copy observations."""
    paths, fixture, inputs = actual_import_fixture(tree, fixture_tree=fixture_tree,
        sil_service_override=sil_service_override, observe_image_work=True)
    source = Path(work) / 'Checks.swift'
    source.write_text(fixture)
    return [*[Path(tree) / p for p in paths], source], {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}


class WallpaperLibraryImportTests(unittest.TestCase):
    def test_actual_request_paths_cache_queries_and_reentrant_boundaries(self):
        results = []
        expected_work = {phase: {"normalize": normalizations, "key": keys, "thumbnailOutput": keys,
            "staticFrameOutput": keys, "exists": exists} for phase, (normalizations, keys, exists) in {
                "nilMiss": (1, 1, 3), "receiptMixed": (5, 1, 5), "bothHits": (3, 1, 3),
                "thumbnailOnly": (3, 1, 3), "staticOnly": (3, 1, 3), "queuedAliasRetarget": (3, 1, 3),
                "reset": (1, 1, 3), "publicationEpochReentry": (1, 1, 3), "publicationAliasRetarget": (3, 1, 3),
                "bulkReceipt": (434, 48, 146), "firstExistingReceipt": (3, 0, 1),
                "firstExistingNoReceipt": (2, 0, 1), "aliasFirstReceipt": (10, 0, 4),
                "existingReordered": (98, 0, 1), "existingDeleted": (97, 0, 1),
                "assetReordered": (195, 1, 3), "assetDeleted": (290, 1, 3), "assetReset": (193, 1, 3),
            }.items()}
        with tempfile.TemporaryDirectory(prefix='mwx-import-work-', dir='/private/tmp') as directory:
            root = Path(directory)
            runtime = root / 'runtime'
            for configuration, flags in [('debug', ['-D', 'DEBUG']), ('release', ['-O', '-whole-module-optimization'])]:
                work = root / configuration
                work.mkdir()
                sources, inputs = prepare_video_import_request_sources(ROOT, work)
                binary = work / 'checks'
                build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-parse-as-library', *flags,
                    *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                    capture_output=True, text=True, timeout=120)
                retained = None
                if evidence := os.environ.get('MWX_IMPORT_REQUEST_EVIDENCE'):
                    retained = Path(evidence) / configuration
                    retained.mkdir(parents=True, exist_ok=True)
                    (retained / 'Checks.swift').write_bytes(sources[-1].read_bytes())
                    (retained / 'inputs.json').write_text(json.dumps(inputs, indent=2) + '\n')
                    (retained / 'compile.stdout').write_text(build.stdout)
                    (retained / 'compile.stderr').write_text(build.stderr)
                self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
                runtime.mkdir()
                run = subprocess.run([str(binary), str(runtime), 'request-work'], capture_output=True, text=True,
                    timeout=35, env=dict(os.environ, HOME=str(runtime), CFFIXED_USER_HOME=str(runtime)))
                if retained:
                    (retained / 'runtime.stdout').write_text(run.stdout)
                    (retained / 'runtime.stderr').write_text(run.stderr)
                self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                result = json.loads(run.stdout)
                self.assertEqual(set(result), {'functional', 'work'})
                self.assertEqual(set(result['functional']), set(expected_work))
                self.assertEqual(set(result['work']), set(expected_work))
                for phase, expected in expected_work.items():
                    for check, passed in result['functional'][phase]['checks'].items():
                        with self.subTest(configuration=configuration, phase=phase, check=check):
                            self.assertIs(passed, True, run.stdout)
                    with self.subTest(configuration=configuration, phase=phase, check='requestWork'):
                        self.assertEqual(result['work'][phase], expected,
                            {'configuration': configuration, 'phase': phase, 'work': result['work'][phase]})
                self.assertEqual(inputs, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in inputs})
                results.append(result)
                print(json.dumps({'configuration': configuration, **result}, sort_keys=True))
                shutil.rmtree(runtime)
        self.assertEqual(results[0], results[1])

    def test_workspace_alias_pending_and_deleted_captured_source(self):
        paths = ['MyWallpaperX/' + p for p in (
            'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift',
            'Core/OnlineImages/OnlineImageModels.swift', 'Core/OnlineImages/OnlineImageContentProjection.swift',
            'Core/LibraryCollections/UserCollectionsStore.swift', 'Core/LibraryCollections/UserCollectionsController.swift',
            'Core/LibraryCollections/WallpaperLibraryQuery.swift', 'Core/PlaybackControl/WallpaperRuntimeSwitch.swift',
            'Core/PlaybackControl/PlaybackSwitchTransaction.swift', 'Core/PlaybackControl/WallpaperPlaybackSequence.swift',
            'Core/PlaybackControl/WallpaperRotationDeadline.swift',
            'Shell/WallpaperLibraryPresentation.swift', 'Shared/UI/WallpaperInterfaceSettings.swift',
            'App/Library/WallpaperLibraryWorkspace.swift')]
        paths.append('script/tests/fixtures/library/OnlineImageLibraryAppStub.swift')
        leaf_path = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryWorkspaceHarness.swift'
        fixture_path = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryWorkspaceAliasHarness.swift'
        startup_path = ROOT / 'MyWallpaperX/Core/LibraryCollections/LibraryCollectionsStartupAdmission.swift'
        gate_path = ROOT / 'MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift'
        navigation_path = ROOT / 'MyWallpaperX/App/Playback/WallpaperManager+PlaybackControl.swift'
        settings_path = ROOT / 'MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift'
        rotation_path = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryRotationSourceChecks.swift'
        inputs = [ROOT / p for p in paths] + [leaf_path, fixture_path, startup_path, gate_path,
                                            navigation_path, settings_path, rotation_path]
        hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
        prelude = leaf_path.read_text().split('@main struct WallpaperLibraryWorkspaceHarness')[0]
        prelude = prelude.replace('// STARTUP_OUTCOME', declaration(startup_path.read_text(), 'nonisolated enum LibraryCollectionsStartupOutcome:'))
        prelude = prelude.replace('// IMPORT_GATE', declaration(gate_path.read_text(), 'final class ImportedVideoAutoplayGate:'))
        navigation, settings = navigation_path.read_text(), settings_path.read_text()
        rotation = '\n'.join(declaration(navigation, signature) for signature in (
            '    var librarySequenceMode:', '    @discardableResult\n    func advanceLibraryPlayback('))
        rotation += '\n' + '\n'.join(declaration(settings, signature) for signature in (
            '    var libraryRotationInterval:', '    var libraryRotationEligible:',
            '    func stopAutoSwitchTimer(', '    func refreshAutoSwitchTimerIfNeeded('))
        for marker in ('let timer = Timer(timeInterval:', 'RunLoop.main.add(timer, forMode: .common)'):
            self.assertEqual(rotation.count(marker), 1, marker)
        self.assertEqual(prelude.count('// ACTUAL_SOURCE_ROTATION'), 1)
        rotation = rotation.replace('let timer = Timer(timeInterval:', 'let timer = WorkspaceRotationTimer(timeInterval:')
        rotation = rotation.replace('RunLoop.main.add(timer, forMode: .common)', 'WorkspaceRotationTimer.add(timer)')
        rotation = rotation.replace('CACurrentMediaTime()', 'WorkspaceRotationClock.now')
        prelude = prelude.replace('// ACTUAL_SOURCE_ROTATION', rotation) + '\n' + rotation_path.read_text()
        with tempfile.TemporaryDirectory(prefix='mwx-workspace-alias-', dir='/private/tmp') as directory:
            work = Path(directory)
            source = work / 'Checks.swift'; source.write_text(prelude + '\n' + fixture_path.read_text())
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-parse-as-library',
                *[str(ROOT / p) for p in paths], str(source), '-module-cache-path', str(work / 'modules'),
                '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=35)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 6)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
        self.assertEqual(hashes, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs})

    def test_actual_workers_receipts_reset_and_mixed_order(self):
        paths, fixture, inputs = actual_import_fixture(observe_image_work=True)
        hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
        with tempfile.TemporaryDirectory(prefix='mwx-library-import-', dir='/private/tmp') as directory:
            work = Path(directory)
            source = work / 'Checks.swift'; source.write_text(fixture)
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-parse-as-library',
                *[str(ROOT / p) for p in paths], str(source), '-module-cache-path', str(work / 'modules'),
                '-o', str(binary)], capture_output=True, text=True, timeout=120)
            retained = None
            if evidence := os.environ.get('MWX_IMAGE_IMPORT_WORK_EVIDENCE') or os.environ.get('MWX_LIBRARY_IMPORT_EVIDENCE'):
                retained = Path(evidence)
                retained.mkdir(parents=True, exist_ok=True)
                (retained / 'Checks.swift').write_text(fixture)
                (retained / 'inputs.json').write_text(json.dumps(hashes, indent=2) + '\n')
                (retained / 'compile.stdout').write_text(build.stdout)
                (retained / 'compile.stderr').write_text(build.stderr)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / 'home'; home.mkdir()
            run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=45,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 15)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            image_run = subprocess.run([str(binary), str(work), 'image-work'], capture_output=True, text=True, timeout=45,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if retained:
                (retained / 'mixed.stdout').write_text(run.stdout)
                (retained / 'mixed.stderr').write_text(run.stderr)
                (retained / 'image-work.stdout').write_text(image_run.stdout)
                (retained / 'image-work.stderr').write_text(image_run.stderr)
            self.assertEqual(image_run.returncode, 0, image_run.stdout + image_run.stderr)
            result = json.loads(image_run.stdout)
            expected = {
                # epoch / summary / publication / model construction / persist / sync
                'missingInLibrary': (4, 1, 0, 0, 0, 0),
                'newReceipt': (3, 0, 1, 1, 1, 1), 'duplicatesOnly': (3, 0, 0, 3, 1, 1),
                'missingOnly': (3, 0, 0, 0, 0, 0), 'noReceiptDuplicate': (3, 0, 0, 3, 0, 0),
                'noReceiptNew': (3, 0, 1, 1, 1, 0), 'ackFailure': (3, 0, 1, 1, 1, 0),
                'syncUncertain': (3, 0, 1, 1, 1, 1), 'workerReset': (3, 0, 1, 1, 1, 0),
                'publicationEpoch': (4, 0, 1, 1, 1, 1), 'summaryReset': (5, 1, 2, 1, 2, 1),
                'membershipChanged': (3, 0, 2, 1, 2, 1),
            }
            self.assertEqual(set(result), {'functional', 'work'})
            self.assertEqual(set(result['functional']), set(expected))
            self.assertEqual(set(result['work']), set(expected))
            metrics = ('epochReads', 'summaryBuilds', 'publications', 'metadataInitializations', 'persistEntries', 'syncEntries')
            for phase, counters in expected.items():
                for check, passed in result['functional'][phase]['checks'].items():
                    with self.subTest(imagePhase=phase, check=check):
                        self.assertIs(passed, True, image_run.stdout)
                self.assertEqual(tuple(result['work'][phase][key] for key in metrics), counters, phase + image_run.stdout)
                expected_reads = 2 if phase in ('duplicatesOnly', 'noReceiptDuplicate') else counters[3]
                self.assertEqual(result['work'][phase]['metadataStatReads'], expected_reads, phase + image_run.stdout)
                self.assertEqual(result['work'][phase]['metadataHeaderReads'], expected_reads, phase + image_run.stdout)
            self.assertGreater(result['work']['duplicatesOnly']['pathNormalizations'], 0)
            self.assertEqual(result['work']['missingInLibrary']['pathNormalizations'], 0)
            metadata_run = subprocess.run([str(binary), str(work), 'image-metadata'], capture_output=True, text=True,
                timeout=45, env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if retained:
                (retained / 'image-metadata.stdout').write_text(metadata_run.stdout)
                (retained / 'image-metadata.stderr').write_text(metadata_run.stderr)
            self.assertEqual(metadata_run.returncode, 0, metadata_run.stdout + metadata_run.stderr)
            metadata = json.loads(metadata_run.stdout)
            metadata_expected = {'repeatOverlap': (3, 0, 1, 6, 1, 1, 3, 3),
                'availabilityChanges': (3, 0, 1, 2, 1, 1, 1, 1),
                'aliasAndNextRequest': (9, 0, 2, 4, 3, 3, 4, 4)}
            self.assertEqual(set(metadata), {'functional', 'work'})
            self.assertEqual(set(metadata['functional']), set(metadata_expected))
            self.assertEqual(set(metadata['work']), set(metadata_expected))
            for phase, counters in metadata_expected.items():
                for check, passed in metadata['functional'][phase]['checks'].items():
                    with self.subTest(metadataPhase=phase, check=check):
                        self.assertIs(passed, True, metadata_run.stdout)
                self.assertEqual(tuple(metadata['work'][phase][key] for key in
                    (*metrics, 'metadataStatReads', 'metadataHeaderReads')), counters, phase + metadata_run.stdout)
            print(json.dumps({'imageWork': result, 'imageMetadata': metadata}, sort_keys=True))
        self.assertEqual(hashes, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs})


    def test_path_ranking_root_and_prefix_boundaries(self):
        coordinator = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryImportCoordinator.swift'
        source = coordinator.read_text()
        marker = '    nonisolated static func rank('
        self.assertEqual(source.count(marker), 1)
        rank = declaration(source, marker).replace('nonisolated ', '')
        linux = sys.platform.startswith('linux')
        compiler = ['swiftc'] if linux else ['xcrun', 'swiftc']
        with tempfile.TemporaryDirectory(prefix='mwx-import-rank-', dir=None if linux else '/private/tmp') as directory:
            work = Path(directory)
            checks = work / 'Checks.swift'
            checks.write_text('''import Foundation
enum ImportRank {
''' + rank + '''
}
@main struct RankChecks {
    static func main() throws {
        let rootFile = ["/rank-fixture/root/file.mov": 3]
        let root: [String: Int] = ["/": 0]
        let nestedFile = ["/rank-fixture/library/nested/file.mov": 3]
        let nestedDirs: [String: Int] = ["/rank-fixture/library": 2,
            "/rank-fixture/library/nested": 5]
        let singleFile = ["/rank-fixture/single.mov": 4]
        let siblingFile = ["/rank-fixture/library-extra/file.mov": 3]
        let siblingDirs: [String: Int] = ["/rank-fixture/library": 1,
            "/rank-fixture/library-extra": 2]
        let fileWins = ["/rank-fixture/folder/file.mov": 1]
        let parentDirs: [String: Int] = ["/rank-fixture/folder": 2]
        let checks: [String: Bool] = [
            "root-directory-is-an-ancestor": ImportRank.rank(for: "/rank-fixture/root/file.mov",
                fileRanks: rootFile, directoryRanks: root, firstDirectoryRank: 0) == 0,
            "nested-parent-precedes-deeper-directory": ImportRank.rank(for: "/rank-fixture/library/nested/file.mov",
                fileRanks: nestedFile, directoryRanks: nestedDirs, firstDirectoryRank: 2) == 2,
            "individually-selected-file-retains-its-rank": ImportRank.rank(for: "/rank-fixture/single.mov",
                fileRanks: singleFile, directoryRanks: [:], firstDirectoryRank: Int.max) == 4,
            "same-prefix-sibling-is-not-a-parent": ImportRank.rank(for: "/rank-fixture/library-extra/file.mov",
                fileRanks: siblingFile, directoryRanks: siblingDirs, firstDirectoryRank: 1) == 2,
            "single-file-can-precede-its-parent": ImportRank.rank(for: "/rank-fixture/folder/file.mov",
                fileRanks: fileWins, directoryRanks: parentDirs, firstDirectoryRank: 2) == 1,
            "unranked-file-without-directories": ImportRank.rank(for: "/rank-fixture/other/file.mov",
                fileRanks: singleFile, directoryRanks: [:], firstDirectoryRank: Int.max) == Int.max,
            "earliest-folder-in-other-branch-does-not-match": ImportRank.rank(for: "/rank-fixture/folder/file.mov",
                fileRanks: [:], directoryRanks: ["/rank-fixture/other": 0, "/rank-fixture/folder": 8], firstDirectoryRank: 0) == 8,
            "unmatched-path-ranks-last": ImportRank.rank(for: "/rank-fixture/other/file.mov",
                fileRanks: nestedFile, directoryRanks: nestedDirs, firstDirectoryRank: 2) == Int.max,
        ]
        let data = try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
''')
            binary = work / 'checks'
            built = subprocess.run([*compiler, *SWIFT_ISOLATION_FLAGS, '-parse-as-library',
                str(checks), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            result = json.loads(run.stdout)
            self.assertEqual(set(result), {
                'root-directory-is-an-ancestor', 'nested-parent-precedes-deeper-directory',
                'individually-selected-file-retains-its-rank', 'same-prefix-sibling-is-not-a-parent',
                'unranked-file-without-directories', 'earliest-folder-in-other-branch-does-not-match',
                'single-file-can-precede-its-parent', 'unmatched-path-ranks-last'})
            for name, passed in result.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(result, sort_keys=True))


if __name__ == '__main__':
    unittest.main()
