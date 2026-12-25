"""Current terminal-only ledger and projection; no source seeding or user media."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(sys.platform == "darwin", "Combine requires macOS")
class DownloadHistoryTests(unittest.TestCase):
    def test_terminal_import_clear_atomicity_and_namespaced_projection(self):
        inputs = [ROOT / path for path in (
            "MyWallpaperX/Models/WallpaperReference.swift",
            "MyWallpaperX/Models/DownloadTask.swift",
            "MyWallpaperX/Modules/Downloads/Core/DownloadHistoryStore.swift",
            "MyWallpaperX/Modules/Downloads/Core/DownloadTaskProjection.swift",
            "script/tests/fixtures/ui/DownloadHistoryHarness.swift",
        )]
        controller = ROOT / "MyWallpaperX/App/DownloadTasksController.swift"
        identities = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in [*inputs, controller]}
        actual = controller.read_text()
        start = actual.index("    private enum HistoryRead {")
        members = actual[start:actual.index("    private var subscriptions", start)]
        sink = declaration(actual, "    private func recordDownloadTerminal(")
        with tempfile.TemporaryDirectory(prefix="mwx-download-history-", dir="/private/tmp") as directory:
            work = Path(directory)
            frozen = []
            for path in inputs:
                target = work / path.name
                target.write_bytes(path.read_bytes())
                frozen.append(str(target))
            owner = work / "DownloadHistoryOwner.swift"
            owner.write_text('''import Foundation
@MainActor final class DownloadHistoryOwner {
    private let historyURL: URL?
    init(historyURL: URL) { self.historyURL = historyURL }
    private struct Unobserved { func send() {} }
    private let changed = Unobserved()
    func projectedHistory() -> [DownloadTerminalReceipt] { history?.entries ?? [] }
    func deliver(_ receipt: DownloadTerminalReceipt) { recordDownloadTerminal(receipt) }
    var notice: String? { historyError }
    private func prepareHistorySources(_ entries: [DownloadTerminalReceipt]) {}
// ACTUAL_HISTORY_OWNER
// ACTUAL_TERMINAL
}
'''.replace('// ACTUAL_HISTORY_OWNER', members).replace('// ACTUAL_TERMINAL', sink))
            frozen.append(str(owner))
            binary = work / "checks"
            build = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors",
                                    "-parse-as-library", *frozen, "-module-cache-path", str(work / "modules"),
                                    "-o", str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr + repr(identities))
            data = work / "data"
            data.mkdir()
            run = subprocess.run([str(binary), str(data)], capture_output=True, text=True, timeout=20,
                                 env=dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work)))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr + repr(identities))
            self.assertIn("download-history-pass", run.stdout)


if __name__ == "__main__":
    unittest.main()
