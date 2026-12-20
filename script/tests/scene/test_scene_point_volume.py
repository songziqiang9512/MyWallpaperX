"""GPU readback of the production point-volume draw against real depth writes."""

import unittest

from script.tests.scene import test_scene_directional_shadow as gpu
from script.tests.scene import test_scene_spot_model_shadow as model
from script.tests.scene import test_scene_static_model_pipeline as lighting


class ScenePointVolumeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        fixture = gpu.REPO / "script/tests/fixtures/scene/ScenePointVolumeChecks.swift"
        scene = gpu.SCENE
        cls.pixels = gpu.run_swift(
            [
                fixture,
                *model.sources(),
                scene / "Rendering/Geometry/SceneMatrix.swift",
                scene / "Rendering/Composition/SceneMainPassEncoder.swift",
                gpu.REPO / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift",
                scene / "Rendering/Lighting/ScenePointVolumePipeline.swift",
            ],
            lighting.LIGHTING_STUB,
            label="point-volume",
            metal_sources=[lighting.METAL_SOURCE, scene / "Rendering/Lighting/ScenePointVolume.metal"],
        )

    def test_near_depth_blocks_only_covered_pixels(self):
        pixels = self.pixels
        baseline = pixels["background"]["covered"]
        red = pixels["red"]["covered"][0]
        clipped = pixels["throughVolume"]["covered"][0]
        # The front plane sits entirely before the sphere. The middle plane
        # crosses it and the far plane sits behind it, over the same pixels.
        self.assertGreater(red, baseline[0] + 0.03)
        self.assertEqual(pixels["nearPlane"]["covered"], baseline)
        self.assertEqual(pixels["nearPlane"]["uncovered"], pixels["red"]["uncovered"])
        self.assertGreater(clipped, baseline[0] + 0.01)
        self.assertLess(clipped, red - 0.01)
        self.assertAlmostEqual(pixels["farPlane"]["covered"][0], red, delta=1 / 255)

    def test_model_depth_respects_nearest_surface_and_winding(self):
        pixels = self.pixels
        blocked = pixels["nearPlane"]["covered"]
        clear = pixels["red"]["covered"]
        self.assertNotEqual(blocked, clear)
        self.assertEqual(pixels["nearThenFar"]["covered"], blocked)
        self.assertEqual(pixels["farThenNear"]["covered"], blocked)
        self.assertEqual(pixels["nearThenFarNoTest"]["covered"], pixels["farPlane"]["covered"])
        self.assertEqual(pixels["farThenNearNoTest"]["covered"], blocked)
        # Toggling which winding is front-facing makes the same plane eligible
        # in exactly one of these otherwise identical back-face-culling draws.
        self.assertCountEqual(
            [pixels["counterClockwise"]["covered"], pixels["clockwise"]["covered"]],
            [blocked, clear],
        )

    def test_radius_and_clip_segment_allow_camera_inside(self):
        pixels = self.pixels
        baseline = pixels["background"]
        self.assertTrue(pixels["red"]["encoded"])
        self.assertGreater(pixels["red"]["center"][0], pixels["red"]["shoulder"][0] + 0.02)
        self.assertGreater(pixels["red"]["shoulder"][0], baseline["shoulder"][0])
        self.assertEqual(pixels["red"]["outside"], baseline["outside"])
        self.assertTrue(pixels["cameraInside"]["encoded"])
        self.assertGreater(pixels["cameraInside"]["center"][0], baseline["center"][0] + 0.03)
        self.assertEqual(pixels["pastFarPlane"]["center"], baseline["center"])

    def test_clear_depth_remains_visible_with_large_far_near_ratio(self):
        pixels = self.pixels
        far = pixels["highFarNearRatio"]
        self.assertTrue(far["encoded"])
        self.assertGreater(far["center"][0], pixels["background"]["center"][0] + 0.03)
        # Both clip ranges enclose the whole sphere. Changing only the clear
        # depth's world distance cannot change its on-axis contribution.
        self.assertAlmostEqual(far["center"][0], pixels["red"]["center"][0], delta=1 / 255)

    def test_conservative_scissor_preserves_every_resolved_rgba_component(self):
        # Pixel rectangles from the axis tangents of each sphere, outward-rounded
        # into their viewports with the one-pixel guard.
        expected = {
            "occluded": [19, 19, 27, 27],
            "through": [19, 19, 27, 27],
            "partial-far": [30, 28, 8, 9],
            "off-axis": [41, 18, 15, 13],
            "viewport-edge": [55, 20, 10, 15],
            "inside": [0, 0, 65, 65],
            "cross-near": [0, 0, 65, 65],
            "before-near": [],
            "behind-far": [],
            "axis-miss": [],
            "overlap": [19, 18, 31, 28],
            "disjoint": [14, 22, 37, 21],
            "rotated-nonsquare": [52, 29, 13, 11],
        }
        for name, rect in expected.items():
            with self.subTest(name=name):
                row = self.pixels[f"bounds-{name}"]
                self.assertTrue(row["fullEncoded"], row)
                self.assertTrue(row["sameRGBA"], row)
                if name != "rotated-nonsquare":
                    self.assertTrue(row["sameCroppedRGBA"], row)
                self.assertEqual(row["visible"], bool(rect), row)
                self.assertEqual(row["encoded"], bool(rect), row)
                self.assertEqual(row["rect"], rect, row)

    def test_canvas_affine_projection_draws_without_a_depth_attachment(self):
        canvas = self.pixels["canvas"]
        self.assertTrue(canvas["sameRGBA"])
        self.assertEqual(canvas["depthBytes"], 0)
        self.assertTrue(canvas["rect"])
        self.assertAlmostEqual(canvas["lightCenter"][0] - canvas["background"][0], 2, delta=0.01)
        for cut in canvas["cuts"]:
            self.assertAlmostEqual(cut[0] - canvas["background"][0], 1, delta=0.01)
            self.assertEqual(cut[1:], canvas["background"][1:])
        self.assertFalse(canvas["outsideEncoded"])
        self.assertEqual(canvas["edge"], canvas["background"])
        self.assertEqual(canvas["lightCenter"][1:], canvas["background"][1:])

    def test_depth_footprint_preserves_hdr_and_occluder_pixels(self):
        for name in ("tilted", "near-clip", "edge", "inside", "native-extent"):
            with self.subTest(name=name):
                row = self.pixels[f"depth-{name}"]
                self.assertTrue(row["sameRGBA"], row)
                self.assertTrue(row["hasRealOcclusion"], row)
                x, y, width, height = row["rect"]
                self.assertEqual(row["origin"], [x, y])
                self.assertGreaterEqual(row["extent"][0], width)
                self.assertGreaterEqual(row["extent"][1], height)
        self.assertEqual(self.pixels["depth-inside"]["extent"], [91, 65])
        self.assertEqual(self.pixels["depth-native-extent"]["extent"], [512, 256])
        full, cropped = self.pixels["depth-native-extent"]["allocations"]
        self.assertLessEqual(cropped, full // 2)

    def test_offscreen_numerical_light_keeps_analytic_visible_execution(self):
        analytic = self.pixels["analyticOnlyFull"]
        clipped = self.pixels["analyticOnlyWithClippedNumeric"]
        mixed = self.pixels["analyticWithVisibleNumeric"]
        self.assertTrue(analytic["encoded"] and analytic["analyticOnly"])
        self.assertEqual(clipped, analytic)
        self.assertTrue(mixed["encoded"])
        self.assertFalse(mixed["analyticOnly"])
        self.assertGreater(mixed["center"][0], analytic["center"][0])

    def test_zero_radiance_neither_draws_nor_expands_a_visible_light(self):
        for color in ("sdr", "hdr"):
            with self.subTest(color=color):
                result = self.pixels[f"zeroRadiance-{color}"]
                self.assertEqual(result, {"noDraw": True, "sameBackground": True,
                    "sameMixedRGBA": True, "sameDepthExtent": True, "hasNarrowDraw": True})

    def test_high_exponent_center_crossing_matches_analytic_integral(self):
        uniform = self.pixels["hdrUniformDensity"]
        peaked = self.pixels["hdrHighExponent"]
        self.assertTrue(uniform["encoded"])
        self.assertTrue(peaked["encoded"])
        self.assertEqual(uniform["center"][1:], [0.125, 0.1875, 0.375])
        self.assertEqual(peaked["center"][1:], uniform["center"][1:])
        full = uniform["center"][0] - 0.0625
        high = peaked["center"][0] - 0.0625
        self.assertGreater(full, 0.1)
        # At the center pixel, normalized radius varies linearly on each half
        # of the diameter. The mean of (1 - r)^10 from r=0 to r=1 is 1/11.
        self.assertAlmostEqual(high / full, 1 / 11, delta=0.002)

    def test_additive_color_preserves_alpha_and_ignores_inactive_volume(self):
        pixels = self.pixels
        background = pixels["background"]["center"]
        single = pixels["red"]["center"]
        both = pixels["twoLights"]["center"]
        self.assertEqual(single[1:], background[1:])
        self.assertEqual(both[0], single[0])
        self.assertGreater(both[1], single[1] + 0.03)
        self.assertEqual(both[2:], background[2:])
        self.assertGreater(pixels["lowerExponent"]["center"][0], single[0] + 0.03)
        for label in ("surfaceOnly", "zeroDensity", "zeroIntensity"):
            with self.subTest(label=label):
                for pixel in ("center", "covered", "uncovered", "shoulder", "outside"):
                    self.assertEqual(pixels[label][pixel], pixels["background"][pixel])

    def test_six_point_improves_clipped_and_high_exponent_hdr_integrals(self):
        # The central rays integrate (1 - |t|) ** exponent on [-1, 1].
        # The off-axis case integrates to 0.65 of the far half chord, with
        # perpendicular offset 0.05 radii (independent Simpson reference).
        for name, reference, four_min, six_max in (
            ("center-16", 2 / 17, 0.0055, 0.0004),
            ("center-32", 2 / 33, 0.0225, 0.0032),
            ("partial-10", 0.14649234406169, 0.0035, 0.0008),
        ):
            with self.subTest(probe=name):
                four, six = (self.pixels[f"GL{order}-{name}"] for order in (4, 6))
                for capture in (four, six):
                    self.assertTrue(capture["encoded"], capture)
                    self.assertEqual(capture["center"][1:], [0.125, 0.1875, 0.375])
                self.assertGreaterEqual(abs(four["center"][0] - 0.0625 - reference), four_min)
                self.assertLessEqual(abs(six["center"][0] - 0.0625 - reference), six_max)

    def test_six_point_keeps_uniform_color_model_depth_and_destination_alpha(self):
        self.assertEqual(self.pixels["quadratureUniform"], {"encoded": True, "sameRGBA": True})
        background = [0.0625, 0.125, 0.1875, 0.375]
        for order in (4, 6):
            with self.subTest(order=order):
                capture = self.pixels[f"GL{order}-model-depth"]
                self.assertTrue(capture["encoded"], capture)
                self.assertEqual(capture["covered"], background)
                self.assertEqual(capture["outside"], background)
                self.assertGreater(capture["uncovered"][0], background[0] + 0.02)
                self.assertEqual(capture["uncovered"][1:], background[1:])
