import Foundation

/// Translates the captured canonical selection to the existing source owner.
/// The App owns no cursor, history, ticket, renderer or resource index.
@MainActor
enum WallpaperLibraryPlaybackRouting {
    static func dispatch(_ pending: WallpaperPlaybackSequence.Pending, content: WallpaperContentItem,
                         manager: WallpaperManager, workshop: SteamWorkshopService,
                         pixabay: PixabayService, images: SILService,
                         relationships: UserCollectionsSnapshot? = nil) -> Bool {
        guard manager.acceptsLibraryPlayback(pending), content.publishedAvailability.isAvailable,
              content.capabilities.contains(.play) else { return false }
        let requested = pending.proposal.entry.reference
        if requested != content.reference {
            guard let relationships,
                  let canonical = try? WallpaperLibraryQuery.canonicalReferences([requested], relationships: relationships),
                  canonical[requested] == content.reference else { return false }
        }
        let owner = content.providerReference
        switch owner.provider {
        case .videoLibrary:
            guard content.kind == .video, pending.ticket.runtime == .video,
                  let value = manager.wallpapers.first(where: { $0.id.utf8.elementsEqual(owner.sourceID.utf8) }) else { return false }
            manager.setAsWallpaper(value, libraryPending: pending)
            return true
        case .staticImageLibrary:
            guard content.kind == .image, pending.ticket.runtime == .systemStill,
                  let value = images.wallpapers.first(where: { $0.id.utf8.elementsEqual(owner.sourceID.utf8) }) else { return false }
            manager.setStaticWallpaper(URL(fileURLWithPath: value.path), libraryPending: pending)
            return true
        case .steamWorkshop:
            guard let value = workshop.latestDownloadRecord(for: owner.sourceID),
                  value.id.utf8.elementsEqual(owner.sourceID.utf8) else { return false }
            switch (content.kind, value.contentType, pending.ticket.runtime) {
            case (.video, .video, .video), (.web, .web, .web), (.scene, .scene, .scene):
                return workshop.setAsWallpaper(value, libraryPending: pending)
            default: return false
            }
        case .pixabay:
            guard content.kind == .video, pending.ticket.runtime == .video,
                  let id = Int(owner.sourceID), String(id).utf8.elementsEqual(owner.sourceID.utf8) else { return false }
            return pixabay.setLocalFileAsWallpaper(id: id, libraryPending: pending)
        case .wallhaven, .pixiv:
            let library = OnlineImageLibrary.shared
            guard content.kind == .image, pending.ticket.runtime == .systemStill,
                  let record = library.record(for: owner), record.revision.uuidString == content.metadata.resourceRevision,
                  let url = library.localURL(for: record) else { return false }
            manager.setStaticWallpaper(url, libraryPending: pending)
            return true
        }
    }

    static func submitWeb(_ context: ResolvedWebPlaybackContext, profile: WallpaperEngine.WebRuntimeProfile,
                          lifetime: PlaybackResourceLifetime?, requestID: UUID, pending: WallpaperPlaybackSequence.Pending,
                          manager: WallpaperManager, workshop: SteamWorkshopService) -> Bool {
        var request = WallpaperEngine.WebWallpaperLaunchRequest(id: requestID, entryURL: context.effectiveEntryURL,
            rootURL: context.effectiveRootURL, propertiesJSON: context.propertyPayloadJSON ?? "{}",
            source: .steamWorkshop, recordID: context.recordID, language: context.language,
            runtimeProfile: profile, multiDisplayEnabled: manager.settings.multiDisplayEnabled,
            resourceLifetime: lifetime, resourceGrants: context.resourceGrants, allowedNetworkHosts: context.allowedNetworkHosts)
        request.listensToAudio = workshop.webPropertyListensToAudio(for: context.recordID)
        return manager.setWebWallpaper(request, libraryPending: pending)
    }
}

#if DEBUG
extension WallpaperLibraryPlaybackRouting {
    static func prepareDiagnosticWebProcess() -> WebPlaybackProcessPreparation? {
        var result: WebPlaybackProcessPreparation?
        WallpaperManager.shared.requestDiagnosticPlayback(
            reference: .init(provider: .steamWorkshop, sourceID: "debug-web-preparation"), runtime: .web
        ) { pending in
            result = SteamWorkshopService.shared.prepareWebPlaybackProcess?(pending)
            return result != nil
        }
        return result
    }

    @discardableResult
    static func postDiagnosticWeb(_ context: ResolvedWebPlaybackContext, profile: WallpaperEngine.WebRuntimeProfile,
                                  lifetime: PlaybackResourceLifetime?, requestID: UUID = UUID()) -> Bool {
        let manager = WallpaperManager.shared
        return manager.requestDiagnosticPlayback(
            reference: .init(provider: .steamWorkshop, sourceID: context.recordID), runtime: .web
        ) { pending in
            submitWeb(context, profile: profile, lifetime: lifetime, requestID: requestID,
                      pending: pending, manager: manager, workshop: .shared)
        } != nil
    }

    static func postDiagnosticWeb(entryURL: URL, rootURL: URL, recordID: String, requestID: UUID = UUID(),
                                  preparation: WebPlaybackProcessPreparation? = nil) {
        let context = ResolvedWebPlaybackContext(recordID: recordID, effectiveEntryURL: entryURL,
            effectiveRootURL: rootURL, propertyPayloadJSON: "{}", language: "en-us")
        if let preparation {
            guard preparation.requestID == requestID else { return }
            _ = preparation.submit(context, .diagnostic, nil)
        } else {
            postDiagnosticWeb(context, profile: .diagnostic, lifetime: nil, requestID: requestID)
        }
    }
}
#endif
