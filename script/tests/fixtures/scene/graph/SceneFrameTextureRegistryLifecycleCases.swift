extension Harness {
    static func environmentPublication(_ device: MTLDevice) -> [String: Bool] {
        func texture(_ levels: Int, format: MTLPixelFormat = .rgba16Float, usage: MTLTextureUsage = [.shaderRead, .renderTarget]) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 33, height: 17, mipmapped: false)
            d.mipmapLevelCount = levels; d.usage = usage
            return device.makeTexture(descriptor: d)!
        }
        let capped = texture(2)
        // This is a publication-unit fixture identity, not a claim that a
        // submission owner produced this texture. Owner receipts are exercised
        // by test_scene_persistent_color_output's actual completion chain.
        let source = SceneCompletedColorSourceIdentity(frameIndex: 41, frameEpoch: 5,
            executionEpoch: 2,
            commandBufferObservationID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            allocationGeneration: 9,
            resetEpoch: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!)
        let otherProducer = SceneCompletedColorSourceIdentity(frameIndex: source.frameIndex,
            frameEpoch: source.frameEpoch, executionEpoch: source.executionEpoch,
            commandBufferObservationID: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            allocationGeneration: source.allocationGeneration, resetEpoch: source.resetEpoch)
        let first = SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 3, texture: capped, source: source)!
        let second = SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 8, allocationGeneration: 3, texture: capped, source: source)!
        let replacement = SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 4, texture: capped, source: source)!
        let changedProducer = SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 3, texture: capped, source: otherProducer)!
        let candidate = first.publication.candidate
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm,
            width: 33, height: 17, mipmapped: false)
        descriptor.mipmapLevelCount = 2
        descriptor.usage = .shaderRead
        let ordinaryR8 = device.makeTexture(descriptor: descriptor)!
        descriptor.swizzle = .init(red: .zero, green: .zero, blue: .zero, alpha: .one)
        let opaqueBlack = device.makeTexture(descriptor: descriptor)!
        let cleared = SceneFrameTextureResource.clearedFrameEnvironment(frameEpoch: 7, allocationGeneration: 3,
            texture: opaqueBlack)!
        let current = SceneFrameTextureRegistrySnapshot(frameEpoch: 7, frameIndex: 41, entries: [:])
        let stale = SceneFrameTextureRegistrySnapshot(frameEpoch: 8, frameIndex: 41, entries: [:])
        return [
            "clearedEnvironmentReadyInCurrentFrame": current.overlayingPreparedSceneEnvironment(.ready(cleared)) != nil
                && cleared.publication.candidate.identity == .provider(.clearedSceneEnvironment(
                    frameEpoch: 7, allocationGeneration: 3))
                && cleared.publication.candidate.mappedSize == CGSize(width: 33, height: 17),
            "clearedEnvironmentStaleRejected": stale.overlayingPreparedSceneEnvironment(.ready(cleared)) == nil,
            "clearedEnvironmentRegularR8Rejected": SceneFrameTextureResource.clearedFrameEnvironment(
                frameEpoch: 7, allocationGeneration: 3, texture: ordinaryR8) == nil,
            "environmentExactAtom": first.publication.isComplete && first.resourceGeneration == 3
                && first.publication.requestIdentity == .sceneEnvironment && first.publication.contentGeneration == 7
                && candidate.texture === capped && candidate.identity == .provider(.sceneEnvironment(frameEpoch: 7, allocationGeneration: 3, source: source))
                && candidate.generation == .provider(contentGeneration: 7)
                && candidate.purpose == .premultipliedColor && candidate.uvTransform == .identity,
            "environmentEpochChangesAtom": !first.publication.isSameAtom(as: second.publication),
            "environmentAllocationChangesAtom": !first.publication.isSameAtom(as: replacement.publication),
            "environmentProducerSubmissionChangesAtom": first.publication.contentGeneration == changedProducer.publication.contentGeneration
                && first.resourceGeneration == changedProducer.resourceGeneration
                && candidate.texture === changedProducer.publication.texture
                && !first.publication.isSameAtom(as: changedProducer.publication),
            "environmentBelowAndAboveCapRejected": [1, 3, 6].allSatisfy {
                SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 3,
                    texture: texture($0), source: source) == nil
            },
            "environmentUnsupportedFormatRejected": SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 3, texture: texture(2, format: .rgba32Float), source: source) == nil,
            "environmentNoRenderTargetRejected": SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 7, allocationGeneration: 3, texture: texture(2, usage: .shaderRead), source: source) == nil,
            "environmentZeroEpochRejected": SceneFrameTextureResource.sameFrameEnvironment(frameEpoch: 0, allocationGeneration: 3, texture: capped, source: source) == nil
        ]
    }

    static func videoAndRollbackCases(
        dynamicTexture: MTLTexture,
        replacementDynamicTexture: MTLTexture,
        staleDynamicTexture: MTLTexture
    ) -> [String: Any] {
        let videoRegistry = SceneFrameTextureRegistry()
        let videoRequest = SceneFrameTextureIdentity.layerSource(13)
        func videoPublication(
            _ texture: MTLTexture,
            generation: UInt64,
            epoch: UInt64
        ) -> SceneTextureProviderPublication {
            publication(
                texture,
                generation: generation,
                requestIdentity: videoRequest,
                identity: .provider(.video(
                    layerID: 13,
                    lifecycleEpoch: epoch
                ))
            )
        }
        videoRegistry.beginFrame(
            layerSources: [13: dynamicTexture],
            explicitLayerSources: [
                13: videoPublication(dynamicTexture, generation: 10, epoch: 100)
            ]
        )
        let initialVideo = videoRegistry.resource(for: videoRequest)!
        videoRegistry.beginFrame(
            layerSources: [13: replacementDynamicTexture],
            explicitLayerSources: [
                13: videoPublication(
                    replacementDynamicTexture,
                    generation: 10,
                    epoch: 100
                )
            ]
        )
        let sameGenerationVideo = videoRegistry.resource(for: videoRequest)!
        videoRegistry.beginFrame(
            layerSources: [13: staleDynamicTexture],
            explicitLayerSources: [
                13: videoPublication(staleDynamicTexture, generation: 9, epoch: 100)
            ]
        )
        let staleVideo = videoRegistry.resource(for: videoRequest)!
        videoRegistry.beginFrame(
            layerSources: [13: replacementDynamicTexture],
            explicitLayerSources: [
                13: videoPublication(
                    replacementDynamicTexture,
                    generation: 1,
                    epoch: 101
                )
            ]
        )
        let rebuiltVideo = videoRegistry.resource(for: videoRequest)!
        videoRegistry.beginFrame(
            layerSources: [13: staleDynamicTexture],
            explicitLayerSources: [
                13: videoPublication(staleDynamicTexture, generation: 11, epoch: 100)
            ]
        )
        let oldLifecycleVideo = videoRegistry.resource(for: videoRequest)!
        let videoLifecycleGenerationIsAtomic =
            sameGenerationVideo.resourceGeneration == initialVideo.resourceGeneration
            && sameGenerationVideo.publication.texture === dynamicTexture
            && staleVideo.resourceGeneration == initialVideo.resourceGeneration
            && staleVideo.publication.texture === dynamicTexture
            && rebuiltVideo.resourceGeneration > initialVideo.resourceGeneration
            && rebuiltVideo.publication.contentGeneration == 1
            && rebuiltVideo.publication.texture === replacementDynamicTexture
            && oldLifecycleVideo.resourceGeneration == rebuiltVideo.resourceGeneration
            && oldLifecycleVideo.publication.texture === replacementDynamicTexture

        let rollbackRegistry = SceneFrameTextureRegistry()
        let rollbackRequest = SceneFrameTextureIdentity.layerSource(21)
        let rollbackInitial = publication(
            dynamicTexture,
            generation: 50,
            requestIdentity: rollbackRequest
        )
        rollbackRegistry.beginFrame(
            layerSources: [21: dynamicTexture],
            explicitLayerSources: [21: rollbackInitial]
        )
        let rollbackInitialResource = rollbackRegistry.resource(
            for: rollbackRequest
        )!
        rollbackRegistry.commitFramePublication()
        rollbackRegistry.beginFrame(
            layerSources: [21: replacementDynamicTexture],
            explicitLayerSources: [
                21: publication(
                    replacementDynamicTexture,
                    generation: 51,
                    requestIdentity: rollbackRequest
                )
            ]
        )
        rollbackRegistry.discardFramePublication()
        rollbackRegistry.beginFrame(
            layerSources: [21: dynamicTexture],
            explicitLayerSources: [21: rollbackInitial]
        )
        let rollbackRestoredResource = rollbackRegistry.resource(
            for: rollbackRequest
        )!
        let framePublicationDiscardRestoresPrevious =
            rollbackRestoredResource.publication.texture === dynamicTexture
            && rollbackRestoredResource.publication.contentGeneration == 50
            && rollbackRestoredResource.resourceGeneration
                == rollbackInitialResource.resourceGeneration
        let replacementRegistry = SceneFrameTextureRegistry()
        let tailDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 16, height: 8, mipmapped: true)
        var tail = dynamicTexture.device.makeTexture(descriptor: tailDescriptor)
        weak var retiredTail = tail
        replacementRegistry.beginFrame(frameIndex: 1, layerSources: [21: tail!])
        replacementRegistry.commitFramePublication()
        tail = nil
        replacementRegistry.beginFrame(frameIndex: 2, layerSources: [21: replacementDynamicTexture])
        let keptUntilCommit = retiredTail != nil
        replacementRegistry.commitFramePublication()
        let replacedTextureRetiresAtCommit = keptUntilCommit && retiredTail == nil
            && replacementRegistry.texture(for: rollbackRequest) === replacementDynamicTexture
        return [
            "replacedTextureRetiresAtCommit": replacedTextureRetiresAtCommit,
            "videoLifecycleGenerationIsAtomic": videoLifecycleGenerationIsAtomic,
            "framePublicationDiscardRestoresPrevious":
                framePublicationDiscardRestoresPrevious,
        ]
    }

    static func systemAbsenceRetirementChecks(_ device: MTLDevice) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        for previous in [false, true] {
            for purpose in [SceneTextureLoadPurpose.premultipliedColor, .preservedChannels, .mask] {
                let provider = SceneSystemProviderTextureIdentity(
                    name: previous ? "$mediaPreviousThumbnail" : "$mediaThumbnail", purpose: purpose)
                let request = SceneFrameTextureIdentity.system(provider)
                let identity = SceneTextureResourceIdentity.provider(previous ? .mediaThumbnailPrevious : .mediaThumbnailCurrent)
                let content: SceneTextureContent = purpose == .premultipliedColor
                    ? .color(.resolved(.premultipliedAlpha)) : .data
                let prefix = provider.reportToken + "-"
                let registry = SceneFrameTextureRegistry()
                var frameIndex: UInt64 = 0
                func begin(_ state: SceneTextureProviderState) {
                    frameIndex += 1
                    registry.beginFrame(frameIndex: frameIndex, layerSources: [:],
                        systemProviderStates: [provider: state])
                }
                weak var oldTexture: MTLTexture?
                var heldSnapshot: SceneFrameTextureRegistrySnapshot?
                autoreleasepool {
                    let initial = texture(device)
                    oldTexture = initial
                    begin(.ready(publication(initial, generation: 30, requestIdentity: request,
                        identity: identity, purpose: purpose, content: content)))
                    checks[prefix + "real-ready-atom"] = registry.resource(for: request)?.publication.isComplete == true
                    registry.commitFramePublication()
                }
                begin(.pending)
                registry.commitFramePublication()
                checks[prefix + "pending-keeps-committed"] = oldTexture != nil
                begin(.unavailable)
                registry.commitFramePublication()
                checks[prefix + "unavailable-keeps-committed"] = oldTexture != nil
                begin(.absent)
                checks[prefix + "baseline-keeps-old-until-decision"] = oldTexture != nil
                registry.discardFramePublication()
                autoreleasepool {
                    let initial = oldTexture!
                    begin(.ready(publication(initial, generation: 30, requestIdentity: request,
                        identity: identity, purpose: purpose, content: content)))
                    checks[prefix + "discard-restores-old-publication"] =
                        registry.resource(for: request)?.publication.texture === initial
                    registry.commitFramePublication()
                    heldSnapshot = registry.snapshot()
                }
                begin(.absent)
                registry.commitFramePublication()
                checks[prefix + "accepted-clear-is-absent"] = {
                    if case .absent? = registry.lookup(request) { return true }
                    return false
                }()
                checks[prefix + "old-snapshot-keeps-atom"] = oldTexture != nil
                    && heldSnapshot?.resource(for: request)?.publication.texture === oldTexture
                heldSnapshot = nil
                checks[prefix + "accepted-clear-releases-old"] = oldTexture == nil

                weak var submittedTexture: MTLTexture?
                autoreleasepool {
                    guard let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
                          let event = device.makeSharedEvent(),
                          let destination = device.makeBuffer(length: 1_024, options: .storageModeShared) else { return }
                    defer { event.signaledValue = 1 }
                    var source: MTLTexture? = texture(device)
                    submittedTexture = source
                    begin(.ready(publication(source!, generation: 31, requestIdentity: request,
                        identity: identity, purpose: purpose, content: content)))
                    registry.commitFramePublication()
                    command.encodeWaitForEvent(event, value: 1)
                    var blit = command.makeBlitCommandEncoder()
                    guard blit != nil else { return }
                    blit!.copy(from: source!, sourceSlice: 0, sourceLevel: 0,
                        sourceOrigin: .init(x: 0, y: 0, z: 0), sourceSize: .init(width: 4, height: 4, depth: 1),
                        to: destination, destinationOffset: 0, destinationBytesPerRow: 256,
                        destinationBytesPerImage: 1_024)
                    blit!.endEncoding()
                    blit = nil
                    command.commit()
                    source = nil
                    begin(.absent)
                    registry.commitFramePublication()
                    checks[prefix + "submitted-gpu-keeps-old"] = submittedTexture != nil
                        && command.status != .completed && command.status != .error
                    event.signaledValue = 1
                    command.waitUntilCompleted()
                    checks[prefix + "gpu-completes-after-clear"] = command.status == .completed && command.error == nil
                }
                checks[prefix + "completed-gpu-releases-old"] = submittedTexture == nil
            }
        }
        return checks
    }

    static func maskedAuthorRetirementChecks(_ device: MTLDevice) -> [String: Bool] {
        let registry = SceneFrameTextureRegistry()
        let layer: SceneFrameTextureIdentity = .layerSource(8)
        let graph: SceneFrameTextureIdentity = .graph(.init(
            kind: .layerSource, layerID: 8, effect: nil, name: nil))
        let userTexture = texture(device)
        let property = SceneUserPropertyTextureIdentity(propertyKey: "replacement", purpose: .premultipliedColor)!
        let user = SceneFrameTextureIdentity.materialUserProperty(property)
        var wrongTexturePreservesSource = false
        weak var previous: MTLTexture?
        autoreleasepool {
            let old = texture(device)
            previous = old
            registry.beginFrame(layerSources: [8: old],
                explicitLayerSources: [8: publication(old, generation: 1)],
                userPropertyStates: [property: .ready(publication(userTexture,
                    generation: 2, requestIdentity: user))])
            registry.commitFramePublication()
            registry.retireLayerSource(8, matching: userTexture)
            wrongTexturePreservesSource = registry.texture(for: layer) === old
                && registry.texture(for: graph) === old
            registry.retireLayerSource(8, matching: old)
        }
        return [
            "wrongTexturePreservesSource": wrongTexturePreservesSource,
            "maskedAuthorReleasesWithoutAnotherFrame": previous == nil,
            "bothSourceIdentitiesRetire": registry.lookup(layer) == nil && registry.lookup(graph) == nil,
            "replacementBindingRemains": registry.resource(for: user)?.publication.texture === userTexture
                && registry.texture(for: .userProperty(property.propertyKey)) === userTexture,
        ]
    }

    static func propertyResetRetirementChecks(_ device: MTLDevice) -> [String: Bool] {
        let resetRegistry = SceneFrameTextureRegistry()
        let property = SceneUserPropertyTextureIdentity(
            propertyKey: "retired-cover", purpose: .premultipliedColor
        )!
        let request = SceneFrameTextureIdentity.materialUserProperty(property)
        weak var oldTexture: MTLTexture?
        var oldResourceGeneration: UInt64 = 0
        autoreleasepool {
            let initial = texture(device)
            oldTexture = initial
            resetRegistry.beginFrame(layerSources: [:],
                userPropertyTextures: [property.propertyKey: initial],
                userPropertyStates: [property: .ready(publication(initial,
                    generation: 30, requestIdentity: request))])
            oldResourceGeneration = resetRegistry.resource(for: request)!.resourceGeneration
            resetRegistry.commitFramePublication()
        }
        resetRegistry.beginFrame(layerSources: [:], userPropertyStates: [property: .pending])
        resetRegistry.commitFramePublication()
        let pendingKeepsCommitted = oldTexture != nil
        resetRegistry.beginFrame(layerSources: [:], userPropertyStates: [property: .absent])
        let baselineKeepsOldUntilDecision = oldTexture != nil
        resetRegistry.discardFramePublication()
        var discardedResetRestoresOld = false
        autoreleasepool {
            let initial = oldTexture!
            resetRegistry.beginFrame(layerSources: [:],
                userPropertyTextures: [property.propertyKey: initial],
                userPropertyStates: [property: .ready(publication(initial,
                    generation: 30, requestIdentity: request))])
            let restored = resetRegistry.resource(for: request)!
            discardedResetRestoresOld = restored.publication.texture === initial
                && restored.resourceGeneration == oldResourceGeneration
            resetRegistry.commitFramePublication()
        }
        autoreleasepool {
            resetRegistry.beginFrame(layerSources: [:], userPropertyStates: [property: .absent])
            resetRegistry.commitFramePublication()
        }
        let acceptedResetReleasesOld = oldTexture == nil
        let replacement = texture(device)
        resetRegistry.beginFrame(layerSources: [:],
            userPropertyTextures: [property.propertyKey: replacement],
            userPropertyStates: [property: .ready(publication(replacement,
                generation: 31, requestIdentity: request))])
        let newResource = resetRegistry.resource(for: request)!
        return [
            "pendingKeepsCommitted": pendingKeepsCommitted,
            "baselineKeepsOldUntilDecision": baselineKeepsOldUntilDecision,
            "discardedResetRestoresOld": discardedResetRestoresOld,
            "acceptedResetReleasesOld": acceptedResetReleasesOld,
            "sameKeyNewGenerationPublishes": newResource.publication.texture === replacement
                && newResource.publication.contentGeneration == 31
                && newResource.resourceGeneration > oldResourceGeneration,
        ]
    }
}
