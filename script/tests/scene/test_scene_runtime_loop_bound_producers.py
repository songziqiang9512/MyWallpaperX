#!/usr/bin/env python3
"""Cold loop bounds join the shader's real active declarations to exact producers."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
RESOLVER = SCENE / "Compilation/Material/SceneResolvedMaterialRuntimeLoopBoundResolver.swift"
FIXTURE = ROOT / "script/tests/fixtures/scene/SceneRuntimeLoopBoundProducerChecks.swift"


def fixture_support():
    contract = (SCENE / "Compilation/ShaderContract/SceneShaderContract.swift").read_text()
    source = (SCENE / "Compilation/ShaderPreparation/SceneShaderVariantEnvironment.swift").read_text()
    model = (SCENE / "Compilation/ShaderFrontend/SceneAuthoredShaderFrontendModel.swift").read_text()
    template = (SCENE / "Compilation/Material/SceneResolvedMaterialProgram.swift").read_text()
    selected = [
        "import Foundation",
        (SCENE / "Format/SceneJSONValue.swift").read_text(),
        "nonisolated struct SceneShaderContract {",
        *(swift_declaration(contract, "nonisolated " + name) for name in
          ("enum StageKind:", "enum DeclarationKind:", "struct Declaration:", "struct Annotation:")),
        "}",
        swift_declaration(contract, "nonisolated indirect enum SceneShaderAnnotationValue:"),
        *(swift_declaration(source, "nonisolated struct " + name) for name in
          ("SceneShaderActiveAnnotation:", "SceneShaderActiveDeclaration:")),
        *(swift_declaration(model, "nonisolated struct " + name) for name in
          ("SceneAuthoredShaderExactScalarFact:", "SceneAuthoredShaderRuntimeLoopBounds:")),
        "nonisolated struct SceneResolvedMaterialTemplate {",
        swift_declaration(template, "nonisolated struct StaticUniformValue:"),
        "struct DynamicUniform: Hashable {}",
        swift_declaration(template, "nonisolated enum UniformValue:"),
        swift_declaration(template, "nonisolated struct UniformDeclaration:"),
        "let uniformDeclarations: [UniformDeclaration]\n}",
        """nonisolated struct SceneShaderPreparedSource {
            let stage: SceneShaderContract.StageKind
            let activeAnnotations: [SceneShaderActiveAnnotation]
            let activeDeclarations: [SceneShaderActiveDeclaration]
        }
        nonisolated struct SceneShaderPreparedProgram {
            let vertex, fragment: SceneShaderPreparedSource
        }""",
    ]
    return "\n".join(selected)


class SceneRuntimeLoopBoundProducerTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift required")
    def test_stage_line_and_first_producer_rules(self):
        with tempfile.TemporaryDirectory(prefix="mwx-loop-bound-producers-") as directory:
            root = Path(directory)
            support, binary = root / "Support.swift", root / "run"
            support.write_text(fixture_support())
            built = subprocess.run(["swiftc", "-parse-as-library", str(support),
                                    str(RESOLVER), str(FIXTURE), "-o", str(binary)],
                                   capture_output=True, text=True, timeout=45)
            self.assertEqual(built.returncode, 0, built.stderr)
            checked = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(checked.returncode, 0, checked.stderr)
            self.assertIn("runtime loop producer checks passed", checked.stdout)


if __name__ == "__main__":
    unittest.main()
