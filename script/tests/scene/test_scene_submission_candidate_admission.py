"""Compile the actual CPU admission and tail projection in both Swift modes."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PRODUCT = ROOT / (
    "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/"
    "SceneResolvedMaterialSubmissionCoordinator+FrameCommit.swift"
)
FIXTURE = Path(__file__).resolve().parents[1] / "fixtures/scene/SceneSubmissionCandidateAdmissionHarness.swift"


TAIL_PRODUCT = PRODUCT.with_name("SceneResolvedMaterialSubmissionCoordinator+Lifecycle.swift")
TAIL_FIXTURE = FIXTURE.with_name("SceneSubmissionTailReceiptHarness.swift")


class SceneSubmissionCandidateAdmissionTests(unittest.TestCase):
    def check_mode(self, mode: str, *, tails: bool = False) -> None:
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        if tails:
            product = TAIL_PRODUCT.read_text(encoding="utf-8")
            start = product.index("    func historyPinMatches(")
            end = product.index("    func mappingGenerationLocked(", start)
            fixture = TAIL_FIXTURE.read_text(encoding="utf-8")
            source = fixture.replace("/* RECEIPT_VALIDATION */", "\n" + product[start:end])
        else:
            product = PRODUCT.read_text(encoding="utf-8")
            start = product.index("    func candidateIsCommitReadyLocked(")
            end = product.index("    /// Installed before the first allocation", start)
            fixture = FIXTURE.read_text(encoding="utf-8")
            source = fixture.replace("/* CANDIDATE */", "\n" + product[start:end])
        with tempfile.TemporaryDirectory(prefix="mwx-scene-candidate-") as directory:
            scratch = Path(directory)
            main = scratch / "main.swift"
            main.write_text(source, encoding="utf-8")
            binary = scratch / "candidate"
            build = subprocess.run(
                [compiler, "-swift-version", "6", mode, str(main), "-o", str(binary)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run(
                [str(binary)], capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_submission_authority_unoptimized(self) -> None:
        self.check_mode("-Onone")

    def test_submission_authority_optimized(self) -> None:
        self.check_mode("-O")

    def test_history_and_transition_receipts_unoptimized(self) -> None:
        self.check_mode("-Onone", tails=True)

    def test_history_and_transition_receipts_optimized(self) -> None:
        self.check_mode("-O", tails=True)
