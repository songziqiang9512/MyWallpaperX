"""Real browse session and source queries with controlled response delivery.

No App, windows, network, credentials or user media. Inputs are frozen before
compilation. A same-file fixture extension advances the age of checkedAt in the frozen Session
copy; every product method remains unchanged. This permits a stale-cache case
without a five-minute wait or a product-only test seam.
Both sources use the actual typed author identity and return through loaded or
inflight origins; only an explicit author refresh invalidates its ID snapshot.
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
from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.support.native_app_harness import prepare_native_app

ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(sys.platform == "darwin", "Combine requires macOS")
class OnlineImageBrowseTests(unittest.TestCase):
    def test_real_viewport_paginates_on_last_visible_and_recovers_after_scroll(self):
        controller = ROOT / "MyWallpaperX/Modules/OnlineImages/UI/OnlineImageBrowserController.swift"
        fixture = ROOT / "script/tests/fixtures/library/OnlineImagePagingViewportHarness.swift"
        text = controller.read_text()
        content = fixture.read_text()
        for marker, signature in (("REFRESH", "        grid.scrollView.onRefresh ="),
                                  ("SCROLL_SETTLED", "        grid.onScrollSettled ="),
                                  ("VIEWPORT", "    private func viewport("),
                                  ("PREFETCH_UPDATE", "    private func refreshPrefetch("),
                                  ("CANCEL_PREFETCH", "    private func cancelPrefetch("),
                                  ("FOOTER", "    private func footerText(")):
            content = content.replace("// PRODUCTION_" + marker, declaration(text, signature).replace("private func", "func"))
        provider = ROOT / "MyWallpaperX/Modules/StaticImageLibrary/UI/SILThumbnailProvider.swift"
        store = ROOT / "MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift"
        content = content.replace("// PRODUCTION_PREFETCH_RECORD", declaration(text, "    private final class Prefetch").replace("private ", ""))
        content = content.replace("// PRODUCTION_SIL_STORE", declaration(store.read_text(), "enum SILThumbnailStore"))
        scroll = ROOT / "MyWallpaperX/Shared/UI/WallpaperGridScrollView.swift"
        dependencies = [ROOT / "MyWallpaperX" / name for name in ("Core/Thumbnails/ThumbnailRequest.swift",
            "Core/Thumbnails/GridThumbnailDecoder.swift", "Core/Thumbnails/DecodedThumbnailMemoryCache.swift", "Core/Thumbnails/ThumbnailCache.swift")]
        identities = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in (controller, fixture, scroll, provider, store, *dependencies)}
        with tempfile.TemporaryDirectory(prefix="mwx-image-paging-", dir="/private/tmp") as directory:
            work = Path(directory); source = work / "Checks.swift"; source.write_text(content)
            binary = prepare_native_app(work, "OnlineImagePagingChecks")
            resources = binary.parents[1] / "Resources"; resources.mkdir()
            subprocess.run(["xcrun", "xcstringstool", "compile",
                            str(ROOT / "MyWallpaperX/Resources/Localizable.xcstrings"),
                            "--language", "zh-Hans", "--output-directory", str(resources)],
                           check=True, capture_output=True, timeout=30)
            built = subprocess.run(["xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors", "-parse-as-library",
                str(source), str(scroll), str(provider), *map(str, dependencies), "-module-cache-path", str(work / "modules"), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            home = work / "home"; home.mkdir()
            result = subprocess.run([str(binary), "-AppleLanguages", "(zh-Hans)"], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            checks = json.loads(result.stdout); self.assertGreaterEqual(len(checks), 10)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(result.stdout)
        self.assertEqual(identities, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in (controller, fixture, scroll, provider, store, *dependencies)})

    def test_cache_query_pagination_author_return_and_scope_boundaries(self):
        paths = [
            "MyWallpaperX/Models/WallpaperReference.swift",
            "MyWallpaperX/Models/WallpaperContent.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageModels.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageContentProjection.swift",
            "MyWallpaperX/Core/OnlineImages/OnlineImageBrowserSession.swift",
            "MyWallpaperX/Modules/Wallhaven/Core/WallhavenQuery.swift",
            "MyWallpaperX/Modules/Pixiv/Core/PixivQuery.swift",
            "script/tests/fixtures/library/OnlineImageBrowseHarness.swift",
        ]
        controller = "MyWallpaperX/Modules/OnlineImages/UI/OnlineImageBrowserController.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-online-image-browse-", dir="/private/tmp") as directory:
            work = Path(directory)
            sources = work / "sources"; sources.mkdir()
            browser_bytes = (ROOT / controller).read_bytes()
            browser = browser_bytes.decode()
            frozen, identities = [], {controller: hashlib.sha256(browser_bytes).hexdigest()}
            for path in paths:
                data = (ROOT / path).read_bytes()
                identities[path] = hashlib.sha256(data).hexdigest()
                target = sources / Path(path).name
                target.write_bytes(data)
                if target.name == "OnlineImageBrowserSession.swift":
                    with target.open("a") as stream:
                        stream.write("\n// Fixture input only; product methods above are unchanged.\n"
                                     "extension OnlineImageBrowserSession {\n"
                                     "    func fixtureExpireCache() { state.checkedAt = ContinuousClock.now.advanced(by: .seconds(-300)) }\n"
                                     "}\n")
                if target.name == "OnlineImageBrowseHarness.swift":
                    fixture = data.decode()
                    for name, signature in (("OBSERVER", "    private func observeBrowseState()"),
                                            ("SCHEDULER", "    private func scheduleBrowseRender()")):
                        fixture = fixture.replace("// PRODUCTION_BROWSE_" + name, declaration(browser, signature))
                    facts = "\n".join(line for line in browser.splitlines()
                                      if "private var projectedLocal:" in line or "private var localRevision:" in line)
                    self.assertEqual(len(facts.splitlines()), 2)
                    fixture = fixture.replace("// PRODUCTION_LOCAL_FACTS", facts)
                    for name, signature in (("PROJECTED_ARTWORKS", "    private func matchesProjectedArtworks("),
                                            ("BROWSER_VALUES", "    private func values()")):
                        method = declaration(browser, signature).replace("private func", "func", 1)
                        fixture = fixture.replace("// PRODUCTION_" + name,
                            method.replace("library.localBrowserContent(for:", "localBrowserContent(for:"))
                    target.write_text(fixture)
                frozen.append(str(target))
            home = work / "home"; home.mkdir()
            environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
            binary = work / "checks"
            build = subprocess.run([
                "xcrun", "swiftc", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors",
                "-parse-as-library", *frozen, "-module-cache-path", str(work / "modules"),
                "-o", str(binary),
            ], capture_output=True, text=True, timeout=120, env=environment)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr + repr(identities))
            run = subprocess.run([str(binary)], capture_output=True, text=True,
                                 timeout=30, env=environment)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr + repr(identities))
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            print(json.dumps(checks, sort_keys=True))
            self.assertEqual(identities, {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in identities})


if __name__ == "__main__":
    unittest.main()
