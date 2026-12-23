//
//  WebWallpaperLoopbackServer+Connection.swift
//  MyWallpaperX
//

import Foundation
import Network

extension WebWallpaperLoopbackServer {
    /// 单个连接的全部可变状态；只在 `queue` 上访问，因此不同连接互不阻塞。
    final class ConnectionContext {
        let connection: NWConnection
        let queue: DispatchQueue
        let cancellation: WebWallpaperLocalSchemeHandler.RequestCancellation
        var bufferedRequestData = Data()
        var servedRequestCount = 0
        var idleTimeoutWorkItem: DispatchWorkItem?
        /// 当前请求头阶段已扫描过的起始偏移：收据只追加，终结符搜索从上一轮
        /// 尾部回退 3 字节继续，避免对整个增长缓冲反复全扫（O(n²)）。
        var headerScanStartIndex: Int = 0
        /// 当前请求头阶段是否已武装空闲超时；每阶段只武装一次，收集期间
        /// 不再按收据重挂（滴流字节不能无限续命）。
        var headerTimeoutArmed = false

        init(connection: NWConnection, queue: DispatchQueue,
             cancellation: WebWallpaperLocalSchemeHandler.RequestCancellation) {
            self.connection = connection
            self.queue = queue
            self.cancellation = cancellation
        }
    }

    /// 完整响应超过该长度时流式发送；Range 始终以有限窗口分块。
    static let connectionChunkSize = 1 << 20
    static let maxBufferedResourceBytes = Int64(4 * connectionChunkSize)
    static let largeFileCloseThreshold: Int64 = 64 * 1024 * 1024
    static let maxRequestsPerConnection = 64
    static let idleConnectionTimeout: TimeInterval = 5
    static let headerTerminator = Data("\r\n\r\n".utf8)
    /// 未完成请求头的累积上限：授权检查发生在头收集完成之后，未认证的
    /// 本机连接不得在等待 `\r\n\r\n` 期间无限占内存。
    static let maxRequestHeaderBytes = 64 * 1024

    /// listener 的 accept 队列在这里交棒：连接后续读写都在自己的串行队列上。
    func handle(_ connection: NWConnection, admissionID: UUID) {
        // 连接数上限：WKWebView 对单 host 的并发远低于该值，超限连接只可能
        // 来自本机进程的可用性攻击面（每连接一个串行队列与 FD），直接拒绝。
        let cancellation = WebWallpaperLocalSchemeHandler.RequestCancellation()
        let queue = DispatchQueue(
            label: "com.songziqiang.MyWallpaperX.web-loopback.connection",
            qos: .userInitiated
        )
        let context = ConnectionContext(connection: connection, queue: queue, cancellation: cancellation)
        let connectionID = UUID()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                cancellation.cancel()
                self?.releaseActiveConnectionSlot(for: connectionID)
            default:
                break
            }
        }
        guard registerAndStartConnection(for: connection, cancellation: cancellation,
            admissionID: admissionID, connectionID: connectionID, queue: queue) else {
            connection.cancel()
            return
        }
        receiveRequest(on: context)
    }

    private func receiveRequest(on context: ConnectionContext, isComplete: Bool = false) {
        guard !context.cancellation.isCancelled else { context.connection.cancel(); return }
        // keep-alive 下同一连接的后续请求（含已到达的 pipelined 字节）直接处理。
        let scanStart = max(0, context.headerScanStartIndex)
        if let headerRange = context.bufferedRequestData.range(
            of: Self.headerTerminator,
            options: [],
            in: scanStart..<context.bufferedRequestData.count
        ) {
            respondToRequestHeader(in: context, headerRange: headerRange)
            return
        }
        // 终结符可能跨收据分界：下一轮从回退一个终结符长度的位置继续扫。
        context.headerScanStartIndex = max(0, context.bufferedRequestData.count - (Self.headerTerminator.count - 1))
        if isComplete {
            sendError(400, message: "bad_request", on: context)
            return
        }
        if context.headerTimeoutArmed == false {
            context.headerTimeoutArmed = true
            scheduleIdleTimeout(for: context)
        }
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data {
                context.bufferedRequestData.append(data)
            }
            guard error == nil else {
                self.sendError(500, message: error?.localizedDescription ?? "receive_failed", on: context)
                return
            }
            guard context.bufferedRequestData.count <= Self.maxRequestHeaderBytes else {
                self.sendError(431, message: "header_too_large", on: context)
                return
            }
            self.receiveRequest(on: context, isComplete: isComplete)
        }
    }

    private func respondToRequestHeader(in context: ConnectionContext, headerRange: Range<Data.Index>) {
        context.idleTimeoutWorkItem?.cancel()
        context.idleTimeoutWorkItem = nil
        let headerData = Data(context.bufferedRequestData[0..<headerRange.lowerBound])
        let leftover = Data(context.bufferedRequestData[headerRange.upperBound...])
        context.bufferedRequestData = Data()
        // 下一请求头阶段重新武装扫描与超时（pipelined leftover 也按新阶段起算）。
        context.headerScanStartIndex = 0
        context.headerTimeoutArmed = false
        guard let requestText = String(data: headerData, encoding: .utf8) else {
            sendError(400, message: "bad_request", on: context)
            return
        }
        respond(to: requestText, leftover: leftover, on: context)
    }

    private func respond(to requestText: String, leftover: Data, on context: ConnectionContext) {
        guard !context.cancellation.isCancelled else { context.connection.cancel(); return }
        let headerLines = requestText.components(separatedBy: "\r\n")
        guard let firstLine = headerLines.first else {
            sendError(400, message: "bad_request", on: context)
            return
        }
        let lineParts = firstLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard lineParts.count >= 2 else {
            sendError(400, message: "bad_request", on: context)
            return
        }
        let method = lineParts[0].uppercased()
        guard method == "GET" || method == "HEAD" else {
            sendError(405, message: "method_not_allowed", on: context)
            return
        }
        let cookieHeader = headerValue(named: "Cookie", in: headerLines)
        guard let requestPath = authorizedRequestPath(lineParts[1], cookieHeader: cookieHeader) else {
#if DEBUG
            diagnosticHandler?("loopback.request.rejected", .warning, "reason=missing_access_token", nil)
#endif
            sendError(403, message: "forbidden", on: context)
            return
        }
        guard let requestURL = URL(string: "mwx-local://wallpaper\(requestPath)") else {
            sendError(400, message: "bad_url", on: context)
            return
        }

        let outcome = schemeHandler.resolveResource(for: requestURL)
        guard let resource = outcome.resource else {
            let denial = outcome.denial ?? WebWallpaperLocalSchemeHandler.AccessDenied(
                reason: .invalidURL,
                requestURL: requestURL,
                candidateURL: nil,
                resolvedURL: nil
            )
#if DEBUG
            schemeHandler.recordDeny(denial)
#endif

            respondWithResourceFailure(denial, requestURL: requestURL, on: context)
            return
        }

        // keep-alive 到量关闭：本连接第 maxRequestsPerConnection 个请求的响应
        // 必须显式声明 `Connection: close`，否则客户端会继续复用随后被关闭的
        // 连接（第 65 个请求以连接错误告终）。声明在 do 之外：catch 里的
        // 416 分支同样要按此复用语义续接。
        let keepAlive = shouldKeepConnectionAlive(headerLines: headerLines, firstLine: firstLine)
            && context.servedRequestCount + 1 < Self.maxRequestsPerConnection
        do {
            try sendResourceResponse(
                resource,
                method: method,
                headerLines: headerLines,
                requestURL: requestURL,
                keepAlive: keepAlive,
                leftover: leftover,
                on: context
            )
        } catch {
            // 不可满足的 Range 是可恢复的协议响应（RFC 9110 §14.2：416 +
            // Content-Range: bytes */总长），不是资源失败——媒体 seek 越界
            //（文件在会话中被替换短版）客户端可据此重验证尺寸。
            if case let WebWallpaperLocalSchemeHandler.LocalSchemeError.rangeNotSatisfiable(totalSize) = error {
#if DEBUG
                diagnosticHandler?("loopback.resource.range-not-satisfiable", .info, "totalSize=\(totalSize)", requestURL)
#endif
                sendRangeNotSatisfiableResponse(totalSize: totalSize, keepAlive: keepAlive, on: context) { [weak self] in
                    self?.continueAfterResponse(on: context, leftover: leftover, keepAlive: keepAlive)
                }
                return
            }
            respondWithResourceFailure(error, requestURL: requestURL, on: context)
        }
    }

    private func sendResourceResponse(
        _ resolved: WebWallpaperLocalSchemeHandler.ResolvedResource,
        method: String,
        headerLines: [String],
        requestURL: URL,
        keepAlive: Bool,
        leftover: Data,
        on context: ConnectionContext
    ) throws {
        var resolved = resolved
        let isHeadRequest = method == "HEAD"
        let ifNoneMatch = headerValue(named: "If-None-Match", in: headerLines)
        let ifModifiedSince = headerValue(named: "If-Modified-Since", in: headerLines)
        var request = URLRequest(url: requestURL)
        if let rangeHeader = headerValue(named: "Range", in: headerLines) {
            request.setValue(rangeHeader, forHTTPHeaderField: "Range")
            if !isHeadRequest {
                for line in headerLines where line.utf8.starts(with: "if-range:".utf8,
                    by: { ($0 >= 65 && $0 <= 90 ? $0 + 32 : $0) == $1 }) {
                    request.setValue(String(decoding: line.utf8.dropFirst(9), as: UTF8.self), forHTTPHeaderField: "If-Range")
                    break
                }
            }
        }
        if (isHeadRequest && !WebWallpaperResponseTransformer.supportsTransformation(for: resolved.fileURL))
            || (!isHeadRequest && (ifNoneMatch != nil || ifModifiedSince != nil)) {
            if let current = schemeHandler.revalidatedResource(resolved) {
                resolved = current
            } else {
                let refreshed = schemeHandler.resolveResource(for: requestURL,
                    refreshCachedResolution: true)
                guard let current = refreshed.resource else {
                    throw refreshed.denial ?? WebWallpaperLocalSchemeHandler.AccessDenied(reason: .invalidURL,
                        requestURL: requestURL, candidateURL: nil, resolvedURL: nil)
                }
                resolved = current
            }
            let resource = resolved
            guard let stat = WebWallpaperLocalSchemeHandler.fileStat(for: resource.fileURL) else {
                throw WebWallpaperLocalSchemeHandler.LocalSchemeError.unreadableFileSize
            }
            let validators = WebWallpaperLocalSchemeHandler.responseValidators(for: stat)
            if !isHeadRequest, WebWallpaperLocalSchemeHandler.isNotModified(
                ifNoneMatch: ifNoneMatch, ifModifiedSince: ifModifiedSince, validators: validators) {
                sendNotModifiedResponse(validators: validators, keepAlive: keepAlive, on: context) { [weak self] in
                    self?.continueAfterResponse(on: context, leftover: leftover, keepAlive: keepAlive)
                }
                return
            }
            if isHeadRequest {
                let pathExtension = resource.fileURL.pathExtension
                if WebWallpaperResponseTransformer.Kind(pathExtension: pathExtension) == .passthrough {
                    let range = try WebWallpaperLocalSchemeHandler.byteRange(for: request, fileStat: stat)
                    sendHTTPResponse(statusCode: range == nil ? 200 : 206,
                        mimeType: WebWallpaperLocalSchemeHandler.mimeType(pathExtension: pathExtension),
                        totalSize: stat.fileSize, range: range, body: Data(),
                        contentLength: range.map { $0.upperBound - $0.lowerBound + 1 } ?? stat.fileSize,
                        acceptsRanges: true, validators: validators, keepAlive: keepAlive, sessionCookie: nil,
                        on: context) { [weak self] in
                            self?.continueAfterResponse(on: context, leftover: leftover, keepAlive: keepAlive)
                        }
                    return
                }
            }
        }
        let opened = try schemeHandler.openResponseStream(from: resolved, request: request)
        var transferredHandle = false
        defer { if !transferredHandle { try? opened.handle.close() } }
        let resource = opened.resource
        let transformsOpenedResponse = opened.transform != .passthrough
        let mimeType = WebWallpaperLocalSchemeHandler.mimeType(pathExtension: opened.pathExtension)
        let validators = WebWallpaperLocalSchemeHandler.responseValidators(for: opened.stat)
        if !isHeadRequest, WebWallpaperLocalSchemeHandler.isNotModified(
            ifNoneMatch: ifNoneMatch, ifModifiedSince: ifModifiedSince, validators: validators) {
            sendNotModifiedResponse(validators: validators, keepAlive: keepAlive, on: context) { [weak self] in
                self?.continueAfterResponse(on: context, leftover: leftover, keepAlive: keepAlive)
            }
            return
        }
        if !isHeadRequest, !transformsOpenedResponse,
           opened.range != nil || opened.stat.fileSize > Self.maxBufferedResourceBytes {
            let closesForSize = opened.range == nil && opened.stat.fileSize > Self.largeFileCloseThreshold
            transferredHandle = true
            streamFile(opened, mimeType: mimeType, validators: validators, requestURL: requestURL,
                keepAlive: keepAlive && !closesForSize, leftover: leftover, on: context)
            return
        }
        let data = try WebWallpaperLocalSchemeHandler.readResponseData(from: opened.handle,
            transform: opened.transform, range: opened.range)
        let body = isHeadRequest ? Data() : data
        if schemeHandler.readableRootsSnapshot().generation != resource.authorizationGeneration,
           schemeHandler.revalidatedResource(resource) == nil {
            throw WebWallpaperLocalSchemeHandler.AccessDenied(reason: .outsideAllowedRoots,
                requestURL: requestURL, candidateURL: resource.fileURL, resolvedURL: resource.fileURL)
        }
        sendHTTPResponse(statusCode: opened.range == nil ? 200 : 206, mimeType: mimeType,
            totalSize: opened.range == nil ? Int64(data.count) : opened.stat.fileSize,
            range: opened.range, body: body, contentLength: Int64(data.count), acceptsRanges: !transformsOpenedResponse,
            validators: validators, keepAlive: keepAlive,
            sessionCookie: mimeType.hasPrefix("text/html") ? accessCookieHeader : nil, on: context) { [weak self] in
                self?.continueAfterResponse(on: context, leftover: leftover, keepAlive: keepAlive)
            }
    }

    private func continueAfterResponse(on context: ConnectionContext, leftover: Data, keepAlive: Bool) {
        context.servedRequestCount += 1
        guard !context.cancellation.isCancelled, keepAlive,
              context.servedRequestCount < Self.maxRequestsPerConnection else {
            context.connection.cancel()
            return
        }
        context.bufferedRequestData = leftover
        receiveRequest(on: context)
    }

    /// HTTP/1.1 且未声明 `Connection: close`、无非零请求体时才复用连接。
    /// 请求体不做解析，带体的请求响应后即关闭，避免把请求体当作下一个请求。
    private func shouldKeepConnectionAlive(headerLines: [String], firstLine: String) -> Bool {
        guard firstLine.hasSuffix("HTTP/1.1") else { return false }
        if let connectionHeader = headerValue(named: "Connection", in: headerLines),
           connectionHeader.lowercased().contains("close") {
            return false
        }
        if let contentLength = headerValue(named: "Content-Length", in: headerLines),
           let length = Int(contentLength),
           length > 0 {
            return false
        }
        return true
    }

    private func respondWithResourceFailure(_ error: Error, requestURL: URL, on context: ConnectionContext) {
#if DEBUG
        if schemeHandler.isOptionalMissingMediaRequest(requestURL) {
            diagnosticHandler?("loopback.resource.optional", .info, error.localizedDescription, requestURL)
        } else {
            diagnosticHandler?("loopback.resource.error", .warning, error.localizedDescription, requestURL)
        }
#endif
        sendError(404, message: error.localizedDescription, on: context)
    }

    /// 206 与完整大文件复用同一背压链；范围、seek 和声明长度同源于已打开句柄。
    private func streamFile(
        _ stream: WebWallpaperLocalSchemeHandler.OpenedResource,
        mimeType: String,
        validators: WebWallpaperLocalSchemeHandler.ResponseValidators,
        requestURL: URL,
        keepAlive: Bool,
        leftover: Data,
        on context: ConnectionContext
    ) {
        guard !context.cancellation.isCancelled else { try? stream.handle.close(); context.connection.cancel(); return }
        var resource = stream.resource
        if schemeHandler.readableRootsSnapshot().generation != resource.authorizationGeneration {
            guard let current = schemeHandler.revalidatedResource(resource) else {
                try? stream.handle.close(); context.connection.cancel(); return
            }
            resource = current
        }
        let deliveredResource = resource
        let sessionCookie = stream.range == nil && stream.stat.fileSize <= Self.largeFileCloseThreshold
            && mimeType.hasPrefix("text/html") ? accessCookieHeader : nil
        sendHTTPResponse(statusCode: stream.range == nil ? 200 : 206, mimeType: mimeType,
            totalSize: stream.stat.fileSize, range: stream.range, body: Data(), contentLength: stream.length,
            acceptsRanges: true, validators: validators, keepAlive: keepAlive, sessionCookie: sessionCookie,
            on: context, failure: { try? stream.handle.close() }) { [weak self] in
            guard let self else { try? stream.handle.close(); return }
            self.streamNextChunk(from: stream.handle, remaining: stream.length, requestURL: requestURL,
                resource: deliveredResource, keepAlive: keepAlive, leftover: leftover, on: context)
        }
    }

    /// 读一块→发一块链式推进；send 完成才读下一块，天然限流不堆积内存。
    private func streamNextChunk(
        from fileHandle: FileHandle,
        remaining: Int64,
        requestURL: URL,
        resource: WebWallpaperLocalSchemeHandler.ResolvedResource,
        keepAlive: Bool,
        leftover: Data,
        on context: ConnectionContext
    ) {
        guard !context.cancellation.isCancelled else {
            try? fileHandle.close()
            context.connection.cancel()
            return
        }
        let current = schemeHandler.readableRootsSnapshot().generation == resource.authorizationGeneration
            ? resource : schemeHandler.revalidatedResource(resource)
        guard var resource = current else {
            try? fileHandle.close()
            context.connection.cancel()
            return
        }
        let chunk = try? fileHandle.read(upToCount: Int(min(Int64(Self.connectionChunkSize), remaining)))
        guard let chunk, chunk.isEmpty == false else {
            try? fileHandle.close()
            // 声明长度尚未读满就 EOF（文件在交付中被改写/截断）：与自定义 scheme
            // 路径的 truncatedDuringDelivery 同语义的失败。响应头已发出、无法再改
            // 状态码，只能留诊断并关闭连接，绝不把截断体当正常结束静默交付。
#if DEBUG
            diagnosticHandler?(
                "loopback.stream.truncated",
                .warning,
                "truncated_during_delivery remaining=\(remaining)",
                requestURL
            )
#endif
            context.connection.cancel()
            return
        }
        if schemeHandler.readableRootsSnapshot().generation != resource.authorizationGeneration {
            guard let current = schemeHandler.revalidatedResource(resource) else {
                try? fileHandle.close()
                context.connection.cancel()
                return
            }
            resource = current
        }
        guard !context.cancellation.isCancelled else {
            try? fileHandle.close()
            context.connection.cancel()
            return
        }
        let deliveredResource = resource
        context.connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { try? fileHandle.close(); return }
            guard error == nil, !context.cancellation.isCancelled else {
                try? fileHandle.close()
                context.connection.cancel()
                return
            }
            let nextRemaining = remaining - Int64(chunk.count)
            guard nextRemaining > 0 else {
                try? fileHandle.close()
                self.finishStream(on: context, keepAlive: keepAlive, leftover: leftover)
                return
            }
            self.streamNextChunk(from: fileHandle, remaining: nextRemaining, requestURL: requestURL,
                resource: deliveredResource, keepAlive: keepAlive, leftover: leftover, on: context)
        })
    }

    /// 按实际响应的连接策略继续原请求队列，或显式写完再关。
    private func finishStream(on context: ConnectionContext, keepAlive: Bool, leftover: Data) {
        if keepAlive {
            continueAfterResponse(on: context, leftover: leftover, keepAlive: true)
            return
        }
        context.connection.send(
            content: nil,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in
                context.connection.cancel()
            }
        )
    }

    private func sendHTTPResponse(
        statusCode: Int,
        mimeType: String,
        totalSize: Int64,
        range: ClosedRange<Int64>?,
        body: Data,
        contentLength: Int64,
        acceptsRanges: Bool,
        validators: WebWallpaperLocalSchemeHandler.ResponseValidators,
        keepAlive: Bool,
        sessionCookie: String?,
        on context: ConnectionContext,
        failure: (() -> Void)? = nil,
        completion: @escaping () -> Void
    ) {
        var headers = [
            "HTTP/1.1 \(statusCode) \(statusText(statusCode))",
            "Content-Type: \(mimeType)",
            "Content-Length: \(contentLength)",
            "Cache-Control: no-cache",
            "ETag: \(validators.entityTag)"
        ]
        if let lastModified = validators.lastModified {
            headers.append("Last-Modified: \(lastModified)")
        }
        if let sessionCookie {
            headers.append("Set-Cookie: \(sessionCookie)")
        }
        if keepAlive == false {
            headers.append("Connection: close")
        }
        if acceptsRanges {
            headers.append("Accept-Ranges: bytes")
        }
        if let range {
            headers.append("Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(totalSize)")
        }
        send(Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body,
            on: context, failure: failure, completion: completion)
    }

    /// 304 不带正文与 Content-Length；同源页面无需 CORS 头。
    private func sendNotModifiedResponse(
        validators: WebWallpaperLocalSchemeHandler.ResponseValidators,
        keepAlive: Bool,
        on context: ConnectionContext,
        completion: @escaping () -> Void
    ) {
        var headers = [
            "HTTP/1.1 304 Not Modified",
            "Cache-Control: no-cache",
            "ETag: \(validators.entityTag)"
        ]
        if let lastModified = validators.lastModified {
            headers.append("Last-Modified: \(lastModified)")
        }
        if keepAlive == false {
            headers.append("Connection: close")
        }
        send(Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8), on: context, completion: completion)
    }

    /// 416 与 scheme 侧同合同：带 `Content-Range: bytes */总长`、零长度正文。
    private func sendRangeNotSatisfiableResponse(
        totalSize: Int64,
        keepAlive: Bool,
        on context: ConnectionContext,
        completion: @escaping () -> Void
    ) {
        var headers = [
            "HTTP/1.1 416 Range Not Satisfiable",
            "Content-Length: 0",
            "Content-Range: bytes */\(totalSize)"
        ]
        if keepAlive == false {
            headers.append("Connection: close")
        }
        send(Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8), on: context, completion: completion)
    }

    private func sendError(_ statusCode: Int, message: String, on context: ConnectionContext) {
        let body = Data(message.utf8)
        let headers = [
            "HTTP/1.1 \(statusCode) \(statusText(statusCode))",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Length: \(body.count)",
            "Connection: close"
        ]
        send(Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body, on: context) {
            context.connection.cancel()
        }
    }

    private func send(_ data: Data, on context: ConnectionContext,
                      failure: (() -> Void)? = nil, completion: @escaping () -> Void) {
        guard !context.cancellation.isCancelled else { failure?(); context.connection.cancel(); return }
        context.connection.send(content: data, completion: .contentProcessed { error in
            guard error == nil, !context.cancellation.isCancelled else {
                failure?()
                context.connection.cancel()
                return
            }
            completion()
        })
    }

    private func scheduleIdleTimeout(for context: ConnectionContext) {
        context.idleTimeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            context.connection.cancel()
        }
        context.idleTimeoutWorkItem = workItem
        context.queue.asyncAfter(deadline: .now() + Self.idleConnectionTimeout, execute: workItem)
    }

}
