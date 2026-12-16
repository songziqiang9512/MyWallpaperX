import Foundation

nonisolated struct SceneScriptDynamicImageReference: Equatable, Hashable, Sendable {
    let authoredPath: String
    let modelPath: String
}

/// Lossless resource planning for the bounded dynamic image-layer slice.
/// JavaScript still executes in QuickJS; this only identifies direct literal
/// model requests early enough to prepare their immutable GPU resources off
/// the render path.
nonisolated enum SceneScriptDynamicImageReferenceAnalysis {
    static func references(
        in source: String,
        descriptor: SceneRenderDescriptor
    ) -> [SceneScriptDynamicImageReference]? {
        references(in: source, availableModelPaths: descriptor.modelMaterialLinks.map(\.modelPath))
    }

    static func references(
        in source: String,
        availableModelPaths: [String]
    ) -> [SceneScriptDynamicImageReference]? {
        literalRequests(in: source).map { references(for: $0, lookup: { path in
            availableModelPaths.first { $0.caseInsensitiveCompare(path) == .orderedSame }
        }) }
    }

    nonisolated struct LiteralRequests {
        let paths: [String]
        let workshopID: String?
    }

    /// The closure may retry a model after a failed parse, never the script.
    static func literalRequests(in source: String) -> LiteralRequests? {
        guard source.utf8.count <= 65_536,
              source.range(of: "thisScene", options: .literal) != nil,
              source.range(of: "createLayer", options: .literal) != nil else { return nil }
        guard let tokens = SceneLaunchOriginTransitionLexer.referenceTokens(source) else { return nil }
        var literals: [String] = []
        var hasInvocation = false
        var workshopID: String?
        for index in tokens.indices {
            if index + 4 < tokens.count, tokens[index] == .identifier("export"),
               ["let", "const", "var"].contains(tokens[index + 1].identifierValue ?? ""),
               tokens[index + 2] == .identifier("__workshopId"), tokens[index + 3] == .symbol("="),
               let value = tokens[index + 4].stringValue,
               value.count <= 32, !value.isEmpty, value.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                workshopID = workshopID ?? value
            }
            if let path = registeredAssetPath(in: tokens, at: index) {
                literals.append(path)
            }
            guard index + 4 < tokens.count, tokens[index] == .identifier("thisScene"),
                  tokens[index + 1] == .symbol("."), tokens[index + 2] == .identifier("createLayer"),
                  tokens[index + 3] == .symbol("(") else { continue }
            hasInvocation = true
            literals += literalPaths(tokens, argument: index + 4)
        }
        guard hasInvocation else { return nil }
        return .init(paths: literals.compactMap(normalizedPath), workshopID: workshopID)
    }

    static func references(
        for requests: LiteralRequests,
        lookup: (String) -> String?
    ) -> [SceneScriptDynamicImageReference] {
        var references: [SceneScriptDynamicImageReference] = []
        var seen: Set<String> = []
        for authored in requests.paths {
            guard let resolved = lookup(authored) ?? namespacedModelPath(
                authored, workshopID: requests.workshopID
            ).flatMap(lookup), seen.insert(authored.lowercased()).inserted else { continue }
            references.append(.init(authoredPath: authored, modelPath: resolved))
        }
        return references
    }

    /// Exact ordered compare is preserved for Unicode and case aliases. An
    /// ASCII key excludes only other ASCII paths; an earlier Unicode alias
    /// (e.g. Straße/STRASSE) must still compete with an ASCII hit.
    nonisolated struct ModelLookup {
        private let paths: [String]
        private let firstASCIIIndex: [String: Int]
        private let unicodeIndices: [Int]

        init(_ paths: [String]) {
            self.paths = paths
            var first: [String: Int] = [:]
            var unicode: [Int] = []
            for (index, path) in paths.enumerated() {
                if path.utf8.allSatisfy({ (32 ..< 127).contains($0) }) {
                    let key = path.lowercased()
                    if first[key] == nil { first[key] = index }
                } else { unicode.append(index) }
            }
            firstASCIIIndex = first
            unicodeIndices = unicode
        }

        func resolve(_ path: String) -> String? {
            guard path.utf8.allSatisfy({ (32 ..< 127).contains($0) }) else {
                return paths.first { $0.caseInsensitiveCompare(path) == .orderedSame }
            }
            let ascii = firstASCIIIndex[path.lowercased()]
            for index in unicodeIndices {
                if let ascii, index >= ascii { break }
                if paths[index].caseInsensitiveCompare(path) == .orderedSame { return paths[index] }
            }
            return ascii.map { paths[$0] }
        }
    }

    private static func registeredAssetPath(
        in tokens: [SceneLaunchOriginTransitionToken], at index: Int
    ) -> String? {
        guard index + 5 < tokens.count, tokens[index] == .identifier("engine"),
              tokens[index + 1] == .symbol("."), tokens[index + 2] == .identifier("registerAsset"),
              tokens[index + 3] == .symbol("("), let path = tokens[index + 4].stringValue,
              tokens[index + 5] == .symbol(",") || tokens[index + 5] == .symbol(")") else { return nil }
        return path
    }

    private static func namespacedModelPath(_ authored: String, workshopID: String?) -> String? {
        guard let workshopID, authored.lowercased().hasPrefix("models/") else { return nil }
        return "models/workshop/\(workshopID)/\(authored.dropFirst("models/".count))"
    }

    private static func normalizedPath(_ raw: String) -> String? {
        let path = raw.utf8.contains(UInt8(ascii: "\\")) ? raw.replacingOccurrences(of: "\\", with: "/") : raw
        guard !path.isEmpty, path.utf8.count <= 1_024,
              !path.hasPrefix("/") else { return nil }
        if path.utf8.contains(UInt8(ascii: ":")),
           path.range(of: #"^[A-Za-z]:/"#, options: .regularExpression) != nil { return nil }
        let components = path.split(
            separator: "/", omittingEmptySubsequences: false
        )
        guard components.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".."
        }) else { return nil }
        return path
    }

    /// The supported object lane is flat: only a direct image String field,
    /// with arbitrary VM expressions in other fields. No expression evaluation.
    private static func literalPaths(
        _ tokens: [SceneLaunchOriginTransitionToken], argument: Int
    ) -> [String] {
        if let value = tokens[argument].stringValue,
           argument + 1 < tokens.count, tokens[argument + 1] == .symbol(")") { return [value] }
        guard tokens[argument] == .symbol("{") else { return [] }
        var fields: [String] = []
        var parentheses = 0
        var brackets = 0
        for index in (argument + 1)..<tokens.count {
            let token = tokens[index]
            if token == .symbol("{") { return [] }
            if token == .symbol("}") {
                return index + 1 < tokens.count && tokens[index + 1] == .symbol(")") ? fields : []
            }
            if parentheses == 0 && brackets == 0,
               index == argument + 1 || tokens[index - 1] == .symbol(","),
               (token.identifierValue ?? token.stringValue) == "image",
               index + 3 < tokens.count, tokens[index + 1] == .symbol(":"),
               let path = tokens[index + 2].stringValue,
               [SceneLaunchOriginTransitionToken.symbol(","), .symbol("}")].contains(tokens[index + 3]) {
                fields.append(path)
            }
            if token == .symbol("(") { parentheses += 1 }
            if token == .symbol(")") { parentheses -= 1 }
            if token == .symbol("[") { brackets += 1 }
            if token == .symbol("]") { brackets -= 1 }
        }
        return []
    }
}
