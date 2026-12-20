#!/usr/bin/env python3
"""Exercise the executable author decoders and their different numeric contracts."""

from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_particle_definitions import SWIFT_SOURCES as PARTICLE_SOURCES


ROOT = Path(__file__).resolve().parents[3]
FORMAT = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Format"
FIXTURE = ROOT / "script/tests/fixtures/scene/SceneAuthoredNumericInputHarness.swift"


class SceneAuthoredNumericInputTests(unittest.TestCase):
    def test_existing_consumer_contracts_match_token_reference(self) -> None:
        if shutil.which("swiftc") is None:
            self.skipTest("swiftc is unavailable")
        formats = (
            "SceneDocument+NumericParsing", "SceneDocument+ShaderValue", "SceneJSONValue",
            "SceneTimelineAnimation", "SceneDirectionalLightDefinition", "ScenePointLightDefinition",
            "SceneSpotLightDefinition", "SceneTubeLightDefinition",
        )
        sources = [FORMAT / f"{name}.swift" for name in formats]
        sources += [source for source in PARTICLE_SOURCES if source.name != "ScenePkgReader.swift"]
        with tempfile.TemporaryDirectory(prefix="mwx-author-numeric-") as directory:
            binary = Path(directory) / "numeric-input"
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    result = subprocess.run(
                        ["swiftc", mode, "-parse-as-library", *map(str, sources), str(FIXTURE), "-o", str(binary)],
                        capture_output=True, text=True, cwd=ROOT,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    run = subprocess.run([str(binary)], capture_output=True, text=True, cwd=ROOT)
                    self.assertEqual(run.returncode, 0, run.stderr)
                    self.assertEqual(run.stdout.strip(), "17306 authored numeric projections matched")


if __name__ == "__main__":
    unittest.main()
