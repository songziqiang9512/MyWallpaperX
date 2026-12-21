import Foundation
import Metal

enum SceneSubmissionRuntimeBridgeChecks {
    static func claimsProvidersAndEvidence(
        device: MTLDevice, queue: MTLCommandQueue,
        results: inout [String: Bool]
    ) throws {
        do {
            let coordinator = makeCoordinator(device)
            let exact: Bool
            switch coordinator.preflightClaim(layerID: 7) {
            case let .claimed(claim):
                exact = claim.admittedGraphs.flatMap {
                    $0.effects.map(\.key)
                } == [effect]
                    && claim.frameInputContract
                        .effectTextureProjectionSource
                        == .emittedOutputGeometry
                    && !claim.frameInputContract
                        .requiresInvertibleEffectTextureProjection
            case .rejected, .notMigrated:
                exact = false
            }
            results["claimCarriesGraphIdentityOnly"] = exact
        }

        do {
            let bridge = SceneResolvedMaterialRuntimeBridge(
                userPropertyDemands: [],
                systemProviderDemands: [],
                capabilities: makeCapabilities(layerIDs: [7, 8]),
                assets: .init(states: [:]),
                device: device
            )
            let key7 = effect(for: 7)
            let key8 = effect(for: 8)
            guard case let .claimed(claim7) = bridge.preflightClaim(layerID: 7),
                  case let .claimed(claim8) = bridge.preflightClaim(layerID: 8) else {
                fatalError("fixture capability claims unavailable")
            }
            results["uninstalledDispositionEvidenceIsNotInvoked"] =
                bridge.executionEvidenceSubjects(for: claim7).isEmpty
                && bridge.executionEvidenceSubjects(for: claim8).isEmpty
            bridge.installExecutionEvidence([
                .init(key: key7, family: "generic-framebuffer"),
            ])
            guard let fallback7 = bridge.executionEvidenceSubjects(
                for: claim7
            ).first else {
                fatalError("installed fixture disposition unavailable")
            }
            results["bridgeProjectsOnlyInstalledDispositionEvidence"] =
                fallback7.key == key7
                && fallback7.family == "generic-framebuffer"
                && bridge.executionEvidenceSubjects(for: claim8).isEmpty
            results["executionEvidenceOverridesFallbackFamily"] =
                bridge.executionEvidenceFamily(for: fallback7.key)
                    == "generic-framebuffer"
            results["missingExecutionEvidenceKeepsFallbackIsolated"] =
                bridge.executionEvidenceFamily(for: key8) == nil

            let passthroughBridge = SceneResolvedMaterialRuntimeBridge(
                userPropertyDemands: [],
                systemProviderDemands: [],
                capabilities: makeCapabilities(
                    layerIDs: [9],
                    visualFailureReasonByLayerID: [
                        9: "material-variant-envelope-frontend",
                    ]
                ),
                assets: .init(states: [:]),
                device: device
            )
            passthroughBridge.installExecutionEvidence([
                .init(
                    key: effect(for: 9),
                    family: "visual-failure-passthrough"
                ),
            ])
            if case let .claimed(passthroughClaim) = passthroughBridge
                .preflightClaim(layerID: 9),
               let passthroughSubject = passthroughBridge
                .executionEvidenceSubjects(for: passthroughClaim).first,
               case let .failed(reasonCode) = passthroughBridge
                .executionEvidenceOutcome(
                    for: passthroughSubject,
                    claim: passthroughClaim,
                    ticket: .init(
                        identity: 0,
                        epoch: 0,
                        finalTextureIdentity: ObjectIdentifier(device),
                        finalContent: .color(.resolved(.premultipliedAlpha)),
                        consumesExternalPrimaryDependency: false,
                        effectFailures: []
                    )
                ) {
                results["visualFailurePassthroughKeepsFailedTelemetry"] =
                    passthroughSubject.family == "visual-failure-passthrough"
                    && reasonCode == "effect-local-passthrough-"
                        + "material-variant-envelope-frontend"
            } else {
                results["visualFailurePassthroughKeepsFailedTelemetry"] = false
            }

            if case let .failed(reasonCode) = bridge.executionEvidenceOutcome(
                for: fallback7,
                claim: claim7,
                ticket: .init(
                    identity: 1,
                    epoch: 1,
                    finalTextureIdentity: ObjectIdentifier(device),
                    finalContent: .color(.resolved(.premultipliedAlpha)),
                    consumesExternalPrimaryDependency: false,
                    effectFailures: [.init(
                        layerID: key7.layerID,
                        effectIndex: key7.effectIndex,
                        descriptorID: key7.descriptorID,
                        reasonCode: "material-pass-preparation-library-compilation"
                    )]
                )
            ) {
                results["dynamicRendererPassthroughKeepsFailedTelemetry"] =
                    reasonCode == "effect-local-passthrough-"
                        + "material-pass-preparation-library-compilation"
            } else {
                results["dynamicRendererPassthroughKeepsFailedTelemetry"] = false
            }

            bridge.installExecutionEvidence([
                .init(key: key7, family: "generic-framebuffer"),
                .init(key: key7, family: "generic-framebuffer"),
                .init(key: key8, family: "second-family"),
            ])
            results["malformedExecutionEvidenceDropsOnlyInvalidKey"] =
                bridge.executionEvidenceFamily(for: key7) == nil
                && bridge.executionEvidenceFamily(for: key8) == "second-family"
                && bridge.executionEvidenceReportLines.contains {
                    $0.contains("issue: duplicate-key count=1")
                }

            bridge.installExecutionEvidence([
                .init(key: key7, family: "  "),
                .init(key: key8, family: "second-family"),
            ])
            results["emptyExecutionFamilyDropsOnlyInvalidKey"] =
                bridge.executionEvidenceFamily(for: key7) == nil
                && bridge.executionEvidenceFamily(for: key8) == "second-family"
                && bridge.executionEvidenceReportLines.contains {
                    $0.contains("issue: empty-family count=1")
                }
        }

    }

}
