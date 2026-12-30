import Foundation
import simd

nonisolated final class ScenePuppetPlaybackState {
    nonisolated private struct FrameSignature: Equatable {
        let frameA: Int
        let frameB: Int
        let fractionBits: UInt32
        let visible: Bool
        let blend: Double

        init(
            sample: ScenePuppetAnimationEvaluator.FrameSample?,
            visible: Bool,
            timeInvariant: Bool = false,
            blend: Double = 1
        ) {
            frameA = timeInvariant ? 0 : (sample?.frameA ?? 0)
            frameB = timeInvariant ? 0 : (sample?.frameB ?? 0)
            fractionBits = timeInvariant ? 0 : (sample?.fraction.bitPattern ?? 0)
            self.visible = visible
            self.blend = blend
        }
    }

    nonisolated struct RenderFrame {
        nonisolated enum Geometry {
            case image(vertices: [SceneQuadVertex], vertexCoverageVaries: Bool)
            case direct(vertices: [SceneMdlStaticModel.Vertex], status: DirectModelPoseStatus)
        }
        let revision: UInt64
        let geometry: Geometry
        let skinMatrices: [simd_float4x4]
        let backgroundBounds: SIMD4<Float>?
#if DEBUG
        let boneRevision: UInt64
        let scriptWritten: Bool
#endif
    }

    nonisolated struct PoseConfiguration {
        let localMatrices: [simd_float4x4]
        let boneWorldMatrices: [simd_float4x4]
        let parentIndices: [Int32]
        let queryAnchor: ScenePuppetAnimationEvaluator.QueryAnchor?
        let queryBoneOrigins: [Int: SIMD3<Float>]
        let attachmentFrames: [String: simd_float4x4]
        let meshToWorld: simd_float4x4

        func scriptLocals() -> (query: [Double], render: [Double]) {
            let render = Array<Double>(unsafeUninitializedCapacity: localMatrices.count * 16) { buffer, count in
                for (index, matrix) in localMatrices.enumerated() {
                    let offset = index * 16
                    for column in 0..<4 {
                        let value = matrix[column]
                        let start = offset + column * 4
                        for row in 0..<4 {
                            buffer.initializeElement(at: start + row, to: Double(value[row]))
                        }
                    }
                }
                count = buffer.count
            }
            var query = render
            if let queryAnchor {
                let offset = queryAnchor.index * 16
                for column in 0..<4 {
                    let value = queryAnchor.local[column]
                    for row in 0..<4 { query[offset + column * 4 + row] = Double(value[row]) }
                }
            }
            for (index, origin) in queryBoneOrigins {
                let offset = index * 16 + 12
                query[offset] = Double(origin.x)
                query[offset + 1] = Double(origin.y)
                query[offset + 2] = Double(origin.z)
            }
            return (query, render)
        }
    }

    nonisolated enum Failure: Error, CustomStringConvertible {
        case directModelVertexCountMismatch
        case directAttachmentBasisUnqualified

        nonisolated var description: String {
            switch self {
            case .directAttachmentBasisUnqualified:
                return "direct model attachment basis is unqualified"
            case .directModelVertexCountMismatch:
                return "direct model bind/evaluator vertex counts do not match"
            }
        }
    }

    nonisolated final class ImagePose {
        let mesh: SceneMdlPuppetMesh
        let tracksBackgroundBounds: Bool
        let usesStaticUVs: Bool
        var backgroundBounds: SIMD4<Float>?
        private(set) var hasBoneAlpha = false
        private(set) var hasMorphCoverage = false
        var hasVertexCoverage: Bool { hasBoneAlpha || hasMorphCoverage }
        var vertexScratch: [SceneQuadVertex] = []
        var coverageScratch: [Float]
        var boneAlphaScratch: [Float]

        init(mesh: SceneMdlPuppetMesh, evaluator: ScenePuppetAnimationEvaluator,
             selection: ScenePuppetAnimationSelection, tracksBackgroundBounds: Bool, usesStaticUVs: Bool) {
            self.mesh = mesh
            self.tracksBackgroundBounds = tracksBackgroundBounds
            self.usesStaticUVs = usesStaticUVs
            coverageScratch = usesStaticUVs ? [] : Array(repeating: 1, count: mesh.vertices.count)
            boneAlphaScratch = Array(repeating: 1, count: evaluator.boneCount)
            adopt(selection, evaluator: evaluator)
        }

        func adopt(_ selection: ScenePuppetAnimationSelection, evaluator: ScenePuppetAnimationEvaluator) {
            let hadVertexCoverage = hasVertexCoverage
            hasBoneAlpha = selection.clips.contains {
                evaluator.hasAlphaContribution(animationID: $0.animation.id)
            }
            hasMorphCoverage = evaluator.hasMorphGeometry && selection.clips.contains {
                $0.animation.morphTargets.contains { $0.coverages != nil }
            }
            if hadVertexCoverage && !hasVertexCoverage {
                coverageScratch.withUnsafeMutableBufferPointer { $0.update(repeating: 1) }
            }
        }
    }

    nonisolated enum Geometry {
        case image(ImagePose)
        case direct(DirectModelPose)
    }

    let layerID: Int
    private(set) var animationIDs: [Int]
    private(set) var selection: ScenePuppetAnimationSelection
    let geometry: Geometry
    private let evaluator: ScenePuppetAnimationEvaluator
    private let attachmentProjection: ScenePuppetAttachmentPoseProjection.Prepared
    private let scriptBoneParents: [Int32]
    /// The evaluator's rig is immutable; script edits change pose, not physics membership.
    let hasTranslationPhysics: Bool
    var hasAttachments: Bool { attachmentProjection.hasAttachments }

    var isDirectModel: Bool {
        if case .direct = geometry { return true }
        return false
    }
    /// Matrix storage is also retained across source updates.  Position and
    /// vertex reuse alone still left two bone-count-sized arrays allocated for
    /// every changed frame on large rigs.
    private var localMatrixScratch: [simd_float4x4]
    var publishesSkinMatrices = false
    private var skinMatrixScratch: [simd_float4x4]
    private var worldMatrixScratch: [simd_float4x4]
    /// Membership changes resize signatures; ordinary frames reuse them.
    private var membershipRevision: UInt64?
    private var signatureScratch: [FrameSignature]
    private var preparedFrameSignature: [FrameSignature]
    private var hasPreparedFrameSignature = false
    private var invariantClips: [Bool]
    private var preparedBoneRevision: UInt64?
    private var preparedAttachmentFrames: [String: simd_float4x4] = [:]
    private var renderRevision: UInt64?
    private var renderBoneOverrides: [Int: simd_float4x4] = [:]
    /// Translation-only query overlay. Physical translation continues in the
    /// render pose after this overlay expires at the next simulation cadence.
    private var queryBoneOrigins: [Int: SIMD3<Float>] = [:]
    private var lastBonePhysicsFrameIndex: UInt64?
#if DEBUG
    private var recordedBoneSkin = false
    private var boneWrittenInFrame = false
#endif
    private var boneRevision: UInt64 = 0
    private var evaluatedPose: (frameIndex: UInt64, boneRevision: UInt64)?
    private var translationMotions: [Int: ScenePuppetTranslationMotion] = [:]
    static func make(
        layerID: Int, mesh: SceneMdlPuppetMesh,
        evaluator: ScenePuppetAnimationEvaluator,
        selection: ScenePuppetAnimationSelection,
        attachments: [SceneMdlPuppetAttachment],
        tracksBackgroundBounds: Bool = false, usesStaticUVs: Bool = false
    ) -> ScenePuppetPlaybackState {
        ScenePuppetPlaybackState(layerID: layerID,
            geometry: .image(ImagePose(mesh: mesh, evaluator: evaluator, selection: selection,
                tracksBackgroundBounds: tracksBackgroundBounds, usesStaticUVs: usesStaticUVs)),
            selection: selection, evaluator: evaluator, attachments: attachments)
    }

    var renderFrame: RenderFrame? {
        guard let renderRevision else { return nil }
        let output: RenderFrame.Geometry
        let backgroundBounds: SIMD4<Float>?
        switch geometry {
        case let .image(image):
            output = .image(vertices: image.vertexScratch, vertexCoverageVaries: image.hasVertexCoverage)
            backgroundBounds = image.backgroundBounds
        case let .direct(direct):
            output = .direct(vertices: direct.outputVertices, status: direct.status)
            backgroundBounds = nil
        }
#if DEBUG
        return RenderFrame(revision: renderRevision, geometry: output, skinMatrices: publishesSkinMatrices ? skinMatrixScratch : [],
            backgroundBounds: backgroundBounds,
            boneRevision: preparedBoneRevision ?? boneRevision,
            scriptWritten: boneWrittenInFrame && preparedBoneRevision == boneRevision)
#else
        return RenderFrame(revision: renderRevision, geometry: output, skinMatrices: publishesSkinMatrices ? skinMatrixScratch : [],
            backgroundBounds: backgroundBounds)
#endif
    }

    /// CPU pose preparation belongs to the simulation frame. Missing drawables
    /// never stop bone physics or leave child world transforms on an old pose.
    @discardableResult
    func prepareFrame(
        animationFrame: ScenePuppetAnimationPlaybackRuntime.LayerFrame,
        frameIndex: UInt64? = nil
    ) -> [String: simd_float4x4] {
        adoptMembership(animationFrame)
        if case let .image(image) = geometry, image.usesStaticUVs && !publishesSkinMatrices { return [:] }
        let frameSamples = animationFrame.samples
        guard frameSamples.count == selection.clips.count else {
            if case let .direct(direct) = geometry {
                direct.useBindFallback(.invalidFrame)
                renderRevision = (renderRevision ?? 0) &+ 1
                hasPreparedFrameSignature = false
                preparedBoneRevision = nil
                preparedAttachmentFrames = [:]
            }
            return preparedAttachmentFrames
        }
        if case let .direct(direct) = geometry,
           let blends = animationFrame.blends, blends.count != frameSamples.count {
            direct.useBindFallback(.invalidFrame)
            renderRevision = (renderRevision ?? 0) &+ 1
            hasPreparedFrameSignature = false
            preparedBoneRevision = nil
            preparedAttachmentFrames = [:]
            return preparedAttachmentFrames
        }
        for index in selection.clips.indices {
            let clip = selection.clips[index]
            signatureScratch[index] = FrameSignature(
                sample: frameSamples[index],
                visible: frameSamples[index] != nil,
                timeInvariant: invariantClips[index],
                blend: animationFrame.blends?[index] ?? clip.layer.blend ?? 1
            )
        }
        guard !hasPreparedFrameSignature || boneRevision != preparedBoneRevision
                || signatureScratch != preparedFrameSignature else {
            return preparedAttachmentFrames
        }
        // Keep the expensive CPU skinning behind the frame signature
        // guard. At display rates a source frame commonly repeats; the
        // old order rebuilt every vertex array before discovering that
        // no new GPU submission was needed.
        switch geometry {
        case let .direct(direct):
            let hasCurrentWorld = direct.prepare(evaluator: evaluator, selection: selection,
                animationFrame: animationFrame, boneOverrides: renderBoneOverrides,
                localMatrices: &localMatrixScratch, skinMatrices: &skinMatrixScratch,
                worldMatrices: &worldMatrixScratch)
            preparedAttachmentFrames = hasCurrentWorld
                ? (attachmentProjection.frames(boneWorldMatrices: worldMatrixScratch) ?? [:]) : [:]
        case let .image(image):
            do {
                let hasCurrentPose = evaluatedPose?.frameIndex == frameIndex && frameIndex != nil
                if hasCurrentPose, evaluatedPose?.boneRevision != boneRevision {
                    try evaluator.applyOverrides(renderBoneOverrides, to: &localMatrixScratch,
                                                 worlds: &worldMatrixScratch)
                    evaluatedPose?.boneRevision = boneRevision
                }
                if image.usesStaticUVs {
                    try evaluator.writeSkinMatrices(selection: selection, frameSamples: frameSamples,
                        localMatricesScratch: &localMatrixScratch, skinMatricesScratch: &skinMatrixScratch,
                        worldMatricesScratch: &worldMatrixScratch, boneOverrides: renderBoneOverrides,
                        blends: animationFrame.blends, poseAlreadyWritten: hasCurrentPose)
                    break
                }
                if image.hasBoneAlpha {
                    try evaluator.writeVertexCoverages(
                        selection: selection, frameSamples: frameSamples,
                        blends: animationFrame.blends,
                        into: &image.coverageScratch, boneScratch: &image.boneAlphaScratch
                    )
                }
                let hasBoneAlpha = image.hasBoneAlpha
                let hasMorphCoverage = image.hasMorphCoverage
                let bindVertices = image.mesh.vertices
                let tracksBounds = image.tracksBackgroundBounds
                var minimum = SIMD2<Float>(repeating: .infinity)
                var maximum = -minimum
                image.vertexScratch = try image.coverageScratch.withUnsafeMutableBufferPointer { coverage in
                    try Array(unsafeUninitializedCapacity: bindVertices.count) { output, initialized in
                        try evaluator.writeDeformedVertices(selection: selection, frameSamples: frameSamples,
                            localMatricesScratch: &localMatrixScratch, skinMatricesScratch: &skinMatrixScratch,
                            worldMatricesScratch: &worldMatrixScratch, boneOverrides: renderBoneOverrides,
                            blends: animationFrame.blends, morphCoverage: hasMorphCoverage ? coverage : nil,
                            combinesBoneCoverage: hasBoneAlpha, poseAlreadyWritten: hasCurrentPose
                        ) { index, point in
                            let position = SIMD2(point.x, point.y)
                            let uv = SIMD2(bindVertices[index].u, bindVertices[index].v)
                            output.initializeElement(at: index, to: SceneQuadVertex(position: position,
                                texcoord: uv, vertexCoverage: coverage[index], modelZ: point.z))
                            initialized += 1
                            if tracksBounds {
                                minimum = simd_min(minimum, position)
                                maximum = simd_max(maximum, position)
                            }
                        }
                    }
                }
                if tracksBounds { image.backgroundBounds = SIMD4(minimum.x, minimum.y, maximum.x, maximum.y) }
            } catch { return preparedAttachmentFrames }
            if let frames = attachmentProjection.frames(boneWorldMatrices: worldMatrixScratch) {
                preparedAttachmentFrames = frames
            }
    #if DEBUG
            if boneRevision > 0, !recordedBoneSkin,
               SceneDesktopWallpaperHost.usesDebugEvidenceWindow {
                recordedBoneSkin = true
                let displacement = zip(image.vertexScratch, image.mesh.vertices).reduce(Float(0)) {
                    max($0, simd_length($1.0.position - SIMD2($1.1.x, $1.1.y)))
                }
                NSLog("MWX DEBUG SCENE: phase=puppet-bone-skin layer=%d revision=%llu vertices=%d maxBindDisplacement=%.6f",
                    layerID, boneRevision, image.vertexScratch.count, displacement)
            }
    #endif
        }
        renderRevision = (renderRevision ?? 0) &+ 1
        // Alternate two owned buffers. Keeping a reference to the scratch
        // in the published signature would copy it on the next cadence.
        swap(&signatureScratch, &preparedFrameSignature)
        hasPreparedFrameSignature = true
        preparedBoneRevision = boneRevision
        return preparedAttachmentFrames
    }

    /// Evaluates one typed current pose for the pre-script frame snapshot.
    /// Bone handles, animated attachments and cursor/world projections all
    /// consume this result instead of evaluating independent hierarchies.
    func poseConfiguration(
        animationFrame: ScenePuppetAnimationPlaybackRuntime.LayerFrame,
        meshToWorld: simd_float4x4 = matrix_identity_float4x4,
        frameIndex: UInt64? = nil
    ) -> PoseConfiguration? {
        adoptMembership(animationFrame)
        evaluatedPose = nil
        let queryAnchor: ScenePuppetAnimationEvaluator.QueryAnchor?
        do {
            queryAnchor = try evaluator.writePoseMatrices(selection: selection,
                frameSamples: animationFrame.samples, boneOverrides: renderBoneOverrides,
                blends: animationFrame.blends, locals: &localMatrixScratch, worlds: &worldMatrixScratch)
        } catch { return nil }
        if let frameIndex { evaluatedPose = (frameIndex, boneRevision) }
        return PoseConfiguration(
            localMatrices: localMatrixScratch,
            boneWorldMatrices: worldMatrixScratch,
            parentIndices: scriptBoneParents,
            queryAnchor: queryAnchor,
            queryBoneOrigins: queryBoneOrigins,
            attachmentFrames: attachmentProjection.frames(boneWorldMatrices: worldMatrixScratch) ?? [:],
            meshToWorld: meshToWorld
        )
    }

    /// The authored pose/physics is evaluated before callbacks each frame;
    /// scripts may replace that result only for the frame they write.
    func advanceBonePhysics(animationFrame: ScenePuppetAnimationPlaybackRuntime.LayerFrame,
                            deltaTime: Double, frameIndex: UInt64,
                            meshToWorld: simd_float4x4 = matrix_identity_float4x4) {
        adoptMembership(animationFrame)
        if let lastBonePhysicsFrameIndex, frameIndex <= lastBonePhysicsFrameIndex { return }
#if DEBUG
        boneWrittenInFrame = false
#endif
        guard hasTranslationPhysics else { return }
        evaluatedPose = nil
        do {
            try evaluator.writeLocalMatrices(selection: selection,
                frameSamples: animationFrame.samples, blends: animationFrame.blends,
                into: &localMatrixScratch)
        } catch { return }
        lastBonePhysicsFrameIndex = frameIndex
        // Rig parents precede children. Use the current physical parent as the
        // child's carrier, while retaining each bone's local distance limit.
        for index in evaluator.rig.bones.indices {
            let bone = evaluator.rig.bones[index]
            let parent = bone.parentIndex < 0
                ? matrix_identity_float4x4 : worldMatrixScratch[bone.parentIndex]
            var pose = renderBoneOverrides[index] ?? localMatrixScratch[index]
            if let configuration = bone.translationPhysics {
                let targetColumn = localMatrixScratch[index].columns.3
                let target = SIMD3(targetColumn.x, targetColumn.y, targetColumn.z)
                queryBoneOrigins[index] = target
                let column = pose.columns.3
                let position = SIMD3(column.x, column.y, column.z)
                var motion = translationMotions[index] ?? .init()
                let next = motion.advance(position: position, target: target,
                    deltaTime: deltaTime, configuration: configuration,
                    parentToWorld: meshToWorld * parent)
                translationMotions[index] = motion
                if next != position {
                    pose.columns.3 = SIMD4(next, 1)
                    renderBoneOverrides[index] = pose
                    boneRevision &+= 1
                }
            }
            worldMatrixScratch[index] = parent * pose
        }
    }

    private func adoptMembership(_ frame: ScenePuppetAnimationPlaybackRuntime.LayerFrame) {
        guard let next = frame.selection, membershipRevision != frame.membershipRevision else { return }
        selection = next
        membershipRevision = frame.membershipRevision
        animationIDs = next.clips.map(\.animation.id)
        signatureScratch = Array(repeating: FrameSignature(sample: nil, visible: false),
            count: next.clips.count)
        preparedFrameSignature = Array(repeating: FrameSignature(sample: nil, visible: false),
            count: next.clips.count)
        hasPreparedFrameSignature = false
        invariantClips = animationIDs.map { evaluator.isTimeInvariant(animationID: $0) }
        evaluatedPose = nil
        if case let .image(image) = geometry {
            image.adopt(next, evaluator: evaluator)
        }
    }

    func apply(scriptBoneMutations: [SceneScriptPuppetBoneMutation]) {
        var accepted = false
        for mutation in scriptBoneMutations where mutation.layerID == layerID {
            guard mutation.boneIndex >= 0,
                  mutation.boneIndex < evaluator.boneCount else { continue }
            switch mutation.operation {
            case let .impulse(vector):
                guard evaluator.rig.bones[mutation.boneIndex].translationPhysics != nil else { continue }
                let impulse = SIMD3<Float>(vector)
                guard impulse.x.isFinite, impulse.y.isFinite, impulse.z.isFinite else { continue }
                var motion = translationMotions[mutation.boneIndex] ?? .init()
                motion.addImpulse(impulse)
                translationMotions[mutation.boneIndex] = motion
            case let .matrix(source):
                guard source.count == 16 else { continue }
                func column(_ i: Int) -> SIMD4<Float> {
                    SIMD4(Float(source[i]), Float(source[i + 1]), Float(source[i + 2]), Float(source[i + 3]))
                }
                let c0 = column(0), c1 = column(4), c2 = column(8), c3 = column(12)
                let finite: (SIMD4<Float>) -> Bool = { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }
                guard finite(c0), finite(c1), finite(c2), finite(c3) else { continue }
                let matrix = simd_float4x4(columns: (c0, c1, c2, c3))
                renderBoneOverrides[mutation.boneIndex] = matrix
                if evaluator.rig.bones[mutation.boneIndex].translationPhysics != nil {
                    let origin = SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z)
                    queryBoneOrigins[mutation.boneIndex] = origin
                    var motion = translationMotions[mutation.boneIndex] ?? .init()
                    motion.reset()
                    translationMotions[mutation.boneIndex] = motion
                }
                accepted = true
            }
#if DEBUG
            boneWrittenInFrame = true
#endif
        }
        if accepted { boneRevision &+= 1 }
    }

    init(layerID: Int, geometry: Geometry, selection: ScenePuppetAnimationSelection,
         evaluator: ScenePuppetAnimationEvaluator,
         attachments: [SceneMdlPuppetAttachment]) {
        self.layerID = layerID
        animationIDs = selection.clips.map(\.animation.id)
        self.geometry = geometry
        self.selection = selection
        self.evaluator = evaluator
        attachmentProjection = .init(attachments)
        scriptBoneParents = evaluator.rig.bones.map { Int32($0.parentIndex) }
        hasTranslationPhysics = evaluator.rig.bones.contains {
            $0.translationPhysics != nil
        }
        let matrixScratchCount = evaluator.boneCount
        localMatrixScratch = Array(repeating: matrix_identity_float4x4, count: matrixScratchCount)
        skinMatrixScratch = Array(repeating: matrix_identity_float4x4, count: matrixScratchCount)
        worldMatrixScratch = Array(repeating: matrix_identity_float4x4, count: matrixScratchCount)
        signatureScratch = Array(repeating: FrameSignature(sample: nil, visible: false),
            count: selection.clips.count)
        preparedFrameSignature = Array(repeating: FrameSignature(sample: nil, visible: false),
            count: selection.clips.count)
        invariantClips = selection.clips.map { evaluator.isTimeInvariant(animationID: $0.animation.id) }
    }
}
