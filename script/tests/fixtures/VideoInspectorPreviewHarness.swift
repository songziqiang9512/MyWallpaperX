// 编译真实 Video Inspector、Host 和缩略图缓存；仅 Manager/metadata 来源叶受控。
// CLI 输出 RESULT，原生模式输出 JSON 呈现轨迹与身份事实。
// 5000 个模型与一张 JPEG 不代表完整网格高压。

import AppKit
import Darwin
import AVFoundation
import QuartzCore
import Combine
import Foundation

@MainActor enum InspectorFooterWorkProbe {
    static var symbols = 0
    static var titles = 0
}

@MainActor enum InspectorPreviewLookupProbe {
    static var scope: String?
    static var calls: [String: Int] = [:]
    static var reads: [String: Int] = [:]
}

@MainActor enum InspectorContentBuildProbe {
    static var bodies = 0
    static var bodiesByView: [ObjectIdentifier: Int] = [:]
    static var finalBodies: [String: [Int]] = [:]
    static var hostConfigurations = 0
}

@MainActor
enum InspectorMetadataProbe {
    static var starts: [String: Int] = [:]
    static var terminals: [String: Int] = [:]
    static var heldPaths: Set<String> = []
    static var omittedFacts: Set<String> = []
    static var actualPaths: Set<String> = []
    static var pending: [String: [CheckedContinuation<Void, Never>]] = [:]
    static func waitIfHeld(_ path: String) async {
        if heldPaths.contains(path) {
            await withCheckedContinuation { pending[path, default: []].append($0) }
        }
    }
    static func release(_ path: String) {
        heldPaths.remove(path)
        let waiters = pending.removeValue(forKey: path) ?? []
        waiters.forEach { $0.resume() }
    }
}

@MainActor
@discardableResult
func loadWallpaperInspectorDetails(
    for wallpaper: VideoWallpaper,
    completion: @escaping (WallpaperInspectorDetails) -> Void
) -> Task<Void, Never> {
    InspectorMetadataProbe.starts[wallpaper.path, default: 0] += 1
    if InspectorMetadataProbe.actualPaths.contains(wallpaper.path) {
        return loadActualWallpaperInspectorDetails(for: wallpaper) { details in
            if !details.isLoading { InspectorMetadataProbe.terminals[wallpaper.path, default: 0] += 1 }
            completion(details)
        }
    }
    completion(WallpaperInspectorDetails(fileSizeText: "1 MB", formatText: "MP4", durationText: "读取中…",
        codecText: "读取中…", resolutionText: "读取中…", addedDateText: "2026年10月25日 20:30", pathText: wallpaper.path, isLoading: true))
    return Task {
        await InspectorMetadataProbe.waitIfHeld(wallpaper.path)
        await MainActor.run {
            guard !Task.isCancelled else { return }
            InspectorMetadataProbe.terminals[wallpaper.path, default: 0] += 1
            let before = InspectorContentBuildProbe.bodies
            completion(WallpaperInspectorDetails(
                fileSizeText: "1 MB",
                formatText: "MP4",
                durationText: "0:30",
                codecText: InspectorMetadataProbe.omittedFacts.contains(wallpaper.path) ? "" : "High Efficiency Video Coding Long Value",
                resolutionText: "3840×2160",
                addedDateText: InspectorMetadataProbe.omittedFacts.contains(wallpaper.path) ? "" : "2026年10月25日 20:30",
                pathText: wallpaper.path
            ))
            InspectorContentBuildProbe.finalBodies[wallpaper.path, default: []].append(InspectorContentBuildProbe.bodies - before)
        }
    }
}

enum VideoLibraryThumbnailStore {
    static let sharedCache = ThumbnailCache(
        label: "com.mywallpaper.test.videolibrary.thumbnail",
        namespace: "videolibrary-inspector-test"
    )
}

/// Observes real cache registrations, source decoding and generation barriers. The
/// production cache still chooses, coalesces and cancels every queued request.
nonisolated final class InspectorCacheDemandProbe: @unchecked Sendable {
    static let shared = InspectorCacheDemandProbe()
    private struct Registration { let request: ThumbnailRequest?; let cancellation: (any ThumbnailCacheLoadCancellation)? }
    private let lock = NSLock()
    private var registrations: [String: [Registration]] = [:]
    private var loads: [String: Int] = [:]
    private var heldSources: [String: DispatchSemaphore] = [:]
    func hold(_ key: String) {
        lock.lock(); heldSources[key] = DispatchSemaphore(value: 0); lock.unlock()
    }
    func release(_ key: String) {
        lock.lock(); let gate = heldSources.removeValue(forKey: key); lock.unlock()
        gate?.signal()
    }
    func registered(_ key: String, request: ThumbnailRequest?, cancellation: (any ThumbnailCacheLoadCancellation)?) {
        lock.lock(); defer { lock.unlock() }
        registrations[key, default: []].append(.init(request: request, cancellation: cancellation))
    }
    func requestDescriptions(_ key: String) -> [String] {
        lock.lock(); defer { lock.unlock() }; return (registrations[key] ?? []).map { String(describing: $0.request) }
    }
    func registrationCount(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return registrations[key]?.count ?? 0
    }
    func allRegistrationsCancelled(_ key: String) -> Bool {
        lock.lock(); let values = registrations[key] ?? []; lock.unlock()
        return !values.isEmpty && values.allSatisfy { $0.cancellation?.cancelled == true }
    }
    func loaded(_ key: String) {
        lock.lock()
        loads[key, default: 0] += 1
        let gate = heldSources[key]
        lock.unlock()
        if let gate { precondition(gate.wait(timeout: .now() + 10) == .success, "source blocker was not released") }
    }
    func loadCount(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return loads[key] ?? 0
    }
}

final class WallpaperManager: ObservableObject {
    @Published var wallpapers: [VideoWallpaper] = []
    var effectiveCurrentWallpaper: VideoWallpaper? { wallpapers.first }
    let thumbnailCacheDirectory = FileManager.default.temporaryDirectory

    func ensurePreviewAssetsForWallpaper(_ wallpaper: VideoWallpaper, request: ThumbnailRequest? = nil,
                                        expectedGeneration: UInt64? = nil,
        completion: ((VideoThumbnailAsset?) -> Void)? = nil) { completion?(nil) }

    /// 源路径 -> 已解析缩略图路径。主线程写、后台队列读，锁保护。
    private var resolvedPlan: [String: String] = [:]
    private let planLock = NSLock()
    /// resolvedThumbnailPath 调用记录（诊断用）
    private var resolveLog: [String] = []
    private let resolveLogLock = NSLock()

    func drainResolveLog() -> [String] {
        resolveLogLock.lock()
        defer { resolveLogLock.unlock() }
        let copy = resolveLog
        resolveLog.removeAll()
        return copy
    }
    /// 需要在 resolvedThumbnailPath 内阻塞的源路径（构造确定性迟到回调）。
    private var blockingPaths: Set<String> = []
    private var blockSignals: [String: DispatchSemaphore] = [:]
    private let blockingLock = NSLock()

    private let thumbnailReadySubject = PassthroughSubject<String, Never>()
    var thumbnailReadyPublisher: AnyPublisher<String, Never> { thumbnailReadySubject.eraseToAnyPublisher() }

    func setResolvedThumbnail(_ path: String?, for source: String) {
        planLock.lock()
        if let path {
            resolvedPlan[source] = path
        } else {
            resolvedPlan.removeValue(forKey: source)
        }
        planLock.unlock()
    }

    func blockResolvedThumbnail(for source: String) {
        blockingLock.lock()
        blockingPaths.insert(source)
        blockSignals[source] = DispatchSemaphore(value: 0)
        blockingLock.unlock()
    }

    func releaseResolvedThumbnail(for source: String) {
        blockingLock.lock()
        let signal = blockSignals[source]
        blockingPaths.remove(source)
        blockSignals.removeValue(forKey: source)
        blockingLock.unlock()
        signal?.signal()
    }

    func resolvedThumbnailPath(for wallpaper: VideoWallpaper) -> String? {
        blockingLock.lock()
        let signal = blockingPaths.contains(wallpaper.path) ? blockSignals[wallpaper.path] : nil
        blockingLock.unlock()
        if let signal { signal.wait() }
        planLock.lock()
        let result = resolvedPlan[wallpaper.path]
        planLock.unlock()
        resolveLogLock.lock()
        resolveLog.append("\(wallpaper.lastComponent) -> \(result.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "nil")")
        resolveLogLock.unlock()
        return result
    }

    func currentCacheGeneration() -> UInt64 { 0 }

    func resolvedThumbnailAsset(for wallpaper: VideoWallpaper) -> VideoThumbnailAsset? {
        resolvedThumbnailPath(for: wallpaper).map { .init(path: $0, nativeSize: nil, isGenerated: false) }
    }

    func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func notifyThumbnailReady(forPath path: String) {
        let normalized = normalizedPath(path)
        if Thread.isMainThread {
            thumbnailReadySubject.send(normalized)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.thumbnailReadySubject.send(normalized)
            }
        }
    }

    func markCardInteraction() {}
    var primaryWrites = 0
    func stopCurrentPlayback() { primaryWrites += 1 }
}

// MARK: - 断言辅助

@MainActor
private var failureNames: [String] = []

@MainActor
private func check(_ condition: Bool, _ name: String) {
    print("RESULT \(name) \(condition ? "PASS" : "FAIL")")
    if !condition { failureNames.append(name) }
}

@MainActor
private func drain(_ seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
}

@MainActor
private func waitFor(timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        if predicate() { return true }
    }
    return predicate()
}

func firstSubview(of root: NSView, matching test: (NSView) -> Bool) -> NSView? {
    if test(root) { return root }
    for subview in root.subviews {
        if let found = firstSubview(of: subview, matching: test) { return found }
    }
    return nil
}

private let missingThumbnailText = String(localized: "No thumbnail found; showing a placeholder preview")
private let missingSourceText = String(localized: "The source file is missing; details may be out of date.")

private func noticeVisible(in root: NSView) -> Bool {
    firstSubview(of: root) { view in
        (view as? NSTextField)?.stringValue == missingThumbnailText && !view.isHiddenOrHasHiddenAncestor
    } != nil
}

/// 预览面板的占位图（film 图标）是否可见——image != nil 时占位被隐藏。
func placeholderVisible(in root: NSView) -> Bool {
    guard let surface = firstSubview(of: root, matching: { $0 is VideoLibraryInspectorPreviewSurfaceView }),
          let icon = surface.subviews.first(where: { $0 is NSImageView }) else {
        return false
    }
    return !icon.isHidden
}

/// 预览面板中心像素（aspect-fill 后中心必然落在图片内），用于区分“哪张图”。
func centerPixel(in root: NSView) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
    guard let surface = firstSubview(of: root, matching: { $0 is VideoLibraryInspectorPreviewSurfaceView }),
          let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else {
        return nil
    }
    surface.cacheDisplay(in: surface.bounds, to: rep)
    guard let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) else { return nil }
    return (color.redComponent, color.greenComponent, color.blueComponent)
}

private func looksRed(_ pixel: (red: CGFloat, green: CGFloat, blue: CGFloat)?) -> Bool {
    guard let pixel else { return false }
    return pixel.red > 0.55 && pixel.green < 0.45 && pixel.blue < 0.45
}

private func looksBlue(_ pixel: (red: CGFloat, green: CGFloat, blue: CGFloat)?) -> Bool {
    guard let pixel else { return false }
    return pixel.blue > 0.55 && pixel.red < 0.45 && pixel.green < 0.45
}

func looksGreen(_ pixel: (red: CGFloat, green: CGFloat, blue: CGFloat)?) -> Bool {
    guard let pixel else { return false }
    return pixel.green > 0.55 && pixel.red < 0.45 && pixel.blue < 0.5
}

func writeJPEG(_ path: String, red: CGFloat, green: CGFloat, blue: CGFloat, width: Int, height: Int) {
    // CGContext 直接填充 sRGB 像素，避免逐像素 setColor 的色彩空间转换噪声
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
    ) else {
        fatalError("context creation failed")
    }
    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let cgImage = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: cgImage).representation(
              using: .jpeg,
              properties: [.compressionFactor: 1.0]
          ) else {
        fatalError("jpeg encoding failed")
    }
    try! data.write(to: URL(fileURLWithPath: path))
}

// MARK: - 场景

@main
enum Harness {
    @MainActor
    static func main() {
        let runtimeHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let isolatedRoot = URL(fileURLWithPath: runtimeHome).resolvingSymlinksInPath().path
        precondition(caches.resolvingSymlinksInPath().path.hasPrefix(isolatedRoot + "/"),
                     "cache root must be isolated: \(caches.path)")
        if CommandLine.arguments.contains("--host-backfill") {
            initializeNativeAppHarness()
            let app = NSApplication.shared
            Task { @MainActor in
                do { try await hostBackfill() }
                catch { fputs("\(error)\n", stderr); exit(1) }
                app.stop(nil)
                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { app.postEvent(wake, atStart: false) }
            }
            app.run()
            return
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mwx-video-inspector-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let videoA = root.appendingPathComponent("a.mp4").path
        let videoC = root.appendingPathComponent("c.mp4").path
        let videoD = root.appendingPathComponent("d.mp4").path
        let videoE = root.appendingPathComponent("e.mp4").path
        for path in [videoA, videoC, videoD, videoE] {
            try! Data("stub-video".utf8).write(to: URL(fileURLWithPath: path))
        }
        let thumbRed = root.appendingPathComponent("thumb-red.jpg").path
        let thumbBlue = root.appendingPathComponent("thumb-blue.jpg").path
        let thumbGreen = root.appendingPathComponent("thumb-green.jpg").path
        writeJPEG(thumbRed, red: 0.85, green: 0.10, blue: 0.10, width: 60, height: 40)
        writeJPEG(thumbBlue, red: 0.10, green: 0.15, blue: 0.87, width: 90, height: 50)
        writeJPEG(thumbGreen, red: 0.10, green: 0.82, blue: 0.25, width: 70, height: 44)

        let manager = WallpaperManager()
        var previewLookupWork: [String: [String: [String: Int]]] = [:]
        let wallpaperA = VideoWallpaper(id: "card-a", title: "A", path: videoA, tags: ["保留原标签"])
        manager.wallpapers = [wallpaperA]

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 368, height: 640))
        window.contentView = container

        let previewActions = WallpaperInspectorActions(state: .init(isPlaying: false, isFavorite: false,
            canPerformPrimary: false, canFavorite: false, canOrganize: false, playlistNames: ["已迁移列表"]),
            onPrimary: {}, onToggleFavorite: {}, onChoosePlaylist: { _ in })
        let buildsBeforeInit = InspectorContentBuildProbe.bodies
        let inspector = VideoLibraryInspectorView(wallpaper: wallpaperA, wallpaperManager: manager, libraryActions: previewActions)
        let initialContentBuilds = InspectorContentBuildProbe.bodies - buildsBeforeInit
        check(firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == videoA } != nil
            && firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "读取中…" } != nil,
              "s16-complete-metadata-template-exists-before-native-mount")
        container.addSubview(inspector)
        NSLayoutConstraint.activate([
            inspector.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            inspector.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            inspector.topAnchor.constraint(equalTo: container.topAnchor),
            inspector.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        container.layoutSubtreeIfNeeded()
        let initialPreview = firstSubview(of: inspector) { $0 is VideoLibraryInspectorPreviewSurfaceView }!
        let initialFrame = initialPreview.convert(initialPreview.bounds, to: container)
        let initialPreviewConstraintCount = initialPreview.constraints.count
        let detailScroll = firstSubview(of: inspector) { $0 is InspectorFadingScrollView } as! InspectorFadingScrollView
        let detailDocument = detailScroll.documentView!
        let initialViewport = detailDocument.convert(detailScroll.contentView.bounds, from: detailScroll.contentView)
        let initialImageRect = initialPreview.convert(initialPreview.bounds, to: detailDocument)
        let topColors = (detailScroll.layer?.mask as? CAGradientLayer)?.colors as? [CGColor]
        check(detailDocument.isFlipped && initialViewport.contains(initialImageRect)
            && abs(initialImageRect.minY - initialViewport.minY - 8) <= 1 / window.backingScaleFactor
            && topColors?.first?.alpha == 1,
            "s11-first-video-preview-starts-at-safe-unfaded-top")

        // 场景 1：初始缺图——「未找到缩略图」提示出现，占位可见
        let initialNotice = waitFor(timeout: 4.0) { noticeVisible(in: inspector) }
        check(initialNotice, "s1-initial-missing-notice")
        check(placeholderVisible(in: inspector), "s1-initial-placeholder-visible")
        container.layoutSubtreeIfNeeded()
        let missingSurface = firstSubview(of: inspector) { $0 is VideoLibraryInspectorPreviewSurfaceView }!
        let missingText = firstSubview(of: missingSurface) { ($0 as? NSTextField)?.stringValue == missingThumbnailText }!
        let missingGlyph = firstSubview(of: missingSurface) { $0 is NSImageView }!
        let textRect = missingText.convert(missingText.bounds, to: missingSurface)
        let glyphRect = missingGlyph.convert(missingGlyph.bounds, to: missingSurface)
        check(missingSurface.bounds.contains(textRect) && !textRect.intersects(glyphRect),
              "s10-missing-preview-message-fits-without-covering-its-placeholder")
        container.layoutSubtreeIfNeeded()
        let metadataPreview = firstSubview(of: inspector) { $0 is VideoLibraryInspectorPreviewSurfaceView }!
        let metadataFrame = metadataPreview.convert(metadataPreview.bounds, to: container)
        print("DETAIL metadata-layout before=\(initialFrame) after=\(metadataFrame)")
        check(initialPreview === metadataPreview && initialFrame == metadataFrame, "s10-metadata-and-missing-preview-keep-native-preview-frame")
        check(firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "已迁移列表" } != nil
            && firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "保留原标签" } == nil,
              "s1-required-store-membership-only")

        precondition(waitFor(timeout: 4) {
            firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "High Efficiency Video Coding Long Value" } != nil
        }, "metadata layout requires the completed source values")
        container.layoutSubtreeIfNeeded()
        let codecValue = firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "High Efficiency Video Coding Long Value" } as! NSTextField
        let resolutionValue = firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == "3840×2160" } as! NSTextField
        let addedTitle = firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == String(localized: "Date Added") } as! NSTextField
        let addedValue = (addedTitle.superview as! NSStackView).arrangedSubviews.last as! NSTextField
        let metadataTitle = firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue == String(localized: "Original Data") }!
        let metadataSection = metadataTitle.superview as! NSStackView
        let metadataGrid = metadataSection.arrangedSubviews.last as! NSStackView
        let rows = metadataGrid.arrangedSubviews.map { $0.convert($0.bounds, to: detailDocument) }.sorted { $0.minY < $1.minY }
        let singleLineHeight = ceil(addedValue.font!.ascender - addedValue.font!.descender + addedValue.font!.leading) + 4
        check(addedValue.bounds.height <= singleLineHeight && resolutionValue.bounds.height <= singleLineHeight
            && codecValue.bounds.height <= 2 * singleLineHeight && !codecValue.stringValue.isEmpty
            && codecValue.bounds.width > 0 && addedValue.isSelectable && resolutionValue.isSelectable,
            "s14-metadata-uses-natural-single-line-height-with-two-line-long-values-preserved")
        check(rows.count == 2 && rows[1].minY - rows[0].maxY >= 8 && rows[1].minY - rows[0].maxY <= 16
            && metadataGrid.bounds.height <= 8 * singleLineHeight,
            "s14-metadata-rows-stay-compact-without-stretching-to-fill-the-panel")
        let secondaryFacts = firstSubview(of: inspector) { ($0 as? NSTextField)?.stringValue.contains(" · ") == true } as! NSTextField
        let secondaryLineHeight = ceil(secondaryFacts.font!.ascender - secondaryFacts.font!.descender + secondaryFacts.font!.leading) + 4
        check(secondaryFacts.bounds.height <= secondaryLineHeight,
            "s14-single-line-file-summary-does-not-reserve-a-blank-second-line")

        // 场景 2：缩略图生成完成（磁盘补齐 + thumbnailReady 事件）→ 不重开面板即显示
        manager.setResolvedThumbnail(thumbRed, for: videoA)
        manager.notifyThumbnailReady(forPath: videoA)
        let reloaded = waitFor(timeout: 4.0) { !noticeVisible(in: inspector) && !placeholderVisible(in: inspector) }
        let redPixel = centerPixel(in: inspector)
        print("DETAIL s2-pixel \(redPixel.map { "\($0.red) \($0.green) \($0.blue)" } ?? "nil")")
        check(reloaded && looksRed(redPixel), "s2-preview-reloads-on-thumbnail-ready")
        container.layoutSubtreeIfNeeded()
        let filledPreview = firstSubview(of: inspector) { $0 is VideoLibraryInspectorPreviewSurfaceView }!
        check(filledPreview === initialPreview && filledPreview.convert(filledPreview.bounds, to: container) == initialFrame,
              "s10-thumbnail-arrival-updates-only-the-same-fixed-preview")
        let actualRequest = ThumbnailRequest(size: filledPreview.bounds.size, scale: window.backingScaleFactor, mode: .fill)!
        check(VideoLibraryThumbnailStore.sharedCache.cachedImage(forKey: thumbRed, request: actualRequest) != nil,
              "s16-preview-uses-its-real-two-dimensional-backing-request-and-original-path-key")

        // 场景 3：无关 publish（收藏切换，资产身份不变）不重复读取预览
        _ = manager.drainResolveLog()
        InspectorPreviewLookupProbe.calls = [:]; InspectorPreviewLookupProbe.reads = [:]
        manager.wallpapers = [
            VideoWallpaper(id: "card-a", title: "A", path: videoA, isFavorite: true, tags: ["保留原标签"])
        ]
        drain(0.5)
        check(!noticeVisible(in: inspector) && looksRed(centerPixel(in: inspector))
              && manager.drainResolveLog().isEmpty, "s3-unrelated-publish-keeps-preview")
        previewLookupWork["unchanged"] = ["calls": InspectorPreviewLookupProbe.calls, "reads": InspectorPreviewLookupProbe.reads]

        check(initialPreview.constraints.count == initialPreviewConstraintCount,
              "s10-preview-constraints-do-not-grow-on-metadata-or-source-echoes")

        // 场景 4：资源替换（同 id 换源路径，新源无预览）→ 旧图清空、缺失提示回归
        manager.setResolvedThumbnail(nil, for: videoD)
        _ = manager.drainResolveLog()
        InspectorPreviewLookupProbe.calls = [:]; InspectorPreviewLookupProbe.reads = [:]
        manager.wallpapers = [VideoWallpaper(id: "card-a", title: "A", path: videoD, isFavorite: true)]
        let cleared = waitFor(timeout: 4.0) { noticeVisible(in: inspector) && placeholderVisible(in: inspector) }
        print("DETAIL s4-resolves \(manager.drainResolveLog())")
        print("DETAIL s4-state notice=\(noticeVisible(in: inspector)) placeholder=\(placeholderVisible(in: inspector))")
        check(cleared && !looksRed(centerPixel(in: inspector)), "s4-replacement-clears-stale-preview")
        previewLookupWork["changed"] = ["calls": InspectorPreviewLookupProbe.calls, "reads": InspectorPreviewLookupProbe.reads]

        // 场景 5：新源的缩略图后到 → 再次按事件刷新为新图
        manager.setResolvedThumbnail(thumbBlue, for: videoD)
        manager.notifyThumbnailReady(forPath: videoD)
        let blueShown = waitFor(timeout: 4.0) { !noticeVisible(in: inspector) && !placeholderVisible(in: inspector) }
        let bluePixel = centerPixel(in: inspector)
        print("DETAIL s5-pixel \(bluePixel.map { "\($0.red) \($0.green) \($0.blue)" } ?? "nil")")
        check(blueShown && looksBlue(bluePixel), "s5-late-ready-swaps-to-new-image")

        // 场景 6：旧代数异步完成不得覆盖新资源状态——
        // 切到 C（解析阻塞在旧请求）再切到 D（无预览），D 完成后释放 C 的解析，
        // C 的图片即使解码完成也必须被丢弃
        manager.setResolvedThumbnail(nil, for: videoD)
        manager.blockResolvedThumbnail(for: videoC)
        manager.setResolvedThumbnail(thumbGreen, for: videoC)
        manager.wallpapers = [VideoWallpaper(id: "card-a", title: "A", path: videoC, isFavorite: true)]
        drain(0.5)
        manager.wallpapers = [VideoWallpaper(id: "card-a", title: "A", path: videoD, isFavorite: true)]
        check(placeholderVisible(in: inspector) && !looksGreen(centerPixel(in: inspector)),
              "s16-source-replacement-clears-pixels-before-the-serial-old-resolver-is-released")
        manager.releaseResolvedThumbnail(for: videoC)
        let backToMissing = waitFor(timeout: 4.0) { noticeVisible(in: inspector) && placeholderVisible(in: inspector) }
        drain(1.5)
        let latePixel = centerPixel(in: inspector)
        print("DETAIL s6-pixel \(latePixel.map { "\($0.red) \($0.green) \($0.blue)" } ?? "nil")")
        print("DETAIL s6-resolves \(manager.drainResolveLog())")
        print("DETAIL s6-state notice=\(noticeVisible(in: inspector)) placeholder=\(placeholderVisible(in: inspector))")
        check(backToMissing && !looksGreen(latePixel) && noticeVisible(in: inspector), "s6-stale-async-completion-dropped")

        // 同路径静帧后到只发布模型，不发送 thumbnailReady。
        let revision = VideoStillFrame.sourceRevision(at: videoD)!
        func cachedPoster(_ label: String, image: String) throws -> String {
            let slot = root.appendingPathComponent(label, isDirectory: true)
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            let frame = slot.appendingPathComponent(VideoStillFrame.cacheFileName(for: revision))
            try FileManager.default.copyItem(atPath: image, toPath: frame.path)
            return frame.path
        }
        let posterRed = try! cachedPoster("red", image: thumbRed)
        let posterBlue = try! cachedPoster("blue", image: thumbBlue)
        manager.wallpapers = [VideoWallpaper(
            id: "card-a", title: "A", path: videoD, staticFramePath: posterRed
        )]
        check(waitFor(timeout: 4.0) { looksRed(centerPixel(in: inspector)) },
              "s8-same-path-static-frame-arrives")
        manager.blockResolvedThumbnail(for: videoD)
        manager.wallpapers = [VideoWallpaper(
            id: "card-a", title: "A", path: videoD, staticFramePath: posterBlue
        )]
        drain(0.05)
        check(looksRed(centerPixel(in: inspector)), "s16-derived-path-update-keeps-current-pixels-while-resolving")
        manager.releaseResolvedThumbnail(for: videoD)
        check(waitFor(timeout: 4.0) { looksBlue(centerPixel(in: inspector)) },
              "s8-same-path-static-frame-replaced")
        let incoming = root.appendingPathComponent("new-version.mp4")
        try! Data("alternate-video".utf8).write(to: incoming)
        try! FileManager.default.removeItem(atPath: videoD)
        inspector.updateLibraryActions(previewActions, sourceAvailable: false)
        precondition(rename(incoming.path, videoD) == 0)
        inspector.updateLibraryActions(previewActions, sourceAvailable: true)
        check(waitFor(timeout: 4.0) { placeholderVisible(in: inspector) && !looksBlue(centerPixel(in: inspector)) },
              "s8-recovery-does-not-reuse-the-old-poster")
        manager.wallpapers = [VideoWallpaper(id: "card-a", title: "A", path: videoD)]
        check(waitFor(timeout: 4.0) { noticeVisible(in: inspector) && placeholderVisible(in: inspector) },
              "s8-same-path-derived-assets-cleared")

        let originalSize = window.contentView!.bounds.size
        window.setContentSize(NSSize(width: originalSize.width, height: 320))
        container.layoutSubtreeIfNeeded()
        let maximumOffset = detailDocument.bounds.height - detailScroll.contentView.bounds.height
        detailScroll.contentView.scroll(to: NSPoint(x: 0, y: min(37, maximumOffset)))
        detailScroll.reflectScrolledClipView(detailScroll.contentView)
        let scrolledColors = (detailScroll.layer?.mask as? CAGradientLayer)?.colors as? [CGColor]
        detailScroll.contentView.scroll(to: .zero)
        detailScroll.reflectScrolledClipView(detailScroll.contentView)
        let returnedColors = (detailScroll.layer?.mask as? CAGradientLayer)?.colors as? [CGColor]
        let returnedViewport = detailDocument.convert(detailScroll.contentView.bounds, from: detailScroll.contentView)
        let returnedImageRect = initialPreview.convert(initialPreview.bounds, to: detailDocument)
        check(maximumOffset >= 37 && scrolledColors?.first?.alpha == 0 && returnedColors?.first?.alpha == 1
            && returnedViewport.contains(returnedImageRect) && returnedImageRect.minY == 8
            && initialPreview === firstSubview(of: inspector) { $0 is VideoLibraryInspectorPreviewSurfaceView },
            "s11-native-video-scroll-enables-fade-only-away-from-top")
        window.setContentSize(originalSize); container.layoutSubtreeIfNeeded()

        // 场景 7：面板关闭（视图释放）后的迟到回调安全
        manager.blockResolvedThumbnail(for: videoE)
        weak var weakInspector: VideoLibraryInspectorView?
        autoreleasepool {
            let second = VideoLibraryInspectorView(
                wallpaper: VideoWallpaper(id: "card-e", title: "E", path: videoE),
                wallpaperManager: manager, libraryActions: previewActions
            )
            weakInspector = second
            container.addSubview(second)
            drain(0.5)
            second.removeFromSuperview()
        }
        drain(0.2)
        let released = weakInspector == nil
        manager.releaseResolvedThumbnail(for: videoE)
        drain(1.0)
        check(released, "s7-closed-panel-view-released")
        check(true, "s7-late-callback-after-close-safe")

        var newFavorite = 0, newMembership = 0, newPrimary = 0
        let actions = WallpaperInspectorActions(state: .init(isPlaying: false, isFavorite: true, canPerformPrimary: true,
            canFavorite: true, canOrganize: true, playlistNames: ["New Store List"]), onPrimary: { newPrimary += 1 },
            onToggleFavorite: { newFavorite += 1 }, onChoosePlaylist: { _ in newMembership += 1 })
        let organized = VideoLibraryInspectorView(wallpaper: wallpaperA, wallpaperManager: manager, libraryActions: actions)
        container.addSubview(organized)
        organized.updateLibraryActions(actions)
        check(firstSubview(of: organized) { ($0 as? NSTextField)?.stringValue == "New Store List" } != nil
            && firstSubview(of: organized) { ($0 as? NSTextField)?.stringValue == "保留原标签" } == nil,
            "s9-injected-membership-replaces-old-tags-with-new-store-names")
        _ = organized.perform(NSSelectorFromString("toggleFavorite"))
        _ = organized.perform(NSSelectorFromString("presentTagPicker"))
        _ = organized.perform(NSSelectorFromString("setAsWallpaper"))
        check(newFavorite == 1 && newMembership == 1 && newPrimary == 1 && manager.primaryWrites == 0,
            "s9-fixed-actions-never-write-old-selection-owners")
        let readonly = WallpaperInspectorActions(state: .init(isPlaying: false, isFavorite: true, canPerformPrimary: true,
            canFavorite: false, canOrganize: false, playlistNames: ["New Store List"]), onPrimary: { newPrimary += 1 },
            onToggleFavorite: { newFavorite += 1 }, onChoosePlaylist: { _ in newMembership += 1 })
        organized.updateLibraryActions(readonly)
        _ = organized.perform(NSSelectorFromString("toggleFavorite"))
        _ = organized.perform(NSSelectorFromString("presentTagPicker"))
        check(newFavorite == 1 && newMembership == 1,
            "s9-readonly-injected-actions-refuse-organization")
        check(firstSubview(of: organized) { ($0 as? NSScrollView).map { !$0.hasVerticalScroller && !$0.hasHorizontalScroller } == true } != nil,
            "s9-original-hidden-inspector-scrollbars-preserved")
        let offlineFavorite = WallpaperInspectorActions(state: .init(isPlaying: false, isFavorite: true, canPerformPrimary: false,
            canFavorite: true, canOrganize: false, playlistNames: ["New Store List"]), onPrimary: { newPrimary += 1 },
            onToggleFavorite: { newFavorite += 1 }, onChoosePlaylist: { _ in newMembership += 1 })
        organized.updateLibraryActions(offlineFavorite)
        let favoriteControl = firstSubview(of: organized) { ($0 as? InspectorFooterButton)?.action == NSSelectorFromString("toggleFavorite") } as? InspectorFooterButton
        let playlistControl = firstSubview(of: organized) { ($0 as? InspectorFooterButton)?.action == NSSelectorFromString("presentTagPicker") } as? InspectorFooterButton
        let offlinePress = favoriteControl?.accessibilityPerformPress() == true
        _ = organized.perform(NSSelectorFromString("presentTagPicker"))
        check(favoriteControl?.isEnabled == true && offlinePress && newFavorite == 2 && playlistControl?.isEnabled == false
            && newMembership == 1 && newPrimary == 1, "s9-native-offline-favorite-removes-without-enabling-list-or-playback")
        organized.updateLibraryActions(readonly)
        let readonlyFavoriteControl = firstSubview(of: organized) { ($0 as? InspectorFooterButton)?.action == NSSelectorFromString("toggleFavorite") } as? InspectorFooterButton
        check(readonlyFavoriteControl?.isEnabled == false && readonlyFavoriteControl?.accessibilityPerformPress() == false
            && newFavorite == 2, "s9-native-readonly-favorite-refuses-accessibility-press")

        drain(0.1)
        let beforeObjectChange = (InspectorFooterWorkProbe.symbols, InspectorFooterWorkProbe.titles)
        manager.objectWillChange.send()
        drain(0.1)
        let objectChangeWork = (InspectorFooterWorkProbe.symbols - beforeObjectChange.0,
            InspectorFooterWorkProbe.titles - beforeObjectChange.1)
        check(objectChangeWork == (0, 0), "s15-unrelated-manager-change-does-not-rewrite-footer")
        let unchangedWallpapers = manager.wallpapers
        let beforeLibraryPublish = (InspectorFooterWorkProbe.symbols, InspectorFooterWorkProbe.titles)
        manager.wallpapers = unchangedWallpapers
        drain(0.1)
        let libraryPublishWork = (InspectorFooterWorkProbe.symbols - beforeLibraryPublish.0,
            InspectorFooterWorkProbe.titles - beforeLibraryPublish.1)
        check(libraryPublishWork == (0, 0), "s15-identical-library-publish-does-not-rewrite-footer")
        print("DETAIL s15-footer-work object=\(objectChangeWork) identical-library=\(libraryPublishWork)")

        let primaryControl = firstSubview(of: organized) { ($0 as? InspectorFooterButton)?.action == NSSelectorFromString("setAsWallpaper") } as! InspectorFooterButton
        let favoriteFooter = readonlyFavoriteControl!
        let primaryIcon = firstSubview(of: primaryControl) { $0 is NSImageView } as! NSImageView
        let favoriteIcon = firstSubview(of: favoriteFooter) { $0 is NSImageView } as! NSImageView
        let idlePrimaryImage = primaryIcon.image?.tiffRepresentation
        let filledFavoriteImage = favoriteIcon.image?.tiffRepresentation
        var injectedStops = 0, injectedFavorites = 0
        let playingActions = WallpaperInspectorActions(state: .init(isPlaying: true, isFavorite: false, canPerformPrimary: true,
            canFavorite: true, canOrganize: false, playlistNames: ["New Store List"]), onPrimary: { injectedStops += 1 },
            onToggleFavorite: { injectedFavorites += 1 }, onChoosePlaylist: { _ in newMembership += 1 })
        organized.updateLibraryActions(playingActions)
        let stopTitle = firstSubview(of: primaryControl) { ($0 as? NSTextField)?.stringValue == String(localized: "Stop Playback") } != nil
        let stopPrimaryImage = primaryIcon.image?.tiffRepresentation
        let outlineFavoriteImage = favoriteIcon.image?.tiffRepresentation
        let primaryChanged = idlePrimaryImage != nil && stopPrimaryImage != nil && stopPrimaryImage != idlePrimaryImage
        let favoriteChanged = filledFavoriteImage != nil && outlineFavoriteImage != nil && outlineFavoriteImage != filledFavoriteImage
        let stopPressed = primaryControl.accessibilityPerformPress()
        let favoritePressed = favoriteFooter.accessibilityPerformPress()
        check(stopTitle && primaryChanged && favoriteChanged && primaryControl.isEnabled && favoriteFooter.isEnabled
            && playlistControl?.isEnabled == false && stopPressed && favoritePressed && injectedStops == 1 && injectedFavorites == 1
            && manager.primaryWrites == 0,
            "s15-injected-playing-favorite-and-permissions-update-native-footer")
        let stoppedActions = WallpaperInspectorActions(state: .init(isPlaying: false, isFavorite: true, canPerformPrimary: false,
            canFavorite: false, canOrganize: false, playlistNames: ["New Store List"]), onPrimary: { injectedStops += 1 },
            onToggleFavorite: { injectedFavorites += 1 }, onChoosePlaylist: { _ in newMembership += 1 })
        organized.updateLibraryActions(stoppedActions)
        let playTitle = firstSubview(of: primaryControl) { ($0 as? NSTextField)?.stringValue == String(localized: "Set as Wallpaper") } != nil
        check(playTitle && primaryIcon.image?.tiffRepresentation == idlePrimaryImage
            && favoriteIcon.image?.tiffRepresentation == filledFavoriteImage
            && !primaryControl.isEnabled && !favoriteFooter.isEnabled && playlistControl?.isEnabled == false
            && !primaryControl.accessibilityPerformPress() && !favoriteFooter.accessibilityPerformPress()
            && injectedStops == 1 && injectedFavorites == 1,
            "s15-stopped-and-disabled-footer-restores-icons-and-refuses-actions")
        organized.removeFromSuperview()

        // Hold the actual single generation lane. A separate public consumer
        // joins the real view at its mounted target, then withdraws. No private
        // cache state, source decoder or product cancellation is mocked.
        let demandProbe = InspectorCacheDemandProbe.shared
        let demandCache = VideoLibraryThumbnailStore.sharedCache
        func makeDemandView(_ key: String, manager: WallpaperManager) -> VideoLibraryInspectorView {
            let value = VideoWallpaper(id: key, title: "Lease", path: videoA)
            manager.wallpapers = [value]
            manager.setResolvedThumbnail(key, for: videoA)
            let view = VideoLibraryInspectorView(wallpaper: value, wallpaperManager: manager, libraryActions: previewActions)
            container.addSubview(view)
            view.frame = container.bounds
            view.layoutSubtreeIfNeeded()
            return view
        }
        func currentRequest(_ view: VideoLibraryInspectorView) -> ThumbnailRequest {
            let surface = firstSubview(of: view) { $0 is VideoLibraryInspectorPreviewSurfaceView }!
            return ThumbnailRequest(size: surface.bounds.size, scale: view.window!.backingScaleFactor, mode: .fill)!
        }
        func blockSources(_ name: String) -> () -> Void {
            var completed = 0
            let paths = (0..<4).map { root.appendingPathComponent("\(name)-\($0).jpg").path }
            for path in paths {
                writeJPEG(path, red: 0.5, green: 0.5, blue: 0.5, width: 24, height: 24)
                demandProbe.hold(path)
                demandCache.load(forKey: path,
                    input: .sourceFile(URL(filePath: path, directoryHint: .notDirectory))) { _ in completed += 1 }
            }
            precondition(waitFor(timeout: 3) { paths.allSatisfy { demandProbe.loadCount($0) == 1 } })
            return {
                paths.forEach { demandProbe.release($0) }
                precondition(waitFor(timeout: 3) { completed == 4 })
            }
        }
        let queuedPath = root.appendingPathComponent("cancelled-inspector.jpg").path
        writeJPEG(queuedPath, red: 0.1, green: 0.8, blue: 0.2, width: 24, height: 24)
        let queuedRelease = blockSources("queue-blocker-\(UUID().uuidString)")
        let queuedManager = WallpaperManager()
        let queuedView = makeDemandView(queuedPath, manager: queuedManager)
        precondition(waitFor(timeout: 3) { demandProbe.registrationCount(queuedPath) == 1 })
        let queuedRequest = currentRequest(queuedView)
        let queuedConsumer = ThumbnailCacheRequestCancellation()
        demandCache.load(forKey: queuedPath, request: queuedRequest, cancellation: queuedConsumer,
            input: .sourceFile(URL(filePath: queuedPath, directoryHint: .notDirectory)), completion: { _ in })
        precondition(waitFor(timeout: 3) { demandProbe.registrationCount(queuedPath) == 2 })
        queuedConsumer.cancel()
        queuedView.removeFromSuperview()
        let requestsBeforeNotification = demandProbe.registrationCount(queuedPath)
        queuedManager.notifyThumbnailReady(forPath: videoA)
        drain(0.1)
        check(demandProbe.registrationCount(queuedPath) == requestsBeforeNotification,
              "s12-removed-inspector-does-not-reacquire-on-thumbnail-notification")
        queuedRelease()
        check(demandProbe.allRegistrationsCancelled(queuedPath) && demandProbe.loadCount(queuedPath) == 0
            && demandCache.cachedImage(forKey: queuedPath) == nil && demandCache.cachedImage(forKey: queuedPath, request: queuedRequest) == nil,
              "s12-removed-only-consumer-detaches-before-queued-source")

        let sharedPath = root.appendingPathComponent("shared-inspector.jpg").path
        writeJPEG(sharedPath, red: 0.1, green: 0.8, blue: 0.2, width: 24, height: 24)
        let sharedRelease = blockSources("shared-blocker-\(UUID().uuidString)")
        let sharedManager = WallpaperManager()
        let withdrawn = makeDemandView(sharedPath, manager: sharedManager)
        let remaining = makeDemandView(sharedPath, manager: sharedManager)
        precondition(waitFor(timeout: 3) { demandProbe.registrationCount(sharedPath) == 2 })
        let sharedRequest = currentRequest(remaining)
        precondition(currentRequest(withdrawn) == sharedRequest, "mounted consumers must share the same real target")
        let producerConsumer = ThumbnailCacheRequestCancellation()
        demandCache.load(forKey: sharedPath, request: sharedRequest, cancellation: producerConsumer,
            input: .sourceFile(URL(filePath: sharedPath, directoryHint: .notDirectory)), completion: { _ in })
        precondition(waitFor(timeout: 3) { demandProbe.registrationCount(sharedPath) == 3 })
        producerConsumer.cancel()
        withdrawn.removeFromSuperview()
        sharedRelease()
        precondition(waitFor(timeout: 3) { !placeholderVisible(in: remaining) })
        if demandProbe.loadCount(sharedPath) != 1 || !looksGreen(centerPixel(in: remaining)) {
            print("DETAIL s12-shared requests=\(demandProbe.requestDescriptions(sharedPath)) loads=\(demandProbe.loadCount(sharedPath)) pixel=\(String(describing: centerPixel(in: remaining)))")
        }
        check(demandProbe.loadCount(sharedPath) == 1 && looksGreen(centerPixel(in: remaining)),
              "s12-other-consumer-keeps-the-shared-producer-alive")
        check(placeholderVisible(in: withdrawn), "s12-removed-consumer-does-not-receive-shared-result")
        container.addSubview(withdrawn)
        withdrawn.frame = container.bounds; withdrawn.layoutSubtreeIfNeeded()
        precondition(waitFor(timeout: 3) { !placeholderVisible(in: withdrawn) })
        let shownImage = firstSubview(of: withdrawn) { $0 is VideoLibraryInspectorPreviewSurfaceView }
        withdrawn.removeFromSuperview()
        let registrationsBeforeCompletedRemount = demandProbe.registrationCount(sharedPath)
        container.addSubview(withdrawn); withdrawn.layoutSubtreeIfNeeded()
        check(!placeholderVisible(in: withdrawn) && demandProbe.loadCount(sharedPath) == 1
            && demandProbe.registrationCount(sharedPath) == registrationsBeforeCompletedRemount
            && shownImage === firstSubview(of: withdrawn) { $0 is VideoLibraryInspectorPreviewSurfaceView },
              "s12-completed-remount-keeps-current-image-without-new-demand-or-decoding")
        withdrawn.removeFromSuperview(); remaining.removeFromSuperview()

        let releasedPath = root.appendingPathComponent("released-inspector.jpg").path
        writeJPEG(releasedPath, red: 0.8, green: 0.1, blue: 0.2, width: 24, height: 24)
        let releasedManager = WallpaperManager()
        let releasedBlocker = blockSources("released-blocker-\(UUID().uuidString)")
        weak var releasedDemandView: VideoLibraryInspectorView?
        autoreleasepool {
            let value = makeDemandView(releasedPath, manager: releasedManager)
            releasedDemandView = value
            precondition(waitFor(timeout: 3) { demandProbe.registrationCount(releasedPath) == 1 })
            value.removeFromSuperview()
        }
        releasedBlocker()
        drain(0.05)
        check(releasedDemandView == nil && demandProbe.allRegistrationsCancelled(releasedPath),
              "s12-released-view-cancels-its-registered-consumer")

        let metadataPath = root.appendingPathComponent("pending-metadata.mp4").path
        try! Data("pending-metadata".utf8).write(to: URL(fileURLWithPath: metadataPath))
        let metadataManager = WallpaperManager()
        let metadataWallpaper = VideoWallpaper(id: "pending-metadata", title: "Metadata", path: metadataPath)
        metadataManager.wallpapers = [metadataWallpaper]
        metadataManager.setResolvedThumbnail(thumbGreen, for: metadataPath)
        InspectorMetadataProbe.heldPaths.insert(metadataPath)
        InspectorContentBuildProbe.bodiesByView.removeAll()
        let metadataView = VideoLibraryInspectorView(wallpaper: metadataWallpaper, wallpaperManager: metadataManager, libraryActions: previewActions)
        let metadataIdentity = ObjectIdentifier(metadataView)
        let beforeFirstMount = InspectorContentBuildProbe.bodiesByView[metadataIdentity, default: 0]
        container.addSubview(metadataView); metadataView.frame = container.bounds
        precondition(waitFor(timeout: 3) { InspectorMetadataProbe.pending[metadataPath]?.count == 1 })
        drain(0.03)
        check(InspectorMetadataProbe.starts[metadataPath] == 1,
              "s13-first-mount-does-not-duplicate-inflight-metadata")
        check(beforeFirstMount == 1 && InspectorContentBuildProbe.bodiesByView[metadataIdentity] == beforeFirstMount,
              "s17-subscription-initial-value-does-not-rebuild-mounted-template")
        let beforeFirstPublication = InspectorContentBuildProbe.bodiesByView[metadataIdentity, default: 0]
        let firstPublished = VideoWallpaper(id: metadataWallpaper.id, title: "First real publication", path: metadataPath,
            thumbnailPath: thumbBlue)
        metadataManager.setResolvedThumbnail(thumbBlue, for: metadataPath)
        metadataManager.wallpapers = [firstPublished]
        check(waitFor(timeout: 3) {
            firstSubview(of: metadataView) { ($0 as? NSTextField)?.stringValue == firstPublished.title } != nil
                && looksBlue(centerPixel(in: metadataView))
        } && InspectorContentBuildProbe.bodiesByView[metadataIdentity] == beforeFirstPublication
            && InspectorMetadataProbe.starts[metadataPath] == 1 && InspectorMetadataProbe.terminals[metadataPath] == nil,
              "s17-first-real-publication-updates-body-and-preview-while-metadata-is-held")
        let beforeIdenticalPublication = InspectorContentBuildProbe.bodiesByView[metadataIdentity, default: 0]
        metadataManager.wallpapers = [firstPublished]
        drain(0.03)
        check(InspectorContentBuildProbe.bodiesByView[metadataIdentity] == beforeIdenticalPublication,
              "s17-later-identical-model-publication-still-refreshes-external-assets")
        metadataView.removeFromSuperview()
        container.addSubview(metadataView); metadataView.layoutSubtreeIfNeeded()
        precondition(waitFor(timeout: 3) { InspectorMetadataProbe.pending[metadataPath]?.count == 2 })
        check(InspectorMetadataProbe.starts[metadataPath] == 2, "s13-pending-metadata-remount-restarts")
        try! FileManager.default.removeItem(atPath: metadataPath)
        metadataManager.wallpapers = [firstPublished]
        check(waitFor(timeout: 3) { firstSubview(of: metadataView) {
            ($0 as? NSTextField)?.stringValue == missingSourceText && !$0.isHiddenOrHasHiddenAncestor } != nil },
            "s18-identical-publication-detects-actual-source-removal")
        try! Data("restored-owned-source".utf8).write(to: URL(fileURLWithPath: metadataPath))
        metadataManager.wallpapers = [firstPublished]
        check(waitFor(timeout: 3) { firstSubview(of: metadataView) {
            ($0 as? NSTextField)?.stringValue == missingSourceText && !$0.isHiddenOrHasHiddenAncestor } == nil },
            "s18-identical-publication-clears-notice-after-source-recovery")
        check(waitFor(timeout: 3) { InspectorMetadataProbe.pending[metadataPath]?.count == 3 },
              "s18-source-recovery-restarts-inflight-metadata")
        InspectorMetadataProbe.release(metadataPath)
        precondition(waitFor(timeout: 3) {
            firstSubview(of: metadataView) { ($0 as? NSTextField)?.stringValue == "High Efficiency Video Coding Long Value" } != nil
        })
        check(InspectorMetadataProbe.starts[metadataPath] == 3 && InspectorMetadataProbe.terminals[metadataPath] == 1,
              "s18-only-recovered-metadata-can-publish")
        metadataView.removeFromSuperview()
        container.addSubview(metadataView); metadataView.layoutSubtreeIfNeeded(); drain(0.05)
        check(InspectorMetadataProbe.starts[metadataPath] == 3 && InspectorMetadataProbe.terminals[metadataPath] == 1,
              "s13-completed-metadata-remount-does-not-reread")
        metadataView.removeFromSuperview()

        if #available(macOS 26.0, *) {
            let source = root.appendingPathComponent("source.mov")
            let replacement = root.appendingPathComponent("replacement.mov")
            let audioOnly = root.appendingPathComponent("audio-only.mov")
            var fixturesReady = false
            Task { @MainActor in
                try! await VideoTrackMetadataFixtures.writeH264(source, width: 320, height: 180, rotationAngle: 0,
                    frameDuration: CMTime(value: 1, timescale: 24))
                try! await VideoTrackMetadataFixtures.writeH264(replacement, width: 192, height: 108, rotationAngle: 0,
                    frameDuration: CMTime(value: 1, timescale: 60))
                try! await VideoTrackMetadataFixtures.writeAudioOnlyMOV(audioOnly)
                fixturesReady = true
            }
            precondition(waitFor(timeout: 15) { fixturesReady })
            let independentClip = ProcessInfo.processInfo.environment["MWX_VIDEO_INSPECTOR_REPLACEMENT_CLIP"]
            let atomicReplacement = root.appendingPathComponent("staged-original.mov")
            try! FileManager.default.copyItem(at: independentClip.map { URL(fileURLWithPath: $0) } ?? source,
                                              to: atomicReplacement)
            let sourceManager = WallpaperManager()
            let movie = VideoWallpaper(id: "original-video", title: "Original Video", path: source.path)
            InspectorMetadataProbe.actualPaths.insert(source.path)
            sourceManager.wallpapers = [movie]
            let view = VideoLibraryInspectorView(wallpaper: movie, wallpaperManager: sourceManager, libraryActions: previewActions)
            container.addSubview(view)
            view.layoutSubtreeIfNeeded()
            func shows(_ text: String) -> Bool {
                firstSubview(of: view) { ($0 as? NSTextField)?.stringValue == text && !$0.isHiddenOrHasHiddenAncestor } != nil
            }
            check(waitFor(timeout: 5) { shows("320 × 180") && shows("H.264") && shows("24 FPS") },
                "s19-mounted-inspector-reads-first-real-h264-track")
            try! FileManager.default.removeItem(at: source)
            view.updateLibraryActions(previewActions, sourceAvailable: false)
            check(waitFor(timeout: 3) { shows(missingSourceText) },
                "s19-same-real-source-reports-missing-before-recovery")
            try! FileManager.default.moveItem(at: replacement, to: source)
            view.updateLibraryActions(previewActions, sourceAvailable: true)
            check(waitFor(timeout: 5) { shows("192 × 108") && shows("60 FPS") && !shows("24 FPS") &&
                !shows(missingSourceText) },
                "s19-mounted-inspector-updates-to-restored-h264-track")
            sourceManager.wallpapers = [movie]
            view.removeFromSuperview()
            container.addSubview(view)
            view.layoutSubtreeIfNeeded()
            drain(0.05)
            check(InspectorMetadataProbe.starts[source.path] == 2 && InspectorMetadataProbe.terminals[source.path] == 2
                && InspectorContentBuildProbe.bodiesByView[ObjectIdentifier(view)] == 1 && shows("60 FPS"),
                "s19-unchanged-source-and-remount-reuse-recovered-track")
            view.removeFromSuperview()

            try! FileManager.default.moveItem(at: source, to: replacement)
            let reopened = VideoLibraryInspectorView(wallpaper: movie, wallpaperManager: sourceManager, libraryActions: previewActions)
            container.addSubview(reopened)
            check(waitFor(timeout: 3) { InspectorMetadataProbe.terminals[source.path] == 3 &&
                firstSubview(of: reopened) { ($0 as? NSTextField)?.stringValue == missingSourceText && !$0.isHiddenOrHasHiddenAncestor } != nil },
                "s19-initially-missing-source-settles-with-notice")
            try! FileManager.default.moveItem(at: replacement, to: source)
            sourceManager.wallpapers = [movie]
            check(waitFor(timeout: 5) { InspectorMetadataProbe.starts[source.path] == 4 && InspectorMetadataProbe.terminals[source.path] == 4 &&
                firstSubview(of: reopened) { ($0 as? NSTextField)?.stringValue == "60 FPS" && !$0.isHiddenOrHasHiddenAncestor } != nil },
                "s19-initially-missing-source-recovers-real-track")
            reopened.removeFromSuperview()

            try! FileManager.default.moveItem(at: source, to: replacement)
            let recoveredDuringRead = VideoLibraryInspectorView(wallpaper: movie, wallpaperManager: sourceManager, libraryActions: previewActions)
            container.addSubview(recoveredDuringRead)
            try! FileManager.default.moveItem(at: replacement, to: source)
            check(waitFor(timeout: 5) {
                firstSubview(of: recoveredDuringRead) { ($0 as? NSTextField)?.stringValue == "60 FPS" && !$0.isHiddenOrHasHiddenAncestor } != nil &&
                firstSubview(of: recoveredDuringRead) { ($0 as? NSTextField)?.stringValue == missingSourceText && !$0.isHiddenOrHasHiddenAncestor } == nil
            }, "s19-read-in-progress-observes-restored-source-before-next-publication")
            recoveredDuringRead.removeFromSuperview()

            let atomicSource = root.appendingPathComponent("same-readable-path.mov")
            try! FileManager.default.copyItem(at: source, to: atomicSource)
            let atomicMovie = VideoWallpaper(id: "same-readable-source", title: "Same Readable Source",
                path: atomicSource.path, resolution: "192 × 108")
            InspectorMetadataProbe.actualPaths.insert(atomicSource.path)
            sourceManager.wallpapers = [atomicMovie]
            let atomicView = VideoLibraryInspectorView(wallpaper: atomicMovie, wallpaperManager: sourceManager,
                                                       libraryActions: previewActions)
            container.addSubview(atomicView)
            atomicView.layoutSubtreeIfNeeded()
            func atomicShows(_ values: [String]) -> Bool {
                values.allSatisfy { text in
                    firstSubview(of: atomicView) {
                        ($0 as? NSTextField)?.stringValue == text && !$0.isHiddenOrHasHiddenAncestor
                    } != nil
                }
            }
            check(waitFor(timeout: 5) { atomicShows(["192 × 108", "60 FPS"]) }, "s20-atomic-baseline-real-track")
            precondition(rename(audioOnly.path, atomicSource.path) == 0)
            atomicView.updateLibraryActions(previewActions, sourceAvailable: true, sourceReplaced: true)
            let audioReadComplete = waitFor(timeout: 5) { InspectorMetadataProbe.terminals[atomicSource.path] == 2 }
            let unknownResolution = firstSubview(of: atomicView) { view in
                guard let cell = view as? NSStackView, !cell.isHiddenOrHasHiddenAncestor else { return false }
                return cell.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
                    == [String(localized: "Resolution"), String(localized: "Unknown")]
            }
            check(audioReadComplete && unknownResolution != nil && !atomicShows(["192 × 108"])
                && !atomicShows([String(localized: "Nominal Frame Rate")]) && !atomicShows(["H.264"])
                && !atomicShows([missingSourceText]),
                "s20-readable-audio-replacement-clears-indexed-video-facts")
            precondition(rename(atomicReplacement.path, atomicSource.path) == 0)
            let newResolution = independentClip == nil ? "320 × 180" : "1920 × 1080"
            atomicView.updateLibraryActions(previewActions, sourceAvailable: true, sourceReplaced: true)
            check(waitFor(timeout: 5) { atomicShows([newResolution, "24 FPS", "H.264"]) }
                && !atomicShows([missingSourceText]) && !atomicShows(["60 FPS"]),
                "s20-same-readable-path-replaces-native-size-and-nominal-fps")
            atomicView.updateLibraryActions(previewActions)
            sourceManager.wallpapers = [atomicMovie]
            drain(0.05)
            check(InspectorMetadataProbe.starts[atomicSource.path] == 3 && atomicShows([newResolution, "24 FPS"])
                && InspectorContentBuildProbe.bodiesByView[ObjectIdentifier(atomicView)] == 1,
                "s20-duplicate-publication-reuses-the-same-body-and-metadata")
            atomicView.removeFromSuperview()
            try! FileManager.default.copyItem(at: source, to: atomicReplacement)
            precondition(rename(atomicReplacement.path, atomicSource.path) == 0)
            atomicView.updateLibraryActions(previewActions, sourceAvailable: true, sourceReplaced: true)
            check(InspectorMetadataProbe.starts[atomicSource.path] == 3,
                "s20-detached-view-defers-track-read-until-remount")
            container.addSubview(atomicView)
            check(waitFor(timeout: 5) { atomicShows(["192 × 108", "60 FPS"])
                && InspectorMetadataProbe.terminals[atomicSource.path] == 4 },
                "s20-remount-adopts-replacement-observed-while-detached")
            atomicView.removeFromSuperview()
        }

        let contentBuilds = ["initial": initialContentBuilds, "firstFinal": InspectorContentBuildProbe.finalBodies[videoA]?.first ?? -1]
        print("CONTENT BUILDS " + String(data: try! JSONEncoder().encode(contentBuilds), encoding: .utf8)!)
        print("PREVIEW LOOKUPS " + String(data: try! JSONEncoder().encode(previewLookupWork), encoding: .utf8)!)
        if failureNames.isEmpty {
            print("ALL SCENARIOS PASS")
        } else {
            print("FAILED: \(failureNames.joined(separator: ","))")
        }
    }


}
