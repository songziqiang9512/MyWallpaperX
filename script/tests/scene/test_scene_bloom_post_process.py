#!/usr/bin/env python3
"""Real scene Bloom GPU output: zero contribution, reuse and positive halos."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_property_binding_program import SWIFT_SOURCES

ROOT = Path(__file__).resolve().parents[3]
SCENE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition'
HARNESS = ROOT / 'script/tests/fixtures/scene/SceneBloomPostProcessHarness.swift'
BLOOM_CHECKS = tuple(ROOT / 'script/tests/fixtures' / name for name in (
    'scene/SceneHDRBloomAttachmentChecks.swift', 'scene/SceneStandardBloomResizeChecks.swift'))
FAULT_HEADER = r'''
#import <Metal/Metal.h>
NS_ASSUME_NONNULL_BEGIN
void MWXArmEncoderFault(id<MTLCommandBuffer> buffer, NSUInteger index);
void MWXArmBlitFault(id<MTLCommandBuffer> buffer, NSUInteger mask);
NSUInteger MWXBlitAttempts(void);
NSUInteger MWXEncoderAttempts(void);
NSArray<NSArray<NSNumber *> *> *MWXEncoderAttachmentTrace(void);
void MWXArmPipelineFault(id<MTLDevice> device, NSUInteger index);
NSUInteger MWXPipelineAttempts(void);
void MWXArmMissingAttachmentFunction(id<MTLLibrary> library, BOOL armed);
void MWXArmNamedMissingAttachmentFunction(id<MTLLibrary> library, NSString * _Nullable name);
NSUInteger MWXMissingFunctionAttempts(void);
NS_ASSUME_NONNULL_END
'''
FAULT_SOURCE = r'''
#import "Fault.h"
#import <objc/runtime.h>
static __weak id faultBuffer;
static NSMutableArray<NSArray<NSNumber *> *> *encoderAttachments;
static NSUInteger faultIndex, attempts;
static IMP original;
static id faultEncoder(id receiver, SEL selector, MTLRenderPassDescriptor *descriptor) {
    if (receiver == faultBuffer) {
        if (++attempts == faultIndex) return nil;
        MTLRenderPassColorAttachmentDescriptor *color = descriptor.colorAttachments[0];
        id<MTLTexture> texture = color.texture;
        [encoderAttachments addObject:@[@(texture.width), @(texture.height), @(texture.pixelFormat),
            @(texture.sampleCount), @(color.loadAction), @((uintptr_t)(__bridge void *)texture)]];
    }
    return ((id (*)(id, SEL, id))original)(receiver, selector, descriptor);
}
void MWXArmEncoderFault(id<MTLCommandBuffer> buffer, NSUInteger index) {
    if (!original) {
        Method method = class_getInstanceMethod(object_getClass(buffer),
            @selector(renderCommandEncoderWithDescriptor:));
        original = method_setImplementation(method, (IMP)faultEncoder);
    }
    faultBuffer = buffer;
    faultIndex = index;
    attempts = 0;
    encoderAttachments = [NSMutableArray array];
}
NSUInteger MWXEncoderAttempts(void) { return attempts; }
NSArray<NSArray<NSNumber *> *> *MWXEncoderAttachmentTrace(void) { return encoderAttachments; }
static __weak id blitFaultBuffer;
static NSUInteger blitMask, blitAttempts;
static IMP blitOriginal;
static id faultBlit(id receiver, SEL selector) {
    if (receiver == blitFaultBuffer) {
        BOOL fails = (blitMask & 1) != 0;
        blitMask >>= 1;
        ++blitAttempts;
        if (fails) return nil;
    }
    return ((id (*)(id, SEL))blitOriginal)(receiver, selector);
}
void MWXArmBlitFault(id<MTLCommandBuffer> buffer, NSUInteger mask) {
    if (!blitOriginal) {
        Method method = class_getInstanceMethod(object_getClass(buffer), @selector(blitCommandEncoder));
        blitOriginal = method_setImplementation(method, (IMP)faultBlit);
    }
    blitFaultBuffer = buffer;
    blitMask = mask;
    blitAttempts = 0;
}
NSUInteger MWXBlitAttempts(void) { return blitAttempts; }
static id faultDevice;
static NSUInteger pipelineIndex, pipelineAttempts;
static IMP pipelineOriginal;
static id faultPipeline(id receiver, SEL selector, id descriptor, NSError **error) {
    if (receiver == faultDevice && ++pipelineAttempts == pipelineIndex) {
        if (error) *error = [NSError errorWithDomain:@"BloomFixture" code:1 userInfo:nil];
        return nil;
    }
    return ((id (*)(id, SEL, id, NSError **))pipelineOriginal)(receiver, selector, descriptor, error);
}
void MWXArmPipelineFault(id<MTLDevice> device, NSUInteger index) {
    if (!pipelineOriginal) {
        Method method = class_getInstanceMethod(object_getClass(device),
            @selector(newRenderPipelineStateWithDescriptor:error:));
        pipelineOriginal = method_setImplementation(method, (IMP)faultPipeline);
    }
    faultDevice = device;
    pipelineIndex = index;
    pipelineAttempts = 0;
}
NSUInteger MWXPipelineAttempts(void) { return pipelineAttempts; }
static NSString *missingFunction;
static NSUInteger missingFunctionAttempts;
static IMP functionOriginal;
static id faultFunction(id receiver, SEL selector, NSString *name) {
    if (missingFunction && [name isEqualToString:missingFunction]) {
        ++missingFunctionAttempts;
        return nil;
    }
    return ((id (*)(id, SEL, id))functionOriginal)(receiver, selector, name);
}
void MWXArmNamedMissingAttachmentFunction(id<MTLLibrary> library, NSString *name) {
    if (!functionOriginal) {
        Method method = class_getInstanceMethod(object_getClass(library), @selector(newFunctionWithName:));
        functionOriginal = method_setImplementation(method, (IMP)faultFunction);
    }
    missingFunction = [name copy];
    missingFunctionAttempts = 0;
}
void MWXArmMissingAttachmentFunction(id<MTLLibrary> library, BOOL armed) {
    MWXArmNamedMissingAttachmentFunction(library, armed ? @"sceneDisplayMappingAttachmentFragment" : nil);
}
NSUInteger MWXMissingFunctionAttempts(void) { return missingFunctionAttempts; }

'''

class SceneBloomPostProcessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        identity_paths = [Path(__file__), HARNESS, *BLOOM_CHECKS, *SWIFT_SOURCES,
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyDefinitionParser.swift",
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift",
            ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift",
            *(SCENE / name for name in ("SceneBloomPostProcess.swift", "SceneBloomPostProcess.metal",
                "SceneDisplayMappingPostProcess.swift", "SceneDisplayMappingPostProcess.metal",
                "SceneImageLayer.metal", "SceneDistanceFog.metalh", "SceneMainPassEncoder.swift"))]
        identity = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in identity_paths}
        evidence = Path(os.environ["MWX_BLOOM_GPU_EVIDENCE"]) if os.environ.get("MWX_BLOOM_GPU_EVIDENCE") else None
        if evidence:
            evidence.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="mwx-bloom-gpu-") as directory:
            folder = Path(directory)
            (folder / "Fault.h").write_text(FAULT_HEADER)
            (folder / "Fault.m").write_text(FAULT_SOURCE)
            commands = [
                ["xcrun", "clang", "-fobjc-arc", "-c", str(folder / "Fault.m"),
                 "-o", str(folder / "fault.o")],
                ["xcrun", "-sdk", "macosx", "metal", "-c",
                 str(SCENE / "SceneBloomPostProcess.metal"), "-o", str(folder / "bloom.air")],
                ["xcrun", "-sdk", "macosx", "metal", "-c",
                 str(SCENE / "SceneDisplayMappingPostProcess.metal"),
                 "-o", str(folder / "display-mapping.air")],
                ["xcrun", "-sdk", "macosx", "metal", "-c",
                 str(SCENE / "SceneImageLayer.metal"), "-o", str(folder / "image-layer.air")],
                ["xcrun", "-sdk", "macosx", "metallib", str(folder / "bloom.air"),
                 str(folder / "display-mapping.air"), str(folder / "image-layer.air"),
                 "-o", str(folder / "default.metallib")],
                ["swiftc","-import-objc-header",str(folder / "Fault.h"),str(folder / "fault.o"),*map(str, SWIFT_SOURCES),str(ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyDefinitionParser.swift"),str(SCENE / "SceneBloomPostProcess.swift"),str(SCENE / "SceneDisplayMappingPostProcess.swift"),str(SCENE / "SceneMainPassEncoder.swift"), str(ROOT / "MyWallpaperX/Core/PlaybackControl/PlaybackPerformanceProfile.swift"),str(HARNESS),*map(str, BLOOM_CHECKS),"-module-cache-path",str(folder / "module-cache"),"-o",str(folder / "run"),Path(__file__).resolve().parents[3] / "MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift"],
            ]
            for index, command in enumerate(commands):
                compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
                if evidence:
                    (evidence / f"compile-{index}.log").write_text(compiled.stdout + compiled.stderr)
                if compiled.returncode:
                    raise RuntimeError(compiled.stderr)
            result = subprocess.run([str(folder / "run")], capture_output=True,
                                    text=True, check=True, timeout=120)
            cls.result = json.loads(result.stdout)
            if identity != {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in identity_paths}:
                raise RuntimeError("Bloom GPU source inputs changed during gate")
            if evidence:
                (evidence / "gpu-output.json").write_text(json.dumps({"sourceSHA256": identity,
                    "binarySHA256": hashlib.sha256((folder / "run").read_bytes()).hexdigest(),
                    "metallibSHA256": hashlib.sha256((folder / "default.metallib").read_bytes()).hexdigest(),
                    "compileReturnCodes": [0] * len(commands), "harnessReturnCode": result.returncode,
                    "gpu": cls.result}, indent=2, sort_keys=True) + "\n")

    def test_ldr_halo_profiles_keep_physical_pixel_extent_across_output_sizes(self):
        # Fixed black-box observations from gray/white rectangles, 2026-10-09.
        # Profiles sample 1/4/8/16/24/32/40 physical pixels beyond the right/bottom edge.
        expected = {
            "ldrGray1210": (179, [24, 21, 17, 10, 5, 2, 1], [24, 21, 17, 10, 5, 2, 1]),
            "ldrWhite1210": (255, [110, 95, 76, 45, 23, 10, 3], [111, 97, 78, 46, 24, 10, 3]),
            "ldrWhite800": (255, [109, 94, 75, 44, 22, 10, 4], [111, 95, 79, 45, 24, 10, 4]),
        }
        for name, (center, profile_x, profile_y) in expected.items():
            actual = self.result[name]
            self.assertTrue(actual["encoded"], name)
            self.assertEqual(actual["changedAlpha"], 0, name)
            self.assertEqual(actual["centerBGRA"][3], 255, name)
            for channel in actual["centerBGRA"][:3]:
                self.assertLessEqual(abs(channel - center), 2, (name, "center", channel))
            for axis, target in (("profileX", profile_x), ("profileY", profile_y)):
                for distance, value, observed in zip([1, 4, 8, 16, 24, 32, 40], actual[axis], target, strict=True):
                    with self.subTest(case=name, axis=axis, distance=distance):
                        self.assertLessEqual(abs(value - observed), 2, (value, observed))

    def test_authored_bindings_reach_gpu_and_change_on_the_next_frame(self):
        self.assertTrue(self.result["bindingAdmitted"])
        self.assertTrue(self.result["invalidFallsBack"])
        self.assertTrue(self.result["floatOverflowFallsBack"])
        for suffix in ("On", "OnAgain", "PartialTint"):
            self.assertGreater(self.result["dynamic" + suffix]["changedRGB"], 0)
            self.assertEqual(self.result["dynamic" + suffix]["encoderAttempts"], 4)
        for suffix in ("Off", "Zero", "Threshold", "Tint"):
            self.assertEqual(self.result["dynamic" + suffix]["changedRGB"], 0)
        for suffix in ("On", "Off", "Zero", "Threshold", "Tint", "OnAgain"):
            self.assertEqual(self.result["dynamic" + suffix]["changedAlpha"], 0)
        self.assertFalse(self.result["dynamicTint"]["encoded"])
        self.assertEqual(self.result["dynamicTint"]["encoderAttempts"], 0)
        self.assertFalse(self.result["dynamicThreshold"]["encoded"])
        self.assertEqual(self.result["dynamicThreshold"]["encoderAttempts"], 0)
        self.assertEqual(self.result["dynamicExtremeTint"]["encoderAttempts"], 4)

    def test_optional_native_open_failure_preserves_original_single_sample_color(self):
        if "nativeOpenFallback" not in self.result:
            self.skipTest("requires Metal memoryless color and depth with 4× MSAA")
        self.assertEqual(self.result["nativeOpenFallback"], [True, True, True])

    def test_cropped_seed_preserves_signed_hdr_alpha_and_reports_writeback_failure(self):
        if "croppedColorSeed" not in self.result:
            self.skipTest("requires Metal memoryless color and depth with 4× MSAA")
        self.assertEqual(self.result["croppedColorSeed"], [True, True])

    def test_hdr_authored_fields_compile_to_typed_scene_targets(self):
        self.assertTrue(self.result["hdrFieldsAdmitted"])

    def test_hdr_typed_values_remain_separate_from_standard_bloom(self):
        self.assertTrue(self.result["hdrTypedConfiguration"])
        self.assertTrue(self.result["hdrDoesNotActivateStandardProfile"])

    def test_hdr_gpu_parameters_change_energy_spread_threshold_and_tint(self):
        base = self.result["hdrGPUbase"]
        for name in ("base", "strong", "threshold", "feather", "scatter", "wide", "hugeIterations", "baseAgain", "tint"):
            value = self.result["hdrGPU" + name]
            for key in ("prepared", "encoded", "completed", "alpha", "finite"):
                self.assertTrue(value[key], (name, key))
        self.assertEqual(base["near"][:3], [0, 0, 0])
        self.assertGreater(base["near"][3], 0)
        self.assertGreater(base["near"][4], base["near"][3])
        self.assertGreater(self.result["hdrGPUstrong"]["near"][3], base["near"][3])
        self.assertGreater(self.result["hdrGPUthreshold"]["near"][1], 0)
        self.assertGreater(self.result["hdrGPUfeather"]["near"][2], 0)
        self.assertGreater(self.result["hdrGPUscatter"]["near"][3], base["near"][3])
        self.assertGreater(self.result["hdrGPUwide"]["far"][3], base["far"][3])
        self.assertEqual(self.result["hdrGPUtint"]["green"], [0] * 5)
        self.assertEqual(self.result["hdrGPUtint"]["near"], base["near"])
        self.assertEqual(self.result["hdrGPUbaseAgain"]["near"], base["near"])

    def test_hdr_threshold_preserves_thin_peaks_across_phase_and_odd_edges(self):
        ratios = []
        for width in (1, 24):
            for phase in (0, 1):
                pair = [self.result[f"hdrShape{width}-{phase}-{threshold}"] for threshold in (0, 1)]
                for row in pair:
                    for key in ("prepared", "encoded", "completed", "alpha", "finite"):
                        self.assertTrue(row[key], (width, phase, key))
                    self.assertGreater(row["excess"], 0)
                ratios.append(pair[1]["excess"] / pair[0]["excess"])
        for ratio in ratios:
            self.assertAlmostEqual(ratio, 0.75, delta=0.02)
        self.assertLess(max(ratios) - min(ratios), 0.02)
        self.assertTrue(self.result["hdrShapeBelow"]["unchanged"])
        for name in ("hdrShapeHard", "hdrEdge640x256", "hdrEdge641x257", "hdrEdge1x3", "hdrEdge3x1", "hdrEdge3x3", "hdrEdge7x5", "hdrEdge1x5"):
            row = self.result[name]
            self.assertTrue(row["encoded"] and row["completed"] and row["alpha"] and row["finite"], name)
            self.assertGreater(row["excess"], 0, name)

    def test_hdr_black_tint_skips_cold_and_warm_work_and_restores_partial_color(self):
        for phase in ("cold", "warm"):
            row = self.result["hdrTintSwitch" + phase]
            self.assertTrue(row["prepared"] and row["completed"] and row["unchanged"], row)
            self.assertFalse(row["encoded"], row)
            self.assertEqual((row["reservedBytes"], row["attempts"]), (0, 0))
        colored = self.result["hdrTintSwitchcolor"]
        restored = self.result["hdrTintSwitchrestored"]
        for key in ("encoded", "completed", "alpha", "prepared", "finite"):
            self.assertTrue(colored[key], (key, colored))
        self.assertGreater(colored["attempts"], 0)
        self.assertGreater(colored["reservedBytes"], 0)
        self.assertGreater(colored["excess"], 0)
        self.assertEqual(restored, dict(colored, reservedBytes=0))

    def test_hdr_black_tint_keeps_combined_display_output_in_sdr_and_edr(self):
        parity = self.result.get("hdrBlackDisplayMapping")
        if parity is None:
            self.skipTest("HDR Bloom attachment input requires Metal Apple family 2")
        self.assertEqual(parity, [True, True])

    def test_hdr_attachment_and_sampled_reconstruction_agree(self):
        result = self.result["hdrAttachment"]
        if not result["supported"]:
            self.skipTest("HDR Bloom attachment input requires Metal Apple family 2")
        self.assertEqual(result["failures"], [], result)

    def test_hdr_gpu_failure_is_local_and_next_frame_recovers(self):
        for key in ("zero", "invalid", "unsupportedZeroLevels", "unsupportedOneLevel"):
            value = self.result["hdrGPU" + key]
            self.assertTrue(value["unchanged"])
            self.assertEqual(value["attempts"], 0)
        for index in range(1, 7):
            value = self.result[f"hdrGPUfault{index}"]
            self.assertFalse(value["encoded"])
            self.assertTrue(value["unchanged"])
            self.assertEqual(value["attempts"], index)
            self.assertTrue(self.result[f"hdrGPUrecover{index}"]["encoded"])

    def test_edr_output_matches_public_colorsync_transfer_and_current_headroom(self):
        self.assertTrue(self.result["edrColorSyncTransferAndHeadroom"])

    def test_low_hdr_sdr_transfer_matches_colorsync_on_both_inputs(self):
        self.assertTrue(self.result["linearSDRLinearTarget"])
        self.assertTrue(self.result["linearSDREncodedTarget"])

    # Original capture quality is unknown; a new Ultra run confirms only the five labeled points.
    def test_hdr_uniform_field_keeps_legacy_quality_unknown_observations(self):
        expected = [25, 51, 64, 127, 85, 6, 13, 5, 13, 159, 121, 51, 28]
        for index, (actual, target) in enumerate(zip(self.result["hdrUniformOfficial"], expected, strict=True)):
            scope = "current-ultra-subset" if index in (0, 2, 3, 4, 6) else "legacy-quality-unknown"
            with self.subTest(scope=scope, index=index):
                self.assertLessEqual(abs(actual - target), 1, (index, actual, target))

    def test_hdr_superwhite_stays_finite_and_retired_capacity_can_be_replaced(self):
        self.assertTrue(self.result["hdrFiniteSuperwhite"])
        self.assertTrue(self.result["hdrLargeFiniteParameters"])
        self.assertLessEqual(abs(self.result["hdrLargeScatterSmallStrength"] - 130), 1)
        replacement = self.result["hdrBudgetReplacement"]
        self.assertTrue(replacement["prepared"])
        self.assertTrue(replacement["encoded"])
        self.assertTrue(replacement["alpha"])

    def test_pipeline_preparation_is_complete_or_unavailable_and_never_repeated_per_frame(self):
        self.assertTrue(self.result["prepareOnce"])
        for index in range(1, 4):
            self.assertTrue(self.result[f"pipelineFailure{index}"])
            self.assertTrue(self.result[f"pipelineRecovery{index}"])

    def test_each_failed_pass_preserves_source_and_stops_the_chain(self):
        for index in range(1, 5):
            with self.subTest(pass_index=index):
                failed = self.result[f"fault{index}"]
                self.assertFalse(failed["encoded"])
                self.assertEqual(failed["encoderAttempts"], index)
                self.assertEqual(failed["changedRGB"], 0)
                self.assertEqual(failed["changedAlpha"], 0)
                recovered = self.result[f"recovery{index}"]
                self.assertTrue(recovered["encoded"])
                self.assertGreater(recovered["changedRGB"], 0)
                self.assertEqual(recovered["changedAlpha"], 0)

    def test_combo_condition_controls_gpu_bloom(self):
        self.assertTrue(self.result["comboAdmitted"])
        self.assertGreater(self.result["comboglow"]["changedRGB"], 0)
        self.assertEqual(self.result["comboplain"]["changedRGB"], 0)
        self.assertEqual(self.result["comboplain"]["encoderAttempts"], 0)

    def test_zero_contribution_and_disabled_are_pixel_identical(self):
        for name, values in self.result.items():
            if name.endswith(("Zero", "Threshold", "Disabled")):
                with self.subTest(case=name):
                    self.assertFalse(values["encoded"])
                    self.assertEqual(values["encoderAttempts"], 0)
                    self.assertEqual(values["changedRGB"], 0)
                    self.assertEqual(values["changedAlpha"], 0)

        self.assertFalse(self.result["aboveCeiling"]["encoded"])
        self.assertEqual(self.result["aboveCeiling"]["changedRGB"], 0)
        self.assertEqual(self.result["aboveCeiling"]["changedAlpha"], 0)
        self.assertEqual(self.result["unsafeGain"]["encoderAttempts"], 4)
        self.assertEqual(self.result["belowCeiling"]["encoderAttempts"], 4)
        self.assertGreater(self.result["belowCeiling"]["changedRGB"], 0)

    def test_positive_bloom_and_reuse_add_light_without_changing_alpha(self):
        resize = self.result["standardResize"]
        self.assertEqual(resize["failures"], [], resize)
        # Both widths reuse 32/16-wide attachments, but their source pixel steps differ.
        for name, expected in (
            ("smallControl", [30, 27, 23, 15, 8]),
            ("sameTargetsControl", [31, 28, 23, 16, 8]),
        ):
            with self.subTest(case=name):
                halo = resize[name]["halo"]
                for value, reference in zip(halo, expected, strict=True):
                    self.assertLessEqual(abs(value - reference), 1, (halo, expected))
        self.assertTrue(self.result["floatBloom"])
        self.assertTrue(self.result["floatBlackEncoded"])
        for name in ["positive", "reusePositive"]:
            self.assertTrue(self.result[name]["encoded"])
            self.assertGreater(self.result[name]["changedRGB"], 0)
            self.assertEqual(self.result[name]["darkened"], 0)
            self.assertEqual(self.result[name]["changedAlpha"], 0)

    def test_warm_quality_switch_restores_halo_and_releases_budget_after_disabled_completion(self):
        switch = self.result["standardResize"]["qualitySwitch"]
        self.assertEqual(switch["failures"], [], switch)

    def test_display_mapping_refuses_mismatched_source_and_bypasses_non_hdr_route(self):
        gated = self.result["dmGatedZeroWork"]
        self.assertFalse(gated["encoded"])
        self.assertTrue(gated["bytesEqual"])
        self.assertEqual(gated["encoderAttempts"], 0)
        self.assertTrue(self.result["dmNilRouteZeroWork"])

    def test_hdr_sdr_export_preserves_ordinary_colors_and_clips_only_superwhite(self):
        ladder = self.result["dmLadderGPU"]
        for field in ("encoded", "sdrBitExact", "alphaBitExact", "sdrBounded", "grayPreserved"):
            self.assertTrue(ladder[field], field)
        self.assertEqual(self.result["dmWhiteProbes"], [1, 1, 1, 1, 1])
        color = self.result["dmColorHighlight"]
        self.assertTrue(color["greenBlueBitExact"])
        self.assertTrue(color["redSaturated"])

    def test_superwhite_contributes_bloom_before_sdr_export_without_source_writeback(self):
        for field, passed in self.result["dmSuperwhiteBloom"].items():
            self.assertTrue(passed, field)

    def test_display_mapping_gpu_sanitizes_only_nonfinite_or_out_of_range_channels(self):
        self.assertTrue(self.result["dmNonFiniteGPU"])

    def test_accumulating_main_pass_does_not_remap_retained_display_color(self):
        self.assertTrue(self.result["dmAccumulatingPassUnchanged"])

    def test_display_mapping_pipeline_failure_fails_soft_and_recovers(self):
        self.assertTrue(self.result["dmPipelineFailure1"])
        self.assertTrue(self.result["dmPipelineNoOp"])
        self.assertTrue(self.result["dmPipelineRecovery1"])

    def test_display_mapping_encoder_failure_preserves_source(self):
        fault = self.result["dmEncoderFault"]
        self.assertFalse(fault["encoded"])
        self.assertTrue(fault["bytesEqual"])
        recovery = self.result["dmEncoderRecovery"]
        self.assertTrue(recovery["encoded"])
        self.assertTrue(recovery["mapped"])

if __name__ == "__main__":
    unittest.main()
