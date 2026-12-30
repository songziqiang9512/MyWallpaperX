#!/usr/bin/env python3
"""CPU Puppet preparation through production sources and owned MDL inputs."""

from __future__ import annotations

import hashlib
import json
import math
import shutil
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_puppet_animation import animation_record
from script.tests.scene.test_scene_puppet_mesh import build_attachment_block, build_mdl
from script.tests.scene.test_scene_puppet_rig import build_rig_mdl
from script.tests.support.scene_pkg_fixture import make_package


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
LAYER_LOAD = SCENE / "Systems/Puppet/ScenePuppetLayerLoad.swift"
CASES = ROOT / "script/tests/fixtures/scene/model/ScenePuppetPreparationCases.swift"
SOURCES = [
    "../SteamWorkshopStorage/ScenePlaybackSource.swift",
    "Format/ScenePkgReader.swift",
    "Resources/Assets/SceneResourceIdentity.swift",
    "Resources/Assets/SceneResourceView+Backing.swift",
    "Resources/Assets/SceneResourceIndex.swift",
    "Resources/Assets/SceneResourceView.swift",
    "Runtime/Frame/SceneMaterialRenderState.swift",
    "Format/SceneMdlPuppetMeshReader.swift",
    "Format/SceneMdlPuppetRigReader.swift",
    "Format/SceneMdlPuppetAttachmentReader.swift",
    "Format/SceneMdlPuppetAnimation.swift",
    "Format/SceneMdlPuppetAnimationReader.swift",
    "Format/ScenePuppetAnimationLayer.swift",
    "Format/SceneTimelineAnimation.swift",
    "Format/ScenePuppetBoneCatalog.swift",
    "Systems/Script/ScenePuppetBoneTransformBridge.swift",
    "Systems/Puppet/ScenePuppetAnimationSelection.swift",
    "Systems/Puppet/ScenePuppetSkinMatrixProjection.swift",
    "Systems/Puppet/ScenePuppetAnimationEvaluator.swift",
    "Systems/Puppet/ScenePuppetAnimationEvaluator+Transforms.swift",
    "Systems/Puppet/ScenePuppetAnimationEvaluator+FrameSampling.swift",
    "Systems/Puppet/ScenePuppetAttachmentPoseProjection.swift",
    "Systems/Puppet/ScenePuppetTranslationMotion.swift",
    "Systems/Puppet/ScenePuppetAnimationControl.swift",
    "Systems/Puppet/ScenePuppetAnimationPlaybackRuntime.swift",
    "Systems/Properties/ScenePuppetAnimationPropertyTarget.swift",
    "Rendering/Geometry/SceneMatrix.swift",
    "Runtime/Session/ScenePreparedPuppetResources.swift",
]

def matrix(x: float = 0, y: float = 0) -> list[float]:
    result = [0.0] * 16
    result[0] = result[5] = result[10] = result[15] = 1.0
    result[12], result[13] = x, y
    return result


def with_paired_curves(record: bytes, samples: int) -> bytes:
    # Replace the absent pre-bounds channel, leaving bounds and events intact.
    tail = bytes(1 + 25 + 4)
    assert record.endswith(tail)
    values = struct.pack(f"<{samples}f", *(index / (samples - 1) for index in range(samples)))
    return (record[:-len(tail)] + b"\1" + struct.pack("<4I", 1, 0x4225DD93, 2, len(values))
            + values + struct.pack("<HI", 1, len(values)) + values + tail[1:])


def fixture_mdl(
    *, reference: list[list[float]] | None = None,
    root_bind: list[float] | None = None,
    animation: bool = True,
    counted_loop: bool = False,
    bad_animation: bool = False,
    bad_parent: bool = False,
    bone_names: tuple[str, str] = ("root", "child"),
    bone_order: tuple[int, int] = (0, 1),
    independent_roots: bool = False,
    animation_records: list[bytes] | None = None,
    attachment_records: list[tuple[int, str, list[float]]] | None = None,
) -> bytes:
    """Write a small owned legacy/modern fixture, not a parser."""
    vertices = bytearray()
    for x, y, u, v in ((-10, -20, 0, 1), (10, -20, 1, 1), (0, 20, 0.5, 0)):
        record = bytearray(80)
        struct.pack_into("<3f", record, 0, x, y, 0)
        struct.pack_into("<4I", record, 40, bone_order.index(0), 0, 0, 0)
        struct.pack_into("<4f", record, 56, 1, 0, 0, 0)
        struct.pack_into("<2f", record, 72, u, v)
        vertices += record
    indices = struct.pack("<6H", 0, 1, 2, 2, 1, 0)
    modern = animation_records is not None or counted_loop
    body = bytearray((b"MDLV0023\0" if modern else b"MDLV0017\0") + b"\0" * 24)
    body += struct.pack("<II", 0, len(vertices)) + vertices
    body += struct.pack("<I", len(indices)) + indices
    if counted_loop:
        body[:8] = b"MDLV0026"
        body += struct.pack("<BB5I", 0, 1, 16, 17, 0, 0, 6) + bytes(12)
    skeleton = bytearray((b"MDLS0004\0" if modern else b"MDLS0002\0")
                         + b"\0" * 4 + struct.pack("<I", 2))
    bind_matrices = (root_bind or matrix(4), matrix(2))
    for index in bone_order:
        bind = bind_matrices[index]
        skeleton += bone_names[index].encode("utf-8") + b"\0"
        source_parent = -1 if index == 0 or independent_roots else (1 if bad_parent else 0)
        parent = -1 if source_parent < 0 else bone_order.index(source_parent)
        skeleton += struct.pack("<IiI16f", 1, parent, 64, *bind) + b"{}\0"
    if reference is not None:
        skeleton += b"\0\0\1" + struct.pack("<32f",
            *(value for index in bone_order for value in reference[index]))
    struct.pack_into("<I", skeleton, 9, len(body) + len(skeleton))
    attachments = (build_attachment_block(attachment_records, len(body) + len(skeleton))
                   if attachment_records is not None else b"")
    if not animation:
        return bytes(body + skeleton + attachments + b"\0")
    if animation_records is not None:
        records = animation_records
    else:
        record = bytearray(struct.pack("<II", 101, 0) + b"owned-motion\0loop\0")
        record += struct.pack("<fIII", 1, 2, 4, 2) if counted_loop else struct.pack("<fIII", 1, 1, 0, 2)
        for bone in bone_order:
            record += struct.pack("<II", 0, 72)
            for frame in range(2):
                translation = (4 + frame * 26) if bone == 0 else 2
                record += struct.pack("<9f", translation, 0, 0, 0, 0, 0, 1, 1, 1)
        record += bytes(39 if counted_loop else 10)
        records = [b"invalid" if bad_animation else record]
    block = bytearray((b"MDLA0006\0" if modern else b"MDLA0004\0")
                      + b"\0" * 4 + struct.pack("<I", len(records)))
    block += b"".join(records)
    if counted_loop:
        block[:8] = b"MDLA0007"
        block += bytes(12)
    struct.pack_into("<I", block, 9, len(body) + len(skeleton) + len(attachments) + len(block))
    return bytes(body + skeleton + attachments + block)


LEGACY_CONTROL_CASES = {
    "bind": {},
    "assembled": {"assembled": True},
    "reordered": {"assembled": True, "roles": (0, 1)},
    "truncated": {"assembled": True, "fault": "truncated"},
    "nonplanar": {"assembled": True, "fault": "nonplanar"},
    "unmapped": {"assembled": True, "fault": "unmapped"},
    "unmapped-bind": {"fault": "unmapped"},
    "empty-mdla4": {"roles": ()},
    "empty-mdla5": {"assembled": True, "roles": ()},
}


def legacy_control_mdl(
    *, assembled: bool = False, roles: tuple[int, ...] = (1, 0), fault: str | None = None,
) -> bytes:
    bind = [matrix(1, 2), matrix(4), matrix(0, 3)]
    original_controls = [matrix(5, 5), matrix(2, 9)]
    assembled_controls = [matrix(16, 8), matrix(13, 12)]
    skeleton_tail = struct.pack("<H", len(roles))
    for role in roles:
        skeleton_tail += struct.pack("<BII16f", 0, 2, role, *original_controls[role])
    skeleton_tail += bytes([assembled])
    if assembled:
        for value in [matrix(12, 5), *bind[1:], *(assembled_controls[role] for role in roles)]:
            skeleton_tail += struct.pack("<16f", *value)
    if roles:
        skeleton_tail += struct.pack("<IH3f", 0, 3, 0, 4, 3)
        skeleton_tail += struct.pack("<HI3fHI3fH", 1, 1, 4, 0, 0, 1, 2, 0, 3, 0, 0)
        joint = 0 if fault == "unmapped" else 1
        skeleton_tail += struct.pack("<HIIIHIHIIfIH3I",
            1, 0, 1, 1, 1, 0, 1, 2, 1, 7, 0, 3, 0, joint, 2)
        skeleton_tail += b"\1" + bytes(76 * 3) + b"\1" + struct.pack("<3I", 0, 1, 2)
    bones = build_rig_mdl(
        magic=b"MDLV0019" if assembled else b"MDLV0017",
        skeleton_marker=b"MDLS0002\0",
        animation_marker=b"MDLA0005\0" if assembled else b"MDLA0004\0",
        bone_count=3, bone_states=(3, 1, 3),
        bone_names=("pivot-renamed", "elbow-renamed", "tip-renamed") if roles == (0, 1)
            else ("carrier", "link", "end"),
        bind_matrices=bind, skeleton_tail=skeleton_tail)

    def sample(x: float, y: float, rz: float = 0, ry: float = 0) -> tuple[float, ...]:
        return (x, y, 0, 0, ry, rz, 1, 1, 1)

    def clip(clip_id: int, mode: str, root_end: float) -> bytes:
        body = animation_record(clip_id, f"Motion {clip_id}", 1, 3, fps=2, mode=mode,
            track_samples={0: [sample(1, 2), sample(root_end, 2)],
                           1: [sample(4, 0)] * 2, 2: [sample(0, 3)] * 2},
            legacy_trailer=not assembled, legacy_trailer34=assembled)
        if not roles:
            return body
        trailer_size = 34 if assembled else 10
        goal_x, goal_y = (16, 8) if assembled else (5, 5)
        guide_x, guide_y = (13, 12) if assembled else (2, 9)
        goal_tilt = 0.25 if fault == "nonplanar" and clip_id == 610 else 0
        samples = [
            (sample(goal_x, goal_y, 0.125), sample(goal_x - 1, goal_y + 1, 0.375, goal_tilt)),
            (sample(guide_x, guide_y), sample(guide_x + 2, guide_y - 1)),
        ]
        tracks = b"".join(struct.pack("<II18f", 0, 72, *samples[role][0], *samples[role][1])
                          for role in roles)
        if fault == "truncated":
            return body[:-trailer_size] + tracks[:-36]
        return body[:-trailer_size] + tracks + body[-trailer_size:]

    records = [clip(610, "single", 2)]
    if fault != "truncated":
        records.append(clip(620, "loop", 3))
    animations = b"".join(records)
    return bones + struct.pack("<II", len(bones) + 8 + len(animations), len(records)) + animations


# This observation runs in the existing generated harness because its prepared
# asset keeps the exact Reader results fileprivate.
LEGACY_CONTROL_PROBE = r'''
private func inspectLegacyPose(_ evaluator: ScenePuppetAnimationEvaluator,
                               selection: ScenePuppetAnimationSelection) throws -> [String: Any] {
    func capture(_ samples: [ScenePuppetAnimationEvaluator.FrameSample?]) throws -> [String: Any] {
        var local = Array(repeating: matrix_identity_float4x4, count: evaluator.boneCount)
        var world = local
        let query = try evaluator.writePoseMatrices(selection: selection, frameSamples: samples,
            boneOverrides: [:], blends: nil, locals: &local, worlds: &world)
        let points = try evaluator.deformedPositions(selection: selection, frameSamples: samples)
        return ["world": world.map { [$0.columns.3.x, $0.columns.3.y] },
            "rootRight": [world[0].columns.0.x, world[0].columns.0.y],
            "tipRight": [world[2].columns.0.x, world[2].columns.0.y],
            "points": points.map { [$0.x, $0.y] },
            "queryIndex": query?.index as Any? ?? NSNull(),
            "queryLocal": query.map {
                [$0.local.columns.3.x, $0.local.columns.3.y, $0.local.columns.0.x, $0.local.columns.0.y]
            } as Any? ?? NSNull()]
    }
    let phase = ScenePuppetAnimationEvaluator.FrameSample(frameA: 1, frameB: 1)
    return ["active": try capture([phase, phase]), "inactive": try capture([nil, nil])]
}

private func describeLegacyControls(_ source: ScenePuppetLayerLoad.AssetPreparation,
                                    path: String) throws -> [String: Any] {
    guard case let .ready(asset) = source else { return failure(source) }
    let rig = try asset.rig.get()
    var row = bones(source)
    row["hasTracks"] = rig.hasLegacyControlTracks
    row["singleIDs"] = asset.singleAnimations.map(\.id)
    if let plan = rig.planarConstraint {
        row["chain"] = [plan.root, plan.joint, plan.end]
        row["goalTrack"] = plan.goalTrackIndex
        row["referenceGoal"] = [plan.referenceGoal.x, plan.referenceGoal.y, plan.referenceGoal.z]
        row["referenceGuide"] = [plan.referenceGuide.x, plan.referenceGuide.y]
    }
    switch asset.animationSet {
    case let .failure(error):
        row["error"] = String(describing: error)
        row["pose"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: sourceLayer(51, mesh: path, animated: true, animationID: 610), asset: source))
    case let .success(set):
        row["clips"] = set?.animations.map { clip -> [String: Any] in
            var fields: [String: Any] = [
                "id": clip.id, "ordinaryTrackSamples": clip.transformsByBone.map(\.count),
                "rootX": clip.transformsByBone[0].map { $0.translation.x }
            ]
            switch clip.legacyControls {
            case let .some(.planar(controls)):
                fields["controls"] = "planar"
                fields["goals"] = controls.goals.map { [$0.x, $0.y, $0.z] }
                fields["guides"] = controls.guides.map { [$0.x, $0.y] }
            case .some(.unconsumed):
                fields["controls"] = "unconsumed"
            case nil:
                fields["controls"] = "absent"
            }
            return fields
        }
        let evaluator = try asset.evaluator.get()
        row["preparedIDs"] = set?.animations.map(\.id).filter(evaluator.hasPreparedAnimation)
        if rig.hasLegacyControlTracks, rig.planarConstraint == nil {
            let clip = ScenePuppetAnimationLayer(id: 4, animationID: 620, name: "Authored loop",
                additive: true, blend: 1, blendIn: false, blendOut: false,
                blendTime: 0, rate: 1, visible: true, visibilityBinding: nil)
            let layer = SceneRenderDescriptor.Layer(id: 52, puppetMeshPath: path,
                puppetAnimationLayers: [clip], hasInlineScript: false)
            row["pose"] = try describe(ScenePuppetLayerLoad.preparePose(for: layer, asset: source))
        }
        if let set, set.animations.allSatisfy({
            if case .some(.planar) = $0.legacyControls { return true }
            return false
        }) {
            let layers = zip(set.animations, [0.5, 0.25]).map { clip, blend in
                ScenePuppetAnimationLayer(id: clip.id, animationID: clip.id, name: clip.name,
                    additive: true, blend: blend, blendIn: false, blendOut: false,
                    blendTime: 0, rate: 1, visible: true, visibilityBinding: nil)
            }
            if let selection = try ScenePuppetAnimationSelector.select(
                layers: layers, animationSet: set).get() {
                row["geometry"] = try inspectLegacyPose(evaluator, selection: selection)
            }
        }
    }
    return row
}
'''


class ScenePuppetPreparationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if shutil.which("swiftc") is None:
            raise unittest.SkipTest("swiftc unavailable")
        cls._temporary = tempfile.TemporaryDirectory(prefix="mwx-puppet-preparation-")
        directory = Path(cls._temporary.name)
        source_paths = [LAYER_LOAD, CASES, Path(__file__),
                        Path(make_package.__code__.co_filename), Path(animation_record.__code__.co_filename),
                        Path(build_rig_mdl.__code__.co_filename),
                        *(SCENE / item for item in SOURCES)]
        identity = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in source_paths}
        # Keep the complete production file unchanged; append test cases in the
        # same file only to observe its fileprivate immutable CPU products.
        harness = directory / "preparation.swift"
        cases = CASES.read_text()
        output_marker = '        output["resource-read-checks"] = try resourceReadChecks(root)'
        legacy_cases = json.dumps(list(LEGACY_CONTROL_CASES))
        cases = cases.replace(output_marker, output_marker + f"""
        var legacyControlRows: [String: Any] = [:]
        for label in {legacy_cases} {{
            let path = "legacy-controls-\\(label).mdl"
            legacyControlRows[label] = try describeLegacyControls(
                asset(path, authoredIDs: [610, 620]), path: path)
        }}
        output["legacy-controls"] = legacyControlRows
""")
        harness.write_bytes(LAYER_LOAD.read_bytes() + b"\n" + (cases + LEGACY_CONTROL_PROBE).encode())
        binary = directory / "preparation"
        compilation = subprocess.run(
            ["swiftc", *(str(SCENE / item) for item in SOURCES), str(harness),
             "-module-cache-path", str(directory / "module-cache"), "-o", str(binary)],
            capture_output=True, text=True, timeout=120,
        )
        if compilation.returncode:
            raise AssertionError(compilation.stdout + compilation.stderr)
        reference = [matrix(20, 30), matrix(7, 9)]
        shear = matrix(4)
        shear[4] = 0.25
        small = matrix(4)
        small[0] = 1e-8
        cls.bind_inputs = {"bind-shear.mdl": shear, "bind-small.mdl": small}
        files = {
            "shared.mdl": fixture_mdl(reference=reference),
            "renamed.mdl": fixture_mdl(reference=reference),
            "other.mdl": fixture_mdl(reference=[matrix(90, 60), matrix(3, 8)]),
            "reuse.mdl": fixture_mdl(reference=reference),
            "bind.mdl": fixture_mdl(),
            "bind-shear.mdl": fixture_mdl(root_bind=shear, animation=False),
            "bind-small.mdl": fixture_mdl(root_bind=small, animation=False),
            "bad-reference.mdl": fixture_mdl(reference=[shear, matrix(7, 9)], animation=False),
            "bad-rig.mdl": fixture_mdl(bad_parent=True),
            "bad-animation.mdl": fixture_mdl(bad_animation=True),
            "absent-animation.mdl": fixture_mdl(animation=False),
            "reference-bad-animation.mdl": fixture_mdl(reference=reference, bad_animation=True),
            "reference-absent-animation.mdl": fixture_mdl(reference=reference, animation=False),
            "renamed-reference-failure.mdl": fixture_mdl(
                reference=[matrix(90, 60), matrix(3, 8)], bad_animation=True,
                bone_names=("pivot-renamed", "tip-renamed")),
            "independent-reference-failure.mdl": fixture_mdl(reference=reference,
                bad_animation=True, independent_roots=True),
            "reordered-reference-failure.mdl": fixture_mdl(reference=reference,
                bad_animation=True, independent_roots=True, bone_order=(1, 0),
                bone_names=("anchor-equivalent", "free-equivalent")),
            "reference-bad-rig.mdl": fixture_mdl(reference=reference,
                bad_parent=True, bad_animation=True),
            "invalid-reference-failure.mdl": fixture_mdl(
                reference=[shear, matrix(7, 9)], bad_animation=True),
            "selected-evaluator-failure.mdl": fixture_mdl(reference=reference, root_bind=small),
            "bad-mesh.mdl": b"owned-invalid-mesh",
            "static-uv20.mdl": build_mdl(magic=b"MDLV0016", stride=20,
                vertex_format=9, include_mdls=False, suffix=b"\0"),
        }
        attachments = [(1, "tip", matrix(5, 7)), (0, "peer", matrix(-3, 8)),
                       (1, "tip", matrix(23, -11))]
        loop = fixture_mdl(counted_loop=True, attachment_records=attachments[:1])
        files["counted.mdl"] = loop
        files["short-loop.mdl"] = loop[:-1]
        files["bad-parts.mdl"] = loop.replace(b"\0MDLS0004", b"\1MDLS0004")
        files["wrong-version.mdl"] = loop.replace(b"MDLA0007", b"MDLA0006")
        files["attachment-motion.mdl"] = fixture_mdl(attachment_records=attachments)
        files["attachment-renamed-reordered.mdl"] = fixture_mdl(attachment_records=[
            (bone, "jointA" if name == "tip" else name, local)
            for bone, name, local in [attachments[2], attachments[1], attachments[0]]])
        files["attachment-unique.mdl"] = fixture_mdl(attachment_records=attachments[:2])
        files["case-demand.mdl"] = fixture_mdl(animation_records=[
            animation_record(101, "First demanded", 1, 2, fps=1),
            animation_record(202, "Second demanded", 1, 2, fps=1),
        ])
        def channels(end: float) -> dict[int, list[tuple[float, ...]]]:
            pose = lambda x: (x, 0, 0, 0, 0, 0, 1, 1, 1)
            return {0: [pose(4), pose(end)], 1: [pose(2), pose(2)]}
        single_channels = {0: [(x, 0, 0, 0, 0, 0, 1, 1, 1) for x in (4, 17, 30)],
                           1: [(2, 0, 0, 0, 0, 0, 1, 1, 1)] * 3}
        single_records = [
            animation_record(739, "Owned actual Single", 2, 2, fps=2, mode="single",
                             track_samples=single_channels),
            animation_record(740, "Unavailable optional Single", 2, 2, fps=2, mode="single",
                             track_samples=single_channels, post_bounds_scalar=[[0] * 3] * 2),
            with_paired_curves(animation_record(741, "Skeletal Single", 2, 2, fps=2, mode="single",
                                                track_samples=single_channels), 3),
            animation_record(909, "Unrequested Loop", 1, 2, fps=1, track_samples=channels(12)),
        ]
        for name in ("cold-single.mdl", "cold-loop-demand.mdl"):
            files[name] = fixture_mdl(animation_records=single_records)
        name = "Shared exact 名称"
        files["cold-shared-singles.mdl"] = fixture_mdl(animation_records=[
            animation_record(708, name, 2, 2, fps=2, mode="single", track_samples=single_channels),
            single_records[3],
            animation_record(702, name, 2, 2, fps=2, mode="single", track_samples=single_channels),
            single_records[1],
        ])
        for name, offset in (("partial-additive", 0), ("renamed-partial-resource", 7000)):
            records = [
                animation_record(101 + offset, "Moving base", 1, 2, fps=1,
                                 track_samples=channels(30)),
                animation_record(202 + offset, "Reference root", 1, 2, fps=1,
                                 track_states=[1, 0], track_samples=channels(12)),
                animation_record(204 + offset, "Unknown post-bounds channel", 1, 2, fps=1,
                                 track_samples=channels(9), post_bounds_scalar=[[float("nan"), 765], [0, 0]]),
                animation_record(303 + offset, "Following healthy additive", 1, 2, fps=1,
                                 track_samples=channels(7)),
            ]
            files[name + ".mdl"] = fixture_mdl(animation_records=records)
        def composed_clip(clip_id: int, start: tuple[float, ...], end: tuple[float, ...]) -> bytes:
            root = [(*pose, 1, 1, 1) for pose in (start, end)]
            child = [(2, 0, 0, 0, 0, 0, 1, 1, 1)] * 2
            return animation_record(clip_id, f"Authored pose {clip_id}", 1, 2, fps=1,
                                    track_samples={0: root, 1: child})
        first = composed_clip(510, (12, 0, 0, 0, 0, 1.2), (20, 0, 0, 0, 0, 1.2))
        following = [composed_clip(520, (40, 0, 0, 0, 0, 0), (60, 0, 0, 0, 0, 0)),
                     composed_clip(530, (4, 0, 0, 0, 0, 0), (8, 0, 0, 1.2, 0, 0)),
                     composed_clip(540, (4, 0, 0, 0, 0, 0), (4, 6, 0, 0, 0.8, 0))]
        files["layered-ordinary.mdl"] = fixture_mdl(animation_records=[first, *following])
        files["layered-curves.mdl"] = fixture_mdl(
            animation_records=[with_paired_curves(first, 2), *following])
        for label, options in LEGACY_CONTROL_CASES.items():
            files[f"legacy-controls-{label}.mdl"] = legacy_control_mdl(**options)
        inputs = directory / "inputs"
        inputs.mkdir()
        for name, data in files.items():
            (inputs / name).write_bytes(data)
        (inputs / "puppet-sources.pkg").write_bytes(make_package([
            ("packaged.mdl", files["shared.mdl"]),
            ("bad.mdl", b"selected-bad-package-mesh"),
            (".hidden/rig.mdl", files["shared.mdl"]),
            ("folder.mdl/child.bin", b"directory content"),
        ]))
        (inputs / "directory.mdl").mkdir()
        run = subprocess.run([str(binary), str(inputs)], capture_output=True, text=True, timeout=30)
        if run.returncode:
            raise AssertionError(run.stdout + run.stderr)
        current_identity = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in source_paths}
        if identity != current_identity:
            raise AssertionError("Puppet preparation sources changed during the CPU gate")
        cls.result = json.loads(run.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls._temporary.cleanup()

    def test_prepared_attachments_share_first_binding_in_cold_and_animated_poses(self) -> None:
        rows = self.result["attachment-order"]
        for label, socket, raw_names, cold, live in (
            ("ordered", "tip", ["tip", "peer", "tip"], [11, -7, 0], [37, -7, 0]),
            ("renamed-reordered", "jointA", ["jointA", "peer", "jointA"], [29, 11, 0], [55, 11, 0]),
            ("unique", "tip", ["tip", "peer"], [11, -7, 0], [37, -7, 0]),
        ):
            with self.subTest(label=label):
                row = rows[label]
                self.assertEqual(row["rawNames"], raw_names)
                self.assertTrue(row["missingWorldsRejected"])
                self.assertEqual(row["cold"][12:15], cold)
                self.assertEqual(row["frames"][0][socket], row["cold"])
                self.assertEqual(row["frames"][1][socket][12:15], live)
                self.assertEqual(row["frames"][0]["peer"][12:15], [1, -8, 0])
                self.assertEqual(row["frames"][1]["peer"][12:15], [27, -8, 0])
                self.assertEqual(set(row["frames"][1]), {socket, "peer"})
                self.assertEqual(row["points"], rows["unique"]["points"])
        self.assertEqual(rows["unique"]["points"][0][0], [-10, -20])
        self.assertEqual(rows["unique"]["points"][1][0], [16, -20])

    def test_shared_puppet_demand_preserves_first_source_and_distinct_layer_poses(self) -> None:
        row = self.result["shared-demand"]
        self.assertTrue(row["emptyWithoutResourceWork"], row)
        self.assertEqual(row["keys"], ["case-demand.mdl"], row)
        self.assertEqual(row["physicalSpelling"], "case-demand.mdl", row)
        self.assertEqual(row["poseIDs"], [41, 42, 43], row)
        self.assertEqual(row["first"]["animationIDs"], [101], row)
        self.assertEqual(row["alias"]["animationIDs"], [202], row)
        self.assertEqual(row["repeat"]["animationIDs"], [101], row)
        self.assertEqual(row["default"]["animationIDs"], [], row)

    def test_shared_mesh_merges_real_authored_demand_in_both_source_orders(self) -> None:
        for key in ("plain-first", "animated-first", "renamed"):
            row = self.result["resource-orders"][key]
            self.assertEqual(row["assetCount"], 1, row)
            self.assertEqual(row["source"]["animationIDs"], [101], row)
            self.assertEqual(row["source"]["sampledRootX"], 30, row)
            self.assertEqual(row["source"]["kind"], "animation", row)
            self.assertEqual(row["source"]["fallback"], "", row)
            self.assertEqual(row["default"]["animationIDs"], [], row)
            self.assertEqual(row["default"]["neutralRootX"], 20, row)

    def test_counted_loop_closes_at_source_duration_and_keeps_mesh_on_bad_animation(self):
        self.assertEqual(self.result["counted"], {"root": [4, 30, 4], "duration": 2,
                                                "attachments": 1, "parts": [6]})
        self.assertEqual(self.result["short-loop"]["kind"], "bind")
        self.assertEqual(self.result["wrong-version"]["kind"], "bind")
        self.assertEqual(self.result["bad-parts"]["kind"], "unavailable")

    def test_optional_hidden_preparation_keeps_slots_without_enabling_pose(self) -> None:
        for key, default_kind, root_x in (("optional-hidden", "reference", 20),
                                         ("optional-hidden-bind", "bind", 4)):
            row = self.result[key]
            with self.subTest(default=default_kind):
                for active in ("activeWithBadOptional", "auxiliaryWithActive"):
                    self.assertEqual(row[active]["kind"], "animation", row)
                    self.assertEqual(row[active]["animationIDs"], [101], row)
                    self.assertEqual(row[active]["sampledRootX"], 30, row)
                self.assertEqual(row["badRequired"]["kind"], "bind", row)
                self.assertIn("bone counts", row["badRequired"]["fallback"], row)
                self.assertEqual(row["badOnly"]["points"], row["defaultPoints"], row)
                self.assertEqual(row["badOnly"]["coverage"], row["defaultCoverage"], row)
                self.assertEqual(row["badOnly"]["kind"], default_kind, row)
                self.assertIn("no prepared layer", row["badOnly"]["fallback"], row)
                self.assertEqual(row["animationIDs"], [101, 101, 203], row)
                self.assertEqual(row["slotIDs"], [7, 8, 9], row)
                self.assertEqual(row["slotIndices"], [1, 2, 3], row)
                self.assertEqual(row["visible"], [False, False, False], row)
                self.assertEqual(row["currentFrames"], [0.5, 0, 0], row)
                self.assertTrue(row["nilSamples"], row)
                self.assertEqual(row["neutralRootX"], root_x, row)
                self.assertEqual(row["points"], row["defaultPoints"], row)
                self.assertEqual(row["coverage"], row["defaultCoverage"], row)
                self.assertEqual(row["coverage"], [1, 1, 1], row)
                self.assertEqual(row["default"]["kind"], default_kind, row)
                self.assertEqual(row["default"]["animationIDs"], [], row)

    def test_resource_reads_select_authored_vfs_and_keep_selected_failures(self) -> None:
        for name, passed in self.result["resource-read-checks"].items():
            with self.subTest(name=name):
                self.assertTrue(passed)

    def test_post_bounds_slot_preserves_motion_and_reference_root_keeps_bind(self) -> None:
        for key, offset in (("local-additive", 0), ("local-additive-renamed", 7000)):
            with self.subTest(resource=key):
                row = self.result[key]["partial"]
                self.assertEqual(row["kind"], "animation", row)
                self.assertEqual(row["animationIDs"], [101 + offset, 202 + offset, 204 + offset, 303 + offset], row)
                self.assertEqual(row["slotIDs"], [81, 912, 923, 84], row)
                self.assertEqual(row["slotIndices"], [0, 1, 2, 3], row)
                self.assertEqual(row["preparedIDs"], row["animationIDs"], row)
                self.assertEqual(row["rootXs"], [4, 12.5, 29.5], row)
                self.assertEqual(row["lastPoints"], [[15.5, -20], [35.5, -20], [25.5, 20]], row)
                self.assertEqual(self.result[key]["healthyOnly"]["rootXs"], [4, 11.25, 25.75], row)
                self.assertIn("post-bounds scalar channel unavailable", row["fallback"], row)
                only, opaque = (self.result[key][case] for case in ("scalarOnly", "opaqueScalar"))
                self.assertEqual(only["sampledRootX"], 9, only)
                self.assertEqual(opaque["sampledRootX"], 30, opaque)
                reference = self.result[key]["opaqueReference"]
                self.assertEqual(reference["sampledRootX"], 7, reference)

    def test_absent_required_clip_keeps_bind(self) -> None:
        for key in ("local-additive", "local-additive-renamed"):
            with self.subTest(resource=key):
                row = self.result[key]["missingID"]
                self.assertEqual(row["kind"], "bind", row)
                self.assertEqual(row["animationIDs"], [], row)
            self.assertEqual(self.result[key]["default"],
                             {"kind": "bind", "fallback": "", "animationIDs": []})

    def test_hidden_slots_keep_metadata_and_do_not_move_the_frozen_pose(self) -> None:
        for key, offset in (("local-additive", 0), ("local-additive-renamed", 7000)):
            row = self.result[key]["hidden"]
            self.assertEqual(row["animationIDs"], [101 + offset, 204 + offset, 303 + offset], row)
            self.assertEqual(row["slotIndices"], [0, 1, 2], row)
            self.assertEqual(row["slotIDs"], [81, 923, 84], row)
            self.assertEqual(row["visible"], [True, False, False], row)
            self.assertEqual(row["currentFrames"], [0.75, 0, 0], row)
            self.assertEqual(row["rootXs"], [4, 10.5, 23.5], row)

    def test_pre_bounds_curves_keep_the_first_opaque_bone_pose_and_additive_order(self) -> None:
        rows = self.result["layered-curves"]
        ordinary, skeletal, reversed_additives = (rows[k] for k in ("ordinary", "skeletal", "reversed"))
        self.assertEqual(ordinary["fallback"], "")
        self.assertIn("skeletal playback only", skeletal["fallback"])
        self.assertEqual(skeletal["animationIDs"], [510, 520, 530, 540])
        self.assertEqual(skeletal["slots"], [0, 1, 2, 3])
        self.assertEqual(skeletal["rootXs"], [8, 9.75, 13.25])
        self.assertEqual(skeletal["matrices"], ordinary["matrices"])
        self.assertEqual(skeletal["points"], ordinary["points"])
        self.assertEqual(reversed_additives["rootXs"], skeletal["rootXs"])
        self.assertNotEqual(reversed_additives["matrices"], skeletal["matrices"])
        self.assertNotEqual(reversed_additives["points"], skeletal["points"])

    def test_legacy_controls_follow_roles_and_preserve_independent_assembly(self) -> None:
        rows = self.result["legacy-controls"]
        for name, goal_track, goal, guide, bone_root in (
            ("bind", 1, [5, 5, 0], [2, 9], [1, 2, 0]),
            ("assembled", 1, [16, 8, 0], [13, 12], [12, 5, 0]),
            ("reordered", 0, [16, 8, 0], [13, 12], [12, 5, 0]),
        ):
            with self.subTest(name=name):
                row = rows[name]
                self.assertTrue(row["available"])
                self.assertTrue(row["hasTracks"])
                self.assertEqual(row["parents"], [-1, 0, 1])
                self.assertEqual(row["local"][12:15], bone_root)
                self.assertEqual(row["chain"], [0, 1, 2])
                self.assertEqual(row["goalTrack"], goal_track)
                self.assertEqual(row["referenceGoal"], goal)
                self.assertEqual(row["referenceGuide"], guide)
                self.assertEqual(row["singleIDs"], [])
                self.assertEqual(row["preparedIDs"], [610, 620])
                self.assertEqual([clip["id"] for clip in row["clips"]], [610, 620])
                for clip, root_end in zip(row["clips"], (2, 3), strict=True):
                    self.assertEqual(clip["controls"], "planar")
                    self.assertEqual(clip["ordinaryTrackSamples"], [2, 2, 2])
                    self.assertEqual(clip["rootX"], [1, root_end])
                    self.assertEqual(clip["goals"],
                                     [[goal[0], goal[1], 0.125], [goal[0] - 1, goal[1] + 1, 0.375]])
                    self.assertEqual(clip["guides"], [guide, [guide[0] + 2, guide[1] - 1]])
        self.assertEqual(rows["reordered"]["clips"], rows["assembled"]["clips"])
        self.assertEqual(rows["reordered"]["names"], ["pivot-renamed", "elbow-renamed", "tip-renamed"])
        self.assertEqual(rows["reordered"]["geometry"], rows["assembled"]["geometry"])

    def test_legacy_constraints_keep_the_query_anchor_and_skin_the_weighted_pose(self) -> None:
        geometry = self.result["legacy-controls"]["bind"]["geometry"]
        active = geometry["active"]
        self.assertEqual(active["queryIndex"], 0)
        self.assertEqual(active["queryLocal"], [2, 2, 1, 0])
        root, joint, tip = active["world"]
        self.assertEqual(root, [2, 2])
        self.assertAlmostEqual(math.dist(root, joint), 4, places=5)
        self.assertAlmostEqual(math.dist(joint, tip), 3, places=5)
        self.assertAlmostEqual(tip[0], 4.25, places=5)
        self.assertAlmostEqual(tip[1], 5.75, places=5)
        self.assertGreater((tip[0] - root[0]) * (joint[1] - root[1])
                           - (tip[1] - root[1]) * (joint[0] - root[0]), 0)
        self.assertAlmostEqual(math.atan2(*active["tipRight"][::-1]), 0.28125, places=5)
        self.assertNotEqual(active["rootRight"], [1, 0])
        self.assertGreater(math.dist(active["points"][0], geometry["inactive"]["points"][0]), 1)
        inactive = geometry["inactive"]
        self.assertIsNone(inactive["queryIndex"])
        self.assertIsNone(inactive["queryLocal"])
        self.assertEqual(inactive["world"], [[1, 2], [5, 2], [5, 5]])
        self.assertEqual(inactive["points"], [[-10, -20], [10, -20], [0, 20]])

    def test_legacy_control_framing_and_local_unsupported_values_have_distinct_results(self) -> None:
        rows = self.result["legacy-controls"]
        truncated = rows["truncated"]
        self.assertTrue(truncated["available"])
        self.assertEqual(truncated["chain"], [0, 1, 2])
        self.assertIn("invalid verified auxiliary track", truncated["error"])
        self.assertIn("610", truncated["error"])
        self.assertEqual(truncated["pose"]["kind"], "reference")
        self.assertEqual(truncated["pose"]["localTranslations"],
                         [[12, 5, 0], [4, 0, 0], [0, 3, 0]])
        nonplanar = rows["nonplanar"]
        self.assertEqual(nonplanar["clips"][1], rows["assembled"]["clips"][1])
        self.assertEqual(nonplanar["clips"][0], {
            "id": 610, "controls": "unconsumed", "ordinaryTrackSamples": [2, 2, 2], "rootX": [1, 2]})
        self.assertEqual(nonplanar["preparedIDs"], [610, 620])
        self.assertEqual(nonplanar["singleIDs"], [])
        for name in ("unmapped", "unmapped-bind"):
            row = rows[name]
            self.assertTrue(row["hasTracks"])
            self.assertNotIn("chain", row)
            self.assertEqual([clip["controls"] for clip in row["clips"]], ["unconsumed", "unconsumed"])
            self.assertEqual([clip["rootX"] for clip in row["clips"]], [[1, 2], [1, 3]])
            self.assertEqual(row["singleIDs"], [])
        assembled, bind = rows["unmapped"], rows["unmapped-bind"]
        self.assertEqual(assembled["preparedIDs"], [])
        self.assertEqual(assembled["pose"]["kind"], "reference")
        self.assertEqual(assembled["pose"]["animationIDs"], [])
        self.assertEqual(assembled["pose"]["localTranslations"],
                         [[12, 5, 0], [4, 0, 0], [0, 3, 0]])
        self.assertEqual(assembled["pose"]["points"], [[1, -17], [21, -17], [11, 23]])
        self.assertEqual(bind["preparedIDs"], [610, 620])
        self.assertEqual(bind["pose"]["kind"], "animation")
        self.assertEqual(bind["pose"]["animationIDs"], [620])
        self.assertEqual(bind["pose"]["sampledRootX"], 3)

    def test_empty_legacy_control_tables_keep_the_existing_version_trailers(self) -> None:
        for version in (4, 5):
            row = self.result["legacy-controls"][f"empty-mdla{version}"]
            with self.subTest(version=version):
                self.assertFalse(row["hasTracks"])
                self.assertNotIn("chain", row)
                self.assertEqual([clip["id"] for clip in row["clips"]], [610, 620])
                self.assertEqual([clip["controls"] for clip in row["clips"]], ["absent", "absent"])
                self.assertEqual(row["preparedIDs"], [610, 620])
                self.assertEqual(row["singleIDs"], [610])

    def test_default_pose_keeps_reference_and_does_not_inherit_script_or_animation(self) -> None:
        row = self.result["default-reference"]
        self.assertEqual(row["kind"], "reference", row)
        self.assertEqual(row["animationIDs"], [], row)
        self.assertEqual(row["neutralRootX"], 20, row)
        self.assertEqual(row["fallback"], "", row)
        plain = self.result["default-bind"]
        self.assertEqual(plain["kind"], "bind", plain)
        self.assertEqual(plain["fallback"], "", plain)

    def test_exact_bind_bones_preserve_shear_and_small_determinant(self) -> None:
        for name, expected in self.bind_inputs.items():
            row = self.result["exact-bind"][name]
            exact = list(struct.unpack("<16f", struct.pack("<16f", *expected)))
            self.assertTrue(row["available"], row)
            self.assertEqual(row["local"][:16], exact, row)
            self.assertEqual(row["local"][16:], matrix(2), row)
            self.assertEqual(row["world"][:16], exact, row)
            self.assertEqual(row["pose"]["kind"], "bind", row)
        self.assertFalse(self.result["bad-reference"]["bonesAvailable"])
        self.assertIn("reference", self.result["bad-reference"]["pose"]["fallback"])

    def test_external_controller_drives_plain_rig_without_animating_default_clones(self) -> None:
        self.assertEqual(self.result["external-controller"]["kind"], "script")
        self.assertEqual(self.result["no-controller"]["kind"], "bind")
        self.assertEqual(self.result["clone-without-controller"]["kind"], "bind")

    def test_prepared_asset_and_bones_survive_removing_the_input_file(self) -> None:
        row = self.result["reuse"]
        self.assertFalse(row["fileExists"], row)
        prepared_bones = row["beforeBones"]
        self.assertTrue(prepared_bones["available"], row)
        self.assertEqual(prepared_bones["names"], ["root", "child"], row)
        self.assertEqual(prepared_bones["parents"], [-1, 0], row)
        self.assertEqual(prepared_bones["local"][12:15], [20, 30, 0], row)
        self.assertEqual(prepared_bones["local"][28:31], [7, 9, 0], row)
        self.assertEqual(prepared_bones["world"][28:31], [27, 39, 0], row)
        self.assertEqual(row["beforeBones"], row["afterBones"], row)
        self.assertEqual(row["source"]["animationIDs"], [101], row)
        self.assertEqual(row["source"]["sampledRootX"], 30, row)
        self.assertEqual(row["default"]["neutralRootX"], 20, row)

    def test_missing_read_and_parse_failures_preserve_distinct_fallbacks(self) -> None:
        rows = self.result["failures"]
        self.assertTrue(rows["missing"]["allowsTexture"], rows)
        for key, text in (("read", "mesh read failed"), ("parse", "mesh rejected"),
                          ("path", "mesh path rejected")):
            self.assertFalse(rows[key]["allowsTexture"], rows[key])
            self.assertIn(text, rows[key]["message"], rows[key])
        for key, text in (("rig", "animation rig rejected"), ("animation", "animation data rejected"),
                          ("absent-animation", "MDLA is absent"),
                          ("selector", "animation id 909 is absent"),
                          ("unsupported-selector", "outside the bounded playback profile"),
                          ("no-reference-script", "animation data rejected")):
            self.assertEqual(rows[key]["kind"], "bind", rows[key])
            self.assertIn(text, rows[key]["fallback"], rows[key])
        self.assertEqual(rows["zero-rate"]["kind"], "animation", rows["zero-rate"])
        self.assertEqual(rows["zero-rate"]["animationIDs"], [101])
        self.assertEqual(rows["zero-rate"]["fallback"], "")

    def test_failed_animation_requests_keep_independent_reference_and_original_diagnostic(self) -> None:
        rows = self.result["reference-fallbacks"]
        original_failures = {"bad": "animation", "absent": "absent-animation",
            "unknown": "selector",
            "unsupported": "unsupported-selector"}
        for key, text in (("bad", "animation data rejected"),
                          ("absent", "MDLA is absent"),
                          ("unknown", "animation id 909 is absent"),
                          ("unsupported", "outside the bounded playback profile")):
            row = rows[key]
            pose = row["pose"]
            self.assertEqual(pose["kind"], "reference", row)
            self.assertEqual(pose["animationIDs"], [], row)
            self.assertIn(text, pose["fallback"], row)
            self.assertEqual(pose["fallback"],
                self.result["failures"][original_failures[key]]["fallback"], row)
            self.assertEqual(pose["points"], [[6, 10], [26, 10], [16, 50]], row)
            self.assertEqual(pose["localTranslations"], [[20, 30, 0], [7, 9, 0]], row)
            self.assertEqual(pose["worldTranslations"], [[20, 30, 0], [27, 39, 0]], row)
            self.assertEqual(row["bones"]["local"][12:15], [20, 30, 0], row)
            self.assertEqual(row["bones"]["world"][28:31], [27, 39, 0], row)
            # A default configuration uses this asset's independent reference,
            # without inheriting the source request, script or failure reason.
            self.assertEqual(row["default"]["kind"], "reference", row)
            self.assertEqual(row["default"]["animationIDs"], [], row)
            self.assertEqual(row["default"]["fallback"], "", row)
            self.assertEqual(row["default"]["points"], pose["points"], row)

    def test_reference_fallback_tracks_resource_names_and_remapped_bone_indices(self) -> None:
        rows = self.result["reference-fallbacks"]
        renamed = rows["renamed"]
        self.assertEqual(renamed["pose"]["kind"], "reference", renamed)
        self.assertIn("animation data rejected", renamed["pose"]["fallback"], renamed)
        self.assertEqual(renamed["bones"]["names"], ["pivot-renamed", "tip-renamed"], renamed)
        self.assertEqual(renamed["pose"]["points"], [[76, 40], [96, 40], [86, 80]], renamed)
        self.assertEqual(renamed["pose"]["worldTranslations"], [[90, 60, 0], [93, 68, 0]], renamed)
        ordinary, reordered = rows["independent"], rows["reordered"]
        for row in (ordinary, reordered):
            self.assertEqual(row["pose"]["kind"], "reference", row)
            self.assertEqual(row["pose"]["animationIDs"], [], row)
            self.assertIn("animation data rejected", row["pose"]["fallback"], row)
            self.assertEqual(row["bones"]["parents"], [-1, -1], row)
        self.assertEqual(reordered["bones"]["names"], ["free-equivalent", "anchor-equivalent"], reordered)
        self.assertEqual(ordinary["pose"]["localTranslations"], [[20, 30, 0], [7, 9, 0]], ordinary)
        self.assertEqual(reordered["pose"]["localTranslations"], [[7, 9, 0], [20, 30, 0]], reordered)
        self.assertEqual(ordinary["pose"]["points"], [[6, 10], [26, 10], [16, 50]], ordinary)
        self.assertEqual(ordinary["pose"]["points"], reordered["pose"]["points"], rows)

    def test_reference_and_selected_animation_safety_failures_keep_bind(self) -> None:
        rows = self.result["reference-safety"]
        for key, text in (("rig", "animation rig rejected"),
                          ("reference", "animation data rejected"),
                          ("selected-evaluator", "animation geometry rejected")):
            row = rows[key]
            self.assertEqual(row["pose"]["kind"], "bind", row)
            self.assertEqual(row["pose"]["animationIDs"], [], row)
            self.assertIn(text, row["pose"]["fallback"], row)
        # An invalid cached reference cannot turn an MDLA rejection into a
        # second evaluation attempt. The ordinary empty-reference rejection
        # remains covered by bad-reference above.
        self.assertNotIn("script pose rejected", rows["reference"]["pose"]["fallback"], rows)
        self.assertFalse(rows["rig"]["bones"]["available"], rows)
        self.assertFalse(rows["reference"]["bones"]["available"], rows)
        self.assertFalse(rows["selected-evaluator"]["bones"]["available"], rows)

    def test_static_uv20_prepares_bind_without_bones_or_animation_and_survives_input_removal(self) -> None:
        row = self.result["static-uv20"]
        self.assertEqual((row["kind"], row["stride"]), ("ready", 20), row)
        self.assertEqual(row["vertices"], [[-10, -20, 0, 0.25, 0.75],
            [10, -20, 0, 0.5, 0.75], [0, 20, 0, 0.375, 0.25]], row)
        self.assertEqual(row["indices"], [0, 1, 2, 2, 1, 0], row)
        self.assertFalse(row["bonesAvailable"], row)
        self.assertTrue(row["animationSetAbsent"], row)
        self.assertFalse(row["fileExists"], row)
        expected = {"kind": "bind", "fallback": "", "animationIDs": []}
        self.assertEqual(row["before"], expected, row)
        self.assertEqual(row["after"], expected, row)

    def test_resource_map_keeps_pose_attached_to_its_mesh_and_layer(self) -> None:
        row = self.result["identity"]
        self.assertEqual(row["first"]["neutralRootX"], 20, row)
        self.assertEqual(row["second"]["neutralRootX"], 90, row)
        self.assertEqual(row["default-first"]["neutralRootX"], 20, row)
        self.assertEqual(row["default-second"]["neutralRootX"], 90, row)
        self.assertFalse(row["missingLayerPresent"], row)
        self.assertFalse(row["missingMeshPresent"], row)

    def test_zero_authored_single_is_cold_ready_after_source_removal_and_keeps_default_empty(self) -> None:
        row = self.result["cold-single"]
        self.assertEqual((row["assetCount"], row["loopAssetCount"]), (1, 1), row)
        self.assertFalse(row["fileExists"], row)
        self.assertEqual(row["availableSingleIDs"], [739], row)
        self.assertFalse(row["unrequestedLoopPrepared"], row)
        self.assertFalse(row["unrequestedScalarSinglePrepared"], row)
        self.assertFalse(row["unrequestedSkeletalSinglePrepared"], row)
        self.assertTrue(row["requiredLoopPrepared"], row)
        self.assertEqual(row["metadata"], {"id": 739, "name": "Owned actual Single",
                                         "fps": 2, "frameCount": 2}, row)
        for key in ("cold", "default", "loopDefault"):
            self.assertEqual(row[key]["animationIDs"], [], row)
            self.assertEqual(row[key]["neutralRootX"], 4, row)
        self.assertEqual(row["selected"]["animationIDs"], [739], row)
        self.assertEqual(row["selected"]["sampledRootX"], 17, row)
        self.assertEqual(row["selected"]["points"], [[3, -20], [23, -20], [13, 20]], row)
        self.assertEqual(row["afterRemoval"], row["selected"], row)
        self.assertEqual(row["loopSource"]["animationIDs"], [909], row)

    def test_prepared_mesh_shares_single_order_and_registration_across_poses(self) -> None:
        row = self.result["cold-shared-singles"]
        self.assertEqual(row["assetCount"], 1, row)
        self.assertEqual(row["poses"], [[708, 702]] * 3, row)
        self.assertEqual(row["registeredIDs"], [[708, 702]] * 2, row)
        self.assertEqual(row["registeredNames"], ["Shared exact 名称"] * 2, row)
        self.assertFalse(row["ambiguousNameAccepted"], row)
        self.assertFalse(row["fileExists"], row)

    def test_skeletal_single_is_prepared_for_an_authored_slot_but_unavailable_for_creation(self) -> None:
        row = self.result["cold-single"]["skeletalSingle"]
        self.assertEqual(row["kind"], "animation", row)
        self.assertEqual(row["animationIDs"], [741], row)
        self.assertEqual(row["sampledRootX"], 17, row)
        self.assertEqual(row["points"], [[3, -20], [23, -20], [13, 20]], row)
        self.assertIn("skeletal playback only", row["fallback"], row)
        self.assertEqual(row["availableSingleIDs"], [739], row)
        self.assertFalse(row["runtimeCreationMetadata"], row)
        scalar = self.result["cold-single"]["scalarSingle"]
        self.assertEqual(scalar["animationIDs"], [740], scalar)
        self.assertEqual(scalar["sampledRootX"], 17, scalar)
        self.assertEqual(scalar["points"], row["points"], scalar)
        self.assertIn("post-bounds scalar channel unavailable", scalar["fallback"], scalar)


if __name__ == "__main__":
    unittest.main()
