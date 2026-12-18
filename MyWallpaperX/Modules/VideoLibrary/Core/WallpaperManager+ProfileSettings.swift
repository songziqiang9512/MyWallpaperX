import Foundation

extension WallpaperManager {
    var personalSettingsSources: [PersonalSettingsLocalSource] {
        wallpapers.map { .init(reference: .init(provider: .videoLibrary, sourceID: $0.id), path: $0.path, title: $0.title, firstIndexedAt: $0.firstIndexedAt) }
    }

    /// Source metadata only. Relationships, history and playback remain with
    /// their existing owners; profiles never write retired tag/favorite fields.
    func applyPersonalSettingsSources(_ patches: [PersonalSettingsSourcePatch]) throws {
        guard videoLibrary.didFinishInitialIndexLoad else { throw PersonalSettingsError.indexLoading }
        guard patches.contains(where: { $0.target.reference.provider == .videoLibrary }) else { return }
        var target = wallpapers
        var lookup = PersonalSettingsSourcePatch.RowLookup()
        var appendPaths = PersonalSettingsSourcePatch.AppendPaths()
        for patch in patches where patch.target.reference.provider == .videoLibrary {
            let ref = patch.target.reference
            let index = lookup.firstIndex(of: ref, count: target.count) { target[$0].id }
            let current = index.map { PersonalSettingsLocalSource(reference: ref, path: target[$0].path, title: target[$0].title, firstIndexedAt: target[$0].firstIndexedAt) }
            guard current == patch.before || current == patch.target else { throw PersonalSettingsError.sourceChanged }
            if let index {
                let old = target[index]
                target[index] = VideoWallpaper(id: old.id, title: patch.target.title, path: old.path,
                    thumbnailPath: old.thumbnailPath, staticFramePath: old.staticFramePath, isFavorite: old.isFavorite,
                    lastUsed: old.lastUsed, tags: old.tags, fileSize: old.fileSize, duration: old.duration, resolution: old.resolution,
                    firstIndexedAt: old.firstIndexedAt ?? patch.target.firstIndexedAt)
            } else {
                try appendPaths.check(patch.target.path, count: target.count, pathAt: { target[$0].path },
                                      normalize: normalizedPath)
                target.append(VideoWallpaper(id: ref.sourceID, title: patch.target.title, path: patch.target.path, lastUsed: .distantPast,
                                             firstIndexedAt: patch.target.firstIndexedAt))
            }
        }
        // Already-applied patches still retry a previous failed durable save.
        try videoLibrary.persistReplacement(target)
    }

    func applyPersonalSettingsPreferences(expected: PersonalSettingsPreferences, target: PersonalSettingsPreferences) throws {
        let current = PersonalSettingsPreferences(from: settings)
        guard expected == current || target == current else { throw PersonalSettingsError.preferencesChanged }
        let updated = target.applying(to: settings)
        try persistSettingsNow(updated)
        if settings != updated {
            settings = updated
            PlaybackPolicyController.shared.updateSettings(updated)
        }
        if let startOnBoot = target.startOnBoot, expected.startOnBoot != startOnBoot {
            updateLoginItemStatus()
        }
    }
}
