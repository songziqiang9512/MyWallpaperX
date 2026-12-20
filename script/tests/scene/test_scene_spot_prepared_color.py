#!/usr/bin/env python3
"""Exercise the actual prepared spot Plan, draw-color projection and vertex upload."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = ROOT / "script/tests/fixtures/scene/model/SceneSpotPreparedColorHarness.swift"


def block(file: Path, start: str, end: str) -> str:
    source = file.read_text()
    first = source.index(start)
    return source[first:source.index(end, first)]


class SceneSpotPreparedColorTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_draw_color_bits_and_quad_upload_match_existing_contract(self) -> None:
        lighting = SCENE / "Rendering/Lighting"
        pipeline = lighting / "SceneSpotLightPipeline.swift"
        runtime_color = block(lighting / "SceneSpotLightRuntime.swift",
                              "        let color = SceneDynamicLayerValues.color(",
                              "        guard let intensity")
        quad = block(pipeline, "    private static let vertices:", "\n\n")
        upload_begin = ("        Self.vertices.withUnsafeBufferPointer"
                        if "Self.vertices.withUnsafeBufferPointer" in pipeline.read_text()
                        else "        encoder.setVertexBytes(")
        upload_end = "        encoder.setVertexBytes(\n            &mvp,"
        vertex_upload = block(pipeline, upload_begin, upload_end)
        quad_setup = "var vertices = Self.vertices" if "&vertices," in vertex_upload else ""
        harness = (FIXTURE.read_text().replace("/* PROJECT_COLOR */", runtime_color)
                   .replace("/* QUAD_SOURCE */", quad).replace("/* QUAD_SETUP */", quad_setup)
                   .replace("/* QUAD_UPLOAD */", vertex_upload))

        formats = SCENE / "Format"
        owners = block(formats / "SceneScriptBindingDefinition.swift", "nonisolated struct SceneScriptBindingOwner:",
                       "\nnonisolated enum SceneScriptBindingValueType:")
        evidence = block(formats / "SceneScriptSourceEvidence.swift", "nonisolated struct SceneScriptSourceEvidenceIR:",
                         "\n/// Collects every")
        quad_vertex = block(SCENE / "Rendering/Metal/SceneMetalPipeline.swift", "nonisolated struct SceneQuadVertex",
                            "\n\n")
        with tempfile.TemporaryDirectory(prefix="mwx-spot-runtime-cpu-") as tmp:
            folder = Path(tmp)
            plan = folder / "Plan.swift"
            plan.write_text((lighting / "SceneSpotLightPlan.swift").read_text().replace("import simd", "import Foundation"))
            source = folder / "Harness.swift"
            source.write_text("\n".join((harness, owners, evidence, quad_vertex)))
            exe = folder / "check"
            compile_result = subprocess.run([
                "swiftc", "-parse-as-library", str(source), str(plan), "-o", str(exe),
                str(formats / "SceneAuthoredNumericInput.swift"),
                str(formats / "SceneSpotLightDefinition.swift"), str(formats / "SceneDirectionalLightDefinition.swift"),
                str(SCENE / "Systems/Properties/SceneDynamicSnapshot.swift"),
                str(SCENE / "Systems/Properties/SceneDynamicLayerValues.swift"),
            ], capture_output=True, text=True)
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            run_result = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(run_result.returncode, 0, run_result.stderr)
            self.assertEqual(run_result.stdout.strip(), "prepared spot draw exact 28672 rgb; 96 quad bytes")
