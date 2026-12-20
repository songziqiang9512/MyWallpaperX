// External texture transport and pixel readback; material preparation and draw are production.
@main enum SceneStaticModelNormalChecks {
    static func main() throws {
        let input = try JSONSerialization.jsonObject(with: Data(contentsOf:
            URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
        let root = URL(fileURLWithPath: input["root"] as! String)
        let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
        var rows: [[String: Any]] = []
        for item in input["cases"] as! [[String: Any]] {
            rows.append(try autoreleasepool { try run(item, root: root, device: device, queue: queue) })
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["rows": rows],
            options: [.sortedKeys]), as: UTF8.self))
    }

    static func run(_ item: [String: Any], root: URL, device: MTLDevice,
                    queue: MTLCommandQueue) throws -> [String: Any] {
        let name = item["name"] as! String
        let folder = root.appendingPathComponent(item["producerCase"] as? String ?? name)
        let opacityPass = item["opacityPass"] as? [String: Any]
        func number(_ key: String) -> Float { (item[key] as! NSNumber).floatValue }
        func vector(_ key: String) -> SIMD3<Float> {
            let values = item[key] as! [NSNumber]
            return SIMD3(values[0].floatValue, values[1].floatValue, values[2].floatValue)
        }
        let renamed = item["renamed"] as! Bool
        let modelPath = renamed ? "models/alternate-body.mdl" : "models/input.mdl"
        let materialPath = renamed ? "materials/alternate-surface.json" : "materials/input.json"
        let normalRelative = renamed ? "materials/surface-vectors.png" : "materials/normal.png"
        let combo = Int(number("normalCombo"))
        var combos = ["LIGHTING": item["lighting"] as? Int ?? 1]
        combos.merge(item["mapCombos"] as? [String: Int] ?? [:], uniquingKeysWith: { _, value in value })
        if let gradientCombo = item["gradientCombo"] as? Int { combos["SHADINGGRADIENT"] = gradientCombo }
        if combo >= 0 { combos["NORMALMAP"] = combo }
        let reflection = item["reflection"] as! Bool
        if reflection && combos["REFLECTION"] == nil { combos["REFLECTION"] = 1 }
        var values: [String: SceneDocument.ShaderValue] = [
            "alpha": .init(components: [Double(number("alpha"))]), "roughness": .init(components: [1])]
        for (key, value) in item["constants"] as? [String: Any] ?? [:] {
            let components = (value as? [NSNumber])?.map(\.doubleValue) ?? [(value as! NSNumber).doubleValue]
            values[key] = .init(components: components)
        }
        if item["dynamicBack"] != nil {
            var back = values["tintback"] ?? .init(components: [1, 1, 1])
            back.scriptSource = "export function update(v) { return v; }"
            values["tintback"] = back
        }
        let componentRelative = renamed ? "materials/alternate-components.png" : "materials/components.png"
        var textureSlots: [String?] = [renamed ? "materials/alternate-color.png" : "materials/white.png", normalRelative]
        if item["materialPixels"] != nil { textureSlots.append(componentRelative) }
        let gradientRelative = renamed ? "materials/alternate-ramp.png" : "materials/ramp.png"
        if item["gradientPixels"] != nil,
           !(item["gradientDefault"] as? Bool ?? false) || (item["gradientExplicit"] as? Bool ?? false) {
            textureSlots += Array(repeating: nil, count: 5 - textureSlots.count)
            textureSlots[4] = gradientRelative
        }
        let noiseRelative = renamed ? "materials/alternate-grain.png" : "materials/noise.png"
        if item["noisePixels"] != nil,
           !(item["noiseDefault"] as? Bool ?? false) || (item["noiseExplicit"] as? Bool ?? false) {
            textureSlots += Array(repeating: nil, count: 9 - textureSlots.count)
            textureSlots[8] = noiseRelative
        }
        var primary = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: materialPath,
            textureSlots: textureSlots, combos: combos, constantShaderValues: values)
        if item["gradientUser"] as? Bool == true {
            primary.userTextureInputs = [nil, nil, nil, nil, .init(kind: .property, value: "fixture-ramp")]
        }
        if item["noiseUser"] as? Bool == true {
            primary.userTextureInputs += Array(repeating: nil, count: 9 - primary.userTextureInputs.count)
            primary.userTextureInputs[8] = .init(kind: .property, value: "fixture-noise")
        }
        primary.shaderPath = item["shader"] as? String
        primary.userShaderValues = item["userShaderValues"] as? [String: String] ?? [:]
        primary.cullMode = "nocull"
        primary.blending = item["blending"] as? String ?? (item["additive"] as! Bool ? "additive" : "translucent")
        if let producer = opacityPass {
            let constants = (producer["constantDoubles"] as! [String: [String]]).mapValues {
                SceneDocument.ShaderValue(components: $0.map { Double($0)! })
            }
            primary = .init(materialPath: producer["material"] as! String,
                textureSlots: (producer["textures"] as! [Any]).map { $0 as? String },
                combos: producer["combos"] as! [String: Int], constantShaderValues: constants)
            primary.shaderPath = producer["shaderPath"] as? String
            primary.cullMode = producer["cullMode"] as? String
            primary.blending = producer["blending"] as? String
            primary.depthWrite = producer["depthWrite"] as? String
            primary.staticModelMaterialBindings = .init(
                state: .init(rawValue: producer["bindingState"] as! String)!,
                bindings: (producer["bindings"] as! [[String: Any]]).map {
                    .init(channel: .init(rawValue: $0["channel"] as! String)!,
                        uniformName: $0["uniformName"] as! String, materialKey: $0["materialKey"] as? String,
                        components: ($0["components"] as! [String]).map { Double($0)! })
                }, rejectionReason: producer["bindingReason"] as? String)
        }
        var farPass = SceneRenderDescriptor.MaterialPassDescriptor(materialPath: "materials/far.json",
            textureSlots: ["materials/blue.png"], combos: ["LIGHTING": 0], constantShaderValues: [:])
        farPass.shaderPath = "generic4"; farPass.cullMode = "nocull"; farPass.blending = "normal"
        if opacityPass != nil {
            farPass = .init(materialPath: "materials/far.json", textureSlots: ["materials/blue.png"],
                combos: ["LIGHTING": 1], constantShaderValues: ["roughness": .init(components: [0])])
            farPass.shaderPath = "generic4"; farPass.cullMode = "nocull"; farPass.blending = "normal"
        }
        var near = SceneRenderDescriptor.Layer(id: 7, staticModelPath: modelPath)
        near.utilityLayer = nil; near.usesPerspective = true; near.originXYZ = [0, 0, 0]
        near.alpha = item["layerAlpha"] as? Double ?? 1
        near.scaleXYZ = [vector("scale").x, vector("scale").y, vector("scale").z]
        near.anglesXYZ = [0, 0, number("rotation")]
        var far = SceneRenderDescriptor.Layer(id: 9, staticModelPath: "models/far.mdl")
        let gradientShadow = (item["gradientShadow"] as? Bool ?? false) || opacityPass != nil
        far.utilityLayer = nil; far.usesPerspective = true
        far.originXYZ = [0, 0, opacityPass == nil && gradientShadow ? 20 : 0]
        if opacityPass != nil { far.modelShadowCastIntent = .disabled }
        var layers = [near, far]
        if gradientShadow {
            var shadowLight = SceneRenderDescriptor.Layer(id: 11, contentKind: "object")
            shadowLight.directionalLight = .init(colorRGB: nil, intensity: nil, shadowCastIntent: .enabled)
            layers.append(shadowLight)
        }
        var descriptor = SceneRenderDescriptor(lighting: nil, layers: layers,
            renderOrderLayerIDs: [7, 9], materialPasses: [primary, farPass])
        descriptor.hdrEnabled = item["hdr"] as? Bool ?? false
        descriptor.camera = .init(eye: [0, 0, 160], center: [0, 0, 0], up: [0, 1, 0],
            orthoWidth: nil, orthoHeight: nil, fovDegrees: 60,
            perspectiveOverrideFOVDegrees: nil, nearZ: 0.01, farZ: 1000)
        let loader = try SceneTextureLoader(root: folder, device: device)
        let resourceView = SceneResourceView(projectRootURL: folder, packageRootURL: nil,
            stockAssetsRootURL: item["gradientDefault"] as? Bool == true || item["noiseDefault"] as? Bool == true
                ? folder.appendingPathComponent("stock") : nil)
        let width = Int(number("width")), storage = item["storage"] as! String
        let height = item["normalHeight"] as? Int ?? 1
        let normalLevels = item["normalLevels"] as? [[NSNumber]]
        let format: MTLPixelFormat = storage == "bc5" ? .bc5_rgSnorm
            : storage == "rg" ? .rg8Unorm : .rgba8Unorm
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
            width: storage == "bc5" ? 4 : width, height: storage == "bc5" ? 4 : height,
            mipmapped: normalLevels != nil)
        td.storageMode = .shared; td.usage = .shaderRead
        let normalTexture = device.makeTexture(descriptor: td)!
        let pixels: [UInt8] = storage == "bc5" ? [127, 127, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            : (item["pixels"] as! [NSNumber]).map(\.uint8Value)
        let levels = normalLevels?.map { $0.map(\.uint8Value) } ?? [pixels]
        precondition(levels.count == normalTexture.mipmapLevelCount)
        for (level, bytes) in levels.enumerated() {
            let levelWidth = max(1, td.width >> level), levelHeight = max(1, td.height >> level)
            bytes.withUnsafeBytes { normalTexture.replace(region: MTLRegionMake2D(0, 0, levelWidth, levelHeight),
                mipmapLevel: level, withBytes: $0.baseAddress!, bytesPerRow: storage == "bc5" ? 16
                    : levelWidth * (storage == "rg" ? 2 : 4)) }
        }
        let normalPath = folder.appendingPathComponent(normalRelative).resolvingSymlinksInPath().path
        let sourceFormat = Int(number("format"))
        loader.candidates[normalPath] = .init(texture: normalTexture, identity: .file(path: normalPath),
            generation: .immutable(revision: 1), purpose: .normal, content: .data,
            physicalSize: CGSize(width: td.width, height: td.height), mappedSize: CGSize(width: td.width, height: td.height),
            uvTransform: .init(origin: SIMD2(number("frameOffset"), 0),
                xAxis: SIMD2(number("frameScale"), 0), yAxis: SIMD2(0, 1)),
            sampling: .init(texFlags: (item["nearest"] as! Bool ? 1 : 0)
                | (item["repeat"] as! Bool ? 0 : 2)),
            authoredFormat: sourceFormat >= 0 ? SceneShaderTextureFormat(rawValue: UInt32(sourceFormat)) : nil)
        if let albedoPixels = item["albedoPixels"] as? [NSNumber] {
            let albedoWidth = item["albedoWidth"] as! Int
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                width: albedoWidth, height: 1, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            let texture = device.makeTexture(descriptor: descriptor)!, bytes = albedoPixels.map(\.uint8Value)
            precondition(bytes.count == albedoWidth * 4)
            bytes.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, albedoWidth, 1),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: albedoWidth * 4) }
            let path = folder.appendingPathComponent(textureSlots[0]!).resolvingSymlinksInPath().path
            let uvScale = (item["albedoUVScale"] as? NSNumber)?.floatValue ?? 1
            loader.candidates[path] = .init(texture: texture, identity: .file(path: path),
                generation: .immutable(revision: 1), purpose: .straightAlbedo, content: .color(.resolved(.straightAlpha)),
                physicalSize: CGSize(width: albedoWidth, height: 1), mappedSize: CGSize(width: albedoWidth, height: 1),
                uvTransform: .init(origin: .zero, xAxis: SIMD2(uvScale, 0), yAxis: SIMD2(0, uvScale)),
                sampling: .init(texFlags: 3))
        }
        if let componentPixels = item["materialPixels"] as? [NSNumber] {
            let componentWidth = item["materialWidth"] as? Int ?? 1
            let componentDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                width: componentWidth, height: 1, mipmapped: false)
            componentDescriptor.storageMode = .shared; componentDescriptor.usage = .shaderRead
            let componentTexture = device.makeTexture(descriptor: componentDescriptor)!
            let bytes = componentPixels.map(\.uint8Value)
            precondition(bytes.count == componentWidth * 4)
            bytes.withUnsafeBytes { componentTexture.replace(region: MTLRegionMake2D(0, 0, componentWidth, 1),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: componentWidth * 4) }
            let componentPath = folder.appendingPathComponent(componentRelative).resolvingSymlinksInPath().path
            let header = item["mapHeader"] as? Int ?? 0
            loader.candidates[componentPath] = .init(texture: componentTexture,
                identity: .file(path: componentPath), generation: .immutable(revision: 1), purpose: .mask,
                content: .data, physicalSize: CGSize(width: componentWidth, height: 1),
                mappedSize: CGSize(width: componentWidth, height: 1),
                uvTransform: .init(origin: SIMD2((item["mapOffset"] as? NSNumber)?.floatValue ?? 0, 0),
                    xAxis: SIMD2((item["mapScale"] as? NSNumber)?.floatValue ?? 1, 0), yAxis: SIMD2(0, 1)),
                sampling: header < 0 ? .directImageFallback : .init(texFlags: UInt32(header) << 20
                    | (item["mapNearest"] as? Bool ?? true ? 1 : 0)
                    | (item["mapRepeat"] as? Bool ?? false ? 0 : 2)))
        }
        if let gradientPixels = item["gradientPixels"] as? [NSNumber] {
            let gradientWidth = item["gradientWidth"] as? Int ?? 1
            let gradientHeight = item["gradientHeight"] as? Int ?? 1
            let storage = item["gradientStorage"] as? String ?? "rgba"
            let channels = storage == "r" ? 1 : storage == "rg" ? 2 : 4
            let gradientDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: storage == "r" ? .r8Unorm : storage == "rg" ? .rg8Unorm : .rgba8Unorm,
                width: gradientWidth, height: gradientHeight, mipmapped: false)
            gradientDescriptor.storageMode = .shared; gradientDescriptor.usage = .shaderRead
            let gradientTexture = device.makeTexture(descriptor: gradientDescriptor)!
            let bytes = gradientPixels.map(\.uint8Value)
            precondition(bytes.count == gradientWidth * gradientHeight * channels)
            bytes.withUnsafeBytes { gradientTexture.replace(region: MTLRegionMake2D(0, 0, gradientWidth, gradientHeight),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: gradientWidth * channels) }
            func pair(_ key: String, _ fallback: SIMD2<Float>) -> SIMD2<Float> {
                guard let values = item[key] as? [NSNumber] else { return fallback }
                return SIMD2(values[0].floatValue, values[1].floatValue)
            }
            for url in [folder.appendingPathComponent(gradientRelative),
                        folder.appendingPathComponent("stock/materials/gradient/gradient_toon_smooth.tex")] {
                let path = url.resolvingSymlinksInPath().path
                let format = item["gradientFormat"] as? Int ?? (storage == "r" ? 9 : storage == "rg" ? 8 : 0)
                loader.candidates[path] = .init(texture: gradientTexture, identity: .file(path: path),
                    generation: .immutable(revision: 1), purpose: .mask, content: .data,
                    physicalSize: CGSize(width: gradientWidth, height: gradientHeight),
                    mappedSize: CGSize(width: gradientWidth, height: gradientHeight),
                    uvTransform: .init(origin: pair("gradientOrigin", .zero),
                        xAxis: pair("gradientXAxis", SIMD2(1, 0)), yAxis: pair("gradientYAxis", SIMD2(0, 1))),
                    sampling: .init(texFlags: item["gradientNearest"] as? Bool ?? true ? 3 : 2),
                    authoredFormat: format < 0 ? nil : SceneShaderTextureFormat(rawValue: UInt32(format)))
            }
        }
        if let pixels = item["noisePixels"] as? [NSNumber] {
            let width = item["noiseWidth"] as? Int ?? 1, height = item["noiseHeight"] as? Int ?? 1
            let storage = item["noiseStorage"] as? String ?? "rgba"
            let channels = storage == "r" ? 1 : storage == "rg" ? 2 : 4
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: storage == "bc5" ? .bc5_rgSnorm
                : storage == "r" ? .r8Unorm : storage == "rg" ? .rg8Unorm : .rgba8Unorm,
                width: width, height: height, mipmapped: false)
            td.storageMode = .shared; td.usage = .shaderRead
            let texture = device.makeTexture(descriptor: td)!, bytes = pixels.map(\.uint8Value)
            precondition(bytes.count == (storage == "bc5" ? 16 : width * height * channels))
            bytes.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: storage == "bc5" ? 16 : width * channels) }
            func pair(_ key: String, _ fallback: SIMD2<Float>) -> SIMD2<Float> {
                guard let values = item[key] as? [NSNumber] else { return fallback }
                return SIMD2(values[0].floatValue, values[1].floatValue)
            }
            for url in [folder.appendingPathComponent(noiseRelative),
                        folder.appendingPathComponent("stock/materials/util/noise.tex")] {
                let path = url.resolvingSymlinksInPath().path
                let format = item["noiseFormat"] as? Int ?? (storage == "r" ? 9 : storage == "rg" ? 8 : 0)
                let mapped = pair("noiseMappedSize", SIMD2(Float(width), Float(height)))
                loader.candidates[path] = .init(texture: texture, identity: .file(path: path),
                    generation: .immutable(revision: 1), purpose: .noise, content: .data,
                    physicalSize: CGSize(width: width, height: height),
                    mappedSize: CGSize(width: CGFloat(mapped.x), height: CGFloat(mapped.y)),
                    uvTransform: .init(origin: pair("noiseOrigin", .zero),
                        xAxis: pair("noiseXAxis", SIMD2(1, 0)), yAxis: pair("noiseYAxis", SIMD2(0, 1))),
                    isSpriteSheet: item["noiseSprite"] as? Bool ?? false,
                    sampling: .init(texFlags: (item["noiseNearest"] as? Bool ?? true ? 1 : 0)
                        | (item["noiseRepeat"] as? Bool ?? true ? 0 : 2)),
                    authoredFormat: format < 0 ? nil : SceneShaderTextureFormat(rawValue: UInt32(format)))
            }
        }
        var sources = try prepareModelSources(descriptor, view: resourceView)
        let materialPlan = try ScenePreparedStaticModelResources.compileMaterialPlan(
            descriptor: descriptor, resourceView: resourceView, cancellationCheck: {})
        let assets = try SceneStaticModelAssetInputs(materialPlan: materialPlan, resourceView: resourceView,
            descriptor: descriptor, loader: loader, device: device)
        let resources = try ScenePreparedStaticModelResources.prepare(descriptor: descriptor,
            modelReflectionsEnabled: item["modelReflectionsEnabled"] as? Bool ?? true,
            resourceView: resourceView, device: device, textureLoader: loader,
            materialPlan: materialPlan, albedoStates: assets.launchStates,
            preparedSources: &sources, cancellationCheck: {})
        precondition((opacityPass != nil || resources[7]?.count == 1) && resources[9]?.count == 1,
            "Prepared geometry: " + name)
        let renderer = SceneMetalRenderer(device: device, resources: resources)
        assets.publish(to: renderer.textureRegistry)
        renderer.renderDescriptor = descriptor
        let worlds = SceneLayerWorldFrameResolver.compute(descriptor: descriptor,
            byID: [7: near, 9: far])
        let renderSize = item["renderSize"] as? Int ?? 64
        let camera = SceneParticleCameraFrame(camera: descriptor.camera,
            viewportSize: CGSize(width: renderSize, height: renderSize))
        precondition(camera.defaultsToPerspective && camera.resolvesPerspective(for: near)
            && camera.resolvesPerspective(for: far))
        let center = camera.reverseDepthViewProjection(usesPerspective: true) * worlds[7]! * SIMD4<Float>(0, 0, 0, 1)
        precondition(abs(center.x / center.w) < 0.00001 && abs(center.y / center.w) < 0.00001)
        let ambient = item["ambient"] as! Bool
        let kind = item["lightKind"] as? String ?? "directional"
        let color = item["lightColor"] == nil ? SIMD3<Float>(repeating: 1) : vector("lightColor")
        let intensity = (item["lightIntensity"] as? NSNumber)?.floatValue ?? 2
        let radius = (item["lightRadius"] as? NSNumber)?.floatValue ?? 160
        let direct = item["directLights"] as? Bool ?? (!ambient && !reflection)
        let position: SIMD3<Float> = item["lightPosition"] != nil ? vector("lightPosition")
            : opacityPass == nil ? SIMD3(0, 0, 80) : SIMD3(48, 0, 80)
        let exponent = (item["lightExponent"] as? NSNumber)?.floatValue ?? 2
        let tubes: [SceneLightSnapshot.Tube]
        if direct && kind == "tube" {
            let tube = SceneLightSnapshot.Tube(layerID: 11, position: vector("tubePosition"),
                direction: vector("tubeDirection"), length: number("tubeLength"), color: color,
                intensity: intensity, radius: radius, falloffExponent: exponent)
            tubes = Array(repeating: tube, count: item["tubeCopies"] as? Int ?? 1)
        } else { tubes = [] }
        let lighting = SceneLightSnapshot(ambient: ambient ? SIMD3(repeating: 1) : .zero,
            skylight: .zero, directional: direct && kind == "directional" ? [.init(layerID: 11,
                castsShadow: gradientShadow, directionTowardLight: vector("light"), color: color, intensity: intensity)] : [],
            point: direct && kind == "point" ? [.init(layerID: 11, castsShadow: gradientShadow, position: position,
                color: color, intensity: intensity, radius: radius, falloffExponent: exponent)] : [],
            spot: direct && kind == "spot" ? [.init(layerID: 11, castsShadow: gradientShadow, position: position,
                directionFromLight: item["spotAway"] as? Bool == true ? SIMD3(0, 0, 1) : SIMD3(0, 0, -1),
                color: color, intensity: intensity, radius: radius, innerConeCosine: cos(.pi/6),
                outerConeCosine: cos(.pi/4), outerConeDegrees: 45)] : [],
            tube: tubes, overflowCount: 0)
        let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: renderSize, height: renderSize, mipmapped: false)
        outputDescriptor.storageMode = .shared; outputDescriptor.usage = [.renderTarget, .shaderRead]
        let output = device.makeTexture(descriptor: outputDescriptor)!, cb = queue.makeCommandBuffer()!
        let pass = SceneMainPassEncoder(commandBuffer: cb, target: output,
            clearColor: MTLClearColorMake(item["additive"] as! Bool ? 64.0 / 255.0 : 0, 0, 0, 0), clearEnabled: true)
        let state = SceneMetalRenderer.StaticModelFrame(commandBuffer: cb,
            shadowDimensionLimit: gradientShadow ? SceneShadowQuality.high.directionalDimensionLimit : nil)
        var leases: [SceneParticleDepthTargetLease] = []
        var snapshot = SceneDynamicSnapshot.empty(frameIndex: 1, generation: 1)
        if let components = item["dynamicBack"] as? [NSNumber] {
            let target = SceneDynamicTarget.layer(layerID: 7, field: .color)
            let resolution = SceneDynamicSnapshotResolver().resolve(frameIndex: 1, generation: 1,
                definitions: [.init(target: target, valueType: .vector3, authoredValue: .vector3(1, 1, 1))],
                sceneScriptValues: [target: .vector3(components[0].doubleValue,
                    components[1].doubleValue, components[2].doubleValue)])
            precondition(resolution.diagnostics.isEmpty)
            snapshot = resolution.snapshot
        }
        let shadowPool = gradientShadow ? SceneOffscreenTexturePool(device: device,
            pixelFormat: .bgra8Unorm, residentByteBudget: 64 * 1024 * 1024) : nil
        if let pool = shadowPool {
            let visible: Set<Int> = [7, 9]
            let candidates = renderer.shadowDrawCandidates(orderedLayers: [near, far], visible: visible,
                worldFrames: worlds, snapshot: snapshot, groups: nil)!
            let lights: [SceneLightSnapshot.ShadowLight] = kind == "directional"
                ? [.directional(lighting.directional[0])] : kind == "point"
                ? [.point(lighting.point[0])] : [.spot(lighting.spot[0])]
            renderer.prepareModelShadow(state: state, candidates: candidates,
                lights: lights, orderedLayers: [near, far], visible: visible,
                batches: [:], particlePipeline: nil, mainPass: pass, groups: nil, pool: pool,
                commandBuffer: cb, leases: &leases, mandatoryCapacity: { true }, recordsEvidence: false, cameraFrame: camera)
            precondition(opacityPass != nil || state.shadows.count == 1)
        }
        if reflection {
            let reflectionDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                width: 64, height: 64, mipmapped: false)
            reflectionDescriptor.storageMode = .shared; reflectionDescriptor.usage = .shaderRead
            let colorBands = device.makeTexture(descriptor: reflectionDescriptor)!
            let bytes = (0..<64 * 64).flatMap { pixel -> [UInt8] in
                pixel % 64 < 32 ? [255, 0, 0, 255] : [0, 0, 255, 255]
            }
            bytes.withUnsafeBytes { colorBands.replace(region: MTLRegionMake2D(0, 0, 64, 64),
                mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 256) }
            _ = state.sharedDepth(pass: pass, pool: renderer.staticModelDepthTargetPool,
                device: device, commandBuffer: cb, leases: &leases)
            let encoder = state.sceneDepthEncoder(pass: pass, commandBuffer: cb)!
            let draw = renderer.staticModelDraws(layer: near, worldFrames: worlds, snapshot: snapshot)!.first!
            precondition(resources.pipeline!.draw(mesh: draw.mesh, texture: draw.texture,
                colorTextureIsPremultiplied: false, materialMap: draw.entry.materialMap, normalMap: draw.entry.normalMap,
                gradient: draw.entry.gradient, pigment: draw.entry.pigment, modelMatrix: draw.world,
                normalMatrix: draw.normalMatrix, viewProjection: camera.reverseDepthViewProjection(usesPerspective: true),
                cameraPosition: camera.perspectiveEyePosition, textureFrame: draw.textureFrame,
                sampling: draw.sampling, layerAlpha: draw.alpha, material: draw.material,
                additiveRGB: item["additive"] as! Bool,
                lighting: lighting, writesDepth: true, reflectionTexture: colorBands,
                commandBuffer: cb, encoder: encoder))
        } else { for layer in opacityPass != nil ? [far, near] : item["far"] as! Bool ? [near, far] : [near] {
            _ = renderer.drawStaticModel(layer: layer, state: state, worldFrames: worlds,
                frameContext: .init(dynamicValues: snapshot), cameraFrame: camera, lighting: lighting,
                pass: pass, commandBuffer: cb, leases: &leases)
        } }
        let depth = state.sharedDepth(pass: pass, pool: renderer.staticModelDepthTargetPool,
            device: device, commandBuffer: cb, leases: &leases).lease!.texture
        precondition(pass.finishEnsuringClear())
        let readback = device.makeBuffer(length: 256, options: .storageModeShared)!
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: depth, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: .init(x: 32, y: 32, z: 0), sourceSize: .init(width: 1, height: 1, depth: 1),
            to: readback, destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        var shadowReadback: MTLBuffer?
        if opacityPass != nil, let shadow = state.shadows.first {
            let clip: SIMD3<Float>, face: Int
            switch shadow.projection {
            case .directional(let projection):
                let q = projection.worldToClip * SIMD4<Float>(0, 0, 0, 1)
                clip = SIMD3(q.x, q.y, q.z); face = 0
            case .spot(let projection):
                let q = projection.worldToLight * SIMD4(-projection.position, 0)
                clip = SIMD3(q.x / (q.z * projection.tanHalfAngle), q.y / (q.z * projection.tanHalfAngle), 0); face = 0
            case .point(let projection):
                face = 5
                let q = ScenePointShadowProjection.worldToFaces[face] * SIMD4(-projection.position, 0)
                clip = SIMD3(q.x / q.z, q.y / q.z, 0)
            }
            let map = shadow.texture, viewport = shadow.projection.viewport(face: face, width: map.width, height: map.height)
            let x = Int(viewport.originX + (Double(clip.x) + 1) * viewport.width * 0.5)
            let y = Int(viewport.originY + (1 - Double(clip.y)) * viewport.height * 0.5)
            shadowReadback = device.makeBuffer(length: 256, options: .storageModeShared)!
            blit.copy(from: map, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(x: x, y: y, z: 0),
                sourceSize: .init(width: 1, height: 1, depth: 1), to: shadowReadback!, destinationOffset: 0,
                destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        }
        let shadowPublished = !state.shadows.isEmpty
        blit.endEncoding(); leases.forEach { $0.arm(on: cb) }; state.arm(on: cb)
        cb.commit(); cb.waitUntilCompleted()
        withExtendedLifetime(shadowPool) {}
        precondition(cb.status == .completed && cb.error == nil)
        func rgba(_ x: Int, _ y: Int) -> [Int] {
            var bytes = [UInt8](repeating: 0, count: 4)
            output.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return [Int(bytes[2]), Int(bytes[1]), Int(bytes[0]), Int(bytes[3])]
        }
        if opacityPass != nil {
            let material = resources[7]?.first?.material
            return ["name": name, "parts": resources[7]?.count ?? 0,
                "opacity": material.map { String($0.opacity) } ?? "absent",
                "opacityBits": material?.opacity.bitPattern ?? 0,
                "rgba": rgba(32, 32), "receiver": rgba(28, 32), "clearReceiver": rgba(38, 32),
                "outside": rgba(0, 0), "depth": readback.contents().bindMemory(to: Float.self, capacity: 1).pointee,
                "shadowPublished": shadowPublished,
                "shadowDepth": shadowReadback?.contents().bindMemory(to: Float.self, capacity: 1).pointee ?? 1,
                "completed": true]
        }
        var result: [String: Any] = ["name": name, "rgba": rgba(32, 32), "outside": rgba(0, 0),
            "encoding": resources[7]!.first!.normalMap?.encoding.rawValue ?? 0,
            "components": resources[7]!.first!.materialMap?.components ?? 0,
            "emissionSeed": resources[7]!.first!.material.emissiveBrightness,
            "surfaceProfile": resources[7]!.first!.material.surfaceProfile != nil,
            "gradient": resources[7]!.first!.gradient != nil,
            "replicatesRed": resources[7]!.first!.gradient?.replicatesRed ?? false,
            "pigment": resources[7]!.first!.pigment != nil,
            "noiseReplicatesRed": resources[7]!.first!.pigment?.replicatesRed ?? false,
            "depth": readback.contents().bindMemory(to: Float.self, capacity: 1).pointee,
            "requests": loader.requests, "completed": true]
        if reflection {
            result["reflectionPSOPrepared"] = resources.pipeline!.supportsReflection
            result["reflectiveLayerIDs"] = resources.reflectiveLayerIDs.sorted()
            let profile = resources[7]!.first!.material.surfaceProfile
            result["authoredReflection"] = profile?.reflectionEnabled ?? false
            result["authoredReflectivity"] = profile?.reflectivity ?? 0
        }
        if let probes = item["probePixels"] as? [[Int]] {
            result["probes"] = probes.map { rgba($0[0], $0[1]) }
            result["normalMipCount"] = normalTexture.mipmapLevelCount
        }
        if item["fullPixels"] as? Bool == true {
            var bytes = [UInt8](repeating: 0, count: renderSize * renderSize * 4)
            output.getBytes(&bytes, bytesPerRow: renderSize * 4,
                from: MTLRegionMake2D(0, 0, renderSize, renderSize), mipmapLevel: 0)
            var rgbaPixels: [Int] = []
            rgbaPixels.reserveCapacity(bytes.count)
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                rgbaPixels.append(Int(bytes[offset + 2]))
                rgbaPixels.append(Int(bytes[offset + 1]))
                rgbaPixels.append(Int(bytes[offset]))
                rgbaPixels.append(Int(bytes[offset + 3]))
            }
            result["pixels"] = rgbaPixels
            result["size"] = renderSize
        }
        if item["geometryFacts"] as? Bool == true {
            func xyz(_ value: SIMD4<Float>) -> SIMD3<Float> { SIMD3(value.x, value.y, value.z) }
            let world = renderer.staticModelWorld(for: near.id, worldFrames: worlds)
            let eye = camera.perspectiveEyePosition
            let unprojected = simd_inverse(camera.reverseDepthViewProjection(usesPerspective: true))
                * SIMD4<Float>(2 * 32.5 / Float(renderSize) - 1,
                    1 - 2 * 32.5 / Float(renderSize), 0.01, 1)
            let ray = xyz(unprojected) / unprojected.w - eye
            let planeNormal = simd_cross(xyz(world.columns.0), xyz(world.columns.1))
            let position = eye + ray * (simd_dot(planeNormal, xyz(world.columns.3) - eye) / simd_dot(planeNormal, ray))
            let normal = simd_normalize(SceneStaticModelPipeline.normalMatrix(for: world)! * vector("geometryNormal"))
            result["geometry"] = ["position": [position.x, position.y, position.z],
                "eye": [eye.x, eye.y, eye.z], "normal": [normal.x, normal.y, normal.z]]
        }
        return result
    }
}
