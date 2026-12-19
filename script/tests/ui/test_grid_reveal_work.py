"""Run unchanged grid reveal and Steam feedback methods with recording native leaves."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / "MyWallpaperX"
FIXTURE = ROOT / "script/tests/fixtures/GridRevealWorkHarness.swift"


def source_for_harness(read, *, original=False):
    controller = read("Shared/UI/GridCardTransitionController.swift")
    shell = read("Shell/AppKitDetailHostViewController.swift")
    author = read("Shared/UI/OnlineImageBrowserController.swift")
    steam = read("Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserView.swift")
    bindings = steam[steam.index("        let syncPublishers:"):steam.index("        service.$selectedBrowserItem")]
    direct = "collection: collection" if original else "visibleItems: collection.visibleItems()"
    steam_methods = (
        "    private func contentState(", "    private var loadingText:", "    private var emptyStateMessage:",
        "    private var personalLoginGuidance:",
    )
    if not original:
        steam_methods += ("    private func scheduleContentSync(",)
    author_methods = [declaration(author, "    private func revealAuthorGridIfReady(")]
    artwork_match = "    private func matchesProjectedArtworks("
    if artwork_match in author:  # Not yet present in the optional historical arm.
        author_methods.append(declaration(author, artwork_match))
    fragments = {
        "// ACTUAL_COMMIT": declaration(controller, "    func commit("),
        "// ACTUAL_SHELL_METHODS": "\n".join(declaration(shell, marker) for marker in (
            "    private func commitIncomingCardsIfReady(", "    private func commitIncomingCardsIfReadyFromHostDisplay(",
            "    private func clearPendingHandoff(",
        )),
        "// ACTUAL_AUTHOR_REVEAL": "\n".join(author_methods),
        "// ACTUAL_STEAM_BINDINGS": bindings,
        "// ACTUAL_STEAM_METHODS": "\n".join(declaration(steam, marker) for marker in steam_methods),
        "// ACTUAL_DIRECT_STALE": f"direct.commit(t1, {direct})",
        "// ACTUAL_DIRECT_DISABLED": f"direct.commit(t2, {direct})",
    }
    source = FIXTURE.read_text()
    for marker, body in fragments.items():
        if source.count(marker) != 1:
            raise AssertionError(marker)
        source = source.replace(marker, body)
    return source


class GridRevealWorkTests(unittest.TestCase):
    def test_shell_author_and_steam_feedback(self):
        compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not compiler:
            self.skipTest("Requires Swift 6.2 or later")
        base = os.environ.get("MWX_GRID_REVEAL_COMPARE_WITH")
        with tempfile.TemporaryDirectory(prefix="mwx-grid-reveal-") as tmp:
            work = Path(tmp)
            source, binary = work / "Harness.swift", work / "reveal"
            versions = [("current", source_for_harness(lambda path: (APP / path).read_text()))]
            if base:
                versions.append(("original", source_for_harness(lambda path: subprocess.check_output(
                    ["git", "show", f"{base}:MyWallpaperX/{path}"], cwd=ROOT, text=True), original=True)))
            reference_checks = None
            for label, code in versions:
                source.write_text(code)
                for mode in ("-Onone", "-O"):
                    with self.subTest(label=label, mode=mode):
                        built = subprocess.run(
                            [compiler, mode, "-j", "1", "-swift-version", "5", "-warnings-as-errors",
                             "-default-isolation", "MainActor", "-module-cache-path", str(work / "modules"),
                             "-parse-as-library", str(source), "-o", str(binary)],
                            capture_output=True, text=True, timeout=120,
                        )
                        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                        result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
                        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                        report = json.loads(result.stdout)
                        self.assertEqual(len(report["checks"]), 23)
                        if reference_checks is None:
                            reference_checks = report["checks"]
                        self.assertEqual(report["checks"], reference_checks)
                        if label == "current":
                            self.assertEqual(report["work"], {
                                "authorVisibleQueries": 1, "shellVisibleQueries": 1, "shellObservedQueries": 1,
                                "steamInitialContentReads": 1, "steamNavigationContentReads": 1,
                                "steamOtherOwnerContentReads": 0,
                            })
                        print(label, mode, len(report["checks"]), "behavior checks;", report["work"])


if __name__ == "__main__":
    unittest.main()
