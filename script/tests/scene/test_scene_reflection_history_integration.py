#!/usr/bin/env python3
"""Completed scene color reaches image and static model receivers in a real App.

Set MWX_SCENE_INTEGRATION_APP to a frozen Debug executable. Evidence is kept
under MWX_SCENE_INTEGRATION_EVIDENCE, or a printed task-specific temp root.
All media are authored here. This gate does not exercise the blocked authored
environment provider, official mip parity, HDR, or alpha behavior.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import unittest

from script.scene.scene_wallpaper_graph_output_metrics import (
    structured_runtime_observations, terminal_composition_snapshot, terminal_snapshot_metrics,
)
from script.tests.support.scene_pkg_fixture import make_package
from script.tests.support.scene_display_reconciliation_fixture import (
    assert_retained_surfaces, load_reconciliation_snapshots, reconciliation_interval,
)
from script.tests.scene.test_scene_static_model_reader import build_model
from script.tests.support.scene_reflection_fixture import (
    CANVAS, MODEL_ROIS, PIXEL_TOLERANCE, ROIS, SCREEN_REFLECTION_ROIS, fixture_entries, measure_capture,
    history_lifecycle_entries, model_reflection_entries, reflection_oracle, rgba_png,
)


REPO = Path(__file__).resolve().parents[3]
METAL_FAILURE = re.compile(
    r"MTLCommandBufferErrorDomain|Metal Validation Error|failed assertion"
    r"|gpu-command-buffer-failed|failure=exception"
    r"|execution of the command buffer was aborted"
    r"|framebufferOnly[^\n]*(?:must not|cannot|invalid)"
    r"|MTL[^\n]*(?:validation error|execution failed)", re.IGNORECASE
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


HISTORY_ROIS = {"victim": (48, 48), "namedConsumer": (96, 48), "healthy": (20, 80)}
HISTORY_PROTOCOL = {
    "surfaces": 2, "durationSeconds": 8, "timeoutSeconds": 70,
    "held": {"destroySceneTime": 0, "startPaused": True, "pauseResume": "1.5:3",
             "resize": "1.1:0.8,2.25:0.75", "rebuildAfter": "3.5", "afterSnapshotDelay": 5.0,
             "pendingTail": {"reason": "resize-01", "terminal": "completed"}},
    "warm": {"destroySceneTime": 2, "startPaused": False,
             "pauseResume": "1.5:2", "rebuildAfter": "5", "afterSnapshotDelay": 2.5},
    "ROIs": HISTORY_ROIS, "pixelTolerance": PIXEL_TOLERANCE,
    "colors": {"liveVictim": [255, 0, 255], "retiredVictim": [0, 0, 0],
               "namedConsumer": [0, 0, 255], "healthy": [0, 255, 0]},
    "history": "material -> copy current to unique history -> material; authored history clear equals source color",
    "qualification": "real graph materialNodes=2/copyNodes=1/history=seeded and GPU completed; warm also history=reused",
    "scope": "direct Host App lifecycle and visible compatibility; no dead-tail/pin census or user UI claim",
    "pixelBoundary": "first selected evidence window; graph GPU receipts on both independent views, not physical multiscreen proof",
    "oldNew": "identical authored input and schedule per arm; both Apps must pass functional assertions",
}


def history_graph_receipts(log: str, layer: int) -> list[dict]:
    return [dict(re.findall(r"(\w+)=([^\s]+)", line)) for line in log.splitlines()
            if "axis=graph-execution " in line and re.search(rf"\blayer={layer}\b", line)]


class SceneReflectionHistoryIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        configured = os.environ.get("MWX_SCENE_INTEGRATION_APP")
        if not configured:
            raise unittest.SkipTest("requires an explicitly frozen Debug App executable")
        cls.app = Path(configured).resolve(strict=True)
        artifacts = [cls.app, cls.app.with_name("MyWallpaperX.debug.dylib"),
                     cls.app.parent.parent / "Resources/default.metallib"]
        cls.app_identity = {str(path): sha256(path) for path in artifacts if path.is_file()}
        destination = os.environ.get("MWX_SCENE_INTEGRATION_EVIDENCE")
        if destination:
            Path(destination).mkdir(parents=True, exist_ok=True)
        cls.evidence_root = Path(tempfile.mkdtemp(prefix="rf04-reflection-history-", dir=destination))
        sources = [Path(__file__), REPO / "script/tests/support/scene_pkg_fixture.py",
                   REPO / "script/tests/support/scene_reflection_fixture.py",
                   REPO / "script/tests/scene/test_scene_static_model_reader.py",
                   REPO / "script/tests/scene/test_scene_authored_environment_integration.py",
                   REPO / "script/tests/support/scene_named_model_shadow_fixture.py",
                   REPO / "script/tests/scene/test_scene_directional_shadow_integration.py",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/ScenePreparedStaticModelResources.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneBaseMaterialLightingProfile.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneBaseMaterialProviderBindingProgram.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialRuntimeCatalog.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialProgramFinalizer.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Bindings/SceneResolvedMaterialUniformEncoder.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialRuntimeBridge+SourceMaterials.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer+SceneDrawing.swift",
                   REPO / "script/tests/support/scene_display_reconciliation_fixture.py",
                   REPO / "script/web/web_benchmark_capture.py",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneLitImageLayer.metal",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneStaticModel.metal",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneResolvedMaterialFramePreflight+LitCapture.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Input/SceneCameraProjection.swift",
                   REPO / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor.swift"]
        cls.source_identity = {str(path): sha256(path) for path in sources}
        cls.oracle = reflection_oracle()
        protocol = {"app": cls.app_identity, "sources": cls.source_identity,
                    "oracle": cls.oracle, "ROIs": ROIS, "screenReflectionROIs": SCREEN_REFLECTION_ROIS,
                    "ROITransform": "viewportCenter + (world - canvasCenter) * max(W/160,H/96)",
                    "cases": ["Ref0-capture-on", "Ref1-capture-on", "Ref1-capture-off"],
                    "captureOffBoundary": "No evidence-dir flag; no forced readable drawable or pixel claim.",
                    "retention": "Keep compact inputs/logs/pixels/identity; remove isolated homes after review."}
        (cls.evidence_root / "protocol.json").write_text(json.dumps(protocol, indent=2) + "\n")
        print(f"RF04 A App evidence: {cls.evidence_root}", flush=True)

    def run_case(self, reflection: int, *, capture: bool,
                 extra_arguments: tuple[str, ...] = (),
                 initial_snapshot: str = "scene-ready-window.png",
                 material_input_path: str = "materials/receiver.json",
                 name: str | None = None, entries: dict[str, bytes] | None = None,
                 rois: dict | None = None, project: dict | None = None,
                 user_texture_files: dict[str, bytes] | None = None) -> dict:
        name = name or f"Ref{reflection}-capture-{'on' if capture else 'off'}"
        work = self.evidence_root / name
        content, home = work / "content", work / "home"
        content.mkdir(parents=True); home.mkdir()
        if entries is None:
            entries = fixture_entries(reflection)
        (content / "project.json").write_text(json.dumps(
            project if project is not None else {"type": "scene", "file": "scene.json"}))
        (content / "scene.pkg").write_bytes(make_package(list(entries.items())))
        texture_urls = {}
        for index, (key, payload) in enumerate((user_texture_files or {}).items()):
            selected = content / f"selected-user-{index}.png"
            selected.write_bytes(payload)
            texture_urls[key] = selected.name
        (work / "scene-input.json").write_bytes(entries["scene.json"])
        (work / "material-input.json").write_bytes(entries[material_input_path])
        command = [str(self.app), "--mwx-debug-scene-root", str(content),
                   "--mwx-debug-scene-duration", "6"]
        if capture:
            command += ["--mwx-debug-scene-evidence-dir", str(work / "evidence")]
        if texture_urls:
            command += ["--mwx-debug-scene-textures-json", json.dumps(texture_urls)]
        command += list(extra_arguments)
        environment = {key: value for key, value in os.environ.items()
                       if not key.startswith("MWX_SCENE_DEBUG_")}
        controls = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "MWX_SCENE_DEBUG_SURFACE_COUNT": "1"}
        environment.update(controls)
        identity = {"command": command, "environmentControls": controls,
                    "appBefore": {path: sha256(Path(path)) for path in self.app_identity},
                    "sourcesBefore": {path: sha256(Path(path)) for path in self.source_identity},
                    "inputEntries": {path: hashlib.sha256(data).hexdigest() for path, data in entries.items()},
                    "package": sha256(content / "scene.pkg"), "project": sha256(content / "project.json")}
        if texture_urls:
            identity["externalUserTextureFiles"] = {
                key: {"file": path, "sha256": sha256(content / path)}
                for key, path in texture_urls.items()}
        (work / "identity.json").write_text(json.dumps(identity, indent=2) + "\n")
        with (work / "app.log").open("w") as output:
            process = subprocess.run(command, cwd=REPO, env=environment, stdout=output,
                                     stderr=subprocess.STDOUT, timeout=70)
        log = (work / "app.log").read_text()
        pixels = {}
        for path in sorted((work / "evidence").glob("*-window.png")):
            pixels[path.name] = measure_capture(path) if rois is None else measure_capture(path, rois)
        identity.update(appAfter={path: sha256(Path(path)) for path in self.app_identity},
                        sourcesAfter={path: sha256(Path(path)) for path in self.source_identity})
        (work / "identity.json").write_text(json.dumps(identity, indent=2) + "\n")
        (work / "pixels.json").write_text(json.dumps(pixels, indent=2) + "\n")
        outcome = {
            "returncode": process.returncode, "capture": capture, "reflection": reflection,
            "appImmutable": identity["appBefore"] == identity["appAfter"] == self.app_identity,
            "sourcesImmutable": identity["sourcesBefore"] == identity["sourcesAfter"] == self.source_identity,
            "gpuDrained": "gpuDrained=true" in log,
            "metalFailures": METAL_FAILURE.findall(log), "pixels": pixels,
            "completedSourceSubmissions": re.findall(
                r"diagnostic=scene-color-completed[^\n]*intent=snapshot sourceSubmission=([0-9A-Fa-f-]+)", log),
        }
        (work / "result.json").write_text(json.dumps(outcome, indent=2) + "\n")
        self.assertEqual(process.returncode, 0, log[-6000:])
        self.assertTrue(outcome["appImmutable"] and outcome["sourcesImmutable"], outcome)
        self.assertTrue(outcome["gpuDrained"], log[-6000:])
        self.assertFalse(outcome["metalFailures"], outcome)
        self.assertRegex(log, r"phase=ready [^\n]*surfaces=[1-9]\d*")
        self.assertRegex(log, r"phase=stopped surfacesBefore=[1-9]\d* surfacesAfter=0 gpuDrained=true")
        if capture:
            frame = r"\d+" if "--mwx-debug-scene-start-paused" in extra_arguments else r"[1-9]\d*"
            self.assertRegex(log, rf"state=completed frame={frame} surface=\d+ gpu=completed")
            self.assertIn(initial_snapshot, pixels)
            self.assertIn("scene-after-window.png", pixels)
        else:
            self.assertFalse(pixels, outcome)
            self.assertRegex(log, r"phase=ready [^\n]*previewLog=- runtimeEvidence=-")
        return outcome

    def assert_pixel(self, measurement: dict, expected: list[float]):
        for actual, golden in zip(measurement["mean"], expected, strict=True):
            self.assertAlmostEqual(actual, golden, delta=PIXEL_TOLERANCE, msg=str(measurement))

    def run_history_lifecycle(self, phase: str) -> None:
        work = self.evidence_root / f"graph-history-{phase}"
        content, home, evidence = work / "content", work / "home", work / "evidence"
        content.mkdir(parents=True)
        home.mkdir()
        entries = history_lifecycle_entries(phase)
        (content / "project.json").write_text(json.dumps({"type": "scene", "file": "scene.json"}))
        (content / "scene.pkg").write_bytes(make_package(list(entries.items())))
        (work / "scene-input.json").write_bytes(entries["scene.json"])
        cache, archive = work / "shader-cache", work / "pipeline-cache"
        cache.mkdir(); archive.mkdir()
        controls = {"HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "MWX_SCENE_DEBUG_SURFACE_COUNT": "2", "MWX_SCENE_GENERIC_SHADER_CACHE": str(cache),
            "MWX_SCENE_PIPELINE_BINARY_ARCHIVE": str(archive),
            "MWX_SCENE_DEBUG_PAUSE_RESUME_AFTER": HISTORY_PROTOCOL[phase]["pauseResume"],
            "MWX_SCENE_DEBUG_SURFACE_REBUILD_AFTER": HISTORY_PROTOCOL[phase]["rebuildAfter"]}
        environment = {key: value for key, value in os.environ.items()
            if not key.startswith(("MWX_SCENE_DEBUG_", "MYWALLPAPERX_SCENE_DEBUG_"))}
        environment.pop("MWX_SCENE_GENERIC_SHADER_ROUTE", None)
        environment.update(controls)
        command = [str(self.app), "--mwx-debug-scene-root", str(content),
            "--mwx-debug-scene-duration", "8", "--mwx-debug-scene-evidence-dir", str(evidence),
            "--mwx-debug-scene-after-snapshot-delay", str(HISTORY_PROTOCOL[phase]["afterSnapshotDelay"])]
        if phase == "held":
            command += ["--mwx-debug-scene-start-paused", "--mwx-debug-scene-resize-sequence",
                        HISTORY_PROTOCOL[phase]["resize"]]
        sources = dict(self.source_identity)
        for relative in (
            "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner.swift",
            "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner+PauseResume.swift",
            "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner+HostOwnership.swift",
            "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceSimulation.swift",
            "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator.swift",
            "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator+Lifecycle.swift",
            "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator+Completion.swift",
        ):
            sources[str(REPO / relative)] = sha256(REPO / relative)
        inputs = (content / "project.json", content / "scene.pkg")
        identity = {"phase": phase, "protocol": HISTORY_PROTOCOL, "command": command, "controls": controls,
            "appBefore": {path: sha256(Path(path)) for path in self.app_identity}, "sourcesBefore": sources,
            "inputsBefore": {path.name: sha256(path) for path in inputs},
            "entrySHA256": {path: hashlib.sha256(data).hexdigest() for path, data in entries.items()}}
        self.assertEqual(identity["appBefore"], self.app_identity, identity)
        (work / "preregister.json").write_text(json.dumps(identity, indent=2) + "\n")
        log, pixels, observed, qualification = "", {}, {}, {}
        try:
            with (work / "app.log").open("w") as output:
                process = subprocess.run(command, cwd=REPO, env=environment,
                    stdout=output, stderr=subprocess.STDOUT, timeout=HISTORY_PROTOCOL["timeoutSeconds"])
            log = (work / "app.log").read_text()
            identity["returncode"] = process.returncode
            pixels = {path.name: measure_capture(path, HISTORY_ROIS)
                      for path in sorted(evidence.glob("*-window.png"))}
            observed = load_reconciliation_snapshots(evidence)
            retired = re.search(r"(?m)^.*lifecycle=layer-retirement[^\n]*sceneTime=([\d.]+)", log)
            interval = reconciliation_interval(self, log)
            reconciliation = log.index(interval)
            provider_before = history_graph_receipts(log[:reconciliation], 11)
            provider_after = history_graph_receipts(log[reconciliation:], 11)
            victim = history_graph_receipts(log, 31)
            completed = lambda rows: [row for row in rows if row.get("gpuCompletion") == "completed"
                and row.get("copyNodes") == "1" and row.get("materialNodes") == "2"
                and row.get("rejectedNodes") == "0"]
            qualification = {"retirementLine": retired.group(0) if retired else None,
                "retirementSceneTime": float(retired.group(1)) if retired else None,
                "reconciliationLine": interval.splitlines()[0],
                "victimGraphCompleted": completed(victim),
                "hiddenProviderBeforeReconciliation": completed(provider_before),
                "hiddenProviderAfterReconciliation": completed(provider_after),
                "namedConsumerCompleted": [row for row in history_graph_receipts(log, 22)
                    if row.get("gpuCompletion") == "completed" and row.get("compositorConsumed") == "true"],
                "namedPublicationLines": [line for line in log.splitlines()
                    if "phase=named-graph-output-publication layer=11 status=succeeded" in line],
                "snapshotFailureLines": [line for line in log.splitlines() if "phase=snapshot-failed" in line],
                "observationCeiling": HISTORY_PROTOCOL["scope"]}
            self.assertEqual(process.returncode, 0, log[-6000:])
            self.assertFalse(METAL_FAILURE.findall(log), log[-6000:])
            self.assertNotRegex(log, r"phase=launch-failed|phase=snapshot-rejected|outcome=failed"
                r"|predecessor-output-not-consumed|frame-success-blueprint-rejected")
            self.assertRegex(log, r"phase=ready [^\n]*surfaces=2 ")
            self.assertRegex(log, r"phase=surface-reconciliation state=retained accepted=true surfacesBefore=2 surfacesAfter=2")
            self.assertRegex(log, r"phase=stopped surfacesBefore=2 surfacesAfter=0 gpuDrained=true")
            self.assertIsNotNone(retired, qualification)
            self.assertLess(retired.start(), reconciliation, qualification)
            self.assertRegex(retired.group(0), r"owners=1 destroyCallbacks=\d+ quiescent=1 failures=0")
            self.assertEqual(len({row["runtime"] for row in completed(victim)}), 2, qualification)
            self.assertTrue(any(row.get("history") == "seeded" for row in completed(victim)), qualification)
            self.assertTrue(qualification["namedPublicationLines"], qualification)
            before_ids = {row["runtime"] for row in completed(provider_before)}
            after_ids = {row["runtime"] for row in completed(provider_after)}
            self.assertEqual(len(before_ids), 2, qualification)
            self.assertEqual(before_ids, after_ids, qualification)
            self.assertTrue(before_ids.issubset(
                {row["runtime"] for row in qualification["namedConsumerCompleted"]}), qualification)
            before, after, settled = assert_retained_surfaces(self, observed, 2, paused=phase == "held")
            owners = {row["graphRuntimeIdentity"] for row in before["surfacesByDisplay"].values()}
            self.assertEqual(owners, before_ids, (observed, qualification))
            for owner in owners:
                rows = [row for row in completed(provider_after) if row["runtime"] == owner]
                self.assertTrue(any(row.get("history") in ("seeded", "reused") for row in rows), qualification)
                old_allocations = {row["allocationGeneration"] for row in completed(provider_before)
                                   if row["runtime"] == owner}
                for allocation in {row["allocationGeneration"] for row in rows} - old_allocations:
                    self.assertTrue(any(row["allocationGeneration"] == allocation
                        and (row.get("history") == "seeded" or int(row["historyRehydrateCopyCount"]) > 0)
                        for row in rows), qualification)
            self.assertTrue(before["capturedTopology"] and before["requestedTopology"], observed)
            self.assertTrue({row["displayID"] for row in before["capturedTopology"]}.issubset(
                {row["displayID"] for row in before["requestedTopology"]}), observed)
            self.assertEqual({str(row["displayID"]) for row in before["requestedTopology"]},
                             set(before["surfacesByDisplay"]), observed)
            self.assertNotEqual(before["capturedTopology"], before["requestedTopology"], observed)
            self.assertGreater(settled["sceneTime"], after["sceneTime"], observed)
            self.assertFalse(settled["isPlaybackPaused"], observed)
            self.assertTrue(settled["isFrameDriverActive"], observed)
            if phase == "held":
                failures = qualification["snapshotFailureLines"]
                self.assertEqual(failures, [], qualification)
                self.assertIn("scene-resize-01-window.png", pixels, qualification)
                self.assertRegex(log, r"phase=snapshot reason=resize-01 request=\d+ source=metal")
                self.assertRegex(log, r"phase=surface-resize index=0 scale=0\.8000 accepted=true")
                self.assertRegex(log, r"phase=surface-resize index=1 scale=0\.7500 accepted=true")
                self.assertEqual(qualification["retirementSceneTime"], 0, qualification)
                self.assertNotIn("phase=owner-effects-admission", interval)
                self.assertIn(31, before["committedDestroyedLayerIDs"], observed)
                for row in after["surfacesByDisplay"].values():
                    self.assertNotIn(31, row["destroyedLayerIDs"], observed)
                self.assertRegex(log, r"phase=pause-resume state=paused accepted=false[^\n]*pausedBefore=true pausedAfter=true")
                self.assertRegex(log, r"phase=pause-resume state=resumed accepted=false surfacesPaused=2 "
                    r"surfacesBeforeResume=2 surfacesAfterResume=2 pausedBeforeResume=true pausedAfterResume=false "
                    r"timerBeforeResume=inactive timerAfterResume=active")
                alive = ("scene-ready-window.png", "scene-resize-00-window.png",
                         "scene-resize-01-window.png", "scene-surface-rebuild-after-window.png")
                absent = ("scene-after-window.png", "scene-pause-resume-after-window.png",
                          "scene-surface-rebuild-settled-window.png")
            else:
                self.assertEqual(qualification["snapshotFailureLines"], [], qualification)
                self.assertGreaterEqual(qualification["retirementSceneTime"], 2, qualification)
                self.assertLess(qualification["retirementSceneTime"], before["sceneTime"], observed)
                for rows in (completed(victim), completed(provider_before)):
                    self.assertTrue(any(row.get("history") == "reused" for row in rows), qualification)
                self.assertRegex(log, r"phase=pause-resume state=paused accepted=true")
                self.assertRegex(log, r"phase=pause-resume state=resumed accepted=true")
                alive = ("scene-ready-window.png", "scene-after-window.png", "scene-pause-resume-after-window.png")
                absent = ("scene-surface-rebuild-after-window.png", "scene-surface-rebuild-settled-window.png")
            for name, expected in [(name, [255, 0, 255]) for name in alive] + [(name, [0, 0, 0]) for name in absent]:
                self.assertIn(name, pixels, pixels)
                self.assert_pixel(pixels[name]["victim"], expected)
                self.assert_pixel(pixels[name]["namedConsumer"], [0, 0, 255])
                self.assert_pixel(pixels[name]["healthy"], [0, 255, 0])
        finally:
            identity.update(appAfter={path: sha256(Path(path)) for path in self.app_identity},
                sourcesAfter={path: sha256(Path(path)) for path in sources},
                inputsAfter={path.name: sha256(path) for path in inputs})
            for name, value in (("identity", identity), ("pixels", pixels),
                                ("surface-lifecycle", observed), ("qualification", qualification)):
                (work / f"{name}.json").write_text(json.dumps(value, indent=2) + "\n")
            self.assertEqual(identity["appBefore"], identity["appAfter"], identity)
            self.assertEqual(identity["sourcesBefore"], identity["sourcesAfter"], identity)
            self.assertEqual(identity["inputsBefore"], identity["inputsAfter"], identity)

    def test_graph_history_lifecycle_through_pause_reconciliation_and_stop(self):
        for phase in ("held", "warm"):
            with self.subTest(phase=phase):
                self.run_history_lifecycle(phase)

    def test_late_suffix_enters_completed_default_reflection(self):
        control, reflected = (self.run_case(flag, capture=True, rois=SCREEN_REFLECTION_ROIS,
            entries=fixture_entries(flag, screen_probe=True)) for flag in (0, 1))
        self.assertFalse(control["completedSourceSubmissions"], control)
        self.assertGreaterEqual(len(set(reflected["completedSourceSubmissions"])), 2, reflected)
        for phase in ("scene-ready-window.png", "scene-after-window.png"):
            with self.subTest(phase=phase):
                plain, mirror = control["pixels"][phase], reflected["pixels"][phase]
                self.assertEqual(plain["size"], mirror["size"])
                self.assert_pixel(plain["receiver"], self.oracle["Ref0"])
                self.assert_pixel(mirror["receiver"], self.oracle["Ref1"])
                for row in (plain, mirror):
                    self.assert_pixel(row["lateRed"], self.oracle["lateRed"])
                    self.assert_pixel(row["greenPeer"], self.oracle["greenPeer"])
                delta = [mirror["receiver"]["mean"][c] - plain["receiver"]["mean"][c] for c in range(3)]
                self.assertGreater(delta[0], 40, delta)
                self.assertLessEqual(max(abs(delta[1]), abs(delta[2])), PIXEL_TOLERANCE, delta)

    def settled_composition(self, work, log, *, snapshot=None):
        evidence = work / "evidence"
        capture = terminal_snapshot_metrics(evidence, log, snapshot_path=evidence / snapshot if snapshot else None)
        observations = structured_runtime_observations(log, "MWX SCENE COMPOSITION OBSERVATION: ")
        self.assertEqual(observations["parse_errors"], 0)
        receipt = terminal_composition_snapshot(capture, observations)
        self.assertTrue(receipt["composition_receipt_matched"], receipt)
        event = next(e for e in observations["events"] if e.get("captureRequestID") == capture["request_id"]
                     and e.get("commandBufferToken") == capture["command_buffer_token"])
        self.assertEqual(event["truncatedRows"], 0, event)
        return event

    def run_image_reflection_quality_pair(self, *, with_effect=False):
        entries = fixture_entries(1, screen_probe=True)
        material = json.loads(entries["materials/receiver.json"])
        image_pass = material["passes"][0]
        image_pass["constantshadervalues"]["Alpha"] = 0.5
        if with_effect:
            from script.tests.scene.test_scene_authored_environment_integration import fixture_entries as authored_environment

            source = authored_environment(slot=0, shader_default=False)
            scene = json.loads(entries["scene.json"])
            scene["objects"][0]["effects"] = json.loads(source.pop("scene.json"))["objects"][0]["effects"]
            # Reuse the authored normal probe's point light position and
            # intensity. Blue isolates its contribution from emission and reflection.
            scene["objects"].append({"id": 9, "light": "point", "origin": "180 48 100",
                                     "color": "0 0 1", "intensity": 1.5, "radius": 1000})
            entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
            image_pass["combos"].update(LIGHTING=1, METALLIC_MAP=0, ROUGHNESS_MAP=0,
                                        REFLECTION_MAP=0, EMISSIVE_MAP=1)
            image_pass["constantshadervalues"]["emissivecolor"] = "0 0.5 0"
            image_pass["textures"].append("materials/green-emission.png")
            entries["materials/green-emission.png"] = rgba_png((0, 0, 0))
            for path in ("effects/environment/effect.json", "shaders/own_environment.vert"):
                entries[path] = source[path]
            effect_material = json.loads(source["materials/environment.json"])
            effect_material["passes"][0]["textures"] = [None]
            entries["materials/environment.json"] = json.dumps(effect_material).encode()
            entries["shaders/own_environment.frag"] = (
                b"uniform sampler2D g_Texture0;\n"
                b"varying vec2 v_TexCoord;\n"
                b"void main(){vec4 c=texSample2D(g_Texture0,v_TexCoord);c.rgb*=0.5;gl_FragColor=c;}\n"
            )
        entries["materials/receiver.json"] = json.dumps(material).encode()
        reflected_red = self.oracle["Ref1"][0] - self.oracle["Ref0"][0]
        direct_light = {}
        package_hashes = []
        for quality in ("enabled", "disabled"):
            with self.subTest(quality=quality):
                enabled = quality == "enabled"
                name = f"image-reflection-{'base-capture' if with_effect else 'plain'}-{quality}"
                result = self.run_case(1, capture=True, entries=entries, name=name, rois=SCREEN_REFLECTION_ROIS,
                    extra_arguments=("-mwx.playback.quality", f"{{ sceneReflectionQuality = {quality}; }}"))
                work = self.evidence_root / name
                identity = json.loads((work / "identity.json").read_text())
                package_hashes.append((identity["package"], identity["project"]))
                log = (work / "app.log").read_text()
                self.assertRegex(log, rf"phase=session-candidate [^\n]*reflectionQuality={quality}\b")
                event = self.settled_composition(work, log)
                rows = [r for r in event["rows"] if r.get("layerID") == 1]
                captures = [r for r in rows if r["kind"] == "sourceCapture"
                            and r.get("outcome") in ("encoded", "draw-encoded")]
                self.assertEqual(bool(captures), enabled or with_effect, rows)
                self.assertTrue(any(r["kind"] == "ordinary" and r["outcome"] == "draw-encoded" for r in rows), rows)
                if with_effect:
                    source_tokens = {row["target"]["textureToken"] for row in captures}
                    self.assertTrue(any(row["kind"] == "material" and row.get("slot") == 0
                        and row.get("outcome") == "draw-encoded"
                        and row["source"]["textureToken"] in source_tokens for row in rows), rows)
                if enabled:
                    self.assertGreaterEqual(len(set(result["completedSourceSubmissions"])), 2, result)
                else:
                    self.assertFalse(result["completedSourceSubmissions"], result)
                pixels = result["pixels"]["scene-after-window.png"]
                expected = [0, 16, 0] if with_effect else [64, 64, 64]
                if enabled:
                    expected[0] += reflected_red * (0.25 if with_effect else 0.5)
                receiver = pixels["receiver"]
                if with_effect:
                    red, green, blue = receiver["mean"]
                    self.assert_pixel({"mean": [red, green]}, expected[:2])
                    self.assertGreater(blue, 8, receiver)
                    direct_light[quality] = blue
                else:
                    self.assert_pixel(receiver, expected)
                self.assert_pixel(pixels["lateRed"], self.oracle["lateRed"])
                self.assert_pixel(pixels["greenPeer"], self.oracle["greenPeer"])
        self.assertEqual(len(package_hashes), 2)
        self.assertEqual(package_hashes[0], package_hashes[1])
        if with_effect:
            self.assertEqual(set(direct_light), {"enabled", "disabled"})
            self.assertAlmostEqual(direct_light["enabled"], direct_light["disabled"], delta=2)

    def test_image_reflection_quality_omits_optional_capture_and_history(self):
        self.run_image_reflection_quality_pair()

    def test_image_reflection_quality_preserves_lit_graph_capture_and_alpha(self):
        self.run_image_reflection_quality_pair(with_effect=True)

    def test_puppet_reflection_uses_map_channel_and_preserves_ordinary_msaa(self):
        self.run_puppet_reflection_pair(with_effect=False)

    def test_puppet_atlas_reflection_precedes_authored_color_effect(self):
        self.run_puppet_reflection_pair(with_effect=True)

    def test_puppet_atlas_reflects_when_the_material_also_declares_lighting(self):
        self.run_puppet_reflection_pair(with_effect=True, declares_lighting=True)

    def test_puppet_atlas_direct_light_uses_mesh_depth_with_reflection_disabled(self):
        from script.tests.scene.test_scene_puppet_mesh import build_mdl

        entries, rois = self.puppet_reflection_inputs(with_effect=True, declares_lighting=True)
        scene = json.loads(entries["scene.json"])
        scene["general"]["lightconfig"] = {"point": 1}
        scene["objects"].append({"id": 7, "light": "lpoint", "origin": "80 30 24", "radius": 60,
                                 "color": "1 0 0", "exponent": 2, "castshadow": False})
        results = {}
        for name, z, brightness in (("near", 0, 10), ("far", -100, 10), ("zero", 0, 0)):
            scene["objects"][-1]["intensity"] = brightness
            entries["scene.json"] = json.dumps(scene).encode()
            entries["models/mesh.mdl"] = build_mdl(vertices=[
                (-15, -10, z, 0, 1), (15, -10, z, 1, 1), (3, 17, z, .6, 0)
            ], indices=[0, 1, 2])
            run = f"puppet-atlas-direct-{name}"
            self.run_case(0, capture=True, entries=entries, name=run, rois=rois,
                          extra_arguments=("-mwx.playback.quality", "{ sceneReflectionQuality = disabled; }"))
            work = self.evidence_root / run
            frame = self.settled_composition(work, (work / "app.log").read_text())
            receiver = [row["kind"] for row in frame["rows"] if row.get("layerID") == 1]
            self.assertLess(receiver.index("sourceCapture"), receiver.index("geometry-atlas-lighting"))
            self.assertLess(receiver.index("geometry-atlas-lighting"), receiver.index("material"))
            self.assertFalse(any(row["kind"] == "geometry-atlas-reflection" for row in frame["rows"]))
            results[name] = json.loads((work / "pixels.json").read_text())["scene-after-window.png"]
        self.assertEqual(results["far"]["receiver"], results["zero"]["receiver"])
        self.assertGreater(results["near"]["receiver"]["mean"][2] - results["zero"]["receiver"]["mean"][2], 12)
        self.assertEqual(results["near"]["receiver"]["mean"][0], results["zero"]["receiver"]["mean"][0])
        self.assertEqual(results["near"]["edge"], results["zero"]["edge"])

    def puppet_reflection_inputs(self, *, with_effect, declares_lighting):
        from script.tests.scene import test_scene_puppet_mesh

        sources = (Path(test_scene_puppet_mesh.__file__), REPO /
            "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/ScenePuppetReflection.metal")
        self.source_identity = self.source_identity | {str(path): sha256(path) for path in sources}
        entries = fixture_entries(1)
        scene = json.loads(entries["scene.json"])
        first, red, green = scene["objects"]
        first["origin"] = "80 30 0"
        scene["objects"] = [
            {"id": 4, "image": "models/edge.json", "origin": "30.4 68.3 0",
             "size": "16 14", "angles": "0 0 23"},
            first, dict(first, id=5, image="models/masked.json", origin="80 67 0"), red, green,
        ]
        if with_effect:
            from script.tests.scene.test_scene_authored_environment_integration import fixture_entries as authored_environment

            effect = authored_environment(slot=0, shader_default=False)
            effects = json.loads(effect["scene.json"])["objects"][0]["effects"]
            scene["objects"][1]["effects"] = effects
            scene["objects"][2]["effects"] = effects
            for path in ("effects/environment/effect.json", "shaders/own_environment.vert"):
                entries[path] = effect[path]
            material = json.loads(effect["materials/environment.json"])
            material["passes"][0]["textures"] = [None]
            entries["materials/environment.json"] = json.dumps(material).encode()
            entries["shaders/own_environment.frag"] = (
                b"uniform sampler2D g_Texture0;\n"
                b"varying vec2 v_TexCoord;\n"
                b"void main() { gl_FragColor = texSample2D(g_Texture0, v_TexCoord).bgra; }\n")
        rois = {"receiver": (80, 66), "masked": (80, 29), "edge": (30, 28), "unchanged": (140, 48)}
        if declares_lighting:
            scene["general"]["ambientcolor"] = "0.5 0.5 0.5"
            scene["objects"].insert(3, dict(scene["objects"][1], id=6, image="models/missing.json",
                                            origin="108 20 0", size="14 14"))
            entries["models/missing.json"] = b'{"material":"materials/receiver.json","puppet":"models/missing.mdl"}'
            rois["missingMesh"] = (108, 76)
        entries["scene.json"] = json.dumps(scene).encode()
        entries["models/edge.json"] = b'{"material":"materials/edge.json"}'
        entries["materials/edge.json"] = b'{"passes":[{"shader":"genericimage2","textures":["materials/albedo.png"]}]}'
        entries["models/receiver.json"] = b'{"material":"materials/receiver.json","puppet":"models/mesh.mdl"}'
        entries["models/masked.json"] = b'{"material":"materials/masked.json","puppet":"models/mesh.mdl"}'
        entries["models/mesh.mdl"] = test_scene_puppet_mesh.build_mdl(vertices=[
            (-15, -10, 0, 0, 1), (15, -10, 0, 1, 1), (3, 17, 0, .6, 0)
        ], indices=[0, 1, 2])
        materials = json.loads(entries["materials/receiver.json"])
        shader = materials["passes"][0]
        shader["shader"] = "genericimage4"
        shader["textures"].append("materials/full-mask.png")
        shader["combos"]["REFLECTION_MAP"] = 1
        if declares_lighting:
            shader["combos"]["LIGHTING"] = 1
        shader["constantshadervalues"]["reflectivitydistance"] = 55
        entries["materials/full-mask.png"] = rgba_png((0, 0, 255))
        entries["materials/zero-mask.png"] = rgba_png((255, 255, 0))
        entries["materials/receiver.json"] = json.dumps(materials).encode()
        shader["textures"][2] = "materials/zero-mask.png"
        entries["materials/masked.json"] = json.dumps(materials).encode()
        return entries, rois

    def run_puppet_reflection_pair(self, *, with_effect, declares_lighting=False):
        entries, rois = self.puppet_reflection_inputs(with_effect=with_effect, declares_lighting=declares_lighting)
        terminal = {}
        for quality in ("disabled", "enabled"):
            route = "atlas-lighting" if declares_lighting else "atlas" if with_effect else "direct"
            name = f"puppet-reflection-{route}-{quality}"
            self.run_case(1, capture=True, entries=entries, name=name, rois=rois, extra_arguments=("-mwx.playback.quality",
                f"{{ sceneReflectionQuality = {quality}; sceneAntiAliasingMode = msaa4; }}"))
            work = self.evidence_root / name
            log = (work / "app.log").read_text()
            frame = self.settled_composition(work, log)
            draws = [row for row in frame["rows"] if row["kind"] == "geometry" and row["outcome"] == "draw-encoded"]
            self.assertEqual({row["layerID"] for row in draws}, {1, 5})
            if not with_effect:
                self.assertTrue(any(row["kind"] == "main-raster-open"
                    and row.get("details", {}).get("sampleCount") == "4" for row in frame["rows"]), frame["rows"])
            stage = "geometry-atlas-reflection" if with_effect else "geometry-reflection"
            environment = [row for row in frame["rows"] if row["kind"] == stage]
            maps = [row for row in frame["rows"] if row["kind"] == "geometry-reflection-map"]
            if quality == "enabled":
                self.assertEqual({row["layerID"] for row in environment}, {1, 5})
                if with_effect:
                    for layer in (1, 5):
                        rows = [row["kind"] for row in frame["rows"] if row.get("layerID") == layer]
                        self.assertLess(rows.index("sourceCapture"), rows.index(stage), rows)
                        self.assertLess(rows.index(stage), rows.index("material"), rows)
                    self.assertEqual(maps, [])
                else:
                    self.assertEqual({(row["layerID"], row["details"]["components"]) for row in maps}, {(1, "4"), (5, "4")})
                self.assertEqual(len({row["source"]["textureToken"] for row in environment}), 1)
                for row in environment:
                    producer = row["details"]
                    self.assertLess(int(producer["producerFrameIndex"]), frame["frameIndex"])
                    self.assertRegex(log, r"scene-color-completed [^\n]*intent=snapshot sourceSubmission="
                                     + re.escape(producer["producerSubmission"]))
            else:
                self.assertEqual(environment + maps, [])
            terminal[quality] = json.loads((work / "pixels.json").read_text())["scene-after-window.png"]
        off, on = terminal["disabled"], terminal["enabled"]
        reflected_channel = 2 if with_effect else 0
        self.assertGreater(on["receiver"]["mean"][reflected_channel] - off["receiver"]["mean"][reflected_channel], 15)
        if with_effect:
            self.assertAlmostEqual(on["receiver"]["mean"][0], off["receiver"]["mean"][0], delta=2)
        for stable in ("masked", "edge", "unchanged"):
            self.assertEqual(on[stable], off[stable], stable)
        if declares_lighting:
            self.assertEqual(on["missingMesh"], off["missingMesh"])
            self.assertAlmostEqual(off["missingMesh"]["mean"][0], 64, delta=2)

    def test_static_model_reflection_uses_completed_color_and_keeps_depth(self):
        cold = "scene-resize-00-window.png"
        warm = "scene-after-window.png"
        # The runner queues the resize capture before the first paused redraw
        # at the new extent. The next snapshot draws with that extent's history.
        arguments = ("--mwx-debug-scene-start-paused", "--mwx-debug-scene-resize-sequence", "2:0.8",
                     "--mwx-debug-scene-after-snapshot-delay", "4")
        reference_red = None
        for name, reflection, reflectivity, stem, samples in (
            ("off", 0, 1, "receiver", 4), ("zero", 1, 0, "receiver", 4),
            ("on", 1, 1, "receiver", 1), ("native", 1, 1, "receiver", 2),
            ("renamed", 1, 1, "moved-surface", 4),
        ):
            with self.subTest(material=name):
                mode = {1: "none", 2: "msaa2", 4: "msaa4"}[samples]
                quality = ("-mwx.playback.quality", f"{{ sceneAntiAliasingMode = {mode}; }}")
                result = self.run_case(reflection, capture=True, name=f"model-{name}", rois=MODEL_ROIS,
                    entries=model_reflection_entries(reflection, reflectivity=reflectivity, stem=stem),
                    material_input_path=f"materials/{stem}.json", extra_arguments=arguments + quality,
                    initial_snapshot=cold)
                work = self.evidence_root / f"model-{name}"
                log = (work / "app.log").read_text()
                for snapshot in (cold, warm):
                    frame = self.settled_composition(work, log, snapshot=snapshot)
                    rows = frame["rows"]
                    openings = [row for row in rows if row["kind"] == "main-raster-open"]
                    self.assertEqual(max(int(row["details"]["sampleCount"]) for row in openings), samples)
                    bindings = [row for row in rows if row["kind"] == "model-reflection"]
                    self.assertEqual([row["slot"] for row in bindings],
                                     [6, 6] if snapshot == warm and reflection and reflectivity else [])
                    for binding in bindings:
                        root = next(row for row in reversed(rows[:rows.index(binding)])
                                    if row["kind"] == "main-raster-open")
                        self.assertEqual((root["details"]["sampleCount"], root["details"]["depthSamples"]),
                                         (str(samples), str(samples)))
                first, settled = result["pixels"][cold], result["pixels"][warm]
                self.assertNotEqual(first["size"], result["pixels"]["scene-ready-window.png"]["size"])
                self.assertEqual(first["size"], settled["size"])
                self.assert_pixel(first["grazing"], [0, 0, 0])
                for row in (first, settled):
                    for roi, rgb in {"front": [0, 0, 0], "unoccludedBlue": [0, 0, 255],
                        "historyRed": [255, 0, 0], "opaquePeer": [0, 255, 0],
                        "exterior": [0, 0, 0]}.items():
                        self.assert_pixel(row[roi], rgb)
                if reflection and reflectivity:
                    self.assertGreaterEqual(len(set(result["completedSourceSubmissions"])), 2, result)
                    red, green, blue = settled["grazing"]["mean"]
                    self.assertGreater(red, 25, settled["grazing"])
                    self.assertLessEqual(max(green, blue), PIXEL_TOLERANCE, settled["grazing"])
                    if reference_red is not None:
                        self.assertAlmostEqual(red, reference_red, delta=PIXEL_TOLERANCE)
                    reference_red = red
                else:
                    self.assertFalse(result["completedSourceSubmissions"], result)
                    self.assert_pixel(settled["grazing"], [0, 0, 0])

    def run_model_reflection_quality_pair(self, entries, *, with_program=False, source_binding=None):
        rois = dict(MODEL_ROIS)
        if with_program or source_binding:
            rois["authorProgram"] = (28, 48)
        scope = f"source-{source_binding}" if source_binding else "mixed" if with_program else "only"
        identities = []
        for quality in ("enabled", "disabled"):
            with self.subTest(quality=quality):
                name = f"model-reflection-quality-{scope}-{quality}"
                result = self.run_case(1, capture=True, name=name, rois=rois, entries=entries,
                    extra_arguments=("-mwx.playback.quality", f"{{ sceneReflectionQuality = {quality}; }}"))
                work = self.evidence_root / name
                identity = json.loads((work / "identity.json").read_text())
                identities.append((identity["package"], identity["project"]))
                log = (work / "app.log").read_text()
                self.assertRegex(log, rf"phase=session-candidate [^\n]*reflectionQuality={quality}\b")

                event = self.settled_composition(work, log)

                pixels = result["pixels"]["scene-after-window.png"]
                enabled = quality == "enabled"
                if enabled:
                    red, green, blue = pixels["grazing"]["mean"]
                    self.assertGreater(red, 25, pixels["grazing"])
                    self.assertLessEqual(max(green, blue), PIXEL_TOLERANCE, pixels["grazing"])
                else:
                    self.assert_pixel(pixels["grazing"], [0, 0, 0])
                for roi, rgb in {"front": [0, 0, 0], "unoccludedBlue": [0, 0, 255],
                                 "historyRed": [255, 0, 0], "opaquePeer": [0, 100 if with_program else 255, 0],
                                 "exterior": [0, 0, 0]}.items():
                    self.assert_pixel(pixels[roi], rgb)
                rows = event["rows"]
                model = [r for r in rows if r["kind"] == "model-reflection" and r.get("layerID") == 10]
                self.assertEqual([r["slot"] for r in model], [6] if enabled else [], model)
                if enabled:
                    self.assertGreaterEqual(len(set(result["completedSourceSubmissions"])), 2, result)
                else:
                    self.assertFalse(result["completedSourceSubmissions"], result)
                if with_program or source_binding:
                    self.assert_pixel(pixels["authorProgram"], [255, 0, 0] if enabled else [0, 0, 0])
                if source_binding:
                    self.assertIn("source material encoded: layer=1 ", log)
                if with_program:
                    self.assertIn("phase=named-graph-output-publication layer=31 status=succeeded", log)
                    program = [r for r in rows if r["kind"] == "material" and r.get("layerID") == 1
                               and r.get("outcome") == "draw-encoded" and r.get("slot") == 3]
                    self.assertEqual(len(program), 1, program)
                    self.assertEqual(program[0]["source"]["logical"], "provider:sceneEnvironment")
                    if enabled:
                        self.assertEqual(program[0]["source"]["textureToken"], model[0]["source"]["textureToken"])
        self.assertEqual(len(identities), 2)
        self.assertEqual(identities[0], identities[1])

    def test_model_reflection_quality_skips_optional_history_for_same_authored_model(self):
        self.run_model_reflection_quality_pair(model_reflection_entries(1))

    def test_model_reflection_quality_clears_environment_without_losing_shared_authored_program(self):
        from script.tests.scene.test_scene_authored_environment_integration import fixture_entries as author_environment
        from script.tests.support.scene_named_model_shadow_fixture import named_fixture

        entries = model_reflection_entries(1, stem="model-reflector")
        scene = json.loads(entries["scene.json"])
        authored = author_environment(slot=3, shader_default=False)
        receiver = json.loads(authored.pop("scene.json"))["objects"][0]
        receiver.update(origin="28 48 0", size="20 20")
        receiver["effects"][0]["id"] = 100
        scene["objects"].insert(0, receiver)
        entries.update(authored)

        # The green model cannot finish its early draw plan until the hidden
        # effect provider publishes. No light or depth particle changes this order.
        named_scene, named_entries = named_fixture("forward-graph-neighbor")
        provider = next(layer for layer in named_scene["objects"] if layer["id"] == 31)
        scene["objects"].append(provider)
        peer = next(layer for layer in scene["objects"] if layer["id"] == 13)
        peer["dependencies"] = [31]
        material_path = "materials/opaque-green.json"
        material = json.loads(entries[material_path])
        material["passes"][0]["textures"] = ["_rt_imageLayerComposite_31_a"]
        entries[material_path] = json.dumps(material).encode()
        for path in ("models/provider.json", "materials/provider.json", "materials/green.png",
                     "effects/own_dim/effect.json", "materials/own_dim.json", "shaders/own_dim.vert",
                     "shaders/own_dim.frag"):
            entries[path] = named_entries[path]
        entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
        self.run_model_reflection_quality_pair(entries, with_program=True)

        # A raw named source makes the live-history depth prepass incomplete.
        # Its later model draw still shares the frame with the cleared Program.
        provider.pop("effects")
        entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
        name = "model-reflection-quality-late-raw-disabled"
        result = self.run_case(1, capture=True, name=name, entries=entries,
            rois={**MODEL_ROIS, "authorProgram": (28, 48)},
            extra_arguments=("-mwx.playback.quality", "{ sceneReflectionQuality = disabled; }"))
        work = self.evidence_root / name
        log = (work / "app.log").read_text()
        self.assertIn("phase=named-target-capture layer=31 status=succeeded", log)
        self.assertFalse(result["completedSourceSubmissions"], result)
        pixels = result["pixels"]["scene-after-window.png"]
        self.assert_pixel(pixels["authorProgram"], [0, 0, 0])
        self.assert_pixel(pixels["opaquePeer"], [0, 200, 0])
        rows = self.settled_composition(work, log)["rows"]
        bindings = [r["source"]["candidateIdentity"] for r in rows if r["kind"] == "material"
                    and r.get("layerID") == 1 and r.get("slot") == 3 and r.get("outcome") == "draw-encoded"]
        self.assertEqual(len(bindings), 1, bindings)
        self.assertIn("clearedSceneEnvironment(", bindings[0])

    def test_model_reflection_quality_clears_environment_in_authored_source_material(self):
        from script.tests.scene.test_scene_authored_environment_integration import fixture_entries as author_environment

        for binding in ("explicit", "default"):
            with self.subTest(binding=binding):
                entries = model_reflection_entries(1)
                scene = json.loads(entries["scene.json"])
                scene["objects"].insert(0, {"id": 1, "image": "models/environment-source.json",
                                            "origin": "28 48 0", "size": "20 20"})
                authored = author_environment(slot=3, shader_default=binding == "default")
                material = json.loads(authored["materials/environment.json"])
                material["passes"][0]["textures"][0] = "materials/albedo.png"
                entries["materials/environment-source.json"] = json.dumps(material).encode()
                entries["models/environment-source.json"] = json.dumps({"material": "materials/environment-source.json"}).encode()
                for path in ("materials/albedo.png", "shaders/own_environment.vert", "shaders/own_environment.frag"):
                    entries[path] = authored[path]
                entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
                self.run_model_reflection_quality_pair(entries, source_binding=binding)

    def test_lit_source_keeps_ambient_before_resized_reflection_history(self):
        entries = fixture_entries(1)
        scene = json.loads(entries["scene.json"])
        scene["general"]["ambientcolor"] = "0 0 1"
        entries["scene.json"] = json.dumps(scene).encode()
        material = json.loads(entries["materials/receiver.json"])
        material["passes"][0] = {
            "shader": "lit_source_history", "textures": ["materials/albedo.png"],
            "combos": {"LIGHTING": 1, "REFLECTION": 1}, "blending": "translucent",
            "depthtest": "disabled", "depthwrite": "disabled", "cullmode": "nocull",
        }
        entries["materials/receiver.json"] = json.dumps(material).encode()
        entries["materials/albedo.png"] = rgba_png((255, 255, 255))
        entries["shaders/lit_source_history.vert"] = b"""attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec2 v_TexCoord;
void main() { gl_Position = vec4(a_Position, 1.0); v_TexCoord = a_TexCoord; }
"""
        entries["shaders/lit_source_history.frag"] = b"""// [COMBO] {"combo":"LIGHTING","default":0}
// [COMBO] {"combo":"REFLECTION","default":0}
varying vec2 v_TexCoord;
uniform vec4 g_Color4;
uniform sampler2D g_Texture0; // {"label":"ui_editor_properties_albedo"}
uniform vec3 g_LightAmbientColor;
#if REFLECTION
uniform sampler2D g_Texture3; // {"hidden":true,"default":"_rt_MipMappedFrameBuffer"}
#endif
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord) * g_Color4;
    color.rgb *= g_LightAmbientColor;
#if REFLECTION
    color.rgb += vec3(texSample2DLod(g_Texture3, vec2(0.875, 0.5), 0.0).r, 0.0, 0.0);
#endif
    gl_FragColor = color;
}
"""
        result = self.run_case(1, capture=True, entries=entries, name="lit-source-resized-history",
            initial_snapshot="scene-resize-00-window.png", extra_arguments=(
                "--mwx-debug-scene-start-paused", "--mwx-debug-scene-resize-sequence", "2:0.8",
                "--mwx-debug-scene-after-snapshot-delay", "4", "-mwx.playback.quality",
                "{ sceneReflectionQuality = enabled; }"))
        pixels = result["pixels"]
        self.assert_pixel(pixels["scene-resize-00-window.png"]["receiver"], [0, 0, 255])
        self.assert_pixel(pixels["scene-after-window.png"]["receiver"], [255, 0, 255])


    def test_transparent_source_binds_layer_color_before_direct_and_local_composition(self):
        from script.tests.scene.test_scene_authored_environment_integration import fixture_entries as author_environment

        entries = model_reflection_entries(1)
        scene = json.loads(entries["scene.json"])
        scene["objects"][0:0] = [
            {"id": 60, "image": "models/util/solidlayer.json", "origin": "38 48 0",
             "size": "60 46", "color": "0 0 1"},
            {"id": 1, "image": "models/environment-source.json", "origin": "28 48 0",
             "size": "16 16", "color": "0.5 1 1", "alpha": 0.5},
            {"id": 2, "image": "models/environment-source.json", "origin": "52 48 0",
             "size": "16 16", "color": "0.25 1 1", "alpha": 0.75,
             "angles": "0 0 0.3", "scale": "-1 1 1",
             "effects": [{"id": 20, "file": "effects/transparent-tail/effect.json", "visible": True}]},
        ]
        authored = author_environment(slot=3, shader_default=True)
        material = json.loads(authored["materials/environment.json"])
        material["passes"][0].update(blending="translucent", alphawriting="default")
        material["passes"][0]["textures"][0] = "materials/albedo.png"
        material["passes"][0]["textures"][1] = "materials/orientation"
        normal_pixels = b"\xff\x30" * 16
        entries["materials/orientation.tex"] = (
            b"TEXV0005\0TEXI0001\0" + struct.pack("<7I", 8, 0, 4, 4, 4, 4, 0)
            + b"TEXB0001\0" + struct.pack("<5I", 1, 1, 4, 4, len(normal_pixels)) + normal_pixels
        )
        entries["materials/environment-source.json"] = json.dumps(material).encode()
        entries["models/environment-source.json"] = b'{"material":"materials/environment-source.json"}'
        entries["materials/albedo.png"] = authored["materials/albedo.png"]
        entries["shaders/own_environment.vert"] = b"""\
attribute vec3 a_Position;
attribute vec2 a_TexCoord;
uniform mat4 g_ModelMatrix;
uniform mat4 g_ViewProjectionMatrix;
uniform mat3 g_NormalModelMatrix;
uniform vec3 g_EyePosition;
varying vec3 v_SourceClip;
varying vec3 v_SourceFacts;
void main() {
    vec4 world = g_ModelMatrix * vec4(a_Position, 1.0);
    gl_Position = g_ViewProjectionMatrix * world;
    v_SourceClip = gl_Position.xyw;
    v_SourceFacts = vec3(world.x, g_EyePosition.z * (1.0 + 0.1 * a_TexCoord.y),
        (g_NormalModelMatrix * vec3(0.0, 0.0, 1.0)).z);
}
"""
        entries["shaders/own_environment.frag"] = (
            'uniform sampler2D g_Texture3; // {"hidden":true,"default":"_rt_MipMappedFrameBuffer"}\n'
            'uniform sampler2D g_Texture1; // {"mode":"normal","format":"rg88","combo":"HAS_ORIENTATION","formatcombo":true}\n'
            "uniform vec4 g_Color4;\nvarying vec3 v_SourceClip;\nvarying vec3 v_SourceFacts;\n"
            "void main(){float gain=0.25;\n"
            "#if !defined(PLATFORM_ANDROID) && SHADERVERSION == 69 && HAS_ORIENTATION && TEX1FORMAT == 8\n"
            "gain=texSample2D(g_Texture1,vec2(0.5)).r;\n"
            "#endif\n"
            "gain *= (v_SourceClip.x / v_SourceClip.z < -0.55 ? 0.5 : 1.0);\n"
            "gain *= (v_SourceFacts.x > 40.0 ? 0.75 : 1.0);\n"
            "gain *= step(1000.0, v_SourceFacts.y) * step(0.9, v_SourceFacts.z);\n"
            "gl_FragColor=texSample2D(g_Texture3,vec2(0.875,0.5))*g_Color4*vec4(gain,gain,gain,1); }\n"
        ).encode()
        entries["effects/transparent-tail/effect.json"] = b'{"passes":[{"material":"materials/transparent-tail.json"}]}'
        entries["materials/transparent-tail.json"] = (
            b'{"passes":[{"shader":"own_transparent_tail","blending":"normal","depthtest":"disabled",'
            b'"depthwrite":"disabled","cullmode":"nocull"}]}'
        )
        entries["shaders/own_transparent_tail.vert"] = authored["shaders/own_environment.vert"]
        entries["shaders/own_transparent_tail.frag"] = (
            "uniform sampler2D g_Texture0; varying vec2 v_TexCoord;\n"
            "void main(){vec4 color=texSample2D(g_Texture0,v_TexCoord);color.a=0.5;gl_FragColor=color;}\n"
        ).encode()
        entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
        rois = {"direct": (28, 48), "local": (52, 48), "background": (14, 48)}
        for quality in ("enabled", "disabled"):
            name = f"transparent-layer-color-{quality}"
            with self.subTest(quality=quality):
                result = self.run_case(1, capture=True, entries=entries, rois=rois, name=name,
                    material_input_path="materials/environment-source.json",
                    extra_arguments=("-mwx.playback.quality", f"{{ sceneReflectionQuality = {quality}; }}"))
                work = self.evidence_root / name
                log = (work / "app.log").read_text()
                self.assertIn("source material encoded: layer=1 ", log)
                self.assertIn("source material encoded: layer=2 ", log)
                settled = self.settled_composition(work, log)
                self.assertTrue(any(row.get("layerID") == 2 and row["kind"] == "material"
                                    and row.get("outcome") == "draw-encoded" for row in settled["rows"]))
                enabled = quality == "enabled"
                self.assertEqual(bool(result["completedSourceSubmissions"]), enabled)
                pixels = result["pixels"]["scene-after-window.png"]
                self.assert_pixel(pixels["direct"], [32 if enabled else 0, 0, 127])
                self.assert_pixel(pixels["local"], [24 if enabled else 0, 0, 127])
                self.assert_pixel(pixels["background"], [0, 0, 255])

    def test_user_albedo_keeps_reflection_when_named_fallback_is_not_selected(self):
        source_root = REPO / "MyWallpaperX/Core/SteamWorkshopScene"
        for relative in (
            "Resources/Textures/ScenePreparedStaticModelResources.swift",
            "Runtime/Session/SceneDesktopWallpaperHost+Launch.swift",
            "Runtime/Session/SceneDesktopWallpaperSession+UserTextures.swift",
            "Rendering/Frame/SceneMetalRenderer+StaticModels.swift",
            "Rendering/Frame/SceneMetalRenderer+SceneDrawing.swift",
            "Rendering/Frame/SceneMetalRenderer+OrderedLayerEncoding.swift",
            "Rendering/Dependencies/SceneDependencyRenderPlan+StaticModel.swift",
        ):
            path = source_root / relative
            self.source_identity[str(path)] = sha256(path)
        project = {"type": "scene", "file": "scene.json", "general": {"properties": {
            "pickedAlbedo": {"type": "scenetexture", "value": ""}}}}
        arguments = ("--mwx-debug-scene-start-paused", "--mwx-debug-scene-resize-sequence", "2:0.8",
                     "--mwx-debug-scene-after-snapshot-delay", "4")
        cold, warm = "scene-resize-00-window.png", "scene-after-window.png"
        reference = None
        for fallback in ("asset", "named"):
            with self.subTest(fallback=fallback):
                entries = model_reflection_entries(1)
                material = json.loads(entries["materials/receiver.json"])
                material["passes"][0]["usertextures"] = ["pickedAlbedo"]
                if fallback == "named":
                    material["passes"][0]["textures"][0] = "_rt_imageLayerComposite_71_a"
                    scene = json.loads(entries["scene.json"])
                    for layer in scene["objects"]:
                        if layer.get("model", "").startswith("models/receiver-"):
                            layer["dependencies"] = [71]
                    scene["objects"].append({"id": 71, "image": "models/util/solidlayer.json",
                        "origin": "0 0 0", "size": "4 4", "color": "0 0 0", "visible": False})
                    entries["scene.json"] = json.dumps(scene, sort_keys=True).encode()
                entries["materials/receiver.json"] = json.dumps(material, sort_keys=True).encode()
                name = f"model-user-reflection-{fallback}"
                result = self.run_case(1, capture=True, name=name, entries=entries,
                    rois=MODEL_ROIS, extra_arguments=arguments, initial_snapshot=cold,
                    project=project, user_texture_files={"pickedAlbedo": rgba_png((0, 0, 0))})
                preview = (self.evidence_root / name / "evidence/scene-preview.log").read_text()
                self.assertIn("sceneUserTextureStraightAlbedoLoadedCount: 1", preview)
                log = (self.evidence_root / name / "app.log").read_text()
                if fallback == "named":
                    self.assertNotRegex(log, r"phase=named-target-capture layer=71 .*status=succeeded")
                first, settled = result["pixels"][cold], result["pixels"][warm]
                self.assertEqual(first["size"], settled["size"])
                self.assertNotEqual(first["size"], result["pixels"]["scene-ready-window.png"]["size"])
                self.assert_pixel(first["grazing"], [0, 0, 0])
                for row in (first, settled):
                    for roi, rgb in {"front": [0, 0, 0], "unoccludedBlue": [0, 0, 255],
                        "historyRed": [255, 0, 0], "opaquePeer": [0, 255, 0],
                        "exterior": [0, 0, 0]}.items():
                        self.assert_pixel(row[roi], rgb)
                self.assertGreaterEqual(len(set(result["completedSourceSubmissions"])), 2, result)
                red, green, blue = settled["grazing"]["mean"]
                self.assertGreater(red, 25, settled["grazing"])
                self.assertLessEqual(max(green, blue), PIXEL_TOLERANCE, settled["grazing"])
                if reference is not None:
                    for actual, expected in zip(settled["grazing"]["mean"], reference, strict=True):
                        self.assertAlmostEqual(actual, expected, delta=PIXEL_TOLERANCE)
                reference = settled["grazing"]["mean"]

    def test_model_reflection_quality_disabled_capture_off_drawable_remains_legal(self):
        name = "model-reflection-quality-disabled-capture-off"
        result = self.run_case(1, capture=False, name=name, entries=model_reflection_entries(1),
            extra_arguments=("-mwx.playback.quality", "{ sceneReflectionQuality = disabled; }"))
        log = (self.evidence_root / name / "app.log").read_text()
        self.assertRegex(log, r"phase=session-candidate [^\n]*reflectionQuality=disabled\b")
        self.assertRegex(log, r"phase=session-first-frame [^\n]*gpu=completed")
        self.assertFalse(result["completedSourceSubmissions"], result)

    def test_stock_generic2_uses_ambient_and_legacy_point_response(self):
        cases = (
            ("ambient", "point", 80, False, None, (41, 20, 0)),
            ("legacy-point", "point", 200, False, None, (85, 59, 32)),
            ("renamed", "point", 200, True, None, (85, 59, 32)),
            ("modern-point", "lpoint", 200, False, None, (41, 20, 0)),
            ("author-shader", "point", 200, False, "generic2.frag", (102, 51, 0)),
            ("author-include", "point", 200, False, "common_fragment.h", (102, 51, 0)),
        )
        for name, kind, radius, renamed, override, expected in cases:
            with self.subTest(name=name):
                model, material, texture = (
                    ("models/plate.mdl", "materials/paint.json", "materials/base.png") if renamed
                    else ("models/card.mdl", "materials/glaze.json", "materials/white.png")
                )
                model_id, light_id = (843, 976) if renamed else (81, 97)
                scene = {"version": 3, "general": {
                    "orthogonalprojection": {"width": CANVAS[0], "height": CANVAS[1]},
                    "ambientcolor": ".2 .4 .8", "skylightcolor": ".6 .4 0", "lightconfig": {"point": 1},
                    "clearenabled": True, "clearcolor": "0 0 0", "hdr": False, "bloom": False,
                }, "objects": [
                    {"id": model_id, "model": model, "origin": "80 48 0", "perspective": False},
                    {"id": light_id, "light": kind, "origin": "80 48 100", "radius": radius, "intensity": .5},
                ]}
                render_pass = {"shader": "generic2", "textures": [texture], "combos": {"LIGHTING": 0},
                    "constantshadervalues": {"Color": ".4 .2 0"} if not renamed
                        else {"Color": "0.400 2e-1 0.0", "Metal": 0, "Light": 0, "Rough": 0},
                    "blending": "normal", "cullmode": "nocull"}
                vertices = [((x, y, 0), (0., 0., 1.), (1., 0., 0., 1.), (0., 0.))
                            for x, y in ((-24., -24.), (24., -24.), (24., 24.), (-24., 24.))]
                entries = {"scene.json": json.dumps(scene).encode(),
                    material: json.dumps({"passes": [render_pass]}).encode(), texture: rgba_png((255, 255, 255)),
                    model: build_model(vertices=vertices, indices=(0, 1, 2, 0, 2, 3),
                        bounds=(-24., -24., 0., 24., 24., 0.), material=material.encode())}
                if override:
                    source = f"shaders/{override}"
                    stock = REPO / "MyWallpaperX/Resources/SceneStockAssets.bundle/assets" / source
                    entries[source] = stock.read_bytes() + b"\n// Local shader source.\n"
                result = self.run_case(0, capture=True, name=f"generic2-{name}", entries=entries,
                    rois={"surface": (80, 48)}, material_input_path=material)
                self.assert_pixel(result["pixels"]["scene-after-window.png"]["surface"], expected)

    def test_capture_off_product_drawable_remains_legal(self):
        # SceneDebugFrameCapture.configure forces framebufferOnly=false only
        # with evidence-dir. This run exercises the product demand predicate.
        self.run_case(1, capture=False)


if __name__ == "__main__":
    unittest.main()
