import Foundation

extension SteamWorkshopService {
    nonisolated func resolvedWebHostCapabilitySnapshot() -> ResolvedWebHostCapabilitySnapshot {
        ResolvedWebHostCapabilitySnapshot(
            userPropertiesLevel: .basic,
            generalProperties: .init(
                applyListenerLevel: .basic,
                fpsLevel: .basic
            ),
            directoryNotificationsLevel: .placeholder,
            audioListenerLevel: .basic,
            audioStreamLevel: .basic,
            media: .init(
                statusLevel: .basic,
                propertiesLevel: .basic,
                thumbnailLevel: .basic,
                timelineLevel: .basic,
                playbackLevel: .basic
            ),
            pluginBridgeLevel: .placeholder,
            rgbBridgeLevel: .placeholder,
            pauseBridgeLevel: .basic,
            volumeBridgeLevel: .basic
        )
    }

    func resolvedWebStaticContentSummary(
        for record: SteamWorkshopDownloadRecord,
        entryURL: URL,
        rootURL: URL
    ) -> ResolvedWebStaticContentSummary {
        resolvedWebStaticContentSummary(
            for: record,
            entryURL: entryURL,
            rootURL: rootURL,
            propertyDefinitions: webPropertyDefinitions(for: record)
        )
    }

    /// 解析核：definitions 由调用方解析后传入（后台段不回读记录存储），
    /// BFS 文件扫描可在任意线程执行。
    nonisolated func resolvedWebStaticContentSummary(
        for record: SteamWorkshopDownloadRecord,
        entryURL: URL,
        rootURL: URL,
        propertyDefinitions: [SteamWorkshopWebPropertyDefinition],
        read: ((URL, Bool) -> WebAuthorFileReader.Observation?)? = nil,
        exists: ((URL) -> Bool)? = nil,
        observeReference: ((String, URL, URL?) -> Void)? = nil
    ) -> ResolvedWebStaticContentSummary {
        var scheduledFiles: Set<URL> = [entryURL]
        var pendingFiles: ArraySlice<URL> = [entryURL]
        var externalDependencyURLs = Set<String>()
        var usesWebMResource = false
        var usesHoverOnlyInteraction = false
        var usesPluginBridge = false
        var usesPersistentBrowserStorage = false
        var usesServiceWorkerRegistration = false
        var usesESModuleDependency = false
        var usesDynamicImport = false
        var usesWASMResource = false
        var usesWASMStreaming = false
        var usesCustomSchemeSensitiveWebGL = false
        var usesIframeCrossFrameAccess = false
        var referencesSchemeColorUserProperty = false
        var hasUncertainUserPropertyUsage = false
        var hasTruncatedStaticAnalysis = false
        let hasFetchAllDirectoryProperty = propertyDefinitions.contains {
            $0.kind == .directory && $0.directoryMode?.lowercased() == "fetchall"
        }
        let hasOnDemandDirectoryProperty = propertyDefinitions.contains {
            $0.kind == .directory && $0.directoryMode?.lowercased() == "ondemand"
        }

        while let fileURL = pendingFiles.popFirst() {
            guard !Task.isCancelled else { break }
            let observation: WebAuthorFileReader.Observation?
            if let read { observation = read(fileURL, !usesServiceWorkerRegistration) }
            else { observation = Self.webStaticAnalysisContent(from: fileURL).map {
                WebAuthorFileReader.Observation(content: $0.content, isTruncated: $0.isTruncated,
                    containsServiceWorker: !usesServiceWorkerRegistration && $0.isTruncated && Self.webFileContainsServiceWorkerRegistration(fileURL))
            } }
            guard let scan = observation else {
                hasUncertainUserPropertyUsage = true
                continue
            }
            let content = scan.content
            let lowered = content.lowercased()
            if scan.isTruncated {
                hasTruncatedStaticAnalysis = true
                hasUncertainUserPropertyUsage = true
            }

            // These flags only accumulate; keep reading and traversing every original dependency.
            if !usesWebMResource, Self.webContentUsesWebMResource(lowered: lowered) {
                usesWebMResource = true
            }
            if !usesHoverOnlyInteraction, fileURL.pathExtension.localizedLowercase == "css",
               Self.webContentUsesHoverOnlyInteraction(lowered: lowered) {
                usesHoverOnlyInteraction = true
            }
            if !usesPluginBridge, Self.webContentUsesPluginBridge(lowered: lowered) {
                usesPluginBridge = true
            }
            if !usesPersistentBrowserStorage, Self.webContentUsesPersistentBrowserStorage(lowered: lowered) {
                usesPersistentBrowserStorage = true
            }
            if !usesServiceWorkerRegistration,
               Self.webContentUsesServiceWorkerRegistration(lowered: lowered)
                || (scan.isTruncated && scan.containsServiceWorker) {
                usesServiceWorkerRegistration = true
            }
            if !usesESModuleDependency, Self.webContentUsesESModuleDependency(lowered: lowered) {
                usesESModuleDependency = true
            }
            if !usesDynamicImport, Self.webContentUsesDynamicImport(lowered: lowered) {
                usesDynamicImport = true
            }
            if !usesWASMResource, Self.webContentUsesWASMResource(lowered: lowered) {
                usesWASMResource = true
            }
            if !usesWASMStreaming, Self.webContentUsesWASMStreaming(lowered: lowered) {
                usesWASMStreaming = true
            }
            if !usesCustomSchemeSensitiveWebGL, Self.webContentUsesCustomSchemeSensitiveWebGL(lowered: lowered) {
                usesCustomSchemeSensitiveWebGL = true
            }
            if !usesIframeCrossFrameAccess, Self.webContentUsesIframeCrossFrameAccess(lowered: lowered) {
                usesIframeCrossFrameAccess = true
            }
            if !referencesSchemeColorUserProperty, Self.webContentReferencesSchemeColorUserProperty(lowered: lowered) {
                referencesSchemeColorUserProperty = true
            }
            if !hasUncertainUserPropertyUsage, Self.webContentHasUncertainUserPropertyUsage(lowered: lowered) {
                hasUncertainUserPropertyUsage = true
            }

            Self.enumerateWebResourceReferences(in: content) { reference in
                switch reference {
                case let .local(path):
                    let resolved = Self.resolveWebResourceURL(path, relativeTo: fileURL, rootURL: rootURL)
                    let dependencyName = path.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? path
                    if Self.shouldScanWebDependencyFile(named: dependencyName) { observeReference?(path, fileURL, resolved) }
                    guard let resolvedURL = resolved else {
                        let normalizedPath = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
                        if Self.shouldScanWebDependencyFile(named: normalizedPath) {
                            hasUncertainUserPropertyUsage = true
                        }
                        return
                    }
                    let ext = resolvedURL.pathExtension.localizedLowercase
                    if ext == "webm" {
                        usesWebMResource = true
                    }
                    if ext == "wasm" {
                        usesWASMResource = true
                    }
                    if ["html", "htm", "css", "js", "json"].contains(ext),
                       Self.shouldScanWebDependencyFile(named: resolvedURL.lastPathComponent) {
                        if exists?(resolvedURL) ?? FileManager.default.fileExists(atPath: resolvedURL.path) {
                            // Keep the per-reference existence receipt above. Only
                            // the actual BFS read is shared by equal resolved URLs.
                            if scheduledFiles.insert(resolvedURL).inserted { pendingFiles.append(resolvedURL) }
                        } else {
                            hasUncertainUserPropertyUsage = true
                        }
                    }
                case let .external(urlString):
                    externalDependencyURLs.insert(urlString)
                }
            }
        }

        var hosts = Set<String>()
        var remoteScriptHosts = Set<String>()
        for candidate in externalDependencyURLs {
            guard let url = URL(string: candidate),
                  let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { continue }
            hosts.insert(host)
            let path = url.path.lowercased()
            if path.hasSuffix(".js") || path.hasSuffix(".mjs") { remoteScriptHosts.insert(host) }
        }
        let localhostHosts = hosts.filter { $0 == "localhost" || $0 == "127.0.0.1" || $0 == "::1" }
        if usesDynamicImport || remoteScriptHosts.isEmpty == false {
            hasUncertainUserPropertyUsage = true
        }

        return ResolvedWebStaticContentSummary(
            usesPluginBridge: usesPluginBridge,
            usesPersistentBrowserStorage: usesPersistentBrowserStorage,
            usesServiceWorkerRegistration: usesServiceWorkerRegistration,
            usesESModuleDependency: usesESModuleDependency,
            usesDynamicImport: usesDynamicImport,
            usesWASMResource: usesWASMResource,
            usesWASMStreaming: usesWASMStreaming,
            usesCustomSchemeSensitiveWebGL: usesCustomSchemeSensitiveWebGL,
            usesIframeCrossFrameAccess: usesIframeCrossFrameAccess,
            usesWebMResource: usesWebMResource,
            usesHoverOnlyInteraction: usesHoverOnlyInteraction,
            referencesSchemeColorUserProperty: referencesSchemeColorUserProperty,
            hasUncertainUserPropertyUsage: hasUncertainUserPropertyUsage,
            hasTruncatedStaticAnalysis: hasTruncatedStaticAnalysis,
            hasFetchAllDirectoryProperty: hasFetchAllDirectoryProperty,
            hasOnDemandDirectoryProperty: hasOnDemandDirectoryProperty,
            externalDependencyHosts: hosts.sorted(),
            localhostDependencyHosts: localhostHosts.sorted(),
            remoteScriptDependencyHosts: remoteScriptHosts.sorted()
        )
    }
}
