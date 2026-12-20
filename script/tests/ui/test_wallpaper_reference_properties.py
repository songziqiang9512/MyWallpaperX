"""Seeded checks for the opaque wallpaper reference identity contract.

Full-regression only. Compiles the production reference model and asserts that
equality, hashing, the storage key and workshop search normalization agree.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SOURCES = [
    ROOT / "MyWallpaperX/Models/WallpaperReference.swift",
    ROOT / "script/tests/fixtures/ui/WallpaperReferenceProperties.swift",
]


class WallpaperReferencePropertyTests(unittest.TestCase):
    def test_seeded_reference_identity(self):
        with tempfile.TemporaryDirectory(prefix="mwx-reference-properties-", dir="/private/tmp") as directory:
            work = Path(directory)
            binary = work / "checks"
            build = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-warnings-as-errors",
                 *map(str, SOURCES), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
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
