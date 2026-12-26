import AVFoundation
import Combine
import Foundation

nonisolated final class VisibleRepairDecodeControl: @unchecked Sendable {
    static let shared = VisibleRepairDecodeControl()
    private let lock = NSLock()
    private var failedPath: String?
    private var controlledTime: ContinuousClock.Instant?

    static var now: ContinuousClock.Instant { shared.lock.withLock { shared.controlledTime ?? .now } }
    func setTime(_ time: ContinuousClock.Instant?) { lock.withLock { controlledTime = time } }

    func setFailure(_ path: String?) { lock.withLock { failedPath = path } }
    func blocks(_ generator: AVAssetImageGenerator) -> Bool {
        guard let url = (generator.asset as? AVURLAsset)?.url else { return false }
        return lock.withLock { failedPath == url.path }
    }
}

// Use the real adapter registration/delivery and the real card methods. Only
// the native collection's weak binding enumeration is represented here.
@MainActor final class VisibleRepairRecipient {
    struct Binding {
        struct Content { let providerReference: WallpaperReference }
        let visible: Bool
        let content: Content
    }
    final class WeakBindings {
        private final class Entry {
            weak var card: VideoCardProbe?
            let binding: Binding
            init(_ card: VideoCardProbe, _ binding: Binding) { self.card = card; self.binding = binding }
        }
        private var entries: [Entry] = []

        func set(_ card: VideoCardProbe, _ row: VideoWallpaper, visible: Bool) {
            entries.removeAll { $0.card == nil || $0.card === card }
            entries.append(Entry(card, Binding(visible: visible,
                content: .init(providerReference: .init(provider: .videoLibrary, sourceID: row.id)))))
        }

        func object(forKey card: VideoCardProbe) -> Binding? { entries.first { $0.card === card }?.binding }
        func keyEnumerator() -> [Any] { entries.compactMap(\.card) }
    }

    let bindings = WeakBindings()
    let videoThumbnails: AppKitThumbnailProvider
    init(_ provider: AppKitThumbnailProvider) {
        videoThumbnails = provider
        // ACTUAL_REPAIR_WIRE
    }

    // ACTUAL_REPAIR_DELIVERY
}

@MainActor func visibleRepairChecks(root: URL) throws {
    let url = root.appendingPathComponent("A.mov")
    let owner = try WallpaperManager(root: root.appendingPathComponent("repair-cache"))
    let row = VideoWallpaper(id: "repair", title: "Same media", path: url.path)
    let version = VideoStillFrame.sourceRevision(at: url.path)!
    let provider = AppKitThumbnailProvider(wallpaperManager: owner)
    let recipient = VisibleRepairRecipient(provider)
    owner.wallpapers = [row]
    let control = VisibleRepairDecodeControl.shared
    let started = ContinuousClock.now
    control.setTime(started)
    control.setFailure(row.path)
    defer { control.setFailure(nil); control.setTime(nil) }

    func pump(_ predicate: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(4)
        while !predicate(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.004)) }
        return predicate()
    }

    func bind(_ label: String, _ card: VideoCardProbe, revision: String? = nil, side: Int = 320) {
        card.observationName = label
        recipient.bindings.set(card, row, visible: true)
        card.configure(wallpaper: row, isSelected: false, isPlaying: false, multiSelectMode: false,
            thumbnailRequest: .init(width: side, height: side, mode: .fill), sourceRevision: revision ?? version,
            wallpaperManager: owner, thumbnailProvider: provider)
    }

    let first = VideoCardProbe(), second = VideoCardProbe(), hidden = VideoCardProbe(), stale = VideoCardProbe()
    var destroyed: VideoCardProbe? = VideoCardProbe()
    weak let destroyedReceipt = destroyed
    bind("repair-first", first); bind("repair-second", second, side: 448); bind("repair-hidden", hidden, side: 1984)
    bind("repair-stale", stale, revision: "retired-version", side: 2048)
    bind("repair-destroyed", destroyed!)
    let settled = pump {
        [first, second, hidden, stale, destroyed!].allSatisfy {
            !$0.thumbnailRequestIsPending && $0.thumbnailImageView.image == nil
        }
    }
    let observing = VideoThumbnailObservations.shared
    let validCooldown = owner.hasRecentThumbnailGenerationFailure(for: row.path)
    let originalAttempts = observing.count(url)
    hidden.setThumbnailVisible(false)
    recipient.bindings.set(hidden, row, visible: false)
    destroyed = nil
    var published: [String] = []
    let ready = owner.thumbnailReadyPublisher.sink { published.append($0) }
    control.setFailure(nil)
    control.setTime(started.advanced(by: .milliseconds(11_999)))
    provider.updateVisiblePreviewDemand(with: [row], sourceRevisions: [Data(row.id.utf8): version])
    let heldBeforeDeadline = pump { provider.fixtureVisibleRepairSettled(for: row) }
        && owner.hasRecentThumbnailGenerationFailure(for: row.path) && observing.count(url) == originalAttempts
        && first.thumbnailImageView.image == nil && second.thumbnailImageView.image == nil && published.isEmpty
    control.setTime(started.advanced(by: .seconds(12)))
    let expired = !owner.hasRecentThumbnailGenerationFailure(for: row.path)
    let repairHold = observing.holdNext(url)
    recipient.repairVisiblePreviews()
    let held = pump { repairHold.didEnter }
    let beforeQueued = owner.importStages.count("ensure-" + row.path)
    for _ in 0..<20 { recipient.repairVisiblePreviews() }
    let queued = DecodeHold()
    provider.decodeQueue.async { DispatchQueue.main.async { queued.arrive() } }
    let noDuplicate = held && pump { queued.didEnter }
        && owner.importStages.count("ensure-" + row.path) == beforeQueued
    repairHold.release.signal()
    let delivered = pump { first.thumbnailImageView.image != nil && second.thumbnailImageView.image != nil }
    let stats = VideoReadyDeliveryTrace.cardFinals
    let jpeg = owner.versionedThumbnailURL(for: url)
    let writes = owner.pathExists(jpeg.path)
    let calls = observing.count(url)
    let pixels = VideoThumbnailAsset.pixelSize(at: jpeg.path)
    let generated = VideoThumbnailAsset(path: jpeg.path, nativeSize: nil)
    func emptyConsumer(_ request: ThumbnailRequest?) -> VideoCardProbe {
        let card = VideoCardProbe()
        card.setThumbnailVisible(false)
        card.configure(wallpaper: row, isSelected: false, isPlaying: false, multiSelectMode: false,
            thumbnailRequest: request, sourceRevision: version, wallpaperManager: owner, thumbnailProvider: provider)
        card.thumbnailRequestIsPending = false
        card.thumbnailImageView.image = nil
        card.setThumbnailVisible(true)
        return card
    }
    let tooLarge = emptyConsumer(.init(width: 2000, height: 2000, mode: .fill))
    tooLarge.refreshThumbnailAfterRepair(row, sourceRevision: version, asset: generated)
    let tooLargeSettled = pump { !tooLarge.thumbnailRequestIsPending }
    let tooLargeDidNotRegenerate = tooLargeSettled && tooLarge.thumbnailImageView.image == nil
        && observing.count(url) == calls
    let missing = emptyConsumer(nil)
    try FileManager.default.removeItem(at: jpeg)
    missing.refreshThumbnailAfterRepair(row, sourceRevision: version, asset: generated)
    let missingSettled = pump { !missing.thumbnailRequestIsPending }
    let missingDidNotRegenerate = missingSettled && missing.thumbnailImageView.image == nil
        && observing.count(url) == calls
    let controls = ["initial-visible-requests-settled-on-original-failure": settled && validCooldown && originalAttempts == 5,
        "visible-repair-waits-until-twelve-elapsed-seconds": heldBeforeDeadline,
        "real-cooldown-ended-without-replacing-source": expired && VideoStillFrame.sourceRevision(at: row.path) == version,
        "same-visible-repair-cadence-does-not-enqueue-duplicate-consumers": noDuplicate,
        "normal-repair-wrote-one-file-and-left-the-library-untouched": writes && owner.wallpapers == [row] && published == [row.path] && calls == originalAttempts + 1]
    let checks = ["both-original-visible-cards-get-one-image-with-no-user-reload": delivered
            && stats["repair-first"] == [false, true] && stats["repair-second"] == [false, true],
        "hidden-recycled-and-wrong-version-owners-are-not-reactivated": destroyedReceipt == nil
            && stats["repair-hidden"] == [false] && stats["repair-stale"] == [false] && stats["repair-destroyed"] == [false],
        "one-repair-covers-largest-current-visible-geometry-not-hidden-or-retired": pixels.map {
            $0.height >= 447 && $0.height < 500
        } == true,
        "missing-or-insufficient-receipt-never-starts-another-AV-decode": tooLargeDidNotRegenerate && missingDidNotRegenerate]
    withExtendedLifetime((recipient, ready)) {}
    print(String(decoding: try JSONSerialization.data(withJSONObject: ["checks": checks, "controls": controls],
        options: [.sortedKeys]), as: UTF8.self))
}
