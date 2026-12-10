"""The real schedule memo keeps source timing and current demand together."""
from pathlib import Path
import json
import shutil
import subprocess
import tempfile
import unittest

from . import test_scene_dependency_graph_output_runtime as support


# The shared scaffold includes the production Plan projections and schedule.
SCAFFOLD = support.GEOMETRY_HARNESS_SOURCE.split("@main", 1)[0]

HARNESS = r'''
@main enum Harness {
    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("{\"metalUnavailable\":true}"); return
        }
        func binding(_ consumer: Int, _ provider: Int) -> SceneDependencyRenderPlan.Binding {
            .init(consumerLayerID: consumer, providerLayerID: provider,
                slot: .init(effectID: "\(consumer)-\(provider)", passIndex: 0, slotIndex: 1),
                blendMode: 0, kind: .imageLayerBlend, requiresResolvedMaterialProgram: true)
        }
        let vector = [binding(22, 11), binding(22, 12)]
        let aggregate = SceneDependencyRenderPlan.MultiProviderAggregate(
            consumerLayerID: 22, bindings: vector)
        let live: Set<Int> = [11, 12, 22, 44, 55, 66, 77, 40]
        let available: Set<Int> = [11, 22, 44, 55, 66, 40]
        let visible: Set<Int> = [44, 55, 40]
        let runtime = SceneDependencyFrameRuntime(descriptor: .init(
            layers: live.map { .init(id: $0, contentKind: "image", utilityLayer: nil,
                alpha: 1, colorRGB: [1, 1, 1]) },
            bindings: [44: binding(44, 22), 55: binding(55, 11)],
            graphOutputProviderLayerIDs: [11, 22, 66], aggregates: [22: aggregate],
            staticModelConsumerProviders: [77: 66]),
            visibleLayerIDs: visible, executableUtilityConsumerLayerIDs: [], device: device)
        var rows: [String: [String: Any]] = [:]
        var sourceProjections = 0
        let order = [40, 44, 55, 22, 11, 12, 66, 77]
        @discardableResult func query(_ label: String, roots: Set<Int>, liveIDs: Set<Int>, graph: Set<Int>,
                   models: Set<Int> = [], revision: UInt64 = 0,
                   sources: [Int: Int] = [:], excluded: [Int: Set<SceneEffectPassSlot>] = [:],
                   repetitions: Int = 1) -> SceneDependencyRenderPlan.SourcePreparationPlan {
            var schedule: SceneDependencyRenderPlan.PreparationSchedule!
            var sourcePlan: SceneDependencyRenderPlan.SourcePreparationPlan!
            for _ in 0..<repetitions {
                sourcePlan = runtime.sourcePreparationPlan(
                    authoredLayerIDs: order.filter { liveIDs.contains($0) },
                    availableExecutionLayerIDs: graph.intersection(liveIDs),
                    visibleRootLayerIDs: roots, directConsumers: (activeModels: models, replacedBaseMaterials: []),
                    topologyRevision: revision, sourceAfterLayerIDByLayerID: {
                        sourceProjections += 1
                        return (sources, [], [])
                    })
                schedule = sourcePlan.flatMap {
                    runtime.preparationSchedule(sourcePlan: $0, excludingSlotsByConsumerLayerID: excluded)
                }
            }
            guard let schedule else { fatalError("schedule unavailable: \(label)") }
            rows[label] = ["active": schedule.preparationLayerIDs.sorted(),
                "projections": sourceProjections,
                "preparation": schedule.preparationLayerIDs,
                "prepass": schedule.prepassProviderLayerIDs,
                "before": Dictionary(uniqueKeysWithValues:
                    schedule.providersBeforeLayerID.map { (String($0.key), $0.value) }),
                "scheduled": schedule.scheduledGraphProviderLayerIDs.sorted()]
            return sourcePlan
        }
        let registry = SceneFrameTextureRegistry(frameEpoch: 1)
        let source = texture(device, label: "unpublished-provider-source")
        let sourceCandidate = SceneTextureCandidate(texture: source, purpose: .premultipliedColor,
            content: .color(.resolved(.premultipliedAlpha)), sampling: .linearClamp,
            uvTransform: .identity)
        var reservationFailure: String?
        guard runtime.reserveEffectInput(for: binding(55, 11),
            providerLayer: .init(id: 11, contentKind: "image", utilityLayer: nil,
                alpha: 1, colorRGB: [1, 1, 1]),
            providerTexture: source, providerCandidate: sourceCandidate, layerMVP: matrix_identity_float4x4,
            viewportSize: CGSize(width: 2, height: 2), preparedOutputExtent: (2, 2),
            frameEpoch: 1, failureReason: &reservationFailure) != nil else {
            fatalError("reservation unavailable: \(reservationFailure ?? "unknown")")
        }
        func namedSourceUnavailable() -> Bool {
            if case .unavailable = runtime.resolvedMaterialEffectInputResolution(
                for: 55, textureRegistry: registry) { return true }
            return false
        }
        let missingBefore = namedSourceUnavailable()
        query("initial", roots: visible, liveIDs: live, graph: available)
        query("stable", roots: visible, liveIDs: live, graph: available, repetitions: 64)
        let deletedStatic = live.subtracting([12])
        query("staticDeleted", roots: visible, liveIDs: deletedStatic, graph: available)
        query("deletedStable", roots: visible, liveIDs: deletedStatic, graph: available, repetitions: 64)
        query("consumerHidden", roots: [55, 40], liveIDs: deletedStatic, graph: available)
        query("hiddenStable", roots: [55, 40], liveIDs: deletedStatic, graph: available, repetitions: 64)
        query("noDependentRoot", roots: [40], liveIDs: deletedStatic, graph: available)
        query("staticRestored", roots: visible, liveIDs: live, graph: available)
        query("graphUnavailable", roots: visible, liveIDs: live, graph: available.subtracting([11]))
        query("graphRestored", roots: visible, liveIDs: live, graph: available)
        query("modelUnprepared", roots: [77, 40], liveIDs: live, graph: available)
        query("modelPrepared", roots: [77, 40], liveIDs: live, graph: available, models: [77])
        query("modelStable", roots: [77, 40], liveIDs: live, graph: available, models: [77], repetitions: 64)
        query("modelHidden", roots: [40], liveIDs: live, graph: available, models: [77])
        query("modelProviderDeleted", roots: [77, 40], liveIDs: live.subtracting([66]),
              graph: available, models: [77])
        query("modelGraphUnavailable", roots: [77, 40], liveIDs: live,
              graph: available.subtracting([66]), models: [77])
        query("modelGraphRestored", roots: [77, 40], liveIDs: live, graph: available, models: [77])
        query("prefixVisible", roots: visible.union([22]), liveIDs: live, graph: available,
              revision: 1, sources: [12: 12])
        let prefixPlan = query("prefixHidden", roots: visible, liveIDs: live, graph: available,
              revision: 1, sources: [12: 12])
        query("prefixHiddenStable", roots: visible, liveIDs: live, graph: available,
              revision: 1, sources: [12: 12], repetitions: 64)
        let inactivePlan = query("prefixInactive", roots: visible, liveIDs: live, graph: available,
              revision: 1, sources: [12: 12], excluded: [22: [binding(22, 12).slot]])
        let activeAgain = query("prefixReactivated", roots: visible, liveIDs: live, graph: available,
              revision: 1, sources: [12: 12])
        let wrongSlots: [(String, SceneEffectPassSlot)] = [
            ("wrongExcludedSlot", .init(effectID: "22-12", passIndex: 0, slotIndex: 3)),
            ("wrongExcludedPass", .init(effectID: "22-12", passIndex: 1, slotIndex: 1)),
            ("wrongExcludedEffect", .init(effectID: "other", passIndex: 0, slotIndex: 1))]
        for (label, slot) in wrongSlots {
            query(label, roots: visible, liveIDs: live, graph: available,
                  revision: 1, sources: [12: 12], excluded: [22: [slot]])
        }
        rows["sameSourcePlan"] = ["inactive": prefixPlan === inactivePlan,
            "reactivated": prefixPlan === activeAgain]
        query("sourceRevised", roots: visible, liveIDs: live, graph: available, revision: 2)
        rows["actualMissing"] = ["before": missingBefore, "after": namedSourceUnavailable()]
        let prefixModelRuntime = SceneDependencyFrameRuntime(descriptor: .init(
            layers: [77, 12, 22, 88].map { .init(id: $0, contentKind: "image", utilityLayer: nil,
                alpha: 1, colorRGB: [1, 1, 1]) },
            bindings: [22: binding(22, 12), 88: binding(88, 22)],
            graphOutputProviderLayerIDs: [22], staticModelConsumerProviders: [77: 22]),
            visibleLayerIDs: [77, 88], executableUtilityConsumerLayerIDs: [], device: device)
        let modelSourcePlan = prefixModelRuntime.sourcePreparationPlan(authoredLayerIDs: [77, 12, 22, 88],
            availableExecutionLayerIDs: [22, 88], visibleRootLayerIDs: [77, 88],
            directConsumers: (activeModels: [77], replacedBaseMaterials: []), topologyRevision: 0,
            sourceAfterLayerIDByLayerID: { ([12: 12], [], []) })!
        let prefixModel = prefixModelRuntime.preparationSchedule(sourcePlan: modelSourcePlan,
            excludingSlotsByConsumerLayerID: [:])!
        rows["modelPrefix"] = ["preparation": prefixModel.preparationLayerIDs,
            "prepass": prefixModel.prepassProviderLayerIDs,
            "scheduled": prefixModel.scheduledGraphProviderLayerIDs.sorted()]
        for renamed in [false, true] {
            let c = renamed ? 354 : 88, p = renamed ? 719 : 99, d = renamed ? 912 : 111
            let order = [c, p, d], visible = Set(order)
            let early = SceneDependencyRenderPlan.Binding(consumerLayerID: c, providerLayerID: p,
                slot: .init(effectID: renamed ? "alternate-early" : "early", passIndex: 0, slotIndex: 1),
                blendMode: 0, kind: .visibleImageGraphOutput, requiresForwardCapture: true,
                requiresResolvedMaterialProgram: true)
            let late = SceneDependencyRenderPlan.Binding(consumerLayerID: d, providerLayerID: p,
                slot: .init(effectID: renamed ? "alternate-late" : "late", passIndex: 0, slotIndex: 1),
                blendMode: 0, kind: .visibleImageGraphOutput, requiresResolvedMaterialProgram: true)
            let descriptor = SceneRenderDescriptor(layers: order.map {
                .init(id: $0, contentKind: "image", utilityLayer: nil, alpha: 1, colorRGB: [1,1,1])
            }, bindings: [c: early, d: late], graphOutputProviderLayerIDs: [p])
            let shared = SceneDependencyFrameRuntime(descriptor: descriptor,
                visibleLayerIDs: visible, executableUtilityConsumerLayerIDs: [], device: device)
            let provider = descriptor.layers[1]
            var reason: String?
            let reservations = [early, late].map {
                shared.reserveEffectInput(for: $0, providerLayer: provider,
                    providerTexture: source, providerCandidate: sourceCandidate,
                    layerMVP: matrix_identity_float4x4, viewportSize: CGSize(width: 2, height: 2),
                    preparedOutputExtent: (2,2), frameEpoch: 1, failureReason: &reason)
            }
            func unavailable() -> [Bool] {
                [c,d].map {
                    if case .unavailable = shared.resolvedMaterialEffectInputResolution(
                        for: $0, textureRegistry: registry) { return true }
                    return false
                }
            }
            let before = unavailable()
            let independent = shared.sourcePreparationPlan(authoredLayerIDs: order,
                availableExecutionLayerIDs: visible, visibleRootLayerIDs: visible,
                directConsumers: (activeModels: [], replacedBaseMaterials: []), topologyRevision: 0,
                sourceAfterLayerIDByLayerID: { ([:], [], []) })!
            let ready = shared.preparationSchedule(sourcePlan: independent,
                excludingSlotsByConsumerLayerID: [:])!
            let prefix = shared.sourcePreparationPlan(authoredLayerIDs: order,
                availableExecutionLayerIDs: visible, visibleRootLayerIDs: visible,
                directConsumers: (activeModels: [], replacedBaseMaterials: []), topologyRevision: 1,
                sourceAfterLayerIDByLayerID: { ([p:p], [], []) })!
            let ordered = shared.preparationSchedule(sourcePlan: prefix,
                excludingSlotsByConsumerLayerID: [:])!
            let lateOnly = shared.sourcePreparationPlan(authoredLayerIDs: order,
                availableExecutionLayerIDs: visible, visibleRootLayerIDs: [p,d],
                directConsumers: (activeModels: [], replacedBaseMaterials: []), topologyRevision: 1,
                sourceAfterLayerIDByLayerID: { ([:], [], []) })!
            var historyProjectionCalls = 0
            func historySource() -> SceneDependencyRenderPlan.SourcePreparationPlan {
                shared.sourcePreparationPlan(authoredLayerIDs: order,
                    availableExecutionLayerIDs: visible, visibleRootLayerIDs: [c,d],
                    directConsumers: (activeModels: [], replacedBaseMaterials: []), topologyRevision: 2,
                    sourceAfterLayerIDByLayerID: {
                        historyProjectionCalls += 1
                        return ([p:p], [p], [])
                    })!
            }
            let historySourcePlan = historySource()
            let history = shared.preparationSchedule(sourcePlan: historySourcePlan,
                excludingSlotsByConsumerLayerID: [:])!
            let disabledHistory = shared.preparationSchedule(sourcePlan: historySource(),
                excludingSlotsByConsumerLayerID: [c: [early.slot]])!
            let restoredHistory = shared.preparationSchedule(sourcePlan: historySource(),
                excludingSlotsByConsumerLayerID: [:])!
            rows["visibleForward-\(renamed)"] = [
                "provider": p, "early": c, "late": d,
                "preparation": ready.preparationLayerIDs, "prepass": ready.prepassProviderLayerIDs,
                "scheduled": ready.scheduledGraphProviderLayerIDs.sorted(),
                "prefixPreparation": ordered.preparationLayerIDs,
                "prefixPrepass": ordered.prepassProviderLayerIDs,
                "prefixScheduled": ordered.scheduledGraphProviderLayerIDs.sorted(),
                "prefixOwnCuts": [prefix.ownCuts[c]!, prefix.ownCuts[p]!, prefix.ownCuts[d]!],
                "lateOnlyPrepass": shared.preparationSchedule(sourcePlan: lateOnly,
                    excludingSlotsByConsumerLayerID: [:])!.prepassProviderLayerIDs,
                "sharedReservation": reservations[0] != nil && reservations[1] != nil
                    && reservations[0]!.texture === reservations[1]!.texture,
                "unavailableBefore": before, "unavailableAfter": unavailable(),
                "historyPairs": history.previousProvidersByConsumerLayerID[c]?.sorted() ?? [],
                "historyPreparation": history.preparationLayerIDs,
                "disabledHistory": disabledHistory.previousProviderLayerIDs.sorted(),
                "disabledPreparation": disabledHistory.preparationLayerIDs,
                "restoredHistory": restoredHistory == history,
                "historyProjectionCalls": historyProjectionCalls,
            ]
        }
        let raw = runtime.sourcePreparationPlan(authoredLayerIDs: [11, 55],
            availableExecutionLayerIDs: [55], visibleRootLayerIDs: [55],
            directConsumers: (activeModels: [], replacedBaseMaterials: []), topologyRevision: 2,
            sourceAfterLayerIDByLayerID: { ([:], [], []) })!
        let requested = runtime.preparationSchedule(sourcePlan: raw,
            excludingSlotsByConsumerLayerID: [:])!
        let inactive = runtime.preparationSchedule(sourcePlan: raw,
            excludingSlotsByConsumerLayerID: [55: [binding(55, 11).slot]])!
        rows["authoredRaw"] = ["requested": requested.authoredRawProviderLayerIDs.sorted(),
            "inactive": inactive.authoredRawProviderLayerIDs.sorted(),
            "early": requested.prepassProviderLayerIDs]
        print(String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), as: UTF8.self))
    }
}
'''


class SceneDependencyFrameDemandTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not shutil.which("swiftc"):
            raise unittest.SkipTest("swiftc required")
        directory = tempfile.TemporaryDirectory(prefix="mwx-dependency-frame-demand-")
        cls.addClassCleanup(directory.cleanup)
        root = Path(directory.name)
        source, binary = root / "Harness.swift", root / "demand"
        source.write_text(SCAFFOLD + HARNESS)
        compilation = subprocess.run([
            "xcrun", "--sdk", "macosx", "swiftc", str(support.PLAN_SOURCE), str(support.RUNTIME_SOURCE),
            str(support.AGGREGATE_VALIDATION_RUNTIME_SOURCE), str(support.GEOMETRY_RUNTIME_SOURCE),
            str(support.EFFECT_INPUT_RESOLUTION_RUNTIME_SOURCE), str(support.STATIC_MODEL_RUNTIME_SOURCE),
            str(support.GEOMETRY_PRODUCT_SOURCE),
            str(support.BASE_IMAGE_SAMPLE_SOURCE),
            str(support.NAMED_POOL_SOURCE),
            str(support.RESOURCE_BUDGET_SOURCE),
            str(support.REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Diagnostics/ScenePerformanceCounterHub.swift"),
            str(support.REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Diagnostics/SceneGPUCensus.swift"),
            str(source), "-framework", "Metal", "-o", str(binary)
        ], capture_output=True, text=True, timeout=120)
        if compilation.returncode:
            raise AssertionError(compilation.stdout + compilation.stderr)
        result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
        if result.returncode:
            raise AssertionError(result.stdout + result.stderr)
        cls.rows = json.loads(result.stdout)
        if cls.rows.get("metalUnavailable"):
            raise unittest.SkipTest("Metal unavailable")

    def assert_row(self, name, active, projections):
        self.assertEqual(self.rows[name]["active"], active)
        self.assertEqual(self.rows[name]["projections"], projections)

    def test_stable_and_deleted_provider_frames_reuse_one_memo(self):
        for name in ("initial", "stable"):
            self.assert_row(name, [11, 22, 40, 44, 55], 1)
        for name in ("staticDeleted", "deletedStable"):
            self.assert_row(name, [11, 22, 40, 44, 55], 2)

    def test_missing_static_provider_keeps_consumer_and_healthy_dependency_demand(self):
        # A missing input is resolved by its operation. Consumer22, its
        # downstream44 and the healthy A-only55 must remain executable.
        self.assert_row("staticDeleted", [11, 22, 40, 44, 55], 2)
        self.assert_row("staticRestored", [11, 22, 40, 44, 55], 5)

    def test_visibility_changes_remove_orphan_demand(self):
        for name in ("consumerHidden", "hiddenStable"):
            self.assert_row(name, [11, 40, 55], 3)
        self.assert_row("noDependentRoot", [40], 4)

    def test_authored_raw_capture_requires_an_active_reader(self):
        self.assertEqual(self.rows["authoredRaw"], {"requested": [11], "inactive": [], "early": []})

    def test_available_graph_changes_invalidate_and_restore(self):
        self.assert_row("graphUnavailable", [22, 40, 44, 55], 6)
        self.assert_row("graphRestored", [11, 22, 40, 44, 55], 7)

    def test_only_prepared_visible_models_activate_their_live_provider(self):
        self.assert_row("modelUnprepared", [40], 8)
        for name in ("modelPrepared", "modelStable"):
            self.assert_row(name, [40, 66], 9)
        self.assert_row("modelHidden", [40], 10)
        self.assert_row("modelProviderDeleted", [40], 11)
        self.assert_row("modelGraphUnavailable", [40], 12)
        self.assert_row("modelGraphRestored", [40, 66], 13)

    def test_visibility_deadline_and_source_revision_are_memo_inputs(self):
        self.assertIn(22, self.rows["prefixVisible"]["active"])
        self.assertNotIn(22, self.rows["prefixVisible"]["prepass"])
        self.assertNotIn(22, self.rows["prefixVisible"]["scheduled"])
        self.assertEqual(self.rows["prefixVisible"]["projections"], 14)
        for name in ("prefixHidden", "prefixHiddenStable"):
            self.assertNotIn(22, self.rows[name]["active"])
            self.assertEqual(self.rows[name]["projections"], 15)
        self.assert_row("sourceRevised", [11, 22, 40, 44, 55], 16)

    def test_schedule_progress_does_not_publish_an_absent_resource(self):
        self.assertEqual(self.rows["actualMissing"], {"before": True, "after": True})

    def test_exact_inactive_slot_updates_cuts_without_rebuilding_source_plan(self):
        self.assert_row("prefixInactive", [11, 22, 40, 44, 55], 15)
        self.assertEqual(self.rows["prefixInactive"]["prepass"], [11, 22])
        for name in ("prefixReactivated", "wrongExcludedSlot", "wrongExcludedPass", "wrongExcludedEffect"):
            self.assertNotIn(22, self.rows[name]["active"])
            self.assertEqual(self.rows[name]["projections"], 15)
        self.assertEqual(self.rows["sameSourcePlan"], {"inactive": True, "reactivated": True})

    def test_unavailable_shadow_supply_does_not_claim_later_prefix_graph(self):
        self.assertEqual(self.rows["modelPrefix"], {
            "preparation": [22, 88], "prepass": [], "scheduled": []})

    def test_forward_visible_provider_is_scheduled_once_for_early_and_late_readers(self):
        for renamed in (False, True):
            with self.subTest(renamed=renamed):
                row = self.rows[f"visibleForward-{str(renamed).lower()}"]
                p, c, d = row["provider"], row["early"], row["late"]
                self.assertEqual(row["preparation"], [p, c, d])
                self.assertEqual(row["prepass"], [p])
                self.assertEqual(row["scheduled"], [p])
                self.assertEqual(row["lateOnlyPrepass"], [])
                self.assertTrue(row["sharedReservation"])
                self.assertEqual(row["unavailableBefore"], [True, True])
                self.assertEqual(row["unavailableAfter"], [True, True])

    def test_visible_prefix_source_keeps_its_own_cut_and_does_not_move_to_early_reader(self):
        for renamed in (False, True):
            with self.subTest(renamed=renamed):
                row = self.rows[f"visibleForward-{str(renamed).lower()}"]
                self.assertEqual(row["prefixPreparation"], [row["early"], row["provider"], row["late"]])
                self.assertEqual(row["prefixPrepass"], [])
                self.assertEqual(row["prefixScheduled"], [])
                self.assertEqual(row["prefixOwnCuts"], [0, 3, 4])

    def test_history_readers_update_without_rebuilding_the_source_plan(self):
        for renamed in (False, True):
            with self.subTest(renamed=renamed):
                row = self.rows[f"visibleForward-{str(renamed).lower()}"]
                self.assertEqual(row["historyPairs"], [row["provider"]])
                self.assertEqual(row["historyPreparation"], [row["early"], row["provider"], row["late"]])
                self.assertEqual(row["disabledHistory"], [])
                self.assertEqual(row["disabledPreparation"], row["historyPreparation"])
                self.assertTrue(row["restoredHistory"])
                self.assertEqual(row["historyProjectionCalls"], 1)


if __name__ == "__main__":
    unittest.main()
