#!/usr/bin/env python3
"""Shared SceneScript TextureAnimation control over authored TEX playback."""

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
    SOURCE_ROOT / "Resources/Assets/SceneResourceIndex.swift",
    SOURCE_ROOT / "Resources/Assets/SceneResourceView.swift",
    SOURCE_ROOT / "../SteamWorkshopStorage/ScenePlaybackSource.swift",
    SOURCE_ROOT / "Format/ScenePkgReader.swift",
    SOURCE_ROOT / "Resources/Assets/SceneResourceIdentity.swift",
    SOURCE_ROOT / "Resources/Assets/SceneResourceView+Backing.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Diagnostics/ScenePerformanceCounterHub.swift",
    SOURCE_ROOT / "Format/SceneJSONValue.swift",
    SOURCE_ROOT / "Runtime/Frame/SceneMaterialRenderState.swift",
    SOURCE_ROOT / "Format/SceneScriptBindingDefinition.swift",
    SOURCE_ROOT / "Systems/Properties/SceneScriptDynamicProviderHostContract.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserProperty.swift",
    SOURCE_ROOT / "Systems/Properties/SceneUserPropertyBindings.swift",
    SOURCE_ROOT / "Format/SceneTexDataReader.swift",
    SOURCE_ROOT / "Format/SceneTexContainer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneTextureUVTransform.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Metal/SceneMetalPipeline.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneSourceUpdateTransaction.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Animation/SceneSpriteAnimation.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Animation/SceneTextureAnimationControl.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Animation/SceneTextureAnimationPlaybackRuntime.swift",
]

HARNESS = r'''
import Foundation
import Metal

@main
enum Harness {
    static func main() throws {
        let root: [String: Any] = [
            "visible": [
                "script": "self-authored-fixture",
                "scriptproperties": [
                    "initialDelay": 0.5,
                    "maxDelay": 0.0,
                    "minDelay": 1.5,
                ],
                "user": "fireworks",
                "value": true,
            ],
        ]
        let parsed = SceneTextureAnimationScriptDefinition.parseLayerProperties(in: root)
        let atlasFrames = [
            spriteFrame(originX: 0),
            spriteFrame(originX: 0.25),
            spriteFrame(originX: 0.5),
        ]
        let atlasAnimation = SceneSpriteAnimation(frames: atlasFrames)!
        let invalidTimelines: [[Float]] = [
            [.greatestFiniteMagnitude, .greatestFiniteMagnitude],
            [16_777_216, 1],
        ]
        let invalidTimelinesRejected = invalidTimelines.map { durations in
            SceneSpriteAnimation(frames: durations.map {
                spriteFrame(originX: 0, duration: $0)
            }) == nil
        }
        let defaultDurationAnimation = SceneSpriteAnimation(frames: [
            spriteFrame(originX: 0, duration: 0),
            spriteFrame(originX: 0.25, duration: 0),
        ])!
        let nominalAnimation = SceneSpriteAnimation(
            frames: atlasFrames,
            textureSize: SIMD2(400, 200),
            nominalFrameSize: SIMD2(100, 50)
        )!
        let rotatedFrame = SceneTexContainer.SpriteFrame(
            imageIndex: 0,
            duration: 1,
            origin: .zero,
            xAxis: SIMD2(0, 0.5),
            yAxis: SIMD2(0.125, 0)
        )
        let rawAxisAnimation = SceneSpriteAnimation(
            frames: [rotatedFrame],
            textureSize: SIMD2(400, 200)
        )!
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
            "scene-sprite-aspect-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(
            at: temporary,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporary) }
        let textureURL = temporary.appendingPathComponent("atlas.tex")
        let sidecarURL = URL(fileURLWithPath: textureURL.path + "-json")
        var invalidFrameCountsRejected: [Bool] = []
        var invalidSidecarPlaybackPreserved: [Bool] = []
        let atlasContainer = SceneTexContainer(
            format: 0, flags: 4, textureWidth: 400, textureHeight: 200,
            imageWidth: 400, imageHeight: 200, containerVersion: .texb0002,
            freeImageFormat: -1, isVideoMp4: false,
            images: [.init(mips: [.init(width: 400, height: 200, data: Data())])],
            spriteFrames: atlasFrames
        )
        for count in [Double.greatestFiniteMagnitude, Double(Int.max), -1, 0, 3.5] {
            let invalid: [String: Any] = [
                "spritesheetsequences": [["frames": count, "width": 100, "height": 50]],
            ]
            try JSONSerialization.data(withJSONObject: invalid).write(to: sidecarURL)
            invalidFrameCountsRejected.append(try SceneSpriteAnimation.nominalFrameSize(
                from: .externalFile(textureURL), expectedFrameCount: 3
            ) == nil)
            let fallback = try SceneSpriteAnimation(container: atlasContainer, sourceInput: .externalFile(textureURL))
            invalidSidecarPlaybackPreserved.append(
                fallback?.aspectRatio(forFrameAt: 0) == 0.5
                    && fallback?.transform(at: 1).origin.x == 0.25
                    && fallback?.duration == 3
            )
        }
        let sidecar: [String: Any] = [
            "spritesheetsequences": [["frames": 3, "width": 100, "height": 50]],
        ]
        try JSONSerialization.data(withJSONObject: sidecar).write(to: sidecarURL)
        let inputChecks = try sidecarInputChecks(root: temporary, data: JSONSerialization.data(withJSONObject: sidecar))
        let acceptedSidecar = try SceneSpriteAnimation.nominalFrameSize(
            from: .externalFile(textureURL),
            expectedFrameCount: 3
        )
        let mismatchedSidecar = try SceneSpriteAnimation.nominalFrameSize(
            from: .externalFile(textureURL),
            expectedFrameCount: 2
        )
        let invalidURL = temporary.appendingPathComponent("invalid.tex")
        let invalidSidecar: [String: Any] = [
            "spritesheetsequences": [["frames": 3, "width": -100, "height": -50]],
        ]
        try JSONSerialization.data(withJSONObject: invalidSidecar).write(
            to: URL(fileURLWithPath: invalidURL.path + "-json")
        )
        let invalidDimensionsRejected = try SceneSpriteAnimation.nominalFrameSize(
            from: .externalFile(invalidURL),
            expectedFrameCount: 3
        ) == nil
        let booleanURL = temporary.appendingPathComponent("boolean.tex")
        let booleanSidecar: [String: Any] = [
            "spritesheetsequences": [["frames": true, "width": 100, "height": 50]],
        ]
        try JSONSerialization.data(withJSONObject: booleanSidecar).write(
            to: URL(fileURLWithPath: booleanURL.path + "-json")
        )
        let booleanRejected = try SceneSpriteAnimation.nominalFrameSize(
            from: .externalFile(booleanURL),
            expectedFrameCount: 1
        ) == nil
        let atlasSceneTimes: [Float] = [0, 0.999, 1, 1.999, 2, 2.999, 3, 4]
        let atlasOrigins = atlasSceneTimes.map {
            atlasAnimation.transform(at: $0).origin.x
        }
        let runtime = SceneTextureAnimationPlaybackRuntime()
        let secondAnimation = SceneSpriteAnimation(frames: atlasFrames)!
        let conflictingAnimation = SceneSpriteAnimation(
            frames: [spriteFrame(originX: 0), spriteFrame(originX: 0.25)]
        )!
        let firstRegistration = runtime.register(
            layerID: 10, sourceIdentity: "models/shared.tex",
            animation: atlasAnimation
        )
        let secondRegistration = runtime.register(
            layerID: 11, sourceIdentity: "models/shared.tex",
            animation: secondAnimation
        )
        let repeatedRegistration = runtime.register(
            layerID: 10, sourceIdentity: "models/shared.tex",
            animation: atlasAnimation
        )
        let conflict = runtime.register(
            layerID: 10, sourceIdentity: "models/other.tex",
            animation: conflictingAnimation
        )
        let sharedSourceConflict = runtime.register(
            layerID: 12, sourceIdentity: "models/shared.tex",
            animation: conflictingAnimation
        )
        let variableAnimation = SceneSpriteAnimation(frames: [
            spriteFrame(originX: 0, duration: 0.5),
            spriteFrame(originX: 0.25, duration: 1.5),
            spriteFrame(originX: 0.5, duration: 2),
        ])!
        let variableRegistration = runtime.register(
            layerID: 13, sourceIdentity: "models/variable.tex",
            animation: variableAnimation
        )
        let variableSetFrame = runtime.apply([
            .init(layerID: 13, action: .setFrame(1)),
        ], sceneTime: 0)
        let variableAtOne = runtime.snapshots(sceneTime: 1)
        let sharedAtHalf = runtime.snapshots(sceneTime: 0.5)
        let boundaryTimes = [Double(1).nextDown, 1, Double(1).nextUp,
                             Double(3).nextDown, 3, Double(3).nextUp, -Double.ulpOfOne,
                             -Double.leastNonzeroMagnitude, -Double(3).nextUp,
                             Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude]
        let boundaryAgreement = boundaryTimes.map { time in
            let snapshot = runtime.snapshots(sceneTime: time)[11]!
            let playback = runtime.playbackTimes(layerIDs: [11], sceneTime: time)[11]!
            let sampled = SceneSpriteAnimation.frameIndex(
                at: playback, duration: atlasAnimation.duration,
                frameEndTimes: atlasAnimation.frameEndTimes
            )
            return snapshot.currentFrame == Double(sampled)
                && snapshot.sharedCurrentFrame == Double(sampled)
        }
        var localBoundaryAgreement: [Bool] = []
        for rate: Double in [-1, 1] {
            let local = SceneTextureAnimationPlaybackRuntime()
            _ = local.register(layerID: 1, sourceIdentity: "local", animation: atlasAnimation)
            _ = local.apply([
                .init(layerID: 1, action: .setFrame(0)),
                .init(layerID: 1, action: .setRate(rate)),
            ], sceneTime: 0)
            for time in boundaryTimes {
                let playback = local.playbackTimes(layerIDs: [1], sceneTime: time)[1]!
                let rendered = SceneSpriteAnimation.frameIndex(
                    at: playback, duration: atlasAnimation.duration,
                    frameEndTimes: atlasAnimation.frameEndTimes
                )
                localBoundaryAgreement.append(
                    local.snapshots(sceneTime: time)[1]!.currentFrame == Double(rendered)
                )
            }
            _ = local.apply([.init(layerID: 1, action: .pause)], sceneTime: Double(1).nextDown)
            let pausedPlayback = local.playbackTimes(layerIDs: [1], sceneTime: 20)[1]!
            localBoundaryAgreement.append(
                local.snapshots(sceneTime: 20)[1]!.currentFrame == Double(
                    SceneSpriteAnimation.frameIndex(
                        at: pausedPlayback, duration: atlasAnimation.duration,
                        frameEndTimes: atlasAnimation.frameEndTimes
                    )
                )
            )
        }
        let setFrame = runtime.apply([
            .init(layerID: 10, action: .setFrame(1)),
        ], sceneTime: 0.5)
        let detachedAtOne = runtime.snapshots(sceneTime: 1)
        let pause = runtime.apply([
            .init(layerID: 10, action: .pause),
        ], sceneTime: 1)
        let pausedAtThree = runtime.snapshots(sceneTime: 3)
        let reverse = runtime.apply([
            .init(layerID: 10, action: .setRate(-2)),
            .init(layerID: 10, action: .play),
        ], sceneTime: 3)
        let reversedAtQuarter = runtime.snapshots(sceneTime: 3.25)
        let beforeAtomicFailure = runtime.snapshots(sceneTime: 3.25)
        let atomicFailure = runtime.apply([
            .init(layerID: 10, action: .setFrame(0)),
            .init(layerID: 999, action: .play),
        ], sceneTime: 3.25)
        let fractionalFrame = runtime.apply([
            .init(layerID: 10, action: .setFrame(0.25)),
        ], sceneTime: 3.25)
        let afterAtomicFailure = runtime.snapshots(sceneTime: 3.25)
        let stop = runtime.apply([
            .init(layerID: 10, action: .stop),
        ], sceneTime: 3.25)
        let stopped = runtime.snapshots(sceneTime: 8)
        let join = runtime.apply([
            .init(layerID: 10, action: .join),
        ], sceneTime: 8)
        let joined = runtime.snapshots(sceneTime: 8)
        let playbackTimes = runtime.playbackTimes(
            layerIDs: [10, 11],
            sceneTime: 8
        )

        let payload: [String: Any] = [
            "retirement": retirementChecks(animation: atlasAnimation, conflicting: conflictingAnimation),
            "batchAdmission": batchAdmissionChecks(animation: atlasAnimation),
            "surfaceCollections": surfaceCollectionChecks(animation: atlasAnimation),
            "sourceEncoding": sourceEncodingChecks(animation: atlasAnimation),
            "inputChecks": inputChecks,
            "parsedCount": parsed.count,
            "invalidTimelinesRejected": invalidTimelinesRejected,
            "zeroDurationPreserved": defaultDurationAnimation.duration.isFinite
                && defaultDurationAnimation.frameEndTimes[1] > defaultDurationAnimation.frameEndTimes[0],
            "boundaryAgreement": boundaryAgreement,
            "localBoundaryAgreement": localBoundaryAgreement,
            "boundaryFrames": boundaryTimes.map {
                runtime.snapshots(sceneTime: $0)[11]!.currentFrame
            },
            "host": parsed[0].host,
            "source": parsed[0].source,
            "keys": parsed[0].wrapperKeys,
            "user": parsed[0].user?.stringValue ?? "missing",
            "authoredValue": parsed[0].authoredValue?.boolValue ?? false,
            "initialDelay": parsed[0].properties["initialDelay"]?.numberValue ?? -1,
            "delayBounds": [
                parsed[0].properties["maxDelay"]?.numberValue ?? -1,
                parsed[0].properties["minDelay"]?.numberValue ?? -1,
            ],
            "atlasSceneTimes": atlasSceneTimes,
            "atlasOrigins": atlasOrigins,
            "nominalAspects": atlasFrames.indices.map {
                nominalAnimation.aspectRatio(forFrameAt: $0)
            },
            "rotatedRawAspect": rawAxisAnimation.aspectRatio(forFrameAt: 0),
            "sidecarAccepted": acceptedSidecar.map { [$0.x, $0.y] } ?? [],
            "sidecarMismatchRejected": mismatchedSidecar == nil,
            "sidecarInvalidDimensionsRejected": invalidDimensionsRejected,
            "sidecarBooleanRejected": booleanRejected,
            "sidecarInvalidFrameCountsRejected": invalidFrameCountsRejected,
            "invalidSidecarPlaybackPreserved": invalidSidecarPlaybackPreserved,
            "registrationsAccepted": isSuccess(firstRegistration)
                && isSuccess(secondRegistration)
                && isSuccess(repeatedRegistration),
            "conflictRejected": isFailure(conflict)
                && isFailure(sharedSourceConflict),
            "variableAccepted": isSuccess(variableRegistration)
                && isSuccess(variableSetFrame),
            "variableAtOne": variableAtOne[13]?.currentFrame ?? -1,
            "sharedAtHalf": [
                sharedAtHalf[10]?.currentFrame ?? -1,
                sharedAtHalf[11]?.currentFrame ?? -1,
            ],
            "setFrameAccepted": isSuccess(setFrame),
            "detachedAtOne": [
                detachedAtOne[10]?.currentFrame ?? -1,
                detachedAtOne[11]?.currentFrame ?? -1,
            ],
            "pauseAccepted": isSuccess(pause),
            "pausedAtThree": pausedAtThree[10]?.currentFrame ?? -1,
            "reverseAccepted": isSuccess(reverse),
            "reversedAtQuarter": reversedAtQuarter[10]?.currentFrame ?? -1,
            "atomicFailureRejected": isFailure(atomicFailure)
                && beforeAtomicFailure == afterAtomicFailure,
            "fractionalFrameRejected": isFailure(fractionalFrame),
            "stopAccepted": isSuccess(stop),
            "stopped": [
                stopped[10]?.currentFrame ?? -1,
                stopped[10]?.isPlaying == true ? 1 : 0,
            ],
            "joinAccepted": isSuccess(join),
            "joined": [
                joined[10]?.currentFrame ?? -1,
                joined[11]?.currentFrame ?? -1,
                joined[10]?.isPlaying == true ? 1 : 0,
            ],
            "playbackTimes": [
                playbackTimes[10] ?? -1,
                playbackTimes[11] ?? -1,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    enum ProbeStop: Error { case cancelled }

    static func retirementChecks(
        animation: SceneSpriteAnimation, conflicting: SceneSpriteAnimation
    ) -> [String: Bool] {
        let runtime = SceneTextureAnimationPlaybackRuntime()
        let control = SceneTextureAnimationPlaybackRuntime()
        for playback in [runtime, control] {
            _ = playback.register(layerID: 41, sourceIdentity: "shared", animation: animation)
            _ = playback.register(layerID: 42, sourceIdentity: "shared", animation: animation)
            _ = playback.apply([.init(layerID: 41, action: .setFrame(1)),
                .init(layerID: 41, action: .setRate(-0.5)),
                .init(layerID: 42, action: .setFrame(2)),
                .init(layerID: 42, action: .pause)], sceneTime: 4)
        }
        let frozen = runtime.snapshots(sceneTime: 6)
        runtime.retire(layerIDs: [])
        var facts = ["emptyRetirementKeepsConsumers": runtime.snapshots(sceneTime: 6) == frozen]
        runtime.retire(layerIDs: [41])
        facts["retiredConsumerStopsSampling"] = runtime.snapshots(sceneTime: 6)[41] == nil
            && runtime.playbackTimes(layerIDs: [41, 42], sceneTime: 6).keys.sorted() == [42]
        if case let .failure(failure) = runtime.apply([.init(layerID: 41, action: .play)], sceneTime: 6) {
            facts["deadCommandsRejected"] = failure == .unknownLayer(layerID: 41)
        } else { facts["deadCommandsRejected"] = false }
        facts["pausedPeerAnchorKept"] = [6.0, 11, 23].allSatisfy {
            runtime.snapshots(sceneTime: $0)[42] == control.snapshots(sceneTime: $0)[42]
        }
        for playback in [runtime, control] {
            _ = playback.apply([.init(layerID: 42, action: .play),
                .init(layerID: 42, action: .setRate(-1))], sceneTime: 11)
        }
        facts["resumedPeerAnchorKept"] = [11.0, 11.25, 12, 14].allSatisfy {
            runtime.snapshots(sceneTime: $0)[42] == control.snapshots(sceneTime: $0)[42]
        }
        runtime.retire(layerIDs: [41, 42])
        facts["allConsumersRetired"] = runtime.snapshots(sceneTime: 14).isEmpty
        if case let .failure(failure) = runtime.register(layerID: 43, sourceIdentity: "shared",
            animation: conflicting) {
            facts["sourceContractRetained"] = failure == .conflictingDefinition(layerID: 43)
        } else { facts["sourceContractRetained"] = false }
        facts["newConsumerCanUseSource"] = isSuccess(runtime.register(layerID: 43,
            sourceIdentity: "shared", animation: animation))
            && runtime.snapshots(sceneTime: 14)[43]?.isPlaying == true

        let first = spriteFrame(originX: 0, duration: 4096)
        let roundedA = SceneSpriteAnimation(frames: [first, spriteFrame(originX: 0.25, duration: 0.5)])!
        let roundedB = SceneSpriteAnimation(frames: [first, spriteFrame(originX: 0.25, duration: Float(0.5).nextUp)])!
        let accepted = runtime.register(layerID: 51, sourceIdentity: "rounded", animation: roundedA)
        let conflict = runtime.register(layerID: 52, sourceIdentity: "rounded", animation: roundedB)
        facts["distinctDurationsDespiteEqualEndTimes"] = roundedA.frameEndTimes == roundedB.frameEndTimes
            && roundedA.frameDurations != roundedB.frameDurations && isSuccess(accepted) && isFailure(conflict)
        runtime.retire(layerIDs: [51, 52])
        let retiredConflict = runtime.register(layerID: 52, sourceIdentity: "rounded", animation: roundedB)
        facts["roundedConflictAbsentFromLiveLayers"] = isFailure(retiredConflict)
            && runtime.snapshots(sceneTime: 0.25)[52] == nil
        facts["sameDurationsRejoinWithOriginalSampling"] = isSuccess(runtime.register(
            layerID: 51, sourceIdentity: "rounded", animation: roundedA))
            && runtime.snapshots(sceneTime: 4096)[51]?.currentFrame == 1
        let detached = runtime.apply([.init(layerID: 51, action: .setFrame(1)),
            .init(layerID: 51, action: .pause)], sceneTime: 0)
        let paused = runtime.snapshots(sceneTime: 0.25)[51]
        facts["localFrameDoesNotReplaceSharedFrame"] = isSuccess(detached)
            && paused?.currentFrame == 1 && paused?.sharedCurrentFrame == 0
        let joined = runtime.apply([.init(layerID: 51, action: .join)], sceneTime: 0.25)
        let shared = runtime.snapshots(sceneTime: 0.25)[51]
        facts["joinRestoresSharedFrame"] = isSuccess(joined)
            && shared?.currentFrame == 0 && shared?.sharedCurrentFrame == 0
        return facts
    }

    static func sourceEncodingChecks(animation: SceneSpriteAnimation) -> [String: Bool] {
        final class Source: SceneSpriteTexturePlayback {
            func encode(playbackTime: Float, commandBuffer: MTLCommandBuffer,
                        transaction: SceneSourceUpdateTransaction) {}
            func discardPreparedFrame() {}
        }
        let source = Source()
        let frame = spriteFrame(originX: 0)
        let multi = SceneSpriteAnimation(frames: [frame], texturePlayback: source)!
        return [
            "atlasDoesNotEncodeSource": !animation.requiresSourceEncoding,
            "attachedTextureSourceEncodesEvenForImageZero": multi.requiresSourceEncoding
                && multi.frames.first?.imageIndex == 0,
        ]
    }

    static func surfaceCollectionChecks(animation: SceneSpriteAnimation) -> [String: Bool] {
        let runtime = SceneTextureAnimationPlaybackRuntime()
        let first = runtime.register(layerID: 7, sourceIdentity: "surface", animation: animation)
        let next = runtime.register(layerID: 8, sourceIdentity: "surface", animation: animation)
        let setup = isSuccess(first) && isSuccess(next)
        let order = [7: true, 8: true, 22: true]
        let cohort = Set(order.keys)
        let paused = runtime.apply([.init(layerID: 8, action: .pause)], sceneTime: 0.4)
        let time = 8.375
        let single = runtime.playbackTimes(layerIDs: order.keys, sceneTime: time)
        let composite = runtime.playbackTimes(layerIDs: cohort, sceneTime: time)
        let emptyKeyView = runtime.playbackTimes(layerIDs: [Int: Bool]().keys, sceneTime: time)
        let emptySet = runtime.playbackTimes(layerIDs: Set<Int>(), sceneTime: time)
        runtime.retire(layerIDs: [7])
        let after = runtime.playbackTimes(layerIDs: order.keys, sceneTime: time)
        return [
            "setup": setup && isSuccess(paused),
            "timeIdenticalAcrossCollectionShapes": single == composite && single.count == 2,
            "unknownNeverPublishes": single[22] == nil,
            "noRequestsRemainEmpty": emptyKeyView.isEmpty && emptySet.isEmpty,
            "retirementKeepsOtherClock": after.count == 1 && after[8] == single[8],
        ]
    }

    static func batchAdmissionChecks(animation: SceneSpriteAnimation) -> [String: Bool] {
        let runtime = SceneTextureAnimationPlaybackRuntime()
        let control = SceneTextureAnimationPlaybackRuntime()
        for layer in 1...128 {
            for candidate in [runtime, control] {
                precondition(isSuccess(candidate.register(
                    layerID: layer, sourceIdentity: "shared", animation: animation
                )))
            }
        }
        let time = 0.625
        let commands: [SceneTextureAnimationCommand] = [
            .init(layerID: 2, action: .setRate(-1)),
            .init(layerID: 1, action: .setFrame(1)),
            .init(layerID: 2, action: .join),
            .init(layerID: 1, action: .pause),
            .init(layerID: 2, action: .setRate(2)),
            .init(layerID: 1, action: .join),
            .init(layerID: 1, action: .pause),
        ]
        func failed(
            _ input: [SceneTextureAnimationCommand],
            _ reason: SceneTextureAnimationPlaybackRuntime.Failure
        ) -> Bool {
            guard case .failure(reason) = runtime.validate(input),
                  case .failure(reason) = runtime.apply(input, sceneTime: time) else { return false }
            return runtime.snapshots(sceneTime: time) == control.snapshots(sceneTime: time)
                && runtime.snapshots(sceneTime: 9) == control.snapshots(sceneTime: 9)
        }
        let before = runtime.snapshots(sceneTime: 9)
        var facts = ["readOnlyAdmission": isSuccess(runtime.validate(commands))
            && runtime.snapshots(sceneTime: 9) == before]
        facts["orderedApply"] = isSuccess(runtime.apply(commands, sceneTime: time))
        for command in commands {
            precondition(isSuccess(control.apply([command], sceneTime: time)))
        }
        facts["orderedApply"] = facts["orderedApply"]!
            && runtime.snapshots(sceneTime: 9) == control.snapshots(sceneTime: 9)
            && runtime.playbackTimes(layerIDs: [1, 2, 128], sceneTime: 0.875) == [1: 0.625, 2: 1.125, 128: 0.875]
        let join = SceneTextureAnimationCommand(layerID: 1, action: .join)
        let noLayer = SceneTextureAnimationCommand(layerID: 0, action: .join)
        let invalidFrame = SceneTextureAnimationCommand(layerID: 2, action: .setFrame(.nan))
        let invalidRate = SceneTextureAnimationCommand(layerID: 1, action: .setRate(.infinity))
        facts["rollbackAndFirstFailure"] = failed([join, invalidFrame, invalidRate, noLayer], .invalidFrame(layerID: 2))
            && failed([join, invalidRate, noLayer], .invalidRate(layerID: 1))
            && failed([join, noLayer, invalidFrame], .unknownLayer(layerID: 0))
        facts["budgetOverridesInvalidPayload"] = failed(
            Array(repeating: noLayer, count: 65), .commandBudgetExceeded
        )
        let atBoundary = Array(repeating: join, count: 64)
        facts["exactBudgetAndEmptyBatch"] = isSuccess(runtime.validate(atBoundary))
            && isSuccess(runtime.apply(atBoundary, sceneTime: time))
            && isSuccess(runtime.validate([]))
            && isSuccess(runtime.apply([], sceneTime: .nan))
            && runtime.snapshots(sceneTime: 9)[1]?.isPlaying == true

        runtime.retire(layerIDs: [1])
        facts["commitRechecksRetiredLayer"] = isSuccess(control.validate(commands))
            && isFailure(runtime.apply(commands, sceneTime: time))
            && runtime.snapshots(sceneTime: 9)[2] == control.snapshots(sceneTime: 9)[2]
        return facts
    }

    static func sidecarInputChecks(root: URL, data: Data) throws -> [String: Bool] {
        let primary = root.appendingPathComponent("primary")
        let lower = root.appendingPathComponent("lower")
        let other = root.appendingPathComponent("other")
        for folder in [primary, lower, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in [primary, lower] {
            try Data([1]).write(to: folder.appendingPathComponent("atlas.tex"))
        }
        try data.write(to: lower.appendingPathComponent("atlas.tex-json"))
        var view = SceneResourceView(projectRootURL: lower, packageRootURL: primary,
                                     stockAssetsRootURL: nil)
        let input = SceneResourceView.FileInput.resource(view.resolvedResource(relativePath: "atlas.tex")!)
        var checks = ["missingSidecarDoesNotFallThrough": try SceneSpriteAnimation.nominalFrameSize(
            from: input, expectedFrameCount: 3) == nil]
        try data.write(to: primary.appendingPathComponent("atlas.tex-json"))
        checks["sameRootSidecar"] = try SceneSpriteAnimation.nominalFrameSize(
            from: input, expectedFrameCount: 3) == SIMD2(100, 50)
        let raw = "particles\\I.tex"
        try Data([1]).write(to: primary.appendingPathComponent(raw))
        try data.write(to: primary.appendingPathComponent(raw + "-json"))
        view = SceneResourceView(projectRootURL: primary, packageRootURL: nil, stockAssetsRootURL: nil)
        let rawInput = SceneResourceView.FileInput.resource(view.resolvedResource(relativePath: "particles/i.tex")!)
        checks["selectedRawSibling"] = try SceneSpriteAnimation.nominalFrameSize(
            from: rawInput, expectedFrameCount: 3) == SIMD2(100, 50)
        do {
            _ = try SceneSpriteAnimation.nominalFrameSize(from: input, expectedFrameCount: 3,
                checkCancellation: { throw ProbeStop.cancelled })
            checks["cancelPropagates"] = false
        } catch ProbeStop.cancelled { checks["cancelPropagates"] = true }
        do {
            _ = try SceneSpriteAnimation.nominalFrameSize(from: input, expectedFrameCount: 3,
                checkCancellation: { throw CocoaError(.userCancelled) })
            checks["cocoaCancelPropagates"] = false
        } catch let error as CocoaError where error.code == .userCancelled {
            checks["cocoaCancelPropagates"] = true
        }
        try FileManager.default.removeItem(at: primary.appendingPathComponent("atlas.tex-json"))
        try FileManager.default.createSymbolicLink(at: primary.appendingPathComponent("atlas.tex-json"),
            withDestinationURL: lower.appendingPathComponent("atlas.tex-json"))
        do {
            _ = try SceneSpriteAnimation.nominalFrameSize(from: input, expectedFrameCount: 3)
            checks["sidecarEscapePropagates"] = false
        } catch SceneResourceView.ReadError.symlinkEscape { checks["sidecarEscapePropagates"] = true }
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: primary)
        let aliasRoot = SceneResourceView.Root(source: .loose, url: alias,
            index: SceneResourceIndex(rootURL: alias, resources: []))
        let aliasInput = SceneResourceView.FileInput.resource(aliasRoot.handle(relativePath: "atlas.tex", exact: true)!)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        do {
            _ = try SceneSpriteAnimation.nominalFrameSize(from: aliasInput, expectedFrameCount: 3)
            checks["rootChangePropagates"] = false
        } catch SceneResourceView.ReadError.sourceChanged { checks["rootChangePropagates"] = true }
        return checks
    }

    static func spriteFrame(
        originX: Float,
        duration: Float = 1
    ) -> SceneTexContainer.SpriteFrame {
        .init(
            imageIndex: 0,
            duration: duration,
            origin: SIMD2(originX, 0),
            xAxis: SIMD2(0.25, 0),
            yAxis: SIMD2(0, 1)
        )
    }

    static func isSuccess<T, E>(_ result: Result<T, E>) -> Bool {
        if case .success = result { return true }
        return false
    }

    static func isFailure<T, E>(_ result: Result<T, E>) -> Bool {
        if case .failure = result { return true }
        return false
    }
}
'''


class SceneTextureAnimationScriptTests(unittest.TestCase):
    def test_atlas_transform_reuses_prepared_frame_end_times(self) -> None:
        source = (
            REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Animation/SceneSpriteAnimation.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("var upper = frameEndTimes.count", source)
        self.assertIn("if remaining < frameEndTimes[middle]", source)
        self.assertNotIn("for frame in frames", source)

    def test_wrapper_parsing_and_scene_time_atlas_playback(self) -> None:
        with tempfile.TemporaryDirectory(prefix="scene-texture-animation-") as temp_dir:
            temp_path = Path(temp_dir)
            harness_path = temp_path / "Harness.swift"
            executable_path = temp_path / "harness"
            harness_path.write_text(HARNESS, encoding="utf-8")
            env = os.environ.copy()
            env["CLANG_MODULE_CACHE_PATH"] = str(temp_path / "clang-cache")
            env["SWIFT_MODULECACHE_PATH"] = str(temp_path / "swift-cache")
            compilation = subprocess.run(
                [
                    "swiftc",
                    *map(str, SWIFT_SOURCES),
                    str(harness_path),
                    "-o",
                    str(executable_path),
                ],
                cwd=REPOSITORY_ROOT,
                env=env,
                capture_output=True,
                text=True,
            )
            if compilation.returncode != 0:
                raise AssertionError(compilation.stderr)
            result = subprocess.run(
                [str(executable_path)],
                cwd=REPOSITORY_ROOT,
                env=env,
                capture_output=True,
                text=True,
            )

        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertTrue(all(payload["retirement"].values()), payload["retirement"])
        self.assertTrue(all(payload["batchAdmission"].values()), payload["batchAdmission"])
        self.assertTrue(all(payload["surfaceCollections"].values()), payload["surfaceCollections"])
        self.assertTrue(all(payload["sourceEncoding"].values()), payload["sourceEncoding"])
        self.assertTrue(all(payload["inputChecks"].values()), payload["inputChecks"])
        self.assertEqual(payload["parsedCount"], 1)
        self.assertEqual(payload["invalidTimelinesRejected"], [True, True])
        self.assertTrue(payload["zeroDurationPreserved"])
        self.assertEqual(payload["boundaryAgreement"], [True] * 11)
        self.assertEqual(payload["localBoundaryAgreement"], [True] * 24)
        self.assertEqual(payload["boundaryFrames"], [1, 1, 1, 0, 0, 0, 0, 0, 0, 2, 1])
        self.assertEqual(payload["host"], "visible")
        self.assertEqual(payload["source"], "self-authored-fixture")
        self.assertEqual(payload["keys"], ["script", "scriptproperties", "user", "value"])
        self.assertEqual(payload["user"], "fireworks")
        self.assertTrue(payload["authoredValue"])
        self.assertEqual(payload["initialDelay"], 0.5)
        self.assertEqual(payload["delayBounds"], [0, 1.5])
        self.assertEqual(
            [round(value, 3) for value in payload["atlasSceneTimes"]],
            [0, 0.999, 1, 1.999, 2, 2.999, 3, 4],
        )
        self.assertEqual(payload["atlasOrigins"], [0, 0, 0.25, 0.25, 0.5, 0.5, 0, 0.25])
        self.assertEqual(payload["nominalAspects"], [2, 2, 2])
        self.assertEqual(payload["rotatedRawAspect"], 2)
        self.assertEqual(payload["sidecarAccepted"], [100, 50])
        self.assertTrue(payload["sidecarMismatchRejected"])
        self.assertTrue(payload["sidecarInvalidDimensionsRejected"])
        self.assertTrue(payload["sidecarBooleanRejected"])
        self.assertEqual(payload["sidecarInvalidFrameCountsRejected"], [True] * 5)
        self.assertEqual(payload["invalidSidecarPlaybackPreserved"], [True] * 5)
        self.assertTrue(payload["registrationsAccepted"])
        self.assertTrue(payload["conflictRejected"])
        self.assertTrue(payload["variableAccepted"])
        self.assertEqual(payload["variableAtOne"], 1)
        self.assertEqual(payload["sharedAtHalf"], [0, 0])
        self.assertTrue(payload["setFrameAccepted"])
        self.assertEqual(payload["detachedAtOne"], [1, 1])
        self.assertTrue(payload["pauseAccepted"])
        self.assertEqual(payload["pausedAtThree"], 1)
        self.assertTrue(payload["reverseAccepted"])
        self.assertEqual(payload["reversedAtQuarter"], 1)
        self.assertTrue(payload["atomicFailureRejected"])
        self.assertTrue(payload["fractionalFrameRejected"])
        self.assertTrue(payload["stopAccepted"])
        self.assertEqual(payload["stopped"], [0, 0])
        self.assertTrue(payload["joinAccepted"])
        self.assertEqual(payload["joined"], [2, 2, 1])
        self.assertEqual(payload["playbackTimes"], [2, 2])



if __name__ == "__main__":
    unittest.main()
