import Foundation

struct SteamWorkshopPendingDownloadRequest {
    let id: String
    let pageTitle: String?
    let item: SteamWorkshopBrowserItem?
    /// Created only at an explicit user download admission. Recovered jobs
    /// have no in-memory callback and cannot revive a later library exclusion.
    var libraryRestoration: (() -> Void)? = nil
    /// Retry a failed pause write only for this exact stopped transfer.
    var unsavedPauseKey: String? = nil
}

/// Session-only, keyed by job and attempt. Never a durable queue state.
enum SteamWorkshopDownloadStop {
    case pause
    case cancel(showFeedback: Bool)
    case settling

    var cancellationFeedback: Bool? {
        if case .cancel(let showFeedback) = self { return showFeedback }
        return nil
    }
}
