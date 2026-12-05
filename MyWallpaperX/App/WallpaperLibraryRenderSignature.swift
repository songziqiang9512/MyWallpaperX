import Foundation

struct WallpaperLibraryRenderSignature: Equatable {
    let page: WallpaperLibraryPage
    var query: WallpaperLibraryQueryState
    let items: [WallpaperContentItem]
    let selection: WallpaperLibrarySelectionState
    let catalogRevision: UInt64
    let projectionRevision: UInt64
    let relationshipsRevision: Int64
    let resetEpoch: UUID
    let sequenceReference: WallpaperReference?
    let sequenceTicket: PlaybackSwitchTicket?
    let ticket: PlaybackSwitchTicket?
    let pendingReference: WallpaperReference?
    let pendingSequenceTicket: PlaybackSwitchTicket?
    let pendingRuntimeTicket: PlaybackSwitchTicket?
    let canEdit: Bool
    let recoveryNotice: String?
    let operationError: String?
    let operationErrorEvent: UInt64
    let visible: Bool

    func hasSamePlaybackInputs(as other: Self) -> Bool {
        sequenceReference == other.sequenceReference && sequenceTicket == other.sequenceTicket && ticket == other.ticket
            && pendingReference == other.pendingReference && pendingSequenceTicket == other.pendingSequenceTicket
            && pendingRuntimeTicket == other.pendingRuntimeTicket
    }

    func hasSameSourceInputs(as other: Self) -> Bool {
        var query = self.query, otherQuery = other.query
        query.preferredColumns = 5; otherQuery.preferredColumns = 5
        query.scrollAnchor = nil; otherQuery.scrollAnchor = nil
        query.scrollOffset = nil; otherQuery.scrollOffset = nil
        query.scrollAtTop = nil; otherQuery.scrollAtTop = nil
        return page == other.page && catalogRevision == other.catalogRevision && projectionRevision == other.projectionRevision
            && relationshipsRevision == other.relationshipsRevision && resetEpoch == other.resetEpoch
            && query == otherQuery && items == other.items
    }
}
