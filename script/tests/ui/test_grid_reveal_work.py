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
FIXTURE = ROOT / "script/tests/fixtures/ui/GridRevealWorkHarness.swift"


def source_for_harness(read, *, original=False):
    controller = read("Shared/UI/GridCardTransitionController.swift")
    shell = read("Shell/AppKitDetailHostViewController.swift")
    author = read("Shared/UI/OnlineImageBrowserController.swift")
    steam = read("Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserView.swift")
    bindings = steam[steam.index("        let syncPublishers:"):steam.index("        service.$selectedBrowserItem")]
    direct = "visibleItems: collection.visibleItems()" if "visibleItems: @autoclosure" in controller else "collection: collection"
    steam_methods = (
        "    private func contentState(", "    private var loadingText:", "    private var emptyStateMessage:",
        "    private var personalLoginGuidance:",
    )
    if "    private func scheduleContentSync(" in steam:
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
    route_methods = (
        "    func present(", "    private func firstCollection(", "    func incomingCardWillDisplay(",
        "    private func receiveIncomingDisplay(", "    private func clearPendingHandoff(",
        "    private func commitIncomingCardsIfReady(", "    private func commitIncomingCardsIfReadyFromHostDisplay(",
        "    private func finishTransition(",
    )
    if "    private func isVisibleCollection(" in shell:
        route_methods += ("    private func isVisibleCollection(",)
        fragments["// ACTUAL_SHELL_METHODS"] += "\n" + declaration(shell, route_methods[-1])
    if "    private func retireReveal(" in shell:
        new_methods = ("    private func retireReveal(", "    private func cancelReveal(")
        route_methods += new_methods
        fragments["// ACTUAL_SHELL_METHODS"] += "".join("\n" + declaration(shell, marker) for marker in new_methods)
    pending = ("    private var isPresenting", "    private var pendingPresentation:")
    has_serial_mount = "    private func replaceHostedController(" in shell
    if has_serial_mount:
        route_methods += ("    private func replaceHostedController(",)
    fragments.update({
        "// ACTUAL_PENDING_PRESENTATION": "\n".join(
            line for line in shell.splitlines() if line.startswith(pending)),
        "// ACTUAL_DETAIL_ROUTE": "\n".join(declaration(shell, marker) for marker in route_methods),
        "// ACTUAL_NAVIGATE_PAGE": declaration(read("App/WallpaperLibraryWindowComposition.swift"), "    private func navigatePage("),
        "// ACTUAL_MOUNT_INCOMING": declaration(controller, "    func mountIncoming(")
            if "    func mountIncoming(" in controller else "",
    })
    source = FIXTURE.read_text() + "\n" + FIXTURE.with_name("GridRouteMountHarness.swift").read_text()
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
                        self.assertEqual(len(report["checks"]), 30)
                        if reference_checks is None:
                            reference_checks = report["checks"]
                        self.assertEqual(report["checks"], reference_checks)
                        if label == "current":
                            self.assertEqual(report["work"], {
                                "authorVisibleQueries": 1, "shellVisibleQueries": 1, "shellObservedQueries": 1,
                                "steamInitialContentReads": 1, "steamNavigationContentReads": 1,
                                "steamOtherOwnerContentReads": 0,
                                "snapshotBeforeWorkshopMount": 1, "snapshotBeforePlaylistMount": 1,
                                "outgoingVisibilityQueries": 0, "hiddenGridHeld": 1, "attachWillDisplayReveals": 1,
                                "synchronousBackToOutgoing": 1, "loadSuperseded": 1, "childSuperseded": 1,
                                "captureSuperseded": 1, "currentCanceledQueued": 1, "receiptAfterNativeReentry": 1,
                                "receiptAfterCancellationReentry": 1,
                            })
                        elif "    func mountIncoming(" not in subprocess.check_output(
                                ["git", "show", f"{base}:MyWallpaperX/Shared/UI/GridCardTransitionController.swift"],
                                cwd=ROOT, text=True):
                            self.assertEqual({key: report["work"][key] for key in (
                                "snapshotBeforeWorkshopMount", "snapshotBeforePlaylistMount", "outgoingVisibilityQueries",
                                "hiddenGridHeld", "attachWillDisplayReveals",
                            )}, {"snapshotBeforeWorkshopMount": 0, "snapshotBeforePlaylistMount": 0,
                                "outgoingVisibilityQueries": 2, "hiddenGridHeld": 0, "attachWillDisplayReveals": 0})
                        print(label, mode, len(report["checks"]), "behavior checks;", report["work"])


if __name__ == "__main__":
    unittest.main()
