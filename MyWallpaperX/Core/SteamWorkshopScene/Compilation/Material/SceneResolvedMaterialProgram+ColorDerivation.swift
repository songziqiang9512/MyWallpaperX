import Foundation

nonisolated extension SceneResolvedMaterialProgramDerivation {
    nonisolated struct ColorProjection: Hashable {
        let framebufferInput: SceneShaderColorRepresentation
        let fragmentOutput: SceneShaderColorRepresentation
    }

    /// The resource-independent color atom shared by launch admission and
    /// exact frame finalization. Pixel formats never imply this semantic.
    nonisolated struct ColorTextureFact: Hashable {
        let isGraphReference: Bool
        let isFramebufferInput: Bool
        let content: SceneTextureContent
    }

    /// Source-proven input roles for the one bounded shape that combines
    /// generated RGB with an independently sampled carrier alpha. Keeping the
    /// roles explicit prevents its mixed-representation allowance from
    /// broadening every straight-alpha-preserving shader.
    nonisolated struct ConditionalGeneratedRGBInputContract: Hashable {
        let alphaCarrierSlot: Int
        let generatedOpaqueColorSlots: Set<Int>
        let scalarRedSlots: Set<Int>
        let scalarGreenSlots: Set<Int>
        let scalarBlueSlots: Set<Int>
        let scalarAlphaSlots: Set<Int>
    }

    /// Source-proven roles for a same-alpha color reconstruction. Auxiliary
    /// slots are byte-semantic authored data and must never be interpreted as
    /// premultiplied color merely because their texture format is RGBA.
    nonisolated struct SameAlphaReconstructedRGBInputContract: Hashable {
        let sourceSlot: Int
        let dataSlots: Set<Int>
    }

    static func associatedOverOverlaySlot(fragmentSource: String) -> Int? {
        if let overlay = SceneAuthoredShaderAssociatedOverBlendAnalyzer.analyze(
            fragmentSource: fragmentSource
        )?.overlaySlot {
            return overlay
        }
        return SceneAuthoredShaderColorTransferAnalyzer.blendSourceSlots(
            fragmentSource: fragmentSource
        ).overlayAlpha?.overlay
    }

    static func hasResolvedColorContract(
        transfer: SceneShaderColorTransfer,
        textureSlots: [Program.TextureSlot?],
        conditionalGeneratedRGBInputContract:
            ConditionalGeneratedRGBInputContract? = nil,
        associatedOverOverlaySlot: Int? = nil,
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        resolveColor(
            transfer: transfer,
            textureSlots: textureSlots,
            conditionalGeneratedRGBInputContract:
                conditionalGeneratedRGBInputContract,
            associatedOverOverlaySlot: associatedOverOverlaySlot,
            premultipliedColorInputSlots: premultipliedColorInputSlots,
            colorBoundary: colorBoundary
        ) != nil
    }

    static func hasResolvedColorSampleContract(
        colorSlots: Set<Int>,
        textureSlots: [Program.TextureSlot?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        hasResolvedColorSampleContract(
            colorSlots: colorSlots,
            textureFacts: textureSlots.map { slot -> ColorTextureFact? in
                guard let slot else { return nil }
                let isGraphReference = if case .graph = slot.reference {
                    true
                } else {
                    false
                }
                let isFramebufferInput = switch slot.reference {
                case .graph, .provider(.sceneBackground), .provider(.sceneEnvironment): true
                default: false
                }
                return .init(
                    isGraphReference: isGraphReference,
                    isFramebufferInput: isFramebufferInput,
                    content: slot.resource.publication.candidate.content
                )
            },
            colorBoundary: colorBoundary
        )
    }

    static func hasResolvedColorSampleContract(
        colorSlots: Set<Int>,
        textureFacts: [ColorTextureFact?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureFacts.count) else { return false }
        return colorSlots.allSatisfy { slot in
            guard let representation = representation(
                slot: slot,
                textureFacts: textureFacts
            ) else { return false }
            return representation == .opaque
                || representation == .premultipliedAlpha
                || (representation == .straightAlpha
                    && colorBoundary?.colorInputSlots.contains(slot) == true)
        }
    }

    /// Generated RGB that is not moved through an unpremultiply boundary may
    /// only consume source-proven opaque color. The carrier alpha is checked
    /// separately by the transfer projection.
    static func hasResolvedOpaqueColorSampleContract(
        colorSlots: Set<Int>,
        textureSlots: [Program.TextureSlot?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        hasResolvedOpaqueColorSampleContract(
            colorSlots: colorSlots,
            textureFacts: textureSlots.map { slot -> ColorTextureFact? in
                guard let slot else { return nil }
                let isGraphReference = if case .graph = slot.reference {
                    true
                } else {
                    false
                }
                let isFramebufferInput = switch slot.reference {
                case .graph, .provider(.sceneBackground), .provider(.sceneEnvironment): true
                default: false
                }
                return .init(
                    isGraphReference: isGraphReference,
                    isFramebufferInput: isFramebufferInput,
                    content: slot.resource.publication.candidate.content
                )
            },
            colorBoundary: colorBoundary
        )
    }

    static func hasResolvedOpaqueColorSampleContract(
        colorSlots: Set<Int>,
        textureFacts: [ColorTextureFact?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        if let boundary = colorBoundary,
           colorSlots.isSubset(of: Set(boundary.colorInputSlots)) {
            // The original opaque-only proof was required because that path
            // had no input conversion. The prepared boundary now normalizes
            // these exact color reads before authored math.
            return hasResolvedColorSampleContract(colorSlots: colorSlots,
                textureFacts: textureFacts, colorBoundary: boundary)
        }
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureFacts.count) else { return false }
        return colorSlots.allSatisfy { slot in
            representation(slot: slot, textureFacts: textureFacts) == .opaque
        }
    }

    static func hasResolvedConditionalGeneratedRGBInputContract(
        _ contract: ConditionalGeneratedRGBInputContract,
        textureSlots: [Program.TextureSlot?],
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        hasResolvedConditionalGeneratedRGBInputContract(
            contract,
            textureFacts: textureSlots.map(colorTextureFact),
            premultipliedColorInputSlots: premultipliedColorInputSlots,
            colorBoundary: colorBoundary
        )
    }

    static func hasResolvedConditionalGeneratedRGBInputContract(
        _ contract: ConditionalGeneratedRGBInputContract,
        textureFacts: [ColorTextureFact?],
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureFacts.count),
              (colorBoundary != nil || premultipliedColorInputSlots.isSubset(
                  of: contract.generatedOpaqueColorSlots
              )), contract.generatedOpaqueColorSlots.allSatisfy({ slot in
                  guard let representation = representation(
                      slot: slot, textureFacts: textureFacts
                  ) else { return false }
                  if colorBoundary?.colorInputSlots.contains(slot) == true {
                      return [.opaque, .straightAlpha, .premultipliedAlpha].contains(representation)
                  }
                  return premultipliedColorInputSlots.contains(slot)
                      ? representation == .premultipliedAlpha
                          || representation == .opaque
                      : representation == .opaque
              }),
              contract.scalarRedSlots.allSatisfy({
                  scalarComponentIsResolved(
                    .red,
                    slot: $0,
                    textureFacts: textureFacts
                  )
              }),
              contract.scalarGreenSlots.allSatisfy({
                  scalarComponentIsResolved(
                    .green,
                    slot: $0,
                    textureFacts: textureFacts
                  )
              }),
              contract.scalarBlueSlots.allSatisfy({
                  scalarComponentIsResolved(
                    .blue,
                    slot: $0,
                    textureFacts: textureFacts
                  )
              }),
              contract.scalarAlphaSlots.allSatisfy({
                  scalarComponentIsResolved(
                    .alpha,
                    slot: $0,
                    textureFacts: textureFacts
                  )
              }) else { return false }
        return true
    }

    static func hasResolvedSameAlphaReconstructedRGBInputContract(
        _ contract: SameAlphaReconstructedRGBInputContract,
        textureSlots: [Program.TextureSlot?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        hasResolvedSameAlphaReconstructedRGBInputContract(
            contract,
            textureFacts: textureSlots.map(colorTextureFact),
            colorBoundary: colorBoundary
        )
    }

    static func hasResolvedSameAlphaReconstructedRGBInputContract(
        _ contract: SameAlphaReconstructedRGBInputContract,
        textureFacts: [ColorTextureFact?],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> Bool {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureFacts.count),
              textureFacts.indices.contains(contract.sourceSlot),
              !contract.dataSlots.isEmpty,
              !contract.dataSlots.contains(contract.sourceSlot),
              let source = representation(
                  slot: contract.sourceSlot,
                  textureFacts: textureFacts
              ),
              source == .opaque || source == .premultipliedAlpha
                || (source == .straightAlpha
                    && colorBoundary?.colorInputSlots.contains(contract.sourceSlot) == true) else {
            return false
        }
        return contract.dataSlots.allSatisfy { slot in
            guard textureFacts.indices.contains(slot),
                  let fact = textureFacts[slot] else { return false }
            return fact.content == .data
        }
    }

    static func resolveColor(
        transfer: SceneShaderColorTransfer,
        textureSlots: [Program.TextureSlot?],
        conditionalGeneratedRGBInputContract:
            ConditionalGeneratedRGBInputContract? = nil,
        associatedOverOverlaySlot: Int? = nil,
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> ColorProjection? {
        resolveColor(
            transfer: transfer,
            textureFacts: textureSlots.map(colorTextureFact),
            conditionalGeneratedRGBInputContract:
                conditionalGeneratedRGBInputContract,
            associatedOverOverlaySlot: associatedOverOverlaySlot,
            premultipliedColorInputSlots: premultipliedColorInputSlots,
            colorBoundary: colorBoundary
        )
    }

    static func resolveColor(
        transfer: SceneShaderColorTransfer,
        textureFacts: [ColorTextureFact?],
        conditionalGeneratedRGBInputContract:
            ConditionalGeneratedRGBInputContract? = nil,
        associatedOverOverlaySlot: Int? = nil,
        premultipliedColorInputSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil
    ) -> ColorProjection? {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureFacts.count) else { return nil }
        if let boundary = colorBoundary {
            if let contract = conditionalGeneratedRGBInputContract {
                guard hasResolvedConditionalGeneratedRGBInputContract(
                    contract, textureFacts: textureFacts,
                    premultipliedColorInputSlots: premultipliedColorInputSlots,
                    colorBoundary: boundary
                ) else { return nil }
            }
            if let slot = boundary.signalPassthroughSlot,
               transfer != .passthrough(textureSlot: slot) { return nil }
            guard boundary.isValid,
                  boundary.alphaInputSlots.allSatisfy({
                      scalarComponentIsResolved(.alpha, slot: $0, textureFacts: textureFacts)
                  }),
                  boundary.colorInputSlots.allSatisfy({ slot in
                      guard let value = representation(slot: slot, textureFacts: textureFacts)
                      else { return false }
                      return value == .opaque || value == .straightAlpha
                          || value == .premultipliedAlpha
                          || (value == .independentAlphaSignal
                              && boundary.signalPassthroughSlot == slot)
                  }),
                  let output = SceneShaderColorRepresentation(
                      rawValue: boundary.outputRepresentation.rawValue
                  ) else { return nil }
            if let slot = boundary.signalPassthroughSlot,
               representation(slot: slot, textureFacts: textureFacts) == .independentAlphaSignal {
                guard auxiliarySlotsAreAllowed(textureFacts, excluding: [slot]) else { return nil }
                return .init(framebufferInput: .independentAlphaSignal,
                             fragmentOutput: .independentAlphaSignal)
            }
            // Signal channels remain raw. Only the source-proven color roles
            // use the shared adapter; a tag cannot turn arbitrary RGBA into a
            // signal or admit an alpha-associated color auxiliary.
            switch transfer {
            case let .independentAlphaSignal(slot):
                guard output == .independentAlphaSignal,
                      boundary.colorInputSlots == [slot],
                      auxiliarySlotsAreAllowed(textureFacts, excluding: [slot]) else { return nil }
            case let .independentAlphaSignalPreserving(slot):
                guard output == .independentAlphaSignal, boundary.colorInputSlots.isEmpty,
                      representation(slot: slot, textureFacts: textureFacts) == .independentAlphaSignal
                else { return nil }
            case let .independentAlphaSignalCompositing(signal, color):
                guard output == .straightAlpha, boundary.colorInputSlots == [color],
                      representation(slot: signal, textureFacts: textureFacts) == .independentAlphaSignal,
                      auxiliarySlotsAreAllowed(textureFacts, excluding: [signal, color],
                                               allowOpaque: true) else { return nil }
            case let .independentAlphaSignalUnderlayCompositing(signal, color, underlay):
                guard output == .premultipliedAlpha, Set(boundary.colorInputSlots) == [color, underlay],
                      representation(slot: signal, textureFacts: textureFacts) == .independentAlphaSignal,
                      auxiliarySlotsAreAllowed(textureFacts, excluding: [signal, color, underlay],
                                               allowOpaque: true) else { return nil }
            default:
                guard output != .independentAlphaSignal else { return nil }
            }
            // This describes the normalized authored math domain. The exact
            // representation of each bound slot remains in texture identities
            // and drives the one frame-owned mask, including mixed inputs.
            let input: SceneShaderColorRepresentation
            if case .independentAlphaSignalPreserving = transfer {
                input = .independentAlphaSignal
            } else {
                input = .straightAlpha
            }
            return .init(framebufferInput: input, fragmentOutput: output)
        }
        if let contract = conditionalGeneratedRGBInputContract {
            guard transfer == .straightAlphaPreserving(
                textureSlot: contract.alphaCarrierSlot
            ), hasResolvedConditionalGeneratedRGBInputContract(
                contract,
                textureFacts: textureFacts,
                premultipliedColorInputSlots:
                    premultipliedColorInputSlots
            ) else { return nil }
        }
        var framebufferRepresentations: Set<SceneShaderColorRepresentation> = []
        if case .interpolatedColor = transfer {
            // Interpolation validates only the explicitly named slots below.
            // An unrelated framebuffer fact must not widen or invalidate this
            // material's color contract.
        } else {
            for value in textureFacts {
                guard let fact = value, fact.isFramebufferInput else { continue }
                switch fact.content {
                case let .color(.resolved(representation)):
                    framebufferRepresentations.insert(representation)
                case .color(.unresolved):
                    return nil
                case .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
                     .redGreenFloat16, .data:
                    continue
                }
            }
        }
        let framebufferInput: SceneShaderColorRepresentation
        if (transfer == .opaque || transfer == .premultipliedAlpha
                || transfer == .generatedStraightAlpha
                || transfer == .sourcedAlpha),
           framebufferRepresentations.isEmpty {
            // An opaque procedural pass can declare an authored framebuffer
            // sampler that the prepared variant never reads. Use one stable
            // identity value without claiming or requiring a sampled input.
            // `.sourcedAlpha` shares the convention: its proven alpha is
            // texture-sourced, not framebuffer-sourced, so a variant with
            // no framebuffer facts makes no framebuffer-input claim.
            framebufferInput = .opaque
        } else if let contract = conditionalGeneratedRGBInputContract,
                  case let .straightAlphaPreserving(slot) = transfer,
                  contract.alphaCarrierSlot == slot {
            guard let representation = representation(
                slot: slot,
                textureFacts: textureFacts
            ), representation == .opaque
                || representation == .premultipliedAlpha else {
                return nil
            }
            // The alpha carrier defines the framebuffer projection. Other
            // color inputs may be source-proven opaque generated RGB and are
            // validated independently before this projection is resolved.
            framebufferInput = representation
        } else if case let .independentAlphaSignalCompositing(
            signalSlot,
            colorSlot
        ) = transfer {
            guard representation(slot: signalSlot, textureFacts: textureFacts)
                    == .independentAlphaSignal,
                  let color = representation(slot: colorSlot, textureFacts: textureFacts),
                  color == .opaque || color == .premultipliedAlpha,
                  auxiliarySlotsAreAllowed(
                    textureFacts,
                    excluding: [signalSlot, colorSlot],
                    allowOpaque: true
                  ) else {
                return nil
            }
            framebufferInput = color
        } else if case let .independentAlphaSignalUnderlayCompositing(
            signalSlot,
            colorSlot,
            underlaySlot
        ) = transfer {
            guard representation(slot: signalSlot, textureFacts: textureFacts)
                    == .independentAlphaSignal,
                  let color = representation(
                      slot: colorSlot, textureFacts: textureFacts
                  ),
                  let underlay = representation(
                      slot: underlaySlot, textureFacts: textureFacts
                  ),
                  color == underlay,
                  color == .opaque || color == .premultipliedAlpha,
                  auxiliarySlotsAreAllowed(
                      textureFacts,
                      excluding: [signalSlot, colorSlot, underlaySlot],
                      allowOpaque: true
                  ) else {
                return nil
            }
            framebufferInput = color
        } else if case let .defaultStraightColorBoundary(slots) = transfer {
            // Every unpremultiplied slot must carry resolved compositor color;
            // a pass without framebuffer input publishes premultiplied output
            // over an opaque-equivalent identity.
            guard framebufferRepresentations.count <= 1,
                  slots.allSatisfy({ slot in
                      guard let representation = representation(
                          slot: slot,
                          textureFacts: textureFacts
                      ) else { return false }
                      return representation == .premultipliedAlpha
                          || representation == .opaque
                  }) else { return nil }
            framebufferInput = framebufferRepresentations.first
                ?? .premultipliedAlpha
        } else if case let .interpolatedColor(slots) = transfer {
            var exactFramebufferRepresentations: Set<
                SceneShaderColorRepresentation
            > = []
            for slot in slots {
                guard textureFacts.indices.contains(slot),
                      let fact = textureFacts[slot] else { return nil }
                guard fact.isFramebufferInput else { continue }
                switch fact.content {
                case let .color(.resolved(representation)):
                    exactFramebufferRepresentations.insert(representation)
                case .color(.unresolved):
                    return nil
                case .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
                     .redGreenFloat16, .data:
                    continue
                }
            }
            // An opaque producer is already premultiplied (its alpha is one),
            // so mixing it with a premultiplied framebuffer is well-defined.
            // Keep the admission bounded to this representation pair; data,
            // straight-alpha and independent-signal inputs still fail closed.
            guard !exactFramebufferRepresentations.isEmpty,
                  exactFramebufferRepresentations.allSatisfy({
                $0 == .opaque || $0 == .premultipliedAlpha
            }) else { return nil }
            framebufferInput = exactFramebufferRepresentations.contains(
                .premultipliedAlpha
            ) ? .premultipliedAlpha : .opaque
        } else if case let .passthrough(slot) = transfer,
                  framebufferRepresentations.isEmpty {
            // A passthrough whose source is a same-layer composite or
            // another non-framebuffer publication defines its framebuffer
            // input representation from that very slot; no framebuffer fact
            // exists to derive it from. With real framebuffer facts present
            // the count==1 boundary below still owns the projection.
            guard textureFacts.indices.contains(slot),
                  let fact = textureFacts[slot],
                  case let .color(.resolved(representation)) = fact.content
            else { return nil }
            framebufferInput = representation
        } else {
            guard framebufferRepresentations.count == 1,
                  let representation = framebufferRepresentations.first else {
                return nil
            }
            framebufferInput = representation
        }

        let fragmentOutput: SceneShaderColorRepresentation
        switch transfer {
        case .unresolved:
            return nil
        case .defaultStraightColorBoundary:
            fragmentOutput = .premultipliedAlpha
        case .opaque:
            fragmentOutput = .opaque
        case let .opaqueFromStraightColor(slot):
            guard let representation = representation(
                slot: slot,
                textureFacts: textureFacts
            ), representation == .opaque || representation == .premultipliedAlpha,
               auxiliarySlotsAreAllowed(textureFacts, excluding: [slot]) else {
                return nil
            }
            fragmentOutput = .opaque
        case .premultipliedAlpha:
            guard textureFacts.allSatisfy({ value in
                guard let fact = value else { return true }
                switch fact.content {
                case .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
                     .redGreenFloat16, .data:
                    return true
                case .color:
                    return false
                }
            }) else { return nil }
            fragmentOutput = .premultipliedAlpha
        case .generatedStraightAlpha:
            fragmentOutput = .premultipliedAlpha
        case .sourcedAlpha:
            // The contract is proven while the output alpha is not opaque:
            // the terminal value returns to the compositor's premultiplied
            // boundary (the emitting backend premultiplies once) and blend
            // semantics follow the actual alpha value.
            fragmentOutput = .premultipliedAlpha
        case let .passthrough(slot):
            guard textureFacts.indices.contains(slot),
                  let fact = textureFacts[slot] else {
                return nil
            }
            guard case let .color(.resolved(representation)) =
                    fact.content else {
                return nil
            }
            fragmentOutput = representation
        case let .interpolatedColor(slots):
            guard slots.count >= 2,
                  slots == slots.sorted(),
                  Set(slots).count == slots.count else { return nil }
            let representations = slots.compactMap {
                representation(slot: $0, textureFacts: textureFacts)
            }
            guard representations.count == slots.count,
                  representations.allSatisfy({
                      $0 == .opaque || $0 == .premultipliedAlpha
                  }),
                  let representation: SceneShaderColorRepresentation = representations.contains(
                      .premultipliedAlpha
                  ) ? .premultipliedAlpha : .opaque else {
                return nil
            }
            fragmentOutput = representation
        case let .straightAlphaPreserving(slot):
            guard let representation = representation(
                slot: slot, textureFacts: textureFacts
            ), representation == .opaque || representation == .premultipliedAlpha else {
                return nil
            }
            fragmentOutput = .premultipliedAlpha
        case let .straightAlpha(slot):
            guard textureFacts.indices.contains(slot),
                  let fact = textureFacts[slot],
                  case let .color(.resolved(representation)) =
                    fact.content,
                  representation == .opaque || representation == .premultipliedAlpha,
                  associatedOverAuxiliarySlotsAreAllowed(
                      textureFacts,
                      sourceSlot: slot,
                      overlaySlot: associatedOverOverlaySlot,
                      premultipliedColorInputSlots:
                        premultipliedColorInputSlots
                  ) else {
                return nil
            }
            fragmentOutput = .premultipliedAlpha
        case let .straightAlphaUNorm(slot):
            guard textureFacts.indices.contains(slot),
                  let fact = textureFacts[slot],
                  case let .color(.resolved(representation)) = fact.content,
                  representation == .opaque || representation == .premultipliedAlpha,
                  auxiliarySlotsAreAllowed(textureFacts, excluding: [slot]) else {
                return nil
            }
            fragmentOutput = .premultipliedAlpha
        case let .independentAlphaSignal(slot):
            guard let representation = representation(
                slot: slot, textureFacts: textureFacts
            ), representation == .opaque || representation == .premultipliedAlpha,
               auxiliarySlotsAreAllowed(textureFacts, excluding: [slot]) else {
                return nil
            }
            fragmentOutput = .independentAlphaSignal
        case let .independentAlphaSignalPreserving(slot):
            guard representation(slot: slot, textureFacts: textureFacts)
                    == .independentAlphaSignal else { return nil }
            fragmentOutput = .independentAlphaSignal
        case .independentAlphaSignalCompositing,
             .independentAlphaSignalUnderlayCompositing:
            fragmentOutput = .premultipliedAlpha
        }
        return .init(
            framebufferInput: framebufferInput,
            fragmentOutput: fragmentOutput
        )
    }

    private static func representation(
        slot: Int,
        textureFacts: [ColorTextureFact?]
    ) -> SceneShaderColorRepresentation? {
        guard textureFacts.indices.contains(slot),
              let fact = textureFacts[slot],
              case let .color(.resolved(value)) =
                fact.content else { return nil }
        return value
    }

    nonisolated private enum ScalarComponent {
        case red
        case green
        case blue
        case alpha
    }

    private static func scalarComponentIsResolved(
        _ component: ScalarComponent,
        slot: Int,
        textureFacts: [ColorTextureFact?]
    ) -> Bool {
        guard textureFacts.indices.contains(slot),
              let fact = textureFacts[slot] else { return false }
        switch (component, fact.content) {
        case (_, .data):
            return true
        case (.red, .scalarRedUnorm), (.red, .redGreenUnorm),
             (.red, .scalarRedFloat16), (.red, .redGreenFloat16),
             (.green, .redGreenUnorm), (.green, .redGreenFloat16):
            return true
        case (.red, .color(.resolved(.opaque))),
             (.green, .color(.resolved(.opaque))),
             (.blue, .color(.resolved(.opaque))):
            return true
        case (.alpha, .color(.resolved)):
            return true
        case (_, .color), (_, .scalarRedUnorm), (_, .redGreenUnorm),
             (_, .scalarRedFloat16), (_, .redGreenFloat16):
            return false
        }
    }

    private static func colorTextureFact(
        _ slot: Program.TextureSlot?
    ) -> ColorTextureFact? {
        guard let slot else { return nil }
        let isGraphReference = if case .graph = slot.reference {
            true
        } else {
            false
        }
        let isFramebufferInput = switch slot.reference {
        case .graph, .provider(.sceneBackground), .provider(.sceneEnvironment): true
        default: false
        }
        return .init(
            isGraphReference: isGraphReference,
            isFramebufferInput: isFramebufferInput,
            content: slot.resource.publication.candidate.content
        )
    }

    private static func auxiliarySlotsAreAllowed(
        _ textureFacts: [ColorTextureFact?],
        excluding colorSlots: Set<Int>,
        allowOpaque: Bool = false
    ) -> Bool {
        textureFacts.enumerated().allSatisfy { index, fact in
            guard !colorSlots.contains(index), let fact else { return true }
            switch fact.content {
            case .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
                 .redGreenFloat16, .data:
                return true
            case .color(.resolved(.opaque)):
                // Opaque inputs already use the shared identity boundary.
                // Keep their content tag and raw samples; do not relabel them
                // as data or admit alpha-associated auxiliary colors.
                return allowOpaque
            case .color:
                return false
            }
        }
    }

    /// Associated-over and overlay-alpha authored math consumes straight RGBA.
    /// Typed data remains unchanged; a resolved premultiplied color overlay is
    /// legal only when the exact compiled Program records that slot in its
    /// input-representation ABI and unpremultiplies it before authored math.
    private static func associatedOverAuxiliarySlotsAreAllowed(
        _ textureFacts: [ColorTextureFact?],
        sourceSlot: Int,
        overlaySlot: Int?,
        premultipliedColorInputSlots: Set<Int>
    ) -> Bool {
        guard let overlaySlot, overlaySlot != sourceSlot,
              textureFacts.indices.contains(overlaySlot),
              let overlay = textureFacts[overlaySlot]
        else {
            return premultipliedColorInputSlots.isEmpty
                && auxiliarySlotsAreAllowed(
                    textureFacts,
                    excluding: [sourceSlot]
                )
        }
        switch overlay.content {
        case .data:
            return premultipliedColorInputSlots.isEmpty
                && auxiliarySlotsAreAllowed(
                textureFacts,
                excluding: [sourceSlot, overlaySlot]
            )
        case .color(.resolved(.premultipliedAlpha)):
            return premultipliedColorInputSlots == Set([overlaySlot])
                && auxiliarySlotsAreAllowed(
                    textureFacts,
                    excluding: [sourceSlot, overlaySlot]
                )
        case .color, .scalarRedUnorm, .redGreenUnorm, .scalarRedFloat16,
             .redGreenFloat16:
            return false
        }
    }
}
