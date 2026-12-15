import AppKit

@MainActor extension WallpaperLibraryWindowComposition {
    func updateDirectoryFacts() {
        let catalog = workspace.catalog.catalog, relationships = workspace.relationships
        let revision = WallpaperLibraryPresentationState.DirectoryRevision(catalog, relationships)
        guard lastDirectoryRevision != revision else { return }
        lastDirectoryRevision = revision
        do {
            let state = workspace.presentation.state
            allEntries = try state.unfilteredDirectoryEntries(matching: revision)
                ?? WallpaperLibraryQuery.directory(state: .init(), catalog: catalog, relationships: relationships)
            artwork.update(
                entries: allEntries, resetEpoch: workspace.relationships.resetEpoch,
                customCovers: Dictionary(
                    uniqueKeysWithValues: workspace.relationships.playlists.compactMap { row in
                        row.customCoverAssetID.map { (row.id, $0) }
                    }),
                resolve: { [weak workspace] refs in
                    guard let workspace else { return [] }
                    workspace.prepareSources(Set(refs.map(\.provider)))
                    return
                        (try? WallpaperLibraryQuery.resolve(
                            refs, catalog: workspace.catalog.catalog, relationships: workspace.relationships)) ?? []
                })
        } catch { workspace.presentation.report(error) }
    }

    func renderCovers() {
        let state = workspace.presentation.state
        let count =
            state.page == .playlists ? workspace.relationships.playlists.count : state.queryResult.unfilteredCount
        sidebar.update(
            page: state.page, playlists: workspace.relationships.playlists,
            counts: state.page.isRemoteBrowse ? [:] : [state.page: count],
            covers: covers.compactMapValues(\.image), canEdit: commands.canOrganize,
            resetEpoch: workspace.relationships.resetEpoch, relationshipsRevision: workspace.relationships.revision)
        if state.page == .playlists {
            directory.update(
                entries: state.directoryEntries, covers: covers, preferredColumns: state.query.preferredColumns,
                permitsReordering: commands.canOrganize && workspace.presentation.permitsDirectoryReordering,
                canEdit: commands.canOrganize, resetEpoch: workspace.relationships.resetEpoch,
                relationshipsRevision: workspace.presentation.relationshipsRevision)
        }
    }

    func updateHeader(_ state: WallpaperLibraryPresentationState) {
        guard case .playlist(let id) = state.page, let entry = allEntries.first(where: { $0.id == id }) else { return }
        let items = state.queryResult.items
        let playable = items.indices.count { items[$0].capabilities.contains(.play) }
        let query = state.query
        let filtered = !query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || query.hasFacets
        let summary =
            filtered
            ? String(localized: "Showing \(state.queryResult.items.count) of \(entry.count) wallpapers")
            : String(localized: "\(entry.count) wallpapers")
        header.update(
            name: entry.name, summary: summary, image: covers[id]?.image, canPlay: playable > 0,
            canAdd: commands.canOrganize,
            descriptionText: workspace.relationships.playlists.first(where: { $0.id == id })?.descriptionText,
            playableCount: playable,
            play: { [weak self] in
                guard let self, self.permitsInput else { return }
                self.commands.playDisplayed()
            },
            random: { [weak self] in
                guard let self, self.permitsInput else { return }
                self.commands.playDisplayed(random: true)
            },
            add: { [weak self] in self?.showPicker(for: id) })
    }

    func updatePageChrome(_ state: WallpaperLibraryPresentationState) {
        let page = state.page
        let relationships = workspace.relationships
        let epoch = relationships.resetEpoch
        func action(_ title: String, _ perform: @escaping (WallpaperLibraryWindowComposition) -> Void) -> (
            String, () -> Void
        ) {
            (
                title,
                { [weak self] in
                    guard let self, self.permitsInput, self.workspace.presentation.page == page,
                        self.workspace.relationships.resetEpoch == epoch
                    else { return }
                    perform(self)
                }
            )
        }
        let filtered =
            !state.query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.query.hasFacets
        var message: String?
        var actions: [(String, () -> Void)] = []
        var actionIdentities: [AnyHashable] = []
        var notices = [workspace.recoveryMessage, state.lastError].compactMap { $0 }.filter { !$0.isEmpty }
        var noticeActions: [(String, () -> Void)] = []
        var noticeActionIdentities: [AnyHashable] = []
        // Compute against this render snapshot only if feedback consumes the result.
        lazy var dependencies =
            (try? WallpaperLibraryQuery.requiredProviders(
                page: state.page, state: state.query, relationships: relationships)) ?? []
        if state.page == .playlists {
            let total = workspace.relationships.playlists.count
            let visible = state.directoryEntries.count
            directory.setPullCountText(
                visible == total
                    ? String(localized: "\(total) playlists")
                    : String(localized: "Showing \(visible) of \(total) playlists"))
        } else if case .playlist = page {
            grid.scrollView.pullCountText = nil
        } else if !state.page.isRemoteBrowse {
            let total = state.queryResult.unfilteredCount
            let visible = state.queryResult.items.count
            let fullCountKnown: Bool
            switch page {
            case .videos, .images, .downloads:
                // The total precedes provider filtering. Keep the original
                // filtered dependencies below for empty/loading feedback.
                let allProviders =
                    (try? WallpaperLibraryQuery.requiredProviders(
                        page: page, state: .init(), relationships: workspace.relationships)) ?? []
                fullCountKnown = allProviders.isSubset(of: workspace.catalog.catalog.loadedProviders)
            default:
                // Relation pages include unresolved canonical placeholders.
                fullCountKnown = true
            }
            if fullCountKnown {
                grid.scrollView.pullCountText =
                    visible == total
                    ? String(localized: "\(total) wallpapers")
                    : String(localized: "Showing \(visible) of \(total) wallpapers")
            } else {
                grid.scrollView.pullCountText =
                    total > 0
                    ? (filtered
                        ? String(localized: "Showing \(visible) of \(total) loaded wallpapers")
                        : String(localized: "Loaded \(total) wallpapers")) : nil
            }
        }
        var failedProviders: Set<WallpaperProvider> = []
        for provider in [.pixabay] + OnlineImageSource.allCases.map(\.provider) {
            guard let scan = workspace.catalog.catalog.sourceScanStatuses[provider] else { continue }
            let notice: String
            switch scan.phase {
            case .loading where scan.hasSuccessfulScan && dependencies.contains(provider):
                notice =
                    provider == .pixabay
                    ? String(localized: "Refreshing downloaded Pixabay wallpapers…")
                    : String(localized: "Refreshing downloaded online images…")
            case .ready(let warnings) where !warnings.isEmpty && dependencies.contains(provider):
                let title =
                    provider == .pixabay
                    ? String(localized: "Downloaded from Pixabay:") : String(localized: "Online images:")
                notice = ([title] + warnings).joined(separator: "\n")
            case .failed(let reason) where dependencies.contains(provider):
                failedProviders.insert(provider)
                notice =
                    scan.hasSuccessfulScan
                    ? String(localized: "Refresh failed. The current content was kept.") + "\n" + reason : reason
            case .loading, .ready, .failed: continue
            }
            if !notices.contains(notice) { notices.append(notice) }
        }
        let scanFailed = !failedProviders.isEmpty
        if failedProviders.contains(.pixabay) {
            noticeActions.append(action(String(localized: "Retry Loading")) { $0.pixabay.refreshDownloadedContent() })
            noticeActionIdentities.append(WallpaperProvider.pixabay)
        }
        let failedSources = Set(OnlineImageSource.allCases.filter { failedProviders.contains($0.provider) })
        if !failedSources.isEmpty {
            noticeActions.append(
                action(String(localized: "Retry Loading Online Image")) { _ in
                    OnlineImageLibrary.shared.refreshLocal(failedSources)
                })
            noticeActionIdentities.append(failedSources)
        }
        func awaitsSource() -> Bool {
            let loaded = workspace.catalog.catalog.loadedProviders
            // The real dependencies are always inside the explicit filter, when present.
            let filter = state.query.providers
            if filter.isEmpty {
                if WallpaperProvider.allCases.allSatisfy(loaded.contains) { return false }
            } else if filter.isSubset(of: loaded) { return false }
            return !dependencies.isSubset(of: loaded)
        }
        if state.page == .playlists {
            if state.directoryEntries.isEmpty,
                !state.query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                message = String(localized: "No playlists match the filters")
                actions = [
                    action(String(localized: "Clear Search")) { composition in
                        var query = composition.workspace.presentation.queryState
                        query.search = ""
                        _ = composition.workspace.presentation.setQueryState(query)
                    }
                ]
                actionIdentities = [PageChromeEmptyActionIdentity.clearSearch]
            }
        } else if !state.page.isRemoteBrowse, state.queryResult.items.isEmpty {
            if scanFailed {
                message = String(localized: "No wallpapers to show right now")
            } else if awaitsSource() {
                message = String(localized: "Loading wallpaper…")
            } else if filtered {
                message = String(localized: "No wallpapers match the filters")
                actions = [
                    action(String(localized: "Clear Filters")) { composition in
                        var query = composition.workspace.presentation.queryState
                        query.search = ""
                        query.clearFacets()
                        _ = composition.workspace.presentation.setQueryState(query)
                    }
                ]
                actionIdentities = [PageChromeEmptyActionIdentity.clearFilters(state.page)]
            } else {
                switch state.page {
                case .videos, .images:
                    message =
                        state.page == .images
                        ? String(localized: "Import images to build your wallpaper library")
                        : String(localized: "Import videos to build your wallpaper library")
                    if commands.canImport {
                        actions = [action(String(localized: "Import")) { $0.commands.importFiles() }]
                        actionIdentities = [PageChromeEmptyActionIdentity.importPage(state.page)]
                    }
                case .downloads:
                    message = String(localized: "Downloaded wallpapers will appear here")
                case .recent: message = String(localized: "Wallpapers you’ve played will appear here")
                case .favorites: message = String(localized: "Wallpapers marked as Favorites will appear here")
                case .playlist:
                    message = String(localized: "Add wallpapers from the top to start building this playlist.")
                default: break
                }
            }
        }
        chrome.update(
            notices: notices, empty: message, noticeActions: noticeActions, actions: actions,
            errorEvent: state.lastErrorEvent, noticeActionIdentities: noticeActionIdentities,
            actionIdentities: actionIdentities)
    }

    func publishRemoteMode(_ page: WallpaperLibraryPage) {
        NotificationCenter.default.post(
            name: .steamWorkshopModeDidChange, object: nil,
            userInfo: ["enabled": page == .workshop])
        NotificationCenter.default.post(
            name: .pixabayModeDidChange, object: nil, userInfo: ["enabled": page == .pixabay])
    }

    func showPicker(for id: UUID) {
        guard permitsInput, commands.canOrganize, picker == nil else { return }
        let picker = WallpaperPlaylistPickerController(
            workspace: workspace, manager: manager, images: images, steam: steam,
            pixabay: pixabay, destination: .playlist(id), hostWindow: { [weak self] in self?.split.view.window })
        self.picker = picker
        picker.onClose = { [weak self] in self?.picker = nil }
        inspector.closePreview()
        picker.show()
    }

    func showCreatedPlaylistNotice(_ id: UUID) {
        guard let playlist = workspace.relationships.playlists.first(where: { $0.id == id }),
            let window = split.view.window
        else { return }
        let epoch = workspace.relationships.resetEpoch
        let page = workspace.presentation.page
        creationNotice.show(name: playlist.name, in: window) { [weak self] in
            guard let self, self.workspace.relationships.resetEpoch == epoch,
                self.workspace.collections?.isResetting != true, self.workspace.presentation.page == page,
                self.workspace.relationships.playlists.contains(where: { $0.id == id })
            else { return }
            self.navigate(to: .playlist(id))
        }
    }

    func restoreContentFocus() {
        if let browser = onlineImages.browser(for: workspace.presentation.page) {
            browser.requestFocus()
            return
        }
        guard !workspace.presentation.page.isRemoteBrowse, workspace.presentation.page != .playlists else { return }
        grid.collection.window?.makeFirstResponder(grid.collection)
    }

    func escape() {
        if inspector.previewReference != nil {
            inspector.closePreview()
        } else if inspector.inspectedReference != nil {
            inspector.closeInspector()
        } else if !playbackBar.closeQueue(animated: true, restoringFocus: true),
            workspace.presentation.selectionState.isSelecting
        {
            commands.toggleSelectionMode()
        }
    }

    /// The window is hidden, not retired: release transient surfaces and visible
    /// image demand, then resume the same composition on reopen. Keep the
    /// subscriptions; reviving a closed window without them leaves its stale
    /// grid visible while every action renders nothing.
    func suspendForWindowClose() {
        isSuspended = true
        playbackBar.setWindowVisible(false)
        onlineImages.close()
        creationNotice.dismiss()
        inspector.closeInspector()
        inspector.closePreview()
        for token in [sidebarDemand, directoryDemand, headerDemand] {
            artwork.setDemand(sourceToken: token, playlistIDs: [])
        }
        workspace.catalog.setVisibleReferences([], sourceToken: gridDemand)
        adapter.updateViewport(visible: [], prefetch: [])
        picker?.close()
        commands.playlists?.close()
    }

    func resumeAfterWindowOpen() {
        guard isSuspended else { return }
        isSuspended = false
        lastRenderSignature = nil
        publishRemoteMode(workspace.presentation.page)
        render()
    }
}
