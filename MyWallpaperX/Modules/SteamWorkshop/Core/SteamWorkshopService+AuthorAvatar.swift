import Foundation

extension SteamWorkshopService {
    /// Older detail caches predate the creator avatar field. Enrich only when
    /// the visible detail has no avatar and a creator profile URL exists. The
    /// task is service-owned so item switches and explicit detail refreshes can
    /// cancel it instead of letting an older response overwrite newer details.
    func loadSelectedAuthorAvatarIfNeeded() {
        guard let item = selectedDownloadInspectorItem ?? selectedBrowserItem,
            item.authorAvatarURL == nil,
            Self.creatorID(from: item.authorProfileURL) != nil,
            !authorAvatarAttemptedIDs.contains(item.id),
            authorAvatarInFlightItemID == nil,
            selectedItemDetailTask == nil
        else { return }
        authorAvatarInFlightItemID = item.id
        authorAvatarTask = Task { [weak self] in
            guard let self else { return }
            do {
                let refreshed = try await self.fetchWorkshopItemViaSteamKit(fallback: item)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled,
                        (self.selectedDownloadInspectorItem ?? self.selectedBrowserItem)?.id == item.id
                    else { return }
                    self.authorAvatarTask = nil
                    self.authorAvatarInFlightItemID = nil
                    self.authorAvatarAttemptedIDs.insert(item.id)
                    if self.selectedDownloadInspectorItem?.id == item.id {
                        self.selectedDownloadInspectorItem = refreshed
                        self.selectedDownloadDetailItem = refreshed
                        self.selectedDownloadDetailError = nil
                        self.mergeBrowserItem(refreshed)
                        self.persistRefreshedDownloadMetadata(refreshed)
                    } else if self.selectedBrowserItem?.id == item.id {
                        self.selectedBrowserItem = refreshed
                        self.selectedBrowserItemError = nil
                        self.mergeBrowserItem(refreshed)
                        Self.saveDetailCache(item: refreshed)
                    }
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.authorAvatarTask = nil
                    self.authorAvatarInFlightItemID = nil
                }
            }
        }
    }

    func cancelSelectedAuthorAvatar() {
        authorAvatarTask?.cancel()
        authorAvatarTask = nil
        authorAvatarInFlightItemID = nil
    }
}
