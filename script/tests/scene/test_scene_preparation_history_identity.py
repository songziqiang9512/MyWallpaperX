"""Execute the production-history receipt and ordered-selection comparators."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / (
    "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/"
    "SceneOffscreenTextureAllocationCache+PreparationAdmission.swift"
)
FIXTURE = Path(__file__).resolve().parents[1] / "fixtures/scene/ScenePreparationHistoryIdentityHarness.swift"


class ScenePreparationHistoryIdentityTests(unittest.TestCase):
    def check_mode(self, mode: str) -> None:
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("    static func historyCopiesMatch(")
        end = source.index("    fileprivate func finalizePreparation(", start)
        fixture = FIXTURE.read_text(encoding="utf-8")
        rendered = fixture.replace("/* CODE */", source[start:end])
        with tempfile.TemporaryDirectory(prefix="mwx-scene-history-identity-") as temp:
            root = Path(temp)
            main = root / "main.swift"
            binary = root / "identity"
            main.write_text(rendered, encoding="utf-8")
            build = subprocess.run(
                [compiler, "-swift-version", "6", mode, str(main), "-o", str(binary)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_receipts_and_input_order_unoptimized(self) -> None:
        self.check_mode("-Onone")

    def test_receipts_and_input_order_optimized(self) -> None:
        self.check_mode("-O")
