import AppKit
import Combine
import QuickLook
import QuickLookUI

/// One mixed-page Inspector/Quick Look composition. Providers retain metadata,
/// assets and specialized controls; all organization actions carry a fixed ref.
@MainActor final class WallpaperLibraryInspectorCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private struct Inspection {
        let token: InspectorCardToken
        var content: WallpaperContentItem
        let view: NSView
        var tracksSelection: Bool
        var isMounted = false
    }
    private struct PlaylistNameReceipt {
        let reference: WallpaperReference
        let resetEpoch: UUID
        let playlists: [WallpaperPlaylist]
        let members: [WallpaperPlaylistMember]
        let aliases: [WallpaperReferenceAlias]
        let names: [String]
    }
    private let workspace: WallpaperLibraryWorkspace
    private let manager: WallpaperManager
    private let images: SILService
    private let steam: SteamWorkshopService
    private let pixabay: PixabayService
    private let makePrimaryAction: (WallpaperContentItem) -> (() -> Void)?
    private let makeFavoriteAction: (WallpaperContentItem, Bool) -> (() -> Void)?
    private let canOrganize: () -> Bool
    private let onChoosePlaylist: (WallpaperReference, NSView?, Bool) -> Void
    var onMoveSelection: ((UInt16) -> Void)?
    private var inspection: Inspection?
    private var playlistNameReceipt: PlaylistNameReceipt?
    private var subscriptions = Set<AnyCancellable>()
    private var observedResetEpoch: UUID
    private weak var ownedPreviewPanel: QLPreviewPanel?
    private(set) var previewReference: WallpaperReference?
    private var previewTracksSelection = true
    var isSwitching: ((WallpaperReference) -> Bool)?
    var onOnlineImageAuthor: ((OnlineImageAuthor) -> Void)?
    var makeSteamAuthorReturnDestination: (() -> SteamWorkshopAuthorReturnDestination?)?
    private(set) var previewURL: URL?
    private var previewRevision: String?
    var onPreviewLoadingChange: (() -> Void)?
    var loadingPreviewReference: WallpaperReference? { previewTask != nil ? previewReference : nil }
    private var previewTask: Task<Void, Never>? {
        didSet { if (oldValue == nil) != (previewTask == nil) { onPreviewLoadingChange?() } }
    }
    private var previewGeneration = UUID()
    private var resumedNativePreview: UUID?
    private var remotePreview: (source: OnlineImageSource, hintURL: URL?, scope: String)?

    var inspectedReference: WallpaperReference? { inspection?.content.reference }
    var inspectorToken: InspectorCardToken? { inspection?.token }
    var isPreviewVisible: Bool { ownedPreviewPanel?.isVisible == true && ownedPreviewPanel?.dataSource === self }

    deinit {
        previewTask?.cancel()
    }

    init(workspace: WallpaperLibraryWorkspace, manager: WallpaperManager, images: SILService,
         steam: SteamWorkshopService, pixabay: PixabayService,
         makePrimaryAction: @escaping (WallpaperContentItem) -> (() -> Void)?,
         makeFavoriteAction: @escaping (WallpaperContentItem, Bool) -> (() -> Void)?,
         canOrganize: @escaping () -> Bool,
         availabilityChanges: AnyPublisher<Void, Never>,
         onChoosePlaylist: @escaping (WallpaperReference, NSView?, Bool) -> Void) {
        self.workspace = workspace; self.manager = manager; self.images = images
        self.observedResetEpoch = workspace.relationships.resetEpoch
        self.steam = steam; self.pixabay = pixabay
        self.makePrimaryAction = makePrimaryAction; self.makeFavoriteAction = makeFavoriteAction
        self.canOrganize = canOrganize; self.onChoosePlaylist = onChoosePlaylist
        super.init()
        // Shell publishes on Main; mounting and closing finish in the same turn.
        NotificationCenter.default.publisher(for: .inspectorHostDidPresent)
            .sink { [weak self] note in self?.mount(note) }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .inspectorHostDidClose)
            .sink { [weak self] note in self?.didClose(note) }.store(in: &subscriptions)
        struct RefreshInput: Equatable {
            let page: WallpaperLibraryPage
            let query: WallpaperLibraryQueryState
            let items: [WallpaperContentItem]
            let selection: WallpaperLibrarySelectionState
            let editing: Bool
            let revision: Int64?
            let epoch: UUID?
            let catalogRevision: UInt64?
        }
        workspace.presentation.$state.map { [weak workspace] (state: WallpaperLibraryPresentationState) -> RefreshInput in
            var query = state.query
            query.scrollAnchor = nil; query.scrollOffset = nil; query.scrollAtTop = nil
            query.preferredColumns = 5
            let revision: Int64? = workspace?.relationships.revision
            let epoch: UUID? = workspace?.relationships.resetEpoch
            let catalogRevision: UInt64? = workspace?.catalog.catalog.revision
            return RefreshInput(page: state.page, query: query, items: state.queryResult.items,
                selection: state.selectionState, editing: state.allowsEditing, revision: revision,
                epoch: epoch, catalogRevision: catalogRevision)
        }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refreshInspectedContent()
        }.store(in: &subscriptions)
        workspace.playbackChanges.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.refreshInspectedContent()
        }.store(in: &subscriptions)
        availabilityChanges.sink { [weak self] in self?.refreshInspectedContent() }.store(in: &subscriptions)
    }

    func inspect(content: WallpaperContentItem, tracksSelection: Bool = true) {
        inspect(content: content, artwork: nil, onAuthor: nil, tracksSelection: tracksSelection)
    }

    /// A local card's detail button closes an already-open panel when it shows
    /// the same content and switches in place for another card. This runs on
    /// the card's own inspection path, so it does not depend on the responder
    /// chain reaching the split controller's toggle action.
    func toggleInspect(content: WallpaperContentItem, toggleCurrent: (InspectorCardToken) -> Bool) {
        if let inspection {
            let current = resolved(content)
            if inspection.content.reference == current.reference,
               inspection.content.providerReference == current.providerReference,
               toggleCurrent(inspection.token) { return }
        }
        inspect(content: content)
    }

    func inspectPixabayItem(_ item: PixabayVideoItem) {
        inspect(content: pixabayContent(for: item), artwork: nil, onAuthor: nil, pixabayItem: item)
    }

    func syncPixabaySelection(_ item: PixabayVideoItem?) {
        syncSelection(content: item.map { pixabayContent(for: $0) }, pixabayItem: item)
    }

    private func pixabayContent(for item: PixabayVideoItem) -> WallpaperContentItem {
        let reference = WallpaperReference(provider: .pixabay, sourceID: String(item.id))
        let preferred = item.preferredVideoDownload
        return WallpaperContentItem(reference: reference, providerReference: reference,
            locator: .init(titleHint: item.displayTitle, mediaKind: .video, provenance: item.pageURL),
            title: item.displayTitle, kind: .video, publishedAvailability: .remote,
            capabilities: [.inspect, .download, .openSource],
            metadata: .init(author: item.user, fileSizeBytes: preferred?.expectedBytes,
                durationSeconds: Double(item.duration), resolutionText: preferred?.resolutionString,
                sourceURL: URL(string: item.pageURL), previewURL: item.previewThumbnailURL),
            acquisition: .idle, update: .idle, aliases: [])
    }

    func inspectOnlineArtwork(_ artwork: OnlineImageArtwork, onAuthor: ((OnlineImageAuthor) -> Void)? = nil) {
        let content = OnlineImageLibrary.shared.content(for: artwork.firstAssetID.reference) ?? OnlineImageContentProjection.remote(artwork)
        inspect(content: content, artwork: artwork, onAuthor: onAuthor)
    }

    private func inspect(content: WallpaperContentItem, artwork: OnlineImageArtwork?, onAuthor: ((OnlineImageAuthor) -> Void)?,
                         pixabayItem: PixabayVideoItem? = nil, presentsCurrent: Bool = true, tracksSelection: Bool = true) {
        _ = revokeForResetIfNeeded()
        let current = resolved(content)
        if let previous = inspection, previous.content.reference == current.reference,
           previous.content.providerReference == current.providerReference,
           matchesSourceView(previous.view, content: current) {
            inspection?.content = current
            inspection?.tracksSelection = tracksSelection
            updateActions(on: previous.view, content: current, token: previous.token,
                previousContent: previous.content, pixabayItem: pixabayItem)
            if presentsCurrent { present(content: current, token: previous.token) }
            return
        }
        if let previous = inspection { releaseSourceInspection(previous.content) }
        let module = module(for: current.providerReference.provider)
        let token = InspectorCardToken(module: module, cardID: current.reference.storageKey + ":" + UUID().uuidString)
        let actions = actions(for: current, token: token, tracksSelection: tracksSelection)
        let hosted: NSView
        if let assetID = OnlineImageAssetID(reference: current.providerReference) {
            let record = OnlineImageLibrary.shared.record(for: current.providerReference)
            let sourceBase = URL(string: assetID.source == .wallhaven ? "https://wallhaven.cc/w/" : "https://www.pixiv.net/artworks/")!
            let value = artwork ?? OnlineImageArtwork(source: assetID.source, artworkID: assetID.artworkID,
                title: current.title, sourceURL: record?.sourceURL ?? current.metadata.sourceURL ?? sourceBase.appendingPathComponent(assetID.artworkID),
                author: current.metadata.author, authorID: record?.authorID)
            let view = OnlineImageInspectorView(artwork: value, library: .shared,
                makeLibraryActions: { [weak self] reference in
                    guard let self, let inspection = self.inspection, inspection.token == token,
                          let local = OnlineImageLibrary.shared.content(for: reference) else { return nil }
                    return self.actions(for: local, token: token, tracksSelection: inspection.tracksSelection)
                }, onAuthor: onAuthor ?? onOnlineImageAuthor, initialPageIndex: assetID.pageIndex)
            view.updateLibraryActions(actions)
            hosted = view
        } else { hosted = makeView(for: current, actions: actions, pixabayItem: pixabayItem) }
        inspection = Inspection(token: token, content: current, view: hosted, tracksSelection: tracksSelection)
        present(content: current, token: token)
    }

    private func present(content: WallpaperContentItem, token: InspectorCardToken) {
        InspectorHostActions.postOpen(module: token.module, presentation: .infoPanel(cardID: token.cardID,
            title: content.title, subtitle: content.providerReference.provider.libraryDisplayName,
            preferredWidth: TrailingPanelMetrics.inspectorPreferredWidth))
    }

    /// Called with the accepted fixed-ref selection. Catalog events never open
    /// a hidden Inspector or preview; they can only update an existing lease.
    func syncSelection(content: WallpaperContentItem?, artwork: OnlineImageArtwork? = nil, onAuthor: ((OnlineImageAuthor) -> Void)? = nil, pixabayItem: PixabayVideoItem? = nil) {
        if inspection?.tracksSelection == true {
            if let content { inspect(content: content, artwork: artwork, onAuthor: onAuthor, pixabayItem: pixabayItem, presentsCurrent: false) }
            else { closeInspector() }
        }
        if previewReference != nil, previewTracksSelection {
            if let content { updateVisiblePreview(content: content) }
            else { closePreview() }
        }
    }

    func closeInspector() {
        guard let previous = inspection else { return }
        inspection = nil
        playlistNameReceipt = nil
        releaseSourceInspection(previous.content)
        InspectorHostActions.postClose(module: previous.token.module, cardID: previous.token.cardID)
    }

    private func mount(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostRequest, let inspection,
              request.token == inspection.token else { return }
        mountCurrentContent()
    }

    private func mountCurrentContent() {
        guard let inspection, !inspection.isMounted else { return }
        self.inspection?.isMounted = true
        InspectorHostActions.postMount(module: inspection.token.module, cardID: inspection.token.cardID, hostedView: inspection.view)
    }

    private func didClose(_ notification: Notification) {
        guard let request = notification.object as? InspectorHostRequest, let previous = inspection,
              request.token == previous.token else { return }
        inspection = nil
        playlistNameReceipt = nil
        releaseSourceInspection(previous.content)
    }

    private func releaseSourceInspection(_ content: WallpaperContentItem) {
        if content.providerReference.provider == .steamWorkshop,
           steam.selectedDownloadInspectorItem?.id.utf8.elementsEqual(content.providerReference.sourceID.utf8) == true {
            steam.dismissDownloadInspector()
        }
    }

    private func resolved(_ content: WallpaperContentItem) -> WallpaperContentItem {
        if OnlineImageAssetID(reference: content.providerReference) != nil {
            return OnlineImageLibrary.shared.content(for: content.providerReference) ?? content
        }
        // A browser DTO becomes local only after its source publishes the file;
        // Query's unknown-reference placeholder is not a local publication.
        if content.publishedAvailability == .remote {
            guard content.providerReference.provider == .pixabay,
                  let local = try? workspace.content(for: content.reference),
                  local.publishedAvailability == .available else { return content }
            return local
        }
        return (try? workspace.content(for: content.reference)) ?? content
    }

    private func revokeForResetIfNeeded() -> Bool {
        let epoch = workspace.relationships.resetEpoch
        guard epoch != observedResetEpoch else { return false }
        observedResetEpoch = epoch
        closeInspector()
        closePreview()
        return true
    }

    private func refreshInspectedContent() {
        guard !revokeForResetIfNeeded() else { return }
        if let inspection {
            inspect(content: inspection.content, artwork: nil, onAuthor: nil, presentsCurrent: false, tracksSelection: inspection.tracksSelection)
        }
        if let previewReference, let content = remotePreview != nil
            ? OnlineImageLibrary.shared.content(for: previewReference)
            : (try? workspace.content(for: previewReference)) {
            updateVisiblePreview(content: content)
        }
    }

    private func currentPlaylistNames(for reference: WallpaperReference, in relationships: UserCollectionsSnapshot) -> [String] {
        if let receipt = playlistNameReceipt, receipt.reference == reference,
           receipt.resetEpoch == relationships.resetEpoch, receipt.playlists.span.isIdentical(to: relationships.playlists.span),
           receipt.members.span.isIdentical(to: relationships.members.span),
           receipt.aliases.span.isIdentical(to: relationships.aliases.span) {
            return receipt.names
        }
        let names = playlistNames(for: reference, in: relationships)
        // Borrow the active inspector's inputs, never authorize actions from them.
        if relationships.members.count >= 128 {
            playlistNameReceipt = .init(reference: reference, resetEpoch: relationships.resetEpoch,
                playlists: relationships.playlists, members: relationships.members, aliases: relationships.aliases, names: names)
        } else if playlistNameReceipt != nil {
            playlistNameReceipt = nil
        }
        return names
    }

    private func playlistNames(for reference: WallpaperReference, in relationships: UserCollectionsSnapshot) -> [String] {
        guard !relationships.members.isEmpty, !relationships.playlists.isEmpty else { return [] }
        func names(matching matches: (WallpaperReference) throws -> Bool) rethrows -> [String] {
            var ids = Set<UUID>()
            for member in relationships.members where try matches(member.reference) { ids.insert(member.playlistID) }
            guard !ids.isEmpty else { return [] }
            return relationships.playlists.compactMap { ids.contains($0.id) ? $0.name : nil }
        }

        // Remember only aliases within this publication. A broken chain
        // invalidates the entire join, even for an unrelated member.
        if !relationships.aliases.isEmpty,
           let resolver = try? WallpaperLibraryQuery.Resolver(aliases: relationships.aliases),
           let target = try? resolver.canonical(reference) {
            var matches: [WallpaperReference: Bool] = [:]
            let result = try? names { member in
                if let matched = matches[member] { return matched }
                let resolved = try resolver.canonical(member)
                let matched = resolved == target
                if resolved != member { matches[member] = matched }
                return matched
            }
            if let result { return result }
        }
        return names { $0 == reference }
    }

    private func actions(for content: WallpaperContentItem, token: InspectorCardToken, tracksSelection: Bool) -> WallpaperInspectorActions {
        let reference = content.reference
        let relationships = workspace.relationships
        let epoch = relationships.resetEpoch
        let names = currentPlaylistNames(for: reference, in: relationships)
        let primary = makePrimaryAction(content)
        let favorite = makeFavoriteAction(content, tracksSelection)
        let state = WallpaperInspectorActions.State(isPlaying: workspace.isPlaying(reference), isSwitching: isSwitching?(reference) == true, isFavorite: workspace.isFavorite(reference),
            canPerformPrimary: primary != nil && isSwitching?(reference) != true, canFavorite: favorite != nil,
            canOrganize: canOrganize() && content.capabilities.contains(.organize), playlistNames: names)
        return WallpaperInspectorActions(state: state, onPrimary: { [weak self] in
            guard let self, self.inspection?.token == token, self.workspace.relationships.resetEpoch == epoch else { return }
            primary?()
        }, onToggleFavorite: { [weak self] in
            guard let self, self.inspection?.token == token, self.workspace.relationships.resetEpoch == epoch else { return }
            favorite?()
        }, onChoosePlaylist: { [weak self] anchor in
            guard let self, self.inspection?.token == token, self.workspace.relationships.resetEpoch == epoch, self.canOrganize(),
                  let latest = try? self.workspace.content(for: reference), latest.capabilities.contains(.organize) else { return }
            self.onChoosePlaylist(reference, anchor, tracksSelection)
        })
    }

    private func updateActions(on view: NSView, content: WallpaperContentItem, token: InspectorCardToken,
                               previousContent: WallpaperContentItem, pixabayItem: PixabayVideoItem?) {
        let actions = actions(for: content, token: token, tracksSelection: inspection?.tracksSelection ?? true)
        switch view {
        case let view as VideoLibraryInspectorView:
            let available = content.publishedAvailability.isAvailable
            let previousRevision = previousContent.metadata.resourceRevision
            let revision = content.metadata.resourceRevision
            let sourceReplaced = previousRevision != nil && revision != nil && previousRevision != revision
                && content.locator.path?.utf8.elementsEqual(previousContent.locator.path?.utf8 ?? "".utf8) == true
            let availabilityChanged = available != previousContent.publishedAvailability.isAvailable
            view.updateLibraryActions(actions, sourceAvailable: availabilityChanged || sourceReplaced ? available : nil,
                                      sourceReplaced: sourceReplaced)
        case let view as SILInspectorView: view.updateLibraryActions(actions)
        case let view as PixabayDownloadsInspectorView: view.updateLibraryActions(actions, remoteItem: pixabayItem)
        case let view as AppKitSteamWorkshopItemDetailView: view.updateLibraryActions(actions)
        case let view as OnlineImageInspectorView: view.updateLibraryActions(actions)
        default: break
        }
    }

    private func matchesSourceView(_ view: NSView, content: WallpaperContentItem) -> Bool {
        let source = content.providerReference
        switch source.provider {
        case .videoLibrary:
            return source.firstMatchingSource(in: manager.wallpapers, id: { $0.id }) != nil ? view is VideoLibraryInspectorView : view is NSStackView
        case .staticImageLibrary:
            return source.firstMatchingSource(in: images.wallpapers, id: { $0.id }) != nil ? view is SILInspectorView : view is NSStackView
        case .steamWorkshop:
            return source.firstMatchingSource(in: steam.downloads, id: { $0.id }) != nil ? view is AppKitSteamWorkshopItemDetailView : view is NSStackView
        case .pixabay:
            let id = Int(source.sourceID)
            let found = id.map { id in String(id).utf8.elementsEqual(source.sourceID.utf8) && pixabay.downloadedContent.entry(id: id) != nil } ?? false
            return found || content.publishedAvailability == .remote ? view is PixabayDownloadsInspectorView : view is NSStackView
        case .wallhaven, .pixiv: return view is OnlineImageInspectorView
        }
    }

    private func makeView(for content: WallpaperContentItem, actions: WallpaperInspectorActions, pixabayItem: PixabayVideoItem? = nil) -> NSView {
        let source = content.providerReference
        switch source.provider {
        case .videoLibrary:
            if let value = source.firstMatchingSource(in: manager.wallpapers, id: { $0.id }) {
                return VideoLibraryInspectorView(wallpaper: value, wallpaperManager: manager, libraryActions: actions)
            }
        case .staticImageLibrary:
            if let value = source.firstMatchingSource(in: images.wallpapers, id: { $0.id }) {
                return SILInspectorView(wallpaper: value, service: images, libraryActions: actions)
            }
        case .steamWorkshop:
            if let record = source.firstMatchingSource(in: steam.downloads, id: { $0.id }) {
                let item = record.displayItem ?? SteamWorkshopDownloadGridSupport.fallbackDisplayItem(for: record)
                steam.presentDownloadInspector(item)
                let view = AppKitSteamWorkshopItemDetailView(item: item, service: steam, libraryActions: actions)
                view.makeAuthorReturnDestination = makeSteamAuthorReturnDestination
                return view
            }
        case .pixabay:
            if content.publishedAvailability == .remote, let pixabayItem {
                return PixabayDownloadsInspectorView(itemID: pixabayItem.id, service: pixabay, libraryActions: actions, remoteItem: pixabayItem)
            }
            if let id = Int(source.sourceID), String(id).utf8.elementsEqual(source.sourceID.utf8),
               pixabay.downloadedContent.entry(id: id) != nil {
                return PixabayDownloadsInspectorView(itemID: id, service: pixabay, libraryActions: actions)
            }
        case .wallhaven, .pixiv: break // Constructed above with the page-aware image identity.
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.addArrangedSubview(NSTextField(wrappingLabelWithString: content.title))
        stack.addArrangedSubview(NSTextField(wrappingLabelWithString: String(localized: "The original file isn’t available right now. References in playlists have been kept.")))
        if let path = content.locator.path {
            let label = NSTextField(wrappingLabelWithString: path)
            label.isSelectable = true
            stack.addArrangedSubview(label)
        }
        return stack
    }

    private func module(for provider: WallpaperProvider) -> ModuleIdentifier {
        switch provider {
        case .videoLibrary: return .videoLibrary
        case .staticImageLibrary: return .staticImageLibrary
        case .steamWorkshop: return .steamWorkshop
        case .pixabay: return .pixabay
        case .wallhaven: return .wallhaven
        case .pixiv: return .pixiv
        }
    }

    @discardableResult
    func preview(content: WallpaperContentItem, tracksSelection: Bool = true) -> Bool {
        _ = revokeForResetIfNeeded()
        if previewTask != nil { closePreview(); return true }
        previewTracksSelection = tracksSelection
        let current = resolved(content)
        if previewReference == current.reference, isPreviewVisible {
            if let local = quickLookURL(current) {
                if remotePreview == nil, previewURL == local {
                    updateVisiblePreview(content: current); return true
                }
            } else if let remotePreview, remotePreview.hintURL == current.metadata.previewURL,
                      remotePreview.scope == OnlineImageLibrary.shared.requestScope(remotePreview.source) { return true }
        }
        return beginPreview(current)
    }

    private func beginPreview(_ current: WallpaperContentItem) -> Bool {
        retirePreviewRequest()
        if let url = quickLookURL(current) { return presentPreview(reference: current.reference, url: url, revision: current.metadata.resourceRevision) }
        guard current.kind == .image, current.capabilities.contains(.quickLook),
              let assetID = OnlineImageAssetID(reference: current.providerReference) else {
            let tracksSelection = previewTracksSelection
            closePreview()
            inspect(content: current, tracksSelection: tracksSelection)
            return false
        }
        let library = OnlineImageLibrary.shared
        let sourceURL = current.metadata.sourceURL ?? URL(string: assetID.source == .wallhaven
            ? "https://wallhaven.cc/w/\(assetID.artworkID)" : "https://www.pixiv.net/artworks/\(assetID.artworkID)")!
        let artwork = OnlineImageArtwork(source: assetID.source, artworkID: assetID.artworkID,
            title: current.title, sourceURL: sourceURL)
        let generation = previewGeneration
        previewReference = current.reference
        let initialScope = library.requestScope(assetID.source)
        remotePreview = (assetID.source, current.metadata.previewURL, initialScope)
        previewTask = Task { [weak self] in
            var scope = initialScope
            do {
                if assetID.source == .pixiv { _ = await library.preparePixiv() } else { _ = await library.prepareWallhaven() }
                guard !Task.isCancelled, self?.previewGeneration == generation else { return }
                scope = library.requestScope(assetID.source)
                self?.remotePreview = (assetID.source, current.metadata.previewURL, scope)
                let original: URL
                if let cached = await library.cachedOriginalPreviewURL(for: assetID) { original = cached }
                else {
                    let detail = try await library.detail(artwork)
                    let assets = try await library.assets(for: detail)
                    try Task.checkCancellation()
                    guard library.requestScope(assetID.source) == scope else { self?.closePreview(); return }
                    guard let asset = assets.first(where: { $0.id == assetID }) else { throw OnlineImageError.unsupported }
                    original = try await library.originalPreviewURL(asset)
                }
                guard let self, !Task.isCancelled, previewGeneration == generation else { return }
                guard library.requestScope(assetID.source) == scope else { closePreview(); return }
                previewTask = nil
                if !presentPreview(reference: current.reference, url: original,
                                   revision: current.metadata.resourceRevision) { closePreview() }
            } catch {
                guard let self, !Task.isCancelled, previewGeneration == generation else { return }
                closePreview()
                if library.requestScope(assetID.source) == scope { workspace.presentation.report(error) }
            }
        }
        return true
    }

    private func presentPreview(reference: WallpaperReference, url: URL, revision: String?) -> Bool {
        previewReference = reference
        previewURL = url
        previewRevision = revision
        guard let panel = QLPreviewPanel.shared() else { return false }
        // AppKit can deliver beginPreviewPanelControl on a later event turn.
        // Keep the accepted item alive; attach completes that native handoff.
        showPreview(in: panel)
        return true
    }

    private func showPreview(in panel: QLPreviewPanel) {
        if panel.dataSource === self { reloadPreview(in: panel) }
        panel.makeKeyAndOrderFront(nil)
        panel.updateController()
    }

    private func quickLookURL(_ content: WallpaperContentItem) -> URL? {
        guard content.kind == .video || content.kind == .image, content.capabilities.contains(.quickLook),
              let path = content.locator.path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: path) else { return nil }
        return url
    }

    private func updateVisiblePreview(content: WallpaperContentItem) {
        let current = resolved(content)
        let local = quickLookURL(current)
        guard previewTask == nil || (current.reference == previewReference && local != nil) else { return }
        if let url = local {
            if remotePreview != nil { _ = beginPreview(current); return }
            guard previewReference != current.reference || previewURL != url || previewRevision != current.metadata.resourceRevision else { return }
            let sameURL = previewURL == url
            previewReference = current.reference; previewURL = url; previewRevision = current.metadata.resourceRevision
            guard let panel = ownedPreviewPanel, panel.dataSource === self else { return }
            reloadPreview(in: panel, refresh: sameURL)
            return
        }
        if remotePreview != nil || current.publishedAvailability == .remote {
            guard current.capabilities.contains(.quickLook) else { closePreview(); return }
            if previewReference == current.reference, let remotePreview, remotePreview.hintURL == current.metadata.previewURL,
               remotePreview.scope == OnlineImageLibrary.shared.requestScope(remotePreview.source) { return }
            _ = beginPreview(current); return
        }
        closePreview()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewURL != nil }

    func attach(to panel: QLPreviewPanel) {
        guard previewURL != nil else { return }
        ownedPreviewPanel = panel
        panel.dataSource = self
        panel.delegate = self
        reloadPreview(in: panel)
    }

    func detach(from panel: QLPreviewPanel) {
        let endedCurrentLease = ownedPreviewPanel === panel
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
        if ownedPreviewPanel === panel { ownedPreviewPanel = nil }
        if endedCurrentLease { closePreview(); return }
        // A previous close can finish after a new item was accepted. Resume
        // that request once, after AppKit unwinds the old controller's end.
        guard !endedCurrentLease, previewURL != nil, resumedNativePreview != previewGeneration else { return }
        let generation = previewGeneration
        resumedNativePreview = generation
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, previewGeneration == generation, previewURL != nil,
                  NSApp.isActive, !panel.isVisible, panel.dataSource == nil else { return }
            showPreview(in: panel)
        }
    }

    func closePreview() {
        retirePreviewRequest()
        let panel = ownedPreviewPanel
        // Revoke before AppKit's synchronous end/control callbacks. They must
        // not reattach this selection while the panel is being ordered out.
        ownedPreviewPanel = nil
        previewReference = nil
        previewTracksSelection = true
        previewURL = nil
        previewRevision = nil
        if let panel {
            if panel.dataSource === self { panel.close() }
            detach(from: panel)
        }
    }

    func closePreviewForCacheClear() -> Task<Void, Never>? {
        let cancelled = previewTask
        closePreview()
        return cancelled
    }

    private func reloadPreview(in panel: QLPreviewPanel, refresh: Bool = false) {
        if refresh { panel.refreshCurrentPreviewItem() } else { panel.reloadData() }
    }

    private func retirePreviewRequest() {
        previewGeneration = UUID(); previewTask?.cancel(); previewTask = nil
        resumedNativePreview = nil
        remotePreview = nil
    }

    func revokeRemotePreview(source: OnlineImageSource) {
        if remotePreview?.source == source { closePreview() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? QLPreviewPanel, panel === ownedPreviewPanel else { return }
        ownedPreviewPanel = nil
        closePreview(); detach(from: panel)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewURL as NSURL? }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 49, 53: closePreview(); return true
        case 123, 124, 125, 126:
            guard previewTracksSelection else { return false }
            onMoveSelection?(event.keyCode); return true
        default: return false
        }
    }
}
