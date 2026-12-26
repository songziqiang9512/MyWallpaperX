"""Actual shared image service, disk publication, ImageIO and playback intent.

Source, cookie preparation, credential, file transfer and thumbnail leaves are
controlled; the actual shared network lifetime is compiled unchanged.
Every Swift input is frozen before compilation so a concurrent product edit does
not alter the running harness. No App, WebView, network, keychain or user media.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(sys.platform == "darwin", "ImageIO and Combine require macOS")
class OnlineImageLibraryTests(unittest.TestCase):
    def test_async_consumers_queue_publication_and_playback_intent(self):
        paths = [
            "MyWallpaperX/Models/WallpaperReference.swift",
            "MyWallpaperX/Models/DownloadTask.swift",
            "MyWallpaperX/Models/WallpaperContent.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageModels.swift",
            "MyWallpaperX/Modules/Wallhaven/Core/WallhavenDTO.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageContentProjection.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageLibraryStore.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageLibrary.swift",
            "MyWallpaperX/Core/Networking/WallpaperNetworkSession.swift",
            "MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift",
            "script/tests/fixtures/library/OnlineImageLibraryHarness.swift",
            "script/tests/fixtures/library/OnlineImageDownloadTransferChecks.swift",
            "script/tests/fixtures/library/OnlineImageLocalDiscoveryChecks.swift",
            "script/tests/fixtures/library/OnlineImageAccountMetadataChecks.swift",
            "script/tests/fixtures/library/OnlineImageOriginalCacheChecks.swift",
        ]
        with tempfile.TemporaryDirectory(prefix="mwx-online-image-service-", dir="/private/tmp") as directory:
            work = Path(directory)
            sources = work / "sources"; sources.mkdir()
            identities = {}
            frozen = []
            for path in paths:
                data = (ROOT / path).read_bytes()
                identities[path] = hashlib.sha256(data).hexdigest()
                if path.endswith("/OnlineImageLibrary.swift"):
                    copy_leaf = b"try FileManager.default.copyItem(at: cachedURL, to: staging)"
                    self.assertEqual(data.count(copy_leaf), 1)
                    data = data.replace(copy_leaf, b"try OriginalCacheCopyProbe.shared.copyItem(at: cachedURL, to: staging)")
                    local_delivery = b"                self?.accept(try await store.load([source]))"
                    self.assertEqual(data.count(local_delivery), 1)
                    data = data.replace(local_delivery,
                        b"                let loaded = try await store.load([source])\n"
                        b"                await OnlineImageLocalDeliveryProbe.shared.pause(source)\n"
                        b"                self?.accept(loaded)")
                if path.endswith("/OnlineImageLibraryStore.swift"):
                    scan = b"        do { entries = try FileManager.default.contentsOfDirectory(at: directory,"
                    read = b"        do { bytes = try Data(contentsOf: url) }"
                    self.assertEqual(data.count(scan), 1)
                    self.assertEqual(data.count(read), 1)
                    data = data.replace(scan, b"        OnlineImageLocalScanProbe.shared.pause(at: directory)\n" + scan)
                    data = data.replace(read, b"        OnlineImageLocalScanProbe.shared.recordIndex(url)\n" + read)
                target = sources / Path(path).name
                target.write_bytes(data)
                frozen.append(str(target))
            home = work / "home"; home.mkdir()
            temporary = work / "tmp"; temporary.mkdir()
            environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(temporary))
            binary = work / "checks"
            build = subprocess.run([
                "xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-target", "arm64-apple-macos26.0",
                "-warnings-as-errors", "-parse-as-library", *frozen,
                "-module-cache-path", str(work / "modules"), "-o", str(binary),
            ], capture_output=True, text=True, timeout=120, env=environment)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr + repr(identities))
            data = work / "data"; data.mkdir()
            run = subprocess.run([str(binary), str(data)], capture_output=True, text=True,
                                 timeout=60, env=environment)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr + repr(identities))
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 25)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))


if __name__ == "__main__":
    unittest.main()
