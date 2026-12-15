import Foundation

nonisolated struct LibraryPersonalSettingsPlan: Codable, Sendable {
    let commandID: UUID
    let resetEpoch: UUID
    let expectedOrganization: LibraryCollectionsOrganizationState
    let sourcePatches: [PersonalSettingsSourcePatch]
    let beforePreferences: PersonalSettingsPreferences
    let targetPreferences: PersonalSettingsPreferences
    let collections: LibraryCollectionsPersonalSettingsImport
    let summary: PersonalSettingsImportSummary
}

/// One-shot profile mapping. Filesystem normalization/availability is supplied
/// by the explicit import action; this mapper performs no I/O or source edits.
nonisolated enum LibraryPersonalSettings {
    static func decode(_ data: Data) throws -> PersonalSettingsPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PersonalSettingsPayload.self, from: data)
    }

    static func encode(_ payload: PersonalSettingsPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    static func export(sources: [PersonalSettingsLocalSource], preferences: PersonalSettingsPreferences,
                       state: UserCollectionsSnapshot, coverAssets: [WallpaperPlaylistCoverAsset] = [],
                       at date: Date = Date()) throws -> PersonalSettingsPayload {
        let canonical = try aliasMap(state.aliases)
        var references: [WallpaperReference] = []
        var seen = Set<WallpaperReference>()
        for reference in sources.map(\.reference) + state.members.map(\.reference)
            + state.favorites.map(\.reference) + state.locators.map(\.reference)
            + state.excludedLibraryReferences.map(\.reference) {
            let ref = canonical[reference] ?? reference
            if seen.insert(ref).inserted { references.append(ref) }
        }
        let favorites = Dictionary(uniqueKeysWithValues: state.favorites.map { ($0.reference, $0) })
        var collections = LibraryCollectionsPersonalSettingsImport()
        collections.playlists = state.playlists
        collections.members = state.members
        collections.favoriteStates = references.map {
            .init(reference: $0, isFavorite: favorites[$0] != nil, favoritedAt: favorites[$0]?.favoritedAt)
        }
        collections.locators = state.locators
        collections.aliases = state.aliases
        let covers = try checkedCoverAssets(coverAssets)
        let needed = Set(state.playlists.compactMap(\.customCoverAssetID))
        guard needed.isSubset(of: Set(covers.keys)) else { throw PersonalSettingsError.invalidPayload(String(localized: "The list cover copy is missing.")) }
        collections.coverAssets = needed.sorted { $0.uuidString < $1.uuidString }.compactMap { covers[$0] }
        let excluded = Set(state.excludedLibraryReferences.map { canonical[$0.reference] ?? $0.reference })
        collections.libraryExclusionStates = references.filter {
            $0.provider == .videoLibrary || $0.provider == .staticImageLibrary
        }.map { .init(reference: $0, isExcluded: excluded.contains($0)) }
        var preferences = preferences
        if let reference = preferences.screenSaver?.reference {
            preferences.screenSaver?.reference = canonical[reference] ?? reference
        }
        return PersonalSettingsPayload(exportedAt: date, preferences: preferences, sources: sources, collections: collections)
    }

    static func plan(_ payload: PersonalSettingsPayload, sources: [PersonalSettingsLocalSource],
                     beforePreferences: PersonalSettingsPreferences, targetPreferences: PersonalSettingsPreferences,
                     state: UserCollectionsSnapshot, normalizedPaths: [String: String], missingPathCount: Int,
                     commandID: UUID = UUID()) throws -> LibraryPersonalSettingsPlan {
        var sourceByRef: [WallpaperReference: PersonalSettingsLocalSource] = [:]
        sourceByRef.reserveCapacity(sources.count)
        var sourceByPath: [WallpaperProvider: [String: PersonalSettingsLocalSource]] = [:]
        for source in sources {
            try validate(source)
            guard sourceByRef.updateValue(source, forKey: source.reference) == nil else {
                throw PersonalSettingsError.invalidPayload(String(localized: "Duplicate Source ID"))
            }
            sourceByPath[source.reference.provider, default: [:]][normalizedPaths[source.path] ?? source.path] = source
        }
        var remapping: [WallpaperReference: WallpaperReference] = [:]
        var patchIndex: [WallpaperReference: Int] = [:]
        var patches: [PersonalSettingsSourcePatch] = []
        var merged = 0, created = 0

        let incoming = payload.collections
        var declarations: [WallpaperReference: PersonalSettingsLocalSource] = [:]
        for source in payload.sources {
            if let previous = declarations.updateValue(source, forKey: source.reference), previous != source {
                throw PersonalSettingsError.invalidPayload(String(localized: "Source ID Declaration Conflict"))
            }
            try validate(source)
            let normalizedPath = normalizedPaths[source.path] ?? source.path
            let existing = sourceByRef[source.reference]
                ?? sourceByPath[source.reference.provider]?[normalizedPath]
            let reference = existing?.reference ?? source.reference
            let title = source.title.isEmpty ? (existing?.title ?? URL(fileURLWithPath: normalizedPath).lastPathComponent) : source.title
            let firstIndexedAt = reference.provider == .videoLibrary ? (existing?.firstIndexedAt ?? source.firstIndexedAt) : nil
            let target = PersonalSettingsLocalSource(reference: reference, path: existing?.path ?? normalizedPath,
                                                     title: title, firstIndexedAt: firstIndexedAt)
            // Multiple declarations can converge on one local path. Keep its
            // first position and pre-import value, replacing just the target.
            if let index = patchIndex[reference] {
                patches[index] = .init(before: patches[index].before, target: target)
            } else {
                patchIndex[reference] = patches.count
                patches.append(.init(before: existing, target: target))
                if existing == nil { created += 1 } else { merged += 1 }
            }
            sourceByRef[reference] = target
            sourceByPath[reference.provider, default: [:]][normalizedPath] = target
            remapping[source.reference] = reference == source.reference ? nil : reference
        }
        func mapped(_ reference: WallpaperReference) -> WallpaperReference { remapping[reference] ?? reference }
        var collections = incoming
        // With unchanged IDs, retain these immutable value arrays. Alias proof and
        // hidden-source validation below are still required even without remapping.
        if !remapping.isEmpty {
            collections.members = incoming.members.map {
                .init(playlistID: $0.playlistID, reference: mapped($0.reference), position: $0.position, addedAt: $0.addedAt)
            }
            collections.favoriteStates = incoming.favoriteStates.map {
                .init(reference: mapped($0.reference), isFavorite: $0.isFavorite, favoritedAt: $0.favoritedAt)
            }
            collections.locators = incoming.locators.map { .init(reference: mapped($0.reference), locator: $0.locator) }
        }
        collections.aliases = incoming.aliases.compactMap {
            let alias = mapped($0.alias), canonical = mapped($0.canonical)
            return alias == canonical ? nil : .init(alias: alias, canonical: canonical, proof: .restoredSourceRecord)
        }
        collections.libraryExclusionStates = incoming.libraryExclusionStates.filter {
            ($0.reference.provider == .videoLibrary || $0.reference.provider == .staticImageLibrary)
                && (mapped($0.reference).provider == .videoLibrary || mapped($0.reference).provider == .staticImageLibrary)
        }.map { .init(reference: mapped($0.reference), isExcluded: $0.isExcluded) }
        collections.expectedLibraryExclusions = state.excludedLibraryReferences
        var locatedReferences = Set(collections.locators.lazy.map(\.reference))
        for patch in patches {
            let target = patch.target, reference = target.reference
            if locatedReferences.insert(reference).inserted {
                collections.locators.append(.init(reference: reference, locator: .init(path: target.path, titleHint: target.title,
                    mediaKind: reference.provider == .videoLibrary ? .video : .image, provenance: "personal-settings")))
            }
        }
        let canonical = try validate(collections, state: state)
        collections.libraryExclusionStates.removeAll {
            let provider = (canonical[$0.reference] ?? $0.reference).provider
            return provider != .videoLibrary && provider != .staticImageLibrary
        }
        var targetPreferences = targetPreferences
        // Only an explicitly imported intent follows the import's source map.
        // An unselected preference must not remap the existing local choice.
        if var screenSaver = payload.preferences.screenSaver {
            if let reference = screenSaver.reference {
                screenSaver.reference = remapping[reference] ?? reference
            }
            targetPreferences.screenSaver = screenSaver
        }
        return .init(commandID: commandID, resetEpoch: state.resetEpoch, expectedOrganization: state.organizationState,
                     sourcePatches: patches, beforePreferences: beforePreferences,
                     targetPreferences: targetPreferences, collections: collections,
                     summary: .init(mergedWallpaperCount: merged, createdWallpaperCount: created,
                                    missingPathCount: missingPathCount, tagCount: collections.playlists.count))
    }

    static func paths(in payload: PersonalSettingsPayload, sources: [PersonalSettingsLocalSource]) -> [String] {
        sources.map(\.path) + payload.sources.map(\.path) + payload.collections.locators.compactMap { $0.locator.path }
    }

    private static func validate(_ source: PersonalSettingsLocalSource) throws {
        guard [.videoLibrary, .staticImageLibrary].contains(source.reference.provider),
              !source.reference.sourceID.isEmpty, !source.path.isEmpty else {
            throw PersonalSettingsError.invalidPayload(String(localized: "Local Source Reference"))
        }
    }

    private static func validate(_ payload: LibraryCollectionsPersonalSettingsImport, state: UserCollectionsSnapshot) throws -> [WallpaperReference: WallpaperReference] {
        let covers = try checkedCoverAssets(payload.coverAssets)
        var ids = Set<UUID>()
        for playlist in payload.playlists {
            guard ids.insert(playlist.id).inserted, !playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, playlist.sidebarRank >= 0,
                  playlist.createdAt.timeIntervalSince1970.isFinite, playlist.modifiedAt.timeIntervalSince1970.isFinite else {
                throw PersonalSettingsError.invalidPayload(String(localized: "Playlist"))
            }
            if let id = playlist.customCoverAssetID, covers[id] == nil {
                throw PersonalSettingsError.invalidPayload(String(localized: "The list cover copy is missing."))
            }
        }
        for member in payload.members {
            guard ids.contains(member.playlistID), !member.reference.sourceID.isEmpty, member.position >= 0,
                  member.addedAt.timeIntervalSince1970.isFinite else { throw PersonalSettingsError.invalidPayload(String(localized: "List Members")) }
        }
        let previous = try aliasMap(state.aliases)
        var aliases = Dictionary(uniqueKeysWithValues: state.aliases.map { ($0.alias, $0) })
        var incoming = Set<WallpaperReference>()
        for alias in payload.aliases {
            guard incoming.insert(alias.alias).inserted else { throw PersonalSettingsError.invalidPayload(String(localized: "Duplicate Identity Declaration")) }
            let existing = previous[alias.alias] ?? alias.alias
            let target = previous[alias.canonical] ?? alias.canonical
            guard existing == alias.alias || existing == target else { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration Conflict")) }
            if let prior = aliases[alias.alias] {
                guard (previous[prior.canonical] ?? prior.canonical) == target else { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration Conflict")) }
            } else { aliases[alias.alias] = alias }
        }
        let canonical = try aliasMap(Array(aliases.values))
        for alias in state.aliases {
            guard canonical[alias.alias] == previous[alias.alias] else { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration Redirect")) }
        }
        var states: [WallpaperReference: Bool] = [:]
        for favorite in payload.favoriteStates {
            guard !favorite.reference.sourceID.isEmpty,
                  favorite.favoritedAt?.timeIntervalSince1970.isFinite != false else { throw PersonalSettingsError.invalidPayload(String(localized: "Favorite")) }
            let reference = canonical[favorite.reference] ?? favorite.reference
            if let previous = states[reference], previous != favorite.isFavorite { throw PersonalSettingsError.invalidPayload(String(localized: "Favorite Status Conflict")) }
            states[reference] = favorite.isFavorite
        }
        guard payload.locators.allSatisfy({ !$0.reference.sourceID.isEmpty }) else { throw PersonalSettingsError.invalidPayload(String(localized: "Source Hint")) }
        var exclusions: [WallpaperReference: Bool] = [:]
        for item in payload.libraryExclusionStates {
            guard !item.reference.sourceID.isEmpty else { throw PersonalSettingsError.invalidPayload(String(localized: "Library Hidden Reference")) }
            let reference = canonical[item.reference] ?? item.reference
            if let previous = exclusions.updateValue(item.isExcluded, forKey: reference), previous != item.isExcluded {
                throw PersonalSettingsError.invalidPayload(String(localized: "Library Hidden State Conflict"))
            }
        }
        return canonical
    }

    private static func checkedCoverAssets(_ assets: [WallpaperPlaylistCoverAsset]) throws -> [UUID: WallpaperPlaylistCoverAsset] {
        var result: [UUID: WallpaperPlaylistCoverAsset] = [:]
        for asset in assets {
            guard asset.isValidControlledCopy else { throw PersonalSettingsError.invalidPayload(String(localized: "List Cover Copy")) }
            if let previous = result.updateValue(asset, forKey: asset.id), previous != asset {
                throw PersonalSettingsError.invalidPayload(String(localized: "List Cover Copy ID Conflict"))
            }
        }
        return result
    }

    private static func aliasMap(_ aliases: [WallpaperReferenceAlias]) throws -> [WallpaperReference: WallpaperReference] {
        var edges: [WallpaperReference: WallpaperReference] = [:]
        for alias in aliases {
            guard !alias.alias.sourceID.isEmpty, !alias.canonical.sourceID.isEmpty,
                  alias.alias != alias.canonical else { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration")) }
            if let previous = edges[alias.alias], previous != alias.canonical { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration Conflict")) }
            edges[alias.alias] = alias.canonical
        }
        var resolved: [WallpaperReference: WallpaperReference] = [:]
        for source in edges.keys {
            var cursor = source, seen = Set<WallpaperReference>()
            while let next = edges[cursor] {
                guard seen.insert(cursor).inserted else { throw PersonalSettingsError.invalidPayload(String(localized: "Identity Declaration Cycle")) }
                cursor = next
            }
            resolved[source] = cursor
        }
        return resolved
    }
}
