"""Execute production detail and navigation owners with an offline Steam transport."""
from pathlib import Path
import os
import json
import subprocess
import shutil
import tempfile
import unittest
from script.tests.steam.test_steam_library_interactions import method

ROOT = Path(__file__).resolve().parents[3]
CORE = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core'

class SteamDetailNavigationTests(unittest.TestCase):
    def test_inspector_publications_use_current_selection_and_own_close_token(self):
        source = (ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserView.swift').read_text()
        observer = method(source, '        service.$selectedBrowserItem') + '.store(in: &cancellables)'
        host_observer = method(source, '    private func observeInspectorHost(')
        host_observer = host_observer[host_observer.index('        NotificationCenter.default.publisher(for: .inspectorHostDidPresent)'):].split('\n\n', 1)[0]
        methods = '\n'.join(method(source, signature) for signature in (
            '    private func refreshInspectorActions(', '    private func syncSelectedInspectorItem(', '    private func makePresentation(',
            '    private func handleInspectorDidPresent(', '    private func handleInspectorDidClose('))
        harness = r'''
import AppKit
import Combine
enum ModuleIdentifier: String { case steamWorkshop, videoLibrary }
extension Notification.Name {
    static let inspectorHostOpenRequested = Notification.Name("open")
    static let inspectorHostCloseRequested = Notification.Name("close")
    static let inspectorHostMountContentRequested = Notification.Name("mount")
    static let inspectorHostDidPresent = Notification.Name("present")
}
struct SteamWorkshopBrowserItem { let id: String; var title: String { id }; var author: String { "Author" } }
@MainActor final class DetailServiceLeaf {
    @Published var selectedBrowserItem: SteamWorkshopBrowserItem?
    var currentPageTitle = "Workshop", dismissals = 0
    func dismissItemDetail() { dismissals += 1; selectedBrowserItem = nil }
}
@MainActor final class BrowserInspectorProbe {
    final class DetailViewLeaf { func updateLibraryActions(_ actions: Int?) {} }
    let service = DetailServiceLeaf()
    let selectionProbe = WallpaperLibrarySelectionProbe()
    lazy var selection = selectionProbe.binding
    var inspectorDetailView: DetailViewLeaf?
    var makeInspectorActions: ((SteamWorkshopBrowserItem) -> Int?)?
    var cancellables = Set<AnyCancellable>()
    var latestInspectorItem: SteamWorkshopBrowserItem?
    var visibleCardID: String?, lastRequestedCardID: String?
    var isHandlingHostClose = false
    var removals = 0, installs: [String] = []
    func bind() { // OBSERVER
        // HOST_OBSERVER
    }
    func installInspectorContent(for item: SteamWorkshopBrowserItem) { installs.append(item.id) }
    func removeInspectorContent() { removals += 1 }
    // METHODS
}
@main struct Checks {
    @MainActor static func main() async throws {
        let probe = BrowserInspectorProbe()
        var opened: [String] = []
        let observation = NotificationCenter.default.addObserver(forName: .inspectorHostOpenRequested,
            object: nil, queue: .main) { note in
            if let request = note.object as? InspectorHostRequest { opened.append(request.token.cardID) }
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        func note(_ id: String, module: ModuleIdentifier = .steamWorkshop) -> Notification {
            let request = InspectorHostRequest(token: .init(module: module, cardID: id), title: id)
            return Notification(name: Notification.Name("host-event"), object: request)
        }
        probe.bind()
        probe.service.selectedBrowserItem = .init(id: "old-author-item")
        probe.service.selectedBrowserItem = .init(id: "current-item")
        try await Task.sleep(for: .milliseconds(40))
        var checks = ["queued-publisher-never-reopens-a-superseded-inspector":
            !opened.isEmpty && opened.allSatisfy { $0 == "current-item" }]
        let installsBeforePresent = probe.installs.count
        NotificationCenter.default.post(name: .inspectorHostDidPresent, object: note("current-item").object)
        checks["real-host-publisher-installs-current-details-before-post-returns"] =
            probe.installs.count == installsBeforePresent + 1 && probe.installs.last == "current-item"
            && probe.visibleCardID == "current-item"
        let ownInstalls = probe.installs.count
        NotificationCenter.default.post(name: .inspectorHostDidPresent, object: note("current-item", module: .videoLibrary).object)
        checks["other-module-present-cannot-install-browser-details"] = probe.installs.count == ownInstalls
        NotificationCenter.default.post(name: .inspectorHostDidPresent, object: note("steamWorkshop:current-item:" + UUID().uuidString).object)
        checks["Coordinator-token-present-cannot-install-browser-details"] = probe.installs.count == ownInstalls
        probe.handleInspectorDidPresent(note("current-item"))
        probe.handleInspectorDidClose(note("old-author-item"))
        checks["old-close-cannot-dismiss-current-browser-details"] = probe.service.selectedBrowserItem?.id == "current-item"
            && probe.visibleCardID == "current-item" && probe.service.dismissals == 0
        probe.service.selectedBrowserItem = .init(id: "current-item")
        try await Task.sleep(for: .milliseconds(40))
        probe.handleInspectorDidPresent(note("current-item"))
        probe.handleInspectorDidClose(note("current-item:local-inspection-lease"))
        checks["local-download-close-cannot-dismiss-browser-owned-inspector"] = probe.service.selectedBrowserItem?.id == "current-item"
            && probe.visibleCardID == "current-item" && probe.service.dismissals == 0
        probe.visibleCardID = "retired-item"; probe.lastRequestedCardID = "retired-item"
        probe.service.selectedBrowserItem = .init(id: "current-item")
        probe.handleInspectorDidClose(note("retired-item"))
        checks["visible-old-close-before-new-publication-keeps-new-source-selection"] =
            probe.service.selectedBrowserItem?.id == "current-item" && probe.service.dismissals == 0
        try await Task.sleep(for: .milliseconds(40))
        probe.handleInspectorDidPresent(note("current-item"))
        let previousDismissals = probe.service.dismissals
        probe.handleInspectorDidClose(note("current-item"))
        checks["matching-browser-close-still-releases-details-once"] = probe.service.selectedBrowserItem == nil
            && probe.visibleCardID == nil && probe.lastRequestedCardID == nil && probe.service.dismissals == previousDismissals + 1
        probe.handleInspectorDidClose(note("current-item"))
        checks["duplicate-close-cannot-repeat-source-dismissal"] = probe.service.dismissals == previousDismissals + 1
        probe.service.selectedBrowserItem = .init(id: "visible-before-range")
        try await Task.sleep(for: .milliseconds(40))
        probe.handleInspectorDidPresent(note("visible-before-range"))
        var closed: [String] = []
        let closeObservation = NotificationCenter.default.addObserver(forName: .inspectorHostCloseRequested,
            object: nil, queue: .main) { note in
            if let id = (note.object as? InspectorHostDismissRequest)?.cardID { closed.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(closeObservation) }
        // A local grid may still be selecting while online browsing owns a single detail.
        probe.selectionProbe.state.isSelecting = true
        probe.refreshInspectorActions()
        checks["local-range-does-not-dismiss-the-online-inspector"] =
            probe.service.selectedBrowserItem?.id == "visible-before-range"
            && probe.latestInspectorItem?.id == "visible-before-range" && closed.isEmpty
        let openCount = opened.count
        probe.service.selectedBrowserItem = .init(id: "queued-in-range")
        try await Task.sleep(for: .milliseconds(40))
        checks["queued-online-detail-still-follows-the-source-selection"] =
            probe.service.selectedBrowserItem?.id == "queued-in-range"
            && probe.latestInspectorItem?.id == "queued-in-range"
            && opened.count == openCount + 1 && opened.last == "queued-in-range"
        probe.handleInspectorDidPresent(note("queued-in-range"))
        probe.service.selectedBrowserItem = nil
        try await Task.sleep(for: .milliseconds(40))
        checks["clearing-online-selection-closes-only-its-current-detail"] =
            probe.latestInspectorItem == nil && closed == ["queued-in-range"]
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
'''.replace('// OBSERVER', observer).replace('// HOST_OBSERVER', host_observer).replace('// METHODS', methods)
        with tempfile.TemporaryDirectory(prefix='mwx-browser-inspector-', dir='/private/tmp') as directory:
            work = Path(directory); actual = work / 'Checks.swift'; actual.write_text(harness)
            sources = [ROOT / 'MyWallpaperX/Shared/UI' / name for name in (
                'Inspector/InspectorHost.swift', 'Inspector/InspectorHostActions.swift',
                'WallpaperLibrarySheetPresentation.swift')]
            sources += [ROOT / 'MyWallpaperX/Models' / name for name in
                ('WallpaperReference.swift', 'WallpaperContent.swift', 'WallpaperLibraryPage.swift')]
            sources.append(ROOT / 'script/tests/fixtures/ui/WallpaperLibrarySelectionProbe.swift')
            binary = work / 'checks'
            result = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5',
                '-default-isolation', 'MainActor', *map(str, sources), str(actual), '-o', str(binary)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            checks = json.loads(result.stdout)
            for name, value in checks.items():
                with self.subTest(name=name): self.assertIs(value, True)

    def test_official_detail_count_formats_keep_current_locale_and_missing_fields(self):
        swiftc = shutil.which('swiftc') or 'swiftc'
        read = lambda path: (CORE / path).read_text()
        sources = ['import Foundation', 'struct SteamWorkshopService {}',
                   '#if os(Linux)\nextension String { nonisolated init(localized value: String) { self = value } }\n#endif',
                   read('SteamWorkshopService+ParsingUtilities.swift')]
        models = read('SteamWorkshopModels.swift')
        sources += [method(models, name) for name in (
            'nonisolated enum SteamWorkshopPreviewAssetKind', 'nonisolated struct SteamWorkshopDetailField',
            'nonisolated struct SteamWorkshopBrowserItem')]
        filters = read('Browse/SteamWorkshopBrowseFilters.swift')
        sources += [method(filters, name) for name in (
            'nonisolated func steamWorkshopTagMatches', 'nonisolated struct SteamWorkshopBrowserContentMode',
            'struct SteamWorkshopAgeRatingFilter', 'enum SteamWorkshopCategoryFilter')]
        sources += [method((ROOT / 'MyWallpaperX/Models/WallpaperContent.swift').read_text(),
                           'nonisolated enum WallpaperContentRating'),
                    method(read('Browse/SteamWorkshopAgeRatingSupport.swift'),
                           'nonisolated enum SteamWorkshopContentRatingSupport'),
                    method(read('Browse/SteamWorkshopQueryClient.swift'), 'struct SteamWorkshopQueryItem:'),
                    'extension SteamWorkshopService {\n'
                    + method(read('Library/SteamWorkshopService+LibraryRecords.swift'),
                             '    nonisolated static func creatorID(') + '\n}',
                    'extension SteamWorkshopBrowserItem {\n'
                    + method(read('Browse/SteamWorkshopService+SteamKitBrowse.swift'),
                             '    @MainActor static func makeDetailed(') + '\n}']
        harness = r'''
@main enum CountProjection {
    @MainActor static func main() {
        func expected(_ count: Int?) -> String? {
            count.map { number in
                let fresh = NumberFormatter()
                fresh.numberStyle = .decimal
                return fresh.string(from: NSNumber(value: number)) ?? "\(number)"
            }
        }
        let fallback = SteamWorkshopBrowserItem.placeholder(id: "1234567", title: "Older",
            detailURL: URL(string: "https://example.test")!, categoryText: nil)
        let labels = ["Subscriptions", "Favorited", "Lifetime Subscriptions", "Lifetime Favorited"]
        let values: [Int?] = [nil, 0, 1, -1, 1_234, -100_001, Int.max, Int.min]
        for (i, a) in values.enumerated() {
            for b in values {
                for c in values {
                    for d in values {
                        let kind = i.isMultiple(of: 2) ? "Web" : "Scene"
                        let links = SteamWorkshopQueryItem.Links(publishedFileId: fallback.id,
                            creatorSteamId: nil, previewUrl: nil, creatorAvatarUrl: nil)
                        let item = SteamWorkshopQueryItem(links: links, title: "Current",
                            description: nil, fileSize: nil, timeUpdated: nil, timeCreated: nil,
                            timeSubscribed: nil, consumerAppId: 431960, visibility: nil, banned: nil,
                            banReason: nil, subscriptions: a, favorited: b, lifetimeSubscriptions: c,
                            lifetimeFavorited: d, views: nil, dependencyIds: [], tags: [kind, "Everyone"])
                        let detail = SteamWorkshopBrowserItem.makeDetailed(from: item, fallback: fallback)
                        let expectedValues = [a, b, c, d].map(expected)
                        let actualValues = [detail.subscriptionsText, detail.favoritesText,
                            detail.lifetimeSubscriptionsText, detail.lifetimeFavoritesText]
                        precondition(zip(actualValues, expectedValues).allSatisfy { actual, wanted in
                            guard let actual, let wanted else { return actual == nil && wanted == nil }
                            return actual.utf8.elementsEqual(wanted.utf8)
                        })
                        let expectedFields = zip(labels, expectedValues).compactMap { label, value in
                            value.map { SteamWorkshopDetailField(label: label, value: $0) }
                        }
                        precondition(detail.detailFields.filter { labels.contains($0.label) } == expectedFields)
                        precondition(detail.id == fallback.id && detail.title == "Current"
                            && detail.detailLoaded == true && detail.workshopTypeText == kind)
                    }
                }
            }
        }
        print("4096 detail counts and optional fields PASS")
    }
}
'''
        with tempfile.TemporaryDirectory(prefix='mwx-official-detail-counts-') as folder:
            work = Path(folder)
            source = work / 'Checks.swift'
            source.write_text('\n'.join(sources) + '\n' + harness)
            binary = work / 'check'
            result = subprocess.run([swiftc, '-parse-as-library', str(source), '-o', str(binary)],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('4096 detail counts and optional fields PASS', result.stdout)

    def test_detail_repair_and_author_navigation(self):
        browse = (CORE / 'Browse/SteamWorkshopService+SteamKitBrowse.swift').read_text()
        detail = (CORE / 'Browse/SteamWorkshopService+ItemDetailPresentation.swift').read_text()
        nav = (CORE / 'Browse/SteamWorkshopService+BrowseNavigation.swift').read_text()
        download = (CORE / 'Downloads/SteamWorkshopService+DownloadSelection.swift').read_text()
        loading = (CORE / 'Browse/SteamWorkshopService+BrowsePageLoading.swift').read_text()
        recovery = (CORE / 'Browse/SteamWorkshopService+BrowseStateRecovery.swift').read_text()
        models = (CORE / 'SteamWorkshopModels.swift').read_text()
        api = (CORE / 'SteamWorkshopAPIModels.swift').read_text()
        view = (ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserView.swift').read_text()
        controls = (ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryControlStyle.swift').read_text()
        feedback = '\n'.join(method(view, signature) for signature in (
            '    private enum ContentState:', '    private func contentState(',
            '    private var loadingText:', '    private var emptyStateMessage:',
            '    private var personalLoginGuidance:', '    private func syncContent('))
        feedback = feedback.replace('    func contentState() -> ContentState',
                                    '    private func contentState() -> ContentState')
        with tempfile.TemporaryDirectory(prefix='mwx-detail-navigation-', dir='/private/tmp') as temporary:
            work = Path(temporary)
            service = (CORE / 'SteamWorkshopService.swift').read_text()
            channel = next(line.strip() for line in service.splitlines() if 'let windowNavigationRequests =' in line)
            fragments = ['import AppKit\nimport Combine\nimport Foundation',
                         method(nav, 'nonisolated enum SteamWorkshopWindowDestination:')]
            fragments += [method(models, start) for start in [
                'nonisolated enum SteamWorkshopPreviewAssetKind',
                'nonisolated struct SteamWorkshopDetailField', 'nonisolated struct SteamWorkshopBrowserItem']]
            fragments += [method(api, start) for start in ['enum SteamWorkshopBrowseContext',
                'struct SteamWorkshopDiscoveryBrowseSnapshot', 'enum SteamWorkshopAuthorReturnDestination',
                'struct SteamWorkshopAuthorReturnContext',
                'enum SteamWorkshopBrowseSection', 'struct SteamWorkshopSearchOrder',
                'nonisolated struct SteamWorkshopDetailCacheSnapshot']]
            cache = (CORE/'Library/SteamWorkshopService+LibraryRecords.swift').read_text()
            fragments.append('enum DiskCacheProbe {\n'
                'enum Constants { static let detailCacheTTL: TimeInterval = 86400 }\n'
                'static func detailCacheFileURL(id: String) -> URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!).appendingPathComponent(id + ".json") }\n'
                + method(cache, '    nonisolated static func loadDetailCache(') + '\n'
                + method(cache, '    nonisolated static func loadDetailCacheSnapshot(') + '\n}')
            wire = (ROOT / 'script/tests/fixtures/steam/SteamQueryHarness.swift').read_text()
            fragments.append(method(wire, 'final class QueryTransport'))
            fragments.append(browse[browse.index('@MainActor\nfinal class SteamKitBrowseStore'):])
            start = browse.index('extension SteamWorkshopBrowserItem {')
            fragments.append(browse[start:browse.index('/// 分页与代际状态', start)])
            fragments.append('extension SteamWorkshopService {\n' + '\n'.join([
                method(browse, '    func fetchWorkshopItemViaSteamKit('),
                *[method(detail, start) for start in ['    func presentItemDetail(',
                    '    func dismissItemDetail(', '    func cancelSelectedItemDetailRefresh(',
                    '    func retryInspectorDetailRefresh(', '    private func retryInspectorPreviewLoad(',
                    '    func refreshSelectedDownloadInspectorDetailIfNeeded(',
                    '    func persistRefreshedDownloadMetadata(',
                    '    func openAuthorWorkshopFromLocalDownloadMetadata(', '    func resolveCachedDownloadAuthorMetadata(',
                    '    nonisolated static func unresolvedDownloadItem(']],
                detail[detail.index('    private enum DetailConsumer'):detail.rindex('\n}')],
                *[method(nav, start) for start in ['    var canReturnFromBrowse:',
                    '    func showMySubscriptions(', '    func returnFromBrowseSubpage(',
                    '    func enterBrowseSection(', '    func invalidatePersonalBrowseSnapshot(',
                    '    func showAuthorWorkshop(',
                    '    func returnToDiscoveryBrowse(', '    func requestSteamWorkshopBrowserSelection(',
                    '    func updateDisplayedBrowserItems(',
                    '    func makeDiscoveryBrowseSnapshot(', '    func restoreDiscoveryBrowseSnapshot(']],
                method((CORE/'Browse/SteamWorkshopService+BrowseHydration.swift').read_text(), '    func mergeBrowserItem('),
                *[method((CORE/'Browse/SteamWorkshopService+BrowseFetching.swift').read_text(), start)
                  for start in ['    func prepareForBrowserEntry(', '    func navigateToBrowse(']],
                *[method(download, start) for start in ['    func dismissDownloadInspector(',
                    '    func presentDownloadInspector(']],
                method((CORE/'SteamWorkshopService.swift').read_text(), '    private func observeSteamAccountIdentityForPersonalSources('),
                method(recovery, '    func updateBrowserScrollMetrics('),
                method(recovery, '    func consumePendingBrowserScrollRestoreOffset('),
                method((CORE/'Browse/SteamWorkshopService+URLBuilders.swift').read_text(), '    nonisolated static func makeDetailURL('),
                method(loading, '    var allowsAutomaticBrowserContinuation:'),
                method(loading, '    func retryLoadingMoreBrowserItems('),
                method((CORE/'Library/SteamWorkshopService+LibraryRecords.swift').read_text(), '    nonisolated static func creatorID(')
            ]) + '\nfunc openDownload(_ item: SteamWorkshopBrowserItem) { presentDownloadInspector(item) }\n}')
            grid = (ROOT/'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserGridView.swift').read_text()
            fragments.append('extension GridProbe {\n' + method(grid, '    private func checkLoadMore(')
                             + '\nfunc check() { checkLoadMore() }\n}')
            actual = work/'ActualOwners.swift'
            actual.write_text('\n'.join(fragments))
            fixture = work/'SteamDetailNavigationHarness.swift'
            fixture.write_text((ROOT/'script/tests/fixtures/steam/SteamDetailNavigationHarness.swift').read_text()
                .replace('// ACTUAL_WINDOW_NAVIGATION_CHANNEL', channel)
                .replace('// ACTUAL_BROWSE_FEEDBACK', feedback)
                .replace('// ACTUAL_GRID_STATE', method(controls, '    static func gridState(')))
            sources = [ROOT/'MyWallpaperX/Models/WallpaperReference.swift', ROOT/'MyWallpaperX/Models/WallpaperContent.swift',
                ROOT/'MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift',
                ROOT/'MyWallpaperX/Core/DaemonKit/DaemonProcessTransport.swift',
                ROOT/'MyWallpaperX/Shared/UI/WallpaperGridScrollView.swift',
                ROOT/'MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift',
                *[CORE/name for name in ['SteamServiceProtocol.swift', 'SteamServiceClient.swift',
                    'Browse/SteamWorkshopQueryClient.swift', 'Downloads/SteamWorkshopSubscriptionStore.swift',
                    'Browse/SteamWorkshopBrowseFilters.swift', 'Browse/SteamWorkshopAgeRatingSupport.swift',
                    'Browse/SteamWorkshopDetailRefreshSupport.swift',
                    'SteamWorkshopService+ParsingUtilities.swift']], actual, fixture]
            binary = work/'check'
            result = subprocess.run(['xcrun', 'swiftc', '-parse-as-library',
                *map(str,sources), '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            result = subprocess.run([str(binary)], env=dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work)),
                capture_output=True,text=True,timeout=30)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn('detail/navigation PASS',result.stdout)

if __name__ == '__main__':
    unittest.main()
