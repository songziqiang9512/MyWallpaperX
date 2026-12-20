import Foundation

extension SteamWorkshopService {
    private func existingWebResourceURL(for candidateURL: URL) -> URL? {
        let standardizedCandidateURL = candidateURL.resolvingSymlinksInPath().standardizedFileURL
        if FileManager.default.fileExists(atPath: standardizedCandidateURL.path) {
            return standardizedCandidateURL
        }

        let parentURL = standardizedCandidateURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parentURL.path) else {
            return nil
        }

        let pathComponents = standardizedCandidateURL.pathComponents.filter { $0 != "/" }
        guard !pathComponents.isEmpty else {
            return nil
        }

        var resolvedURL = URL(fileURLWithPath: "/", isDirectory: true)
        for component in pathComponents {
            let exactURL = resolvedURL.appendingPathComponent(component, isDirectory: false)
            if FileManager.default.fileExists(atPath: exactURL.path) {
                resolvedURL = exactURL
                continue
            }

            guard let directoryContents = try? FileManager.default.contentsOfDirectory(
                at: resolvedURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }

            guard let matchedURL = directoryContents.first(where: {
                $0.lastPathComponent.compare(component, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) else {
                return nil
            }
            resolvedURL = matchedURL
        }

        let standardizedResolvedURL = resolvedURL.resolvingSymlinksInPath().standardizedFileURL
        return FileManager.default.fileExists(atPath: standardizedResolvedURL.path) ? standardizedResolvedURL : nil
    }

    func effectiveWebPropertyValues(
        for record: SteamWorkshopDownloadRecord,
        descriptor: ResolvedWebProjectDescriptor
    ) -> [String: SteamWorkshopWebPropertyValue] {
        var values = descriptor.defaultValueMap
        for (key, value) in webPropertyOverrides(for: record) {
            values[key] = value
        }
        return values
    }

    func effectiveWebPropertyValues(
        for record: SteamWorkshopDownloadRecord,
        definitions: [SteamWorkshopWebPropertyDefinition],
        presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil
    ) -> [String: SteamWorkshopWebPropertyValue] {
        var values = Dictionary(uniqueKeysWithValues: definitions.map { ($0.key, $0.defaultValue) })
        for (key, value) in presets() ?? Self.webPresetValues(for: record) {
            values[key] = value
        }
        for (key, value) in webPropertyOverrides(for: record) {
            values[key] = value
        }
        return values
    }

    // Share authored membership within a projection; bookmarks and target URLs always resolve live.
    func resolvedWebResourceBinding(
        forKey key: String,
        definition: SteamWorkshopWebPropertyDefinition?,
        rawValue: SteamWorkshopWebPropertyValue,
        record: SteamWorkshopDownloadRecord,
        usesBookmarks: Bool = true,
        bindingContext: WebAuthorBindingContext? = nil,
        knownPathlikeKeys: @autoclosure () -> Set<String>? = nil
    ) -> ResolvedWebResourceBinding? {
        guard let rawString = rawValue.stringValue else { return nil }
        let isDirectoryDefinition = definition?.kind == .directory
        let isFileDefinition = definition?.kind == .file
        // An admitted empty preset set cannot classify ordinary text as a
        // resource. A missing context must still check the live author input.
        guard isDirectoryDefinition || isFileDefinition || bindingContext?.pathlikePresetValues.isEmpty != true else {
            return nil
        }
        let rawPath = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }

        let origin: ResolvedWebResourceBindingOrigin = definition == nil ? .presetFallback : .propertyDefinition
        let kind: ResolvedWebResourceBindingKind
        if isDirectoryDefinition {
            kind = .directory
        } else if isFileDefinition {
            kind = .file
        } else {
            let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard (knownPathlikeKeys() ?? bindingContext?.pathlikeKeys ?? webShellResourcePathLikeKeys(for: record))
                .contains(normalizedKey) else { return nil }
            kind = .pathlikePreset
        }

        let candidateRoots = bindingContext?.candidateRoots.map { ($0.source, $0.url) } ?? webResourceCandidateRoots(for: record)

        if usesBookmarks,
           kind != .pathlikePreset,
           let bookmarkURL = resolvedBookmarkedWebPropertyURL(forKey: key, record: record) {
            return ResolvedWebResourceBinding(
                key: key,
                rawValue: rawPath,
                kind: kind,
                fileType: definition?.fileType,
                resolvedURL: bookmarkURL,
                source: .bookmarkedOverride,
                origin: origin
            )
        }

        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            let candidateURL = URL(fileURLWithPath: normalized).resolvingSymlinksInPath().standardizedFileURL
            let resolvedCandidateURL = existingWebResourceURL(for: candidateURL)
            let bundledRoot = resolvedCandidateURL.flatMap { candidateURL in
                candidateRoots.first { isWebResource(candidateURL, containedIn: $0.1) }
            }
            return ResolvedWebResourceBinding(
                key: key,
                rawValue: rawPath,
                kind: kind,
                fileType: definition?.fileType,
                resolvedURL: bundledRoot == nil && usesBookmarks ? nil : resolvedCandidateURL,
                source: bundledRoot?.0 ?? (resolvedCandidateURL != nil && !usesBookmarks ? .absolutePath : .unresolved),
                origin: origin
            )
        }

        for (source, rootURL) in candidateRoots {
            let candidateURL = rootURL.appendingPathComponent(normalized).resolvingSymlinksInPath().standardizedFileURL
            guard isWebResource(candidateURL, containedIn: rootURL) else {
                continue
            }
            if let resolvedCandidateURL = existingWebResourceURL(for: candidateURL) {
                return ResolvedWebResourceBinding(
                    key: key,
                    rawValue: rawPath,
                    kind: kind,
                    fileType: definition?.fileType,
                    resolvedURL: resolvedCandidateURL,
                    source: source,
                    origin: origin
                )
            }
        }

        return ResolvedWebResourceBinding(
            key: key,
            rawValue: rawPath,
            kind: kind,
            fileType: definition?.fileType,
            resolvedURL: nil,
            source: .unresolved,
            origin: origin
        )
    }

    nonisolated func webResourceCandidateRoots(for record: SteamWorkshopDownloadRecord) -> [(ResolvedWebResourceBindingSource, URL)] {
        var candidateRoots: [(ResolvedWebResourceBindingSource, URL)] = []
        if record.isDependencyBackedWeb {
            // Dependency-backed presets commonly point at files owned by the shell sample,
            // while scripts and property definitions come from the dependency host.
            candidateRoots.append((.shellRoot, record.webShellRootURL))
        }
        if let rootURL = record.webHostRootURL ?? record.resolvedWebRootURL {
            let standardizedRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
            if candidateRoots.contains(where: { $0.1.path == standardizedRootURL.path }) == false {
                candidateRoots.append((.hostRoot, standardizedRootURL))
            }
        }
        let standardizedFolderURL = record.folderURL.resolvingSymlinksInPath().standardizedFileURL
        if candidateRoots.contains(where: { $0.1.path == standardizedFolderURL.path }) == false {
            candidateRoots.append((.recordFolder, standardizedFolderURL))
        }
        return candidateRoots
    }

    private func isWebResource(_ candidateURL: URL, containedIn rootURL: URL) -> Bool {
        let candidatePath = candidateURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPath = rootURL.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    func resolvedWebRuntimeProperty(
        forKey key: String,
        definition: SteamWorkshopWebPropertyDefinition,
        rawValue: SteamWorkshopWebPropertyValue,
        record: SteamWorkshopDownloadRecord,
        bindingContext: WebAuthorBindingContext? = nil,
        knownPathlikeKeys: @autoclosure () -> Set<String>? = nil
    ) -> (value: SteamWorkshopWebPropertyValue, binding: ResolvedWebResourceBinding?) {
        let binding = resolvedWebResourceBinding(
            forKey: key,
            definition: definition,
            rawValue: rawValue,
            record: record, bindingContext: bindingContext, knownPathlikeKeys: knownPathlikeKeys()
        )
        if definition.kind == .color,
           case let .string(rawString) = rawValue,
           let normalizedColor = Self.normalizedWebColorRuntimeString(from: rawString) {
            return (.string(normalizedColor), binding)
        }

        if let resolvedURL = binding?.resolvedURL {
            guard definition.kind != .file || Self.webFileURL(resolvedURL, matches: definition.fileType) else {
                return (.string(""), binding)
            }
            return (.string(resolvedURL.path), binding)
        }
        return (rawValue, binding)
    }

    /// This is the only projection from resolved bindings to playback authority.
    /// In particular, usesBookmarks:false (selection/bookmark creation) never
    /// supplies an execution grant, and unresolved author paths grant nothing.
    func resolvedWebResourceGrants(
        for record: SteamWorkshopDownloadRecord,
        definitions: [SteamWorkshopWebPropertyDefinition],
        valuesOverride: [String: SteamWorkshopWebPropertyValue]? = nil,
        effectiveRootURL: URL? = nil,
        bindingContext: WebAuthorBindingContext? = nil,
        presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil
    ) -> [WebWallpaperResourceGrant] {
        lazy var authoredPresets = presets() ?? Self.webPresetValues(for: record)
        let values = valuesOverride ?? effectiveWebPropertyValues(for: record, definitions: definitions, presets: authoredPresets)
        lazy var pathlikePresetValues = bindingContext?.pathlikePresetValues
            ?? webShellResourcePathLikePresetValues(for: record, presets: authoredPresets)
        lazy var knownPathlikeKeys = bindingContext?.pathlikeKeys ?? WebAuthorBindingContext.normalizedPathlikeKeys(pathlikePresetValues)
        var bindings: [ResolvedWebResourceBinding] = []
        for definition in definitions {
            if let binding = resolvedWebResourceBinding(forKey: definition.key, definition: definition,
                rawValue: values[definition.key] ?? definition.defaultValue, record: record, bindingContext: bindingContext,
                knownPathlikeKeys: knownPathlikeKeys) {
                bindings.append(binding)
            }
        }
        if !pathlikePresetValues.isEmpty {
            let definitionKeys = Set(definitions.map(\.key))
            for (key, value) in pathlikePresetValues where !definitionKeys.contains(key) {
                if let binding = resolvedWebResourceBinding(forKey: key, definition: nil,
                    rawValue: values[key] ?? value, record: record, bindingContext: bindingContext,
                    knownPathlikeKeys: knownPathlikeKeys) {
                    bindings.append(binding)
                }
            }
        }
        let resourceGrants = bindings.compactMap { binding -> WebWallpaperResourceGrant? in
            guard binding.source != .unresolved, binding.source != .absolutePath,
                  let url = binding.resolvedURL,
                  let facts = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else { return nil }
            if binding.kind == .directory || (binding.kind == .pathlikePreset && facts.isDirectory == true) {
                guard facts.isDirectory == true else { return nil }
                return .init(kind: .directory, url: url)
            }
            guard facts.isRegularFile == true,
                  binding.kind != .file || Self.webFileURL(url, matches: binding.fileType) else { return nil }
            return .init(kind: .file, url: url)
        }
        // These are independently trusted project namespaces, never a selected
        // file's parent. Dependency shell assets remain readable after clearing
        // a user bookmark; the handler already owns its effective root.
        let implicitRoot = effectiveRootURL?.standardizedFileURL ?? (record.webHostRootURL ?? record.resolvedWebRootURL ?? record.folderURL)
            .resolvingSymlinksInPath().standardizedFileURL
        let roots = bindingContext?.candidateRoots.map { ($0.source, $0.url) } ?? webResourceCandidateRoots(for: record)
        let namespaceGrants = roots.compactMap { _, root -> WebWallpaperResourceGrant? in
            let grant = WebWallpaperResourceGrant(kind: .directory, url: root)
            guard grant.url.path == root.path, grant.url != implicitRoot,
                  (try? grant.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return grant
        }
        return Array(Set(namespaceGrants + resourceGrants)).sorted {
            $0.url.path == $1.url.path ? $0.kind.rawValue < $1.kind.rawValue : $0.url.path < $1.url.path
        }
    }

}
