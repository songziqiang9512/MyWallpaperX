import Foundation

nonisolated extension SceneMetalRenderer {
    /// Debug stage timings mirror the telemetry-gated stages of
    /// renderFrame; each is bypass-only accumulation with no control-flow
    /// effect. Formerly a local function of renderFrame; self-contained
    /// (no captures), so it lives as an instance method with identical
    /// call sites and behavior.
#if DEBUG
    @inline(__always) func hubStage(
        _ metric: ScenePerformanceMetric, _ start: TimeInterval
    ) {
        ScenePerformanceCounterHub.shared.add(
            metric, ScenePerformanceCounterHub.micros(since: start)
        )
    }
#endif
#if DEBUG
    func runtimeReportLines() -> [String] {
        let utilityLines = SceneUtilityLayerRuntimePlanner.reportLines(
            descriptor: renderDescriptor,
            resolvedMaterialLayerIDs:
                imageCompositor.resolvedMaterialRuntime?.executionLayerIDs ?? [],
            preparedNamedInputBindingsByConsumerLayerID:
                imageCompositor.resolvedMaterialRuntime?
                    .preparedNamedInputBindingsByConsumerLayerID ?? [:],
            propertyVisibilityOwnedLayerIDs:
                imageCompositor.resolvedMaterialRuntime?
                    .visibilityOwnedLayerIDs ?? []
        )
        let candidateCount = renderDescriptor.layers.filter {
            $0.contentKind == "spotLight"
        }.count
        let effectLines = effectExecutionTelemetry.preparedRuntimeReportLines
            + (imageCompositor.resolvedMaterialRuntime?.executionEvidenceReportLines ?? [])
        return SceneLayerVisibility.reportLines(in: renderDescriptor)
            + utilityLines + effectLines
            + (spotLightRuntime?.reportLines(candidateCount: candidateCount) ?? ["spotLightRuntime: disabled"])
    }
#endif

    var resolvedMaterialExecutionLayerIDs: Set<Int> {
        imageCompositor.resolvedMaterialRuntime?.executionLayerIDs ?? []
    }

#if DEBUG
    func debugPlacementSummary(for layer: SceneRenderDescriptor.Layer) -> String {
        SceneLayerPlacementSummary.make(
            layer: layer,
            worldFrame: worldFramesByLayerID[layer.id] ?? SceneMatrix.identity()
        )
    }
#endif

#if DEBUG
    func diagnostics() -> SceneMetalRendererDiagnostic {
        let layers = renderDescriptor.layers
        let imageCount = layers.filter(\.isImageRenderable).count
        let particleCount = layers.filter { $0.contentKind == "particle" }.count
        let textCount = layers.filter { $0.contentKind == "text" }.count
        let containerCount = layers.filter { $0.contentKind == "container" }.count
        let effectPassCount = layers.flatMap(\.effects).flatMap(\.passes).count

        var gaps = renderDescriptor.firstStageRendererGaps
        if effectPassCount > 0 {
            gaps.append("effect shader execution (\(effectPassCount) passes)")
        }
        if renderDescriptor.materialPasses.contains(where: { $0.shaderPath != nil }) {
            gaps.append("material shader compilation")
        }
        return SceneMetalRendererDiagnostic(
            imageLayerCount: imageCount,
            particleLayerCount: particleCount,
            textLayerCount: textCount,
            containerLayerCount: containerCount,
            effectPassCount: effectPassCount,
            materialPassCount: renderDescriptor.materialPasses.count,
            rendererGaps: gaps
        )
    }
#endif

}
