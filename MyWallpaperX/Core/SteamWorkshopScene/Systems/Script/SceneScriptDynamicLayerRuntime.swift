import Foundation

/// Launch-scoped layer mutation transaction. VM callbacks publish bounded
/// mutations; rendering reads one immutable snapshot and commits successful
/// dynamic topology or authored fields only after the current frame.
nonisolated final class SceneScriptDynamicLayerRuntime: @unchecked Sendable {
    private static let maximumOwnerMutationWork = 4096

    var authoredLayerDefinitions: [SceneDynamicTargetDefinition] {
        authoredDefinitionOrder.compactMap { authoredDefinitionsByTarget[$0] }
    }
    /// Prepared definitions grant no handle writes; only committed setters do.
    var committedHandleVolumeLayerIDs: Set<Int> {
        guard !authoredLayerValues.isEmpty else { return [] }
        return Set(authoredLayerValues.keys.compactMap {
            guard case let .layer(layerID, .volume) = $0 else { return nil }
            return layerID
        })
    }
    /// Bumps only when the set or order of authored dynamic definitions is
    /// published. Frame-varying values do not invalidate the launch schema.
    private(set) var authoredDefinitionRevision: UInt64 = 0
    /// Bumps when an admitted dynamic layer mutation changes the projected
    /// descriptor. Static descriptor indexes and world frames can then be
    /// reused between revisions without treating every frame as a rebuild.
    private(set) var topologyRevision: UInt64 = 0
    private(set) var particlePlayback: [Int: SceneParticlePlaybackSnapshot] = [:]
    // Borrow the launch descriptor’s immutable authored rows. Membership and
    // lookup share positions instead of retaining a second copy of each Layer.
    private let authoredLayers: [SceneRenderDescriptor.Layer]
    private let authoredLayerPositions: [Int: Int]
    private let cameraOriginInputLayerID: Int?
    private let cameraOriginClipSpan: (nearZ: Double, farZ: Double)
    private let supportsCompositionPerspective: Bool
    private let perspectiveReplayRootIDs: Set<Int>
    private var authoredDefinitionOrder: [SceneDynamicTarget] = []
    private var authoredDefinitionsByTarget:
        [SceneDynamicTarget: SceneDynamicTargetDefinition] = [:]
    private var order: [Int]
    private let hasUniqueAuthoredOrder: Bool
    private var modelGeometryByID: [UInt64: SceneScriptModelGeometry] = [:]
    private var dynamicLayersByID: [Int: SceneRenderDescriptor.Layer] = [:]
    private var dynamicLayerCreatorTargetsByID: [Int: SceneDynamicTarget] = [:]
    private var textTemplateIdentitiesByLayerID: [Int: UInt64] = [:]
    private let textTemplates: [UInt64: SceneScriptPreparedTextTemplate]
    private var destroyedAuthoredLayerIDs: Set<Int> = []
    private var authoredLayerValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
    private var cachedSnapshotTopologyRevision: UInt64?
    private var cachedDynamicLayers: [SceneRenderDescriptor.Layer] = []
    private let preparedResourceLayerTemplates:
        [String: SceneScriptPreparedResourceLayerTemplate]
    private let layerOrderProjection: (@Sendable (Set<UInt64>)
        -> Result<[Int]?, SceneScriptScalarRuntimeFailure>)?

    init(
        descriptor: SceneRenderDescriptor,
        authoredMutationLayerIDs: Set<Int>,
        perspectiveReplayRootIDs: Set<Int> = [],
        preparedResourceLayerTemplates:
            [String: SceneScriptPreparedResourceLayerTemplate] = [:],
        textTemplates: [UInt64: SceneScriptPreparedTextTemplate] = [:],
        preparedHandleDefinitions: [SceneDynamicTargetDefinition] = [],
        layerOrderProjection: (@Sendable (Set<UInt64>)
            -> Result<[Int]?, SceneScriptScalarRuntimeFailure>)? = nil
    ) {
        cameraOriginInputLayerID = descriptor.camera.default2DOriginInputLayerID
        cameraOriginClipSpan = (Double(descriptor.camera.nearZ), Double(descriptor.camera.farZ))
        supportsCompositionPerspective = (descriptor.camera.orthoHeight ?? 0) > 0
        self.perspectiveReplayRootIDs = perspectiveReplayRootIDs
        authoredLayers = descriptor.layers
        authoredLayerPositions = Dictionary(uniqueKeysWithValues:
            descriptor.layers.indices.lazy.map { (descriptor.layers[$0].id, $0) })
        self.preparedResourceLayerTemplates = preparedResourceLayerTemplates
        self.textTemplates = textTemplates
        self.layerOrderProjection = layerOrderProjection
        order = descriptor.renderOrderLayerIDs
        hasUniqueAuthoredOrder = Set(order).count == order.count
        let initialDefinitions = descriptor.layers.flatMap { layer -> [SceneDynamicTargetDefinition] in
            var definitions = authoredMutationLayerIDs.contains(layer.id)
                ? Self.initialAuthoredDefinitions(for: layer)
                : [Self.definition(for: .layer(layerID: layer.id, field: .visibility), layer: layer)].compactMap { $0 }
            // A prepared authored handle may receive its first visibility write
            // this cadence. Register the typed lane before callbacks, including
            // ancestor containers, so the shared snapshot can consume it now.
            for field: SceneDynamicParticleField in [.alpha, .rate, .count] {
                if let definition = Self.definition(for: .particle(layerID: layer.id, field: field), layer: layer) {
                    definitions.append(definition)
                }
            }
            guard let cameraLayerID = descriptor.camera.default2DOriginInputLayerID else { return definitions }
            return definitions.filter { $0.target != .layer(layerID: cameraLayerID, field: .origin) }
        }
        let definitions = initialDefinitions + Self.staticCameraDefinitions(for: descriptor.camera) + preparedHandleDefinitions
        authoredDefinitionOrder = definitions.map(\.target)
        authoredDefinitionsByTarget = Dictionary(
            uniqueKeysWithValues: definitions.map { ($0.target, $0) }
        )
    }

    /// Rebind an existing prepared property producer to accepted clone targets.
    /// Values remain owned by liveState; no property decoding or second evaluator.
    func projectPreparedTextUserValues(
        from values: [SceneDynamicTarget: SceneDynamicValue],
        previousValue: (SceneDynamicTarget) -> SceneDynamicValue? = { _ in nil }
    ) -> [SceneDynamicTarget: SceneDynamicValue] {
        guard !textTemplateIdentitiesByLayerID.isEmpty else { return values }
        var projected = values
        for (layerID, identity) in textTemplateIdentitiesByLayerID {
            guard let template = textTemplates[identity], template.outerUserInstruction != nil,
                  let value = values[template.sourceTarget] else { continue }
            let target = SceneDynamicTarget.text(layerID: layerID, field: .content)
            if case let .string(text) = value, SceneScriptLayerMutation.acceptsDynamicText(text) {
                projected[target] = value
            } else if case let .string(text)? = previousValue(target),
                      SceneScriptLayerMutation.acceptsDynamicText(text) {
                projected[target] = .string(text)
            } else {
                projected[target] = .string(template.authoredSeed)
            }
        }
        return projected
    }

    /// Interest is the committed template membership, not a catalog-wide scan.
    func preparedTextValues(in snapshot: SceneDynamicSnapshot) -> [Int: String] {
        var values: [Int: String] = [:]
        for layerID in textTemplateIdentitiesByLayerID.keys {
            if case let .string(value)? = snapshot[.text(layerID: layerID, field: .content)]?.value {
                values[layerID] = value
            }
        }
        return values
    }

    func authoredLayer(for id: Int) -> SceneRenderDescriptor.Layer? {
        guard let position = authoredLayerPositions[id] else { return nil }
        return authoredLayers[position]
    }

    func snapshot() -> SceneScriptLayerTopologySnapshot {
        if cachedSnapshotTopologyRevision != topologyRevision {
            cachedSnapshotTopologyRevision = topologyRevision
            cachedDynamicLayers = order.compactMap { dynamicLayersByID[$0] }
        }
        return .init(
            particlePlayback: particlePlayback,
            modelGeometryByID: modelGeometryByID,
            topologyRevision: topologyRevision,
            dynamicLayers: cachedDynamicLayers,
            renderOrderLayerIDs: order,
            destroyedAuthoredLayerIDs: destroyedAuthoredLayerIDs,
            authoredLayerValues: authoredLayerValues
        )
    }

    func apply(
        _ mutations: [SceneScriptLayerMutation]
    ) -> Result<Void, SceneScriptScalarRuntimeFailure> {
        guard mutations.count(where: { $0.kind != .modelUpdate }) <= Self.maximumOwnerMutationWork else {
            return .failure(.mutationOverflow("frame layer mutation budget exceeded"))
        }
        return apply(mutations, publishingTopologyRevision: true).map { _ in () }
    }

    nonisolated private struct AppliedChanges {
        let requiresRetirement: Bool
    }

    private func apply(
        _ mutations: [SceneScriptLayerMutation],
        publishingTopologyRevision: Bool,
        deferringFinalization: Bool = false
    ) -> Result<AppliedChanges, SceneScriptScalarRuntimeFailure> {
        var candidateOrder = order
        var candidateLayers = dynamicLayersByID
        var candidateMeshes = modelGeometryByID
        var candidateCreators = dynamicLayerCreatorTargetsByID
        var candidateTextTemplates = textTemplateIdentitiesByLayerID
        var candidateDestroyedAuthoredLayerIDs = destroyedAuthoredLayerIDs
        var candidateAuthoredValues = authoredLayerValues
        var candidateDefinitionOrder = authoredDefinitionOrder
        var candidateDefinitions = authoredDefinitionsByTarget
        var authoredTargets = Set<SceneDynamicTarget>()
        // Values and membership validate locally. Only the domain journal
        // projects render order after the accepted owner set has settled.
        var requiresRetirement = false
        var orderChanged = false
        for mutation in mutations where mutation.kind != .modelUpdate {
            let usesDescriptorTransform = mutation.isDynamic
                && (mutation.kind == .upsert || mutation.isNewborn)
            let transformIsValid = [mutation.origin, mutation.scale, mutation.angles].allSatisfy {
                usesDescriptorTransform
                    ? Float($0.x).isFinite && Float($0.y).isFinite && Float($0.z).isFinite
                    : $0.x.isFinite && $0.y.isFinite && $0.z.isFinite
            }
            guard transformIsValid else {
                return .failure(.invalidArgument("invalid layer transform mutation"))
            }
            if !mutation.isDynamic {
                guard let authoredLayer = authoredLayer(for: mutation.layerID),
                      mutation.fields.isSubset(of: .authoredFields) else {
                    return .failure(.invalidArgument("invalid authored layer mutation"))
                }
                if mutation.kind == .destroy {
                    guard mutation.fields.isEmpty, mutation.orderIndex >= 0,
                          !candidateDestroyedAuthoredLayerIDs.contains(mutation.layerID) else {
                        return .failure(.invalidArgument(
                            "invalid authored layer destroy"
                        ))
                    }
                    candidateDestroyedAuthoredLayerIDs.insert(mutation.layerID)
                    requiresRetirement = true
                    candidateAuthoredValues = candidateAuthoredValues.filter {
                        Self.layerID(for: $0.key, cameraOriginInputLayerID: cameraOriginInputLayerID) != mutation.layerID
                    }
                    continue
                }
                // Sort participation lives in the owner-effect package, so a
                // sort DTO can merge with attributes or be trimmed by a return.
                if mutation.fields.isEmpty {
                    guard mutation.kind == .upsert,
                          mutation.orderIndex >= 0,
                          !candidateDestroyedAuthoredLayerIDs.contains(
                              mutation.layerID
                          ),
                          candidateOrder.contains(mutation.layerID) else {
                        return .failure(.invalidArgument(
                            "invalid authored layer sort"
                        ))
                    }
                    continue
                }
                guard mutation.kind == .upsert,
                      !candidateDestroyedAuthoredLayerIDs.contains(
                          mutation.layerID
                      ),
                      !mutation.fields.isEmpty else {
                    return .failure(.invalidArgument(
                        "invalid authored layer mutation"
                    ))
                }
                let values: [(
                    SceneScriptLayerMutation.Fields,
                    SceneDynamicLayerField,
                    SIMD3<Double>
                )] = [
                    (.origin, .origin, mutation.origin),
                    (.scale, .scale, mutation.scale),
                    (.angles, .angles, mutation.angles),
                    (.color, .color, mutation.color),
                ]
                for (field, targetField, value) in values where mutation.fields.contains(field) {
                    let target: SceneDynamicTarget = targetField == .color
                        && authoredLayer.contentKind == "text"
                        ? .text(layerID: mutation.layerID, field: .color)
                        : Self.authoredTransformTarget(layerID: mutation.layerID, field: targetField,
                            cameraOriginInputLayerID: cameraOriginInputLayerID)
                    if target == .camera(.origin),
                       !SceneDefault2DCameraInputProfile.acceptsOrigin([value.x, value.y, value.z],
                           nearZ: cameraOriginClipSpan.nearZ, farZ: cameraOriginClipSpan.farZ) {
                        return .failure(.invalidArgument("invalid default 2D camera origin mutation"))
                    }
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument(
                            "conflicting authored layer mutation target"
                        ))
                    }
                    candidateAuthoredValues[target] = .vector3(
                        value.x, value.y, value.z
                    )
                    Self.ensureDefinition(
                        for: target,
                        layer: authoredLayer,
                        cameraOriginInputLayerID: cameraOriginInputLayerID,
                        order: &candidateDefinitionOrder,
                        definitions: &candidateDefinitions
                    )
                }
                if mutation.fields.contains(.alpha) {
                    guard mutation.alpha.isFinite else {
                        return .failure(.invalidArgument("invalid authored layer alpha"))
                    }
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .alpha)
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("conflicting authored layer mutation target"))
                    }
                    candidateAuthoredValues[target] = .scalar(mutation.alpha)
                    Self.ensureDefinition(for: target, layer: authoredLayer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
                if !mutation.fields.intersection(.particleInstance).isEmpty {
                    guard authoredLayer.contentKind == "particle" else {
                        return .failure(.invalidArgument("invalid authored particle instance target"))
                    }
                    for (target, value) in mutation.particleValues {
                        guard authoredTargets.insert(target).inserted else {
                            return .failure(.invalidArgument("conflicting authored particle instance target"))
                        }
                        candidateAuthoredValues[target] = value
                        Self.ensureDefinition(for: target, layer: authoredLayer,
                            order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                    }
                }
                if mutation.fields.contains(.volume) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .volume)
                    guard authoredLayer.contentKind == "sound", mutation.volume.isFinite,
                          candidateDefinitions[target] != nil else {
                        return .failure(.invalidArgument("invalid authored Sound volume"))
                    }
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("conflicting authored layer mutation target"))
                    }
                    candidateAuthoredValues[target] = .scalar(mutation.volume)
                }
                if mutation.fields.contains(.color),
                   ![mutation.color.x, mutation.color.y, mutation.color.z]
                    .allSatisfy({ $0.isFinite }) {
                    return .failure(.invalidArgument("invalid authored layer color"))
                }
                if mutation.fields.contains(.imageAlignment) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: .imageAlignment)
                    guard authoredLayer.isImageRenderable || authoredLayer.textStyle != nil, let alignment = mutation.imageAlignment,
                          authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("invalid authored image alignment target"))
                    }
                    candidateAuthoredValues[target] = .string(alignment)
                    Self.ensureDefinition(for: target, layer: authoredLayer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
                let consumesPerspective = perspectiveReplayRootIDs.contains(authoredLayer.id)
                    || (authoredLayer.hasPerspectiveGeometryConsumer
                        && (authoredLayer.utilityLayer == nil || supportsCompositionPerspective))
                if mutation.fields.contains(.perspective),
                   (mutation.perspective == nil || (!consumesPerspective
                    && mutation.perspective != authoredLayer.usesPerspective)) {
                    return .failure(.invalidArgument("layer has no perspective geometry consumer"))
                }
                for (flag, field, value): (SceneScriptLayerMutation.Fields, SceneDynamicLayerField, Bool)
                    in [(.visibility, .visibility, mutation.visible), (.solid, .solid, mutation.solid),
                        (.perspective, .perspective, mutation.perspective ?? false)]
                    where mutation.fields.contains(flag)
                        && (flag != .perspective || consumesPerspective) {
                    let target = SceneDynamicTarget.layer(layerID: mutation.layerID, field: field)
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("conflicting authored layer mutation target"))
                    }
                    candidateAuthoredValues[target] = .bool(value)
                    Self.ensureDefinition(for: target, layer: authoredLayer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
                guard mutation.fields.contains(.effectVisibility) == !mutation.effectVisibilities.isEmpty else {
                    return .failure(.invalidArgument("invalid effect visibility mutation fields"))
                }
                for (key, scalar) in mutation.effectProperties where authoredLayer.effects.indices.contains(key.index) {
                    for pass in authoredLayer.effects[key.index].passes {
                        let target = SceneDynamicTarget.effectConstant(layerID: mutation.layerID,
                            effectIndex: key.index, passIndex: pass.passIndex, name: key.name)
                        guard candidateDefinitions[target] != nil else { continue }
                        guard authoredTargets.insert(target).inserted else {
                            return .failure(.invalidArgument("conflicting effect property mutation"))
                        }
                        candidateAuthoredValues[target] = .scalar(scalar)
                    }
                }
                for (effectIndex, visible) in mutation.effectVisibilities {
                    guard authoredLayer.effects.indices.contains(effectIndex) else {
                        return .failure(.invalidArgument("effect visibility index outside layer"))
                    }
                    let target = SceneDynamicTarget.effectVisibility(layerID: mutation.layerID, effectIndex: effectIndex)
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("conflicting effect visibility mutation"))
                    }
                    candidateAuthoredValues[target] = .bool(visible)
                    Self.ensureDefinition(for: target, layer: authoredLayer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
                if mutation.fields.contains(.text) {
                    guard authoredLayer.contentKind == "text",
                          authoredLayer.text != nil,
                          authoredLayer.textStyle != nil,
                          SceneScriptLayerMutation.acceptsDynamicText(mutation.text),
                          !mutation.text.contains("\0") else {
                        return .failure(.invalidArgument(
                            "invalid authored text layer mutation"
                        ))
                    }
                    let target = SceneDynamicTarget.text(
                        layerID: mutation.layerID, field: .content
                    )
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument(
                            "conflicting authored layer mutation target"
                        ))
                    }
                    candidateAuthoredValues[target] = .string(mutation.text)
                    Self.ensureDefinition(
                        for: target,
                        layer: authoredLayer,
                        order: &candidateDefinitionOrder,
                        definitions: &candidateDefinitions
                    )
                }
                if mutation.fields.contains(.pointSize) {
                    let target = SceneDynamicTarget.text(layerID: mutation.layerID, field: .pointSize)
                    guard authoredLayer.contentKind == "text", authoredLayer.textStyle != nil,
                          SceneScriptValueOwner.acceptsScalar(mutation.pointSize, for: target) else {
                        return .failure(.invalidArgument("invalid authored text point size mutation"))
                    }
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument("conflicting authored layer mutation target"))
                    }
                    candidateAuthoredValues[target] = .scalar(mutation.pointSize)
                    Self.ensureDefinition(for: target, layer: authoredLayer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
                if mutation.fields.contains(.font) {
                    guard authoredLayer.contentKind == "text",
                          authoredLayer.textStyle != nil,
                          !mutation.font.isEmpty,
                          mutation.font.utf8.count <= 1_024,
                          !mutation.font.contains("\0") else {
                        return .failure(.invalidArgument(
                            "invalid authored text font mutation"
                        ))
                    }
                    let target = SceneDynamicTarget.text(
                        layerID: mutation.layerID, field: .font
                    )
                    guard authoredTargets.insert(target).inserted else {
                        return .failure(.invalidArgument(
                            "conflicting authored layer mutation target"
                        ))
                    }
                    candidateAuthoredValues[target] = .string(mutation.font)
                    Self.ensureDefinition(
                        for: target,
                        layer: authoredLayer,
                        order: &candidateDefinitionOrder,
                        definitions: &candidateDefinitions
                    )
                }
                continue
            }
            let pointSizeTarget = SceneDynamicTarget.text(layerID: mutation.layerID, field: .pointSize)
            let hasPointSizeInput = mutation.assetPath == nil && mutation.modelGeometry == nil && (
                mutation.isNewborn || mutation.kind == .destroy || mutation.fields.contains(.pointSize)
                    || candidateDefinitions[pointSizeTarget] != nil
            )
            guard mutation.orderIndex >= 0,
                  mutation.alpha.isFinite,
                  mutation.pointSize.isFinite,
                  hasPointSizeInput || (1...1024).contains(mutation.pointSize),
                  !mutation.fields.contains(.pointSize) || mutation.assetPath == nil,
                  mutation.color.x.isFinite,
                  mutation.color.y.isFinite, mutation.color.z.isFinite,
                  SceneScriptLayerMutation.acceptsDynamicText(mutation.text),
                  mutation.font.utf8.count <= 1_024 else {
                return .failure(.invalidArgument("invalid dynamic layer mutation"))
            }
            guard authoredLayerPositions[mutation.layerID] == nil else {
                return .failure(.invalidArgument("dynamic layer identity collides with authored layer"))
            }
            guard !mutation.isNewborn || dynamicLayersByID[mutation.layerID] == nil else {
                return .failure(.staleOwner)
            }
            if mutation.kind == .destroy {
                if candidateLayers.removeValue(forKey: mutation.layerID) != nil {
                    candidateOrder.removeAll { $0 == mutation.layerID }
                    orderChanged = true
                    candidateCreators.removeValue(forKey: mutation.layerID)
                    candidateTextTemplates.removeValue(forKey: mutation.layerID)
                    candidateDefinitionOrder.removeAll {
                        Self.layerID(for: $0, cameraOriginInputLayerID: cameraOriginInputLayerID) == mutation.layerID
                    }
                    candidateDefinitions = candidateDefinitions.filter {
                        Self.layerID(for: $0.key, cameraOriginInputLayerID: cameraOriginInputLayerID) != mutation.layerID
                    }
                    candidateAuthoredValues = candidateAuthoredValues.filter {
                        Self.layerID(for: $0.key, cameraOriginInputLayerID: cameraOriginInputLayerID) != mutation.layerID
                    }
                } else if !mutation.isNewborn {
                    return .failure(.staleOwner)
                }
                // An unpublished parent can still leave children in this plan.
                requiresRetirement = true
                if !mutation.isNewborn { continue }
            }
            let existingLayer = candidateLayers[mutation.layerID]
            let layer: SceneRenderDescriptor.Layer
            if let existingLayer {
                layer = existingLayer
            } else {
                if let size = mutation.size {
                    guard mutation.assetPath != nil, size.x > 0, size.y > 0,
                          Float(size.x).isFinite, Float(size.y).isFinite else {
                        return .failure(.invalidArgument("invalid dynamic image dimensions"))
                    }
                }
                let prepared: SceneRenderDescriptor.Layer?
                if let assetPath = mutation.assetPath {
                    guard let template = preparedResourceLayerTemplates[assetPath.lowercased()] else {
                        return .failure(.invalidArgument("prepared resource layer is not launch-ready"))
                    }
                    guard template.kind != .composition || supportsCompositionPerspective else {
                        return .failure(.invalidArgument("composition requires an orthographic canvas"))
                    }
                    prepared = .preparedResourceLayer(mutation, template: template)
                } else if let geometry = mutation.modelGeometry {
                    guard mutation.isNewborn, geometry.vertices != nil else {
                        return .failure(.invalidArgument("script model geometry is unavailable"))
                    }
                    prepared = .scriptModel(mutation, identity: geometry.identity)
                } else {
                    prepared = .dynamicText(mutation)
                }
                guard let prepared else {
                    return .failure(.invalidArgument("dynamic layer is invalid"))
                }
                layer = prepared
            }
            let textTemplate = mutation.textTemplateIdentity == 0 ? nil : textTemplates[mutation.textTemplateIdentity]
            if mutation.textTemplateIdentity != 0 {
                guard mutation.assetPath == nil, textTemplate != nil,
                      candidateTextTemplates[mutation.layerID].map({
                          $0 == mutation.textTemplateIdentity
                      }) ?? true else {
                    return .failure(.invalidArgument("dynamic text template identity is unavailable"))
                }
            } else if candidateTextTemplates[mutation.layerID] != nil {
                return .failure(.invalidArgument("dynamic text template identity changed"))
            }
            // A destroyed birth still qualifies its resource, but publishes
            // no layer, definitions or creator into the final topology.
            guard mutation.kind == .upsert else { continue }
            if candidateLayers[mutation.layerID] == nil {
                candidateOrder.append(mutation.layerID)
                orderChanged = true
                if let creator = mutation.ownerTarget {
                    candidateCreators[mutation.layerID] = creator
                    requiresRetirement = requiresRetirement || (Self.layerID(for: creator,
                        cameraOriginInputLayerID: cameraOriginInputLayerID)
                        .map(candidateDestroyedAuthoredLayerIDs.contains) ?? false)
                }
            }
            if let template = textTemplate, existingLayer == nil {
                candidateTextTemplates[mutation.layerID] = mutation.textTemplateIdentity
                let definition = template.definition(layerID: mutation.layerID)
                if candidateDefinitions[definition.target] == nil {
                    candidateDefinitionOrder.append(definition.target)
                    candidateDefinitions[definition.target] = definition
                }
            }
            // A template's String producer owns callback results. Only an
            // explicit text setter may replace its current typed input.
            let includesContent = textTemplate == nil
                || (existingLayer != nil && mutation.fields.contains(.text))
            for (target, value) in Self.dynamicValues(
                from: mutation, isText: layer.contentKind == "text", includesContent: includesContent
            ) {
                candidateAuthoredValues[target] = value
                if existingLayer == nil || target == .layer(layerID: layer.id, field: .perspective)
                    || target == .layer(layerID: layer.id, field: .imageAlignment) {
                    Self.ensureDefinition(for: target, layer: layer,
                        order: &candidateDefinitionOrder, definitions: &candidateDefinitions)
                }
            }
            if let geometry = mutation.modelGeometry {
                candidateMeshes[geometry.identity] = candidateMeshes[geometry.identity]?.merging(with: geometry) ?? geometry
            }
            if existingLayer == nil {
                candidateLayers[mutation.layerID] = layer
            }
        }
        for mutation in mutations where mutation.kind == .modelUpdate {
            if let geometry = mutation.modelGeometry, let current = candidateMeshes[geometry.identity] {
                candidateMeshes[geometry.identity] = current.merging(with: geometry)
            }
        }
        if !deferringFinalization {
            let projected: [Int]?
            switch projectedLayerOrder(for: candidateOrder, accepting: []) {
            case let .success(value): projected = value
            case let .failure(failure): return .failure(failure)
            }
            orderChanged = orderChanged || projected != nil || requiresRetirement
            Self.finalizeTopology(requiresRetirement: requiresRetirement, projectedOrder: projected,
                destroyedAuthoredLayerIDs: candidateDestroyedAuthoredLayerIDs, authoredLayerPositions: authoredLayerPositions,
                cameraOriginInputLayerID: cameraOriginInputLayerID,
                order: &candidateOrder, layers: &candidateLayers, creators: &candidateCreators,
                definitionOrder: &candidateDefinitionOrder, definitions: &candidateDefinitions,
                values: &candidateAuthoredValues)
        }
        // Value-only owner edits reuse the already admitted order.
        if orderChanged || !hasUniqueAuthoredOrder {
            let ids = Set(candidateOrder)
            guard ids.count == candidateOrder.count,
                  candidateLayers.keys.allSatisfy(ids.contains) else {
                return .failure(.mutationOverflow("dynamic layer topology budget exceeded"))
            }
        }
        let dynamicTopologyChanged = publishingTopologyRevision && orderChanged
            && Self.dynamicTopologyChanged(currentOrder: order, currentLayers: dynamicLayersByID,
                candidateOrder: candidateOrder, candidateLayers: candidateLayers)
        order = candidateOrder
        dynamicLayersByID = candidateLayers
        modelGeometryByID = requiresRetirement
            ? retainingModelGeometry(candidateMeshes, usedBy: candidateLayers)
            : candidateMeshes
        dynamicLayerCreatorTargetsByID = candidateCreators
        textTemplateIdentitiesByLayerID = requiresRetirement
            ? candidateTextTemplates.filter { candidateLayers[$0.key] != nil }
            : candidateTextTemplates
        destroyedAuthoredLayerIDs = candidateDestroyedAuthoredLayerIDs
        authoredLayerValues = candidateAuthoredValues
        authoredDefinitionOrder = candidateDefinitionOrder
        authoredDefinitionsByTarget = candidateDefinitions
        if dynamicTopologyChanged {
            topologyRevision &+= 1
        }
        return .success(.init(requiresRetirement: requiresRetirement))
    }

    /// Raw C positions include authored tombstones and creator copies until the
    /// shared commit boundary. Place all surviving and deferred slots first,
    /// then remove retired identities in one projection, across all peer owners.
    private static func finalizeTopology(
        requiresRetirement: Bool, projectedOrder: [Int]?,
        destroyedAuthoredLayerIDs: Set<Int>, authoredLayerPositions: [Int: Int], cameraOriginInputLayerID: Int?,
        order: inout [Int],
        layers: inout [Int: SceneRenderDescriptor.Layer],
        creators: inout [Int: SceneDynamicTarget],
        definitionOrder: inout [SceneDynamicTarget],
        definitions: inout [SceneDynamicTarget: SceneDynamicTargetDefinition],
        values: inout [SceneDynamicTarget: SceneDynamicValue]
    ) {
        if let projectedOrder { order = projectedOrder }
        guard requiresRetirement else { return }
        var childrenByCreatorLayer: [Int: [Int]] = [:]
        var retired = destroyedAuthoredLayerIDs
        var queue: [Int] = []
        for (id, creator) in creators {
            guard let parent = layerID(for: creator, cameraOriginInputLayerID: cameraOriginInputLayerID) else { continue }
            if destroyedAuthoredLayerIDs.contains(parent) || (authoredLayerPositions[parent] == nil && layers[parent] == nil) {
                if retired.insert(id).inserted { queue.append(id) }
            } else {
                childrenByCreatorLayer[parent, default: []].append(id)
            }
        }
        var index = 0
        while index < queue.count {
            let id = queue[index]
            index += 1
            layers.removeValue(forKey: id)
            creators.removeValue(forKey: id)
            for child in childrenByCreatorLayer[id, default: []] where retired.insert(child).inserted {
                queue.append(child)
            }
        }
        guard !retired.isEmpty else { return }
        order.removeAll(where: retired.contains)
        definitionOrder.removeAll { target in
            layerID(for: target, cameraOriginInputLayerID: cameraOriginInputLayerID).map(retired.contains) ?? false
        }
        definitions = definitions.filter { target, _ in
            !(layerID(for: target, cameraOriginInputLayerID: cameraOriginInputLayerID).map(retired.contains) ?? false)
        }
        values = values.filter { target, _ in
            !(layerID(for: target, cameraOriginInputLayerID: cameraOriginInputLayerID).map(retired.contains) ?? false)
        }
    }

    /// Product frame commit keeps each VM owner atomic while allowing
    /// disjoint owners to survive a bad peer mutation. Owners commit at their
    /// first-authored position; a later owner that writes the same authored
    /// field replaces the earlier value, and no cross-owner arbitration state
    /// is retained.
    func applyIsolatingOwners(
        _ mutations: [SceneScriptLayerMutation]
    ) -> SceneScriptLayerMutationApplyOutcome {
        let plan = preflightIsolatingOwners(mutations)
        commit(plan)
        return plan.outcome
    }

    func preflightIsolatingOwners(
        _ mutations: [SceneScriptLayerMutation],
        topologyOwners: [SceneDynamicTarget: UInt64] = [:]
    ) -> SceneScriptLayerMutationPlan {
        let originalOrder = order
        let originalLayers = dynamicLayersByID
        let originalMeshes = modelGeometryByID
        let originalCreators = dynamicLayerCreatorTargetsByID
        let originalTextTemplates = textTemplateIdentitiesByLayerID
        let originalDestroyedAuthoredLayerIDs = destroyedAuthoredLayerIDs
        let originalValues = authoredLayerValues
        let originalDefinitionOrder = authoredDefinitionOrder
        let originalDefinitions = authoredDefinitionsByTarget
        let outcome = applyIsolatingOwnersToCurrentState(mutations, topologyOwners: topologyOwners)
        let publishCandidate = !outcome.failures.contains { $0.ownerTarget == nil }
        let dynamicTopologyChanged = publishCandidate && Self.dynamicTopologyChanged(
            currentOrder: originalOrder,
            currentLayers: originalLayers,
            candidateOrder: order,
            candidateLayers: dynamicLayersByID
        )
        let rejectedOwners = Set(outcome.failures.lazy.compactMap(\.ownerTarget))
        let plan = SceneScriptLayerMutationPlan(
            particlePlayback: particlePlayback,
            modelGeometryByID: publishCandidate ? modelGeometryByID : originalMeshes,
            outcome: outcome,
            order: publishCandidate ? order : originalOrder,
            dynamicLayersByID: publishCandidate ? dynamicLayersByID : originalLayers,
            dynamicLayerCreatorTargetsByID: publishCandidate ? dynamicLayerCreatorTargetsByID : originalCreators,
            destroyedAuthoredLayerIDs: publishCandidate ? destroyedAuthoredLayerIDs : originalDestroyedAuthoredLayerIDs,
            authoredLayerValues: publishCandidate ? authoredLayerValues : originalValues,
            authoredDefinitionOrder: publishCandidate ? authoredDefinitionOrder : originalDefinitionOrder,
            authoredDefinitionsByTarget: publishCandidate ? authoredDefinitionsByTarget : originalDefinitions,
            dynamicTopologyChanged: dynamicTopologyChanged,
            textTemplateIdentitiesByLayerID: publishCandidate ? textTemplateIdentitiesByLayerID : originalTextTemplates,
            // Unchanged membership cannot retire an old layer or adopt a new text clone.
            retiredDynamicLayerIDs: dynamicTopologyChanged && !originalLayers.isEmpty
                ? Set(originalLayers.keys.lazy.filter { self.dynamicLayersByID[$0] == nil }) : [],
            createdPreparedTextValues: dynamicTopologyChanged ? Dictionary(uniqueKeysWithValues:
                textTemplateIdentitiesByLayerID.keys.lazy.compactMap { [self] layerID in
                    guard originalLayers[layerID] == nil else { return nil }
                    let target = SceneDynamicTarget.text(layerID: layerID, field: .content)
                    let value = authoredLayerValues[target]
                        ?? dynamicLayersByID[layerID]?.text.map(SceneDynamicValue.string)
                    return value.map { (target, $0) }
                }) : [:],
            createdDynamicLayerMutations: publishCandidate ? mutations.filter {
                $0.isDynamic && $0.isNewborn
                    && !($0.ownerTarget.map(rejectedOwners.contains) ?? false)
            } : []
        )
        order = originalOrder
        dynamicLayersByID = originalLayers
        modelGeometryByID = originalMeshes
        dynamicLayerCreatorTargetsByID = originalCreators
        textTemplateIdentitiesByLayerID = originalTextTemplates
        destroyedAuthoredLayerIDs = originalDestroyedAuthoredLayerIDs
        authoredLayerValues = originalValues
        authoredDefinitionOrder = originalDefinitionOrder
        authoredDefinitionsByTarget = originalDefinitions
        return plan
    }

    func preflightOwnerEffects(
        _ effects: [SceneScriptOwnerEffects],
        particleObservations: [Int: SceneParticlePlaybackObservation] = [:]
    ) -> SceneScriptOwnerEffectsAdmission {
        var admitted = effects
        var rejected: [SceneScriptLayerMutationOwnerFailure] = []
        var rejectedTargets = Set<SceneDynamicTarget>()
        var plan: SceneScriptLayerMutationPlan
        while true {
            plan = particlePlaybackPlan(for: admitted, observations: particleObservations,
                layerPlan: preflightIsolatingOwners(admitted.flatMap(\.layerMutations),
                    topologyOwners: Dictionary(admitted.compactMap { effect in
                        effect.layerTopologyOwnerIdentity.map { (effect.ownerTarget, $0) }
                    }, uniquingKeysWith: { _, current in current })))
            guard !plan.outcome.failures.isEmpty else { break }
            var newlyRejected = Set<SceneDynamicTarget>()
            for failure in plan.outcome.failures {
                if let owner = failure.ownerTarget {
                    newlyRejected.insert(owner)
                    rejected.append(failure)
                } else {
                    let affected = admitted.compactMap { candidate in
                        candidate.layerMutations.isEmpty && candidate.layerTopologyOwnerIdentity == nil
                            ? nil : candidate.ownerTarget
                    }
                    newlyRejected.formUnion(affected)
                    rejected.append(contentsOf: affected.map {
                        .init(ownerTarget: $0, failure: failure.failure)
                    })
                }
            }
            newlyRejected.subtract(rejectedTargets)
            guard !newlyRejected.isEmpty else { break }
            rejectedTargets.formUnion(newlyRejected)
            admitted.removeAll {
                rejectedTargets.contains($0.ownerTarget)
            }
        }
        let cameraCommands = admitted.flatMap(\.cameraCommands).sorted {
            $0.callbackEpoch == $1.callbackEpoch
                ? $0.ordinal < $1.ordinal : $0.callbackEpoch < $1.callbackEpoch
        }
        for command in cameraCommands {
            Self.applyCameraCommand(command, to: &plan.authoredLayerValues)
        }
        // An admitted play returns this property to its prepared Timeline,
        // including when the callback also writes it or immediately pauses.
        // Clear only the candidate value: external rejection rebuilds the plan
        // from current state, preserving setters from rejected commands.
        for effect in admitted {
            for mutation in effect.animationMutations where mutation.command == .play {
                plan.authoredLayerValues.removeValue(forKey: mutation.target)
            }
        }
        return .init(
            admittedEffects: admitted,
            rejectedOwners: rejected,
            layerPlan: plan
        )
    }

    /// External command validation can remove an owner whose layer mutations
    /// made a later owner admissible. Rebuild from the original authored order
    /// until command rejection and layer admission reach the same fixed point.
    func preflightOwnerEffectsToFixedPoint(
        _ effects: [SceneScriptOwnerEffects],
        excludingOwners: Set<SceneDynamicTarget> = [],
        particleObservations: [Int: SceneParticlePlaybackObservation] = [:],
        validateParticleTransitions: ([SceneParticlePlaybackTransition]) -> Bool = { $0.isEmpty },
        rejectingParticleTransitions: (SceneScriptLayerMutationPlan, [SceneScriptOwnerEffects], Set<SceneDynamicTarget>) -> Set<SceneDynamicTarget> = { _, _, _ in [] },
        rejectingDependents: (Set<SceneDynamicTarget>) -> Set<SceneDynamicTarget> = { $0 },
        rejectingExternally: ([SceneScriptOwnerEffects], SceneScriptLayerMutationPlan)
            -> Set<SceneDynamicTarget>
    ) -> SceneScriptOwnerEffectsFixedPointAdmission {
        var externallyRejected = excludingOwners
        var dependencySeedFailures: [SceneScriptLayerMutationOwnerFailure] = []
        while true {
            let candidates = externallyRejected.isEmpty ? effects : effects.filter {
                !externallyRejected.contains($0.ownerTarget)
            }
            let admission = preflightOwnerEffects(candidates, particleObservations: particleObservations)
            var newlyRejected = rejectingExternally(admission.admittedEffects, admission.layerPlan)
            if !newlyRejected.isEmpty {
                newlyRejected.formIntersection(admission.admittedEffects.lazy.map(\.ownerTarget))
            }
            if newlyRejected.isEmpty && !validateParticleTransitions(admission.layerPlan.particleTransitions) {
                newlyRejected.formUnion(admission.admittedEffects.filter { !$0.particlePlaybackCommands.isEmpty }.map(\.ownerTarget))
            }
            if newlyRejected.isEmpty {
                newlyRejected.formUnion(rejectingParticleTransitions(
                    admission.layerPlan, admission.admittedEffects,
                    externallyRejected.union(admission.rejectedOwners.compactMap(\.ownerTarget))))
            }
            newlyRejected.subtract(externallyRejected)
            if !newlyRejected.isEmpty {
                externallyRejected.formUnion(newlyRejected)
                continue
            }
            // First settle command/layer validation. A storage reader can have
            // only a typed value, so dependency rejection must not intersect
            // the list of owners that emitted layer/command effects.
            let rejected = externallyRejected.union(admission.rejectedOwners.compactMap(\.ownerTarget))
            let expanded = rejectingDependents(rejected).union(rejected)
            // The union already includes every rejected owner. Its count
            // proves expansion without materializing a difference set.
            guard expanded.count > rejected.count else {
                return .init(admission: .init(
                    admittedEffects: admission.admittedEffects,
                    rejectedOwners: dependencySeedFailures + admission.rejectedOwners,
                    layerPlan: admission.layerPlan
                ), externallyRejectedOwners: externallyRejected)
            }
            // Once the settled plan rejects an owner, its readers cannot reuse
            // the value it produced. Keep that decision while closing further
            // dependency and quota failures; independent admitted peers survive.
            dependencySeedFailures.append(contentsOf: admission.rejectedOwners)
            externallyRejected.formUnion(expanded)
        }
    }

    func commit(_ plan: SceneScriptLayerMutationPlan) {
        // Definitions grow on admitted writes and retire with authored layers.
        // Their stable order is the cheapest complete invalidation key;
        // authored values remain frame-varying state and do not invalidate
        // the launch schema.
        let definitionsChanged = authoredDefinitionOrder
            != plan.authoredDefinitionOrder
        particlePlayback = plan.particlePlayback
        order = plan.order
        dynamicLayersByID = plan.dynamicLayersByID
        modelGeometryByID = plan.modelGeometryByID
        dynamicLayerCreatorTargetsByID = plan.dynamicLayerCreatorTargetsByID
        textTemplateIdentitiesByLayerID = plan.textTemplateIdentitiesByLayerID
        destroyedAuthoredLayerIDs = plan.destroyedAuthoredLayerIDs
        authoredLayerValues = plan.authoredLayerValues
        authoredDefinitionOrder = plan.authoredDefinitionOrder
        authoredDefinitionsByTarget = plan.authoredDefinitionsByTarget
        if plan.dynamicTopologyChanged {
            topologyRevision &+= 1
        }
        if definitionsChanged {
            authoredDefinitionRevision &+= 1
        }
    }

    /// Owners commit in callback order. A later owner that writes the same
    /// authored field replaces the earlier value, mirroring the host property
    /// assignment semantics; an owner's own failure still rolls back only its
    /// batch. No cross-owner value-lane arbitration or second owner is added.
    private func applyIsolatingOwnersToCurrentState(
        _ mutations: [SceneScriptLayerMutation],
        topologyOwners: [SceneDynamicTarget: UInt64]
    ) -> SceneScriptLayerMutationApplyOutcome {
        var ownerOrder: [SceneDynamicTarget?] = []
        var grouped: [SceneDynamicTarget?: [SceneScriptLayerMutation]] = [:]
        for mutation in mutations {
            let owner = mutation.ownerTarget
            if grouped[owner] == nil { ownerOrder.append(owner) }
            grouped[owner, default: []].append(mutation)
        }
        var failures: [SceneScriptLayerMutationOwnerFailure] = []
        var committedMutationCount = 0
        var committedDynamicMutationCount = 0
        var requiresRetirement = false
        for owner in ownerOrder {
            guard let callbacks = grouped[owner] else { continue }
            guard callbacks.count(where: { $0.kind != .modelUpdate }) <= Self.maximumOwnerMutationWork else {
                failures.append(.init(ownerTarget: owner,
                    failure: .mutationOverflow("owner layer mutation budget exceeded")))
                continue
            }
            let batch = SceneScriptLayerMutation.coalescing(callbacks)
            switch apply(batch, publishingTopologyRevision: false, deferringFinalization: true) {
            case let .success(changes):
                requiresRetirement = requiresRetirement || changes.requiresRetirement
                committedMutationCount += batch.count
                committedDynamicMutationCount += batch.filter(\.isDynamic).count
            case let .failure(failure):
                failures.append(.init(
                    ownerTarget: owner, failure: failure
                ))
            }
        }
        let rejected = Set(failures.compactMap(\.ownerTarget))
        let identities = Set(topologyOwners.compactMap { rejected.contains($0.key) ? nil : $0.value })
        let projectedOrder: [Int]?
        switch projectedLayerOrder(for: order, accepting: identities) {
        case let .success(value): projectedOrder = value
        case let .failure(failure):
            return .init(committedMutationCount: 0, committedDynamicMutationCount: 0,
                failures: failures + [.init(ownerTarget: nil, failure: failure)])
        }
        Self.finalizeTopology(requiresRetirement: requiresRetirement, projectedOrder: projectedOrder,
            destroyedAuthoredLayerIDs: destroyedAuthoredLayerIDs, authoredLayerPositions: authoredLayerPositions,
            cameraOriginInputLayerID: cameraOriginInputLayerID,
            order: &order, layers: &dynamicLayersByID, creators: &dynamicLayerCreatorTargetsByID,
            definitionOrder: &authoredDefinitionOrder, definitions: &authoredDefinitionsByTarget,
            values: &authoredLayerValues)
        if requiresRetirement {
            modelGeometryByID = retainingModelGeometry(modelGeometryByID, usedBy: dynamicLayersByID)
            textTemplateIdentitiesByLayerID = textTemplateIdentitiesByLayerID.filter { dynamicLayersByID[$0.key] != nil }
        }
        return .init(
            committedMutationCount: committedMutationCount,
            committedDynamicMutationCount: committedDynamicMutationCount,
            failures: failures
        )
    }

    private func retainingModelGeometry(
        _ geometry: [UInt64: SceneScriptModelGeometry],
        usedBy layers: [Int: SceneRenderDescriptor.Layer]
    ) -> [UInt64: SceneScriptModelGeometry] {
        guard !geometry.isEmpty else { return geometry }
        let live = Set(layers.values.compactMap(\.scriptModelIdentity))
        return geometry.filter { live.contains($0.key) }
    }

    private func projectedLayerOrder(for candidate: [Int], accepting owners: Set<UInt64>)
        -> Result<[Int]?, SceneScriptScalarRuntimeFailure> {
        guard let layerOrderProjection else {
            return owners.isEmpty ? .success(nil)
                : .failure(.invalidArgument("VM layer order projection is unavailable"))
        }
        return layerOrderProjection(owners).flatMap { projected in
            guard projected.map({ Set($0) == Set(candidate) && $0.count == candidate.count }) ?? owners.isEmpty else {
                return .failure(.invalidArgument("candidate layer order identities diverged"))
            }
            return .success(projected)
        }
    }

}
