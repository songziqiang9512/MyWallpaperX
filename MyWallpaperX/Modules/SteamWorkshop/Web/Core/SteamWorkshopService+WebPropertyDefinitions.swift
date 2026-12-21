import CoreFoundation
import Foundation

extension SteamWorkshopService {
    func webPropertyDefinitions(for record: SteamWorkshopDownloadRecord) -> [SteamWorkshopWebPropertyDefinition] {
        webPropertyProjectRoot(for: record).map { Self.webPropertyDefinitions(projectRoot: $0) } ?? []
    }

    func webPropertyProjectRoot(for record: SteamWorkshopDownloadRecord) -> [String: Any]? {
        guard let source = webPropertyDefinitionSource(for: record) else { return nil }
        return Self.loadWebProjectRootStatic(projectFileURL: source.projectFileURL)
    }

    /// A false result proves the normal refresh check cannot find a condition.
    /// Uncertain or ineligible option rows may over-report, never hide references.
    nonisolated static func webProjectMayHaveDisplayConditions(_ root: [String: Any]?) -> Bool {
        guard let general = root?["general"] as? [String: Any],
              let properties = general["properties"] as? [String: Any] else { return false }
        return properties.values.contains { raw in
            guard let row = raw as? [String: Any] else { return false }
            if row["condition"] is String { return true }
            let options = (row["options"] ?? row["values"]) as? [[String: Any]]
            return options?.contains { $0["condition"] is String } == true
        }
    }

    /// 解析核：project root 由调用方加载后传入，可在任意线程执行。
    nonisolated static func webPropertyDefinitions(projectRoot root: [String: Any], languageKeys: [String] = WorkshopPropertyDisplayResolver.languageVersion) -> [SteamWorkshopWebPropertyDefinition] {
        guard let general = root["general"] as? [String: Any],
              let properties = general["properties"] as? [String: Any] else {
            return []
        }

        let localization = WorkshopPropertyLocalization(flat: Self.webProjectLocalization(from: root, languageKeys: languageKeys))
        // Conditions and ordering keep the author's text; the curated fallback
        // belongs only to visible labels and markup.
        let authoredResolver = WorkshopPropertyDisplayResolver(localization: localization, languageKeys: languageKeys, vocabulary: .empty)
        let displayResolver = WorkshopPropertyDisplayResolver(localization: localization, languageKeys: languageKeys)
        var definitions: [SteamWorkshopWebPropertyDefinition] = []
        for (key, rawValue) in properties {
            guard let propertyObject = rawValue as? [String: Any] else {
                continue
            }
            let rawType = (propertyObject["type"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            let runtimeType = rawType.isEmpty ? SteamWorkshopWebPropertyKind.unknown.rawValue : rawType
            let kind: SteamWorkshopWebPropertyKind
            switch rawType {
            case "slider": kind = .slider
            case "color": kind = .color
            case "bool", "boolean", "checkbox": kind = .toggle
            case "textinput": kind = .text
            case "text", "label": kind = .label
            case "file": kind = .file
            case "directory": kind = .directory
            case "combo", "combobox", "dropdown": kind = .combo
            case "group": kind = .group
            default:
                kind = SteamWorkshopService.inferWebPropertyKind(
                    key: key,
                    rawTitle: propertyObject["text"] as? String,
                    value: propertyObject["value"]
                )
            }

            let value = Self.webPropertyValue(from: propertyObject["value"]) ?? .string("")
            let rawTitle = Self.trimmedNonEmptyString(propertyObject["text"] as? String)
            let allowsFractional = Self.webPropertyBool(from: propertyObject["fraction"]) ?? true

            var definition = SteamWorkshopWebPropertyDefinition(
                    key: key,
                    title: Self.webPropertyTitle(
                        key: key,
                        rawTitle: rawTitle.flatMap { Self.normalizedWebDisplayText(authoredResolver.string($0)) }
                    ),
                    kind: kind,
                    runtimeType: runtimeType,
                    order: propertyObject["order"] as? Int ?? propertyObject["index"] as? Int ?? 0,
                    minimumValue: Self.webPropertyNumber(from: propertyObject["min"]),
                    maximumValue: Self.webPropertyNumber(from: propertyObject["max"]),
                    allowsFractionalValues: allowsFractional,
                    fractionalPrecision: Self.webPropertyPrecision(from: propertyObject["precision"]),
                    displayCondition: Self.trimmedNonEmptyString(propertyObject["condition"] as? String),
                    directoryMode: Self.normalizedWebDirectoryMode(from: propertyObject),
                    fileType: kind == .file
                        ? Self.normalizedWebPropertyFileType(
                            from: propertyObject,
                            key: key,
                            rawTitle: rawTitle
                        )
                        : nil,
                    defaultValue: value,
                    options: Self.webPropertyOptions(
                        from: propertyObject["options"] ?? propertyObject["values"],
                        authoredResolver: authoredResolver, displayResolver: displayResolver
                    ),
                    stepValue: rawType == "slider"
                        ? Self.authoredWebSliderStep(propertyObject["step"], allowsFractional: allowsFractional) : nil
            )
            let displayTitle = propertyObject["text"] as? String
                ?? ((kind == .label || kind == .group) ? "" : definition.title)
            let markup = displayResolver.string(displayTitle)
            definition.displayTitle = WorkshopPropertyDisplayResolver.plainText(markup) ?? ""
            definition.displayTitleMarkup = markup
            definitions.append(definition)
        }

        return definitions.sorted {
            if $0.order == $1.order {
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            return $0.order < $1.order
        }
    }

    private nonisolated static func authoredWebSliderStep(_ raw: Any?, allowsFractional: Bool) -> Double? {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard let step = webPropertyNumber(from: raw), step.isFinite, step > 0,
              allowsFractional || step.rounded() == step else { return nil }
        return step
    }

    nonisolated func webShellResourcePathLikePresetValues(
        for record: SteamWorkshopDownloadRecord,
        presets: @autoclosure () -> [String: SteamWorkshopWebPropertyValue]? = nil
    ) -> [String: SteamWorkshopWebPropertyValue] {
        guard record.isDependencyBackedWeb else { return [:] }
        return Self.webResourcePathLikePresetValues(presets() ?? Self.webPresetValues(for: record))
    }

    nonisolated static func webResourcePathLikePresetValues(
        _ presets: [String: SteamWorkshopWebPropertyValue]
    ) -> [String: SteamWorkshopWebPropertyValue] {
        presets.filter {
            guard let path = $0.value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty else { return false }
            return Self.fallbackResourceSemantic(forKey: $0.key, rawPath: path) != nil
        }
    }

    nonisolated func webShellResourcePathLikeKeys(for record: SteamWorkshopDownloadRecord) -> Set<String> {
        WebAuthorBindingContext.normalizedPathlikeKeys(webShellResourcePathLikePresetValues(for: record))
    }

    nonisolated static func trimmedNonEmptyString(_ rawValue: String?) -> String? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
