import AppKit

@MainActor
struct SettingsQualityControls {
    let apply: (PlaybackQualityPreference) -> Void
    let preparation: () -> SceneRenderPreparation?
    let displays: () -> [SceneRasterDisplayStatus]
    let supportsDisplayHDR: () -> Bool
    let frameRate: (Int) -> (effective: Double, confirmed: Bool)
}

extension AppKitSettingsContainerView {
    static func makeSceneEffectReadout() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    static func sceneDisplayReadoutNames(_ rows: [(displayID: UInt32, name: String?)]) -> [String] {
        func displayIdentity(_ id: UInt32) -> String {
            String(localized: "Display \(id.formatted())", table: "SceneQuality")
        }
        let names = rows.map { $0.name ?? displayIdentity($0.displayID) }
        guard names.count > 1 else { return names }
        var seen = Set<String>()
        var repeated = Set<String>()
        for name in names where !seen.insert(name).inserted {
            repeated.insert(name)
        }
        guard !repeated.isEmpty else { return names }
        let qualified = zip(rows, names).map { row, name in
            row.name != nil && repeated.contains(name)
                ? "\(name) · \(displayIdentity(row.displayID))" : name
        }
        // A display name may itself resemble a qualified label. IDs remain distinct.
        return Set(qualified).count == qualified.count ? qualified : rows.map { displayIdentity($0.displayID) }
    }

    func refreshSceneRenderReadouts(_ requested: SceneRenderQuality = PlaybackQualityPreference.current.scene) {
        let displays = qualityControls.displays()
        let preparation = qualityControls.preparation()
        let prepared = preparation?.quality
        let screens = displays.isEmpty ? [] : AppKit.NSScreen.screens
        let displayScreens = displays.map { display in
            screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey(rawValue: "NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
            }
        }
        let names = Self.sceneDisplayReadoutNames(zip(displays, displayScreens).map { display, screen in
            (display.displayID, screen?.localizedName)
        })
        let waiting = String(localized: "Awaiting render result", table: "SceneQuality")
        refreshSceneRasterSampleReadout(displays, names: names, waiting: waiting,
            pending: prepared.map { $0.antiAliasing != requested.antiAliasing } ?? false,
            requestedSamples: requested.antiAliasing.sampleCount)
        let hidden = displays.isEmpty && prepared == nil
        let postColdPending = preparation?.satisfiesPostProcessing(requested.postProcessing) == false
        let requestsDisabledBloom = requested.postProcessing == .disabled
        let requestsDisplayHDR = requested.postProcessing.requestsDisplayHDR
        let bloomWithoutProducer: ScenePostProcessingUse.Bloom? =
            !postColdPending && preparation?.inPlacePostProcessingSupport == .noBloom
            ? (requestsDisabledBloom ? .disabled : .inactive) : nil
        let postReadouts = zip(displays, displayScreens).map { display, screen -> (detail: String, previous: Bool) in
            guard var use = display.postProcessing else { return (waiting, false) }
            if let bloomWithoutProducer {
                use.bloom = bloomWithoutProducer
            }
            let targetSupportsHDR = screen.map { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
            let canChangeOutput = use.hdrWorkingSpace && use.display != .unmapped
                && (targetSupportsHDR == true || use.display == .edr)
            let previous = postColdPending || (use.bloom == .disabled) != requestsDisabledBloom
                || (canChangeOutput && use.display.requestedHDR != requestsDisplayHDR)
            let detail = postProcessingUseDescription(use, requestsDisplayHDR: previous ? use.display.requestedHDR : requestsDisplayHDR,
                                                     targetSupportsHDR: targetSupportsHDR)
            return (detail, previous)
        }
        let allPostPrevious = !postReadouts.isEmpty && postReadouts.allSatisfy(\.previous)
        let postDetails = postReadouts.map { readout in
            readout.previous && !allPostPrevious
                ? sceneRenderReadoutTitle(readout.detail, previous: true) : readout.detail
        }
        refreshSceneEffectReadout(scenePostProcessingUseLabel, details: postDetails, names: names,
                                  waiting: waiting, previous: allPostPrevious, hidden: hidden)
        let keepsTextureSampling = preparation?.hasNoTierSensitiveTextures == true
        let textureDetails = displays.map { display in
            display.textures.map { textureUseDescription($0, keepsSampling: keepsTextureSampling) } ?? waiting
        }
        let previousTextures = !keepsTextureSampling && prepared.map { $0.textures != requested.textures } == true
            && displays.contains { $0.textures != nil }
        refreshSceneEffectReadout(sceneTextureUseLabel, details: textureDetails, names: names,
                                  waiting: waiting, previous: previousTextures, hidden: hidden)
        let shadowWithoutMaps: SceneShadowUse? = preparation?.hasNoPotentialShadowMaps == true
            ? (requested.shadows == .disabled ? .disabled : .noReceiver) : nil
        let shadowReadouts = displays.map { display -> (detail: String, previous: Bool) in
            guard let use = display.shadow else { return (waiting, false) }
            let completedTier = display.shadowTier ?? prepared?.shadows
            return (shadowUseDescription(shadowWithoutMaps ?? use),
                    shadowWithoutMaps == nil && completedTier.map { $0 != requested.shadows } == true)
        }
        let allShadowPrevious = !shadowReadouts.isEmpty && shadowReadouts.allSatisfy(\.previous)
        let shadowDetails = shadowReadouts.map { readout in
            readout.previous && !allShadowPrevious
                ? sceneRenderReadoutTitle(readout.detail, previous: true) : readout.detail
        }
        refreshSceneEffectReadout(sceneShadowUseLabel, details: shadowDetails, names: names,
                                  waiting: waiting, previous: allShadowPrevious, hidden: hidden)
        let volumeColdPending = preparation?.satisfiesVolumeLighting(requested.volumeLighting) == false
        let requestsDisabledVolume = requested.volumeLighting == .disabled
        let canSwitchVolumeOrder = preparation?.inPlaceVolumeSupport == .pointBothOrders
        let volumeWithoutProducer: SceneVolumeUse? = preparation?.inPlaceVolumeSupport == .noProducer
            ? (requestsDisabledVolume ? .disabled : .rendered(.init())) : nil
        let volumeReadouts = displays.map { display -> (detail: String, previous: Bool) in
            guard let use = display.volume else { return (waiting, false) }
            let previousVolumeOrder: Bool
            if canSwitchVolumeOrder, case let .rendered(rendered) = use {
                previousVolumeOrder = (rendered.point == .fourPoint && requested.volumeLighting == .ultra)
                    || (rendered.point == .sixPoint && requested.volumeLighting == .enabled)
            } else { previousVolumeOrder = false }
            return (volumeUseDescription(volumeWithoutProducer ?? use, reduced: !canSwitchVolumeOrder && prepared?.volumeLighting == .ultra),
                volumeColdPending || previousVolumeOrder
                    || (volumeWithoutProducer == nil && (use == .disabled) != requestsDisabledVolume))
        }
        let allVolumePrevious = !volumeReadouts.isEmpty && volumeReadouts.allSatisfy(\.previous)
        let volumeDetails = volumeReadouts.map { readout in
            readout.previous && !allVolumePrevious
                ? sceneRenderReadoutTitle(readout.detail, previous: true) : readout.detail
        }
        refreshSceneEffectReadout(sceneVolumeUseLabel, details: volumeDetails, names: names,
                                  waiting: waiting, previous: allVolumePrevious, hidden: hidden)
        let wantsReflection = requested.reflections == .enabled
        let reflectionWithoutReceiver: SceneReflectionUse? = preparation?.inPlaceReflectionSupport == .noReceiver
            ? (wantsReflection ? .inactive : .disabled) : nil
        let reflectionReadouts = displays.map { display -> (detail: String, previous: Bool) in
            guard let completed = display.reflection else { return (waiting, false) }
            let use = reflectionWithoutReceiver ?? completed
            return (reflectionUseDescription(use), use.isEnabled != wantsReflection)
        }
        let allReflectionPrevious = !reflectionReadouts.isEmpty && reflectionReadouts.allSatisfy(\.previous)
        let reflectionDetails = reflectionReadouts.map { readout in
            readout.previous && !allReflectionPrevious
                ? sceneRenderReadoutTitle(readout.detail, previous: true) : readout.detail
        }
        refreshSceneEffectReadout(sceneReflectionUseLabel, details: reflectionDetails, names: names,
                                  waiting: waiting, previous: allReflectionPrevious, hidden: hidden)
    }

    private func reflectionUseDescription(_ use: SceneReflectionUse) -> String {
        switch use {
        case .disabled: String(localized: "Disabled")
        case .cleared: String(localized: "Reflection disabled · cleared environment", table: "SceneQuality")
        case .inactive: String(localized: "No scene reflection sampled", table: "SceneQuality")
        case .waitingForHistory: String(localized: "Waiting for reflection history", table: "SceneQuality")
        case .unavailable: String(localized: "Reflection input unavailable", table: "SceneQuality")
        case .live: String(localized: "Live scene reflection", table: "SceneQuality")
        }
    }

    private func refreshSceneEffectReadout(_ field: NSTextField, details: [String], names: [String],
                                           waiting: String, previous: Bool, hidden: Bool) {
        let summary = Set(details).count > 1 ? String(localized: "Varies by display", table: "SceneQuality") : details.first ?? waiting
        let title = previous ? sceneRenderReadoutTitle(summary, previous: true) : summary
        if hidden != field.isHidden || title != field.stringValue { scheduleDocumentFrameUpdate() }
        field.isHidden = hidden
        field.stringValue = title
        field.toolTip = details.isEmpty ? nil : zip(names, details).map { name, detail in
            "\(name): \(detail)"
        }.joined(separator: "\n")
    }

    private func refreshSceneRasterSampleReadout(_ displays: [SceneRasterDisplayStatus], names: [String],
                                                waiting: String, pending: Bool, requestedSamples: Int? = nil) {
        sceneRasterSamplesLabel.isHidden = displays.isEmpty
        sceneRasterSamplesLabel.toolTip = nil
        guard !displays.isEmpty else { return }

        func sampleDescription(_ display: SceneRasterDisplayStatus) -> String? {
            guard let root = display.samples else { return nil }
            if let local = display.localSamples {
                return String(localized: "Main \(root.formatted())× · Local \(local.formatted())×",
                              table: "SceneQuality")
            }
            return "\(root.formatted())×"
        }
        let values = Set(displays.compactMap(sampleDescription)).sorted()
        let awaitingResult = displays.contains { $0.samples == nil }
        let summary = (values + (awaitingResult ? [waiting] : [])).joined(separator: " / ")
        let preceding = displays.map { display in
            display.samples != nil && (display.requestedSamples == nil ? pending : display.requestedSamples != requestedSamples)
        }
        let allPrevious = !preceding.isEmpty && preceding.allSatisfy { $0 }
        sceneRasterSamplesLabel.stringValue = values.isEmpty ? waiting : sceneRenderReadoutTitle(summary, previous: allPrevious)

        let details = zip(zip(displays, names), preceding).map { pair, previous in
            let (display, name) = pair
            let detail = sampleDescription(display) ?? waiting
            let reason: String? = switch display.fallback {
            case .deviceUnsupported: String(localized: "Device limit for requested MSAA", table: "SceneQuality")
            case .compatiblePathUnavailable: String(localized: "Single-sample render path", table: "SceneQuality")
            case .preparationFailed: String(localized: "MSAA preparation failed", table: "SceneQuality")
            case nil: nil
            }
            let value = [detail, reason].compactMap { $0 }.joined(separator: " – ")
            let description = previous && !allPrevious ? sceneRenderReadoutTitle(value, previous: true) : value
            return (previous ? nil : reason, "\(name): \(description)")
        }
        if !allPrevious {
            if displays.count == 1, let reason = details[0].0 {
                sceneRasterSamplesLabel.stringValue += " – \(reason)"
            } else if details.contains(where: { $0.0 != nil }) {
                sceneRasterSamplesLabel.stringValue += " – " + String(localized: "Fallback on some displays", table: "SceneQuality")
            }
        }
        sceneRasterSamplesLabel.toolTip = details.map { $0.1 }.joined(separator: "\n")
    }

    private func sceneRenderReadoutTitle(_ summary: String, previous: Bool) -> String {
        previous ? String(localized: "Previous setting in use: \(summary)", table: "SceneQuality")
                 : String(localized: "In use: \(summary)", table: "SceneQuality")
    }

    private func postProcessingUseDescription(_ use: ScenePostProcessingUse, requestsDisplayHDR: Bool,
                                              targetSupportsHDR: Bool?) -> String {
        let domain = use.hdrWorkingSpace ? String(localized: "HDR working space", table: "SceneQuality")
                                        : String(localized: "SDR working space", table: "SceneQuality")
        let bloom = switch use.bloom {
        case .disabled: String(localized: "Bloom disabled", table: "SceneQuality")
        case .inactive: String(localized: "No active Bloom", table: "SceneQuality")
        case .standard: String(localized: "Standard Bloom", table: "SceneQuality")
        case .hdr: String(localized: "HDR Bloom", table: "SceneQuality")
        case .unsupported: String(localized: "Bloom levels unsupported", table: "SceneQuality")
        case .unavailable: String(localized: "Bloom unavailable", table: "SceneQuality")
        }
        let display: ScenePostProcessingUse.Display = if use.display == .edr || use.display == .unmapped {
            use.display
        } else if !requestsDisplayHDR {
            .sdr
        } else if !use.hdrWorkingSpace {
            .noHDRContent
        } else if targetSupportsHDR == false {
            .targetUnavailable
        } else {
            use.display
        }
        let output = switch display {
        case .sdr: String(localized: "SDR output", table: "SceneQuality")
        case .noHDRContent: String(localized: "Scene has no HDR output", table: "SceneQuality")
        case .targetUnavailable: String(localized: "SDR output · display has no HDR support", table: "SceneQuality")
        case .limitedHeadroom: String(localized: "SDR output · HDR headroom limited", table: "SceneQuality")
        case .edr: String(localized: "HDR display output", table: "SceneQuality")
        case .unmapped: String(localized: "Display mapping unavailable", table: "SceneQuality")
        }
        return [domain, bloom, output].joined(separator: " · ")
    }

    private func textureUseDescription(_ use: SceneTextureUse, keepsSampling: Bool) -> String {
        let bindings = [use.reduced, use.retained].compactMap { $0 }
        guard !bindings.isEmpty else { return String(localized: "No ordinary texture observed", table: "SceneQuality") }
        return bindings.map { binding in
            let width = binding.width.formatted()
            let height = binding.height.formatted()
            let mip = binding.baseMip.formatted()
            let levels = binding.mipCount.formatted()
            let dimensions = String(localized: "\(width) × \(height) · Base mip \(mip) · Mip levels \(levels)", table: "SceneQuality")
            let reason = switch binding.reason {
            case .highQuality: keepsSampling
                ? String(localized: "Original sampling kept", table: "SceneQuality") : String(localized: "High Quality")
            case .authoredMip: String(localized: "Smaller authored mip", table: "SceneQuality")
            case .projection: String(localized: "Original size for projection", table: "SceneQuality")
            case .alreadyFits: String(localized: "Already within size limit", table: "SceneQuality")
            case .preservedPixels: String(localized: "Original sampling kept", table: "SceneQuality")
            case .noEligibleMip: String(localized: "No eligible smaller mip", table: "SceneQuality")
            case .smallerMipUnavailable: String(localized: "Smaller mip unavailable", table: "SceneQuality")
            case .resampledColor: String(localized: "Smaller replacement image", table: "SceneQuality")
            }
            return "\(dimensions) – \(reason)"
        }.joined(separator: " / ")
    }

    private func volumeUseDescription(_ use: SceneVolumeUse, reduced: Bool) -> String {
        guard case .rendered(let rendered) = use else { return String(localized: "Disabled") }
        if rendered.spot, rendered.point == nil {
            return String(localized: "Spotlight cone (same at High and Ultra)", table: "SceneQuality")
        }
        let point: String? = switch rendered.point {
        case .analytic: String(localized: "Analytic point volume", table: "SceneQuality")
        case .fourPoint:
            reduced
                ? String(localized: "Four-point volume (reduced order)", table: "SceneQuality")
                : String(localized: "Four-point volume", table: "SceneQuality")
        case .sixPoint: String(localized: "Six-point volume", table: "SceneQuality")
        case .unavailable: String(localized: "Point volume unavailable", table: "SceneQuality")
        case nil: nil
        }
        let spot = rendered.spot ? String(localized: "Spotlight cone", table: "SceneQuality") : nil
        let details = [point, spot].compactMap { $0 }
        return details.isEmpty ? String(localized: "No volumetric lighting drawn", table: "SceneQuality")
            : details.joined(separator: " / ")
    }

    private func shadowUseDescription(_ use: SceneShadowUse) -> String {
        switch use {
        case .disabled: return String(localized: "Disabled")
        case .noReceiver: return String(localized: "No applicable shadows", table: "SceneQuality")
        case .unavailable: return String(localized: "Shadow maps unavailable", table: "SceneQuality")
        case .active(let maps): return maps.map { map in
            let light = switch map.family {
            case .directional: String(localized: "Directional", table: "SceneQuality")
            case .point: String(localized: "Point (each face)", table: "SceneQuality")
            case .spot: String(localized: "Spotlight", table: "SceneQuality")
            }
            let size = map.face.map { "\($0.formatted()) × \($0.formatted())" }
            let reason: String? = switch map.limit {
            case .receiverExtent: String(localized: "Receiver target size limit", table: "SceneQuality")
            case .lightFamily: String(localized: "Light type limit", table: "SceneQuality")
            case .reduced: String(localized: "Reduced resolution", table: "SceneQuality")
            case nil: nil
            }
            let detail = size ?? String(localized: "Unavailable", table: "SceneQuality")
            return ["\(light): \(detail)", reason].compactMap { $0 }.joined(separator: " – ")
        }.joined(separator: " / ")
        }
    }
}
