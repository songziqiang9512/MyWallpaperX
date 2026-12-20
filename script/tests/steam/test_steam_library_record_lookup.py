"""Exercise the actual byte-exact Steam library lookup on the prefetched owner."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / "MyWallpaperX"
CORE = APP / "Modules/SteamWorkshop/Core"
ADAPTER = APP / "App/Library/WallpaperLibraryCellAdapter.swift"
ACCESSOR = "    func libraryDownloadRecord("
SOURCE_MARK = "    private var gridDownloadPositions:"


def source(service, adapter):
    positions = service[service.index(SOURCE_MARK):service.index("    var removingDownloadIDs:")]
    positions = positions.replace("@Published var downloads", "var downloads")
    # Track the real index budget and count genuine fallback calls without replacing either search.
    mark = "        return reference.firstMatchingSource(in: downloads, id: { $0.id })"
    fallback = "        fallbacks += 1"
    if ACCESSOR in positions:
        if positions.count(mark) != 1:
            raise AssertionError("Workshop fallback could not be instrumented")
        positions = positions.replace(mark, fallback + "\n" + mark, 1)
    else:
        legacy = declaration(adapter, "    private func resolveSource(")
        line = next(row for row in legacy.splitlines() if "case .steamWorkshop:" in row)
        old_call = line.split("return ", 1)[1].split(".map(Source.steam)", 1)[0]
        if not old_call.startswith("reference.firstMatchingSource(in: steam.downloads,"):
            raise AssertionError("Historical grid does not own the direct Workshop lookup")
        positions += "\n    func libraryDownloadRecord(for reference: WallpaperReference) -> SteamWorkshopDownloadRecord? {\n"
        positions += fallback + "\n        return " + old_call.replace("steam.downloads", "downloads", 1) + "\n    }"
        # Observe the historical grid at its original fallback call.
        adapter = adapter.replace(old_call, "steam.libraryDownloadRecord(for: reference)", 1)
    cold = declaration((CORE / "Downloads/SteamWorkshopService+DownloadAccessors.swift").read_text(), "    func latestDownloadRecord(")
    fixture = (ROOT / "script/tests/fixtures/steam/SteamLibraryRecordLookupHarness.swift").read_text()
    return (fixture.replace("// WORKSHOP_LOOKUP_OWNER", positions + "\n" + cold)
            .replace("// MIXED_CARD_LOOKUP", declaration(adapter, "    private func resolveSource(")))


class SteamLibraryRecordLookupTests(unittest.TestCase):
    def test_current_installed_identity_and_warm_probe_do_not_require_a_new_index(self):
        compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not compiler:
            self.skipTest("Swift 6.2 or later required")
        dependency = (APP / "Modules/SteamWorkshop/Web/Core/SteamWorkshopWebValidationModels.swift").read_text()
        with tempfile.TemporaryDirectory(prefix="mwx-library-steam-record-") as directory:
            tmp = Path(directory)
            harness = tmp / "Harness.swift"
            service_path = CORE / "SteamWorkshopService.swift"
            variants = [("current", service_path.read_text(), ADAPTER.read_text(), 0)]
            if parent := os.getenv("MWX_STEAM_LIBRARY_LOOKUP_COMPARE_WITH"):
                def read_parent(path):
                    return subprocess.check_output(["git", "show", f"{parent}:{path.relative_to(ROOT)}"],
                                                   cwd=ROOT, text=True)
                historical = read_parent(service_path)
                old_fallback = 0 if ACCESSOR in historical else 1
                variants.append(("parent", historical, read_parent(ADAPTER), old_fallback))
            leaf = tmp / "Dependency.swift"
            leaf.write_text("import Foundation\n" + declaration(
                dependency, "nonisolated enum SteamWorkshopWebDependencyStatus:"))
            output = tmp / "checks"
            for version, service, adapter, warm_fallback in variants:
                harness.write_text(source(service, adapter))
                for mode in ("-Onone", "-O"):
                    with self.subTest(version=version, mode=mode):
                        built = subprocess.run([compiler, mode, "-j", "1", "-swift-version", "5", "-default-isolation", "MainActor",
                            "-warnings-as-errors", "-parse-as-library", str(harness), str(leaf), str(CORE / "SteamWorkshopModels.swift"),
                            str(APP / "Models/WallpaperReference.swift"), "-o", str(output)],
                            capture_output=True, text=True, timeout=120)
                        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                        run = subprocess.run([str(output)], capture_output=True, text=True, timeout=30)
                        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                        self.assertEqual(run.stdout.strip(), f"checks=37 positive warmFallback={warm_fallback}")
                        print(version, mode, run.stdout.strip())


if __name__ == "__main__":
    unittest.main()
