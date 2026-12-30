#!/usr/bin/env python3

"""R3 static material Template projection and fail-closed graph boundaries."""

from __future__ import annotations

import json
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
PROGRAM_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialProgram.swift"
SWIFT_SOURCES = [
    SCENE_ROOT / "Resources/Textures/SceneTextureLookupIdentity.swift",
    SCENE_ROOT / "Compilation/Material/SceneRenderTargetVocabulary.swift",
    SCENE_ROOT / "Compilation/Material/SceneAuthoredMaterialResolver.swift",
    SCENE_ROOT / "Format/SceneJSONValue.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneNamedTextureReference.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderContract/SceneShaderSourceGraph.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderPreparation/SceneShaderMalformedMetadataAdmission.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderContract/SceneShaderLegacyAnnotationJSON.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderContract/SceneShaderContract.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneEffectTextureInput.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Graph/SceneAuthoredEffectRenderPlan.swift",
    SCENE_ROOT / "Compilation/Graph/SceneGraphConditionAdmission.swift",
    SCENE_ROOT / "Compilation/Graph/SceneGraphAdmissionCompiler.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneMaterialRenderState.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneMaterialRenderState+Compilation.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialEffectIngress.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialScriptBindingClassifier.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialTemplateCompiler.swift",
    REPOSITORY_ROOT / "script/tests/fixtures/scene/SceneDeclaredTextureInputChecks.swift",
]


SUPPORT = r'''
import Foundation

nonisolated enum SceneDynamicTarget: Hashable {
    case effectConstant(layerID: Int, effectIndex: Int, passIndex: Int, name: String)
    case materialConstant(layerID: Int, passIndex: Int, name: String, materialPath: String)
}

nonisolated enum SceneDynamicValueType: Hashable { case scalar, vector3 }

nonisolated enum SceneShaderCompatibilityTarget: String, Hashable {
    case unprofiledMetal = "unprofiled-metal"
    case windowsDX11ShaderModel4 = "windows-dx11-sm4"
}

enum SceneShaderUserValueKind {
    case null
    case number
    case string
}

enum SceneDocument {
    struct ShaderValue {
        let rawValue: String
        let valueKind: String
        let userBinding: String?
        let userValueKind: SceneShaderUserValueKind?
        let components: [Double]?
        let timeline: Bool?
        let timelineDiagnostics: [String]
        let scriptSource: String?
        let bindingKeys: [String]

        init(
            rawValue: String,
            valueKind: String = "number",
            userBinding: String? = nil,
            userValueKind: SceneShaderUserValueKind? = nil,
            components: [Double]? = nil,
            timeline: Bool? = nil,
            timelineDiagnostics: [String] = [],
            scriptSource: String? = nil,
            bindingKeys: [String] = []
        ) {
            self.rawValue = rawValue
            self.valueKind = valueKind
            self.userBinding = userBinding
            self.userValueKind = userValueKind
                ?? userBinding.map { _ in .string }
            self.components = components
            self.timeline = timeline
            self.timelineDiagnostics = timelineDiagnostics
            self.scriptSource = scriptSource
            self.bindingKeys = bindingKeys
        }
    }
}

nonisolated struct SceneRenderDescriptor {
    struct EffectDescriptor {
        struct PassDescriptor {
            let passIndex: Int
            let textureSlots: [String?]
            let userTextureInputs: [SceneEffectTextureInput?]
            let combos: [String: Int]
            let constantShaderValues: [String: SceneDocument.ShaderValue]
        }
        let id: String
        let passes: [PassDescriptor]
    }
    struct Layer {
        let id: Int
        let effects: [EffectDescriptor]
    }
    struct MaterialPassDescriptor {
        let id: String
        let materialPath: String
        let shaderPath: String?
        let textureSlots: [String?]
        let userTextureInputs: [SceneEffectTextureInput?]
        let combos: [String: Int]
        let constantShaderValues: [String: SceneDocument.ShaderValue]
        let userShaderValues: [String: String]
        let blending: String?
        let depthTest: String?
        let depthWrite: String?
        let cullMode: String?
        let alphaWriting: String?
    }
    let layers: [Layer]
    let materialPasses: [MaterialPassDescriptor]
}

func namedScalarClassifierContracts() -> [String: Bool] {
    let target = SceneDynamicTarget.effectConstant(layerID: 41, effectIndex: 2, passIndex: 3, name: "turn")
    let admittedTargets: Set<SceneDynamicTarget> = [target]
    let unrelatedTargets: Set<SceneDynamicTarget> = [
        .effectConstant(layerID: 41, effectIndex: 2, passIndex: 3, name: "other"),
    ]
    func binding(_ components: [Double] = [0.6], keys: [String] = ["script", "user", "value"],
                 proof: Set<SceneDynamicTarget> = [], user: String = "dial", timeline: Bool? = nil,
                 runtimeInput: String? = nil,
                 source: String = "export function update(value) { return value * 3 + 0.125; }")
        -> SceneResolvedMaterialScriptBindingClassifier.Binding? {
        SceneResolvedMaterialScriptBindingClassifier.binding(authored: .init(
            rawValue: "0.6", valueKind: "binding", userBinding: user, userValueKind: .string,
            components: components, timeline: timeline,
            scriptSource: source, bindingKeys: keys),
            userValue: runtimeInput, target: target, provenSceneScriptValueTargets: proof)
    }
    func unproven(_ value: SceneResolvedMaterialScriptBindingClassifier.Binding?) -> Bool {
        value?.valueContributors == [.userProperty("dial")] && value?.scriptAttachments == [.unproven]
    }
    let renamed = ["dial", "knob", "positionAmount"].allSatisfy { user in
        let value = binding(proof: admittedTargets, user: user, runtimeInput: user)
        return value?.valueContributors == [.sceneScript] && value?.scriptAttachments.isEmpty == true
    }
    let mixed = binding(keys: ["script", "scriptproperties", "user", "value"],
        proof: admittedTargets, runtimeInput: "dial")
    // Producer gates own input admission. Malformed cases never receive a
    // fabricated prepared target in this consumer-only fixture.
    let animation = binding(keys: ["animation", "script", "user", "value"], timeline: true)
    return [
        "namedScalarRenamedProofsSingleWriter": renamed,
        "namedScalarAbsentProofKeepsUserFallback": unproven(binding()),
        "namedScalarWrongTargetProofKeepsAttachment": unproven(binding(proof: unrelatedTargets)),
        "namedScalarPreparedMixedInputSingleWriter": mixed?.valueContributors == [.sceneScript]
            && mixed?.scriptAttachments.isEmpty == true,
        "unpreparedMixedInputKeepsUserFallback": unproven(binding(
            keys: ["script", "scriptproperties", "user", "value"])),
        "unpreparedUnknownSourceKeepsUserFallback": unproven(binding(source: "unknown unsupported source")),
        "unpreparedVec2KeepsUserFallback": unproven(binding([0.2, 0.3])),
        "unpreparedNonFiniteKeepsUserFallback": unproven(binding([.infinity])),
        "unpreparedExtraKeyKeepsUserFallback": unproven(binding(keys: ["extra", "script", "user", "value"])),
        "unpreparedNamedAnimationKeepsOriginalSources": animation?.valueContributors == [
            .timeline, .userProperty("dial"),
        ] && animation?.scriptAttachments == [.unproven],
    ]
}

'''


HARNESS = (Path(__file__).resolve().parents[1] / "fixtures/scene/scene_resolved_material_template.swift").read_text(encoding="utf-8")


def source_prefix(path: Path, marker: str) -> str:
    source = path.read_text(encoding="utf-8")
    prefix, separator, _ = source.partition(marker)
    if not separator:
        raise RuntimeError(f"production source marker missing: {path.name}: {marker}")
    return prefix


class SceneResolvedMaterialTemplateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-resolved-material-template-"
        )
        temporary = Path(cls.temporary_directory.name)
        evidence = os.environ.get("MWX_MATERIAL_TEMPLATE_EVIDENCE")
        cls.evidence = Path(evidence) if evidence else None
        inputs = list(dict.fromkeys([*SWIFT_SOURCES, PROGRAM_SOURCE, Path(__file__),
            Path(__file__).resolve().parents[1] / "fixtures/scene/scene_resolved_material_template.swift"]))
        before = {str(p.relative_to(REPOSITORY_ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                  for p in inputs}
        if cls.evidence:
            cls.evidence.mkdir(parents=True, exist_ok=True)
            (cls.evidence / "input-freeze.json").write_text(json.dumps(before, indent=2) + "\n")
        template_source = temporary / "SceneResolvedMaterialTemplate.swift"
        support = temporary / "Support.swift"
        harness = temporary / "Harness.swift"
        template_source.write_text(
            source_prefix(PROGRAM_SOURCE, "/// One fully resolved material pass"),
            encoding="utf-8",
        )
        support.write_text(SUPPORT, encoding="utf-8")
        harness.write_text(HARNESS, encoding="utf-8")
        if cls.evidence:
            generated = [template_source, support, harness]
            for source in generated:
                (cls.evidence / source.name).write_bytes(source.read_bytes())
            (cls.evidence / "generated-inputs.json").write_text(json.dumps({
                source.name: hashlib.sha256(source.read_bytes()).hexdigest() for source in generated
            }, indent=2) + "\n")
        binary = temporary / "resolved-material-template"
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(temporary / "clang-cache")
        environment["SWIFT_MODULECACHE_PATH"] = str(temporary / "swift-cache")
        compilation = subprocess.run(
            [
                swiftc,
                *(str(source) for source in SWIFT_SOURCES),
                str(template_source),
                str(support),
                str(harness),
                "-o",
                str(binary),
            ],
            cwd=REPOSITORY_ROOT,
            capture_output=True,
            text=True,
            env=environment,
        )
        if cls.evidence:
            (cls.evidence / "compile.json").write_text(json.dumps({
                "command": compilation.args, "returncode": compilation.returncode,
                "stdout": compilation.stdout, "stderr": compilation.stderr}, indent=2))
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary)],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
            env=environment,
        )
        cls.result = json.loads(completed.stdout)
        after = {str(p.relative_to(REPOSITORY_ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                 for p in inputs}
        if cls.evidence:
            (cls.evidence / "observations.json").write_text(json.dumps(cls.result, indent=2))
            (cls.evidence / "observations.stdout").write_text(completed.stdout)
            (cls.evidence / "observations.stderr").write_text(completed.stderr)
            (cls.evidence / "input-after.json").write_text(json.dumps(after, indent=2) + "\n")
            (cls.evidence / "execution.json").write_text(json.dumps({
                "exitCode": completed.returncode, "inputCount": len(before),
                "sourceImmutable": before == after,
                "binarySHA256": hashlib.sha256(binary.read_bytes()).hexdigest(),
                "gpuDispatches": 0, "appVMOperations": 0}, indent=2) + "\n")
        if before != after:
            raise AssertionError("template fixture source changed during execution")

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def assert_contracts(self, keys: list[str]) -> None:
        for key in keys:
            self.assertTrue(self.result[key], key)

    def test_template_preserves_typed_authored_structure(self) -> None:
        self.assert_contracts([
            "eightSlotsPreserved",
            "holesPreserved",
            "precedenceLowToHigh",
            "typedRequests",
            "namedLayerTargetIsProvider",
            "typedGraphRole",
            "priorEffectOutputIsTypedIngress",
            "combosDeterministic",
            "inheritedInactiveCombosTyped",
            "annotationDefaultStaysOutOfTemplate",
            "stateParsedOnly",
        ])

    def test_graph_and_texture_inputs_fail_closed(self) -> None:
        self.assert_contracts([
            "unknownFailsClosed",
            "InternalCheckerNotAuthorSelectable",
            "slotShapeFailsClosed",
            "blockedGraphRejected",
            "invalidEffectIngressRejected",
            "duplicateNodeRejected",
            "orphanNodeRejected",
            "duplicatePartitionRejected",
            "ownerMismatchRejected",
            "graphUniverseRejected",
        ])

    def test_uniforms_separate_value_producers_from_script_attachments(self) -> None:
        self.assert_contracts([
            "staticExactBits",
            "exactScalarProjectionProven",
            "malformedScalarProjectionRejected",
            "constantFallbackMergedWithDynamic",
            "multipleValueContributorsPreserved",
            "scriptTimelinePreparedTargetProof",
            "unknownScriptTypedUnproven",
            "boundedScriptNeedsExactProof",
            "boundedScriptExactProofBecomesSoleValue",
            "boundedPropertyScriptNeedsExactProof",
            "boundedPropertyScriptExactProofBecomesSoleValue",
            "boundedNullUserScriptNeedsExactProof",
            "boundedNullUserScriptExactProofBecomesSoleValue",
            "colorUserScriptOwnsSingleValue",
            "colorUserUnprovenRemainsAttached",
            "colorUserMalformedRejected",
        ])
        rows = self.result["scriptTimelineDeclarations"]
        self.assertEqual([row["case"] for row in rows],
                         ["media", "cursor", "renamed", "init", "update", "opaque", "noTimeline"])
        for row in rows:
            self.assertEqual(row["contributors"],
                             ["sceneScript"] if row["case"] == "noTimeline" else ["timeline", "sceneScript"])
            self.assertEqual(row["primary"], "sceneScript")
            self.assertEqual(row["attachments"], [])
            self.assertEqual(row["fallback"], [0.25, 0.75])

    def test_named_user_scalar_proof_is_exact_and_single_writer(self) -> None:
        self.assert_contracts([
            "namedScalarRenamedProofsSingleWriter",
            "namedScalarAbsentProofKeepsUserFallback",
            "namedScalarWrongTargetProofKeepsAttachment",
            "namedScalarPreparedMixedInputSingleWriter",
            "unpreparedMixedInputKeepsUserFallback",
            "unpreparedUnknownSourceKeepsUserFallback",
            "unpreparedVec2KeepsUserFallback", "unpreparedNonFiniteKeepsUserFallback",
            "unpreparedExtraKeyKeepsUserFallback", "unpreparedNamedAnimationKeepsOriginalSources",
        ])

    def test_vfs_and_shader_lexical_boundaries_match_production(self) -> None:
        self.assert_contracts([
            "assetVFSBoundaries",
            "assetDriveLikeNamesRemainRelative",
            "shaderNormalizationMatchesLoader",
            "shaderEscapesRejected",
            "sourceGraphRequired",
            "malformedMetadataSkippedButPreserved",
            "malformedSamplerMetadataRejected",
            "otherShaderDiagnosticsRejected",
        ])

    def test_failures_are_bounded_and_finalizer_codes_are_stable(self) -> None:
        self.assert_contracts(["failureDetailsBounded", "finalizerFailuresStable"])

    def test_cold_material_projection_matches_legacy_collision_and_scope_rules(self) -> None:
        self.assert_contracts([
            "preparedMaterialFirstLayerAndNormalizedPath", "preparedMaterialReportsCollisionCount",
            "preparedMaterialReportsZeroMatches", "preparedMaterialRetainsPathAndInstanceBoundaries",
        ])

    def test_source_material_uses_real_pass_identity_and_shared_projection(self) -> None:
        self.assert_contracts([
            "sourcePaletteFollowsRig", "sourceResolved", "sourceNoEffectIdentity", "sourceSharedTextureProjection",
            "sourceSharedUniformProjection", "sourceStateAuthorshipPreserved",
            "sourceScriptProofCannotBorrowAnotherLayerIdentity",
            "sourceGraphBindingRejected", "sourceIdentityRejected",
            "sourceResolverSlotOverflowRejected",
        ])

    def test_source_lighting_slots_follow_the_scene_and_the_authored_variant(self) -> None:
        self.assert_contracts([
            "sourceLightCombosUseSceneSlotCounts", "sourceLightZeroCountsKeepAmbientRoute",
            "sourceLightDisabledKeepsOrthographicReflection", "sourceLightScopeRequiresAuthoredComboAndOrtho",
        ])

    def test_declared_texture_keys_reach_the_real_template_without_path_aliases(self) -> None:
        self.assert_contracts([
            "declaredUnderscoreReachesTemplate", "declaredRenamedKeyReachesTemplate",
            "declaredBareKeyUnchanged", "undeclaredUnderscoreStaysAsset",
            "declarationIsCaseSensitive", "declaredDotPathStaysAsset",
            "declaredSlashPathStaysAsset", "declaredBackslashStaysPath",
            "declaredInternalRTKeepsVocabulary", "explicitUserKeepsIdentity",
            "explicitSystemKeepsIdentity", "explicitShortcutKeepsIdentity",
            "explicitUnknownStaysUnknown", "explicitMalformedSystemStaysUnknown",
            "emptyAndNullRemainAbsent",
        ])

    def test_declared_framebuffer_binding_shadows_only_execution_candidates(self) -> None:
        cases = {key: value for key, value in self.result.items() if key.startswith("framebufferShadow:")}
        self.assertTrue(cases)
        for key, passed in cases.items():
            with self.subTest(case=key):
                self.assertTrue(passed, key)


if __name__ == "__main__":
    unittest.main()
