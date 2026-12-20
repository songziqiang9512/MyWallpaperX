"""Assemble real Catalog/provider sources with the shared controlled service leaves.

Filesystem facts and projection methods remain production bodies. Optional
instrumentation observes the existing background batch, never substitutes results.
"""
import hashlib
from pathlib import Path
import re

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]


def assemble_catalog_fixture(main_fixture=None):
    read_inputs = {"script/tests/support/library_catalog_fixture.py": hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}
    def source(path):
        data = (ROOT / path).read_bytes()
        read_inputs[path] = hashlib.sha256(data).hexdigest()
        return data.decode()
    fixture = source("script/tests/fixtures/library/WallpaperLibraryCatalogSupport.swift")
    fixture += source(main_fixture or "script/tests/fixtures/library/WallpaperLibraryCatalogHarness.swift")
    replacements = {
        "// STATIC_IMAGE_MODEL": declaration(source("MyWallpaperX/Modules/StaticImageLibrary/Core/SILService.swift"), "struct SILWallpaper:"),
        "// CONTENT_RATING_SUPPORT": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Browse/SteamWorkshopAgeRatingSupport.swift"), "nonisolated enum SteamWorkshopContentRatingSupport"),
        "// CATALOG_VALUE": declaration(source("MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift"), "nonisolated struct WallpaperLibraryCatalog:"),
        "// JOB_STATE": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift"), "enum SteamDownloadJobState:"),
        "// HISTORY_OUTCOME": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift"), "enum SteamDownloadHistoryOutcome:"),
        "// HISTORY_VALUE": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift"), "struct SteamDownloadHistoryEntry:"),
        "// DOWNLOAD_EXCLUSION_FACTS": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadFiltering.swift"), "    func excludedDownloadReferences("),
        "// DOWNLOAD_FAILURE_HISTORY": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadFiltering.swift"), "    func hasFailedDownloadHistory("),
        "// DOWNLOAD_ACCOUNT": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadFiltering.swift"), "    var currentSteamDownloadAccount:"),
        "// JOB_VALUE": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift"), "struct SteamDownloadJob:"),
        "// WEB_PROJECT_GENERAL": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopAPIModels.swift"), "nonisolated struct SteamWorkshopProjectGeneral:"),
        "// WEB_PROJECT": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopAPIModels.swift"), "nonisolated struct SteamWorkshopProject:"),
        "// WEB_ENTRY_VALIDATION": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopService+WebValidation.swift"), "    nonisolated func webLaunchEntryIsValid("),
        "// LOAD_WEB_PROJECT": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopService+LibraryRecords.swift"), "    nonisolated static func loadWorkshopProject("),
        "// STEAM_LAUNCH_ADMISSION": declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadAccessors.swift"), "    func canLaunchDownloadRecord(") + "\n" + declaration(source("MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadAccessors.swift"), "    func cachedCanLaunchDownloadRecord("),
    }
    for marker, kind in (("// STEAM_LAUNCH_ADMISSION", "launch"), ("// WEB_ENTRY_VALIDATION", "web")):
        value = replacements[marker]
        opening = value.index("{") + 1
        replacements[marker] = value[:opening] + f'\n        CatalogSteamIOProbe.shared.note("{kind}:" + record.id)\n' + value[opening:]
    for marker, value in replacements.items():
        fixture = fixture.replace(marker, value)
    paths = [
        "MyWallpaperX/Models/VideoWallpaper.swift", "MyWallpaperX/Models/WallpaperReference.swift",
        "MyWallpaperX/Models/WallpaperContent.swift",
        "MyWallpaperX/Core/OnlineImages/OnlineImageModels.swift",
        "MyWallpaperX/Core/OnlineImages/OnlineImageContentProjection.swift",
        "script/tests/fixtures/library/OnlineImageLibraryAppStub.swift",
        "MyWallpaperX/Modules/Pixabay/Core/PixabayModels.swift",
        "MyWallpaperX/Modules/Pixabay/Core/PixabayDownloadedContent.swift",
        "MyWallpaperX/Shared/WallpaperVideoTrackDetails.swift",
        "MyWallpaperX/Shared/VideoStillFrame.swift",
        "MyWallpaperX/Modules/Pixabay/Core/PixabayLibraryContentProjection.swift",
        "MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryContentProjection.swift",
        "MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryLocalFiles.swift",
        "MyWallpaperX/Modules/StaticImageLibrary/Core/StaticImageLibraryContentProjection.swift",
        "MyWallpaperX/Modules/StaticImageLibrary/Core/SILService+LibraryContent.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopModels.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopDownloadProgress.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopWebValidationModels.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopDownloadRecord+Web.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopLibraryContentProjection.swift",
        "MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopService+LibraryContent.swift",
    ]
    controller_path = "MyWallpaperX/App/Library/WallpaperLibraryCatalogController.swift"
    controller = observe_catalog_controller(source(controller_path))
    inputs = dict(read_inputs)
    inputs.update({p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in paths + [controller_path]})
    return fixture, controller, paths, inputs


def observe_catalog_controller(source):
    controller = re.sub(r"\bprivate\s+", "", source)
    selection = "        guard let rows = positions[provider] else { return [] }"
    merge = "        into previous: [WallpaperContentItem], positions: Positions) async -> [WallpaperContentItem]? {"
    if controller.count(selection) != 1 or controller.count(merge) != 1:
        raise AssertionError("Visible scan observation entries must be unique")
    controller = controller.replace(selection,
        '        CatalogFileProbe.shared.noteScan("selection-" + provider.rawValue)\n' + selection, 1)
    controller = controller.replace(merge, merge + '\n        CatalogFileProbe.shared.noteScan("merge")', 1)
    refresh = "    func refreshVisibleAvailability() async {"
    if controller.count(refresh) != 1:
        raise AssertionError("Visible refresh completion observation must be unique")
    controller = controller.replace(refresh,
        refresh + '\n        defer { CatalogFileProbe.shared.noteScan("refresh-finished") }', 1)
    return controller


def write_catalog_sources(work, paths):
    compiled = []
    for path in paths:
        if path.endswith(("VideoLibraryLocalFiles.swift", "SILService+LibraryContent.swift")):
            original = (ROOT / path).read_text()
            marker = ("        var items: [WallpaperContentItem] = []" if path.endswith("VideoLibraryLocalFiles.swift")
                      else "            let confirmed = snapshot?.confirmed ?? []")
            if original.count(marker) != 1:
                raise AssertionError("Provider worker instrumentation is no longer exact: " + path)
            instrumented = original.replace(marker, "            let observed = CatalogFileProbe.shared.begin()\n            defer { CatalogFileProbe.shared.end(observed) }\n" + marker)
            seam, tag = (("            let file = readableFile(at: value.path)", "video-stat")
                if path.endswith("VideoLibraryLocalFiles.swift")
                else ("                items.append(StaticImageLibraryContentProjection.project(value,", "image-projection"))
            if original.count(seam) != 1:
                raise AssertionError("Provider work observation entry must be unique: " + path)
            prefix = seam[:len(seam) - len(seam.lstrip())]
            instrumented = instrumented.replace(seam, prefix + f'CatalogFileProbe.shared.noteScan("{tag}")\n' + seam)
            probe, probe_path = ((seam, "value.path") if path.endswith("VideoLibraryLocalFiles.swift")
                                 else ("                    var directory: ObjCBool = false", "path"))
            if original.count(probe) != 1:
                raise AssertionError("Local resource probe entry must be unique: " + path)
            prefix = probe[:len(probe) - len(probe.lstrip())]
            instrumented = instrumented.replace(probe, prefix + f'CatalogFileProbe.shared.noteScan("file-path:" + {probe_path})\n' + probe)
            copy = work / Path(path).name
            copy.write_text(instrumented)
            compiled.append(str(copy))
        elif path.endswith("SteamWorkshopLibraryContentProjection.swift"):
            original = (ROOT / path).read_text()
            seam = "        let browser = browserItem ?? record?.browserItem"
            if original.count(seam) != 1:
                raise AssertionError("Unique real Steam row projection observation entry required")
            copy = work / Path(path).name
            copy.write_text(original.replace(seam,
                '        if record?.title == "catalog-steam-off-main-fixture" {\n'
                '            CatalogFileProbe.shared.noteScan("catalog-steam-off-main-fixture")\n'
                '        }\n' + seam, 1))
            compiled.append(str(copy))
        elif path.endswith("SteamWorkshopModels.swift"):
            original = (ROOT / path).read_text()
            marker = "    var videoURL: URL? {"
            if original.count(marker) != 1:
                raise AssertionError("Unique real video URL observation entry required")
            copy = work / Path(path).name
            copy.write_text(original.replace(marker, marker + '\n        CatalogSteamIOProbe.shared.note("video:" + id)', 1))
            compiled.append(str(copy))
        else:
            compiled.append(str(ROOT / path))
    return compiled
