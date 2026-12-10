"""Launch visibility may hide display without deferring a consumed named source."""
from pathlib import Path
import copy
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import tempfile
import unittest

from script.web.web_benchmark_capture import png_rgb_pixels
from script.tests.scene.test_scene_directional_shadow_integration import png, quad
from script.tests.support.scene_pkg_fixture import make_package


def fixture_entries(conditional=True, consumer=True, consumer_hidden=False, optional=False, shadow=False, solid_graph=False, solid_mask=False):
    visibility = {"user": {"name": "mode", "condition": "on"}, "value": True} if conditional else False
    scene = {"version": 3, "general": {"orthogonalprojection": {"width": 128, "height": 128}, "clearcolor": "0 0 0"},
             "objects": [{"id": 11, "name": "Blue source display", "image": "models/blue.json", "origin": "24 64 0", "size": "24 24", "visible": visibility},
                         {"id": 33, "name": "Green unaffected peer", "image": "models/util/solidlayer.json", "origin": "110 110 0", "size": "12 12", "color": "0 1 0"}]}
    if consumer:
        scene["objects"].insert(1, {"id": 22, "name": "Named source consumer", "image": "models/white.json", "origin": "64 64 0", "size": "24 24", "dependencies": [11],
                                    "effects": [{"id": 220, "file": "effects/own_sample/effect.json", "visible": True,
                                                 "passes": [{"id": 221, "textures": [None, "_rt_imageLayerComposite_11_a"]}]}]})
    if consumer:
        scene["objects"][1]["visible"] = not consumer_hidden
        if optional or shadow:
            scene["objects"][1]["effects"][0]["passes"][0]["usertextures"] = [None, {"type": "system", "name": "$mediaThumbnail"} if optional else "materials/white.png"]
    project = {"type": "scene", "file": "scene.json", "general": {"properties": {"mode": {"type": "combo", "value": "on", "options": [{"label": "On", "value": "on"}, {"label": "Off", "value": "off"}]}}}}
    entries = {"scene.json": json.dumps(scene).encode(),
               "models/blue.json": json.dumps({"material": "materials/blue.json"}).encode(),
               "models/white.json": json.dumps({"material": "materials/white.json"}).encode(),
               "materials/blue.json": json.dumps({"passes": [{"shader": "genericimage", "textures": ["materials/blue.png"]}]}).encode(),
               "materials/white.json": json.dumps({"passes": [{"shader": "genericimage", "textures": ["materials/white.png"]}]}).encode(),
               "materials/blue.png": png((0, 0, 255, 255)), "materials/white.png": png((255, 255, 255, 255)),
               "effects/own_sample/effect.json": json.dumps({"passes": [{"material": "materials/own_sample.json"}]}).encode(),
               "materials/own_sample.json": json.dumps({"passes": [{"shader": "own_sample", "textures": [None, "_rt_imageLayerComposite_11_a"], "blending": "normal", "depthtest": "disabled", "depthwrite": "disabled", "cullmode": "nocull"}]}).encode(),
               "shaders/own_sample.vert": b"attribute vec3 a_Position;\nattribute vec2 a_TexCoord;\nvarying vec2 v_TexCoord;\nvoid main(){gl_Position=vec4(a_Position,1.0);v_TexCoord=a_TexCoord;}\n",
               "shaders/own_sample.frag": b"uniform sampler2D g_Texture1;\nvarying vec2 v_TexCoord;\nvoid main(){gl_FragColor=texSample2D(g_Texture1,v_TexCoord);}\n"}
    if optional:
        # Keep the admitted two-candidate chain: instance system -> instance
        # named source. Repeating that source in the material creates a third
        # candidate, outside the current bounded mixed-provider contract.
        material = json.loads(entries["materials/own_sample.json"])
        material["passes"][0]["textures"] = [None, None]
        entries["materials/own_sample.json"] = json.dumps(material).encode()
        # Exercise the explicitly declared RGB data path as well as named color.
        entries["shaders/own_sample.frag"] = b'''uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1; // {"mode":"rgbmask","default":"util/white"}
uniform float g_Multiply; // {"material":"multiply","default":1}
uniform float g_AlphaMultiply; // {"material":"alpha","default":1}
varying vec2 v_TexCoord;
vec3 ApplyBlending(const int mode, in vec3 base, in vec3 blend, in float opacity) {
    return mix(base, (blend), opacity);
}
void main() {
    vec4 base = texSample2D(g_Texture0, v_TexCoord);
    vec4 overlay = texSample2D(g_Texture1, v_TexCoord);
    float weight = g_Multiply * overlay.a;
    base.rgb = ApplyBlending(0, base.rgb, overlay.rgb, weight);
    base.a = overlay.a * g_AlphaMultiply;
    gl_FragColor = base;
}
'''
    if solid_graph:
        scene["objects"][0].update(image="models/util/solidlayer.json", visible=False,
            color="1 0 0", effects=[{"id": 110, "file": "effects/own_blue/effect.json", "visible": True}])
        # A later overlapping layer witnesses authored compositor order. The
        # hidden provider's red base must neither appear here nor replace its
        # blue graph publication at the consumer's center.
        scene["objects"].append({"id": 44, "name": "Later red overlap",
            "image": "models/util/solidlayer.json", "origin": "70 64 0", "size": "6 6", "color": "1 0 0"})
        entries.update({"scene.json": json.dumps(scene).encode(),
            "effects/own_blue/effect.json": json.dumps({"passes": [{"material": "materials/own_blue.json"}]}).encode(),
            "materials/own_blue.json": json.dumps({"passes": [{"shader": "own_blue", "blending": "normal",
                "depthtest": "disabled", "depthwrite": "disabled", "cullmode": "nocull"}]}).encode(),
            "shaders/own_blue.vert": entries["shaders/own_sample.vert"],
            "shaders/own_blue.frag": b"uniform sampler2D g_Texture0;\nvarying vec2 v_TexCoord;\nvoid main(){gl_FragColor=texSample2D(g_Texture0,v_TexCoord).bgra;}\n"})
        if solid_mask:
            material = json.loads(entries["materials/own_sample.json"])
            material["passes"][0]["textures"] = ["materials/white.png", "_rt_imageLayerComposite_11_a", "materials/mask.png"]
            entries.update({"materials/own_sample.json": json.dumps(material).encode(),
                "materials/mask.png": png((128, 128, 128, 255)),
                "shaders/own_sample.frag": b'''uniform sampler2D g_Texture1;
uniform sampler2D g_Texture2; // {"mode":"rgbmask"}
varying vec2 v_TexCoord;
void main() {
    vec4 color = texSample2D(g_Texture1, v_TexCoord);
    color.rgb *= texSample2D(g_Texture2, v_TexCoord).r;
    gl_FragColor = color;
}
'''})
    return project, entries


class SceneHiddenProviderIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        executable = os.environ.get("MWX_SCENE_INTEGRATION_APP")
        if not executable:
            raise unittest.SkipTest("requires explicitly frozen Debug App executable")
        cls.app = Path(executable).resolve(strict=True)

    def run_provider(self, conditional=True, consumer=True, launch="off", live=None, consumer_hidden=False, optional=False, shadow=False, inactive_direct=False, solid_graph=False, solid_mask=False, forward_visible=False, media_sampler=None, base_slot=None):
        project, entries = fixture_entries(conditional, consumer, consumer_hidden, optional or media_sampler is not None, shadow, solid_graph, solid_mask)
        if base_slot is not None:
            scene = json.loads(entries["scene.json"])
            source, effect_reader, peer = scene["objects"]
            reader = {"id": 44, "image": "models/util/solidlayer.json", "origin": "64 64 0",
                      "size": "24 24", "dependencies": [11],
                      "instance": {"id": 440, "textures": ["_rt_imageLayerComposite_11_a"]}}
            effect_reader["origin"] = "88 64 0"
            if base_slot in ("solid", "shared-solid"):
                visibility = source.get("visible")
                source.clear()
                source.update({"id": 11, "name": "Red source display",
                    "image": "models/util/solidlayer.json", "origin": "24 64 0",
                    "size": "24 24", "color": "1 0 0", "visible": visibility})
            model = None
            if base_slot == "static-model":
                model = {"id": 55, "name": "Hidden model albedo consumer",
                    "model": "models/shared.mdl", "origin": "0 128 0",
                    "scale": "1 -1 1", "perspective": False, "visible": False,
                    "dependencies": [11]}
                entries["models/shared.mdl"] = quad(24, 48, 64, 88, 0,
                    "materials/shared.json")
                entries["materials/shared.json"] = json.dumps({"passes": [{
                    "shader": "genericimage",
                    "textures": ["_rt_imageLayerComposite_11_a"],
                    "combos": {"LIGHTING": 0}}]}).encode()
            scene["objects"] = [reader, source, peer] + (
                [effect_reader] if base_slot in ("shared", "shared-solid") else []) + (
                [model] if model is not None else [])
            material = json.loads(entries["materials/blue.json"])
            if base_slot == "material":
                material["passes"][0].update(shader="source_swizzle", blending="normal",
                    depthtest="disabled", depthwrite="disabled", cullmode="nocull")
                entries["shaders/source_swizzle.vert"] = entries["shaders/own_sample.vert"]
                entries["shaders/source_swizzle.frag"] = (
                    b'uniform sampler2D g_Texture0; // {"label":"ui_editor_properties_albedo"}\n'
                    b'varying vec2 v_TexCoord;\n'
                    b'void main(){gl_FragColor=texSample2D(g_Texture0,v_TexCoord).bgra;}\n')
            elif base_slot == "sprite":
                material["passes"][0]["textures"] = ["materials/flipbook.tex"]
                atlas = b"TEXV0005\0TEXI0001\0" + struct.pack("<7I", 7, 4, 4, 4, 4, 4, 0)
                atlas += b"TEXB0002\0" + struct.pack("<I", 2)
                for color in (0xF81F, 0x07FF):
                    atlas += struct.pack("<6IHHI", 1, 4, 4, 0, 8, 8, color, color, 0)
                atlas += b"TEXS0002\0" + struct.pack("<I", 2)
                for index in range(2):
                    atlas += struct.pack("<If6f", index, 0.6, 0, 0, 1, 0, 0, 1)
                entries["materials/flipbook.tex"] = atlas
            elif base_slot != "static-model":
                source.update(alpha=0.25, color="1 0 0")
            entries.update({"scene.json": json.dumps(scene).encode(),
                            "materials/blue.json": json.dumps(material).encode()})
        if media_sampler is not None:
            scene = json.loads(entries["scene.json"])
            source, reader, _ = scene["objects"]
            renamed = media_sampler == "renamed"
            slot = 3 if renamed else 1
            if renamed:
                source["id"] = 71
                reader["dependencies"] = [71]
                instance = reader["effects"][0]["passes"][0]
                instance["textures"] = [None] * slot + ["_rt_imageLayerComposite_71_a"]
                instance["usertextures"] = [None] * slot + [instance["usertextures"][-1]]
            annotation = {"material": "frontFace" if renamed else "texture", "combo": "HAS_ART"}
            if media_sampler == "normal":
                annotation["mode"] = "normal"
            elif media_sampler == "noise-default":
                annotation["default"] = "util/noise"
            sample = f"texSample2D(g_Texture{slot}, v_TexCoord)"
            output = "vec4(art.rgb, art.a)" if renamed else "art"
            entries["shaders/own_sample.frag"] = (
                f"uniform sampler2D g_Texture{slot}; // {json.dumps(annotation)}\n"
                f"varying vec2 v_TexCoord;\nvoid main() {{ vec4 art = {sample}; gl_FragColor = {output}; }}\n"
            ).encode()
            source_material = json.loads(entries["materials/blue.json"])
            source_material["passes"][0]["blending"] = "translucent"
            entries["materials/blue.json"] = json.dumps(source_material).encode()
            entries["materials/blue.png"] = png((0, 0, 255, 128))
            entries["scene.json"] = json.dumps(scene).encode()
        if inactive_direct:
            scene = json.loads(entries["scene.json"])
            effects = scene["objects"][1]["effects"]
            direct = copy.deepcopy(effects[0])
            direct["id"] = 219
            direct["passes"][0].pop("usertextures", None)
            effects.insert(0, direct)
            inactive = copy.deepcopy(direct)
            inactive.update(id=222, file="effects/own_invert/effect.json",
                            visible={"value": True, "user": {"name": "mode", "condition": "on"},
                                     "script": "export function update(value) { return value; }"})
            effects.append(inactive)
            # Layer-access scripts reserve effect targets before initial
            # visibility filtering, as in media-driven dependency consumers.
            scene["objects"][2]["visible"] = {"value": True, "script":
                "export function update(value) { thisScene.getLayer('Named source consumer').getEffect(2).visible = engine.runtime > 2; return true; }"}
            material = json.loads(entries["materials/own_sample.json"])
            material["passes"][0]["shader"] = "own_invert"
            entries.update({"scene.json": json.dumps(scene).encode(),
                "effects/own_invert/effect.json": json.dumps({"passes": [{"material": "materials/own_invert.json"}]}).encode(),
                "materials/own_invert.json": json.dumps(material).encode(),
                "shaders/own_invert.vert": entries["shaders/own_sample.vert"],
                "shaders/own_invert.frag": b"uniform sampler2D g_Texture1;\nvarying vec2 v_TexCoord;\nvoid main(){gl_FragColor=texSample2D(g_Texture1,v_TexCoord).bgra;}\n"})
        if forward_visible:
            scene = json.loads(entries["scene.json"])
            provider, early, scratch, overlap = scene["objects"]
            provider["visible"] = True
            # This unrelated graph overwrites shared working storage between
            # the early reader and the provider's authored main composite.
            scratch.update(origin="24 64 0", size="32 32")
            scratch["effects"] = [{"id": 330, "file": "effects/own_blue/effect.json", "visible": True}]
            late = copy.deepcopy(early)
            late.update(id=55, name="Late reader", origin="88 64 0", size="12 12")
            late["effects"][0]["id"] = 550
            late["effects"][0]["passes"][0]["id"] = 551
            scene["objects"] = [early, scratch, provider, late, overlap]
            entries["scene.json"] = json.dumps(scene).encode()
        with tempfile.TemporaryDirectory(prefix="mwx-hidden-provider-") as temp:
            root = Path(temp)
            content = root / "content"
            content.mkdir()
            (content / "project.json").write_text(json.dumps(project))
            (content / "scene.pkg").write_bytes(make_package(list(entries.items())))
            home = root / "home"
            home.mkdir()
            evidence = root / "evidence"
            env = os.environ.copy()
            env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), MWX_SCENE_DEBUG_SURFACE_COUNT="1")
            command = [str(self.app), "--mwx-debug-scene-root", str(content), "--mwx-debug-scene-duration", "6", "--mwx-debug-scene-evidence-dir", str(evidence), "--mwx-debug-scene-properties-json", json.dumps({"mode": launch})]
            if live is not None:
                command += ["--mwx-debug-scene-live-properties-json", json.dumps({"mode": live})]
            if base_slot == "sprite":
                command += ["--mwx-debug-scene-periodic-snapshot-interval", "0.5"]
            if media_sampler in ("regular", "renamed"):
                (content / "cover.png").write_bytes(png((255, 0, 0, 128)))
                command += ["--mwx-debug-scene-after-snapshot-delay", "2.5",
                    "--mwx-debug-scene-periodic-snapshot-interval", "1",
                    "--mwx-debug-scene-media-thumbnail-sequence-json",
                    json.dumps([{"path": "cover.png", "delay": 1.25}, {"clear": True, "delay": 3.75}])]
            result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=60)
            log = result.stdout + result.stderr
            captures = sorted(evidence.glob("*-window.png"))
            preview = "\n".join(path.read_text() for path in evidence.glob("*preview*.log"))
            measured = {}
            for capture in captures:
                width, height, rows = png_rgb_pixels(capture)
                center = list(rows[height // 2][width // 2 * 3:width // 2 * 3 + 3])
                order_x = round(width * 70 / 128)
                order_pixel = list(rows[height // 2][order_x * 3:order_x * 3 + 3])
                late_x = round(width * 88 / 128)
                late_pixel = list(rows[height // 2][late_x * 3:late_x * 3 + 3])
                provider_x = round(width * 24 / 128)
                provider_pixel = list(rows[height // 2][provider_x * 3:provider_x * 3 + 3])
                blue = green = 0
                blue_left = blue_center = 0
                for row in rows[::8]:
                    for x in range(0, len(row), 24):
                        r, g, b = row[x:x+3]
                        is_blue = b > 200 and r < 30 and g < 30
                        blue += is_blue
                        # Midpoint between provider right edge (36) and consumer left edge (52).
                        blue_left += is_blue and x // 3 < width * (44 / 128)
                        blue_center += is_blue and abs(x // 3 - width / 2) < width * 0.05
                        green += g > 200 and r < 30 and b < 30
                measured[capture.name] = {"size": [width, height], "center": center, "orderPixel": order_pixel, "latePixel": late_pixel, "providerPixel": provider_pixel, "blue": blue, "green": green, "blueLeft": blue_left, "blueCenter": blue_center}
            if destination := os.environ.get("MWX_SCENE_INTEGRATION_EVIDENCE"):
                saved = Path(destination) / self._testMethodName
                if media_sampler is not None:
                    saved /= media_sampler
                if base_slot is not None:
                    saved /= base_slot
                saved.mkdir(parents=True, exist_ok=True)
                shutil.copytree(content, saved / "content", dirs_exist_ok=True)
                if evidence.exists():
                    shutil.copytree(evidence, saved / "evidence", dirs_exist_ok=True)
                (saved / "app.log").write_text(log)
                (saved / "oracles.json").write_text(json.dumps(measured, indent=2))
                hashes = {key: hashlib.sha256(value).hexdigest() for key, value in entries.items()}
                hashes["project.json"] = hashlib.sha256((content / "project.json").read_bytes()).hexdigest()
                hashes["scene.pkg"] = hashlib.sha256((content / "scene.pkg").read_bytes()).hexdigest()
                (saved / "input-sha256.json").write_text(json.dumps(hashes, indent=2))
                (saved / "run.json").write_text(json.dumps({"command": command, "returncode": result.returncode, "app": str(self.app)}, indent=2))
            self.assertEqual(result.returncode, 0, log[-5000:])
            self.assertIn("gpuDrained=true", log)
            self.assertRegex(log, r"state=completed frame=[1-9]\d* surface=\d+ gpu=completed")
            self.assertGreaterEqual(len(measured), 2)
            if base_slot is not None:
                if base_slot not in ("solid", "shared-solid"):
                    self.assertTrue(all(value["green"] > 0 for value in measured.values()))
                self.assertIn("phase=named-target-capture layer=11 status=succeeded", log)
                colors = {tuple(value["center"]) for value in measured.values()}
                expected = {"material": {(255, 0, 0)}, "sprite": {(255, 0, 255), (0, 255, 255)},
                    "solid": {(64, 0, 0)}, "shared-solid": {(64, 0, 0)},
                    "static-model": {(0, 0, 255)}}
                self.assertEqual(colors, expected.get(base_slot, {(0, 0, 255)}))
                if base_slot == "material":
                    self.assertIn("source material encoded: layer=11 ", log)
                if base_slot in ("shared", "shared-solid"):
                    self.assertIn("phase=named-target-binding layer=22 status=succeeded", log)
                    self.assertTrue(all(value["latePixel"] == value["center"] for value in measured.values()))
                return log, preview, measured
            if media_sampler in ("regular", "renamed"):
                self.assertEqual(measured["scene-ready-window.png"]["center"], [0, 0, 128])
                self.assertEqual(measured["scene-after-window.png"]["center"], [128, 0, 0])
                restored = captures[-1].name
                reason = restored.removeprefix("scene-").removesuffix("-window.png")
                self.assertTrue(reason.startswith("series-"), restored)
                self.assertLess(log.index("phase=media-thumbnail-cleared"),
                                log.index(f"phase=snapshot reason={reason} "))
                self.assertEqual(measured[restored]["center"], [0, 0, 128])
                self.assertTrue(all(value["green"] > 0 for value in measured.values()))
                self.assertIn("phase=named-target-binding layer=22 status=succeeded", log)
                return
            if media_sampler in ("normal", "noise-default"):
                self.assertTrue(all(value["center"] == [255, 255, 255] and value["green"] > 0
                                    for value in measured.values()))
                self.assertNotIn("phase=named-target-binding layer=22 status=succeeded", log)
                return
            for name, value in measured.items():
                self.assertGreater(value["green"], 0, name)
                expected = [255, 255, 255] if shadow else [0, 0, 255] if consumer and not consumer_hidden else [0, 0, 0]
                if solid_mask:
                    expected = [0, 0, 128]
                if inactive_direct and name == "scene-after-window.png":
                    expected = [255, 0, 0]
                self.assertEqual(value["center"], expected, (name, value))
                if solid_graph:
                    self.assertEqual(value["orderPixel"], [255, 0, 0], (name, value))
            if consumer and not shadow and not consumer_hidden:
                phase = "named-graph-output-publication" if solid_graph else "named-target-capture"
                self.assertIn(f"phase={phase} layer=11 status=succeeded", log)
                self.assertIn("phase=named-target-binding layer=22 status=succeeded", log)
                if not solid_graph:
                    self.assertRegex(preview, r"prepared static base resources: entries=2 .*deferred=0 loaded=2 failed=0")
            if consumer_hidden:
                self.assertRegex(preview, r"prepared static base resources: entries=2 .*deferred=0 loaded=2 failed=0")
            if shadow:
                self.assertRegex(preview, r"prepared static base resources: entries=1 .*deferred=1 loaded=1 failed=0")
                self.assertNotIn("phase=named-target-capture layer=11 status=succeeded", log)
            for name, value in measured.items():
                shown = forward_visible or not solid_graph and conditional and (live if name == "scene-after-window.png" and live is not None else launch) == "on"
                if shown:
                    self.assertGreater(value["blueLeft"], 0, (name, value))
                else:
                    self.assertEqual(value["blueLeft"], 0, (name, value))
            if live is not None:
                self.assertIn("phase=live-property-update accepted=true surfacesBefore=1 surfacesAfter=1", log)
            return log, preview, measured

    def assert_solid_graph_execution(self, log, provider_visible=False):
        observations = []
        for line in log.splitlines():
            if "axis=graph-execution" in line:
                fields = dict(re.findall(r"(\w+)=([^\s]+)", line))
                if fields.get("layer") in {"11", "22"} and fields.get("gpuCompletion") == "completed":
                    observations.append(fields)
        self.assertTrue(observations, log[-5000:])
        identities = [(item["runtime"], item["frame"], item["layer"], item["effect"]) for item in observations]
        self.assertEqual(len(identities), len(set(identities)), "a graph executed twice in an observed cadence")
        observed_frames = {item["frame"] for item in observations}
        self.assertGreaterEqual(len(observed_frames), 2)
        for frame in observed_frames:
            pair = [item for item in observations if item["frame"] == frame]
            self.assertEqual([item["layer"] for item in pair], ["11", "22"], pair)
            for item in pair:
                self.assertEqual(item["materialNodes"], "1", item)
                self.assertEqual(item["rejectedNodes"], "0", item)
                self.assertEqual(item["outcome"], "succeeded", item)
            self.assertEqual(pair[0]["compositorConsumed"], "true" if provider_visible else "false", pair)
            if provider_visible:
                self.assertEqual(pair[0]["fullFramePairStorage"], "owned", pair)
            self.assertEqual(pair[1]["compositorConsumed"], "true", pair)
            self.assertEqual(pair[1]["dependencyProviders"], "11", pair)

    def test_hidden_solid_graph_supplies_ordinary_image_once_at_authored_order(self):
        log, _, _ = self.run_provider(solid_graph=True)
        self.assert_solid_graph_execution(log)

    def test_solid_graph_named_color_and_asset_mask_are_independently_bound(self):
        log, _, _ = self.run_provider(solid_graph=True, solid_mask=True)
        self.assert_solid_graph_execution(log)

    def test_forward_visible_graph_keeps_early_late_and_authored_pixels_after_shared_scratch(self):
        log, _, measured = self.run_provider(solid_graph=True, forward_visible=True)
        self.assert_solid_graph_execution(log, provider_visible=True)
        self.assertIn("phase=named-target-binding layer=55 status=succeeded", log)
        for name, pixels in measured.items():
            self.assertEqual(pixels["latePixel"], [0, 0, 255], (name, pixels))
            self.assertEqual(pixels["providerPixel"], [0, 0, 255], (name, pixels))
        late = [dict(re.findall(r"(\w+)=([^\s]+)", line)) for line in log.splitlines()
                if "axis=graph-execution" in line and " layer=55 " in line]
        self.assertGreaterEqual(len(late), 2)
        self.assertTrue(all(row["dependencyProviders"] == "11" and row["rejectedNodes"] == "0" for row in late))

    def test_inactive_direct_and_optional_siblings_hot_activate(self):
        self.run_provider(optional=True, inactive_direct=True, live="on")

    def test_constant_hidden_provider_remains_available(self):
        self.run_provider(conditional=False)

    def test_launch_hidden_conditional_provider_remains_available(self):
        self.run_provider()

    def test_base_slot_image_keeps_pixels_with_or_without_effect_consumer(self):
        for route in ("image", "shared"):
            with self.subTest(route=route):
                self.run_provider(base_slot=route)

    def test_base_slot_solid_keeps_pixels_with_effect_consumer(self):
        _, _, alone = self.run_provider(base_slot="solid")
        _, _, shared = self.run_provider(base_slot="shared-solid")
        self.assertEqual(alone["scene-after-window.png"]["center"],
                         shared["scene-after-window.png"]["center"])

    def test_base_slot_keeps_provider_shared_with_hidden_static_model(self):
        self.run_provider(base_slot="static-model")

    def test_base_slot_consumes_hidden_material_before_source_becomes_visible(self):
        self.run_provider(base_slot="material", live="on")

    def test_base_slot_consumes_each_frame_of_multi_image_tex(self):
        self.run_provider(base_slot="sprite")

    def test_hidden_unconsumed_image_stays_deferred(self):
        _, preview, _ = self.run_provider(consumer=False)
        self.assertRegex(preview, r"deferred=1\b")

    def test_live_show_keeps_consumer_and_reveals_source(self):
        self.run_provider(live="on")

    def test_live_hide_keeps_consumer_without_source_display(self):
        self.run_provider(launch="on", live="off")

    def test_hidden_consumer_source_is_conservatively_prepared(self):
        self.run_provider(consumer_hidden=True)

    def test_terminal_user_texture_does_not_prepare_named_source(self):
        self.run_provider(shadow=True)

    def test_optional_absent_provider_retains_named_fallback_source(self):
        self.run_provider(optional=True)

    def test_regular_sampler_switches_between_named_source_and_media_cover(self):
        for sampler in ("regular", "renamed", "normal", "noise-default"):
            with self.subTest(sampler=sampler):
                self.run_provider(media_sampler=sampler)

if __name__ == "__main__":
    unittest.main()
