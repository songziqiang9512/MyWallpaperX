"""The full window toolbar with native menus and real multiselect query state.

Commands and remote controls are recording leaves; their transaction/media
contracts have separate gates. This does not exercise a full App window.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.support.native_app_harness import prepare_native_app, run_native_app
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]


class LibraryWindowToolbarTests(unittest.TestCase):
    def test_native_menu_toolbar_and_fixed_page_query_routing(self):
        relative = [
            'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift',
            'Core/OnlineImages/OnlineImageModels.swift',
            'Core/LibraryCollections/UserCollectionsStore.swift', 'Core/LibraryCollections/UserCollectionsController.swift',
            'Core/LibraryCollections/WallpaperLibraryQuery.swift', 'Shell/WallpaperLibraryPresentation.swift',
            'App/MainWindow/Toolbar/BrowseSearchVisibility.swift',
            'Shared/Components/ActionMenuItem.swift', 'Shared/Components/WallpaperLibraryControlStyle.swift', 'Shared/Components/WallpaperLibraryGridMetrics.swift',
            'Shared/Components/WallpaperLibraryZoomControl.swift', 'Shared/UI/UIInteractionAnimation.swift', 'App/MainWindow/Toolbar/WallpaperLibraryWindowToolbar.swift',
            'Shared/UI/WallpaperFilterPanelController.swift', 'Shared/UI/ToolbarMenuPopover.swift',
        ]
        paths = [Path(os.environ.get('MWX_LIBRARY_TOOLBAR_SOURCE', ROOT / 'MyWallpaperX' / name))
                 if name == 'App/MainWindow/Toolbar/WallpaperLibraryWindowToolbar.swift' else ROOT / 'MyWallpaperX' / name for name in relative]
        paths.append(ROOT / 'script/tests/fixtures/shared/NativeAppHarness.swift')
        paths.append(ROOT / 'script/tests/fixtures/ui/NativeFilterPanelSnapshot.swift')
        paths.append(ROOT / 'script/tests/fixtures/ui/ToolbarMenuAnchorChecks.swift')
        fixture = ROOT / 'script/tests/fixtures/ui/LibraryWindowToolbarHarness.swift'
        catalog = ROOT / 'MyWallpaperX/Resources/Localizable.xcstrings'
        sheet = ROOT / 'MyWallpaperX/Shared/UI/WallpaperLibrarySheetPresentation.swift'
        pixabay = ROOT / 'MyWallpaperX/Modules/Pixabay/UI/PixabayBrowseControls.swift'
        pixabay_source = pixabay.read_text()
        layout_start = pixabay_source.index('    let pixabayIdentifiers:')
        pixabay_layout = pixabay_source[layout_start:pixabay_source.index('\n    ]', layout_start) + len('\n    ]')]
        commands = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift'
        command_source = commands.read_text()
        selection = declaration(command_source, '    var selection: [WallpaperContentItem] {')
        selection = selection.replace('{', '{\n        selectionReads += 1', 1)
        selection += '\n' + declaration(command_source, '    var canToggleSelection: Bool {')
        selection += '\n' + declaration(command_source, '    func toggleSelectionMode()')
        observed = paths + [commands, sheet, fixture, catalog, pixabay, Path(__file__).resolve(), ROOT / 'script/tests/support/native_app_harness.py']
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed}
        with tempfile.TemporaryDirectory(prefix='mwx-window-toolbar-', dir='/private/tmp') as directory:
            work = Path(directory)
            copies = []
            for path in paths:
                copied = work / path.name
                if path.name == 'WallpaperLibraryWindowToolbar.swift':
                    source = path.read_text()
                    for name in ('makeFilterPanel',):
                        marker = '    private func ' + name + '('
                        self.assertEqual(source.count(marker), 1)
                        source = source.replace(marker, '    func ' + name + '(', 1)
                    copied.write_text(source)
                elif path.name == 'ToolbarMenuPopover.swift':
                    source = path.read_text()
                    call = '        menu.popUp(positioning: nil, at: point, in: anchor)'
                    self.assertEqual(source.count(call), 1)
                    copied.write_text(source.replace(call, '        ToolbarMenuAnchorProbe.record(point, in: anchor)\n' + call, 1))
                else:
                    shutil.copy2(path, copied)
                copies.append(str(copied))
            harness = work / 'Checks.swift'
            harness.write_text('import AppKit\n' + declaration(sheet.read_text(), '@MainActor enum WallpaperLibrarySheetPresentation') + '\n'
                + declaration(sheet.read_text(), '@MainActor class WallpaperLibraryModalPanel:') + '\n'
                + declaration(sheet.read_text(), '@MainActor enum TrailingPanelMetrics') + '\n'
                + declaration(pixabay.read_text(), 'extension NSToolbarItem.Identifier {') + '\n'
                + fixture.read_text().replace('// ACTUAL_PIXABAY_IDENTIFIERS', pixabay_layout)
                    .replace('    // ACTUAL_SELECTION_COMMANDS', selection))
            binary = prepare_native_app(work, 'LibraryWindowToolbar')
            resources = binary.parents[1] / 'Resources'
            resources.mkdir()
            subprocess.run(['xcrun', 'xcstringstool', 'compile', str(catalog), '--language', 'zh-Hans',
                            '--output-directory', str(resources)], check=True, capture_output=True, timeout=20)
            built = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *copies, str(harness), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            try:
                ran = run_native_app(binary, [str(work), "-AppleLanguages", "(zh-Hans)"], timeout=35)
            finally:
                if output := os.environ.get('MWX_LIBRARY_TOOLBAR_PROOF_DIR'):
                    proof = Path(output); proof.mkdir(parents=True, exist_ok=True)
                    for name in ('native-app.stdout', 'native-app.stderr', 'native-app.pid'):
                        if (work / name).exists(): shutil.copy2(work / name, proof / name)
                    (proof / 'inputs.json').write_text(json.dumps(hashes, indent=2))
            self.assertEqual(ran.launch_returncode, 0, ran.stdout + ran.stderr)
            self.assertTrue(ran.stdout.strip(), ran.stderr)
            checks = json.loads(ran.stdout)
            self.assertGreaterEqual(len(checks), 25)
            print(json.dumps(checks, sort_keys=True))
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, ran.stdout + ran.stderr)
            self.assertEqual(hashes, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed})


if __name__ == '__main__': unittest.main()
