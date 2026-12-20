import subprocess
import unittest
from unittest.mock import patch
from script.governance import check_design_gate as gate
from script.tests.support.git_fixture import isolated_git_fixture


class DesignGateEvidenceTests(unittest.TestCase):
    def area(self, status):
        return {"id": "capability", "title": "Capability", "owner": "existing-owner",
                "status": status, "designDoc": "docs/design.md",
                "matchPatterns": ["App/*"], "contentPatterns": []}

    def test_approved_match_reports_authority_without_blocking(self):
        violations, advisory = gate.evaluate(["App/a.swift"], {"areas": [self.area("approved")]})
        self.assertEqual(violations, [])
        self.assertEqual(len(advisory), 1)
        self.assertIn("approved owner=existing-owner design=docs/design.md paths=App/a.swift", advisory[0])

    def test_blocked_match_still_rejects_and_unrelated_path_does_not_claim_approval(self):
        violations, _ = gate.evaluate(["App/a.swift"], {"areas": [self.area("blocked-pending-design")]})
        self.assertEqual(len(violations), 1)
        self.assertEqual(gate.evaluate(["Other/a.swift"], {"areas": [self.area("approved")]}), ([], []))

    def test_only_unchanged_same_target_moves_skip_design_review(self):
        with isolated_git_fixture() as tmp, patch.object(gate, "ROOT", tmp):
            def git(*args):
                subprocess.run(["git", *args], cwd=tmp, check=True, capture_output=True)

            git("init")
            app = tmp / "MyWallpaperX"
            app.mkdir()
            source = app / "Panel.swift"
            source.write_text("struct Panel {\n    var width = 10\n    var height = 20\n}\n")
            git("add", "MyWallpaperX")
            git("-c", "user.name=test", "-c", "user.email=test@localhost", "commit", "-m", "base")
            target = app / "Shell/Panel.swift"
            target.parent.mkdir()
            source.rename(target)
            git("add", "MyWallpaperX")
            path = "MyWallpaperX/Shell/Panel.swift"
            self.assertEqual(gate.changed_paths("HEAD", []), [])
            self.assertEqual(gate.changed_paths(None, [path]), [path])
            target.write_text(target.read_text().replace("10", "12"))
            self.assertEqual(gate.changed_paths("HEAD", []), [path])

    def test_existing_settings_fields_and_immersive_window_have_distinct_designs(self):
        registry = gate.load_registry()
        violations, advisory = gate.evaluate([
            "MyWallpaperX/Shell/Settings/AppKitSettingsView+Layout.swift",
            "MyWallpaperX/App/SettingsWindowController.swift",
        ], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("wallpaper-quality-settings:") for entry in advisory))
        violations, advisory = gate.evaluate([
            "MyWallpaperX/Modules/Pixabay/UI/PixabayBrowserView.swift",
            "MyWallpaperX/Modules/Pixabay/UI/PixabayDownloadQualityPrompt.swift",
        ], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("wallpaper-quality-settings:") for entry in advisory))
        violations, advisory = gate.evaluate([
            "MyWallpaperX/Modules/VideoLibrary/UI/VideoLibraryInspectorView.swift",
            "MyWallpaperX/Modules/SteamWorkshop/UI/SteamWorkshopItemDetailSheet.swift",
            "MyWallpaperX/Modules/SteamWorkshop/UI/SteamWorkshopPreviewState.swift",
        ], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("wallpaper-quality-settings:") for entry in advisory))
        violations, advisory = gate.evaluate([
            "MyWallpaperX/Modules/SteamWorkshop/Properties/SteamWorkshopWebPropertyEditorView.swift",
            "MyWallpaperX/Modules/SteamWorkshop/Properties/WorkshopPropertySlider.swift",
        ], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("wallpaper-quality-settings:") for entry in advisory))
        violations, _ = gate.evaluate(["MyWallpaperX/Modules/SteamWorkshop/UI/SteamWorkshopBrowserView.swift"], registry)
        self.assertTrue(any(entry.startswith("immersive-main-window-ui:") for entry in violations))
        violations, _ = gate.evaluate(["MyWallpaperX/Modules/StaticImageLibrary/UI/SILGridItemView.swift"], registry)
        self.assertTrue(any(entry.startswith("immersive-main-window-ui:") for entry in violations))
        violations, advisory = gate.evaluate(["MyWallpaperX/Shell/WallpaperLibraryGridController.swift"], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("local-library-loading:") for entry in advisory))
        violations, _ = gate.evaluate(["MyWallpaperX/Shell/WallpaperLibraryCollectionView.swift"], registry)
        self.assertTrue(any(entry.startswith("immersive-main-window-ui:") for entry in violations))
        violations, _ = gate.evaluate(["MyWallpaperX/App/MainWindow/MainWindowCoordinator+PlaybackRouting.swift"], registry)
        self.assertFalse(any(entry.startswith("immersive-main-window-ui:") for entry in violations))
        violations, advisory = gate.evaluate(["MyWallpaperX/App/MainWindow/MainWindowCoordinator.swift",
                                              "MyWallpaperX/App/MainWindow/Toolbar/BrowseSearchVisibility.swift"], registry)
        self.assertEqual(violations, [])
        self.assertTrue(any(entry.startswith("main-window-mixed-playlists:") for entry in advisory))
        violations, _ = gate.evaluate(["MyWallpaperX/App/ImmersiveWindow.swift"], registry)
        self.assertTrue(any(entry.startswith("immersive-main-window-ui:") for entry in violations))
        violations, _ = gate.evaluate(["MyWallpaperX/App/MainWindow/WallpaperLibraryWindowComposition.swift"], registry)
        self.assertFalse(any(entry.startswith("immersive-main-window-ui:") for entry in violations))


if __name__ == "__main__":
    unittest.main()
