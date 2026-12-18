"""Owned texture grid. A click replaces the diagonal pair using their initial configs."""
from io import BytesIO
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_composition_authored_order_integration import VERTEX, encoded
from script.tests.support.scene_pkg_fixture import make_package
from script.web.web_benchmark_capture import png_rgb_pixels


COLORS = [(40, 180, 255), (250, 195, 40), (55, 235, 140), (185, 95, 210)]
CENTERS = [(132, 222), (348, 222), (132, 90), (348, 90)]
CLICK = """let moved = false;
export function cursorClick(e) {
    if (moved) return;
    moved = true;
    for (const key of ['tile0', 'tile9']) {
        const layer = thisScene.getLayer(key);
        const cfg = thisScene.getInitialLayerConfig(layer);
        thisScene.destroyLayer(layer);
        cfg.origin = key == 'tile0' ? '156 222 0' : '324 90 0';
        thisScene.createLayer(cfg);
        if (key == 'tile9') {
            cfg.name = 'Tint control';
            cfg.origin = '132 156 0';
            cfg.size = '100 16';
            cfg.color = '0 1 1';
            thisScene.createLayer(cfg);
        }
    }
}"""


def grid_inputs(directory):
    from PIL import Image

    host, preset = directory / "Scene/61001", directory / "Other/61002"
    for root in (host, preset):
        root.mkdir(parents=True)
    (host / "project.json").write_bytes(encoded(dict(
        title="Color grid", type="scene", file="scene.json", workshopid="61001",
        general={"properties": {"badge": {"type": "texture", "value": ""}}})))
    (preset / "project.json").write_bytes(encoded(dict(
        title="Color grid swap", type="web", dependency="61001", workshopid="61002",
        preset={"badge": "badge.png"})))
    badge = preset / "badge.png"
    grid = Image.new("RGB", (160, 92))
    grid.putdata([COLORS[(x >= 96) + 2 * (y >= 37)] for y in range(92) for x in range(160)])
    grid.save(badge)
    entries = {}
    for name, image in [("base", grid.transpose(Image.Transpose.FLIP_LEFT_RIGHT)),
                        ("wash", Image.new("RGB", (32, 32), (205, 16, 28)))]:
        data = BytesIO()
        image.save(data, "PNG")
        entries[f"materials/{name}.png"] = data.getvalue()
    return host, badge, entries


def write_grid(directory):
    host, badge, entries = grid_inputs(directory)
    objects = []
    for i, slot in enumerate((0, 1, 8, 9)):
        name = f"tile{slot}"
        textures = ["materials/wash.png"] + [None] * (slot - 1) if slot else []
        material = dict(shader=name, textures=textures + ["materials/base.png"],
                        usertextures=[None] * slot + ["badge"], blending="translucent",
                        alphawriting="default", depthtest="disabled", depthwrite="disabled", cullmode="nocull")
        entries[f"materials/{name}.json"] = encoded({"passes": [material]})
        entries[f"models/{name}.json"] = encoded({"material": f"materials/{name}.json"})
        entries[f"shaders/{name}.vert"] = VERTEX
        tint = slot in (0, 9)
        entries[f"shaders/{name}.frag"] = f"""uniform sampler2D g_Texture0;
{f'uniform sampler2D g_Texture{slot};' if slot else ''}
{'uniform vec4 g_Color4;' if tint else ''}
varying vec2 v_TexCoord;
void main(){{
    vec4 c=texSample2D(g_Texture0,v_TexCoord){f'.a*texSample2D(g_Texture{slot},v_TexCoord)' if slot else ''};
    gl_FragColor=c{'*g_Color4' if tint else ''};
}}
""".encode()
        x, y = CENTERS[i]
        objects.append(dict(id=11+i, image=f"models/{name}.json", name=name,
                            origin=f"{x} {y} 0", size="176 106", solid=True))
    objects.append(dict(id=15, image="models/tile9.json", name="Spare",
                        origin="240 156 0", size="110 70", visible=False))
    objects.append(dict(id=16, image="models/util/solidlayer.json", name="Control", solid=True,
                        origin="240 156 0", size="48 20", visible=dict(value=True, script=CLICK)))
    return save_grid(host, badge, entries, objects)


def write_motion_grid(directory):
    """Two overlapping quads decode separate moving panels from the same slot-zero atlas."""
    host, badge, entries = grid_inputs(directory)
    objects = []
    for side, count in enumerate((10, 4)):
        name = f"panel{count}"
        material = dict(shader=name, textures=["materials/base.png"] + ["materials/wash.png"] * (count - 1),
                        usertextures=["badge"] + [None] * (count - 1), blending="translucent",
                        depthtest="disabled", depthwrite="disabled", cullmode="nocull")
        entries[f"materials/{name}.json"] = encoded({"passes": [material]})
        entries[f"models/{name}.json"] = encoded(dict(material=f"materials/{name}.json", nopadding=True))
        entries[f"shaders/{name}.vert"] = VERTEX
        samplers = "".join(f"uniform sampler2D g_Texture{i};\n" for i in range(count))
        masks = "*".join(f"texSample2D(g_Texture{i},v_TexCoord).a" for i in range(1, count))
        entries[f"shaders/{name}.frag"] = f"""{samplers}
uniform vec4 g_Color4;
varying vec2 v_TexCoord;
void main(){{
    float center = mix(0.22, 0.78, g_Color4.b) + (g_Color4.r - 0.5) * 0.16;
    float offset = v_TexCoord.x - center;
    vec2 uv = vec2(mix(0.24, 0.80, g_Color4.b) + offset, v_TexCoord.y);
    vec4 tile = texSample2D(g_Texture0, uv);
    tile.a *= step(abs(offset), 0.125) * {masks};
    gl_FragColor = tile;
}}
""".encode()
        script = f"""export function update(value) {{
            return new Vec3(0.5 + 0.5 * Math.sin(5 * engine.runtime), 0, {side});
        }}"""
        objects.append(dict(id=10+side, name=name, image=f"models/{name}.json", origin="240 156 0",
                            size="480 312", color=dict(value=f"0.5 0 {side}", script=script)))
    return save_grid(host, badge, entries, objects)


def save_grid(host, badge, entries, objects):
    entries["scene.json"] = encoded(dict(version=3, objects=objects, general=dict(
        orthogonalprojection=dict(width=480, height=312), clearcolor="0.05 0.08 0.16")))
    (host / "scene.pkg").write_bytes(make_package(list(entries.items())))
    return host, badge


@unittest.skipUnless(os.environ.get("MWX_SCENE_INTEGRATION_APP"), "requires a Debug executable")
class TextureCloneTests(unittest.TestCase):
    def render(self, root, fixture, *actions):
        host, badge = fixture(root)
        tmp = str(root)
        # Debug surface texture overrides must be inside the scene root.
        selection = host / badge.name
        selection.write_bytes(badge.read_bytes())
        override = encoded({"badge": str(selection)}).decode()
        subprocess.run([os.environ["MWX_SCENE_INTEGRATION_APP"], "--mwx-debug-scene-root", host,
                        "--mwx-debug-scene-duration", "6", "--mwx-debug-scene-background",
                        "--mwx-debug-scene-evidence-dir", root, *actions,
                        "--mwx-debug-scene-capture-max-edge", "720", "--mwx-debug-scene-after-snapshot-delay", "2.5",
                        "--mwx-debug-scene-textures-json", override, "--mwx-debug-scene-properties-json", override],
                       check=True, timeout=100, capture_output=True,
                       env=dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp, MWX_SCENE_DEBUG_SURFACE_COUNT="1"))

    def test_slot_zero_is_input_to_each_animated_material(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.render(root, write_motion_grid, "--mwx-debug-scene-periodic-snapshot-interval", "0.25")
            frames = sorted(root.glob("scene-series-*-window.png"))
            self.assertGreaterEqual(len(frames), 8)
            positions = set()
            for frame in frames:
                width, height, rows = png_rgb_pixels(frame)
                for y, palette in [(0.2, COLORS[:2]), (0.75, COLORS[2:])]:
                    row = rows[int(height * y)]
                    for x, color in zip((0.06, 0.22, 0.50, 0.78, 0.94),
                                        (None, palette[0], (13, 20, 41), palette[1], None)):
                        offset = 3 * round(width * x)
                        actual = tuple(row[offset:offset + 3])
                        if color is None:
                            positions.add((x, actual[1] > 60))
                        else:
                            self.assertLessEqual(max(abs(a-b) for a, b in zip(actual, color, strict=True)),
                                                 4, (frame.name, x, y, actual, color))
            self.assertEqual(len(positions), 4)

    def test_selected_texture_survives_recreation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.render(root, write_grid, "--mwx-debug-scene-primary-click",
                        "--mwx-debug-scene-hover-pointer-json", '{"x":0,"y":0}')
            for phase in ("before", "after"):
                width, height, rows = png_rgb_pixels(root / f"scene-{phase}-window.png")
                scale = max(width / 480, height / 312)

                def check(x, y, color):
                    offset = 3 * round(width / 2 + (x - 240) * scale)
                    actual = tuple(rows[round(height / 2 + (156 - y) * scale)][offset:offset + 3])
                    self.assertLessEqual(max(abs(a - b) for a, b in zip(actual, color, strict=True)), 4,
                                         (phase, x, y, actual, color))

                background = (13, 20, 41)
                centers = CENTERS if phase == "before" else [(156, 222), (348, 222), (132, 90), (324, 90)]
                for x, y in centers:
                    for (dx, dy), color in zip([(-36, 28), (54, 28), (-36, -28), (54, -28)], COLORS):
                        check(x + dx, y + dy, color)
                    for side in (-1, 1):
                        check(x + side * 84, y, COLORS[2 if side < 0 else 3])
                        check(x + side * 92, y, background)
                check(164, 156, background if phase == "before" else (0, 95, 210))
