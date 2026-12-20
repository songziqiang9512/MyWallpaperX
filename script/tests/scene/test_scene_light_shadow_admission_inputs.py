#!/usr/bin/env python3
"""Execute real shadow ordering and the render prologue on CPU inputs."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = ROOT / "script/tests/fixtures/scene/model/SceneShadowAdmissionInputsHarness.swift"


class SceneLightShadowAdmissionInputsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_shadow_order_and_failure_publication_follow_current_light_authority(self) -> None:
        # These exact product excerpts have no platform renderer side effect;
        # the fixture compiles them rather than reimplementing their decisions.
        light_source = (SCENE / "Rendering/Lighting/SceneLightSnapshot.swift").read_text()
        light = light_source[light_source.index("nonisolated struct SceneLightSnapshot {"):
                             light_source.index("    static func make(")] + "}\n"
        drawing_source = (SCENE / "Rendering/Frame/SceneMetalRenderer+SceneDrawing.swift").read_text()
        declaration = drawing_source.index("        let shadowLights =")
        drawings = drawing_source[declaration:drawing_source.index("        let hasShadowReceiver =")]
        harness = FIXTURE.read_text().replace("/* LIGHT_SNAPSHOT_PROJECTION */", light)
        harness = harness.replace("/* SCENE_DRAWING_SHADOW_ADMISSION */", drawings)
        with tempfile.TemporaryDirectory(prefix="mwx-shadow-admission-inputs-") as output:
            folder = Path(output)
            source = folder / "Harness.swift"
            source.write_text(harness)
            executable = folder / "check"
            build = subprocess.run(["swiftc", "-parse-as-library", str(source), "-o", str(executable)],
                                   capture_output=True, text=True)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(run.stdout.strip(), "shadow admission exact 216")


if __name__ == "__main__":
    unittest.main()
