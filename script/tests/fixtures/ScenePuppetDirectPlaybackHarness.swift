import Foundation
import simd

// PRODUCT_QUAD
enum SceneDynamicTarget: Hashable { case scriptInstanceProperty(layerID: Int, path: [String]) }
enum SceneDynamicValue { case bool(Bool), scalar(Double) }
enum SceneDynamicSource: Equatable { case authored, userProperty, timeline, sceneScript }
struct SceneDynamicResolvedValue { let value: SceneDynamicValue; let source: SceneDynamicSource }
struct SceneDynamicSnapshot {
    let frameIndex: UInt64
    let values: [SceneDynamicTarget: SceneDynamicResolvedValue]
    init(frameIndex: UInt64, values: [SceneDynamicTarget: SceneDynamicResolvedValue] = [:]) {
        self.frameIndex = frameIndex; self.values = values
    }
    subscript(target: SceneDynamicTarget) -> SceneDynamicResolvedValue? { values[target] }
}
struct SceneScriptPuppetBoneMutation {
    enum Operation { case matrix([Double]), impulse(SIMD3<Double>) }
    let layerID: Int, boneIndex: Int
    let operation: Operation
    init(layerID: Int, boneIndex: Int, matrix: [Double]) {
        self.layerID = layerID
        self.boneIndex = boneIndex
        self.operation = .matrix(matrix)
    }
}
func columns(_ matrix: simd_float4x4) -> [Float] {
    (0..<4).flatMap { column in (0..<4).map { matrix[column][$0] } }
}
func transform(z: Float = 0, scale: Float = 1) -> SceneMdlPuppetAnimation.Transform {
    .init(translation: SIMD3(0, 0, z), rotation: .zero, scale: SIMD3(repeating: scale))
}
struct Subject {
    let state: ScenePuppetPlaybackState
    let vertices: [SceneMdlStaticModel.Vertex]
    let selection: ScenePuppetAnimationSelection
    let evaluator: ScenePuppetAnimationEvaluator
}
func makeSubject(lateSingular: Bool = false, channel: String? = nil,
             renamed: Bool = false, mode: String = "loop",
             latePosition: SIMD3<Float>? = nil,
             physics: [SceneMdlPuppetRig.TranslationPhysics?] = [nil, nil]) throws -> Subject {
    let vertices = (0..<2).map { index in
        SceneMdlStaticModel.Vertex(position: index == 1 ? latePosition ?? SIMD3(2, 2, 3) : SIMD3(1, 2, 3),
            normal: SIMD3(2, 1, 0), tangent: SIMD4(1, -2, 1, -1), uv: SIMD2(0.25, 0.75))
    }
    let identity = columns(matrix_identity_float4x4)
    let rig = SceneMdlPuppetRig(bones: physics.enumerated().map { index, configuration in
        .init(name: "bone-\(index)", parentIndex: -1, bindLocalMatrixColumnMajor: identity,
              translationPhysics: configuration)
    }, vertexWeights: (0..<2).map { index in
        .init(boneIndices: SIMD4(UInt32(index), 0, 0, 0), boneWeights: SIMD4(1, 0, 0, 0))
    })
    let animation = SceneMdlPuppetAnimation(id: 7, name: renamed ? "renamed-motion" : "motion",
        mode: mode, framesPerSecond: 1, frameCount: 1,
        transformsByBone: physics.indices.map { index in
            [transform(), transform(z: 4, scale: lateSingular && index == 1 ? 0 : 1)]
        })
    var animations = [animation]
    var layers = [ScenePuppetAnimationLayer(id: 71, animationID: 7, name: "base", additive: false,
        blend: 1, blendIn: false, blendOut: false, blendTime: 0, rate: 1, visible: true,
        visibilityBinding: nil)]
    if let channel {
        animations.append(SceneMdlPuppetAnimation(id: 8, name: "hidden-channel", mode: "loop",
            framesPerSecond: 1, frameCount: 1,
            transformsByBone: [[transform(), transform(z: 2)], [transform(), transform()]],
            alphaByBone: channel == "alpha" ? [[1, 0.5], [1, 1]] : nil,
            hasAuxiliaryScalarTrack: channel == "aux"))
        layers.append(ScenePuppetAnimationLayer(id: 72, animationID: 8, name: "optional", additive: true,
            blend: 1, blendIn: false, blendOut: false, blendTime: 0, rate: 1, visible: false,
            visibilityBinding: "toggle"))
    }
    guard case let .success(selection?) = ScenePuppetAnimationSelector.select(layers: layers,
        animationSet: .init(boneCount: 2, animations: animations)) else { fatalError("selector") }
    let evaluator = try ScenePuppetAnimationEvaluator(bindPositions: vertices.map(\.position), rig: rig,
        additiveAnimations: selection.clips.map(\.animation))
    guard case let .success(state) = ScenePuppetPlaybackState.makeDirectModel(layerID: renamed ? 989 : 42,
        vertices: vertices, evaluator: evaluator, selection: selection) else { fatalError("factory") }
    return Subject(state: state, vertices: vertices, selection: selection, evaluator: evaluator)
}
func frame(_ index: Int, hidden: Bool = true) -> ScenePuppetAnimationPlaybackRuntime.LayerFrame {
    .init(samples: [.init(frameA: index, frameB: index), hidden ? nil : .init(frameA: index, frameB: index)])
}
func singleFrame(_ index: Int) -> ScenePuppetAnimationPlaybackRuntime.LayerFrame {
    .init(samples: [.init(frameA: index, frameB: index)])
}

@discardableResult
func prepare(_ subject: Subject, _ frame: ScenePuppetAnimationPlaybackRuntime.LayerFrame)
    -> ScenePuppetPlaybackState.RenderFrame? {
    subject.state.prepareFrame(animationFrame: frame)
    return subject.state.renderFrame
}
func read(_ frame: ScenePuppetPlaybackState.RenderFrame?) -> [SceneMdlStaticModel.Vertex]? {
    guard let frame, case let .direct(vertices, _) = frame.geometry else { return nil }
    return vertices
}

func finiteOutputFallbackChecks() throws -> [String: Bool] {
    let cases: [(String, SIMD3<Float>, SIMD3<Float>)] = [
        ("latePositionOverflowFallback", SIMD3(0, 0, 3), SIMD3(1, 1, 3e38)),
        ("lateNormalOverflowFallback", .zero, SIMD3(1e-40, 1, 1)),
        ("lateTangentOverflowFallback", .zero, SIMD3(1, 3e38, 1))
    ]
    var rows: [String: Bool] = [:]
    for (name, position, scale) in cases {
        let subject = try makeSubject(latePosition: position)
        var matrix = matrix_identity_float4x4
        matrix.columns.0.x = scale.x; matrix.columns.1.y = scale.y; matrix.columns.2.z = scale.z
        var partial = subject.vertices
        var local = Array(repeating: matrix_identity_float4x4, count: subject.evaluator.boneCount)
        var skin = local, world = local
        var lateFailure = false
        do {
            try partial.withUnsafeMutableBufferPointer {
                try subject.evaluator.writeDeformedVertices(bindVertices: subject.vertices,
                    selection: subject.selection, frameSamples: singleFrame(1).samples, into: $0,
                    localMatricesScratch: &local, skinMatricesScratch: &skin,
                    worldMatricesScratch: &world, boneOverrides: [1: matrix])
            }
        } catch let failure as ScenePuppetAnimationEvaluator.DirectSkinningFailure {
            lateFailure = failure == .invalidVertex(1)
        }
        let firstWasWritten = partial[0].position == SIMD3(1, 2, 7)
            && partial[0].normal == subject.vertices[0].normal
            && partial[0].tangent == subject.vertices[0].tangent
            && partial[0].uv == subject.vertices[0].uv && partial[1] == subject.vertices[1]
        subject.state.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 1,
            matrix: columns(matrix).map(Double.init))])
        let frozen = prepare(subject, singleFrame(1))
        let wholeBind = subject.state.directModelPoseStatus == .bindFallback(.invalidSkinFrame)
            && read(frozen) == subject.vertices
        subject.state.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 1,
            matrix: columns(matrix_identity_float4x4).map(Double.init))])
        let resumed = read(prepare(subject, singleFrame(1)))
        rows[name] = lateFailure && firstWasWritten && wholeBind
            && subject.state.directModelPoseStatus == .animated
            && resumed?[0].position == SIMD3(1, 2, 7) && resumed?[1] == subject.vertices[1]
            && read(frozen) == subject.vertices
    }
    let subject = try makeSubject(latePosition: .zero)
    var scale = matrix_identity_float4x4
    scale.columns.0.x = 2; scale.columns.1.y = 3; scale.columns.2.z = 4
    subject.state.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 1,
        matrix: columns(scale).map(Double.init))])
    let values = read(prepare(subject, singleFrame(1)))
    let expected = SceneMdlStaticModel.Vertex(position: .zero,
        normal: SIMD3(1, Float(1.0 / 3.0), 0), tangent: SIMD4(2, -6, 4, -1), uv: SIMD2(0.25, 0.75))
    rows["finiteAffineOutput"] = subject.state.directModelPoseStatus == .animated
        && values?[0].position == SIMD3(1, 2, 7) && values?[1] == expected
    return rows
}

func physicsSubsetChecks() throws -> Bool {
    let configurations: [SceneMdlPuppetRig.TranslationPhysics?] = [nil,
        .init(spring: true, stiffness: 70, friction: 5, inertia: 5, maxDistance: 50), nil,
        .init(spring: true, stiffness: 140, friction: 9, inertia: 3, maxDistance: 50)]
    let subject = try makeSubject(physics: configurations)
    let written: [Float] = [0.25, 0.45, 0.65, 0.85]
    subject.state.apply(scriptBoneMutations: written.enumerated().map { index, origin in
        var matrix = matrix_identity_float4x4; matrix.columns.3.z = origin
        return .init(layerID: 42, boneIndex: index, matrix: columns(matrix).map(Double.init))
    })
    var motions = configurations.map { _ in ScenePuppetTranslationMotion() }
    var expected = written
    var valid = true
    for cadence in UInt64(10)...11 {
        for index in configurations.indices {
            guard let config = configurations[index] else { continue }
            expected[index] = motions[index].advance(
                position: SIMD3(0, 0, expected[index]), target: .zero,
                deltaTime: 0.05, configuration: config).z
        }
        subject.state.advanceBonePhysics(animationFrame: singleFrame(0), deltaTime: 0.05, frameIndex: cadence)
        let pose = subject.state.poseConfiguration(animationFrame: singleFrame(0))!
        for index in configurations.indices {
            valid = valid && abs(pose.scriptLocals().render[index * 16 + 14] - Double(expected[index])) < 1e-6
                && abs(pose.scriptLocals().query[index * 16 + 14]
                    - Double(configurations[index] == nil ? written[index] : 0)) < 1e-6
        }
    }
    let before = subject.state.poseConfiguration(animationFrame: singleFrame(0))!.scriptLocals().render
    subject.state.advanceBonePhysics(animationFrame: singleFrame(0), deltaTime: 0.25, frameIndex: 11)
    valid = valid && before == subject.state.poseConfiguration(animationFrame: singleFrame(0))!.scriptLocals().render
        && expected[1] != written[1] && expected[3] != written[3]
    let ordinary = try makeSubject()
    var matrix = matrix_identity_float4x4; matrix.columns.3.z = 0.75
    ordinary.state.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 1,
        matrix: columns(matrix).map(Double.init))])
    ordinary.state.advanceBonePhysics(animationFrame: singleFrame(0), deltaTime: 0.05, frameIndex: 10)
    return valid && ordinary.state.poseConfiguration(animationFrame: singleFrame(0))!.scriptLocals().render[30] == 0.75
}

func membershipChecks() throws -> [String: Any] {
    let subject = try makeSubject(mode: "single")
    let empty = ScenePuppetAnimationSelection(clips: [], composition: .layered)
    func state(_ source: Subject) throws -> ScenePuppetPlaybackState {
        try ScenePuppetPlaybackState.makeDirectModel(layerID: 42, vertices: source.vertices,
            evaluator: source.evaluator, selection: empty).get()
    }
    let pose = try state(subject)
    let rest = ScenePuppetAnimationPlaybackRuntime.LayerFrame(samples: [], selection: empty,
        membershipRevision: 0)
    pose.prepareFrame(animationFrame: rest)
    let initial = pose.renderFrame!
    let born = ScenePuppetAnimationPlaybackRuntime.LayerFrame(samples: [.init(frameA: 1, frameB: 1)],
        selection: subject.selection, membershipRevision: 1)
    let queried = pose.poseConfiguration(animationFrame: born)!
    pose.prepareFrame(animationFrame: born)
    let member = pose.renderFrame!
    let memberValues = read(member)!
    pose.prepareFrame(animationFrame: born)
    let repeated = pose.renderFrame!
    let removed = ScenePuppetAnimationPlaybackRuntime.LayerFrame(samples: [], selection: empty,
        membershipRevision: 2)
    let removedQuery = pose.poseConfiguration(animationFrame: removed)!
    pose.prepareFrame(animationFrame: removed)
    let cleared = pose.renderFrame!
    let geometryFirst = try state(subject)
    geometryFirst.prepareFrame(animationFrame: born)
    let geometryQuery = geometryFirst.poseConfiguration(animationFrame: born)!

    let physical = try makeSubject(mode: "single", physics: [
        .init(spring: true, stiffness: 70, friction: 5, inertia: 5, maxDistance: 50), nil])
    let physicsFirst = try state(physical)
    var override = matrix_identity_float4x4
    override.columns.3.z = 9
    physicsFirst.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 0,
        matrix: columns(override).map(Double.init))])
    physicsFirst.advanceBonePhysics(animationFrame: born, deltaTime: 0.05, frameIndex: 1)
    let physicalQuery = physicsFirst.poseConfiguration(animationFrame: born)!
    physicsFirst.prepareFrame(animationFrame: born)
    let physicalFrame = physicsFirst.renderFrame!
    physicsFirst.advanceBonePhysics(animationFrame: born, deltaTime: 0.05, frameIndex: 1)
    physicsFirst.prepareFrame(animationFrame: born)
    let physicalRepeated = physicsFirst.renderFrame!
    let physicalZ = physicalQuery.scriptLocals().render[14]
    let facts = [
        "queryBeforeGeometryAdopts": queried.scriptLocals().render[14] == 4
            && memberValues[0].position.z == 7,
        "geometryBeforeQueryAdopts": read(geometryFirst.renderFrame) == memberValues
            && geometryQuery.scriptLocals().render == queried.scriptLocals().render,
        "sameRevisionReusesSignature": repeated.revision == member.revision,
        "emptyMembershipClearsSelection": removedQuery.scriptLocals().render[14] == 0
            && read(cleared) == subject.vertices && cleared.revision > member.revision,
        "frozenMemberFrameKept": read(member) == memberValues && read(initial) == subject.vertices,
        "physicsBeforeQueryAdopts": physicalQuery.scriptLocals().query[14] == 4
            && physicalZ > 4 && physicalZ < 9
            && abs(Double(read(physicalFrame)![0].position.z) - (3 + physicalZ)) < 1e-6,
        "sameCadenceDoesNotAdvancePhysics": physicalRepeated.revision == physicalFrame.revision
            && read(physicalRepeated) == read(physicalFrame),
    ]
    return ["facts": facts, "queryZ": queried.scriptLocals().render[14],
        "geometryZ": memberValues[0].position.z, "removedQueryZ": removedQuery.scriptLocals().render[14],
        "physicsQueryZ": physicalQuery.scriptLocals().query[14], "physicsRenderZ": physicalZ,
        "initialRevision": initial.revision, "memberRevision": member.revision,
        "repeatedRevision": repeated.revision, "clearedRevision": cleared.revision]
}

/// Empty, fixed and re-adopted selections must not inherit the scratch
/// from a prior sample. Returning to an older signature after an invalid
/// frame still re-publishes its actual direct geometry.
func signatureTransitions() throws -> Bool {
    let value = try makeSubject()
    let before = prepare(value,singleFrame(0))!
    let after = prepare(value,singleFrame(1))!
    let back = prepare(value,singleFrame(0))!
    let same = prepare(value,singleFrame(0))!
    let invalid = prepare(value,.init(samples:[], blends:[]))!
    let recovered = prepare(value,singleFrame(0))!
    let unchanged = prepare(value,singleFrame(0))!
    let empty = ScenePuppetAnimationSelection(clips:[],composition:.layered)
    let removed = prepare(value,.init(samples:[],selection:empty,membershipRevision:1))!
    let stillEmpty = prepare(value,.init(samples:[],selection:empty,membershipRevision:1))!
    let rejoined = prepare(value,.init(samples:singleFrame(1).samples,selection:value.selection,membershipRevision:2))!
    return read(before)==read(back) && read(after) != read(back)
        && invalid.revision>same.revision && recovered.revision>invalid.revision
        && back.revision==same.revision && recovered.revision==unchanged.revision
        && removed.revision>recovered.revision && stillEmpty.revision==removed.revision
        && rejoined.revision>removed.revision && read(after)==read(rejoined)
}

func qualifiedSignatureReplay() throws -> [[UInt64]] {
    let value = try makeSubject(channel: "alpha")
    let selection = value.selection
    let clip = selection.clips[0]
    let one = ScenePuppetAnimationSelection(clips:[clip],composition:.singleAbsolute)
    let empty = ScenePuppetAnimationSelection(clips:[],composition:.layered)
    var generator: UInt64 = 873247
    func choose(_ limit: UInt64) -> UInt64 {
        generator = generator &* 6364136223846793005 &+ 1442695040888963407
        return (generator >> 32) % limit
    }
    var rows: [[UInt64]] = []
    var active = selection
    for i in 0..<12_000 {
        let switchAt = choose(71)==0
        if switchAt { active = [empty,one,selection][Int(choose(3))] }
        let channel = choose(8), mode = choose(7)
        let clips = active.clips.indices.map { index -> ScenePuppetAnimationEvaluator.FrameSample? in
            if index==1 && channel>0 { return nil }
            let at0 = mode==0 || mode==4
            return .init(frameA: at0 ? 0 : 1, frameB: at0 && channel>6 ? 1 : at0 ? 0 : 1,
                         fraction: at0 && channel>6 ? 0.25 : 0)
        }
        let corrupted = choose(91)==0 && !switchAt
        let weighted = choose(8)==0 && !switchAt
        if choose(61)==0 {
            var override = matrix_identity_float4x4
            override.columns.3.z = Float(choose(5))
            value.state.apply(scriptBoneMutations: [.init(layerID:42,boneIndex:0,
                    matrix:columns(override).map(Double.init))])
        }
        let frame = ScenePuppetAnimationPlaybackRuntime.LayerFrame(samples:corrupted ? [] : clips,
            blends: weighted ? Array(repeating:0.25,count:clips.count) : nil,
            selection: switchAt ? active : nil, membershipRevision:UInt64(i+1))
        let current = prepare(value,frame)!
        guard case let .direct(vertices, status) = current.geometry else { fatalError("geometry") }
        var shape: [UInt64] = [current.revision, UInt64(vertices.count)]
        for sample in vertices {
            shape += [sample.position.x,sample.position.y,sample.position.z,sample.normal.x,
                 sample.normal.y,sample.normal.z,sample.uv.x,sample.uv.y].map { UInt64($0.bitPattern) }
        }
        let statuses = [ScenePuppetPlaybackState.DirectModelPoseStatus.animated,
            .bindFallback(.invalidFrame), .bindFallback(.unsupportedAnimationChannels), .bindFallback(.invalidSkinFrame)]
        shape.append(UInt64(statuses.firstIndex(of:status) ?? Int(UInt8.max)))
        rows.append(shape)
    }
    return rows
}

@main enum Main {
    static func main() throws {
        if ProcessInfo.processInfo.environment["MWX_PUPPET_SIGNATURE_REPLAY"] == "1" {
            let timeline = try qualifiedSignatureReplay()
            print(String(decoding:try JSONSerialization.data(withJSONObject:timeline),as:UTF8.self))
            return
        }
        var rows: [String: Any] = try finiteOutputFallbackChecks().mapValues { $0 as Any }
        rows["membership"] = try membershipChecks()
        rows["signatureTransitions"] = try signatureTransitions()
        rows["multiplePhysicsBones"] = try physicsSubsetChecks()
        let subject = try makeSubject()
        rows["unpreparedHasNoFrame"] = subject.state.renderFrame == nil
        let frozen = prepare(subject, singleFrame(1))!
        let frozenPose = subject.state.poseConfiguration(animationFrame: singleFrame(1))!
        let firstValues = read(frozen)!
        let repeated = prepare(subject, singleFrame(1))!
        var override = matrix_identity_float4x4; override.columns.3.z = 9
        subject.state.apply(scriptBoneMutations: [.init(layerID: 42, boneIndex: 0, matrix: columns(override).map(Double.init))])
        let changed = prepare(subject, singleFrame(1))!
        let values = read(changed)!
        let query = subject.state.poseConfiguration(animationFrame: singleFrame(1))!
        rows["poseAndSignature"] = subject.state.isDirectModel && firstValues[0].position.z == 7
            && firstValues[0].normal == SIMD3(2, 1, 0) && firstValues[0].uv == SIMD2(0.25, 0.75)
            && repeated.revision == frozen.revision && values[0].position.z == 12
            && changed.revision > frozen.revision && query.boneWorldMatrices[0].columns.3.z == 9
        rows["frozenFrameValueSurvivesLaterPrepare"] = read(frozen) == firstValues
            && read(changed) != firstValues
        let retained = frozenPose.scriptLocals()
        let current = query.scriptLocals()
        rows["frozenScriptPoseRetainsItsMatrixAndABI"] = frozenPose.parentIndices == [-1, -1]
            && query.parentIndices == frozenPose.parentIndices
            && retained.query == retained.render && current.query == current.render
            && retained.render[14] == 4 && current.render[14] == 9
            && frozenPose.boneWorldMatrices[0].columns.3.z == 4
        let renamed = try makeSubject(renamed: true)
        rows["renamed"] = read(prepare(renamed, singleFrame(1))) == firstValues
        let late = try makeSubject(lateSingular: true)
        let lateFrame = prepare(late, singleFrame(1))
        rows["lateVertexFallback"] = late.state.directModelPoseStatus == .bindFallback(.invalidSkinFrame)
            && read(lateFrame) == late.vertices
        var channels = true
        for channel in ["alpha", "aux"] {
            let value = try makeSubject(channel: channel)
            let hidden = prepare(value, frame(1))
            channels = channels && value.state.directModelPoseStatus == .animated
                && read(hidden)![0].position.z == 7
            let activeSample = frame(1, hidden: false)
            let active = prepare(value, activeSample)
            let activePose = value.state.poseConfiguration(animationFrame: activeSample)
            channels = channels && value.state.directModelPoseStatus == .bindFallback(.unsupportedAnimationChannels)
                && read(active) == value.vertices
                && activePose?.boneWorldMatrices[0].columns.3.z == 6
            let restored = prepare(value, frame(1))
            channels = channels && value.state.directModelPoseStatus == .animated
                && read(restored)![0].position.z == 7
        }
        rows["channelVisibility"] = channels
        let invalid = prepare(renamed, .init(samples: []))
        rows["invalidFrame"] = renamed.state.directModelPoseStatus == .bindFallback(.invalidFrame)
            && read(invalid) == renamed.vertices
        let peer = try makeSubject()
        rows["cpuInstanceIsolation"] = read(prepare(peer, singleFrame(0))) == peer.vertices
            && read(subject.state.renderFrame) == values
        let badCount = ScenePuppetPlaybackState.makeDirectModel(layerID: 1, vertices: [],
            evaluator: subject.evaluator, selection: subject.selection)
        let attachment = SceneMdlPuppetAttachment(boneIndex: 0, name: "unqualified", isNamedBinding: true,
            modelLocalFrameColumnMajor: columns(matrix_identity_float4x4),
            modelBindFrameColumnMajor: columns(matrix_identity_float4x4))
        let badAttachment = ScenePuppetPlaybackState.makeDirectModel(layerID: 1,
            vertices: subject.vertices, evaluator: subject.evaluator,
            selection: subject.selection, attachments: [attachment])
        if case .failure(.directModelVertexCountMismatch) = badCount,
           case .failure(.directAttachmentBasisUnqualified) = badAttachment {
            rows["factoryCount"] = true
        } else { rows["factoryCount"] = false }
        print(String(data: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
