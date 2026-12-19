//
//  DedicatedWebWallpaperHostPlaceholderAdapter+FrameReply.swift
//  MyWallpaperX
//
//  跨源子 frame 回包定向投递（D5）：endpoint 租约、定向 evaluateJavaScript
//  推送面与网络桥接回包。自 RuntimeBridge.swift 拆出，逻辑未变。
//

import Foundation
import AppKit
import WebKit
import CoreGraphics
import Darwin

extension DedicatedWebWallpaperHostPlaceholderAdapter {
    /// 当前全量兼容状态脚本（D5：applyCompatibilityState 与 hello ack 快照
    /// 重放共用同一构造，杜绝两份计数/状态来源）。
    func compatibilityStateScript(for webView: WKWebView) -> String {
        let propertiesJSON = currentRequest?.propertiesJSON ?? "{}"
        let escapedProperties = WebWallpaperHostSupport.javaScriptQuotedString(propertiesJSON)
        let volumeLiteral = String(format: "%.6f", effectiveVolume)
        let playbackRateLiteral = String(format: "%.6f", currentPlaybackRate)
        let pausedLiteral = paused ? "true" : "false"
        let spectrumLiteral: Substring
        let now = ProcessInfo.processInfo.systemUptime
        let hasAudioDemand = frameEndpointRegistry.endpoints(in: webView).contains {
            $0.audioDemandActive && $0.isLeaseValid(now: now)
        }
        if !hasAudioDemand {
            // Snapshot replay must agree with withdrawal silence. A delayed
            // runtime spectrum may still update the transport cache after the
            // final consumer retires; it cannot restore bars in a passive page.
            spectrumLiteral = "new Array(128).fill(0)"
        } else {
            spectrumLiteral = currentSpectrumPush?.arrayLiteral() ?? "null"
        }
        return """
        (() => {
          const properties = JSON.parse(\(escapedProperties));
          window.__myWallpaperNotifyPluginLoaded('led');
          window.__myWallpaperNotifyPluginLoaded('rgb');
          if (typeof window.__myWallpaperApplyProperties === 'function') {
            window.__myWallpaperApplyProperties(properties);
          } else if (typeof window.__myWallpaperNormalizePropertyBag === 'function') {
            window.__myWallpaperLastUserProperties = window.__myWallpaperNormalizePropertyBag(properties);
          } else {
            window.__myWallpaperLastUserProperties = properties;
          }
          window.__myWallpaperSetGlobalVolume(\(volumeLiteral));
          window.__myWallpaperSetPlaybackRate(\(playbackRateLiteral));
          if (typeof window.__myWallpaperApplyInitialPausedState === 'function') {
            window.__myWallpaperApplyInitialPausedState(\(pausedLiteral));
          } else {
            window.__myWallpaperSetPaused(\(pausedLiteral));
          }
          const spectrum = \(spectrumLiteral);
          if (Array.isArray(spectrum)) {
            window.__myWallpaperPushAudioSpectrum(spectrum);
          }
        })();
        """
    }

    /// D5：hello ack 后向该 endpoint 重放全量快照（先快照后增量），带单调
    /// 序号供接收端丢弃乱序。
    func applyCompatibilitySnapshot(
        to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint,
        webView: WKWebView
    ) {
        let script = compatibilityStateScript(for: webView) + directoryReplayScript(for: webView)
        let sequence = endpoint.advancePushSequence()
        webView.evaluateJavaScript(
            sequencedPushScript(script, sequence: sequence),
            in: endpoint.frameInfo,
            in: .page
        ) { _ in }
    }

    /// Committed directory state is shared by the first main-document ACK and
    /// the complete child-frame snapshot. Neither route starts a new scan.
    func directoryReplayScript(for webView: WKWebView) -> String {
        guard !directorySnapshotsByProperty.isEmpty || !directoryAccessErrorsByProperty.isEmpty else { return "" }
        var script = ""
        // A new document may register after the request's directory scan has
        // completed. Replay the committed snapshot to this frame without
        // enumerating the same directories again for every screen/hello.
        let directoryProperties = currentResourceProperties().fetchAll.sorted { $0.name < $1.name }
        for directory in directoryProperties {
            // No committed source means this document has no file list to replay.
            guard let snapshot = directorySnapshotsByProperty[directory.name],
                  let sourcePath = snapshot.sourceDirectoryPath, let request = currentRequest,
                  !directory.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let current = WebWallpaperResourceGrant.authorizedURL(URL(fileURLWithPath: directory.path),
                    kind: .directory, rootURL: request.rootURL, grants: request.resourceGrants),
                  sourcePath == current.path else { continue }
            let property = WebWallpaperHostSupport.javaScriptQuotedString(directory.name)
            let files = snapshot.replayFileArray()
            script += "\nwindow.__myWallpaperNotifyDirectoryFilesChanged(\(property), \(files), []);"
        }
        if !directoryAccessErrorsByProperty.isEmpty {
            let targetScreenID = screenID(for: webView)
            for directory in directoryProperties {
                let key = DirectoryAccessErrorKey(propertyName: directory.name, screenID: targetScreenID)
                guard let index = directoryAccessErrorsByProperty.index(forKey: key) else { continue }
                let (storedKey, error) = directoryAccessErrorsByProperty[index]
                let property = WebWallpaperHostSupport.javaScriptQuotedString(storedKey.propertyName)
                let message = WebWallpaperHostSupport.javaScriptQuotedString(error)
                script += "\nwindow.__myWallpaperNotifyDirectoryAccessError(\(property), \(message));"
            }
        }
        return script
    }

    /// D5 唯一推送投递面：逐已注册 endpoint 定向 evaluateJavaScript（.page
    /// world，与注入面同 world）。请求回包不经此路（只回发送 frame）；单个
    /// endpoint 失败只丢弃该次投递，撤销权在租约 challenge（避免脚本瞬时
    /// 异常误杀 endpoint）。
    func deliverStatePush(
        to webView: WKWebView,
        scriptFor: (WebWallpaperFrameEndpointRegistry.Endpoint) -> String
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        for endpoint in frameEndpointRegistry.endpoints(in: webView) {
            guard endpoint.isLeaseValid(now: now) else {
                frameEndpointRegistry.revoke(token: endpoint.token, in: webView)
                refreshSystemMediaSubscription()
                refreshAudioSpectrumDemand()
                continue
            }
            webView.evaluateJavaScript(
                scriptFor(endpoint),
                in: endpoint.frameInfo,
                in: .page
            ) { _ in }
        }
    }

    /// 接收端单调序号包装：乱序/重复推送在 frame 内直接丢弃（属性/暂停保持
    /// 序号有序）。
    func sequencedPushScript(_ body: String, sequence: Int64, documentNonce: String? = nil) -> String {
        let documentCheck = documentNonce.map {
            "if (window.__myWallpaperHostFrameDocumentNonce !== \(WebWallpaperHostSupport.javaScriptQuotedString($0))) return;"
        } ?? ""
        return """
        (() => {
          \(documentCheck)
          const sequence = \(sequence);
          if (typeof window.__mwxHostPushSequence === 'number' && sequence <= window.__mwxHostPushSequence) return;
          window.__mwxHostPushSequence = sequence;
          \(body)
        })();
        """
    }

    func screenForGeneralProperties(_ screenID: CGDirectDisplayID?) -> NSScreen? {
        screenID.flatMap { targetID in
            NSScreen.screens.first { Self.screenID(for: $0) == targetID }
        } ?? NSScreen.main
    }

    func generalPropertiesPushBody(for webView: WKWebView, beforeResume: Bool = false) -> String {
        let screenID = screenID(for: webView)
        return generalPropertiesPushBody(for: screenForGeneralProperties(screenID), screenID: screenID,
                                         beforeResume: beforeResume)
    }

    func generalPropertiesPushBody(for screen: NSScreen?, screenID: CGDirectDisplayID?, beforeResume: Bool = false) -> String {
        let properties = WebWallpaperHostSupport.javaScriptQuotedString(
            currentGeneralPropertiesJSON(for: screen, screenID: screenID))
        let delivery = beforeResume ? ", true" : ""
        return "window.__myWallpaperReceiveGeneralProperties(JSON.parse(\(properties))\(delivery));"
    }

    /// 频谱推送：每 endpoint 同时至多一个在途定向调用，期间只保留最新一份，
    /// 慢 frame 不形成无界积压（D5）。
    func pushAudioSpectrum(_ push: WebWallpaperSpectrumPush, to webView: WKWebView) {
        let now = ProcessInfo.processInfo.systemUptime
        for endpoint in frameEndpointRegistry.endpoints(in: webView) {
            guard endpoint.isLeaseValid(now: now) else {
                frameEndpointRegistry.revoke(token: endpoint.token, in: webView)
                refreshSystemMediaSubscription()
                refreshAudioSpectrumDemand()
                continue
            }
            guard endpoint.audioDemandActive else { continue }
            deliverAudioSpectrum(push, to: endpoint, webView: webView)
        }
    }

    /// A demand withdrawal is a single control push, even if there are no
    /// remaining audio consumers. Its newer sequence also rejects a delayed
    /// older spectrum evaluation in the document; no new stream is scheduled.
    func clearAudioSpectrum(to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint, webView: WKWebView) {
        endpoint.pendingSpectrumPush = nil
        guard endpoint.isLeaseValid(now: ProcessInfo.processInfo.systemUptime),
              frameEndpointRegistry.contains(endpoint, in: webView) else { return }
        webView.evaluateJavaScript(
            sequencedPushScript("window.__myWallpaperPushAudioSpectrum(new Array(128).fill(0));",
                                sequence: endpoint.advancePushSequence()),
            in: endpoint.frameInfo, in: .page
        ) { _ in }
    }

    private func deliverAudioSpectrum(
        _ push: WebWallpaperSpectrumPush,
        to endpoint: WebWallpaperFrameEndpointRegistry.Endpoint,
        webView: WKWebView
    ) {
        guard endpoint.isSpectrumDeliveryInFlight == false else {
            endpoint.pendingSpectrumPush = push
            return
        }
        endpoint.beginSpectrumDelivery()
        let script = sequencedPushScript(
            push.scriptBody(),
            sequence: endpoint.advancePushSequence()
        )
        webView.evaluateJavaScript(script, in: endpoint.frameInfo, in: .page) { [weak self, weak webView, weak endpoint] _ in
            Task { @MainActor in
                guard let endpoint else { return }
                endpoint.endSpectrumDelivery()
                // An old WebKit completion may arrive after navigation, teardown
                // or lease expiry retired its endpoint. It cannot flush that
                // document's pending values into a later delivery generation.
                guard let self, let webView, endpoint.audioDemandActive,
                      endpoint.isLeaseValid(now: ProcessInfo.processInfo.systemUptime),
                      self.frameEndpointRegistry.contains(endpoint, in: webView) else {
                    endpoint.pendingSpectrumPush = nil
                    return
                }
                if let pending = endpoint.pendingSpectrumPush {
                    endpoint.pendingSpectrumPush = nil
                    self.deliverAudioSpectrum(pending, to: endpoint, webView: webView)
                }
            }
        }
    }

    /// 租约续约心跳（宿主调度，暂停期间照常）：向每个 endpoint 发 token
    /// challenge，receiver 校验本地 token 后才续租；失效 frame（子导航/进程
    /// 退出）的 challenge 报错即撤销。无 endpoint 时停止心跳。
    func ensureFrameEndpointLeaseRenewalTimer() {
        guard frameEndpointLeaseRenewalTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + WebWallpaperFrameEndpointRegistry.leaseRenewalInterval,
            repeating: WebWallpaperFrameEndpointRegistry.leaseRenewalInterval
        )
        timer.setEventHandler { [weak self] in
            self?.renewFrameEndpointLeases()
        }
        timer.resume()
        frameEndpointLeaseRenewalTimer = timer
    }

    func stopFrameEndpointLeaseRenewalTimer() {
        frameEndpointLeaseRenewalTimer?.cancel()
        frameEndpointLeaseRenewalTimer = nil
    }

    private func renewFrameEndpointLeases() {
        guard frameEndpointRegistry.hasAnyEndpoints else {
            stopFrameEndpointLeaseRenewalTimer()
            refreshSystemMediaSubscription()
            refreshAudioSpectrumDemand()
            return
        }
        forEachWebView { webView in
            let now = ProcessInfo.processInfo.systemUptime
            for endpoint in self.frameEndpointRegistry.endpoints(in: webView) {
                guard endpoint.isLeaseValid(now: now) else {
                    self.frameEndpointRegistry.revoke(token: endpoint.token, in: webView)
                    self.refreshSystemMediaSubscription()
                    self.refreshAudioSpectrumDemand()
                    continue
                }
                let tokenLiteral = WebWallpaperHostSupport.javaScriptQuotedString(endpoint.token)
                let routingGeneration = endpoint.routingGeneration
                // 校验收口在 JS 侧唯一 helper（BootstrapFoundation）：token 不匹配
                // 直接抛错，宿主据失败撤销该 endpoint；helper 缺失同样抛错，仍按
                // 失败撤销，不放宽。
                webView.evaluateJavaScript(
                    "window.__myWallpaperHostFrameEndpointChallenge(\(tokenLiteral));",
                    in: endpoint.frameInfo,
                    in: .page
                ) { [weak self, weak webView, weak endpoint] result in
                    Task { @MainActor in
                        guard let self, let webView, let endpoint,
                              self.frameEndpointRegistry.contains(endpoint, in: webView),
                              endpoint.routingGeneration == routingGeneration else { return }
                        switch result {
                        case .success:
                            self.frameEndpointRegistry.renewLease(token: endpoint.token, in: webView)
                        case .failure:
                            self.frameEndpointRegistry.revoke(token: endpoint.token, in: webView)
                            self.refreshSystemMediaSubscription()
                            self.refreshAudioSpectrumDemand()
                        }
                    }
                }
            }
        }
    }

    /// 网络桥接回包：只回发送请求的那个 frame（D5）。`frameInfo` 是请求消息
    /// 捕获的发送时 frame 身份，body 自称的任何 frame ID 都不参与路由；frame
    /// 已失效（子导航/进程退出/surface 拆除）时回包就地取消，不改发主 frame，
    /// 迟到回包不得到达替代文档。
    func resolveNetworkRequest(
        requestID: String,
        payload: [String: Any],
        webView: WKWebView,
        frameInfo: WKFrameInfo
    ) {
        guard requestID.isEmpty == false else { return }
        var responsePayload = payload
        responsePayload["requestID"] = requestID
        guard let data = try? JSONSerialization.data(withJSONObject: responsePayload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        webView.evaluateJavaScript(
            "window.__myWallpaperResolveNetworkRequest(\(json));",
            in: frameInfo,
            in: .page
        ) { [weak self] result in
            guard let self, case let .failure(error) = result else { return }
#if DEBUG
            self.recordDiagnostic(
                type: "frame.reply.invalid",
                severity: .info,
                message: "network reply dropped: \(error.localizedDescription)",
                screenID: self.screenID(for: webView),
                url: webView.url?.absoluteString
            )
#endif
        }
    }
}
