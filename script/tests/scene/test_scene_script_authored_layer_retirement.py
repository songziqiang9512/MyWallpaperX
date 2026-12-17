"""Real shared VM authored destroy admission and selective owner lifecycle."""
from __future__ import annotations

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.support.scene_vector_vm_test_support import compile_vector_harness
from . import test_scene_default_2d_camera_inputs as camera_fixture


HARNESS = r'''
import Foundation

private let controller = SceneDynamicTarget.layer(layerID: 10, field: .visibility)
private let victimAlpha = SceneDynamicTarget.layer(layerID: 20, field: .alpha)
private let victimText = SceneDynamicTarget.text(layerID: 20, field: .content)
private let victimOrigin = SceneDynamicTarget.layer(layerID: 20, field: .origin)
private let liveAlpha = SceneDynamicTarget.layer(layerID: 40, field: .alpha)

private func frame(_ time: Double) -> SceneScriptFrameInput {
    .init(timing: .init(wallDate: Date(timeIntervalSince1970: time),
        simulationFrameTime: 0.1, sceneTime: time))
}

private func descriptor(child: Bool = false, grandchild: Bool = false,
                        renamed: Bool = false) -> SceneRenderDescriptor {
    let labels = renamed ? ["driver-alt", "parent-alt", "cursor-alt", "peer-alt", "child-alt", "grand-alt"]
        : ["controller", "victim", "cursor", "live", "child", "grandchild"]
    var objects: [[String: Any]] = [
        ["id": 10, "name": labels[0], "image": "models/owned.json", "origin": "0 0 0"],
        ["id": 20, "name": labels[1], "text": "ready", "origin": "100 50 0",
            "font": "systemfont_arial", "pointsize": 32],
        ["id": 30, "name": labels[2], "image": "models/owned.json", "origin": "0 0 0"],
        ["id": 40, "name": labels[3], "image": "models/owned.json", "origin": "0 0 0"],
    ]
    if child { objects.append(["id": 21, "name": labels[4], "parent": 20,
        "image": "models/owned.json", "origin": "7 9 0"]) }
    if grandchild { objects.append(["id": 22, "name": labels[5], "parent": 21,
        "image": "models/owned.json", "origin": "3 4 0"]) }
    for index in objects.indices {
        objects[index]["size"] = "100 100"
        objects[index]["visible"] = true
        objects[index]["alpha"] = 1
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let url = directory.appendingPathComponent("owned-retirement-scene.json")
    let root: [String: Any] = ["version": 3, "general": ["orthogonalprojection":
        ["width": 640, "height": 480]], "objects": objects]
    try! JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]).write(to: url)
    let document = try! SceneDocumentLoader().load(from: url)
    return SceneRenderDescriptorBuilder().build(
        project: SceneProject(rootURL: directory, entryPath: url.lastPathComponent, userProperties: .empty), sceneDocument: document,
        assetCatalog: SceneAssetCatalog(models: [], materials: [], effectDefinitions: [],
            effectDefinitionDiagnostics: [], shaderReferences: [], textureReferences: []),
        resourceReferences: SceneResourceReferenceIndex(missingReferences: [],
            builtInReferenceCount: 0, runtimeProvidedReferenceCount: 0),
        capabilityProfile: SceneCapabilityProfile(firstStageRendererGaps: []))!
}

private func binding(_ source: String, _ id: Int, _ index: Int,
                     _ field: String, _ seed: SceneJSONValue,
                     _ type: SceneScriptBindingValueType) -> SceneScriptBindingIR {
    .init(source: source, owner: .init(kind: .object, objectIndex: index,
        objectID: id, effectIndex: nil, effectID: nil, passIndex: nil, passID: nil),
        targetPath: [.key("objects"), .index(index), .key(field)], properties: [:],
        authoredValue: seed, valueType: type, wrapperKeys: ["script", "value"])
}

private func make(_ d: SceneRenderDescriptor, _ bindings: [SceneScriptBindingIR]) throws
    -> SceneScriptQuickJSProgramCandidate {
    return try .compile(authoredDescriptor: d, runtimeDescriptor: d, scriptBindings: bindings,
        vectorProjection: SceneScriptVectorProgram.project(descriptor: d, scriptBindings: bindings),
        userPropertyDefinitions: [], timelineTargets: [], scalarExcludedTargets: [],
        stringExcludedTargets: [], admittedVectorPassTargets: [], generation: 1)
}

private func finish(_ c: SceneScriptQuickJSProgramCandidate, accepted: Bool = true,
                    rejected: Set<SceneDynamicTarget> = []) {
    c.vectorProgram.finalizeLayerMutations(committing: accepted, rejectedOwnerTargets: rejected)
    c.scalarProgram.finalizeLayerMutations(committing: accepted, rejectedOwnerTargets: rejected)
    c.stringProgram.finalizeLayerMutations(committing: accepted, rejectedOwnerTargets: rejected)
    c.cursorProgram.finalizeLayerMutations(committing: accepted, rejectedOwnerTargets: rejected)
}

private func cursor(_ c: SceneScriptQuickJSProgramCandidate, time: Double = 0,
                    down: Bool = false) -> SceneScriptCursorFrameResult {
    let hits = Dictionary(uniqueKeysWithValues: [20, 30].map {
        ($0, SceneScriptCursorHit(layerID: $0, worldPosition: .zero, localPosition: .zero))
    })
    return c.cursorProgram.dispatch(batch: .init(samples: [
        .init(hits: hits, pointerPosition: .zero, primaryButtonIsDown: down),
    ], overflowed: false), frame: frame(time), userPropertiesJSON: "{}")
}

private func quiet(_ outcomes: [SceneScriptOwnerTeardownOutcome]) -> Bool {
    outcomes.allSatisfy { $0.snapshot.isQuiescent && $0.snapshot.teardownStarted
        && $0.snapshot.destroyCallbackCount == 1 }
}

private func branchRetirementChecks() throws -> [String: Bool] {
    var facts: [String: Bool] = [:]
    let branch = descriptor(child: true, grandchild: true)
    let liveVisibility = SceneDynamicTarget.layer(layerID: 40, field: .visibility)
    func program(_ d: SceneRenderDescriptor, _ body: String) throws -> SceneScriptQuickJSProgramCandidate {
        try make(d, [
            binding("export function update(v){\(body)return v;}",
                10, 0, "visible", .bool(true), .boolean),
            binding("export function update(v){thisLayer.alpha=.61;return v;}",
                40, 3, "visible", .bool(true), .boolean),
        ])
    }
    func evaluate(_ c: SceneScriptQuickJSProgramCandidate, _ time: Double = 0) -> SceneScriptVectorFrameResult {
        c.vectorProgram.evaluate(inputs: [controller: .bool(true), liveVisibility: .bool(true)],
            effectivePropertyValues: [:], frame: frame(time))
    }
    func topology(_ d: SceneRenderDescriptor) -> SceneScriptDynamicLayerRuntime {
        .init(descriptor: d, authoredMutationLayerIDs: Set(d.layers.map(\.id)))
    }
    let complete = "thisScene.destroyLayer('victim');thisScene.destroyLayer('child');thisScene.destroyLayer('grandchild');"
    for (label, body) in [
        ("parent-first", complete),
        ("child-first", "thisScene.destroyLayer('grandchild');thisScene.destroyLayer('child');thisScene.destroyLayer('victim');"),
    ] {
        let c = try program(branch, body), runtime = topology(branch)
        let result = evaluate(c), plan = runtime.preflightOwnerEffects(result.ownerEffects)
        facts["\(label)-VM-and-admission"] = result.failures.isEmpty && plan.rejectedOwners.isEmpty
        facts["\(label)-preflight-is-deferred"] = runtime.snapshot().destroyedAuthoredLayerIDs.isEmpty
        finish(c)
        runtime.commit(plan.layerPlan)
        let snapshot = runtime.snapshot()
        facts["\(label)-complete-branch-committed"] = snapshot.destroyedAuthoredLayerIDs == [20, 21, 22]
            && Set(snapshot.renderOrderLayerIDs) == [10, 30, 40]
            && snapshot.authoredLayerValues[liveAlpha] == .scalar(0.61)
        let duplicate = topology(branch)
        if case .failure = duplicate.apply(result.layerMutations + result.layerMutations) {
            facts["\(label)-duplicate-batch-rejected"] = duplicate.snapshot().destroyedAuthoredLayerIDs.isEmpty
        } else { facts["\(label)-duplicate-batch-rejected"] = false }
    }

    for (label, body, retired) in [
        ("parent-only", "thisScene.getLayer('child').alpha=.42;thisScene.destroyLayer('victim');", Set([20])),
        ("parent-and-child", "thisScene.destroyLayer('victim');thisScene.destroyLayer('child');", Set([20, 21])),
        ("child-only", "thisScene.destroyLayer('child');", Set([21])),
        ("grandchild-only", "thisScene.destroyLayer('grandchild');", Set([22])),
    ] {
        let c = try program(branch, body), runtime = topology(branch)
        let result = evaluate(c), plan = runtime.preflightOwnerEffects(result.ownerEffects)
        facts["\(label)-exact-request-admitted"] = result.failures.isEmpty && plan.rejectedOwners.isEmpty
            && Set(result.layerMutations.filter { $0.kind == .destroy }.map(\.layerID)) == retired
        facts["\(label)-candidate-does-not-publish"] = runtime.snapshot().destroyedAuthoredLayerIDs.isEmpty
        finish(c)
        runtime.commit(plan.layerPlan)
        let snapshot = runtime.snapshot(), projected = branch.applying(snapshot)
        facts["\(label)-retires-only-requested"] = snapshot.destroyedAuthoredLayerIDs == retired
            && projected.renderOrderLayerIDs == branch.renderOrderLayerIDs.filter { !retired.contains($0) }
            && Set(projected.layers.map(\.id)) == Set(branch.layers.map(\.id)).subtracting(retired)
        let byID = Dictionary(uniqueKeysWithValues: projected.layers.map { ($0.id, $0) })
        if label == "parent-only" {
            facts["parent-only-child-write-survives"] = snapshot.authoredLayerValues[
                .layer(layerID: 21, field: .alpha)] == .scalar(0.42)
            facts["parent-only-detaches-local-not-world"] = byID[21]?.parentID == nil
                && projected.rootLayerIDs.contains(21) && byID[21]?.originXYZ == [7, 9, 0]
                && byID[22]?.parentID == 21 && byID[21]?.childLayerIDs == [22]
        } else if label == "parent-and-child" || label == "child-only" {
            facts["\(label)-grandchild-becomes-root"] = byID[22]?.parentID == nil
                && projected.rootLayerIDs.contains(22) && byID[22]?.originXYZ == [3, 4, 0]
                && (byID[20] == nil || byID[20]?.childLayerIDs.isEmpty == true)
        } else {
            facts["grandchild-only-ancestors-unchanged"] = byID[21]?.parentID == 20
                && byID[20]?.childLayerIDs == [21] && byID[21]?.childLayerIDs.isEmpty == true
        }
    }
    for (label, body) in [
        ("unknown-descendant", "thisScene.destroyLayer('victim');thisScene.destroyLayer('absent');"),
        ("invalid-nonparent-write", "thisScene.destroyLayer('victim');thisScene.getLayer('cursor').alpha=NaN;"),
        ("throw-after-complete", complete + "throw Error('rollback');"),
    ] {
        let c = try program(branch, body), runtime = topology(branch)
        let result = evaluate(c), plan = runtime.preflightOwnerEffects(result.ownerEffects)
        let rejected = Set(plan.rejectedOwners.compactMap(\.ownerTarget))
        facts["\(label)-owner-rejected"] = result.failures[controller] != nil || rejected.contains(controller)
        finish(c, rejected: rejected)
        runtime.commit(plan.layerPlan)
        facts["\(label)-no-retirement-and-healthy-peer"] = runtime.snapshot().destroyedAuthoredLayerIDs.isEmpty
            && runtime.snapshot().authoredLayerValues[liveAlpha] == .scalar(0.61)
            && result.values[liveVisibility] == .bool(true)
    }

    // Authored handles remain readable until the common barrier. A later
    // setter does not revive the layer: the existing C journal normalizes a
    // destroyed record to a fieldless destroy, so destruction wins.
    let writeAfterDelete = try program(branch,
        complete + "thisScene.getLayer('victim').alpha=.3;")
    let writeRuntime = topology(branch), writeResult = evaluate(writeAfterDelete)
    let writePlan = writeRuntime.preflightOwnerEffects(writeResult.ownerEffects)
    facts["write-after-delete-destroy-wins"] = writeResult.failures.isEmpty
        && writePlan.rejectedOwners.isEmpty
        && writeResult.layerMutations.contains {
            $0.layerID == 20 && $0.kind == .destroy && $0.fields.isEmpty
        }
    finish(writeAfterDelete)
    writeRuntime.commit(writePlan.layerPlan)
    facts["write-after-delete-no-value-residue"] = writeRuntime.snapshot().destroyedAuthoredLayerIDs == [20, 21, 22]
        && writeRuntime.snapshot().authoredLayerValues[victimAlpha] == nil
        && writeRuntime.snapshot().authoredLayerValues[liveAlpha] == .scalar(0.61)

    // Actual parent links must remain authoritative even if the descriptor's
    // child list is incomplete. This branch request deliberately omits22.
    var unlisted = branch
    unlisted.layers[4].childLayerIDs = []
    let unlistedProgram = try program(unlisted,
        "thisScene.destroyLayer('victim');thisScene.destroyLayer('child');")
    let unlistedRuntime = topology(unlisted), unlistedResult = evaluate(unlistedProgram)
    let unlistedPlan = unlistedRuntime.preflightOwnerEffects(unlistedResult.ownerEffects)
    facts["unlisted-live-grandchild-admitted"] = unlistedResult.failures.isEmpty
        && unlistedPlan.rejectedOwners.isEmpty
    finish(unlistedProgram)
    unlistedRuntime.commit(unlistedPlan.layerPlan)
    let unlistedProjected = unlisted.applying(unlistedRuntime.snapshot())
    facts["unlisted-grandchild-detaches-by-parent-identity"] =
        unlistedProjected.layers.first { $0.id == 22 }?.parentID == nil
        && unlistedProjected.rootLayerIDs.contains(22)

    // A downstream admission failure cannot publish the already validated
    // complete branch's tombstones or suppress an unrelated owner's write.
    let lateProgram = try program(branch, complete), lateRuntime = topology(branch)
    let lateResult = evaluate(lateProgram)
    let late = lateRuntime.preflightOwnerEffectsToFixedPoint(lateResult.ownerEffects,
        rejectingExternally: { _, _ in [controller] })
    facts["late-rejection-is-deferred"] = lateRuntime.snapshot().destroyedAuthoredLayerIDs.isEmpty
        && late.externallyRejectedOwners == [controller]
    finish(lateProgram, rejected: late.externallyRejectedOwners)
    lateRuntime.commit(late.admission.layerPlan)
    facts["late-rejection-preserves-peer"] = lateRuntime.snapshot().destroyedAuthoredLayerIDs.isEmpty
        && lateRuntime.snapshot().authoredLayerValues[liveAlpha] == .scalar(0.61)

    let pair = descriptor(child: true)
    let split = try make(pair, [
        binding("export function update(v){thisScene.destroyLayer('child');return v;}",
            10, 0, "visible", .bool(true), .boolean),
        binding("export function update(v){thisScene.destroyLayer('victim');return v;}",
            40, 3, "visible", .bool(true), .boolean),
    ])
    let splitRuntime = topology(pair), splitResult = evaluate(split)
    let splitPlan = splitRuntime.preflightOwnerEffects(splitResult.ownerEffects)
    facts["cross-owner-independent-deletes-admitted"] = splitResult.failures.isEmpty
        && splitPlan.rejectedOwners.isEmpty
    finish(split)
    splitRuntime.commit(splitPlan.layerPlan)
    facts["cross-owner-only-explicit-targets-commit"] = splitRuntime.snapshot().destroyedAuthoredLayerIDs == [20, 21]
        && splitRuntime.snapshot().renderOrderLayerIDs == [10, 30, 40]

    let sequential = try make(pair, [binding("""
        export function update(v) {
            thisScene.destroyLayer(engine.runtime < 1 ? 'child' : 'victim'); return v;
        }
        """, 10, 0, "visible", .bool(true), .boolean)])
    let sequentialRuntime = topology(pair)
    let childResult = evaluate(sequential), childPlan = sequentialRuntime.preflightOwnerEffects(childResult.ownerEffects)
    finish(sequential)
    sequentialRuntime.commit(childPlan.layerPlan)
    let parentResult = evaluate(sequential, 2), parentPlan = sequentialRuntime.preflightOwnerEffects(parentResult.ownerEffects)
    facts["committed-child-tombstone-allows-parent"] = childPlan.rejectedOwners.isEmpty
        && sequentialRuntime.snapshot().destroyedAuthoredLayerIDs == [21]
        && parentResult.failures.isEmpty && parentPlan.rejectedOwners.isEmpty
    finish(sequential)
    sequentialRuntime.commit(parentPlan.layerPlan)
    facts["later-cadence-parent-commits"] = sequentialRuntime.snapshot().destroyedAuthoredLayerIDs == [20, 21]
        && !sequentialRuntime.snapshot().renderOrderLayerIDs.contains(20)
    return facts
}

private func detachedLifetimeChecks() throws -> [String: Bool] {
    var facts: [String: Bool] = [:]
    for renamed in [false, true] {
        let d = descriptor(child: true, grandchild: true, renamed: renamed)
        let parent = renamed ? "parent-alt" : "victim"
        let child = renamed ? "child-alt" : "child"
        let grand = renamed ? "grand-alt" : "grandchild"
        let source = """
            let childHandle,grandHandle,removed=false;
            export function init(){childHandle=thisScene.getLayer('\(child)');grandHandle=thisScene.getLayer('\(grand)');}
            export function update(v){
                if(!removed){removed=true;thisScene.destroyLayer('\(parent)');return true;}
                const c=thisScene.getLayer('\(child)'),g=thisScene.getLayer('\(grand)');
                if(thisScene.getLayer('\(parent)')!==null||c.id!==21||g.id!==22||childHandle.id!==21||grandHandle.id!==22)throw Error('selective identity');
                if(c.getParent()!==undefined||childHandle.getParent()!==undefined||g.getParent().id!==21||grandHandle.getParent().id!==21)throw Error('parent relationships');
                if(c.getChildren().length!==1||c.getChildren()[0].id!==22||g.getChildren().length!==0)throw Error('children');
                if(c.origin.x!==7||c.origin.y!==9||g.origin.x!==3||g.origin.y!==4)throw Error('local changed');
                if(shared.parentDestroyed!==1||shared.childDestroyed||shared.grandDestroyed)throw Error('lifetime');
                return true;
            }
            """
        let childAlpha = SceneDynamicTarget.layer(layerID: 21, field: .alpha)
        let grandAlpha = SceneDynamicTarget.layer(layerID: 22, field: .alpha)
        let c = try make(d, [
            binding(source, 10, 0, "visible", .bool(true), .boolean),
            binding("let n=0;export function update(v){return ++n/10;}export function destroy(){shared.parentDestroyed=(shared.parentDestroyed||0)+1;}",
                20, 1, "alpha", .number(1), .number),
            binding("let n=0;export function update(v){return ++n/10;}export function destroy(){shared.childDestroyed=true;}",
                21, 4, "alpha", .number(1), .number),
            binding("let n=0;export function update(v){return ++n/10;}export function destroy(){shared.grandDestroyed=true;}",
                22, 5, "alpha", .number(1), .number),
            binding("let n=0;export function update(v){return ++n/10;}",
                40, 3, "alpha", .number(1), .number),
        ])
        let scalarInputs: [SceneDynamicTarget: SceneDynamicValue] = [victimAlpha: .scalar(1),
            childAlpha: .scalar(1), grandAlpha: .scalar(1), liveAlpha: .scalar(1)]
        let firstScalar = c.scalarProgram.evaluate(inputs: scalarInputs, frame: frame(0))
        let first = c.vectorProgram.evaluate(inputs: [controller: .bool(true)],
            effectivePropertyValues: [:], frame: frame(0))
        let runtime = SceneScriptDynamicLayerRuntime(descriptor: d, authoredMutationLayerIDs: Set(d.layers.map(\.id)))
        let plan = runtime.preflightOwnerEffects(first.ownerEffects)
        finish(c)
        runtime.commit(plan.layerPlan)
        let projected = d.applying(runtime.snapshot())
        let prefix = renamed ? "renamed" : "original"
        facts["\(prefix)-first-callbacks-and-commit"] = first.failures.isEmpty && firstScalar.failures.isEmpty
            && plan.rejectedOwners.isEmpty && runtime.snapshot().destroyedAuthoredLayerIDs == [20]
            && Set(firstScalar.values.keys) == Set(scalarInputs.keys)
        let retired = c.scalarProgram.retire(layerIDs: [20], frame: frame(0), userPropertiesJSON: "{}")
            + c.vectorProgram.retire(layerIDs: [20], frame: frame(0), userPropertiesJSON: "{}")
            + c.stringProgram.retire(layerIDs: [20], frame: frame(0), userPropertiesJSON: "{}")
            + c.cursorProgram.retire(layerIDs: [20], frame: frame(0), userPropertiesJSON: "{}")
        facts["\(prefix)-only-parent-owner-retires"] = retired.count == 1 && quiet(retired)
        try c.domain!.publishLayerSnapshot(.empty(frameIndex: 2), descriptor: d,
            destroyedAuthoredLayerIDs: runtime.snapshot().destroyedAuthoredLayerIDs)
        let second = c.scalarProgram.evaluate(inputs: scalarInputs, frame: frame(1))
        let observer = c.vectorProgram.evaluate(inputs: [controller: .bool(true)],
            effectivePropertyValues: [:], frame: frame(1))
        facts["\(prefix)-live-child-grandchild-peer-clocks"] = second.failures.isEmpty
            && Set(second.values.keys) == [childAlpha, grandAlpha, liveAlpha]
            && second.values[childAlpha] == .scalar(0.2) && second.values[grandAlpha] == .scalar(0.2)
            && second.values[liveAlpha] == .scalar(0.2)
        facts["\(prefix)-VM-relations-handles-local-values"] = observer.failures.isEmpty
            && observer.values[controller] == .bool(true)
        let worlds = SceneLayerWorldFrameResolver.compute(descriptor: projected,
            byID: Dictionary(uniqueKeysWithValues: projected.layers.map { ($0.id, $0) }))
        facts["\(prefix)-projected-world-keeps-local-not-parent-world"] =
            worlds[21]?.columns.3.x == 7 && worlds[22]?.columns.3.x == 10
        finish(c)
    }
    let d = descriptor(child: true, grandchild: true)
    let retry = try make(d, [binding("export function update(v){thisScene.destroyLayer('victim');return true;}",
        10, 0, "visible", .bool(true), .boolean)])
    let runtime = SceneScriptDynamicLayerRuntime(descriptor: d, authoredMutationLayerIDs: Set(d.layers.map(\.id)))
    let first = retry.vectorProgram.evaluate(inputs: [controller: .bool(true)],
        effectivePropertyValues: [:], frame: frame(0))
    let rejected = runtime.preflightOwnerEffectsToFixedPoint(first.ownerEffects,
        rejectingExternally: { _, _ in [controller] })
    finish(retry, accepted: false)
    facts["retry-first-commit-rejection-is-read-only"] = rejected.externallyRejectedOwners == [controller]
        && runtime.snapshot().destroyedAuthoredLayerIDs.isEmpty
    let next = retry.vectorProgram.evaluate(inputs: [controller: .bool(true)],
        effectivePropertyValues: [:], frame: frame(1))
    let accepted = runtime.preflightOwnerEffects(next.ownerEffects)
    facts["retry-VM-journal-and-admission"] = next.failures.isEmpty && accepted.rejectedOwners.isEmpty
        && next.layerMutations.filter { $0.kind == .destroy }.map(\.layerID) == [20]
    finish(retry)
    runtime.commit(accepted.layerPlan)
    facts["retry-only-parent-commits"] = runtime.snapshot().destroyedAuthoredLayerIDs == [20]
        && d.applying(runtime.snapshot()).rootLayerIDs.contains(21)
    return facts
}

@main enum Harness {
    static func main() throws {
        var out: [String: Any] = [:]
        out["branchRetirement"] = try branchRetirementChecks()
        out["detachedLifetime"] = try detachedLifetimeChecks()
        // Name, handle and authored order resolve one target, while the
        // controller's Boolean stays true and lookup remains deferred.
        var forms: [[String: Any]] = []
        for argument in ["'victim'", "thisScene.getLayerByID(20)", "1"] {
            let source = """
                export function update(value) {
                    if (thisScene.destroyLayer(\(argument)) !== true) throw new Error('result');
                    if (thisScene.getLayerByID(20) === null) throw new Error('early removal');
                    return true;
                }
                """
            let c = try make(descriptor(), [binding(source, 10, 0, "visible", .bool(true), .boolean)])
            let result = c.vectorProgram.evaluate(inputs: [controller: .bool(true)],
                effectivePropertyValues: [:], frame: frame(0))
            let topology = SceneScriptDynamicLayerRuntime(descriptor: descriptor(),
                authoredMutationLayerIDs: [10, 20, 30, 40])
            let plan = topology.preflightOwnerEffects(result.ownerEffects)
            forms.append(["failures": result.failures.count, "controller": result.values[controller] == .bool(true),
                "destroyIDs": result.layerMutations.filter { $0.kind == .destroy }.map(\.layerID),
                "deferred": topology.snapshot().destroyedAuthoredLayerIDs.isEmpty,
                "admitted": plan.rejectedOwners.isEmpty])
            finish(c)
            topology.commit(plan.layerPlan)
            forms[forms.count - 1]["committed"] = topology.snapshot().destroyedAuthoredLayerIDs == [20]
        }
        out["forms"] = forms

        // A JavaScript exception retracts the whole delete/write journal;
        // healthy peer output remains usable in that same VM.
        let throwing = try make(descriptor(), [
            binding("export function update(v){thisScene.getLayer('victim').alpha=.2;thisScene.destroyLayer('victim');throw new Error('reject');}",
                10, 0, "visible", .bool(true), .boolean),
            binding("export function update(v){return .7;}", 40, 3, "alpha", .number(1), .number),
        ])
        let failed = throwing.vectorProgram.evaluate(inputs: [controller: .bool(true)],
            effectivePropertyValues: [:], frame: frame(0))
        let peer = throwing.scalarProgram.evaluate(inputs: [liveAlpha: .scalar(1)], frame: frame(0))
        out["throw"] = ["exception": failed.failures[controller]?.code == "exception",
            "emptyJournal": failed.layerMutations.isEmpty, "healthy": peer.values[liveAlpha] == .scalar(0.7)]
        finish(throwing, rejected: [controller])

        // Parent-only removal is a typed admission; its live child is not retired.
        let childDescriptor = descriptor(child: true)
        let parentDelete = try make(childDescriptor, [
            binding("export function update(v){thisScene.destroyLayer('victim');return true;}",
                10, 0, "visible", .bool(true), .boolean),
        ])
        let parentResult = parentDelete.vectorProgram.evaluate(inputs: [controller: .bool(true)],
            effectivePropertyValues: [:], frame: frame(0))
        let childTopology = SceneScriptDynamicLayerRuntime(descriptor: childDescriptor,
            authoredMutationLayerIDs: [10, 20, 21, 30, 40])
        let accepted = childTopology.preflightOwnerEffects(parentResult.ownerEffects)
        out["children"] = parentResult.failures.isEmpty && accepted.rejectedOwners.isEmpty
            && !accepted.admittedEffects.isEmpty && childTopology.snapshot().destroyedAuthoredLayerIDs.isEmpty
        finish(parentDelete)
        childTopology.commit(accepted.layerPlan)
        out["childrenCommitted"] = childTopology.snapshot().destroyedAuthoredLayerIDs == [20]
            && childDescriptor.applying(childTopology.snapshot()).rootLayerIDs.contains(21)

        let valueDomain = try SceneScriptQuickJSDomain()
        try valueDomain.configureLayerCatalog(descriptor())
        let valueOnly = try SceneScriptValueOwner(domain: valueDomain,
            source: "export function update(v){thisScene.destroyLayer('victim');return v;}",
            target: controller, valueType: .bool, effectNames: [], generation: 1, budget: .default)
        let valueOnlyResult = valueOnly.evaluate(input: .bool(true), frame: frame(0),
            scriptPropertiesJSON: "{}", userPropertiesJSON: "{}", expectedGeneration: 1, interruptBudget: nil)
        if case .failure(.exception) = valueOnlyResult { out["valueOnly"] = true }
        else { out["valueOnly"] = false }

        // Initialize timer/update/cursor work for three borrowed value owners
        // and one standalone cursor owner. Destroy callback writes are cleanup
        // only, including attempts to delete a healthy authored peer.
        let interval = "engine.setInterval(()=>{thisScene.getLayer('live').alpha=.2;},100);"
        let destroy = "export function destroy(){thisScene.destroyLayer('live');throw new Error('cleanup');}"
        let c = try make(descriptor(), [
            binding("export function init(v){\(interval)return v;}export function update(v){return v;}export function cursorDown(e){thisLayer.alpha=.3;}\(destroy)",
                20, 1, "alpha", .number(1), .number),
            binding("export function init(v){\(interval)return v;}export function update(v){return v;}export function cursorDown(e){thisLayer.text='event';}\(destroy)",
                20, 1, "text", .string("ready"), .string),
            binding("export function init(v){\(interval)return v;}export function update(v){return v;}export function cursorDown(e){thisLayer.origin=new Vec3(1,0,0);}\(destroy)",
                20, 1, "origin", .string("100 50 0"), .string),
            binding("let n=0;export function init(v){engine.setInterval(()=>n++,100);return v;}export function update(v){return n/10;}",
                40, 3, "alpha", .number(1), .number),
        ])
        let standaloneOwner = try SceneScriptValueOwner(domain: c.domain!,
            source: "export function cursorDown(e){\(interval)thisLayer.alpha=.4;}\(destroy)",
            target: .layer(layerID: 30, field: .origin), effectNames: [], generation: 1, budget: .default)
        let standalone = SceneScriptCursorProgram(bindings: [.init(layerID: 30, authoredOrdinal: 100,
            owner: standaloneOwner, events: standaloneOwner.exportedCursorEvents, ownsOwner: true,
            scriptProperties: [:], ownerSeedValue: nil)], generation: 1)
        let standaloneBatch = SceneScriptCursorFrameBatch(samples: [
            .init(hits: [30: .init(layerID: 30, worldPosition: .zero, localPosition: .zero)],
                pointerPosition: .zero, primaryButtonIsDown: true),
        ], overflowed: false)
        let initialStandalone = standalone.dispatch(batch: standaloneBatch, frame: frame(0), userPropertiesJSON: "{}")
        let initialCursor = cursor(c, down: true)
        let initialVector = c.vectorProgram.evaluate(inputs: [victimOrigin: .vector3(100, 50, 0)],
            effectivePropertyValues: [:], frame: frame(0))
        let initialScalar = c.scalarProgram.evaluate(inputs: [victimAlpha: .scalar(1), liveAlpha: .scalar(1)], frame: frame(0))
        let initialString = c.stringProgram.evaluate(inputs: [victimText: .string("ready")], frame: frame(0))
        out["initialized"] = initialStandalone.failures.isEmpty && initialCursor.failures.isEmpty && initialVector.failures.isEmpty
            && initialScalar.failures.isEmpty && initialString.failures.isEmpty
            && initialVector.layerMutations.contains {
                $0.layerID == 20 && $0.fields.contains(.origin) && $0.origin == SIMD3(100, 50, 0)
            }
        finish(c)
        standalone.finalizeLayerMutations(committing: true)
        let standaloneEdges = standalone.edgeStateSnapshot()
        let standaloneTimers = standalone.timerFrameStateSnapshot()
        let edges = c.cursorProgram.edgeStateSnapshot()
        let scalarTimers = c.scalarProgram.timerFrameStateSnapshot()
        let stringTimers = c.stringProgram.timerFrameStateSnapshot()
        let vectorTimers = c.vectorProgram.timerFrameStateSnapshot()
        let cursorTimers = c.cursorProgram.timerFrameStateSnapshot()
        let borrowed = c.cursorProgram.bindings.filter { !$0.ownsOwner && $0.layerID == 20 }.count
        let cursorOutcomes = c.cursorProgram.retire(layerIDs: [20, 30], frame: frame(0), userPropertiesJSON: "{}")
            + standalone.retire(layerIDs: [20, 30], frame: frame(0), userPropertiesJSON: "{}")
        let scalarOutcomes = c.scalarProgram.retire(layerIDs: [20, 30], frame: frame(0), userPropertiesJSON: "{}")
        let stringOutcomes = c.stringProgram.retire(layerIDs: [20, 30], frame: frame(0), userPropertiesJSON: "{}")
        let vectorOutcomes = c.vectorProgram.retire(layerIDs: [20, 30], frame: frame(0), userPropertiesJSON: "{}")
        let all = cursorOutcomes + scalarOutcomes + stringOutcomes + vectorOutcomes
        out["retired"] = ["counts": [cursorOutcomes.count, scalarOutcomes.count, stringOutcomes.count, vectorOutcomes.count],
            "borrowed": borrowed, "quiescent": quiet(all),
            "destroyThrows": all.allSatisfy(\.destroyCallbackThrew),
            "cursorUnregistered": c.cursorProgram.ownerLayerIDs.isDisjoint(with: [20, 30]) && standalone.ownerLayerIDs.isEmpty
                && c.vectorProgram.cursorOwnerRegistrations.isEmpty
                && c.scalarProgram.cursorOwnerRegistrations.isEmpty
                && c.stringProgram.cursorOwnerRegistrations.isEmpty]
        standalone.restoreEdgeState(standaloneEdges)
        standalone.restoreTimerFrameState(standaloneTimers)
        c.cursorProgram.restoreEdgeState(edges)
        c.cursorProgram.restoreTimerFrameState(cursorTimers)
        c.scalarProgram.restoreTimerFrameState(scalarTimers)
        c.stringProgram.restoreTimerFrameState(stringTimers)
        c.vectorProgram.restoreTimerFrameState(vectorTimers)
        let afterStandalone = standalone.dispatch(batch: standaloneBatch, frame: frame(1), userPropertiesJSON: "{}")
        let afterCursor = cursor(c, time: 1, down: false)
        let afterVector = c.vectorProgram.evaluate(inputs: [victimOrigin: .vector3(100, 50, 0)],
            effectivePropertyValues: [:], frame: frame(1))
        let afterScalar = c.scalarProgram.evaluate(inputs: [victimAlpha: .scalar(1), liveAlpha: .scalar(1)], frame: frame(1))
        let afterString = c.stringProgram.evaluate(inputs: [victimText: .string("ready")], frame: frame(1))
        out["after"] = ["cursorEmpty": afterStandalone.ownerEffects.isEmpty && afterStandalone.failures.isEmpty
                && afterCursor.ownerEffects.isEmpty && afterCursor.failures.isEmpty,
            "vectorEmpty": afterVector.values.isEmpty && afterVector.layerMutations.isEmpty,
            "stringEmpty": afterString.values.isEmpty && afterString.layerMutations.isEmpty,
            "onlyLive": Set(afterScalar.values.keys) == [liveAlpha] && afterScalar.layerMutations.isEmpty,
            "healthyTimer": afterScalar.values[liveAlpha] == .scalar(0.1),
            "noDeadCapture": c.cursorProgram.capturedOwnerLayerIDs.isDisjoint(with: [20, 30])]
        finish(c)
        let repeated = standalone.retire(layerIDs: [20, 30], frame: frame(1), userPropertiesJSON: "{}")
            + c.cursorProgram.retire(layerIDs: [20, 30], frame: frame(1), userPropertiesJSON: "{}")
            + c.scalarProgram.retire(layerIDs: [20, 30], frame: frame(1), userPropertiesJSON: "{}")
            + c.stringProgram.retire(layerIDs: [20, 30], frame: frame(1), userPropertiesJSON: "{}")
            + c.vectorProgram.retire(layerIDs: [20, 30], frame: frame(1), userPropertiesJSON: "{}")
        out["repeatEmpty"] = repeated.isEmpty
        let teardown = standalone.teardown(frame: frame(1), userPropertiesJSON: "{}")
            + c.vectorProgram.teardown(frame: frame(1), effectivePropertyValues: [:], userPropertiesJSON: "{}")
            + c.scalarProgram.teardown(frame: frame(1), userPropertiesJSON: "{}")
            + c.stringProgram.teardown(frame: frame(1), userPropertiesJSON: "{}")
            + c.cursorProgram.teardown(frame: frame(1), userPropertiesJSON: "{}")
        out["destroyOnce"] = teardown.filter { $0.snapshot.destroyCallbackCount == 1 }.count == 4
            && teardown.allSatisfy { !$0.destroyCallbackInvoked }
        standalone.discardTimerFrameState(standaloneTimers)
        c.cursorProgram.discardTimerFrameState(cursorTimers)
        c.scalarProgram.discardTimerFrameState(scalarTimers)
        c.stringProgram.discardTimerFrameState(stringTimers)
        c.vectorProgram.discardTimerFrameState(vectorTimers)
        print(String(decoding: try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), as: UTF8.self))
    }
}
'''


class SceneScriptAuthoredLayerRetirementTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-authored-retirement-vm-") as temp:
            binary = compile_vector_harness(Path(temp), HARNESS, "authored-retirement",
                preamble=camera_fixture.preamble(), extra_swift_sources=tuple(
                    source for source in camera_fixture.EXTRA_SOURCES if source.name not in {
                        "SceneMetalRenderer+Camera.swift", "SceneCameraShake.swift", "SceneLayerParallax.swift"}),
                whole_module_optimization=True)
            result = subprocess.run([str(binary), temp], check=True, capture_output=True, text=True, timeout=30)
            cls.result = json.loads(result.stdout)

    def test_name_handle_and_order_delete_defer_and_preserve_controller_boolean(self) -> None:
        for result in self.result["forms"]:
            self.assertEqual(result["failures"], 0)
            self.assertEqual(result["destroyIDs"], [20])
            for key in ("controller", "deferred", "admitted", "committed"):
                self.assertTrue(result[key], key)

    def test_throw_value_only_and_parent_only_admission_are_local(self) -> None:
        self.assertTrue(all(self.result["throw"].values()))
        self.assertTrue(self.result["valueOnly"])
        self.assertTrue(self.result["children"])
        self.assertTrue(self.result["childrenCommitted"])

    def test_retirement_deduplicates_borrowed_owners_and_runs_cleanup_once(self) -> None:
        self.assertTrue(self.result["initialized"])
        result = self.result["retired"]
        self.assertEqual(result["counts"], [1, 1, 1, 1])
        self.assertEqual(result["borrowed"], 3)
        for key in ("quiescent", "destroyThrows", "cursorUnregistered"):
            self.assertTrue(result[key], key)
        self.assertTrue(self.result["repeatEmpty"])
        self.assertTrue(self.result["destroyOnce"])

    def test_retired_update_timer_and_cursor_work_cannot_revive_or_stop_peer(self) -> None:
        self.assertTrue(all(self.result["after"].values()), self.result["after"])

    def test_detached_child_handles_callbacks_and_commit_retry(self) -> None:
        facts = self.result["detachedLifetime"]
        self.assertTrue(facts)
        for name, accepted in facts.items():
            with self.subTest(fact=name):
                self.assertTrue(accepted)

    def test_requested_subsets_detach_survivors_and_keep_owner_atomicity(self) -> None:
        facts = self.result["branchRetirement"]
        self.assertTrue(facts)
        for name, accepted in facts.items():
            with self.subTest(fact=name):
                self.assertTrue(accepted)


if __name__ == "__main__":
    unittest.main()
