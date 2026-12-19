import Foundation

struct WallpaperLibraryRenderSignature: Equatable {
    let page: WallpaperLibraryPage
    var query: WallpaperLibraryQueryState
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
    // Synthesized equality can reject a changed revision or selection before scanning a rebuilt page.
    let items: [WallpaperContentItem]

    func hasSamePlaybackInputs(as other: Self) -> Bool {
        sequenceReference == other.sequenceReference && sequenceTicket == other.sequenceTicket && ticket == other.ticket
            && pendingReference == other.pendingReference && pendingSequenceTicket == other.pendingSequenceTicket
            && pendingRuntimeTicket == other.pendingRuntimeTicket
    }

    struct SourceRevision: Equatable {
        let catalog: UInt64
        let projection: UInt64
        let relationships: Int64
        let resetEpoch: UUID
    }

    var sourceRevision: SourceRevision {
        .init(catalog: catalogRevision, projection: projectionRevision, relationships: relationshipsRevision, resetEpoch: resetEpoch)
    }

    func hasSameSourceInputs(as other: Self) -> Bool {
        guard sourceRevision == other.sourceRevision else { return false }
        // Remote grids own their own rows. Only the downloaded-card projection
        // is shared; the full render signature still switches hosts and actions.
        if page.isRemoteBrowse, other.page.isRemoteBrowse, items.isEmpty, other.items.isEmpty { return true }
        var query = self.query, otherQuery = other.query
        query.preferredColumns = 5; otherQuery.preferredColumns = 5
        query.scrollAnchor = nil; otherQuery.scrollAnchor = nil
        query.scrollOffset = nil; otherQuery.scrollOffset = nil
        query.scrollAtTop = nil; otherQuery.scrollAtTop = nil
        return page == other.page && query == otherQuery && items == other.items
    }
}
