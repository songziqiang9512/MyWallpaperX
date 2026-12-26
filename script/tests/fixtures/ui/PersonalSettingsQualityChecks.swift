import Foundation

@MainActor extension PersonalSettingsImportHarness {
    static func checkQualityRoundTrip(root: URL, manager: WallpaperManager, coordinator: PersonalSettingsImportCoordinator,
                                      sourceProfile: URL, preferences: PersonalSettingsPreferences, date: Date,
                                      checks: inout [String: Bool]) async throws -> PersonalSettingsImportSummary {
        let prefs = preferences, originalDate = date, profile = sourceProfile
        let modeBefore = PlaybackQualityPreference.current.scene.postProcessing
        let importedShadows: SceneShadowQuality = .high
        let importedPointVolume: SceneVolumeLightingQuality = .ultra
        let importedReflections: SceneReflectionQuality = .disabled
        let importedMode: ScenePostProcessingMode = modeBefore.requestsDisplayHDR ? .ultra : .ultraDisplayHDR
        let mediaBefore = SceneMediaSourcePreference.isEnabled
        let frameRateBefore = PlaybackQualityPreference.current.animationFrameRate
        let keepsLegacyCache = PlaybackQualityPreference.current.keepsLegacySceneDecodeLimit
        let customFPS = AnimationFrameRate(rawValue: 25)!
        let sceneQuality = QualityCommandProbe(.scene), webQuality = QualityCommandProbe(.web)
        PlaybackCommandMultiplexer.shared.register(sceneQuality)
        PlaybackCommandMultiplexer.shared.register(webQuality)
        var completePreferences = prefs
        completePreferences.sceneHDRDisplayEnabled = importedMode.requestsDisplayHDR
        completePreferences.sceneShadowQuality = importedShadows.rawValue
        completePreferences.scenePointVolumeQuality = importedPointVolume.rawValue
        completePreferences.sceneReflectionQuality = importedReflections.rawValue
        let importedTextureQuality = SceneTextureQuality.automatic
        completePreferences.sceneTextureQuality = importedTextureQuality.rawValue
        let importedAntiAliasing = SceneAntiAliasingMode.msaa4
        completePreferences.sceneAntiAliasingMode = importedAntiAliasing.rawValue
        completePreferences.sceneMediaInfoEnabled = !mediaBefore
        completePreferences.playbackPerformanceProfile = frameRateBefore == .standard ? 30 : 60
        completePreferences.webFrameRateMode = WebFrameRateMode.followAnimationFrameRate.rawValue
        let completeProfile = root.appendingPathComponent("all-portable-preferences.json")
        let discardsBefore = manager.deferredQualityDiscards
        try write(.init(exportedAt: originalDate, preferences: completePreferences, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["ExternalPortablePreferencesApplyThroughTheirOriginalOwnersWithoutPlayback"] = PlaybackQualityPreference.current.scene.postProcessing == importedMode
            && PlaybackQualityPreference.current.scene.shadows == importedShadows
            && PlaybackQualityPreference.current.scene.volumeLighting == importedPointVolume
            && PlaybackQualityPreference.current.scene.reflections == importedReflections
            && PlaybackQualityPreference.current.scene.textures == importedTextureQuality
            && PlaybackQualityPreference.current.scene.antiAliasing == importedAntiAliasing
            && SceneMediaSourcePreference.isEnabled == !mediaBefore
            && PlaybackQualityPreference.current.animationFrameRate.rawValue == completePreferences.playbackPerformanceProfile
            && Array(sceneQuality.commands.suffix(2)) == [.setAnimationFrameRate(PlaybackQualityPreference.current.animationFrameRate), .setSceneRenderQuality(.init(postProcessing: importedMode, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing))]
            && webQuality.commands.last == .setWebFrameRateSuggestion(PlaybackQualityPreference.current.animationFrameRate.rawValue)
            && manager.recentWrites == 0 && manager.deferredQualityDiscards == discardsBefore + 1
        let portableBackup = root.appendingPathComponent("all-portable-backup.json")
        _ = try await coordinator.exportPersonalSettings(to: portableBackup)
        let portableExport = try LibraryPersonalSettings.decode(Data(contentsOf: portableBackup)).preferences
        checks["ExternalPortablePreferencesAreIncludedInTheOriginalProfileExport"] = portableExport.sceneHDRDisplayEnabled == importedMode.requestsDisplayHDR
            && portableExport.scenePostProcessingMode == importedMode.rawValue && portableExport.sceneShadowQuality == importedShadows.rawValue
            && portableExport.scenePointVolumeQuality == importedPointVolume.rawValue
            && portableExport.sceneReflectionQuality == importedReflections.rawValue
            && portableExport.sceneTextureQuality == importedTextureQuality.rawValue
            && portableExport.sceneAntiAliasingMode == importedAntiAliasing.rawValue
            && portableExport.sceneMediaInfoEnabled == !mediaBefore && portableExport.playbackPerformanceProfile == PlaybackQualityPreference.current.animationFrameRate.rawValue
            && portableExport.animationFramesPerSecond == PlaybackQualityPreference.current.animationFrameRate.rawValue
            && portableExport.webFrameRateMode == WebFrameRateMode.followAnimationFrameRate.rawValue
        var precedence = prefs
        precedence.animationFramesPerSecond = customFPS.rawValue
        precedence.playbackPerformanceProfile = completePreferences.playbackPerformanceProfile
        precedence.scenePostProcessingMode = modeBefore.rawValue
        precedence.sceneHDRDisplayEnabled = importedMode.requestsDisplayHDR
        try write(.init(exportedAt: originalDate, preferences: precedence, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] = PlaybackQualityPreference.current
            == .init(animationFrameRate: customFPS, webFrameRateMode: .followAnimationFrameRate, scene: .init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing), keepsLegacySceneDecodeLimit: keepsLegacyCache)
            && Array(sceneQuality.commands.suffix(2)) == [.setAnimationFrameRate(customFPS), .setSceneRenderQuality(.init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing))]
            && webQuality.commands.last == .setWebFrameRateSuggestion(customFPS.rawValue)
        checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] =
            checks["NewFrameRateWinsLegacyAndAnOmittedWebModeIsPreserved"] == true
                && manager.deferredQualityDiscards == discardsBefore + 1
        let sceneCount = sceneQuality.commands.count, webCount = webQuality.commands.count
        precedence.animationFramesPerSecond = 9
        precedence.webFrameRateMode = "futureMode"
        precedence.scenePostProcessingMode = "futureDisplayMode"
        precedence.sceneShadowQuality = "futureShadowMode"
        precedence.scenePointVolumeQuality = "futureVolumeMode"
        precedence.sceneReflectionQuality = "futureReflectionsMode"
        precedence.sceneTextureQuality = "futureTextureMode"
        precedence.sceneAntiAliasingMode = "futureAntialiasing"
        try write(.init(exportedAt: originalDate, preferences: precedence, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["UnsupportedExplicitFrameRateDoesNotFallBackToLegacy"] = PlaybackQualityPreference.current
            == .init(animationFrameRate: customFPS, webFrameRateMode: .followAnimationFrameRate, scene: .init(postProcessing: modeBefore, shadows: importedShadows, volumeLighting: importedPointVolume, reflections: importedReflections, textures: importedTextureQuality, antiAliasing: importedAntiAliasing), keepsLegacySceneDecodeLimit: keepsLegacyCache)
            && sceneQuality.commands.count == sceneCount && webQuality.commands.count == webCount
        let result = try await coordinator.importPersonalSettings(from: profile)
        checks["CurrentPartialProfilesLeaveUnselectedExternalPreferencesWithTheirOwners"] = PlaybackQualityPreference.current.scene.postProcessing == modeBefore
            && PlaybackQualityPreference.current.scene.shadows == importedShadows
            && PlaybackQualityPreference.current.scene.volumeLighting == importedPointVolume
            && PlaybackQualityPreference.current.scene.reflections == importedReflections
            && PlaybackQualityPreference.current.scene.textures == importedTextureQuality
            && PlaybackQualityPreference.current.scene.antiAliasing == importedAntiAliasing
            && SceneMediaSourcePreference.isEnabled == !mediaBefore && PlaybackQualityPreference.current.animationFrameRate == customFPS
            && PlaybackQualityPreference.current.webFrameRateMode == .followAnimationFrameRate
        var legacyVolumePreferences = PersonalSettingsPreferences(from: manager.settings)
        legacyVolumePreferences.scenePointVolumeQuality = "enabled"
        var expectedLegacyVolume = PlaybackQualityPreference.current
        expectedLegacyVolume.scene.volumeLighting = .enabled
        let sceneCountBeforeLegacyVolume = sceneQuality.commands.count
        let webCountBeforeLegacyVolume = webQuality.commands.count
        try write(.init(exportedAt: originalDate, preferences: legacyVolumePreferences, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["LegacyPortableVolumeValueSelectsHighThroughItsOriginalOwner"] = PlaybackQualityPreference.current == expectedLegacyVolume
            && sceneQuality.commands.count == sceneCountBeforeLegacyVolume + 1
            && sceneQuality.commands.last == .setSceneRenderQuality(expectedLegacyVolume.scene)
            && webQuality.commands.count == webCountBeforeLegacyVolume
        let sceneCountBeforeFixedWeb = sceneQuality.commands.count
        let webCountBeforeFixedWeb = webQuality.commands.count
        var fixedWeb = PersonalSettingsPreferences(from: manager.settings)
        fixedWeb.webFrameRateMode = "fixed:+017"
        try write(.init(exportedAt: originalDate, preferences: fixedWeb, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        _ = try await coordinator.exportPersonalSettings(to: portableBackup)
        let fixedWebExport = try LibraryPersonalSettings.decode(Data(contentsOf: portableBackup)).preferences
        checks["FixedWebFPSRoundTripsThroughTheOriginalPortableOwner"] = fixedWebExport.webFrameRateMode == "fixed:17"
            && PlaybackQualityPreference.current.webFrameRateSuggestion == 17
            && PlaybackQualityPreference.current.animationFrameRate == customFPS
            && sceneQuality.commands.count == sceneCountBeforeFixedWeb
            && Array(webQuality.commands.dropFirst(webCountBeforeFixedWeb)) == [.setWebFrameRateSuggestion(17)]
        fixedWeb.webFrameRateMode = "fixed:121"
        try write(.init(exportedAt: originalDate, preferences: fixedWeb, sources: [], collections: .init()), to: completeProfile)
        _ = try await coordinator.importPersonalSettings(from: completeProfile)
        checks["AnOutOfRangeImportedWebFPSKeepsTheCurrentValue"] = PlaybackQualityPreference.current.webFrameRateSuggestion == 17
            && webQuality.commands.count == webCountBeforeFixedWeb + 1
        return result
    }

    static func checkQualityRecovery(root: URL, manager: WallpaperManager, controller: UserCollectionsController,
                                     store: UserCollectionsStore, date: Date,
                                     makeCoordinator: (URL) -> PersonalSettingsImportCoordinator,
                                     checks: inout [String: Bool]) async throws {
        let originalDate = date
        let sceneQuality = QualityCommandProbe(.scene), webQuality = QualityCommandProbe(.web)
        let mux = PlaybackCommandMultiplexer.shared
        mux.register(sceneQuality); mux.register(webQuality)
        let baseQuality = PlaybackQualityPreference(animationFrameRate: AnimationFrameRate(rawValue: 25)!,
            webFrameRateMode: WebFrameRateMode(rawValue: "fixed:17")!, scene: .init(textures: .automatic))
        baseQuality.write(to: .standard)
        do {
            // Retain a true preferences-stage journal after real relationship
            // persistence. Check raw before/target admission and produce a
            // command only for the actually pending field on recovery.
            let journalURL = root.appendingPathComponent("quality-resume.json")
            let inputURL = root.appendingPathComponent("quality-resume-input.json")
            let originalQuality = PlaybackQualityPreference.current
            var raw = PersonalSettingsPreferences(from: manager.settings)
            raw.volume = manager.settings.volume == 25 ? 26 : 25
            raw.sceneTextureQuality = SceneTextureQuality.performance.rawValue
            raw.webFrameRateMode = "fixed:+021"
            let resetEpoch = controller.snapshot.resetEpoch
            let durableBefore = try await store.snapshot()
            let counts = (sceneQuality.commands.count, webQuality.commands.count, manager.deferredQualityDiscards)
            try write(.init(exportedAt: originalDate, preferences: raw, sources: [], collections: .init()), to: inputURL)
            manager.defaults.failSynchronization = true
            let first = makeCoordinator(journalURL)
            do { _ = try await first.importPersonalSettings(from: inputURL); checks["QualityJournalKeepsFailedOrdinaryPreferenceCommit"] = false }
            catch {
                checks["QualityJournalKeepsFailedOrdinaryPreferenceCommit"] = !first.allowsEditing
                    && PlaybackQualityPreference.current == originalQuality
                    && (sceneQuality.commands.count, webQuality.commands.count, manager.deferredQualityDiscards) == counts
            }
            manager.defaults.failSynchronization = false
            let intact = try Data(contentsOf: journalURL)
            let json = try JSONSerialization.jsonObject(with: intact) as! [String: Any]
            let plan = json["plan"] as! [String: Any]
            let before = plan["beforePreferences"] as! [String: Any], target = plan["targetPreferences"] as! [String: Any]
            checks["QualityJournalWritesExactlyOneCanonicalOverlayAndOriginalBases"] =
                json["schemaVersion"] as? Int == 5 && json["stage"] as? Int == 3
                && before["webFrameRateMode"] as? String == originalQuality.webFrameRateMode.rawValue
                && before["sceneTextureQuality"] as? String == originalQuality.scene.textures.rawValue
                && target["webFrameRateMode"] as? String == "fixed:21"
                && target["sceneTextureQuality"] as? String == "performance"
                && target["animationFramesPerSecond"] as? Int == originalQuality.animationFrameRate.rawValue
                && target["playbackPerformanceProfile"] == nil
            let old = PlaybackQualityPreference.current
            var later = old
            later.scene.textures = .full // Before was automatic, target is performance.
            later.write(to: .standard)
            let owner = makeCoordinator(journalURL)
            do { _ = try await owner.resumeIfNeeded(); checks["LaterIndependentQualityEditKeepsTrueJournalBytes"] = false }
            catch PersonalSettingsError.preferencesChanged {
                checks["LaterIndependentQualityEditKeepsTrueJournalBytes"] = try Data(contentsOf: journalURL) == intact
                    && PlaybackQualityPreference.current == later && !owner.allowsEditing
                    && (sceneQuality.commands.count, webQuality.commands.count, manager.deferredQualityDiscards) == counts
            }
            // Accept the adopted target of one original field against the
            // before-choice of another. Only the unfinished Scene emits.
            later = old; later.webFrameRateMode = WebFrameRateMode(rawValue: "fixed:21")!
            later.write(to: .standard)
            _ = try await owner.resumeIfNeeded()
            var expected = later; expected.scene.textures = .performance
            let durableAfter = try await store.snapshot()
            checks["MixedBeforeAndTargetReplayDrainsWithoutRetakingCompletedWeb"] =
                owner.allowsEditing && !FileManager.default.fileExists(atPath: journalURL.path)
                && PlaybackQualityPreference.current == expected && manager.settings.volume == raw.volume
                && sceneQuality.commands.count == counts.0 + 1 && sceneQuality.commands.last == .setSceneRenderQuality(expected.scene)
                && webQuality.commands.count == counts.1 && manager.deferredQualityDiscards == counts.2 + 1
                && durableAfter.resetEpoch == resetEpoch && durableBefore.organizationState == durableAfter.organizationState
            originalQuality.write(to: .standard)
        }
    }
}
