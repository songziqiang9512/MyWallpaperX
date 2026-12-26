import Foundation

extension SteamWorkshopService {
    func resolvedWebProjectDescriptor(for record: SteamWorkshopDownloadRecord) -> ResolvedWebProjectDescriptor? {
        guard record.contentType == .web else {
            return nil
        }

        let inputs = webRuntimeCacheManifestInputs(for: record)
        guard let read = readWebAuthorProduct(for: record, inputs: inputs,
            memo: webProjectDescriptorCache[record.id], recheckCancellationAfterParse: false) else { return nil }
        if read.origin != .memo, read.author.isReusable {
            webProjectDescriptorCache[record.id] = read.author
            if read.origin == .parsed {
                let publication = SteamWorkshopWebRuntimeCachePublication.shared.begin(key: inputs.analysisFileURL.path)
                Self.saveWebAnalysisCache(read.author, inputs: inputs, publication: publication)
            }
        }
        return read.author.product
    }

    /// The real parser consumes captured bytes/names/signals only. No author
    /// URL may be reopened here or before projecting current playback state.
    nonisolated func parseWebProjectDescriptorCore(record: SteamWorkshopDownloadRecord,
        captured: WebCapturedAuthorInput) -> ResolvedWebProjectDescriptor? {
        guard !Task.isCancelled, let entry = captured.inputs.entryURL, let root = captured.inputs.rootURL else { return nil }
        let sourceRoot = Self.loadWebProjectRootStatic(data: captured.sourceProjectData)
        let ownRoot = captured.sourceProjectData == captured.ownProjectData ? sourceRoot : Self.loadWebProjectRootStatic(data: captured.ownProjectData)
        let definitions = sourceRoot.map { Self.webPropertyDefinitions(projectRoot: $0, languageKeys: captured.inputs.authorLanguageKeys) } ?? []
        let presets = Self.webPresetValues(projectRoot: ownRoot)
        var baseline = Dictionary(uniqueKeysWithValues: definitions.map { ($0.key, $0.defaultValue) })
        baseline.merge(presets) { _, preset in preset }
        let summary = captured.summary.withDirectoryModes(definitions: definitions)
        return ResolvedWebProjectDescriptor(resolvedEntryURL: entry, effectiveRootURL: root,
            propertyDefinitions: definitions, defaultValueMap: baseline, staticContentSummary: summary,
            runtimeRiskFlags: Self.webOriginRiskFlags(from: summary), bindingContext: .make(record: record, presets: presets, roots: captured.candidateRoots))
    }

    /// Compatibility surface for callers that need only the playback payload.
    func resolvedWebPlaybackContext(for record: SteamWorkshopDownloadRecord) async -> ResolvedWebPlaybackContext? {
        await prepareWebPlaybackContext(for: record)?.context
    }

    /// Runtime profile selection consumes this same descriptor rather than
    /// reconstructing a property-panel model after preparation has finished.
    /// Optional analysis-cache writing never delays this playback projection.
    func prepareWebPlaybackContext(for record: SteamWorkshopDownloadRecord) async -> ResolvedWebPlaybackPreparation? {
        guard let admission = admitWebAuthorPreparation(for: record) else { return nil }
        defer { withExtendedLifetime(admission) {} }
        guard let descriptor = await resolvedWebAuthorProduct(for: record, admission: admission) else { return nil }
        let bindingContext = descriptor.bindingContext
        // No suspension after the current overrides and bookmark grants are
        // projected. The analysis cache carries no playback payload authority.
        let currentValues = effectiveWebPropertyValues(for: record, descriptor: descriptor)
        let currentPayload = effectiveWebPropertiesJSONString(for: record,
            definitions: descriptor.propertyDefinitions, valuesOverride: currentValues, bindingContext: bindingContext)
        let resourceGrants = resolvedWebResourceGrants(for: record,
            definitions: descriptor.propertyDefinitions, valuesOverride: currentValues,
            effectiveRootURL: descriptor.effectiveRootURL, bindingContext: bindingContext)
        let context = ResolvedWebPlaybackContext(
            recordID: record.id,
            effectiveEntryURL: descriptor.resolvedEntryURL,
            effectiveRootURL: descriptor.effectiveRootURL,
            propertyPayloadJSON: currentPayload,
            language: admission.inputs.language,
            resourceGrants: resourceGrants,
            allowedNetworkHosts: Set(descriptor.staticContentSummary.externalDependencyHosts
                .compactMap(DedicatedWebWallpaperHostPlaceholderAdapter.normalizedNetworkBridgeHost))
        )
        return ResolvedWebPlaybackPreparation(context: context, descriptor: descriptor, resourceLifetime: admission.lifetime)
    }
}
