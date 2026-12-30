import Foundation
import simd

struct ScenePuppetScriptPoseFrame {
    static let empty = ScenePuppetScriptPoseFrame(
        posesByLayerID: [:],
        attachmentFrames: .empty,
        worldFrames: [:]
    )

    let posesByLayerID: [Int: ScenePuppetPlaybackState.PoseConfiguration]
    let attachmentFrames: ScenePuppetAttachmentFrameSnapshot
    let worldFrames: [Int: simd_float4x4]
}

extension SceneDesktopWallpaperSession {
    func publishSceneScriptPuppetSource(
        _ surface: Surface?,
        pose: ScenePuppetScriptPoseFrame,
        context: SceneDesktopWallpaperLaunchContext,
        timing: SceneFrameTiming,
        dynamicValues: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        worldFrames: [Int: simd_float4x4]
    ) throws {
        let source = pose.posesByLayerID.isEmpty ? nil : surface
        let identity = source.map(ObjectIdentifier.init)
        if let prior = sceneScriptPuppetPoseSurface, prior != identity {
            try context.configurePreparedPuppetBones()
            sceneScriptPuppetPoseSurface = nil
        }
        guard let source else { return }
        let hadPose = sceneScriptPuppetPoseSurface != nil
        // A publication can fail after configuring an earlier owner.
        sceneScriptPuppetPoseSurface = identity
        if try source.publishSceneScriptPuppetPoseFrame(
            pose, context: context, timing: timing, dynamicValues: dynamicValues,
            descriptor: descriptor, layersByID: layersByID, worldFrames: worldFrames
        ) { return }
        if hadPose { try context.configurePreparedPuppetBones() }
        sceneScriptPuppetPoseSurface = nil
    }
}

extension SceneDesktopWallpaperSession.Surface {
    /// Prepares the current animated hierarchy once before SceneScript. The
    /// resulting typed frame is also the attachment authority for layer world
    /// matrices and cursor collision in this callback snapshot.
    func prepareSceneScriptPuppetPoseFrame(
        timing: SceneFrameTiming,
        puppetAnimationFrame: ScenePuppetAnimationPlaybackRuntime.FrameSnapshot,
        dynamicValues: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        staticWorldFrames: [Int: simd_float4x4],
        dynamicLayerIDs: Set<Int>
    ) -> ScenePuppetScriptPoseFrame? {
        guard !puppetPlaybackStates.isEmpty else { return nil }
        var posesByLayerID: [Int: ScenePuppetPlaybackState.PoseConfiguration] = [:]
        var framesByParentLayerID: [Int: [String: simd_float4x4]] = [:]
        posesByLayerID.reserveCapacity(puppetPlaybackStates.count)
        framesByParentLayerID.reserveCapacity(puppetPlaybackStates.count)
        let frame = metalView.makeFrameContext(timing: timing, dynamicValues: dynamicValues,
            parallax: .zero, audioSpectrum: .silent)
        let camera = metalView.renderer.makeCameraFrame(frameContext: frame,
            descriptor: descriptor, layersByID: layersByID, worldFrames: staticWorldFrames,
            adjustment: metalView.cameraAdjustment)
        let prepareAttachments: (SceneRenderDescriptor.Layer, [Int: simd_float4x4]) -> [String: simd_float4x4]? = { layer, worlds in
            let layerID = layer.id
            guard let playback = self.puppetPlaybackStates[layerID],
                  let samples = puppetAnimationFrame[layerID] else { return nil }
            let model = layer.staticModelPath != nil
                ? self.metalView.renderer.staticModelWorld(for: layerID, worldFrames: worlds)
                : self.metalView.renderer.authoredGeometryModelMatrix(for: layer,
                    worldFrame: worlds[layerID] ?? matrix_identity_float4x4,
                    authoredSize: SIMD2<Float>(layer.renderSizeWH ?? [], fill: 0),
                    usesPerspective: camera.resolvesPerspective(for: layer), dynamicValues: dynamicValues)
            let meshToWorld = SceneLayerCursorGeometry.authoredWorldTransform(
                model, sceneOrthoHeight: descriptor.camera.orthoHeight)
            playback.advanceBonePhysics(
                animationFrame: samples, deltaTime: timing.simulationFrameTime,
                frameIndex: timing.frameIndex, meshToWorld: meshToWorld
            )
            guard let pose = playback.poseConfiguration(
                animationFrame: samples, meshToWorld: meshToWorld, frameIndex: timing.frameIndex
            ) else { return nil }
            posesByLayerID[layerID] = pose
            if !pose.attachmentFrames.isEmpty {
                framesByParentLayerID[layerID] = pose.attachmentFrames
            }
            return pose.attachmentFrames
        }
        let worldFrames: [Int: simd_float4x4]
        if puppetPlaybackStates.values.contains(where: { $0.hasTranslationPhysics || $0.hasAttachments }) {
            worldFrames = SceneLayerDynamicWorldFrameResolver.resolve(
                descriptor: descriptor, byID: layersByID,
                snapshot: dynamicValues, staticFrames: staticWorldFrames, dynamicLayerIDs: dynamicLayerIDs,
                prepareLayerAttachments: prepareAttachments)
        } else {
            // Ordinary static rigs retain the cached hierarchy path.
            worldFrames = metalView.sceneScriptCursorWorldFrames(dynamicValues: dynamicValues,
                descriptor: descriptor, layersByID: layersByID,
                staticWorldFrames: staticWorldFrames, dynamicLayerIDs: dynamicLayerIDs,
                puppetAttachmentFrames: .empty)
            for layerID in puppetPlaybackStates.keys {
                if let layer = layersByID[layerID] {
                    _ = prepareAttachments(layer, worldFrames)
                }
            }
        }
        return ScenePuppetScriptPoseFrame(
            posesByLayerID: posesByLayerID,
            attachmentFrames: .init(
                framesByParentLayerID: framesByParentLayerID
            ),
            worldFrames: worldFrames
        )
    }

    /// Publishes the selected Surface's prepared pose to the shared Script VM.
    func publishSceneScriptPuppetPoseFrame(
        _ poseFrame: ScenePuppetScriptPoseFrame,
        context: SceneDesktopWallpaperLaunchContext,
        timing: SceneFrameTiming,
        dynamicValues: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        worldFrames: [Int: simd_float4x4]
    ) throws -> Bool {
        var published = false
#if DEBUG
        let frame = metalView.makeFrameContext(timing: timing, dynamicValues: dynamicValues,
            parallax: .zero, audioSpectrum: .silent)
        let camera = metalView.renderer.makeCameraFrame(frameContext: frame,
            descriptor: descriptor, layersByID: layersByID, worldFrames: worldFrames,
            adjustment: metalView.cameraAdjustment)
#endif
        for (layerID, pose) in poseFrame.posesByLayerID {
            guard let layer = layersByID[layerID] else { continue }
            let meshToWorld = pose.meshToWorld
            if let domain = context.propertyVectorScriptProgram.domain,
               let rig = mwx_scene_quickjs_rig(domain.handle, Int64(layerID), 0, nil) {
                pose.localMatrices.withUnsafeBytes {
                    mwx_scene_quickjs_rig_pose(rig, UInt32(pose.localMatrices.count), $0.bindMemory(to: Float.self).baseAddress)
                }
                for (name, frame) in pose.attachmentFrames {
                    let flip = simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1))
                    withUnsafeBytes(of: meshToWorld * flip * frame * flip) {
                        mwx_scene_quickjs_rig_attachment(rig, name, $0.bindMemory(to: Float.self).baseAddress)
                    }
                }
                published = true
            }
            let configured = try context.configurePuppetBones(
                layerID: layerID,
                // Names were installed at launch; frame refresh never reallocates them.
                names: [], parents: pose.parentIndices, queryWorldAnchor: pose.queryAnchor?.index
            ) {
                let locals = pose.scriptLocals()
                return (locals.query, locals.render,
                    SceneScriptLayerWorldTransformProjection.columnMajorValues(meshToWorld))
            }
            published = published || configured
#if DEBUG
            if configured, SceneDesktopWallpaperHost.usesDebugEvidenceWindow,
               recordedPuppetPoseLayerIDs.insert(layerID).inserted,
               let first = pose.boneWorldMatrices.first {
                let root = meshToWorld * SIMD4(first.columns.3.x, first.columns.3.y, first.columns.3.z, 1)
                NSLog("MWX DEBUG SCENE: phase=puppet-owner-pose layer=%d bones=%d rootWorld=%.6f,%.6f,%.6f frame=%llu",
                    layerID, pose.parentIndices.count, root.x, root.y, root.z, timing.frameIndex)
                if ScenePuppetBoneEvidence.isEnabled(for: layerID) {
                    // Qualification only: project the already-published pose,
                    // without exposing names or evaluating another hierarchy.
                    let model = SceneLayerCursorGeometry.authoredWorldTransform(meshToWorld,
                        sceneOrthoHeight: metalView.renderer.renderDescriptor.camera.orthoHeight)
                    let projection = camera.viewProjection(for: layer) * model
                    for (index, matrix) in pose.boneWorldMatrices.enumerated() {
                        let origin = SIMD4(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z, 1)
                        let world = meshToWorld * origin
                        let clip = projection * origin
                        guard [world.x, world.y, world.z, clip.x, clip.y, clip.z, clip.w]
                            .allSatisfy(\.isFinite), abs(clip.w) > 1e-8 else {
                            NSLog("MWX DEBUG SCENE: phase=puppet-bone-origin layer=%d bone=%d frame=%llu finite=false inViewport=false projectionDomain=layer-render",
                                layerID, index, timing.frameIndex)
                            continue
                        }
                        let ndc = SIMD3(clip.x, clip.y, clip.z) / clip.w
                        guard ndc.x.isFinite, ndc.y.isFinite, ndc.z.isFinite else {
                            NSLog("MWX DEBUG SCENE: phase=puppet-bone-origin layer=%d bone=%d frame=%llu finite=false inViewport=false projectionDomain=layer-render",
                                layerID, index, timing.frameIndex)
                            continue
                        }
                        let inViewport = clip.w > 0
                            && (-1...1).contains(ndc.x) && (-1...1).contains(ndc.y)
                            && (0...1).contains(ndc.z)
                        NSLog("MWX DEBUG SCENE: phase=puppet-bone-origin layer=%d bone=%d frame=%llu world=%.6f,%.6f,%.6f ndc=%.6f,%.6f,%.6f finite=true inViewport=%@ projectionDomain=layer-render",
                            layerID, index, timing.frameIndex,
                            world.x, world.y, world.z, ndc.x, ndc.y, ndc.z,
                            inViewport ? "true" : "false")
                    }
                }
            }
#endif
        }
        return published
    }
}
