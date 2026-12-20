#!/usr/bin/env python3
"""Exercise source-fallback authored coverage and viewport math without GPU IO."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.support.scene_color_blend_capture_test_support import (
    PROJECTION_SOURCE, projection_support,
)

ROOT = Path(__file__).resolve().parents[3]
COMPOSITION = PROJECTION_SOURCE.parent
DESCRIPTORS = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor+AuthoredAssets.swift"
VECTORS = Path(__file__).resolve().parents[1] / "fixtures/scene/SceneSourceFallbackGeometryChecks.swift"


def source_coverage():
    effect = DESCRIPTORS.read_text().split("    nonisolated struct ModelMaterialLink")[0]
    effect = effect.replace("nonisolated extension SceneRenderDescriptor", "nonisolated struct SceneRenderDescriptor")
    plan = PROJECTION_SOURCE.read_text()
    rules = plan[plan.index("    static func blocksSourceCoverage("):plan.index("    static func projectedGeometry(")]
    return (
        "import Foundation\n" + effect + "}\n"
        + "nonisolated struct SceneEffectTextureInput: Codable { let value: String }\n"
        + "nonisolated enum SceneDocument { typealias ShaderValue = Int }\n"
        + "nonisolated extension SceneLayerSourcePassthroughPlan {\n" + rules + "}\n"
    )


class SceneSourceFallbackGeometryTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("xcrun"), "native Swift/Metal SDK unavailable")
    def test_coverage_and_projection_keep_neighbor_semantics(self):
        with tempfile.TemporaryDirectory(prefix="mwx-source-fallback-") as directory:
            d = Path(directory)
            coverage, geometry, executable = (d / name for name in ("Coverage.swift", "Geometry.swift", "run"))
            coverage.write_text(source_coverage())
            geometry.write_text(projection_support())
            result = subprocess.run([
                "xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                str(coverage), str(geometry), str(COMPOSITION / "SceneBlendModeShaderSource.swift"),
                str(VECTORS), "-o", str(executable),
            ], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("source-fallback coverage and projection: OK", result.stdout)


if __name__ == "__main__":
    unittest.main()
