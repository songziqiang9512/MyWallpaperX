import Foundation
import simd

/// Prepares immutable MDL, animation selections and pose evaluation data.
nonisolated enum ScenePuppetLayerLoad {
    /// Launch-time payload installed into any existing SceneScript owner for
    /// the same authored layer.  The rig reader remains the sole source of
    /// names, parent order, and bind-local matrices; no sample-specific
    /// routing is involved.
    nonisolated struct BoneConfiguration {
        let names: [String]
        let parentIndices: [Int32]
        let localMatrices: [Double]
        var impulseUnavailable: [UInt8] = []
    }

    /// A launch may retain this result by its existing mesh resource identity.
    /// No source layer's selected clips, mutable playback or raw Data live here.
    nonisolated struct PreparedAsset {
        let meshPath: String
        let mesh: SceneMdlPuppetMesh
        let attachments: [SceneMdlPuppetAttachment]
        fileprivate let rig: Result<SceneMdlPuppetRig, Error>
        fileprivate let animationSet: Result<SceneMdlPuppetAnimationSet?, Error>
        fileprivate let evaluator: Result<ScenePuppetAnimationEvaluator, Error>
        fileprivate let initialBones: BoneConfiguration?

        let singleAnimations: [SceneMdlPuppetAnimation]

        fileprivate init(meshPath: String, mesh: SceneMdlPuppetMesh,
                         attachments: [SceneMdlPuppetAttachment],
                         rig: Result<SceneMdlPuppetRig, Error>,
                         animationSet: Result<SceneMdlPuppetAnimationSet?, Error>,
                         evaluator: Result<ScenePuppetAnimationEvaluator, Error>,
                         initialBones: BoneConfiguration?) {
            self.meshPath = meshPath
            self.mesh = mesh
            self.attachments = attachments
            self.rig = rig
            self.animationSet = animationSet
            self.evaluator = evaluator
            self.initialBones = initialBones
            if case let .success(set?) = animationSet, case let .success(prepared) = evaluator {
                singleAnimations = set.animations.filter {
                    $0.isSingleCreationCandidate && prepared.hasPreparedAnimation(animationID: $0.id)
                }
            } else {
                singleAnimations = []
            }
        }
    }

    nonisolated enum AssetPreparation {
        case ready(PreparedAsset)
        case unavailable(allowsMissingMeshTextureProduct: Bool, message: String)
    }

    /// Opaque immutable configuration, prepared separately for an authored
    /// source and for each admitted creation template. An empty configuration
    /// never acquires the source layer's animation selection or script state.
    nonisolated struct PreparedPose {
        nonisolated enum PlaybackKind {
            case animation
            case reference
            case script

            var failurePrefix: String {
                switch self {
                case .animation: return "animation geometry rejected"
                case .reference, .script: return "script pose rejected"
                }
            }
        }

        nonisolated enum Geometry {
            case unavailable(allowsMissingMeshTextureProduct: Bool, message: String)
            case bind(PreparedAsset, fallbackMessage: String?)
            case evaluated(PreparedAsset, ScenePuppetAnimationSelection,
                           ScenePuppetAnimationEvaluator, PlaybackKind, fallbackMessage: String?)
        }

        let geometry: Geometry

        var availableSingleAnimations: [SceneMdlPuppetAnimation] {
            if case let .evaluated(asset, _, _, _, _) = geometry { return asset.singleAnimations }
            return []
        }
    }

    static func prepareAsset(
        meshPath: String,
        resourceView: SceneResourceView,
        authoredAnimationIDs: Set<Int> = [],
        cancellationCheck: () throws -> Void = {}
    ) throws -> AssetPreparation {
        try cancellationCheck()
        // Select one authored VFS entry, including hidden literal paths. An
        // absent package member may use loose content; a selected bad member
        // remains authoritative and never falls through after its read.
        guard !meshPath.hasPrefix("/") else {
            return .unavailable(allowsMissingMeshTextureProduct: false,
                message: "puppet mesh path rejected (\(meshPath))")
        }
        let relativePath = meshPath.replacingOccurrences(of: "\\", with: "/")
        let data: Data
        do {
            guard let handle = try resourceView.literalEntry(relativePath: relativePath) else {
                return .unavailable(allowsMissingMeshTextureProduct: true,
                    message: "puppet mesh unavailable (\(meshPath))")
            }
            data = try withoutActuallyEscaping(cancellationCheck) { check in
                try handle.readBytes(checkCancellation: check)
            }
        } catch let error as SceneResourceView.ReadError {
            switch error {
            case .sourceChanged, .invalidHandle: throw error
            case .missing:
                return .unavailable(allowsMissingMeshTextureProduct: true,
                    message: "puppet mesh unavailable (\(meshPath))")
            case .invalidPath, .symlinkEscape:
                return .unavailable(allowsMissingMeshTextureProduct: false,
                    message: "puppet mesh path rejected (\(meshPath))")
            case .unreadable, .fileTooLarge:
                return .unavailable(allowsMissingMeshTextureProduct: false,
                    message: "puppet mesh read failed (\(meshPath))")
            }
        }
        let mesh: SceneMdlPuppetMesh
        do {
            mesh = try SceneMdlPuppetMeshReader.read(data: data)
        } catch let error as SceneMdlPuppetMeshReadError {
            return .unavailable(allowsMissingMeshTextureProduct: false,
                message: "puppet mesh rejected: \(error.description) (\(meshPath))")
        } catch {
            return .unavailable(allowsMissingMeshTextureProduct: false,
                message: "puppet mesh rejected: unknown parse failure (\(meshPath))")
        }
        let attachments = (try? SceneMdlPuppetAttachmentReader.read(data: data)) ?? []
        let rig: Result<SceneMdlPuppetRig, Error> = Result {
            try SceneMdlPuppetRigReader.read(data: data, mesh: mesh)
        }
        let animationSet = Result {
            let controlLayout = try? rig.get()
            return try SceneMdlPuppetAnimationReader.read(data: data, imageMorphLayout: .init(
                vertexOffset: mesh.vertexDataOffset, stride: mesh.vertexStride,
                count: mesh.vertices.count), hasLegacyControlTracks: controlLayout?.hasLegacyControlTracks == true,
                planarGoalTrack: controlLayout?.planarConstraint?.goalTrackIndex)
        }
        let evaluator: Result<ScenePuppetAnimationEvaluator, Error> = Result {
            let source = try? animationSet.get()
            let animations = (source?.animations ?? []).filter {
                $0.isSingleCreationCandidate || authoredAnimationIDs.contains($0.id)
            }
            return try ScenePuppetAnimationEvaluator(mesh: mesh, rig: rig.get(),
                additiveAnimations: animations, optionalAnimationIDs: Set(animations.map(\.id)),
                morphVertexAddresses: source?.morphVertexAddresses)
        }
        let initialBones: BoneConfiguration?
        if case let .success(value) = rig {
            initialBones = initialBoneConfiguration(rig: value, referenceEvaluator: evaluator)
        } else {
            initialBones = nil
        }
        return .ready(.init(meshPath: meshPath, mesh: mesh, attachments: attachments,
            rig: rig, animationSet: animationSet, evaluator: evaluator,
            initialBones: initialBones))
    }

    static func boneConfiguration(
        for asset: PreparedAsset,
        layerID: Int? = nil
    ) -> BoneConfiguration? {
        if let layerID, case let .success(rig) = asset.rig {
            logPhysicsDiagnostics(rig: rig, layerID: layerID)
        }
        return asset.initialBones
    }

    private static func logPhysicsDiagnostics(rig: SceneMdlPuppetRig, layerID: Int) {
        for (index, bone) in rig.bones.enumerated() {
            if let diagnostic = bone.physicsDiagnostic {
#if DEBUG
                NSLog("MWX Puppet: layer=%d bone=%d fallback=authored-pose reason=%@",
                      layerID, index, diagnostic)
#endif
            }
        }
    }

    static func initialBoneConfiguration(
        rig: SceneMdlPuppetRig,
        referenceEvaluator: Result<ScenePuppetAnimationEvaluator, Error>?
    ) -> BoneConfiguration? {
        let localMatrices: [simd_float4x4]
        if rig.referenceLocalMatricesColumnMajor != nil {
            guard case let .success(evaluator)? = referenceEvaluator,
                  let neutralPose = try? evaluator.boneTransforms(
                      selection: .init(clips: [], composition: .layered), frameSamples: []
                  ) else { return nil }
            localMatrices = neutralPose.local
        } else {
            // Initial getters preserve the exact historical bind, including affine
            // shear and small determinants that are outside animation evaluation.
            localMatrices = rig.bones.map {
                ScenePuppetAnimationEvaluator.matrix(fromColumnMajor: $0.bindLocalMatrixColumnMajor)
            }
        }
        // Preserve the existing Float hierarchy validation, including the
        // finite world transform across parent chains. The VM receives only
        // locals and recomputes its world matrices using the actual placement.
        guard (try? ScenePuppetBoneTransformFrame(
            rig: rig, animatedLocalMatrices: localMatrices
        )) != nil else { return nil }
        let payload = Array<Double>(unsafeUninitializedCapacity: 16 * localMatrices.count) { buffer, count in
            var offset = 0
            for matrix in localMatrices {
                for column in 0..<4 {
                    let values = matrix[column]
                    for row in 0..<4 {
                        buffer.initializeElement(at: offset, to: Double(values[row]))
                        offset += 1
                    }
                }
            }
            count = offset
        }
        return BoneConfiguration(
            names: rig.bones.map(\.name),
            parentIndices: rig.bones.map { Int32($0.parentIndex) },
            localMatrices: payload,
            impulseUnavailable: rig.bones.map { $0.physicsDiagnostic == nil ? 0 : 1 }
        )
    }

    static func preparePose(
        for layer: SceneRenderDescriptor.Layer,
        asset preparation: AssetPreparation,
        mayReceiveScriptPose: Bool = false, usesDefaultConfiguration: Bool = false
    ) -> PreparedPose? {
        guard layer.puppetMeshPath != nil else { return nil }
        let animationLayers = usesDefaultConfiguration ? [] : layer.puppetAnimationLayers
        let hasScriptPose = !usesDefaultConfiguration && (layer.hasInlineScript || mayReceiveScriptPose)
        let asset: PreparedAsset
        switch preparation {
        case let .ready(value):
            asset = value
        case let .unavailable(allowsMissing, message):
            return .init(geometry: .unavailable(
                allowsMissingMeshTextureProduct: allowsMissing, message: message))
        }
        if case let .success(rig) = asset.rig, let diagnostic = rig.referencePoseDiagnostic {
#if DEBUG
            NSLog("MWX Puppet: layer=%d fallback=bind-pose reason=%@", layer.id, diagnostic)
#endif
        }
        var fallbackMessage: String?
        var needsReferenceOnlyPlayback = false
        let hasPreparedReference: Bool
        if case let .success(rig) = asset.rig,
           rig.referenceLocalMatricesColumnMajor != nil,
           case .success = asset.evaluator {
            hasPreparedReference = true
        } else {
            hasPreparedReference = false
        }
        if !animationLayers.isEmpty {
            do {
                _ = try asset.rig.get()
                switch asset.animationSet {
                case .success(nil):
                    fallbackMessage = "animation rejected: version-matched MDLA is absent"
                    needsReferenceOnlyPlayback = hasPreparedReference
                case let .failure(failure):
                    throw failure
                case let .success(animationSet?):
                    switch ScenePuppetAnimationSelector.select(
                        layers: animationLayers, animationSet: animationSet, includeStaticHidden: true
                    ) {
                    case let .success(selection?):
                        return evaluatedPose(asset: asset, selection: selection, kind: .animation)
                    case .success(nil):
                        fallbackMessage = "animation inactive: no visible layer"
                        if case let .success(rig) = asset.rig {
                            needsReferenceOnlyPlayback = rig.referenceLocalMatricesColumnMajor != nil
                        }
                    case let .failure(failure):
                        fallbackMessage = "animation rejected: \(failure.description)"
                        needsReferenceOnlyPlayback = hasPreparedReference
                    }
                }
            } catch let failure as SceneMdlPuppetRigReadError {
                fallbackMessage = "animation rig rejected: \(failure.description)"
            } catch let failure as SceneMdlPuppetAnimationReadError {
                fallbackMessage = "animation data rejected: \(failure.description)"
                needsReferenceOnlyPlayback = hasPreparedReference
            } catch {
                fallbackMessage = "animation rejected: unknown parse failure"
            }
        }
        // Empty instances retain no authored clips; prepared Single resources
        // still need the original animated geometry before a later script birth.
        if animationLayers.isEmpty || needsReferenceOnlyPlayback,
           case let .success(rig) = asset.rig,
           hasScriptPose || rig.referenceLocalMatricesColumnMajor != nil || !asset.singleAnimations.isEmpty {
            return evaluatedPose(asset: asset,
                selection: .init(clips: [], composition: .layered),
                kind: rig.referenceLocalMatricesColumnMajor != nil ? .reference
                    : (hasScriptPose ? .script : .animation),
                fallbackMessage: fallbackMessage)
        }
        return .init(geometry: .bind(asset, fallbackMessage: fallbackMessage))
    }

    private static func evaluatedPose(
        asset: PreparedAsset,
        selection: ScenePuppetAnimationSelection,
        kind: PreparedPose.PlaybackKind,
        fallbackMessage: String? = nil
    ) -> PreparedPose {
        do {
            var selection = selection
            let evaluator = try asset.evaluator.get()
            let requiredIDs = Set(selection.clips.filter {
                $0.layer.additive == false
                    && ($0.layer.visible != false || $0.layer.visibilityBinding != nil)
            }.map { $0.animation.id })
            for id in requiredIDs { try evaluator.requirePreparedAnimation(animationID: id) }
            let clips = selection.clips.filter {
                evaluator.hasPreparedAnimation(animationID: $0.animation.id)
            }
            let unavailable = selection.clips.filter {
                !evaluator.hasPreparedAnimation(animationID: $0.animation.id)
            }
            let unavailableMessage = unavailable.isEmpty ? fallbackMessage :
                (fallbackMessage.map { $0 + "; " } ?? "") + "additive/optional animation unavailable: "
                + unavailable.map { "slot=\($0.layer.id.map(String.init) ?? "unknown") clip=\($0.animation.id)" }
                    .joined(separator: ", ")
            if !selection.clips.isEmpty && clips.isEmpty {
                let message = "animation unavailable: no prepared layer"
                if case let .success(referenceEvaluator) = asset.evaluator,
                   case let .success(rig) = asset.rig,
                   rig.referenceLocalMatricesColumnMajor != nil {
                    return .init(geometry: .evaluated(asset,
                        .init(clips: [], composition: .layered), referenceEvaluator,
                        .reference, fallbackMessage: message))
                }
                return .init(geometry: .bind(asset, fallbackMessage: message))
            }
            selection = .init(clips: clips, composition: clips.count == 1
                && clips[0].layer.additive == false ? .singleAbsolute : .layered)
            var poseMessage = unavailableMessage
            if clips.contains(where: { $0.animation.hasAuxiliaryScalarTrack && $0.animation.morphTargets.isEmpty }) {
                poseMessage = (poseMessage.map { $0 + "; " } ?? "")
                    + "skeletal playback only: pre-bounds morph curves unavailable"
            }
            if clips.contains(where: { $0.animation.hasPostBoundsScalarTrack }) {
                poseMessage = (poseMessage.map { $0 + "; " } ?? "")
                    + "post-bounds scalar channel unavailable"
            }
            if clips.contains(where: { $0.animation.legacyControls != nil
                && ($0.layer.additive != true || !evaluator.hasPreparedPlanarControls(animationID: $0.animation.id)) }) {
                poseMessage = (poseMessage.map { $0 + "; " } ?? "") + "legacy Puppet constraints partially unavailable"
            }
            return .init(geometry: .evaluated(asset, selection, evaluator, kind,
                fallbackMessage: poseMessage))
        } catch let failure as ScenePuppetAnimationEvaluationFailure {
            let message = (fallbackMessage.map { $0 + "; " } ?? "")
                + "\(kind.failurePrefix): \(failure.description)"
            if case .unqualifiedLegacyConstraint = failure, case let .success(evaluator) = asset.evaluator {
                return .init(geometry: .evaluated(asset, .init(clips: [], composition: .layered),
                    evaluator, .reference, fallbackMessage: message))
            }
            return .init(geometry: .bind(asset,
                fallbackMessage: message))
        } catch {
            return .init(geometry: .bind(asset, fallbackMessage:
                (fallbackMessage.map { $0 + "; " } ?? "")
                    + "\(kind.failurePrefix): \(error)"))
        }
    }

}
