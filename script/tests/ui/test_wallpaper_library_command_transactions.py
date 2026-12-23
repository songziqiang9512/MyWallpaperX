"""Real primary-action factory, native action dispatch and async SQLite Undo.

Commands use controlled source/page/renderer leaves. This does not drive a full
Shell, user library, media renderer or present a real modal sheet.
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
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS
from script.tests.ui.test_wallpaper_library_query import instrument_catalog_preparations

from script.tests.support.native_app_harness import prepare_native_app
from script.tests.ui.test_main_menu_commands import CATALOG, compile_menu_catalog

ROOT = Path(__file__).resolve().parents[3]


class WallpaperLibraryCommandTransactionsTests(unittest.TestCase):
    def test_native_fixed_action_and_real_organization_undo(self):
        paths = [ROOT / 'MyWallpaperX' / p for p in (
            'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift',
            'Core/OnlineImages/OnlineImageModels.swift', 'Core/OnlineImages/OnlineImageContentProjection.swift',
            'Models/WallpaperSourceImportResult.swift',
            'Core/LibraryCollections/UserCollectionsStore.swift', 'Core/LibraryCollections/UserCollectionsController.swift',
            'Core/LibraryCollections/WallpaperLibraryQuery.swift',
            'Shell/WallpaperLibraryPresentation.swift',
            'Core/PlaybackControl/WallpaperRuntimeSwitch.swift', 'Core/PlaybackControl/PlaybackSwitchTransaction.swift',
            'Core/PlaybackControl/WallpaperPlaybackSequence.swift', 'Shared/Components/ActionMenuItem.swift',
            'Shared/Components/WallpaperLibrarySymbols.swift',
            'Shared/UI/Inspector/WallpaperInspectorActions.swift',
            'App/Library/WallpaperLibraryRelationshipUndo.swift')]
        commands = (ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift').read_text()
        paths.append(ROOT / 'script/tests/fixtures/library/OnlineImageLibraryAppStub.swift')
        factory = '\n'.join(declaration(commands, signature) for signature in (
            '    func makePrimaryAction(', '    func makeApplyAction(', '    func stop(', '    func playDisplayed(',
            '    nonisolated static func randomDisplayedIndex('))
        fixture = (ROOT / 'script/tests/fixtures/ui/WallpaperLibraryCommandTransactionsHarness.swift').read_text()
        # The unrelated published-state UI leaf does no I/O in removal tests;
        # actual publication/leases have their own production integration gate.
        fixture += """
@MainActor final class ScreenSaverIntegration {
    static let shared = ScreenSaverIntegration()
    struct Content { let sourceIdentity: String? }
    struct Configuration { let content: Content? }
    var configuration: Configuration?
}
"""
        fixture = fixture.replace('// ACTUAL_PRIMARY_FACTORY', factory)
        fixture = fixture.replace('// ACTUAL_PLAYLIST_MENU', declaration(commands, '    func makePlaylistMenu('))
        fixture = fixture.replace('// ACTUAL_FAVORITE_STATE', declaration(commands, 'nonisolated struct WallpaperLibraryFavoriteActionState'))
        fixture = fixture.replace('// ACTUAL_CARD_STATE', declaration(commands, 'nonisolated struct WallpaperLibraryCardStateProjection'))
        fixture = fixture.replace('// ACTUAL_FAVORITE_COMMANDS', '\n'.join(declaration(commands, signature) for signature in (
            '    var selection: [WallpaperContentItem]', '    var canFavorite:', '    var favoriteActionState:',
            '    func favoriteActionState(', '    private func allFavorites(',
            '    func toggleFavorite(', '    func makeFavoriteAction(', '    private func resolveSelection(')))
        fixture = fixture.replace('// ACTUAL_RECENT_MENU', '\n'.join(declaration(commands, signature) for signature in (
            '    func makeRecentMenu(', '    private func clearRecent(', '    private func perform(')))
        fixture = fixture.replace('// ACTUAL_RECENT_ACTIONS', '\n'.join(declaration(commands, signature) for signature in (
            '    func makeRecentMenu(', '    private func clearRecent(')))
        removal_methods = '\n'.join(declaration(commands, signature) for signature in (
            '    private func removalTitle(', '    func remove(', '    private func removeConfirmed(',
            '    private func deleteSourceFiles('))
        # Observe the actual synchronous command-admission boundary; retain the
        # entire async product transaction so no-op tests cannot pass before a
        # wrongly admitted Task eventually writes to SQLite.
        perform = declaration(commands, '    private func perform(').replace(
            '        let epoch = collections.snapshot.resetEpoch',
            '        admittedWrites += 1\n        let epoch = collections.snapshot.resetEpoch', 1)
        fixture = fixture.replace('// ACTUAL_REMOVAL_COMMANDS', removal_methods + '\n' + perform)
        restoration = '\n'.join(declaration(commands, signature) for signature in (
            '    func makeRestoreLibraryAction(',
            '    static func makeExplicitLibraryRestorationReceipt(', '    private static func libraryRestoration('))
        fixture = fixture.replace('// ACTUAL_RESTORATION_COMMANDS', restoration.replace(
            'in workspace: WallpaperLibraryWorkspace', 'in workspace: RemovalWorkspace'))
        catalog_path = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCatalogController.swift'
        catalog = catalog_path.read_text()
        hides = '\n'.join(next(line for line in catalog.splitlines() if line.startswith(signature)) for signature in (
            '    private var downloadHides:', '    private var downloadHideRevision:'))
        hides += '\n' + '\n'.join(declaration(catalog, signature) for signature in (
            '    var hasDownloadHides:', '    func hideDownloads(', '    func downloadHideRevisions(',
            '    func restoreDownload(', '    private func publishDownloadHides('))
        workspace_path = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryWorkspace.swift'
        restoration_fixture = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryRestorationChecks.swift'
        image_removal_fixture = ROOT / 'script/tests/fixtures/library/OnlineImageCommandRemovalChecks.swift'
        fixture += '\n' + restoration_fixture.read_text() + '\n' + image_removal_fixture.read_text()
        fixture = fixture.replace('// ACTUAL_DOWNLOAD_HIDES', hides)
        fixture = fixture.replace('// ACTUAL_HIDE_REVISIONS', declaration(workspace_path.read_text(), '    func libraryHideRevisions('))
        organization_path = ROOT / 'MyWallpaperX/Shell/PlaylistOrganizationActions.swift'
        completion_fixture = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryOrganizationCompletionChecks.swift'
        recent_sidebar_fixture = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryRecentMenuChecks.swift'
        # The real action owner and SQLite transactions run here. The editor
        # is a controlled draft UI; its native lifecycle has a separate gate.
        fixture += '\n' + organization_path.read_text() + '\n' + completion_fixture.read_text()
        fixture += '\n' + recent_sidebar_fixture.read_text()
        composition_path = Path(os.environ.get('MWX_LIBRARY_COMPOSITION_SOURCE', ROOT / 'MyWallpaperX/App/MainWindow/WallpaperLibraryWindowComposition.swift'))
        steam_path = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserItem+Presentation.swift'
        composition = composition_path.read_text()
        binding_start = '        steam.$navigationVersion.dropFirst()'
        binding_end = '.store(in: &subscriptions)'
        self.assertEqual(composition.count(binding_start), 1)
        start = composition.index(binding_start)
        end = composition.index(binding_end, start) + len(binding_end)
        self.assertEqual(fixture.count('// ACTUAL_STEAM_NAVIGATION_BINDING'), 1)
        fixture = fixture.replace('// ACTUAL_STEAM_NAVIGATION_BINDING', composition[start:end])
        projection_fixture = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryCompositionProjectionChecks.swift'
        fixture += '\n' + projection_fixture.read_text().replace('RenderSignature', 'WallpaperLibraryRenderSignature')
        inspector_start = composition.index('    lazy var inspector = WallpaperLibraryInspectorCoordinator(')
        inspector_end = composition.index('    lazy var adapter:', inspector_start)
        inspector = composition[inspector_start:inspector_end]
        primary_label = '        makePrimaryAction: '
        self.assertEqual(inspector.count(primary_label + '{'), 1)
        primary = declaration(inspector, primary_label + '{').removeprefix(primary_label)
        self.assertEqual(fixture.count('// ACTUAL_INSPECTOR_PRIMARY_FACTORY'), 1)
        fixture = fixture.replace('// ACTUAL_INSPECTOR_PRIMARY_FACTORY', primary)
        # Count only entry into the existing controlled capture leaf. Its
        # original return expression stays intact; no Workspace query is copied.
        capture_owner = '@MainActor private final class CommandWorkspace {'
        self.assertEqual(fixture.count(capture_owner), 1)
        fixture = fixture.replace(capture_owner, capture_owner + '\n    var inspectorCaptureEntries = 0', 1)
        capture = declaration(fixture, '    func capturePlaybackSnapshot(for ref:')
        fixture = fixture.replace(capture, capture.replace('{', '{inspectorCaptureEntries += 1;return ', 1), 1)
        self.assertEqual(fixture.count('// ACTUAL_PLAYBACK_ENTRIES'), 1)
        fixture = fixture.replace('// ACTUAL_PLAYBACK_ENTRIES', '\n'.join(declaration(workspace_path.read_text(), signature)
            for signature in ('    func playbackEntries(', '    private static func playbackEntry(')))
        fixture = fixture.replace('// ACTUAL_CARD_STATE_PREPARATION', declaration(composition, '    private func prepareCardState('))
        signature_path = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryRenderSignature.swift'
        signature = declaration(signature_path.read_text(), 'struct WallpaperLibraryRenderSignature:')
        fixture = fixture.replace('// ACTUAL_RENDER_SIGNATURE', signature)
        fixture = fixture.replace('// ACTUAL_FILE_DROP_BINDING', declaration(composition, '    private func configureFileDrop('))
        grid_path = ROOT / 'MyWallpaperX/Shell/WallpaperLibraryGridController.swift'
        grid_fixture_path = ROOT / 'script/tests/fixtures/ui/WallpaperLibraryGridDragChecks.swift'
        grid = grid_path.read_text()
        fixture = fixture.replace('// ACTUAL_FILE_DROP_RECEIPT', '\n'.join(declaration(grid, signature) for signature in (
            '    func collectionView(_ collectionView: NSCollectionView, validateDrop',
            '    func collectionView(_ collectionView: NSCollectionView, acceptDrop', '    private func fileURLs(')))
        fixture = fixture.replace('// ACTUAL_DRAG_INFO_LEAF', declaration(grid_fixture_path.read_text(), '@MainActor final class GridDropInfo:'))
        fixture = fixture.replace('// ACTUAL_REMOTE_ACTIONS', '\n'.join(declaration(composition, signature) for signature in (
            '    private func makeCardFavoriteAction(', '    private func pixabayOrganization(',
            '    private func remoteOrganization(', '    private func acceptsRemoteAction(',
            '    private func remotePrimaryAction(', '    private func remoteInspectorActions(',
            '    private func remoteOrganizationMenu(', '    private var selectedBrowserReference:',
            '    private func bindSelectedBrowserAction(', '    func selectedBrowserOrganizationActions(')))
        fixture = fixture.replace('// ACTUAL_STEAM_ORGANIZATION', declaration(steam_path.read_text(), '    struct OrganizationPresentation'))
        inputs = paths + [ROOT / 'MyWallpaperX/Shared/UI/GridCardTransitionController.swift', ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift',
                          ROOT / 'script/tests/fixtures/ui/WallpaperLibraryCommandTransactionsHarness.swift', composition_path, signature_path, steam_path,
                          grid_path, grid_fixture_path, restoration_fixture, image_removal_fixture, projection_fixture,
                          organization_path, completion_fixture, recent_sidebar_fixture, catalog_path, workspace_path, CATALOG, Path(__file__),
                          ROOT / 'script/tests/ui/test_wallpaper_library_query.py']
        identities = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
        with tempfile.TemporaryDirectory(prefix='mwx-command-transactions-', dir='/private/tmp') as directory:
            work = Path(directory)
            copies = []
            for path in paths:
                copied = work / path.name; shutil.copy2(path, copied); copies.append(str(copied))
                if path.name == 'WallpaperLibraryQuery.swift':
                    query = instrument_catalog_preparations(copied.read_text())
                    enum_marker = 'nonisolated enum WallpaperLibraryQuery {'
                    resolver_marker = '            self.aliases = try WallpaperLibraryQuery.aliasMap(aliases)'
                    self.assertEqual(query.count(enum_marker), 1, enum_marker)
                    self.assertEqual(query.count(resolver_marker), 1, resolver_marker)
                    query = query.replace(enum_marker,
                        'nonisolated enum WallpaperLibraryQuery {\n    nonisolated(unsafe) static var resolverInitializationCount = 0', 1)
                    query = query.replace(resolver_marker,
                        '            WallpaperLibraryQuery.resolverInitializationCount += 1\n' + resolver_marker, 1)
                    copied.write_text(query)
            harness = work / 'Checks.swift'; harness.write_text(fixture)
            binary = prepare_native_app(work, 'WallpaperLibraryCommandTransactions')
            compile_menu_catalog(binary)
            built = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *copies, str(harness), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            home = work / 'home'; home.mkdir()
            ran = subprocess.run([str(binary), str(work), '-AppleLanguages', '(zh-Hans)'],
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                capture_output=True, text=True, timeout=35)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            checks = json.loads(ran.stdout)
            self.assertGreaterEqual(len(checks), 10)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))
            preparations = [line.removeprefix('COMMAND PREPARATIONS ').split()
                for line in ran.stderr.splitlines() if line.startswith('COMMAND PREPARATIONS ')]
            self.assertEqual({label for label, _, _ in preparations},
                {'empty-current', 'empty-explicit', 'nonempty-current', 'empty-corrupt', 'nonempty-corrupt'}, ran.stderr)
            print(json.dumps({'commandPreparations': preparations}, sort_keys=True))
            for label, ceiling, count in preparations:
                with self.subTest(preparation=label):
                    self.assertGreaterEqual(int(count), 0)
                    self.assertLessEqual(int(count), int(ceiling))
            self.assertEqual(identities, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs})


if __name__ == '__main__': unittest.main()
