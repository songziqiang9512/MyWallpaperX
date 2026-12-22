"""Versioned clip/trailer boundaries and MDLV0023 bounds through the real reader."""
import json
import os
from pathlib import Path
import struct
import subprocess
import unittest

from script.tests.scene import test_scene_puppet_animation as legacy


class SceneMdlPuppetAnimationBoundsTests(legacy.SceneMdlPuppetAnimationReaderTests):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.bounds = (-4.0, -2.0, 0.25, 8.0, 3.0, 11.0)

        def record(values=cls.bounds, *, flag=0, **kwargs):
            return legacy.animation_record(741, "Renamed bounds", 2, 2,
                modern_prefix=struct.pack("<6fB", *values, flag), **kwargs)

        cls.bounds_fixtures = {
            "bounds.mdl": legacy.build_mdl([record()]),
            "bounds-keyed-scalar.mdl": legacy.build_mdl([record(auxiliary=True)]),
            "bounds-zero-extent.mdl": legacy.build_mdl([record((2, -3, 1, 2, -3, 1))]),
            "bounds-renamed-λ.mdl": legacy.build_mdl([legacy.animation_record(
                1981, "Other clip", 3, 2, modern_prefix=struct.pack("<6fB", *cls.bounds, 0))]),
            "bounds-next-clip.mdl": legacy.build_mdl([
                record(), legacy.animation_record(742, "Next", 3, 2)]),
            "bounds-bad-next-track.mdl": legacy.build_mdl([
                record(), legacy.animation_record(742, "Next", 3, 2, bad_track_bytes=True)]),
            "bounds-bad-next-events.mdl": legacy.build_mdl([
                record(), legacy.animation_record(742, "Next", 3, 2,
                    events=[legacy.event_record(0.1, {"name": "bad", "frame": 3})])]),
        }
        curve_bytes = struct.pack("<I3f", 12, 0, 0.5, 1)
        known = struct.pack("<IfHH", 1, 17.29191017150879, 1, 0) + curve_bytes
        with_curves = record(auxiliary=True)
        assert with_curves.count(known) == 1
        # One event has an implicit curve and an explicit curve with a different ID.
        event = struct.pack("<fHH", 41.5, 2, 0) + curve_bytes + struct.pack("<H", 19) + curve_bytes
        other_event = struct.pack("<fHH", 62, 1, 0) + curve_bytes
        following = legacy.animation_record(1064, "Following clip", 3, 2, fps=20)
        for label, curves in (
            ("valid", struct.pack("<I", 2) + event + other_event),
            ("bad-count", struct.pack("<I", 2) + event),
            ("bad-size", struct.pack("<I", 1) + event[:-16] + struct.pack("<I3f", 8, 0, 0.5, 1)),
            ("truncated", struct.pack("<I", 1) + event[:-1]),
        ):
            cls.bounds_fixtures[f"pre-bounds-{label}.mdl"] = legacy.build_mdl([
                with_curves.replace(known, curves), following])
        for label, values in (
            ("nan", (float("nan"), -2, 0, 8, 3, 11)),
            ("inf", (-4, -2, 0, float("inf"), 3, 11)),
            ("reversed", (-4, 4, 0, 8, 3, 11)),
            ("large", (-1_000_001, -2, 0, 8, 3, 11)),
        ):
            cls.bounds_fixtures[f"bounds-bad-{label}.mdl"] = legacy.build_mdl([record(values)])
        for flag in (1, 2):
            cls.bounds_fixtures[f"bounds-bad-flag{flag}.mdl"] = legacy.build_mdl([record(flag=flag)])
        for size in (23, 24):
            prefix = struct.pack("<6f", *cls.bounds)[:size]
            cls.bounds_fixtures[f"bounds-short-{size}.mdl"] = legacy.build_mdl([
                legacy.animation_record(741, "Short", 2, 2, modern_prefix=prefix)])
        # Declared MDLA ends before any tail; only one external zero is supported.
        for label, tail in (("zero", b"\0"), ("nonzero", b"\1"), ("two", b"\0\0")):
            cls.bounds_fixtures[f"bounds-tail-{label}.mdl"] = cls.bounds_fixtures["bounds.mdl"] + tail
        options21 = dict(magic=b"MDLV0021", skeleton_marker=b"MDLS0003\0")
        cls.bounds_fixtures["bounds-21-rejected.mdl"] = legacy.build_mdl([record()], **options21)
        cls.bounds_fixtures["bounds-21-zero.mdl"] = legacy.build_mdl(**options21)
        # The existing 0021 physical-tail contract is not tightened by 0023.
        cls.bounds_fixtures["bounds-21-tail.mdl"] = cls.bounds_fixtures["bounds-21-zero.mdl"] + b"\2\3"
        options13 = dict(magic=b"MDLV0013", skeleton_marker=b"MDLS0001\0",
                         animation_marker=b"MDLA0001\0")

        def record13(clip_id=5031, name="Owned legacy clip", frames=4, **kwargs):
            # The existing maker just wrote ten zeros. Remove only six of those
            # synthetic trailer bytes; never slice parsed production records.
            return legacy.animation_record(clip_id, name, frames, 2,
                legacy_trailer=True, **kwargs)[:-6]

        cls.legacy13_samples = [(-6, 2, 0, 0, 0, 0, 1, 1, 1),
            (-4, 4, 1, 0.125, 0, 0, 1.25, 1, 1),
            (-2, 6, 2, 0.25, 0.125, 0.5, 1.5, 0.75, 1.25),
            (0, 8, 3, 0.375, 0.25, 0.75, 2, 0.5, 1.5)]
        first13 = record13()
        renamed13 = record13(9037, "Renamed λ motion", 3, fps=24,
                             track_samples={0: cls.legacy13_samples})
        cls.bounds_fixtures.update({
            "legacy13-four-zero.mdl": legacy.build_mdl([first13], **options13),
            "renamed-motion-source.mdl": legacy.build_mdl([renamed13], **options13),
            "legacy13-next-clip.mdl": legacy.build_mdl([first13, renamed13], **options13),
            "legacy13-short-zero.mdl": legacy.build_mdl([first13[:-1]], **options13),
            "legacy13-nonzero.mdl": legacy.build_mdl([first13[:-1] + b"\1"], **options13),
            "legacy13-long-zero.mdl": legacy.build_mdl([first13 + b"\0"], **options13),
            "legacy13-old-ten-zero.mdl": legacy.build_mdl([
                legacy.animation_record(5031, "Ten is not four", 4, 2, legacy_trailer=True)], **options13),
            "legacy13-bone-count.mdl": legacy.build_mdl([record13(declared_bones=3)], **options13),
            "legacy13-track-bytes.mdl": legacy.build_mdl([record13(bad_track_bytes=True)], **options13),
            "legacy13-nan.mdl": legacy.build_mdl([record13(nan_transform=True)], **options13),
            "legacy13-next-bad-track.mdl": legacy.build_mdl([
                first13, record13(9038, bad_track_bytes=True)], **options13),
            "legacy13-wrong-skeleton.mdl": legacy.build_mdl([first13],
                **{**options13, "skeleton_marker": b"MDLS0002\0"}),
            "legacy13-wrong-animation.mdl": legacy.build_mdl([first13],
                **{**options13, "animation_marker": b"MDLA0003\0"}),
            "legacy17-four-is-not-ten.mdl": legacy.build_mdl([first13], magic=b"MDLV0017",
                skeleton_marker=b"MDLS0002\0", animation_marker=b"MDLA0004\0"),
            "legacy17-ten-still-valid.mdl": legacy.build_mdl([
                legacy.animation_record(5031, "Existing ten", 4, 2, legacy_trailer=True)],
                magic=b"MDLV0017", skeleton_marker=b"MDLS0002\0", animation_marker=b"MDLA0004\0"),
        })
        tmp = Path(cls._tmp.name)
        paths = []
        for name, data in cls.bounds_fixtures.items():
            path = tmp / name
            path.write_bytes(data)
            paths.append(path)
        cls.direct_path = os.environ.get("MWX_TEST_DIRECT_MODEL_ANIMATION_MDL")
        if cls.direct_path:
            paths.append(Path(cls.direct_path))
        completed = subprocess.run([str(cls.binary), *map(str, paths)], capture_output=True, text=True)
        if completed.returncode:
            raise AssertionError(f"bounds harness failed:\n{completed.stderr}")
        cls.bounds_raw_output = completed.stdout
        cls.results.update({item["file"]: item for item in json.loads(completed.stdout)})

    def test_bounds_metadata_and_scalar_presence_are_retained(self):
        for name in ("bounds.mdl", "bounds-keyed-scalar.mdl", "bounds-renamed-λ.mdl"):
            with self.subTest(name=name):
                entry = self.results[name]
                self.assertTrue(entry["ok"], entry)
                clip = entry["animations"][0]
                self.assertEqual(clip["bounds"], list(self.bounds))
                self.assertEqual(clip["hasAuxiliaryScalarTrack"], name == "bounds-keyed-scalar.mdl")
        self.assertEqual(self.results["bounds-zero-extent.mdl"]["animations"][0]["bounds"],
                         [2, -3, 1, 2, -3, 1])
        self.assertTrue(self.results["valid.mdl"]["animations"][1]["hasAuxiliaryScalarTrack"])

    def test_pre_bounds_curves_preserve_following_clip_and_reject_bad_framing(self):
        entry = self.results["pre-bounds-valid.mdl"]
        self.assertTrue(entry["ok"], entry)
        first, following = entry["animations"]
        self.assertEqual((first["id"], first["bounds"], first["hasAuxiliaryScalarTrack"]),
                         (741, list(self.bounds), True))
        self.assertEqual((following["id"], following["fps"], following["sampleCounts"],
                          following["hasAuxiliaryScalarTrack"]), (1064, 20, [4, 4], False))
        for label in ("bad-count", "bad-size", "truncated"):
            self.assertFalse(self.results[f"pre-bounds-{label}.mdl"]["ok"])

    def test_mdmp_image_targets_bind_by_link_and_ordinal_with_local_fallback(self):
        original_curves = struct.pack("<IIHHI3f", 1, 0x418A55D5, 1, 0, 12, 0, 0.5, 1)

        def event(link, samples, *, second_id=1, flags=0, sample_bytes=12):
            payload = struct.pack("<fHHI3f", link, len(samples), flags, sample_bytes, *samples[0])
            if len(samples) == 2:
                payload += struct.pack("<HI3f", second_id, 12, *samples[1])
            return payload

        def clip(clip_id, *events):
            record = legacy.animation_record(clip_id, f"Renamed {clip_id} λ", 2, 2,
                auxiliary=True, modern_prefix=struct.pack("<6fB", *self.bounds, 0))
            assert record.count(original_curves) == 1
            return record.replace(original_curves, struct.pack("<I", len(events)) + b"".join(events))

        def shape(shape_id, name, rows, coverages, *, point_length=None):
            points = b"".join(struct.pack("<3h", *row) for row in rows)
            return (struct.pack("<II", shape_id, 43) + name.encode() + b"\0"
                + struct.pack("<I", len(points) if point_length is None else point_length) + points
                + struct.pack("<I", len(coverages) * 2)
                + struct.pack(f"<{len(coverages)}H", *coverages))

        def group(link, *shapes, flags=0):
            return struct.pack("<HfHH", len(shapes), link, 3202, flags) + b"".join(shapes)

        first_weights = [(0.0, 0.25, 1.0), (1.0, 0.5, 0.0)]
        first_clip = clip(601, event(16, first_weights))
        second_clip = clip(603, event(40, [(0.25, 1.0, 0.5)]))
        following = legacy.animation_record(607, "Motion after shapes", 2, 2, fps=24)
        points = [(32767, 0, -32768), (0, -32767, 0)]
        full = [32767, 32767]
        first_shape = shape(72, "renamed-first", points, full)
        second_shape = shape(42, "renamed-second", [(0, 32767, 0), (-32767, 0, 32767)], [16384, 0])
        group16 = group(16, first_shape, second_shape)
        group40 = group(40, shape(731, "independent", points, full))
        mdle_tail = b"MDLE0002\0" + struct.pack("<I", 0) + b"unconsumed\0"

        def model(main_clip=first_clip, groups=group16 + group40, *,
                  marker=b"MDMP0001\0", addresses=(0.0, 2.0, 1.0), end_delta=0, tail=mdle_tail):
            vertices = b"".join(struct.pack("<4f", 10, 20, 30, address) + b"\0" * 68
                                for address in addresses)
            mdla = legacy.build_mdl([main_clip, second_clip, following], mesh_prefix=vertices)
            end = len(mdla) + 13 + len(groups) + end_delta
            return mdla + marker + struct.pack("<I", end) + groups + tail

        variants = {
            "bound": model(),
            "short-rows": model(groups=group(16, shape(72, "short", points[:1], full[:1]),
                                              second_shape) + group40),
            "unsupported-coverage": model(groups=group(16, shape(72, "coverage", points, [32768, 0]),
                                                        second_shape) + group40),
            "wrong-ordinal": model(clip(601, event(16, first_weights, second_id=2))),
            "unknown-flags": model(clip(601, event(16, first_weights, flags=1))),
            "unknown-group-flags": model(groups=group(16, first_shape, second_shape, flags=1) + group40),
            "empty-group": model(groups=group(16) + group40),
            "nonfinite-curve": model(clip(601, event(16, [(0, float("nan"), 1), first_weights[1]]))),
            "multiple-events": model(clip(601, event(16, first_weights), event(40, [(0, 1, 0)]))),
            "repeated-link": model(groups=group16 + group40 + group16),
            "broken-mdmp-length": model(groups=group(16, shape(72, "broken", points, full,
                                                                 point_length=0xffffffff)) + group40),
            "wrong-mdmp-end": model(end_delta=999),
            "unknown-mdmp": model(marker=b"MDMP0002\0", tail=b"MDLA0005\0"),
            "wrong-vertex-address": model(addresses=(0.0, 3.0, 1.0)),
            "huge-vertex-address": model(addresses=(0.0, 1.0e30, 1.0)),
            "foreign-tail": model(marker=b"WRNG0001\0"),
            "broken-mdla-length": model(clip(601, event(16, first_weights, sample_bytes=8))),
        }
        paths = []
        for name, data in variants.items():
            target = Path(self._tmp.name) / name
            target.write_bytes(data)
            paths.append(target)
        arguments = ["--image-morph", "33", "84", "3", *map(str, paths)]
        completed = subprocess.run([str(self.binary), *arguments],
                                   capture_output=True, text=True, check=True)
        sliced = subprocess.run([str(self.binary), "--slice-data", *arguments],
                                capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(sliced.stdout), json.loads(completed.stdout))
        by_case = {entry["file"]: entry for entry in json.loads(completed.stdout)}
        for name, entry in by_case.items():
            with self.subTest(name=name):
                if name in ("foreign-tail", "broken-mdla-length"):
                    self.assertFalse(entry["ok"], entry)
                    continue
                self.assertTrue(entry["ok"], entry)
                authored, peer, motion = entry["animations"]
                self.assertEqual([authored["id"], peer["id"], motion["id"]], [601, 603, 607])
                self.assertEqual(motion["fps"], 24)
                self.assertEqual(motion["sampleCounts"], [3, 3])
                self.assertTrue(authored["hasAuxiliaryScalarTrack"])
                self.assertEqual(motion["morphTargets"], [])
                if name == "bound":
                    a, b = authored["morphTargets"]
                    self.assertEqual(a, {"weights": list(first_weights[0]),
                        "positions": [[16, 0, -16], [0, -16, 0]], "coverages": None})
                    self.assertEqual(b["weights"], list(first_weights[1]))
                    self.assertEqual(b["positions"], [[0, 16, 0], [-16, 0, 16]])
                    self.assertAlmostEqual(b["coverages"][0], 16384 / 32767, places=6)
                    self.assertEqual(b["coverages"][1], 0)
                else:
                    self.assertEqual(authored["morphTargets"], [])
                if name in ("broken-mdmp-length", "wrong-mdmp-end", "unknown-mdmp",
                            "wrong-vertex-address", "huge-vertex-address"):
                    self.assertEqual(peer["morphTargets"], [])
                    self.assertNotIn("morphVertexAddresses", entry)
                else:
                    self.assertEqual(peer["morphTargets"][0]["positions"][0], [40, 0, -40])
                    self.assertEqual(entry["morphVertexAddresses"], [0, 2, 1])
        self.assertEqual(self.results["valid.mdl"]["animations"][1]["morphTargets"], [])

    def test_invalid_bounds_and_scalar_flags_fail_closed(self):
        for name in self.bounds_fixtures:
            if name.startswith(("bounds-bad-", "bounds-short-")) and "next" not in name:
                with self.subTest(name=name):
                    self.assertFalse(self.results[name]["ok"], self.results[name])
                    if not name.startswith("bounds-short-"):
                        self.assertIn("invalid verified auxiliary track", self.results[name]["error"])

    def test_all_records_and_known_0023_tail_are_required(self):
        self.assertEqual([clip["id"] for clip in self.results["bounds-next-clip.mdl"]["animations"]],
                         [741, 742])
        for name in ("bounds-bad-next-track.mdl", "bounds-bad-next-events.mdl",
                     "bounds-tail-nonzero.mdl", "bounds-tail-two.mdl"):
            with self.subTest(name=name):
                self.assertFalse(self.results[name]["ok"], self.results[name])
        self.assertTrue(self.results["bounds-tail-zero.mdl"]["ok"])

    def test_0021_keeps_zero_fields_and_its_existing_tail_contract(self):
        self.assertFalse(self.results["bounds-21-rejected.mdl"]["ok"])
        for name in ("bounds-21-zero.mdl", "bounds-21-tail.mdl"):
            self.assertTrue(self.results[name]["ok"], self.results[name])
            self.assertIsNone(self.results[name]["animations"][0]["bounds"])

    def test_legacy13_tracks_keep_full_trs_schedule_names_and_next_clip(self):
        for name in ("legacy13-four-zero.mdl", "renamed-motion-source.mdl", "legacy13-next-clip.mdl"):
            with self.subTest(name=name):
                entry = self.results[name]
                self.assertTrue(entry["ok"], entry)
                self.assertEqual(entry["boneCount"], 2)
                clips = entry["animations"]
                self.assertEqual([clip["id"] for clip in clips],
                    [5031, 9037] if name == "legacy13-next-clip.mdl" else
                    [9037] if name == "renamed-motion-source.mdl" else [5031])
                for clip in clips:
                    frames, fps = (3, 24) if clip["id"] == 9037 else (4, 30)
                    self.assertEqual((clip["frameCount"], clip["fps"], clip["mode"]), (frames, fps, "loop"))
                    self.assertAlmostEqual(clip["duration"], frames / fps, places=6)
                    self.assertEqual(clip["sampleCounts"], [frames + 1, frames + 1])
                    self.assertEqual(clip["trackStates"], [0, 0])
                    self.assertIsNone(clip["bounds"])
                    for flag in ("hasAuxiliaryScalarTrack", "hasPostBoundsScalarTrack", "hasAlphaContribution"):
                        self.assertIs(clip[flag], False)
                    if clip["id"] == 9037:
                        self.assertEqual(clip["name"], "Renamed λ motion")
                        track = clip["selectedTracks"][0]
                        self.assertEqual(track["first"], list(self.legacy13_samples[0]))
                        self.assertEqual(track["last"], list(self.legacy13_samples[-1]))
                        self.assertEqual(track["changedSamples"], 3)

    def test_legacy13_rejects_bad_trailers_tracks_and_marker_pairing(self):
        for name in self.bounds_fixtures:
            if name.startswith("legacy13-") and name not in ("legacy13-four-zero.mdl", "legacy13-next-clip.mdl"):
                with self.subTest(name=name):
                    self.assertFalse(self.results[name]["ok"], self.results[name])
        self.assertFalse(self.results["legacy17-four-is-not-ten.mdl"]["ok"])
        self.assertTrue(self.results["legacy17-ten-still-valid.mdl"]["ok"])

    def test_real_direct_model_all_clips_and_default_are_available_when_provided(self):
        if not self.direct_path:
            self.skipTest("set MWX_TEST_DIRECT_MODEL_ANIMATION_MDL to the isolated original model")
        entry = self.results[Path(self.direct_path).name]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["boneCount"], 53)
        self.assertEqual(len(entry["records"]), 17)
        self.assertEqual(len(entry["animations"]), 16)
        self.assertEqual(len([clip for clip in entry["animations"] if clip["id"] == 34]), 1)


if __name__ == "__main__":
    unittest.main()
