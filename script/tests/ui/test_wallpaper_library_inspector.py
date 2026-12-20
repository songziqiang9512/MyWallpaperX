"""Actual mixed Inspector composition/host tokens and native Quick Look ownership.

Source metadata/layout leaves record actions here; actual Video preview and Steam
layout/invalidation gates remain separate. Image selection uses the real Browser
and App selection callback bodies plus real Coordinator/Quick Look. Controlled asset/transport leaves drive remote A/B, close and scope races through
real original-byte temporary files and the native panel. Image detail layout, WebKit, network and wallpaper application
are not covered by this composition gate.
The original image/Pixabay layout gate also runs the real downloaded thumbnail
store, file fingerprints and shared cache, with only its AV frame leaf controlled
and public cache registrations/completions observed. Its HOME/cache namespace is isolated.
"""
import hashlib
import json
import os
import plistlib
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.support.native_app_harness import prepare_native_app, run_native_app
from script.tests.ui.test_main_menu_commands import compile_menu_catalog

ROOT = Path(__file__).resolve().parents[3]
NO_GRID_HOVER = "\nimport AppKit\nextension NSView { func refreshLibraryGridHover() {} }\n"

INSPECTOR_COORDINATOR_SOURCES = [ROOT / "MyWallpaperX" / name for name in (
    "Models/WallpaperReference.swift", "Models/WallpaperContent.swift", "Models/WallpaperLibraryPage.swift",
    "Core/OnlineImages/OnlineImageModels.swift", "Core/OnlineImages/OnlineImageContentProjection.swift",
    "Modules/Pixabay/Core/PixabayModels.swift",
    "Core/LibraryCollections/WallpaperLibraryQuery.swift", "Shared/UI/Inspector/WallpaperInspectorActions.swift",
    "Shared/UI/Inspector/InspectorHost.swift", "Shared/UI/Inspector/InspectorHostActions.swift",
    "Shared/UI/Inspector/InspectorHostViewController.swift", "Shared/UI/ListThumbnailTintSource.swift",
    "Shared/UI/WallpaperLibrarySheetPresentation.swift", "Shared/Components/WallpaperLibraryControlStyle.swift", "Shared/Components/WallpaperCardControlsView.swift",
    "Shared/Components/WallpaperCardSupportViews.swift", "Shared/UI/Inspector/InspectorFooterMetrics.swift",
    "Shell/AppKitListBackgroundTint.swift", "Shell/AppKitMainSplitView.swift", "Shell/InspectorDetailContainerViewController.swift",
    "App/Library/WallpaperLibraryInspectorCoordinator.swift")]
DOWNLOADED_STORE = ROOT / "MyWallpaperX/Modules/Pixabay/UI/AppKitPixabayDownloadsItem.swift"
DOWNLOADED_IDENTITY = ROOT / "MyWallpaperX/Modules/Pixabay/Core/PixabayDownloadedContent.swift"
DOWNLOADED_CARD_DEPENDENCIES = [ROOT / "MyWallpaperX" / name for name in (
    "Shared/UI/AppearanceAwareContainerView.swift", "Shared/UI/NSViewExtensions.swift",
    "Shared/UI/FinderRevealCoordinator.swift", "Shared/Components/WallpaperLibraryControlStyle.swift",
    "Shared/UI/UIInteractionAnimation.swift", "Shared/UI/WallpaperGridScrollView.swift",
    "Shared/Components/WallpaperCardInteractionView.swift", "Shared/Components/WallpaperCardSupportViews.swift",
    "Shared/Components/WallpaperCardControlsView.swift")]


def prepare_image_primary_sources(tree, work):
    """Reuse the established image command leaves with real ticket reducers."""
    tree, work = Path(tree), Path(work)
    leaves = tree / "script/tests/fixtures/library/SILSquareCardHarness.swift"
    commands = tree / "MyWallpaperX/App/Library/WallpaperLibraryCommands.swift"
    fixture = tree / "script/tests/fixtures/ui/InspectorImagePlaybackFixture.swift"
    body = "\n".join(declaration(leaves.read_text(), signature) for signature in (
        "@MainActor final class WallpaperManager", "@MainActor final class AppliedImageWorkspace",
        "@MainActor final class AppliedImagePresentation", "@MainActor final class WallpaperLibraryImportCoordinator",
        "@MainActor enum WallpaperLibraryDownloadRecovery", "@MainActor final class WallpaperLibraryCommands"))
    body = body.replace("// PRODUCTION_PRIMARY_ACTIONS", "\n".join(declaration(commands.read_text(), signature)
        for signature in ("    func makePrimaryAction(", "    func makeApplyAction(", "    func stop(")))
    output = work / "InspectorImagePlayback.swift"
    output.write_text(fixture.read_text().replace("// ACTUAL_PRIMARY_COMMAND_LEAVES", body))
    dependencies = [tree / "MyWallpaperX" / name for name in (
        "Models/WallpaperReference.swift", "Models/WallpaperContent.swift", "Models/WallpaperLibraryPage.swift",
        "Core/PlaybackControl/WallpaperRuntimeSwitch.swift", "Core/PlaybackControl/PlaybackSwitchTransaction.swift",
        "Core/PlaybackControl/WallpaperPlaybackSequence.swift")]
    return [output, *dependencies], [leaves, commands, fixture, *dependencies]


def original_inspector_gate_source(path, tree=ROOT):
    tree = Path(tree)
    downloaded_store = tree / "MyWallpaperX/Modules/Pixabay/UI/AppKitPixabayDownloadsItem.swift"
    downloaded_identity = tree / "MyWallpaperX/Modules/Pixabay/Core/PixabayDownloadedContent.swift"
    content = path.read_text()
    if path == downloaded_store:
        # The store is inserted below with its real identity/cache. Expose only
        # the actual card's private UI state; none of its methods are replaced.
        return "import AppKit\nimport QuartzCore\n" + re.sub(r"\bprivate\s+", "",
            declaration(content, "final class AppKitPixabayDownloadsItem:"))
    if path.name == "WallpaperInspectorOrganizationHarness.swift":
        cache = (tree / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift").read_text()
        begin = declaration(cache, "    private func beginImageRequest(")
        delivery = declaration(begin, "        let deliver: (NSImage?) -> Void =")
        if content.count("// ACTUAL_CACHE_IMAGE_DELIVERY") != 1:
            raise ValueError("expected one real cache delivery insertion point")
        content = content.replace("// ACTUAL_CACHE_IMAGE_DELIVERY", delivery)
        store = downloaded_store.read_text()
        actual = declaration(downloaded_identity.read_text(), "nonisolated enum PixabayDownloadedFileIdentity")
        fingerprint = "    static func key(for url: URL) -> String {"
        if actual.count(fingerprint) != 1:
            raise ValueError("expected one real downloaded fingerprint read")
        actual = actual.replace(fingerprint,
            fingerprint + "\n        DownloadedInspectorCacheProbe.shared.fingerprintRegistered(url.path)", 1)
        actual += "\n" + declaration(store, "enum PixabayDownloadedThumbnailStore")
        actual += "\n" + declaration(store, "extension PixabayDownloadedThumbnailStore")
        method = declaration(actual, "    static func loadThumbnail(")
        observed = method.replace("        guard !cancellation.cancelled",
            "        DownloadedInspectorCacheProbe.shared.sourceRegistered()\n        guard !cancellation.cancelled", 1)
        if method == observed:
            raise ValueError("expected original downloaded source admission")
        actual = actual.replace(method, observed, 1)
        if content.count("// ACTUAL_DOWNLOADED_STORE") != 1:
            raise ValueError("expected one real downloaded store insertion point")
        content = content.replace("// ACTUAL_DOWNLOADED_STORE", actual)
    elif "final class SILInspectorView: NSView" in content:
        notice_boundary = "        var result: [(String, String)] = []"
        if content.count(notice_boundary) != 1:
            raise ValueError("expected one real SIL notice construction")
        content = content.replace(notice_boundary, notice_boundary +
            '\n        SILInspectorPreparationProbe.record("notices")', 1)
        constructor = "        let formatter = DateFormatter()"
        if content.count(constructor) != 1:
            raise ValueError("expected one real SIL formatter constructor")
        content = content.replace(constructor, constructor + '\n        SILInspectorPreparationProbe.record("formatters")', 1)
    elif path.name == "ThumbnailCache.swift":
        method = declaration(content, "    func loadImageAsync(")
        boundary = "        guard let request = beginImageRequest"
        if method.count(boundary) != 1:
            raise ValueError("expected original public async cache admission")
        observed = method.replace(boundary,
            "        DownloadedInspectorCacheProbe.shared.registered(key, target: target, priority: priority, cancellation: cancellation)\n"
            "        let originalCompletion = completion\n"
            "        let completion: (NSImage?) -> Void = { image in\n"
            "            DownloadedInspectorCacheProbe.shared.completed(cancellation, image: image)\n"
            "            originalCompletion(image)\n"
            "        }\n" + boundary, 1)
        content = content.replace(method, observed, 1)
    return content


def prepare_sil_inspector_sources(tree, work, inspector_override=None, fixture_tree=None):
    """The existing native Inspector closure, also used by the task-only pair."""
    tree, work = Path(tree), Path(work)
    downloaded_store = tree / "MyWallpaperX/Modules/Pixabay/UI/AppKitPixabayDownloadsItem.swift"
    downloaded_identity = tree / "MyWallpaperX/Modules/Pixabay/Core/PixabayDownloadedContent.swift"
    sources = [tree / "MyWallpaperX" / name for name in (
        "Core/Thumbnails/ThumbnailRequest.swift", "Core/Thumbnails/GridThumbnailDecoder.swift", "Core/Thumbnails/DecodedThumbnailMemoryCache.swift", "Core/Thumbnails/ThumbnailCache.swift",
        "Shared/UI/Inspector/WallpaperInspectorActions.swift", "Shared/UI/Inspector/InspectorFooterMetrics.swift",
        "Shared/UI/Inspector/InspectorBadgeView.swift", "Shared/UI/Inspector/InspectorFadingScrollView.swift",
        "Shared/UI/ModuleFocusable.swift", "Shared/UI/Inspector/InspectorHost.swift",
        "Shared/UI/Inspector/InspectorHostActions.swift", "Shared/UI/Inspector/InspectorHostViewController.swift",
        "Shared/UI/WallpaperLibrarySheetPresentation.swift",
        "Shared/UI/Inspector/InspectorViewFactory.swift",
        "Modules/StaticImageLibrary/UI/SILInspectorSupport.swift", "Modules/StaticImageLibrary/UI/SILInspectorView.swift",
        "Modules/Pixabay/Core/PixabayModels.swift", "Modules/Pixabay/UI/PixabayDownloadQualityPrompt.swift",
        "Modules/Pixabay/UI/PixabayDownloadsInspectorSupport.swift", "Modules/Pixabay/UI/PixabayDownloadsInspectorView.swift")]
    if inspector_override is not None:
        sources[sources.index(tree / "MyWallpaperX/Modules/StaticImageLibrary/UI/SILInspectorView.swift")] = Path(inspector_override)
    sources += [tree / path.relative_to(ROOT) for path in DOWNLOADED_CARD_DEPENDENCIES]
    sources.append(downloaded_store)
    fixture_dir = (Path(fixture_tree) if fixture_tree is not None else tree) / "script/tests/fixtures"
    sources += [fixture_dir / name for name in ("ui/WallpaperInspectorOrganizationHarness.swift", "library/PixabayInspectorDownloadChecks.swift", "ui/InspectorMountReceiptChecks.swift")]
    primary_sources, primary_inputs = prepare_image_primary_sources(tree, work)
    sources += [p for p in primary_sources if p not in sources]
    inputs = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in [
        *(p for p in sources if p != primary_sources[0]), *primary_inputs, downloaded_identity, Path(__file__).resolve()]}
    frozen = []
    for index, source in enumerate(sources):
        target = work / f"Source{index}.swift"
        target.write_text(original_inspector_gate_source(source, tree))
        frozen.append(target)
    return frozen, inputs


@unittest.skipUnless(sys.platform == "darwin", "requires AppKit/Quick Look")
class WallpaperLibraryInspectorTests(unittest.TestCase):
    def test_unbound_image_inspector_cannot_be_constructed(self):
        paths = [ROOT / "MyWallpaperX" / name for name in (
            "Core/Thumbnails/ThumbnailRequest.swift", "Core/Thumbnails/GridThumbnailDecoder.swift", "Core/Thumbnails/DecodedThumbnailMemoryCache.swift", "Core/Thumbnails/ThumbnailCache.swift",
            "Shared/UI/Inspector/WallpaperInspectorActions.swift", "Shared/UI/Inspector/InspectorFooterMetrics.swift",
            "Shared/UI/Inspector/InspectorBadgeView.swift", "Shared/UI/Inspector/InspectorFadingScrollView.swift",
            "Shared/UI/ModuleFocusable.swift", "Shared/UI/Inspector/InspectorHost.swift",
            "Shared/UI/Inspector/InspectorHostActions.swift", "Shared/UI/Inspector/InspectorHostViewController.swift",
        "Shared/UI/WallpaperLibrarySheetPresentation.swift",
            "Shared/UI/Inspector/InspectorViewFactory.swift",
            "Modules/StaticImageLibrary/UI/SILInspectorSupport.swift", "Modules/StaticImageLibrary/UI/SILInspectorView.swift",
            "Modules/Pixabay/Core/PixabayModels.swift", "Modules/Pixabay/UI/PixabayDownloadQualityPrompt.swift",
            "Modules/Pixabay/UI/PixabayDownloadsInspectorSupport.swift", "Modules/Pixabay/UI/PixabayDownloadsInspectorView.swift")]
        paths += [*DOWNLOADED_CARD_DEPENDENCIES, DOWNLOADED_STORE,
                  ROOT / "script/tests/fixtures/ui/WallpaperInspectorOrganizationHarness.swift",
                  ROOT / "script/tests/fixtures/library/PixabayInspectorDownloadChecks.swift",
                  ROOT / "script/tests/fixtures/ui/InspectorMountReceiptChecks.swift"]
        observed = [*paths, DOWNLOADED_STORE, DOWNLOADED_IDENTITY, Path(__file__)]
        hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in observed}
        with tempfile.TemporaryDirectory(prefix="mwx-image-inspector-required-actions-", dir="/private/tmp") as directory:
            work = Path(directory)
            primary_sources, primary_inputs = prepare_image_primary_sources(ROOT, work)
            paths += [p for p in primary_sources if p not in paths]
            observed += primary_inputs
            hashes.update({str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in primary_inputs})
            frozen = []
            for index, path in enumerate(paths):
                target = work / f"Source{index}.swift"; target.write_text(original_inspector_gate_source(path)); frozen.append(target)
            misuse = work / "UnboundInspector.swift"
            misuse.write_text("import AppKit\n@MainActor func cannotBindLegacyOwner(_ value:SILWallpaper,_ service:SILService) {\n"
                "_ = SILInspectorView(wallpaper:value,service:service)\n}\n")
            check = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor", "-typecheck",
                *map(str, frozen), str(misuse), "-module-cache-path", str(work / "modules")], capture_output=True, text=True, timeout=120)
            self.assertNotEqual(check.returncode, 0, check.stdout + check.stderr)
            self.assertIn("missing argument for parameter 'libraryActions'", check.stderr)
        self.assertEqual(hashes, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in observed})

    def test_fixed_identity_host_and_native_preview(self):
        sources = list(INSPECTOR_COORDINATOR_SOURCES)
        sources.append(ROOT / "script/tests/fixtures/library/OnlineImageLibraryAppStub.swift")
        sources.append(ROOT / "script/tests/fixtures/shared/NativeAppHarness.swift")
        sources.append(ROOT / "script/tests/fixtures/ui/InspectorPresentationRefreshChecks.swift")
        harness = ROOT / "script/tests/fixtures/ui/WallpaperLibraryInspectorHarness.swift"
        module = ROOT / "MyWallpaperX/Shared/UI/ModuleFocusable.swift"
        commands = ROOT / "MyWallpaperX/App/Library/WallpaperLibraryCommands.swift"
        undo = ROOT / "MyWallpaperX/App/Library/WallpaperLibraryRelationshipUndo.swift"
        popover = ROOT / "MyWallpaperX/Shared/UI/ToolbarMenuPopover.swift"
        image_browser = ROOT / "MyWallpaperX/Modules/OnlineImages/UI/OnlineImageBrowserController.swift"
        image_assembly = ROOT / "MyWallpaperX/App/Library/WallpaperLibraryOnlineImages.swift"
        presentation = ROOT / "MyWallpaperX/Shell/WallpaperLibraryPresentation.swift"
        composition = ROOT / "MyWallpaperX/App/MainWindow/WallpaperLibraryWindowComposition.swift"
        dependencies = sources + [harness, module, commands, undo, popover, image_browser, image_assembly, presentation, composition]
        hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in dependencies}
        with tempfile.TemporaryDirectory(prefix="mwx-inspector-", dir="/private/tmp") as directory:
            work = Path(directory)
            helpers = work / "HostProtocol.swift"
            content = module.read_text()
            start = content.index("enum ModuleIdentifier: String {")
            end = content.index("}", start) + 1
            helpers.write_text("import Foundation\n" + content[start:end] + "\n" + declaration(
                popover.read_text(), "protocol ToolbarGridScrollDismissalSurface:") + "\n" + "extension Notification.Name {\n" + "\n".join(
                f' static let {name} = Notification.Name("{name}")' for name in (
                    "inspectorHostOpenRequested", "inspectorHostCloseRequested", "inspectorHostMountContentRequested",
                    "inspectorHostDidPresent", "inspectorHostDidClose")) + "\n}\n" + NO_GRID_HOVER)
            frozen = []
            for index, source in enumerate(sources + [harness]):
                target = work / f"Source{index}.swift"
                if source.name == "InspectorPresentationRefreshChecks.swift":
                    actual = source.read_text().replace("// ACTUAL_PRESENTATION_STATE", declaration(
                        presentation.read_text(), "nonisolated struct WallpaperLibraryPresentationState:"))
                    assembly = composition.read_text()
                    callback = declaration(assembly[assembly.index("    lazy var adapter:"):], "        onInspect:")
                    actual = actual.replace("// ACTUAL_CARD_INSPECT_CALLBACK", callback.split(": ", 1)[1])
                    render = declaration(assembly, "    func render()")
                    selection = render[render.index("        let selection = state.selectionState, items = state.queryResult.items"):]
                    sync = selection.splitlines()
                    syncEnd = next(i for i, line in enumerate(sync) if line == "        inspector.syncSelection(content: selected)")
                    actual = actual.replace("// ACTUAL_CARD_INSPECT_SELECTION_SYNC", "\n".join(sync[:syncEnd + 1]))
                    browser = image_browser.read_text()
                    fields = browser[browser.index("    private var projectedItems:"):browser.index("    private var cardTransitions:")]
                    actual = actual.replace("// ACTUAL_IMAGE_BROWSER_PROJECTION", fields + declaration(
                        browser, "    private func values()").replace("private func", "func", 1) + "\n" + declaration(
                        browser, "    private func matchesProjectedArtworks(") + "\n" + declaration(
                        browser, "    func currentArtwork(for reference: WallpaperReference) -> OnlineImageArtwork?"))
                    actual = actual.replace("// ACTUAL_IMAGE_BROWSER_SELECTION", declaration(
                        browser, "        grid.onSelection ="))
                    actual = actual.replace("// ACTUAL_IMAGE_SELECTED_CONTENT", declaration(
                        browser, "    var selectedContent: WallpaperContentItem?"))
                    actual = actual.replace("// ACTUAL_IMAGE_BROWSER_ESCAPE", declaration(
                        browser, "        grid.onEscape ="))
                    actual = actual.replace("// ACTUAL_IMAGE_SELECTION_ASSEMBLY", declaration(
                        image_assembly.read_text(), "        browser.onSelectionChange ="))
                    actual = actual.replace("// ACTUAL_IMAGE_ESCAPE_ASSEMBLY", declaration(
                        image_assembly.read_text(), "        browser.onEscape ="))
                    target.write_text(actual)
                elif source.name == "AppKitMainSplitView.swift":
                    actual = source.read_text()
                    method = declaration(actual, "    private func handleInspectorClose(")
                    boundary = "                object: currentRequest\n            )"
                    self.assertEqual(method.count(boundary), 1)
                    observed = method.replace(boundary, boundary +
                        "\n            InspectorHostPublicationObservation.didClose?(currentRequest.token)", 1)
                    target.write_text(actual.replace(method, observed, 1))
                elif source == harness:
                    actual = source.read_text().replace("// ACTUAL_FAVORITE_ACTION_STATE", declaration(
                        commands.read_text(), "nonisolated struct WallpaperLibraryFavoriteActionState"))
                    actual = actual.replace("// ACTUAL_RELATIONSHIP_UNDO_MANAGER", declaration(
                        undo.read_text(), "@MainActor final class RelationshipUndoManager:"))
                    target.write_text(actual)
                else:
                    target.write_bytes(source.read_bytes())
                frozen.append(target)
            compiled = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in [*frozen, helpers]}
            binary = prepare_native_app(work, "InspectorChecks")
            compile_menu_catalog(binary)
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor",
                *map(str, frozen), str(helpers), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=150)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            run = run_native_app(binary, [str(work), "-AppleLanguages", "(zh-Hans)"], timeout=45)
            self.assertEqual(run.launch_returncode, 0, run.stdout + run.stderr)
            self.assertTrue(run.stdout.strip(), run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 21)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            self.assertEqual(compiled, {str(path): hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in compiled})
            print(json.dumps({"inspectorCompiledInputs": compiled}, sort_keys=True))
        self.assertEqual(hashes, {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in dependencies})

    def test_real_online_view_binds_initial_actions_through_coordinator_before_native_turn(self):
        sources = list(INSPECTOR_COORDINATOR_SOURCES) + [ROOT / "MyWallpaperX" / name for name in (
            "Core/Thumbnails/ThumbnailRequest.swift", "Core/Thumbnails/DecodedThumbnailMemoryCache.swift",
            "Shared/UI/Inspector/InspectorFadingScrollView.swift",
            "Shared/UI/Inspector/InspectorViewFactory.swift",
            "Modules/StaticImageLibrary/UI/SILInspectorSupport.swift", "Modules/OnlineImages/UI/OnlineImageInspectorView.swift")]
        sources += [ROOT / "script/tests/fixtures" / name for name in (
            "library/OnlineImageLibraryAppStub.swift", "shared/NativeAppHarness.swift", "ui/InspectorOnlineFirstTurnChecks.swift")]
        routing = ROOT / "script/tests/fixtures/ui/WallpaperLibraryInspectorHarness.swift"
        presentation_checks = ROOT / "script/tests/fixtures/ui/InspectorPresentationRefreshChecks.swift"
        online_leaves = ROOT / "script/tests/fixtures/library/OnlineImageInspectorHarness.swift"
        presentation = ROOT / "MyWallpaperX/Shell/WallpaperLibraryPresentation.swift"
        module = ROOT / "MyWallpaperX/Shared/UI/ModuleFocusable.swift"
        popover = ROOT / "MyWallpaperX/Shared/UI/ToolbarMenuPopover.swift"
        inputs = sources + [routing, presentation_checks, online_leaves, presentation, module, popover, Path(__file__).resolve()]
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
        with tempfile.TemporaryDirectory(prefix="mwx-inspector-online-first-turn-", dir="/private/tmp") as directory:
            work = Path(directory)
            routing_text, presentation_checks_text, online_leaves_text = (
                routing.read_text(), presentation_checks.read_text(), online_leaves.read_text())
            carriers = "import AppKit\nimport Combine\nimport QuickLookUI\n" + "\n".join(
                declaration(routing_text, signature) for signature in (
                    "struct VideoWallpaper", "struct SILWallpaper", "struct SteamWorkshopBrowserItem",
                    "struct SteamWorkshopDownloadRecord", "struct PixabayEntry", "struct PixabaySnapshot",
                    "final class WallpaperManager", "final class SILService", "final class PixabayService",
                    "final class SteamWorkshopService", "enum SteamWorkshopDownloadGridSupport",
                    "enum SteamWorkshopAuthorReturnDestination",
                    "class RecordingInspectorView", "final class VideoLibraryInspectorView",
                    "final class SILInspectorView", "final class AppKitSteamWorkshopItemDetailView",
                    "final class PixabayDownloadsInspectorView", "final class WallpaperLibraryWorkspace",
                    "final class InspectorProbe"))
            carriers += "\n" + declaration(presentation.read_text(), "nonisolated struct WallpaperLibraryPresentationState:")
            carriers += "\n" + "\n".join(declaration(presentation_checks_text, signature) for signature in (
                "final class InspectorPresentation:", "final class InspectorCatalog"))
            leaves = "import AppKit\nimport Combine\n" + "\n".join(
                declaration(online_leaves_text, signature) for signature in (
                    "@MainActor final class PixivSession", "extension OnlineImageLibrary",
                    "nonisolated final class ThumbnailCacheRequestCancellation:", "enum SILThumbnailLoadResult",
                    "@MainActor final class SILThumbnailProvider", "@MainActor final class OnlineImageThumbnailCache"))
            protocol = "import Foundation\n" + declaration(module.read_text(), "enum ModuleIdentifier: String {")
            protocol += "\n" + declaration(popover.read_text(), "protocol ToolbarGridScrollDismissalSurface:")
            protocol += "\nextension Notification.Name {\n" + "\n".join(
                f'    static let {name} = Notification.Name("{name}")' for name in (
                    "inspectorHostOpenRequested", "inspectorHostCloseRequested", "inspectorHostMountContentRequested",
                    "inspectorHostDidPresent", "inspectorHostDidClose")) + "\n}\n" + NO_GRID_HOVER
            frozen = []
            for name, content in (("SourceCarriers.swift", carriers), ("OnlineIOLeaves.swift", leaves), ("HostProtocol.swift", protocol)):
                copied = work / name; copied.write_text(content); frozen.append(copied)
            for index, path in enumerate(sources):
                content = path.read_text()
                if path.name in ("OnlineImageInspectorView.swift", "SILInspectorSupport.swift"):
                    content = re.sub(r"\bprivate\s+", "", content)
                if path.name == "OnlineImageInspectorView.swift":
                    entry = "    func refreshContent() {"
                    self.assertEqual(content.count(entry), 1)
                    content = content.replace(entry, entry +
                        "\n        InspectorOnlineFirstTurnObservation.refreshes[ObjectIdentifier(self), default: 0] += 1", 1)
                copied = work / f"Source{index}.swift"; copied.write_text(content); frozen.append(copied)
            compiled = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in frozen}
            binary = prepare_native_app(work, "OnlineInspectorFirstTurn")
            compile_menu_catalog(binary)
            build = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor",
                *map(str, frozen), "-module-cache-path", str(work / "modules"), "-o", str(binary)],
                capture_output=True, text=True, timeout=150)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = run_native_app(binary, [str(work), "-AppleLanguages", "(zh-Hans)"], timeout=25)
            self.assertEqual(run.launch_returncode, 0, run.stdout + run.stderr)
            self.assertTrue(run.stdout.strip(), run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 12)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            self.assertEqual(compiled, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in frozen})
            receipts = [json.loads(line.removeprefix("ONLINE FIRST TURN ")) for line in run.stderr.splitlines()
                if line.startswith("ONLINE FIRST TURN ")]
            self.assertEqual(len(receipts), 1, run.stderr)
            print(json.dumps({"onlineFirstTurn": checks, "receipts": receipts[0], "compiledInputs": compiled}, sort_keys=True))
        self.assertEqual(hashes, {str(path): hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in inputs})

    def test_sil_render_resolves_large_library_model_once_per_update(self):
        fixture = ROOT / "script/tests/fixtures/library/SILInspectorRenderSnapshotChecks.swift"
        with tempfile.TemporaryDirectory(prefix="mwx-sil-render-snapshot-", dir="/private/tmp") as directory:
            work = Path(directory)
            frozen, hashes = prepare_sil_inspector_sources(ROOT, work)
            hashes[str(fixture)] = hashlib.sha256(fixture.read_bytes()).hexdigest()
            leaves = "@main struct WallpaperInspectorOrganizationHarness"
            lookup = "        service.wallpapers.first { $0.id.utf8.elementsEqual(wallpaperID.utf8) } ?? initialWallpaper"
            replaced_main = observed_lookup = 0
            for path in frozen:
                content = path.read_text()
                if leaves in content:
                    self.assertEqual(content.count(leaves), 1)
                    content = content[:content.index(leaves)] + fixture.read_text()
                    replaced_main += 1
                if "final class SILInspectorView: NSView" in content:
                    self.assertEqual(content.count(lookup), 1)
                    content = content.replace(lookup,
                        "        SILRenderSnapshotProbe.queries += 1\n"
                        "        return service.wallpapers.first {\n"
                        "            SILRenderSnapshotProbe.visits += 1\n"
                        "            return $0.id.utf8.elementsEqual(wallpaperID.utf8)\n"
                        "        } ?? initialWallpaper", 1)
                    observed_lookup += 1
                path.write_text(content)
            self.assertEqual((replaced_main, observed_lookup), (1, 1))
            compiled = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in frozen}
            binary = work / "checks"
            command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor",
                *map(str, frozen), "-module-cache-path", str(work / "modules"), "-o", str(binary)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=150)
            retained = Path(os.environ["MWX_SIL_INSPECTOR_EVIDENCE"]) / "render-snapshot" if os.environ.get("MWX_SIL_INSPECTOR_EVIDENCE") else None
            if retained:
                retained.mkdir(parents=True, exist_ok=True)
                (retained / "inputs.json").write_text(json.dumps({"source": hashes, "compiled": compiled, "command": command}, indent=2))
                (retained / "compile.log").write_text(result.stdout + result.stderr)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            home = work / "home"; home.mkdir()
            run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if retained:
                (retained / "runtime.log").write_text(run.stdout + run.stderr)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            report = json.loads(run.stdout)
            if retained: (retained / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False))
            for name, passed in report["checks"].items():
                with self.subTest(functional=name): self.assertIs(passed, True, run.stdout + run.stderr)
            for name, passed in report["budgets"].items():
                with self.subTest(work=name): self.assertIs(passed, True, run.stdout + run.stderr)
            self.assertEqual(compiled, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in frozen})
            print(json.dumps({"silRenderSnapshot": report}, ensure_ascii=False, sort_keys=True))
        self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})

    def test_pixabay_remote_footer_selects_download_quality(self):
        with tempfile.TemporaryDirectory(prefix="mwx-inspector-download-quality-", dir="/private/tmp") as directory:
            work = Path(directory)
            frozen, hashes = prepare_sil_inspector_sources(ROOT, work)
            binary = work / "checks"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor",
                *map(str, frozen), "-module-cache-path", str(work / "modules"), "-o", str(binary)], capture_output=True, text=True, timeout=150)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            home = work / "home"
            home.mkdir()
            run = subprocess.run([str(binary), str(work), "download-quality"], capture_output=True, text=True, timeout=15,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("pixabay-remote-download-quality-pass", run.stdout)
            self.assertEqual(hashes, {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes})

    def test_original_image_and_pixabay_views_use_injected_actions(self):
        with tempfile.TemporaryDirectory(prefix="mwx-inspector-actions-", dir="/private/tmp") as directory:
            work = Path(directory)
            frozen, hashes = prepare_sil_inspector_sources(ROOT, work)
            binary = work / "checks"
            result = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-default-isolation", "MainActor",
                *map(str, frozen), "-module-cache-path", str(work / "modules"), "-o", str(binary)], capture_output=True, text=True, timeout=150)
            retained = None
            if evidence := os.environ.get("MWX_SIL_INSPECTOR_EVIDENCE"):
                retained = Path(evidence)
                retained.mkdir(parents=True, exist_ok=True)
                for source in frozen:
                    (retained / source.name).write_bytes(source.read_bytes())
                (retained / "inputs.json").write_text(json.dumps(hashes, indent=2) + "\n")
                (retained / "compile.stdout").write_text(result.stdout)
                (retained / "compile.stderr").write_text(result.stderr)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            home = work / "home"; home.mkdir()
            run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertGreaterEqual(len(checks), 11)
            self.assertTrue(checks["image-same-reference-late-dimensions-and-last-used-refresh-in-place"])
            self.assertTrue(checks["image-inspector-keeps-negative-cache-read-and-write-disabled"])
            self.assertTrue(checks["image-metadata-and-action-echoes-do-not-reload-preview-or-rebuild-unchanged-content"])
            self.assertTrue(checks["image-unmount-cancels-its-consumer-without-reacquiring-offscreen"])
            self.assertTrue(checks["image-remount-reacquires-one-lease-and-keeps-the-current-preview"])
            self.assertTrue(checks["image-source-change-reloads-only-the-new-path"])
            self.assertTrue(checks["image-a-b-a-current-request-delivers-real-red-preview"])
            self.assertTrue(checks["image-a-b-a-old-same-path-and-other-source-late-deliveries-cannot-overwrite-current-pixels"])
            self.assertTrue(checks["pixabay-cold-visible-demand-fills-only-the-existing-preview"])
            self.assertTrue(checks["pixabay-action-and-relationship-echoes-keep-document-and-image-demand"])
            self.assertTrue(checks["pixabay-same-id-metadata-refreshes-without-reloading-preview"])
            self.assertTrue(checks["pixabay-closed-consumer-rejects-late-frame-and-remounts-once"])
            self.assertTrue(checks["pixabay-shared-producer-survives-one-inspector-leaving"])
            self.assertTrue(checks["pixabay-source-replacement-cancels-old-consumer-and-retains-current-image-while-loading"])
            self.assertTrue(checks["pixabay-current-source-fills-in-place-and-ignores-unchanged-publication"])
            self.assertTrue(checks["pixabay-same-path-new-fingerprint-fills-current-image-without-changing-preview-object"])
            self.assertTrue(checks["pixabay-real-visible-first-queued-replacement-rejects-before-generation"])
            self.assertTrue(checks["pixabay-real-card-inspector-and-near-share-one-producer-and-survive-card-exit"])
            self.assertTrue(checks["pixabay-real-card-and-inspector-ignore-a-warm-old-scan-hint"])
            self.assertTrue(checks["pixabay-current-warm-card-remount-and-action-echo-preserve-pixels-without-av"])
            self.assertTrue(checks["pixabay-real-card-admission-resolves-one-live-key-off-main"])
            self.assertTrue(checks["pixabay-active-first-card-and-inspector-finish-once-with-nil-after-source-change"])
            self.assertTrue(checks["pixabay-next-actual-card-demand-reads-current-source-after-uncached-nil"])
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            delivery = subprocess.run([str(binary), str(work), "preview-delivery"], capture_output=True, text=True, timeout=30,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            if retained:
                (retained / "native.stdout").write_text(run.stdout)
                (retained / "native.stderr").write_text(run.stderr)
                (retained / "preview-delivery.stdout").write_text(delivery.stdout)
                (retained / "preview-delivery.stderr").write_text(delivery.stderr)
            self.assertEqual(delivery.returncode, 0, delivery.stdout + delivery.stderr)
            report = json.loads(delivery.stdout)
            for name, passed in report["functional"]["checks"].items():
                with self.subTest(delivery=name): self.assertIs(passed, True, delivery.stdout + delivery.stderr)
            self.assertIs(report["functional"]["checks"]["cancelledReleasedRequestDoesNotInvokeCallback"], True)
            self.assertEqual(report["functional"]["completionThreads"], [True, True])
            self.assertEqual(len(report["functional"]["requestedKeys"]), 3)
            self.assertEqual(report["work"], {"warmReadyAtMountedReturn": 1, "delayedReadyAtDeliveryReturn": 1,
                                             "deliveredCallbacks": 2, "suppressedCallbacks": 1})
            phases = ("none", "missing", "active", "both")
            self.assertTrue({"sil-facts-notices-" + phase for phase in phases} <= checks.keys())
            preparation = [json.loads(line.removeprefix("SIL inspector preparation: "))
                for line in run.stderr.splitlines() if line.startswith("SIL inspector preparation: ")]
            self.assertEqual(len(preparation), 1, run.stderr)
            print(json.dumps({"previewDelivery": report, "silPreparation": preparation}, sort_keys=True))
            self.assertEqual(preparation[0], {phase: {"notices": 1, "desktop": 1, "formatters": 1}
                for phase in phases}, run.stderr)
        self.assertEqual(hashes, {p: hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in hashes})

if __name__ == "__main__": unittest.main()
