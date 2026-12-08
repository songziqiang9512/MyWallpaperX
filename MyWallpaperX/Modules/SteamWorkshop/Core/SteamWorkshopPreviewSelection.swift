import AppKit

/// Browse, subscriptions and downloads use the same installed preview decision.
/// No directory scan: a failed/missing local preview falls through in PreviewState.
func steamWorkshopPreviewSources(item: SteamWorkshopBrowserItem, record: SteamWorkshopDownloadRecord?) -> (primary: URL?, fallback: URL?) {
    let remote = [item.previewImageURL, record?.browserItem?.previewImageURL]
        .compactMap { $0 }.first { !$0.isFileURL }
    if record?.status == .ready, let local = record?.previewURL, local.isFileURL {
        return (local, remote)
    }
    return (item.previewImageURL ?? remote, remote)
}
