#!/usr/bin/env python3
"""Exact CPU-side bytes from the production Scene material uniform packers."""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration

SCENE = Path(__file__).resolve().parents[3] / "MyWallpaperX/Core/SteamWorkshopScene"
ENCODER = SCENE / "Rendering/Bindings/SceneResolvedMaterialUniformEncoder.swift"

HARNESS = r'''
import Foundation

// Matrix packing only reads four columns. This carrier has no matrix behavior.
struct simd_float4x4 {
    let columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
}

enum SceneShaderContract { enum StageKind: String, Codable, Hashable, Sendable { case vertex, fragment } }
enum Program {
    struct ResolvedUniform { let encodedValue: Data; let resolvedSource: Int? }
    struct ExactDynamicUniformIdentity {
        let target: Int, declaredSource: Int, resolvedSource: Int, scriptAttachments: [Int]
    }
    struct Binding {
        enum Source { case fixed, dynamic(Projection) }
        let field: SceneAuthoredShaderUniformLayout.Field
        let source: Source
    }
    struct Projection {
        struct Declaration { let target: Int; let scriptAttachments: [Int] }
        let declaration: Declaration
        let contributor: Int
        init(_ target: Int, _ contributor: Int, _ scripts: [Int]) {
            declaration = .init(target: target, scriptAttachments: scripts)
            self.contributor = contributor
        }
    }
    struct PreparedAssembly {
        struct Frontend { let uniformLayout: SceneAuthoredShaderUniformLayout }
        let preparedUniformBindings: [Binding]
        let frontendProgram: Frontend
        init(_ bindings: [Binding], layout: SceneAuthoredShaderUniformLayout) {
            preparedUniformBindings = bindings
            frontendProgram = .init(uniformLayout: layout)
        }
    }
}

@main enum Test {
    static func main() {
        let negativeZero = -0.0
        let current = Encoder.encodePointer(SIMD2(-0.75, 0.5), type: .float2)
        let previous = Encoder.encodePointer(SIMD2(2, -2), type: .float2)
        precondition(current == Encoder.encodeComponents([0.125, 0.25], as: .float2))
        precondition(previous == Encoder.encodeComponents([1, 1], as: .float2))
        precondition(Encoder.encodePointer(SIMD2(.nan, 0), type: .float2) == nil)
        precondition(Encoder.encodePointer(.zero, type: .float) == nil)
        expect(.float3, [0.5, negativeZero, -2], [0x3f000000, 0x80000000, 0xc0000000, 0])
        expect(.int3, [Double(Int32.min), -1, Double(Int32.max)],
               [0x80000000, 0xffffffff, 0x7fffffff, 0])
        expect(.uint3, [0, Double(UInt32.max), 7], [0, 0xffffffff, 7, 0])
        expect(.float2x2, [1, 2, 3, 4], [0x3f800000, 0x40000000, 0x40400000, 0x40800000])
        let mat: [Double] = [0.5, negativeZero, -2, 1, 2, 4, 0, -1, 8]
        expect(.float3x3, mat, [0x3f000000, 0x80000000, 0xc0000000, 0,
                              0x3f800000, 0x40000000, 0x40800000, 0,
                              0, 0xbf800000, 0x41000000, 0])
        let wrong: [(SceneAuthoredShaderValueType, [Double])] = [
            (.float3, [1, 2]), (.float3, [1, 2, 3, 4]), (.float3, [1, .nan, 2]),
            (.float, [Double(Float.greatestFiniteMagnitude) * 2]), (.bool, [1]),
            (.uint, [-1]), (.int, [0.5]), (.int, [Double(Int32.max) + 1]),
            (.float3x3, Array(repeating: .infinity, count: 9)),
        ]
        precondition(wrong.allSatisfy { Encoder.encodeComponents($0.1, as: $0.0) == nil })
        let count = 64
        let left = (0..<count).map { Float($0 + 31) * 0.125 }
        var right = (0..<count).map { Float($0) * -0.25 }
        right[0] = -0.0
        right[1] = .leastNonzeroMagnitude
        let inputs = SceneAuthoredShaderAudioSpectrumInputs(
            left16: Array(left.prefix(16)), right16: Array(right.prefix(16)),
            left32: Array(left.prefix(32)), right32: Array(right.prefix(32)),
            left64: left, right64: right)
        for size in [16, 32, 64] {
            precondition(words(Encoder.encodeSpectrum(inputs, left: true, count: size, type: .float)) ==
                         left.prefix(size).map(\.bitPattern))
            precondition(words(Encoder.encodeSpectrum(inputs, left: false, count: size, type: .float)) ==
                         right.prefix(size).map(\.bitPattern))
        }
        var bad = right
        bad[63] = .infinity
        let invalid = SceneAuthoredShaderAudioSpectrumInputs(
            left16: [], right16: [], left32: [], right32: [], left64: left, right64: bad)
        precondition(Encoder.encodeSpectrum(invalid, left: false, count: 64, type: .float) == nil)
        precondition(Encoder.encodeSpectrum(invalid, left: true, count: 16, type: .float) == nil)
        precondition(Encoder.encodeSpectrum(inputs, left: false, count: 64, type: .float4) == nil)
        precondition(Encoder.encodeSpectrum(inputs, left: false, count: 63, type: .float) == nil)
        precondition(words(Encoder.encodeScalar(-0.0, type: .float)) == [0x80000000])
        precondition(Encoder.encodeScalar(.infinity, type: .float) == nil)
        precondition(Encoder.encodeScalar(1, type: .float2) == nil)
        let dims = CGSize(width: 1600.25, height: 0.03125)
        precondition(words(Encoder.encodeSize(dims, type: .float2)) == [
            Float(1600.25).bitPattern, Float(0.03125).bitPattern,
        ])
        precondition(Encoder.encodeSize(dims, type: .float) == nil)
        precondition(Encoder.encodeSize(CGSize(width: 1e50, height: 3), type: .float2) == nil)
        precondition(Encoder.encodeSize(CGSize(width: 0, height: 3), type: .float2) == nil)
        let columns = (
            SIMD4<Float>(1, -0.0, 0.5, -2),
            SIMD4<Float>(4, 5, 6, 7),
            SIMD4<Float>(8, 9, 10, 11),
            SIMD4<Float>(12, 13, 14, Float.leastNonzeroMagnitude)
        )
        precondition(words(Encoder.encodeMatrix(.init(columns: columns), type: .float4x4)) == [
            0x3f800000, 0x80000000, 0x3f000000, 0xc0000000,
            0x40800000, 0x40a00000, 0x40c00000, 0x40e00000,
            0x41000000, 0x41100000, 0x41200000, 0x41300000,
            0x41400000, 0x41500000, 0x41600000, 1,
        ])
        precondition(Encoder.encodeMatrix(.init(columns: columns), type: .float2x2) == nil)
        let nonfinite = (columns.0, columns.1, columns.2, SIMD4<Float>(0,0,0,.infinity))
        precondition(Encoder.encodeMatrix(.init(columns: nonfinite), type: .float4x4) == nil)
        layoutAndAssembly()
    }

    static func layoutAndAssembly() {
        typealias Layout = SceneAuthoredShaderUniformLayout
        let left = Layout.Field(name: "left", type: .float, offset: 0)
        let center = Layout.Field(name: "center", type: .float2, offset: 8)
        let right = Layout.Field(name: "right", type: .int3, offset: 16)
        let layout = Layout(fields: [left, center, right], byteSize: 48)
        precondition(layout.isValid && layout.validate(requiresProgramOrder: true))
        let reversed = Layout(fields: [right, left, center], byteSize: 48)
        precondition(reversed.isValid && !reversed.validate(requiresProgramOrder: true))
        let unnamed = Layout(fields: [.init(name: "", type: .float, offset: 0)], byteSize: 16)
        precondition(unnamed.isValid && !unnamed.validate(requiresProgramOrder: true))
        let big = Layout(fields: [.init(name: "big", type: .float, arrayCount: 65, offset: 0)], byteSize: 272)
        precondition(big.isValid && !big.validate(requiresProgramOrder: true))
        for invalid in [
            Layout(fields: [left, .init(name: "samePosition", type: .float, offset: 0)], byteSize: 16),
            Layout(fields: [left, .init(name: "left", type: .float, offset: 4)], byteSize: 16),
            Layout(fields: [.init(name: "crazy", type: .float4x4, arrayCount: Int.max, offset: 0)], byteSize: 16),
            Layout(fields: [.init(name: "offEnd", type: .float2, offset: 16)], byteSize: 16),
            Layout(fields: [.init(name: "misaligned", type: .float2, offset: 4)], byteSize: 16),
        ] {
            precondition(!invalid.isValid && !invalid.validate(requiresProgramOrder: true))
        }
        let plan = Program.PreparedAssembly([
            .init(field: left, source: .fixed),
            .init(field: center, source: .dynamic(.init(7, 3, [11]))),
            .init(field: right, source: .fixed),
        ], layout: layout)
        let packed: [Program.ResolvedUniform] = [
            .init(encodedValue: Encoder.encodeScalar(-0.0, type: .float)!, resolvedSource: nil),
            .init(encodedValue: Encoder.encodeComponents([0.5, 2], as: .float2)!, resolvedSource: 9),
            .init(encodedValue: Encoder.encodeComponents([-1, 2, 3], as: .int3)!, resolvedSource: nil),
        ]
        let result = Encoder.resolveUniforms(packed, prepared: plan)!
        precondition(words(result.bytes) == [0x80000000, 0, 0x3f000000, 0x40000000,
                                            0xffffffff, 2, 3, 0, 0, 0, 0, 0])
        precondition(result.dynamic.count == 1 && result.dynamic[0].target == 7
                     && result.dynamic[0].declaredSource == 3 && result.dynamic[0].resolvedSource == 9
                     && result.dynamic[0].scriptAttachments == [11])
        precondition(Encoder.resolveUniforms(Array(packed.dropLast()), prepared: plan) == nil)
        var malformed = packed
        malformed[1] = .init(encodedValue: packed[1].encodedValue, resolvedSource: nil)
        precondition(Encoder.resolveUniforms(malformed, prepared: plan) == nil)
        malformed[1] = .init(encodedValue: Data(count: 7), resolvedSource: 9)
        precondition(Encoder.resolveUniforms(malformed, prepared: plan) == nil)
        let empty = Program.PreparedAssembly([], layout: Layout(fields: [], byteSize: 0))
        precondition(Encoder.resolveUniforms([], prepared: empty)?.bytes == Data())
    }

    static func words(_ data: Data?) -> [UInt32] {
        guard let data else { return [] }
        return data.withUnsafeBytes { input in
            stride(from: 0, to: input.count, by: 4).map { input.loadUnaligned(fromByteOffset: $0, as: UInt32.self) }
        }
    }

    static func expect(_ type: SceneAuthoredShaderValueType, _ components: [Double], _ expected: [UInt32]) {
        precondition(words(Encoder.encodeComponents(components, as: type)) == expected, "\(type) bytes")
    }
}
'''


class SceneMaterialUniformPackingTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift required")
    def test_reflected_padding_signed_zero_and_whole_audio_spectrum(self):
        frontend = (SCENE / "Compilation/ShaderFrontend/SceneAuthoredShaderFrontendModel.swift").read_text()
        inputs = (SCENE / "Rendering/Bindings/SceneAuthoredShaderFrameInputs.swift").read_text()
        encoder = ENCODER.read_text()
        declarations = [
            swift_declaration(frontend, "nonisolated enum SceneAuthoredShaderValueType:"),
            swift_declaration(frontend, "nonisolated struct SceneAuthoredShaderUniformLayout:"),
            swift_declaration(inputs, "nonisolated struct SceneAuthoredShaderAudioSpectrumInputs:"),
        ]
        # Copy the actual CPU ABI methods (not the other hosts' Metal dependencies).
        methods = [
            swift_declaration(encoder, prefix).replace("private static func", "static func", 1)
            for prefix in (
                "    static func encodeComponents(",
                "    private static func encodeSize(",
                "    private static func encodeMatrix(",
                "    private static func isFinite(_ value:",
                "    private static func valid(_ size:",
                "    private static func encodeScalar(",
                "    private static func encodePointer(",
                "    private static func encodeSpectrum(",
                "    private static func packed<T>(",
                "    private static func componentCount(",
            )
        ]
        derivation = (SCENE / "Compilation/Material/SceneResolvedMaterialProgram+Derivation.swift").read_text()
        methods += [
            swift_declaration(derivation, "    nonisolated private struct UniformProjection").replace("private struct", "struct", 1),
            swift_declaration(derivation, "    private static func resolveUniforms(").replace("private static func", "static func", 1),
        ]
        with tempfile.TemporaryDirectory(prefix="mwx-uniform-packing-") as directory:
            source = Path(directory) / "Fixture.swift"
            binary = source.with_suffix("")
            source.write_text(HARNESS + "\n".join(declarations + ["enum Encoder {", *methods, "}"]))
            mode = os.environ.get("MWX_SCENE_UNIFORM_PACKING_SWIFT_MODE", "-O")
            self.assertIn(mode, ("-Onone", "-O"))
            built = subprocess.run(
                ["swiftc", mode, "-swift-version", "6", "-parse-as-library", str(source), "-o", str(binary)],
                capture_output=True, text=True, timeout=45,
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            checked = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(checked.returncode, 0, checked.stderr)


if __name__ == "__main__":
    unittest.main()
