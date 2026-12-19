#!/usr/bin/env python3
"""Real image GPU gate for source storage, association and additive weighting."""

from __future__ import annotations

import json
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
PIPELINE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Metal/SceneMetalPipeline.swift"
SHADER = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneImageLayer.metal"
FOG_HEADER = SHADER.with_name("SceneDistanceFog.metalh")
STATE_SOURCES = [ROOT / "MyWallpaperX/Core/SteamWorkshopScene" / path for path in (
    "Runtime/Frame/SceneMaterialRenderState.swift",
    "Compilation/Material/SceneMaterialRenderState+Compilation.swift",
)]

HARNESS = r'''
import Foundation
import Metal
import simd

enum ScenePerformanceCounter { case pipelineStateBinds }
final class ScenePerformanceCounterHub {
    static let shared = ScenePerformanceCounterHub()
    func bump(_ value: ScenePerformanceCounter) {}
    func recordDraw(usesGeometry: Bool) {}
}

func texture(_ device: MTLDevice, _ value: SIMD4<Float>) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = [.shaderRead, .renderTarget]
    let texture = device.makeTexture(descriptor: descriptor)!
    var bytes = (0..<4).map { Float16(value[$0]) }
    bytes.withUnsafeMutableBytes {
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
            withBytes: $0.baseAddress!, bytesPerRow: 8)
    }
    return texture
}

func pixel(_ texture: MTLTexture) -> [Float] {
    var bytes = [Float16](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: 8,
            from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
    }
    return bytes.map(Float.init)
}

@main struct Harness {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            print("{\"metalAvailable\":false}")
            return
        }
        let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        let authored = SIMD3<Float>(2, 0.6, 0.25)
        let tint = SIMD3<Float>(0.5, 0.25, 0.75)
        let background = SIMD4<Float>(0.125, 0.25, 0.375, 0.2)
        var results: [[String: Any]] = []
        var captureResults: [[String: Any]] = []
        for preparesAdditive in [false, true] {
            let capturePipeline = SceneImageLayerPipeline(device: device,
                pixelFormat: .rgba16Float, library: library, preparesAdditive: preparesAdditive)!
            for straight in [false, true] {
                for coverage: Float in [0, 0.5, 1] {
                    for opacity: Float in [0, 0.4, 1] {
                        for vertexCoverage: Float in [0, 0.75] {
                            for clipCoverage: Float in [0, 0.6, 1] {
                                let rgb = straight ? authored : authored * coverage
                                let input = texture(device, SIMD4(rgb.x, rgb.y, rgb.z, coverage))
                                let original = pixel(input)
                                let clip = texture(device, SIMD4(repeating: clipCoverage))
                                let output = texture(device, .zero)
                                let command = queue.makeCommandBuffer()!
                                let pass = MTLRenderPassDescriptor()
                                pass.colorAttachments[0].texture = output
                                pass.colorAttachments[0].loadAction = .load
                                pass.colorAttachments[0].storeAction = .store
                                let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
                                capturePipeline.bind(encoder: encoder)
                                var vertices = [
                                    SceneQuadVertex(position: SIMD2(-0.5, -0.5), texcoord: SIMD2(0, 1), vertexCoverage: vertexCoverage),
                                    SceneQuadVertex(position: SIMD2( 0.5, -0.5), texcoord: SIMD2(1, 1), vertexCoverage: vertexCoverage),
                                    SceneQuadVertex(position: SIMD2(-0.5,  0.5), texcoord: SIMD2(0, 0), vertexCoverage: vertexCoverage),
                                    SceneQuadVertex(position: SIMD2( 0.5,  0.5), texcoord: SIMD2(1, 0), vertexCoverage: vertexCoverage),
                                ]
                                var mvp = simd_float4x4(diagonal: SIMD4(2, 2, 1, 1))
                                var uniforms = SceneLayerFragmentUniforms(time: 0, alpha: opacity,
                                    dependencyBlendMode: 0, usesDependencyBlend: 0, cursorUV: .zero,
                                    sourceSampling: SIMD2(0, straight ? 3 : 0),
                                    tint: SIMD4(tint.x, tint.y, tint.z, 1),
                                    textureFrame0: SIMD4(0, 0, 1, 0), textureFrame1: SIMD4(0, 1, 0, 0))
                                var clipTransform = SIMD4<Float>(0.5, 0.5, 0.1, 0.1)
                                encoder.setVertexBytes(&vertices, length: vertices.count * MemoryLayout<SceneQuadVertex>.stride, index: 0)
                                encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 1)
                                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SceneLayerFragmentUniforms>.size, index: 0)
                                encoder.setFragmentTexture(input, index: 0)
                                encoder.setFragmentTexture(input, index: 1)
                                encoder.setFragmentTexture(clip, index: 2)
                                encoder.setFragmentBytes(&clipTransform, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
                                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                                encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
                                let alpha = coverage * opacity * vertexCoverage * clipCoverage
                                let expectedRGB = authored * tint * (straight ? 1 : alpha)
                                captureResults.append(["preparedAdditive": preparesAdditive,
                                    "straight": straight, "coverage": coverage,
                                    "opacity": opacity, "vertexCoverage": vertexCoverage, "clipCoverage": clipCoverage,
                                    "completed": command.status == .completed && command.error == nil,
                                    "sourceUnchanged": pixel(input) == original, "actual": pixel(output),
                                    "expected": [expectedRGB.x, expectedRGB.y, expectedRGB.z, alpha]])
                            }
                        }
                    }
                }
            }
        }
        for additive in [false, true] {
            let pipeline = SceneImageLayerPipeline(device: device,
                pixelFormat: .rgba16Float,
                blendMode: additive ? .alphaWeightedAdditive : .sourceOver,
                library: library)!
            for straight in [false, true] {
                for coverage: Float in [0, 0.5, 1] {
                    let rgb = straight ? authored : authored * coverage
                    let input = texture(device, SIMD4(rgb.x, rgb.y, rgb.z, coverage))
                    let original = pixel(input)
                    let output = texture(device, background)
                    let command = queue.makeCommandBuffer()!
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = output
                    pass.colorAttachments[0].loadAction = .load
                    pass.colorAttachments[0].storeAction = .store
                    let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
                    pipeline.bind(encoder: encoder)
                    var vertices = [
                        SceneQuadVertex(position: SIMD2(-0.5, -0.5), texcoord: SIMD2(0, 1), vertexCoverage: 0.75),
                        SceneQuadVertex(position: SIMD2( 0.5, -0.5), texcoord: SIMD2(1, 1), vertexCoverage: 0.75),
                        SceneQuadVertex(position: SIMD2(-0.5,  0.5), texcoord: SIMD2(0, 0), vertexCoverage: 0.75),
                        SceneQuadVertex(position: SIMD2( 0.5,  0.5), texcoord: SIMD2(1, 0), vertexCoverage: 0.75)
                    ]
                    encoder.setVertexBytes(&vertices,
                        length: vertices.count * MemoryLayout<SceneQuadVertex>.stride, index: 0)
                    let uniforms = SceneLayerFragmentUniforms(time: 0, alpha: 0.4,
                        dependencyBlendMode: 0, usesDependencyBlend: 0, cursorUV: .zero,
                        sourceSampling: SIMD2(0, straight ? 1 : 0),
                        tint: SIMD4(tint.x, tint.y, tint.z, 1),
                        textureFrame0: SIMD4(0, 0, 1, 0), textureFrame1: SIMD4(0, 1, 0, 0))
                    pipeline.drawLayer(texture: input,
                        mvp: simd_float4x4(diagonal: SIMD4(2, 2, 1, 1)),
                        uniforms: uniforms, encoder: encoder)
                    encoder.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    let sourceAlpha = coverage * 0.4 * 0.75
                    let contribution = authored * tint * sourceAlpha * (additive ? coverage : 1)
                    let backgroundScale: Float = additive ? 1 : 1 - sourceAlpha
                    let expected = [
                        contribution.x + background.x * backgroundScale,
                        contribution.y + background.y * backgroundScale,
                        contribution.z + background.z * backgroundScale,
                        sourceAlpha + background.w * (1 - sourceAlpha)
                    ]
                    results.append([
                        "additive": additive, "straight": straight, "coverage": coverage,
                        "completed": command.status == .completed,
                        "sourceUnchanged": pixel(input) == original,
                        "actual": pixel(output), "expected": expected
                    ])
                }
            }
        }
        let mesh = SceneImageLayerPipeline(device: device, pixelFormat: .rgba16Float, library: library)!
        func sample(_ pixels: [SIMD4<Float16>], mode: UInt32, height: Int = 1,
                    scale: Float = 2, straight: Bool = false) -> [Float] {
            let width = pixels.count / height
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            let input = device.makeTexture(descriptor: descriptor)!
            pixels.withUnsafeBytes {
                input.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                              withBytes: $0.baseAddress!, bytesPerRow: width * 8)
            }
            let output = texture(device, .zero)
            let command = queue.makeCommandBuffer()!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .load
            pass.colorAttachments[0].storeAction = .store
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
            mesh.bind(encoder: encoder)
            let uniforms = SceneLayerFragmentUniforms(time: 0, alpha: 1,
                dependencyBlendMode: 0, usesDependencyBlend: 0, cursorUV: .zero,
                sourceSampling: SIMD2(mode, straight ? 1 : 0), tint: SIMD4(repeating: 1),
                textureFrame0: SIMD4(0, 0, 1, 0), textureFrame1: SIMD4(0, 1, 0, 0))
            mesh.drawLayer(texture: input, mvp: .init(diagonal: SIMD4(scale, 2, 1, 1)),
                           uniforms: uniforms, encoder: encoder)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed)
            return pixel(output)
        }
        var stripes: [[Float]] = []
        for mode: UInt32 in [0, 4] {
            for x in 0..<4 {
                var row = [SIMD4<Float16>](repeating: .zero, count: 4)
                row[x] = SIMD4(1, 0, 0, 1)
                stripes.append(sample(row, mode: mode))
            }
        }
        let corner = sample([SIMD4(1, 0, 0, 1), .zero, .zero, .zero], mode: 4, height: 2)
        let edge = sample([SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 0)], mode: 4, straight: true)
        let line: [SIMD4<Float16>] = [.zero, SIMD4(1, 0, 0, 1), .zero]
        let native = [6, 12].map { sample(line, mode: 4, scale: $0) }
        let depthPipeline = SceneImageLayerPipeline(device: device, pixelFormat: .rgba16Float,
            library: library, preparesDepth: true, preparesNormalDepth: true)!
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: 1, height: 1, mipmapped: false)
        depthDescriptor.storageMode = .private
        depthDescriptor.usage = .renderTarget
        let depth = device.makeTexture(descriptor: depthDescriptor)!
        var normalCases: [[String: Any]] = []
        for coverage: Float in [0, 0.0625, 0.5, 1] {
            for opacity: Float in [0.5, 1] {
                for writesDepth in [true, false] {
                    let input = texture(device, SIMD4(authored.x, authored.y, authored.z, coverage))
                    let marker = texture(device, SIMD4(0.25, 0.5, 0.75, 1))
                    let output = texture(device, background)
                    let command = queue.makeCommandBuffer()!
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = output
                    pass.colorAttachments[0].loadAction = .load
                    pass.colorAttachments[0].storeAction = .store
                    pass.depthAttachment.texture = depth
                    pass.depthAttachment.clearDepth = 0
                    pass.depthAttachment.loadAction = .clear
                    let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
                    let state = SceneMaterialRenderState.compile(blending: "normal", depthTest: "enabled",
                        depthWrite: writesDepth ? "enabled" : "disabled", cullMode: "nocull",
                        alphaWriting: "default")!
                    precondition(depthPipeline.bind(encoder: encoder, renderState: state))
                    var mvp = simd_float4x4(diagonal: SIMD4(2, 2, 1, 1))
                    mvp.columns.3.z = 0.8
                    var uniforms = SceneLayerFragmentUniforms(time: 0, alpha: opacity,
                        dependencyBlendMode: 0, usesDependencyBlend: 0, cursorUV: .zero,
                        sourceSampling: SIMD2(0, 1), tint: SIMD4(tint.x, tint.y, tint.z, 1),
                        textureFrame0: SIMD4(0, 0, 1, 0), textureFrame1: SIMD4(0, 1, 0, 0))
                    depthPipeline.drawLayer(texture: input, mvp: mvp, uniforms: uniforms, encoder: encoder)
                    precondition(depthPipeline.bind(encoder: encoder, renderState: state.withoutDepthWrite))
                    mvp.columns.3.z = 0.4
                    uniforms.tint = SIMD4(repeating: 1)
                    depthPipeline.drawLayer(texture: marker, mvp: mvp, uniforms: uniforms, encoder: encoder)
                    encoder.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    normalCases.append(["completed": command.status == .completed && command.error == nil,
                        "coverage": coverage, "opacity": opacity, "writesDepth": writesDepth,
                        "actual": pixel(output)])
                }
            }
        }
        let payload: [String: Any] = ["metalAvailable": true, "cases": results,
            "stripes": stripes, "corner": corner, "edge": edge, "native": native,
            "captureCases": captureResults, "normalCases": normalCases]
        print(String(data: try JSONSerialization.data(withJSONObject: payload,
            options: [.sortedKeys]), encoding: .utf8)!)
    }
}
'''


@unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
class SceneImageCompositorRepresentationGPUTests(unittest.TestCase):
    def test_straight_association_is_independent_of_additive_weighting(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-image-representation-gpu-") as directory:
            folder = Path(directory)
            harness = folder / "Harness.swift"
            harness.write_text(HARNESS, encoding="utf-8")
            identity = {path: hashlib.sha256(path.read_bytes()).hexdigest()
                        for path in (PIPELINE, SHADER, FOG_HEADER, *STATE_SOURCES)}
            shader = folder / SHADER.name
            shader.write_text(SHADER.read_text().replace(
                '#include "SceneDistanceFog.metalh"', FOG_HEADER.read_text()), encoding="utf-8")
            binary = folder / "image-representation"
            environment = os.environ.copy()
            environment["CLANG_MODULE_CACHE_PATH"] = str(folder / "clang-cache")
            environment["SWIFT_MODULECACHE_PATH"] = str(folder / "swift-cache")
            compiled = subprocess.run([
                "xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library",
                *map(str, STATE_SOURCES), str(PIPELINE), str(harness), "-framework", "Metal",
                "-module-cache-path", str(folder / "module-cache"), "-o", str(binary)
            ], cwd=ROOT, env=environment, capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            executed = subprocess.run([str(binary), str(shader)], cwd=ROOT,
                env=environment, capture_output=True, text=True)
            self.assertEqual(executed.returncode, 0, executed.stderr)
            self.assertEqual(identity, {path: hashlib.sha256(path.read_bytes()).hexdigest()
                                        for path in identity}, "product source changed during GPU gate")
            payload = json.loads(executed.stdout)
            if evidence := os.environ.get("MWX_IMAGE_REPRESENTATION_EVIDENCE"):
                output = Path(evidence)
                output.mkdir(parents=True, exist_ok=True)
                (output / "source-identity.json").write_text(json.dumps(
                    {str(path): digest for path, digest in identity.items()}, indent=2))
                (output / "report.json").write_text(json.dumps(payload, indent=2))
        if not payload["metalAvailable"]:
            self.skipTest("Metal is unavailable")
        self.assertEqual(len(payload["cases"]), 12)
        for case in payload["cases"]:
            self.assertTrue(case["completed"], case)
            self.assertTrue(case["sourceUnchanged"], case)
            for actual, expected in zip(case["actual"], case["expected"], strict=True):
                self.assertAlmostEqual(actual, expected, delta=0.002, msg=case)
        for additive in (False, True):
            cases = [case for case in payload["cases"] if case["additive"] == additive]
            for coverage in (0, 0.5, 1):
                pair = [case["actual"] for case in cases if case["coverage"] == coverage]
                self.assertEqual(pair[0], pair[1])
        self.assertEqual([v[0] for v in payload["stripes"][:4]], [0, 0.5, 0.5, 0])
        self.assertEqual(payload["stripes"][4:], [[0.25, 0, 0, 0.25]] * 4)
        self.assertEqual(payload["corner"], [0.25, 0, 0, 0.25])
        self.assertEqual(payload["edge"], [0.5, 0, 0, 0.5])
        self.assertEqual(payload["native"], [[1, 0, 0, 1]] * 2)
        self.assertEqual(len(payload["captureCases"]), 216)
        for case in payload["captureCases"]:
            self.assertTrue(case["completed"], case)
            self.assertTrue(case["sourceUnchanged"], case)
            for actual, expected in zip(case["actual"], case["expected"], strict=True):
                self.assertAlmostEqual(actual, expected, delta=0.002, msg=case)
        for ordinary, prepared in zip(payload["captureCases"][:108],
                                      payload["captureCases"][108:], strict=True):
            self.assertEqual(ordinary["actual"], prepared["actual"])
        self.assertEqual(len(payload["normalCases"]), 16)
        for case in payload["normalCases"]:
            self.assertTrue(case["completed"], case)
            expected = [1, 0.15, 0.1875, 0.2] if case["writesDepth"] else [0.25, 0.5, 0.75, 0.2]
            for actual, component in zip(case["actual"], expected, strict=True):
                self.assertAlmostEqual(actual, component, delta=0.002, msg=case)


if __name__ == "__main__":
    unittest.main()
