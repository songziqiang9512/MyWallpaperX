import Metal

nonisolated extension SceneResolvedMaterialExecutionCapabilityCatalog {
    func launchPipelineWarmupPlans(
        device: MTLDevice, terminalSamples: Int = 1
    ) -> [SceneResolvedMaterialPassEncoder.WarmupPlan] {
        launchPipelineWarmupCapabilities.flatMap { capability in
            let firstCapturedMaterial = capability.firstCapturedMaterial
            return Array(capability.materials.values).sorted {
                identity($0.key) < identity($1.key)
            }.flatMap { material -> [SceneResolvedMaterialPassEncoder.WarmupPlan] in
                let snapshot = material.variants.launchEnvelopeCapabilitySnapshot()
                guard snapshot.allEntriesReady, !snapshot.variants.isEmpty else {
                    return []
                }
                let writeMask: MTLColorWriteMask = switch material.attachmentStorage {
                case .color: .all
                case .scalarRedUnorm, .scalarRedFloat16: .red
                case .redGreenUnorm, .redGreenFloat16: [.red, .green]
                case .preservedRGBAUnorm: .all
                }
                return snapshot.variants.flatMap { variant in
                    func plan(_ format: MTLPixelFormat,
                              _ role: SceneResolvedMaterialProgram.PassRole, samples: Int = 1)
                        -> SceneResolvedMaterialPassEncoder.WarmupPlan? {
                        .init(identity: identity(material.key),
                              prepared: variant.preparedAssembly,
                              pixelFormat: format, sampleCount: samples, writeMask: writeMask,
                              passRole: role, device: device)
                    }
                    var plans = [plan(material.targetFormat.metalPixelFormat,
                                      .offscreenOverwrite)].compactMap { $0 }
                    if firstCapturedMaterial == material.key,
                       material.attachmentStorage == .color,
                       variant.frontendProgram.localAttachmentOverwrite != nil,
                       let captureTail = plan(material.targetFormat.metalPixelFormat,
                           .offscreenAttachmentOverwrite) {
                        plans.append(captureTail)
                    }
                    let fields = variant.frontendProgram.uniformLayout.fields
                    if capability.supportsTerminalMaterialReplay,
                       capability.placementTails.isEmpty
                        || capability.placementTails[material.key.effect] == material.key,
                       variant.frontendProgram.supportsTerminalMaterialReplay,
                       material.attachmentStorage == .color,
                       fields.contains(where: {
                           $0.authoredName == "mwxRenderSize" && $0.type == .float2
                       }), fields.contains(where: {
                           $0.authoredName == "g_ModelViewProjectionMatrix"
                               && $0.type == .float4x4
                       }) {
                        let roles: [SceneResolvedMaterialProgram.PassRole]
                        if capability.terminalReadsCurrentAttachment {
                            roles = capability.terminalReplayBlendMode == 0
                                && variant.frontendProgram.attachmentReadVariant != nil
                                ? [.terminalAttachmentSourceOver,
                                   .terminalAttachmentStraightSourceOver] : []
                        } else {
                            switch capability.terminalReplayBlendMode {
                            case 0: roles = [.terminalSourceOver, .terminalStraightSourceOver]
                            case 31: roles = [.terminalAdditive, .terminalStraightAdditive]
                            default: roles = []
                            }
                        }
                        plans += [MTLPixelFormat.bgra8Unorm, .rgba16Float]
                            .flatMap { format in
                                var projected = roles.compactMap { plan(format, $0) }
                                if terminalSamples > 1, capability.sourceRoute == .capturedLayerTexture,
                                   variant.supportsLocalTerminalRaster {
                                    projected += roles.compactMap { role in
                                        (role == .terminalSourceOver || role == .terminalStraightSourceOver)
                                            ? plan(format, role, samples: terminalSamples) : nil
                                    }
                                }
                                return projected
                            }
                    }
                    return plans
                }
            }
        }
    }

    private func identity(_ key: MaterialKey) -> String {
        "\(key.effect.layerID):\(key.effect.effectIndex):"
            + "\(key.effect.descriptorID.utf8.count)#"
            + "\(key.effect.descriptorID):\(key.nodeIndex)"
    }
}
