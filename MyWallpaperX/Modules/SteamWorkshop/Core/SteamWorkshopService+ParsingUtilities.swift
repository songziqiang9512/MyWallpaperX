import Foundation

extension SteamWorkshopService {
    nonisolated static func formatSteamTimestamp(_ timestamp: Int64?) -> String? {
        guard let timestamp, timestamp > 0 else { return nil }
        return DateFormatter.localizedString(
            from: Date(timeIntervalSince1970: TimeInterval(timestamp)),
            dateStyle: .medium,
            timeStyle: .none
        )
    }

    nonisolated static func formatCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    nonisolated static func appendDetailField(
        _ label: String,
        value: String?,
        to fields: inout [SteamWorkshopDetailField]
    ) {
        guard let value, !value.isEmpty else { return }
        fields.append(SteamWorkshopDetailField(label: label, value: value))
    }


    nonisolated static func buildOfficialDetailFields(
        fileSizeText: String?,
        resolutionText: String?,
        postedText: String?,
        updatedText: String?,
        subscriptionsText: String?,
        favoritesText: String?,
        lifetimeSubscriptionsText: String?,
        lifetimeFavoritesText: String?,
        visibilityText: String?,
        moderationText: String?,
        tags: [String]
    ) -> [SteamWorkshopDetailField] {
        var fields: [SteamWorkshopDetailField] = []

        Self.appendDetailField("File Size", value: fileSizeText, to: &fields)
        Self.appendDetailField("Resolution", value: resolutionText, to: &fields)
        Self.appendDetailField("Posted", value: postedText, to: &fields)
        Self.appendDetailField("Updated", value: updatedText, to: &fields)
        Self.appendDetailField("Subscriptions", value: subscriptionsText, to: &fields)
        Self.appendDetailField("Favorited", value: favoritesText, to: &fields)
        Self.appendDetailField("Lifetime Subscriptions", value: lifetimeSubscriptionsText, to: &fields)
        Self.appendDetailField("Lifetime Favorited", value: lifetimeFavoritesText, to: &fields)
        Self.appendDetailField("Visibility", value: visibilityText, to: &fields)
        Self.appendDetailField("Moderation", value: moderationText, to: &fields)
        if !tags.isEmpty {
            Self.appendDetailField("Tags", value: tags.joined(separator: " · "), to: &fields)
        }
        return fields
    }

    nonisolated static func visibilityText(for visibility: Int?) -> String? {
        guard let visibility else { return nil }
        switch visibility {
        case 0: return String(localized: "Public")
        case 1: return String(localized: "Friends Only")
        case 2: return String(localized: "Private")
        case 3: return String(localized: "Unlisted")
        default: return String(localized: "Visibility \(visibility)")
        }
    }

    nonisolated static func moderationText(banned: Int?, banReason: String?) -> String? {
        guard let banned else { return nil }
        if banned == 0 {
            return String(localized: "Normal")
        }
        let reason = normalizeText(banReason ?? "")
        return reason.isEmpty ? String(localized: "Banned") : String(localized: "Banned · \(reason)")
    }

    nonisolated static func preferredTag(in tags: [String], matching candidates: [String]) -> String? {
        tags.first { tag in
            candidates.contains { candidate in
                tag.compare(candidate, options: .caseInsensitive) == .orderedSame
            }
        }
    }

    private nonisolated static let resolutionTagExpression = try! NSRegularExpression(
        pattern: #"\d{3,5}\s*[x×]\s*\d{3,5}"#, options: [.caseInsensitive]
    )

    nonisolated static func isResolutionTag(_ tag: String) -> Bool {
        let length = tag.utf16.count
        guard length >= 7 else { return false } // At least three digits per side and one separator.
        // Reject only digit-free ASCII labels. ICU still decides all non-ASCII cases.
        guard tag.utf8.contains(where: { $0 >= 0x80 || (48...57).contains($0) }) else { return false }
        return resolutionTagExpression.firstMatch(in: tag, range: NSRange(location: 0, length: length)) != nil
    }

    nonisolated static func isSystemWorkshopTag(_ tag: String) -> Bool {
        if preferredTag(in: [tag], matching: SteamWorkshopBrowserContentMode.allCases.map(\.requiredTagValue)) != nil {
            return true
        }
        if preferredTag(in: [tag], matching: SteamWorkshopAgeRatingFilter.ratingTagValues) != nil {
            return true
        }
        if preferredTag(in: [tag], matching: SteamWorkshopCategoryFilter.allCases.dropFirst().map(\.rawValue)) != nil {
            return true
        }
        return isResolutionTag(tag)
    }

    nonisolated static func normalizeText(_ text: String) -> String {
        let noBreaks = text
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
        let withoutTags = noBreaks.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: " ",
            options: .regularExpression
        )
        let decoded = htmlDecode(withoutTags)
        let compacted = decoded.replacingOccurrences(
            of: #"[ \t\r\f\v]+"#,
            with: " ",
            options: .regularExpression
        )
        return compacted.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func htmlDecode(_ text: String) -> String {
        var decoded = text
        let entities: [String: String] = [
            "&amp;": "&",
            "&quot;": "\"",
            "&#34;": "\"",
            "&apos;": "'",
            "&#39;": "'",
            "&lt;": "<",
            "&gt;": ">",
            "&nbsp;": " ",
            "&#x27;": "'",
            "&#x2F;": "/"
        ]
        for (entity, replacement) in entities {
            decoded = decoded.replacingOccurrences(of: entity, with: replacement)
        }
        return decoded
    }

    nonisolated static func fileSizeText(forBytes bytes: Int64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return String(format: "%.1fGB", mb / 1024)
        }
        if mb >= 100 {
            return String(format: "%.0fMB", mb)
        }
        if mb >= 10 {
            return String(format: "%.1fMB", mb)
        }
        return String(format: "%.2fMB", mb)
    }
}
