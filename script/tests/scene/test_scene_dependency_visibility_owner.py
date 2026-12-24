#!/usr/bin/env python3

"""Dependency-bearing visibility executes in the typed effectful VM owner."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import tempfile
import unittest

try:
    from script.tests.support.scene_vector_vm_test_support import compile_vector_harness
except ImportError:
    from script.tests.support.scene_vector_vm_test_support import compile_vector_harness


HARNESS = r'''
@main
enum Harness {
    static func main() throws {
        let descriptor = makeDescriptor()
        let target = SceneDynamicTarget.layer(
            layerID: 22, field: .visibility
        )
        let positiveBinding = binding(source: positiveSource)
        let positiveProjection = SceneScriptVectorProgram.project(
            descriptor: descriptor,
            scriptBindings: [positiveBinding]
        )
        let positiveCandidate = try SceneScriptQuickJSProgramCandidate.compile(
            authoredDescriptor: descriptor,
            runtimeDescriptor: descriptor,
            scriptBindings: [positiveBinding],
            vectorProjection: positiveProjection,
            userPropertyDefinitions: [],
            timelineTargets: [],
            scalarExcludedTargets: [],
            stringExcludedTargets: [],
            admittedVectorPassTargets: [],
            generation: 51
        )
        try publishLayerSnapshot(
            positiveCandidate, descriptor: descriptor, generation: 1
        )
        let positive = positiveCandidate.vectorProgram.evaluate(
            inputs: [target: .bool(true)],
            effectivePropertyValues: [:],
            frame: frame
        )

        let mutatingBinding = binding(source: callbackMutationSource)
        let mutatingProjection = SceneScriptVectorProgram.project(
            descriptor: descriptor,
            scriptBindings: [mutatingBinding]
        )
        let mutatingCandidate = try SceneScriptQuickJSProgramCandidate.compile(
            authoredDescriptor: descriptor,
            runtimeDescriptor: descriptor,
            scriptBindings: [mutatingBinding],
            vectorProjection: mutatingProjection,
            userPropertyDefinitions: [],
            timelineTargets: [],
            scalarExcludedTargets: [],
            stringExcludedTargets: [],
            admittedVectorPassTargets: [],
            generation: 52
        )
        try publishLayerSnapshot(
            mutatingCandidate, descriptor: descriptor, generation: 2
        )
        let rejected = mutatingCandidate.vectorProgram.evaluate(
            inputs: [target: .bool(true)],
            effectivePropertyValues: [:],
            frame: frame
        )
        let disabled = mutatingCandidate.vectorProgram.evaluate(
            inputs: [target: rejected.values[target] ?? .bool(true)],
            effectivePropertyValues: [:],
            frame: frame
        )

        let catalogToken = positiveCandidate.domain?.matchingLaunchCatalogToken(for: descriptor)
        let configuredDomain = positiveCandidate.domain
        try configuredDomain?.configureLayerCatalog(descriptor)
        let copyReceipts = try checkReconfiguredCatalogCopies(descriptor, domain: configuredDomain)
        let cameraReceipts = try checkIndependentEmptyCatalog(descriptor)
        let topologyReceipts = try checkReplacementProjection(descriptor)
        var changedCatalog = descriptor
        changedCatalog.layers[1].initialConfiguration = .object(["name": .string("changed")])
        var changedCatalogRejected = false
        do {
            try configuredDomain?.configureLayerCatalog(changedCatalog)
        } catch let failure as SceneScriptScalarRuntimeFailure {
            changedCatalogRejected = failure.code == "invalid-argument"
                && failureMessage(failure).contains("layer catalog identity changed")
        }
        let tokenResolution = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 3, generation: 3,
            definitions: positiveCandidate.vectorProgram.definitions
        )
        var tokenPublishSucceeded = false
        do {
            try positiveCandidate.domain?.publishLayerSnapshot(
                tokenResolution.snapshot,
                descriptor: descriptor,
                catalogToken: catalogToken
            )
            tokenPublishSucceeded = true
        } catch {}
        var tokenFailureCode = ""
        var tokenFailureMessage = ""
        do {
            try positiveCandidate.domain?.publishLayerSnapshot(
                tokenResolution.snapshot,
                descriptor: descriptor,
                catalogToken: "stale|catalog|token"
            )
        } catch let failure as SceneScriptScalarRuntimeFailure {
            tokenFailureCode = failure.code
            tokenFailureMessage = failureMessage(failure)
        } catch {}

        let authorsRead = configuredDomain.map(readAuthoredCatalog) ?? false
        let mutableHandleProjection = SceneScriptVectorProgram.project(
            descriptor: descriptor,
            scriptBindings: [binding(source: mutableHandleSource)]
        )
        let payload: [String: Any] = [
            "dependencyProjectionCount": positiveProjection.targets.count,
            "positiveInstantiated": positiveCandidate.constructionReport
                .instantiatedVectorTargets.contains(target),
            "positiveValue": bool(positive.values[target]),
            "positiveFailures": positive.failures.count,
            "positiveFailure": String(describing: positive.failures[target]),
            "positiveMutations": positive.materialFunctionMutations.count
                + positive.animationMutations.count
                + positive.layerMutations.count,
            "positiveMediaPlaybackCommands": positive.mediaPlaybackCommands.count,
            "positiveVideoLayers": Array(Set(
                positive.mediaPlaybackCommands.map(\.layerID)
            )).sorted(),
            "callbackFailureCode": rejected.failures[target]?.code ?? "",
            "callbackFailure": String(describing: rejected.failures[target]),
            "callbackFailureMessage": failureMessage(rejected.failures[target]),
            "callbackValuePublished": rejected.values[target] != nil,
            "callbackValue": bool(rejected.values[target]),
            "callbackMutationsPublished": rejected.materialFunctionMutations.count
                + rejected.animationMutations.count
                + rejected.layerMutations.count,
            "disabledValuePublished": disabled.values[target] != nil,
            "disabledValue": bool(disabled.values[target]),
            "disabledFailures": disabled.failures.count,
            "mutableHandleProjected": mutableHandleProjection.targets.contains(target),
            "catalogSignatureMatchesToken":
                try SceneScriptQuickJSDomain.catalogSignature(for: descriptor)
                    == catalogToken,
            "authorsRead": authorsRead,
            "catalogCopyReceipts": copyReceipts,
            "perspectiveSnapshotVectorReceipts": try checkSnapshotVectorLanes(orthographic: false),
            "orthographicSnapshotVectorReceipts": try checkSnapshotVectorLanes(orthographic: true),
            "emptyCatalogCameraReceipts": cameraReceipts,
            "replacementProjectionReceipts": topologyReceipts,
            "changedCatalogRejected": changedCatalogRejected,
            "tokenKeptAfterRejection": configuredDomain?.layerCatalogSignature == catalogToken,
            "tokenPublishSucceeded": tokenPublishSucceeded,
            "tokenFailureCode": tokenFailureCode,
            "tokenFailureMessage": tokenFailureMessage,
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        )
        print(String(decoding: data, as: UTF8.self))
    }

    static func checkSnapshotVectorLanes(orthographic: Bool) throws -> [String: Bool] {
        let layerID = 31
        let row = SceneRenderDescriptor.Layer(
            id: layerID, layerIndex: 0, name: "vector source",
            visible: true, originXYZ: [0, 1.25, 2.5], scaleXYZ: [0.25],
            anglesXYZ: [-0.0, 0.125], colorRGB: [0.5, 0.625, 0.75, 0.875],
            alpha: 0.9, effects: []
        )
        var descriptor = SceneRenderDescriptor(layers: [row])
        descriptor.camera.eye = [0.125, 1.5]
        descriptor.camera.center = [0.25, 0.75, -2.5]
        descriptor.camera.up = []
        if orthographic { descriptor.camera.orthoHeight = 1080 }
        let domain = try SceneScriptQuickJSDomain()
        try domain.configureLayerRuntimeFields(descriptor)
        guard let token = domain.layerCatalogSignature else { return [:] }
        let source = """
        export function update(lane) {
            const camera = thisScene.getCameraTransforms();
            const layer = thisLayer;
            const vectors = [layer.origin, layer.scale, layer.angles, layer.color,
                camera.eye, camera.center, camera.up];
            return vectors[Math.floor(lane / 3)][["x", "y", "z"][lane % 3]];
        }
        """
        let ownerGeneration: UInt64 = 71
        var diagnostic = [CChar](repeating: 0, count: 512)
        let created = source.withCString {
            mwx_scene_quickjs_owner_create(
                domain.handle, $0, source.utf8.count, ownerGeneration, &diagnostic, diagnostic.count
            )
        }
        guard let owner = created else { return [:] }
        defer { mwx_scene_quickjs_owner_destroy(owner) }
        guard mwx_scene_quickjs_owner_configure_layer_identity(
            owner, Int64(layerID), &diagnostic, diagnostic.count
        ) == MWX_SCENE_QUICKJS_OK else { return [:] }

        var frame = MWXSceneQuickJSFrameInput()
        frame.frame_time = 1.0 / 60.0
        var output = Double.nan
        var initialized: UInt32 = 0
        let initResult = mwx_scene_quickjs_owner_initialize_primitive_with_properties(
            owner, ownerGeneration, 0, 0, &frame, nil, 0, nil, 0, &output, &initialized,
            &diagnostic, diagnostic.count
        )
        guard initResult == MWX_SCENE_QUICKJS_OK else {
            throw SceneScriptQuickJSDomain.handleFailure(initResult, diagnostic)
        }
        func sample() throws -> [UInt64] {
            try (0..<21).map { lane in
                let result = mwx_scene_quickjs_owner_update_scalar(
                    owner, ownerGeneration, Double(lane), &frame, &output, &diagnostic, diagnostic.count
                )
                guard result == MWX_SCENE_QUICKJS_OK else {
                    throw SceneScriptQuickJSDomain.handleFailure(result, diagnostic)
                }
                return output.bitPattern
            }
        }
        let eye: [Double] = orthographic ? [0, 0, 0] : [0.125, 1.5, 0]
        let center: [Double] = orthographic ? [0, 0, -1] : [0.25, 0.75, -2.5]
        let authored: [Double] = [0, 1.25, 2.5, 0.25, 1, 1,
            -0.0, SceneScriptAngleUnits.degrees(fromRadians: 0.125), 0,
            0.5, 0.625, 0.75]
        let expectedAuthored = (authored + eye + center + [0, 1, 0]).map(\.bitPattern)
        let original = try sample()

        let changed: [(SceneDynamicTarget, SceneDynamicValue)] = [
            (.layer(layerID: layerID, field: .origin), .vector3(-2, 3, -4)),
            (.layer(layerID: layerID, field: .scale), .vector3(-0.0, 2.25, 0.125)),
            (.layer(layerID: layerID, field: .angles), .vector3(-0.25, .pi / 4, 0.5)),
            (.layer(layerID: layerID, field: .color), .vector3(0.71875, 0.34375, 0.0625)),
            (.camera(.eye), .vector3(9, -8, 7)),
            (.camera(.center), .vector3(0.5, -0.75, 2.5)),
            (.camera(.up), .vector3(-0.0, 1.25, -0.5)),
        ]
        let definitions = changed.map {
            SceneDynamicTargetDefinition(target: $0.0, valueType: .vector3, authoredValue: .vector3(0, 0, 0))
        }
        let values = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 1, generation: 1, definitions: definitions,
            timelineValues: Dictionary(uniqueKeysWithValues: changed)
        ).snapshot
        let expectedChanged: [Double] = [-2, 3, -4, -0.0, 2.25, 0.125,
            SceneScriptAngleUnits.degrees(fromRadians: -0.25), 45,
            SceneScriptAngleUnits.degrees(fromRadians: 0.5),
            0.71875, 0.34375, 0.0625, 9, -8, 7, 0.5, -0.75, 2.5, -0.0, 1.25, -0.5]
        try domain.publishLayerSnapshot(
            values, descriptor: descriptor, catalogToken: token, runtimeFieldLayerIDs: [layerID],
            awaitingHostFrameOutcome: true
        )
        let staged = try sample()
        domain.discardCommittedLayerSnapshot()
        let discarded = try sample()
        try domain.publishLayerSnapshot(
            values, descriptor: descriptor, catalogToken: token, runtimeFieldLayerIDs: [layerID],
            awaitingHostFrameOutcome: true
        )
        domain.finalizeCommittedLayerSnapshot()
        let finalized = try sample()
        try domain.publishLayerSnapshot(
            values, descriptor: descriptor, catalogToken: token, runtimeFieldLayerIDs: []
        )
        let reused = try sample()
        return [
            "authoredAndMissingComponents": original == expectedAuthored,
            "stagedComponentsAndSignedZero": staged == expectedChanged.map(\.bitPattern),
            "discardKeepsPreviousComponents": discarded == original,
            "finalizationKeepsCurrentComponents": finalized == staged,
            "unchangedLayerReusesComponents": reused == staged,
        ]
    }

    static func checkReconfiguredCatalogCopies(
        _ descriptor: SceneRenderDescriptor, domain: SceneScriptQuickJSDomain?
    ) throws -> [String: Bool] {
        let padded = [descriptor.layers[1]] + descriptor.layers + [descriptor.layers[0]]
        var copied = descriptor
        copied.layers = Array(padded[1...descriptor.layers.count])
        let interleaved = descriptor.layers.flatMap { [descriptor.layers[0], $0] }
        var gathered = descriptor
        gathered.layers = stride(from: 1, to: interleaved.count, by: 2).map { interleaved[$0] }
        for input in [copied, gathered] {
            try domain?.configureLayerCatalog(input)
        }
        let original = try SceneScriptQuickJSDomain.catalogSignature(for: descriptor)
        let copy = try SceneScriptQuickJSDomain.catalogSignature(for: copied)
        let gather = try SceneScriptQuickJSDomain.catalogSignature(for: gathered)
        let separateStorage = descriptor.layers.withUnsafeBufferPointer { first in
            copied.layers.withUnsafeBufferPointer { second in
                gathered.layers.withUnsafeBufferPointer { third in
                    first.baseAddress != second.baseAddress && first.baseAddress != third.baseAddress
                }
            }
        }
        return [
            "separateStorage": separateStorage,
            "sameSignatureBytes": original.utf8.elementsEqual(copy.utf8)
                && original.utf8.elementsEqual(gather.utf8),
            "canonicalAuthoredJSON": original.contains(
                #":initial={"metadata":{"flags":[null,true],"title":"虹 \/ Café"},"name":"front-video"}"#
            ),
            "installedCatalogReadable": domain.map(readAuthoredCatalog) ?? false,
            "copiedLaunchToken": [copied, gathered].allSatisfy {
                domain?.matchingLaunchCatalogToken(for: $0) == original
            },
        ]
    }

    static func checkIndependentEmptyCatalog(
        _ descriptor: SceneRenderDescriptor
    ) throws -> [String: Bool] {
        let domain = try SceneScriptQuickJSDomain()
        var empty = descriptor
        empty.layers = []
        empty.camera.orthoHeight = 0
        let positive = try SceneScriptQuickJSDomain.catalogSignature(for: empty)
        let beforeInstallation = domain.layerCatalogSignature == nil
        try domain.configureLayerCatalog(empty)
        try domain.configureLayerCatalog(empty)
        empty.camera.orthoHeight = -0.0
        let negative = try SceneScriptQuickJSDomain.catalogSignature(for: empty)
        var rejectedCameraChange = false
        do {
            try domain.configureLayerCatalog(empty)
        } catch let failure as SceneScriptScalarRuntimeFailure {
            rejectedCameraChange = failure.code == "invalid-argument"
                && failureMessage(failure).contains("layer catalog identity changed")
        }
        return [
            "firstInstallRequired": beforeInstallation && domain.layerCatalogSignature == positive,
            "signedZeroSignatures": positive == "camera=0.0|" && negative == "camera=-0.0|",
            "rejectedSignedZeroChange": rejectedCameraChange,
            "negativeLaunchTokenRejected": domain.matchingLaunchCatalogToken(for: empty) == nil,
        ]
    }

    static func checkReplacementProjection(_ descriptor: SceneRenderDescriptor) throws -> [String: Bool] {
        var authored = descriptor
        authored.layers[1].parentID = authored.layers[0].id
        let domain = try SceneScriptQuickJSDomain()
        try domain.configureLayerCatalog(authored)
        guard let signature = domain.layerCatalogSignature else { return [:] }
        var detached = authored
        detached.layers[1].parentID = nil
        domain.layerWorldTransformProjection = .init(descriptor: detached, catalogSignature: signature)
        let ready = domain.layerWorldTransformProjection != nil
        var rejectedDetached = false
        do {
            try domain.configureLayerCatalog(detached)
        } catch let failure as SceneScriptScalarRuntimeFailure {
            rejectedDetached = failure.code == "invalid-argument"
                && failureMessage(failure).contains("layer catalog identity changed")
        }
        try domain.configureLayerCatalog(authored)
        return [
            "replacementPrepared": ready,
            "sameDetachedStorageRejected": rejectedDetached,
            "authoredSignatureRetained": domain.layerCatalogSignature == signature,
            "detachedLaunchTokenRejected": domain.matchingLaunchCatalogToken(for: detached) == nil,
            "authoredLaunchTokenRetained": domain.matchingLaunchCatalogToken(for: authored) == signature,
        ]
    }

    static func readAuthoredCatalog(_ domain: SceneScriptQuickJSDomain) -> Bool {
        let program = """
        export function update(value) {
          const config = thisScene.getInitialLayerConfig(1);
          return config?.metadata?.title === '虹 / Café'
              && config.metadata.flags[0] === null && config.metadata.flags[1] === true
              && thisScene.getInitialLayerConfig(0) === null ? 42 : -1;
        }
        """
        var diagnostic = [CChar](repeating: 0, count: 512)
        let created = program.withCString {
            mwx_scene_quickjs_owner_create(domain.handle, $0, program.utf8.count,
                                           41, &diagnostic, diagnostic.count)
        }
        guard let owner = created else { return false }
        defer { mwx_scene_quickjs_owner_destroy(owner) }
        guard mwx_scene_quickjs_owner_configure_layer_identity(
            owner, 22, &diagnostic, diagnostic.count) == MWX_SCENE_QUICKJS_OK else { return false }
        var frame = MWXSceneQuickJSFrameInput()
        frame.frame_time = 1.0 / 60.0
        var result = Double.nan
        let status = mwx_scene_quickjs_owner_update_scalar(
            owner, 41, 0, &frame, &result, &diagnostic, diagnostic.count)
        return status == MWX_SCENE_QUICKJS_OK && result == 42
    }

    static func makeDescriptor() -> SceneRenderDescriptor {
        .init(layers: [
            .init(
                id: 21,
                layerIndex: 0,
                name: "provider-video",
                visible: false,
                originXYZ: [0, 0, 0],
                scaleXYZ: [1, 1, 1],
                scaleHasScript: false,
                alpha: 1,
                effects: []
            ),
            .init(
                id: 22,
                layerIndex: 1,
                name: "front-video",
                visible: true,
                originXYZ: [0, 0, 0],
                scaleXYZ: [1, 1, 1],
                scaleHasScript: false,
                alpha: 1,
                effects: [.init(
                    name: "dependency-consumer",
                    effectID: 23,
                    passes: [.init(
                        passIndex: 0,
                        id: 24,
                        constantShaderValues: [:],
                        textureSlots: [nil, "_rt_imageLayerComposite_21_a"]
                    )]
                )],
                dependencyLayerIDs: [21],
                authoredDependencies: [21],
                initialConfiguration: .object([
                    "name": .string("front-video"),
                    "metadata": .object(["title": .string("虹 / Café"), "flags": .array([.null, .bool(true)])]),
                ])
            ),
        ])
    }

    static func binding(source: String) -> SceneScriptBindingIR {
        .init(
            source: source,
            owner: .init(
                kind: .object,
                objectIndex: 1,
                objectID: 22,
                effectIndex: nil,
                effectID: nil,
                passIndex: nil,
                passID: nil
            ),
            targetPath: [
                .key("objects"), .index(1), .key("visible"),
            ],
            properties: [:],
            authoredValue: .bool(true),
            valueType: .boolean,
            wrapperKeys: ["script", "value"]
        )
    }

    static func publishLayerSnapshot(
        _ candidate: SceneScriptQuickJSProgramCandidate,
        descriptor: SceneRenderDescriptor,
        generation: UInt64
    ) throws {
        let resolution = SceneDynamicSnapshotResolver().resolve(
            frameIndex: generation,
            generation: generation,
            definitions: candidate.vectorProgram.definitions
        )
        try candidate.domain?.publishLayerSnapshot(
            resolution.snapshot,
            descriptor: descriptor,
            videoSnapshots: .init(sources: [
                SceneScriptVideoPlaybackSnapshot(
                    sourceIncarnation: UUID(uuidString: "00000000-0000-0000-0000-000000000021")!,
                    duration: 12, rate: 1, loop: true,
                    currentTime: 2, isPlaying: true, endedGeneration: 0
                ),
                SceneScriptVideoPlaybackSnapshot(
                    sourceIncarnation: UUID(uuidString: "00000000-0000-0000-0000-000000000022")!,
                    duration: 10, rate: 1, loop: true,
                    currentTime: 2, isPlaying: true, endedGeneration: 0
                ),
            ], layerBindings: [21: 0, 22: 1])
        )
    }

    static func bool(_ value: SceneDynamicValue?) -> Bool {
        guard case let .bool(result)? = value else { return false }
        return result
    }

    static func failureMessage(
        _ failure: SceneScriptScalarRuntimeFailure?
    ) -> String {
        guard case let .invalidArgument(message)? = failure else { return "" }
        return message
    }

    static let frame = SceneScriptFrameInput(
        timing: .init(
            wallDate: Date(timeIntervalSince1970: 0),
            simulationFrameTime: 1.0 / 60.0,
            sceneTime: 2
        ),
        timeZone: TimeZone(secondsFromGMT: 0)!
    )

    static let positiveSource = """
    function getLayerByName(name) {
      const count = thisScene.getLayerCount()
      for (let index = 0; index < count; index++) {
        const layer = thisScene.getLayer(index)
        if (layer && layer.name === name) return layer
      }
      return null
    }
    function showPair() {
      const front = getLayerByName('front-video')
      const back = getLayerByName('provider-video')
      const frontVideo = front?.getVideoTexture?.()
      const backVideo = back?.getVideoTexture?.()
      if (!front || !back || !frontVideo || !backVideo) {
        if (Object.isFrozen(console)) throw new Error('frozen console')
        if (console.log('optional video API unavailable') !== undefined) {
          throw new Error('console result')
        }
        return
      }
      if (frontVideo.duration !== 10 || backVideo.duration !== 12) {
        throw new Error('duration snapshot')
      }
      frontVideo.loop = false
      backVideo.loop = false
      frontVideo.setCurrentTime(0)
      backVideo.setCurrentTime(0)
      frontVideo.pause()
      backVideo.pause()
      frontVideo.play()
      backVideo.play()
      frontVideo.addEndedCallback(() => {})
      front.visible = true
    }
    export function init() {
      const properties = engine.userProperties || {}
      if (Object.keys(properties).length !== 0) throw new Error('properties')
      showPair()
    }
    export function applyUserProperties(changed) {
      Object.assign({}, engine.userProperties || {}, changed || {})
      showPair()
    }
    export function update(value) { return value }
    """

    static let callbackMutationSource = """
    export function applyUserProperties(changed) {
      thisScene.getLayer('front-video').visible = false
    }
    export function update(value) { return value }
    """

    static let mutableHandleSource = """
    export function update(value) {
      thisLayer.visible = false
      return value
    }
    """
}
'''


class SceneDependencyVisibilityOwnerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-dependency-visibility-"
        )
        cls.binary = compile_vector_harness(
            Path(cls.temporary_directory.name),
            HARNESS,
            "dependency-visibility-owner",
            whole_module_optimization=True,
        )
        completed = subprocess.run(
            [str(cls.binary)],
            check=True,
            capture_output=True,
            text=True,
        )
        cls.value = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_dependency_owner_executes_optional_missing_api_path(self) -> None:
        self.assertEqual(self.value["dependencyProjectionCount"], 1)
        self.assertTrue(self.value["positiveInstantiated"])
        self.assertTrue(self.value["positiveValue"])
        self.assertEqual(self.value["positiveFailures"], 0)
        self.assertEqual(self.value["positiveMutations"], 0)
        self.assertGreaterEqual(self.value["positiveMediaPlaybackCommands"], 8)
        self.assertEqual(self.value["positiveVideoLayers"], [21, 22])

    def test_callback_mutation_becomes_the_typed_visibility_value(self) -> None:
        self.assertEqual(self.value["callbackFailureCode"], "")
        self.assertTrue(self.value["callbackValuePublished"])
        self.assertFalse(self.value["callbackValue"])
        self.assertEqual(self.value["callbackMutationsPublished"], 0)
        self.assertTrue(self.value["disabledValuePublished"])
        self.assertFalse(self.value["disabledValue"])
        self.assertEqual(self.value["disabledFailures"], 0)

    def test_direct_mutable_owner_uses_the_same_typed_profile(self) -> None:
        self.assertTrue(self.value["mutableHandleProjected"])

    def test_layer_catalog_preserves_canonical_copies_and_distinct_camera_inputs(self) -> None:
        self.assertEqual(
            self.value["catalogCopyReceipts"],
            {
                "separateStorage": True,
                "sameSignatureBytes": True,
                "canonicalAuthoredJSON": True,
                "installedCatalogReadable": True,
                "copiedLaunchToken": True,
            },
        )
        self.assertEqual(
            self.value["emptyCatalogCameraReceipts"],
            {
                "firstInstallRequired": True,
                "signedZeroSignatures": True,
                "rejectedSignedZeroChange": True,
                "negativeLaunchTokenRejected": True,
            },
        )
        self.assertEqual(
            self.value["replacementProjectionReceipts"],
            {
                "replacementPrepared": True,
                "sameDetachedStorageRejected": True,
                "authoredSignatureRetained": True,
                "detachedLaunchTokenRejected": True,
                "authoredLaunchTokenRetained": True,
            },
        )

    def test_layer_and_camera_vectors_across_snapshot_settlement(self) -> None:
        expected = {
            "authoredAndMissingComponents": True,
            "stagedComponentsAndSignedZero": True,
            "discardKeepsPreviousComponents": True,
            "finalizationKeepsCurrentComponents": True,
            "unchangedLayerReusesComponents": True,
        }
        self.assertEqual(self.value["perspectiveSnapshotVectorReceipts"], expected)
        self.assertEqual(self.value["orthographicSnapshotVectorReceipts"], expected)

    def test_launch_frozen_catalog_token_gates_snapshot_publication(self) -> None:
        self.assertTrue(self.value["catalogSignatureMatchesToken"])
        self.assertTrue(self.value["authorsRead"])
        self.assertTrue(self.value["changedCatalogRejected"])
        self.assertTrue(self.value["tokenKeptAfterRejection"])
        self.assertTrue(self.value["tokenPublishSucceeded"])
        self.assertEqual(self.value["tokenFailureCode"], "invalid-argument")
        self.assertIn(
            "layer catalog identity changed",
            self.value["tokenFailureMessage"],
        )



if __name__ == "__main__":
    unittest.main()
