"""Run the live protection gathers, without mocking their pin-set decisions."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
TARGET = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets"
FIXTURE = ROOT / "script/tests/fixtures/scene/graph/SceneProtectedReservationHarness.swift"


def segment(source: str, beginning: str, ending: str) -> str:
    start = source.index(beginning)
    return source[start:source.index(ending, start)]


class SceneReservationProtectedGenerationsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_all_six_producers_are_preserved_through_recovery_admission_and_finalization(self):
        batch = (TARGET / "SceneOffscreenTextureAllocationCache+Batch.swift").read_text()
        admission = (TARGET / "SceneOffscreenTextureAllocationCache+PreparationAdmission.swift").read_text()
        model = segment(batch, "nonisolated struct SceneLayerGraphAllocationReservation {",
                        "\nnonisolated extension SceneOffscreenTextureAllocationCache {")
        recovery = segment(batch, "        for value in reservations {", "\n        return true")
        admitted = segment(admission, "                rebased.append(.init(",
                           "\n            }\n            for generation in protected {")
        projector = next(index for index, line in enumerate(admitted.splitlines())
                         if line.lstrip().startswith(("protected.formUnion(", "reservation.forEachProtectedGeneration")))
        admitted = "\n".join(admitted.splitlines()[projector:])
        finalized = segment(admission, "            let original = input.reservation\n            let",
                            "            if original.cachedAllocation == nil && original.reusableAllocation == nil {")
        finalized = finalized[finalized.index("\n"):]
        harness = (FIXTURE.read_text().replace("/* ACTUAL_RESERVATION */", model)
                   .replace("/* RECOVERY_PROJECTION */", recovery)
                   .replace("/* ADMISSION_PROJECTION */", admitted)
                   .replace("/* FINALIZATION_PROJECTION */", finalized))
        with tempfile.TemporaryDirectory(prefix="mwx-reservation-protected-") as tmp:
            directory = Path(tmp)
            fixture = directory / "Harness.swift"
            fixture.write_text(harness)
            binary = directory / "check"
            compiled = subprocess.run(["swiftc", "-parse-as-library", str(fixture), "-o", str(binary)],
                                      capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(run.stdout.strip(), "residency protected generations exact 4608")
