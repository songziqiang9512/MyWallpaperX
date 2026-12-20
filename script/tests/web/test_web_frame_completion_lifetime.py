"""Run real D5 delivery and registration callbacks with controlled late WebKit replies."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method
from script.tests.web.test_web_compat_parity import source_block

ROOT = Path(__file__).resolve().parents[3]
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host"
MEDIA = ROOT / "MyWallpaperX/Core/Playback/SystemMedia"
FIXTURE = ROOT / "script/tests/fixtures/web/WebFrameCompletionLifetimeChecks.swift"


class WebFrameCompletionLifetimeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        registry = (HOST / "WebWallpaperFrameEndpointRegistry.swift").read_text()
        system_media = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+SystemMedia.swift").read_text()
        lifecycle = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+Lifecycle.swift").read_text()
        reply = (HOST / "DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift").read_text()
        sources = [
            "@MainActor\n" + source_block(registry, "final class WebWallpaperSpectrumPush"),
            "@MainActor\n" + source_block(registry, "final class WebWallpaperFrameEndpointRegistry"),
            "enum SystemMediaSnapshotStore {\n"
            + source_block((MEDIA / "SystemMediaSnapshotStore.swift").read_text(), "struct Snapshot:") + "\n}",
        ]
        methods = "\n".join([
            *(method(system_media, marker) for marker in (
                "func receiveSystemMediaSnapshot(", "func isSystemMediaEndpointCurrent(",
                "func deliverSystemMedia(", "static func systemMediaPayload(",
                "private static func systemMediaCSSColor(")),
            method(lifecycle, "func handleFrameEndpointHello("),
            method(reply, "func sequencedPushScript("),
        ])
        with tempfile.TemporaryDirectory(prefix="mwx-web-frame-completion-") as temporary:
            generated = Path(temporary) / "Harness.swift"
            binary = Path(temporary) / "harness"
            generated.write_text(FIXTURE.read_text().replace("// PRODUCTION_METHODS", methods)
                                 + "\n" + "\n".join(sources))
            compiler = ["swiftc"] if sys.platform.startswith("linux") else ["xcrun", "swiftc"]
            compiled = subprocess.run([
                *compiler, "-parse-as-library", "-D", "DEBUG", str(generated),
                str(HOST.parent / "Support/WebWallpaperHostSupport.swift"),
                str(MEDIA / "SystemMediaSnapshot.swift"), "-o", str(binary),
            ], capture_output=True, text=True, timeout=90)
            if compiled.returncode:
                raise AssertionError(compiled.stderr)
            cls.results = {
                name: subprocess.run([str(binary), name], capture_output=True, text=True, timeout=20)
                for name in ("media-sent", "media-retired", "hello", "palette")
            }

    def scenario(self, name):
        result = self.results[name]
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"web-frame-completion-pass: {name}", result.stdout)

    def test_already_encoded_publication_does_not_wait_for_ack(self):
        self.scenario("media-sent")

    def test_retired_media_route_releases_its_pending_publication(self):
        self.scenario("media-retired")

    def test_hello_ack_uses_only_the_current_live_route(self):
        self.scenario("hello")

    def test_artwork_payload_preserves_all_five_exact_css_colors(self):
        self.scenario("palette")
