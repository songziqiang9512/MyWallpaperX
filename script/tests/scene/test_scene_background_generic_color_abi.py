#!/usr/bin/env python3
"""Default background color ABI through the real launch producer and Metal."""

from __future__ import annotations

import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import runpy
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_generic_shader_texture_transform_compiler import compiler_bundle


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
FIXTURE = runpy.run_path(str(Path(__file__).with_name(
    "test_scene_resolved_material_program_finalizer.py")))
SOURCES = list(dict.fromkeys([*FIXTURE["SWIFT_SOURCES"], FIXTURE["SUPPORT_SOURCE"]]))
NAMED_PROVIDER_FIXTURE = REPOSITORY_ROOT / "script/tests/fixtures/scene/SceneNamedProviderColorBoundaryProbe.swift"

HARNESS = r'''
import Foundation
import Metal
import simd

@main private enum BackgroundColorABIHarness {
    typealias Template = SceneResolvedMaterialTemplate
    typealias Graph = SceneAuthoredEffectRenderPlan

    static func contract(_ fragment: String) -> SceneShaderContract {
        let vertex = """
        attribute vec3 a_Position;
        attribute vec2 a_TexCoord;
        varying vec2 v_TexCoord;
        void main() { gl_Position = vec4(a_Position, 1.0); v_TexCoord = a_TexCoord; }
        """
        let stages = [(.vertex, "own/root.vert", vertex),
                      (.fragment, "own/root.frag", fragment)].map {
            (kind: SceneShaderContract.StageKind, path: String, source: String)
                -> SceneShaderContract.Stage in
            let parsed = SceneShaderContractSourceParser().parse(
                source, stageRelativePath: path)
            return .init(kind: kind, relativePath: path, source: source,
                rawSHA256: SceneShaderStableDigest.hash(Data(source.utf8)),
                includes: parsed.includes, annotations: parsed.annotations,
                declarations: parsed.declarations)
        }
        let nodes: [SceneShaderSourceGraph.Node] = stages.map {
            .init(virtualPath: $0.relativePath, provenance: .package,
                source: $0.source, rawSHA256: $0.rawSHA256, byteCount: $0.source.utf8.count)
        }
        let graph = SceneShaderSourceGraph(
            roots: stages.map { .init(label: $0.kind.rawValue, virtualPath: $0.relativePath) },
            nodes: nodes, edges: [], diagnostics: [],
            dependencySHA256: SceneShaderSourceGraph.dependencySHA256(nodes: nodes, edges: []))
        return .init(identity: "own/background-color", sourceKind: .authoredSource,
            stages: stages, diagnostics: [],
            canonicalSHA256: SceneShaderStableDigest.hash(Data(fragment.utf8)),
            sourceGraph: graph)
    }

    static func evaluate(_ name: String, defaultName: String = "_rt_FullFrameBuffer",
                         mode: String? = nil, override: Bool = false,
                         opaque: Bool = false) throws -> [String: Any] {
        var metadata: [String: Any] = ["hidden": true, "default": defaultName,
                                      "material": "albedo"]
        if let mode { metadata["mode"] = mode }
        let annotation = String(data: try JSONSerialization.data(withJSONObject: metadata,
            options: [.sortedKeys]), encoding: .utf8)!
        let fragment = """
        varying vec2 v_TexCoord;
        uniform sampler2D g_Texture0; // {"hidden":true,"material":"framebuffer"}
        uniform sampler2D g_Texture3; // \(annotation)
        void main() {
            vec4 p = texSample2D(g_Texture0, v_TexCoord);
            vec4 b = texSample2D(g_Texture3, v_TexCoord);
            \(opaque ? "gl_FragColor = vec4(mix(p.rgb, b.rgb, 0.4), 1.0);" : "p.rgb = mix(p.rgb, b.rgb, 0.4); p.a = sqrt(p.a); gl_FragColor = p;")
        }
        """
        let shader = contract(fragment)
        let input = Graph.TextureIdentity(kind: .layerSource, layerID: 42,
                                          effect: nil, name: nil)
        let fallback = SceneVFSAssetPath("own/fallback")!
        var slots = [Template.TextureSlot?](repeating: nil, count: 8)
        if override {
            slots[3] = .init(index: 3, candidates: [
                .init(reference: .asset(fallback), provenance: .material)])
        }
        let template = Template.validated(textureSlots: slots, combos: [],
            uniformDeclarations: [], renderState: SceneMaterialRenderState.compile(
                blending: "normal", depthTest: "disabled", depthWrite: "disabled",
                cullMode: "nocull", alphaWriting: nil)!,
            graphRole: .init(effectInput: .layerSource, effectOutput: .effectOutput,
                             nodeTarget: .effectOutput, bindings: []),
            effectContext: .init(key: .init(layerID: 42, effectIndex: 0,
                                           descriptorID: name), input: input),
            compatibilityTarget: .windowsDX11ShaderModel4, shaderContract: shader,
            diagnosticProvenance: .init(nodeIndex: 0, authoredShaderPath: shader.identity,
                contractIdentity: shader.identity, contractCanonicalSHA256: shader.canonicalSHA256,
                textureSources: [], uniformSources: []))!
        let cache = try SceneResolvedMaterialVariantCache.launchValidated(
            template: template, textureFormatSlots: SceneResolvedMaterialShaderSchema.textureFormatSlots(in: template), maximumVariantCount: 256).get()
        let launch = cache.precompileLaunchEnvelope(implicitFramebufferIdentity: input,
            outputStorage: .color, outputIsRGBA8Unorm: false,
            assetStates: [.init(path: fallback, purpose: .straightAlbedo):
                .ready(.color(.resolved(.straightAlpha)))])
        let snapshot = cache.launchEnvelopeCapabilitySnapshot()
        let variants = try snapshot.variants.map { variant -> [String: Any] in
            let program = variant.frontendProgram
            var result: [String: Any] = ["pmaSlots": variant.premultipliedColorInputSlots.sorted(),
                "backend": program.backend.rawValue, "profile": variant.routeDecision.profile,
                "colorTransfer": String(describing: program.colorTransfer),
                "colorSlots": program.colorBoundary?.colorInputSlots ?? [],
                "metalSource": program.metalSource,
                "metalSHA256": SceneShaderStableDigest.hash(Data(program.metalSource.utf8))]
            if name == "source-default" || name == "opaque-output" {
                result["pixels"] = try render(program)
            }
            return result
        }
        return ["launch": String(describing: launch), "ready": snapshot.allEntriesReady,
                "variants": variants, "vertex": shader.stages[0].source,
                "fragment": fragment]
    }

    static func render(_ program: SceneAuthoredShaderProgram,
                       providerPixel: [Float] = [0.1, 0.3, 0.2, 0.5], providerSlot: Int = 3,
                       inputMask: UInt32 = (1 << 0) | (1 << 3),
                       finalized: SceneResolvedMaterialProgram? = nil) throws -> [Float] {
        let device = MTLCreateSystemDefaultDevice()!
        let library = try device.makeLibrary(source: program.metalSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: program.vertexFunctionName)
        descriptor.fragmentFunction = library.makeFunction(name: program.fragmentFunctionName)
        descriptor.colorAttachments[0].pixelFormat = .rgba32Float
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: 8, height: 8, mipmapped: false)
        textureDescriptor.storageMode = .shared
        textureDescriptor.usage = [.shaderRead, .renderTarget]
        let output = device.makeTexture(descriptor: textureDescriptor)!
        textureDescriptor.width = 1
        textureDescriptor.height = 1
        let primary = device.makeTexture(descriptor: textureDescriptor)!
        let background = device.makeTexture(descriptor: textureDescriptor)!
        for (texture, values) in [(primary, [Float(0.2), 0.1, 0.05, 0.5]),
                                  (background, providerPixel)] {
            values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, 1, 1),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 16) }
        }
        var uniforms = finalized?.uniformBytes ?? Data(count: max(16, program.uniformLayout.byteSize))
        for field in program.uniformLayout.fields where finalized == nil && field.authoredName == "mwxRenderSize" {
            [Float(8), Float(8)].withUnsafeBytes { uniforms.replaceSubrange(
                field.offset..<(field.offset + 8), with: $0) }
        }
        for field in program.uniformLayout.fields
            where finalized == nil && field.authoredName == SceneShaderColorBoundary.uniformName {
            var mask = inputMask
            withUnsafeBytes(of: &mask) { uniforms.replaceSubrange(
                field.offset..<(field.offset + 4), with: $0) }
        }
        let buffer = uniforms.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)!
        }
        let sampler = device.makeSamplerState(descriptor: MTLSamplerDescriptor())!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let command = device.makeCommandQueue()!.makeCommandBuffer()!
        let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: program.uniformBufferIndex)
        encoder.setFragmentBuffer(buffer, offset: 0, index: program.uniformBufferIndex)
        for binding in program.textureBindings {
            let texture: MTLTexture
            if let finalized {
                guard let resolved = finalized.textureSlots[binding.slot]?.resource.publication.texture else {
                    throw NSError(domain: "background-color-GPU", code: 2)
                }
                texture = resolved
            } else {
                texture = binding.slot == providerSlot ? background : primary
            }
            encoder.setVertexTexture(texture, index: binding.slot)
            encoder.setFragmentTexture(texture, index: binding.slot)
            encoder.setVertexSamplerState(sampler, index: binding.slot)
            encoder.setFragmentSamplerState(sampler, index: binding.slot)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw NSError(domain: "background-color-GPU", code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(describing: command.error)])
        }
        var values = [Float](repeating: 0, count: 4)
        values.withUnsafeMutableBytes { output.getBytes($0.baseAddress!, bytesPerRow: 16,
            from: MTLRegionMake2D(3, 3, 1, 1), mipmapLevel: 0) }
        return values
    }

    static func main() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { print("{}"); return }
        let result = ["source-default": try evaluate("source-default"),
            "opaque-output": try evaluate("opaque-output", opaque: true),
            "author-override": try evaluate("author-override", override: true),
            "data-default": try evaluate("data-default", mode: "rgbmask"),
            "unknown-target": try evaluate("unknown-target", defaultName: "_rt_Unknown"),
            "named-provider": try namedProviderColorBoundary("named-provider", mixed: false),
            "mixed-provider": try namedProviderColorBoundary("mixed-provider", mixed: true),
            "regular-provider": try namedProviderColorBoundary("regular-provider", mixed: false, regular: true),
            "regular-default": try namedProviderColorBoundary("regular-default", mixed: false, regular: true, defaultAsset: true),
            "regular-self": try namedProviderColorBoundary("regular-self", mixed: false, regular: true, selfReference: true),
            "regular-alias": try namedProviderColorBoundary("regular-alias", mixed: false, regular: true, graphAlias: true),
            "regular-no-context": try namedProviderColorBoundary("regular-no-context", mixed: false, regular: true, hasEffectContext: false),
            "regular-conditional": try namedProviderColorBoundary("regular-conditional", mixed: false, regular: true, conditional: true)]
        print(String(data: try JSONSerialization.data(withJSONObject: result,
            options: [.sortedKeys]), encoding: .utf8)!)
    }
}
'''


def hashes(paths: list[Path]) -> dict[str, str]:
    return {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}


class SceneBackgroundGenericColorABITests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary = tempfile.TemporaryDirectory(prefix="mwx-background-color-")
        cls.addClassCleanup(cls.temporary.cleanup)
        root = Path(cls.temporary.name)
        app = compiler_bundle(root).rename(root / "Probe.app")
        plist = app / "Contents/Info.plist"
        identity = plistlib.loads(plist.read_bytes())
        identity.update(CFBundlePackageType="APPL", CFBundleExecutable="Probe")
        plist.write_bytes(plistlib.dumps(identity))
        (app / "Contents/MacOS").mkdir()
        binary = app / "Contents/MacOS/Probe"
        support, harness = root / "Support.swift", root / "Harness.swift"
        harness.write_text(HARNESS + NAMED_PROVIDER_FIXTURE.read_text())
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(root / "clang-cache")
        frozen = root / "sources"
        frozen.mkdir()
        frozen_sources = []
        ref = os.environ.get("MWX_BACKGROUND_COLOR_PRODUCT_REF")
        for index, source in enumerate(SOURCES):
            target = frozen / f"{index}_{source.name}"
            target.write_bytes(subprocess.check_output(
                ["git", "show", f"{ref}:{source.relative_to(REPOSITORY_ROOT)}"], cwd=REPOSITORY_ROOT)
                if ref else source.read_bytes())
            frozen_sources.append(target)
        before = hashes(frozen_sources + [harness])
        command = ["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-D", "SCENE_GRAPH_TESTING", "-whole-module-optimization", "-Onone",
            *map(str, frozen_sources), str(harness), "-framework", "Metal",
            "-framework", "CoreGraphics", "-framework", "ImageIO", "-framework", "Security",
            "-module-cache-path", str(root / "modules"), "-o", str(binary)]
        compiled = subprocess.run(command, cwd=REPOSITORY_ROOT, env=environment,
                                  capture_output=True, text=True, timeout=240)
        evidence_raw = os.environ.get("MWX_BACKGROUND_COLOR_EVIDENCE")
        evidence = Path(evidence_raw) if evidence_raw else None
        if evidence:
            evidence.mkdir(parents=True, exist_ok=True)
            (evidence / "compile.json").write_text(json.dumps({"command": command,
                "returncode": compiled.returncode, "stderr": compiled.stderr,
                "before": before, "after": hashes(frozen_sources + [harness])}, indent=2) + "\n")
        if compiled.returncode:
            raise RuntimeError(compiled.stderr)
        cls.results = {}
        for route in ("prefer-generic", "disable-generic"):
            cache = root / route
            cache.mkdir()
            requests = cache / "requests"
            requests.mkdir()
            environment.update(MWX_SCENE_GENERIC_SHADER_ROUTE=route,
                               MWX_SCENE_GENERIC_SHADER_CACHE=str(cache),
                               MWX_SCENE_GENERIC_SHADER_REQUESTS=str(requests))
            environment.pop("MWX_SCENE_GENERIC_SHADER_PROFILE_ROUTES", None)
            if route == "disable-generic":
                environment["MWX_SCENE_GENERIC_SHADER_PROFILE_ROUTES"] = "ordinary-shader=disable-generic"
            completed = subprocess.run([str(binary)], cwd=REPOSITORY_ROOT, env=environment,
                                       capture_output=True, text=True, timeout=120)
            if evidence:
                (evidence / f"{route}.log").write_text(completed.stderr)
                (evidence / f"{route}.json").write_text(completed.stdout)
                (evidence / f"{route}-requests.json").write_text(json.dumps([
                    json.loads(path.read_text()) for path in sorted(requests.glob("*.json"))
                ], indent=2) + "\n")
            if completed.returncode:
                raise RuntimeError(completed.stderr or completed.stdout)
            cls.results[route] = json.loads(completed.stdout)
        if before != hashes(frozen_sources + [harness]):
            raise RuntimeError("Production inputs changed during the background ABI gate")
        if not all(cls.results.values()):
            raise unittest.SkipTest("Metal unavailable; no background ABI/GPU evidence")

    def test_default_background_fact_reaches_both_compilers(self) -> None:
        for route, name, backend in (
            ("prefer-generic", "source-default", "genericCompilerArtifact"),
            ("disable-generic", "opaque-output", "boundedSwift"),
        ):
            with self.subTest(route=route, name=name):
                result = self.results[route][name]
                self.assertTrue(result["ready"], result)
                self.assertTrue(result["variants"], result)
                for variant in result["variants"]:
                    self.assertEqual(variant["backend"], backend, variant)
                    self.assertEqual(variant["pmaSlots"], [3], variant)
                    self.assertEqual(variant["colorSlots"], [0, 3], variant)
        # Input facts do not admit an unproved output on the bounded route.
        bounded_unclassified = self.results["disable-generic"]["source-default"]
        self.assertEqual(bounded_unclassified["variants"], [])
        self.assertIn("colorContractUnproven", bounded_unclassified["launch"])

    def test_background_is_unpremultiplied_once_at_the_author_boundary(self) -> None:
        # Both inputs are known PMA: (.2,.1,.05,.5) and (.1,.3,.2,.5).
        # Authored mix consumes their straight RGB, then changes coverage only.
        expected = [0.32, 0.36, 0.22, math.sqrt(0.5)]
        for route, name, wanted in (
            ("prefer-generic", "source-default", expected),
            ("disable-generic", "opaque-output", [0.32, 0.36, 0.22, 1.0]),
        ):
            for variant in self.results[route][name]["variants"]:
                with self.subTest(route=route):
                    for observed, value in zip(variant["pixels"], wanted, strict=True):
                        self.assertAlmostEqual(observed, value, delta=0.00003)

    def test_overrides_data_and_unknown_targets_do_not_gain_background_color_authority(self) -> None:
        for route, results in self.results.items():
            with self.subTest(route=route):
                self.assertTrue(results["unknown-target"]["launch"].startswith("failure("))
                self.assertEqual(results["unknown-target"]["variants"], [])
                for name in ("author-override", "data-default"):
                    if route == "prefer-generic":
                        self.assertTrue(results[name]["variants"], results[name])
                    else:
                        self.assertTrue(results[name]["launch"].startswith("failure("))
                    for variant in results[name]["variants"]:
                        self.assertNotIn(3, variant["pmaSlots"], variant)

    def test_nonregular_named_provider_keeps_color_boundary_and_data_variant_does_not(self) -> None:
        for route, results in self.results.items():
            with self.subTest(route=route):
                single, mixed = results["named-provider"], results["mixed-provider"]
                for result, count in ((single, 1), (mixed, 2)):
                    self.assertTrue(result["ready"], result)
                    self.assertEqual(len(result["variants"]), count, result)
                    for variant in result["variants"]:
                        self.assertEqual(variant["backend"], "genericCompilerArtifact"
                            if route == "prefer-generic" else "boundedSwift", variant)
                color = single["variants"][0]
                self.assertTrue(color["isRGBMask"], color)
                self.assertEqual(color["profilePMASlots"], [1], color)
                self.assertEqual(color["preservedSlots"], [], color)
                self.assertEqual(color["colorSlots"], [0, 1], color)
                data = next(v for v in mixed["variants"] if v["preservedSlots"] == [1])
                mixed_color = next(v for v in mixed["variants"] if not v["preservedSlots"])
                self.assertEqual(mixed_color["colorSlots"], [0, 1], mixed_color)
                self.assertEqual(mixed_color["profilePMASlots"], [1]
                    if route == "prefer-generic" else [], mixed_color)
                self.assertEqual(data["profilePMASlots"], [], data)
                self.assertEqual(data["colorSlots"], [0], data)
                # Primary PMA=(.2,.1,.05,.5) gives authored RGB=(.4,.2,.1).
                # Color provider PMA=(.1,.3,.2,.5) and straight=(.2,.6,.4,.5)
                # are equivalent. Data keeps RGB=(.1,.3,.2), with alpha=.5.
                for variant in (color, mixed_color):
                    for label in ("pmaPixels", "straightPixels"):
                        for observed, expected in zip(variant[label], [0.3, 0.4, 0.25, 1.0], strict=True):
                            self.assertAlmostEqual(observed, expected, delta=0.00003, msg=variant)
                for observed, expected in zip(data["dataPixels"], [0.25, 0.25, 0.15, 1.0], strict=True):
                    self.assertAlmostEqual(observed, expected, delta=0.00003, msg=data)

    def test_regular_named_single_candidate_prepares_and_selects_both_input_abis(self) -> None:
        for route, results in self.results.items():
            with self.subTest(route=route):
                result = results["regular-provider"]
                self.assertTrue(result["ready"], result)
                self.assertEqual(result["candidateCount"], 1)
                self.assertEqual(len(result["variants"]), 2, result)
                color = next(v for v in result["variants"] if not v["preservedSlots"])
                data = next(v for v in result["variants"] if v["preservedSlots"] == [1])
                for variant in (color, data):
                    self.assertFalse(variant["isRGBMask"], variant)
                    self.assertEqual(variant["backend"], "genericCompilerArtifact"
                        if route == "prefer-generic" else "boundedSwift", variant)
                self.assertEqual(color["profilePMASlots"], [1], color)
                self.assertEqual(color["colorSlots"], [0, 1], color)
                self.assertEqual(data["profilePMASlots"], [], data)
                self.assertEqual(data["colorSlots"], [0], data)

    def test_regular_named_colors_unpremultiply_once_and_data_preserves_all_channels(self) -> None:
        # The real primary publication (.25,.125,.0625,.5) is PMA. Two
        # provider colors vary coverage; the second data RGB exceeds alpha,
        # so an accidental color transform changes every observed RGB term.
        expected = {
            "pma-half": [0.375, 0.5, 0.3125, 1.0],
            "straight-half": [0.375, 0.5, 0.3125, 1.0],
            "pma-quarter": [0.5625, 0.21875, 0.21875, 1.0],
            "straight-quarter": [0.5625, 0.21875, 0.21875, 1.0],
            "data-half": [0.3125, 0.3125, 0.1875, 1.0],
            "data-quarter": [0.5625, 0.21875, 0.21875, 1.0],
            "data-ready-again": [0.3125, 0.3125, 0.1875, 1.0],
        }
        for route, results in self.results.items():
            selections = results["regular-provider"].get("selections", {})
            for name, pixels in expected.items():
                with self.subTest(route=route, name=name):
                    row = selections.get(name, {})
                    self.assertEqual(row.get("status"), "ready", row)
                    purpose = ("preserved-channels" if name.startswith("data-") else
                               "straight-albedo" if name.startswith("straight-") else "premultiplied-color")
                    self.assertEqual(row["purpose"], purpose, row)
                    self.assertEqual(row["colorSlots"], [0]
                        if name.startswith("data-") else [0, 1], row)
                    for observed, value in zip(row["pixels"], pixels, strict=True):
                        self.assertAlmostEqual(observed, value, delta=0.00003, msg=row)

    def test_regular_named_missing_states_do_not_reuse_color_or_recompile(self) -> None:
        for route, results in self.results.items():
            with self.subTest(route=route):
                selections = results["regular-provider"].get("selections", {})
                for name in ("pending", "unavailable", "absent", "missing"):
                    row = selections.get(name, {})
                    self.assertEqual(row.get("status"), "failed", row)
                    self.assertNotIn("pixels", row)
                self.assertTrue(selections.get("cacheStable"), selections)
                self.assertEqual(selections["data-ready-again"]["status"], "ready")
                self.assertEqual(selections["stale"]["status"], "publication-rejected")
                self.assertNotIn("pixels", selections["stale"])

    def test_regular_default_self_and_graph_alias_keep_their_single_color_route(self) -> None:
        for route, results in self.results.items():
            for name in ("regular-default", "regular-self", "regular-alias", "regular-no-context"):
                with self.subTest(route=route, name=name):
                    row = results[name]
                    self.assertTrue(row["ready"], row)
                    self.assertEqual(len(row["variants"]), 1, row)
                    self.assertEqual(row["variants"][0]["preservedSlots"], [], row)
            for name, wanted in (
                ("regular-default", [0.5625, 0.21875, 0.21875, 1.0]),
                ("regular-alias", [0.5, 0.25, 0.125, 1.0]),
            ):
                with self.subTest(route=route, name=name):
                    selection = results[name]["selections"]["absent"]
                    self.assertEqual(selection["status"], "ready", selection)
                    for observed, expected in zip(selection["pixels"], wanted, strict=True):
                        self.assertAlmostEqual(observed, expected, delta=0.00003, msg=selection)
                    self.assertEqual(results[name]["selections"]["data-half"]["status"], "failed")

    def test_conditional_regular_named_sampler_absence_selects_prepared_inactive_program(self) -> None:
        for route, results in self.results.items():
            with self.subTest(route=route):
                row = results["regular-conditional"]
                self.assertTrue(row["ready"], row)
                self.assertTrue(any(v["activeSlots"] == [0] for v in row["variants"]), row)
                selected = row["selections"]["absent"]
                self.assertEqual(selected["status"], "ready", selected)
                self.assertEqual(selected["activeSlots"], [0], selected)
                self.assertEqual(selected["colorSlots"], [0], selected)
                for observed, expected in zip(selected["pixels"], [0.5, 0.25, 0.125, 1.0], strict=True):
                    self.assertAlmostEqual(observed, expected, delta=0.00003, msg=selected)
                self.assertEqual(row["selections"]["data-ready-again"]["status"], "ready", row)
                self.assertTrue(row["selections"]["cacheStable"], row)


if __name__ == "__main__":
    unittest.main()
