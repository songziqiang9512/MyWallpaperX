"""Real remote toolbar factories and native overflow with recording service leaves."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS
from script.tests.steam.test_steam_library_interactions import method
from script.tests.support.native_app_harness import prepare_native_app, run_native_app
from script.tests.ui.test_main_menu_commands import CATALOG, compile_menu_catalog
from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]


BROWSER_PREVIEW_LEAF = '''
    var browserPreviews: [WallpaperReference: URL] = [:]
    var browserPreviewRequests: [WallpaperReference] = []
    var onBrowserPreview: (() -> Void)?
    func browserItemForDownload(id: String) -> ToolbarPreviewItem? {
        let reference = WallpaperReference(provider: .steamWorkshop, sourceID: id)
        browserPreviewRequests.append(reference)
        onBrowserPreview?()
        return browserPreviews[reference].map { ToolbarPreviewItem(previewImageURL: $0) }
    }
'''


TASK_SNAPSHOT_PREVIEW_CHECKS = r'''
        do {
            let priorDownloads = service.downloads, priorJobs = service.downloadJobStore.jobs
            let priorHistory = service.downloadJobStore.history, priorToken = service.previewReloadToken
            let priorPreviews = service.browserPreviews, priorRequests = service.browserPreviewRequests
            let priorLookups = service.latestDownloadRecordCalls
            defer {
                service.downloads = priorDownloads; service.downloadJobStore.jobs = priorJobs
                service.downloadJobStore.history = priorHistory; service.previewReloadToken = priorToken
                service.browserPreviews = priorPreviews; service.browserPreviewRequests = priorRequests
                service.latestDownloadRecordCalls = priorLookups
            }
            let recordURL = URL(string: "https://fixture.invalid/record.jpg")!
            let browserURL = URL(string: "https://fixture.invalid/browser.jpg")!
            let skippedURL = URL(string: "https://fixture.invalid/duplicate.jpg")!
            let decomposedID = "e\u{301}", composedID = "\u{e9}"
            func reference(_ item: String) -> WallpaperReference { .init(provider: .steamWorkshop, sourceID: item) }
            func row(_ item: String, in rows: [DownloadTaskRow]) -> DownloadTaskRow? {
                rows.first { $0.id.reference == reference(item) }
            }
            func history(_ id: String, item: String, owner: String, outcome: SteamDownloadHistoryOutcome = .completed) -> SteamDownloadHistoryEntry {
                .init(jobID: id, workshopItemId: item, title: id, accountSteamId: owner, attempt: 1,
                    outcome: outcome, failureMessage: nil, recordID: nil, terminalAt: Date(timeIntervalSince1970: 2))
            }
            service.downloads = [
                .init(id: "record-preview", status: .ready, previewURL: recordURL),
                .init(id: "duplicate-preview", status: .ready),
                .init(id: "duplicate-preview", status: .ready, previewURL: skippedURL),
                .init(id: "ready-history", status: .ready, previewURL: recordURL),
                .init(id: decomposedID, status: .ready, previewURL: recordURL)]
            service.browserPreviews = Dictionary(uniqueKeysWithValues:
                ["record-preview", "duplicate-preview", "browser-only", "missing-history", composedID].map { (reference($0), browserURL) })
            service.browserPreviewRequests = []; service.latestDownloadRecordCalls = 0; service.previewReloadToken = 17
            service.downloadJobStore.jobs = ["record-preview", "duplicate-preview", "browser-only", "missing-preview"].enumerated().map {
                job("preview-\($0.offset)", item: $0.element, state: .running, account: account, ordinal: $0.offset)
            }
            service.downloadJobStore.history = [
                history("ready", item: "ready-history", owner: account),
                history("missing", item: "missing-history", owner: account),
                history("foreign", item: "foreign-history", owner: "other-account"),
                history("active", item: "browser-only", owner: account, outcome: .failed),
                history("empty-active", item: "missing-preview", owner: account, outcome: .failed),
                history("decomposed", item: decomposedID, owner: account),
                history("composed", item: composedID, owner: account)]
            let previewSnapshot = taskCommands.snapshot()
            checks["task-snapshot-uses-published-preview-before-browser-fallback"] =
                row("record-preview", in: previewSnapshot.active)?.thumbnailKey == recordURL.absoluteString + ":17"
                && !service.browserPreviewRequests.contains(reference("record-preview"))
            checks["task-snapshot-first-duplicate-with-nil-preview-keeps-browser-fallback"] =
                row("duplicate-preview", in: previewSnapshot.active)?.thumbnailKey == browserURL.absoluteString + ":17"
            checks["task-snapshot-missing-record-keeps-browser-or-empty-preview"] =
                previewSnapshot.active.count == 4
                && row("browser-only", in: previewSnapshot.active)?.thumbnailKey == browserURL.absoluteString + ":17"
                && row("missing-preview", in: previewSnapshot.active)?.thumbnailKey == nil
            checks["task-snapshot-history-keeps-ready-reveal-missing-retry-and-account-gating"] =
                row("ready-history", in: previewSnapshot.history)?.actions == [.removeHistory, .revealFile]
                && row("ready-history", in: previewSnapshot.history)?.thumbnailKey == recordURL.absoluteString + ":17"
                && row("missing-history", in: previewSnapshot.history)?.actions == [.removeHistory, .retry]
                && row("missing-history", in: previewSnapshot.history)?.thumbnailKey == browserURL.absoluteString + ":17"
                && row("foreign-history", in: previewSnapshot.history)?.actions == [.removeHistory]
                && row("browser-only", in: previewSnapshot.history)?.actions == [.removeHistory]
            checks["task-snapshot-keeps-byte-distinct-record-previews-and-actions-separate"] =
                reference(decomposedID) != reference(composedID)
                && row(decomposedID, in: previewSnapshot.history)?.thumbnailKey == recordURL.absoluteString + ":17"
                && row(decomposedID, in: previewSnapshot.history)?.actions == [.removeHistory, .revealFile]
                && row(composedID, in: previewSnapshot.history)?.thumbnailKey == browserURL.absoluteString + ":17"
                && row(composedID, in: previewSnapshot.history)?.actions == [.removeHistory, .retry]
            checks["task-snapshot-does-not-repeat-record-array-lookups"] = service.latestDownloadRecordCalls == 0
            let browserRows = (previewSnapshot.active + previewSnapshot.history).filter { $0.id.reference == reference("browser-only") }
            let missingRows = (previewSnapshot.active + previewSnapshot.history).filter { $0.id.reference == reference("missing-preview") }
            checks["task-snapshot-reuses-successful-fallback-across-active-and-history"] = browserRows.count == 2
                && browserRows.allSatisfy { $0.thumbnailKey == browserURL.absoluteString + ":17" }
                && service.browserPreviewRequests.filter { $0 == reference("browser-only") }.count == 1
            checks["task-snapshot-reuses-nil-fallback-across-active-and-history"] = missingRows.count == 2
                && missingRows.allSatisfy { $0.thumbnailKey == nil }
                && service.browserPreviewRequests.filter { $0 == reference("missing-preview") }.count == 1
            service.browserPreviews[reference("browser-only")] = skippedURL
            service.browserPreviews[reference("missing-preview")] = browserURL
            service.browserPreviewRequests = []
            let refreshedSnapshot = taskCommands.snapshot()
            checks["next-task-snapshot-refreshes-successful-and-nil-fallback-results"] =
                row("browser-only", in: refreshedSnapshot.active)?.thumbnailKey == skippedURL.absoluteString + ":17"
                && row("browser-only", in: refreshedSnapshot.history)?.thumbnailKey == skippedURL.absoluteString + ":17"
                && row("missing-preview", in: refreshedSnapshot.active)?.thumbnailKey == browserURL.absoluteString + ":17"
                && row("missing-preview", in: refreshedSnapshot.history)?.thumbnailKey == browserURL.absoluteString + ":17"
                && service.browserPreviewRequests.filter { $0 == reference("browser-only") }.count == 1
                && service.browserPreviewRequests.filter { $0 == reference("missing-preview") }.count == 1
            service.latestDownloadRecordCalls = 0
            checks["real-record-accessor-keeps-byte-distinct-identities"] = service.latestDownloadRecord(for: composedID) == nil
                && service.latestDownloadRecordCalls == 1
            service.downloads = [.init(id: "record-preview", status: .ready, previewURL: skippedURL)]
            let freshPreview = taskCommands.steamPreviewURL(id: "record-preview",
                publishedPreviewURL: service.latestDownloadRecord(for: "record-preview")?.previewURL)
            checks["thumbnail-url-consumer-can-use-the-current-record-after-a-snapshot"] = freshPreview == skippedURL
                && service.latestDownloadRecordCalls == 2

            let pixabay = taskCommands.pixabay
            let imageService = taskCommands.images
            let originalActivities = pixabay.downloadActivities, originalImageActivities = imageService.downloadActivities
            let originalProgress = pixabay.downloadProgressByID, originalImageProgress = imageService.progress
            do {
                defer {
                    pixabay.downloadActivities = originalActivities; imageService.downloadActivities = originalImageActivities
                    pixabay.downloadProgressByID = originalProgress; imageService.progress = originalImageProgress
                }
                let attemptID = UUID(), nextAttempt = UUID(), date = Date(timeIntervalSince1970: 142)
                let pixiv = OnlineImageAssetID(source: .pixiv, artworkID: "42", pageIndex: 1)
                let wallhaven = OnlineImageAssetID(source: .wallhaven, artworkID: "42")
                pixabay.downloadActivities = [.init(itemID: 42, attemptID: attemptID,
                    title: "Video", phase: .preparing, previewURL: browserURL, createdAt: date)]
                imageService.downloadActivities = [
                    .init(itemID: pixiv, attemptID: attemptID, title: "Art", phase: .transferring, previewURL: browserURL, createdAt: date),
                    .init(itemID: wallhaven, attemptID: nextAttempt, title: "Still", phase: .queued, previewURL: nil, createdAt: date)]
                pixabay.downloadProgressByID = [42: 0.25]; imageService.progress = [pixiv: 0.75]
                let current = taskCommands.snapshot().active
                checks["mixed-task-rows-retain-the-previous-steam-order"] =
                    current.count == 7 && Array(current.prefix(4)).map(\.id) == previewSnapshot.active.map(\.id)
                let online = Array(current.suffix(3))
                let expected = [
                    DownloadTaskIdentity(reference: .init(provider: .pixabay, sourceID: "42"), attemptID: attemptID.uuidString),
                    .init(reference: pixiv.reference, attemptID: attemptID.uuidString),
                    .init(reference: wallhaven.reference, attemptID: nextAttempt.uuidString)]
                checks["online-task-rows-keep-source-order-and-namespace-even-with-same-attempt"] =
                    online.map(\.id) == expected && online.map(\.title) == ["Video", "Art", "Still"]
                    && online.map(\.recordedAt) == [date, date, date] && online.allSatisfy { $0.actions == [.cancel] }
                checks["online-task-rows-use-provider-progress-and-preview-key"] =
                    online.map { $0.progress?.fraction } == [0.25, 0.75, nil]
                    && online.map { $0.progress?.phase } == [.preparing, .transferring, .queued]
                    && online.map(\.thumbnailKey) == [browserURL.absoluteString, browserURL.absoluteString + "fixture", nil]
                pixabay.downloadActivities = []
                let imageOnly = taskCommands.snapshot().active
                imageService.downloadActivities = []
                let steamOnly = taskCommands.snapshot().active
                pixabay.downloadActivities = [.init(itemID: 42, attemptID: attemptID,
                    title: "Video", phase: .preparing, previewURL: browserURL, createdAt: date)]
                let videoOnly = taskCommands.snapshot().active
                checks["removing-either-online-source-keeps-surviving-task-order"] =
                    imageOnly.map(\.id) == previewSnapshot.active.map(\.id) + Array(expected.dropFirst())
                    && steamOnly.map(\.id) == previewSnapshot.active.map(\.id)
                    && videoOnly.map(\.id) == previewSnapshot.active.map(\.id) + [expected[0]]
            }
            let original = pixabay.downloadedContent
            let receiptID = DownloadTaskIdentity(reference: .init(provider: .pixabay, sourceID: "42"), attemptID: "frozen")
            defer { pixabay.downloadedContent = original; service.onBrowserPreview = nil }
            // A corrupt ledger does not affect startup. First actual use reads once,
            // reports the error, and never rewrites or silently retries corrupt data.
            let lateURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let late = ToolbarTaskCommands(historyURL: lateURL)
            let broken = Data("broken".utf8)
            try broken.write(to: lateURL)
            let deferred = late.historyError == nil && late.history == nil && late.historyError != nil
            let raw = try Data(contentsOf: lateURL)
            try FileManager.default.removeItem(at: lateURL)
            checks["download-history-opens-on-first-use-and-retains-failure"] =
                deferred && raw == broken && late.history == nil
            try taskCommands.history?.record(.init(id: receiptID, title: "Local video", outcome: .completed, recordedAt: nil))
            pixabay.downloadedContent.entries = [
                .init(id: 42, isAvailable: true, thumbnailSourceKey: "first", localURL: recordURL),
                .init(id: 42, isAvailable: false, thumbnailSourceKey: "duplicate", localURL: skippedURL)]
            service.onBrowserPreview = { pixabay.downloadedContent.entries = [] }
            let frozen = taskCommands.snapshot().history.first { $0.id == receiptID }
            let missing = taskCommands.snapshot().history.first { $0.id == receiptID }
            checks["receipt-keeps-first-record-captured-before-preview-callbacks"] =
                frozen?.thumbnailKey == "first" && frozen?.actions == [.removeHistory, .revealFile]
            checks["next-snapshot-rechecks-missing-source-before-retrying"] =
                missing?.thumbnailKey == nil && missing?.actions == [.removeHistory, .retry]
            try taskCommands.history?.remove(receiptID)
        }
'''


class LibraryRemoteToolbarTests(unittest.TestCase):
    def test_online_image_menu_disables_duplicate_starts_during_transfer(self):
        app = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryOnlineImages.swift'
        commands = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryCommands.swift'
        recovery = ROOT / 'MyWallpaperX/App/Library/WallpaperLibraryDownloadRecovery.swift'
        fixture = ROOT / 'script/tests/fixtures/library/OnlineImageMenuHarness.swift'
        sources = [ROOT / 'MyWallpaperX' / path for path in [
            'Shared/Components/ActionMenuItem.swift', 'Shared/UI/Inspector/WallpaperInspectorActions.swift', 'Shared/UI/WallpaperOpenWithMenu.swift', 'Models/WallpaperReference.swift',
            'Models/WallpaperContent.swift', 'Models/WallpaperLibraryPage.swift', 'Core/OnlineImages/OnlineImageModels.swift',
            'Core/OnlineImages/OnlineImageContentProjection.swift']]
        browser = ROOT / "MyWallpaperX/Modules/OnlineImages/UI/OnlineImageBrowserController.swift"
        observed = [app, browser, commands, recovery, fixture, *sources, CATALOG, Path(__file__),
                    ROOT / 'script/tests/steam/test_steam_library_interactions.py',
                    ROOT / 'script/tests/ui/test_ui_library_algorithms.py']
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed}
        actual = '\n'.join(method(app.read_text(), name) for name in (
            '    private func menu(', '    private func downloadFirst(', '    private func page(',
            '    func selectedPrimaryAction(', '    func selectedOrganizationActions('))
        self.assertEqual(actual.count('NSWorkspace.shared.open('), 1)
        actual = actual.replace('NSWorkspace.shared.open(', 'MenuBrowser.open(')
        actual_recovery = declaration(recovery.read_text(), '@MainActor enum WallpaperLibraryDownloadRecovery')
        self.assertEqual(actual_recovery.count('NSWorkspace.shared.open('), 1)
        actual_recovery = actual_recovery.replace('@MainActor enum ', '@MainActor private enum ', 1)
        actual_recovery = actual_recovery.replace('NSWorkspace.shared.open(', 'MenuBrowser.open(')
        template = fixture.read_text()
        self.assertEqual(template.count('// ACTUAL_IMAGE_MENU'), 1)
        for marker, body in {
            '// ACTUAL_CURRENT_ARTWORK': declaration(browser.read_text(), '    func currentArtwork('),
            '// ACTUAL_LIBRARY_FAVORITE_STATE': declaration(commands.read_text(), 'nonisolated struct WallpaperLibraryFavoriteActionState'),
            '// ACTUAL_LIBRARY_CONTEXT_MENU': declaration(commands.read_text(), '    func contextMenu('),
            '// ACTUAL_LIBRARY_DOWNLOAD_RECOVERY': actual_recovery,
            '// ACTUAL_LIBRARY_PRIMARY': '\n'.join(declaration(commands.read_text(), signature) for signature in (
                '    func makePrimaryAction(', '    func makeApplyAction(')),
        }.items():
            self.assertEqual(template.count(marker), 1)
            template = template.replace(marker, body)
        with tempfile.TemporaryDirectory(prefix='mwx-online-image-menu-', dir='/private/tmp') as directory:
            work = Path(directory)
            frozen = []
            for path in sources:
                target = work / path.name; shutil.copy2(path, target); frozen.append(str(target))
            harness = work / 'Checks.swift'
            harness.write_text(template.replace('// ACTUAL_IMAGE_MENU', actual))
            binary = prepare_native_app(work, 'OnlineImageMenu')
            compile_menu_catalog(binary)
            built = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *frozen, str(harness), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            run = subprocess.run([str(binary), '-AppleLanguages', '(zh-Hans)'],
                capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertTrue(run.stdout.strip(), run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for source in ('wallhaven', 'pixiv'):
                for scenario in (
                    'idle-menu-starts-both-original-download-intents',
                    'idle-actions-keep-the-clicked-artwork-and-apply-meaning',
                    'busy-menu-disables-start-actions-and-keeps-cancel-source-author',
                    'cancel-dispatches-to-the-existing-transfer-and-restores-starts',
                    'stale-online-menu-does-not-cancel-new-attempt',
                    'fresh-online-menu-cancels-new-attempt',
                    'stale-library-menu-does-not-cancel-new-attempt',
                    'fresh-library-menu-cancels-new-attempt',
                    'held-menu-cannot-start-on-a-different-page',
                    'owned-modal-input-domain-revokes-held-download',
                    'published-content-keeps-native-library-actions-without-download-duplicates',
                    'remote-idle-has-one-source-page',
                    'remote-busy-has-one-source-page',
                    'composed-recovery-retries-the-fixed-reference',
                    'held-page-revokes-recovery-and-source-page',
                    'epoch-and-modal-revoke-recovery-without-losing-webpage',
                    'read-only-recovery-fallback-retains-one-online-source-page',
                    'read-only-source-page-remains-usable',
                    'read-only-busy-keeps-one-cancel',
                    'ordinary-library-keeps-original-recovery-page-and-retry',
                    'ordinary-library-recovery-page-keeps-reference',
                ):
                    self.assertIs(checks[f'{source}-{scenario}'], True, run.stdout + run.stderr)
                for availability in ('available', 'unavailable'):
                    for scenario in (
                        'idle-retains-shared-actions-without-transfer-duplicates',
                        'busy-has-one-shared-cancel-and-keeps-original-actions',
                        'cancel-dispatches-once-to-the-fixed-asset',
                        'held-page-revokes-shared-cancel',
                        'modal-domain-revokes-shared-cancel',
                        'selection-session-revokes-shared-cancel',
                        'reset-revokes-shared-cancel',
                        'next-menu-retains-one-cancel',
                        'idle-has-one-source-page-and-preserves-retry',
                        'busy-has-one-source-page-and-preserves-retry',
                        'source-page-keeps-clicked-artwork',
                    ):
                        self.assertIs(checks[f'{source}-local-{availability}-{scenario}'], True,
                                      run.stdout + run.stderr)
            self.assertIs(checks['pixiv-author-command-remains-available'], True, run.stdout + run.stderr)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            print(json.dumps(checks, sort_keys=True))
        self.assertEqual(hashes, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed})

    def test_signout_service_keeps_confirmed_account_intent(self):
        service = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService.swift'
        fixture = ROOT / 'script/tests/fixtures/ui/LibraryToolbarSignoutHarness.swift'
        parser = ROOT / 'script/tests/steam/test_steam_library_interactions.py'
        paths = [service, fixture, parser, CATALOG, Path(__file__)]
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}
        actual = method(service.read_text(), '    func signOutEverywhere(')
        template = fixture.read_text()
        self.assertEqual(template.count('// PRODUCTION_SIGNOUT'), 1)
        with tempfile.TemporaryDirectory(prefix='mwx-toolbar-signout-', dir='/private/tmp') as directory:
            work = Path(directory)
            source = work / 'Signout.swift'
            source.write_text(template.replace('// PRODUCTION_SIGNOUT', actual))
            binary = prepare_native_app(work, 'LibraryToolbarSignout')
            compile_menu_catalog(binary)
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                str(source), '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary), '-AppleLanguages', '(zh-Hans)'],
                capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertTrue(run.stdout.strip(), run.stderr)
            checks = json.loads(run.stdout)
            print(json.dumps(checks, sort_keys=True))
            self.assertEqual(len(checks), 11)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            self.assertEqual(hashes, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths})

    def test_original_source_commands_and_native_overflow(self):
        relative = [
            'App/MainWindow/Toolbar/BrowseSearchVisibility.swift',
            'Shared/Components/ActionMenuItem.swift', 'Shared/Components/WallpaperLibraryGridMetrics.swift',
            'Shared/Components/WallpaperLibraryZoomControl.swift', 'Shared/UI/ToolbarMenuPopover.swift',
            'Shared/Components/WallpaperLibraryControlStyle.swift',
            'Shared/UI/WallpaperFilterPanelController.swift', 'Shared/UI/WallpaperLibrarySheetPresentation.swift',
            'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/DownloadTask.swift', 'Core/Thumbnails/ThumbnailRequest.swift',
            'Core/OnlineImages/OnlineImageModels.swift',
            'Modules/Downloads/Core/DownloadHistoryStore.swift', 'Modules/Downloads/Core/DownloadTaskProjection.swift',
            'Modules/Downloads/UI/DownloadTaskRowPresentation.swift',
            'Modules/Downloads/UI/DownloadTaskRowView.swift', 'Modules/Downloads/UI/DownloadTasksPopover.swift',
            'Modules/SteamWorkshop/Core/Browse/SteamWorkshopBrowseFilters.swift',
            'Modules/SteamWorkshop/Core/Browse/SteamWorkshopService+BrowserSupport.swift',
            'Modules/SteamWorkshop/Core/Browse/SteamWorkshopAgeRatingSupport.swift',
            'Modules/SteamWorkshop/UI/SteamWorkshopFilterPanel.swift',
            'Modules/SteamWorkshop/Core/Downloads/SteamWorkshopDownloadTaskProjection.swift',
            'Modules/SteamWorkshop/UI/SteamWorkshopBrowseControls.swift',
            'Modules/SteamWorkshop/UI/SteamWorkshopBrowseControls+Actions.swift',
            'Modules/SteamWorkshop/UI/SteamWorkshopBrowseControls+Configuration.swift',
            'Modules/Pixabay/Core/PixabayModels.swift',
            'Modules/Pixabay/UI/PixabayBrowseControls.swift',
            'Modules/Pixabay/UI/PixabayFilterPanel.swift',
        ]
        paths = [ROOT / 'MyWallpaperX' / path for path in relative]
        paths.append(ROOT / 'script/tests/fixtures/shared/NativeAppHarness.swift')
        paths.append(ROOT / 'script/tests/fixtures/ui/NativeFilterPanelSnapshot.swift')
        paths.append(ROOT / 'script/tests/fixtures/ui/ToolbarMenuAnchorChecks.swift')
        paths.append(ROOT / 'script/tests/fixtures/steam/SteamKeywordToolbarChecks.swift')
        fixture = ROOT / 'script/tests/fixtures/ui/LibraryRemoteToolbarHarness.swift'
        tasks = ROOT / 'MyWallpaperX/App/DownloadTasksController.swift'
        models = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift'
        service = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService.swift'
        navigation = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/Browse/SteamWorkshopService+BrowseNavigation.swift'
        filtering = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadFiltering.swift'
        accessors = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+DownloadAccessors.swift'
        api_models = service.with_name('SteamWorkshopAPIModels.swift')
        catalog = ROOT / 'MyWallpaperX/Resources/Localizable.xcstrings'
        observed = [*paths, fixture, tasks, models, service, navigation, filtering, accessors, api_models, catalog, Path(__file__), ROOT / 'script/tests/support/native_app_harness.py',
                    ROOT / 'script/tests/ui/test_ui_library_algorithms.py']
        hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed}
        template = fixture.read_text()
        lookup = method(accessors.read_text(), '    func latestDownloadRecord(').replace(
            'SteamWorkshopDownloadRecord', 'ToolbarDownloadRecord')
        lookup = lookup.replace('{', '{\n        latestDownloadRecordCalls += 1', 1)
        task_source = tasks.read_text()
        history_start = task_source.index('    private enum HistoryRead {')
        history_owner = task_source[history_start:task_source.index('    private var subscriptions', history_start)]
        for marker, content in {
            '// ACTUAL_STEAM_SEARCH_ORDER': declaration(api_models.read_text(), 'struct SteamWorkshopSearchOrder:'),
            '// ACTUAL_STEAM_QUERY_FIELDS': '\n'.join(
                line for line in service.read_text().splitlines()
                if any(f'@Published var {name} ' in line or f'@Published var {name}:' in line
                       for name in ('discoverySearchOrder', 'browsingNeedsSignIn'))
            ) + '\n' + '\n'.join(declaration(service.read_text(), signature) for signature in [
                '    @Published var source:', '    @Published var browserContentMode:',
                '    @Published var trendingWindow:', '    @Published var facetFilters:',
                '    @Published var personalSort:', '    @Published var browserQuery:']).replace(
                    '            guard !isUpdatingBrowserQueryProgrammatically',
                    '            queries.append(browserQuery)\n            guard !isUpdatingBrowserQueryProgrammatically'),
            '// ACTUAL_STEAM_QUERY_ACTIONS': method(navigation.read_text(), '    func setBrowserQuery(')
                + '\n' + method(filtering.read_text(), '    func clearFilters('),
            '// ACTUAL_TASK_MODELS': '\n'.join(declaration(models.read_text(), signature) for signature in [
                'enum SteamDownloadJobState:', 'struct SteamDownloadJob:',
                'enum SteamDownloadHistoryOutcome:', 'struct SteamDownloadHistoryEntry:']),
            '// ACTUAL_HISTORY_OWNER': history_owner.strip().replace('private var history:', 'fileprivate var history:').replace(
                'private var historyError:', 'fileprivate var historyError:'),
            '// ACTUAL_TASK_COMMANDS': '\n'.join(method(tasks.read_text(), signature) for signature in [
                '    func makePopoverController(', '    private func snapshot(', '    private func perform(',
                '    private func clearHistory(', '    private func updateSteamHistory(', '    private func prepareHistorySources(',
                '    private func steamPhase(', '    private func steamPreviewURL(']),
            '// ACTUAL_DOWNLOAD_LOOKUP': '    var latestDownloadRecordCalls = 0\n' + lookup,
            '// BROWSER_PREVIEW_LEAF': BROWSER_PREVIEW_LEAF,
            '// TASK_SNAPSHOT_PREVIEW_CHECKS': TASK_SNAPSHOT_PREVIEW_CHECKS,
        }.items():
            self.assertEqual(template.count(marker), 1)
            template = template.replace(marker, content)
        with tempfile.TemporaryDirectory(prefix='mwx-remote-toolbar-', dir='/private/tmp') as directory:
            work = Path(directory)
            copies = []
            for path in paths:
                copied = work / path.name
                if path.name == 'ToolbarMenuPopover.swift':
                    actual = path.read_text()
                    popup = '        menu.popUp(positioning: nil, at: point, in: anchor)'
                    self.assertEqual(actual.count(popup), 1)
                    copied.write_text(actual.replace(popup, '        ToolbarMenuAnchorProbe.record(point, in: anchor)\n' + popup))
                else:
                    shutil.copy2(path, copied)
                copies.append(str(copied))
            harness = work / 'Checks.swift'; harness.write_text(template); copies.append(str(harness))
            binary = prepare_native_app(work, 'LibraryRemoteToolbar')
            resources = binary.parents[1] / 'Resources'
            resources.mkdir()
            localization = subprocess.run(['xcrun', 'xcstringstool', 'compile', str(catalog),
                '--language', 'zh-Hans', '--output-directory', str(resources)],
                capture_output=True, text=True, timeout=30)
            self.assertEqual(localization.returncode, 0, localization.stdout + localization.stderr)
            build = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-warnings-as-errors', '-parse-as-library',
                *copies, '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = run_native_app(binary, ['-AppleLanguages', '(zh-Hans)'], timeout=35)
            if destination := os.environ.get('MWX_REMOTE_TOOLBAR_PROOF_DIR'):
                proof = Path(destination); proof.mkdir(parents=True, exist_ok=True)
                (proof / 'compile.log').write_text(build.stdout + build.stderr)
                (proof / 'stdout.log').write_text(run.stdout)
                (proof / 'stderr.log').write_text(run.stderr)
                (proof / 'inputs.json').write_text(json.dumps(hashes, indent=2) + '\n')
            self.assertEqual(run.launch_returncode, 0, run.stdout + run.stderr)
            for diagnostic in ('Unable to simultaneously satisfy constraints', 'Conflicting constraints detected'):
                self.assertNotIn(diagnostic, run.stderr)
            self.assertTrue(run.stdout.strip(), run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            print(json.dumps(checks, sort_keys=True))
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True, run.stdout + run.stderr)
            self.assertEqual(hashes, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in observed})


if __name__ == '__main__':
    unittest.main()
