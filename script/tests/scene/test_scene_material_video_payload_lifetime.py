"""Exercise the actual successful compressed-byte handoff with controlled AV ownership."""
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
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"


class SceneMaterialVideoPayloadLifetimeTests(unittest.TestCase):
    def test_surface_install_releases_only_successfully_transferred_media(self):
        fixture = ROOT / "script/tests/fixtures/scene/material/SceneMaterialVideoPayloadLifetime.swift"
        loader = (SCENE / "Resources/Textures/SceneTextureLoader.swift").read_text()
        catalog = (SCENE / "Resources/Textures/SceneMaterialAssetTextureCatalog.swift").read_text()
        registry = (SCENE / "Resources/Providers/SceneVideoTextureSourceRegistry.swift").read_text()
        session = (SCENE / "Runtime/Session/SceneDesktopWallpaperSession+SurfacePreparation.swift").read_text()
        declaration = function_body(loader, "nonisolated struct VideoSourceDeclaration")
        release = "func releaseVideoPayloads(for identities: some Sequence<SceneAssetTextureIdentity>)"
        acquire = registry[registry.index("    func source(\n        declaration:"):]
        acquire = acquire[:acquire.index(" throws -> SceneVideoTextureSource?") + len(" throws -> SceneVideoTextureSource?")]
        handoff = session[session.index("    private func prepareMaterialVideoSources("):]
        handoff = handoff[:handoff.index(" {")].replace("private ", "")
        payload = registry.split("mp4PayloadData: ", 1)[1].split(", isWebM:", 1)[0]
        source = fixture.read_text()
        for marker, method in {
            "LOAD_DECLARATION_FROM_PRODUCT": "struct VideoSourceDeclaration " + declaration,
            "RELEASE_PAYLOAD_FROM_PRODUCT": release + " " + function_body(catalog, release),
            "DECLARATION_ENTRY_FROM_PRODUCT": acquire + " " + function_body(registry, acquire),
            "PREPARE_FROM_PRODUCT": handoff + " " + function_body(session, "private func prepareMaterialVideoSources("),
            "READ_PAYLOAD_FROM_PRODUCT": f"let payload = {payload}",
        }.items():
            source = source.replace("// " + marker, method)
        compiler = [os.environ["SWIFTC"]] if "SWIFTC" in os.environ else (
            ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"]
        )
        with tempfile.TemporaryDirectory(prefix="mwx-material-video-payload-") as directory:
            swift = Path(directory) / "Fixture.swift"
            binary = Path(directory) / "fixture"
            def run(text, mode):
                swift.write_text(text)
                built = subprocess.run([*compiler, mode, "-parse-as-library", "-warnings-as-errors",
                    str(swift), "-o", str(binary)], capture_output=True, text=True, timeout=60)
                self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                result = subprocess.run([binary], capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                return json.loads(result.stdout)

            # Remove only the handoff to reproduce the old catalog retaining
            # the same compressed Data, without swapping parser/decoder facts.
            handoff_call = "catalog.releaseVideoPayloads(for: assetVideoSources.keys)"
            self.assertEqual(source.count(handoff_call), 1)
            no_release = source.replace(handoff_call, "")
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    checks = run(source, mode)
                    self.assertEqual(len(checks), 11)
                    self.assertFalse([name for name, passed in checks.items() if not passed], checks)
                    retained = run(no_release, mode)
                    self.assertEqual(set(checks), set(retained))
                    self.assertEqual({name for name, passed in retained.items() if not passed}, {
                        "successfulMP4BytesActuallyDeallocated", "webmDeallocatesWhenWriterFinishes",
                        "successfulRetryReleasesItsPayload", "exactRevisionRereadsOnlyIfNewSourceActuallyNeeded",
                        "unexpectedCodecCannotReplacePreparedContract",
                    })
                    print(f"{mode}: 11 checks; 29 MiB synthetic Data freed; 5 no-release controls fail")

    def test_retirement_joins_the_registered_webm_worker(self):
        """Real worker/registry/Session/Host bodies with controlled native leaves."""
        fixture = (ROOT / "script/tests/fixtures/scene/SceneWebMPayloadRetirement.swift").read_text()
        providers = SCENE / "Resources/Providers"
        runtime = SCENE / "Runtime/Session"
        products = (
            providers / "SceneVideoTextureSource.swift",
            providers / "SceneVideoTextureSourceRegistry.swift",
            runtime / "SceneDesktopWallpaperSession.swift",
            runtime / "SceneDesktopWallpaperSession+Shutdown.swift",
            runtime / "SceneDesktopWallpaperHost+Activation.swift",
        )

        def declaration(source, start):
            position = source.index(start)
            body = function_body(source, start)
            return source[position:source.index("{", position)] + body

        drain = "private let webMPayloadDrain: DispatchGroup?"

        def assemble(video, registry, session, shutdown, host):
            bind = session[session.index("videoTextureSourceRegistry = SceneVideoTextureSourceRegistry("):]
            bind = bind[:bind.index("\n        )") + len("\n        )")]
            payload_entry = declaration(registry,
                "private func source(\n        sourceKey: SceneTextureLoader.SourceKey,\n        owner: SceneVideoTexturePlaybackOwner,\n        layerID: Int? = nil,\n        cacheDirectory: URL,")
            setup = {
                "PAYLOAD_INITIALIZER": declaration(video, "convenience init?("),
                "PREPARE_WEBM": declaration(video, "private func prepareWebMPayload("),
                "PREPARE_ITEM": declaration(video, "private func prepareItem("),
                "STOP_SOURCE": declaration(video, "func stop()"),
                "REGISTRY_DRAIN": drain if drain in registry else "",
                "SOURCE_DRAIN_ARG": "\n".join(
                    line.strip() for line in payload_entry.splitlines()
                    if line.strip().startswith("webMPayloadDrain:")
                ),
                "INIT_REGISTRY": declaration(registry, "init(\n        epoch: UInt64,"),
                "SOURCE_REGISTRY": declaration(registry, "private func source(\n        sourceKey: SceneTextureLoader.SourceKey,\n        owner: SceneVideoTexturePlaybackOwner,\n        layerID: Int? = nil,\n        device: MTLDevice,\n        makeSource:"),
                "STOP_REGISTRY": declaration(registry, "func stop()"),
                "SESSION_DRAIN": declaration(shutdown, "func stopAndDrainGPU("),
                "SESSION_FINISH": declaration(shutdown, "private func finishDrain("),
                "HOST_RETIRE": declaration(host, "func retire(_ session:"),
                "HOST_RELEASE": declaration(host, "func whenRequestResourcesReleased("),
            }
            source = fixture.replace("/* SESSION_BIND */", bind)
            for marker, value in setup.items():
                source = source.replace("// " + marker, value)
            return source

        source = assemble(*(path.read_text() for path in products))
        compare = os.environ.get("MWX_WEBM_RETIREMENT_COMPARE_WITH")
        if compare:
            before = assemble(*(subprocess.check_output(["git", "show",
                f"{compare}:{path.relative_to(ROOT)}"], cwd=ROOT, text=True) for path in products))
        else:
            before = source.replace("drain?.enter()", "").replace("drain?.leave()", "")
        compiler = [os.environ["SWIFTC"]] if "SWIFTC" in os.environ else (
            ["xcrun", "swiftc"] if sys.platform == "darwin" else [shutil.which("swiftc") or "swiftc"]
        )
        with tempfile.TemporaryDirectory(prefix="mwx-webm-retirement-") as directory:
            swift = Path(directory) / "Fixture.swift"
            binary = Path(directory) / "fixture"

            def run(text, mode):
                swift.write_text(text)
                compiled = subprocess.run([*compiler, mode, "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-warnings-as-errors", str(swift), "-o", str(binary)],
                    capture_output=True, text=True, timeout=60)
                self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
                executed = subprocess.run([binary], capture_output=True, text=True, timeout=15)
                self.assertEqual(executed.returncode, 0, executed.stdout + executed.stderr)
                return json.loads(executed.stdout)

            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    checks = run(source, mode)
                    self.assertEqual(len(checks), 18)
                    self.assertFalse([name for name, passed in checks.items() if not passed], checks)
                    premature = run(before, mode)
                    self.assertEqual(set(checks), set(premature))
                    self.assertEqual({name for name, passed in premature.items() if not passed}, {
                        "RemuxReceiptWaitsForWorker", "PublishingReceiptWaitsForWorker",
                    })
                    print(f"{mode}: {len(checks)} checks; 2 premature-release controls fail")
