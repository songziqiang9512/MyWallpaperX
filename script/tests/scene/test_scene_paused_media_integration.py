"""A decoded current media cover reaches frozen frames without replaying the VM.

The owned inputs cover ready/unavailable publication and paused screen addition.
Ordered receipts place the terminal publication after the initial readback and,
for screen addition, after a newer unconsumed input and installation.
"""
from pathlib import Path
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import tempfile
import unittest
import zlib

from script.web.web_benchmark_capture import png_rgb_pixels
from script.tests.scene.test_scene_composition_authored_order_integration import encoded
from script.tests.scene.test_scene_fullscreen_visibility_integration import app_hashes, file_hashes
from script.tests.support.scene_pkg_fixture import make_package


ROOT = Path(__file__).resolve().parents[3]
SOURCE_PATHS = [ROOT / path for path in (
    "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner.swift",
    "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner+MediaThumbnail.swift",
    "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner+EvidenceSchedule.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Resources/Providers/SceneMediaThumbnailTextureStore.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalView.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfacePreparation.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceSubmission.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceTeardown.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneBaseMaterialProviderBindingCompiler.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptVectorCandidateCatalog.swift",
    "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptVectorProgram.swift",
    "script/tests/scene/test_scene_composition_authored_order_integration.py",
    "script/tests/scene/test_scene_fullscreen_visibility_integration.py",
    "script/tests/support/scene_pkg_fixture.py",
    "script/web/web_benchmark_capture.py",
)] + [Path(__file__).resolve()]
PROTOCOL = {"canvas": [256, 256], "surfaces": 2, "requestedDurationSeconds": 6,
            "pausedDecodeDelaySeconds": 2, "centerRGB": [0, 255, 255],
            "channelTolerance": 4, "minimumGreenPixels": 20,
            "minimumCoverPixels": 1000,
            "initialCapture": "scene-ready-window.png", "finalCapture": "scene-after-window.png",
            "evidenceBoundary": "selected surface pixels; both surfaces completion; no official parity"}
SCRIPT = """let visible=false;
let events=0;
let updates=0;
export function mediaPlaybackChanged(event) {
    if(++events!==1) throw Error('paused-media-event-replayed');
    visible=event.state===1;
}
export function update(value) {
    if(++updates>1 && engine.frametime===0) throw Error('paused-media-update-replayed');
    return visible;
}
"""


def png(rgba):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 32, 32, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\0" + bytes(rgba) * 32) * 32)) + chunk(b"IEND", b""))


def fixture_entries():
    scene = {"version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256},
                                       "clearcolor": "0 0 0"}, "objects": [
        {"id": 11, "name": "Owned current media cover", "image": "models/own_cover.json",
         "origin": "128 128 0", "size": "64 64"},
        {"id": 30, "name": "Once-only media callback peer", "image": "models/own_solid.json",
         "origin": "192 184 0", "size": "16 16", "color": "0 1 0",
         "visible": {"value": False, "script": SCRIPT}}]}
    return {"type": "scene", "file": "scene.json"}, {
        "scene.json": encoded(scene),
        "models/own_cover.json": encoded({"material": "materials/own_cover.json"}),
        "models/own_solid.json": encoded({"solidlayer": True, "width": 256, "height": 256}),
        "materials/own_cover.json": encoded({"passes": [{"shader": "genericimage",
            "textures": ["materials/own_red.png"],
            "usertextures": [{"type": "system", "name": "$mediaThumbnail"}]}]}),
        "materials/own_red.png": png((255, 0, 0, 255))}


def measure(path):
    decoded = png_rgb_pixels(path)
    if decoded is None:
        raise AssertionError(f"invalid capture: {path}")
    width, height, rows = decoded
    green = sum(row[x] <= 4 and row[x + 1] >= 251 and row[x + 2] <= 4
                for row in rows for x in range(0, width * 3, 3))
    cyan = sum(row[x] <= 4 and row[x + 1] >= 251 and row[x + 2] >= 251
               for row in rows for x in range(0, width * 3, 3))
    red = sum(row[x] >= 251 and row[x + 1] <= 4 and row[x + 2] <= 4
              for row in rows for x in range(0, width * 3, 3))
    return {"dimensions": [width, height], "centerRGB": list(rows[height // 2][width // 2 * 3:width // 2 * 3 + 3]),
            "greenCount": green, "cyanCount": cyan, "redCount": red}


class ScenePausedMediaIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        executable = os.environ.get("MWX_SCENE_INTEGRATION_APP")
        if not executable:
            raise unittest.SkipTest("requires an explicitly frozen Debug executable")
        cls.app = Path(executable).resolve(strict=True)
        cls.frozen_app_hashes = app_hashes(cls.app)

    def run_scene(self, paused, *, reject_once=False, malformed=False, hot_add=False):
        self.assertEqual(app_hashes(self.app), self.frozen_app_hashes)
        self.assertTrue(all(path.is_file() for path in SOURCE_PATHS), SOURCE_PATHS)
        with tempfile.TemporaryDirectory(prefix="mwx-paused-media-") as temporary:
            root = Path(temporary)
            content, home, evidence = root / "content", root / "home", root / "evidence"
            content.mkdir(); home.mkdir()
            project, entries = fixture_entries()
            (content / "project.json").write_bytes(encoded(project))
            (content / "scene.pkg").write_bytes(make_package(list(entries.items())))
            (content / "cover.png").write_bytes(b"OWNED MALFORMED COVER" if malformed else png((0, 255, 255, 255)))
            inputs = (content / "project.json", content / "scene.pkg", content / "cover.png")
            command = [str(self.app), "--mwx-debug-scene-root", str(content),
                "--mwx-debug-scene-duration", "8" if hot_add else "6",
                "--mwx-debug-scene-evidence-dir", str(evidence),
                "--mwx-debug-scene-media-thumbnail", "cover.png", "--mwx-debug-scene-media-playback-state", "1"]
            if paused:
                command.append("--mwx-debug-scene-start-paused")
            env = os.environ.copy()
            for key in tuple(env):
                if key.startswith("MWX_SCENE_DEBUG_"):
                    env.pop(key)
            env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), MWX_SCENE_DEBUG_SURFACE_COUNT="2",
                       MWX_SCENE_GENERIC_SHADER_CACHE=str(root / "shader-cache"))
            if paused:
                env["MWX_SCENE_DEBUG_MEDIA_THUMBNAIL_DELAY"] = "2"
            if hot_add:
                next_cover = content / "next-cover.png"
                next_cover.write_bytes(png((0, 0, 255, 255)))
                inputs += (next_cover,)
                command += ["--mwx-debug-scene-media-thumbnail-sequence-json",
                    '[{"path":"next-cover.png","delay":0.25}]',
                    "--mwx-debug-scene-after-snapshot-delay", "6"]
                env.update(MWX_SCENE_DEBUG_MEDIA_THUMBNAIL_DELAY="4",
                           MWX_SCENE_DEBUG_SURFACE_INITIAL_INDICES="0",
                           MWX_SCENE_DEBUG_SURFACE_TARGET_INDICES="0,1",
                           MWX_SCENE_DEBUG_SURFACE_REBUILD_AFTER="1.5")
            if reject_once:
                env["MWX_SCENE_DEBUG_REJECT_PREPARED_FRAME_ONCE"] = "0"
            expected = [255, 0, 0] if malformed else PROTOCOL["centerRGB"]
            identity = {"command": command, "paused": paused, "rejectOnce": reject_once,
                "malformed": malformed, "hotAdd": hot_add,
                "protocol": dict(PROTOCOL, centerRGB=expected,
                    initialSurfaces=1 if hot_add else 2,
                    requestedDurationSeconds=8 if hot_add else 6,
                    pausedDecodeDelaySeconds=4 if hot_add else 2),
                "debugEnvironment": {key: value for key, value in env.items() if key.startswith("MWX_SCENE_DEBUG_")},
                "appSHA256": self.frozen_app_hashes, "inputSHA256": file_hashes(inputs),
                "sourceSHA256": file_hashes(SOURCE_PATHS),
                "entrySHA256": {name: hashlib.sha256(data).hexdigest() for name, data in entries.items()}}
            (root / "prerun.json").write_bytes(encoded(identity))
            log, ordered_log, pixels = "", "", {}
            try:
                result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=60)
                log = result.stdout + result.stderr
                ordered_log = result.stderr
                identity["returncode"] = result.returncode
                self.assertEqual(result.returncode, 0, log[-6000:])
                self.assertNotRegex(log, r"failure=exception|paused-media-(?:event|update)-replayed|phase=launch-failed")
                self.assertRegex(log, rf"phase=ready [^\n]*surfaces={1 if hot_add else 2} ")
                self.assertIn("phase=stopped surfacesBefore=2 surfacesAfter=0", log)
                self.assertIn("gpuDrained=true", log)
                self.assertIn("phase=media-playback-published state=1", log)
                self.assertEqual(len(re.findall(r"target=layer\(layerID: 30,[^\n]*event=mediaPlaybackChanged generation=1 state=1 ", log)), 1)
                self.assertRegex(log, r"target=layer\(layerID: 30,[^\n]*callback=completed type=bool ")
                flag = "false" if malformed else "true"
                ready_events = list(re.finditer(
                    rf"MWX media thumbnail store: phase=ready generation=1 hasColor={flag} hasPreserved={flag}", ordered_log))
                self.assertEqual(len(ready_events), 1, log[-6000:])
                if hot_add:
                    self.assert_hot_add(ordered_log, evidence, ready_events[0])
                self.assertNotRegex(log, r"phase=snapshot-failed reason=(ready|after) ")
                for reason, name in (("ready", PROTOCOL["initialCapture"]), ("after", PROTOCOL["finalCapture"])):
                    with self.subTest(paused=paused, capture=name):
                        snapshot = re.search(rf"phase=snapshot reason={reason} request=(\d+) source=metal ", ordered_log)
                        self.assertIsNotNone(snapshot, log[-6000:])
                        # Metal encodes the pixels before the asynchronous PNG write completes.
                        if hot_add and reason == "after":
                            # Request IDs are per surface and may repeat after a
                            # screen addition. The uniquely named Metal capture
                            # and its first-cover pixels identify the late result.
                            self.assertGreater(snapshot.start(), ready_events[0].end(), log[-6000:])
                            before_cover = False
                        else:
                            encoded_at = ordered_log.index(f"phase=snapshot-encoded request={snapshot[1]} ")
                            before_cover = encoded_at < ready_events[0].start()
                            self.assertEqual(before_cover, paused and reason == "ready", log[-6000:])
                        fallback = before_cover or malformed
                        color = [255, 0, 0] if fallback else expected
                        sample = pixels[name] = measure(evidence / name)
                        self.assertTrue(all(abs(a - b) <= PROTOCOL["channelTolerance"]
                            for a, b in zip(sample["centerRGB"], color)), sample)
                        self.assertGreater(sample["greenCount"], PROTOCOL["minimumGreenPixels"], sample)
                        self.assertGreater(sample["redCount" if fallback else "cyanCount"],
                                           PROTOCOL["minimumCoverPixels"], sample)
                completed = [tuple(map(int, row)) for row in re.findall(
                    r"state=completed frame=(\d+) surface=(\d+) gpu=completed", log)]
                surfaces = {surface for _, surface in completed}
                self.assertEqual(len(surfaces), 2, log[-6000:])
                if paused:
                    self.assertTrue(completed and all(frame == 0 for frame, _ in completed), completed)
                    self.assertIn("phase=frame-driver-start paused=true", log)
                    self.assertNotIn("phase=frame-driver-start paused=false", log)
                    # Product readiness and completion are both NSLog events;
                    # preserve stderr order instead of concatenated stream order.
                    redrawn = {int(surface) for surface in re.findall(
                        r"state=completed frame=0 surface=(\d+) gpu=completed",
                        ordered_log[ready_events[-1].end():])}
                    self.assertEqual(redrawn, surfaces, log[-6000:])
                rejected = re.findall(r"state=rejected frame=0 surface=(\d+) totalSurfaces=2", ordered_log)
                self.assertEqual(len(rejected), 1 if reject_once else 0, log[-6000:])
                if reject_once:
                    self.assertIn(int(rejected[0]), redrawn)
                self.assertEqual(file_hashes(inputs), identity["inputSHA256"])
                self.assertEqual(file_hashes(SOURCE_PATHS), identity["sourceSHA256"])
                self.assertEqual(app_hashes(self.app), self.frozen_app_hashes)
                return pixels
            except subprocess.TimeoutExpired as error:
                log = "".join(value.decode(errors="replace") if isinstance(value, bytes) else value or ""
                              for value in (error.stdout, error.stderr))
                ordered_log = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) else error.stderr or ""
                identity["failure"] = "subprocess-timeout"
                raise
            finally:
                identity.update(appSHA256After=app_hashes(self.app), inputSHA256After=file_hashes(inputs),
                                sourceSHA256After=file_hashes(SOURCE_PATHS))
                (root / "identity.json").write_bytes(encoded(identity))
                (root / "pixels.json").write_bytes(encoded(pixels))
                (root / "app.log").write_text(log)
                (root / "app.stderr.log").write_text(ordered_log)
                if destination := os.environ.get("MWX_SCENE_INTEGRATION_EVIDENCE"):
                    saved = Path(destination) / self._testMethodName / ("paused" if paused else "control")
                    saved.mkdir(parents=True, exist_ok=True)
                    for name in ("content", "evidence"):
                        if (root / name).exists():
                            shutil.copytree(root / name, saved / name, dirs_exist_ok=True)
                    for path in root.glob("*.json"):
                        shutil.copy2(path, saved / path.name)
                    for path in root.glob("*.log"):
                        shutil.copy2(path, saved / path.name)

    def assert_hot_add(self, log, evidence, ready):
        next_input = re.search(
            r"phase=media-sequence-step index=0 action=path accepted=true artGeneration=2 ", log)
        installed = re.search(
            r"phase=surface-preparation [^\n]*state=adopted-or-discarded [^\n]*installed=1", log)
        self.assertIsNotNone(next_input, log[-6000:])
        self.assertIsNotNone(installed, log[-6000:])
        self.assertLess(next_input.end(), installed.start(), log[-6000:])
        self.assertLess(installed.end(), ready.start(), log[-6000:])
        self.assertNotRegex(log, r"MWX media thumbnail store: phase=ready generation=2 ")
        self.assertIn("phase=surface-reconciliation state=triggered surfaces=1", log)
        before, settled = (json.loads((evidence / f"surface-rebuild-{stage}.json").read_text())
                           for stage in ("before", "settled"))
        self.assertTrue(before["sessionID"] and before["requestID"])
        for key in ("sessionID", "requestID", "committedFrameIndex", "committedGeneration"):
            self.assertEqual(before[key], settled[key], key)
        self.assertEqual(before["committedFrameIndex"], 0)
        self.assertTrue(before["isPlaybackPaused"] and settled["isPlaybackPaused"])
        old, new = before["surfacesByDisplay"], settled["surfacesByDisplay"]
        self.assertEqual(len(old), 1)
        self.assertEqual(len(new), 2)
        self.assertTrue(old.keys() < new.keys())
        for display, row in old.items():
            for key in ("surfaceIdentity", "windowNumber"):
                self.assertEqual(row[key], new[display][key])
        self.assertEqual({row["simulationFrameIndex"] for row in new.values()}, {0})
        completed_displays = set(re.findall(
            r"state=completed frame=0 surface=(\d+) gpu=completed", log[ready.end():]))
        self.assertEqual(completed_displays, new.keys(), log[-6000:])

    def test_cover_finishes_on_frozen_frame_when_add_screen_follows_a_newer_input(self):
        self.run_scene(True, hot_add=True)

    def test_current_cover_reaches_both_paused_surfaces_without_media_vm_replay(self):
        control = self.run_scene(False)[PROTOCOL["finalCapture"]]
        paused = self.run_scene(True)[PROTOCOL["finalCapture"]]
        for key in ("dimensions", "cyanCount"):
            self.assertEqual(paused[key], control[key], (paused, control))

    def test_late_cover_recovers_a_rejected_surface_without_media_vm_replay(self):
        self.run_scene(True, reject_once=True)

    def test_unavailable_cover_redraws_both_paused_surfaces_to_authored_fallback(self):
        self.run_scene(True, malformed=True)
