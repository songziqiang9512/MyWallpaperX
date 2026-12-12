// Appended to the real Manager/transaction/provider gate. Only native desktop
// reads/writes and displays are controlled; no real desktop or media is used.
@MainActor func runSystemDesktopWallpaperChecks(root: URL) throws -> [String: Bool] {
    var checks: [String: Bool] = [:]
    let desktop = DesktopLeaf.shared
    let original = [root.appendingPathComponent("original-a.jpg"), root.appendingPathComponent("original-b.jpg")]
    let image = root.appendingPathComponent("temporary-still.png")
    let other = root.appendingPathComponent("second-still.png")
    let dynamic = root.appendingPathComponent("dynamic-sync.jpg")
    for file in original + [image, other, dynamic] { try Data([7]).write(to: file) }
    let option = NSWorkspace.DesktopImageOptionKey(rawValue: "fixture-crop")
    func setup(sync: Bool = false) -> WallpaperManager {
        DesktopLeaf.screens = [DesktopScreen(id: 0), DesktopScreen(id: 1)]
        desktop.urls = [0: original[0], 1: original[1]]
        desktop.options = [0: [option: 17], 1: [option: 29]]
        desktop.failScreen = nil; desktop.failURLs = []; desktop.attempts = []
        let manager = WallpaperManager()
        manager.settings.syncSystemWallpaper = sync
        manager.staticFrameCacheDirectory = root
        manager.libraryPlaybackDispatcher = { [weak manager] pending in
            guard let manager else { return false }
            manager.setStaticWallpaper(URL(fileURLWithPath: pending.proposal.entry.reference.sourceID), libraryPending: pending)
            return true
        }
        return manager
    }
    func apply(_ url: URL, to manager: WallpaperManager) throws -> PlaybackSwitchTicket {
        let ref = WallpaperReference(provider: .staticImageLibrary, sourceID: url.path)
        let source = try WallpaperPlaybackSequence.Snapshot(source: .single(ref), revision: 1,
            entries: [.init(reference: ref, runtime: .systemStill, isPlayable: true)])
        guard let ticket = manager.requestLibraryPlayback(reference: ref, from: source) else {
            throw CocoaError(.fileReadUnknown)
        }
        return ticket
    }
    func quit(_ manager: WallpaperManager) {
        _ = manager.beginPlaybackIntent()
        manager.restoreSystemDesktopWallpaperOnTermination()
    }
    do {
        let manager = setup()
        let first = try apply(image, to: manager)
        let second = try apply(other, to: manager)
        checks["successful-static-images-retain-one-original-per-display"] = manager.playbackSwitch.committed?.ticket == second
            && first != second && manager.systemDesktop.appliedStill && manager.systemDesktop.writes.count == 2
            && manager.systemDesktop.writes[0]?.originalURL == original[0]
            && manager.systemDesktop.writes[1]?.originalURL == original[1]
        quit(manager)
        checks["normal-quit-restores-both-original-urls-and-options-when-sync-is-off"] = desktop.urls[0] == original[0]
            && desktop.urls[1] == original[1] && desktop.options[0]?[option] as? Int == 17
            && desktop.options[1]?[option] as? Int == 29
        let count = desktop.attempts.count
        manager.restoreSystemDesktopWallpaperOnTermination()
        checks["desktop-exit-restoration-settles-only-once"] = desktop.attempts.count == count
            && manager.systemDesktop.writes.isEmpty && !manager.systemDesktop.appliedStill
    }
    do {
        let manager = setup(sync: true)
        _ = try apply(image, to: manager)
        quit(manager)
        checks["sync-on-keeps-the-applied-static-desktop-on-normal-quit"] = desktop.urls[0] == image
            && desktop.urls[1] == image && desktop.attempts.count == 2
    }
    do {
        let manager = setup(sync: true)
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        manager.settings.syncSystemWallpaper = false
        _ = try apply(image, to: manager)
        quit(manager)
        checks["first-sync-write-baseline-survives-later-static-image-and-toggle-off"] = desktop.urls[0] == original[0] && desktop.urls[1] == original[1]
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        manager.settings.syncSystemWallpaper = true
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        manager.settings.syncSystemWallpaper = false
        quit(manager)
        checks["later-dynamic-frame-keeps-the-first-baseline-and-static-restoration-eligibility"] = desktop.urls[0] == original[0] && desktop.urls[1] == original[1]
    }
    do {
        let manager = setup(sync: true)
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        manager.settings.syncSystemWallpaper = false
        quit(manager)
        let copy = desktop.urls[0]!
        checks["dynamic-only-run-does-not-gain-a-new-exit-restoration-policy"] = desktop.urls[1] == copy
            && copy != original[0] && desktop.attempts.count == 2
        checks["video-desktop-copy-is-independent-of-the-preview"] = try copy != dynamic
            && Data(contentsOf: copy) == Data(contentsOf: dynamic)
    }
    do {
        let manager = setup(sync: true)
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        let first = desktop.urls[0]!
        try Data([8]).write(to: dynamic)
        desktop.failScreen = 1
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        let second = desktop.urls[0]!
        checks["partial-sync-keeps-the-failed-displays-last-copy"] = try desktop.urls[1] == first
            && Data(contentsOf: first) == Data([7]) && Data(contentsOf: second) == Data([8])
        desktop.failScreen = nil
        try manager.systemDesktop.apply(.videoPreview(dynamic))
        let current = desktop.urls[0]!
        checks["successful-retry-retires-both-superseded-copies"] = desktop.urls[1] == current
            && !FileManager.default.fileExists(atPath: first.path) && !FileManager.default.fileExists(atPath: second.path)
        let attempts = desktop.attempts.count
        let absent = root.appendingPathComponent("absent.jpg")
        checks["missing-preview-keeps-the-existing-desktop-copy"] = (try? manager.systemDesktop.apply(.videoPreview(absent))) == nil
            && desktop.attempts.count == attempts && FileManager.default.fileExists(atPath: current.path)
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        manager.settings.syncSystemWallpaper = true
        quit(manager)
        checks["final-sync-toggle-on-suppresses-a-previous-static-restoration"] = desktop.urls[0] == image
            && desktop.urls[1] == image && desktop.attempts.count == 2
    }
    do {
        let manager = setup()
        desktop.failScreen = 1
        let failed = try apply(image, to: manager)
        checks["partial-static-apply-failure-rolls-back-without-granting-exit-ownership"] = manager.playbackSwitch.committed?.ticket != failed
            && !manager.systemDesktop.appliedStill && manager.systemDesktop.writes.isEmpty
            && desktop.urls[0] == original[0] && desktop.urls[1] == original[1]
        let count = desktop.attempts.count
        desktop.failScreen = nil
        quit(manager)
        checks["failed-static-attempt-does-not-restore-or-rewrite-desktops-at-quit"] = desktop.attempts.count == count
    }
    do {
        let manager = setup()
        desktop.failScreen = 1; desktop.failURLs = [original[0]]
        let failed = try apply(image, to: manager)
        checks["first-partial-static-write-with-failed-rollback-retains-its-real-baseline"] = manager.playbackSwitch.committed?.ticket != failed
            && manager.systemDesktop.appliedStill && manager.systemDesktop.writes.count == 1
            && manager.systemDesktop.writes[0]?.originalURL == original[0]
            && manager.systemDesktop.writes[0]?.lastWrittenURL == image && desktop.urls[0] == image
        desktop.failScreen = nil; desktop.failURLs = []
        quit(manager)
        checks["failed-selection-with-a-successful-screen-write-can-restore-at-quit"] = desktop.urls[0] == original[0]
            && desktop.urls[1] == original[1] && desktop.options[0]?[option] as? Int == 17
    }
    do {
        let manager = setup()
        let first = try apply(image, to: manager)
        desktop.failScreen = 1; desktop.failURLs = [image]
        let failed = try apply(other, to: manager)
        checks["later-partial-failure-does-not-commit-but-tracks-the-last-real-desktop-write"] = manager.playbackSwitch.committed?.ticket == first
            && manager.playbackSwitch.committed?.ticket != failed && desktop.urls[0] == other
            && manager.systemDesktop.writes[0]?.originalURL == original[0]
            && manager.systemDesktop.writes[0]?.lastWrittenURL == other
        desktop.failScreen = nil; desktop.failURLs = []
        quit(manager)
        checks["later-failed-rollback-still-restores-the-first-user-desktop"] = desktop.urls[0] == original[0]
            && desktop.urls[1] == original[1] && desktop.options[0]?[option] as? Int == 17
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        let external = root.appendingPathComponent("external-user-choice.jpg")
        desktop.urls[0] = external
        quit(manager)
        checks["external-user-desktop-change-is-preserved-while-other-screen-restores"] = desktop.urls[0] == external
            && desktop.urls[1] == original[1] && desktop.attempts.filter { $0.0 == 0 }.count == 1
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        desktop.options[0] = [option: 83]
        quit(manager)
        checks["external-options-only-change-keeps-the-user-crop-at-the-same-image-url"] = desktop.urls[0] == image
            && desktop.options[0]?[option] as? Int == 83 && desktop.urls[1] == original[1]
            && desktop.attempts.filter { $0.0 == 0 }.count == 1
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        DesktopLeaf.screens = [DesktopScreen(id: 1)]
        let count = desktop.attempts.count
        quit(manager)
        checks["removed-display-is-not-restored-through-another-screens-index"] = desktop.attempts.count == count + 1
            && desktop.attempts.last?.0 == 1 && desktop.urls[0] == image && desktop.urls[1] == original[1]
    }
    do {
        let manager = setup()
        _ = try apply(image, to: manager)
        desktop.failURLs = [original[0]]
        quit(manager)
        checks["restoration-failure-is-local-to-one-display"] = desktop.urls[0] == image && desktop.urls[1] == original[1]
            && desktop.attempts.suffix(2).map(\.0) == [0, 1] && manager.systemDesktop.writes.isEmpty
    }
    do {
        let manager = setup()
        desktop.urls[0] = nil
        _ = try apply(image, to: manager)
        quit(manager)
        checks["unknown-original-desktop-is-not-replaced-by-a-guessed-file"] = desktop.urls[0] == image
            && desktop.urls[1] == original[1] && desktop.attempts.count == 3
    }
    do {
        let manager = setup()
        desktop.urls[0] = image
        _ = try apply(image, to: manager)
        _ = try apply(other, to: manager)
        quit(manager)
        checks["same-path-first-image-does-not-overwrite-baseline-url-or-options"] = desktop.urls[0] == image
            && desktop.options[0]?[option] as? Int == 17 && desktop.urls[1] == original[1]
    }
    do {
        let manager = setup(sync: true)
        let directory = root.appendingPathComponent("protected-system-frames", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager.staticFrameCacheDirectory = directory
        manager.thumbnailCacheDirectory = root.appendingPathComponent("discardable-thumbnails", isDirectory: true)
        let baseline = directory.appendingPathComponent("system-wallpaper-active-baseline.jpg")
        let frame = directory.appendingPathComponent("temporary.jpg")
        let stale = directory.appendingPathComponent("system-wallpaper-active-stale.jpg")
        let preview = directory.appendingPathComponent("ordinary-frame.jpg")
        let removed = directory.appendingPathComponent("purged-derived-frame.jpg")
        for file in [baseline, frame, stale, preview, removed] { try Data([8]).write(to: file) }
        desktop.urls = [0: baseline, 1: baseline]
        try manager.systemDesktop.apply(.capture(frame))
        let current = desktop.urls[0]!
        checks["sync-copy-cleanup-keeps-baseline-and-current-without-retaining-all-old-copies"] = FileManager.default.fileExists(atPath: baseline.path) && FileManager.default.fileExists(atPath: current.path)
            && !FileManager.default.fileExists(atPath: stale.path)
        manager.clearPreviewCacheArtifacts()
        checks["cache-clear-keeps-both-active-desktop-files"] = FileManager.default.fileExists(atPath: baseline.path)
            && FileManager.default.fileExists(atPath: current.path) && !FileManager.default.fileExists(atPath: removed.path)
        _ = try apply(image, to: manager)
        manager.settings.syncSystemWallpaper = false
        manager.clearPreviewCacheArtifacts()
        checks["original-cache-clear-keeps-only-desktop-ownership-files"] = FileManager.default.fileExists(atPath: baseline.path)
            && !FileManager.default.fileExists(atPath: preview.path) && !FileManager.default.fileExists(atPath: current.path)
        quit(manager)
        checks["protected-app-managed-baseline-remains-restorable-after-cache-clear"] = desktop.urls[0] == baseline
            && desktop.urls[1] == baseline && FileManager.default.fileExists(atPath: baseline.path)
    }
    DesktopLeaf.screens = [DesktopScreen(id: 0), DesktopScreen(id: 1)]
    return checks
}


// Only delivery and native capture are controlled; encoding, publication,
// desktop writes, identity guards and cleanup use the production owners.
@MainActor enum RuntimeFrameDelivery {
    static var delayed: [DispatchWorkItem] = [], workers: [() -> Void] = [], mains: [() -> Void] = []
    static var delays: [TimeInterval] = [], captures = 0
    static var recordID: String?, image: NSImage?
    static var sceneFrame: ((URL?) -> Void)?
    static func after(delay: TimeInterval, execute: DispatchWorkItem) { delays.append(delay); delayed.append(execute) }
    static func utility(_ work: @escaping () -> Void) { workers.append(work) }
    static func main(_ work: @escaping () -> Void) { mains.append(work) }
}
extension WallpaperEngine {
    var currentWebRecordID: String? { RuntimeFrameDelivery.recordID }
    func captureWebWallpaperFrame(completion: @escaping (NSImage?) -> Void) {
        RuntimeFrameDelivery.captures += 1; completion(RuntimeFrameDelivery.image)
    }
}
extension SceneDaemonClient {
    var activeRecordID: String? { RuntimeFrameDelivery.recordID }
    var launchState: ScenePlaybackLoadRequest? { nil }
    func captureSurfaceFrame(completion: @escaping (URL?) -> Void) { RuntimeFrameDelivery.sceneFrame = completion }
}

@MainActor func runRuntimeFrameSystemWallpaperChecks(root: URL) throws -> [String: Bool] {
    var checks: [String: Bool] = [:]
    let desktop = DesktopLeaf.shared
    func jpeg(_ red: UInt8, _ blue: UInt8) throws -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 24, bitsPerPixel: 24)!
        for i in 0..<64 { rep.bitmapData![i * 3] = red; rep.bitmapData![i * 3 + 1] = 0; rep.bitmapData![i * 3 + 2] = blue }
        let url = root.appendingPathComponent(UUID().uuidString + ".jpg")
        try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!.write(to: url)
        return NSImage(data: try Data(contentsOf: url))!
    }
    func rgb(_ url: URL) throws -> [Double] {
        let color = NSBitmapImageRep(data: try Data(contentsOf: url))!.colorAt(x: 0, y: 0)!.usingColorSpace(.deviceRGB)!
        return [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
    }
    func temporaryFrames(_ manager: WallpaperManager) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: manager.staticFrameCacheDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("runtime-sync-web-") }
    }
    func setup(sync: Bool = true) throws -> WallpaperManager {
        RuntimeFrameDelivery.delayed = []; RuntimeFrameDelivery.workers = []; RuntimeFrameDelivery.mains = []
        RuntimeFrameDelivery.delays = []; RuntimeFrameDelivery.captures = 0
        RuntimeFrameDelivery.recordID = nil; RuntimeFrameDelivery.image = nil; RuntimeFrameDelivery.sceneFrame = nil
        desktop.attempts = []; desktop.failURLs = []; desktop.failScreen = nil
        desktop.urls = [0: root.appendingPathComponent("original-a.jpg"), 1: root.appendingPathComponent("original-b.jpg")]
        let manager = WallpaperManager(); manager.settings.syncSystemWallpaper = sync
        manager.staticFrameCacheDirectory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        manager.thumbnailCacheDirectory = manager.staticFrameCacheDirectory.appendingPathComponent("thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: manager.staticFrameCacheDirectory, withIntermediateDirectories: true)
        return manager
    }
    func request(_ manager: WallpaperManager, _ record: String, runtime: WallpaperRuntimeKind) throws -> PlaybackSwitchTicket {
        let reference = WallpaperReference(provider: .steamWorkshop, sourceID: record)
        let source = try WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 1,
            entries: [.init(reference: reference, runtime: runtime, isPlayable: true)])
        manager.libraryPlaybackDispatcher = { [weak manager] pending in
            guard let manager else { return false }
            if runtime == .scene {
                manager.setSceneWallpaper(.init(recordID: record), resourceLifetime: nil,
                    intentEpoch: pending.ticket.epoch, libraryPending: pending)
                return true
            }
            return manager.setWebWallpaper(.init(entryURL: root.appendingPathComponent("index.html"), rootURL: root,
                propertiesJSON: "{}", source: .steamWorkshop, recordID: record, language: "en-us", runtimeProfile: .standard,
                multiDisplayEnabled: false), libraryPending: pending)
        }
        return manager.requestLibraryPlayback(reference: reference, from: source)!
    }
    @discardableResult func commit(_ manager: WallpaperManager, _ record: String, _ image: NSImage?,
                                   runtime: WallpaperRuntimeKind = .web) throws -> PlaybackSwitchTicket {
        let ticket = try request(manager, record, runtime: runtime)
        let endpoint = NativeEndpoint(ticket)
        endpoint.onFinalize = { RuntimeFrameDelivery.recordID = record; RuntimeFrameDelivery.image = image }
        manager.switchPrepared(ticket, endpoint: endpoint.endpoint); endpoint.show(manager)
        precondition(manager.playbackSwitch.committed?.ticket == ticket)
        return ticket
    }
    let red = try jpeg(255, 0), blue = try jpeg(0, 255)
    do {
        let manager = try setup()
        let current = try commit(manager, "current", red)
        let candidate = try request(manager, "candidate", runtime: .scene)
        manager.settings.volume = 37
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        manager.switchFailed(candidate, reason: "controlled preparation failure")
        RuntimeFrameDelivery.workers.removeFirst()()
        RuntimeFrameDelivery.mains.removeFirst()()
        checks["candidate-failure-and-volume-change-keep-the-committed-sync"] = try desktop.attempts.count == 2
            && manager.playbackSwitch.committed?.ticket == current && rgb(desktop.urls[0]!)[0] > 0.8
    }
    do {
        let manager = try setup()
        let current = try commit(manager, "lost", red)
        let pending = RuntimeFrameDelivery.delayed.removeFirst()
        manager.switchLost(current, reason: "controlled output loss")
        checks["lost-output-releases-delayed-capture"] = pending.isCancelled && manager.desktopFrameSync == nil
    }
    do {
        let manager = try setup()
        try commit(manager, "quitting", red)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()()
        manager.restoreSystemDesktopWallpaperOnTermination()
        RuntimeFrameDelivery.mains.removeFirst()()
        checks["termination-retires-an-encoded-but-undelivered-frame"] = try desktop.attempts.isEmpty
            && temporaryFrames(manager).isEmpty
    }
    do {
        let manager = try setup()
        let prior = desktop.urls[1]
        let scene = try commit(manager, "scene", nil, runtime: .scene)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        let temporary = root.appendingPathComponent("capture.jpg")
        try Data([1, 2, 3]).write(to: temporary)
        desktop.failScreen = 1
        RuntimeFrameDelivery.sceneFrame!(temporary)
        let output = desktop.urls[0]!
        checks["scene-sync-transfers-only-the-successful-display"] = try !FileManager.default.fileExists(atPath: temporary.path)
            && Data(contentsOf: output) == Data([1, 2, 3]) && desktop.urls[1] == prior
            && manager.playbackSwitch.committed?.ticket == scene
        desktop.failScreen = nil
        try commit(manager, "other-scene", nil, runtime: .scene)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        try Data([4]).write(to: temporary)
        try commit(manager, "successor", red)
        RuntimeFrameDelivery.sceneFrame!(temporary)
        checks["late-scene-capture-is-consumed-without-overwriting-successor"] = !FileManager.default.fileExists(atPath: temporary.path)
            && desktop.urls[0] == output && desktop.attempts.count == 2
    }
    do {
        var manager: WallpaperManager? = try setup()
        weak var released = manager
        try commit(manager!, "released-scene", nil, runtime: .scene)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        let temporary = root.appendingPathComponent("orphan.jpg")
        try Data([8]).write(to: temporary)
        manager = nil
        RuntimeFrameDelivery.sceneFrame!(temporary)
        checks["released-owner-removes-late-scene-capture"] = released == nil
            && !FileManager.default.fileExists(atPath: temporary.path) && desktop.attempts.isEmpty
    }
    do {
        let manager = try setup()
        try commit(manager, "toggle", blue)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        manager.setSyncSystemWallpaperEnabled(false)
        manager.setSyncSystemWallpaperEnabled(true)
        RuntimeFrameDelivery.workers.removeFirst()()
        checks["turning-sync-back-on-does-not-revive-cancelled-encoding"] = try desktop.attempts.isEmpty
            && RuntimeFrameDelivery.mains.isEmpty && temporaryFrames(manager).isEmpty
    }
    do {
        let manager = try setup()
        try commit(manager, "first", red)
        let obsolete = RuntimeFrameDelivery.delayed.removeFirst()
        try commit(manager, "next", blue)
        let pending = RuntimeFrameDelivery.delayed.removeFirst()
        manager.stopCurrentPlayback()
        checks["replacement-and-stop-release-delayed-captures"] = obsolete.isCancelled && pending.isCancelled
            && manager.desktopFrameSync == nil && RuntimeFrameDelivery.captures == 0
    }
    do {
        let manager = try setup()
        try commit(manager, "bulk", red)
        let delayed = RuntimeFrameDelivery.delayed.removeFirst()
        var preferences = manager.settings
        preferences.syncSystemWallpaper = false
        manager.settings = preferences
        preferences.syncSystemWallpaper = true
        manager.settings = preferences
        checks["replacing-preferences-cancels-the-delayed-capture"] = delayed.isCancelled && manager.desktopFrameSync == nil
    }
    do {
        let manager = try setup()
        DesktopLeaf.screens = [DesktopScreen(id: 0)]
        desktop.failScreen = 0
        let original = desktop.urls
        let ticket = try commit(manager, "write-failure", blue)
        RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()(); RuntimeFrameDelivery.mains.removeFirst()()
        let files = try FileManager.default.contentsOfDirectory(atPath: manager.staticFrameCacheDirectory.path)
        checks["failed-sync-keeps-playback-and-reclaims-unapplied-jpeg"] = manager.playbackSwitch.committed?.ticket == ticket
            && desktop.urls == original && desktop.attempts.count == 1 && files.isEmpty
        DesktopLeaf.screens = [DesktopScreen(id: 0), DesktopScreen(id: 1)]
    }
    do {
        let manager = try setup()
        let nested = manager.staticFrameCacheDirectory.appendingPathComponent("cached", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let selected = nested.appendingPathComponent("desktop.jpg")
        try Data([9]).write(to: selected)
        desktop.urls[0] = selected
        manager.clearPreviewCacheArtifacts()
        checks["clear-before-first-app-write-preserves-system-desktop-in-nested-cache"] =
            (try? Data(contentsOf: selected)) == Data([9])
    }
    do {
        let manager = try setup()
        let a = try commit(manager, "A", red); RuntimeFrameDelivery.delayed.removeFirst().perform()
        let b = try commit(manager, "B", blue); RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.remove(at: 1)(); RuntimeFrameDelivery.workers.removeFirst()()
        RuntimeFrameDelivery.mains.removeFirst()()
        let copied = desktop.urls[0]!, color = try rgb(copied)
        checks["runtime-sync-reversed-workers-publish-the-current-blue-frame"] = a != b && color[2] > 0.8 && color[0] < 0.2
            && manager.playbackSwitch.committed?.ticket == b && copied.lastPathComponent.hasPrefix("system-wallpaper-active-")
        checks["superseded-worker-skips-encoding"] = try desktop.attempts.count == 2
            && RuntimeFrameDelivery.mains.isEmpty && temporaryFrames(manager).isEmpty
        checks["runtime-sync-keeps-the-original-five-second-capture-request"] = RuntimeFrameDelivery.delays == [5, 5]
    }
    do {
        let manager = try setup()
        for image in [red, blue] {
            try commit(manager, "same-record", image)
            RuntimeFrameDelivery.delayed.removeFirst().perform()
            RuntimeFrameDelivery.workers.removeFirst()()
        }
        let frames = try temporaryFrames(manager)
        RuntimeFrameDelivery.mains.removeLast()()
        RuntimeFrameDelivery.mains.removeFirst()()
        checks["runtime-sync-stale-main-cannot-write-and-releases-its-temporary-frame"] = try frames.count == 2
            && desktop.attempts.count == 2 && rgb(desktop.urls[0]!)[2] > 0.8 && temporaryFrames(manager).isEmpty
    }
    do {
        var manager: WallpaperManager? = try setup()
        weak var released = manager
        try commit(manager!, "release", red); RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()()
        let frames = try temporaryFrames(manager!)
        manager = nil; RuntimeFrameDelivery.mains.removeFirst()()
        checks["runtime-sync-released-manager-cleans-the-worker-file-without-writing"] = released == nil && frames.count == 1
            && frames.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } && desktop.attempts.isEmpty
    }
    do {
        let manager = try setup()
        let stable = manager.staticFrameCacheDirectory.appendingPathComponent("runtime-sync-web.jpg"), previous = Data([4, 8, 15, 16])
        try previous.write(to: stable)
        try manager.systemDesktop.apply(.still(stable))
        desktop.attempts = []
        try commit(manager, "clear", blue); RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()()
        manager.clearPreviewCacheArtifacts(); RuntimeFrameDelivery.mains.removeFirst()()
        let remaining = try temporaryFrames(manager), preserved = try Data(contentsOf: stable)
        checks["runtime-sync-cache-clear-makes-publication-fail-without-a-desktop-write"] = desktop.attempts.isEmpty
            && preserved == previous && remaining.isEmpty
    }
    do {
        let manager = try setup()
        try commit(manager, "direct-frame", blue); RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()()
        let staged = try temporaryFrames(manager).first!
        let before = try FileManager.default.attributesOfItem(atPath: staged.path)[.systemFileNumber] as? NSNumber
        RuntimeFrameDelivery.mains.removeFirst()()
        let applied = desktop.urls[0]!
        let after = try FileManager.default.attributesOfItem(atPath: applied.path)[.systemFileNumber] as? NSNumber
        let color = try rgb(applied)
        checks["runtime-sync-transfers-the-encoded-file-without-a-stable-copy"] = try before != nil && before == after
            && desktop.urls[1] == applied && color[2] > 0.8 && FileManager.default.contentsOfDirectory(atPath: manager.staticFrameCacheDirectory.path) == [applied.lastPathComponent]
    }
    do {
        let manager = try setup(sync: false)
        try commit(manager, "disabled", red)
        checks["runtime-sync-disabled-does-not-capture-encode-or-write"] = RuntimeFrameDelivery.delayed.isEmpty
            && RuntimeFrameDelivery.workers.isEmpty && RuntimeFrameDelivery.captures == 0 && desktop.attempts.isEmpty
    }
    do {
        let manager = try setup()
        try commit(manager, "no-image", nil); RuntimeFrameDelivery.delayed.removeFirst().perform()
        checks["runtime-sync-missing-capture-does-not-enqueue-a-worker"] = RuntimeFrameDelivery.captures == 1
            && RuntimeFrameDelivery.workers.isEmpty && RuntimeFrameDelivery.mains.isEmpty && desktop.attempts.isEmpty
    }
    do {
        let manager = try setup()
        manager.staticFrameCacheDirectory.appendPathComponent("missing-directory", isDirectory: true)
        try commit(manager, "writer-failure", red); RuntimeFrameDelivery.delayed.removeFirst().perform()
        RuntimeFrameDelivery.workers.removeFirst()()
        checks["runtime-sync-writer-failure-does-not-enqueue-application"] = RuntimeFrameDelivery.mains.isEmpty && desktop.attempts.isEmpty
    }
    return checks
}
