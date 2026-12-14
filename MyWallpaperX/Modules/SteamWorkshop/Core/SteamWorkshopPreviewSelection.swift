import AppKit

/// Browse, subscriptions and downloads use the same installed preview decision.
/// No directory scan: a failed/missing local preview falls through in PreviewState.
func steamWorkshopPreviewSources(item: SteamWorkshopBrowserItem, record: SteamWorkshopDownloadRecord?) -> (primary: URL?, fallback: URL?) {
    func remoteURL(_ url: URL?) -> URL? {
        guard let url, !url.isFileURL else { return nil }
        return url
    }
    let remote = remoteURL(item.previewImageURL) ?? remoteURL(record?.browserItem?.previewImageURL)
    if record?.status == .ready, let local = record?.previewURL, local.isFileURL {
        return (local, remote)
    }
    return (item.previewImageURL ?? remote, remote)
}
