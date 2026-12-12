"""Real Manager request/stage/commit, App provider dispatch and source-bound clocks.

Native renderer, provider file preparation, desktop workspace and Timer delivery
are controlled leaves. This does not render media or claim visual/runtime parity.
"""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.ui.test_imported_video_autoplay_gate import GATE_SOURCES, MANAGER, product_harness
from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]


class WallpaperLibraryPlaybackTests(unittest.TestCase):
    def test_typed_provider_dispatch_and_original_product_commit(self):
        source = product_harness()
        source = source.replace('static let shared=WallpaperManager()', 'static var shared=WallpaperManager()')
        source = source.replace('import Foundation', 'import AppKit\nimport Darwin\nimport Foundation', 1)
        source = source.replace('func isSwitchingPlaybackMode()->Bool{true}', 'func isSwitchingPlaybackMode()->Bool{mode != .loop}')
        source = source.replace('var autoSwitchEnabled=true,randomInterval=',
            'var loopPlayback=false,randomPlayback=false,sequentialPlayback=true\n        var volume:Double=100\n        var autoSwitchEnabled=true,randomInterval=')
        source = source.replace('func stopCurrentPlayback(){_ = beginPlaybackIntent();currentWallpaper=nil;pendingWallpaper=nil;isPlaying=false;stopAutoSwitchTimer()}', '')
        source = source.replace('@discardableResult func advanceLibraryPlayback(cause:WallpaperPlaybackCause)->Bool{timerFires += 1;return false}', '')
        source = source.replace('func restoreSystemDesktopWallpaperOnTermination(){Trace.values.append("restoreDesktop")}', '')
        schedule_stub = 'func scheduleRuntimeFrameSystemWallpaperSync(kind:WallpaperRuntimeKind,recordID:String){}'
        self.assertEqual(source.count(schedule_stub), 1)
        source = source.replace(schedule_stub, '', 1)
        fields = '''
    enum PlaybackMode { case loop, sequential, random }
    var mode:PlaybackMode { get { playbackMode() } set { applyPlaybackMode(newValue) } }
    func pathExists(_ path:String)->Bool{FileManager.default.fileExists(atPath:path)}
    func applySystemAudioSpectrumToEngine(){}
'''
        source = source.replace('@MainActor final class WallpaperManager: ObservableObject {',
                                '@MainActor final class WallpaperManager: ObservableObject {' + fields)
        manager_source = (MANAGER / 'WallpaperManager.swift').read_text()
        desktop_fields = declaration(manager_source, '    struct SystemDesktopWallpaper') + '''
    var systemDesktopWallpapers: [UInt32: SystemDesktopWallpaper] = [:]
    var didApplySystemStillThisRun = false
    var staticFrameCacheDirectory = URL(fileURLWithPath: "/private/tmp/unconfigured-desktop-cache")
    var thumbnailCacheDirectory = URL(fileURLWithPath: "/private/tmp/unconfigured-thumbnail-cache")
    let deletionQueue = DispatchQueue(label: "fixture.desktop-cache-deletion", qos: .utility)
    struct PreviewTasks {
        func clear(detaching: () -> Bool) -> Bool { detaching() }
    }
    let previewTasks = PreviewTasks()
'''
        source = source.replace('@MainActor final class WallpaperManager: ObservableObject {',
                                '@MainActor final class WallpaperManager: ObservableObject {' + desktop_fields)
        routing = (MANAGER / 'WallpaperManager+RuntimeSwitching.swift').read_text()
        application = (MANAGER / 'WallpaperManager+WallpaperApplication.swift').read_text()
        removal = (MANAGER / 'WallpaperManager+Removal.swift').read_text()
        navigation = (MANAGER / 'WallpaperManager+PlaybackControl.swift').read_text()
        playback_settings = (MANAGER / 'WallpaperManager+PlaybackSettings.swift').read_text()
        navigation_method = declaration(navigation, '    func navigateLibraryPlayback(')
        # Control only the RNG leaf; the actual Manager, navigator and sequence choose and commit.
        navigation_method = navigation_method.replace('Int.random(in: 0..<$0)', 'ManualNavigationChoice.choose($0)')
        methods = '\n'.join([
            declaration(application, '    func setAsWallpaper('),
            declaration(removal, '    func clearCurrentWallpaperReference('),
            declaration(removal, '    func stopCurrentPlayback('),
            declaration(routing, '    func prepareSceneDownloadRemoval('),
            declaration(routing, '    private func sceneSelection('),
            declaration(routing, '    func switchLost('),
            declaration(routing, '    func setWebWallpaper('),
            declaration(routing, '    func setSceneWallpaper('),
            declaration(routing, '    func handleLibraryPlaybackPause('),
            declaration(navigation, '    var librarySequenceMode:'),
            navigation_method,
            declaration(navigation, '    func advanceLibraryPlayback('),
            declaration(navigation, '    func updateLibraryPlaybackSource('),
        ])
        methods += '\n' + '\n'.join(declaration(playback_settings, signature) for signature in (
            '    func setLoopPlaybackEnabled(', '    func setRandomPlaybackEnabled(',
            '    func setSequentialPlaybackEnabled(', '    func normalizePlaybackSettings(',
            '    func playbackMode(', '    func applyPlaybackMode(', '    func syncAutoSwitchPlaybackPolicy('))
        still = declaration(routing, '    func setStaticWallpaper(')
        self.assertEqual(still.count('NSWorkspace.shared'), 1)
        self.assertEqual(still.count('NSScreen.screens'), 1)
        still = still.replace('NSWorkspace.shared', 'DesktopLeaf.shared').replace('NSScreen.screens', 'DesktopLeaf.screens')
        methods += '\n' + still
        desktop_methods = '\n'.join(declaration(application, signature) for signature in (
            '    func rememberSystemDesktopWrite(', '    func restoreSystemDesktopWallpaperOnTermination(',
            '    var protectedSystemDesktopURLs:', '    func clearUnprotectedStaticFrameFiles(',
            '    @discardableResult\n    private func applySourceImageDirectly(', '    private func removePreviousDesktopCopies('))
        # Only the native workspace/display boundary and private test visibility
        # change. All ownership, rollback and restoration policy is production.
        desktop_methods = desktop_methods.replace('NSWorkspace.shared', 'DesktopLeaf.shared').replace(
            'NSScreen.screens', 'DesktopLeaf.screens').replace('on screen: NSScreen', 'on screen: DesktopScreen')
        for name in ('applySourceImageDirectly', 'removePreviousDesktopCopies'):
            marker = '    private func ' + name + '('
            self.assertEqual(desktop_methods.count(marker), 1)
            desktop_methods = desktop_methods.replace(marker, '    func ' + name + '(', 1)
        schedule = declaration(application, '    func scheduleRuntimeFrameSystemWallpaperSync(')
        for original, controlled in (
            ('DispatchQueue.global(qos: .utility).async { [weak self] in', 'RuntimeFrameDelivery.utility { [weak self] in'),
            ('DispatchQueue.main.async { [weak self] in', 'RuntimeFrameDelivery.main { [weak self] in'),
            ('DispatchQueue.main.asyncAfter(\n            deadline: .now() + Self.runtimeFrameSyncDelay,\n            execute: workItem\n        )',
             'RuntimeFrameDelivery.after(delay: Self.runtimeFrameSyncDelay, execute: workItem)'),
        ):
            self.assertEqual(schedule.count(original), 1)
            schedule = schedule.replace(original, controlled, 1)
        set_desktop = declaration(application, '    private func setDesktopWallpaper(')
        copy_leaf = 'try FileManager.default.copyItem(at: sourceURL, to: desktopCopyURL)'
        self.assertEqual(set_desktop.count(copy_leaf), 1)
        set_desktop = set_desktop.replace(copy_leaf, 'try RuntimeFrameDelivery.copy(sourceURL, to: desktopCopyURL)', 1)
        desktop_methods += '\n' + '\n'.join([
            declaration(application, '    enum RuntimeFrameSyncKind'),
            next(line for line in application.splitlines() if line.startswith('    private static let runtimeFrameSyncDelay:')),
            schedule, set_desktop,
            declaration(application, '    private func activeRuntimeMatchesFrameSyncTarget('),
            declaration(application, '    private func applyRuntimeSyncFrameFile('),
            declaration(application, '    private func persistRuntimeSyncFrame('),
        ])
        persistence_path = MANAGER / 'WallpaperManager+Persistence.swift'
        desktop_methods += '\n' + declaration(persistence_path.read_text(), '    func clearPreviewCacheArtifacts(')
        cleanup_marker = '    private func removeFileIfExists('
        cleanup = declaration(removal, cleanup_marker)
        self.assertEqual(cleanup.count(cleanup_marker), 1)
        desktop_methods += '\n' + cleanup.replace(cleanup_marker, '    func removeFileIfExists(', 1)
        methods += '\n' + desktop_methods
        source += '\nextension WallpaperManager {\n' + methods + '\n}\n'
        # Keep the original Timer callback and all admission checks. Replace
        # scheduling/delivery only so a cancelled callback can be forced late.
        source = source.replace('var autoSwitchTimer:Timer?', 'var autoSwitchTimer:DeliveryTimer?')
        source = source.replace('let timer = Timer(timeInterval:', 'let timer = DeliveryTimer(timeInterval:')
        source = source.replace('RunLoop.main.add(timer, forMode: .common)', 'DeliveryTimer.add(timer)')
        fixture_path = ROOT / 'script/tests/fixtures/WallpaperLibraryPlaybackHarness.swift'
        desktop_fixture = ROOT / 'script/tests/fixtures/SystemDesktopWallpaperChecks.swift'
        support_path = MANAGER / 'WallpaperLibrarySupport.swift'
        fixture = declaration(support_path.read_text(), 'struct WallpaperDeletionFailure') + '\n'
        host_path = ROOT / 'MyWallpaperX/Core/SteamWorkshopWeb/Host/WebWallpaperHostTypes.swift'
        context_path = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopWebResolvedRuntimeModelTypes.swift'
        host = host_path.read_text()
        fixture += declaration(context_path.read_text(), 'nonisolated struct ResolvedWebPlaybackContext') + '\n'
        fixture += host[host.index('nonisolated struct WebWallpaperResourceGrant'):host.index('    nonisolated struct WebWallpaperRuntimeState')] + '}\n'
        fixture += fixture_path.read_text() + '\n' + desktop_fixture.read_text()
        desktop_call = '        checks.merge(try runSystemDesktopWallpaperChecks(root: root), uniquingKeysWith: { _, newer in newer })'
        self.assertEqual(fixture.count(desktop_call), 1)
        fixture = fixture.replace(desktop_call, desktop_call + '\n        checks.merge(try runRuntimeFrameSystemWallpaperChecks(root: root), uniquingKeysWith: { _, newer in newer })', 1)
        app = ROOT / 'MyWallpaperX/App/WallpaperLibraryPlaybackRouting.swift'
        navigator = ROOT / 'MyWallpaperX/App/CrossRuntimeWallpaperNavigator.swift'
        observed = [*GATE_SOURCES, MANAGER / 'WallpaperManager.swift', MANAGER / 'WallpaperManager+RuntimeSwitching.swift',
            MANAGER / 'WallpaperManager+WallpaperApplication.swift', MANAGER / 'WallpaperManager+Removal.swift',
            MANAGER / 'WallpaperManager+PlaybackControl.swift', MANAGER / 'WallpaperManager+PlaybackSettings.swift',
            persistence_path, support_path, host_path, context_path, app, navigator, fixture_path, desktop_fixture, Path(__file__),
            ROOT / 'script/tests/ui/test_imported_video_autoplay_gate.py']
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed}
        with tempfile.TemporaryDirectory(prefix='mwx-library-playback-', dir='/private/tmp') as temporary:
            work = Path(temporary)
            paths = []
            for original in [*GATE_SOURCES,
                             ROOT / 'MyWallpaperX/Core/OnlineImages/OnlineImageModels.swift',
                             ROOT / 'MyWallpaperX/Core/OnlineImages/OnlineImageContentProjection.swift',
                             ROOT / 'script/tests/fixtures/OnlineImageLibraryAppStub.swift',
                             ROOT / 'MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift', app, navigator]:
                copied = work / original.name
                copied.write_bytes(original.read_bytes()); paths.append(str(copied))
            harness = work / 'Harness.swift'; harness.write_text(source + '\n' + fixture)
            binary = work / 'checks'
            built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                *paths, str(harness), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            media = work / 'media'; media.mkdir()
            ran = subprocess.run([str(binary), str(media)], capture_output=True, text=True, timeout=20)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            checks = json.loads(ran.stdout)
            self.assertGreaterEqual(len(checks), 20)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))
        self.assertEqual(hashes, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed})


if __name__ == '__main__': unittest.main()
