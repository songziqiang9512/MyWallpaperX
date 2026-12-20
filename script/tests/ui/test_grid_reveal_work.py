"""Run production grid reveal and online route methods with recording native leaves."""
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
    author = read("Modules/OnlineImages/UI/OnlineImageBrowserController.swift")
    page = read("Shell/WallpaperLibraryGridController+PageTransition.swift")
    composition = read("App/MainWindow/WallpaperLibraryWindowComposition.swift")
    render = declaration(composition, "    func render()")
    local_tail = render[render.index("        if entering, detail.hostedController === grid,"):
                        render.index("        let selection = state.selectionState, items = state.queryResult.items")]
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
    author_route_fields = [line for line in author.splitlines() if line.startswith("    private var authorRouteRevision")]
    author_route_methods = [declaration(author, "    private func beginAuthorTransition(")]
    author_route_methods += [declaration(author, marker) for marker in (
        "    private func authorGridIsReady(", "    private var authorQueryIsCurrent:",
        "    private func sameAuthorRows(", "    private func cancelAuthorTransition(") if marker in author]
    fragments = {
        "// ACTUAL_COMMIT": declaration(controller, "    func commit("),
        "// ACTUAL_SHELL_METHODS": "\n".join(declaration(shell, marker) for marker in (
            "    private func commitIncomingCardsIfReady(", "    private func commitIncomingCardsIfReadyFromHostDisplay(",
            "    private func clearPendingHandoff(",
        )),
        "// ACTUAL_AUTHOR_REVEAL": "\n".join(author_methods),
        "// ACTUAL_AUTHOR_ROUTE_FIELDS": "\n".join(author_route_fields),
        "// ACTUAL_AUTHOR_BEGIN_ENTRY":
            "    @discardableResult func begin() -> Bool { beginAuthorTransition() }"
            if author_route_fields else "    @discardableResult func begin() -> Bool { beginAuthorTransition(); return true }",
        "// ACTUAL_AUTHOR_CANCEL_ENTRY":
            "    func cancel(_ ticket: GridCardTransitionController.Ticket) { cancelAuthorTransition(ticket) }"
            if author_route_fields else "    func cancel(_ ticket: GridCardTransitionController.Ticket) { "
            "guard authorTransitionTicket == ticket else { return }; "
            "cardTransitions.cancel(ticket); authorTransitionTicket = nil }",
        "// ACTUAL_AUTHOR_ROUTE_METHODS": "\n".join(author_route_methods),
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
        "// ACTUAL_LOCAL_PRESENTATION_TAIL": local_tail,
        "// ACTUAL_LOCAL_PAGE_TRANSITION": "\n".join(declaration(page, marker) for marker in (
            ("    @discardableResult\n    func transitionPage(" if "    @discardableResult\n    func transitionPage(" in page
             else "    func transitionPage("), "    private func isPageReady(", "    private func finishPageTransition(",
            "    func leavePageTransition(") if marker in page),
        "// ACTUAL_NAVIGATE_PAGE": declaration(read("App/MainWindow/WallpaperLibraryWindowComposition.swift"), "    private func navigatePage("),
        "// ACTUAL_MOUNT_INCOMING": declaration(controller, "    func mountIncoming(")
            if "    func mountIncoming(" in controller else "",
    })
    steam_grid = read("Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserGridView.swift")
    steam_route = "    private func beginAuthorRoute("
    wrapper_version = steam_route in steam
    open_route = "    func beginRouteTransition("
    begin = declaration(steam_grid, open_route)
    returns_admission = "-> Bool" in begin.split("{", 1)[0]
    if wrapper_version:
        wrapper = declaration(steam, steam_route)
    else:
        start = steam.index("        NotificationCenter.default.publisher(for: Notification.Name(\"SteamWorkshopAuthorTransitionWillBegin\")")
        start = steam.index("                self.authorTransitionPending = true", start)
        end = steam.index("\n            }\n            .store", start)
        wrapper = "    private func beginAuthorRoute(_ notification: Notification) {\n"
        wrapper += steam[start:end]
        wrapper += "\n    }"
    receipt_fields = "\n".join(line.replace("private var cardTransitionTicket", "var cardTransitionTicket")
        for line in steam_grid.splitlines() if line.startswith(("    private var routeTransition:", "    private var cardTransitionTicket:")))
    fragments.update({
        "// ACTUAL_STEAM_RECEIPT": receipt_fields,
        "// ACTUAL_STEAM_TEST_BEGIN": "return beginRouteTransition(overlayHost: root, animated: animated)"
            if returns_admission else "beginRouteTransition(overlayHost: root, animated: animated); return true",
        "// ACTUAL_STEAM_GRID_ROUTE": "\n".join(declaration(steam_grid, label) for label in (
            open_route, "    private func finishContentCommit(", "    func cancelRouteTransition(")),
        "// ACTUAL_STEAM_WRAPPER_ROUTE": wrapper,
        "// ACTUAL_TRANSITION_PREPARE_VISIBLE": declaration(controller, "    func prepareVisible("),
        "// ACTUAL_TRANSITION_BEGIN": declaration(controller, "    func begin("),
        "// ACTUAL_TRANSITION_CANCEL_ALL": declaration(controller, "    func cancelAll("),
        "// ACTUAL_TRANSITION_RETIRE": declaration(controller, "    private func retireTransition(")
            if "    private func retireTransition(" in controller else "",
        "// ACTUAL_TRANSITION_PREPARE_ITEM": declaration(controller, "    func prepare(_ item:"),
        "// ACTUAL_TRANSITION_PREPARE_SCOPED": declaration(controller, "    private func prepare(_ item:")
            if "    private func prepare(_ item:" in controller else "",
        "// ACTUAL_TRANSITION_CLEAR": declaration(controller, "    func clearSnapshots("),
    })
    source = FIXTURE.read_text() + "\n" + FIXTURE.with_name("GridRouteMountHarness.swift").read_text()
    for marker, body in fragments.items():
        if source.count(marker) != 1:
            raise AssertionError(marker)
        source = source.replace(marker, body)
    return source

class GridRevealWorkTests(unittest.TestCase):
    def test_shell_author_and_steam_feedback(self):
        self.maxDiff = None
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
                        receipts = report["steamRouteReceipts"]
                        self.assertEqual(len(receipts), 19)
                        failures = {label for label, passed in receipts.items() if not passed}
                        if label == "current":
                            self.assertEqual(failures, set(), receipts)
                        elif "    private var routeTransition: " not in subprocess.check_output(
                                ["git", "show", f"{base}:MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserGridView.swift"],
                                cwd=ROOT, text=True):
                            self.assertEqual(failures, {
                                "native_read_new_route_keeps_new_ticket_and_old_suppressed",
                                "native_read_old_animation_has_not_used_new_cards",
                                "empty_cancel_reentry_does_not_notify_or_clear_new_owner",
                                "explicit_cancel_cannot_clear_nested_ticket",
                                "begin_capture_reentry_cannot_install_old_ticket",
                                "superseded_wrapper_does_not_clear_after_restored_route",
                                "prepare_native_read_does_not_modify_new_reduced_motion_route",
                                "cancel_during_capture_retires_both_outer_owners",
                                "old_overlay_teardown_cannot_override_or_clear_nested_preparation",
                                "explicit_overlay_cancel_revokes_animated_begin",
                                "explicit_overlay_cancel_revokes_reduced_motion_begin",
                                "prepare_card_native_view_load_must_keep_new_ticket_clean",
                                "commit_card_native_view_load_must_not_animate_new_ticket",
                            }, receipts)
                        else:
                            self.assertEqual(failures, set(), receipts)
                        online_receipts = report["onlineRouteReceipts"]
                        self.assertEqual(len(online_receipts), 19)
                        online_failures = {label for label, passed in online_receipts.items() if not passed}
                        if label == "current" or "    private var authorRouteRevision" in subprocess.check_output(
                                ["git", "show", f"{base}:MyWallpaperX/Shared/UI/OnlineImageBrowserController.swift"],
                                cwd=ROOT, text=True):
                            self.assertEqual(online_failures, set(), online_receipts)
                        else:
                            self.assertEqual(online_failures, {
                                "replacement during native rows",
                                "replacement can reveal exactly once",
                                "synchronous next author publication cannot animate old rows",
                                "new pending artwork still cannot expose old cells",
                                "accepted new artwork advertises current ticket",
                                "capture cannot install superseded author ticket",
                                "prepare cannot install superseded author ticket",
                                "same-author metadata publication while querying still waits",
                                "same-author native row replacement must not animate stale rows",
                                "same-author full installation cannot validate an obsolete native read",
                                "full installation reveals only the replacement native rows",
                                "native query must not reveal a newly failing author",
                                "cancel teardown cannot erase the ticket installed by a nested begin",
                            }, online_receipts)
                        lifecycle = report["localGridRouteLifecycle"]
                        self.assertEqual({key: len(checks) for key, checks in lifecycle.items()},
                            {"cold": 8, "warm": 7, "reduce": 7, "native": 1, "timeout": 1, "newTimeout": 1, "syncReturn": 1, "front": 3, "composition": 4})
                        retired_failures = {key: {check for check, ok in checks.items() if not ok}
                                            for key, checks in lifecycle.items()}
                        if label == "current" or "    func leavePageTransition(" in subprocess.check_output(
                                ["git", "show", f"{base}:MyWallpaperX/Shell/WallpaperLibraryGridController+PageTransition.swift"],
                                cwd=ROOT, text=True):
                            self.assertFalse(any(retired_failures.values()), lifecycle)
                        elif "    private func replaceHostedController(" in subprocess.check_output(
                                ["git", "show", f"{base}:MyWallpaperX/Shell/AppKitDetailHostViewController.swift"],
                                cwd=ROOT, text=True):
                            stale = {"detach-retires-local-receipt-before-online-mount",
                                "shared-snapshot-teardown-observes-local-receipt-already-revoked",
                                "old-local-batch-and-watchdog-cannot-finish-hidden-route",
                                "return-to-original-grid-does-not-revive-departed-completion",
                                "on-screen-local-route-still-publishes-one-completion"}
                            self.assertEqual(retired_failures, {"cold": stale, "warm": stale, "reduce": stale,
                                "native": {"native-visibility-can-leave-and-not-finish-old-header-or-route"}, "timeout": set(),
                                "newTimeout": {"old-cancel-cannot-complete-a-synchronously-installed-local-route"},
                                "syncReturn": {"synchronous-online-mount-return-retires-old-but-keeps-new-local-receipt"},
                                "front": {"header-capture", "card-capture", "visible-prepare"},
                                "composition": {"aborted-native-preparation-cannot-remount-grid-or-publish-tint",
                                    "unmounted-changed-local-page-cannot-override-current-page",
                                    "native-mount-supersession-cannot-publish-old-selection-or-tint"}})
                        print(label, mode, "local grid lifecycle",
                              sum(map(len, lifecycle.values())) - sum(map(len, retired_failures.values())),
                              "passed; failures:", {key: sorted(failed) for key, failed in retired_failures.items() if failed})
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
                        print(label, mode, len(report["checks"]), "shared checks;",
                              len(receipts) - len(failures), "Steam route checks passed;", sorted(failures),
                              len(online_receipts) - len(online_failures), "Online author route checks passed;",
                              sorted(online_failures), report["work"])


if __name__ == "__main__":
    unittest.main()
