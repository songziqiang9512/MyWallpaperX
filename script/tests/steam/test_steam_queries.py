"""Real query decoder, raw-page store and subscription owner; offline wire and account transitions."""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
CORE = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Core'

class SteamQueryTests(unittest.TestCase):
    def test_personal_empty_state_uses_live_auth_identity(self):
        view = (ROOT / 'MyWallpaperX/Modules/SteamWorkshop/UI/AppKitSteamWorkshopBrowserView.swift').read_text()
        guidance = view[view.index('    private var personalLoginGuidance: String?'):]
        self.assertIn('service.shouldUseSteamKitPersonal', guidance)
        self.assertIn('!service.steamAuth.isOnline', guidance)
        self.assertIn('Sign in to Steam', guidance)
        self.assertIn('service.steamAuth.$steamId.map', view)
        self.assertNotIn('service.showLoginPanel()', guidance)

    def test_selected_filter_summary_keeps_display_order_and_omits_unknown_resolutions(self):
        from script.tests.steam.test_steam_library_interactions import method

        accessors = (CORE / 'Downloads/SteamWorkshopService+DownloadAccessors.swift').read_text()
        summaries = '\n'.join(method(accessors, signature) for signature in (
            '    var activeFilterDisplayParts:', '    var activeFilterSummary:') if signature in accessors)
        owner = '\n'.join(['import Foundation', '@MainActor struct SteamWorkshopService {',
                           '    var facetFilters: SteamWorkshopBrowseFacetFilters', summaries, '}'])
        sources = [ROOT / 'MyWallpaperX/Models' / name for name in ('WallpaperReference.swift', 'WallpaperContent.swift')]
        sources += [CORE / 'Browse' / name for name in ('SteamWorkshopBrowseFilters.swift', 'SteamWorkshopAgeRatingSupport.swift')]
        harness = r"""
import Foundation
#if os(Linux)
extension String { nonisolated init(localized value: String) { self = value } }
#endif

@main enum FacetDisplayChecks {
    @MainActor static func main() {
        func summary(_ selection: SteamWorkshopBrowseFacetFilters) -> String {
            SteamWorkshopService(facetFilters: selection).activeFilterSummary
        }
        let theme = SteamWorkshopThemeFilter.allCases
        let sizes = WallpaperContentResolution.workshopChoices
        var completed = 0
        for raw in [UInt8(0), 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 128, 255] {
            let age = SteamWorkshopAgeRatingFilter(rawValue: raw)
            let labels: [String] = switch raw {
            case 7: []
            case 0: [String(localized: "Don’t Show Any Age Ratings")]
            default: [[String(localized: "Everyone (G)"), String(localized: "PG-13 (Parental Guidance)"),
                       String(localized: "Restricted / Adult (R-18)")].enumerated().filter { raw & (1 << $0.offset) != 0 }.map(\.element).joined(separator: "、")]
            }
            if raw == 7 {
                precondition(summary(.none) == String(localized: "Unfiltered"))
            }
            for themes in [Set<SteamWorkshopThemeFilter>(), [.all], [.music, .abstract], Set(theme)] {
                for resolutions in [Set<WallpaperContentResolution>(), [.unknown, .other], [.portrait2k, .fhd, .uhd4k], Set(WallpaperContentResolution.allCases)] {
                    let expected = theme.filter(themes.contains).map(\.displayName)
                        + labels + sizes.filter(resolutions.contains).map(\.displayName)
                    let display = expected.isEmpty ? String(localized: "Unfiltered") : expected.joined(separator: " · ")
                    let actual = summary(.init(themes:themes,ageRating:age,resolutions:resolutions))
                    precondition(actual.utf8.elementsEqual(display.utf8))
                    completed += 1
                }
            }
        }
        print("\(completed) ordered facet summaries PASS")
    }
}
"""
        with tempfile.TemporaryDirectory(prefix='mwx-steam-facet-display-') as folder:
            work = pathlib.Path(folder)
            fixture = work / 'FacetDisplayChecks.swift'
            fixture.write_text(owner + '\n' + harness)
            binary = work / 'facet-summary'
            build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-default-isolation', 'MainActor',
                '-parse-as-library', '-warnings-as-errors', *map(str, sources), str(fixture),
                '-module-cache-path', str(work / 'modules'), '-o', str(binary)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('208 ordered facet summaries PASS', run.stdout)

    def test_real_query_and_subscription_owners(self):
        self.run_query_harness("SteamQueryHarness.swift")

    def test_first_page_owns_pagination_until_it_settles(self):
        self.run_query_harness("SteamQueryFirstPageOwnershipChecks.swift")

    def run_query_harness(self, harness_name):
        browse = (CORE / 'Browse/SteamWorkshopService+SteamKitBrowse.swift').read_text()
        store = browse[browse.index('@MainActor\nfinal class SteamKitBrowseStore'):]
        projection = browse[browse.index('    private func steamKitPostProcess'):browse.index('\n}\n\n/// 查询条目')]
        navigation = (CORE / 'Browse/SteamWorkshopService+BrowseNavigation.swift').read_text()
        from script.tests.steam.test_steam_library_interactions import method
        reconcile = method(navigation, '    func reconcileSubscriptionWrite(')
        display = method(navigation, '    func updateDisplayedBrowserItems(')
        continuation = '\n'.join(method(browse, signature) for signature in [
            '    var shouldUseSteamKitPersonal:', '    var usesSteamKitPersonalFeed:',
            '    func fetchBrowserItems(', '    func loadMoreBrowserItemsIfNeeded()',
            '    private func requestSteamKitPage(', '    private func projectSteamKitPage(',
            '    private func appendSteamKitPartialNotice()'])
        continuation += '\n' + browse[browse.index('    private typealias BrowsePage'):browse.index('    private func requestSteamKitPage(')].replace('private ', '')
        # Most snapshot tests count demand; request tests enable the real driver.
        continuation = continuation.replace('        let key: SteamKitBrowseStore.Key',
            '        refreshes += 1\n        guard drivesRequests else { return }\n        let key: SteamKitBrowseStore.Key', 1)
        page = (CORE / 'Browse/SteamWorkshopService+BrowsePageLoading.swift').read_text()
        continuation += '\n' + method(page, '    func retryLoadingMoreBrowserItems()')
        fixtures = (CORE / 'SteamWorkshopService+Constants.swift').read_text()
        cooldown = next(line.strip() for line in fixtures.splitlines() if 'static let loadMoreRetryCooldown' in line)
        search_parser = method((CORE / 'Browse/SteamWorkshopService+BrowserSupport.swift').read_text(),
                               '    nonisolated static func workshopItemIDSearchID(')
        restoration = '\n'.join(method(navigation, signature) for signature in [
            '    func makeDiscoveryBrowseSnapshot(', '    func restoreDiscoveryBrowseSnapshot(',
            '    func enterBrowseSection(', '    func invalidatePersonalBrowseSnapshot(',
            '    func returnToDiscoveryBrowse(', '    func requestSteamWorkshopBrowserSelection('])
        fetching = (CORE / 'Browse/SteamWorkshopService+BrowseFetching.swift').read_text()
        restoration += '\n' + method(fetching, '    func navigateToBrowse()') + '\n' + method(fetching, '    func prepareForBrowserEntry(') + '\n' + method(fetching, '    func refresh(')
        restoration = restoration.replace('    func navigateToBrowse() {',
            '    func navigateToBrowse() {\n        navigations += 1\n        guard drivesRequests else { return }', 1)
        models = (CORE / 'SteamWorkshopAPIModels.swift').read_text()
        creator_parser = method((CORE / 'Library/SteamWorkshopService+LibraryRecords.swift').read_text(),
                                '    nonisolated static func creatorID(')
        snapshot = method(models, 'enum SteamWorkshopBrowseContext') + '\n' + method(models, 'enum SteamWorkshopAuthorReturnDestination') + '\n' + models[models.index('enum SteamWorkshopBrowseSection'):models.index('nonisolated struct SteamWorkshopDetailCacheSnapshot')]

        service = (CORE / 'SteamWorkshopService.swift').read_text()
        start = service.index('        store.didReconcileWrite =')
        hook = service[start:service.index('        return store', start)]
        channel = next(line.strip() for line in service.splitlines() if 'let windowNavigationRequests =' in line)
        fixture = "import Combine\n" + method(navigation, 'nonisolated enum SteamWorkshopWindowDestination:') + "\n" + '''import Foundation
@MainActor final class Projection {
 // ACTUAL_WINDOW_NAVIGATION_CHANNEL
 let steamKitBrowseStore: SteamKitBrowseStore
 var personalSort = SteamWorkshopPersonalSort.fileSize
 var discoverySearchOrder = SteamWorkshopSearchOrder()
 var remoteMembership = false
 lazy var steamSubscriptions: SteamWorkshopSubscriptionStore = {
  let store = SteamWorkshopSubscriptionStore(identity: { 1 }, read: { [unowned self] _ in self.remoteMembership },
   write: { [unowned self] _, subscribed in self.remoteMembership = subscribed })
  // MEMBERSHIP_HOOK
  return store
 }()
 enum Constants { // OBSERVED_COOLDOWN
 }
 static let maxConsecutiveEmptyLoadMorePages = 3
 struct MembershipItem {
  @MainActor static func make(from item: SteamWorkshopQueryItem) -> Self {
   .init(id: item.publishedFileId, title: item.title, tags: item.tags)
  }
  let id: String
  var title = "", author = "", summary = "", descriptionText = ""
  var tags: [String] = []
 }
 var browseContext = SteamWorkshopBrowseContext.discovery
 struct Auth { var isOnline = true; var steamId: String? = "a" }
 var steamAuth = Auth()
 var browserContentMode = SteamWorkshopBrowserContentMode.all
 var facetFilters = SteamWorkshopBrowseFacetFilters.none
 var browserState = SteamWorkshopBrowserLoadState.loaded
 var selectedBrowserItemError: String?
 var isRefreshingSelectedBrowserItem = false
 var currentPageTitle = ""
 var currentWorkshopItemID: String?
 var selectedBrowserItem: MembershipItem?
 var currentBrowserScrollOffsetY: CGFloat = 500
 var pendingBrowserScrollRestoreOffset: CGFloat?
 var navigations = 0
 var navigationVersion = 0
 var suppressAutomaticBrowseNavigation = false
 var retainedBrowseSections: [SteamWorkshopBrowseSection: SteamWorkshopDiscoveryBrowseSnapshot] = [:]
 var authorReturnContext: SteamWorkshopAuthorReturnContext?
 func dismissItemDetail() { selectedBrowserItem = nil }
 func cancelSelectedItemDetailRefresh() {}
 func dismissDownloadInspector() {}
 func setBrowserQuery(_ value: String) { browserQuery = value }
 var browserQuery = ""
 var hasMoreBrowserItems = false
 var displayedBrowserItems: [MembershipItem] = []
 var browserItems: [MembershipItem] = [] { didSet { updateDisplayedBrowserItems() } }
 var browsingNeedsSignIn = false
 var browserFetchTask: Task<Void, Never>?
 var isLoadingMoreBrowserItems = false
 var isRefreshingBrowserFeed = false
 var browserLoadMoreFailureMessage: String?
 var browserLoadMoreRetryAfter = Date.distantPast
 var consecutiveEmptyLoadMorePages = 0
 var statusMessage = ""
 var refreshes = 0
 // SOURCE_ID_SEARCH_PARSER
 // ACTUAL_CONTINUATION
 var drivesRequests = false
 var source = SteamWorkshopSource.mySubscriptions
 var trendingWindow = SteamWorkshopTrendingWindow.allTime
 init(_ store: SteamKitBrowseStore) { steamKitBrowseStore = store }
''' + projection.replace('private func steamKitPostProcess', 'func steamKitPostProcess')\
    .replace('private func steamKitPersonalPostProcess', 'func steamKitPersonalPostProcess') + '\n' + reconcile + '\n' + display + '\n' + restoration + '\n}\n' + snapshot + '\ntypealias SteamWorkshopBrowserItem = Projection.MembershipItem\n' + store
        fixture = fixture.replace('// ACTUAL_WINDOW_NAVIGATION_CHANNEL', channel).replace('// MEMBERSHIP_HOOK', hook).replace('// SOURCE_ID_SEARCH_PARSER', search_parser + '\n' + creator_parser)
        fixture = fixture.replace('// ACTUAL_CONTINUATION', continuation).replace('// OBSERVED_COOLDOWN', cooldown)
        with tempfile.TemporaryDirectory(prefix='mwx-steam-queries-') as folder:
            folder = pathlib.Path(folder)
            extracted = folder / 'ActualBrowseStore.swift'
            fixture_directory = ROOT / 'script/tests/fixtures/steam'
            if harness_name != "SteamQueryHarness.swift":
                fixture += '\n' + method((fixture_directory / 'SteamQueryHarness.swift').read_text(), 'final class QueryTransport:')
            extracted.write_text(fixture)
            sources = [ROOT / 'MyWallpaperX/Models/WallpaperReference.swift', ROOT / 'MyWallpaperX/Models/WallpaperContent.swift',
                       ROOT / 'MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift',
                       ROOT / 'MyWallpaperX/Core/DaemonKit/DaemonProcessTransport.swift',
                       *[CORE / name for name in ['SteamServiceProtocol.swift', 'SteamServiceClient.swift',
                        'Browse/SteamWorkshopQueryClient.swift', 'Downloads/SteamWorkshopSubscriptionStore.swift',
                        'Browse/SteamWorkshopBrowseFilters.swift', 'Browse/SteamWorkshopAgeRatingSupport.swift']],
                       extracted, fixture_directory / harness_name]
            binary = folder / 'queries'
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *map(str, sources), '-o', str(binary)], check=True, timeout=120)
            subprocess.run([str(binary)], check=True, timeout=30)
