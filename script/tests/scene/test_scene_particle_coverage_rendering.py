#!/usr/bin/env python3
"""Real Runtime geometry and independent hardware A2C/material readback."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_particle_material_coverage import (
    BASE_HARNESS, NO_TIMESTAMP_OBSERVATION_SUPPORT, SWIFT_SOURCES,
)


FIXTURE = Path(__file__).resolve().parents[1] / "fixtures/scene/particles/SceneParticleCoverageRenderingHarness.swift"
COVERAGE_MAIN = r'''
    static func main() throws {
        try printJSON(SceneParticleCoverageRenderingHarness.run())
    }

'''


class SceneParticleCoverageRenderingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if not swiftc:
            raise unittest.SkipTest("swiftc is unavailable")
        temporary = tempfile.TemporaryDirectory(prefix="mwx-particle-coverage-rendering-")
        cls.addClassCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        source = BASE_HARNESS.read_text()
        start = source.index("    static func main() throws {")
        end = source.index("    static func renderDescriptor(", start)
        harness = directory / BASE_HARNESS.name
        harness.write_text(NO_TIMESTAMP_OBSERVATION_SUPPORT + source[:start] + COVERAGE_MAIN + source[end:])
        binary = directory / "coverage-rendering"
        compilation = subprocess.run([
            swiftc, "-D", "DEBUG", *(str(path) for path in SWIFT_SOURCES), str(harness),
            str(FIXTURE), str(FIXTURE.with_name("SceneParticleOffscreenReadbackHarness.swift")),
            "-framework", "Metal", "-framework", "CoreGraphics", "-framework", "ImageIO",
            "-module-cache-path", str(directory / "module-cache"), "-o", str(binary),
        ], capture_output=True, text=True)
        if compilation.returncode:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run([str(binary)], capture_output=True, text=True,
            env={**os.environ, "MWX_SCENE_PARTICLE_COMPONENT_OBSERVATION": "1"})
        if completed.returncode:
            raise RuntimeError(completed.stderr)
        cls.result = json.loads(completed.stdout)

    @staticmethod
    def pixels(row: dict[str, object]) -> list[list[int]]:
        values = row["actual"]
        return [values[index:index + 4] for index in range(0, len(values), 4)]

    def test_texture_and_particle_alpha_each_act_once_against_hardware_coverage(self) -> None:
        rows = self.result["coverage"]
        self.assertEqual(self.result["sampleCount"], 1)
        self.assertEqual(len(rows), 16, "Eight real Sprite alpha pairs with both depth attachment states")
        for row in rows:
            with self.subTest(texture=row["textureAlpha"], particle=row["particleAlpha"], depth=row["depth"]):
                self.assertTrue(row["encoded"], row)
                self.assertTrue(row["completed"], row)
                self.assertEqual(len(row["actual"]), 64 * 4)
                self.assertLessEqual(row["maximumByteError"], 1, row)

    def test_transparent_inputs_preserve_destination_and_opaque_inputs_preserve_rgb(self) -> None:
        for row in self.result["coverage"]:
            if row["textureAlpha"] == 0 or row["particleAlpha"] == 0:
                expected = [16, 24, 40, 102]
            elif row["textureAlpha"] == 255 and row["particleAlpha"] == 1:
                # (240,80,32) * particle RGB(.5,.75,1.25) * overbright1.2.
                expected = [144, 72, 48, 255]
            else:
                continue
            with self.subTest(texture=row["textureAlpha"], particle=row["particleAlpha"], depth=row["depth"]):
                for pixel in self.pixels(row):
                    self.assertEqual(pixel, expected)

    def test_covered_fragments_keep_straight_rgb_and_alpha_to_one(self) -> None:
        # Coverage decisions remain GPU-defined. Every stored pixel must be
        # untouched clear or full straight RGB, never alpha-attenuated RGB.
        allowed = ([16, 24, 40, 102], [144, 72, 48, 255])
        for row in self.result["coverage"]:
            with self.subTest(texture=row["textureAlpha"], particle=row["particleAlpha"], depth=row["depth"]):
                for pixel in self.pixels(row):
                    self.assertIn(pixel, allowed)

    def test_requested_multisampling_resolves_real_particle_coverage(self) -> None:
        rows = self.result["multisample"]
        if not rows:
            self.skipTest("device does not support tested multisample counts")
        for samples in {row["samples"] for row in rows}:
            for pixel_format in {"sdr", "float"}:
                with self.subTest(samples=samples, pixel_format=pixel_format):
                    cases = {row["textureAlpha"]: row for row in rows
                             if (row["samples"], row["format"]) == (samples, pixel_format)}
                    self.assertEqual(set(cases), {0, 128, 255})
                    for case in cases.values():
                        self.assertTrue(case["encoded"] and case["completed"], case)
                        self.assertLessEqual(case["maximumByteError"], 1, case)
                    self.assertEqual({tuple(p) for p in self.pixels(cases[0])}, {(16, 24, 40, 102)})
                    self.assertEqual({tuple(p) for p in self.pixels(cases[255])}, {(144, 72, 48, 255)})
                    self.assertTrue(all(102 < p[3] < 255 for p in self.pixels(cases[128])))

    def test_existing_translucent_and_additive_particles_keep_pma_output(self) -> None:
        rows = self.result["ordinary"]
        self.assertEqual(len(rows), 4)
        expected = {"translucent": [66, 43, 43, 162], "additive": [72, 52, 59, 162]}
        for row in rows:
            with self.subTest(mode=row["mode"], depth=row["depth"]):
                self.assertTrue(row["encoded"])
                self.assertTrue(row["completed"])
                self.assertLessEqual(row["maximumByteError"], 1, row)
                for pixel in self.pixels(row):
                    for actual, value in zip(pixel, expected[row["mode"]], strict=True):
                        self.assertAlmostEqual(actual, value, delta=1)

    def test_unrequested_coverage_pso_rejects_only_coverage_draw(self) -> None:
        rows = self.result["missing"]
        self.assertEqual(len(rows), 2)
        for row in rows:
            with self.subTest(depth=row["depth"]):
                self.assertTrue(row["unpreparedCoverageAttempted"])
                self.assertFalse(row["unpreparedCoverageEncoded"], row)
                self.assertTrue(row["encoded"], "Healthy PMA draw must still encode on the same encoder")
                self.assertTrue(row["completed"])
                self.assertLessEqual(row["maximumByteError"], 1, row)

    def test_shared_depth_attachment_does_not_change_no_depth_coverage(self) -> None:
        rows = self.result["coverage"]
        plain = {(row["textureAlpha"], row["particleAlpha"]): row for row in rows if not row["depth"]}
        shared = {(row["textureAlpha"], row["particleAlpha"]): row for row in rows if row["depth"]}
        self.assertEqual(len(plain), 8)
        self.assertEqual(plain.keys(), shared.keys())
        for key, row in plain.items():
            with self.subTest(alpha_pair=key):
                self.assertEqual(row["actual"], shared[key]["actual"])

    def test_runtime_live_rope_is_distinct_from_per_particle_trail_history(self) -> None:
        rows = {row["name"]: row for row in self.result["runtime"]}
        for name, live, instances, history in (
            ("acuteOpaque", 4, 21, False), ("zeroSpan", 4, 0, False),
            ("singleRope", 1, 0, False), ("movingSpriteTrail", 1, 1, False),
        ):
            with self.subTest(name=name):
                fact = rows[name]["facts"][0]
                self.assertEqual((fact["liveParticles"], fact["instances"], fact["history"]),
                                 (live, instances, history), fact)
                self.assertTrue(fact["requiredCoverage"], fact)
        trail = rows["movingRopeTrail"]
        fact = trail["facts"][0]
        self.assertEqual(fact["liveParticles"], 1)
        self.assertTrue(fact["history"])
        self.assertTrue(fact["inheritsNativeSceneCamera"])
        self.assertGreater(fact["instances"], 1)
        self.assertGreater(trail["changedPixels"], 0)
        for name in ("zeroSpan", "singleRope"):
            self.assertEqual(rows[name]["vertexCount"], 0)
            self.assertEqual(rows[name]["changedPixels"], 0)
            self.assertEqual(rows[name]["encoded"], [False])

    def test_runtime_material_draws_match_independent_hardware_coverage(self) -> None:
        rows = self.result["runtime"]
        self.assertEqual(len(rows), 24)
        for row in rows:
            with self.subTest(name=row["name"]):
                self.assertTrue(row["completed"], row)
                self.assertTrue(row["verticesFinite"], row)
                self.assertLessEqual(row["maximumByteError"], 1, row)
                for fact in row["facts"]:
                    self.assertEqual(fact["textureExtent"], [4, 16])
                    self.assertEqual(fact["actualRenderer"], fact["renderer"], fact)
                    self.assertEqual(fact["usesSceneCamera"], fact["renderer"] == "sprite", fact)
        for name in ("acutePartial", "acuteParticleZero", "acuteTextureZero"):
            row = next(row for row in rows if row["name"] == name)
            self.assertTrue(row["encoded"][0])
            self.assertLessEqual(set(row["histogram"]), {"16,24,40,102", "96,160,224,255"})
            if name != "acutePartial":
                self.assertEqual(row["changedPixels"], 0, row)

    def test_real_rope_joins_and_frozen_node_interiors_survive_the_production_vertex(self) -> None:
        rows = {row["name"]: row for row in self.result["runtime"]}
        rope = rows["acuteOpaque"]
        self.assertEqual(rope["vertexCount"], 21 * 4)
        self.assertLessEqual(rope["maximumJoinGapPixels"], 0.002)
        self.assertGreater(rope["changedPixels"], 0)
        for pixel in rope["nodePixels"]:
            self.assertEqual(pixel, [96, 160, 224, 255])
        self.assertEqual(rope["outsidePixels"], [[16, 24, 40, 102]] * 2)
        for name in ("renamedRibbon", "movingRopeTrail", "rope-back", "rope-backMirror",
                     "rope-noCullMirror", "ropetrail-back", "ropetrail-backMirror", "ropetrail-noCullMirror"):
            with self.subTest(name=name):
                self.assertLessEqual(rows[name]["maximumJoinGapPixels"], 0.002)
        renamed = rows["renamedRibbon"]
        self.assertEqual(renamed["histogram"], rope["histogram"])
        self.assertEqual(renamed["vertexBounds"], rope["vertexBounds"])
        self.assertEqual(renamed["nodePixels"], rope["nodePixels"])
        bounds = rows["movingSprite"]["vertexBounds"]
        # Authored size16 becomes ABI size8, spanning quad X[-.5,.5].
        # Aspect4/16 makes height32; the 128x96 logical canvas and target
        # have the same extent, so neither axis gains a raster scale.
        self.assertAlmostEqual(bounds[2] - bounds[0], 8, delta=0.001)
        self.assertAlmostEqual(bounds[3] - bounds[1], 32, delta=0.001)

    def test_authored_back_cull_and_no_cull_use_the_real_mirrored_geometry(self) -> None:
        rows = {row["name"]: row for row in self.result["runtime"]}
        for renderer in ("rope", "ropetrail", "spritetrail", "sprite"):
            for suffix, cull, mirrored in (("back", "back", False), ("backMirror", "back", True),
                                           ("noCullMirror", "none", True)):
                row = rows[f"{renderer}-{suffix}"]
                with self.subTest(name=row["name"]):
                    self.assertEqual(row["facts"][0]["cull"], cull)
                    self.assertEqual(row["mirrored"], mirrored)
                    self.assertEqual(row["encoded"], [True])
                    self.assertLessEqual(row["maximumByteError"], 1)
                    if suffix != "backMirror":
                        self.assertGreater(row["changedPixels"], 0)
        # Ribbon perpendiculars can preserve winding under a reflection. The
        # independent Sprite neighbor makes a no-op back-cull implementation fail.
        self.assertEqual(rows["sprite-backMirror"]["changedPixels"], 0)
        self.assertGreater(rows["sprite-noCullMirror"]["changedPixels"], 0)

    def test_missing_rope_coverage_pso_keeps_the_same_encoder_ordinary_peer_healthy(self) -> None:
        row = next(row for row in self.result["runtime"] if row["name"] == "missingPSO")
        self.assertEqual(row["encoded"], [False, True])
        self.assertEqual([fact["requiredCoverage"] for fact in row["facts"]], [True, False])
        self.assertEqual(row["facts"][0]["instances"], 21)
        self.assertEqual(row["peerPixel"], [192, 96, 48, 255])
        self.assertEqual(row["nodePixels"], [[16, 24, 40, 102]] * 18)
        self.assertGreater(row["changedPixels"], 0)
        self.assertLessEqual(row["maximumByteError"], 1)

    def test_overbright_above_sixty_four_reaches_the_real_fragment_without_saturation(self) -> None:
        row = next(row for row in self.result["runtime"] if row["name"] == "overbright65")
        self.assertEqual(row["facts"][0]["overbright"], 65)
        self.assertEqual(row["facts"][0]["textureRGBA"], [1, 2, 3, 255])
        self.assertEqual(row["encoded"], [True])
        for pixel in row["nodePixels"]:
            for actual, expected in zip(pixel, [65, 130, 195, 255], strict=True):
                self.assertAlmostEqual(actual, expected, delta=1)
        self.assertGreater(row["changedPixels"], 0)
        self.assertLessEqual(row["maximumByteError"], 1)

    def test_common_depth_writer_readonly_and_ordinary_blend_share_the_real_attachment(self) -> None:
        rows = self.result["runtimeDepth"]
        self.assertEqual(len(rows), 40)
        for row in rows:
            with self.subTest(name=row["name"]):
                self.assertTrue(row["completed"])
                self.assertTrue(row["usesDepthAttachment"])
                self.assertTrue(all(row["encoded"]), row)
                self.assertTrue(row["verticesFinite"])
                self.assertLessEqual(row["maximumByteError"], 1, row)
        for renderer in ("rope", "ropetrail", "spritetrail", "sprite"):
            group = {row["scenario"]: row for row in rows if row["renderer"] == renderer}
            writer, reader = group["writer"], group["reader"]
            self.assertGreater(writer["changedPixels"], 0)
            self.assertNotEqual(writer["histogram"], reader["histogram"])
            for scenario in ("writerFirst", "writerLast", "mixedReadonly", "readonlyDoesNotWrite",
                             "ordinaryReadonlyDoesNotWrite", "writeWithoutTest"):
                with self.subTest(renderer=renderer, scenario=scenario):
                    self.assertEqual(group[scenario]["histogram"], writer["histogram"])
            self.assertEqual(group["depthDisabled"]["histogram"], reader["histogram"])
            self.assertNotEqual(group["ordinaryReader"]["histogram"], reader["histogram"])
            self.assertEqual(writer["facts"][0]["depthTest"], True)
            self.assertEqual(writer["facts"][0]["depthWrite"], True)
            self.assertEqual(reader["facts"][0]["depthTest"], True)
            self.assertEqual(reader["facts"][0]["depthWrite"], False)
            self.assertEqual(group["mixedReadonly"]["facts"][1]["blend"], "translucent")
            self.assertFalse(group["mixedReadonly"]["facts"][1]["depthWrite"])
            self.assertFalse(group["writeWithoutTest"]["facts"][0]["depthTest"])
            self.assertTrue(group["writeWithoutTest"]["facts"][0]["depthWrite"])

    def test_signed_emitter_birth_reaches_inward_outward_and_stationary_gpu_positions(self) -> None:
        rows = {row["name"]: row for row in self.result["signedBirth"]}
        self.assertEqual(set(rows), {"inwardBirth", "stationaryBirth", "outwardBirth", "renamedInwardBirth"})
        clear, source, peer = [16, 24, 40, 102], [96, 160, 224, 255], [192, 96, 48, 255]
        # Literal oracle: fixed+X radius32, screen origin(64,48), 0.5seconds.
        # Sprite's authored size16 becomes width8/height32 under the existing4:16 texture.
        for name, speed, center_x, active_point in (
            ("inwardBirth", -32, 80, 0), ("stationaryBirth", 0, 96, 1),
            ("outwardBirth", 32, 112, 2), ("renamedInwardBirth", -32, 80, 0),
        ):
            row = rows[name]
            with self.subTest(name=name):
                self.assertEqual(row["authoredSpeed"], speed)
                self.assertEqual(row["encoded"], [True, True], row)
                self.assertTrue(row["completed"], row)
                self.assertTrue(row["verticesFinite"], row)
                self.assertEqual(row["vertexCount"], 4)
                self.assertEqual([fact["liveParticles"] for fact in row["facts"]], [1, 1])
                self.assertEqual([fact["instances"] for fact in row["facts"]], [1, 1])
                self.assertEqual([fact["actualRenderer"] for fact in row["facts"]], ["sprite", "sprite"])
                self.assertTrue(row["facts"][0]["liveBirthAccepted"], row)
                self.assertFalse(row["facts"][0]["liveBirthRejected"], row)
                self.assertEqual(row["frozenPoints"], [[80, 48], [96, 48], [112, 48], [116, 14], [4, 4]])
                expected = [clear, clear, clear, peer, clear]
                expected[active_point] = source
                self.assertEqual(row["frozenPixels"], expected)
                for actual, wanted in zip(row["vertexBounds"], [center_x - 4, 32, center_x + 4, 64], strict=True):
                    self.assertAlmostEqual(actual, wanted, delta=.002, msg=name)
                self.assertLessEqual(row["maximumByteError"], 1, row)
        self.assertEqual(rows["inwardBirth"]["histogram"], rows["renamedInwardBirth"]["histogram"])
        self.assertEqual(rows["inwardBirth"]["vertexBounds"], rows["renamedInwardBirth"]["vertexBounds"])
        self.assertNotEqual(rows["inwardBirth"]["facts"][0]["layerID"],
                            rows["renamedInwardBirth"]["facts"][0]["layerID"])
        self.assertNotEqual(rows["inwardBirth"]["facts"][0]["particlePath"],
                            rows["renamedInwardBirth"]["facts"][0]["particlePath"])

    def test_emitter_direction_inputs_reach_literal_sides_and_keep_same_encoder_peer(self) -> None:
        rows = {row["name"]: row for row in self.result["signBirth"]}
        controls = (
            ("zeroSign", "0 0 0", "1 0 0", (0, 1), [36, 32, 92, 64]),
            ("positiveTenSign", "10 0 0", "1 0 0", (1,), [84, 32, 92, 64]),
            ("negativeTenSign", "-10 0 0", "1 0 0", (0,), [36, 32, 44, 64]),
            ("positiveFractionSign", "0.75 0 0", "1 0 0", (1,), [84, 32, 92, 64]),
            ("negativeFractionSign", "-0.5 0 0", "1 0 0", (0,), [36, 32, 44, 64]),
            ("positiveYAxisSign", "0 1 0", "0 1 0", (2,), [60, 8, 68, 40]),
            ("renamedMixedYAxis", "0.5 1.25 -0.75", "0 1 0", (2,), [60, 8, 68, 40]),
            ("largeDirectionsSphere", "1 0 0", "1099511627776 0 0", (1,), [84, 32, 92, 64]),
            ("tinyRadiusDirections", "1 0 0", "1e200 0 0", (1,), [84, 32, 92, 64]),
            ("renamedLargeYDirections", "0 1 0", "0 1099511627776 0", (2,), [60, 8, 68, 40]),
        )
        self.assertEqual(set(rows), {control[0] for control in controls})
        clear, source, peer = [16, 24, 40, 102], [96, 160, 224, 255], [192, 96, 48, 255]
        # Fixed radius24 around screen(64,48), no velocity: literal axis centers.
        # The size16 Sprite with a4:16 texture spans width8/height32.
        for name, sign, directions, active_points, bounds in controls:
            row = rows[name]
            with self.subTest(name=name):
                self.assertEqual(row["authoredSign"], sign)
                self.assertEqual(row["authoredDirections"], directions)
                self.assertEqual(row["encoded"], [True, True], row)
                self.assertTrue(row["completed"], row)
                self.assertTrue(row["verticesFinite"], row)
                self.assertEqual([fact["liveParticles"] for fact in row["facts"]], [16, 1])
                self.assertEqual([fact["instances"] for fact in row["facts"]], [16, 1])
                self.assertEqual([fact["actualRenderer"] for fact in row["facts"]], ["sprite", "sprite"])
                self.assertTrue(row["facts"][0]["liveBirthAccepted"], row)
                self.assertFalse(row["facts"][0]["liveBirthRejected"], row)
                self.assertNotIn("emitterShapeUnsupported", row["facts"][0]["diagnostics"])
                self.assertEqual(row["vertexCount"], 64)
                self.assertEqual(row["frozenPoints"],
                                 [[40, 48], [88, 48], [64, 24], [64, 72], [64, 48], [116, 14], [4, 4]])
                expected = [clear, clear, clear, clear, clear, peer, clear]
                for index in active_points:
                    expected[index] = source
                self.assertEqual(row["frozenPixels"], expected)
                source_pixels = 256 * len(active_points)
                self.assertEqual(row["histogram"], {
                    "96,160,224,255": source_pixels, "192,96,48,255": 64,
                    "16,24,40,102": 128 * 96 - source_pixels - 64,
                })
                for actual, wanted in zip(row["vertexBounds"], bounds, strict=True):
                    self.assertAlmostEqual(actual, wanted, delta=.002, msg=name)
                self.assertLessEqual(row["maximumByteError"], 1, row)
        original, renamed = rows["positiveYAxisSign"], rows["renamedMixedYAxis"]
        for field in ("histogram", "vertexBounds", "frozenPixels"):
            self.assertEqual(original[field], renamed[field], field)
        for field in ("layerID", "particlePath", "authoredMaterialPath", "authoredTexturePath"):
            self.assertNotEqual(original["facts"][0][field], renamed["facts"][0][field], field)

    def test_box_ignores_unconsumed_sign_and_sphere_failure_keeps_the_encoder_peer(self) -> None:
        rows = {row["name"]: row for row in self.result["boxBirth"]}
        controls = (("boxNoSign", None), ("boxZeroSign", "0"), ("boxTenSign", "10 10 10"),
                    ("boxFractionSign", "0.75"), ("renamedBoxGarbageSign", "unknownAxis"))
        self.assertEqual(set(rows), {name for name, _ in controls} | {"sphereGarbageSign"})
        clear, source, peer = [16, 24, 40, 102], [96, 160, 224, 255], [192, 96, 48, 255]
        # Fixed radius around screen(64,48) supplies both sides even with an authored sign.
        for name, sign in controls:
            row = rows[name]
            with self.subTest(name=name):
                self.assertEqual(row["authoredSign"], sign)
                self.assertEqual(row["authoredEmitterKind"], "boxrandom")
                self.assertEqual(row["encoded"], [True, True], row)
                self.assertTrue(row["completed"], row)
                self.assertTrue(row["verticesFinite"], row)
                self.assertEqual([fact["liveParticles"] for fact in row["facts"]], [16, 1])
                self.assertEqual([fact["instances"] for fact in row["facts"]], [16, 1])
                self.assertEqual([fact["actualRenderer"] for fact in row["facts"]], ["sprite", "sprite"])
                self.assertEqual(row["facts"][0]["textureExtent"], [4, 16])
                self.assertTrue(row["facts"][0]["liveBirthAccepted"], row)
                self.assertFalse(row["facts"][0]["liveBirthRejected"], row)
                self.assertNotIn("emitterShapeUnsupported", row["facts"][0]["diagnostics"])
                self.assertEqual(row["vertexCount"], 64)
                for actual, wanted in zip(row["vertexBounds"], [36, 32, 92, 64], strict=True):
                    self.assertAlmostEqual(actual, wanted, delta=.002, msg=name)
                self.assertEqual(row["frozenPoints"], [[40, 48], [88, 48], [64, 48], [116, 14], [4, 4]])
                self.assertEqual(row["frozenPixels"], [source, source, clear, peer, clear])
                self.assertEqual(row["histogram"],
                                 {"96,160,224,255": 512, "192,96,48,255": 64, "16,24,40,102": 11712})
                self.assertLessEqual(row["maximumByteError"], 1, row)
                for field in ("histogram", "vertexBounds", "frozenPixels"):
                    self.assertEqual(row[field], rows["boxNoSign"][field], field)
        for field in ("layerID", "particlePath", "authoredMaterialPath", "authoredTexturePath"):
            self.assertNotEqual(rows["boxNoSign"]["facts"][0][field],
                                rows["renamedBoxGarbageSign"]["facts"][0][field], field)

        rejected = rows["sphereGarbageSign"]
        self.assertEqual(rejected["authoredEmitterKind"], "sphererandom")
        self.assertEqual(rejected["authoredSign"], rows["renamedBoxGarbageSign"]["authoredSign"])
        self.assertEqual(rejected["facts"][0]["textureExtent"], [4, 16])
        self.assertEqual([fact["liveParticles"] for fact in rejected["facts"]], [0, 1])
        self.assertEqual([fact["instances"] for fact in rejected["facts"]], [0, 1])
        self.assertFalse(rejected["facts"][0]["liveBirthAccepted"], rejected)
        self.assertTrue(rejected["facts"][0]["liveBirthRejected"], rejected)
        self.assertEqual(rejected["encoded"], [False, True], rejected)
        self.assertTrue(rejected["completed"], rejected)
        self.assertEqual(rejected["vertexCount"], 0)
        self.assertEqual(rejected["vertexBounds"], [])
        self.assertEqual(rejected["frozenPixels"], [clear, clear, clear, peer, clear])
        self.assertEqual(rejected["histogram"], {"192,96,48,255": 64, "16,24,40,102": 12224})
        self.assertLessEqual(rejected["maximumByteError"], 1, rejected)


    def test_periodic_cap_windows_and_uncapped_neighbor_reach_literal_gpu_geometry(self) -> None:
        rows = {row["name"]: row for row in self.result["periodicBirth"]}
        cases = {
            "periodicFirst": (2, [64.2666667, 32, 76.2666667, 64], 384, [True, False, False, False]),
            "periodicGap": (2, [80.2666667, 32, 92.2666667, 64], 384, [False, True, False, False]),
            "periodicSecond": (4, [64.2666667, 32, 108.2666667, 64], 768, [True, False, True, False]),
            "renamedPeriodicSecond": (4, [64.2666667, 32, 108.2666667, 64], 768, [True, False, True, False]),
            "periodicUncapped": (7, [60.2666667, 32, 108.2666667, 64], 1152, [True, False, True, True]),
            "periodicZeroCap": (7, [60.2666667, 32, 108.2666667, 64], 1152, [True, False, True, True]),
            "periodicInvalidDuration": (0, [], 0, [False, False, False, False]),
        }
        self.assertEqual(set(rows), set(cases))
        source, clear, peer = [96, 160, 224, 255], [16, 24, 40, 102], [192, 96, 48, 255]
        for name, (count, bounds, area, probes) in cases.items():
            row = rows[name]
            with self.subTest(name=name):
                self.assertEqual([f["liveParticles"] for f in row["facts"]], [count, 1])
                self.assertEqual([f["instances"] for f in row["facts"]], [count, 1])
                self.assertEqual(row["encoded"], [count > 0, True])
                self.assertTrue(row["completed"])
                self.assertTrue(row["verticesFinite"])
                self.assertEqual(row["vertexCount"], count * 4)
                self.assertEqual(len(row["vertexBounds"]), len(bounds))
                for measured, expected in zip(row["vertexBounds"], bounds, strict=True):
                    self.assertAlmostEqual(measured, expected, delta=.002)
                self.assertEqual(row["frozenPixels"], [source if p else clear for p in probes] + [peer, clear])
                histogram = {"192,96,48,255": 64, "16,24,40,102": 12224 - area}
                if area:
                    histogram["96,160,224,255"] = area
                    self.assertTrue(row["facts"][0]["liveBirthAccepted"])
                self.assertEqual(row["histogram"], histogram)
                self.assertLessEqual(row["maximumByteError"], 1)
        for field in ("vertexBounds", "frozenPixels", "histogram"):
            self.assertEqual(rows["periodicSecond"][field], rows["renamedPeriodicSecond"][field])
        for field in ("layerID", "particlePath", "authoredMaterialPath", "authoredTexturePath"):
            self.assertNotEqual(rows["periodicSecond"]["facts"][0][field],
                                rows["renamedPeriodicSecond"]["facts"][0][field])


if __name__ == "__main__":
    unittest.main()
