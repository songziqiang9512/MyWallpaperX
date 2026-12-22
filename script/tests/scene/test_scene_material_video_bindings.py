"""Exercise the real Session-to-Bridge video bindings without AV/Metal leaves."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from script.tests.support.scene_initial_video_resource_readiness_fixture import (
    ROOT, SCENE, declaration,
)


class SceneMaterialVideoBindingTests(unittest.TestCase):
    def test_surface_installation_preserves_sorted_video_resolution(self):
        bridge = (SCENE / "Rendering/Graph/SceneResolvedMaterialRuntimeBridge.swift").read_text()
        session = (SCENE / "Runtime/Session/SceneDesktopWallpaperSession+SurfacePreparation.swift").read_text()
        fields = declaration(bridge, "    nonisolated struct AssetVideoBinding")
        field = "    var orderedAssetVideoBindings: [AssetVideoBinding]?"
        self.assertIn(field, bridge)
        slot = "        var orderedAssetVideoBindings: [SceneResolvedMaterialRuntimeBridge.AssetVideoBinding]?"
        bind = "            if orderedAssetVideoBindings == nil, "
        binding = declaration(session, bind)
        assignment = "            materialRuntime.orderedAssetVideoBindings = orderedAssetVideoBindings"
        self.assertEqual(session.count(assignment), 1)
        self.assertIn(slot, session)
        loop = session.index("        for prepared in preparedSurfaces", session.index(slot))
        screen_guard = declaration(session, "            guard let screen = screensByID[screenID]")
        self.assertLess(loop, session.index(screen_guard))
        self.assertLess(session.index(screen_guard), session.index(binding))
        self.assertLess(session.index(binding), session.index(assignment))
        self.assertLess(session.index(assignment), session.index("            guard let metalView =", loop))
        fixture = ROOT / "script/tests/fixtures/scene/material/SceneMaterialVideoBindingChecks.swift"
        source = (fixture.read_text()
            .replace("// BRIDGE_FROM_PRODUCT", fields + "\n" + field + "\n" + declaration(bridge, "    func resolvedAssetStates("))
            .replace("// STORAGE_FROM_PRODUCT", slot)
            .replace("// SCREEN_GUARD_FROM_PRODUCT", screen_guard)
            .replace("// BIND_AND_ASSIGN_FROM_PRODUCT", binding + "\n" + assignment))
        compiler = ([os.environ["SWIFTC"]] if "SWIFTC" in os.environ else
            ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"])
        with tempfile.TemporaryDirectory(prefix="mwx-video-material-bindings-") as directory:
            swift, binary = (Path(directory) / name for name in ("Fixture.swift", "fixture"))
            swift.write_text(source)
            for mode, extra in (("-Onone", ["-D", "DEBUG"]), ("-O", ["-whole-module-optimization"])):
                with self.subTest(mode=mode):
                    built = subprocess.run([*compiler, mode, *extra, "-parse-as-library", "-swift-version", "5",
                        "-default-isolation", "MainActor", "-strict-concurrency=complete", "-warnings-as-errors",
                        SCENE / "Resources/Textures/SceneTextureLookupIdentity.swift",
                        SCENE / "Systems/Properties/SceneDynamicSnapshot.swift", swift, "-o", binary],
                        capture_output=True, text=True, timeout=90)
                    self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                    result = subprocess.run([binary], capture_output=True, text=True, timeout=15)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    checks = json.loads(result.stdout)
                    self.assertEqual(len(checks), 13)
                    self.assertTrue(all(checks.values()), checks)
                    print(f"{mode}: {len(checks)} actual binding path checks (AV/Metal stand-ins)")
