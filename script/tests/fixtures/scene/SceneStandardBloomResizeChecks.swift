import Foundation
import Metal

enum SceneStandardBloomResizeChecks {
    private struct Input {
        let width: Int
        let height: Int
        let levels: [[Int]]
        let bgra: [UInt8]

        init(_ width: Int, _ height: Int, _ levels: [[Int]]) {
            self.width = width
            self.height = height
            self.levels = levels
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let index = (y * width + x) * 4
                    if (width / 2 - 12..<width / 2 + 12).contains(x)
                        && (height / 2 - 10..<height / 2 + 10).contains(y) {
                        pixels[index] = 255
                        pixels[index + 1] = 255
                        pixels[index + 2] = 255
                    }
                    pixels[index + 3] = UInt8(100 + (3 * x + 5 * y) % 156)
                }
            }
            bgra = pixels
        }

        var extents: [[Int]] { levels + [levels[0], [width, height]] }

        func halo(_ pixels: [UInt8]) -> [UInt8] {
            [1, 4, 8, 16, 24].map { distance in
                pixels[(height / 2 * width + width / 2 + 11 + distance) * 4 + 2]
            }
        }
    }

    private struct Encoded {
        let source: MTLTexture
        let prepared: Bool
        let encoded: Bool
        let attachments: [[NSNumber]]

        var tokens: [UInt64] { attachments.map { $0[5].uint64Value } }
        var extents: [[Int]] { attachments.map { [$0[0].intValue, $0[1].intValue] } }
    }

    private struct Drawn {
        let work: Encoded
        let completed: Bool
        let output: [UInt8]

        func facts(_ input: Input) -> [String: Any] {
            ["prepared": work.prepared, "encoded": work.encoded, "completed": completed,
             "extents": work.extents, "halo": input.halo(output).map(Int.init),
             "intermediateTokens": Array(work.tokens.dropLast())]
        }
    }

    static func run(device: MTLDevice, queue: MTLCommandQueue) -> [String: Any] {
        let large = Input(640, 384, [[160, 96], [80, 48]])
        let small = Input(128, 84, [[32, 21], [16, 10]])
        let sameTargets = Input(131, 87, [[32, 21], [16, 10]])
        let budget = SceneResourceBudget.shared
        let cfg = SceneBloomConfiguration(enabled: true, strength: 1, threshold: 0.1,
                                          tint: SIMD3(repeating: 1))
        var failures: [String] = []
        func check(_ condition: Bool, _ why: String) {
            if !condition { failures.append(why) }
        }

        func encode(_ input: Input, bloom: SceneBloomPostProcess, command: MTLCommandBuffer,
                    configuration: SceneBloomConfiguration? = nil) -> Encoded {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: input.width, height: input.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let source = device.makeTexture(descriptor: descriptor)!
            input.bgra.withUnsafeBytes {
                source.replace(region: MTLRegionMake2D(0, 0, input.width, input.height), mipmapLevel: 0,
                    withBytes: $0.baseAddress!, bytesPerRow: input.width * 4)
            }
            let configuration = configuration ?? cfg
            let prepared = bloom.prepareCapacity(configuration: configuration, source: source)
            MWXArmEncoderFault(command, 0)
            let encoded = bloom.encode(configuration: configuration, source: source, commandBuffer: command)
            return .init(source: source, prepared: prepared, encoded: encoded,
                         attachments: MWXEncoderAttachmentTrace())
        }

        func readback(_ work: Encoded, command: MTLCommandBuffer) -> Drawn {
            command.waitUntilCompleted()
            let source = work.source
            var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
            bytes.withUnsafeMutableBytes {
                source.getBytes($0.baseAddress!, bytesPerRow: source.width * 4,
                    from: MTLRegionMake2D(0, 0, source.width, source.height), mipmapLevel: 0)
            }
            return .init(work: work, completed: command.status == .completed && command.error == nil, output: bytes)
        }

        func draw(_ input: Input, bloom: SceneBloomPostProcess,
                  configuration: SceneBloomConfiguration? = nil) -> Drawn {
            autoreleasepool {
                let command = queue.makeCommandBuffer()!
                let work = encode(input, bloom: bloom, command: command, configuration: configuration)
                command.commit()
                return readback(work, command: command)
            }
        }

        func confirm(_ drawn: Drawn, _ input: Input, _ label: String) {
            check(drawn.work.prepared && drawn.work.encoded && drawn.completed, "\(label) command")
            check(drawn.work.extents == input.extents, "\(label) real render extents")
            check(drawn.work.attachments.map { $0[4].uintValue } == [
                MTLLoadAction.dontCare.rawValue, MTLLoadAction.dontCare.rawValue,
                MTLLoadAction.dontCare.rawValue, MTLLoadAction.load.rawValue], "\(label) render load actions")
            check(input.halo(drawn.output)[1] > 0, "\(label) original black pixels received halo")
            check(drawn.output.indices.allSatisfy {
                $0 % 4 == 3 ? drawn.output[$0] == input.bgra[$0] : drawn.output[$0] >= input.bgra[$0]
            }, "\(label) source alpha and base RGB")
        }

        func fresh(_ input: Input) -> Drawn {
            autoreleasepool { draw(input, bloom: SceneBloomPostProcess(device: device)!) }
        }

        let enabledTarget = SceneDynamicTarget.scene(.bloomEnabled)
        let thresholdTarget = SceneDynamicTarget.scene(.bloomThreshold)
        let strengthTarget = SceneDynamicTarget.scene(.bloomStrength)
        let tintTarget = SceneDynamicTarget.scene(.bloomTint)
        let hdrTarget = SceneDynamicTarget.scene(.bloomHDRThreshold)
        let frozen = SceneDynamicSnapshotResolver().resolve(frameIndex: 7, generation: 2,
            definitions: [
                .init(target: enabledTarget, valueType: .bool, authoredValue: .bool(true)),
                .init(target: thresholdTarget, valueType: .scalar, authoredValue: .scalar(0.1)),
                .init(target: strengthTarget, valueType: .scalar, authoredValue: .scalar(1)),
                .init(target: tintTarget, valueType: .vector3, authoredValue: .vector3(1, 1, 1)),
                .init(target: hdrTarget, valueType: .scalar, authoredValue: .scalar(0.3)),
            ],
            userValues: [thresholdTarget: .scalar(1), hdrTarget: .scalar(1)],
            timelineValues: [strengthTarget: .scalar(0.5)],
            sceneScriptValues: [tintTarget: .vector3(1, 0.7, 0.5)]).snapshot
        let pausedBloom = cfg.resolving(frozen, frozenUserValues: [
            thresholdTarget: .scalar(0.2), strengthTarget: .scalar(2), tintTarget: .vector3(0, 0, 0),
        ])
        check(cfg.resolving(frozen).threshold == 1 && pausedBloom.threshold == 0.2
            && pausedBloom.strength == 0.5 && pausedBloom.tint == SIMD3(1, 0.7, 0.5),
            "frozen user edit preserves higher priority producers")
        check(cfg.resolving(frozen, frozenUserValues: [:]).threshold == 0.1
            && !cfg.resolving(frozen, frozenUserValues: [enabledTarget: .bool(false)]).enabled,
            "frozen user reset and disable use the prepared binding")
        var hdr = cfg
        hdr.hdr = .init(strength: 1, threshold: 0.3, scatter: 0.7, feather: 0.5, iterations: 4)
        check(hdr.resolving(frozen, frozenUserValues: [hdrTarget: .scalar(0.5)]).hdr?.threshold == 0.5,
              "frozen HDR edit uses the current HDR field")
        var suppressed = cfg
        suppressed.suppressedByQuality = true
        check(suppressed.resolving(frozen, frozenUserValues: [thresholdTarget: .scalar(0)]) == suppressed,
              "disabled quality does not accept a frozen Bloom override")
        autoreleasepool {
            let owner = SceneBloomPostProcess(device: device)!
            let before = draw(small, bloom: owner, configuration: cfg.resolving(frozen))
            let after = draw(small, bloom: owner, configuration: pausedBloom)
            check(!before.work.encoded && before.output == small.bgra, "frozen no-contribution input preserves source")
            confirm(after, small, "frozen authored edit reaches the Metal halo")
        }

        for (label, config) in [
            ("black tint", SceneBloomConfiguration(enabled: true, strength: 2, threshold: 0.1, tint: .zero)),
            ("brightness ceiling", SceneBloomConfiguration(enabled: true, strength: 2, threshold: 1, tint: SIMD3(1, 0.25, 0.5))),
        ] {
            let staticDefinitions = SceneDynamicSnapshotResolver.prepare(definitions: [])
            check(config.preparation(for: .bgra8Unorm, definitions: staticDefinitions) == .zeroContribution,
                  "cold \(label) needs no pipelines")
            check(config.preparation(for: .rgba16Float, definitions: staticDefinitions) == .pipeline,
                  "cold \(label) leaves float preparation unchanged")
            let dynamicInputs: [SceneDynamicTargetDefinition] = [
                .init(target: .scene(.bloomStrength), valueType: .scalar, authoredValue: .scalar(2)),
                .init(target: .scene(.bloomThreshold), valueType: .scalar, authoredValue: .scalar(1)),
                .init(target: .scene(.bloomTint), valueType: .vector3, authoredValue: .vector3(1, 1, 1)),
            ]
            for input in dynamicInputs {
                let definitions = SceneDynamicSnapshotResolver.prepare(definitions: [input])
                check(config.preparation(for: .bgra8Unorm, definitions: definitions) == .pipeline,
                      "cold \(label) keeps planned writer \(input.target)")
            }
            let enableDefinitions = SceneDynamicSnapshotResolver.prepare(definitions: [
                .init(target: .scene(.bloomEnabled), valueType: .bool, authoredValue: .bool(true)),
            ])
            check(config.preparation(for: .bgra8Unorm, definitions: enableDefinitions) == .zeroContribution,
                  "an enable switch cannot restore cold \(label)")
            autoreleasepool {
                let owner = SceneBloomPostProcess(device: device)!
                let initialBudget = budget.snapshot.residentBytes
                let command = queue.makeCommandBuffer()!
                let work = encode(small, bloom: owner, command: command, configuration: config)
                command.commit()
                let output = readback(work, command: command)
                check(work.prepared && !work.encoded && output.completed && work.attachments.isEmpty,
                      "cold \(label) reserves successfully with no encoded attachments")
                check(output.output == small.bgra && budget.snapshot.residentBytes == initialBudget,
                      "cold \(label) preserves BGRA and admits no intermediate leases")
                confirm(draw(small, bloom: owner), small, "live color after cold \(label)")
            }
        }

        let smallControl = fresh(small)
        let sameTargetsControl = fresh(sameTargets)
        confirm(smallControl, small, "small control")
        confirm(sameTargetsControl, sameTargets, "same-target extent control")
        let expectedSmallCharge = small.levels.reduce(0) { count, level in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: level[0], height: level[1], mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            return count + device.heapTextureSizeAndAlign(descriptor: descriptor).size
        }

        let (largeReference, resize) = autoreleasepool {
            let originalBytes = budget.snapshot.residentBytes
            let owner = SceneBloomPostProcess(device: device)!
            let old = draw(large, bloom: owner)
            let largeCharge = budget.snapshot.residentBytes - originalBytes
            let held = budget.maximumBytes - budget.snapshot.residentBytes
            precondition(budget.reserve(held, kind: .gpu))
            defer { budget.release(held, kind: .gpu) }
            let changed = draw(small, bloom: owner)
            let resident = withExtendedLifetime(owner) { budget.snapshot.residentBytes - originalBytes - held }
            confirm(old, large, "completed large")
            confirm(changed, small, "completed resize under pressure")
            check(largeCharge > expectedSmallCharge && resident == expectedSmallCharge,
                  "completed resize released large targets to admit small pair")
            check(changed.output == smallControl.output, "tight small full BGRA equals roomy small")
            return (old, ["large": old.facts(large), "small": changed.facts(small),
                          "oldCharge": largeCharge, "newCharge": resident] as [String: Any])
        }

        let reused = autoreleasepool {
            let owner = SceneBloomPostProcess(device: device)!
            let event = device.makeSharedEvent()!
            let firstCommand = queue.makeCommandBuffer()!, nextCommand = queue.makeCommandBuffer()!
            firstCommand.encodeWaitForEvent(event, value: 1)
            let firstWork = encode(small, bloom: owner, command: firstCommand)
            firstCommand.commit()
            let firstCharge = budget.snapshot.residentBytes
            let nextWork = encode(sameTargets, bloom: owner, command: nextCommand)
            nextCommand.commit()
            let reusedCharge = budget.snapshot.residentBytes == firstCharge
            event.signaledValue = 1
            let first = readback(firstWork, command: firstCommand)
            let next = readback(nextWork, command: nextCommand)
            confirm(first, small, "first same-target extent")
            confirm(next, sameTargets, "same-target extent reuse")
            check(reusedCharge, "changing the physical source within the target bucket must not reserve a second pair")
            check(first.work.tokens.count == 4 && next.work.tokens.count == 4
                && first.work.tokens.dropLast() == next.work.tokens.dropLast(),
                "physical source extent changed but the intermediate identities must match")
            check(first.output == smallControl.output && next.output == sameTargetsControl.output,
                  "each reused target uses its current physical source sampling distance")
            return ["first": first.facts(small), "second": next.facts(sameTargets), "sameCharge": reusedCharge]
                as [String: Any]
        }

        let inFlight = autoreleasepool {
            let originalBytes = budget.snapshot.residentBytes
            let owner = SceneBloomPostProcess(device: device)!
            let event = device.makeSharedEvent()!
            let (old, blocked, held, residentWhileQueued, oldCharge, queued, deniedByBudget) = autoreleasepool {
                let oldCommand = queue.makeCommandBuffer()!
                let refusedCommand = queue.makeCommandBuffer()!
                oldCommand.encodeWaitForEvent(event, value: 1)
                let oldWork = encode(large, bloom: owner, command: oldCommand)
                oldCommand.commit()
                let oldCharge = budget.snapshot.residentBytes - originalBytes
                let held = budget.maximumBytes - budget.snapshot.residentBytes
                precondition(budget.reserve(held, kind: .gpu))
                let rejections = budget.snapshot.rejectionCount
                let refused = encode(small, bloom: owner, command: refusedCommand)
                refusedCommand.commit()
                let queued = oldCommand.status == .committed || oldCommand.status == .scheduled
                let residentWhileQueued = budget.snapshot.residentBytes - originalBytes - held
                let deniedByBudget = budget.snapshot.rejectionCount > rejections
                event.signaledValue = 1
                return (readback(oldWork, command: oldCommand), readback(refused, command: refusedCommand),
                        held, residentWhileQueued, oldCharge, queued, deniedByBudget)
            }
            defer { budget.release(held, kind: .gpu) }
            let retired = budget.snapshot.residentBytes - originalBytes - held
            let resumed = draw(small, bloom: owner)
            let resident = withExtendedLifetime(owner) { budget.snapshot.residentBytes - originalBytes - held }
            check(queued && oldCharge > expectedSmallCharge && residentWhileQueued == oldCharge,
                  "GPU submission retains the real old texture leases while blocked")
            check(deniedByBudget && !blocked.work.prepared && !blocked.work.encoded
                && blocked.completed && blocked.work.attachments.isEmpty && blocked.output == small.bgra,
                  "new pass cannot take in-flight capacity or alter its source")
            confirm(old, large, "previous in-flight submission")
            confirm(resumed, small, "recovered after in-flight resize")
            check(retired == 0 && resident == expectedSmallCharge, "after GPU completion the old lease returns")
            check(old.output == largeReference.output && resumed.output == smallControl.output,
                  "queued old and recovered new frames match real controls")
            return ["queued": queued, "deniedByBudget": deniedByBudget, "oldCharge": oldCharge,
                    "heldOldCharge": residentWhileQueued, "afterCompletion": retired, "newCharge": resident,
                    "old": old.facts(large), "blocked": blocked.facts(small), "resumed": resumed.facts(small)]
                as [String: Any]
        }

        let resizeFailures = failures
        failures.removeAll(keepingCapacity: true)
        let qualitySwitch = autoreleasepool {
            let original = budget.snapshot
            let held = budget.maximumBytes - original.residentBytes - expectedSmallCharge
            precondition(budget.reserve(held, kind: .gpu))
            defer { budget.release(held, kind: .gpu) }
            let owner = SceneBloomPostProcess(device: device)!
            let enabled = pausedBloom
            let disabled = enabled.suppressed
            let event = device.makeSharedEvent()!
            let finalDisabledCommand = queue.makeCommandBuffer()!
            let (first, skipped, resumed, retirement, finalWork) = autoreleasepool {
                let oldCommand = queue.makeCommandBuffer()!
                oldCommand.encodeWaitForEvent(event, value: 1)
                let old = encode(small, bloom: owner, command: oldCommand, configuration: enabled)
                oldCommand.commit()
                check(oldCommand.status == .committed || oldCommand.status == .scheduled,
                      "original enabled submission is blocked on the GPU event")
                check(budget.snapshot.residentBytes == budget.maximumBytes, "budget admits exactly the original pair")

                owner.setStandardTargetsRetiring(true)
                let staleRetirement = owner.pendingStandardTargetRetirement
                let disabledCommand = queue.makeCommandBuffer()!
                let skipped = encode(small, bloom: owner, command: disabledCommand, configuration: disabled)
                disabledCommand.commit()

                owner.setStandardTargetsRetiring(false)
                check(owner.pendingStandardTargetRetirement == nil, "reopening cancels disabled retirement")
                let resumedCommand = queue.makeCommandBuffer()!
                let resumed = encode(small, bloom: owner, command: resumedCommand, configuration: enabled)
                resumedCommand.commit()
                check(old.tokens.count == 4 && old.tokens.dropLast() == resumed.tokens.dropLast()
                    && budget.snapshot.rejectionCount == original.rejectionCount,
                    "first reopened submission reuses the old in-flight pair without a budget rejection")

                owner.setStandardTargetsRetiring(true)
                let latestRetirement = owner.pendingStandardTargetRetirement
                check(staleRetirement != nil && latestRetirement != nil && staleRetirement != latestRetirement,
                      "each disable has its own completion marker")
                finalDisabledCommand.encodeWaitForEvent(event, value: 2)
                let finalDisabled = encode(small, bloom: owner, command: finalDisabledCommand, configuration: disabled)
                finalDisabledCommand.commit()
                event.signaledValue = 1
                let oldOutput = readback(old, command: oldCommand)
                let skippedOutput = readback(skipped, command: disabledCommand)
                if skippedOutput.completed, let staleRetirement {
                    owner.completeStandardTargetRetirement(staleRetirement)
                }
                check(owner.pendingStandardTargetRetirement == latestRetirement,
                      "the old disabled completion leaves the newer retirement pending")
                return (oldOutput, skippedOutput, readback(resumed, command: resumedCommand),
                        latestRetirement, finalDisabled)
            }
            let beforeCompletion = budget.snapshot.residentBytes - original.residentBytes - held
            check(beforeCompletion == expectedSmallCharge, "the blocked disabled submission still holds the warm pair")
            event.signaledValue = 2
            let final = readback(finalWork, command: finalDisabledCommand)
            if final.completed, let retirement { owner.completeStandardTargetRetirement(retirement) }
            let afterCompletion = budget.snapshot.residentBytes - original.residentBytes - held
            check(owner.pendingStandardTargetRetirement == nil && afterCompletion == 0,
                  "the current disabled completion returns both intermediate leases")

            owner.setStandardTargetsRetiring(false)
            let restored = draw(small, bloom: owner, configuration: enabled)
            for off in [skipped, final] {
                check(off.work.prepared && !off.work.encoded && off.work.attachments.isEmpty
                    && off.completed && off.output == small.bgra,
                    "disabled GPU submission produces no Bloom pass and preserves original BGRA")
            }
            for (frame, label) in [(first, "warm enabled"), (resumed, "rapid reopened"), (restored, "reopened after release")] {
                confirm(frame, small, label)
                check(frame.output == first.output, "\(label) preserves the same frozen frame halo")
            }
            return ["failures": failures, "residentBeforeCompletion": beforeCompletion,
                    "residentAfterCompletion": afterCompletion,
                    "enabled": first.facts(small), "disabled": skipped.facts(small),
                    "rapidReopen": resumed.facts(small), "disabledAfterReopen": final.facts(small),
                    "reopenedAfterRelease": restored.facts(small)] as [String: Any]
        }

        return ["failures": resizeFailures, "completedResize": resize, "sameTargets": reused,
                "inFlight": inFlight, "qualitySwitch": qualitySwitch, "smallControl": smallControl.facts(small),
                "sameTargetsControl": sameTargetsControl.facts(sameTargets)]
    }
}
