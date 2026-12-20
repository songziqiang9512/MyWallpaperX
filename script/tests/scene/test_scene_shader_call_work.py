"""Behavior gate for helper call weights and authored global loop facts."""
from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.scene.scene_swift_source_sets import scene_swift_sources

ROOT = Path(__file__).resolve().parents[3]
SHARED = """
const int steps = 5;
float leaf(float v) { for (int i=0;i<steps;++i) { v+=1.0; } return v; }
float branch(float v) { return leaf(v) + leaf(v); }
float other(float v) { return leaf(v); }
void main() { gl_FragColor = vec4(branch(0.0) + other(0.0)); }
"""
LIMIT = """
float leaf(float v) { for (int j=0;j<255;++j) { v += 1.0; } return v; }
void main() {
    float v=0.0;
    for (int j=0;j<16;++j) { v += leaf(v); }
    gl_FragColor=vec4(v);
}
"""
EXPENSIVE = """
float leaf(float v) { for (int j=0;j<256;++j) { v += 1.0; } return v; }
float expensive(float v) { for (int j=0;j<32;++j) { v += leaf(v); } return v; }
"""
POSITIVE = {
    "shared and repeated calls": (SHARED, 18),
    "exact budget": (LIMIT, 4096),
    "uncalled helper": (EXPENSIVE + "void main() { gl_FragColor=vec4(1.0); }", 1),
    "zero weight": (EXPENSIVE + """
        void main() {
            float v=0.0;
            for (int j=0;j<0;++j) { v += expensive(v); }
            gl_FragColor=vec4(v);
        }
    """, 1),
    "matching overloads": ("""
        float helper(float v) { return v; }
        float helper(float v, float w) { return v+w; }
        void main() { gl_FragColor=vec4(helper(0.0,1.0)); }
    """, 3),
    "macro precedence": ("#define steps 4\n" + SHARED, 15),
    "unrelated shadow": (SHARED.replace("float other(float v) { return leaf(v); }",
        "float other(float v) { float steps=v; return leaf(steps); }"), 18),
}
REJECTED = {
    "global is not constant": SHARED.replace("const int steps = 5", "uniform int steps"),
    "global declared later": SHARED.replace("const int steps = 5;", "").replace(
        "float branch", "const int steps = 5;\nfloat branch"),
    "local write": SHARED.replace("for (int i", "steps += 1; for (int i"),
    "local shadow": SHARED.replace("for (int i", "int steps=int(v); for (int i"),
    "mutable argument": SHARED.replace("float leaf", "void changed(inout int v) { v+=1; }\nfloat leaf")
        .replace("for (int i", "changed(steps); for (int i"),
    "ambiguous global": SHARED.replace("const int steps = 5;",
        "const int steps = 5; const int alternate = steps;"),
}
CYCLES = {
    "earliest affected caller": ("float healthy(float v) { return v; }\n"
        "float wrapper(float v) { return left(v); }\n"
        "float left(float v) { return right(v); }\n"
        "float right(float v) { return left(v); }\n"
        "void main() { gl_FragColor=vec4(healthy(0.0)); }", "wrapper", 2),
    "direct cycle": ("float turn(float v) { return turn(v); }\n"
        "void main() { gl_FragColor=vec4(0.0); }", "turn", 1),
    "conservative overload": ("float ping(float v) { return ping(v,1.0); }\n"
        "float ping(float v,float w) { return v+w; }\n"
        "void main() { gl_FragColor=vec4(ping(0.0,1.0)); }", "ping", 1),
}

def run_cases(binary):
    sources = [*(s for s, _ in POSITIVE.values()), *REJECTED.values(),
               *(s for s, _, _ in CYCLES.values()), LIMIT.replace("255", "256")]
    return json.loads(subprocess.run([str(binary)], input=json.dumps(sources),
        check=True, timeout=15, capture_output=True, text=True).stdout)


class SceneShaderCallWorkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        swift = shutil.which("swiftc")
        if not swift:
            raise unittest.SkipTest("swiftc unavailable")
        directory = tempfile.TemporaryDirectory(prefix="scene-shader-call-work-")
        cls.addClassCleanup(directory.cleanup)
        path = Path(directory.name)
        binary = path / "shader-call-work"
        compile = subprocess.run([
            swift, "-parse-as-library", "-j", "2",
            *map(str, scene_swift_sources("authored_shader_frontend_core")),
            str(ROOT / "script/tests/fixtures/scene/material/SceneShaderCallWorkHarness.swift"),
            "-module-cache-path", str(path / "modules"), "-o", str(binary),
        ], timeout=240, capture_output=True, text=True)
        if compile.returncode:
            raise RuntimeError(compile.stdout + compile.stderr)
        cls.results = run_cases(binary)

    def test_named_helpers_and_limits(self):
        for (name, (_, work)), (bounded, type_only) in zip(
            POSITIVE.items(), self.results[:len(POSITIVE)], strict=True,
        ):
            with self.subTest(name=name):
                self.assertEqual(bounded, ["accepted", str(work)])
                self.assertEqual(type_only, ["accepted", "1"])
        bounded, type_only = self.results[-1]
        self.assertEqual(bounded, ["loopBudgetExceeded",
                                   "Shader expanded static work 4097 exceeds 4096.", "0"])
        self.assertEqual(type_only, ["accepted", "1"])

    def test_local_scope_and_mutation_still_reject_a_loop(self):
        loops = self.results[len(POSITIVE):len(POSITIVE) + len(REJECTED)]
        for name, (bounded, type_only) in zip(REJECTED, loops, strict=True):
            with self.subTest(name=name):
                self.assertEqual(bounded[0], "dynamicLoop")
                self.assertEqual(type_only, ["accepted", "1"])

    def test_earliest_affected_cycle_owner(self):
        cycles = self.results[len(POSITIVE) + len(REJECTED):-1]
        for (name, (_, owner, line)), (bounded, type_only) in zip(CYCLES.items(), cycles, strict=True):
            with self.subTest(name=name):
                expected = ["recursiveFunction", f"Shader function '{owner}' is recursive.", str(line)]
                self.assertEqual(bounded, expected)
                self.assertEqual(type_only, expected)
