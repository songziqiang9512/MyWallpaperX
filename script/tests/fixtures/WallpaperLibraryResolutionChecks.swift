import Foundation

nonisolated func verifyDimensionQueryReuse(_ relations: UserCollectionsSnapshot) throws -> [String: Bool] {
    let labels: [String?] = ["3840 x 2160", "1920×1080", "2560X1440", nil, "1920xxx1080"]
    func card(_ offset: Int, label: String?) -> WallpaperContentItem {
        let reference = WallpaperReference(provider: .steamWorkshop, sourceID: String(offset))
        return .init(reference: reference, providerReference: reference, locator: .init(), title: "Fixture",
                     kind: .video, publishedAvailability: .available, capabilities: [.play], metadata: .init(resolutionText: label),
                     acquisition: .idle, update: .idle, aliases: [])
    }
    let rows = (0..<640).map { card($0, label: labels[$0 % labels.count]) }
    var result: [String: Bool] = [:]
    var start = WallpaperLibraryQuery.resolutionParses
    let first = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.uhd4k, .fhd], sort: .sourceOrder),
        catalog: .init(downloads: rows), relationships: relations)
    result["download-resolution-filter-parses-each-repeated-nonempty-label-once"] =
        first.unfilteredCount == 640 && first.items == rows.enumerated().filter { $0.offset % labels.count < 2 }.map(\.element)
        && WallpaperLibraryQuery.resolutionParses - start == 4

    // Every query gets a fresh acceptance decision, including after a
    // facet switch, a cap with more than 16 spellings, and oversized labels.
    start = WallpaperLibraryQuery.resolutionParses
    let next = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.unknown, .qhd], sort: .sourceOrder),
        catalog: .init(downloads: rows), relationships: relations)
    result["download-resolution-switch-never-reuses-previous-facet-acceptance"] =
        next.unfilteredCount == 640 && next.items == rows.enumerated().filter { $0.offset % labels.count >= 2 }.map(\.element)
        && WallpaperLibraryQuery.resolutionParses - start == 4
    let many = (0..<60).map { i in
        let label = i % 3 == 0 ? String(repeating: " ", count: 64) + "1920 x 1080\t" : "\(720 + i) × 480"
        return card(i, label: label)
    }
    let range = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.fhd], sort: .sourceOrder),
        catalog: .init(downloads: many), relationships: relations)
    result["resolution-cap-and-long-labels-do-not-change-accepted-format"] =
        range.unfilteredCount == 60 && range.items == many.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
    return result
}

nonisolated func verifySparseDirectoryRunOrder() throws -> [String: Bool] {
    let date = Date(timeIntervalSince1970: 12)
    let visible = WallpaperPlaylist(name: "Café", createdAt: date, sidebarRank: 5)
    let peer = WallpaperPlaylist(name: "Cafe second", createdAt: date, sidebarRank: 0)
    let others = (0..<10).map { WallpaperPlaylist(name: "other \($0)", createdAt: date, sidebarRank: $0) }
    let ids = ["A", "B", "caf\u{e9}", "cafe\u{301}"].map { WallpaperReference(provider: .videoLibrary, sourceID: $0) }
    func member(_ list: WallpaperPlaylist, _ i: Int, _ position: Int) -> WallpaperPlaylistMember {
        .init(playlistID: list.id, reference: ids[i], position: position, addedAt: date)
    }
    let unrelated = others.flatMap { list in (0..<240).map { member(list, $0 % ids.count, $0) } }
    let rows = [member(visible, 1, Int.max)] + unrelated.prefix(511)
        + [member(visible, 0, Int.min), member(visible, 1, Int.min), member(peer, 1, 0)]
        + unrelated.dropFirst(511) + [member(visible, 2, Int.min), member(visible, 3, Int.min)]
    func query(_ rows: [WallpaperPlaylistMember], _ search: String) throws -> [WallpaperPlaylistDirectoryEntry] {
        let snapshot = UserCollectionsSnapshot(revision: 1, resetEpoch: UUID(), playlists: [visible, peer] + others,
            members: rows, favorites: [], recent: [], aliases: [], locators: [])
        return try WallpaperLibraryQuery.directory(state: .init(search: search), catalog: .init(), relationships: snapshot)
    }
    let selected = try query(Array(rows), "  caFE  ")
    let grouped = rows.filter { $0.playlistID == visible.id } + rows.filter { $0.playlistID != visible.id }
    let longRunResult = try query(grouped, "café")
    let all = try query(Array(rows), "")
    return [
        "sparse-directory-runs-retain-repeated-list-order-and-byte-exact-members": selected.map(\.id) == [peer.id, visible.id]
            && selected.map(\.count) == [1, 4] && selected.map(\.coverReference) == [ids[1], ids[0]],
        "sparse-directory-filter-matches-directory-facts-for-chunked-and-contiguous-rows": longRunResult == selected
            && all.filter { $0.id == visible.id || $0.id == peer.id } == selected,
    ]
}

nonisolated func verifyPlaylistMemberOrders() throws -> [String: Bool] {
    let peers = ["stable-a", "stable-b", "stable-c"].map { WallpaperReference(provider: .videoLibrary, sourceID: $0) }
    let shelf = WallpaperPlaylist(name: "Manual order", createdAt: .distantPast, sidebarRank: 1)
    let catalog = WallpaperLibraryCatalog(videos: peers.map { reference in
        .init(reference: reference, providerReference: reference, locator: .init(), title: reference.sourceID,
              kind: .video, publishedAvailability: .available, capabilities: [.play], metadata: .init(),
              acquisition: .idle, update: .idle, aliases: [])
    })
    let ordered = zip(peers, [Int.min, 8, 8]).map { reference, position in
        WallpaperPlaylistMember(playlistID: shelf.id, reference: reference, position: position, addedAt: .distantPast)
    }
    var checks: [String: Bool] = [:]
    for (label, members, expected) in [("ordered", ordered, peers),
        ("unordered-with-ties", [ordered[2], ordered[1], ordered[0]], [peers[0], peers[2], peers[1]])] {
        let unrelated = WallpaperPlaylistMember(playlistID: UUID(), reference: peers[2], position: -7, addedAt: .distantPast)
        let relations = UserCollectionsSnapshot(revision: 1, resetEpoch: UUID(), playlists: [shelf],
            members: [members[0], unrelated] + Array(members.dropFirst()), favorites: [], recent: [], aliases: [], locators: [])
        let state = WallpaperLibraryQueryState(sort: .sourceOrder)
        let page = WallpaperLibraryPage.playlist(shelf.id)
        let shown = try WallpaperLibraryQuery.project(page: page, state: state, catalog: catalog, relationships: relations)
        checks["playlist-member-\(label)-retains-position-order-and-stable-ties"] = shown.items.map(\.reference) == expected
    }
    return checks
}
