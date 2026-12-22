#!/usr/bin/env python3
"""Timeline target 编译门。

确认作者 Timeline 被编译成正确的 `SceneDynamicTarget` + 值类型 + 作者基值，
并对未定标的形态 fail closed。

target 口径与 `SceneUserPropertyBindings` 一致：`effectIndex` 是 `objects[].effects[]`
的数组下标，`passIndex` 取 pass 自身的 `passIndex`，constant 名原样不小写化。
"""

from __future__ import annotations

import copy
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from . import test_scene_particle_simulator as particle_simulator
from script.tests.support.scene_initial_video_resource_readiness_fixture import declaration
from script.tests.fixtures.scene.script.scene_timeline_combined_cases import accepted_combined_scenes, combined_scene, linked_effect_constants, rejected_combined_scenes
from script.tests.fixtures.scene.script.scene_timeline_layer_color_cases import assert_layer_color_result, layer_color_cases

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SWIFT_SOURCES = [
    SOURCE_ROOT / "Runtime/Frame/SceneMaterialRenderState.swift",
    SOURCE_ROOT / "Compilation/Material/SceneMaterialRenderState+Compilation.swift",
    SOURCE_ROOT / "Compilation/ShaderContract/SceneBuiltinShaderIdentity.swift",
    SOURCE_ROOT / "Resources/Assets/SceneModelResourceIdentity.swift",
    SOURCE_ROOT / "Systems/Properties/ScenePuppetAnimationPropertyTarget.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserProperty.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserPropertyBindings.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserPropertyResolver.swift",
    SOURCE_ROOT / "Systems/Properties/SceneDefault2DCameraInputProfile.swift",
    REPOSITORY_ROOT / "script/tests/fixtures/scene/model/SceneStaticModelMaterialBindingUnavailableStub.swift",
    SOURCE_ROOT / "Runtime/Frame/SceneStaticModelMaterialBindings.swift",
    Path(__file__).resolve().parents[3] / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift",
    SOURCE_ROOT / "Diagnostics/ScenePerformanceCounterHub.swift",
    SOURCE_ROOT / "Rendering/Composition/SceneBloomPostProcess.swift",
    SOURCE_ROOT / "Format/SceneCompatibilityContext.swift",
    SOURCE_ROOT / "Format/SceneDocument.swift",
    SOURCE_ROOT / "Format/SceneDocument+General.swift",
    SOURCE_ROOT / "Format/SceneDocument+ShaderValue.swift",
    SOURCE_ROOT / "Format/SceneDocument+Timeline.swift",
    SOURCE_ROOT / "Format/SceneDocumentObject.swift",
    SOURCE_ROOT / "Format/SceneObjectDependency.swift",
    SOURCE_ROOT / "Format/SceneDirectionalLightDefinition.swift",
    SOURCE_ROOT / "Format/ScenePointLightDefinition.swift",
    SOURCE_ROOT / "Format/SceneTubeLightDefinition.swift",
    SOURCE_ROOT / "Format/SceneSpotLightDefinition.swift",
    SOURCE_ROOT / "Format/SceneTimelineAnimation.swift",
    SOURCE_ROOT / "Format/SceneAuthoredNumericInput.swift",
    SOURCE_ROOT / "Format/SceneDocument+NumericParsing.swift",
    SOURCE_ROOT / "Format/ScenePuppetAnimationLayer.swift",
    SOURCE_ROOT / "Format/SceneJSONValue.swift",
    SOURCE_ROOT / "Format/SceneScriptBindingDefinition.swift",
    SOURCE_ROOT / "Systems/Properties/SceneScriptDynamicProviderHostContract.swift",
    SOURCE_ROOT / "Format/SceneScriptSourceEvidence.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneEffectDefinition.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneEffectTextureInput.swift",
    SOURCE_ROOT / "Compilation/Material/SceneRenderTargetVocabulary.swift",
    SOURCE_ROOT / "Resources/Textures/SceneNamedTextureReference.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneUtilityLayer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor+Layer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor+AuthoredAssets.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Text/SceneTextDescriptor.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneDynamicSnapshot.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineEvaluator.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineTargetCompiler.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineTargetCompiler+Camera.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineRuntime.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneEvaluationTransaction.swift",
    SOURCE_ROOT / "Systems/Script/SceneScriptParticleProjection.swift",
    *particle_simulator.SWIFT_SOURCES,
    SOURCE_ROOT / "Systems/Particles/SceneParticleInstanceOverride+Dynamic.swift",
    SOURCE_ROOT / "Systems/Properties/SceneDynamicLayerValues.swift",
]


def keyframe(frame, value):
    return {
        "back": {"enabled": True, "x": -1, "y": 0},
        "frame": frame,
        "front": {"enabled": True, "x": 1, "y": 0},
        "lockangle": True,
        "locklength": True,
        "value": value,
    }


def animation(lanes, mode="loop", fps=30, length=60, **extra):
    body = {f"c{i}": lane for i, lane in enumerate(lanes)}
    options = {"fps": fps, "length": length, "mode": mode}
    options.update(extra.pop("options", {}))
    body["options"] = options
    body.update(extra)
    return body


SCENE_FIXTURE = {
    "version": 3,
    "general": {"orthogonalprojection": {"width": 1280, "height": 720}},
    "objects": [
        {
            "id": 10,
            "name": "Layer alpha",
            "image": "models/user/a.json",
            "size": "100 100",
            "alpha": {
                "value": 0.25,
                "animation": animation([[keyframe(0, 0), keyframe(60, 1)]]),
            },
        },
        {
            "id": 20,
            "name": "Layer angles",
            "image": "models/user/b.json",
            "size": "100 100",
            "angles": {
                "value": "0.5 1.5 2.5",
                "animation": animation(
                    [
                        [keyframe(0, 0), keyframe(60, 1)],
                        [keyframe(0, 0), keyframe(60, 2)],
                        [keyframe(0, 0), keyframe(60, 3)],
                    ],
                    mode="mirror",
                ),
            },
        },
        {
            "id": 30,
            "name": "Effect constant",
            "image": "models/user/c.json",
            "size": "100 100",
            "effects": [
                {"file": "effects/noop/effect.json", "passes": [{}]},
                {
                    "file": "effects/pulse/effect.json",
                    "passes": [
                        {},
                        {
                            "constantshadervalues": {
                                "multiply": {
                                    "value": 0.75,
                                    "animation": animation(
                                        [[keyframe(0, 1), keyframe(15, 0)]],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "neutralVector": {
                                    "value": "0.2 0.4 0.6",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.2), keyframe(15, 0.8)],
                                            [keyframe(0, 0.4), keyframe(15, 0.1)],
                                            [keyframe(0, 0.6), keyframe(15, 0.3)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "neutralVector2": {
                                    "value": "0.25 0.75",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.25), keyframe(15, 0.5)],
                                            [keyframe(0, 0.75), keyframe(15, 0.125)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "neutralVector4": {
                                    "value": "0.1 0.2 0.3 0.4",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.1), keyframe(15, 0.4)],
                                            [keyframe(0, 0.2), keyframe(15, 0.3)],
                                            [keyframe(0, 0.3), keyframe(15, 0.2)],
                                            [keyframe(0, 0.4), keyframe(15, 0.1)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "mismatchedVector": {
                                    "value": "0.1 0.2 0.3",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.1), keyframe(15, 0.2)],
                                            [keyframe(0, 0.2), keyframe(15, 0.3)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "malformedVector": {
                                    "value": "0.1 nope 0.3",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.1), keyframe(15, 0.2)],
                                            [keyframe(0, 0.3), keyframe(15, 0.4)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "emptyVector": {
                                    "value": "",
                                    "animation": animation(
                                        [[keyframe(0, 0.1), keyframe(15, 0.2)]],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "oversizedVector": {
                                    "value": "0.1 0.2 0.3 0.4 0.5",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.1), keyframe(15, 0.2)],
                                            [keyframe(0, 0.2), keyframe(15, 0.3)],
                                            [keyframe(0, 0.3), keyframe(15, 0.4)],
                                            [keyframe(0, 0.4), keyframe(15, 0.5)],
                                            [keyframe(0, 0.5), keyframe(15, 0.6)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "nonFiniteVector": {
                                    "value": "0.1 nan 0.3",
                                    "animation": animation(
                                        [
                                            [keyframe(0, 0.1), keyframe(15, 0.2)],
                                            [keyframe(0, 0.2), keyframe(15, 0.3)],
                                            [keyframe(0, 0.3), keyframe(15, 0.4)],
                                        ],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                                "missingValue": {
                                    "animation": animation(
                                        [[keyframe(0, 0.1), keyframe(15, 0.2)]],
                                        mode="single",
                                        fps=15,
                                        length=15,
                                    ),
                                },
                            }
                        },
                    ],
                },
            ],
        },
        {
            "id": 40,
            "name": "Relative angles",
            "image": "models/user/d.json",
            "size": "100 100",
            "angles": {
                "value": "0 0 0",
                "animation": animation(
                    [
                        [keyframe(0, 0), keyframe(60, 1)],
                        [keyframe(0, 0), keyframe(60, 1)],
                        [keyframe(0, 0), keyframe(60, 1)],
                    ],
                    relative=True,
                ),
            },
        },
        {
            "id": 41,
            "name": "Relative origin",
            "image": "models/user/origin.json",
            "size": "100 100",
            "origin": {
                "value": "10 20 30",
                "animation": animation(
                    [
                        [keyframe(0, 0), keyframe(60, 1)],
                        [keyframe(0, 0), keyframe(60, 2)],
                        [keyframe(0, 0), keyframe(60, 3)],
                    ],
                    relative=True,
                ),
            },
        },
        {
            "id": 42,
            "name": "Relative scale",
            "image": "models/user/scale.json",
            "size": "100 100",
            "scale": {
                "value": "1 1 1",
                "animation": animation(
                    [
                        [keyframe(0, 0), keyframe(60, 0.2)],
                        [keyframe(0, 0), keyframe(60, 0.2)],
                        [keyframe(0, 0), keyframe(60, 0)],
                    ],
                    relative=True,
                ),
            },
        },
        {
            "id": 50,
            "name": "Component mismatch",
            "image": "models/user/e.json",
            "size": "100 100",
            # angles 是 vector3 target，单 lane 必须拒绝
            "angles": {
                "value": "0 0 0",
                "animation": animation([[keyframe(0, 0), keyframe(60, 1)]]),
            },
        },
        {
            "id": 60,
            "name": "Unsupported hosts",
            "image": "models/user/f.json",
            "size": "100 100",
            "maxwidth": {
                "value": 100,
                "animation": animation([[keyframe(0, 0), keyframe(60, 1)]]),
            },
            "zoom": {
                "value": 1,
                "animation": animation([[keyframe(0, 0), keyframe(60, 1)]]),
            },
        },
        {
            "id": 65,
            "name": "Combined animation group is rejected",
            "image": "models/user/h.json",
            "size": "100 100",
            "alpha": {
                "value": 1,
                "animation": animation(
                    [[keyframe(0, 0), keyframe(60, 1)]],
                    options={"children": [{"key": "zoom"}]},
                ),
            },
        },
        {
            "id": 66,
            "name": "Bounded 2D camera path",
            "camera": "default",
            "path": "scripts/camera_path.json",
            "queuemode": "random",
            "fov": {"value": 50},
            "origin": {
                "value": "0 0 500",
                "animation": animation(
                    [
                        [keyframe(0, -100), keyframe(180, 0)],
                        [keyframe(0, 682), keyframe(180, 0)],
                        [keyframe(0, 0), keyframe(180, 0)],
                    ],
                    mode="single",
                    fps=30,
                    length=180,
                    relative=True,
                    options={"children": [{"key": "zoom"}]},
                ),
            },
            "zoom": {
                "value": 1,
                "animation": animation(
                    [[keyframe(0, 2.4), keyframe(180, 1)]],
                    mode="loop",
                    fps=5,
                    length=5,
                    options={"parent": {"key": "origin"}},
                ),
            },
        },
        {
            "id": 61,
            "name": "Bounded text width",
            "text": "AAAA BBBB CCCC DDDD",
            "size": "900 140",
            "limitwidth": True,
            "maxwidth": {
                "value": 739,
                "animation": animation(
                    [[keyframe(0, 730), keyframe(59, 888)]],
                    options={"wraploop": True},
                ),
            },
        },
        {
            "id": 62,
            "name": "Disabled text width",
            "text": "AAAA BBBB",
            "size": "900 140",
            "limitwidth": False,
            "maxwidth": {
                "value": 739,
                "animation": animation([[keyframe(0, 730), keyframe(60, 888)]]),
            },
        },
        {
            "id": 63,
            "name": "Invalid text width",
            "text": "AAAA BBBB",
            "size": "900 140",
            "limitwidth": True,
            "maxwidth": {
                "value": 739,
                "animation": animation([[keyframe(0, 0), keyframe(60, 888)]]),
            },
        },
        {
            "id": 64,
            "name": "Relative text width",
            "text": "AAAA BBBB",
            "size": "900 140",
            "limitwidth": True,
            "maxwidth": {
                "value": 739,
                "animation": animation(
                    [[keyframe(0, 730), keyframe(60, 888)]], relative=True
                ),
            },
        },
        {
            "id": 70,
            "name": "Executable wrap loop",
            "image": "models/user/g.json",
            "size": "100 100",
            "alpha": {
                "value": 1,
                "animation": animation(
                    [[keyframe(0, 0), keyframe(30, 1)]],
                    options={"wraploop": True},
                ),
            },
        },
        {
            "id": 80,
            "name": "Particle control points",
            "particle": "particles/cp.json",
            "instanceoverride": {
                "alpha": {
                    "value": 0.8,
                    "animation": animation([[keyframe(0, 0.8), keyframe(30, 0.2)]]),
                },
                "size": {
                    "value": 1,
                    "animation": animation(
                        [[keyframe(0, 0), keyframe(30, 1)]], relative=True
                    ),
                },
                "count": {
                    "value": 1,
                    "animation": animation([
                        [keyframe(0, 1), keyframe(30, 2)],
                        [keyframe(0, 1), keyframe(30, 2)],
                    ]),
                },
                "controlpoint1": {
                    "value": "10 20 30",
                    "animation": animation(
                        [
                            [keyframe(0, 10), keyframe(30, 40)],
                            [keyframe(0, 20), keyframe(30, 50)],
                            [keyframe(0, 30), keyframe(30, 60)],
                        ]
                    ),
                },
                "controlpointangle1": {
                    "value": "0 0 1",
                    "animation": animation(
                        [
                            [keyframe(0, 0), keyframe(30, 0)],
                            [keyframe(0, 0), keyframe(30, 0)],
                            [keyframe(0, 1), keyframe(30, 2)],
                        ],
                        relative=True,
                    ),
                },
                "controlpoint2": {
                    "value": "1 2 3",
                    "animation": animation([[keyframe(0, 1), keyframe(30, 2)]]),
                },
                "controlpoint3": {
                    "value": "1 2",
                    "animation": animation(
                        [
                            [keyframe(0, 1), keyframe(30, 2)],
                            [keyframe(0, 2), keyframe(30, 3)],
                            [keyframe(0, 3), keyframe(30, 4)],
                        ]
                    ),
                },
                "controlpoint4": {
                    "value": "4 5 6",
                    "user": "conflictingProperty",
                    "animation": animation(
                        [
                            [keyframe(0, 4), keyframe(30, 5)],
                            [keyframe(0, 5), keyframe(30, 6)],
                            [keyframe(0, 6), keyframe(30, 7)],
                        ]
                    ),
                },
            },
        },
    ],
}

HARNESS_SOURCE = ((Path(__file__).resolve().parents[1] / "fixtures") / "scene/script/SceneTimelineTargetCompilerHarness.swift").read_text(encoding="utf-8")


class SceneTimelineTargetCompilerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-timeline-target-"
        )
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS_SOURCE, encoding="utf-8")
        clock_input = (SOURCE_ROOT / "Runtime/Frame/SceneFrameContext.swift").read_text()
        clock = directory / "SceneClock.swift"
        clock.write_text("import Foundation\n" + "\n".join(declaration(clock_input, signature)
            for signature in ("nonisolated struct SceneFrameTiming:", "nonisolated struct SceneClock {")))
        scene = directory / "scene.json"
        scene.write_text(json.dumps(SCENE_FIXTURE), encoding="utf-8")
        binary = directory / "scene-timeline-target"
        compilation = subprocess.run(
            [
                "swiftc", "-module-cache-path", str(directory / "module-cache"),
                *(str(source) for source in dict.fromkeys(SWIFT_SOURCES)),
                str(harness),
                str(clock),
                "-o",
                str(binary),
            ],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        cls.binary = binary
        completed = subprocess.run(
            [str(binary), str(scene)], check=True, capture_output=True, text=True
        )
        cls.result = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def binding(self, target):
        matches = [b for b in self.result["bindings"] if b["target"] == target]
        self.assertEqual(len(matches), 1, f"{target} 应当恰好编译出一条: {self.result}")
        return matches[0]

    def targets(self):
        return {b["target"] for b in self.result["bindings"]}

    def compile_fixture(self, fixture, name, *, duplicate_timeline=False, duplicate_group=False, typed_response=None):
        scene = Path(self.temporary_directory.name) / f"{name}.json"
        scene.write_text(json.dumps(fixture), encoding="utf-8")
        completed = subprocess.run(
            [str(self.binary), str(scene)] + (["typed-response:" + ":".join(typed_response)] if typed_response else
                                            ["duplicate-group-layer"] if duplicate_group else
                                            ["duplicate-timeline"] if duplicate_timeline else []),
            check=True, capture_output=True, text=True
        )
        return json.loads(completed.stdout)

    def test_layer_alpha_compiles_to_scalar_with_authored_base(self) -> None:
        binding = self.binding("layer:10:alpha")
        self.assertEqual(binding["valueType"], "scalar")
        self.assertEqual(binding["authored"], "scalar(0.25)")
        self.assertEqual(binding["mode"], "loop")

    def test_layer_color_reaches_existing_tint_consumer_with_source_priority(self) -> None:
        for name, fixture, expected in layer_color_cases():
            with self.subTest(case=name):
                result = self.compile_fixture(fixture, "layer-color-" + name)
                assert_layer_color_result(self, result, expected)

    def test_layer_intensity_reaches_lighting_and_yields_to_published_script_values(self) -> None:
        def pulse(end):
            return {"value": 8, "animation": animation(
                [[keyframe(0, 0), keyframe(30, end)]], mode="single", length=30)}
        relative = pulse(6)
        relative["animation"]["relative"] = True
        scene = {**SCENE_FIXTURE, "objects": [
            {"id": 91, "name": "renamed point", "light": "lpoint", "intensity": pulse(6), "radius": 50},
            {"id": 92, "name": "dim spot", "light": "lspot", "intensity": pulse(-1), "radius": 50},
            {"id": 93, "image": "models/user/x.json", "intensity": pulse(6)},
            {"id": 94, "light": "lpoint", "intensity": relative, "radius": 50},
            {"id": 95, "light": "lpoint", "radius": 50, "intensity": {
                "value": 8, "animation": animation(
                    [[keyframe(0, 5), keyframe(30, 0), keyframe(60, 6)]])}},
        ]}
        result = self.compile_fixture(scene, "light-intensity")
        self.assertEqual(result["lightRuntime"], {
            "layer:91:intensity": [0, 6, 11, 7],
            "layer:92:intensity": [0, 0, 11, 7],
            "layer:95:intensity": [5, 0, 11, 7],
        })
        self.assertIn("layer 93 intensity: unsupportedHost", result["diagnostics"])
        self.assertIn("layer 94 intensity: relativeUnsupported", result["diagnostics"])

    def test_vector_host_compiles_to_vector3_with_authored_base(self) -> None:
        binding = self.binding("layer:20:angles")
        self.assertEqual(binding["valueType"], "vector3")
        self.assertEqual(binding["authored"], "vector3(0.5,1.5,2.5)")
        self.assertEqual(binding["componentCount"], 3)
        self.assertEqual(binding["mode"], "mirror")
        self.assertEqual(binding["composition"], "absolute")

    def test_effect_constant_uses_array_index_and_pass_index(self) -> None:
        # effects[1].passes[1] —— effectIndex 是数组下标，passIndex 取 pass 自身
        binding = self.binding("constant:30:1:1:multiply")
        self.assertEqual(binding["valueType"], "scalar")
        self.assertEqual(binding["authored"], "scalar(0.75)")
        self.assertEqual(binding["mode"], "single")

    def test_effect_constant_preserves_unseen_vector_shape(self) -> None:
        expected = {
            "neutralVector2": ("vector2", "vector2(0.25,0.75)", 2),
            "neutralVector": ("vector3", "vector3(0.2,0.4,0.6)", 3),
            "neutralVector4": ("vector4", "vector4(0.1,0.2,0.3,0.4)", 4),
        }
        for name, (value_type, authored, component_count) in expected.items():
            with self.subTest(name=name):
                binding = self.binding(f"constant:30:1:1:{name}")
                self.assertEqual(binding["valueType"], value_type)
                self.assertEqual(binding["authored"], authored)
                self.assertEqual(binding["componentCount"], component_count)
                self.assertNotIn(
                    f"layer 30 effect 1 pass 1 {name}: componentMismatch",
                    self.result["diagnostics"],
                )

    def test_vector_compiler_evaluator_and_snapshot_share_one_typed_target(self) -> None:
        self.assertEqual(
            self.result["vectorRuntime"],
            {
                "firstValue": "vector3(0.2,0.4,0.6)",
                "firstSource": "timeline",
                "firstGeneration": 1,
                "firstDiagnostics": [],
                "secondValue": "vector3(0.8,0.1,0.3)",
                "secondSource": "timeline",
                "secondGeneration": 2,
                "secondDiagnostics": [],
            },
            self.result,
        )

    def test_effect_constant_vector_lane_mismatch_fails_closed(self) -> None:
        self.assertNotIn("constant:30:1:1:mismatchedVector", self.targets())
        self.assertIn(
            "layer 30 effect 1 pass 1 mismatchedVector: componentMismatch",
            self.result["diagnostics"],
        )

    def test_effect_constant_rejects_lossy_or_unbounded_authored_vectors(self) -> None:
        targets = self.targets()
        for name in (
            "malformedVector",
            "emptyVector",
            "oversizedVector",
            "nonFiniteVector",
            "missingValue",
        ):
            self.assertNotIn(f"constant:30:1:1:{name}", targets)
            self.assertIn(
                f"layer 30 effect 1 pass 1 {name}: invalidAuthoredValue",
                self.result["diagnostics"],
            )

    def test_relative_layer_transform_uses_additive_composition(self) -> None:
        expected = {
            "layer:40:angles": "vector3(0.0,0.0,0.0)",
            "layer:41:origin": "vector3(10.0,20.0,30.0)",
            "layer:42:scale": "vector3(1.0,1.0,1.0)",
        }
        for target, authored in expected.items():
            with self.subTest(target=target):
                binding = self.binding(target)
                self.assertEqual(binding["authored"], authored)
                self.assertEqual(binding["composition"], "additive")
        self.assertNotIn("layer 40 angles: relativeUnsupported", self.result["diagnostics"])

    def test_component_count_must_match_target_value_type(self) -> None:
        self.assertNotIn("layer:50:angles", self.targets())
        self.assertIn("layer 50 angles: componentMismatch", self.result["diagnostics"])

    def test_hosts_without_a_target_are_reported(self) -> None:
        for host in ("maxwidth", "zoom"):
            with self.subTest(host=host):
                self.assertIn(
                    f"layer 60 {host}: unsupportedHost", self.result["diagnostics"]
                )
        self.assertNotIn("layer:60:maxwidth", self.targets())

    def test_bounded_text_width_compiles_to_dynamic_text_scalar(self) -> None:
        binding = self.binding("text:61:maxWidth")
        self.assertEqual(binding["valueType"], "scalar")
        self.assertEqual(binding["authored"], "scalar(739.0)")
        self.assertEqual(binding["composition"], "absolute")
        self.assertNotIn("layer 61 maxwidth: invalidWrapLoop", self.result["diagnostics"])

    def test_text_width_requires_enabled_gate_bounded_values_and_absolute_mode(self) -> None:
        self.assertNotIn("text:62:maxWidth", self.targets())
        self.assertNotIn("text:63:maxWidth", self.targets())
        self.assertNotIn("text:64:maxWidth", self.targets())
        self.assertIn("layer 62 maxwidth: unsupportedHost", self.result["diagnostics"])
        self.assertIn("layer 63 maxwidth: valueOutOfRange", self.result["diagnostics"])
        self.assertIn("layer 64 maxwidth: relativeUnsupported", self.result["diagnostics"])

        text = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 61
        ))
        text["maxwidth"]["animation"]["c0"][0]["front"]["y"] = -800
        unsafe_control = self.compile_fixture(
            {"version": 3, "objects": [text]}, "unsafe-text-width-control"
        )
        self.assertEqual(unsafe_control["bindings"], [])
        self.assertEqual(
            unsafe_control["diagnostics"],
            ["layer 61 maxwidth: valueOutOfRange"],
        )

        text = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 61
        ))
        text["maxwidth"]["animation"]["c0"][0]["back"]["y"] = -800
        text["maxwidth"]["animation"]["c0"][-1]["front"]["y"] = 2000
        wrap_controls = self.compile_fixture(
            {"version": 3, "objects": [text]}, "unsafe-wrap-text-width-controls"
        )
        self.assertEqual(wrap_controls["bindings"], [])
        self.assertEqual(
            wrap_controls["diagnostics"],
            ["layer 61 maxwidth: valueOutOfRange"],
        )

    def test_relative_combined_transforms_inherit_only_the_root_settings(self) -> None:
        for label, (fixture, response) in accepted_combined_scenes().items():
            with self.subTest(variant=label):
                result = self.compile_fixture(fixture, "paired-" + label)
                layer_id = fixture["objects"][0]["id"]
                renamed = layer_id == 301
                group = [b for b in result["bindings"] if b["target"].startswith(f"layer:{layer_id}:")]
                root_key = "angles" if renamed else "origin"
                self.assertEqual(result["diagnostics"], [] if response == [None, None]
                                 else [f"layer {layer_id} {root_key}: responseOptionsUnmodeled"])
                self.assertEqual([b["target"].split(":")[-1] for b in group], ["origin", "angles", "scale"])
                self.assertEqual([b["targetIndex"] for b in group], [0, 1, 2])
                root = f"layer:{layer_id}:" + ("angles" if renamed else "origin")
                self.assertEqual([b["playbackOwner"] for b in group], [root] * 3)
                self.assertEqual([b["name"] for b in group if b["name"]],
                                 ["renamed cohort" if renamed else "paired motion"])
                for binding in group:
                    self.assertEqual((binding["fps"], binding["length"], binding["mode"], binding["paused"]),
                                     (10, 20, "single", True))
                    self.assertEqual(binding["composition"], "additive")
                self.assertEqual([b["sample"] for b in group],
                                 ["vector3(10.0,20.0,30.0)", "vector3(1.0,2.0,3.0)", "vector3(1.0,2.0,3.0)"])
                self.assertEqual(len(result["bindings"]), 4)

    def test_invalid_combined_group_leaves_no_executable_member(self) -> None:
        for label, fixture in rejected_combined_scenes().items():
            with self.subTest(case=label):
                result = self.compile_fixture(fixture, "bad-pair-" + label)
                self.assertEqual([b["target"] for b in result["bindings"]], ["layer:202:alpha"], result)
                self.assertTrue(result["diagnostics"], result)
        # Inject true IEEE values only after Loader/Builder via typed descriptor decoding.
        for field in ("smoothing", "stiffness"):
            for value in ("NaN", "Infinity", "-Infinity"):
                result = self.compile_fixture(combined_scene(response=(0.4, 87)), f"typed-{field}-{value}",
                                              typed_response=(field, value))
                self.assertEqual([b["target"] for b in result["bindings"]], ["layer:202:alpha"], result)
                self.assertTrue(any("combinedAnimationUnsupported" in line for line in result["diagnostics"]), result)
                self.assertFalse(any("responseOptionsUnmodeled" in line for line in result["diagnostics"]), result)
        duplicate = self.compile_fixture(combined_scene(), "duplicate-target", duplicate_timeline=True)
        self.assertEqual([b["target"] for b in duplicate["bindings"]], ["layer:202:alpha"], duplicate)
        self.assertTrue(duplicate["diagnostics"], duplicate)
        duplicate = self.compile_fixture(combined_scene(response=(0.4, 87)), "duplicate-response-group",
                                         duplicate_group=True)
        self.assertEqual([b["target"] for b in duplicate["bindings"]], ["layer:202:alpha"], duplicate)
        self.assertTrue(any("duplicateTarget" in line for line in duplicate["diagnostics"]), duplicate)
        self.assertFalse(any("responseOptionsUnmodeled" in line for line in duplicate["diagnostics"]), duplicate)

    def test_combined_effect_aliases_share_one_owner_without_capturing_plain_peers(self) -> None:
        for root, child in (("master", "follower"), ("drive", "step")):
            root_value, child_value = linked_effect_constants(
                root_key=root, child_key=child, fps=10, length=20, startpaused=True,
                root_lane=[keyframe(0, 0.2), keyframe(20, 0.8)],
                child_lane=[keyframe(0, 0.9), keyframe(20, 0.3)])
            passes = [{"constantshadervalues": {key: copy.deepcopy(root_value if key == root else child_value)}}
                      for key in [root, child, root, child, root, child]]
            passes.append({"constantshadervalues": {root: {"value": 0.3,
                          "animation": animation([[keyframe(0, 0), keyframe(60, 1)]])}}})
            obj = {"id": 821, "name": "aliases", "image": "models/aliases.json", "size": "100 100",
                   "effects": [{"file": "effects/alias/effect.json", "passes": passes}]}
            fixture = {"version": 3, "objects": [obj]}
            result = self.compile_fixture(fixture, "alias-drive-" + root)
            expected = [f"constant:821:0:{idx}:{key}" for idx, key in enumerate([root, child] * 3)]
            bindings = result["bindings"]
            self.assertEqual([b["target"] for b in bindings], expected + [f"constant:821:0:6:{root}"])
            self.assertEqual([b["playbackOwner"] for b in bindings[:-1]], [expected[0]] * 6)
            self.assertEqual(bindings[-1]["playbackOwner"], "self")
            self.assertFalse(result["diagnostics"], result)
            malformed = copy.deepcopy(fixture)
            duplicate = malformed["objects"][0]["effects"][0]["passes"][2]["constantshadervalues"][root]
            duplicate["animation"]["options"]["children"].append({"key": child})
            result = self.compile_fixture(malformed, "alias-duplicate-" + root)
            self.assertEqual([b["target"] for b in result["bindings"]], [f"constant:821:0:6:{root}"])
            self.assertEqual(len(result["diagnostics"]), 6, result)
            self.assertTrue(all("combinedAnimationUnsupported" in line for line in result["diagnostics"]))

    def test_puppet_parameter_identity_counts_clips_without_animated_fields(self) -> None:
        lane = [[keyframe(0, 0), keyframe(1, 1)]]
        for field in ("rate", "blend"):
            clip = {"id": 7, "name": "animated", "animation": 100, "visible": True,
                    field: {"value": 1, "animation": animation(lane, mode="single", fps=1, length=2)}}
            other = {"id": 8, "name": "peer", "animation": 101, "visible": True, field: 1}
            layer = {"id": 882, "name": "puppet", "image": "models/puppet.json", "size": "100 100",
                     "animationlayers": [clip, other]}
            fixture = {"version": 3, "objects": [layer]}
            result = self.compile_fixture(fixture, "puppet-unique-" + field)
            self.assertEqual(len(result["bindings"]), 1, result)
            self.assertEqual(result["bindings"][0]["target"], f"instance:882:puppetAnimationLayer:7:{field}")
            self.assertEqual(result["diagnostics"], [], result)
            other["id"] = 7
            result = self.compile_fixture(fixture, "puppet-plain-duplicate-" + field)
            self.assertEqual(result["bindings"], [], result)
            self.assertEqual(result["diagnostics"], [f"layer 882 animationlayer 7 {field}: invalidAuthoredValue"])
            other["id"] = 8
            clip[field] = {"value": 1, "animation": {"c0": [{"frame": 0, "value": 0}]}}
            result = self.compile_fixture(fixture, "puppet-diagnostic-only-" + field)
            self.assertEqual(result["bindings"], [], result)
            self.assertTrue(any(field in line for line in result["diagnostics"]), result)

    def test_camera_group_rejects_incoming_peer_but_preserves_unlinked_timelines(self) -> None:
        original = next(item for item in SCENE_FIXTURE["objects"] if item["id"] == 66)
        for field, reference in (("alpha", "origin"), ("scale", "zoom")):
            lanes = [[keyframe(0, 0), keyframe(15, 0.5)]] * (1 if field == "alpha" else 3)
            peer = {"value": 1 if field == "alpha" else "1 1 1",
                    "animation": animation(lanes, relative=field == "scale")}
            for relationship in ("parent", "children"):
                camera = copy.deepcopy(original)
                camera[field] = copy.deepcopy(peer)
                camera[field]["animation"]["options"][relationship] = (
                    {"key": reference} if relationship == "parent" else [{"key": reference}])
                result = self.compile_fixture({**SCENE_FIXTURE, "objects": [camera]},
                                              f"incoming-{field}-{relationship}")
                self.assertEqual(result["bindings"], [], result)
                self.assertTrue(result["diagnostics"], result)
        camera = copy.deepcopy(original)
        camera["alpha"] = {"value": 1, "animation": animation([[keyframe(0, 0), keyframe(15, 1)]])}
        camera["scale"] = {"value": "1 1 1", "animation": animation(
            [[keyframe(0, 0), keyframe(15, 0.5)]] * 3, relative=True)}
        result = self.compile_fixture({**SCENE_FIXTURE, "objects": [camera]}, "unlinked-camera-peer")
        self.assertEqual({b["target"] for b in result["bindings"]},
                         {"camera:origin", "camera:zoom", "layer:66:alpha", "layer:66:scale"})
        self.assertEqual(result["diagnostics"], [])

    def test_combined_animation_group_is_rejected(self) -> None:
        # 组内成员共享持有方的 clock，独立求值会让两条 lane 逐渐错相
        self.assertNotIn("layer:65:alpha", self.targets())
        self.assertIn(
            "layer 65 alpha: combinedAnimationUnsupported", self.result["diagnostics"]
        )

    def test_camera_admission_preserves_general_zoom_exclusion(self) -> None:
        camera = {"id": 66, "camera": "Default", "path": "scripts/camera_path.json",
                  "origin": "120 -40 620"}
        peers = [{"id": n, "name": "普通图层", "image": "models/user/a.json"} for n in (94, 95)]
        general = {**SCENE_FIXTURE["general"], "zoom": 2.5}
        for name, rows, uses_ortho, expected in (
            ("none", peers, True, (None, None, 2.5)),
            ("first", [camera, *peers], True, (66, 66, None)),
            ("last", [*peers, camera], True, (66, 66, None)),
            ("bad-origin", [*peers, {**camera, "origin": "120 missing 620"}], True, (66, None, None)),
            ("raw-null", [*peers, {"id": 67, "camera": None}], True, (None, None, None)),
            ("raw-peer", [camera, *peers, {"id": 67, "camera": None}], True, (None, None, None)),
            ("typed-peer", [{**camera, "id": 68}, *peers, camera], True, (None, None, None)),
            ("queue-wrapper", [*peers, {**camera, "queuemode": {"value": "random", "user": "mode"}}],
             True, (None, None, None)),
            ("perspective", [*peers, camera], False, (None, None, None)),
        ):
            with self.subTest(case=name):
                projection = general if uses_ortho else {"fov": 59, "zoom": 2.5}
                scene = Path(self.temporary_directory.name) / f"authored-camera-{name}.json"
                scene.write_text(json.dumps({**SCENE_FIXTURE, "objects": rows, "general": projection}),
                                 encoding="utf-8")
                result = subprocess.check_output([str(self.binary), str(scene), "authored-camera"], text=True)
                facts = json.loads(result)
                self.assertEqual(tuple(facts.get(key) for key in
                    ("default2DInputLayerID", "default2DOriginInputLayerID", "generalZoom")), expected)

    def test_single_default_camera_path_uses_owner_clock_for_both_members(self) -> None:
        self.assertEqual(self.result["cameraPathFOV"], 50)
        origin = self.binding("camera:origin")
        zoom = self.binding("camera:zoom")
        self.assertEqual(origin["valueType"], "vector3")
        self.assertEqual(origin["authored"], "vector3(0.0,0.0,500.0)")
        self.assertEqual(origin["composition"], "additive")
        self.assertEqual(zoom["valueType"], "scalar")
        self.assertEqual(zoom["authored"], "scalar(1.0)")
        self.assertEqual(zoom["composition"], "absolute")
        # child 自带的 loop/5fps 不得形成第二套 clock。
        self.assertEqual(origin["mode"], "single")
        self.assertEqual(zoom["mode"], "single")

    def test_automatic_texture_zoom_covers_grouped_controls_and_authored_fallback(self) -> None:
        camera = copy.deepcopy(next(item for item in SCENE_FIXTURE["objects"] if item["id"] == 66))
        zoom = camera["zoom"]
        zoom["animation"]["c0"][0]["front"]["y"] = 5
        scene = {**SCENE_FIXTURE, "objects": [camera]}
        control = 5 + zoom["animation"]["c0"][0]["value"]
        bound = self.compile_fixture(scene, "camera-interior-control")["cameraMipZoom"]
        self.assertGreaterEqual(bound, control)
        self.assertAlmostEqual(bound, control, places=6)

        zoom["animation"]["c0"][0]["front"]["enabled"] = False
        zoom["value"] = 4
        self.assertEqual(self.compile_fixture(scene, "camera-authored-fallback")["cameraMipZoom"], 4)

    def test_automatic_texture_zoom_covers_general_wrap_controls_and_rounding(self) -> None:
        scene = {"version": 3, "general": dict(SCENE_FIXTURE["general"]), "objects": []}
        first, last = keyframe(0, 1), keyframe(30, 1)
        last["front"]["y"] = 2
        first["back"]["y"] = 2
        curve = animation([[first, last]], options={"wraploop": True})
        scene["general"]["zoom"] = {"value": 0.7, "animation": curve}
        wrapped = self.compile_fixture(scene, "general-wrapped-zoom")
        self.assertEqual([binding["target"] for binding in wrapped["bindings"]], ["camera:generalZoom"])
        self.assertEqual(wrapped["cameraMipZoom"], 3)

        curve["options"].update(mode="single", wraploop=False)
        first["value"] = last["value"] = 1 + 2 ** -24
        rounded = self.compile_fixture(scene, "general-float-bound")
        self.assertEqual(rounded["cameraMipZoom"], 1 + 2 ** -23)

        curve["relative"] = True
        rejected = self.compile_fixture(scene, "general-relative-zoom")
        self.assertEqual(rejected["bindings"], [])
        self.assertAlmostEqual(rejected["cameraMipZoom"], 0.7)

    def test_author_order_preserves_distinct_draw_root_and_child_sequences(self) -> None:
        scene = {"objects": [
            {"id": 40, "parent": 9}, {"id": 70}, {"id": 11, "parent": 9},
            {"id": 9}, {"id": 33, "parent": 88},
            {"id": 77, "parent": 70}, {"id": 5}, {"id": 90, "parent": 90},
        ]}
        def topology(value, name):
            path = Path(self.temporary_directory.name) / f"{name}.json"
            path.write_text(json.dumps(value), encoding="utf-8")
            completed = subprocess.run([str(self.binary), str(path), "authored-topology"],
                                       check=True, capture_output=True, text=True)
            return json.loads(completed.stdout)

        result = topology(scene, "distinct-author-topology")
        self.assertEqual(result["layerOrder"], [40, 70, 11, 9, 33, 77, 5, 90])
        self.assertEqual(result["drawOrder"], result["layerOrder"])
        self.assertEqual(result["roots"], [70, 9, 5])
        self.assertEqual(result["children"], {
            "40": [], "70": [77], "11": [], "9": [11, 40],
            "33": [], "77": [], "5": [], "90": [90],
        })
        self.assertEqual(topology({"objects": []}, "empty-author-topology"),
                         {"layerOrder": [], "drawOrder": [], "roots": [], "children": {}})

    def test_multiple_camera_paths_and_unsafe_zoom_fail_closed(self) -> None:
        camera = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 66
        ))
        second = copy.deepcopy(camera)
        second["id"] = 67
        multiple = self.compile_fixture(
            {**SCENE_FIXTURE, "objects": [camera, second]}, "multiple-camera-paths"
        )
        self.assertEqual(multiple["bindings"], [])
        self.assertEqual(
            multiple["diagnostics"],
            [
                "layer 66 origin: cameraPathSelectionUnsupported",
                "layer 66 zoom: cameraPathSelectionUnsupported",
                "layer 67 origin: cameraPathSelectionUnsupported",
                "layer 67 zoom: cameraPathSelectionUnsupported",
            ],
        )

        camera["zoom"]["animation"]["c0"][0]["value"] = 0
        unsafe = self.compile_fixture(
            {**SCENE_FIXTURE, "objects": [camera]}, "unsafe-camera-zoom"
        )
        self.assertEqual(unsafe["bindings"], [])
        self.assertEqual(
            unsafe["diagnostics"],
            [
                "layer 66 origin: valueOutOfRange",
                "layer 66 zoom: valueOutOfRange",
            ],
        )

        camera = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 66
        ))
        camera["zoom"]["animation"]["c0"][0]["front"]["y"] = -3
        unsafe_control = self.compile_fixture(
            {**SCENE_FIXTURE, "objects": [camera]}, "unsafe-camera-control"
        )
        self.assertEqual(unsafe_control["bindings"], [])
        self.assertEqual(
            unsafe_control["diagnostics"],
            [
                "layer 66 origin: valueOutOfRange",
                "layer 66 zoom: valueOutOfRange",
            ],
        )

        camera = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 66
        ))
        camera["zoom"]["animation"]["c0"][0]["back"]["y"] = -3
        camera["zoom"]["animation"]["c0"][-1]["front"]["y"] = -3
        unused_controls = self.compile_fixture(
            {**SCENE_FIXTURE, "objects": [camera]}, "unused-camera-controls"
        )
        self.assertEqual(len(unused_controls["bindings"]), 2)
        self.assertEqual(unused_controls["diagnostics"], [])

    def test_wrap_loop_compiles_without_degradation_diagnostic(self) -> None:
        binding = self.binding("layer:70:alpha")
        self.assertEqual(binding["mode"], "loop")
        self.assertNotIn("layer 70 alpha: invalidWrapLoop", self.result["diagnostics"])

    def test_wrap_loop_requires_loop_mode_and_room_for_the_closing_segment(self) -> None:
        layer = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 70
        ))
        layer["alpha"]["animation"]["options"]["mode"] = "mirror"
        wrong_mode = self.compile_fixture(
            {"version": 3, "objects": [layer]}, "invalid-wrap-mode"
        )
        self.assertEqual(wrong_mode["bindings"], [])
        self.assertEqual(
            wrong_mode["diagnostics"], ["layer 70 alpha: invalidWrapLoop"]
        )

        layer = copy.deepcopy(next(
            item for item in SCENE_FIXTURE["objects"] if item["id"] == 70
        ))
        layer["alpha"]["animation"]["c0"][-1]["frame"] = 60
        no_closing_span = self.compile_fixture(
            {"version": 3, "objects": [layer]}, "invalid-wrap-span"
        )
        self.assertEqual(no_closing_span["bindings"], [])
        self.assertEqual(
            no_closing_span["diagnostics"], ["layer 70 alpha: invalidWrapLoop"]
        )

    def test_absolute_particle_position_compiles_and_angle_stays_fail_closed(self) -> None:
        binding = self.binding("particle:80:controlpoint:1")
        self.assertEqual(binding["valueType"], "vector3")
        self.assertEqual(binding["authored"], "vector3(10.0,20.0,30.0)")
        self.assertNotIn("particle:80:angles:1", self.targets())
        self.assertIn(
            "layer 80 instanceoverride.controlpointangle1: relativeUnsupported",
            self.result["diagnostics"],
        )

    def test_absolute_particle_scalar_compiles_and_unbounded_forms_stay_closed(self) -> None:
        binding = self.binding("particle:80:alpha")
        self.assertEqual(binding["valueType"], "scalar")
        self.assertEqual(binding["authored"], "scalar(0.8)")
        self.assertNotIn("particle:80:size", self.targets())
        self.assertNotIn("particle:80:count", self.targets())
        self.assertIn(
            "layer 80 instanceoverride.size: relativeUnsupported",
            self.result["diagnostics"],
        )
        self.assertIn(
            "layer 80 instanceoverride.count: componentMismatch",
            self.result["diagnostics"],
        )

    def test_particle_timeline_rejects_lane_mismatch_and_invalid_authored_vector(self) -> None:
        self.assertNotIn("particle:80:controlpoint:2", self.targets())
        self.assertNotIn("particle:80:controlpoint:3", self.targets())
        self.assertNotIn("particle:80:controlpoint:4", self.targets())
        self.assertIn(
            "layer 80 instanceoverride.controlpoint2: componentMismatch",
            self.result["diagnostics"],
        )
        self.assertIn(
            "layer 80 instanceoverride.controlpoint3: invalidAuthoredValue",
            self.result["diagnostics"],
        )
        self.assertIn(
            "layer 80 instanceoverride.controlpoint4: invalidAuthoredValue",
            self.result["diagnostics"],
        )

    def test_particle_normalized_color_timeline_reaches_new_births_without_recoloring_old_population(self):
        scene = Path(self.temporary_directory.name) / "scene.json"
        completed = subprocess.run([str(self.binary), str(scene), "particle-color"],
            check=True, capture_output=True, text=True)
        result = json.loads(completed.stdout)
        self.assertTrue(result["checks"], result)
        for name, passed in result["checks"].items():
            with self.subTest(case=name):
                self.assertTrue(passed, result["observations"])

    def test_only_expected_targets_are_produced(self) -> None:
        self.assertEqual(
            self.targets(),
            {
                "camera:origin",
                "camera:zoom",
                "layer:10:alpha",
                "layer:20:angles",
                "layer:40:angles",
                "layer:41:origin",
                "layer:42:scale",
                "constant:30:1:1:multiply",
                "constant:30:1:1:neutralVector",
                "constant:30:1:1:neutralVector2",
                "constant:30:1:1:neutralVector4",
                "layer:70:alpha",
                "text:61:maxWidth",
                "particle:80:alpha",
                "particle:80:controlpoint:1",
            },
        )


if __name__ == "__main__":
    unittest.main()
