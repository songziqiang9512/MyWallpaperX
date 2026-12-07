import Metal
import simd

nonisolated final class SceneSpotLightRuntime {
    nonisolated struct Frame {
        let dynamicValues: SceneDynamicSnapshot
        let viewProjection: simd_float4x4
        let mainPass: SceneMainPassEncoder
        let commandBuffer: MTLCommandBuffer

        init(
            frameContext: SceneFrameContext,
            cameraFrame: SceneParticleCameraFrame,
            mainPass: SceneMainPassEncoder,
            commandBuffer: MTLCommandBuffer
        ) {
            dynamicValues = frameContext.dynamicValues
            viewProjection = mainPass.rasterClipProjection(
                cameraFrame.viewProjection(usesPerspective: cameraFrame.defaultsToPerspective)
            )
            self.mainPass = mainPass
            self.commandBuffer = commandBuffer
        }
    }

    let plansByLayerID: [Int: SceneSpotLightPlan]
    private let pipeline: SceneSpotLightPipeline?
    private let telemetry = SceneGPUCompletionTelemetry(phase: "spot-light")

    init(
        descriptor: SceneRenderDescriptor,
        instantiatedSceneScriptTargets: Set<SceneDynamicTarget> = [],
        scriptSourceEvidence: [SceneScriptSourceEvidenceIR] = [],
        pipeline: @autoclosure () -> SceneSpotLightPipeline?
    ) {
        let plans = Dictionary(
            uniqueKeysWithValues: descriptor.layers.compactMap { layer in
                SceneSpotLightPlan(
                    layer: layer,
                    instantiatedSceneScriptTargets:
                        instantiatedSceneScriptTargets,
                    scriptSourceEvidence: scriptSourceEvidence
                ).map { (layer.id, $0) }
            }
        )
        let preparedPipeline = plans.isEmpty ? nil : pipeline()
        plansByLayerID = preparedPipeline == nil ? [:] : plans
        self.pipeline = preparedPipeline
    }

    @discardableResult
    func render(
        layerID: Int,
        worldFrame: @autoclosure () -> simd_float4x4?,
        frame: @autoclosure () -> Frame
    ) -> Bool {
        guard let plan = plansByLayerID[layerID], let pipeline else {
            telemetry.recordFailure(layerID: layerID)
            return false
        }
        let frame = frame()
        guard let worldFrame = worldFrame(),
              let encoder = frame.mainPass.encoder() else {
            telemetry.recordFailure(layerID: layerID)
            return false
        }
        let color = SceneDynamicLayerValues.color(
            layerID: layerID,
            authoredValue: [plan.color.x, plan.color.y, plan.color.z],
            snapshot: frame.dynamicValues
        )
        guard let intensity = SceneDynamicLayerValues.lightIntensity(
            layerID: layerID,
            authoredValue: plan.intensity,
            snapshot: frame.dynamicValues
        ) else {
            telemetry.recordFailure(layerID: layerID)
            return false
        }
        let encoded = pipeline.draw(
            plan: plan,
            color: color,
            intensity: intensity,
            alpha: SceneDynamicLayerValues.alpha(
                layerID: layerID,
                authoredValue: plan.alpha,
                snapshot: frame.dynamicValues
            ),
            worldFrame: worldFrame,
            viewProjection: frame.viewProjection,
            encoder: encoder
        )
#if DEBUG
        if encoded, let trace = frame.mainPass.compositionTrace, trace.isCompositionSelected {
            trace.recordComposition(.init(kind: "geometry", layerID: layerID,
                target: frame.mainPass.compositionTarget,
                details: ["geometryKind": "spotLight"]))
        }
#endif
        telemetry.record(layerID: layerID, encoded: encoded, on: frame.commandBuffer)
        return encoded
    }

    func reportLines(candidateCount: Int) -> [String] {
        [
            "spotLightCandidateCount: \(candidateCount)",
            "spotLightPlanCount: \(plansByLayerID.count)",
            "spotLightPlanLayerIDs: \(plansByLayerID.keys.sorted())",
        ]
    }
}
