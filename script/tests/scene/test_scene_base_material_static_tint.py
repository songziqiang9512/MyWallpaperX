#!/usr/bin/env python3
"""Real prepared single-texture interface admission and compositor lowering.

The fixture uses self-authored shader stages. Only descriptor/value, Template
and reflected-field leaves are doubled; preprocessing, schema, neutral proof,
compiler, Finalizer uniform ownership and uniform byte encoding are real.
The RuntimeCatalog and complete Program/GPU execution are outside this gate.
No Metal device, Workshop shader body or VM is executed.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene import test_scene_sampler_default_purpose as schema_fixture


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = (Path(__file__).resolve().parents[1] / "fixtures") / "scene/material/SceneBaseMaterialStaticTintHarness.swift"
SOURCES = list(dict.fromkeys([
    *schema_fixture.SWIFT_SOURCES,
    SCENE / "Compilation/ShaderContract/SceneShaderCacheIdentity.swift",
    SCENE / "Compilation/Material/SceneEffectTextureInput.swift",
    SCENE / "Systems/Properties/SceneUserProperty.swift",
    SCENE / "Systems/Properties/SceneUserPropertyBindings.swift",
    SCENE / "Systems/Properties/SceneScriptDynamicProviderHostContract.swift",
    SCENE / "Compilation/Material/SceneBaseMaterialColorModulationCompiler.swift",
]))

# Retain the nearest schema harness's unrelated failure DTOs. The descriptor
# leaves below are the only extra linkage and do not implement admission.
SUPPORT = schema_fixture.SUPPORT.partition(
    "nonisolated struct SceneRenderDescriptor"
)[0] + r'''
nonisolated enum SceneDocument {
    enum UserKind { case string, null }
    struct ShaderValue {
        var rawValue: String
        var components: [Double]?
        var userValueKind: UserKind? = nil
        var userBinding: String? = nil
        var timeline: Bool? = nil
        var timelineDiagnostics: [String] = []
        var scriptSource: String? = nil
        var scriptProperties: [String: SceneJSONValue]? = nil
        var bindingKeys: [String] = []
    }
}
nonisolated struct SceneRenderDescriptor {
    struct Layer {
        var id: Int = 57
        var imagePath: String? = "models/unseen/tint.json"
        var contentKind = "image"
        var visible: Bool? = true
        var utilityLayer: Bool? = nil
        var puppetMeshPath: String? = nil
        var staticModelPath: String? = nil
        var staticBaseTexturePath: String? = nil
        var usesPerspective: Bool? = false
        var effects: [Int] = []
        var dependencyLayerIDs: [Int] = []
        var authoredDependencies: [Int] = []
        var parentID: Int? = nil
        var childLayerIDs: [Int] = []
    }
    struct ModelMaterialLink {
        var modelPath: String
        var materialPath: String?
    }
    struct MaterialPassDescriptor {
        var materialPath = "materials/unseen/tint.json"
        var shaderPath: String? = "unseen/tint"
        var passIndex = 0
        var textureSlots: [String?] = ["unseen/source"]
        var texturePaths = ["unseen/source"]
        var userTextureInputs: [SceneEffectTextureInput?] = []
        var userShaderValues: [String: String] = [:]
        var blending: String? = "translucent"
        var depthTest: String? = "disabled"
        var depthWrite: String? = "disabled"
        var cullMode: String? = "nocull"
        var alphaWriting: String? = "default"
        var combos: [String: Int] = [:]
        var constantShaderValues: [String: SceneDocument.ShaderValue] = [:]
    }
    var layers: [Layer] = [.init()]
    var modelMaterialLinks: [ModelMaterialLink] = [
        .init(modelPath: "models/unseen/tint.json", materialPath: "materials/unseen/tint.json")
    ]
    var materialPasses: [MaterialPassDescriptor] = [.init()]
}
'''


class SceneBaseMaterialStaticTintTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary = tempfile.TemporaryDirectory(prefix="mwx-static-material-tint-")
        cls.addClassCleanup(cls.temporary.cleanup)
        root = Path(cls.temporary.name)
        support = root / "Support.swift"
        support.write_text(SUPPORT, encoding="utf-8")
        binary = root / "static-material-tint"
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(root / "clang-modules")
        environment["SWIFT_MODULECACHE_PATH"] = str(root / "swift-modules")
        environment["MWX_SCENE_GENERIC_SHADER_CACHE"] = str(root / "preparation-cache")
        compiled = subprocess.run(
            [swiftc, "-parse-as-library", *map(str, SOURCES), str(support), str(FIXTURE),
             "-framework", "Metal", "-framework", "CoreGraphics", "-framework", "ImageIO",
             "-module-cache-path", str(root / "swift-modules"), "-o", str(binary)],
            cwd=ROOT, capture_output=True, text=True, env=environment, timeout=180,
        )
        if compiled.returncode:
            raise AssertionError(compiled.stderr)
        completed = subprocess.run(
            [str(binary)], cwd=ROOT, capture_output=True, text=True,
            env=environment, check=True, timeout=30,
        )
        cls.result = json.loads(completed.stdout)

    def test_host_scalar_defaults_retain_the_interface_and_real_frame_writer(self) -> None:
        rows = self.result["scalarHostDefaults"]["rows"]
        self.assertEqual(len(rows), 72)
        for row in rows:
            if row["mode"] not in {"host-time", "host-frame-time"}:
                continue
            with self.subTest(variant=row["variant"], role=row["role"], mode=row["mode"]):
                self.assertEqual(row["count"], 1)
                self.assertFalse(row["canLower"])
                self.assertEqual(row["default"], [row["neutral"]])
                self.assertEqual(row["schemaKeys"], [row["symbol"], row["alias"]])
                self.assertEqual(row["declarationCount"], 0)
                self.assertEqual(row["mvpOwner"], "host.modelViewProjection")
                is_time = row["mode"] == "host-time"
                self.assertEqual(row["owner"], "host.time" if is_time else "host.frameTime")
                self.assertEqual(row["floatBytes"], [0.25, 0.75] if is_time else [0.125, 0.375])
                if row["variant"] == "renamed":
                    self.assertEqual(row["model"], "models/independent/host-default.json")
                    self.assertEqual(row["material"], "materials/independent/host-default.json")

    def test_host_name_and_alias_declarations_reach_the_real_finalizer_conflict(self) -> None:
        for row in self.result["scalarHostDefaults"]["rows"]:
            if not row["mode"].startswith(("host-name", "host-alias")):
                continue
            with self.subTest(variant=row["variant"], role=row["role"], mode=row["mode"]):
                self.assertEqual(row["count"], 1)
                self.assertFalse(row["canLower"])
                self.assertEqual(row["declarationCount"], 1)
                self.assertEqual(row["owner"], "uniform/hostUniformDeclarationConflict")

    def test_author_scalar_and_host_like_aliases_keep_neutral_lowering(self) -> None:
        for row in self.result["scalarHostDefaults"]["rows"]:
            if not row["mode"].startswith("author-"):
                continue
            with self.subTest(variant=row["variant"], role=row["role"], mode=row["mode"]):
                self.assertEqual(row["count"], 1)
                self.assertTrue(row["canLower"])
                self.assertEqual(row["owner"], "static")
                self.assertEqual(row["floatBytes"], [row["neutral"]])
                self.assertEqual(row["mvpOwner"], "host.modelViewProjection")
                if row["mode"] == "author-host-alias":
                    self.assertEqual(row["alias"], "g_Daytime")
                    self.assertEqual(row["declarationCount"], 1)

    def test_unannotated_scalar_hosts_do_not_gain_compiler_admission(self) -> None:
        for row in self.result["scalarHostDefaults"]["rows"]:
            if row["mode"] != "unannotated-host":
                continue
            with self.subTest(variant=row["variant"], role=row["role"]):
                self.assertEqual(row["count"], 0)
                self.assertEqual(row["default"], [])
                is_time = row["symbol"] == "g_Time"
                self.assertEqual(row["owner"], "host.time" if is_time else "host.frameTime")
                self.assertEqual(row["floatBytes"], [0.25, 0.75] if is_time else [0.125, 0.375])

    def test_dynamic_scalar_roles_keep_source_and_encode_the_user_domain(self) -> None:
        rows = self.result["dynamicScalarRoles"]["rows"]
        self.assertEqual(len(rows), 52)
        for row in rows:
            with self.subTest(variant=row["variant"], mode=row["mode"]):
                if row["mode"].startswith("reject-"):
                    self.assertEqual(row["count"], 0)
                    continue
                self.assertEqual(row["count"], 1)
                self.assertFalse(row["canLower"])
                self.assertEqual(row["keys"], row["expected"])
                self.assertEqual(row["hasScript"], row["mode"] == "mixed")
                self.assertEqual(row["alphaUser"], "opacity" if row["mode"] == "mixed" else "")
                if row["mode"] != "brightness":
                    self.assertEqual(row["schemaRange"], [0, 6])
                    self.assertEqual(row["fragmentFloatBytes"], [0.5, 2, 8])
                if row["variant"] == "renamed":
                    self.assertEqual(row["model"], "models/independent/scalar.json")
                    self.assertEqual(row["material"], "materials/independent/scalar.json")

    def test_static_black_and_nonwhite_are_immutable_bindings(self) -> None:
        self.assertEqual(self.result["staticBlack"]["color"], [0, 0, 0])
        self.assertEqual(self.result["staticNonwhite"]["color"], [0.2, 0.4, 0.6])
        self.assertEqual(self.result["staticComma"]["color"], [0.2, 0.4, 0.6])
        for name in ["staticBlack", "staticNonwhite", "staticComma", "directVec2UV"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 1)
                self.assertTrue(self.result[name]["canLower"])
                self.assertFalse(self.result[name]["hasScript"])

    def test_full_source_schema_consumes_the_shared_color_purpose_proof(self) -> None:
        self.assertTrue(self.result["sharedTintPowerPurpose"]["matches"])
        self.assertTrue(self.result["sharedPurposePreservesAlreadyTypedSampler"]["matches"])

    def test_full_source_precedes_independent_effects_without_direct_tint_claim(self) -> None:
        for name in ["fullProgramEffects", "fullProgramMixedEffectConsumers"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 1)
                self.assertFalse(self.result[name]["canLower"])
                self.assertEqual(self.result[name]["context"], 57)
        self.assertEqual(self.result["effects"]["count"], 0)
        self.assertEqual(self.result["fullProgramEffectSiblingWithDependency"]["count"], 0)

    def test_script_binding_retains_the_existing_dynamic_resource_boundary(self) -> None:
        self.assertEqual(self.result["scriptDynamic"]["count"], 1)
        self.assertTrue(self.result["scriptDynamic"]["hasScript"])
        self.assertEqual(self.result["scriptDynamic"]["properties"], 1)
        self.assertEqual(self.result["scriptWithoutDynamicResource"]["count"], 0)

    def test_user_and_mixed_color_keep_one_material_target(self) -> None:
        for name in ["strictUserColor", "mixedUserScriptColor", "mixedColorAndUserAlpha"]:
            with self.subTest(name=name):
                row = self.result[name]
                self.assertEqual(row["count"], 1)
                self.assertEqual(row["colorUserKey"], "palette")
                self.assertEqual(row["key"], "surface-key")
                self.assertTrue(row["colorTargetMatches"])
                self.assertEqual(row["hasScript"], name != "strictUserColor")
        self.assertEqual(self.result["mixedColorAndUserAlpha"]["alphaUserKey"], "liveOpacity")
        self.assertEqual(self.result["mixedUserScriptWithoutDynamicResource"]["count"], 0)

    def test_user_color_requires_the_complete_known_wrapper(self) -> None:
        for name in ["emptyColorUser", "nullColorUser", "unknownUserColorWrapper",
                     "mixedMissingScriptProperties", "multipleColorAliases"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_static_and_script_bindings_preserve_the_real_material_key(self) -> None:
        for name in ["staticBlack", "scriptDynamic"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["material"], "materials/unseen/tint.json")
                self.assertEqual(self.result[name]["key"], "surface-key")

    def test_normalized_duplicate_model_requests_have_one_binding(self) -> None:
        self.assertEqual(self.result["normalizedDuplicate"]["count"], 1)
        self.assertEqual(self.result["normalizedDuplicate"]["model"], "models/unseen/tint.json")

    def test_lookup_aliases_keep_authored_context_and_reject_ambiguous_rows(self) -> None:
        for name, context in [("indexedAliases", 58), ("indexedReversedAliases", 57)]:
            row = self.result[name]
            self.assertEqual(row, dict(self.result["staticNonwhite"], context=context))
        for name in ["indexedAmbiguousLink", "indexedAmbiguousPass", "indexedAmbiguousContract"]:
            self.assertEqual(self.result[name], {"count": 0})

    def test_unknown_user_and_conflicting_wrappers_are_unadmitted(self) -> None:
        for name in ["unknownWrapper", "userColor", "userAlpha", "userShaderValue",
                     "partialScript", "scriptStaticConflict", "animatedColor"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_non_neutral_static_scalars_keep_the_full_source_program(self) -> None:
        for name in ["brightnessTwo", "powerHalf", "powerPoint99", "scrollNonzero", "renamedScroll",
                     "fullProgramMixedColorAndUserAlpha"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 1)
                self.assertFalse(self.result[name]["canLower"])
        mixed = self.result["fullProgramMixedColorAndUserAlpha"]
        self.assertTrue(mixed["colorTargetMatches"])
        self.assertTrue(mixed["alphaTargetMatches"])
        self.assertTrue(mixed["hasScript"])
        self.assertEqual(mixed["colorUserKey"], "palette")
        self.assertEqual(mixed["alphaUserKey"], "liveOpacity")
        for name in ["overflowingBrightness", "nonfinitePower", "renamedDynamicScroll",
                     "unknownBrightnessWrapper"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_static_alpha_uses_the_proven_material_declaration(self) -> None:
        for name, want in [("alphaHalf", 0.5), ("staticAlphaZero", 0),
                           ("staticAlphaOne", 1), ("defaultAlphaQuarter", 0.25),
                           ("arbitraryStaticAlpha", 0.3), ("authoredStockAliasUsesExactAlphaKey", 0.25)]:
            with self.subTest(name=name):
                row = self.result[name]
                self.assertEqual(row["count"], 1)
                self.assertAlmostEqual(row["alpha"], want, places=6)
                self.assertFalse(row["alphaIsDynamic"])
        self.assertEqual(self.result["arbitraryStaticAlpha"]["alphaKey"], "coverage-parameter")
        self.assertEqual(self.result["defaultAlphaQuarter"]["alphaKey"], "")

    def test_strict_user_alpha_retains_prototype_material_identity(self) -> None:
        for name, key in [("strictUserAlpha", "opacity-key"),
                          ("arbitraryUserAlpha", "coverage-parameter")]:
            with self.subTest(name=name):
                row = self.result[name]
                self.assertEqual(row["count"], 1)
                self.assertEqual(row["alphaUserKey"], "liveOpacity")
                self.assertEqual(row["alphaKey"], key)
                self.assertTrue(row["alphaIsDynamic"])
                self.assertTrue(row["alphaTargetMatches"])

    def test_alpha_rejects_ambiguous_invalid_or_non_property_inputs(self) -> None:
        for name in ["negativeAlpha", "oversizedAlpha", "nonfiniteAlpha",
                     "alphaComponentMismatch", "extraAlphaToken", "multipleAlphaAliases",
                     "unknownAlphaWrapper", "emptyAlphaUser", "nullAlphaUser",
                     "scriptedAlpha", "animatedAlpha", "missingAlphaDeclaration", "hostAlphaUniform"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_preserved_raw_tokens_must_agree_with_numeric_components(self) -> None:
        for name in ["malformedColor", "componentMismatch", "extraColorToken",
                     "nonfiniteColor", "outOfRangeColor", "malformedAlpha",
                     "malformedPower", "malformedScroll"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_non_neutral_shader_body_cannot_borrow_the_color_interface(self) -> None:
        for name in ["alphaReplacement", "extraSample", "offsetUV", "fragmentOffsetUV",
                     "fragmentSwizzledUV", "fragmentUnlinkedVarying", "fragmentConstantUV"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_position_requires_the_unoverridden_host_matrix(self) -> None:
        for name in ["customPositionMatrix", "explicitMVPOverride", "defaultMVPSeed"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_position_and_uv_use_the_prepared_image_quad_attributes(self) -> None:
        for name in ["customPositionAttribute", "customUVAttribute"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_sampler_metadata_requires_a_regular_color_input(self) -> None:
        for name in ["invalidSamplerMode", "invalidDepthFormat", "depthSampler", "rgbMaskSampler",
                     "normalMapFormat", "stockNoiseDefault"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_actual_asset_purpose_cannot_be_replaced_with_color(self) -> None:
        for name in ["stockNormalAsset", "stockNoiseAsset"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_scalar_roles_are_distinct_before_expected_values_are_indexed(self) -> None:
        for name in ["sharedScrollUniform", "sharedFragmentScalarUniform"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_unsupported_consumer_shape_and_untyped_color_key_are_rejected(self) -> None:
        for name in ["hidden", "puppet", "hiddenFirstConsumer",
                     "hiddenLastConsumer", "unsupportedSibling", "unadmittedSibling",
                     "effects", "wrongColorKey"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_neutral_perspective_uses_the_existing_compositor_lowering(self) -> None:
        for name in ["perspective", "perspectiveScriptDynamic", "perspectiveRenamedEquivalent"]:
            with self.subTest(name=name):
                row = self.result[name]
                self.assertEqual(row["count"], 1)
                self.assertTrue(row["canLower"])
                self.assertEqual(row["context"], 57)
                self.assertEqual(row["color"], [0.2, 0.4, 0.6])
                self.assertEqual(row["alpha"], 1)
        self.assertTrue(self.result["perspectiveScriptDynamic"]["hasScript"])
        self.assertEqual(self.result["perspectiveRenamedEquivalent"]["model"],
                         "models/independent/paint.json")
        self.assertEqual(self.result["perspectiveRenamedEquivalent"]["material"],
                         "materials/independent/paint.json")
        self.assertEqual(self.result["perspectiveRenamedEquivalent"]["key"], "pigment-key")

    def test_perspective_keeps_nonneutral_and_unproved_consumers_unadmitted(self) -> None:
        for name in ["perspectiveBrightnessTwo", "perspectivePowerHalf", "perspectiveEffects",
                     "perspectiveDepthTest", "perspectiveDepthWrite", "perspectiveCustomMVP",
                     "perspectiveOffsetUV", "perspectiveUnadmittedSibling"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)

    def test_shared_material_has_one_binding_in_first_authored_context(self) -> None:
        for name, context in [("multipleConsumers", 57), ("reversedConsumers", 58),
                              ("mixedPerspectiveConsumers", 57),
                              ("reversedMixedPerspectiveConsumers", 58)]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 1)
                self.assertEqual(self.result[name]["context"], context)
                self.assertEqual(self.result[name]["color"], [0.2, 0.4, 0.6])


    def test_hidden_prototype_prepares_the_requested_full_source_only(self) -> None:
        for name in ["hiddenSourceRequested", "hiddenSourceWithVisibleSibling"]:
            with self.subTest(name=name):
                row = self.result[name]
                self.assertEqual(row["count"], 1)
                self.assertFalse(row["canLower"])
                self.assertEqual(row["context"], 57)
        for name in ["hiddenSourceUnrequested", "hiddenSourceNeutral",
                     "hiddenSourceWithUnsupportedSibling"]:
            with self.subTest(name=name):
                self.assertEqual(self.result[name]["count"], 0)


if __name__ == "__main__":
    unittest.main()
