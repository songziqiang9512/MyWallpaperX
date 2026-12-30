import Foundation
import simd
import Darwin

// Peripheral immutable DTOs only. MDL parsing, pose preparation, evaluation,
// playback inputs and animation metadata are production sources.
struct SceneRenderDescriptor {
    struct Layer {
        let id: Int
        let puppetMeshPath: String?
        let puppetAnimationLayers: [ScenePuppetAnimationLayer]
        let hasInlineScript: Bool
        let renderSizeWH: [Float]? = [100, 80]
    }
    let layers: [Layer]
}
enum SceneDynamicTarget: Hashable {
    case scriptInstanceProperty(layerID: Int, path: [String])
}
enum SceneDynamicValue { case bool(Bool), scalar(Double) }
enum SceneDynamicSource { case authored, userProperty, timeline, sceneScript }
struct SceneDynamicResolvedValue {
    let value: SceneDynamicValue
    var source: SceneDynamicSource = .authored
}
struct SceneDynamicSnapshot {
    let frameIndex: UInt64
    let values: [SceneDynamicTarget: SceneDynamicResolvedValue]
    subscript(target: SceneDynamicTarget) -> SceneDynamicResolvedValue? { values[target] }
}
struct SceneScriptPuppetBoneMutation {
    enum Operation { case matrix([Double]), impulse(SIMD3<Double>) }
    let layerID: Int
    let boneIndex: Int
    let operation: Operation
}

private func sourceLayer(_ id: Int, mesh: String, animated: Bool = false,
                         script: Bool = false, animationID: Int = 101,
                         clipRate: Double = 1) -> SceneRenderDescriptor.Layer {
    let clip = ScenePuppetAnimationLayer(id: 7, animationID: animationID, name: "owned",
        additive: false, blend: 1, blendIn: false, blendOut: false,
        blendTime: 0, rate: clipRate, visible: true, visibilityBinding: nil)
    return .init(id: id, puppetMeshPath: mesh,
        puppetAnimationLayers: animated ? [clip] : [], hasInlineScript: script)
}

private func describe(_ pose: ScenePuppetLayerLoad.PreparedPose?) throws -> [String: Any] {
    guard let pose else { return ["kind": "none"] }
    switch pose.geometry {
    case let .unavailable(allowsTexture, message):
        return ["kind": "unavailable", "allowsTexture": allowsTexture, "message": message]
    case let .bind(_, fallback):
        return ["kind": "bind", "fallback": fallback ?? "", "animationIDs": []]
    case let .evaluated(_, selection, evaluator, kind, fallback):
        let kindName: String
        switch kind {
        case .animation: kindName = "animation"
        case .reference: kindName = "reference"
        case .script: kindName = "script"
        }
        let neutral = try evaluator.boneTransforms(
            selection: .init(clips: [], composition: .layered), frameSamples: [])
        let samples = selection.clips.map { _ in
            ScenePuppetAnimationEvaluator.FrameSample(frameA: 1, frameB: 1)
        }
        let sampled = try evaluator.boneTransforms(selection: selection, frameSamples: samples)
        let points = try evaluator.deformedPositions(selection: selection, frameSamples: samples)
        return ["kind": kindName, "animationIDs": selection.clips.map { $0.animation.id },
            "fallback": fallback ?? "",
            "neutralRootX": neutral.local[0].columns.3.x,
            "sampledRootX": sampled.local[0].columns.3.x,
            "localTranslations": sampled.local.map {
                [$0.columns.3.x, $0.columns.3.y, $0.columns.3.z] },
            "worldTranslations": sampled.world.map {
                [$0.columns.3.x, $0.columns.3.y, $0.columns.3.z] },
            "points": points.map { [$0.x, $0.y] }]
    }
}

private func bones(_ asset: ScenePuppetLayerLoad.AssetPreparation) -> [String: Any] {
    guard case let .ready(asset) = asset,
          let configuration = ScenePuppetLayerLoad.boneConfiguration(for: asset) else {
        return ["available": false]
    }
    let parents = configuration.parentIndices.map(Int.init)
    let rows = parents.indices.map { index -> SceneMdlPuppetRig.Bone in
        let values = configuration.localMatrices[index*16..<(index+1)*16].map(Float.init)
        return .init(name: configuration.names[index], parentIndex: parents[index], bindLocalMatrixColumnMajor: values)
    }
    let matrices = rows.map { ScenePuppetAnimationEvaluator.matrix(fromColumnMajor: $0.bindLocalMatrixColumnMajor) }
    // Rebuild the expected script-visible world from the same flat locals
    // that the VM now consumes, not from an unused product cache.
    guard let frame = try? ScenePuppetBoneTransformFrame(rig: .init(bones: rows, vertexWeights: []),
                                                        animatedLocalMatrices: matrices) else {
        return ["available": false, "invalidPublishedWorld": true]
    }
    let actualWorld = frame.worldMatrices.flatMap { matrix in
        (0..<4).flatMap { column in (0..<4).map { row in Double(matrix[column][row]) } }
    }
    return ["available": true, "names": configuration.names, "parents": parents,
            "local": configuration.localMatrices, "world": actualWorld]
}

private func failure(_ preparation: ScenePuppetLayerLoad.AssetPreparation) -> [String: Any] {
    switch preparation {
    case .ready: return ["kind": "ready"]
    case let .unavailable(allowsTexture, message):
        return ["kind": "unavailable", "allowsTexture": allowsTexture, "message": message]
    }
}

@main
private enum ScenePuppetPreparationCases {
    private enum ProbeStop: Error { case stopped }

    private static func isOpen(_ target: URL) -> Bool {
        let expected = target.resolvingSymlinksInPath().standardizedFileURL.path
        for descriptor: Int32 in 0..<512 {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(descriptor, F_GETPATH, &path) == 0,
               URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().standardizedFileURL.path == expected {
                return true
            }
        }
        return false
    }

    private static func resourceReadChecks(_ root: URL) throws -> [String: Bool] {
        let package = root.appendingPathComponent("lookup-primary")
        let loose = root.appendingPathComponent("lookup-loose")
        try FileManager.default.createDirectory(at: package.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true)
        let original = try Data(contentsOf: root.appendingPathComponent("shared.mdl"))
        let target = package.appendingPathComponent("selected.mdl")
        try original.write(to: target)
        try original.write(to: package.appendingPathComponent(".hidden/rig.mdl"))
        try original.write(to: package.appendingPathComponent("renamed..rig.mdl"))
        try Data("bad mesh".utf8).write(to: package.appendingPathComponent("bad.mdl"))
        try original.write(to: loose.appendingPathComponent("bad.mdl"))
        try original.write(to: loose.appendingPathComponent("lower-only.mdl"))
        try FileManager.default.createDirectory(at: package.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let view = SceneResourceView(projectRootURL: loose, packageRootURL: package, stockAssetsRootURL: nil)
        var checks: [String: Bool] = [:]
        let hidden = try ScenePuppetLayerLoad.prepareAsset(meshPath: ".hidden/rig.mdl", resourceView: view)
        checks["hiddenExactPrimaryEntryRemainsReadable"] = failure(hidden)["kind"] as? String == "ready"
        let equivalent = try ScenePuppetLayerLoad.prepareAsset(meshPath: "./.hidden//rig.mdl", resourceView: view)
        checks["safeDotAndSeparatorVariantKeepsExactFile"] = failure(equivalent)["kind"] as? String == "ready"
        let dottedName = try ScenePuppetLayerLoad.prepareAsset(meshPath: "renamed..rig.mdl", resourceView: view)
        checks["dotsInsideFilenameAreNotTraversal"] = failure(dottedName)["kind"] as? String == "ready"
        let containedParent = try ScenePuppetLayerLoad.prepareAsset(meshPath: "nested/../selected.mdl", resourceView: view)
        checks["containedParentUsesTheActualEntry"] = failure(containedParent)["kind"] as? String == "ready"
        for path in ["../shared.mdl", "nested/../../shared.mdl", "/shared.mdl", "selected.mdl\0other"] {
            let rejected = try ScenePuppetLayerLoad.prepareAsset(meshPath: path, resourceView: view)
            checks["pathComponentsRemainRejected:" + path] = failure(rejected)["allowsTexture"] as? Bool == false
        }
        let bad = try ScenePuppetLayerLoad.prepareAsset(meshPath: "bad.mdl", resourceView: view)
        checks["badPrimaryDoesNotSelectHealthyLowerRoot"] = failure(bad)["allowsTexture"] as? Bool == false
        let missing = try ScenePuppetLayerLoad.prepareAsset(meshPath: "lower-only.mdl", resourceView: view)
        checks["missingPrimaryUsesHealthyLooseEntry"] = failure(missing)["kind"] as? String == "ready"
        let absent = try ScenePuppetLayerLoad.prepareAsset(meshPath: "absent.mdl", resourceView: view)
        checks["missingInEveryAuthorRootKeepsTextureFallback"] = failure(absent)["allowsTexture"] as? Bool == true
        let stock = root.appendingPathComponent("lookup-stock")
        try FileManager.default.createDirectory(at: stock, withIntermediateDirectories: true)
        try original.write(to: stock.appendingPathComponent("stock-only.mdl"))
        try Data("bad loose mesh".utf8).write(to: loose.appendingPathComponent("packaged.mdl"))
        let mounted = SceneResourceView(
            projectRoot: .init(source: .loose, url: loose),
            packageRoot: try .package(openedPackage: ScenePkgReader().openPackage(
                packageURL: root.appendingPathComponent("puppet-sources.pkg"))),
            stockRoot: .init(source: .stock, url: stock))
        for path in ["packaged.mdl", ".hidden/rig.mdl", "./.hidden//rig.mdl", "lower-only.mdl"] {
            let asset = try ScenePuppetLayerLoad.prepareAsset(meshPath: path, resourceView: mounted)
            checks["mountedPackageOrLooseIsPrepared:" + path] = failure(asset)["kind"] as? String == "ready"
        }
        let selectedBad = try ScenePuppetLayerLoad.prepareAsset(meshPath: "bad.mdl", resourceView: mounted)
        checks["selectedBadPackageNeverUsesHealthyLoose"] = failure(selectedBad)["allowsTexture"] as? Bool == false
        let directory = try ScenePuppetLayerLoad.prepareAsset(meshPath: "folder.mdl/", resourceView: mounted)
        checks["explicitPackageDirectoryIsNotAMesh"] = failure(directory)["allowsTexture"] as? Bool == false
        let stockOnly = try ScenePuppetLayerLoad.prepareAsset(meshPath: "stock-only.mdl", resourceView: mounted)
        checks["authorOnlySelectionDoesNotAcquireStockMesh"] = failure(stockOnly)["allowsTexture"] as? Bool == true
        var changed = false
        let descriptor = SceneRenderDescriptor(layers: [sourceLayer(801, mesh: "selected.mdl", animated: true)])
        do {
            _ = try ScenePreparedPuppetResources.prepare(descriptor: descriptor, resourceView: view,
                cancellationCheck: {
                    if !changed, isOpen(target) {
                        try original.dropLast().write(to: target, options: .atomic)
                        changed = true
                    }
                })
            checks["sourceChangeEscapesPreparedResourceOwner"] = false
        } catch SceneResourceView.ReadError.sourceChanged {
            checks["sourceChangeEscapesPreparedResourceOwner"] = changed
        }
        try original.write(to: target, options: .atomic)
        var stopped = false
        do {
            _ = try ScenePreparedPuppetResources.prepare(descriptor: descriptor, resourceView: view,
                cancellationCheck: {
                    if isOpen(target) { stopped = true; throw ProbeStop.stopped }
                })
            checks["nonReadCancellationEscapesOpenedRead"] = false
        } catch ProbeStop.stopped {
            checks["nonReadCancellationEscapesOpenedRead"] = stopped
        }
        let recovered = try ScenePreparedPuppetResources.prepare(descriptor: descriptor, resourceView: view,
            cancellationCheck: {})
        checks["failedReadDoesNotPoisonNextPreparedResource"] = recovered.assetsByMeshPath.count == 1
            && recovered.posesByLayerID[801] != nil
        return checks
    }

    private static func optionalHiddenChecks(
        _ preparation: ScenePuppetLayerLoad.AssetPreparation
    ) throws -> [String: Any] {
        guard case let .ready(base) = preparation,
              let set = try base.animationSet.get(), let good = set.animations.first else {
            throw ProbeStop.stopped
        }
        let bad = SceneMdlPuppetAnimation(id: 202, name: "broken-optional", mode: "loop",
            framesPerSecond: 1, frameCount: 1, transformsByBone: [])
        let alpha = SceneMdlPuppetAnimation(id: 203, name: "hidden-alpha", mode: good.mode,
            framesPerSecond: good.framesPerSecond, frameCount: good.frameCount,
            transformsByBone: good.transformsByBone,
            alphaByBone: good.transformsByBone.map { $0.map { _ in Float(0.25) } })
        let auxiliary = SceneMdlPuppetAnimation(id: 204, name: "hidden-scalar", mode: good.mode,
            framesPerSecond: good.framesPerSecond, frameCount: good.frameCount,
            transformsByBone: good.transformsByBone, hasAuxiliaryScalarTrack: true)
        let prepared = ScenePuppetLayerLoad.AssetPreparation.ready(.init(
            meshPath: base.meshPath, mesh: base.mesh, attachments: base.attachments,
            rig: base.rig, animationSet: .success(.init(boneCount: set.boneCount,
                animations: [good, bad, alpha, auxiliary])),
            evaluator: Result { try ScenePuppetAnimationEvaluator(mesh: base.mesh, rig: base.rig.get(),
                additiveAnimations: [good, bad, alpha, auxiliary],
                optionalAnimationIDs: [101, 202, 203, 204]) }, initialBones: base.initialBones))
        func slot(_ id: Int, resource: Int = 101, visible: Bool = false,
                  script: Bool = false) -> ScenePuppetAnimationLayer {
            .init(id: id, animationID: resource, name: "slot-\(id)", additive: false,
                blend: 1, blendIn: false, blendOut: false, blendTime: 0, rate: 1,
                visible: visible, visibilityBinding: nil, hasVisibilityScript: script)
        }
        func layer(_ clips: [ScenePuppetAnimationLayer]) -> SceneRenderDescriptor.Layer {
            .init(id: 71, puppetMeshPath: base.meshPath, puppetAnimationLayers: clips,
                hasInlineScript: false)
        }
        let active = slot(10, visible: true), broken = slot(6, resource: 202)
        let authored = [broken, slot(7, script: true), slot(8), slot(9, resource: 203)]
        let hiddenLayer = layer(authored)
        guard let pose = ScenePuppetLayerLoad.preparePose(for: hiddenLayer, asset: prepared),
              case let .evaluated(_, selection, evaluator, _, _) = pose.geometry else {
            throw ProbeStop.stopped
        }
        let runtime = ScenePuppetAnimationPlaybackRuntime()
        try runtime.register(layerID: 71, selection: selection, authoredLayers: authored).get()
        let first = runtime.advance(frameIndex: 0, sceneTime: 0,
            dynamicValues: .init(frameIndex: 0, values: [:]))
        let identity = first.animationSnapshots[0].identity
        try runtime.apply([.init(identity: identity, action: .setFrame(0.5),
            callbackEpoch: 1, ordinal: 0)], frameIndex: 0).get()
        let frame = runtime.advance(frameIndex: 1, sceneTime: 1,
            dynamicValues: .init(frameIndex: 1, values: [:]))
        let samples = frame[71]!.samples
        let neutral = try evaluator.boneTransforms(selection: selection, frameSamples: samples)
        var coverage = [Float](repeating: 0, count: base.mesh.vertices.count)
        var scratch = [Float](repeating: 0, count: set.boneCount)
        try evaluator.writeVertexCoverages(selection: selection, frameSamples: samples,
            into: &coverage, boneScratch: &scratch)
        let positions = try evaluator.deformedPositions(selection: selection, frameSamples: samples)
        func neutralGeometry(_ pose: ScenePuppetLayerLoad.PreparedPose?) throws -> [String: Any] {
            guard let pose else { throw ProbeStop.stopped }
            var description = try describe(pose)
            var points = base.mesh.vertices.map { SIMD2($0.x, $0.y) }
            var alpha = [Float](repeating: 1, count: base.mesh.vertices.count)
            if case let .evaluated(_, clips, evaluator, _, _) = pose.geometry {
                let samples = [ScenePuppetAnimationEvaluator.FrameSample?](
                    repeating: nil, count: clips.clips.count)
                points = try evaluator.deformedPositions(selection: clips, frameSamples: samples)
                try evaluator.writeVertexCoverages(selection: clips, frameSamples: samples,
                    into: &alpha, boneScratch: &scratch)
            }
            description["points"] = points.map { [$0.x, $0.y] }
            description["coverage"] = alpha
            return description
        }
        let defaultGeometry = try neutralGeometry(ScenePuppetLayerLoad.preparePose(for: hiddenLayer,
            asset: prepared, usesDefaultConfiguration: true))
        return ["activeWithBadOptional": try describe(ScenePuppetLayerLoad.preparePose(
                    for: layer([active, broken]), asset: prepared)),
            "badRequired": try describe(ScenePuppetLayerLoad.preparePose(
                    for: layer([active, slot(6, resource: 202, visible: true)]), asset: prepared)),
            "badOnly": try neutralGeometry(ScenePuppetLayerLoad.preparePose(
                    for: layer([broken]), asset: prepared)),
            "auxiliaryWithActive": try describe(ScenePuppetLayerLoad.preparePose(
                    for: layer([active, slot(11, resource: 204)]), asset: prepared)),
            "default": defaultGeometry,
            "points": positions.map { [$0.x, $0.y] },
            "defaultPoints": defaultGeometry["points"]!,
            "defaultCoverage": defaultGeometry["coverage"]!,
            "animationIDs": frame.animationSnapshots.map(\.animationID),
            "slotIDs": frame.animationSnapshots.compactMap { $0.identity.animationLayerID },
            "slotIndices": frame.animationSnapshots.compactMap { $0.identity.animationLayerIndex },
            "visible": frame.animationSnapshots.map(\.visible),
            "currentFrames": frame.animationSnapshots.map(\.currentFrame),
            "nilSamples": samples.allSatisfy { $0 == nil },
            "neutralRootX": neutral.local[0].columns.3.x, "coverage": coverage]
    }

    private static func localAdditiveChecks(
        _ preparation: ScenePuppetLayerLoad.AssetPreparation
    ) throws -> [String: Any] {
        guard case let .ready(base) = preparation,
              let set = try base.animationSet.get(), set.animations.count == 4 else {
            throw ProbeStop.stopped
        }
        let ids = set.animations.map(\.id)
        func slot(_ id: Int, resource: Int, additive: Bool, visible: Bool = true,
                  script: Bool = false) -> ScenePuppetAnimationLayer {
            .init(id: id, animationID: resource, name: "authored-slot-\(id)", additive: additive,
                blend: 1, blendIn: false, blendOut: false, blendTime: 0, rate: 1,
                visible: visible, visibilityBinding: nil, hasVisibilityScript: script)
        }
        func layer(_ slots: [ScenePuppetAnimationLayer]) -> SceneRenderDescriptor.Layer {
            .init(id: 72, puppetMeshPath: base.meshPath, puppetAnimationLayers: slots,
                  hasInlineScript: false)
        }
        func pose(_ slots: [ScenePuppetAnimationLayer]) -> ScenePuppetLayerLoad.PreparedPose? {
            ScenePuppetLayerLoad.preparePose(for: layer(slots), asset: preparation)
        }
        func motion(_ slots: [ScenePuppetAnimationLayer]) throws -> [String: Any] {
            let preparedPose = pose(slots)
            guard let prepared = preparedPose,
                  case let .evaluated(_, selection, evaluator, _, fallback) = prepared.geometry else {
                return try describe(preparedPose)
            }
            let runtime = ScenePuppetAnimationPlaybackRuntime()
            try runtime.register(layerID: 72, selection: selection, authoredLayers: slots).get()
            var rootXs: [Float] = [], lastPoints: [SIMD2<Float>] = []
            var last: ScenePuppetAnimationPlaybackRuntime.FrameSnapshot?
            for (index, time) in [0.0, 0.25, 0.75].enumerated() {
                let frame = runtime.advance(frameIndex: UInt64(index), sceneTime: time,
                    dynamicValues: .init(frameIndex: UInt64(index), values: [:]))
                guard let sampled = frame[72] else { throw ProbeStop.stopped }
                let matrices = try evaluator.boneTransforms(selection: selection,
                    frameSamples: sampled.samples, blends: sampled.blends)
                rootXs.append(matrices.local[0].columns.3.x)
                lastPoints = try evaluator.deformedPositions(selection: selection,
                    frameSamples: sampled.samples)
                last = frame
            }
            guard let last else { throw ProbeStop.stopped }
            return ["kind": "animation", "animationIDs": last.animationSnapshots.map(\.animationID),
                "slotIDs": last.animationSnapshots.compactMap { $0.identity.animationLayerID },
                "slotIndices": last.animationSnapshots.compactMap { $0.identity.animationLayerIndex },
                "visible": last.animationSnapshots.map(\.visible),
                "currentFrames": last.animationSnapshots.map(\.currentFrame),
                "preparedIDs": ids.filter { evaluator.hasPreparedAnimation(animationID: $0) },
                "rootXs": rootXs, "lastPoints": lastPoints.map { [$0.x, $0.y] },
                "fallback": fallback ?? ""]
        }
        let active = slot(81, resource: ids[0], additive: false)
        let reference = slot(912, resource: ids[1], additive: true)
        let scalar = slot(923, resource: ids[2], additive: true)
        let tail = slot(84, resource: ids[3], additive: true)
        let authored = [active, reference, scalar, tail]
        return ["partial": try motion(authored), "healthyOnly": try motion([active, tail]),
            "opaqueReference": try describe(pose([
                slot(912, resource: ids[1], additive: false), tail])),
            "opaqueScalar": try describe(pose([
                active, slot(923, resource: ids[2], additive: false)])),
            "missingID": try describe(pose([active, slot(99, resource: 999999, additive: true)])),
            "scalarOnly": try describe(pose([scalar])),
            "hidden": try motion([active,
                slot(923, resource: ids[2], additive: true, visible: false),
                slot(84, resource: ids[3], additive: true, visible: false, script: true)]),
            "default": try describe(ScenePuppetLayerLoad.preparePose(for: layer(authored),
                asset: preparation, usesDefaultConfiguration: true))]
    }

    private static func layeredCurveMotion(
        mesh: String,
        view: SceneResourceView,
        reverseAdditives: Bool = false
    ) throws -> [String: Any] {
        let ids = [510, 520, 530, 540]
        let blends = [0.5, 1, 0.75, 0.25]
        let slots = (reverseAdditives ? [0, 1, 3, 2] : [0, 1, 2, 3]).map { index in
            ScenePuppetAnimationLayer(id: 71 + index, animationID: ids[index], name: "Slot \(index)",
                additive: index >= 2, blend: blends[index], blendIn: false, blendOut: false,
                blendTime: 0, rate: 1, visible: true, visibilityBinding: nil)
        }
        let layer = SceneRenderDescriptor.Layer(id: 75, puppetMeshPath: mesh,
            puppetAnimationLayers: slots, hasInlineScript: false)
        let prepared = try ScenePreparedPuppetResources.prepare(descriptor: .init(layers: [layer]),
            resourceView: view, cancellationCheck: {})
        guard let pose = prepared.posesByLayerID[layer.id],
              case let .evaluated(_, selection, evaluator, _, fallback) = pose.geometry else {
            return try describe(prepared.posesByLayerID[layer.id])
        }
        let runtime = ScenePuppetAnimationPlaybackRuntime()
        try runtime.register(layerID: layer.id, selection: selection, authoredLayers: slots).get()
        var matrices: [[[Float]]] = [], rootXs: [Float] = []
        var points: [[Float]] = [], animationIDs: [Int] = [], slotIndices: [Int] = []
        for (index, time) in [0.0, 0.25, 0.75].enumerated() {
            let frame = runtime.advance(frameIndex: UInt64(index), sceneTime: time,
                dynamicValues: .init(frameIndex: UInt64(index), values: [:]))
            guard let sampled = frame[layer.id] else { throw ProbeStop.stopped }
            let pose = try evaluator.boneTransforms(selection: selection,
                frameSamples: sampled.samples, blends: sampled.blends)
            rootXs.append(pose.local[0].columns.3.x)
            matrices.append(pose.local.map { matrix in
                (0..<4).flatMap { column in (0..<4).map { matrix[column][$0] } }
            })
            points = try evaluator.deformedPositions(selection: selection, frameSamples: sampled.samples)
                .map { [$0.x, $0.y] }
            animationIDs = frame.animationSnapshots.map(\.animationID)
            slotIndices = frame.animationSnapshots.compactMap { $0.identity.animationLayerIndex }
        }
        return ["animationIDs": animationIDs, "slots": slotIndices, "fallback": fallback ?? "",
            "rootXs": rootXs, "matrices": matrices, "points": points]
    }

    private static func coldSingleChecks(_ root: URL, view: SceneResourceView) throws -> [String: Any] {
        let path = "cold-single.mdl"
        let plain = sourceLayer(810, mesh: path)
        let prepared = try ScenePreparedPuppetResources.prepare(descriptor: .init(layers: [plain]),
            resourceView: view, cancellationCheck: {})
        guard case let .ready(asset)? = prepared.assetsByMeshPath[path],
              let plainPose = prepared.posesByLayerID[810],
              case let .evaluated(_, empty, evaluator, _, _) = plainPose.geometry else {
            throw ProbeStop.stopped
        }
        let required = sourceLayer(811, mesh: path, animated: true, animationID: 739)
        let before = try describe(plainPose)
        let selected = ScenePuppetLayerLoad.preparePose(for: required, asset: .ready(asset))
        let runtime = ScenePuppetAnimationPlaybackRuntime()
        try runtime.register(layerID: 810, selection: empty, authoredLayers: [],
            availableSingleAnimations: plainPose.availableSingleAnimations).get()
        let metadata = runtime.singleAnimationSource(layerID: 810, name: "Owned actual Single")
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        let after = try describe(ScenePuppetLayerLoad.preparePose(for: required, asset: .ready(asset)))
        let defaultPose = try describe(ScenePuppetLayerLoad.preparePose(for: required,
            asset: .ready(asset), usesDefaultConfiguration: true))

        let loopPath = "cold-loop-demand.mdl"
        let loop = sourceLayer(822, mesh: loopPath, animated: true, animationID: 909)
        let skeletal = sourceLayer(823, mesh: loopPath, animated: true, animationID: 741)
        let scalar = sourceLayer(824, mesh: loopPath, animated: true, animationID: 740)
        let loopPrepared = try ScenePreparedPuppetResources.prepare(descriptor: .init(layers: [
            sourceLayer(821, mesh: loopPath), loop, skeletal, scalar]), resourceView: view, cancellationCheck: {})
        guard case let .ready(loopAsset)? = loopPrepared.assetsByMeshPath[loopPath],
              case let .success(loopEvaluator) = loopAsset.evaluator,
              let skeletalPose = loopPrepared.posesByLayerID[skeletal.id],
              case let .evaluated(_, skeletalSelection, _, _, _) = skeletalPose.geometry else {
            throw ProbeStop.stopped
        }
        try runtime.register(layerID: skeletal.id, selection: skeletalSelection,
            authoredLayers: skeletal.puppetAnimationLayers,
            availableSingleAnimations: skeletalPose.availableSingleAnimations).get()
        var skeletalSingle = try describe(skeletalPose)
        skeletalSingle["availableSingleIDs"] = skeletalPose.availableSingleAnimations.map(\.id)
        skeletalSingle["runtimeCreationMetadata"] = runtime.singleAnimationSource(
            layerID: skeletal.id, name: "Skeletal Single") != nil
        return ["assetCount": prepared.assetsByMeshPath.count,
            "fileExists": FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
            "availableSingleIDs": plainPose.availableSingleAnimations.map(\.id),
            "unrequestedLoopPrepared": evaluator.hasPreparedAnimation(animationID: 909),
            "unrequestedScalarSinglePrepared": evaluator.hasPreparedAnimation(animationID: 740),
            "unrequestedSkeletalSinglePrepared": evaluator.hasPreparedAnimation(animationID: 741),
            "skeletalSingle": skeletalSingle,
            "scalarSingle": try describe(loopPrepared.posesByLayerID[scalar.id]),
            "metadata": metadata.map { ["id": $0.animationID, "name": $0.name,
                "fps": $0.framesPerSecond, "frameCount": $0.frameCount] as [String: Any] } ?? [:],
            "cold": before, "selected": try describe(selected), "afterRemoval": after,
            "default": defaultPose,
            "requiredLoopPrepared": loopEvaluator.hasPreparedAnimation(animationID: 909),
            "loopAssetCount": loopPrepared.assetsByMeshPath.count,
            "loopSource": try describe(loopPrepared.posesByLayerID[822]),
            "loopDefault": try describe(loopPrepared.defaultPose(for: loop))]
    }

    private static func sharedSingleChecks(_ root: URL, view: SceneResourceView) throws -> [String: Any] {
        let path = "cold-shared-singles.mdl"
        let first = sourceLayer(840, mesh: path, animated: true, animationID: 708)
        let second = sourceLayer(841, mesh: path, animated: true, animationID: 702)
        let resources = try ScenePreparedPuppetResources.prepare(descriptor: .init(layers: [first, second]),
            resourceView: view, cancellationCheck: {})
        let runtime = ScenePuppetAnimationPlaybackRuntime()
        var poses: [[Int]] = []
        var registeredIDs: [[Int]] = []
        for layer in [first, second] {
            guard let pose = resources.posesByLayerID[layer.id],
                  case let .evaluated(_, selection, _, _, _) = pose.geometry else {
                throw ProbeStop.stopped
            }
            let ids = pose.availableSingleAnimations.map(\.id)
            poses.append(ids)
            try runtime.register(layerID: layer.id, selection: selection,
                                 authoredLayers: layer.puppetAnimationLayers,
                                 availableSingleAnimations: pose.availableSingleAnimations).get()
            registeredIDs.append([708, 909, 702, 740].compactMap {
                runtime.singleAnimationSource(layerID: layer.id, animationID: $0)?.animationID
            })
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        guard let clonePose = resources.defaultPose(for: first),
              case .evaluated = clonePose.geometry else { throw ProbeStop.stopped }
        poses.append(clonePose.availableSingleAnimations.map(\.id))
        return ["assetCount": resources.assetsByMeshPath.count, "poses": poses,
                "registeredIDs": registeredIDs,
                "registeredNames": [708, 702].compactMap {
                    runtime.singleAnimationSource(layerID: second.id, animationID: $0)?.name
                },
                "ambiguousNameAccepted": runtime.singleAnimationSource(
                    layerID: first.id, name: "Shared exact 名称") != nil,
                "fileExists": FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)]
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let resourceView = SceneResourceView(projectRootURL: root, packageRootURL: nil, stockAssetsRootURL: nil)
        func asset(_ name: String, authoredIDs: Set<Int> = [101]) throws -> ScenePuppetLayerLoad.AssetPreparation {
            try ScenePuppetLayerLoad.prepareAsset(meshPath: name,
                resourceView: resourceView, authoredAnimationIDs: authoredIDs)
        }
        var output: [String: Any] = [:]
        for name in ["counted", "short-loop", "wrong-version", "bad-parts"] {
            let path = name + ".mdl"
            let pose = ScenePuppetLayerLoad.preparePose(
                for: sourceLayer(8, mesh: path, animated: true), asset: try asset(path))
            if case let .evaluated(raw, selection, _, .animation, _)? = pose?.geometry,
               let clip = selection.clips.first?.animation {
                output[name] = ["root": clip.transformsByBone[0].map(\.translation.x),
                    "duration": clip.durationSeconds, "attachments": raw.attachments.count,
                    "parts": raw.mesh.drawParts.map(\.indexCount)]
            } else {
                output[name] = try describe(pose)
            }
        }
        output["cold-single"] = try coldSingleChecks(root, view: resourceView)
        output["cold-shared-singles"] = try sharedSingleChecks(root, view: resourceView)
        var attachmentOrder: [String: Any] = [:]
        for (label, path) in [("ordered", "attachment-motion.mdl"),
                               ("renamed-reordered", "attachment-renamed-reordered.mdl"),
                               ("unique", "attachment-unique.mdl")] {
            let prepared = try asset(path)
            let pose = ScenePuppetLayerLoad.preparePose(
                for: sourceLayer(61, mesh: path, animated: true), asset: prepared)
            guard let pose, case let .ready(raw) = prepared,
                  case let .evaluated(_, selection, evaluator, _, _) = pose.geometry else {
                attachmentOrder[label] = try describe(pose)
                continue
            }
            let attachmentProjection = ScenePuppetAttachmentPoseProjection.Prepared(raw.attachments)
            var frames: [[String: [Float]]] = []
            var points: [[[Float]]] = []
            for phase in [0, 1] {
                let samples = selection.clips.map { _ in
                    ScenePuppetAnimationEvaluator.FrameSample(frameA: phase, frameB: phase)
                }
                let transforms = try evaluator.boneTransforms(selection: selection, frameSamples: samples)
                let projected = attachmentProjection.frames(boneWorldMatrices: transforms.world) ?? [:]
                frames.append(projected.mapValues { value in
                    (0..<4).flatMap { column in (0..<4).map { row in value[column][row] } }
                })
                points.append(try evaluator.deformedPositions(selection: selection, frameSamples: samples)
                    .map { [$0.x, $0.y] })
            }
            attachmentOrder[label] = ["rawNames": raw.attachments.map(\.name),
                "cold": raw.attachments.first?.sceneBindFrameColumnMajor ?? [],
                "frames": frames, "points": points,
                "missingWorldsRejected": attachmentProjection.frames(boneWorldMatrices: []) == nil]
        }
        output["attachment-order"] = attachmentOrder
        output["optional-hidden"] = try optionalHiddenChecks(asset("shared.mdl"))
        output["optional-hidden-bind"] = try optionalHiddenChecks(asset("bind.mdl"))
        output["local-additive"] = try localAdditiveChecks(asset("partial-additive.mdl", authoredIDs: [101, 202, 204, 303]))
        output["local-additive-renamed"] = try localAdditiveChecks(asset("renamed-partial-resource.mdl", authoredIDs: [7101, 7202, 7204, 7303]))
        output["layered-curves"] = [
            "ordinary": try layeredCurveMotion(mesh: "layered-ordinary.mdl", view: resourceView),
            "skeletal": try layeredCurveMotion(mesh: "layered-curves.mdl", view: resourceView),
            "reversed": try layeredCurveMotion(mesh: "layered-curves.mdl", view: resourceView, reverseAdditives: true)]
        var orders: [String: Any] = [:]
        for (label, path, reversed) in [("plain-first", "shared.mdl", false),
                                        ("animated-first", "shared.mdl", true),
                                        ("renamed", "renamed.mdl", false)] {
            let plain = sourceLayer(1, mesh: path)
            let animated = sourceLayer(2, mesh: path, animated: true, script: true)
            let resources = try ScenePreparedPuppetResources.prepare(
                descriptor: .init(layers: reversed ? [animated, plain] : [plain, animated]),
                resourceView: resourceView, cancellationCheck: {})
            orders[label] = ["assetCount": resources.assetsByMeshPath.count,
                "source": try describe(resources.posesByLayerID[2]),
                "default": try describe(resources.defaultPose(for: animated))]
        }
        output["resource-orders"] = orders
        let noMesh = SceneRenderDescriptor.Layer(id: 40, puppetMeshPath: nil,
            puppetAnimationLayers: [], hasInlineScript: false)
        // The first source spelling remains authoritative even when a later
        // layer uses the same lookup key. PreparedAsset exposes the original
        // spelling even when the underlying volume ignores case.
        let path = "case-demand.mdl"
        let firstCase = sourceLayer(41, mesh: path, animated: true, animationID: 101)
        let alias = sourceLayer(42, mesh: "CASE-DEMAND.MDL", animated: true, animationID: 202)
        let repeated = sourceLayer(43, mesh: path, animated: true, animationID: 101)
        let batched = try ScenePreparedPuppetResources.prepare(
            descriptor: .init(layers: [noMesh, firstCase, alias, repeated]),
            resourceView: resourceView, cancellationCheck: {})
        guard case let .ready(caseAsset)? = batched.assetsByMeshPath[path] else { throw ProbeStop.stopped }
        var emptyChecks = 0
        let emptyBatch = try ScenePreparedPuppetResources.prepare(
            descriptor: .init(layers: [noMesh]), resourceView: resourceView,
            cancellationCheck: { emptyChecks += 1 })
        output["shared-demand"] = [
            "emptyWithoutResourceWork": emptyBatch.assetsByMeshPath.isEmpty
                && emptyBatch.posesByLayerID.isEmpty && emptyChecks == 0,
            "keys": batched.assetsByMeshPath.keys.sorted(),
            "physicalSpelling": caseAsset.meshPath,
            "poseIDs": batched.posesByLayerID.keys.sorted(),
            "first": try describe(batched.posesByLayerID[41]),
            "alias": try describe(batched.posesByLayerID[42]),
            "repeat": try describe(batched.posesByLayerID[43]),
            "default": try describe(batched.defaultPose(for: alias))
        ]
        let withSourceScript = sourceLayer(3, mesh: "shared.mdl", animated: true, script: true)
        output["default-reference"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: withSourceScript, asset: asset("shared.mdl"), usesDefaultConfiguration: true))
        let withoutReference = sourceLayer(4, mesh: "bind.mdl", animated: true, script: true)
        output["default-bind"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: withoutReference, asset: asset("bind.mdl"), usesDefaultConfiguration: true))
        let driven = sourceLayer(79, mesh: "bind.mdl")
        for enabled in [false, true] {
            let prepared = try ScenePreparedPuppetResources.prepare(
                descriptor: .init(layers: [noMesh, driven]), resourceView: resourceView,
                hasScriptLayerAccess: enabled, cancellationCheck: {})
            output[enabled ? "external-controller" : "no-controller"] =
                try describe(prepared.posesByLayerID[driven.id])
            output["clone-without-controller"] = try describe(prepared.defaultPose(for: driven))
        }

        var exactBind: [String: Any] = [:]
        for path in ["bind-shear.mdl", "bind-small.mdl"] {
            let prepared = try asset(path, authoredIDs: [])
            var row = bones(prepared)
            row["pose"] = try describe(ScenePuppetLayerLoad.preparePose(
                for: sourceLayer(5, mesh: path), asset: prepared))
            exactBind[path] = row
        }
        output["exact-bind"] = exactBind
        let badReference = try asset("bad-reference.mdl", authoredIDs: [])
        output["bad-reference"] = ["bonesAvailable": bones(badReference)["available"]!,
            "pose": try describe(ScenePuppetLayerLoad.preparePose(
                for: sourceLayer(6, mesh: "bad-reference.mdl"), asset: badReference))]

        let retained = try asset("reuse.mdl")
        let beforeBones = bones(retained)
        try FileManager.default.removeItem(at: root.appendingPathComponent("reuse.mdl"))
        let retainedLayer = sourceLayer(7, mesh: "reuse.mdl", animated: true, script: true)
        output["reuse"] = ["fileExists": FileManager.default.fileExists(
            atPath: root.appendingPathComponent("reuse.mdl").path),
            "beforeBones": beforeBones, "afterBones": bones(retained),
            "source": try describe(ScenePuppetLayerLoad.preparePose(for: retainedLayer, asset: retained)),
            "default": try describe(ScenePuppetLayerLoad.preparePose(
                for: retainedLayer, asset: retained, usesDefaultConfiguration: true))]

        let staticPath = "static-uv20.mdl"
        let staticPrepared = try asset(staticPath, authoredIDs: [])
        if case let .ready(value) = staticPrepared {
            let layer = sourceLayer(31, mesh: staticPath)
            let before = try describe(ScenePuppetLayerLoad.preparePose(for: layer, asset: staticPrepared))
            try FileManager.default.removeItem(at: root.appendingPathComponent(staticPath))
            output["static-uv20"] = ["kind": "ready", "stride": value.mesh.vertexStride,
                "vertices": value.mesh.vertices.map { [$0.x, $0.y, $0.z, $0.u, $0.v] },
                "indices": value.mesh.indices.map(Int.init),
                "bonesAvailable": ScenePuppetLayerLoad.boneConfiguration(for: value) != nil,
                "animationSetAbsent": try value.animationSet.get() == nil,
                "fileExists": FileManager.default.fileExists(
                    atPath: root.appendingPathComponent(staticPath).path),
                "before": before,
                "after": try describe(ScenePuppetLayerLoad.preparePose(for: layer, asset: staticPrepared))]
        } else {
            output["static-uv20"] = failure(staticPrepared)
        }

        var failures: [String: Any] = [:]
        for (label, path) in [("missing", "missing.mdl"), ("read", "directory.mdl"),
                               ("parse", "bad-mesh.mdl"), ("path", "../outside.mdl")] {
            failures[label] = try failure(asset(path))
        }
        for (label, path) in [("rig", "bad-rig.mdl"),
                              ("animation", "bad-animation.mdl"),
                              ("absent-animation", "absent-animation.mdl")] {
            failures[label] = try describe(ScenePuppetLayerLoad.preparePose(
                for: sourceLayer(8, mesh: path, animated: true),
                asset: asset(path)))
        }
        failures["selector"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: sourceLayer(9, mesh: "bind.mdl", animated: true, animationID: 909),
            asset: asset("bind.mdl")))
        failures["unsupported-selector"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: sourceLayer(9, mesh: "bind.mdl", animated: true, clipRate: -1),
            asset: asset("bind.mdl")))
        failures["zero-rate"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: sourceLayer(9, mesh: "bind.mdl", animated: true, clipRate: 0),
            asset: asset("bind.mdl")))
        failures["no-reference-script"] = try describe(ScenePuppetLayerLoad.preparePose(
            for: sourceLayer(10, mesh: "bad-animation.mdl", animated: true, script: true),
            asset: asset("bad-animation.mdl")))
        output["failures"] = failures

        var referenceFallbacks: [String: Any] = [:]
        for (label, path, animationID, rate) in [
            ("bad", "reference-bad-animation.mdl", 101, 1.0),
            ("absent", "reference-absent-animation.mdl", 101, 1.0),
            ("unknown", "shared.mdl", 909, 1.0),
            ("unsupported", "shared.mdl", 101, -1.0),
            ("renamed", "renamed-reference-failure.mdl", 101, 1.0),
            ("independent", "independent-reference-failure.mdl", 101, 1.0),
            ("reordered", "reordered-reference-failure.mdl", 101, 1.0)
        ] {
            let prepared = try asset(path)
            let layer = sourceLayer(41, mesh: path, animated: true,
                animationID: animationID, clipRate: rate)
            referenceFallbacks[label] = ["bones": bones(prepared),
                "pose": try describe(ScenePuppetLayerLoad.preparePose(for: layer, asset: prepared)),
                "default": try describe(ScenePuppetLayerLoad.preparePose(
                    for: layer, asset: prepared, usesDefaultConfiguration: true))]
        }
        output["reference-fallbacks"] = referenceFallbacks
        var referenceSafety: [String: Any] = [:]
        for (label, path) in [("rig", "reference-bad-rig.mdl"),
                               ("reference", "invalid-reference-failure.mdl"),
                               ("selected-evaluator", "selected-evaluator-failure.mdl")] {
            let prepared = try asset(path)
            referenceSafety[label] = ["bones": bones(prepared),
                "pose": try describe(ScenePuppetLayerLoad.preparePose(
                    for: sourceLayer(42, mesh: path, animated: true), asset: prepared))]
        }
        output["reference-safety"] = referenceSafety

        let first = sourceLayer(21, mesh: "shared.mdl")
        let second = sourceLayer(22, mesh: "other.mdl")
        let resources = try ScenePreparedPuppetResources.prepare(descriptor: .init(layers: [first, second]),
            resourceView: resourceView, cancellationCheck: {})
        output["identity"] = ["first": try describe(resources.posesByLayerID[21]),
            "second": try describe(resources.posesByLayerID[22]),
            "default-first": try describe(resources.defaultPose(for: first)),
            "default-second": try describe(resources.defaultPose(for: second)),
            "missingLayerPresent": resources.posesByLayerID[999] != nil,
            "missingMeshPresent": resources.defaultPose(for: sourceLayer(-1, mesh: "unprepared.mdl")) != nil]
        output["resource-read-checks"] = try resourceReadChecks(root)
        let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
