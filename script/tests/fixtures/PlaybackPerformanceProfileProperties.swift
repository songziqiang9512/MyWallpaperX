import Foundation

/// Seeded checks for the frame-rate and web-mode raw-value contracts. These
/// values round-trip through persisted settings, so ranges and malformed inputs
/// are user-visible compatibility boundaries.
@main struct PlaybackPerformanceProfileProperties {
    static func main() {
        var random = ProfileSeededRandom(seed: 0x5EED_2029)
        var rangeBreaks = 0
        var frameRoundTrips = 0
        var modeRoundTrips = 0
        var malformedAccepted = 0
        var legacyMismatch = 0
        for _ in 0..<500 {
            let value = random.int(200) - 40
            let parsed = AnimationFrameRate(rawValue: value)
            if (parsed != nil) != (10...120).contains(value) { rangeBreaks += 1 }
            if let parsed, AnimationFrameRate(rawValue: parsed.rawValue) != parsed { frameRoundTrips += 1 }

            let mode: WebFrameRateMode
            switch random.int(3) {
            case 0: mode = .display
            case 1: mode = .followAnimationFrameRate
            default:
                mode = .fixed(AnimationFrameRate(rawValue: 10 + random.int(111))!)
            }
            if WebFrameRateMode(rawValue: mode.rawValue) != mode { modeRoundTrips += 1 }
            let fps = AnimationFrameRate(rawValue: 10 + random.int(111))!
            if WebFrameRateMode(rawValue: "fixed:\(fps.rawValue)") != .fixed(fps) { modeRoundTrips += 1 }
        }
        for malformed in ["", "display ", "fixed:", "fixed:9", "fixed:121", "fixed:abc", "fixed:60.0", "DISPLAY"] {
            if WebFrameRateMode(rawValue: malformed) != nil { malformedAccepted += 1 }
        }
        if AnimationFrameRate.legacyValue(nil) != nil
            || AnimationFrameRate.legacyValue(30) != 30
            || AnimationFrameRate.legacyValue(60) != 60
            || AnimationFrameRate.legacyValue(45) != nil {
            legacyMismatch += 1
        }
        var postProcessingBreaks = 0
        var postProcessingRoundTrips = 0
        for mode in [ScenePostProcessingMode.disabled, .enabled, .ultra, .ultraDisplayHDR] {
            let expectedPreparation: ScenePostProcessingMode = mode == .ultraDisplayHDR ? .ultra : mode
            if mode.preparationMode != expectedPreparation { postProcessingBreaks += 1 }
            if mode.requestsDisplayHDR != (mode == .ultraDisplayHDR) { postProcessingBreaks += 1 }
            if mode.usesHDRWorkingDomain != (expectedPreparation == .ultra) { postProcessingBreaks += 1 }
            if mode.appliesBloom != (expectedPreparation != .disabled) { postProcessingBreaks += 1 }
            if ScenePostProcessingMode(rawValue: mode.rawValue) != mode { postProcessingRoundTrips += 1 }
        }
        let checks = [
            "frameRateOnlyAcceptsDocumentedRange": rangeBreaks == 0,
            "frameRateRawValueRoundTrips": frameRoundTrips == 0,
            "webModeRawValueRoundTrips": modeRoundTrips == 0,
            "webModeRejectsMalformedRawValues": malformedAccepted == 0,
            "legacyFrameRateAcceptsOnly30And60": legacyMismatch == 0,
            "postProcessingModeDerivesPreparationAndBloom": postProcessingBreaks == 0,
            "postProcessingModeRawValueRoundTrips": postProcessingRoundTrips == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct ProfileSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
