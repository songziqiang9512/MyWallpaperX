#!/usr/bin/env python3

"""Contract tests for MDLS bind hierarchy and MDLV skin weight ingestion."""

from __future__ import annotations

import json
import math
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SCRIPT_DIR))

from script.scene.scene_real_test_fixtures import runtime_homes_root


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SWIFT_SOURCES = [
    SCENE_ROOT / "Format/SceneMdlPuppetMeshReader.swift",
    SCENE_ROOT / "Format/SceneMdlPuppetRigReader.swift",
]
REAL_ASSET_ROOT = runtime_homes_root()

HARNESS = r'''
import Foundation

@main
enum Harness {
    static func main() throws {
        var results: [[String: Any]] = []
        for path in CommandLine.arguments.dropFirst() {
            let file = try Data(contentsOf: URL(fileURLWithPath: path))
            let data = path.hasSuffix("-unaligned.mdl")
                ? (Data([0xA5]) + file).dropFirst() : file
            var entry: [String: Any] = ["file": (path as NSString).lastPathComponent]
            do {
                let mesh = try SceneMdlPuppetMeshReader.read(data: data)
                let rig = try SceneMdlPuppetRigReader.read(data: data, mesh: mesh)
                entry["ok"] = true
                entry["stride"] = mesh.vertexStride
                entry["blockOffset"] = mesh.meshBlockOffset
                entry["vertexCount"] = mesh.vertices.count
                entry["boneCount"] = rig.bones.count
                entry["boneNames"] = rig.bones.map(\.name)
                entry["parents"] = rig.bones.map(\.parentIndex)
                entry["bindMatrices"] = rig.bones.map { $0.bindLocalMatrixColumnMajor.map(Double.init) }
                entry["bindTranslations"] = rig.bones.map {
                    [
                        Double($0.bindLocalMatrixColumnMajor[12]),
                        Double($0.bindLocalMatrixColumnMajor[13]),
                    ]
                }
                if let reference = rig.referenceLocalMatricesColumnMajor {
                    entry["referenceMatrices"] = reference.map { $0.map(Double.init) }
                    entry["referenceTranslations"] = reference.map { [Double($0[12]), Double($0[13])] }
                } else {
                    entry["referenceTranslations"] = NSNull()
                }
                entry["referenceDiagnostic"] = rig.referencePoseDiagnostic ?? ""
                entry["weights"] = rig.vertexWeights.prefix(3).map { weights in
                    [
                        "indices": (0..<4).map { Int(weights.boneIndices[$0]) },
                        "weights": (0..<4).map { Double(weights.boneWeights[$0]) },
                    ]
                }
            } catch let error as SceneMdlPuppetRigReadError {
                entry["ok"] = false
                entry["error"] = error.description
            } catch let error as SceneMdlPuppetMeshReadError {
                entry["ok"] = false
                entry["error"] = error.description
            }
            results.append(entry)
        }
        let payload = try JSONSerialization.data(withJSONObject: results)
        FileHandle.standardOutput.write(payload)
    }
}
'''


def matrix(tx: float = 0, ty: float = 0, nan: bool = False) -> list[float]:
    values = [0.0] * 16
    values[0] = values[5] = values[10] = values[15] = 1.0
    values[12] = float("nan") if nan else tx
    values[13] = ty
    return values


def build_rig_mdl(
    *,
    magic: bytes = b"MDLV0023",
    skeleton_marker: bytes = b"MDLS0004\0",
    animation_marker: bytes = b"MDLA0006\0",
    stride: int = 80,
    bone_count: int = 2,
    bad_parent: bool = False,
    bad_matrix: bool = False,
    bad_weight_sum: bool = False,
    bad_bone_index: bool = False,
    nan_weight: bool = False,
    bind_matrices: list[list[float]] | None = None,
    skeleton_tail: bytes = b"",
    bone_names: tuple[str, ...] | None = None,
    bone_states: tuple[int, ...] | None = None,
    bone_metadata: bytes = b"{}",
    prefix_noise: bytes = b"\0" * 24,
) -> bytes:
    vertices = [
        (-10.0, -20.0, 0.0, [0, 0, 0, 0], [1.0, 0.0, 0.0, 0.0], 0.0, 1.0),
        (10.0, -20.0, 0.0, [0, 1, 0, 0], [0.25, 0.75, 0.0, 0.0], 1.0, 1.0),
        (0.0, 20.0, 0.0, [1, 0, 0, 0], [1.0, 0.0, 0.0, 0.0], 0.5, 0.0),
    ]
    vertex_blob = bytearray()
    for index, (x, y, z, bones, weights, u, v) in enumerate(vertices):
        record = bytearray(stride)
        struct.pack_into("<3f", record, 0, x, y, z)
        if bad_bone_index and index == 0:
            bones[0] = bone_count + 3
        if bad_weight_sum and index == 0:
            weights[0] = 0.5
        if nan_weight and index == 0:
            weights[0] = float("nan")
        struct.pack_into("<4I", record, stride - 40, *bones)
        struct.pack_into("<4f", record, stride - 24, *weights)
        struct.pack_into("<2f", record, stride - 8, u, v)
        vertex_blob += record
    index_blob = struct.pack("<6H", 0, 1, 2, 2, 1, 0)
    body = bytearray(magic + b"\0" + prefix_noise)
    body += struct.pack("<II", 0, len(vertex_blob))
    body += vertex_blob
    body += struct.pack("<I", len(index_blob)) + index_blob

    mdls = bytearray(skeleton_marker + b"\0" * 4 + struct.pack("<I", bone_count))
    for bone in range(bone_count):
        parent = -1 if bone == 0 else bone - 1
        if bad_parent and bone == 1:
            parent = 1
        bone_name = (bone_names[bone].encode("utf-8") if bone_names is not None
                     else b"root" if bone == 0 else b"MouseBone")
        mdls += bone_name + b"\0"
        mdls += struct.pack(
            "<IiI16f",
            bone_states[bone] if bone_states is not None else 1,
            parent,
            64,
            *(bind_matrices[bone] if bind_matrices is not None else
              matrix(bone * 10, bone * 20, nan=bad_matrix and bone == 0)),
        )
        mdls += bone_metadata + b"\0"
    mdls += skeleton_tail
    mdla_offset = len(body) + len(mdls)
    struct.pack_into("<I", mdls, 9, mdla_offset)
    return bytes(body + mdls + animation_marker)


class SceneMdlPuppetRigReaderTests(unittest.TestCase):
    maxDiff = None

    @classmethod
    def setUpClass(cls):
        if shutil.which("swiftc") is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls._tmp = tempfile.TemporaryDirectory()
        tmp = Path(cls._tmp.name)
        harness = tmp / "harness.swift"
        harness.write_text(HARNESS)
        cls.binary = tmp / "harness"
        compilation = subprocess.run(
            ["swiftc", *map(str, SWIFT_SOURCES), str(harness), "-o", str(cls.binary)],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise AssertionError(f"harness compilation failed:\n{compilation.stderr}")

        cls.fixtures = {
            "stride80.mdl": build_rig_mdl(),
            "stride84.mdl": build_rig_mdl(stride=84),
            "mdlv0014-rig.mdl": build_rig_mdl(
                magic=b"MDLV0014",
                stride=52,
                skeleton_marker=b"MDLS0002\0",
                animation_marker=b"\0",
            ),
            "mdlv0016-rig.mdl": build_rig_mdl(
                magic=b"MDLV0016",
                stride=52,
                skeleton_marker=b"MDLS0002\0",
                animation_marker=b"MDLA0003\0",
            ),
            "mdlv0017-rig.mdl": build_rig_mdl(
                magic=b"MDLV0017",
                skeleton_marker=b"MDLS0002\0",
                animation_marker=b"MDLA0004\0",
            ),
            "mdlv0017-wrong-skeleton.mdl": build_rig_mdl(
                magic=b"MDLV0017",
            ),
            "bad-parent.mdl": build_rig_mdl(bad_parent=True),
            "bad-matrix.mdl": build_rig_mdl(bad_matrix=True),
            "bad-weight-sum.mdl": build_rig_mdl(bad_weight_sum=True),
            "bad-bone-index.mdl": build_rig_mdl(bad_bone_index=True),
            "nan-weight.mdl": build_rig_mdl(nan_weight=True),
        }
        def weight_probe(lane=None, value=None):
            prefix = b"x" * 25
            blob = bytearray(build_rig_mdl(prefix_noise=prefix))
            last = 9 + len(prefix) + 8 + 2 * 80
            struct.pack_into("<4I4f", blob, last + 40, 1, 0, 1, 0, 0.125, 0.25, 0.375, 0.25)
            if lane is not None:
                struct.pack_into("<f", blob, last + 56 + lane * 4, value)
            return blob
        cls.fixtures["weight-tail-unaligned.mdl"] = weight_probe()
        for lane in range(4):
            cls.fixtures[f"bad-weight-lane-{lane}-unaligned.mdl"] = weight_probe(lane, math.nan)
        legacy13 = dict(magic=b"MDLV0013", stride=52, skeleton_marker=b"MDLS0001\0",
                        animation_marker=b"MDLA0001\0", bone_names=("", ""), bone_metadata=b"")
        cls.legacy13_matrices = [matrix(-14.25, 3.5), matrix(6.75, 12.125)]
        cls.legacy13_prefix = b"owned/cuff-renamed-52" + bytes(11)
        cls.fixtures["mdlv0013-rig.mdl"] = build_rig_mdl(**legacy13)
        cls.fixtures["moved-cuff52-rig.mdl"] = build_rig_mdl(
            **{**legacy13, "bone_names": ("origin-renamed", "hinge-ε")},
            bind_matrices=cls.legacy13_matrices, prefix_noise=cls.legacy13_prefix)
        cls.fixtures["v13-wrong-skeleton.mdl"] = build_rig_mdl(
            **{**legacy13, "skeleton_marker": b"MDLS0002\0"})
        cls.fixtures["v14-wrong-legacy-skeleton.mdl"] = build_rig_mdl(
            **{**legacy13, "magic": b"MDLV0014"})
        for label, option in (("parent", "bad_parent"), ("matrix", "bad_matrix"),
                              ("sum", "bad_weight_sum"), ("index", "bad_bone_index"),
                              ("nan-weight", "nan_weight")):
            cls.fixtures[f"v13-bad-{label}.mdl"] = build_rig_mdl(**legacy13, **{option: True})
        reference_matrices = [matrix(20, 30), matrix(7, 9)]
        reference_tail = b"\0\0\1" + struct.pack("<32f", *reference_matrices[0], *reference_matrices[1])
        cls.fixtures["v13-unsupported-reference.mdl"] = build_rig_mdl(
            **legacy13, skeleton_tail=reference_tail)
        legacy = dict(magic=b"MDLV0017", skeleton_marker=b"MDLS0002\0", animation_marker=b"MDLA0004\0")
        cls.affine_matrices = [[1.25, .5, -.25, 0, -.75, 2.5, .125, 0,
                                .375, -.5, 3, 0, 17.25, -9.5, 4.75, 1], matrix(10, 20)]
        noisy_matrices = [values.copy() for values in cls.affine_matrices]
        for values in noisy_matrices:
            values[3], values[7], values[11], values[15] = 1e-4, -1e-4, 2**-15, 1 - 2**-15
        cls.fixtures["affine-noise-bind.mdl"] = build_rig_mdl(bind_matrices=noisy_matrices)
        cls.fixtures["affine-noise-bind-unaligned.mdl"] = build_rig_mdl(
            bind_matrices=noisy_matrices, bone_names=("root renamed", "节点"))
        cls.fixtures["affine-noise-reference.mdl"] = build_rig_mdl(**legacy,
            skeleton_tail=b"\0\0\1" + struct.pack("<32f", *noisy_matrices[0], *noisy_matrices[1]))
        for component, value in ((3, .0002), (7, -.0002), (11, .0002), (15, 1.0002)):
            outside = [values.copy() for values in cls.affine_matrices]
            outside[0][component] = value
            cls.fixtures[f"nonaffine-bind-{component}.mdl"] = build_rig_mdl(bind_matrices=outside)
            cls.fixtures[f"nonaffine-reference-{component}.mdl"] = build_rig_mdl(**legacy,
                skeleton_tail=b"\0\0\1" + struct.pack("<32f", *outside[0], *outside[1]))
        for version, stride, animation_marker in ((b"MDLV0014", 52, b"\0"),
                                                  (b"MDLV0016", 52, b"MDLA0003\0"),
                                                  (b"MDLV0017", 80, b"MDLA0004\0"),
                                                  (b"MDLV0019", 80, b"MDLA0005\0")):
            cls.fixtures[f"{version.decode()}-reference.mdl"] = build_rig_mdl(
                magic=version, stride=stride, skeleton_marker=b"MDLS0002\0",
                animation_marker=animation_marker, skeleton_tail=reference_tail + b"remaining author fields")
        cls.fixtures["absent-reference.mdl"] = build_rig_mdl(**legacy, skeleton_tail=b"\0\0\0ignored tail")
        constraints = [
            struct.pack("<BII16f", 0, 1, 1, *matrix(127, 11)),
            struct.pack("<BII16f", 0, 0, 0, *matrix(60, -5)),
            struct.pack("<BII16f", 0, 1, 0, *matrix(-3, 2)),
        ]
        cls.fixtures["counted-reference.mdl"] = build_rig_mdl(
            **{**legacy, "magic": b"MDLV0019", "animation_marker": b"MDLA0005\0"},
            bone_names=("assembly-origin", "renamed-hinge"), bone_states=(3, 1),
            skeleton_tail=b"\2\0" + b"".join(constraints[:2]) + reference_tail[2:])
        cls.fixtures["counted-without-reference.mdl"] = build_rig_mdl(
            **legacy, bone_states=(1, 3),
            skeleton_tail=b"\3\0" + b"".join(constraints) + b"\0")
        cls.fixtures["truncated-constraint-table.mdl"] = build_rig_mdl(
            **legacy, skeleton_tail=b"\2\0" + b"".join(constraints[:2])[:-1] + b"\0")
        bad_target = struct.pack("<BII16f", 0, 2, 0, *matrix())
        cls.fixtures["unknown-constraint-target.mdl"] = build_rig_mdl(
            **legacy, skeleton_tail=b"\2\0" + constraints[0] + bad_target + reference_tail[2:])
        cls.fixtures["unverified-counted-table.mdl"] = build_rig_mdl(
            magic=b"MDLV0021", skeleton_marker=b"MDLS0003\0",
            skeleton_tail=b"\2\0" + b"".join(constraints[:2]) + reference_tail[2:])
        cls.fixtures["unknown-reference-bone-flags.mdl"] = build_rig_mdl(
            **legacy, bone_states=(4, 1))
        cls.fixtures["unknown-reference-prefix.mdl"] = build_rig_mdl(**legacy, skeleton_tail=b"\1\0\1" + reference_tail[3:])
        cls.fixtures["unknown-reference-flag.mdl"] = build_rig_mdl(**legacy, skeleton_tail=b"\0\0\2" + reference_tail[3:])
        cls.fixtures["short-unrecognized-tail.mdl"] = build_rig_mdl(**legacy, skeleton_tail=b"\0\0")
        cls.fixtures["truncated-reference.mdl"] = build_rig_mdl(**legacy, skeleton_tail=reference_tail[:-1])
        for version, marker in ((b"MDLV0021", b"MDLS0003\0"), (b"MDLV0023", b"MDLS0004\0")):
            cls.fixtures[f"{version.decode()}-unsupported-reference.mdl"] = build_rig_mdl(
                magic=version, skeleton_marker=marker, skeleton_tail=reference_tail)
        for label, component, value in (("nan", 12, float("nan")), ("infinite", 12, float("inf")),
                                         ("oversized", 12, 1_000_001), ("non-affine", 3, 0.5)):
            changed = bytearray(reference_tail)
            struct.pack_into("<f", changed, 3 + component * 4, value)
            cls.fixtures[f"bad-reference-{label}.mdl"] = build_rig_mdl(**legacy, skeleton_tail=bytes(changed))
        for name, blob in cls.fixtures.items():
            (tmp / name).write_bytes(blob)

        cls.real_assets = []
        patterns = [
            "3769688830/**/models/spiritblossomahribase_puppet.mdl",
            "3747492842/**/models/身体_puppet.mdl",
            "3768229922/**/models/人物_puppet.mdl",
        ]
        for pattern in patterns:
            cls.real_assets.extend(REAL_ASSET_ROOT.glob(pattern))
        paths = [tmp / name for name in cls.fixtures] + cls.real_assets
        completed = subprocess.run(
            [str(cls.binary), *map(str, paths)],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise AssertionError(f"harness run failed:\n{completed.stderr}")
        cls.results = {entry["file"]: entry for entry in json.loads(completed.stdout)}

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_unaligned_weight_stream_preserves_lane_order_and_rejects_bad_tail(self):
        entry = self.results["weight-tail-unaligned.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["weights"][-1], {
            "indices": [1, 0, 1, 0], "weights": [0.125, 0.25, 0.375, 0.25]})
        for lane in range(4):
            with self.subTest(lane=lane):
                self.assertEqual(self.results[f"bad-weight-lane-{lane}-unaligned.mdl"]["error"],
                                 "invalid puppet vertex weights at index 2")

    def test_stride_80_reads_hierarchy_and_normalized_weights(self):
        entry = self.results["stride80.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["stride"], entry["boneCount"]), (80, 2))
        self.assertEqual(entry["boneNames"], ["root", "MouseBone"])
        self.assertEqual(entry["parents"], [-1, 0])
        self.assertEqual(entry["bindTranslations"], [[0, 0], [10, 20]])
        self.assertEqual(entry["weights"][1]["indices"], [0, 1, 0, 0])
        self.assertEqual(entry["weights"][1]["weights"], [0.25, 0.75, 0, 0])

    def test_stride_84_uses_shifted_skin_fields(self):
        entry = self.results["stride84.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["stride"], 84)
        self.assertEqual(entry["weights"][2]["indices"], [1, 0, 0, 0])

    def test_mdlv0016_stride_52_reads_the_shared_rig_shape(self):
        entry = self.results["mdlv0016-rig.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["stride"], entry["boneCount"]), (52, 2))
        self.assertEqual(entry["parents"], [-1, 0])
        self.assertEqual(entry["weights"][1]["indices"], [0, 1, 0, 0])

    def test_mdlv0014_stride_52_reads_the_verified_mdls0002_rig(self):
        entry = self.results["mdlv0014-rig.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["stride"], entry["boneCount"]), (52, 2))
        self.assertEqual(entry["parents"], [-1, 0])
        self.assertEqual(entry["weights"][1]["indices"], [0, 1, 0, 0])

    def test_mdlv0013_preserves_unnamed_identity_matrices_weights_and_resource_rename(self):
        for name, names, matrices, offset in (
            ("mdlv0013-rig.mdl", ["", ""], [matrix(), matrix(10, 20)], 33),
            ("moved-cuff52-rig.mdl", ["origin-renamed", "hinge-ε"], self.legacy13_matrices,
             9 + len(self.legacy13_prefix)),
        ):
            with self.subTest(name=name):
                row = self.results[name]
                self.assertTrue(row["ok"], row)
                self.assertEqual((row["stride"], row["vertexCount"], row["boneCount"]), (52, 3, 2))
                self.assertEqual(row["blockOffset"], offset)
                self.assertEqual(row["boneNames"], names)
                self.assertEqual(row["parents"], [-1, 0])
                self.assertEqual(row["bindMatrices"], matrices)
                self.assertEqual(row["weights"], [
                    {"indices": [0, 0, 0, 0], "weights": [1, 0, 0, 0]},
                    {"indices": [0, 1, 0, 0], "weights": [0.25, 0.75, 0, 0]},
                    {"indices": [1, 0, 0, 0], "weights": [1, 0, 0, 0]},
                ])
                self.assertIsNone(row["referenceTranslations"])
                self.assertEqual(row["referenceDiagnostic"], "")

    def test_mdlv0013_keeps_version_parent_matrix_and_weight_rejections(self):
        cases = {
            "v13-wrong-skeleton.mdl": "version-matched skeleton block",
            "v14-wrong-legacy-skeleton.mdl": "version-matched skeleton block",
            "v13-bad-parent.mdl": "invalid rig parent",
            "v13-bad-matrix.mdl": "invalid bind matrix",
            "v13-bad-sum.mdl": "invalid puppet vertex weights",
            "v13-bad-index.mdl": "invalid puppet vertex weights",
            "v13-bad-nan-weight.mdl": "invalid puppet vertex weights",
            "v13-unsupported-reference.mdl": "reference pose is unverified",
        }
        for name, diagnostic in cases.items():
            with self.subTest(name=name):
                row = self.results[name]
                self.assertFalse(row["ok"], row)
                self.assertIn(diagnostic, row["error"])

    def test_mdlv0017_reads_only_the_version_matched_mdls0002_rig(self):
        entry = self.results["mdlv0017-rig.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["stride"], entry["boneCount"]), (80, 2))
        self.assertEqual(entry["parents"], [-1, 0])
        self.assertIn(
            "version-matched skeleton block",
            self.results["mdlv0017-wrong-skeleton.mdl"]["error"],
        )

    def test_invalid_parent_fails_closed(self):
        self.assertIn("invalid rig parent", self.results["bad-parent.mdl"]["error"])

    def test_non_finite_bind_matrix_fails_closed(self):
        self.assertIn("invalid bind matrix", self.results["bad-matrix.mdl"]["error"])

    def test_accepted_bind_and_reference_noise_becomes_exactly_affine_without_changing_other_components(self):
        for name, field in (("affine-noise-bind.mdl", "bindMatrices"),
                            ("affine-noise-bind-unaligned.mdl", "bindMatrices"),
                            ("affine-noise-reference.mdl", "referenceMatrices")):
            with self.subTest(name=name):
                row = self.results[name]
                self.assertTrue(row["ok"], row)
                self.assertEqual(row[field], self.affine_matrices)

    def test_each_homogeneous_component_outside_affine_tolerance_remains_rejected(self):
        for component in (3, 7, 11, 15):
            for kind in ("bind", "reference"):
                with self.subTest(kind=kind, component=component):
                    row = self.results[f"nonaffine-{kind}-{component}.mdl"]
                    self.assertFalse(row["ok"], row)
                    self.assertIn(f"invalid {kind} matrix", row["error"])

    def test_weights_must_sum_to_one(self):
        self.assertIn("invalid puppet vertex weights", self.results["bad-weight-sum.mdl"]["error"])

    def test_weight_bone_index_must_exist(self):
        self.assertIn("invalid puppet vertex weights", self.results["bad-bone-index.mdl"]["error"])

    def test_non_finite_weight_fails_closed(self):
        self.assertIn("invalid puppet vertex weights", self.results["nan-weight.mdl"]["error"])

    def test_legacy_reference_segment_keeps_original_bind_and_uninterpreted_suffix(self):
        for version in ("MDLV0014", "MDLV0016", "MDLV0017", "MDLV0019"):
            with self.subTest(version=version):
                row = self.results[f"{version}-reference.mdl"]
                self.assertTrue(row["ok"], row)
                self.assertEqual(row["bindTranslations"], [[0, 0], [10, 20]])
                self.assertEqual(row["referenceTranslations"], [[20, 30], [7, 9]])
                self.assertEqual(row["referenceDiagnostic"], "")

    def test_mdls0002_counted_records_precede_the_optional_reference(self):
        reference = self.results["counted-reference.mdl"]
        self.assertTrue(reference["ok"], reference)
        self.assertEqual(reference["boneNames"], ["assembly-origin", "renamed-hinge"])
        self.assertEqual(reference["parents"], [-1, 0])
        self.assertEqual(reference["bindTranslations"], [[0, 0], [10, 20]])
        self.assertEqual(reference["referenceTranslations"], [[20, 30], [7, 9]])
        self.assertEqual(reference["referenceDiagnostic"], "")

        absent = self.results["counted-without-reference.mdl"]
        self.assertTrue(absent["ok"], absent)
        self.assertIsNone(absent["referenceTranslations"])
        self.assertEqual(absent["referenceDiagnostic"], "")
        self.assertIn("bone record 0", self.results["unknown-reference-bone-flags.mdl"]["error"])

    def test_absent_reference_and_unknown_prefix_preserve_existing_rig(self):
        for name in ("stride80.mdl", "absent-reference.mdl", "unknown-reference-prefix.mdl",
                     "unknown-reference-flag.mdl", "short-unrecognized-tail.mdl",
                     "truncated-constraint-table.mdl", "unknown-constraint-target.mdl",
                     "unverified-counted-table.mdl"):
            row = self.results[name]
            self.assertTrue(row["ok"], row)
            self.assertIsNone(row["referenceTranslations"])
            self.assertEqual(row["bindTranslations"], [[0, 0], [10, 20]])
            self.assertEqual(row["referenceDiagnostic"], "" if name in ("stride80.mdl", "absent-reference.mdl")
                             else "unsupported-reference-pose-prefix")

    def test_declared_reference_must_fit_skeleton_and_contain_finite_affine_matrices(self):
        self.assertIn("reference pose within skeleton bounds", self.results["truncated-reference.mdl"]["error"])
        for label in ("nan", "infinite", "oversized", "non-affine"):
            with self.subTest(label=label):
                self.assertIn("invalid reference matrix", self.results[f"bad-reference-{label}.mdl"]["error"])

    def test_modern_declared_reference_is_not_silently_treated_as_supported(self):
        for version in ("MDLV0021", "MDLV0023"):
            self.assertIn("reference pose is unverified", self.results[f"{version}-unsupported-reference.mdl"]["error"])

    def test_three_real_sources_parse_both_verified_strides_when_available(self):
        if len(self.real_assets) != 3:
            self.skipTest("isolated real Puppet rig assets are unavailable")
        ahri = self.results["spiritblossomahribase_puppet.mdl"]
        body = self.results["身体_puppet.mdl"]
        person = self.results["人物_puppet.mdl"]
        self.assertTrue(ahri["ok"], ahri)
        self.assertEqual((ahri["stride"], ahri["vertexCount"], ahri["boneCount"]), (84, 1522, 73))
        self.assertTrue(body["ok"], body)
        self.assertEqual((body["stride"], body["vertexCount"], body["boneCount"]), (80, 3494, 7))
        self.assertTrue(person["ok"], person)
        self.assertEqual((person["stride"], person["vertexCount"], person["boneCount"]), (80, 6112, 24))


if __name__ == "__main__":
    unittest.main()
