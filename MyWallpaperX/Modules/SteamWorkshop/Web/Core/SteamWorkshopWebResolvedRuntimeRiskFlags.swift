import Foundation

extension SteamWorkshopService {
    func recommendedWebRuntimeProfile(for descriptor: ResolvedWebProjectDescriptor) -> WallpaperEngine.WebRuntimeProfile {
        let requiresOriginCompatibility = descriptor.runtimeRiskFlags.contains { flag in
            switch flag {
            case .serviceWorkerRegistration, .esModuleDependency, .wasmStreamingUsage,
                 .customSchemeSensitiveWebGL, .iframeCrossFrameAccess, .truncatedStaticAnalysis:
                return true
            default:
                return false
            }
        }
        return requiresOriginCompatibility ? .highCompatibility : .standard
    }

    /// Keep the v23 wire field for existing caches, but only produce labels
    /// that the playback profile actually reads.
    nonisolated static func webOriginRiskFlags(from summary: ResolvedWebStaticContentSummary) -> [ResolvedWebRuntimeRiskFlag] {
        var flags: [ResolvedWebRuntimeRiskFlag] = []
        if summary.usesCustomSchemeSensitiveWebGL { flags.append(.customSchemeSensitiveWebGL) }
        if summary.usesESModuleDependency { flags.append(.esModuleDependency) }
        if summary.usesIframeCrossFrameAccess { flags.append(.iframeCrossFrameAccess) }
        if summary.usesServiceWorkerRegistration { flags.append(.serviceWorkerRegistration) }
        if summary.hasTruncatedStaticAnalysis { flags.append(.truncatedStaticAnalysis) }
        if summary.usesWASMStreaming { flags.append(.wasmStreamingUsage) }
        return flags
    }
}
