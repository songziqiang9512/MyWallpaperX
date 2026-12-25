import Combine
import Foundation
import ImageIO

/// App-owned recovery for the three existing persistence owners. The SQLite
/// relationship transaction is not presented as a cross-owner transaction.
@MainActor final class PersonalSettingsImportCoordinator: ObservableObject {
    @Published private(set) var isApplying = false
    @Published private(set) var recoveryMessage: String?
    var allowsEditing: Bool { !isApplying && recoveryMessage == nil }

    private let manager: WallpaperManager
    private let images: SILService
    private let collections: UserCollectionsController
    private let recoveryURL: URL
    private let readVideoSort: @MainActor () throws -> WallpaperLibraryVideoSortPreference
    private let validateVideoSort: @MainActor (WallpaperLibraryVideoSortPatch, UUID) throws -> Void
    private let applyVideoSort: @MainActor (WallpaperLibraryVideoSortPatch, UUID) throws -> Void
    private let beforeApply: @MainActor () -> Void
    private var generation: UInt64 = 0
    private var preparingResetEpoch: UUID?

    private enum Stage: Int, Codable, Sendable {
        case prepared, videos, images, relationships, preferences, viewSort
    }
    private struct Recovery: Codable, Sendable {
        let schemaVersion: Int
        var stage: Stage
        let importedAt: Date
        let plan: LibraryPersonalSettingsPlan
        let videoSortPatch: WallpaperLibraryVideoSortPatch?
    }

    init(manager: WallpaperManager, images: SILService, collections: UserCollectionsController,
         recoveryURL: URL,
         readVideoSort: @escaping @MainActor () throws -> WallpaperLibraryVideoSortPreference,
         validateVideoSort: @escaping @MainActor (WallpaperLibraryVideoSortPatch, UUID) throws -> Void,
         applyVideoSort: @escaping @MainActor (WallpaperLibraryVideoSortPatch, UUID) throws -> Void,
         beforeApply: @escaping @MainActor () -> Void = {}) {
        self.manager = manager; self.images = images; self.collections = collections
        self.recoveryURL = recoveryURL; self.beforeApply = beforeApply
        self.readVideoSort = readVideoSort; self.validateVideoSort = validateVideoSort; self.applyVideoSort = applyVideoSort
        do {
            if let recovery = try readRecovery() {
                recoveryMessage = PersonalSettingsError.recoveryRequired(String(describing: recovery.stage)).localizedDescription
            }
        } catch { recoveryMessage = error.localizedDescription }
    }

    func exportPersonalSettings(to url: URL) async throws -> PersonalSettingsExportSummary {
        guard !isApplying else { throw PersonalSettingsError.importInProgress }
        guard recoveryMessage == nil else { throw PersonalSettingsError.recoveryRequired(recoveryMessage ?? "") }
        guard manager.videoLibrary.didFinishInitialIndexLoad else { throw PersonalSettingsError.indexLoading }
        let sources = manager.personalSettingsSources + images.personalSettingsSources
        var preferences = currentPreferences()
        preferences.videoLibrarySort = try readVideoSort()
        let state = collections.snapshot
        let covers = try await collections.playlistCoverAssets(ids: Set(state.playlists.compactMap(\.customCoverAssetID)),
                                                               expectedEpoch: state.resetEpoch)
        let exportedAt = Date()
        let worker = Task.detached(priority: .utility) { [preferences] in
            let payload = try LibraryPersonalSettings.export(sources: sources, preferences: preferences,
                state: state, coverAssets: covers, at: exportedAt)
            try LibraryPersonalSettings.encode(payload).write(to: url, options: .atomic)
            return PersonalSettingsExportSummary(wallpaperCount: payload.collections.favoriteStates.count,
                tagCount: payload.collections.playlists.count)
        }
        return try await worker.value
    }

    func importPersonalSettings(from url: URL) async throws -> PersonalSettingsImportSummary {
        try admitImport()
        guard recoveryMessage == nil else { throw PersonalSettingsError.recoveryRequired(recoveryMessage ?? "") }
        do {
            if let _ = try readRecovery() { throw PersonalSettingsError.recoveryRequired(String(localized: "An import is waiting to be restored")) }
        } catch {
            recoveryMessage = error.localizedDescription
            throw error
        }
        isApplying = true
        defer {
            preparingResetEpoch = nil
            isApplying = false
        }
        let epoch = generation, state = collections.snapshot
        let sources = manager.personalSettingsSources + images.personalSettingsSources
        let preferences = currentPreferences()
        let videoSortBefore = try readVideoSort()
        preparingResetEpoch = state.resetEpoch
        let worker = Task.detached(priority: .utility) {
            let payload = try LibraryPersonalSettings.decode(Data(contentsOf: url))
            try Self.validateCustomCoverCopies(payload.collections.coverAssets)
            let importedPaths = payload.sources.map(\.path) + payload.collections.locators.compactMap { $0.locator.path }
            // When the profile uses a path, existing rows still supply the first spelling.
            let paths = importedPaths.isEmpty ? importedPaths : sources.map(\.path) + importedPaths
            var normalized: [String: String] = [:]
            for path in paths where normalized[path] == nil {
                normalized[path] = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            }
            let uniquePaths = Set(importedPaths.map { normalized[$0] ?? $0 })
            let missing = uniquePaths.filter { !FileManager.default.fileExists(atPath: $0) }.count
            return (payload, normalized, missing)
        }
        let (payload, paths, missing) = try await worker.value
        preparingResetEpoch = nil
        try requireGeneration(epoch, resetEpoch: state.resetEpoch)
        let target = payload.preferences.applying(to: manager.settings)
        var targetPreferences = PersonalSettingsPreferences(from: target)
        let importedPostProcessing = payload.preferences.compatibleScenePostProcessing ?? preferences.compatibleScenePostProcessing
        targetPreferences.scenePostProcessingMode = importedPostProcessing?.rawValue
        targetPreferences.sceneShadowQuality =
            (payload.preferences.compatibleSceneShadows ?? preferences.compatibleSceneShadows)?.rawValue
        targetPreferences.scenePointVolumeQuality =
            (payload.preferences.compatibleSceneVolumeLighting ?? preferences.compatibleSceneVolumeLighting)?.rawValue
        targetPreferences.sceneReflectionQuality =
            (payload.preferences.compatibleSceneReflections ?? preferences.compatibleSceneReflections)?.rawValue
        targetPreferences.sceneTextureQuality =
            (payload.preferences.compatibleSceneTextures ?? preferences.compatibleSceneTextures)?.rawValue
        targetPreferences.sceneAntiAliasingMode =
            (payload.preferences.compatibleSceneAntiAliasing ?? preferences.compatibleSceneAntiAliasing)?.rawValue
        targetPreferences.sceneHDRDisplayEnabled = importedPostProcessing?.requestsDisplayHDR
        targetPreferences.sceneMediaInfoEnabled = payload.preferences.sceneMediaInfoEnabled ?? preferences.sceneMediaInfoEnabled
        let importedFrameRate = payload.preferences.compatibleAnimationFrameRate
        targetPreferences.animationFramesPerSecond = importedFrameRate?.rawValue ?? preferences.animationFramesPerSecond
        targetPreferences.playbackPerformanceProfile = AnimationFrameRate.legacyValue(targetPreferences.animationFramesPerSecond)
        targetPreferences.webFrameRateMode = payload.preferences.webFrameRateMode
            .flatMap(WebFrameRateMode.init(rawValue:))?.rawValue ?? preferences.webFrameRateMode
        let plan = try LibraryPersonalSettings.plan(payload, sources: sources, beforePreferences: preferences,
            targetPreferences: targetPreferences, state: state, normalizedPaths: paths, missingPathCount: missing)
        let videoSortPatch = payload.preferences.videoSortPatch(before: videoSortBefore)
        if let videoSortPatch { try validateVideoSort(videoSortPatch, state.resetEpoch) }
        // Parse/mapping/preconditions complete before the first persistent edit.
        guard collections.snapshot.organizationState == state.organizationState else { throw UserCollectionsError.organizationConflict }
        try validateSources(plan)
        guard currentPreferences() == preferences else { throw PersonalSettingsError.preferencesChanged }
        var recovery = Recovery(schemaVersion: 5, stage: .prepared, importedAt: Date(), plan: plan, videoSortPatch: videoSortPatch)
        try writeRecovery(recovery)
        recoveryMessage = PersonalSettingsError.recoveryRequired("prepared").localizedDescription
        return try await apply(&recovery, generation: epoch)
    }

    /// Imported copies are decoded once in the existing explicit-import worker,
    /// before any source or relationship owner is changed. No source file is read.
    nonisolated private static func validateCustomCoverCopies(_ assets: [WallpaperPlaylistCoverAsset]) throws {
        for asset in assets {
            // Inspect encoded properties before decoding any pixels. A small
            // declaration cannot admit a much larger encoded source image.
            guard asset.isValidControlledCopy,
                  let source = CGImageSourceCreateWithData(asset.imageData as CFData,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  WallpaperPlaylistCoverAsset.allowsCopy(encodedByteCount: asset.imageData.count, pixelWidth: width, pixelHeight: height),
                  width == asset.pixelWidth, height == asset.pixelHeight else {
                throw PersonalSettingsError.invalidPayload(String(localized: "The list cover copy’s size or data budget is invalid."))
            }
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == width, image.height == height else {
                throw PersonalSettingsError.invalidPayload(String(localized: "The list cover copy can’t be decoded."))
            }
        }
    }

    /// App startup calls this before admitting organization/settings editing.
    /// Missing and failed/corrupt recovery reads are distinct; errors never
    /// silently turn a half import into a fresh import.
    @discardableResult
    func resumeIfNeeded() async throws -> PersonalSettingsImportSummary? {
        try admitImport()
        let stored: Recovery
        do {
            guard let value = try readRecovery() else {
                recoveryMessage = nil
                return nil
            }
            stored = value
        } catch {
            recoveryMessage = error.localizedDescription
            throw error
        }
        isApplying = true
        defer { isApplying = false }
        var recovery = stored
        return try await apply(&recovery, generation: generation)
    }

    /// The App invokes this in the existing reset preparation barrier.
    func cancelForReset() {
        generation &+= 1
    }

    /// Exit revokes late continuations but retains durable recovery. The App then flushes the one relationship FIFO.
    func prepareForTermination() { generation &+= 1 }

    /// Only a committed new relationship epoch may retire the old import log.
    func clearRecoveryAfterReset() throws {
        // A superseded worker can still be reading a profile. It has not
        // written the recovery log and cannot cross requireGeneration.
        if isApplying {
            guard let preparingResetEpoch, preparingResetEpoch != collections.snapshot.resetEpoch, !collections.isResetting else {
                throw PersonalSettingsError.importInProgress
            }
        }
        if let stored = try readRecovery() {
            guard !isApplying else { throw PersonalSettingsError.importInProgress }
            guard stored.plan.resetEpoch != collections.snapshot.resetEpoch else { throw UserCollectionsError.staleResetEpoch }
            try FileManager.default.removeItem(at: recoveryURL)
        }
        recoveryMessage = nil
    }

    private func admitImport() throws {
        guard !isApplying else { throw PersonalSettingsError.importInProgress }
        guard !collections.isResetting else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: String(localized: "The library is resetting. Try again later.")])
        }
        guard manager.videoLibrary.didFinishInitialIndexLoad else { throw PersonalSettingsError.indexLoading }
    }

    private func apply(_ recovery: inout Recovery, generation epoch: UInt64) async throws -> PersonalSettingsImportSummary {
        do {
            try requireGeneration(epoch, resetEpoch: recovery.plan.resetEpoch)
            try validateSources(recovery.plan)
            let current = PersonalSettingsPreferences(from: manager.settings)
            let externalBefore = recovery.plan.beforePreferences
            let externalTarget = recovery.plan.targetPreferences
            var before = externalBefore, target = externalTarget
            // Only the WallpaperSettings fields cross into its original owner.
            before.sceneHDRDisplayEnabled = nil; target.sceneHDRDisplayEnabled = nil
            before.scenePostProcessingMode = nil; target.scenePostProcessingMode = nil
            before.sceneShadowQuality = nil; target.sceneShadowQuality = nil
            before.scenePointVolumeQuality = nil; target.scenePointVolumeQuality = nil
            before.sceneReflectionQuality = nil; target.sceneReflectionQuality = nil
            before.sceneTextureQuality = nil; target.sceneTextureQuality = nil
            before.sceneAntiAliasingMode = nil; target.sceneAntiAliasingMode = nil
            before.sceneMediaInfoEnabled = nil; target.sceneMediaInfoEnabled = nil
            before.playbackPerformanceProfile = nil; target.playbackPerformanceProfile = nil
            before.animationFramesPerSecond = nil; target.animationFramesPerSecond = nil
            before.webFrameRateMode = nil; target.webFrameRateMode = nil
            if recovery.schemaVersion == 3 {
                before.upgradeRecoverySettingsV3()
                target.upgradeRecoverySettingsV3()
            }
            if recovery.schemaVersion < 5 {
                before.menuShortcutOverrides = [:]
                target.menuShortcutOverrides = [:]
            }
            before.normalizeLegacyShortcutSnapshot()
            target.normalizeLegacyShortcutSnapshot()
            guard before == current || target == current else {
                throw PersonalSettingsError.preferencesChanged
            }
            if let patch = recovery.videoSortPatch { try validateVideoSort(patch, recovery.plan.resetEpoch) }
            if before != target || !recovery.plan.sourcePatches.isEmpty || recovery.plan.collections.hasEntriesToApply
                || externalBefore.sceneMediaInfoEnabled != externalTarget.sceneMediaInfoEnabled {
                beforeApply()
                try requireGeneration(epoch, resetEpoch: recovery.plan.resetEpoch)
            }
            if recovery.stage.rawValue < Stage.videos.rawValue {
                try manager.applyPersonalSettingsSources(recovery.plan.sourcePatches)
                recovery.stage = .videos; try writeRecovery(recovery)
            }
            if recovery.stage.rawValue < Stage.images.rawValue {
                try images.applyPersonalSettingsSources(recovery.plan.sourcePatches, at: recovery.importedAt)
                recovery.stage = .images; try writeRecovery(recovery)
            }
            if recovery.stage.rawValue < Stage.relationships.rawValue {
                _ = try await collections.applyPersonalSettings(recovery.plan.collections, commandID: recovery.plan.commandID,
                    expectedOrganization: recovery.plan.expectedOrganization, expectedEpoch: recovery.plan.resetEpoch)
                try requireGeneration(epoch, resetEpoch: recovery.plan.resetEpoch)
                recovery.stage = .relationships; try writeRecovery(recovery)
            }
            if recovery.stage.rawValue < Stage.preferences.rawValue {
                // Relationship persistence above may have yielded to an edit
                // in Settings; check each owner once at this consumption point.
                var projectedTarget = externalTarget
                // Old journals materialized the implicit HDR-on default in
                // both snapshots, even when the import never edited it.
                if externalBefore.scenePostProcessingMode == nil, projectedTarget.scenePostProcessingMode == nil,
                   externalBefore.sceneHDRDisplayEnabled == projectedTarget.sceneHDRDisplayEnabled {
                    projectedTarget.sceneHDRDisplayEnabled = nil
                }
                try validateExternalPreferences(before: externalBefore, target: projectedTarget)
                try manager.applyPersonalSettingsPreferences(expected: before, target: target)
                applyExternalPreferences(projectedTarget)
                recovery.stage = .preferences; try writeRecovery(recovery)
            }
            try requireGeneration(epoch, resetEpoch: recovery.plan.resetEpoch)
            if recovery.stage.rawValue < Stage.viewSort.rawValue {
                if let patch = recovery.videoSortPatch { try applyVideoSort(patch, recovery.plan.resetEpoch) }
                recovery.stage = .viewSort; try writeRecovery(recovery)
            }
            try requireGeneration(epoch, resetEpoch: recovery.plan.resetEpoch)
            try FileManager.default.removeItem(at: recoveryURL)
            recoveryMessage = nil
            NotificationCenter.default.post(name: .wallpaperManagerDidImportPersonalSettings, object: manager)
            return recovery.plan.summary
        } catch {
            recoveryMessage = PersonalSettingsError.recoveryRequired(String(describing: recovery.stage)).localizedDescription
                + "\n" + error.localizedDescription
            throw error
        }
    }

    private func currentPreferences() -> PersonalSettingsPreferences {
        var value = PersonalSettingsPreferences(from: manager.settings)
        value.sceneMediaInfoEnabled = SceneMediaSourcePreference.isEnabled
        let quality = PlaybackQualityPreference.current
        value.scenePostProcessingMode = quality.scene.postProcessing.rawValue
        value.sceneShadowQuality = quality.scene.shadows.rawValue
        value.scenePointVolumeQuality = quality.scene.volumeLighting.rawValue
        value.sceneReflectionQuality = quality.scene.reflections.rawValue
        value.sceneTextureQuality = quality.scene.textures.rawValue
        value.sceneAntiAliasingMode = quality.scene.antiAliasing.rawValue
        value.sceneHDRDisplayEnabled = quality.scene.postProcessing.requestsDisplayHDR
        value.animationFramesPerSecond = quality.animationFrameRate.rawValue
        value.playbackPerformanceProfile = AnimationFrameRate.legacyValue(quality.animationFrameRate.rawValue)
        value.webFrameRateMode = quality.webFrameRateMode.rawValue
        return value
    }

    private func validateExternalPreferences(before: PersonalSettingsPreferences, target: PersonalSettingsPreferences) throws {
        // A stopped import may have applied only some independent preferences.
        // Each original owner accepts its own before/target value; later edits fail.
        func admits<T: Equatable>(_ current: T, _ old: T?, _ next: T?) -> Bool {
            next == nil || current == old || current == next
        }
        let quality = PlaybackQualityPreference.current
        guard admits(quality.scene.postProcessing, before.compatibleScenePostProcessing, target.compatibleScenePostProcessing),
              admits(quality.scene.shadows, before.compatibleSceneShadows, target.compatibleSceneShadows),
              admits(quality.scene.volumeLighting, before.compatibleSceneVolumeLighting, target.compatibleSceneVolumeLighting),
              admits(quality.scene.reflections, before.compatibleSceneReflections, target.compatibleSceneReflections),
              admits(quality.scene.textures, before.compatibleSceneTextures, target.compatibleSceneTextures),
              admits(quality.scene.antiAliasing, before.compatibleSceneAntiAliasing, target.compatibleSceneAntiAliasing),
              admits(SceneMediaSourcePreference.isEnabled, before.sceneMediaInfoEnabled, target.sceneMediaInfoEnabled),
              admits(quality.animationFrameRate, before.compatibleAnimationFrameRate, target.compatibleAnimationFrameRate),
              admits(quality.webFrameRateMode.rawValue, before.webFrameRateMode, target.webFrameRateMode) else {
            throw PersonalSettingsError.preferencesChanged
        }
    }

    private func applyExternalPreferences(_ preferences: PersonalSettingsPreferences) {
        if let enabled = preferences.sceneMediaInfoEnabled, enabled != SceneMediaSourcePreference.isEnabled {
            SceneMediaSourcePreference.setEnabled(enabled)
        }
        let current = PlaybackQualityPreference.current
        let next = PlaybackQualityPreference(
            animationFrameRate: preferences.compatibleAnimationFrameRate ?? current.animationFrameRate,
            webFrameRateMode: preferences.webFrameRateMode.flatMap(WebFrameRateMode.init(rawValue:)) ?? current.webFrameRateMode,
            scene: .init(
                postProcessing: preferences.compatibleScenePostProcessing ?? current.scene.postProcessing,
                shadows: preferences.compatibleSceneShadows ?? current.scene.shadows,
                volumeLighting: preferences.compatibleSceneVolumeLighting ?? current.scene.volumeLighting,
                reflections: preferences.compatibleSceneReflections ?? current.scene.reflections,
                textures: preferences.compatibleSceneTextures ?? current.scene.textures,
                antiAliasing: preferences.compatibleSceneAntiAliasing ?? current.scene.antiAliasing
            ),
            keepsLegacySceneDecodeLimit: current.keepsLegacySceneDecodeLimit
        )
        if current != next {
            if current.scene.preparationQuality != next.scene.preparationQuality {
                manager.discardDeferredSceneQualityEdit()
            }
            PlaybackCommandMultiplexer.shared.applyQualityPreference(next)
        }
    }

    private func requireGeneration(_ value: UInt64, resetEpoch: UUID) throws {
        guard generation == value, !collections.isResetting, collections.snapshot.resetEpoch == resetEpoch else {
            throw UserCollectionsError.staleResetEpoch
        }
    }

    private func validateSources(_ plan: LibraryPersonalSettingsPlan) throws {
        guard !plan.sourcePatches.isEmpty else { return }
        let sources = manager.personalSettingsSources + images.personalSettingsSources
        let current = Dictionary(sources.map { ($0.reference, $0) }, uniquingKeysWith: { first, _ in first })
        for patch in plan.sourcePatches {
            guard current[patch.target.reference] == patch.before || current[patch.target.reference] == patch.target else {
                throw PersonalSettingsError.sourceChanged
            }
        }
    }

    private func readRecovery() throws -> Recovery? {
        let data: Data
        do { data = try Data(contentsOf: recoveryURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let record = try JSONDecoder().decode(Recovery.self, from: data)
        guard (3...5).contains(record.schemaVersion) else {
            throw PersonalSettingsError.invalidPayload(String(localized: "Import Restored Version"))
        }
        return record
    }

    private func writeRecovery(_ record: Recovery) throws {
        try FileManager.default.createDirectory(at: recoveryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: recoveryURL, options: .atomic)
        let handle = try FileHandle(forWritingTo: recoveryURL)
        defer { try? handle.close() }
        try handle.synchronize()
    }
}

private extension PersonalSettingsPreferences {
    var compatibleScenePostProcessing: ScenePostProcessingMode? {
        if let scenePostProcessingMode { return ScenePostProcessingMode(rawValue: scenePostProcessingMode) }
        return sceneHDRDisplayEnabled.map { $0 ? .ultraDisplayHDR : .ultra }
    }

    var compatibleSceneShadows: SceneShadowQuality? {
        sceneShadowQuality.flatMap(SceneShadowQuality.init(rawValue:))
    }

    var compatibleSceneVolumeLighting: SceneVolumeLightingQuality? {
        scenePointVolumeQuality.flatMap(SceneVolumeLightingQuality.init(rawValue:))
    }

    var compatibleSceneReflections: SceneReflectionQuality? {
        sceneReflectionQuality.flatMap(SceneReflectionQuality.init(rawValue:))
    }

    var compatibleSceneTextures: SceneTextureQuality? {
        sceneTextureQuality.flatMap(SceneTextureQuality.init(rawValue:))
    }

    var compatibleSceneAntiAliasing: SceneAntiAliasingMode? {
        sceneAntiAliasingMode.flatMap(SceneAntiAliasingMode.init(rawValue:))
    }

    var compatibleAnimationFrameRate: AnimationFrameRate? {
        (animationFramesPerSecond ?? AnimationFrameRate.legacyValue(playbackPerformanceProfile))
            .flatMap(AnimationFrameRate.init(rawValue:))
    }
}
