import Foundation
import AVFoundation
import Metal
import QuartzCore
import simd

// Only envelopes for the unrelated layer/text assembly branch are replaced.
// The user-property assembly below is compiled from production unchanged.
struct SceneBaseImageTextureStore {
    let textures: [Int: MTLTexture] = [:]
    let unavailableOrdinaryVideoLayerIDs: Set<Int> = []
    subscript(layerID: Int) -> MTLTexture? { textures[layerID] }
    func snapshot(replacementTextures: [Int: MTLTexture],
                  explicitLayerSources: [Int: SceneTextureProviderPublication],
                  layerSourcePublications: [Int: SceneLayerSourcePublication],
                  spriteFrames: [Int: SceneBaseImageTextureSample],
                  pendingLayerSourceIDs: Set<Int>,
                  initialVideoReadiness: [Int: SceneOrdinaryVideoFrameReadiness]? = nil) -> SceneBaseImageTextureSnapshot {
        fatalError("unrelated layer assembly executed")
    }
}
struct SceneDynamicImageTextureProviderSnapshot {
    let layerSources: [Int: SceneLayerSourcePublication]
    let pendingLayerSourceIDs: Set<Int>
    var videoLayerRenderSizesWH: [Int: [Float]] = [:]
}
enum SceneDynamicTextTextureStore {
    struct Snapshot { let layerSources: [Int: SceneLayerSourcePublication] }
}
enum SceneMediaThumbnailTextureStore { struct Snapshot {} }

@main enum SceneUserPropertyVideoHarness {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal unavailable")
        }
        if CommandLine.arguments.contains("--format-owner") {
            let rows = await formatOwnerFacts(root: root, device: device)
            print(String(decoding: try JSONSerialization.data(withJSONObject: ["rows": rows],
                options: [.sortedKeys]), as: UTF8.self))
            return
        }
        let library = try await device.makeLibrary(source: String(contentsOfFile: CommandLine.arguments[2],
            encoding: .utf8), options: nil)
        let pipeline = SceneImageLayerPipeline(device: device, pixelFormat: .rgba16Float,
            blendMode: .sourceOver, library: library)!
        var variants: [[String: Any]] = []
        for (index, names) in [("background", "clip.mp4"),
                               ("renamed-picture", "arbitrary-renamed.mp4")].enumerated() {
            variants.append(try await exercise(root: root, propertyKey: names.0, filename: names.1,
                layerID: 91 + index * 302, device: device, queue: queue, pipeline: pipeline))
        }
        let rejections = await rejectionChecks(root: root, device: device)
        print(String(decoding: try JSONSerialization.data(withJSONObject: [
            "variants": variants, "rejections": rejections,
        ], options: [.sortedKeys]), as: UTF8.self))
    }

    static func exercise(root: URL, propertyKey: String, filename: String, layerID: Int,
                         device: MTLDevice, queue: MTLCommandQueue,
                         pipeline: SceneImageLayerPipeline) async throws -> [String: Any] {
        let property = SceneUserPropertyTextureIdentity(propertyKey: propertyKey, purpose: .premultipliedColor)!
        let hidden = SceneUserPropertyTextureIdentity(propertyKey: propertyKey + "-hidden", purpose: .premultipliedColor)!
        let declarations = SceneUserPropertyTextureLoader().load(
            urlsByPropertyKey: [property.propertyKey: root.appendingPathComponent(filename),
                               hidden.propertyKey: root.appendingPathComponent(filename)],
            requestedIdentities: [property, hidden], device: device, videoCacheDirectory: root)
        let a = declarations.videoDeclarations[property.propertyKey]!
        let b = declarations.videoDeclarations[hidden.propertyKey]!
        var checks: [String: Bool] = [:]
        checks["loaderReturnsOnlyOwnedPreparedDeclarations"] = declarations.textures.isEmpty
            && !declarations.hasCompletePublications(for: [property, hidden])
            && declarations.hasPreparedResources(for: [property, hidden])
            && a.file.url != root.appendingPathComponent(filename) && a.file.url != b.file.url
        checks["preparedDoesNotSatisfyRequiredReady"] = declarations.satisfiesPreparedProperties(
            [property.propertyKey, hidden.propertyKey], selectedKeys: [property.propertyKey, hidden.propertyKey],
            demands: [property, hidden]) && !declarations.satisfiesRequiredProperties(
                [property.propertyKey, hidden.propertyKey], selectedKeys: [property.propertyKey, hidden.propertyKey],
                demands: [property, hidden])
        let registry = SceneVideoTextureSourceRegistry(epoch: 70)
        defer { registry.stop() }
        let firstTime = SceneFrameTiming(frameIndex: 1, hostTime: CACurrentMediaTime(), sceneTime: 0)
        checks["declarationAloneDefersSurface"] = SceneFrameUserPropertyTextureAssembly.make(
            prepared: declarations, videoSources: [:], timing: firstTime) == nil
        let candidate = registry.makeUserPropertyCandidate(declaration: a, device: device)!
        checks["candidateRequiresActualPrime"] = !registry.canAdoptUserPropertyCandidate(candidate)
        let primed = await candidate.source.primeInitialFrame()
        registry.commitPreparedFrame()
        registry.discardPreparedFrame()
        checks["unregisteredSeedSurvivesActiveCommit"] = primed
            && candidate.source.hasCompletePrimedPublication(for: property)
            && registry.userPropertySources(declarations: declarations.videoDeclarations, device: device).isEmpty
            && player(candidate.source)?.rate == 0
        checks["sameSourceAdoptedPaused"] = registry.adoptUserPropertyCandidate(candidate,
            hostTime: firstTime.hostTime, isPaused: true)
            && registry.userPropertySources(declarations: declarations.videoDeclarations, device: device)[property]
                === candidate.source
        var sources = registry.userPropertySources(declarations: declarations.videoDeclarations, device: device)
        checks["hiddenSelectedDeclarationAlsoDefers"] = SceneFrameUserPropertyTextureAssembly.make(
            prepared: declarations, videoSources: sources, timing: firstTime) == nil
        registry.discardPreparedFrame()
        let peerCandidate = registry.makeUserPropertyCandidate(declaration: b, device: device)!
        let peerPrimed = await peerCandidate.source.primeInitialFrame()
        checks["sameURLKeysHaveIndependentSources"] = peerPrimed && candidate.source !== peerCandidate.source
            && registry.adoptUserPropertyCandidate(peerCandidate,
                hostTime: CACurrentMediaTime(), isPaused: true)
        sources = registry.userPropertySources(declarations: declarations.videoDeclarations, device: device)
        let paused = SceneFrameUserPropertyTextureAssembly.make(prepared: declarations,
            videoSources: sources, timing: firstTime)!
        let pausedPublication = publication(paused, property)
        checks["externalVideoHasNoAuthoredTEXFormat"] = pausedPublication.candidate.authoredFormat == nil
        registry.discardPreparedFrame()
        let retried = SceneFrameUserPropertyTextureAssembly.make(prepared: declarations,
            videoSources: sources, timing: firstTime)!
        checks["discardPreservesUnconsumedSeed"] = publication(retried, property).texture === pausedPublication.texture
            && publication(retried, property).contentGeneration == 1
            && candidate.source.hasCompletePrimedPublication(for: property)
        checks["pauseBeforeFirstKeepsReadySeed"] = player(candidate.source)?.rate == 0
            && player(peerCandidate.source)?.rate == 0 && publication(retried, hidden).isComplete
        registry.commitPreparedFrame()
        checks["commitConsumesSeedOnce"] = !candidate.source.hasCompletePrimedPublication(for: property)

        let frameRegistry = SceneFrameTextureRegistry()
        let peerRegistry = SceneFrameTextureRegistry()
        let legacyKey = "retained-still"
        let legacyStill = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false))!
        let mixed = SceneUserPropertyTextureLoadResult(textures: [legacyKey: legacyStill],
            textureCandidates: [:], providerStates: declarations.providerStates,
            videoDeclarations: declarations.videoDeclarations, reportLines: [])
        let binding = SceneBaseMaterialProviderBindingProgram.BaseMaterialBinding(layerID: layerID,
            source: .layerInstance, slotIndex: 0, provider: .userProperty(property))
        let renderer = SceneMetalRenderer(baseMaterialProviderBindings: .init(baseMaterialBindings: [layerID: binding]),
            textureRegistry: frameRegistry)
        let layer = SceneRenderDescriptor.Layer(id: layerID, contentKind: "solid")
        let start = CACurrentMediaTime()
        registry.resume(hostTime: start)
        var frameIndex: UInt64 = 1
        var pixels: [[Float]] = []
        var generations: Set<UInt64> = []
        var latest = pausedPublication
        while CACurrentMediaTime() - start < 2.25 {
            frameIndex += 1
            let now = CACurrentMediaTime()
            let timing = SceneFrameTiming(frameIndex: frameIndex, hostTime: now, sceneTime: now - start)
            let first = SceneFrameUserPropertyTextureAssembly.make(prepared: mixed,
                videoSources: sources, timing: timing)!
            let second = SceneFrameUserPropertyTextureAssembly.make(prepared: mixed,
                videoSources: sources, timing: timing)!
            latest = publication(first, property)
            let typed = SceneFrameTextureIdentity.materialUserProperty(property)
            let alias = SceneFrameTextureIdentity.userProperty(property.propertyKey)
            frameRegistry.beginFrame(frameIndex: frameIndex, layerSources: [:],
                userPropertyTextures: first.legacyImageTextures, userPropertyStates: first.states)
            peerRegistry.beginFrame(frameIndex: frameIndex, layerSources: [:],
                userPropertyTextures: second.legacyImageTextures, userPropertyStates: second.states)
            checks["twoSurfacesUseSameCompleteAtom"] = checks["twoSurfacesUseSameCompleteAtom", default: true]
                && latest.isComplete && latest.generationIsCurrent
                && publication(second, property).texture === latest.texture
                && publication(second, property).contentGeneration == latest.contentGeneration
                && [frameRegistry, peerRegistry].allSatisfy { registry in
                    guard let typedResource = registry.resource(for: typed),
                          let aliasResource = registry.resource(for: alias) else { return false }
                    return typedResource.publication.isSameAtom(as: latest)
                        && aliasResource.publication.isSameAtom(as: latest)
                        && typedResource.resourceGeneration == aliasResource.resourceGeneration
                        && registry.texture(for: .userProperty(legacyKey)) === legacyStill
                }
                && first.legacyImageTextures[property.propertyKey] == nil
                && second.legacyImageTextures[hidden.propertyKey] == nil
            let selected = renderer.baseMaterialTextureSelection(for: layer, imageTextures: .init()).source!
            pixels.append(try MaterialVideoFixtureSupport.draw(selected, layer: layer,
                tint: .init(repeating: 1), device: device, queue: queue, pipeline: pipeline))
            generations.insert(latest.contentGeneration)
            frameRegistry.commitFramePublication()
            peerRegistry.commitFramePublication()
            registry.commitPreparedFrame()
            try await Task.sleep(for: .milliseconds(35))
        }
        checks["actualGPUSamplesAdvanceRedToBlue"] = pixels.contains { $0[0] > 0.9 && $0[2] < 0.1 }
            && pixels.contains { $0[2] > 0.9 && $0[0] < 0.1 } && generations.count > 10

        let addedViewSources = registry.userPropertySources(declarations: declarations.videoDeclarations, device: device)
        checks["addedViewReusesBothDecoders"] = addedViewSources[property] === candidate.source
            && addedViewSources[hidden] === peerCandidate.source
            && addedViewSources[property]?.sourceIncarnation == candidate.source.sourceIncarnation
        let staleCandidate = registry.makeUserPropertyCandidate(declaration: a, device: device)!
        let replacement = registry.makeUserPropertyCandidate(declaration: a, device: device)!
        let replacementPrimed = await replacement.source.primeInitialFrame()
        checks["supersededCandidateCannotAdopt"] = !registry.canAdoptUserPropertyCandidate(staleCandidate)
            && staleCandidate.source.prepareFrame(for: firstTime) == nil
        let foreign = SceneVideoTextureSourceRegistry(epoch: 80)
        checks["foreignRegistryCannotAdopt"] = !foreign.canAdoptUserPropertyCandidate(replacement)
        foreign.stop()
        checks["replacementAdoptsWithoutReplacingPeer"] = replacementPrimed
            && registry.adoptUserPropertyCandidate(replacement,
                hostTime: CACurrentMediaTime(), isPaused: true)
            && candidate.source.prepareFrame(for: firstTime) == nil
        let replacementTime = SceneFrameTiming(frameIndex: frameIndex + 1,
            hostTime: CACurrentMediaTime(), sceneTime: 2.25)
        let replaced = SceneFrameUserPropertyTextureAssembly.make(prepared: declarations,
            videoSources: registry.userPropertySources(declarations: declarations.videoDeclarations, device: device),
            timing: replacementTime)!
        let current = publication(replaced, property)
        frameRegistry.beginFrame(frameIndex: frameIndex + 1, layerSources: [:], userPropertyStates: replaced.states)
        frameRegistry.commitFramePublication()
        frameRegistry.beginFrame(frameIndex: frameIndex + 2, layerSources: [:], userPropertyStates: [property: .ready(latest)])
        checks["oldProviderCannotOverwriteReplacement"] = frameRegistry.resource(for: .materialUserProperty(property))?
            .publication.candidate.identity == current.candidate.identity
        frameRegistry.discardFramePublication()
        registry.commitPreparedFrame()

        let still = SceneUserPropertyTextureLoader().load(urlsByPropertyKey: [property.propertyKey:
            root.appendingPathComponent("still.png")], requestedIdentities: [property], device: device)
        let reset = declarations.replacing(propertyKeys: [property.propertyKey], with: still)
        registry.retireUserPropertySources(propertyKeys: [property.propertyKey])
        let resetSources = registry.userPropertySources(declarations: reset.videoDeclarations, device: device)
        let resetFrame = SceneFrameUserPropertyTextureAssembly.make(prepared: reset,
            videoSources: resetSources, timing: .init(frameIndex: frameIndex + 3,
                hostTime: CACurrentMediaTime(), sceneTime: 2.25))!
        frameRegistry.beginFrame(frameIndex: frameIndex + 3, layerSources: [:], userPropertyStates: resetFrame.states)
        let stillSelected = renderer.baseMaterialTextureSelection(for: layer, imageTextures: .init()).source!
        let stillPixel = try MaterialVideoFixtureSupport.draw(stillSelected, layer: layer,
            tint: .init(repeating: 1), device: device, queue: queue, pipeline: pipeline)
        checks["imageReplacementRetiresOnlySelectedVideo"] = reset.videoDeclarations[property.propertyKey] == nil
            && resetSources[property] == nil && resetSources[hidden] === peerCandidate.source
            && replacement.source.prepareFrame(for: firstTime) == nil && stillPixel[1] > 0.9
        frameRegistry.commitFramePublication()
        let cleared = reset.replacing(propertyKeys: [property.propertyKey], with: .empty)
        checks["resetRemovesPreparedImageAndVideo"] = cleared.textures[property.propertyKey] == nil
            && cleared.providerStates[property] == nil && cleared.videoDeclarations[property.propertyKey] == nil
        checks.merge(try await ordinaryConsumerDemand(registry: registry, declaration: a,
            peer: peerCandidate.source, device: device)) { _, current in current }
        registry.stop()
        checks["stopRejectsOldSourcesAndNewCandidates"] = peerCandidate.source.prepareFrame(for: firstTime) == nil
            && registry.makeUserPropertyCandidate(declaration: a, device: device) == nil
        return ["property": propertyKey, "filename": filename, "checks": checks,
            "frames": pixels.count, "generations": generations.count,
            "red": pixels.first(where: { $0[0] > 0.9 && $0[2] < 0.1 }) ?? [],
            "blue": pixels.first(where: { $0[2] > 0.9 && $0[0] < 0.1 }) ?? [], "still": stillPixel]
    }

    static func ordinaryConsumerDemand(registry: SceneVideoTextureSourceRegistry,
                                       declaration: SceneUserPropertyVideoDeclaration,
                                       peer: SceneVideoTextureSource, device: MTLDevice) async throws -> [String: Bool] {
        let model = "models/ordinary-consumer.json"
        try registry.prepareDynamicVideoSources(resources: [model: .init(product: .video(
            source: declaration.source, file: declaration.file, sizeWH: [32, 24]))],
            modelPaths: [model], device: device)
        registry.bindPreparedVideoConsumers([-810: model, -811: model])
        let source = registry.layerSources(deviceRegistryID: device.registryID)[-810]!
        let native = player(source)!, peerPlayer = player(peer)!, start = CACurrentMediaTime()
        var index: UInt64 = 100_000
        func timing() -> SceneFrameTiming {
            index += 1
            let now = CACurrentMediaTime()
            return .init(frameIndex: index, hostTime: now, sceneTime: 2.25 + now - start)
        }
        func position() -> String {
            String(describing: Mirror(reflecting: source).children.first { $0.label == "playerPositionState" }!.value)
        }
        var lastTiming = timing()
        func nextFrame(after generation: UInt64) async throws -> SceneVideoTextureSource.Frame? {
            let deadline = CACurrentMediaTime() + 5
            repeat {
                lastTiming = timing()
                _ = peer.currentFrame(for: lastTiming)
                if let frame = source.currentFrame(for: lastTiming), frame.contentGeneration > generation,
                   native.rate == 1.25, peerPlayer.rate > 0 { return frame }
                try await Task.sleep(for: .milliseconds(5))
            } while CACurrentMediaTime() < deadline
            return nil
        }
        let rate = SceneScriptMediaPlaybackCommand(layerID: -810, action: .setRate(1.25),
            videoSourceIncarnation: source.sourceIncarnation)
        try registry.validate([rate], timing: lastTiming).get()
        registry.applyAdmitted(rate, timing: lastTiming)
        guard let held = try await nextFrame(after: 0) else { fatalError("ordinary and property Sources did not publish") }
        var checks = ["ordinaryConsumersSharePreparedSourceAndFile":
            registry.layerSources(deviceRegistryID: device.registryID)[-811] === source && native !== peerPlayer
                && (native.currentItem?.asset as? AVURLAsset)?.url == declaration.file.url]
        let anchored = position()
        registry.retire(layerIDs: [-810])
        checks["retiringOneConsumerKeepsBackendAdvancing"] = native.rate == 1.25 && position() == anchored
        let play = SceneScriptMediaPlaybackCommand(layerID: -812, action: .play,
            videoSourceIncarnation: source.sourceIncarnation)
        try registry.validate([play], createdConsumers: [-812: model], timing: lastTiming).get()
        registry.bindPreparedVideoConsumers([-812: model])
        registry.applyAdmitted(play, timing: lastTiming)
        registry.retire(layerIDs: [-811])
        checks["sameSourceBirthActionsRetireKeepsNetDemand"] = native.rate == 1.25 && position() == anchored
            && Set(registry.layerSources(deviceRegistryID: device.registryID).keys) == [-812]
        guard let logical = source.playbackSnapshot(hostTime: lastTiming.hostTime),
              let peerLogical = peer.playbackSnapshot(hostTime: lastTiming.hostTime) else {
            fatalError("prepared videos must expose playback metadata")
        }
        registry.retire(layerIDs: [-812])
        checks["zeroOrdinaryConsumersPauseOnlyBackend"] = native.rate == 0
            && source.playbackSnapshot(hostTime: lastTiming.hostTime) == logical
            && peerPlayer.rate > 0 && peer.playbackSnapshot(hostTime: lastTiming.hostTime) == peerLogical
        try await Task.sleep(for: .milliseconds(120))
        let returning = timing()
        guard let advanced = source.playbackSnapshot(hostTime: returning.hostTime) else {
            fatalError("retiring the final consumer must preserve prepared playback metadata")
        }
        checks["unusedSourceKeepsLogicalPlaybackIntent"] = advanced.isPlaying && advanced.rate == logical.rate
            && advanced.loop == logical.loop && advanced.currentTime != logical.currentTime
        registry.bindPreparedVideoConsumers([-813: model])
        let fallback = source.prepareFrame(for: returning)
        checks["returningConsumerKeepsLastReadyDuringPositioning"] = fallback?.texture === held.texture
            && fallback?.contentGeneration == held.contentGeneration
        registry.discardPreparedFrame()
        let resumed = try await nextFrame(after: held.contentGeneration)
        guard let resumedPlayback = source.playbackSnapshot(hostTime: lastTiming.hostTime) else {
            fatalError("returning consumer must retain playback metadata")
        }
        checks["returningConsumerPublishesCurrentPhase"] = resumed != nil && native.rate == 1.25
            && abs(resumed!.requestedItemTime - resumedPlayback.currentTime) < 0.003
        registry.retire(layerIDs: [-813])
        return checks
    }

    static func rejectionChecks(root: URL, device: MTLDevice) async -> [String: Bool] {
        let identity = SceneUserPropertyTextureIdentity(propertyKey: "negative-case", purpose: .premultipliedColor)!
        let normal = SceneUserPropertyTextureIdentity(propertyKey: identity.propertyKey, purpose: .normal)!
        let loader = SceneUserPropertyTextureLoader()
        let url = root.appendingPathComponent("clip.mp4")
        let wrongPurpose = loader.load(urlsByPropertyKey: [identity.propertyKey: url],
            requestedIdentities: [normal], device: device, videoCacheDirectory: root)
        let cancelled = loader.load(urlsByPropertyKey: [identity.propertyKey: url],
            requestedIdentities: [identity], device: device, videoCacheDirectory: root, isCancelled: { true })
        let invalid = loader.load(urlsByPropertyKey: [identity.propertyKey: root.appendingPathComponent("invalid.mp4")],
            requestedIdentities: [identity], device: device, videoCacheDirectory: root)
        let registry = SceneVideoTextureSourceRegistry(epoch: 900)
        let candidate = registry.makeUserPropertyCandidate(declaration: invalid.videoDeclarations[identity.propertyKey]!,
            device: device)!
        let invalidPrimed = await candidate.source.primeInitialFrame()
        let valid = loader.load(urlsByPropertyKey: [identity.propertyKey: url],
            requestedIdentities: [identity], device: device, videoCacheDirectory: root)
        let cancelledCandidate = registry.makeUserPropertyCandidate(declaration: valid.videoDeclarations[identity.propertyKey]!,
            device: device)!
        let cancelledPrime = await cancelledCandidate.source.primeInitialFrame(isCancelled: { true })
        cancelledCandidate.cancel()
        let late = registry.makeUserPropertyCandidate(declaration: valid.videoDeclarations[identity.propertyKey]!, device: device)!
        let latePrime = Task { await late.source.primeInitialFrame() }
        registry.stop()
        let lateResult = await latePrime.value
        let lease = await leaseRoundTrip(root: root, device: device)
        var metadata: [String: Bool] = [:]
        for filename in ["clip.mp4", "remux.mov", "remux.m4v", "audio-only.mp4", "invalid.mp4"] {
            do {
                try await SceneVideoPayloadPreparation.validateLocalVideo(at: root.appendingPathComponent(filename))
                metadata["metadata-" + filename] = !["audio-only.mp4", "invalid.mp4"].contains(filename)
            } catch {
                metadata["metadata-" + filename] = ["audio-only.mp4", "invalid.mp4"].contains(filename)
            }
        }
        return ["wrongPurposeIsRejected": wrongPurpose.videoDeclarations.isEmpty,
            "cancelledLoaderPublishesNothing": cancelled.videoDeclarations.isEmpty && cancelled.textures.isEmpty,
            "invalidContainerCannotPrimeOrAdopt": !invalidPrimed && !registry.canAdoptUserPropertyCandidate(candidate),
            "cancelledPrimeCannotAdopt": !cancelledPrime && !registry.canAdoptUserPropertyCandidate(cancelledCandidate),
            "stopRejectsLatePrime": !lateResult && !registry.canAdoptUserPropertyCandidate(late),
            "fileLeaseRetainedUntilFinalDeclaration": lease.retained,
            "fileLeaseRetiresExactPrivateSnapshot": !FileManager.default.fileExists(atPath: lease.url.path)]
            .merging(metadata) { _, new in new }
    }

    static func formatOwnerFacts(root: URL, device: MTLDevice) async -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for (key, filename) in [("format-picture", "clip.mp4"),
                                ("renamed-format-picture", "arbitrary-renamed.mp4")] {
            let identity = SceneUserPropertyTextureIdentity(propertyKey: key, purpose: .premultipliedColor)!
            let loaded = SceneUserPropertyTextureLoader().load(urlsByPropertyKey: [key:
                root.appendingPathComponent(filename)], requestedIdentities: [identity], device: device,
                videoCacheDirectory: root)
            let registry = SceneVideoTextureSourceRegistry(epoch: 1500)
            let candidate = registry.makeUserPropertyCandidate(declaration: loaded.videoDeclarations[key]!, device: device)!
            guard await candidate.source.primeInitialFrame(),
                  registry.adoptUserPropertyCandidate(candidate, hostTime: CACurrentMediaTime(), isPaused: true),
                  let frame = SceneFrameUserPropertyTextureAssembly.make(prepared: loaded,
                    videoSources: registry.userPropertySources(declarations: loaded.videoDeclarations, device: device),
                    timing: .init(frameIndex: 1, hostTime: CACurrentMediaTime(), sceneTime: 0)) else {
                fatalError("real Source failed format-owner preparation")
            }
            let value = publication(frame, identity)
            let format: Any
            if let authored = value.candidate.authoredFormat { format = Int(authored.rawValue) }
            else { format = NSNull() }
            rows.append(["property": key, "authoredFormat": format,
                "isComplete": value.isComplete, "generationIsCurrent": value.generationIsCurrent])
            registry.discardPreparedFrame()
            registry.stop()
        }
        return rows
    }

    static func leaseRoundTrip(root: URL, device: MTLDevice) async -> (url: URL, retained: Bool) {
        let identity = SceneUserPropertyTextureIdentity(propertyKey: "lease", purpose: .premultipliedColor)!
        let loaded = SceneUserPropertyTextureLoader().load(urlsByPropertyKey: [identity.propertyKey:
            root.appendingPathComponent("clip.mp4")], requestedIdentities: [identity], device: device,
            videoCacheDirectory: root)
        let declaration = loaded.videoDeclarations[identity.propertyKey]!
        let registry = SceneVideoTextureSourceRegistry(epoch: 990)
        let candidate = registry.makeUserPropertyCandidate(declaration: declaration, device: device)!
        _ = await candidate.source.primeInitialFrame()
        registry.stop()
        return (declaration.file.url, FileManager.default.fileExists(atPath: declaration.file.url.path))
    }

    static func publication(_ snapshot: SceneFrameUserPropertyTextureAssembly.Snapshot,
                            _ identity: SceneUserPropertyTextureIdentity) -> SceneTextureProviderPublication {
        guard case let .ready(value)? = snapshot.states[identity] else { fatalError("typed frame missing") }
        return value
    }

    static func player(_ source: SceneVideoTextureSource) -> AVPlayer? {
        Mirror(reflecting: source).children.compactMap { $0.value as? AVPlayer }.first
    }
}
