import Combine
import Foundation

/// One App-owned live value projection. Original providers retain files,
/// availability checks, commands and transfer observers. Queries read `catalog`.
/// Trusted download ↔ Video UUID receipts await the import publisher and are
/// never guessed from a path or title.
@MainActor final class WallpaperLibraryCatalogController: ObservableObject {
    @Published private(set) var catalog = WallpaperLibraryCatalog()
    let visibleLocalFactsRefreshed = PassthroughSubject<Void, Never>()
    private let videoLibrary: VideoLibraryIndex
    private let images: SILService
    private let steam: SteamWorkshopService
    private let pixabay: PixabayService
    private let onlineImages = OnlineImageLibrary.shared
    private var subscriptions = Set<AnyCancellable>()
    private var videoTask: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private var steamTask: Task<Void, Never>?
    private var revisions: [WallpaperProvider: UInt64] = [:]
    private var publishedRevisions: [WallpaperProvider: UInt64] = [:]
    private var projectedPixabayRevision: UInt64?
    private var refreshVideos = false
    private var refreshImages = false
    private var refreshSteam = false
    private var steamRefreshReferences = Set<WallpaperReference>()
    private var projectedSteamRecords: [SteamWorkshopDownloadRecord] = []
    private var latestSteamJobs: [SteamDownloadJob] = []
    private var projectedOnlineImages: [OnlineImageSource: (records: OnlineImageLocalSnapshot.Records?,
        unavailable: Set<OnlineImageAssetID>)] = [:]
    // Both local projections preserve source order. Availability changes replace rows in place.
    private typealias Positions = [WallpaperReference: [Int]]
    private var localPositions: [WallpaperProvider: Positions] = [:]
    private var visibleReferences: [UUID: Set<WallpaperReference>] = [:]
    private var visibleAvailabilityTask: Task<Void, Never>?
    private var visibleAvailabilityGeneration = UUID()
    private var downloadHides: [WallpaperReference: Int64] = [:]
    private var downloadHideRevision: Int64 = 0

    init(videoLibrary: VideoLibraryIndex, images: SILService, steam: SteamWorkshopService, pixabay: PixabayService) {
        self.videoLibrary = videoLibrary
        self.images = images
        self.steam = steam
        self.pixabay = pixabay
        videoLibrary.$wallpapers.combineLatest(videoLibrary.$didFinishInitialIndexLoad).removeDuplicates { lhs, rhs in
            lhs.1 == rhs.1 && lhs.0 == rhs.0 && zip(lhs.0, rhs.0).allSatisfy { $0.id.utf8.elementsEqual($1.id.utf8) }
        }.sink { [weak self] values, loaded in
            self?.replaceVideos(values, loaded: loaded)
        }.store(in: &subscriptions)
        images.$wallpapers.removeDuplicates { lhs, rhs in
            lhs == rhs && zip(lhs, rhs).allSatisfy { $0.id.utf8.elementsEqual($1.id.utf8) }
        }.sink { [weak self] values in
            self?.replaceImages(values)
        }.store(in: &subscriptions)
        steam.$downloads.combineLatest(steam.steamAuth.$steamId)
            .sink { [weak self] records, account in
                self?.updateDownloadsExclusions(records, account: account)
            }.store(in: &subscriptions)
        // Job history also changes independently of jobs (clear/prune/remove).
        // Defer willSet delivery before the original fact owner reads history.
        steam.downloadJobStore.$history.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.updateDownloadsExclusions(self.steam.downloads, account: self.steam.steamAuth.steamId)
        }.store(in: &subscriptions)
        pixabay.$downloadedContent.removeDuplicates {
            $0.entries == $1.entries && ($0.revision == 0) == ($1.revision == 0) && $0.status == $1.status
        }.sink { [weak self] snapshot in
            self?.replaceOnline(snapshot)
        }.store(in: &subscriptions)
        onlineImages.$snapshot.removeDuplicates().sink { [weak self] snapshot in
            self?.replaceOnlineImages(snapshot)
        }.store(in: &subscriptions)
        Publishers.CombineLatest4(steam.$downloads, steam.downloadJobStore.$jobs, steam.steamAuth.$steamId, steam.$hasCompletedInstalledLibraryLoad)
            .removeDuplicates { lhs, rhs in
                lhs.0 == rhs.0 && lhs.1 == rhs.1 && lhs.2 == rhs.2 && lhs.3 == rhs.3
                    && zip(lhs.0, rhs.0).allSatisfy { $0.id.utf8.elementsEqual($1.id.utf8) }
                    && zip(lhs.1, rhs.1).allSatisfy { $0.workshopItemId.utf8.elementsEqual($1.workshopItemId.utf8) }
            }
            .sink { [weak self] records, jobs, account, loaded in
                self?.replaceSteam(records, jobs: jobs, account: account, loaded: loaded)
            }.store(in: &subscriptions)
    }

    deinit { videoTask?.cancel(); imageTask?.cancel(); steamTask?.cancel(); visibleAvailabilityTask?.cancel() }

    func hideDownloads(_ references: Set<WallpaperReference>) {
        guard !references.isEmpty else { return }
        downloadHideRevision += 1
        for reference in references { downloadHides[reference] = downloadHideRevision }
        publishDownloadHides()
    }

    var hasDownloadHides: Bool { !downloadHides.isEmpty }

    func downloadHideRevisions(for references: Set<WallpaperReference>, canonical: [WallpaperReference: WallpaperReference]) -> [WallpaperReference: Int64] {
        var revisions: [WallpaperReference: Int64] = [:]
        for (reference, revision) in downloadHides {
            let key = canonical[reference]!
            revisions[key] = max(revisions[key] ?? revision, revision)
        }
        var result: [WallpaperReference: Int64] = [:]
        for reference in references { result[reference] = revisions[canonical[reference]!] }
        return result
    }

    func restoreDownload(_ reference: WallpaperReference, expectedRevision: Int64?, canonical: [WallpaperReference: WallpaperReference]) {
        let current = downloadHideRevisions(for: [reference], canonical: canonical)[reference]
        guard let current, current == expectedRevision else { return }
        downloadHides = downloadHides.filter { canonical[$0.key] != canonical[reference] }
        publishDownloadHides()
    }

    private func publishDownloadHides() {
        var next = catalog
        next.sessionHiddenDownloadReferences = Set(downloadHides.keys)
        next.revision &+= 1
        catalog = next
    }

    /// Visibility is a consumer lease, not another source index. One cadence
    /// replaces the retired Video/SIL grids' visible-file probes. Hidden pages
    /// and closed pickers release their leases; ordinary queries never stat files.
    func setVisibleReferences(_ references: Set<WallpaperReference>, sourceToken: UUID) {
        let isLocal: (WallpaperReference) -> Bool = { $0.provider == .videoLibrary || $0.provider == .staticImageLibrary }
        let local = references.allSatisfy(isLocal) ? references : references.filter(isLocal)
        let previous = visibleReferences[sourceToken] ?? []
        guard previous != local else { return }
        if local.isEmpty { visibleReferences.removeValue(forKey: sourceToken) }
        else { visibleReferences[sourceToken] = local }
        // Only changed references not held by another viewport affect the worker.
        if visibleReferences.count > (local.isEmpty ? 0 : 1) {
            var changed = previous.symmetricDifference(local)
            for (token, references) in visibleReferences where token != sourceToken {
                changed.subtract(references)
                if changed.isEmpty { return }
            }
        }
        visibleAvailabilityGeneration = UUID()
        if visibleReferences.isEmpty { visibleAvailabilityTask?.cancel() }
        else { startVisibleAvailabilityIfNeeded() }
    }

    private func startVisibleAvailabilityIfNeeded() {
        // A cancelled stat on a slow/removable volume may still be blocked.
        // Keep that task tracked until it actually exits; viewport changes must
        // never fan out more workers behind a cancelled parent.
        guard visibleAvailabilityTask == nil, !visibleReferences.isEmpty else { return }
        visibleAvailabilityTask = Task { [weak self] in
            defer { self?.finishVisibleAvailabilityLoop() }
            while !Task.isCancelled, self?.visibleReferences.isEmpty == false {
                let generation = self?.visibleAvailabilityGeneration
                await self?.refreshVisibleAvailability()
                guard !Task.isCancelled else { return }
                if generation == self?.visibleAvailabilityGeneration {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
                // A changed viewport gets exactly one fresh pass after the
                // prior worker returns, without waiting for the next cadence.
            }
        }
    }

    private func finishVisibleAvailabilityLoop() {
        visibleAvailabilityTask = nil
        startVisibleAvailabilityIfNeeded()
    }

    private func refreshVisibleAvailability() async {
        let generation = visibleAvailabilityGeneration
        let references = visibleReferences.count < 2
            ? visibleReferences.values.first ?? []
            : Set(visibleReferences.values.flatMap { $0 })
        let videoRevision = revisions[.videoLibrary]
        let videoValues: [VideoWallpaper]
        if references.contains(where: { $0.provider == .videoLibrary }) {
            let values = videoLibrary.wallpapers
            let indices = await Self.visibleSourceIndices(localPositions, references: references, provider: .videoLibrary)
            guard !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
            // The viewport may still request the same ID after its source is
            // replaced. Do not open the old files merely to reject them later.
            videoValues = revisions[.videoLibrary] == videoRevision ? indices.map { values[$0] } : []
        } else { videoValues = [] }
        if !videoValues.isEmpty {
            let updates = await VideoLibraryLocalFiles.items(for: videoValues)
            guard !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
            await mergeVisibleAvailability(updates, provider: .videoLibrary, revision: videoRevision, generation: generation)
            guard !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
            if revisions[.videoLibrary] == videoRevision { visibleLocalFactsRefreshed.send() }
        }
        let imageRevision = revisions[.staticImageLibrary]
        let imageValues: [SILWallpaper]
        if references.contains(where: { $0.provider == .staticImageLibrary }) {
            let values = images.wallpapers
            let indices = await Self.visibleSourceIndices(localPositions, references: references, provider: .staticImageLibrary)
            guard !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
            imageValues = revisions[.staticImageLibrary] == imageRevision ? indices.map { values[$0] } : []
        } else { imageValues = [] }
        if !imageValues.isEmpty {
            let updates = await images.libraryContentItems(from: imageValues)
            guard !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
            await mergeVisibleAvailability(updates, provider: .staticImageLibrary, revision: imageRevision, generation: generation)
        }
    }

    private func mergeVisibleAvailability(_ updates: [WallpaperContentItem], provider: WallpaperProvider,
                                          revision: UInt64?, generation: UUID) async {
        // A rename/removal/reimport can publish while its old path is checked.
        // Only the unchanged source generation may accept the worker receipt.
        guard let revision, revisions[provider] == revision, publishedRevisions[provider] == revision else { return }
        let previous = provider == .videoLibrary ? catalog.videos : catalog.images
        guard let next = await Self.mergedVisibleAvailability(updates, into: previous, positions: localPositions[provider] ?? [:]),
              !Task.isCancelled, generation == visibleAvailabilityGeneration else { return }
        publish(next, provider: provider, revision: revision, loaded: catalog.loadedProviders.contains(provider))
    }

    @concurrent nonisolated private static func visibleSourceIndices(_ positions: [WallpaperProvider: Positions],
        references: Set<WallpaperReference>, provider: WallpaperProvider) async -> [Int] {
        guard let rows = positions[provider] else { return [] }
        return references.flatMap { rows[$0] ?? [] }.sorted()
    }

    @concurrent nonisolated private static func mergedVisibleAvailability(_ updates: [WallpaperContentItem],
        into previous: [WallpaperContentItem], positions: Positions) async -> [WallpaperContentItem]? {
        var seen = Set<WallpaperReference>(minimumCapacity: updates.count)
        var next = previous
        var changed = false
        // The first receipt wins, even when it matches the published row.
        for offset in updates.indices {
            let reference = updates[offset].providerReference
            guard seen.insert(reference).inserted else { continue }
            for index in positions[reference] ?? [] where updates[offset] != previous[index] {
                next[index] = updates[offset]
                changed = true
            }
        }
        return changed ? next : nil
    }

    /// Explicit refresh intent, separate from querying, searching or scrolling.
    /// The original source workers resolve current availability once per batch.
    func refreshAvailability() {
        refreshVideos = true
        refreshImages = true
        refreshSteam = true
        pixabay.refreshDownloadedContent()
        onlineImages.refreshLocal(Set(OnlineImageSource.allCases.filter { catalog.sourceScanStatuses[$0.provider] != nil }))
        replaceVideos(videoLibrary.wallpapers, loaded: videoLibrary.didFinishInitialIndexLoad)
        replaceImages(images.wallpapers)
        replaceSteam(steam.downloads, jobs: steam.downloadJobStore.jobs, account: steam.steamAuth.steamId,
                     loaded: steam.hasCompletedInstalledLibraryLoad)
    }

    private func updateDownloadsExclusions(_ records: [SteamWorkshopDownloadRecord], account: String?) {
        let excluded = steam.excludedDownloadReferences(in: records, accountSteamID: account)
        // Revoke foreign task-only facts synchronously with account willSet.
        // Published local rows remain shared even if an old task has the same ID.
        var foreign = Set<WallpaperReference>()
        for index in records.indices {
            guard let owner = records[index].intentAccountSteamID else { continue }
            if let account, !account.isEmpty, owner.utf8.elementsEqual(account.utf8) { continue }
            foreign.insert(WallpaperReference(provider: .steamWorkshop, sourceID: records[index].id))
        }
        if !foreign.isEmpty {
            for index in records.indices where records[index].intentAccountSteamID == nil {
                foreign.remove(WallpaperReference(provider: .steamWorkshop, sourceID: records[index].id))
                if foreign.isEmpty { break }
            }
        }
        // Preserve source order. Do not copy unrelated provider rows unless a task is actually revoked.
        var retained: [WallpaperContentItem]?
        if !foreign.isEmpty {
            let downloads = catalog.downloads
            for index in downloads.indices {
                if foreign.contains(downloads[index].providerReference) {
                    if retained == nil { retained = Array(downloads[..<index]) }
                } else {
                    retained?.append(downloads[index])
                }
            }
        }
        guard retained != nil || catalog.excludedDownloadReferences != excluded else { return }
        var next = catalog
        if let retained { next.downloads = retained }
        next.excludedDownloadReferences = excluded
        next.revision &+= 1
        catalog = next
    }

    private func nextRevision(_ provider: WallpaperProvider) -> UInt64 {
        let revision = (revisions[provider] ?? 0) &+ 1
        revisions[provider] = revision
        return revision
    }

    /// The warm path can take a known row by offset. Reorders look up the
    /// first old position by opaque ID; the cold path owns all other receipts.
    private nonisolated static func warmVideoRows(_ values: [VideoWallpaper],
        previous rows: [WallpaperContentItem], positions: Positions
    ) -> (items: [WallpaperContentItem], pending: [Int], sameOrder: Bool) {
        var pending: [Int] = []
        var sameOrder = true
        let items = values.indices.map { index in
            let value = values[index]
            let prior: Int?
            if rows[index].providerReference.matchesSourceID(value.id) { prior = index }
            else {
                sameOrder = false
                prior = positions[.init(provider: .videoLibrary, sourceID: value.id)]?.first
            }
            var available = true
            var resourceRevision: String?
            if let prior, let path = rows[prior].locator.path, WallpaperReference.sameSourceBytes(path, value.path) {
                let card = rows[prior]
                if VideoLibraryContentProjection.matchesDisplay(card, value) { return card }
                available = card.publishedAvailability.isAvailable
                resourceRevision = card.metadata.resourceRevision
            } else { pending.append(index) }
            return VideoLibraryContentProjection.project(value, facts: .init(isPublishedLocally: true,
                isAvailable: available, canPlay: available, canDelete: true, canQuickLook: true,
                resourceRevision: resourceRevision))
        }
        return (items, pending, sameOrder)
    }

    private func replaceVideos(_ values: [VideoWallpaper], loaded: Bool) {
        videoTask?.cancel()
        let rows = catalog.videos
        let positions = localPositions[.videoLibrary] ?? [:]
        let reuse = !refreshVideos && publishedRevisions[.videoLibrary] == revisions[.videoLibrary]
        let revision = nextRevision(.videoLibrary)
        var pending: [Int] = []
        var sameOrder = positions.count == values.count
        let initial: [WallpaperContentItem]
        if reuse && positions.count == rows.count && rows.count == values.count {
            (initial, pending, sameOrder) = Self.warmVideoRows(values, previous: rows, positions: positions)
        } else {
            initial = values.indices.map { index in
                let value = values[index]
                let reference = WallpaperReference(provider: .videoLibrary, sourceID: value.id)
                let slots = positions[reference]
                // Repeated IDs keep all offsets and the same first old receipt.
                sameOrder = sameOrder && slots?.count == 1 && slots?.first == index
                var available = true
                var resourceRevision: String?
                if let prior = slots?.first, rows[prior].locator.path?.utf8.elementsEqual(value.path.utf8) == true {
                    available = rows[prior].publishedAvailability.isAvailable
                    resourceRevision = rows[prior].metadata.resourceRevision
                    if !reuse { pending.append(index) }
                } else {
                    pending.append(index)
                }
                return VideoLibraryContentProjection.project(value, facts: .init(isPublishedLocally: true,
                    isAvailable: available, canPlay: available, canDelete: true, canQuickLook: true,
                    resourceRevision: resourceRevision))
            }
        }
        if pending.isEmpty {
            videoTask = nil
            refreshVideos = false
            publish(initial, provider: .videoLibrary, revision: revision, loaded: loaded,
                    availability: .reused, positions: sameOrder ? positions : nil)
            return
        }
        publish(initial, provider: .videoLibrary, revision: revision, loaded: catalog.loadedProviders.contains(.videoLibrary),
                availability: .provisional, positions: sameOrder ? positions : nil)
        videoTask = Task { [weak self, pending] in
            let all = pending.count == values.count
            let updates = await VideoLibraryLocalFiles.items(for: all ? values : pending.map { values[$0] })
            guard !Task.isCancelled, let self else { return }
            var items = all ? updates : initial
            if !all {
                for (index, item) in zip(pending, updates) { items[index] = item }
            }
            if self.publish(items, provider: .videoLibrary, revision: revision, loaded: loaded) {
                self.refreshVideos = false
            }
        }
    }

    private func replaceImages(_ values: [SILWallpaper]) {
        imageTask?.cancel()
        let rows = catalog.images
        let positions = localPositions[.staticImageLibrary] ?? [:]
        let reuse = !refreshImages && publishedRevisions[.staticImageLibrary] == revisions[.staticImageLibrary]
        let revision = nextRevision(.staticImageLibrary)
        var sameOrder = positions.count == values.count
        let inspectSubset = reuse && catalog.loadedProviders.contains(.staticImageLibrary)
        var confirmed = reuse ? [Bool?](repeating: nil, count: values.count) : []
        var pending: [Int] = []
        let initial = values.indices.map { index in
            let value = values[index]
            let reference = WallpaperReference(provider: .staticImageLibrary, sourceID: value.id)
            let slots = positions[reference]
            sameOrder = sameOrder && slots?.count == 1 && slots?.first == index
            let path = value.path
            let bytes = path.utf8
            var known: Bool?
            if let first = slots?.first, rows[first].locator.path?.utf8.elementsEqual(bytes) == true {
                known = rows[first].publishedAvailability.isAvailable
                if reuse { confirmed[index] = known }
            }
            // The provisional locator takes only URL.path, never the directory bit.
            // Leave file availability and access to the original background receipt.
            let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
            let afterRoot = bytes.dropFirst().first
            let displayPath: String
            if bytes.first == slash && afterRoot != slash && afterRoot != dot
                && bytes.last != slash && bytes.last != dot && !bytes.contains(0) {
                // A checked source whose published bytes already equal its
                // path needn't build that same native URL again on a warm echo.
                displayPath = reuse && known != nil ? path : URL(fileURLWithPath: path, isDirectory: false).path
                if inspectSubset && known == nil { pending.append(index) }
            } else {
                displayPath = URL(fileURLWithPath: path).path
                // A normalized display match preserves the prior row, never a file-check receipt.
                if known == nil, let first = slots?.first, rows[first].locator.path?.utf8.elementsEqual(displayPath.utf8) == true {
                    known = rows[first].publishedAvailability.isAvailable
                }
                if inspectSubset { pending.append(index) }
            }
            let available = known ?? true
            return StaticImageLibraryContentProjection.project(value, facts: .init(isPublishedLocally: true,
                isAvailable: available, canPlay: available, canDelete: true, canQuickLook: true), displayPath: displayPath)
        }
        let offsets = sameOrder ? positions : Dictionary(grouping: initial.indices) { initial[$0].providerReference }
        let uniqueWarmRows = inspectSubset && offsets.count == values.count
        publish(initial, provider: .staticImageLibrary, revision: revision,
                loaded: catalog.loadedProviders.contains(.staticImageLibrary), availability: .provisional, positions: offsets)
        // Keep the existing deferred final receipt; changed visible-file
        // requests must still pass the same published-revision gate.
        let useSubset = uniqueWarmRows && pending.count <= values.count / 2
        imageTask = Task { [weak self, images, confirmed, pending] in
            if useSubset && pending.isEmpty {
                guard !Task.isCancelled else { return }
                if self?.publish(initial, provider: .staticImageLibrary, revision: revision) == true { self?.refreshImages = false }
                return
            }
            let checked = await images.libraryContentItems(from: useSubset ? pending.map { values[$0] } : values,
                reusing: useSubset ? (pending.map { confirmed[$0] }, nil) : (confirmed, offsets))
            guard !Task.isCancelled, let self else { return }
            var items = useSubset ? initial : checked
            if useSubset {
                for (index, item) in zip(pending, checked) { items[index] = item }
            }
            if self.publish(items, provider: .staticImageLibrary, revision: revision) { self.refreshImages = false }
        }
    }

    private func markSteamTerminalChanges(from previous: [SteamDownloadJob], to jobs: [SteamDownloadJob]) {
        // Active updates need no file probes. Equal terminal jobs must also have
        // byte-identical IDs, since String equality merges Unicode spellings.
        let changed = previous.count != jobs.count || jobs.indices.contains { index in
            guard previous[index].isTerminal || jobs[index].isTerminal else { return false }
            return !previous[index].id.utf8.elementsEqual(jobs[index].id.utf8) || previous[index] != jobs[index]
        }
        guard changed else { return }

        func terminalIndices(_ rows: [SteamDownloadJob]) -> [Data: Int] {
            Dictionary(rows.indices.lazy.filter { rows[$0].isTerminal }.map { (Data(rows[$0].id.utf8), $0) },
                       uniquingKeysWith: { first, _ in first })
        }
        let oldTerminal = terminalIndices(previous)
        let newTerminal = terminalIndices(jobs)
        for (id, index) in newTerminal {
            if let old = oldTerminal[id], previous[old] == jobs[index] { continue }
            steamRefreshReferences.insert(WallpaperReference(provider: .steamWorkshop, sourceID: jobs[index].workshopItemId))
        }
        for (id, index) in oldTerminal where newTerminal[id] == nil {
            steamRefreshReferences.insert(WallpaperReference(provider: .steamWorkshop, sourceID: previous[index].workshopItemId))
        }
    }

    private func replaceSteam(_ records: [SteamWorkshopDownloadRecord], jobs: [SteamDownloadJob], account: String?, loaded: Bool) {
        markSteamTerminalChanges(from: latestSteamJobs, to: jobs)
        latestSteamJobs = jobs
        steamTask?.cancel()
        let previous = catalog.downloads
        let checkedPrevious = publishedRevisions[.steamWorkshop] == revisions[.steamWorkshop] ? previous : []
        let revision = nextRevision(.steamWorkshop)
        if !loaded {
            let initial = steam.initialLibraryContentItems(from: records, jobs: jobs, account: account)
            publish(initial, provider: .steamWorkshop, revision: revision, loaded: false, availability: .provisional)
            return
        }
        let previousRecords = projectedSteamRecords
        let references = steamRefreshReferences
        let refreshAll = refreshSteam
        steamTask = Task { [weak self, steam] in
            let items = await steam.libraryContentItems(from: records, jobs: jobs, account: account,
                reusing: checkedPrevious, previousRecords: previousRecords,
                refreshAvailabilityFor: references, refreshAll: refreshAll)
            guard !Task.isCancelled, let self, self.publish(items, provider: .steamWorkshop, revision: revision, loaded: loaded) else { return }
            self.projectedSteamRecords = records
            self.steamRefreshReferences.subtract(references)
            self.refreshSteam = false
        }
    }

    private func replaceOnline(_ snapshot: PixabayDownloadedContentSnapshot) {
        let revision = nextRevision(.pixabay)
        // This synchronous source owns the only Pixabay rows. A scan phase
        // can change without advancing its content revision.
        if projectedPixabayRevision == snapshot.revision {
            publishedRevisions[.pixabay] = revision
            var next = catalog
            if snapshot.status.hasSuccessfulScan { next.loadedProviders.insert(.pixabay) }
            next.sourceScanStatuses[.pixabay] = snapshot.status
            install(next, replacing: nil)
        } else {
            let items = snapshot.entries.compactMap { entry in
                PixabayLibraryContentProjection.project(download: entry,
                    facts: WallpaperContentLocalFacts(isPublishedLocally: true, isAvailable: entry.isAvailable,
                        canPlay: entry.isAvailable, canDelete: true, canQuickLook: true,
                        localURL: entry.localURL, resourceRevision: entry.thumbnailSourceKey))
            }
            publish(items, provider: .pixabay, revision: revision, loaded: snapshot.status.hasSuccessfulScan, scanStatus: snapshot.status)
        }
        projectedPixabayRevision = snapshot.revision
    }

    private func mergedDownloads(
        _ current: [WallpaperContentItem], replacing replacements: [WallpaperProvider: [WallpaperContentItem]],
        statusChanged: Bool
    ) -> [WallpaperContentItem] {
        let order: [WallpaperProvider] = [.steamWorkshop, .pixabay, .wallhaven, .pixiv]
        // An empty scan can still clear an existing partition. Share the buffer
        // only when a status change already requires publication and the entire
        // array consists of untouched providers in the final order.
        if statusChanged, replacements.values.allSatisfy(\.isEmpty) {
            var index = 0
            for provider in order where replacements[provider] == nil {
                while index < current.count, current[index].providerReference.provider == provider { index += 1 }
            }
            if index == current.count { return current }
        }
        // Keep runs, not copies of superseded cards. A provider can occupy several runs;
        // preserve their relative order and every occurrence of an ambiguous ID.
        var retained: [WallpaperProvider: [Range<Int>]] = [:]
        var start = 0
        while start < current.count {
            let provider = current[start].providerReference.provider
            var end = start + 1
            while end < current.count && current[end].providerReference.provider == provider { end += 1 }
            if replacements[provider] == nil { retained[provider, default: []].append(start..<end) }
            start = end
        }
        var result: [WallpaperContentItem] = []
        for provider in order {
            if let rows = replacements[provider] {
                if result.isEmpty { result = rows }
                else { result.append(contentsOf: rows) }
            } else if let ranges = retained[provider] {
                for range in ranges { result.append(contentsOf: current[range]) }
            }
        }
        return result
    }

    private func replaceOnlineImages(_ snapshot: OnlineImageLocalSnapshot) {
        var replacements: [WallpaperProvider: [WallpaperContentItem]] = [:]
        var next = catalog
        for source in OnlineImageSource.allCases {
            guard let status = snapshot.sourceStatuses[source] else { continue }
            let records = snapshot.recordSets[source]
            let unavailable = snapshot.unavailable.filter { $0.source == source }
            let projected = projectedOnlineImages[source]
            if projected?.records !== records || projected?.unavailable != unavailable {
                replacements[source.provider] = (records?.values ?? []).compactMap { record in
                    guard let path = onlineImages.catalogPath(for: record) else { return nil }
                    return OnlineImageContentProjection.local(record, path: path, available: !unavailable.contains(record.id))
                }
                projectedOnlineImages[source] = (records, unavailable)
            }
            publishedRevisions[source.provider] = nextRevision(source.provider)
            if status.hasSuccessfulScan { next.loadedProviders.insert(source.provider) }
            next.sourceScanStatuses[source.provider] = status
        }
        install(next, replacing: replacements.isEmpty ? nil : replacements)
    }

    private enum Availability { case provisional, reused, checked }

    @discardableResult private func publish(_ items: [WallpaperContentItem], provider: WallpaperProvider, revision: UInt64,
                                          loaded: Bool = true, scanStatus: WallpaperSourceScanStatus? = nil, availability: Availability = .checked,
                                          positions: Positions? = nil) -> Bool {
        guard revisions[provider] == revision else { return false }
        if availability != .provisional { publishedRevisions[provider] = revision }
        if availability != .checked, provider == .videoLibrary || provider == .staticImageLibrary {
            localPositions[provider] = positions ?? Dictionary(grouping: items.indices) { items[$0].providerReference }
        }
        var next = catalog
        var replacements: [WallpaperProvider: [WallpaperContentItem]]?
        switch provider {
        case .videoLibrary: next.videos = items
        case .staticImageLibrary: next.images = items
        case .steamWorkshop, .pixabay, .wallhaven, .pixiv:
            replacements = [provider: items]
        }
        if loaded { next.loadedProviders.insert(provider) }
        if let scanStatus { next.sourceScanStatuses[provider] = scanStatus }
        install(next, replacing: replacements)
        return true
    }

    private func install(_ value: WallpaperLibraryCatalog,
                         replacing replacements: [WallpaperProvider: [WallpaperContentItem]]?) {
        var next = value
        let statusChanged = next.loadedProviders != catalog.loadedProviders || next.sourceScanStatuses != catalog.sourceScanStatuses
        if let replacements {
            next.downloads = mergedDownloads(next.downloads, replacing: replacements, statusChanged: statusChanged)
        }
        if statusChanged || next.videos != catalog.videos || next.images != catalog.images || next.downloads != catalog.downloads {
            next.revision &+= 1
            catalog = next
        }
    }
}
