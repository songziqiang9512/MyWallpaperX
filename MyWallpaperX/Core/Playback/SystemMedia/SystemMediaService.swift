import AppKit
import Foundation

/// The main App is the single system-song producer for Scene and Web.
/// Platform reads never run on the frame queue or launch another application.
@MainActor
final class SystemMediaService {
    static let shared = SystemMediaService()

    private enum ActiveSource { case none, appleMusic, system }
    private enum MusicSelection: Equatable {
        case fallback
        case selected(String)
    }

    private let inbox: SystemMediaSnapshotStore
    private let queue = DispatchQueue(label: "com.mywallpaperx.scene-player-media", qos: .utility)
    private let prepareWebArtwork: @Sendable (Data) -> String?
    private struct Subscription {
        let lease = UUID()
        let needsMedia: Bool
        let needsWebArtwork: Bool
        let receive: (SystemMediaSnapshot) -> Void
    }
    private var subscriptions: [UUID: Subscription] = [:]
    private var hasMediaDemand: Bool { subscriptions.values.contains { $0.needsMedia } }
    private var needsWebArtwork: Bool { subscriptions.values.contains { $0.needsWebArtwork } }
    private(set) var currentSnapshot: SystemMediaSnapshot
    private var webThumbnail: String?
    private var preparedArtworkGeneration: UInt64?
    private var webArtworkDemandRevision: UInt64 = 0
    nonisolated private final class WebArtworkInput: Sendable {
        let bytes: Data
        init(_ bytes: Data) { self.bytes = bytes }
    }
    private var webArtworkInput: WebArtworkInput?
    private var sessionGeneration: UInt64 = 0
    private var timer: Timer?
    private var preferenceObserver: NSObjectProtocol?
    private var activeSource = ActiveSource.none
    private var epoch: UInt64 = 0
    private var selectionGeneration: UInt64 = 0
    private var inFlight = false
    private var targetPID: pid_t?
    private var authorizationChecked = false
    private var authorized = false
    private var musicSnapshot: SystemMusicPlayerSource.Snapshot?
#if DEBUG
    private var lastStatus: String?
#endif
    private var hasPublished = false
    private let systemSource = SystemMediaSource()
    private var systemSession: SystemMediaSource.Snapshot?
    private var systemArtworkData: Data?
    private var systemArtworkPalette: SystemMediaArtworkPalette?
    private var usesMusicFallback = false
    private var systemRetryDelay = Duration.seconds(2)
    private var systemRestartDeadline: ContinuousClock.Instant?

    private var musicSelection: MusicSelection? {
        if usesMusicFallback { return .fallback }
        guard let systemSession, systemSession.source == "com.apple.Music" else { return nil }
        return .selected(systemSession.identity)
    }

    init(inbox: SystemMediaSnapshotStore = SystemMediaSnapshotStore(),
         prepareWebArtwork: @escaping @Sendable (Data) -> String? = SystemMediaWebArtwork.dataURL(from:)) {
        self.inbox = inbox
        self.prepareWebArtwork = prepareWebArtwork
        currentSnapshot = .empty
        currentSnapshot.enabled = SceneMediaSourcePreference.isEnabled
        currentSnapshot.media = inbox.latest()
    }

    func subscribe(_ consumer: UUID, needsMedia: Bool = true, needsWebArtwork: Bool = false,
                   receive: @escaping (SystemMediaSnapshot) -> Void) {
        let hadDemand = hasMediaDemand
        let hadWebArtworkDemand = self.needsWebArtwork
        let firstSubscription = subscriptions.isEmpty
        subscriptions[consumer] = Subscription(needsMedia: needsMedia,
            needsWebArtwork: needsMedia && needsWebArtwork, receive: receive)
        let webArtworkDemandChanged = hadWebArtworkDemand != self.needsWebArtwork
        if webArtworkDemandChanged { invalidateWebArtworkDemand() }
        if preferenceObserver == nil {
            preferenceObserver = DistributedNotificationCenter.default().addObserver(
                forName: SceneMediaSourcePreference.changed, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadSource() }
            }
        }
        if firstSubscription || hadDemand != hasMediaDemand {
            reloadSource()
        } else {
            // Status-only and late listeners do not restart a live provider.
            let revision = currentSnapshot.revision
            if webArtworkDemandChanged { publishSnapshot() }
            if revision == currentSnapshot.revision { receive(currentSnapshot) }
        }
    }

    func unsubscribe(_ consumer: UUID) {
        let hadDemand = hasMediaDemand
        let hadWebArtworkDemand = needsWebArtwork
        guard subscriptions.removeValue(forKey: consumer) != nil else { return }
        let webArtworkDemandChanged = hadWebArtworkDemand != needsWebArtwork
        if webArtworkDemandChanged { invalidateWebArtworkDemand() }
        if hadDemand != hasMediaDemand { reloadSource() }
        else if webArtworkDemandChanged { publishSnapshot() }
        guard subscriptions.isEmpty else { return }
        if let preferenceObserver {
            DistributedNotificationCenter.default().removeObserver(preferenceObserver)
        }
        preferenceObserver = nil
    }

    private func reloadSource() {
        SceneMediaSourcePreference.refresh()
        epoch &+= 1
        let reloadEpoch = epoch
        timer?.invalidate()
        timer = nil
        invalidateSource()
        guard epoch == reloadEpoch else { return }
        publishSnapshot(force: true)
        // A status observer can synchronously reacquire media demand on enable.
        // Only that newer reload may install polling and bind the helper reply.
        guard epoch == reloadEpoch, hasMediaDemand, SceneMediaSourcePreference.isEnabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.25
        startSystemSource()
        poll()
    }

    private func invalidateSource() {
        systemSource.stop()
        targetPID = nil
        authorizationChecked = false
        authorized = false
        musicSnapshot = nil
        systemSession = nil
        systemArtworkData = nil
        systemArtworkPalette = nil
        usesMusicFallback = false
        resetWebArtworkPreparation()
        systemRetryDelay = .seconds(2)
        systemRestartDeadline = nil
        activeSource = .none
        clearPublishedSession()
    }

    private func startSystemSource() {
        epoch &+= 1
        let requestEpoch = epoch
        systemSource.start { [weak self] result in
            guard let self, self.epoch == requestEpoch, self.hasMediaDemand else { return }
            self.consumeSystem(result)
        }
    }

    private func scheduleSystemRestart(after failure: SystemMediaSource.Failure) {
        // helperUnavailable is a live observer's temporary unknown selection;
        // missingResource cannot recover mid-run. Only retired transports retry.
        guard failure != .helperUnavailable, failure != .missingResource else { return }
        // Count elapsed time including sleep, without letting a clock correction
        // make the next existing poll retry early or wait indefinitely.
        systemRestartDeadline = ContinuousClock.now + systemRetryDelay
        systemRetryDelay = min(.seconds(30), systemRetryDelay * 2)
    }

    private func clearPublishedSession() {
        guard hasPublished else { return }
        if inbox.clearMediaSession() {
            hasPublished = false
            publishSnapshot()
        }
    }

    private static func runningMusicPID() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
            .first(where: { !$0.isTerminated })?.processIdentifier
    }

    private func poll() {
        guard hasMediaDemand, SceneMediaSourcePreference.isEnabled else { return }
        if let deadline = systemRestartDeadline, ContinuousClock.now >= deadline {
            systemRestartDeadline = nil
            startSystemSource()
        }
        let pid = Self.runningMusicPID()
        if pid != targetPID {
            selectionGeneration &+= 1
            targetPID = pid
            authorizationChecked = false
            authorized = false
            musicSnapshot = nil
            if let systemSession { publishSystemSession(systemSession) }
            else if activeSource == .appleMusic { clearPublishedSession() }
        }
        guard let selection = musicSelection, let pid, !inFlight else { return }
        guard !authorizationChecked || authorized else { return }
        let cached = musicSnapshot
        let includeArtwork = selection == .fallback
        let requestSelectionGeneration = selectionGeneration
        let requestEpoch = epoch
        inFlight = true
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.epoch == requestEpoch && self.hasMediaDemand
                && SceneMediaSourcePreference.isEnabled && self.targetPID == pid
                && Self.runningMusicPID() == pid && self.musicSelection == selection
                && self.selectionGeneration == requestSelectionGeneration
        }
        let finish: @MainActor @Sendable (
            SystemMusicPlayerSource.AuthorizationStatus, SystemMusicPlayerSource.ReadResult?, Bool
        ) -> Void = { [weak self] authorization, result, requestedConsent in
            guard let self else { return }
            self.inFlight = false
            guard isCurrent() else { return }
            switch authorization {
            case .authorized:
                self.authorizationChecked = true
                self.authorized = true
            case .denied, .consentRequired:
                self.authorizationChecked = true
                self.authorized = false
                self.clearMusicSupplement()
#if DEBUG
                self.report("authorization-\(authorization)")
#endif
                return
            case .unavailable:
                // A failed consent attempt must not reopen a system prompt
                // on every timer tick. A preference/PID change can retry.
                if requestedConsent {
                    self.authorizationChecked = true
                    self.authorized = false
                }
                self.clearMusicSupplement()
#if DEBUG
                self.report("authorization-\(authorization)")
#endif
                return
            }
            // A system prompt can outlive the scene or user preference.
            // Re-enter through current-demand guards before starting a read.
            guard let result else { self.poll(); return }
            self.consume(result)
        }
        queue.async { [weak self] in
            let authorization = SystemMusicPlayerSource.silentAuthorization(pid: pid)
            DispatchQueue.main.async {
                // Preflight can block while demand, player or selection changes.
                // Admit both consent and reads on the current request only.
                guard let self, isCurrent() else {
                    finish(authorization, nil, false)
                    return
                }
                switch authorization {
                case .consentRequired:
                    self.queue.async {
                        let consent = SystemMusicPlayerSource.requestAuthorization(pid: pid)
                        DispatchQueue.main.async { finish(consent, nil, true) }
                    }
                case .authorized:
                    self.queue.async {
                        let result = SystemMusicPlayerSource.read(
                            pid: pid, includeArtwork: includeArtwork,
                            cachedArtworkIdentity: cached?.artworkData == nil ? nil : cached?.identity,
                            cachedArtworkData: cached?.artworkData, cachedArtworkPalette: cached?.artworkPalette
                        )
                        DispatchQueue.main.async { finish(authorization, result, false) }
                    }
                default: finish(authorization, nil, false)
                }
            }
        }
    }

    private func clearMusicSupplement() {
        musicSnapshot = nil
        if let systemSession { publishSystemSession(systemSession) }
        else { clearPublishedSession() }
    }

    private func consume(_ result: SystemMusicPlayerSource.ReadResult) {
        switch result {
        case let .snapshot(value):
            musicSnapshot = value
            if let systemSession {
                publishSystemSession(systemSession)
                return
            }
            let accepted = inbox.publishMediaSession(
                artwork: value.artworkData,
                properties: .init(title: value.title, artist: value.artist, subTitle: "",
                                  albumTitle: value.album, albumArtist: value.albumArtist, genres: "", contentType: "music"),
                playbackState: value.state.inboxValue,
                timeline: .init(position: value.position, duration: value.duration),
                primaryColor: value.artworkPalette?.primaryColor, secondaryColor: value.artworkPalette?.secondaryColor,
                tertiaryColor: value.artworkPalette?.tertiaryColor, textColor: value.artworkPalette?.textColor,
                highContrastColor: value.artworkPalette?.highContrastColor
            )
            if accepted {
                activeSource = .appleMusic
                hasPublished = true
                publishSnapshot()
#if DEBUG
                report("published")
#endif
            } else {
                clearMusicSupplement()
#if DEBUG
                report("apple-invalid-session")
#endif
            }
        case .noSession:
            clearMusicSupplement()
#if DEBUG
            report("apple-no-session")
#endif
#if DEBUG
        case let .failure(failure):
            clearMusicSupplement()
            report("apple-unavailable-\(failure)")
#else
        case .failure:
            clearMusicSupplement()
#endif
        }
    }

#if DEBUG
    private func report(_ status: String) {
        guard lastStatus != status else { return }
        lastStatus = status
        let source: String
        switch activeSource {
        case .appleMusic: source = "apple-music"
        case .system: source = "system"
        case .none: source = "none"
        }
        NSLog("MWX shared media source: source=%@ status=%@", source, status)
    }
#endif

    private func publishSystemSession(_ value: SystemMediaSource.Snapshot) {
        // The two APIs have unrelated opaque track IDs. Supplement metadata only
        // when its nonempty title, artist and album agree; never substitute the
        // system's track, transport state or cover using this comparison.
        let supplement = musicSnapshot.flatMap { music in
            value.source == "com.apple.Music" && !music.title.isEmpty
                && value.title == music.title && value.artist == music.artist && value.album == music.album ? music : nil
        }
        let accepted = inbox.publishMediaSession(
            artwork: systemArtworkData,
            properties: .init(title: value.title ?? "", artist: value.artist ?? "", subTitle: "",
                              albumTitle: value.album ?? "", albumArtist: supplement?.albumArtist ?? "",
                              genres: "", contentType: supplement == nil ? "" : "music"),
            playbackState: value.playbackState ?? 0,
            timeline: .init(position: value.position ?? 0, duration: value.duration ?? 0),
            primaryColor: systemArtworkPalette?.primaryColor, secondaryColor: systemArtworkPalette?.secondaryColor,
            tertiaryColor: systemArtworkPalette?.tertiaryColor, textColor: systemArtworkPalette?.textColor,
            highContrastColor: systemArtworkPalette?.highContrastColor
        )
        activeSource = .system
        if accepted {
            hasPublished = true
            publishSnapshot()
#if DEBUG
            report(value.artworkFailure == nil ? "published" : "published-without-artwork")
#endif
        } else {
            clearPublishedSession()
#if DEBUG
            report("invalid-session")
#endif
        }
    }

    private func consumeSystem(_ result: SystemMediaSource.Result) {
        let oldSelection = musicSelection
        switch result {
        case let .snapshot(value):
            let sameTrack = systemSession?.source == value.source && systemSession?.identity == value.identity
            if !sameTrack { musicSnapshot = nil }
            systemArtworkData = value.artworkChanged ? value.artworkData : (sameTrack ? systemArtworkData : nil)
            systemArtworkPalette = value.artworkChanged ? value.artworkPalette : (sameTrack ? systemArtworkPalette : nil)
            systemSession = value
            usesMusicFallback = false
            systemRetryDelay = .seconds(2)
            publishSystemSession(value)
        case .noSession, .unavailable:
            let resultEpoch = epoch
            systemSession = nil
            systemArtworkData = nil
            systemArtworkPalette = nil
            musicSnapshot = nil
            clearPublishedSession()
            // A clear can synchronously turn over the source. Its old result
            // must not install a retry or Music fallback for the new helper.
            guard epoch == resultEpoch else { return }
            activeSource = .system
            usesMusicFallback = false
            if case let .unavailable(failure) = result {
                // An unknown system selection is not permission to show an old
                // Music track. Public fallback is only for builds without the
                // system backend, not transient query or transport failures.
                usesMusicFallback = failure == .missingResource
#if DEBUG
                report("unavailable-\(failure)")
#endif
                scheduleSystemRestart(after: failure)
            } else {
                systemRetryDelay = .seconds(2)
#if DEBUG
                report("no-session")
#endif
            }
        }
        if musicSelection != oldSelection {
            selectionGeneration &+= 1
            poll()
        }
    }

    private func publishSnapshot(force: Bool = false) {
        let media = inbox.latest()
        let sourceID: String?
        let sessionID: String?
        if hasPublished, activeSource == .system {
            sourceID = systemSession?.source
            sessionID = systemSession?.identity
        } else if hasPublished, activeSource == .appleMusic {
            sourceID = "com.apple.Music"
            sessionID = musicSnapshot?.identity
        } else {
            sourceID = nil
            sessionID = nil
        }
        if currentSnapshot.sourceID != sourceID || currentSnapshot.sessionID != sessionID {
            sessionGeneration &+= 1
        }
        if needsWebArtwork && preparedArtworkGeneration != media.generation {
            resetWebArtworkPreparation()
            preparedArtworkGeneration = media.generation
            if let artwork = media.current {
                let requestEpoch = epoch
                let generation = media.generation
                let demandRevision = webArtworkDemandRevision
                let prepare = prepareWebArtwork
                let input = WebArtworkInput(artwork)
                webArtworkInput = input
                // A queued closure does not own superseded input. Only a
                // worker already admitted to ImageIO may keep reading it.
                queue.async { [weak self, weak input] in
                    guard let input else { return }
                    let thumbnail = prepare(input.bytes)
                    DispatchQueue.main.async {
                        guard let self, self.epoch == requestEpoch,
                              self.inbox.latest().generation == generation,
                              self.needsWebArtwork,
                              self.webArtworkDemandRevision == demandRevision else { return }
                        self.webArtworkInput = nil
                        self.webThumbnail = thumbnail
                        self.publishSnapshot()
                    }
                }
            }
        }
        var next = SystemMediaSnapshot(
            enabled: SceneMediaSourcePreference.isEnabled, epoch: epoch,
            revision: currentSnapshot.revision, sourceID: sourceID,
            sessionID: sessionID, sessionGeneration: sessionGeneration,
            media: media, webThumbnail: webThumbnail
        )
        guard force || next != currentSnapshot else { return }
        next.revision &+= 1
        currentSnapshot = next
        // A callback may retire or replace another subscription synchronously.
        for (id, subscription) in Array(subscriptions) {
            guard currentSnapshot.revision == next.revision else { break }
            guard subscriptions[id]?.lease == subscription.lease else { continue }
            subscription.receive(next)
        }
    }

    private func invalidateWebArtworkDemand() {
        webArtworkDemandRevision &+= 1
        resetWebArtworkPreparation()
    }

    private func resetWebArtworkPreparation() {
        webArtworkInput = nil
        preparedArtworkGeneration = nil
        webThumbnail = nil
    }
}
