#!/usr/bin/env python3
"""作者 Timeline 进入 SceneDocument 的保真门。

在此之前，宿主属性的 `doubleValue`/`stringValue` 只取 `value`，同级的 `animation`
被静默丢弃。本门确认两条通路都保留了它：

  * layer 级属性（alpha / origin / angles / scale / size / color）→ `SceneObject.timelines`
  * effect constant → `ShaderValue.timeline`

fixture 的时间基与关键帧沿用真实作者数据的形状：`2998757800` 的 loop alpha、
`2134765860` 的三 lane relative angles、`2067939514` 的 startpaused effect constant。
"""

from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SWIFT_SOURCES = [
    SOURCE_ROOT / "Systems/Properties/SceneUserProperty.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserPropertyBindings.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserPropertyResolver.swift",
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
    SOURCE_ROOT / "Format/SceneAuthoredNumericInput.swift",
    SOURCE_ROOT / "Format/SceneDocument+NumericParsing.swift",
    SOURCE_ROOT / "Format/ScenePuppetAnimationLayer.swift",
    SOURCE_ROOT / "Format/SceneTimelineAnimation.swift",
    SOURCE_ROOT / "Format/SceneJSONValue.swift",
    SOURCE_ROOT / "Format/SceneScriptBindingDefinition.swift",
    SOURCE_ROOT / "Systems/Properties/SceneScriptDynamicProviderHostContract.swift",
    SOURCE_ROOT / "Format/SceneScriptSourceEvidence.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneEffectTextureInput.swift",
    SOURCE_ROOT / "Compilation/Material/SceneRenderTargetVocabulary.swift",
    SOURCE_ROOT / "Resources/Textures/SceneNamedTextureReference.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneUtilityLayer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleRemapValue.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleReduceMovement.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleCollisionPlane.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleCollisionSphere.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePositionAroundControlPoint.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePositionBetweenControlPoints.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinition.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleInitializer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleVortex.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser+Operator.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser+InstanceOverride.swift",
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


TAU = 6.2831855

SHADER_VALUE_NUMERIC_CASES = {
    "arrayScalar": ([0.25], [0.25], "number"),
    "arrayVector": ([0, 0.5, 1], [0, 0.5, 1], "vector"),
    "renamedLongValue": ([0, -1, 0.25, 3, 4, 1e300], [0, -1, 0.25, 3, 4, 1e300], "vector"),
    "matrix16": (list(range(16)), list(range(16)), "vector"),
    "wrappedScalar": ({"value": [0.25]}, [0.25], "binding"),
    "wrappedVector": ({"value": [0, 0.5, 1], "user": None}, [0, 0.5, 1], "binding"),
    "wrappedLong": ({"value": [0, 1, 2, 3, 4]}, [0, 1, 2, 3, 4], "binding"),
    "scriptArray": ({"value": [0, 0.5, 1], "script": "export function update(v) { return v; }",
                     "scriptproperties": {"speed": 0.5}}, [0, 0.5, 1], "binding"),
    "timelineArray": ({"value": [0.25], "animation": {
        "c0": [keyframe(0, 0.25), keyframe(30, 0.75)],
        "options": {"fps": 30, "length": 30, "mode": "loop"}}}, [0.25], "binding"),
    "numberControl": (0.25, [0.25], "number"),
    "stringControl": ("0 0.5 1", [0, 0.5, 1], "vector"),
    "filteredStringControl": ("noise 0.25", [0.25], "string"),
    "wrapperStringControl": ({"value": "0 0.5 1"}, [0, 0.5, 1], "binding"),
    "emptyArray": ([], None, "unknown"),
    "boolArray": ([0, True, 1], None, "unknown"),
    "stringArray": ([0, "0.5", 1], None, "unknown"),
    "nullArray": ([0, None, 1], None, "unknown"),
    "objectArray": ([0, {"value": 0.5}, 1], None, "unknown"),
    "wrappedBadArray": ({"value": [0, False, 1]}, None, "binding"),
    "wrappedUnknown": ({"value": {"coordinates": "0 1 2 3 4"}}, None, "binding"),
    "missingValue": ({"minimum": 0, "maximum": 1}, None, "binding"),
    "boolValue": (True, None, "unknown"),
    "wrappedBool": ({"value": False}, None, "binding"),
}
SHADER_VALUE_NESTED_CASES = {
    "nestedNumber": {"value": {"value": {"value": 0.25}}},
    "nestedString": {"value": {"value": "0 0.5 1"}},
    "deepString": {"value": {"value": {"value": "0 0.5 1"}}},
    "nestedArray": {"value": {"value": [0, 0.5, 1]}},
    "nestedBool": {"value": {"value": True}},
}


def assert_numeric_shader_values(test, values):
    for name, (_, expected, kind) in SHADER_VALUE_NUMERIC_CASES.items():
        with test.subTest(constant=name):
            value = values[name]
            test.assertEqual(value["valueKind"], kind)
            test.assertEqual(value["hasComponents"], expected is not None)
            test.assertEqual(value["components"], expected or [])
            if expected is not None and not isinstance(SHADER_VALUE_NUMERIC_CASES[name][0], str):
                test.assertEqual([float(token) for token in value["rawValue"].split()], expected)

SCENE_FIXTURE = {
    "version": 3,
    "futureDocumentField": {"opaque": ["keep", True]},
    "objects": [
        {
            "id": 10,
            "name": "Loop alpha",
            "futureLayerField": {"opaque": [1, True, None]},
            "image": "models/user/a.json",
            "size": "100 100",
            "alpha": {
                "value": 1,
                "animation": {
                    "c0": [keyframe(0, 0), keyframe(60, 1)],
                    "options": {"fps": 30, "length": 60, "mode": "loop"},
                },
            },
        },
        {
            "id": 20,
            "name": "Relative mirror angles",
            "image": "models/user/b.json",
            "size": "100 100",
            "angles": {
                "value": "0.00000 0.00000 0.00000",
                "animation": {
                    "c0": [keyframe(0, 0), keyframe(2, 0)],
                    "c1": [keyframe(0, 0), keyframe(2, 0)],
                    "c2": [keyframe(0, 0), keyframe(2, TAU)],
                    "options": {"fps": 4, "length": 2, "mode": "mirror"},
                    "relative": True,
                },
            },
        },
        {
            "id": 30,
            "name": "Effect constant timeline",
            "image": "models/user/c.json",
            "size": "100 100",
            "effects": [
                {
                    "file": "effects/pulse/effect.json",
                    "futureEffectField": {"opaque": ["effect", True]},
                    "passes": [
                        {
                            "futurePassField": {"opaque": ["pass", 2]},
                            "constantshadervalues": {
                                "multiply": {
                                    "value": 0,
                                    "animation": {
                                        "c0": [keyframe(0, 1), keyframe(15, 0)],
                                        "options": {
                                            "fps": 15,
                                            "length": 15,
                                            "mode": "single",
                                            "startpaused": True,
                                            "wraploop": None,
                                        },
                                    },
                                },
                                # 用户绑定的 constant 不是 Timeline，必须保持 timeline 为空
                                "opacity": {"user": "opacity", "value": 0.75},
                                "nullUser": {
                                    "script": "export function update(value) { return value; }",
                                    "user": None,
                                    "value": 1,
                                },
                                "numericUser": {
                                    "script": "export function update(value) { return value; }",
                                    "user": 42,
                                    "value": 1,
                                },
                                "missingUser": {
                                    "script": "export function update(value) { return value; }",
                                    "value": 1,
                                },
                            }
                        }
                    ],
                }
            ],
        },
        {
            "id": 40,
            "name": "No timeline",
            "image": "models/user/d.json",
            "size": "100 100",
            "alpha": 0.5,
        },
        {
            "id": 50,
            "name": "Rejected timeline",
            "image": "models/user/e.json",
            "size": "100 100",
            "alpha": {
                "value": 1,
                "animation": {
                    "c0": [keyframe(0, 0), keyframe(60, 1)],
                    "options": {"fps": 30, "length": 60, "mode": "pingpong"},
                },
            },
        },
        {
            "id": 60,
            "name": "Particle control-point timelines",
            "particle": "particles/cp.json",
            "instanceoverride": {
                "alpha": {
                    "value": 0.75,
                    "animation": {
                        "c0": [keyframe(0, 0.75), keyframe(30, 0.25)],
                        "options": {"fps": 30, "length": 30, "mode": "loop"},
                    },
                },
                "controlpoint1": {
                    "value": "10 20 30",
                    "animation": {
                        "c0": [keyframe(0, 10), keyframe(30, 40)],
                        "c1": [keyframe(0, 20), keyframe(30, 50)],
                        "c2": [keyframe(0, 30), keyframe(30, 60)],
                        "options": {"fps": 30, "length": 30, "mode": "loop"},
                    },
                },
                "controlpointangle1": {
                    "value": "0 0 1",
                    "animation": {
                        "c0": [keyframe(0, 0), keyframe(30, 0)],
                        "c1": [keyframe(0, 0), keyframe(30, 0)],
                        "c2": [keyframe(0, 1), keyframe(30, 2)],
                        "options": {"fps": 30, "length": 30, "mode": "loop"},
                        "relative": True,
                    },
                },
                "controlpoint2": {
                    "value": "1 2 3",
                    "animation": {
                        "c0": [keyframe(0, 0), keyframe(30, 1)],
                        "options": {"fps": 30, "length": 30, "mode": "invalid"},
                    },
                },
            },
        },
    ],
}

SCENE_FIXTURE["objects"].append({
    "id": 70, "image": "models/user/renamed.json", "effects": [{
        "file": "effects/renamed/effect.json", "passes": [{
            "constantshadervalues": {name: case[0] for name, case in SHADER_VALUE_NUMERIC_CASES.items()}
        }]}]})
SCENE_FIXTURE["objects"][-1]["effects"][0]["passes"][0]["constantshadervalues"].update(
    SHADER_VALUE_NESTED_CASES)

SCENE_FIXTURE["objects"].extend([
    {"name": "invalid ID still occupies its authored index"},
    {
        "id": 71,
        "model": r"models\mat\first.mdl",
        "instance": {"constantshadervalues": {
            "metallic": {"user": "modelMetal", "value": 0.25},
            "roughness": {"user": "missingRough", "value": 0.4},
            "Alpha": {"user": "modelMetal", "value": 0.5},
        }},
        "futureLayerField": [None, {"enabled": True, "depth": 2}],
    },
    {
        "id": 72,
        "image": "models/mat/image.json",
        "sound": ["sounds/mat/b.ogg", "sounds/mat/a.ogg", "sounds/mat/b.ogg"],
        "instance": {"constantshadervalues": {"metallic": 0.61}},
    },
])

HARNESS_SOURCE = r'''
import Foundation

struct SceneTextDescriptor: Codable {
    let padding: Float
    init(padding: Float = 0) { self.padding = padding }
    static func parse(_ root: [String: Any], hdrEnabled: Bool = false) -> SceneTextDescriptor { .init() }
}

enum SceneTextGeometry {
    static func expandedSize(authoredSize: [Float]?, padding: Float) -> [Float]? {
        authoredSize
    }
}

struct SceneProject {
    let rootURL: URL
    let entryPath: String
    let userProperties: SceneUserPropertyCatalog
    var entryURL: URL { rootURL.appendingPathComponent(entryPath) }
}

enum HarnessError: Error { case missingFixture }

@main
enum Harness {
    static func containsObjectKey(
        _ value: SceneJSONValue?,
        _ key: String
    ) -> Bool {
        guard case let .object(fields) = value else { return false }
        return fields[key] != nil
    }

    static func containerProjectionFacts() -> [String: Bool] {
        let text = "Café / 雨"
        let signedZero = NSNumber(value: -0.0)
        let decimal = NSDecimalNumber(string: "0.375")
        let native: [String: Any] = [
            "items": [true, signedZero, decimal, NSNull(), text, [String: Any](), [Any]()] as [Any],
        ]
        let foundation = NSDictionary(dictionary: [
            "items": NSArray(array: [
                NSNumber(value: true), signedZero, decimal, NSNull(), text as NSString,
                NSDictionary(), NSArray(),
            ]),
        ])
        let expected = SceneJSONValue.object([
            "items": .array([.bool(true), .number(signedZero.doubleValue), .number(decimal.doubleValue),
                              .null, .string(text), .object([:]), .array([])]),
        ])
        let fromNative = SceneJSONValue(jsonObject: native)
        let fromFoundation = SceneJSONValue(jsonObject: foundation)
        var preservedScalars = true
        for result in [fromNative, fromFoundation] {
            guard case let .object(root)? = result, case let .array(values)? = root["items"],
                  values.count == 7, case let .number(zero) = values[1],
                  case let .string(rawText) = values[4] else {
                preservedScalars = false
                continue
            }
            preservedScalars = preservedScalars
                && zero.bitPattern == signedZero.doubleValue.bitPattern
                && rawText.utf8.elementsEqual(text.utf8)
        }
        let badKey = NSDictionary(object: "bad", forKey: NSNumber(value: 17))
        let badNested = ["items": [NSNull(), NSObject()] as [Any]]
        return [
            "nativeShape": fromNative == expected,
            "foundationShape": fromFoundation == expected,
            "scalarAndBytes": preservedScalars,
            "otherSwiftCollection": SceneJSONValue(jsonObject: ["ints": [2, 7]]) == .object([
                "ints": .array([.number(2), .number(7)]),
            ]),
            "rejectBadKey": SceneJSONValue(jsonObject: badKey) == nil,
            "rejectBadNestedValue": SceneJSONValue(jsonObject: badNested) == nil,
        ]
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw HarnessError.missingFixture }
        let sceneURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let catalog = SceneUserPropertyCatalog(definitions: [
            .init(key: "modelMetal", title: "Metal", kind: .slider, runtimeType: "slider",
                order: 0, index: nil, minimumValue: 0, maximumValue: 1, stepValue: nil,
                allowsFractionalValues: true, fractionalPrecision: nil, displayCondition: nil,
                defaultValue: .number(0.75), options: [])
        ])
        let loader = SceneDocumentLoader()
        let document = try loader.load(from: sceneURL, propertyCatalog: catalog)
        let objects = Dictionary(uniqueKeysWithValues: document.objects.map { ($0.id, $0) })

        var payload: [String: Any] = [:]
        payload["jsonContainerProjection"] = containerProjectionFacts()
        payload["authoredFutureDocumentField"] = containsObjectKey(
            document.authoredRoot,
            "futureDocumentField"
        )
        payload["matchedAuthoredValues"] = document.objects.map { object in
            guard case let .object(root) = document.authoredRoot,
                  case let .array(authored)? = root["objects"] else { return false }
            return authored.contains { entry in
                guard case let .object(fields) = entry,
                      fields["id"] == .number(Double(object.id)) else { return false }
                return entry == object.authoredValue
            }
        }.allSatisfy { $0 }
        payload["materialResources"] = document.referencedResourcePaths.filter {
            $0.contains("/mat/")
        }
        payload["materialScalars"] = [71, 72].map { id in
            objects[id]?.materialInstance?.scalarShaderValues?.mapValues { value in
                ["components": value.components ?? [],
                 "user": value.userBinding ?? "-"] as [String: Any]
            } ?? [:]
        }
        let mixedBytes = Data(#"{"objects":[{"id":-1,"name":"kept as authored"},false]}"#.utf8)
        let mixed = try loader.load(data: mixedBytes, sourcePath: "mixed.json")
        payload["mixedObjectsStayAuthored"] = mixed.objects.isEmpty
            && containsObjectKey(mixed.authoredRoot, "objects")
        let duplicateBytes = Data(#"{"objects":[{"id":7},{"id":-2},{"id":7},{"id":-2},{"id":7}]}"#.utf8)
        do {
            _ = try loader.load(data: duplicateBytes, sourcePath: "duplicates.json")
            payload["duplicateIDs"] = []
        } catch SceneDocumentLoader.LoadError.duplicateObjectIDs(let path, let ids) {
            payload["duplicateIDs"] = ids
            payload["duplicatePath"] = path
        }
        for (id, object) in objects {
            var entry: [String: Any] = [
                "timelineHosts": object.timelines.map { $0.host.rawValue },
                "timelineDiagnostics": object.timelineDiagnostics,
                "authoredFutureLayerField": containsObjectKey(
                    object.authoredValue,
                    "futureLayerField"
                ),
            ]
            entry["authoredFutureEffectField"] = object.effects.contains {
                containsObjectKey($0.authoredValue, "futureEffectField")
            }
            entry["authoredFuturePassField"] = object.effects
                .flatMap(\.passes)
                .contains {
                    containsObjectKey($0.authoredValue, "futurePassField")
                }
            entry["timelines"] = object.timelines.map { timeline in
                [
                    "host": timeline.host.rawValue,
                    "mode": timeline.animation.options.mode.rawValue,
                    "fps": timeline.animation.options.fps,
                    "length": timeline.animation.options.length,
                    "durationSeconds": timeline.animation.options.durationSeconds,
                    "startsPaused": timeline.animation.options.startsPaused,
                    "componentCount": timeline.animation.componentCount,
                    "isRelative": timeline.animation.isRelative,
                    "lastValues": timeline.animation.lanes.map { $0.last?.value ?? 0 },
                ]
            }
            entry["particleTimelines"] = object.particleTimelines.map { timeline in
                [
                    "host": timeline.hostLabel,
                    "componentCount": timeline.animation.componentCount,
                    "isRelative": timeline.animation.isRelative,
                ]
            }
            entry["particleTimelineDiagnostics"] = object.particleTimelineDiagnostics
            var constants: [String: Any] = [:]
            for effect in object.effects {
                for pass in effect.passes {
                    for (name, value) in pass.constantShaderValues {
                        var summary: [String: Any] = [
                            "valueKind": value.valueKind,
                            "rawValue": value.rawValue,
                            "hasComponents": value.components != nil,
                            "components": value.components ?? [],
                            "bindingKeys": value.bindingKeys,
                            "script": value.scriptSource ?? "-",
                            "userBinding": value.userBinding ?? "-",
                            "userValueKind": value.userValueKind?.rawValue ?? "-",
                        ]
                        let timelineFacts: [String: Any] = [
                            "hasTimeline": value.timeline != nil,
                            "mode": value.timeline?.options.mode.rawValue ?? "-",
                            "startsPaused": value.timeline?.options.startsPaused ?? false,
                            "durationSeconds": value.timeline?.options.durationSeconds ?? -1,
                            "diagnostics": value.timelineDiagnostics,
                        ]
                        summary.merge(timelineFacts) { _, latest in latest }
                        constants[name] = summary
                        if name == "nullUser" {
                            let encoded = try JSONEncoder().encode(value)
                            let decoded = try JSONDecoder().decode(
                                SceneDocument.ShaderValue.self,
                                from: encoded
                            )
                            payload["nullUserRoundTrip"] =
                                decoded.userValueKind?.rawValue ?? "-"
                        }
                    }
                }
            }
            entry["constants"] = constants
            payload["\(id)"] = entry
        }
        payload["nonfiniteArrayRejected"] =
            SceneDocumentLoader.shaderValue(from: [Double.infinity]).components == nil
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
'''


class SceneTimelineDocumentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = None
        if evidence := os.environ.get("MWX_SCENE_DOCUMENT_EVIDENCE"):
            Path(evidence).mkdir(parents=True, exist_ok=True)
            directory = Path(tempfile.mkdtemp(prefix="scene-timeline-doc-", dir=evidence))
        else:
            cls.temporary_directory = tempfile.TemporaryDirectory(prefix="mwx-scene-timeline-doc-")
            directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS_SOURCE, encoding="utf-8")
        scene = directory / "scene.json"
        scene.write_text(json.dumps(SCENE_FIXTURE), encoding="utf-8")
        binary = directory / "scene-timeline-doc"
        compilation = subprocess.run(
            [
                "swiftc",
                *(str(source) for source in SWIFT_SOURCES),
                str(harness),
                "-o",
                str(binary),
            ],
            capture_output=True,
            text=True,
        )
        (directory / "compile.stdout").write_text(compilation.stdout)
        (directory / "compile.stderr").write_text(compilation.stderr)
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary), str(scene)], check=True, capture_output=True, text=True
        )
        (directory / "run.stdout").write_text(completed.stdout)
        (directory / "run.stderr").write_text(completed.stderr)
        cls.result = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        if cls.temporary_directory is not None:
            cls.temporary_directory.cleanup()

    def test_swift_and_foundation_container_projection_preserves_shape_and_fallback(self):
        self.assertEqual(self.result["jsonContainerProjection"], {
            "nativeShape": True, "foundationShape": True, "scalarAndBytes": True,
            "otherSwiftCollection": True, "rejectBadKey": True, "rejectBadNestedValue": True,
        })

    def test_numeric_arrays_preserve_full_values_and_wrapper_metadata(self):
        values = self.result["70"]["constants"]
        assert_numeric_shader_values(self, values)
        self.assertEqual(values["wrappedVector"]["userValueKind"], "null")
        self.assertEqual(values["scriptArray"]["bindingKeys"], ["script", "scriptproperties", "value"])
        self.assertIn("update", values["scriptArray"]["script"])
        self.assertTrue(values["timelineArray"]["hasTimeline"])
        self.assertEqual(values["timelineArray"]["mode"], "loop")
        self.assertTrue(self.result["nonfiniteArrayRejected"])

    def test_existing_document_nested_scalar_and_string_scope_stays_local(self):
        values = self.result["70"]["constants"]
        self.assertEqual(values["nestedNumber"]["components"], [0.25])
        self.assertEqual(values["nestedString"]["components"], [0, 0.5, 1])
        for name in ("deepString", "nestedArray", "nestedBool"):
            self.assertFalse(values[name]["hasComponents"], name)

    def test_layer_alpha_timeline_is_retained(self) -> None:
        entry = self.result["10"]
        self.assertEqual(entry["timelineHosts"], ["alpha"])
        timeline = entry["timelines"][0]
        self.assertEqual(timeline["mode"], "loop")
        self.assertEqual(timeline["fps"], 30)
        self.assertAlmostEqual(timeline["durationSeconds"], 2.0)
        self.assertEqual(timeline["componentCount"], 1)
        self.assertFalse(timeline["isRelative"])

    def test_authored_document_and_layer_values_survive_resolution(self) -> None:
        self.assertTrue(self.result["authoredFutureDocumentField"])
        self.assertTrue(self.result["10"]["authoredFutureLayerField"])

    def test_loaded_material_fallbacks_and_authored_indices(self) -> None:
        self.assertTrue(self.result["matchedAuthoredValues"])
        self.assertTrue(self.result["mixedObjectsStayAuthored"])
        bound, plain = self.result["materialScalars"]
        self.assertEqual(bound["metallic"], {"components": [0.75], "user": "-"})
        self.assertAlmostEqual(bound["roughness"]["components"][0], 0.4)
        self.assertEqual(bound["roughness"]["user"], "-")
        self.assertEqual(bound["Alpha"]["user"], "modelMetal")
        self.assertAlmostEqual(plain["metallic"]["components"][0], 0.61)
        self.assertEqual(self.result["materialResources"],
                         ["models/mat/first.mdl", "models/mat/image.json",
                          "sounds/mat/a.ogg", "sounds/mat/b.ogg"])
        self.assertEqual(self.result["duplicateIDs"], [-2, 7])
        self.assertEqual(self.result["duplicatePath"], "duplicates.json")

    def test_vector_host_keeps_all_three_lanes_and_relative_flag(self) -> None:
        entry = self.result["20"]
        self.assertEqual(entry["timelineHosts"], ["angles"])
        timeline = entry["timelines"][0]
        self.assertEqual(timeline["mode"], "mirror")
        self.assertEqual(timeline["componentCount"], 3)
        self.assertTrue(timeline["isRelative"])
        self.assertAlmostEqual(timeline["lastValues"][2], TAU)

    def test_effect_constant_timeline_is_retained(self) -> None:
        constants = self.result["30"]["constants"]
        multiply = constants["multiply"]
        self.assertTrue(multiply["hasTimeline"])
        self.assertEqual(multiply["mode"], "single")
        self.assertTrue(multiply["startsPaused"])
        self.assertAlmostEqual(multiply["durationSeconds"], 1.0)
        self.assertEqual(multiply["diagnostics"], [])
        # 该 object 的 layer 级属性没有 animation
        self.assertEqual(self.result["30"]["timelineHosts"], [])
        self.assertTrue(self.result["30"]["authoredFutureEffectField"])
        self.assertTrue(self.result["30"]["authoredFuturePassField"])

    def test_user_bound_constant_is_not_mistaken_for_a_timeline(self) -> None:
        opacity = self.result["30"]["constants"]["opacity"]
        self.assertEqual(opacity["valueKind"], "binding")
        self.assertEqual(opacity["userBinding"], "opacity")
        self.assertFalse(opacity["hasTimeline"])
        self.assertEqual(opacity["diagnostics"], [])

    def test_shader_user_value_kind_distinguishes_null_nonnull_and_absent(self) -> None:
        constants = self.result["30"]["constants"]
        self.assertEqual(constants["nullUser"]["userValueKind"], "null")
        self.assertEqual(constants["numericUser"]["userValueKind"], "number")
        self.assertEqual(constants["missingUser"]["userValueKind"], "-")
        self.assertEqual(self.result["nullUserRoundTrip"], "null")

    def test_plain_scalar_host_produces_no_timeline(self) -> None:
        entry = self.result["40"]
        self.assertEqual(entry["timelineHosts"], [])
        self.assertEqual(entry["timelineDiagnostics"], [])

    def test_rejected_timeline_is_reported_not_silently_dropped(self) -> None:
        entry = self.result["50"]
        self.assertEqual(entry["timelineHosts"], [])
        self.assertEqual(entry["timelineDiagnostics"], ["alpha:unknownMode"])

    def test_particle_control_point_timelines_keep_host_identity_and_relative_flag(self) -> None:
        entry = self.result["60"]
        self.assertEqual(
            entry["particleTimelines"],
            [
                {"host": "alpha", "componentCount": 1, "isRelative": False},
                {"host": "controlpoint1", "componentCount": 3, "isRelative": False},
                {"host": "controlpointangle1", "componentCount": 3, "isRelative": True},
            ],
        )
        self.assertEqual(
            entry["particleTimelineDiagnostics"],
            ["instanceoverride.controlpoint2:unknownMode"],
        )


if __name__ == "__main__":
    unittest.main()
