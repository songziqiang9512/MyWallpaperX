import Foundation
import Metal

nonisolated final class ScenePipelineSlot<Value>: @unchecked Sendable {
    nonisolated private enum State {
        case unresolved
        case resolved(Value?)
    }

    private let lock = NSLock()
    private let factory: () -> Value?
    private var state = State.unresolved

    init(factory: @escaping () -> Value?) {
        self.factory = factory
    }

    func resolve() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .resolved(let value):
            return value
        case .unresolved:
            let value = factory()
            state = .resolved(value)
            return value
        }
    }

    /// Reads an already-resolved value without invoking the factory. Resource
    /// telemetry must never compile a lazy pipeline merely to sample a gauge.
    func resolvedValue() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard case let .resolved(value) = state else { return nil }
        return value
    }
}

/// One launch owns one repository. Immutable Metal states are shared by every
/// surface. Required direct-draw state is prepared before activation; optional
/// effect states are resolved on demand.
nonisolated final class SceneImageEffectPipelineRepository {
    nonisolated struct PointVolume {
        let fourPoint: ScenePointVolumePipeline?
        let sixPoint: ScenePointVolumePipeline?

        var supportsBothOrders: Bool { fourPoint != nil && sixPoint != nil }

        func pipeline(for quality: SceneVolumeLightingQuality) -> ScenePointVolumePipeline? {
            switch quality {
            case .disabled: nil
            case .enabled: fourPoint
            case .ultra: sixPoint ?? fourPoint
            }
        }
    }

    let device: MTLDevice

    private let layerColorBlendStateSlot:
        ScenePipelineSlot<SceneLayerColorBlendPipelineState>
    private let spotLightSlot: ScenePipelineSlot<SceneSpotLightPipeline>
    private let pointVolumeSlot: ScenePipelineSlot<PointVolume>
    private let canvasPointVolumeSlot: ScenePipelineSlot<PointVolume>
    private let directDrawSlot: ScenePipelineSlot<SceneImageLayerPipeline>
    private let litImageLayerSlot: ScenePipelineSlot<SceneLitImageLayerPipeline>
    private let puppetAtlasLightingSlot: ScenePipelineSlot<SceneLitImageLayerPipeline>
    private let puppetReflectionSlot: ScenePipelineSlot<MTLRenderPipelineState>
    private let puppetAtlasReflectionSlot: ScenePipelineSlot<MTLRenderPipelineState>
    private let puppetClippingSlot: ScenePipelineSlot<MTLRenderPipelineState>

    init(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm, usesSixPointQuadrature: Bool = false) {
        self.device = device
        layerColorBlendStateSlot = .init {
            SceneLayerColorBlendPipelineState(device: device, pixelFormat: pixelFormat)
        }
        spotLightSlot = .init { SceneSpotLightPipeline(device: device, pixelFormat: pixelFormat) }
        func makePointVolumeSlot(usesDepth: Bool) -> ScenePipelineSlot<PointVolume> {
            .init {
                guard let library = device.makeDefaultLibrary() else { return nil }
                func makePipeline(sixPoint: Bool) -> ScenePointVolumePipeline? {
                    ScenePointVolumePipeline(device: device, library: library, pixelFormat: pixelFormat,
                        usesSixPointQuadrature: sixPoint, usesDepth: usesDepth)
                }
                let preferred = makePipeline(sixPoint: usesSixPointQuadrature)
                if usesSixPointQuadrature {
                    return PointVolume(fourPoint: makePipeline(sixPoint: false), sixPoint: preferred)
                }
                guard let preferred else { return nil }
                return PointVolume(fourPoint: preferred, sixPoint: makePipeline(sixPoint: true))
            }
        }
        pointVolumeSlot = makePointVolumeSlot(usesDepth: true)
        canvasPointVolumeSlot = makePointVolumeSlot(usesDepth: false)
        directDrawSlot = .init {
            SceneImageLayerPipeline(device: device, pixelFormat: pixelFormat, blendMode: .alphaWeightedAdditive)
        }
        litImageLayerSlot = .init {
            SceneLitImageLayerPipeline(device: device, pixelFormat: pixelFormat)
        }
        puppetAtlasLightingSlot = .init {
            SceneLitImageLayerPipeline(device: device, pixelFormat: pixelFormat, puppetAtlas: true)
        }
        puppetReflectionSlot = .init {
            SceneImageLayerPipeline.preparePuppetReflection(device: device, pixelFormat: pixelFormat)
        }
        puppetAtlasReflectionSlot = .init {
            SceneImageLayerPipeline.preparePuppetReflection(device: device, pixelFormat: pixelFormat, atlas: true)
        }
        puppetClippingSlot = .init { ScenePuppetClipping.makePipeline(device: device) }
    }

    func layerColorBlendState() -> SceneLayerColorBlendPipelineState? {
        layerColorBlendStateSlot.resolve()
    }

    func spotLight() -> SceneSpotLightPipeline? { spotLightSlot.resolve() }
    func pointVolume(usesDepth: Bool = true) -> PointVolume? {
        (usesDepth ? pointVolumeSlot : canvasPointVolumeSlot).resolve()
    }

    /// Preparation is launch-only. Frame consumers never invoke a PSO factory.
    func prepareLitImageLayer() -> Bool { litImageLayerSlot.resolve() != nil }
    var litImageLayer: SceneLitImageLayerPipeline? { litImageLayerSlot.resolvedValue() }

    func preparePuppetAtlasLighting() { _ = puppetAtlasLightingSlot.resolve() }
    var puppetAtlasLighting: SceneLitImageLayerPipeline? { puppetAtlasLightingSlot.resolvedValue() }

    func preparePuppetReflection() { _ = puppetReflectionSlot.resolve() }
    var puppetReflection: MTLRenderPipelineState? { puppetReflectionSlot.resolvedValue() }

    func preparePuppetAtlasReflection() { _ = puppetAtlasReflectionSlot.resolve() }
    var puppetAtlasReflection: MTLRenderPipelineState? { puppetAtlasReflectionSlot.resolvedValue() }

    func preparePuppetClipping() -> Bool { puppetClippingSlot.resolve() != nil }
    var puppetClipping: MTLRenderPipelineState? { puppetClippingSlot.resolvedValue() }

    /// Independent quad assets emit light over the existing composition.
    /// Resolve at launch; ordinary frames may only read the prepared state.
    func prepareDirectDraw() -> Bool { directDrawSlot.resolve() != nil }
    var directDraw: SceneImageLayerPipeline? { directDrawSlot.resolvedValue() }
}
