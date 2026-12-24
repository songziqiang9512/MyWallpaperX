import Foundation

nonisolated enum OnlineImageSource: String, Codable, CaseIterable, Sendable {
    case wallhaven, pixiv
    var provider: WallpaperProvider { self == .wallhaven ? .wallhaven : .pixiv }
    var displayName: String { self == .wallhaven ? "Wallhaven" : "Pixiv" }
}

nonisolated struct OnlineImageAssetID: Hashable, Codable, Sendable {
    let source: OnlineImageSource
    let artworkID: String
    var pageIndex: Int = 0
    var reference: WallpaperReference {
        .init(provider: source.provider, sourceID: source == .wallhaven ? artworkID : "\(artworkID):p\(pageIndex)")
    }
    init(source: OnlineImageSource, artworkID: String, pageIndex: Int = 0) {
        self.source = source; self.artworkID = artworkID; self.pageIndex = pageIndex
    }
    init?(reference: WallpaperReference) {
        switch reference.provider {
        case .wallhaven:
            guard !reference.sourceID.isEmpty else { return nil }
            self.init(source: .wallhaven, artworkID: reference.sourceID)
        case .pixiv:
            guard let marker = reference.sourceID.range(of: ":p", options: .backwards),
                  let page = Int(reference.sourceID[marker.upperBound...]), page >= 0,
                  String(page) == reference.sourceID[marker.upperBound...], marker.lowerBound != reference.sourceID.startIndex else { return nil }
            self.init(source: .pixiv, artworkID: String(reference.sourceID[..<marker.lowerBound]), pageIndex: page)
        default: return nil
        }
    }
}

nonisolated enum OnlineImageKind: String, Codable, Sendable { case image, animation, unknown }

nonisolated struct OnlineImageAuthor: Equatable, Sendable {
    let source: OnlineImageSource
    let id: String
    var name: String? = nil
    var displayName: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? id }
}

/// Browsing values are not local publications and never grant organization or playback.
nonisolated struct OnlineImageArtwork: Identifiable, Equatable, Sendable {
    let source: OnlineImageSource
    let artworkID: String
    var title: String
    var sourceURL: URL
    var thumbnailURL: URL? = nil
    var previewURL: URL? = nil
    var originalURL: URL? = nil
    var author: String? = nil
    var authorID: String? = nil
    var tags: [String] = []
    var width: Int? = nil
    var height: Int? = nil
    var fileSizeBytes: Int64? = nil
    var pageCount: Int? = nil
    var kind: OnlineImageKind = .unknown
    var rating: WallpaperContentRating = .unknown
    var isAIGenerated: Bool? = nil
    var isMasked: Bool? = nil
    var createdAt: Date? = nil
    var id: String { source.rawValue + ":" + artworkID }
    var firstAssetID: OnlineImageAssetID { .init(source: source, artworkID: artworkID) }
}

nonisolated struct OnlineImageAsset: Equatable, Sendable {
    let id: OnlineImageAssetID
    var title: String
    var sourceURL: URL
    var originalURL: URL
    var previewURL: URL? = nil
    var author: String? = nil
    var authorID: String? = nil
    var tags: [String] = []
    var width: Int? = nil
    var height: Int? = nil
    var expectedBytes: Int64? = nil
    var rating: WallpaperContentRating = .unknown
}

/// Named response continuation facts; each source consumes only its own seed/date.
nonisolated struct OnlineImagePageRequest: Hashable, Sendable {
    var page: Int = 1
    var seed: String? = nil
    var date: String? = nil
    var offset: Int? = nil
}

// An accepted author page and its next offset share the original ordered IDs.
// The transport epoch prevents reuse after client/session replacement.
nonisolated struct PixivAuthorPageSnapshot: Sendable {
    let generation: UUID
    let author: String
    let workType: String
    let ids: [String]
}

nonisolated struct OnlineImagePage: Sendable {
    var items: [OnlineImageArtwork]
    var next: OnlineImagePageRequest?
    var total: Int? = nil
    var notice: String? = nil
    var pixivAuthorSnapshot: PixivAuthorPageSnapshot? = nil
}

/// The manifest owns downloaded images; credentials and expiring CDN URLs are never persisted.
nonisolated struct OnlineImageLocalRecord: Codable, Equatable, Sendable, Identifiable {
    let assetID: OnlineImageAssetID
    let title: String
    let sourceURL: URL
    let author: String?
    let authorID: String?
    let tags: [String]
    let relativePath: String
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let firstDownloadedAt: Date
    let revision: UUID
    var rating: WallpaperContentRating? = nil
    var id: OnlineImageAssetID { assetID }
    var isLocalOnly: Bool { sourceURL.isFileURL }
}

nonisolated struct OnlineImageLocalSnapshot: Equatable, Sendable {
    final class Records: Sendable {
        let values: [OnlineImageLocalRecord]
        private let indices: [OnlineImageAssetID: Int]

        init(_ values: [OnlineImageLocalRecord]) {
            self.values = values
            indices = Dictionary(values.indices.lazy.map { (values[$0].id, $0) }, uniquingKeysWith: { _, last in last })
        }

        subscript(_ id: OnlineImageAssetID) -> OnlineImageLocalRecord? { indices[id].map { values[$0] } }

        // Production manifests reject duplicate asset IDs. Preserve the older
        // first-row presentation even for a non-unique staged snapshot.
        func first(_ id: OnlineImageAssetID) -> OnlineImageLocalRecord? {
            guard let last = indices[id] else { return nil }
            return indices.count == values.count ? values[last] : values[...last].first { $0.id == id }
        }
    }

    private(set) var records: [OnlineImageLocalRecord] = []
    private(set) var recordSets: [OnlineImageSource: Records] = [:]
    var unavailable: Set<OnlineImageAssetID> = []
    var sourceStatuses: [OnlineImageSource: WallpaperSourceScanStatus] = [:]
    var revision: UInt64 = 0
    // Status failures keep the data revision. Only delivery uses this tie-breaker;
    // snapshot equality continues to compare the actual published values.
    var failedPublicationOrder: UInt64 = 0

    init(unavailable: Set<OnlineImageAssetID> = [], sourceStatuses: [OnlineImageSource: WallpaperSourceScanStatus] = [:], revision: UInt64 = 0) {
        self.unavailable = unavailable; self.sourceStatuses = sourceStatuses; self.revision = revision
    }

    mutating func replaceRecords(_ values: [OnlineImageLocalRecord], in source: OnlineImageSource) {
        recordSets[source] = Records(values)
        let wallhaven = recordSets[.wallhaven]?.values ?? [], pixiv = recordSets[.pixiv]?.values ?? []
        records = wallhaven.isEmpty ? pixiv : pixiv.isEmpty ? wallhaven : wallhaven + pixiv
    }

    func firstRecord(for id: OnlineImageAssetID) -> OnlineImageLocalRecord? {
        // Follow aggregate presentation order, independently of the
        // publication owner's last-row lookup.
        recordSets[.wallhaven]?.first(id) ?? recordSets[.pixiv]?.first(id)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.sourceStatuses == rhs.sourceStatuses
            && lhs.unavailable == rhs.unavailable && lhs.records == rhs.records
    }

    /// Borrow the source owner's immutable partitions used by this projection.
    /// A status or unrepresented provider cannot invalidate the cards.
    struct BrowserProjectionFacts {
        let source: OnlineImageSource
        let wallhaven, pixiv: Records?
        let includesBoth: Bool
        let unavailable: Set<OnlineImageAssetID>

        func matches(_ snapshot: OnlineImageLocalSnapshot) -> Bool {
            let checksWallhaven = includesBoth || source == .wallhaven
            let checksPixiv = includesBoth || source == .pixiv
            guard !checksWallhaven || wallhaven === snapshot.recordSets[.wallhaven],
                  !checksPixiv || pixiv === snapshot.recordSets[.pixiv] else { return false }
            let next = snapshot.unavailable
            if unavailable == next { return true }
            if includesBoth { return false }
            return next.allSatisfy { $0.source != source || unavailable.contains($0) }
                && unavailable.allSatisfy { $0.source != source || next.contains($0) }
        }
    }

    func browserProjectionFacts(source: OnlineImageSource, includesBoth: Bool) -> BrowserProjectionFacts {
        .init(source: source,
              wallhaven: includesBoth || source == .wallhaven ? recordSets[.wallhaven] : nil,
              pixiv: includesBoth || source == .pixiv ? recordSets[.pixiv] : nil,
              includesBoth: includesBoth, unavailable: unavailable)
    }

    var status: WallpaperSourceScanStatus {
        guard !sourceStatuses.isEmpty else { return .initial }
        let values = OnlineImageSource.allCases.map { sourceStatuses[$0] ?? .initial }
        let ready = values.allSatisfy(\.hasSuccessfulScan)
        if let failure = values.first(where: { if case .failed = $0.phase { return true }; return false }) {
            return .init(phase: failure.phase, hasSuccessfulScan: ready)
        }
        if !ready { return .init(phase: .loading, hasSuccessfulScan: false) }
        return .init(phase: .ready(warnings: []), hasSuccessfulScan: true)
    }
}

nonisolated enum OnlineImageError: LocalizedError, Sendable {
    case invalidResponse, unsupported, loginRequired, forbidden, rateLimited, message(String)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return String(localized: "The website returned unrecognized content. Try again later.")
        case .unsupported: return String(localized: "This item type can’t be downloaded or set as wallpaper yet.")
        case .loginRequired: return String(localized: "Sign in to continue viewing this content.")
        case .forbidden: return String(localized: "This content is currently unavailable. Check your account permissions or open the original site.")
        case .rateLimited: return String(localized: "Too many requests. Try again later.")
        case .message(let message): return message
        }
    }
}
