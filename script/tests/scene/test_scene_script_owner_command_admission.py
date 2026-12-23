"""Run typed SceneScript owner admission against real playback state machines."""
from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
FIXTURE = ROOT / "script/tests/fixtures/scene/script/SceneScriptOwnerCommandAdmissionCases.swift"
VALIDATION = SCENE / "Systems/Script/SceneScriptOwnerEffectsRuntimeValidation.swift"
SWIFT_SOURCES = tuple(SCENE / path for path in (
    "Format/SceneJSONValue.swift",
    "Format/SceneMdlPuppetAnimation.swift",
    "Format/ScenePuppetAnimationLayer.swift",
    "Format/SceneTimelineAnimation.swift",
    "Systems/Animation/SceneTextureAnimationControl.swift",
    "Systems/Animation/SceneTextureAnimationPlaybackRuntime.swift",
    "Systems/Properties/SceneDynamicSnapshot.swift",
    "Systems/Properties/ScenePuppetAnimationPropertyTarget.swift",
    "Systems/Puppet/ScenePuppetAnimationControl.swift",
    "Systems/Puppet/ScenePuppetAnimationPlaybackRuntime.swift",
    "Systems/Puppet/ScenePuppetAnimationEvaluator+FrameSampling.swift",
    "Systems/Timeline/SceneTimelineEvaluator.swift",
    "Systems/Timeline/SceneTimelinePlaybackRuntime.swift",
    "Systems/Timeline/SceneTimelineRuntime.swift",
))
DECLARATIONS = {
    "Runtime/Frame/SceneFrameContext.swift": (
        "nonisolated struct SceneFrameTiming:",
        "nonisolated struct SceneScriptMaterialFunctionMutation:",
    ),
    "Systems/Script/SceneScriptLayerHandleBridge.swift": (
        "nonisolated struct SceneScriptOwnerEffects:",
        "nonisolated struct SceneScriptMediaPlaybackCommand:",
        "nonisolated struct SceneScriptPuppetBoneMutation:",
        "nonisolated struct SceneScriptParticlePlaybackCommand:",
    ),
    "Systems/Script/SceneScriptLayerRuntimeDescriptorBridge.swift": (
        "nonisolated struct SceneScriptCameraCommand:",
    ),
    "Systems/Timeline/SceneTimelineTargetCompiler.swift": (
        "nonisolated struct SceneTimelineBinding:",
        "nonisolated struct SceneTimelineProgram:",
        "nonisolated struct SceneTimelineAnimationEventOccurrence:",
    ),
}
# The carrier does not construct an Apple pipeline or a VM. Admission uses the
# exact owner DTO, typed playbacks and real sample evaluator; the media
# registries stay nil, and placeholders for unrelated owner fields stay empty.
PLATFORM_LEAVES = """
enum SceneScriptLayerMutation: Equatable, Sendable {}
enum SceneParticlePlaybackAction: Equatable, Sendable {}
final class SceneVideoTextureSourceRegistry {
    func validate(_ commands: [SceneScriptMediaPlaybackCommand],
                  createdConsumers: [Int: String], timing: SceneFrameTiming) -> Result<Void, Never> {
        preconditionFailure("AVFoundation must stay unavailable in this fixture")
    }
}
final class SceneSoundPlaybackRegistry {
    func validate(_ commands: [SceneScriptMediaPlaybackCommand]) -> Result<Void, Never> {
        preconditionFailure("AVFoundation must stay unavailable in this fixture")
    }
}
struct SceneSpriteAnimation {
    var frameDurations: [Float] { [0.2, 0.3] }
    var frameEndTimes: [Float] { [0.2, 0.5] }
    var duration: Float { 0.5 }
    __SAMPLE_SPRITE__
}
nonisolated struct ScenePuppetAnimationEvaluator {
    __PUPPET_SAMPLE__
}
"""

def production_carriers() -> str:
    pieces = ["import Foundation"]
    for path, declarations in DECLARATIONS.items():
        source = (SCENE / path).read_text(encoding="utf-8")
        pieces.extend(swift_declaration(source, declaration) for declaration in declarations)
    evaluator = (SCENE / "Systems/Puppet/ScenePuppetAnimationEvaluator.swift").read_text()
    sprites = (SCENE / "Systems/Animation/SceneSpriteAnimation.swift").read_text()
    selection = (SCENE / "Systems/Puppet/ScenePuppetAnimationSelection.swift").read_text()
    pieces.append(swift_declaration(selection, "nonisolated struct ScenePuppetAnimationSelection"))
    pieces.append(PLATFORM_LEAVES.replace(
        "__PUPPET_SAMPLE__", swift_declaration(evaluator, "nonisolated struct FrameSample:")
    ).replace(
        "__SAMPLE_SPRITE__", swift_declaration(sprites, "static func frameIndex(atNormalizedTime")
    ))
    return "\n\n".join(pieces)


def compile_harness(directory: Path, compiler: str, mode: str, *, validation: Path = VALIDATION,
                    harness: Path = FIXTURE, generated: str | None = None) -> Path:
    source, binary = directory / "Carriers.swift", directory / "command-admission"
    source.write_text(production_carriers() if generated is None else generated, encoding="utf-8")
    command = [compiler, mode, *(["-whole-module-optimization"] if mode == "-O" else []),
               "-module-cache-path", str(directory / "modules"),
               *map(str, (*SWIFT_SOURCES, validation, source, harness)), "-o", str(binary)]
    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=160)
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)
    return binary


class SceneScriptOwnerCommandAdmissionTests(unittest.TestCase):
    def test_owner_failures_and_exact_budgets_are_ordered_without_committing_playback(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        with tempfile.TemporaryDirectory(prefix="mwx-owner-command-admission-") as directory:
            binary = compile_harness(Path(directory), compiler, "-Onone")
            result = subprocess.run([binary], check=True, capture_output=True, text=True, timeout=25)
        observations = json.loads(result.stdout)
        self.assertEqual(len(observations), 7, observations)
        self.assertTrue(all(observations.values()), observations)
