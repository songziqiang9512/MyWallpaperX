import Foundation

/// Browse, subscriptions and downloads use the same installed preview decision.
/// No directory scan: a failed/missing local preview falls through in PreviewState.
func steamWorkshopPreviewSources(item: SteamWorkshopBrowserItem? = nil, record: SteamWorkshopDownloadRecord?) -> (primary: URL?, fallback: URL?) {
    func remoteURL(_ url: URL?) -> URL? {
        guard let url, !url.isFileURL else { return nil }
        return url
    }
    // Without a rendered card, read the same preview field that displayItem
    // or fallbackDisplayItem would supply; do not create the full browser item.
    let browserURL = record?.browserItem?.previewImageURL
    let preferred = if let item { item.previewImageURL } else { record?.previewURL ?? browserURL }
    let remote = remoteURL(preferred) ?? remoteURL(browserURL)
    if record?.status == .ready, let local = record?.previewURL, local.isFileURL {
        return (local, remote)
    }
    return (preferred ?? remote, remote)
}
