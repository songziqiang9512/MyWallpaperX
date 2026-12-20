"""Play the actual playlist artwork owner and tint source with synchronous native leaves."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
OWNER = "MyWallpaperX/App/Library/WallpaperLibraryArtworkProvider.swift"
TINT = "MyWallpaperX/Shared/UI/ListThumbnailTintSource.swift"
FIXTURE = "script/tests/fixtures/ui/WallpaperArtworkTintBoundaryHarness.swift"
EXPECTED_REGRESSIONS = {
    "directoryObserverHidingReconcilesExactlyOnce",
    "visibilityFlipAndNewTintObserveOnlyTheLatestTarget",
    "contentTapSkipsCoverSearchButKeepsOriginalTint",
    "hiddenDirectoryDoesNotForceFullResolution",
    "syncCoverCancellationCannotPublishOlderTint",
    "reentryDoesNotRestartRemainingSidebarRequests",
}


def make_owner(source):
    source = source.replace("import AppKit", "import Foundation", 1)
    for name in ("    convenience init(manager:", "    static func liveLoader("):
        body = declaration(source, name)
        source = source.replace(body, "", 1)
    square = declaration(source, "    private static func square(")
    return source.replace(square, "    private static func square(_ image: NSImage) -> NSImage? { image }", 1)


def make_tint(source):
    source = declaration(source, "@MainActor final class ListThumbnailTintSource")
    return source.replace(declaration(source, "    static func mounted(in"), "", 1)


class WallpaperArtworkTintBoundaryTests(unittest.TestCase):
    def test_tint_intent_only_changes_its_own_consumer(self):
        swift = os.getenv("SWIFTC") or shutil.which("swiftc")
        if not swift:
            self.skipTest("requires Swift 6.2")
        parent = os.getenv("MWX_ARTWORK_TINT_COMPARE_WITH")
        files = (OWNER, TINT, FIXTURE, *("MyWallpaperX/Models/" + name for name in
                 ("WallpaperReference.swift", "WallpaperContent.swift", "WallpaperLibraryPage.swift")))
        before = {file: (ROOT / file).read_bytes() for file in files}
        def read(file, historical):
            if historical:
                return subprocess.check_output(["git", "show", f"{historical}:{file}"], cwd=ROOT, text=True)
            return before[file].decode("utf-8")
        cases = [None, parent] if parent else [None]
        with tempfile.TemporaryDirectory(prefix="mwx-artwork-tint-boundary-") as directory:
            work = Path(directory)
            for historical in cases:
                generated = work / "ActualOwners.swift"
                generated.write_text(chr(10).join((make_owner(read(OWNER, historical)),
                    make_tint(read(TINT, historical)), "")))
                for mode in ("-Onone", "-O"):
                    with self.subTest(parent=historical, mode=mode):
                        fn = work / "tint"
                        build = subprocess.run([swift, mode, "-j", "1", "-swift-version", "5",
                            "-default-isolation", "MainActor", "-parse-as-library", "-warnings-as-errors",
                            str(generated), *(str(ROOT / name) for name in files[2:]), "-o", str(fn)],
                            capture_output=True, text=True, timeout=120)
                        self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
                        run = subprocess.run([str(fn)], capture_output=True, text=True, timeout=30)
                        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                        facts = json.loads(run.stdout)
                        self.assertEqual(len(facts), 23, facts)
                        failures = {name for name, verdict in facts.items() if not verdict}
                        self.assertEqual(failures, EXPECTED_REGRESSIONS if historical else set(), facts)
                        print("parent" if historical else "candidate", mode, len(facts) - len(failures), sorted(failures))
        self.assertEqual(before, {file: (ROOT / file).read_bytes() for file in files})


if __name__ == "__main__":
    unittest.main()
