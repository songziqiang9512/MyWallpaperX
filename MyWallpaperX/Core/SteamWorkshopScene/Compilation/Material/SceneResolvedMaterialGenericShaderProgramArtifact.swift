import CryptoKit
import Foundation

/// Output ABI requested from the generic compiler. It is source-independent
/// and participates in the request key so color-lowered and raw-data Metal can
/// never share an artifact.
nonisolated enum SceneGenericShaderOutputSemantics:
    String, Codable, Hashable, Sendable
{
    case color
    case redGreenUnorm = "red-green-unorm"
    case preservedRGBAUnorm = "preserved-rgba-unorm"
}

/// Immutable route authority captured during preparation and carried through
/// Program/execution telemetry. It contains no sample or layer identity and
/// is available to every standalone material source set.
nonisolated struct SceneGenericShaderRouteDecision: Hashable, Sendable {
    let profile: String
    let state: String
    let fallbackOwner: String
}

/// Source-keyed compiler output shared by the product preparation worker and
/// the independent cache reader. Decoding this value never grants execution;
/// `makeProgram` revalidates every ABI and color contract before publication.
nonisolated struct SceneGenericShaderProgramArtifact: Codable {
    // This wire-level check intentionally stays local to the immutable
    // Program model. The compiler implementation lives in a separate source
    // set, so importing its lowering type here would make the model depend on
    // the full shader-preparation implementation. Keep the serialized guard
    // cap synchronized with SceneGenericShaderLoopGuardLowering.iterationCap.
    private static let loopGuardIterationCap = 4096

    nonisolated struct Program: Codable {
        nonisolated struct UniformLayout: Codable, Equatable {
            nonisolated struct Field: Codable, Equatable {
                let name: String
                let authoredName: String
                let stage: String?
                let type: String
                let offset: Int
                let arrayCount: Int?

                init(
                    name: String,
                    authoredName: String,
                    stage: String? = nil,
                    type: String,
                    offset: Int,
                    arrayCount: Int? = nil
                ) {
                    self.name = name
                    self.authoredName = authoredName
                    self.stage = stage
                    self.type = type
                    self.offset = offset
                    self.arrayCount = arrayCount
                }
            }

            let fields: [Field]
            let byteSize: Int
        }

        nonisolated struct TextureBinding: Codable {
            let name: String
            let slot: Int
            let channelUse: String
        }

        nonisolated struct ColorTransfer: Codable {
            let kind: String
            let slot: Int?
            let slots: [Int]?
        }

        let metalSource: String
        let metalSourceSHA256: String
        let vertexFunctionName: String
        let fragmentFunctionName: String
        let uniformBufferIndex: Int
        let uniformLayout: UniformLayout
        let textureBindings: [TextureBinding]
        let staticLoopWork: Int
        /// Present only for guarded programs: authored loops run as written
        /// under this per-invocation iteration cap and `staticLoopWork` is 0.
        /// Absent (and omitted from the artifact) for statically proven loops.
        var loopGuardCap: Int? = nil
        let premultipliedColorInputSlots: [Int]
        var colorBoundary: SceneShaderColorBoundary? = nil
        let colorTransfer: ColorTransfer
        let fragmentOutputChannelUse: String
        var vertexPositionInput: String? = nil
        var fragmentReadsRasterPosition: Bool? = nil
        var attachmentReadVariant: SceneAuthoredShaderProgram.AttachmentReadVariant? = nil
    }

    let schemaVersion: Int
    let kind: String
    let backendID: String
    let requestKey: String
    let outputSemantics: SceneGenericShaderOutputSemantics
    let program: Program

    init(
        backendID: String,
        requestKey: String,
        outputSemantics: SceneGenericShaderOutputSemantics = .color,
        program: Program
    ) {
        schemaVersion = 10
        kind = "scene-generic-shader-program-artifact"
        self.backendID = backendID
        self.requestKey = requestKey
        self.outputSemantics = outputSemantics
        self.program = program
    }

    func makeProgram(
        expectedKey: String,
        expectedOutputSemantics: SceneGenericShaderOutputSemantics = .color,
        expectedPremultipliedColorInputSlots: Set<Int> = [],
        expectedColorBoundary: SceneShaderColorBoundary? = nil,
        expectedColorTransfer: SceneShaderColorTransfer,
        expectedFragmentOutputChannelUse:
            SceneAuthoredShaderProgram.FragmentOutputChannelUse
    ) -> SceneAuthoredShaderProgram? {
        guard schemaVersion == 10,
              kind == "scene-generic-shader-program-artifact",
              backendID == "glslang-spirv-cross-msl-v2",
              requestKey == expectedKey,
              outputSemantics == expectedOutputSemantics else { return nil }
        let raw = program
        guard raw.colorBoundary == expectedColorBoundary,
              raw.colorBoundary?.isValid != false,
              raw.colorBoundary == nil || expectedOutputSemantics == .color else {
            return nil
        }
        guard raw.vertexFunctionName == "mwxGenericVertex",
              raw.fragmentFunctionName == "mwxGenericFragment",
              raw.uniformBufferIndex == 8,
              (0 ... 256).contains(raw.staticLoopWork),
              raw.loopGuardCap.map({
                  $0 == Self.loopGuardIterationCap
                      && raw.staticLoopWork == 0
              }) ?? true,
              !raw.metalSource.isEmpty,
              raw.metalSource.utf8.count <= 1_024 * 1_024,
              Self.sha256(Data(raw.metalSource.utf8)) == raw.metalSourceSHA256 else {
            return nil
        }
        let fields = raw.uniformLayout.fields.compactMap { field ->
            SceneAuthoredShaderUniformLayout.Field? in
            guard let type = SceneAuthoredShaderValueType(rawValue: field.type),
                  field.stage == nil
                    || SceneShaderContract.StageKind(rawValue: field.stage!) != nil else {
                return nil
            }
            if let shape = SceneAuthoredShaderHostArrayShape.modernLight(name: field.authoredName)
                ?? SceneAuthoredShaderHostArrayShape.effectLighting(name: field.authoredName),
               !shape.accepts(type: type, count: field.arrayCount) { return nil }
            if let count = field.arrayCount {
                // Validate before storageByteSize can multiply untrusted wire
                // metadata. Preserve existing array ABI within the layout cap.
                guard count > 0,
                      count <= min(raw.uniformLayout.byteSize, SceneAuthoredShaderUniformLayout.maximumByteSize)
                        / type.byteSize else { return nil }
            }
            return .init(
                name: field.name,
                authoredName: field.authoredName,
                stage: field.stage.flatMap(SceneShaderContract.StageKind.init(rawValue:)),
                type: type,
                arrayCount: field.arrayCount,
                offset: field.offset
            )
        }
        let layout = SceneAuthoredShaderUniformLayout(
            fields: fields,
            byteSize: raw.uniformLayout.byteSize
        )
        guard fields.count == raw.uniformLayout.fields.count,
              layout.isValid,
              fields.contains(where: {
                  $0.name == "mwxRenderSize" && $0.type == .float2
              }) else { return nil }
        let bindings = raw.textureBindings.compactMap { binding ->
            SceneAuthoredShaderProgram.TextureBinding? in
            guard binding.name == "g_Texture\(binding.slot)",
                  SceneResolvedMaterialTemplate.samplerSlots.contains(binding.slot),
                  let channelUse = SceneAuthoredShaderProgram.TextureBinding.ChannelUse(
                      rawValue: binding.channelUse
                  ) else { return nil }
            return .init(name: binding.name, slot: binding.slot, channelUse: channelUse)
        }
        guard bindings.count == raw.textureBindings.count,
              bindings.map(\.slot) == bindings.map(\.slot).sorted(),
              Set(bindings.map(\.slot)).count == bindings.count,
              raw.premultipliedColorInputSlots
                == expectedPremultipliedColorInputSlots.sorted(),
              Set(raw.premultipliedColorInputSlots).count
                == raw.premultipliedColorInputSlots.count,
              raw.premultipliedColorInputSlots.allSatisfy({ slot in
                  bindings.contains(where: { $0.slot == slot })
              }) else { return nil }
        if let boundary = raw.colorBoundary {
            guard Set(boundary.colorInputSlots + boundary.alphaInputSlots).isSubset(of: Set(bindings.map(\.slot))),
                  boundary.alphaInputSlots.allSatisfy({ slot in
                      bindings.contains(where: { $0.slot == slot && $0.channelUse == .alphaOnly })
                  }),
                  !boundary.requiresInputMask || fields.contains(where: {
                      $0.name == SceneShaderColorBoundary.uniformName && $0.type == .uint
                          && $0.arrayCount == nil
                  }) else { return nil }
        }
        let colorTransfer: SceneShaderColorTransfer
        switch (raw.colorTransfer.kind, raw.colorTransfer.slot, raw.colorTransfer.slots) {
        case let ("passthrough", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .passthrough(textureSlot: slot)
        case let ("interpolated-color", nil, slots?):
            guard slots.count >= 2,
                  slots.count <= SceneResolvedMaterialTemplate.samplerSlots.count,
                  slots == slots.sorted(),
                  Set(slots).count == slots.count,
                  slots.allSatisfy({ slot in
                      bindings.contains(where: { $0.slot == slot })
                  }) else { return nil }
            colorTransfer = .interpolatedColor(textureSlots: slots)
        case ("opaque", nil, nil):
            colorTransfer = .opaque
        case ("premultiplied", nil, nil):
            colorTransfer = .premultipliedAlpha
        case ("generated-straight-alpha", nil, nil):
            colorTransfer = .generatedStraightAlpha
        case let ("straight-alpha", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .straightAlpha(textureSlot: slot)
        case let ("straight-alpha-unorm", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .straightAlphaUNorm(textureSlot: slot)
        case let ("straight-alpha-preserving", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .straightAlphaPreserving(textureSlot: slot)
        case let ("opaque-from-straight-color", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .opaqueFromStraightColor(textureSlot: slot)
        case let ("independent-alpha-signal", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .independentAlphaSignal(textureSlot: slot)
        case let ("independent-alpha-signal-preserving", slot?, nil):
            guard bindings.contains(where: { $0.slot == slot }) else { return nil }
            colorTransfer = .independentAlphaSignalPreserving(textureSlot: slot)
        case let ("independent-alpha-signal-compositing", nil, slots?):
            guard slots.count == 2,
                  slots[0] != slots[1],
                  slots.allSatisfy({ slot in
                      bindings.contains(where: { $0.slot == slot })
                  }) else { return nil }
            colorTransfer = .independentAlphaSignalCompositing(
                signalSlot: slots[0],
                colorSlot: slots[1]
            )
        case let (
            "independent-alpha-signal-underlay-compositing", nil, slots?
        ):
            guard slots.count == 3,
                  Set(slots).count == 3,
                  slots.allSatisfy({ slot in
                      bindings.contains(where: { $0.slot == slot })
                  }) else { return nil }
            colorTransfer = .independentAlphaSignalUnderlayCompositing(
                signalSlot: slots[0],
                colorSlot: slots[1],
                underlaySlot: slots[2]
            )
        case ("red-green-unorm-data", nil, nil):
            guard outputSemantics == .redGreenUnorm else { return nil }
            colorTransfer = .unresolved
        case ("preserved-rgba-data", nil, nil):
            guard outputSemantics == .preservedRGBAUnorm else { return nil }
            colorTransfer = .unresolved
        case let ("default-straight-color-boundary", nil, slots?):
            guard outputSemantics == .color,
                  slots == slots.sorted(),
                  Set(slots).count == slots.count,
                  slots.allSatisfy({ SceneResolvedMaterialTemplate.samplerSlots.contains($0) }) else { return nil }
            colorTransfer = .defaultStraightColorBoundary(textureSlots: slots)
        default:
            return nil
        }
        let requiresExactExpectedTransfer: Bool = switch colorTransfer {
        case .independentAlphaSignal,
             .independentAlphaSignalPreserving,
             .independentAlphaSignalCompositing,
             .independentAlphaSignalUnderlayCompositing:
            true
        default: false
        }
        let isDefaultBoundary: Bool = if case .defaultStraightColorBoundary
            = colorTransfer { true } else { false }
        if let slot = raw.colorBoundary?.signalPassthroughSlot {
            guard colorTransfer == .passthrough(textureSlot: slot),
                  colorTransfer == expectedColorTransfer else { return nil }
        } else if let boundary = raw.colorBoundary, !requiresExactExpectedTransfer {
            switch expectedColorTransfer {
            case .independentAlphaSignal, .independentAlphaSignalPreserving,
                 .independentAlphaSignalCompositing, .independentAlphaSignalUnderlayCompositing:
                return nil
            default: break
            }
            let expected: SceneShaderColorTransfer
            switch boundary.outputRepresentation {
            case .opaque: expected = .opaque
            case .straightAlpha:
                expected = .defaultStraightColorBoundary(textureSlots: boundary.colorInputSlots)
            case .premultipliedAlpha: expected = .premultipliedAlpha
            case .independentAlphaSignal: return nil
            }
            guard colorTransfer == expected else { return nil }
        } else {
            guard outputSemantics != .color
                    ? colorTransfer == .unresolved
                    : requiresExactExpectedTransfer
                        ? colorTransfer == expectedColorTransfer
                        : expectedColorTransfer == .unresolved
                            || colorTransfer == expectedColorTransfer
                            || (isDefaultBoundary
                                && expectedColorTransfer
                                    .permitsDefaultStraightColorBoundary) else {
                return nil
            }
        }
        guard let fragmentOutputChannelUse =
                SceneAuthoredShaderProgram.FragmentOutputChannelUse(
                    rawValue: raw.fragmentOutputChannelUse
                ) else {
            return nil
        }
        // Color artifacts may decline this fact and let the Swift analyzer
        // promote it. Typed data artifacts must publish the fact themselves.
        let outputChannelContractSatisfied: Bool = switch expectedOutputSemantics {
        case .color:
            fragmentOutputChannelUse == .unproven
                || expectedFragmentOutputChannelUse == .redDefined
        case .redGreenUnorm:
            fragmentOutputChannelUse == .redDefined
        case .preservedRGBAUnorm:
            fragmentOutputChannelUse == .redDefined
                && expectedFragmentOutputChannelUse == .redDefined
        }
        guard outputChannelContractSatisfied else {
            return nil
        }
        // A damaged optional derivative cannot revoke the ordinary artifact.
        // Its bounded ABI and digest are checked before it grants a new read.
        let attachmentRead = raw.attachmentReadVariant.flatMap { value in
            value.schemaVersion == 1 && value.sourceSlot == 0
                && expectedOutputSemantics == .color
                && !value.metalSource.isEmpty
                && value.metalSource.utf8.count <= 1_024 * 1_024
                && Self.sha256(Data(value.metalSource.utf8)) == value.metalSourceSHA256
                && value.physicalTextureSlots == bindings.map(\.slot).filter { $0 != 0 }.sorted()
                ? value : nil
        }
        return .init(
            metalSource: raw.metalSource,
            vertexFunctionName: raw.vertexFunctionName,
            fragmentFunctionName: raw.fragmentFunctionName,
            uniformBufferIndex: raw.uniformBufferIndex,
            uniformLayout: layout,
            textureBindings: bindings,
            staticLoopWork: raw.staticLoopWork,
            colorTransfer: colorTransfer,
            fragmentOutputChannelUse: expectedFragmentOutputChannelUse,
            backend: .genericCompilerArtifact,
            vertexPositionInput: raw.vertexPositionInput.flatMap {
                SceneAuthoredShaderProgram.VertexPositionInput(rawValue: $0)
            }, fragmentReadsRasterPosition: raw.fragmentReadsRasterPosition,
            colorBoundary: raw.colorBoundary,
            attachmentReadVariant: attachmentRead
        )
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
