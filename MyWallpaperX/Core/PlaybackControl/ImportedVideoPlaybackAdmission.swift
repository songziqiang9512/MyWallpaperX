import Foundation

/// A download source hands its owned file to the one existing product importer.
typealias ImportedVideoPlaybackSubmission = @MainActor (
    WallpaperReference, URL, WallpaperPlaybackSequence.Pending, PlaybackResourceLifetime?
) -> Bool

/// The existing product selection and autoplay gate travel together from the
/// download click through asynchronous metadata/import work. This value owns
/// neither an intent counter nor a second playback transaction.
nonisolated struct ImportedVideoPlaybackAdmission: Equatable, Sendable {
    let autoplayToken: ImportedVideoAutoplayGate.Token
    /// The download's source identity is distinct from a retained library alias.
    let reference: WallpaperReference
    let libraryPending: WallpaperPlaybackSequence.Pending
    var ticket: PlaybackSwitchTicket { libraryPending.ticket }
}
