#!/usr/bin/env python3
"""Bounded particle audio response execution gate."""

from __future__ import annotations

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SOURCE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SWIFT_SOURCES = [
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinition.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleInitializer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleAudioResponsePlan.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleVortex.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleRemapValue.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleReduceMovement.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleCollisionPlane.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleCollisionSphere.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePositionAroundControlPoint.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePositionBetweenControlPoints.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Format/SceneAuthoredNumericInput.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser+Operator.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleDefinitionParser+InstanceOverride.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleWorldSpacePlan.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleBoids.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulationSupport.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleBuffer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulationDiagnostic.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleControlPointForce.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+ControlPointForce.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+ReduceMovement.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Collision.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+PositionAroundControlPoint.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+PositionBetweenControlPoints.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+MaintainControlPointDistance.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Boids.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+AudioResponse.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Vortex.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleCapVelocity.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+CapVelocity.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePeriodicEmission.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleLayerImageEmissionMap.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Format/SceneBCTextureDecoder.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleUnaryOperatorPlans.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleOscillationCache.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleStepSnapshotRecorder.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticlePlaybackModels.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Operators.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+ExplicitEmission.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleRuntime+PlaybackTransaction.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Initializer.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+Random.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleSimulator+InstanceOverride.swift",
    SOURCE_ROOT / "Format/ScenePkgReader.swift",
]

HARNESS_SOURCE = r'''
import Foundation

@main
enum Harness {
    static func main() throws {
        let silence = SceneParticleAudioInput.silent
        let active = SceneParticleAudioInput(
            left: Array(repeating: 1, count: 16),
            right: Array(repeating: 1, count: 16),
            generation: 7
        )
        let publishedSilence = SceneParticleAudioInput(
            left: Array(repeating: 0, count: 16),
            right: Array(repeating: 0, count: 16),
            generation: 7
        )
        let asymmetric = SceneParticleAudioInput(
            left: [0.5, 1] + Array(repeating: 0, count: 14),
            right: Array(repeating: 0, count: 16)
        )

        let leftPlan = plan(mode: 1, bounds: .vector([0, 1]), exponent: 2)
        let rightPlan = plan(mode: 2, bounds: .vector([0, 1]), exponent: 2)
        let centerPlan = plan(mode: 3, bounds: .vector([0, 1]), exponent: 2)
#if DEBUG
        let publishedSilenceEvaluation = centerPlan
            .evaluateForExecutionObservation(publishedSilence)
#endif

        var silentEmitter = simulator(emitterJSON, seed: 1, step: 0.1)
        var activeEmitter = simulator(emitterJSON, seed: 1, step: 0.1)
        var partitionedEmitter = simulator(emitterJSON, seed: 1, step: 0.1)
        silentEmitter.advance(by: 1, audioInput: silence)
        activeEmitter.advance(by: 1, audioInput: active)
        partitionedEmitter.advance(by: 0.4, audioInput: active)
        partitionedEmitter.advance(by: 0.6, audioInput: active)

        var authorOffEmitter = simulator(authorOffEmitterJSON, seed: 1, step: 0.1)
        authorOffEmitter.advance(by: 1, audioInput: silence)
        var residualSilent = simulator(residualEmitterJSON, seed: 1, step: 0.1)
        var residualActive = simulator(residualEmitterJSON, seed: 1, step: 0.1)
        var residualOff = simulator(residualOffEmitterJSON, seed: 1, step: 0.1)
        residualSilent.advance(by: 1, audioInput: silence)
        residualActive.advance(by: 1, audioInput: active)
        residualOff.advance(by: 1, audioInput: active)
        var invalidEmitter = simulator(invalidEmitterJSON, seed: 1, step: 0.1)
        invalidEmitter.advance(by: 1, audioInput: active)

        var silentInitializer = simulator(turbulentInitializerJSON, seed: 7, step: 0.1)
        var activeInitializer = simulator(turbulentInitializerJSON, seed: 7, step: 0.1)
        silentInitializer.advance(by: 0.1, audioInput: silence)
        activeInitializer.advance(by: 0.1, audioInput: active)
        var fixedPhaseSilent = simulator(fixedPhaseInitializerJSON, seed: 7, step: 0.1)
        var fixedPhaseActive = simulator(fixedPhaseInitializerJSON, seed: 7, step: 0.1)
        fixedPhaseSilent.advance(by: 0.1, audioInput: silence)
        fixedPhaseActive.advance(by: 0.1, audioInput: active)
        var publishedSilenceInitializer = simulator(
            repeatingTurbulentInitializerJSON, seed: 7, step: 0.1
        )
        publishedSilenceInitializer.advance(by: 1, audioInput: publishedSilence)

        var silentTurbulence = simulator(turbulenceJSON, seed: 9, step: 0.1)
        var activeTurbulence = simulator(turbulenceJSON, seed: 9, step: 0.1)
        silentTurbulence.advance(by: 0.1, audioInput: silence)
        activeTurbulence.advance(by: 0.1, audioInput: active)

        var silentVortex = simulator(vortexJSON, seed: 11, step: 1)
        var activeVortex = simulator(vortexJSON, seed: 11, step: 1)
        silentVortex.advance(by: 1, audioInput: silence)
        activeVortex.advance(by: 1, audioInput: active)

#if DEBUG
        let emitterObservations = activeEmitter.consumeAudioEvaluationObservations()
        let initializerObservations = activeInitializer.consumeAudioEvaluationObservations()
        let turbulenceObservations = activeTurbulence.consumeAudioEvaluationObservations()
        let vortexObservations = activeVortex.consumeAudioEvaluationObservations()
        let rollbackEmitter = simulator(emitterJSON, seed: 13, step: 0.1)
        let rollbackSnapshot = rollbackEmitter.frameSnapshot()
        rollbackEmitter.advance(by: 0.1, audioInput: active)
        let rejectedObservationCount = rollbackEmitter
            .consumeAudioEvaluationObservations().count
        rollbackEmitter.restoreFrame(rollbackSnapshot)
        let observationsAfterRestore = rollbackEmitter
            .consumeAudioEvaluationObservations().count
        rollbackEmitter.advance(by: 0.1, audioInput: active)
        let retryObservations = rollbackEmitter.consumeAudioEvaluationObservations()
#endif

        var payload: [String: Any] = [
            "leftResponse": leftPlan.evaluate(asymmetric),
            "rightResponse": rightPlan.evaluate(asymmetric),
            "rightActiveResponse": rightPlan.evaluate(active),
            "centerResponse": centerPlan.evaluate(asymmetric),
            "publishedSilenceResponse": centerPlan.evaluate(publishedSilence),
            "invalidPlans": invalidPlans(),
            "silentEmitterCount": silentEmitter.particles.count,
            "activeEmitterCount": activeEmitter.particles.count,
            "emitterPartitioned": activeEmitter.particles == partitionedEmitter.particles,
            "continuousEmitterCurve": continuousEmitterCurve(),
            "authorOffEmitterCount": authorOffEmitter.particles.count,
            "residualEmitterCount": residualSilent.particles.count,
            "residualEmitterMatchesOff": residualSilent.particles == residualOff.particles,
            "residualEmitterIgnoresAudio": residualSilent.particles == residualActive.particles,
            "invalidEmitterCount": invalidEmitter.particles.count,
            "initializerSilent": vector(silentInitializer.particles[0].velocity),
            "initializerActive": vector(activeInitializer.particles[0].velocity),
            "fixedPhaseStable": fixedPhaseSilent.particles == fixedPhaseActive.particles,
            "publishedSilenceInitializerCount": publishedSilenceInitializer.particles.count,
            "turbulenceSilent": vector(silentTurbulence.particles[0].velocity),
            "turbulenceActive": vector(activeTurbulence.particles[0].velocity),
            "vortexSilent": vector(silentVortex.particles[0].velocity),
            "vortexActive": vector(activeVortex.particles[0].velocity),
            "simulatorHasDiagnosticStorage": Mirror(reflecting: activeEmitter).children
                .contains { $0.label == "diagnostics" },
            "snapshotHasDiagnosticStorage": Mirror(reflecting: activeEmitter.frameSnapshot()).children
                .contains { $0.label == "diagnostics" },
        ]
#if DEBUG
        payload["invalidEmitterDiagnostics"] = invalidEmitter.diagnostics.map(\.kind.rawValue)
        payload["vortexDiagnostics"] = activeVortex.diagnostics.map(\.kind.rawValue).sorted()
        payload["publishedSilenceSelectedNonZero"] = publishedSilenceEvaluation.selectedNonZeroInputCount
        payload["publishedSilenceObservationCount"] = publishedSilenceInitializer.consumeAudioEvaluationObservations().count
        payload["audioObservations"] = [
                emitterObservations,
                initializerObservations,
                turbulenceObservations,
                vortexObservations,
            ].flatMap { $0 }.map { observation($0) }
        payload["rejectedObservationCount"] = rejectedObservationCount
        payload["observationsAfterRestore"] = observationsAfterRestore
        payload["retryObservations"] = retryObservations.map { observation($0) }
#endif
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func continuousEmitterCurve() -> [String: [Int]] {
        func input(_ left: [Float], _ right: [Float]) -> SceneParticleAudioInput {
            .init(left: left + Array(repeating: 0, count: 16 - left.count),
                right: right + Array(repeating: 0, count: 16 - right.count), generation: 8)
        }
        func counts(
            _ source: SceneParticleAudioInput, exponent: Double = 1, mode: Int = 3,
            bounds: String = "0.25 0.75", first: Int = 1, last: Int = 3,
            name: String = "boxrandom", instantaneous: Int = 0
        ) -> [Int] {
            let json = """
            {"material":"renamed.json","maxcount":100,
             "emitter":[{"id":72,"name":"\(name)","rate":64,"instantaneous":\(instantaneous),
                 "distancemax":0,"audioprocessingmode":\(mode),"audioprocessingexponent":\(exponent),
                 "audioprocessingbounds":"\(bounds)","audioprocessingfrequencystart":\(first),
                 "audioprocessingfrequencyend":\(last)}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
             "renderer":[{"name":"sprite"}]}
            """
            let particles = simulator(json, seed: 1, step: 0.125)
            particles.advance(by: 1, audioInput: source)
            let during = particles.particles.count
            particles.advance(by: 1, audioInput: .silent)
            return [during, particles.particles.count]
        }
        let soft = input([0, 0.375], [0, 0.375])
        let split = input([0, 1.25], [0, 0, 0, 1.25])
        let loud = input([0, 1.25], [0, 1.25])
        let nearTop = input([0, 0.71875], [0, 0.71875])
        return [
            "cubic": counts(soft),
            "renamedReversedSphere": counts(soft, first: 3, last: 1, name: "sphererandom"),
            "wrongBand": counts(loud, first: 2, last: 3),
            "left": counts(split, mode: 1, bounds: "0.65 0.85"),
            "right": counts(split, mode: 2, bounds: "0.65 0.85"),
            "quietLeft": counts(input([], [0, 1.25]), mode: 1),
            "quietRight": counts(input([0, 1.25], []), mode: 2),
            "sameBandCenter": counts(split, bounds: "0.65 0.85"),
            "highExponent": counts(loud, exponent: 100),
            "cubicBeforeHighExponent": counts(nearTop, exponent: 100),
            "invalidExponent": counts(loud, exponent: 0),
            "outOfScopeBurst": counts(loud, exponent: 100, instantaneous: 1),
        ]
    }

    private static func plan(
        mode: Int,
        bounds: SceneParticleNumericValue?,
        exponent: Double,
        start: Int? = nil,
        end: Int? = nil
    ) -> SceneParticleAudioResponsePlan {
        SceneParticleAudioResponsePlan(.init(
            mode: mode, bounds: bounds, exponent: exponent,
            frequencyStart: start, frequencyEnd: end
        ))!
    }

    private static func invalidPlans() -> [Bool] {
        [
            SceneParticleAudioResponse(mode: 9, bounds: nil, exponent: nil,
                frequencyStart: nil, frequencyEnd: nil),
            SceneParticleAudioResponse(mode: 1, bounds: .vector([1, 0]), exponent: nil,
                frequencyStart: nil, frequencyEnd: nil),
            SceneParticleAudioResponse(mode: 1, bounds: nil, exponent: -1,
                frequencyStart: nil, frequencyEnd: nil),
            SceneParticleAudioResponse(mode: 1, bounds: nil, exponent: nil,
                frequencyStart: 0, frequencyEnd: 16),
        ].map { SceneParticleAudioResponsePlan($0) == nil }
    }

    private static func simulator(
        _ source: String, seed: UInt64, step: Double
    ) -> SceneParticleSimulator {
        let root = try! JSONSerialization.jsonObject(
            with: Data(source.utf8)
        ) as! [String: Any]
        return SceneParticleSimulator(
            definition: SceneParticleDefinitionParser().parse(root: root),
            seed: seed,
            fixedTimeStep: step
        )
    }

    private static func vector(_ value: SIMD3<Double>) -> [Double] {
        [value.x, value.y, value.z]
    }

#if DEBUG
    private static func observation(
        _ value: SceneParticleAudioEvaluationObservation
    ) -> [String: Any] {
        [
            "kind": value.componentKind.rawValue,
            "index": value.componentIndex,
            "generation": value.generation,
            "channel": value.channel,
            "frequencyStart": value.frequencyStart,
            "frequencyEnd": value.frequencyEnd,
            "selectedNonZero": value.selectedNonZeroInputCount,
        ]
    }
#endif

    private static let emitterJSON = #"""
    {"material":"p.json","maxcount":100,
     "emitter":[{"name":"boxrandom","rate":60,"distancemax":0,"audioprocessingmode":3}],
     "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
     "renderer":[{"name":"sprite"}]}
    """#
    private static let authorOffEmitterJSON = emitterJSON.replacingOccurrences(
        of: #""audioprocessingmode":3"#, with: #""audioprocessingmode":0"#
    )
    private static let residualEmitterJSON = emitterJSON.replacingOccurrences(
        of: #""audioprocessingmode":3"#,
        with: #""audioprocessingbounds":"0.8 1","audioprocessingexponent":2,"audioprocessingfrequencystart":2,"audioprocessingfrequencyend":12"#
    )
    private static let residualOffEmitterJSON = residualEmitterJSON.replacingOccurrences(
        of: #""name":"boxrandom""#, with: #""name":"boxrandom","audioprocessingmode":0"#
    )
    private static let invalidEmitterJSON = emitterJSON.replacingOccurrences(
        of: #""audioprocessingmode":3"#, with: #""audioprocessingmode":9"#
    )
    private static let turbulentInitializerJSON = #"""
    {"material":"p.json","maxcount":1,
     "emitter":[{"name":"boxrandom","instantaneous":1,"distancemax":0}],
     "initializer":[{"name":"lifetimerandom","min":2,"max":2},{"name":"turbulentvelocityrandom","forward":"0 1 0","right":"1 0 0","phasemin":0.7,"phasemax":1.4,"scale":0.2,"speedmin":25,"speedmax":25,"audioprocessingmode":3}],
     "renderer":[{"name":"sprite"}]}
    """#
    private static let fixedPhaseInitializerJSON = turbulentInitializerJSON
        .replacingOccurrences(of: #""phasemin":0.7,"phasemax":1.4"#,
                              with: #""phasemin":0.7,"phasemax":0.7"#)
    private static let repeatingTurbulentInitializerJSON = #"""
    {"material":"p.json","maxcount":100,
     "emitter":[{"name":"boxrandom","rate":60,"distancemax":0}],
     "initializer":[{"name":"lifetimerandom","min":10,"max":10},{"name":"turbulentvelocityrandom","forward":"0 1 0","right":"1 0 0","phasemin":0.7,"phasemax":0.7,"scale":0.2,"speedmin":25,"speedmax":25,"audioprocessingmode":3}],
     "renderer":[{"name":"sprite"}]}
    """#
    private static let turbulenceJSON = #"""
    {"material":"p.json","maxcount":1,
     "emitter":[{"name":"boxrandom","instantaneous":1,"distancemax":0,"origin":"128 42 -19"}],
     "initializer":[{"name":"lifetimerandom","min":2,"max":2}],
     "operator":[{"name":"turbulence","mask":"1 1 0","scale":0.02,"speedmin":25,"speedmax":25,"phasemin":1,"phasemax":1,"timescale":0,"audioprocessingmode":3}],
     "renderer":[{"name":"sprite"}]}
    """#
    private static let vortexJSON = #"""
    {"material":"p.json","maxcount":1,
     "emitter":[{"name":"boxrandom","instantaneous":1,"origin":"10 0 0","distancemax":0}],
     "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
     "operator":[{"name":"vortex","axis":"0 0 1","distanceinner":0,"distanceouter":10,"speedinner":0,"speedouter":100,"audioprocessingmode":3}],
     "renderer":[{"name":"sprite"}]}
    """#
}
'''


class SceneParticleAudioResponseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-particle-audio-response-"
        )
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS_SOURCE, encoding="utf-8")
        results = {}
        for mode, flags in [("debug", ["-O", "-D", "DEBUG"]), ("release", ["-O"])]:
            binary = directory / ("scene-particle-audio-response-" + mode)
            compilation = subprocess.run(
                ["/usr/bin/swiftc", *flags, *map(str, SWIFT_SOURCES), str(harness), "-o", str(binary)],
                capture_output=True, text=True,
            )
            if compilation.returncode != 0:
                raise RuntimeError(compilation.stderr)
            completed = subprocess.run([str(binary)], check=True, capture_output=True, text=True)
            results[mode] = json.loads(completed.stdout)
        cls.result = results["debug"]
        cls.release_result = results["release"]

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_channel_mean_bounds_and_exponent_are_bounded(self) -> None:
        self.assertAlmostEqual(self.result["leftResponse"], 0.5625)
        self.assertEqual(self.result["rightResponse"], 0)
        self.assertAlmostEqual(self.result["centerResponse"], 0.140625)
        self.assertEqual(self.result["publishedSilenceResponse"], 0)
        self.assertEqual(self.result["publishedSilenceSelectedNonZero"], 0)
        self.assertEqual(self.result["invalidPlans"], [True] * 4)

    def test_release_has_identical_audio_and_simulation_results_without_observation(self) -> None:
        observation_keys = {"publishedSilenceSelectedNonZero", "publishedSilenceObservationCount",
            "audioObservations", "rejectedObservationCount", "observationsAfterRestore", "retryObservations",
            "invalidEmitterDiagnostics", "vortexDiagnostics"}
        storage_keys = {"simulatorHasDiagnosticStorage", "snapshotHasDiagnosticStorage"}
        self.assertTrue(observation_keys.isdisjoint(self.release_result))
        for key in storage_keys:
            self.assertTrue(self.result[key], "Debug positive control must retain diagnostic storage")
            self.assertFalse(self.release_result[key], "Release must omit diagnostic storage")
        self.assertEqual({key: value for key, value in self.release_result.items() if key not in storage_keys},
            {key: value for key, value in self.result.items() if key not in observation_keys | storage_keys})

    def test_emitter_is_silent_without_audio_and_partition_stable(self) -> None:
        self.assertEqual(self.result["silentEmitterCount"], 0)
        self.assertEqual(self.result["activeEmitterCount"], 60)
        self.assertTrue(self.result["emitterPartitioned"])
        self.assertEqual(self.result["authorOffEmitterCount"], 60)
        self.assertEqual(self.result["invalidEmitterCount"], 0)
        self.assertIn("audioResponseIgnored", self.result["invalidEmitterDiagnostics"])

    def test_missing_mode_keeps_unmodulated_emission_despite_residual_fields(self) -> None:
        self.assertEqual(self.result["residualEmitterCount"], self.result["authorOffEmitterCount"])
        self.assertGreater(self.result["residualEmitterCount"], 0)
        self.assertTrue(self.result["residualEmitterMatchesOff"])
        self.assertTrue(self.result["residualEmitterIgnoresAudio"])
        self.assertEqual(self.result["rightActiveResponse"], 1)

    def test_continuous_emission_uses_inclusive_peak_and_smoothstep_before_power(self) -> None:
        self.assertEqual(self.result["continuousEmitterCurve"], {
            "cubic": [10, 10], "renamedReversedSphere": [10, 10],
            "wrongBand": [0, 0], "left": [64, 64], "right": [64, 64], "sameBandCenter": [0, 0],
            "quietLeft": [0, 0], "quietRight": [0, 0],
            "highExponent": [64, 64], "cubicBeforeHighExponent": [20, 20],
            "invalidExponent": [0, 0], "outOfScopeBurst": [0, 0],
        })

    def test_phase_consumers_change_only_for_nonzero_response(self) -> None:
        self.assertNotEqual(self.result["initializerSilent"], self.result["initializerActive"])
        self.assertTrue(self.result["fixedPhaseStable"])
        self.assertEqual(self.result["turbulenceSilent"], [0, 0, 0])
        self.assertNotEqual(self.result["turbulenceActive"], [0, 0, 0])
        self.assertEqual(self.result["publishedSilenceInitializerCount"], 60)
        self.assertEqual(self.result["publishedSilenceObservationCount"], 0)

    def test_vortex_speed_tracks_audio_and_stops_on_silence(self) -> None:
        self.assertEqual(self.result["vortexSilent"], [0, 0, 0])
        self.assertEqual(self.result["vortexActive"], [0, -100, 0])
        self.assertIn("audioResponseBounded", self.result["vortexDiagnostics"])
        self.assertIn("vortexBounded", self.result["vortexDiagnostics"])

    def test_non_silent_component_observations_are_typed_and_transactional(
        self,
    ) -> None:
        observations = self.result["audioObservations"]
        self.assertEqual([value["kind"] for value in observations], [
            "emitter", "initializer", "operator", "operator",
        ])
        self.assertEqual([value["index"] for value in observations], [0, 1, 0, 0])
        self.assertTrue(all(value["generation"] == 7 for value in observations))
        self.assertTrue(all(value["channel"] == 3 for value in observations))
        self.assertTrue(all(value["frequencyStart"] == 0 for value in observations))
        self.assertTrue(all(value["frequencyEnd"] == 1 for value in observations))
        self.assertTrue(all(value["selectedNonZero"] == 4 for value in observations))
        self.assertEqual(self.result["rejectedObservationCount"], 1)
        self.assertEqual(self.result["observationsAfterRestore"], 0)
        self.assertEqual(self.result["retryObservations"], [{
            "kind": "emitter",
            "index": 0,
            "generation": 7,
            "channel": 3,
            "frequencyStart": 0,
            "frequencyEnd": 1,
            "selectedNonZero": 4,
        }])

if __name__ == "__main__":
    unittest.main()
