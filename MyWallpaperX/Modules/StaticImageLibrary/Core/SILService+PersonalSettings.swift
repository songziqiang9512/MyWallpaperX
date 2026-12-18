import Foundation

extension SILService {
    var personalSettingsSources: [PersonalSettingsLocalSource] {
        wallpapers.map { .init(reference: .init(provider: .staticImageLibrary, sourceID: $0.id), path: $0.path, title: $0.title) }
    }

    func applyPersonalSettingsSources(_ patches: [PersonalSettingsSourcePatch], at date: Date) throws {
        guard patches.contains(where: { $0.target.reference.provider == .staticImageLibrary }) else { return }
        var target = wallpapers
        var lookup = PersonalSettingsSourcePatch.RowLookup()
        var appendPaths = PersonalSettingsSourcePatch.AppendPaths()
        for patch in patches where patch.target.reference.provider == .staticImageLibrary {
            let reference = patch.target.reference
            let index = lookup.firstIndex(of: reference, count: target.count) { target[$0].id }
            let current = index.map { PersonalSettingsLocalSource(reference: reference, path: target[$0].path, title: target[$0].title) }
            guard current == patch.before || current == patch.target else { throw PersonalSettingsError.sourceChanged }
            if let index {
                target[index].title = patch.target.title
            } else {
                try appendPaths.check(patch.target.path, count: target.count, pathAt: { target[$0].path }) {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
                }
                target.append(SILWallpaper(personalSettingsSource: patch.target, at: date))
            }
        }
        try persistWallpaperMetadata(target, synchronize: true)
        if wallpapers != target { wallpapers = target }
    }
}

extension SILWallpaper {
    /// Offline recovery creates no stat/ImageIO/thumbnail demand.
    init(personalSettingsSource source: PersonalSettingsLocalSource, at date: Date) {
        id = source.reference.sourceID
        path = source.path
        title = source.title
        fileSize = nil; pixelWidth = nil; pixelHeight = nil
        tags = []; lastUsed = .distantPast; addedAt = date
    }
}
