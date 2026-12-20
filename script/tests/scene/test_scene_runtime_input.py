#!/usr/bin/env python3

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SOURCE_SET_SCRIPT_ROOT = Path(__file__).resolve().parents[2]
if str(SOURCE_SET_SCRIPT_ROOT) not in sys.path:
    sys.path.insert(0, str(SOURCE_SET_SCRIPT_ROOT))

from script.scene.scene_swift_source_sets import scene_swift_sources_by_basename


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES = scene_swift_sources_by_basename(
    "shader_contract_resource_resolution"
)
RUNTIME_INPUT_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeInput.swift"
PREPARED_GEOMETRY_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor+Layer.swift"
RUNTIME_MODEL_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift"
DEBUG_RUNNER_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner.swift"
ASSET_CATALOG_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Assets/SceneAssetCatalog.swift"
SHADER_CONTRACT_SOURCE = SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
    "SceneShaderContract.swift"
]
SHADER_LEGACY_ANNOTATION_SOURCE = SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
    "SceneShaderLegacyAnnotationJSON.swift"
]
SHADER_CONTRACT_LOADER_SOURCE = SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
    "SceneShaderContractLoader.swift"
]
SHADER_CONTRACT_GRAPH_LOADER_SOURCE = (
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
        "SceneShaderContractLoader+SourceGraph.swift"
    ]
)
SWIFT_SOURCES = [
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["ScenePlaybackSource.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneResourceIdentity.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["ScenePkgReader.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneResourceView+Backing.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneBuiltinShaderIdentity.swift"],
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneScriptDynamicProviderHostContract.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyBindings.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneDynamicSnapshot.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePuppetAnimationPropertyTarget.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePropertyBindingProgram.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePropertyBindingCompiler+TargetMapping.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePropertyBindingProgramValidator.swift",
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneJSONValue.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
        "SceneShaderSourceGraph.swift"
    ],
    SHADER_LEGACY_ANNOTATION_SOURCE,
    SHADER_CONTRACT_SOURCE,
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneResourceIndex.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES["SceneResourceView.swift"],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
        "SceneShaderSourceResolver.swift"
    ],
    SHADER_CONTRACT_RESOURCE_RESOLUTION_SOURCES[
        "SceneShaderSourceGraphBuilder.swift"
    ],
    SHADER_CONTRACT_LOADER_SOURCE,
    SHADER_CONTRACT_GRAPH_LOADER_SOURCE,
    RUNTIME_INPUT_SOURCE,
]

HARNESS = r'''
import Foundation

struct SceneRenderDescriptor: Codable, Equatable {
    struct Camera: Codable, Equatable { var default2DInputLayerID: Int? }
    struct Effect: Codable, Equatable { let visible: Bool? }
    struct Layer: Codable, Equatable {
        let id: Int
        let effects: [Effect]
        var sizeWH: [Float]? = nil
    }
    let entryPath: String
    var layers: [Layer] = []
    var camera = Camera()
}

struct SceneAuthoredEffectRenderPlan: Codable, Equatable {
    let layerID: Int
}

enum SceneAuthoredEffectRenderPlanner {
    nonisolated(unsafe) static var receivedStartupInactiveTargets: Set<
        SceneDynamicTarget
    > = []

    static func plans(
        for descriptor: SceneRenderDescriptor,
        startupInactiveEffectVisibilityTargets: Set<SceneDynamicTarget> = [],
        shaderContracts: [SceneShaderContract] = []
    ) -> [SceneAuthoredEffectRenderPlan] {
        receivedStartupInactiveTargets = startupInactiveEffectVisibilityTargets
        return [SceneAuthoredEffectRenderPlan(layerID: descriptor.entryPath.count)]
    }
}

enum SceneDirectBoolEffectVisibilityRouteAdmission {
    // Stands in for the real structural route admission: candidates on the
    // sentinel layer (999) model a structurally inadmissible layer the real
    // filter rejects. If SceneRuntimeInput ever stops filtering before the
    // planner, the sentinel survives into the recorded planner arguments
    // and the harness assertions fail.
    nonisolated(unsafe) static var structurallyRejectedLayerID = 999
    nonisolated(unsafe) static var receivedLayerTargets: Set<SceneDynamicTarget> = []

    static func startupInactiveTargets(
        in descriptor: SceneRenderDescriptor,
        candidates: Set<SceneDynamicTarget>,
        dynamicLayerVisibilityOwnerTargets: Set<SceneDynamicTarget> = [],
        scriptOwnedCandidates: Set<SceneDynamicTarget> = []
    ) -> Set<SceneDynamicTarget> {
        _ = descriptor
        receivedLayerTargets = dynamicLayerVisibilityOwnerTargets
        func admissible(_ target: SceneDynamicTarget) -> Bool {
            guard case let .effectVisibility(layerID, _) = target else {
                return true
            }
            return layerID != structurallyRejectedLayerID
        }
        return Set(candidates.filter(admissible))
            .union(scriptOwnedCandidates.filter(admissible))
    }
}

// Camera admission is exercised by test_scene_default_2d_camera_inputs. This
// leaf makes the RuntimeInput delegation observable without another camera IR.
enum SceneDefault2DCameraInputProfile {
    nonisolated(unsafe) static var receivedEntryPath: String?
    nonisolated(unsafe) static var receivedTimelineTargets: Set<SceneDynamicTarget> = []
    static func definitions(descriptor: SceneRenderDescriptor,
                            timelineTargets: Set<SceneDynamicTarget>) -> [SceneDynamicTargetDefinition] {
        receivedEntryPath = descriptor.entryPath
        receivedTimelineTargets = timelineTargets
        return [.init(target: .camera(.zoom), valueType: .scalar, authoredValue: .scalar(2))]
    }
}

@main
enum Harness {
    static func main() throws {
        let target = SceneDynamicTarget.layer(layerID: 42, field: .alpha)
        let layerVisibilityTarget = SceneDynamicTarget.layer(layerID: 42, field: .visibility)
        let visibilityTarget = SceneDynamicTarget.effectVisibility(
            layerID: 42,
            effectIndex: 0
        )
        // A distinct script-owned target proves the planner receives the
        // un-unioned user-property set: if the union leaked into the planner
        // argument, the recorded startup-inactive argument would contain both.
        let scriptOwnedVisibilityTarget = SceneDynamicTarget.effectVisibility(
            layerID: 7,
            effectIndex: 0
        )
        // Structurally inadmissible sentinel targets (layer 999): the route
        // admission must drop them before the planner sees either set.
        let sentinelUserTarget = SceneDynamicTarget.effectVisibility(
            layerID: 999,
            effectIndex: 0
        )
        let sentinelScriptTarget = SceneDynamicTarget.effectVisibility(
            layerID: 999,
            effectIndex: 1
        )
        let path = SceneUserPropertyPath(components: [
            .key("objects"), .index(0), .key("alpha"),
        ])
        let program = ScenePropertyBindingProgram(
            definitions: [
                .init(target: layerVisibilityTarget, valueType: .bool, authoredValue: .bool(false)),
                .init(target: target, valueType: .scalar, authoredValue: .scalar(0.25)),
                .init(
                    target: visibilityTarget,
                    valueType: .bool,
                    authoredValue: .bool(false)
                ),
                .init(
                    target: sentinelUserTarget,
                    valueType: .bool,
                    authoredValue: .bool(false)
                ),
            ],
            instructions: [
                .init(propertyKey: "layerVisible", path: path, target: layerVisibilityTarget, valueType: .bool),
                .init(propertyKey: "opacity", path: path, target: target, valueType: .scalar),
                .init(
                    propertyKey: "visible",
                    path: path,
                    target: visibilityTarget,
                    valueType: .bool
                ),
                .init(
                    propertyKey: "visible_sentinel",
                    path: path,
                    target: sentinelUserTarget,
                    valueType: .bool
                ),
            ]
        )
        let effectiveValues: [String: SceneUserPropertyValue] = [
            "label": .string("demo"),
            "opacity": .number(0.75),
            "visible": .bool(true),
        ]
        let shaderContracts = try SceneShaderContractLoader().load(
            shaderReferences: ["genericimage2"],
            rootURL: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        )
        let input = SceneRuntimeInput(
            renderDescriptor: .init(entryPath: "scene.json"),
            propertyBindingProgram: program,
            effectivePropertyValues: effectiveValues,
            shaderContracts: shaderContracts,
            scriptOwnedEffectVisibilityTargets: [
                scriptOwnedVisibilityTarget, sentinelScriptTarget,
            ]
        )
        let cameraTimelineTargets: Set<SceneDynamicTarget> = [.camera(.origin)]
        let cameraDefinitions = input.default2DCameraDefinitions(timelineTargets: cameraTimelineTargets)
        var payload: [String: Any] = [
            "cameraDelegation": cameraDefinitions == [
                .init(target: .camera(.zoom), valueType: .scalar, authoredValue: .scalar(2))]
                && SceneDefault2DCameraInputProfile.receivedEntryPath == "scene.json"
                && SceneDefault2DCameraInputProfile.receivedTimelineTargets == cameraTimelineTargets,
            "layerVisibilityCandidatesForwarded": SceneDirectBoolEffectVisibilityRouteAdmission.receivedLayerTargets == [layerVisibilityTarget],
            "entryPath": input.renderDescriptor.entryPath,
            "authoredPlanCount": input.authoredEffectRenderPlans.count,
            "programRetained": input.propertyBindingProgram == program,
            "directVisibilityTargetRetained":
                input.directBoolEffectVisibilityTargets
                    == [visibilityTarget, sentinelUserTarget],
            "startupVisibilityTargetRetained":
                input.startupInactiveEffectVisibilityTargets
                    == [
                        visibilityTarget, sentinelUserTarget,
                        scriptOwnedVisibilityTarget, sentinelScriptTarget,
                    ],
            "plannerReceivesUnifiedStartupTargets":
                SceneAuthoredEffectRenderPlanner.receivedStartupInactiveTargets
                    == [visibilityTarget, scriptOwnedVisibilityTarget],
            "valuesRetained": input.effectivePropertyValues == effectiveValues,
            "contractsRetained": input.shaderContracts == shaderContracts,
            "hostBuiltinContract": shaderContracts.count == 1
                && shaderContracts[0].sourceKind == .hostBuiltin
                && shaderContracts[0].stages.isEmpty
                && shaderContracts[0].diagnostics.isEmpty,
        ]
        let d = SceneRenderDescriptor(entryPath: "scene.json", layers: [
            .init(id: 81, effects: [.init(visible: false), .init(visible: true)]),
            .init(id: 82, effects: [.init(visible: nil)], sizeWH: [12, 6])
        ])
        let accessible = SceneRuntimeInput(renderDescriptor: d, propertyBindingProgram: program, effectivePropertyValues: [:], shaderContracts: [], hasScriptLayerAccess: true)
        let plain = SceneRuntimeInput(renderDescriptor: d, propertyBindingProgram: program, effectivePropertyValues: [:], shaderContracts: [])
        let dormant = SceneDynamicTarget.effectVisibility(layerID: 81, effectIndex: 0)
        let active = SceneDynamicTarget.effectVisibility(layerID: 81, effectIndex: 1)
        let inherited = SceneDynamicTarget.effectVisibility(layerID: 82, effectIndex: 0)
        let initial = SceneDynamicSnapshotResolver().resolve(frameIndex: 0, generation: 1, definitions: accessible.scriptEffectVisibilityDefinitions).snapshot
        let toggled = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 2, definitions: accessible.scriptEffectVisibilityDefinitions, sceneScriptValues: [dormant: .bool(true), active: .bool(false)]).snapshot
        payload["crossLayerTargets"] = accessible.scriptOwnedEffectVisibilityTargets == [dormant, active, inherited]
        payload["authorSeeds"] = initial[dormant]?.value == .bool(false) && initial[active]?.value == .bool(true) && initial[inherited]?.value == .bool(true)
        payload["toggleValues"] = toggled[dormant]?.value == .bool(true) && toggled[active]?.value == .bool(false)
        payload["plainNoScriptTargets"] = plain.scriptOwnedEffectVisibilityTargets.isEmpty && plain.scriptEffectVisibilityDefinitions.isEmpty
        let emptyPrepared = input.applyingPreparedImageGeometry([42: [80, 40]])
        payload["emptyGeometryDoesNotCreateLayers"] = input.renderDescriptor.layers.isEmpty
            && emptyPrepared.renderDescriptor == input.renderDescriptor
        let geometryInput = SceneRuntimeInput(
            renderDescriptor: d, propertyBindingProgram: program,
            effectivePropertyValues: effectiveValues, shaderContracts: shaderContracts,
            scriptOwnedEffectVisibilityTargets: input.scriptOwnedEffectVisibilityTargets
        )
        let unchanged = geometryInput.applyingPreparedImageGeometry([:])
        let prepared = geometryInput.applyingPreparedImageGeometry([81: [80, 40], 999: [1, 1]])
        payload["emptyGeometryMapPreservesDescriptor"] = unchanged.renderDescriptor == d
        payload["preparedGeometrySize"] = prepared.renderDescriptor.layers[0].sizeWH ?? []
        payload["unmatchedGeometrySize"] = prepared.renderDescriptor.layers[1].sizeWH ?? []
        payload["preparedGeometryLeavesOriginal"] = geometryInput.renderDescriptor == d
            && d.layers[0].sizeWH == nil && d.layers[1].sizeWH == [12, 6]
        payload["preparedGeometryRetainsContract"] = prepared.renderDescriptor.entryPath == d.entryPath
            && prepared.renderDescriptor.layers.map(\.id) == d.layers.map(\.id)
            && prepared.renderDescriptor.layers.map(\.effects) == d.layers.map(\.effects)
            && prepared.propertyBindingProgram == geometryInput.propertyBindingProgram
            && prepared.effectivePropertyValues == geometryInput.effectivePropertyValues
            && prepared.shaderContracts == geometryInput.shaderContracts
            && prepared.directBoolEffectVisibilityTargets == geometryInput.directBoolEffectVisibilityTargets
            && prepared.scriptOwnedEffectVisibilityTargets == geometryInput.scriptOwnedEffectVisibilityTargets
            && prepared.startupInactiveEffectVisibilityTargets == geometryInput.startupInactiveEffectVisibilityTargets
        let withPath = SceneRenderDescriptor(entryPath: "camera.json", camera: .init(default2DInputLayerID: 7))
        func pathZoom(authored: Double, range: ClosedRange<Double>?) -> Float? {
            let zoomTarget = SceneDynamicTarget.camera(.zoom)
            let slider = ScenePropertyBindingProgram(definitions: [
                .init(target: zoomTarget, valueType: .scalar, authoredValue: .scalar(authored),
                      userPropertyNumericRange: range)
            ], instructions: [.init(propertyKey: "lens", path: path, target: zoomTarget, valueType: .scalar)])
            return SceneRuntimeInput(renderDescriptor: withPath, propertyBindingProgram: slider,
                effectivePropertyValues: [:], shaderContracts: []).automaticMipPathZoomUpperBound
        }
        let staticPath = SceneRuntimeInput(renderDescriptor: withPath, propertyBindingProgram: program,
            effectivePropertyValues: [:], shaderContracts: [])
        payload["boundedCameraTextureZoom"] = input.automaticMipPathZoomUpperBound == 1
            && staticPath.automaticMipPathZoomUpperBound == 2
            && pathZoom(authored: 0.73, range: 0.73...0.99) == 1
            && pathZoom(authored: 1, range: 0.73...3) == 3
            && pathZoom(authored: 4, range: 0.73...3) == 4
            && pathZoom(authored: 2, range: nil) == nil
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
'''


class SceneRuntimeInputTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("swiftc") is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-runtime-input-"
        )
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        from script.tests.scene.test_scene_property_live_routing import method_body

        # Keep the lightweight descriptor carrier, but compile its actual
        # prepared-geometry method so this seam cannot silently become identity.
        geometry = method_body(
            PREPARED_GEOMETRY_SOURCE.read_text(encoding="utf-8"),
            "func applyingPreparedImageGeometry(",
        )
        harness.write_text(
            HARNESS + "\nextension SceneRenderDescriptor {\n" + geometry + "\n}\n",
            encoding="utf-8",
        )
        binary = directory / "scene-runtime-input"
        compilation = subprocess.run(
            ["swiftc", *map(str, SWIFT_SOURCES), str(harness), "-o", str(binary)],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary), str(directory)], check=True, capture_output=True, text=True
        )
        cls.result = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_cross_layer_effect_candidates_keep_authored_seeds(self):
        for key in ["crossLayerTargets", "authorSeeds", "toggleValues", "plainNoScriptTargets"]:
            self.assertTrue(self.result[key], key)

    def test_empty_prepared_geometry_does_not_create_or_change_layers(self) -> None:
        self.assertTrue(self.result["emptyGeometryDoesNotCreateLayers"])
        self.assertTrue(self.result["emptyGeometryMapPreservesDescriptor"])

    def test_prepared_geometry_updates_matching_layer_and_retains_contract(self) -> None:
        self.assertEqual(self.result["preparedGeometrySize"], [80, 40])
        self.assertEqual(self.result["unmatchedGeometrySize"], [12, 6])
        self.assertTrue(self.result["preparedGeometryLeavesOriginal"])
        self.assertTrue(self.result["preparedGeometryRetainsContract"])

    def test_camera_texture_zoom_includes_slider_bound_authored_value_and_hidden_identity(self):
        self.assertTrue(self.result["boundedCameraTextureZoom"])

    def test_runtime_input_retains_complete_in_memory_contract(self) -> None:
        self.assertTrue(self.result["cameraDelegation"])
        self.assertEqual(self.result["entryPath"], "scene.json")
        self.assertEqual(self.result["authoredPlanCount"], 1)
        self.assertTrue(self.result["programRetained"])
        self.assertTrue(self.result["directVisibilityTargetRetained"])
        self.assertTrue(self.result["startupVisibilityTargetRetained"])
        self.assertTrue(self.result["plannerReceivesUnifiedStartupTargets"])
        self.assertTrue(self.result["layerVisibilityCandidatesForwarded"])
        self.assertTrue(self.result["valuesRetained"])
        self.assertTrue(self.result["contractsRetained"])
        self.assertTrue(self.result["hostBuiltinContract"])

    def test_builder_compiles_runtime_input_without_file_round_trip(self) -> None:
        source = RUNTIME_MODEL_SOURCE.read_text(encoding="utf-8")
        self.assertIn("let runtimeInput: SceneRuntimeInput", source)
        self.assertIn("runtimeInput: runtimeInput", source)
        self.assertIn("sceneDocument.userPropertyResolution.bindingReport", source)
        self.assertIn("shaderContracts: assetCatalog.shaderContracts", source)
        self.assertIn(
            "sourceFacts.sceneDocumentLoadErrorDescription",
            source,
        )
        # Service source/lease selection executes in test_scene_source_admission;
        # this seam keeps the selected root and source intact into model preparation.
        self.assertRegex(source, r"SceneRuntimeSourceFactsBuilder\(\)\.build\(\s*rootURL: rootURL,\s*source: source,")
        self.assertNotIn("SceneDiagnosticsBuilder", source)
        self.assertNotIn("let diagnostics: SceneDiagnosticsReport", source)
        self.assertNotIn("SceneInterpretation", source)
        # D1 seed authority wiring: the producer projection must receive the
        # load-prepared descriptor so effect-visibility snapshot seeds read
        # the prepared state, not the binding seed.
        self.assertIn("preparedDescriptor: runtimeDescriptor", source)

    def test_legacy_files_are_not_part_of_the_swift_playback_contract(self) -> None:
        source = "\n".join(
            path.read_text(encoding="utf-8") for path in SCENE_ROOT.rglob("*.swift")
        )
        debug_runner = DEBUG_RUNNER_SOURCE.read_text(encoding="utf-8")
        self.assertNotIn("SceneInterpretationFile", source)
        self.assertNotIn(".mywallpaperx-scene-interpretation.json", source)
        self.assertNotIn(".mywallpaperx-scene-preview-log.txt", source)
        self.assertIn("--mwx-debug-scene-evidence-dir", debug_runner)
        self.assertIn("scene-runtime-evidence.json", debug_runner)

    def test_asset_catalog_generates_contracts_from_material_shaders(self) -> None:
        source = ASSET_CATALOG_SOURCE.read_text(encoding="utf-8")
        self.assertIn("let shaderContracts: [SceneShaderContract]", source)
        self.assertIn("SceneShaderContractLoader().load(", source)
        self.assertIn("shaderReferences: shaderReferences", source)
        self.assertIn("resourceView: resourceView", source)
        self.assertNotIn("shaderReferences.flatMap", source)
        self.assertNotIn("shaderRootURL", source)


if __name__ == "__main__":
    unittest.main()
