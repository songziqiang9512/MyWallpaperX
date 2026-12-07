import Foundation
import CryptoKit

nonisolated struct SceneProject {
    let rootURL: URL
    let projectFileURL: URL
    let entryPath: String
    let packageURL: URL?
    let declaredVersion: SceneDeclaredInteger
    let title: String?
    let supportsAudioProcessing: Bool
    let userProperties: SceneUserPropertyCatalog
    /// Witness of the bytes already read by this loader, independent of overrides.
    var sourceWitness: String? = nil
    var propertyDisplayLocalization: WorkshopPropertyLocalization = .empty

    nonisolated var entryURL: URL {
        rootURL.appendingPathComponent(entryPath)
    }
}

nonisolated struct SceneProjectLoader {
    nonisolated enum LoadError: LocalizedError {
        case missingProjectFile(URL)
        case invalidProjectJSON(URL)
        case notSceneProject

        var errorDescription: String? {
            switch self {
            case let .missingProjectFile(url):
                return String(localized: "Missing Scene project.json: \(url.path)")
            case let .invalidProjectJSON(url):
                return String(localized: "Couldn’t parse Scene project.json: \(url.path)")
            case .notSceneProject:
                return String(localized: "project.json doesn’t declare a scene type.")
            }
        }
    }

    func load(from rootURL: URL) throws -> SceneProject {
        let projectFileURL = rootURL.appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath: projectFileURL.path) else {
            throw LoadError.missingProjectFile(projectFileURL)
        }
        guard let data = try? Data(contentsOf: projectFileURL) else {
            throw LoadError.invalidProjectJSON(projectFileURL)
        }
        return try load(data: data, from: rootURL)
    }

    /// Playback supplies the bytes read by its existing loose Root.
    func load(data: Data, from rootURL: URL,
              packageExists: ((String) throws -> Bool)? = nil) throws -> SceneProject {
        let projectFileURL = rootURL.appendingPathComponent("project.json")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LoadError.invalidProjectJSON(projectFileURL)
        }

        let type = (root["type"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedLowercase
        guard type == "scene" else {
            throw LoadError.notSceneProject
        }

        let general = root["general"] as? [String: Any]
        let resolvedEntryPath = Self.entryPath(for: root["file"] as? String)

        return SceneProject(
            rootURL: rootURL,
            projectFileURL: projectFileURL,
            entryPath: resolvedEntryPath,
            packageURL: try SceneProjectLoader.scenePackageURL(
                in: rootURL,
                entryPath: resolvedEntryPath,
                packageExists: packageExists
            ),
            declaredVersion: SceneDeclaredInteger.parse(
                root: root,
                fieldName: "version"
            ),
            title: root["title"] as? String,
            supportsAudioProcessing: general?["supportsaudioprocessing"] as? Bool ?? false,
            userProperties: SceneUserPropertyDefinitionParser().parse(projectRoot: root),
            sourceWitness: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            propertyDisplayLocalization: .init(projectRoot: root)
        )
    }

    static func entryPath(for declaredFile: String?) -> String {
        let path = declaredFile?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        return path.flatMap { $0.isEmpty ? nil : $0 } ?? "scene.json"
    }

    static func scenePackageURL(in rootURL: URL, entryPath: String,
                                packageExists: ((String) throws -> Bool)? = nil) rethrows -> URL? {
        let entryFileName = (entryPath as NSString).lastPathComponent
        let entryBaseName = (entryFileName as NSString).deletingPathExtension
        let derivedPackageName = entryBaseName.isEmpty ? "scene.pkg" : "\(entryBaseName).pkg"
        let packageNames = derivedPackageName == "scene.pkg"
            ? [derivedPackageName]
            : [derivedPackageName, "scene.pkg"]
        for name in packageNames {
            let url = rootURL.appendingPathComponent(name)
            if try packageExists?(name) ?? FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
}
