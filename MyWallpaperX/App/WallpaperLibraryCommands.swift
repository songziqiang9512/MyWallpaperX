import AppKit
import Combine

/// Fixed-reference product commands shared by toolbar, card, menu and Inspector.
/// The existing services still own imports, files, downloads and runtime output.
@MainActor final class WallpaperLibraryCommands {
    let workspace: WallpaperLibraryWorkspace
    let manager: WallpaperManager
    let images: SILService
    let steam: SteamWorkshopService
    let pixabay: PixabayService
    let hostWindow: () -> NSWindow?
    private var browseSelectionOrder: [WallpaperLibraryPage: () -> [WallpaperReference]] = [:]
    var onInspect: ((WallpaperContentItem, Bool) -> Void)?
    var onPreview: ((WallpaperContentItem, Bool) -> Void)?
    var onAddWallpapers: ((UUID) -> Void)?
    var onCloseInspector: (() -> Void)?
    private(set) var relationshipUndo: WallpaperLibraryRelationshipUndo?
    private(set) var playlists: PlaylistOrganizationActions?
    private lazy var imports = WallpaperLibraryImportCoordinator(workspace: workspace, manager: manager, images: images, hostWindow: hostWindow)

    init(workspace: WallpaperLibraryWorkspace, manager: WallpaperManager, images: SILService,
         steam: SteamWorkshopService, pixabay: PixabayService, hostWindow: @escaping () -> NSWindow?) {
        self.workspace = workspace; self.manager = manager; self.images = images
        self.steam = steam; self.pixabay = pixabay; self.hostWindow = hostWindow
        if let collections = workspace.collections {
            relationshipUndo = WallpaperLibraryRelationshipUndo(collections: collections,
                report: { [weak workspace] in workspace?.presentation.report($0) }, didRestore: { [weak workspace] in
                    guard let workspace else { return }
                    workspace.didRestoreOrganization()
                })
            let actions = PlaylistOrganizationActions(collections: collections, hostWindow: hostWindow)
            actions.onOpen = { [weak workspace] id in _ = workspace?.presentation.switchPage(.playlist(id)) }
            actions.onDidEdit = { [weak workspace] id, deleted in workspace?.didEditMembers(of: .playlist(id), deleted: deleted) }
            playlists = actions
        }
    }

    var selection: [WallpaperContentItem] {
        let state = workspace.presentation.selectionState
        guard !state.references.isEmpty else { return [] }
        let remote = workspace.presentation.page.isRemoteBrowse
        let rows = remote ? workspace.catalog.catalog.downloads : workspace.presentation.queryResult.items
        // A remote action needs exactly as many matching published rows as selected IDs.
        if remote, state.references.count >= rows.count {
            guard state.references.count == rows.count else { return [] }
            return rows.indices.allSatisfy { state.references.contains(rows[$0].providerReference) } ? rows : []
        }
        let only = state.references.count == 1 ? state.references.first : nil
        var selected: [WallpaperContentItem] = []
        if !remote { selected.reserveCapacity(min(rows.count, state.references.count)) }
        for index in rows.indices {
            let reference = remote ? rows[index].providerReference : rows[index].reference
            let matches = only.map { $0 == reference } ?? state.references.contains(reference)
            if matches { selected.append(rows[index]) }
        }
        return !remote || selected.count == state.references.count ? selected : []
    }
    var canOrganize: Bool { workspace.presentation.canEditCollections && relationshipUndo?.undoManager.isApplyingTransaction != true }
    var availabilityChanges: AnyPublisher<Void, Never> {
        relationshipUndo?.undoManager.applyingChanges.eraseToAnyPublisher()
            ?? Empty<Void, Never>(completeImmediately: false).eraseToAnyPublisher()
    }
    var canImport: Bool { canOrganize && WallpaperLibraryImportCoordinator.permitsImport(to: workspace.presentation.page) }
    var canToggleSelection: Bool { workspace.presentation.page != .playlists }
    var canFavorite: Bool { favoriteActionState.canExecute }
    var favoriteActionState: WallpaperLibraryFavoriteActionState { favoriteActionState(for: selection) }

    func favoriteActionState(for items: [WallpaperContentItem]) -> WallpaperLibraryFavoriteActionState {
        guard !items.isEmpty, let allFavorite = try? allFavorites(items) else { return .unavailable }
        return .init(canEdit: canOrganize, hasItems: true, allFavorite: allFavorite,
            allOrganizable: items.allSatisfy { $0.capabilities.contains(.organize) })
    }

    private func allFavorites(_ items: [WallpaperContentItem]) throws -> Bool {
        let relationships = workspace.relationships
        if relationships.aliases.isEmpty && relationships.favorites.isEmpty { return false }
        let resolver = try WallpaperLibraryQuery.Resolver(aliases: relationships.aliases)
        // A single heart needs one answer, not a card projection for every favorite.
        if items.count == 1 {
            let target = try resolver.canonical(items[0].reference)
            var found = false
            for favorite in relationships.favorites where try resolver.canonical(favorite.reference) == target {
                if relationships.aliases.isEmpty { return true }
                found = true
            }
            return found
        }
        // Even after a hit or a miss, a later alias cycle must disable the command.
        var favorites = Set<WallpaperReference>(minimumCapacity: relationships.favorites.count)
        for favorite in relationships.favorites { favorites.insert(try resolver.canonical(favorite.reference)) }
        var all = true
        for index in items.indices where try !favorites.contains(resolver.canonical(items[index].reference)) {
            if relationships.aliases.isEmpty { return false }
            all = false
        }
        return all
    }

    func makeFavoriteAction(_ references: [WallpaperReference]? = nil,
                            resolved: (items: [WallpaperContentItem], state: WallpaperLibraryFavoriteActionState)? = nil,
                            tracksSelection: Bool = true) -> (() -> Void)? {
        guard let items = resolved?.items ?? resolveSelection(references) else { return nil }
        let action = resolved?.state ?? favoriteActionState(for: items)
        guard action.canExecute else { return nil }
        let fixed = items.map(\.reference), page = workspace.presentation.page
        let epoch = workspace.relationships.resetEpoch, sessionID = workspace.presentation.selectionState.sessionID
        return { [weak self] in
            guard let self, self.workspace.presentation.page == page,
                  self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.selectionState.sessionID == sessionID else { return }
            self.toggleFavorite(fixed, expectingRemoval: action.isRemoving, tracksSelection: tracksSelection)
        }
    }

    /// Capture the meaning when a control/menu is rendered. A delayed Stop
    /// never turns into Play or borrows a later ticket for the same reference.
    func makePrimaryAction(for content: WallpaperContentItem,
                           from capturedSource: WallpaperPlaybackSequence.Snapshot? = nil,
                           renderedPlaying: Bool? = nil, renderedTicket: PlaybackSwitchTicket? = nil) -> (() -> Void)? {
        if renderedPlaying ?? workspace.isPlaying(content.reference),
           let ticket = renderedPlaying == nil ? manager.playbackSwitch.committed?.ticket : renderedTicket {
            return { [weak self] in self?.stop(content.reference, expectedTicket: ticket) }
        }
        if let apply = makeApplyAction(for: content, from: capturedSource) { return apply }
        if canOrganize, WallpaperLibraryImportCoordinator.canRelocate(content, relationships: workspace.relationships) {
            let reference = content.reference, epoch = workspace.relationships.resetEpoch
            let page = workspace.presentation.page
            return { [weak self] in
                guard let self, self.workspace.relationships.resetEpoch == epoch,
                      self.workspace.presentation.page == page, self.canOrganize else { return }
                self.imports.chooseReplacement(for: reference)
            }
        }
        return WallpaperLibraryDownloadRecovery.makePrimaryAction(for: content, workspace: workspace, steam: steam, pixabay: pixabay)
    }

    func makeApplyAction(for content: WallpaperContentItem,
                         from capturedSource: WallpaperPlaybackSequence.Snapshot? = nil) -> (() -> Void)? {
        guard content.capabilities.contains(.play),
              let source = capturedSource ?? (try? workspace.capturePlaybackSnapshot(for: content.reference)) else { return nil }
        return { [weak self] in self?.workspace.play(content.reference, from: source) }
    }

    func stop(_ reference: WallpaperReference, expectedTicket: PlaybackSwitchTicket) {
        guard workspace.isPlaying(reference), manager.playbackSwitch.committed?.ticket == expectedTicket,
              manager.libraryPlaybackSequence.committed?.ticket == expectedTicket else { return }
        manager.stopCurrentPlayback()
    }

    func playDisplayed(random: Bool = false) {
        let result = workspace.presentation.queryResult
        let items = result.items
        let chosen: Int?
        func firstPlayable() -> Int? { items.indices.first { items[$0].capabilities.contains(.play) } }
        if random {
            let committed = manager.libraryPlaybackSequence.committed?.reference
            let requested = manager.libraryPlaybackSequence.pending?.proposal.entry.reference
            let identities = try? WallpaperLibraryQuery.canonicalReferences(Set([committed, requested].compactMap { $0 }),
                relationships: workspace.relationships)
            let current = committed.map { identities?[$0] ?? $0 }
            let pending = requested.map { identities?[$0] ?? $0 }
            chosen = Self.randomDisplayedIndex(items, playableCount: result.playlistPlayableCount,
                current: current, pending: pending, choose: Int.random(in:)) ?? firstPlayable()
        } else {
            chosen = firstPlayable()
        }
        guard let chosen else { return }
        let reference = items[chosen].reference
        if random { manager.setRandomPlaybackEnabled(true) }
        workspace.play(reference)
    }

    nonisolated static func randomDisplayedIndex(_ items: [WallpaperContentItem], playableCount: Int,
                                                 current: WallpaperReference?, pending: WallpaperReference?,
                                                 choose: (Range<Int>) -> Int) -> Int? {
        guard !items.isEmpty else { return nil }
        // A dense accepted playlist usually needs one card lookup. Sparse
        // and uncounted pages keep the original single draw from the pool.
        if items.count >= 64, playableCount >= items.count - (items.count - 1) / 4 {
            let probe = choose(items.indices)
            if items[probe].capabilities.contains(.play), items[probe].reference != current,
               pending == nil || items[probe].reference != pending { return probe }
        }
        // Preserve every eligible display position, including duplicate refs.
        let alternatives = items.indices.filter {
            items[$0].capabilities.contains(.play) && items[$0].reference != current
        }
        let fresh = pending == nil ? alternatives : alternatives.filter { items[$0].reference != pending }
        let eligible = fresh.isEmpty ? alternatives : fresh
        return eligible.isEmpty ? nil : eligible[choose(eligible.indices)]
    }

    func toggleSelectionMode() {
        guard canToggleSelection else { return }
        let selecting = !workspace.presentation.selectionState.isSelecting
        _ = workspace.presentation.setSelection([], isSelecting: selecting)
        onCloseInspector?()
    }

    func selectAll() {
        guard canToggleSelection, !workspace.presentation.page.isRemoteBrowse else { return }
        let refs = Set(workspace.presentation.queryResult.items.map(\.reference))
        _ = workspace.presentation.setSelection(refs, focused: workspace.presentation.queryResult.items.first?.reference, isSelecting: true)
    }

    func browseSelectionMenu(for page: WallpaperLibraryPage, order: @escaping () -> [WallpaperReference]) -> () -> NSMenu? {
        browseSelectionOrder[page] = order
        return { [weak self] in
            guard let self, workspace.presentation.page == page, workspace.presentation.selectionState.isSelecting else { return nil }
            return makeBrowseSelectionMenu()
        }
    }

    private func makeBrowseSelectionMenu() -> NSMenu {
        let menu = NSMenu()
        let page = workspace.presentation.page, session = workspace.presentation.selectionState.sessionID
        let items = selection
        let favorite = favoriteActionState(for: items)
        if let action = makeFavoriteAction(resolved: (items, favorite)) {
            menu.addItem(ActionMenuItem(title: favorite.title, symbol: favorite.isRemoving ? "heart.fill" : "heart", handler: action))
        }
        if items.allSatisfy({ $0.capabilities.contains(.organize) }),
           let playlists = makePlaylistMenu(items.map(\.reference)) {
            let item = NSMenuItem(title: String(localized: "Add to Playlist"), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: WallpaperLibrarySymbols.playlist, accessibilityDescription: nil)
            item.submenu = playlists
            menu.addItem(item)
        }
        menu.addItem(ActionMenuItem(title: String(localized: "Done"), symbol: "checkmark") { [weak self] in self?.toggleSelectionMode() })
        menu.requireAppActionPermission { [weak self] in
            guard let self, workspace.presentation.page == page,
                  workspace.presentation.selectionState.sessionID == session else { return false }
            return WallpaperLibrarySheetPresentation.permitsInput(in: hostWindow())
        }
        return menu
    }

    func toggleFavorite(_ references: [WallpaperReference]? = nil, expectingRemoval: Bool? = nil, tracksSelection: Bool = true) {
        guard canOrganize, let collections = workspace.collections else { return }
        guard let items = resolveSelection(references) else { return }
        let action = favoriteActionState(for: items)
        guard action.canExecute, expectingRemoval == nil || expectingRemoval == action.isRemoving else { return }
        let enabled = !action.isRemoving
        perform(items.map { .setFavorite($0.organizationItem, enabled, Date()) }, name: enabled ? String(localized: "Favorite") : String(localized: "Unfavorite"),
                page: .favorites, collections: collections, selectedReferences: tracksSelection ? Set(items.map(\.reference)) : [])
    }

    private func resolveSelection(_ references: [WallpaperReference]?) -> [WallpaperContentItem]? {
        let references = references ?? selection.map(\.reference)
        guard !references.isEmpty else { return [] }
        do { return try WallpaperLibraryQuery.resolve(references, catalog: workspace.catalog.catalog, relationships: workspace.relationships) }
        catch { workspace.presentation.report(error); return nil }
    }

    func choosePlaylist(_ references: [WallpaperReference]? = nil, anchor: NSView? = nil, tracksSelection: Bool = true) {
        guard let menu = makePlaylistMenu(references, tracksSelection: tracksSelection) else { return }
        if let anchor { ToolbarMenu.popUp(anchor: anchor, menu: menu) }
        else if let view = hostWindow()?.contentView { menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view) }
    }

    func makePlaylistMenu(_ references: [WallpaperReference]? = nil, permitsAction: (() -> Bool)? = nil,
                          tracksSelection: Bool = true) -> NSMenu? {
        let requested = references ?? selection.map(\.reference)
        let ordered = requested.count > 1 ? browseSelectionOrder[workspace.presentation.page]?() : nil
        let resolved = ordered.flatMap { Set($0) == Set(requested) ? $0 : nil } ?? requested
        guard canOrganize, let items = resolveSelection(resolved), !items.isEmpty,
              items.allSatisfy({ $0.capabilities.contains(.organize) }), permitsAction?() != false else { return nil }
        let menu = NSMenu()
        let epoch = workspace.relationships.resetEpoch
        let page = workspace.presentation.page, session = workspace.presentation.selectionState.sessionID
        menu.autoenablesItems = false
        for list in workspace.relationships.playlists.sorted(by: { $0.sidebarRank < $1.sidebarRank }) {
            menu.addItem(ActionMenuItem(title: list.name, symbol: WallpaperLibrarySymbols.playlist) { [weak self] in
                guard permitsAction?() != false, let self, self.canOrganize, self.workspace.relationships.resetEpoch == epoch,
                      self.workspace.presentation.page == page, self.workspace.presentation.selectionState.sessionID == session,
                      let current = self.resolveSelection(items.map(\.reference)) else { return }
                guard current.count == items.count, current.allSatisfy({ $0.capabilities.contains(.organize) }) else { return }
                let receipt = tracksSelection ? self.workspace.presentation.beginOrganizationOperation(Set(current.map(\.reference))) : nil
                self.playlists?.add(current.map(\.organizationItem), to: list.id) { [weak self] in
                    self?.workspace.presentation.completeOrganizationOperation(receipt, succeeded: true)
                }
            })
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ActionMenuItem(title: String(localized: "New Playlist…"), symbol: "plus") { [weak self] in
            guard permitsAction?() != false, let self, self.canOrganize, self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.page == page, self.workspace.presentation.selectionState.sessionID == session,
                  let current = self.resolveSelection(items.map(\.reference)) else { return }
            guard current.count == items.count, current.allSatisfy({ $0.capabilities.contains(.organize) }) else { return }
            let receipt = tracksSelection ? self.workspace.presentation.beginOrganizationOperation(Set(current.map(\.reference))) : nil
            self.playlists?.create(members: current.map(\.organizationItem)) { [weak self] in
                self?.workspace.presentation.completeOrganizationOperation(receipt, succeeded: true)
            }
        })
        return menu
    }

    func makeRecentMenu(for target: WallpaperLibraryPage? = nil) -> NSMenu? {
        guard (target ?? workspace.presentation.page) == .recent else { return nil }
        let epoch = workspace.relationships.resetEpoch, page = workspace.presentation.page
        let menu = NSMenu()
        let item = ActionMenuItem(title: String(localized: "Clear Recent…"), symbol: "clock.badge.xmark") { [weak self] in
            guard let self, self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.page == page else { return }
            self.clearRecent()
        }
        item.isEnabled = canOrganize && !workspace.relationships.recent.isEmpty
        menu.autoenablesItems = false
        menu.addItem(item)
        return menu
    }

    private func clearRecent() {
        guard canOrganize, let collections = workspace.collections, !workspace.relationships.recent.isEmpty else { return }
        let epoch = workspace.relationships.resetEpoch
        let page = workspace.presentation.page, session = workspace.presentation.selectionState.sessionID
        let selected = page == .recent ? workspace.presentation.selectionState.references : []
        let alert = makeAppAlert(title: String(localized: "Clear Recent?"), message: String(localized: "Only playback history is cleared. Original wallpapers, playlists and favorites are kept."),
            style: .warning, buttons: [String(localized: "Clear Recent"), String(localized: "Cancel")])
        presentAppAlert(alert, in: hostWindow()) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, self.canOrganize,
                  self.workspace.relationships.resetEpoch == epoch, self.workspace.presentation.page == page,
                  self.workspace.presentation.selectionState.sessionID == session else { return }
            self.perform([.clearRecent], name: nil, page: .recent, collections: collections,
                selectedReferences: selected)
        }
    }

    func importFiles(_ urls: [URL]? = nil) {
        guard canImport else { return }
        let page = workspace.presentation.page
        if let urls { imports.importFiles(urls, to: page) }
        else { imports.chooseFiles(to: page) }
    }

    func inspectSelection() { if selection.count == 1, let item = selection.first { onInspect?(item, true) } }
    func previewSelection() { if selection.count == 1, let item = selection.first { onPreview?(item, true) } }
    func reveal(_ items: [WallpaperContentItem]? = nil) {
        let urls = (items ?? selection).filter { $0.capabilities.contains(.reveal) }.compactMap { $0.locator.path.map { URL(fileURLWithPath: $0) } }
        if !urls.isEmpty { FinderRevealCoordinator.shared.reveal(urls) }
    }

    /// The browser exposes a real way back for retained local downloads. This
    /// action neither downloads again nor starts playback.
    func makeRestoreLibraryAction(for content: WallpaperContentItem) -> (() -> Void)? {
        let isDownload = content.reference.provider != .videoLibrary && content.reference.provider != .staticImageLibrary
            || content.providerReference.provider != .videoLibrary && content.providerReference.provider != .staticImageLibrary
        guard canOrganize, content.publishedAvailability == .available,
              let revisions = try? workspace.libraryHideRevisions(for: [content.reference], downloads: isDownload),
              let revision = revisions[content.reference],
              let restore = Self.makeExplicitLibraryRestorationReceipt(for: content.reference, in: workspace, downloads: isDownload) else { return nil }
        let page = workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        let session = workspace.presentation.selectionState.sessionID
        return { [weak self] in
            guard let self, self.canOrganize, self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.page == page, self.workspace.presentation.selectionState.sessionID == session,
                  let current = try? self.workspace.content(for: content.reference), current.reference == content.reference,
                  current.publishedAvailability == .available,
                  let latest = try? self.workspace.libraryHideRevisions(for: [content.reference], downloads: isDownload),
                  latest[content.reference] == revision else { return }
            restore()
        }
    }

    /// Runtime download retries may outlive any main window. The Catalog owns
    /// their session hides; local source-page hides remain in the Store.
    static func makeExplicitLibraryRestorationReceipt(for reference: WallpaperReference,
                                                       in workspace: WallpaperLibraryWorkspace, downloads: Bool? = nil) -> (() -> Void)? {
        let isDownload = downloads ?? (reference.provider != .videoLibrary && reference.provider != .staticImageLibrary)
        guard workspace.presentation.canEditCollections, let collections = workspace.collections,
              let revisions = try? workspace.libraryHideRevisions(for: [reference], downloads: isDownload) else { return nil }
        let epoch = collections.snapshot.resetEpoch, expected = revisions[reference]
        return { [weak workspace, collections] in
            guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            if isDownload {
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

    var removalTitle: String { removalTitle(for: workspace.presentation.page) }
    private func removalTitle(for page: WallpaperLibraryPage) -> String {
        switch page {
        case .playlist: return String(localized: "Remove from Playlist")
        case .favorites: return String(localized: "Unfavorite")
        case .recent: return String(localized: "Remove from Recent")
        case .downloads: return String(localized: "Remove from My Downloads")
        default: return String(localized: "Remove from Library")
        }
    }

    func remove(_ items: [WallpaperContentItem]? = nil, from fixedPage: WallpaperLibraryPage? = nil) {
        guard canOrganize else { return }
        let fixed = items ?? selection
        guard !fixed.isEmpty else { return }
        let page = fixedPage ?? workspace.presentation.page, epoch = workspace.relationships.resetEpoch
        guard page == workspace.presentation.page, !page.isRemoteBrowse, page != .playlists else { return }
        let session = workspace.presentation.selectionState.sessionID
        let receipt = workspace.presentation.beginRemoval(Set(fixed.map(\.reference)), from: page)
        let title = removalTitle(for: page)
        let scope: String
        switch page {
        case .favorites: scope = String(localized: "Removes the favorite mark and recent history. Source files and other playlists are kept.")
        case .recent: scope = String(localized: "Removes only the playback record. Source files and other playlists are kept.")
        case .playlist: scope = String(localized: "Removes this item from the playlist and from recent history. Source files and other playlists are kept.")
        case .downloads: scope = String(localized: "Removes the download and recent history. Source files and other playlists are kept.")
        default: scope = String(localized: "Removes the library item and recent history. Source files and other playlists are kept.")
        }
        let saver = ScreenSaverIntegration.shared.configuration?.content
        let retainedSaver = fixed.contains { $0.reference.storageKey == saver?.sourceIdentity }
        let message = scope + "\n\n" + String(localized: "Checking this deletes the source file and removes it from all lists. This cannot be undone.")
            + (retainedSaver ? String(localized: "\nThe saved screen saver copy is kept; you can remove it in Lock Screen & Screen Saver.") : "")
        let alert = makeAppAlert(title: String(localized: "\(title) — \(fixed.count) items?"), message: message, style: .warning, buttons: [String(localized: "Remove"), String(localized: "Cancel")])
        alert.showsSuppressionButton = true
        let deleteFiles = alert.suppressionButton!
        deleteFiles.title = String(localized: "Delete source files from disk")
        deleteFiles.state = .off
        deleteFiles.sizeToFit()
        deleteFiles.alignment = .left
        presentAppAlert(alert, in: hostWindow()) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn,
                  self.canOrganize, self.workspace.relationships.resetEpoch == epoch,
                  self.workspace.presentation.page == page,
                  self.workspace.presentation.selectionState.sessionID == session else {
                self.workspace.presentation.completeRemoval(receipt, succeeded: [])
                return
            }
            self.removeConfirmed(fixed, page: page, receipt: receipt, epoch: epoch, deleteSourceFiles: deleteFiles.state == .on)
        }
    }

    private func removeConfirmed(_ items: [WallpaperContentItem], page: WallpaperLibraryPage,
                                 receipt: WallpaperLibrarySelectionReceipt?, epoch: UUID, deleteSourceFiles: Bool) {
        guard let collections = workspace.collections else { return }
        Task { @MainActor [weak self] in
            guard let self, collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            let physical = deleteSourceFiles ? await self.deleteSourceFiles(items, epoch: epoch) : nil
            // Started file I/O cannot be rolled back by a later reset. Refresh
            // current source truth even when its old selection receipt is revoked.
            if deleteSourceFiles { self.workspace.catalog.refreshAvailability() }
            guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
            let succeeded = physical.map { Set($0.items.filter { $0.succeeded || $0.sourceFileDeleted }.map(\.reference)) }
                ?? Set(items.map(\.reference))
            let accepted = items.filter { succeeded.contains($0.reference) }
            var commands: [UserCollectionsCommand] = []
            var undoName: String?
            if deleteSourceFiles {
                commands = [.removeDeletedSources(accepted.map(\.reference), Date())]
            } else {
                switch page {
                case .playlist(let id):
                    commands = [.removeMembers(id, accepted.map(\.reference), Date())]
                    undoName = String(localized: "Remove from Playlist")
                case .favorites:
                    commands = accepted.map { .setFavorite($0.organizationItem, false, Date()) }
                    undoName = String(localized: "Unfavorite")
                case .recent, .videos, .images, .downloads: break
                default: self.workspace.presentation.completeRemoval(receipt, succeeded: []); return
                }
                if page == .videos || page == .images {
                    commands.append(.setLibraryExcluded(accepted.map(\.reference), true))
                }
                commands.append(.removeRecent(accepted.map(\.reference)))
            }
            do {
                if !accepted.isEmpty {
                    try await collections.perform(commands, undoName: deleteSourceFiles ? nil : undoName, expectedEpoch: epoch)
                }
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                let hiddenDownloads = page == .downloads ? succeeded
                    : Set(physical?.items.filter { $0.sourceFileDeleted && !$0.succeeded }.map(\.reference) ?? [])
                if !hiddenDownloads.isEmpty { self.workspace.catalog.hideDownloads(hiddenDownloads) }
                self.workspace.presentation.completeRemoval(receipt, succeeded: succeeded)
                if deleteSourceFiles { self.workspace.didRestoreOrganization() }
                else { self.workspace.didEditMembers(of: page) }
            } catch {
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self.workspace.presentation.completeRemoval(receipt, succeeded: [])
                let prefix = physical?.items.contains(where: { $0.sourceFileDeleted }) == true ? String(localized: "The source file was deleted, but the app could not save the removal record. Other references will show the file as missing.\n") : ""
                self.workspace.presentation.report(CocoaError(.fileWriteUnknown,
                    userInfo: [NSLocalizedDescriptionKey: prefix + error.localizedDescription]))
            }
            if let physical {
                let failures = physical.items.filter { !$0.succeeded }.map {
                    $0.sourceURL.lastPathComponent + "：" + ($0.failureMessage ?? String(localized: "Source file not deleted"))
                }
                if !failures.isEmpty {
                    presentAppAlert(makeAppAlert(title: String(localized: "Some deletion operations did not complete"), message: failures.joined(separator: "\n")), in: self.hostWindow())
                }
            }
        }
    }

    private func deleteSourceFiles(_ fixed: [WallpaperContentItem], epoch: UUID) async -> WallpaperSourceDeletionResult {
        var results: [WallpaperSourceDeletionResult.Item] = []
        var targets: [WallpaperContentItem] = []
        let resolver = try? WallpaperLibraryQuery.Resolver(catalog: workspace.catalog.catalog, relationships: workspace.relationships)
        for item in fixed {
            let url = URL(fileURLWithPath: item.locator.path ?? "")
            if item.reference.provider == .videoLibrary || item.reference.provider == .staticImageLibrary {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                let ownedRoots = [steam.steamDownloadLibraryRootURL] + type(of: pixabay).downloadRoots + OnlineImageLibrary.shared.downloadRoots
                if ownedRoots.contains(where: {
                    let root = $0.resolvingSymlinksInPath().standardizedFileURL.path
                    return path == root || path.hasPrefix(root + "/")
                }) {
                    results.append(.init(reference: item.reference, sourceURL: url, succeeded: false, sourceFileDeleted: false,
                        failureMessage: String(localized: "This file is managed by a download source. Remove it from My Downloads; aliases are not inferred from paths.")))
                    continue
                }
            }
            guard let current = try? resolver?.resolve(item.reference), current.reference == item.reference,
                  current.providerReference == item.providerReference,
                  current.locator.path.map({ Data($0.utf8) }) == item.locator.path.map({ Data($0.utf8) }),
                  item.locator.path?.isEmpty == false,
                  current.publishedAvailability == .available || (current.reference.provider == .steamWorkshop
                      && current.publishedAvailability.isPublishedLocally && current.capabilities.contains(.delete)),
                  current.reference.provider != .steamWorkshop || current.metadata.resourceRevision == item.metadata.resourceRevision else {
                results.append(.init(reference: item.reference, sourceURL: url, succeeded: false, sourceFileDeleted: false,
                    failureMessage: String(localized: "The source file is unavailable or the entry changed; nothing was deleted.")))
                continue
            }
            targets.append(current)
        }
        func provider(_ item: WallpaperContentItem) -> WallpaperProvider {
            // A proven remote identity must retain that source's owned-tree
            // transaction, even when its available pixel backing is a Video row.
            [.steamWorkshop, .pixabay, .wallhaven, .pixiv].contains(item.reference.provider) ? item.reference.provider : item.providerReference.provider
        }
        for source in WallpaperProvider.allCases {
            guard workspace.relationships.resetEpoch == epoch, workspace.collections?.isResetting == false else { break }
            let group = targets.filter { provider($0) == source }
            guard !group.isEmpty else { continue }
            switch source {
            case .videoLibrary, .staticImageLibrary:
                let sourceResult: WallpaperSourceDeletionResult
                if source == .videoLibrary {
                    let refs = Set(group.map(\.providerReference))
                    let rows = manager.wallpapers.filter { refs.contains(.init(provider: .videoLibrary, sourceID: $0.id)) }
                    sourceResult = await withCheckedContinuation { continuation in
                        manager.deleteSourceFiles(rows) { continuation.resume(returning: $0) }
                    }
                } else {
                    sourceResult = await withCheckedContinuation { continuation in
                        images.deleteSourceFiles(ids: group.map(\.providerReference.sourceID), isInUse: { [weak manager = self.manager] url in
                            manager?.isLocalSourceFileInUse(url.path) ?? true
                        }) { continuation.resume(returning: $0) }
                    }
                }
                let bySource = Dictionary(sourceResult.items.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
                for item in group {
                    let result = bySource[item.providerReference]
                    results.append(.init(reference: item.reference, sourceURL: URL(fileURLWithPath: item.locator.path!),
                        succeeded: result?.succeeded == true, sourceFileDeleted: result?.sourceFileDeleted == true,
                        failureMessage: result?.failureMessage ?? (result == nil ? String(localized: "The source entry no longer exists") : nil)))
                }
            case .steamWorkshop:
                let sources = group.map {
                    (id: $0.reference.sourceID, path: $0.locator.path!, revision: $0.metadata.resourceRevision)
                }
                let removed: WallpaperSourceDeletionResult = await withCheckedContinuation { continuation in
                    steam.deleteSourceFiles(sources: sources) { continuation.resume(returning: $0) }
                }
                let byReference = Dictionary(removed.items.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
                for item in group {
                    let result = byReference[item.reference]
                    results.append(.init(reference: item.reference, sourceURL: URL(fileURLWithPath: item.locator.path!),
                        succeeded: result?.succeeded == true, sourceFileDeleted: result?.sourceFileDeleted == true,
                        failureMessage: result?.failureMessage ?? (result == nil ? String(localized: "Steam source file was not deleted") : nil)))
                }
            case .pixabay:
                let removed = pixabay.deleteLocalFiles(at: group.map { URL(fileURLWithPath: $0.locator.path!) }, isInUse: { [weak manager = self.manager] url in
                    manager?.isLocalSourceFileInUse(url.path) ?? true
                })
                let byPath = Dictionary(removed.map { (Data($0.localURL.standardizedFileURL.path.utf8), $0) }, uniquingKeysWith: { first, _ in first })
                for item in group {
                    let url = URL(fileURLWithPath: item.locator.path!).standardizedFileURL
                    let result = byPath[Data(url.path.utf8)]
                    results.append(.init(reference: item.reference, sourceURL: url, succeeded: result?.succeeded == true,
                        sourceFileDeleted: result?.sourceFileDeleted == true, failureMessage: result?.failureMessage ?? (result == nil ? String(localized: "The downloaded file changed") : nil)))
                }
            case .wallhaven, .pixiv:
                for item in group {
                    guard workspace.relationships.resetEpoch == epoch, workspace.collections?.isResetting == false else { break }
                    let url = URL(fileURLWithPath: item.locator.path!)
                    do {
                        guard let revision = item.metadata.resourceRevision.flatMap(UUID.init(uuidString:)) else {
                            throw OnlineImageError.message(String(localized: "The download record changed. Reopen the list and try again."))
                        }
                        try await OnlineImageLibrary.shared.delete(item.reference, expectedRevision: revision,
                            permitsDeletion: { [weak workspace = self.workspace] in
                                workspace?.relationships.resetEpoch == epoch && workspace?.collections?.isResetting == false
                            })
                        results.append(.init(reference: item.reference, sourceURL: url, succeeded: true, sourceFileDeleted: true, failureMessage: nil))
                    } catch {
                        results.append(.init(reference: item.reference, sourceURL: url, succeeded: false,
                            sourceFileDeleted: error is OnlineImageLibrary.SourceRemovalCommitFailure, failureMessage: error.localizedDescription))
                    }
                }
            }
        }
        return .init(items: results)
    }

    private func perform(_ commands: [UserCollectionsCommand], name: String?, page: WallpaperLibraryPage,
                         collections: UserCollectionsController, selectedReferences: Set<WallpaperReference>) {
        let epoch = collections.snapshot.resetEpoch
        let receipt = workspace.presentation.beginOrganizationOperation(selectedReferences)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await collections.perform(commands, undoName: name, expectedEpoch: epoch)
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self.workspace.presentation.completeOrganizationOperation(receipt, succeeded: true)
                self.workspace.didEditMembers(of: page)
            } catch {
                guard collections.snapshot.resetEpoch == epoch, !collections.isResetting else { return }
                self.workspace.presentation.completeOrganizationOperation(receipt, succeeded: false)
                self.workspace.presentation.report(error)
            }
        }
    }

    func contextMenu(for items: [WallpaperContentItem], includeRecoverySourcePage: Bool = true, includeFavorite: Bool = true,
                     tracksSelection: Bool = true) -> NSMenu? {
        guard !items.isEmpty else { return nil }
        let menu = NSMenu(); menu.autoenablesItems = false
        let epoch = workspace.relationships.resetEpoch
        let page = workspace.presentation.page
        let session = workspace.presentation.selectionState.sessionID
        let accountEpoch = steam.steamServiceClient.accountEpoch
        func add(_ title: String, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, symbol: symbol) { [weak self] in
                guard let self, self.workspace.relationships.resetEpoch == epoch,
                      self.workspace.presentation.page == page,
                      self.workspace.presentation.selectionState.sessionID == session else { return }
                action()
            }
            item.isEnabled = enabled; menu.addItem(item)
        }
        if items.count == 1, let item = items.first {
            if workspace.isPlaying(item.reference), let ticket = manager.playbackSwitch.committed?.ticket {
                add(String(localized: "Stop Playback"), "stop.fill") { [weak self] in self?.stop(item.reference, expectedTicket: ticket) }
            } else {
                let source = try? workspace.capturePlaybackSnapshot(for: item.reference)
                add(String(localized: "Set as Wallpaper"), "play.fill", enabled: item.capabilities.contains(.play)) { [weak self] in
                    self?.workspace.play(item.reference, from: source)
                }
            }
            if item.kind == .video {
                add(String(localized: "Use as Screen Saver"), "display") { [weak self] in
                    guard let self else { return }
                    guard item.publishedAvailability.isAvailable, item.capabilities.contains(.play) else {
                        presentAppAlert(makeAppAlert(title: String(localized: "Video unavailable"), message: String(localized: "Relocate the local file or finish the download, then save this video as the system screen saver.")), in: self.hostWindow())
                        return
                    }
                    ScreenSaverWindowController.shared.show(reference: item.reference, relativeTo: self.hostWindow())
                }
            }
            add(String(localized: "Get Info"), "info.circle") { [weak self] in self?.onInspect?(item, tracksSelection) }
            add(String(localized: "Preview"), "eye", enabled: item.capabilities.contains(.quickLook) || item.kind == .web || item.kind == .scene) { [weak self] in self?.onPreview?(item, tracksSelection) }
            if WallpaperLibraryImportCoordinator.canRelocate(item, relationships: workspace.relationships) {
                add(String(localized: "Relocate File…"), "folder.badge.questionmark", enabled: canOrganize) { [weak self] in
                    self?.imports.chooseReplacement(for: item.reference)
                }
            }
            if let recovery = WallpaperLibraryDownloadRecovery.makeMenu(for: item, workspace: workspace,
                steam: steam, pixabay: pixabay, includeSourcePage: includeRecoverySourcePage) {
                for entry in recovery.items { recovery.removeItem(entry); menu.addItem(entry) }
            }
            if let assetID = OnlineImageAssetID(reference: item.providerReference),
               OnlineImageLibrary.shared.progress[assetID] != nil {
                add(String(localized: "Cancel Download"), "xmark") { OnlineImageLibrary.shared.cancel(assetID) }
            }
        }
        if includeFavorite {
            let state = favoriteActionState(for: items)
            let action = makeFavoriteAction(resolved: (items, state), tracksSelection: tracksSelection)
            add(state.title, state.isRemoving ? "heart.fill" : "heart", enabled: state.canExecute) { action?() }
        }
        let playlistItem = NSMenuItem(title: String(localized: "Add to Playlist"), action: nil, keyEquivalent: "")
        playlistItem.image = NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil)
        playlistItem.submenu = makePlaylistMenu(items.map(\.reference), tracksSelection: tracksSelection)
        playlistItem.isEnabled = playlistItem.submenu != nil
        menu.addItem(playlistItem)
        let files = items.compactMap { item -> URL? in
            guard item.kind == .image || item.kind == .video, let path = item.locator.path else { return nil }
            return URL(fileURLWithPath: path)
        }
        if files.count == items.count, let openWith = WallpaperOpenWithMenu.make(for: files, permitsAction: { [weak self] in
            guard let self else { return false }
            return self.workspace.relationships.resetEpoch == epoch && self.workspace.presentation.page == page
                && self.workspace.presentation.selectionState.sessionID == session
        }, reportError: { [weak self] in self?.workspace.presentation.report($0) }) {
            menu.addItem(openWith)
        }
        add(String(localized: "Show in Finder"), "folder", enabled: items.contains { $0.capabilities.contains(.reveal) }) { [weak self] in self?.reveal(items) }
        if items.count == 1, let item = items.first, item.providerReference.provider == .steamWorkshop,
           let record = steam.latestDownloadRecord(for: item.providerReference.sourceID) {
            menu.addItem(.separator())
            let source = SteamWorkshopItemMenu.make(item: record.displayItemForToolbar, service: steam,
                includePrimary: false, includeReveal: false)
            for entry in source.items { source.removeItem(entry); menu.addItem(entry) }
            if item.capabilities.contains(.retryUpdate) || item.capabilities.contains(.retryDownload) {
                add(item.capabilities.contains(.retryUpdate) ? String(localized: "Retry Update") : String(localized: "Retry Download"), "arrow.clockwise") { [weak self] in
                    guard let self, self.steam.steamServiceClient.accountEpoch == accountEpoch else { return }
                    self.steam.downloadWorkshopItem(id: record.id, pageTitle: record.title)
                }
            }
        }
        let retryable = items.compactMap { item -> SteamWorkshopDownloadRecord? in
            guard item.providerReference.provider == .steamWorkshop, let record = steam.latestDownloadRecord(for: item.providerReference.sourceID),
                  SteamWorkshopDownloadGridSupport.isRetryEligible(record) else { return nil }
            return record
        }
        if items.count > 1, !retryable.isEmpty {
            add(String(localized: "Retry \(retryable.count) items"), "arrow.clockwise") { [weak self] in
                guard let self, self.steam.steamServiceClient.accountEpoch == accountEpoch else { return }
                for record in retryable {
                    guard let current = self.steam.latestDownloadRecord(for: record.id), SteamWorkshopDownloadGridSupport.isRetryEligible(current) else { continue }
                    self.steam.downloadWorkshopItem(id: current.id, pageTitle: current.title)
                }
            }
        }
        if tracksSelection && !page.isRemoteBrowse {
            menu.addItem(.separator())
            add(removalTitle(for: page), "trash", enabled: canOrganize) { [weak self] in self?.remove(items, from: page) }
        }
        return menu
    }
}

/// Ephemeral state for one accepted display batch. Alias normalization is done
/// once; asking a visible card about favorite/playing never rebuilds a catalog.
/// One eligibility rule for the displayed heart and its command. Removing an
/// existing favorite needs no local media; adding requires every item to be
/// organizable. A mixed selection must never advertise an action that is a no-op.
nonisolated struct WallpaperLibraryFavoriteActionState: Equatable, Sendable {
    let isRemoving: Bool
    let canExecute: Bool
    var title: String { isRemoving ? String(localized: "Unfavorite") : String(localized: "Favorite") }

    init(canEdit: Bool, hasItems: Bool, allFavorite: Bool, allOrganizable: Bool) {
        isRemoving = hasItems && allFavorite
        canExecute = hasItems && canEdit && (allFavorite || allOrganizable)
    }

    static let unavailable = Self(canEdit: false, hasItems: false, allFavorite: false, allOrganizable: false)
}

nonisolated struct WallpaperLibraryCardStateProjection {
    private let canonicalReferences: [WallpaperReference: WallpaperReference]
    private let favorites: Set<WallpaperReference>
    private var playingReference: (raw: WallpaperReference, canonical: WallpaperReference)?
    private var switchingReference: (raw: WallpaperReference, canonical: WallpaperReference, isActive: Bool)?
    private(set) var committedTicket: PlaybackSwitchTicket?

    init(items: [WallpaperContentItem], relationships: UserCollectionsSnapshot,
         committedReference: WallpaperReference?, sequenceTicket: PlaybackSwitchTicket?, runtimeTicket: PlaybackSwitchTicket?,
         additionalReferences: [WallpaperReference] = [],
         pendingReference: WallpaperReference? = nil, pendingSequenceTicket: PlaybackSwitchTicket? = nil,
         pendingRuntimeTicket: PlaybackSwitchTicket? = nil) throws {
        // With no aliases, canonical(_:) already falls back to the input.
        // Do not build a page-sized identity table just to return its keys.
        var canonical: [WallpaperReference: WallpaperReference] = [:]
        var playbackCanonical: [WallpaperReference: WallpaperReference] = [:]
        if !relationships.aliases.isEmpty {
            var references = Set(additionalReferences)
            references.formUnion(relationships.favorites.lazy.map(\.reference))
            // Resolved owners are already canonical. Only the raw inputs can need aliases.
            for index in items.indices { references.insert(items[index].reference) }
            let playbackReferences = Set([committedReference, pendingReference].compactMap { $0 })
            let transientReferences = playbackReferences.subtracting(references)
            references.formUnion(playbackReferences)
            canonical = try WallpaperLibraryQuery.canonicalReferences(references, relationships: relationships)
            playbackCanonical = Dictionary(uniqueKeysWithValues: playbackReferences.map { ($0, canonical[$0] ?? $0) })
            for reference in transientReferences { canonical.removeValue(forKey: reference) }
        }
        canonicalReferences = canonical
        favorites = Set(relationships.favorites.map { canonical[$0.reference] ?? $0.reference })
        updatePlayback(committedReference: committedReference, sequenceTicket: sequenceTicket, runtimeTicket: runtimeTicket,
            pendingReference: pendingReference, pendingSequenceTicket: pendingSequenceTicket,
            pendingRuntimeTicket: pendingRuntimeTicket, canonical: playbackCanonical)
    }

    // Current identities remain queryable even when their ticket pair is inactive.
    mutating func updatePlayback(committedReference: WallpaperReference?, sequenceTicket: PlaybackSwitchTicket?,
                                runtimeTicket: PlaybackSwitchTicket?, pendingReference: WallpaperReference?,
                                pendingSequenceTicket: PlaybackSwitchTicket?, pendingRuntimeTicket: PlaybackSwitchTicket?,
                                canonical: [WallpaperReference: WallpaperReference]) {
        playingReference = committedReference.map { (raw: $0, canonical: canonical[$0] ?? $0) }
        committedTicket = committedReference != nil && sequenceTicket == runtimeTicket ? sequenceTicket : nil
        switchingReference = pendingReference.map {
            (raw: $0, canonical: canonical[$0] ?? $0,
             isActive: pendingSequenceTicket != nil && pendingSequenceTicket == pendingRuntimeTicket)
        }
    }

    func canonical(_ reference: WallpaperReference) -> WallpaperReference {
        if let playingReference, playingReference.raw == reference { return playingReference.canonical }
        if let switchingReference, switchingReference.raw == reference { return switchingReference.canonical }
        return canonicalReferences[reference] ?? reference
    }
    func isFavorite(_ reference: WallpaperReference) -> Bool { favorites.contains(canonical(reference)) }
    func favoriteActionState(for content: WallpaperContentItem, canEdit: Bool) -> WallpaperLibraryFavoriteActionState {
        .init(canEdit: canEdit, hasItems: true, allFavorite: isFavorite(content.reference),
            allOrganizable: content.capabilities.contains(.organize))
    }
    func isPlaying(_ reference: WallpaperReference) -> Bool {
        committedTicket != nil && playingReference?.canonical == canonical(reference)
    }
    func isSwitching(_ reference: WallpaperReference) -> Bool {
        switchingReference?.isActive == true && switchingReference?.canonical == canonical(reference)
    }
}
