import Foundation
import WebKit
import Darwin

/// scheme task 的交付：resolve 与读文件在 IO 队列，didReceive/didFinish 回主线程。
extension WebWallpaperLocalSchemeHandler {
    private enum PreparedDelivery {
        case ready(PreparedResponse)
        case failure(Error)

        /// 取消发生在交付之前时，已打开的句柄必须显式关闭。
        func closeStreamedHandle() {
            guard case let .ready(prepared) = self else { return }
            try? prepared.body.continuation?.handle.close()
        }
    }

    private enum ResponseBody {
        case empty
        case chunk(ResponseChunk)
        case stream(ResponseStream)

        var continuation: ResponseStream? {
            switch self {
            case .empty: nil
            case let .chunk(chunk): chunk.continuation
            case let .stream(stream): stream
            }
        }
    }

    private struct ResponseChunk {
        let bytes: Data?
        let continuation: ResponseStream?
    }

    private struct ResponseStream {
        let handle: FileHandle
        let remaining: Int64

        func readChunk() -> ResponseChunk {
            let count = Int(min(Int64(WebWallpaperLocalSchemeHandler.deliveryChunkSize), remaining))
            guard let bytes = try? handle.read(upToCount: count), !bytes.isEmpty else {
                return ResponseChunk(bytes: nil, continuation: nil)
            }
            let unread = remaining - Int64(bytes.count)
            return ResponseChunk(bytes: bytes,
                continuation: unread > 0 ? ResponseStream(handle: handle, remaining: unread) : nil)
        }
    }

    private struct PreparedResponse {
        let response: HTTPURLResponse
        var resource: ResolvedResource
        let body: ResponseBody
        let cssServedDiagnostic: String?
    }

    /// `stop` 后不再回调：取消身份在交付链路每一步前复查。
    func startDelivery(
        for request: URLRequest,
        requestURL: URL,
        isHeadRequest: Bool,
        to urlSchemeTask: any WKURLSchemeTask,
        cancellation: RequestCancellation,
        webView: WKWebView
    ) {
        // 诊断出口在调用线程取一次，后台 prepare 不再读同一属性。
        let diagnosticHandler: WebRuntimeDiagnosticHandler? = self.diagnosticHandler
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard !cancellation.isCancelled else {
                DispatchQueue.main.async { self.finishRequest(urlSchemeTask) }
                return
            }
            let delivery = self.prepareDelivery(
                for: request,
                requestURL: requestURL,
                isHeadRequest: isHeadRequest,
                diagnosticHandler: diagnosticHandler
            )
            DispatchQueue.main.async {
                guard cancellation.isCancelled == false else {
                    // 被 stop 的请求不再交付，但拒绝原因仍要记账（改前 resolve 期即记账）。
                    if case let .failure(error) = delivery, let denied = error as? AccessDenied {

#if DEBUG
self.recordDeny(denied)
#endif

                    }
                    delivery.closeStreamedHandle()
                    self.finishRequest(urlSchemeTask)
                    return
                }
                self.deliver(
                    delivery,
                    requestURL: requestURL,
                    to: urlSchemeTask,
                    cancellation: cancellation,
                    webView: webView
                )
            }
        }
    }

    private func prepareDelivery(
        for request: URLRequest,
        requestURL: URL,
        isHeadRequest: Bool,
        diagnosticHandler: WebRuntimeDiagnosticHandler?
    ) -> PreparedDelivery {
        let outcome = resolveResource(for: requestURL)
        guard var resolved = outcome.resource else {
            return .failure(outcome.denial ?? AccessDenied(
                reason: .invalidURL, requestURL: requestURL, candidateURL: nil, resolvedURL: nil))
        }
        do {
            let ifNoneMatch = request.value(forHTTPHeaderField: "If-None-Match")
            let ifModifiedSince = request.value(forHTTPHeaderField: "If-Modified-Since")
            if let metadata = try prepareMetadataResponse(from: &resolved, request: request,
                requestURL: requestURL, isHeadRequest: isHeadRequest,
                ifNoneMatch: ifNoneMatch, ifModifiedSince: ifModifiedSince) {
                let response: HTTPURLResponse
                if let head = metadata.head {
                    response = try Self.makeResponse(for: requestURL, mimeType: head.mimeType,
                        totalSize: head.totalSize, range: head.range, deliveredLength: Int(head.contentLength),
                        validators: metadata.validators)
                } else {
                    response = try Self.makeNotModifiedResponse(for: requestURL, validators: metadata.validators)
                }
                return .ready(PreparedResponse(
                    response: response, resource: resolved, body: .empty, cssServedDiagnostic: nil))
            }
            let opened = try openResponseStream(from: resolved, request: request)
            var transferredHandle = false
            defer { if !transferredHandle { try? opened.handle.close() } }
            let resource = opened.resource
            let stat = opened.stat
            let range = opened.range
            let transformsOpenedResponse = opened.transform != .passthrough
            let mimeType = Self.mimeType(pathExtension: opened.pathExtension)
            let validators = Self.responseValidators(for: stat)
            if !isHeadRequest, Self.isNotModified(
                ifNoneMatch: ifNoneMatch, ifModifiedSince: ifModifiedSince, validators: validators) {
                return .ready(PreparedResponse(
                    response: try Self.makeNotModifiedResponse(for: requestURL, validators: validators),
                    resource: resource, body: .empty, cssServedDiagnostic: nil))
            }
            let body: ResponseBody
            let responseSize: Int64
            let deliveredLength: Int
            if !transformsOpenedResponse {
                responseSize = stat.fileSize
                deliveredLength = Int(opened.length)
                if isHeadRequest || opened.length == 0 {
                    body = .empty
                } else {
                    let stream = ResponseStream(handle: opened.handle, remaining: opened.length)
                    body = range == nil && opened.length <= Self.inlineBodyLimit && request.httpMethod == "GET"
                        ? .chunk(stream.readChunk()) : .stream(stream)
                }
            } else {
                let data = try Self.readResponseData(from: opened.handle, transform: opened.transform, range: nil)
                body = isHeadRequest || data.isEmpty ? .empty : .chunk(ResponseChunk(bytes: data, continuation: nil))
                responseSize = Int64(data.count)
                deliveredLength = data.count
            }
            let prepared = PreparedResponse(response: try Self.makeResponse(for: requestURL,
                mimeType: mimeType, totalSize: responseSize,
                range: range, deliveredLength: deliveredLength, acceptsRanges: !transformsOpenedResponse,
                validators: validators), resource: resource, body: body,
                cssServedDiagnostic: Self.cssServedDiagnostic(fileURL: resource.fileURL, fileSize: stat.fileSize,
                    mimeType: mimeType, deliveredLength: deliveredLength, range: range))
            transferredHandle = body.continuation != nil
#if DEBUG
            if resource.didTraverseSymlink {
                diagnosticHandler?("local-resource-symlink", .warning,
                    "symlink_inside_allowed_root matchedRoot=\(resource.matchedRootPath) resolved=\(resource.fileURL.path)", requestURL)
            }
#endif
            return .ready(prepared)
        } catch {
            return .failure(error)
        }
    }

    private func deliver(
        _ delivery: PreparedDelivery,
        requestURL: URL,
        to urlSchemeTask: any WKURLSchemeTask,
        cancellation: RequestCancellation,
        webView: WKWebView
    ) {
        guard !cancellation.isCancelled else {
            delivery.closeStreamedHandle()
            finishRequest(urlSchemeTask)
            return
        }
        switch delivery {
        case let .failure(error):
            // 416 先行：不可满足的 Range 是可恢复协议响应，不走
            // didFailWithError——那会触发媒体源摘除（pause+摘 src），
            // 把"seek 越界可重验证"变成资源永久死亡。
            if case let LocalSchemeError.rangeNotSatisfiable(totalSize) = error,
               let notSatisfiableResponse = try? Self.makeRangeNotSatisfiableResponse(
                   for: requestURL,
                   totalSize: totalSize
               ) {
                urlSchemeTask.didReceive(notSatisfiableResponse)
                guard !cancellation.isCancelled else { finishRequest(urlSchemeTask); return }
                finishRequest(urlSchemeTask)
                urlSchemeTask.didFinish()
#if DEBUG
                diagnosticHandler?("local-resource.range-not-satisfiable", .info, "totalSize=\(totalSize)", requestURL)
#endif
                return
            }
            if let denied = error as? AccessDenied {

#if DEBUG
recordDeny(denied)
#endif

            } else {
#if DEBUG
                diagnosticHandler?("local-resource-error", .warning, error.localizedDescription, requestURL)
#endif
            }
            silenceFailedMediaRequestIfNeeded(requestURL: requestURL, in: webView)
            finishRequest(urlSchemeTask)
            urlSchemeTask.didFailWithError(error)
        case let .ready(prepared):
            if readableRootsSnapshot().generation != prepared.resource.authorizationGeneration {
                ioQueue.async {
                    let resource = self.revalidatedResource(prepared.resource)
                    DispatchQueue.main.async {
                        guard let resource else {
                            delivery.closeStreamedHandle()
                            self.deliver(.failure(AccessDenied(reason: .outsideAllowedRoots, requestURL: requestURL,
                                candidateURL: prepared.resource.fileURL, resolvedURL: prepared.resource.fileURL)),
                                requestURL: requestURL, to: urlSchemeTask, cancellation: cancellation, webView: webView)
                            return
                        }
                        var refreshed = prepared
                        refreshed.resource = resource
                        self.deliver(.ready(refreshed), requestURL: requestURL, to: urlSchemeTask,
                            cancellation: cancellation, webView: webView)
                    }
                }
                return
            }
#if DEBUG
            if let message = prepared.cssServedDiagnostic, shouldRecordServedDiagnostic(for: requestURL) {
                diagnosticHandler?("local-resource.served", .info, message, requestURL)
            }
#endif
            urlSchemeTask.didReceive(prepared.response)
            switch prepared.body {
            case .empty:
                finishRequest(urlSchemeTask)
                if !cancellation.isCancelled { urlSchemeTask.didFinish() }
            case let .stream(stream):
                streamNextChunk(from: stream, to: urlSchemeTask,
                    cancellation: cancellation, resource: prepared.resource)
            case let .chunk(chunk):
                deliverChunk(chunk, to: urlSchemeTask, cancellation: cancellation, resource: prepared.resource)
            }
        }
    }

    /// Read on IO, publish on main. A changed grant set revalidates only this
    /// pinned resource; unrelated property resources do not interrupt its stream.
    private func streamNextChunk(
        from stream: ResponseStream,
        to urlSchemeTask: any WKURLSchemeTask,
        cancellation: RequestCancellation, resource: ResolvedResource
    ) {
        guard !cancellation.isCancelled else {
            try? stream.handle.close()
            finishRequest(urlSchemeTask)
            return
        }
        ioQueue.async { [weak self] in
            guard let self else { try? stream.handle.close(); return }
            guard !cancellation.isCancelled else {
                try? stream.handle.close()
                DispatchQueue.main.async { self.finishRequest(urlSchemeTask) }
                return
            }
            let current = self.readableRootsSnapshot().generation == resource.authorizationGeneration
                ? resource : self.revalidatedResource(resource)
            guard let current else {
                try? stream.handle.close()
                DispatchQueue.main.async {
                    self.finishRequest(urlSchemeTask)
                    if !cancellation.isCancelled {
                        urlSchemeTask.didFailWithError(AccessDenied(reason: .outsideAllowedRoots,
                            requestURL: urlSchemeTask.request.url ?? resource.fileURL,
                            candidateURL: resource.fileURL, resolvedURL: resource.fileURL))
                    }
                }
                return
            }
            let chunk = stream.readChunk()
            if chunk.continuation == nil { try? stream.handle.close() }
            DispatchQueue.main.async {
                self.deliverChunk(chunk, to: urlSchemeTask,
                    cancellation: cancellation, resource: current)
            }
        }
    }

    private func deliverChunk(
        _ chunk: ResponseChunk,
        to urlSchemeTask: any WKURLSchemeTask, cancellation: RequestCancellation,
        resource: ResolvedResource
    ) {
        guard !cancellation.isCancelled else {
            try? chunk.continuation?.handle.close()
            finishRequest(urlSchemeTask)
            return
        }
        if readableRootsSnapshot().generation != resource.authorizationGeneration {
            ioQueue.async {
                let current = self.revalidatedResource(resource)
                DispatchQueue.main.async {
                    guard let current else {
                        try? chunk.continuation?.handle.close()
                        self.finishRequest(urlSchemeTask)
                        if !cancellation.isCancelled {
                            urlSchemeTask.didFailWithError(AccessDenied(reason: .outsideAllowedRoots,
                                requestURL: urlSchemeTask.request.url ?? resource.fileURL,
                                candidateURL: resource.fileURL, resolvedURL: resource.fileURL))
                        }
                        return
                    }
                    self.deliverChunk(chunk, to: urlSchemeTask,
                        cancellation: cancellation, resource: current)
                }
            }
            return
        }
        guard let bytes = chunk.bytes else {
            finishRequest(urlSchemeTask)
            urlSchemeTask.didFailWithError(LocalSchemeError.truncatedDuringDelivery)
            return
        }
        urlSchemeTask.didReceive(bytes)
        if let next = chunk.continuation {
            streamNextChunk(from: next, to: urlSchemeTask, cancellation: cancellation, resource: resource)
            return
        }
        // didReceive 可同步触发 WebKit stop；末块也不能再回调 didFinish。
        finishRequest(urlSchemeTask)
        if !cancellation.isCancelled { urlSchemeTask.didFinish() }
    }

    struct MetadataResponse {
        struct Head {
            let mimeType: String
            let totalSize: Int64
            let range: ClosedRange<Int64>?
            var contentLength: Int64 { range.map { $0.upperBound - $0.lowerBound + 1 } ?? totalSize }
        }

        let validators: ResponseValidators
        let head: Head? // nil for a reusable 304
    }

    /// HEAD and a reusable 304 can be answered without opening the file.
    /// On a miss, the body owner receives the same rechecked path and still validates its own FD.
    func prepareMetadataResponse(
        from resource: inout ResolvedResource, request: URLRequest, requestURL: URL,
        isHeadRequest: Bool, ifNoneMatch: String?, ifModifiedSince: String?
    ) throws -> MetadataResponse? {
        guard (isHeadRequest && !WebWallpaperResponseTransformer.supportsTransformation(for: resource.fileURL))
            || (!isHeadRequest && (ifNoneMatch != nil || ifModifiedSince != nil)) else { return nil }

        if let current = revalidatedResource(resource) {
            resource = current
        } else {
            let refreshed = resolveResource(for: requestURL, refreshCachedResolution: true)
            guard let current = refreshed.resource else {
                throw refreshed.denial ?? AccessDenied(reason: .invalidURL, requestURL: requestURL,
                    candidateURL: nil, resolvedURL: nil)
            }
            resource = current
        }
        guard let stat = Self.fileStat(for: resource.fileURL) else { throw LocalSchemeError.unreadableFileSize }
        let validators = Self.responseValidators(for: stat)
        if !isHeadRequest {
            guard Self.isNotModified(ifNoneMatch: ifNoneMatch, ifModifiedSince: ifModifiedSince,
                validators: validators) else { return nil }
            return MetadataResponse(validators: validators, head: nil)
        }
        let extensionName = resource.fileURL.pathExtension
        guard WebWallpaperResponseTransformer.Kind(pathExtension: extensionName) == .passthrough else { return nil }
        let range = try Self.byteRange(for: request, fileStat: stat)
        return MetadataResponse(validators: validators,
            head: .init(mimeType: Self.mimeType(pathExtension: extensionName), totalSize: stat.fileSize, range: range))
    }

    struct OpenedResource {
        let resource: ResolvedResource
        let handle: FileHandle
        let stat: FileStat
        let range: ClosedRange<Int64>?
        let length: Int64
        let pathExtension: String
        let transform: WebWallpaperResponseTransformer.Kind
    }

    /// Bind the actual opened file once, then keep this handle through body
    /// transformation or streaming. A grant revision does not detect a path
    /// replaced by a symlink; FD pathname and regular-file facts do.
    func openResponseStream(
        from resource: ResolvedResource, request: URLRequest
    ) throws -> OpenedResource {
        var resource = resource
        var descriptor = Darwin.open(resource.fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            let openError = errno
            guard (openError == ENOENT || openError == ENOTDIR), let requestURL = request.url else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(openError))
            }
            // A cached location can disappear while a current spelling or
            // compatibility candidate exists. Retry the original resolver once
            // only after a real missing-path open; authorization failures below
            // never enter this branch or search for another candidate.
            let refreshed = resolveResource(for: requestURL,
                refreshCachedResolution: true)
            guard let current = refreshed.resource else {
                throw refreshed.denial ?? AccessDenied(reason: .invalidURL, requestURL: requestURL,
                    candidateURL: nil, resolvedURL: nil)
            }
            resource = current
            descriptor = Darwin.open(resource.fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            var facts = stat()
            guard fstat(descriptor, &facts) == 0, facts.st_size >= 0 else {
                throw LocalSchemeError.unreadableFileSize
            }
            guard facts.st_mode & S_IFMT == S_IFREG else {
                throw AccessDenied(reason: .notRegularFile, requestURL: request.url ?? resource.fileURL,
                    candidateURL: resource.fileURL, resolvedURL: resource.fileURL)
            }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &path) == 0 else { throw LocalSchemeError.unreadableFileSize }
            let actualURL = URL(fileURLWithPath: String(
                decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).standardizedFileURL
            let (grants, generation) = readableRootsSnapshot()
            guard let matchedRootPath = matchedReadableRootPath(for: actualURL, roots: grants) else {
                throw AccessDenied(reason: .outsideAllowedRoots, requestURL: request.url ?? resource.fileURL,
                    candidateURL: resource.fileURL, resolvedURL: actualURL)
            }
            let didTraverseSymlink = resource.didTraverseSymlink
                || Self.isMaterialPathRewrite(from: resource.fileURL.path, to: actualURL.path)
            guard !strictSymlinkPolicy || !didTraverseSymlink else {
                throw AccessDenied(reason: .symlinkRejected, requestURL: request.url ?? resource.fileURL,
                    candidateURL: resource.fileURL, resolvedURL: actualURL)
            }
            let current = ResolvedResource(fileURL: actualURL, didTraverseSymlink: didTraverseSymlink,
                matchedRootPath: matchedRootPath, authorizationGeneration: generation)
            let fileStat = FileStat(facts)
            let pathExtension = actualURL.pathExtension
            let transform = WebWallpaperResponseTransformer.Kind(pathExtension: pathExtension)
            let range = transform == .passthrough ? try Self.byteRange(for: request, fileStat: fileStat) : nil
            if let range { try handle.seek(toOffset: UInt64(range.lowerBound)) }
            return OpenedResource(resource: current, handle: handle, stat: fileStat, range: range,
                length: range.map { $0.upperBound - $0.lowerBound + 1 } ?? fileStat.fileSize,
                pathExtension: pathExtension, transform: transform)
        } catch {
            try? handle.close()
            throw error
        }
    }

    static func byteRange(for request: URLRequest, fileStat: FileStat) throws -> ClosedRange<Int64>? {
        let totalSize = fileStat.fileSize
        guard totalSize > 0 else { return nil }
        guard let headerValue = request.value(forHTTPHeaderField: "Range")?.trimmingCharacters(in: .whitespacesAndNewlines),
              headerValue.isEmpty == false else {
            return nil
        }
        // A date has only second precision here; it cannot prove this is the
        // same file version. Resume only against the exact, strong FD tag.
        if request.httpMethod == "GET", let validator = request.value(forHTTPHeaderField: "If-Range"),
           validator.trimmingCharacters(in: .whitespacesAndNewlines) != fileStat.entityTag {
            return nil
        }
        guard headerValue.hasPrefix("bytes=") else {
            throw LocalSchemeError.invalidRangeHeader
        }
        let rawRange = String(headerValue.dropFirst("bytes=".count))
        guard rawRange.contains(",") == false else {
            throw LocalSchemeError.unsupportedMultipartRange
        }
        let components = rawRange.split(separator: "-", omittingEmptySubsequences: false)
        guard components.count == 2 else {
            throw LocalSchemeError.invalidRangeHeader
        }

        let lowerText = String(components[0])
        let upperText = String(components[1])

        if lowerText.isEmpty {
            guard let suffixLength = Int64(upperText), suffixLength > 0 else {
                throw LocalSchemeError.invalidRangeHeader
            }
            let clampedLength = min(suffixLength, totalSize)
            let start = max(0, totalSize - clampedLength)
            return start...(totalSize - 1)
        }

        guard let start = Int64(lowerText), start >= 0, start < totalSize else {
            throw LocalSchemeError.rangeNotSatisfiable(totalSize: totalSize)
        }

        let end: Int64
        if upperText.isEmpty {
            end = totalSize - 1
        } else {
            guard let requestedEnd = Int64(upperText), requestedEnd >= start else {
                throw LocalSchemeError.invalidRangeHeader
            }
            end = min(requestedEnd, totalSize - 1)
        }
        return start...end
    }

    static func readResponseData(from fileHandle: FileHandle, transform: WebWallpaperResponseTransformer.Kind,
                                 range: ClosedRange<Int64>?) throws -> Data {
        let data: Data
        if let range {
            let length = Int(range.upperBound - range.lowerBound + 1)
            data = try fileHandle.read(upToCount: length) ?? Data()
        } else {
            data = try fileHandle.readToEnd() ?? Data()
        }
        guard range == nil else { return data }
        return WebWallpaperResponseTransformer.transform(data, kind: transform)
    }

    static func makeResponse(
        for requestURL: URL,
        mimeType: String,
        totalSize: Int64,
        range: ClosedRange<Int64>?,
        deliveredLength: Int,
        acceptsRanges: Bool = true,
        validators: ResponseValidators? = nil
    ) throws -> HTTPURLResponse {
        var headers: [String: String] = [
            "Content-Type": mimeType,
            "Cache-Control": "no-cache"
        ]
        if let validators {
            headers["ETag"] = validators.entityTag
            if let lastModified = validators.lastModified {
                headers["Last-Modified"] = lastModified
            }
        }
        if acceptsRanges {
            headers["Accept-Ranges"] = "bytes"
        }
        let statusCode: Int
        if let range {
            statusCode = 206
            headers["Content-Length"] = String(deliveredLength)
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(totalSize)"
        } else {
            statusCode = 200
            headers["Content-Length"] = String(totalSize)
        }
        guard let response = HTTPURLResponse(
            url: requestURL,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            throw LocalSchemeError.invalidResponse
        }
        return response
    }

    /// 304 只回验证器与缓存指令，不带正文与 Content-Length。
    static func makeNotModifiedResponse(for requestURL: URL, validators: ResponseValidators) throws -> HTTPURLResponse {
        var headers: [String: String] = [
            "Cache-Control": "no-cache",
            "ETag": validators.entityTag
        ]
        if let lastModified = validators.lastModified {
            headers["Last-Modified"] = lastModified
        }
        guard let response = HTTPURLResponse(
            url: requestURL,
            statusCode: 304,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            throw LocalSchemeError.invalidResponse
        }
        return response
    }

    /// 416（RFC 9110 §14.2）：不可满足的 Range 带
    /// `Content-Range: bytes */总长`、零长度正文——媒体 seek 越界（文件在
    /// 会话中被替换短版）是可恢复协议响应，客户端可据此重验证资源尺寸。
    static func makeRangeNotSatisfiableResponse(for requestURL: URL, totalSize: Int64) throws -> HTTPURLResponse {
        guard let response = HTTPURLResponse(
            url: requestURL,
            statusCode: 416,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Length": "0",
                "Content-Range": "bytes */\(totalSize)"
            ]
        ) else {
            throw LocalSchemeError.invalidResponse
        }
        return response
    }

}
