"""Read production DTO declarations into the graph gate's runtime leaf shell."""
from __future__ import annotations

from pathlib import Path


SOURCE = Path(__file__).resolve().parents[3] / (
    "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/"
    "SceneResolvedMaterialRuntimeBridge+SourceMaterials.swift"
)


def _declaration(source: str, name: str, *, marker: str | None = None) -> str:
    marker = marker or f"    struct {name} {{"
    if marker not in source:
        indentation = marker[:len(marker) - len(marker.lstrip())]
        annotated = indentation + "nonisolated " + marker[len(indentation):]
        if source.count(annotated) == 1:
            marker = annotated
    if source.count(marker) != 1:
        raise AssertionError(f"expected one production declaration: {name}")
    start = source.index(marker)
    cursor = source.index("{", start)
    depth = 0
    state = "code"
    while cursor < len(source):
        pair = source[cursor:cursor + 2]
        char = source[cursor]
        if state == "line":
            if char == "\n":
                state = "code"
        elif state == "block":
            if pair == "*/":
                state = "code"
                cursor += 1
        elif state == "string":
            if char == "\\":
                cursor += 1
            elif char == '"':
                state = "code"
        elif pair == "//":
            state = "line"
            cursor += 1
        elif pair == "/*":
            state = "block"
            cursor += 1
        elif char == '"':
            state = "string"
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return source[start:cursor + 1]
        cursor += 1
    raise AssertionError(f"unclosed production declaration: {name}")


def scene_quad_vertex_declaration() -> str:
    pipeline = SOURCE.parents[1] / "Metal/SceneMetalPipeline.swift"
    evaluator = SOURCE.parents[2] / "Systems/Puppet/ScenePuppetAnimationEvaluator.swift"
    bind = _declaration(evaluator.read_text(), "PreparedVertex", marker="    nonisolated struct PreparedVertex {")
    quad = _declaration(pipeline.read_text(), "SceneQuadVertex", marker="struct SceneQuadVertex {")
    return f"{quad}\nenum ScenePuppetAnimationEvaluator {{\n{bind}\n}}"


def framebuffer_source_material_declarations() -> str:
    source = SOURCE.read_text()
    return "\n\n".join(_declaration(source, name, marker=f"    nonisolated struct {name} {{") for name in (
        "PreparedSourceMaterial", "FramebufferSourceMaterial"
    )) + "\n"
