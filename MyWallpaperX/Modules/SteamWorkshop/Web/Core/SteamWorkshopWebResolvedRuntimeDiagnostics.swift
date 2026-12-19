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

    /// BFS 消费本次作者文件观察与依赖回执，不回读记录或项目属性。
    /// 目录模式在后续项目解析取得 typed definitions 后投影。
    nonisolated func resolvedWebStaticContentSummary(
        entryURL: URL,
        rootURL: URL,
        read: (URL, Bool) -> WebAuthorFileReader.Observation?,
        exists: @escaping (URL) -> Bool,
        observeReference: @escaping (String, URL, URL?) -> Void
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
        while let fileURL = pendingFiles.popFirst() {
            guard !Task.isCancelled else { break }
            guard let scan = read(fileURL, !usesServiceWorkerRegistration) else {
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
                    if Self.shouldScanWebDependencyFile(named: dependencyName) { observeReference(path, fileURL, resolved) }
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
                        if exists(resolvedURL) {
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
            hasFetchAllDirectoryProperty: false,
            hasOnDemandDirectoryProperty: false,
            externalDependencyHosts: hosts.sorted(),
            localhostDependencyHosts: localhostHosts.sorted(),
            remoteScriptDependencyHosts: remoteScriptHosts.sorted()
        )
    }
}
