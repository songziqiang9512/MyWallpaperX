#!/usr/bin/env python3

"""Keep diagnostic and static graph work out of normal Scene frames."""

from __future__ import annotations

from script.tests.support.source_family import read_source_family
from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"


class SceneRealtimePathPolicyTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_scene_definition_consumers_follow_one_committed_revision(self) -> None:
        schema = (SCENE / "Runtime/Session/SceneDesktopWallpaperLaunchFrameSchema.swift").read_text()
        projection = "\n".join(swift_declaration(schema, f"    {declaration}") for declaration in (
            "var dynamicDefinitionIndex:", "var dynamicDefinitionTargets:", "var dynamicTextFieldsByLayerID:",
            "var sceneScriptRuntimeFieldLayerIDs:", "private var dynamicSchema:", "private struct PreparedDynamicSchema",
        ))
        harness = """
        import Foundation
        final class Topology {
            var authoredDefinitionRevision: UInt64 = 0
            var authoredLayerDefinitions: [SceneDynamicTargetDefinition] = []
        }
        final class Schema {
            var dynamicLayerRuntime = Topology()
            let launchDefinitions: [SceneDynamicTargetDefinition]
            private var preparedDynamicSchema: PreparedDynamicSchema?
            init(_ definitions: [SceneDynamicTargetDefinition]) { launchDefinitions = definitions }
        """ + projection + """
        }
        @main enum Check {
            static func main() {
                let text = SceneDynamicTarget.text(layerID: 2, field: .content)
                let dynamicText = SceneDynamicTarget.text(layerID: 3, field: .pointSize)
                let effect = SceneDynamicTarget.effectVisibility(layerID: 4, effectIndex: 0)
                let particle = SceneDynamicTarget.particle(layerID: 5, field: .alpha)
                let scalar = SceneDynamicTarget.layer(layerID: 6, field: .alpha)
                func definition(_ target: SceneDynamicTarget, _ value: SceneDynamicValue) -> SceneDynamicTargetDefinition {
                    .init(target: target, valueType: value.valueType, authoredValue: value)
                }
                let launch = [definition(text, .string("authored")), definition(scalar, .scalar(0.5)),
                              definition(scalar, .scalar(0.7))]
                let schema = Schema(launch)
                let frozen = schema.dynamicDefinitionIndex
                let resolver = SceneDynamicSnapshotResolver()
                func read(_ index: SceneDynamicSnapshotDefinitionIndex) -> SceneDynamicSnapshotResolution {
                    resolver.resolve(frameIndex: 0, generation: 0, index: index)
                }
                precondition(read(frozen) == resolver.resolve(frameIndex: 0, generation: 0, definitions: launch))
                schema.dynamicLayerRuntime.authoredLayerDefinitions = [
                    definition(dynamicText, .scalar(15)), definition(effect, .bool(false)),
                    definition(particle, .scalar(1)), definition(text, .string("shadowed")),
                    definition(dynamicText, .scalar(44))
                ]
                // Same revision, even if an uncommitted candidate has been planned.
                precondition(schema.dynamicDefinitionTargets == [text, scalar])
                precondition(schema.dynamicTextFieldsByLayerID == [2: [.content]])
                precondition(schema.sceneScriptRuntimeFieldLayerIDs == [2, 6])
                precondition(read(schema.dynamicDefinitionIndex) == read(frozen))
                schema.dynamicLayerRuntime.authoredDefinitionRevision = 1
                let selected = launch + Array(schema.dynamicLayerRuntime.authoredLayerDefinitions.prefix(3))
                precondition(schema.sceneScriptRuntimeFieldLayerIDs == [2, 3, 4, 6])
                precondition(schema.dynamicTextFieldsByLayerID == [2: [.content], 3: [.pointSize]])
                precondition(schema.dynamicDefinitionTargets == [text, scalar, dynamicText, effect, particle])
                precondition(read(schema.dynamicDefinitionIndex) ==
                    resolver.resolve(frameIndex: 0, generation: 0, definitions: selected))
                precondition(!frozen.contains(dynamicText))
                schema.dynamicLayerRuntime.authoredLayerDefinitions = []
                schema.dynamicLayerRuntime.authoredDefinitionRevision = 2
                precondition(schema.dynamicDefinitionTargets == [text, scalar])
                precondition(schema.dynamicTextFieldsByLayerID == [2: [.content]])
                precondition(schema.sceneScriptRuntimeFieldLayerIDs == [2, 6])
                precondition(read(schema.dynamicDefinitionIndex) == read(frozen))
            }
        }
        """
        with tempfile.TemporaryDirectory(prefix="mwx-committed-scene-schema-") as directory:
            path = Path(directory)
            source = path / "Harness.swift"
            source.write_text(harness)
            snapshot = SCENE / "Systems/Properties/SceneDynamicSnapshot.swift"
            binary = path / "schema"
            compiled = subprocess.run([
                "swiftc", "-parse-as-library", str(snapshot),
                str(snapshot.with_stem("SceneDynamicSnapshot+Camera")), str(source), "-o", str(binary)
            ], text=True, capture_output=True, timeout=60)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            completed = subprocess.run([str(binary)], text=True, capture_output=True, timeout=10)
            self.assertEqual(completed.returncode, 0, completed.stderr)

    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_prepared_topology_values_and_membership_follow_only_revision(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-topology-projection-") as directory:
            root = Path(directory)
            binary = root / "projection"
            compiled = subprocess.run([
                "xcrun", "swiftc", "-parse-as-library",
                str(SCENE / "Rendering/Composition/SceneDynamicLayerRenderTopologyCache.swift"),
                str(ROOT / "script/tests/fixtures/scene/SceneDynamicTopologyProjectionHarness.swift"),
                "-module-cache-path", str(root / "modules"), "-o", str(binary),
            ], capture_output=True, text=True, timeout=60)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            completed = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
            self.assertEqual(json.loads(completed.stdout), {
                "sameRevisionKeepsPreparedMembership": True,
                "sameRevisionKeepsPreparedBirthValues": True,
                "newRevisionRebuildsMembership": True,
                "unchangedAuthoredTopologyCachesTheAbsenceAndCanReset": True,
            })

    def test_static_graph_work_is_reused_for_stable_generations(self) -> None:
        state = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneGraphExecutionState.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("let reusesStaticPlan = !reparsed && !allocationChanged", state)
        self.assertIn("operations = cachedOperations", state)
        self.assertIn("historyClosure = previous.historyClosureIdentities", state)

    # Preparation-order behavior is exercised by test_scene_dependency_render_plan;
    # the removed helper-count assertion only pinned the former two-walk preflight.

    def test_full_graph_observations_are_explicitly_opt_in(self) -> None:
        completion = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator+Completion.swift"
        ).read_text(encoding="utf-8")
        guard = completion.index("guard capturesExecutionObservations else")
        builder = completion.index("SceneResolvedMaterialGraphObservationBuilder.make")
        self.assertLess(guard, builder)

    def test_product_launch_only_enables_observations_for_debug_evidence(self) -> None:
        launch = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift"
        ).read_text(encoding="utf-8")
        self.assertGreaterEqual(
            launch.count(
                "capturesExecutionObservations: Self.usesExecutionObservationCapture"
            ),
            2,
        )
        host = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
        ).read_text(encoding="utf-8")
        # Observations stay strictly opt-in for the debug evidence window; the
        # performance-only opt-out may only narrow that, never widen it, and
        # non-DEBUG builds must still resolve to false.
        definition = host.index(
            "static var usesExecutionObservationCapture: Bool"
        )
        body = host[definition : host.index("\n    }", definition)]
        self.assertIn("usesDebugEvidenceWindow", body)
        self.assertIn("--mwx-debug-scene-no-execution-observations", body)
        self.assertIn("false", body)

    def test_dynamic_frame_schema_is_prepared_at_launch(self) -> None:
        launch = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift"
        ).read_text(encoding="utf-8")
        frame_driver = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift"
        ).read_text(encoding="utf-8")
        frame_schema = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchFrameSchema.swift"
        ).read_text(encoding="utf-8")
        launch_context = (
            SCENE / "Runtime/Session/SceneDesktopWallpaperLaunchContext.swift"
        ).read_text(encoding="utf-8")
        self.assertIn(
            "self.sceneScriptStatefulTargets = Set(",
            frame_schema,
        )
        self.assertIn("SceneDesktopWallpaperLaunchFrameSchema(", launch)
        self.assertIn("frameSchema: frameSchema,", launch)
        # Launch owns the prepared schema; its context forwards its index.
        self.assertIn("frameSchema.dynamicDefinitionIndex", launch_context)
        self.assertIn(
            "let definitionIndex = launchContext.dynamicDefinitionIndex",
            frame_driver,
        )
        self.assertIn(
            "index: definitionIndex",
            frame_driver,
        )
        self.assertIn("authoredDefinitionRevision", frame_schema)
        self.assertIn(
            "SceneDynamicSnapshotResolver.prepare(",
            frame_schema,
        )
        self.assertIn(
            "previousValues(for: launchContext.sceneScriptStatefulTargets",
            frame_driver,
        )
        self.assertNotIn(
            "SceneDynamicDefinitionMerger.merge(",
            frame_driver,
        )
        self.assertNotIn("SceneDynamicSnapshotResolver.prepare(", frame_driver)

    def test_system_provider_demand_order_is_prepared(self) -> None:
        bindings = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneBaseMaterialProviderBindingProgram.swift"
        ).read_text(encoding="utf-8")
        texture_frame = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer+TextureFrame.swift"
        ).read_text(encoding="utf-8")
        bridge = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialRuntimeBridge.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("let orderedSystemProviderDemands:", bindings)
        self.assertIn(
            "baseMaterialProviderBindings.orderedSystemProviderDemands",
            texture_frame,
        )
        self.assertIn("private let orderedSystemProviderDemands:", bridge)
        self.assertIn(
            "for identity in orderedSystemProviderDemands",
            bridge,
        )
        self.assertEqual(
            bridge.count("systemProviderDemands.sorted(by:"),
            1,
        )

    def test_scene_script_inputs_use_program_owned_typed_lanes(self) -> None:
        frame_driver = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift"
        ).read_text(encoding="utf-8")
        snapshot = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneDynamicSnapshot.swift"
        ).read_text(encoding="utf-8")
        self.assertEqual(frame_driver.count(".typedValues("), 3)
        self.assertIn("propertyVectorScriptProgram.inputTargets", frame_driver)
        self.assertIn("sceneScriptStringProgram.inputTargets", frame_driver)
        self.assertIn("sceneScriptScalarProgram.inputTargets", frame_driver)
        self.assertIn("nonisolated func typedValues", snapshot)
        self.assertNotIn(
            "propertyVectorScriptProgram.bindings.reduce",
            frame_driver,
        )
        self.assertNotIn("sceneScriptStringProgram.bindings\n            .reduce", frame_driver)
        self.assertNotIn("sceneScriptScalarProgram.bindings.reduce", frame_driver)

    def test_frame_visibility_reuses_prepared_layer_index(self) -> None:
        visibility = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneLayerVisibility.swift"
        ).read_text(encoding="utf-8")
        renderer = read_source_family(ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer.swift")
        preflight = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneResolvedMaterialFramePreflight.swift"
        ).read_text(encoding="utf-8")
        self.assertIn(
            "layersByID: [Int: SceneRenderDescriptor.Layer]",
            visibility,
        )
        self.assertIn("layersByID: frameLayersByID", renderer)
        # The preflight consumes the renderer's resolved visibility set; the
        # duplicate per-frame walk must not reappear here (E1-②).
        self.assertIn("frameVisibleLayerIDs: Set<Int>,", preflight)
        self.assertNotIn("SceneLayerVisibility.visibleLayerIDs", preflight)
        self.assertIn(
            "frameProjection.dynamicLayerIDs.contains(layer.id)",
            renderer,
        )
        self.assertIn("frameProjection.lightLayerIDs", renderer)

    def test_normal_product_frames_skip_execution_diagnostics(self) -> None:
        coordinator = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator.swift"
        ).read_text(encoding="utf-8")
        lifecycle = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator+Lifecycle.swift"
        ).read_text(encoding="utf-8")
        executor = read_source_family(
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialGraphExecutor.swift"
        )
        self.assertIn(
            "capturesExecutionDiagnostics: capturesExecutionObservations",
            coordinator,
        )
        self.assertIn("guard capturesExecutionObservations else { return }", lifecycle)
        self.assertIn("if capturesExecutionObservations {", lifecycle)
        self.assertIn("if capturesExecutionDiagnostics {", executor)
        self.assertGreaterEqual(
            executor.count("guard capturesExecutionDiagnostics else { return }"),
            2,
        )

    def test_unique_output_owner_has_no_unowned_clear_present_bypass(self) -> None:
        renderer_files = list((SCENE / "Rendering/Frame").glob("SceneMetalRenderer*.swift"))
        source = "\n".join(path.read_text(encoding="utf-8") for path in renderer_files)
        self.assertNotIn("renderClearPass", source)
        self.assertEqual(source.count("commandBuffer.present(drawable)"), 1)


    def test_runtime_model_has_no_parallel_placeholder_framework(self) -> None:
        source = (ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift").read_text(
            encoding="utf-8"
        )
        for placeholder in (
            "ScenePlaybackController",
            "SceneRenderer",
            "SceneInputModel",
            "SceneTimelineModel",
            "SceneShaderModel",
        ):
            self.assertNotIn(placeholder, source)


if __name__ == "__main__":
    unittest.main()
