import Foundation
import WebKit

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
        // Keep Foundation's conversion for every nonzero bit-pattern run.
        // In particular, positive and negative zero must remain distinct.
        var body = Self.bodyPrefix + "["
        var previous: UInt32?
        var formatted = ""
        for value in levels {
            let bits = value.bitPattern
            if let previous {
                body += ","
                if bits != previous {
                    formatted = bits == 0 ? "0.000000" : String(format: "%.6f", value)
                }
            } else {
                formatted = bits == 0 ? "0.000000" : String(format: "%.6f", value)
            }
            body += formatted
            previous = bits
        }
        body += "]);"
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
