"""Production Swift/C localStorage owner journal, read dependency and quota gates."""
from __future__ import annotations
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from script.tests.support.scene_vector_vm_test_support import compile_vector_harness

HARNESS = r'''
import CryptoKit
@main enum Harness {
    static let frame = SceneScriptFrameInput(timing: .init(wallDate: Date(timeIntervalSince1970:0), simulationFrameTime: 0.016, sceneTime: 1))
    static func target(_ id: Int) -> SceneDynamicTarget { .layer(layerID: id, field: .origin) }
    static func session(_ name: String) -> SceneScriptLocalStorageSession {
        let storage = SceneScriptLocalStorageSession(recordID: name,
            rootDirectory: URL(fileURLWithPath: CommandLine.arguments[1]))
        storage.prepare()
        return storage
    }
    static func mutation(_ kind: SceneScriptStorageMutation.Kind, _ key: String? = nil,
                         _ json: String? = nil, screen: String? = nil) -> SceneScriptStorageMutation {
        .init(kind: kind, globalScope: screen == nil, screenIdentity: screen, key: key, json: json)
    }
    static func value(_ s: SceneScriptLocalStorageSession, _ key: String, screen: String? = nil) throws -> String {
        try s.read(screenIdentity: screen, globalScope: screen == nil, key: key).get() ?? "missing"
    }
    static func write(_ s: SceneScriptLocalStorageSession, _ owner: Int, _ mutations: [SceneScriptStorageMutation]) throws {
        try s.apply(mutations, owner: UInt(owner), target: target(owner))
    }
    static func domain(_ s: SceneScriptLocalStorageSession) throws -> SceneScriptQuickJSDomain {
        let d = try SceneScriptQuickJSDomain(); try d.configureStorage(s); try d.setStorageScreenIdentity("one")
        try d.configureLayerCatalog(.init(layers: (1...8).map { id in .init(id: id, layerIndex: id-1, name: "owner\(id)",
            visible: true, originXYZ: [0,0,0], scaleXYZ: [1,1,1], scaleHasScript: nil, alpha: 1, effects: []) }))
        return d
    }
    static func owner(_ d: SceneScriptQuickJSDomain, _ id: Int, _ source: String) throws -> SceneScriptValueOwner {
        try .init(domain: d, source: source, target: target(id), effectNames: [],
            allowsStatefulLayerSideEffects: true, generation: 1, budget: .default)
    }
    static func run(_ o: SceneScriptValueOwner) throws -> Double {
        let result = try o.evaluate(input: .vector3(0,0,0), frame: frame, scriptPropertiesJSON: "",
            userPropertiesJSON: "{}", expectedGeneration: 1, interruptBudget: nil).get()
        try o.commitStorage().get()
        if case let .vector3(x,_,_) = result.value { return x }; return -1
    }
    static func ids(_ rejected: Set<SceneDynamicTarget>) -> [Int] {
        (1...8).filter { rejected.contains(target($0)) }
    }
    static func persistedURL(_ recordID: String, root: URL) -> URL {
        let digest = SHA256.hash(data: Data(recordID.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("\(digest).json")
    }
    static func programs(_ storage: SceneScriptLocalStorageSession, source: String? = nil)
        throws -> SceneScriptQuickJSProgramCandidate {
        let descriptor = SceneRenderDescriptor(layers: [.init(id: 1, layerIndex: 0,
            name: "storage-owner", visible: true, originXYZ: [0,0,0], scaleXYZ: [1,1,1],
            scaleHasScript: nil, alpha: 1, effects: [])])
        let bindings: [SceneScriptBindingIR]
        if let source {
            bindings = [.init(source: source,
                owner: .init(kind: .object, objectIndex: 0, objectID: 1,
                    effectIndex: nil, effectID: nil, passIndex: nil, passID: nil),
                targetPath: [.key("objects"), .index(0), .key("origin")], properties: [:],
                authoredValue: .string("0 0 0"), valueType: .string, wrapperKeys: ["script", "value"])]
        } else { bindings = [] }
        return try SceneScriptQuickJSProgramCandidate.compile(
            authoredDescriptor: descriptor, runtimeDescriptor: descriptor, scriptBindings: bindings,
            vectorProjection: SceneScriptVectorProgram.project(descriptor: descriptor, scriptBindings: bindings),
            userPropertyDefinitions: [], timelineTargets: [], scalarExcludedTargets: [], stringExcludedTargets: [],
            admittedVectorPassTargets: [], generation: 1, storageSession: storage)
    }
    static func checkActivation(_ out: inout [String:Any]) throws {
        let active = session("activation")
        try active.apply([mutation(.set,"seed","1"), mutation(.set,"deleted","7")])
        let candidate = SceneScriptLocalStorageSession(recordID:"activation",
            rootDirectory:URL(fileURLWithPath:CommandLine.arguments[1]), defersPersistence:true)
        candidate.prepare()
        _ = try value(candidate,"seed")
        try candidate.apply([mutation(.set,"seed","2"), mutation(.delete,"deleted")])
        try active.apply([mutation(.set,"peer","3")])
        out["candidateBeforePromotion"] = try [value(candidate,"seed"), value(session("activation"),"seed")]
        active.retirePersistence()
        candidate.activatePersistence(replacing:active)
        out["candidateMerged"] = try [value(candidate,"seed"),value(candidate,"peer"),value(candidate,"deleted")]
        try active.apply([mutation(.set,"seed","99")])
        out["retiredCannotPublish"] = try value(session("activation"),"seed")
        let abandoned = SceneScriptLocalStorageSession(recordID:"activation",
            rootDirectory:URL(fileURLWithPath:CommandLine.arguments[1]), defersPersistence:true)
        abandoned.prepare()
        try abandoned.apply([mutation(.set,"seed","88")])
        out["abandonedCannotPublish"] = try value(session("activation"),"seed")
    }

    static func checkReset(_ out: inout [String:Any]) throws {
        let storageRoot = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        let resetID = "restore-default", resetURL = persistedURL(resetID, root: storageRoot)
        let peerURL = persistedURL("restore-independent", root: storageRoot)
        let resetBytes = Data(#"{"version":1,"global":{"old":"41"},"screens":{"one":{"old":"42"},"two":{"old":"43"}}}"#.utf8)
        try resetBytes.write(to: resetURL)
        try resetBytes.write(to: peerURL)
        let outgoing = session(resetID)
        try outgoing.apply([mutation(.set, "pending", "44")])
        out["resetSeesPendingWriter"] = try value(session(resetID), "pending") == "44"
        out["resetRemovesPublishedAndPendingState"] = try SceneScriptLocalStorageSession.reset(
            recordID: resetID, owner: outgoing, rootDirectory: storageRoot)
        out["resetUnlinksExactFile"] = !FileManager.default.fileExists(atPath: resetURL.path)
        out["resetKeepsLiveMemory"] = try [value(outgoing, "old"), value(outgoing, "old", screen: "one"),
            value(outgoing, "old", screen: "two"), value(outgoing, "pending")]
        outgoing.retirePersistence()
        outgoing.activatePersistence(replacing: nil)
        try outgoing.apply([mutation(.set, "stale", "45")])
        let replacement = SceneScriptLocalStorageSession(recordID: resetID, rootDirectory: storageRoot,
            defersPersistence: true)
        let resetPrograms = try programs(replacement, source: """
            export function init(v) {
                const clear = localStorage.get('old','global') === undefined;
                localStorage.set('fromInit', clear ? 46 : 96, 'global');
                return v;
            }
            export function update(v) { return v; }
            """)
        let beganResetFrame = replacement.beginFrameTransaction()
        let resetResult = resetPrograms.vectorProgram.evaluate(inputs: [target(1): .vector3(0,0,0)],
            effectivePropertyValues: [:], frame: frame)
        resetPrograms.vectorProgram.finalizeLayerMutations(committing: true)
        replacement.commitFrameTransaction()
        let freshDefault = try value(replacement, "fromInit")
        out["resetReplacementInitReadsEmptyAndWritesDefaults"] =
            beganResetFrame && resetResult.failures.isEmpty && freshDefault == "46"
        replacement.activatePersistence(replacing: outgoing)
        out["resetOutgoingCannotMergeOldScopesOrPublish"] = try [value(replacement, "old"),
            value(replacement, "old", screen: "one"), value(replacement, "old", screen: "two"),
            value(replacement, "pending"), value(replacement, "stale"), value(replacement, "fromInit")]

        let unchanged = session("restore-already-empty")
        out["emptyResetIsNoop"] = try !SceneScriptLocalStorageSession.reset(
            recordID: "restore-already-empty", owner: unchanged, rootDirectory: storageRoot)
        try unchanged.apply([mutation(.set, "later", "47")])
        out["emptyResetKeepsPublication"] = try value(session("restore-already-empty"), "later") == "47"

        let frameOwner = session("restore-frame-only")
        _ = frameOwner.beginFrameTransaction()
        try write(frameOwner, 1, [mutation(.set, "frame", "48")])
        out["resetChangesInMemoryOnlyFrame"] = try SceneScriptLocalStorageSession.reset(
            recordID: "restore-frame-only", owner: frameOwner, rootDirectory: storageRoot)
        frameOwner.commitFrameTransaction()
        out["resetKeepsFrameLocalButPreventsLaterPublication"] = try [value(frameOwner, "frame"),
            value(session("restore-frame-only"), "frame")]

        let blockedID = "restore-unlink-failure", blockedURL = persistedURL(blockedID, root: storageRoot)
        let blocked = session(blockedID)
        try FileManager.default.createDirectory(at: blockedURL, withIntermediateDirectories: false)
        let markerURL = blockedURL.appendingPathComponent("marker")
        try resetBytes.write(to: markerURL)
        try blocked.apply([mutation(.set, "pending", "49")])
        do {
            _ = try SceneScriptLocalStorageSession.reset(recordID: blockedID, owner: blocked, rootDirectory: storageRoot)
            out["resetDirectoryFailsWithoutDeletingContents"] = false
        } catch {
            out["resetDirectoryFailsWithoutDeletingContents"] = try Data(contentsOf: markerURL) == resetBytes
        }
        out["failedResetRetainsItsPendingEnvelope"] = try value(session(blockedID), "pending") == "49"
        try FileManager.default.removeItem(at: blockedURL)
        try blocked.apply([mutation(.set, "later", "50")])
        out["failedResetKeepsOwnerPublishing"] = try value(session(blockedID), "later") == "50"
        do {
            _ = try SceneScriptLocalStorageSession.reset(recordID: "restore-independent", owner: blocked, rootDirectory: storageRoot)
            out["resetRejectsMismatchedOwner"] = false
        } catch let error as SceneScriptScalarRuntimeFailure {
            out["resetRejectsMismatchedOwner"] = error.code == "invalid-argument"
        }
        let coldURL = persistedURL("restore-cold", root: storageRoot)
        try resetBytes.write(to: coldURL)
        out["coldResetOnlyClearsThatRecord"] = try SceneScriptLocalStorageSession.reset(
            recordID: "restore-cold", owner: nil, rootDirectory: storageRoot)
            && !FileManager.default.fileExists(atPath: coldURL.path)
            && Data(contentsOf: peerURL) == resetBytes
            && !SceneScriptLocalStorageSession.reset(recordID: "restore-cold", owner: nil, rootDirectory: storageRoot)

        Thread.sleep(forTimeInterval: 0.5)
        let resetEnvelope = try JSONSerialization.jsonObject(with: Data(contentsOf: resetURL)) as? [String: Any]
        out["resetPersistsOnlyNewInitAfterOldWriterDrains"] = resetEnvelope?["global"] as? [String: String] == ["fromInit": "46"]
            && resetEnvelope?["screens"] as? [String: [String: String]] == [:]
        out["resetNeverRewritesOtherRecord"] = try Data(contentsOf: peerURL) == resetBytes
    }

    static func main() throws {
        var out: [String:Any] = [:]
        if CommandLine.arguments.contains("--reset-only") {
            try checkActivation(&out)
            try checkReset(&out)
            print(String(data: try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), encoding: .utf8)!)
            return
        }
        let preparationRoot = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("preparation")
        try FileManager.default.createDirectory(at: preparationRoot, withIntermediateDirectories: true)
        let future = Data(#"{"version":2,"global":{"seed":"99"},"screens":{}}"#.utf8)
        let firstURL = persistedURL("first-cadence", root: preparationRoot)
        try Data(#"{"version":1,"global":{"seed":"27"},"screens":{}}"#.utf8).write(to: firstURL)
        let first = SceneScriptLocalStorageSession(recordID: "first-cadence", rootDirectory: preparationRoot,
            defersPersistence: true)
        let firstPrograms = try programs(first, source: """
            let topLevelRejected = false;
            try { localStorage.get('seed','global'); } catch(e) { topLevelRejected = true; }
            export function init(v) {
                const seed = localStorage.get('seed','global');
                localStorage.set('fromInit',seed+1,'global');
                return new Vec3(seed,topLevelRejected?1:0,0);
            }
            export function update(v) { return v; }
            """)
        out["candidateUsesSamePreparedSession"] = firstPrograms.domain?.storageSession === first
            && firstPrograms.constructionReport.instantiatedVectorTargets == [target(1)]
        try future.write(to: firstURL, options: .atomic)
        first.prepare()
        out["firstCadenceBeginsFromPreparedMemory"] = first.beginFrameTransaction()
        let firstResult = firstPrograms.vectorProgram.evaluate(inputs: [target(1): .vector3(0,0,0)],
            effectivePropertyValues: [:], frame: frame)
        out["firstInitReadsPreparedValueAndTopLevelRemainsUnavailable"] = firstResult.failures.isEmpty
            && firstResult.layerMutations.contains {
                $0.layerID == 1 && $0.kind == .upsert && $0.fields.contains(.origin)
                    && $0.origin == .init(27, 1, 0)
            }
        firstPrograms.vectorProgram.finalizeLayerMutations(committing: true)
        first.commitFrameTransaction()
        out["firstInitMutationStaysInSameSession"] = try value(first,"fromInit")
        out["preparedCandidateDoesNotReplaceChangedDisk"] = try Data(contentsOf: firstURL) == future
        let zeroURL = persistedURL("zero-owner", root: preparationRoot)
        try future.write(to: zeroURL)
        let zero = SceneScriptLocalStorageSession(recordID: "zero-owner", rootDirectory: preparationRoot,
            defersPersistence: true)
        let zeroPrograms = try programs(zero)
        out["zeroOwnersDoNotConfigureStorage"] = zeroPrograms.constructionReport.isComplete
            && zeroPrograms.constructionReport.instantiatedVectorTargets.isEmpty
            && zeroPrograms.constructionReport.instantiatedScalarTargets.isEmpty
            && zeroPrograms.constructionReport.instantiatedStringTargets.isEmpty
            && zeroPrograms.constructionReport.instantiatedCursorTargets.isEmpty
            && zeroPrograms.domain?.storageSession == nil
        out["unpreparedFrameDoesNotLoadStorage"] = !zero.beginFrameTransaction()
        try Data(#"{"version":1,"global":{"seed":"41"},"screens":{}}"#.utf8).write(to: zeroURL, options: .atomic)
        zero.prepare()
        out["zeroOwnersLeaveFirstLoadForExplicitPreparation"] = try value(zero,"seed")
        for (label, source) in [("idle", "shared.storageIdle = true;"),
            ("event-only", "export function applyUserProperties(e) {}"),
            ("media-only", "export function mediaPlaybackChanged(e) {}") ] {
            let url = persistedURL(label, root: preparationRoot)
            try Data(#"{"version":1,"global":{"seed":"13"},"screens":{}}"#.utf8).write(to: url)
            let storage = SceneScriptLocalStorageSession(recordID: label, rootDirectory: preparationRoot,
                defersPersistence: true)
            let prepared = try programs(storage, source: source)
            try future.write(to: url, options: .atomic)
            let loaded = try value(storage,"seed")
            out[label + "OwnerStillPreparesStorage"] = prepared.domain?.storageSession === storage
                && prepared.constructionReport.instantiatedVectorTargets == [target(1)]
                && loaded == "13"
        }
        let corruptRoot = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at: corruptRoot, withIntermediateDirectories: true)
        let recordID = "damaged-transaction"
        let corruptURL = persistedURL(recordID, root: corruptRoot)
        let originalBytes = Data("{invalid persisted JSON".utf8)
        try originalBytes.write(to: corruptURL)
        let damaged = SceneScriptLocalStorageSession(recordID: recordID, rootDirectory: corruptRoot)
        damaged.prepare()
        out["damagedBeginRefused"] = !damaged.beginFrameTransaction()
        do { _ = try value(damaged, "seed"); out["damagedReadRefused"] = false }
        catch { out["damagedReadRefused"] = true }
        do { try damaged.apply([mutation(.set, "seed", "2")]); out["damagedWriteRefused"] = false }
        catch { out["damagedWriteRefused"] = true }
        let damagedDomain = try domain(damaged)
        let storageIndependent = try owner(damagedDomain, 1, "export function update(v){return new Vec3(17,0,0);}")
        out["unavailableStorageKeepsUnrelatedOwner"] = try run(storageIndependent)
        damaged.commitFrameTransaction(); damaged.discardFrameTransaction()
        out["damagedBytesPreserved"] = try Data(contentsOf: corruptURL) == originalBytes
        let duplicate = SceneScriptLocalStorageSession(recordID: "duplicate",
            rootDirectory: URL(fileURLWithPath: CommandLine.arguments[1]), defersPersistence: true)
        duplicate.prepare()
        try duplicate.apply([mutation(.set, "seed", "1")])
        out["firstBeginAccepted"] = duplicate.beginFrameTransaction()
        try write(duplicate, 1, [mutation(.set, "seed", "2")])
        out["duplicateBeginRefused"] = !duplicate.beginFrameTransaction()
        out["duplicateKeepsCandidate"] = try value(duplicate, "seed")
        duplicate.discardFrameTransaction()
        out["duplicateDiscardRestoresBase"] = try value(duplicate, "seed")
        out["beginAfterDiscardAccepted"] = duplicate.beginFrameTransaction()
        try write(duplicate, 1, [mutation(.set, "seed", "3")]); duplicate.commitFrameTransaction()
        out["nextTransactionCommits"] = try value(duplicate, "seed")
        try checkActivation(&out)
        let isolated = session("isolated"), isolatedPeer = session("isolated-peer")
        try isolated.apply([mutation(.set,"only","7")])
        out["twoSessionsRemainIsolated"] = try [value(isolated,"only"),value(isolatedPeer,"only")]

        // Same-key overwrite/no-op must retain the later writer, even when
        // its operation initially left the merged candidate unchanged.
        let same = session("same"); _ = same.beginFrameTransaction()
        try write(same, 1, [mutation(.set,"k","1")]); try write(same, 2, [mutation(.set,"k","1")])
        out["sameRejected"] = ids(same.resolveRejectedOwners([target(1)]))
        same.commitFrameTransaction(); out["sameValue"] = try value(same,"k")
        let order = session("order"); try order.apply([mutation(.set,"base","9")]); _ = order.beginFrameTransaction()
        try write(order,1,[mutation(.set,"k","1")]);try write(order,2,[mutation(.clear)]);try write(order,3,[mutation(.set,"j","3")])
        _ = order.resolveRejectedOwners([target(2)]);order.commitFrameTransaction()
        out["orderedValues"] = try [value(order,"base"),value(order,"k"),value(order,"j")]
        let repeated = session("repeated");_ = repeated.beginFrameTransaction()
        try write(repeated,1,[mutation(.set,"k","1")]);try write(repeated,2,[mutation(.set,"k","2")]);try write(repeated,1,[mutation(.set,"j","3")])
        _ = repeated.resolveRejectedOwners([target(1)]);repeated.commitFrameTransaction()
        out["allBatchesRetracted"] = try [value(repeated,"k"),value(repeated,"j")]

        // Actual C getters (including the implicit read in delete) create
        // transitive dependencies. Owner 4 is a read-only typed consumer.
        let s = session("dependencies");let d = try domain(s);_ = s.beginFrameTransaction()
        let a = try owner(d,1,"export function update(v){localStorage.set('k',5,'global');return v;}")
        let b = try owner(d,2,"export function update(v){localStorage.set('j',localStorage.get('k','global')+1,'global');return v;}")
        let c = try owner(d,3,"export function update(v){localStorage.set('m',localStorage.get('j','global')+1,'global');return v;}")
        let reader = try owner(d,4,"export function update(v){return new Vec3(localStorage.get('m','global'),0,0);}")
        let independent = try owner(d,5,"export function update(v){localStorage.set('safe',8,'global');return new Vec3(8,0,0);}")
        _ = try run(a);_ = try run(b);_ = try run(c);out["provisionalRead"] = try run(reader);_ = try run(independent)
        let runtime = SceneScriptDynamicLayerRuntime(descriptor: .init(layers: []), authoredMutationLayerIDs: [])
        let fixed = runtime.preflightOwnerEffectsToFixedPoint([], excludingOwners: [target(1)],
            rejectingDependents: { s.resolveRejectedOwners($0) }) { _, _ in [] }
        out["dependencyRejected"] = ids(fixed.externallyRejectedOwners)
        s.commitFrameTransaction();out["dependencyValues"] = try [value(s,"k"),value(s,"j"),value(s,"m"),value(s,"safe")]
        // The exact same VM handles are reused next frame; old dependency edges
        // must not retract a reader when its input is now committed baseline.
        _ = s.beginFrameTransaction();_ = try run(independent);_ = s.resolveRejectedOwners([]);s.commitFrameTransaction()
        _ = s.beginFrameTransaction();out["freshRejected"] = ids(s.resolveRejectedOwners([target(1)]));s.discardFrameTransaction()

        let clear = session("clear");try clear.apply([mutation(.set,"k","4")]);let dc = try domain(clear);_ = clear.beginFrameTransaction()
        let ca = try owner(dc,1,"export function update(v){localStorage.clear('global');return v;}")
        let cb = try owner(dc,2,"export function update(v){return new Vec3(localStorage.get('k','global')===undefined?1:0,0,0);}")
        let cd = try owner(dc,3,"export function update(v){return new Vec3(localStorage.delete('k','global')?1:0,0,0);}")
        _ = try run(ca);out["missingRead"] = try run(cb);out["missingDelete"] = try run(cd)
        out["clearRejected"] = ids(clear.resolveRejectedOwners([target(1)]));clear.commitFrameTransaction();out["clearRestored"] = try value(clear,"k")

        let scopes = session("scopes");let ds = try domain(scopes);_ = scopes.beginFrameTransaction()
        let sa = try owner(ds,1,"export function update(v){localStorage.set('k',9);return v;}")
        let sb = try owner(ds,2,"export function update(v){return new Vec3(localStorage.get('k')||0,0,0);}")
        let sg = try owner(ds,3,"export function update(v){return new Vec3(localStorage.get('k','global')||0,0,0);}")
        _ = try run(sa);try ds.setStorageScreenIdentity("two");out["otherScreenRead"] = try run(sb);out["globalRead"] = try run(sg)
        out["scopeRejected"] = ids(scopes.resolveRejectedOwners([target(1)]));scopes.commitFrameTransaction()

        // A prior callback writes storage before its reader. Admission orders
        // the reader's staged retirement before the writer's layer setter.
        let stable = session("stable-seeds"); let stableDomain = try domain(stable)
        _ = stable.beginFrameTransaction()
        let seed = try owner(stableDomain,1,"export function update(v){localStorage.set('seed',1,'global');thisScene.getLayerByID(8).alpha=0.3;return v;}")
        let dependent = try owner(stableDomain,2,"export function update(v){localStorage.get('seed','global');thisScene.destroyLayer(thisScene.getLayerByID(8));return v;}")
        let peer = try owner(stableDomain,3,"export function update(v){localStorage.set('safe',8,'global');thisScene.getLayerByID(7).alpha=0.7;return v;}")
        func effects(_ o: SceneScriptValueOwner) throws -> SceneScriptOwnerEffects {
            let result = try o.evaluate(input:.vector3(0,0,0),frame:frame,scriptPropertiesJSON:"",
                userPropertiesJSON:"{}",expectedGeneration:1,interruptBudget:nil).get()
            try o.commitStorage().get()
            return .init(ownerTarget:o.target,materialFunctionMutations:[],animationMutations:[],
                layerMutations:result.layerMutations,mediaPlaybackCommands:[])
        }
        let seedEffects = try effects(seed), dependentEffects = try effects(dependent), peerEffects = try effects(peer)
        let orderedEffects = [dependentEffects,seedEffects,peerEffects]
        let descriptor = SceneRenderDescriptor(layers:(1...8).map { id in .init(id:id,layerIndex:id-1,
            name:"owner\(id)",visible:true,originXYZ:[0,0,0],scaleXYZ:[1,1,1],scaleHasScript:nil,alpha:1,effects:[]) })
        let recoveringRuntime = SceneScriptDynamicLayerRuntime(descriptor:descriptor,authoredMutationLayerIDs:[7,8])
        let recovery = recoveringRuntime.preflightOwnerEffectsToFixedPoint(orderedEffects) { admitted, _ in
            admitted.contains { $0.ownerTarget == target(2) } ? [target(2)] : []
        }
        out["runtimeRecoveryAccepted"] = ids(Set(recovery.admission.admittedEffects.map(\.ownerTarget)))
        out["runtimeRecoveryRejected"] = ids(recovery.externallyRejectedOwners)
        let stableRuntime = SceneScriptDynamicLayerRuntime(descriptor:descriptor,authoredMutationLayerIDs:[7,8])
        let stableAdmission = stableRuntime.preflightOwnerEffectsToFixedPoint(orderedEffects,
            rejectingDependents:{stable.resolveRejectedOwners($0)}) { _, _ in [] }
        out["stableAccepted"] = ids(Set(stableAdmission.admission.admittedEffects.map(\.ownerTarget)))
        out["stableRejected"] = ids(stableAdmission.externallyRejectedOwners)
        out["stableSeedDiagnostics"] = ids(Set(stableAdmission.admission.rejectedOwners.compactMap(\.ownerTarget)))
        stableRuntime.commit(stableAdmission.admission.layerPlan)
        let published = stableRuntime.snapshot().authoredLayerValues
        out["stableSeedWasNotPublished"] = published[.layer(layerID:8,field:.alpha)] == nil
        out["stablePeerPublished"] = published[.layer(layerID:7,field:.alpha)] == .scalar(0.7)
        stable.commitFrameTransaction();out["stableStorage"] = try [value(stable,"seed"),value(stable,"safe")]

        // Deleting a committed key makes room for a later writer. Removing that
        // deletion must reject the now-overquota writer and its readers.
        let quota = session("quota");try quota.apply((0..<256).map { mutation(.set,"k\($0)","1") });_ = quota.beginFrameTransaction()
        try write(quota,1,[mutation(.delete,"k0")]);try write(quota,2,[mutation(.set,"new","2")])
        _ = try quota.read(screenIdentity:nil,globalScope:true,key:"new",owner:3).get();try write(quota,3,[])
        out["quotaRejected"] = ids(quota.resolveRejectedOwners([target(1)]));quota.commitFrameTransaction()
        out["quotaValues"] = try [value(quota,"k0"),value(quota,"new")]
        _ = quota.beginFrameTransaction()
        try write(quota,1,[mutation(.set,"new","2"),mutation(.delete,"k0")]) // legal batch final state
        try write(quota,2,[mutation(.set,"k1","7")])
        out["batchRejected"] = ids(quota.resolveRejectedOwners([target(2)]));quota.commitFrameTransaction()
        out["batchValues"] = try [value(quota,"k0"),value(quota,"new"),value(quota,"k1")]

        // Empty clear after an earlier clear still owns the missing value.
        let tombstone = session("tombstone");try tombstone.apply([mutation(.set,"k","1")]);_ = tombstone.beginFrameTransaction()
        try write(tombstone,1,[mutation(.clear)]);try write(tombstone,2,[mutation(.clear)])
        _ = try tombstone.read(screenIdentity:nil,globalScope:true,key:"k",owner:3).get();try write(tombstone,3,[])
        out["noopClearRejected"] = ids(tombstone.resolveRejectedOwners([target(1)]));tombstone.commitFrameTransaction()
        out["noopClearValue"] = try value(tombstone,"k")

        let rollback = session("rollback");try rollback.apply([mutation(.set,"k","0")]);_ = rollback.beginFrameTransaction()
        try write(rollback,1,[mutation(.set,"k","1")]);try write(rollback,2,[mutation(.set,"j","2")])
        _ = rollback.resolveRejectedOwners([target(1)]);rollback.discardFrameTransaction()
        out["wholeFrameValues"] = try [value(rollback,"k"),value(rollback,"j")]
        _ = rollback.beginFrameTransaction();try write(rollback,1,[mutation(.set,"k","3")]);rollback.commitFrameTransaction()
        out["nextFrameValue"] = try value(rollback,"k")

        let identity = session("identity");_ = identity.beginFrameTransaction();try write(identity,1,[mutation(.set,"k","1")])
        do { try identity.apply([],owner:1,target:target(2));out["identityFailure"] = "none" }
        catch let f as SceneScriptScalarRuntimeFailure { out["identityFailure"] = f.code }
        out["identityRejected"] = ids(identity.resolveRejectedOwners([]));identity.commitFrameTransaction();out["identityValue"] = try value(identity,"k")

        // Many overwritten values leave a tiny final envelope but must still
        // hit a bounded frame journal, then release the budget on discard.
        let budget = session("budget");_ = budget.beginFrameTransaction();var accepted = 0
        do { for _ in 0..<100 { try write(budget,1,[mutation(.set,"k","\""+String(repeating:"a",count:60_000)+"\"")]);accepted += 1 } }
        catch let f as SceneScriptScalarRuntimeFailure { out["journalFailure"] = f.code }
        out["journalAccepted"] = accepted;budget.discardFrameTransaction();_ = budget.beginFrameTransaction()
        try write(budget,1,[mutation(.set,"ok","1")]);budget.commitFrameTransaction();out["journalReset"] = try value(budget,"ok")
        let edges = session("edges");_ = edges.beginFrameTransaction()
        for i in 1...64 { try edges.apply([mutation(.set,"k\(i)","1")],owner:UInt(i),target:target(i+10000)) }
        for reader in 1000..<1256 {
            for writer in 1...64 { _ = try edges.read(screenIdentity:nil,globalScope:true,key:"k\(writer)",owner:UInt(reader)).get() }
            try write(edges,reader,[])
        }
        // Two-phase C reads must not double charge a previously recorded edge.
        out["duplicateRead"] = try edges.read(screenIdentity:nil,globalScope:true,key:"k1",owner:1000).get() ?? "missing"
        do { _ = try edges.read(screenIdentity:nil,globalScope:true,key:"k1",owner:2000).get();out["edgeBudget"] = "none" }
        catch let f as SceneScriptScalarRuntimeFailure { out["edgeBudget"] = f.code }
        let edgeDomain = try domain(edges)
        let caught = try owner(edgeDomain,8,"export function update(v){try { localStorage.get('k1','global'); } catch(e) { return new Vec3(77,0,0); } return v;}")
        out["caughtBudgetValue"] = try run(caught)
        let caughtRejections = edges.resolveRejectedOwners([])
        out["caughtBudgetRejected"] = caughtRejections.contains(target(8))
        out["caughtBudgetRejectionCount"] = caughtRejections.count
        edges.discardFrameTransaction()
        let operations = session("operations");_ = operations.beginFrameTransaction();var count = 0
        do { for _ in 0..<4100 { try write(operations,1,[mutation(.set,"k","1")]);count += 1 } }
        catch let f as SceneScriptScalarRuntimeFailure { out["operationBudget"] = f.code }
        out["operationCount"] = count;operations.discardFrameTransaction()
        let replay = session("replay");try replay.apply((0..<256).map { mutation(.set,"k\($0)","1") });_ = replay.beginFrameTransaction()
        try write(replay,1,[mutation(.delete,"k0")])
        for _ in 0..<1000 { try write(replay,2,[mutation(.set,"k1","2")]) }
        for owner in 100..<120 {
            try write(replay,owner,[mutation(.set,"new","1")])
            try write(replay,owner,[mutation(.delete,"new")])
        }
        let bounded = replay.resolveRejectedOwners([target(1)]);out["replayParticipantsRejected"] = bounded.count
        replay.commitFrameTransaction();out["replayBaseline"] = try [value(replay,"k0"),value(replay,"k1"),value(replay,"new")]
        let cumulative = session("cumulative");_ = cumulative.beginFrameTransaction()
        try write(cumulative,1,[mutation(.set,"a","1")])
        for _ in 0..<200 { try write(cumulative,2,[mutation(.set,"b","2")]) }
        var cumulativeRejected: Set<SceneDynamicTarget> = []
        for _ in 0..<100 { cumulativeRejected = cumulative.resolveRejectedOwners([target(1)]) }
        out["cumulativeRejected"] = ids(cumulativeRejected)
        cumulative.commitFrameTransaction();out["cumulativeValues"] = try [value(cumulative,"a"),value(cumulative,"b")]
        _ = cumulative.beginFrameTransaction();try write(cumulative,1,[mutation(.set,"a","3")]);try write(cumulative,2,[mutation(.set,"b","4")])
        out["cumulativeResetRejected"] = ids(cumulative.resolveRejectedOwners([target(1)]))
        cumulative.commitFrameTransaction();out["cumulativeResetValue"] = try value(cumulative,"b")
        Thread.sleep(forTimeInterval:0.5)
        out["persistedValues"] = try [value(session("dependencies"),"safe"),value(session("dependencies"),"k"),value(session("quota"),"new")]
        print(String(data: try JSONSerialization.data(withJSONObject:out,options:[.sortedKeys]),encoding:.utf8)!)
    }
}
'''

def setUpModule():
    global binary
    directory = tempfile.TemporaryDirectory(prefix="mwx-storage-owner-test-")
    unittest.addModuleCleanup(directory.cleanup)
    binary = compile_vector_harness(Path(directory.name), HARNESS, "storage-owner", whole_module_optimization=True)


def run_fixture(directory, *arguments):
    store = binary.parent / directory
    run = subprocess.run([str(binary), str(store), *arguments], capture_output=True, text=True)
    if run.returncode:
        raise AssertionError(run.stdout + run.stderr)
    return json.loads(run.stdout.strip().splitlines()[-1])


class StorageTransactionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.result = run_fixture("store")

    def test_preparation_precedes_first_init_without_reopening_changed_storage(self):
        for key in ("candidateUsesSamePreparedSession", "firstCadenceBeginsFromPreparedMemory",
                    "firstInitReadsPreparedValueAndTopLevelRemainsUnavailable",
                    "preparedCandidateDoesNotReplaceChangedDisk"):
            self.assertIs(self.result[key], True, key)
        self.assertEqual(self.result["firstInitMutationStaysInSameSession"], "28")

    def test_zero_owner_and_idle_event_media_owners_follow_actual_instance_demand(self):
        self.assertIs(self.result["zeroOwnersDoNotConfigureStorage"], True)
        self.assertIs(self.result["unpreparedFrameDoesNotLoadStorage"], True)
        self.assertEqual(self.result["zeroOwnersLeaveFirstLoadForExplicitPreparation"], "41")
        for name in ("idle", "event-only", "media-only"):
            self.assertIs(self.result[name + "OwnerStillPreparesStorage"], True, name)

    def test_two_sessions_keep_separate_prepared_values(self):
        self.assertEqual(self.result["twoSessionsRemainIsolated"], ["7", "missing"])

    def test_unavailable_storage_preserves_disk_and_unrelated_script_output(self):
        for key in ("damagedBeginRefused", "damagedReadRefused", "damagedWriteRefused", "damagedBytesPreserved"):
            with self.subTest(key=key):
                self.assertIs(self.result[key], True)
        self.assertEqual(self.result["unavailableStorageKeepsUnrelatedOwner"], 17)

    def test_repeated_begin_keeps_candidate_and_discard_allows_the_next_transaction(self):
        for key in ("firstBeginAccepted", "duplicateBeginRefused", "beginAfterDiscardAccepted"):
            with self.subTest(key=key):
                self.assertIs(self.result[key], True)
        self.assertEqual(self.result["duplicateKeepsCandidate"], "2")
        self.assertEqual(self.result["duplicateDiscardRestoresBase"], "1")
        self.assertEqual(self.result["nextTransactionCommits"], "3")

    def test_candidate_storage_is_private_until_promotion_and_merges_active_peer_writes(self):
        self.assertEqual(self.result["candidateBeforePromotion"], ["2", "1"])
        self.assertEqual(self.result["candidateMerged"], ["2", "3", "missing"])
        self.assertEqual(self.result["retiredCannotPublish"], "2")
        self.assertEqual(self.result["abandonedCannotPublish"], "2")

    def test_ordered_overwrite_noop_clear_and_all_owner_batches(self):
        self.assertEqual(self.result["sameRejected"],[1]);self.assertEqual(self.result["sameValue"],"1")
        self.assertEqual(self.result["orderedValues"],["9","1","3"])
        self.assertEqual(self.result["allBatchesRetracted"],["2","missing"])
        self.assertEqual(self.result["noopClearRejected"],[1]);self.assertEqual(self.result["noopClearValue"],"missing")

    def test_transitive_and_read_only_outputs_rejected_independent_peer_persists(self):
        self.assertEqual(self.result["provisionalRead"],7)
        self.assertEqual(self.result["dependencyRejected"],[1,2,3,4])
        self.assertEqual(self.result["dependencyValues"],["missing","missing","missing","8"])
        self.assertEqual(self.result["freshRejected"],[1])
        self.assertEqual(self.result["persistedValues"],["8","missing","2"])

    def test_missing_get_and_delete_depend_on_clear(self):
        self.assertEqual(self.result["missingRead"],1);self.assertEqual(self.result["missingDelete"],0)
        self.assertEqual(self.result["clearRejected"],[1,2,3]);self.assertEqual(self.result["clearRestored"],"4")

    def test_runtime_recovery_precedes_stable_storage_rejection(self):
        self.assertEqual(self.result["runtimeRecoveryAccepted"],[1,3])
        self.assertEqual(self.result["runtimeRecoveryRejected"],[2])
        self.assertEqual(self.result["stableAccepted"],[3])
        self.assertEqual(self.result["stableRejected"],[1,2])
        self.assertEqual(self.result["stableSeedDiagnostics"],[1])
        self.assertTrue(self.result["stableSeedWasNotPublished"])
        self.assertTrue(self.result["stablePeerPublished"])
        self.assertEqual(self.result["stableStorage"],["missing","8"])

    def test_screen_and_global_scopes_do_not_create_false_dependencies(self):
        self.assertEqual(self.result["otherScreenRead"],0);self.assertEqual(self.result["globalRead"],0)
        self.assertEqual(self.result["scopeRejected"],[1])

    def test_quota_revalidation_preserves_original_batch_boundary(self):
        self.assertEqual(self.result["quotaRejected"],[1,2,3]);self.assertEqual(self.result["quotaValues"],["1","missing"])
        self.assertEqual(self.result["batchRejected"],[2]);self.assertEqual(self.result["batchValues"],["missing","2","1"])

    def test_whole_frame_rollback_and_next_frame_reset(self):
        self.assertEqual(self.result["wholeFrameValues"],["0","missing"]);self.assertEqual(self.result["nextFrameValue"],"3")

    def test_token_identity_change_fails_closed(self):
        self.assertEqual(self.result["identityFailure"],"invalid-argument")
        self.assertEqual(self.result["identityRejected"],[1]);self.assertEqual(self.result["identityValue"],"missing")

    def test_overwrite_journal_budget_is_bounded_and_released(self):
        self.assertEqual(self.result["journalFailure"],"budget-exceeded")
        self.assertGreater(self.result["journalAccepted"],0);self.assertLess(self.result["journalAccepted"],100)
        self.assertEqual(self.result["journalReset"],"1")

    def test_read_edges_deduplicate_and_have_a_frame_budget(self):
        self.assertEqual(self.result["duplicateRead"],"1")
        self.assertEqual(self.result["edgeBudget"],"budget-exceeded")

    def test_operation_and_replay_work_are_bounded(self):
        self.assertEqual(self.result["operationBudget"],"budget-exceeded")
        self.assertEqual(self.result["operationCount"],4096)
        self.assertEqual(self.result["replayParticipantsRejected"],22)
        self.assertEqual(self.result["replayBaseline"],["1","1","missing"])

    def test_replay_budget_accumulates_across_host_fixed_point_rounds(self):
        self.assertEqual(self.result["cumulativeRejected"],[1,2])
        self.assertEqual(self.result["cumulativeValues"],["missing","missing"])
        self.assertEqual(self.result["cumulativeResetRejected"],[1])
        self.assertEqual(self.result["cumulativeResetValue"],"4")

    def test_catching_a_c_read_budget_error_cannot_commit_the_owner_output(self):
        self.assertEqual(self.result["caughtBudgetValue"],77)
        self.assertTrue(self.result["caughtBudgetRejected"])
        self.assertEqual(self.result["caughtBudgetRejectionCount"],1)


class StorageResetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.result = run_fixture("reset-store", "--reset-only")

    def test_reset_unlinks_only_its_record_and_retires_old_publication_and_handoff(self):
        for key in ("resetSeesPendingWriter", "resetRemovesPublishedAndPendingState", "resetUnlinksExactFile",
                    "resetReplacementInitReadsEmptyAndWritesDefaults", "resetPersistsOnlyNewInitAfterOldWriterDrains",
                    "resetRejectsMismatchedOwner", "coldResetOnlyClearsThatRecord", "resetNeverRewritesOtherRecord"):
            self.assertIs(self.result[key], True, (key, self.result))
        self.assertEqual(self.result["resetKeepsLiveMemory"], ["41", "42", "43", "44"])
        self.assertEqual(self.result["resetOutgoingCannotMergeOldScopesOrPublish"],
                         ["missing", "missing", "missing", "missing", "missing", "46"])
        self.assertEqual(self.result["candidateMerged"], ["2", "3", "missing"])
        self.assertEqual(self.result["retiredCannotPublish"], "2")

    def test_reset_noop_and_failure_keep_publication_and_memory_only_reset_retires_it(self):
        for key in ("emptyResetIsNoop", "emptyResetKeepsPublication", "resetChangesInMemoryOnlyFrame",
                    "resetDirectoryFailsWithoutDeletingContents", "failedResetRetainsItsPendingEnvelope",
                    "failedResetKeepsOwnerPublishing"):
            self.assertIs(self.result[key], True, key)
        self.assertEqual(self.result["resetKeepsFrameLocalButPreventsLaterPublication"], ["48", "missing"])
