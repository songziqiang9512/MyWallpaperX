#!/usr/bin/env python3

from __future__ import annotations

import json
import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
RUNTIME_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Dependencies/SceneDependencyFrameRuntime.swift"
)
STATIC_MODEL_RUNTIME_SOURCE = RUNTIME_SOURCE.with_name(
    "SceneDependencyFrameRuntime+StaticModel.swift"
)
AGGREGATE_VALIDATION_RUNTIME_SOURCE = RUNTIME_SOURCE.with_name(
    "SceneDependencyFrameRuntime+AggregateValidation.swift"
)
GEOMETRY_RUNTIME_SOURCE = RUNTIME_SOURCE.with_name(
    "SceneDependencyFrameRuntime+Geometry.swift"
)
EFFECT_INPUT_RESOLUTION_RUNTIME_SOURCE = RUNTIME_SOURCE.with_name(
    "SceneDependencyFrameRuntime+EffectInputResolution.swift"
)
PLAN_SOURCE = RUNTIME_SOURCE.with_name("SceneDependencyRenderPlan.swift")
PLAN_AGGREGATE_SOURCE = RUNTIME_SOURCE.with_name("SceneDependencyRenderPlan+Aggregate.swift")
PLAN_FORWARD_SOURCE = RUNTIME_SOURCE.with_name("SceneDependencyRenderPlan+ForwardPreparation.swift")
NAMED_POOL_SOURCE = RUNTIME_SOURCE.with_name("SceneNamedRenderTargetPool.swift")
RESOURCE_BUDGET_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift"
)
DRAW_REQUEST_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneImageLayerDrawRequest.swift"
)
GEOMETRY_PRODUCT_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneGeometryProduct.swift"
)
BASE_IMAGE_SAMPLE_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneBaseImageTextureCandidateSupport.swift"
)


FIXTURES = Path(__file__).resolve().parents[1] / "fixtures"
HARNESS_SOURCE = "\n".join(
    (FIXTURES / name).read_text(encoding="utf-8")
    for name in (
        "scene/graph/SceneDependencyGraphOutputTypes.swift",
        "scene/graph/SceneDependencyGraphOutputHarness.swift",
        "scene/graph/SceneDependencyGraphOutputReservations.swift",
    )
)


# Share the actual projections, not a second implementation in a test stub.
# The remaining Aggregate helpers require full descriptor admission and are
# covered by test_scene_dependency_render_plan instead of this resource gate.
_plan_projection = PLAN_AGGREGATE_SOURCE.read_text().split(
    "    /// A forward graph runs before any authored compositor layer.", 1
)[0] + "\n}\n"
_plan_support_end = HARNESS_SOURCE.index("struct SceneDependencyEffectInput {")
HARNESS_SOURCE = (HARNESS_SOURCE[:_plan_support_end] + _plan_projection
                  + PLAN_FORWARD_SOURCE.read_text() + HARNESS_SOURCE[_plan_support_end:])
_draw_request_source = DRAW_REQUEST_SOURCE.read_text()
_graph_output = _draw_request_source[
    _draw_request_source.index("struct SceneNamedGraphOutput {"):
    _draw_request_source.index("/// A frame-local capability")]
_registry_support_start = HARNESS_SOURCE.index("enum SceneFrameTextureIdentity")
HARNESS_SOURCE = (HARNESS_SOURCE[:_registry_support_start] + _graph_output
                  + HARNESS_SOURCE[_registry_support_start:])
DESCRIPTOR_SUPPORT = HARNESS_SOURCE[
    HARNESS_SOURCE.index("struct SceneRenderDescriptor {"):
    HARNESS_SOURCE.index("struct SceneStaticModelNamedTextureBinding:")]
PREPARED_DEPENDENCY_SUPPORT = HARNESS_SOURCE[
    HARNESS_SOURCE.index("struct SceneUtilityLayer {"):
    HARNESS_SOURCE.index("enum SceneFrameTextureIdentity")]

# Legacy named-model scaffolds still extract the prepared peripheral leaves
# above. These two runtime gates compile the real GeometryProduct instead.
GEOMETRY_HARNESS_SOURCE = (
    HARNESS_SOURCE[:HARNESS_SOURCE.index("struct SceneGeometryProduct {")]
    + HARNESS_SOURCE[HARNESS_SOURCE.index("extension SIMD3 where Scalar == Float {"):]
)


class SceneDependencyGraphOutputRuntimeTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_graph_output_copies_into_distinct_reservation_and_publishes_once(
        self,
    ) -> None:
        self.maxDiff = None
        with tempfile.TemporaryDirectory(
            prefix="mwx-scene-dependency-graph-output-"
        ) as directory:
            root = Path(directory)
            harness = root / "Harness.swift"
            binary = root / "dependency-graph-output"
            harness.write_text(GEOMETRY_HARNESS_SOURCE, encoding="utf-8")
            compilation = subprocess.run(
                [
                    "xcrun",
                    "--sdk",
                    "macosx",
                    "swiftc",
                    str(PLAN_SOURCE),
                    str(RUNTIME_SOURCE),
                    str(AGGREGATE_VALIDATION_RUNTIME_SOURCE),
                    str(GEOMETRY_RUNTIME_SOURCE),
                    str(EFFECT_INPUT_RESOLUTION_RUNTIME_SOURCE),
                    str(STATIC_MODEL_RUNTIME_SOURCE),
                    str(GEOMETRY_PRODUCT_SOURCE),
                    str(BASE_IMAGE_SAMPLE_SOURCE),
                    str(NAMED_POOL_SOURCE),
                    str(RESOURCE_BUDGET_SOURCE),
                    str(
                        REPOSITORY_ROOT
                        / "MyWallpaperX/Core/SteamWorkshopScene/Diagnostics/ScenePerformanceCounterHub.swift"
                    ),
                    str(
                        REPOSITORY_ROOT
                        / "MyWallpaperX/Core/SteamWorkshopScene/Diagnostics/SceneGPUCensus.swift"
                    ),
                    str(harness),
                    "-framework",
                    "Metal",
                    "-o",
                    str(binary),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(compilation.returncode, 0, compilation.stderr)
            completed = subprocess.run(
                [str(binary)],
                check=True,
                capture_output=True,
                text=True,
            )
            result = json.loads(completed.stdout)
            if not result["metalAvailable"]:
                self.skipTest("Metal device unavailable")
            self.assertEqual(
                result,
                {
                    "metalAvailable": True,
                    "inactiveProviderNeedsNoReservation": True,
                    "reserved": True,
                    "mixedConsumerKindsShareProviderPublication": True,
                    "aggregatePublicationMissHasNoAvailableInputs": True,
                    "aggregatePublicationIdentityDriftIsInvalid": True,
                    "preparedExtentReserved": True,
                    "preparedExtentInstalled": True,
                    "preparedExtentFallbackCaptured": True,
                    "preparedExtentCapturePublished": True,
                    "preparedExtentPublished": True,
                    "preparedExtentWrongSizeRejected": True,
                    "preparedExtentTargetBelowSourceRejected": True,
                    "hiddenWithinCapIdentity": True,
                    "hiddenOverCapNormalized": True,
                    "hiddenOverCapPublished": True,
                    "hiddenDataRejected": True,
                    "oversizedRasterizedPublished": True,
                    "oversizedDataRejected": True,
                    "geometryReservation": True,
                    "geometryPreparedOutputInstalled": True,
                    "geometryPublished": True,
                    "geometryStraightAssociatedExactlyOnce": True,
                    "geometryPublishedExactReservation": True,
                    "oversizedGeometryNormalized": True,
                    "oversizedGeometryKeepsAuthoredLocalProjection": True,
                    "geometryGraphOutputWasRasterInput": True,
                    "geometryWrongLayerRejected": True,
                    "geometryWrongSourceRejected": True,
                    "geometryWrongGenerationRejected": True,
                    "geometryInvalidAuthoredExtentRejected": True,
                    "geometryFractionalAuthoredExtentRejected": True,
                    "geometryUnrepresentableExtentRejected": True,
                    "staleGeometryRejected": True,
                    "geometryPoseNotReadyRejected": True,
                    "geometryEncodeFailureRejected": True,
                    "missingAuxiliaryOwnerRejected": True,
                    "ownedAuxiliaryPreparedBeforeColor": True,
                    "resolvedMaterialReservesFromGeometryWithoutBaseSource": True,
                    "imageProviderStillRequiresExactSource": True,
                    "graphCaptureRequired": True,
                    "unavailableBeforePublication": True,
                    "installed": True,
                    "rawCaptureRefused": True,
                    "sourceFallbackPublished": True,
                    "sourceFallbackReady": True,
                    "wrongObjectRejected": True,
                    "failedPublicationLeftReservationUnpublished": True,
                    "published": True,
                    "repeatedPublicationReusesCompletedReservation": True,
                    "publicationCount": 1,
                    "graphOutputTypedPublication": True,
                    "captureTypedPublication": True,
                    "gpuCompleted": True,
                    "copiedGraphOutputBytes": True,
                    "namedDataRetained": True,
                    "readyUsesDistinctNamedTarget": True,
                    "directInputUsesDistinctNamedTarget": True,
                    "capturedNonDefaultSourceAtom": True,
                    "inactiveModelProviderDoesNotCapture": True,
                    "modelProviderCarriesDynamicAppearance": True,
                    "wrongSizeRejected": True,
                    "epochAdvanceClearsReservation": True,
                },
            )
