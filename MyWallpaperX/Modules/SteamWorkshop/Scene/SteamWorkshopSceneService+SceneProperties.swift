import Combine
import Foundation

struct SteamWorkshopScenePropertyContext {
    let catalog: SceneUserPropertyCatalog
    let actionableKeys: Set<String>
    let staticActionableKeys: Set<String>
    let sourceIdentity: ScenePreparedCallbackPropertyReachability.Source?
    let propertyDisplayLocalization: WorkshopPropertyLocalization
    let effectiveValues: [String: SceneUserPropertyValue]
    let definitions: [SceneUserPropertyDefinition]
    let schemeColorIndex: Int?
    let conditionPrograms: [String: SteamWorkshopService.WebDisplayConditionProgram]
    let canvasAspect: CGFloat?
    let freeBackdropBase: [Float]?
    let supportsAudioProcessing: Bool
    let hasSound: Bool
    let supportsMouseParallax: Bool
    private let conditionDefinitions: [SteamWorkshopWebPropertyDefinition]

    init(
        catalog: SceneUserPropertyCatalog,
        actionableKeys: Set<String>,
        effectiveValues: [String: SceneUserPropertyValue],
        callbackPropertyKeys: Set<String> = [],
        sourceIdentity: ScenePreparedCallbackPropertyReachability.Source? = nil,
        propertyDisplayLocalization: WorkshopPropertyLocalization = .empty,
        canvasAspect: CGFloat? = nil,
        freeBackdropBase: [Float]? = nil,
        supportsAudioProcessing: Bool = false,
        hasSound: Bool = false,
        supportsMouseParallax: Bool = false
    ) {
        self.catalog = catalog
        self.staticActionableKeys = actionableKeys
        self.actionableKeys = actionableKeys.union(callbackPropertyKeys)
        self.sourceIdentity = sourceIdentity
        self.propertyDisplayLocalization = propertyDisplayLocalization
        self.canvasAspect = canvasAspect
        self.freeBackdropBase = freeBackdropBase
        self.supportsAudioProcessing = supportsAudioProcessing
        self.hasSound = hasSound
        self.supportsMouseParallax = supportsMouseParallax
        self.effectiveValues = effectiveValues
        let prepared = Self.editorDefinitions(
            in: catalog.definitions,
            actionableKeys: self.actionableKeys,
            localization: propertyDisplayLocalization
        )
        definitions = prepared.definitions
        schemeColorIndex = self.actionableKeys.contains("schemecolor")
            ? prepared.definitions.firstIndex { $0.key == "schemecolor" && $0.kind == .color } : nil
        conditionPrograms = prepared.programs
        // Conditions may read hidden or non-actionable properties and Combo
        // labels. Preserve the complete catalog independently of editor rows.
        conditionDefinitions = catalog.definitions.map { Self.webPropertyDefinition(from: $0) }
    }

    func withCallbackKeys(_ keys: Set<String>) -> Self {
        Self(catalog: catalog, actionableKeys: staticActionableKeys,
             effectiveValues: effectiveValues, callbackPropertyKeys: keys,
             sourceIdentity: sourceIdentity,
             propertyDisplayLocalization: propertyDisplayLocalization,
             canvasAspect: canvasAspect, freeBackdropBase: freeBackdropBase,
             supportsAudioProcessing: supportsAudioProcessing, hasSound: hasSound,
             supportsMouseParallax: supportsMouseParallax)
    }

    func hasSameEditorProjection(as other: Self) -> Bool {
        // Definitions include the authored conditions and options. The source
        // also witnesses the hidden catalog that supplies their inputs.
        sourceIdentity != nil && sourceIdentity == other.sourceIdentity
            && definitions == other.definitions && schemeColorIndex == other.schemeColorIndex
            && propertyDisplayLocalization == other.propertyDisplayLocalization
            && canvasAspect == other.canvasAspect && supportsAudioProcessing == other.supportsAudioProcessing
            && freeBackdropBase == other.freeBackdropBase
            && hasSound == other.hasSound && supportsMouseParallax == other.supportsMouseParallax
    }

    func conditionInputs(
        values: [String: SceneUserPropertyValue]
    ) -> SteamWorkshopService.WebDisplayConditionInputs {
        SteamWorkshopService.WebDisplayConditionInputs(
            values: values.mapValues { Self.webPropertyValue(from: $0) },
            definitions: conditionDefinitions
        )
    }

    private static func editorDefinitions(
        in definitions: [SceneUserPropertyDefinition],
        actionableKeys: Set<String>,
        localization: WorkshopPropertyLocalization
    ) -> (
        definitions: [SceneUserPropertyDefinition],
        programs: [String: SteamWorkshopService.WebDisplayConditionProgram]
    ) {
        var indicesByKey: [String: [Int]] = [:]
        var groups: [Int: Int] = [:]
        var group: Int?
        for (index, definition) in definitions.enumerated() {
            indicesByKey[definition.key, default: []].append(index)
            if definition.kind == .group { group = index }
            if let group { groups[index] = group }
        }
        var selected: Set<Int> = []
        let displayResolver = WorkshopPropertyDisplayResolver(localization: localization)
        var pending: [Int] = []
        func include(_ index: Int) {
            guard selected.insert(index).inserted else { return }
            pending.append(index)
        }
        for (index, definition) in definitions.enumerated() {
            let authoredSeparator = (definition.kind == .text || definition.kind == .group)
                && WorkshopPropertyTextContent(markup: displayResolver.string(definition.title)).segments.contains(.separator)
            let authoredCheckbox = if case .bool? = definition.defaultValue { definition.kind == .bool } else { false }
            if definition.kind == .unsupported || definition.kind == .userShortcut
                || authoredSeparator || authoredCheckbox
                || (definition.kind == .text && definition.runtimeType.isEmpty)
                || (actionableKeys.contains(definition.key)
                && (supportsEditorControl(definition.kind) || definition.kind == .text)) {
                include(index)
            }
        }
        var programs: [String: SteamWorkshopService.WebDisplayConditionProgram] = [:]
        var cursor = 0
        while cursor < pending.count {
            let index = pending[cursor]
            cursor += 1
            let definition = definitions[index]
            if supportsEditorControl(definition.kind) || definition.kind == .unsupported
                || (definition.kind == .text && definition.runtimeType.isEmpty) {
                if let group = groups[index] { include(group) }
                for neighbor in [index - 1, index + 1]
                where definitions.indices.contains(neighbor) && definitions[neighbor].kind == .text {
                    include(neighbor)
                }
            }
            let conditions = [definition.displayCondition]
                + definition.options.map(\.displayCondition)
            for condition in conditions.compactMap({ $0 }) {
                let program = programs[condition] ?? .init(condition)
                programs[condition] = program
                for key in program.referencedPropertyKeys {
                    for dependency in indicesByKey[key] ?? [] {
                        let kind = definitions[dependency].kind
                        // Panel dependencies do not prove a resource consumer.
                        if supportsEditorControl(kind), kind != .sceneTexture {
                            include(dependency)
                        }
                    }
                }
            }
        }
        return (definitions.enumerated().compactMap {
            selected.contains($0.offset) ? $0.element : nil
        }, programs)
    }

    var actionableDefinitions: [SceneUserPropertyDefinition] {
        catalog.definitions.filter {
            ($0.kind == .userShortcut || actionableKeys.contains($0.key))
                && Self.supportsEditorControl($0.kind)
        }
    }

    var hasEditorControls: Bool {
        definitions.contains { Self.supportsEditorControl($0.kind) }
    }

    private static func supportsEditorControl(_ kind: SceneUserPropertyKind) -> Bool {
        switch kind {
        case .bool, .slider, .color, .combo, .textInput, .sceneTexture, .userShortcut:
            return true
        case .text, .group, .unsupported:
            return false
        }
    }

    private static func webPropertyValue(
        from value: SceneUserPropertyValue
    ) -> SteamWorkshopWebPropertyValue {
        switch value {
        case let .string(value): .string(value)
        case let .number(value): .number(value)
        case let .bool(value): .bool(value)
        }
    }

    private static func webPropertyDefinition(
        from definition: SceneUserPropertyDefinition
    ) -> SteamWorkshopWebPropertyDefinition {
        SteamWorkshopWebPropertyDefinition(
            key: definition.key,
            title: definition.title,
            kind: webPropertyKind(from: definition.kind),
            runtimeType: definition.runtimeType,
            order: definition.order,
            minimumValue: definition.minimumValue,
            maximumValue: definition.maximumValue,
            allowsFractionalValues: definition.allowsFractionalValues,
            fractionalPrecision: definition.fractionalPrecision,
            displayCondition: definition.displayCondition,
            directoryMode: nil,
            fileType: nil,
            defaultValue: definition.defaultValue.map { webPropertyValue(from: $0) } ?? .string(""),
            options: definition.options.map {
                SteamWorkshopWebPropertyOption(
                    label: $0.label,
                    value: webPropertyValue(from: $0.value),
                    displayCondition: $0.displayCondition
                )
            }
        )
    }

    private static func webPropertyKind(
        from kind: SceneUserPropertyKind
    ) -> SteamWorkshopWebPropertyKind {
        switch kind {
        case .bool: .toggle
        case .slider: .slider
        case .color: .color
        case .combo: .combo
        case .textInput: .text
        case .text: .label
        case .group: .group
        case .sceneTexture: .file
        case .userShortcut: .unknown
        case .unsupported: .unknown
        }
    }
}

extension SteamWorkshopService {
    private enum ScenePropertyOverrideStore {
        static let defaultsPrefix = "SteamWorkshop.scenePropertyOverrides."
        static let presentationPrefix = "SteamWorkshop.scenePresentation."
    }

    func scenePresentation(for record: SteamWorkshopDownloadRecord) -> ScenePlaybackPresentation {
        let key = ScenePropertyOverrideStore.presentationPrefix + record.id
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(ScenePlaybackPresentation.self, from: data),
              value.isValid else { return .init() }
        return value
    }

    @discardableResult
    func updateScenePresentation(for record: SteamWorkshopDownloadRecord,
                                 edit: (inout ScenePlaybackPresentation) -> Void) -> ScenePlaybackPresentation {
        let previous = scenePresentation(for: record)
        var presentation = previous
        edit(&presentation)
        guard presentation != previous else { return previous }
        let key = ScenePropertyOverrideStore.presentationPrefix + record.id
        if presentation == ScenePlaybackPresentation() { defaults.removeObject(forKey: key) }
        else { defaults.set(try? JSONEncoder().encode(presentation), forKey: key) }
        SceneDaemonClient.shared.updatePresentation(presentation, recordID: record.id)
        return presentation
    }

    nonisolated func scenePropertyOverrides(
        for record: SteamWorkshopDownloadRecord
    ) -> [String: SceneUserPropertyValue] {
        let key = ScenePropertyOverrideStore.defaultsPrefix + record.id
        guard let data = defaults.data(forKey: key),
              let values = try? JSONDecoder().decode([String: SceneUserPropertyValue].self, from: data) else {
            return [:]
        }
        return values
    }

#if DEBUG
    /// Exercises the ordinary preference-backed product entry without leaving
    /// evidence-only values in the selected Debug defaults suite. The normal
    /// request still reads through `scenePropertyOverrides(for:)`; this scope
    /// supplies the isolated startup state in the process argument domain and
    /// restores that volatile domain after the request has captured it.
    func debugRequestSceneRender(
        _ record: SteamWorkshopDownloadRecord,
        temporaryPropertyOverrides overrides: [String: SceneUserPropertyValue]
    ) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        let suiteFlag = "--mwx-debug-user-defaults-suite"
        guard !overrides.isEmpty,
              arguments.contains("--mwx-debug-scene-daemon-client"),
              arguments.contains("--mwx-debug-scene-product-entry"),
              let suiteIndex = arguments.firstIndex(of: suiteFlag),
              arguments.indices.contains(suiteIndex + 1),
              arguments[suiteIndex + 1].hasPrefix(
                "com.songziqiang.MyWallpaperX.Debug."
              ) else {
            return false
        }
        let key = ScenePropertyOverrideStore.defaultsPrefix + record.id
        guard let encodedOverrides = try? JSONEncoder().encode(overrides) else {
            return false
        }
        let domainName = UserDefaults.argumentDomain
        let previousDomain = defaults.volatileDomain(forName: domainName)
        var temporaryDomain = previousDomain
        temporaryDomain[key] = encodedOverrides
        defaults.setVolatileDomain(temporaryDomain, forName: domainName)
        defer {
            defaults.setVolatileDomain(previousDomain, forName: domainName)
        }
        guard scenePropertyOverrides(for: record) == overrides else {
            return false
        }
        requestSceneRender(record, newSelection: false)
        return true
    }
#endif

    func scenePropertyContext(
        for record: SteamWorkshopDownloadRecord,
        sourceFacts: SceneRuntimeSourceFacts
    ) -> SteamWorkshopScenePropertyContext? {
        guard let base = scenePropertyContextBase(for: record, sourceFacts: sourceFacts) else { return nil }
        return base.withCallbackKeys(SceneDaemonClient.shared.preparedCallbackPropertyKeys(
            for: record.id, source: base.sourceIdentity))
    }

    /// Everything except the daemon's active-session callback keys. The heavy
    /// binding/program work runs off the main thread; only this last union
    /// reads daemon state.
    nonisolated func scenePropertyContextBase(
        for record: SteamWorkshopDownloadRecord,
        sourceFacts: SceneRuntimeSourceFacts
    ) -> SteamWorkshopScenePropertyContext? {
        guard record.contentType == .scene,
              let project = sourceFacts.project,
              let document = sourceFacts.sceneDocument,
              let renderDescriptor = sourceFacts.renderDescriptor else {
            return nil
        }
        let materialBindings =
            SceneMaterialPropertyBindingCompiler.compile(
                descriptor: renderDescriptor,
                materialInstancesByLayerID: document.materialInstancesByLayerID
            )
        let materialTargets = Set(materialBindings.map(\.target))
        let bindingReport = document.userPropertyResolution.bindingReport
        let propertyProgram = ScenePropertyBindingCompiler().compile(
            report: .init(bindings: bindingReport.bindings + materialBindings,
                diagnostics: bindingReport.diagnostics),
            catalog: project.userProperties,
            cameraInputLayerID: renderDescriptor.camera.default2DInputLayerID
        ).program
        let propertyDescriptor = ScenePuppetAnimationPropertyPreparation.applyingBindings(
            propertyProgram, report: bindingReport, to: renderDescriptor)
        // Descriptor keys are declarations, not consumers. Base slots retain
        // their prepared provider contract, including instance precedence and
        // fallback validation; effect slots already carry the parser's typed
        // property identity and use the same authored identity boundary as
        // effect scalar controls in this context.
        let baseMaterialProviders = SceneBaseMaterialProviderBindingCompiler.compile(
            descriptor: renderDescriptor,
            materialInstancesByLayerID: document.materialInstancesByLayerID,
            scriptBindings: [],
            materialPropertyTargets: []
        )
        let declaredTextureKeys = Set(renderDescriptor.texturePropertyKeys)
        var modelMaterials: Set<SceneVFSAssetPath> = []
        let modelTextureKeys = renderDescriptor.materialPasses.compactMap { pass -> String? in
            guard pass.passIndex == 0, let path = SceneVFSAssetPath(pass.materialPath),
                  modelMaterials.insert(path).inserted,
                  let bindings = pass.staticModelMaterialBindings, bindings.state != .rejected else { return nil }
            return pass.userTextureInputs.first.flatMap {
                guard let input = $0, input.kind == .property,
                      declaredTextureKeys.contains(input.value) else { return nil }
                return input.value
            }
        }
        let effectTextureKeys = renderDescriptor.layers.flatMap { layer in
            layer.effects.flatMap { effect in
                effect.passes.flatMap { pass -> [String] in
                    guard pass.textureSlots.dropFirst(8).allSatisfy({ $0 == nil }),
                          pass.userTextureInputs.dropFirst(8).allSatisfy({ $0 == nil })
                    else { return [] }
                    return pass.userTextureInputs.prefix(8).compactMap { input in
                        guard let input, input.kind == .property,
                              declaredTextureKeys.contains(input.value),
                              SceneUserPropertyTextureIdentity(
                                propertyKey: input.value, purpose: .premultipliedColor
                              ) != nil else { return nil }
                        return input.value
                    }
                }
            }
        }
        let actionableKeys = Set(
            (
                document.userPropertyResolution.bindingReport.bindings
                    + materialBindings
            ).compactMap { binding in
                supportsScenePropertyTarget(
                    binding.target,
                    in: propertyDescriptor,
                    materialTargets: materialTargets
                ) ? binding.reference.key : nil
            }
        ).union(baseMaterialProviders.userPropertyDemands.map(\.propertyKey))
            .union(effectTextureKeys)
            .union(modelTextureKeys)
        let catalog = project.userProperties
        let sourceIdentity: ScenePreparedCallbackPropertyReachability.Source?
        if let projectWitness = project.sourceWitness, let sceneWitness = document.sourceWitness {
            sourceIdentity = .init(rootPath: project.rootURL.resolvingSymlinksInPath().standardizedFileURL.path,
                projectWitness: projectWitness, sceneWitness: sceneWitness)
        } else { sourceIdentity = nil }
        let canvasAspect: CGFloat?
        if let width = renderDescriptor.camera.orthoWidth, let height = renderDescriptor.camera.orthoHeight,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            canvasAspect = CGFloat(width) / CGFloat(height)
        } else { canvasAspect = nil }
        return SteamWorkshopScenePropertyContext(
            catalog: catalog,
            actionableKeys: actionableKeys,
            effectiveValues: catalog.effectiveValues(overrides: scenePropertyOverrides(for: record)),
            callbackPropertyKeys: [],
            sourceIdentity: sourceIdentity,
            propertyDisplayLocalization: project.propertyDisplayLocalization,
            canvasAspect: canvasAspect,
            freeBackdropBase: renderDescriptor.camera.clearEnabled ? renderDescriptor.camera.clearColor : nil,
            supportsAudioProcessing: project.supportsAudioProcessing,
            hasSound: document.objects.contains { $0.sound.map { !$0.paths.isEmpty } ?? false },
            supportsMouseParallax: renderDescriptor.camera.parallaxEnabled || propertyProgram.instructions.contains {
                $0.target == .camera(.parallaxEnabled)
            }
        )
    }

    func projectedScenePropertyContext(
        _ prepared: SteamWorkshopScenePropertyContext,
        for record: SteamWorkshopDownloadRecord
    ) -> SteamWorkshopScenePropertyContext {
        let callbackKeys = SceneDaemonClient.shared.preparedCallbackPropertyKeys(
            for: record.id, source: prepared.sourceIdentity)
        return SteamWorkshopScenePropertyContext(catalog: prepared.catalog,
            actionableKeys: prepared.staticActionableKeys,
            effectiveValues: prepared.catalog.effectiveValues(overrides: scenePropertyOverrides(for: record)),
            callbackPropertyKeys: callbackKeys, sourceIdentity: prepared.sourceIdentity,
            propertyDisplayLocalization: prepared.propertyDisplayLocalization,
            canvasAspect: prepared.canvasAspect, freeBackdropBase: prepared.freeBackdropBase,
            supportsAudioProcessing: prepared.supportsAudioProcessing,
            hasSound: prepared.hasSound, supportsMouseParallax: prepared.supportsMouseParallax)
    }

    func shouldDisplaySceneProperty(
        _ definition: SceneUserPropertyDefinition,
        inputs: SteamWorkshopService.WebDisplayConditionInputs,
        programs: [String: WebDisplayConditionProgram] = [:]
    ) -> Bool {
        guard let condition = definition.displayCondition else { return true }
        if let program = programs[condition] { return program.evaluate(inputs: inputs) }
        return Self.evaluateWebDisplayCondition(
            condition,
            inputs: inputs
        )
    }

    func visibleScenePropertyOptions(
        for definition: SceneUserPropertyDefinition,
        inputs: SteamWorkshopService.WebDisplayConditionInputs,
        programs: [String: WebDisplayConditionProgram] = [:]
    ) -> [SceneUserPropertyOption] {
        return definition.options.filter { option in
            guard let condition = option.displayCondition else { return true }
            if let program = programs[condition] { return program.evaluate(inputs: inputs) }
            return Self.evaluateWebDisplayCondition(
                condition,
                inputs: inputs
            )
        }
    }

    func updateScenePropertyValue(
        _ value: SceneUserPropertyValue,
        definition: SceneUserPropertyDefinition,
        record: SteamWorkshopDownloadRecord
    ) {
        guard definition.kind != .sceneTexture, definition.kind != .userShortcut else { return }
        scenePropertyCommandRevision &+= 1
        scenePropertyEditRevisions[record.id + "\u{0}" + definition.key] = scenePropertyCommandRevision
        var overrides = scenePropertyOverrides(for: record)
        if definition.defaultValue == value {
            overrides.removeValue(forKey: definition.key)
        } else {
            overrides[definition.key] = value
        }
        saveScenePropertyOverrides(overrides, for: record)
        objectWillChange.send()
        if !PlaybackCommandMultiplexer.shared.dispatch(
            .setProperty(
                [definition.key: value],
                revision: scenePropertyCommandRevision,
                recordID: record.id
            ),
            to: .scene
        ) {
            scheduleActiveScenePropertyRender(for: record)
        }
    }

    func resetScenePropertyValues(
        for record: SteamWorkshopDownloadRecord,
        defaultValues: [String: SceneUserPropertyValue],
        completion: @escaping @MainActor (ScenePlaybackTextureUpdateOutcome) -> Void
    ) {
        updateScenePresentation(for: record) { $0 = .init() }
        let changedKeys = Set(scenePropertyOverrides(for: record).keys)
        scenePropertyCommandRevision &+= 1
        let resetRevision = scenePropertyCommandRevision
        for key in changedKeys {
            scenePropertyEditRevisions[record.id + "\u{0}" + key] = resetRevision
        }
        var textureOutcome: ScenePlaybackTextureUpdateOutcome?
        var shortcutOutcome: ScenePlaybackShortcutUpdateOutcome?
        var restoredDefaults: [String: SceneUserPropertyValue] = [:]
        func finishResetIfReady() {
            guard let textures = textureOutcome, let shortcuts = shortcutOutcome else { return }
            SceneDaemonClient.shared.resetScriptStorage(for: record.id) { [weak self] result in
                guard let self else { completion(.superseded); return }
                if (try? result.get()) == true {
                    self.scenePropertyRenderTask?.cancel()
                    guard self.requestSceneRender(record, newSelection: false) else {
                        completion(.unavailable)
                        return
                    }
                } else {
                    let currentDefaults = restoredDefaults.filter {
                        self.scenePropertyEditRevisions[record.id + "\u{0}" + $0.key] == resetRevision
                    }
                    if !currentDefaults.isEmpty {
                        self.scenePropertyCommandRevision &+= 1
                        if !PlaybackCommandMultiplexer.shared.dispatch(
                            .setProperty(currentDefaults, revision: self.scenePropertyCommandRevision, recordID: record.id),
                            to: .scene
                        ) { self.scheduleActiveScenePropertyRender(for: record) }
                    }
                }
                if case let .failure(error) = result {
                    completion(error is CancellationError ? .superseded : .failed(error.localizedDescription))
                    return
                }
                switch shortcuts {
                case let .failed(message): completion(.failed(message))
                case .superseded: completion(.superseded)
                case .unavailable: completion(.unavailable)
                case .applied: completion(textures)
                }
            }
        }
        resetSceneShortcutProperties(for: record) { outcome in
            shortcutOutcome = outcome
            finishResetIfReady()
        }
        resetSceneTextureProperties(for: record, defaultValues: defaultValues) { [weak self] textureKeys, outcome in
            guard let self else {
                textureOutcome = .superseded
                finishResetIfReady()
                return
            }
            let changedPropertyKeys = changedKeys.subtracting(textureKeys).filter {
                self.scenePropertyEditRevisions[record.id + "\u{0}" + $0] == resetRevision
            }
            defer {
                textureOutcome = outcome
                finishResetIfReady()
            }
            guard !changedPropertyKeys.isEmpty else { return }
            var remaining = self.scenePropertyOverrides(for: record)
            changedPropertyKeys.forEach { remaining.removeValue(forKey: $0) }
            self.saveScenePropertyOverrides(remaining, for: record)
            self.objectWillChange.send()
            restoredDefaults = defaultValues.filter { changedPropertyKeys.contains($0.key) }
        }
    }

    func saveScenePropertyOverrides(
        _ overrides: [String: SceneUserPropertyValue],
        for record: SteamWorkshopDownloadRecord
    ) {
        let key = ScenePropertyOverrideStore.defaultsPrefix + record.id
        guard !overrides.isEmpty else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(overrides) else { return }
        defaults.set(data, forKey: key)
    }

    private func scheduleActiveScenePropertyRender(for record: SteamWorkshopDownloadRecord) {
        guard SceneDaemonClient.shared.hasIntent(for: record.id) else { return }
        scenePropertyRenderTask?.cancel()
        scenePropertyRenderTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled,
                  SceneDaemonClient.shared.hasIntent(for: record.id) else { return }
            self?.requestSceneRender(record, newSelection: false)
        }
    }

    private nonisolated func supportsScenePropertyTarget(
        _ target: SceneUserPropertyBindingTarget,
        in renderDescriptor: SceneRenderDescriptor,
        materialTargets: Set<SceneUserPropertyBindingTarget>
    ) -> Bool {
        switch target {
        case .layerVisibility, .layerAlpha, .text, .soundVolume:
            return true
        case let .layerBrightness(layerID):
            return renderDescriptor.layers.contains {
                $0.id == layerID && $0.supportsUserPropertyImageSourceModulationConsumer
            }
        case let .layerScale(layerID), let .scriptedLayerTransform(layerID, _):
            return renderDescriptor.layers.contains { $0.id == layerID }
        case let .cameraPathZoom(layerID):
            return renderDescriptor.camera.default2DInputLayerID == layerID
        case let .puppetAnimationVisibility(layerID, animationLayerID):
            return renderDescriptor.layers.contains { layer in
                layer.id == layerID && layer.puppetAnimationLayers.contains {
                    $0.id == animationLayerID && $0.visibilityBinding != nil
                }
            }
        case let .particle(layerID, _):
            return renderDescriptor.layers.contains {
                $0.id == layerID && $0.contentKind == "particle"
            }
        case let .layerColor(layerID):
            return renderDescriptor.layers.contains {
                $0.id == layerID && $0.supportsUserPropertyLayerColorConsumer
            }
        case let .lightIntensity(layerID):
            return renderDescriptor.layers.contains {
                $0.id == layerID && $0.authoredLightIntensity != nil
            }
        case let .lightRadius(layerID):
            return SceneLightSnapshot.liveConsumerTargets(descriptor: renderDescriptor)
                .contains(.layer(layerID: layerID, field: .radius))
        case .scene:
            return ScenePropertyBindingCompiler.map(target) != nil
        case let .camera(field):
            let normalizedField = field.localizedLowercase
            if [
                "cameraparallax",
                "cameraparallaxamount",
                "cameraparallaxdelay",
                "cameraparallaxmouseinfluence"
            ].contains(normalizedField) {
                return true
            }
            guard [
                "camerashake",
                "camerashakeamplitude",
                "camerashakeroughness",
                "camerashakespeed"
            ].contains(normalizedField),
                  let orthoWidth = renderDescriptor.camera.orthoWidth,
                  let orthoHeight = renderDescriptor.camera.orthoHeight,
                  orthoWidth.isFinite,
                  orthoHeight.isFinite,
                  orthoWidth > 0,
                  orthoHeight > 0 else {
                return false
            }
            return true
        case let .effectVisibility(layerID, effectIndex, effectPath),
             let .shaderValue(layerID, effectIndex, _, _, effectPath):
            return Self.hasAuthoredEffect(
                layerID: layerID,
                effectIndex: effectIndex,
                effectPath: effectPath,
                in: renderDescriptor
            )
        case .materialShaderValue:
            return materialTargets.contains(target)
        case let .scriptProperty(layerID, _):
            return renderDescriptor.layers.contains { $0.id == layerID }
        case .unsupported:
            return false
        }
    }

    private nonisolated static func hasAuthoredEffect(
        layerID: Int,
        effectIndex: Int,
        effectPath: String?,
        in descriptor: SceneRenderDescriptor
    ) -> Bool {
        guard let layer = descriptor.layers.first(where: { $0.id == layerID }),
              layer.effects.indices.contains(effectIndex) else { return false }
        guard let effectPath else { return true }
        let normalize: (String) -> String = {
            $0.replacingOccurrences(of: "\\", with: "/").lowercased()
        }
        return normalize(layer.effects[effectIndex].file) == normalize(effectPath)
    }

}
