#if DEBUG
import Foundation

nonisolated extension SceneMetalRenderer {
    @inline(__always) func hubStage(
        _ metric: ScenePerformanceMetric, _ start: TimeInterval
    ) {
        ScenePerformanceCounterHub.shared.add(
            metric, ScenePerformanceCounterHub.micros(since: start)
        )
    }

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

    func debugPlacementSummary(for layer: SceneRenderDescriptor.Layer) -> String {
        SceneLayerPlacementSummary.make(
            layer: layer,
            worldFrame: worldFramesByLayerID[layer.id] ?? SceneMatrix.identity()
        )
    }
}
#endif
