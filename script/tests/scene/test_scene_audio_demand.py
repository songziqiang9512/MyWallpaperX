#!/usr/bin/env python3
"""Scene 频谱采集需求与当前进程声源范围门。

采集需求必须由「执行目录里是否真的存在 audio consumer」决定，而不是 project 的
`supportsaudioprocessing` 声明——45 样本中后者为 true 的 12 个与真正带 audio
声明的样本互有出入，按它采集会让没有任何 consumer 的壁纸也占用系统音频权限。
已准入的 Sound 只是声源，不是频谱 consumer；只有 consumer 真值与 Sound binding
同时存在时，采集范围才包含当前进程输出。
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
DEMAND_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+AudioDemand.swift"
HOST_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
HOST_ACTIVATION_SOURCE = HOST_SOURCE.with_name("SceneDesktopWallpaperHost+Activation.swift")
AUDIO_SPECTRUM_SOURCE = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Media/SceneAudioSpectrum.swift"
FRAME_DRIVER_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift"
)
TEXTURE_FRAME_SOURCE = SCENE_ROOT / "Rendering/Frame/SceneMetalRenderer+TextureFrame.swift"
COMPOSITION_SOURCE = SCENE_ROOT / "Rendering/Composition/SceneResolvedMaterialGraphComposition.swift"
RUNTIME_SOURCE = SCENE_ROOT / "Rendering/Graph/SceneResolvedMaterialRuntimeBridge.swift"
AUTHORED_FRAME_SOURCE = SCENE_ROOT / "Rendering/Bindings/SceneAuthoredShaderFrameInputs.swift"
FRAME_INPUT_PROJECTION = AUTHORED_FRAME_SOURCE.with_name("SceneAuthoredShaderFrameInputs+FrameContext.swift")
RESOLVED_FRAME_SOURCE = SCENE_ROOT / "Compilation/Material/SceneResolvedMaterialProgramFinalizer.swift"


def swift_body(source: str, signature: str) -> str:
    signature_start = source.index(signature)
    body_start = source.index("{", signature_start)
    depth = 0
    for position in range(body_start, len(source)):
        character = source[position]
        if character == "{":
            depth += 1
        elif character == "}":
            depth -= 1
            if depth == 0:
                return source[body_start + 1:position]
    raise AssertionError(f"unterminated Swift body: {signature}")


class SceneAudioDemandWiringTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_compiled_activation_demand_transitions_are_atomic(self) -> None:
        """Run the production host demand helper through rebuild transitions."""
        harness = r'''
import Foundation

struct SceneResolvedMaterialExecutionCapabilityCatalog {
    let audioConsumerLayerIDs: Set<Int>
}

final class StubDomain { var systemInputConsumersChanged = false }
final class StubScriptProgram {
    var hasAudioConsumers: Bool
    var disabledTargets: Set<Int> = []
    var systemInputConsumersChanged = false
    let domain: StubDomain? = StubDomain()
    init(hasAudioConsumers: Bool) { self.hasAudioConsumers = hasAudioConsumers }
    func hasAudioConsumers(excludingTargets: Set<Int>) -> Bool { hasAudioConsumers }
}
struct SceneRenderDescriptor {
    struct Layer { let id: Int; let imagePath: String? }
    var layers: [Layer] = []
}
struct SceneScriptLayerTopologySnapshot {
    var destroyedAuthoredLayerIDs: Set<Int> = []
    var dynamicLayers: [SceneRenderDescriptor.Layer] = []
}
final class StubTopology {
    var current = SceneScriptLayerTopologySnapshot()
    func snapshot() -> SceneScriptLayerTopologySnapshot { current }
}
final class StubSourceRuntime {
    struct Material {
        let hasAudioSpectrumConsumer: Bool
        var sharedModelPath: String? = nil
        var scriptModelPath: String? = nil
        var requiresSceneEnvironment = false
        var directLightSlots = (point: 0, spot: 0)
    }
    typealias PreparedSourceMaterial = Material
    struct SourceMaterialConsumer { let layerID: Int; let prototypeLayerID: Int }
    SOURCE_MATERIAL_STORAGE
    private(set) var sourceMaterialPrototypeByModel: [String: Int] = [:]
    private(set) var hasSourceMaterialSceneEnvironmentConsumer = false
    private(set) var sourceDirectLightSlots = (point: 0, spot: 0)
    SOURCE_MATERIAL_CONSUMER
}
struct StubCompositor { let resolvedMaterialRuntime: StubSourceRuntime? }
struct StubRenderer { let imageCompositor: StubCompositor }
struct StubView { let renderer: StubRenderer }
struct StubParticle { let hasAudioConsumer: Bool }
struct StubSurface { let metalView: StubView; var particlePlayback: StubParticle? = nil }
final class StubSoundRegistry { var hasSources = true }

struct StubSoundProgram {
    let bindings: [Int]
}

struct SceneDesktopWallpaperLaunchContext {
    let resolvedMaterialExecutionCapabilities:
        SceneResolvedMaterialExecutionCapabilityCatalog
    let propertyVectorScriptProgram: StubScriptProgram
    let sceneScriptScalarProgram: StubScriptProgram
    let sceneScriptStringProgram: StubScriptProgram
    let sceneScriptCursorProgram: StubScriptProgram
    let soundPlaybackProgram: StubSoundProgram
    let sceneScriptDynamicLayerRuntime = StubTopology()
    var renderDescriptor = SceneRenderDescriptor()

    init(
        material: Bool = false,
        script: Bool = false,
        sound: Bool = false
    ) {
        resolvedMaterialExecutionCapabilities = .init(
            audioConsumerLayerIDs: material ? [1] : []
        )
        propertyVectorScriptProgram = .init(hasAudioConsumers: script)
        sceneScriptScalarProgram = .init(hasAudioConsumers: false)
        sceneScriptStringProgram = .init(hasAudioConsumers: false)
        sceneScriptCursorProgram = .init(hasAudioConsumers: false)
        soundPlaybackProgram = .init(bindings: sound ? [1] : [])
    }
}

final class SceneAudioSpectrumInbox {
    static let shared = SceneAudioSpectrumInbox()

    struct Update: Equatable {
        let demanded: Bool
        let includesCurrentProcess: Bool
    }

    private(set) var current = Update(
        demanded: false,
        includesCurrentProcess: false
    )
    private(set) var updates: [Update] = []

    func reset(demanded: Bool, includesCurrentProcess: Bool = false) {
        current = Update(
            demanded: demanded,
            includesCurrentProcess: demanded && includesCurrentProcess
        )
        updates = []
    }

    func setDemand(
        _ demanded: Bool,
        requiresCurrentProcessAudioCapture: Bool
    ) {
        let requested = Update(
            demanded: demanded,
            includesCurrentProcess:
                demanded && requiresCurrentProcessAudioCapture
        )
        guard requested != current else { return }
        current = requested
        updates.append(requested)
    }
}

final class SceneDesktopWallpaperSession {
    var audioDemand = (spectrum: false, currentProcess: false)
    var presentation = Presentation()
    var isOutputActive = true
    struct Presentation { var listensToAudio = true }
    var surfaces: [Int: StubSurface] = [:]
    var soundPlaybackRegistry: StubSoundRegistry?
    var mediaReconciliations = 0
    var pointerReconciliations = 0
    func reconcileSystemMediaDemand() { mediaReconciliations += 1 }
    func installPointerEventMonitorsIfNeeded() { pointerReconciliations += 1 }
    var onAudioDemandChanged: (() -> Void)?
    init() {
        onAudioDemandChanged = { [unowned self] in
            SceneAudioSpectrumInbox.shared.setDemand(audioDemand.spectrum, requiresCurrentProcessAudioCapture: audioDemand.currentProcess)
        }
    }

}

final class SceneDesktopWallpaperHost {
    var activeSession: SceneDesktopWallpaperSession?
    var candidateSession: SceneDesktopWallpaperSession?
    HOST_AUDIO_DEMAND
}

@main
enum AudioDemandTransitionHarness {
    static func main() {
        let host = SceneDesktopWallpaperSession()
        let inbox = SceneAudioSpectrumInbox.shared
        let particleOnly = SceneDesktopWallpaperLaunchContext()

        inbox.reset(demanded: true)
        host.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: nil)
        host.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: true)
        precondition(inbox.current.demanded)
        precondition(inbox.updates.isEmpty)

        inbox.reset(demanded: true)
        let noConsumerHost = SceneDesktopWallpaperSession()
        noConsumerHost.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: nil)
        noConsumerHost.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: false)
        precondition(!inbox.current.demanded)
        precondition(inbox.updates == [.init(
            demanded: false,
            includesCurrentProcess: false
        )])

        inbox.reset(demanded: false)
        let initialParticleHost = SceneDesktopWallpaperSession()
        initialParticleHost.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: nil)
        initialParticleHost.updateAudioSpectrumDemand(particleOnly, hasParticleAudioConsumer: true)
        precondition(inbox.current.demanded)
        precondition(inbox.updates == [.init(
            demanded: true,
            includesCurrentProcess: false
        )])

        inbox.reset(demanded: false)
        let materialAndSound = SceneDesktopWallpaperLaunchContext(
            material: true,
            sound: true
        )
        let knownConsumerHost = SceneDesktopWallpaperSession()
        knownConsumerHost.soundPlaybackRegistry = StubSoundRegistry()
        knownConsumerHost.updateAudioSpectrumDemand(materialAndSound, hasParticleAudioConsumer: nil)
        knownConsumerHost.updateAudioSpectrumDemand(materialAndSound, hasParticleAudioConsumer: false)
        precondition(inbox.current.demanded)
        precondition(inbox.current.includesCurrentProcess)
        precondition(inbox.updates == [.init(
            demanded: true,
            includesCurrentProcess: true
        )])

        knownConsumerHost.soundPlaybackRegistry?.hasSources = false
        knownConsumerHost.reconcileSystemInputConsumers(materialAndSound, topologyChanged: true)
        precondition(inbox.current.demanded && !inbox.current.includesCurrentProcess)
        materialAndSound.sceneScriptDynamicLayerRuntime.current.destroyedAuthoredLayerIDs = [1]
        knownConsumerHost.reconcileSystemInputConsumers(materialAndSound, topologyChanged: true)
        precondition(!inbox.current.demanded)
        let reconciliations = knownConsumerHost.mediaReconciliations
        knownConsumerHost.reconcileSystemInputConsumers(materialAndSound)
        precondition(knownConsumerHost.mediaReconciliations == reconciliations)
        materialAndSound.propertyVectorScriptProgram.hasAudioConsumers = true
        materialAndSound.propertyVectorScriptProgram.domain?.systemInputConsumersChanged = true
        knownConsumerHost.reconcileSystemInputConsumers(materialAndSound)
        precondition(inbox.current.demanded)
        precondition(materialAndSound.propertyVectorScriptProgram.domain?.systemInputConsumersChanged == false)
        materialAndSound.propertyVectorScriptProgram.hasAudioConsumers = false
        materialAndSound.propertyVectorScriptProgram.domain?.systemInputConsumersChanged = true
        knownConsumerHost.reconcileSystemInputConsumers(materialAndSound)
        precondition(!inbox.current.demanded)

        let sharedSource = StubSourceRuntime()
        sharedSource.sourceMaterials[1] = .init(hasAudioSpectrumConsumer: true, sharedModelPath: "models/shared.json")
        var aliasContext = SceneDesktopWallpaperLaunchContext()
        aliasContext.renderDescriptor.layers = [.init(id: 1, imagePath: "models/shared.json")]
        aliasContext.sceneScriptDynamicLayerRuntime.current.destroyedAuthoredLayerIDs = [1]
        aliasContext.sceneScriptDynamicLayerRuntime.current.dynamicLayers = [.init(id: -1, imagePath: "models/shared.json")]
        let aliasHost = SceneDesktopWallpaperSession()
        aliasHost.surfaces[1] = .init(metalView: .init(renderer: .init(imageCompositor: .init(resolvedMaterialRuntime: sharedSource))))
        aliasHost.updateAudioSpectrumDemand(aliasContext, hasParticleAudioConsumer: nil)
        precondition(aliasHost.audioDemand.spectrum)
        noConsumerHost.updateAudioSpectrumDemand(aliasContext, hasParticleAudioConsumer: nil)
        precondition(inbox.current.demanded, "an uninstalled alias cannot revoke the active tap during cold preparation")
        noConsumerHost.updateAudioSpectrumDemand(aliasContext, hasParticleAudioConsumer: false)
        precondition(!inbox.current.demanded, "a definitive no-consumer receipt turns the capture off")
        aliasContext.sceneScriptDynamicLayerRuntime.current.dynamicLayers = []
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(!aliasHost.audioDemand.spectrum)

        let unprepared = StubSourceRuntime()
        unprepared.sourceMaterials[1] = .init(hasAudioSpectrumConsumer: false, sharedModelPath: "models/shared.json")
        aliasHost.surfaces[1] = .init(metalView: .init(renderer: .init(imageCompositor: .init(resolvedMaterialRuntime: unprepared))))
        aliasHost.surfaces[3] = .init(metalView: .init(renderer: .init(imageCompositor: .init(resolvedMaterialRuntime: sharedSource))))
        aliasContext.sceneScriptDynamicLayerRuntime.current.dynamicLayers = [.init(id: -1, imagePath: " Models\\Shared.JSON ")]
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(aliasHost.audioDemand.spectrum)
        sharedSource.sourceMaterials[1] = .init(hasAudioSpectrumConsumer: false, sharedModelPath: "models/shared.json")
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(!aliasHost.audioDemand.spectrum)
        sharedSource.sourceMaterials = [3: .init(hasAudioSpectrumConsumer: true, scriptModelPath: "models/shared.json")]
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(aliasHost.audioDemand.spectrum)
        aliasContext.sceneScriptDynamicLayerRuntime.current.dynamicLayers = []
        aliasContext.renderDescriptor.layers = [.init(id: 42, imagePath: "models/shared.json")]
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(!aliasHost.audioDemand.spectrum, "authored layers cannot borrow script-only sources")
        sharedSource.sourceMaterials = [3: .init(hasAudioSpectrumConsumer: true, sharedModelPath: "models/shared.json")]
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(aliasHost.audioDemand.spectrum)
        aliasContext.sceneScriptDynamicLayerRuntime.current.destroyedAuthoredLayerIDs = []
        aliasContext.renderDescriptor.layers = [.init(id: 3, imagePath: nil)]
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(aliasHost.audioDemand.spectrum, "unchanged topology retains a direct prepared source on a peer screen")
        sharedSource.sourceMaterials.removeAll()
        aliasHost.reconcileSystemInputConsumers(aliasContext, topologyChanged: true)
        precondition(!aliasHost.audioDemand.spectrum)

        precondition(!SceneDesktopWallpaperSession.requiresAudioSpectrum(
            resolvedMaterialExecutionCapabilities: .init(audioConsumerLayerIDs: [2, 3]), excludingLayerIDs: [2,3,9]))
        precondition(SceneDesktopWallpaperSession.requiresAudioSpectrum(
            resolvedMaterialExecutionCapabilities: .init(audioConsumerLayerIDs: [2, 3]), excludingLayerIDs: [2,9]))

        let playbackHost = SceneDesktopWallpaperHost()
        playbackHost.activeSession = initialParticleHost
        playbackHost.candidateSession = knownConsumerHost
        knownConsumerHost.audioDemand = (true, true)
        knownConsumerHost.presentation.listensToAudio = false
        inbox.reset(demanded: true)
        playbackHost.reconcileAudioDemand()
        precondition(inbox.current.demanded && !inbox.current.includesCurrentProcess && inbox.updates.isEmpty,
            "a listening-disabled candidate must not restart the active Scene's frequency capture")
        knownConsumerHost.presentation.listensToAudio = true
        playbackHost.reconcileAudioDemand()
        precondition(inbox.current.demanded && inbox.current.includesCurrentProcess)
        knownConsumerHost.isOutputActive = false
        playbackHost.reconcileAudioDemand()
        precondition(inbox.current.demanded && !inbox.current.includesCurrentProcess)

        print("audio-demand-transition-ok")
    }
}
'''
        bridge = (SCENE_ROOT / "Rendering/Graph/SceneResolvedMaterialRuntimeBridge+SourceMaterials.swift").read_text()
        signature = "    func sourceMaterialConsumer(layerID: Int, modelPath: String?) -> SourceMaterialConsumer?"
        body = swift_body(bridge, signature)
        harness = harness.replace("    SOURCE_MATERIAL_CONSUMER", signature + " {" + body + "}")
        material_storage = (SCENE_ROOT / "Rendering/Graph/SceneResolvedMaterialRuntimeBridge.swift").read_text()
        signature = "    var sourceMaterials: [Int: PreparedSourceMaterial] = [:]"
        harness = harness.replace("    SOURCE_MATERIAL_STORAGE", signature + " {" + swift_body(material_storage, signature) + "}")
        signature = "    func reconcileAudioDemand()"
        body = swift_body(HOST_ACTIVATION_SOURCE.read_text(), signature)
        harness = harness.replace("    HOST_AUDIO_DEMAND", signature + " {" + body + "}")
        with tempfile.TemporaryDirectory(
            prefix="scene-audio-demand-transition-"
        ) as temp:
            temp_path = Path(temp)
            harness_path = temp_path / "AudioDemandTransitionHarness.swift"
            executable_path = temp_path / "AudioDemandTransitionHarness"
            harness_path.write_text(harness, encoding="utf-8")
            compile_result = subprocess.run(
                [
                    shutil.which("swiftc") or "swiftc",
                    os.environ.get("MWX_SCENE_AUDIO_SWIFT_MODE", "-Onone"),
                    str(DEMAND_SOURCE),
                    str(SCENE_ROOT / "Resources/Assets/SceneModelResourceIdentity.swift"),
                    str(harness_path),
                    "-o",
                    str(executable_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                compile_result.returncode,
                0,
                compile_result.stdout + compile_result.stderr,
            )
            run_result = subprocess.run(
                [str(executable_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                run_result.returncode,
                0,
                run_result.stdout + run_result.stderr,
            )
            self.assertEqual(
                run_result.stdout.strip(),
                "audio-demand-transition-ok",
            )


    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_compiled_sound_scope_requires_consumer_and_binding(self) -> None:
        """Run the production inbox policy through all consumer/source pairs."""
        harness = r'''
@main
enum AudioCaptureDemandHarness {
    static func main() {
        let checks: [(String, Bool, Bool, Bool, Bool)] = [
            ("neither", false, false, false, false),
            ("sound-only", false, true, false, false),
            ("consumer-only", true, false, true, false),
            ("consumer-and-sound", true, true, true, true),
        ]

        for (name, hasConsumer, hasSoundBinding, expectedDemand, expectedScope)
            in checks {
            let inbox = SceneAudioSpectrumInbox()
            inbox.setDemand(
                hasConsumer,
                requiresCurrentProcessAudioCapture: hasSoundBinding
            )
            let demand = inbox.captureDemand
            guard demand.requiresSpectrum == expectedDemand,
                  demand.includesCurrentProcessOutput == expectedScope else {
                fatalError(
                    "\(name): got demand=\(demand.requiresSpectrum) "
                        + "scope=\(demand.includesCurrentProcessOutput)"
                )
            }
        }
        print("audio-capture-demand-ok")
    }
}
'''
        with tempfile.TemporaryDirectory(
            prefix="scene-audio-capture-demand-"
        ) as temp:
            temp_path = Path(temp)
            harness_path = temp_path / "AudioCaptureDemandHarness.swift"
            executable_path = temp_path / "AudioCaptureDemandHarness"
            harness_path.write_text(harness, encoding="utf-8")
            compile_result = subprocess.run(
                [
                    shutil.which("swiftc") or "swiftc",
                    os.environ.get("MWX_SCENE_AUDIO_SWIFT_MODE", "-Onone"),
                    str(AUDIO_SPECTRUM_SOURCE),
                    str(harness_path),
                    "-o",
                    str(executable_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                compile_result.returncode,
                0,
                compile_result.stdout + compile_result.stderr,
            )
            run_result = subprocess.run(
                [str(executable_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                run_result.returncode,
                0,
                run_result.stdout + run_result.stderr,
            )
            self.assertEqual(
                run_result.stdout.strip(),
                "audio-capture-demand-ok",
            )

    def test_host_samples_one_spectrum_per_frame_for_all_surfaces(self) -> None:
        source = (
            HOST_SOURCE.read_text(encoding="utf-8")
            + FRAME_DRIVER_SOURCE.read_text(encoding="utf-8")
        )
        self.assertIn(
            "presentation.listensToAudio ? SceneAudioSpectrumInbox.shared.prepareFrame() : nil",
            source,
        )
        # 采样必须在 surface 循环之外：频谱是 host-shared 输入，
        # 同一帧内所有屏幕必须看到同一份数据。
        sample_index = source.index(
            "let audioSpectrumFrame = presentation.listensToAudio"
        )
        loop_index = source.index("for (displayID, surface) in surfaces", sample_index)
        self.assertLess(
            sample_index,
            loop_index,
            "频谱必须每帧采样一次并广播，不能逐 surface 各取一次",
        )

    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_spectrum_reaches_the_unified_executor_inputs(self) -> None:
        """Compile the shared frame entry through to its accepted Graph input."""
        fixture = REPOSITORY_ROOT / "script/tests/fixtures/scene/SceneAudioGraphFrameInputHarness.swift"
        harness = fixture.read_text()
        declarations = {
            "TEXTURE_FRAME": (TEXTURE_FRAME_SOURCE, "func beginTextureFrame("),
            "COMPOSITION_FRAME": (COMPOSITION_SOURCE, "func beginResolvedMaterialFrame("),
            "RUNTIME_FRAME": (RUNTIME_SOURCE, "func beginFrame("),
            "SPECTRUM_INPUT": (AUTHORED_FRAME_SOURCE, "nonisolated struct SceneAuthoredShaderAudioSpectrumInputs"),
            "AUTHORED_FRAME": (AUTHORED_FRAME_SOURCE, "nonisolated struct SceneAuthoredShaderFrameInputs"),
            "AUTHORED_PROJECTION": (FRAME_INPUT_PROJECTION, "nonisolated extension SceneAuthoredShaderFrameInputs"),
        }
        for key, (source, signature) in declarations.items():
            text = source.read_text()
            start = text.index(signature)
            end = text.index("{", start)
            harness = harness.replace("/* " + key + " */", text[start:end] + "{"
                                      + swift_body(text, signature) + "}")
        frame_source = RESOLVED_FRAME_SOURCE.read_text()
        start = frame_source.index("nonisolated struct SceneResolvedMaterialFrameSnapshot {")
        end = frame_source.index("    func finalizationInput(", start)
        harness = harness.replace("/* RESOLVED_FRAME */", frame_source[start:end] + "}")
        with tempfile.TemporaryDirectory(prefix="mwx-scene-audio-frame-route-") as directory:
            root = Path(directory)
            fixture_source = root / "AudioGraphFrameInputHarness.swift"
            fixture_source.write_text(harness)
            executable = root / "audio-graph-frame-input"
            compiled = subprocess.run(
                ["swiftc", "-parse-as-library", os.environ.get("MWX_SCENE_AUDIO_SWIFT_MODE", "-Onone"),
                 str(fixture_source), "-o", str(executable)],
                capture_output=True, text=True,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            checked = subprocess.run([str(executable)], capture_output=True, text=True)
            self.assertEqual(checked.returncode, 0, checked.stderr)
            self.assertEqual(checked.stdout.strip(), "audio-graph-frame-input-ok")



if __name__ == "__main__":
    unittest.main()
