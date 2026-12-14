#!/usr/bin/env python3
"""Timeline IR 无损解析门。

正向 fixture 是从 45 样本隔离缓存中逐字提取的作者 `scene.json` 片段：

  * `single_start_paused` —— `2067939514` 的 effect `multiply`（fps=15/length=15，
    `startpaused: true`，`wraploop: null`）
  * `loop_relative_vector` —— `2134765860` 的 layer `angles`（fps=4/length=2，
    三 lane，`relative: true`，c2 末值 2π）
  * `single_preview_value` —— `2902406982` 的 effect `multiply`（fps=120/length=60，
    带 `previewvalue`）

`mirror_wrap_loop` 与 `tangent_disabled` 是在同一真实结构上改单个字段得到的派生
fixture，用来覆盖随包样本中存在但未逐字 dump 的 `mode: mirror`、`wraploop: true`
和 `enabled: false` 三种取值。
"""

from __future__ import annotations

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE = (
    REPOSITORY_ROOT
    / "MyWallpaperX/Core/SteamWorkshopScene/Format/SceneTimelineAnimation.swift"
)

HARNESS = r'''
import Foundation

@main
enum Harness {
    static func main() throws {
        var output: [String: Any] = [:]
        let cases = try JSONSerialization.jsonObject(
            with: Data(FileHandle.standardInput.readDataToEndOfFile())
        ) as! [String: [String: Any]]
        for (name, rawHost) in cases {
            var host = rawHost
            // JSON has no nonfinite numbers. Exercise this parser boundary with
            // typed Doubles after transport; the overflow case remains JSON-only.
            if name == "front_nonfinite" || name == "back_nonfinite" {
                var animation = host["animation"] as! [String: Any]
                var lane = animation["c0"] as! [[String: Any]]
                let side = name == "front_nonfinite" ? "front" : "back"
                let index = side == "front" ? 0 : lane.count - 1
                var tangent = lane[index][side] as! [String: Any]
                tangent["x"] = side == "front" ? Double.nan : -Double.infinity
                lane[index][side] = tangent
                animation["c0"] = lane
                host["animation"] = animation
            }
            if name == "event_nonfinite" {
                var animation = host["animation"] as! [String: Any]
                var options = animation["options"] as! [String: Any]
                options["events"] = [["frame": Double.nan, "name": "not finite"]]
                animation["options"] = options
                host["animation"] = animation
            }
            let result = SceneTimelineAnimationParser.parse(host: host)
            var entry: [String: Any] = [
                "diagnostics": result.diagnostics.map { diagnostic in
                    [
                        "code": diagnostic.code.rawValue,
                        "lane": diagnostic.laneIndex.map(String.init) ?? "-",
                    ]
                },
            ]
            if let animation = result.animation {
                entry["animation"] = encode(animation)
                let data = try JSONEncoder().encode(animation.options)
                entry["metadataRoundTrip"] = try JSONDecoder().decode(
                    SceneTimelineOptions.self, from: data) == animation.options
            }
            output[name] = entry
        }
        let data = try JSONSerialization.data(
            withJSONObject: output, options: [.sortedKeys]
        )
        print(String(decoding: data, as: UTF8.self))
    }

    static func encode(_ animation: SceneTimelineAnimation) -> [String: Any] {
        [
            "componentCount": animation.componentCount,
            "isRelative": animation.isRelative,
            "previewValue": animation.previewValue.map { "\($0)" } ?? "-",
            "options": [
                "fps": animation.options.fps,
                "length": animation.options.length,
                "mode": animation.options.mode.rawValue,
                "startsPaused": animation.options.startsPaused,
                "name": animation.options.name ?? "-",
                "wrapsLoop": animation.options.wrapsLoop,
                "smoothing": animation.options.smoothing.map { "\($0)" } ?? "-",
                "stiffness": animation.options.stiffness.map { "\($0)" } ?? "-",
                "parent": animation.options.parent?.key ?? "-",
                "children": animation.options.children.map(\.key),
                "durationSeconds": animation.options.durationSeconds,
                "events": animation.options.events.map { ["frame": $0.frame, "name": $0.name] },
                "eventDiagnostics": animation.options.eventDiagnostics,
            ] as [String: Any],
            "lanes": animation.lanes.map { lane in
                lane.map { keyframe in
                    [
                        "frame": keyframe.frame,
                        "value": keyframe.value,
                        "front": encode(keyframe.front),
                        "back": encode(keyframe.back),
                        "locksAngle": keyframe.locksAngle.map { $0 ? "true" : "false" } ?? "-",
                        "locksLength": keyframe.locksLength.map { $0 ? "true" : "false" } ?? "-",
                    ]
                }
            },
        ]
    }

    static func encode(_ tangent: SceneTimelineTangent?) -> Any {
        guard let tangent else { return "-" }
        return ["enabled": tangent.isEnabled, "x": tangent.x, "y": tangent.y]
    }
}
'''


def keyframe(frame, value, front=True, back=True):
    return {
        "back": {"enabled": back, "x": -1, "y": 0},
        "frame": frame,
        "front": {"enabled": front, "x": 1, "y": 0},
        "lockangle": True,
        "locklength": True,
        "value": value,
    }


CASES = {
    # --- 逐字提取的真实作者数据 ---
    "single_start_paused": {
        "value": 0,
        "animation": {
            "c0": [keyframe(0, 1), keyframe(15, 0)],
            "options": {
                "fps": 15,
                "length": 15,
                "mode": "single",
                "startpaused": True,
                "name": "淡入-789",
                "wraploop": None,
            },
        },
    },
    "loop_relative_vector": {
        "value": "0.00000 0.00000 0.00000",
        "animation": {
            "c0": [keyframe(0, 0), keyframe(2, 0)],
            "c1": [keyframe(0, 0), keyframe(2, 0)],
            "c2": [keyframe(0, 0), keyframe(2, 6.2831855)],
            "options": {"fps": 4, "length": 2, "mode": "loop"},
            "relative": True,
        },
    },
    "single_preview_value": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0), keyframe(60, 1)],
            "options": {
                "fps": 120,
                "length": 60,
                "mode": "single",
                "wraploop": None,
            },
            "previewvalue": 1,
        },
    },
    # --- 同结构派生 fixture ---
    "mirror_wrap_loop": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0), keyframe(30, 1)],
            "options": {
                "fps": 30,
                "length": 30,
                "mode": "mirror",
                "wraploop": True,
            },
        },
    },
    "tangent_disabled": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0, front=False, back=False), keyframe(30, 1)],
            "options": {"fps": 1.2, "length": 144, "mode": "loop"},
        },
    },
    "unused_boundary_tangents": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 1e308), keyframe(30, 1e308)],
            "options": {"fps": 30, "length": 30, "mode": "single"},
        },
    },
    "combined_group_parent": {
        "value": "0 0 0",
        "animation": {
            "c0": [keyframe(0, 0), keyframe(180, 1)],
            "c1": [keyframe(0, 0), keyframe(180, 1)],
            "c2": [keyframe(0, 0), keyframe(180, 1)],
            "options": {
                "children": [{"key": "zoom"}],
                "fps": 30,
                "length": 180,
                "mode": "single",
                "smoothing": None,
                "stiffness": None,
                "wraploop": None,
            },
            "relative": True,
        },
    },
    "combined_group_child": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0), keyframe(180, 1)],
            "options": {
                "fps": 30,
                "length": 180,
                "mode": "single",
                "parent": {"key": "origin"},
                "smoothing": None,
                "stiffness": None,
                "wraploop": None,
            },
        },
    },
    # --- Absence, value-source shape and malformed-input boundaries ---
    "no_animation": {"value": 1},
    "missing_options": {"value": 1, "animation": {"c0": [keyframe(0, 0)]}},
    "unknown_mode": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0)],
            "options": {"fps": 30, "length": 30, "mode": "pingpong"},
        },
    },
    "zero_fps": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0)],
            "options": {"fps": 0, "length": 30, "mode": "loop"},
        },
    },
    "unordered_frames": {
        "value": 1,
        "animation": {
            "c0": [keyframe(30, 0), keyframe(0, 1)],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "lane_gap": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0)],
            "c2": [keyframe(0, 0)],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "empty_lane": {
        "value": 1,
        "animation": {
            "c0": [],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "missing_lanes": {
        "value": 1,
        "animation": {"options": {"fps": 30, "length": 30, "mode": "loop"}},
    },
    "constant_child": {"value": 5, "animation": {"previewvalue": 7,
        "options": {"fps": 30, "length": 360, "mode": "single", "parent": {"key": "Drive"}}}},
    "leading_lane_gap": {"value": 5, "animation": {"c1": [keyframe(0, 5)],
        "options": {"fps": 30, "length": 30, "mode": "single"}}},
    "null_tangent_and_group_links": {
        "value": 1,
        "animation": {
            "c0": [
                {
                    "back": None,
                    "frame": 0,
                    "front": None,
                    "value": 0,
                },
                keyframe(30, 1),
            ],
            "options": {
                "fps": 30,
                "length": 30,
                "mode": "loop",
                "parent": None,
                "children": None,
            },
        },
    },
    "malformed_tangent": {
        "value": 1,
        "animation": {
            "c0": [
                {
                    "back": {"enabled": True, "x": -1, "y": 0},
                    "frame": 0,
                    "front": "1 0",
                    "value": 0,
                }
            ],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "out_of_segment_front_tangent": {
        "value": 1,
        "animation": {
            "c0": [
                {
                    "back": {"enabled": True, "x": -1, "y": 0},
                    "frame": 0,
                    "front": {"enabled": True, "x": 2.01, "y": 0},
                    "value": 0,
                }
            ],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "out_of_segment_back_tangent": {
        "value": 1,
        "animation": {
            "c0": [
                {
                    "back": {"enabled": True, "x": 0.01, "y": 0},
                    "frame": 0,
                    "front": {"enabled": True, "x": 1, "y": 0},
                    "value": 0,
                }
            ],
            "options": {"fps": 30, "length": 30, "mode": "loop"},
        },
    },
    "overflowing_segment_control": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 1e308), keyframe(30, 1e308)],
            "options": {"fps": 30, "length": 30, "mode": "single"},
        },
    },
    "malformed_group_parent": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0)],
            "options": {
                "fps": 30,
                "length": 30,
                "mode": "single",
                "parent": "origin",
            },
        },
    },
    "malformed_group_child": {
        "value": 1,
        "animation": {
            "c0": [keyframe(0, 0)],
            "options": {
                "fps": 30,
                "length": 30,
                "mode": "single",
                "children": [{"name": "zoom"}],
            },
        },
    },
}

CASES["unused_boundary_tangents"]["animation"]["c0"][0]["back"]["y"] = 1e308
CASES["unused_boundary_tangents"]["animation"]["c0"][-1]["front"]["y"] = 1e308
CASES["overflowing_segment_control"]["animation"]["c0"][0]["front"]["y"] = 1e308

# Wire X measures half of the adjacent frame span. Keep the raw domain here;
# only the evaluator converts it to normalized cubic control coordinates.
for name, front_x, back_x, enabled in (
    ("halfspan_bounds", 2, -2, True),
    ("halfspan_zero_handles", 0, 0, True),
    ("renamed_halfspan_outer", 1.05, -0.92, True),
    ("disabled_outside_domain", 3, -3, False),
    ("back_below_domain", 1, -2.01, True),
    ("front_wrong_side", -0.01, -1, True),
    ("front_nonfinite", 1, -1, True),
    ("back_nonfinite", 1, -1, True),
):
    first = keyframe(0, 0, front=enabled, back=enabled)
    last = keyframe(60, 600, front=enabled, back=enabled)
    first["front"].update(x=front_x, y=200)
    last["back"].update(x=back_x, y=-200)
    CASES[name] = {
        "value": 0,
        "animation": {
            "c0": [first, last],
            "options": {"fps": 60, "length": 60, "mode": "single", "name": name},
        },
    }


for name, events in {
    "event_raw_order": [{"frame": 15, "name": "probe"}, {"frame": -1.5, "name": ""},
                        {"frame": 15, "name": "probe"}, {"frame": 0, "name": "事件" * 600}],
    "event_invalid_rows": [None, {"frame": True, "name": "bool"}, {"frame": "1", "name": "string"},
                           {"frame": 1, "name": "nul\0name"}, {"frame": 1},
                           {"frame": 2.5, "name": ""}],
    "event_bad_table": {"frame": 1, "name": "not an array"},
    "event_null": None,
    "event_nonfinite": [],
}.items():
    CASES[name] = {"value": 1, "animation": {"c0": [keyframe(0, 0), keyframe(30, 1)],
        "options": {"fps": 30, "length": 30, "mode": "single", "events": events}}}


class SceneTimelineIRTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(prefix="mwx-scene-timeline-ir-")
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS, encoding="utf-8")
        binary = directory / "scene-timeline-ir"
        compilation = subprocess.run(
            ["swiftc", str(SOURCE), str(harness), "-o", str(binary)],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary)],
            input=json.dumps(CASES),
            check=True,
            capture_output=True,
            text=True,
        )
        cls.result = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def animation(self, name):
        entry = self.result[name]
        self.assertIn("animation", entry, f"{name} 应当解析成功: {entry}")
        return entry["animation"]

    def diagnostic_codes(self, name):
        return [d["code"] for d in self.result[name]["diagnostics"]]

    def test_authored_single_keeps_start_paused_and_frame_timebase(self) -> None:
        animation = self.animation("single_start_paused")
        options = animation["options"]
        self.assertEqual(options["mode"], "single")
        self.assertTrue(options["startsPaused"])
        self.assertEqual(options["name"], "淡入-789")
        # wraploop: null 必须落成 false，而不是被当作 true
        self.assertFalse(options["wrapsLoop"])
        self.assertEqual(options["fps"], 15)
        self.assertEqual(options["length"], 15)
        # 时长来自 length / fps，不是把 length 当秒
        self.assertAlmostEqual(options["durationSeconds"], 1.0)
        self.assertEqual(animation["componentCount"], 1)
        self.assertEqual(
            [k["value"] for k in animation["lanes"][0]], [1, 0]
        )
        self.assertEqual([k["frame"] for k in animation["lanes"][0]], [0, 15])

    def test_authored_vector_lane_keeps_order_and_relative_flag(self) -> None:
        animation = self.animation("loop_relative_vector")
        self.assertEqual(animation["componentCount"], 3)
        self.assertTrue(animation["isRelative"])
        self.assertEqual(animation["options"]["mode"], "loop")
        self.assertAlmostEqual(animation["options"]["durationSeconds"], 0.5)
        # lane 顺序即 component 下标：只有 c2 是非零旋转
        self.assertEqual([k["value"] for k in animation["lanes"][0]], [0, 0])
        self.assertEqual([k["value"] for k in animation["lanes"][1]], [0, 0])
        self.assertAlmostEqual(animation["lanes"][2][1]["value"], 6.2831855)

    def test_preview_value_is_retained_separately_from_authored_value(self) -> None:
        animation = self.animation("single_preview_value")
        self.assertEqual(animation["previewValue"], "1.0")
        self.assertAlmostEqual(animation["options"]["durationSeconds"], 0.5)

    def test_mirror_and_wrap_loop_round_trip(self) -> None:
        options = self.animation("mirror_wrap_loop")["options"]
        self.assertEqual(options["mode"], "mirror")
        self.assertTrue(options["wrapsLoop"])

    def test_disabled_tangent_and_fractional_fps_survive(self) -> None:
        animation = self.animation("tangent_disabled")
        first = animation["lanes"][0][0]
        self.assertFalse(first["front"]["enabled"])
        self.assertFalse(first["back"]["enabled"])
        # 第二个关键帧仍是 enabled，两侧独立保存
        self.assertTrue(animation["lanes"][0][1]["front"]["enabled"])
        self.assertEqual(animation["options"]["fps"], 1.2)
        self.assertAlmostEqual(animation["options"]["durationSeconds"], 120.0)

    def test_unused_boundary_tangents_do_not_reject_the_lane(self) -> None:
        animation = self.animation("unused_boundary_tangents")
        self.assertEqual(animation["lanes"][0][0]["back"]["y"], 1e308)
        self.assertEqual(animation["lanes"][0][-1]["front"]["y"], 1e308)
        self.assertEqual(self.diagnostic_codes("unused_boundary_tangents"), [])

    def test_editor_only_handle_locks_round_trip(self) -> None:
        first = self.animation("single_start_paused")["lanes"][0][0]
        self.assertEqual(first["locksAngle"], "true")
        self.assertEqual(first["locksLength"], "true")
        self.assertEqual(first["front"]["x"], 1)
        self.assertEqual(first["back"]["x"], -1)

    def test_halfspan_domain_preserves_raw_handles_and_renamed_metadata(self) -> None:
        for name, front_x, back_x in (
            ("halfspan_bounds", 2, -2),
            ("halfspan_zero_handles", 0, 0),
            ("renamed_halfspan_outer", 1.05, -0.92),
        ):
            with self.subTest(case=name):
                animation = self.animation(name)
                first, last = animation["lanes"][0]
                self.assertEqual(self.diagnostic_codes(name), [])
                self.assertEqual(animation["options"]["name"], name)
                self.assertEqual(first["front"]["x"], front_x)
                self.assertEqual(last["back"]["x"], back_x)
                self.assertEqual(first["front"]["y"], 200)
                self.assertEqual(last["back"]["y"], -200)

    def test_disabled_outside_domain_handles_remain_inert_metadata(self) -> None:
        name = "disabled_outside_domain"
        first, last = self.animation(name)["lanes"][0]
        self.assertEqual(self.diagnostic_codes(name), [])
        self.assertEqual(first["front"], {"enabled": False, "x": 3, "y": 200})
        self.assertEqual(last["back"], {"enabled": False, "x": -3, "y": -200})

    def test_combined_animation_group_links_round_trip(self) -> None:
        parent = self.animation("combined_group_parent")
        self.assertEqual(parent["options"]["children"], ["zoom"])
        self.assertEqual(parent["options"]["parent"], "-")
        child = self.animation("combined_group_child")
        self.assertEqual(child["options"]["parent"], "origin")
        self.assertEqual(child["options"]["children"], [])
        # 同组共享持有方的 mode/时长
        self.assertEqual(parent["options"]["mode"], child["options"]["mode"])
        self.assertEqual(
            parent["options"]["durationSeconds"], child["options"]["durationSeconds"]
        )

    def test_null_smoothing_and_stiffness_round_trip_as_absent(self) -> None:
        options = self.animation("combined_group_parent")["options"]
        self.assertEqual(options["smoothing"], "-")
        self.assertEqual(options["stiffness"], "-")

    def test_null_tangent_and_group_links_remain_valid_absence(self) -> None:
        animation = self.animation("null_tangent_and_group_links")
        first = animation["lanes"][0][0]
        self.assertEqual(first["front"], "-")
        self.assertEqual(first["back"], "-")
        self.assertEqual(animation["options"]["parent"], "-")
        self.assertEqual(animation["options"]["children"], [])

    def test_absent_animation_is_not_a_diagnostic(self) -> None:
        self.assertNotIn("animation", self.result["no_animation"])
        self.assertEqual(self.diagnostic_codes("no_animation"), [])

    def test_events_preserve_raw_order_and_diagnose_without_rejecting_curves(self) -> None:
        names = ("single_start_paused", "event_raw_order", "event_invalid_rows",
                 "event_bad_table", "event_null", "event_nonfinite")
        for name in names:
            with self.subTest(case=name):
                self.assertEqual(self.diagnostic_codes(name), [])
                self.assertTrue(self.result[name]["metadataRoundTrip"])
                self.assertEqual(self.animation(name)["componentCount"], 1)
        self.assertEqual(self.animation("event_raw_order")["options"]["events"],
                         CASES["event_raw_order"]["animation"]["options"]["events"])
        self.assertEqual(self.animation("event_invalid_rows")["options"]["events"],
                         [{"frame": 2.5, "name": ""}])
        for name, count in (("event_invalid_rows", 5), ("event_bad_table", 1),
                            ("event_nonfinite", 1), ("event_null", 0), ("single_start_paused", 0)):
            options = self.animation(name)["options"]
            self.assertEqual(len(options["eventDiagnostics"]), count, name)
            if name != "event_invalid_rows":
                self.assertEqual(options["events"], [], name)

    def test_omitted_lanes_preserve_clock_and_links_without_synthesizing_keyframes(self) -> None:
        for name, parent, preview, length in (("missing_lanes", "-", "-", 30), ("constant_child", "Drive", "7.0", 360)):
            with self.subTest(case=name):
                animation = self.animation(name)
                self.assertEqual(animation["componentCount"], 0)
                self.assertEqual(animation["lanes"], [])
                self.assertEqual(animation["options"]["parent"], parent)
                self.assertEqual((animation["options"]["fps"], animation["options"]["length"]), (30, length))
                self.assertEqual(animation["previewValue"], preview)
                self.assertEqual(self.diagnostic_codes(name), [])

    def test_malformed_animations_fail_closed_with_diagnostics(self) -> None:
        expected = {
            "missing_options": "missingOptions",
            "unknown_mode": "unknownMode",
            "zero_fps": "invalidFPS",
            "unordered_frames": "unorderedFrames",
            "lane_gap": "laneGap",
            "empty_lane": "emptyLane",
            "leading_lane_gap": "laneGap",
            "malformed_tangent": "invalidTangent",
            "out_of_segment_front_tangent": "invalidTangent",
            "out_of_segment_back_tangent": "invalidTangent",
            "back_below_domain": "invalidTangent",
            "front_wrong_side": "invalidTangent",
            "front_nonfinite": "nonFiniteValue",
            "back_nonfinite": "nonFiniteValue",
            "overflowing_segment_control": "nonFiniteValue",
            "malformed_group_parent": "invalidGroupReference",
            "malformed_group_child": "invalidGroupReference",
        }
        for name, code in expected.items():
            with self.subTest(case=name):
                self.assertNotIn("animation", self.result[name])
                self.assertIn(code, self.diagnostic_codes(name))


if __name__ == "__main__":
    unittest.main()
