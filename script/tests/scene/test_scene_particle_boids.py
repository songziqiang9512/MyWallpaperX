#!/usr/bin/env python3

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
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Particles/SceneParticleUnaryOperatorPlans.swift",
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
]

HARNESS_SOURCE = r'''
import Foundation

@main
enum Harness {
    static func main() throws {
        let accepted = simulate(operatorFields: acceptedFields)
        let reversed = simulate(operatorFields: acceptedFields, reversed: true)
        let rejected = [
            "separation": simulate(operatorFields: #""neighborthreshold":20,"separationfactor":1,"cohesionfactor":1,"alignmentfactor":2"#),
            "largeGroup": simulate(operatorFields: acceptedFields, maximumCount: 65),
            "malformed": simulate(operatorFields: #""neighborthreshold":20,"separationfactor":0,"cohesionfactor":1,"alignmentfactor":"bad""#),
            "unknownField": simulate(operatorFields: acceptedFields + #", "separationthreshold":5"#),
            "flags": simulate(operatorFields: acceptedFields + #", "flags":1"#),
            "audio": simulate(operatorFields: acceptedFields + #", "audioprocessingmode":1"#),
            "missingSeparation": simulate(operatorFields: #""neighborthreshold":20,"cohesionfactor":1,"alignmentfactor":2"#),
            "officialPreview": simulate(operatorFields: #""neighborthreshold":50,"separationfactor":25,"cohesionfactor":4"#, maximumCount: 250),
        ]
        let payload: [String: Any] = [
            "acceptedDiagnostics": diagnostics(accepted),
            "acceptedVelocities": velocities(accepted),
            "reversedVelocities": velocities(reversed),
            "pairedOrderAndSnapshot": pairedOrderAndSnapshot(),
            "velocityOperatorsKeepRejectedStorageShared": velocityOperatorsKeepRejectedStorageShared(),
            "rejected": rejected.mapValues { value in [
                "diagnostics": diagnostics(value),
                "velocities": velocities(value),
            ] },
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func velocityOperatorsKeepRejectedStorageShared() -> Bool {
        let simulator = simulate(operatorFields: acceptedFields, maximumCount: 64)
        let left = state(id: 1, position: SIMD3(100, 0, 0), velocity: SIMD3(3, 4, 0))
        let right = state(id: 2, position: SIMD3(80, 0, 0), velocity: SIMD3(4, 3, 0))
        simulator.particles = SceneParticleBuffer([right, left, right])
        simulator.particles.removeLeading(1)
        let prior = simulator.particles.liveParticles
        let cap = SceneParticleCapVelocityPlan(maximumSpeed: 20)
        let operatorValue = SceneParticleDefinitionParser().parse(root: [
            "operator": [["name": "capvelocity", "maxspeed": 2]],
        ]).operators[0]
        let blend = SceneParticleOperatorBlendPlan(operatorValue)
        let reduce = SceneParticleReduceMovementPlan(controlPoint:0,distanceInner:2,distanceOuter:4,
            reductionInner:2,reductionOuter:0)
        simulator.applyBoids(plan:.init(neighborThreshold:1,alignmentFactor:2,cohesionFactor:1),duration:0.5)
        simulator.applyCapVelocity(plan:cap,normalizedLives:[0.2,0.4],blendPlan:blend)
        simulator.applyReduceMovement(plan:reduce,duration:0.5)
        let noWrites = simulator.particles.liveParticles
        let unchanged = prior.withUnsafeBufferPointer { old in
            noWrites.withUnsafeBufferPointer { old.baseAddress == $0.baseAddress }
        }
        simulator.applyCapVelocity(plan:.init(maximumSpeed:2),normalizedLives:[0.2,0.4],blendPlan:blend)
        let changed = simulator.particles.liveParticles
        return unchanged && Array(prior) == [left,right] && changed.map(\.id) == [1,2]
            && changed.allSatisfy { abs(SceneParticleSimulationMath.length($0.velocity) - 2) < 1e-12 }
    }

    private static func pairedOrderAndSnapshot() -> Bool {
        let input = [
            state(id: 70, position: SIMD3(0, 0, 0), velocity: SIMD3(0, 0, 0)),
            state(id: 30, position: SIMD3(0, 0, 0), velocity: SIMD3(1e16, 0, 0)),
            state(id: 50, position: SIMD3(0, 0, 0), velocity: SIMD3(1, 0, 0)),
            state(id: 10, position: SIMD3(0, 0, 0), velocity: SIMD3(-1e16, 0, 0)),
            state(id: 20, position: SIMD3(0, 0, 0), velocity: SIMD3(9, 0, 0)),
            state(id: 51, position: SIMD3(300, 0, 0), velocity: SIMD3(4, 0, 0)),
        ]
        for ordered in [input, Array(input.reversed())] {
            let simulator = simulate(operatorFields: acceptedFields, maximumCount: 64)
            simulator.particles = SceneParticleBuffer([input[0]] + ordered)
            simulator.particles.removeLeading(1)
            let snapshot = simulator.particles.liveParticles
            let velocity = ordered.map(\.velocity.x)
            simulator.applyBoids(plan: .init(neighborThreshold: 20, alignmentFactor: 2, cohesionFactor: 1), duration: 0.5)
            let expected = ordered.indices.map { index in
                guard ordered[index].id != 51 else { return velocity[index] }
                let orderedNeighbors = ordered.indices.filter { $0 != index && ordered[$0].id != 51 }
                let sum = orderedNeighbors.reduce(0.0) { $0 + velocity[$1] }
                let delta = ((sum / Double(orderedNeighbors.count) - velocity[index]) * 2 + 0) * 0.5
                return velocity[index] + delta
            }
            guard simulator.particles.map(\.velocity.x.bitPattern) == expected.map(\.bitPattern),
                  Array(snapshot) == ordered else { return false }
        }
        return true
    }

    private static let acceptedFields = #""neighborthreshold":20,"separationfactor":0,"cohesionfactor":1,"alignmentfactor":2"#

    private static func simulate(
        operatorFields: String,
        maximumCount: Int = 3,
        reversed: Bool = false
    ) -> SceneParticleSimulator {
        let source = """
        {
          "material":"materials/test.json",
          "maxcount":\(maximumCount),
          "emitter":[{"name":"sphererandom","rate":0}],
          "operator":[{"name":"boids",\(operatorFields)}],
          "renderer":[{"name":"sprite"}]
        }
        """
        let data = source.data(using: .utf8)!
        let definition = try! SceneParticleDefinitionParser().parse(data: data)
        var simulator = SceneParticleSimulator(
            definition: definition,
            seed: 1,
            fixedTimeStep: 0.5
        )
        let states = [
            state(id: 0, position: SIMD3(0, 0, 0), velocity: SIMD3(0, 0, 0)),
            state(id: 1, position: SIMD3(10, 0, 0), velocity: SIMD3(2, 0, 0)),
            state(id: 2, position: SIMD3(100, 0, 0), velocity: SIMD3(5, 0, 0)),
        ]
        simulator.particles = SceneParticleBuffer(reversed ? Array(states.reversed()) : states)
        simulator.advance(by: 0.5)
        return simulator
    }

    private static func state(
        id: UInt64,
        position: SIMD3<Double>,
        velocity: SIMD3<Double>
    ) -> SceneParticleState {
        .init(
            id: id, position: position, velocity: velocity,
            color: SIMD3(repeating: 1), alpha: 1, size: 1,
            rotation: .zero, angularVelocity: .zero, age: 0, lifetime: 10,
            initialColor: SIMD3(repeating: 1), initialAlpha: 1, initialSize: 1
        )
    }

    private static func diagnostics(_ simulator: SceneParticleSimulator) -> [String] {
        simulator.diagnostics.map(\.kind.rawValue)
    }

    private static func velocities(_ simulator: SceneParticleSimulator) -> [String: [Double]] {
        Dictionary(uniqueKeysWithValues: simulator.particles.map {
            (String($0.id), [$0.velocity.x, $0.velocity.y, $0.velocity.z])
        })
    }
}
'''


class SceneParticleBoidsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary_directory = tempfile.TemporaryDirectory(
            prefix="mwx-scene-particle-boids-"
        )
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        harness.write_text(HARNESS_SOURCE, encoding="utf-8")
        binary = directory / "scene-particle-boids"
        compilation = subprocess.run(
            ["swiftc", "-D", "DEBUG", *map(str, SWIFT_SOURCES), str(harness), "-o", str(binary)],
            capture_output=True,
            text=True,
        )
        if compilation.returncode != 0:
            raise RuntimeError(compilation.stderr)
        completed = subprocess.run(
            [str(binary)], check=True, capture_output=True, text=True
        )
        cls.results = json.loads(completed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_alignment_and_cohesion_use_a_step_snapshot(self) -> None:
        self.assertEqual(self.results["acceptedDiagnostics"], ["boidsBounded"])
        self.assertEqual(self.results["acceptedVelocities"]["0"], [7, 0, 0])
        self.assertEqual(self.results["acceptedVelocities"]["1"], [-5, 0, 0])
        self.assertEqual(self.results["acceptedVelocities"]["2"], [5, 0, 0])
        self.assertEqual(
            self.results["acceptedVelocities"],
            self.results["reversedVelocities"],
            "同一步必须使用不可变快照，结果不得依赖粒子数组顺序",
        )

    def test_pairs_preserve_float_order_and_retained_live_snapshot(self) -> None:
        self.assertTrue(self.results["pairedOrderAndSnapshot"])

    def test_rejected_velocity_operators_share_buffer_until_a_real_write(self) -> None:
        self.assertTrue(self.results["velocityOperatorsKeepRejectedStorageShared"])

    def test_unsupported_profiles_remain_fail_closed(self) -> None:
        initial_velocities = {"0": [0, 0, 0], "1": [2, 0, 0], "2": [5, 0, 0]}
        self.assertEqual(
            set(self.results["rejected"]),
            {
                "separation",
                "largeGroup",
                "malformed",
                "unknownField",
                "flags",
                "audio",
                "missingSeparation",
                "officialPreview",
            },
        )
        for name, result in self.results["rejected"].items():
            with self.subTest(name=name):
                expected_diagnostics = ["boidsUnsupported"]
                if name == "audio":
                    expected_diagnostics = ["audioResponseIgnored", "boidsUnsupported"]
                self.assertEqual(result["diagnostics"], expected_diagnostics)
                self.assertEqual(result["velocities"], initial_velocities)


if __name__ == "__main__":
    unittest.main()
