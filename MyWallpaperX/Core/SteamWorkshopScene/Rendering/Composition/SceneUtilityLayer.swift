import Foundation

nonisolated struct SceneUtilityLayer: Codable, Equatable {
    nonisolated enum Kind: String, Codable, CaseIterable {
        case composition
        case project
        case fullscreen
    }

    nonisolated struct FramebufferSource: Codable, Equatable {
        let materialPath: String
    }

    let kind: Kind
    let copyBackground: Bool
    let passthrough: Bool
    /// Preserve the author's omission separately from the resolved behavior.
    var authoredCopyBackground: Bool? = nil
    /// An authored Program evaluates the current main target in local pixels.
    /// Its admitted material's read-only depth state belongs to final replay.
    var framebufferSource: FramebufferSource? = nil

    nonisolated static func parse(
        imagePath: String?,
        object: [String: Any]
    ) -> SceneUtilityLayer? {
        guard let kind = kind(for: imagePath) else { return nil }
        let config = object["config"] as? [String: Any]
        let authoredCopyBackground = boolValue(object["copybackground"])
        return SceneUtilityLayer(
            kind: kind,
            copyBackground: authoredCopyBackground ?? (kind != .fullscreen),
            passthrough: boolValue(config?["passthrough"]) ?? false,
            authoredCopyBackground: authoredCopyBackground
        )
    }

    nonisolated static func kind(for imagePath: String?) -> Kind? {
        let normalized = imagePath?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .localizedLowercase
        switch normalized {
        case "models/util/composelayer.json": return .composition
        case "models/util/projectlayer.json": return .project
        case "models/util/fullscreenlayer.json": return .fullscreen
        default: return nil
        }
    }

    nonisolated private static func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let wrapped = raw as? [String: Any] {
            return wrapped["value"] as? Bool
        }
        return nil
    }
}
