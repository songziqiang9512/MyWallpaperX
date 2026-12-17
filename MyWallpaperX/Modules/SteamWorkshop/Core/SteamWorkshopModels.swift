import Foundation

nonisolated enum SteamWorkshopDownloadContentType: String, CaseIterable, Equatable, Codable {
    case video
    case web
    case scene
    case unknown

    var displayName: String {
        switch self {
        case .video:
            return String(localized: "Video Wallpaper")
        case .web:
            return String(localized: "Web Wallpaper")
        case .scene:
            return String(localized: "Scene Wallpaper")
        case .unknown:
            return String(localized: "Unknown Type")
        }
    }
}

nonisolated enum SteamWorkshopPreviewAssetKind: String, Equatable, Codable {
    case unknown
    case stillImage
    case animatedImage
    case video

    var isAnimated: Bool {
        self == .animatedImage || self == .video
    }
}

nonisolated struct SteamWorkshopDetailField: Identifiable, Equatable, Codable {
    let label: String
    let value: String

    var id: String { "\(label):\(value)" }
}

nonisolated struct SteamWorkshopBrowserItem: Identifiable, Equatable, Codable {
    let id: String
    let title: String
    let author: String
    let authorProfileURL: URL?
    let authorWorkshopURL: URL?
    let hasAdultContent: Bool
    let summary: String
    let descriptionText: String
    let tags: [String]
    let workshopTypeText: String?
    let ageRatingText: String?
    let genreText: String?
    let categoryText: String?
    let dependencyIDs: [String]
    let previewImageURL: URL?
    let previewVideoURL: URL?
    let previewAssetKind: SteamWorkshopPreviewAssetKind
    let fileSizeText: String?
    let resolutionText: String?
    let postedText: String?
    let updatedText: String?
    let favoritesText: String?
    let subscriptionsText: String?
    let scoreText: String?
    let lifetimeFavoritesText: String?
    let lifetimeSubscriptionsText: String?
    let visibilityText: String?
    let moderationText: String?
    let detailFields: [SteamWorkshopDetailField]
    let detailURL: URL
    var authorAvatarURL: URL? = nil
    /// nil for a list projection or a legacy cache; true once a successful
    /// detail response has been accepted, even when every optional field is
    /// absent. This is distinct from `detailFields.isEmpty`.
    var detailLoaded: Bool? = nil

    /// A download may have local facts but no Workshop response yet.
    /// Keep unknown fields absent, including detailLoaded and author metadata.
    static func placeholder(id: String, title: String, detailURL: URL, categoryText: String?,
                            description: String = "", tags: [String] = [], workshopTypeText: String? = nil,
                            previewImageURL: URL? = nil, previewAssetKind: SteamWorkshopPreviewAssetKind = .unknown,
                            fileSizeText: String? = nil) -> Self {
        Self(id: id, title: title, author: "", authorProfileURL: nil, authorWorkshopURL: nil,
             hasAdultContent: false, summary: description, descriptionText: description, tags: tags,
             workshopTypeText: workshopTypeText, ageRatingText: nil, genreText: nil, categoryText: categoryText,
             dependencyIDs: [], previewImageURL: previewImageURL, previewVideoURL: nil, previewAssetKind: previewAssetKind,
             fileSizeText: fileSizeText, resolutionText: nil, postedText: nil, updatedText: nil, favoritesText: nil,
             subscriptionsText: nil, scoreText: nil, lifetimeFavoritesText: nil, lifetimeSubscriptionsText: nil,
             visibilityText: nil, moderationText: nil, detailFields: [], detailURL: detailURL)
    }
}

nonisolated struct SteamWorkshopDownloadRecord: Identifiable, Equatable, Codable {
    nonisolated enum Status: Equatable, Codable {
        case queued
        case downloading
        case ready
        case failed(String)
    }

    private(set) var id: String
    let title: String
    let description: String
    let tags: [String]
    let folderURL: URL
    let projectFileURL: URL?
    let ownEntryHTMLURL: URL?
    let dependencyHostEntryHTMLURL: URL?
    let dependencyHostFolderURL: URL?
    let entryHTMLURL: URL?
    let resolvedWebRootURL: URL?
    let previewURL: URL?
    let sourceVideoURL: URL?
    let exportedVideoURL: URL?
    private(set) var updatedAt: Date
    private(set) var sizeText: String
    private(set) var status: Status
    var browserItem: SteamWorkshopBrowserItem?
    let contentType: SteamWorkshopDownloadContentType
    let dependencyItemID: String?
    let dependencyStatus: SteamWorkshopWebDependencyStatus
    /// First local publication, independent of mutable file modification dates.
    var createdAt: Date? = nil
    /// Exact local sample bytes; sizeText is only the formatted presentation.
    var sizeBytes: Int64? = nil
    /// Transient JobStore-derived intent, rather than a published local row.
    /// The account is provenance only; JobStore remains its durable owner.
    var intentAccountSteamID: String? = nil
    /// Display-cache provenance; fresh builders and targeted replay leave this nil.
    var isStartupSnapshot: Bool? = nil
    var publishedRevision: String? = nil

    var requiredDependencyID: String? {
        guard contentType == .web || contentType == .unknown, entryHTMLURL == nil,
              case let .missing(id) = dependencyStatus else { return nil }
        return id
    }

    var scenePresetHost: (id: String, folder: URL)? {
        guard contentType == .scene, case let .available(id) = dependencyStatus,
              let folder = dependencyHostFolderURL else { return nil }
        return (id, folder)
    }

    /// Unpublished download rows do not acquire backing media or a storage version.
    static func transientIntent(id: String, title: String, status: Status, account: String,
                               folderURL: URL, updatedAt: Date, sizeText: String,
                               browserItem: SteamWorkshopBrowserItem?) -> Self {
        Self(id: id, title: title, description: "", tags: [], folderURL: folderURL,
             projectFileURL: nil, ownEntryHTMLURL: nil, dependencyHostEntryHTMLURL: nil,
             dependencyHostFolderURL: nil, entryHTMLURL: nil, resolvedWebRootURL: nil,
             previewURL: nil, sourceVideoURL: nil, exportedVideoURL: nil, updatedAt: updatedAt,
             sizeText: sizeText, status: status, browserItem: browserItem, contentType: .unknown,
             dependencyItemID: nil, dependencyStatus: .none, intentAccountSteamID: account)
    }

    mutating func updateTransientIntent(id: String, status: Status, account: String, updatedAt: Date, sizeText: String?) {
        self.id = id
        self.status = status
        intentAccountSteamID = account
        self.updatedAt = updatedAt
        if let sizeText { self.sizeText = sizeText }
        isStartupSnapshot = nil
        publishedRevision = nil
    }

    var videoURL: URL? {
        if let exportedVideoURL,
           FileManager.default.fileExists(atPath: exportedVideoURL.path) {
            return exportedVideoURL
        }
        if let sourceVideoURL,
           FileManager.default.fileExists(atPath: sourceVideoURL.path) {
            return sourceVideoURL
        }
        return nil
    }

    var statusText: String {
        switch status {
        case .queued:
            return String(localized: "Waiting to Download")
        case .downloading:
            return String(localized: "Downloading")
        case .ready:
            return String(localized: "Downloaded")
        case .failed:
            return String(localized: "Download Failed")
        }
    }

    var failureMessage: String? {
        guard case let .failed(message) = status else { return nil }
        return message
    }

    var displayItem: SteamWorkshopBrowserItem? {
        guard let browserItem else { return nil }
        return SteamWorkshopBrowserItem(
            id: browserItem.id,
            title: browserItem.title,
            author: browserItem.author,
            authorProfileURL: browserItem.authorProfileURL,
            authorWorkshopURL: browserItem.authorWorkshopURL,
            hasAdultContent: browserItem.hasAdultContent,
            summary: browserItem.summary,
            descriptionText: browserItem.descriptionText,
            tags: browserItem.tags,
            workshopTypeText: browserItem.workshopTypeText,
            ageRatingText: browserItem.ageRatingText,
            genreText: browserItem.genreText,
            categoryText: browserItem.categoryText,
            dependencyIDs: browserItem.dependencyIDs,
            previewImageURL: previewURL ?? browserItem.previewImageURL,
            previewVideoURL: browserItem.previewVideoURL,
            previewAssetKind: browserItem.previewAssetKind,
            fileSizeText: sizeText.isEmpty ? browserItem.fileSizeText : sizeText,
            resolutionText: browserItem.resolutionText,
            postedText: browserItem.postedText,
            updatedText: browserItem.updatedText,
            favoritesText: browserItem.favoritesText,
            subscriptionsText: browserItem.subscriptionsText,
            scoreText: browserItem.scoreText,
            lifetimeFavoritesText: browserItem.lifetimeFavoritesText,
            lifetimeSubscriptionsText: browserItem.lifetimeSubscriptionsText,
            visibilityText: browserItem.visibilityText,
            moderationText: browserItem.moderationText,
            detailFields: browserItem.detailFields,
            detailURL: browserItem.detailURL,
            authorAvatarURL: browserItem.authorAvatarURL,
            detailLoaded: browserItem.detailLoaded
        )
    }

    var displayItemForToolbar: SteamWorkshopBrowserItem {
        displayItem ?? .placeholder(
            id: id, title: title, detailURL: URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")!,
            categoryText: "Wallpaper", description: description, tags: tags, workshopTypeText: contentType.displayName,
            previewImageURL: previewURL, previewAssetKind: .stillImage, fileSizeText: sizeText
        )
    }
}
