#!/usr/bin/env python3
"""Real parser -> binding Program -> LiveState for nested script inputs."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_property_live_update_state import SOURCE_ROOT, SWIFT_SOURCES
from script.tests.support.scene_vector_vm_test_support import compile_vector_harness

ROOT = Path(__file__).resolve().parents[3]
FIXTURE = ROOT / "script/tests/fixtures/scene/SceneNestedPropertyBindingChecks.swift"
SOURCES = [*SWIFT_SOURCES,
           SOURCE_ROOT / "Format/SceneScriptBindingDefinition.swift",
           SOURCE_ROOT / "Systems/Properties/SceneUserPropertyDefinitionParser.swift",
           SOURCE_ROOT / "Systems/Script/SceneScriptPropertyInput.swift", FIXTURE]


WRAPPED_TRANSFORM_HARNESS = r'''
@main enum Harness {
    static func main() throws {
        let edits = [("origin", "horizontal", "height", 10), ("scale", "renamedWidth", "renamedHeight", 20)]
        var outcomes: [String: Bool] = [:]
        for (host, shared, height, layerID) in edits {
            let field: SceneDynamicLayerField = host == "origin" ? .origin : .scale
            let target = SceneDynamicTarget.layer(layerID: layerID, field: field)
            let body = """
                export var scriptProperties = createScriptProperties()
                    .addSlider({name:'first',value:0,min:0,max:1000})
                    .addSlider({name:'second',value:0,min:0,max:1000}).finish();
                export function update(renamedSeed) {
                    return {x:renamedSeed.x + scriptProperties.first,
                        y:renamedSeed.y + scriptProperties.second,z:renamedSeed.z};
                }
                """
            let wrapper: [String: Any] = ["value": "81 427 7", "user": shared, "script": body,
                "scriptproperties": ["first": ["user": shared, "value": 4],
                                     "second": ["user": height, "value": 6]]]
            let document: [String: Any] = ["objects": [["id": layerID, host: wrapper]]]
            let catalog = SceneUserPropertyDefinitionParser().parse(properties: [
                shared: ["type":"slider", "value":314, "min":0, "max":1000],
                height: ["type":"slider", "value":242, "min":0, "max":1000],
            ])
            let resolution = SceneUserPropertyDocumentResolver().resolve(root: document, catalog: catalog, overrides: [:])
            let authored = ((resolution.root["objects"] as? [[String: Any]])?.first?[host] as? [String: Any])?["value"] as? String
            let parsed = SceneScriptBindingIRParser.parse(document: document)
            let compiled = ScenePropertyBindingCompiler().compile(report: resolution.bindingReport, catalog: catalog)
            let seed: SceneDynamicValue = .vector3(81,427,7)
            outcomes[host + "-authored-seed"] = authored == "81 427 7"
                && parsed.bindings.count == 1 && parsed.diagnostics.isEmpty
                && compiled.diagnostics.isEmpty
                && compiled.program.definitions.first { $0.target == target }?.authoredValue == seed
            let descriptor = SceneRenderDescriptor(layers: [
                .init(id: layerID, layerIndex: 0, name: "renamed actor", visible: true,
                      originXYZ: host == "origin" ? [81,427,7] : [0,0,0],
                      scaleXYZ: host == "scale" ? [81,427,7] : [1,1,1], alpha: 1, effects: []),
            ])
            let domain = try SceneScriptQuickJSDomain()
            let projection = SceneScriptVectorProgram.project(descriptor: descriptor, scriptBindings: parsed.bindings)
            let vector = SceneScriptVectorProgram.compileNonPass(domain: domain, descriptor: descriptor,
                projection: projection, userPropertyDefinitions: catalog.definitions, generation: 1)
            let active = vector.activeLivePropertyInputTargets
            var state = ScenePropertyLiveUpdateState(program: compiled.program, effectiveValues: catalog.defaultValues,
                activeConsumerTargets: active, propertyDefinitions: catalog.definitions)
            outcomes[host + "-one-owner"] = vector.bindings.count == 1 && active.count == 3
                && projection.consumesUserProperty(key: shared, target: target, valueType: .vector3)
            let frame = SceneScriptFrameInput(timing: .init(wallDate: Date(), simulationFrameTime: 0.016, sceneTime: 1))
            func evaluate(_ expected: SIMD3<Double>, input: SceneDynamicValue? = nil,
                          effective: [String: SceneUserPropertyValue]? = nil) throws -> Bool {
                try domain.publishLayerSnapshot(.empty(frameIndex: state.revision), descriptor: descriptor)
                let result = vector.evaluate(inputs: [target: input ?? state.userValues[target] ?? seed],
                    effectivePropertyValues: effective ?? state.effectiveValues, frame: frame,
                    propertyRevision: effective == nil ? state.revision : nil)
                vector.finalizeLayerMutations(committing: true)
                let mutation = result.layerMutations.last { $0.layerID == layerID }
                return result.failures.isEmpty && (host == "origin" ? mutation?.origin : mutation?.scale) == expected
            }
            outcomes[host + "-first-callback"] = try evaluate(.init(628,556,314))
            let applied = state.apply(replacements: [shared: .number(418), height: .number(232)],
                changedPropertyKeys: [shared,height])
            outcomes[host + "-hot-input"] = try applied && state.revision == 1 && evaluate(.init(836,650,418))
            outcomes[host + "-independent-fallback"] = try evaluate(.init(85,433,7), input: seed, effective: [:])
        }
        let output = try JSONSerialization.data(withJSONObject: outcomes, options: [.sortedKeys])
        print(String(decoding: output, as: UTF8.self))
    }
}
'''


class SceneNestedPropertyBindingTests(unittest.TestCase):
    def test_nested_script_input_keeps_outer_key_live_and_rejects_neighbors(self) -> None:
        if shutil.which("swiftc") is None:
            self.skipTest("swiftc is unavailable")
        before = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                  for p in SOURCES}
        proof = os.environ.get("MWX_SCENE_PROPERTY_PROOF")
        with tempfile.TemporaryDirectory(prefix="mwx-nested-property-binding-") as temporary:
            binary = Path(temporary) / "nested-property-binding"
            command = ["swiftc", *(str(p) for p in SOURCES), "-o", str(binary)]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=90)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stderr)
            facts = json.loads(run.stdout)
        after = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                 for p in SOURCES}
        if proof:
            directory = Path(proof)
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "inputs.json").write_text(json.dumps(
                {"command": command, "before": before, "after": after}, indent=2) + "\n")
            (directory / "facts.json").write_text(json.dumps(facts, indent=2) + "\n")
            (directory / "compiler.log").write_text(compiled.stdout + compiled.stderr)
        self.assertEqual(before, after, "source input changed while focused gate ran")
        self.assertTrue(facts)
        self.assertEqual([name for name, passed in facts.items() if passed is not True], [])


    def test_named_outer_transform_slider_and_nested_inputs_reach_quickjs(self) -> None:
        if shutil.which("swiftc") is None or shutil.which("clang") is None:
            self.skipTest("Swift and Clang are required")
        with tempfile.TemporaryDirectory(prefix="mwx-scripted-transform-slider-") as temporary:
            binary = compile_vector_harness(
                Path(temporary), WRAPPED_TRANSFORM_HARNESS, "scripted-transform-slider",
                extra_swift_sources=tuple(SOURCE_ROOT / "Systems/Properties" / name for name in (
                    "SceneUserPropertyDefinitionParser.swift", "SceneUserPropertyResolver.swift",
                    "ScenePropertyLiveUpdateState.swift",
                )), whole_module_optimization=True,
            )
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stderr)
            facts = json.loads(run.stdout)
        self.assertEqual(len(facts), 10)
        self.assertEqual([name for name, passed in facts.items() if passed is not True], [])


if __name__ == "__main__":
    unittest.main()
