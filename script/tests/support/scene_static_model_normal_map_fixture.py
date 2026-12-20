"""Shared Scene fixtures for static model normal map probes."""

import json

from script.tests.support import scene_static_model_parts_fixture as parts

HARNESS = parts.REPO / "script/tests/fixtures/scene/model/SceneStaticModelNormalChecks.swift"

def cases():
    def row(name, **changes):
        return dict(name=name, **dict(dict(pixels=[255, 128, 128, 255],
            light=[1, 0, 0], scale=[1, 1, 1], rotation=0, tangentSign=1, tangent=[1, 0, 0],
            format=-1, storage="rgba", normalCombo=1, shader="generic4",
            missing=False, override=False, width=1, uv=.5, frameOffset=0,
            frameScale=1, repeat=False, nearest=True, ambient=False,
            alpha=1, far=False, reflection=False, renamed=False, additive=False), **changes))

    return [
        row("rgb-positive"), row("rgb-negative", pixels=[0, 128, 128, 255]),
        row("rg-positive", pixels=[255, 128], format=8, storage="rg"),
        row("ag-positive", pixels=[0, 128, 0, 255], format=0),
        row("ag-negative", pixels=[255, 128, 255, 0], format=0),
        row("compressed-ag", pixels=[0, 123, 0, 255], format=4),
        row("signed-rg", format=5, storage="bc5"),
        row("flat", pixels=[128, 128, 255, 255], light=[0, 0, 1]),
        row("omitted", normalCombo=-1),
        row("disabled", normalCombo=0), row("missing", missing=True),
        row("custom", shader="custom/generic4"), row("overridden", override=True),
        row("geometric", normalCombo=0, light=[0, 0, 1]),
        row("bitangent", pixels=[128, 255, 128, 255], light=[0, 1, 0]),
        row("negative-hand", pixels=[128, 255, 128, 255], light=[0, 1, 0], tangentSign=-1),
        row("mirror-x", scale=[-1, 1, 1], light=[-1, 0, 0]),
        row("mirror-y", pixels=[128, 255, 128, 255], scale=[1, -1, 1], light=[0, -1, 0]),
        row("rotated", rotation=1.5707963267948966, light=[0, 1, 0]),
        row("nonuniform", rotation=1.5707963267948966, scale=[1.5, .5, 1], light=[0, 1, 0]),
        row("oblique-nonuniform", tangent=[.7071067811865476, .7071067811865476, 0],
            scale=[3, 1, 1], light=[.9486832980505138, .31622776601683794, 0]),
        row("crop", width=2, pixels=[255, 128, 128, 255, 0, 128, 128, 255],
            uv=.25, frameOffset=.5, frameScale=.5),
        row("clamp", width=2, pixels=[255, 128, 128, 255, 0, 128, 128, 255], uv=1.125),
        row("repeat", width=2, pixels=[255, 128, 128, 255, 0, 128, 128, 255], uv=1.125, repeat=True),
        row("nearest", width=2, pixels=[255, 128, 255, 255, 0, 128, 255, 255], uv=.49),
        row("linear", width=2, pixels=[255, 128, 255, 255, 0, 128, 255, 255], uv=.49, nearest=False),
        row("ambient-flat", ambient=True, pixels=[128, 128, 255, 255]),
        row("ambient-tilted", ambient=True, pixels=[128, 255, 128, 255]),
        row("half", alpha=.5), row("zero-over-far", alpha=0, far=True),
        row("near-over-far", far=True),
        row("reflection-right", pixels=[218, 128, 218, 255], reflection=True),
        row("reflection-left", pixels=[37, 128, 218, 255], reflection=True),
        row("reflection-flat", pixels=[128, 128, 255, 255], reflection=True),
        row("reflection-additive", pixels=[218, 128, 218, 255], reflection=True, additive=True),
        row("reflection-right-quality-disabled", pixels=[218, 128, 218, 255],
            reflection=True, modelReflectionsEnabled=False),
        row("reflection-additive-quality-disabled", pixels=[218, 128, 218, 255],
            reflection=True, additive=True, modelReflectionsEnabled=False),
        row("renamed", renamed=True),
    ]

def prepare(root, rows):
    for row in rows:
        folder = root / row["name"]
        (folder / "models").mkdir(parents=True)
        (folder / "materials").mkdir()
        model = "alternate-body" if row["renamed"] else "input"
        material = "alternate-surface" if row["renamed"] else "input"
        normal = "surface-vectors" if row["renamed"] else "normal"
        vertices = [((x, y, 0), tuple(row.get("geometryNormal", [0., 0., 1.])),
                     (*row["tangent"], row["tangentSign"]), (row["uv"], .5))
                    for x, y in [(-40., -40.), (40., -40.), (40., 40.), (-40., 40.)]]
        (folder / f"models/{model}.mdl").write_bytes(parts.reader.build_model(
            vertices=vertices, indices=(0, 2, 1, 0, 3, 2), bounds=(-40, -40, 0, 40, 40, 0),
            material=f"materials/{material}.json".encode()))
        combos = {"LIGHTING": row.get("lighting", 1), **row.get("mapCombos", {})}
        if row["normalCombo"] >= 0:
            combos["NORMALMAP"] = row["normalCombo"]
        if row["reflection"] and "REFLECTION" not in combos:
            combos["REFLECTION"] = 1
        if "gradientCombo" in row:
            combos["SHADINGGRADIENT"] = row["gradientCombo"]
        albedo = "alternate-color" if row["renamed"] else "white"
        textures = [f"materials/{albedo}.png", f"materials/{normal}.png"]
        if row.get("materialPixels") is not None:
            textures.append("materials/alternate-components.png" if row["renamed"] else "materials/components.png")
            if not row.get("mapMissing", False):
                (folder / textures[-1]).write_bytes(parts.png([0, 0, 0, 255]))
        if row.get("gradientPixels") is not None:
            if row.get("gradientDefault", False):
                stock = folder / "stock/materials/gradient/gradient_toon_smooth.tex"
                stock.parent.mkdir(parents=True)
                stock.write_bytes((parts.REPO / "MyWallpaperX/Resources/SceneStockAssets.bundle/assets/materials/gradient/gradient_toon_smooth.tex").read_bytes())
            if not row.get("gradientDefault", False) or row.get("gradientExplicit", False):
                textures += [None] * (5 - len(textures))
                textures[4] = "materials/alternate-ramp.png" if row["renamed"] else "materials/ramp.png"
                if not row.get("gradientMissing", False):
                    (folder / textures[4]).write_bytes(parts.png([0, 0, 0, 255]))
            if row.get("gradientUser", False) and not row.get("gradientExplicit", False):
                textures += [None] * (5 - len(textures))
                textures[4] = {"user": "fixture-ramp"}
        (folder / f"materials/{material}.json").write_text(json.dumps({"passes": [{"shader": row["shader"],
            "textures": textures, "combos": combos,
            "constantshadervalues": {"alpha": row["alpha"], "roughness": 1, **row.get("constants", {})}}]}))
        (folder / "models/far.mdl").write_bytes(parts.quad(-40, 40, -40, 40, -10, "materials/far.json"))
        for stem, rgba in [(albedo, row.get("albedo", [255, 255, 255, 255])), ("blue", [0, 0, 255, 255])]:
            (folder / f"materials/{stem}.rgba").write_bytes(bytes(rgba))
            (folder / f"materials/{stem}.png").write_bytes(parts.png(rgba))
        # Only the texture transport is replaced; this file establishes a real VFS input.
        if not row["missing"]:
            (folder / f"materials/{normal}.png").write_bytes(parts.png([128, 128, 255, 255]))
        if row["override"]:
            (folder / "shaders").mkdir()
            (folder / "shaders/generic4.frag").write_text("author override")
