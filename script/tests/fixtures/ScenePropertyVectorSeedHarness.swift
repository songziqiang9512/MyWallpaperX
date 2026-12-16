
@main
enum SeedHarness {
    static func effectVisibilityBinding() -> SceneScriptBindingIR {
        SceneScriptBindingIR(
            source: """
            export function mediaThumbnailChanged(event)
            { thisObject.visible = event.hasThumbnail; }
            """,
            owner: .init(
                kind: .effect, objectIndex: 0, objectID: 10,
                effectIndex: 0, effectID: 100,
                passIndex: nil, passID: nil
            ),
            targetPath: [
                .key("objects"), .index(0), .key("effects"), .index(0),
                .key("visible"),
            ],
            properties: [:],
            authoredValue: .bool(true),
            valueType: .boolean,
            wrapperKeys: ["script", "value"]
        )
    }

    static func descriptor(effectVisible: Bool?, effectID: Int = 100)
        -> SceneRenderDescriptor {
        SceneRenderDescriptor(layers: [
            .init(
                id: 10,
                layerIndex: 0,
                name: "cover",
                visible: true,
                originXYZ: [0, 0, 0],
                scaleXYZ: [1, 1, 1],
                scaleHasScript: false,
                alpha: 1,
                effects: [.init(
                    name: "toggle",
                    effectID: effectID,
                    visible: effectVisible
                )]
            )
        ])
    }

    @discardableResult
    static func check(
        _ condition: Bool, _ label: String, _ failures: inout Int
    ) -> Bool {
        if !condition { failures += 1 }
        return condition
    }

    static func catalogAdmissionFacts() -> [String: Bool] {
        let repeated = SceneDynamicTarget.layer(layerID: 8, field: .visibility)
        let pass = SceneDynamicTarget.effectConstant(layerID: 4, effectIndex: 0, passIndex: 0, name: "color")
        let material = SceneDynamicTarget.materialConstant(layerID: 6, passIndex: 0, name: "color")
        let keeper = SceneDynamicTarget.layer(layerID: 24, field: .visibility)
        func row(
            _ ordinal: Int, _ target: SceneDynamicTarget, type: SceneDynamicValueType, key: String?
        ) -> SceneScriptVectorCandidate {
            .init(authoredOrdinal: ordinal, source: "",
                definition: .init(target: target, valueType: type,
                    authoredValue: type == .bool ? .bool(true) : .vector3(1, 0, 0)),
                properties: [:], livePropertyInputTargets: [], hasCurrentAnimation: ordinal < 2,
                dynamicImageReferences: [], requiresStatefulOwner: false, evaluatesAfterSharedProviders: false,
                dynamicMaterialModelPath: nil, userPropertyInputKey: key)
        }
        let raw = SceneScriptVectorCandidateCatalog(candidates: [
            row(0, repeated, type: .bool, key: "select"),
            row(1, pass, type: .vector3, key: "palette"),
            row(2, repeated, type: .bool, key: nil),
            row(3, material, type: .vector3, key: "palette"),
            row(4, repeated, type: .bool, key: "select"),
            row(5, keeper, type: .bool, key: nil),
        ])
        let shader = SceneBaseMaterialColorModulationCompiler.Binding(
            modelPath: "models/sample.json", sourceLayerID: 6, materialPath: "material/sample.json",
            colorKey: "color", scriptSource: nil, scriptProperties: [:], authoredColor: .init(1, 0, 0))
        let admitted = raw.replacingMaterialBindings([shader])
        let excluded = admitted.excludingTargets([repeated, pass])
        return [
            "threeDuplicateRowsRejected": admitted.duplicateTargets == [repeated]
                && admitted.uniqueCandidates.map(\.authoredOrdinal) == [1, 3, 5]
                && !admitted.consumesUserProperty(key: "select", target: repeated, valueType: .bool),
            "typedPassAndNonPassPartitions": admitted.targets == [pass, material, keeper]
                && admitted.passTargets == [pass] && admitted.nonPassTargets == [material, keeper]
                && admitted.animationTargets == [pass],
            "borrowedExactIdentity": admitted.consumesUserProperty(key: "palette", target: pass, valueType: .vector3)
                && admitted.consumesUserProperty(key: "palette", target: material, valueType: .vector3)
                && !admitted.consumesUserProperty(key: "foreign", target: pass, valueType: .vector3)
                && !admitted.consumesUserProperty(key: "palette", target: pass, valueType: .scalar)
                && !admitted.consumesUserProperty(key: "palette", target: pass, valueType: nil)
                && !admitted.consumesUserProperty(key: "", target: keeper, valueType: .bool),
            "copyReusesAdmissionWithoutChangingOriginalFacts": raw.materialBindings.isEmpty
                && admitted.materialBindings.map(\.modelPath) == [shader.modelPath]
                && admitted.uniqueCandidates.map(\.authoredOrdinal) == raw.uniqueCandidates.map(\.authoredOrdinal),
            "exclusionKeepsHealthyOwnerAndMaterialProof": excluded.duplicateTargets.isEmpty
                && excluded.uniqueCandidates.map(\.authoredOrdinal) == [3, 5]
                && excluded.passTargets.isEmpty && excluded.animationTargets.isEmpty
                && excluded.materialBindings.map(\.modelPath) == [shader.modelPath],
        ]
    }

    static func main() throws {
        var failures = 0
        let authored = descriptor(effectVisible: true)
        let binding = effectVisibilityBinding()

        // Baseline: no prepared descriptor - the definition seed is the
        // binding's authored seed (pre-D1 behavior preserved).
        let baselineProjection = SceneScriptVectorProgram.project(
            descriptor: authored,
            scriptBindings: [binding]
        )
        let baselineCandidate = baselineProjection.uniqueCandidates.first {
            if case .effectVisibility = $0.definition.target { return true }
            return false
        }
        check(baselineCandidate != nil, "baseline candidate admitted", &failures)
        check(
            baselineCandidate?.definition.authoredValue == .bool(true),
            "baseline definition seed is the authored true", &failures
        )
        check(
            baselineCandidate?.effectVisibilityGetterSeed == true,
            "baseline getter seed is the authored seed", &failures
        )

        // Prepared: the media matcher flipped the runtime effect to hidden.
        // The candidate still admits (the guard reads the authored state),
        // but the definition seed - the frame snapshot's initial value - is
        // the prepared hidden state.
        let prepared = descriptor(effectVisible: false)
        let preparedProjection = SceneScriptVectorProgram.project(
            descriptor: authored,
            scriptBindings: [binding],
            preparedDescriptor: prepared
        )
        let preparedCandidate = preparedProjection.uniqueCandidates.first {
            if case .effectVisibility = $0.definition.target { return true }
            return false
        }
        check(preparedCandidate != nil, "prepared candidate admitted", &failures)
        check(
            preparedCandidate?.definition.authoredValue == .bool(false),
            "prepared definition seed is the prepared false", &failures
        )
        check(
            preparedCandidate?.effectVisibilityGetterSeed == true,
            "prepared getter seed stays the authored seed", &failures
        )

        // Identity mismatch in the prepared tree falls back to the authored
        // seed instead of inventing a state.
        let mismatched = descriptor(effectVisible: false, effectID: 999)
        let mismatchedProjection = SceneScriptVectorProgram.project(
            descriptor: authored,
            scriptBindings: [binding],
            preparedDescriptor: mismatched
        )
        let mismatchedCandidate = mismatchedProjection.uniqueCandidates.first {
            if case .effectVisibility = $0.definition.target { return true }
            return false
        }
        check(
            mismatchedCandidate?.definition.authoredValue == .bool(true),
            "identity mismatch falls back to the authored seed", &failures
        )

        // Snapshot seeding: the resolver seeds the frame value from the
        // definition, so the prepared projection resolves hidden.
        let target = SceneDynamicTarget.effectVisibility(
            layerID: 10, effectIndex: 0
        )
        let baselineResolution = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 1, generation: 1,
            definitions: baselineProjection.uniqueCandidates.map(\.definition)
        )
        check(
            baselineResolution.snapshot[target]?.value == .bool(true),
            "baseline snapshot seeds visible true", &failures
        )
        let preparedResolution = SceneDynamicSnapshotResolver().resolve(
            frameIndex: 2, generation: 2,
            definitions: preparedProjection.uniqueCandidates.map(\.definition)
        )
        check(
            preparedResolution.snapshot[target]?.value == .bool(false),
            "prepared snapshot seeds hidden", &failures
        )
        check(
            preparedResolution.snapshot[target]?.source == .authored,
            "prepared snapshot seed stays on the authored lane", &failures
        )

        let payload: [String: Any] = [
            "failures": failures,
            "catalogAdmissionFacts": catalogAdmissionFacts(),
            "baselineAdmitted": baselineCandidate != nil,
            "preparedAdmitted": preparedCandidate != nil,
            "preparedSeedHidden": preparedCandidate?.definition
                .authoredValue == .bool(false),
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload, options: [.sortedKeys]
        )
        print(String(decoding: data, as: UTF8.self))
        if failures > 0 { exit(1) }
    }
}
