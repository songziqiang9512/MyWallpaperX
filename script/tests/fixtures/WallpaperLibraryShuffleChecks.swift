import Foundation
extension String {
    nonisolated init(localized value:String){self=value}
    nonisolated init(localized value:String,defaultValue:String,comment:String){self=defaultValue}
}
nonisolated struct StubPlayback {
    struct Entry { let reference: WallpaperReference }
    struct Proposal { let entry: Entry }
    struct Pending { let proposal: Proposal }
    struct Commit { let reference: WallpaperReference }
    var committed: Commit? = nil
    var pending: Pending? = nil
}
@MainActor final class Manager {
    var libraryPlaybackSequence=StubPlayback()
    var randomRequests:UInt64=0
    func setRandomPlaybackEnabled(_ value:Bool){precondition(value);randomRequests &+= 1}
}
@MainActor final class Workspace {
    var query:WallpaperLibraryQueryState = .init()
    var page:WallpaperLibraryPage
    var relationships:UserCollectionsSnapshot
    struct P { var queryResult:WallpaperLibraryPageResult }
    private(set) var presentation=P(queryResult:.init(items:[],unfilteredCount:0))
    private(set) var activeReference:WallpaperReference?
    var played:UInt64=0
    var handle:((WallpaperReference)->Void)?
    init(page:WallpaperLibraryPage,relationships:UserCollectionsSnapshot){self.page=page;self.relationships=relationships}
    func accept(_ stock:WallpaperLibraryCatalog) throws {
        presentation.queryResult=try WallpaperLibraryQuery.prepareLocation(page:page,state:query,catalog:stock,relationships:relationships,omitsPendingMembers:true,locating:nil).countingPlaylistPlayability().materialized()
    }
    func setRows(_ items:[WallpaperContentItem]){presentation.queryResult = .init(items:items,unfilteredCount:items.count)}
    func play(_ reference:WallpaperReference){played &+= 1;activeReference=reference;handle?(reference)}
}
@MainActor final class Current {
    let manager=Manager();let workspace:Workspace
    init(_ w:Workspace){workspace=w}
    // CURRENT
}
@MainActor final class Parent {
    let manager=Manager();let workspace:Workspace
    init(_ w:Workspace){workspace=w}
    // PARENT
}
@main struct Trial {
    nonisolated static func ref(_ index:Int)->WallpaperReference { .init(provider:.videoLibrary,sourceID:String(index)) }
    nonisolated static func row(_ index:Int,_ playable:Bool=true)->WallpaperContentItem {
        let r=ref(index)
        return .init(reference:r,providerReference:r,locator:.init(path:"/item-\(index)",mediaKind:.video),title:"Item \(index)",kind:.video,
            publishedAvailability:playable ? .available : .unavailable,capabilities:playable ? [.play,.inspect] : [.inspect],
            metadata:.init(),acquisition:.idle,update:.idle,aliases:[])
    }
    @MainActor static func main() throws {
        let count=128, list=WallpaperPlaylist(name:"Common",sidebarRank:0)
        let date=Date(timeIntervalSince1970:1)
        let source=(0..<count).map{row($0)}
        let catalog=WallpaperLibraryCatalog(videos:source,loadedProviders:[.videoLibrary])
        let canonical=ref(0), alias=ref(-1), pendingID=ref(1)
        let relation=UserCollectionsSnapshot(revision:1,resetEpoch:UUID(),playlists:[list],
            members:source.enumerated().map{.init(playlistID:list.id,reference:$0.element.reference,position:$0.offset,addedAt:date)},
            favorites:[],recent:[],aliases:[.init(alias:alias,canonical:canonical,proof:.explicitUserRelocation)],locators:[])
        let w1=Workspace(page:.playlist(list.id),relationships:relation)
        let w2=Workspace(page:.playlist(list.id),relationships:relation)
        try w1.accept(catalog);try w2.accept(catalog)
        let a=Parent(w1),b=Current(w2)
        func state(_ current:WallpaperReference?,_ pending:WallpaperReference?) {
            for mgr in [a.manager,b.manager] {
                mgr.libraryPlaybackSequence.committed=current.map{.init(reference:$0)}
                mgr.libraryPlaybackSequence.pending=pending.map{.init(proposal:.init(entry:.init(reference:$0)))}
            }
        }
        var checks:[String:Bool]=[:]
        state(alias,pendingID)
        for _ in 0..<200 { a.playDisplayed(random:true);b.playDisplayed(random:true)
            if count>2 { precondition([w1.activeReference,w2.activeReference].allSatisfy { value in value.map { $0 != canonical && $0 != pendingID } == true }) }
        }
        checks["actual-command-uses-current-projection-and-canonical-fresh-rows"] =
            w2.presentation.queryResult.items==w1.presentation.queryResult.items && a.manager.randomRequests==b.manager.randomRequests
        // These exhaust all enumerated sample/fallback choices, not a flaky
        // statistical threshold. Each duplicate occupies its original slot.
        let mids=(0..<62).map{row(100+$0)}
        let mixed=[row(0),row(1),row(2),row(2),row(3),row(4,false)]+mids
        let eligible=[2,3,4]+Array(6..<mixed.count), outcomes=eligible.count * mixed.count
        var bins:[Int:Int]=[:]
        for p in mixed.indices {
            for e in eligible.indices {
                var draws = 0
                let pick=Current.randomDisplayedIndex(mixed,playableCount:mixed.count-1,current:canonical,pending:pendingID) { sut in
                    draws += 1
                    if draws == 1 { precondition(sut==mixed.indices);return p }
                    precondition(sut==eligible.indices);return e
                }
                bins[pick!,default:0]+=1
            }
        }
        checks["uniform-position-distribution-and-twofold-duplicate-weight"] =
            Set(bins.keys)==Set(eligible) && bins.values.allSatisfy { $0*eligible.count==outcomes }
        let cold = mids.indices.map { row(200+$0, false) }
        let onlyPending=[row(1),row(1)]+cold
        let pendingOnly=Current.randomDisplayedIndex(onlyPending,playableCount:2,current:canonical,pending:pendingID) { $0.last! }
        checks["pending-is-a-fallback-when-fresh-is-empty"] = pendingOnly==1
        let small = Array(mixed.prefix(63))
        var requestedSmall: [Range<Int>] = []
        let chosenSmall = Current.randomDisplayedIndex(small, playableCount:small.count-1, current: canonical, pending: pendingID) {
            requestedSmall.append($0); return 1
        }
        let boundary = Array(mixed.prefix(64))
        var requestedBoundary: [Range<Int>] = []
        let chosenBoundary = Current.randomDisplayedIndex(boundary, playableCount:boundary.count-1, current: canonical, pending: pendingID) {
            requestedBoundary.append($0); return 4
        }
        checks["63-keeps-original-pool-and-64-can-use-the-quick-probe"] = requestedSmall == [0..<(eligible.count - (mixed.count-small.count))]
            && chosenSmall == 3 && requestedBoundary == [boundary.indices] && chosenBoundary == 4

        checks["real-filtered-play-count-has-strict-three-quarter-cutoff"] = try [
            (64, 48, false), (64, 49, true), (65, 48, false), (65, 49, true), (67, 50, false), (67, 51, true)
        ].allSatisfy { total, playable, takesFastPath in
            let stillReference = WallpaperReference(provider: .staticImageLibrary, sourceID: "filtered-still")
            let still = WallpaperContentItem(reference: stillReference, providerReference: stillReference,
                locator: .init(path: "/photo.png", mediaKind: .image), title: "Photo", kind: .image,
                publishedAvailability: .available, capabilities: [.play,.inspect], metadata: .init(),
                acquisition: .idle, update: .idle, aliases: [])
            let members = Array(relation.members.prefix(total)) + [.init(
                playlistID: list.id, reference: stillReference, position: total, addedAt: date)]
            let built = WallpaperLibraryCatalog(videos: (0..<total).map { row($0, $0 < playable) },
                                                images: [still], loadedProviders: [.videoLibrary,.staticImageLibrary])
            let projection = Workspace(page: .playlist(list.id), relationships: .init(
                revision: relation.revision, resetEpoch: relation.resetEpoch, playlists: [list], members: members,
                favorites: [], recent: [], aliases: relation.aliases, locators: []))
            projection.query = .init(kinds: [.video], sort: .sourceOrder)
            try projection.accept(built)
            let result = projection.presentation.queryResult
            var draws: [Range<Int>] = []
            let chosen = Current.randomDisplayedIndex(result.items, playableCount: result.playlistPlayableCount,
                                                       current: nil, pending: nil) {
                draws.append($0)
                return 0
            }
            return result.unfilteredCount == total + 1 && result.items.count == total && result.playlistPlayableCount == playable
                && draws == [0..<(takesFastPath ? total : playable)] && chosen == 0
        }

        checks["current-only-has-no-alternative"] =
            Current.randomDisplayedIndex([row(0),row(0)]+cold,playableCount:2,current:canonical,pending:pendingID) { $0.last! } == nil
        checks["empty-never-asks-for-randomness"] =
            Current.randomDisplayedIndex([],playableCount:0,current:nil,pending:nil) { _ in preconditionFailure() } == nil
        let allBad=[row(0,false),row(1,false)]+cold
        for core in [w1,w2] {core.setRows(allBad)}
        let previous=[w1.played,w2.played]
        a.playDisplayed(random:true);b.playDisplayed(random:true)
        checks["unavailable-projection-never-switches-mode-or-plays"] = [w1.played,w2.played]==previous
        let single=WallpaperLibraryCatalog(videos:source.indices.map{row($0,$0==1)},loadedProviders:[.videoLibrary])
        state(alias,nil)
        try w1.accept(single);try w2.accept(single)
        a.playDisplayed(random:true);b.playDisplayed(random:true)
        checks["replacement-source-capabilities-used-on-the-next-action"] =
            w1.activeReference==w2.activeReference && (count < 2 || w2.activeReference==pendingID)
        checks["fallback-to-visible-first-retains-business-behavior"] =
            Current.randomDisplayedIndex([row(0),row(1,false)],playableCount:1,current:canonical,pending:nil){_ in preconditionFailure()} == nil
        print(String(decoding:try JSONSerialization.data(withJSONObject:checks,options:.sortedKeys),as:UTF8.self))
    }
}
