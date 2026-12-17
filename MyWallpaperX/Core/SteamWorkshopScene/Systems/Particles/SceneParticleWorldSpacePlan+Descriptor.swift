import Foundation
import simd

nonisolated extension SceneRenderDescriptor {
    func particleControlPointForceEnvironment(
        for layer: Layer, definition: SceneParticleDefinition
    ) -> SceneParticleControlPointForceEnvironment {
        let distance = camera.authoredOrthographicProjectionActive.map { $0 ? 512.0 : 5.0 }
        let worldSource = camera.authoredOrthographicProjectionActive == true
            && camera.orthoWidth.map({ $0.isFinite && $0 > 0 }) == true
            && camera.orthoHeight.map({ $0.isFinite && $0 > 0 }) == true
            && layer.parentID == nil && layer.attachmentName == nil
            && layer.parentAttachmentBindFrame == nil && layer.childLayerIDs.isEmpty
            && !layers.contains(where: { $0.parentID == layer.id })
            && layer.usesPerspective != true && !definition.flags.isWorldSpace
            && !definition.flags.usesPerspective && definition.children.isEmpty
        return .init(defaultMaximumDistance: distance, allowsWorldSource: worldSource)
    }

    /// Prepared reference and initial typed source, before simulator prewarm.
    func particleRootWorldTranslations(
        candidates: [Layer], layersByID: [Int: Layer],
        authoredFrames: () -> [Int: simd_float4x4], initialFrames: () -> [Int: simd_float4x4]
    ) -> [Int: (plan: SceneParticleRootWorldTranslationPlan, frame: SceneParticleWorldSpaceFrame)] {
        guard let width = camera.orthoWidth, let height = camera.orthoHeight,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return [:] }
        let candidates = candidates.filter { layer in
            var current: Layer? = layer
            var visited: Set<Int> = []
            var hasOriginWriter = false
            while let member = current {
                guard visited.insert(member.id).inserted,
                      member.attachmentName == nil, member.parentAttachmentBindFrame == nil,
                      member.usesPerspective != true,
                      !member.hasTransformWriter(.angles), !member.hasTransformWriter(.scale),
                      !member.timelineDiagnostics.contains(where: { $0.hasPrefix("origin:") })
                else { return false }
                hasOriginWriter = hasOriginWriter || member.hasTransformWriter(.origin)
                guard let parentID = member.parentID else { return hasOriginWriter }
                guard let parent = layersByID[parentID] else { return false }
                current = parent
            }
            return false
        }
        guard !candidates.isEmpty else { return [:] }
        let reference = authoredFrames()
        let current = initialFrames()
        return Dictionary(uniqueKeysWithValues: candidates.compactMap { layer
            -> (Int, (plan: SceneParticleRootWorldTranslationPlan, frame: SceneParticleWorldSpaceFrame))? in
            guard let source = reference[layer.id], let live = current[layer.id],
                  let plan = SceneParticleRootWorldTranslationPlan(referenceWorldFrame: source),
                  let frame = plan.frame(currentWorldFrame: live) else { return nil }
            return (layer.id, (plan: plan, frame: frame))
        })
    }

    /// Eligible world-space layer -> its full ancestor-chain member set.
    func staticParticleWorldSpaceChains(candidates: Set<Int>, layersByID: [Int: Layer])
        -> [Int: Set<Int>] {
        // Camera parallax remains a draw-time translation of existing particles.
        SceneParticleStaticWorldSpacePlan.chainMembership(candidates: candidates) { id in
            layersByID[id].map { layer in
                .init(id: id, parentID: layer.parentID, hasAuthoredTransformMotion: layer.hasAuthoredTransformMotion)
            }
        }
    }
}

nonisolated extension SceneRenderDescriptor.Layer {
    func hasTransformWriter(_ host: SceneDocument.SceneObjectTimeline.Host) -> Bool {
        let script: Bool
        switch host {
        case .origin: script = originHasScript == true
        case .angles: script = anglesHasScript == true
        case .scale: script = scaleHasScript == true
        default: script = false
        }
        return script || timelines.contains { $0.host == host }
            || timelineDiagnostics.contains { $0.hasPrefix("\(host.rawValue):") }
    }

    var hasAuthoredTransformMotion: Bool {
        // Only declared transform writers make the chain dynamic: scripted
        // transform field wrappers plus transform-host timelines. Value
        // scripts (color/alpha/visibility pumps) do not move the layer.
        hasTransformWriter(.origin) || hasTransformWriter(.angles) || hasTransformWriter(.scale)
    }
}
