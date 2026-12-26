import AppKit

/// The menu and Return share a fixed recovery command, not the rendered row.
@MainActor enum WallpaperLibraryDownloadRecovery {
    static func makePrimaryAction(for item: WallpaperContentItem, workspace: WallpaperLibraryWorkspace,
                                  steam: SteamWorkshopService, pixabay: PixabayService) -> (() -> Void)? {
        guard let command = capture(for: item, in: workspace, steam: steam, pixabay: pixabay, menu: false) else { return nil }
        return { command.perform(.retry) }
    }

    static func makeMenu(for item: WallpaperContentItem, workspace: WallpaperLibraryWorkspace,
                         steam: SteamWorkshopService, pixabay: PixabayService,
                         includeSourcePage: Bool = true) -> NSMenu? {
        guard let command = capture(for: item, in: workspace, steam: steam, pixabay: pixabay, menu: true) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if command.canRetry {
            menu.addItem(ActionMenuItem(title: String(localized: "Redownload"), symbol: "arrow.down.circle") { command.perform(.retry) })
        }
        if includeSourcePage {
            menu.addItem(ActionMenuItem(title: command.target.sourceTitle, symbol: "safari") { command.perform(.sourcePage) })
        }
        return menu
    }

    private enum Action { case retry, sourcePage }
    private enum Target {
        case steam(account: Int)
        case pixabay(id: Int)
        case onlineImage

        var sourceTitle: String {
            switch self {
            case .steam: String(localized: "View Workshop Page")
            case .pixabay: String(localized: "View Original Page on Pixabay")
            case .onlineImage: String(localized: "View Original Page")
            }
        }
    }

    private struct Command {
        let target: Target
        let canRetry: Bool
        let perform: (Action) -> Void
    }

    private static func capture(for item: WallpaperContentItem, in workspace: WallpaperLibraryWorkspace,
                                steam: SteamWorkshopService, pixabay: PixabayService, menu: Bool) -> Command? {
        guard workspace.presentation.canEditCollections, workspace.collections?.isResetting == false else { return nil }
        let reference = item.reference, epoch = workspace.relationships.resetEpoch, page = workspace.presentation.page
        let canRetry = !item.capabilities.contains(.play) && matchesSourceIdentity(item, in: workspace)
        guard menu || canRetry else { return nil }
        let target: Target
        switch reference.provider {
        case .steamWorkshop:
            // Independent video:<stem> records have no remote work to recover.
            guard steam.recoveryWorkshopDetailURL(itemID: reference.sourceID) != nil else { return nil }
            target = .steam(account: steam.steamServiceClient.accountEpoch)
        case .pixabay:
            // Bind the stable ID, never a temporary CDN URL.
            guard let id = Int(reference.sourceID), id > 0, String(id).utf8.elementsEqual(reference.sourceID.utf8) else { return nil }
            target = .pixabay(id: id)
        case .wallhaven, .pixiv:
            target = .onlineImage
        default:
            return nil
        }
        // A recovery menu requires missing content. Return may instead use
        // the original source's live retry capability without a relationship.
        if menu || !downloadable(item) {
            guard let current = currentRow(reference, in: workspace), missing(current, in: workspace) else { return nil }
            if case .steam = target, steam.latestDownloadRecord(for: reference.sourceID) != nil { return nil }
        } else if case .onlineImage = target, remoteRecord(reference) == nil {
            return nil
        }

        return .init(target: target, canRetry: canRetry) { [weak workspace, weak steam, weak pixabay] action in
            guard let workspace, workspace.relationships.resetEpoch == epoch, workspace.presentation.page == page,
                  workspace.presentation.canEditCollections, workspace.collections?.isResetting == false else { return }
            if case let .steam(account) = target, steam?.steamServiceClient.accountEpoch != account { return }
            guard let current = currentRow(reference, in: workspace) else { return }
            if action == .retry, current.capabilities.contains(.play) { return }
            switch (target, action) {
            case (.steam, .retry):
                guard let steam, downloadable(current)
                    || (missing(current, in: workspace) && steam.latestDownloadRecord(for: reference.sourceID) == nil) else { return }
                steam.downloadWorkshopItem(id: reference.sourceID, pageTitle: current.title)
            case (.steam, .sourcePage):
                guard missing(current, in: workspace) else { return }
                steam?.openWorkshopDetailPage(itemID: reference.sourceID)
            case let (.pixabay(id), .retry):
                guard downloadable(current) || missing(current, in: workspace) else { return }
                pixabay?.retryDownload(id: id)
            case let (.pixabay(id), .sourcePage):
                guard missing(current, in: workspace) else { return }
                pixabay?.openVideoSourcePage(id: id)
            case (.onlineImage, .retry):
                guard remoteRecord(reference) != nil else { return }
                OnlineImageLibrary.shared.retry(reference)
            case (.onlineImage, .sourcePage):
                guard current.publishedAvailability == .unavailable, let record = remoteRecord(reference) else { return }
                NSWorkspace.shared.open(record.sourceURL)
            }
        }
    }

    private static func downloadable(_ item: WallpaperContentItem) -> Bool {
        !item.capabilities.intersection([.download, .retryDownload, .retryUpdate]).isEmpty
    }

    private static func currentRow(_ reference: WallpaperReference, in workspace: WallpaperLibraryWorkspace) -> WallpaperContentItem? {
        guard let current = try? workspace.content(for: reference), current.reference == reference,
              matchesSourceIdentity(current, in: workspace) else { return nil }
        return current
    }

    private static func matchesSourceIdentity(_ item: WallpaperContentItem, in workspace: WallpaperLibraryWorkspace) -> Bool {
        if item.providerReference == item.reference { return true }
        // Only a proven alias may reconnect a missing, retained Video backing.
        guard item.providerReference.provider == .videoLibrary,
              let canonical = try? WallpaperLibraryQuery.canonicalReferences([item.providerReference], relationships: workspace.relationships) else { return false }
        return canonical[item.providerReference] == item.reference
    }

    private static func remoteRecord(_ reference: WallpaperReference) -> OnlineImageLocalRecord? {
        guard let record = OnlineImageLibrary.shared.record(for: reference), !record.isLocalOnly else { return nil }
        return record
    }

    private static func missing(_ current: WallpaperContentItem, in workspace: WallpaperLibraryWorkspace) -> Bool {
        guard current.publishedAvailability == .unavailable else { return false }
        if current.reference.provider == .wallhaven || current.reference.provider == .pixiv {
            return remoteRecord(current.reference) != nil
        }
        return (try? WallpaperLibraryQuery.hasRetainedRelationship(current.reference, in: workspace.relationships)) == true
    }
}
