#!/usr/bin/env python3

"""Behavior gate: download progress ticks must not restart card animations.

Every visible downloading card receives progress snapshots several times a
second. The contracts locked here (each observable at runtime, not by source
shape):

- an in-flight indeterminate bar sweep is never removed and re-added when the
  applied progress inputs are unchanged, and disappears only when the state
  actually leaves indeterminate,
- the title marquee keeps its running scroll across text-only updates
  (per-tick "12% -> 13% ..." rewrites), and across duplicate snapshot
  replays,
- a duplicate snapshot delivery (rebind replay) is a full no-op for the card.
"""

from __future__ import annotations

import pathlib
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest

from script.tests.support.native_app_harness import prepare_native_app, run_native_app


ROOT = pathlib.Path(__file__).resolve().parents[3]
UI = ROOT / "MyWallpaperX/Modules/SteamWorkshop/UI"
CORE = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core"
SHARED_UI = ROOT / "MyWallpaperX/Shared/UI"

SOURCES = [
    ROOT / "MyWallpaperX/Shared/Components/WallpaperLibraryControlStyle.swift",
    SHARED_UI / "WallpaperLibrarySheetPresentation.swift",
    ROOT / "script/tests/fixtures/shared/NativeAppHarness.swift",
    ROOT / "MyWallpaperX/Core/Thumbnails/DecodedThumbnailMemoryCache.swift",
    ROOT / "MyWallpaperX/Core/Thumbnails/GridThumbnailDecoder.swift",
    CORE / "Preview/SteamWorkshopPreviewSource.swift",
    CORE / "Preview/SteamWorkshopPreviewSelection.swift",
    SHARED_UI / "WallpaperInterfaceSettings.swift",
    SHARED_UI / "WallpaperGridScrollView.swift",
    UI / "AppKitSteamWorkshopBrowserItem.swift",
    UI / "AppKitSteamWorkshopBrowserItem+Presentation.swift",
    ROOT / "MyWallpaperX/Shared/Components/WallpaperCardInteractionView.swift",
    ROOT / "MyWallpaperX/Shared/Components/WallpaperCardSupportViews.swift",
    ROOT / "MyWallpaperX/Shared/Components/WallpaperCardControlsView.swift",
    UI / "SteamWorkshopPreviewPlaceholderView.swift",
    UI / "SteamWorkshopPreviewState.swift",
    CORE / "Preview/SteamWorkshopPreviewImageSupport.swift",
    CORE / "Preview/SteamWorkshopPreviewRequestCoordinator.swift",
    CORE / "SteamWorkshopModels.swift",
    ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopDownloadRecord+Web.swift",
    CORE / "Downloads/SteamWorkshopDownloadProgress.swift",
    CORE / "Preview/SteamWorkshopDownloadThumbnailPipeline.swift",
    SHARED_UI / "UIInteractionAnimation.swift",
    SHARED_UI / "AppearanceAwareContainerView.swift",
    SHARED_UI / "NSViewExtensions.swift",
    ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailCache.swift",
]
SOURCES.append(ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift")

SUPPORT = r'''
import AppKit
import Combine
import Foundation

final class SteamWorkshopService {
    var navigationVersion = 0
    static let shared = SteamWorkshopService()
    let steamAuth = SteamAuthProbe()
    let steamSubscriptions = SteamSubscriptionsProbe()
    @Published var source: Int = 0
    @MainActor let downloadProgressStore = SteamWorkshopDownloadProgressStore()
    var loginPrompts = 0
    func presentSteamLoginForUserAction(context: String) { loginPrompts += 1 }
    func latestDownloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { nil }
    func isDownloading(itemID: String) -> Bool { false }
    // f140ee42 让卡片解析"下载失败意图"文案（真实实现 +DownloadFiltering.swift），
    // 本 fixture 编译整份 BrowserItem，需要同名入口保持无操作。
    func failedDownloadIntentMessage(for id: String) -> String? { nil }
    func isDownloaded(itemID: String) -> Bool { false }
    func isRecordCurrentlyPlaying(_ record: SteamWorkshopDownloadRecord) -> Bool { false }
    var launchPendingID: String?
    func isLaunchPending(_ id: String) -> Bool { launchPendingID == id }
}

final class SteamAuthProbe {
    var isOnline = false
}

enum SteamSubscriptionProbeState: Equatable {
    case unknown
    case known(Bool)
    case loading
    case writing
    case reconciling
}

final class SteamSubscriptionsProbe {
    @Published var states: [String: SteamSubscriptionProbeState] = [:]
    func state(for id: String) -> SteamSubscriptionProbeState { states[id] ?? .known(false) }
    var toggles: [String] = []
    var refreshes: [String] = []
    func toggle(_ id: String) { toggles.append(id) }
    func refresh(_ id: String) { refreshes.append(id) }
}

enum SteamWorkshopItemMenu {
    static func make(item: SteamWorkshopBrowserItem, service: SteamWorkshopService, navigationVersion: Int? = nil) -> NSMenu {
        NSMenu()
    }
}

enum PlaybackCommand { case stop }
enum PlaybackEngineTarget { case scene, video }
final class PlaybackCommandMultiplexer {
    static let shared = PlaybackCommandMultiplexer()
    func dispatch(_ command: PlaybackCommand, to target: PlaybackEngineTarget) {}
}

// Mirror of the Web/Core validation enum referenced by the shared models.
enum SteamWorkshopWebDependencyStatus: Equatable, Codable {
    case none
    case available(itemID: String)
    case missing(itemID: String)
}
'''

HARNESS = r'''
import AppKit
import Foundation

private final class ProgressProbeWindow: NSWindow {
    var probePointer = NSPoint(x: -10_000, y: -10_000)
    override var mouseLocationOutsideOfEventStream: NSPoint { probePointer }
}

@main struct Harness {
    @MainActor static func main() {
        initializeNativeAppHarness()
        let window = ProgressProbeWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 260),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.setFrameOrigin(NSPoint(x: 14_000, y: 14_000))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 260))
        window.contentView = container
        window.orderFrontRegardless()

        // -- GlassBar: an unchanged indeterminate sweep is never restarted --
        let bar = WallpaperCardGlassBarView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        container.addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        bar.setProgressAnimationVisible(true)
        bar.applyProgress(style: .downloading, fraction: nil, indeterminate: true, animated: false)
        guard let firstSweep = bar.activeIndeterminateAnimation else {
            fputs("expected a running indeterminate sweep\n", stderr)
            exit(1)
        }
        bar.applyProgress(style: .downloading, fraction: nil, indeterminate: true, animated: false)
        bar.setProgressAnimationVisible(true)
        precondition(bar.activeIndeterminateAnimation === firstSweep, "unchanged progress inputs restarted the sweep")
        bar.applyProgress(style: .downloading, fraction: 0.5, indeterminate: false, animated: false)
        precondition(bar.activeIndeterminateAnimation == nil, "determinate progress must stop the sweep")
        bar.applyProgress(style: .downloading, fraction: nil, indeterminate: true, animated: false)
        guard let secondSweep = bar.activeIndeterminateAnimation, secondSweep !== firstSweep else {
            fputs("re-entering indeterminate must start a fresh sweep\n", stderr)
            exit(1)
        }

        // -- Card: marquee keeps scrolling across text-only progress ticks --
        let item = SteamWorkshopBrowserItem(
            id: "probe-item",
            title: "Probe Wallpaper",
            author: "Probe Author",
            authorProfileURL: nil,
            authorWorkshopURL: nil,
            hasAdultContent: false,
            summary: "",
            descriptionText: "",
            tags: [],
            workshopTypeText: nil,
            ageRatingText: nil,
            genreText: nil,
            categoryText: nil,
            dependencyIDs: [],
            previewImageURL: nil,
            previewVideoURL: nil,
            previewAssetKind: .unknown,
            fileSizeText: "100 MB",
            resolutionText: nil,
            postedText: nil,
            updatedText: nil,
            favoritesText: nil,
            subscriptionsText: nil,
            scoreText: nil,
            lifetimeFavoritesText: nil,
            lifetimeSubscriptionsText: nil,
            visibilityText: nil,
            moderationText: nil,
            detailFields: [],
            detailURL: URL(fileURLWithPath: "/tmp/mwx-probe-detail")
        )
        let card = AppKitSteamWorkshopBrowserItem()
        card.view.frame = NSRect(x: 30, y: 40, width: 250, height: 180)
        container.addSubview(card.view)
        card.setPreviewVisible(true)
        card.view.layoutSubtreeIfNeeded()

        let store = SteamWorkshopDownloadProgressStore()
        var cancelledTransfers = 0
        func configureCard() {
            card.configure(
                displayContext: .downloads,
                item: item,
                downloadRecord: nil,
                downloadProgressStore: store,
                isDownloading: true,
                isDownloaded: false,
                isKeyboardFocused: false,
                onOpen: {},
                onDownload: {},
                onSetAsWallpaper: {},
                onCancelDownload: { cancelledTransfers += 1 }
            )
        }
        configureCard()
        store.begin(itemID: "probe-item", jobKey: "job-1", attempt: 1)

        func accessibilityValue() -> String {
            (card.controlBar.playButton.accessibilityValue() as? String) ?? ""
        }
        precondition(card.controlBar.primaryState == .cancelDownload && card.controlBar.playButton.isEnabled,
            "an active transfer must show its cancel command")
        card.controlBar.playButton.performClick(nil)
        precondition(cancelledTransfers == 1 && card.controlBar.playButton.accessibilityLabel()?.contains("Cancel Download") == true,
            "the pending shared button must dispatch the original transfer cancellation once")
        // Long byte strings keep the marquee text wider than its row so the
        // scroll is actually running.
        precondition(store.receiveHelperEvent(
            itemID: "probe-item", jobKey: "job-1", attempt: 1, sequence: 1,
            stage: "chunks", totalBytes: 1_234_567_890, verifiedBytes: 123_456_789
        ), "the first transferring tick must be accepted")
        precondition(accessibilityValue().contains("10%"),
                     "the card must surface the 10% status text")
        guard let marqueeAt10 = card.controlBar.titleView.activeMarqueeAnimation else {
            fputs("expected a running marquee on a visible transferring card\n", stderr)
            exit(1)
        }
        precondition(store.receiveHelperEvent(
            itemID: "probe-item", jobKey: "job-1", attempt: 1, sequence: 2,
            stage: "chunks", totalBytes: 1_234_567_890, verifiedBytes: 246_913_578
        ), "the second transferring tick must be accepted")
        precondition(accessibilityValue().contains("20%"),
                     "the card must surface the 20% status text")
        precondition(card.controlBar.titleView.activeMarqueeAnimation === marqueeAt10,
                     "a text-only progress tick restarted the marquee scroll")

        // A rebind replays the stored snapshot; the duplicate delivery is a
        // full no-op for the card (the marquee animation survives untouched).
        configureCard()
        precondition(card.controlBar.titleView.activeMarqueeAnimation === marqueeAt10,
                     "a duplicate snapshot delivery disturbed the marquee")

        card.setPreviewVisible(false)
        precondition(card.controlBar.titleView.activeMarqueeAnimation == nil
                     && card.controlBar.glass.activeIndeterminateAnimation == nil,
                     "the original display lifecycle must revoke both repeating animations")
        configureCard()
        precondition(card.controlBar.titleView.activeMarqueeAnimation == nil,
                     "offscreen metadata/progress replay must not revive title animation")
        card.setPreviewVisible(true)
        precondition(card.controlBar.titleView.activeMarqueeAnimation != nil,
                     "ready display demand must resume the retained title without reconfiguration")

        // Determinate completion leaves the sweep stopped.
        _ = store.receiveHelperEvent(
            itemID: "probe-item", jobKey: "job-1", attempt: 1, sequence: 3,
            stage: "chunks", totalBytes: 1_234_567_890, verifiedBytes: 1_234_567_890
        )
        precondition(card.controlBar.glass.activeIndeterminateAnimation == nil,
                     "a determinate card must not run the indeterminate sweep")

        store.markSaving(itemID: item.id, jobKey: "job-1")
        card.isHovering = false
        card.configure(displayContext: .browser, item: item, downloadRecord: nil,
            downloadProgressStore: store, isDownloading: false, isDownloaded: false,
            isMultiSelectMode: true, isKeyboardFocused: true, onOpen: {},
            onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
        precondition(card.currentBarVisibility && card.controlBar.superview != nil,
            "multi-select keeps the browser saving bar after the job leaves the running state")
        precondition(!card.controlBar.playButton.isEnabled && !card.controlBar.detailButton.isEnabled,
            "remaining progress controls must not expose single-item commands in range mode")
        store.clear(itemID: item.id, jobKey: "job-1")
        precondition(!card.currentBarVisibility && card.controlBar.superview == nil,
            "completing the browser saving stage removes its bar without changing the selection")
        func installedRecord(_ type: SteamWorkshopDownloadContentType, dependencyID: String? = nil) -> SteamWorkshopDownloadRecord {
            SteamWorkshopDownloadRecord(id: item.id, title: item.title, description: "", tags: [],
            folderURL: URL(fileURLWithPath: "/fixture"), projectFileURL: nil, ownEntryHTMLURL: nil,
            dependencyHostEntryHTMLURL: nil, dependencyHostFolderURL: nil, entryHTMLURL: nil,
            resolvedWebRootURL: nil, previewURL: nil, sourceVideoURL: nil, exportedVideoURL: nil,
            updatedAt: Date(), sizeText: "100 MB", status: .ready, browserItem: item,
            contentType: type, dependencyItemID: dependencyID,
            dependencyStatus: dependencyID.map { .missing(itemID: $0) } ?? .none)
        }
        let ready = installedRecord(.scene)
        let service = SteamWorkshopService.shared
        var openedDetails = 0
        func launchCard(playing: Bool = false, multiSelect: Bool = false) {
            card.configure(displayContext: .downloads, isPlaying: playing, item: item,
                downloadRecord: ready, downloadProgressStore: store, isDownloading: false, isDownloaded: true,
                isMultiSelectMode: multiSelect, isKeyboardFocused: false,
                onOpen: { openedDetails += 1 }, onDownload: {}, onSetAsWallpaper: { service.launchPendingID = item.id }, onCancelDownload: {})
            card.isHovering = false
            card.applyHoverStyle(animated: false)
        }
        launchCard()
        card.viewDidLayout()
        func assertSymbolSize(_ image: NSImage?, named name: String) {
            let metrics = WallpaperCardBarMetrics(cardWidth: card.cardView.bounds.width)
            let config = NSImage.SymbolConfiguration(pointSize: max(11, metrics.iconButtonSize * 0.56), weight: .medium)
            let expected = NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
            precondition(image?.size == expected.size, "same-size state update lost its symbol configuration: \(name)")
        }
        assertSymbolSize(card.controlBar.playButton.image, named: "play.fill")
        let firstTracking = card.view.trackingAreas.first
        precondition(firstTracking != nil, "card tracking identity control must be nonempty")
        card.viewDidLayout()
        precondition(firstTracking === card.view.trackingAreas.first, "unchanged layout must preserve card tracking")
        precondition(!card.currentBarVisibility, "an idle ready download keeps its hover-only bar")
        card.controlBar.playButton.performClick(nil)
        precondition(service.launchPendingID == item.id, "the play button must enter the pending launch")
        launchCard()
        assertSymbolSize(card.controlBar.playButton.image, named: "hourglass")
        precondition(card.currentBarVisibility, "pending launch must pin the bar before playback starts")
        precondition(card.controlBar.playButton.accessibilityLabel()?.contains("Switching wallpaper") == true,
                     "pending keeps the launch badge; stop styling still waits for playback")
        card.cardView.effectiveAppearance.performAsCurrentDrawingAppearance {
            func rgba(_ color: NSColor?) -> String {
                guard let rgb = color?.usingColorSpace(.deviceRGB) else { return "nil" }
                return "\(rgb.redComponent),\(rgb.greenComponent),\(rgb.blueComponent),\(rgb.alphaComponent)"
            }
            FileHandle.standardError.write(Data(("SteamPending enabled=\(card.controlBar.playButton.isEnabled) orgPending=\(String(describing: card.organizationPresentation?.isSwitching)) barVisible=\(card.currentBarVisibility) appearance=\(card.cardView.effectiveAppearance.name.rawValue) tint=\(String(describing: card.controlBar.playButton.contentTintColor)) actualRGBA=\(rgba(card.controlBar.playButton.contentTintColor)) labelRGBA=\(rgba(.labelColor))\n").utf8))
        }
        precondition(!card.controlBar.playButton.isEnabled && card.controlBar.playButton.contentTintColor == .labelColor,
                     "pending launch must disable a repeated native primary click and retain a readable native label color")
        launchCard(multiSelect: true)
        precondition(!card.currentBarVisibility, "multi-select still suppresses the bar")
        service.launchPendingID = "another-record"
        launchCard()
        precondition(!card.currentBarVisibility, "another card's launch must not pin this bar")
        service.launchPendingID = nil
        launchCard(playing: true)
        assertSymbolSize(card.controlBar.playButton.image, named: "stop.fill")
        precondition(card.currentBarVisibility, "successful playback must keep the existing persistent bar")
        launchCard()
        precondition(!card.currentBarVisibility, "failed/cancelled launch returns to the original idle behavior")
        assertSymbolSize(card.controlBar.playButton.image, named: "play.fill")
        card.configure(displayContext: .browser, item: item, downloadRecord: nil,
            downloadProgressStore: store, isDownloading: false, isDownloaded: false,
            isKeyboardFocused: false, onOpen: {}, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
        card.viewDidLayout()
        var browserDetails = 0
        card.configure(displayContext: .browser, item: item, downloadRecord: nil,
            downloadProgressStore: store, isDownloading: false, isDownloaded: false,
            isKeyboardFocused: false, onOpen: { browserDetails += 1 }, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
        service.steamSubscriptions.states[item.id] = .known(true)
        assertSymbolSize(card.controlBar.detailButton.image, named: "exclamationmark.circle")
        card.controlBar.detailButton.performClick(nil)
        precondition(browserDetails == 1 && card.controlBar.detailButton.accessibilityLabel() == "Detailed Information"
            && service.steamSubscriptions.toggles.isEmpty && service.steamSubscriptions.refreshes.isEmpty,
            "the fixed detail control must not borrow account membership actions")
        card.isHovering = false
        card.applyHoverStyle(animated: false)
        var queuedCancels = 0
        card.configure(displayContext: .browser, item: item, downloadRecord: nil,
            downloadProgressStore: store, isDownloading: false, isDownloaded: false, isKeyboardFocused: false,
            onOpen: {}, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: { queuedCancels += 1 })
        precondition(!card.currentBarVisibility, "an idle card does not pin its controls")
        card.setQueuedForDownload(true)
        precondition(card.currentBarState == .queued && card.currentBarVisibility && card.controlBar.superview === card.view
            && card.controlBar.primaryState == .switching && card.controlBar.playButton.isEnabled,
            "queue membership alone pins the bar and shows the hourglass")
        assertSymbolSize(card.controlBar.playButton.image, named: "hourglass")
        card.controlBar.playButton.performClick(nil)
        precondition(queuedCancels == 1, "the button dispatches queue cancellation")
        card.setQueuedForDownload(false)
        precondition(!card.currentBarVisibility && card.controlBar.primaryState == .download,
            "removal from the queue restores the ordinary download button")
        card.configure(displayContext: .browser, isPlaying: true, item: item, downloadRecord: ready,
            downloadProgressStore: store, isDownloading: false, isQueued: true, isDownloaded: true, isKeyboardFocused: false,
            organization: .init(isFavorite: false, canFavorite: false, canPlay: true, canDownload: false, canCancel: false),
            onOpen: {}, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: { queuedCancels += 1 })
        precondition(card.currentBarState == .queued && card.controlBar.primaryState == .switching && card.controlBar.playButton.isEnabled,
            "the initial queued state also applies to an installed and playing wallpaper with a queued update")
        card.controlBar.playButton.performClick(nil)
        precondition(queuedCancels == 2, "installed wallpaper actions cannot replace queue cancellation")
        card.setQueuedForDownload(false)
        precondition(card.currentBarState == .ready && card.controlBar.primaryState == .playing,
            "a canceled update restores the installed wallpaper's play state")
        var remoteFavorites = 0, remotePrimaries = 0, remoteDetails = 0
        card.configure(displayContext: .browser, isPlaying: true, item: item, downloadRecord: ready,
            downloadProgressStore: store, isDownloading: false, isDownloaded: true, isKeyboardFocused: false,
            organization: .init(isFavorite: true, canFavorite: true, canPlay: true, canDownload: false, canCancel: false,
                onFavorite: { remoteFavorites += 1 }, onPrimary: { remotePrimaries += 1 }),
            onOpen: { remoteDetails += 1 }, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
        assertSymbolSize(card.controlBar.detailButton.image, named: "exclamationmark.circle")
        assertSymbolSize(card.controlBar.playButton.image, named: "stop.fill")
        card.controlBar.detailButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(remoteFavorites == 0 && remotePrimaries == 1 && remoteDetails == 1 && service.steamSubscriptions.toggles.isEmpty
                     && service.steamSubscriptions.refreshes.isEmpty, "downloaded browser details/primary must not consume menu favorite or account actions")
        var dependencyOpens = 0
        card.configure(displayContext: .browser, item: item, downloadRecord: installedRecord(.web, dependencyID: "42"),
            downloadProgressStore: store, isDownloading: false, isDownloaded: true, isKeyboardFocused: false,
            onOpen: { remoteDetails += 1 }, onDownload: {}, onSetAsWallpaper: { dependencyOpens += 1 }, onCancelDownload: {})
        card.controlBar.playButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(dependencyOpens == 2 && remoteDetails == 1, "dependency requests use the explicit open command on every click")
        service.steamAuth.isOnline = false
        var localFavorites = 0, localStops = 0, localDetails = 0
        func organizationCard(canFavorite: Bool, canPlay: Bool, canInspect: Bool = true, multiSelect: Bool = false) {
            card.configure(displayContext: .downloads, isPlaying: true, item: item, downloadRecord: ready,
                downloadProgressStore: store, isDownloading: false, isDownloaded: true,
                isMultiSelectMode: multiSelect, isKeyboardFocused: false,
                organization: .init(isFavorite: true, canFavorite: canFavorite, canPlay: canPlay,
                    canDownload: false, canCancel: false, onFavorite: { localFavorites += 1 },
                    onPrimary: { localStops += 1 }),
                onOpen: canInspect ? { localDetails += 1 } : nil, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
        }
        organizationCard(canFavorite: true, canPlay: true)
        card.controlBar.detailButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(localFavorites == 0 && localStops == 1 && localDetails == 1,
                     "details and stop must use their current-content commands without consuming menu favorites")
        precondition(card.controlBar.detailButton.accessibilityLabel() == "Detailed Information",
                     "details must never advertise Steam account subscription: \(String(describing: card.controlBar.detailButton.accessibilityLabel()))")
        organizationCard(canFavorite: false, canPlay: false, canInspect: false)
        card.controlBar.detailButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(!card.controlBar.detailButton.isEnabled && !card.controlBar.playButton.isEnabled
                     && localFavorites == 0 && localStops == 1 && localDetails == 1, "revoked source capabilities must disable both real controls")
        organizationCard(canFavorite: true, canPlay: true)
        precondition(!card.controlBar.detailButton.isHidden && card.controlBar.detailButton.isEnabled && card.controlBar.playButton.isEnabled,
                     "restored source callbacks must re-enable the original two controls")
        card.applyOrganizationState(.init(isFavorite: false, canFavorite: true,
            onFavorite: { localFavorites += 1 }, onPrimary: { localStops += 1 }),
            isPlaying: false, isMultiSelectMode: false, isKeyboardFocused: true)
        precondition(card.controlBar.detailButton.accessibilityLabel() == "Detailed Information"
                     && card.controlBar.playButton.accessibilityLabel() == String(localized: "Set as Wallpaper: \(item.title)"),
                     "state-only organization updates must reach the original native controls")
        card.applyOrganizationState(.init(isFavorite: false, canFavorite: true, isSwitching: true,
            canPlay: true, onPrimary: { localStops += 1 }),
            isPlaying: true, isMultiSelectMode: false, isKeyboardFocused: false)
        assertSymbolSize(card.controlBar.playButton.image, named: "hourglass")
        card.controlBar.playButton.performClick(nil)
        precondition(card.currentBarVisibility && !card.controlBar.playButton.isEnabled && localStops == 1,
                     "Core pending must override old Stop and disable the real primary even before capability echo")
        service.launchPendingID = item.id
        card.applyOrganizationState(.init(isFavorite: false, canFavorite: true,
            onPrimary: { localStops += 1 }), isPlaying: true, isMultiSelectMode: false, isKeyboardFocused: false)
        assertSymbolSize(card.controlBar.playButton.image, named: "stop.fill")
        precondition(card.controlBar.playButton.isEnabled && card.currentBarVisibility && card.controlBar.playButton.contentTintColor == .controlAccentColor,
                     "the Core organization receipt must supersede the stale source launch badge")
        service.launchPendingID = nil
        organizationCard(canFavorite: true, canPlay: true, multiSelect: true)
        card.controlBar.detailButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(localFavorites == 0 && localStops == 1 && localDetails == 1, "multiselect must reject detached organization actions")
        card.prepareForReuse()
        card.controlBar.detailButton.performClick(nil); card.controlBar.playButton.performClick(nil)
        precondition(localFavorites == 0 && localStops == 1 && localDetails == 1, "reuse must revoke old organization callbacks")
        card.setPreviewVisible(true)
        launchCard()

        // Retired per-button tracking identity is covered by real hit regions,
        // target/action delivery and disabled -> enabled transitions instead.
        if !CommandLine.arguments.contains("--cli-only") {
        let proof = CommandLine.arguments.dropFirst().first
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        var buttonFrames: [String: [[CGFloat]]] = [:]
        func capture(_ name: String) {
            guard let proof else { return }
            card.view.layoutSubtreeIfNeeded()
            let bitmap = card.view.bitmapImageRepForCachingDisplay(in: card.view.bounds)!
            card.view.cacheDisplay(in: card.view.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: proof.appendingPathComponent(name + ".png"))
        }
        NSApp.activate(ignoringOtherApps: true)
        let activeDeadline = Date().addingTimeInterval(2)
        while !NSApp.isActive, Date() < activeDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        precondition(NSApp.isActive && window.isVisible, "native button hit tests need a visible active App")
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for width: CGFloat in [200, 280, 380] {
                card.view.frame.size = NSSize(width: width, height: 220)
                launchCard()
                window.probePointer = card.view.convert(NSPoint(x: card.view.bounds.midX, y: card.view.bounds.midY), to: nil)
                card.isHovering = true
                card.applyHoverStyle(animated: false)
                card.viewDidLayout()
                let buttons = [card.controlBar.detailButton, card.controlBar.playButton]
                precondition(card.controlBar.glass.subviews.compactMap { $0 as? NSButton }.count == 2, "the actual Steam bar must contain exactly two native controls")
                let frames = buttons.map(\.frame)
                for button in buttons {
                    precondition(button.target === card.controlBar && button.action != nil, "native button keeps its actual command owner")
                    precondition(button.frame.width >= 20 && button.frame.height >= 20
                        && card.controlBar.glass.bounds.contains(button.frame), "button hit frame stays inside overlay after resize")
                    for point in [NSPoint(x: 1, y: 1), NSPoint(x: button.bounds.midX, y: button.bounds.midY),
                                  NSPoint(x: button.bounds.maxX - 1, y: button.bounds.maxY - 1)] {
                        let hit = card.view.hitTest(button.convert(point, to: card.view.superview))
                        if hit !== button && hit?.isDescendant(of: button) != true {
                            fputs("hit diagnostic: dark=\(dark) width=\(width) button=\(button.frame) point=\(point) hit=\(String(describing: hit)) bar=\(card.controlBar.frame) visibility=\(card.currentBarVisibility) alpha=\(card.controlBar.alphaValue)\n", stderr)
                        }
                        precondition(hit === button || hit?.isDescendant(of: button) == true,
                            "button's full rectangle must retain the action, not open the card")
                    }
                }
                card.viewDidLayout()
                precondition(buttons.map(\.frame) == frames, "repeated layout must not move native button targets")
                let beforeDetails = openedDetails
                card.controlBar.detailButton.performClick(nil)
                precondition(openedDetails == beforeDetails + 1, "download detail button opens exactly once")
                service.launchPendingID = nil
                card.controlBar.playButton.performClick(nil)
                precondition(service.launchPendingID == item.id, "native status button preserves play command")
                service.launchPendingID = nil
                let name = "card-\(dark ? "dark" : "light")-\(Int(width))"
                buttonFrames[name] = frames.map { [$0.minX, $0.minY, $0.width, $0.height] }
                capture(name)
            }
            card.configure(displayContext: .browser, item: item, downloadRecord: nil,
                downloadProgressStore: store, isDownloading: false, isDownloaded: false,
                isKeyboardFocused: false, onOpen: {}, onDownload: {}, onSetAsWallpaper: {}, onCancelDownload: {})
            card.isHovering = true
            card.applyHoverStyle(animated: false)
            for state: SteamSubscriptionProbeState in [.known(true), .loading, .known(false)] {
                service.steamSubscriptions.states[item.id] = state
                card.viewDidLayout()
                precondition(card.controlBar.detailButton.isEnabled, "account membership must not disable an explicit detail action")
                let before = service.loginPrompts
                card.controlBar.detailButton.performClick(nil)
                precondition(service.loginPrompts == before,
                    "the fixed detail control cannot submit account login or subscription work")
                capture("details-\(dark ? "dark" : "light")-\(state)")
            }
        }
        if let proof {
            try! JSONSerialization.data(withJSONObject: buttonFrames, options: [.prettyPrinted, .sortedKeys])
                .write(to: proof.appendingPathComponent("button-frames.json"))
        }
        }
        print("Steam download card progress diffing PASS")
    }
}
'''


class SteamDownloadCardProgressDiffTests(unittest.TestCase):
    def test_progress_ticks_never_restart_card_animations(self) -> None:
        with tempfile.TemporaryDirectory(
            prefix="mwx-steam-progress-diff-", dir="/private/tmp"
        ) as directory:
            root = pathlib.Path(directory)
            support = root / "Support.swift"
            harness = root / "Harness.swift"
            binary = prepare_native_app(root, "ProgressDiffProbe")
            support.write_text(SUPPORT, encoding="utf-8")
            harness.write_text(HARNESS, encoding="utf-8")
            identities = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in SOURCES}
            frozen = root / "sources"
            frozen.mkdir()
            for path in SOURCES:
                shutil.copy2(path, frozen / path.name)
            compilation = subprocess.run(
                [
                    "xcrun",
                    "swiftc",
                    "-parse-as-library",
                    str(support),
                    *map(str, [frozen / path.name for path in SOURCES]),
                    str(harness),
                    "-o",
                    str(binary),
                ],
                cwd=ROOT,
                capture_output=True,
                text=True,
                timeout=240,
            )
            self.assertEqual((compilation.returncode, identities), (0, {
                str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in SOURCES
            }), compilation.stderr)
            run = subprocess.run(
                # Literal command head; the probe binary is a tempdir
                # artifact of the compilation above, never external input.
                ["/usr/bin/env", str(binary), "--cli-only"],
                cwd=ROOT,
                env=dict(os.environ, HOME=str(root / "home"), CFFIXED_USER_HOME=str(root / "home")),
                capture_output=True,
                text=True,
                timeout=60,
            )
            if destination := os.environ.get("MWX_STEAM_NATIVE_BUTTON_PROOF_DIR"):
                target = pathlib.Path(destination)
                target.mkdir(parents=True, exist_ok=True)
                (target / "source-inputs.json").write_text(json.dumps(identities, indent=2))
                (target / "compile.log").write_text(compilation.stdout + compilation.stderr)
                (target / "runtime.log").write_text(run.stdout + run.stderr)
            self.assertEqual(run.returncode, 0, run.stderr or run.stdout)
            self.assertIn("PASS", run.stdout)
            destination = os.environ.get("MWX_STEAM_NATIVE_BUTTON_PROOF_DIR")
            if destination:
                pathlib.Path(destination).mkdir(parents=True, exist_ok=True)
            native = run_native_app(binary, [destination] if destination else [], timeout=60)
            if destination:
                (pathlib.Path(destination) / "native-runtime.log").write_text(native.stdout + native.stderr)
            self.assertEqual(native.launch_returncode, 0, native.stdout + native.stderr)
            self.assertIn("Steam download card progress diffing PASS", native.stdout, native.stderr)


if __name__ == "__main__":
    unittest.main()
