import Metal
import simd

nonisolated struct SceneParticleRendererPlan {
    let index: Int
    let renderer: SceneParticleRenderer
    let trail: SceneParticleTrailRenderPlan?
    let rope: SceneParticleRopePlan?
    let ropeTrail: SceneParticleRopeTrailPlan?
    let snapshotPolicy: SceneParticleStepSnapshotPolicy?

    init(index: Int, renderer: SceneParticleRenderer,
         trail: SceneParticleTrailRenderPlan?, rope: SceneParticleRopePlan?,
         ropeTrail: SceneParticleRopeTrailPlan?) {
        self.index = index
        self.renderer = renderer
        self.trail = trail
        self.rope = rope
        self.ropeTrail = ropeTrail
        snapshotPolicy = ropeTrail?.stepSnapshotPolicy
    }
}

/// Renderer-owned atlas plus preclassified author playback facts.
nonisolated struct SceneParticlePreparedSpriteFrames {
    let animation: SceneSpriteAnimation
    let mode: SceneParticleSpriteAnimationMode
    let sequenceMultiplier: Float
    let blendsFrames: Bool

    init(animation: SceneSpriteAnimation, definition: SceneParticleDefinition) {
        self.animation = animation
        mode = SceneParticleSpriteAnimationMode(authoredValue: definition.animationMode)
        sequenceMultiplier = Float(definition.sequenceMultiplier ?? 1)
        blendsFrames = mode == .sequence && !definition.flags.disablesFrameBlending
    }
}

nonisolated struct SceneParticlePreparedRenderer {
    let index: Int
    let trail: SceneParticleTrailRenderPlan?
    let rope: SceneParticleRopePlan?
    let ropeTrail: SceneParticleRopeTrailPlan?
    let snapshotPolicy: SceneParticleStepSnapshotPolicy?
    var texture: MTLTexture
    var colorUVScale: SIMD2<Float>
    let colorSampling: SceneParticleTextureSampling
    var ordinaryTextureUse: SceneTextureUse.Binding?
    let usesAutomaticColor: Bool
    let refraction: SceneParticleRefractionBinding?
    var renderState: SceneParticlePipelineRenderState
    let spriteFrames: SceneParticlePreparedSpriteFrames?
    let staticSpriteAspect: Float
    let orientation: SceneParticleOrientation
    let orientationAxis: SIMD3<Float>?
    let usesPerspective: Bool
    let usesSceneCamera: Bool
    var ignoresNativeSceneDepthWrite = false
#if DEBUG
    var debugRendererComponentIndex: Int? = nil
    var debugRendererKind: String? = nil
#endif

    nonisolated private struct TextureView {
        let texture: MTLTexture
        let animation: SceneSpriteAnimation?
        let staticAspect: Float
        let uvScale: SIMD2<Float>
        let sampling: SceneParticleTextureSampling
        let refraction: SceneParticleRefractionBinding?
        let ordinaryTextureUse: SceneTextureUse.Binding?
    }

    static func prepare(
        plans: [SceneParticleRendererPlan],
        asset: SceneParticleAsset,
        rootUsesWorldSpace: Bool,
        textureLoader: SceneTextureLoader,
        builtInTextureRegistry: SceneParticleBuiltInTextureRegistry,
        device: MTLDevice,
        colorMipSelection: SceneOrdinaryImageMipSelection? = nil,
        automaticColor: SceneParticleAutomaticColor? = nil,
        onFailure: (Int, String) -> Void = { _, _ in }
    ) -> [SceneParticlePreparedRenderer] {
        guard let source = asset.textureSource, let state = asset.pipelineState else { return [] }
        var views: [Bool: TextureView] = [:]
        let ordinarySprite = (colorMipSelection != nil || automaticColor != nil)
            && asset.refraction == nil && !state.depthWriteEnabled
            && (state.blendMode == .translucent || state.blendMode == .additive)
            && plans.allSatisfy({ $0.renderer.kind == .sprite })
            && SceneParticlePipelineRenderStateCompiler.supportsOrdinaryMaterialProfile(asset.materialPass)
        let spriteColorSelection = ordinarySprite ? colorMipSelection : nil
        let automaticColor = ordinarySprite ? automaticColor : nil
        if let automaticColor, case .file = source {
            views[false] = TextureView(texture: automaticColor.texture, animation: nil,
                staticAspect: automaticColor.authoredAspect, uvScale: automaticColor.uvScale,
                sampling: automaticColor.sampling, refraction: nil, ordinaryTextureUse: automaticColor.ordinaryTextureUse)
        }
        let usesAutomaticColor = views[false] != nil
        let modes = Set(plans.map { $0.rope != nil && asset.refraction == nil })
        for whole in [false, true] where modes.contains(whole) && views[whole] == nil {
            do {
                if let declaration = asset.refraction {
                    guard let loaded = try SceneParticleRefractionTextureLoader.load(
                        colorSource: source, declaration: declaration,
                        textureLoader: textureLoader, device: device
                    ) else {
                        for plan in plans { onFailure(plan.index, "textureProfileUnsupported") }
                        continue
                    }
                    views[whole] = TextureView(
                        texture: loaded.color, animation: loaded.colorAnimation,
                        staticAspect: loaded.staticSpriteAspect, uvScale: loaded.colorUVScale,
                        sampling: loaded.colorSampling, refraction: loaded.binding, ordinaryTextureUse: nil
                    )
                } else if let loaded = try SceneParticleChildTemplateSupport.loadTexture(
                    source, textureLoader: textureLoader,
                    builtInTextureRegistry: builtInTextureRegistry,
                    device: device, usesWholeImage: whole, colorMipSelection: spriteColorSelection
                ) {
                    views[whole] = TextureView(
                        texture: loaded.texture, animation: loaded.animation,
                        staticAspect: loaded.staticAspect, uvScale: loaded.uvScale,
                        sampling: loaded.sampling, refraction: nil, ordinaryTextureUse: loaded.ordinaryTextureUse
                    )
                } else {
                    for plan in plans where (plan.rope != nil) == whole {
                        onFailure(plan.index, "particleColorTexturePreparationFailed")
                    }
                }
            } catch {
                for plan in plans where (plan.rope != nil && asset.refraction == nil) == whole {
                    onFailure(plan.index, "resourceReadFailed:\(error)")
                }
            }
        }
        return plans.compactMap { plan in
            guard let view = views[plan.rope != nil && asset.refraction == nil] else { return nil }
            if view.animation != nil, plan.rope != nil || plan.ropeTrail != nil {
                onFailure(plan.index, plan.rope != nil ? "rope:animatedTexture" : "ropetrail:animatedTexture")
                return nil
            }
            let orientation = SceneParticleOrientation(
                authoredValue: plan.renderer.orientation, isWorldSpace: plan.renderer.isWorldSpace
            )
            let usesSceneCamera = SceneParticlePipelineRenderStateCompiler.usesSceneCamera(
                renderer: plan.renderer, materialPass: asset.materialPass
            )
            let physicalUVScale = SIMD2<Float>(repeating: 1)
            let usesPhysicalSprite = plan.renderer.kind == .sprite && view.refraction == nil
                && view.animation == nil && view.uvScale != physicalUVScale
            var output = SceneParticlePreparedRenderer(
                index: plan.index, trail: plan.trail, rope: plan.rope,
                ropeTrail: plan.ropeTrail, snapshotPolicy: plan.snapshotPolicy,
                texture: view.texture, colorUVScale: usesPhysicalSprite ? physicalUVScale : view.uvScale,
                colorSampling: view.sampling, ordinaryTextureUse: view.ordinaryTextureUse,
                usesAutomaticColor: usesAutomaticColor, refraction: view.refraction,
                renderState: state,
                spriteFrames: view.animation.map {
                    SceneParticlePreparedSpriteFrames(animation: $0, definition: asset.definition)
                },
                staticSpriteAspect: usesPhysicalSprite
                    ? Float(view.texture.width) / Float(view.texture.height) : view.staticAspect,
                orientation: rootUsesWorldSpace && usesSceneCamera && orientation == .screen
                    ? .worldScreen : orientation,
                orientationAxis: plan.renderer.axis.map {
                    SceneParticleSimulationMath.vector($0, fallback: SIMD3(0, 0, 1)).particleFloatValue
                },
                usesPerspective: asset.definition.flags.usesPerspective,
                usesSceneCamera: usesSceneCamera
            )
#if DEBUG
            if let sources = asset.definition.componentObservationSources {
                output.debugRendererComponentIndex = sources["renderer"]?[plan.index].componentIndex
                output.debugRendererKind = asset.definition.rendererWasImplicit ? "sprite"
                    : sources["renderer"]?[plan.index].kind
            }
#endif
            return output
        }
    }

    func drawBatch(
        layerID: Int, particlePath: String, childTemplateIndex: Int?,
        instances: [SceneParticleGPUInstance],
        referenceWorldFrame: simd_float4x4? = nil, sizeIsWorldSpace: Bool,
        spriteYScale: Float = 1
    ) -> SceneParticleDrawBatch {
        var batch = SceneParticleDrawBatch(
            layerID: layerID, particlePath: particlePath, texture: texture,
            colorUVScale: colorUVScale, colorSampling: colorSampling,
            refraction: refraction, renderState: renderState,
            childTemplateIndex: childTemplateIndex, instances: instances,
            orientation: orientation, orientationAxis: orientationAxis,
            usesPerspective: usesPerspective, rendererIndex: index,
            usesSceneCamera: usesSceneCamera,
            usesPerspectiveTrailEye: trail != nil && usesPerspective
                && orientation == .screen && !sizeIsWorldSpace && childTemplateIndex == nil,
            inheritsNativeSceneCamera: ropeTrail != nil,
            referenceWorldFrame: referenceWorldFrame, sizeIsWorldSpace: sizeIsWorldSpace,
            spriteYScale: spriteYScale, ignoresNativeSceneDepthWrite: ignoresNativeSceneDepthWrite,
            ordinaryTextureUse: ordinaryTextureUse, usesAutomaticColor: usesAutomaticColor
        )
#if DEBUG
        batch.debugRendererComponentIndex = debugRendererComponentIndex
        batch.debugRendererKind = debugRendererKind
#endif
        return batch
    }
}

nonisolated struct SceneParticleRootRendererOutput {
    var renderer: SceneParticlePreparedRenderer
    var instances: [SceneParticleGPUInstance] = []
    var ropeTrailHistory: SceneParticleRopeTrailHistory?
}

/// Optional root draw owned by a particle layer. A stock particle definition may
/// be a child-system container and therefore have no root renderer at all.
/// Such a container must not manufacture a sprite draw or a root simulator.
nonisolated struct SceneParticleRootRenderRuntime {
    let definition: SceneParticleDefinition
    let collisionBoundsExtent: SIMD2<Float>?
    /// Prepared once with the definition graph; coordinates remain frame-varying.
    let pointerControlPointIdentities: [Int]
    var simulator: SceneParticleSimulator
    var outputs: [SceneParticleRootRendererOutput]

    mutating func replaceAutomaticColor(_ color: SceneParticleAutomaticColor) -> Bool {
        var changed = false
        for index in outputs.indices where outputs[index].renderer.usesAutomaticColor {
            guard outputs[index].renderer.texture !== color.texture
                    || outputs[index].renderer.ordinaryTextureUse != color.ordinaryTextureUse else { continue }
            outputs[index].renderer.texture = color.texture
            outputs[index].renderer.colorUVScale = color.uvScale
            outputs[index].renderer.ordinaryTextureUse = color.ordinaryTextureUse
            changed = true
        }
        return changed
    }

    mutating func clearOutputs(keepingCapacity: Bool = true) {
        for index in outputs.indices {
            outputs[index].instances.removeAll(keepingCapacity: keepingCapacity)
            outputs[index].ropeTrailHistory?.clear(keepingCapacity: keepingCapacity)
        }
    }

    /// Only remap the changed span of the stable local-Z permutation. When it
    /// covers most of the array, replacing the whole buffer avoids a second copy.
    static func translucentOrder(for instances: [SceneParticleGPUInstance]) -> ArraySlice<Int>? {
        guard instances.count >= 256 else { return nil }
        // Planar sprites often share Z, and some already arrive in draw order.
        // An unordered pair (including NaN) keeps the original comparator path.
        var nextZ = instances[instances.count - 1].positionAndSize.z
        var index = instances.count - 1
        while index > 0 {
            let z = instances[index - 1].positionAndSize.z
            if !(z <= nextZ) { break }
            nextZ = z
            index -= 1
        }
        guard index > 0 else { return nil }
        let order = instances.indices.sorted { lhs, rhs in
            let lhsZ = instances[lhs].positionAndSize.z
            let rhsZ = instances[rhs].positionAndSize.z
            return lhsZ == rhsZ ? lhs < rhs : lhsZ < rhsZ
        }
        guard let first = order.indices.first(where: { order[$0] != $0 }),
              let last = order.indices.last(where: { order[$0] != $0 }) else { return nil }
        let changed = order[first...last]
        return changed.count <= order.count / 2 ? changed : order[...]
    }

    mutating func rebuildInstances(worldFrame: simd_float4x4?) {
        let worldBasis: simd_double3x3?
        if definition.flags.isWorldSpace, outputs.contains(where: { $0.renderer.trail != nil }) {
            let frame = worldFrame ?? matrix_identity_float4x4
            func axis(_ column: SIMD4<Float>) -> SIMD3<Double> {
                SIMD3(Double(column.x), Double(column.y), Double(column.z))
            }
            // Match particleLayerModel's Y-up particle basis.
            worldBasis = simd_double3x3(columns: (
                axis(frame.columns.0), -axis(frame.columns.1), axis(frame.columns.2)
            ))
        } else {
            worldBasis = nil
        }
        let streams = simulator.consumeStepSnapshots()
        var spriteParticles: ArraySlice<SceneParticleState>?
        for index in outputs.indices {
            let renderer = outputs[index].renderer
            if let rope = renderer.rope {
                outputs[index].instances = rope.instances(
                    particles: simulator.particles.liveParticles, layerAlpha: 1,
                    simulationTime: simulator.simulationTime
                )
                continue
            }
            if let instances = outputs[index].ropeTrailHistory?.advance(
                snapshots: renderer.snapshotPolicy.flatMap { streams[$0] } ?? [],
                currentParticles: simulator.particles.liveParticles, layerAlpha: 1
            ) {
                outputs[index].instances = instances
                continue
            }
            if spriteParticles == nil { spriteParticles = simulator.renderParticlesForCurrentAdvance() }
            let particles = spriteParticles ?? []
            outputs[index].instances.removeAll(keepingCapacity: true)
            outputs[index].instances.reserveCapacity(particles.count)
            for particle in particles {
                let frames = SceneParticleRuntime.spriteFrames(
                    sprite: renderer.spriteFrames, staticAspect: renderer.staticSpriteAspect,
                    particleID: particle.id,
                    age: Float(particle.age), lifetime: Float(particle.lifetime)
                )
                let trail = renderer.trail?.geometry(
                    for: worldBasis.map { $0 * particle.velocity } ?? particle.velocity
                )
                outputs[index].instances.append(SceneParticleGPUInstance(
                    position: particle.position.particleFloatValue, size: Float(particle.size),
                    rotation: particle.rotation.particleFloatValue, color: particle.color.particleFloatValue,
                    alpha: Float(particle.alpha),
                    velocity: trail?.direction ?? particle.velocity.particleFloatValue,
                    trailStretch: trail?.stretch,
                    usesWorldTrailDirection: worldBasis != nil && trail != nil,
                    currentFrame: frames.current.orientedForTrail(renderer.trail != nil),
                    nextFrame: frames.next?.orientedForTrail(renderer.trail != nil),
                    currentFrameAspect: frames.currentAspect,
                    nextFrameAspect: frames.nextAspect, frameMix: frames.mix
                ))
            }
            if renderer.renderState.blendMode == .translucent,
               let order = Self.translucentOrder(for: outputs[index].instances) {
                let instances = outputs[index].instances
                let reordered = order.map { instances[$0] }
                if order.count == instances.count {
                    outputs[index].instances = reordered
                } else {
                    outputs[index].instances.replaceSubrange(order.indices, with: reordered)
                }
            }
        }
    }
}

/// Per-layer mutable particle state owned by one SceneParticleRuntime launch.
/// Root draw state and child-system state are separate official lifecycles: a
/// layer may own both, or a strict child-only container may own only the latter.
nonisolated struct SceneParticleLayerRuntime {
    let layerID: Int
    let particlePath: String
    let definition: SceneParticleDefinition
    var rootRender: SceneParticleRootRenderRuntime?
    var childRuntime: SceneParticleChildRuntime?
    var wasVisible: Bool? = nil
}
