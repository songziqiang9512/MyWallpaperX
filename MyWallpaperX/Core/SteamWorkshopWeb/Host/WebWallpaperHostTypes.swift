//
//  WebWallpaperHostTypes.swift
//  MyWallpaperX
//
//  Web 壁纸播放边界类型。
//  主 App 控制端与独立 Web 播放进程共用的执行输入和命令合同。
//

import Foundation
import AppKit
import WebKit
import CoreGraphics
import Darwin

/// Immutable authority produced by the main App's resolved binding owner.
/// A JavaScript property value never creates a grant. URLs are pinned after
/// resolving the producer's bookmark/root; consumption resolves the target again.
nonisolated struct WebWallpaperResourceGrant: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case file, directory }
    let kind: Kind
    let url: URL

    init(kind: Kind, url: URL) {
        self.kind = kind
        self.url = url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Callers normalize once at the IO boundary, then compare pinned paths.
    func allowsCanonicalURL(_ targetURL: URL, kind requestedKind: Kind? = nil) -> Bool {
        guard requestedKind != .directory || kind == .directory else { return false }
        let target = targetURL.standardizedFileURL.path
        let granted = url.standardizedFileURL.path
        return target == granted || (kind == .directory && target.hasPrefix(granted + "/"))
    }

    static func authorizedURL(_ candidate: URL, kind: Kind? = nil,
                              rootURL: URL, grants: [Self]) -> URL? {
        guard candidate.isFileURL else { return nil }
        let target = candidate.resolvingSymlinksInPath().standardizedFileURL
        let root = rootURL.standardizedFileURL.path
        if target.path == root || target.path.hasPrefix(root + "/") { return target }
        return grants.contains { $0.allowsCanonicalURL(target, kind: kind) } ? target : nil
    }
}

/// Properties and the complete replacement authority travel in one message.
nonisolated struct WebWallpaperPropertyUpdate: Codable {
    let requestID: UUID
    let revision: UInt64
    let resourceRevision: UInt64
    let propertiesJSON: String
    let resourceGrants: [WebWallpaperResourceGrant]
}

extension WallpaperEngine {
    nonisolated enum WebWallpaperLaunchSource: String, Codable {
        case steamWorkshop
    }

    nonisolated enum WebRuntimeOriginMode: String, Equatable, Codable {
        case customScheme
        case httpLoopback
    }

    nonisolated struct WebRuntimeProfile: Equatable, Codable {
        enum DataStorePolicy: String, Codable {
            case sharedPersistent
            case workshopPersistent
            case scopedPersistent
            case ephemeral
        }

        let id: String
        let originMode: WebRuntimeOriginMode
        let dataStorePolicy: DataStorePolicy
        let strictLocalResourcePolicy: Bool
#if DEBUG
        var diagnosticsEnabled = true
#endif

        static let standard = WebRuntimeProfile(
            id: "standard",
            originMode: .customScheme,
            dataStorePolicy: .workshopPersistent,
            strictLocalResourcePolicy: false
        )

        static let highCompatibility = WebRuntimeProfile(
            id: "highCompatibility",
            originMode: .httpLoopback,
            dataStorePolicy: .scopedPersistent,
            strictLocalResourcePolicy: false
        )

        static let strictLocal = WebRuntimeProfile(
            id: "strictLocal",
            originMode: .customScheme,
            dataStorePolicy: .ephemeral,
            strictLocalResourcePolicy: true
        )

#if DEBUG
        static let diagnostic = WebRuntimeProfile(
            id: "diagnostic",
            originMode: .httpLoopback,
            dataStorePolicy: .ephemeral,
            strictLocalResourcePolicy: false
        )
#endif
    }

    nonisolated struct WebWallpaperLaunchRequest {
        let id: UUID
        let entryURL: URL
        let rootURL: URL
        var propertiesJSON: String?
        var resourceGrants: [WebWallpaperResourceGrant]
        var propertyRevision: UInt64
        var resourceRevision: UInt64
        let source: WebWallpaperLaunchSource
        let recordID: String?
        var listensToAudio = true
        let language: String
        let allowedNetworkHosts: Set<String>
        let runtimeProfile: WebRuntimeProfile
        var multiDisplayEnabled: Bool
        let resourceLifetime: PlaybackResourceLifetime?

        init(
            id: UUID = UUID(),
            entryURL: URL,
            rootURL: URL,
            propertiesJSON: String?,
            source: WebWallpaperLaunchSource,
            recordID: String?,
            language: String,
            runtimeProfile: WebRuntimeProfile,
            multiDisplayEnabled: Bool,
            resourceLifetime: PlaybackResourceLifetime? = nil,
            resourceGrants: [WebWallpaperResourceGrant] = [],
            propertyRevision: UInt64 = 0,
            resourceRevision: UInt64 = 0,
            allowedNetworkHosts: Set<String> = []
        ) {
            self.id = id
            self.entryURL = entryURL
            self.rootURL = rootURL
            self.propertiesJSON = propertiesJSON
            self.resourceGrants = resourceGrants
            self.propertyRevision = propertyRevision
            self.resourceRevision = resourceRevision
            self.source = source
            self.recordID = recordID
            self.language = language
            self.allowedNetworkHosts = allowedNetworkHosts
            self.runtimeProfile = runtimeProfile
            self.multiDisplayEnabled = multiDisplayEnabled
            self.resourceLifetime = resourceLifetime
        }

        @discardableResult
        mutating func apply(_ update: WebWallpaperPropertyUpdate) -> Bool {
            guard update.requestID == id, update.revision > propertyRevision,
                  update.resourceRevision >= resourceRevision,
                  update.resourceGrants == resourceGrants || update.resourceRevision > resourceRevision
            else { return false }
            propertiesJSON = update.propertiesJSON
            resourceGrants = update.resourceGrants
            propertyRevision = update.revision
            resourceRevision = update.resourceRevision
            return true
        }
    }

    nonisolated struct WebWallpaperRuntimeState: Codable {
        var paused: Bool
        var volume: Float
        var playbackRate: Float
        var spectrumLevels: [Float]?
        var frameRateSuggestion: Int?
    }

    nonisolated enum WebWallpaperRuntimeCommand: Codable {
        case pause
        case resume(playbackRate: Float)
        case stop
        case setVolume(Float)
        case setPlaybackRate(Float)
        case setFrameRateSuggestion(Int?)
        case applyProperties(WebWallpaperPropertyUpdate)
        case pushAudioSpectrum([Float])
    }

    nonisolated enum WebWallpaperHostEvent: Codable {
        case accepted(requestID: UUID)
        case ready(requestID: UUID)
        case audioSpectrumDemandChanged(Bool, requestID: UUID)
        case failed(message: String, requestID: UUID)
        case stopped(requestID: UUID)
    }

    protocol WebWallpaperHostAdapter: AnyObject {
        var eventHandler: ((WebWallpaperHostEvent) -> Void)? { get set }
        func launch(_ request: WebWallpaperLaunchRequest, runtimeState: WebWallpaperRuntimeState)
        func updateDisplayConfiguration(multiDisplayEnabled: Bool)
        func handle(_ command: WebWallpaperRuntimeCommand)
    }
}

/// One command's immutable values and lazily prepared JavaScript. Snapshots
/// and live delivery reuse the same array literal; none is built before use.
@MainActor
final class WebWallpaperSpectrumPush {
    let levels: [Float]
    private var preparedBody: String?
    private static let bodyPrefix = "window.__myWallpaperPushAudioSpectrum("

    init(_ levels: [Float]) { self.levels = levels }

    func arrayLiteral() -> Substring {
        scriptBody().dropFirst(Self.bodyPrefix.count).dropLast(2)
    }

    func scriptBody() -> String {
        if let preparedBody { return preparedBody }
        // macOS Foundation overflows when one variadic call receives all 128 bins.
        let values = levels.map { String(format: "%.6f", $0) }.joined(separator: ",")
        let body = "\(Self.bodyPrefix)[\(values)]);"
        preparedBody = body
        return body
    }
}

/// D5（Web 跨源 frame 定向回包与宿主推送）每 webView 的 frame endpoint 登记。
/// - frame 的持久主键是宿主生成的 endpoint token：WKFrameInfo 是瞬时对象
///   （Apple 明确不保证跨 delegate 调用唯一），URL/origin/frameInfo 相等性
///   一律不作主键。
/// - nonce/token 只做 hello 相关性与 challenge 续约路由，不是任何资源、网络
///   或主 frame 特权的凭据；页面伪造 token 只会让自己错过推送/续约失败。
/// - 生命周期：每个文档注入期 hello 注册；主导航/web content 进程终止/surface
///   teardown 撤销全部；子导航产生新 hello，旧 endpoint 由失效 challenge 或
///   租约到期撤销。
@MainActor
final class WebWallpaperFrameEndpointRegistry {
    /// 初始预算（D5：接受压力门后冻结）：每 webView 128 个 endpoint。
    static let endpointCapacityPerWebView = 128
    /// 租约初值 60s；存活文档每 20s 由宿主 challenge 续约（宿主调度，
    /// 不依赖可能被冻结的页面 RAF）。
    static let leaseDuration: TimeInterval = 60
    static let leaseRenewalInterval: TimeInterval = 20

    final class Endpoint {
        let token: String
        let documentNonce: String
        var frameInfo: WKFrameInfo
        var leaseExpiresAt: TimeInterval
        /// Repeated hello keeps this token but replaces its frame routing. Older
        /// acknowledgement/challenge completions cannot retire that newer route.
        private(set) var routingGeneration: UInt64 = 0
        /// 逐 endpoint 单调推送序号：属性/暂停等推送按此有序，接收端丢弃乱序。
        private(set) var pushSequence: Int64
        /// 频谱每 endpoint 同时至多一个在途定向调用；期间只保留最新一份。
        private(set) var isSpectrumDeliveryInFlight = false
        var pendingSpectrumPush: WebWallpaperSpectrumPush?
        var audioDemandActive = false
        var mediaDemandActive = false
        var mediaDemandNeedsContent = false
        var isMediaDeliveryInFlight = false
        var pendingMediaSnapshot: SystemMediaSnapshot?
        var deliveredMediaEpoch: UInt64?
        var deliveredMediaRevision: UInt64?
        struct MediaArtworkKey: Equatable {
            let epoch: UInt64
            let sourceID: String?
            let sessionID: String?
            let sessionGeneration: UInt64
            let generation: UInt64
            let hasThumbnail: Bool
            let needsContent: Bool
        }
        var deliveredMediaArtworkKey: MediaArtworkKey?

        init(token: String, documentNonce: String, frameInfo: WKFrameInfo, now: TimeInterval, after lastSequence: Int64 = 0) {
            pushSequence = lastSequence
            self.token = token
            self.documentNonce = documentNonce
            self.frameInfo = frameInfo
            self.leaseExpiresAt = now + WebWallpaperFrameEndpointRegistry.leaseDuration
        }

        func advancePushSequence() -> Int64 {
            pushSequence += 1
            return pushSequence
        }

        func beginSpectrumDelivery() { isSpectrumDeliveryInFlight = true }
        func endSpectrumDelivery() { isSpectrumDeliveryInFlight = false }

        func isLeaseValid(now: TimeInterval) -> Bool {
            leaseExpiresAt > now
        }

        func renewLease(now: TimeInterval) {
            leaseExpiresAt = now + WebWallpaperFrameEndpointRegistry.leaseDuration
        }

        func renewRegistration(frameInfo: WKFrameInfo, now: TimeInterval) {
            self.frameInfo = frameInfo
            routingGeneration += 1
            renewLease(now: now)
        }
    }

    private var endpointsByWebView: [ObjectIdentifier: [String: Endpoint]] = [:]
    // A BFCache document outlives its lease and retains its JS push cursor.
    // One high-water mark per registry protects restores without keeping old
    // nonces, frames or views, or touching the active spectrum delivery path.
    private var retiredSequenceCeiling: Int64 = 0

    // A values view keeps snapshot semantics across revocation without copying every delivery.
    func endpoints(in webView: WKWebView) -> Dictionary<String, Endpoint>.Values {
        endpointsByWebView[ObjectIdentifier(webView)]?.values ?? [:].values
    }

    /// Page messages must match both the host-issued token in this view and
    /// the same document. Each operation still owns its lease policy.
    func endpoint(token: String, nonce: String, in webView: WKWebView) -> Endpoint? {
        guard let endpoint = endpointsByWebView[ObjectIdentifier(webView)]?[token],
              endpoint.documentNonce == nonce else { return nil }
        return endpoint
    }

    func contains(_ endpoint: Endpoint, in webView: WKWebView) -> Bool {
        endpointsByWebView[ObjectIdentifier(webView)]?[endpoint.token] === endpoint
    }

    var hasAnyEndpoints: Bool {
        !endpointsByWebView.isEmpty
    }

    /// hello 注册：同一文档（同 nonce）重复 hello 只续租不新增；容量满时拒绝
    /// 新 endpoint（洪泛注册不扩大内存，既有 endpoint 不受影响）。
    func register(
        documentNonce: String,
        frameInfo: WKFrameInfo,
        in webView: WKWebView
    ) -> Endpoint? {
        let key = ObjectIdentifier(webView)
        if let existing = endpointsByWebView[key]?.values.first(where: { $0.documentNonce == documentNonce }) {
            existing.renewRegistration(frameInfo: frameInfo, now: ProcessInfo.processInfo.systemUptime)
            return existing
        }
        guard (endpointsByWebView[key]?.count ?? 0) < Self.endpointCapacityPerWebView else { return nil }
        let endpoint = Endpoint(
            token: UUID().uuidString,
            documentNonce: documentNonce,
            frameInfo: frameInfo,
            now: ProcessInfo.processInfo.systemUptime, after: retiredSequenceCeiling
        )
        endpointsByWebView[key, default: [:]][endpoint.token] = endpoint
        return endpoint
    }

    func renewLease(token: String, in webView: WKWebView) {
        endpointsByWebView[ObjectIdentifier(webView)]?[token]?
            .renewLease(now: ProcessInfo.processInfo.systemUptime)
    }

    func revoke(token: String, in webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        guard let retired = endpointsByWebView[key]?.removeValue(forKey: token) else { return }
        retiredSequenceCeiling = max(retiredSequenceCeiling, retired.pushSequence)
        if endpointsByWebView[key]?.isEmpty == true { endpointsByWebView.removeValue(forKey: key) }
    }

    func revokeAll(in webView: WKWebView) {
        guard let retired = endpointsByWebView.removeValue(forKey: ObjectIdentifier(webView)) else { return }
        for endpoint in retired.values {
            retiredSequenceCeiling = max(retiredSequenceCeiling, endpoint.pushSequence)
        }
    }
}

final class DedicatedWebWallpaperHostPlaceholderAdapter: NSObject, WallpaperEngine.WebWallpaperHostAdapter, WKNavigationDelegate, WKScriptMessageHandler {
    /// Product daemon projects media demand to the main App's single producer.
    /// Standalone host harnesses retain their existing local service injection.
    var systemMediaDemandHandler: ((Bool?, UUID) -> Void)?
    var presentationInvalidationHandler: (() -> Void)?
    var defersPresentation = false
    var usesActivationWindowLevel = false
    var outputActivityAllowed = true
    var requiresMediaSuspension = false
    var outputActivityRevision: UInt64 = 0
    var effectiveVolume: Float { outputActivityAllowed ? currentVolume : 0 }
    var effectiveMediaSuspended: Bool { paused || requiresMediaSuspension }
    var surfaceWindowLevel: NSWindow.Level {
        defersPresentation
            ? NSWindow.Level(rawValue: Self.webWindowLevel.rawValue - 2)
            : (usesActivationWindowLevel ? PlaybackSurfaceVisibility.activationLevel(normal: Self.webWindowLevel) : Self.webWindowLevel)
    }
    enum Phase: String {
        case idle
        case launching
        case ready
        case failed
    }

    final class HostWindow: NSWindow {
        override var canBecomeKey: Bool {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mwx-debug-web-evidence-dir") {
                return true
            }
            #endif
            return false
        }
        override var canBecomeMain: Bool { false }
    }

    final class HostContentView: NSView {
        var blocksUnderlyingMouseInput = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard blocksUnderlyingMouseInput else { return nil }
            return super.hitTest(point)
        }
    }

    struct SurfaceDisplayInputs: Equatable {
        let frame: CGRect
        let scale: CGFloat
        var defaultFPS: Int

        func hasSameLayout(as other: Self) -> Bool {
            frame == other.frame && scale == other.scale
        }

        func changesAuthorProperties(comparedTo other: Self, followsDisplay: Bool) -> Bool {
            Int(frame.width) != Int(other.frame.width) || Int(frame.height) != Int(other.frame.height)
                || scale != other.scale || (followsDisplay && defaultFPS != other.defaultFPS)
        }
    }

    struct HostSurface {
        let id = UUID()
        var displayInputs: SurfaceDisplayInputs
        let mediaPlaybackGate: WebMediaPlaybackGate
        let screenID: CGDirectDisplayID
        let window: NSWindow
        let contentView: HostContentView
        let webView: WKWebView
        let audioDemandMessageHandler: WebAudioDemandMessageHandler
        let schemeHandler: WebWallpaperLocalSchemeHandler
        let originMode: WallpaperEngine.WebRuntimeOriginMode
        /// 本 surface 实际使用的持久化 store 标识（default/nonPersistent 为 nil）。
        let persistentDataStoreIdentifier: UUID?
    }

    struct NavigationOwnership {
        let requestID: UUID
        let navigation: WKNavigation
        let generation: UInt64
    }

    nonisolated final class DirectorySnapshot: Sendable {
        let sourceDirectoryPath: String?
        let filesByPath: [String: TimeInterval]
        @MainActor private var preparedFiles: String?
        @MainActor private var selectablePaths: [String]?
        private static let indexedRandomChoiceMinimumCount = 64

        init(sourceDirectoryPath: String? = nil, filesByPath: [String: TimeInterval]) {
            self.sourceDirectoryPath = sourceDirectoryPath
            self.filesByPath = filesByPath
        }

        // Read by document replay only; scans/random pools never pay to format it.
        @MainActor func replayFileArray() -> String {
            if let preparedFiles { return preparedFiles }
            let files = WebWallpaperHostSupport.javaScriptArrayLiteral(from: filesByPath.keys.sorted())
            preparedFiles = files
            return files
        }

        @MainActor func randomFilePath() -> String? {
            if let selectablePaths { return selectablePaths.randomElement() }
            guard filesByPath.count >= Self.indexedRandomChoiceMinimumCount else {
                return filesByPath.keys.randomElement()
            }
            // Dictionary.Keys is not random access. Build at most one index
            // for a sufficiently large snapshot that actually serves a draw.
            let paths = Array(filesByPath.keys)
            selectablePaths = paths
            return paths.randomElement()
        }
    }

    struct RandomFilePool {
        let paths: [String]
        let refreshedAt: TimeInterval
    }

    struct DirectorySyncStatus {
        let snapshot: DirectorySnapshot
        let isAccessible: Bool
        let errorMessage: String?
    }

    struct FetchAllDirectoryProperty {
        let name: String
        let path: String
    }

    // Prepare the potentially large body on the scan queue, not once per display.
    nonisolated struct FetchAllDirectoryNotification: Sendable {
        let propertyName: String
        let scriptBody: String

        init(propertyName: String, addedOrChangedFiles: [String], removedFiles: [String]) {
            self.propertyName = propertyName
            let property = WebWallpaperHostSupport.javaScriptQuotedString(propertyName)
            let added = WebWallpaperHostSupport.javaScriptArrayLiteral(from: addedOrChangedFiles)
            let removed = WebWallpaperHostSupport.javaScriptArrayLiteral(from: removedFiles)
            scriptBody = "window.__myWallpaperNotifyDirectoryFilesChanged(\(property), \(added), \(removed));"
        }
    }

    struct FetchAllDirectoryAccessNotification {
        let propertyName: String
        let errorMessage: String?
    }

    /// 目录访问错误去重键：属性名 + 屏幕标识，逐屏独立记录状态迁移。
    struct DirectoryAccessErrorKey: Hashable {
        let propertyName: String
        let screenID: CGDirectDisplayID?
    }

    struct FetchAllDirectorySyncResult {
        let watchedDirectoryPaths: Set<String>
        let snapshotsByProperty: [String: DirectorySnapshot]
        let accessNotifications: [FetchAllDirectoryAccessNotification]
        let changeNotifications: [FetchAllDirectoryNotification]
        let hasFetchAllDirectory: Bool
    }

    struct InteractiveRegion {
        let id: String
        let normalizedRect: CGRect
        let allowsClick: Bool
        let allowsDrag: Bool
    }

    struct InteractiveRegionRegistration {
        let regions: [InteractiveRegion]
        let source: String
    }

    final class DirectoryWatcher {
        let fileDescriptor: Int32
        let source: DispatchSourceFileSystemObject

        init(fileDescriptor: Int32, source: DispatchSourceFileSystemObject) {
            self.fileDescriptor = fileDescriptor
            self.source = source
        }
    }

    var eventHandler: ((WallpaperEngine.WebWallpaperHostEvent) -> Void)?

    /// D5：frame endpoint 登记与推送投递的唯一状态（per webView）。
    var frameEndpointRegistry = WebWallpaperFrameEndpointRegistry()
    /// 租约续约心跳（宿主调度）：首 endpoint 注册时启动，teardown 停止。
    var frameEndpointLeaseRenewalTimer: DispatchSourceTimer?
    let systemMediaConsumerID = UUID()
    var systemMediaSubscriptionNeedsContent: Bool?
    var currentSystemMediaSnapshot: SystemMediaSnapshot?
    /// 网络桥授权阶段（DNS 解析等，无应用层超时）在飞的 requestID：授权
    /// 看门狗据此在窗口到期时释放配额并回包；授权完成方与看门狗先到先得，
    /// 迟到方整体退役（防止双重 release/双重回包）。只在主线程访问。
    var pendingNetworkBridgeAuthorizationIDs: Set<String> = []

    var phase: Phase = .idle
    var cachedResourceProperties: ResourceProperties?
    var currentRequest: WallpaperEngine.WebWallpaperLaunchRequest? {
        didSet {
            // Even an ordinary edit can replace the bag without advancing the grant revision.
            cachedResourceProperties = nil
            guard oldValue?.id != currentRequest?.id
                    || oldValue?.resourceRevision != currentRequest?.resourceRevision else { return }
            directoryResourceCancellation.cancel()
            directoryResourceCancellation = WebWallpaperLocalSchemeHandler.RequestCancellation()
            invalidateFetchAllDirectorySync()
            randomFileEnumeratingDirectoryPaths.removeAll()
            if oldValue?.id != currentRequest?.id || oldValue?.resourceGrants != currentRequest?.resourceGrants {
                stopAllDirectoryWatchers()
                stopDirectoryWatchTimer()
                resetRandomFileSnapshots()
            }
        }
    }
    var currentVolume: Float = 0.5
    var currentPlaybackRate: Float = 1.0
    var currentSpectrumPush: WebWallpaperSpectrumPush?
    var currentFrameRateSuggestion: Int?
    // Other general-property updates still reach paused pages with their last FPS.
    var appliedFrameRateSuggestion: Int?
    var paused = false
    var hostActivityToken: NSObjectProtocol?
    var lifecycleObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var screenReconciliationWorkItem: DispatchWorkItem?
    var webContentRecoveryAttemptsByScreen: [CGDirectDisplayID: Int] = [:]
    /// 每屏最近一次 WebContent 终止时刻（systemUptime）：恢复成功不清除，
    /// 用作冷却窗判定的唯一记录。
    var lastWebContentTerminationAtByScreen: [CGDirectDisplayID: TimeInterval] = [:]
    var recoveringWebContentScreenIDs = Set<CGDirectDisplayID>()
    var webContentRecoveryReloadStartedScreenIDs = Set<CGDirectDisplayID>()
    var webContentRecoveryWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    var readyScreenIDs = Set<CGDirectDisplayID>()
    /// 当前 request 是否已向引擎发过 `.ready`（markScreenReady 或 reconcile
    /// 补位）：多屏初始启动在途闪断（一屏 ready、另一屏 pre-ready 被拔）时，
    /// 补位转 .ready 后引擎的 .ready 事件也须补发一次（video 退场/暂停补发
    /// 还悬置着）；增屏闪断（增前已 ready）则不重发。launch 时复位。
    var didEmitReadyEventForCurrentRequest = false
    var lastPublishedAudioSpectrumDemand = false
    var surfaces: [CGDirectDisplayID: HostSurface] = [:]
    var navigationGeneration: UInt64 = 0
    var navigationOwnershipByScreen: [CGDirectDisplayID: NavigationOwnership] = [:]
    var loopbackServers: [CGDirectDisplayID: WebWallpaperLoopbackServer] = [:]
    var directorySnapshotsByProperty: [String: DirectorySnapshot] = [:]
    // 键含屏幕维度：目录访问错误通知按屏去重，多显示器各自收到状态迁移。
    var directoryAccessErrorsByProperty: [DirectoryAccessErrorKey: String] = [:]
    var randomFilePoolsByDirectoryPath: [String: RandomFilePool] = [:]
    var randomFileEnumeratingDirectoryPaths = Set<String>()
    var directoryWatchersByDirectory: [String: DirectoryWatcher] = [:]
    var directoryWatchTimer: DispatchSourceTimer?
    let directorySyncQueue = DispatchQueue(label: "com.songziqiang.MyWallpaperX.web-directory-sync", qos: .utility)
    enum DirectoryScanState { case idle, scanning, scanAgain }
    var directoryScanState = DirectoryScanState.idle
    var directorySyncRequestID: UInt64 = 0
    var directoryResourceCancellation = WebWallpaperLocalSchemeHandler.RequestCancellation()
    var deferredDirectorySyncWorkItem: DispatchWorkItem?
    var globalMouseMonitor: Any?
    var localMouseMonitor: Any?
    var pointerPollingTimer: Timer?
    var lastPassivePointerLocation: (surfaceID: UUID, normalizedPoint: CGPoint)?
    var lastHoveredScreenID: CGDirectDisplayID?
    var lastPointerMoveForwardedAt: TimeInterval = 0
    var activeInputForwardingStartedAt: TimeInterval?
    var cachedDesktopInputWindowNumber: Int?
    var cachedDesktopInputWindowAllowsForwarding = false
    var admittedDesktopGestureScreenByButton: [Int: CGDirectDisplayID] = [:]
    var interactiveRegionsByScreen: [CGDirectDisplayID: [InteractiveRegion]] = [:]
    var interactiveRegionRegistrationByScreen: [CGDirectDisplayID: InteractiveRegionRegistration] = [:]
    var transientCaptureReleaseWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    var transientCaptureActiveScreenID: CGDirectDisplayID?
    var lastPreheatedRegionIDByScreen: [CGDirectDisplayID: String] = [:]
    #if DEBUG
    var debugSnapshotLumaSamplesByScreen: [CGDirectDisplayID: [String: [Double]]] = [:]
    var debugStartupSurfaceTimings: [CGDirectDisplayID: WebDaemonStartupSurfaceTimingObservation]?
    #endif

    static let pointerMoveThrottleInterval: TimeInterval = 1.0 / 30.0
    static let activeClickWarmupDuration: TimeInterval = 0.45
    static let transientCaptureDuration: TimeInterval = 0.03
    static let dragCaptureDuration: TimeInterval = 0.12
    static let hoverPreheatInset: CGFloat = 0.03
    /// WebContent 恢复预算冷却窗：同一屏在窗内的第二次终止直接 fail-fast
    /// （拒绝崩溃循环），窗外的终止视为独立事件并重新武装一次恢复预算。
    static let webContentRecoveryCoolingWindow: TimeInterval = 5 * 60
    /// 随机文件目录快照的最小重枚举间隔，与 fetchall 目录轮询节奏一致。
    static let randomFileSnapshotRefreshInterval: TimeInterval = 10
    /// fetchall 目录事件（DispatchSource + 10s 定时器）触发全树重枚举前的
    /// trailing 去抖窗；churn 目录在一个窗内的所有事件合并为一次枚举。
    static let directorySyncDebounceInterval: TimeInterval = 0.5

    /// 兼容脚本主体（7 段顶层常量的一次性拼接）。旧实现按 surface 重新拼接，
    /// 每个新 surface 都在主线程重复分配约 187KB；per-screen 只有 seedScript
    /// 前缀参与每次拼接。缓存刻意留在函数体内：本函数是既有 DEBUG harness
    /// 按文本抽取的独立编译单元（test_web_playback_pause），不能依赖类上
    /// 未随抽取一起搬运的成员。
    static func webCompatibilityScript(
        for request: WallpaperEngine.WebWallpaperLaunchRequest?,
        generalPropertiesJSON: String,
        volume: Float,
        playbackRate: Float,
        paused: Bool,
        awaitCurrentGeneralProperties: Bool = false
    ) -> String {
        enum ScriptBodyCache {
            static let body: String =
                webCompatibilityScriptBootstrap
                + webCompatibilityScriptMediaDiscovery
                + webCompatibilityScriptMediaState
                + webCompatibilityScriptInteractionAndRuntime
                + webCompatibilityScriptMediaObservers
                + webCompatibilityScriptDOMLifecycle
                + webCompatibilityScriptHostBridge
        }
        let propertiesJSON = request?.propertiesJSON ?? "{}"
        let escapedProperties = WebWallpaperHostSupport.javaScriptQuotedString(propertiesJSON)
        let escapedGeneralProperties = WebWallpaperHostSupport.javaScriptQuotedString(generalPropertiesJSON)
        let volumeLiteral = String(format: "%.6f", volume)
        let playbackRateLiteral = String(format: "%.6f", playbackRate)
        let pausedLiteral = paused ? "true" : "false"
        let seedScript = """
        (() => {
          try { window.__myWallpaperInitialUserProperties = JSON.parse(\(escapedProperties)); } catch (_) { window.__myWallpaperInitialUserProperties = {}; }
          try { window.__myWallpaperInitialGeneralProperties = JSON.parse(\(escapedGeneralProperties)); } catch (_) { window.__myWallpaperInitialGeneralProperties = {}; }
          window.__myWallpaperInitialVolume = \(volumeLiteral);
          window.__myWallpaperInitialPlaybackRate = \(playbackRateLiteral);
          window.__myWallpaperInitialPaused = \(pausedLiteral);
          window.__myWallpaperAwaitingGeneralProperties = \(awaitCurrentGeneralProperties ? "true" : "false");
        })();
        """
        return seedScript + ScriptBodyCache.body
    }

    /// 播放脚本的暂停/恢复两份变体：`__MWX_INITIAL_PAUSED__` 替换在进程内各做
    /// 一次，避免每个新 surface 重新替换整段播放脚本。裸名会被下面同基名的
    /// `webWallpaperPlaybackScript(paused:)` 成员遮蔽，故显式限定模块名。
    private static let webWallpaperPlaybackScriptByPausedState: [Bool: String] = [
        true: MyWallpaperX.webWallpaperPlaybackScript.replacingOccurrences(of: "__MWX_INITIAL_PAUSED__", with: "true"),
        false: MyWallpaperX.webWallpaperPlaybackScript.replacingOccurrences(of: "__MWX_INITIAL_PAUSED__", with: "false")
    ]

    static func webWallpaperPlaybackScript(paused: Bool) -> String {
        webWallpaperPlaybackScriptByPausedState[paused] ?? MyWallpaperX.webWallpaperPlaybackScript
    }

#if DEBUG
    /// navigation.blocked 的 WebView 侧只读状态。宿主每次取消主框架导航后经
    /// `__mwxNavigationBlocked` 累加；页面与 DEBUG 探针可查询
    /// `window.__mwxNavigationState`，无需依赖宿主诊断存储。
    static let webNavigationStateScript = #"""
    (() => {
      try {
        if (window.__mwxNavigationState) { return; }
        const state = {
          blockedCount: 0,
          lastBlockedURL: null,
          lastBlockedReason: null,
          updatedAt: 0
        };
        Object.defineProperty(window, '__mwxNavigationState', {
          value: state,
          enumerable: false,
          configurable: false,
          writable: false
        });
        window.__mwxNavigationBlocked = function(payload) {
          try {
            state.blockedCount += 1;
            state.lastBlockedURL = payload && payload.url ? payload.url : null;
            state.lastBlockedReason = payload && payload.reason ? payload.reason : null;
            state.updatedAt = Date.now();
            window.dispatchEvent(new CustomEvent('mwx-navigation-blocked', {
              detail: { url: state.lastBlockedURL, reason: state.lastBlockedReason }
            }));
          } catch (_) {}
        };
      } catch (_) {}
    })();
    """#
#endif
}

/// 工坊 web 记录的持久化 WKWebsiteDataStore 回收。触发面只有装配层注入的事实
/// （Host 层不直呼 Modules 单例）：
/// - 删除钩子：装配层投递 downloads 投影 + 模块自身的删除意图
///   （SteamWorkshopService.removingDownloadIDs），只有"上一条投影里有、新投影里
///   没有、且带删除意图"的记录才算删除；宽限期复核后按统一派生标识调
///   `WKWebsiteDataStore.remove(forIdentifier:)`；
/// - 历史孤儿一次性退役：首次确认删除时，在同一次标识枚举里清掉既不属于在用记录、
///   也不属于在播 surface、也不属于任何可派生 scoped 档的 store（旧线性散列派生的
///   scoped store 与已删记录的 store 都在此列）。
/// 绝不从投影差集推断删除：「清除缓存」（SteamWorkshopService+BrowseStateRecovery.swift
/// 的 `downloads = []`）与启动早期只含重放单条记录的投影都不携带删除意图，既不触发
/// 记录回收也不触发孤儿退役。孤儿退役另要求在播记录仍在投影内（投影完整才敢全量清）。
/// 交付后果（与派生变更同批，必须对外写明）：scoped 档派生从模 256 线性散列改为
/// SHA256，highCompatibility 用户既有 scoped store 不会被新算法再次命中，其
/// localStorage 等于重置；旧 store 由本回收器按孤儿退役清理。
/// 已知边界（有意保留）：当前未接入显示器所创建的 scoped store 不在可派生集合里，
/// 会被判为孤儿回收；该屏重连后 store 重建，localStorage 随之重置。
@MainActor
final class WebWallpaperDataStoreReclaimer {
    static let shared = WebWallpaperDataStoreReclaimer()

    /// 「仍在用」事实（在播记录与在播 surface 实际持有的 store 标识）。
    struct LiveUsage {
        let activeRecordIDs: Set<String>
        let inUsePersistentDataStoreIdentifiers: Set<UUID>
    }

    /// 在用事实的实时读取（装配层注入，只在主线程调用）。删除判定落在宽限期末的
    /// work item 上，必须读那一刻的事实：投影回调时刻的快照无法反映 30s 内新建的
    /// surface 或新起播的记录，而 WebKit 的 "WKWebView 仍在使用该 store 时不得删除"
    /// 契约要求按删除时刻校验。未注入时退回 `updateLiveRecords` 传入的快照。
    var liveUsageProvider: (@MainActor () -> LiveUsage)?

    /// 删除复核宽限期：工坊库重扫 / 版本发布可能让记录短暂缺席。
    static let removalGracePeriod: TimeInterval = 30
    /// 仍在用（surface 未释放）时的有界重试次数：arm 阶段不丢弃删除，只推迟；
    /// 用尽后显式记录放弃原因，让"没回收"始终可在日志里追到。
    static let maxRemovalAttempts = 3

    private(set) var liveRecordIDs = Set<String>()
    // Keep the existing projection as input facts. Store UUIDs are only
    // needed when an actual deletion reaches this reclaimer.
    private var recordsByRecordID: [String: DedicatedWebWallpaperHostPlaceholderAdapter.WebPersistentDataStoreRecord] = [:]
    private var screenIDs: [CGDirectDisplayID] = []
    private var pendingRemovalWorkItems: [String: DispatchWorkItem] = [:]
    private var removalAttemptsByRecordID: [String: Int] = [:]
    private var activeRecordIDs = Set<String>()
    private var inUsePersistentDataStoreIdentifiers = Set<UUID>()
    private var didRetireOrphanStores = false

    /// 删除事件的唯一判定（纯函数）：意图集合为空（清空 / 重扫 / 早期投影）一律
    /// 不构成删除；只有同时满足"曾见过、新投影缺席、模块声明了删除意图"才成立。
    static func confirmedDeletedRecordIDs(
        previouslyKnown: Set<String>,
        currentProjection: Set<String>,
        removalIntent: Set<String>
    ) -> Set<String> {
        guard !removalIntent.isEmpty else { return [] }
        return previouslyKnown
            .subtracting(currentProjection)
            .intersection(removalIntent)
    }

    /// 装配层每次收到 downloads 投影时调用。`removalIntent` 是模块自身的删除意图
    /// 快照（装配层必须同步投递，避免意图在宽限期内被撤下）；`activeRecordIDs` 与
    /// `inUsePersistentDataStoreIdentifiers` 是在播记录 / 在播 surface 实际持有的
    /// store 标识：有 `liveUsageProvider` 时它们只是投影时刻的兜底快照，删除复核
    /// 按 provider 的实时事实执行。
    func updateLiveRecords(
        _ records: [DedicatedWebWallpaperHostPlaceholderAdapter.WebPersistentDataStoreRecord],
        screenIDs: [CGDirectDisplayID],
        removalIntent: Set<String>,
        activeRecordIDs: Set<String>,
        inUsePersistentDataStoreIdentifiers: Set<UUID>
    ) {
        var nextRecordsByRecordID: [String: DedicatedWebWallpaperHostPlaceholderAdapter.WebPersistentDataStoreRecord] = [:]
        for record in records { nextRecordsByRecordID[record.recordID] = record }
        let deletedRecordIDs = Self.confirmedDeletedRecordIDs(
            previouslyKnown: liveRecordIDs,
            currentProjection: Set(nextRecordsByRecordID.keys),
            removalIntent: removalIntent
        ).sorted()
        let previousRecordsByRecordID = recordsByRecordID
        let previousScreenIDs = self.screenIDs
        liveRecordIDs = Set(nextRecordsByRecordID.keys)
        recordsByRecordID = nextRecordsByRecordID
        self.screenIDs = screenIDs
        self.activeRecordIDs = activeRecordIDs
        self.inUsePersistentDataStoreIdentifiers = inUsePersistentDataStoreIdentifiers

        for recordID in nextRecordsByRecordID.keys {
            // 记录在宽限期内回归（库重扫 / 版本发布）：撤销待执行删除。
            pendingRemovalWorkItems.removeValue(forKey: recordID)?.cancel()
            removalAttemptsByRecordID.removeValue(forKey: recordID)
        }
        for recordID in deletedRecordIDs {
            guard let record = previousRecordsByRecordID[recordID] else { continue }
            let identifiers = DedicatedWebWallpaperHostPlaceholderAdapter.persistentDataStoreIdentifiers(
                for: record, screenIDs: previousScreenIDs)
            guard !identifiers.isEmpty else { continue }
            // arm 阶段不做 still_in_use 丢弃：此刻记录已被移出 liveRecordIDs，
            // 任何后续发射都不会再判它一次删除；WebKit 契约校验统一交给宽限期末
            // 复核（且仍在用则按 maxRemovalAttempts 有界重试，不静默放弃）。
            schedulePersistentDataStoreRemoval(recordID: recordID, identifiers: identifiers)
        }
    }

    /// 删除回收的唯一调度：宽限期末复核在用状态——仍被在播记录 / 在播 surface 持有
    /// 时重挂一次（同一宽限期），次数用尽后显式记录放弃原因。复核读 `liveUsageProvider`
    /// 的实时事实（未注入时才用投影快照）。
    private func schedulePersistentDataStoreRemoval(recordID: String, identifiers: Set<UUID>) {
        let attempt = removalAttemptsByRecordID[recordID, default: 0] + 1
        removalAttemptsByRecordID[recordID] = attempt
        pendingRemovalWorkItems.removeValue(forKey: recordID)?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRemovalWorkItems.removeValue(forKey: recordID)
            guard !self.liveRecordIDs.contains(recordID) else {
                self.removalAttemptsByRecordID.removeValue(forKey: recordID)
                return
            }
            let liveUsage = self.currentLiveUsage()
            let stillInUse = liveUsage.activeRecordIDs.contains(recordID)
                || !identifiers.isDisjoint(with: liveUsage.inUsePersistentDataStoreIdentifiers)
            if stillInUse {
                guard attempt < Self.maxRemovalAttempts else {
                    self.removalAttemptsByRecordID.removeValue(forKey: recordID)
#if DEBUG
                    NSLog(
                        "MWX WEB DATASTORE REMOVAL: skipped record=%@ reason=still_in_use attempts=%d",
                        recordID,
                        attempt
                    )
#endif
                    return
                }
                self.schedulePersistentDataStoreRemoval(recordID: recordID, identifiers: identifiers)
                return
            }
            self.reclaimPersistentDataStores(removing: identifiers, recordID: recordID)
        }
        pendingRemovalWorkItems[recordID] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.removalGracePeriod, execute: workItem)
    }

    /// work item 执行时刻的在用事实：优先现读，未注入 provider 时退回投影快照。
    private func currentLiveUsage() -> LiveUsage {
        liveUsageProvider?() ?? LiveUsage(
            activeRecordIDs: activeRecordIDs,
            inUsePersistentDataStoreIdentifiers: inUsePersistentDataStoreIdentifiers
        )
    }

    private func reclaimPersistentDataStores(
        removing removedIdentifiers: Set<UUID>,
        recordID: String
    ) {
        // WebKit 的类级 store API 会分发回自己的 run loop，先初始化该 owner 再枚举标识。
        _ = WKWebsiteDataStore.default()
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { [weak self] identifiers in
            guard let self else { return }
            // Enumeration is asynchronous. A record may return or a surface
            // may acquire a store before WebKit calls back; consume current
            // usage and projection here, immediately before actual removal.
            guard !self.liveRecordIDs.contains(recordID) else {
                self.removalAttemptsByRecordID.removeValue(forKey: recordID)
                return
            }
            let liveUsage = self.currentLiveUsage()
            if liveUsage.activeRecordIDs.contains(recordID)
                || !removedIdentifiers.isDisjoint(with: liveUsage.inUsePersistentDataStoreIdentifiers) {
                if self.removalAttemptsByRecordID[recordID, default: 0] < Self.maxRemovalAttempts {
                    self.schedulePersistentDataStoreRemoval(recordID: recordID, identifiers: removedIdentifiers)
                } else {
                    self.removalAttemptsByRecordID.removeValue(forKey: recordID)
                }
                return
            }
            self.removalAttemptsByRecordID.removeValue(forKey: recordID)
            let liveIdentifiers = self.recordsByRecordID.values.reduce(into: Set<UUID>()) {
                $0.formUnion(DedicatedWebWallpaperHostPlaceholderAdapter.persistentDataStoreIdentifiers(
                    for: $1, screenIDs: self.screenIDs))
            }
            let protectedIdentifiers = liveIdentifiers.union(liveUsage.inUsePersistentDataStoreIdentifiers)
            let retiresOrphanStores = !self.didRetireOrphanStores
                && liveUsage.activeRecordIDs.isSubset(of: self.liveRecordIDs)
            var targets = removedIdentifiers.subtracting(protectedIdentifiers)
            if retiresOrphanStores {
                self.didRetireOrphanStores = true
                // default / nonPersistent store 没有标识，不在枚举结果里。
                targets.formUnion(identifiers.filter {
                    !liveIdentifiers.contains($0) && !protectedIdentifiers.contains($0)
                })
            }
            guard !targets.isEmpty else { return }
            for identifier in targets.sorted(by: { $0.uuidString < $1.uuidString }) {
                WKWebsiteDataStore.remove(forIdentifier: identifier) { error in
                    if let error {
#if DEBUG
                    NSLog(
                            "MWX WEB DATASTORE REMOVAL: failed record=%@ identifier=%@ error=%@",
                            recordID,
                            identifier.uuidString,
                            error.localizedDescription
                        )
#endif
                    } else {
#if DEBUG
                    NSLog(
                            "MWX WEB DATASTORE REMOVAL: removed record=%@ identifier=%@",
                            recordID,
                            identifier.uuidString
                        )
#endif
                    }
                }
            }
        }
    }
}
