"""Run production local-content admission, queue actions and author-selection routing."""
import pathlib
import subprocess
import tempfile
import unittest
from script.tests.steam.test_steam_library_transaction import SOURCES, CORE, ROOT

def method(source, signature):
    start = source.index(signature)
    opening = source.index('{', start)
    depth = 0
    for index in range(opening, len(source)):
        depth += (source[index] == '{') - (source[index] == '}')
        if depth == 0:
            return source[start:index + 1].replace('private func ', 'func ')
    raise AssertionError(signature)

class SteamLibraryInteractionTests(unittest.TestCase):
    def test_local_content_queue_actions_and_author_route(self):
        ui = (ROOT / 'MyWallpaperX/App/DownloadTasksController.swift').read_text()
        navigation = (CORE / 'Browse/SteamWorkshopService+BrowseNavigation.swift').read_text()
        shell = (ROOT / 'MyWallpaperX/App/MainWindow/WallpaperLibraryWindowComposition.swift').read_text()
        service = (CORE / 'SteamWorkshopService.swift').read_text()
        channel = next(line.strip() for line in service.splitlines() if 'let windowNavigationRequests =' in line)
        # This owner test is synchronous. Borrow the exact Shell receiver and
        # omit only its queue hop; the native Shell still delivers on main.
        route_start = shell.index('        steam.windowNavigationRequests.receive(on: DispatchQueue.main)')
        route_end = shell.index('}.store(in: &subscriptions)', route_start) + len('}.store(in: &subscriptions)')
        route = shell[route_start:route_end].replace('.receive(on: DispatchQueue.main)', '', 1)
        pages = (ROOT / 'MyWallpaperX/Models/WallpaperLibraryPage.swift').read_text()
        models = (CORE / 'SteamWorkshopModels.swift').read_text()
        records = (CORE / 'Library/SteamWorkshopService+LibraryRecords.swift').read_text()
        downloads = (CORE / 'Downloads/SteamWorkshopService+Downloads.swift').read_text()
        support = (CORE / 'SteamWorkshopServiceSupport.swift').read_text()
        scene_project = (ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Format/SceneProject.swift').read_text()
        harness = r'''
import AppKit
import Combine
''' + method(navigation, 'nonisolated enum SteamWorkshopWindowDestination:') + '\n' + method(models, 'nonisolated enum SteamWorkshopDownloadContentType:') + '\n' + method(support, 'enum SteamWorkshopDownloadStop {') + r'''
nonisolated enum SceneProjectLoader {
''' + method(scene_project, '    static func scenePackageURL(') + r'''
}
@MainActor final class Auth { var steamId: String? = "A"; var isOnline = true }
enum Source { case featured, mySubscriptions; var isPersonal: Bool { self == .mySubscriptions } }
enum Choice { case all, none }
enum SteamWorkshopBrowseSection { case personal, discovery }
@MainActor final class SteamWorkshopService {
    // ACTUAL_WINDOW_NAVIGATION_CHANNEL
    static var current: SteamWorkshopService!
    static var shared: SteamWorkshopService { current! }
    let steamAuth = Auth()
    let downloadJobStore: SteamDownloadJobStore
    let downloadProgressStore = SteamWorkshopDownloadProgressStore()
    var downloadError: String?
    var retried: [String] = []
    var taskCommands: [String] = []
    var activeDownloadJobKeysByItemID: [String: String] = [:]
    var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    var downloadStopByJobKey: [String: SteamWorkshopDownloadStop] = [:]
    var steamJobItemPayloads: [String: String] = [:]
    var pausedDownloadItemIDs = Set<String>()
    var statusMessage = ""
    var source = Source.featured
    var browserEntryChecks = 0, browserSectionEntries = 0
    var browserQuery = "author-query", currentBrowserScrollOffsetY: CGFloat = 317.25
    var isBrowsingAuthorWorkshop = true
    var canReturnFromBrowse: Bool { isBrowsingAuthorWorkshop || source.isPersonal }
    var suppressAutomaticBrowseNavigation = false
    var browserContentMode = Choice.all
    var facetFilters = Choice.none
    init(_ root: URL) { downloadJobStore = SteamDownloadJobStore(persistenceURL: root.appendingPathComponent("jobs.json")) }
    func returnToDiscoveryBrowse(selectOrigin: Bool = true) { isBrowsingAuthorWorkshop = false }
    func enterBrowseSection(_ section: SteamWorkshopBrowseSection) { browserSectionEntries += 1; source = section == .personal ? .mySubscriptions : .featured }
    func showMySubscriptions() { if steamAuth.isOnline { enterBrowseSection(.personal); requestSteamWorkshopBrowserSelection() } }
    func setBrowserQuery(_ query: String) {}
    func prepareForBrowserEntry() { browserEntryChecks += 1 }
    func removeTransientRecord(id: String) {}
    func scheduleTerminalDownloadCleanup() {}
    func downloadWorkshopItem(id: String, pageTitle: String) { retried.append(id) }
    func downloadRecord(for id: String) -> URL? { nil }
    func revealItem(_ url: URL) {}
    func pauseDownload(itemID: String) { taskCommands.append("pause:" + itemID) }
    func resumeDownload(itemID: String) { taskCommands.append("resume:" + itemID) }
    func promoteQueuedDownload(itemID: String) {
        taskCommands.append("promote:" + itemID)
        _ = downloadJobStore.promote(workshopItemId: itemID, forAccount: steamAuth.steamId)
    }
''' + method(downloads, '    func cancelDownloadImmediately(') + '\n' + method(downloads, '    func discardFailedDownload(') + '\n' + method(records, '    nonisolated static func localWorkshopContentType(') + '\n' + method(navigation, '    func requestSteamWorkshopBrowserSelection(') + r'''
}
// Unselected source/file/history effects are recording leaves. The entire
// generic action dispatcher and real Steam discard/JobStore execute unchanged.
@MainActor final class PixabayActions {
    struct Entry { let id: Int; let localURL: URL; let isAvailable: Bool }
    struct Content {
        var entries: [Entry] = []
    func entry(id: Int, requiringAvailability: Bool = false) -> Entry? {
        entries.first { $0.id == id && (!requiringAvailability || $0.isAvailable) }
    }
    }
    var downloadedContent = Content()
    func retryDownload(id: Int, tierCode: String?, replacedRevision: String? = nil) {}
    func cancelDownload(id: Int, attemptID: UUID) {}
}
@MainActor final class ImageActions {
    var snapshot = OnlineImageLocalSnapshot()
    func retryDownload(_ reference: WallpaperReference, title: String) {}
    func cancel(_ id: OnlineImageAssetID, attemptID: UUID) {}
    func record(for reference: WallpaperReference) -> OnlineImageLocalRecord? { nil }
    func localURL(for record: OnlineImageLocalRecord) -> URL? { nil }
}
@MainActor final class HistoryActions {
    struct Entry {
        let id: DownloadTaskIdentity
        let pixabayTier: String?
        var pixabayReplacedRevision: String? = nil
    }
    let entries: [Entry] = []
    func remove(_ id: DownloadTaskIdentity) throws {}
    func clear() throws {}
}
@MainActor final class FinderRevealCoordinator {
    static let shared = FinderRevealCoordinator()
    func reveal(_ urls: [URL]) {}
}
@MainActor final class Actions: NSObject {
    let steam: SteamWorkshopService
    let pixabay = PixabayActions(), images = ImageActions()
    let history: HistoryActions? = HistoryActions()
    var historyError: String?
    let changed = PassthroughSubject<Void, Never>()
    init(_ service: SteamWorkshopService) { steam = service }
''' + '\n'.join(method(ui, signature) for signature in (
    '    private func clearHistory(', '    private func perform(', '    private func updateSteamHistory(')) + r'''
}
@MainActor final class Presentation {
    var page = WallpaperLibraryPage.downloads
    private(set) var switchTargets: [WallpaperLibraryPage] = []
    func switchPage(_ page: WallpaperLibraryPage) -> Bool {
        switchTargets.append(page)
        guard self.page != page else { return false }
        self.page = page
        return true
    }
}
@MainActor final class Workspace { let presentation = Presentation() }
@MainActor final class Grid {
    private(set) var scrollToTopCalls = 0
    func scrollToTop() { scrollToTopCalls += 1 }
}
''' + method(pages, 'nonisolated enum WallpaperLibraryPage:') + r'''
@MainActor final class WallpaperLibraryWindowComposition {
    let workspace = Workspace()
    var subscriptions = Set<AnyCancellable>()
    let grid = Grid(), directory = Grid(), steamBrowserContent = Grid(), pixabayBrowserContent = Grid()
    func wireWorkshopSelection() {
        // ACTUAL_WORKSHOP_SELECTION_RECEIVER
    }
    let onlineImages = OnlineGrid()
    struct OnlineGrid { func browser(for page: WallpaperLibraryPage) -> Grid? { nil } }
    var steam: SteamWorkshopService { .shared }
    var selected: WallpaperLibraryPage { workspace.presentation.page }
    var onNavigationContextChanged: (() -> Void)?
''' + method(shell, '    private struct DirectoryReturnContext:') + '\n' + method(shell, '    private var directoryReturnContext:') + r'''
    func establishDirectoryReturnContext() {
        directoryReturnContext = DirectoryReturnContext(playlistID: UUID(), resetEpoch: UUID())
    }
    var hasDirectoryReturnContext: Bool { directoryReturnContext != nil }
''' + method(shell, '    func navigate(') + '\n' + method(shell, '    private func navigatePage(') + r'''
}
@main struct Harness {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let service = SteamWorkshopService(root)
        SteamWorkshopService.current = service
        let actions = Actions(service)
        let store = service.downloadJobStore
        func job(_ id: String, _ state: SteamDownloadJobState, account: String = "A") -> SteamDownloadJob {
            let job = store.enqueue(workshopItemId: id, title: id, accountSteamId: account).job
            if state != .queued { precondition(store.apply(.started, toID: job.id) != nil) }
            if state == .failed { precondition(store.apply(.failed("network"), toID: job.id) != nil) }
            if state == .cancelled { precondition(store.cancel(id: job.id) != nil) }
            return store.job(id: job.id)!
        }
        let running = job("1", .running)
        let queued = job("2", .queued)
        let failed = job("3", .failed)
        _ = job("4", .cancelled)
        let other = job("5", .failed, account: "B")
        func row(_ job: SteamDownloadJob, phase: DownloadTaskPhase) -> DownloadTaskRow {
            .init(id: .init(reference: .init(provider: .steamWorkshop, sourceID: job.workshopItemId),
                attemptID: "\(job.id)-\(job.attempt)"), title: job.title, phase: phase, actions: [.retry, .removeHistory])
        }
        let failedRow = row(failed, phase: .failed)
        actions.perform(failedRow, action: .removeHistory)
        precondition(store.job(id: running.id) == running && store.job(id: queued.id) == queued)
        precondition(store.job(id: failed.id)?.state == .cancelled)
        precondition(store.job(id: other.id) == other)
        precondition(store.history.contains { $0.accountSteamId == "A" })
        precondition(store.history.contains { $0.accountSteamId == "B" })
        precondition(!store.history.contains { $0.jobID == failed.id },
            "one clear action abandons the failed intent and removes all its terminal receipts")
        actions.perform(row(other, phase: .failed), action: .removeHistory)
        precondition(store.job(id: other.id) == other && !store.history.contains { $0.jobID == other.id },
            "local history can be cleared without cancelling another account's intent")
        let cannotSave = job("6", .failed)
        let jobsURL = root.appendingPathComponent("jobs.json")
        let persisted = try Data(contentsOf: jobsURL)
        try FileManager.default.removeItem(at: jobsURL)
        try FileManager.default.createDirectory(at: jobsURL, withIntermediateDirectories: false)
        actions.perform(row(cannotSave, phase: .failed), action: .removeHistory)
        precondition(store.job(id: cannotSave.id) == cannotSave && store.history.contains { $0.jobID == cannotSave.id },
            "a failed intent write must retain the history and retry entry")
        precondition(service.downloadError?.contains(String(localized: "Couldn’t save the abandoned download task. Try again.")) == true,
            "the existing failed-intent cancellation still owns its error")
        service.downloadError = nil
        let beforeFailedClear = store.history
        actions.clearHistory()
        precondition(service.downloadError?.contains(String(localized: "Couldn’t clear download history:")) == true
            && store.history == beforeFailedClear && actions.historyError == nil,
            "an actual failed Steam clear must report through the source without removing rows")
        service.downloadError = nil
        actions.perform(failedRow, action: .removeHistory)
        precondition(service.downloadError == nil, "a stale row cannot generate a new error")
        try FileManager.default.removeItem(at: jobsURL)
        try persisted.write(to: jobsURL)
        actions.clearHistory()
        precondition(service.downloadError == nil, "a repaired Steam write must not send an error")
        precondition(store.history.isEmpty && store.job(id: running.id) == running && store.job(id: queued.id) == queued
            && store.job(id: other.id) == other, "clearing local history changes neither another account's intent nor active queue")
        actions.perform(failedRow, action: .retry)
        precondition(service.retried == ["3"])
        service.steamAuth.steamId = "B"
        actions.perform(failedRow, action: .retry)
        actions.perform(failedRow, action: .removeHistory)
        actions.clearHistory()
        precondition(service.retried == ["3"] && store.job(id: other.id) == other)

        service.steamAuth.steamId = "A"
        let alreadyStopping = job("7", .failed)
        let stoppingRow = row(alreadyStopping, phase: .failed)
        let usable = jobsURL.appendingPathExtension("after-cancel")
        var didFailSecondWrite = false
        let observation = store.$history.dropFirst().sink { values in
            guard !didFailSecondWrite, values.contains(where: {
                $0.jobID == alreadyStopping.id && $0.outcome == .cancelled
            }) else { return }
            didFailSecondWrite = true
            try! FileManager.default.moveItem(at: jobsURL, to: usable)
            try! FileManager.default.createDirectory(at: jobsURL, withIntermediateDirectories: false)
        }
        actions.perform(stoppingRow, action: .removeHistory)
        observation.cancel()
        precondition(didFailSecondWrite && service.downloadError?.contains(String(localized: "Couldn’t clear download history:")) == true)
        precondition(store.job(id: alreadyStopping.id)?.state == .cancelled
            && store.history.contains { $0.jobID == alreadyStopping.id && $0.outcome == .cancelled },
            "a failed second history write must neither roll back the committed cancellation nor hide its receipt")
        try FileManager.default.removeItem(at: jobsURL)
        try FileManager.default.moveItem(at: usable, to: jobsURL)
        service.downloadError = nil
        actions.perform(stoppingRow, action: .removeHistory)
        precondition(!SteamDownloadJobStore(persistenceURL: jobsURL).history.contains { $0.jobID == alreadyStopping.id }
            && service.downloadError == nil,
            "repair allows the existing row to clear the original durable receipt")

        // A rendered row can receive input before the RunLoop delivers the
        // next JobStore observation. Use the actual persisted queue in between.
        service.steamAuth.steamId = "A"
        let oldQueued = job("123456", .queued), formerQueueRow = row(oldQueued, phase: .queued)
        precondition(store.cancel(id: oldQueued.id) != nil)
        let replacement = job("123456", .queued)
        precondition(oldQueued.id != replacement.id && store.job(id: oldQueued.id)?.state == .cancelled)
        actions.perform(formerQueueRow, action: .promote)
        precondition(service.taskCommands.isEmpty && store.job(id: replacement.id) == replacement,
            "a stale queued row cannot promote a different job for the same item")
        let currentQueueRow = row(replacement, phase: .queued)
        actions.perform(currentQueueRow, action: .promote)
        precondition(service.taskCommands == ["promote:123456"]
            && store.job(id: replacement.id)!.queueOrdinal < replacement.queueOrdinal)
        precondition(store.apply(.started, toID: replacement.id) != nil)
        actions.perform(currentQueueRow, action: .cancel)
        let first = store.job(id: replacement.id)!
        let firstRow = row(first, phase: .transferring)
        actions.perform(firstRow, action: .pause)
        precondition(store.apply(.paused, toID: first.id) != nil)
        let firstPaused = row(first, phase: .paused)
        actions.perform(firstPaused, action: .resume)
        precondition(store.apply(.started, toID: first.id) != nil)
        let second = store.job(id: first.id)!
        precondition(second.attempt == first.attempt + 1)
        actions.perform(firstRow, action: .pause)
        actions.perform(firstPaused, action: .resume)
        precondition(service.taskCommands == ["promote:123456", "pause:123456", "resume:123456"],
            "a resumed job accepts commands for only its current attempt")
        service.steamAuth.steamId = "B"
        actions.perform(row(second, phase: .transferring), action: .cancel)
        precondition(service.taskCommands.count == 3)
        service.steamAuth.steamId = "A"
        actions.perform(row(second, phase: .transferring), action: .cancel)
        precondition(store.job(id: second.id)?.state == .cancelled, "current cancel still stops a job without a worker")
        let terminalWorker = Task { try? await Task.sleep(nanoseconds: 1_000_000_000); return }
        let terminalKey = "\(second.id)-\(second.attempt)"
        defer { terminalWorker.cancel() }
        service.activeDownloadJobKeysByItemID[second.workshopItemId] = terminalKey
        service.activeDownloadTasks[terminalKey] = terminalWorker
        let next = job("123456", .queued)
        actions.perform(row(second, phase: .transferring), action: .pause)
        actions.perform(row(second, phase: .paused), action: .resume)
        precondition(service.taskCommands.count == 3,
            "the prior terminal job cannot pause or resume a replacement")
        actions.perform(row(next, phase: .queued), action: .cancel)
        precondition(store.job(id: next.id)?.state == .cancelled && !terminalWorker.isCancelled,
            "a newly queued job must not forward cancel to its predecessor's retiring worker")
        service.cancelDownloadImmediately(itemID: second.workshopItemId, showFeedback: false)
        precondition(terminalWorker.isCancelled, "internal deletion still stops its explicitly terminal worker")

        let shell = WallpaperLibraryWindowComposition()
        shell.establishDirectoryReturnContext()
        var contextChanges = 0
        shell.onNavigationContextChanged = { contextChanges += 1 }
        shell.wireWorkshopSelection()
        let foreign = SteamWorkshopService(root.appendingPathComponent("independent-workshop"))
        let priorSelection = shell.selected
        foreign.requestSteamWorkshopBrowserSelection()
        precondition(shell.selected == priorSelection && shell.hasDirectoryReturnContext && contextChanges == 0,
            "a second Workshop owner cannot navigate this Shell")
        service.requestSteamWorkshopBrowserSelection()
        precondition(shell.selected == .workshop && service.isBrowsingAuthorWorkshop)
        precondition(!shell.hasDirectoryReturnContext && contextChanges == 1,
            "actual navigate must clear the directory return context before preserving the author browser")
        service.source = .mySubscriptions
        service.requestSteamWorkshopBrowserSelection()
        precondition(shell.selected == .workshop && service.isBrowsingAuthorWorkshop)
        let originalQuery = service.browserQuery, originalScroll = service.currentBrowserScrollOffsetY
        shell.navigate(to: .videos); shell.navigate(to: .workshop)
        precondition(service.isBrowsingAuthorWorkshop && service.source == .mySubscriptions && service.browserEntryChecks == 0
            && service.browserSectionEntries == 0 && service.browserQuery == originalQuery
            && service.currentBrowserScrollOffsetY == originalScroll,
            "returning to Workshop must preserve the source-owned author context, query and scroll without entry work")
        shell.navigate(to: .workshop)
        precondition(service.browserEntryChecks == 0 && service.browserSectionEntries == 0,
            "same-row reselection must preserve the existing source context")
        precondition(shell.grid.scrollToTopCalls == 0 && shell.steamBrowserContent.scrollToTopCalls == 0,
            "provider notifications must preserve the remote scroll receipt")
        shell.navigate(to: .workshop, reselectedFromSidebar: true)
        precondition(shell.steamBrowserContent.scrollToTopCalls == 1,
            "an explicit sidebar reselection returns to the top of the mounted Workshop grid")
        service.returnToDiscoveryBrowse(selectOrigin: false)
        service.enterBrowseSection(.discovery)
        shell.navigate(to: .workshop)
        precondition(!service.isBrowsingAuthorWorkshop && service.source == .featured && service.browserSectionEntries == 1,
            "explicit source-owned Back can still choose discovery without Shell recreating an author context")
        service.showMySubscriptions()
        precondition(shell.selected == .workshop && service.source.isPersonal,
            "personal entry retains the existing Workshop browser host")
        shell.navigate(to: .downloads); shell.navigate(to: .workshop)
        precondition(shell.selected == .workshop && service.source.isPersonal && service.browserSectionEntries == 2,
            "personal context survives the same shared Workshop sidebar roundtrip")
        service.steamAuth.isOnline = false
        let entriesBeforeSignedOut = service.browserSectionEntries, switchesBeforeSignedOut = shell.workspace.presentation.switchTargets
        service.showMySubscriptions()
        precondition(shell.selected == .workshop && service.source.isPersonal
            && service.browserSectionEntries == entriesBeforeSignedOut && shell.workspace.presentation.switchTargets == switchesBeforeSignedOut,
            "signed-out personal entry does not navigate, start authentication or mutate its source leaf")
        shell.subscriptions.removeAll()

        shell.navigate(to: .downloads)
        let switchesBeforeReselect = shell.workspace.presentation.switchTargets.count
        shell.establishDirectoryReturnContext()
        shell.navigate(to: .downloads)
        precondition(shell.selected == .downloads && shell.grid.scrollToTopCalls == 1
            && shell.workspace.presentation.switchTargets.count == switchesBeforeReselect
            && !shell.hasDirectoryReturnContext,
            "the real local-page branch scrolls the existing grid without switching page or retaining directory context")
        shell.navigate(to: .playlists)
        let switchesBeforeDirectoryReselect = shell.workspace.presentation.switchTargets.count
        shell.navigate(to: .playlists)
        precondition(shell.selected == .playlists && shell.grid.scrollToTopCalls == 1 && shell.directory.scrollToTopCalls == 1
            && shell.workspace.presentation.switchTargets.count == switchesBeforeDirectoryReselect,
            "directory reselection scrolls the current directory without reentering it")

        let content = root.appendingPathComponent("Scene/123456")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        func localType(_ declaredType: SteamWorkshopDownloadContentType = .unknown, scene: String? = nil,
                       video: URL? = nil, web: URL? = nil, dependency: Bool = false) -> SteamWorkshopDownloadContentType? {
            SteamWorkshopService.localWorkshopContentType(declaredType, directory: content, sceneEntry: scene,
                videoURL: video, htmlURL: web, hasDependency: dependency)
        }
        precondition(localType() == nil)
        try Data("{}".utf8).write(to: content.appendingPathComponent(".mywallpaperx-steam-metadata.json"))
        try Data("{}".utf8).write(to: content.appendingPathComponent("project.json"))
        precondition(localType(.scene, scene: "scene.json") == nil, "metadata and project without content must not make a card")
        precondition(localType(.web, dependency: true) == .web, "a real dependency preset is local content")
        let entry = content.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: entry)
        precondition(localType(.scene, scene: "scene.json") == .scene)
        precondition(localType(.video, video: entry) == .video && localType(.web, web: entry) == .web)
        precondition(localType(.scene, scene: "missing.json", video: entry, web: entry, dependency: true) == .unknown)
        try FileManager.default.removeItem(at: entry)
        precondition(localType(.scene, scene: "scene.json") == nil && localType(.video, video: entry) == nil && localType(.web, web: entry) == nil)
        let outside = content.deletingLastPathComponent().appendingPathComponent("outside.json")
        try Data("{}".utf8).write(to: outside)
        precondition(localType(.scene, scene: "../outside.json") == nil)
        try FileManager.default.removeItem(at: content)
        precondition(localType(.web, dependency: true) == nil)
        print("Local disk, queue actions and author routing PASS")
    }
}
'''
        harness = harness.replace('// ACTUAL_WINDOW_NAVIGATION_CHANNEL', channel)
        harness = harness.replace('// ACTUAL_WORKSHOP_SELECTION_RECEIVER', route)
        with tempfile.TemporaryDirectory(prefix='mwx-library-actions-', dir='/private/tmp') as folder:
            root = pathlib.Path(folder)
            source = root / 'Harness.swift'
            source.write_text(harness)
            binary = root / 'test'
            result = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *map(str, SOURCES),
                str(CORE / 'Downloads/SteamWorkshopDownloadTaskProjection.swift'),
                *[str(ROOT / 'MyWallpaperX' / name) for name in (
                    'Models/WallpaperReference.swift', 'Models/WallpaperContent.swift', 'Models/DownloadTask.swift',
                    'Core/OnlineImages/OnlineImageModels.swift', 'Modules/Downloads/Core/DownloadTaskProjection.swift')],
                str(source), '-o', str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary), folder], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
