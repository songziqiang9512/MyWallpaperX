import Foundation

/// Existing source owners supply these published projections. Browser results
/// never enter the local catalog, and queries do not scan or mutate a service.
nonisolated struct WallpaperLibraryCatalog: Sendable {
    var videos: [WallpaperContentItem] = []
    var images: [WallpaperContentItem] = []
    var downloads: [WallpaperContentItem] = []
    /// Original source task/account exclusions affect only My Downloads.
    /// Keep full source facts for explicit playback and mixed playlists.
    var excludedDownloadReferences: Set<WallpaperReference> = []
    var sessionHiddenDownloadReferences: Set<WallpaperReference> = []
    var revision: UInt64 = 0
    /// A successful empty source is different from its initial empty value.
    var loadedProviders: Set<WallpaperProvider> = []
    /// Source-owned scan facts reach feedback without another scanner/error owner.
    var sourceScanStatuses: [WallpaperProvider: WallpaperSourceScanStatus] = [:]
}

nonisolated struct WallpaperLibraryPageResult: Sendable {
    let items: [WallpaperContentItem]
    let unfilteredCount: Int
    let playlistPlayableCount: Int

    init(items: [WallpaperContentItem], unfilteredCount: Int, playlistPlayableCount: Int = 0) {
        self.items = items
        self.unfilteredCount = unfilteredCount
        self.playlistPlayableCount = playlistPlayableCount
    }
}

nonisolated enum WallpaperLibraryQuery {
    /// Exact projection rows before their display-only ordering is needed.
    /// Only an unsuccessful locate can store a deferred ordering.
    struct PreparedLocation: Sendable {
        let result: WallpaperLibraryPageResult
        let ordering: (@Sendable ([WallpaperContentItem]) -> [WallpaperContentItem])?

        init(_ result: WallpaperLibraryPageResult,
             ordering: (@Sendable ([WallpaperContentItem]) -> [WallpaperContentItem])? = nil) {
            self.result = result
            self.ordering = ordering
        }

        func countingPlaylistPlayability() -> Self {
            let count = result.items.indices.count { result.items[$0].capabilities.contains(.play) }
            return .init(.init(items: result.items, unfilteredCount: result.unfilteredCount, playlistPlayableCount: count),
                         ordering: ordering)
        }

        func materialized() -> WallpaperLibraryPageResult {
            guard let ordering else { return result }
            return .init(items: ordering(result.items), unfilteredCount: result.unfilteredCount,
                         playlistPlayableCount: result.playlistPlayableCount)
        }
    }

    /// Readiness follows the page's real source dependencies, before search,
    /// status or media filters can hide an as-yet-unloaded member.
    static func requiredProviders(page: WallpaperLibraryPage, state: WallpaperLibraryQueryState,
                                  relationships: UserCollectionsSnapshot) throws -> Set<WallpaperProvider> {
        var result = Set<WallpaperProvider>()
        func collect(_ references: some Collection<WallpaperReference>) throws {
            if relationships.aliases.isEmpty {
                let filter = state.providers
                let limit = filter.isEmpty ? WallpaperProvider.allCases.count : filter.count
                for reference in references where filter.isEmpty || filter.contains(reference.provider) {
                    if result.insert(reference.provider).inserted, result.count == limit { break }
                }
                return
            }
            // Keep the first match so a sparse list does not scan its prefix
            // twice. Empty lists have no alias dependency.
            let first = references.startIndex
            guard first != references.endIndex else { return }
            let resolver = try Resolver(aliases: relationships.aliases)
            for reference in references[first...] { result.insert(try resolver.canonical(reference).provider) }
        }
        switch page {
        case .videos: result = [.videoLibrary]
        case .images: result = [.staticImageLibrary]
        case .downloads: result = [.steamWorkshop, .pixabay, .wallhaven, .pixiv]
        case .favorites:
            try collect(relationships.favorites.lazy.map(\.reference))
        case .playlist(let id):
            try collect(relationships.members.lazy.filter { $0.playlistID == id }.map(\.reference))
        case .recent:
            // Share the visible history's canonical deduplication before the limit.
            let resolver = try Resolver(aliases: relationships.aliases)
            for reference in try recentReferences(relationships, resolver: resolver) { result.insert(reference.provider) }
        case .playlists, .workshop, .pixabay, .wallhaven, .pixiv: break
        }
        return state.providers.isEmpty ? result : result.intersection(state.providers)
    }

    static func resolve(_ reference: WallpaperReference, catalog: WallpaperLibraryCatalog,
                        relationships: UserCollectionsSnapshot) throws -> WallpaperContentItem {
        guard relationships.aliases.isEmpty else {
            return try Resolver(catalog: catalog, relationships: relationships, scope: .references([reference])).resolve(reference)
        }
        // A later native row wins, otherwise keep the earliest backing.
        var backing: ArraySlice<WallpaperContentItem>?
        for rows in [catalog.downloads, catalog.images, catalog.videos] {
            for index in rows.indices.reversed() {
                let candidate = rows[index].reference
                guard candidate == reference else { continue }
                if rows[index].providerReference == reference { return rows[index] }
                backing = rows[index...index]
            }
        }
        if let item = backing?.first { return item }
        let locator = relationships.locators.last { $0.reference == reference }?.locator
        return unavailable(reference, locator: locator)
    }

    static func resolve(_ references: [WallpaperReference], catalog: WallpaperLibraryCatalog,
                        relationships: UserCollectionsSnapshot) throws -> [WallpaperContentItem] {
        if references.count == 1 {
            return [try resolve(references[0], catalog: catalog, relationships: relationships)]
        }
        let resolver = try Resolver(catalog: catalog, relationships: relationships, scope: .references(references))
        return try references.map { try resolver.resolve($0) }
    }

    static func canonicalReferences(_ references: Set<WallpaperReference>,
                                    relationships: UserCollectionsSnapshot) throws -> [WallpaperReference: WallpaperReference] {
        let resolver = try Resolver(aliases: relationships.aliases)
        var result = Dictionary<WallpaperReference, WallpaperReference>(minimumCapacity: references.count)
        for reference in references { result[reference] = try resolver.canonical(reference) }
        return result
    }

    /// Membership only. The caller still validates the source, availability and command.
    /// A match cannot hide a later cycle. Only walk aliases reached by these relationships.
    static func hasRetainedRelationship(_ reference: WallpaperReference, in state: UserCollectionsSnapshot) throws -> Bool {
        if state.aliases.isEmpty {
            return state.members.contains { $0.reference == reference }
                || state.favorites.contains { $0.reference == reference }
                || state.recent.contains { $0.reference == reference }
        }
        let resolver = try Resolver(aliases: state.aliases)
        var retained = Set<WallpaperReference>(minimumCapacity: max(state.members.count, state.favorites.count, state.recent.count))
        retained.formUnion(state.members.lazy.map(\.reference))
        retained.formUnion(state.favorites.lazy.map(\.reference))
        retained.formUnion(state.recent.lazy.map(\.reference))
        var found = false
        for value in retained where try resolver.canonical(value) == reference { found = true }
        return found
    }

    /// A success receipt compares the exclusion seen at its explicit admission.
    /// Missing keys mean "not hidden then", never permission to clear a later hide.
    static func libraryExclusionRevisions(for references: Set<WallpaperReference>,
                                         relationships: UserCollectionsSnapshot) throws -> [WallpaperReference: Int64] {
        let resolver = try Resolver(aliases: relationships.aliases)
        // A large exclusion list can be consumed by a one-item action. In
        // the no-alias case only requested keys can contribute a revision.
        // With aliases retain original exclusion validation/error order.
        let hasAliases = !relationships.aliases.isEmpty
        var revisions: [WallpaperReference: Int64] = [:]
        for exclusion in relationships.excludedLibraryReferences {
            let key = try resolver.canonical(exclusion.reference)
            if !hasAliases && !references.contains(key) { continue }
            revisions[key] = max(revisions[key] ?? exclusion.revision, exclusion.revision)
        }
        guard hasAliases else { return revisions }
        var result: [WallpaperReference: Int64] = [:]
        for reference in references { result[reference] = revisions[try resolver.canonical(reference)] }
        return result
    }

    private static func playlistMembers(for page: WallpaperLibraryPage,
                                        in relationships: UserCollectionsSnapshot) -> [WallpaperPlaylistMember]? {
        guard case let .playlist(id) = page, relationships.playlists.contains(where: { $0.id == id }) else { return nil }
        // The Store reads playlist_id, position order. Preserve that order
        // without a second buffer, while still accepting other snapshots.
        var members: [WallpaperPlaylistMember] = []
        var lastPosition = Int.min
        var isOrdered = true
        for member in relationships.members where member.playlistID == id {
            isOrdered = isOrdered && lastPosition <= member.position
            lastPosition = member.position
            members.append(member)
        }
        if !isOrdered { members.sort { $0.position < $1.position } }
        return members
    }

    static func project(page: WallpaperLibraryPage, state: WallpaperLibraryQueryState,
                        catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                        omitsPendingMembers: Bool = false) throws -> WallpaperLibraryPageResult {
        try prepareLocation(page: page, state: state, catalog: catalog, relationships: relationships,
                            omitsPendingMembers: omitsPendingMembers, locating: nil).result
    }

    static func prepareLocation(page: WallpaperLibraryPage, state: WallpaperLibraryQueryState,
                                catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                                omitsPendingMembers: Bool, locating: WallpaperReference?) throws -> PreparedLocation {
        if page == .playlists || page.isRemoteBrowse {
            return PreparedLocation(.init(items: [], unfilteredCount: 0))
        }
        let members = playlistMembers(for: page, in: relationships)
        // Small lists need only their canonical owners. For dense pages a
        // target set costs more than preparing the full catalog directly.
        let count = catalog.videos.count + catalog.images.count + catalog.downloads.count
        let scope: Resolver.Scope
        if let members, members.count < count / 2 {
            scope = .references(members.map(\.reference))
        } else if page == .favorites, relationships.favorites.count < count / 2 {
            scope = .references(relationships.favorites.map(\.reference))
        } else if page == .recent, relationships.recent.count + relationships.aliases.count < count / 8 {
            // A history candidate set includes all alias destinations. Build
            // that extra set only when it is small relative to the catalog.
            scope = .candidates(relationships.recent.map(\.reference))
        } else if page == .videos || page == .images || page == .downloads {
            scope = .sourceRows
        } else { scope = .all }
        let resolver = try Resolver(catalog: catalog, relationships: relationships, scope: scope)
        let search = state.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let memberships = try searchMemberships(search: search, relationships: relationships, resolver: resolver)
        return try project(page: page, state: state, catalog: catalog, relationships: relationships,
                           resolver: resolver, search: search, memberships: memberships,
                           playlistMembers: members, omitsPendingMembers: omitsPendingMembers, locating: locating)
    }

    static func project(pages: [WallpaperLibraryPage], state: WallpaperLibraryQueryState,
                        catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot) throws -> [WallpaperContentItem] {
        try project(pages: pages, state: state, catalog: catalog, relationships: relationships) { result, rows in
            if result.isEmpty { result = rows }
            else if !rows.isEmpty { result.append(contentsOf: rows) }
        }
    }

    /// Use the same page order and checked resolver without flattening an intermediate array of cards.
    static func project<Result>(pages: [WallpaperLibraryPage], state: WallpaperLibraryQueryState,
                                catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                                append: (inout [Result], [WallpaperContentItem]) -> Void) throws -> [Result] {
        let localPages = pages.filter { $0 != .playlists && !$0.isRemoteBrowse }
        guard !localPages.isEmpty else { return [] }
        // Source-only batches never need a missing owner's locator. Mixed
        // queries (including recent, favorites or playlists) still do.
        let sourcesOnly = localPages.allSatisfy { $0 == .videos || $0 == .images || $0 == .downloads }
        let resolver = try Resolver(catalog: catalog, relationships: relationships, scope: sourcesOnly ? .sourceRows : .all)
        let search = state.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let memberships = try searchMemberships(search: search, relationships: relationships, resolver: resolver)
        var result: [Result] = []
        for page in localPages {
            let rows = try project(page: page, state: state, catalog: catalog, relationships: relationships,
                                   resolver: resolver, search: search, memberships: memberships,
                                   playlistMembers: playlistMembers(for: page, in: relationships)).result.items
            append(&result, rows)
        }
        return result
    }

    private static func project(page: WallpaperLibraryPage, state: WallpaperLibraryQueryState,
                                catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot,
                                resolver: Resolver, search: String, memberships: Set<WallpaperReference>,
                                playlistMembers: [WallpaperPlaylistMember]?,
                                omitsPendingMembers: Bool = false, locating: WallpaperReference? = nil) throws -> PreparedLocation {
        func canonical(_ reference: WallpaperReference) throws -> WallpaperReference { try resolver.canonical(reference) }
        func resolve(_ reference: WallpaperReference) throws -> WallpaperContentItem { try resolver.resolve(reference) }
        func resolveMember(_ reference: WallpaperReference) throws -> WallpaperContentItem? {
            if omitsPendingMembers { return try resolver.resolveForPresentation(reference, loadedProviders: catalog.loadedProviders) }
            return try resolver.resolve(reference)
        }
        let (sort, ascending) = resolvedSort(page: page, state: state)
        let sortsItems = page != .recent && sort != .sourceOrder
        // This is a user-owned source-page exclusion, not an availability
        // fact. Retained relationships and explicit playback still resolve
        // against the complete catalog above.
        let excluded: Set<WallpaperReference>
        if page == .videos || page == .images {
            excluded = Set(try relationships.excludedLibraryReferences.map { try canonical($0.reference) })
        } else { excluded = [] }
        let steamIDSearch = WallpaperProvider.workshopItemIDSearchID(from: search) ?? search
        func matches(_ term: String) -> Bool {
            term.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var providerMatches: [WallpaperProvider: Bool] = [:]
        func matchesProvider(_ provider: WallpaperProvider) -> Bool {
            if let matched = providerMatches[provider] { return matched }
            let matched = provider.librarySearchTerms.contains(where: matches)
            providerMatches[provider] = matched
            return matched
        }
        // Common Workshop tags recur across cards. Reuse only byte-identical
        // terms on this page and bound the index for custom tag collections.
        var tagMatches: [String: (text: String, matched: Bool)] = [:]
        func matchesTag(_ tag: String) -> Bool {
            guard tagMatches.count < 32, tag.utf8.count <= 64 else { return matches(tag) }
            if let hit = tagMatches[tag], hit.text.utf8.elementsEqual(tag.utf8) { return hit.matched }
            let matched = matches(tag)
            tagMatches[tag] = (tag, matched)
            return matched
        }
        // This receipt is local to one page query and records only the
        // acceptance of the same short, byte-identical dimension labels.
        var resolutionMatches: [String: (text: String, matches: Bool)] = [:]
        func matchesResolution(_ text: String?) -> Bool {
            guard let text else { return state.resolutions.contains(.unknown) }
            guard text.utf8.count <= 40 else { return state.resolutions.contains(.init(metadataText: text)) }
            if let cached = resolutionMatches[text], cached.text.utf8.elementsEqual(text.utf8) { return cached.matches }
            let match = state.resolutions.contains(.init(metadataText: text))
            if resolutionMatches.count < 16 {
                resolutionMatches[text] = (text, match)
            }
            return match
        }
        func matchesQuery(_ item: WallpaperContentItem) -> Bool {
            guard state.providers.isEmpty || state.providers.contains(item.reference.provider),
                  state.kinds.isEmpty || state.kinds.contains(item.kind),
                  state.ratings.isEmpty || state.ratings.contains(item.metadata.contentRating ?? .unknown),
                  state.resolutions.isEmpty || matchesResolution(item.metadata.resolutionText) else { return false }
            guard !search.isEmpty else { return true }
            if matchesProvider(item.reference.provider) || matches(item.title) || memberships.contains(item.reference) { return true }
            switch item.providerReference.provider {
            case .steamWorkshop:
                let metadata = item.metadata
                if metadata.author.map(matches) == true || metadata.summary.map(matches) == true { return true }
                // Local downloads without a browser snapshot publish the same text twice.
                if let detail = metadata.descriptionText,
                   (metadata.summary?.utf8.count != detail.utf8.count ||
                    metadata.summary?.utf8.elementsEqual(detail.utf8) != true), matches(detail) { return true }
                if metadata.sourceTags.contains(where: matchesTag) { return true }
            case .staticImageLibrary:
                if let path = item.locator.path, matches(path) { return true }
            default: break
            }
            // A proven video backing retains its canonical Steam ID, but a
            // numeric URL never searches unrelated provider IDs or file paths.
            func matchesID(_ reference: WallpaperReference) -> Bool {
                reference.provider == .steamWorkshop
                    && reference.sourceID.range(of: steamIDSearch, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            return matchesID(item.reference) || (item.providerReference != item.reference && matchesID(item.providerReference))
        }

        // Count each admitted, canonical card before filtering, but retain
        // only matches. In particular, never backfill filtered recent entries.
        let filtersItems = !search.isEmpty || state.hasFacets
        var unfilteredCount = 0
        var visible: [WallpaperContentItem] = []
        func admit(_ item: WallpaperContentItem) {
            unfilteredCount += 1
            if !filtersItems || matchesQuery(item) { visible.append(item) }
        }
        func admitSource(_ rows: [WallpaperContentItem]) {
            unfilteredCount = rows.count
            // Only video and image pages can reuse a full source for playback mapping.
            // Keep the standard filter for downloads with their metadata-heavy search.
            if page == .downloads, filtersItems {
                visible = rows.filter(matchesQuery)
                return
            }
            // Keep the source buffer if every row passes. Resume after
            // the first miss so each predicate is evaluated exactly once.
            guard filtersItems, let miss = rows.firstIndex(where: { !matchesQuery($0) }) else {
                visible = rows
                return
            }
            var matches = Array(rows[..<miss])
            for index in (miss + 1)..<rows.count where matchesQuery(rows[index]) {
                matches.append(rows[index])
            }
            visible = matches
        }
        func unique(_ indices: Range<Int>, resolving: (Int) throws -> WallpaperContentItem?,
                    including: (WallpaperReference) -> Bool = { _ in true }) rethrows {
            var seen = Set<WallpaperReference>()
            if !omitsPendingMembers, relationships.aliases.isEmpty, page == .favorites || playlistMembers != nil {
                seen.reserveCapacity(indices.count)
            }
            for index in indices {
                guard let item = try resolving(index), seen.insert(item.reference).inserted,
                      including(item.reference) else { continue }
                admit(item)
            }
        }
        var memberOrder: [WallpaperReference: (date: Date, position: Int)] = [:]
        // Only one relationship date participates in the requested order.
        var sortDates: [WallpaperReference: Date] = [:]
        if sortsItems, sort == .favoritedAt {
            for favorite in relationships.favorites {
                if let date = favorite.favoritedAt { sortDates[try canonical(favorite.reference)] = date }
            }
        } else if sortsItems, sort == .lastUsed {
            for recent in relationships.recent {
                if let date = recent.lastSuccessfulUseAt { sortDates[try canonical(recent.reference)] = date }
            }
        }
        switch page {
        case .videos:
            if resolver.preservesSourceRows, excluded.isEmpty,
               catalog.videos.indices.allSatisfy({ catalog.videos[$0].reference.provider == .videoLibrary }) {
                admitSource(catalog.videos)
                break
            }
            try unique(catalog.videos.indices, resolving: { try resolve(catalog.videos[$0].reference) }) {
                $0.provider == .videoLibrary && !excluded.contains($0)
            }
        case .images:
            if resolver.preservesSourceRows, excluded.isEmpty {
                admitSource(catalog.images)
                break
            }
            try unique(catalog.images.indices, resolving: { try resolve(catalog.images[$0].reference) }) {
                !excluded.contains($0)
            }
        case .downloads:
            if resolver.preservesSourceRows {
                let hidden = catalog.sessionHiddenDownloadReferences
                let excluded = catalog.excludedDownloadReferences
                if hidden.isEmpty, excluded.isEmpty { admitSource(catalog.downloads) }
                else {
                    // The resolver already proved unique source ownership and no aliases.
                    // Removing excluded rows needs neither a re-resolution nor a second seen set.
                    for row in catalog.downloads where !excluded.contains(row.providerReference) && !hidden.contains(row.reference) {
                        admit(row)
                    }
                }
                break
            }
            let hidden = Set(try catalog.sessionHiddenDownloadReferences.map { try canonical($0) })
            try unique(catalog.downloads.indices, resolving: { index in
                guard !catalog.excludedDownloadReferences.contains(catalog.downloads[index].providerReference) else { return nil }
                return try resolve(catalog.downloads[index].reference)
            }) { !hidden.contains($0) }
        case .recent:
            // Filter/search only these 50; never refill from older history.
            for reference in try recentReferences(relationships, resolver: resolver) {
                if let item = try resolveMember(reference) { admit(item) }
            }
        case .favorites:
            try unique(relationships.favorites.indices, resolving: { try resolveMember(relationships.favorites[$0].reference) })
        case .playlist:
            guard let members = playlistMembers else { throw UserCollectionsError.missingPlaylist }
            if sortsItems, sort == .addedAt {
                memberOrder.reserveCapacity(members.count)
                for member in members {
                    guard let item = try resolveMember(member.reference) else { continue }
                    // Position order gives the first slot. A later alias may still
                    // supply an earlier join date; keep one card for both rows.
                    if let prior = memberOrder.updateValue((member.addedAt, member.position), forKey: item.reference) {
                        memberOrder[item.reference] = (min(prior.date, member.addedAt), prior.position)
                    } else { admit(item) }
                }
            } else {
                try unique(members.indices, resolving: { try resolveMember(members[$0].reference) })
            }
        case .playlists, .workshop, .pixabay, .wallhaven, .pixiv:
            // Directory and server-paginated browser pages use their own typed
            // projections, rather than silently sorting them as local items.
            break
        }
        guard sortsItems, visible.count > 1, sort != .favoritedAt || !sortDates.isEmpty else {
            return PreparedLocation(.init(items: visible, unfilteredCount: unfilteredCount))
        }
        let usesFileOrder: Bool
        switch page { case .downloads, .playlist: usesFileOrder = true; default: usesFileOrder = false }
        // Locale-sensitive title order must be captured at the same moment
        // as it was before. Downloads/playlists use a fixed comparison locale.
        if let locating, filtersItems, visible.count >= 128, usesFileOrder,
           !visible.contains(where: { $0.reference == locating }) {
            return PreparedLocation(.init(items: visible, unfilteredCount: unfilteredCount),
                ordering: { [sortDates, memberOrder] rows in
                    sortedRows(rows, sort: sort, ascending: ascending, usesFileOrder: usesFileOrder,
                               sortDates: sortDates, memberOrder: memberOrder)
                })
        }
        return PreparedLocation(.init(items: sortedRows(visible, sort: sort, ascending: ascending,
            usesFileOrder: usesFileOrder, sortDates: sortDates, memberOrder: memberOrder),
            unfilteredCount: unfilteredCount))
    }

    private static func sortedRows(
        _ visible: [WallpaperContentItem], sort: WallpaperLibrarySort, ascending: Bool, usesFileOrder: Bool,
        sortDates: [WallpaperReference: Date],
        memberOrder: [WallpaperReference: (date: Date, position: Int)]
    ) -> [WallpaperContentItem] {
        let locale = Locale(identifier: "en_US_POSIX")
        // Cache folded titles in file order and encoded tie keys on other pages.
        // Keep the first fold of equivalent titles, then reuse it by row.
        var foldedTitles: [String: String] = [:]
        var keys: [String?] = []
        func key(_ index: Int) -> String {
            if keys.isEmpty { keys = Array(repeating: nil, count: visible.count) }
            if let cached = keys[index] { return cached }
            let value: String
            if usesFileOrder {
                let title = visible[index].title
                if let cached = foldedTitles[title] { value = cached }
                else {
                    value = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
                    foldedTitles[title] = value
                }
            } else { value = visible[index].reference.storageKey }
            keys[index] = value
            return value
        }
        func titleComparison(_ left: Int, _ right: Int) -> ComparisonResult {
            guard usesFileOrder else { return visible[left].title.localizedStandardCompare(visible[right].title) }
            let comparison = key(left).compare(key(right), options: [.numeric], locale: locale)
            if comparison != .orderedSame { return comparison }
            let identity = visible[left].reference.sourceID.compare(visible[right].reference.sourceID, options: [.literal])
            guard identity == .orderedSame else { return identity }
            return visible[left].reference.storageKey.compare(visible[right].reference.storageKey, options: [.literal])
        }
        var hasIdentityTie = false
        func tieBefore(_ left: Int, _ right: Int) -> Bool {
            if usesFileOrder { return titleComparison(left, right) == (ascending ? .orderedAscending : .orderedDescending) }
            // A single tie needs no table.
            guard hasIdentityTie else {
                hasIdentityTie = true
                return visible[left].reference.storageKey < visible[right].reference.storageKey
            }
            return key(left) < key(right)
        }
        // Read the requested date once per card, not per comparison.
        let dates: [Date?]
        switch sort {
        case .createdAt: dates = visible.map { $0.metadata.createdAt }
        case .modifiedAt: dates = visible.map { $0.metadata.modifiedAt }
        case .favoritedAt, .lastUsed: dates = visible.map { sortDates[$0.reference] }
        default: dates = []
        }
        let memberKeys = sort == .addedAt ? visible.map { memberOrder[$0.reference] } : []
        // Move positions rather than full cards during sorting.
        var order = Array(visible.indices)
        order.sort { left, right in
            let comparison: ComparisonResult
            switch sort {
            case .name: comparison = titleComparison(left, right)
            case .fileSize:
                return compareOptional(visible[left].metadata.fileSizeBytes, visible[right].metadata.fileSizeBytes,
                                       ascending: ascending, tieBefore: { tieBefore(left, right) })
            case .createdAt, .modifiedAt, .lastUsed:
                return compareOptional(dates[left], dates[right], ascending: ascending, tieBefore: { tieBefore(left, right) })
            case .addedAt:
                return compareOptional(memberKeys[left]?.date, memberKeys[right]?.date, ascending: ascending, tieBefore: {
                    if let lhs = memberKeys[left]?.position, let rhs = memberKeys[right]?.position, lhs != rhs {
                        return ascending ? lhs < rhs : lhs > rhs
                    }
                    return tieBefore(left, right)
                })
            case .favoritedAt:
                if dates[left] == nil, dates[right] == nil {
                    // Filtering preserves relative input order for undated favorites.
                    return left < right
                }
                return compareOptional(dates[left], dates[right], ascending: ascending, tieBefore: { tieBefore(left, right) })
            case .sourceOrder: comparison = .orderedSame
            }
            if comparison == .orderedSame { return tieBefore(left, right) }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        return order.elementsEqual(visible.indices) ? visible : order.map { visible[$0] }
    }

    private static func searchMemberships(search: String, relationships: UserCollectionsSnapshot,
                                          resolver: Resolver) throws -> Set<WallpaperReference> {
        var memberships = Set<WallpaperReference>()
        if !search.isEmpty {
            let matches = Dictionary(relationships.playlists.map {
                ($0.id, $0.name.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
            }, uniquingKeysWith: { first, _ in first })
            if relationships.aliases.isEmpty, !matches.values.contains(true) { return memberships }
            for member in relationships.members {
                guard let matched = matches[member.playlistID] else { continue }
                // Resolve even unmatched names to preserve alias validation and error order.
                let key = try resolver.canonical(member.reference)
                if matched { memberships.insert(key) }
            }
        }
        return memberships
    }

    /// Directory order is the sidebar rank; retired saved sort values are ignored.
    /// Search only filters names. One resolver serves covers without per-list catalog scans.
    static func directory(state: WallpaperLibraryQueryState, catalog: WallpaperLibraryCatalog,
                          relationships: UserCollectionsSnapshot) throws -> [WallpaperPlaylistDirectoryEntry] {
        guard !state.hasFacets else {
            throw WallpaperLibraryQueryError.unsupportedDirectoryFilter
        }
        let search = state.search.trimmingCharacters(in: .whitespacesAndNewlines)
        func matchesName(_ name: String) -> Bool {
            name.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        // With aliases, even an unmatched list may be the first validation failure.
        let filtersBeforePreparation = !search.isEmpty && relationships.aliases.isEmpty
        let playlists = filtersBeforePreparation ? relationships.playlists.filter { matchesName($0.name) } : relationships.playlists
        if filtersBeforePreparation, playlists.isEmpty { return [] }
        let members = relationships.members
        let groups: [UUID: [Int]]
        if filtersBeforePreparation, playlists.count < relationships.playlists.count / 2 {
            let matchedIDs = Set(playlists.map(\.id))
            // A sparse title search usually sees long runs from the SQLite
            // member read. Check membership once per run, preserving row order.
            var matched: [UUID: [Int]] = [:]
            var start = 0
            while start < members.count {
                let id = members[start].playlistID
                var end = start + 1
                while end < members.count, members[end].playlistID == id { end += 1 }
                if matchedIDs.contains(id) { matched[id, default: []].append(contentsOf: start..<end) }
                start = end
            }
            groups = matched
        } else { groups = Dictionary(grouping: members.indices) { members[$0].playlistID } }
        let firstIndices = playlists.map { playlist in
            groups[playlist.id]?.min {
                let lhs = members[$0].position, rhs = members[$1].position
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
        }
        let scope: Resolver.Scope
        let limit = (catalog.videos.count + catalog.images.count + catalog.downloads.count) / 2
        if firstIndices.isEmpty || members.isEmpty {
            scope = .candidates([])
        } else if firstIndices.count + relationships.aliases.count < limit {
            scope = .candidates(firstIndices.compactMap { index in index.map { members[$0].reference } })
        } else { scope = .all }
        let resolver = try Resolver(catalog: catalog, relationships: relationships, scope: scope)
        var entries: [WallpaperPlaylistDirectoryEntry] = []
        for (playlist, first) in zip(playlists, firstIndices) {
            let indices = groups[playlist.id] ?? []
            if !search.isEmpty, !filtersBeforePreparation, !matchesName(playlist.name) {
                // A hidden list can still fail canonical validation. Validate in
                // the original member order without constructing its result.
                for index in indices { _ = try resolver.canonical(members[index].reference) }
                continue
            }
            var seen = Set<WallpaperReference>(minimumCapacity: indices.count)
            var cover: WallpaperReference?
            for index in indices {
                let reference = try resolver.canonical(members[index].reference)
                seen.insert(reference)
                if index == first { cover = reference }
            }
            let coverReference = try cover.map { try resolver.resolve($0).providerReference }
            entries.append(.init(id: playlist.id, name: playlist.name, count: seen.count, coverReference: coverReference,
                                 createdAt: playlist.createdAt, modifiedAt: playlist.modifiedAt))
        }
        let ranks = Dictionary(relationships.playlists.map { ($0.id, $0.sidebarRank) }, uniquingKeysWith: { first, _ in first })
        entries.sort { left, right in
            let a = ranks[left.id] ?? 0, b = ranks[right.id] ?? 0
            return a == b ? left.id.uuidString < right.id.uuidString : a < b
        }
        return entries
    }

    static func recentReferences(_ relationships: UserCollectionsSnapshot, resolver: Resolver) throws -> [WallpaperReference] {
        let recent = relationships.recent
        guard !recent.isEmpty else { return [] }
        let order: [Int]?
        // SQLite already reads this list in success order. Snapshots without
        // that order still use the stable, original input-order tie breaker.
        if recent.indices.dropFirst().contains(where: { recent[$0 - 1].commitSequence < recent[$0].commitSequence }) {
            order = recent.indices.sorted {
                let lhs = recent[$0].commitSequence, rhs = recent[$1].commitSequence
                return lhs == rhs ? $0 < $1 : lhs > rhs
            }
        } else { order = nil }
        var seen = Set<WallpaperReference>()
        var references: [WallpaperReference] = []
        for offset in recent.indices {
            let reference = try resolver.canonical(recent[order?[offset] ?? offset].reference)
            if seen.insert(reference).inserted { references.append(reference) }
            if references.count == 50 { break }
        }
        return references
    }

    struct Resolver {
        private let aliases: [WallpaperReference: WallpaperReference]
        // Share one row of this immutable snapshot, never an index into a
        // newer catalog. Only an alias needs its own rewritten card.
        private var items: [WallpaperReference: ArraySlice<WallpaperContentItem>] = [:]
        // Source-only queries without aliases need no per-row slices.
        private var sourceRows: [[WallpaperContentItem]] = []
        private var sourcePositions: [WallpaperReference: (source: Int, offset: Int)] = [:]
        private var locators: [WallpaperReference: WallpaperLocator] = [:]
        private(set) var preservesSourceRows = false

        init(aliases: [WallpaperReferenceAlias]) throws {
            self.aliases = try WallpaperLibraryQuery.aliasMap(aliases)
        }

        enum Scope {
            case all, sourceRows, allRowPositions
            case references([WallpaperReference])
            case candidates([WallpaperReference])
        }

        init(catalog: WallpaperLibraryCatalog, relationships: UserCollectionsSnapshot, scope: Scope = .all) throws {
            try self.init(aliases: relationships.aliases)
            let targets: Set<WallpaperReference>?
            switch scope {
            case .all, .sourceRows, .allRowPositions: targets = nil
            case .references(let requests): targets = try Set(requests.map(canonical))
            case .candidates(let references):
                // Covers and recent items can only resolve to an original ID or
                // an alias destination. Leave alias walks to the caller, after
                // catalog validation and only up to the visible history limit.
                targets = references.isEmpty ? [] : Set(references).union(aliases.values)
            }
            if targets?.isEmpty == true && aliases.isEmpty { return }
            let single = targets?.count == 1 ? targets?.first : nil
            func includes(_ key: WallpaperReference) -> Bool {
                if let single { return key == single }
                return targets?.contains(key) ?? true
            }
            let rowCount = catalog.videos.count + catalog.images.count + catalog.downloads.count
            let usesRowPositions: Bool
            switch scope {
            case .sourceRows, .allRowPositions: usesRowPositions = aliases.isEmpty
            default: usesRowPositions = false
            }
            if usesRowPositions {
                sourceRows = [catalog.videos, catalog.images, catalog.downloads]
                sourcePositions.reserveCapacity(rowCount)
                for (source, rows) in sourceRows.enumerated() {
                    for offset in rows.indices {
                        let key = rows[offset].reference
                        if rows[offset].providerReference == key || sourcePositions[key] == nil {
                            sourcePositions[key] = (source, offset)
                        }
                    }
                }
                preservesSourceRows = sourcePositions.count == rowCount
                if case .allRowPositions = scope {
                    for stored in relationships.locators where sourcePositions[stored.reference] == nil {
                        locators[stored.reference] = stored.locator
                    }
                }
                return
            }
            if targets == nil, aliases.isEmpty {
                items.reserveCapacity(rowCount)
            }
            for rows in [catalog.videos, catalog.images, catalog.downloads] {
                for index in rows.indices {
                    let key = try canonical(rows[index].reference)
                    guard includes(key) else { continue }
                    guard rows[index].providerReference == key || items[key] == nil else { continue }
                    // Skip all-miss, single and speculative cover/history requests.
                    if items.isEmpty, case .references = scope, let targets, targets.count > 1 {
                        items.reserveCapacity(min(targets.count, rowCount))
                    }
                    let normalized: ArraySlice<WallpaperContentItem> = rows[index].reference == key
                        ? rows[index...index]
                        : [WallpaperLibraryQuery.replacingReference(rows[index], with: key)]
                    items[key] = normalized
                }
            }
            // One distinct key per original row rules out duplicates and
            // cross-source ownership overrides, including later native rows.
            preservesSourceRows = aliases.isEmpty && items.count == rowCount
            // A stored locator can only supply a missing owner. With aliases,
            // even an unrelated locator may still expose a cycle.
            if aliases.isEmpty, let targets, items.count == targets.count { return }
            for item in relationships.locators {
                let key = try canonical(item.reference)
                if includes(key), items[key] == nil { locators[key] = item.locator }
            }
        }

        func canonical(_ reference: WallpaperReference) throws -> WallpaperReference {
            // Direct aliases are the common case; only longer walks need a visited entry.
            guard !aliases.isEmpty, var value = aliases[reference] else { return reference }
            var visited = Set<WallpaperReference>()
            while let next = aliases[value] {
                guard visited.insert(value).inserted else { throw UserCollectionsError.corruptData("alias cycle") }
                value = next
            }
            return value
        }

        func resolve(_ reference: WallpaperReference) throws -> WallpaperContentItem {
            return try withResolvedItem(reference) { $0 }
        }

        /// Project straight from the immutable row, keeping the same fallback as a full card.
        func withResolvedItem<Result>(_ reference: WallpaperReference, _ project: (WallpaperContentItem) -> Result) throws -> Result {
            let key = try canonical(reference)
            if let row = items[key] { return project(row[row.startIndex]) }
            if let p = sourcePositions[key] { return project(sourceRows[p.source][p.offset]) }
            return project(WallpaperLibraryQuery.unavailable(key, locator: locators[key]))
        }

        func resolveForPresentation(_ reference: WallpaperReference, loadedProviders: Set<WallpaperProvider>) throws -> WallpaperContentItem? {
            let key = try canonical(reference)
            if let item = items[key]?.first { return item }
            if let p = sourcePositions[key] { return sourceRows[p.source][p.offset] }
            guard loadedProviders.contains(key.provider) else { return nil }
            return WallpaperLibraryQuery.unavailable(key, locator: locators[key])
        }
    }

    static func defaultSort(_ page: WallpaperLibraryPage) -> WallpaperLibrarySort {
        switch page {
        case .downloads: return .createdAt
        case .favorites: return .favoritedAt
        case .playlist: return .addedAt
        default: return .sourceOrder
        }
    }

    static func resolvedSort(page: WallpaperLibraryPage, state: WallpaperLibraryQueryState) -> (sort: WallpaperLibrarySort, ascending: Bool) {
        let sort = state.sort ?? defaultSort(page)
        guard state.sort == nil else { return (sort, state.ascending) }
        switch page {
        case .downloads, .favorites, .playlist: return (sort, false)
        default: return (sort, state.ascending)
        }
    }

    private static func compareOptional<T: Comparable>(_ lhs: T?, _ rhs: T?, ascending: Bool,
                                                       tieBefore: () -> Bool) -> Bool {
        switch (lhs, rhs) {
        case (nil, .some): return false
        case (.some, nil): return true
        case (nil, nil): return tieBefore()
        case let (.some(a), .some(b)):
            return a == b ? tieBefore() : (ascending ? a < b : a > b)
        }
    }

    private static func aliasMap(_ values: [WallpaperReferenceAlias]) throws -> [WallpaperReference: WallpaperReference] {
        var result = Dictionary<WallpaperReference, WallpaperReference>(minimumCapacity: values.count)
        for value in values {
            if let old = result.updateValue(value.canonical, forKey: value.alias), old != value.canonical {
                throw UserCollectionsError.corruptData("conflicting alias")
            }
        }
        return result
    }

    private static func replacingReference(_ item: WallpaperContentItem, with reference: WallpaperReference) -> WallpaperContentItem {
        WallpaperContentItem(reference: reference, providerReference: item.providerReference, locator: item.locator,
                             title: item.title, kind: item.kind, publishedAvailability: item.publishedAvailability,
                             capabilities: item.capabilities, metadata: item.metadata, acquisition: item.acquisition,
                             update: item.update, aliases: item.aliases)
    }

    private static func unavailable(_ reference: WallpaperReference, locator: WallpaperLocator?) -> WallpaperContentItem {
        let locator = locator ?? WallpaperLocator(mediaKind: .unknown)
        return WallpaperContentItem(reference: reference, providerReference: reference, locator: locator,
                                    title: locator.titleHint ?? reference.sourceID, kind: locator.mediaKind,
                                    publishedAvailability: .unavailable, capabilities: [.inspect],
                                    metadata: WallpaperContentMetadata(), acquisition: .idle, update: .idle, aliases: [])
    }
}

nonisolated enum WallpaperLibraryQueryError: Error, LocalizedError {
    case unsupportedDirectoryFilter

    var errorDescription: String? {
        switch self {
        case .unsupportedDirectoryFilter: return String(localized: "Playlist folders only support searching by name.")
        }
    }
}
