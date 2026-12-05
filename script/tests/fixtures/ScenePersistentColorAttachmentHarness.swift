import Foundation
import Metal
import CoreGraphics

@main enum ScenePersistentColorAttachmentHarness {
    static func main() throws {
        let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
        typealias Mapping = SceneDisplayMappingPostProcess
        MWXArmPipelineFault(device, 0)
        let mapping = Mapping(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)!
        let preparedPipelines = MWXPipelineAttempts()
        func texture(_ w: Int, _ h: Int, format: MTLPixelFormat = .rgba16Float,
                     usage: MTLTextureUsage = [.shaderRead, .renderTarget]) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: w, height: h, mipmapped: false)
            d.storageMode = .shared; d.usage = usage
            return device.makeTexture(descriptor: d)!
        }
        func fill(_ target: MTLTexture, _ values: [Float16]) {
            values.withUnsafeBytes { target.replace(region: MTLRegionMake2D(
                0, 0, target.width, target.height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: target.width * 8) }
        }
        func read(_ target: MTLTexture) -> [Float16] {
            var values = [Float16](repeating: 0, count: target.width * target.height * 4)
            values.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,
                bytesPerRow: target.width * 8, from: MTLRegionMake2D(
                    0, 0, target.width, target.height), mipmapLevel: 0) }
            return values
        }
        func sameBits(_ a: [Float16], _ b: [Float16]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { pair in pair.0.bitPattern == pair.1.bitPattern }
        }
        func mode(_ pass: Mapping, _ target: MTLTexture, clear: Bool = true,
                  persistence: Bool = false, competing: () -> Bool = { false }) -> Mapping.Input {
            pass.input(for: target, clearEnabled: clear, hasPersistentSceneColor: persistence,
                hasCompetingColorLeases: competing())
        }
        func keepsSampledInputWithoutCheckingCompetition(
            _ pass: Mapping, _ target: MTLTexture, clear: Bool = true, persistence: Bool = false
        ) -> Bool {
            var checked = false
            let input = mode(pass, target, clear: clear, persistence: persistence) {
                checked = true
                return false
            }
            return input == .textureSource && !checked
        }
        let probe = texture(5, 8)
        let supported = mapping.attachmentDraw(for: probe, output: .sRGB) != nil
        var admission: [String: Bool] = [:], pixels: [String: Bool] = [:], faults: [String: Bool] = [:]
        admission["unclearedInputSkipsCompetitionCheck"] =
            keepsSampledInputWithoutCheckingCompetition(mapping, probe, clear: false)
        admission["persistentInputSkipsCompetitionCheck"] =
            keepsSampledInputWithoutCheckingCompetition(mapping, probe, persistence: true)
        for competing in [false, true] {
            var checks = 0
            let input = mode(mapping, probe) {
                checks += 1
                return competing
            }
            let expected: Mapping.Input = supported && !competing ? .colorAttachment : .textureSource
            admission["competition-\(competing)-choosesInput"] = input == expected
                && checks == (supported ? 1 : 0)
        }
        admission["nonRenderTargetSkipsCompetitionCheck"] =
            keepsSampledInputWithoutCheckingCompetition(mapping, texture(5, 8, usage: .shaderRead))
        for format: MTLPixelFormat in [.bgra8Unorm, .rgba8Unorm_srgb] {
            let pass = Mapping(device: device, pixelFormat: format, hdrEnabled: true)!
            admission["format-\(format.rawValue)-skipsCompetitionCheck"] =
                keepsSampledInputWithoutCheckingCompetition(pass, texture(5, 8, format: format))
        }
        MWXArmPipelineFault(device, 0)
        admission["nonHDRPreparesNoPipeline"] = Mapping(device: device,
            pixelFormat: .rgba16Float, hdrEnabled: false) == nil && MWXPipelineAttempts() == 0

        // Actual pool counterexample, in eight-byte units: G40/T40/Z50/source20.
        // Coupling keeps legacy. Pinned G/T reject Z, then the original source fits.
        let budgetPool = SceneOffscreenTexturePool(device: device, pixelFormat: .rgba16Float,
            maxDimension: 64, residentByteBudget: 800)
        let budgetBuffer = queue.makeCommandBuffer()!
        let coupledMode = mode(mapping, probe, competing: { true })
        let protected = budgetPool.reserveCompositionTargets(
            dimensions: [(8, 5), (5, 8)], commandBuffer: budgetBuffer)!
        let declinedShadow = budgetPool.reserveModelShadow(slot: 0,
            width: 10, height: 10, commandBuffer: budgetBuffer)
        let admittedSource = budgetPool.reserveSourceMaterial(layerID: 91,
            width: 4, height: 5, commandBuffer: budgetBuffer)
        admission["realBudgetKeepsOldSourceAndShadowQualification"] = coupledMode == .textureSource
            && declinedShadow == nil && admittedSource != nil && budgetPool.residentByteCost == 800
        protected.forEach { $0.pin.release() }; admittedSource?.pin.release(); budgetPool.reset()

        let unprotectedBuffer = queue.makeCommandBuffer()!
        let graph = budgetPool.reserveCompositionTargets(dimensions: [(8, 5)], commandBuffer: unprotectedBuffer)!
        let earlyShadow = budgetPool.reserveModelShadow(slot: 0,
            width: 10, height: 10, commandBuffer: unprotectedBuffer)
        let starvedSource = budgetPool.reserveSourceMaterial(layerID: 91,
            width: 4, height: 5, commandBuffer: unprotectedBuffer)
        admission["droppingSampledScratchAloneLetsShadowStarveSource"] =
            earlyShadow != nil && starvedSource == nil && budgetPool.residentByteCost == 720
        graph.forEach { $0.pin.release() }; earlyShadow?.pin.release(); starvedSource?.pin.release()
        budgetPool.reset()
        admission["budgetCancellationReleasesAllResidency"] = budgetPool.residentByteCost == 0

        // At 960 bytes the graph (320) and snapshot pair (640) could fill the
        // pool. Holding the source (160) first keeps it resident in both arms.
        for (name, budget, admitsSnapshot) in [("tight", 960, false), ("ample", 1120, true)] {
            let pool = SceneOffscreenTexturePool(device: device, pixelFormat: .rgba16Float,
                maxDimension: 64, residentByteBudget: budget)
            let buffer = queue.makeCommandBuffer()!
            let graph = pool.reserveCompositionTargets(dimensions: [(8, 5)], commandBuffer: buffer)!
            let source = pool.reserveSourceMaterial(layerID: 91, width: 4, height: 5, commandBuffer: buffer)!
            let snapshot = pool.reserveSceneColor(width: 5, height: 8, intent: .snapshot)
            let residentCost = admitsSnapshot ? 1120 : 480
            admission["\(name)-sourceKeepsPriorityOverSnapshot"] = (snapshot != nil) == admitsSnapshot
                && pool.residentByteCost == residentCost

            let target = texture(5, 8)
            let inputMode = mode(mapping, target)
            admission["\(name)-budgetDoesNotChangeAttachmentAdmission"] =
                inputMode == (supported ? .colorAttachment : .textureSource)
            if supported {
                fill(target, Array(repeating: [Float16(0.5), 1, 4, 0.5], count: 40).flatMap { $0 })
                MWXArmBlitFault(buffer, 0)
                let encoded = mapping.attachmentDraw(for: target, output: .sRGB)!
                    .encodePass(target: target, commandBuffer: buffer)
                buffer.commit(); buffer.waitUntilCompleted()
                let expected: [Float16] = Array(repeating: [Float16(0.5), 1, 1, 0.5], count: 40).flatMap { $0 }
                pixels["\(name)-sourcePriorityStillAllowsNoCopyDisplay"] = encoded
                    && buffer.status == .completed && MWXBlitAttempts() == 0
                    && pool.residentByteCost == residentCost && sameBits(read(target), expected)
                MWXArmBlitFault(buffer, 0)
            }
            pool.reset()
            admission["\(name)-resetRetainsPinnedResources"] = pool.residentByteCost == residentCost
            graph.forEach { $0.pin.release() }; source.pin.release(); snapshot?.release()
            admission["\(name)-releaseRetiresAllResources"] = pool.residentByteCost == 0
        }

        var comparedPixels = 0
        if supported {
            let encodedSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!
            let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            let channels: [Float16] = [0, 0.01, 0.25, 0.5, 0.75, 1, 1.25, 2, 4,
                -1, .nan, .infinity, -.infinity, .greatestFiniteMagnitude]
            var exact = true, oracle = true, sourceKept = true, alphaKept = true
            for (w, h) in [(1, 1), (3, 7), (31, 17), (45, 23)] {
                var input: [Float16] = []
                for y in 0..<h { for x in 0..<w {
                    let i = x * 7 + y * 13
                    input += [channels[i % channels.count], channels[(i + 3) % channels.count],
                        channels[(i + 7) % channels.count], [Float16(0), 0.25, 0.5, 1][i % 4]]
                } }
                let outputs: [Mapping.Output] = [.sRGB, .extendedLinearSRGB(headroom: 1),
                    .extendedLinearSRGB(headroom: 1.2), .extendedLinearSRGB(headroom: 4),
                    .extendedLinearSRGB(headroom: 16), .extendedLinearSRGB(headroom: 0),
                    .extendedLinearSRGB(headroom: .nan), .extendedLinearSRGB(headroom: .infinity)]
                for output in outputs {
                    let source = texture(w, h), native = texture(w, h, usage: .renderTarget), reference = texture(w, h)
                    fill(source, input); fill(native, input)
                    let cb = queue.makeCommandBuffer()!
                    precondition(mapping.encode(source: source, target: reference,
                        commandBuffer: cb, output: output))
                    precondition(mapping.attachmentDraw(for: native, output: output)!
                        .encodePass(target: native, commandBuffer: cb))
                    cb.commit(); cb.waitUntilCompleted()
                    precondition(cb.status == .completed && cb.error == nil)
                    let actual = read(native), original = read(source)
                    exact = exact && sameBits(actual, read(reference))
                    sourceKept = sourceKept && sameBits(original, input)
                    for i in actual.indices {
                        if i % 4 == 3 {
                            alphaKept = alphaKept && actual[i].bitPattern == input[i].bitPattern
                        } else {
                            let v = Float(input[i]), expected: Float
                            if !v.isFinite || v <= 0 { expected = 0 }
                            else if !output.isLinear { expected = min(v, 1) }
                            else {
                                let color = CGColor(colorSpace: encodedSpace,
                                    components: [CGFloat(v), CGFloat(v), CGFloat(v), 1])!
                                expected = min(output.uniform, Float(color.converted(to: linearSpace,
                                    intent: .relativeColorimetric, options: nil)!.components![0]))
                            }
                            oracle = oracle && actual[i].isFinite
                                && abs(Float(actual[i]) - expected) <= 0.002 * max(1, expected)
                        }
                    }
                    comparedPixels += w * h
                }
            }
            pixels["allPixelsEdgesAndStripDiagonalBitExactWithDistinctRoute"] = exact
            pixels["SDRAndPublicColorSyncOracle"] = oracle
            pixels["distinctSourceUnchanged"] = sourceKept
            pixels["allAlphaBitsPreserved"] = alphaKept
            pixels["noPipelineCompilationDuringPixelEncoding"] = MWXPipelineAttempts() == 0

            // Exercise the real HDR Bloom producer before either display input.
            // Nonzero neighboring pixels prove Bloom ran, rather than only
            // checking authored metadata or a successful owner construction.
            let bloom = SceneBloomPostProcess(device: device,
                pixelFormat: .rgba16Float, hdrEnabled: true)!
            let configuration = SceneBloomConfiguration(enabled: true, strength: 1,
                threshold: 0.65, tint: SIMD3(1, 1, 1), hdr: .init(strength: 1,
                    threshold: 1, scatter: 0.7, feather: 1, iterations: 2))
            typealias Coordinator = SceneResolvedMaterialSubmissionCoordinator
            let bloomOwner = Coordinator(device: device,
                capabilities: try .init(admissionCandidates: [], materialCatalog: .init(entries: [:], resourceDemandIssues: [])),
                capturesExecutionObservations: false, logSink: { _ in })
            let hdrRenderer = SceneMetalRenderer(renderDescriptor: .init(hdrEnabled: true,
                camera: .init(clearColor: [0, 0, 0], bloom: configuration)),
                imageCompositor: .init(resolvedMaterialRuntime: bloomOwner),
                bloomPostProcess: bloom, displayMappingPostProcess: mapping)
            let bloomPrepared = MWXPipelineAttempts()
            var frameIndex: UInt64 = 20
            let iterations: SceneDynamicTarget = .scene(.bloomHDRIterations)
            let bloomEnabled: SceneDynamicTarget = .scene(.bloomEnabled)
            let strength: SceneDynamicTarget = .scene(.bloomHDRStrength)
            let bloomDefinitions: [SceneDynamicTargetDefinition] = [
                .init(target: iterations, valueType: .scalar, authoredValue: .scalar(2)),
                .init(target: bloomEnabled, valueType: .bool, authoredValue: .bool(true)),
                .init(target: strength, valueType: .scalar, authoredValue: .scalar(1))
            ]
            func renderBloomTerminal(_ target: MTLTexture, output: Mapping.Output,
                                     request: Mapping.HDRRequest, faultIndex: UInt = 0,
                                     values: [SceneDynamicTarget: SceneDynamicValue] = [:])
                -> (attempts: Int, use: ScenePostProcessingUse?) {
                frameIndex += 1
                let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: frameIndex,
                    generation: frameIndex, definitions: bloomDefinitions, userValues: values).snapshot
                bloomOwner.beginFrame(textureSnapshot: .init(frameEpoch: frameIndex, frameIndex: frameIndex, entries: [:]),
                    dynamicSnapshot: snapshot, frameInputs: .init(frameIndex: frameIndex,
                        screenSize: CGSize(width: target.width, height: target.height), sceneTime: 0,
                        dayTime: 0, frameTime: 1 / 60, pointerCurrentNDC: .zero, pointerPreviousNDC: .zero))
                let cb = queue.makeCommandBuffer()!
                MWXArmEncoderFault(cb, faultIndex)
                var terminalUse: ScenePostProcessingUse?
                precondition(hdrRenderer.encodeTerminalColor(sourceCompleted: true, sceneColor: nil,
                    target: target, offscreenTexturePool: nil, bloom: configuration.resolving(snapshot), commandBuffer: cb,
                    output: output, input: mode(mapping, target), displayHDRRequest: request,
                    observePostProcessing: { terminalUse = $0 }) == nil)
                let attempts = MWXEncoderAttempts()
                MWXArmEncoderFault(cb, 0)
                cb.commit(); cb.waitUntilCompleted()
                precondition(cb.status == .completed && cb.error == nil)
                if let record = bloomOwner.commandBufferRecords[ObjectIdentifier(cb)] {
                    bloomOwner.completeCommandBuffer(identity: ObjectIdentifier(cb), observationID: record.observationID, status: .completed)
                }
                return (Int(attempts), terminalUse)
            }
            var bloomExact = true, bloomChangedPixels = true
            for (index, output) in [Mapping.Output.sRGB, .extendedLinearSRGB(headroom: 4)].enumerated() {
                let w = 41, h = 29
                var input = [Float16](repeating: 0, count: w * h * 4)
                for i in 0..<(w * h) { input[i * 4 + 3] = 0.5 }
                // A bright region survives the producer's downsample/threshold.
                // A single texel can legitimately fall below that threshold.
                for y in (h / 2 - 3)...(h / 2 + 3) {
                    for x in (w / 2 - 3)...(w / 2 + 3) {
                        let i = (y * w + x) * 4
                        input[i] = 4; input[i + 1] = 2; input[i + 2] = 1.5
                    }
                }
                let native = texture(w, h), original = texture(w, h), reference = texture(w, h)
                fill(native, input); fill(original, input)
                let producer = queue.makeCommandBuffer()!
                MWXArmEncoderFault(producer, 0)
                precondition(bloom.encode(configuration: configuration, source: native, commandBuffer: producer))
                let bloomPasses = Int(MWXEncoderAttempts())
                precondition(bloomPasses > 1)
                precondition(bloom.encode(configuration: configuration, source: original, commandBuffer: producer))
                producer.commit(); producer.waitUntilCompleted()
                precondition(producer.status == .completed && producer.error == nil)
                let prepared = read(native)
                bloomChangedPixels = bloomChangedPixels && prepared.indices.contains {
                    $0 % 4 != 3 && input[$0] == 0 && prepared[$0] > 0
                }
                let terminal = queue.makeCommandBuffer()!
                let draw = mapping.attachmentDraw(for: native, output: output)!
                precondition(draw.encodePass(target: native, commandBuffer: terminal))
                precondition(mapping.encode(source: original, target: reference, commandBuffer: terminal, output: output))
                let mappedWithoutBloom = texture(w, h)
                fill(mappedWithoutBloom, input)
                precondition(draw.encodePass(target: mappedWithoutBloom, commandBuffer: terminal))
                terminal.commit(); terminal.waitUntilCompleted()
                precondition(terminal.status == .completed && terminal.error == nil)
                bloomExact = bloomExact && sameBits(read(native), read(reference))
                let merged = texture(w, h)
                fill(merged, input)
                let request: Mapping.HDRRequest = output.isLinear ? .enabled : .off
                let result = renderBloomTerminal(merged, output: output, request: request)
                let outputUse: ScenePostProcessingUse.Display = output.isLinear ? .edr : .sdr
                pixels["combinedBloom-\(index)-matchesAndSavesOnePass"] = result.attempts == bloomPasses
                    && result.use == .init(hdrWorkingSpace: true, bloom: .hdr, display: outputUse)
                    && sameBits(read(merged), read(reference))
                for failure in [1, bloomPasses] {
                    fill(merged, input)
                    let result = renderBloomTerminal(merged, output: output, request: request, faultIndex: UInt(failure))
                    faults["bloom-\(index)-encoder-\(failure)-stillMaps"] = result.attempts == failure + 1
                        && result.use == .init(hdrWorkingSpace: true, bloom: .unavailable, display: outputUse)
                        && sameBits(read(merged), read(mappedWithoutBloom))
                }
                comparedPixels += w * h
            }
            pixels["actualBloomChangesNeighborsBeforeBitExactDisplayInputs"] = bloomExact && bloomChangedPixels
            pixels["postBloomDisplayInputsBitExact"] = bloomExact
            pixels["HDRBloomWritesPreviouslyBlackNeighbors"] = bloomChangedPixels
            let neutralTarget = texture(5, 8)
            let neutralInput = [Float16(0.5), 0.25, 2, 0.375]
            let lowControls: [(String, Double, Bool, Mapping.HDRRequest, Float, ScenePostProcessingUse)] = [
                ("zero", 0, true, .off, 0.5, .init(hdrWorkingSpace: true, bloom: .inactive, display: .sdr)),
                ("fraction", 1.9, true, .off, 0.5, .init(hdrWorkingSpace: true, bloom: .inactive, display: .sdr)),
                ("authorDisabled", 1.9, false, .off, 0.214041,
                 .init(hdrWorkingSpace: true, bloom: .inactive, display: .sdr)),
                ("edrWithNoHeadroom", 1.9, true, .enabled, 0.214041,
                 .init(hdrWorkingSpace: true, bloom: .inactive, display: .limitedHeadroom)),
                ("returnToTwo", 2, true, .off, 0.214041,
                 .init(hdrWorkingSpace: true, bloom: .inactive, display: .sdr))
            ]
            for (name, count, enabled, request, expectedRed, use) in lowControls {
                fill(neutralTarget, Array(repeating: neutralInput, count: 40).flatMap { $0 })
                let result = renderBloomTerminal(neutralTarget, output: .extendedLinearSRGB(headroom: 1),
                    request: request,
                    values: [iterations: .scalar(count), bloomEnabled: .bool(enabled), strength: .scalar(0)])
                let rgb = read(neutralTarget)
                pixels["hdrIterationTerminal-\(name)"] = abs(Float(rgb[0]) - expectedRed) < 0.001
                    && rgb[2] == 1 && rgb[3] == neutralInput[3]
                    && result.use == use && result.attempts == 1
            }
            pixels["preparedBloomAndDisplayEncodingDoNotCompile"] = MWXPipelineAttempts() == bloomPrepared

            // Optional PSO/function failures keep the mandatory owner and transfer.
            MWXArmPipelineFault(device, 2)
            let noOptionalPipeline = Mapping(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)
            let attempts = MWXPipelineAttempts(); MWXArmPipelineFault(device, 0)
            faults["optionalPipelineFailureKeepsRequiredOwner"] = noOptionalPipeline != nil
                && attempts == 2 && keepsSampledInputWithoutCheckingCompetition(noOptionalPipeline!, probe)
            MWXArmMissingAttachmentFunction(device.makeDefaultLibrary()!, true)
            let noOptionalFunction = Mapping(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)
            let missing = MWXMissingFunctionAttempts()
            MWXArmMissingAttachmentFunction(device.makeDefaultLibrary()!, false)
            faults["missingOptionalFunctionKeepsRequiredOwner"] = noOptionalFunction != nil
                && missing == 1 && keepsSampledInputWithoutCheckingCompetition(noOptionalFunction!, probe)
            for (index, pass) in [noOptionalPipeline!, noOptionalFunction!].enumerated() {
                let cb = queue.makeCommandBuffer()!, src = texture(5, 8), dst = texture(5, 8)
                fill(src, Array(repeating: [Float16(0.5), 1, 4, 1], count: 40).flatMap { $0 })
                precondition(pass.encode(source: src, target: dst, commandBuffer: cb,
                    output: .extendedLinearSRGB(headroom: 4)))
                cb.commit(); cb.waitUntilCompleted()
                let values = read(dst)
                faults["preparationFailure-\(index)-stillDecodesTransfer"] = cb.status == .completed
                    && abs(Float(values[0]) - 0.214041) < 0.001 && values[2] == 4 && values[3] == 1
            }

            // Real terminal, pool and submission owners. No graph/history is invented.
            let owner = Coordinator(device: device, capabilities: try .init(admissionCandidates: [],
                materialCatalog: .init(entries: [:], resourceDemandIssues: [])),
                capturesExecutionObservations: false, logSink: { _ in })
            let pool = SceneOffscreenTexturePool(device: device, pixelFormat: .rgba16Float,
                maxDimension: 64, residentByteBudget: 320)
            let renderer = SceneMetalRenderer(renderDescriptor: .init(hdrEnabled: true,
                camera: .init(clearColor: [0, 0, 0], bloom: .disabled)),
                imageCompositor: .init(resolvedMaterialRuntime: owner),
                bloomPostProcess: nil, displayMappingPostProcess: mapping)
            for (index, output) in [Mapping.Output.sRGB, .extendedLinearSRGB(headroom: 4),
                                    .extendedLinearSRGB(headroom: 4)].enumerated() {
                let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: UInt64(index),
                    generation: UInt64(index), definitions: []).snapshot
                owner.beginFrame(textureSnapshot: .init(frameEpoch: UInt64(index),
                    frameIndex: UInt64(index), entries: [:]), dynamicSnapshot: snapshot,
                    frameInputs: .init(frameIndex: UInt64(index), screenSize: CGSize(width: 5, height: 8),
                        sceneTime: Float(index), dayTime: 0, frameTime: 1 / 60,
                        pointerCurrentNDC: .zero, pointerPreviousNDC: .zero))
                let cb = queue.makeCommandBuffer()!, target = texture(5, 8)
                let input: [Float16] = Array(repeating: [0.5, 1, 4, 1], count: 40).flatMap { $0 }
                fill(target, input)
                let capacity = pool.reserveCompositionTargets(dimensions: [(8, 5)], commandBuffer: cb)!
                MWXArmBlitFault(cb, 0)
                MWXArmEncoderFault(cb, index < 2 ? 1 : 0)
                let outcome = renderer.encodeTerminalColor(sourceCompleted: true, sceneColor: nil, target: target,
                    offscreenTexturePool: pool, bloom: renderer.renderDescriptor.camera.bloom, commandBuffer: cb,
                    output: output, input: mode(mapping, target))
                let encoderAttempts = MWXEncoderAttempts(); MWXArmEncoderFault(cb, 0)
                faults["terminal-\(index)-usesNoCopyOrExtraCapacity"] =
                    MWXBlitAttempts() == 0 && pool.residentByteCost == 320 && encoderAttempts == 1
                if index == 1 {
                    faults["linearEncoderFailureRejectsSubmission"] = outcome == .dropped(
                        reasonCode: "scene-linear-display-export-unavailable")
                    owner.cancelUnsubmittedFrame(on: cb); _ = owner.endFrame()
                    faults["linearFailureDoesNotEnqueueUnconvertedColor"] = cb.status == .notEnqueued
                        && owner.pendingSubmissions.isEmpty && sameBits(read(target), input)
                } else {
                    cb.commit(); cb.waitUntilCompleted()
                    faults["terminal-\(index)-completes"] = outcome == nil && cb.status == .completed
                    if index == 0 { faults["SDREncoderFailureKeepsSafeOriginal"] = sameBits(read(target), input) }
                    else { faults["nextFrameRecoversLinearMapping"] =
                        abs(Float(read(target)[0]) - 0.214041) < 0.001 && read(target)[2] == 4 }
                }
                capacity.forEach { $0.pin.release() }; pool.reset()
                faults["terminal-\(index)-releasesResidency"] = pool.residentByteCost == 0
            }
            faults["terminalNeverRetainsHistory"] = owner.completedSceneColor == nil
            // A real main-clear failure supplies the existing completion fact
            // to the real terminal. Test both display inputs without prefilling.
            for (i, inputMode) in [Mapping.Input.colorAttachment, .textureSource].enumerated() {
                let storage = SceneOffscreenTexturePool(device: device, pixelFormat: .rgba16Float,
                    maxDimension: 64, residentByteBudget: 1_048_576)
                for fails in [true, false] {
                    let frame = UInt64(10 + i * 2 + (fails ? 0 : 1))
                    let snapshot = SceneDynamicSnapshotResolver().resolve(
                        frameIndex: frame, generation: frame, definitions: []).snapshot
                    owner.beginFrame(textureSnapshot: .init(frameEpoch: frame, frameIndex: frame, entries: [:]),
                        dynamicSnapshot: snapshot, frameInputs: .init(frameIndex: frame,
                            screenSize: CGSize(width: 5, height: 8), sceneTime: Float(frame),
                            dayTime: 0, frameTime: 1 / 60,
                            pointerCurrentNDC: .zero, pointerPreviousNDC: .zero))
                    let cb = queue.makeCommandBuffer()!, target = texture(5, 8)
                    let main = SceneMainPassEncoder(commandBuffer: cb, target: target,
                        clearColor: MTLClearColorMake(0.5, 1, 4, 1), clearEnabled: true)
                    MWXArmEncoderFault(cb, fails ? 1 : 0)
                    let ready = main.finishEnsuringClear(), attempts = MWXEncoderAttempts()
                    let outcome = renderer.encodeTerminalColor(sourceCompleted: ready,
                        sceneColor: nil, target: target, offscreenTexturePool: storage,
                        bloom: renderer.renderDescriptor.camera.bloom, commandBuffer: cb,
                        output: .extendedLinearSRGB(headroom: 4), input: inputMode)
                    let finalAttempts = MWXEncoderAttempts(); MWXArmEncoderFault(cb, 0)
                    if fails {
                        faults["main-\(i)-failureRejectsBothInputsBeforeReading"] = !ready
                            && attempts == 1 && finalAttempts == 1 && storage.residentByteCost == 0
                            && outcome == .dropped(reasonCode: "scene-color-main-encoder-unavailable")
                            && cb.status == .notEnqueued
                        owner.cancelUnsubmittedFrame(on: cb); _ = owner.endFrame()
                    } else {
                        let observation = owner.commandBufferRecords[ObjectIdentifier(cb)]?.observationID
                        cb.commit(); cb.waitUntilCompleted()
                        if let observation {
                            owner.completeCommandBuffer(identity: ObjectIdentifier(cb),
                                observationID: observation, status: .completed)
                        }
                        faults["main-\(i)-nextFrameRecovers"] = ready && outcome == nil
                            && cb.status == .completed && abs(Float(read(target)[0]) - 0.214041) < 0.001
                            && read(target)[2] == 4
                    }
                    main.cancelCompositionPins(); storage.reset()
                    faults["main-\(i)-\(fails)-doesNotLeak"] = storage.residentByteCost == 0
                        && owner.pendingSubmissions.isEmpty
                }
            }
        }
        let result: [String: Any] = ["nativeSupported": supported, "preparedPipelines": preparedPipelines,
            "comparedPixels": comparedPixels, "admissionChecks": admission,
            "pixelChecks": pixels, "failureChecks": faults]
        print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
                     encoding: .utf8)!)
    }
}
