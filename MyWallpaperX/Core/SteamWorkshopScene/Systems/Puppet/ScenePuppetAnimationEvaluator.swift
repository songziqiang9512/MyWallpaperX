import simd
nonisolated struct ScenePuppetAnimationEvaluator {
    /// A source-FPS interval sample.  MDLA stores frameCount + 1 poses, so a
    /// frame is an interval between two authored poses rather than a single
    /// integer lookup.  Keeping both endpoints also lets mirror playback
    /// preserve the authored terminal pose and direction.
    nonisolated struct FrameSample: Equatable {
        let frameA: Int
        let frameB: Int
        let fraction: Float

        init(frameA: Int, frameB: Int, fraction: Float = 0) {
            self.frameA = frameA
            self.frameB = frameB
            self.fraction = fraction
        }
    }

    nonisolated struct Pose {
        var translation: SIMD3<Float>
        var rotation: simd_quatf
        var scale: SIMD3<Float>
    }

    nonisolated private struct PreparedAnimation {
        // Empty prepared tracks are exact references, never sampled poses.
        let posesByBone: [[Pose]]
        let lastFrame: Int
        let drivenBones: Set<Int>
        let authoredBones: Set<Int>
        let referenceBoneCount: Int
        let alphaVaries: Bool
        let hasAlphaContribution: Bool
        let alphaByBone: [[Float]]?
        let morphVaries: Bool
        let planarControls: SceneMdlPuppetAnimation.PlanarControls?
        let planarControlsVary: Bool
    }

    /// Vertex data that is invariant for the lifetime of a playback state.
    /// The source reader has already validated the four influences and their
    /// sum, so normalize once at load instead of repeating four additions and
    /// divisions for every animated frame.
    nonisolated private struct PreparedVertex {
        let bindPoint: SIMD3<Float>
        let boneIndices: SIMD4<UInt32>
        let normalizedWeights: SIMD4<Float>
    }

    let rig: SceneMdlPuppetRig
    private let referenceLocalMatrices: [simd_float4x4]
    private let referencePoses: [Pose]
    private let inverseBindWorldMatrices: [simd_float4x4]
    let hasAffineBindTransforms: Bool
    private let preparedAnimationsByID: [Int: Result<PreparedAnimation, Error>]
    private let preparedVertices: [PreparedVertex]
    private let morphVertexAddresses: [Int]?
    private let morphTargetCapacity: Int

    /// Launch-stable skeleton size used by the playback owner's reusable
    /// matrix storage.  The rig itself remains private so callers cannot
    /// bypass the evaluator's hierarchy and validation contracts.
    var boneCount: Int { rig.bones.count }
    var vertexCount: Int { preparedVertices.count }
    var hasMorphGeometry: Bool { morphVertexAddresses != nil }

    init(
        mesh: SceneMdlPuppetMesh,
        rig: SceneMdlPuppetRig,
        additiveAnimations: [SceneMdlPuppetAnimation] = [],
        optionalAnimationIDs: Set<Int> = [],
        morphVertexAddresses: [Int]? = nil
    ) throws {
        try self.init(bindPositions: mesh.vertices.map { SIMD3($0.x, $0.y, $0.z) },
                      rig: rig, additiveAnimations: additiveAnimations,
                      optionalAnimationIDs: optionalAnimationIDs,
                      morphVertexAddresses: morphVertexAddresses, allowsUnconsumedPostBoundsScalar: true)
    }

    /// Direct models supply their validated XYZ channel without an image mesh.
    init(
        bindPositions: [SIMD3<Float>],
        rig: SceneMdlPuppetRig,
        additiveAnimations: [SceneMdlPuppetAnimation] = [],
        optionalAnimationIDs: Set<Int> = [],
        morphVertexAddresses: [Int]? = nil,
        allowsUnconsumedPostBoundsScalar: Bool = false
    ) throws {
        guard bindPositions.count == rig.vertexWeights.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        self.rig = rig

        var localMatrices: [simd_float4x4] = []
        localMatrices.reserveCapacity(rig.bones.count)
        var poses: [Pose] = []
        poses.reserveCapacity(rig.bones.count)
        var bindWorldMatrices: [simd_float4x4] = []
        bindWorldMatrices.reserveCapacity(rig.bones.count)
        var inverseMatrices: [simd_float4x4] = []
        inverseMatrices.reserveCapacity(rig.bones.count)
        for (boneIndex, bone) in rig.bones.enumerated() {
            let local = Self.matrix(fromColumnMajor: bone.bindLocalMatrixColumnMajor)
            localMatrices.append(local)
            let world = bone.parentIndex >= 0
                ? bindWorldMatrices[bone.parentIndex] * local
                : local
            let determinant = simd_determinant(world)
            guard determinant.isFinite, abs(determinant) > 0.000001 else {
                throw ScenePuppetAnimationEvaluationFailure.singularBindMatrix(boneIndex)
            }
            guard let pose = Self.pose(from: local) else {
                throw ScenePuppetAnimationEvaluationFailure.invalidBindTransform(boneIndex)
            }
            bindWorldMatrices.append(world)
            inverseMatrices.append(simd_inverse(world))
            poses.append(pose)
        }
        inverseBindWorldMatrices = inverseMatrices
        hasAffineBindTransforms = localMatrices.allSatisfy {
            $0.columns.0.w == 0 && $0.columns.1.w == 0
                && $0.columns.2.w == 0 && $0.columns.3.w == 1
        }
        if let reference = rig.referenceLocalMatricesColumnMajor {
            guard reference.count == rig.bones.count else {
                throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
            }
            var referenceMatrices: [simd_float4x4] = []
            var preparedReferencePoses: [Pose] = []
            referenceMatrices.reserveCapacity(reference.count)
            preparedReferencePoses.reserveCapacity(reference.count)
            for (boneIndex, values) in reference.enumerated() {
                guard values.count == 16, values.allSatisfy(\.isFinite) else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidReferenceTransform(boneIndex)
                }
                let local = Self.matrix(fromColumnMajor: values)
                guard let pose = Self.pose(from: local) else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidReferenceTransform(boneIndex)
                }
                // A reference must survive the existing TRS projection. In particular,
                // do not approximate shear even when no active clip would expose it.
                let reconstructed = Self.matrix(from: pose)
                for column in 0..<4 {
                    for row in 0..<4 {
                        let value = local[column][row]
                        let rebuilt = reconstructed[column][row]
                        let tolerance: Float = 0.0001 * max(1, abs(value), abs(rebuilt))
                        guard abs(value - rebuilt) <= tolerance else {
                            throw ScenePuppetAnimationEvaluationFailure.invalidReferenceTransform(boneIndex)
                        }
                    }
                }
                referenceMatrices.append(local)
                preparedReferencePoses.append(pose)
            }
            referenceLocalMatrices = referenceMatrices
            referencePoses = preparedReferencePoses
        } else {
            referenceLocalMatrices = localMatrices
            referencePoses = poses
        }

        var vertexData: [PreparedVertex] = []
        vertexData.reserveCapacity(bindPositions.count)
        for (vertexIndex, position) in bindPositions.enumerated() {
            let source = rig.vertexWeights[vertexIndex]
            let totalWeight = max(
                source.boneWeights.x + source.boneWeights.y
                    + source.boneWeights.z + source.boneWeights.w,
                Float.leastNonzeroMagnitude
            )
            vertexData.append(.init(
                // Preserve source depth until skinning: X/Y bone rotation
                // can project it into the final image-space position.
                bindPoint: position,
                boneIndices: source.boneIndices,
                normalizedWeights: SIMD4<Float>(
                    source.boneWeights.x / totalWeight,
                    source.boneWeights.y / totalWeight,
                    source.boneWeights.z / totalWeight,
                    source.boneWeights.w / totalWeight
                )
            ))
        }
        preparedVertices = vertexData
        morphTargetCapacity = morphVertexAddresses == nil ? 0 :
            additiveAnimations.reduce(0) { max($0, $1.morphTargets.count) }
        self.morphVertexAddresses = morphTargetCapacity == 0 ? nil : morphVertexAddresses

        var preparedAnimations: [Int: Result<PreparedAnimation, Error>] = [:]
        var sourceIDs: Set<Int> = []
        for animation in additiveAnimations {
            guard sourceIDs.insert(animation.id).inserted else {
                throw ScenePuppetAnimationEvaluationFailure.duplicateAdditiveAnimation(animation.id)
            }
            do {
                if !allowsUnconsumedPostBoundsScalar && animation.hasPostBoundsScalarTrack {
                    throw ScenePuppetAnimationEvaluationFailure.unconsumedAuxiliaryChannel(animation.id)
                }
                preparedAnimations[animation.id] = .success(try Self.prepare(animation: animation, rig: rig))
            } catch {
                if !optionalAnimationIDs.contains(animation.id) { throw error }
                preparedAnimations[animation.id] = .failure(error)
            }
        }
        preparedAnimationsByID = preparedAnimations
    }

    /// Reports whether an authored clip produces the same pose at every
    /// frame.  Playback uses this load-time fact to keep the submission
    /// signature stable for static clips, avoiding repeated skinning and
    /// command encoding when scene time advances without any visual change.
    /// Unknown clips stay conservative and are treated as time-varying.
    func isTimeInvariant(animationID: Int) -> Bool {
        guard let prepared = try? preparedAnimationsByID[animationID]?.get() else {
            return false
        }
        return prepared.drivenBones.isEmpty && !prepared.alphaVaries && !prepared.planarControlsVary
            && (!prepared.morphVaries || !hasMorphGeometry)
    }

    func hasAlphaContribution(animationID: Int) -> Bool {
        (try? preparedAnimationsByID[animationID]?.get().hasAlphaContribution) == true
    }

    func hasPreparedAnimation(animationID: Int) -> Bool {
        (try? preparedAnimationsByID[animationID]?.get()) != nil
    }

    func hasPreparedPlanarControls(animationID: Int) -> Bool {
        (try? preparedAnimationsByID[animationID]?.get())?.planarControls != nil
    }

    /// Cold pose selection preserves the original compiler failure for required sources.
    func requirePreparedAnimation(animationID: Int) throws {
        guard let result = preparedAnimationsByID[animationID] else {
            throw ScenePuppetAnimationEvaluationFailure.invalidFrame(animationID)
        }
        _ = try result.get()
    }

    /// MDLA alpha is already expressed per bone; applying parent opacity again
    /// would darken descendants. Reuse prepared skin weights for vertex coverage.
    func writeVertexCoverages(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        blends: [Double]? = nil,
        into output: inout [Float],
        boneScratch: inout [Float]
    ) throws {
        guard output.count == preparedVertices.count,
              boneScratch.count == boneCount,
              frameSamples.count == selection.clips.count,
              blends == nil || blends?.count == selection.clips.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        for bone in boneScratch.indices { boneScratch[bone] = 1 }
        var contributor: (index: Int, tracks: [[Float]])?
        for (index, clip) in selection.clips.enumerated() {
            guard let prepared = try? preparedAnimationsByID[clip.animation.id]?.get() else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(0)
            }
            if prepared.hasAlphaContribution, let tracks = prepared.alphaByBone {
                // Count all prepared resources, including a currently hidden
                // clip. A changing visibility cannot admit a conflicting pair.
                guard contributor == nil else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidFrame(0)
                }
                contributor = (index, tracks)
            }
        }
        if let (clipIndex, tracks) = contributor, let frame = frameSamples[clipIndex] {
            guard tracks.count == boneCount,
                  frame.fraction.isFinite, (0...1).contains(frame.fraction) else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frame.frameA)
            }
            let weight = blends?[clipIndex] ?? selection.clips[clipIndex].layer.blend ?? 1
            guard weight.isFinite, weight >= 0 else {
                throw ScenePuppetAnimationEvaluationFailure.invalidBlend
            }
            for bone in tracks.indices {
                let track = tracks[bone]
                guard track.indices.contains(frame.frameA), track.indices.contains(frame.frameB) else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frame.frameA)
                }
                let sample = track[frame.frameA]
                    + (track[frame.frameB] - track[frame.frameA]) * frame.fraction
                guard sample.isFinite else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frame.frameA)
                }
                boneScratch[bone] = Float(min(1, max(0, 1 + (Double(sample) - 1) * weight)))
            }
        }
        for (index, vertex) in preparedVertices.enumerated() {
            var coverage: Float = 0
            for influence in 0..<4 where vertex.normalizedWeights[influence] > 0 {
                coverage += vertex.normalizedWeights[influence]
                    * boneScratch[Int(vertex.boneIndices[influence])]
            }
            output[index] = min(1, max(0, coverage))
        }
    }

    func deformedPositions(
        animation: SceneMdlPuppetAnimation,
        frameIndex: Int
    ) throws -> [SIMD2<Float>] {
        try deformedPositions(
            animation: animation,
            frameSample: FrameSample(frameA: frameIndex, frameB: frameIndex)
        )
    }

    func deformedPositions(
        animation: SceneMdlPuppetAnimation,
        frameSample: FrameSample
    ) throws -> [SIMD2<Float>] {
        let prepared = try (try? preparedAnimationsByID[animation.id]?.get())
            ?? Self.prepare(animation: animation, rig: rig)
        try Self.validate(frameSample, lastFrame: prepared.lastFrame)
        let matrices = try prepared.posesByBone.enumerated().map { boneIndex, track in
            if track.isEmpty { return referenceLocalMatrices[boneIndex] }
            return Self.matrix(from: try Self.interpolate(track, frameSample: frameSample))
        }
        return try deformedPositions(localMatrices: matrices)
    }

    func deformedPositions(
        selection: ScenePuppetAnimationSelection,
        frameIndices: [Int?]
    ) throws -> [SIMD2<Float>] {
        try deformedPositions(
            selection: selection,
            frameSamples: frameIndices.map { index in
                index.map { FrameSample(frameA: $0, frameB: $0) }
            }
        )
    }

    func deformedPositions(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?]
    ) throws -> [SIMD2<Float>] {
        var positions = Array(
            repeating: SIMD2<Float>.zero,
            count: preparedVertices.count
        )
        try positions.withUnsafeMutableBufferPointer { buffer in
            try writeDeformedPositions(
                selection: selection,
                frameSamples: frameSamples,
                into: buffer
            )
        }
        return positions
    }

    /// Fills caller-owned positions using the same per-vertex accumulation order.
    func writeDeformedPositions(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        into output: UnsafeMutableBufferPointer<SIMD2<Float>>,
        localMatricesScratch: inout [simd_float4x4],
        skinMatricesScratch: inout [simd_float4x4]
    ) throws {
        var worldMatricesScratch = Array(
            repeating: matrix_identity_float4x4,
            count: rig.bones.count
        )
        try writeDeformedPositions(
            selection: selection,
            frameSamples: frameSamples,
            into: output,
            localMatricesScratch: &localMatricesScratch,
            skinMatricesScratch: &skinMatricesScratch,
            worldMatricesScratch: &worldMatricesScratch
        )
    }

    /// Fills caller-owned positions using the same per-vertex accumulation order.
    func writeDeformedPositions(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        into output: UnsafeMutableBufferPointer<SIMD2<Float>>
    ) throws {
        var localMatrices = Array(
            repeating: matrix_identity_float4x4,
            count: rig.bones.count
        )
        var skinMatrices = localMatrices
        try writeDeformedPositions(
            selection: selection,
            frameSamples: frameSamples,
            into: output,
            localMatricesScratch: &localMatrices,
            skinMatricesScratch: &skinMatrices
        )
    }

    /// Playback reuses both matrix arrays after its frame signature changes.
    func writeDeformedPositions(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        into output: UnsafeMutableBufferPointer<SIMD2<Float>>,
        localMatricesScratch: inout [simd_float4x4],
        skinMatricesScratch: inout [simd_float4x4],
        worldMatricesScratch: inout [simd_float4x4],
        boneOverrides: [Int: simd_float4x4] = [:],
        blends: [Double]? = nil,
        morphCoverage: UnsafeMutableBufferPointer<Float>? = nil,
        combinesBoneCoverage: Bool = false,
        poseAlreadyWritten: Bool = false
    ) throws {
        guard output.count >= preparedVertices.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        try writeDeformedVertices(selection: selection, frameSamples: frameSamples,
            localMatricesScratch: &localMatricesScratch, skinMatricesScratch: &skinMatricesScratch,
            worldMatricesScratch: &worldMatricesScratch, boneOverrides: boneOverrides, blends: blends,
            morphCoverage: morphCoverage, combinesBoneCoverage: combinesBoneCoverage,
            poseAlreadyWritten: poseAlreadyWritten) { output[$0] = SIMD2($1.x, $1.y) }
    }

    func writeDeformedVertices(selection: ScenePuppetAnimationSelection, frameSamples: [FrameSample?],
        localMatricesScratch: inout [simd_float4x4], skinMatricesScratch: inout [simd_float4x4],
        worldMatricesScratch: inout [simd_float4x4], boneOverrides: [Int: simd_float4x4],
        blends: [Double]?, morphCoverage: UnsafeMutableBufferPointer<Float>?,
        combinesBoneCoverage: Bool, poseAlreadyWritten: Bool,
        write: (Int, SIMD3<Float>) -> Void
    ) throws {
        try writeSkinMatrices(selection: selection, frameSamples: frameSamples,
            localMatricesScratch: &localMatricesScratch,
            skinMatricesScratch: &skinMatricesScratch,
            worldMatricesScratch: &worldMatricesScratch,
            boneOverrides: boneOverrides, blends: blends, poseAlreadyWritten: poseAlreadyWritten)
        if let addresses = morphVertexAddresses,
           try writeMorphedPositions(selection: selection, frameSamples: frameSamples, blends: blends,
                addresses: addresses, skinMatrices: skinMatricesScratch,
                coverage: morphCoverage, combinesBoneCoverage: combinesBoneCoverage, write: write) {
            return
        }
        if !combinesBoneCoverage { morphCoverage?.update(repeating: 1) }
        for vertexIndex in preparedVertices.indices {
            let point = try skinnedVertex(at: vertexIndex, skinMatrices: skinMatricesScratch).position
            write(vertexIndex, point)
        }
    }

    private func writeMorphedPositions(
        selection: ScenePuppetAnimationSelection, frameSamples: [FrameSample?], blends: [Double]?,
        addresses: [Int], skinMatrices: [simd_float4x4],
        coverage: UnsafeMutableBufferPointer<Float>?, combinesBoneCoverage: Bool,
        write: (Int, SIMD3<Float>) -> Void
    ) throws -> Bool {
        try withUnsafeTemporaryAllocation(of: (ordinal: Int, weight: Float).self,
                                          capacity: morphTargetCapacity) { sampled in
            var activeTargets: [SceneMdlPuppetAnimation.MorphTarget] = []
            var activeCount = 0
            for (index, clip) in selection.clips.enumerated() {
                let targets = clip.animation.morphTargets
                guard !targets.isEmpty, let frame = frameSamples[index] else { continue }
                let blend = blends?[index] ?? clip.layer.blend ?? 1
                guard blend > 0, blend.isFinite else { continue }
                guard (0...clip.animation.frameCount).contains(frame.frameA),
                      (0...clip.animation.frameCount).contains(frame.frameB),
                      (0...1).contains(frame.fraction) else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frame.frameA)
                }
                let hasAnotherContributor = activeCount > 0
                for (ordinal, target) in targets.enumerated() {
                    let a = Double(target.weights[frame.frameA])
                    let b = Double(target.weights[frame.frameB])
                    let weight = Float((a + (b - a) * Double(frame.fraction)) * blend)
                    guard weight.isFinite else { return false }
                    guard weight != 0 else { continue }
                    if hasAnotherContributor { return false }
                    sampled.initializeElement(at: activeCount, to: (ordinal, weight))
                    activeCount += 1
                }
                if !hasAnotherContributor && activeCount > 0 { activeTargets = targets }
            }
            guard activeCount > 0 else { return false }
            for (index, vertex) in preparedVertices.enumerated() {
                var bind = vertex.bindPoint
                var shapeCoverage: Float = 1
                if addresses[index] > 0 {
                    let address = addresses[index] - 1
                    for sampleIndex in 0..<activeCount {
                        let (ordinal, weight) = sampled[sampleIndex]
                        let target = activeTargets[ordinal]
                        bind += target.positions[address] * weight
                        if let values = target.coverages {
                            shapeCoverage *= 1 + (values[address] - 1) * weight
                        }
                    }
                }
                let point: SIMD3<Float>
                do {
                    point = try skinnedVertex(vertex, bindPoint: bind, skinMatrices: skinMatrices).position
                } catch ScenePuppetAnimationEvaluationFailure.invalidDeformedVertex {
                    // An overflowing shape must not freeze the skeletal pose.
                    point = try skinnedVertex(vertex, bindPoint: vertex.bindPoint,
                                              skinMatrices: skinMatrices).position
                    shapeCoverage = 1
                }
                if let coverage {
                    coverage[index] = (combinesBoneCoverage ? coverage[index] : 1)
                        * (shapeCoverage.isFinite ? shapeCoverage : 1)
                }
                write(index, point)
            }
            return true
        }
    }

    /// Image and direct geometry consume one hierarchy/override/skin projection.
    func writeSkinMatrices(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        localMatricesScratch: inout [simd_float4x4],
        skinMatricesScratch: inout [simd_float4x4],
        worldMatricesScratch: inout [simd_float4x4],
        boneOverrides: [Int: simd_float4x4] = [:],
        blends: [Double]? = nil,
        poseAlreadyWritten: Bool = false
    ) throws {
        guard localMatricesScratch.count >= rig.bones.count,
              skinMatricesScratch.count >= rig.bones.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        guard worldMatricesScratch.count >= rig.bones.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        if !poseAlreadyWritten {
            try writePoseMatrices(selection: selection, frameSamples: frameSamples,
                boneOverrides: boneOverrides, blends: blends,
                locals: &localMatricesScratch, worlds: &worldMatricesScratch)
        }
        try ScenePuppetSkinMatrixProjection.write(
            worldMatrices: worldMatricesScratch,
            bones: rig.bones,
            inverseBindWorldMatrices: inverseBindWorldMatrices,
            into: &skinMatricesScratch
        )
    }

    static func isFinite(_ matrix: simd_float4x4) -> Bool {
        [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
            .allSatisfy { column in
                column.x.isFinite && column.y.isFinite
                    && column.z.isFinite && column.w.isFinite
            }
    }

    func planarControls(
        selection: ScenePuppetAnimationSelection, frameSamples: [FrameSample?], blends: [Double]?
    ) throws -> PlanarControlPose? {
        guard let chain = rig.planarConstraint else { return nil }
        var result = PlanarControlPose(goal: chain.referenceGoal, guide: chain.referenceGuide)
        var hasContributor = false
        for (index, clip) in selection.clips.enumerated() {
            guard clip.layer.additive == true, let sample = frameSamples[index],
                  let tracks = (try? preparedAnimationsByID[clip.animation.id]?.get())?.planarControls
            else { continue }
            let weight = Float(blends?[index] ?? clip.layer.blend ?? 1)
            guard weight > 0 else { continue }
            try Self.validate(sample, lastFrame: tracks.goals.count - 1)
            let a = tracks.goals[sample.frameA]
            let b = tracks.goals[sample.frameB]
            var goal = a + (b - a) * sample.fraction
            goal.z = a.z + Self.planarAngle(b.z - a.z) * sample.fraction
            var delta = goal - chain.referenceGoal
            delta.z = Self.planarAngle(delta.z)
            result.goal += delta * weight
            let guide = tracks.guides[sample.frameA]
            result.guide += (guide + (tracks.guides[sample.frameB] - guide) * sample.fraction
                - chain.referenceGuide) * weight
            hasContributor = true
        }
        return hasContributor ? result : nil
    }

    private func localMatrices(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?]
    ) throws -> [simd_float4x4] {
        var output = referenceLocalMatrices
        try writeLocalMatrices(selection: selection, frameSamples: frameSamples, into: &output)
        return output
    }

    func writeLocalMatrices(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?],
        blends: [Double]? = nil,
        into output: inout [simd_float4x4]
    ) throws {
        guard selection.clips.count == frameSamples.count,
              blends == nil || blends?.count == selection.clips.count,
              output.count >= rig.bones.count else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        // Production clips are prepared at load. The fallback preserves the
        // legacy convenience entry points, which can supply an unregistered clip.
        var preparedAnimations = preparedAnimationsByID
        for clip in selection.clips where preparedAnimations[clip.animation.id] == nil {
            preparedAnimations[clip.animation.id] = .success(try Self.prepare(animation: clip.animation, rig: rig))
        }
        if selection.clips.contains(where: {
            guard case let .success(prepared) = preparedAnimations[$0.animation.id] else {
                return false
            }
            return prepared.referenceBoneCount > 0
        }), selection.clips.reduce(0, { $0 + ($1.layer.additive == false ? 1 : 0) }) > 1 {
            throw ScenePuppetAnimationEvaluationFailure.unsupportedReferenceComposition
        }
        // Preparation may retain future-visible peers. A single actual opaque
        // sample must use the same full pose and interpolation regardless of
        // that immutable resource set's size.
        let absoluteIndex = Self.singleAbsoluteClipIndex(
            selection: selection, frameSamples: frameSamples)
        if let clipIndex = absoluteIndex {
            guard let frameSample = frameSamples[clipIndex] else {
                for boneIndex in rig.bones.indices {
                    output[boneIndex] = referenceLocalMatrices[boneIndex]
                }
                return
            }
            let animation = selection.clips[clipIndex].animation
            guard let prepared = try? preparedAnimations[animation.id]?.get() else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frameSample.frameA)
            }
            try Self.validate(frameSample, lastFrame: prepared.lastFrame)
            let weight = blends?[clipIndex] ?? selection.clips[clipIndex].layer.blend ?? 1
            if prepared.referenceBoneCount == rig.bones.count,
               !weight.isFinite || weight < 0 || !Float(weight).isFinite {
                throw ScenePuppetAnimationEvaluationFailure.invalidBlend
            }
            for boneIndex in rig.bones.indices {
                let track = prepared.posesByBone[boneIndex]
                if track.isEmpty {
                    output[boneIndex] = referenceLocalMatrices[boneIndex]
                    continue
                }
                output[boneIndex] = Self.matrix(from: try Self.applying(
                    Self.interpolate(track, frameSample: frameSample),
                    relativeTo: referencePoses[boneIndex], to: referencePoses[boneIndex],
                    weight: weight
                ))
            }

        } else if selection.composition == .singleAbsolute {
            for boneIndex in rig.bones.indices {
                output[boneIndex] = referenceLocalMatrices[boneIndex]
            }
        } else {
            for boneIndex in rig.bones.indices {
                var pose = referencePoses[boneIndex]
                // Preserve the first opaque owner; every additive shares the rig reference.
                let baseClipIndex = Self.opaqueClipIndex(
                    boneIndex: boneIndex,
                    clips: selection.clips,
                    frameSamples: frameSamples,
                    preparedAnimationsByID: preparedAnimations
                )
                if let baseClipIndex,
                   let baseSample = frameSamples[baseClipIndex],
                   let prepared = try? preparedAnimations[
                       selection.clips[baseClipIndex].animation.id
                   ]?.get(),
                   prepared.authoredBones.contains(boneIndex) {
                    pose = try Self.applying(
                        Self.sample(prepared.posesByBone[boneIndex], frameSample: baseSample),
                        relativeTo: referencePoses[boneIndex], to: pose,
                        weight: blends?[baseClipIndex] ?? selection.clips[baseClipIndex].layer.blend ?? 1
                    )
                }
                for (clipIndex, clip) in selection.clips.enumerated() {
                    guard let frameSample = frameSamples[clipIndex],
                          let prepared = try? preparedAnimations[clip.animation.id]?.get(),
                          prepared.posesByBone.indices.contains(boneIndex),
                          prepared.authoredBones.contains(boneIndex)
                    else { continue }
                    if clipIndex == baseClipIndex { continue }
                    if clip.layer.additive == true {
                        pose = try Self.applying(
                            Self.sample(prepared.posesByBone[boneIndex], frameSample: frameSample),
                            relativeTo: referencePoses[boneIndex], to: pose,
                            weight: blends?[clipIndex] ?? clip.layer.blend ?? 1
                        )
                    }
                }
                output[boneIndex] = Self.matrix(from: pose)
            }
        }
    }

    private static func singleAbsoluteClipIndex(
        selection: ScenePuppetAnimationSelection,
        frameSamples: [FrameSample?]
    ) -> Int? {
        if selection.composition == .singleAbsolute {
            return selection.clips.count == 1 && frameSamples[0] != nil ? 0 : nil
        }
        var selected: Int?
        for index in frameSamples.indices where frameSamples[index] != nil {
            guard selected == nil, selection.clips[index].layer.additive == false else { return nil }
            selected = index
        }
        return selected
    }

    private static func prepare(
        animation: SceneMdlPuppetAnimation,
        rig: SceneMdlPuppetRig
    ) throws -> PreparedAnimation {
        if animation.legacyControls != nil, rig.referenceLocalMatricesColumnMajor != nil,
           rig.planarConstraint == nil {
            throw ScenePuppetAnimationEvaluationFailure.unqualifiedLegacyConstraint(animation.id)
        }
        let boneCount = rig.bones.count
        guard animation.transformsByBone.count == boneCount,
              animation.transformTrackStates.count == boneCount else {
            throw ScenePuppetAnimationEvaluationFailure.boneCountMismatch
        }
        var posesByBone: [[Pose]] = []
        posesByBone.reserveCapacity(boneCount)
        var drivenBones: Set<Int> = []
        var authoredBones: Set<Int> = []
        var referenceBoneCount = 0
        let usesDenseBindReference = animation.referenceTrackPolicy == .denseBindReference
            && rig.referenceLocalMatricesColumnMajor == nil && rig.referencePoseDiagnostic == nil
        let neutralConstraint: SceneMdlPuppetRig.PlanarConstraint?
        if let chain = rig.planarConstraint, animation.legacyControls != nil,
           [chain.joint, chain.end].allSatisfy({ index in
               let bind = Self.matrix(fromColumnMajor: rig.bones[index].bindLocalMatrixColumnMajor)
               return animation.transformsByBone[index].allSatisfy {
                   Self.maxDifference(Self.matrix(from: $0), bind) <= 0.001
               }
           }) {
            neutralConstraint = chain
        } else {
            neutralConstraint = nil
        }
        let planarControls: SceneMdlPuppetAnimation.PlanarControls?
        if neutralConstraint != nil, case let .planar(tracks)? = animation.legacyControls {
            planarControls = tracks
        } else {
            planarControls = nil
        }
        for (boneIndex, track) in animation.transformsByBone.enumerated() {
            guard animation.frameCount >= 0, animation.frameCount < Int.max,
                  track.isEmpty == false,
                  track.count == animation.frameCount + 1 else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(0)
            }
            if let chain = neutralConstraint, boneIndex == chain.joint || boneIndex == chain.end {
                posesByBone.append([])
                continue
            }
            let isReference = animation.transformTrackStates[boneIndex] == .referenceCandidate
            if isReference && usesDenseBindReference {
                referenceBoneCount += 1
                posesByBone.append([])
                continue
            }
            let poses = track.map(Self.pose(from:))
            guard poses.allSatisfy({ $0 != nil }) else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(0)
            }
            let unwrapped = poses.compactMap { $0 }
            if isReference {
                let bind = Self.matrix(fromColumnMajor: rig.bones[boneIndex].bindLocalMatrixColumnMajor)
                guard rig.referenceLocalMatricesColumnMajor == nil,
                      unwrapped.allSatisfy({ pose in
                          let matrix = Self.matrix(from: pose)
                          return Self.isFinite(matrix) && Self.maxDifference(matrix, bind) <= 0.0001
                      }) else {
                    throw ScenePuppetAnimationEvaluationFailure.invalidReferenceTrack(boneIndex)
                }
                referenceBoneCount += 1
                posesByBone.append([])
            } else {
                let reference = unwrapped[0]
                if unwrapped.contains(where: Self.isAuthoredPose) {
                    authoredBones.insert(boneIndex)
                }
                if unwrapped.dropFirst().contains(where: {
                    Self.maxDifference($0, reference) > 0.0001
                }) {
                    drivenBones.insert(boneIndex)
                }
                posesByBone.append(unwrapped)
            }
        }
        var alphaVaries = false
        if let tracks = animation.alphaByBone {
            guard tracks.count == boneCount,
                  tracks.allSatisfy({ track in
                      track.count == animation.frameCount + 1
                          && track.allSatisfy { $0.isFinite && (0...1.0001).contains($0) }
                  }) else {
                throw ScenePuppetAnimationEvaluationFailure.invalidFrame(0)
            }
            alphaVaries = tracks.contains { track in
                track.dropFirst().contains { $0 != track[0] }
            }
        }
        return PreparedAnimation(
            posesByBone: posesByBone,
            lastFrame: animation.frameCount,
            drivenBones: drivenBones,
            authoredBones: authoredBones,
            referenceBoneCount: referenceBoneCount,
            alphaVaries: alphaVaries,
            hasAlphaContribution: animation.hasAlphaContribution,
            alphaByBone: animation.alphaByBone,
            morphVaries: animation.morphTargets.contains { target in
                target.weights.dropFirst().contains { $0 != target.weights[0] }
            },
            planarControls: planarControls,
            planarControlsVary: planarControls.map { tracks in
                tracks.goals.dropFirst().contains { $0 != tracks.goals[0] }
                    || tracks.guides.dropFirst().contains { $0 != tracks.guides[0] }
            } ?? false
        )
    }

    private static func validate(_ frameSample: FrameSample, lastFrame: Int) throws {
        guard frameSample.frameA >= 0, frameSample.frameA <= lastFrame,
              frameSample.frameB >= 0, frameSample.frameB <= lastFrame,
              frameSample.fraction.isFinite,
              frameSample.fraction >= 0,
              frameSample.fraction <= 1 else {
            throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frameSample.frameA)
        }
    }

    private static func sample(_ poses: [Pose], frameSample: FrameSample) throws -> Pose {
        try validate(frameSample, lastFrame: poses.count - 1)
        return try interpolate(poses, frameSample: frameSample)
    }

    private static func interpolate(_ poses: [Pose], frameSample: FrameSample) throws -> Pose {
        let a = poses[frameSample.frameA]
        let b = poses[frameSample.frameB]
        let t = frameSample.fraction
        let rotation = simd_normalize(simd_slerp(a.rotation, b.rotation, t))
        guard Self.isFinite(rotation.vector) else {
            throw ScenePuppetAnimationEvaluationFailure.invalidFrame(frameSample.frameA)
        }
        return Pose(
            translation: a.translation + (b.translation - a.translation) * t,
            rotation: rotation,
            scale: a.scale + (b.scale - a.scale) * t
        )
    }

    private static func opaqueClipIndex(
        boneIndex: Int,
        clips: [ScenePuppetAnimationSelection.Clip],
        frameSamples: [FrameSample?],
        preparedAnimationsByID: [Int: Result<PreparedAnimation, Error>]
    ) -> Int? {
        // A replacement (opaque) layer wins for a bone.  The authored layer
        // order is retained; later replacement layers do not silently replace
        // the first owner.  This is also the rule used when an autosorted
        // stack contains multiple replacement clips.
        for index in clips.indices {
            guard frameSamples[index] != nil,
                  clips[index].layer.additive == false,
                  let prepared = try? preparedAnimationsByID[clips[index].animation.id]?.get(),
                  prepared.authoredBones.contains(boneIndex) else { continue }
            return index
        }
        return nil
    }

    /// Static weight mixing is distinct from time interpolation. A shortest-
    /// hemisphere normalized linear quaternion mix supports authored extrapolation.
    /// Use a local delta on the right so bind * delta at weight 1 equals sample,
    /// including when bind and sample rotations do not commute.
    private static func applying(
        _ sampled: Pose, relativeTo reference: Pose, to current: Pose, weight: Double
    ) throws -> Pose {
        let w = Float(weight)
        guard weight.isFinite, weight >= 0, w.isFinite else {
            throw ScenePuppetAnimationEvaluationFailure.invalidBlend
        }
        if w == 0 { return current }
        var delta = (reference.rotation.inverse * sampled.rotation).vector
        if delta.w < 0 { delta = -delta }
        let identity = identityPose.rotation.vector
        let weighted = identity + (delta - identity) * w
        let normSquared = simd_length_squared(weighted)
        guard normSquared.isFinite, normSquared > 0 else {
            throw ScenePuppetAnimationEvaluationFailure.invalidBlend
        }
        let result = Pose(
            translation: current.translation + (sampled.translation - reference.translation) * w,
            rotation: simd_normalize(current.rotation * simd_quatf(vector: weighted / sqrt(normSquared))),
            scale: current.scale + (sampled.scale - reference.scale) * w
        )
        guard isFinite(result.translation), isFinite(result.rotation.vector), isFinite(result.scale) else {
            throw ScenePuppetAnimationEvaluationFailure.invalidBlend
        }
        return result
    }

    private static let identityPose = Pose(
        translation: .zero,
        rotation: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 0, 1)),
        scale: SIMD3(repeating: 1)
    )

    private static func isAuthoredPose(_ pose: Pose) -> Bool {
        maxDifference(pose, identityPose) > 0.0001
    }

    private func deformedPositions(
        localMatrices: [simd_float4x4]
    ) throws -> [SIMD2<Float>] {
        let skinMatrices = try skinMatrices(localMatrices: localMatrices)
        return try preparedVertices.indices.map { vertexIndex in
            let point = try skinnedVertex(at: vertexIndex, skinMatrices: skinMatrices).position
            return SIMD2(point.x, point.y)
        }
    }

    nonisolated struct SkinnedVertex {
        let position: SIMD3<Float>
        let linear: simd_float3x3
    }

    /// The four positive contributions keep their original image XY order.
    /// Only direct output requests the blended linear frame and validates Z.
    @inline(__always)
    func skinnedVertex(
        at vertexIndex: Int,
        skinMatrices: [simd_float4x4],
        includesLinear: Bool = false
    ) throws -> SkinnedVertex {
        let vertex = preparedVertices[vertexIndex]
        return try skinnedVertex(vertex, bindPoint: vertex.bindPoint, skinMatrices: skinMatrices,
                                 includesLinear: includesLinear)
    }

    @inline(__always)
    private func skinnedVertex(
        _ vertex: PreparedVertex, bindPoint: SIMD3<Float>,
        skinMatrices: [simd_float4x4], includesLinear: Bool = false
    ) throws -> SkinnedVertex {
        var point = SIMD3<Float>.zero
        var linear = simd_float3x3(columns: (.zero, .zero, .zero))
        let (bindX, bindY, bindZ) = (bindPoint.x, bindPoint.y, bindPoint.z)
        for influence in 0..<4 {
            let weight = vertex.normalizedWeights[influence]
            guard weight > 0 else { continue }
            let matrix = skinMatrices[Int(vertex.boneIndices[influence])]
            point += SIMD3(
                matrix[0].x * bindX + matrix[1].x * bindY
                    + matrix[2].x * bindZ + matrix[3].x,
                matrix[0].y * bindX + matrix[1].y * bindY
                    + matrix[2].y * bindZ + matrix[3].y,
                matrix[0].z * bindX + matrix[1].z * bindY
                    + matrix[2].z * bindZ + matrix[3].z
            ) * weight
            if includesLinear {
                linear.columns.0 += SIMD3(matrix[0].x, matrix[0].y, matrix[0].z) * weight
                linear.columns.1 += SIMD3(matrix[1].x, matrix[1].y, matrix[1].z) * weight
                linear.columns.2 += SIMD3(matrix[2].x, matrix[2].y, matrix[2].z) * weight
            }
        }
        // Preserve legacy image admission when only Z overflows.
        guard point.x.isFinite, point.y.isFinite else {
            throw ScenePuppetAnimationEvaluationFailure.invalidDeformedVertex
        }
        return SkinnedVertex(position: point, linear: linear)
    }

    private func skinMatrices(
        localMatrices: [simd_float4x4]
    ) throws -> [simd_float4x4] {
        var result = Array(
            repeating: matrix_identity_float4x4,
            count: rig.bones.count
        )
        try ScenePuppetSkinMatrixProjection.write(
            localMatrices: localMatrices,
            bones: rig.bones,
            inverseBindWorldMatrices: inverseBindWorldMatrices,
            into: &result
        )
        return result
    }

}
