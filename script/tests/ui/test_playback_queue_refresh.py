"""Run the real queue resolver and synchronize entry with controlled native table edges."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]
PANEL = "MyWallpaperX/App/MainWindow/PlaybackBar/WallpaperPlaybackQueuePanel.swift"
LIBRARY = (
    "MyWallpaperX/Models/WallpaperReference.swift",
    "MyWallpaperX/Models/WallpaperContent.swift",
    "MyWallpaperX/Models/WallpaperLibraryPage.swift",
    "MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift",
    "MyWallpaperX/Core/PlaybackControl/WallpaperRuntimeSwitch.swift",
    "MyWallpaperX/Core/PlaybackControl/PlaybackSwitchTransaction.swift",
    "MyWallpaperX/Core/PlaybackControl/WallpaperPlaybackSequence.swift",
)
QUERY = LIBRARY[3]
FIXTURE = "script/tests/fixtures/playback/PlaybackQueueRefreshChecks.swift"
LINUX_LOCALIZATION = """
import Foundation
extension String {
    nonisolated init(localized value: String) { self = value }
    nonisolated init(localized key: String, defaultValue value: String, comment: StaticString) { self = value }
}
"""
OPTIONS = ("-Onone", "-O")


def panel_declarations(panel):
    names = ("enum RowID:", "enum Row:", "enum Placement:", "static func queueRows(")
    height = next(line for line in panel.splitlines() if "private static let rowHeight:" in line)
    return [height, *[declaration(panel, "    private " + name) for name in names]]


def source(path, ref=None):
    if ref:
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT, text=True)
    return (ROOT / path).read_text()


def compile_queue(test, work, flags, ref=None):
    panel = source(PANEL, ref)
    used = ("struct ResolverRevision", "struct Revision:", "func applyRows(", "func queueRow(for")
    methods = panel_declarations(panel) + [declaration(panel, "    private " + item) for item in used]
    methods += [declaration(panel, "    func synchronize()")]
    used_paths = []
    for path in LIBRARY:
        target = work / Path(path).name
        text = source(path, ref if path == QUERY else None)
        if path == QUERY:
            writes = "                    items[key] = normalized"
            entry = "            try self.init(aliases: relationships.aliases)"
            test.assertEqual(text.count(writes), 1)
            test.assertEqual(text.count(entry), 1)
            text = text.replace(writes, "                    QueueObservation.owners += 1\n" + writes)
            text = text.replace(entry, "            QueueObservation.preparations += 1\n" + entry)
        target.write_text(text)
        used_paths.append(target)
    if sys.platform != "darwin":
        shim = work / "Localization.swift"
        shim.write_text(LINUX_LOCALIZATION)
        used_paths.append(shim)
    harness = work / "Harness.swift"
    harness.write_text(source(FIXTURE).replace("    // PRODUCTION_QUEUE_PANEL", "\n".join(methods)))
    binary = work / "checks"
    compiler = [os.environ["SWIFTC"]] if "SWIFTC" in os.environ else (
        ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"]
    )
    result = subprocess.run([*compiler, *SWIFT_ISOLATION_FLAGS, flags,
                             *(["-D", "ORIGINAL_PANEL"] if ref else []), "-warnings-as-errors", "-parse-as-library",
                             *map(str, used_paths), str(harness), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                            capture_output=True, text=True, timeout=150)
    test.assertEqual(result.returncode, 0, result.stdout + result.stderr)
    result = subprocess.run([binary], capture_output=True, text=True, timeout=30)
    test.assertEqual(result.returncode, 0, result.stdout + result.stderr)
    return json.loads(result.stdout)


class PlaybackQueueRefreshTests(unittest.TestCase):
    def test_queue_synchronize_preserves_order_and_resolution(self):
        paths = (PANEL, FIXTURE, *LIBRARY)
        digests = {p: hashlib.sha256((ROOT / p).read_bytes()).digest() for p in paths}
        base = os.environ.get("MWX_QUEUE_COMPARE_WITH")
        with tempfile.TemporaryDirectory(prefix="mwx-queue-recovery-") as tmp:
            for flags in OPTIONS:
                with self.subTest(flags=flags):
                    actual = compile_queue(self, Path(tmp), flags)
                    self.assertGreaterEqual(len(actual["checks"]), 20)
                    self.assertGreaterEqual(len(actual["projection"]), 10)
                    for name, passed in actual["checks"].items():
                        self.assertIs(passed, True, name)
                    self.assertEqual(actual["counts"], {"sliceWrites": 0, "sameRowsOffsetSets": 0})
                    if base:
                        before = compile_queue(self, Path(tmp), flags, base)
                        self.assertTrue(all(before["checks"].values()), before["checks"])
                        self.assertEqual(actual["projection"], before["projection"])
                        self.assertEqual(before["counts"], {"sliceWrites": 12001, "sameRowsOffsetSets": 1})
                    print(json.dumps({"mode": flags, "checks": len(actual["checks"]),
                                      "compared": len(actual["projection"]) if base else 0, "counts": actual["counts"]}))
        self.assertEqual(digests, {p: hashlib.sha256((ROOT / p).read_bytes()).digest() for p in paths})
