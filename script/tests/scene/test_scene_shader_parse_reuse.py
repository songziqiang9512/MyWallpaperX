"""Measured single-entry parse reuse for authored fragment syntax.

Full-regression only. Compiles the complete standalone authored-shader frontend
boundary plus a benchmark harness and compares repeated parses of one source
(memo hit) against parses of distinct sources (memo miss). The ratio assertion
keeps the memo from silently disappearing.

Not a launch or frame-time measurement: it isolates the parse-reuse mechanism.
"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.scene.scene_swift_source_sets import scene_swift_sources

ROOT = Path(__file__).resolve().parents[3]
SOURCES = list(scene_swift_sources("authored_shader_frontend_core"))
FIXTURE = ROOT / "script/tests/fixtures/scene/material/SceneAuthoredShaderParseReuseBenchmark.swift"


class SceneShaderParseReuseTests(unittest.TestCase):
    def test_single_entry_parse_is_reused(self):
        with tempfile.TemporaryDirectory(prefix="mwx-parse-reuse-", dir="/private/tmp") as directory:
            work = Path(directory)
            binary = work / "bench"
            build = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                 *map(str, SOURCES), str(FIXTURE), "-module-cache-path", str(work / "modules"),
                 "-o", str(binary)],
                capture_output=True, text=True, timeout=240)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            result = json.loads(run.stdout)
            self.assertGreater(result["uncachedSeconds"], 0)
            self.assertGreater(result["speedup"], 3.0, result)
            print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    unittest.main()
