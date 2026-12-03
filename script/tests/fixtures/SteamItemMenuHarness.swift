import AppKit

struct SteamWorkshopBrowserItem { let id: String; let title: String; let detailURL: URL }
struct Record {
    enum Status { case ready, failed }; enum ContentType { case video, web, scene, unknown }
    let id: String; var status: Status; var failureMessage: String?
    let folderURL = URL(fileURLWithPath: "/private/tmp")
    var contentType = ContentType.video; var videoURL: URL?
    var playable = true
}
struct Progress { enum Phase { case saving, transferring }; var phase: Phase; var jobKey: String }
struct Job { enum State { case failed, queued }; let id: String; let workshopItemId: String; let accountSteamId: String; let state: State }
@MainActor final class ProgressStore { var value: Progress?; func snapshot(for id: String) -> Progress? { value } }
@MainActor final class Jobs { var jobs: [Job] = []; func activeJob(forWorkshopItemId id: String) -> Job? { jobs.first { $0.workshopItemId == id && $0.state == .queued } } }
@MainActor final class Client { var accountEpoch = 1 }
@MainActor final class Auth { var isOnline = true; var steamId: String? = "account" }
@MainActor final class Subscriptions {
    enum State: Equatable { case unknown, loading, known(Bool), writing, reconciling, unconfirmed(String) }
    var value = State.known(false); var writes = 0; var reads = 0
    func state(for id: String) -> State { value }
    func toggle(_ id: String) { writes += 1 }
    func refresh(_ id: String) { reads += 1 }
}
@MainActor final class SteamWorkshopService {
    var navigationVersion = 0
    let steamServiceClient = Client(); let steamAuth = Auth(); let steamSubscriptions = Subscriptions()
    let downloadProgressStore = ProgressStore(); let downloadJobStore = Jobs()
    var downloading = false; var queued = false; var record: Record?; var commands: [String] = []
    func presentItemDetail(_ item: SteamWorkshopBrowserItem) { commands.append("detail:" + item.id) }
    func presentDownloadTaskDetail(itemID: String, title: String) { commands.append("progress:" + itemID) }
    func isDownloading(itemID: String) -> Bool { downloading }
    func isQueuedForDownload(itemID: String) -> Bool { queued }
    func latestDownloadRecord(for id: String) -> Record? { record }
    func cachedCanLaunchDownloadRecord(_ record: Record) -> Bool { record.status == .ready && record.playable }
    func isLaunchPending(_ id: String) -> Bool { false }
    func setAsWallpaper(_ record: Record) { commands.append("play:" + record.id) }
    func canRequestDownload(id: String) -> Bool { !queued }
    func requestDownloadForBrowserItem(_ item: SteamWorkshopBrowserItem) { commands.append("download:" + item.id) }
    func cancelDownload(itemID: String) { commands.append("cancel:" + itemID) }
    func discardFailedDownload(jobID: String) { commands.append("discard:" + jobID) }
    static func resolvedAuthorWorkshopURL(for item: SteamWorkshopBrowserItem) -> URL? { item.detailURL }
    func openAuthorWorksPage(for item: SteamWorkshopBrowserItem) { commands.append("author:" + item.id) }
    func openWorkshopDetailPage(for item: SteamWorkshopBrowserItem) { commands.append("web:" + item.id) }
    func presentSteamLoginForUserAction(context: String) { commands.append("guidance") }
}
@MainActor final class BrowserMenuProjection {
    struct Selection {
        var state = (isSelecting: false, sessionID: UUID())
        func current() -> (isSelecting: Bool, sessionID: UUID) { state }
    }
    let service:SteamWorkshopService
    var selection = Selection()
    var makeOrganizationMenu:((SteamWorkshopBrowserItem)->NSMenu?)?
    var makeSelectionMenu: (() -> NSMenu?)?
    init(_ service:SteamWorkshopService){self.service=service}
    func menu(for item:SteamWorkshopBrowserItem)->NSMenu{itemMenu(for:item)}
    // ACTUAL_BROWSER_ITEM_MENU
}
@main struct MenuHarness {
    @MainActor static func main() {
        _ = NSApplication.shared
        let service = SteamWorkshopService()
        let item = SteamWorkshopBrowserItem(id: "1234567890", title: "作品", detailURL: URL(string: "https://example.invalid")!)
        let first = SteamWorkshopItemMenu.make(item: item, service: service)
        invoke(first, String(localized: "Download Wallpaper"))
        precondition(service.commands == ["download:1234567890"])
        service.steamServiceClient.accountEpoch += 1
        invoke(first, String(localized: "Download Wallpaper"))
        precondition(service.commands.count == 1, "stale account menu must not write")
        let known = SteamWorkshopItemMenu.make(item: item, service: service)
        service.steamSubscriptions.value = .known(true)
        invoke(known, String(localized: "Subscribe"))
        precondition(service.steamSubscriptions.writes == 0, "stale state must not toggle")
        service.steamSubscriptions.value = .unknown
        invoke(SteamWorkshopItemMenu.make(item: item, service: service), String(localized: "Check Subscription Status"))
        precondition(service.steamSubscriptions.reads == 1 && service.steamSubscriptions.writes == 0)
        service.downloading = true
        service.downloadProgressStore.value = Progress(phase: .transferring, jobKey: "old")
        let active = SteamWorkshopItemMenu.make(item: item, service: service)
        service.downloadProgressStore.value?.jobKey = "new"
        invoke(active, String(localized: "Cancel Download"))
        precondition(service.commands.count == 1, "stale job menu must not cancel new attempt")
        service.downloadProgressStore.value?.phase = .saving
        let saving = SteamWorkshopItemMenu.make(item: item, service: service)
        precondition(saving.items.first { $0.title == String(localized: "Cancel Download") }?.isEnabled == false)
        service.downloading = false; service.downloadProgressStore.value = nil; service.queued = true
        service.downloadJobStore.jobs = [Job(id: "queue1", workshopItemId: item.id, accountSteamId: "account", state: .queued)]
        let queue = SteamWorkshopItemMenu.make(item: item, service: service)
        service.downloadJobStore.jobs = [Job(id: "queue2", workshopItemId: item.id, accountSteamId: "account", state: .queued)]
        invoke(queue, String(localized: "Cancel Download"))
        precondition(service.commands.count == 1, "queued identity must stay bound")
        service.steamAuth.isOnline = false
        invoke(SteamWorkshopItemMenu.make(item: item, service: service), String(localized: "Subscribe"))
        precondition(service.commands.last == "guidance" && service.steamSubscriptions.writes == 0)
        let projection=BrowserMenuProjection(service)
        let sourceOnly=SteamWorkshopItemMenu.make(item:item,service:service)
        let noOrganization=projection.menu(for:item)
        precondition(noOrganization.items.map(\.title) == sourceOnly.items.map(\.title),"undownloaded browser preserves original account/task/author menu")
        var organized:[String]=[]
        projection.makeOrganizationMenu={fixedItem in
            let menu=NSMenu()
            menu.addItem(ActionMenuItem(title:"特别喜爱",symbol:"heart"){organized.append("favorite:"+fixedItem.id)})
            menu.addItem(ActionMenuItem(title:"添加到列表…",symbol:"text.badge.plus"){organized.append("playlist:"+fixedItem.id)})
            return menu
        }
        let combined=projection.menu(for:item)
        precondition(Array(combined.items.prefix(sourceOnly.items.count)).map(\.title) == sourceOnly.items.map(\.title)
            && combined.items[sourceOnly.items.count].isSeparatorItem
            && combined.items.suffix(2).map(\.title) == ["特别喜爱","添加到列表…"],"native browser appends local organization without replacing source menu")
        invoke(combined,"特别喜爱");invoke(combined,"添加到列表…")
        precondition(organized == ["favorite:"+item.id,"playlist:"+item.id])
        service.steamAuth.isOnline=true;service.steamSubscriptions.value = .known(false)
        let subscription=projection.menu(for:item)
        invoke(subscription,String(localized: "Subscribe"))
        precondition(service.steamSubscriptions.writes == 1 && organized.count == 2,"subscription remains independent from local heart")
        invoke(subscription,String(localized: "View Author’s Workshop"))
        precondition(service.commands.last == "author:"+item.id,"source author command survives local organization extension")
        let navigationService = SteamWorkshopService()
        navigationService.record = Record(id: item.id, status: .ready)
        let browser = BrowserMenuProjection(navigationService)
        let oldFeedMenu = browser.menu(for: item)
        navigationService.navigationVersion += 1
        for title in [String(localized: "View Details"), String(localized: "Set as Wallpaper"), String(localized: "View Author’s Workshop"), String(localized: "Open Workshop Page"), String(localized: "Subscribe")] { invoke(oldFeedMenu, title) }
        precondition(navigationService.commands.isEmpty && navigationService.steamSubscriptions.writes == 0,
            "same-ID public → personal navigation revokes every held browser menu command")
        let currentFeedMenu = browser.menu(for: item)
        for title in [String(localized: "View Details"), String(localized: "Set as Wallpaper"), String(localized: "View Author’s Workshop"), String(localized: "Open Workshop Page"), String(localized: "Subscribe")] { invoke(currentFeedMenu, title) }
        precondition(navigationService.commands == ["detail:"+item.id, "play:"+item.id, "author:"+item.id, "web:"+item.id]
            && navigationService.steamSubscriptions.writes == 1, "current personal menu retains all original commands")
        let localMenu = SteamWorkshopItemMenu.make(item: item, service: navigationService, includePrimary: false)
        navigationService.navigationVersion += 1
        invoke(currentFeedMenu, String(localized: "View Details")); invoke(currentFeedMenu, String(localized: "Subscribe"))
        precondition(navigationService.commands.count == 4 && navigationService.steamSubscriptions.writes == 1,
            "returning to public does not revive a held personal menu")
        invoke(localMenu, String(localized: "View Author’s Workshop")); invoke(localMenu, String(localized: "Subscribe"))
        precondition(navigationService.commands.last == "author:"+item.id && navigationService.commands.count == 5
            && navigationService.steamSubscriptions.writes == 2,
            "Downloads source commands are independent of invisible browser navigation")
        let singleItemMenu = browser.menu(for: item)
        browser.selection.state = (true, UUID())
        let rangeMenu = NSMenu()
        browser.makeSelectionMenu = { rangeMenu }
        precondition(browser.menu(for: item) === rangeMenu, "range mode uses the range command source")
        invoke(singleItemMenu, String(localized: "Set as Wallpaper"))
        browser.selection.state = (false, UUID())
        invoke(singleItemMenu, String(localized: "Set as Wallpaper"))
        precondition(navigationService.commands.count == 5,
            "leaving the range at the same item does not restore the old single-item playback command")
        invoke(browser.menu(for: item), String(localized: "Set as Wallpaper"))
        precondition(navigationService.commands.last == "play:"+item.id && navigationService.commands.count == 6)
        let standalone = SteamWorkshopItemMenu.make(item: item, service: navigationService)
        let readySourceOnly = SteamWorkshopItemMenu.make(item: item, service: navigationService, includePrimary: false)
        let embedded = SteamWorkshopItemMenu.make(item: item, service: navigationService, includePrimary: false, includeReveal: false)
        precondition(standalone.items.filter { $0.title == String(localized: "Show in Finder") }.count == 1
            && readySourceOnly.items.filter { $0.title == String(localized: "Show in Finder") }.count == 1,
            "standalone browser and source-only menus retain their original ready-download reveal")
        precondition(!embedded.items.contains { $0.title == String(localized: "Show in Finder") }
            && embedded.items.contains { $0.title == String(localized: "View Author’s Workshop") }, "only composition suppresses source-owned reveal")
        navigationService.record?.contentType = .unknown
        navigationService.record?.playable = false
        let fileOnly = SteamWorkshopItemMenu.make(item: item, service: navigationService)
        precondition(fileOnly.items.contains { $0.title == String(localized: "Show in Finder") }
            && !fileOnly.items.contains { $0.title == String(localized: "Set as Wallpaper") }
            && fileOnly.items.contains { $0.title == String(localized: "Redownload") })
        navigationService.record?.status = .failed
        precondition(!SteamWorkshopItemMenu.make(item: item, service: navigationService).items.contains { $0.title == String(localized: "Show in Finder") },
            "failed source downloads still have no standalone reveal")
        let application = URL(fileURLWithPath: "/Applications/Shared Viewer.app"), file = URL(fileURLWithPath: "/owned/steam/movie.mp4")
        navigationService.record = Record(id: item.id, status: .ready, videoURL: file)
        OpenWithWorkspaceLeaf.shared.handlers[file] = [application]
        OpenWithWorkspaceLeaf.shared.defaults[file] = application
        let openWith = SteamWorkshopItemMenu.make(item: item, service: navigationService,
            navigationVersion: navigationService.navigationVersion).items.first { $0.title == String(localized: "Open With") }!.submenu!.items[0]
        NSApp.sendAction(openWith.action!, to: openWith.target, from: openWith)
        precondition(OpenWithWorkspaceLeaf.shared.opens.last?.files == [file], "a downloaded Steam video uses its fixed media URL")
        let opened = OpenWithWorkspaceLeaf.shared.opens.count
        navigationService.navigationVersion += 1
        NSApp.sendAction(openWith.action!, to: openWith.target, from: openWith)
        precondition(OpenWithWorkspaceLeaf.shared.opens.count == opened, "a held browser Open With menu cannot cross navigation")
        navigationService.record?.contentType = .scene
        precondition(!SteamWorkshopItemMenu.make(item: item, service: navigationService).items.contains { $0.title == String(localized: "Open With") },
            "a Scene source does not expose an unrelated exported video as its original file")
        OpenWithWorkspaceLeaf.shared.opens.removeAll(); OpenWithWorkspaceLeaf.shared.completions.removeAll()
        runLibraryMenuCompositionChecks()
        print("Item menu: item, account, subscription, attempt and queued identity dispatch PASS")
    }
    @MainActor static func invoke(_ menu: NSMenu, _ title: String) {
        let item = menu.items.first { $0.title == title }!
        precondition(item.isEnabled)
        NSApp.sendAction(item.action!, to: item.target, from: item)
    }
}
