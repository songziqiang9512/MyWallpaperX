"""Execute the production AppKit menu against observable command receivers."""
import pathlib
import subprocess
import tempfile
import unittest
from script.tests.ui.test_ui_library_algorithms import declaration
ROOT = pathlib.Path(__file__).resolve().parents[3]
class SteamItemMenuTests(unittest.TestCase):
    def test_menu_rechecks_identity_and_state_at_dispatch(self):
        with tempfile.TemporaryDirectory(prefix='mwx-item-menu-', dir='/private/tmp') as folder:
            binary = pathlib.Path(folder) / 'menu'
            grid = (ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserGridView.swift').read_text()
            source = pathlib.Path(folder) / 'Checks.swift'
            fixture = (ROOT / 'script/tests/fixtures/steam/SteamItemMenuHarness.swift').read_text()
            commands = (ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift').read_text()
            composition = (ROOT / 'script/tests/fixtures/ui/WallpaperLibraryMenuCompositionChecks.swift').read_text()
            composition = composition.replace('// ACTUAL_LIBRARY_FAVORITE_STATE', declaration(commands, 'nonisolated struct WallpaperLibraryFavoriteActionState'))
            composition = composition.replace('// ACTUAL_LIBRARY_FAVORITE_FACTORY', declaration(commands, '    func makeFavoriteAction('))
            composition = composition.replace('// ACTUAL_LIBRARY_CONTEXT_MENU', declaration(commands, '    func contextMenu('))
            open_with = (ROOT / 'MyWallpaperX/Shared/UI/WallpaperOpenWithMenu.swift').read_text()
            self.assertEqual(open_with.count('NSWorkspace.shared'), 1)
            leaf = declaration((ROOT / 'script/tests/fixtures/ui/WallpaperOpenWithMenuChecks.swift').read_text(), '@MainActor final class OpenWithWorkspaceLeaf')
            source.write_text(fixture.replace('// ACTUAL_BROWSER_ITEM_MENU', declaration(grid, '    private func itemMenu('))
                + '\n' + composition + '\n' + leaf + '\n' + open_with.replace('NSWorkspace.shared', 'OpenWithWorkspaceLeaf.shared'))
            result = subprocess.run(['xcrun', 'swiftc', '-parse-as-library',
                str(ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/SteamWorkshopItemMenu.swift'),
                str(ROOT / 'MyWallpaperX/Shared/Components/ActionMenuItem.swift'),
                str(ROOT / 'MyWallpaperX/Shared/UI/FinderRevealCoordinator.swift'),
                str(source), '-o', str(binary)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('dispatch PASS', result.stdout)
