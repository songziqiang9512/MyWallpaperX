import Foundation

#if os(Linux)
extension String {
    nonisolated init(localized: String) { self = localized }
    nonisolated init(localized: String, defaultValue: String, comment: String) { self = defaultValue }
}
#endif

// Only the image decoder and drawing are inert in this executable.
final class NSImage {}
struct WallpaperPlaylistArtwork { let image: NSImage?; let isCustom: Bool }

final class ArtworkProbe {
    private var facts: [WallpaperReference: WallpaperContentItem] = [:]
    private(set) var requests: [WallpaperReference] = []
    private(set) var cancelled: [WallpaperReference] = []
    private(set) var resolutions: [[WallpaperReference]] = []
    private(set) var completions: [WallpaperReference: (NSImage?) -> Void] = [:]
    private var entries: [WallpaperPlaylistDirectoryEntry] = []
    let ids = (0..<32).map { _ in UUID() }
    var cancelCallback: ((WallpaperReference) -> Void)?
    lazy var artwork = WallpaperLibraryArtworkProvider { [unowned self] item, complete in
        let key = item.providerReference
        requests.append(key)
        completions[key] = complete
        return { [weak self] in
            self?.cancelled.append(key)
            self?.cancelCallback?(key)
        }
    }

    func row(_ n: Int) -> WallpaperContentItem {
        let reference = WallpaperReference(provider: .videoLibrary, sourceID: String(n))
        return .init(reference: reference, providerReference: reference, locator: .init(path: "/isolated/\(n)", mediaKind: .video),
                     title: "Display \(n)", kind: .video, publishedAvailability: .available, capabilities: [.play],
                     metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
    }

    func attach() {
        for (index, id) in ids.enumerated() {
            let item = row(index)
            entries.append(.init(id: id, name: item.title, count: 1, coverReference: item.reference))
            facts[item.reference] = item
        }
        // Covers each have their own request/retirement. Only observer
        // callbacks and placeholding pixels are controlled by this fixture.
        artwork.update(entries: entries) { [unowned self] ordered in
            resolutions.append(ordered)
            return ordered.compactMap { facts[$0] }
        }
    }

    func resetAuthority(evidence: NSImage?) {
        artwork.update(entries: entries, resetEpoch: UUID(), customCovers: [ids[28]: ids[31]]) { [unowned self] ordered in
            resolutions.append(ordered)
            return ordered.compactMap { facts[$0] }
        }
        let expectedAsset = ids[31]
        artwork.loadCustomCover = { asset, complete in
            precondition(asset == expectedAsset)
            complete(evidence)
            return {}
        }
    }

    func set(_ n: Int?) { artwork.updateCurrentList(first: n.map(row)) }
    func directory(_ n: Int?) { artwork.updateCurrentDirectory(firstPlaylistID: n.map { ids[$0] }) }
    func active(_ value: Bool) { artwork.setDirectoryTintDemanded(value) }
    var identity: String? { artwork.currentListTintSource.request?.identity.itemID }
    func directoryKey(_ n: Int) -> String { "playlist-cover:" + ids[n].uuidString }
    func key(_ n: Int) -> WallpaperReference { row(n).reference }
}

@main enum WallpaperArtworkTintBoundaryChecks {
    static func main() {
        var checks: [String: Bool] = [:]
        let list = ArtworkProbe(), regularDemand = UUID()
        list.attach()
        list.artwork.setDemand(sourceToken: regularDemand, playlistIDs: Set(list.ids.prefix(24)))
        let prior = list.resolutions.count, started = list.requests.count
        var tintPublications = 0
        let released = list.artwork.currentListTintSource.observe { tintPublications += 1 }
        list.set(24)
        list.set(24)                       // same first item or echoed scroll
        list.set(25)
        list.set(nil)                      // empty result
        checks["contentTapSkipsCoverSearchButKeepsOriginalTint"] =
            list.resolutions.count == prior && list.requests.count == started && list.cancelled.isEmpty
            && tintPublications == 3 && list.identity == nil
        checks["sidebarRequestsRemainStableAcrossThreeTintUpdates"] =
            started == 24 && list.requests.count == started
        released()

        list.directory(29)
        checks["dormantDirectoryRegistersTintWithoutAcquiringCover"] =
            list.identity == list.directoryKey(29) && list.requests.count == started
        let dormant = list.resolutions.count
        list.directory(30)
        list.set(42)
        checks["hiddenDirectoryDoesNotForceFullResolution"] =
            list.resolutions.count == dormant && list.identity == list.key(42).storageKey
        list.directory(29)
        list.active(true)
        checks["activeDirectoryStartsOneOriginalRequest"] = list.requests.count == started + 1 && list.requests.last == list.key(29)
        list.cancelCallback = { key in
            if key == list.key(29) { list.set(44) }
        }
        let alive = list.artwork.currentListTintSource.request?.revision
        let beforeDeparture = list.resolutions.count
        list.set(43)                       // cancel a directory-only cover; callback switches again
        checks["syncCoverCancellationCannotPublishOlderTint"] = list.identity == list.key(44).storageKey
        checks["reentryDoesNotRestartRemainingSidebarRequests"] =
            list.resolutions.count == beforeDeparture + 1 && list.requests.count == started + 1
        checks["directoryReleaseRetiresOnlyItsOriginalLease"] =
            list.cancelled == [list.key(29)] && list.artwork.currentListTintSource.request?.revision != alive
        let beforeLate = list.artwork.currentListTintSource.request?.revision
        list.completions[list.key(29)]?(NSImage())
        checks["lateRetiredCoverCannotChangeNewWallpaperTint"] = list.artwork.currentListTintSource.request?.revision == beforeLate


        let repeated = ArtworkProbe()
        repeated.attach()
        repeated.active(true)
        repeated.directory(28)
        var notified = [String?]()
        let detachRepeated = repeated.artwork.currentListTintSource.observe { notified.append(repeated.identity) }
        repeated.cancelCallback = { key in if key == repeated.key(28) { repeated.set(20) } }
        repeated.set(20)
        checks["sameNestedTintKeepsOneOuterPublication"] =
            notified == [repeated.key(20).storageKey] && repeated.cancelled == [repeated.key(28)]
        detachRepeated()
        repeated.cancelCallback = nil

        let reset = ArtworkProbe()
        reset.attach()
        reset.active(true)
        reset.directory(28)
        var resetNotifications = [String?]()
        let detachReset = reset.artwork.currentListTintSource.observe { resetNotifications.append(reset.identity) }
        reset.cancelCallback = { key in if key == reset.key(28) { reset.resetAuthority(evidence: nil) } }
        reset.set(21)
        checks["resetDuringRetirementDoesNotSuppressUnchangedPendingTint"] =
            resetNotifications == [reset.directoryKey(28), reset.key(21).storageKey]
            && reset.identity == reset.key(21).storageKey && reset.cancelled == [reset.key(28)]
        detachReset()
        reset.cancelCallback = nil

        let newSelection = ArtworkProbe()
        newSelection.attach()
        newSelection.active(true)
        newSelection.directory(28)
        var updatedColors = [String?]()
        let detachReplacement = newSelection.artwork.currentListTintSource.observe { updatedColors.append(newSelection.identity) }
        newSelection.cancelCallback = { key in
            if key == newSelection.key(28) {
                newSelection.active(false)
                newSelection.set(22)
            }
        }
        newSelection.set(21)
        checks["visibilityFlipAndNewTintObserveOnlyTheLatestTarget"] =
            updatedColors == [newSelection.key(22).storageKey] && newSelection.cancelled == [newSelection.key(28)]
        detachReplacement()
        newSelection.cancelCallback = nil

        let visibility = ArtworkProbe()
        visibility.attach()
        visibility.artwork.setDemand(sourceToken: regularDemand, playlistIDs: [visibility.ids[0]])
        visibility.active(true)
        visibility.directory(28)
        var visibilityEvents = 0
        let detachVisibility = visibility.artwork.currentListTintSource.observe {
            if visibility.identity == visibility.directoryKey(29) {
                visibilityEvents += 1
                visibility.active(false)
            }
        }
        let visibilityStart = visibility.resolutions.count
        visibility.directory(29)
        checks["directoryObserverHidingReconcilesExactlyOnce"] =
            visibilityEvents == 1 && visibility.resolutions.count == visibilityStart + 1
            && visibility.cancelled == [visibility.key(28)] && visibility.requests.count == 2
        detachVisibility()

        let overlapping = ArtworkProbe()
        overlapping.attach()
        overlapping.artwork.setDemand(sourceToken: regularDemand, playlistIDs: [overlapping.ids[28]])
        overlapping.active(true)
        overlapping.directory(28)
        let originalLoaded = NSImage()
        overlapping.completions[overlapping.key(28)]?(originalLoaded)
        let activeObserver = overlapping.artwork.currentListTintSource.observe {
            if overlapping.identity == overlapping.directoryKey(29) {
                overlapping.active(false)
            }
        }
        overlapping.directory(29)
        checks["observerHidingDoesNotRetireAnIndependentlyVisibleOldCover"] =
            overlapping.cancelled.isEmpty && overlapping.requests == [overlapping.key(28)]
        activeObserver()
        overlapping.artwork.setDemand(sourceToken: regularDemand, playlistIDs: [])
        checks["independentlyVisibleOldCoverRetiresOnlyWithLastConsumer"] =
            overlapping.cancelled == [overlapping.key(28)]

        let replacement = ArtworkProbe()
        replacement.attach()
        replacement.artwork.setDemand(sourceToken: regularDemand, playlistIDs: [replacement.ids[0]])
        replacement.active(true)
        replacement.directory(28)
        var didResetNew = false
        let newOwner = replacement.artwork.currentListTintSource.observe {
            if replacement.identity == replacement.directoryKey(29), !didResetNew {
                didResetNew = true
                replacement.resetAuthority(evidence: nil)
            }
        }
        replacement.directory(29)
        checks["newDirectoryCoverStillAcquiresAfterReentrantAuthorityChange"] =
            replacement.identity == replacement.directoryKey(29)
            && replacement.cancelled.contains(replacement.key(28))
            && replacement.requests.filter { $0 == replacement.key(29) }.count == 1
        newOwner()
        let pending = ArtworkProbe()
        pending.attach()
        pending.active(true)
        var clearedDuringResolve = false
        pending.artwork.update(entries: [.init(id: pending.ids[28], name: "Deferred", count: 1, coverReference: pending.key(28))]) { refs in
            guard !refs.isEmpty else { return [] }
            if !clearedDuringResolve {
                clearedDuringResolve = true
                pending.directory(nil)
            }
            return [pending.row(28)]
        }
        pending.directory(28)
        checks["noExistingCoverStillRevokesInFlightResolveBeforeItStartsOldLease"] =
            clearedDuringResolve && pending.identity == nil && pending.requests.isEmpty
        let native = ArtworkProbe()
        native.attach()
        native.artwork.setDemand(sourceToken: regularDemand, playlistIDs: [native.ids[0]])
        native.active(true)
        native.directory(28)
        var callbacks = 0
        let stop = native.artwork.currentListTintSource.observe {
            if native.identity == native.directoryKey(29) {
                callbacks += 1
                native.set(27)
            }
        }
        native.directory(29)
        checks["observerReplacementRetiresOldDirectoryWithoutLoadingDepartedTarget"] =
            callbacks == 1 && native.identity == native.key(27).storageKey
            && native.cancelled == [native.key(28)] && !native.requests.contains(native.key(29))
        checks["directoryObserverDoesNotRetireItsOtherVisibleCover"] = native.requests.contains(native.key(0))
            && !native.cancelled.contains(native.key(0))
        stop()
        native.cancelCallback = nil
        native.directory(30)
        native.active(false)
        native.completions[native.key(30)]?(NSImage())
        var loaded: NSImage?
        native.artwork.currentListTintSource.request?.load { loaded = $0 }()
        checks["hidingNativeTintStillRetiresSourceAndSharesNoLatePixels"] =
            native.cancelled.last == native.key(30) && loaded == nil && native.identity == native.directoryKey(30)

        list.cancelCallback = nil
        checks["doubleHiddenActivityDoesNotChangeTintRequest"] = {
            let revision = native.artwork.currentListTintSource.request?.revision
            native.active(false)
            return native.artwork.currentListTintSource.request?.revision == revision
        }()
        let custom = ArtworkProbe()
        custom.attach()
        let representation = NSImage()
        custom.resetAuthority(evidence: representation)
        custom.active(true)
        custom.directory(28)
        let customLease = custom.artwork.currentListTintSource.request
        customLease?.load { loaded = $0 }()
        checks["customDirectoryImageRetainsLiveLeaseIdentity"] = custom.requests.isEmpty && loaded === representation
        custom.directory(nil)
        checks["nativeBackgroundRemainsClearOnDirectoryDeparture"] = custom.identity == nil

        do {
            let data = try JSONEncoder().encode(checks)
            print(String(decoding: data, as: UTF8.self))
        } catch { preconditionFailure("\(error)") }
    }
}
