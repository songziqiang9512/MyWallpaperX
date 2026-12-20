"""Measured parse reuse inside the real authored-shader admission chain.

Full-regression only. Five production analyzers are asked about one source
repeatedly (memo hit after the first) versus distinct sources (memo miss every
time). Asserting a speedup keeps the shared parse from silently disappearing.

Not a launch or frame-time measurement: it isolates the admission-chain reuse.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.scene.scene_swift_source_sets import scene_swift_sources

ROOT = Path(__file__).resolve().parents[3]
SOURCES = list(scene_swift_sources("authored_shader_frontend_core"))
FIXTURE = ROOT / "script/tests/fixtures/scene/material/SceneShaderAdmissionChainBenchmark.swift"


class SceneShaderAdmissionChainReuseTests(unittest.TestCase):
    def test_admission_chain_reuses_one_parse(self):
        with tempfile.TemporaryDirectory(prefix="mwx-chain-reuse-", dir="/private/tmp") as directory:
            work = Path(directory)
            binary = work / "bench"
            build = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                 *map(str, SOURCES), str(FIXTURE), "-module-cache-path", str(work / "modules"),
                 "-o", str(binary)],
                capture_output=True, text=True, timeout=240)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            result = json.loads(run.stdout)
            self.assertGreater(result["distinctSourceSeconds"], 0)
            self.assertGreater(result["speedup"], 1.1, result)
            print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    unittest.main()
