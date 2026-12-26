"""Real cache leases and maintenance, with fixture-only clocks for disk trim and coordinator failures."""
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

from script.tests.ui.test_thumbnail_return_reuse import SWIFT_ISOLATION_FLAGS

ROOT = pathlib.Path(__file__).resolve().parents[3]


class ThumbnailCacheLeaseTests(unittest.TestCase):
    def test_shared_consumer_cancellation_and_network_slots(self):
        with tempfile.TemporaryDirectory(prefix="mwx-thumbnail-leases-", dir="/private/tmp") as temporary:
            work = pathlib.Path(temporary)
            core = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core"
            sources = [ROOT / "MyWallpaperX/Core/Thumbnails/GridThumbnailDecoder.swift", ROOT / "MyWallpaperX/Core/Thumbnails/DecodedThumbnailMemoryCache.swift", pathlib.Path(os.environ.get("MWX_THUMBNAIL_CACHE_SOURCE", ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift")),
                core / "Preview/SteamWorkshopPreviewRequestCoordinator.swift", core / "Preview/SteamWorkshopPreviewImageSupport.swift", core / "Preview/SteamWorkshopPreviewSource.swift", core / "SteamWorkshopModels.swift",
                ROOT / "script/tests/fixtures/steam/SteamThumbnailLeaseChecks.swift"]
            sources.append(ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift")
            cache = sources[2]
            source = cache.read_text()
            self.assertEqual(source.count("ContinuousClock.now"), 1)
            observed_cache = work / cache.name
            observed_cache.write_text(source.replace("ContinuousClock.now", "TrimLeaseClock.now"))
            sources[2] = observed_cache
            coordinator = core / "Preview/SteamWorkshopPreviewRequestCoordinator.swift"
            source = coordinator.read_text()
            self.assertEqual(source.count("Date()"), 3)
            self.assertEqual(source.count(".timeIntervalSinceNow"), 1)
            observed = work / coordinator.name
            observed.write_text(source.replace("Date()", "LeaseClock.now")
                .replace(".timeIntervalSinceNow", ".timeIntervalSince(LeaseClock.now)"))
            sources[sources.index(coordinator)] = observed
            stub = work / "Dependencies.swift"
            stub.write_text("nonisolated enum SteamWorkshopWebDependencyStatus: Equatable, Codable { case none, available(itemID: String), missing(itemID: String) }\n")
            sources.append(stub)
            binary = work / "leases"
            build = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library", *map(str, sources),
                "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=120)
            if proof := os.environ.get("MWX_LEASE_PROOF_DIR"):
                target = pathlib.Path(proof); target.mkdir(parents=True, exist_ok=True)
                (target / "build.log").write_text(build.stdout + build.stderr)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            self.assertNotIn("warning:", build.stderr, build.stdout + build.stderr)
            home = work / "home"
            home.mkdir()
            retired_cache = home / "Library/Application Support/MyWallpaperX/thumbnails"
            retired_cache.mkdir(parents=True)
            sentinel = retired_cache / "untouched-cache"
            sentinel.write_bytes(b"retired cache is outside the current owner")
            result = subprocess.run([str(binary)], env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                capture_output=True, text=True, timeout=45)
            if proof := os.environ.get("MWX_LEASE_PROOF_DIR"):
                target = pathlib.Path(proof)
                (target / "runtime.log").write_text(result.stderr)
                (target / "stdout.log").write_text(result.stdout)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(sentinel.read_bytes(), b"retired cache is outside the current owner")
            self.assertTrue((home / "Library/Caches/MyWallpaperX/thumbnails").is_dir())
            checks = json.loads(result.stdout)
            counts = [json.loads(line.removeprefix("Lease request counts: "))
                for line in result.stderr.splitlines() if line.startswith("Lease request counts: ")]
            self.assertEqual(len(counts), 1, result.stderr)
            print(json.dumps({"requestCounts": counts[0]}, sort_keys=True))
            if proof := os.environ.get("MWX_LEASE_PROOF_DIR"):
                target = pathlib.Path(proof)
                target.mkdir(parents=True, exist_ok=True)
                (target / "checks.json").write_text(json.dumps(checks, indent=2) + "\n")
                (target / "runtime.log").write_text(result.stderr)
                (target / "stdout.log").write_text(result.stdout)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertTrue(passed)
            self.assertTrue(checks)


if __name__ == "__main__":
    unittest.main()
