#if DEBUG
import Foundation

extension WallpaperManager {
    /// Explicit diagnostic resources need not be published in a user's catalog.
    /// They still enter the original product transaction through one fixed source.
    @discardableResult
    func requestDiagnosticPlayback(reference: WallpaperReference, runtime: WallpaperRuntimeKind,
                                   cause: WallpaperPlaybackCause = .userSelection,
                                   prepare: @escaping (WallpaperPlaybackSequence.Pending) -> Bool) -> PlaybackSwitchTicket? {
        guard let snapshot = try? WallpaperPlaybackSequence.Snapshot(source: .single(reference), revision: 0,
            entries: [.init(reference: reference, runtime: runtime, isPlayable: true)]),
            let proposal = libraryPlaybackSequence.proposeSelection(reference, from: snapshot, cause: cause) else { return nil }
        return dispatchLibraryPlayback(proposal, prepare: prepare)
    }

    @discardableResult
    func requestDiagnosticVideo(_ wallpaper: VideoWallpaper) -> PlaybackSwitchTicket? {
        requestDiagnosticPlayback(reference: .init(provider: .videoLibrary, sourceID: wallpaper.id), runtime: .video) { [weak self] pending in
            guard let self else { return false }
            self.setAsWallpaper(wallpaper, libraryPending: pending)
            return true
        }
    }
}
#endif
