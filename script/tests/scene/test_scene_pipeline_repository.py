#!/usr/bin/env python3

from __future__ import annotations

import shutil
import unittest
from pathlib import Path

from script.tests.scene.test_scene_directional_shadow import run_swift


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
REPOSITORY_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Metal/SceneImageEffectPipelineRepository.swift"
)

POINT_VOLUME_SHADER = REPOSITORY_SOURCE.parent.parent / "Lighting/ScenePointVolume.metal"
PLAYBACK_QUALITY_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift"

HARNESS = r'''
import Foundation
import Metal

final class Counter {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    func read() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class SceneSpotLightPipeline {
    static let attempts = Counter()
    let deviceRegistryID: UInt64

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        Self.attempts.increment()
        deviceRegistryID = device.registryID
    }
}

final class ScenePointVolumePipeline {
    static var attempts: [[Bool]] = []
    static var failsSixPoint = true
    static var failsFourPoint = false

    init?(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat,
          usesSixPointQuadrature: Bool = false, usesDepth: Bool = true) {
        Self.attempts.append([usesDepth, usesSixPointQuadrature])
        if usesSixPointQuadrature ? Self.failsSixPoint : Self.failsFourPoint { return nil }
    }
}

final class SceneLayerColorBlendPipelineState {
    static let attempts = Counter()
    let deviceRegistryID: UInt64

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        Self.attempts.increment()
        deviceRegistryID = device.registryID
    }
}

final class SceneLitImageLayerPipeline {
    static let attempts = Counter()
    let deviceRegistryID: UInt64

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat, puppetAtlas: Bool = false) {
        Self.attempts.increment()
        deviceRegistryID = device.registryID
    }
}

enum ScenePuppetClipping {
    static let attempts = Counter()
    static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        attempts.increment()
        return nil
    }
}

struct SceneImageLayerPipeline {
    enum BlendMode { case additive, alphaWeightedAdditive }
    init?(device: MTLDevice, pixelFormat: MTLPixelFormat, blendMode: BlendMode) {}
    static func preparePuppetReflection(device: MTLDevice, pixelFormat: MTLPixelFormat,
                                        atlas: Bool = false) -> MTLRenderPipelineState? { nil }
}

@main
enum Harness {
    // The dedicated blur/color-key slots were retired with the dedicated
    // effect runtimes; the surviving spot-light slot must keep the same
    // lazy, shared, thread-safe resolution contract.
    static func concurrentSpotLight(
        _ repository: SceneImageEffectPipelineRepository,
        count: Int
    ) -> [SceneSpotLightPipeline] {
        let queue = DispatchQueue(
            label: "scene.pipeline.repository.spot-light",
            attributes: .concurrent
        )
        let group = DispatchGroup()
        let lock = NSLock()
        var values: [SceneSpotLightPipeline] = []
        for _ in 0..<count {
            group.enter()
            queue.async {
                if let value = repository.spotLight() {
                    lock.lock()
                    values.append(value)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.wait()
        return values
    }

    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "PipelineRepositoryHarness", code: 1)
        }
        let first = SceneImageEffectPipelineRepository(device: device)
        let second = SceneImageEffectPipelineRepository(device: device)
        let attemptsAfterConstruction = SceneSpotLightPipeline.attempts.read()
        let colorBlendAttemptsAfterConstruction =
            SceneLayerColorBlendPipelineState.attempts.read()

        let clippingBeforePreparation = first.puppetClipping == nil
            && ScenePuppetClipping.attempts.read() == 0
        _ = first.preparePuppetClipping()
        _ = first.preparePuppetClipping()
        for _ in 0..<128 { _ = first.puppetClipping }
        let clippingFailureCached = first.puppetClipping == nil
            && ScenePuppetClipping.attempts.read() == 1
        _ = second.preparePuppetClipping()
        let clippingRepositoriesIndependent = ScenePuppetClipping.attempts.read() == 2

        let litBeforePreparation = first.litImageLayer == nil
        let litAttemptsBeforePreparation = SceneLitImageLayerPipeline.attempts.read()
        let litPrepared = first.prepareLitImageLayer()
        let litFirst = first.litImageLayer
        for _ in 0..<128 { _ = first.litImageLayer }
        let litFrameReadsDidNotCompile = SceneLitImageLayerPipeline.attempts.read() == 1
            && first.litImageLayer === litFirst

        let firstValues = concurrentSpotLight(first, count: 128)
        let firstIDs = Set(firstValues.map(ObjectIdentifier.init))
        _ = second.spotLight()
        let firstColorBlend = first.layerColorBlendState()
        let firstColorBlendAgain = first.layerColorBlendState()
        let secondColorBlend = second.layerColorBlendState()

        let ultra = SceneImageEffectPipelineRepository(device: device, usesSixPointQuadrature: true)
        let pointWasUnprepared = ScenePointVolumePipeline.attempts.isEmpty
        let fallback = ultra.pointVolume()?.pipeline(for: .ultra)
        let canvasFallback = ultra.pointVolume(usesDepth: false)?.pipeline(for: .ultra)
        let fallbackWasReused = fallback != nil && ultra.pointVolume()?.pipeline(for: .ultra) === fallback
            && canvasFallback != nil && canvasFallback !== fallback
            && ultra.pointVolume(usesDepth: false)?.pipeline(for: .ultra) === canvasFallback
            && ultra.pointVolume()?.supportsBothOrders == false

        ScenePointVolumePipeline.failsSixPoint = false
        let high = SceneImageEffectPipelineRepository(device: device)
        let both = high.pointVolume(usesDepth: false)!
        let highPipeline = both.pipeline(for: .enabled), ultraPipeline = both.pipeline(for: .ultra)
        let preparedBothOrders = both.supportsBothOrders && highPipeline != nil
            && ultraPipeline != nil && highPipeline !== ultraPipeline && both.pipeline(for: .disabled) == nil
            && high.pointVolume(usesDepth: false)?.pipeline(for: .enabled) === highPipeline
            && high.pointVolume(usesDepth: false)?.pipeline(for: .ultra) === ultraPipeline
        ScenePointVolumePipeline.failsFourPoint = true
        let onlySix = SceneImageEffectPipelineRepository(device: device, usesSixPointQuadrature: true).pointVolume()!
        let preservesOnlySix = onlySix.pipeline(for: .ultra) != nil && !onlySix.supportsBothOrders
            && onlySix.pipeline(for: .enabled) == nil

        let result: [String: Any] = [
            "pointWasUnprepared": pointWasUnprepared,
            "pointFallbackReused": fallbackWasReused,
            "pointBothOrdersPreparedOnce": preparedBothOrders,
            "pointFourFailureKeepsSix": preservesOnlySix,
            "pointAttempts": ScenePointVolumePipeline.attempts,
            "clippingPreparedOnce": clippingBeforePreparation && clippingFailureCached,
            "clippingRepositoriesIndependent": clippingRepositoriesIndependent,
            "litPreparedOnce": litBeforePreparation && litAttemptsBeforePreparation == 0
                && litPrepared && litFrameReadsDidNotCompile,
            "attemptsAfterConstruction": attemptsAfterConstruction,
            "colorBlendAttemptsAfterConstruction":
                colorBlendAttemptsAfterConstruction,
            "firstSpotLightValueCount": firstValues.count,
            "firstSpotLightIdentityCount": firstIDs.count,
            "spotLightAttemptsAcrossTwoRepositories":
                SceneSpotLightPipeline.attempts.read(),
            "deviceMatches": firstValues.allSatisfy {
                $0.deviceRegistryID == device.registryID
            },
            "firstColorBlendReused": firstColorBlend != nil
                && firstColorBlendAgain === firstColorBlend,
            "colorBlendAttemptsAcrossTwoRepositories":
                SceneLayerColorBlendPipelineState.attempts.read(),
            "colorBlendDeviceMatches": firstColorBlend?.deviceRegistryID
                    == device.registryID
                && secondColorBlend?.deviceRegistryID == device.registryID,
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
'''


class ScenePipelineRepositoryTests(unittest.TestCase):
    def test_slots_are_lazy_shared_thread_safe_and_cache_failures(self) -> None:
        if shutil.which("swiftc") is None:
            self.skipTest("swiftc is unavailable")
        result = run_swift([REPOSITORY_SOURCE, PLAYBACK_QUALITY_SOURCE], HARNESS, label="point-volume-fallback",
                           metal_sources=[POINT_VOLUME_SHADER])

        self.assertTrue(result["pointWasUnprepared"])
        self.assertTrue(result["pointFallbackReused"])
        self.assertTrue(result["pointBothOrdersPreparedOnce"])
        self.assertTrue(result["pointFourFailureKeepsSix"])
        self.assertEqual(result["pointAttempts"],
                         [[True, True], [True, False], [False, True], [False, False],
                          [False, False], [False, True], [True, True], [True, False]])
        self.assertTrue(result["litPreparedOnce"])
        self.assertTrue(result["clippingPreparedOnce"])
        self.assertTrue(result["clippingRepositoriesIndependent"])
        self.assertEqual(result["attemptsAfterConstruction"], 0)
        self.assertEqual(result["colorBlendAttemptsAfterConstruction"], 0)
        self.assertEqual(result["firstSpotLightValueCount"], 128)
        self.assertEqual(result["firstSpotLightIdentityCount"], 1)
        self.assertEqual(result["spotLightAttemptsAcrossTwoRepositories"], 2)
        self.assertTrue(result["deviceMatches"])
        self.assertTrue(result["firstColorBlendReused"])
        self.assertEqual(result["colorBlendAttemptsAcrossTwoRepositories"], 2)
        self.assertTrue(result["colorBlendDeviceMatches"])


if __name__ == "__main__":
    unittest.main()
