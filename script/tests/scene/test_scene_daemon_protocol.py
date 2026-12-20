"""M5.2 Scene daemon protocol and lifecycle boundary gates."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_wallpaper_async_launch import function_body


ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
PROTOCOL = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonProtocol.swift"
RUNTIME = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonRuntime.swift"
PRESENTATION = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneFramePresentation.swift"
SHUTDOWN = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+Shutdown.swift"
HOST = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
LAUNCH = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift"
VIEW = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalView.swift"
RENDERER = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer.swift"
APPLICATION = ROOT / "MyWallpaperX/App/MyWallpaperXApplication.swift"
PROPERTY = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift"
PROFILE = ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift"
COMMAND = ROOT / "MyWallpaperX/Core/PlaybackControl/WallpaperEngineCommand.swift"
SCREEN = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneScreenTopology.swift"
AUDIO = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Media/SceneAudioSpectrum.swift"


HARNESS = r'''
import CoreGraphics
import Foundation

@main enum Harness {
    static var physicalScreens: [SceneScreenTopology] = []
    // PRODUCTION_DEBUG_TOPOLOGY

    static func debugTopologyPreservesCadence() -> Bool {
        let physical = SceneScreenTopology(displayID: 7, frame: .zero, backingScaleFactor: 2, modeRefreshRate: 59.94)
        physicalScreens = [physical]
        let selected = debugInitialSurfaceTopology([])
        let pool = debugSurfacePool()
        physicalScreens = [.init(displayID: 7, frame: .zero, backingScaleFactor: 2, unknownModeRefreshLimit: 48)]
        let unknownPool = debugSurfacePool()
        return selected == [physical] && pool.count == 2
            && pool.last?.displayID == CGDirectDisplayID.max - 1 && pool.last?.modeRefreshRate == 59.94
            && SceneScreenTopology.cadenceLimit(for: pool) == 59.94
            && unknownPool.last?.unknownModeRefreshLimit == 48
            && SceneScreenTopology.cadenceLimit(for: unknownPool) == 48
    }

    static func main() throws {
        func decode(_ object: [String: Any]) -> Result<SceneDaemonCommand, SceneDaemonProtocolFailure> {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return SceneDaemonProtocol.decodeCommand(data)
        }
        let canvasFitValid = [true, false].allSatisfy { fits in
            if case let .success(.setCanvasFit(decoded)) = decode([
                "v": 2, "cmd": "setCanvasFit", "fits": fits
            ]) { return decoded == fits }
            return false
        }
        let canvasFitNumericRejected: Bool
        if case .failure(.invalidPayload("setCanvasFit")) = decode([
            "v": 2, "cmd": "setCanvasFit", "fits": 1
        ]) { canvasFitNumericRejected = true } else { canvasFitNumericRejected = false }
        let resetID = UUID()
        let resetPayload: [String: Any] = [
            "v": 2, "cmd": "resetScriptStorage", "recordID": "work-作品", "operationID": resetID.uuidString
        ]
        let storageResetPreservesRecordAndOperation =
            decode(resetPayload) == .success(.resetScriptStorage(recordID: "work-作品", operationID: resetID))
        let badResetFields: [(String, Any?)] = [
            ("recordID", nil), ("recordID", ""), ("recordID", 123),
            ("operationID", nil), ("operationID", "bad UUID"), ("operationID", 123)
        ]
        let malformedStorageResetRejected = badResetFields.allSatisfy { key, value in
            var payload = resetPayload
            payload[key] = value
            return decode(payload) == .failure(.invalidPayload("resetScriptStorage"))
        }
        let load = decode([
            "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene",
            "profile": 30, "recordID": "fixture",
            "propertyOverrides": ["enabled": true, "rate": 1.5, "label": "ok"],
            "userPropertyTextures": [
                "cover": ["path": "/private/tmp/cover.png", "bookmark": "AQID"]
            ]
        ])
        let loadValid: Bool
        if case let .success(.loadScene(root, values, textures, _, profile, recordID, requiredKeys, requestID, source, quality, presentation)) = load {
            loadValid = root.path == "/private/tmp/scene"
                && profile.rawValue == 30 && recordID == "fixture" && requiredKeys.isEmpty && requestID == nil && source == nil
                && quality == .init()
                && values["enabled"] == .bool(true)
                && values["rate"] == .number(1.5)
                && values["label"] == .string("ok")
                && textures["cover"]?.url.path == "/private/tmp/cover.png"
                && textures["cover"]?.bookmarkData == Data([1, 2, 3])
                && presentation == ScenePlaybackPresentation()
        } else { loadValid = false }
        let hdrLoadPayload: [String: Any] = [
            "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene", "profile": 60,
            "scenePostProcessing": "displayHDR"
        ]
        let hdrLoadValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, _)) = decode(hdrLoadPayload) {
            hdrLoadValid = quality == .init(postProcessing: .ultraDisplayHDR, shadows: .adaptive)
                && quality.volumeLighting == .enabled && quality.reflections == .enabled
        } else { hdrLoadValid = false }
        let requestedQuality = SceneRenderQuality(postProcessing: .ultraDisplayHDR,
            shadows: .medium, volumeLighting: .disabled, reflections: .disabled, textures: .performance)
        var qualityChangePayload: [String: Any] = ["v": 2, "cmd": "setSceneRenderQuality"]
        SceneDaemonProtocol.writeRenderQuality(requestedQuality, to: &qualityChangePayload)
        let qualityChangeValid = decode(qualityChangePayload) == .success(.setSceneRenderQuality(requestedQuality))
            && [SceneShadowQuality.low, .high].allSatisfy { tier in
                var quality = requestedQuality
                quality.shadows = tier
                var payload = qualityChangePayload
                SceneDaemonProtocol.writeRenderQuality(quality, to: &payload)
                return decode(payload) == .success(.setSceneRenderQuality(quality))
            }
        var shadowLoadPayload = hdrLoadPayload
        shadowLoadPayload.removeValue(forKey: "scenePostProcessing")
        shadowLoadPayload["shadowQuality"] = "disabled"
        let shadowLoadValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, _)) = decode(shadowLoadPayload) {
            shadowLoadValid = quality == .init(postProcessing: .ultra, shadows: .disabled)
        } else { shadowLoadValid = false }
        let volumeTiers: [(String, SceneVolumeLightingQuality)] = [
            ("disabled", .disabled), ("enabled", .enabled), ("ultra", .ultra)
        ]
        let pointVolumeTiersValid = volumeTiers.allSatisfy { rawValue, tier in
            var loadPayload = hdrLoadPayload
            loadPayload["pointVolumeQuality"] = rawValue
            guard case let .success(.loadScene(_, _, _, _, _, _, _, _, _, loaded, _)) = decode(loadPayload),
                  loaded == .init(postProcessing: .ultraDisplayHDR, volumeLighting: tier) else { return false }
            var quality = requestedQuality
            quality.volumeLighting = tier
            var updatePayload = qualityChangePayload
            SceneDaemonProtocol.writeRenderQuality(quality, to: &updatePayload)
            return updatePayload["pointVolumeQuality"] as? String == rawValue
                && decode(updatePayload) == .success(.setSceneRenderQuality(quality))
        }
        var reflectionLoadPayload = hdrLoadPayload
        reflectionLoadPayload["reflectionQuality"] = "disabled"
        let reflectionLoadValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, _)) = decode(reflectionLoadPayload) {
            reflectionLoadValid = quality == .init(postProcessing: .ultraDisplayHDR, reflections: .disabled)
        } else { reflectionLoadValid = false }
        var legacyQualityChange = qualityChangePayload
        legacyQualityChange.removeValue(forKey: "textureQuality")
        var legacyExpected = requestedQuality
        legacyExpected.textures = .full
        let legacyTextureDefaults = decode(legacyQualityChange) == .success(.setSceneRenderQuality(legacyExpected))
        var textureLoadPayload = hdrLoadPayload
        textureLoadPayload["textureQuality"] = "auto"
        let textureLoadValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, _)) = decode(textureLoadPayload) {
            textureLoadValid = quality == .init(postProcessing: .ultraDisplayHDR, textures: .automatic)
        } else { textureLoadValid = false }
        var antiAliasLoad = hdrLoadPayload
        antiAliasLoad["antiAliasingMode"] = "msaa4"
        let antiAliasLoadValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, _)) = decode(antiAliasLoad) {
            antiAliasLoadValid = quality == .init(postProcessing: .ultraDisplayHDR, antiAliasing: .msaa4)
        } else { antiAliasLoadValid = false }
        var antiAliasQuality = requestedQuality
        antiAliasQuality.antiAliasing = .msaa4
        var antiAliasUpdate = qualityChangePayload
        SceneDaemonProtocol.writeRenderQuality(antiAliasQuality, to: &antiAliasUpdate)
        let antiAliasUpdateValid = antiAliasUpdate["antiAliasingMode"] as? String == "msaa4"
            && decode(antiAliasUpdate) == .success(.setSceneRenderQuality(antiAliasQuality))
        let invalidQualityValues: [Any] = [true, "unknown", NSNull()]
        let qualityKeys = ["scenePostProcessing", "shadowQuality", "pointVolumeQuality", "reflectionQuality"]
        let allQualityKeys = qualityKeys + ["textureQuality", "antiAliasingMode"]
        let malformedQualityRejected = legacyTextureDefaults && textureLoadValid
            && antiAliasLoadValid && antiAliasUpdateValid
            && [hdrLoadPayload, qualityChangePayload].allSatisfy { payload in
            allQualityKeys.allSatisfy { key in
                invalidQualityValues.allSatisfy { value in
                    var invalid = payload
                    invalid[key] = value
                    return decode(invalid) == .failure(.invalidPayload(payload["cmd"] as! String))
                }
            }
        }
        let incompleteQualityUpdateRejected = qualityKeys.allSatisfy { key in
            var invalid = qualityChangePayload
            invalid.removeValue(forKey: key)
            return decode(invalid) == .failure(.invalidPayload("setSceneRenderQuality"))
        }
        var preparedPayload: [String: Any] = ["event": "candidatePrepared", "requestID": UUID().uuidString]
        var preparedReflection = antiAliasQuality
        preparedReflection.reflections = .enabled
        let capable = SceneRenderPreparation(quality: preparedReflection, inPlaceReflectionSupport: .prepared)
        SceneDaemonProtocol.writeRenderPreparation(capable, to: &preparedPayload)
        let warm = SceneRenderPreparation(quality: .init(postProcessing: .enabled, antiAliasing: .msaa4),
            inPlaceReflectionSupport: .none, inPlacePostProcessingSupport: .standardBloom)
        var warmPayload = preparedPayload
        SceneDaemonProtocol.writeRenderPreparation(warm, to: &warmPayload)
        let ordinaryOff = SceneRenderQuality(postProcessing: .disabled, antiAliasing: .msaa4)
        let encodedPreparation = try JSONSerialization.data(withJSONObject: ["reflection": preparedPayload, "bloom": warmPayload])
        let wirePreparation = try JSONSerialization.jsonObject(with: encodedPreparation) as! [String: [String: Any]]
        let preparedQualityRoundTrips = SceneDaemonProtocol.renderPreparation(wirePreparation["reflection"]!) == capable
            && capable.quality == preparedReflection.preparationQuality && capable.satisfies(antiAliasQuality)
            && SceneDaemonProtocol.renderPreparation(wirePreparation["bloom"]!) == warm && warm.satisfies(ordinaryOff)
        var differentColdQuality = antiAliasQuality
        differentColdQuality.textures = .full
        let coldDifferencesStillRequirePreparation = !capable.satisfies(differentColdQuality)
            && !warm.satisfies(.init(postProcessing: .disabled, antiAliasing: .msaa2))
        let deniedCapabilities: [Any?] = [nil, false, NSNumber(value: 1), "true", NSNull()]
        let unqualifiedPreparationRemainsCold = deniedCapabilities.allSatisfy { value in
            var unsupported = preparedPayload
            unsupported["inPlaceReflectionSupport"] = value
            var unsupportedBloom = warmPayload
            unsupportedBloom["inPlacePostProcessingSupport"] = value
            guard let decoded = SceneDaemonProtocol.renderPreparation(unsupported),
                  let bloom = SceneDaemonProtocol.renderPreparation(unsupportedBloom) else { return false }
            return decoded.inPlaceReflectionSupport == .none && decoded.satisfies(preparedReflection)
                && !decoded.satisfies(antiAliasQuality)
                && bloom.inPlacePostProcessingSupport == .none && bloom.satisfies(warm.quality) && !bloom.satisfies(ordinaryOff)
        }
        let allPreparedQualityFieldsRequired = allQualityKeys.allSatisfy { key in
            var incomplete = preparedPayload
            incomplete.removeValue(forKey: key)
            return SceneDaemonProtocol.renderPreparation(incomplete) == nil
        }
        let malformedPreparedQualityRejected = allQualityKeys.allSatisfy { key in
            invalidQualityValues.allSatisfy { value in
                var invalid = preparedPayload
                invalid[key] = value
                return SceneDaemonProtocol.renderPreparation(invalid) == nil
            }
        }
        let presentation = ScenePlaybackPresentation(alignment: .free, position: 0, zoom: 150, listensToAudio: false,
            horizontalPosition: 10, verticalPosition: 90, flippedHorizontally: true, allowsMouseParallax: false,
            volume: 25, rate: 200, freeBackdropRGB: 0x14_48_8C)
        let presentationID = UUID()
        let presentationFields = SceneDaemonProtocol.presentationObject(presentation)
        var presentationLoadPayload = hdrLoadPayload
        presentationLoadPayload["presentation"] = presentationFields
        SceneDaemonProtocol.writeRenderQuality(requestedQuality, to: &presentationLoadPayload)
        let presentationLoad: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, _, quality, loaded)) = decode(presentationLoadPayload) {
            presentationLoad = loaded == presentation && quality == requestedQuality
        } else { presentationLoad = false }
        func decodePresentation(_ fields: [String: Any], requestID: String = presentationID.uuidString) -> Result<SceneDaemonCommand, SceneDaemonProtocolFailure> {
            decode(["v": 2, "cmd": "setPresentation", "requestID": requestID, "presentation": fields])
        }
        let presentationUpdate: Bool
        if case let .success(.setPresentation(updated, requestID)) = decodePresentation(presentationFields) {
            presentationUpdate = updated == presentation && requestID == presentationID
                && !updated.fitsCanvas(systemFit: true)
                && ScenePlaybackPresentation(alignment: .fit).fitsCanvas(systemFit: false)
                && ScenePlaybackPresentation().fitsCanvas(systemFit: true)
        } else { presentationUpdate = false }
        let legacyFields: [String: Any] = ["alignment": "fit", "position": 80, "zoom": 125, "listensToAudio": false]
        let legacyPresentation: Bool
        if case let .success(.setPresentation(legacy, _)) = decodePresentation(legacyFields) {
            legacyPresentation = legacy == .init(alignment: .fit, position: 80, zoom: 125, listensToAudio: false)
        } else { legacyPresentation = false }
        let invalidPresentation: [String: Any] = ["alignment": "unknown", "position": 101, "zoom": 0,
            "listensToAudio": 0, "volume": -1, "rate": 201, "horizontalPosition": 120,
            "verticalPosition": -1, "flippedHorizontally": 1, "allowsMouseParallax": 1,
            "freeBackdropRGB": 0x100_00_00]
        let presentationRejectsInvalid = invalidPresentation.allSatisfy { key, value in
            var fields = presentationFields
            fields[key] = value
            if case .failure(.invalidPayload("scene-presentation")) = decodePresentation(fields) { return true }
            return false
        }
        let generation = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let storageIdentity = "v2:scene:123-" + generation
        let source = ScenePlaybackSource(rootURL: URL(fileURLWithPath: "/private/tmp/scene"),
            managed: .init(storageIdentity: storageIdentity, generation: generation))
        let sourceObject = try SceneDaemonProtocol.sourceObject(source)
        func loadSource(_ object: Any) -> Result<SceneDaemonCommand, SceneDaemonProtocolFailure> {
            decode(["v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene",
                "profile": 30, "source": object])
        }
        let managedSourcePreserved: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, _, decoded, _, _)) = loadSource(sourceObject) {
            managedSourcePreserved = decoded == source
        } else { managedSourcePreserved = false }
        let wireContainsOnlyCurrentLeaseIdentity = Set((sourceObject["managed"] as! [String: Any]).keys)
            == ["storageIdentity", "generation"]
        let oldHints: [Any] = [NSNull(), "malformed", ["relativePath": "../receipt.json"],
            ["schemaVersion": 999, "encodedByteCount": -1, "sha256": "bad"]] as [Any]
        let legacySourceHintsIgnored = oldHints.allSatisfy { receipt in
            var object = sourceObject
            var managed = object["managed"] as! [String: Any]
            managed["contentDigest"] = "not-a-playback-permit"
            managed["receipt"] = receipt; object["managed"] = managed
            if case let .success(.loadScene(_, _, _, _, _, _, _, _, decoded, _, _)) = loadSource(object) {
                return decoded == source
            }
            return false
        }
        let invalidManagedIdentitiesRejected = [["generation": "bad"],
            ["storageIdentity": "v2:scene:456-" + generation + "-extra"],
            ["storageIdentity": "v2:scene:0-" + generation]].allSatisfy { changes in
            var object = sourceObject
            var managed = object["managed"] as! [String: Any]
            managed.merge(changes, uniquingKeysWith: { _, value in value })
            object["managed"] = managed
            if case .failure(.invalidPayload("scene-source")) = loadSource(object) { return true }
            return false
        }
        let wrongSourceRootsRejected = ["file:///private/tmp/other", "https://example.org/scene"].allSatisfy { root in
            var object = sourceObject; object["rootURL"] = root
            if case .failure(.invalidPayload("scene-source")) = loadSource(object) { return true }
            return false
        }
        let malformedSourcesRejected = [NSNull(), "source", ["rootURL": 7]] as [Any]
        let sourceShapeRejected = malformedSourcesRejected.allSatisfy {
            if case .failure(.invalidPayload("scene-source")) = loadSource($0) { return true }
            return false
        }
        let shortcuts = ScenePlaybackShortcutConfiguration(revision: 9, references: [
            "open_file": .init(kind: .file, url: URL(fileURLWithPath: "/private/tmp/action.command"),
                bookmarkData: Data([3, 1, 4, 1, 5])),
            "open_page": .init(kind: .webURL, url: URL(string: "https://example.org/action?q=scene")!,
                bookmarkData: nil),
        ])
        let shortcutObject = SceneDaemonProtocol.shortcutObject(shortcuts)
        let shortcutRequestID = UUID()
        let shortcutLoadValid: Bool
        if case let .success(.loadScene(_, _, _, decoded, _, recordID, _, requestID, _, _, _)) = decode([
            "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene", "profile": 60,
            "recordID": "fixture", "requestID": shortcutRequestID.uuidString,
            "userShortcuts": shortcutObject,
        ]) {
            shortcutLoadValid = decoded == shortcuts && recordID == "fixture" && requestID == shortcutRequestID
        } else { shortcutLoadValid = false }
        let shortcutUpdate: [String: Any] = [
            "v": 2, "cmd": "setUserShortcuts", "configuration": shortcutObject,
            "recordID": "fixture", "requestID": shortcutRequestID.uuidString,
        ]
        let shortcutUpdateValid: Bool
        if case let .success(.setUserShortcuts(update, requestID)) = decode(shortcutUpdate) {
            shortcutUpdateValid = update.configuration == shortcuts && update.recordID == "fixture"
                && requestID == shortcutRequestID
        } else { shortcutUpdateValid = false }
        let invalidShortcuts = [
            ScenePlaybackShortcutConfiguration(revision: 9, references: [
                "open": .init(kind: .webURL, url: URL(string: "javascript:alert(1)")!, bookmarkData: nil),
            ]),
            ScenePlaybackShortcutConfiguration(revision: 9, references: [
                "open": .init(kind: .file, url: URL(fileURLWithPath: "/private/tmp/action.command"), bookmarkData: nil),
            ]),
        ]
        let invalidShortcutConfigurationRejected = invalidShortcuts.allSatisfy { configuration in
            var update = shortcutUpdate
            update["configuration"] = SceneDaemonProtocol.shortcutObject(configuration)
            guard case .failure(.invalidPayload("setUserShortcuts")) = decode(update) else { return false }
            if case .failure(.invalidPayload("loadScene")) = decode([
                "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene", "profile": 60,
                "userShortcuts": SceneDaemonProtocol.shortcutObject(configuration),
            ]) { return true }
            return false
        }
        var zeroShortcutRevision = shortcutUpdate
        zeroShortcutRevision["configuration"] = SceneDaemonProtocol.shortcutObject(.empty)
        let zeroShortcutRevisionRejected: Bool
        if case .failure(.invalidPayload("setUserShortcuts")) = decode(zeroShortcutRevision) {
            zeroShortcutRevisionRejected = true
        } else { zeroShortcutRevisionRejected = false }
        let invalidShortcutIdentityRejected = ["recordID", "requestID"].allSatisfy { key in
            var update = shortcutUpdate
            update[key] = key == "recordID" ? "" : "bad-uuid"
            if case .failure(.invalidPayload("setUserShortcuts")) = decode(update) { return true }
            return false
        }
        var legacyShortcutUpdate = shortcutUpdate
        legacyShortcutUpdate["v"] = 1
        let legacyShortcutVersionRejected: Bool
        if case .failure(.unsupportedVersion(1)) = decode(legacyShortcutUpdate) {
            legacyShortcutVersionRejected = true
        } else { legacyShortcutVersionRejected = false }
        let explicitID = UUID()
        let explicitRequestValid: Bool
        if case let .success(.loadScene(_, _, _, _, _, _, _, requestID, _, _, _)) = decode([
            "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene", "profile": 30,
            "requestID": explicitID.uuidString
        ]) { explicitRequestValid = requestID == explicitID } else { explicitRequestValid = false }
        let invalidRequestRejected = ["bad-uuid" as Any, 7, NSNull()].allSatisfy { value in
            if case .failure(.invalidPayload("loadScene")) = decode([
                "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene", "profile": 30,
                "requestID": value
            ]) { return true }
            return false
        }
        let propertyValid: Bool
        if case let .success(.setProperty(values, revision, recordID)) = decode([
            "v": 2, "cmd": "setProperty", "revision": 7,
            "recordID": "fixture", "values": ["rate": 2.0]
        ]) {
            propertyValid = revision == 7 && recordID == "fixture"
                && values["rate"] == .number(2)
        } else { propertyValid = false }
        let versionRejected = [1, 3].allSatisfy { version in
            if case .failure(.unsupportedVersion(version)) = decode(["v": version, "cmd": "pause"]) {
                return true
            }
            return false
        }
        let unsupportedRejected: Bool
        if case .failure(.unsupportedCommand("switchNext")) = decode([
            "v": 2, "cmd": "switchNext"
        ]) { unsupportedRejected = true } else { unsupportedRejected = false }
        let zeroRevisionRejected: Bool
        if case .failure(.invalidPayload("setProperty")) = decode([
            "v": 2, "cmd": "setProperty", "revision": 0,
            "recordID": "fixture", "values": ["rate": 2]
        ]) { zeroRevisionRejected = true } else { zeroRevisionRejected = false }
        let booleanVersionRejected: Bool
        if case .failure(.malformedEnvelope) = decode(["v": true, "cmd": "pause"]) {
            booleanVersionRejected = true
        } else { booleanVersionRejected = false }
        let numericMuteRejected: Bool
        if case .failure(.invalidPayload("setMuted")) = decode([
            "v": 2, "cmd": "setMuted", "muted": 1
        ]) { numericMuteRejected = true } else { numericMuteRejected = false }
        let spectrumToggleRetired: Bool
        if case .failure(.unsupportedCommand("setSpectrumEnabled")) = decode([
            "v": 2, "cmd": "setSpectrumEnabled", "enabled": true
        ]) { spectrumToggleRetired = true } else { spectrumToggleRetired = false }
        let numericSpectrumToggleRetired: Bool
        if case .failure(.unsupportedCommand("setSpectrumEnabled")) = decode([
            "v": 2, "cmd": "setSpectrumEnabled", "enabled": 1
        ]) { numericSpectrumToggleRetired = true } else {
            numericSpectrumToggleRetired = false
        }
        let captureFrameEmptyRejected: Bool
        if case .failure(.invalidPayload("captureFrame")) = decode([
            "v": 2, "cmd": "captureFrame", "requestID": ""
        ]) { captureFrameEmptyRejected = true } else {
            captureFrameEmptyRejected = false
        }
        let volumeValid: Bool
        if case let .success(.setVolume(volume)) = decode([
            "v": 2, "cmd": "setVolume", "volume": 0.375
        ]) {
            volumeValid = abs(Double(volume) - 0.375) < 0.0001
        } else { volumeValid = false }
        let volumeOutOfRangeRejected: Bool
        if case .failure(.invalidPayload("setVolume")) = decode([
            "v": 2, "cmd": "setVolume", "volume": 1.01
        ]) { volumeOutOfRangeRejected = true } else {
            volumeOutOfRangeRejected = false
        }
        let cancelValid: Bool
        if case .success(.cancelLaunch(recordID: "fixture")) = decode([
            "v": 2, "cmd": "cancelLaunch", "recordID": "fixture"
        ]) { cancelValid = true } else { cancelValid = false }
        let candidateID = UUID()
        let candidateControlsValid = ["commitCandidate", "finalizeCandidate", "cancelCandidate"].allSatisfy { command in
            switch decode(["v": 2, "cmd": command, "requestID": candidateID.uuidString]) {
            case let .success(.commitCandidate(requestID)): return command == "commitCandidate" && requestID == candidateID
            case let .success(.finalizeCandidate(requestID)): return command == "finalizeCandidate" && requestID == candidateID
            case let .success(.cancelCandidate(requestID, operationID)):
                return command == "cancelCandidate" && requestID == candidateID && operationID == nil
            default: return false
            }
        }
        let malformedCandidateControlsRejected = ["commitCandidate", "finalizeCandidate", "cancelCandidate"].allSatisfy { command in
            ["" as Any, "bad", 1, NSNull()].allSatisfy { value in
                if case .failure(.invalidPayload(command)) = decode(["v": 2, "cmd": command, "requestID": value]) { return true }
                return false
            }
        }
        let operationID = UUID()
        let cancelReceiptValid: Bool
        if case .success(.cancelCandidate(requestID: candidateID, operationID: operationID)) = decode([
            "v": 2, "cmd": "cancelCandidate", "requestID": candidateID.uuidString,
            "operationID": operationID.uuidString
        ]) { cancelReceiptValid = true } else { cancelReceiptValid = false }
        let outputActivityValid: Bool
        if case .success(.setOutputActive(requestID: candidateID, operationID: operationID, active: false)) = decode([
            "v": 2, "cmd": "setOutputActive", "requestID": candidateID.uuidString,
            "operationID": operationID.uuidString, "active": false
        ]) { outputActivityValid = true } else { outputActivityValid = false }
        let malformedOutputActivityRejected = ["" as Any, "bad", 1, NSNull()].allSatisfy { value in
            if case .failure(.invalidPayload("setOutputActive")) = decode([
                "v": 2, "cmd": "setOutputActive", "requestID": candidateID.uuidString,
                "operationID": value, "active": false
            ]) { return true }
            return false
        }
        let numericOutputActivityRejected: Bool
        if case .failure(.invalidPayload("setOutputActive")) = decode([
            "v": 2, "cmd": "setOutputActive", "requestID": candidateID.uuidString,
            "operationID": operationID.uuidString, "active": 1
        ]) { numericOutputActivityRejected = true } else { numericOutputActivityRejected = false }
        let retirementControlsValid = [false, true].allSatisfy { required in
            if case .success(.retireOutput(requestID: candidateID, operationID: operationID,
                requireRequestRetirement: required)) = decode([
                "v": 2, "cmd": "retireOutput", "requestID": candidateID.uuidString,
                "operationID": operationID.uuidString, "requireRequestRetirement": required
            ]) { return true }
            return false
        }
        let retirementDefaultPreserved: Bool
        if case .success(.retireOutput(requestID: candidateID, operationID: operationID,
            requireRequestRetirement: false)) = decode([
            "v": 2, "cmd": "retireOutput", "requestID": candidateID.uuidString,
            "operationID": operationID.uuidString
        ]) { retirementDefaultPreserved = true } else { retirementDefaultPreserved = false }
        let malformedRetirementRejected = [1 as Any, "true", NSNull()].allSatisfy { value in
            if case .failure(.invalidPayload("retireOutput")) = decode([
                "v": 2, "cmd": "retireOutput", "requestID": candidateID.uuidString,
                "operationID": operationID.uuidString, "requireRequestRetirement": value
            ]) { return true }
            return false
        }
        let displayValid: Bool
        if case let .success(.setDisplayConfiguration(screens)) = decode([
            "v": 2, "cmd": "setDisplayConfiguration", "screens": [[
                "id": 7, "frame": [
                    "x": -1920, "y": 0, "width": 1920, "height": 1080
                ], "scale": 2
            ]]
        ]) {
            displayValid = screens == [SceneScreenTopology(
                displayID: 7,
                frame: .init(x: -1920, y: 0, width: 1920, height: 1080),
                backingScaleFactor: 2
            )]
        } else { displayValid = false }
        func detectedDisplay(_ id: Int, mode: Any? = nil, fallback: Any? = nil) -> [String: Any] {
            var display: [String: Any] = [
                "id": id, "frame": ["x": 0, "y": 0, "width": 10, "height": 10], "scale": 1
            ]
            display["modeRefreshRate"] = mode
            display["unknownModeRefreshLimit"] = fallback
            return display
        }
        func decodedCadenceLimit(_ displays: [[String: Any]]) -> Double? {
            guard case let .success(.setDisplayConfiguration(screens)) = decode([
                "v": 2, "cmd": "setDisplayConfiguration", "screens": displays
            ]) else { return nil }
            return SceneScreenTopology.cadenceLimit(for: screens)
        }
        let displayCadenceValid = decodedCadenceLimit([detectedDisplay(1, mode: 59.94)]) == 59.94
            && decodedCadenceLimit([detectedDisplay(1, mode: 60, fallback: 48)]) == 60
            && decodedCadenceLimit([detectedDisplay(1, mode: 120), detectedDisplay(2, mode: 120)]) == 120
            && decodedCadenceLimit([detectedDisplay(1, mode: 120), detectedDisplay(2, mode: 90)]) == 60
            && decodedCadenceLimit([detectedDisplay(1, mode: 120), detectedDisplay(2, mode: 59.94)]) == 59.94
            && decodedCadenceLimit([detectedDisplay(1, mode: 120), detectedDisplay(2)]) == 60
            && decodedCadenceLimit([detectedDisplay(1, mode: 0, fallback: 48)]) == 48
            && decodedCadenceLimit([detectedDisplay(1, mode: true, fallback: 120)]) == 60
        let cadence = SceneDaemonProtocol.animationCadenceEvent([
            "requestID": candidateID.uuidString, "requestedFPS": 120, "effectiveFPS": 59.94
        ])
        let cadenceEventValid = cadence?.requestID == candidateID && cadence?.requestedFPS.rawValue == 120
            && cadence?.effectiveFPS == 59.94
            && SceneDaemonProtocol.animationCadenceEvent([
                "requestID": candidateID.uuidString, "requestedFPS": 60, "effectiveFPS": 60.1
            ]) == nil
            && SceneDaemonProtocol.animationCadenceEvent([
                "requestID": candidateID.uuidString, "requestedFPS": 120, "effectiveFPS": true
            ]) == nil
        let displayed: [SceneRasterDisplayStatus] = [
            .init(displayID: 2, samples: 1, fallback: .compatiblePathUnavailable, shadow: .active([
                .init(family: .directional, face: 2048, limit: .receiverExtent),
                .init(family: .point, face: 1024, limit: .reduced),
                .init(family: .spot, face: nil),
            ])),
            .init(displayID: 7, samples: 4, shadow: .disabled),
            .init(displayID: 9, samples: nil, shadow: .noReceiver),
            .init(displayID: 10, samples: 1, shadow: .unavailable),
            .init(displayID: 11, samples: 2),
        ]
        let invalidDisplays: [Any?] = [
            nil,
            [["displayID": true]],
            [["displayID": 0]],
            [["displayID": UInt64(UInt32.max) + 1]],
            [["displayID": 1], ["displayID": 1]],
            [["displayID": 2], ["displayID": 1]],
            [["displayID": 1, "samples": true]],
            [["displayID": 1, "samples": 1.5]],
            [["displayID": 1, "samples": 8]],
            [["displayID": 1, "samples": 4, "fallback": "preparationFailed"]],
            [["displayID": 1, "fallback": "deviceUnsupported"]],
            [["displayID": 1, "samples": 1, "fallback": "unrecognized"]],
        ]
        let rasterSamplesValid = SceneDaemonProtocol.rasterDisplayStatuses(displayed.map(\.wireObject)) == displayed
            && SceneDaemonProtocol.rasterDisplayStatuses([]) == []
            && invalidDisplays.allSatisfy { SceneDaemonProtocol.rasterDisplayStatuses($0) == nil }
        let malformedShadowUses: [Any] = [
            "unknown",
            [["family": "directional", "face": true]],
            [["family": "point", "face": -1]],
            [["family": "spot", "face": 0]],
            [["family": "area", "face": 4096]],
            [["family": "point", "face": 1024, "limit": "guessed"]],
            [["family": "directional", "limit": "reduced"]],
        ]
        let malformedShadowPreservesRaster = malformedShadowUses.allSatisfy { shadow in
            SceneDaemonProtocol.rasterDisplayStatuses([["displayID": 7, "samples": 4, "shadow": shadow]])
                == [.init(displayID: 7, samples: 4)]
        }
        let localRasterStatus = SceneRasterDisplayStatus(displayID: 11, samples: 1, localSamples: 4, requestedSamples: 4)
        let mixedRasterStatus = SceneRasterDisplayStatus(displayID: 12, samples: 4, localSamples: 2)
        let localRasterRoundTrip = SceneDaemonProtocol.rasterDisplayStatuses(
            [localRasterStatus.wireObject, mixedRasterStatus.wireObject]) == [localRasterStatus, mixedRasterStatus]
        let invalidLocalRasterKeepsRoot = SceneDaemonProtocol.rasterDisplayStatuses([
            ["displayID": 11, "samples": 1, "localSamples": true],
            ["displayID": 12, "samples": 4, "localSamples": 8],
            ["displayID": 13, "localSamples": 2]
        ]) == [.init(displayID: 11, samples: 1), .init(displayID: 12, samples: 4),
               .init(displayID: 13, samples: nil)]
        let volumeOutcomes: [SceneVolumeUse?] = [
            nil, .disabled, .rendered(.init()), .rendered(.init(spot: true)),
            .rendered(.init(point: .analytic)), .rendered(.init(point: .fourPoint)),
            .rendered(.init(point: .sixPoint, spot: true)), .rendered(.init(point: .unavailable, spot: true))
        ]
        let volumeDisplays = volumeOutcomes.enumerated().map { index, use in
            SceneRasterDisplayStatus(displayID: UInt32(index + 1), samples: 4, volume: use)
        }
        let volumeRoundTrips = SceneDaemonProtocol.rasterDisplayStatuses(volumeDisplays.map(\.wireObject)) == volumeDisplays
        let malformedVolumePreservesOtherQuality = [
            ["spot": 1], ["spot": true, "point": "unknown"], ["point": "sixPoint"]
        ].allSatisfy { volume in
            SceneDaemonProtocol.rasterDisplayStatuses([[
                "displayID": 7, "samples": 4, "shadow": "disabled", "volume": volume
            ]]) == [.init(displayID: 7, samples: 4, shadow: .disabled)]
        }
        let reflectionOutcomes: [SceneReflectionUse?] = [
            nil, .disabled, .cleared, .inactive, .waitingForHistory, .unavailable, .live
        ]
        let reflectionDisplays = reflectionOutcomes.enumerated().map { index, use in
            SceneRasterDisplayStatus(displayID: UInt32(index + 1), samples: 2, reflection: use)
        }
        let reflectionRoundTrips = SceneDaemonProtocol.rasterDisplayStatuses(
            reflectionDisplays.map(\.wireObject)) == reflectionDisplays
        let malformedReflectionKeepsRaster = SceneDaemonProtocol.rasterDisplayStatuses([[
            "displayID": 7, "samples": 4, "shadow": "disabled", "reflection": "unknown"
        ]]) == [.init(displayID: 7, samples: 4, shadow: .disabled)]
        let textureDisplays = [
            SceneRasterDisplayStatus(displayID: 1, samples: 4, textures: .init(
                reduced: .init(width: 1632, height: 1105, baseMip: 2, mipCount: 2, reason: .authoredMip),
                retained: .init(width: 4448, height: 1824, baseMip: 0, mipCount: 1, reason: .preservedPixels))),
            SceneRasterDisplayStatus(displayID: 2, samples: 4, textures: .init()),
            SceneRasterDisplayStatus(displayID: 3, samples: nil)
        ]
        let texturesRoundTrip = SceneDaemonProtocol.rasterDisplayStatuses(textureDisplays.map(\.wireObject)) == textureDisplays
        let postDisplays = [
            SceneRasterDisplayStatus(displayID: 1, samples: 2, postProcessing:
                .init(hdrWorkingSpace: false, bloom: .standard, display: .noHDRContent)),
            SceneRasterDisplayStatus(displayID: 2, samples: 2, postProcessing:
                .init(hdrWorkingSpace: true, bloom: .hdr, display: .edr)),
            SceneRasterDisplayStatus(displayID: 3, samples: nil)
        ]
        let postRoundTrip = SceneDaemonProtocol.rasterDisplayStatuses(postDisplays.map(\.wireObject)) == postDisplays
        let badPostKeepsRaster = SceneDaemonProtocol.rasterDisplayStatuses([[
            "displayID": 7, "samples": 4,
            "postProcessing": ["hdrWorkingSpace": 1, "bloom": "hdr", "display": "edr"]
        ]]) == [.init(displayID: 7, samples: 4)]
        let malformedTexturePreservesOtherQuality = SceneDaemonProtocol.rasterDisplayStatuses([[
            "displayID": 7, "samples": 4, "volume": "disabled",
            "textures": ["reduced": ["width": true, "height": 12, "baseMip": 2, "mipCount": 2, "reason": "authoredMip"]]
        ]]) == [.init(displayID: 7, samples: 4, volume: .disabled)]
        let duplicateDisplayRejected: Bool
        if case .failure(.invalidPayload("setDisplayConfiguration")) = decode([
            "v": 2, "cmd": "setDisplayConfiguration", "screens": [
                ["id": 7, "frame": ["x": 0, "y": 0, "width": 10, "height": 10], "scale": 1],
                ["id": 7, "frame": ["x": 10, "y": 0, "width": 10, "height": 10], "scale": 1]
            ]
        ]) { duplicateDisplayRejected = true } else { duplicateDisplayRejected = false }
        let badBookmarkRejected: Bool
        if case .failure(.invalidPayload("loadScene")) = decode([
            "v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene",
            "profile": 60, "propertyOverrides": [:],
            "userPropertyTextures": ["cover": ["path": "/tmp/a", "bookmark": "%%"]]
        ]) { badBookmarkRejected = true } else { badBookmarkRejected = false }
        let bands16 = Array(repeating: 0.25, count: 16)
        let bands32 = Array(repeating: 0.5, count: 32)
        let bands64 = Array(repeating: 0.75, count: 64)
        let audioValid: Bool
        if case let .success(.publishAudioSpectrum(frame)) = decode([
            "v": 2, "cmd": "publishAudioSpectrum",
            "left": bands16, "right": bands16,
            "left32": bands32, "right32": bands32,
            "left64": bands64, "right64": bands64,
            "scopeEpoch": 9, "includesDaemonProcessOutput": true,
        ]) {
            audioValid = frame.left == bands16.map(Float.init)
                && frame.left32 == bands32.map(Float.init)
                && frame.left64 == bands64.map(Float.init)
                && frame.captureToken == SceneAudioSpectrumCaptureToken(
                    scopeEpoch: 9,
                    includesCurrentProcessOutput: true
                )
        } else { audioValid = false }
        let audioWrongShapeRejected: Bool
        if case .failure(.invalidPayload("publishAudioSpectrum")) = decode([
            "v": 2, "cmd": "publishAudioSpectrum",
            "left": Array(bands16.dropLast()), "right": bands16,
            "left32": bands32, "right32": bands32,
            "left64": bands64, "right64": bands64,
            "scopeEpoch": 9, "includesDaemonProcessOutput": true,
        ]) { audioWrongShapeRejected = true } else { audioWrongShapeRejected = false }
        let audioBooleanBandRejected: Bool
        let booleanBands: [Any] = [true] + bands16.dropFirst().map { $0 as Any }
        if case .failure(.invalidPayload("publishAudioSpectrum")) = decode([
            "v": 2, "cmd": "publishAudioSpectrum",
            "left": booleanBands, "right": bands16,
            "left32": bands32, "right32": bands32,
            "left64": bands64, "right64": bands64,
            "scopeEpoch": 9, "includesDaemonProcessOutput": true,
        ]) { audioBooleanBandRejected = true } else { audioBooleanBandRejected = false }
        let activeAdmission = SceneDaemonEventAdmission(
            sessionGeneration: 7,
            hasActiveTransport: true,
            generationIsRetiring: false,
            terminationIsExpected: false
        )
        let noTransportAdmission = SceneDaemonEventAdmission(
            sessionGeneration: 7,
            hasActiveTransport: false,
            generationIsRetiring: false,
            terminationIsExpected: false
        )
        let retiringAdmission = SceneDaemonEventAdmission(
            sessionGeneration: 7,
            hasActiveTransport: true,
            generationIsRetiring: true,
            terminationIsExpected: true
        )
        let eventAdmissionValid = activeAdmission.accepts(generation: 7)
            && !activeAdmission.accepts(generation: 6)
            && !noTransportAdmission.accepts(generation: 7)
            && !retiringAdmission.accepts(generation: 7)
        let frameRatePayload: [String: Any] = ["v": 2, "cmd": "loadScene", "rootURL": "/private/tmp/scene"]
        func decodedLoadFPS(_ payload: [String: Any]) -> Int? {
            if case let .success(.loadScene(_, _, _, _, value, _, _, _, _, _, _)) = decode(payload) {
                return value.rawValue
            }
            return nil
        }
        let animationFrameRatesValid = [10, 11, 24, 25, 59, 60, 61, 90, 119, 120].allSatisfy { fps in
            let applied = decode(["v": 2, "cmd": "setPerformanceProfile", "maxFPS": fps])
            guard case let .success(.setAnimationFrameRate(value)) = applied, value.rawValue == fps else {
                return false
            }
            return decodedLoadFPS(frameRatePayload.merging(["profile": fps]) { $1 }) == fps
        }
        let animationFrameRateCompatibility = decodedLoadFPS(frameRatePayload) == 60
            && decodedLoadFPS(frameRatePayload.merging(["maxFPS": 30]) { $1 }) == 30
            && decodedLoadFPS(frameRatePayload.merging(["profile": 25, "maxFPS": 30]) { $1 }) == 25
        let badFrameRates: [Any] = [9, 121, 25.5, true, "25", NSNull()]
        let malformedFrameRateRejected = badFrameRates.allSatisfy { bad in
            let update: [String: Any] = ["v": 2, "cmd": "setPerformanceProfile", "maxFPS": bad]
            let load = frameRatePayload.merging(["profile": bad, "maxFPS": 30]) { $1 }
            return decode(update) == .failure(.invalidPayload("setPerformanceProfile"))
                && decode(load) == .failure(.invalidPayload("loadScene"))
        }
        let mediaDemand = SceneSystemMediaDemand(token: UUID(), requests: [UUID()])
        let mediaScope = SceneDaemonMediaScope(demand: mediaDemand, transportGeneration: 3)
        var emptyMedia = SystemMediaSnapshot.empty
        emptyMedia.epoch = 1; emptyMedia.revision = 1
        let mediaFrame = SceneDaemonMediaSnapshotFrame(scope: mediaScope, snapshot: emptyMedia, artwork: nil)
        let mediaData = try SceneDaemonMediaWire.encode("publishSystemMedia", mediaFrame)
        let mediaCommandValid: Bool
        if case let .success(.publishSystemMedia(decoded)) = SceneDaemonProtocol.decodeCommand(mediaData) {
            mediaCommandValid = decoded == mediaFrame
        } else { mediaCommandValid = false }
        let mediaChunk = SceneDaemonMediaArtworkChunk(scope: mediaScope, transferID: UUID(), index: 0, bytes: Data([1, 2]))
        let mediaChunkValid: Bool
        if case let .success(.publishSystemMediaArtwork(decoded)) = SceneDaemonProtocol.decodeCommand(
            try SceneDaemonMediaWire.encode("publishSystemMediaArtwork", mediaChunk)
        ) { mediaChunkValid = decoded == mediaChunk } else { mediaChunkValid = false }
        let largeMediaChunk = SceneDaemonMediaArtworkChunk(scope: mediaScope, transferID: UUID(), index: 0,
            bytes: Data(repeating: 1, count: SceneDaemonMediaWire.maximumChunkBytes + 1))
        let oversizeMediaChunkRejected: Bool
        if case .failure(.invalidPayload("publishSystemMediaArtwork")) = SceneDaemonProtocol.decodeCommand(
            try SceneDaemonMediaWire.encode("publishSystemMediaArtwork", largeMediaChunk)
        ) { oversizeMediaChunkRejected = true } else { oversizeMediaChunkRejected = false }
        let negativeMediaChunk = SceneDaemonMediaArtworkChunk(scope: mediaScope, transferID: UUID(), index: -1, bytes: Data([1]))
        let negativeMediaIndexRejected: Bool
        if case .failure(.invalidPayload("publishSystemMediaArtwork")) = SceneDaemonProtocol.decodeCommand(
            try SceneDaemonMediaWire.encode("publishSystemMediaArtwork", negativeMediaChunk)
        ) { negativeMediaIndexRejected = true } else { negativeMediaIndexRejected = false }
        let mediaWrongTypeRejected: Bool
        if case .failure(.invalidPayload("publishSystemMedia")) = decode([
            "v": 2, "cmd": "publishSystemMedia", "frame": ["scope": true]
        ]) { mediaWrongTypeRejected = true } else { mediaWrongTypeRejected = false }
        let payload = [
            "managedSourcePreserved": managedSourcePreserved,
            "wireContainsOnlyCurrentLeaseIdentity": wireContainsOnlyCurrentLeaseIdentity,
            "legacySourceHintsIgnored": legacySourceHintsIgnored,
            "invalidManagedIdentitiesRejected": invalidManagedIdentitiesRejected,
            "wrongSourceRootsRejected": wrongSourceRootsRejected,
            "sourceShapeRejected": sourceShapeRejected,
            "mediaCommandValid": mediaCommandValid,
            "mediaChunkValid": mediaChunkValid,
            "oversizeMediaChunkRejected": oversizeMediaChunkRejected,
            "negativeMediaIndexRejected": negativeMediaIndexRejected,
            "mediaWrongTypeRejected": mediaWrongTypeRejected,
            "loadValid": loadValid,
            "hdrLoadValid": hdrLoadValid,
            "shadowLoadValid": shadowLoadValid,
            "pointVolumeTiersValid": pointVolumeTiersValid,
            "reflectionLoadValid": reflectionLoadValid,
            "qualityChangeValid": qualityChangeValid,
            "malformedQualityRejected": malformedQualityRejected,
            "incompleteQualityUpdateRejected": incompleteQualityUpdateRejected,
            "preparedQualityRoundTrips": preparedQualityRoundTrips,
            "coldDifferencesStillRequirePreparation": coldDifferencesStillRequirePreparation,
            "unqualifiedPreparationRemainsCold": unqualifiedPreparationRemainsCold,
            "allPreparedQualityFieldsRequired": allPreparedQualityFieldsRequired,
            "malformedPreparedQualityRejected": malformedPreparedQualityRejected,
            "storageResetPreservesRecordAndOperation": storageResetPreservesRecordAndOperation,
            "malformedStorageResetRejected": malformedStorageResetRejected,
            "shortcutLoadValid": shortcutLoadValid,
            "shortcutUpdateValid": shortcutUpdateValid,
            "invalidShortcutConfigurationRejected": invalidShortcutConfigurationRejected,
            "zeroShortcutRevisionRejected": zeroShortcutRevisionRejected,
            "invalidShortcutIdentityRejected": invalidShortcutIdentityRejected,
            "legacyShortcutVersionRejected": legacyShortcutVersionRejected,
            "explicitRequestValid": explicitRequestValid,
            "invalidRequestRejected": invalidRequestRejected,
            "propertyValid": propertyValid,
            "versionRejected": versionRejected,
            "unsupportedRejected": unsupportedRejected,
            "zeroRevisionRejected": zeroRevisionRejected,
            "booleanVersionRejected": booleanVersionRejected,
            "numericMuteRejected": numericMuteRejected,
            "spectrumToggleRetired": spectrumToggleRetired,
            "numericSpectrumToggleRetired": numericSpectrumToggleRetired,
            "captureFrameEmptyRejected": captureFrameEmptyRejected,
            "volumeValid": volumeValid,
            "volumeOutOfRangeRejected": volumeOutOfRangeRejected,
            "cancelValid": cancelValid,
            "candidateControlsValid": candidateControlsValid,
            "cancelReceiptValid": cancelReceiptValid,
            "outputActivityValid": outputActivityValid,
            "malformedOutputActivityRejected": malformedOutputActivityRejected,
            "numericOutputActivityRejected": numericOutputActivityRejected,
            "malformedCandidateControlsRejected": malformedCandidateControlsRejected,
            "retirementControlsValid": retirementControlsValid,
            "retirementDefaultPreserved": retirementDefaultPreserved,
            "malformedRetirementRejected": malformedRetirementRejected,
            "displayValid": displayValid,
            "canvasFitValid": canvasFitValid,
            "canvasFitNumericRejected": canvasFitNumericRejected,
            "displayCadenceValid": displayCadenceValid,
            "debugTopologyPreservesCadence": debugTopologyPreservesCadence(),
            "cadenceEventValid": cadenceEventValid,
            "rasterSamplesValid": rasterSamplesValid,
            "malformedShadowPreservesRaster": malformedShadowPreservesRaster,
            "volumeRoundTrips": volumeRoundTrips,
            "localRasterRoundTrip": localRasterRoundTrip,
            "invalidLocalRasterKeepsRoot": invalidLocalRasterKeepsRoot,
            "reflectionRoundTrips": reflectionRoundTrips,
            "malformedReflectionKeepsRaster": malformedReflectionKeepsRaster,
            "texturesRoundTrip": texturesRoundTrip,
            "postRoundTrip": postRoundTrip,
            "badPostKeepsRaster": badPostKeepsRaster,
            "malformedTexturePreservesOtherQuality": malformedTexturePreservesOtherQuality,
            "malformedVolumePreservesOtherQuality": malformedVolumePreservesOtherQuality,
            "presentationLoad": presentationLoad,
            "presentationUpdate": presentationUpdate,
            "legacyPresentation": legacyPresentation,
            "presentationRejectsInvalid": presentationRejectsInvalid,
            "duplicateDisplayRejected": duplicateDisplayRejected,
            "badBookmarkRejected": badBookmarkRejected,
            "audioValid": audioValid,
            "audioWrongShapeRejected": audioWrongShapeRejected,
            "audioBooleanBandRejected": audioBooleanBandRejected,
            "eventAdmissionValid": eventAdmissionValid,
            "animationFrameRatesValid": animationFrameRatesValid,
            "animationFrameRateCompatibility": animationFrameRateCompatibility,
            "malformedFrameRateRejected": malformedFrameRateRejected,
        ]
        print(String(data: try JSONEncoder().encode(payload), encoding: .utf8)!)
    }
}
'''


class SceneDaemonProtocolTests(unittest.TestCase):
    def test_production_decoder_preserves_types_and_rejects_bad_envelopes(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-scene-daemon-protocol-") as directory:
            root = Path(directory)
            harness = root / "Harness.swift"
            binary = root / "harness"
            particles = HOST.with_name("SceneDesktopWallpaperSession+SurfaceParticles.swift").read_text()
            signatures = ("static func debugSurfacePool() -> [SceneScreenTopology]",
                          "static func debugInitialSurfaceTopology(_ topology: [SceneScreenTopology]) -> [SceneScreenTopology]")
            debug_methods = "\n".join(f"{signature} {function_body(particles, signature)}" for signature in signatures)
            harness.write_text(HARNESS.replace("// PRODUCTION_DEBUG_TOPOLOGY",
                debug_methods.replace("SceneScreenTopology.capture()", "physicalScreens")), encoding="utf-8")
            compiled = subprocess.run(
                [
                    "xcrun", "swiftc", "-parse-as-library",
                    "-swift-version", "6",
                    "-default-isolation", "MainActor", "-warnings-as-errors",
                    str(PROPERTY), str(ROOT / "MyWallpaperX/Core/PlaybackControl/ScenePlaybackShortcut.swift"),
                    str(ROOT / "MyWallpaperX/Core/SteamWorkshopStorage/ScenePlaybackSource.swift"),
                    str(COMMAND), str(PROFILE), str(SCREEN), str(AUDIO),
                    str(ROOT / "MyWallpaperX/Core/Playback/SystemMedia/SystemMediaSnapshotStore.swift"),
                    str(ROOT / "MyWallpaperX/Core/Playback/SystemMedia/SystemMediaSnapshot.swift"),
                    str(SCENE / "Systems/Media/SceneMediaThumbnailInbox.swift"),
                    str(SCENE / "Runtime/IPC/SceneDaemonMediaProtocol.swift"),
                    str(PROTOCOL),
                    str(SCENE / "Runtime/IPC/SceneDaemonProtocol+UserShortcuts.swift"),
                    str(harness),
                    "-o", str(binary),
                ],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            completed = subprocess.run(
                [str(binary)], capture_output=True, text=True, timeout=10,
                env={**os.environ, "MWX_SCENE_DEBUG_SURFACE_COUNT": "2",
                     "MWX_SCENE_DEBUG_SURFACE_INITIAL_INDICES": "0"},
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            for name, passed in json.loads(completed.stdout).items():
                with self.subTest(behavior=name):
                    self.assertTrue(passed)


    def test_actual_runtime_retirement_inbox_and_audio_scope(self) -> None:
        fixture = ROOT / "script/tests/fixtures/scene/SceneDaemonRequestRetirementHarness.swift"
        runtime = RUNTIME.read_text(encoding="utf-8")
        template = fixture.read_text(encoding="utf-8")
        markers = ("    private func drainPendingCommands()",
                   "    private func finishRequestRetirement(requestID:",
                   "    private func publishAudioSpectrumDemand(",
                   "    private func emitSwitchControlResult(requestID:")
        methods = []
        for marker in markers:
            start = runtime.index(marker)
            opening = runtime.index("{", start)
            methods.append(runtime[start:opening] + function_body(runtime, marker))
        harness = template.replace("    // @PRODUCTION_METHODS@", "\n\n".join(methods))
        reset_case_start = runtime.index("        case let .resetScriptStorage(")
        reset_case_end = runtime.index("\n        case ", reset_case_start + 1)
        harness = harness.replace("        // @PRODUCTION_STORAGE_RESET@", runtime[reset_case_start:reset_case_end])
        inputs = {path: path.read_bytes() for path in (RUNTIME, fixture)}
        with tempfile.TemporaryDirectory(prefix="mwx-scene-request-retirement-") as directory:
            main = Path(directory) / "Harness.swift"
            binary = Path(directory) / "harness"
            main.write_text(harness, encoding="utf-8")
            compiled = subprocess.run([
                "xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
                "-default-isolation", "MainActor", "-warnings-as-errors", "-D", "DEBUG",
                str(main), "-o", str(binary)
            ], capture_output=True, text=True, timeout=60)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            completed = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
            checks = json.loads(completed.stdout)
            self.assertTrue(checks)
            for name, passed in checks.items():
                with self.subTest(behavior=name):
                    self.assertTrue(passed)
        self.assertEqual(inputs, {path: path.read_bytes() for path in inputs},
                         "actual Runtime or fixture changed during the gate")

    def test_shutdown_stops_then_drains_every_existing_surface_queue(self) -> None:
        shutdown = SHUTDOWN.read_text(encoding="utf-8")
        method = function_body(shutdown, "func stopAndDrainGPU(")
        self.assertLess(method.index("commandQueues ="), method.index("stop()"))
        self.assertIn("queue.makeCommandBuffer()", method)
        self.assertLess(method.index("buffer.commit()"), method.index("waitUntilCompleted()"))
        self.assertIn("barriers.count == commandQueues.count", method)
        self.assertIn("$0.status == .completed && $0.error == nil", method)
        runtime = RUNTIME.read_text(encoding="utf-8")
        self.assertIn("stopAndDrainGPU", runtime)
        self.assertIn('"gpuDrained": drained', runtime)
        self.assertIn("writer.sendCritical(data)", runtime)

    def test_daemon_mode_skips_main_ui_and_reports_property_results(self) -> None:
        application = APPLICATION.read_text(encoding="utf-8")
        main = function_body(application, "static func main()")
        branch = main[: main.index("let delegate = AppDelegate()")]
        self.assertIn("SceneDaemonRuntime.isRequested", branch)
        self.assertIn("runtime.configure()", branch)
        self.assertIn("return", branch)
        self.assertNotIn("MainWindowCoordinator.configure", branch)
        runtime = RUNTIME.read_text(encoding="utf-8")
        self.assertIn("failure.code", runtime)
        self.assertIn('"event": "propertyUpdateResult"', runtime)
        self.assertIn('"accepted": accepted', runtime)
        self.assertIn("sendLatestStats", runtime)
        self.assertIn("case let .setDisplayConfiguration(topology)", runtime)
        self.assertIn("host.applyDisplayConfiguration(topology)", runtime)


if __name__ == "__main__":
    unittest.main()
