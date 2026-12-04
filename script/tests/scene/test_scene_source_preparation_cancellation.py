"""Real structural-resource/SourceFacts cancellation, mutation and local failures.

The existing disk-builder source set supplies production parsing, source facts,
descriptor and ModelBuilder. The production cancellation token/error are linked
unchanged. The existing static-model proof leaf cancels during one synchronous
proof. Catalog cases compile the real constructor, graph/schema algorithms and
material-demand closure; mixed owners supply their complete value declarations.
No App, GPU execution or performance measurement is involved.
"""
from __future__ import annotations

import json
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene import test_scene_static_model_parts as parts
from script.tests.scene import test_scene_persistent_cache_behavior as cache
from script.tests.scene.test_scene_prepared_script_resource_catalog import swift_declaration


REPO = Path(__file__).resolve().parents[3]
SCENE = REPO / "MyWallpaperX/Core/SteamWorkshopScene"
CATALOG_FIXTURE = (Path(__file__).resolve().parents[1] / "fixtures") / "SceneRuntimeCatalogPreparationChecks.swift"


def catalog_preparation_inputs():
    """Link the real constructor/algorithms; mixed owners contribute exact value declarations only."""
    admission = (SCENE / "Compilation/Material/SceneResolvedMaterialExecutionCapabilityAdmission.swift").read_text()
    route_owner = (SCENE / "Runtime/Frame/SceneResolvedMaterialExecutionCapabilityCatalog.swift").read_text()
    dependency = (SCENE / "Compilation/Material/SceneResolvedMaterialExecutionCapability+DependencyOwnership.swift").read_text()
    named_model = (SCENE / "Rendering/Dependencies/SceneDependencyRenderPlan+StaticModel.swift").read_text()
    transport = "\n".join([
        swift_declaration(admission, "nonisolated struct SceneResolvedMaterialAdmittedLayer {"),
        "nonisolated enum SceneResolvedMaterialExecutionCapabilityAdmission {\n"
        + swift_declaration(admission, "    struct Failure: Error {") + "\n"
        + swift_declaration(admission, "    struct Candidate {") + "\n}",
        "enum SceneResolvedMaterialExecutionCapabilityCatalog {\n"
        + swift_declaration(route_owner, "    enum SourceRoute: Equatable {") + "\n}",
        swift_declaration(dependency, "nonisolated enum SceneResolvedMaterialDependencyOwnership:"),
        swift_declaration(named_model, "nonisolated struct SceneStaticModelNamedTextureBinding:"),
    ])
    sources = [*cache.SWIFT_SOURCES, *[SCENE / name for name in (
        "Compilation/Material/SceneResolvedMaterialRuntimeCatalog.swift",
        "Resources/Textures/SceneTexturePathResolver.swift",
        "Compilation/Material/SceneAuthoredMaterialResolver.swift",
        "Compilation/Material/SceneResolvedMaterialTemplateCompiler.swift",
        "Compilation/Material/SceneResolvedMaterialScriptBindingClassifier.swift",
        "Compilation/Material/SceneResolvedMaterialShaderSchema+StaticModelInterface.swift",
        "Rendering/Dependencies/SceneDependencyRenderPlan.swift",
    )]]
    return sources, CATALOG_FIXTURE.read_text().replace("__CATALOG_PREPARATION_TRANSPORT__", transport)

PROOF_LEAF = r'''
enum ProofLeaf {
    static var calls: [String] = []
    static var onCompile: (() -> Void)?
    static func reset() { calls = []; onCompile = nil }
}
struct SceneStaticModelMaterialBindingCompiler {
    init<Contract>(shaderContracts: [Contract]) {}
    func defaultAlbedoAssetPath(pass: SceneRenderDescriptor.MaterialPassDescriptor) -> String? { nil }
    mutating func compile(
        pass: SceneRenderDescriptor.MaterialPassDescriptor
    ) -> SceneStaticModelMaterialBindings {
        ProofLeaf.calls.append(pass.id)
        ProofLeaf.onCompile?()
        return .init(state: .unavailable, bindings: [], rejectionReason: "fixture-shader-boundary")
    }
}
'''

MAIN = r'''
import Darwin
import CryptoKit
@main enum CancellationProbe {
    static func projection(_ facts: SceneRuntimeSourceFacts) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let descriptor = try facts.renderDescriptor.map { try encoder.encode($0).base64EncodedString() }
        return try JSONSerialization.data(withJSONObject: [
            "project": facts.project?.entryPath ?? "missing",
            "document": facts.sceneDocument != nil,
            "documentError": facts.sceneDocumentLoadErrorDescription ?? "",
            "catalog": facts.assetCatalog != nil,
            "materials": facts.assetCatalog?.materials.map(\.relativePath) ?? [],
            "descriptor": descriptor ?? "missing",
        ], options: [.sortedKeys])
    }

    static func sourceCases(_ root: URL) throws -> [String: Bool] {
        var checks: [String: Bool] = [:]
        for name in ["valid", "bad-model", "bad-tail", "bad-document", "bad-project", "bad-package"] {
            let folder = root.appendingPathComponent(name)
            ProofLeaf.reset()
            let plain = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
            let plainProjection = try projection(plain)
            let plainProofCalls = ProofLeaf.calls
            ProofLeaf.reset()
            var total = 0
            let observed = try SceneRuntimeSourceFactsBuilder().build(
                rootURL: folder, checkCancellation: { total += 1 })
            checks[name + "-ordinaryProjectionUnchanged"] = try projection(observed) == plainProjection
                && ProofLeaf.calls == plainProofCalls
            var allCancelled = total > 0
            for offset in 0..<total {
                let stopAt = offset + 1
                ProofLeaf.reset()
                let token = SceneWallpaperLaunchCancellation()
                var reached = 0
                do {
                    _ = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder,
                        checkCancellation: {
                            reached += 1
                            if reached == stopAt { token.cancel() }
                            try token.check()
                        })
                    allCancelled = false
                } catch SceneDesktopWallpaperHostLaunchError.cancelled {
                    allCancelled = allCancelled && reached == stopAt
                } catch { allCancelled = false }
            }
            checks[name + "-everyBoundaryPreservesCancellation"] = allCancelled
            if name == "bad-model" || name == "bad-tail" {
                checks[name + "-keepsPeerAndMaterialCatalog"] =
                    plain.renderDescriptor?.modelMaterialLinks.contains { $0.modelPath == "models/parts.mdl" } == false
                    && plain.renderDescriptor?.modelMaterialLinks.contains { $0.modelPath == "models/peer.mdl" } == true
                    && plain.assetCatalog?.materials.map(\.relativePath) == ["materials/peer.json"]
            } else if name == "bad-project" {
                checks["ordinaryProjectFailureRemainsOptional"] = plain.project == nil && plain.renderDescriptor == nil
            } else if name == "bad-document" {
                checks["ordinaryDocumentFailureRetainsDescription"] = plain.sceneDocument == nil
                    && plain.sceneDocumentLoadErrorDescription != nil && plain.renderDescriptor == nil
            } else if name == "bad-package" {
                checks["ordinaryPackageFailureKeepsCompleteLooseScene"] = plain.sceneDocument != nil
                    && plain.renderDescriptor != nil
                    && plain.resourceView.roots.allSatisfy { $0.source != .package }
            }
        }
        return checks
    }

    static func structuralSourceChangeCases(_ root: URL) throws -> [String: Bool] {
        let folder = root.appendingPathComponent("valid")
        var checks: [String: Bool] = [:]
        let plain = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
        checks["literalDynamicModelRetainsMaterialLink"] = plain.renderDescriptor?
            .modelMaterialLinks.contains {
                $0.modelPath == "models/unreferenced.json"
                    && $0.materialPath == "materials/unreferenced.json"
            } == true
        for relativePath in ["project.json", "scene.json", "models/parts.mdl", "models/unreferenced.json",
            "materials/unreferenced.json", "models/attachment.mdl", "effects/probe/effect.json"] {
            let target = folder.appendingPathComponent(relativePath)
            let original = try Data(contentsOf: target)
            let expectedPath = target.resolvingSymlinksInPath().standardizedFileURL.path
            for caller in ["facts", "model"] {
                var changed = false
                func mutateOpenedResource() throws {
                    guard !changed else { return }
                    for descriptor: Int32 in 0..<512 {
                        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                        if fcntl(descriptor, F_GETPATH, &path) == 0,
                           URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().standardizedFileURL.path == expectedPath {
                            try original.dropLast().write(to: target, options: .atomic)
                            changed = true
                            return
                        }
                    }
                }
                do {
                    if caller == "facts" {
                        _ = try SceneRuntimeSourceFactsBuilder().build(
                            rootURL: folder, checkCancellation: mutateOpenedResource)
                    } else {
                        _ = try SceneRuntimeModelBuilder().build(
                            rootURL: folder, checkCancellation: mutateOpenedResource)
                    }
                    checks[caller + "-" + relativePath + "-sourceChangeEscapes"] = false
                } catch SceneResourceView.ReadError.sourceChanged {
                    checks[caller + "-" + relativePath + "-sourceChangeEscapes"] = changed
                }
                try original.write(to: target, options: .atomic)
            }
        }
        let recovered = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
        checks["structuralReadFailureDoesNotPoisonLaterFacts"] = try projection(recovered) == projection(plain)
        checks["fullMdlMetadataRetainsAllThreeMaterials"] = recovered.renderDescriptor?
            .modelMaterialLinks.filter { $0.modelPath == "models/parts.mdl" }.count == 3
        return checks
    }

    static func entrySelectionCases(_ root: URL) throws -> [String: Bool] {
        var checks: [String: Bool] = [:]
        for (name, expectedID) in [
            ("entry-hidden", 17), ("entry-dot", 17), ("entry-package", 29),
            ("entry-package-miss", 17), ("entry-derived-package", 41)
        ] {
            let facts = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent(name))
            checks[name + "-keepsLiteralSelection"] = facts.sceneDocument?.objects.map(\.id) == [expectedID]
            checks[name + "-noParseFailure"] = facts.sceneDocumentLoadErrorDescription == nil
        }
        let derived = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent("entry-derived-package"))
        checks["entryBasePackagePrecedesScenePackage"] = derived.project?.packageURL?.lastPathComponent == "Entry.pkg"
        let fallback = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent("entry-package"))
        checks["scenePackageRemainsDerivedPackageFallback"] = fallback.project?.packageURL?.lastPathComponent == "scene.pkg"
        for name in ["entry-package-invalid", "entry-package-duplicate"] {
            let facts = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent(name))
            checks[name + "-doesNotParseLowerLooseDocument"] = facts.sceneDocument == nil
                && facts.sceneDocumentLoadErrorDescription != nil && facts.renderDescriptor == nil
        }
        let missingDot = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent("entry-dot-missing"))
        checks["literalDotMissingComponentRemainsMissing"] = missingDot.sceneDocument == nil
            && missingDot.sceneDocumentLoadErrorDescription != nil
        let folder = root.appendingPathComponent("entry-package")
        let normal = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
        guard let selected = normal.project?.packageURL,
              let entry = normal.project?.entryPath,
              case .package? = try normal.resourceView.literalEntry(relativePath: entry)?.currentIdentity() else {
            fatalError("selected document must be mounted directly from the package")
        }
        let packageBytes = try Data(contentsOf: selected)
        let expectedPath = selected.resolvingSymlinksInPath().standardizedFileURL.path
        var removed = false
        var entryReadReady = false
        do {
            _ = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder, checkCancellation: {
                guard entryReadReady, !removed else { return }
                for descriptor: Int32 in 0..<512 {
                    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                    if fcntl(descriptor, F_GETPATH, &path) == 0,
                       URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().standardizedFileURL.path == expectedPath {
                        try FileManager.default.removeItem(at: selected)
                        removed = true
                        return
                    }
                }
            }, willReadResourceRoots: { _ in entryReadReady = true })
            checks["selectedDocumentDeletionEscapesWithoutLooseFallback"] = false
        } catch SceneResourceView.ReadError.sourceChanged {
            checks["selectedDocumentDeletionEscapesWithoutLooseFallback"] = removed
        }
        try packageBytes.write(to: selected, options: .atomic)
        let recovered = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
        checks["restoredPackageRecoversOnNextRequest"] = try projection(recovered) == projection(normal)
        let propertyRoot = root.appendingPathComponent("entry-properties")
        let overrides: [String: SceneUserPropertyValue] = ["enabled": .bool(false), "amount": .number(0.7)]
        let properties = try SceneRuntimeSourceFactsBuilder().build(rootURL: propertyRoot, propertyOverrides: overrides)
        let project = properties.project!, document = properties.sceneDocument!
        let legacy = try SceneDocumentLoader().load(from: project.entryURL,
            propertyCatalog: project.userProperties, propertyOverrides: overrides)
        checks["capturedDocumentKeepsScriptsAuthoredProvidersAndOverrides"] = document.authoredRoot == legacy.authoredRoot
            && !document.scriptBindings.isEmpty && document.scriptBindings == legacy.scriptBindings
            && document.scriptSourceEvidence == legacy.scriptSourceEvidence
            && document.scriptBindingDiagnostics == legacy.scriptBindingDiagnostics
            && document.objects.first?.visible == false && document.objects.first?.alpha == 0.7
        let alternate = try SceneRuntimeSourceFactsBuilder().build(rootURL: propertyRoot,
            propertyOverrides: ["enabled": .bool(true), "amount": .number(0.2)])
        func witness(_ url: URL) throws -> String {
            SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        checks["projectAndDocumentWitnessUseAuthoredBytesAcrossOverrides"] = try project.sourceWitness == witness(project.projectFileURL)
            && document.sourceWitness == witness(project.entryURL)
            && alternate.project?.sourceWitness == project.sourceWitness
            && alternate.sceneDocument?.sourceWitness == document.sourceWitness
            && alternate.sceneDocument?.authoredRoot == document.authoredRoot
        return checks
    }

    static func sourceChangeCases(_ root: URL) throws -> [String: Bool] {
        let folder = root.appendingPathComponent("valid")
        let target = folder.appendingPathComponent("shaders/handles/probe.vert")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("void main() {}".utf8).write(to: target)
        try Data("void main() {}".utf8).write(to: target.deletingPathExtension().appendingPathExtension("frag"))
        try Data(#"{"passes":[{"shader":"handles/probe"}]}"#.utf8)
            .write(to: folder.appendingPathComponent("materials/handle-probe.json"))
        let expectedPath = target.resolvingSymlinksInPath().standardizedFileURL.path
        var changed = false
        func mutateOpenedShader() throws {
            guard !changed else { return }
            for descriptor: Int32 in 0..<512 {
                var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                if fcntl(descriptor, F_GETPATH, &path) == 0,
                   URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().standardizedFileURL.path == expectedPath {
                    try Data("// changed source\nvoid main() {}".utf8).write(to: target, options: .atomic)
                    changed = true
                    return
                }
            }
        }
        var checks: [String: Bool] = [:]
        do {
            _ = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder,
                checkCancellation: mutateOpenedShader)
            checks["shaderSourceChangeEscapesGraphCatalogAndFacts"] = false
        } catch SceneResourceView.ReadError.sourceChanged {
            checks["shaderSourceChangeEscapesGraphCatalogAndFacts"] = changed
        }
        changed = false
        do {
            _ = try SceneRuntimeModelBuilder().build(rootURL: folder,
                checkCancellation: mutateOpenedShader)
            checks["shaderSourceChangeReachesModelCaller"] = false
        } catch SceneResourceView.ReadError.sourceChanged {
            checks["shaderSourceChangeReachesModelCaller"] = changed
        }
        let recovered = try SceneRuntimeSourceFactsBuilder().build(rootURL: folder)
        checks["sourceFailureDoesNotPoisonLaterFacts"] = recovered.assetCatalog != nil
            && recovered.renderDescriptor != nil
        return checks
    }

    static func descriptorCases(_ root: URL) throws -> [String: Bool] {
        ProofLeaf.reset()
        let facts = try SceneRuntimeSourceFactsBuilder().build(rootURL: root.appendingPathComponent("valid"))
        guard let project = facts.project, let document = facts.sceneDocument,
              let catalog = facts.assetCatalog, let descriptor = facts.renderDescriptor else {
            fatalError("valid disk chain did not prepare descriptor")
        }
        let builder = SceneRenderDescriptorBuilder()
        let direct = descriptor.modelMaterialLinks
        ProofLeaf.reset()
        let ordinary = builder.build(project: project, sceneDocument: document, assetCatalog: catalog,
            directStaticModelMaterialLinks: direct)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let expected = try encoder.encode(ordinary)
        let expectedCalls = ProofLeaf.calls
        var count = 0
        ProofLeaf.reset()
        let observed = builder.build(project: project, sceneDocument: document, assetCatalog: catalog,
            directStaticModelMaterialLinks: direct, checkCancellation: { count += 1 })
        var checks = ["descriptorNoopPreservesFullProjection": try encoder.encode(observed) == expected
            && ProofLeaf.calls == expectedCalls && expectedCalls.count > 1]
        let token = SceneWallpaperLaunchCancellation()
        ProofLeaf.reset()
        ProofLeaf.onCompile = { token.cancel() }
        do {
            _ = try builder.build(project: project, sceneDocument: document, assetCatalog: catalog,
                directStaticModelMaterialLinks: direct, checkCancellation: { try token.check() })
            checks["cancelDuringProofStopsBeforeNextPass"] = false
        } catch SceneDesktopWallpaperHostLaunchError.cancelled {
            checks["cancelDuringProofStopsBeforeNextPass"] = ProofLeaf.calls.count == 1
        }
        ProofLeaf.reset()
        let recovered = builder.build(project: project, sceneDocument: document, assetCatalog: catalog,
            directStaticModelMaterialLinks: direct)
        checks["cancelledInvocationDoesNotPoisonNextBuild"] = try encoder.encode(recovered) == expected
            && ProofLeaf.calls == expectedCalls
        return checks
    }

    static func modelCases(_ root: URL) throws -> [String: Bool] {
        let token = SceneWallpaperLaunchCancellation(); token.cancel()
        var checks: [String: Bool] = [:]
        do {
            _ = try SceneRuntimeModelBuilder().build(rootURL: root.appendingPathComponent("bad-project"),
                checkCancellation: { try token.check() })
            checks["modelCancellationPrecedesMissingProject"] = false
        } catch SceneDesktopWallpaperHostLaunchError.cancelled {
            checks["modelCancellationPrecedesMissingProject"] = true
        }
        do {
            _ = try SceneRuntimeModelBuilder().build(rootURL: root.appendingPathComponent("bad-project"))
            checks["modelOrdinaryMissingProjectUnchanged"] = false
        } catch SceneRuntimeModelBuilder.BuildError.missingProject {
            checks["modelOrdinaryMissingProjectUnchanged"] = true
        }
        ProofLeaf.reset()
        let plain = try SceneRuntimeModelBuilder().build(rootURL: root.appendingPathComponent("valid"))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let observed = try SceneRuntimeModelBuilder().build(rootURL: root.appendingPathComponent("valid"),
            checkCancellation: {})
        checks["modelDefaultAndNoopResultsEqual"] = try encoder.encode(plain.renderDescriptor)
            == encoder.encode(observed.renderDescriptor)
        return checks
    }

    static func postProcessingCases(_ root: URL) throws -> [String: Bool] {
        let folder = root.appendingPathComponent("post-processing")
        let builder = SceneRuntimeModelBuilder()
        let ultra = try builder.build(rootURL: folder)
        let ordinary = try builder.build(rootURL: folder, usesHDRWorkingDomain: false)
        let disabled = try builder.build(rootURL: folder, usesHDRWorkingDomain: false, appliesBloom: false)
        let authorOff = try builder.build(rootURL: folder,
            propertyOverrides: ["bloomMode": .bool(false), "strength": .number(0)],
            usesHDRWorkingDomain: false)
        let standard = try builder.build(rootURL: root.appendingPathComponent("ordinary-accumulation"),
            usesHDRWorkingDomain: false)
        let standardDisabled = try builder.build(rootURL: root.appendingPathComponent("ordinary-accumulation"),
            usesHDRWorkingDomain: false, appliesBloom: false)
        let clearedHDR = try builder.build(rootURL: root.appendingPathComponent("cleared-hdr")).renderDescriptor
        let inherited = ordinary.sceneDocument
        let model = ordinary.renderDescriptor, disabledModel = disabled.renderDescriptor
        let ultraLayers = Dictionary(uniqueKeysWithValues: ultra.renderDescriptor.layers.map { ($0.id, $0) })
        let ordinaryLayers = Dictionary(uniqueKeysWithValues: model.layers.map { ($0.id, $0) })
        let ordinaryTargets = Set(ordinary.runtimeInput.propertyBindingProgram.instructions.map(\.target))
        let disabledTargets = Set(disabled.runtimeInput.propertyBindingProgram.instructions.map(\.target))
        let ordinaryUniforms = ordinary.runtimeInput.propertyBindingProgram.evaluate(
            effectiveValues: ordinary.runtimeInput.effectivePropertyValues)
        return [
            "quality-leaves-source-and-authored-general":
                inherited.sourceWitness == ultra.sceneDocument.sourceWitness
                && inherited.general.hdrEnabled && inherited.general.bloomEnabled
                && inherited.objects.first?.brightness == 2,
            "quality-keeps-author-accumulation-in-sdr":
                !model.camera.clearEnabled && !model.hdrEnabled && model.keepsSceneColorHistory
                && model.colorTargetFormat == .rgbaBackbuffer && disabledModel.keepsSceneColorHistory
                && !standard.renderDescriptor.keepsSceneColorHistory,
            "quality-keeps-hdr-working-color-without-cleared-frame-history":
                clearedHDR.hdrEnabled && clearedHDR.colorTargetFormat == .rgba16f
                && clearedHDR.persistsSceneColor && !clearedHDR.keepsSceneColorHistory
                && ultra.renderDescriptor.keepsSceneColorHistory,
            "quality-selects-one-bloom-route":
                ultra.renderDescriptor.camera.bloom.hdr?.strength == 4
                && model.camera.bloom.hdr == nil && model.camera.bloom.enabled && model.camera.bloom.allowsBloom
                && !disabledModel.camera.bloom.enabled && !disabledModel.camera.bloom.allowsBloom,
            "quality-retains-dynamic-ordinary-bloom":
                ordinaryTargets.contains(.scene(.bloomEnabled))
                && ordinaryTargets.contains(.scene(.bloomStrength))
                && ordinaryUniforms.userValues[.scene(.bloomStrength)] == .scalar(0.5)
                && !ordinaryTargets.contains(.scene(.bloomHDRStrength))
                && !disabledTargets.contains(.scene(.bloomEnabled))
                && !disabledTargets.contains(.scene(.bloomStrength))
                && !authorOff.renderDescriptor.camera.bloom.enabled
                && authorOff.renderDescriptor.camera.bloom.strength == 0,
            "quality-removes-dedicated-overbright-at-descriptor":
                ultraLayers[71]?.brightness == 2 && ordinaryLayers[71]?.brightness == nil
                && ultraLayers[72]?.textStyle?.brightness == 2 && ordinaryLayers[72]?.textStyle?.brightness == 1
                && ordinaryLayers[72]?.textStyle?.backgroundBrightness == 0.5
                && ultraLayers[73]?.particleInstanceOverride?.brightness != nil
                && ordinaryLayers[73]?.particleInstanceOverride?.brightness == nil
                && !ordinaryTargets.contains(.layer(layerID: 71, field: .brightness))
                && !ordinaryTargets.contains(.particle(layerID: 73, field: .brightness)),
            "quality-retains-local-effect-and-alpha-binding":
                ordinaryLayers[71]?.effects.first?.file == "effects/layer.json"
                && ordinaryTargets.contains(.layer(layerID: 71, field: .alpha))
                && disabledTargets.contains(.layer(layerID: 71, field: .alpha)),
            "quality-keeps-ordinary-source-brightness": [standard, standardDisabled].allSatisfy { value in
                value.renderDescriptor.layers.first?.brightness == 0.375
                    && value.runtimeInput.propertyBindingProgram.instructions.contains {
                        $0.target == .layer(layerID: 88, field: .brightness)
                    }
            },
        ]
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let home = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        precondition(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL == home,
            "refusing fixture package work outside isolated HOME")
        var checks = try sourceCases(root)
        checks.merge(try sourceChangeCases(root)) { _, new in new }
        checks.merge(try structuralSourceChangeCases(root)) { _, new in new }
        checks.merge(try entrySelectionCases(root)) { _, new in new }
        checks.merge(try descriptorCases(root)) { _, new in new }
        checks.merge(try modelCases(root)) { _, new in new }
        checks.merge(try catalogCases(root)) { _, new in new }
        checks.merge(try postProcessingCases(root)) { _, new in new }
        print(String(decoding: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), as: UTF8.self))
    }
}
'''


class SceneSourcePreparationCancellationTests(unittest.TestCase):
    def test_real_source_descriptor_mdl_and_model_boundaries(self):
        if shutil.which("xcrun") is None:
            self.skipTest("Xcode tools unavailable")
        with tempfile.TemporaryDirectory(prefix="mwx-source-cancellation-") as temporary:
            work = Path(temporary)
            root, home = work / "fixtures", work / "home"
            home.mkdir()
            for name in ["valid", "bad-model", "bad-tail", "bad-document", "bad-project", "bad-package"]:
                entries, _ = parts.native_fixture(3, bad=name == "bad-model")
                if name == "valid":
                    # The selected script and effect make these definitions
                    # actual closure members; unrelated author files stay unread.
                    scene = json.loads(entries["scene.json"])
                    scene["objects"][0]["color"] = {"value": "1 1 1", "script":
                        "export function init() { thisScene.createLayer('models/unreferenced.json'); }"}
                    scene["objects"][0]["effects"] = [{"file": "effects/probe/effect.json"}]
                    entries["scene.json"] = json.dumps(scene).encode()
                    entries["models/unreferenced.json"] = json.dumps({
                        "material": "materials/unreferenced.json",
                        "puppet": "models/attachment.mdl",
                    }).encode()
                    entries["materials/unreferenced.json"] = b'{"passes":[{"shader":"genericimage"}]}'
                    entries["models/attachment.mdl"] = parts.puppet_mesh.build_attachment_mdl()
                    entries["effects/probe/effect.json"] = b'{"passes":[{"material":"materials/unreferenced.json"}],"dependencies":["materials/handle-probe.json"]}'
                elif name == "bad-tail":
                    entries["models/parts.mdl"] = entries["models/parts.mdl"][:-1] + b"\x01"
                elif name == "bad-document":
                    entries["scene.json"] = b"{invalid"
                elif name == "bad-project":
                    entries["project.json"] = b"{invalid"
                elif name == "bad-package":
                    entries["scene.pkg"] = b"invalid-package"
                for relative, data in entries.items():
                    path = root / name / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(data)
            # Each entry uses the actual project/package/source-facts path.
            # The loose peer is deliberately valid when the package is invalid.
            for name in ["entry-hidden", "entry-dot", "entry-dot-missing", "entry-package", "entry-package-miss",
                         "entry-derived-package", "entry-package-invalid", "entry-package-duplicate"]:
                folder = root / name
                entry = "models/.authored/Entry.JSON"
                project_entry = "ignored/../" + entry if name in ["entry-dot", "entry-dot-missing"] else entry
                folder.mkdir(parents=True)
                (folder / "project.json").write_text(json.dumps({"type": "scene", "file": project_entry}))
                loose = folder / entry
                loose.parent.mkdir(parents=True)
                loose.write_text(json.dumps({"objects": [{"id": 17}]}))
                if name == "entry-dot":
                    (folder / "ignored").mkdir()
                if name in ["entry-hidden", "entry-dot", "entry-dot-missing"]:
                    continue
                data = json.dumps({"objects": [{"id": 29}]}).encode()
                if name == "entry-package-invalid":
                    data = b"{invalid"
                elif name == "entry-package-duplicate":
                    data = b'{"objects":[{"id":29},{"id":29}]}'
                package_entry = "other.json" if name == "entry-package-miss" else entry
                (folder / "scene.pkg").write_bytes(parts.make_package([(package_entry, data)]))
                if name == "entry-derived-package":
                    (folder / "Entry.pkg").write_bytes(parts.make_package([
                        (entry, b'{"objects":[{"id":41}]}')]))
            property_folder = root / "entry-properties"
            property_folder.mkdir()
            (property_folder / "project.json").write_text(json.dumps({
                "type": "scene", "file": "scene.json", "general": {"properties": {
                    "enabled": {"type": "bool", "value": True},
                    "amount": {"type": "slider", "value": 0.4},
                }}}))
            (property_folder / "scene.json").write_text(json.dumps({"objects": [{
                "id": 17, "visible": {"user": "enabled", "value": True},
                "alpha": {"user": "amount", "value": 0.4},
                "origin": {"script": "export function update(value) { return value; }", "value": "1 2 3",
                           "scriptproperties": {"rate": {"user": "amount", "value": 1}}},
            }]}))
            quality_folder = root / "post-processing"
            quality_folder.mkdir()
            property_values = {"strength": 0.5, "hdrStrength": 4, "gain": 2, "particleGain": 3, "alpha": 0.75}
            properties = {name: {"type": "slider", "value": value, "min": 0, "max": 8}
                          for name, value in property_values.items()}
            properties["bloomMode"] = {"type": "bool", "value": True}
            (quality_folder / "project.json").write_text(json.dumps({
                "type": "scene", "file": "scene.json", "general": {"properties": properties}}))
            (quality_folder / "scene.json").write_text(json.dumps({
                "general": {"hdr": True, "clearenabled": False, "bloom": {"value": True, "user": "bloomMode"},
                            "bloomstrength": {"value": 0.5, "user": "strength"},
                            "bloomhdrstrength": {"value": 4, "user": "hdrStrength"}},
                "objects": [{"id": 71, "image": "models/plain.json", "brightness": {"value": 2, "user": "gain"},
                             "alpha": {"value": 0.75, "user": "alpha"}, "effects": [{"file": "effects/layer.json"}]},
                            {"id": 72, "text": "Overbright", "brightness": 2, "backgroundbrightness": 0.5},
                            {"id": 73, "particle": "particles/plain.json",
                             "instanceoverride": {"alpha": 1, "brightness": {"value": 3, "user": "particleGain"}}}]}))
            ordinary_folder = root / "ordinary-accumulation"
            ordinary_folder.mkdir()
            (ordinary_folder / "project.json").write_text(json.dumps({
                "type": "scene", "file": "scene.json",
                "general": {"properties": {"sdrGain": {"type": "slider", "value": 0.375, "min": 0, "max": 1}}}}))
            (ordinary_folder / "scene.json").write_text(json.dumps({
                "general": {"clearenabled": False, "hdr": False},
                "objects": [{"id": 88, "image": "models/plain.json", "brightness": {"value": 0.375, "user": "sdrGain"}}]}))
            cleared_hdr_folder = root / "cleared-hdr"
            cleared_hdr_folder.mkdir()
            (cleared_hdr_folder / "project.json").write_text('{"type":"scene","file":"scene.json"}')
            (cleared_hdr_folder / "scene.json").write_text('{"general":{"hdr":true,"clearenabled":true},"objects":[]}')
            catalog_root = root / "catalog"
            catalog_root.mkdir()
            (catalog_root / "project.json").write_text(json.dumps({"type": "scene", "file": "scene.json"}))
            objects = []
            for index, name in enumerate(("left", "right")):
                objects.append({"id": 401 + index, "text": "Catalog " + name,
                    "effects": [{"id": "scope-" + name, "file": f"effects/{name}/effect.json"}]})
                entries = {
                    f"effects/{name}/effect.json": json.dumps({"passes": [
                        {"material": f"materials/{name}.json", "target": "first"},
                        {"material": f"materials/{name}.json", "target": "second"},
                        {"material": f"materials/{name}.json"}],
                        "fbos": [{"name": "first", "scale": 1, "format": "rgba8888"},
                                 {"name": "second", "scale": 1, "format": "rgba8888"}]}),
                    f"materials/{name}.json": json.dumps({"passes": [{"shader": f"catalog/{name}",
                        "blending": "normal", "depthtest": "disabled", "depthwrite": "disabled", "cullmode": "nocull"}]}),
                    f"shaders/catalog/{name}.vert": "void main() { gl_Position = vec4(0.0); }",
                    f"shaders/catalog/{name}.frag": "void main() { gl_FragColor = vec4(1.0); }",
                }
                for relative, text in entries.items():
                    path = catalog_root / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(text)
            for layer_id, name, target in ((403, "source-history", "_rt_MipMappedFrameBuffer"),
                                           (404, "source-current", "_rt_FullFrameBuffer")):
                model = f"models/{name}.json"
                material = f"materials/{name}.json"
                objects.append({"id": layer_id, "image": model, "size": "16 16"})
                (catalog_root / "models").mkdir(exist_ok=True)
                (catalog_root / model).write_text(json.dumps({"material": material}))
                (catalog_root / material).write_text(json.dumps({"passes": [{
                    "shader": "catalog/source", "textures": ["materials/catalog-source.png", None, None, target],
                    "blending": "normal", "depthtest": "disabled", "depthwrite": "disabled", "cullmode": "nocull",
                }]}))
            (catalog_root / "materials/catalog-source.png").write_bytes(parts.png([128, 128, 128, 255]))
            (catalog_root / "shaders/catalog/source.vert").write_text("void main() { gl_Position = vec4(0.0); }")
            (catalog_root / "shaders/catalog/source.frag").write_text("""
uniform sampler2D g_Texture0; // {"material":"albedo"}
uniform sampler2D g_Texture3;
void main() { gl_FragColor = texSample2D(g_Texture0, vec2(0.5)) * texSample2D(g_Texture3, vec2(0.5)); }
""")
            for layer_id, combos in ((405, {"LIGHTING": 1}),
                                     (406, {"LIGHTING": 0, "REFLECTION": 1}),
                                     (407, {"LIGHTING": 1, "KEEP_ENVIRONMENT": 1}),
                                     (408, {"LIGHTING": 1, "ALTERNATE_ASSET": 1})):
                model, material = f"models/lit-{layer_id}.json", f"materials/lit-{layer_id}.json"
                objects.append({"id": layer_id, "image": model, "size": "16 16"})
                (catalog_root / model).write_text(json.dumps({"material": material}))
                (catalog_root / material).write_text(json.dumps({"passes": [{
                    "shader": "catalog/lit", "combos": combos, "blending": "normal", "cullmode": "nocull",
                    "textures": ["materials/catalog-source.png", "materials/alternate-only.png" if layer_id == 408
                                 else "materials/shared-light.png"],
                }]}))
            (catalog_root / "materials/shared-light.png").write_bytes(parts.png([128, 64, 32, 255]))
            (catalog_root / "shaders/catalog/lit.vert").write_text("void main() { gl_Position = vec4(0.0); }")
            (catalog_root / "shaders/catalog/reflection.glsl").write_text(
                '// [COMBO] {"combo":"REFLECTION","default":1}\n')
            (catalog_root / "shaders/catalog/lit.frag").write_text("""
// [COMBO] {"combo":"LIGHTING","default":0}
#include "reflection.glsl"
// [COMBO] {"combo":"KEEP_ENVIRONMENT","default":0}
// [COMBO] {"combo":"ALTERNATE_ASSET","default":0}
uniform sampler2D g_Texture0; // {"material":"albedo"}
#if LIGHTING
uniform vec3 g_LightAmbientColor;
#endif
#if REFLECTION || KEEP_ENVIRONMENT
uniform sampler2D g_Texture3; // {"hidden":true,"default":"_rt_MipMappedFrameBuffer"}
#endif
#if !ALTERNATE_ASSET || !REFLECTION
uniform sampler2D g_Texture1; // {"material":"albedo"}
#endif
void main() {
    vec4 base = texSample2D(g_Texture0, vec2(0.5));
#if LIGHTING
    base.rgb *= g_LightAmbientColor;
#endif
#if REFLECTION || KEEP_ENVIRONMENT
    base.rgb += texSample2D(g_Texture3, vec2(0.5)).rgb;
#endif
#if !ALTERNATE_ASSET || !REFLECTION
    base.rgb *= texSample2D(g_Texture1, vec2(0.5)).rgb;
#endif
    gl_FragColor = base;
}
""")
            (catalog_root / "scene.json").write_text(json.dumps({"objects": objects, "general": {
                "orthogonalprojection": {"width": 128, "height": 96}, "lightconfig": {"point": 2, "spot": 1},
            }}))
            support = parts.builder_support().split("@main enum PartsDependencies", 1)[0]
            catalog_sources, catalog_harness = catalog_preparation_inputs()
            sources = list(dict.fromkeys([*parts.builder.SWIFT_SOURCES, *parts.reader.SWIFT_SOURCES,
                *catalog_sources, SCENE / "Runtime/Session/SceneDesktopWallpaperLaunchModels.swift"]))
            sources = [p for p in sources if p.name != "SceneStaticModelMaterialBindingUnavailableStub.swift"]
            harness, binary = work / "Harness.swift", work / "probe"
            harness.write_text(support + PROOF_LEAF + MAIN + catalog_harness)
            identities = {path: hashlib.sha256(path.read_bytes()).hexdigest()
                for path in [*sources, harness, Path(__file__), CATALOG_FIXTURE]}
            built = subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5",
                *map(str, sources), str(harness), "-module-cache-path", str(work / "module-cache"),
                "-framework", "Metal", "-o", str(binary)], capture_output=True, text=True, timeout=240)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            for path, identity in identities.items():
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), identity,
                    f"shared input modified during compilation: {path}")
            environment = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
            ran = subprocess.run([str(binary), str(root), str(home)], env=environment,
                capture_output=True, text=True, timeout=60)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            for path, identity in identities.items():
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), identity,
                    f"shared input modified during execution: {path}")
            result = json.loads(ran.stdout)
            self.assertGreaterEqual(len(result), 18)
            for name, passed in result.items():
                with self.subTest(name=name):
                    self.assertIs(passed, True)


if __name__ == "__main__":
    unittest.main()
