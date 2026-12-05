import AppKit
import AVFoundation

@available(macOS 26.0, *)
@MainActor func checkVideoInspectorSourceRevisions(in container: NSView, root: URL, previewActions: WallpaperInspectorActions) {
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
