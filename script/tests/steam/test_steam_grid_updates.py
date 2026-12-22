"""Exercise production Steam snapshot transactions with real AppKit diffable grids."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.support.native_app_harness import native_app_session
from script.tests.ui.test_list_thumbnail_tint import STEAM_SOURCES, steam_source_projection

ROOT = Path(__file__).resolve().parents[3]
UI = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI'
SELECTION_SOURCES = [ROOT / 'MyWallpaperX/Models' / name for name in
                     ('WallpaperReference.swift', 'WallpaperContent.swift', 'WallpaperLibraryPage.swift')]
SELECTION_SOURCES += [UI / 'SteamWorkshopKeyboardCollectionView.swift',
                      ROOT / 'script/tests/fixtures/ui/WallpaperLibrarySelectionProbe.swift']


class SteamGridUpdateTests(unittest.TestCase):
    def test_remote_zoom_controls_dispatch_one_injected_page_command(self):
        steam = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI'
        pixabay = ROOT / 'MyWallpaperX/Modules/Pixabay/UI/PixabayBrowseControls.swift'
        shared = ROOT / 'MyWallpaperX/Shared/Components'
        fixture = ROOT / 'script/tests/fixtures/ui/RemoteZoomHarness.swift'
        inputs = [steam / 'SteamWorkshopBrowseControls.swift',
                  steam / 'SteamWorkshopBrowseControls+Configuration.swift', pixabay,
                  shared / 'WallpaperLibraryGridMetrics.swift', shared / 'WallpaperLibraryZoomControl.swift',
                  shared / 'ActionMenuItem.swift', fixture]
        digests = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
        declarations = []
        for name, state, setup, config in [
            ('SteamZoom', 'isSteamWorkshopMode', inputs[0], inputs[1]),
            ('PixabayZoom', 'isPixabayMode', pixabay, pixabay),
        ]:
            declarations.append(f'''@MainActor final class {name}: NSObject, ZoomProbe {{
                var makeZoomAction: ((Int) -> (() -> Void)?)?
                var {state} = true
                var active: Bool {{ get {{ {state} }} set {{ {state} = newValue }} }}
                let zoomToolbarItem = NSToolbarItem(itemIdentifier: .init("fixture-zoom"))
                {method(setup.read_text(), '    lazy var zoomControl:')}()
                {method(config.read_text(), '    func configureZoom(')}
            }}''')
        template = fixture.read_text().replace('// PRODUCTION_ZOOM_DECLARATIONS', '\n'.join(declarations))
        with tempfile.TemporaryDirectory(prefix='mwx-remote-zoom-', dir='/private/tmp') as folder:
            work = Path(folder)
            source = work / 'Zoom.swift'; source.write_text(template)
            binary = work / 'zoom'
            build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-default-isolation', 'MainActor',
                                    *map(str, inputs[3:6]), str(source), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                                   capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            facts = json.loads(run.stdout)
            self.assertEqual(len(facts), 28)
            for label, passed in facts.items():
                with self.subTest(label=label): self.assertTrue(passed, run.stdout + run.stderr)
            self.assertEqual(digests, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs})

    def test_other_flow_grids_use_viewport_and_resize_safely(self):
        paths = ['Pixabay/UI/AppKitPixabayBrowserGridView.swift']
        classes = []
        for index, path in [(2, paths[0])]:
            source = (ROOT / 'MyWallpaperX/Modules' / path).read_text()
            signatures = ['    override func layout(', '    private func updateLayoutItemSize(',
                          '    private func reportClipWidth(']
            signatures += ['    private func scheduleLayoutInvalidation('] if index == 1 else [
                '    private func scheduleLayoutItemSizeUpdate(']
            if index == 0:
                signatures += ['    private func calculateColumnCount(']
            classes.append(f'final class P{index}: Probe {{\n' + '\n'.join(
                method(source, signature) for signature in signatures) + ('\nfunc restoreAuthorReturnScrollIfNeeded() {}' if index == 1 else '') + '\n}')
        template = (ROOT / 'script/tests/fixtures/ui/GridViewportSizingHarness.swift').read_text()
        with tempfile.TemporaryDirectory(prefix='mwx-grid-viewport-', dir='/private/tmp') as folder:
            work = Path(folder)
            source = work / 'Sizing.swift'
            source.write_text(template.replace('// PRODUCTION_SIZING_CLASSES', '\n'.join(classes)))
            binary = work / 'sizing'
            inputs = [source, ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryGridMetrics.swift']
            build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *map(str, inputs),
                                    '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            if proof := os.environ.get('MWX_STEAM_GRID_PROOF_DIR'):
                Path(proof).mkdir(parents=True, exist_ok=True)
                (Path(proof) / 'all-grid-sizing.log').write_text(run.stdout + run.stderr)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('Live online browser sizing owner PASS', run.stdout)
            self.assertNotIn('not defined because', run.stderr)
            self.assertNotIn('UICollectionViewFlowLayoutBreakForInvalidSizes', run.stderr)

    def test_real_container_layout_and_page_replacement(self):
        with tempfile.TemporaryDirectory(prefix='mwx-steam-container-', dir='/private/tmp') as folder:
            work = Path(folder)
            source = work / 'ActualGrid.swift'
            # Only expose state for settling/geometry checks. Keep the real
            # provider, delegate, bindings and layout/snapshot scheduling.
            downloads = (UI.parent / 'Core/Downloads/SteamWorkshopService+DownloadAccessors.swift').read_text()
            lookups = method(downloads, '    func latestDownloadRecord(')
            owner = (UI.parent / 'Core/SteamWorkshopService.swift').read_text()
            projection = owner[owner.index('    private var gridDownloadPositions:'):owner.index('    var removingDownloadIDs:')]
            harness = work / 'Harness.swift'
            harness.write_text((ROOT / 'script/tests/fixtures/steam/SteamBrowserContainerHarness.swift').read_text()
                               .replace('    // PRODUCTION_DOWNLOAD_PROJECTION', projection))
            source.write_text((UI / 'AppKitSteamWorkshopBrowserGridView.swift').read_text().replace('private ', '')
                              + '\nextension SteamWorkshopService {\n' + lookups + '\n}\n')
            preview = work / 'ActualPreviewSources.swift'
            preview.write_text(steam_source_projection()[1])
            names = ['SteamWorkshopGridLayoutSupport.swift',
                     'SteamWorkshopGridKeyboardNavigation.swift', 'SteamWorkshopBrowserFooterSupport.swift',
                     'AppKitSteamWorkshopBrowserFooterComponents.swift']
            binary = work / 'container'
            sources = [ROOT / 'MyWallpaperX/Shared/UI/GridCardTransitionController.swift', ROOT / 'MyWallpaperX/Shared/UI/GridThumbnailPrefetchDemand.swift', ROOT / 'MyWallpaperX/Core/Thumbnails/GridThumbnailDecoder.swift', harness, source,
                       *[UI / name for name in names], ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryGridMetrics.swift',
                       ROOT / 'MyWallpaperX/Shared/UI/WallpaperGridScrollView.swift',
                       ROOT / 'MyWallpaperX/Shared/UI/WallpaperLibrarySheetPresentation.swift']
            sources.append(ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift")
            sources += [*STEAM_SOURCES, preview, ROOT / 'script/tests/fixtures/ui/ListThumbnailTintSteamModelLeaves.swift',
                        ROOT / 'MyWallpaperX/Shared/Components/ActionMenuItem.swift', *SELECTION_SOURCES]
            build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-default-isolation', 'MainActor',
                                    *map(str, sources), '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            proof = os.environ.get('MWX_STEAM_GRID_PROOF_DIR')
            if proof:
                Path(proof).mkdir(parents=True, exist_ok=True)
            with native_app_session():
                run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=40)
            if proof:
                (Path(proof) / 'container-runtime.log').write_text(run.stdout + run.stderr)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('checks 77 failures 0', run.stdout)
            for marker, count in (('SteamInsetFacts ', 17), ('SteamSelectionFacts ', 6)):
                line = next(line for line in run.stderr.splitlines() if line.startswith(marker))
                checks = json.loads(line.removeprefix(marker))
                self.assertEqual(len(checks), count)
                for name, passed in checks.items():
                    with self.subTest(name=name):
                        self.assertTrue(passed)
            self.assertNotIn('not defined because', run.stderr)
            self.assertNotIn('UICollectionViewFlowLayoutBreakForInvalidSizes', run.stderr)

    def test_coalesced_removals_and_native_reflow(self):
        browser = (UI / 'AppKitSteamWorkshopBrowserGridView.swift').read_text()
        browser_methods = '\n'.join(method(browser, signature) for signature in [
            '    private func applyItems(', '    private func applyPendingItemsIfReady(',
            '    func beginRouteTransition(', '    func clearForRouteTransition(',
            '    private func commitItems(', '    private func finishContentCommit(', '    private func refreshFooterState(',
            '    private func publishListThumbnailTint(', '    private func reloadVisibleMetadata(',
            '    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath)',
            '    private func ensureKeyboardFocus(', '    private func focusItem(', '    private nonisolated static func reference(',
            '    private func restoreScrollOffset(',
            '    private func restorePendingScrollOffsetIfReady(']).replace('private nonisolated static func reference(', 'nonisolated static func reference(')
        view = (UI / 'AppKitSteamWorkshopBrowserView.swift').read_text()
        clear = method(view, '    private func clearGridForAuthorTransition(').replace('private func ', 'func ', 1)
        # Use the two production publishers/sinks, including receive(on:), so
        # restoring data and offset in one turn exercises their real ordering.
        start = browser.index('        service.$displayedBrowserItems')
        end = browser.index('.store(in: &cancellables)', start) + len('.store(in: &cancellables)')
        bindings = browser[start:end]
        start = browser.index('        service.$pendingBrowserScrollRestoreOffset')
        end = browser.index('.store(in: &cancellables)', start) + len('.store(in: &cancellables)')
        bindings += '\n' + browser[start:end]
        start = browser.index('        Publishers.CombineLatest3(\n            service.$isLoadingMoreBrowserItems')
        end = browser.index('.store(in: &cancellables)', start) + len('.store(in: &cancellables)')
        bindings += '\n' + browser[start:end]
        template = (ROOT / 'script/tests/fixtures/steam/SteamGridUpdateHarness.swift').read_text()
        receipt = '\n'.join(line.replace('private var cardTransitionTicket', 'var cardTransitionTicket')
            for line in browser.splitlines() if line.startswith(('    private var routeTransition:', '    private var cardTransitionTicket:')))
        with tempfile.TemporaryDirectory(prefix='mwx-steam-grid-test-', dir='/private/tmp') as folder:
            work = Path(folder)
            source = work / 'Harness.swift'
            source.write_text(template.replace('// BROWSER_METHODS', browser_methods).replace('// BROWSER_BINDINGS', bindings)
                              .replace('// AUTHOR_CLEAR', clear).replace('// BROWSER_RECEIPT', receipt))
            binary = work / 'grids'
            preview = work / 'ActualPreviewSources.swift'
            preview.write_text(steam_source_projection()[1])
            sources = [ROOT / 'MyWallpaperX/Shared/UI/GridCardTransitionController.swift', ROOT / 'MyWallpaperX/Shared/UI/WallpaperGridScrollView.swift', UI / 'SteamWorkshopGridLayoutSupport.swift', UI / 'SteamWorkshopBrowserFooterSupport.swift',
                UI / 'AppKitSteamWorkshopBrowserFooterComponents.swift', ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryGridMetrics.swift', source]
            sources.append(ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift")
            sources += [*STEAM_SOURCES, preview, ROOT / 'script/tests/fixtures/ui/ListThumbnailTintSteamModelLeaves.swift',
                        *SELECTION_SOURCES]
            build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-default-isolation', 'MainActor', *map(str, sources),
                '-module-cache-path', str(work / 'modules'), '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / 'home'
            home.mkdir()
            with native_app_session():
                run = subprocess.run([str(binary)], env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                    capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            facts = json.loads(run.stdout)
            if proof := os.environ.get('MWX_STEAM_GRID_PROOF_DIR'):
                output = Path(proof)
                output.mkdir(parents=True, exist_ok=True)
                (output / 'checks.json').write_text(json.dumps(facts, indent=2) + '\n')
                (output / 'runtime.log').write_text(run.stderr)
            for name, passed in facts.items():
                with self.subTest(name=name):
                    self.assertTrue(passed)
            self.assertTrue(facts)


if __name__ == '__main__':
    unittest.main()
