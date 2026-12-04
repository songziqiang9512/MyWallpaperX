"""Native visibility/media gates and real Video activation/rollback counterexamples."""
from pathlib import Path
import json
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = ROOT / "script/tests/fixtures/playback-lifecycle"
PROBE = ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackSurfaceVisibility.swift"

class PlaybackVisibilityTests(unittest.TestCase):
    def run_harness(self, sources, name, timeout, arguments=()):
        with tempfile.TemporaryDirectory(prefix="mwx-playback-visibility-") as temporary:
            folder = Path(temporary)
            binary = folder / "harness"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", *map(str, sources),
                str(FIXTURES / name), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            command = [str(binary), str(folder / "generated.mov"), *map(str, arguments)]
            result = subprocess.run(command,
                capture_output=True, text=True, timeout=timeout)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            return result.stdout

    def test_window_and_latest_native_media_gates(self):
        self.run_harness([PROBE, ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/WebMediaPlaybackGate.swift"],
            "ProbeGateHarness.swift", 20)

    def run_video_harness(self, *arguments):
        sources = sorted((ROOT / "WallpaperDaemonSources/Daemon").rglob("*.swift"))
        sources += [PROBE, ROOT / "MyWallpaperX/Core/Playback/DaemonProtocol.swift",
            ROOT / "MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift",
            ROOT / "MyWallpaperX/Core/DaemonKit/DaemonParentLifetime.swift"]
        return self.run_harness(sources, "VideoHarness.swift", 30, arguments)

    def test_real_video_visibility_and_rollback(self):
        self.run_video_harness()

    @unittest.skipUnless(shutil.which("ffmpeg"), "requires ffmpeg to generate the AAC tracks")
    def test_zero_volume_only_suppresses_a_single_nonlooping_audio_track(self):
        with tempfile.TemporaryDirectory(prefix="mwx-video-audio-fixtures-") as temporary:
            root = Path(temporary)
            single, alternate = root / "single.mov", root / "alternate.mov"
            ffmpeg = ["ffmpeg", "-nostdin", "-v", "error"]
            subprocess.run([*ffmpeg, "-f", "lavfi", "-i", "color=s=64x64:r=30:d=1.6",
                "-f", "lavfi", "-i", "sine=frequency=440", "-t", "2", "-c:v", "libx264",
                "-pix_fmt", "yuv420p", "-c:a", "aac", str(single)], check=True, timeout=20)
            subprocess.run([*ffmpeg, "-i", str(single), "-map", "0:v", "-map", "0:a", "-map", "0:a",
                "-c", "copy", str(alternate)], check=True, timeout=20)
            output = self.run_video_harness("--audio", single, alternate)
            self.assertIn("video-selected-audio-pass", output)
            events = [json.loads(line) for line in output.splitlines() if line.startswith("{")]
            self.assertEqual([event.get("requestID") for event in events if event.get("type") == "ended"], [5])

    def test_downloaded_quality_file_loops_in_the_real_video_daemon(self):
        selected = os.environ.get("MWX_SELECTED_VIDEO_QUALITY_FIXTURE")
        if not selected:
            self.skipTest("requires the isolated marked clip from the Pixabay transfer gate")
        output = self.run_video_harness(Path(selected).resolve(strict=True))
        self.assertIn("selected-video-playback loops=2", output)
        print(next(line for line in output.splitlines() if line.startswith("selected-video-playback ")))
