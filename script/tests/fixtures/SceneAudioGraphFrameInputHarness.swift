import Foundation

// The extracted renderer and graph functions run on inputs that do not
// require a GPU, an AppKit screen, or a system-capture permission dialog.
struct SceneAuthoredShaderLightingInputs { static let unavailable = Self() }
struct SceneAudioSpectrumSnapshot {
    let left: [Float]
    let right: [Float]
    let left32: [Float]
    let right32: [Float]
    let left64: [Float]
    let right64: [Float]
    let generation: UInt64
}
struct SceneDynamicSnapshot { let generation: UInt64; let frameIndex: UInt64 }
struct SceneSurfacePointerState { let isPrimaryButtonDown: Bool }
struct SceneFrameContext {
    let frameIndex: UInt64
    let dynamicValues: SceneDynamicSnapshot
    let audioSpectrum: SceneAudioSpectrumSnapshot
    let screenSize = CGSize(width: 320, height: 120)
    let sceneTime = 3.0
    let wallDate = Date(timeIntervalSince1970: 0)
    let frameTime = 0.016
    let pointerCurrent = SIMD2<Float>(1, 2)
    let pointerPrevious = SIMD2<Float>(3, 4)
    let pointer = SceneSurfacePointerState(isPrimaryButtonDown: true)
    let allowsMouseParallax = true
    let cameraParallaxPosition = SIMD2<Float>(1, 2)
    let cameraParallaxMouseInfluence: Float = 1
    var timing: UInt64 { frameIndex }
}
struct SceneResolvedMaterialFailure: Error {
    enum Phase { case invariant }
    enum Code { case frameSnapshotMismatch }
    let phase: Phase
    let code: Code
}
/* SPECTRUM_INPUT */
/* AUTHORED_FRAME */
/* AUTHORED_PROJECTION */
/* RESOLVED_FRAME */

struct MTLTexture {}
enum SceneTextureProviderState { case unavailable }
typealias SceneUserPropertyTextureIdentity = String
enum SceneFixtureProviderIdentity { case system(String) }
struct SceneBaseImageTextureSnapshot {
    let textures: [Int: MTLTexture] = [:]
    let explicitLayerSources: [Int: MTLTexture] = [:]
}
struct SceneMediaThumbnailTextureStore {
    struct Snapshot { let providerStates: [String: SceneTextureProviderState] = [:] }
}
struct SceneFrameTextureRegistrySnapshot { let frameIndex: UInt64 }
final class TextureRegistry {
    var current: UInt64 = 0
    func beginFrame(frameIndex: UInt64, layerSources: [Int: MTLTexture],
                    explicitLayerSources: [Int: MTLTexture], assetStates: [String: SceneTextureProviderState],
                    userPropertyTextures: [String: MTLTexture], userPropertyStates: [String: SceneTextureProviderState],
                    systemProviderStates: [String: SceneTextureProviderState]) {
        current = frameIndex
    }
    func set(_ state: SceneTextureProviderState, for identity: SceneFixtureProviderIdentity) {}
    func snapshot() -> SceneFrameTextureRegistrySnapshot { .init(frameIndex: current) }
}
struct ProviderBindings { let orderedSystemProviderDemands: [String] = [] }
struct StockNoise { let states: [String: SceneTextureProviderState] = [:] }

final class SubmissionFixture {
    private(set) var frames: [SceneResolvedMaterialFrameSnapshot] = []
    func beginFrame(textureSnapshot: SceneFrameTextureRegistrySnapshot,
                    dynamicSnapshot: SceneDynamicSnapshot, frameInputs: SceneAuthoredShaderFrameInputs) {
        if case let .success(value) = SceneResolvedMaterialFrameSnapshot.validated(
            textureSnapshot: textureSnapshot, dynamicSnapshot: dynamicSnapshot, frameInputs: frameInputs) {
            frames.append(value)
        }
    }
}
final class Runtime {
    let submissions = SubmissionFixture()
    /* RUNTIME_FRAME */
}
final class Compositor {
    let resolvedMaterialRuntime: Runtime? = Runtime()
    func resolvedMaterialAssetStates(timing: UInt64,
                                     dynamicValues: SceneDynamicSnapshot) -> [String: SceneTextureProviderState] { [:] }
    func resolvedMaterialSystemProviderBlocks(
        _ states: [String: SceneTextureProviderState]
    ) -> [String: SceneTextureProviderState] { [:] }
    /* COMPOSITION_FRAME */
}
final class Renderer {
    let imageCompositor = Compositor()
    let textureRegistry = TextureRegistry()
    let stockNoiseTextures = StockNoise()
    let baseMaterialProviderBindings = ProviderBindings()
    /* TEXTURE_FRAME */
}

@main enum Harness {
    static func main() {
        func band(_ width: Int, _ offset: Float) -> [Float] {
            (0..<width).map { Float($0) + offset }
        }
        let left = Renderer(), right = Renderer()
        for index: UInt64 in 1...9 {
            let s = SceneAudioSpectrumSnapshot(left: band(16, 0.5), right: band(16, 1.5),
                left32: band(32, 2.5), right32: band(32, 3.5),
                left64: band(64, 4.5), right64: band(64, 5.5), generation: index * 3)
            let context = SceneFrameContext(frameIndex: index, dynamicValues: .init(generation: 23, frameIndex: index),
                audioSpectrum: s)
            for renderer in [left, right] {
                renderer.beginTextureFrame(.init(), [:], [:], .init(), context, lighting: .unavailable)
                let frames = renderer.imageCompositor.resolvedMaterialRuntime!.submissions.frames
                let f = frames.last!, observed = f.audioSpectrum
                precondition(frames.count == Int(index) && f.frameIndex == index && f.dynamicGeneration == 23)
                precondition(observed.generation == s.generation && observed.left16 == s.left && observed.right16 == s.right
                    && observed.left32 == s.left32 && observed.right32 == s.right32
                    && observed.left64 == s.left64 && observed.right64 == s.right64)
            }
        }
        let broken = SceneFrameContext(frameIndex: 10, dynamicValues: .init(generation: 23, frameIndex: 9),
            audioSpectrum: .init(left: [], right: [], left32: [], right32: [], left64: [], right64: [], generation: 30))
        left.beginTextureFrame(.init(), [:], [:], .init(), broken, lighting: .unavailable)
        precondition(left.imageCompositor.resolvedMaterialRuntime!.submissions.frames.count == 9)
        print("audio-graph-frame-input-ok")
    }
}
