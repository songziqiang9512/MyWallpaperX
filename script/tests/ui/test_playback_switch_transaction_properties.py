"""Seeded property checks for the pure playback switch transaction.

Full-regression only. Compiles the production state machine and its runtime
kind enum, then asserts documented ownership rules over random operation
sequences.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SOURCES = [
    ROOT / "MyWallpaperX/Core/PlaybackControl/WallpaperRuntimeSwitch.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackSwitchTransaction.swift",
    ROOT / "script/tests/fixtures/playback/PlaybackSwitchTransactionProperties.swift",
]


class PlaybackSwitchTransactionPropertyTests(unittest.TestCase):
    def test_seeded_transaction_invariants(self):
        with tempfile.TemporaryDirectory(prefix="mwx-switch-tx-", dir="/private/tmp") as directory:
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
