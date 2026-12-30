import Foundation

// All current filter labels fit in 16 bytes. Limit the shortcut to short
// printable ASCII: folding only A...Z preserves byte count in that domain.
nonisolated func steamWorkshopTagMatches(_ lhs: String, _ rhs: String) -> Bool {
    if lhs.utf8.count <= 16, rhs.utf8.count <= 16,
       lhs.utf8.allSatisfy({ (0x20...0x7E).contains($0) }),
       rhs.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) {
        return lhs.utf8.count == rhs.utf8.count && lhs.lowercased() == rhs.lowercased()
    }
    return lhs.caseInsensitiveCompare(rhs) == .orderedSame
}

nonisolated struct SteamWorkshopBrowserContentMode: OptionSet, CaseIterable, Identifiable, Hashable {
    let rawValue: Int
    nonisolated init(rawValue: Int) { self.rawValue = rawValue }
    nonisolated static let video = Self(rawValue: 1)
    nonisolated static let web = Self(rawValue: 2)
    nonisolated static let scene = Self(rawValue: 4)
    nonisolated static let all: Self = [.video, .web, .scene]
    nonisolated static let allCases: [Self] = [.all, .video, .web, .scene]

    nonisolated var id: Int { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .all: return String(localized: "All Wallpapers")
        case .video: return String(localized: "Video Wallpaper")
        case .web: return String(localized: "Web Wallpaper")
        case .scene: return String(localized: "Scene Wallpaper")
        default: return Self.allCases.dropFirst().filter { contains($0) }.map(\.displayName).joined(separator: "、")
        }
    }

    nonisolated var shortDisplayName: String {
        switch self {
        case .all: return String(localized: "All")
        case .video: return String(localized: "Videos")
        case .web: return "WEB"
        case .scene: return String(localized: "Scene")
        default: return displayName
        }
    }

    nonisolated var requiredTagValue: String {
        switch self {
        case .all: return ""
        case .video: return "Video"
        case .web: return "Web"
        case .scene: return "Scene"
        default: return ""
        }
    }

    nonisolated var isAll: Bool { self == .all }

    /// Stable order keeps query keys independent of the order of checkbox clicks.
    nonisolated var queryTags: [String] {
        isAll ? [] : Self.allCases.dropFirst().filter { contains($0) }.map(\.requiredTagValue)
    }

    nonisolated func allows(tags: [String]) -> Bool {
        isAll || queryTags.contains { selected in
            tags.contains { steamWorkshopTagMatches($0, selected) }
        }
    }

    nonisolated mutating func toggle(_ option: Self) {
        if option == .all { self = .all; return }
        if isAll { self = option; return }
        formSymmetricDifference(option)
        if isEmpty { self = .all }
    }


}

enum SteamWorkshopSource: String, CaseIterable, Identifiable {
    case featured
    case recent
    case mostSubscribed
    case updated
    case mySubscriptions
    case myFavorites

    nonisolated static let publicSources: [Self] = [.featured, .recent, .mostSubscribed, .updated]
    nonisolated static let personalSources: [Self] = [.mySubscriptions, .myFavorites]

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .featured: return String(localized: "Most Popular")
        case .recent: return String(localized: "Latest Published")
        case .mostSubscribed: return String(localized: "Most Subscribed")
        case .updated: return String(localized: "Last Updated")
        case .mySubscriptions: return String(localized: "My Subscriptions")
        case .myFavorites: return String(localized: "My Favorites")
        }
    }

    nonisolated var toolbarDisplayName: String {
        switch self {
        case .mySubscriptions: return String(localized: "Subscribe")
        case .myFavorites: return String(localized: "Favorites")
        default: return displayName
        }
    }


    nonisolated var supportsTimeRange: Bool {
        self == .featured
    }

    nonisolated var isPersonal: Bool {
        self == .mySubscriptions || self == .myFavorites
    }

    nonisolated var pageTitle: String {
        switch self {
        case .mySubscriptions: return String(localized: "My Subscriptions")
        case .myFavorites: return String(localized: "My Favorites")
        default: return String(localized: "Steam Workshop")
        }
    }
}

/// 个人来源排序（GetUserFiles 匿名+登录实测可用的字段）。「分级/收藏」
/// 无对应返回字段（评分/收藏计数不随列表返回），2026-09-16 从菜单移除，
/// 不再以「暂不支持」占位。
enum SteamWorkshopPersonalSort: String, CaseIterable, Identifiable {
    case name = "alpha"
    case fileSize = "filesize"
    case subscriptionDate = "subscriptiondate"
    case lastUpdated = "lastupdated"

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .name: return String(localized: "File Name")
        case .fileSize: return String(localized: "File Size")
        case .subscriptionDate: return String(localized: "Subscription Date")
        case .lastUpdated: return String(localized: "Recently Updated")
        }
    }
}

enum SteamWorkshopTrendingWindow: String, CaseIterable, Identifiable {
    case today
    case week
    case month
    case quarter
    case halfYear
    case year
    case allTime

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .today: return String(localized: "Today")
        case .week: return String(localized: "One Week")
        case .month: return String(localized: "30 days")
        case .quarter: return String(localized: "Three Months")
        case .halfYear: return String(localized: "Six Months")
        case .year: return String(localized: "One Year")
        case .allTime: return String(localized: "All Time")
        }
    }

    /// Valve defines the trend window as a remote ranking interval, not a
    /// publication-date cutoff. `nil` leaves the all-time/default ranking.
    nonisolated var rankingDays: Int? {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .halfYear: return 180
        case .year: return 365
        case .allTime: return nil
        }
    }
}

enum SteamWorkshopThemeFilter: String, CaseIterable, Identifiable {
    case all
    case abstract = "Abstract"
    case anime = "Anime"
    case animal = "Animal"
    case city = "City"
    case technology = "Technology"
    case landscape = "Landscape"
    case space = "Space"
    case scifi = "Sci-Fi"
    case cgi = "CGI"
    case cyberpunk = "Cyberpunk"
    case fantasy = "Fantasy"
    case game = "Game"
    case movie = "Movie"
    case music = "Music"
    case nature = "Nature"
    case relaxing = "Relaxing"
    case cartoon = "Cartoon"
    case cute = "Cute"
    case vehicle = "Vehicle"
    case girls = "Girls"

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .all: return String(localized: "All")
        case .abstract: return String(localized: "Abstract")
        case .anime: return String(localized: "Anime")
        case .animal: return String(localized: "Animals")
        case .city: return String(localized: "City")
        case .technology: return String(localized: "Technology")
        case .landscape: return String(localized: "Landscape")
        case .space: return String(localized: "Space")
        case .scifi: return String(localized: "Sci-Fi")
        case .cgi: return "CGI"
        case .cyberpunk: return String(localized: "Cyberpunk")
        case .fantasy: return String(localized: "Fantasy")
        case .game: return String(localized: "Games")
        case .movie: return String(localized: "Movies")
        case .music: return String(localized: "Music")
        case .nature: return String(localized: "Nature")
        case .relaxing: return String(localized: "Relaxing")
        case .cartoon: return String(localized: "Cartoon")
        case .cute: return String(localized: "Cute")
        case .vehicle: return String(localized: "Vehicles")
        case .girls: return String(localized: "People")
        }
    }

    nonisolated var tagValue: String? {
        self == .all ? nil : rawValue
    }
}

struct SteamWorkshopAgeRatingFilter: OptionSet, Hashable {
    let rawValue: UInt8

    static let everyone = Self(rawValue: 1 << 0)
    static let questionable = Self(rawValue: 1 << 1)
    static let mature = Self(rawValue: 1 << 2)
    static let all: Self = [.everyone, .questionable, .mature]
    nonisolated static let selectableRatings: [Self] = [.everyone, .questionable, .mature]

    nonisolated var displayName: String {
        switch self {
        case .everyone: return WallpaperContentRating.safe.displayName
        case .questionable: return WallpaperContentRating.sensitive.displayName
        case .mature: return WallpaperContentRating.adult.displayName
        default: return String(localized: "All Ages")
        }
    }

    nonisolated var tagValue: String {
        switch self {
        case .everyone: return "Everyone"
        case .questionable: return "Questionable"
        case .mature: return "Mature"
        default: return ""
        }
    }

    nonisolated static let ratingTagValues = selectableRatings.map(\.tagValue)
}

enum SteamWorkshopCategoryFilter: String, CaseIterable, Identifiable {
    case all
    case wallpaper = "Wallpaper"
    case scene = "Scene"
    case web = "Web"
    case application = "Application"

    nonisolated var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .all: return String(localized: "All Categories")
        case .wallpaper: return String(localized: "Wallpaper")
        case .scene: return String(localized: "Scene")
        case .web: return String(localized: "Web")
        case .application: return String(localized: "Application")
        }
    }

    nonisolated var tagValue: String? {
        self == .all ? nil : rawValue
    }
}

enum SteamWorkshopBrowserLoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

/// 浏览分面筛选的唯一状态Owner（类型/分级/分辨率）。内容模式不在其中：
/// 它由 `browserContentMode`（Key.contentTypeTags）单独承载，筛选面板的
/// 「类型」区直接绑定该属性。
/// 合同：面内多选 = 任一命中（OR），跨面 = 全部命中（AND）。
/// 空集 = 该面不筛选；ageRating 以 OptionSet 表达（.all = 不筛选），
/// 集合成员永不包含各枚举的 `.all` case。
/// discovery route 由服务端 taggroups 执行（2026-09-16 实测语义与
/// 本合同一致）；仅个人来源按当前条件在已加载集合中过滤。
struct SteamWorkshopBrowseFacetFilters: Equatable {
    var themes: Set<SteamWorkshopThemeFilter> = []
    var ageRating: SteamWorkshopAgeRatingFilter = .all
    var resolutions: Set<WallpaperContentResolution> = []

    /// Display the selected values in the existing toolbar order. This is
    /// independent of query groups and does not qualify source rows.
    var displaySummary: String {
        var parts: [String] = []
        if !themes.isEmpty {
            for theme in SteamWorkshopThemeFilter.allCases where themes.contains(theme) {
                parts.append(theme.displayName)
            }
        }
        if let rating = ageRating.activeDisplayName { parts.append(rating) }
        if !resolutions.isEmpty {
            for resolution in WallpaperContentResolution.workshopChoices where resolutions.contains(resolution) {
                parts.append(resolution.displayName)
            }
        }
        return parts.isEmpty ? String(localized: "Unfiltered") : parts.joined(separator: " · ")
    }

    static let none = Self()

    var isEmpty: Bool {
        themes.isEmpty && ageRating == .all && resolutions.isEmpty
    }

    /// discovery 服务端分组；组顺序固定（类型→分级→分辨率），保证键稳定。
    var tagGroups: [[String]] {
        var groups: [[String]] = []
        if let themeTags { groups.append(themeTags) }
        if ageRating != .all, !ageRating.isEmpty {
            groups.append(
                SteamWorkshopAgeRatingFilter.selectableRatings
                    .filter { ageRating.contains($0) }
                    .map(\.tagValue)
            )
        }
        if let resolutionTags { groups.append(resolutionTags) }
        return groups
    }

    /// nil 表示该面不限；有选择但没有支持的标签时，空数组不匹配任何条目。
    private var themeTags: [String]? {
        themes.isEmpty ? nil : SteamWorkshopThemeFilter.allCases.filter(themes.contains).map(\.rawValue)
    }

    private var resolutionTags: [String]? {
        resolutions.isEmpty ? nil : WallpaperContentResolution.workshopChoices.filter(resolutions.contains).map(\.rawValue)
    }

    /// 个人页每次投影只展开一次选项；分级仍按官方标签优先级判定。
    func personalTagFilter() -> (([String]) -> Bool)? {
        guard !isEmpty else { return nil }
        if themes.isEmpty && resolutions.isEmpty { return ageRating.allows(tags:) }
        func isShortASCIIWorkshopTag(_ tag: String) -> Bool {
            tag.utf8.count <= 16 && tag.utf8.allSatisfy { (0x20...0x7E).contains($0) }
        }
        func matcher(_ labels: [String]?) -> (([String]) -> Bool)? {
            guard let labels else { return nil }
            guard !labels.isEmpty else { return { _ in false } }
            let keys = labels.allSatisfy(isShortASCIIWorkshopTag) ? labels.map { $0.lowercased() } : nil
            // Bit n denotes a selected byte length. Only short ASCII can use bits 0...16.
            let lengths = keys?.reduce(0) { $0 | (1 << $1.utf8.count) } ?? 0
            return { tags in
                tags.contains { tag in
                    if let keys, isShortASCIIWorkshopTag(tag) {
                        guard lengths & (1 << tag.utf8.count) != 0 else { return false }
                        return keys.contains(tag.lowercased())
                    }
                    return labels.contains { steamWorkshopTagMatches($0, tag) }
                }
            }
        }
        let theme = matcher(themeTags), resolution = matcher(resolutionTags)
        return { [ageRating] tags in
            (theme?(tags) ?? true) && ageRating.allows(tags: tags) && (resolution?(tags) ?? true)
        }
    }
}
