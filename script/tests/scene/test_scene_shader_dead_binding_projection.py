#!/usr/bin/env python3
"""Dead resource projection through the production bounded and generic compilers."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPOSITORY_ROOT / "script"))
from script.scene.scene_swift_source_sets import scene_swift_sources
from script.tests.scene.test_scene_generic_shader_texture_transform_compiler import compiler_bundle

SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SOURCES = list(dict.fromkeys([
    *scene_swift_sources("authored_shader_frontend_core"),
    *scene_swift_sources("generic_shader_compiler_preparation_implementation"),
    SCENE_ROOT / "Compilation/Material/SceneResolvedMaterialGenericShaderProgramArtifact.swift",
    SCENE_ROOT / "Compilation/Material/SceneResolvedMaterialGenericShaderRequest.swift",
]))
HARNESS = (Path(__file__).resolve().parents[1] / "fixtures") / "scene/material/SceneShaderDeadBindingProjectionHarness.swift"
FRAGMENT = """uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
varying vec4 v_Coordinates;
void main() { gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy); }
"""
DEAD_CHAIN = """v_Coordinates.xy = a_TexCoord;
float padding = 1.0;
vec2 res0 = g_Texture1Resolution.xy - padding;
float ratio0 = res0.x / res0.y;
float ratio1 = g_Texture1Resolution.x / g_Texture1Resolution.y;
float horizontal = step(ratio0, ratio1);
vec2 ratio = mix(vec2(1., ratio1 / ratio0), vec2(ratio0 / ratio1, 1.),
                 1 == int(1) ? 1. - horizontal : horizontal);
v_Coordinates.zw = v_Coordinates.xy / res0 * ratio + .5;
float S = min(res0.x / g_Texture1Resolution.x, res0.y / g_Texture1Resolution.y);
vec2 excessSize = (res0 - g_Texture1Resolution.xy * S) / res0;
v_Coordinates.zw += excessSize * ratio * .5;
gl_Position = vec4(a_Position, 1.0);"""
INVERSE = "g_EffectTextureProjectionMatrixInverse"
INVERSE_DECLARATION = f"uniform mat4 {INVERSE};\n"
ACTIVE_FRAGMENT = FRAGMENT.replace("uniform sampler2D g_Texture1;\n", "")
UNPROJECT = f"mul(vec4(a_TexCoord, 0.0, 1.0), {INVERSE}).xyw"
INVERSE_CHAIN = f"""v_Coordinates.xy = a_TexCoord;
vec3 unprojected = {UNPROJECT};
vec2 localUV = unprojected.xy / unprojected.z;
v_Coordinates.zw = localUV;
gl_Position = vec4(a_Position, 1.0);"""


def vertex(body: str, helpers: str = "", *,
           uniforms: str = "uniform vec4 g_Texture1Resolution;\n") -> str:
    return uniforms + """attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec4 v_Coordinates;
""" + helpers + "\nvoid main() {\n" + body + "\n}\n"


def fragment_sample(body: str, helpers: str = "", *, slot: int = 3,
                    resource: str = "backgroundBuffer", uniforms: str = "") -> str:
    annotation = json.dumps({"material": resource, "hidden": True})
    return (f"uniform sampler2D g_Texture0;\nuniform sampler2D g_Texture{slot}; // {annotation}\n"
            + uniforms + "varying vec4 v_Coordinates;\n" + helpers
            + "\nvoid main() {\n" + body + "\n}\n")


class SceneShaderDeadBindingProjectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary = tempfile.TemporaryDirectory(prefix="mwx-dead-binding-")
        cls.addClassCleanup(cls.temporary.cleanup)
        cls.root = Path(cls.temporary.name)
        cls.bundle = compiler_bundle(cls.root)
        cls.binary = cls.root / "probe"
        cls.evidence = Path(os.environ["MWX_DEAD_BINDING_EVIDENCE"]) if os.environ.get(
            "MWX_DEAD_BINDING_EVIDENCE") else None
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(cls.root / "clang-cache")
        command = ["xcrun", "swiftc", *(str(p) for p in SOURCES), str(HARNESS),
                   "-module-cache-path", str(cls.root / "swift-cache"), "-o", str(cls.binary)]
        completed = subprocess.run(command, cwd=REPOSITORY_ROOT, env=environment,
                                   capture_output=True, text=True, timeout=180)
        if cls.evidence:
            cls.evidence.mkdir(parents=True, exist_ok=True)
            (cls.evidence / "build.json").write_text(json.dumps({
                "command": command, "returncode": completed.returncode,
                "stderr": completed.stderr,
                "sources": {str(p.relative_to(REPOSITORY_ROOT)): hashlib.sha256(
                    p.read_bytes()).hexdigest() for p in [*SOURCES, HARNESS]},
            }, indent=2) + "\n")
        if completed.returncode:
            raise RuntimeError(completed.stderr)

    def compile(self, source: str, fragment: str = FRAGMENT,
                *, metadata: dict | None = None) -> dict:
        request = {"stages": [{"stage": "vertex", "source": source},
                              {"stage": "fragment", "source": fragment}], **(metadata or {})}
        key = hashlib.sha256(json.dumps(request, sort_keys=True).encode()).hexdigest()
        path = self.root / f"{key}.json"
        path.write_text(json.dumps(request))
        completed = subprocess.run([str(self.binary), str(path), str(self.bundle)], cwd=REPOSITORY_ROOT,
                                   capture_output=True, text=True, timeout=90)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        output = json.loads(completed.stdout)
        if self.evidence:
            (self.evidence / f"{key}.input.json").write_text(json.dumps(request, indent=2))
            (self.evidence / f"{key}.result.json").write_text(json.dumps(output, indent=2))
        return output

    def test_direct_increment_and_decrement_remain_observable(self) -> None:
        for mutation in ("counter++", "++counter", "counter--", "--counter"):
            with self.subTest(mutation=mutation):
                result = self.compile(vertex(f"""float counter = 0.0;
v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2(g_Texture1Resolution.x * {mutation}, 0.0);
gl_Position = vec4(a_Position + vec3(counter), 1.0);"""))
                self.assertEqual(result.get("boundedSlots"), [0, 1], result)
                self.assertIn("g_Texture1Resolution", result["boundedUniforms"])
                self.assertEqual(result["boundedMetalError"], "")
                self.assertEqual(result.get("genericSlots"), [0, 1], result)
                self.assertEqual(result["genericMetalError"], "")

    def assert_compiled_slots(self, result: dict, slots: list[int]) -> None:
        self.assertEqual(result.get("boundedSlots"), slots, result)
        self.assertEqual(result.get("genericSlots"), slots, result)
        self.assertEqual(result["boundedMetalError"], "")
        self.assertEqual(result["genericMetalError"], "")
        self.assertTrue(result.get("genericProgramAccepted"), result)

    def assert_layout_uniform(self, result: dict, name: str, *, present: bool,
                              backends: tuple[str, ...] = ("bounded", "generic")) -> None:
        for backend in backends:
            fields = result[f"{backend}Layout"]["fields"]
            self.assertEqual(any(field["authoredName"] == name for field in fields),
                             present, (backend, name, result))

    def test_dead_inverse_without_inactive_sampler_leaves_no_runtime_abi(self) -> None:
        variants = [
            (INVERSE, UNPROJECT, "v_Coordinates", 0),
            ("g_ModelViewProjectionMatrixInverse",
             f"({INVERSE} * vec4(a_TexCoord * vec2(1.0), 0.0, 1.0)).xyw",
             "renamedCoordinates", 3),
        ]
        for name, expression, varying, slot in variants:
            with self.subTest(uniform=name, slot=slot):
                body = (INVERSE_CHAIN.replace(UNPROJECT, expression)
                        .replace("unprojected", "worldCoordinate")
                        .replace("localUV", "planeUV").replace(INVERSE, name))
                source = vertex(body, uniforms=f"uniform mat4 {name};\n")
                source = source.replace("v_Coordinates", varying)
                fragment = ACTIVE_FRAGMENT.replace("g_Texture0", f"g_Texture{slot}")
                fragment = fragment.replace("v_Coordinates", varying)
                result = self.compile(source, fragment, metadata={"verifyRepeatedCompilation": True})
                self.assert_compiled_slots(result, [slot])
                self.assert_layout_uniform(result, name, present=False)
                control = self.compile(vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="").replace("v_Coordinates", varying),
                                       fragment)
                self.assert_compiled_slots(control, [slot])
                for backend in ("bounded", "generic"):
                    self.assertEqual(result[f"{backend}Layout"], control[f"{backend}Layout"])
                self.assertEqual(result["genericRepeatedLayout"], result["genericLayout"])
                self.assertTrue(result["genericRepeatedArtifactEqual"])

    def test_audio_dynamic_loop_does_not_block_generic_dead_uniform_projection(self) -> None:
        fragment = """uniform sampler2D g_Texture0;
uniform float g_AudioSpectrum16Left[16];
uniform float g_Time;
varying vec4 v_Coordinates;
void main() {
    float energy = 0.0;
    for (int i = 0; i < int(g_Time); ++i) {
        energy += g_AudioSpectrum16Left[i % 16];
    }
    gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy) * vec4(vec3(energy), 1.0);
}
"""
        result = self.compile(vertex(INVERSE_CHAIN, uniforms=INVERSE_DECLARATION), fragment)
        self.assertEqual(result["boundedDiagnostics"], ["dynamicLoop"], result)
        self.assertNotIn("boundedLayout", result)
        self.assertEqual(result.get("genericSlots"), [0], result)
        self.assertEqual(result["genericMetalError"], "")
        self.assertGreater(result["genericLoopGuardCap"], 0)
        self.assert_layout_uniform(result, INVERSE, present=False, backends=("generic",))
        self.assert_layout_uniform(result, "g_AudioSpectrum16Left", present=True,
                                   backends=("generic",))

    def test_uncalled_helper_texture_is_absent_from_generic_bindings(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        sample = "texSample2D(g_Texture0, v_Coordinates.xy)"
        for helper, slot in (("sampleUnused", 2), ("renamedLookup", 5)):
            for active in (False, True):
                with self.subTest(helper=helper, slot=slot, active=active):
                    fragment = FRAGMENT.replace("g_Texture1", f"g_Texture{slot}")
                    fragment = fragment.replace("void main()", f"""vec4 {helper}(vec2 uv) {{
    return texSample2D(g_Texture{slot}, uv);
}}
void main()""")
                    if active:
                        fragment = fragment.replace(
                            sample, f"mix({sample}, {helper}(v_Coordinates.xy), 0.5)")
                    result = self.compile(source, fragment, metadata={"verifyRepeatedCompilation": True})
                    self.assertEqual(result.get("genericSlots"), [0, slot] if active else [0],
                                     result.get("genericFailure", result))
                    self.assertEqual(result["genericMetalError"], "")
                    self.assertEqual(result["genericRepeatedLayout"], result["genericLayout"])
                    self.assertTrue(result["genericRepeatedArtifactEqual"])

    def test_builder_projects_only_resources_absent_from_both_metal_interfaces(self) -> None:
        uniform = "struct MWXUniforms { float2 mwxRenderSize; };\n"
        reflection = {
            "types": {"_1": {"members": [
                {"name": "mwxRenderSize", "type": "vec2", "offset": 0}]}},
            "ubos": [{"type": "_1", "block_size": 16, "set": 0, "binding": 8}],
        }
        vertex_msl = uniform + "vertex float4 v() { return float4(0.0); }"
        fragment_msl = uniform + """struct Output { float4 mwxFragColor [[color(0)]]; };
fragment Output f(texture2d<float> g_Texture0 [[texture(0)]],
                  sampler sourceSampler [[sampler(0)]]EXTRA_PARAMETER) {
    Output out;
    EXTRA_USE
    out.mwxFragColor = g_Texture0.sample(sourceSampler, float2(0.5));
    return out;
}
"""

        def build(slot: int, *, parameter: str = "", use: str = "",
                  reflected: dict | None = None, vertex_sample: bool = False) -> dict:
            ghost = {"name": f"g_Texture{slot}", "binding": slot}
            vertex = vertex_msl
            if vertex_sample:
                vertex = uniform + f"""vertex float4 v(
    texture2d<float> g_Texture{slot} [[texture({slot})]],
    sampler vertexSampler [[sampler({slot})]]) {{
    return g_Texture{slot}.sample(vertexSampler, float2(0.5), level(0.0));
}}"""
            stages = [{
                "stage": stage, "source": source, "authoredSource": source, "msl": msl,
                "reflection": dict(reflection, textures=textures),
            } for stage, source, msl, textures in (
                ("vertex", "void main() {}", vertex, [ghost] if vertex_sample else []),
                ("fragment", ACTIVE_FRAGMENT, fragment_msl.replace(
                    "EXTRA_PARAMETER", parameter).replace("EXTRA_USE", use),
                 [{"name": "g_Texture0", "binding": 0}]
                 + ([] if vertex_sample else [ghost if reflected is None else reflected])),
            )]
            return self.compile("", metadata={"builderStages": stages})

        for slot in (2, 5):
            with self.subTest(slot=slot, resource="absent"):
                self.assertEqual(build(slot), {"builderBindings": [{"name": "g_Texture0", "slot": 0}]})
            with self.subTest(slot=slot, resource="vertex-only"):
                self.assertEqual(build(slot, vertex_sample=True), {"builderBindings": [
                    {"name": "g_Texture0", "slot": 0}, {"name": f"g_Texture{slot}", "slot": slot}]})
            for kind, access in (
                ("texture2d<float>", "read(uint2(0))"),
                ("texture2d<half, access::sample>", "gather(sourceSampler, float2(0.5))"),
                ("texture3d<float, access::read>", "read(uint3(0))"),
                ("texturecube<half, access::sample>", "get_width()"),
                ("texture2d_array<float, access::read>", "get_width()"),
            ):
                with self.subTest(slot=slot, resource=kind, access=access):
                    result = build(slot,
                        parameter=f", {kind} g_Texture{slot} [[texture({slot})]]",
                        use=f"auto observed = g_Texture{slot}.{access};")
                    self.assertEqual(result, {"builderFailure": "textureUnused"})
            for attribute in (f"texture({slot + 1})", "texture(unknownBinding)"):
                with self.subTest(slot=slot, attribute=attribute):
                    self.assertEqual(build(slot,
                        parameter=f", texture2d<float> g_Texture{slot} [[{attribute}]]"),
                        {"builderFailure": "texture"})
            with self.subTest(slot=slot, attribute="comment-only"):
                self.assertEqual(build(slot, use=f"// ghost [[texture({slot})]]"),
                    {"builderBindings": [{"name": "g_Texture0", "slot": 0}]})
            for reflected in (
                {"name": "unknownTexture", "binding": slot},
                {"name": f"g_Texture{slot}", "binding": slot + 1},
                {"name": "g_Texture10", "binding": 10},
            ):
                with self.subTest(slot=slot, reflected=reflected):
                    self.assertEqual(build(slot, reflected=reflected), {"builderFailure": "texture"})

    def test_live_inverse_varying_position_alias_and_fragment_reads_keep_abi(self) -> None:
        fixtures = [
            (INVERSE_CHAIN, ACTIVE_FRAGMENT.replace("v_Coordinates.xy", f"vec2(v_Coordinates.{c})"))
            for c in ("z", "w")
        ]
        fixtures.extend([
            (INVERSE_CHAIN.replace("vec4(a_Position, 1.0)",
                                   "vec4(a_Position + vec3(localUV.x), 1.0)"), ACTIVE_FRAGMENT),
            (INVERSE_CHAIN.replace("gl_Position =", "vec4 alias = v_Coordinates;\ngl_Position =")
             .replace("vec4(a_Position, 1.0)", "vec4(a_Position + vec3(alias.z), 1.0)"),
             ACTIVE_FRAGMENT),
            (INVERSE_CHAIN, INVERSE_DECLARATION + ACTIVE_FRAGMENT.replace(
                "texSample2D(g_Texture0, v_Coordinates.xy)",
                f"{INVERSE} * texSample2D(g_Texture0, v_Coordinates.xy)")),
        ])
        for body, fragment in fixtures:
            with self.subTest(body=body[-100:], fragment=fragment):
                result = self.compile(vertex(body, uniforms=INVERSE_DECLARATION), fragment)
                self.assert_compiled_slots(result, [0])
                self.assert_layout_uniform(result, INVERSE, present=True)

    def test_inverse_nested_side_effect_sample_and_authored_call_keep_abi(self) -> None:
        nested = INVERSE_CHAIN.replace("vec3 unprojected", "if (a_TexCoord.x > 0.5) {\nvec3 unprojected")
        nested = nested.replace("v_Coordinates.zw = localUV;", "v_Coordinates.zw = localUV;\n}")
        fixtures = [(nested, ""), (INVERSE_CHAIN.replace(
            UNPROJECT, f"mul(texSample2D(g_Texture0, a_TexCoord), {INVERSE}).xyw"),
            "uniform sampler2D g_Texture0;")]
        for mutation in ("counter++", "(counter = 2.0)"):
            body = "float counter = 1.0;\n" + INVERSE_CHAIN.replace(
                "vec4(a_TexCoord, 0.0, 1.0)", f"vec4(a_TexCoord * {mutation}, 0.0, 1.0)")
            body = body.replace("vec4(a_Position, 1.0)",
                                "vec4(a_Position + vec3(counter), 1.0)")
            fixtures.append((body, ""))
        fixtures.append((INVERSE_CHAIN.replace(
            UNPROJECT, f"authorWarp(vec4(a_TexCoord, 0.0, 1.0), {INVERSE})"),
            "vec3 authorWarp(vec4 p, mat4 m) { return (m * p).xyw; }"))
        for body, helpers in fixtures:
            with self.subTest(body=body, helpers=helpers):
                result = self.compile(vertex(body, helpers, uniforms=INVERSE_DECLARATION),
                                      ACTIVE_FRAGMENT)
                self.assertEqual(result["vertex"], vertex(body, helpers, uniforms=INVERSE_DECLARATION))
                self.assertEqual(result.get("genericSlots"), [0], result)
                self.assertEqual(result["genericMetalError"], "")
                self.assert_layout_uniform(result, INVERSE, present=True, backends=("generic",))

    def test_authored_mul_and_macro_shadow_are_not_erased(self) -> None:
        for helper in ("vec4 mul(vec4 p, mat4 m) { return m * p; }", "#define mul 4"):
            with self.subTest(helper=helper):
                source = vertex(INVERSE_CHAIN, helper, uniforms=INVERSE_DECLARATION)
                result = self.compile(source, ACTIVE_FRAGMENT)
                self.assertEqual(result["vertex"], source)
                if "genericLayout" in result:
                    self.assertEqual(result["genericMetalError"], "")
                    self.assert_layout_uniform(result, INVERSE, present=True,
                                               backends=("generic",))
                else:
                    self.assertIn("stage-link:rejected", result.get("genericFailure", ""), result)

    def test_single_definition_chain_and_compound_dead_writes(self) -> None:
        helpers = "float unrelated() { float S = 3.0; return S; }"
        source = vertex(DEAD_CHAIN, helpers)
        result = self.compile(source)
        self.assert_compiled_slots(result, [0])
        self.assertNotIn("g_Texture1Resolution", result["genericUniforms"])
        self.assertNotIn("g_Texture1Resolution", result["boundedUniforms"])
        self.assertIn(helpers, result["vertex"])
        self.assertIn("gl_Position = vec4(a_Position, 1.0);", result["vertex"])
        self.assertEqual(result["fragment"], FRAGMENT)
        # Reapplying the same canonical owner is stable, with no stale demand.
        repeated = self.compile(result["vertex"], result["fragment"])
        self.assertEqual(repeated["vertex"], result["vertex"])
        self.assertEqual(repeated["genericSlots"], [0])

    def test_pure_direct_builtin_is_projected(self) -> None:
        result = self.compile(vertex("""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = normalize(g_Texture1Resolution.xy);
gl_Position = vec4(a_Position, 1.0);"""))
        self.assert_compiled_slots(result, [0])

    def test_numeric_macro_named_as_builtin_is_not_erased(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2(min(g_Texture1Resolution.x, 0.0), 0.0);
gl_Position = vec4(a_Position, 1.0);""", "#define min 4")
        result = self.compile(source)
        self.assertEqual(result["vertex"], source)
        self.assertIn("stage-link:rejected", result.get("genericFailure", ""), result)
        projection = self.compile(source, metadata={"projectionOnly": True})
        self.assertEqual(projection["samplerNames"], ["g_Texture0", "g_Texture1"])

    def test_opaque_block_preserves_top_level_projection_and_live_reads(self) -> None:
        for active_read in (False, True):
            with self.subTest(active_read=active_read):
                position = "a_Position + vec3(v_Coordinates.z)" if active_read else "a_Position"
                source = vertex(f"""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = normalize(g_Texture1Resolution.xy);
if (a_TexCoord.x > 0.5) {{ gl_Position = vec4({position}, 1.0); }}
else {{ gl_Position = vec4(a_Position, 1.0); }}""")
                result = self.compile(source)
                self.assert_compiled_slots(result, [0, 1] if active_read else [0])

    def test_live_components_position_and_alias_retain_resource(self) -> None:
        fixtures = [
            ("""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = g_Texture1Resolution.xy;
gl_Position = vec4(a_Position + vec3(v_Coordinates.z), 1.0);""", FRAGMENT),
            (DEAD_CHAIN, FRAGMENT.replace("v_Coordinates.xy);", "v_Coordinates.zw);")),
            (DEAD_CHAIN.replace("vec4(a_Position, 1.0)",
                                "vec4(a_Position + vec3(ratio0), 1.0)"), FRAGMENT),
            (DEAD_CHAIN.replace("gl_Position =", "vec4 alias = v_Coordinates;\ngl_Position =")
             .replace("vec4(a_Position, 1.0)", "vec4(a_Position + vec3(alias.z), 1.0)"),
             FRAGMENT),
            (DEAD_CHAIN.replace("v_Coordinates.zw +=", "v_Coordinates.xy +="), FRAGMENT),
        ]
        for body, fragment in fixtures:
            with self.subTest(body=body[-100:]):
                self.assert_compiled_slots(self.compile(vertex(body), fragment), [0, 1])

    def test_mutations_and_authored_calls_are_not_discardable(self) -> None:
        for expression in ("(counter = 1)", "(counter += 1)", "(counter &= 1)",
                           "(counter |= 1)", "(counter ^= 1)", "(counter <<= 1)",
                           "(counter >>= 1)"):
            with self.subTest(expression=expression):
                source = vertex(f"""int counter = 2;
v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2(g_Texture1Resolution.x * float({expression}), 0.);
gl_Position = vec4(a_Position + vec3(float(counter)), 1.0);""")
                result = self.compile(source)
                self.assertEqual(result["vertex"], source)
                self.assertEqual(result.get("genericSlots"), [0, 1], result)
                self.assertEqual(result["genericMetalError"], "")
        for name in ("helper", "min", "mix", "ApplyBlending"):
            with self.subTest(name=name):
                # A distinct signature tests shadowing without invalidating the
                # source through the backend's built-in precision overload rule.
                helper = f"float {name}(float x, int y) {{ return x + float(y); }}"
                source = vertex(f"""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2({name}(g_Texture1Resolution.x, 0), 0.);
gl_Position = vec4(a_Position, 1.0);""", helper)
                result = self.compile(source)
                self.assertEqual(result["vertex"], source)
                self.assertEqual(result.get("genericSlots"), [0, 1], result)
                self.assertEqual(result["genericMetalError"], "")

    def test_authored_helper_with_nested_shadow_and_global_mutation_is_retained(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2(helper(g_Texture1Resolution.x), 0.);
gl_Position = vec4(a_Position + vec3(v_Coordinates.z), 1.0);""", """
float helper(float x) {
    { float v_Coordinates = 0.; }
    v_Coordinates.z++;
    return x;
}""")
        result = self.compile(source)
        self.assertEqual(result["vertex"], source)
        self.assertEqual(result.get("genericSlots"), [0, 1], result)
        self.assertEqual(result["genericMetalError"], "")

    def test_duplicate_local_and_nested_shadow_retain_resource(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
float factor = g_Texture1Resolution.x;
{ float factor = 1.; v_Coordinates.zw = vec2(factor); }
v_Coordinates.zw = vec2(factor);
gl_Position = vec4(a_Position, 1.0);""")
        result = self.compile(source)
        self.assertEqual(result["vertex"], source)
        self.assertEqual(result.get("genericSlots"), [0, 1], result)
        self.assertEqual(result["genericMetalError"], "")

    def test_illegal_write_swizzles_are_not_erased_before_typechecking(self) -> None:
        for swizzle in ("zz", "zq"):
            with self.subTest(swizzle=swizzle):
                source = vertex(f"""v_Coordinates.xy = a_TexCoord;
v_Coordinates.{swizzle} = g_Texture1Resolution.xy;
gl_Position = vec4(a_Position, 1.0);""")
                result = self.compile(source)
                self.assertEqual(result["vertex"], source)
                self.assertIn("stage-link:rejected", result.get("genericFailure", ""), result)
                self.assertEqual(result.get("boundedSlots"), [0, 1])

    def test_projection_budget_and_unreferenced_uniform_preserve_work(self) -> None:
        for expression, names in (("g_Texture1Resolution.xy", ["g_Texture0", "g_Texture1"]),
                                  ("vec2(.25)", ["g_Texture0"])):
            with self.subTest(expression=expression):
                body = "v_Coordinates.xy = a_TexCoord;\n" + (
                    f"v_Coordinates.zw = {expression};\n" * 1024
                ) + "gl_Position = vec4(a_Position, 1.0);"
                source = vertex(body)
                result = self.compile(source, metadata={"projectionOnly": True})
                self.assertEqual(result["vertex"], source)
                self.assertEqual(result["samplerNames"], names)

    def test_dead_fragment_sample_pure_chain_projects_both_compiled_interfaces(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        control = self.compile(source, ACTIVE_FRAGMENT, metadata={"boundTextureSlots": [0]})
        self.assert_compiled_slots(control, [0])
        for slot, resource, local, coordinate in (
            (3, "backgroundBuffer", "unusedColor",
             "(v_Coordinates.xy + g_Texture3Resolution.zw) * 0.5"),
            (5, "owned/renamed-pigment", "independentColor",
             "0.5 * v_Coordinates.xy + g_Texture5Resolution.zw / 2.0"),
        ):
            with self.subTest(slot=slot, resource=resource):
                fragment = fragment_sample(f"""vec2 unusedUV = {coordinate};
vec4 {local} = texSample2D(g_Texture{slot}, unusedUV);
vec3 unusedTint = clamp({local}.rgb * vec3(0.5) + vec3(0.125), 0.0, 1.0);
float unusedEnergy = dot(unusedTint, vec3(1.0));
gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy);""",
                    slot=slot, resource=resource,
                    uniforms=f"uniform vec4 g_Texture{slot}Resolution;\n")
                result = self.compile(source, fragment, metadata={
                    "boundTextureSlots": [0], "verifyRepeatedCompilation": True})
                self.assert_compiled_slots(result, [0])
                for backend in ("bounded", "generic"):
                    self.assert_layout_uniform(result, f"g_Texture{slot}Resolution",
                                               present=False, backends=(backend,))
                    self.assertEqual(result[f"{backend}Layout"], control[f"{backend}Layout"])
                    self.assertRegex(result[f"{backend}Metal"], r"\[\[\s*texture\(\s*0\s*\)\s*\]\]")
                    self.assertNotRegex(result[f"{backend}Metal"],
                                        rf"\[\[\s*texture\(\s*{slot}\s*\)\s*\]\]")
                self.assertEqual(result["genericRepeatedLayout"], result["genericLayout"])
                self.assertTrue(result["genericRepeatedArtifactEqual"])

    def test_fragment_rgb_alpha_branch_and_discard_keep_sample_demand(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        for body, bounded in (
            ("gl_FragColor = vec4(base.rgb + sampled.rgb * 0.25, base.a);", True),
            ("gl_FragColor = vec4(base.rgb, sampled.a);", True),
            ("if (sampled.r > 0.5) { gl_FragColor = base; } else { gl_FragColor = vec4(0.0); }", True),
            ("if (sampled.a < 0.5) discard; gl_FragColor = base;", False),
        ):
            with self.subTest(body=body):
                fragment = fragment_sample("""vec4 sampled = texSample2D(g_Texture3, v_Coordinates.xy);
vec4 base = texSample2D(g_Texture0, v_Coordinates.xy);
""" + body)
                result = self.compile(source, fragment, metadata={"boundTextureSlots": [0]})
                if bounded:
                    self.assert_compiled_slots(result, [0, 3])
                else:
                    self.assertEqual(result["fragment"], fragment)
                    self.assertEqual(result["boundedDiagnostics"], ["unsupportedControlFlow"])
                    self.assertNotIn("boundedSlots", result)
                    self.assertEqual(result.get("genericSlots"), [0, 3], result)
                    self.assertEqual(result["genericMetalError"], "")

    def test_dead_fragment_sample_keeps_vertex_resolution_consumers(self) -> None:
        fragment = fragment_sample("""vec4 unusedSample = texSample2D(g_Texture3, v_Coordinates.xy);
gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy + vec2(v_Coordinates.z));""")
        for body in (
            """v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = vec2(0.0);
gl_Position = vec4(a_Position + vec3(g_Texture3Resolution.x * 0.001), 1.0);""",
            """v_Coordinates.xy = a_TexCoord;
v_Coordinates.zw = g_Texture3Resolution.xy * 0.001;
gl_Position = vec4(a_Position, 1.0);""",
        ):
            with self.subTest(body=body):
                result = self.compile(vertex(body, uniforms="uniform vec4 g_Texture3Resolution;\n"),
                                      fragment, metadata={"boundTextureSlots": [0]})
                self.assert_compiled_slots(result, [0, 3])
                self.assert_layout_uniform(result, "g_Texture3Resolution", present=True)

    def test_fragment_sample_coordinate_mutations_are_not_projected(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        for mutation in ("coordinate.x++", "(coordinate.x += 0.125)"):
            with self.subTest(mutation=mutation):
                fragment = fragment_sample(f"""vec2 coordinate = v_Coordinates.xy;
vec4 unusedSample = texSample2D(g_Texture3, vec2({mutation}, coordinate.y));
gl_FragColor = texSample2D(g_Texture0, coordinate);""")
                result = self.compile(source, fragment, metadata={"boundTextureSlots": [0]})
                self.assertEqual(result["fragment"], fragment)
                self.assertEqual(result.get("boundedSlots"), [0, 3], result)
                self.assertEqual(result["boundedMetalError"], "")
                self.assertIn(0, result.get("genericSlots", []), result)
                self.assertEqual(result["genericMetalError"], "")
                # Generic optimization may remove a pure texture read while
                # retaining its coordinate mutation; the cold projection may not.

    def test_fragment_authored_helper_writes_reach_output(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        for qualifier, write in (("out", "carried = sampled;"),
                                 ("inout", "carried += sampled;")):
            with self.subTest(qualifier=qualifier):
                helpers = (f"vec4 transfer(vec4 sampled, {qualifier} vec4 carried) {{ "
                           + write + " return vec4(0.0); }")
                fragment = fragment_sample("""vec4 carried = vec4(0.0);
vec4 unusedResult = transfer(texSample2D(g_Texture3, v_Coordinates.xy), carried);
gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy) * 0.5 + carried * 0.5;""", helpers)
                result = self.compile(source, fragment, metadata={"boundTextureSlots": [0]})
                self.assertEqual(result["fragment"], fragment)
                self.assert_compiled_slots(result, [0, 3])

    def test_fragment_unproven_or_invalid_calls_are_not_hidden_by_projection(self) -> None:
        source = vertex("""v_Coordinates.xy = a_TexCoord;
gl_Position = vec4(a_Position, 1.0);""", uniforms="")
        for helpers, call in (
            ("", "unknownFunction(sampled)"),
            ("#define normalize 4", "normalize(sampled)"),
        ):
            with self.subTest(helpers=helpers, call=call):
                fragment = fragment_sample(f"""vec4 sampled = texSample2D(g_Texture3, v_Coordinates.xy);
vec4 unusedResult = {call};
gl_FragColor = texSample2D(g_Texture0, v_Coordinates.xy);""", helpers)
                result = self.compile(source, fragment, metadata={"boundTextureSlots": [0]})
                self.assertEqual(result["fragment"], fragment)
                if "boundedSlots" in result:
                    self.assertEqual(result["boundedSlots"], [0, 3], result)
                    self.assertIn("error:", result.get("boundedMetalError", ""), result)
                else:
                    self.assertTrue(result["boundedDiagnostics"], result)
                self.assertNotIn("genericSlots", result)
                self.assertIn("stage-link:rejected", result.get("genericFailure", ""), result)

    def test_authored_requests_have_no_dead_resolution_binding(self) -> None:
        directory = os.environ.get("MWX_DEAD_BINDING_AUTHORED_REQUESTS")
        if not directory:
            self.skipTest("Set MWX_DEAD_BINDING_AUTHORED_REQUESTS for retained real requests")
        for key in ("3fb6d6388ed4b45d76e66fc86b2c660255ee96373ade800393adda11eb299b87",
                    "4c1f3ccfe0b54153749cbf1cd24a99293e4b42d8447c98751c2262faec5c5e23"):
            with self.subTest(request=key):
                request = json.loads((Path(directory) / f"{key}.json").read_text())
                stages = {stage["stage"]: stage["source"] for stage in request["stages"]}
                result = self.compile(stages["vertex"], stages["fragment"], metadata={
                    field: request[field] for field in (
                        "outputSemantics", "premultipliedColorInputSlots")})
                self.assertEqual(result.get("genericSlots"), [0, 3], result)
                self.assertNotIn("g_Texture2Resolution", result["genericUniforms"])
                self.assertEqual(result["genericMetalError"], "")
                self.assertEqual(result["fragment"], stages["fragment"])



if __name__ == "__main__":
    unittest.main()
