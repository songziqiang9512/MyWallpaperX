"""Production Video provider demand leases, with controlled asset validation."""
from __future__ import annotations

import json
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

from script.tests.support.native_app_harness import prepare_native_app, run_native_app
from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
THUMBNAIL_CACHE = Path('MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift')

# Match product isolation/conformance inference rather than the compiler defaults.
SWIFT_ISOLATION_FLAGS = ["-swift-version", "5", "-default-isolation", "MainActor"] + [
    argument
    for feature in ["DisableOutwardActorInference", "InferSendableFromCaptures",
                    "GlobalActorIsolatedTypesUsability", "MemberImportVisibility",
                    "InferIsolatedConformances", "NonisolatedNonsendingByDefault"]
    for argument in ["-enable-upcoming-feature", feature]
]


def cache_fields(manager: str, names: tuple[str, ...]) -> list[str]:
    fields = []
    for name in names:
        lines = re.findall(r'^    (?:nonisolated )?(?:let|var) ' + name + r'\b.*$', manager, re.MULTILINE)
        if len(lines) != 1:
            raise AssertionError('unique original cache field required: ' + name)
        fields.append(lines[0])
    return fields


def thumbnail_cache_key(tree: Path) -> str:
    """Include the original key owner in slices that do not compile the full cache."""
    return declaration((tree / THUMBNAIL_CACHE).read_text(), 'nonisolated enum ThumbnailCacheKey {')


def prepare_video_thumbnail_generator_sources(tree: Path, work: Path, fixture: Path | None = None, *,
                                             includes_cache=False, observe_static_wait=False):
    """Compile real generator/path/clear owners; observe only copied API leaves."""
    core = tree / 'MyWallpaperX/Modules/VideoLibrary/Core'
    pipeline = core.parent / "Preview" / 'WallpaperManager+CachePipeline.swift'
    manager = tree / "MyWallpaperX/App/Playback/WallpaperManager.swift"
    assets = core.parent / 'Preview/WallpaperManager+CacheAssets.swift'
    static_frames = core.parent / "Preview" / 'WallpaperManager+StaticFramePipeline.swift'
    import_processing = core / 'WallpaperManager+ImportProcessing.swift'
    application = core / 'WallpaperManager+WallpaperApplication.swift'
    persistence = core / 'WallpaperManager+Persistence.swift'
    model = tree / 'MyWallpaperX/Models/VideoWallpaper.swift'
    still_frame = tree / 'MyWallpaperX/Shared/VideoStillFrame.swift'
    fixture = fixture or tree / 'script/tests/fixtures/library/VideoThumbnailGeneratorChecks.swift'
    request_file = tree / 'MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift'
    tasks = core.parent / "Preview" / "VideoPreviewTasks.swift"
    inputs = [pipeline, tasks, manager, assets, static_frames, application, persistence, import_processing, model,
              still_frame, request_file, fixture, tree / THUMBNAIL_CACHE]
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    manager_source = manager.read_text()
    fields = cache_fields(manager_source, ('previewTasks', 'deletionQueue', 'importAssetPipelineQueue'))
    normalizer = declaration(manager_source, '    func normalizedPath(')
    normalize_leaf = '        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path'
    if normalizer.count(normalize_leaf) != 1: raise AssertionError('unique original normalization leaf required')
    normalizer = normalizer.replace(normalize_leaf,
        '        VideoThumbnailObservations.shared.normalized()\n        return ' + normalize_leaf.strip())
    harness = fixture.read_text().replace('// ACTUAL_CACHE_FIELDS', '\n'.join(fields))
    harness = harness.replace('// ACTUAL_IMPORT_BATCH', declaration(import_processing.read_text(),
        '    private func scheduleImportedAssetsProcessing(').replace('    private func ', '    func ', 1))
    harness = harness.replace('// ACTUAL_PATH_METHODS', normalizer + '\n' + declaration(manager_source, '    func pathExists('))
    harness = harness.replace('// ACTUAL_CLEAR_METHOD', declaration(assets.read_text(), '    func clearPreviewCacheArtifacts('))
    harness = harness.replace('// ACTUAL_STATIC_FRAME_OUTPUT', declaration(static_frames.read_text(), '    func staticFrameCacheSlot('))
    marker = '// ACTUAL_MISSING_ALERT_METHODS'
    if marker in harness and 'func reportMissingIndexedFile(' not in harness:
        app = application.read_text()
        reset = declaration(persistence.read_text(), '    func resetToFreshInstallState()')
        resets = reset[reset.index('        videoLibrary.reset()'):reset.index('\n\n        isPlaying')]
        resets = resets.replace('        videoLibrary.reset()\n', '        videoLibrary.reset()\n        afterIndexReset()\n', 1)
        methods = [declaration(assets.read_text(), '    func ensurePreviewAssetsForWallpaper('),
                   '    @MainActor ' + declaration(app, '    func reportMissingIndexedFile(').lstrip(),
                   '    @MainActor ' + declaration(app, '    private func scheduleMissingIndexedFilesAlert(').lstrip(),
                   '    func scheduleStaticFrameGeneration(for url: URL, preparation: StaticFramePreparation, generation: UInt64) {}',
                   '    @MainActor func resetMissingAlertsAsFreshInstall(afterIndexReset: () -> Void = {}) {\n' + resets +
                       '\n        clearPreviewCacheArtifacts()\n    }']
        harness = harness.replace(marker, '\n'.join(methods))
        harness += '\n' + declaration(static_frames.read_text(), 'nonisolated enum StaticFramePreparation')
    observed = pipeline.read_text() + "\n" + tasks.read_text()
    if not includes_cache:
        harness += '\n' + thumbnail_cache_key(tree)
    shared_decode = still_frame.read_text()
    entry = '        let result = ImageResult()'
    hash_leaf = '        return ThumbnailCacheKey.digest(normalized)'
    if shared_decode.count(entry) != 1 or observed.count(hash_leaf) != 1:
        raise AssertionError('unique real AV and key observation leaves required')
    shared_decode = shared_decode.replace(entry, '        VideoThumbnailObservations.shared.beginDecode(generator)\n'
        '        defer { VideoThumbnailObservations.shared.endDecode(generator) }\n' + entry)
    observed = observed.replace(hash_leaf, '        VideoThumbnailObservations.shared.hashed()\n' + hash_leaf)
    if observe_static_wait:
        static_wait = '            active.wait()'
        if observed.count(static_wait) != 1:
            raise AssertionError('one existing static-frame waiter required')
        observed = observed.replace(static_wait,
            '            VideoThumbnailObservations.shared.staticFrameWaitStarted()\n' + static_wait)
    asset_entry = 'AVURLAsset(url: URL(filePath: source.path, directoryHint: .notDirectory))'
    assert observed.count(asset_entry) == 1
    observed = observed.replace(asset_entry, 'Self.observedOriginalAsset(for: source.path)', 1)
    native_entry = '    private func thumbnailNativeSize(for asset: AVAsset) async -> CGSize? {'
    observed += """
extension VideoPreviewTasks {
    nonisolated static let nativeReads = ThumbnailCompletions()
    nonisolated static let originalAssets = ThumbnailCompletions()
    private static func observedOriginalAsset(for path: String) -> AVURLAsset {
        originalAssets.record(path, nil)
        return AVURLAsset(url: URL(filePath: path, directoryHint: .notDirectory))
    }
    var noScheduledFrames: Bool { lock.withLock { scheduledFrames.isEmpty } }
    func isThumbnailGenerationInFlight(for path: String) -> Bool { lock.withLock { thumbnailInFlight[path] != nil } }
    var permitsThumbnailWork: Bool {
        guard thumbnailGenerationLimiter.wait(timeout: .now()) == .success else { return false }
        thumbnailGenerationLimiter.signal()
        return true
    }
}
"""
    assert observed.count(native_entry) == 1
    observed = observed.replace(native_entry, native_entry + '\n        if let url = (asset as? AVURLAsset)?.url { Self.nativeReads.record("native-" + url.path, nil) }', 1)
    source = work / pipeline.name; source.write_text(observed)
    support = work / 'VideoThumbnailGeneratorChecks.swift'; support.write_text(harness)
    frozen_model = work / model.name; shutil.copy2(model, frozen_model)
    frozen_still_frame = work / still_frame.name; frozen_still_frame.write_text(shared_decode)
    frozen_request = work / request_file.name; shutil.copy2(request_file, frozen_request)
    return [source, frozen_model, frozen_still_frame, frozen_request, support], hashes


def prepare_video_generated_delivery_sources(tree: Path, work: Path):
    """Join the real generator and Provider/card; control only downstream leaves."""
    def replace_once(text, old, new):
        assert text.count(old) == 1, 'unique original assembly leaf required: ' + old
        return text.replace(old, new, 1)
    fixture = tree / 'script/tests/fixtures/library/VideoGeneratedThumbnailDeliveryChecks.swift'
    core = tree / 'MyWallpaperX/Modules/VideoLibrary/Core'
    ui = tree / 'MyWallpaperX/Modules/VideoLibrary/UI'
    shared = tree / 'MyWallpaperX/Shared/UI'
    generator_fixture = tree / 'script/tests/fixtures/library/VideoThumbnailGeneratorChecks.swift'
    manager_file = tree / "MyWallpaperX/App/Playback/WallpaperManager.swift"
    assets_file = core.parent / "Preview" / 'WallpaperManager+CacheAssets.swift'
    static_file = core.parent / "Preview" / 'WallpaperManager+StaticFramePipeline.swift'
    provider_file = ui / 'AppKitLibraryGridSupport.swift'
    card_file = ui / 'AppKitLibraryGridItemView.swift'
    fields_file = tree / 'script/tests/fixtures/library/VideoCardProbeFields.swift'
    helper_file = tree / 'script/tests/ui/test_video_thumbnail_prefetch.py'
    adapter_file = tree / 'MyWallpaperX/App/Library/WallpaperLibraryCellAdapter.swift'
    reference_file = tree / 'MyWallpaperX/Models/WallpaperReference.swift'
    status_file = tree / 'MyWallpaperX/App/Playback/CurrentWallpaperCoverRequest.swift'
    status_owner_file = tree / 'MyWallpaperX/App/StatusBar/StatusBarController.swift'
    dependency_paths = [generator_fixture, manager_file, assets_file, provider_file, card_file, fields_file, helper_file,
        Path(__file__).resolve(), fixture, status_file, status_owner_file, adapter_file, reference_file]
    original_hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in dependency_paths}
    manager = manager_file.read_text()
    prefix = generator_fixture.read_text().split('@main enum VideoThumbnailGeneratorChecks {', 1)[0]
    prefix = replace_once(prefix, '    let importStages = ThumbnailCompletions()',
        '    let importStages = ThumbnailCompletions()\n    var wallpapers: [VideoWallpaper] = []\n'
        '    let thumbnailReadySubject = PassthroughSubject<String, Never>()\n'
        '    @MainActor private static var sharedStorage: WallpaperManager?\n'
        '    @MainActor static var shared: WallpaperManager {\n'
        '        get { sharedStorage! }\n'
        '        set { sharedStorage = newValue }\n'
        '    }')
    methods = [declaration(manager, signature) for signature in
        ['    var thumbnailReadyPublisher:', '    func notifyThumbnailReady(']]
    ensure = declaration(assets_file.read_text(), '    func ensurePreviewAssetsForWallpaper(')
    methods.append(ensure.replace('{\n', '{\n        importStages.record("ensure-" + wallpaper.path, nil)\n', 1))
    methods.append('    func scheduleStaticFrameGeneration(for url: URL, preparation: StaticFramePreparation = .full, generation: UInt64? = nil) { importStages.record("schedule-static-" + url.path, nil) }')
    methods.append('    func reportMissingIndexedFile(path: String, displayTitle: String) { importStages.record("missing-" + path, nil) }')
    prefix = replace_once(prefix,
        '    func notifyThumbnailReady(forPath path: String) { importStages.record("ready-" + path, nil) }',
        '\n\n'.join(methods))
    prefix = replace_once(prefix, '    func updateWallpaperAssetPaths(forPath: String, staticFramePath: String) {}',
        '    func updateWallpaperAssetPaths(forPath: String, staticFramePath: String) { importStages.record("model-" + forPath, nil) }')
    status = status_file.read_text()
    status_methods = [declaration(status, signature) for signature in [
        '    func releasePreview(', '    func thumbnailBecameReady(',
        '    private func loadVideoCover(', '    private func loadPreparedVideoCover(']]
    status_methods[1] = replace_once(status_methods[1],
        '        // Only the derived asset changed;',
        '        matchingReadyCount += 1\n'
        '        VideoReadyDeliveryTrace.note("status-ready", ["path": item.path, "count": matchingReadyCount])\n'
        '        if matchingReadyCount == 8 { readyOverflow = true; releasePreview(); return }\n'
        '        // Only the derived asset changed;')
    status_methods[2] = status_methods[2].replace('    private func ', '    func ', 1)
    status_methods[2] = status_methods[2].replace('{\n', '{\n        loadStarts += 1\n'
        '        VideoReadyDeliveryTrace.note("status-load", ["path": item.path, "count": loadStarts])\n', 1)
    status_methods[3] = replace_once(status_methods[3],
        '\n            guard let self, self.imageGeneration == generation else { return }',
        '\n            guard let self, self.imageGeneration == generation else { return }\n'
        '            self.finals.append(image != nil)\n'
        '            VideoReadyDeliveryTrace.note("status-final", ["path": item.path, "hasImage": image != nil])')
    observing = declaration(status_owner_file.read_text(), '    private func startObserving(')
    start = observing.index('        wallpaperManager.thumbnailReadyPublisher')
    end = observing.index('}.store(in: &cancellables)', start) + len('}.store(in: &cancellables)')
    joined = replace_once(fixture.read_text(), '    // ACTUAL_STATUS_METHODS', '\n\n'.join(status_methods))
    joined = replace_once(joined, '        // ACTUAL_STATUS_SUBSCRIPTION', observing[start:end])
    template = work / 'ReadyTemplate.swift'
    template.write_text(prefix + '\n' + declaration(static_file.read_text(), 'nonisolated enum StaticFramePreparation') + '\n' + joined)
    sources, helper_hashes = prepare_video_thumbnail_generator_sources(tree, work, template, includes_cache=True)
    original_hashes.update(helper_hashes)
    pipeline = sources[0]
    pipeline_text = pipeline.read_text()
    entry = declaration(pipeline_text, '    func generateThumbnail(for url: URL,')
    instrumented = entry.replace('{\n', '{\n        importStages.record("requested-" + url.path, nil)\n', 1)
    pipeline_text = replace_once(pipeline_text, entry, instrumented)
    assert pipeline_text.count('ContinuousClock.now') == 2  # failure and cooldown, not playback time
    pipeline.write_text(pipeline_text.replace('ContinuousClock.now', 'VisibleRepairDecodeControl.now'))
    provider = provider_file.read_text()
    provider = replace_once(provider, '    private let decodeQueue = DispatchQueue(', '    let decodeQueue = DispatchQueue(')
    card = card_file.read_text()
    start, end = card.index('    func configure('), card.index('    private func setupViews()')
    card_methods = card[start:end]
    card_methods = replace_once(card_methods, '            self.thumbnailRequestIsPending = false',
        '            VideoReadyDeliveryTrace.cardFinal(self.observationName, image: image != nil)\n'
        '            self.thumbnailRequestIsPending = false')
    actual_provider = work / 'ActualProviderAndCard.swift'
    repair_settlement = """
extension AppKitThumbnailProvider {
    func fixtureVisibleRepairSettled(for row: VideoWallpaper) -> Bool {
        visiblePreviews[Data(row.id.utf8)]?.isChecking == false
    }
}
"""
    actual_provider.write_text(provider + repair_settlement + '\n@MainActor final class VideoCardProbe {\n'
        + fields_file.read_text() + '\n    var observationName = ""\n' + card_methods + '\n}\n')
    sources.extend([actual_provider, reference_file])
    adapter = adapter_file.read_text()
    original_wire = adapter[adapter.index('        videoThumbnails.onVisiblePreviewRepair = {'):]
    original_wire = original_wire[:original_wire.index('\n        }') + len('\n        }')]
    actual = work / 'ActualRepairRecipient.swift'
    methods = '\n'.join(declaration(adapter, signature) for signature in (
        '    func repairVisiblePreviews(', '    private func visibleVideoRepairRequest(',
        '    private func deliverRepairedVideoPreview(', '    private func forEachVisibleVideoCard('))
    actual.write_text('import AppKit\n' + (tree / 'script/tests/fixtures/library/VideoVisibleRepairDeliveryChecks.swift').read_text()
        .replace('        // ACTUAL_REPAIR_WIRE', original_wire)
        .replace('    // ACTUAL_REPAIR_DELIVERY', methods.replace('AppKitWallpaperItem', 'VideoCardProbe')))
    sources.append(actual)
    original_repair = tree / 'script/tests/fixtures/library/VideoVisibleRepairDeliveryChecks.swift'
    original_hashes[str(original_repair)] = hashlib.sha256(original_repair.read_bytes()).hexdigest()
    still = next(path for path in sources if path.name == 'VideoStillFrame.swift')
    still.write_text(replace_once(still.read_text(),
        '        defer { VideoThumbnailObservations.shared.endDecode(generator) }\n        let result = ImageResult()',
        '        defer { VideoThumbnailObservations.shared.endDecode(generator) }\n'
        '        if VisibleRepairDecodeControl.shared.blocks(generator) { return nil }\n'
        '        let result = ImageResult()'))
    for name in ['GridThumbnailDecoder.swift', 'DecodedThumbnailMemoryCache.swift', 'ThumbnailCache.swift']:
        original = ROOT / "MyWallpaperX/Core/Thumbnails" / name
        original_hashes[str(original)] = hashlib.sha256(original.read_bytes()).hexdigest()
        copy = work / name
        text = original.read_text()
        if name == 'ThumbnailCache.swift':
            assert text.count('private let imageCache:') == 1 and text.count('private func diskCacheURL(') == 1
            text = text.replace('private let imageCache:', 'let imageCache:', 1).replace('private func diskCacheURL(', 'func diskCacheURL(', 1)
            begin = declaration(text, '    private func beginImageRequest(')
            observed = replace_once(begin,
                'if let cached = cachedImage(forKey: key, request: target) { completion(cached); return nil }',
                'if let cached = cachedImage(forKey: key, request: target) { VideoProviderDeliveryObservation.shared.memoryHit(key); completion(cached); return nil }')
            observed = replace_once(observed,
                '                if cancellation?.cancelled != true { completion(image) }',
                '                VideoProviderDeliveryObservation.shared.enterMainCallback(key)\n'
                '                defer { VideoProviderDeliveryObservation.shared.leaveMainCallback(key) }\n'
                '                if cancellation?.cancelled != true { completion(image) }')
            text = text.replace(begin, observed, 1)
            finish = 'cachesFailure: Bool = false) -> Bool {'
            text = replace_once(text, finish, finish + '\n        defer { VideoProviderDeliveryObservation.shared.recordFinish(key) }')
        copy.write_text(text)
        sources.append(copy)
    return sources, original_hashes


def thumbnail_path_methods(pipeline: str) -> list[str]:
    return [declaration(pipeline, '    func ' + signature) for signature in (
        'cacheKey(', 'thumbnailCacheSlot(', 'thumbnailOutputURL(forKey key: String)',
        'thumbnailOutputURL(forKey key: String, revision:', 'isGeneratedThumbnailPath(')]


def with_actual_video_cache_paths(tree: Path, fixture: str) -> str:
    """Supply the real pure path owner to controlled Manager leaves."""
    core = tree / 'MyWallpaperX/Modules/VideoLibrary/Core'
    manager = (tree / "MyWallpaperX/App/Playback/WallpaperManager.swift").read_text()
    start = manager.index('    let thumbnailCacheDirectory:')
    field = manager[start:manager.index('\n\n', start)]
    pipeline = (core.parent / "Preview" / 'WallpaperManager+CachePipeline.swift').read_text()
    methods = '\n'.join(thumbnail_path_methods(pipeline))
    matches = list(re.finditer(r'^final class WallpaperManager[^\n{]*\{', fixture, re.MULTILINE))
    if len(matches) != 1: raise AssertionError('one controlled Manager declaration required')
    opening = matches[0].end()
    return 'import CryptoKit\nimport ImageIO\n' + declaration(pipeline, 'nonisolated struct VideoThumbnailAsset') + '\n' + fixture[:opening] + '\n' + field + fixture[opening:] + \
        '\nextension WallpaperManager {\n' + methods + '\n}\n'


def prepare_video_static_frame_sources(tree: Path, work: Path, fixtures: Path | None = None):
    """Real StaticFrame/AV, sync callback and removal; only desktop/state leaves."""
    fixtures = fixtures or tree
    folder = fixtures / 'script/tests/fixtures'
    common = folder / 'library/VideoThumbnailGeneratorChecks.swift'
    fixture = folder / 'library/VideoStaticFramePipelineChecks.swift'
    shared = '\n'.join(declaration(common.read_text(), name) for name in (
        'nonisolated final class DecodeHold', 'nonisolated final class VideoThumbnailObservations',
        'nonisolated final class ThumbnailCompletions'))
    combined = work / 'VideoStaticFrameCombined.swift'
    combined.write_text(fixture.read_text() + '\n' + shared)
    sources, hashes = prepare_video_thumbnail_generator_sources(tree, work, combined, observe_static_wait=True)
    core = tree / 'MyWallpaperX/Modules/VideoLibrary/Core'
    manager = tree / "MyWallpaperX/App/Playback/WallpaperManager.swift"
    application = core / 'WallpaperManager+WallpaperApplication.swift'
    removal = core / 'WallpaperManager+Removal.swift'
    types = core / 'WallpaperLibrarySupport.swift'
    support = sources[-1]
    body = support.read_text()
    playback_settings = tree / "MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift"
    sync = tree / 'MyWallpaperX/Core/PlaybackControl/DesktopFrameSync.swift'
    settings = declaration(manager.read_text(), '    @Published var settings:')
    body = body.replace('// ACTUAL_SETTINGS', settings.replace('@Published ', '').replace('WallpaperSettings', 'Settings'))
    body = body.replace('// ACTUAL_SYNC_METHOD', '\n'.join([
        '@MainActor ' + declaration(application.read_text(), '    func updateCommittedVideoStill('),
        declaration(playback_settings.read_text(), '    func setSyncSystemWallpaperEnabled('),
    ]))
    support.write_text(body)
    static = core.parent / "Preview" / 'WallpaperManager+StaticFramePipeline.swift'
    actual_static = work / static.name; shutil.copy2(static, actual_static)
    for path in [common, fixture, application, playback_settings, sync, removal, types]:
        hashes[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
    return [*sources, actual_static, sync], hashes


class VideoThumbnailPrefetchTests(unittest.TestCase):
    def test_steam_scheduler_cancellation_and_visible_promotion(self):
        source = (ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/Preview/SteamWorkshopPreviewRequestCoordinator.swift').read_text()
        start = source.index('nonisolated enum SteamWorkshopPreviewRequestPriority:')
        end = source.index('nonisolated final class SteamWorkshopPreviewLoadCancellation:', start)
        scheduler = source[source.index('actor SteamWorkshopPreviewRequestScheduler {'):]
        with tempfile.TemporaryDirectory(prefix='mwx-steam-preview-demand-', dir='/private/tmp') as directory:
            work = Path(directory)
            actual = work / 'Scheduler.swift'
            actual.write_text('import Foundation\n' + source[start:end] + scheduler + '\n' +
                (ROOT / 'script/tests/fixtures/steam/SteamPreviewSchedulingChecks.swift').read_text())
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library', str(actual),
                '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            if proof := os.environ.get("MWX_VIDEO_PREFETCH_PROOF_DIR"):
                target = Path(proof); target.mkdir(parents=True, exist_ok=True)
                (target / "steam-scheduler.json").write_text(json.dumps(checks, indent=2) + "\n")
                (target / "steam-scheduler-build.log").write_text(build.stdout + build.stderr)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertTrue(passed)

    def test_validation_handoff_cancel_and_deleted_asset(self):
        provider = (ROOT / 'MyWallpaperX/Modules/VideoLibrary/UI/AppKitLibraryGridSupport.swift').read_text()
        provider = provider[provider.index('enum VideoLibraryThumbnailStore {'):]
        with tempfile.TemporaryDirectory(prefix='mwx-video-demand-', dir='/private/tmp') as directory:
            work = Path(directory)
            actual = work / 'Provider.swift'
            item = (ROOT / 'MyWallpaperX/Modules/VideoLibrary/UI/AppKitLibraryGridItemView.swift').read_text()
            start = item.index('    func configure(')
            end = item.index('    private func setupViews()', start)
            actual.write_text('import AppKit\nimport ImageIO\n' + provider + '\n@MainActor final class VideoCardProbe {\n' +
                (ROOT / 'script/tests/fixtures/library/VideoCardProbeFields.swift').read_text() + item[start:end] + '\n}')
            shared = ROOT / 'MyWallpaperX/Shared/UI'
            sources = [actual, ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift", shared.parent / 'VideoStillFrame.swift', ROOT / "MyWallpaperX/Core/Thumbnails/GridThumbnailDecoder.swift", ROOT / "MyWallpaperX/Core/Thumbnails/DecodedThumbnailMemoryCache.swift",
                       ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift", ROOT / 'script/tests/fixtures/library/VideoThumbnailPrefetchChecks.swift']
            prepared_fixture = work / 'VideoThumbnailPrefetchChecks.swift'
            prepared_fixture.write_text(with_actual_video_cache_paths(ROOT, sources[-1].read_text()))
            sources[-1] = prepared_fixture
            # Preserve the original memory-pressure/reheat case without adding
            # a product memory-only cache API solely for this fixture.
            cache_source = ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift"
            cache = cache_source.read_text()
            cache_copy = work / 'ThumbnailCache.swift'
            cache_copy.write_text(cache + """
extension ThumbnailCache {
    var isIdle: Bool { lock.withLock { requests.isEmpty } }
    func releaseDecodedImages() { imageCache.removeAllObjects() }
}
""")
            with actual.open('a') as file:
                file.write("""
extension AppKitThumbnailProvider {
    func hasFinishedPrefetch(_ id: String) -> Bool { prefetches[Data(id.utf8)]?.readyKey != nil }
}
""")
            sources[sources.index(cache_source)] = cache_copy
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library', *map(str, sources),
                '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], env=dict(os.environ, HOME=str(work / 'home'),
                CFFIXED_USER_HOME=str(work / 'home'), VIDEO_DEMAND_ROOT=str(work)),
                capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            if proof := os.environ.get("MWX_VIDEO_PREFETCH_PROOF_DIR"):
                target = Path(proof); target.mkdir(parents=True, exist_ok=True)
                (target / "checks.json").write_text(json.dumps(checks, indent=2) + "\n")
                (target / "build.log").write_text(build.stdout + build.stderr)
                (target / "runtime.log").write_text(run.stderr)
            self.assertGreaterEqual(len(checks), 12)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertTrue(passed)

    def test_nil_model_path_reuses_real_derived_cache_without_sync_file_probes(self):
        core = ROOT / 'MyWallpaperX/Modules/VideoLibrary/Core'
        ui = ROOT / 'MyWallpaperX/Modules/VideoLibrary/UI'
        shared = ROOT / 'MyWallpaperX/Shared/UI'
        fixture = ROOT / 'script/tests/fixtures/library/VideoNilThumbnailChecks.swift'
        inputs = [ROOT / "MyWallpaperX/App/Playback/WallpaperManager.swift", core.parent / "Preview" / 'WallpaperManager+CachePipeline.swift',
            ui / 'AppKitLibraryGridSupport.swift', ui / 'AppKitLibraryGridItemView.swift',
            ROOT / 'script/tests/fixtures/library/VideoCardProbeFields.swift', fixture, shared.parent / 'VideoStillFrame.swift', core.parent / "Preview" / 'VideoPreviewTasks.swift']
        before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
        manager, pipeline = inputs[0].read_text(), inputs[1].read_text()
        methods = []
        for signature, expression, label in [
            ('    func normalizedPath(', 'URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path', 'normalized'),
            ('    func pathExists(', 'FileManager.default.fileExists(atPath: path)', 'exists'),
        ]:
            actual = declaration(manager, signature)
            self.assertEqual(actual.count(expression), 1)
            methods.append(actual.replace(expression,
                f'VideoPathObservations.shared.record("{label}")\n        return ' + expression, 1))
        methods.extend(thumbnail_path_methods(pipeline))
        methods.extend(declaration(pipeline, signature) for signature in (
            '    func existingThumbnailPath(forKey', '    func configuredThumbnailAsset(',
            '    func lookupThumbnail('))
        methods.extend(cache_fields(manager, ('previewTasks',)))
        template = fixture.read_text()
        self.assertEqual(template.count('// ACTUAL_PATH_METHODS'), 1)
        template = template.replace('// ACTUAL_PATH_METHODS', '\n\n'.join(methods))
        provider = inputs[2].read_text()
        queue = '    private let decodeQueue = DispatchQueue('
        self.assertEqual(provider.count(queue), 1)
        provider = provider.replace(queue, '    let decodeQueue = DispatchQueue(', 1)
        item = inputs[3].read_text()
        start = item.index('    func configure(')
        end = item.index('    private func setupViews()', start)
        with tempfile.TemporaryDirectory(prefix='mwx-video-nil-card-', dir='/private/tmp') as directory:
            work = Path(directory)
            source = work / 'ActualVideoNilThumbnailChecks.swift'
            types = declaration(pipeline, 'nonisolated struct VideoThumbnailAsset')
            source.write_text('import ImageIO\n' + types + '\n' + provider + '\n@MainActor final class VideoCardProbe {\n'
                + inputs[4].read_text() + item[start:end] + '\n}\n' + template)
            revision_leaf = '        var file = stat()'
            still_frame = inputs[6].read_text()
            self.assertEqual(still_frame.count(revision_leaf), 1)
            observed_still = work / inputs[6].name
            observed_still.write_text(still_frame.replace(revision_leaf,
                '        VideoPathObservations.shared.record("revision")\n' + revision_leaf, 1))
            sources = [source, inputs[7], ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift", observed_still, ROOT / 'MyWallpaperX/Models/VideoWallpaper.swift',
                *[ROOT / "MyWallpaperX/Core/Thumbnails" / name for name in ['GridThumbnailDecoder.swift', 'DecodedThumbnailMemoryCache.swift', 'ThumbnailCache.swift']]]
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            runtime = work / 'inputs'; runtime.mkdir()
            run = subprocess.run([str(binary)], env=dict(os.environ, HOME=str(work / 'home'),
                CFFIXED_USER_HOME=str(work / 'home'), VIDEO_NIL_ROOT=str(runtime)), capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            facts = json.loads(run.stdout)
            print('VIDEO NIL THUMBNAIL FACTS ' + json.dumps(facts, sort_keys=True))
            if proof := os.environ.get('MWX_VIDEO_PREFETCH_PROOF_DIR'):
                target = Path(proof); target.mkdir(parents=True, exist_ok=True)
                (target / 'nil-card-facts.json').write_text(json.dumps(facts, indent=2) + '\n')
                (target / 'nil-card-build.log').write_text(build.stdout + build.stderr)
                (target / 'nil-card-runtime.log').write_text(run.stderr)
            for name, passed in facts['controls'].items():
                with self.subTest(name=name): self.assertIs(passed, True)
            with self.subTest(name='nilPathReadyInConfigureTurn'):
                self.assertIs(facts['observations']['nilPathReadyInConfigureTurn'], True)
        self.assertEqual(before, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs})

    def test_visible_preview_repair_is_scoped_to_original_provider_and_current_row(self):
        support = (ROOT / 'MyWallpaperX/Modules/VideoLibrary/UI/AppKitLibraryGridSupport.swift').read_text()
        with tempfile.TemporaryDirectory(prefix='mwx-visible-preview-repair-', dir='/private/tmp') as directory:
            work = Path(directory)
            source = work / 'Provider.swift'; source.write_text(support)
            shared = ROOT / 'MyWallpaperX/Shared/UI'
            sources = [source, ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift", shared.parent / 'VideoStillFrame.swift', ROOT / "MyWallpaperX/Core/Thumbnails/GridThumbnailDecoder.swift", ROOT / "MyWallpaperX/Core/Thumbnails/DecodedThumbnailMemoryCache.swift",
                ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift", ROOT / 'script/tests/fixtures/library/VideoVisiblePreviewRepairChecks.swift']
            prepared_fixture = work / 'VideoVisiblePreviewRepairChecks.swift'
            normalizer = declaration((ROOT / 'MyWallpaperX/App/Playback/WallpaperManager.swift').read_text(), '    func normalizedPath(')
            prepared_fixture.write_text(with_actual_video_cache_paths(ROOT, sources[-1].read_text())
                + '\nextension WallpaperManager {\n' + normalizer + '\n}\n')
            sources[-1] = prepared_fixture
            binary = work / 'checks'
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(work / 'home'), CFFIXED_USER_HOME=str(work / 'home')))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 16)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)

    def test_complete_video_card_hover_click_exit_and_restore_never_scale(self):
        ui = ROOT / 'MyWallpaperX/Modules/VideoLibrary/UI'
        shared = ROOT / 'MyWallpaperX/Shared/UI'
        fixtures = ROOT / 'script/tests/fixtures'
        support = (ui / 'AppKitLibraryGridSupport.swift').read_text()
        provider = support[support.index('enum VideoLibraryThumbnailStore {'):]
        # Reuse only the existing model/controlled asset-validation leaves. The
        # complete card (including its real hierarchy/events) replaces no method.
        leaves = (fixtures / 'library/VideoThumbnailPrefetchChecks.swift').read_text().split('@main struct VideoThumbnailPrefetchChecks {')[0]
        leaves = with_actual_video_cache_paths(ROOT, leaves)
        card = re.sub(r"\bprivate\s+", "", (ui / 'AppKitLibraryGridItemView.swift').read_text())
        with tempfile.TemporaryDirectory(prefix='mwx-video-card-interaction-', dir='/private/tmp') as directory:
            work = Path(directory)
            actual = work / 'ActualCard.swift'
            actual.write_text(leaves + '\n' + provider + '\n' + card)
            sources = [actual, ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift", shared.parent / 'VideoStillFrame.swift', ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryControlStyle.swift', ROOT / 'MyWallpaperX/Shared/Components/WallpaperCardInteractionView.swift',
                       ROOT / 'MyWallpaperX/Shared/Components/WallpaperCardSupportViews.swift',
                       ROOT / 'MyWallpaperX/Shared/Components/WallpaperCardControlsView.swift', fixtures / 'library/VideoCardInteractionHarness.swift',
                       fixtures / 'ui/GridCardInteractionChecks.swift', fixtures / 'shared/NativeAppHarness.swift',
                       *[ROOT / 'MyWallpaperX/Core/Thumbnails' / name for name in [
                           'GridThumbnailDecoder.swift', 'DecodedThumbnailMemoryCache.swift', 'ThumbnailCache.swift']],
                       *[shared / name for name in [
                           'AppearanceAwareContainerView.swift', 'NSViewExtensions.swift',
                           'UIInteractionAnimation.swift', 'WallpaperGridScrollView.swift',
                           'BoxSelectionState.swift', 'GridThumbnailPrefetchDemand.swift']]]
            sources += [ROOT / 'MyWallpaperX' / path for path in [
                'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift',
                'Shared/Components/WallpaperLibraryGridMetrics.swift', 'Shared/UI/GridCardTransitionController.swift', 'Shell/WallpaperLibraryGridController.swift', 'Shell/WallpaperLibraryCollectionView.swift']]
            sources.append(fixtures / 'ui/WallpaperLibraryGridCardReflowChecks.swift')
            binary = prepare_native_app(work, 'VideoCardInteractionChecks')
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = run_native_app(binary, timeout=30, proof_environment="MWX_VIDEO_PREFETCH_PROOF_DIR")
            if proof := os.environ.get("MWX_VIDEO_PREFETCH_PROOF_DIR"):
                target = Path(proof); target.mkdir(parents=True, exist_ok=True)
                (target / "whole-card-interaction-build.log").write_text(build.stdout + build.stderr)
                (target / "whole-card-interaction.json").write_text(run.stdout)
                (target / "whole-card-interaction-runtime.log").write_text(run.stderr)
            # LaunchServices reports launcher status; this added group does not
            # replace either pre-existing direct-child exit assertion.
            self.assertEqual(run.launch_returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 17)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            reflow = run_native_app(binary, ["--card-reflow"], timeout=30)
            self.assertEqual(reflow.launch_returncode, 0, reflow.stdout + reflow.stderr)
            if proof := os.environ.get("MWX_VIDEO_PREFETCH_PROOF_DIR"):
                (Path(proof) / "reflow.json").write_text(reflow.stdout)
                (Path(proof) / "reflow-runtime.log").write_text(reflow.stderr)
            reflow_checks = json.loads(reflow.stdout)
            self.assertEqual(len(reflow_checks), 17)
            for name, passed in reflow_checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, reflow.stderr)


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('ffmpeg'),
                     'macOS and ffmpeg owned fixture generator required')
class VideoThumbnailGeneratorTests(unittest.TestCase):
    def test_generated_thumbnail_completion_reaches_waiting_card_and_replaces_stale_pixels(self):
        self._run_generated_delivery()

    def test_successful_visible_repair_reaches_the_same_settled_cards(self):
        self._run_generated_delivery('--visible-repair')

    def test_status_cover_uses_provider_final_and_real_ready_subscription(self):
        self._run_generated_delivery('--status-cover')

    def _run_generated_delivery(self, mode=None):
        proof = os.environ.get('MWX_VIDEO_PREFETCH_PROOF_DIR')
        with tempfile.TemporaryDirectory(prefix='mwx-video-generated-delivery-', dir='/private/tmp') as directory:
            work = Path(directory); inputs = work / 'inputs'; inputs.mkdir()
            home = work / 'home'; home.mkdir()
            self._generate_revision_pair(inputs / 'A.mov', inputs / 'B.mov',
                                         size='896x504' if mode == '--visible-repair' else '512x288')
            sources, hashes = prepare_video_generated_delivery_sources(ROOT, work)
            compiled_hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
            binary = work / 'delivery'
            command = ['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-D', 'DEBUG', '-parse-as-library',
                *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)]
            build = subprocess.run(command, capture_output=True, text=True, timeout=150)
            target = Path(proof) / (mode.removeprefix('--') if mode else 'generated-delivery') if proof else None
            if target:
                target.mkdir(parents=True, exist_ok=True)
                for source in sources: shutil.copy2(source, target / source.name)
                (target / 'compile.json').write_text(json.dumps({'command': command, 'returncode': build.returncode,
                    'stdout': build.stdout, 'stderr': build.stderr, 'sourceSHA256': hashes, 'compiledSHA256': compiled_hashes,
                    'mediaSHA256': {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs.glob('*.mov')}}, indent=2))
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), str(inputs), *([mode] if mode else [])], capture_output=True, text=True, timeout=75,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if target:
                (target / 'runtime.json').write_text(json.dumps({'returncode': run.returncode,
                    'stdout': run.stdout, 'stderr': run.stderr}, indent=2))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            facts = json.loads(run.stdout)
            print('VIDEO GENERATED DELIVERY FACTS ' + json.dumps(facts, sort_keys=True))
            self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})
            self.assertEqual(compiled_hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in compiled_hashes})
            for group in ['controls', 'checks']:
                self.assertTrue(facts[group])
                for name, passed in facts[group].items():
                    with self.subTest(group=group, name=name): self.assertIs(passed, True, facts)

    def _generate_revision_pair(self, red: Path, blue: Path, *, size='512x288'):
        for path, color in [(red, 'red'), (blue, 'blue')]:
            generated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
                f'color=c={color}:s={size}:r=2', '-t', '2', '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
                '-preset', 'fast', '-threads', '1', str(path)], capture_output=True, text=True, timeout=20)
            self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
        final_size = max(red.stat().st_size, blue.stat().st_size) + 8
        time_ns = 1_730_000_000_123_456_789
        for path in [red, blue]:
            atom_size = final_size - path.stat().st_size
            with path.open('ab') as stream:
                stream.write(struct.pack('>I4s', atom_size, b'free'))
                stream.write(bytes(atom_size - 8))
            os.utime(path, ns=(time_ns, time_ns))
        self.assertEqual(red.stat().st_size, blue.stat().st_size)
        self.assertEqual(red.stat().st_mtime_ns, blue.stat().st_mtime_ns)
        self.assertNotEqual(red.stat().st_ino, blue.stat().st_ino)

    def test_adaptive_generator_upgrades_inflight_and_caps_native_size(self):
        proof = os.environ.get('MWX_VIDEO_THUMBNAIL_GENERATOR_PROOF_DIR')
        with tempfile.TemporaryDirectory(prefix='mwx-video-adaptive-', dir='/private/tmp') as directory:
            work = Path(directory); home = work / 'home'; home.mkdir()
            for name, size in [('large', '1280x720'), ('small', '512x288')]:
                generated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
                    'testsrc2=size=' + size + ':rate=2', '-t', '2', '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
                    '-preset', 'fast', '-threads', '1', str(work / (name + '.mp4'))],
                    capture_output=True, text=True, timeout=20)
                self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
            rotated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-display_rotation:v:0', '90', '-i', str(work / 'large.mp4'),
                '-c', 'copy', str(work / 'rotated90.mp4')],
                capture_output=True, text=True, timeout=20)
            self.assertEqual(rotated.returncode, 0, rotated.stdout + rotated.stderr)
            sources, hashes = prepare_video_thumbnail_generator_sources(ROOT, work)
            compiled_hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources}
            command = ['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-D', 'DEBUG', '-parse-as-library',
                *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(work / 'adaptive')]
            build = subprocess.run(command, capture_output=True, text=True, timeout=150)
            target = Path(proof) / 'adaptive' if proof else None
            if target:
                target.mkdir(parents=True, exist_ok=True)
                for source in sources: shutil.copy2(source, target / source.name)
                (target / 'compile.json').write_text(json.dumps({'command': command, 'returncode': build.returncode,
                    'stdout': build.stdout, 'stderr': build.stderr, 'sourceSHA256': hashes, 'compiledSHA256': compiled_hashes,
                    'mediaSHA256': {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in work.glob('*.mp4')}}, indent=2))
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(work / 'adaptive'), str(work), '--adaptive'], capture_output=True, text=True, timeout=75,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if target:
                (target / 'runtime.json').write_text(json.dumps({'returncode': run.returncode,
                    'stdout': run.stdout, 'stderr': run.stderr}, indent=2))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            facts = json.loads(run.stdout)
            print('VIDEO ADAPTIVE QUALITY FACTS ' + json.dumps(facts, sort_keys=True))
            for name, passed in facts['checks'].items():
                with self.subTest(name=name): self.assertIs(passed, True, facts)
            self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})
            self.assertEqual(compiled_hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in compiled_hashes})

    def test_real_generator_cache_aliases_clear_generation_and_jpeg_results(self):
        proof = os.environ.get('MWX_VIDEO_THUMBNAIL_GENERATOR_PROOF_DIR')
        with tempfile.TemporaryDirectory(prefix='mwx-video-generator-', dir='/private/tmp') as directory:
            root = Path(directory)
            clip = root / 'owned.mp4'
            generated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi',
                '-i', 'testsrc2=size=512x288:rate=2', '-t', '2', '-c:v', 'libx264',
                '-pix_fmt', 'yuv420p', '-crf', '20', '-preset', 'fast', '-threads', '1', str(clip)],
                capture_output=True, text=True, timeout=15)
            self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
            configuration_results = []
            for configuration, flags in [('debug', ['-D', 'DEBUG']), ('release', ['-O', '-whole-module-optimization'])]:
                with self.subTest(configuration=configuration):
                    work = root / configuration; work.mkdir()
                    home = work / 'home'; home.mkdir()
                    for name in ['first.mp4', 'renamed.mp4', 'stale.mp4', 'clear.mp4']:
                        shutil.copyfile(clip, work / name)
                    (work / 'invalid.mp4').write_bytes(b'owned invalid video fixture')
                    self._generate_revision_pair(work / 'revision.mp4', work / 'revision-next.mp4')
                    sources, hashes = prepare_video_thumbnail_generator_sources(ROOT, work)
                    binary = work / 'generator'
                    command = ['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, *flags, '-parse-as-library',
                        *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)]
                    compiled = subprocess.run(command, capture_output=True, text=True, timeout=150)
                    if proof:
                        output = Path(proof) / configuration; output.mkdir(parents=True, exist_ok=True)
                        (output / 'compile.json').write_text(json.dumps({'command': command, 'returncode': compiled.returncode,
                            'stdout': compiled.stdout, 'stderr': compiled.stderr, 'inputSHA256': hashes,
                            'clipSHA256': hashlib.sha256(clip.read_bytes()).hexdigest(),
                            'observation': 'Original path and SHA entry calls counted; real AV entry paused/observed, its complete body preserved.'}, indent=2))
                        for source in sources: shutil.copy2(source, output / source.name)
                    self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
                    run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=90,
                        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
                    if proof:
                        (output / 'runtime.json').write_text(json.dumps({'returncode': run.returncode,
                            'stdout': run.stdout, 'stderr': run.stderr}, indent=2))
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                    result = json.loads(run.stdout)
                    self.assertTrue(result['checks'])
                    for name, passed in result['checks'].items():
                        with self.subTest(configuration=configuration, check=name): self.assertIs(passed, True, result)
                    self.assertEqual(result['work'], {'coldThreeRequests': {'normalizations': 3, 'hashes': 3},
                        'memoryHit': {'normalizations': 1, 'hashes': 1}, 'diskHit': {'normalizations': 1, 'hashes': 1},
                        'resolvedDisk': {'normalizations': 1, 'hashes': 1}})
                    self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})
                    configuration_results.append(result)
            self.assertEqual(configuration_results[0], configuration_results[1])


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('ffmpeg'),
                     'macOS and ffmpeg owned fixture generator required')
class VideoStaticFramePipelineTests(unittest.TestCase):
    def test_actual_static_worker_queue_retarget_generation_sync_and_removal(self):
        proof = os.environ.get('MWX_VIDEO_STATIC_FRAME_PROOF_DIR')
        with tempfile.TemporaryDirectory(prefix='mwx-video-static-frame-', dir='/private/tmp') as directory:
            root = Path(directory)
            seeds = []
            for name, filters in [('a', []), ('b', ['-vf', 'hue=h=120'])]:
                seed = root / (name + '.mp4'); seeds.append(seed)
                generated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi',
                    '-i', 'testsrc2=size=512x288:rate=2', '-t', '2', *filters, '-c:v', 'libx264',
                    '-pix_fmt', 'yuv420p', '-crf', '20', '-preset', 'fast', '-threads', '1', str(seed)],
                    capture_output=True, text=True, timeout=15)
                self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
            seed = root / 'four-k.mp4'; seeds.append(seed)
            generated = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi',
                '-i', 'testsrc2=size=3840x2160:rate=1', '-t', '2', '-c:v', 'libx264',
                '-pix_fmt', 'yuv420p', '-crf', '24', '-preset', 'fast', '-threads', '1', str(seed)],
                capture_output=True, text=True, timeout=25)
            self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
            results = []
            for configuration, flags in [('debug', ['-D', 'DEBUG']), ('release', ['-O', '-whole-module-optimization'])]:
                work = root / configuration; work.mkdir()
                home = work / 'home'; home.mkdir()
                for seed in seeds: shutil.copy2(seed, work / seed.name)
                (work / 'invalid.mp4').write_bytes(b'owned corrupt static frame source')
                sources, hashes = prepare_video_static_frame_sources(ROOT, work)
                binary = work / 'static-frame'
                command = ['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, *flags, '-parse-as-library',
                    *map(str, sources), '-module-cache-path', str(work / 'modules'), '-o', str(binary)]
                built = subprocess.run(command, capture_output=True, text=True, timeout=150)
                output = Path(proof) / configuration if proof else None
                if output:
                    output.mkdir(parents=True, exist_ok=True)
                    (output / 'compile.json').write_text(json.dumps({'command': command,
                        'returncode': built.returncode, 'stdout': built.stdout, 'stderr': built.stderr,
                        'inputs': hashes, 'seedSHA256': [hashlib.sha256(s.read_bytes()).hexdigest() for s in seeds]}, indent=2))
                    for source in sources: shutil.copy2(source, output / source.name)
                self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=90,
                    env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
                if output:
                    (output / 'runtime.json').write_text(json.dumps({'returncode': run.returncode,
                        'stdout': run.stdout, 'stderr': run.stderr}, indent=2))
                self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                result = json.loads(run.stdout)
                self.assertTrue(result['checks'])
                for name, passed in result['checks'].items():
                    with self.subTest(configuration=configuration, check=name): self.assertIs(passed, True, result)
                self.assertEqual(result['work'], {
                    'scheduleTwoSynchronousMisses': {'normalizations': 2, 'hashes': 0},
                    'systemSyncSynchronousMiss': {'normalizations': 1, 'hashes': 1}})
                self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})
                results.append(result)
            self.assertEqual(results[0], results[1])


if __name__ == '__main__':
    unittest.main()
