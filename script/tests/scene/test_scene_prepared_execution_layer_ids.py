#!/usr/bin/env python3
"""Run prepared Scene catalog reads with exact identities and foreign claims."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
CATALOG = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneResolvedMaterialExecutionCapabilityCatalog.swift"
FIXTURE = ROOT / "script/tests/fixtures/scene/graph/ScenePreparedExecutionLayerIDsHarness.swift"


class ScenePreparedExecutionLayerIDsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_prepared_and_replaced_owners_keep_exact_accepted_layers(self) -> None:
        def slice_between(text: str, first: str, after: str) -> str:
            start = text.index(first)
            return text[start:text.index(after, start)]

        source = CATALOG.read_text()
        token = slice_between(source, "    nonisolated struct Token:", "    nonisolated struct SceneBackgroundRequirement:")
        owner = slice_between(source, "    private let ownerID:", "    func runtimeDispositionOwnership(")
        getter = slice_between(source, "    var executionLayerIDs:", "    var mayKeepCapturedSceneColorHistory:") if (
            "    var executionLayerIDs:" in source
        ) else ""
        harness = FIXTURE.read_text().replace("/* TOKEN_AND_CLAIM */", token).replace(
            "/* CATALOG_STORAGE_AND_INIT */", owner).replace("/* EXECUTION_IDS */", getter)
        with tempfile.TemporaryDirectory(prefix="mwx-prepared-layer-ids-") as output:
            folder = Path(output)
            swift = folder / "Harness.swift"
            swift.write_text(harness)
            binary = folder / "check"
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    build = subprocess.run(["swiftc", mode, "-parse-as-library", str(swift), "-o", str(binary)],
                                           capture_output=True, text=True, cwd=ROOT)
                    self.assertEqual(build.returncode, 0, build.stderr)
                    execution = subprocess.run([str(binary)], capture_output=True, text=True, cwd=ROOT)
                    self.assertEqual(execution.returncode, 0, execution.stderr)
                    self.assertEqual(execution.stdout.strip(), "2160 steady and replacement execution ID cases")


if __name__ == "__main__":
    unittest.main()
