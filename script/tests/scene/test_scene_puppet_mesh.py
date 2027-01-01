#!/usr/bin/env python3

"""Contract tests for the restricted Puppet mesh and attachment readers.

Builds synthetic MDLV binaries covering the verified mesh-block profiles
(position at offset 0, UV in the trailing 8 bytes, uint16 triangle indices)
plus the fail-closed rejections, then checks the
Swift reader against them through a compiled harness.
"""

from __future__ import annotations

from script.tests.support.source_family import read_source_family
import json
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SCRIPT_DIR))

from script.scene.scene_real_test_fixtures import sample_cache_root


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SWIFT_SOURCES = [
    SCENE_ROOT / "Format/SceneMdlPuppetMeshReader.swift",
    SCENE_ROOT / "Format/SceneMdlPuppetAttachmentReader.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Puppet/ScenePuppetAttachmentPoseProjection.swift",
]
REAL_ATTACHMENT_ASSETS = list(
    sample_cache_root("3769688830").glob(
        "models/spiritblossomahribase_puppet.mdl"
    )
)

HARNESS = r'''
import Foundation
import simd

@main
enum Harness {
    static func projectionControl() -> [String: Any] {
        func row(_ bone: Int, _ translation: Float, named: Bool = true) -> SceneMdlPuppetAttachment {
            let frame: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, translation, 0, 0, 1]
            return .init(boneIndex: bone, name: "socket", isNamedBinding: named,
                         modelLocalFrameColumnMajor: frame, modelBindFrameColumnMajor: frame)
        }
        let worlds = [matrix_identity_float4x4]
        let unnamed = ScenePuppetAttachmentPoseProjection.Prepared([row(1, 4, named: false)])
        let conflicting = ScenePuppetAttachmentPoseProjection.Prepared([row(0, 4), row(0, 7)])
        let outOfRange = ScenePuppetAttachmentPoseProjection.Prepared([row(1, 4), row(0, 7)])
        return ["file": "typed-projection-control",
                "hasRawRows": unnamed.hasAttachments,
                "unnamedFramesEmpty": unnamed.frames(boneWorldMatrices: [])?.isEmpty == true,
                "lastSelectedTranslation": conflicting.frames(boneWorldMatrices: worlds)?["socket"]?.columns.3.x ?? -1,
                "firstBadWorldRejected": outOfRange.frames(boneWorldMatrices: worlds) == nil]
    }

    static func main() throws {
        var results = [projectionControl()]
        for path in CommandLine.arguments.dropFirst() {
            let loaded = try Data(contentsOf: URL(fileURLWithPath: path))
            let data = path.hasSuffix("-unaligned.mdl") ? (Data([0xA5]) + loaded).dropFirst() : loaded
            var entry: [String: Any] = ["file": (path as NSString).lastPathComponent]
            do {
                let mesh = try SceneMdlPuppetMeshReader.read(data: data)
                entry["ok"] = true
                entry["version"] = mesh.version
                entry["stride"] = mesh.vertexStride
                entry["blockOffset"] = mesh.meshBlockOffset
                entry["vertexCount"] = mesh.vertices.count
                if let frame = mesh.tangentFrames.first {
                    entry["normal"] = [frame.normal.x, frame.normal.y, frame.normal.z]
                    entry["tangent"] = [frame.tangent.x, frame.tangent.y, frame.tangent.z, frame.tangent.w]
                }
                entry["triangleCount"] = mesh.triangleCount
                entry["indices"] = mesh.indices.map(Int.init)
                entry["vertices"] = mesh.vertices.map { vertex in
                    [
                        Double(vertex.x), Double(vertex.y), Double(vertex.z),
                        Double(vertex.u), Double(vertex.v),
                    ]
                }
                do {
                    let attachments = try SceneMdlPuppetAttachmentReader.read(data: data)
                    entry["attachments"] = attachments.map { attachment in
                        [
                            "boneIndex": attachment.boneIndex,
                            "name": attachment.name,
                            "modelLocalFrame": attachment.modelLocalFrameColumnMajor.map(Double.init),
                            "modelFrame": attachment.modelBindFrameColumnMajor.map(Double.init),
                            "sceneFrame": attachment.sceneBindFrameColumnMajor.map(Double.init),
                        ] as [String: Any]
                    }
                    if !attachments.isEmpty {
                        var boneWorlds = Array(
                            repeating: matrix_identity_float4x4,
                            count: max(3, (attachments.map(\.boneIndex).max() ?? 0) + 1)
                        )
                        boneWorlds[1].columns.3 = SIMD4(50, 80, 0, 1)
                        boneWorlds[2] = boneWorlds[1]
                        let projection = ScenePuppetAttachmentPoseProjection.Prepared(attachments)
                        if let frames = projection.frames(boneWorldMatrices: boneWorlds) {
                            entry["dynamicAttachments"] = frames.mapValues { frame in
                                [Double(frame.columns.3.x), Double(frame.columns.3.y)]
                            }
                            entry["dynamicAttachmentMatrices"] = frames.mapValues { frame in
                                (0..<4).flatMap { column in
                                    (0..<4).map { row in Double(frame[column][row]) }
                                }
                            }
                        }
                    }
                } catch let error as SceneMdlPuppetAttachmentReadError {
                    entry["attachmentError"] = error.description
                }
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


def build_mdl(
    magic: bytes = b"MDLV0023",
    stride: int = 80,
    vertices=None,
    indices=None,
    prefix_noise: bytes = b"\x00" * 24,
    include_mdls: bool = True,
    suffix: bytes = b"",
    vertex_format: int = 0,
) -> bytes:
    """Assembles a minimal MDLV binary with one mesh block."""
    if vertices is None:
        vertices = [
            (-10.0, -20.0, 0.0, 0.25, 0.75),
            (10.0, -20.0, 0.0, 0.5, 0.75),
            (0.0, 20.0, 0.0, 0.375, 0.25),
        ]
    if indices is None:
        indices = [0, 1, 2, 2, 1, 0]
    vertex_blob = b""
    for x, y, z, u, v in vertices:
        record = struct.pack("<3f", x, y, z)
        record += struct.pack("<7f", 0, 0, 1, 1, 0, 0, -1) + bytes(32) if stride == 80 else bytes(stride - 20)
        record += struct.pack("<2f", u, v)
        vertex_blob += record
    index_blob = struct.pack("<%dH" % len(indices), *indices)
    body = magic + b"\x00" + prefix_noise
    body += struct.pack("<II", vertex_format, len(vertex_blob))
    body += vertex_blob
    body += struct.pack("<I", len(index_blob))
    body += index_blob
    if include_mdls:
        body += b"MDLS" + b"\x00" * 16
    body += suffix
    return body


def matrix(tx: float = 0, ty: float = 0) -> list[float]:
    values = [0.0] * 16
    values[0] = values[5] = values[10] = values[15] = 1.0
    values[12] = tx
    values[13] = ty
    return values


def build_attachment_block(records: list[tuple[int, str, list[float]]], offset: int) -> bytes:
    block = bytearray(b"MDAT0001\x00" + b"\x00" * 4 + struct.pack("<H", len(records)))
    for bone, name, transform in records:
        block += struct.pack("<H", bone) + name.encode() + b"\x00"
        block += struct.pack("<16f", *transform)
    struct.pack_into("<I", block, 9, offset + len(block))
    return bytes(block)


def build_attachment_mdl(
    attachment_bone: int = 1,
    duplicate_name: bool = False,
    magic: bytes = b"MDLV0023",
    skeleton_marker: bytes = b"MDLS0004",
    bone_frames: list[tuple[int, list[float]]] | None = None,
    attachment_names: tuple[str, str] = ("hand", "orb"),
    attachment_local: list[float] | None = None,
    attachment_records: list[tuple[int, str, list[float]]] | None = None,
) -> bytes:
    body = bytearray(build_mdl(magic=magic, include_mdls=False))
    if bone_frames is None:
        bone_frames = [
            (-1, matrix(-100, -50)),
            (0, matrix(20, 30)),
        ]
    mdls = bytearray(skeleton_marker + b"\x00" + b"\x00" * 4 + struct.pack("<I", len(bone_frames)))
    for parent, transform in bone_frames:
        mdls += b"\x00"
        mdls += struct.pack("<IiI16f", 1, parent, 64, *transform)
        mdls += b"{}\x00"
    mdat_offset = len(body) + len(mdls)
    struct.pack_into("<I", mdls, 9, mdat_offset)

    names = [attachment_names[0], attachment_names[0] if duplicate_name else attachment_names[1]]
    records = attachment_records if attachment_records is not None else [
        (attachment_bone, names[0], attachment_local if attachment_local is not None else matrix(5, 7)),
        (0, names[1], matrix()),
    ]
    return bytes(body + mdls) + build_attachment_block(records, mdat_offset)


class SceneMdlPuppetMeshReaderTests(unittest.TestCase):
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
            "stride80.mdl": build_mdl(),
            "stride84.mdl": build_mdl(stride=84),
            # Proven by the real Workshop puppet asset in sample 3767232084:
            # 224 vertices of 48 bytes with full index coverage.
            "stride48.mdl": build_mdl(stride=48),
            "mdlv0014.mdl": build_mdl(magic=b"MDLV0014", stride=52),
            "mdlv0016.mdl": build_mdl(magic=b"MDLV0016", stride=52),
            "mdlv0016-with-mdat.mdl": build_mdl(
                magic=b"MDLV0016",
                stride=52,
                suffix=b"MDAT0001\x00" + b"\x00" * 8,
            ),
            "mdlv0016-wrong-stride.mdl": build_mdl(magic=b"MDLV0016"),
            "mdlv0017.mdl": build_mdl(magic=b"MDLV0017"),
            "mdlv0019.mdl": build_mdl(magic=b"MDLV0019"),
            "mdlv0021.mdl": build_mdl(magic=b"MDLV0021"),
            "bad-magic.mdl": build_mdl(magic=b"MDLX0001"),
            "no-block.mdl": b"MDLV0023\x00" + b"\x00" * 64 + b"MDLS",
            # 240 vertex bytes fit both stride 48 and 80; without the terminal
            # index this legacy shape cannot select a unique layout.
            "sparse-indices.mdl": build_mdl(indices=[0, 1, 1, 1, 0, 0]),
            "unused-tail.mdl": build_mdl(
                vertices=[(float(i), float(-i), 0, i / 10, 0.5) for i in range(11)],
                indices=[0, 3, 7],
            ),
            "too-many-vertices.mdl": build_mdl(
                vertices=[(0, 0, 0, 0, 0)] * 65537, indices=[0, 1, 2],
            ),
            "unused-tail-oob.mdl": build_mdl(
                vertices=[(float(i), 0, 0, 0, 0) for i in range(11)],
                indices=[0, 3, 11],
            ),
            "unused-tail-nan.mdl": build_mdl(
                vertices=[(float(i), 0, 0, 0, 0) for i in range(10)]
                + [(float("nan"), 0, 0, 0, 0)],
                indices=[0, 3, 7],
            ),
            "nan-vertex.mdl": build_mdl(
                vertices=[
                    (float("nan"), 0.0, 0.0, 0.0, 0.0),
                    (1.0, 0.0, 0.0, 1.0, 0.0),
                    (0.0, 1.0, 0.0, 0.0, 1.0),
                ]
            ),
            # A fake block after the MDLS marker must not be scanned.
            "after-mdls.mdl": b"MDLV0023\x00" + b"\x00" * 8 + b"MDLS"
            + build_mdl()[9:],
            "attachments.mdl": build_attachment_mdl(),
            "legacy-attachments.mdl": build_attachment_mdl(
                magic=b"MDLV0017", skeleton_marker=b"MDLS0002"),
            "v21-attachments.mdl": build_attachment_mdl(
                magic=b"MDLV0021", skeleton_marker=b"MDLS0003"),
            "v19-attachments.mdl": build_attachment_mdl(
                magic=b"MDLV0019", skeleton_marker=b"MDLS0002"),
            "legacy-wrong-skeleton.mdl": build_attachment_mdl(magic=b"MDLV0017"),
            "modern-wrong-skeleton.mdl": build_attachment_mdl(skeleton_marker=b"MDLS0002"),
            "legacy-bad-bone.mdl": build_attachment_mdl(
                magic=b"MDLV0017", skeleton_marker=b"MDLS0002", attachment_bone=9),
            "legacy-duplicate.mdl": build_attachment_mdl(
                magic=b"MDLV0017", skeleton_marker=b"MDLS0002", duplicate_name=True),
            "bad-attachment-bone.mdl": build_attachment_mdl(attachment_bone=9),
            "duplicate-attachment.mdl": build_attachment_mdl(duplicate_name=True),
        }
        records = [(1, "socket", matrix(5, 7)), (0, "peer", matrix(-2, 3)),
                   (0, "anchor", matrix(9, 4)), (1, "socket", matrix(23, -11))]
        for label, items in {
            "ordered-duplicates": records,
            "renamed-reordered": [(b, "jointA" if n == "socket" else n, m)
                                  for b, n, m in [records[3], *records[1:3], records[0]]],
            "renamed-first-only": [(1, "otherSocket", matrix(5, 7)), *records[1:]],
            "shadowed-bad-bone": [*records[:3], (9, "socket", matrix())],
            "shadowed-nonfinite": [*records[:3], (1, "socket", matrix(0, float("nan")))],
        }.items():
            cls.fixtures[label + ".mdl"] = build_attachment_mdl(attachment_records=items)
        legacy13 = dict(magic=b"MDLV0013", stride=52)
        cls.legacy13_vertices = [(-6.5, 13.25, 2, 0.125, 0.875),
                                 (18.75, -5.5, 2, 0.75, 0.125), (4.25, 31.5, 2, 0.375, 0.625)]
        cls.legacy13_prefix = b"owned/renamed-model/arm-52" + bytes(17)
        cls.fixtures.update({
            "mdlv0013.mdl": build_mdl(**legacy13),
            "renamed-sleeve52.mdl": build_mdl(**legacy13),
            "moved-owned-arm52.mdl": build_mdl(**legacy13, vertices=cls.legacy13_vertices,
                indices=[2, 0, 1], prefix_noise=cls.legacy13_prefix),
            "v13-bad-index.mdl": build_mdl(**legacy13, indices=[0, 1, 3]),
            "v13-nontriangle.mdl": build_mdl(**legacy13, indices=[0, 1]),
            "v13-nan.mdl": build_mdl(**legacy13, vertices=[
                (float("nan"), 0, 0, 0, 0), (1, 0, 0, 1, 0), (0, 1, 0, 0, 1)]),
        })
        terminal13 = build_mdl(**legacy13, include_mdls=False)
        cls.fixtures["v13-short-vertices.mdl"] = terminal13[:9 + 24 + 8 + 3 * 52 - 1]
        cls.fixtures["v13-short-indices.mdl"] = terminal13[:-1]
        for wrong_stride in (20, 48, 80, 84):
            cls.fixtures[f"v13-wrong-stride{wrong_stride}.mdl"] = build_mdl(
                magic=b"MDLV0013", stride=wrong_stride)
        attachment19 = dict(magic=b"MDLV0019", skeleton_marker=b"MDLS0002")
        socket = [0, 2, 0, 0, -3, 0, 0, 0, 0, 0, 1, 0, 8, -11, 0, 1]
        renamed_socket = dict(attachment_local=socket, attachment_names=("socket-renamed", "root-renamed"))
        affine_bones = [matrix(-100, -50), matrix(20, 30)]
        affine_bones[0][1], affine_bones[1][4] = .25, -.5
        noisy_bones = [values.copy() for values in affine_bones]
        noisy_socket = socket.copy()
        for values in noisy_bones + [noisy_socket]:
            values[3], values[7], values[11], values[15] = 1e-4, -1e-4, 2**-15, 1 + 2**-15
        cls.fixtures["affine-clean-attachment.mdl"] = build_attachment_mdl(
            bone_frames=[(-1, affine_bones[0]), (0, affine_bones[1])], attachment_local=socket)
        cls.fixtures["affine-noise-attachment.mdl"] = build_attachment_mdl(
            bone_frames=[(-1, noisy_bones[0]), (0, noisy_bones[1])], attachment_local=noisy_socket)
        cls.fixtures["affine-noise-attachment-unaligned.mdl"] = cls.fixtures["affine-noise-attachment.mdl"]
        for component, value in ((3, .0002), (7, -.0002), (11, .0002), (15, 1.0002)):
            for source in ("bone", "attachment"):
                bone, local = affine_bones[0].copy(), socket.copy()
                (bone if source == "bone" else local)[component] = value
                cls.fixtures[f"nonaffine-{source}-{component}.mdl"] = build_attachment_mdl(
                    bone_frames=[(-1, bone), (0, affine_bones[1])], attachment_local=local)
        cls.fixtures.update({
            "renamed-socket19.mdl": build_attachment_mdl(**attachment19, **renamed_socket),
            "equivalent-chain19.mdl": build_attachment_mdl(**attachment19, **renamed_socket,
                attachment_bone=2, bone_frames=[(-1, matrix(-90, -40)), (0, matrix(10, 20)), (1, matrix())]),
            "v19-wrong-mdls3.mdl": build_attachment_mdl(
                magic=b"MDLV0019", skeleton_marker=b"MDLS0003"),
            "v19-wrong-mdls4.mdl": build_attachment_mdl(magic=b"MDLV0019"),
            "v19-bad-bone.mdl": build_attachment_mdl(**attachment19, attachment_bone=9),
            "v19-bad-parent.mdl": build_attachment_mdl(**attachment19,
                bone_frames=[(-1, matrix(-100, -50)), (1, matrix(20, 30))]),
            "v19-duplicate.mdl": build_attachment_mdl(**attachment19, duplicate_name=True),
            "v19-nonfinite.mdl": build_attachment_mdl(**attachment19,
                attachment_local=[float("nan"), *matrix(5, 7)[1:]]),
            "v19-truncated.mdl": cls.fixtures["v19-attachments.mdl"][:-1],
        })
        attachment19_bounds = bytearray(cls.fixtures["v19-attachments.mdl"])
        struct.pack_into("<I", attachment19_bounds,
            attachment19_bounds.index(b"MDAT0001\0") + 9, len(attachment19_bounds) + 1)
        cls.fixtures["v19-bad-bounds.mdl"] = bytes(attachment19_bounds)
        static20 = dict(magic=b"MDLV0016", stride=20, vertex_format=9, include_mdls=False)
        plain20 = build_mdl(**static20, suffix=b"\0")
        cls.uv20_vertices = [(-7.5, 3.125, 2, -0.125, 1.125),
                             (11.25, -9, 2, 1.25, -0.25), (0.75, 21.5, 2, 0.375, 0.625)]
        renamed_noise = b"owned-renamed-matte" + bytes(13)
        sparse_vertices = [(float(i), float(-i), 0, i / 4, 0.5) for i in range(4)]
        sparse20 = build_mdl(**static20, vertices=sparse_vertices, indices=[0, 1, 2], suffix=b"\0")
        legacy52 = build_mdl(magic=b"MDLV0016", stride=52, include_mdls=False)
        sparse52 = build_mdl(magic=b"MDLV0016", stride=52, include_mdls=False,
                             vertices=sparse_vertices, indices=[0, 1, 2])
        cls.fixtures.update({
            "uv20-static.mdl": plain20,
            "renamed-static-paper.mdl": build_mdl(**static20, vertices=cls.uv20_vertices,
                prefix_noise=renamed_noise, suffix=b"\0"),
            "uv20-before-legacy52.mdl": plain20 + legacy52[9:] + b"\0",
            "uv20-before-sparse52.mdl": plain20 + sparse52[9:] + b"\0",
            "legacy52-sparse.mdl": sparse52 + b"\0",
            "legacy52-ambiguous-sparse.mdl": sparse52 + sparse52[9:] + b"\0",
            "legacy52-ambiguous-before20.mdl": sparse52 + sparse52[9:] + plain20[9:],
            "uv20-unused-tail.mdl": sparse20,
            "uv20-ambiguous-unused-tail.mdl": sparse20 + sparse20[9:],
            "uv20-no-tail.mdl": build_mdl(**static20),
            "uv20-two-zero-tail.mdl": build_mdl(**static20, suffix=bytes(2)),
            "uv20-nonzero-tail.mdl": build_mdl(**static20, suffix=b"\1"),
            "uv20-mdls.mdl": build_mdl(**{**static20, "include_mdls": True}, suffix=b"\0"),
            "uv20-mdla.mdl": build_mdl(**static20, suffix=b"MDLA0003\0" + bytes(8)),
            "uv20-bad-index.mdl": build_mdl(**static20, indices=[0, 1, 3], suffix=b"\0"),
            "uv20-nontriangle.mdl": build_mdl(**static20, indices=[0, 1], suffix=b"\0"),
            "uv20-format9-stride80-tail.mdl": build_mdl(magic=b"MDLV0016", stride=80,
                vertex_format=9, include_mdls=False, suffix=b"\0"),
        })
        for word in (0, 8, 10):
            cls.fixtures[f"uv20-format{word}.mdl"] = build_mdl(
                **{**static20, "vertex_format": word}, suffix=b"\0")
        for magic in (b"MDLV0014", b"MDLV0017", b"MDLV0019", b"MDLV0021", b"MDLV0023"):
            cls.fixtures[magic.decode() + "-uv20.mdl"] = build_mdl(
                **{**static20, "magic": magic}, suffix=b"\0")
        for label, first in (("nan", (float("nan"), 0, 0, 0, 0)),
                             ("uv-inf", (0, 0, 0, float("inf"), 0)),
                             ("position-range", (1_000_001, 0, 0, 0, 0)),
                             ("uv-range", (0, 0, 0, 65, 0))):
            vertices = [first, (1, 0, 0, 1, 0), (0, 1, 0, 0, 1)]
            cls.fixtures[f"uv20-{label}.mdl"] = build_mdl(**static20, vertices=vertices, suffix=b"\0")
            if label in ("nan", "position-range"):
                selected52 = build_mdl(magic=b"MDLV0016", stride=52,
                    vertices=vertices, include_mdls=False)
                cls.fixtures[f"selected52-{label}-before20.mdl"] = selected52 + plain20[9:]
        # The outer20 candidate itself has format9/terminal indices/exact0.
        # A later52 block inside its vertex bytes must nevertheless win the
        # old complete-file search, not a new per-offset [52,20] stride list.
        outer20 = bytearray(build_mdl(**static20, vertices=[(0, 0, 0, 0, 0)] * 12,
                                     indices=[0, 1, 11], suffix=b"\0"))
        embedded_offset = 9 + 24 + 8 + 20
        inner52 = legacy52[9 + 24:]
        outer20[embedded_offset:embedded_offset + len(inner52)] = inner52
        cls.fixtures["uv20-embedded-legacy52.mdl"] = bytes(outer20)
        cls.uv20_priority_offsets = {
            "uv20-before-legacy52.mdl": len(plain20) + 24,
            "uv20-before-sparse52.mdl": len(plain20) + 24,
            "uv20-embedded-legacy52.mdl": embedded_offset,
        }
        legacy = cls.fixtures["legacy-attachments.mdl"]
        cls.fixtures["legacy-truncated.mdl"] = legacy[:-1]
        nonfinite = bytearray(legacy)
        # Last attachment matrix translation is an authored numeric payload.
        struct.pack_into("<f", nonfinite, len(nonfinite) - 16, float("nan"))
        cls.fixtures["legacy-nonfinite.mdl"] = bytes(nonfinite)
        sparse = cls.fixtures["unused-tail.mdl"]
        cls.fixtures["sparse-before-strict.mdl"] = (
            sparse[:sparse.index(b"MDLS")] + build_mdl()[9:]
        )
        cls.fixtures["ambiguous-sparse-blocks.mdl"] = (
            sparse[:sparse.index(b"MDLS")] + sparse[9:]
        )
        strict_nan = cls.fixtures["nan-vertex.mdl"]
        cls.fixtures["invalid-strict-before-sparse.mdl"] = (
            strict_nan[:strict_nan.index(b"MDLS")] + sparse[9:]
        )
        bad_bounds = bytearray(legacy)
        struct.pack_into("<I", bad_bounds, bad_bounds.index(b"MDLS0002\0") + 9, len(legacy))
        cls.fixtures["legacy-bad-bounds.mdl"] = bytes(bad_bounds)
        for name, blob in cls.fixtures.items():
            (tmp / name).write_bytes(blob)
        paths = [str(tmp / name) for name in cls.fixtures]
        paths += [str(path) for path in REAL_ATTACHMENT_ASSETS]
        completed = subprocess.run(
            [str(cls.binary), *paths],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise AssertionError(f"harness run failed:\n{completed.stderr}")
        cls.results = {entry["file"]: entry for entry in json.loads(completed.stdout)}
        cls.real_result = (
            cls.results.get("spiritblossomahribase_puppet.mdl")
            if REAL_ATTACHMENT_ASSETS
            else None
        )

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_stride_80_block_parses_positions_uv_and_indices(self):
        entry = self.results["stride80.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["version"], "MDLV0023")
        self.assertEqual(entry["stride"], 80)
        self.assertEqual(entry["normal"], [0, 0, 1])
        self.assertEqual(entry["tangent"], [1, 0, 0, -1])
        self.assertEqual(entry["vertexCount"], 3)
        self.assertEqual(entry["triangleCount"], 2)
        self.assertEqual(entry["indices"], [0, 1, 2, 2, 1, 0])
        self.assertEqual(
            entry["vertices"][0], [-10.0, -20.0, 0.0, 0.25, 0.75]
        )
        self.assertEqual(entry["vertices"][2], [0.0, 20.0, 0.0, 0.375, 0.25])

    def test_stride_84_block_reads_uv_from_trailing_bytes(self):
        entry = self.results["stride84.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["stride"], 84)
        self.assertNotIn("tangent", entry)
        self.assertEqual(entry["vertices"][1], [10.0, -20.0, 0.0, 0.5, 0.75])

    def test_stride_48_block_proven_by_real_asset_parses(self):
        entry = self.results["stride48.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["version"], entry["stride"]), ("MDLV0023", 48))
        self.assertEqual(entry["vertices"][0], [-10.0, -20.0, 0.0, 0.25, 0.75])

    def test_mdlv0016_preserves_the_verified_stride_52_mesh(self):
        entry = self.results["mdlv0016.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["version"], entry["stride"]), ("MDLV0016", 52))
        self.assertFalse(self.results["mdlv0016-wrong-stride.mdl"]["ok"])

    def test_static_uv20_preserves_positions_uv_and_renamed_resource(self):
        entry = self.results["uv20-static.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["version"], entry["stride"], entry["vertexCount"]), ("MDLV0016", 20, 3))
        self.assertEqual(entry["vertices"], self.results["mdlv0016.mdl"]["vertices"])
        self.assertEqual(entry["indices"], [0, 1, 2, 2, 1, 0])
        renamed = self.results["renamed-static-paper.mdl"]
        self.assertTrue(renamed["ok"], renamed)
        self.assertEqual(renamed["stride"], 20)
        self.assertEqual(renamed["vertices"], [list(vertex) for vertex in self.uv20_vertices])
        self.assertNotEqual(renamed["blockOffset"], entry["blockOffset"])

    def test_static_uv20_never_preempts_legacy52_whole_file_selection(self):
        for name, offset in self.uv20_priority_offsets.items():
            with self.subTest(name=name):
                entry = self.results[name]
                self.assertTrue(entry["ok"], entry)
                self.assertEqual(entry["stride"], 52)
                self.assertEqual(entry["blockOffset"], offset)
        self.assertEqual(self.results["uv20-before-sparse52.mdl"]["vertexCount"], 4)

    def test_selected_legacy52_numeric_failure_cannot_fall_back_to_static20(self):
        for label, message in (("nan", "non-finite vertex data at index 0"),
                               ("position-range", "vertex data out of accepted range at index 0")):
            with self.subTest(label=label):
                entry = self.results[f"selected52-{label}-before20.mdl"]
                self.assertFalse(entry["ok"], entry)
                self.assertEqual(entry["error"], message)

    def test_legacy52_keeps_its_unique_and_ambiguous_tail_rules(self):
        entry = self.results["legacy52-sparse.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["stride"], entry["vertexCount"], entry["indices"]), (52, 4, [0, 1, 2]))
        self.assertFalse(self.results["legacy52-ambiguous-sparse.mdl"]["ok"])
        ambiguous = self.results["legacy52-ambiguous-before20.mdl"]
        self.assertFalse(ambiguous["ok"], ambiguous)
        self.assertIn("no strict bind-pose mesh block", ambiguous["error"])

    def test_static_uv20_requires_format_terminal_index_and_exact_zero_tail(self):
        for label in ("unused-tail", "ambiguous-unused-tail", "no-tail", "two-zero-tail",
                      "nonzero-tail", "mdls", "mdla", "format0", "format8", "format10",
                      "format9-stride80-tail", "bad-index", "nontriangle"):
            with self.subTest(label=label):
                self.assertFalse(self.results[f"uv20-{label}.mdl"]["ok"])

    def test_static_uv20_numeric_failures_are_not_reinterpreted(self):
        for label, message in (("nan", "non-finite"), ("uv-inf", "non-finite"),
                               ("position-range", "out of accepted range"), ("uv-range", "out of accepted range")):
            with self.subTest(label=label):
                entry = self.results[f"uv20-{label}.mdl"]
                self.assertFalse(entry["ok"], entry)
                self.assertIn(message, entry["error"])

    def test_static_uv20_profile_does_not_expand_other_versions(self):
        for version in ("MDLV0014", "MDLV0017", "MDLV0019", "MDLV0021", "MDLV0023"):
            with self.subTest(version=version):
                self.assertFalse(self.results[version + "-uv20.mdl"]["ok"])

    def test_mdlv0013_bind_mesh_preserves_geometry_resource_rename_and_block_offset(self):
        for name in ("mdlv0013.mdl", "renamed-sleeve52.mdl", "moved-owned-arm52.mdl"):
            with self.subTest(name=name):
                entry = self.results[name]
                self.assertTrue(entry["ok"], entry)
                self.assertEqual((entry["version"], entry["stride"]), ("MDLV0013", 52))
                self.assertEqual(entry["vertexCount"], 3)
                changed = name == "moved-owned-arm52.mdl"
                self.assertEqual(entry["indices"], [2, 0, 1] if changed else [0, 1, 2, 2, 1, 0])
                self.assertEqual(entry["triangleCount"], 1 if changed else 2)
                self.assertEqual(entry["blockOffset"], 9 + (len(self.legacy13_prefix) if changed else 24))
                expected = self.legacy13_vertices if changed else [
                    (-10, -20, 0, 0.25, 0.75), (10, -20, 0, 0.5, 0.75), (0, 20, 0, 0.375, 0.25)]
                self.assertEqual(entry["vertices"], [list(vertex) for vertex in expected])
                # No MDAT is present; empty attachments do not qualify rig or animation readers.
                self.assertEqual(entry["attachments"], [])

    def test_mdlv0013_does_not_accept_other_strides_or_invalid_mesh_data(self):
        rejected = ["v13-bad-index.mdl", "v13-nontriangle.mdl", "v13-short-vertices.mdl",
                    "v13-short-indices.mdl"] + [f"v13-wrong-stride{stride}.mdl" for stride in (20, 48, 80, 84)]
        for name in rejected:
            with self.subTest(name=name):
                self.assertFalse(self.results[name]["ok"], self.results[name])
                self.assertIn("no strict bind-pose mesh block", self.results[name]["error"])
        self.assertFalse(self.results["v13-nan.mdl"]["ok"])
        self.assertIn("non-finite vertex data", self.results["v13-nan.mdl"]["error"])

    def test_mdlv0014_reads_only_the_verified_stride_52_mesh(self):
        entry = self.results["mdlv0014.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual((entry["version"], entry["stride"]), ("MDLV0014", 52))

    def test_mdlv0016_does_not_expand_the_mdlv0023_attachment_contract(self):
        entry = self.results["mdlv0016-with-mdat.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertIn("unsupported attachment mdl magic MDLV0016", entry["attachmentError"])

    def test_mdlv0021_magic_is_accepted(self):
        entry = self.results["mdlv0021.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["version"], "MDLV0021")

    def test_mdlv0017_magic_is_accepted_by_the_strict_mesh_reader(self):
        entry = self.results["mdlv0017.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["version"], "MDLV0017")

    def test_mdlv0019_magic_is_accepted_by_the_strict_mesh_reader(self):
        entry = self.results["mdlv0019.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["version"], "MDLV0019")
        self.assertEqual(entry["stride"], 80)

    def test_unknown_magic_fails_closed(self):
        entry = self.results["bad-magic.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("unsupported puppet mdl magic", entry["error"])

    def test_missing_block_fails_closed(self):
        entry = self.results["no-block.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("no strict bind-pose mesh block", entry["error"])

    def test_ambiguous_partial_index_layout_fails_closed(self):
        entry = self.results["sparse-indices.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("no strict bind-pose mesh block", entry["error"])

    def test_unreferenced_tail_preserves_all_vertices_and_original_indices(self):
        entry = self.results["unused-tail.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["stride"], 80)
        self.assertEqual(entry["vertexCount"], 11)
        self.assertEqual(entry["indices"], [0, 3, 7])
        self.assertEqual(entry["vertices"][-1], [10.0, -10.0, 0.0, 1.0, 0.5])

    def test_unreferenced_tail_does_not_relax_bounds_or_finite_validation(self):
        self.assertFalse(self.results["too-many-vertices.mdl"]["ok"])
        self.assertFalse(self.results["unused-tail-oob.mdl"]["ok"])
        entry = self.results["unused-tail-nan.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("non-finite vertex data", entry["error"])

    def test_legacy_terminal_index_candidate_precedes_sparse_candidate(self):
        entry = self.results["sparse-before-strict.mdl"]
        self.assertTrue(entry["ok"], entry)
        self.assertEqual(entry["vertexCount"], 3)
        self.assertEqual(entry["stride"], 80)
        self.assertGreater(entry["blockOffset"], 900)

    def test_invalid_legacy_candidate_does_not_fall_through_to_sparse(self):
        entry = self.results["invalid-strict-before-sparse.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("non-finite vertex data", entry["error"])

    def test_multiple_sparse_blocks_fail_closed(self):
        self.assertFalse(self.results["ambiguous-sparse-blocks.mdl"]["ok"])

    def test_non_finite_vertex_fails_closed(self):
        entry = self.results["nan-vertex.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("non-finite vertex data", entry["error"])

    def test_blocks_after_mdls_marker_are_not_scanned(self):
        entry = self.results["after-mdls.mdl"]
        self.assertFalse(entry["ok"])
        self.assertIn("no strict bind-pose mesh block", entry["error"])

    def test_mdls_hierarchy_and_mdat_local_matrix_form_bind_frame(self):
        attachments = self.results["attachments.mdl"]["attachments"]
        self.assertEqual([item["name"] for item in attachments], ["hand", "orb"])
        self.assertEqual(attachments[0]["boneIndex"], 1)
        self.assertEqual(attachments[0]["modelLocalFrame"][12:15], [5.0, 7.0, 0.0])
        self.assertEqual(attachments[0]["modelFrame"][12:15], [-75.0, -13.0, 0.0])
        self.assertEqual(attachments[0]["sceneFrame"][12:15], [-75.0, 13.0, 0.0])
        self.assertEqual(attachments[1]["modelFrame"][12:15], [-100.0, -50.0, 0.0])
        self.assertEqual(attachments[1]["sceneFrame"][12:15], [-100.0, 50.0, 0.0])

    def test_current_bone_world_projects_the_preserved_attachment_local_frame(self):
        dynamic = self.results["attachments.mdl"]["dynamicAttachments"]
        self.assertEqual(dynamic["hand"], [55.0, -87.0])
        self.assertEqual(dynamic["orb"], [0.0, 0.0])

    def test_accepted_bone_and_attachment_noise_composes_strict_affine_bind_and_current_frames(self):
        clean = self.results["affine-clean-attachment.mdl"]
        noisy = self.results["affine-noise-attachment.mdl"]
        self.assertNotIn("attachmentError", noisy)
        self.assertEqual(noisy["attachments"], clean["attachments"])
        self.assertEqual(noisy["dynamicAttachmentMatrices"], clean["dynamicAttachmentMatrices"])
        unaligned = self.results["affine-noise-attachment-unaligned.mdl"]
        self.assertEqual(unaligned["attachments"], noisy["attachments"])
        self.assertEqual(unaligned["dynamicAttachmentMatrices"], noisy["dynamicAttachmentMatrices"])
        for attachment in noisy["attachments"]:
            for field in ("modelLocalFrame", "modelFrame", "sceneFrame"):
                self.assertEqual([attachment[field][i] for i in (3, 7, 11, 15)], [0, 0, 0, 1])
        for frame in noisy["dynamicAttachmentMatrices"].values():
            self.assertEqual([frame[i] for i in (3, 7, 11, 15)], [0, 0, 0, 1])

    def test_each_bone_and_attachment_homogeneous_component_outside_tolerance_is_rejected(self):
        for source in ("bone", "attachment"):
            for component in (3, 7, 11, 15):
                with self.subTest(source=source, component=component):
                    row = self.results[f"nonaffine-{source}-{component}.mdl"]
                    self.assertNotIn("attachments", row)
                    self.assertIn("invalid affine matrix", row["attachmentError"])

    def test_legacy_attachments_preserve_bind_and_animated_frames(self):
        modern = self.results["attachments.mdl"]
        for name in ("legacy-attachments.mdl", "v21-attachments.mdl"):
            with self.subTest(name=name):
                legacy = self.results[name]
                self.assertNotIn("attachmentError", legacy)
                self.assertEqual(legacy["attachments"], modern["attachments"])
                self.assertEqual(legacy["dynamicAttachmentMatrices"], modern["dynamicAttachmentMatrices"])
                self.assertEqual(legacy["attachments"][0]["sceneFrame"][12:15], [-75, 13, 0])
                self.assertEqual(legacy["dynamicAttachments"]["hand"], [55, -87])

    def test_mdlv0019_attachment_preserves_local_bind_scene_and_current_matrices(self):
        row = self.results["v19-attachments.mdl"]
        self.assertTrue(row["ok"], row)
        self.assertNotIn("attachmentError", row)
        self.assertEqual(row["attachments"], self.results["attachments.mdl"]["attachments"])
        point, root = row["attachments"]
        self.assertEqual((point["name"], point["boneIndex"]), ("hand", 1))
        self.assertEqual(point["modelLocalFrame"], matrix(5, 7))
        self.assertEqual(point["modelFrame"], matrix(-75, -13))
        self.assertEqual(point["sceneFrame"], matrix(-75, 13))
        self.assertEqual(root["modelFrame"], matrix(-100, -50))
        self.assertEqual(row["dynamicAttachmentMatrices"], {"hand": matrix(55, -87), "orb": matrix()})

    def test_mdlv0019_renamed_socket_and_equivalent_parent_chain_keep_complete_frames(self):
        expected_local = [0, 2, 0, 0, -3, 0, 0, 0, 0, 0, 1, 0, 8, -11, 0, 1]
        expected_bind = [0, 2, 0, 0, -3, 0, 0, 0, 0, 0, 1, 0, -72, -31, 0, 1]
        expected_scene = [0, -2, 0, 0, 3, 0, 0, 0, 0, 0, 1, 0, -72, 31, 0, 1]
        expected_current = [0, -2, 0, 0, 3, 0, 0, 0, 0, 0, 1, 0, 58, -69, 0, 1]
        for name, bone in (("renamed-socket19.mdl", 1), ("equivalent-chain19.mdl", 2)):
            with self.subTest(name=name):
                row = self.results[name]
                self.assertTrue(row["ok"], row)
                self.assertNotIn("attachmentError", row)
                point = row["attachments"][0]
                self.assertEqual((point["name"], point["boneIndex"]), ("socket-renamed", bone))
                self.assertEqual(point["modelLocalFrame"], expected_local)
                self.assertEqual(point["modelFrame"], expected_bind)
                self.assertEqual(point["sceneFrame"], expected_scene)
                self.assertEqual(row["dynamicAttachmentMatrices"]["socket-renamed"], expected_current)

    def test_mdlv0019_wrong_skeleton_and_invalid_attachment_records_remain_rejected(self):
        for name in ("v19-wrong-mdls3.mdl", "v19-wrong-mdls4.mdl"):
            with self.subTest(name=name):
                row = self.results[name]
                self.assertTrue(row["ok"], row)
                self.assertNotIn("attachments", row)
                self.assertIn("requires", row["attachmentError"])
        for name, message in (("v19-bad-bone.mdl", "references missing bone 9"),
                              ("v19-bad-parent.mdl", "invalid parent 1 for bone 1"),
                              ("v19-nonfinite.mdl", "invalid"),
                              ("v19-truncated.mdl", "invalid MDAT0001 bounds"),
                              ("v19-bad-bounds.mdl", "invalid MDAT0001 bounds")):
            with self.subTest(name=name):
                row = self.results[name]
                self.assertTrue(row["ok"], row)
                self.assertNotIn("attachments", row)
                self.assertIn(message, row["attachmentError"])

    def test_attachment_container_and_skeleton_versions_must_match(self):
        for name in ("legacy-wrong-skeleton.mdl", "modern-wrong-skeleton.mdl"):
            with self.subTest(name=name):
                self.assertIn("requires", self.results[name]["attachmentError"])

    def test_legacy_attachment_integrity_rejections(self):
        self.assertIn("references missing bone 9", self.results["legacy-bad-bone.mdl"]["attachmentError"])

    def test_legacy_invalid_bounds_and_nonfinite_matrix_fail_closed(self):
        for name in ("legacy-truncated.mdl", "legacy-nonfinite.mdl", "legacy-bad-bounds.mdl"):
            with self.subTest(name=name):
                self.assertNotIn("attachments", self.results[name])
                self.assertIn("invalid", self.results[name]["attachmentError"])

    def test_prepared_projection_retains_typed_selected_row_order_and_missing_world_failure(self):
        control = self.results["typed-projection-control"]
        self.assertTrue(control["hasRawRows"])
        self.assertTrue(control["unnamedFramesEmpty"])
        self.assertEqual(control["lastSelectedTranslation"], 7)
        self.assertTrue(control["firstBadWorldRejected"])

    def test_attachment_with_missing_bone_fails_closed(self):
        entry = self.results["bad-attachment-bone.mdl"]
        self.assertIn("references missing bone 9", entry["attachmentError"])

    def test_duplicate_names_preserve_raw_records_and_bind_the_first_in_existing_profiles(self):
        for name in ("duplicate-attachment.mdl", "legacy-duplicate.mdl", "v19-duplicate.mdl"):
            with self.subTest(name=name):
                entry = self.results[name]
                self.assertNotIn("attachmentError", entry)
                self.assertEqual([a["name"] for a in entry["attachments"]], ["hand", "hand"])
                self.assertEqual([a["boneIndex"] for a in entry["attachments"]], [1, 0])
                self.assertEqual(entry["dynamicAttachments"], {"hand": [55, -87]})

    def test_reordered_and_renamed_duplicates_keep_indices_and_select_the_new_first(self):
        for label, name, first, last, position in (
            ("ordered-duplicates", "socket", [5, 7, 0], [23, -11, 0], [55, -87]),
            ("renamed-reordered", "jointA", [23, -11, 0], [5, 7, 0], [73, -69]),
        ):
            with self.subTest(label=label):
                row = self.results[label + ".mdl"]
                self.assertNotIn("attachmentError", row)
                self.assertEqual([a["name"] for a in row["attachments"]], [name, "peer", "anchor", name])
                self.assertEqual(row["attachments"][0]["modelLocalFrame"][12:15], first)
                self.assertEqual(row["attachments"][3]["modelLocalFrame"][12:15], last)
                self.assertEqual(row["dynamicAttachments"], {name: position, "peer": [-2, -3], "anchor": [9, -4]})
        renamed = self.results["renamed-first-only.mdl"]
        self.assertEqual(renamed["dynamicAttachments"]["otherSocket"], [55, -87])
        self.assertEqual(renamed["dynamicAttachments"]["socket"], [73, -69])

    def test_shadowed_records_still_require_valid_bones_and_finite_matrices(self):
        for label, reason in (("shadowed-bad-bone", "references missing bone 9"),
                              ("shadowed-nonfinite", "invalid affine matrix")):
            with self.subTest(label=label):
                row = self.results[label + ".mdl"]
                self.assertNotIn("attachments", row)
                self.assertIn(reason, row["attachmentError"])

    def test_real_ahri_asset_cross_checks_three_attachment_bind_frames(self):
        if self.real_result is None:
            self.skipTest("isolated 3769688830 attachment asset is unavailable")
        attachments = {
            item["name"]: item for item in self.real_result["attachments"]
        }
        self.assertEqual(set(attachments), {"aaaaaaaaa", "orb", "Attachment"})
        expected = {
            "aaaaaaaaa": (-807.9761, 223.3849),
            "orb": (-205.5704, -45.2606),
            "Attachment": (-39.8856, 300.5312),
        }
        for name, (x, y) in expected.items():
            frame = attachments[name]["sceneFrame"]
            self.assertAlmostEqual(frame[12], x, places=3)
            self.assertAlmostEqual(frame[13], y, places=3)


class PuppetMeshWorldGeometryContractTests(unittest.TestCase):
    def test_static_and_animated_puppets_share_world_geometry_mapping(self) -> None:
        recomposer = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/ScenePuppetMeshGeometry.swift"
        ).read_text(encoding="utf-8")
        load = (REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Puppet/ScenePuppetLayerLoad.swift").read_text(
            encoding="utf-8"
        )
        base = (REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneBaseImageTextureLoad.swift").read_text(
            encoding="utf-8"
        )
        preflight = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneResolvedMaterialFramePreflight.swift"
        ).read_text(encoding="utf-8")
        compositor = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneImageLayerCompositor.swift"
        ).read_text(encoding="utf-8")
        renderer = read_source_family(REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer.swift")
        blend_pipeline = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneLayerColorBlendPipeline.swift"
        ).read_text(encoding="utf-8")
        graph_composition = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneResolvedMaterialGraphComposition.swift"
        ).read_text(encoding="utf-8")
        extent_policy = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneOffscreenResolutionPolicy.swift"
        ).read_text(encoding="utf-8")
        self.assertNotIn("contentFit", recomposer)
        self.assertNotIn("ContentFit", recomposer)
        self.assertNotIn("coverageExtent", recomposer)
        self.assertIn(
            "effectSourceExtentContract: .exactSamplingTexture", recomposer
        )
        self.assertNotIn("var renderSize:", load)
        self.assertIn("private(set) var geometryProducts: [Int: SceneGeometryProduct]", base)
        self.assertIn("func setPuppetGeometry(", base)
        self.assertIn("samplingAtlas: MTLTexture", base)
        self.assertIn("samplingCandidate: SceneTextureCandidate?", base)
        self.assertNotIn("setPuppetSource(", base)
        self.assertNotIn("recomposeByteBudget", recomposer)
        self.assertNotIn("targetDimensions", recomposer)
        self.assertNotIn("makeTexture", recomposer)
        self.assertIn("allowsMissingMeshTextureProduct: true", load)
        self.assertIn("puppet mesh path rejected", load)
        self.assertIn("desiredSize = selectedSource.candidate?.mappedSize", preflight)
        self.assertIn("?.effectSourceExtentContract ?? .scalableStandard", preflight)
        self.assertIn(
            "extentPolicy: effectSourceExtentContract.targetPolicy",
            preflight,
        )
        self.assertIn("case exactSamplingTexture", extent_policy)
        self.assertIn("requiresExactInputExtent: true", extent_policy)
        self.assertIn("sourceTexture = source.texture", preflight)
        self.assertNotIn("SceneGeometryCapture", preflight)
        self.assertNotIn("viewportToAuthoredUV", preflight)
        self.assertNotIn("capturesGeometry", graph_composition)
        self.assertNotIn("compositesFullViewport", graph_composition)
        self.assertIn("finalTexture,", compositor)
        self.assertIn("request.geometryProduct", compositor)
        self.assertIn(
            "geometryProduct: request.geometryProduct", compositor
        )
        self.assertNotIn("mainPass.encoder()", compositor)
        self.assertIn("func bindGeometry(", blend_pipeline)
        self.assertIn("if let geometryProduct", blend_pipeline)
        # Atlas/source fallback still refuses Puppet, while a successful graph
        # output now flows through the typed GeometryProduct publication path.
        self.assertEqual(renderer.count("if geometryProduct == nil,"), 1)
        self.assertIn("geometryProduct: geometryProduct", renderer)
        self.assertIn("publications[layerID] = nil", base)
        self.assertNotIn("provider(.puppet", base)
        self.assertIn("sourceTexture,", recomposer)
        self.assertIn("atlasTexture: MTLTexture", recomposer)
        self.assertIn("samplingTexture: atlasTexture", recomposer)
        self.assertIn("geometryModelMatrix(", preflight)
        self.assertIn(
            "claim.frameInputContract.effectTextureProjectionSource",
            preflight,
        )


if __name__ == "__main__":
    unittest.main()
