import AppKit

/// Controlled completions exercise source identity and temporal counterexamples,
/// while the companion AppKit harness uses real encoded images and cache IO.
@MainActor func steamPreviewStateChecks(still: NSImage, animation: NSImage, localVersionURL: URL) throws -> [String: Bool] {
    let a = URL(string: "https://example.invalid/renamed-a.gif")!
    let b = URL(string: "https://example.invalid/renamed-b.gif")!
    var images: [(URL, (NSImage?) -> Void)] = []
    var animations: [(NSImage?) -> Void] = []
    var videos: [(NSImage?) -> Void] = []
    var invalidations = 0
    let state = SteamWorkshopPreviewState(loaders: .init(
        image: { url, _, _, done in images.append((url, done)) }, animation: { _, _, done in animations.append(done) },
        video: { _, done in videos.append(done) }, retryDelay: { _ in nil }, invalidate: { _ in invalidations += 1 }))
    var checks: [String: Bool] = [:]
    let ugc = URL(string: "https://Images.SteamUserContent.com/ugc/12/cover/?size=256")!
    let sameAsset = URL(string: "https://images.steamusercontent.com/ugc/12/cover?size=800")!
    checks["ugcVariantsShareTheRawPreviewKey"] = [ugc, sameAsset].allSatisfy {
        steamWorkshopPreviewCacheKey(for: $0) == "steam-preview:images.steamusercontent.com/ugc/12/cover"
    }
    let otherHost = URL(string: "https://example.invalid/ugc/12/cover?size=256")!
    let otherPath = URL(string: "https://images.steamusercontent.com/image/12/cover?size=256")!
    checks["otherPreviewKeysKeepTheFullURL"] = [otherHost, otherPath].allSatisfy {
        steamWorkshopPreviewCacheKey(for: $0) == "steam-preview:\($0.absoluteString)"
    }
    var pendingVisibility: [(SteamWorkshopPreviewLoadCancellation, (NSImage?) -> Void)] = []
    let visibility = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, cancellation, done in pendingVisibility.append((cancellation, done)) },
        animation: { _, _, done in done(nil) }, video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in }))
    visibility.configure(previewURL: a, fallbackVideoURL: nil)
    visibility.setImageDemandActive(false)
    checks["offscreenPendingStillReleasesOnlyItsConsumer"] = pendingVisibility.count == 1 && pendingVisibility[0].0.cancelled
    visibility.configure(previewURL: b, fallbackVideoURL: nil)
    checks["hiddenConfigurationStoresIdentityWithoutStartingWork"] = pendingVisibility.count == 1
    pendingVisibility[0].1(animation)
    visibility.setImageDemandActive(true)
    checks["reshowResumesLatestUnfinishedIdentity"] = pendingVisibility.count == 2 && visibility.image == nil
    pendingVisibility[1].1(still)
    visibility.setImageDemandActive(false)
    visibility.setImageDemandActive(true)
    checks["readyStillSurvivesHideWithoutReload"] = pendingVisibility.count == 2 && visibility.image === still
    visibility.configure(previewURL: a, fallbackVideoURL: nil)
    pendingVisibility.last!.1(nil)
    let afterTerminalFailure = pendingVisibility.count
    visibility.setImageDemandActive(false)
    visibility.setImageDemandActive(true)
    checks["terminalFailureDoesNotRestartOnEveryVisibilityChange"] = pendingVisibility.count == afterTerminalFailure
        && visibility.placeholder == .unavailable

    state.setAnimationActive(true)
    state.configure(previewURL: a, fallbackVideoURL: nil)
    for _ in 0..<50 { state.configure(previewURL: a, fallbackVideoURL: nil); state.setAnimationActive(true) }
    checks["sameSourceCoalescesBeforeReady"] = images.count == 1 && animations.isEmpty
    images[0].1(still)
    for _ in 0..<50 { state.configure(previewURL: a, fallbackVideoURL: nil); state.setAnimationActive(true) }
    checks["sameSourceCoalescesWhileAnimationPending"] = images.count == 1 && animations.count == 1
    state.setAnimationActive(false)
    state.setAnimationActive(true)
    animations[0](animation)
    checks["oldHoverCannotOverwriteNewHover"] = state.image === still && !state.isAnimating
    animations[1](animation)
    checks["newHoverAcceptsOwnAnimation"] = state.image === animation && state.isAnimating
    state.setAnimationActive(false)
    checks["hoverExitImmediatelyRestoresHeldStill"] = state.image === still && state.placeholder == .hidden
    state.setAnimationActive(true)
    animations[2](nil)
    checks["animationFailureKeepsReadyStill"] = state.image === still && state.placeholder == .hidden
    state.reload()
    images.last!.1(nil)
    checks["failedExplicitRefreshKeepsStill"] = state.image === still && state.placeholder == .hidden && invalidations == 1
    let afterReload = images.count
    state.configure(previewURL: a, fallbackVideoURL: nil)
    checks["ordinaryConfigurationAfterReloadIsNoOp"] = images.count == afterReload
    state.configure(previewURL: b, fallbackVideoURL: nil)
    let staleB = images.last!.1
    checks["differentResourceClearsOldImage"] = state.image == nil && state.placeholder == .loading
    state.configure(previewURL: a, fallbackVideoURL: nil)
    staleB(animation)
    checks["previousResourceCannotPublish"] = state.image == nil
    let pendingA = images.last!.1
    state.reset()
    state.configure(previewURL: a, fallbackVideoURL: nil)
    pendingA(animation)
    checks["sameURLAfterReuseRejectsOldGeneration"] = state.image == nil
    images.last!.1(still)
    let video = URL(fileURLWithPath: "/fixture/renamed-video.mov")
    state.configure(previewURL: nil, fallbackVideoURL: video)
    state.configure(previewURL: b, fallbackVideoURL: nil)
    videos[0](animation)
    checks["lateVideoFallbackCannotPublishToNewResource"] = state.image == nil
    images.last!.1(nil)
    checks["noImageFailureShowsUnavailable"] = state.placeholder == .unavailable
    state.setAnimationActive(true)
    state.configure(previewURL: a, fallbackVideoURL: nil)
    images.last!.1(still)
    weak var releasedAnimation: NSImage?
    do {
        let temporary = NSImage(size: NSSize(width: 48, height: 48))
        releasedAnimation = temporary
        animations.last!(temporary)
    }
    checks["activeStateOwnsTemporaryAnimation"] = releasedAnimation != nil
    state.setAnimationActive(false)
    checks["hoverExitReleasesTemporaryAnimation"] = releasedAnimation == nil
    state.configure(previewURL: a, fallbackVideoURL: nil, refreshToken: 1)
    images.last!.1(nil)
    checks["refreshTokenFailureKeepsStill"] = state.image === still && state.placeholder == .hidden
    state.reset()
    checks["resetReleasesAllPresentationImages"] = state.image == nil && !state.isAnimating
    var retryImages: [(NSImage?) -> Void] = []
    let retry = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in retryImages.append(done) }, animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in 0 }, invalidate: { _ in }))
    retry.configure(previewURL: a, fallbackVideoURL: nil)
    retryImages[0](nil)
    checks["transientFailureSchedulesBoundedRetry"] = retry.placeholder == .retrying
    let retryWait = Date().addingTimeInterval(1.5)
    while retryImages.count < 2, Date() < retryWait {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    checks["scheduledRetryLoadsAgain"] = retryImages.count == 2
    if retryImages.count == 2 { retryImages[1](still) }
    checks["scheduledRetryCanRecover"] = retry.image === still && retry.placeholder == .hidden
    retry.reload()
    retryImages.last!(nil)
    retry.configure(previewURL: b, fallbackVideoURL: nil)
    let countAfterSwitch = retryImages.count
    RunLoop.main.run(until: Date().addingTimeInterval(0.7))
    checks["sourceSwitchCancelsScheduledRetry"] = retryImages.count == countAfterSwitch
    let exhausted = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in done(nil) }, animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in 120 }, invalidate: { _ in }))
    exhausted.configure(previewURL: a, fallbackVideoURL: nil)
    checks["retryBeyondBudgetEndsWithoutSpinner"] = exhausted.placeholder == .unavailable
    var candidates: [(URL, SteamWorkshopPreviewLoadCancellation, (NSImage?) -> Void)] = []
    var candidateAnimations: [URL] = []
    var fallbackImages: [(URL, (NSImage?) -> Void)] = []
    let candidateState = SteamWorkshopPreviewState(loaders: .init(
        image: { url, _, token, done in candidates.append((url, token, done)) },
        animation: { url, _, done in candidateAnimations.append(url); done(animation) },
        video: { url, done in fallbackImages.append((url, done)) }, retryDelay: { _ in nil }, invalidate: { _ in }))
    candidateState.setAnimationActive(true)
    candidateState.configure(previewURL: localVersionURL, fallbackImageURL: a, fallbackVideoURL: nil)
    candidates.last!.2(nil)
    checks["badLocalPreviewTriesRemoteBeforeVideo"] = candidates.map(\.0) == [localVersionURL, a] && fallbackImages.isEmpty
    candidates.last!.2(still)
    checks["remoteFallbackUsesItsOwnAnimation"] = candidateState.image === animation && candidateAnimations == [a]
    candidateState.setAnimationActive(false)
    checks["remoteFallbackKeepsStillAfterHover"] = candidateState.image === still && candidateState.placeholder == .hidden
    candidateState.reset()
    candidateState.configure(previewURL: localVersionURL, fallbackImageURL: a, fallbackVideoURL: nil)
    candidates.last!.2(nil)
    let staleRemote = candidates.last!
    candidateState.configure(previewURL: b, fallbackVideoURL: nil)
    staleRemote.2(still)
    checks["oldFallbackAfterItemSwitchCannotPublish"] = staleRemote.1.cancelled && candidateState.image == nil
    candidates.last!.2(nil)
    candidateState.configure(previewURL: localVersionURL, fallbackImageURL: a, fallbackVideoURL: nil)
    candidates.last!.2(nil); candidates.last!.2(nil)
    checks["badLocalAndRemoteWithoutVideoEndsUnavailable"] = candidateState.image == nil && candidateState.placeholder == .unavailable
    candidateState.configure(previewURL: localVersionURL, fallbackImageURL: a, fallbackVideoURL: video)
    candidates.last!.2(nil); candidates.last!.2(nil)
    checks["videoRunsOnlyAfterBothImagesFail"] = fallbackImages.last?.0 == video
    fallbackImages.last!.1(still)
    let otherVideo = URL(fileURLWithPath: "/fixture/other-video.mov")
    candidateState.configure(previewURL: localVersionURL, fallbackImageURL: a, fallbackVideoURL: otherVideo)
    checks["replacingSuccessfulVideoClearsItsStill"] = candidateState.image == nil
    candidates.last!.2(nil); candidates.last!.2(nil)
    let staleVideo = fallbackImages.last!.1
    candidateState.configure(previewURL: a, fallbackVideoURL: nil)
    staleVideo(animation)
    checks["oldVideoAfterFallbackReplacementCannotPublish"] = candidateState.image == nil
    candidates.last!.2(still)
    let readyLoads = candidates.count
    candidateState.configure(previewURL: a, fallbackVideoURL: video)
    checks["addingVideoDoesNotReloadReadyPrimary"] = candidateState.image === still && candidates.count == readyLoads
    candidateState.configure(previewURL: a, fallbackVideoURL: nil)
    checks["removingVideoDoesNotReloadReadyPrimary"] = candidateState.image === still && candidates.count == readyLoads

    try Data("version-one".utf8).write(to: localVersionURL, options: .atomic)
    let attributes = try FileManager.default.attributesOfItem(atPath: localVersionURL.path)
    let modification = attributes[.modificationDate] as! Date
    let firstKey = steamWorkshopLocalPreviewCacheKey(for: localVersionURL)
    candidateState.configure(previewURL: localVersionURL, fallbackVideoURL: nil)
    let staleLocal = candidates.last!
    try Data("version-two".utf8).write(to: localVersionURL, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: localVersionURL.path)
    checks["atomicSameSizeSameDateReplacementChangesKey"] = firstKey != steamWorkshopLocalPreviewCacheKey(for: localVersionURL)
    candidateState.configure(previewURL: localVersionURL, fallbackVideoURL: nil)
    staleLocal.2(animation)
    checks["sameURLNewVersionRejectsOldCallback"] = staleLocal.1.cancelled && candidateState.image == nil
    candidates.last!.2(still)
    let versionLoads = candidates.count
    candidateState.configure(previewURL: localVersionURL, fallbackVideoURL: nil)
    checks["sameLocalVersionConfigurationDoesNotReload"] = candidateState.image === still && candidates.count == versionLoads

    // Detail seed reuse: 256/512px grid still to an 800px detail. Upgrade is a
    // separate cache-only lane; the normal network image loader must not run.
    var seedNetwork = 0
    var seedUpgrades: [URL] = []
    var seedAnimations = 0
    let seedState = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in seedNetwork += 1; done(nil) },
        animation: { _, _, done in seedAnimations += 1; done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in url == a ? still : nil },
        imageUpgrade: { url, _, _, done in seedUpgrades.append(url); done(animation) }
    ), seedUpgrade: true)
    seedState.configure(previewURL: a, fallbackVideoURL: nil)
    checks["gridStillShowsOnDetailFirstFrame"] = seedState.image === animation
    checks["gridStillUpgradeUsesCacheOnlyLaneNotNetwork"] = seedNetwork == 0 && seedUpgrades == [a]

    var missingNetwork = 0
    var missingUpgrades = 0
    let missingState = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in missingNetwork += 1; done(nil) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in url == a ? still : nil },
        imageUpgrade: { _, _, _, done in missingUpgrades += 1; done(nil) }
    ), seedUpgrade: true)
    missingState.configure(previewURL: a, fallbackVideoURL: nil)
    checks["missingRawDataKeepsGridStill"] = missingState.image === still && missingState.placeholder == .hidden
    checks["missingRawDataStartsNoNetworkImage"] = missingNetwork == 0 && missingUpgrades == 1

    var fallbackNetwork = 0
    var fallbackUpgrades: [URL] = []
    let fallbackState = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in fallbackNetwork += 1; done(nil) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in url == b ? still : nil },
        imageUpgrade: { url, _, _, done in fallbackUpgrades.append(url); done(nil) }
    ), seedUpgrade: true)
    fallbackState.configure(previewURL: a, fallbackImageURL: b, fallbackVideoURL: nil)
    checks["gridFallbackStillSeedsDetail"] = fallbackState.image === still
    checks["gridFallbackUpgradeUsesTheDisplayedSource"] = fallbackNetwork == 0 && fallbackUpgrades == [b]
    seedState.setAnimationActive(true)
    checks["detailAnimationRequestIsSeparateFromStillUpgrade"] = seedAnimations == 1

    var ownerNetwork = 0
    var ownerUpgrades = 0
    var ownerSeedA = true
    let owner = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in ownerNetwork += 1; done(still) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in ownerSeedA && url == a ? still : nil },
        imageUpgrade: { _, _, _, done in ownerUpgrades += 1; done(animation) }
    ), seedUpgrade: true)
    owner.configure(previewURL: a, fallbackVideoURL: nil)
    checks["ownedStillUpgradesCacheOnly"] = owner.image === animation && ownerNetwork == 0 && ownerUpgrades == 1
    owner.configure(previewURL: a, fallbackVideoURL: nil)
    checks["ordinarySameRequestAddsNoImageRequest"] = ownerNetwork == 0 && ownerUpgrades == 1
    ownerSeedA = false
    owner.configure(previewURL: b, fallbackVideoURL: nil)
    let afterB = ownerNetwork
    owner.configure(previewURL: a, fallbackVideoURL: nil)
    checks["aBAAfterEvictionFallsBackToNormalLoad"] = ownerNetwork == afterB + 1 && ownerUpgrades == 1

    var retryNetwork = 0
    var retryUpgrades = 0
    let retryOwner = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in retryNetwork += 1; done(still) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in url == a ? still : nil },
        imageUpgrade: { _, _, _, done in retryUpgrades += 1; done(animation) }
    ), seedUpgrade: true)
    retryOwner.configure(previewURL: a, fallbackVideoURL: nil)
    retryOwner.reload()
    checks["sameSourceExplicitReloadUsesNormalLoad"] = retryNetwork == 1 && retryUpgrades == 1

    var emptyNetwork = 0
    var emptyUpgrades = 0
    let emptyOwner = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in emptyNetwork += 1; done(still) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { _ in nil },
        imageUpgrade: { _, _, _, done in emptyUpgrades += 1; done(nil) }
    ), seedUpgrade: true)
    emptyOwner.configure(previewURL: a, fallbackVideoURL: nil)
    checks["noCurrentStillUsesNormalLoad"] = emptyOwner.image === still && emptyNetwork == 1 && emptyUpgrades == 0

    var refreshNetwork = 0
    var refreshUpgrades = 0
    let refreshOwner = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in refreshNetwork += 1; done(still) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in url == a ? still : nil },
        imageUpgrade: { _, _, _, done in refreshUpgrades += 1; done(animation) }
    ), seedUpgrade: true)
    refreshOwner.configure(previewURL: a, fallbackVideoURL: nil, refreshToken: 0)
    refreshOwner.configure(previewURL: a, fallbackVideoURL: nil, refreshToken: 1)
    checks["refreshTokenChangeUsesOneNormalLoad"] = refreshNetwork == 1 && refreshUpgrades == 1

    var crossNetwork = 0
    var crossUpgrades: [URL] = []
    var crossSeedB = true
    let crossOwner = SteamWorkshopPreviewState(loaders: .init(
        image: { _, _, _, done in crossNetwork += 1; done(still) },
        animation: { _, _, done in done(nil) },
        video: { _, done in done(nil) }, retryDelay: { _ in nil }, invalidate: { _ in },
        seedImage: { url in crossSeedB && url == b ? still : nil },
        imageUpgrade: { url, _, _, done in crossUpgrades.append(url); done(nil) }
    ), seedUpgrade: true)
    crossOwner.configure(previewURL: a, fallbackVideoURL: nil, refreshToken: 0)
    let networkBeforeB = crossNetwork
    crossSeedB = true
    crossOwner.configure(previewURL: b, fallbackVideoURL: nil, refreshToken: 1)
    checks["otherItemRetryTokenDoesNotDisableBSeed"] = crossOwner.image === still
        && crossNetwork == networkBeforeB && crossUpgrades == [b]
    return checks
}
