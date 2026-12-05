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
        var resourceDefinitions: [SteamWorkshopWebPropertyDefinition]?
        var previewValues: [String: SteamWorkshopWebPropertyValue]?
        if webPropertyChangesResources(definition, record: record) {
            let definitions = webPropertyDefinitions(for: record)
            var values = effectiveWebPropertyValues(for: record, definitions: definitions)
            values[definition.key] = value
            resourceDefinitions = definitions
            previewValues = values
        }
        deliverWebPropertyPayload(webPropertyDeltaJSON(value, definition: definition, record: record),
            record: record, requests: requests, resourceDefinitions: resourceDefinitions,
            valuesOverride: previewValues)
    }

    func updateWebPropertyValue(_ value: SteamWorkshopWebPropertyValue, for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) {
        let baselineValue = webPropertyBaselineValues(for: record, definitions: [definition])[definition.key] ?? definition.defaultValue
        var overrides = webPropertyOverrides(for: record)
        if value == baselineValue {
            overrides.removeValue(forKey: definition.key)
        } else {
            overrides[definition.key] = value
        }
        objectWillChange.send()
        saveWebPropertyOverrides(overrides, for: record)
        updateWebPropertyBookmark(for: definition, value: value, record: record)

        let requests = webPropertyPlaybackRequests(for: record)
        guard !requests.isEmpty else { return }
        let definitions = webPropertyDefinitions(for: record)
        let payload: String?
        let refreshesFullPayload = shouldRefreshFullWebPropertyPayload(afterUpdating: definition.key, definitions: definitions)
        if refreshesFullPayload {
            payload = effectiveWebPropertiesJSONString(for: record, definitions: definitions)
        } else {
            payload = webPropertyDeltaJSON(currentWebPropertyValue(for: definition, record: record),
                definition: definition, record: record)
        }
        deliverWebPropertyPayload(payload, record: record, requests: requests,
            resourceDefinitions: webPropertyChangesResources(definition, record: record) ? definitions : nil,
            includesFullPayload: refreshesFullPayload)
    }

    private func webPropertyPlaybackRequests(for record: SteamWorkshopDownloadRecord) -> [WallpaperEngine.WebWallpaperLaunchRequest] {
        WallpaperEngine.shared.webPropertyRequests(recordID: record.id, entryURL: record.entryHTMLURL)
    }

    private func webPropertyDeltaJSON(_ value: SteamWorkshopWebPropertyValue,
                                      definition: SteamWorkshopWebPropertyDefinition,
                                      record: SteamWorkshopDownloadRecord) -> String? {
        let delta = resolvedWebRuntimeProperty(forKey: definition.key, definition: definition,
            rawValue: value, record: record)
        return resolvedWebRuntimePropertyPayloadJSON(for: definition, runtimeValue: delta.value,
            binding: delta.binding, visibleOptions: visibleWebPropertyOptions(for: definition, record: record))
    }

    private func deliverWebPropertyPayload(_ payload: String?, record: SteamWorkshopDownloadRecord,
                                           requests: [WallpaperEngine.WebWallpaperLaunchRequest],
                                           resourceDefinitions: [SteamWorkshopWebPropertyDefinition]?,
                                           valuesOverride: [String: SteamWorkshopWebPropertyValue]? = nil,
                                           includesFullPayload: Bool = false) {
        let managedResources = resourceDefinitions != nil || includesFullPayload ? managedWebResourceIdentities(for: record) : nil
        for request in requests {
            if let managedResources,
               !SteamWorkshopLibraryVersionLeaseRegistry.coversResourceEdit(managedResources,
                   lifetime: request.resourceLifetime) { continue }
            let grants = resourceDefinitions.map { definitions in
                resolvedWebResourceGrants(for: record, definitions: definitions,
                    valuesOverride: valuesOverride, effectiveRootURL: request.rootURL)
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
                                            record: SteamWorkshopDownloadRecord) -> Bool {
        definition.kind == .file || definition.kind == .directory
            || webShellResourcePathLikeKeys(for: record).contains(definition.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    func currentWebPropertyValue(for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) -> SteamWorkshopWebPropertyValue {
        effectiveWebPropertyValues(for: record, definitions: [definition])[definition.key] ?? definition.defaultValue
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
        deliverWebPropertyPayload(effectiveWebPropertiesJSONString(for: record, definitions: definitions),
            record: record, requests: requests, resourceDefinitions: definitions)
    }

    func visibleWebPropertyOptions(for definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) -> [SteamWorkshopWebPropertyOption] {
        if definition.options.isEmpty { return [] }
        let definitions = webPropertyDefinitions(for: record)
        let values = effectiveWebPropertyValues(for: record, definitions: definitions)
        return visibleWebPropertyOptions(
            for: definition,
            values: values,
            definitions: definitions
        )
    }

    nonisolated func visibleWebPropertyOptions(
        for definition: SteamWorkshopWebPropertyDefinition,
        values: [String: SteamWorkshopWebPropertyValue],
        definitions: [SteamWorkshopWebPropertyDefinition]
    ) -> [SteamWorkshopWebPropertyOption] {
        definition.options.filter { option in
            guard let condition = option.displayCondition else { return true }
            return Self.evaluateWebDisplayCondition(
                condition,
                values: values,
                definitions: definitions
            )
        }
    }

    func shouldDisplayWebProperty(_ definition: SteamWorkshopWebPropertyDefinition, record: SteamWorkshopDownloadRecord) -> Bool {
        guard let condition = definition.displayCondition else { return true }
        let definitions = webPropertyDefinitions(for: record)
        let values = effectiveWebPropertyValues(for: record, definitions: definitions)
        return Self.evaluateWebDisplayCondition(
            condition,
            values: values,
            definitions: definitions
        )
    }

    nonisolated func shouldDisplayWebProperty(
        _ definition: SteamWorkshopWebPropertyDefinition,
        values: [String: SteamWorkshopWebPropertyValue],
        definitions: [SteamWorkshopWebPropertyDefinition]
    ) -> Bool {
        guard let condition = definition.displayCondition else { return true }
        return Self.evaluateWebDisplayCondition(
            condition,
            values: values,
            definitions: definitions
        )
    }
}
