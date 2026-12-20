"""Seeded checks for command routing and pause-intent aggregation.

Full-regression only. Compiles the production multiplexer with a recording
engine mock and asserts registration, targeted/broadcast dispatch and pause
snapshot rules.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SOURCES = [
    ROOT / "MyWallpaperX/Core/PlaybackControl/WallpaperEngineCommand.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/ScenePlaybackShortcut.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackIntentEpoch.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackEngineControlling.swift",
    ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackCommandMultiplexer.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopStorage/ScenePlaybackSource.swift",
    ROOT / "script/tests/fixtures/playback/PlaybackCommandMultiplexerProperties.swift",
]


class PlaybackCommandMultiplexerPropertyTests(unittest.TestCase):
    def test_seeded_command_routing(self):
        with tempfile.TemporaryDirectory(prefix="mwx-multiplexer-properties-", dir="/private/tmp") as directory:
            work = Path(directory)
            binary = work / "checks"
            build = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-warnings-as-errors",
                 *map(str, SOURCES), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=180)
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
