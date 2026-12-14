import Foundation

/// Classify only official metadata tags, never titles or author project tags.
nonisolated enum SteamWorkshopContentRatingSupport {
    static func hasAdultContent(tags: [String], isMarkedAdult: Bool = false) -> Bool {
        contentRating(tags: tags, isMarkedAdult: isMarkedAdult) == .adult
    }

    static func contentRating(tags: [String], isMarkedAdult: Bool = false) -> WallpaperContentRating {
        if isMarkedAdult { return .adult }
        var rating = WallpaperContentRating.unknown
        for tag in tags {
            let label: String
            // Printable, non-space ASCII endpoints cannot be trimmed. Keep Foundation
            // for any other boundary, including Unicode whitespace and newlines.
            if let first = tag.utf8.first, let last = tag.utf8.last,
               (0x21...0x7E).contains(first), (0x21...0x7E).contains(last) {
                label = tag
            } else {
                label = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            switch label.lowercased() {
            case "mature", "nudity": return .adult
            case "questionable": rating = .sensitive
            case "everyone": if rating == .unknown { rating = .safe }
            default: break
            }
        }
        return rating
    }
}

extension SteamWorkshopAgeRatingFilter {
    func allows(tags: [String]) -> Bool {
        guard self != .all else { return true }
        guard !isEmpty else { return false }
        guard let rating = Self.selectableRatings.first(where: { candidate in
            tags.contains { $0.caseInsensitiveCompare(candidate.tagValue) == .orderedSame }
        }) else {
            return false
        }
        return contains(rating)
    }

    var activeDisplayName: String? {
        guard self != .all else { return nil }
        guard !isEmpty else { return String(localized: "Don’t Show Any Age Ratings") }
        return Self.selectableRatings
            .filter(contains)
            .map(\.displayName)
            .joined(separator: "、")
    }
}
