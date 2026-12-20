"""Real Pixabay fetch/search publication and URLSession cancellation boundaries.

The production response decoder, search/reset/loadNextPage, fetchPage, buildURL
and published fields run in an extracted copy. Only a transparent loop-entry
counter is inserted; URLProtocol supplies controlled HTTP/transport outcomes
and thumbnail cancellation is a recording leaf. This does not test external
Pixabay availability, buffer copying or downloaded-content scanning.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
SERVICE = ROOT / "MyWallpaperX/Modules/Pixabay/Core/PixabayService.swift"
MODELS = ROOT / "MyWallpaperX/Modules/Pixabay/Core/PixabayModels.swift"
FIXTURE = ROOT / "script/tests/fixtures/library/PixabayPaginationHarness.swift"


@unittest.skipUnless(sys.platform == "darwin", "Combine/AppKit require macOS")
class PixabayPaginationTests(unittest.TestCase):
    def test_real_http_pages_are_unique_and_cancelled_requests_cannot_publish(self):
        selected = Path(os.environ.get("MWX_PIXABAY_PAGINATION_SOURCE", SERVICE))
        source = selected.read_text()
        decoder = source[source.index("private struct PixabayResponse:"):source.index("// MARK: - 服务")]
        field_prefixes = ("    @Published private(set) var browseRows", "    @Published var isLoading:",
                          "    @Published private(set) var searchFailure:", "    var errorMessage:", "    @Published var hasMore:",
                          "    @Published var totalHits:", "    @Published private(set) var currentParams",
                          "    private var currentPage:", "    private(set) var hasLoadedOnce:",
                          "    @Published var toolbarQuery:", "    @Published var toolbarCategory:", "    private var searchTask:",
                          "    var items:")
        fields = "\n".join(next(line for line in source.splitlines() if line.startswith(prefix))
                           for prefix in field_prefixes)
        owner = "\n".join(declaration(source, signature) for signature in (
            "    enum SearchFailure:", "    func clearAPIKeyAndReset(", "    func setAPIKeyAndSearch(", "    func search(params:", "    func loadNextPage(", "    func retrySearch(", "    func refresh()",
            "    private func fetchContinuation(", "    private func fetchPage(", "    private func buildURL(", "    func searchWithCurrentContext("))
        receipt = declaration(MODELS.read_text(), "struct PixabayBrowseRows {")
        loop_body = "        for item in page {"
        self.assertEqual(receipt.count(loop_body), 1)
        # Count the real merge loop, not the response length.
        mark = "    mutating func merge(_ page: [PixabayVideoItem])"
        self.assertEqual(receipt.count(mark), 1)
        receipt = receipt.replace(mark, "    mutating func merge(_ page: [PixabayVideoItem], visit: () -> Void = {})")
        receipt = receipt.replace(loop_body, loop_body + "\n            visit()")
        merge = "                    next.merge(decoded.hits)"
        self.assertEqual(owner.count(merge), 1)
        owner = owner.replace(merge, merge + " { self.mergeVisits += 1 }")
        template = FIXTURE.read_text().replace("// PRODUCTION_DECODER", decoder)
        template = template.replace("// PRODUCTION_FIELDS", fields).replace("// PRODUCTION_OWNER", owner)
        paths = [selected, MODELS, FIXTURE, Path(__file__).resolve(),
                 ROOT / "script/tests/ui/test_ui_library_algorithms.py"]
        inputs = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}
        with tempfile.TemporaryDirectory(prefix="mwx-online-pagination-", dir="/private/tmp") as folder:
            work = Path(folder)
            (work / "Checks.swift").write_text(template)
            model_source = MODELS.read_text()
            models = work / MODELS.name
            models.write_text(model_source.replace(declaration(model_source, "struct PixabayBrowseRows {"), receipt))
            home = work / "home"; home.mkdir()
            environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
            command = ["xcrun", "swiftc", "-swift-version", "5", "-default-isolation", "MainActor",
                       "-warnings-as-errors", "-parse-as-library", str(models), str(work / "Checks.swift"),
                       "-module-cache-path", str(work / "modules"), "-o", str(work / "checks")]
            build = subprocess.run(command, capture_output=True, text=True, env=environment, timeout=120)
            proof = None
            if destination := os.environ.get("MWX_ONLINE_PAGINATION_PROOF_DIR"):
                Path(destination).mkdir(parents=True, exist_ok=True)
                proof = Path(tempfile.mkdtemp(prefix="paging-", dir=destination))
                (proof / "compile.log").write_text(build.stdout + build.stderr)
                (proof / "inputs.json").write_text(json.dumps({"inputs": inputs, "command": command,
                    "scope": __doc__, "transforms": ["extract owner/fields/decoder; count the real receipt merge loop; inject ephemeral URLSession in fixture"]}, indent=2))
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            modes = [os.environ["MWX_ONLINE_PAGINATION_MODE"]] if os.environ.get("MWX_ONLINE_PAGINATION_MODE") else ["pages", "cancellation", "retry"]
            for mode in modes:
                with self.subTest(mode=mode):
                    run = subprocess.run([str(work / "checks"), mode], capture_output=True, text=True,
                                         env=environment, timeout=35)
                    if proof:
                        (proof / f"{mode}.stdout.log").write_text(run.stdout)
                        (proof / f"{mode}.stderr.log").write_text(run.stderr)
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                    checks = json.loads(run.stdout)
                    self.assertTrue(checks)
                    print(json.dumps(checks, sort_keys=True))
                    for name, passed in checks.items():
                        self.assertIs(passed, True, name + "\n" + run.stderr)
                    if mode == "pages":
                        observations = [json.loads(line.removeprefix("Pagination merge work: "))
                            for line in run.stderr.splitlines() if line.startswith("Pagination merge work: ")]
                        self.assertEqual(len(observations), 1, run.stderr)
                        print(json.dumps({"mergeWork": observations[0]}, sort_keys=True))
                        budgets = {"longFirst": 128, "mixedContinuation": 7, "emptyContinuation": 0,
                            "afterEmpty": 2, "afterSearch": 2, "afterReset": 3}
                        self.assertEqual(set(observations[0]), set(budgets))
                        for phase, limit in budgets.items():
                            with self.subTest(merge=phase):
                                self.assertGreaterEqual(observations[0][phase], 0)
                                self.assertLessEqual(observations[0][phase], limit, run.stderr)
            self.assertEqual(inputs, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths})


if __name__ == "__main__":
    unittest.main()
