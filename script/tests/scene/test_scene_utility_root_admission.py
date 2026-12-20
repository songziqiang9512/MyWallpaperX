#!/usr/bin/env python3
"""Run the actual conditional Scene root planning code without Metal allocations."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = ROOT / "script/tests/fixtures/scene/graph/SceneUtilityRootAdmissionHarness.swift"


class SceneUtilityRootAdmissionTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_root_rejections_and_project_color_visibility_preserve_authored_order(self) -> None:
        sources = {name: (SCENE / path).read_text() for name, path in {
            "plan": "Rendering/Composition/SceneUtilityLayerRuntimePlan.swift",
            "root": "Rendering/Frame/SceneMetalRenderer+ClearColor.swift",
            "effects": "Rendering/Frame/SceneMetalRenderer+EffectExecution.swift",
        }.items()}
        plan = sources["plan"]
        declarations = swift_declaration(plan, "nonisolated struct SceneUtilityLayerRuntimePlan {")
        declarations += "\nnonisolated enum SceneUtilityLayerRuntimePlanner {\n" + "\n".join(
            swift_declaration(plan, signature) for signature in (
                "    nonisolated enum BackgroundSource {", "    nonisolated struct Execution {",
            )
        ) + "\n}\n"
        root = "\n".join(swift_declaration(sources["root"], signature) for signature in (
            "    nonisolated enum RootMultisamplePlan {", "    func clearRootMultisamplePlan(",
            "    func mainLayersAllowMultisampling(", "    func mainLayerAllowsMultisampling(",
        ))
        text = FIXTURE.read_text().replace("/* ROOT_ADMISSION */", root).replace(
            "/* UTILITY_EXECUTION_RULE */", swift_declaration(sources["effects"], "    static func executesUtilityPlan("))
        text = text.replace("/* EXECUTABLE_UTILITY_PLANS */",
                            swift_declaration(sources["effects"], "    static func executableUtilityPlans("))
        with tempfile.TemporaryDirectory(prefix="mwx-utility-root-admission-") as directory:
            work = Path(directory)
            harness = work / "Harness.swift"
            harness.write_text(text + "\n" + declarations)
            binary = work / "test"
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    compile_result = subprocess.run([
                        "swiftc", mode, "-parse-as-library", str(harness), "-o", str(binary),
                    ], capture_output=True, text=True, cwd=ROOT)
                    self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
                    result = subprocess.run([str(binary)], capture_output=True, text=True, cwd=ROOT)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), "utility root policy: 12 ordered admissions, 10 capture visibility, 7 executable batches")


if __name__ == "__main__":
    unittest.main()
