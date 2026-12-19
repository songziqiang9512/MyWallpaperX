import AppKit
import Foundation
import QuartzCore

/// Owns requests and the single visible-session decision. Playback state lives
/// entirely in SceneDesktopWallpaperSession, including candidate and drain roles.
final class SceneDesktopWallpaperHost {
#if DEBUG
    nonisolated struct DebugSnapshot {
        let surfaceCount: Int
        let windowNumbers: [Int]
        let sessionID: UUID?
        let requestID: UUID?
        let sceneTime: TimeInterval
        let committedFrameIndex: UInt64?
        let committedGeneration: UInt64?
        let committedTopologyRevision: UInt64?
        let committedDestroyedLayerIDs: [Int]
        let surfacesByDisplay: [CGDirectDisplayID: DebugSurfaceSnapshot]
        let spriteAnimationLayerIDsByDisplay: [CGDirectDisplayID: [Int]]
        let isPlaybackPaused: Bool
        let isFrameDriverActive: Bool
    }

    nonisolated struct DebugSurfaceSnapshot: Encodable {
        let surfaceIdentity: String
        let viewIdentity: String
        let rendererTextureRegistryIdentity: String
        let graphRuntimeIdentity: String?
        let windowNumber: Int
        let windowFrame: [Double]
        let viewBounds: [Double]
        let drawableSize: [Double]
        let contentsScale: Double
        let targetFrame: [Double]?
        let simulationFrameIndex: UInt64?
        let dynamicGeneration: UInt64?
        let sceneTime: TimeInterval?
        let topologyRevision: UInt64?
        let destroyedLayerIDs: [Int]
        let spriteTimes: [Int: Float]
        let particleStateIdentity: String?
        let particleLayers: [SceneParticlePlaybackState.DebugLayerSnapshot]

        static func rectangle(_ frame: CGRect) -> [Double] {
            [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]
        }
    }

#endif
    var nextSceneScriptGeneration: UInt64 = 0
    let launchPreparationQueue = DispatchQueue(
        label: "com.mywallpaperx.scene-launch-preparation",
        qos: .userInitiated
    )
    var pendingLaunchCompletion: (@MainActor (Result<SceneRuntimeModel, Error>) -> Void)?
    var launchCancellation: SceneWallpaperLaunchCancellation?
    var nextLaunchRequestGeneration: UInt64 = 0
    var launchState: SceneWallpaperLaunchState?
    let textureDecodeCacheBudget: SceneTextureDecodeCacheBudget
    var activeSession: SceneDesktopWallpaperSession?
    var candidateSession: SceneDesktopWallpaperSession?
    var retiringSessions: [ObjectIdentifier: SceneDesktopWallpaperSession] = [:]
    var candidateDeadline: DispatchWorkItem?
    var candidateCompletion: ((Result<Void, Error>) -> Void)?
    /// The daemon requests admission after every candidate GPU surface is ready.
    /// Direct DEBUG hosts leave this nil and preserve their local transaction.
    var candidatePreparedHandler: ((UUID, SceneRenderPreparation) -> Void)?
    var requestResourcesReleasedHandler: ((UUID, Bool) -> Void)?
    var displayQualityChangedHandler: (() -> Void)?
    var candidatePromotion: (requestID: UUID, promote: () -> Void)?
    var unconfirmedPromotion: (requestID: UUID, previous: SceneDesktopWallpaperSession?)?
    var presentationDeadline: DispatchWorkItem?
    var screenTopology: [SceneScreenTopology] = [] {
        didSet {
            let limit = SceneScreenTopology.cadenceLimit(for: screenTopology)
            guard limit != displayCadenceLimit else { return }
            displayCadenceLimit = limit
            applyAnimationFrameRate(animationFrameRate)
        }
    }
    private var displayCadenceLimit = SceneScreenTopology.conservativeCadenceLimit
    private(set) var animationFrameRate: AnimationFrameRate
    private(set) var sceneRenderQuality = SceneRenderQuality()
    private(set) var fitsCanvas = false
    var pendingPresentation = ScenePlaybackPresentation()
    private var playbackPaused = false
#if DEBUG
    private var debugPointerOverride: SceneSurfacePointerInput?
    private var debugDropDynamicValuesFrameIndex: UInt64?
#endif
    var activeRecordID: String? { activeSession?.activeRecordID }
    var isPlaybackActive: Bool { activeSession?.isPlaybackActive == true }

    init(quality: PlaybackQualityPreference = .current) {
        animationFrameRate = quality.animationFrameRate
        textureDecodeCacheBudget = .init(
            maximumBytes: (quality.keepsLegacySceneDecodeLimit ? 512 : 1_024) * 1_024 * 1_024
        )
    }

    func applyAnimationFrameRate(_ frameRate: AnimationFrameRate) {
        animationFrameRate = frameRate
        activeSession?.applyAnimationFrameRate(frameRate, displayLimit: displayCadenceLimit)
        candidateSession?.applyAnimationFrameRate(frameRate, displayLimit: displayCadenceLimit)
    }

    func applySceneRenderQuality(_ quality: SceneRenderQuality) {
        guard quality != sceneRenderQuality else { return }
        sceneRenderQuality = quality
        activeSession?.applySceneRenderQuality(quality)
        candidateSession?.applySceneRenderQuality(quality)
    }

    func setCanvasFit(_ fits: Bool) {
        fitsCanvas = fits
        if unconfirmedPromotion == nil { activeSession?.fitsCanvas = fits }
    }

    func updatePresentation(_ presentation: ScenePlaybackPresentation, requestID: UUID) {
        // A candidate's first-frame proof is for its original geometry. Apply
        // edits received after surface installation when the transfer commits.
        if unconfirmedPromotion?.requestID == requestID ||
            (launchState?.requestID == requestID && launchState?.isInProgress == true) {
            pendingPresentation = presentation
            return
        }
        for session in [activeSession, unconfirmedPromotion?.previous].compactMap({ $0 })
        where session.launchRequestID == requestID {
            session.presentation = presentation
        }
    }

    func applyDisplayConfiguration(_ topology: [SceneScreenTopology]) {
        guard topology != screenTopology else { return }
        let geometryChanged = !SceneScreenTopology.hasSameGeometry(topology, screenTopology)
        screenTopology = topology
        guard geometryChanged else { return }
        if let promotion = unconfirmedPromotion { cancelCandidate(requestID: promotion.requestID) }
        cancelPendingLaunch()
        activeSession?.applyDisplayConfiguration(topology)
    }

    func setPlaybackPaused(_ paused: Bool) {
        playbackPaused = paused
        activeSession?.setPlaybackPaused(paused)
        candidateSession?.setPlaybackPaused(paused)
    }

    func setMasterVolume(_ volume: Double) {
        activeSession?.setMasterVolume(volume)
        candidateSession?.setMasterVolume(volume)
        unconfirmedPromotion?.previous?.setMasterVolume(volume)
    }

    func setMuted(_ muted: Bool) {
        if let activeSession {
            activeSession.soundPlaybackRegistry?.setMuted(muted || !activeSession.isOutputActive)
        }
        // The candidate has no audible output until promotion.
    }

    /// Handoff activity is independent of user/system pause. Keep the frozen
    /// frame visible while revoking audio, input and media subscription.
    func setOutputActive(_ active: Bool, requestID: UUID) -> Bool {
        let sessions = [activeSession, candidateSession, unconfirmedPromotion?.previous].compactMap { $0 }
        guard let session = sessions.first(where: { $0.launchRequestID == requestID }) else { return false }
        session.setOutputActive(active, playbackPaused: playbackPaused)
        reconcileAudioDemand()
        return true
    }

    func outputWindows(requestID: UUID) -> [NSWindow] {
        let sessions = [activeSession, candidateSession, unconfirmedPromotion?.previous].compactMap { $0 }
            + Array(retiringSessions.values)
        return sessions.filter { $0.launchRequestID == requestID }.flatMap {
            Array($0.surfaces.values) + Array($0.retiringSurfaces.values)
        }.map(\.window)
    }

    @discardableResult
    func applyUserPropertyValues(_ values: [String: SceneUserPropertyValue], changedPropertyKeys: Set<String>, recordID: String?) -> Bool {
        // A prepared context freezes authored properties. A live edit of that
        // record restarts preparation from the client's complete latest intent.
        if !changedPropertyKeys.isEmpty, launchState?.isInProgress == true,
           launchState?.recordID == recordID {
            cancelPendingLaunch(recordID: recordID)
            return false
        }
        return sessionForCommittedPropertyUpdate(recordID: recordID)?.applyUserPropertyValues(
            values, changedPropertyKeys: changedPropertyKeys, recordID: recordID) ?? false
    }

    /// Until real presentation is confirmed, the parent still edits the
    /// previous Scene. A same-record edit invalidates the frozen replacement.
    func sessionForCommittedPropertyUpdate(recordID: String?) -> SceneDesktopWallpaperSession? {
        guard let promotion = unconfirmedPromotion, let previous = promotion.previous,
              previous.activeRecordID == recordID else { return activeSession }
        if activeSession?.activeRecordID == recordID {
            cancelCandidate(requestID: promotion.requestID)
            return activeSession
        }
        return previous
    }

    @discardableResult
    func applyUserPropertyValue(_ value: SceneUserPropertyValue, forPropertyKey key: String, recordID: String?) -> Bool {
        applyUserPropertyValues([key: value], changedPropertyKeys: [key], recordID: recordID)
    }

    func applyUserTextureUpdate(
        _ update: ScenePlaybackTextureUpdate,
        resolvedURLs: [String: URL],
        completion: @escaping @MainActor (ScenePlaybackTextureUpdateOutcome) -> Void
    ) {
        guard launchState?.isInProgress != true || launchState?.recordID != update.recordID,
              let session = sessionForCommittedPropertyUpdate(recordID: update.recordID),
              session.activeRecordID == update.recordID else {
            completion(.unavailable)
            return
        }
        session.applyUserTextureUpdate(update, resolvedURLs: resolvedURLs, completion: completion)
    }
#if DEBUG
    func refreshPerformanceResourceGauges() -> [String: UInt64] {
        // Sample all roles at the daemon's 1 Hz cadence, never per frame.
        var sampledSessions = Set<ObjectIdentifier>()
        var sampledSurfaces = Set<ObjectIdentifier>()
        var metalBytes: UInt64?
        var poolBytes: UInt64 = 0
        func sample(_ session: SceneDesktopWallpaperSession?) -> UInt64 {
            guard let session, sampledSessions.insert(ObjectIdentifier(session)).inserted else { return 0 }
            for surface in Array(session.surfaces.values) + Array(session.retiringSurfaces.values)
            where sampledSurfaces.insert(ObjectIdentifier(surface)).inserted {
                if metalBytes == nil {
                    metalBytes = UInt64(clamping: surface.metalView.renderer.device.currentAllocatedSize)
                }
                poolBytes += UInt64(clamping: surface.metalView.renderTargetResidentByteCost)
            }
            return 1
        }
        // During promotion a nested native callback can observe one session in
        // two roles. Each observer counts physical owners once, active first.
        let active = sample(activeSession)
        let candidate = sample(candidateSession)
        let standby = sample(unconfirmedPromotion?.previous)
        let retiring = retiringSessions.values.reduce(UInt64(0)) { $0 + sample($1) }
        let hub = ScenePerformanceCounterHub.shared
        hub.set(.gpuAllocatedBytes, metalBytes ?? 0)
        hub.set(.renderTargetPoolBytes, poolBytes)
        let budget = SceneResourceBudget.shared.snapshot
        hub.set(.sceneResidentBytes, UInt64(budget.residentBytes))
        hub.set(.sceneResourceAdmissionRejections, UInt64(budget.rejectionCount))
        // No drawable/surface is not a zero-valued Metal observation. Keep
        // the legacy gauge intact and omit only the new measured field.
        var residency = [
            "sceneResidentBytes": UInt64(budget.residentBytes),
            "sceneDecodedBytes": UInt64(budget.decodedBytes),
            "renderTargetPoolBytes": poolBytes,
            "admissionRejections": UInt64(budget.rejectionCount),
            "activeSessions": active,
            "candidateSessions": candidate,
            "standbySessions": standby,
            "retiringSessions": retiring
        ]
        residency["metalDeviceAllocatedBytes"] = metalBytes
        return residency
    }
#endif
    func stop() {
        rollbackUnconfirmedPromotion()
        cancelPendingLaunch()
        if let activeSession {
            self.activeSession = nil
            retire(activeSession)
        }
        reconcileAudioDemand()
    }

    func configure(_ session: SceneDesktopWallpaperSession) {
        session.applyAnimationFrameRate(animationFrameRate, displayLimit: displayCadenceLimit)
        session.applySceneRenderQuality(sceneRenderQuality)
        session.fitsCanvas = fitsCanvas
        session.screenTopology = screenTopology
        session.setPlaybackPaused(playbackPaused)
#if DEBUG
        session.debugPointerOverride = debugPointerOverride
        session.debugDropDynamicValuesFrameIndex = debugDropDynamicValuesFrameIndex
#endif
        session.onAudioDemandChanged = { [weak self] in self?.reconcileAudioDemand() }
        if displayQualityChangedHandler != nil {
            session.onDisplayQualityChanged = { [weak self, weak session] in
                guard let self, let session, self.activeSession === session else { return }
                self.displayQualityChangedHandler?()
            }
        }
    }
#if DEBUG
    func debugSnapshot(captureSurfaceState: Bool = false) -> DebugSnapshot {
        activeSession?.debugSnapshot(captureSurfaceState: captureSurfaceState) ?? .init(
            surfaceCount: 0, windowNumbers: [], sessionID: nil, requestID: nil, sceneTime: 0,
            committedFrameIndex: nil, committedGeneration: nil, committedTopologyRevision: nil,
            committedDestroyedLayerIDs: [], surfacesByDisplay: [:], spriteAnimationLayerIDsByDisplay: [:],
            isPlaybackPaused: playbackPaused, isFrameDriverActive: false)
    }
    func requestDebugSnapshot(windowNumber: Int, reason: String, outputDirectory: URL,
                              kind: SceneDebugFrameCapture.RequestClass = .required) -> SceneDebugFrameCapture.Admission {
        guard let activeSession else {
            SceneDebugFrameCapture.reportRejected(reason: reason, stage: "session-lookup")
            return .rejected("session-lookup")
        }
        return activeSession.requestDebugSnapshot(windowNumber: windowNumber, reason: reason, outputDirectory: outputDirectory, kind: kind)
    }
    func debugParticleLoadReportLines() -> [String] { activeSession?.debugParticleLoadReportLines() ?? [] }
    func setDebugPointerOverride(_ input: SceneSurfacePointerInput?) {
        debugPointerOverride = input
        activeSession?.setDebugPointerOverride(input)
    }
    func debugResizeSurfaces(scale: CGFloat) -> Bool { activeSession?.debugResizeSurfaces(scale: scale) ?? false }
    func debugRetainSurfaces(_ count: Int) -> Bool {
        guard let session = activeSession, session.debugRetainSurfaces(count) else { return false }
        screenTopology = session.screenTopology
        return true
    }
    func debugSelectSurfaces(indices: [Int]) -> Bool {
        guard let session = activeSession, session.debugSelectSurfaces(indices: indices) else { return false }
        screenTopology = session.screenTopology
        return true
    }
    func debugInvalidateResolvedMaterialRuntimes(reason: SceneGraphExecutionResetReason) -> Bool {
        activeSession?.debugInvalidateResolvedMaterialRuntimes(reason: reason) ?? false
    }
    func setDebugDropDynamicValuesFrameIndex(_ frameIndex: UInt64?) -> Bool {
        guard Self.usesDebugEvidenceWindow else { return false }
        debugDropDynamicValuesFrameIndex = frameIndex
        _ = activeSession?.setDebugDropDynamicValuesFrameIndex(frameIndex)
        return true
    }
#endif
    nonisolated static var usesDebugEvidenceWindow: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-evidence-dir")
#else
        false
#endif
    }

    static let usesBackgroundEvidenceWindow: Bool = {
#if DEBUG
        return usesDebugEvidenceWindow
            && ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-background")
#else
        return false
#endif
    }()

    /// Execution observations are the heavy evidence instrument: they build a
    /// full `SceneGraphExecutionObservation` and SHA-256 graph mapping per
    /// successful effect every frame. They stay strictly opt-in for the debug
    /// evidence window, and a debug performance-only run may additionally
    /// disable them so staged CPU can be measured without the instrument. The
    /// per-stage performance telemetry does not depend on this switch.
    static var usesExecutionObservationCapture: Bool {
#if DEBUG
        usesDebugEvidenceWindow
            && !ProcessInfo.processInfo.arguments.contains(
                "--mwx-debug-scene-no-execution-observations"
            )
#else
        false
#endif
    }

}
