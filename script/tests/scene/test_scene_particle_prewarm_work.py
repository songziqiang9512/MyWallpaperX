#!/usr/bin/env python3
"""Actual prewarm work against the production Parser, Simulator and recorder."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_particle_simulator import SWIFT_SOURCES

FIXTURE = Path(__file__).resolve().parents[1] / "fixtures/scene/particles/SceneParticlePrewarmWorkHarness.swift"


class SceneParticlePrewarmWorkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary = tempfile.TemporaryDirectory(prefix="mwx-prewarm-work-")
        cls.addClassCleanup(cls.temporary.cleanup)
        directory = Path(cls.temporary.name)
        paths = [*SWIFT_SOURCES, FIXTURE, Path(__file__),
                 Path(__file__).with_name("test_scene_particle_simulator.py")]
        before = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
        evidence = os.environ.get("MWX_SCENE_INTEGRATION_EVIDENCE")
        destination = Path(evidence) / "prewarm-work" if evidence else None
        if destination:
            destination.mkdir(parents=True, exist_ok=True)
            (destination / "inputs-before.json").write_text(json.dumps(before, indent=2))
        binary = directory / "prewarm-work"
        compiled = subprocess.run(
            [swiftc, "-O", "-D", "DEBUG", "-module-cache-path", str(directory / "module-cache"),
             *map(str, SWIFT_SOURCES), str(FIXTURE), "-o", str(binary)],
            capture_output=True, timeout=180,
        )
        if destination:
            (destination / "compile.stdout").write_bytes(compiled.stdout)
            (destination / "compile.stderr").write_bytes(compiled.stderr)
        if compiled.returncode:
            raise RuntimeError(compiled.stderr.decode(errors="replace"))
        actual = subprocess.run([str(binary)], capture_output=True, timeout=90)
        after = {str(p): hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in before}
        if destination:
            (destination / "runtime.stdout").write_bytes(actual.stdout)
            (destination / "runtime.stderr").write_bytes(actual.stderr)
            (destination / "identity.json").write_text(json.dumps({
                "inputsBefore": before, "inputsAfter": after, "inputsStable": before == after,
                "binarySHA256": hashlib.sha256(binary.read_bytes()).hexdigest(),
                "returnCode": actual.returncode,
            }, indent=2))
        if before != after:
            raise RuntimeError("prewarm inputs changed during compilation/execution")
        if actual.returncode:
            raise RuntimeError(actual.stderr.decode(errors="replace"))
        cls.result = json.loads(actual.stdout)

    def assertReplay(self, row: dict) -> None:
        for fact in ("sameObservableState", "sameHistory", "nextStepObservableState", "nextStepEvents",
                     "nextStepHistory", "continuedHandoff", "retainedSnapshotUnchanged", "drained"):
            self.assertTrue(row[fact], (fact, row))

    def test_sparse_capacity_and_renaming_complete_with_exact_live_handoff(self) -> None:
        rows = self.result["sparse"]["rows"]
        self.assertEqual([row["name"] for row in rows], ["ordinary", "renamed"])
        for row in rows:
            with self.subTest(name=row["name"]):
                self.assertReplay(row)
                self.assertEqual(row["time"], 60)
                self.assertEqual(row["completedSteps"], 1920)
                self.assertEqual(row["handoffCadences"], 2048)
                self.assertFalse(row["limited"], row)
                self.assertTrue(row["renamedEquivalent"], row)
                self.assertGreater(row["population"], 0)
                self.assertLess(row["population"], 64)
                self.assertEqual(row["historyCount"], 36)
                self.assertTrue(row["historyHasPopulation"])

    def test_instance_rate_applies_at_live_handoff_after_full_warmup(self) -> None:
        row = self.result["sparse"]["scaledClock"]
        self.assertReplay(row)
        self.assertEqual(row["completedSteps"], 288)
        self.assertEqual(row["time"], 9)
        self.assertFalse(row["limited"], row)
        self.assertGreater(row["deaths"], 0)

    def test_color_change_reprojects_for_live_particles_and_rollback(self) -> None:
        current, legacy = self.result["colorChangeInstance"]
        for row, colors in (
            (current, ([0, .4, .8], [.8, .2, .1], [1, 191 / 255, 0])),
            (legacy, ([0, .16, .64], [0, .08, .08], [0, .4 * 191 / 255, 0])),
        ):
            initial, updated, restored = colors
            for field, expected in (("initial", initial), ("updated", updated),
                                    ("restoredCurve", restored), ("replayed", initial),
                                    ("unavailableCurve", [0, .4, .8])):
                with self.subTest(field=field, expected=expected):
                    for actual, reference in zip(row[field], expected, strict=True):
                        self.assertAlmostEqual(actual, reference, places=12)
            self.assertTrue(row["retainedID"])
            self.assertFalse(row["prewarmHasEvents"])

    def test_failed_birth_and_short_lived_work_complete_and_drain(self) -> None:
        for name, row in self.result["workload"].items():
            with self.subTest(name=name):
                self.assertReplay(row)
                self.assertFalse(row["limited"], row)
                self.assertEqual(row["completedSteps"], 1920)
                self.assertEqual(row["time"], 60)
                self.assertGreater(row["nextID"], 0)
                if name == "failed-initializer":
                    self.assertEqual(row["population"], 0)
                    self.assertEqual(row["acceptedBirths"], 0)
                    self.assertEqual(row["processedPopulation"], 0)
                else:
                    self.assertEqual(row["population"], 1000)
                    self.assertGreater(row["processedPopulation"], 0)
                    self.assertEqual(row["acceptedBirths"], row["nextID"])
                    self.assertGreater(row["deaths"], 0)
                    self.assertEqual(row["deaths"] + row["population"], row["acceptedBirths"])

    def test_empty_capacity_keeps_its_simulation_clock(self) -> None:
        rows = self.result["emptySystems"]
        for name in ("capacity", "boids", "dispatch"):
            row = rows["empty-" + name]
            with self.subTest(name=name):
                self.assertEqual(row["population"], 0)
                self.assertEqual(row["nextID"], 0)
                self.assertEqual(row["time"], 60)
                self.assertFalse(row["limited"], row)

    def test_child_step_bound_and_complete_root_partial_step_stay_distinct(self) -> None:
        row = self.result["bounds"]
        self.assertEqual(row["childTime"], 7.5)
        self.assertTrue(row["childLimited"])
        self.assertEqual(row["exactTime"], 112.5)
        self.assertFalse(row["exactLimited"])
        self.assertEqual(row["overTime"], 112.5 + 1 / 32)
        self.assertFalse(row["overLimited"])
        self.assertEqual(row["partialTime"], 8 + 1 / 128)
        self.assertEqual(row["partialAge"], 8 + 1 / 128 - 1 / 32)
        self.assertEqual(row["partialX"], 512.5)
        self.assertEqual(row["partialHistoryCount"], 8)
        self.assertFalse(row["partialLimited"])
        self.assertTrue(row["partialDrained"])

    def test_zero_live_rate_freezes_the_prewarmed_particle_and_resumes_without_debt(self) -> None:
        row = self.result["bounds"]
        self.assertEqual(row["frozenTime"], row["partialTime"])
        self.assertTrue(row["frozenParticleMatches"])
        self.assertEqual(row["resumedTime"], row["partialTime"] + 1 / 32)
        self.assertEqual(row["resumedX"], row["partialX"] + 2)

    def test_complete_mode_runs_dense_boids_and_beyond_the_bounded_ceiling(self) -> None:
        expected = {"dense": (1920, 60, 20_000, 0),
                    "boids": (1920, 60, 64, 8), "beyond3600": (4096, 128, 2, 8)}
        for name, (steps, duration, population, history) in expected.items():
            row = self.result["complete"][name]
            with self.subTest(name=name):
                self.assertReplay(row)
                self.assertEqual(row["completedSteps"], steps)
                self.assertEqual(row["time"], duration)
                self.assertEqual(row["population"], population)
                self.assertEqual(row["historyCount"], history)
                self.assertFalse(row["limited"])
                self.assertEqual(row["handoffCadences"], 8)
                if history:
                    self.assertTrue(row["historyHasPopulation"])

    def test_complete_mode_preserves_the_fractional_last_slice_and_history(self) -> None:
        row = self.result["complete"]["partial"]
        self.assertEqual(row["time"], 128 + 1 / 128)
        self.assertEqual(row["age"], 128 + 1 / 128 - 1 / 32)
        self.assertEqual(row["x"], 8192.5)
        self.assertTrue(row["samePlainLinearState"])
        self.assertTrue(row["samePlainHistory"])
        self.assertEqual(row["historyCount"], 8)
        self.assertFalse(row["limited"])
        self.assertTrue(row["drained"])

    def test_cancellation_stops_at_complete_steps_without_changing_live_handoff(self) -> None:
        expected = {"beforeStart": 0, "threeSteps": 3, "step240": 240,
                    "step241": 241, "childCancelled": 3}
        for name, steps in expected.items():
            row = self.result["cancellation"][name]
            with self.subTest(name=name):
                self.assertReplay(row)
                self.assertEqual(row["time"], steps / 32)
                self.assertEqual(row["cancellationChecks"], steps + 1)
                self.assertTrue(row["checksOnlyDuringWarmup"])
                self.assertTrue(row["cancelled"])
                self.assertTrue(row["limited"])

        row = self.result["cancellation"]["continues"]
        self.assertReplay(row)
        self.assertEqual(row["time"], 20)
        self.assertEqual(row["cancellationChecks"], 640)
        self.assertTrue(row["checksOnlyDuringWarmup"])
        self.assertFalse(row["cancelled"])
        self.assertFalse(row["limited"])

    def test_death_compaction_preserves_order_payload_and_retained_history(self) -> None:
        expected = {
            "none": ([], [0, 1, 2, 3, 4, 5, 6, 7]),
            "prefix": ([0, 1], [2, 3, 4, 5, 6, 7]),
            "interior": ([2, 5], [0, 1, 3, 4, 6, 7]),
            "mixed": ([0, 1, 4, 6], [2, 3, 5, 7]),
            "all": ([0, 1, 2, 3, 4, 5, 6, 7], []),
        }
        for name, (deaths, survivors) in expected.items():
            with self.subTest(name=name):
                row = self.result["orderedDeaths"][name]
                self.assertEqual(row["retainedIDs"], list(range(8)))
                self.assertEqual(row["retainedAges"], [2 / 32] * 8)
                self.assertEqual(row["deaths"], deaths)
                self.assertEqual(row["deathSizes"], [identity + 1 for identity in deaths])
                self.assertEqual(row["deathAges"], [3 / 32] * len(deaths))
                self.assertEqual(row["deathAlphas"], [0.5] * len(deaths))
                self.assertEqual(row["survivorAlphas"], [0.5] * len(survivors))
                self.assertEqual(row["survivors"], survivors)
                self.assertEqual(row["cachedIDs"], survivors)
                self.assertEqual(row["historyIDs"], [survivors])

    def test_field_writer_baselines_preserve_birth_values_and_do_not_accumulate(self) -> None:
        # (size, color, alpha): alpha 0.1875 is one 0.5 alphaChange on the 0.375
        # birth value; movementOnly has no writer, so all three resets are skipped.
        expected = {"none": (7, [1, 0, 1], 0.1875), "size": (14, [1, 0, 1], 0.1875),
                    "oscillate": (21, [1, 0, 1], 0.1875),
                    "twoSizeWriters": (42, [1, 0, 1], 0.1875),
                    "color": (7, [0.5, 0, 0.75], 0.1875),
                    "combined": (42, [0.5, 0, 0.75], 0.1875),
                    "renamed": (42, [0.5, 0, 0.75], 0.1875),
                    "movementOnly": (7, [1, 0, 1], 0.375)}
        rows = self.result["fieldWriters"]["rows"]
        self.assertEqual(set(rows), set(expected))
        for name, (size, color, alpha) in expected.items():
            row = rows[name]
            with self.subTest(name=name):
                self.assertReplay(row)
                self.assertEqual(row["prewarm"]["age"], 1 - 1 / 32)
                self.assertEqual(row["live"]["age"], 1.25 - 1 / 32)
                for phase in ("prewarm", "live"):
                    state = row[phase]
                    self.assertEqual((state["size"], state["color"]), (size, color))
                    self.assertEqual((state["initialSize"], state["initialColor"]), (7, [1, 0, 1]))
                    self.assertEqual((state["alpha"], state["initialAlpha"]), (alpha, 0.375))

    def test_each_size_change_consumes_the_current_instance_size(self) -> None:
        self.assertEqual(self.result["sizeChangeInstance"], {
            "birthOnly": [16, 16, 16, 16, 16, 16],
            "unit": [8, 8, 4, 4, 8, 8],
            "smaller": [4, 2, 2, 2, 2, 4],
            "larger": [16, 32, 8, 8, 32, 16],
            "renamed": [16, 32, 8, 8, 32, 16],
            "twice": [16, 64, 4, 4, 64, 16],
            "disabled": [8, 8, 8, 8, 8, 8],
            "withOscillation": [16, 96, 24, 24, 96, 16],
        })

    def test_birth_step_moves_at_zero_age_before_appearance_and_lifetime_advance(self) -> None:
        row = self.result["birthStep"]
        frames = row["live"]
        expected = [
            [(0, 1, 0, 20, 0.3125)],
            [(0, 2, 1 / 32, 12, 0.1875), (1, 1, 0, 20, 0.3125)],
            [(0, 3, 2 / 32, 4, 0.0625), (1, 2, 1 / 32, 12, 0.1875)],
            [(1, 3, 2 / 32, 4, 0.0625)],
            [],
        ]
        self.assertEqual(len(frames), len(expected))
        for step, (frame, particles) in enumerate(zip(frames, expected), start=1):
            with self.subTest(step=step):
                self.assertEqual(len(frame["particles"]), len(particles))
                for actual, (identity, x, age, size, alpha) in zip(frame["particles"], particles):
                    self.assertEqual((actual["id"], actual["x"], actual["age"]), (identity, x, age))
                    self.assertAlmostEqual(actual["size"], size, places=5)
                    self.assertAlmostEqual(actual["alpha"], alpha, places=6)
        self.assertEqual([frame["births"] for frame in frames], [[0], [1], [], [], []])
        self.assertEqual([[(particle["id"], particle["age"]) for particle in frame["deaths"]]
                          for frame in frames], [[], [], [], [(0, 3 / 32)], [(1, 3 / 32)]])
        self.assertEqual(row["prewarm"], {"particles": frames[0]["particles"], "births": [], "deaths": []})
        self.assertEqual(row["handoff"], frames[1])

    def test_leading_death_compaction_keeps_live_order_and_history(self) -> None:
        partial = self.result["compaction"]["partial"]
        self.assertEqual(partial["firstDeaths"], list(range(70)))
        self.assertEqual(partial["firstSurvivors"], list(range(70, 96)))
        self.assertEqual(partial["firstHistory"], [list(range(70, 96))])
        self.assertEqual(partial["deaths"], [])
        self.assertEqual(partial["survivors"], list(range(70, 96)))
        self.assertEqual(partial["ages"], [4 / 32] * 26)
        self.assertEqual(partial["history"], [list(range(70, 96)), list(range(70, 96))])
        self.assertEqual(partial["nextSurvivors"], list(range(70, 96)))
        self.assertEqual(partial["nextAges"], [5 / 32] * 26)
        all_row = self.result["compaction"]["all"]
        self.assertEqual(all_row["firstDeaths"], list(range(96)))
        self.assertEqual(all_row["firstSurvivors"], [])
        self.assertEqual(all_row["firstHistory"], [[]])
        self.assertEqual(all_row["deaths"], [])
        self.assertEqual(all_row["survivors"], [])
        self.assertEqual(all_row["history"], [[], []])
        self.assertEqual(all_row["nextSurvivors"], [])
        # Dead prefix below the threshold followed by a leading and an interior
        # death: the split compaction must keep authored order and payload.
        mixed = self.result["compaction"]["mixed"]
        mixed_survivors = [index for index in range(4, 96) if index != 40]
        self.assertEqual(mixed["firstDeaths"], [0, 1, 2])
        self.assertEqual(mixed["firstSurvivors"], list(range(3, 96)))
        self.assertEqual(mixed["firstHistory"], [list(range(3, 96))])
        self.assertEqual(mixed["deaths"], [3, 40])
        self.assertEqual(mixed["survivors"], mixed_survivors)
        self.assertEqual(mixed["ages"], [4 / 32] * 91)
        self.assertEqual(mixed["history"], [list(range(3, 96)), mixed_survivors])
        self.assertEqual(mixed["nextSurvivors"], mixed_survivors)
        self.assertEqual(mixed["nextAges"], [5 / 32] * 91)

    def test_appearance_uses_live_offsets_and_keeps_the_retained_view(self) -> None:
        self.assertEqual(self.result["appearanceWithDeadPrefix"], [
            [2, 0.5, 2, 1, 1, 1], [3, 0.5, 2, 1, 1, 1], [4, 0.5, 2, 1, 1, 1],
            [2, 0.5, 2, 1, 0, 0], [3, 0.25, 4, 0.5, 0.5, 0.25], [4, 0, 6, 0, 1, 0.5],
        ])

    def test_scalar_oscillations_follow_the_prior_writers_and_live_offsets(self) -> None:
        self.assertEqual(self.result["oscillationsWithDeadPrefix"], [
            [2, 0.5, 2, 1, 1, 1], [3, 0.5, 2, 1, 1, 1], [4, 0.5, 2, 1, 1, 1],
            [2, 0.25, 2, 1, 0, 0], [3, 0.1875, 6, 0.5, 0.5, 0.25], [4, 0, 12, 0, 1, 0.5],
        ])

    def test_follower_lookup_matches_live_identity_after_deaths_and_rollback(self) -> None:
        self.assertEqual(self.result["followerIdentityLookup"], [True] * 5)

    def test_live_and_zero_step_render_views_share_nonzero_head_storage(self) -> None:
        rows = self.result["liveRenderStorage"]
        self.assertEqual([row["prefix"] for row in rows], list(range(1, 64)))
        for row in rows:
            prefix = row["prefix"]
            with self.subTest(prefix=prefix):
                self.assertEqual(row["deaths"], list(range(prefix)))
                self.assertEqual(row["survivors"], list(range(prefix, 96)))
                self.assertEqual(row["zeroStepSurvivors"], row["survivors"])
                for field in ("sharedLiveRange", "isolatedMutation", "restoredStorage", "restoredParticles"):
                    self.assertTrue(row[field], (field, row))

    def test_event_color_writer_resets_when_follow_payload_becomes_unusable(self) -> None:
        row = self.result["fieldWriters"]["event"]
        self.assertReplay(row)
        self.assertTrue(row["sameParticle"])
        self.assertEqual(row["prewarm"]["color"], [0.25, 0.5, 0.75])
        self.assertEqual(row["validLive"]["color"], [0.25, 0.5, 0.75])
        self.assertEqual(len(row["unavailableLive"]), 3)
        for state in row["unavailableLive"]:
            self.assertEqual(state["color"], [1, 0, 1])
        self.assertEqual(row["recoveredLive"]["color"], [0, 0.25, 1])
        for state in (row["prewarm"], row["validLive"], *row["unavailableLive"], row["recoveredLive"]):
            self.assertEqual((state["size"], state["initialSize"]), (7, 7))
            self.assertEqual(state["initialColor"], [1, 0, 1])
            self.assertEqual((state["alpha"], state["initialAlpha"]), (0.1875, 0.375))


if __name__ == "__main__":
    unittest.main()
