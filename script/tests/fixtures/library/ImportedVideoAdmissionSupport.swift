// Native process/asset/cache/persistence leaves only. Product transaction,
// admission, typed handoff, import preparation/application and Stop bodies are
// inserted by the Python harness from the current source files.
extension VideoWallpaper {
    init(path: String) { self.init(title: path, path: path) }
}

@MainActor enum PlaybackVolumeState {
    static let shared = PlaybackVolumeStateOwner()
}
@MainActor final class PlaybackVolumeStateOwner { func setNormalizedVolume(_ value: Float) {} }
extension PlaybackCommandMultiplexer {
    enum Command { case setVolume(Float) }
    func dispatch(_ command: Command) {}
}
extension Notification.Name {
    static let pixabayDownloadsPlaybackPathDidChange = Self("AdmissionOnlinePath")
}

struct PixabayVideoItem { let id: Int }
@MainActor final class PixabayService {
    static var downloadDirectory = URL(fileURLWithPath: "/invalid-test-path")
    var downloadedIDs: Set<Int> = []
    var downloadedContent = PixabayDownloadedContentSnapshot(revision: 0, entries: [], status: .initial)
    func refreshDownloadedContent() {}
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var submitImportedVideo: ImportedVideoPlaybackSubmission?
    var downloadError: String?
    var downloadStarts = 0
    func download(item: PixabayVideoItem) { downloadStarts += 1 }
    // ONLINE_METHODS
}

extension WallpaperManager {
    var defaults: UserDefaults { UserDefaults(suiteName: ProcessInfo.processInfo.environment["MWX_IMPORT_ADMISSION_DOMAIN"]!)! }
    var wallpapersKey: String { "Wallpapers" }
    var initialIndexChangesKey: String { "WallpaperIndexStartupChangesV1" }
    func pathExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func isReadablePath(_ path: String) -> Bool { FileManager.default.isReadableFile(atPath: path) }
    // IMPORT_CACHE_METHODS
    func recordInitialIndexExplicitEdit(_ value: VideoWallpaper, fields: Set<WallpaperIndexStartupChanges.Field>, addedTags: [String] = []) {}
    func recordPlaybackHistoryIfNeeded(current: VideoWallpaper?, targetNormalizedPath: String, enabled: Bool) { if enabled { historyRequests += 1 } }
    func updateRecentWallpapers(_ value: VideoWallpaper) { recentRequests += 1 }
    func applySystemAudioSpectrumToEngine() {}
    func handleMissingWallpaperDuringSwitch(_ value: VideoWallpaper, userInitiated: Bool) { unexpectedMissingFallbacks += 1 }
    func scheduleImportedAssetsProcessing(_ urls: [URL]) { importedAssetRequests.append(contentsOf: urls) }

    // IMPORT_AND_APPLY_METHODS
}

enum FixtureAlertStyle { case warning }
enum FixtureAlertResponse { case alertSecondButtonReturn }
func makeAppAlert(title: String, message: String, style: FixtureAlertStyle, buttons: [String]) -> Int { fatalError("no alerts in this route") }
func appModalHostWindow() -> Int { fatalError("no window") }
func presentAppAlert(_ value: Int, in window: Int, completion: (FixtureAlertResponse) -> Void) { fatalError("no alerts") }

@MainActor final class SteamWorkshopServiceForImport {
    let steamDownloadLibraryRootURL: URL
    let steamLibraryVersionLeaseRegistry = SteamWorkshopLibraryVersionLeaseRegistry()
    var leases: SteamWorkshopLibraryVersionLeaseRegistry { steamLibraryVersionLeaseRegistry }
    var removingDownloadIDs = Set<String>(), lastPendingID: String?, downloadError: String?
    var leaseDuringIndexCommit = false
    var statusMessage = ""
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var submitImportedVideo: ImportedVideoPlaybackSubmission?
    init(root:URL){steamDownloadLibraryRootURL=root}
    func connect(_ manager: WallpaperManager) -> () -> Void {
        // WORKSHOP_SUBMISSION
        return { [weak self] in self?.submitImportedVideo = nil }
    }
    func advanceWebLaunchIntentGeneration() {}
    func markLaunchPending(recordID:String) { lastPendingID=recordID }
    func clearLaunchPending(matching recordID: String) {
        if recordID == lastPendingID { lastPendingID=nil }
    }
    func requestSceneRender(_ record:SteamWorkshopDownloadRecord,libraryPending:WallpaperPlaybackSequence.Pending?) -> Bool { fatalError("wrong runtime") }
    func requestMissingDependencyDownload(for record:SteamWorkshopDownloadRecord) { fatalError("no dependency") }
    func prepareWebWallpaper(_ record:SteamWorkshopDownloadRecord,pending:WallpaperPlaybackSequence.Pending) -> Bool { fatalError("wrong runtime") }
    func scheduleLaunchPendingFallbackClear(recordID: String) {}
    func makeRecord() throws -> (record:SteamWorkshopDownloadRecord, file:URL, identity:String) {
        typealias T = SteamWorkshopLibraryTransaction
        let id = "741001"
        let commit = SteamWorkshopLibraryCommit(version: 3, workshopId: id, jobId: "fake-import",
            attempt: 1, directoryName: id, manifestId: "77", contentDigest: String(repeating: "a", count: 64),
            contentType: "video", entryPath: "local.mp4", committedAt: Date(timeIntervalSince1970: 555),
            generation: "11111111-2222-4333-8444-555555555555")
        let folder = try T.contentURL(for:commit,libraryRoot:steamDownloadLibraryRootURL)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(commit).write(to:folder.appendingPathComponent(T.ownershipMarkerName))
        let file = folder.appendingPathComponent("local.mp4")
        try Data([1,2,3]).write(to:file)
        let record=SteamWorkshopDownloadRecord(id:id,title:"Steam fixture",description:"",tags:[],folderURL:folder,
            projectFileURL:nil,ownEntryHTMLURL:nil,dependencyHostEntryHTMLURL:nil,dependencyHostFolderURL:nil,
            entryHTMLURL:nil,resolvedWebRootURL:nil,previewURL:nil,sourceVideoURL:file,exportedVideoURL:nil,
            updatedAt:Date(timeIntervalSince1970:555),sizeText:"3 B",status:.ready,browserItem:nil,contentType:.video,
            dependencyItemID:nil,dependencyStatus:.none)
        return (record,file,T.storageIdentity(for:commit)!)
    }
    // WORKSHOP_METHODS
}
