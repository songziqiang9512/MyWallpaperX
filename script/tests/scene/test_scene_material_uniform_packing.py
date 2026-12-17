#!/usr/bin/env python3
"""Exact CPU-side bytes from the production Scene material uniform packers."""
from __future__ import annotations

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

@main enum Test {
    static func main() {
        let negativeZero = -0.0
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
            swift_declaration(inputs, "nonisolated struct SceneAuthoredShaderAudioSpectrumInputs:"),
        ]
        # Copy the actual CPU ABI methods (not the other hosts' Metal dependencies).
        methods = [
            swift_declaration(encoder, prefix).replace("private static func", "static func", 1)
            for prefix in (
                "    static func encodeComponents(",
                "    private static func encodeScalar(",
                "    private static func encodeSpectrum(",
                "    private static func packed<T>(",
                "    private static func componentCount(",
            )
        ]
        with tempfile.TemporaryDirectory(prefix="mwx-uniform-packing-") as directory:
            source = Path(directory) / "Fixture.swift"
            binary = source.with_suffix("")
            source.write_text(HARNESS + "\n".join(declarations + ["enum Encoder {", *methods, "}"]))
            built = subprocess.run(
                ["swiftc", "-O", "-swift-version", "6", "-parse-as-library", str(source), "-o", str(binary)],
                capture_output=True, text=True, timeout=45,
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            checked = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(checked.returncode, 0, checked.stderr)


if __name__ == "__main__":
    unittest.main()
