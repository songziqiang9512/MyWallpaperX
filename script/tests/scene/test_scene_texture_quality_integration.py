"""Signed Scene checks for physical texture quality and exact consumers."""

import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

from PIL import Image

from script.tests.scene.test_scene_directional_shadow_integration import fixture_entries as shadow_fixture, quad
from script.tests.scene.test_scene_embedded_data_mip_resource import _png, _tex
from script.tests.scene.test_scene_image_terminal_placement_integration import VERTEX, material
from script.tests.scene.test_scene_mixed_provider_abi_integration import named_vector_entries
from script.tests.support.scene_pkg_fixture import make_package
from script.tests.support.scene_reflection_fixture import rgba_png
from script.web.web_debug_defaults import delete_debug_defaults_suite, make_debug_defaults_suite


def image_model(entries, name, rgb, sizes=((4096, 4), (2048, 2), (1024, 1)), *, alpha=255, invalid_levels=()):
    model = f"models/{name}.json"
    material = f"materials/{name}.json"
    texture = f"materials/{name}.tex"
    entries[model] = json.dumps({"material": material}).encode()
    entries[material] = json.dumps({"passes": [{"shader": "genericimage2", "textures": [texture],
        "blending": "translucent", "depthtest": "disabled", "depthwrite": "disabled",
        "cullmode": "nocull"}]}).encode()
    mips = [
        (width, height, _png(width, height, bytes((*rgb, alpha)) * (width * height),
                            invalid_filter=level in invalid_levels))
        for level, (width, height) in enumerate(sizes)
    ]
    entries[texture] = _tex(mips, mapped=sizes[0], physical=sizes[0])
    return model


def lz4_image_model(entries, name, sizes, *, corrupt_level, rgba=None, mapped=None, compress_base=True):
    model = image_model(entries, name, (0, 0, 0), sizes=((4, 4),))
    width, height = sizes[0]
    texture = bytearray(b"TEXV0005\0TEXI0001\0")
    texture.extend(struct.pack("<7I", 0 if rgba else 4, 0, width, height, *(mapped or (width, height)), 0))
    texture.extend(b"TEXB0002\0" + struct.pack("<2I", 1, len(sizes)))
    blocks = [bytes.fromhex("ffff00000000000000f8000000000000"),
              bytes.fromhex("ffff000000000000e007000000000000")]
    for level, (w, h) in enumerate(sizes):
        if rgba:
            data = rgba * (w * h)
        else:
            data = blocks[min(level, 1)] * (((w + 3) // 4) * ((h + 3) // 4))
        expected = len(data)
        if level == corrupt_level:
            # Raw RGBA still supplies a complete prefix before the length mismatch.
            data = data[:16] if rgba else b"\x01"
        if level == 0 and not compress_base:
            texture.extend(struct.pack("<5I", w, h, 0, expected, len(data)) + data)
            continue
        if len(data) < 15:
            payload = bytes([len(data) << 4]) + data
        else:
            extension, final = divmod(len(data) - 15, 255)
            payload = b"\xf0" + bytes([255]) * extension + bytes([final]) + data
        texture.extend(struct.pack("<5I", w, h, 1, expected, len(payload)) + payload)
    entries[f"materials/{name}.tex"] = bytes(texture)
    return model


class SceneTextureQualityIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        value = os.environ.get("MWX_SCENE_INTEGRATION_APP")
        if not value:
            raise unittest.SkipTest("requires a frozen signed Debug App")
        app = Path(value).resolve(strict=True)
        cls.exe = app / "Contents/MacOS/MyWallpaperX" if app.suffix == ".app" else app

    def run_sample(self, project, entries, *, mode="performance", resizes=None, reflections=None, window_scale=None):
        parent = os.environ.get("MWX_SCENE_INTEGRATION_EVIDENCE")
        if parent:
            Path(parent).mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="texture-quality-", dir=parent))
        if not parent:
            self.addCleanup(shutil.rmtree, work)
        content, home, evidence = (work / name for name in ("content", "home", "evidence"))
        for folder in (content, home, evidence):
            folder.mkdir()
        (content / "project.json").write_text(json.dumps(project))
        (content / "scene.pkg").write_bytes(make_package(list(entries.items())))
        environment = {key: val for key, val in os.environ.items()
            if not key.startswith(("MWX_SCENE_", "MYWALLPAPERX_SCENE_"))}
        environment.update(HOME=str(home), CFFIXED_USER_HOME=str(home), MWX_SCENE_DEBUG_SURFACE_COUNT="1")
        suite = make_debug_defaults_suite()
        quality = f"sceneTextureQuality = {mode};"
        if reflections is not None:
            quality += f" sceneReflectionQuality = {reflections};"
        command = [str(self.exe), "--mwx-debug-user-defaults-suite", suite,
            "--mwx-debug-scene-root", str(content), "--mwx-debug-scene-background",
            "--mwx-debug-scene-evidence-dir", str(evidence), "--mwx-debug-scene-duration", "10" if resizes else "7",
            "--mwx-debug-scene-after-snapshot-delay", "8" if resizes else "4",
            "-mwx.playback.quality", f"{{ {quality} }}"]
        if resizes or window_scale is not None:
            environment["MWX_SCENE_DEBUG_INITIAL_WINDOW_SCALE"] = str(window_scale or 0.20)
        if resizes:
            command += ["--mwx-debug-scene-start-paused", "--mwx-debug-scene-resize-sequence", resizes]
        try:
            completed = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=50)
        finally:
            delete_debug_defaults_suite(suite, environment)
        log = completed.stdout + completed.stderr
        (work / "app.log").write_text(log)
        self.assertEqual(completed.returncode, 0, log[-4000:])
        self.assertIn(f"textureQuality={mode}", log)
        self.assertIn("gpuDrained=true", log)
        marker = "MWX SCENE COMPOSITION OBSERVATION: "
        frames = [json.loads(line.split(marker, 1)[1]) for line in log.splitlines() if marker in line]
        self.assertTrue(frames)
        self.assertEqual(sum(frame["truncatedRows"] for frame in frames), 0)
        rows = [row for frame in frames if frame["gpuStatus"] == "completed" for row in frame["rows"]]
        return rows, evidence / "scene-after-window.png", log

    def test_sprite_quality_reduces_only_admitted_color_sources(self):
        project = {"type": "scene", "file": "scene.json"}
        entries = {}
        color = (230, 28, 22)
        sizes = ((2560, 512), (1280, 256))
        objects = [
            {"id": 20, "image": "models/util/composelayer.json", "copybackground": False,
             "origin": "128 50 0", "size": "48 48"},
            {"id": 40, "name": "Renamed local rig", "origin": "50 45 0",
             "scale": "28 -1 0.9", "angles": "0 0 31"},
            {"id": 41, "name": "Renamed world rig", "origin": "205 45 0",
             "scale": "28 -1 0.9", "angles": "0 0 -31"},
            {"id": 42, "name": "Aspect rig", "origin": "205 120 0"},
        ]
        entries["models/util/composelayer.json"] = json.dumps({"width": 48, "height": 48}).encode()
        for index, name, origin, levels, parent in (
            (10, "paint", "128 128 0", sizes, None),
            (11, "renamed-paint", "128 200 0", sizes, None),
            (12, "renamed-paint", "175 150 0", sizes, None),
            (13, "large-instance", "180 172 0", sizes, None),
            (14, "local-rig-color", "0 0 0", sizes, 40),
            (15, "world-rig-color", "0 0 0", sizes, 41),
            (17, "extreme-aspect", "0 0 0", ((2048, 16), (1024, 8)), 42),
            (18, "mixed-rig-color", "65 160 0", sizes, None),
            (19, "mixed-rig-color", "0 0 0", sizes, 41),
            (21, "paint", "0 0 0", sizes, 20),
            (22, "padded-sprite", "0 20 0", ((2048, 256), (1024, 128)), 42),
            (23, "oversized-aspect", "0 40 0", ((2048, 16), (1024, 8)), 42),
            (30, "single", "180 200 0", sizes[:1], None),
        ):
            texture = f"materials/{name}.tex"
            texture_material = f"materials/{name}.json"
            path = f"particles/{index}.json"
            if texture not in entries:
                if index in (22, 23):
                    mapped = (1536, 256) if index == 22 else (512, 16)
                    lz4_image_model(entries, name, levels, corrupt_level=None, mapped=mapped)
                else:
                    image_model(entries, name, color, sizes=levels)
                material_data = json.loads(entries[texture_material])
                material_data["passes"][0]["shader"] = "genericparticle"
                entries[texture_material] = json.dumps(material_data).encode()
            entries[path] = json.dumps({
                "material": texture_material, "maxcount": 1, "starttime": .1, "flags": int(index in (15, 19)),
                "emitter": [{"name": "sphererandom", "rate": 0, "instantaneous": 1,
                             "distancemin": 0, "distancemax": 0}],
                "initializer": [{"name": "lifetimerandom", "min": 30, "max": 30},
                                {"name": "sizerandom", "min": 8, "max": 8}],
                "renderer": [{"name": "sprite"}],
                "operator": {
                    11: [{"name": "oscillatesize", "scalemin": .8, "scalemax": 1.2}],
                    12: [{"name": "turbulence", "speedmin": 4, "speedmax": 8}, {"name": "movement"},
                         {"name": "sizechange", "startvalue": 0.5, "endvalue": 80, "starttime": 2, "endtime": 3}],
                    13: [{"name": "sizechange", "startvalue": 1, "endvalue": 1}] * 2,
                }.get(index, []),
            }).encode()
            layer = {"id": index, "particle": path, "origin": origin}
            if index == 13:
                layer["instanceoverride"] = {"size": 3}
            if parent is not None:
                layer["parent"] = parent
            objects.append(layer)
        entries["scene.json"] = json.dumps({"version": 3, "objects": objects,
            "general": {"orthogonalprojection": {"width": 256, "height": 256}}}).encode()

        for mode, root_width, independent_width in (
            ("performance", 1280, 1280), ("quality", 2560, 2560), ("auto", 2560, 1280),
        ):
            with self.subTest(mode=mode):
                rows, picture, _ = self.run_sample(project, entries, mode=mode)
                draws = {row["layerID"]: row["source"] for row in rows
                         if row["kind"] == "particle" and row["outcome"] == "draw-encoded" and row["slot"] == 0}
                self.assertEqual({layer: source["width"] for layer, source in draws.items()},
                                 {10: root_width, 11: independent_width, 12: independent_width,
                                  13: 1280 if mode == "performance" else 2560, 14: 2560,
                                  15: 2560 if mode == "quality" else 1280, 17: 2048,
                                  18: 2560 if mode == "quality" else 1280,
                                  19: 1280 if mode == "auto" else 2560, 21: 2560,
                                  22: 2048 if mode == "quality" else 1024, 23: 2048, 30: 2560})
                self.assertEqual(draws[11]["textureToken"], draws[12]["textureToken"])
                self.assertEqual(draws[18]["textureToken"] == draws[19]["textureToken"], mode != "performance")
                self.assertEqual(draws[10]["textureToken"] == draws[21]["textureToken"], mode != "performance")
                self.assertTrue(all(source["uv"] == [1, 1] for source in draws.values()))
                with Image.open(picture) as image:
                    red, green, blue = image.convert("RGB").getpixel((image.width // 2, image.height // 2))
                self.assertGreater(red, 170, (red, green, blue))
                self.assertLess(max(green, blue), 75, (red, green, blue))

    def test_sprite_automatic_mip_handles_script_size_and_retirement(self):
        project = {"type": "scene", "file": "scene.json"}
        entries = {}
        sprite_material = "materials/authored-sprite.json"
        entries["particles/root.json"] = json.dumps({
            "material": sprite_material, "maxcount": 4, "starttime": .1,
            "emitter": [{"name": "sphererandom", "rate": 0, "instantaneous": 1,
                         "distancemin": 0, "distancemax": 0}],
            "initializer": [{"name": "lifetimerandom", "min": 30, "max": 30},
                            {"name": "sizerandom", "min": 8, "max": 8}],
            "renderer": [{"name": "sprite"}],
            "operator": [{"name": "sizechange", "startvalue": 1, "endvalue": 1}],
        }).encode()
        peer = image_model(entries, "keeper", (22, 180, 60), sizes=((64, 64),))
        parent_scale = "thisScene.getLayer('Rig').scale=new Vec3(3,2,1);sprite.emitParticles(1);"
        sprite_size = "sprite.instance.size=3;sprite.emitParticles(1);"
        ordinary_mips = ((1024, 1024), (512, 512))
        oversized_mips = ((2560, 640), (1280, 320), (640, 160))
        for action, parented, startup, levels, first_width, last_width, mode in (
            (sprite_size, False, False, ordinary_mips, 512, 1024, "auto"),
            (sprite_size, False, False, ordinary_mips, 512, 1024, "performance"),
            (sprite_size, False, False, oversized_mips, 1280, 1280, "performance"),
            (parent_scale, True, False, ordinary_mips, 512, 1024, "auto"),
            (parent_scale, True, False, ordinary_mips, 512, 1024, "performance"),
            ("thisScene.getLayer('Rig').angles=new Vec3(0,0,17);", True, True, ordinary_mips, 1024, 1024, "auto"),
            ("thisScene.setCameraTransforms({zoom:1.05});thisScene.destroyLayer('Sprite');",
             False, False, ordinary_mips, 512, None, "auto"),
        ):
            with self.subTest(action=action, mode=mode, levels=levels):
                image_model(entries, "authored-sprite", (230, 28, 22), sizes=levels)
                material_data = json.loads(entries[sprite_material])
                material_data["passes"][0]["shader"] = "genericparticle"
                entries[sprite_material] = json.dumps(material_data).encode()
                sprite = {"id": 10, "name": "Sprite", "particle": "particles/root.json", "origin": "128 128 0"}
                ancestry = [{"id": 12, "name": "Rig", "origin": "128 128 0"}] if parented else []
                if parented:
                    sprite.update(parent=12, origin="0 0 0")
                script = (f"export function init(v){{{action}return v;}}" if startup else
                    "let done=false;export function update(v){if(!done&&engine.runtime>=2){done=true;"
                    "let sprite=thisScene.getLayer('Sprite');" + action + "}return v;}")
                origin = {"value": "20 20 0", "script": script}
                entries["scene.json"] = json.dumps({
                    "version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256}},
                    "objects": [*ancestry, sprite, {"id": 11, "image": peer, "origin": origin, "size": "8 8"}],
                }).encode()
                rows, picture, log = self.run_sample(project, entries, mode=mode)
                self.assertNotIn("failure=exception", log)
                particles = [row for row in rows if row["kind"] == "particle" and row.get("layerID") == 10
                             and row.get("slot") == 0 and row["outcome"] == "draw-encoded"]
                widths = [row["source"]["width"] for row in particles]
                self.assertEqual(widths[0], first_width)
                if levels == oversized_mips:
                    self.assertNotIn("phase=automatic-script-mip requested=1", log)
                    self.assertEqual(set(widths), {first_width})
                    self.assertEqual(len({row["source"]["textureToken"] for row in particles}), 1)
                else:
                    self.assertIn("phase=automatic-script-mip requested=1", log)
                with Image.open(picture) as image:
                    pixel = image.convert("RGB").getpixel((image.width // 2, image.height // 2))
                if last_width:
                    self.assertEqual(widths[-1], last_width)
                    self.assertEqual(int(particles[-1]["details"]["instanceCount"]), 1 if startup else 2)
                    self.assertGreater(pixel[0] - pixel[1], 120, pixel)
                else:
                    self.assertEqual(set(widths), {512})
                    self.assertLess(pixel[0] - pixel[1], 40, pixel)

    def test_native_bc_only_decodes_mips_the_quality_setting_consumes(self):
        self.assert_lz4_mip_consumption(rgba=None)

    def test_raw_rgba_only_decodes_mips_the_quality_setting_consumes(self):
        self.assert_lz4_mip_consumption(rgba=bytes((15, 230, 35, 255)))

    def assert_lz4_mip_consumption(self, *, rgba):
        project = {"title": "Owned LZ4 mip consumption", "type": "scene", "file": "scene.json"}
        entries = {}
        objects = []
        sizes = ((4096, 16), (2048, 8), (1024, 4))
        exact = {"id": 204, "parent": 200, "origin": "100 100 0", "size": "12 160"}
        exact_healthy = {"id": 205, "parent": 200, "origin": "200 100 0", "size": "12 160"}
        group = {"id": 200, "shape": "quad", "size": "1 1", "origin": "0 0 0"}
        for layer, name, corrupt, x in (
            (201, "unused-corrupt-level", 0, 50),
            (202, "consumed-corrupt-level", 1, 150),
            (203, "renamed-healthy", None, 250),
        ):
            model = lz4_image_model(entries, name, sizes, corrupt_level=corrupt, rgba=rgba)
            if layer == 201:
                exact["image"] = model
            if layer == 203:
                exact_healthy["image"] = model
            objects.append({"id": layer, "image": model, "origin": f"{x} 100 0", "size": "80 160"})
        for mode, early_exact, expected in (
            ("performance", True, {201: 2048, 203: 2048, 205: 4096}),
            ("performance", False, {201: 2048, 203: 2048, 205: 4096}),
            ("quality", True, {203: 4096, 205: 4096}),
        ):
            scene = {"version": 3,
                "general": {"orthogonalprojection": {"width": 300, "height": 200}, "parallax": False},
                "objects": [group, exact, exact_healthy, *objects] if early_exact else [*objects, group, exact, exact_healthy]}
            entries["scene.json"] = json.dumps(scene).encode()
            with self.subTest(mode=mode, exactFirst=early_exact):
                rows, rendered, _ = self.run_sample(project, entries, mode=mode)
                draws = {row["layerID"]: row["source"]["width"] for row in rows
                         if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                         and row.get("layerID") in {201, 202, 203, 204, 205}}
                self.assertEqual(draws, expected)
                with Image.open(rendered) as image:
                    rgb = image.convert("RGB")
                    left, middle, right = [rgb.getpixel((rgb.width * numerator // 6, rgb.height // 2))
                                           for numerator in (1, 3, 5)]
                    self.assertGreater(right[1], 180)
                    self.assertLess(max(right[0], right[2]), 50)
                    self.assertEqual(max(middle), min(middle))
                    self.assertEqual(left, right if 201 in expected else middle)
                    self.assertEqual(rgb.getpixel((rgb.width // 3, rgb.height // 2)), middle)
                    self.assertEqual(rgb.getpixel((rgb.width * 2 // 3, rgb.height // 2)), right)

    def test_performance_projected_raw_rgba_skips_unconsumed_base(self):
        project = {"type": "scene", "file": "scene.json"}
        entries = {}
        mips = ((1024, 1024), (512, 512))
        rgba = bytes((15, 230, 35, 255))
        damaged = lz4_image_model(entries, "valid-tail-unreadable-base", mips, corrupt_level=0, rgba=rgba)
        healthy = lz4_image_model(entries, "readable-base", mips, corrupt_level=None, rgba=rgba)
        wide = lz4_image_model(entries, "wide-uses-base", mips, corrupt_level=None, rgba=rgba)
        entries["scene.json"] = json.dumps({
            "version": 3, "general": {"orthogonalprojection": {"width": 4096, "height": 2656}, "parallax": False},
            "objects": [
                {"id": 10, "image": damaged, "origin": "2048 1328 0", "size": "250 230"},
                {"id": 20, "image": healthy, "origin": "3100 1328 0", "size": "250 230"},
                {"id": 30, "image": wide, "origin": "2048 400 0", "size": "4096 100"},
            ],
        }).encode()

        for mode, expected in (("performance", {10: 512, 20: 512, 30: 1024}), ("quality", {20: 1024, 30: 1024})):
            with self.subTest(mode=mode):
                rows, picture, _ = self.run_sample(project, entries, mode=mode)
                committed = {row["layerID"]: row["source"]["width"] for row in rows
                             if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                             and row.get("layerID") in {10, 20, 30}}
                self.assertEqual(committed, expected)
                with Image.open(picture) as image:
                    pixel = image.convert("RGB").getpixel((image.width // 2, image.height // 2))
                if mode == "performance":
                    self.assertGreater(pixel[1] - max(pixel[0], pixel[2]), 120, pixel)
                else:
                    self.assertEqual(max(pixel), min(pixel))

    def test_model_mip_keeps_shared_shadow_and_tint_inputs_at_l0(self):
        scene, entries = shadow_fixture()
        project = {"type": "scene", "file": "scene.json", "title": "Owned model texture quality"}
        sizes = ((2048, 128), (1024, 64))
        colors = ((220, 40, 8, 0), (15, 180, 40, 255))
        mips = [(w, h, _png(w, h, bytes(rgba) * (w * h)))
                for (w, h), rgba in zip(sizes, colors)]

        def texture(name):
            entries[f"materials/{name}.tex"] = _tex(mips, mapped=sizes[0], physical=sizes[0])

        texture("shared")
        texture("color")
        texture("tint")
        caster = json.loads(entries["materials/caster.json"])
        caster["passes"][0]["textures"] = ["materials/shared.tex"]
        entries["materials/caster.json"] = json.dumps(caster).encode()
        for layer_id, x, name, asset, tint in (
            (17, 30, "alias", "shared", 0),
            (18, 55, "renamed", "color", 0),
            (19, 118, "tint", "tint", 1),
        ):
            model = f"models/{name}.mdl"
            material = f"materials/{name}.json"
            entries[model] = quad(x, x + 12, 56, 70, 40, material)
            entries[material] = json.dumps({"passes": [{
                "shader": "genericimage", "textures": [asset],
                "combos": {"LIGHTING": 0, "TINTMASKALPHA": tint}, "blending": "normal",
                "cullmode": "nocull", "depthtest": "enabled", "depthwrite": "enabled",
            }]}).encode()
            scene["objects"].append({"id": layer_id, "model": model, "origin": "0 96 0",
                                     "perspective": False, "castshadow": False, "scale": "1 -1 1"})
        entries["scene.json"] = json.dumps(scene).encode()

        for mode, width in (("quality", 2048), ("performance", 1024)):
            rows, rendered, log = self.run_sample(project, entries, mode=mode)
            models = {row["layerID"]: row["source"] for row in rows
                      if row["kind"] == "model" and row["outcome"] == "draw-encoded"}
            self.assertRegex(log, r"shadow phase=completed epoch=\d+ light=3 generation=\d+ status=4")
            with Image.open(rendered) as image:
                colors = {color: count for count, color in image.convert("RGB").getcolors(maxcolors=256)}
            expected = (15, 180, 40) if mode == "performance" else (220, 40, 8)
            self.assertGreater(colors.get(expected, 0), 1_000)
            self.assertEqual(models[18]["width"], width)
            for identity in (2, 17, 19):
                self.assertEqual(models[identity]["width"], 2048)
            self.assertEqual(models[2]["textureToken"], models[17]["textureToken"])

    def test_automatic_mip_uses_each_sufficient_level_and_releases_retired_textures(self):
        project = {"title": "Owned automatic texture resize", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = tuple((4096 >> level, 2048 >> level) for level in range(5))
        red = image_model(entries, "scalable-red", (230, 25, 15), sizes=sizes)
        blue = image_model(entries, "partial-blue-tail", (15, 50, 225), sizes=sizes, invalid_levels=(0, 1))
        green = lz4_image_model(entries, "partial-native-bc", ((4096, 512), (2048, 256), (1024, 128)),
                                corrupt_level=0)
        entries["scene.json"] = json.dumps({"version": 3,
            "general": {"orthogonalprojection": {"width": 4096, "height": 2048}, "parallax": False},
            "objects": [
                {"id": 119, "image": red, "origin": "2048 1024 0", "size": "4096 2048"},
                {"id": 120, "image": red, "origin": "3400 660 0", "size": "500 300"},
                {"id": 121, "image": blue, "origin": "-400 1024 0", "size": "4096 2048"},
                {"id": 122, "image": green, "origin": "2048 1700 0", "size": "4096 512"},
            ],
        }).encode()
        rows, image_path, log = self.run_sample(
            project, entries, mode="auto", resizes="1.3:.45,3.8:.20,5.2:1"
        )
        sources_by_layer = {layer: [] for layer in (119, 120, 121, 122)}
        for row in rows:
            if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded" and row.get("layerID") in sources_by_layer:
                source = row["source"]
                sources_by_layer[row["layerID"]].append((source["width"], source["height"], source["textureToken"]))
        sources = sources_by_layer[119]
        observed = list(dict.fromkeys(sources))
        self.assertEqual(sources_by_layer[120], sources)
        self.assertEqual(len(sources_by_layer[121]), len(sources))
        self.assertEqual({entry[:2] for entry in sources_by_layer[121]}, {(1024, 512)})
        self.assertEqual(len(set(sources_by_layer[121])), 1)
        observed_bc = list(dict.fromkeys(sources_by_layer[122]))
        self.assertEqual([entry[:2] for entry in observed_bc], [(1024, 128), (2048, 256)])
        self.assertEqual(sources_by_layer[122][-1], observed_bc[-1])
        self.assertEqual([entry[:2] for entry in observed], [(1024, 512), (2048, 1024), (4096, 2048)])
        for previous, current in zip(observed, observed[1:]):
            self.assertNotEqual(previous[2], current[2])
        mip_order = {entry: index for index, entry in enumerate(observed)}
        binds = [mip_order[source] for source in sources]
        self.assertEqual(binds, sorted(binds))
        self.assertEqual(binds[-1], 2)
        for index, scale in enumerate(("0.4500", "0.2000", "1.0000")):
            self.assertIn(f"phase=surface-resize index={index} scale={scale} accepted=true", log)
        for width, height, _ in observed[:-1]:
            self.assertRegex(
                log, rf"phase=automatic-mip-retirement layer=119 size={width}x{height} bytes=[1-9]\d* released=true"
            )
        with Image.open(image_path) as image:
            pixels = image.convert("RGB")
            self.assertEqual(pixels.getpixel((image.width // 2, image.height // 2)), (230, 25, 15))
            self.assertEqual(pixels.getpixel((image.width // 20, image.height // 2)), (15, 50, 225))

    def test_local_color_quality_keeps_unrelated_computed_model_creation(self):
        project = {"title": "Local color and computed model quality", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = ((4096, 1152), (2048, 576))
        foreground = image_model(entries, "author-color", (85, 15, 30), sizes=sizes)
        background = image_model(entries, "background", (30, 65, 85), sizes=((64, 64),))
        effect_path = "effects/local_color/effect.json"
        material_path = "materials/local_color.json"
        entries.update({
            effect_path: json.dumps({
                "passes": [
                    {"material": material_path, "target": "_rt_color", "bind": [{"name": "previous", "index": 0}]},
                    {"material": material_path, "bind": [{"name": "_rt_color", "index": 0}]},
                ],
                "fbos": [{"name": "_rt_color", "scale": 1, "format": "rgba8888"}],
            }).encode(),
            material_path: material("local_color", None),
            "shaders/local_color.vert": VERTEX.encode(),
            "shaders/local_color.frag": b"""uniform sampler2D g_Texture0;
varying vec2 v_UV;
void main() { gl_FragColor = texSample2D(g_Texture0, v_UV); }
""",
        })
        effect = [{"id": 31, "file": effect_path, "visible": True}]
        constructor = """
            let created = false;
            export function update(value) {
                if (!created) {
                    created = true;
                    const path = 'models/' + ['back', 'ground'].join('') + '.json';
                    thisScene.createLayer({image: path, origin: '350 576 0'});
                }
                return value;
            }
        """
        layers = [
            {"id": 10, "image": background, "size": "4096 1152",
             "origin": {"value": "2048 576 0", "script": constructor}},
            {"id": 11, "image": foreground, "origin": "2048 576 0", "size": "512 256",
                "colorBlendMode": 31, "effects": effect},
        ]
        controls = [
            {"id": 12, "image": foreground, "origin": "2650 576 0", "size": "512 256",
                "colorBlendMode": 31},
            {"id": 13, "image": foreground, "origin": "1450 576 0", "size": "512 256",
                "colorBlendMode": 8, "effects": effect},
        ]
        for mode, blend, expected in (("performance", 31, sizes[1]), ("auto", 31, sizes[0]), ("auto", 0, sizes[1])):
            with self.subTest(mode=mode, blend=blend):
                layers[1]["colorBlendMode"] = blend
                entries["scene.json"] = json.dumps({"version": 3,
                    "general": {"orthogonalprojection": {"width": 4096, "height": 1152}, "parallax": False},
                    "objects": layers + (controls if mode == "performance" else []),
                }).encode()
                rows, image_path, _ = self.run_sample(
                    project, entries, mode=mode, window_scale=0.25 if blend == 0 else None)
                captures = [r for r in rows if r["kind"] == "sourceCapture" and r["outcome"] == "encoded"]
                sources = {(r["source"]["width"], r["source"]["height"]) for r in captures if r.get("layerID") == 11}
                self.assertEqual(sources, {expected})
                self.assertEqual({(r["target"]["width"], r["target"]["height"])
                    for r in captures if r.get("layerID") == 11}, {(512, 256)})
                phase = {(r["kind"], r["outcome"]) for r in rows if r.get("layerID") == 11}
                self.assertEqual(("color-blend-background", "draw-encoded") in phase, blend == 31)
                self.assertIn(("tail-consume", "terminal-consumed"), phase)
                aliases = {r["source"]["textureToken"] for r in rows if r.get("layerID", 0) < 0
                    and r["kind"] == "source-selection" and r.get("source", {}).get("logical") == background}
                self.assertTrue(any(r["kind"] == "ordinary" and r["outcome"] == "draw-encoded"
                    and r.get("layerID", 0) < 0 and r["source"]["textureToken"] in aliases for r in rows))
                if mode == "performance":
                    self.assertEqual({(r["source"]["width"], r["source"]["height"])
                        for r in captures if r.get("layerID") == 13}, {sizes[0]})
                    self.assertTrue(any(r["kind"] == "sourceCapture" and r["outcome"] == "draw-encoded"
                        and r.get("layerID") == 12 and (r["source"]["width"], r["source"]["height"]) == sizes[0]
                        for r in rows))
                with Image.open(image_path) as image:
                    rgb = image.convert("RGB")
                    self.assertEqual(rgb.getpixel((image.width // 2, image.height // 2)),
                                     (115, 80, 115) if blend == 31 else (85, 15, 30))

    def test_material_definition_keeps_named_source_at_full_resolution(self):
        project, entries = named_vector_entries("both", forward_nested=True)
        scene = json.loads(entries["scene.json"])
        provider = next(layer for layer in scene["objects"] if layer["id"] == 13)
        sizes = ((2560, 256), (1280, 128))
        provider["image"] = image_model(entries, "definition-witness", (192, 32, 16), sizes=sizes)
        provider["visible"] = True
        self.assertFalse(provider.get("dependencies"))
        separate = image_model(entries, "independent-named-parent-child", (21, 195, 133), sizes=sizes)
        child = {"id": 900, "parent": 13, "size": "12 2", "origin": "10 8 0"}
        original_root = {"id": 901, "image": provider["image"], "size": "12 2", "origin": "86 104 0"}
        scene["objects"].extend((child, original_root))
        for mode, source, expected_child, expected_root in (
                ("auto", separate, sizes[1], sizes[0]), ("auto", provider["image"], sizes[0], sizes[0]),
                ("performance", separate, sizes[1], sizes[1]),
                ("performance", provider["image"], sizes[0], sizes[1])):
            with self.subTest(mode=mode, source=source):
                child["image"] = source
                entries["scene.json"] = json.dumps(scene).encode()
                rows, _, log = self.run_sample(project, entries, mode=mode)
                self.assertIn("phase=named-target-capture layer=13 status=succeeded", log)
                for layer, expected in ((13, sizes[0]), (900, expected_child), (901, expected_root)):
                    dimensions = {(row["source"]["width"], row["source"]["height"]) for row in rows
                        if row.get("layerID") == layer and row.get("source")
                        and row["source"].get("purpose") == "straightAlbedo"}
                    self.assertIn(expected, dimensions, (layer, dimensions))

    def test_author_mip_requires_an_admitted_texture_property_and_source(self):
        project = {"title": "Replaceable authored color", "type": "scene", "file": "scene.json",
                   "general": {"properties": {"authorImage": {
                       "type": "scenetexture", "text": "Replacement", "value": ""}}}}
        entries = {}
        sizes = ((4096, 256), (2048, 128))
        objects = []
        for ident, name, key, position in (
            (54, "declared", "authorImage", "128 128 0"),
            (56, "unowned", "unknownImage", "64 128 0"),
            (58, "shared", "authorImage", "192 128 0"),
        ):
            model = image_model(entries, name, (220, 25, 15), sizes)
            material_path = f"materials/{name}.json"
            content = json.loads(entries[material_path])
            content["passes"][0]["usertextures"] = [key]
            entries[material_path] = json.dumps(content).encode()
            objects.append({"id": ident, "image": model, "origin": position, "size": "34 8"})
        exact_material = json.loads(entries["materials/shared.json"])
        exact_material["passes"][0].pop("usertextures")
        entries["materials/exact.json"] = json.dumps(exact_material).encode()
        entries["models/exact.json"] = b'{"material":"materials/exact.json"}'
        alias_material = json.loads(entries["materials/unowned.json"])
        alias_material["passes"][0]["usertextures"] = ["authorImage"]
        entries["materials/alias.json"] = json.dumps(alias_material).encode()
        entries["models/alias.json"] = b'{"material":"materials/alias.json"}'
        objects.extend([
            {"id": 57, "image": "models/alias.json", "origin": "64 96 0", "size": "34 8"},
            {"id": 59, "image": "models/exact.json", "origin": "192 96 0", "size": "34 8"},
            {"id": 60, "image": "models/unowned.json", "visible": False, "dependencies": [59]},
        ])
        entries["scene.json"] = json.dumps({"version": 3,
            "general": {"orthogonalprojection": {"width": 256, "height": 256}}, "objects": objects}).encode()
        for mode, width, alias_width in (("quality", 4096, 4096),
                                         ("performance", 2048, 2048), ("auto", 2048, 4096)):
            with self.subTest(mode=mode):
                rows, picture, _ = self.run_sample(project, entries, mode=mode)
                draws = {(row["layerID"], row["source"]["width"]) for row in rows
                         if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                         and row.get("layerID") in (54, 56, 57, 58, 59)}
                self.assertEqual(draws, {(54, width), (56, 4096), (57, alias_width), (58, 4096), (59, 4096)})
                with Image.open(picture) as rendered:
                    pixel = rendered.convert("RGB").getpixel((rendered.width // 2, rendered.height // 2))
                    self.assertEqual(pixel, (220, 25, 15))

    def test_auto_mip_uses_direct_color_only_when_the_prepared_surface_is_inactive(self):
        project = {"title": "Auto color mip with reflected material", "type": "scene", "file": "scene.json"}
        entries = {"materials/normal.png": rgba_png((128, 128, 255))}
        sizes = ((2048, 256), (1024, 128))
        reflection = image_model(entries, "reflected-color", (225, 45, 25), sizes)
        lit = image_model(entries, "lit-color", (25, 200, 60), sizes)
        ordinary = image_model(entries, "plain-use", (1, 1, 1), sizes=((4, 4),))
        for file, combos in (("reflected-color", {"REFLECTION": 1}), ("lit-color", {"LIGHTING": 1})):
            path = f"materials/{file}.json"
            material = json.loads(entries[path])
            material["passes"][0]["combos"] = combos
            material["passes"][0]["textures"].append("materials/normal.png")
            entries[path] = json.dumps(material).encode()
        ordinary_path = "materials/plain-use.json"
        shared = json.loads(entries[ordinary_path])
        shared["passes"][0]["textures"] = ["materials/lit-color.tex"]
        entries[ordinary_path] = json.dumps(shared).encode()
        scene = {"version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256},
                                         "ambientcolor": "1 1 1"}, "objects": [
            {"id": 19, "image": reflection, "origin": "128 128 0", "size": "38 8"},
            {"id": 36, "image": lit, "origin": "64 128 0", "size": "38 8"},
            {"id": 41, "image": ordinary, "origin": "192 128 0", "size": "38 8"},
        ]}
        entries["scene.json"] = json.dumps(scene).encode()
        for reflections, expected in (("disabled", (19, "ordinary", 1024, 128)),
                                      ("enabled", (19, "sourceCapture", 2048, 256))):
            with self.subTest(reflections=reflections):
                rows, picture, log = self.run_sample(project, entries, mode="auto", reflections=reflections)
                self.assertIn(f"reflectionQuality={reflections}", log)
                drawn = {(row["layerID"], row["kind"], row["source"]["width"], row["source"]["height"])
                         for row in rows if row["outcome"] == "draw-encoded"
                         and row["kind"] in {"ordinary", "sourceCapture"}
                         and row.get("source", {}).get("pixelFormat") == 70
                         and row.get("layerID") in (19, 36, 41)}
                self.assertEqual(drawn, {expected, (36, "sourceCapture", 2048, 256), (41, "ordinary", 2048, 256)})
                if reflections == "disabled":
                    with Image.open(picture) as captured:
                        self.assertEqual(captured.convert("RGB").getpixel(
                            (captured.width // 2, captured.height // 2)), (225, 45, 25))

    def test_automatic_mip_draws_ordinary_root_and_respects_child_source_use(self):
        project = {"title": "Ordinary root texture quality", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = ((2560, 256), (1280, 128))
        root = image_model(entries, "painted-root", (233, 20, 17), sizes=sizes)
        child = image_model(entries, "separate-child", (18, 229, 39), sizes=sizes)
        shared = image_model(entries, "shared-two-draw-source", (24, 40, 227), sizes=sizes)
        captured = image_model(entries, "captured-child", (185, 40, 120), sizes=sizes)
        ambiguous = image_model(entries, "mixed-version-spellings", (65, 46, 190), sizes=sizes)
        small = image_model(entries, "under-cap", (215, 180, 36), sizes=((2048, 256), (1024, 128)))
        detailed = image_model(entries, "under-cap-magnified", (92, 165, 178), sizes=((2048, 256), (1024, 128)))
        padded = lz4_image_model(entries, "under-cap-mapping-only", ((4096, 256), (2048, 128)),
                                 corrupt_level=None, rgba=bytes((63, 116, 144, 255)), mapped=(2048, 256))
        native_sizes = ((1536, 512), (768, 256))
        native = lz4_image_model(entries, "renamed-native-color", native_sizes, corrupt_level=None, mapped=(1500, 500))
        native_detail = lz4_image_model(entries, "native-needs-full-height", native_sizes, corrupt_level=None)
        native_full = lz4_image_model(entries, "uncompressed-native-base", native_sizes,
                                      corrupt_level=None, compress_base=False)
        native_wide = lz4_image_model(entries, "hidden-physical-width", ((2560, 512), (1280, 256)),
                                      corrupt_level=None, mapped=(2048, 512))
        for name, combos in (("painted-root", {"version": 2}),
                             ("shared-two-draw-source", {"VERSION": 2}),
                             ("mixed-version-spellings", {"version": 2, "VERSION": 2})):
            path = f"materials/{name}.json"
            definition = json.loads(entries[path])
            definition["passes"][0]["combos"] = combos
            entries[path] = json.dumps(definition).encode()
        entries["models/util/composelayer.json"] = json.dumps({"width": 24, "height": 24}).encode()
        scene = {"version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256}},
                 "objects": [
                     {"id": 10, "image": root, "origin": "128 128 0", "size": "38 6"},
                     {"id": 11, "parent": 10, "image": child, "origin": "0 0 0", "size": "11 6"},
                     {"id": 20, "image": shared, "origin": "176 177 0", "size": "37 6"},
                     {"id": 21, "parent": 20, "image": shared, "origin": "13 0 0", "size": "12 6"},
                     {"id": 30, "image": "models/util/composelayer.json", "copybackground": False,
                      "origin": "64 64 0", "size": "24 24"},
                     {"id": 31, "parent": 30, "image": captured, "origin": "0 0 0", "size": "12 12"},
                     {"id": 40, "image": ambiguous, "origin": "105 208 0", "size": "21 6"},
                     {"id": 50, "image": small, "origin": "171 222 0", "size": "30 4"},
                     {"id": 51, "image": detailed, "origin": "40 60 0", "size": "60 100"},
                     {"id": 52, "image": padded, "origin": "221 218 0", "size": "30 4"},
                     {"id": 53, "image": native, "origin": "203 118 0", "size": "36 12"},
                     {"id": 54, "image": native_detail, "origin": "36 146 0", "size": "48 35"},
                     {"id": 55, "image": native_full, "origin": "203 97 0", "size": "36 12"},
                     {"id": 56, "image": native_wide, "origin": "203 70 0", "size": "36 12"},
                 ]}
        entries["scene.json"] = json.dumps(scene).encode()
        for mode, expected in (
                ("quality", {10: 2560, 11: 2560, 20: 2560, 21: 2560, 50: 2048, 52: 4096, 53: 1536, 55: 1536, 56: 2560}),
                ("auto", {10: 1280, 11: 1280, 20: 1280, 21: 1280, 50: 1024, 52: 2048, 53: 768, 55: 768, 56: 1280}),
                ("performance", {10: 1280, 11: 1280, 20: 1280, 21: 1280, 50: 1024, 52: 4096, 53: 768, 55: 768, 56: 2560})):
            with self.subTest(mode=mode):
                rows, picture, _ = self.run_sample(project, entries, mode=mode)
                draws = {row["layerID"]: row["source"] for row in rows
                         if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                         and row.get("layerID") in (10, 11, 20, 21, 40, 50, 51, 52, 53, 54, 55, 56)}
                self.assertEqual({id_: source["width"] for id_, source in draws.items()},
                                 {**expected, 40: 2560, 51: 2048, 54: 1536})
                self.assertEqual(draws[53]["pixelFormat"], 134)
                self.assertAlmostEqual(draws[53]["uv"][2], 1500 / 1536)
                self.assertAlmostEqual(draws[53]["uv"][5], 500 / 512)
                self.assertEqual(draws[20]["textureToken"], draws[21]["textureToken"])
                self.assertTrue(any(row.get("layerID") == 31 and row["kind"] == "ordinary"
                                    and row["outcome"] == "draw-encoded" and row.get("source")
                                    and row["source"].get("width") == 2560 for row in rows))
                self.assertTrue(any(row.get("layerID") == 30 and row["kind"] == "group"
                                    and row["outcome"] == "draw-encoded" for row in rows))
                with Image.open(picture) as opened:
                    pixels = opened.convert("RGB")
                    red, green, blue = pixels.getpixel((opened.width // 2, opened.height // 2))
                    scale = max(pixels.size) / 256
                    native_x = round(pixels.width / 2 + (203 - 128) * scale)
                    native_y = round(pixels.height / 2 + (128 - 118) * scale)
                    self.assertEqual(pixels.getpixel((native_x, native_y)), (0, 255, 0))
                self.assertGreater(green, 170, (red, green, blue))
                self.assertLess(max(red, blue), 70, (red, green, blue))

    def test_transform_children_choose_mip_by_composed_projection(self):
        project = {"title": "Transform child texture quality", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = ((2560, 128), (1280, 64))
        child = image_model(entries, "renamed-child", (235, 25, 15), sizes=sizes)
        direct = image_model(entries, "direct-control", (15, 225, 45), sizes=sizes, alpha=128)
        fit = image_model(entries, "covered-in-group", (25, 40, 225), sizes=sizes)
        mapped = image_model(entries, "bound-parent-child", (50, 210, 140), sizes=sizes)
        explicit = image_model(entries, "explicit-alpha", (60, 140, 200), sizes=sizes)
        animated = image_model(entries, "animated-root-scale", (230, 120, 30), sizes=sizes)
        rotation = {"value": "0 0 0", "script": "export function update(orientation) { return new Vec3(orientation.x, orientation.y, 31); }"}
        for name, alpha_writing in (("direct-control", "default"), ("explicit-alpha", "enabled")):
            path = f"materials/{name}.json"
            material = json.loads(entries[path])
            material["passes"][0]["alphawriting"] = alpha_writing
            entries[path] = json.dumps(material).encode()
        scene = {"version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256}},
                 "objects": [
                     {"id": 20, "origin": "128 128 0", "angles": "0 0 31", "scale": "-1.5 0.8 1"},
                     {"id": 21, "parent": 20, "image": child, "origin": "0 0 0", "size": "30 8"},
                     {"id": 22, "image": direct, "origin": "64 128 0", "size": "30 4", "angles": rotation},
                     {"id": 23, "parent": 20, "image": fit, "origin": "28 0 0", "size": "30 4"},
                     {"id": 24, "image": fit, "origin": "204 148 0", "size": "25 4"},
                     {"id": 25, "origin": "200 126 0", "scale": "1.1 0.8 1",
                      "angles": {"value": "0 0 0", "script": "export function update(value) { return new Vec3(0, 0, -28); }"}},
                     {"id": 26, "parent": 25, "image": mapped, "origin": "0 0 0", "size": "30 4"},
                     {"id": 27, "image": explicit, "origin": "202 80 0", "size": "30 4"},
                     {"id": 28, "image": animated, "origin": "202 230 0", "size": "30 4", "angles": rotation,
                      "scale": {"value": "1 1 1", "script": "export function update(value) { return value; }"}},
                 ]}
        entries["scene.json"] = json.dumps(scene).encode()
        alpha_pixels = []
        for mode, expected in (("quality", {21: 2560, 22: 2560, 23: 2560, 24: 2560, 26: 2560, 27: 2560, 28: 2560}),
                               ("performance", {21: 1280, 22: 1280, 23: 1280, 24: 1280, 26: 1280, 27: 2560, 28: 1280}),
                               ("auto", {21: 2560, 22: 1280, 23: 1280, 24: 1280, 26: 2560, 27: 2560, 28: 2560})):
            with self.subTest(mode=mode):
                rows, picture, _ = self.run_sample(project, entries, mode=mode)
                draws = {(row["layerID"], row["source"]["width"]) for row in rows
                         if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                         and row.get("layerID") in expected}
                self.assertEqual(draws, set(expected.items()))
                if mode == "auto":
                    tokens = {row["source"]["textureToken"] for row in rows
                              if row["kind"] == "ordinary" and row["access"] == "texture-bind"
                              and row.get("layerID") in (23, 24)}
                    self.assertEqual(len(tokens), 1, tokens)
                with Image.open(picture) as opened:
                    rgb = opened.convert("RGB")
                    red, green, blue = rgb.getpixel((opened.width // 2, opened.height // 2))
                    alpha_pixels.append(rgb.getpixel((opened.width // 4, opened.height // 2)))
                self.assertGreater(red, 170, (red, green, blue))
                self.assertLess(max(green, blue), 70, (red, green, blue))

        self.assertEqual(len(set(alpha_pixels)), 1)
        red, green, blue = alpha_pixels[0]
        self.assertGreater(green, max(red, blue) + 30)
        self.assertLess(green, 220)

    def test_computed_fixed_model_alias_leaves_independent_projection_on_its_tail(self):
        project = {"type": "scene", "file": "scene.json"}
        entries = {}
        sizes = ((2560, 256), (1280, 128))
        fixed = image_model(entries, "fixed-color", (232, 28, 19), sizes=sizes)
        leaf = "models/leaf-color.json"
        entries[leaf] = entries[fixed]
        entries[fixed] = json.dumps(dict(json.loads(entries[fixed]), autosize=True)).encode()
        parent = image_model(entries, "drawn-parent", (22, 97, 168), sizes=((64, 64),))
        seed = image_model(entries, "script-seed", (24, 170, 36), sizes=((64, 64),))
        script = """
            let created = false;
            export function update(value) {
                if (!created && engine.runtime > 1) {
                    created = true;
                    const model = 'models/' + ['fixed', '-color'].join('') + '.json';
                    const child = thisScene.createLayer({image: model, origin: '128 128 0'});
                    if (child && child.size.x === 2560 && child.size.y === 256) {
                        child.scale = new Vec3(24 / 2560, 8 / 256, 1);
                    }
                }
                return value;
            }
        """
        entries["scene.json"] = json.dumps({"version": 3, "general": {
            "orthogonalprojection": {"width": 256, "height": 256}, "parallax": False
        }, "objects": [
            {"id": 10, "image": fixed, "origin": "62 82 0", "scale": "0.0125 0.03125 1"},
            {"id": 20, "image": parent, "origin": "190 140 0", "size": "28 28"},
            {"id": 21, "parent": 20, "image": leaf, "origin": "0 0 0", "size": "16 7"},
            {"id": 30, "image": seed, "origin": "90 176 0", "size": "12 12",
             "visible": {"value": True, "script": script}},
        ]}).encode()
        rows, picture, _ = self.run_sample(project, entries, mode="performance")
        draws = {row["layerID"]: row["source"]["width"] for row in rows
                 if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"}
        self.assertEqual((draws[10], draws[21]), (1280, 1280))
        self.assertTrue(any(layer < 0 and width == 1280 for layer, width in draws.items()))
        with Image.open(picture) as image:
            self.assertEqual(image.convert("RGB").getpixel((image.width // 2, image.height // 2)), (232, 28, 19))

    def test_prepared_model_default_keeps_script_size_and_shares_selected_texture(self):
        project = {"title": "Owned texture quality alias", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = tuple((4096 >> level, 512 >> level) for level in range(3))
        shared = image_model(entries, "shared", (230, 25, 15), sizes=sizes)
        model = json.loads(entries[shared])
        entries[shared] = json.dumps(dict(model, autosize=True)).encode()
        seed = image_model(entries, "seed", (20, 200, 60), sizes=((128, 128),))
        script = """
            let created = false;
            export function update(value) {
                if (!created && engine.runtime >= 2) {
                    created = true;
                    const computed = 'models/' + ['sha', 'red'].join('') + '.json';
                    const child = thisScene.createLayer({image: MODEL, origin:'128 128 0'});
                    if (child && child.size.x === 4096 && child.size.y === 512) {
                        child.scale = new Vec3(40 / 4096, 40 / 512, 1);
                    } else if (child) {
                        child.visible = false;
                    }
                }
                return value;
            }
        """
        for owner, model_expression, mode in (
            ("visible", "computed", "auto"), ("visible", "computed", "performance"),
            ("origin", "computed", "auto"), ("origin", "computed", "performance"),
            ("origin", json.dumps(shared), "performance"),
        ):
            creator = {"id": 12, "image": seed, "origin": "220 200 0", "size": "18 18"}
            authored = True if owner == "visible" else creator["origin"]
            creator[owner] = {"value": authored, "script": script.replace("MODEL", model_expression)}
            scene = {"version": 3, "general": {"orthogonalprojection": {"width": 256, "height": 256}},
                     "objects": [{"id": 11, "image": shared, "origin": "25 195 0",
                                  "scale": f"{18 / 4096} {18 / 512} 1"}, creator]}
            entries["scene.json"] = json.dumps(scene).encode()
            with self.subTest(owner=owner, expression=model_expression, mode=mode):
                rows, picture, log = self.run_sample(project, entries, mode=mode)
                self.assertNotIn("failure=exception", log)
                expected = sizes[1 if mode == "performance" else 0]
                draws = {(row["layerID"], row["source"]["textureToken"]) for row in rows
                         if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                         and row["access"] == "texture-bind" and row.get("source")
                         and (row["source"]["width"], row["source"]["height"]) == expected}
                bindings = {(row["layerID"], row["source"]["textureToken"]) for row in rows
                            if row["kind"] == "source-selection" and row.get("source")
                            and row["source"].get("logical") == shared
                            and (row["layerID"], row["source"]["textureToken"]) in draws}
                donors = {token for layer, token in bindings if layer == 11}
                self.assertEqual(len(donors), 1)
                self.assertEqual({token for layer, token in bindings if layer < 0}, donors)
                if mode == "auto":
                    donor_widths = [row["source"]["width"] for row in rows if row.get("layerID") == 11
                        and row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                        and row.get("source") and row["access"] == "texture-bind"]
                    self.assertEqual(list(dict.fromkeys(donor_widths)), [2048, 4096], donor_widths)
                    self.assertEqual(log.count("phase=automatic-script-mip requested=1 original=1"), 1)
                with Image.open(picture) as opened:
                    image = opened.convert("RGB")
                    red, green, blue = image.getpixel((image.width // 2, image.height // 2))
                    outer = image.getpixel((image.width * 2 // 3, image.height // 2))
                self.assertGreater(red, 170, (red, green, blue))
                self.assertLess(max(green, blue), 70, (red, green, blue))
                self.assertLess(max(outer) - min(outer), 4, outer)

    def test_scripted_default_camera_pan_keeps_the_selected_texture(self):
        project = {"title": "Authored camera texture pan", "type": "scene", "file": "scene.json"}
        entries = {"paths/pan.json": b"{}"}
        image_model_path = image_model(entries, "pan-mark", (230, 24, 18), sizes=((2560, 256), (1280, 128)))
        entries["scene.json"] = json.dumps({
            "version": 3,
            "general": {"orthogonalprojection": {"width": 256, "height": 256}},
            "objects": [
                {"id": 20, "image": image_model_path, "origin": "128 128 0", "size": "20 8"},
                {"id": 21, "camera": "default", "path": "paths/pan.json",
                 "origin": {"value": "0 0 0", "script": "export function update(value) { return new Vec3(32, 0, 0); }"}},
            ],
        }).encode()
        rows, picture, _ = self.run_sample(project, entries, mode="auto")
        draws = [row["source"] for row in rows
                 if row.get("layerID") == 20 and row["kind"] == "ordinary"
                 and row["outcome"] == "draw-encoded" and row["access"] == "texture-bind"]
        self.assertTrue(draws)
        self.assertEqual({(source["width"], source["height"]) for source in draws}, {(1280, 128)})
        self.assertEqual(len({source["textureToken"] for source in draws}), 1)
        with Image.open(picture) as opened:
            pixels = opened.convert("RGB")
            panned = pixels.getpixel((int(pixels.width * 0.375), pixels.height // 2))
            centre = pixels.getpixel((pixels.width // 2, pixels.height // 2))
        self.assertGreater(panned[0] - max(panned[1:]), 120, panned)
        self.assertLess(centre[0] - max(centre[1:]), 30, centre)

    def test_script_projection_change_promotes_only_affected_ordinary_sources(self):
        project = {"title": "Owned scene projection quality", "type": "scene", "file": "scene.json"}
        entries = {}
        sizes = ((4096, 512), (2048, 256), (1024, 128))
        red = image_model(entries, "receiver", (230, 25, 15), sizes=sizes)
        green = image_model(entries, "peer", (20, 200, 60), sizes=sizes)
        receiver = {"id": 11, "name": "Authored receiver", "image": red, "origin": "64 128 0", "size": "18 18"}
        parent_image = image_model(entries, "drawn-holder", (41, 70, 120), sizes=((64, 64),))
        parent = {"id": 10, "name": "Transform holder", "image": parent_image,
                  "origin": "64 128 0", "size": "4 4"}
        for operation, peer_end, sample_x, receiver_layers in (
            ("thisScene.getLayer('Authored receiver').scale = new Vec3(3, 3, 1);", 2048, 0.25, [receiver]),
            ("thisScene.getLayer('Authored receiver').getParent().scale = new Vec3(3, 3, 1);", 2048, 0.25,
             [parent, dict(receiver, parent=10, origin="0 0 0")]),
            ("thisScene.destroyLayer('Transform holder');", 2048, 0.25,
             [dict(parent, origin="20 0 0", scale="0.5 0.5 1"), dict(receiver, parent=10)]),
            ("thisScene[['setCamera', 'Transforms'].join('')]({zoom: 1.4});", 4096, 0.15, [receiver]),
        ):
            driver = {"value": "128 220 0", "script": (
                "let applied=false; export function update(value) {"
                "if (!applied && engine.runtime >= 2) { applied = true;" + operation + "} return value; }")}
            entries["scene.json"] = json.dumps({"version": 3,
                "general": {"orthogonalprojection": {"width": 256, "height": 256}},
                "objects": receiver_layers + [
                    {"id": 12, "image": red, "origin": "128 92 0", "size": "12 10"},
                    {"id": 13, "image": green, "origin": "192 128 0", "size": "18 18"},
                    {"id": 15, "image": green, "origin": driver, "size": "18 18"},
                ],
            }).encode()
            with self.subTest(affected=operation):
                rows, picture, log = self.run_sample(project, entries, mode="auto")
                self.assertNotIn("failure=exception", log)
                for layer, last in ((11, 4096), (12, 4096), (13, peer_end)):
                    widths = [row["source"]["width"] for row in rows if row.get("layerID") == layer
                        and row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                        and row.get("source") and row["access"] == "texture-bind"]
                    self.assertTrue(widths, layer)
                    self.assertLess(widths[0], 4096, (layer, widths))
                    self.assertEqual(widths[-1], last, (layer, widths))
                resized_tokens = {row["source"]["textureToken"] for row in rows
                    if row["kind"] == "ordinary" and row["outcome"] == "draw-encoded"
                    and row["access"] == "texture-bind" and row.get("layerID") in (11, 12)
                    and row["source"]["width"] == 4096}
                self.assertEqual(len(resized_tokens), 1, resized_tokens)
                promoted = 1 if peer_end == 2048 else 2
                self.assertEqual(log.count(f"phase=automatic-script-mip requested={promoted} original={promoted}"), 1)
                with Image.open(picture) as image:
                    pixel = image.convert("RGB").getpixel((int(image.width * sample_x), image.height // 2))
                self.assertGreater(pixel[0], 170, pixel)

    def test_script_promotion_failure_keeps_the_last_usable_mip(self):
        project = {"title": "Owned source failure quality", "type": "scene", "file": "scene.json"}
        entries = {}
        broken = lz4_image_model(entries, "broken-prefix", ((4096, 512), (2048, 256), (1024, 128)),
                                corrupt_level=0)
        setter = {"value": "128 220 0", "script": """
            let applied = false;
            export function update(value) {
                if (!applied && engine.runtime >= 2) {
                    applied = true;
                    thisScene.getLayer('Receiver').scale = new Vec3(3, 3, 1);
                }
                return value;
            }
        """}
        entries["scene.json"] = json.dumps({"version": 3,
            "general": {"orthogonalprojection": {"width": 256, "height": 256}},
            "objects": [
                {"id": 11, "name": "Receiver", "image": broken, "origin": "128 128 0", "size": "18 18"},
                {"id": 15, "image": broken, "origin": setter, "size": "18 18"},
            ],
        }).encode()
        rows, picture, log = self.run_sample(project, entries, mode="auto")
        self.assertEqual(log.count("phase=automatic-script-mip requested=1 original=0"), 1)
        bindings = {(row["source"]["width"], row["source"]["textureToken"]) for row in rows
                    if row.get("layerID") == 11 and row["kind"] == "ordinary"
                    and row["outcome"] == "draw-encoded" and row.get("source") and row["access"] == "texture-bind"}
        self.assertEqual({width for width, _ in bindings}, {2048})
        self.assertEqual(len(bindings), 1)
        with Image.open(picture) as image:
            pixel = image.convert("RGB").getpixel((image.width // 2 + image.width // 12, image.height // 2))
        self.assertGreater(pixel[1], 170, pixel)
