import Foundation

extension SteamWorkshopService {
    func shouldRefreshFullWebPropertyPayload(
        afterUpdating key: String,
        projectRoot: [String: Any]?
    ) -> Bool {
        guard let general = projectRoot?["general"] as? [String: Any],
              let properties = general["properties"] as? [String: Any] else { return false }
        lazy var reference = WebDisplayConditionRefreshKey(key)
        for raw in properties.values {
            guard let row = raw as? [String: Any] else { continue }
            if let condition = Self.trimmedNonEmptyString(row["condition"] as? String),
               reference?.occurs(in: condition) == true { return true }
            guard let options = Self.webObjectOptionRows(row["options"] ?? row["values"]) else { continue }
            for option in options where option["condition"] is String {
                if let condition = Self.webObjectOptionInputs(option)?.condition,
                   reference?.occurs(in: condition) == true { return true }
            }
        }
        return false
    }

    func isMeaningfulWebPropertyStaticText(_ rawTitle: String) -> Bool {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return false }
        if trimmed.contains("ugcDanger") || trimmed.contains("___") {
            return false
        }
        return trimmed.contains("<") == false || trimmed.contains("<b>") || trimmed.contains("<span")
    }

    func shouldSuppressNoisyWebPropertyControl(_ definition: SteamWorkshopWebPropertyDefinition) -> Bool {
        let normalizedKey = definition.key
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard normalizedKey.isEmpty == false else { return false }

        switch normalizedKey {
        case "fps", "userid", "ugcid", "contentrating", "contentwarning", "previewmode", "supportsaudioprocessing", "internal":
            return true
        default:
            break
        }

        // 抑制只看内部 key：title 是作者展示文本或本地化译文，用它做片段匹配会误杀
        // 合法用户属性（例如 key 为 showhud、标题写成 "Show HUD & Diagnostics" 的开关），
        // 而属性值本来就会全量注入 payload，隐藏只会让用户看不到、改不了。
        let suppressedKeyFragments = [
            "ugc",
            "contentwarning",
            "contentrating",
            "previewmode",
            "debug",
            "diagnostic"
        ]

        return suppressedKeyFragments.contains { fragment in
            normalizedKey.contains(fragment)
        }
    }

    func isMeaningfulWebPropertyGroupTitle(_ rawTitle: String) -> Bool {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return false }
        return trimmed.contains("<") == false
    }
}
