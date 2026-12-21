#!/usr/bin/env python3

"""Frame-driver routing assertions for generic media and cursor VM owners."""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
RUNTIME = SCENE / "Runtime"
SCRIPT = RUNTIME / "SceneScript"
RENDERING = SCENE / "Rendering"

HOST_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
FRAME_DRIVER_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift"
FRAME_DRIVER_LIFECYCLE_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriverLifecycle.swift"
)
SURFACE_TEARDOWN_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceTeardown.swift"
)
POINTER_EVENTS_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+PointerEvents.swift"
VIEW_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalView.swift"
CURSOR_INTERACTION_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalView+SceneScriptCursorInteraction.swift"
)
SCALAR_RUNTIME_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptScalarRuntime.swift"
CURSOR_PROGRAM_SOURCES = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptCursorProgram.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptCursorProgram+Construction.swift",
)
CURSOR_HIT_ADMISSION_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptCursorHitAdmission.swift"
MEDIA_EVENT_BRIDGE_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptMediaEventBridge.swift"
MEDIA_FRAME_COORDINATOR_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptMediaFrameCoordinator.swift"
PROGRAM_FRAME_LEDGER_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptProgramFrameLedger.swift"
PROPERTY_INPUT_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptPropertyInput.swift"
OWNER_EFFECTS_VALIDATION_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptOwnerEffectsRuntimeValidation.swift"
)
LAUNCH_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift"
LAUNCH_SCHEMA_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchFrameSchema.swift"
STARTUP_REPORT_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchContext+StartupReport.swift"
)
MODEL_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift"
CANDIDATE_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptQuickJSProgramCandidate.swift"
ROUTE_CANDIDATE_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptVectorMediaRouteCandidate.swift"
FALLBACK_CATALOG_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptFallbackCatalog.swift"
VECTOR_PROGRAM_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptVectorProgram.swift"
LAYER_HANDLE_SOURCE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptLayerHandleBridge.swift"
LAYER_RUNTIME_DESCRIPTOR_SOURCE = (
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptLayerRuntimeDescriptorBridge.swift"
)


def swift_body(source: str, signature: str) -> str:
    signature_start = source.index(signature)
    body_start = source.index("{", signature_start)
    depth = 0
    for position in range(body_start, len(source)):
        character = source[position]
        if character == "{":
            depth += 1
        elif character == "}":
            depth -= 1
            if depth == 0:
                return source[body_start + 1:position]
    raise AssertionError(f"unterminated Swift body: {signature}")


# Host all-surface rollback source checks retired with D10.
# Actual presentation/VM behavior: test_scene_frame_presentation_integration.
# GPU source ownership: test_scene_surface_submission and the FIFO harness below.
class SceneFrameVMRoutingTests(unittest.TestCase):
    def test_user_property_revision_ack_is_shared_and_restored_with_frame_state(self) -> None:
        property_input = PROPERTY_INPUT_SOURCE.read_text(encoding="utf-8")
        bridge = MEDIA_EVENT_BRIDGE_SOURCE.read_text(encoding="utf-8")
        frame = FRAME_DRIVER_SOURCE.read_text(encoding="utf-8")
        self.assertIn("struct SceneScriptAppliedUserPropertyState", property_input)
        self.assertIn("revisionsByTarget", property_input)
        self.assertIn("revisionsByTarget[target] == revision", property_input)
        self.assertIn("func changedJSON(", property_input)
        self.assertIn("mutating func record(", property_input)
        self.assertIn("let appliedUserProperties: SceneScriptAppliedUserPropertyState", bridge)
        ledger = PROGRAM_FRAME_LEDGER_SOURCE.read_text(encoding="utf-8")
        # The applied-property state lives in the shared frame ledger; the
        # restore assignment is asserted there once instead of per family.
        self.assertIn("appliedUserProperties = state.appliedUserProperties", ledger)
        for source_path in (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptVectorProgram.swift",
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptScalarProgram.swift",
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptStringProgram.swift",
        ):
            source = source_path.read_text(encoding="utf-8")
            self.assertIn("appliedUserProperties.changedJSON(", source)
            self.assertIn("appliedUserProperties.record(", source)
            self.assertIn("frameLedger", source)
            self.assertNotIn("changedUserPropertiesJSON(\n                previous:", source)
        render = swift_body(frame, "private func renderFrame()")
        self.assertIn("propertyRevision: launchContext.liveState.revision", render)

    def test_media_route_rebuilds_to_a_fresh_fixed_point_and_keeps_authored_fallbacks(
        self,
    ) -> None:
        launch = LAUNCH_SOURCE.read_text(encoding="utf-8")
        launch_schema = LAUNCH_SCHEMA_SOURCE.read_text(encoding="utf-8")
        startup_report = STARTUP_REPORT_SOURCE.read_text(encoding="utf-8")
        frame = FRAME_DRIVER_SOURCE.read_text(encoding="utf-8")
        model = MODEL_SOURCE.read_text(encoding="utf-8")
        candidate = CANDIDATE_SOURCE.read_text(encoding="utf-8")
        route = ROUTE_CANDIDATE_SOURCE.read_text(encoding="utf-8")
        fallback = FALLBACK_CATALOG_SOURCE.read_text(encoding="utf-8")
        media_bridge = MEDIA_EVENT_BRIDGE_SOURCE.read_text(encoding="utf-8")

        self.assertIn(
            'static let environmentKey = "MWX_SCENE_SCRIPT_VECTOR_MEDIA_ROUTE"',
            media_bridge,
        )
        self.assertIn('case genericOnly = "generic-only"', media_bridge)
        self.assertIn('case disableGeneric = "disable-generic"', media_bridge)
        self.assertIn("guard let rawValue else { return .genericOnly }", media_bridge)
        self.assertNotIn('case observeOnly = "observe-only"', media_bridge)
        self.assertIn("targets.subtracting(mediaOwnerTargets)", media_bridge)

        self.assertIn("while let candidate = programs", route)
        self.assertIn("mediaTargets.formUnion(", route)
        self.assertIn("candidate.vectorProgram.mediaOwnerTargets", route)
        self.assertIn("initialPassTargets, mediaOwnerTargets: mediaTargets", route)
        self.assertIn("route.excludedVectorOwnerTargets(", route)
        self.assertIn("nextExcluded.isSuperset(of: excludedVectorTargets)", route)
        discard = route.index("programs = nil")
        cancellation = route.index("try cancellationCheck()")
        rebuild = route.index(
            "programs = try builder(admitted, excludedVectorTargets)", discard
        )
        self.assertLess(discard, cancellation)
        self.assertLess(cancellation, rebuild)
        self.assertIn("SceneScriptVectorMediaRouteCandidate.compile(", launch)
        self.assertIn("let committedPrograms = routedPrograms.programs", launch)
        self.assertIn("routedPrograms.mediaOwnerTargets", launch)
        self.assertIn("model.propertyVectorProjection.excludingTargets(", launch)
        self.assertEqual(launch.count("SceneScriptVectorMediaRouteState.resolve("), 1)

        for failure_family in (
            "constructionReport.vectorFailures.keys",
            "constructionReport.scalarFailures.keys",
            "constructionReport.stringFailures.keys",
        ):
            self.assertIn(failure_family, fallback)
        self.assertIn(".union(routeDisabledTargets)", fallback)
        self.assertIn("vectorProjection.uniqueCandidates.map(\\.definition)", fallback)
        self.assertIn("SceneScriptScalarProgram.projectedDefinitions(", fallback)
        self.assertIn("SceneScriptStringProgram.projectedDefinitions(", fallback)
        # Fallback target/value behavior is exercised by test_scene_vector_media_events.
        self.assertIn("SceneScriptFallbackCatalog(", launch)
        self.assertIn(
            "sceneScriptFallbackDefinitions: sceneScriptFallbackDefinitions",
            launch,
        )
        self.assertIn("+ sceneScriptFallbackDefinitions", launch_schema)
        # Launch-frozen catalog token: the schema verifies once at launch that
        # the runtime descriptor matches the domain-configured catalog and
        # freezes the token; the frame driver must pass it per snapshot.
        self.assertIn("sceneScriptLayerCatalogToken", launch_schema)
        self.assertIn(
            "SceneScriptQuickJSDomain\n"
            "                .catalogSignature(for: runtimeInput.renderDescriptor)",
            launch_schema,
        )
        self.assertIn("catalogToken: launchContext.frameSchema", frame)
        self.assertIn("fallbackCatalog.targets.isDisjoint(", launch)
        self.assertIn("activeBindings=", startup_report)
        self.assertIn("mediaThumbnailTargets.count", startup_report)
        self.assertIn("mediaOwnerTargets.intersection", startup_report)
        self.assertNotIn("MWX_SCENE_SCRIPT_VECTOR_MEDIA_ROUTE", frame)
        self.assertNotIn("SceneScriptVectorMediaRouteState.resolve(", frame)
        self.assertNotIn("retainAdmittedPassTargets", model + launch + candidate)


    def test_layer_catalog_is_configured_once_per_snapshot(self) -> None:
        handle = LAYER_HANDLE_SOURCE.read_text(encoding="utf-8")
        runtime_fields = LAYER_RUNTIME_DESCRIPTOR_SOURCE.read_text(
            encoding="utf-8"
        )
        # Snapshot publication and current frame fields share the descriptor
        # bridge; immutable catalog configuration remains in the handle bridge.
        snapshot = swift_body(runtime_fields, "func publishLayerSnapshot(")
        runtime = swift_body(runtime_fields, "func publishLayerRuntimeFields(")
        catalog = swift_body(handle, "func configureLayerCatalog(")
        self.assertEqual(snapshot.count("configureLayerCatalog(descriptor)"), 1)
        self.assertNotIn("configureLayerCatalog(descriptor)", runtime)
        self.assertNotIn("catalogSignature(", runtime)
        self.assertIn("publishLayerRuntimeFields(", snapshot)
        self.assertIn("try stageLayerRuntimeFields(", runtime)
        self.assertIn(
            "mwx_scene_quickjs_domain_update_layer_runtime_fields(",
            swift_body(runtime_fields, "func stageLayerRuntimeFields("),
        )
        self.assertLess(catalog.index("if let configured = layerCatalogSignature"),
                        catalog.index("mwx_scene_quickjs_domain_configure_layer_catalog("))
        # The per-frame snapshot path must not rescan the layer catalog: a
        # launch-frozen token is compared instead, and configure only runs
        # for the token-less bootstrap path.
        self.assertIn(
            "videoSnapshots: SceneScriptVideoFrameSnapshot = .empty",
            runtime_fields[runtime_fields.index("func publishLayerSnapshot("):],
        )
        self.assertIn("catalogToken: String? = nil", runtime_fields)
        self.assertIn(
            "guard configured == catalogToken else", snapshot
        )
        self.assertIn(
            '"SceneScript layer catalog identity changed"', snapshot
        )

    def test_layer_mutation_bridge_rejects_malformed_dto_before_owner_plan(self) -> None:
        handle = LAYER_HANDLE_SOURCE.read_text(encoding="utf-8")
        mutations = swift_body(handle, "static func mutations(\n        owner: OpaquePointer,")
        layer_runtime = (
            SCENE / "Systems/Script/SceneScriptDynamicLayerRuntime.swift"
        ).read_text(encoding="utf-8")

        # The C DTO is a safety boundary: enum values and bit fields must be
        # exact, rather than being coerced into the nearest Swift case.
        self.assertIn(
            "case UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_UPSERT.rawValue):",
            mutations,
        )
        self.assertIn(
            "case UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_DESTROY.rawValue):",
            mutations,
        )
        self.assertIn("raw.dynamic <= 1", mutations)
        self.assertIn("raw.visible <= 1", mutations)
        self.assertIn("raw.order_index >= 0", mutations)
        self.assertIn("raw.layer_id >= -maximumLayerIdentity", mutations)
        self.assertIn(
            "case (.destroy, 0, 0), (.destroy, 1, 0), (.upsert, 1, 0):",
            mutations,
        )
        self.assertIn(
            "case (.upsert, 0, _)\n                where !fields.isEmpty && fields.isSubset(of: .authoredFields):",
            mutations,
        )
        # ABI transport rejects non-finite numbers. Field-specific admissible
        # ranges belong to the existing target owner, not every raw DTO field.
        self.assertIn("raw.alpha.isFinite", mutations)
        self.assertIn("raw.point_size.isFinite", mutations)
        self.assertIn("mutation.alpha.isFinite", layer_runtime)
        self.assertIn("SceneScriptValueOwner.acceptsScalar(mutation.pointSize, for: target)", layer_runtime)
        self.assertIn("hasPointSizeInput || (1...1024).contains(mutation.pointSize)", layer_runtime)
        self.assertIn("unknown layer mutation kind", mutations)
        self.assertNotIn(
            "raw.kind == UInt32(MWX_SCENE_QUICKJS_LAYER_MUTATION_DESTROY.rawValue)\n                    ? .destroy : .upsert",
            mutations,
        )


    def test_scene_media_observations_are_only_sampled_for_a_present_vm(self) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("Swift compiler unavailable")
        frame = FRAME_DRIVER_SOURCE.read_text()
        current = frame[frame.index("        let sceneScriptLayerSnapshotFailure:"):
                        frame.index("            try launchContext.propertyVectorScriptProgram.domain?.publishAnimationEvents(")]
        video = current[current.index("videoSnapshots:"):current.index("soundPlaybackSnapshots:")].strip().rstrip(",")
        tex = current[current.index("textureAnimationSnapshots:"):
                      current.index("particlePlaybackObservations:")].strip().rstrip(",")
        harness = """
        import Foundation
        struct Video { static let empty = Self() }
        struct TEX {}
        class VideoRegistry {
            var pulls = 0
            func sceneScriptSnapshots(hostTime: Double) -> Video { pulls += 1; return Video() }
        }
        class TEXRuntime {
            var pulls = 0
            func snapshots(sceneTime: Double) -> TEX { pulls += 1; return TEX() }
        }
        struct LaunchContext { let textureAnimationPlaybackRuntime: TEXRuntime }
        struct Timing { let hostTime = 12.0; let sceneTime = 8.0 }
        struct Domain {
            func publishLayerSnapshot(videoSnapshots: Video, textureAnimationSnapshots: TEX) {}
        }
        @main enum Harness {
            static func main() {
                let timing = Timing()
                let videoTextureSourceRegistry: VideoRegistry? = VideoRegistry()
                let launchContext = LaunchContext(textureAnimationPlaybackRuntime: TEXRuntime())
                func publish(_ domain: Domain?) {
                    domain?.publishLayerSnapshot(
        """ + video + ", " + tex + """
                    )
                }
                publish(nil)
                precondition(videoTextureSourceRegistry?.pulls == 0)
                precondition(launchContext.textureAnimationPlaybackRuntime.pulls == 0)
                publish(Domain())
                precondition(videoTextureSourceRegistry?.pulls == 1)
                precondition(launchContext.textureAnimationPlaybackRuntime.pulls == 1)
            }
        }
        """
        with tempfile.TemporaryDirectory(prefix="mwx-scene-vm-demand-") as temporary:
            directory = Path(temporary)
            source = directory / "Demand.swift"
            binary = directory / "demand"
            source.write_text(harness)
            built = subprocess.run([swiftc, "-parse-as-library", str(source), "-o", str(binary)],
                                   text=True, capture_output=True, timeout=45)
            self.assertEqual(built.returncode, 0, built.stderr)
            ran = subprocess.run([str(binary)], text=True, capture_output=True, timeout=10)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)


    def test_media_coordinator_observes_each_program_event_once_per_frame(self) -> None:
        coordinator = MEDIA_FRAME_COORDINATOR_SOURCE.read_text(encoding="utf-8")
        bridge = MEDIA_EVENT_BRIDGE_SOURCE.read_text(encoding="utf-8")
        self.assertIn("SceneScriptObservedMediaFrameEvents", bridge)
        self.assertIn(
            "let observedVectorEvents = vectorProgram.observeMediaEvents(events)",
            coordinator,
        )
        self.assertIn(
            "let observedStringEvents = stringProgram.observeMediaEvents(events)",
            coordinator,
        )
        self.assertIn(
            "let observedScalarEvents = scalarProgram.observeMediaEvents(events)",
            coordinator,
        )
        for observed in (
            "observedMediaEvents: observedVectorEvents",
            "observedMediaEvents: observedStringEvents",
            "observedMediaEvents: observedScalarEvents",
        ):
            self.assertEqual(coordinator.count(observed), 2)
        ledger = PROGRAM_FRAME_LEDGER_SOURCE.read_text(encoding="utf-8")
        self.assertIn(
            "func observeMediaEvents(_ events: SceneScriptMediaFrameEvents)",
            ledger,
        )
        for program in (
            VECTOR_PROGRAM_SOURCE,
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptStringProgram.swift",
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptScalarProgram.swift",
        ):
            hooks = (program.with_name("SceneScriptVectorProgram+Registrations.swift")
                     if program == VECTOR_PROGRAM_SOURCE else program)
            observer = swift_body(hooks.read_text(encoding="utf-8"), "func observeMediaEvents(")
            # Anchor after evaluate's default JSON string: its "{}" is not the function body.
            source = swift_body(program.read_text(encoding="utf-8"),
                                "observedMediaEvents: SceneScriptObservedMediaFrameEvents?")
            self.assertIn("frameLedger.observeMediaEvents(events)", observer)
            self.assertIn("observedMediaEvents?.", source)



if __name__ == "__main__":
    unittest.main()
