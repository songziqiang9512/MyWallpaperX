import Foundation

nonisolated struct SteamWorkshopScenePreset {
    var values: [String: SceneUserPropertyValue] = [:]
    var textures: [String: ScenePlaybackTextureReference] = [:]

    init(record: SteamWorkshopDownloadRecord) {
        guard let host = record.scenePresetHost,
              let preset = SteamWorkshopService.loadWebProjectRootStatic(for: record)?["preset"] as? [String: Any],
              let project = SteamWorkshopService.loadWebProjectRootStatic(
                projectFileURL: host.folder.appendingPathComponent("project.json")),
              let general = project["general"] as? [String: Any],
              let definitions = general["properties"] as? [String: Any] else { return }

        let root = record.folderURL.resolvingSymlinksInPath().standardizedFileURL
        for (key, raw) in preset {
            guard let definition = definitions[key] as? [String: Any],
                  let value = SceneUserPropertyValue.parse(raw) else { continue }
            let type = (definition["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if SceneUserPropertyKind.authored(type) == .sceneTexture {
                guard let path = value.stringValue, !path.isEmpty else { continue }
                let url = root.appendingPathComponent(path.replacingOccurrences(of: "\\", with: "/"))
                    .resolvingSymlinksInPath().standardizedFileURL
                guard url.path.hasPrefix(root.path + "/"),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                textures[key] = .init(url: url, bookmarkData: nil)
                values[key] = .string(url.path)
            } else {
                values[key] = value
            }
        }
    }

    func applying(to catalog: SceneUserPropertyCatalog) -> SceneUserPropertyCatalog {
        guard !values.isEmpty else { return catalog }
        let defaults = catalog.effectiveValues(overrides: values)
        var definitions = catalog.definitions
        for index in definitions.indices {
            definitions[index].defaultValue = defaults[definitions[index].key]
        }
        return .init(definitions: definitions)
    }
}
