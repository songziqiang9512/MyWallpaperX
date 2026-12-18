import Foundation

/// Provider namespaces and opaque source IDs define identity. Media kind,
/// filenames and paths may change without changing a user's relationships.
nonisolated enum WallpaperProvider: String, Codable, CaseIterable, Sendable {
    case videoLibrary, staticImageLibrary, steamWorkshop, pixabay, wallhaven, pixiv

    private static let workshopItemExpression = try? NSRegularExpression(
        pattern: #"(?:^|[?&\s])id=(\d{6,})\b"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Search normalization only. It neither validates remote actions nor
    /// changes opaque reference identity, including leading zeros.
    static func workshopItemIDSearchID(from query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count >= 6,
           trimmed.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }) {
            return trimmed
        }
        guard let regex = workshopItemExpression,
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range(at: 1), in: trimmed) else { return nil }
        return String(trimmed[range])
    }
}

nonisolated struct WallpaperReference: Hashable, Codable, Sendable {
    let provider: WallpaperProvider
    let sourceID: String

    var storageKey: String { provider.rawValue + ":" + Data(sourceID.utf8).base64EncodedString() }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.matchesSourceID(rhs.sourceID) && lhs.provider == rhs.provider
    }

    /// IDs are opaque bytes, including embedded NULs and distinct Unicode
    /// spellings. Compare contiguous storage in place during grid lookups.
    @inline(__always)
    func matchesSourceID(_ candidate: String) -> Bool {
        Self.sameSourceBytes(sourceID, candidate)
    }

    @inline(__always)
    static func sameSourceBytes(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.utf8, right = rhs.utf8
        guard left.first == right.first else { return false }
        let same = left.withContiguousStorageIfAvailable { a in
            right.withContiguousStorageIfAvailable { Self.equalBytes(a, $0) }
        }
        return same.flatMap { $0 } ?? left.elementsEqual(right)
    }

    @inline(__always)
    private static func equalBytes(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Bool {
        guard a.count == b.count else { return false }
        guard let lhs = a.baseAddress, let rhs = b.baseAddress else { return a.isEmpty }
        return memcmp(lhs, rhs, a.count) == 0
    }

    /// The caller selects this provider’s current rows. Borrow the target once
    /// per lookup and materialize only the first matching row, not each card.
    @inline(__always)
    func firstMatchingSource<Row>(in rows: [Row], id: (Row) -> String) -> Row? {
        var target = sourceID
        return target.withUTF8 { expected in
            for index in rows.indices {
                let candidate = id(rows[index]).utf8
                let same = candidate.withContiguousStorageIfAvailable { Self.equalBytes(expected, $0) }
                if same ?? candidate.elementsEqual(expected) { return rows[index] }
            }
            return nil
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(provider)
        // Match byte-exact identity without normalizing Unicode or hashing one byte at a time.
        var id = sourceID
        id.withUTF8 { bytes in
            hasher.combine(bytes.count)
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
        }
    }


    init(provider: WallpaperProvider, sourceID: String) {
        self.provider = provider
        self.sourceID = sourceID
    }

    init?(storageKey: String) {
        // Provider names and canonical Base64 use an ASCII delimiter.
        // Advance one byte, not a whole grapheme; the exact encoded text must still validate.
        let bytes = storageKey.utf8
        guard let separator = bytes.firstIndex(of: 58),
              let provider = WallpaperProvider(rawValue: String(decoding: bytes[..<separator], as: UTF8.self)) else { return nil }
        let encoded = String(decoding: bytes[bytes.index(after: separator)...], as: UTF8.self)
        guard let data = Data(base64Encoded: encoded),
              let sourceID = String(data: data, encoding: .utf8), !sourceID.isEmpty else { return nil }
        let utf8 = sourceID.utf8
        guard utf8.count == data.count else { return nil }
        let sameBytes = utf8.withContiguousStorageIfAvailable { text in
            data.withUnsafeBytes { bytes in
                guard let lhs = text.baseAddress, let rhs = bytes.baseAddress else { return false }
                return memcmp(lhs, rhs, data.count) == 0
            }
        } ?? utf8.elementsEqual(data)
        // Check both representations: decoding must preserve source bytes,
        // and the stored Base64 must be canonical (including padding).
        guard sameBytes, data.base64EncodedString() == encoded else { return nil }
        self.init(provider: provider, sourceID: sourceID)
    }
}

nonisolated enum WallpaperMediaKind: String, Codable, Sendable {
    case image, video, web, scene, unknown

    var wallpaperTypeTitle: String {
        switch self {
        case .image: String(localized: "Static Wallpaper")
        case .video: String(localized: "Video Wallpaper")
        case .web: String(localized: "Web Wallpaper")
        case .scene: String(localized: "Scene Wallpaper")
        case .unknown: String(localized: "Unknown Type")
        }
    }
}

/// A recovery hint only. The provider still owns current file availability,
/// revision and thumbnails. A matching path alone never authorizes an alias.
nonisolated struct WallpaperLocator: Codable, Equatable, Sendable {
    var path: String?
    var titleHint: String?
    var mediaKind: WallpaperMediaKind
    var provenance: String?

    init(path: String? = nil, titleHint: String? = nil, mediaKind: WallpaperMediaKind = .unknown,
         provenance: String? = nil) {
        self.path = path
        self.titleHint = titleHint
        self.mediaKind = mediaKind
        self.provenance = provenance
    }
}

nonisolated struct WallpaperReferenceLocator: Codable, Equatable, Sendable {
    let reference: WallpaperReference
    var locator: WallpaperLocator
}

nonisolated struct WallpaperPlaylist: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    let createdAt: Date
    var modifiedAt: Date
    var sidebarRank: Int
    var descriptionText: String?
    var customCoverAssetID: UUID?

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), modifiedAt: Date? = nil, sidebarRank: Int,
         descriptionText: String? = nil, customCoverAssetID: UUID? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.sidebarRank = sidebarRank
        self.descriptionText = WallpaperPlaylistMetadata.normalizedDescription(descriptionText)
        self.customCoverAssetID = customCoverAssetID
    }

    var metadata: WallpaperPlaylistMetadata {
        .init(name: name, descriptionText: descriptionText, customCoverAssetID: customCoverAssetID)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, sidebarRank, descriptionText, customCoverAssetID
        case createdAtReferenceDate, modifiedAtReferenceDate
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        createdAt = Date(timeIntervalSinceReferenceDate: try values.decode(Double.self, forKey: .createdAtReferenceDate))
        modifiedAt = Date(timeIntervalSinceReferenceDate: try values.decode(Double.self, forKey: .modifiedAtReferenceDate))
        sidebarRank = try values.decode(Int.self, forKey: .sidebarRank)
        descriptionText = WallpaperPlaylistMetadata.normalizedDescription(try values.decodeIfPresent(String.self, forKey: .descriptionText))
        customCoverAssetID = try values.decodeIfPresent(UUID.self, forKey: .customCoverAssetID)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(name, forKey: .name)
        try values.encode(createdAt.timeIntervalSinceReferenceDate, forKey: .createdAtReferenceDate)
        try values.encode(modifiedAt.timeIntervalSinceReferenceDate, forKey: .modifiedAtReferenceDate)
        try values.encode(sidebarRank, forKey: .sidebarRank)
        try values.encodeIfPresent(descriptionText, forKey: .descriptionText)
        try values.encodeIfPresent(customCoverAssetID, forKey: .customCoverAssetID)
    }
}

/// The edit precondition deliberately excludes member order and modifiedAt.
/// Adding a member while a sheet is open does not change the user's draft.
nonisolated struct WallpaperPlaylistMetadata: Codable, Equatable, Sendable {
    var name: String
    var descriptionText: String?
    var customCoverAssetID: UUID?

    init(name: String, descriptionText: String? = nil, customCoverAssetID: UUID? = nil) {
        self.name = name
        self.descriptionText = Self.normalizedDescription(descriptionText)
        self.customCoverAssetID = customCoverAssetID
    }

    static func normalizedDescription(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// An immutable, eagerly prepared image copy. No original file URL is retained.
/// Snapshots carry only its ID; the original Store supplies bytes on demand.
nonisolated struct WallpaperPlaylistCoverAsset: Codable, Equatable, Sendable, Identifiable {
    static let maxDimension = 512
    static let maxEncodedBytes = 4 * 1024 * 1024
    let id: UUID
    let imageData: Data
    let pixelWidth: Int
    let pixelHeight: Int

    init(id: UUID = UUID(), imageData: Data, pixelWidth: Int, pixelHeight: Int) {
        self.id = id; self.imageData = imageData
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
    }

    var isValidControlledCopy: Bool {
        Self.allowsCopy(encodedByteCount: imageData.count, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    static func allowsCopy(encodedByteCount: Int, pixelWidth: Int, pixelHeight: Int) -> Bool {
        (1...maxEncodedBytes).contains(encodedByteCount)
            && (1...maxDimension).contains(pixelWidth) && (1...maxDimension).contains(pixelHeight)
    }
}

/// A hide intent's original Store revision is its identity. Repeated explicit
/// hide revokes a previously captured restore even when visibility is unchanged.
nonisolated struct WallpaperLibraryExclusion: Codable, Equatable, Sendable {
    let reference: WallpaperReference
    let revision: Int64
}

nonisolated struct WallpaperPlaylistMember: Codable, Equatable, Sendable {
    let playlistID: UUID
    let reference: WallpaperReference
    var position: Int
    let addedAt: Date

    init(playlistID: UUID, reference: WallpaperReference, position: Int, addedAt: Date) {
        self.playlistID = playlistID; self.reference = reference; self.position = position; self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey { case playlistID, reference, position, addedAtReferenceDate }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playlistID = try values.decode(UUID.self, forKey: .playlistID)
        reference = try values.decode(WallpaperReference.self, forKey: .reference)
        position = try values.decode(Int.self, forKey: .position)
        addedAt = Date(timeIntervalSinceReferenceDate: try values.decode(Double.self, forKey: .addedAtReferenceDate))
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(playlistID, forKey: .playlistID); try values.encode(reference, forKey: .reference)
        try values.encode(position, forKey: .position)
        try values.encode(addedAt.timeIntervalSinceReferenceDate, forKey: .addedAtReferenceDate)
    }
}

nonisolated struct WallpaperFavorite: Codable, Equatable, Sendable {
    let reference: WallpaperReference
    var favoritedAt: Date?
    var migrationOrder: Int?

    init(reference: WallpaperReference, favoritedAt: Date? = nil, migrationOrder: Int? = nil) {
        self.reference = reference; self.favoritedAt = favoritedAt; self.migrationOrder = migrationOrder
    }
    private enum CodingKeys: String, CodingKey { case reference, favoritedAtReferenceDate, migrationOrder }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        reference = try values.decode(WallpaperReference.self, forKey: .reference)
        favoritedAt = try values.decodeIfPresent(Double.self, forKey: .favoritedAtReferenceDate)
            .map(Date.init(timeIntervalSinceReferenceDate:))
        migrationOrder = try values.decodeIfPresent(Int.self, forKey: .migrationOrder)
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(reference, forKey: .reference)
        try values.encodeIfPresent(favoritedAt?.timeIntervalSinceReferenceDate, forKey: .favoritedAtReferenceDate)
        try values.encodeIfPresent(migrationOrder, forKey: .migrationOrder)
    }
}

nonisolated struct WallpaperRecentUse: Codable, Equatable, Sendable {
    let reference: WallpaperReference
    var lastSuccessfulUseAt: Date?
    var commitSequence: Int64
    var migrationOrder: Int?
}

nonisolated enum WallpaperAliasProof: String, Codable, Sendable {
    case publishedDownload, restoredSourceRecord, explicitUserRelocation
}

nonisolated struct WallpaperReferenceAlias: Codable, Equatable, Sendable {
    let alias: WallpaperReference
    let canonical: WallpaperReference
    let proof: WallpaperAliasProof

    /// Resolve the validated edge dictionary once. A root is never an edge
    /// source, so a source mapped to itself marks only the current walk.
    static func resolvedTargets(_ edges: [WallpaperReference: WallpaperReference],
                                cycle: @autoclosure () -> any Error) throws -> [WallpaperReference: WallpaperReference] {
        var resolved = Dictionary<WallpaperReference, WallpaperReference>(minimumCapacity: edges.count)
        var path: [WallpaperReference] = []
        for source in edges.keys where resolved[source] == nil {
            var cursor = source
            while let next = edges[cursor] {
                if let root = resolved[cursor] {
                    guard root != cursor else { throw cycle() }
                    cursor = root
                    break
                }
                resolved[cursor] = cursor
                path.append(cursor)
                cursor = next
            }
            for alias in path { resolved[alias] = cursor }
            path.removeAll(keepingCapacity: true)
        }
        return resolved
    }
}

/// Normal user organization commands require a currently published local item.
/// Migration/explicit backup restore use their own recoverable import command.
nonisolated struct WallpaperOrganizationItem: Sendable {
    let reference: WallpaperReference
    let locator: WallpaperLocator
    let isPublishedLocally: Bool
    let isAvailable: Bool
}

nonisolated struct UserCollectionsSnapshot: Sendable, Equatable {
    let revision: Int64
    let resetEpoch: UUID
    let playlists: [WallpaperPlaylist]
    let members: [WallpaperPlaylistMember]
    let favorites: [WallpaperFavorite]
    let recent: [WallpaperRecentUse]
    let aliases: [WallpaperReferenceAlias]
    let locators: [WallpaperReferenceLocator]
    let excludedLibraryReferences: [WallpaperLibraryExclusion]

    init(revision: Int64, resetEpoch: UUID, playlists: [WallpaperPlaylist],
         members: [WallpaperPlaylistMember], favorites: [WallpaperFavorite], recent: [WallpaperRecentUse],
         aliases: [WallpaperReferenceAlias], locators: [WallpaperReferenceLocator],
         excludedLibraryReferences: [WallpaperLibraryExclusion] = []) {
        self.revision = revision; self.resetEpoch = resetEpoch
        self.playlists = playlists; self.members = members; self.favorites = favorites; self.recent = recent
        self.aliases = aliases; self.locators = locators; self.excludedLibraryReferences = excludedLibraryReferences
    }
}

/// A bounded Undo/import precondition. Playback history, cache/source hints and
/// database revision are deliberately outside organization equality.
nonisolated struct LibraryCollectionsOrganizationState: Codable, Equatable, Sendable {
    let playlists: [WallpaperPlaylist]
    let members: [WallpaperPlaylistMember]
    let favorites: [WallpaperFavorite]
    /// Validation only; organization Undo never restores identity aliases.
    let aliases: [WallpaperReferenceAlias]
}

extension UserCollectionsSnapshot {
    nonisolated var organizationState: LibraryCollectionsOrganizationState {
        .init(playlists: playlists, members: members, favorites: favorites, aliases: aliases)
    }
}

/// Explicit settings restore can retain offline references. This value cannot
/// contain recent history, playback/session state, credentials or wallpaper
/// media. Only the App-owned, bounded custom cover copies are portable.
nonisolated struct LibraryCollectionsPersonalSettingsImport: Codable, Equatable, Sendable {
    struct FavoriteState: Codable, Equatable, Sendable {
        let reference: WallpaperReference
        let isFavorite: Bool
        var favoritedAt: Date? = nil

        init(reference: WallpaperReference, isFavorite: Bool, favoritedAt: Date? = nil) {
            self.reference = reference; self.isFavorite = isFavorite; self.favoritedAt = favoritedAt
        }
        private enum CodingKeys: String, CodingKey { case reference, isFavorite, favoritedAtReferenceDate }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            reference = try values.decode(WallpaperReference.self, forKey: .reference)
            isFavorite = try values.decode(Bool.self, forKey: .isFavorite)
            favoritedAt = try values.decodeIfPresent(Double.self, forKey: .favoritedAtReferenceDate)
                .map(Date.init(timeIntervalSinceReferenceDate:))
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(reference, forKey: .reference); try values.encode(isFavorite, forKey: .isFavorite)
            try values.encodeIfPresent(favoritedAt?.timeIntervalSinceReferenceDate, forKey: .favoritedAtReferenceDate)
        }
    }

    struct LibraryExclusionState: Codable, Equatable, Sendable {
        let reference: WallpaperReference
        let isExcluded: Bool
    }
    var playlists: [WallpaperPlaylist] = []
    var members: [WallpaperPlaylistMember] = []
    var favoriteStates: [FavoriteState] = []
    var locators: [WallpaperReferenceLocator] = []
    /// Explicitly declared backup provenance, never inferred from a filename.
    var aliases: [WallpaperReferenceAlias] = []
    var coverAssets: [WallpaperPlaylistCoverAsset] = []
    var libraryExclusionStates: [LibraryExclusionState] = []
    /// Set by the import planner, never exported. A later hide intent must not
    /// be overwritten by recovery of an earlier multi-owner import.
    var expectedLibraryExclusions: [WallpaperLibraryExclusion]?

    init(playlists: [WallpaperPlaylist] = [], members: [WallpaperPlaylistMember] = [],
         favoriteStates: [FavoriteState] = [], locators: [WallpaperReferenceLocator] = [],
         aliases: [WallpaperReferenceAlias] = [],
         coverAssets: [WallpaperPlaylistCoverAsset] = [],
         libraryExclusionStates: [LibraryExclusionState] = [],
         expectedLibraryExclusions: [WallpaperLibraryExclusion]? = nil) {
        self.playlists = playlists; self.members = members; self.favoriteStates = favoriteStates
        self.locators = locators; self.aliases = aliases
        self.coverAssets = coverAssets
        self.libraryExclusionStates = libraryExclusionStates; self.expectedLibraryExclusions = expectedLibraryExclusions
    }

    var hasEntriesToApply: Bool {
        !playlists.isEmpty || !members.isEmpty || !favoriteStates.isEmpty || !locators.isEmpty
            || !aliases.isEmpty || !coverAssets.isEmpty || !libraryExclusionStates.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case playlists, members, favoriteStates, locators, aliases
        case coverAssets, libraryExclusionStates, expectedLibraryExclusions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playlists = try values.decodeIfPresent([WallpaperPlaylist].self, forKey: .playlists) ?? []
        members = try values.decodeIfPresent([WallpaperPlaylistMember].self, forKey: .members) ?? []
        favoriteStates = try values.decodeIfPresent([FavoriteState].self, forKey: .favoriteStates) ?? []
        locators = try values.decodeIfPresent([WallpaperReferenceLocator].self, forKey: .locators) ?? []
        aliases = try values.decodeIfPresent([WallpaperReferenceAlias].self, forKey: .aliases) ?? []
        coverAssets = try values.decodeIfPresent([WallpaperPlaylistCoverAsset].self, forKey: .coverAssets) ?? []
        libraryExclusionStates = try values.decode([LibraryExclusionState].self, forKey: .libraryExclusionStates)
        expectedLibraryExclusions = try values.decodeIfPresent([WallpaperLibraryExclusion].self, forKey: .expectedLibraryExclusions)
    }
}

nonisolated enum UserCollectionsCommand: Sendable {
    case createPlaylist(WallpaperPlaylist)
    case createPlaylistWithCover(WallpaperPlaylist, WallpaperPlaylistCoverAsset?)
    case duplicatePlaylist(sourceID: UUID, playlist: WallpaperPlaylist)
    case editPlaylistMetadata(id: UUID, expected: WallpaperPlaylistMetadata, replacement: WallpaperPlaylistMetadata,
                              coverAsset: WallpaperPlaylistCoverAsset?, at: Date)
    case deletePlaylist(UUID)
    case reorderPlaylists([UUID])
    case addMembers(UUID, [WallpaperOrganizationItem], Date)
    case removeMembers(UUID, [WallpaperReference], Date)
    case setFavorite(WallpaperOrganizationItem, Bool, Date)
    case linkAlias(WallpaperReferenceAlias, Date)
    /// Explicit user-selected local replacement. The Store rechecks the old
    /// canonical relationship in its transaction before joining identities.
    case relocateLocalReference(WallpaperReference, WallpaperOrganizationItem, Date)
    case rememberLocator(WallpaperReferenceLocator)
    case removeRecent([WallpaperReference])
    case removeDeletedSources([WallpaperReference], Date)
    case clearRecent
    case setLibraryExcluded([WallpaperReference], Bool)
    case clearLibraryExclusion(WallpaperReference, expectedRevision: Int64?)
    case restoreOrganization(expected: LibraryCollectionsOrganizationState, replacement: LibraryCollectionsOrganizationState)
}

/// This token revokes asynchronous metadata writes after reset/relaunch. It
/// does not accept, commit or sequence playback: the existing playback ticket
/// supplies the monotonic sequence after its successful product commit.
nonisolated struct LibraryHistoryWriterToken: Sendable, Equatable {
    let resetEpoch: UUID
    let publisherID: UUID
}

nonisolated enum UserCollectionsError: Error, LocalizedError, Equatable {
    case database(String)
    case unsupportedSchema(Int32)
    case corruptData(String)
    case invalidReference
    case invalidName
    case missingPlaylist
    case invalidOrder
    case unavailableForOrganization
    case staleResetEpoch
    case organizationConflict
    case personalSettingsConflict
    case playlistMetadataConflict
    case invalidCoverAsset

    var errorDescription: String? {
        switch self {
        case .database(let message): return String(localized: "Couldn't read or write the user library: \(message)")
        case .unsupportedSchema(let version): return String(localized: "User library version \(version) isn’t supported by this app. Keep the original file.")
        case .corruptData(let field): return String(localized: "Couldn’t read the user library contents: \(field)")
        case .invalidReference: return String(localized: "The wallpaper reference is invalid.")
        case .invalidName: return String(localized: "Playlist name can’t be empty.")
        case .missingPlaylist: return String(localized: "The playlist no longer exists.")
        case .invalidOrder: return String(localized: "Playlist members have changed. Please reorder them.")
        case .unavailableForOrganization: return String(localized: "Only downloaded or locally available wallpapers can be added.")
        case .staleResetEpoch: return String(localized: "The operation was undone by a library reset.")
        case .organizationConflict: return String(localized: "The lists, Favorites, or identity relations changed, so this organizing action can’t be safely restored.")
        case .personalSettingsConflict: return String(localized: "The recovery state of the personal settings import changed; keep the recovery file and check again.")
        case .playlistMetadataConflict: return String(localized: "Playlist details have changed. Reopen the edit window.")
        case .invalidCoverAsset: return String(localized: "The playlist cover couldn’t be saved; the original cover was kept.")
        }
    }
}
