#if DEBUG
import Foundation

nonisolated struct SceneResourceReferenceIndex {
    nonisolated struct Match {
        let referencedPath: String
        let matchedPath: String?
        let isBuiltInReference: Bool
        let isRuntimeProvidedReference: Bool

        nonisolated var isResolved: Bool {
            matchedPath != nil
        }

        nonisolated var isMissing: Bool {
            isResolved == false
                && isBuiltInReference == false
                && isRuntimeProvidedReference == false
        }
    }

    let matches: [Match]

    nonisolated var resolvedCount: Int {
        matches.filter(\.isResolved).count
    }

    nonisolated var builtInReferenceCount: Int {
        matches.filter(\.isBuiltInReference).count
    }

    nonisolated var runtimeProvidedReferenceCount: Int {
        matches.filter(\.isRuntimeProvidedReference).count
    }

    nonisolated var missingReferences: [String] {
        matches.compactMap { $0.isMissing ? $0.referencedPath : nil }
    }
}

nonisolated struct SceneResourceReferenceIndexBuilder {
    nonisolated func build(
        document: SceneDocument,
        resourceView: SceneResourceView
    ) -> SceneResourceReferenceIndex {
        build(
            document: document,
            availableRelativePaths: resourceView.availableRelativePaths
        )
    }

    nonisolated private func build(
        document: SceneDocument,
        availableRelativePaths: [String]
    ) -> SceneResourceReferenceIndex {
        let availablePaths = Set(availableRelativePaths.lazy.map(Self.normalizedPath))

        let matches = document.referencedResourcePaths.map { path in
            let normalized = Self.normalizedPath(path)
            return SceneResourceReferenceIndex.Match(
                referencedPath: path,
                matchedPath: Self.matchPath(normalized, in: availablePaths),
                isBuiltInReference: Self.isBuiltInReference(normalized),
                isRuntimeProvidedReference: SceneNamedTextureReference.parse(
                    Self.normalizedControlReference(path)
                ) != nil
            )
        }

        return SceneResourceReferenceIndex(matches: matches)
    }

    nonisolated private static func matchPath(_ path: String, in availablePaths: Set<String>) -> String? {
        if availablePaths.contains(path) {
            return path
        }

        let jsonPath = path + ".json"
        if availablePaths.contains(jsonPath) {
            return jsonPath
        }

        let materialPath = "materials/" + path + ".json"
        if availablePaths.contains(materialPath) {
            return materialPath
        }

        let texturePath = "materials/" + path + ".tex"
        if availablePaths.contains(texturePath) {
            return texturePath
        }

        let directTexturePath = path + ".tex"
        if availablePaths.contains(directTexturePath) {
            return directTexturePath
        }

        return nil
    }

    nonisolated private static func isBuiltInReference(_ path: String) -> Bool {
        path.hasPrefix("models/util/")
    }

    nonisolated private static func normalizedPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").localizedLowercase
    }

    nonisolated private static func normalizedControlReference(_ path: String) -> String {
        path
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
    }
}
#else
nonisolated enum SceneResourceReferenceIndex {}
#endif
