import AppKit
import Combine
import Foundation

extension SteamWorkshopService {
    func shouldRenderWebPropertyControl(
        _ definition: SteamWorkshopWebPropertyDefinition,
        staticContentSummary: ResolvedWebStaticContentSummary? = nil
    ) -> Bool {
        if shouldSuppressNoisyWebPropertyControl(definition) {
            return false
        }

        if definition.key.caseInsensitiveCompare("schemecolor") == .orderedSame,
           definition.order <= 1,
           let staticContentSummary,
           staticContentSummary.referencesSchemeColorUserProperty == false,
           staticContentSummary.hasUncertainUserPropertyUsage == false {
            return false
        }

        switch definition.kind {
        case .label:
            return isMeaningfulWebPropertyStaticText(definition.title)
                || WorkshopPropertyTextContent(markup: definition.displayTitleMarkup ?? definition.title).segments.contains(.separator)
        case .group:
            return isMeaningfulWebPropertyGroupTitle(definition.title)
                || WorkshopPropertyTextContent(markup: definition.displayTitleMarkup ?? definition.title).segments.contains(.separator)
        case .unknown:
            return false
        case .slider, .color, .toggle, .text, .combo, .file, .directory:
            return true
        }
    }

    func previewWebPropertyValue(_ value: SteamWorkshopWebPropertyValue, for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) {
        let requests = webPropertyPlaybackRequests(for: record)
        guard !requests.isEmpty else { return }
        lazy var definitions = webPropertyDefinitions(for: record)
        lazy var presets = Self.webPresetValues(for: record)
        lazy var keys = WebAuthorBindingContext.normalizedPathlikeKeys(webShellResourcePathLikePresetValues(for: record, presets: presets))
        let resourcesChanged = webPropertyChangesResources(definition, pathlikeKeys: keys)
        let payload = webPropertyDeltaJSON(value, definition: definition, record: record,
            visibleOptions: visibleWebPropertyOptions(for: definition, record: record, definitions: definitions, presets: presets),
            pathlikeKeys: keys)
        var grantValues: [String: SteamWorkshopWebPropertyValue]?
        if resourcesChanged {
            var values = effectiveWebPropertyValues(for: record, definitions: definitions, presets: presets)
            values[definition.key] = value
            grantValues = values
        }
        deliverWebPropertyPayload(payload, record: record, requests: requests,
            resourceDefinitions: resourcesChanged ? definitions : nil, valuesOverride: grantValues, presets: presets)
    }

    func updateWebPropertyValue(_ value: SteamWorkshopWebPropertyValue, for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) {
        let authoredPresets = Self.webPresetValues(for: record)
        let baselineValue = authoredPresets[definition.key] ?? definition.defaultValue
        var overrides = webPropertyOverrides(for: record)
        let matchesBaseline: Bool
        if definition.kind == .text, !record.isDependencyBackedWeb,
           case let .string(text) = value, case let .string(baseline) = baselineValue {
            // The page receives the authored string, not Swift's canonical equivalence.
            matchesBaseline = text.utf8.elementsEqual(baseline.utf8)
        } else {
            matchesBaseline = value == baselineValue
        }
        if matchesBaseline {
            overrides.removeValue(forKey: definition.key)
        } else {
            overrides[definition.key] = value
        }
        objectWillChange.send()
        saveWebPropertyOverrides(overrides, for: record)
        updateWebPropertyBookmark(for: definition, value: value, record: record)

        let requests = webPropertyPlaybackRequests(for: record)
        guard !requests.isEmpty else { return }
        // Use the post-persistence author read, not the display's old row snapshot.
        let projectRoot = webPropertyProjectRoot(for: record)
        lazy var definitions = projectRoot.map { Self.webPropertyDefinitions(projectRoot: $0) } ?? []
        lazy var keys = WebAuthorBindingContext.normalizedPathlikeKeys(
            webShellResourcePathLikePresetValues(for: record, presets: authoredPresets))
        let refreshesFullPayload = shouldRefreshFullWebPropertyPayload(afterUpdating: definition.key, projectRoot: projectRoot)
        let payload: String?
        if refreshesFullPayload {
            payload = effectiveWebPropertiesJSONString(for: record, definitions: definitions, presets: authoredPresets)
        } else {
            // Re-read persistence: encoding failures must not publish an uncommitted value.
            let committedValue = webPropertyOverrides(for: record)[definition.key] ?? baselineValue
            payload = webPropertyDeltaJSON(committedValue, definition: definition, record: record,
                visibleOptions: visibleWebPropertyOptions(for: definition, record: record, definitions: definitions, presets: authoredPresets),
                pathlikeKeys: keys)
        }
        deliverWebPropertyPayload(payload, record: record, requests: requests,
            resourceDefinitions: webPropertyChangesResources(definition, pathlikeKeys: keys) ? definitions : nil,
            includesFullPayload: refreshesFullPayload, presets: authoredPresets)
    }

    private func webPropertyPlaybackRequests(for record: SteamWorkshopDownloadRecord) -> [WallpaperEngine.WebWallpaperLaunchRequest] {
        WallpaperEngine.shared.webPropertyRequests(recordID: record.id, entryURL: record.entryHTMLURL)
    }

    private func webPropertyDeltaJSON(_ value: SteamWorkshopWebPropertyValue,
                                      definition: SteamWorkshopWebPropertyDefinition,
                                      record: SteamWorkshopDownloadRecord,
                                      visibleOptions: @autoclosure () -> [SteamWorkshopWebPropertyOption],
                                      pathlikeKeys: @autoclosure () -> Set<String>) -> String? {
        let delta = resolvedWebRuntimeProperty(forKey: definition.key, definition: definition,
            rawValue: value, record: record, knownPathlikeKeys: pathlikeKeys())
        return resolvedWebRuntimePropertyPayloadJSON(for: definition, runtimeValue: delta.value,
            binding: delta.binding, visibleOptions: visibleOptions())
    }

    private func deliverWebPropertyPayload(_ payload: String?, record: SteamWorkshopDownloadRecord,
                                           requests: [WallpaperEngine.WebWallpaperLaunchRequest],
                                           resourceDefinitions: [SteamWorkshopWebPropertyDefinition]?,
                                           valuesOverride: [String: SteamWorkshopWebPropertyValue]? = nil,
                                           includesFullPayload: Bool = false,
                                           presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil) {
        let managedResources = resourceDefinitions != nil || includesFullPayload ? managedWebResourceIdentities(for: record) : nil
        for request in requests {
            if let managedResources,
               !SteamWorkshopLibraryVersionLeaseRegistry.coversResourceEdit(managedResources,
                   lifetime: request.resourceLifetime) { continue }
            let grants = resourceDefinitions.map { definitions in
                resolvedWebResourceGrants(for: record, definitions: definitions,
                    valuesOverride: valuesOverride, effectiveRootURL: request.rootURL, presets: presets())
            }
            WallpaperEngine.shared.updateWebWallpaperProperties(payload, request: request, resourceGrants: grants)
        }
    }

    private func managedWebResourceIdentities(for record: SteamWorkshopDownloadRecord) -> Set<String> {
        let libraryRoot = steamDownloadLibraryRootURL
        var roots = Set(webResourceCandidateRoots(for: record).map(\.1))
        if let definitionsFolder = webPropertyDefinitionSource(for: record)?.folderURL {
            roots.insert(definitionsFolder)
        }
        return Set(roots.compactMap {
            SteamWorkshopLibraryTransaction.storageIdentity(containing: $0, libraryRoot: libraryRoot)
        })
    }

    private func webPropertyChangesResources(_ definition: SteamWorkshopWebPropertyDefinition,
                                            pathlikeKeys: @autoclosure () -> Set<String>) -> Bool {
        definition.kind == .file || definition.kind == .directory
            || pathlikeKeys().contains(definition.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    func currentWebPropertyValue(for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) -> SteamWorkshopWebPropertyValue {
        webPropertyOverrides(for: record)[definition.key] ?? Self.webPresetValues(for: record)[definition.key] ?? definition.defaultValue
    }

    func isActiveWebRecord(_ record: SteamWorkshopDownloadRecord) -> Bool {
        guard record.contentType == .web,
              WallpaperEngine.shared.currentPlaybackContentKind == .web else {
            return false
        }

        if let currentRecordID = WallpaperEngine.shared.currentWebRecordID {
            return currentRecordID == record.id
        }

        guard let entryURL = record.webEntryURL,
              let currentPath = WallpaperEngine.shared.currentContentPath else {
            return false
        }

        return currentPath == entryURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static let webPropertyAudioDisabledPrefix = "SteamWorkshop.webPropertyAudioDisabled."

    func webPropertyListensToAudio(for recordID: String) -> Bool {
        !defaults.bool(forKey: Self.webPropertyAudioDisabledPrefix + recordID)
    }

    func setWebPropertyAudioListening(_ enabled: Bool, for recordID: String) {
        guard enabled != webPropertyListensToAudio(for: recordID) else { return }
        let key = Self.webPropertyAudioDisabledPrefix + recordID
        if enabled { defaults.removeObject(forKey: key) }
        else { defaults.set(true, forKey: key) }
        WallpaperEngine.shared.updateWebAudioListening(enabled, recordID: recordID)
    }

    func resetWebPropertyValues(for record: SteamWorkshopDownloadRecord) {
        objectWillChange.send()
        saveWebPropertyOverrides([:], for: record)
        clearWebPropertyBookmarks(for: record)
        setWebPropertyAudioListening(true, for: record.id)
        let requests = webPropertyPlaybackRequests(for: record)
        guard !requests.isEmpty else { return }
        let definitions = webPropertyDefinitions(for: record)
        let presets = Self.webPresetValues(for: record)
        deliverWebPropertyPayload(effectiveWebPropertiesJSONString(for: record, definitions: definitions, presets: presets),
            record: record, requests: requests, resourceDefinitions: definitions, presets: presets)
    }

    func visibleWebPropertyOptions(
        for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord,
        definitions: @autoclosure () -> [SteamWorkshopWebPropertyDefinition]? = nil,
        presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil
    ) -> [SteamWorkshopWebPropertyOption] {
        lazy var resolvedDefinitions = definitions() ?? webPropertyDefinitions(for: record)
        lazy var inputs = WebDisplayConditionInputs(
            values: effectiveWebPropertyValues(for: record, definitions: resolvedDefinitions, presets: presets()),
            definitions: resolvedDefinitions)
        return visibleWebPropertyOptions(for: definition, inputs: inputs)
    }

    nonisolated func visibleWebPropertyOptions(
        for definition: SteamWorkshopWebPropertyDefinition,
        inputs: @autoclosure () -> WebDisplayConditionInputs
    ) -> [SteamWorkshopWebPropertyOption] {
        definition.options.filter { option in
            guard let condition = option.displayCondition else { return true }
            return Self.evaluateWebDisplayCondition(condition, inputs: inputs())
        }
    }

    nonisolated func shouldDisplayWebProperty(
        _ definition: SteamWorkshopWebPropertyDefinition,
        inputs: @autoclosure () -> WebDisplayConditionInputs
    ) -> Bool {
        guard let condition = definition.displayCondition else { return true }
        return Self.evaluateWebPanelDisplayCondition(condition, inputs: inputs())
    }
}
