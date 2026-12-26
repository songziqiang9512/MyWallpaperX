import AVFoundation
import Combine
import CoreVideo
import Darwin
import Foundation

nonisolated final class TransferProbe: @unchecked Sendable {
    struct Move {
        let source: URL
        let destination: URL
        let sameInode: Bool
        let sourceRemoved: Bool
    }
    static let shared = TransferProbe()
    private let lock = NSLock()
    private var moves: [Move] = []
    private var rejectedAdoptions = 0
    private var heldHTTPFailure: (@Sendable () -> Void)?
    func deliver(_ result: Result<URL, Error>, from url: URL, resume: @escaping @Sendable () -> Void) {
        guard url.path == "/late-error" else { resume(); return }
        guard case let .failure(error) = result, (error as? URLError)?.code == .badServerResponse else {
            preconditionFailure("loopback 404 must settle as a genuine HTTP error before cancellation")
        }
        lock.lock()
        precondition(heldHTTPFailure == nil)
        heldHTTPFailure = resume
        lock.unlock()
    }
    var hasHeldHTTPFailure: Bool {
        lock.lock(); defer { lock.unlock() }; return heldHTTPFailure != nil
    }
    func releaseHTTPFailure() {
        lock.lock()
        let resume = heldHTTPFailure
        heldHTTPFailure = nil
        lock.unlock()
        guard let resume else { preconditionFailure("missing settled HTTP failure") }
        resume()
    }
    static func identity(_ url: URL) -> (UInt64, UInt64)? {
        var value = stat()
        guard stat(url.path, &value) == 0 else { return nil }
        return (UInt64(value.st_dev), UInt64(value.st_ino))
    }
    func moved(from source: URL, to destination: URL, identity original: (UInt64, UInt64)?) {
        let current = Self.identity(destination)
        let same = original != nil && current != nil && original!.0 == current!.0 && original!.1 == current!.1
        lock.lock()
        moves.append(.init(source: source, destination: destination, sameInode: same,
            sourceRemoved: !FileManager.default.fileExists(atPath: source.path)))
        lock.unlock()
    }
    var snapshot: [Move] { lock.lock(); defer { lock.unlock() }; return moves }
    var adoptionFailures: Int { lock.lock(); defer { lock.unlock() }; return rejectedAdoptions }
    func renameStaged(_ staging: URL, to destination: URL) -> Int32 {
        guard destination.lastPathComponent == "adoption-failure.mp4" else {
            return Darwin.rename(staging.path, destination.path)
        }
        precondition(FileManager.default.fileExists(atPath: staging.path)
            && FileManager.default.fileExists(atPath: destination.path), "adoption fixture needs both actual stage and old file")
        let parent = destination.deletingLastPathComponent()
        var original = stat()
        precondition(stat(parent.path, &original) == 0)
        precondition(chmod(parent.path, 0o555) == 0)
        let result = Darwin.rename(staging.path, destination.path)
        let savedError = errno
        precondition(chmod(parent.path, original.st_mode & 0o7777) == 0)
        if result != 0 {
            lock.lock(); rejectedAdoptions += 1; lock.unlock()
        }
        errno = savedError
        return result
    }
}

// DOWNLOAD_DELEGATE
// API_RESPONSES

nonisolated final class FixedIDProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var base = ""
    nonisolated(unsafe) static var smallBytes = 0
    nonisolated(unsafe) static var invalidSmallRetry = false
    private static let lock = NSLock()
    nonisolated(unsafe) private static var IDs: [String] = []
    static var requestedIDs: [String] { lock.lock(); defer { lock.unlock() }; return IDs }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "pixabay.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "id" }!.value!
        Self.lock.lock(); Self.IDs.append(id); Self.lock.unlock()
        let largePath = id == "52" ? "/quality-missing-fallback" : "/known"
        let file: [String: Any] = ["url": Self.base + largePath, "width": 640, "height": 360, "size": 524288, "thumbnail": ""]
        var videos = ["large": file]
        if id == "51" {
            let smallPath = Self.invalidSmallRetry ? "/known" : "/quality-small-refreshed"
            videos["small"] = ["url": Self.base + smallPath, "width": 160, "height": 90,
                               "size": Self.smallBytes, "thumbnail": ""]
        }
        let body: [String: Any] = ["totalHits": 1, "hits": [["id": Int(id)!, "pageURL": "", "tags": "fixed id", "duration": 1, "user": "fixture", "videos": videos]]]
        let data = try! JSONSerialization.data(withJSONObject: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

// Recording leaves for the current library playback/publication boundary.
@MainActor enum WallpaperPlaybackSequence { struct Pending {} }
@MainActor struct ImportedVideoPlaybackAdmission {}
@MainActor struct ImportedVideoPlaybackRequest {
    let localURL: URL
    let admission: ImportedVideoPlaybackAdmission
    func post(name: Notification.Name) { PixabayService.playRequests.append(localURL) }
}
extension Notification.Name { static let pixabayVideoReadyToPlay = Notification.Name("owned-online-play") }

@MainActor final class PixabayService {
    struct DownloadedContent { var entries: [PixabayDownloadedEntry] = [] }
    static var playRequests: [URL] = []
    @Published var downloadingIDs = Set<Int>()
    @Published var downloadProgressByID: [Int: Double] = [:]
    let downloadTasksDidChange = PassthroughSubject<Void, Never>()
    let downloadTerminals = PassthroughSubject<DownloadTerminalReceipt, Never>()
    // DOWNLOAD_STATE
    private var downloadSlots: [Int: DownloadSlot] = [:]
    var apiKey = "fixture"
    var hasValidAPIKey = true
    let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixedIDProtocol.self]
        return URLSession(configuration: config)
    }()
    var downloadedIDs = Set<Int>()
    var lastDownloadedItemID: Int?
    var downloadSuccessMessage: String?
    @Published var downloadError: String?
    var requestLibraryPlayback: ((WallpaperReference) -> Void)?
    var prepareExplicitLibraryRestoration: ((WallpaperReference) -> (() -> Void)?)?
    var prepareVideoPlaybackIntent: ((WallpaperReference, WallpaperPlaybackSequence.Pending?) -> ImportedVideoPlaybackAdmission?)? = { _, _ in .init() }
    var downloadedContent = DownloadedContent()

    init() {
        requestLibraryPlayback = { [weak self] reference in
            guard reference.provider == .pixabay, let id = Int(reference.sourceID) else { return }
            self?.postReadyToPlay(id: id, libraryPending: .init())
        }
    }

    func refreshDownloadedContent() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.downloadDirectory,
            includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        let entries: [PixabayDownloadedEntry] = files.compactMap { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "mp4", name.hasPrefix("online_"),
                  let id = Int(name.dropFirst("online_".count)),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return downloadedContent.entries.first { $0.id == id }
                ?? .init(id: id, localURL: url, fileSize: 0)
        }
        publishDownloadedContent(entries)
    }

    func publishDownloadedContent(_ entries: [PixabayDownloadedEntry]) {
        downloadedContent.entries = entries
        downloadedIDs = Set(entries.filter(\.isAvailable).map(\.id))
    }
    // These original transport-only probes need a source attempt for progress.
    // The actual source start/cancel/retry methods below still own their Task.
    func fetchAndMove(from url: URL, expectedBytes: Int64?, name: String, itemID: Int) async throws -> URL {
        let attempt = UUID(), task = Task<Void, Never> {}
        downloadSlots[itemID] = DownloadSlot(attemptID: attempt, task: task, title: name,
            phase: .transferring, previewURL: nil, createdAt: Date())
        defer { downloadSlots.removeValue(forKey: itemID) }
        _ = try await fetchAndMove(from: url, expectedBytes: expectedBytes, name: name, itemID: itemID, attemptID: attempt)
        return Self.downloadDirectory.appendingPathComponent(name)
    }
    // SERVICE_METHODS
}

@main enum TransferHarness {
    enum Failure: Error { case deadline }
    @MainActor static func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(8)
        while !condition(), Date() < end { try await Task.sleep(nanoseconds: 5_000_000) }
        guard condition() else { throw Failure.deadline }
    }

    static func makeClip(at url: URL, width: Int, height: Int, fps: Int32) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<(fps * 2) {
            try await until { input.isReadyForMoreMediaData }
            var source: CVPixelBuffer?
            precondition(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                nil, &source) == kCVReturnSuccess)
            let buffer = source!
            CVPixelBufferLockBaseAddress(buffer, [])
            let luminance: Int32 = index < fps / 2 ? 210 : (index < fps * 3 / 2 ? 120 : 35)
            memset(CVPixelBufferGetBaseAddress(buffer), luminance, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            precondition(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed, "could not generate actual MP4: \(String(describing: writer.error))")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments[1] == "--generate" {
            let work = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            try await makeClip(at: work.appendingPathComponent("large.mp4"), width: 320, height: 180, fps: 30)
            try await makeClip(at: work.appendingPathComponent("small.mp4"), width: 160, height: 90, fps: 24)
            return
        }
        let base = CommandLine.arguments[1]
        FixedIDProtocol.base = base
        let home = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath().standardizedFileURL
        let work = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        let largeBytes = try Data(contentsOf: work.appendingPathComponent("large.mp4"))
        let smallBytes = try Data(contentsOf: work.appendingPathComponent("small.mp4"))
        FixedIDProtocol.smallBytes = smallBytes.count
        let destination = PixabayService.downloadDirectory.resolvingSymlinksInPath().standardizedFileURL
        precondition(destination.path.hasPrefix(home.path + "/"), "test must never write user Movies")
        let service = PixabayService()
        var terminals: [DownloadTerminalReceipt] = []
        let terminalObservation = service.downloadTerminals.sink { terminals.append($0) }
        defer { terminalObservation.cancel() }
        var progress: [Int: [Double]] = [:]
        let subscription = service.$downloadProgressByID.sink { values in
            for (id, value) in values { progress[id, default: []].append(value) }
        }
        defer { subscription.cancel() }
        func file(_ path: String, size: Int) -> PixabayVideoFile {
            .init(url: path, width: 640, height: 360, size: size, thumbnail: "")
        }
        func item(_ id: Int, path: String, size: Int) -> PixabayVideoItem {
            .init(id: id, pageURL: "", tags: "", duration: 1, user: "",
                videos: .init(large: file(base + path, size: size), medium: nil, small: nil, tiny: nil))
        }
        let choice = PixabayVideoItem(id: 1, pageURL: "", tags: "", duration: 1, user: "",
            videos: .init(large: file("", size: 999), medium: file(base + "/variant-1", size: 42),
                small: file(base + "/variant-2", size: 73), tiny: nil))
        precondition(choice.videoDownload()?.url.absoluteString == base + "/variant-1"
            && choice.videoDownload()?.expectedBytes == 42, "URL and size must select the same variant")
        for selected in 0..<4 {
            let variants: [PixabayVideoFile?] = (0..<4).map { index in
                index < selected ? nil : file(base + "/variant-\(index)", size: 10 + index)
            }
            let candidate = PixabayVideoItem(id: 4 + selected, pageURL: "", tags: "", duration: 1, user: "",
                videos: .init(large: variants[0], medium: variants[1], small: variants[2], tiny: variants[3]))
            precondition(candidate.videoDownload()?.url.absoluteString == base + "/variant-\(selected)"
                && candidate.videoDownload()?.expectedBytes == Int64(10 + selected),
                "large/medium/small/tiny priority must pair the chosen URL with its own size")
        }
        let invalid = PixabayVideoItem(id: 2, pageURL: "", tags: "", duration: 1, user: "",
            videos: .init(large: file("http://[", size: 19), medium: file(base + "/known", size: 42), small: nil, tiny: nil))
        precondition(invalid.videoDownload() == nil, "a first nonempty invalid URL must preserve the former nil result")
        let relative = PixabayVideoItem(id: 3, pageURL: "", tags: "", duration: 1, user: "",
            videos: .init(large: file("relative.mp4", size: -1), medium: nil, small: nil, tiny: nil))
        precondition(relative.videoDownload()?.url.relativeString == "relative.mp4"
            && relative.videoDownload()?.expectedBytes == nil, "selection must not add a URL admission or invent a length")

        var callbackProgress: [Double] = []
        let progressDelegate = WallpaperFileTransfer(expectedBytes: 1,
            stagingURL: destination.appendingPathComponent(".unit-progress.pending"), progressHandler: { callbackProgress.append($0) })
        let dormant = URLSession.shared.downloadTask(with: URL(string: base + "/unused")!)
        defer { dormant.cancel() }
        progressDelegate.urlSession(.shared, downloadTask: dormant, didWriteData: 25,
            totalBytesWritten: 25, totalBytesExpectedToWrite: 100)
        progressDelegate.urlSession(.shared, downloadTask: dormant, didWriteData: 1,
            totalBytesWritten: 26, totalBytesExpectedToWrite: 100)
        progressDelegate.urlSession(.shared, downloadTask: dormant, didWriteData: 74,
            totalBytesWritten: 100, totalBytesExpectedToWrite: 100)
        try await until { callbackProgress.count == 2 }
        precondition(callbackProgress == [0.25, 1], "GET length wins; small immediate progress ticks remain coalesced")
        var fallbackProgress: [Double] = []
        let fallbackDelegate = WallpaperFileTransfer(expectedBytes: 100,
            stagingURL: destination.appendingPathComponent(".unit-fallback.pending"), progressHandler: { fallbackProgress.append($0) })
        fallbackDelegate.urlSession(.shared, downloadTask: dormant, didWriteData: 25,
            totalBytesWritten: 25, totalBytesExpectedToWrite: -1)
        try await until { fallbackProgress.count == 1 }
        precondition(fallbackProgress == [0.25], "selected variant size supplies only an unknown GET length")

        var saturatedProgress: [Double] = []
        let saturation = WallpaperFileTransfer(expectedBytes: 40,
            stagingURL: destination.appendingPathComponent(".unit-saturation.pending"),
            progressHandler: { saturatedProgress.append($0) })
        let ticks: [(Int64, Int64, Double?)] = [
            (20, -1, 0.5), (40, -1, 1), (50, -1, nil), (60, -1, nil),
            (80, 200, 0.4), (120, 200, 0.6), (200, 200, 1), (240, 200, nil),
        ]
        for (received, expected, visible) in ticks {
            let before = saturatedProgress.count
            saturation.urlSession(.shared, downloadTask: dormant, didWriteData: 1,
                totalBytesWritten: received, totalBytesExpectedToWrite: expected)
            if let visible {
                try await until { saturatedProgress.count > before }
                precondition(saturatedProgress.count == before + 1 && saturatedProgress.last == visible,
                    "both first hits of 100% and the corrected fractions are dispatched without changing values")
            } else {
                // Yield beyond the existing interval before the next tick.
                // A repeated 100% may not fire even once its time window passes.
                try await Task.sleep(nanoseconds: 250_000_000)
                precondition(saturatedProgress.count == before, "identical 100% must not re-notify")
            }
        }
        precondition(saturatedProgress == [0.5, 1, 0.4, 0.6, 1])

        service.downloadAndSet(item: item(10, path: "/known", size: 1))
        try await until { !service.downloadingIDs.contains(10) }
        precondition(service.downloadedIDs.contains(10) && service.downloadError == nil)
        precondition(terminals.filter { $0.id.reference.sourceID == "10" }.map(\.outcome) == [.completed])
        precondition(PixabayService.playRequests.isEmpty, "a new download must not autoplay")
        let downloaded = destination.appendingPathComponent("online_10.mp4")
        let payload = try Data(contentsOf: downloaded)
        precondition(payload.count == 524_288)
        precondition(progress[10, default: []].allSatisfy { $0 >= 0 && $0 <= 1 })
        service.downloadAndSet(item: item(10, path: "/known", size: 1))
        precondition(PixabayService.playRequests.map { $0.resolvingSymlinksInPath().standardizedFileURL } == [downloaded],
            "explicit second action must play the local file: \(PixabayService.playRequests), expected \(downloaded)")
        service.download(item: item(11, path: "/unknown", size: 0))
        try await until { !service.downloadingIDs.contains(11) }
        precondition(service.downloadedIDs.contains(11))
        precondition(progress[11, default: []].allSatisfy { $0 == 0 }, "unknown lengths must not invent percentages")
        service.download(item: item(12, path: "/unknown", size: 524_288))
        try await until { !service.downloadingIDs.contains(12) }
        precondition(service.downloadedIDs.contains(12) && progress[12, default: []].contains { $0 > 0.02 },
            "a missing GET length may use the selected variant's advertised size")
        let redirected = try await service.fetchAndMove(from: URL(string: base + "/redirect")!,
            expectedBytes: nil, name: "redirect.mp4", itemID: 13)
        let redirectedBytes = try Data(contentsOf: redirected)
        precondition(redirectedBytes == payload)
        for (id, path) in [(14, "/error"), (15, "/disconnect")] {
            service.downloadError = nil
            service.download(item: item(id, path: path, size: 524_288))
            try await until { !service.downloadingIDs.contains(id) }
            precondition(service.downloadError != nil && !service.downloadedIDs.contains(id))
            precondition(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("online_\(id).mp4").path),
                "an error body or interrupted download must not become a ready mp4")
        }
        let existing = destination.appendingPathComponent("preserve.mp4")
        try payload.write(to: existing)
        do {
            _ = try await service.fetchAndMove(from: URL(string: base + "/error")!, expectedBytes: nil,
                name: "preserve.mp4", itemID: 16)
            preconditionFailure("HTTP error was admitted")
        } catch {
            let preserved = try Data(contentsOf: existing)
            precondition(preserved == payload)
        }
        let oldSuccessBytes = Data(repeating: 0x5a, count: 32768)
        try oldSuccessBytes.write(to: existing)
        let replaced = try await service.fetchAndMove(from: URL(string: base + "/known")!, expectedBytes: nil,
            name: existing.lastPathComponent, itemID: 21)
        let replacedBytes = try Data(contentsOf: replaced)
        precondition(replaced == existing && replacedBytes == payload, "normal atomic adoption must replace an old ready file")
        let blocked = destination.appendingPathComponent("blocked")
        try Data("file blocks directory".utf8).write(to: blocked)
        do {
            _ = try await service.fetchAndMove(from: URL(string: base + "/known")!, expectedBytes: nil,
                name: "blocked/movie.mp4", itemID: 17)
            preconditionFailure("failed final publication was ignored")
        } catch {}
        let oldAdoption = destination.appendingPathComponent("adoption-failure.mp4")
        let oldAdoptionBytes = Data(repeating: 0x93, count: 65536)
        try oldAdoptionBytes.write(to: oldAdoption)
        let oldIdentity = TransferProbe.identity(oldAdoption)!
        do {
            _ = try await service.fetchAndMove(from: URL(string: base + "/known")!, expectedBytes: nil,
                name: oldAdoption.lastPathComponent, itemID: 20)
            preconditionFailure("actual final rename failure was ignored")
        } catch {
            let oldBytes = try Data(contentsOf: oldAdoption)
            let retainedIdentity = TransferProbe.identity(oldAdoption)!
            precondition(TransferProbe.shared.adoptionFailures == 1 && oldBytes == oldAdoptionBytes
                && retainedIdentity.0 == oldIdentity.0 && retainedIdentity.1 == oldIdentity.1,
                "failed final adoption must retain the complete old ready file and its inode")
        }
        let cancellation = Task {
            try await service.fetchAndMove(from: URL(string: base + "/cancel")!, expectedBytes: nil,
                name: "cancel.mp4", itemID: 18)
        }
        try await until { (service.downloadProgressByID[18] ?? 0) > 0 }
        cancellation.cancel()
        do { _ = try await cancellation.value; preconditionFailure("cancelled download succeeded") }
        catch { precondition(error is CancellationError || (error as NSError).code == NSURLErrorCancelled) }
        precondition(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("cancel.mp4").path))
        let preCancelled = Task {
            try await service.fetchAndMove(from: URL(string: base + "/cancel")!, expectedBytes: nil,
                name: "pre-cancel.mp4", itemID: 19)
        }
        preCancelled.cancel()
        do { _ = try await preCancelled.value; preconditionFailure("registration lost pre-cancellation") }
        catch { precondition(error is CancellationError || (error as NSError).code == NSURLErrorCancelled) }
        precondition(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("pre-cancel.mp4").path))
        service.download(item: item(40, path: "/cancel", size: 4_194_304))
        try await until { (service.downloadProgressByID[40] ?? 0) > 0 }
        let originalAttempt = service.downloadActivity(for: 40)!.attemptID
        service.cancelDownload(id: 40, attemptID: originalAttempt)
        service.download(item: item(40, path: "/known", size: 524_288))
        precondition(service.downloadActivity(for: 40)?.attemptID == originalAttempt,
                     "same-ID reentry must wait for the cancelled original Task terminal")
        try await until { service.downloadActivity(for: 40) == nil }
        precondition(terminals.filter { $0.id.reference.sourceID == "40" }.map(\.outcome) == [.cancelled])
        service.retryDownload(id: 40)
        let retryAttempt = service.downloadActivity(for: 40)!.attemptID
        service.cancelDownload(id: 40, attemptID: originalAttempt)
        try await until { service.downloadActivity(for: 40) == nil }
        precondition(retryAttempt != originalAttempt && service.downloadedIDs.contains(40)
                     && FixedIDProtocol.requestedIDs == ["40"], "history retry must resolve the fixed ID and ignore an old cancel action")
        precondition(terminals.filter { $0.id.reference.sourceID == "40" }.map(\.outcome) == [.cancelled, .completed])

        var notices: [String] = []
        let noticeObservation = service.$downloadError.sink { if let message = $0 { notices.append(message) } }
        defer { noticeObservation.cancel() }
        for (id, shouldCancel) in [(56, false), (57, true)] {
            let noticesBefore = notices.count
            service.downloadError = nil
            let attemptItem = item(id, path: "/late-error", size: 524_288)
            service.download(item: attemptItem, tier: .large)
            let attempt = service.downloadActivity(for: id)!.attemptID
            try await until { TransferProbe.shared.hasHeldHTTPFailure }
            precondition(service.downloadActivity(for: id)?.phase == .transferring &&
                !terminals.contains { $0.id.reference.sourceID == String(id) },
                "HTTP has settled but its owning attempt must still be active")
            // Cancellation after WallpaperFileTransfer.finish detached its task
            // cannot change the pending URLError or release another attempt.
            if shouldCancel { service.cancelDownload(id: id, attemptID: attempt) }
            else { service.cancelDownload(id: id, attemptID: UUID()) }
            service.download(item: item(id, path: "/known", size: 524_288))
            precondition(service.downloadActivity(for: id)?.attemptID == attempt)
            TransferProbe.shared.releaseHTTPFailure()
            try await until { service.downloadActivity(for: id) == nil }
            let receipts = terminals.filter { $0.id.reference.sourceID == String(id) }
            precondition(receipts.count == 1 && receipts[0].id.attemptID == attempt.uuidString && receipts[0].pixabayTier == "large")
            if shouldCancel {
                precondition(receipts[0].outcome == .cancelled && receipts[0].failureMessage == nil &&
                    service.downloadError == nil && notices.count == noticesBefore,
                    "an explicitly cancelled attempt cannot surface a queued HTTP failure")
            } else {
                precondition(receipts[0].outcome == .failed && receipts[0].failureMessage == service.downloadError &&
                    receipts[0].failureMessage != nil && notices.count == noticesBefore + 1,
                    "the same HTTP error and notice survive without an exact cancellation")
            }
            precondition(!service.downloadedIDs.contains(id))
        }
        let prior = terminals.last!
        service.download(item: item(57, path: "/known", size: 524_288), tier: .large)
        let retry = service.downloadActivity(for: 57)!.attemptID
        service.cancelDownload(id: 57, attemptID: UUID(uuidString: prior.id.attemptID)!)
        try await until { service.downloadActivity(for: 57) == nil }
        precondition(retry.uuidString != prior.id.attemptID && service.downloadedIDs.contains(57) &&
            terminals.last?.id.attemptID == retry.uuidString && terminals.last?.outcome == .completed)

        service.prepareExplicitLibraryRestoration = { reference in
            precondition(reference.sourceID == "58")
            return {
                let active = service.downloadActivity(for: 58)!
                precondition(FileManager.default.fileExists(atPath: destination.appendingPathComponent("online_58.mp4").path))
                service.cancelDownload(id: 58, attemptID: active.attemptID)
            }
        }
        service.download(item: item(58, path: "/known", size: 524_288))
        try await until { service.downloadActivity(for: 58) == nil }
        service.prepareExplicitLibraryRestoration = nil
        precondition(terminals.last?.id.reference.sourceID == "58" && terminals.last?.outcome == .completed
            && service.downloadedIDs.contains(58) && service.downloadSuccessMessage != nil,
            "a cancellation from a callback after rename cannot revoke published bytes")

        let large = PixabayVideoFile(url: base + "/quality-large", width: 320, height: 180,
            size: largeBytes.count, thumbnail: "")
        let small = PixabayVideoFile(url: base + "/quality-small", width: 160, height: 90,
            size: smallBytes.count, thumbnail: "")
        let options = PixabayVideoFiles(large: large, medium: large, small: small, tiny: nil)
        let lowChoice = PixabayVideoItem(id: 51, pageURL: "", tags: "Quality choice", duration: 2, user: "", videos: options)
        precondition(lowChoice.videoDownloadOptions.map(\.tier) == [.large, .small])
        precondition(lowChoice.videoDownload(tier: .medium)?.url == lowChoice.videoDownload(tier: .large)?.url,
            "same URL choices are deduplicated for presentation while exact historical tiers remain addressable")
        let smallOption = lowChoice.videoDownloadOptions[1]
        precondition(smallOption.width == 160 && smallOption.height == 90 && smallOption.expectedBytes == Int64(smallBytes.count))
        service.download(item: lowChoice, tier: .small)
        let selectedAttempt = service.downloadActivity(for: 51)?.attemptID
        service.download(item: lowChoice, tier: .large)
        precondition(service.downloadActivity(for: 51)?.attemptID == selectedAttempt)
        try await until { service.downloadActivity(for: 51) == nil }
        let selectedURL = destination.appendingPathComponent("online_51.mp4")
        let selectedBytes = try Data(contentsOf: selectedURL)
        precondition(selectedBytes == smallBytes && selectedBytes != largeBytes)
        precondition(PixabayService.playRequests.count == 1, "selected quality download must not autoplay")
        let selectedAsset = AVURLAsset(url: selectedURL)
        let selectedTrack = try await selectedAsset.loadTracks(withMediaType: .video).first!
        let selectedSize = try await selectedTrack.load(.naturalSize)
        let selectedFPS = try await selectedTrack.load(.nominalFrameRate)
        precondition(selectedSize == CGSize(width: 160, height: 90) && abs(selectedFPS - 24) < 0.1)
        let qualityReceipt = terminals.last!
        precondition(qualityReceipt.outcome == .completed && qualityReceipt.pixabayTier == "small")

        try FileManager.default.removeItem(at: selectedURL)
        service.retryDownload(id: 51, tierCode: qualityReceipt.pixabayTier)
        try await until { service.downloadActivity(for: 51) == nil }
        let retriedBytes = try Data(contentsOf: selectedURL)
        precondition(retriedBytes == smallBytes && terminals.last?.pixabayTier == "small")
        service.retryDownload(id: 52, tierCode: qualityReceipt.pixabayTier)
        try await until { service.downloadActivity(for: 52) == nil }
        precondition(terminals.last?.outcome == .failed && terminals.last?.pixabayTier == "small"
            && terminals.last?.failureMessage == String(localized: "The selected video quality is no longer available. Choose another quality in Pixabay.")
            && !FileManager.default.fileExists(atPath: destination.appendingPathComponent("online_52.mp4").path))
        precondition(FixedIDProtocol.requestedIDs == ["40", "51", "52"])

        let smallRevision = PixabayDownloadedFileIdentity.key(for: selectedURL)
        let largeReplacement = item(51, path: "/quality-replace-large", size: largeBytes.count)
        var cancelledAfterReplacement = false
        service.prepareExplicitLibraryRestoration = { reference in
            precondition(reference.sourceID == "51")
            return {
                let active = service.downloadActivity(for: 51)!
                let installed = try? Data(contentsOf: selectedURL)
                precondition(installed == largeBytes, "the replacement must have been atomically installed")
                service.cancelDownload(id: 51, attemptID: active.attemptID)
                cancelledAfterReplacement = true
            }
        }
        service.download(item: largeReplacement, tier: .large, replacingLocal: true)
        try await until { service.downloadActivity(for: 51) == nil }
        service.prepareExplicitLibraryRestoration = nil
        precondition(cancelledAfterReplacement, "the original restoration callback can only cancel after rename")
        let replacedLarge = try Data(contentsOf: selectedURL)
        let publication = service.downloadedContent.entries.first { $0.id == 51 }
        precondition(replacedLarge == largeBytes && terminals.last?.outcome == .completed
            && terminals.last?.pixabayReplacedRevision == smallRevision && terminals.last?.pixabayTier == "large")
        precondition(publication?.displaySize == CGSize(width: 320, height: 180) && publication?.fileSize == largeBytes.count
            && publication?.thumbnailSourceKey == PixabayDownloadedFileIdentity.key(for: selectedURL))
        precondition(PixabayService.playRequests.count == 1, "replacing a downloaded file must not acquire playback")

        let conflict = item(51, path: "/quality-replace-conflict", size: smallBytes.count)
        service.download(item: conflict, tier: .large, replacingLocal: true)
        try largeBytes.write(to: selectedURL, options: .atomic)
        let newerRevision = PixabayDownloadedFileIdentity.key(for: selectedURL)
        try await until { service.downloadActivity(for: 51) == nil }
        precondition(terminals.last?.outcome == .failed
            && PixabayDownloadedFileIdentity.key(for: selectedURL) == newerRevision,
            "a pending replacement must not overwrite a newer revision")

        let invalidVideo = PixabayVideoFile(url: base + "/known", width: 160, height: 90, size: 524_288, thumbnail: "")
        let unusable = PixabayVideoItem(id: 51, pageURL: "", tags: "Invalid replacement", duration: 2, user: "",
            videos: .init(large: large, medium: nil, small: invalidVideo, tiny: nil))
        service.download(item: unusable, tier: .small, replacingLocal: true)
        try await until { service.downloadActivity(for: 51) == nil }
        let failedReplacement = terminals.last!
        let protectedBytes = try Data(contentsOf: selectedURL)
        precondition(failedReplacement.outcome == .failed && failedReplacement.pixabayReplacedRevision == newerRevision
            && protectedBytes == largeBytes && PixabayDownloadedFileIdentity.key(for: selectedURL) == newerRevision)
        service.retryDownload(id: 51, tierCode: failedReplacement.pixabayTier, replacedRevision: failedReplacement.pixabayReplacedRevision)
        try await until { service.downloadActivity(for: 51) == nil }
        let completedReplacement = terminals.last!
        let replacedSmall = try Data(contentsOf: selectedURL)
        precondition(completedReplacement.outcome == .completed && completedReplacement.pixabayReplacedRevision == newerRevision
            && replacedSmall == smallBytes && service.downloadedContent.entries.first { $0.id == 51 }?.fileSize == smallBytes.count)
        service.retryDownload(id: 51, tierCode: failedReplacement.pixabayTier, replacedRevision: failedReplacement.pixabayReplacedRevision)
        precondition(service.downloadActivity(for: 51) == nil && terminals.last?.id == completedReplacement.id,
            "a historical replacement must not change a later local revision")

        try FileManager.default.removeItem(at: selectedURL)
        service.retryDownload(id: 51, tierCode: completedReplacement.pixabayTier, replacedRevision: completedReplacement.pixabayReplacedRevision)
        try await until { service.downloadActivity(for: 51) == nil }
        let downloadedAgain = try Data(contentsOf: selectedURL)
        precondition(downloadedAgain == smallBytes && terminals.last?.outcome == .completed
            && terminals.last?.pixabayReplacedRevision == completedReplacement.pixabayReplacedRevision,
            "missing source retry must download the exact original tier")

        let remove = PixabayVideoFile(url: base + "/quality-replace-removed", width: 320, height: 180,
            size: largeBytes.count, thumbnail: "")
        let removedChoice = PixabayVideoItem(id: 51, pageURL: "", tags: "Removed replacement", duration: 2, user: "",
            videos: .init(large: large, medium: nil, small: remove, tiny: nil))
        service.download(item: removedChoice, tier: .small, replacingLocal: true)
        try FileManager.default.removeItem(at: selectedURL)
        try await until { service.downloadActivity(for: 51) == nil }
        let removedReplacement = terminals.last!
        precondition(removedReplacement.outcome == .failed && removedReplacement.pixabayReplacedRevision != nil
            && !FileManager.default.fileExists(atPath: selectedURL.path), "an in-flight replacement must not resurrect a removed file")
        FixedIDProtocol.invalidSmallRetry = true
        service.retryDownload(id: 51, tierCode: removedReplacement.pixabayTier, replacedRevision: removedReplacement.pixabayReplacedRevision)
        try await until { service.downloadActivity(for: 51) == nil }
        precondition(terminals.last?.outcome == .failed
            && !FileManager.default.fileExists(atPath: selectedURL.path),
            "a missing-file replacement retry still has to validate the staged video")
        FixedIDProtocol.invalidSmallRetry = false
        service.retryDownload(id: 51, tierCode: removedReplacement.pixabayTier, replacedRevision: removedReplacement.pixabayReplacedRevision)
        try await until { service.downloadActivity(for: 51) == nil }
        let recoveredSmall = try Data(contentsOf: selectedURL)
        precondition(recoveredSmall == smallBytes && terminals.last?.outcome == .completed)

        let defaultChoice = PixabayVideoItem(id: 53, pageURL: "", tags: "Default quality", duration: 2, user: "", videos: options)
        service.download(item: defaultChoice)
        try await until { service.downloadActivity(for: 53) == nil }
        let defaultBytes = try Data(contentsOf: destination.appendingPathComponent("online_53.mp4"))
        precondition(defaultBytes == largeBytes && terminals.last?.outcome == .completed && terminals.last?.pixabayTier == nil)

        let medium = PixabayVideoFile(url: base + "/quality-only-medium", width: 320, height: 180,
            size: largeBytes.count, thumbnail: "")
        let soleMedium = PixabayVideoItem(id: 54, pageURL: "", tags: "One usable file", duration: 2, user: "",
            videos: .init(large: file("", size: 0), medium: medium, small: nil, tiny: nil))
        let preferred = soleMedium.preferredVideoDownload!
        precondition(preferred.tier == .medium && soleMedium.videoDownloadOptions.map(\.tier) == [.medium]
            && preferred.resolutionString == "320×180" && preferred.expectedBytes == Int64(largeBytes.count))
        service.download(item: soleMedium, tier: preferred.tier)
        try await until { service.downloadActivity(for: 54) == nil }
        let mediumBytes = try Data(contentsOf: destination.appendingPathComponent("online_54.mp4"))
        precondition(mediumBytes == largeBytes && terminals.last?.outcome == .completed && terminals.last?.pixabayTier == "medium")
        for move in TransferProbe.shared.snapshot {
            precondition(move.sameInode && move.sourceRemoved, "delegate must transfer the actual URLSession file without copying")
            precondition(move.destination.deletingLastPathComponent() == destination
                && move.destination.lastPathComponent.hasPrefix(".online-"),
                "every owned stage must belong to the actual destination directory")
            precondition(!FileManager.default.fileExists(atPath: move.destination.path),
                "a published/failed transfer retained its intermediate owned file")
        }
        precondition(TransferProbe.shared.snapshot.count >= 5)
        let leftovers = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".online-") && $0.lastPathComponent.hasSuffix(".pending.mp4") }
        precondition(leftovers.isEmpty, "owned transfer files leaked on failure/cancellation")
        print("online-download-transfer-pass")
    }
}
