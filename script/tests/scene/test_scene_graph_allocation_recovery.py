#!/usr/bin/env python3
"""Graph allocation recovery against the real cache and allocator owners.

Requires macOS/Metal for native texture allocation. The harness never submits a
command buffer; native quota-pressure and rendered-output evidence are separate.
"""

from __future__ import annotations

import unittest
from pathlib import Path

from script.tests.scene import test_scene_offscreen_texture_pool as pool_support
from script.tests.scene.test_scene_directional_shadow import run_swift


FIXTURE = (Path(__file__).resolve().parents[1] / "fixtures") / "scene/graph/scene_graph_allocation_recovery.swift"


class SceneGraphAllocationRecoveryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.result = run_swift(
            pool_support.SWIFT_SOURCES,
            pool_support.SUPPORT + FIXTURE.read_text(encoding="utf-8"),
            label="graph-allocation-recovery",
        )

    def test_warm_retired_storage_survives_proof_cancel_until_commit(self) -> None:
        for key in (
            "warmProofProtectsRetiredUntilCommit",
            "warmProofCancellationRetainsReusableStorage",
            "warmProofPublishesSameObjects",
            "warmProofConsumesRetiredOnlyAtCommit",
        ):
            self.assertTrue(self.result[key], key)

    def test_shared_pair_and_graph_have_one_recovery_for_the_whole_batch(self) -> None:
        self.assertTrue(self.result["sharedPairRecovered"])
        self.assertTrue(self.result["sharedPairPrefixAllocatedOnce"])
        self.assertTrue(self.result["graphSecondFailureNotRetried"])
        self.assertTrue(self.result["secondIdleVictimNotReclaimed"])
        self.assertTrue(self.result["failedGraphNotPublished"])

    def test_successful_prefix_survives_later_graph_factory_retry(self) -> None:
        self.assertTrue(self.result["laterGraphRecovered"])
        self.assertTrue(self.result["prefixFactoriesNotRepeated"])
        self.assertTrue(self.result["prefixTextureIdentitiesPreserved"])
        self.assertTrue(self.result["prepareDidNotPublishGraphs"])
        self.assertTrue(self.result["recoveredBatchCommittedAtomically"])

    def test_retired_reusable_generation_survives_recovery_before_commit(self) -> None:
        self.assertTrue(self.result["reservationSelectedRetiredReusable"])
        self.assertTrue(self.result["retiredGenerationSurvivedReclaim"])
        self.assertTrue(self.result["reusableTexturesNotAllocatedAgain"])
        self.assertTrue(self.result["reusablePhysicalTexturesPreserved"])
        self.assertTrue(self.result["reusableBatchCommitted"])
        self.assertTrue(self.result["retiredGenerationConsumedOnlyAtCommit"])

    def test_external_revision_change_is_not_absorbed_as_recovery(self) -> None:
        self.assertTrue(self.result["externalRevisionAbort"])
        self.assertTrue(self.result["externalRevisionNoRetry"])
        self.assertTrue(self.result["externalRevisionKeptIdleVictim"])
        self.assertTrue(self.result["externalRevisionNoGraphPublication"])

    def test_resident_queries_preserve_subset_cancel_reset_and_ambiguity(self) -> None:
        self.assertEqual(len(self.result["residentQueryVariants"]), 5)
        for index, row in enumerate(self.result["residentQueryVariants"]):
            for key, passed in row.items():
                with self.subTest(variant=index, key=key):
                    self.assertTrue(passed)

    def test_commit_preserves_generations_with_or_without_reservation_refresh(self) -> None:
        rows = self.result["reservationRefresh"]
        self.assertEqual(len(rows), 2)
        for row in rows:
            self.assertEqual(row, {
                "selectedRevisionPath": True,
                "invalidRequestsDidNotPublish": True,
                "committedExactGenerations": True,
                "unrelatedOwnerPreserved": True,
            })

    def test_finalization_rejects_late_alias_and_normalizes_omitted_history(self) -> None:
        self.assertEqual(len(self.result["workingViewMutations"]), 3)
        for index, row in enumerate(self.result["workingViewMutations"]):
            for key, passed in row.items():
                with self.subTest(variant=index, key=key):
                    self.assertTrue(passed)

    def test_small_and_large_warm_cohorts_reject_late_alias_and_keep_current_resources(self) -> None:
        values = self.result["selectedDependencies"]
        self.assertEqual(len(values), 4)
        for index, row in enumerate(values):
            with self.subTest(index=index):
                self.assertEqual(row, {
                    "expectedPublication": True,
                    "sameResourceGenerations": True,
                    "pinsCleared": True,
                })

    def test_cached_targets_survive_completion_without_allocation_or_identity_drift(self) -> None:
        for row in self.result["cachedCompletion"]:
            for key, value in row.items():
                with self.subTest(key=key, row=row):
                    self.assertTrue(value)

    def test_successful_allocations_survive_completion_but_reject_stale_resources(self) -> None:
        for group in ["allocatingCompletion", "sharedPairCompletion"]:
            for row in self.result[group]:
                for key, value in row.items():
                    with self.subTest(group=group, key=key, row=row):
                        self.assertTrue(value)

    def test_pool_entry_recovers_under_measured_native_quota_pressure(self) -> None:
        rows = self.result["poolEntryPressure"]
        self.assertEqual([row["shared"] for row in rows], [False, True])
        for row in rows:
            with self.subTest(shared=row["shared"]):
                for key in ["prepared", "committed", "graphPublished", "sharedPairPresent",
                            "idleActuallyReleased", "idleCacheEntryRemoved", "protectedResidentSurvived"]:
                    self.assertTrue(row[key], row)
                self.assertGreater(row["coldNativeCharge"], row["idleNativeCharge"])
                self.assertGreater(row["idleNativeCharge"], 0)
                self.assertGreater(row["protectedNativeCharge"], 0)
                self.assertEqual(row["nativeQuotaRejections"], 1)
                self.assertEqual(row["warmNativeCharge"], row["coldNativeCharge"])
                self.assertEqual(row["availableBeforePrepare"],
                                 row["coldNativeCharge"] - row["idleNativeCharge"])
                self.assertEqual(row["accountAfterResetWithGuard"],
                                 row["baselineAccountBytes"] + row["reservedQuotaBytes"])
                self.assertEqual(row["accountAfterGuardRelease"], row["baselineAccountBytes"])
                self.assertEqual(row["finalAccountBytes"], row["originalAccountBytes"])


if __name__ == "__main__":
    unittest.main()
