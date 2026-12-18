import Metal

nonisolated extension SceneResolvedMaterialExecutionCapabilityCatalog {
    func launchPipelineWarmupPlans(
        device: MTLDevice, terminalSamples: Int = 1
    ) -> [SceneResolvedMaterialPassEncoder.WarmupPlan] {
        var plans: [SceneResolvedMaterialPassEncoder.WarmupPlan] = []
        for capability in launchPipelineWarmupCapabilities {
            let firstCapturedMaterial = capability.firstCapturedMaterial
            let orderedMaterials = capability.materials.values.map {
                (identity: identity($0.key), material: $0)
            }.sorted { $0.identity < $1.identity }
            for (identity, material) in orderedMaterials {
                let snapshot = material.variants.launchEnvelopeCapabilitySnapshot()
                guard snapshot.allEntriesReady, !snapshot.variants.isEmpty else { continue }
                let writeMask: MTLColorWriteMask = switch material.attachmentStorage {
                case .color: .all
                case .scalarRedUnorm, .scalarRedFloat16: .red
                case .redGreenUnorm, .redGreenFloat16: [.red, .green]
                case .preservedRGBAUnorm: .all
                }
                let targetFormat = material.targetFormat.metalPixelFormat
                let capturesAttachment = firstCapturedMaterial == material.key
                    && material.attachmentStorage == .color
                let allowsTerminalReplay = capability.supportsTerminalMaterialReplay
                    && (capability.placementTails.isEmpty
                        || capability.placementTails[material.key.effect] == material.key)
                    && material.attachmentStorage == .color
                for variant in snapshot.variants {
                    func appendPlan(_ format: MTLPixelFormat,
                                    _ role: SceneResolvedMaterialProgram.PassRole, samples: Int = 1) {
                        if let plan = SceneResolvedMaterialPassEncoder.WarmupPlan(
                            identity: identity, prepared: variant.preparedAssembly,
                            pixelFormat: format, sampleCount: samples, writeMask: writeMask,
                            passRole: role, device: device
                        ) {
                            plans.append(plan)
                        }
                    }
                    appendPlan(targetFormat, .offscreenOverwrite)
                    if capturesAttachment, variant.frontendProgram.localAttachmentOverwrite != nil {
                        appendPlan(targetFormat, .offscreenAttachmentOverwrite)
                    }
                    let fields = variant.frontendProgram.uniformLayout.fields
                    guard allowsTerminalReplay, variant.frontendProgram.supportsTerminalMaterialReplay,
                          fields.contains(where: { $0.authoredName == "mwxRenderSize" && $0.type == .float2 }),
                          fields.contains(where: { $0.authoredName == "g_ModelViewProjectionMatrix" && $0.type == .float4x4 })
                    else { continue }
                    let roles: [SceneResolvedMaterialProgram.PassRole]
                    if capability.terminalReadsCurrentAttachment {
                        roles = capability.terminalReplayBlendMode == 0
                            && variant.frontendProgram.attachmentReadVariant != nil
                            ? [.terminalAttachmentSourceOver, .terminalAttachmentStraightSourceOver] : []
                    } else {
                        switch capability.terminalReplayBlendMode {
                        case 0: roles = [.terminalSourceOver, .terminalStraightSourceOver]
                        case 31: roles = [.terminalAdditive, .terminalStraightAdditive]
                        default: roles = []
                        }
                    }
                    for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
                        for role in roles { appendPlan(format, role) }
                        if terminalSamples > 1, capability.sourceRoute == .capturedLayerTexture,
                           variant.supportsLocalTerminalRaster {
                            for role in roles where role == .terminalSourceOver || role == .terminalStraightSourceOver {
                                appendPlan(format, role, samples: terminalSamples)
                            }
                        }
                    }
                }
            }
        }
        return plans
    }

    private func identity(_ key: MaterialKey) -> String {
        "\(key.effect.layerID):\(key.effect.effectIndex):"
            + "\(key.effect.descriptorID.utf8.count)#"
            + "\(key.effect.descriptorID):\(key.nodeIndex)"
    }
}
