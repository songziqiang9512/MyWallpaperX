import AppKit

/// Demand for one committed wallpaper cover. Consumers choose their image size
/// while both paths use the existing video and Workshop caches.
@MainActor final class CurrentWallpaperCoverRequest {
    private let manager: WallpaperManager
    private let maxPixelSize: Int
    private let videoRequest: ThumbnailRequest?
    private let onImage: (NSImage?) -> Void
    private let workshopPreview = SteamWorkshopPreviewState()
    private lazy var videoPreview = AppKitThumbnailProvider(wallpaperManager: manager)
    private let previewQueue = DispatchQueue(label: "com.songziqiang.MyWallpaperX.playback-cover", qos: .utility)
    private var videoCancellation: ThumbnailCacheRequestCancellation?
    private var localImageCancellation: SteamWorkshopPreviewLoadCancellation?
    private var displayedCoverSource: CoverSource?
    private var refreshToken: Int?
    private var imageGeneration: UInt64 = 0

    private enum CoverSource: Equatable {
        case video(VideoWallpaper, ticketID: UUID?)
        case images([URL], revision: String?)

        init(_ content: StatusBarPanelPresentation.Content, playbackTicketID: UUID?) {
            var urls: [URL]
            var revision: String? = nil
            switch content {
            case .none, .remembered(_, nil):
                urls = []
            case let .video(item):
                self = .video(item, ticketID: playbackTicketID)
                return
            case let .remembered(_, item?):
                let thumbnail = item.metadata.thumbnailPath.map { URL(fileURLWithPath: $0) }
                let imageFile = item.kind == .image ? item.locator.path.map { URL(fileURLWithPath: $0) } : nil
                urls = [thumbnail, item.metadata.previewURL, imageFile].compactMap { $0 }
                revision = item.metadata.resourceRevision
            case let .workshop(item):
                urls = item.previewURL.map { [$0] } ?? []
                if let fallback = item.browserItem?.previewImageURL, !urls.contains(fallback) { urls.append(fallback) }
                // Ready timestamps identify the installed publication; transfer
                // progress timestamps do not describe an image replacement.
                if item.status == .ready { revision = String(item.updatedAt.timeIntervalSince1970) }
            case let .still(url):
                urls = [url]
            }
            self = .images(urls.filter(\.isFileURL) + urls.filter { !$0.isFileURL }, revision: revision)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.video(lhs, leftTicket), .video(rhs, rightTicket)):
                return leftTicket == rightTicket && lhs.path == rhs.path && lhs.thumbnailPath == rhs.thumbnailPath
            case let (.images(lhs, lhsRevision), .images(rhs, rhsRevision)):
                return lhs == rhs && lhsRevision == rhsRevision
            default:
                return false
            }
        }
    }

    init(manager: WallpaperManager, maxPixelSize: Int, videoRequest: ThumbnailRequest? = nil,
         onImage: @escaping (NSImage?) -> Void) {
        self.manager = manager
        self.maxPixelSize = maxPixelSize
        self.videoRequest = videoRequest
        self.onImage = onImage
    }

    isolated deinit {
        videoCancellation?.cancel()
        localImageCancellation?.cancel()
    }

    func update(_ content: StatusBarPanelPresentation.Content, refreshToken: Int, playbackTicketID: UUID? = nil) {
        let source = CoverSource(content, playbackTicketID: playbackTicketID)
        let needsPreview = displayedCoverSource != source || self.refreshToken != refreshToken
        // Retain the latest video snapshot for thumbnail-ready demand, while
        // title/favorite/usage changes keep the current image and request.
        displayedCoverSource = source
        guard needsPreview else { return }
        videoCancellation?.cancel()
        videoCancellation = nil
        localImageCancellation?.cancel()
        localImageCancellation = nil
        imageGeneration &+= 1
        let expected = imageGeneration
        workshopPreview.reset()
        self.refreshToken = refreshToken
        switch source {
        case let .video(item, _):
            loadVideoCover(item, generation: expected)
        case let .images(urls, _):
            loadImageCover(urls, generation: expected)
        }
    }

    func releasePreview() {
        imageGeneration &+= 1
        videoCancellation?.cancel()
        videoCancellation = nil
        localImageCancellation?.cancel()
        localImageCancellation = nil
        workshopPreview.reset()
        displayedCoverSource = nil
        refreshToken = nil
        onImage(nil)
    }

    func thumbnailBecameReady(at normalizedPath: String) {
        guard videoCancellation == nil, case let .video(item, _) = displayedCoverSource,
              manager.normalizedPath(item.path) == normalizedPath else { return }
        // Only the derived asset changed; the wallpaper model may be identical.
        // Invalidate this consumer, not the shared cache or another card.
        imageGeneration &+= 1
        let expected = imageGeneration
        loadVideoCover(item, generation: expected)
    }

    private func loadVideoCover(_ item: VideoWallpaper, generation: UInt64) {
        // The existing cache may create its directory on first access.
        // Warm that owner off-main before constructing the lightweight provider.
        let preparation = ThumbnailCacheRequestCancellation()
        videoCancellation = preparation
        previewQueue.async { [weak self] in
            guard !preparation.cancelled else { return }
            _ = VideoLibraryThumbnailStore.sharedCache
            DispatchQueue.main.async {
                guard let self, self.imageGeneration == generation, !preparation.cancelled else { return }
                self.loadPreparedVideoCover(item, generation: generation)
            }
        }
    }

    private func loadPreparedVideoCover(_ item: VideoWallpaper, generation: UInt64) {
        videoCancellation = videoPreview.loadThumbnail(for: item, request: videoRequest) { [weak self] image in
            guard let self, self.imageGeneration == generation else { return }
            self.videoCancellation = nil
            self.onImage(image)
        }
    }

    private func loadImageCover(_ urls: [URL], generation: UInt64) {
        guard let url = urls.first else { onImage(nil); return }
        let cancellation = SteamWorkshopPreviewLoadCancellation()
        localImageCancellation = cancellation
        let maxPixelSize = maxPixelSize
        previewQueue.async { [weak self] in
            guard !cancellation.cancelled else { return }
            _ = SteamWorkshopPreviewImageCache.shared
            guard url.isFileURL else {
                DispatchQueue.main.async {
                    guard let self, self.imageGeneration == generation, !cancellation.cancelled else { return }
                    self.localImageCancellation = nil
                    self.workshopPreview.onChange = { [weak self] in
                        guard let self, self.imageGeneration == generation else { return }
                        if let image = self.workshopPreview.image { self.onImage(image) }
                        else if case .unavailable = self.workshopPreview.placeholder { self.onImage(nil) }
                    }
                    // Keep the existing remote request/backoff consumer, after
                    // initializing its shared cache outside the opening path.
                    self.workshopPreview.configure(previewURL: url, fallbackImageURL: urls.dropFirst().first,
                        fallbackVideoURL: nil, refreshToken: self.refreshToken ?? 0, maxPixelSize: maxPixelSize)
                }
                return
            }
            guard !cancellation.cancelled else { return }
            steamWorkshopLoadPreviewImage(from: url, maxPixelSize: maxPixelSize, cancellation: cancellation) { image in
                DispatchQueue.main.async {
                    guard let self, self.imageGeneration == generation, !cancellation.cancelled else { return }
                    self.localImageCancellation = nil
                    if let image, steamWorkshopPreviewImageIsUsable(image) { self.onImage(image) }
                    else { self.loadImageCover(Array(urls.dropFirst()), generation: generation) }
                }
            }
        }
    }

}
