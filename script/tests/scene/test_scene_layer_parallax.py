#!/usr/bin/env python3

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Input/SceneLayerParallax.swift"
MATRIX_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneMatrix.swift"

HARNESS_SOURCE = r'''
import Foundation

struct SceneRenderDescriptor {
    struct Layer {
        let id: Int
        let parentID: Int?
        let parallaxDepthXY: [Float]?
        let disablesParallaxPropagation: Bool
    }
}

@main
enum Harness {
    static func main() throws {
        func layer(_ id: Int, _ parentID: Int?, _ depth: [Float]?,
                   stopsChildInheritance: Bool = false) -> SceneRenderDescriptor.Layer {
            .init(id: id, parentID: parentID, parallaxDepthXY: depth,
                  disablesParallaxPropagation: stopsChildInheritance)
        }
        let layers = [
            layer(1, nil, [2, 3]), layer(2, 1, [8, 9]), layer(3, 2, [6, 7]),
            layer(4, nil, [10, 11], stopsChildInheritance: true),
            layer(5, 4, [12, 13]), layer(6, 5, [14, 15]),
            layer(7, 8, [16, 17]), layer(8, 7, [18, 19]),
            layer(9, 7, [20, 21]), layer(10, 8, [22, 23]),
            layer(11, 11, [24]), layer(12, 404, nil),
            layer(13, 14, [26, 27]), layer(14, 15, [28, 29]),
            layer(15, 13, [30, 31], stopsChildInheritance: true),
        ]
        let depths = SceneLayerParallax.resolveAll(layersByID:
            Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) }))
        let reversed = SceneLayerParallax.resolveAll(layersByID:
            Dictionary(uniqueKeysWithValues: layers.reversed().map { ($0.id, $0) }))
        let configuration = SceneLayerParallax.Configuration(
            enabled: true, amount: 0.1, mouseInfluence: 0.5,
            orthoSize: SIMD2(1000, 500), cameraPosition: SIMD2(500, 250), worldYDown: true
        )
        let disabled = SceneLayerParallax.Configuration(
            enabled: false, amount: 1, mouseInfluence: 1,
            orthoSize: SIMD2(1000, 500), cameraPosition: SIMD2(500, 250), worldYDown: true
        )
        let shiftedCamera = SceneLayerParallax.Configuration(
            enabled: true, amount: 0.1, mouseInfluence: 0,
            orthoSize: SIMD2(1000, 500), cameraPosition: SIMD2(520, 240), worldYDown: true
        )
        let yUpWorld = SceneLayerParallax.Configuration(
            enabled: true, amount: 0.1, mouseInfluence: 0.5,
            orthoSize: SIMD2(1000, 500), cameraPosition: SIMD2(500, 250), worldYDown: false
        )
        let center = SIMD2<Float>(500, 250)
        let depth = SceneLayerParallax.Resolution(sourceLayerID: 99, depth: SIMD2(2, 3))
        let xOnly = SceneLayerParallax.Resolution(sourceLayerID: 99, depth: SIMD2(2, 0))
        let zero = SceneLayerParallax.Resolution(sourceLayerID: 99, depth: .zero)

        var smoother = SceneParallaxPointerSmoother()
        smoother.setTarget(SIMD2(1, -1), timestamp: 0)
        let smoothFirst = smoother.advance(delta: 0.25, delay: 1)
        let smoothSecond = smoother.advance(delta: 0.25, delay: 1)
        smoother.setTarget(SIMD2(-1, 1), timestamp: 0.5)
        let rollbackState = smoother.snapshot()
        let preview = smoother.preview(delta: 0.25, delay: 1)
        let repeatedPreview = smoother.preview(delta: 0.25, delay: 1)
        let previewPreservedState = smoother.snapshot() == rollbackState
        let smoothAfterInput = smoother.advance(delta: 0.25, delay: 1)
        let smoothAdvanced = smoother.advance(delta: 0.25, delay: 1)
        smoother.restore(rollbackState)
        let smoothRestored = smoother.advance(delta: 0.25, delay: 1)
        smoother.restore(rollbackState)
        let zeroDelay = smoother.advance(delta: 0.01, delay: 0)


        let result: [String: Any] = [
            "previewMatchesRender": preview == smoothAfterInput,
            "previewStable": repeatedPreview == preview,
            "previewPreservedState": previewPreservedState,
            "previewRestores": preview == smoothRestored,
            "previewZeroDelay": smoother.preview(delta: 0.01, delay: 0) == zeroDelay,
            "root": vector(depths[1]?.depth),
            "inherited": vector(depths[3]?.depth),
            "inheritedSource": depths[3]?.sourceLayerID ?? -1,
            "blocked": vector(depths[5]?.depth),
            "blockedSource": depths[5]?.sourceLayerID ?? -1,
            "partialChain": vector(depths[6]?.depth),
            "cycle": vector(depths[7]?.depth),
            "cycleSources": [7, 8, 9, 10].map { depths[$0]?.sourceLayerID ?? -1 },
            "selfAndMissingParent": [11, 12].map { vector(depths[$0]?.depth) },
            "blockedCycleSources": [13, 14, 15].map { depths[$0]?.sourceLayerID ?? -1 },
            "orderIndependent": depths == reversed,
            "missing": depths[404] == nil,
            "disabled": vector(SceneLayerParallax.offset(
                resolution: depth, configuration: disabled,
                layerPosition: center, mouseNormalized: SIMD2(1, -1)
            )),
            "zeroDepth": vector(SceneLayerParallax.offset(
                resolution: zero, configuration: configuration,
                layerPosition: center, mouseNormalized: SIMD2(1, -1)
            )),
            "axes": vector(SceneLayerParallax.offset(
                resolution: depth, configuration: configuration,
                layerPosition: center, mouseNormalized: SIMD2(1, -1)
            )),
            "yUpWorld": vector(SceneLayerParallax.offset(
                resolution: depth, configuration: yUpWorld,
                layerPosition: center, mouseNormalized: SIMD2(1, -1)
            )),
            "xOnly": vector(SceneLayerParallax.offset(
                resolution: xOnly, configuration: configuration,
                layerPosition: center, mouseNormalized: SIMD2(1, -1)
            )),
            "position": vector(SceneLayerParallax.offset(
                resolution: depth, configuration: configuration,
                layerPosition: center + SIMD2(100, -50), mouseNormalized: .zero
            )),
            "cameraPosition": vector(SceneLayerParallax.offset(
                resolution: depth, configuration: shiftedCamera,
                layerPosition: center, mouseNormalized: .zero
            )),
            "smoothFirst": vector(smoothFirst),
            "smoothSecond": vector(smoothSecond),
            "smoothAfterInput": vector(smoothAfterInput),
            "smoothAdvanced": vector(smoothAdvanced),
            "smoothRestored": vector(smoothRestored),
            "zeroDelay": vector(zeroDelay)
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    static func vector(_ value: SIMD2<Float>?) -> [Float] {
        guard let value else { return [] }
        return [value.x, value.y]
    }
}
'''


class SceneLayerParallaxTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary_directory = tempfile.TemporaryDirectory(prefix="mwx-scene-parallax-")
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS_SOURCE, encoding="utf-8")
        cls.binary = directory / "scene-layer-parallax"
        subprocess.run(
            [swiftc, str(MATRIX_SOURCE), str(SOURCE), str(harness), "-o", str(cls.binary)],
            check=True, capture_output=True, text=True,
        )
        cls.result = cls.run_harness()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    @classmethod
    def run_harness(cls) -> dict[str, object]:
        completed = subprocess.run(
            [str(cls.binary)], check=True, capture_output=True, text=True
        )
        return json.loads(completed.stdout)

    def test_authored_depth_resolution_and_offsets(self) -> None:
        self.assertEqual(self.result["root"], [2, 3])
        self.assertEqual(self.result["inherited"], [2, 3])
        self.assertEqual(self.result["inheritedSource"], 1)
        self.assertEqual(self.result["blocked"], [12, 13])
        self.assertEqual(self.result["blockedSource"], 5)
        self.assertEqual(self.result["partialChain"], [12, 13])
        self.assertEqual(self.result["cycle"], [18, 19])
        self.assertEqual(self.result["cycleSources"], [8, 7, 8, 7])
        self.assertEqual(self.result["selfAndMissingParent"], [[24, 0], [0, 0]])
        self.assertEqual(self.result["blockedCycleSources"], [14, 14, 14])
        self.assertTrue(self.result["orderIndependent"])
        self.assertTrue(self.result["missing"])
        self.assertEqual(self.result["disabled"], [0, 0])
        self.assertEqual(self.result["zeroDepth"], [0, 0])
        # Constant depth spread from the working camera center plus a pointer
        # drift of (-x, +y) * halfSize * influence in world axes: the smoothed
        # pointer is Y-up NDC while the world is Y-down, so the drift's Y
        # component flips on entry (user-verified official semantics: negative
        # authored depth follows the pointer on both axes). Mouse (1,-1) ->
        # drift (-250,-125), depth (2,3), amount 0.1 => (-50, -37.5).
        self.assertEqual(self.result["axes"], [-50, -37.5])
        self.assertEqual(self.result["yUpWorld"], [-50, -37.5])
        self.assertEqual(self.result["xOnly"], [-50, 0])
        self.assertEqual(self.result["position"], [20, -15])
        self.assertEqual(self.result["cameraPosition"], [-4, 3])

    def test_hit_test_preview_does_not_consume_render_or_rollback_state(self) -> None:
        for key in ("previewMatchesRender", "previewStable", "previewPreservedState", "previewRestores", "previewZeroDelay"):
            self.assertTrue(self.result[key], key)

    def test_pointer_delay_smoothing(self) -> None:
        self.assertEqual(self.result["smoothFirst"], [0.25, -0.25])
        self.assertEqual(self.result["smoothSecond"], [0.625, -0.625])
        self.assertEqual(self.result["smoothAfterInput"], [0.21875, -0.21875])
        self.assertEqual(self.result["smoothRestored"], [0.21875, -0.21875])
        self.assertEqual(self.result["zeroDelay"], [-1, 1])


if __name__ == "__main__":
    unittest.main()
