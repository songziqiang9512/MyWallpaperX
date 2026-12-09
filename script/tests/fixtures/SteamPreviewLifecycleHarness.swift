import AppKit
import ImageIO

extension AppKitSteamWorkshopBrowserItem {
    func configureMetadataOnly(
        displayContext: DisplayContext = .browser,
        item: SteamWorkshopBrowserItem,
        downloadRecord: SteamWorkshopDownloadRecord?,
        downloadProgressStore: SteamWorkshopDownloadProgressStore,
        isDownloading: Bool,
        isQueued: Bool = false,
        isDownloaded: Bool,
        isMultiSelectMode: Bool = false,
        isKeyboardFocused: Bool,
        organization: OrganizationPresentation? = nil,
        makeMenu: (() -> NSMenu?)? = nil,
        onOpen: (() -> Void)?,
        onDownload: @escaping () -> Void,
        onSetAsWallpaper: @escaping () -> Void,
        onCancelDownload: @escaping () -> Void
    ) {
        configure(displayContext: displayContext, item: item, downloadRecord: downloadRecord,
            downloadProgressStore: downloadProgressStore, isDownloading: isDownloading,
            isQueued: isQueued, isDownloaded: isDownloaded, isMultiSelectMode: isMultiSelectMode,
            isKeyboardFocused: isKeyboardFocused, organization: organization, makeMenu: makeMenu,
            onOpen: onOpen, onDownload: onDownload, onSetAsWallpaper: onSetAsWallpaper,
            onCancelDownload: onCancelDownload)
    }
}

@main struct SteamPreviewLifecycleHarness {
    @MainActor static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--card-interactions" {
            initializeNativeAppHarness()
            var checks: [String: Bool] = [:]
            for context in [AppKitSteamWorkshopBrowserItem.DisplayContext.browser, .downloads] {
                let card = AppKitSteamWorkshopBrowserItem(); _ = card.view
                card.currentDisplayContext = context
                checks.merge(gridCardInteractionChecks(item: card, cardRoot: card.cardView,
                    outline: card.hoverOutlineView, isHovering: { card.isHovering },
                    label: context == .browser ? "steam-browser" : "steam-downloads",
                    dragImageView: card.previewImageView, layoutDragImage: { card.updatePreviewImageFrame() })) { _, new in new }
            }
            print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
            return
        }
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        func cgImage(_ color: NSColor) -> CGImage {
            let context = CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                bytesPerRow: 48 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
            return context.makeImage()!
        }
        func gif(_ name: String, _ colors: [NSColor]) -> URL {
            let url = root.appendingPathComponent(name).appendingPathExtension("gif")
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, colors.count, nil)!
            for color in colors {
                CGImageDestinationAddImage(destination, cgImage(color),
                    [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
            }
            precondition(CGImageDestinationFinalize(destination))
            return url
        }
        func pump(until condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(4)
            while !condition(), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return condition()
        }
        func animated(_ image: NSImage?) -> Bool {
            image?.representations.contains { ($0 as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1 > 1 } ?? false
        }
        func imageView(_ root: NSView) -> NSImageView? {
            if let image = root as? NSImageView { return image }
            return root.subviews.compactMap(imageView).first
        }
        func placeholder(_ root: NSView) -> SteamWorkshopPreviewPlaceholderView? {
            if let view = root as? SteamWorkshopPreviewPlaceholderView { return view }
            return root.subviews.compactMap(placeholder).first
        }
        let media = gif("renamed-animation", [.systemRed, .systemBlue])
        let black = gif("legitimate-black-still", [.black])
        let window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 320, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        window.contentView = container
        window.orderFrontRegardless()
        let item = AppKitSteamWorkshopBrowserItem()
        item.view.frame = NSRect(x: 20, y: 20, width: 250, height: 180)
        container.addSubview(item.view)
        item.view.layoutSubtreeIfNeeded()
        item.setPreviewVisible(true)
        item.loadPreview(from: media, fallbackVideoURL: nil)
        var checks: [String: Bool] = [:]
        checks["gridLoadsStatic"] = pump { item.previewImageView.image != nil }
        let still = item.previewImageView.image
        // The cache still owns the visible grid tier here; show the same
        // decoded object on a detail's first frame without a disk/network wait.
        let earlyDetail = SteamWorkshopPreviewImageContainerView(frame: NSRect(x: 0, y: 0, width: 280, height: 156))
        container.addSubview(earlyDetail)
        earlyDetail.configure(itemID: "early", previewImageURL: media, fallbackVideoURL: nil, refreshToken: 0)
        checks["detailFirstFrameUsesGridStill"] = still != nil && imageView(earlyDetail)?.image === still
        earlyDetail.removeFromSuperview()
        // The cursor remains outside this offscreen window. Drive the same
        // presentation entry directly so real tracking events cannot race it.
        func hover(_ active: Bool) {
            item.isHovering = active
            item.syncPreviewAnimationState()
        }
        hover(true)
        checks["gridLoadsRealAnimation"] = pump { animated(item.previewImageView.image) }
        SteamWorkshopPreviewImageCache.shared.imageCache.removeAllObjects()
        hover(false)
        checks["evictionDuringHoverPreservesStatic"] = item.previewImageView.image === still && still != nil
        hover(true)
        checks["hoverAfterEvictionRecovers"] = pump { animated(item.previewImageView.image) }
        item.setPreviewVisible(false)
        checks["hiddenCardKeepsStatic"] = item.previewImageView.image === still && !item.previewImageView.animates
        let detail = SteamWorkshopPreviewImageContainerView(frame: NSRect(x: 0, y: 0, width: 280, height: 156))
        container.addSubview(detail)
        detail.configure(itemID: "one", previewImageURL: media, fallbackVideoURL: nil, refreshToken: 0)
        checks["detailLoadsAnimation"] = pump { animated(imageView(detail)?.image) }
        let preferences = WallpaperInterfaceSettings.shared
        preferences.update { $0.workshopPreview = .staticCover }
        checks["staticModeStopsMountedDetailAndPreservesStill"] = imageView(detail)?.image != nil
            && !animated(imageView(detail)?.image)
        preferences.update { $0.workshopPreview = .detailsOnly }
        checks["detailsOnlyRestoresCurrentMountedGIF"] = pump { animated(imageView(detail)?.image) }
        let mountedAnimation = imageView(detail)?.image
        detail.removeFromSuperview()
        container.addSubview(detail)
        var reattachmentSettled = false
        DispatchQueue.main.async { reattachmentSettled = true }
        checks["sameTurnReattachmentKeepsAnimation"] = pump { reattachmentSettled }
            && imageView(detail)?.image === mountedAnimation
        detail.removeFromSuperview()
        checks["detachingDetailsRevokesAnimation"] = pump { !animated(imageView(detail)?.image) }
        container.addSubview(detail)
        checks["remountingDetailsResumesAnimation"] = pump { animated(imageView(detail)?.image) }
        preferences.reset()
        SteamWorkshopPreviewImageCache.shared.imageCache.removeAllObjects()
        detail.configure(itemID: "one", previewImageURL: media, fallbackVideoURL: nil, refreshToken: 0)
        checks["sameDetailConfigurationNeverShowsLoading"] = placeholder(detail)?.isHidden == true
        let blackDetail = SteamWorkshopPreviewImageContainerView(frame: detail.frame)
        blackDetail.configure(itemID: "black", previewImageURL: black, fallbackVideoURL: nil, refreshToken: 0)
        checks["blackImageAcceptedByDetail"] = pump { imageView(blackDetail)?.image != nil && placeholder(blackDetail)?.isHidden == true }
        let first = SteamWorkshopPreviewState()
        let second = SteamWorkshopPreviewState()
        SteamWorkshopPreviewImageCache.shared.imageCache.removeAllObjects()
        first.configure(previewURL: media, fallbackVideoURL: nil)
        second.configure(previewURL: media, fallbackVideoURL: nil)
        first.reset()
        checks["recycledConsumerDoesNotCancelSharedLoad"] = pump { second.image != nil } && first.image == nil
        let remote = URL(string: "https://example.invalid/renamed-resource.bin?variant=one")!
        let remoteKey = steamWorkshopPreviewCacheKey(for: remote)
        let encoded = try Data(contentsOf: media)
        var diskReady = false
        SteamWorkshopPreviewImageCache.shared.loadRawDataAsync(forKey: remoteKey, loader: { encoded }) { _ in diskReady = true }
        checks["rawGIFDiskFixtureReady"] = pump { diskReady }
        SteamWorkshopPreviewImageCache.shared.imageCache.removeAllObjects()
        var cacheOnlyUpgrade: NSImage?
        steamWorkshopLoadPreviewImageCacheOnly(from: remote) { cacheOnlyUpgrade = $0 }
        checks["cacheOnlyUpgradeDecodesCachedRawData"] = pump { cacheOnlyUpgrade != nil }
        var missingRawDone = false
        var missingRawImage: NSImage?
        steamWorkshopLoadPreviewImageCacheOnly(from: URL(string: "https://example.invalid/missing-raw.gif")!) {
            missingRawImage = $0
            missingRawDone = true
        }
        checks["cacheOnlyUpgradeMissingRawKeepsNoImage"] = pump { missingRawDone } && missingRawImage == nil
        let row = SteamPopoverPreviewProbe(url: remote)
        row.load()
        checks["popoverUsesStaticDecodeForRawGIF"] = pump {
            guard let cached = steamWorkshopCachedPreviewImage(for: remote) else { return false }
            return row.thumbnailView.image === cached && !animated(cached)
        }
        let cardAfterRow = SteamWorkshopPreviewState()
        cardAfterRow.configure(previewURL: remote, fallbackVideoURL: nil)
        row.unbind()
        checks["popoverCannotPolluteSharedStaticCache"] = cardAfterRow.image != nil && !animated(cardAfterRow.image)
        let corruptLocal = root.appendingPathComponent("corrupt-preview.gif")
        try Data("invalid image bytes".utf8).write(to: corruptLocal)
        let corruptState = SteamWorkshopPreviewState()
        corruptState.configure(previewURL: corruptLocal, fallbackImageURL: remote, fallbackVideoURL: nil)
        checks["realCorruptLocalDecodesRemoteFallback"] = pump { corruptState.image != nil && corruptState.placeholder == .hidden }
        corruptState.setAnimationActive(true)
        checks["realCorruptLocalAnimatesSuccessfulRemote"] = pump { animated(corruptState.image) }
        let localVersionURL = root.appendingPathComponent("stable-preview.gif")
        try encoded.write(to: localVersionURL, options: .atomic)
        let versionState = SteamWorkshopPreviewState()
        versionState.configure(previewURL: localVersionURL, fallbackVideoURL: nil)
        checks["localVersionInitiallyLoads"] = pump { versionState.image != nil }
        let oldLocalImage = versionState.image
        let date = try FileManager.default.attributesOfItem(atPath: localVersionURL.path)[.modificationDate] as! Date
        try encoded.write(to: localVersionURL, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: localVersionURL.path)
        versionState.configure(previewURL: localVersionURL, fallbackVideoURL: nil)
        checks["realSameURLReplacedFileLoadsNewCacheEntry"] = pump { versionState.image != nil && versionState.image !== oldLocalImage }
        checks.merge(try steamPreviewStateChecks(still: still!, animation: imageView(detail)!.image!, localVersionURL: localVersionURL)) { _, new in new }
        checks.merge(steamPreviewStateSeededChecks(still: still!, animation: imageView(detail)!.image!)) { _, new in new }
        if let path = ProcessInfo.processInfo.environment["MWX_PREVIEW_PROOF_DIR"] {
            let output = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            window.setContentSize(NSSize(width: 610, height: 240))
            detail.frame = NSRect(x: 300, y: 30, width: 280, height: 156)
            container.addSubview(detail)
            container.layoutSubtreeIfNeeded()
            if let bitmap = container.bitmapImageRepForCachingDisplay(in: container.bounds) {
                container.cacheDisplay(in: container.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("preview.png"))
            }
        }
        let axCard = AppKitSteamWorkshopBrowserItem()
        let axRoot = axCard.view as! WallpaperCardInteractionView
        axCard.view.frame = NSRect(x: 0, y: 0, width: 250, height: 180)
        let axItem = SteamWorkshopBrowserItem(id: "ax-local", title: "无缩略图场景", author: "author",
            authorProfileURL: nil, authorWorkshopURL: nil, hasAdultContent: false,
            summary: "", descriptionText: "", tags: [], workshopTypeText: "Scene", ageRatingText: nil,
            genreText: nil, categoryText: nil, dependencyIDs: [], previewImageURL: nil, previewVideoURL: nil,
            previewAssetKind: .unknown, fileSizeText: nil, resolutionText: nil, postedText: nil,
            updatedText: nil, favoritesText: nil, subscriptionsText: nil, scoreText: nil,
            lifetimeFavoritesText: nil, lifetimeSubscriptionsText: nil, visibilityText: nil,
            moderationText: nil, detailFields: [], detailURL: URL(string: "https://example.invalid/item/ax-local")!)
        var originalOpens = 0, selectionActivations = 0
        func configureAX(_ context: AppKitSteamWorkshopBrowserItem.DisplayContext, source: SteamWorkshopBrowserItem? = nil,
                         allowsDetails: Bool = true, full: Bool = false, menu: (() -> NSMenu?)? = nil) {
            let action: (() -> Void)? = allowsDetails ? { originalOpens += 1 } : nil
            if full {
                axCard.configure(displayContext: context, item: source ?? axItem, downloadRecord: nil,
                    downloadProgressStore: SteamWorkshopDownloadProgressStore(), isDownloading: false,
                    isDownloaded: false, isMultiSelectMode: context == .downloads, isKeyboardFocused: false,
                    makeMenu: menu, onOpen: action, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
            } else {
                axCard.configureMetadataOnly(displayContext: context, item: source ?? axItem, downloadRecord: nil,
                    downloadProgressStore: SteamWorkshopDownloadProgressStore(), isDownloading: false,
                    isDownloaded: false, isMultiSelectMode: context == .downloads, isKeyboardFocused: false,
                    makeMenu: menu, onOpen: action, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
            }
        }
        configureAX(.downloads)
        axRoot.onAccessibilityActivate = { selectionActivations += 1; return true }
        var passiveStatesActivate = true
        for state in [SteamWorkshopPreviewPlaceholderView.State.loading, .retrying, .unavailable] {
            axCard.previewPlaceholderView.setState(state)
            axCard.view.layoutSubtreeIfNeeded()
            passiveStatesActivate = axRoot.accessibilityPerformPress() && passiveStatesActivate
            let label = axCard.previewPlaceholderView.subviews.compactMap { $0 as? NSTextField }.first
            checks["thumbnailPlaceholderUsesTextOnly-\(state)"] = label?.stringValue == (state == .unavailable ? String(localized: "No Thumbnail") : String(localized: "Loading"))
                && axCard.previewPlaceholderView.subviews.allSatisfy { !($0 is NSProgressIndicator) }
        }
        checks["actualSteamPlaceholderStatesUseSharedAXSelectionInsteadOfProviderDetails"] = passiveStatesActivate
            && selectionActivations == 3 && originalOpens == 0
        container.addSubview(axCard.view)
        let samePlaceholder = axCard.previewPlaceholderView
        for (phase, appearance) in [NSAppearance.Name.darkAqua, .aqua, .darkAqua].enumerated() {
            window.appearance = NSAppearance(named: appearance)!
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            let background = samePlaceholder.subviews.first
            var expected: NSColor?
            samePlaceholder.effectiveAppearance.performAsCurrentDrawingAppearance {
                expected = NSColor.windowBackgroundColor.withAlphaComponent(0.72).usingColorSpace(.deviceRGB)
            }
            let actual = background?.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.deviceRGB) }
            let matches: Bool
            if let actual, let expected {
                let lhs = [actual.redComponent, actual.greenComponent, actual.blueComponent, actual.alphaComponent]
                let rhs = [expected.redComponent, expected.greenComponent, expected.blueComponent, expected.alphaComponent]
                matches = zip(lhs, rhs).allSatisfy { abs($0.0 - $0.1) <= 1 / 255 }
            } else { matches = false }
            let key = "steamPlaceholderBackgroundTracksNative\(appearance.rawValue)Phase\(phase)WithoutChangingItsState"
            checks[key] = matches && !samePlaceholder.isHidden
                && samePlaceholder.subviews.compactMap { $0 as? NSTextField }.first?.stringValue == String(localized: "No Thumbnail")
                && samePlaceholder.subviews.allSatisfy { !($0 is NSProgressIndicator) }
                && samePlaceholder === axCard.previewPlaceholderView
        }
        axCard.view.removeFromSuperview()
        axRoot.onAccessibilityActivate = { false }
        checks["revokedSharedSteamAXActionNeverFallsThroughToOldProviderOpen"] = !axRoot.accessibilityPerformPress() && originalOpens == 0
        axCard.prepareForReuse()
        checks["reusedUnconfiguredSteamCardDoesNotClaimSuccessfulAXPress"] = !axRoot.accessibilityPerformPress() && originalOpens == 0
        configureAX(.browser)
        checks["remoteSteamBrowserRetainsItsOriginalAXOpenAfterLocalReuse"] = axRoot.accessibilityPerformPress() && originalOpens == 1
        let remoteDetails = axRoot.accessibilityCustomActions()!.first { $0.name == String(localized: "View Details") }!
        checks["configuredSteamDetailsCustomActionExecutesItsOriginalAction"] = remoteDetails.handler?() == true && originalOpens == 2
        configureAX(.downloads)
        checks["heldSteamDetailsCustomActionCannotCrossDisplayContext"] = remoteDetails.handler?() == false && originalOpens == 2
        configureAX(.browser)
        let sameContextDetails = axRoot.accessibilityCustomActions()!.first { $0.name == String(localized: "View Details") }!
        var otherJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(axItem)) as! [String: Any]
        otherJSON["id"] = "ax-other"; otherJSON["title"] = "另一张壁纸"
        let otherItem = try JSONDecoder().decode(SteamWorkshopBrowserItem.self, from: JSONSerialization.data(withJSONObject: otherJSON))
        configureAX(.browser, source: otherItem)
        checks["heldSteamDetailsCustomActionCannotRedirectToReusedSource"] = sameContextDetails.handler?() == false && originalOpens == 2
        let priorDetails = axRoot.accessibilityCustomActions()!.first { $0.name == String(localized: "View Details") }!
        axCard.prepareForReuse()
        checks["retiredRemoteSteamAXPressHasNoActionAndReportsFalse"] = !axRoot.accessibilityPerformPress() && originalOpens == 2
        checks["retiredSteamCustomActionsAreRemovedAndHeldHandlerReportsFalse"] = (axRoot.accessibilityCustomActions() ?? []).isEmpty
            && priorDetails.handler?() == false && originalOpens == 2
        configureAX(.downloads, allowsDetails: false)
        checks["pickerMetadataOnlySteamCardWithoutInspectorDoesNotExposeNoOpDetails"] = (axRoot.accessibilityCustomActions() ?? []).isEmpty
            && !axRoot.accessibilityPerformPress() && originalOpens == 2
        configureAX(.downloads, allowsDetails: false, full: true)
        checks["fullSteamCardConfigurationAlsoOmitsAbsentDetails"] = (axRoot.accessibilityCustomActions() ?? []).isEmpty
            && !axRoot.accessibilityPerformPress() && originalOpens == 2
        configureAX(.browser, full: true)
        let fullDetails = axRoot.accessibilityCustomActions()!.first { $0.name == String(localized: "View Details") }!
        checks["fullSteamBrowserKeepsWorkingDetailsAlongsideItsOriginalPrimaryAction"] = fullDetails.handler?() == true
            && axRoot.accessibilityPerformPress() && originalOpens == 4
        let menuEvent = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let organizationMenu = NSMenu()
        organizationMenu.addItem(NSMenuItem(title: "添加到列表…", action: nil, keyEquivalent: ""))
        var menuRequests = 0
        configureAX(.browser, full: true, menu: { menuRequests += 1; return organizationMenu })
        checks["steamCardRootContextMenuUsesTheInjectedBrowserMenu"] = axRoot.menu(for: menuEvent) === organizationMenu && menuRequests == 1
        configureAX(.browser, menu: { menuRequests += 1; return nil })
        let menuAction = axRoot.accessibilityCustomActions()!.first { $0.name == String(localized: "Artwork Actions Menu") }!
        checks["steamAXMenuUsesCurrentInjectedFactoryWithoutFallingBackToSourceOnlyMenu"] = menuAction.handler?() == false && menuRequests == 2
        configureAX(.browser, source: otherItem, menu: { menuRequests += 1; return nil })
        checks["heldSteamAXMenuCannotOpenReusedBrowserCardsOrganizationMenu"] = menuAction.handler?() == false && menuRequests == 2
        axCard.prepareForReuse()
        checks["steamReuseRevokesInjectedContextMenuAndHeldAXMenuHandler"] = menuAction.handler?() == false && menuRequests == 2
        let actionCard = AppKitSteamWorkshopBrowserItem(); _ = actionCard.view
        var downloads: [String] = [], openings: [String] = [], cancellations: [String] = []
        func bindActions(_ source: SteamWorkshopBrowserItem, _ label: String,
                         context: AppKitSteamWorkshopBrowserItem.DisplayContext = .browser, downloading: Bool = false) {
            actionCard.configureMetadataOnly(displayContext: context, item: source, downloadRecord: nil,
                downloadProgressStore: SteamWorkshopDownloadProgressStore(), isDownloading: downloading,
                isDownloaded: false, isKeyboardFocused: false, onOpen: { openings.append(label) },
                onDownload: { downloads.append(label) }, onSetAsWallpaper: {}, onCancelDownload: { cancellations.append(label) })
        }
        bindActions(axItem, "A")
        let heldAPlay = actionCard.controlBar.onPlay, heldAInspect = actionCard.controlBar.onInspect
        bindActions(otherItem, "B"); heldAPlay?(); heldAInspect?()
        checks["retainedSteamBarActionsCannotRedirectToReusedB"] = heldAPlay != nil && heldAInspect != nil && downloads.isEmpty && openings.isEmpty
        actionCard.controlBar.playButton.performClick(nil); actionCard.controlBar.detailButton.performClick(nil)
        checks["reboundSteamNativeBarDeliversBothCurrentActionsOnce"] = downloads == ["B"] && openings == ["B"]
        bindActions(otherItem, "B echo")
        actionCard.controlBar.playButton.performClick(nil); actionCard.controlBar.detailButton.performClick(nil)
        checks["sameSteamIDMetadataEchoRebindsBothCurrentCallbacks"] = downloads == ["B", "B echo"] && openings == downloads
        let heldDownload = actionCard.controlBar.onPlay
        bindActions(otherItem, "B pending", downloading: true); heldDownload?()
        checks["heldSteamDownloadCannotChangeItsMeaningToCancel"] = downloads == ["B", "B echo"] && cancellations.isEmpty
        actionCard.controlBar.playButton.performClick(nil)
        checks["currentSteamCancelStillDeliversItsOriginalActionOnce"] = cancellations == ["B pending"]
        let heldBrowserPlay = actionCard.controlBar.onPlay, heldBrowserInspect = actionCard.controlBar.onInspect
        bindActions(otherItem, "B local", context: .downloads); heldBrowserPlay?(); heldBrowserInspect?()
        checks["retainedSteamBarActionsCannotCrossDisplayContext"] = downloads == ["B", "B echo"]
            && openings == downloads && cancellations == ["B pending"]
        actionCard.controlBar.playButton.performClick(nil); actionCard.controlBar.detailButton.performClick(nil)
        checks["currentSteamLocalBarKeepsBothNativeActions"] = downloads == ["B", "B echo", "B local"] && openings == downloads
        let heldLocalPlay = actionCard.controlBar.onPlay, heldLocalInspect = actionCard.controlBar.onInspect
        actionCard.prepareForReuse(); heldLocalPlay?(); heldLocalInspect?()
        checks["steamReuseRejectsRetainedBothBarActions"] = downloads == ["B", "B echo", "B local"]
            && openings == downloads && cancellations == ["B pending"]
        let readyCard = AppKitSteamWorkshopBrowserItem(); _ = readyCard.view
        var applied = 0, stopped = 0, obsoletePrimary = 0
        readyCard.configureMetadataOnly(displayContext: .downloads, item: axItem, downloadRecord: nil,
            downloadProgressStore: SteamWorkshopDownloadProgressStore(), isDownloading: false, isDownloaded: true,
            isKeyboardFocused: false, organization: .init(isFavorite: false, canFavorite: false,
                isSwitching: true, canPlay: false), onOpen: {}, onDownload: {},
            onSetAsWallpaper: { obsoletePrimary += 1 }, onCancelDownload: {})
        checks["readySteamPendingCardDisablesItsPrimaryButton"] = !readyCard.controlBar.playButton.isEnabled
        func readyActions(playing: Bool) -> AppKitSteamWorkshopBrowserItem.OrganizationPresentation {
            .init(isFavorite: false, canFavorite: false, onPrimary: {
                if playing { stopped += 1 } else { applied += 1 }
            })
        }
        readyCard.applyOrganizationState(readyActions(playing: false), isPlaying: false,
            isMultiSelectMode: false, isKeyboardFocused: true)
        readyCard.controlBar.playButton.performClick(nil)
        checks["readySteamPendingCompletionUsesCurrentApplyWithoutMetadataReload"] = applied == 1 && obsoletePrimary == 0
        let retainedApply = readyCard.controlBar.onPlay
        readyCard.applyOrganizationState(readyActions(playing: true), isPlaying: true,
            isMultiSelectMode: false, isKeyboardFocused: true)
        retainedApply?(); readyCard.controlBar.playButton.performClick(nil)
        checks["readySteamPlayToStopRebindsAndRejectsRetainedApply"] = applied == 1 && stopped == 1 && obsoletePrimary == 0
        readyCard.applyOrganizationState(readyActions(playing: false), isPlaying: false,
            isMultiSelectMode: false, isKeyboardFocused: true)
        readyCard.controlBar.playButton.performClick(nil)
        checks["readySteamCanPlayAgainAfterStopWithoutRecreatingTheCard"] = applied == 2 && stopped == 1 && obsoletePrimary == 0
        window.orderOut(nil)
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
