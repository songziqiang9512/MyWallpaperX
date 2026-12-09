"""Shared Scene fixtures for initial video resource readiness probes."""

from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"

def declaration(text: str, signature: str) -> str:
    start = text.index(signature)
    opening = text.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[start:end]

def write_readiness_source(directory: Path) -> Path:
    """Project the production enum for standalone Source consumer gates."""
    text = (SCENE / "Resources/Textures/SceneBaseImageTextureLoad.swift").read_text()
    signature = "enum SceneOrdinaryVideoFrameReadiness:"
    if text.count(signature) != 1:
        raise RuntimeError("ordinary video readiness declaration changed")
    output = directory / "SceneOrdinaryVideoFrameReadiness.swift"
    output.write_text(declaration(text, signature) + "\n")
    return output
