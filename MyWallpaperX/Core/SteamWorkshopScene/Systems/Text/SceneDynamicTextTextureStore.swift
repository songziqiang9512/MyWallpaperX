import CoreGraphics
import Foundation
import Metal

nonisolated final class SceneDynamicTextTextureStore: @unchecked Sendable {
    nonisolated struct Snapshot {
        let layerSources: [Int: SceneLayerSourcePublication]
    }

    private let resourceView: SceneResourceView?
    private let device: MTLDevice
    private let onPublication: (@Sendable (SceneDynamicTextTextureStore) -> Void)?
    private let authoredLayerIDs: Set<Int>
    private var authoredFields: [Int: Set<SceneDynamicTextField>]
    private var cloneIDs: Set<Int> = []
    private var topologyRevision: UInt64?
    private var layersByID: [Int: SceneRenderDescriptor.Layer]
    private var activeText: [(SceneRenderDescriptor.Layer, Set<SceneDynamicTextField>)] = []
    private let queue = DispatchQueue(label: "com.mywallpaperx.scene.dynamic-text", qos: .userInitiated)
    private let lock = NSLock()
    private var closed = false
    private let generationState = SceneDynamicTextGenerationState()
    private var currentRasters: [Int: SceneTextTextureLoader.RasterizedTexture]
    private var layerSources: [Int: SceneLayerSourcePublication] = [:]
#if DEBUG
    private var debugLoggedDynamicLayers: Set<Int> = []
#endif

    init(
        descriptor: SceneRenderDescriptor,
        resourceView: SceneResourceView?,
        device: MTLDevice,
        initialRasters: [Int: SceneTextTextureLoader.RasterizedTexture],
        dynamicTextFieldsByLayerID: [Int: Set<SceneDynamicTextField>] = [:],
        onPublication: (@Sendable (SceneDynamicTextTextureStore) -> Void)? = nil
    ) {
        // Authored hidden text can be shown by a later script/property event.
        // Prepare its source once; frame visibility owns actual composition.
        let layers = descriptor.layers.filter {
            $0.contentKind == "text"
                && $0.text != nil
                && $0.textStyle != nil
        }
        self.resourceView = resourceView
        self.device = device
        self.onPublication = onPublication
        self.layersByID = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        authoredLayerIDs = Set(layers.map(\.id))
        self.authoredFields = dynamicTextFieldsByLayerID
        self.currentRasters = initialRasters
        for layer in layers {
            generationState.registerInitial(
                layerID: layer.id,
                signature: Self.signature(
                    for: layer, snapshot: nil,
                    dynamicFields: dynamicTextFieldsByLayerID[layer.id] ?? []
                ),
                isReady: initialRasters[layer.id] != nil
            )
            if let raster = initialRasters[layer.id] {
                layerSources[layer.id] = Self.layerSource(layer.id, raster: raster, generation: 0)
            }
        }
        refreshActiveText()
    }

    func update(
        from snapshot: SceneDynamicSnapshot,
        dynamicLayers: [SceneRenderDescriptor.Layer] = [],
        destroyedAuthoredLayerIDs: Set<Int> = [],
        dynamicTextFieldsByLayerID: [Int: Set<SceneDynamicTextField>] = [:],
        topologyRevision: UInt64? = nil
    ) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        let topologyChanged = topologyRevision.map { $0 != self.topologyRevision } ?? true
        if topologyChanged { self.topologyRevision = topologyRevision }
        var needsRefresh = false
        if topologyChanged && !destroyedAuthoredLayerIDs.isEmpty {
            for layerID in destroyedAuthoredLayerIDs where layersByID[layerID] != nil {
                retireLocked(layerID: layerID)
                needsRefresh = true
            }
        }

        if !needsRefresh, activeText.isEmpty, cloneIDs.isEmpty && (dynamicLayers.isEmpty || !topologyChanged),
            authoredFields.isEmpty && dynamicTextFieldsByLayerID.isEmpty {
            lock.unlock()
            return
        }

        // The frame schema already shares this map until its authored definition
        // revision changes. Only fields losing their last writer need one final
        // authored signature; steady frames walk only actual dynamic text.
        var restoringAuthored: Set<Int> = []
        if authoredFields != dynamicTextFieldsByLayerID {
            for (id, oldFields) in authoredFields where !oldFields.isEmpty
                && dynamicTextFieldsByLayerID[id, default: []].isEmpty {
                if layersByID[id] != nil, authoredLayerIDs.contains(id) { restoringAuthored.insert(id) }
            }
            authoredFields = dynamicTextFieldsByLayerID
            needsRefresh = true
        }

        if topologyChanged && (!dynamicLayers.isEmpty || !cloneIDs.isEmpty) {
            let admitted = dynamicLayers.filter {
                $0.contentKind == "text" && $0.text != nil && $0.textStyle != nil
                    && !authoredLayerIDs.contains($0.id)
            }
            let ids = Set(admitted.lazy.map(\.id))
            if ids != cloneIDs {
                for id in cloneIDs where !ids.contains(id) {
                    retireLocked(layerID: id)
                }
                for layer in admitted where layersByID[layer.id] == nil {
                    layersByID[layer.id] = layer
                    let signature = Self.signature(for: layer, snapshot: snapshot, dynamicFields: Self.allTextFields)
                    if let request = generationState.registerDynamic(layerID: layer.id, signature: signature) {
                        scheduleLocked(request)
                    }
                }
                cloneIDs = ids
                needsRefresh = true
            }
        }
        if needsRefresh { refreshActiveText() }
        let layers = restoringAuthored.isEmpty ? activeText : activeRows(restoringAuthored)
        lock.unlock()
        for (layer, dynamicFields) in layers {
            let signature = Self.signature(
                for: layer, snapshot: snapshot, dynamicFields: dynamicFields
            )
            lock.lock()
            guard !closed else { lock.unlock(); return }
            let request = generationState.schedule(layerID: layer.id, signature: signature)
            if let request { scheduleLocked(request) }
            lock.unlock()
        }
    }

    private func refreshActiveText() {
        activeText = activeRows([])
    }

    private func activeRows(_ restoringAuthored: Set<Int>) -> [(SceneRenderDescriptor.Layer, Set<SceneDynamicTextField>)] {
        layersByID.compactMap { id, layer in
            let fields = authoredLayerIDs.contains(id) ? authoredFields[id, default: []] : Self.allTextFields
            return !fields.isEmpty || restoringAuthored.contains(id) ? (layer, fields) : nil
        }
    }

    private func retireLocked(layerID: Int) {
        layersByID.removeValue(forKey: layerID)
        currentRasters.removeValue(forKey: layerID)
        generationState.unregister(layerID: layerID)
        layerSources.removeValue(forKey: layerID)
    }

    /// The tail runs after every admitted render has returned and released its
    /// temporary font/bitmap bytes. Admission and the tail share the same lock.
    func closeAndDrain(completion: @escaping @Sendable () -> Void) {
        lock.lock()
        closeLocked()
        queue.async { [self] in
            withExtendedLifetime(self) { completion() }
        }
        lock.unlock()
    }

    private func closeLocked() {
        guard !closed else { return }
        closed = true
        generationState.reset()
        // Submitted snapshots still own their textures; a running render only
        // borrows its prepared font. Neither needs this closed store's rasters.
        currentRasters.removeAll()
        layerSources.removeAll()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return .init(layerSources: layerSources)
    }

    private static func layerSource(
        _ layerID: Int, raster: SceneTextTextureLoader.RasterizedTexture, generation: UInt64
    ) -> SceneLayerSourcePublication? {
        let texture = raster.texture
        let size = CGSize(width: texture.width, height: texture.height)
        return SceneLayerSourcePublication(layerID: layerID, publication: .init(
            requestIdentity: .layerSource(layerID),
            candidate: .init(texture: texture,
                identity: .provider(.dynamicText(layerID: layerID)),
                generation: .provider(contentGeneration: generation),
                purpose: .premultipliedColor, content: .color(.resolved(.premultipliedAlpha)),
                physicalSize: size, mappedSize: size, uvTransform: .identity, sampling: .linearClamp),
            contentGeneration: generation),
            renderSizeWH: raster.renderSizeWH, textPlacement: (raster.centerOffsetY, raster.rasterOffsetY))
    }

    deinit {
        lock.lock()
        generationState.reset()
        lock.unlock()
    }

    private func scheduleLocked(_ request: SceneDynamicTextGenerationState.RenderRequest) {
        queue.async { [weak self] in self?.render(request) }
    }

    private func render(_ request: SceneDynamicTextGenerationState.RenderRequest) {
        lock.lock()
        let layer = !closed && generationState.isRendering(request) ? layersByID[request.layerID] : nil
        let preparedFont = currentRasters[request.layerID]?.sourceFont
        lock.unlock()
        guard let layer else { return }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mwx-debug-scene-evidence-dir"),
           let rawDelay = ProcessInfo.processInfo.environment["MWX_SCENE_DEBUG_TEXT_RASTER_DELAY"],
           let delay = Double(rawDelay), delay.isFinite, delay > 0, delay <= 5 {
            Thread.sleep(forTimeInterval: delay)
        }
#endif
        let rendered: SceneTextTextureLoader.RasterizedTexture?
        do {
            let candidate = try SceneTextTextureLoader.makeDynamicTexture(
                for: layer, content: request.signature.content,
                fontPath: request.signature.fontPath, pointSize: request.signature.pointSize,
                colorRGB: request.signature.colorRGB, maxWidth: request.signature.maxWidth,
                horizontalAlignment: request.signature.horizontalAlignment,
                backgroundColorRGB: request.signature.backgroundColorRGB,
                resourceView: resourceView, preparedFont: preparedFont, device: device,
                checkCancellation: { try self.checkRendering(request) })
            try checkRendering(request)
            rendered = candidate
        } catch {
            rendered = nil
#if DEBUG
            NSLog("MWX Scene text layer=%d raster rejected: %@", request.layerID, String(describing: error))
#endif
        }
#if DEBUG
        var debugPublication: (
            layerID: Int,
            generation: UInt64,
            pointSize: Float,
            maxWidth: Float,
            logicalWidth: Float,
            logicalHeight: Float,
            textureWidth: Int,
            textureHeight: Int
        )?
#endif
        lock.lock()
        let completion = generationState.finish(request, succeeded: rendered != nil)
        if completion.accepted, let rendered {
            currentRasters[request.layerID] = rendered
            layerSources[request.layerID] = Self.layerSource(request.layerID, raster: rendered,
                generation: request.generation)
#if DEBUG
            if debugLoggedDynamicLayers.insert(request.layerID).inserted {
                debugPublication = (
                    request.layerID,
                    request.generation,
                    request.signature.pointSize,
                    request.signature.maxWidth,
                    rendered.renderSizeWH[0],
                    rendered.renderSizeWH[1],
                    rendered.texture.width,
                    rendered.texture.height
                )
            }
#endif
        }
        if let next = completion.next { scheduleLocked(next) }
        lock.unlock()
#if DEBUG
        if let debugPublication {
            NSLog(
                "MWX DEBUG SCENE: phase=dynamic-text-published layer=%d generation=%llu pointSize=%.3f maxWidth=%.3f logicalSize=%.3fx%.3f textureSize=%dx%d",
                debugPublication.layerID,
                debugPublication.generation,
                debugPublication.pointSize,
                debugPublication.maxWidth,
                debugPublication.logicalWidth,
                debugPublication.logicalHeight,
                debugPublication.textureWidth,
                debugPublication.textureHeight
            )
        }
#endif
        if completion.accepted, rendered != nil { onPublication?(self) }
    }

    private func checkRendering(_ request: SceneDynamicTextGenerationState.RenderRequest) throws {
        lock.lock()
        let active = !closed && layersByID[request.layerID] != nil
            && generationState.isRendering(request)
        lock.unlock()
        guard active else { throw CancellationError() }
    }

    private static func signature(
        for layer: SceneRenderDescriptor.Layer,
        snapshot: SceneDynamicSnapshot?,
        dynamicFields: Set<SceneDynamicTextField>
    ) -> SceneDynamicTextSignature {
        let authoredStyle = layer.textStyle!
        let content = dynamicFields.contains(.content)
            ? stringValue(
                snapshot?[.text(layerID: layer.id, field: .content)]?.value
            ) ?? layer.text!
            : layer.text!
        let fontPath: String?
        if dynamicFields.contains(.font),
           let value = stringValue(snapshot?[.text(layerID: layer.id, field: .font)]?.value) {
            fontPath = value.isEmpty ? nil : value
        } else {
            fontPath = authoredStyle.fontPath
        }
        let pointSize = dynamicFields.contains(.pointSize)
            ? scalarValue(
                snapshot?[.text(layerID: layer.id, field: .pointSize)]?.value
            ).flatMap(SceneTextDescriptor.renderedPointSize) ?? authoredStyle.pointSize
            : authoredStyle.pointSize
        let color = dynamicFields.contains(.color)
            ? colorValue(
                snapshot?[.text(layerID: layer.id, field: .color)]?.value
            ) ?? authoredStyle.colorRGB
            : authoredStyle.colorRGB
        let maxWidth = authoredStyle.limitWidth
            ? dynamicFields.contains(.maxWidth)
                ? scalarValue(
                    snapshot?[.text(layerID: layer.id, field: .maxWidth)]?.value
                ).map { Float(max(1, min($0, 16_384))) } ?? authoredStyle.maxWidth
                : authoredStyle.maxWidth
            : authoredStyle.maxWidth
        return .init(
            content: content,
            fontPath: fontPath,
            pointSize: pointSize,
            colorRGB: color,
            maxWidth: maxWidth,
            horizontalAlignment: stringValue(snapshot?[.layer(layerID: layer.id, field: .imageAlignment)]?.value)
                ?? authoredStyle.horizontalAlignment,
            backgroundColorRGB: dynamicFields.contains(.backgroundColor)
                ? colorValue(snapshot?[.text(layerID: layer.id, field: .backgroundColor)]?.value) : nil
        )
    }

    private static let allTextFields: Set<SceneDynamicTextField> = [
        .content, .font, .pointSize, .color, .backgroundColor, .maxWidth
    ]

    private static func stringValue(_ value: SceneDynamicValue?) -> String? {
        guard case let .string(string) = value else { return nil }
        return string
    }

    private static func scalarValue(_ value: SceneDynamicValue?) -> Double? {
        guard case let .scalar(number) = value else { return nil }
        return number
    }

    private static func colorValue(_ value: SceneDynamicValue?) -> [Float]? {
        guard case let .vector3(red, green, blue) = value else { return nil }
        return [red, green, blue].map { Float(max(0, min($0, 1))) }
    }
}
