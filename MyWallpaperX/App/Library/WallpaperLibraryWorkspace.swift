import AppKit
import Combine
import Foundation

/// App composition for the one catalog, relationship writer and Shell state.
/// Selection, preparation and output still belong to WallpaperManager; source
/// services retain their media and command lifetimes.
@MainActor final class WallpaperLibraryWorkspace {
    let collections: UserCollectionsController?
    let catalog: WallpaperLibraryCatalogController
    let presentation: WallpaperLibraryPresentation
    let recoveryMessage: String?
    private let manager: WallpaperManager
    private let images: SILService
    private let steam: SteamWorkshopService
    private let pixabay: PixabayService
    private let readOnlyRelationships: UserCollectionsSnapshot
    private var subscriptions = Set<AnyCancellable>()
    private(set) var projectionRevision: UInt64 = 0
    /// A UI invalidation from the existing transaction owner, independent of
    /// recent-history persistence succeeding or changing the visible page.
    let playbackChanges = PassthroughSubject<Void, Never>()
    var onCommittedArtwork: ((WallpaperContentItem?) -> Void)?

    private(set) lazy var restoration = WallpaperLibraryPlaybackRestoration(manager: manager, defaults: defaults,
        snapshotProvider: { [weak self] source in try self?.restorationSnapshot(for: source) },
        contentResolver: { [weak self] reference in try self?.playbackContent(for: reference) },
        pageProviders: { [weak self] page, query in
            guard let self else { return [] }
            return try WallpaperLibraryQuery.requiredProviders(page: page, state: query, relationships: self.relationships)
        }, prepareProviders: { [weak self] in self?.prepareSources($0) },
        report: { [weak self] in self?.presentation.report($0) })
    private var personalSettingsReady = true
    private let defaults: UserDefaults

    var relationships: UserCollectionsSnapshot { collections?.snapshot ?? readOnlyRelationships }

    func libraryHideRevisions(for references: Set<WallpaperReference>, downloads: Bool) throws -> [WallpaperReference: Int64] {
        if downloads {
            let canonical = try WallpaperLibraryQuery.canonicalReferences(catalog.catalog.sessionHiddenDownloadReferences.union(references), relationships: relationships)
            return catalog.downloadHideRevisions(for: references, canonical: canonical)
        }
        return try WallpaperLibraryQuery.libraryExclusionRevisions(for: references, relationships: relationships)
    }

    /// Runtime download retries may outlive any main window. The Catalog owns
    /// their session hides; local source-page hides remain in the Store.
    func makeExplicitLibraryRestorationReceipt(for reference: WallpaperReference, downloads: Bool? = nil) -> (() -> Void)? {
        let isDownload = downloads ?? (reference.provider != .videoLibrary && reference.provider != .staticImageLibrary)
        guard presentation.canEditCollections, let collections,
              let revisions = try? libraryHideRevisions(for: [reference], downloads: isDownload) else { return nil }
        return libraryRestoration(for: reference, collections: collections, downloads: isDownload,
            expected: revisions[reference], epoch: collections.snapshot.resetEpoch)
    }

    func libraryRestoration(for reference: WallpaperReference, collections: UserCollectionsController,
                            downloads: Bool, expected: Int64?, epoch: UUID) -> () -> Void {
        return { [weak workspace = self, collections] in
            guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            if downloads {
                guard let workspace else { return }
                do {
                    let canonical = try WallpaperLibraryQuery.canonicalReferences(workspace.catalog.catalog.sessionHiddenDownloadReferences.union([reference]), relationships: collections.snapshot)
                    workspace.catalog.restoreDownload(reference, expectedRevision: expected, canonical: canonical)
                }
                catch { workspace.presentation.report(error) }
                return
            }
            Task { @MainActor [weak workspace, collections] in
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                do {
                    try await collections.perform(.clearLibraryExclusion(reference, expectedRevision: expected), expectedEpoch: epoch)
                    guard collections.snapshot.resetEpoch == epoch else { return }
                    workspace?.didEditMembers(of: reference.provider == .videoLibrary ? .videos : .images)
                } catch {
                    guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                    workspace?.presentation.report(error)
                }
            }
        }
    }

    func prepareSources(for page: WallpaperLibraryPage, query: WallpaperLibraryQueryState) {
        let images = OnlineImageLibrary.shared
        let hasWallhaven = images.snapshot.sourceStatuses[.wallhaven] != nil
        let hasPixiv = images.snapshot.sourceStatuses[.pixiv] != nil
        guard !hasWallhaven || !hasPixiv else { return }
        var sourceQuery = query
        let relations = relationships
        // Only the direct member scan can stop once these missing sources
        // are known; alias and history dependencies keep their original query.
        let isDirectCollection: Bool
        switch page {
        case .playlist, .favorites: isDirectCollection = relations.aliases.isEmpty
        default: isDirectCollection = false
        }
        if isDirectCollection {
            if sourceQuery.providers.isEmpty { sourceQuery.providers = [.wallhaven, .pixiv] }
            else { sourceQuery.providers.formIntersection([.wallhaven, .pixiv]) }
            if hasWallhaven { sourceQuery.providers.remove(.wallhaven) }
            if hasPixiv { sourceQuery.providers.remove(.pixiv) }
            guard !sourceQuery.providers.isEmpty else { return }
        }
        var providers = (try? WallpaperLibraryQuery.requiredProviders(page: page, state: sourceQuery, relationships: relations)) ?? []
        if page == .wallhaven, !hasWallhaven { providers.insert(.wallhaven) }
        if page == .pixiv, !hasPixiv { providers.insert(.pixiv) }
        if !providers.isEmpty { prepareSources(providers) }
    }

    func prepareSources(_ providers: Set<WallpaperProvider>) {
        OnlineImageLibrary.shared.prepareLocal(Set(OnlineImageSource.allCases.filter { providers.contains($0.provider) }))
    }

    init(startup: LibraryCollectionsStartupOutcome, manager: WallpaperManager,
         images: SILService, steam: SteamWorkshopService, pixabay: PixabayService, defaults: UserDefaults) {
        self.manager = manager
        self.defaults = defaults
        self.images = images
        self.steam = steam
        self.pixabay = pixabay
        recoveryMessage = startup.recoveryMessage
        readOnlyRelationships = UserCollectionsSnapshot(revision: 0, resetEpoch: UUID(), playlists: [], members: [], favorites: [], recent: [], aliases: [], locators: [])
        if case .ready(let store, let snapshot) = startup {
            collections = UserCollectionsController(store: store, snapshot: snapshot)
        } else { collections = nil }
        catalog = WallpaperLibraryCatalogController(videoLibrary: manager.videoLibrary, images: images, steam: steam, pixabay: pixabay)
        presentation = WallpaperLibraryPresentation(collections: collections, defaults: defaults)
        // Source rows can be warm while unresolved relationship members wait
        // for their own provider's first completed load.
        _ = presentation.update(catalog: catalog.catalog, relationships: relationships, relationshipsKnown: collections != nil)
        let preferences = WallpaperInterfaceSettings.shared.values
        switch preferences.startupPage {
        case .lastPage: break
        case .videos: presentation.switchPage(.videos)
        case .workshop: presentation.switchPage(.workshop)
        case .favorites: presentation.switchPage(.favorites)
        case .playlist:
            if let id = preferences.startupPlaylist, relationships.playlists.contains(where: { $0.id == id }) {
                presentation.switchPage(.playlist(id))
            }
        }
        // Capture the launch intent before any delayed source publication or
        // first user action can arrive; a lazy first use would capture too late.
        _ = restoration
        installSourcePlaybackBindings()
        installPlaybackBindings()
        PlaybackCommandMultiplexer.shared.pauseSnapshots.map(\.isUserPaused).removeDuplicates()
            .sink { [weak self] in self?.restoration.onUserPauseChanged($0) }.store(in: &subscriptions)
        if let collections {
            catalog.$catalog.combineLatest(collections.$snapshot)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] catalog, relationships in self?.acceptProjection(catalog, relationships: relationships) }
                .store(in: &subscriptions)
        } else {
            catalog.$catalog.receive(on: DispatchQueue.main).sink { [weak self] catalog in
                guard let self else { return }
                self.acceptProjection(catalog, relationships: self.readOnlyRelationships)
            }.store(in: &subscriptions)
        }
    }

    private func acceptProjection(_ catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot) {
        guard presentation.update(catalog: catalog, relationships: relationships, relationshipsKnown: collections != nil) else { return }
        projectionRevision &+= 1
        refreshPlaybackAvailability()
        restoration.updateInitialReadiness(loadedProviders: catalog.loadedProviders,
            existingPlaylists: relationships.playlists, resetEpoch: relationships.resetEpoch,
            relationshipsReady: collections != nil && personalSettingsReady, catalogRevision: catalog.revision)
    }

    func setPersonalSettingsReady(_ ready: Bool) {
        personalSettingsReady = ready
        presentation.setEditingAllowed(ready)
        restoration.updateInitialReadiness(loadedProviders: catalog.catalog.loadedProviders,
            existingPlaylists: relationships.playlists, resetEpoch: relationships.resetEpoch,
            relationshipsReady: collections != nil && ready, catalogRevision: catalog.catalog.revision)
    }

    private func installSourcePlaybackBindings() {
        let onlineImages = OnlineImageLibrary.shared
        let requestPlayback: (WallpaperReference) -> Void = { [weak self] in self?.requestSingle($0) }
        let prepareRestoration: (WallpaperReference) -> (() -> Void)? = { [weak self] in self?.makeExplicitLibraryRestorationReceipt(for: $0) }
        steam.requestLibraryPlayback = requestPlayback
        pixabay.requestLibraryPlayback = requestPlayback
        onlineImages.requestLibraryPlayback = requestPlayback
        steam.prepareExplicitLibraryRestoration = prepareRestoration
        pixabay.prepareExplicitLibraryRestoration = prepareRestoration
        onlineImages.prepareExplicitLibraryRestoration = prepareRestoration
        onlineImages.captureApplyIntent = { [weak self] in
            guard let self else { return { false } }
            let token = ImportedVideoAutoplayGate.shared.claim()
            let epoch = self.manager.playbackIntentEpoch
            return { [weak self] in
                guard let self else { return false }
                return self.manager.playbackIntentEpoch == epoch && ImportedVideoAutoplayGate.shared.isCurrent(token)
            }
        }
        onlineImages.isFileInUse = { [weak self] path in
            guard let self else { return true }
            if self.manager.isLocalSourceFileInUse(path) { return true }
            let target = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let screens = NSScreen.screens
            guard !screens.isEmpty else { return true }
            return screens.contains { screen in
                guard let current = NSWorkspace.shared.desktopImageURL(for: screen) else { return true }
                return current.standardizedFileURL.resolvingSymlinksInPath() == target
            }
        }
    }

    private func installPlaybackBindings() {
        manager.libraryPlaybackPendingChanged = { [weak self] in self?.playbackChanges.send() }
        manager.libraryPlaybackSnapshotProvider = { [weak self] reference, source, cause in
            self?.playbackSnapshot(reference: reference, source: source, cause: cause)
        }
        manager.libraryPlaybackDispatcher = { [weak self] pending in
            guard let self, let content = try? self.playbackContent(for: pending.proposal.entry.reference) else { return false }
            return WallpaperLibraryPlaybackRouting.dispatch(pending, content: content, manager: self.manager,
                workshop: self.steam, pixabay: self.pixabay, images: self.images, relationships: self.relationships)
        }
        manager.libraryPlaybackCommitted = { [weak self] commit in
            guard let self else { return }
            // A provenance receipt can have canonicalized aliases while this
            // immutable ticket was preparing. Refresh its fixed identities
            // before the next scheduling boundary, even if metadata I/O fails.
            self.refreshPlaybackAvailability()
            self.playbackChanges.send()
            self.restoration.onCommitted(commit)
            if commit.shouldRecordRecent { ScreenSaverCoordinator.shared.onDesktopCommitted(commit.reference) }
            guard commit.shouldRecordRecent else { return }
            self.collections?.recordSuccessfulUse(commit.reference,
                locator: (try? self.content(for: commit.reference))?.locator, sequence: commit.ticket.epoch)
        }
        manager.libraryPlaybackStopped = { [weak self] in
            self?.restoration.onStopped()
            self?.onCommittedArtwork?(nil)
            self?.playbackChanges.send()
        }
        manager.libraryPlaybackFailed = { [weak self] in self?.restoration.onFailed($0); self?.playbackChanges.send() }
        manager.libraryPlaybackResetRequested = { [weak self] in self?.restoration.reset() }
        manager.libraryBackingPublished = { [weak self] publication in self?.acceptBacking(publication) }
    }

    func content(for reference: WallpaperReference) throws -> WallpaperContentItem {
        try WallpaperLibraryQuery.resolve(reference, catalog: catalog.catalog, relationships: relationships)
    }

    func playbackSourceTitle(for source: WallpaperPlaybackSequence.Source) -> String? {
        switch source {
        case .page(.playlist(let id)): return relationships.playlists.first { $0.id == id }?.name
        case .page(let page): return page.title()
        case .global: return String(localized: "Library")
        case .single: return nil
        }
    }

    func locatePlayingWallpaper() -> WallpaperReference? {
        guard let session = manager.libraryPlaybackSequence.committed,
              manager.playbackSwitch.committed?.ticket == session.ticket,
              let item = try? content(for: session.reference) else { return nil }
        let library: WallpaperLibraryPage
        switch item.providerReference.provider {
        case .videoLibrary: library = .videos
        case .staticImageLibrary: library = .images
        default: library = .downloads
        }
        if case let .page(page) = session.snapshot.source {
            let sourceExists: Bool
            if case let .playlist(id) = page {
                sourceExists = relationships.playlists.contains { $0.id == id }
            } else { sourceExists = true }
            if sourceExists, presentation.locate(item.reference, on: page, playbackQuery: session.snapshot.sourceQuery) {
                return item.reference
            }
            if page == library { return nil }
        }
        return presentation.locate(item.reference, on: library) ? item.reference : nil
    }

    private func playbackContent(for reference: WallpaperReference) throws -> WallpaperContentItem {
        let projected = try content(for: reference)
        if projected.capabilities.contains(.play) { return projected }
        let immediate: WallpaperContentItem?
        let canonical = projected.reference
        switch canonical.provider {
        case .steamWorkshop: immediate = steam.libraryContentItemForExplicitPlayback(id: canonical.sourceID)
        case .pixabay: immediate = Int(canonical.sourceID).flatMap { id in
            String(id).utf8.elementsEqual(canonical.sourceID.utf8) ? pixabay.libraryContentItemForExplicitPlayback(id: id) : nil
        }
        case .wallhaven, .pixiv: immediate = OnlineImageLibrary.shared.content(for: canonical)
        default: immediate = nil
        }
        guard let immediate else { return projected }
        return try WallpaperLibraryQuery.resolve(reference,
            catalog: WallpaperLibraryCatalog(downloads: [immediate]), relationships: relationships)
    }

    /// Original source buttons request one explicit local item; browsing does
    /// not lend that action a previous page's playlist or change its membership.
    func requestSingle(_ reference: WallpaperReference) {
        do {
            let target = try playbackContent(for: reference)
            let snapshot = try makeSnapshot(source: .single(target.reference), items: [target], query: nil)
            guard manager.requestLibraryPlayback(reference: target.reference, from: snapshot, cause: .userSelection) != nil else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: String(localized: "The wallpaper is currently unavailable. Locate the file or download it again.")])
            }
        } catch { presentation.report(error) }
    }

    func addReferences(_ references: [WallpaperReference], to id: UUID) -> Bool {
        guard !references.isEmpty, let collections,
              collections.snapshot.playlists.contains(where: { $0.id == id }),
              let values = try? WallpaperLibraryQuery.resolve(references, catalog: catalog.catalog, relationships: relationships),
              values.allSatisfy({ $0.capabilities.contains(.organize) }) else { return false }
        let epoch = collections.snapshot.resetEpoch
        Task { @MainActor [weak self] in
            do {
                try await collections.perform(.addMembers(id, values.map(\.organizationItem), Date()), undoName: String(localized: "Add to Playlist"), expectedEpoch: epoch)
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self?.didEditMembers(of: .playlist(id))
            } catch { if collections.snapshot.resetEpoch == epoch { self?.presentation.report(error) } }
        }
        return true
    }

    func isFavorite(_ reference: WallpaperReference) -> Bool {
        guard let canonical = try? WallpaperLibraryQuery.canonicalReferences([reference], relationships: relationships)[reference] else { return false }
        return relationships.favorites.contains { $0.reference == canonical }
    }

    func isPlaying(_ reference: WallpaperReference) -> Bool {
        guard let current = manager.libraryPlaybackSequence.committed,
              manager.playbackSwitch.committed?.ticket == current.ticket,
              let canonical = try? WallpaperLibraryQuery.canonicalReferences([current.reference, reference], relationships: relationships) else { return false }
        return canonical[current.reference] == canonical[reference]
    }

    /// The displayed ordered/filter result is captured only by an explicit
    /// action. Merely navigating to a page never changes a running source.
    func capturePlaybackSnapshot(for reference: WallpaperReference,
        resolvedProjection: (catalogRevision: UInt64, relationshipsRevision: Int64, resetEpoch: UUID, entries: [WallpaperPlaybackSequence.Entry])? = nil
    ) throws -> WallpaperPlaybackSequence.Snapshot {
        let page = presentation.page
        if page.isRemoteBrowse {
            let target = try content(for: reference)
            return try makeSnapshot(source: .single(target.reference), items: [target], query: nil)
        }
        if let resolvedProjection, resolvedProjection.catalogRevision == catalog.catalog.revision,
           resolvedProjection.relationshipsRevision == relationships.revision,
           resolvedProjection.resetEpoch == relationships.resetEpoch {
            return try WallpaperPlaybackSequence.Snapshot(source: .page(page), revision: projectionRevision,
                entries: resolvedProjection.entries, sourceQuery: presentation.queryState)
        }
        // Resolve current facts in display order without copying a second page of cards.
        let references = presentation.queryResult.items.map(\.reference)
        let resolver = try WallpaperLibraryQuery.Resolver(catalog: catalog.catalog, relationships: relationships,
                                                         scope: .references(references))
        let entries = try playbackEntries(for: references[...], resolver: resolver)
        return try WallpaperPlaybackSequence.Snapshot(source: .page(page), revision: projectionRevision,
            entries: entries, sourceQuery: presentation.queryState)
    }

    // Both preparation and a stale receipt rebuild preserve every display position.
    // Leave validation and first-reference deduplication to the snapshot constructor.
    func playbackEntries(for references: ArraySlice<WallpaperReference>,
                         resolver: WallpaperLibraryQuery.Resolver) throws -> [WallpaperPlaybackSequence.Entry] {
        try references.map { reference in
            try resolver.withResolvedItem(reference) { WallpaperPlaybackSequence.Entry.projecting($0, as: $0.reference) }
        }
    }

    func play(_ reference: WallpaperReference, from captured: WallpaperPlaybackSequence.Snapshot? = nil,
              cause: WallpaperPlaybackCause = .userSelection) {
        do {
            let target = try content(for: reference)
            let snapshot = try captured ?? capturePlaybackSnapshot(for: reference)
            // Only a remapped alias needs to distinguish literal from canonical membership.
            let requested = reference == target.reference || snapshot.entries.contains(where: { $0.reference == reference })
                ? reference : target.reference
            guard manager.requestLibraryPlayback(reference: requested, from: snapshot, cause: cause) != nil else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: String(localized: "The wallpaper is currently unavailable. Locate the file or download it again.")])
            }
        } catch { presentation.report(error) }
    }

    private func playbackSnapshot(reference: WallpaperReference?, source: WallpaperPlaybackSequence.Source,
                                  cause: WallpaperPlaybackCause) -> WallpaperPlaybackSequence.Snapshot? {
        do {
            switch source {
            case .single:
                guard let reference else { return nil }
                let item = try playbackContent(for: reference)
                return try makeSnapshot(source: .single(item.reference), items: [item], query: nil)
            case .global:
                let providers = Set(WallpaperProvider.allCases)
                let loaded = catalog.catalog.loadedProviders
                guard loaded == providers else {
                    // Explicit navigation can reach a cold library before any
                    // page has requested the two on-demand local indices.
                    if cause == .manualNavigation, personalSettingsReady, collections?.isResetting != true {
                        prepareSources(providers.subtracting(loaded))
                    }
                    return nil
                }
                let entries: [WallpaperPlaybackSequence.Entry] = try WallpaperLibraryQuery.project(
                    pages: [.videos, .images, .downloads], state: .init(), catalog: catalog.catalog,
                    relationships: relationships) { entries, rows in
                        for index in rows.indices {
                            entries.append(.projecting(rows[index], as: rows[index].reference))
                        }
                    }
                return try WallpaperPlaybackSequence.Snapshot(source: .global, revision: projectionRevision, entries: entries)
            case .page(let page):
                let query: WallpaperLibraryQueryState
                if cause == .userSelection, presentation.page == page { query = presentation.queryState }
                else if let session = manager.libraryPlaybackSequence.committed, session.snapshot.source == source,
                        let captured = session.snapshot.sourceQuery { query = captured }
                else { return nil }
                return try pagePlaybackSnapshot(page, query: query)
            }
        } catch { presentation.report(error); return nil }
    }

    private func restorationSnapshot(for source: WallpaperLibraryPlaybackRestoration.ProjectedSource) throws
        -> WallpaperPlaybackSequence.Snapshot? {
        switch source {
        case let .page(page, query): return try pagePlaybackSnapshot(page, query: query)
        case .global: return playbackSnapshot(reference: nil, source: .global, cause: .restore)
        }
    }

    private func pagePlaybackSnapshot(_ page: WallpaperLibraryPage, query: WallpaperLibraryQueryState) throws
        -> WallpaperPlaybackSequence.Snapshot {
        let values = try WallpaperLibraryQuery.project(page: page, state: query, catalog: catalog.catalog,
                                                       relationships: relationships).items
        return try makeSnapshot(source: .page(page), items: values, query: query)
    }

    private func makeSnapshot(source: WallpaperPlaybackSequence.Source, items: [WallpaperContentItem],
                              query: WallpaperLibraryQueryState?, preserving original: WallpaperPlaybackSequence.Snapshot? = nil,
                              preferredReference: WallpaperReference? = nil) throws -> WallpaperPlaybackSequence.Snapshot {
        guard let original else {
            let entries = items.indices.map { WallpaperPlaybackSequence.Entry.projecting(items[$0], as: items[$0].reference) }
            return try WallpaperPlaybackSequence.Snapshot(source: source, revision: projectionRevision,
                entries: entries, sourceQuery: query)
        }
        var stableReferences: [WallpaperReference: WallpaperReference] = [:]
        // Only aliases can collapse captured identities. Keep the first
        // literal unless this ticket's own reference appears in the capture.
        let aliases = relationships.aliases
        if !aliases.isEmpty {
            let resolver = try WallpaperLibraryQuery.Resolver(aliases: aliases)
            for entry in original.entries {
                let resolved = try resolver.canonical(entry.reference)
                if stableReferences[resolved] == nil || entry.reference == preferredReference {
                    stableReferences[resolved] = entry.reference
                }
            }
        }
        let loadedProviders = catalog.catalog.loadedProviders
        lazy var previousEntries = Dictionary(original.entries.lazy.map { ($0.reference, $0) },
                                              uniquingKeysWith: { _, latest in latest })
        var entries: [WallpaperPlaybackSequence.Entry] = []
        entries.reserveCapacity(items.count)
        for index in items.indices {
            let reference = stableReferences[items[index].reference] ?? items[index].reference
            if !items[index].publishedAvailability.isAvailable,
               !loadedProviders.contains(items[index].providerReference.provider) {
                // An unloaded provider cannot invalidate a previously accepted entry.
                if original.entries.indices.contains(index), original.entries[index].reference == reference {
                    entries.append(original.entries[index])
                    continue
                }
                if let previous = previousEntries[reference] {
                    entries.append(previous)
                    continue
                }
            }
            entries.append(.projecting(items[index], as: reference))
        }
        return try WallpaperPlaybackSequence.Snapshot(source: source, revision: projectionRevision,
            entries: entries, sourceQuery: query, previous: original)
    }

    private var capturedPlaybackSources: [(snapshot: WallpaperPlaybackSequence.Snapshot, ticket: PlaybackSwitchTicket, reference: WallpaperReference)] {
        var result: [(WallpaperPlaybackSequence.Snapshot, PlaybackSwitchTicket, WallpaperReference)] = []
        if let committed = manager.libraryPlaybackSequence.committed { result.append((committed.snapshot, committed.ticket, committed.reference)) }
        if let pending = manager.libraryPlaybackSequence.pending { result.append((pending.proposal.snapshot, pending.ticket, pending.proposal.entry.reference)) }
        return result
    }

    // A Snapshot contains distinct references. A complete positional match
    // in the only populated source rules out duplicates and competing owners.
    private func alignedRows(for original: WallpaperPlaybackSequence.Snapshot, in current: WallpaperLibraryCatalog,
                             withoutAliases: Bool) -> [WallpaperContentItem]? {
        guard withoutAliases, !original.entries.isEmpty,
              original.entries.count == current.videos.count + current.images.count + current.downloads.count else { return nil }
        for rows in [current.videos, current.images, current.downloads] where rows.count == original.entries.count {
            let last = rows.count - 1
            guard rows[last].reference == original.entries[last].reference else { return nil }
            for index in rows.indices.dropLast() where rows[index].reference != original.entries[index].reference { return nil }
            return rows
        }
        return nil
    }

    private func refreshPlaybackAvailability() {
        let generation = manager.libraryPlaybackSequence.rotationGeneration
        let sources = capturedPlaybackSources
        let first = sources.first?.snapshot.entries ?? []
        let second = sources.count == 2 ? sources[1].snapshot.entries : []
        let sharesEntries = first.count > 1 && first.span.isIdentical(to: second.span)
        // Only hold this receipt until both tickets are processed. Artwork
        // and Manager callbacks may replace a source before the second read.
        var previous: (catalog: WallpaperLibraryCatalog, aliases: [WallpaperReferenceAlias],
                       locators: [WallpaperReferenceLocator], cards: [WallpaperContentItem])?
        for (offset, captured) in sources.enumerated() {
            let original = captured.snapshot
            let live = catalog.catalog, relations = relationships
            do {
                let current: [WallpaperContentItem]
                if let previous, live.videos.span.isIdentical(to: previous.catalog.videos.span),
                   live.images.span.isIdentical(to: previous.catalog.images.span),
                   live.downloads.span.isIdentical(to: previous.catalog.downloads.span),
                   relations.aliases.span.isIdentical(to: previous.aliases.span),
                   relations.locators.span.isIdentical(to: previous.locators.span) {
                    current = previous.cards
                } else {
                    current = try alignedRows(for: original, in: live, withoutAliases: relations.aliases.isEmpty)
                        ?? WallpaperLibraryQuery.resolve(original.entries.map(\.reference), catalog: live, relationships: relations)
                    if sharesEntries, offset == 0 {
                        previous = (live, relations.aliases, relations.locators, current)
                    }
                }
                if let onCommittedArtwork, captured.ticket == manager.playbackSwitch.committed?.ticket {
                    let index = original.entries.firstIndex { $0.reference == captured.reference }
                    onCommittedArtwork(index.map { current[$0] } ?? (try? content(for: captured.reference)))
                }
                let updated = try makeSnapshot(source: original.source, items: current, query: original.sourceQuery,
                    preserving: original, preferredReference: captured.reference)
                manager.updateLibraryPlaybackSource(updated, reason: .availability, targetTicket: captured.ticket)
            } catch { presentation.report(error) }
        }
        if manager.libraryPlaybackSequence.rotationGeneration != generation { playbackChanges.send() }
    }

    /// Explicit organization commands call this after their transaction. Recent
    /// success publications themselves never reorder a running recent snapshot.
    func didEditMembers(of page: WallpaperLibraryPage, deleted: Bool = false) {
        let generation = manager.libraryPlaybackSequence.rotationGeneration
        let source = WallpaperPlaybackSequence.Source.page(page)
        let sources = capturedPlaybackSources
        var projected: (catalogRevision: UInt64, relationshipsRevision: Int64, epoch: UUID, items: [WallpaperContentItem])?
        for (index, captured) in sources.enumerated() where captured.snapshot.source == source {
            let original = captured.snapshot
            if deleted {
                manager.updateLibraryPlaybackSource(original.atRevision(projectionRevision), reason: .sourceDeleted, targetTicket: captured.ticket)
                continue
            }
            do {
                guard let query = original.sourceQuery else { continue }
                let live = catalog.catalog, relations = relationships
                let items: [WallpaperContentItem]
                if let projected, projected.catalogRevision == live.revision,
                   projected.relationshipsRevision == relations.revision, projected.epoch == relations.resetEpoch {
                    items = projected.items
                } else {
                    items = try WallpaperLibraryQuery.project(page: page, state: query, catalog: live, relationships: relations).items
                }
                let updated = try makeSnapshot(source: source, items: items, query: query, preserving: original, preferredReference: captured.reference)
                // Share only the successful catalog projection between matching
                // tickets. Keep locale-dependent queries and per-ticket entries separate.
                if index == 0, sources.count == 2, sources[1].snapshot.source == source,
                   query.search.isEmpty, WallpaperLibraryQuery.resolvedSort(page: page, state: query).sort != .name,
                   sources[1].snapshot.sourceQuery == query {
                    projected = (live.revision, relations.revision, relations.resetEpoch, items)
                }
                manager.updateLibraryPlaybackSource(updated, reason: .explicitMembers, targetTicket: captured.ticket)
            } catch { presentation.report(error) }
        }
        if manager.libraryPlaybackSequence.rotationGeneration != generation { playbackChanges.send() }
    }

    func didRestoreOrganization() {
        let snapshots = [manager.libraryPlaybackSequence.committed?.snapshot,
                         manager.libraryPlaybackSequence.pending?.proposal.snapshot].compactMap { $0 }
        var visited = Set<WallpaperLibraryPage>()
        for snapshot in snapshots {
            guard case .page(let page) = snapshot.source, visited.insert(page).inserted else { continue }
            let deleted: Bool
            if case .playlist(let id) = page { deleted = !relationships.playlists.contains { $0.id == id } }
            else { deleted = false }
            didEditMembers(of: page, deleted: deleted)
        }
    }

    private func acceptBacking(_ publication: WallpaperContentBackingPublication) {
        guard let collections, !collections.isResetting, let alias = publication.alias else { return }
        let epoch = collections.snapshot.resetEpoch
        Task { @MainActor [weak self, weak collections] in
            guard let self, let collections, !collections.isResetting, collections.snapshot.resetEpoch == epoch else { return }
            do {
                let canonical = try WallpaperLibraryQuery.canonicalReferences([alias.alias, alias.canonical],
                    relationships: collections.snapshot)
                guard let previous = canonical[alias.alias], previous == alias.alias || previous == alias.canonical,
                      canonical[alias.canonical] == alias.canonical else { throw UserCollectionsError.organizationConflict }
                if previous == alias.canonical { return }
                _ = try await collections.perform(.linkAlias(alias, Date()), expectedEpoch: epoch)
            } catch {
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self.presentation.report(error)
            }
        }
    }

    func flush() async -> String? { await collections?.flush() }
}
