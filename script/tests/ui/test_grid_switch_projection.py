"""Exercise sidebar → actual presentation → App card preparation in both Swift modes.

A recording controller receives the accepted page. AppKit startup, network and
device frame timing are outside this executable Linux/macOS value fixture.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_wallpaper_library_query import instrument_catalog_preparations

ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / "MyWallpaperX"
FIXTURES = ROOT / "script/tests/fixtures"


def source(read):
    # Use the portable @Published leaf already tested by the grid fixture.
    root = (FIXTURES / "ui/GridRevealWorkHarness.swift").read_text().split("class NSView: Hashable", 1)[0]
    root = root.replace("    init(localized: String)", "    nonisolated init(localized: String)")
    root = root.replace("    nonisolated init(localized: String) { self = localized }",
        "    nonisolated init(localized: String) { self = localized }\n"
        "    nonisolated init(localized: String, defaultValue: String, comment: String) { self = defaultValue }")
    presentation = read("Shell/WallpaperLibraryPresentation.swift").replace("import Combine", "")
    projection = read("App/MainWindow/WallpaperLibraryWindowComposition.swift")
    workspace = read("App/Library/WallpaperLibraryWorkspace.swift")
    commands = read("App/Library/WallpaperLibraryCommands.swift")
    ticket = read("Core/PlaybackControl/PlaybackSwitchTransaction.swift")
    code = (FIXTURES / "ui/GridSwitchProjectionHarness.swift").read_text()
    entries = declaration(workspace, "    func playbackEntries(")
    if "    private static func playbackEntry(" in workspace:
        # Historical comparison revisions still own their entry construction.
        entries += "\n" + declaration(workspace, "    private static func playbackEntry(")
    return "\n".join([root, "protocol ObservableObject {}",
        *[read(path) for path in (
            "Models/WallpaperReference.swift", "Models/WallpaperContent.swift", "Models/WallpaperLibraryPage.swift",
            "Core/PlaybackControl/WallpaperRuntimeSwitch.swift", "Core/PlaybackControl/WallpaperPlaybackSequence.swift",
            "App/Library/WallpaperLibraryRenderSignature.swift",
        )],
        instrument_catalog_preparations(read("Core/LibraryCollections/WallpaperLibraryQuery.swift")),
        presentation, declaration(ticket, "nonisolated struct PlaybackSwitchTicket:"),
        *[declaration(commands, marker) for marker in (
            "nonisolated struct WallpaperLibraryFavoriteActionState:", "nonisolated struct WallpaperLibraryCardStateProjection")],
        code.replace("// PRODUCTION_PREPARATION_RECEIPT", "var preparedCardSourceRevision: WallpaperLibraryRenderSignature.SourceRevision?"
                     if "private var preparedCardSourceRevision:" in projection else "")
            .replace("// PRODUCTION_NAVIGATE", declaration(projection, "    private func navigatePage("))
            .replace("// PRODUCTION_CARD_STATE", declaration(projection, "    private func prepareCardState("))
            .replace("// PRODUCTION_MENU_SOURCE", declaration(projection, "    private func currentGridMenuSource()")
                     .replace("workspace.catalog.catalog", "workspace.catalog")
                     if "private func currentGridMenuSource()" in projection else
                     "func currentGridMenuSource() -> WallpaperPlaybackSequence.Snapshot? { nil }")
            .replace("// PRODUCTION_ENTRIES", entries),
    ])


class GridSwitchProjectionTests(unittest.TestCase):
    def test_repeated_online_and_local_routes_preserve_card_and_playback_facts(self):
        compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not compiler:
            self.skipTest("Requires Swift 6.2 or later")
        base = os.environ.get("MWX_GRID_SWITCH_COMPARE_WITH")
        versions = [("current", lambda path: (APP / path).read_text())]
        if base:
            versions.append(("original", lambda path: subprocess.check_output(
                ["git", "show", f"{base}:MyWallpaperX/{path}"], cwd=ROOT, text=True)))
        results = {}
        with tempfile.TemporaryDirectory(prefix="mwx-grid-route-projection-") as directory:
            work = Path(directory)
            swift, binary = work / "Harness.swift", work / "harness"
            for label, read in versions:
                swift.write_text(source(read))
                for mode in ("-Onone", "-O"):
                    with self.subTest(label=label, mode=mode):
                        command = [compiler, mode, "-j", "1", "-swift-version", "5", "-warnings-as-errors",
                                   "-default-isolation", "MainActor", "-module-cache-path", str(work / "modules"),
                                   "-parse-as-library", str(swift), "-o", str(binary)]
                        compiled = subprocess.run(command, capture_output=True, text=True, timeout=160)
                        self.assertEqual(compiled.returncode, 0, compiled.stderr)
                        run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=45)
                        self.assertEqual(run.returncode, 0, run.stderr)
                        report = json.loads(run.stdout)
                        self.assertTrue(all(report["checks"].values()), report["checks"])
                        self.assertEqual(len(report["checks"]), 9)
                        self.assertEqual(len(report["menuSource"]), 5)
                        if label == "current":
                            self.assertTrue(all(report["menuSource"].values()), report["menuSource"])
                            self.assertEqual(report["work"], {"warmDownloadWrites": 0, "warmLabelWrites": 0,
                                                              "warmResolverEntries": 12})
                        if mode in results:
                            self.assertEqual(results[mode]["checks"], report["checks"])
                            self.assertLess(results[mode]["work"]["warmResolverEntries"], report["work"]["warmResolverEntries"])
                            self.assertLess(results[mode]["work"]["warmDownloadWrites"], report["work"]["warmDownloadWrites"])
                        else:
                            results[mode] = report
                        print(label, mode, report)


if __name__ == "__main__":
    unittest.main()
