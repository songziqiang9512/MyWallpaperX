"""Seeded property checks for the pure grid prefetch demand planner.

Full-regression only; no AppKit, cache or network. Complements the production
viewport-consumer gate by covering the planner's own boundaries.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]
HELPER = ROOT / "MyWallpaperX/Shared/UI/GridThumbnailPrefetchDemand.swift"
FIXTURE = ROOT / "script/tests/fixtures/ui/GridThumbnailPrefetchDemandProperties.swift"


class GridThumbnailPrefetchDemandPropertyTests(unittest.TestCase):
    def test_seeded_planner_invariants(self):
        with tempfile.TemporaryDirectory(prefix="mwx-prefetch-demand-", dir="/private/tmp") as directory:
            work = Path(directory)
            binary = work / "checks"
            build = subprocess.run(
                ["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library",
                 str(HELPER), str(FIXTURE), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for name, value in checks.items():
                with self.subTest(name=name):
                    self.assertIs(value, True)


if __name__ == "__main__":
    unittest.main()
