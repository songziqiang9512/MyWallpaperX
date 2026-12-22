"""Exercise real SIL JSON/header loading with delayed metadata completions."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.support.sil_unified_grid_fixture import assemble


ROOT = Path(__file__).resolve().parents[3]


def sil_metadata_cancellation_members(product):
    state = next((line for line in product.splitlines() if "private weak var metadataLoadCancellation:" in line), None)
    # Historical source overrides have no cancellation owner.
    if state is None:
        return ""
    return state + "\n" + declaration(product, "    nonisolated private final class MetadataLoadCancellation:")


class SILMetadataLoadingTests(unittest.TestCase):
    def test_initial_publication_and_safe_metadata_field_patches(self):
        product = (ROOT / "MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift").read_text()
        fixture = (ROOT / "script/tests/fixtures/library/SILMetadataLoadingHarness.swift").read_text()
        state = next(line for line in product.splitlines() if "private var metadataLoadGeneration:" in line)
        state += "\n" + declaration(product, "    nonisolated private struct MissingImageDimensions:")
        state += "\n" + sil_metadata_cancellation_members(product)
        load = declaration(product, "    func load()")
        self.assertEqual(load.count("CGImageSourceCreateWithURL"), 1)
        load = load.replace("CGImageSourceCreateWithURL", "ProbeImageSourceCreateWithURL")
        properties = "CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]"
        self.assertEqual(load.count(properties), 1)
        load = load.replace(properties, "ProbeImageSourceCopyPropertiesAtIndex(src)")
        callback = "DispatchQueue.main.async { [weak self, updates] in"
        self.assertEqual(load.count(callback), 1)
        load = load.replace(callback, callback + "\n                appliedBatches += 1")
        utility = "DispatchQueue.global(qos: .utility).async { [weak self, missing] in"
        self.assertEqual(load.count(utility), 1)
        # Only the header leaf is held. A main-queue sentinel follows the actual
        # utility batch and its product field-patch callback, including failure.
        load = load.replace(utility, utility + "\n            defer { DispatchQueue.main.async { completedBatches += 1 } }")
        save = declaration(product, "    func save()")
        opening = save.index("{")
        save = save[:opening + 1] + "\n        saves += 1; saveThreads.append(Thread.isMainThread)" + save[opening + 1:]
        # Exercise the launch path with the same initializer and an isolated support directory.
        initializer = declaration(product, "    private init()")
        initializer = "    init(appSupport: URL) {\n" + initializer[initializer.index("        try? FileManager.default.createDirectory"):]
        methods = "\n".join([initializer, load, save, declaration(product, "    func persistWallpaperMetadata("),
                             declaration(product, "    func invalidatePendingMetadataLoad()"),
                             declaration(product, "    private func applyLoadedImageDimensions(")])
        reset = (ROOT / "MyWallpaperX/Modules/VideoLibrary/Core/WallpaperManager+Persistence.swift").read_text()
        reset = declaration(reset, "    func resetToFreshInstallState()")
        self.assertLess(reset.index("sil.invalidatePendingMetadataLoad()"), reset.index("sil.wallpapers.removeAll()"))
        source = fixture.replace("// PRODUCTION_MODEL", "")
        source = source.replace("// PRODUCTION_STATE", state).replace("// PRODUCTION_METHODS", methods)
        with tempfile.TemporaryDirectory(prefix="mwx-sil-metadata-", dir="/private/tmp") as directory:
            work = Path(directory)
            dependencies, originals = assemble(work, count_layout=True, count_collection=True, observe_configures=True)
            originals += [Path(__file__).resolve(), ROOT / "script/tests/fixtures/library/SILMetadataLoadingHarness.swift"]
            hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in originals}
            swift = work / "Checks.swift"
            swift.write_text(source)
            binary = work / "checks"
            build = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-default-isolation", "MainActor",
                                    "-parse-as-library", *map(str, dependencies), str(swift), "-module-cache-path", str(work / "modules"),
                                    "-o", str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / "home"
            home.mkdir()
            run = subprocess.run([str(binary), str(work / "fixtures")],
                                 env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                                 capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 12)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertTrue(passed, run.stdout + run.stderr)
            self.assertEqual(hashes, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in originals})


if __name__ == "__main__":
    unittest.main()
