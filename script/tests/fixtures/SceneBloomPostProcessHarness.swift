import Foundation
import Metal
import simd

// This fixture never reserves composition groups; history tests use real pins.
final class SceneGraphRenderTargetResidencyPin {
  func release() { fatalError("unexpected composition pin in Bloom fixture") }
}

enum SceneGPUCensus {
  static func recordMainPassRender(usesDepth: Bool) {}
}

@main enum Harness {
  static func main() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      fatalError("Metal unavailable")
    }
    MWXArmPipelineFault(device, 0)
    let bloom = SceneBloomPostProcess(device: device)!
    let preparedCount = MWXPipelineAttempts()
    func render(
      _ w: Int, _ h: Int, strength: Float, threshold: Float, enabled: Bool = true, phase: Int = 0, failEncoder: Int = 0,
      configuration: SceneBloomConfiguration? = nil,
      flatBlock: (value: UInt8, bounds: SIMD4<Int>)? = nil
    ) -> [String: Any] {
      var bytes = [UInt8](repeating: 0, count: w * h * 4)
      for y in 0..<h {
        for x in 0..<w {
          let i = (y * w + x) * 4
          if let flatBlock {
            let b = flatBlock.bounds
            let value = x >= b.x && x < b.z && y >= b.y && y < b.w ? flatBlock.value : 0
            bytes[i] = value
            bytes[i + 1] = value
            bytes[i + 2] = value
            bytes[i + 3] = 255
          } else {
            let high = abs(x - w / 2 - phase) < w / 12 && abs(y - h / 3) < h / 10
            bytes[i] = high ? 255 : UInt8((x * 37 + y * 13 + phase) % 100)
            bytes[i + 1] = high ? 230 : UInt8((x * 17 + y * 23 + phase) % 80)
            bytes[i + 2] = high ? 250 : UInt8((x * 7 + y * 43 + phase) % 120)
            bytes[i + 3] = UInt8(100 + (x + y) % 156)
          }
        }
      }
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
      desc.storageMode = .shared
      desc.usage = [.shaderRead, .renderTarget]
      let source = device.makeTexture(descriptor: desc)!
      bytes.withUnsafeBytes {
        source.replace(
          region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!,
          bytesPerRow: w * 4)
      }
      let cb = queue.makeCommandBuffer()!
      MWXArmEncoderFault(cb, UInt(failEncoder))
      let encoded = bloom.encode(
        configuration: configuration ?? .init(
          enabled: enabled, strength: strength, threshold: threshold, tint: SIMD3(1, 1, 1)),
        source: source, commandBuffer: cb)
      cb.commit()
      cb.waitUntilCompleted()
      precondition(cb.status == .completed && cb.error == nil)
      var output = [UInt8](repeating: 0, count: bytes.count)
      output.withUnsafeMutableBytes {
        source.getBytes(
          $0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
      }
      var changed = 0
      var alphaChanges = 0
      var darkened = 0
      var maxDelta = 0
      for i in bytes.indices {
        let delta = Int(output[i]) - Int(bytes[i])
        if delta != 0 {
          if i % 4 == 3 {
            alphaChanges += 1
          } else {
            changed += 1
            if delta < 0 { darkened += 1 }
            maxDelta = max(maxDelta, abs(delta))
          }
        }
      }
      var report: [String: Any] = [
        "encoded": encoded, "changedRGB": changed, "changedAlpha": alphaChanges,
        "encoderAttempts": MWXEncoderAttempts(),
        "darkened": darkened, "maxDelta": maxDelta,
      ]
      if let flatBlock {
        let b = flatBlock.bounds, centerX = (b.x + b.z) / 2, centerY = (b.y + b.w) / 2
        let distances = [1, 4, 8, 16, 24, 32, 40]
        report["profileX"] = distances.map { Int(output[(centerY * w + b.z - 1 + $0) * 4 + 2]) }
        report["profileY"] = distances.map { Int(output[((b.w - 1 + $0) * w + centerX) * 4 + 2]) }
        let center = (centerY * w + centerX) * 4
        report["centerBGRA"] = Array(output[center..<center + 4]).map(Int.init)
      }
      return report
    }
    var results: [String: Any] = [:]
    for (name, w, h) in [("small", 237, 149), ("large", 3024, 1964), ("tiny", 3, 2)] {
      results[name + "Zero"] = render(w, h, strength: 0, threshold: 1)
      results[name + "Threshold"] = render(w, h, strength: 1, threshold: 1)
      results[name + "Disabled"] = render(w, h, strength: 1, threshold: 0.3, enabled: false)
    }
    results["aboveCeiling"] = render(400, 240, strength: 1, threshold: 1.5)
    results["belowCeiling"] = render(400, 240, strength: 16_777_216, threshold: Float(1).nextDown,
      flatBlock: (255, SIMD4(120, 70, 280, 170)))
    results["unsafeGain"] = render(400, 240, strength: 1, threshold: 1,
      configuration: .init(enabled: true, strength: 1e20, threshold: 1, tint: SIMD3(1, 1e20, 1)))
    results["positive"] = render(400, 240, strength: 1, threshold: 0.3)
    results["reuseZero"] = render(400, 240, strength: 0, threshold: 0, phase: 13)
    results["reusePositive"] = render(400, 240, strength: 1, threshold: 0.3, phase: 13)
    results["ldrGray1210"] = render(1210, 786, strength: 1, threshold: 0.1,
      flatBlock: (128, SIMD4(352, 140, 858, 646)))
    results["ldrWhite1210"] = render(1210, 786, strength: 1, threshold: 0.1,
      flatBlock: (255, SIMD4(352, 140, 858, 646)))
    results["ldrWhite800"] = render(800, 450, strength: 1, threshold: 0.1,
      flatBlock: (255, SIMD4(255, 80, 545, 370)))
    for index in 1...4 {
      _ = render(400, 240, strength: 1, threshold: 0.3, phase: index)
      results["fault\(index)"] = render(400, 240, strength: 1, threshold: 0.3,
        phase: index + 37, failEncoder: index)
      results["recovery\(index)"] = render(400, 240, strength: 1, threshold: 0.3,
        phase: index + 37)
    }
    func property(_ key: String, _ kind: SceneUserPropertyKind,
                  _ value: SceneUserPropertyValue) -> SceneUserPropertyDefinition {
      .init(key: key, title: key, kind: kind, runtimeType: kind.rawValue,
        order: 0, index: nil, minimumValue: nil, maximumValue: nil,
        stepValue: nil, allowsFractionalValues: true, fractionalPrecision: nil,
        displayCondition: nil, defaultValue: value, options: [])
    }
    let report = SceneUserPropertyBindingParser().parse(root: ["general": [
      "bloom": ["user": "enabled", "value": false],
      "bloomstrength": ["user": "strength", "value": 0.5],
      "bloomthreshold": ["user": "threshold", "value": 0.3],
      "bloomtint": ["user": "tint", "value": "1 1 1"],
    ]])
    let compilation = ScenePropertyBindingCompiler().compile(report: report,
      catalog: .init(definitions: [property("enabled", .bool, .bool(false)),
        property("strength", .slider, .number(0.5)),
        property("threshold", .slider, .number(0.3)),
        property("tint", .color, .string("1 1 1"))]))
    results["bindingAdmitted"] = report.diagnostics.isEmpty
      && compilation.program.instructions.count == 4
      && compilation.program.rebuildRequiredPropertyKeys.isEmpty
    func resolved(_ values: [String: SceneUserPropertyValue]) -> SceneBloomConfiguration {
      let evaluation = compilation.program.evaluate(effectiveValues: values)
      let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 2, generation: 1,
        definitions: compilation.program.definitions, userValues: evaluation.userValues).snapshot
      return SceneBloomConfiguration.disabled.resolving(snapshot)
    }
    let on: [String: SceneUserPropertyValue] = ["enabled": .bool(true),
      "strength": .number(0.5), "threshold": .number(0.3), "tint": .string("1 1 1")]
    var off = on; off["enabled"] = .bool(false)
    var zero = on; zero["strength"] = .number(0)
    var threshold = on; threshold["threshold"] = .number(1)
    var tint = on; tint["tint"] = .string("0 0 0")
    var partial = on; partial["tint"] = .string("0 0 1")
    var extreme = tint; extreme["strength"] = .number(Double(Float.greatestFiniteMagnitude))
    for (name, values) in [("On", on), ("Off", off), ("Zero", zero),
                            ("Threshold", threshold), ("Tint", tint), ("OnAgain", on),
                            ("PartialTint", partial), ("ExtremeTint", extreme)] {
      results["dynamic" + name] = render(400, 240, strength: 0, threshold: 1,
        enabled: false, configuration: resolved(values))
    }
    var invalid = on; invalid["strength"] = .number(.infinity)
    invalid["tint"] = .string("1 NaN 0")
    results["invalidFallsBack"] = resolved(invalid).strength == 0.5
      && resolved(invalid).tint == SIMD3<Float>(1, 1, 1)
    var overflow = on; overflow["strength"] = .number(Double.greatestFiniteMagnitude)
    results["floatOverflowFallsBack"] = resolved(overflow).strength == 1
    let comboRoot: [String: Any] = ["general": [
      "bloom": ["user": ["name": "mode", "condition": "glow"], "value": false]]]
    let comboCatalog = SceneUserPropertyDefinitionParser().parse(projectRoot: ["general": ["properties": [
      "mode": ["type": "combo", "value": "plain", "options": [
        ["label": "plain", "value": "plain"], ["label": "glow", "value": "glow"]]]]]])
    let combo = ScenePropertyBindingCompiler().compile(
      report: SceneUserPropertyBindingParser().parse(root: comboRoot), catalog: comboCatalog)
    results["comboAdmitted"] = combo.diagnostics.isEmpty && combo.program.instructions.count == 1
    for mode in ["plain", "glow", "plain"] {
      let evaluation = combo.program.evaluate(effectiveValues: ["mode": .string(mode)])
      let snapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 3, generation: 1,
        definitions: combo.program.definitions, userValues: evaluation.userValues).snapshot
      let config = SceneBloomConfiguration(enabled: false, strength: 1, threshold: 0.3,
        tint: SIMD3(1, 1, 1)).resolving(snapshot)
      results["combo" + mode] = render(400, 240, strength: 0, threshold: 1, configuration: config)
    }
    let hdrKeys = ["bloomhdrstrength", "bloomhdrthreshold", "bloomhdrscatter",
                   "bloomhdrfeather", "bloomhdriterations"]
    let hdrGeneral = Dictionary(uniqueKeysWithValues: hdrKeys.map {
      ($0, ["user": $0, "value": $0 == "bloomhdriterations" ? 3.0 : 0.5] as [String: Any])
    })
    let hdrCatalog = SceneUserPropertyDefinitionParser().parse(projectRoot: ["general": [
      "properties": Dictionary(uniqueKeysWithValues: hdrKeys.map {
        ($0, ["type": "slider", "value": $0 == "bloomhdriterations" ? 3.0 : 0.5,
              "min": 0.0, "max": 8.0] as [String: Any])
      })]])
    let hdrBindings = ScenePropertyBindingCompiler().compile(
      report: SceneUserPropertyBindingParser().parse(root: ["general": hdrGeneral]),
      catalog: hdrCatalog)
    results["hdrFieldsAdmitted"] = hdrBindings.diagnostics.isEmpty
      && hdrBindings.program.instructions.count == hdrKeys.count
    let authoredHDR = SceneBloomConfiguration(enabled: true, strength: 7, threshold: 0.1,
      tint: SIMD3(1, 1, 1), hdr: .init(strength: 0.25, threshold: 0.75,
        scatter: 1, feather: 0.5, iterations: 3))
    let hdrEvaluation = hdrBindings.program.evaluate(effectiveValues: [
      "bloomhdrstrength": .number(2), "bloomhdrthreshold": .number(1.5),
      "bloomhdrscatter": .number(2), "bloomhdrfeather": .number(0.25),
      "bloomhdriterations": .number(8)])
    let hdrSnapshot = SceneDynamicSnapshotResolver().resolve(frameIndex: 4, generation: 2,
      definitions: hdrBindings.program.definitions, userValues: hdrEvaluation.userValues).snapshot
    let resolvedHDR = authoredHDR.resolving(hdrSnapshot)
    results["hdrTypedConfiguration"] = resolvedHDR.strength == 7 && resolvedHDR.threshold == 0.1
      && resolvedHDR.hdr == .init(strength: 2, threshold: 1.5, scatter: 2,
        feather: 0.25, iterations: 8)
    let standardOnly = SceneBloomConfiguration(enabled: true, strength: 7, threshold: 0.1,
      tint: SIMD3(1, 1, 1)).resolving(hdrSnapshot)
    results["hdrDoesNotActivateStandardProfile"] = standardOnly.hdr == nil
      && standardOnly.strength == 7 && standardOnly.threshold == 0.1
    results["prepareOnce"] = preparedCount == 3 && MWXPipelineAttempts() == 3
    for index in 1...3 {
      MWXArmPipelineFault(device, UInt(index))
      let rejected = SceneBloomPostProcess(device: device)
      results["pipelineFailure\(index)"] = rejected == nil && MWXPipelineAttempts() == index
      MWXArmPipelineFault(device, 0)
      results["pipelineRecovery\(index)"] = SceneBloomPostProcess(device: device) != nil
        && MWXPipelineAttempts() == 3
    }
    let floatBloom = SceneBloomPostProcess(device: device, pixelFormat: .rgba16Float)!
    let fd = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba16Float, width: 32, height: 16, mipmapped: false)
    fd.usage = [.shaderRead, .renderTarget]
    fd.storageMode = .shared
    let ft = device.makeTexture(descriptor: fd)!
    var fp = [Float16](repeating: 0.5001, count: 32 * 16 * 4)
    for i in stride(from: 3, to: fp.count, by: 4) { fp[i] = 1 }
    fp.withUnsafeBytes { ft.replace(region: MTLRegionMake2D(0, 0, 32, 16),
      mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 32 * 8) }
    let fc = queue.makeCommandBuffer()!
    let encoded = floatBloom.encode(configuration: .init(enabled: true,
      strength: 1, threshold: 0.3, tint: SIMD3(1, 1, 1)), source: ft, commandBuffer: fc)
    fc.commit(); fc.waitUntilCompleted()
    var fr = [Float16](repeating: 0, count: fp.count)
    fr.withUnsafeMutableBytes { ft.getBytes($0.baseAddress!, bytesPerRow: 32 * 8,
      from: MTLRegionMake2D(0, 0, 32, 16), mipmapLevel: 0) }
    results["floatBloom"] = encoded && fc.status == .completed
      && fr[0] > fp[0] && fr[3] == 1 && fr.allSatisfy { $0.isFinite }
    let blackFloat = queue.makeCommandBuffer()!
    let blackFloatEncoded = floatBloom.encode(configuration: .init(enabled: true,
      strength: 1, threshold: 0.3, tint: .zero), source: ft, commandBuffer: blackFloat)
    blackFloat.commit(); blackFloat.waitUntilCompleted()
    results["floatBlackEncoded"] = blackFloatEncoded && blackFloat.status == .completed

    // ===== D2 display mapping (stage B first slice) =====
    let mapping = SceneDisplayMappingPostProcess(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)!
    func float16Texture(_ width: Int, _ height: Int, _ texels: [[Float16]])
      -> (texture: MTLTexture, bytes: [Float16]) {
      float16Texture(width, height, rgba: texels.flatMap { $0 })
    }
    func float16Texture(_ width: Int, _ height: Int, rgba: [Float16])
      -> (texture: MTLTexture, bytes: [Float16]) {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
      descriptor.usage = [.shaderRead, .renderTarget]
      descriptor.storageMode = .shared
      let texture = device.makeTexture(descriptor: descriptor)!
      rgba.withUnsafeBytes {
        texture.replace(
          region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
          withBytes: $0.baseAddress!, bytesPerRow: width * 8)
      }
      return (texture, rgba)
    }
    func readFloat16(_ texture: MTLTexture, _ width: Int, _ height: Int) -> [Float16] {
      var output = [Float16](repeating: 0, count: width * height * 4)
      output.withUnsafeMutableBytes {
        texture.getBytes(
          $0.baseAddress!, bytesPerRow: width * 8,
          from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
      }
      return output
    }
    @discardableResult
    func runMapping(
      _ pass: SceneDisplayMappingPostProcess?, _ source: MTLTexture, failEncoder: Int = 0
    ) -> Bool {
      let buffer = queue.makeCommandBuffer()!
      MWXArmEncoderFault(buffer, UInt(failEncoder))
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: source.pixelFormat, width: source.width, height: source.height, mipmapped: false)
      descriptor.storageMode = .shared
      descriptor.usage = [.shaderRead, .renderTarget]
      let target = device.makeTexture(descriptor: descriptor)!
      let encoded = pass?.encode(source: source, target: target, commandBuffer: buffer) ?? false
      if encoded, let copy = buffer.makeBlitCommandEncoder() {
        copy.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(x: 0, y: 0, z: 0),
          sourceSize: .init(width: source.width, height: source.height, depth: 1),
          to: source, destinationSlice: 0, destinationLevel: 0, destinationOrigin: .init(x: 0, y: 0, z: 0))
        copy.endEncoding()
      }
      buffer.commit()
      buffer.waitUntilCompleted()
      precondition(buffer.status == .completed && buffer.error == nil)
      return encoded
    }

    let transfer = SceneHDRBloomAttachmentChecks.displayTransfer(
      mapping: mapping, queue: queue, makeTexture: float16Texture(_:_:rgba:), readTexture: readFloat16)
    for (name, passed) in transfer { results[name] = passed }

    // Overbright source contributes a halo BEFORE terminal SDR saturation.
    // A premature clamp would leave the threshold=1 input without a glow.
    var glowTexels = [[Float16]](repeating: [0.125, 0.125, 0.125, 1], count: 32 * 16)
    for y in 4..<12 { for x in 8..<24 { glowTexels[y * 32 + x] = [3, 3, 3, 1] } }
    let glow = float16Texture(32, 16, glowTexels)
    let glowBuffer = queue.makeCommandBuffer()!
    MWXArmEncoderFault(glowBuffer, 0)
    let glowEncoded = floatBloom.encode(configuration: .init(enabled: true,
      strength: 0.1, threshold: 1, tint: SIMD3(1, 1, 1)), source: glow.texture,
      commandBuffer: glowBuffer)
    glowBuffer.commit(); glowBuffer.waitUntilCompleted()
    let beforeDisplay = readFloat16(glow.texture, 32, 16)
    let glowTarget = float16Texture(32, 16,
      [[Float16]](repeating: [0, 0, 0, 1], count: 32 * 16))
    let displayBuffer = queue.makeCommandBuffer()!
    MWXArmEncoderFault(displayBuffer, 0)
    let glowDisplayed = mapping.encode(source: glow.texture, target: glowTarget.texture,
      commandBuffer: displayBuffer)
    displayBuffer.commit(); displayBuffer.waitUntilCompleted()
    let afterDisplay = readFloat16(glowTarget.texture, 32, 16)
    let haloIndices = stride(from: 0, to: glow.bytes.count, by: 4).filter {
      glow.bytes[$0] == 0.125 && beforeDisplay[$0] > 0.125 && beforeDisplay[$0] < 1
    }
    results["dmSuperwhiteBloom"] = [
      "completed": glowEncoded && glowDisplayed && glowBuffer.status == .completed
        && displayBuffer.status == .completed,
      "haloSurvived": !haloIndices.isEmpty
        && haloIndices.allSatisfy { beforeDisplay[$0] == afterDisplay[$0] },
      "superwhiteClippedOnlyAtDisplay": beforeDisplay[(8 * 32 + 16) * 4] > 1
        && afterDisplay[(8 * 32 + 16) * 4] == 1,
      "sourceUnchanged": readFloat16(glow.texture, 32, 16) == beforeDisplay,
    ]

    results["hdrAttachment"] = SceneHDRBloomAttachmentChecks.run(device: device, queue: queue,
      makeTexture: float16Texture(_:_:rgba:), readTexture: readFloat16)

    // Five neutral blocks match the official black-box input. Read actual 16F
    // GPU output before display clipping; this is behavior, not a CPU oracle.
    let hdrBloom = SceneBloomPostProcess(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)!
    func renderHDR(_ config: SceneBloomConfiguration.HDR, tint: SIMD3<Float> = SIMD3(1, 1, 1),
                   failEncoder: Int = 0, width: Int = 24, phase: Int = 0,
                   size: SIMD2<Int> = SIMD2(640, 256), edge: Bool = false, peak: Float16? = nil,
                   processor: SceneBloomPostProcess? = nil) -> [String: Any] {
      let w = size.x, h = size.y
      let brightness: [Float16] = peak.map { [$0] } ?? [0.25, 0.5, 1, 2, 4]
      var input = [[Float16]](repeating: [0, 0, 0, 0.375], count: w * h)
      if edge {
        input[w * h - 1] = [4, 4, 4, 0.75]
      } else {
        for block in brightness.indices {
          let left = 64 + block * 128 - width / 2 + phase
          for y in 116..<140 { for x in left..<(left + width) {
            input[y * w + x] = [brightness[block], brightness[block], brightness[block], 0.75]
          } }
        }
      }
      let source = float16Texture(w, h, input)
      let configuration = SceneBloomConfiguration(enabled: true, strength: 0, threshold: 9, tint: tint, hdr: config)
      let bloom = processor ?? hdrBloom
      let resident = SceneResourceBudget.shared.snapshot.residentBytes
      let prepared = bloom.prepareCapacity(configuration: configuration, source: source.texture)
      let reservedBytes = SceneResourceBudget.shared.snapshot.residentBytes - resident
      let buffer = queue.makeCommandBuffer()!
      MWXArmEncoderFault(buffer, UInt(failEncoder))
      let encoded = bloom.encode(configuration: configuration, source: source.texture, commandBuffer: buffer)
      buffer.commit(); buffer.waitUntilCompleted()
      let output = readFloat16(source.texture, w, h)
      func roi(_ block: Int, _ rows: Range<Int>, _ channel: Int = 0) -> Double {
        var sum = 0.0, count = 0
        for y in rows { for x in (64 + block * 128 - 8)..<(64 + block * 128 + 8) {
          sum += Double(output[(y * w + x) * 4 + channel]); count += 1
        } }
        return sum / Double(count)
      }
      return ["prepared": prepared, "encoded": encoded, "completed": buffer.status == .completed,
        "unchanged": output == source.bytes, "attempts": MWXEncoderAttempts(), "reservedBytes": reservedBytes,
        "alpha": stride(from: 3, to: output.count, by: 4).allSatisfy { output[$0] == source.bytes[$0] },
        "finite": output.allSatisfy { $0.isFinite },
        "excess": stride(from: 0, to: output.count, by: 4).reduce(0.0) {
          $0 + Double(output[$1]) - Double(source.bytes[$1]) },
        "near": edge ? [] : brightness.indices.map { roi($0, 104..<112) },
        "far": edge ? [] : brightness.indices.map { roi($0, 64..<80) },
        "green": edge ? [] : brightness.indices.map { roi($0, 104..<112, 1) }]
    }
    func hdrConfig(_ strength: Float = 1, _ threshold: Float = 1, _ scatter: Float = 1,
                   _ feather: Float = 0, _ iterations: Float = 3) -> SceneBloomConfiguration.HDR {
      .init(strength: strength, threshold: threshold, scatter: scatter, feather: feather, iterations: iterations)
    }
    for (key, config) in [("base", hdrConfig()), ("zero", hdrConfig(0)),
                          ("strong", hdrConfig(2)), ("threshold", hdrConfig(1, 0)),
                          ("feather", hdrConfig(1, 1, 1, 1)), ("scatter", hdrConfig(1, 1, 2)),
                          ("wide", hdrConfig(1, 1, 1, 0, 8)),
                          ("hugeIterations", hdrConfig(1, 1, 1, 0, .greatestFiniteMagnitude)),
                          ("unsupportedZeroLevels", hdrConfig(1, 1, 1, 0, 0)),
                          ("unsupportedOneLevel", hdrConfig(1, 1, 1, 0, 1)),
                          ("invalid", hdrConfig(1, 1, .nan)), ("baseAgain", hdrConfig())] {
      results["hdrGPU" + key] = renderHDR(config)
    }
    for width in [1, 24] { for phase in 0...1 { for threshold: Float in [0, 1] {
      results["hdrShape\(width)-\(phase)-\(Int(threshold))"] = renderHDR(
        hdrConfig(0.3, threshold, 2, 1, 8), width: width, phase: phase, peak: 4)
    } } }
    results["hdrShapeHard"] = renderHDR(hdrConfig(0.3, 1, 2, 0, 8), width: 1, peak: 4)
    results["hdrShapeBelow"] = renderHDR(hdrConfig(0.3, 1, 2, 0, 8), width: 1, peak: 0.5)
    for size in [SIMD2(640, 256), SIMD2(641, 257), SIMD2(1, 3), SIMD2(3, 1), SIMD2(3, 3), SIMD2(7, 5), SIMD2(1, 5)] {
      results["hdrEdge\(size.x)x\(size.y)"] = renderHDR(hdrConfig(0.3, 1, 2, 0, 8), size: size, edge: true)
    }
    results["hdrGPUtint"] = renderHDR(hdrConfig(), tint: SIMD3(1, 0, 0))
    do {
      let bloom = SceneBloomPostProcess(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)!
      let config = hdrConfig(2, 1, 1.5, 0.2, 6)
      let tint = SIMD3<Float>(1, 0.5, 0)
      for (key, color) in [("cold", .zero), ("color", tint), ("warm", .zero), ("restored", tint)] {
        results["hdrTintSwitch" + key] = autoreleasepool {
          renderHDR(config, tint: color, processor: bloom)
        }
      }
    }
    if device.supportsFamily(.apple2) {
      let sourceColors: [[Float16]] = [[-0.125, 0.125, 0.5, 0.375], [3, 1.5, 0.75, 0.75],
                                     [12, 2, 6, 1], [0, 0.75, 0.375, 0.5]]
      let input = Array(repeating: sourceColors, count: 16).flatMap { $0 }
      results["hdrBlackDisplayMapping"] = [SceneDisplayMappingPostProcess.Output.sRGB,
        .extendedLinearSRGB(headroom: 4)].map { output in
        let combined = float16Texture(8, 8, input).texture
        let standalone = float16Texture(8, 8, input).texture
        let config = hdrConfig(1, 16, 1.5, 0, 3)
        let combinedDraw = mapping.attachmentDraw(for: combined, output: output)!
        let standaloneDraw = mapping.attachmentDraw(for: standalone, output: output)!
        let buffer = queue.makeCommandBuffer()!
        let encoded = hdrBloom.encodeHDR(configuration: .init(enabled: true, strength: 0,
          threshold: 1, tint: SIMD3(repeating: 1), hdr: config), source: combined, commandBuffer: buffer) {
          combinedDraw.encode(on: $0)
        }
        let blackEncoded = hdrBloom.encodeHDR(configuration: .init(enabled: true, strength: 0,
          threshold: 1, tint: .zero, hdr: config), source: standalone, commandBuffer: buffer)
        let mapped = standaloneDraw.encodePass(target: standalone, commandBuffer: buffer)
        buffer.commit(); buffer.waitUntilCompleted()
        return encoded && !blackEncoded && mapped && buffer.status == .completed
          && readFloat16(combined, 8, 8) == readFloat16(standalone, 8, 8)
      }
    }
    // Three down levels + two reconstruction levels + the sole combine.
    for index in 1...6 {
      results["hdrGPUfault\(index)"] = renderHDR(hdrConfig(), failEncoder: index)
      results["hdrGPUrecover\(index)"] = renderHDR(hdrConfig())
    }

    func uniformHDR(_ value: Float16, _ scatter: Float, _ levels: Float,
                    _ strength: Float = 1, _ threshold: Float = 0) -> Int {
      let source = float16Texture(640, 256,
        [[Float16]](repeating: [value, value, value, 1], count: 640 * 256))
      let buffer = queue.makeCommandBuffer()!
      MWXArmEncoderFault(buffer, 0)
      _ = hdrBloom.encode(configuration: .init(enabled: true, strength: 0, threshold: 9,
        tint: SIMD3(1, 1, 1), hdr: hdrConfig(strength, threshold, scatter, 0, levels)),
        source: source.texture, commandBuffer: buffer)
      buffer.commit(); buffer.waitUntilCompleted()
      precondition(buffer.status == .completed)
      let output = readFloat16(source.texture, 640, 256)
      return Int((min(1, max(0, Float(output[(128 * 640 + 320) * 4]))) * 255).rounded())
    }
    // Fixed-client black-box observations, frozen from independent uniform
    // fields: no halo ROI or CPU copy of the shader serves as the oracle.
    results["hdrUniformOfficial"] = [
      uniformHDR(0.1, 1, 3, 0), uniformHDR(0.1, 1, 2), uniformHDR(0.1, 1, 3),
      uniformHDR(0.1, 1, 8), uniformHDR(0.1, 2, 3), uniformHDR(0.01, 2, 2),
      uniformHDR(0.01, 2, 8), uniformHDR(0.01, 0, 3), uniformHDR(0.01, 1.619, 8),
      uniformHDR(0.25, 1, 3), uniformHDR(0.25, 1, 3, 1, 0.1),
      uniformHDR(0.05, 2, 4), uniformHDR(0.05, 0.5, 3)]

    results["hdrLargeScatterSmallStrength"] = uniformHDR(0.01, 100000000, 2, 0.000001)

    func largeParameter(_ strength: Float, _ tint: Float, _ scatter: Float = 0,
                        expectEncoded: Bool = true) -> [Float16] {
      let source = float16Texture(16, 16,
        [[Float16]](repeating: [0.0009765625, 0.0009765625, 0.0009765625, 0.5], count: 256))
      let buffer = queue.makeCommandBuffer()!
      MWXArmEncoderFault(buffer, 0)
      let encoded = hdrBloom.encode(configuration: .init(enabled: true, strength: 0, threshold: 1,
        tint: SIMD3(repeating: tint), hdr: hdrConfig(strength, 0, scatter, 0, 2)), source: source.texture,
        commandBuffer: buffer)
      precondition(encoded == expectEncoded)
      buffer.commit(); buffer.waitUntilCompleted()
      precondition(buffer.status == .completed)
      return readFloat16(source.texture, 16, 16)
    }
    let largeStrength = largeParameter(100000, 0.01)
    let equivalentScale = largeParameter(1000, 1)
    results["hdrLargeFiniteParameters"] = zip(largeStrength, equivalentScale).allSatisfy {
      abs(Float($0) - Float($1)) <= 0.0005
    } && largeStrength[0] > 0.45 && largeStrength[0] < 1
      && largeParameter(100000, 0, expectEncoded: false)[0] == 0.0009765625
      && largeParameter(.greatestFiniteMagnitude, 0, .greatestFiniteMagnitude, expectEncoded: false)[0] == 0.0009765625

    let intense = float16Texture(16, 16, [[Float16]](repeating: [40000, 40000, 40000, 0.5], count: 256))
    let intenseBuffer = queue.makeCommandBuffer()!
    MWXArmEncoderFault(intenseBuffer, 0)
    let intenseEncoded = hdrBloom.encode(configuration: .init(enabled: true, strength: 0, threshold: 1,
      tint: SIMD3(1, 1, 1), hdr: hdrConfig(2, 1, 1, 0, 2)), source: intense.texture,
      commandBuffer: intenseBuffer)
    intenseBuffer.commit(); intenseBuffer.waitUntilCompleted()
    let intenseOutput = readFloat16(intense.texture, 16, 16)
    results["hdrFiniteSuperwhite"] = intenseEncoded && intenseBuffer.status == .completed
      && stride(from: 0, to: intenseOutput.count, by: 4).allSatisfy {
        intenseOutput[$0].isFinite && intenseOutput[$0] >= 40000 && intenseOutput[$0 + 3] == 0.5
      }
    _ = autoreleasepool { renderHDR(hdrConfig(1, 1, 1, 0, 8)) }
    let budget = SceneResourceBudget.shared
    let held = budget.maximumBytes - budget.snapshot.residentBytes
    precondition(budget.reserve(held, kind: .gpu))
    // Old 8-level chain alone can pay for the smaller replacement. With the
    // retired cache still pinned, neither its prepare nor next-frame retry fits.
    results["hdrBudgetReplacement"] = autoreleasepool { renderHDR(hdrConfig()) }
    budget.release(held, kind: .gpu)
    // Non-HDR (bgra8Unorm) source must be refused with zero GPU work.
    var gatedBytes = [UInt8](repeating: 0, count: 8 * 2 * 4)
    for i in gatedBytes.indices { gatedBytes[i] = UInt8((i * 31) % 256) }
    let gatedDescriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 8, height: 2, mipmapped: false)
    gatedDescriptor.usage = [.shaderRead, .renderTarget]
    gatedDescriptor.storageMode = .shared
    let gatedSource = device.makeTexture(descriptor: gatedDescriptor)!
    gatedBytes.withUnsafeBytes {
      gatedSource.replace(
        region: MTLRegionMake2D(0, 0, 8, 2), mipmapLevel: 0,
        withBytes: $0.baseAddress!, bytesPerRow: 8 * 4)
    }
    let gatedEncoded = runMapping(mapping, gatedSource)
    var gatedReadback = [UInt8](repeating: 0, count: gatedBytes.count)
    gatedReadback.withUnsafeMutableBytes {
      gatedSource.getBytes(
        $0.baseAddress!, bytesPerRow: 8 * 4,
        from: MTLRegionMake2D(0, 0, 8, 2), mipmapLevel: 0)
    }
    results["dmGatedZeroWork"] = [
      "encoded": gatedEncoded, "bytesEqual": gatedReadback == gatedBytes,
      "encoderAttempts": MWXEncoderAttempts(),
    ]

    // HDR composition exported to SDR: all ordinary colors retain their
    // exact values; only superwhite channels saturate at the terminal.
    let ladderTexels: [[Float16]] = [
      [0, 0.5, 1, 1], [0.125, 0.75, 0.875, 1], [1, 0, 0.625, 1],
      [0.375, 1, 0.25, 1], [1.5, 3, 4, 1], [5, 8, 12, 1],
      [3, 3, 3, 1], [10000, 100, 16, 1],
      [0.5, 0.5, 0.5, 1], [3, 0.5, 0.2, 1], [0.75, 0.25, 0.0625, 1], [1, 1, 1, 1],
    ]
    let ladder = float16Texture(6, 2, ladderTexels)
    let ladderEncoded = runMapping(mapping, ladder.texture)
    let mapped = readFloat16(ladder.texture, 6, 2)
    var sdrBitExact = true
    var alphaBitExact = true
    var sdrBounded = true
    for texel in 0..<12 {
      for channel in 0..<4 {
        let index = texel * 4 + channel
        let original = ladder.bytes[index]
        let output = mapped[index]
        if channel == 3 {
          if output != original { alphaBitExact = false }
        } else {
          if !(output.isFinite && output >= 0 && output <= 1) { sdrBounded = false }
          if original <= 1 && output != original { sdrBitExact = false }
        }
      }
    }
    let whiteProbeIndices = [2, 16, 17, 20, 22]
    let grayIndex = 6 * 4
    results["dmWhiteProbes"] = whiteProbeIndices.map { Float(mapped[$0]) }
    results["dmLadderGPU"] = [
      "encoded": ladderEncoded, "sdrBitExact": sdrBitExact,
      "alphaBitExact": alphaBitExact, "sdrBounded": sdrBounded,
      "grayPreserved": mapped[grayIndex] == mapped[grayIndex + 1]
        && mapped[grayIndex + 1] == mapped[grayIndex + 2],
    ]
    let colorIndex = 9 * 4
    results["dmColorHighlight"] = [
      "greenBlueBitExact": mapped[colorIndex + 1] == ladder.bytes[colorIndex + 1]
        && mapped[colorIndex + 2] == ladder.bytes[colorIndex + 2],
      "redSaturated": mapped[colorIndex] == 1,
    ]
    let nonfiniteFixture = float16Texture(2, 1, [
      [.nan, .infinity, -.infinity, 1], [-1, .greatestFiniteMagnitude, 0.25, 1],
    ])
    _ = runMapping(mapping, nonfiniteFixture.texture)
    let invalidMapped = readFloat16(nonfiniteFixture.texture, 2, 1)
    results["dmNonFiniteGPU"] = invalidMapped.enumerated().allSatisfy { index, value in
      let expected: Float = [0, 0, 0, 1, 0, 1, 0.25, 1][index]
      return value.isFinite && abs(Float(value) - expected) <= 1.0 / 1024.0
    }
    // Non-HDR route is nil even if a target uses floating-point storage.
    let bypass = float16Texture(2, 1, [[0.75, 1, 3, 1], [0.25, 0.5, 0, 1]])
    let nonHDRMapping = SceneDisplayMappingPostProcess(
      device: device, pixelFormat: .rgba16Float, hdrEnabled: false)
    results["dmNilRouteZeroWork"] = nonHDRMapping == nil && !runMapping(nonHDRMapping, bypass.texture)
      && MWXEncoderAttempts() == 0 && readFloat16(bypass.texture, 2, 1) == bypass.bytes

    // An accumulating main pass must not repeatedly map retained display RGB.
    // The real main-pass owner keeps its attachment when clear is disabled.
    let accumulatingMapping = SceneDisplayMappingPostProcess(
      device: device, pixelFormat: .rgba16Float, hdrEnabled: true)
    let retained = float16Texture(1, 1, [[0.75, 0.75, 0.75, 1]])
    let display = float16Texture(1, 1, [[0, 0, 0, 1]])
    for _ in 0..<2 {
      let buffer = queue.makeCommandBuffer()!
      let mainPass = SceneMainPassEncoder(
        commandBuffer: buffer, target: retained.texture,
        clearColor: MTLClearColorMake(0, 0, 0, 1), clearEnabled: false)
      mainPass.finishEnsuringClear()
      accumulatingMapping?.encode(source: retained.texture, target: display.texture, commandBuffer: buffer)
      buffer.commit()
      buffer.waitUntilCompleted()
      precondition(buffer.status == .completed && buffer.error == nil)
    }
    results["dmAccumulatingPassUnchanged"] =
      readFloat16(retained.texture, 1, 1) == retained.bytes
      && abs(Float(readFloat16(display.texture, 1, 1)[0]) - 0.75) <= 1.0 / 1024.0

    // Encoder failure mid-chain must preserve the source (blit is read-only).
    let faultTexels: [[Float16]] = [
      [3, 1, 0.5, 1], [0.75, 5, 0.125, 1], [2, 0.25, 8, 1], [0.5, 1, 12, 1],
    ]
    let faultCase = float16Texture(4, 1, faultTexels)
    let failedEncoded = runMapping(mapping, faultCase.texture, failEncoder: 1)
    let afterFault = readFloat16(faultCase.texture, 4, 1)
    let recoveredEncoded = runMapping(mapping, faultCase.texture)
    let afterRecovery = readFloat16(faultCase.texture, 4, 1)
    results["dmEncoderFault"] = [
      "encoded": failedEncoded, "bytesEqual": afterFault == faultCase.bytes,
    ]
    results["dmEncoderRecovery"] = [
      "encoded": recoveredEncoded,
      "mapped": afterRecovery[0] < faultCase.bytes[0] && afterRecovery[0] == 1,
    ]

    // Launch-time pipeline failure: nil instance, no-op encode, then recovery.
    MWXArmPipelineFault(device, 1)
    let broken = SceneDisplayMappingPostProcess(device: device, pixelFormat: .rgba16Float, hdrEnabled: true)
    results["dmPipelineFailure1"] = broken == nil && MWXPipelineAttempts() == 1
    let noopCase = float16Texture(1, 1, [[3, 3, 3, 1]])
    let noopBuffer = queue.makeCommandBuffer()!
    MWXArmEncoderFault(noopBuffer, 0)
    broken?.encode(source: noopCase.texture, target: float16Texture(4, 1, faultTexels).texture, commandBuffer: noopBuffer)
    noopBuffer.commit()
    noopBuffer.waitUntilCompleted()
    let noopReadback = readFloat16(noopCase.texture, 1, 1)
    results["dmPipelineNoOp"] = noopBuffer.status == .completed
      && noopReadback == noopCase.bytes && MWXEncoderAttempts() == 0
    MWXArmPipelineFault(device, 0)
    let recoveredMapping = SceneDisplayMappingPostProcess(
      device: device, pixelFormat: .rgba16Float, hdrEnabled: true)
    let recoveryEncoded = runMapping(recoveredMapping, noopCase.texture)
    let recoveryReadback = readFloat16(noopCase.texture, 1, 1)
    results["dmPipelineRecovery1"] = recoveredMapping != nil && recoveryEncoded
      && recoveryReadback[0] == 1
    if device.supportsTextureSampleCount(4), device.supportsFamily(.apple7) {
      let color = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 4, height: 4, mipmapped: false)
      color.textureType = .type2DMultisample
      color.sampleCount = 4
      color.storageMode = .memoryless
      color.usage = .renderTarget
      let sampleColor = device.makeTexture(descriptor: color)!
      color.pixelFormat = .depth32Float
      let depth = device.makeTexture(descriptor: color)!
      let attachments = SceneMainPassEncoder.MultisampleAttachments(color: sampleColor, depth: depth)!
      let clearTexel: [Float16] = [0.25, 0.5, 0.75, 1]
      let originalClear = Array(repeating: clearTexel, count: 16).flatMap { $0 }
      var successful: [Bool] = []
      for route in ["clear", "undrawn-suffix", "stored-prefix"] {
        let hasPrefix = route == "stored-prefix"
        let source = float16Texture(4, 4, Array(repeating: [0, 0, 0, 1], count: 16))
        let buffer = queue.makeCommandBuffer()!
        MWXArmEncoderFault(buffer, hasPrefix ? 2 : 1)
        let pass = SceneMainPassEncoder(commandBuffer: buffer, target: source.texture,
          clearColor: MTLClearColorMake(0.25, 0.5, 0.75, 1), clearEnabled: true)
        if hasPrefix && pass.encoder() == nil { fatalError("no original 1× prefix") }
        let nativeOpened: Bool
        var preparedSeed = false
        if route != "clear" {
          nativeOpened = pass.beginMultisamplingAfterColorPrefix(attachmentsForTarget: { _ in attachments },
            seedColor: { _, _, _ in preparedSeed = true })
        } else {
          nativeOpened = pass.beginMultisamplingFromClear { _ in attachments }
        }
        let resumed = !hasPrefix || pass.encoder() != nil
        let readable = pass.withReadableTarget { target, _ in target === source.texture } == true
        let finished = pass.finishEnsuringClear()
        buffer.commit()
        buffer.waitUntilCompleted()
        successful.append(!nativeOpened && !preparedSeed && pass.didFailMultisamplePreparation
          && pass.submittedRasterSampleCount == 1 && resumed && readable && finished && buffer.status == .completed
          && MWXEncoderAttempts() == (hasPrefix ? 3 : 2) && readFloat16(source.texture, 4, 4) == originalClear)
      }
      results["nativeOpenFallback"] = successful
      let library = device.makeDefaultLibrary()!
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: "sceneImageLayerVert")
      descriptor.fragmentFunction = library.makeFunction(name: "sceneMainColorSeed")
      descriptor.colorAttachments[0].pixelFormat = .rgba16Float
      descriptor.depthAttachmentPixelFormat = .depth32Float
      descriptor.rasterSampleCount = 4
      let seed = try device.makeRenderPipelineState(descriptor: descriptor)
      struct Vertex {
        let position: SIMD2<Float>
        let uv: SIMD2<Float> = .zero
        let coverage: Float = 1
      }
      let quad = [Vertex(position: [-1, -1]), Vertex(position: [1, -1]),
                  Vertex(position: [-1, 1]), Vertex(position: [1, 1])]
      let values = (0..<90).map { index -> [Float16] in
        [Float16(index) * 0.25, -Float16(index) * 0.03125, 0.5, Float16(index % 7) * 0.125]
      }
      var crops: [Bool] = []
      for failsWriteback in [false, true] {
        let root = float16Texture(10, 9, values)
        let local = float16Texture(4, 4, Array(repeating: [2, 2, 2, 1], count: 16)).texture
        let region = MTLRegionMake2D(3, 4, 3, 3)
        let buffer = queue.makeCommandBuffer()!
        let pass = SceneMainPassEncoder(commandBuffer: buffer, target: root.texture,
          clearColor: MTLClearColorMake(0, 0, 0, 1), clearEnabled: false)
        guard pass.encoder() != nil else { fatalError("no prefix encoder") }
        let opened = pass.beginMultisamplingAfterColorPrefix(attachmentsForTarget: { _ in attachments },
          prepareCrop: { (local, region) }, seedColor: { source, origin, encoder in
            encoder.setRenderPipelineState(seed)
            quad.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            var model = matrix_identity_float4x4
            encoder.setVertexBytes(&model, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            var offset = SIMD2(UInt32(origin.x), UInt32(origin.y))
            encoder.setFragmentBytes(&offset, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
            encoder.setFragmentTexture(source, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
          })
        if failsWriteback { MWXArmBlitFault(buffer, .max) }
        let written = pass.finishCroppedColorSuffix()
        buffer.commit()
        buffer.waitUntilCompleted()
        let resolved = readFloat16(local, 4, 4)
        let regionMatches = (0..<3).allSatisfy { y in
          (0..<3).allSatisfy { x in
            let start = (y * 4 + x) * 4
            return resolved[start..<(start + 4)].elementsEqual(values[(y + 4) * 10 + x + 3])
          }
        }
        crops.append(opened && written != failsWriteback && buffer.status == .completed
          && readFloat16(root.texture, 10, 9) == root.bytes && regionMatches)
      }
      results["croppedColorSeed"] = crops
    }
    results["standardResize"] = SceneStandardBloomResizeChecks.run(device: device, queue: queue)
    print(String(data: try JSONSerialization.data(withJSONObject: results), encoding: .utf8)!)
  }
}
