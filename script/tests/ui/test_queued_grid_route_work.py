"""Hold a native batch and run the actual grid's route/update admission."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
GRID = "MyWallpaperX/Shell/WallpaperLibraryGridController.swift"
FIXTURE = "script/tests/fixtures/ui/QueuedGridRouteWorkHarness.swift"
MODELS = ["MyWallpaperX/Models/" + name for name in
          ("WallpaperReference.swift", "WallpaperLibraryPage.swift", "WallpaperContent.swift")]
PARENT_EXTRA_WORK = {"supersededForeignRequestsDoNoPositionsOrAdapterWork",
                     "resetThatDoesNotKeepCellsSkipsReplacementChecks"}


def source(grid, template):
    prefix = declaration(grid, "    func update(page:").split("        if orderChanged { lastViewportOffsetY", 1)[0]
    # The continuing arm is the inert native sink, not an alternate queue.
    prefix += """
        self.items = items
        self.page = page
        self.selection = selection
        traceApplied(page, items, selection, resetScroll, scrollAnchor, scrollOffset, scrollAtTop)
        onApplied?()
    }
"""
    positions = declaration(grid, "    private static func positions(in rows:")
    declaration_line = positions.splitlines()[0]
    positions = positions.replace(declaration_line, declaration_line + chr(10) + "        indexBuilds += 1", 1)
    positions = positions.replace("        Dictionary(", "        return Dictionary(", 1)
    return template.replace("// ACTUAL_PREFIX", prefix).replace("// PRODUCTION_POSITIONS", positions)


class QueuedGridRouteWorkTests(unittest.TestCase):
    def test_only_same_grid_can_request_its_current_card_replacement(self):
        compiler = os.getenv("SWIFTC") or shutil.which("swiftc")
        if not compiler:
            self.skipTest("Requires Swift 6.2+")
        paths = [GRID, FIXTURE, *MODELS]
        materials = {path: (ROOT / path).read_bytes() for path in paths}
        def text(path):
            return materials[path].decode()
        versions = [(None, text(GRID))]
        if parent := os.getenv("MWX_QUEUED_GRID_ROUTE_COMPARE_WITH"):
            versions.append((parent, subprocess.check_output(["git", "show", f"{parent}:{GRID}"], cwd=ROOT, text=True)))
        with tempfile.TemporaryDirectory(prefix="mwx-queued-grid-route-") as directory:
            work = Path(directory)
            swift = work / "Harness.swift"
            binary = work / "Harness"
            for version, native in versions:
                swift.write_text(source(native, text(FIXTURE)))
                for mode in ("-Onone", "-O"):
                    with self.subTest(parent=version, mode=mode):
                        built = subprocess.run([compiler, mode, "-j", "1", "-swift-version", "5", "-warnings-as-errors",
                            "-default-isolation", "MainActor", "-parse-as-library", str(swift),
                            *map(str, [ROOT / path for path in MODELS]), "-o", str(binary)], capture_output=True, text=True, timeout=120)
                        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
                        self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
                        report = json.loads(ran.stdout)
                        checks = report["checks"]
                        self.assertEqual(len(checks), 14, checks)
                        failed = {label for label, ok in checks.items() if not ok}
                        self.assertEqual(failed, PARENT_EXTRA_WORK if version else set(), checks)
                        print("parent" if version else "candidate", mode, report)
        self.assertEqual(materials, {path: (ROOT / path).read_bytes() for path in paths})


if __name__ == "__main__":
    unittest.main()
