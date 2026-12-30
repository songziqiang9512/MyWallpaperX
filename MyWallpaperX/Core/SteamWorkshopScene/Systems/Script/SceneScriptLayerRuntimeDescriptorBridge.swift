import Foundation
import simd

nonisolated struct SceneScriptCameraCommand: Equatable, Sendable {
    nonisolated struct Fields: OptionSet, Equatable, Sendable {
        let rawValue: UInt32
        static let eye = Fields(rawValue: 1)
        static let center = Fields(rawValue: 2)
        static let up = Fields(rawValue: 4)
        static let zoom = Fields(rawValue: 8)
    }
    let fields: Fields
    let eye: SIMD3<Double>
    let center: SIMD3<Double>
    let up: SIMD3<Double>
    let zoom: Double
    let callbackEpoch: UInt64
    let ordinal: UInt32
}

nonisolated enum SceneScriptCameraCommandBridge {
    static func commands(owner: OpaquePointer) -> Result<[SceneScriptCameraCommand], SceneScriptScalarRuntimeFailure> {
        let count = mwx_scene_quickjs_owner_camera_command_count(owner)
        guard count <= 64 else { return .failure(.mutationOverflow("camera command budget exceeded")) }
        var commands: [SceneScriptCameraCommand] = []
        commands.reserveCapacity(count)
        for index in 0..<count {
            var raw = MWXSceneQuickJSCameraCommand()
            var diagnostic = [CChar](repeating: 0, count: 512)
            let result = mwx_scene_quickjs_owner_camera_command_at(owner, index, &raw, &diagnostic, diagnostic.count)
            let fields = SceneScriptCameraCommand.Fields(rawValue: raw.mask)
            let eye = SIMD3(raw.eye.0, raw.eye.1, raw.eye.2)
            let center = SIMD3(raw.center.0, raw.center.1, raw.center.2)
            let up = SIMD3(raw.up.0, raw.up.1, raw.up.2)
            func representable(_ value: SIMD3<Double>) -> Bool {
                Float(value.x).isFinite && Float(value.y).isFinite && Float(value.z).isFinite
            }
            let zoom = Float(raw.zoom)
            guard result == MWX_SCENE_QUICKJS_OK, raw.mask != 0, raw.mask & ~15 == 0,
                  !fields.contains(.eye) || representable(eye),
                  !fields.contains(.center) || representable(center),
                  !fields.contains(.up) || representable(up),
                  !fields.contains(.zoom) || (zoom.isFinite && zoom > 0) else {
                return .failure(.invalidArgument("camera command is outside the renderable numeric domain"))
            }
            commands.append(.init(fields: fields, eye: eye, center: center, up: up,
                zoom: raw.zoom, callbackEpoch: raw.callback_epoch, ordinal: raw.ordinal))
        }
        return .success(commands)
    }
}

nonisolated private struct SceneScriptSnapshotVector {
    let x, y, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    // The synchronous native setters copy three doubles before returning.
    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<Double>) -> R) -> R {
        withUnsafeTemporaryAllocation(of: Double.self, capacity: 3) { lane in
            lane.initializeElement(at: 0, to: x)
            lane.initializeElement(at: 1, to: y)
            lane.initializeElement(at: 2, to: z)
            return body(UnsafeBufferPointer(lane))
        }
    }
}

nonisolated extension SceneScriptQuickJSDomain {
    private func publishVideoObservations(
        _ videoSnapshots: SceneScriptVideoFrameSnapshot, diagnostic: inout [CChar]
    ) throws {
        let observations = videoSnapshots.sources.map { value -> MWXSceneQuickJSVideoObservation in
            guard let value else { return .init() }
            var observation = MWXSceneQuickJSVideoObservation(duration: value.duration, rate: value.rate,
                current_time: value.currentTime, ended_generation: value.endedGeneration,
                loop: value.loop ? 1 : 0, is_playing: value.isPlaying ? 1 : 0,
                available: 1, source_incarnation: (0, 0))
            var incarnation = value.sourceIncarnation.uuid
            withUnsafeBytes(of: &incarnation) { bytes in
                withUnsafeMutableBytes(of: &observation.source_incarnation) { $0.copyBytes(from: bytes) }
            }
            return observation
        }
        let videoResult = observations.withUnsafeBufferPointer {
            mwx_scene_quickjs_domain_stage_video_observations(handle, $0.baseAddress,
                UInt32($0.count), 1, &diagnostic, diagnostic.count)
        }
        guard videoResult == MWX_SCENE_QUICKJS_OK else {
            throw layerSnapshotFailure(videoResult, diagnostic: diagnostic)
        }
    }

    private func publishVideoBinding(
        layerIndex: Int, sourceIndex: Int, diagnostic: inout [CChar]
    ) throws {
        let result = mwx_scene_quickjs_domain_update_layer_video_source(
            handle, UInt32(layerIndex), UInt32(sourceIndex), &diagnostic, diagnostic.count)
        guard result == MWX_SCENE_QUICKJS_OK else {
            throw layerSnapshotFailure(result, diagnostic: diagnostic)
        }
    }

    private func stageEffectVisibility(
        _ layer: SceneRenderDescriptor.Layer, index: Int, snapshot: SceneDynamicSnapshot
    ) -> MWXSceneQuickJSResult {
        // The native setter immediately copies these validated visibility bytes.
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: layer.effects.count) { values in
            for (effectIndex, effect) in layer.effects.enumerated() {
                let resolved = snapshot[.effectVisibility(layerID: layer.id, effectIndex: effectIndex)]?.value
                let visible: Bool
                if case let .bool(value)? = resolved { visible = value }
                else { visible = effect.visible ?? true }
                values.initializeElement(at: effectIndex, to: visible ? 1 : 0)
            }
            return mwx_scene_quickjs_domain_update_layer_effects(
                handle, UInt32(index), UInt32(values.count), values.baseAddress)
        }
    }

    func configureLayerRuntimeFields(_ descriptor: SceneRenderDescriptor) throws {
        try publishLayerSnapshot(
            .empty(frameIndex: 0),
            descriptor: descriptor
        )
    }

    func publishLayerRuntimeFields(
        _ snapshot: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        videoSnapshots: SceneScriptVideoFrameSnapshot = .empty,
        soundPlaybackSnapshots: [Int: Bool] = [:],
        particlePlaybackObservations: [Int: SceneParticlePlaybackObservation] = [:],
        particleInstanceLayerIDs: Set<Int> = [],
        textureAnimationSnapshots: [
            Int: SceneTextureAnimationSnapshot
        ] = [:],
        destroyedAuthoredLayerIDs: Set<Int> = [],
        runtimeFieldLayerIDs: Set<Int>? = nil,
        diagnostic: inout [CChar]
    ) throws {
        try publishVideoObservations(videoSnapshots, diagnostic: &diagnostic)
        for (index, layer) in descriptor.layers.enumerated() {
            if let sourceIndex = videoSnapshots.layerBindings[layer.id] {
                try publishVideoBinding(layerIndex: index, sourceIndex: sourceIndex, diagnostic: &diagnostic)
            }
            if let runtimeFieldLayerIDs,
               !runtimeFieldLayerIDs.contains(layer.id),
               !destroyedAuthoredLayerIDs.contains(layer.id),
               textureAnimationSnapshots[layer.id] == nil,
               layer.contentKind != "particle", layer.contentKind != "sound" {
                let result = mwx_scene_quickjs_domain_reuse_layer_runtime_fields(
                    handle,
                    UInt32(index),
                    &diagnostic,
                    diagnostic.count
                )
                guard result == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(result, diagnostic: diagnostic)
                }
                continue
            }
            let alignmentTarget = SceneDynamicTarget.layer(layerID: layer.id, field: .imageAlignment)
            if let resolved = snapshot[alignmentTarget], resolved.source == .sceneScript,
               case let .string(alignment) = resolved.value {
                let result = mwx_scene_quickjs_domain_stage_layer_image_alignment(
                    handle, UInt32(index), SceneScriptLayerMutation.imageAlignmentCode(for: alignment)
                )
                guard result == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(result, diagnostic: diagnostic)
                }
            }
            if !layer.effects.isEmpty {
                let result = stageEffectVisibility(layer, index: index, snapshot: snapshot)
                guard result == MWX_SCENE_QUICKJS_OK else { throw layerSnapshotFailure(result, diagnostic: diagnostic) }
            }

            try stageLayerRuntimeFields(
                layer, index: index, snapshot: snapshot,
                destroyed: destroyedAuthoredLayerIDs.contains(layer.id), diagnostic: &diagnostic
            )
            // Native staging already reset both particle lanes. Ordinary layers
            // have no effective particle instance or playback consumer.
            if layer.contentKind == "particle" || particlePlaybackObservations[layer.id] != nil
                || particleInstanceLayerIDs.contains(layer.id) {
                let particle = particlePlaybackObservations[layer.id]
                let particleState = MWXSceneQuickJSParticlePlaybackState(
                    available: particle == nil ? 0 : 1, live: particle?.liveAny == true ? 1 : 0,
                    emission_pending: particle?.emissionPending == true ? 1 : 0,
                    rearm_has_work: particle?.rearmHasWork == true ? 1 : 0,
                    intent: UInt32(particle?.intent.rawValue ?? 0), revision: particle?.revision ?? 0
                )
                let particleResult = mwx_scene_quickjs_domain_update_layer_particle_playback(
                    handle, UInt32(index), particleState, &diagnostic, diagnostic.count
                )
                guard particleResult == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(particleResult, diagnostic: diagnostic)
                }
                func instanceScalar(_ field: SceneDynamicParticleField, authored: SceneParticleBoundValue?) -> Double {
                    if case let .scalar(value)? = snapshot[.particle(layerID: layer.id, field: field)]?.value {
                        return value
                    }
                    return authored?.value?.scalarValue ?? 1
                }
                let authored = layer.particleInstanceOverride
                func vector(_ field: SceneDynamicParticleField, _ bound: SceneParticleBoundValue?,
                            fallback: Double) -> SIMD3<Double> {
                    if case let .vector3(x, y, z)? = snapshot[.particle(layerID: layer.id, field: field)]?.value {
                        return .init(x, y, z)
                    }
                    if case let .vector(v)? = bound?.value, v.count == 3 { return .init(v[0], v[1], v[2]) }
                    return .init(repeating: fallback)
                }
                let rgb = vector(.normalizedColor, authored?.normalizedColor, fallback: 1)
                var values = MWXSceneQuickJSParticleValues()
                values.alpha = instanceScalar(.alpha, authored: authored?.alpha)
                values.rate = instanceScalar(.rate, authored: authored?.rate)
                values.count = instanceScalar(.count, authored: authored?.count)
                values.size = instanceScalar(.size, authored: authored?.size)
                values.speed = instanceScalar(.speed, authored: authored?.speed)
                values.lifetime = instanceScalar(.lifetime, authored: authored?.lifetime)
                values.brightness = instanceScalar(.brightness, authored: authored?.brightness)
                values.colorn = (rgb.x, rgb.y, rgb.z)
                for index in 0..<8 {
                    values[point: index] = vector(.controlPoint(index), authored?.controlPoints[index], fallback: 0)
                }
                let instanceResult = mwx_scene_quickjs_domain_update_layer_particle_instance(
                    handle, UInt32(index), particleInstanceLayerIDs.contains(layer.id) ? 1 : 0,
                    values, &diagnostic, diagnostic.count
                )
                guard instanceResult == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(instanceResult, diagnostic: diagnostic)
                }
            }
            if layer.contentKind == "sound" {
                let volume: Double?
                if case let .scalar(value)? = snapshot[.layer(layerID: layer.id, field: .volume)]?.value {
                    volume = value
                } else { volume = nil }
                let soundResult = mwx_scene_quickjs_domain_update_layer_sound_fields(
                    handle, UInt32(index), soundPlaybackSnapshots[layer.id] == nil ? 0 : 1,
                    soundPlaybackSnapshots[layer.id] == true ? 1 : 0, volume == nil ? 0 : 1,
                    volume ?? 0, &diagnostic, diagnostic.count
                )
                guard soundResult == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(soundResult, diagnostic: diagnostic)
                }
            }
            if let animation = textureAnimationSnapshots[layer.id] {
                let animationResult =
                    mwx_scene_quickjs_domain_update_layer_texture_animation_fields(
                        handle,
                        UInt32(index),
                        1,
                        UInt32(animation.frameCount),
                        animation.duration,
                        animation.rate,
                        animation.currentFrame,
                        animation.isPlaying ? 1 : 0,
                        animation.sharedRate,
                        animation.sharedCurrentFrame,
                        animation.sharedIsPlaying ? 1 : 0,
                        &diagnostic,
                        diagnostic.count
                    )
                guard animationResult == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(
                        animationResult,
                        diagnostic: diagnostic
                    )
                }
            }
        }
    }

    func publishLayerWorldTransforms(
        _ worldFrames: [Int: simd_float4x4],
        descriptor: SceneRenderDescriptor,
        diagnostic: inout [CChar]
    ) throws {
        for (index, layer) in descriptor.layers.enumerated() {
            guard let worldFrame = worldFrames[layer.id] else {
                throw SceneScriptScalarRuntimeFailure.invalidArgument(
                    "SceneScript layer world transform is missing"
                )
            }
            let result = try SceneScriptLayerWorldTransformProjection.withColumnMajorValues(worldFrame) { values in
                guard values.allSatisfy(\.isFinite) else {
#if DEBUG
                    NSLog(
                        "MWX DEBUG SCENE: phase=non-finite-world-transform layer=%d name=%@ values=%@",
                        layer.id, layer.name ?? "",
                        values.map { String(format: "%.6g", $0) }.joined(separator: ",")
                    )
#endif
                    throw SceneScriptScalarRuntimeFailure.invalidArgument(
                        "SceneScript layer world transform is non-finite"
                    )
                }
                return mwx_scene_quickjs_domain_update_layer_world_transform(
                    handle,
                    UInt32(index),
                    values.baseAddress,
                    &diagnostic,
                    diagnostic.count
                )
            }
            guard result == MWX_SCENE_QUICKJS_OK else {
                throw layerSnapshotFailure(result, diagnostic: diagnostic)
            }
        }
    }

    /// Keep field materialization separate from the unchanged-row reuse loop.
    @inline(never)
    private func stageLayerRuntimeFields(
        _ layer: SceneRenderDescriptor.Layer, index: Int, snapshot: SceneDynamicSnapshot,
        destroyed: Bool, diagnostic: inout [CChar]
    ) throws {
        let scale = layerVector3(
            layerID: layer.id, field: .scale,
            authored: layer.scaleXYZ, fallback: [1, 1, 1],
            snapshot: snapshot
        )
        let angles = layerVector3(
            layerID: layer.id, field: .angles,
            authored: layer.anglesXYZ, fallback: [0, 0, 0],
            snapshot: snapshot
        )
        let text: String
        if let resolved = snapshot[
            .text(layerID: layer.id, field: .content)
        ], case let .string(value) = resolved.value {
            text = value
        } else {
            text = layer.text ?? ""
        }
        let font: String
        if let resolved = snapshot[
            .text(layerID: layer.id, field: .font)
        ], case let .string(value) = resolved.value {
            font = value
        } else {
            font = layer.textStyle?.fontPath ?? ""
        }
        let colorTarget: SceneDynamicTarget = layer.contentKind == "text"
            ? .text(layerID: layer.id, field: .color)
            : .layer(layerID: layer.id, field: .color)
        let color = vector3(
            target: colorTarget,
            authored: layer.textStyle?.colorRGB ?? layer.colorRGB,
            fallback: [1, 1, 1], snapshot: snapshot
        )
        let pointSize: Double
        if case let .scalar(value)? = snapshot[.text(layerID: layer.id, field: .pointSize)]?.value,
           value.isFinite {
            pointSize = value
        } else {
            pointSize = Double(layer.textStyle?.pointSize ?? 32)
        }
        let result = text.withCString { textPointer in
            font.withCString { fontPointer in
                scale.withUnsafeBufferPointer { scalePointer in
                    angles.withUnsafeBufferPointer { anglesPointer in
                        color.withUnsafeBufferPointer { colorPointer in
                            mwx_scene_quickjs_domain_update_layer_runtime_fields(
                                handle, UInt32(index), scalePointer.baseAddress,
                                anglesPointer.baseAddress,
                                destroyed ? 1 : 0,
                                layerBool(
                                    layerID: layer.id, field: .visibility,
                                    authored: layer.visible ?? true,
                                    snapshot: snapshot
                                ) ? 1 : 0,
                                layerBool(
                                    layerID: layer.id, field: .solid,
                                    authored: layer.solid ?? true,
                                    snapshot: snapshot
                                ) ? 1 : 0,
                                {
                                    if let resolved = snapshot[.layer(layerID: layer.id, field: .perspective)],
                                       resolved.source != .authored, case let .bool(value) = resolved.value {
                                        return value ? 1 : 0
                                    }
                                    return layer.usesPerspective.map { $0 ? UInt32(1) : UInt32(0) } ?? 2
                                }(),
                                {
                                    if let resolved = snapshot[.layer(layerID: layer.id, field: .alpha)],
                                       case let .scalar(value) = resolved.value, value.isFinite {
                                        return value
                                    }
                                    return layer.alpha ?? 1
                                }(),
                                textPointer, text.utf8.count,
                                fontPointer, font.utf8.count,
                                pointSize,
                                colorPointer.baseAddress,
                                &diagnostic, diagnostic.count
                            )
                        }
                    }
                }
            }
        }
        guard result == MWX_SCENE_QUICKJS_OK else {
            throw layerSnapshotFailure(result, diagnostic: diagnostic)
        }
    }

    private func layerVector3(
        layerID: Int,
        field: SceneDynamicLayerField,
        authored: [Float]?,
        fallback: SIMD3<Double>,
        snapshot: SceneDynamicSnapshot
    ) -> SceneScriptSnapshotVector {
        let value = vector3(
            target: .layer(layerID: layerID, field: field),
            authored: authored,
            fallback: fallback,
            snapshot: snapshot
        )
        guard field == .angles else { return value }
        return .init(
            SceneScriptAngleUnits.degrees(fromRadians: value.x),
            SceneScriptAngleUnits.degrees(fromRadians: value.y),
            SceneScriptAngleUnits.degrees(fromRadians: value.z)
        )
    }

    private func vector3(
        target: SceneDynamicTarget,
        authored: [Float]?,
        fallback: SIMD3<Double>,
        snapshot: SceneDynamicSnapshot
    ) -> SceneScriptSnapshotVector {
        if let resolved = snapshot[target],
           case let .vector3(x, y, z) = resolved.value,
           x.isFinite, y.isFinite, z.isFinite {
            return .init(x, y, z)
        }
        guard let authored else { return .init(fallback.x, fallback.y, fallback.z) }
        return .init(
            authored.isEmpty ? fallback.x : Double(authored[0]),
            authored.count > 1 ? Double(authored[1]) : fallback.y,
            authored.count > 2 ? Double(authored[2]) : fallback.z
        )
    }

    private func layerBool(
        layerID: Int,
        field: SceneDynamicLayerField,
        authored: Bool,
        snapshot: SceneDynamicSnapshot
    ) -> Bool {
        guard let resolved = snapshot[.layer(layerID: layerID, field: field)],
              case let .bool(value) = resolved.value,
              field != .perspective || resolved.source != .authored else { return authored }
        return value
    }
    func publishLayerSnapshot(
        _ snapshot: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        videoSnapshots: SceneScriptVideoFrameSnapshot = .empty,
        soundPlaybackSnapshots: [Int: Bool] = [:],
        textureAnimationSnapshots: [
            Int: SceneTextureAnimationSnapshot
        ] = [:],
        particlePlaybackObservations: [Int: SceneParticlePlaybackObservation] = [:],
        particleInstanceLayerIDs: Set<Int> = [],
        puppetAttachmentFrames: ScenePuppetAttachmentFrameSnapshot = .empty,
        destroyedAuthoredLayerIDs: Set<Int> = [], catalogToken: String? = nil,
        runtimeFieldLayerIDs: Set<Int>? = nil,
        preparedTextValues: [Int: String] = [:],
        awaitingHostFrameOutcome: Bool = false
    ) throws {
        if let catalogToken {
            guard let configured = layerCatalogSignature else {
                throw SceneScriptScalarRuntimeFailure.invalidArgument(
                    "SceneScript layer catalog not configured"
                )
            }
            guard configured == catalogToken else {
                throw SceneScriptScalarRuntimeFailure.invalidArgument(
                    "SceneScript layer catalog identity changed"
                )
            }
        } else {
            try configureLayerCatalog(descriptor)
        }
        var dynamicTransformIDs = snapshot.dynamicTransformLayerIDsForFrame
        if let projection = layerWorldTransformProjection {
            dynamicTransformIDs = dynamicTransformIDs.filter { projection.layersByID[$0] != nil }
        }
        if let id = descriptor.camera.default2DOriginInputLayerID,
           let origin = snapshot[.camera(.origin)], origin.source != .authored {
            dynamicTransformIDs.insert(id)
        }
        try withLayerSnapshotPublication(snapshot,
            dynamicTransformIDs: dynamicTransformIDs,
            awaitingHostFrameOutcome: awaitingHostFrameOutcome) { diagnostic in
            let orthographic = descriptor.camera.orthoWidth != nil || descriptor.camera.orthoHeight != nil
            let eye = vector3(target: .camera(.eye),
                authored: orthographic ? nil : descriptor.camera.eye, fallback: [0, 0, 0], snapshot: snapshot)
            let center = vector3(target: .camera(.center),
                authored: orthographic ? nil : descriptor.camera.center, fallback: [0, 0, -1], snapshot: snapshot)
            let up = vector3(target: .camera(.up),
                authored: orthographic ? nil : descriptor.camera.up, fallback: [0, 1, 0], snapshot: snapshot)
            let zoom: Double
            if case let .scalar(value)? = snapshot[.camera(.zoom)]?.value { zoom = value }
            else { zoom = 1 }
            let cameraResult = eye.withUnsafeBufferPointer { eye in
                center.withUnsafeBufferPointer { center in
                    up.withUnsafeBufferPointer { up in
                        mwx_scene_quickjs_domain_update_camera_transforms(handle, eye.baseAddress,
                            center.baseAddress, up.baseAddress, zoom, &diagnostic, diagnostic.count)
                    }
                }
            }
            guard cameraResult == MWX_SCENE_QUICKJS_OK else {
                throw layerSnapshotFailure(cameraResult, diagnostic: diagnostic)
            }
            try publishLayerRuntimeFields(
                snapshot,
                descriptor: descriptor,
                videoSnapshots: videoSnapshots,
                soundPlaybackSnapshots: soundPlaybackSnapshots,
                particlePlaybackObservations: particlePlaybackObservations,
                particleInstanceLayerIDs: particleInstanceLayerIDs,
                textureAnimationSnapshots: textureAnimationSnapshots, destroyedAuthoredLayerIDs: destroyedAuthoredLayerIDs,
                runtimeFieldLayerIDs: runtimeFieldLayerIDs,
                diagnostic: &diagnostic
            )
            for (layerID, text) in preparedTextValues {
                let result = text.withCString {
                    mwx_scene_quickjs_domain_update_text_clone_value(
                        handle, Int64(layerID), $0, text.utf8.count, &diagnostic, diagnostic.count
                    )
                }
                guard result == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(result, diagnostic: diagnostic)
                }
            }
            try publishLayerWorldTransformsIfNeeded(
                snapshot: snapshot,
                descriptor: descriptor,
                puppetAttachmentFrames: puppetAttachmentFrames,
                dynamicTransformIDs: dynamicTransformIDs,
                diagnostic: &diagnostic
            )
            for (index, layer) in descriptor.layers.enumerated() {
                let target: SceneDynamicTarget = layer.id == descriptor.camera.default2DOriginInputLayerID
                    ? .camera(.origin) : .layer(layerID: layer.id, field: .origin)
                guard let resolved = snapshot[target],
                      case let .vector3(x, y, z) = resolved.value,
                      x.isFinite, y.isFinite, z.isFinite else { continue }
                let origin = SceneScriptSnapshotVector(x, y, z)
                let result = origin.withUnsafeBufferPointer { pointer in
                    mwx_scene_quickjs_domain_set_layer_origin(
                        handle,
                        UInt32(index),
                        pointer.baseAddress,
                        &diagnostic,
                        diagnostic.count
                    )
                }
                guard result == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(result, diagnostic: diagnostic)
                }
            }
        }
    }

    /// Refresh media observations without advancing transforms, pose, particle
    /// or text fields during a paused property event.
    func publishSoundPlaybackSnapshot(
        _ snapshot: SceneDynamicSnapshot, descriptor: SceneRenderDescriptor,
        soundPlaybackSnapshots: [Int: Bool], videoSnapshots: SceneScriptVideoFrameSnapshot = .empty,
        catalogToken: String
    ) throws {
        guard layerCatalogSignature == catalogToken else {
            throw SceneScriptScalarRuntimeFailure.invalidArgument("SceneScript layer catalog identity changed")
        }
        try withLayerSnapshotPublication(snapshot,
            dynamicTransformIDs: committedDynamicWorldTransformLayerIDs,
            awaitingHostFrameOutcome: true) { diagnostic in
            try publishVideoObservations(videoSnapshots, diagnostic: &diagnostic)
            for (index, layer) in descriptor.layers.enumerated() {
                if let sourceIndex = videoSnapshots.layerBindings[layer.id] {
                    try publishVideoBinding(layerIndex: index, sourceIndex: sourceIndex, diagnostic: &diagnostic)
                }
                let reused = mwx_scene_quickjs_domain_reuse_layer_runtime_fields(
                    handle, UInt32(index), &diagnostic, diagnostic.count)
                guard reused == MWX_SCENE_QUICKJS_OK else {
                    throw layerSnapshotFailure(reused, diagnostic: diagnostic)
                }
                if layer.contentKind == "sound" {
                    let volume: Double?
                    if case let .scalar(value)? = snapshot[.layer(layerID: layer.id, field: .volume)]?.value {
                        volume = value
                    } else { volume = nil }
                    let result = mwx_scene_quickjs_domain_update_layer_sound_fields(
                        handle, UInt32(index), soundPlaybackSnapshots[layer.id] == nil ? 0 : 1,
                        soundPlaybackSnapshots[layer.id] == true ? 1 : 0, volume == nil ? 0 : 1,
                        volume ?? 0, &diagnostic, diagnostic.count)
                    guard result == MWX_SCENE_QUICKJS_OK else {
                        throw layerSnapshotFailure(result, diagnostic: diagnostic)
                    }
                }
            }
        }
    }

    private func withLayerSnapshotPublication(
        _ snapshot: SceneDynamicSnapshot, dynamicTransformIDs: Set<Int>,
        awaitingHostFrameOutcome: Bool,
        update: (inout [CChar]) throws -> Void
    ) throws {
        guard layerSnapshotGeneration < UInt64.max else {
            throw SceneScriptScalarRuntimeFailure.staleOwner
        }
        let pendingGeneration = layerSnapshotGeneration + 1
        var diagnostic = [CChar](repeating: 0, count: 512)
        let beginResult = mwx_scene_quickjs_domain_begin_layer_snapshot(
            handle,
            pendingGeneration,
            layerWorldTransformProjection?.defaultsToPerspective(
                for: snapshot
            ) == true ? 1 : 0,
            &diagnostic,
            diagnostic.count
        )
        guard beginResult == MWX_SCENE_QUICKJS_OK else {
            throw layerSnapshotFailure(beginResult, diagnostic: diagnostic)
        }
        var committed = false
        defer {
            if !committed {
                mwx_scene_quickjs_domain_abort_layer_snapshot(handle)
            }
        }
        try update(&diagnostic)
        let commitResult = mwx_scene_quickjs_domain_commit_layer_snapshot(
            handle,
            &diagnostic,
            diagnostic.count
        )
        guard commitResult == MWX_SCENE_QUICKJS_OK else {
            throw layerSnapshotFailure(commitResult, diagnostic: diagnostic)
        }
        rollbackDynamicWorldTransformLayerIDs =
            committedDynamicWorldTransformLayerIDs
        committedDynamicWorldTransformLayerIDs = dynamicTransformIDs
        layerSnapshotGeneration = pendingGeneration
        committed = true
        if !awaitingHostFrameOutcome {
            finalizeCommittedLayerSnapshot()
        }
    }


}
