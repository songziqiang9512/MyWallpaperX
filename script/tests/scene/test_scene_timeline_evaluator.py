#!/usr/bin/env python3
"""Timeline 绝对 scene-time 求值门。

时间基与关键帧取自真实作者数据：

  * `single` —— `2067939514` 的 effect `multiply`（fps=15/length=15，值 1→0）
  * `loop_vector` —— `2134765860` 的 layer `angles`（fps=4/length=2，c2 值 0→2π）
  * `start_paused` —— 同 `2067939514`，保留其 `startpaused: true`

`mirror`、`three_keyframes` 与 `offset_lane` 是同结构派生 fixture，分别覆盖反向
播放、多区间定位和关键帧范围不从 0 起的情况。

本门同时锁定默认、单侧关闭、双侧关闭与真实 camera 自定义 handle。wire X 使用当前
segment 的半 span，Y 保持 property value offset。期望值是独立高精度 cubic 常量，
不读取产品输出或调用 Swift 求值器生成 oracle。
"""

from __future__ import annotations

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Format"
IR_SOURCE = SOURCE_ROOT / "SceneTimelineAnimation.swift"
EVALUATOR_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineEvaluator.swift"

HARNESS = r'''
import Foundation

@main
enum Harness {
    static func main() throws {
        let request = try JSONSerialization.jsonObject(
            with: Data(FileHandle.standardInput.readDataToEndOfFile())
        ) as! [String: Any]
        let cases = request["cases"] as! [String: [String: Any]]
        let samples = request["samples"] as! [Double]
        var output: [String: Any] = [:]
        for (name, host) in cases {
            guard let animation = SceneTimelineAnimationParser.parse(host: host).animation else {
                output[name] = ["error": "parse-failed"]
                continue
            }
            output[name] = [
                "frames": samples.map {
                    SceneTimelineEvaluator.framePosition(of: animation, sceneTime: $0)
                },
                "values": samples.map {
                    SceneTimelineEvaluator.values(of: animation, sceneTime: $0)
                },
                "outOfRangeComponent": SceneTimelineEvaluator.value(
                    of: animation, component: animation.componentCount, sceneTime: 0
                ).map { "\($0)" } ?? "-",
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
'''


def keyframe(
    frame,
    value,
    *,
    front_enabled=True,
    back_enabled=True,
    front=(1, 0),
    back=(-1, 0),
):
    return {
        "back": {"enabled": back_enabled, "x": back[0], "y": back[1]},
        "frame": frame,
        "front": {"enabled": front_enabled, "x": front[0], "y": front[1]},
        "lockangle": True,
        "locklength": True,
        "value": value,
    }


TAU = 6.2831855

CASES = {
    "single": {
        "value": 0,
        "animation": {
            "c0": [keyframe(0, 1), keyframe(15, 0)],
            "options": {"fps": 15, "length": 15, "mode": "single"},
        },
    },
    "start_paused": {
        "value": 0,
        "animation": {
            "c0": [keyframe(0, 1), keyframe(15, 0)],
            "options": {
                "fps": 15,
                "length": 15,
                "mode": "single",
                "startpaused": True,
            },
        },
    },
    "loop_vector": {
        "value": "0.00000 0.00000 0.00000",
        "animation": {
            "c0": [keyframe(0, 0), keyframe(2, 0)],
            "c1": [keyframe(0, 0), keyframe(2, 0)],
            "c2": [keyframe(0, 0), keyframe(2, TAU)],
            "options": {"fps": 4, "length": 2, "mode": "loop"},
            "relative": True,
        },
    },
    "mirror": {
        "value": 0,
        "animation": {
            "c0": [keyframe(0, 0), keyframe(10, 1)],
            "options": {"fps": 10, "length": 10, "mode": "mirror"},
        },
    },
    "three_keyframes": {
        "value": 0,
        "animation": {
            "c0": [keyframe(0, 0), keyframe(10, 1), keyframe(30, 0)],
            "options": {"fps": 10, "length": 30, "mode": "single"},
        },
    },
    "offset_lane": {
        "value": 0,
        "animation": {
            "c0": [keyframe(10, 5), keyframe(20, 15)],
            "options": {"fps": 10, "length": 30, "mode": "single"},
        },
    },
    "linear_disabled": {
        "value": 0,
        "animation": {
            "c0": [
                keyframe(0, 0, front_enabled=False, back_enabled=False),
                keyframe(10, 1, front_enabled=False, back_enabled=False),
            ],
            "options": {"fps": 10, "length": 10, "mode": "single"},
        },
    },
    "one_sided_text_width": {
        "value": 730,
        "animation": {
            "c0": [
                keyframe(0, 730, front_enabled=False),
                keyframe(59, 888),
            ],
            "options": {"fps": 59, "length": 59, "mode": "single"},
        },
    },
    "custom_camera": {
        "value": -100,
        "animation": {
            "c0": [
                keyframe(0, -100, front=(0.75, 10)),
                keyframe(120, 0, back=(-0.75, 0)),
            ],
            "options": {"fps": 120, "length": 120, "mode": "single"},
        },
    },
    # `3769688830` 的真实 wrap-loop alpha wire。末关键帧在 92，周期长 150；
    # 92...150 必须消费末帧 front 与首帧 back，而不是保持 0.76 后跳回 0。
    "wrap_custom": {
        "value": 0,
        "animation": {
            "c0": [
                keyframe(0, 0, back=(-0.61206897, 0.076)),
                keyframe(13, 0, front=(0.58227848, 0.076), back=(-1, -0.012506329)),
                keyframe(92, 0.76, front=(1, 0), back=(-0.86708861, 0)),
            ],
            "options": {
                "fps": 30,
                "length": 150,
                "mode": "loop",
                "wraploop": True,
            },
        },
    },
}


def halfspan_lane(front_x, back_x):
    return [keyframe(0, 0, front=(front_x, 200)),
            keyframe(60, 600, back=(back_x, -200))]


for name, front_x, back_x in (
    ("halfspan_asymmetric", 1.05, -0.92),
    ("halfspan_symmetric_outer", 1.5, -1.5),
    ("halfspan_endpoint_bounds", 2, -2),
):
    CASES[name] = {
        "value": 0,
        "animation": {
            "c0": halfspan_lane(front_x, back_x),
            "options": {"fps": 60, "length": 60, "mode": "single", "name": name},
        },
    }
CASES["missing_handles"] = {
    "value": 0,
    "animation": {
        "c0": [{"frame": 0, "value": 0}, {"frame": 60, "value": 600}],
        "options": {"fps": 60, "length": 60, "mode": "single"},
    },
}
CASES["disabled_outer_handles"] = {
    "value": 0,
    "animation": {
        "c0": [keyframe(0, 0, front_enabled=False, front=(3, 200)),
               keyframe(60, 600, back_enabled=False, back=(-3, -200))],
        "options": {"fps": 60, "length": 60, "mode": "single"},
    },
}
CASES["renamed_vector_halfspan"] = {
    "value": "17 -8 29",
    "animation": {
        "c0": [{"frame": 0, "value": 0}, {"frame": 60, "value": 600}],
        "c1": halfspan_lane(1.05, -0.92),
        "c2": halfspan_lane(1.5, -1.5),
        "relative": True,
        "options": {"fps": 60, "length": 60, "mode": "single", "name": "other-origin"},
    },
}

# Equal endpoints need not have a flat curve: both adjacent handles matter.
CASES["zero_endpoints"] = {
    "value": "0 0 0",
    "animation": {
        "c0": [keyframe(0, 0), keyframe(2, 0)],
        "c1": [keyframe(0, 0, front=(1, 2)), keyframe(2, 0)],
        "c2": [keyframe(0, 0), keyframe(2, 0, back=(-1, -2))],
        "options": {"fps": 2, "length": 2, "mode": "single"},
    },
}

# 采样点单位是秒。
SAMPLES = [0.0, 0.25, 0.48, 0.5, 0.52, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0]


class SceneTimelineEvaluatorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-timeline-eval-"
        )
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS, encoding="utf-8")
        binary = directory / "scene-timeline-eval"
        compilation = subprocess.run(
            [
                "swiftc",
                str(IR_SOURCE),
                str(EVALUATOR_SOURCE),
                str(harness),
                "-o",
                str(binary),
            ],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary)],
            input=json.dumps({"cases": CASES, "samples": SAMPLES}),
            check=True,
            capture_output=True,
            text=True,
        )
        cls.result = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def at(self, name, seconds):
        index = SAMPLES.index(seconds)
        entry = self.result[name]
        return entry["frames"][index], entry["values"][index]

    def test_single_advances_then_holds_the_final_value(self) -> None:
        # fps=15 → 0.5s 落在第 7.5 帧，正好是 15 帧段的中点
        frame, values = self.at("single", 0.5)
        self.assertAlmostEqual(frame, 7.5)
        self.assertAlmostEqual(values[0], 0.5)
        # 到达末帧后不再前进，值保持末值而不是回绕
        for seconds in (1.0, 1.5, 3.0):
            frame, values = self.at("single", seconds)
            self.assertAlmostEqual(frame, 15.0)
            self.assertAlmostEqual(values[0], 0.0)

    def test_default_handles_apply_bezier_ease_in_and_out(self) -> None:
        self.assertAlmostEqual(self.at("single", 0.25)[1][0], 0.894107456975)
        self.assertAlmostEqual(self.at("single", 0.75)[1][0], 0.105892543025)

    def test_single_starts_at_the_authored_first_value(self) -> None:
        frame, values = self.at("single", 0.0)
        self.assertAlmostEqual(frame, 0.0)
        self.assertAlmostEqual(values[0], 1.0)

    def test_start_paused_never_advances(self) -> None:
        for seconds in SAMPLES:
            frame, values = self.at("start_paused", seconds)
            self.assertAlmostEqual(frame, 0.0)
            self.assertAlmostEqual(values[0], 1.0)

    def test_loop_wraps_on_absolute_time(self) -> None:
        # fps=4、length=2 → 周期 0.5s
        _, quarter = self.at("loop_vector", 0.25)
        self.assertAlmostEqual(quarter[2], TAU / 2)
        # 0.5s 是整周期边界，回到起点而不是停在末值
        frame, boundary = self.at("loop_vector", 0.5)
        self.assertAlmostEqual(frame, 0.0)
        self.assertAlmostEqual(boundary[2], 0.0)
        # 跨多个周期后仍与首周期同相位
        _, later = self.at("loop_vector", 0.75)
        self.assertAlmostEqual(later[2], TAU / 2)
        _, much_later = self.at("loop_vector", 3.0)
        self.assertAlmostEqual(much_later[2], 0.0)

    def test_vector_lanes_are_evaluated_independently(self) -> None:
        _, values = self.at("loop_vector", 0.25)
        self.assertEqual(len(values), 3)
        # 只有 c2 是非零旋转，前两轴保持 0
        self.assertAlmostEqual(values[0], 0.0)
        self.assertAlmostEqual(values[1], 0.0)
        self.assertGreater(values[2], 0.0)

    def test_zero_endpoints_preserve_each_components_handles(self) -> None:
        self.assertEqual(self.at("zero_endpoints", 0.5)[1], [0.0, 0.75, -0.75])
        for t in (0.0, 1.0):
            self.assertEqual(self.at("zero_endpoints", t)[1], [0.0, 0.0, 0.0])

    def test_mirror_reverses_at_the_end_and_repeats(self) -> None:
        # fps=10、length=10 → 单程 1s，周期 2s
        self.assertAlmostEqual(self.at("mirror", 0.5)[1][0], 0.5)
        self.assertAlmostEqual(self.at("mirror", 1.0)[1][0], 1.0)
        # 折返段：1.5s 与 0.5s 同值
        self.assertAlmostEqual(self.at("mirror", 1.5)[1][0], 0.5)
        # 一个完整周期后回到起点
        self.assertAlmostEqual(self.at("mirror", 2.0)[0], 0.0)
        self.assertAlmostEqual(self.at("mirror", 2.0)[1][0], 0.0)
        # 第二个周期与第一个一致
        self.assertAlmostEqual(self.at("mirror", 3.0)[1][0], 1.0)

    def test_interpolation_picks_the_correct_keyframe_span(self) -> None:
        # 0→10 帧升到 1，再 10→30 帧回到 0
        self.assertAlmostEqual(self.at("three_keyframes", 0.5)[1][0], 0.5)
        self.assertAlmostEqual(self.at("three_keyframes", 1.0)[1][0], 1.0)
        # 1.5s → 第 15 帧，落在第二段 1/4 处
        self.assertAlmostEqual(
            self.at("three_keyframes", 1.5)[1][0], 0.894107456975
        )
        self.assertAlmostEqual(self.at("three_keyframes", 2.0)[1][0], 0.5)

    def test_long_lanes_use_binary_span_search(self) -> None:
        source = EVALUATOR_SOURCE.read_text(encoding="utf-8")
        interpolation = source.split(
            "private nonisolated static func value(\n        in lane:", 1
        )[1].split(
            "private nonisolated static func wrappingLength(", 1
        )[0]
        self.assertIn("var lower = 0", interpolation)
        self.assertIn("var upper = lane.count", interpolation)
        self.assertIn("let middle = (lower + upper) / 2", interpolation)
        self.assertIn("lane[middle].frame > frame", interpolation)
        self.assertNotIn("firstIndex(where:", interpolation)

    def test_disabled_handles_are_exactly_linear(self) -> None:
        self.assertAlmostEqual(self.at("linear_disabled", 0.25)[1][0], 0.25)
        self.assertAlmostEqual(self.at("linear_disabled", 0.75)[1][0], 0.75)

    def test_one_sided_and_custom_real_wire_handles_are_consumed(self) -> None:
        self.assertAlmostEqual(
            self.at("one_sided_text_width", 0.25)[1][0], 795.344953154041
        )
        self.assertAlmostEqual(
            self.at("custom_camera", 0.25)[1][0], -81.543119865411
        )
        self.assertAlmostEqual(self.at("custom_camera", 0.5)[1][0], -46.25)
        self.assertAlmostEqual(
            self.at("custom_camera", 0.75)[1][0], -13.014274336136
        )

    def test_halfspan_handles_match_both_prospective_fractional_seeks(self) -> None:
        # Independent polynomial roots frozen before the two official seeks,
        # precision rechecked with 60-digit arithmetic, not fitted to readouts.
        for seconds, asymmetric, symmetric in (
            (0.48, 265.423875799957, 268.574704190056),
            (0.52, 296.554400973571, 331.425295809944),
        ):
            for name, expected in (("halfspan_asymmetric", asymmetric),
                                   ("halfspan_symmetric_outer", symmetric)):
                with self.subTest(case=name, seconds=seconds):
                    frame, values = self.at(name, seconds)
                    self.assertAlmostEqual(frame, seconds * 60)
                    self.assertAlmostEqual(values[0], expected, places=8)

    def test_halfspan_keeps_y_offsets_and_lane_identity(self) -> None:
        for seconds, asymmetric, symmetric, wrong_y_half in (
            (0.48, 265.423875799957, 268.574704190056, 256.894667099113),
            (0.52, 296.554400973571, 331.425295809944, 295.693114846624),
        ):
            values = self.at("renamed_vector_halfspan", seconds)[1]
            for actual, expected in zip(values, (600 * seconds, asymmetric, symmetric)):
                self.assertAlmostEqual(actual, expected, places=8)
            # Halving Y as well would be a different curve, even with identical X.
            self.assertGreater(abs(values[1] - wrong_y_half), 0.5)

    def test_halfspan_inclusive_bounds_have_one_intersection(self) -> None:
        for seconds, expected in ((0.48, 197.401443199398),
                                  (0.52, 402.598556800602)):
            self.assertAlmostEqual(self.at("halfspan_endpoint_bounds", seconds)[1][0],
                                   expected, places=8)
        self.assertAlmostEqual(self.at("halfspan_endpoint_bounds", 0.5)[1][0], 300)

    def test_missing_and_disabled_handles_keep_fractional_linear_seeks(self) -> None:
        for name in ("missing_handles", "disabled_outer_handles"):
            for seconds in (0.48, 0.52):
                with self.subTest(case=name, seconds=seconds):
                    self.assertAlmostEqual(self.at(name, seconds)[1][0], 600 * seconds)

    def test_frames_before_and_after_the_lane_hold_the_endpoints(self) -> None:
        # lane 只覆盖第 10～20 帧，之前保持首值、之后保持末值，不外推
        self.assertAlmostEqual(self.at("offset_lane", 0.0)[1][0], 5.0)
        self.assertAlmostEqual(self.at("offset_lane", 0.5)[1][0], 5.0)
        self.assertAlmostEqual(self.at("offset_lane", 1.5)[1][0], 10.0)
        self.assertAlmostEqual(self.at("offset_lane", 2.0)[1][0], 15.0)
        self.assertAlmostEqual(self.at("offset_lane", 3.0)[1][0], 15.0)

    def test_wrap_loop_interpolates_last_to_next_first_with_boundary_handles(self) -> None:
        # frame 120 lies 28/58 through the real 92...150 wrap segment. Expected value
        # is independently locked from the authored cubic, not copied from Swift output.
        frame, values = self.at("wrap_custom", 4.0)
        self.assertAlmostEqual(frame, 120.0)
        self.assertAlmostEqual(values[0], 0.511297427631, places=10)
        # Exact period boundary returns the authored first keyframe without duplicate endpoint.
        frame, values = self.at("wrap_custom", 5.0)
        self.assertAlmostEqual(frame, 0.0)
        self.assertAlmostEqual(values[0], 0.0)

    def test_out_of_range_component_returns_nothing(self) -> None:
        for name in CASES:
            with self.subTest(case=name):
                self.assertEqual(self.result[name]["outOfRangeComponent"], "-")


if __name__ == "__main__":
    unittest.main()
