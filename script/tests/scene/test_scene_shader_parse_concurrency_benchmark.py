"""Concurrency pressure for the single-entry parse memo.

Full-regression only. Compiles the standalone authored-shader frontend plus a
benchmark harness, then measures eight threads against a single-thread control
under two patterns: per-thread distinct sources (memo thrash) and all threads on
one source (pure lock ping-pong). Results are recorded, not asserted as ratios,
to avoid a flaky timing gate.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.scene.scene_swift_source_sets import scene_swift_sources

ROOT = Path(__file__).resolve().parents[3]
SOURCES = list(scene_swift_sources("authored_shader_frontend_core"))
FIXTURE = ROOT / "script/tests/fixtures/scene/material/SceneAuthoredShaderParseConcurrencyBenchmark.swift"


class SceneShaderParseConcurrencyTests(unittest.TestCase):
    def test_concurrent_parse_results_match_single_thread(self):
        with tempfile.TemporaryDirectory(prefix="mwx-parse-concurrency-", dir="/private/tmp") as directory:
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
            self.assertIs(result["concurrencyCorrect"], True, result)
            self.assertGreater(result["singleSeconds"], 0.0)
            self.assertGreater(result["distinctSeconds"], 0.0)
            self.assertGreater(result["sameSeconds"], 0.0)
            print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    unittest.main()
