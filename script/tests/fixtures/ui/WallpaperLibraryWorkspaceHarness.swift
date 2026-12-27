import Combine
import Foundation
import QuartzCore

// STARTUP_OUTCOME
// IMPORT_GATE

// The copied production Task increments this only on exit. Waiting on the
// receipt proves a duplicate callback actually ran before asserting no write.
@MainActor enum WorkspaceBackingProbe { static var completed = 0 }
nonisolated enum WorkspaceIdentityQueryProbe { nonisolated(unsafe) static var catalogInitializations = 0 }

// Screen-saver policy is a boundary leaf; only callback timing is recorded here.
@MainActor final class ScreenSaverCoordinator {
    static let shared = ScreenSaverCoordinator()
    private(set) var desktopCommits: [WallpaperReference] = []
    func onDesktopCommitted(_ reference: WallpaperReference) { desktopCommits.append(reference) }
}

// Source owners and the final prepared/visible boundary are controlled leaves.
// The real App binding, SQLite, query, sessions and pure transaction/sequence
// run here. Native provider dispatch and renderer handoff have their own gates.
@MainActor final class VideoLibraryIndex {}
@MainActor final class WallpaperManager {
    let videoLibrary = VideoLibraryIndex()
    var libraryPlaybackSequence = WallpaperPlaybackSequence()
    var playbackSwitch = PlaybackSwitchTransaction()
    var playbackIntentEpoch: UInt64 { playbackSwitch.epoch }
    func isLocalSourceFileInUse(_ path: String) -> Bool { false }
    var libraryPlaybackSnapshotProvider: ((WallpaperReference?, WallpaperPlaybackSequence.Source, WallpaperPlaybackCause) -> WallpaperPlaybackSequence.Snapshot?)?
    var libraryPlaybackDispatcher: ((WallpaperPlaybackSequence.Pending) -> Bool)?
    var libraryPlaybackCommitted: ((WallpaperPlaybackSequence.Commit) -> Void)?
    var libraryPlaybackPendingChanged: (() -> Void)?
    var libraryPlaybackStopped: (() -> Void)?
    var libraryPlaybackFailed: ((WallpaperPlaybackSequence.Pending) -> Void)?
    var libraryPlaybackResetRequested: (() -> Void)?
    var libraryBackingPublished: ((WallpaperContentBackingPublication) -> Void)?
    var sourceUpdates: [WallpaperPlaybackSequence.SourceUpdateReason] = []
    var sourceSnapshots: [(WallpaperPlaybackSequence.Snapshot, PlaybackSwitchTicket?)] = []
    var onSourceUpdated: (() -> Void)?
    struct Settings {
        enum Unit { case seconds; var secondsValue: Int { 1 } }
        var autoSwitchEnabled = true, randomInterval = 1
        var timeUnit = Unit.seconds
    }
    var settings = Settings()
    var mode = WallpaperPlaybackSequence.Mode.sequential
    var libraryRotationDeadline = WallpaperRotationDeadline()
    var autoSwitchTimerArm: (deadline: TimeInterval, generation: UInt64, mode: WallpaperPlaybackSequence.Mode)?
    var autoSwitchTimer: WorkspaceRotationTimer? {
        didSet { if autoSwitchTimer == nil { autoSwitchTimerArm = nil } }
    }
    func playbackMode() -> WallpaperPlaybackSequence.Mode { mode }
    func isSwitchingPlaybackMode() -> Bool { mode != .loop }
    // ACTUAL_SOURCE_ROTATION
    @discardableResult
    func requestLibraryPlayback(reference: WallpaperReference, from snapshot: WallpaperPlaybackSequence.Snapshot,
                                cause: WallpaperPlaybackCause) -> PlaybackSwitchTicket? {
        guard let proposal = libraryPlaybackSequence.proposeSelection(reference, from: snapshot, cause: cause),
              let runtime = proposal.entry.runtime else { return nil }
        return dispatchLibraryPlayback(proposal, runtime: runtime)
    }
    private func dispatchLibraryPlayback(_ proposal: WallpaperPlaybackSequence.Proposal,
                                        runtime: WallpaperRuntimeKind? = nil) -> PlaybackSwitchTicket? {
        guard let runtime = runtime ?? proposal.entry.runtime else { return nil }
        let ticket = playbackSwitch.begin(runtime).0
        guard libraryPlaybackSequence.stage(proposal, ticket: ticket), let pending = libraryPlaybackSequence.pending,
              libraryPlaybackDispatcher?(pending) == true else { return nil }
        return ticket
    }
    func updateLibraryPlaybackSource(_ snapshot: WallpaperPlaybackSequence.Snapshot, reason: WallpaperPlaybackSequence.SourceUpdateReason,
                                     targetTicket: PlaybackSwitchTicket? = nil) {
        sourceUpdates.append(reason)
        sourceSnapshots.append((snapshot, targetTicket))
        libraryPlaybackSequence.updateSource(snapshot, reason: reason, targetTicket: targetTicket)
        onSourceUpdated?()
    }
    func presentPreparedTarget() {
        guard let pending = libraryPlaybackSequence.pending else { return }
        let execution = UUID()
        var effects = playbackSwitch.prepared(pending.ticket, executionID: execution)
        // The real transaction/sequence run; only native output/exit ACKs are
        // immediate leaves. This permits source-bound timer successors too.
        while !effects.isEmpty {
            switch effects.removeFirst() {
            case .output(let operation): effects += playbackSwitch.activityCompleted(operation, succeeded: true)
            case .activate(let selection): effects += playbackSwitch.visible(selection.ticket, executionID: selection.executionID!)
            case .cancel(let barrier, _): effects += playbackSwitch.cancelled(barrier)
            case .retire(let barrier, _), .handoff(let barrier, _, _): effects += playbackSwitch.retired(barrier)
            case .commit(let selection, let recovery):
                if let commit = libraryPlaybackSequence.commit(selection.ticket, recovery: recovery) {
                    libraryRotationDeadline.commitSuccess(now: WorkspaceRotationClock.now, interval: libraryRotationInterval,
                        eligible: libraryRotationEligible)
                    libraryPlaybackCommitted?(commit)
                    refreshAutoSwitchTimerIfNeeded()
                }
            default: break
            }
        }
    }
}
@MainActor final class SILService {}
@MainActor final class SteamWorkshopService {
    var immediate: WallpaperContentItem?
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    func libraryContentItemForExplicitPlayback(id: String) -> WallpaperContentItem? {
        immediate.flatMap { $0.providerReference.sourceID == id ? $0 : nil }
    }
}
@MainActor final class PixabayService {
    var immediate: WallpaperContentItem?
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    func libraryContentItemForExplicitPlayback(id: Int) -> WallpaperContentItem? {
        immediate.flatMap { $0.providerReference.sourceID == String(id) ? $0 : nil }
    }
}
@MainActor final class WallpaperLibraryCatalogController {
    @Published private(set) var catalog = WallpaperLibraryCatalog()
    init(videoLibrary: VideoLibraryIndex, images: SILService, steam: SteamWorkshopService, pixabay: PixabayService) {}
    func publish(_ value: WallpaperLibraryCatalog) { catalog = value }
    func downloadHideRevisions(for references: Set<WallpaperReference>, canonical: [WallpaperReference: WallpaperReference]) -> [WallpaperReference: Int64] { [:] }
    func restoreDownload(_ reference: WallpaperReference, expectedRevision: Int64?, canonical: [WallpaperReference: WallpaperReference]) {}
}
@MainActor enum WallpaperLibraryPlaybackRouting {
    static var dispatched: [(WallpaperPlaybackSequence.Pending, WallpaperContentItem)] = []
    static func dispatch(_ pending: WallpaperPlaybackSequence.Pending, content: WallpaperContentItem,
                         manager: WallpaperManager, workshop: SteamWorkshopService,
                         pixabay: PixabayService, images: SILService, relationships: UserCollectionsSnapshot? = nil) -> Bool {
        dispatched.append((pending, content))
        return true
    }
}

@MainActor final class PlaybackCommandMultiplexer {
    static let shared = PlaybackCommandMultiplexer()
    var isPlaybackPaused = false
    var pauseSnapshots: AnyPublisher<WorkspacePause, Never> { Just(WorkspacePause(isUserPaused: false)).eraseToAnyPublisher() }
}
struct WorkspacePause { let isUserPaused: Bool }
@MainActor final class WallpaperLibraryPlaybackRestoration {
    enum ProjectedSource { case page(WallpaperLibraryPage, WallpaperLibraryQueryState), global }
    init(manager: WallpaperManager, defaults: UserDefaults,
         snapshotProvider: @escaping (ProjectedSource) throws -> WallpaperPlaybackSequence.Snapshot?,
         contentResolver: @escaping (WallpaperReference) throws -> WallpaperContentItem?,
         pageProviders: @escaping (WallpaperLibraryPage, WallpaperLibraryQueryState) throws -> Set<WallpaperProvider>,
         prepareProviders: @escaping (Set<WallpaperProvider>) -> Void,
         report: @escaping (Error) -> Void) {}
    func onUserPauseChanged(_ value: Bool) {}
    func onCommitted(_ value: WallpaperPlaybackSequence.Commit) {}
    func onStopped() {}
    func onFailed(_ value: WallpaperPlaybackSequence.Pending) {}
    func reset() {}
    func updateInitialReadiness(loadedProviders: Set<WallpaperProvider>, existingPlaylists: [WallpaperPlaylist], resetEpoch: UUID,
                                relationshipsReady: Bool, catalogRevision: UInt64) {}
}

@main struct WallpaperLibraryWorkspaceHarness {
    @MainActor static func main() async throws {
        let database = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = UserCollectionsStore(url: database)
        let initial = try await store.snapshot()
        let suite = "mwx.workspace." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = WallpaperManager(), images = SILService(), steam = SteamWorkshopService(), pixabay = PixabayService()
        let workspace = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: initial),
            manager: manager, images: images, steam: steam, pixabay: pixabay, defaults: defaults)
        var checks: [String: Bool] = [:]
        OnlineImageLibrary.shared.preparedSources = []
        workspace.prepareSources(for: .videos, query: .init())
        checks["local-page-does-not-eagerly-read-online-indices"] = OnlineImageLibrary.shared.preparedSources.isEmpty
        workspace.prepareSources(for: .wallhaven, query: .init())
        checks["online-page-prepares-only-its-local-source-index"] = OnlineImageLibrary.shared.preparedSources == [.wallhaven]
        workspace.prepareSources([.pixiv])
        checks["cover-source-demand-can-prepare-an-unopened-provider"] = OnlineImageLibrary.shared.preparedSources == [.wallhaven, .pixiv]

        let online = OnlineImageLibrary.shared
        online.snapshot.sourceStatuses[.wallhaven] = .init(phase: .failed(message: "fixture"), hasSuccessfulScan: false)
        online.preparedSources = []
        workspace.prepareSources(for: .pixiv, query: .init())
        checks["one-scanned-source-does-not-suppress-demand-for-the-missing-source"] = online.preparedSources == [.pixiv]
        online.snapshot.sourceStatuses[.pixiv] = .initial
        online.preparedSources = []
        workspace.prepareSources(for: .wallhaven, query: .init(providers: [.pixiv]))
        checks["two-known-source-statuses-do-not-reopen-an-explicit-gallery"] = online.preparedSources.isEmpty
        online.snapshot.sourceStatuses = [.wallhaven: .initial]
        workspace.prepareSources(for: .pixiv, query: .init(providers: [.wallhaven]))
        checks["unopened-explicit-gallery-does-not-adopt-library-provider-facet"] = online.preparedSources == [.pixiv]
        online.snapshot.sourceStatuses = [:]

        let list = WallpaperPlaylist(name: "Source readiness", sidebarRank: 0)
        let local = WallpaperReference(provider: .videoLibrary, sourceID: "prep-first")
        let moved = WallpaperReference(provider: .videoLibrary, sourceID: "prep-cyclic")
        let pixivSource = WallpaperReference(provider: .pixiv, sourceID: "prep-last:p0")
        func readiness(aliases: [WallpaperReferenceAlias] = []) -> UserCollectionsSnapshot {
            .init(revision: 1, resetEpoch: initial.resetEpoch, playlists: [list], members: [
                .init(playlistID: list.id, reference: local, position: 0, addedAt: .distantPast),
                .init(playlistID: list.id, reference: moved, position: 1, addedAt: .distantPast),
                .init(playlistID: list.id, reference: pixivSource, position: 2, addedAt: .distantPast)
            ], favorites: [], recent: [], aliases: aliases, locators: [])
        }
        checks["readiness-finds-a-late-selected-source-before-visibility-filters"] = try WallpaperLibraryQuery.requiredProviders(
            page: .playlist(list.id), state: .init(search: "not visible", providers: [.pixiv], kinds: [.scene]), relationships: readiness()) == [.pixiv]
        let cycle = readiness(aliases: [.init(alias: local, canonical: moved, proof: .explicitUserRelocation),
                                        .init(alias: moved, canonical: local, proof: .explicitUserRelocation)])
        do {
            _ = try WallpaperLibraryQuery.requiredProviders(page: .playlist(list.id), state: .init(providers: [.pixiv]), relationships: cycle)
            checks["filtered-out-alias-cycle-still-rejects-readiness"] = false
        } catch let error as UserCollectionsError {
            checks["filtered-out-alias-cycle-still-rejects-readiness"] = error == .corruptData("alias cycle")
        }

        let video = WallpaperReference(provider: .videoLibrary, sourceID: "local-v")
        let image = WallpaperReference(provider: .staticImageLibrary, sourceID: "local-i")
        let download = WallpaperReference(provider: .steamWorkshop, sourceID: "web:remote")
        let pixabayReference = WallpaperReference(provider: .pixabay, sourceID: "9")
        func content(_ ref: WallpaperReference, _ title: String, _ kind: WallpaperMediaKind,
                     createdAt: Date? = nil, revision: String = "v1") -> WallpaperContentItem {
            WallpaperContentItem(reference: ref, providerReference: ref,
                locator: .init(path: "/controlled/\(ref.sourceID)", titleHint: title, mediaKind: kind), title: title,
                kind: kind, publishedAvailability: .available, capabilities: [.inspect, .play, .organize],
                metadata: .init(createdAt: createdAt, resourceRevision: revision), acquisition: .idle, update: .idle, aliases: [])
        }
        let values = [content(video, "Alpha", .video), content(image, "Alpha image", .image),
                      content(download, "Beta", .web), content(pixabayReference, "Alpha online", .video)]
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(3)) }
            return condition()
        }
        var catalog = WallpaperLibraryCatalog(videos: [values[0]], images: [values[1]], downloads: Array(values.suffix(2)), revision: 1)
        workspace.catalog.publish(catalog)
        checks["app-composes-one-injected-store-and-one-page-model"] = workspace.presentation.collections === workspace.collections
            && workspace.collections?.snapshot.resetEpoch == initial.resetEpoch
        let beforeUnknownGlobal = WallpaperLibraryQuery.fullResolverInitializations
        checks["initial-unknown-providers-never-create-a-global-fallback"] = manager.libraryPlaybackSnapshotProvider?(video, .global, .manualNavigation) == nil
        FileHandle.standardError.write(Data("CATALOG PREPARATIONS global-not-ready 0 \(WallpaperLibraryQuery.fullResolverInitializations - beforeUnknownGlobal)\n".utf8))
        catalog.loadedProviders = Set(WallpaperProvider.allCases)
        workspace.catalog.publish(catalog)
        checks["app-publishes-source-values-before-explicit-play"] = await wait { workspace.presentation.queryResult.items.map(\.reference) == [video] }
        checks["background-catalog-and-page-navigation-do-not-start-wallpapers"] = WallpaperLibraryPlaybackRouting.dispatched.isEmpty && manager.libraryPlaybackSequence.committed == nil
        let resolver = try WallpaperLibraryQuery.Resolver(catalog: catalog, relationships: workspace.relationships)
        let prepared = try workspace.playbackEntries(for: [video, video][...], resolver: resolver)
        checks["render-entries-retain-positions-before-snapshot-validation"] = prepared.count == 2
            && prepared.allSatisfy { $0 == .init(reference: video, runtime: .video, isPlayable: true, resourceRevision: "v1") }
        let currentReceipt = (catalogRevision: catalog.revision, relationshipsRevision: workspace.relationships.revision,
            resetEpoch: workspace.relationships.resetEpoch, entries: prepared)
        let reused = try workspace.capturePlaybackSnapshot(for: video, resolvedProjection: currentReceipt)
        checks["same-owner-render-receipt-keeps-snapshot-constructor-semantics"] = reused.entries.map(\.reference) == [video]
            && reused.entries.first?.isPlayable == true && reused.source == .page(.videos)
        let invalidDuplicate = WallpaperPlaybackSequence.Entry(reference: video, runtime: nil, isPlayable: true)
        do {
            _ = try workspace.capturePlaybackSnapshot(for: video, resolvedProjection: (catalog.revision,
                workspace.relationships.revision, workspace.relationships.resetEpoch, prepared + [invalidDuplicate]))
            checks["later-duplicate-still-requires-a-valid-runtime"] = false
        } catch WallpaperPlaybackSequence.Failure.invalidSnapshot {
            checks["later-duplicate-still-requires-a-valid-runtime"] = true
        }
        let wrongReference = WallpaperReference(provider: .videoLibrary, sourceID: "stale-render-only")
        let staleEntries = [WallpaperPlaybackSequence.Entry(reference: wrongReference, runtime: .video, isPlayable: true)]
        let changedRevision = try workspace.capturePlaybackSnapshot(for: video,
            resolvedProjection: (catalog.revision, workspace.relationships.revision + 1, workspace.relationships.resetEpoch, staleEntries))
        let changedEpoch = try workspace.capturePlaybackSnapshot(for: video,
            resolvedProjection: (catalog.revision, workspace.relationships.revision, UUID(), staleEntries))
        checks["stale-render-revision-or-reset-epoch-requeries-current-source"] = changedRevision.entries.map(\.reference) == [video]
            && changedEpoch.entries.map(\.reference) == [video]
        let localChoice = WallpaperOrganizationItem(reference: video,
            locator: .init(mediaKind: .video), isPublishedLocally: true, isAvailable: true)
        let readyChoice = WallpaperOrganizationItem(reference: .init(provider: .wallhaven, sourceID: "ready"),
            locator: .init(mediaKind: .image), isPublishedLocally: true, isAvailable: true)
        let lateChoice = WallpaperOrganizationItem(reference: pixivSource,
            locator: .init(mediaKind: .image), isPublishedLocally: true, isAvailable: true)
        let readinessID = try await workspace.collections!.createPlaylist(name: "Gallery readiness",
            members: [localChoice, readyChoice, lateChoice])
        online.snapshot.sourceStatuses = [.wallhaven: .initial]
        online.preparedSources = []
        let unrelated = WallpaperLibraryQueryState(search: "No visible results", kinds: [.scene])
        workspace.prepareSources(for: .playlist(readinessID), query: unrelated)
        checks["direct-playlist-only-prepares-its-missing-image-source"] = online.preparedSources == [.pixiv]
        online.preparedSources = []
        workspace.prepareSources(for: .playlist(readinessID), query: .init(providers: [.wallhaven, .videoLibrary]))
        checks["explicit-facet-excludes-an-unopened-image-from-automatic-list-preparation"] = online.preparedSources.isEmpty
        online.snapshot.sourceStatuses = [:]

        let id = try await workspace.collections!.createPlaylist(name: "Mixed", members: values.map(\.organizationItem))
        _ = workspace.presentation.switchPage(.playlists)
        _ = await wait { workspace.presentation.directoryEntries.contains { $0.id == id } }
        _ = workspace.presentation.switchPage(.playlist(id))
        _ = workspace.presentation.setQueryState(.init(search: "Alpha", sort: .sourceOrder, preferredColumns: 6, scrollAnchor: image, scrollOffset: -19.5, scrollAtTop: false))
        workspace.play(image)
        let pending = manager.libraryPlaybackSequence.pending!
        checks["explicit-page-play-captures-only-the-displayed-mixed-filter-result"] = pending.proposal.snapshot.entries.map(\.reference) == [video, image, pixabayReference]
            && pending.proposal.snapshot.source == .page(.playlist(id)) && pending.ticket.runtime == .systemStill
        checks["playback-query-does-not-copy-view-only-density-or-scroll"] = pending.proposal.snapshot.sourceQuery?.search == "Alpha"
            && pending.proposal.snapshot.sourceQuery?.preferredColumns == 5 && pending.proposal.snapshot.sourceQuery?.scrollAnchor == nil
            && pending.proposal.snapshot.sourceQuery?.scrollOffset == nil && pending.proposal.snapshot.sourceQuery?.scrollAtTop == nil
        checks["preparing-a-target-does-not-write-recent"] = workspace.relationships.recent.isEmpty
            && ScreenSaverCoordinator.shared.desktopCommits.isEmpty
        manager.presentPreparedTarget()
        _ = await workspace.flush()
        checks["one-actual-commit-callback-records-the-original-ticket-sequence"] = workspace.relationships.recent.map(\.reference) == [image]
            && workspace.relationships.recent.first?.commitSequence != nil && manager.libraryPlaybackSequence.committed?.ticket == pending.ticket
            && ScreenSaverCoordinator.shared.desktopCommits == [image]
        _ = workspace.presentation.switchPage(.videos)
        _ = workspace.presentation.setQueryState(.init(search: "unrelated"))
        checks["browsing-another-page-keeps-the-accepted-source-and-query"] = manager.libraryPlaybackSequence.committed?.snapshot.source == .page(.playlist(id))
            && manager.libraryPlaybackSequence.committed?.snapshot.sourceQuery?.search == "Alpha"
        var sequenceReceipts = 0
        let sequenceUpdates = workspace.playbackChanges.sink { sequenceReceipts += 1 }
        workspace.didEditMembers(of: .favorites)
        let unrelatedDidNotPublish = sequenceReceipts == 0
        workspace.didEditMembers(of: .playlist(id))
        sequenceUpdates.cancel()
        checks["active-sequence-list-edits-publish-once-and-ignore-another-list"] = unrelatedDidNotPublish && sequenceReceipts == 1
        checks["explicit-membership-refresh-uses-the-original-source-filter"] = manager.libraryPlaybackSequence.committed?.snapshot.entries.map(\.reference) == [video, image, pixabayReference]
        let recentBefore = workspace.relationships.recent
        let screenSaverBefore = ScreenSaverCoordinator.shared.desktopCommits
        let recovery = manager.libraryPlaybackSequence.commit(pending.ticket, recovery: true)
        if let recovery { manager.libraryPlaybackCommitted?(recovery) }
        _ = await workspace.flush()
        checks["internal-recovery-does-not-invent-another-recent-use"] = workspace.relationships.recent == recentBefore
            && recovery?.isRecovery == true && ScreenSaverCoordinator.shared.desktopCommits == screenSaverBefore
        let restoredTicket = manager.requestLibraryPlayback(reference: image, from: manager.libraryPlaybackSequence.committed!.snapshot, cause: .restore)
        manager.presentPreparedTarget()
        _ = await workspace.flush()
        checks["restoring-a-selection-does-not-record-recent-or-notify-screen-saver-following-again"] = restoredTicket != nil
            && manager.libraryPlaybackSequence.committed?.ticket == restoredTicket && workspace.relationships.recent == recentBefore
            && ScreenSaverCoordinator.shared.desktopCommits == screenSaverBefore
        let global = manager.libraryPlaybackSnapshotProvider?(video, .global, .manualNavigation)
        checks["explicit-global-source-resolves-every-local-provider-without-remote-results"] = global?.entries.map(\.reference) == [video, image, download, pixabayReference]
        _ = workspace.presentation.switchPage(.workshop)
        workspace.play(download)
        checks["downloaded-item-played-from-browser-is-a-single-item-source"] = manager.libraryPlaybackSequence.pending?.proposal.snapshot.source == .single(download)
            && manager.libraryPlaybackSequence.pending?.proposal.snapshot.entries.map(\.reference) == [download]
        // Provider hooks are invoked without constructing window Commands.
        let onlineReference = WallpaperReference(provider: .wallhaven, sourceID: "bound-online")
        var withOnline = catalog
        withOnline.revision += 1
        withOnline.downloads.append(content(onlineReference, "Bound online image", .image))
        workspace.catalog.publish(withOnline)
        for (reference, play, restore) in [(download, steam.requestLibraryPlayback, steam.prepareExplicitLibraryRestoration),
                                           (pixabayReference, pixabay.requestLibraryPlayback, pixabay.prepareExplicitLibraryRestoration),
                                           (onlineReference, online.requestLibraryPlayback, online.prepareExplicitLibraryRestoration)] {
            let before = WallpaperLibraryPlaybackRouting.dispatched.count
            let receipt = restore?(reference)
            play?(reference)
            checks["source-playback-and-restoration-bind-without-a-window-" + reference.provider.rawValue] = receipt != nil
                && WallpaperLibraryPlaybackRouting.dispatched.count == before + 1
                && manager.libraryPlaybackSequence.pending?.proposal.snapshot.source == .single(reference)
        }
        let readOnlyManager = WallpaperManager()
        let readOnly = WallpaperLibraryWorkspace(startup: .recoveryRequired("keep source bytes"), manager: readOnlyManager,
            images: images, steam: steam, pixabay: pixabay, defaults: defaults)
        readOnly.catalog.publish(catalog)
        _ = await wait { !readOnly.presentation.queryResult.items.isEmpty || readOnly.presentation.page.isRemoteBrowse }
        checks["database-read-failure-can-browse-without-a-second-relationship-writer"] = readOnly.collections == nil
            && !readOnly.presentation.canEditCollections && readOnly.recoveryMessage == "keep source bytes"
        checks["read-only-workspace-flush-has-no-write-back"] = await readOnly.flush() == nil
        checks["read-only-source-restoration-admits-no-edit-but-can-play"] = steam.prepareExplicitLibraryRestoration?(download) == nil
            && pixabay.prepareExplicitLibraryRestoration?(pixabayReference) == nil && online.prepareExplicitLibraryRestoration?(onlineReference) == nil
        steam.requestLibraryPlayback?(download)
        checks["read-only-source-playback-reaches-the-original-single-ticket"] = readOnlyManager.libraryPlaybackSequence.pending?.proposal.snapshot.source == .single(download)
        do {
            let store = UserCollectionsStore(url: database.deletingLastPathComponent().appendingPathComponent("backing.sqlite3"))
            let seed = try await store.snapshot()
            let localDefaults = UserDefaults(suiteName: suite + ".backing")!
            defer { localDefaults.removePersistentDomain(forName: suite + ".backing") }
            let sourceManager = WallpaperManager()
            let bound = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: seed),
                manager: sourceManager, images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: localDefaults)
            let controller = bound.collections!
            let backing = WallpaperReference(provider: .videoLibrary, sourceID: "accepted-backing")
            let published = WallpaperReference(provider: .pixabay, sourceID: "42")
            try await controller.perform(.setFavorite(content(backing, "Backing", .video).organizationItem, true, Date(timeIntervalSince1970: 10)))
            let receipt = WallpaperContentBackingPublication(backingVideoID: backing.sourceID, publishedReference: published, proof: .publishedDownload)
            var completed = WorkspaceBackingProbe.completed
            sourceManager.libraryBackingPublished?(receipt)
            let firstFinished = await wait { WorkspaceBackingProbe.completed == completed + 1 }
            _ = await bound.flush()
            let linked = controller.snapshot
            checks["first-backing-publication-still-merges-canonical-relationships"] = firstFinished
                && linked.aliases == [receipt.alias!] && linked.favorites.map(\.reference) == [published]
            completed = WorkspaceBackingProbe.completed
            for _ in 0..<3 { sourceManager.libraryBackingPublished?(receipt) }
            let repeatsFinished = await wait { WorkspaceBackingProbe.completed == completed + 3 }
            _ = await bound.flush()
            checks["completed-duplicate-backing-receipts-do-not-submit-empty-revision-writes"] = repeatsFinished && controller.snapshot == linked

            let redirected = WallpaperReference(provider: .pixabay, sourceID: "84")
            try await controller.perform(.linkAlias(.init(alias: published, canonical: redirected, proof: .restoredSourceRecord), Date()))
            let beforeConflict = controller.snapshot
            completed = WorkspaceBackingProbe.completed
            sourceManager.libraryBackingPublished?(receipt)
            let conflictFinished = await wait { WorkspaceBackingProbe.completed == completed + 1 }
            checks["duplicate-backing-shortcut-keeps-the-original-canonical-conflict-check"] = conflictFinished
                && controller.snapshot == beforeConflict && bound.presentation.state.lastError != nil

            completed = WorkspaceBackingProbe.completed
            sourceManager.libraryBackingPublished?(.init(backingVideoID: "late-before-reset", publishedReference: published, proof: .publishedDownload))
            try await controller.reset()
            let reset = controller.snapshot
            let lateFinished = await wait { WorkspaceBackingProbe.completed == completed + 1 }
            _ = await bound.flush()
            checks["late-backing-receipt-cannot-cross-the-original-reset-admission"] = lateFinished
                && controller.snapshot == reset && reset.aliases.isEmpty && reset.favorites.isEmpty
        }
        do {
            let store = UserCollectionsStore(url: database.deletingLastPathComponent().appendingPathComponent("unknown-source.sqlite3"))
            let seed = try await store.snapshot()
            let localDefaults = UserDefaults(suiteName: suite + ".unknown")!
            defer { localDefaults.removePersistentDomain(forName: suite + ".unknown") }
            let sourceManager = WallpaperManager(), workshop = SteamWorkshopService()
            let bound = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: seed),
                manager: sourceManager, images: SILService(), steam: workshop, pixabay: PixabayService(), defaults: localDefaults)
            let local = WallpaperReference(provider: .videoLibrary, sourceID: "known-video")
            let nfc = WallpaperReference(provider: .steamWorkshop, sourceID: "\u{e9}")
            let nfd = WallpaperReference(provider: .steamWorkshop, sourceID: "e\u{301}")
            let unknown = (0..<128).map { WallpaperReference(provider: .steamWorkshop, sourceID: "unknown-\($0)") } + [nfc, nfd]
            let mixed = try await bound.collections!.createPlaylist(name: "Pending sources",
                members: ([content(local, "Known", .video)] + unknown.map { content($0, "Pending", .web) }).map(\.organizationItem))
            let relationshipsReady = await wait { bound.presentation.relationshipsRevision == bound.relationships.revision }
            precondition(relationshipsReady)
            _ = bound.presentation.switchPage(.playlist(mixed))
            _ = bound.presentation.setQueryState(.init(sort: .sourceOrder))
            checks["startup-workspace-does-not-publish-missing-cards-before-source-rows"] = bound.presentation.queryResult.items.isEmpty
                && bound.presentation.lastError == nil
            var inputs = WallpaperLibraryCatalog(videos: [content(local, "Known", .video)], revision: 1, loadedProviders: [.videoLibrary])
            bound.catalog.publish(inputs)
            let initialReady = await wait { bound.projectionRevision > 0 }
            precondition(initialReady)
            let warmPageReady = await wait { bound.presentation.queryResult.items.map(\.reference) == [local] }
            checks["startup-workspace-shows-ready-local-rows-without-pending-steam-placeholders"] = warmPageReady
                && bound.presentation.queryResult.unfilteredCount == 1
            let strictPage = sourceManager.libraryPlaybackSnapshotProvider?(local, .page(.playlist(mixed)), .userSelection)
            checks["startup-ui-omission-never-removes-default-page-playback-members"] = strictPage?.entries.map(\.reference) == [local] + unknown
                && strictPage?.entries.first?.isPlayable == true && strictPage?.entries.dropFirst().allSatisfy { !$0.isPlayable } == true
            let entries = [WallpaperPlaybackSequence.Entry(reference: local, runtime: .video, isPlayable: true, resourceRevision: "v1")]
                + unknown.enumerated().map { .init(reference: $0.element, runtime: .web, isPlayable: true, resourceRevision: "original-\($0.offset)") }
            let original = try WallpaperPlaybackSequence.Snapshot(source: .global, revision: 1, entries: entries)
            let committedTicket = sourceManager.requestLibraryPlayback(reference: local, from: original, cause: .userSelection)!
            sourceManager.presentPreparedTarget()
            workshop.immediate = content(nfd, "Unpublished explicit owner", .web)
            let pendingTicket = sourceManager.requestLibraryPlayback(reference: nfd, from: original, cause: .userSelection)!
            let before = bound.projectionRevision
            inputs.revision += 1
            bound.catalog.publish(inputs)
            let refreshed = await wait { bound.projectionRevision > before }
            let committed = sourceManager.libraryPlaybackSequence.committed
            let pending = sourceManager.libraryPlaybackSequence.pending
            let updates = sourceManager.sourceSnapshots.suffix(2)
            checks["unknown-provider-refresh-preserves-each-original-entry-for-both-fixed-tickets"] = refreshed
                && committed?.ticket == committedTicket && committed?.snapshot.entries == entries
                && pending?.ticket == pendingTicket && pending?.proposal.snapshot.entries == entries
                && updates.contains { $0.1 == committedTicket && $0.0.entries == entries }
                && updates.contains { $0.1 == pendingTicket && $0.0.entries == entries }
            checks["unknown-fallback-lookup-preserves-opaque-nfc-and-nfd-entries"] = committed?.snapshot.entries.suffix(2).map(\.reference) == [nfc, nfd]
                && committed?.snapshot.entries.suffix(2).map(\.resourceRevision) == ["original-128", "original-129"]
            let beforeLoaded = bound.projectionRevision
            inputs.revision += 1; inputs.loadedProviders = Set(WallpaperProvider.allCases)
            inputs.downloads = [content(unknown[0], "Published", .web)]
            bound.catalog.publish(inputs)
            let loaded = await wait { bound.projectionRevision > beforeLoaded }
            checks["startup-workspace-shows-true-missing-members-after-provider-completion"] = loaded
                && bound.presentation.queryResult.items.map(\.reference) == [local] + unknown
                && bound.presentation.queryResult.items.filter { $0.publishedAvailability == .unavailable }.count == unknown.count - 1
            let settled = sourceManager.libraryPlaybackSequence.committed?.snapshot.entries ?? []
            checks["completed-source-load-retires-unknown-fallback-and-uses-real-current-facts"] = loaded
                && settled.map(\.reference) == entries.map(\.reference)
                && settled.first?.isPlayable == true && settled.dropFirst().first?.isPlayable == true
                && settled.dropFirst(2).allSatisfy { !$0.isPlayable }

            // The captured list can be reordered while its backing provider reloads.
            // Keep prior visits by literal ID, not by slot, and never lend one to a new member.
            let prior = try WallpaperPlaybackSequence.Snapshot(source: .page(.playlist(mixed)),
                revision: bound.projectionRevision, entries: Array(entries.dropLast().reversed()),
                sourceQuery: .init(sort: .sourceOrder))
            inputs.revision += 1
            inputs.loadedProviders.remove(.steamWorkshop)
            bound.catalog.publish(inputs)
            let editedTicket = sourceManager.requestLibraryPlayback(reference: local, from: prior, cause: .userSelection)
            bound.didEditMembers(of: .playlist(mixed))
            let edited = sourceManager.sourceSnapshots.last
            let projected = edited?.0.entries ?? []
            checks["reordered-unloaded-members-keep-their-own-resource-revisions"] = editedTicket != nil
                && edited?.1 == editedTicket && projected.map(\.reference) == entries.map(\.reference)
                && projected.dropFirst(2).dropLast().elementsEqual(entries.dropFirst(2).dropLast())
            checks["published-owner-beats-prior-and-new-member-has-no-borrowed-fallback"] =
                projected.dropFirst().first?.resourceRevision == "v1"
                && projected.last?.reference == nfd && projected.last?.isPlayable == false
                && projected.last?.resourceRevision == nil

            // The catalog updates before the queued view refresh. Keep the displayed order,
            // but neither a stale receipt nor an old ticket can grant playback to a removed owner.
            let references = bound.presentation.queryResult.items.map(\.reference)
            let receipt = (inputs.revision, bound.relationships.revision, bound.relationships.resetEpoch,
                           try bound.playbackEntries(for: references[...], resolver: .init(catalog: inputs, relationships: bound.relationships)))
            inputs.revision += 1
            inputs.loadedProviders.insert(.steamWorkshop)
            inputs.downloads = [content(nfd, "Newly published", .scene)]
            bound.catalog.publish(inputs)
            let fresh = try bound.capturePlaybackSnapshot(for: nfd)
            let retried = try bound.capturePlaybackSnapshot(for: nfd, resolvedProjection: receipt)
            checks["play-click-resolves-current-owners-and-locator-fallback-in-display-order"] = fresh == retried
                && fresh.entries.map(\.reference) == [local] + unknown
                && fresh.entries.dropFirst().first == .init(reference: unknown[0], runtime: .web, isPlayable: false)
                && fresh.entries.last == .init(reference: nfd, runtime: .scene, isPlayable: true, resourceRevision: "v1")
        }
        do {
            let playback = WallpaperManager()
            let bound = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: initial), manager: playback,
                images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: defaults)
            let other = WallpaperReference(provider: .videoLibrary, sourceID: "other")
            let missing = WallpaperContentItem(reference: other, providerReference: other, locator: .init(mediaKind: .video),
                title: "Missing", kind: .video, publishedAvailability: .unavailable, capabilities: [.inspect],
                metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
            let current = content(video, "Playing", .video)
            bound.catalog.publish(.init(videos: [current, missing], revision: 1))
            let captured = try WallpaperPlaybackSequence.Snapshot(source: .page(.videos), revision: bound.projectionRevision,
                entries: [video, other].map { .init(reference: $0, runtime: .video, isPlayable: true) })
            var artwork: [WallpaperContentItem?] = []
            bound.onCommittedArtwork = { [weak bound] item in
                artwork.append(item)
                bound?.catalog.publish(.init(videos: [content(other, "Now available", .video)], revision: 2, loadedProviders: [.videoLibrary]))
            }
            let ticket = playback.requestLibraryPlayback(reference: video, from: captured, cause: .restore)
            playback.presentPreparedTarget()
            bound.onCommittedArtwork = nil
            let receipt = playback.sourceSnapshots.first
            checks["artwork-reentry-keeps-current-cards-and-observes-current-readiness"] = ticket != nil
                && receipt?.1 == ticket && artwork == [current]
                && receipt?.0.entries == [.init(reference: video, runtime: .video, isPlayable: true, resourceRevision: "v1"),
                                           .init(reference: other, runtime: .video, isPlayable: false)]
        }
        checks.merge(try runWorkspaceMemberEditPairChecks(store: store, epoch: initial.resetEpoch, defaults: defaults),
            uniquingKeysWith: { _, newer in newer })
        checks.merge(try runWorkspaceAvailabilityReuseChecks(store: store, epoch: initial.resetEpoch, defaults: defaults),
            uniquingKeysWith: { _, newer in newer })
        checks.merge(try await runWorkspaceRotationSourceChecks(root: database.deletingLastPathComponent()), uniquingKeysWith: { _, newer in newer })
        let applyManager = WallpaperManager()
        let applyWorkspace = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: initial),
            manager: applyManager, images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: defaults)
        let initialEpoch = applyManager.playbackIntentEpoch
        let firstImageIntent = OnlineImageLibrary.shared.captureApplyIntent!()
        checks["download-and-apply-capture-does-not-begin-or-stop-a-product-intent"] = firstImageIntent()
            && applyManager.playbackIntentEpoch == initialEpoch && applyManager.libraryPlaybackSequence.pending == nil
        let secondImageIntent = OnlineImageLibrary.shared.captureApplyIntent!()
        checks["new-image-download-intent-revokes-old-gate-without-changing-current-playback"] = !firstImageIntent()
            && secondImageIntent() && applyManager.playbackIntentEpoch == initialEpoch
        _ = applyManager.playbackSwitch.begin(.video)
        checks["later-product-selection-revokes-pending-image-application"] = !secondImageIntent()
        _ = applyWorkspace
        checks.merge(try runWorkspaceIdentityQueryChecks(store: store, epoch: initial.resetEpoch, defaults: defaults),
            uniquingKeysWith: { _, newer in newer })
        let added = WallpaperReference(provider: .videoLibrary, sourceID: "fresh-global-video")
        var freshCatalog = catalog
        freshCatalog.revision += 1
        freshCatalog.videos.insert(content(added, "Fresh global", .video), at: 0)
        workspace.catalog.publish(freshCatalog)
        let freshGlobal = manager.libraryPlaybackSnapshotProvider?(added, .global, .manualNavigation)
        checks["next-global-request-uses-current-catalog-rather-than-a-retained-preparation"] = freshGlobal?.entries.map(\.reference)
            == [added, video, image, download, pixabayReference]
        let dated = WallpaperReference(provider: .pixiv, sourceID: "dated")
        let hidden = WallpaperReference(provider: .wallhaven, sourceID: "hidden")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        freshCatalog.revision += 1
        freshCatalog.sessionHiddenDownloadReferences = [hidden]
        freshCatalog.downloads = [
            content(download, "Harbor 1", .scene, revision: "superseded"),
            content(dated, "Harbor 2", .image, createdAt: date),
            content(hidden, "Harbor 99", .image, createdAt: date),
            content(download, "Harbor 10", .web, createdAt: date, revision: "picked"),
            values[3]
        ]
        workspace.catalog.publish(freshCatalog)
        let sortedGlobal = manager.libraryPlaybackSnapshotProvider?(download, .global, .restore)
        checks["global-playback-keeps-source-order-numeric-date-ties-and-missing-dates"] =
            sortedGlobal?.entries.map(\.reference) == [added, video, image, download, dated, pixabayReference]
        checks["global-playback-retains-current-native-runtime-and-resource-revision"] = sortedGlobal?.source == .global
            && sortedGlobal?.sourceQuery == nil && sortedGlobal?.entries.first(where: { $0.reference == download })?.runtime == .web
            && sortedGlobal?.entries.first(where: { $0.reference == download })?.resourceRevision == "picked"
        // A real no-session navigation is allowed from menus or hotkeys
        // without ever opening the Downloads page. Source readiness is
        // driven here by controlled local providers, not by the renderer.
        let coldManager = WallpaperManager()
        let coldSuite = suite + ".cold-navigation"
        let coldDefaults = UserDefaults(suiteName: coldSuite)!
        defer { coldDefaults.removePersistentDomain(forName: coldSuite) }
        let coldWorkspace = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: initial),
            manager: coldManager, images: images, steam: steam, pixabay: pixabay, defaults: coldDefaults)
        _ = coldWorkspace.presentation.switchPage(.videos)
        _ = coldWorkspace.presentation.setQueryState(.init())
        let required = Set(WallpaperProvider.allCases)
        var cold = catalog
        cold.revision += 1
        cold.loadedProviders = required.subtracting([.wallhaven, .pixiv])
        coldWorkspace.catalog.publish(cold)
        online.preparedSources = []
        checks["global-restore-does-not-trigger-manual-navigation-preparation"] =
            coldManager.libraryPlaybackSnapshotProvider?(nil, .global, .restore) == nil && online.preparedSources.isEmpty
        coldWorkspace.setPersonalSettingsReady(false)
        coldManager.navigateLibraryPlayback(.next)
        checks["global-navigation-does-not-start-source-work-during-settings-recovery"] = online.preparedSources.isEmpty
        coldWorkspace.setPersonalSettingsReady(true)
        let coldEpoch = coldManager.playbackIntentEpoch
        let dispatchedBefore = WallpaperLibraryPlaybackRouting.dispatched.count
        coldManager.navigateLibraryPlayback(.next)
        checks["explicit-cold-global-navigation-starts-missing-local-indices"] = online.preparedSources == [.wallhaven, .pixiv]
        checks["explicit-cold-global-navigation-does-not-admit-a-partial-snapshot"] =
            coldManager.playbackIntentEpoch == coldEpoch && coldManager.libraryPlaybackSequence.pending == nil
            && WallpaperLibraryPlaybackRouting.dispatched.count == dispatchedBefore
        cold.revision += 1
        cold.loadedProviders.insert(.wallhaven)
        coldWorkspace.catalog.publish(cold)
        online.preparedSources = []
        coldManager.navigateLibraryPlayback(.previous)
        checks["cold-global-navigation-requests-only-the-still-missing-source"] =
            online.preparedSources == [.pixiv] && coldManager.libraryPlaybackSequence.pending == nil
        cold.revision += 1
        cold.loadedProviders = required
        // Verify the exact catalog delivery even if the device's startup page
        // does not show videos; do not treat an older page result as readiness.
        await Task.yield()
        let revisionBeforeReadiness = coldWorkspace.projectionRevision
        let completedVideo = WallpaperReference(provider: .videoLibrary, sourceID: "video-after-cold-load")
        cold.videos.append(content(completedVideo, "After readiness", .video))
        _ = coldWorkspace.presentation.switchPage(.videos)
        coldWorkspace.catalog.publish(cold)
        let delivered = await wait {
            coldWorkspace.projectionRevision > revisionBeforeReadiness
                && coldWorkspace.presentation.queryResult.items.contains { $0.reference == completedVideo }
        }
        checks["source-readiness-does-not-play-an-old-global-command-automatically"] =
            delivered && coldManager.playbackIntentEpoch == coldEpoch && coldManager.libraryPlaybackSequence.pending == nil
            && WallpaperLibraryPlaybackRouting.dispatched.count == dispatchedBefore
        online.preparedSources = []
        coldManager.navigateLibraryPlayback(.previous)
        let allEntries = coldManager.libraryPlaybackSequence.pending?.proposal.snapshot.entries.map(\.reference)
        checks["next-explicit-global-command-uses-original-complete-source-and-reverse-order"] =
            allEntries == [video, completedVideo, image, download, pixabayReference]
            && coldManager.libraryPlaybackSequence.pending?.proposal.entry.reference == pixabayReference
            && online.preparedSources.isEmpty
        coldManager.navigateLibraryPlayback(.next)
        checks["in-flight-global-command-does-not-reprepare-or-replace-the-pending-ticket"] =
            coldManager.libraryPlaybackSequence.pending?.proposal.entry.reference == pixabayReference
            && WallpaperLibraryPlaybackRouting.dispatched.count == dispatchedBefore + 1 && online.preparedSources.isEmpty

        // The cold scan may settle after a different explicit selection.
        // Reset uses the actual relationship writer rather than a flag stand-in.
        let lateStore = UserCollectionsStore(url: database.deletingLastPathComponent().appendingPathComponent("late-global.sqlite3"))
        let lateStart = try await lateStore.snapshot()
        let lateManager = WallpaperManager()
        let lateWorkspace = WallpaperLibraryWorkspace(startup: .ready(store: lateStore, snapshot: lateStart),
            manager: lateManager, images: images, steam: steam, pixabay: pixabay, defaults: coldDefaults)
        _ = lateWorkspace.presentation.switchPage(.videos)
        _ = lateWorkspace.presentation.setQueryState(.init())
        var late = catalog
        late.loadedProviders = required.subtracting([.wallhaven, .pixiv])
        lateWorkspace.catalog.publish(late)
        online.preparedSources = []
        let lateCollections = lateWorkspace.collections!
        try await lateCollections.reset {
            lateManager.navigateLibraryPlayback(.next)
        }
        checks["global-navigation-does-not-start-source-work-inside-the-relationship-reset"] = online.preparedSources.isEmpty
            && lateManager.libraryPlaybackSequence.pending == nil

        lateManager.navigateLibraryPlayback(.next)
        lateWorkspace.requestSingle(video)
        lateManager.presentPreparedTarget()
        let visibleTicket = lateManager.playbackSwitch.committed?.ticket
        let sentBeforeLate = WallpaperLibraryPlaybackRouting.dispatched.count
        late.loadedProviders = required
        late.revision += 1
        late.videos.append(content(completedVideo, "After readiness", .video))
        lateWorkspace.catalog.publish(late)
        let lateDelivered = await wait {
            lateWorkspace.presentation.queryResult.items.contains { $0.reference == completedVideo }
        }
        checks["late-global-source-readiness-cannot-displace-a-new-explicit-selection"] = lateDelivered && visibleTicket != nil
            && lateManager.playbackSwitch.committed?.ticket == visibleTicket
            && lateManager.libraryPlaybackSequence.committed?.snapshot.source == .single(video)
            && lateManager.libraryPlaybackSequence.pending == nil && WallpaperLibraryPlaybackRouting.dispatched.count == sentBeforeLate

        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}

@MainActor private func runWorkspaceIdentityQueryChecks(store: UserCollectionsStore, epoch: UUID,
                                                       defaults: UserDefaults) throws -> [String: Bool] {
    let target = WallpaperReference(provider: .videoLibrary, sourceID: "identity-target")
    let first = WallpaperReference(provider: .steamWorkshop, sourceID: "identity-first")
    let second = WallpaperReference(provider: .pixabay, sourceID: "identity-second")
    let other = WallpaperReference(provider: .videoLibrary, sourceID: "identity-other")
    func alias(_ source: WallpaperReference, _ destination: WallpaperReference) -> WallpaperReferenceAlias {
        .init(alias: source, canonical: destination, proof: .publishedDownload)
    }
    func fixture(aliases: [WallpaperReferenceAlias] = [], favorite: WallpaperReference? = nil,
                 playing: WallpaperReference? = nil, committed: Bool = true, catalog: WallpaperLibraryCatalog = .init(),
                 locators: [WallpaperReferenceLocator] = []) throws -> (WallpaperLibraryWorkspace, WallpaperManager) {
        let manager = WallpaperManager()
        if committed {
            let playing = playing ?? target
            manager.libraryPlaybackDispatcher = { _ in true }
            let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .single(playing), revision: 1,
                entries: [.init(reference: playing, runtime: .video, isPlayable: true)])
            precondition(manager.requestLibraryPlayback(reference: playing, from: snapshot, cause: .userSelection) != nil)
            manager.presentPreparedTarget()
        }
        let relationships = UserCollectionsSnapshot(revision: 1, resetEpoch: epoch, playlists: [], members: [], favorites: [.init(reference: favorite ?? target)], recent: [], aliases: aliases, locators: locators)
        let workspace = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: relationships),
            manager: manager, images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: defaults)
        workspace.catalog.publish(catalog)
        return (workspace, manager)
    }
    var checks: [String: Bool] = [:]
    let chain = [alias(first, second), alias(second, target)]
    let (missing, manager) = try fixture(aliases: chain)
    WorkspaceIdentityQueryProbe.catalogInitializations = 0
    checks["identity-flags-resolve-multiple-alias-hops-without-published-content"] = missing.isFavorite(first)
        && missing.isFavorite(second) && missing.isPlaying(first) && missing.isPlaying(second)
        && missing.isFavorite(target) && missing.isPlaying(target)
    checks["identity-flags-reject-unrelated-missing-reference"] = !missing.isFavorite(other) && !missing.isPlaying(other)
    checks["identity-flags-do-not-construct-full-catalog-resolvers"] = WorkspaceIdentityQueryProbe.catalogInitializations == 0
    manager.playbackSwitch = PlaybackSwitchTransaction()
    checks["identity-playing-still-rejects-a-stale-runtime-ticket"] = !missing.isPlaying(target) && !missing.isPlaying(first)
    let (idle, _) = try fixture(aliases: chain, committed: false)
    checks["identity-playing-still-rejects-an-uncommitted-session"] = !idle.isPlaying(first) && idle.isFavorite(first)

    let cycle = [alias(first, second), alias(second, first)]
    let (cyclic, _) = try fixture(aliases: cycle, favorite: first, playing: first)
    checks["identity-flags-reject-the-requested-alias-cycle"] = !cyclic.isFavorite(first) && !cyclic.isPlaying(first)
    let (conflicting, _) = try fixture(aliases: [alias(first, target), alias(first, other)])
    checks["identity-flags-retain-conflicting-alias-rejection"] = !conflicting.isFavorite(target) && !conflicting.isPlaying(target)

    let broken = WallpaperContentItem(reference: first, providerReference: first,
        locator: .init(path: "/controlled/unrelated", mediaKind: .video), title: "Unrelated cyclic identity", kind: .video,
        publishedAvailability: .available, capabilities: [.play], metadata: .init(), acquisition: .idle, update: .idle, aliases: [])
    let (unrelatedCatalog, _) = try fixture(aliases: cycle, catalog: .init(videos: [broken]))
    checks["identity-flags-ignore-an-unrelated-catalog-alias-cycle"] = unrelatedCatalog.isFavorite(target) && unrelatedCatalog.isPlaying(target)
    let (unrelatedLocator, _) = try fixture(aliases: cycle,
        locators: [.init(reference: first, locator: .init(path: "/controlled/unrelated", mediaKind: .video))])
    checks["identity-flags-ignore-an-unrelated-locator-alias-cycle"] = unrelatedLocator.isFavorite(target) && unrelatedLocator.isPlaying(target)

    let nfc = WallpaperReference(provider: .steamWorkshop, sourceID: "\u{e9}")
    let nfd = WallpaperReference(provider: .steamWorkshop, sourceID: "e\u{301}")
    let (opaque, _) = try fixture(favorite: nfc, playing: nfc)
    checks["identity-flags-preserve-opaque-reference-byte-distinction"] = opaque.isFavorite(nfc) && !opaque.isFavorite(nfd)
        && opaque.isPlaying(nfc) && !opaque.isPlaying(nfd)
    func observation(_ owner: WallpaperReference, title: String, available: Bool) -> WallpaperContentItem {
        .init(reference: target, providerReference: owner, locator: .init(titleHint: title, mediaKind: .video),
              title: title, kind: .video, publishedAvailability: available ? .available : .unavailable,
              capabilities: available ? [.play, .inspect] : [.inspect], metadata: .init(resourceRevision: title),
              acquisition: .idle, update: .idle, aliases: [])
    }
    let backing = observation(first, title: "Earliest backing", available: true)
    let shadow = observation(second, title: "Later backing", available: true)
    let earlier = observation(target, title: "Older native", available: true)
    let latest = observation(target, title: "Native now unavailable", available: false)
    let (bound, _) = try fixture(committed: false, catalog: .init(videos: [backing, earlier],
                                                                 downloads: [latest, shadow], revision: 1))
    checks["scalar-content-keeps-last-native-even-if-another-backing-is-playable"] = try bound.content(for: target) == latest
    bound.catalog.publish(.init(videos: [backing], downloads: [shadow], revision: 2))
    checks["scalar-content-keeps-first-backing-if-no-native-row-remains"] = try bound.content(for: target) == backing
    do {
        _ = try unrelatedLocator.content(for: target)
        checks["scalar-content-still-validates-an-unrelated-locator-cycle"] = false
    } catch let error as UserCollectionsError {
        checks["scalar-content-still-validates-an-unrelated-locator-cycle"] = error == .corruptData("alias cycle")
    }
    return checks
}


@MainActor private func runWorkspaceAvailabilityReuseChecks(store: UserCollectionsStore, epoch: UUID,
                                                          defaults: UserDefaults) throws -> [String: Bool] {
    let video = WallpaperReference(provider: .videoLibrary, sourceID: "paired-video")
    let workshop = WallpaperReference(provider: .steamWorkshop, sourceID: "paired-web")
    let alias = WallpaperReference(provider: .pixabay, sourceID: "paired-backing")
    let absent = WallpaperReference(provider: .wallhaven, sourceID: "paired-locator")
    func item(_ id: WallpaperReference, _ kind: WallpaperMediaKind, _ revision: String) -> WallpaperContentItem {
        .init(reference: id, providerReference: id, locator: .init(mediaKind: kind),
            title: revision, kind: kind, publishedAvailability: .available, capabilities: [.inspect, .play],
            metadata: .init(resourceRevision: revision), acquisition: .idle, update: .idle, aliases: [])
    }
    var checks: [String: Bool] = [:]
    for name in ["shared", "distinct", "reentered", "readiness", "alias", "bad-alias"] {
        let manager = WallpaperManager()
        manager.libraryPlaybackDispatcher = { _ in true }
        let firstRuntime: WallpaperRuntimeKind = name == "alias" ? .web : .video
        let first = name == "alias" ? alias : video
        let entries: [WallpaperPlaybackSequence.Entry] = [
            .init(reference: first, runtime: firstRuntime, isPlayable: true, resourceRevision: "old"),
            .init(reference: workshop, runtime: .web, isPlayable: true, resourceRevision: "old"),
            .init(reference: absent, runtime: .video, isPlayable: true, resourceRevision: "cached"),
        ]
        let snapshot = try WallpaperPlaybackSequence.Snapshot(source: .global, revision: 0, entries: entries)
        let fingerprintsDiffer = [entries[0], entries[1],
                                  .init(reference: absent, runtime: .scene, isPlayable: true, resourceRevision: "other-cached")]
        let pending = name == "distinct"
            ? try WallpaperPlaybackSequence.Snapshot(source: .global, revision: 0, entries: fingerprintsDiffer)
            : snapshot
        let committedTicket = manager.requestLibraryPlayback(reference: first, from: snapshot, cause: .restore)!
        manager.presentPreparedTarget()
        let pendingTicket = manager.requestLibraryPlayback(reference: workshop, from: pending, cause: .restore)!
        let aliases: [WallpaperReferenceAlias]
        switch name {
        case "alias": aliases = [.init(alias: alias, canonical: workshop, proof: .publishedDownload)]
        case "bad-alias": aliases = [.init(alias: alias, canonical: workshop, proof: .publishedDownload),
                                     .init(alias: alias, canonical: video, proof: .publishedDownload)]
        default: aliases = []
        }
        let relationships = UserCollectionsSnapshot(revision: 0, resetEpoch: epoch, playlists: [], members: [],
            favorites: [], recent: [], aliases: aliases, locators: [.init(reference: absent, locator: .init(mediaKind: .unknown))])
        let bound = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: relationships),
            manager: manager, images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: defaults)
        // The test changes actual rows without changing their revision.
        let downloads = [item(workshop, .web, "current")]
        let current = WallpaperLibraryCatalog(videos: [item(video, .video, "current")], downloads: downloads,
            revision: 1, loadedProviders: [.videoLibrary, .steamWorkshop])
        bound.catalog.publish(current)
        var artwork: [WallpaperContentItem?] = []
        bound.onCommittedArtwork = { [weak bound] image in
            artwork.append(image)
            if name == "reentered" {
                var replacement = current
                replacement.downloads = [item(workshop, .scene, "newly-published")]
                bound?.catalog.publish(replacement)
            }
        }
        if name == "readiness" {
            manager.onSourceUpdated = { [weak bound] in
                var replacement = current
                replacement.loadedProviders.insert(absent.provider)
                bound?.catalog.publish(replacement)
            }
        }
        let before = WorkspaceIdentityQueryProbe.catalogInitializations
        let generation = manager.libraryPlaybackSequence.rotationGeneration
        bound.refreshPlaybackAvailability()
        let resolutions = WorkspaceIdentityQueryProbe.catalogInitializations - before
        FileHandle.standardError.write(Data("AVAILABILITY PREPARATIONS \(name) \(resolutions)\n".utf8))
        let updates = manager.sourceSnapshots
        if name == "bad-alias" {
            checks["availability-alias-errors-are-reported-and-do-not-publish-entries"] = updates.isEmpty
                && artwork.isEmpty && bound.presentation.lastError != nil
                && manager.libraryPlaybackSequence.rotationGeneration == generation
            continue
        }
        let expectedPending = WallpaperPlaybackSequence.Entry(reference: workshop, runtime: name == "reentered" ? .scene : .web,
            isPlayable: true, resourceRevision: name == "reentered" ? "newly-published" : "current")
        let expectedCommittedReferences = name == "alias" ? [alias, absent] : [video, workshop, absent]
        let expectedPendingReferences = name == "alias" ? [workshop, absent] : [video, workshop, absent]
        checks["\(name)-availability-preserves-both-tickets-and-their-preferred-reference"] = updates.map(\.1) == [committedTicket, pendingTicket]
            && updates.first?.0.entries.map(\.reference) == expectedCommittedReferences
            && updates.last?.0.entries.map(\.reference) == expectedPendingReferences
            && manager.libraryPlaybackSequence.committed?.ticket == committedTicket
            && manager.libraryPlaybackSequence.pending?.ticket == pendingTicket
            && manager.libraryPlaybackSequence.rotationGeneration == generation + 2
        let expectedAbsent = name == "readiness"
            ? WallpaperPlaybackSequence.Entry(reference: absent, runtime: nil, isPlayable: false) : pending.entries[2]
        checks["\(name)-availability-keeps-live-ownership-and-each-prior-unloaded-entry"] = artwork == [name == "alias" ? downloads[0] : current.videos[0]]
            && updates.first?.0.entries.last == entries[2] && updates.last?.0.entries.last == expectedAbsent
            && updates.first?.0.entries.first?.resourceRevision == "current"
            && updates.last?.0.entries.first(where: { $0.reference == workshop }) == expectedPending
    }
    return checks
}

@MainActor private func runWorkspaceMemberEditPairChecks(store: UserCollectionsStore, epoch: UUID,
                                                        defaults: UserDefaults) throws -> [String: Bool] {
    let video = WallpaperReference(provider: .videoLibrary, sourceID: "paired-edits-video")
    let web = WallpaperReference(provider: .steamWorkshop, sourceID: "paired-edits-web")
    let backing = WallpaperReference(provider: .pixabay, sourceID: "paired-edits-backing")
    let unknown = WallpaperReference(provider: .wallhaven, sourceID: "paired-edits-unknown")
    func item(_ id: WallpaperReference, _ kind: WallpaperMediaKind, _ revision: String) -> WallpaperContentItem {
        .init(reference: id, providerReference: id, locator: .init(mediaKind: kind),
              title: revision, kind: kind, publishedAvailability: .available, capabilities: [.inspect, .play],
              metadata: .init(resourceRevision: revision), acquisition: .idle, update: .idle, aliases: [])
    }

    var checks: [String: Bool] = [:]
    for name in ["single", "shared", "different-query", "different-page", "search", "locale-name", "changed-catalog", "alias", "bad-alias", "deleted"] {
        let manager = WallpaperManager()
        let playlist = WallpaperPlaylist(name: "Membership edit", sidebarRank: 0)
        let another = WallpaperPlaylist(name: "Other source", sidebarRank: 1)
        let page = WallpaperLibraryPage.playlist(playlist.id)
        let source = WallpaperPlaybackSequence.Source.page(page)
        let when = Date(timeIntervalSinceReferenceDate: 50)
        let references = [video, name == "alias" || name == "bad-alias" ? backing : web, unknown]
        let aliases: [WallpaperReferenceAlias]
        switch name {
        case "alias": aliases = [.init(alias: backing, canonical: web, proof: .publishedDownload)]
        case "bad-alias": aliases = [.init(alias: backing, canonical: web, proof: .publishedDownload),
                                     .init(alias: backing, canonical: video, proof: .publishedDownload)]
        default: aliases = []
        }
        let active = UserCollectionsSnapshot(revision: 1, resetEpoch: epoch, playlists: [playlist, another],
            members: references.enumerated().map { .init(playlistID: playlist.id, reference: $0.element, position: $0.offset, addedAt: when) },
            favorites: [], recent: [], aliases: aliases, locators: [])
        let workspace = WallpaperLibraryWorkspace(startup: .ready(store: store, snapshot: active), manager: manager,
            images: SILService(), steam: SteamWorkshopService(), pixabay: PixabayService(), defaults: defaults)
        let committedEntries: [WallpaperPlaybackSequence.Entry] = [
            .init(reference: video, runtime: .video, isPlayable: true),
            .init(reference: references[1], runtime: .web, isPlayable: true),
            .init(reference: unknown, runtime: .systemStill, isPlayable: true, resourceRevision: "previous-committed"),
        ]
        let pendingEntries: [WallpaperPlaybackSequence.Entry] = [
            committedEntries[0], .init(reference: web, runtime: .web, isPlayable: true),
            .init(reference: unknown, runtime: .systemStill, isPlayable: true, resourceRevision: "previous-pending"),
        ]
        let query = WallpaperLibraryQueryState(search: name == "search" ? "current" : "",
                                               sort: name == "locale-name" ? .name : .sourceOrder)
        var pendingQuery = query
        if name == "different-query" { pendingQuery.providers = [.steamWorkshop] }
        let first = try WallpaperPlaybackSequence.Snapshot(source: source, revision: 0, entries: committedEntries, sourceQuery: query)
        let second = try WallpaperPlaybackSequence.Snapshot(source: name == "different-page" ? .page(.playlist(another.id)) : source,
            revision: 0, entries: pendingEntries, sourceQuery: pendingQuery)
        // Only feed the malformed relationships into the edit under test;
        // the two captured owners represent already accepted playback.
        if name == "bad-alias" { manager.libraryPlaybackDispatcher = { _ in true } }
        let committedTicket = manager.requestLibraryPlayback(reference: name == "alias" ? backing : video, from: first, cause: .restore)!
        // Use the real transaction for committing and staging, but leave the
        // next acknowledgement held while the real Workspace edits membership.
        manager.presentPreparedTarget()
        let pendingTicket = name == "single" ? nil : manager.requestLibraryPlayback(reference: web, from: second, cause: .manualNavigation)!
        let before = manager.sourceSnapshots.count
        let current = WallpaperLibraryCatalog(videos: [item(video, .video, "current-video")],
            downloads: [item(web, .web, "current-web")], revision: 1, loadedProviders: [.videoLibrary, .steamWorkshop])
        workspace.catalog.publish(current)
        if name == "changed-catalog" {
            manager.onSourceUpdated = { [weak workspace] in
                var next = current
                next.revision += 1
                next.downloads = [item(web, .web, "next-web")]
                workspace?.catalog.publish(next)
            }
        }
        let resolverCount = WorkspaceIdentityQueryProbe.catalogInitializations
        let priorReports = workspace.presentation.state.lastErrorEvent
        var notices = 0
        let observe = workspace.playbackChanges.sink { notices += 1 }
        workspace.didEditMembers(of: page, deleted: name == "deleted")
        observe.cancel()
        FileHandle.standardError.write(Data("MEMBER EDIT PREPARATIONS \(name) \(WorkspaceIdentityQueryProbe.catalogInitializations - resolverCount)\n".utf8))
        let updates = manager.sourceSnapshots.dropFirst(before)
        if name == "bad-alias" {
            checks["edit-bad-alias-reports-both-errors-with-no-partial-update"] = updates.isEmpty
                && workspace.presentation.state.lastErrorEvent == priorReports + 2 && notices == 0
            continue
        }
        let single = name == "single" || name == "different-page"
        let targets = single ? [committedTicket] : [committedTicket, pendingTicket!]
        checks["edit-\(name)-retains-original-targets-and-publication-count"] = Array(updates.map(\.1)) == targets.map(Optional.some)
            && manager.libraryPlaybackSequence.committed?.ticket == committedTicket
            && manager.libraryPlaybackSequence.pending?.ticket == pendingTicket
            && notices == (name == "deleted" ? 0 : 1)
        if name == "deleted" {
            checks["edit-delete-retains-accepted-source-and-detaches"] = updates.first?.0.entries == first.entries
                && updates.last?.0.entries == second.entries && manager.libraryPlaybackSequence.committed?.isDetached == true
            continue
        }
        if name == "alias" {
            checks["edit-shared-projection-still-respects-each-literal-choice"] = updates.first?.0.entries.contains { $0.reference == backing && $0.isPlayable } == true
                && updates.last?.0.entries.contains { $0.reference == web && $0.isPlayable } == true
        }
        if name == "shared" {
            checks["edit-shared-projection-does-not-lend-another-tickets-unloaded-receipt"] = updates.first?.0.entries.last?.resourceRevision == "previous-committed"
                && updates.last?.0.entries.last?.resourceRevision == "previous-pending"
        }
        if name == "changed-catalog" {
            checks["edit-reentrant-catalog-publication-requires-a-fresh-projection"] = updates.first?.0.entries.first { $0.reference == web }?.resourceRevision == "current-web"
                && updates.last?.0.entries.first { $0.reference == web }?.resourceRevision == "next-web"
        }
        if name == "different-query" {
            checks["edit-same-page-different-captured-filter-stays-independent"] = updates.first?.0.entries.map(\.reference) == [video, web, unknown]
                && updates.last?.0.entries.map(\.reference) == [web]
        }
    }
    return checks
}
