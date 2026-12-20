"""Keep pending managed artwork bytes bounded during a real blocked GCD queue."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from script.tests.scene.test_scene_wallpaper_async_launch import function_body

ROOT = Path(__file__).resolve().parents[3]
STORE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Providers/SceneMediaThumbnailTextureStore.swift"
INBOX = ROOT / "MyWallpaperX/Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift"
FIXTURE = ROOT / "script/tests/fixtures/scene/SceneMediaThumbnailQueueRetention.swift"


class SceneMediaThumbnailQueueRetentionTests(unittest.TestCase):
    def test_running_and_latest_only_hold_cover_data(self):
        alternate = os.environ.get("MWX_ARTWORK_NEGATIVE_SOURCE")
        store = (Path(alternate) if alternate else STORE).read_text()
        source = FIXTURE.read_text()
        declarations = {
            "ACTUAL_MEDIA_SNAPSHOT": (
                "struct Snapshot: Equatable, Codable, Sendable", INBOX.read_text(), "enum SystemMediaSnapshotStore"),
            "ACTUAL_DECODE_REQUEST": ("nonisolated private final class DecodeRequest: @unchecked Sendable", store, None),
            "ACTUAL_CONTENT_AVAILABILITY": ("nonisolated private enum ContentAvailability", store, None),
            "ACTUAL_UPDATE": ("func update(from input: SceneMediaThumbnailInbox.Snapshot)", store, None),
            "ACTUAL_CANCEL_AND_DRAIN": ("func cancelAndDrain(completion: @escaping @Sendable () -> Void)", store, None),
            "ACTUAL_SHOULD_CONTINUE": ("private func shouldContinue(_ request: DecodeRequest) -> Bool", store, None),
        }
        for marker, (signature, product, enclosure) in declarations.items():
            declaration = signature.replace("nonisolated private ", "").removeprefix("private ")
            declaration += " " + function_body(product, signature)
            if enclosure:
                declaration = f"{enclosure} {{ {declaration} }}"
            source = source.replace("// " + marker, declaration)
        compiler = [os.environ["SWIFTC"]] if "SWIFTC" in os.environ else (
            ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"]
        )
        with tempfile.TemporaryDirectory(prefix="mwx-media-queue-retention-") as directory:
            swift = Path(directory) / "Fixture.swift"
            binary = Path(directory) / "fixture"
            swift.write_text(source)
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    built = subprocess.run([*compiler, mode, "-parse-as-library", "-warnings-as-errors",
                        str(swift), "-o", str(binary)], capture_output=True, text=True, timeout=60)
                    self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                    result = subprocess.run([binary], capture_output=True, text=True, timeout=35)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    checks = json.loads(result.stdout)
                    self.assertEqual(len(checks), 14)
                    failed = {key for key, passed in checks.items() if not passed}
                    expected = {"obsoleteCoverBytesFreedWhileWorkerIsBlocked",
                                "cancelDiscardsQueuedLatestBeforeActualDecoderReturns",
                                "clearReplacesAndReleasesQueuedCover",
                                "metadataCancelsPendingPayloadWithoutWaitingForQueue"} if alternate else set()
                    self.assertEqual(failed, expected, checks)
                    print(mode, "old retained-byte failures" if alternate else "current true checks",
                          sorted(failed) if alternate else len(checks))
