#!/usr/bin/env python3

"""Atomic QuickJS layer-snapshot staging and rollback gate."""

from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SCENE_SCRIPT = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script"
QUICKJS = SCENE_SCRIPT / "QuickJSNG"

HARNESS = r'''
#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void mwx_scene_quickjs_write_diagnostic(
    char *diagnostic,
    size_t capacity,
    const char *message
) {
    if (diagnostic == NULL || capacity == 0) return;
    snprintf(diagnostic, capacity, "%s", message == NULL ? "" : message);
}

/* This isolated snapshot harness has no layer journal. The combined real-VM
 * reference gate covers recycling while journal and snapshot both own indices. */
void mwx_scene_quickjs_layer_finalize_topology(MWXSceneQuickJSDomain *domain) {
    if (domain->dynamic_layer_topology_transaction_active) abort();
}

static char *duplicate_string(const char *source) {
    size_t length = strlen(source);
    char *copy = malloc(length + 1);
    if (copy == NULL) return NULL;
    memcpy(copy, source, length + 1);
    return copy;
}

static int check(int condition, const char *label, const char *diagnostic) {
    if (condition) return 0;
    fprintf(stderr, "FAIL %s: %s\n", label, diagnostic == NULL ? "" : diagnostic);
    return 1;
}

static int check_number(double actual, double expected, const char *label) {
    if (fabs(actual - expected) < 0.000001) return 0;
    fprintf(stderr, "FAIL %s: actual=%f expected=%f\n", label, actual, expected);
    return 1;
}

static int configure_record(
    MWXSceneQuickJSLayerRecord *record,
    int64_t layer_id,
    double authored_origin,
    const char *text
) {
    memset(record, 0, sizeof(*record));
    record->layer_id = layer_id;
    record->video_source_index = UINT32_MAX;
    record->configured = true;
    record->visible = true;
    record->alpha = 1;
    record->point_size = 32;
    record->effect_count = 2;
    record->effect_visible = malloc(2);
    if (record->effect_visible == NULL) return 0;
    record->effect_visible[0] = 0; record->effect_visible[1] = 1;
    record->name = duplicate_string("layer");
    record->text = duplicate_string(text);
    record->font = duplicate_string("font");
    for (size_t index = 0; index < 3; ++index) {
        record->authored_origin[index] = authored_origin;
        record->current_origin[index] = authored_origin;
        record->scale[index] = 1;
        record->color[index] = 1;
    }
    return record->name != NULL && record->text != NULL && record->font != NULL;
}

static MWXSceneQuickJSResult stage_fields(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    double scale_value,
    double color_value,
    const char *text,
    char diagnostic[256]
) {
    double scale[3] = {scale_value, scale_value, scale_value};
    double angles[3] = {0, 0, 0};
    double color[3] = {color_value, color_value, color_value};
    return mwx_scene_quickjs_domain_update_layer_runtime_fields(
        domain,
        layer_index,
        scale,
        angles,
        0,
        1,
        1, 0,
        1,
        text,
        strlen(text),
        "font",
        4,
        32,
        color,
        diagnostic,
        256
    );
}

static int stage_video_table(MWXSceneQuickJSDomain *domain, uint64_t generation,
                             const MWXSceneQuickJSVideoObservation *rows, uint32_t binding) {
    char diagnostic[256] = {0};
    int failures = check(mwx_scene_quickjs_domain_begin_layer_snapshot(domain, generation, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "video transaction begins", diagnostic);
    for (uint32_t index = 0; index < domain->authored_layer_count; ++index)
        failures += check(mwx_scene_quickjs_domain_reuse_layer_runtime_fields(domain, index,
            diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "video transaction reuses fields", diagnostic);
    failures += check(mwx_scene_quickjs_domain_stage_video_observations(domain, rows, 2, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "video table stages", diagnostic);
    failures += check(mwx_scene_quickjs_domain_update_layer_video_source(domain, 0, binding,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "first consumer stages", diagnostic);
    failures += check(mwx_scene_quickjs_domain_update_layer_video_source(domain, 1, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "shared consumer stages", diagnostic);
    return failures;
}

static int video_table_case(MWXSceneQuickJSDomain *domain) {
    char diagnostic[256] = {0};
    MWXSceneQuickJSVideoObservation rows[2] = {{.duration=10, .rate=1, .current_time=1,
        .loop=1, .is_playing=1, .available=1, .source_incarnation={11,22}}, {0}};
    int failures = stage_video_table(domain, 10, rows, 0);
    failures += check(domain->video_observation_count == 0 && domain->layers[0].video_source_index == UINT32_MAX,
        "pending video table and binding are invisible", diagnostic);
    failures += check(mwx_scene_quickjs_domain_commit_layer_snapshot(domain, diagnostic, sizeof(diagnostic))
        == MWX_SCENE_QUICKJS_OK, "video base commits", diagnostic);
    mwx_scene_quickjs_domain_finalize_layer_snapshot(domain);
    failures += check(domain->video_observation_count == 2 && domain->layers[0].video_source_index == 0
        && domain->layers[1].video_source_index == 0 && !domain->video_observations[1].available,
        "one published row serves both consumers and preserves its empty neighbor", diagnostic);
    rows[0].current_time = 2; rows[0].source_incarnation[0] = 33; rows[0].source_incarnation[1] = 44;
    failures += stage_video_table(domain, 11, rows, UINT32_MAX);
    failures += check(mwx_scene_quickjs_domain_update_layer_video_source(domain, 0, 1,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "empty observation slot cannot become a consumer", diagnostic);
    failures += check(domain->pending_layer_snapshot[0].video_source_index == UINT32_MAX
        && domain->video_observations[0].current_time == 1 && domain->layers[0].video_source_index == 0,
        "rejected binding and pending replacement preserve active facts", diagnostic);
    mwx_scene_quickjs_domain_abort_layer_snapshot(domain);
    failures += check(domain->pending_video_observations == NULL && domain->video_observations[0].current_time == 1
        && domain->video_observations[0].source_incarnation[0] == 11 && domain->layers[0].video_source_index == 0,
        "abort discards the row and binding together", diagnostic);
    failures += stage_video_table(domain, 11, rows, UINT32_MAX);
    failures += check(mwx_scene_quickjs_domain_commit_layer_snapshot(domain, diagnostic, sizeof(diagnostic))
        == MWX_SCENE_QUICKJS_OK && domain->video_observations[0].current_time == 2
        && domain->layers[0].video_source_index == UINT32_MAX, "replacement row and withdrawal commit", diagnostic);
    failures += check(mwx_scene_quickjs_domain_rollback_layer_snapshot(domain), "video table rollback exists", diagnostic);
    failures += check(domain->video_observations[0].current_time == 1
        && domain->video_observations[0].source_incarnation[0] == 11 && domain->layers[0].video_source_index == 0,
        "rollback restores original incarnation and consumer binding", diagnostic);
    failures += check(mwx_scene_quickjs_domain_begin_layer_snapshot(domain, 11, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "sparse publication begins", diagnostic);
    for (uint32_t index = 0; index < domain->authored_layer_count; ++index)
        failures += check(mwx_scene_quickjs_domain_reuse_layer_runtime_fields(domain, index,
            diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "sparse fields reuse", diagnostic);
    failures += check(mwx_scene_quickjs_domain_stage_video_observations(domain, rows, 2, 2,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT
        && domain->pending_layer_snapshot[0].video_source_index == 0, "invalid mode changes nothing", diagnostic);
    failures += check(mwx_scene_quickjs_domain_stage_video_observations(domain, rows, 2, 1,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK
        && domain->pending_layer_snapshot[0].video_source_index == UINT32_MAX
        && domain->pending_layer_snapshot[1].video_source_index == UINT32_MAX,
        "sparse table clears previous authored bindings", diagnostic);
    failures += check(mwx_scene_quickjs_domain_update_layer_video_source(domain, 1, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK
        && mwx_scene_quickjs_domain_commit_layer_snapshot(domain, diagnostic, sizeof(diagnostic))
            == MWX_SCENE_QUICKJS_OK, "sparse explicit binding commits with table", diagnostic);
    failures += check(domain->layers[0].video_source_index == UINT32_MAX
        && domain->layers[1].video_source_index == 0 && domain->video_observations[0].current_time == 2,
        "one author binding withdrawn, other still reads the new row", diagnostic);
    failures += check(mwx_scene_quickjs_domain_rollback_layer_snapshot(domain)
        && domain->layers[0].video_source_index == 0 && domain->layers[1].video_source_index == 0
        && domain->video_observations[0].current_time == 1, "sparse rollback restores both old bindings", diagnostic);
    failures += check(mwx_scene_quickjs_domain_begin_layer_snapshot(domain, 11, 0,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "empty publication begins", diagnostic);
    for (uint32_t index = 0; index < domain->authored_layer_count; ++index)
        failures += check(mwx_scene_quickjs_domain_reuse_layer_runtime_fields(domain, index,
            diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "empty publication reuses fields", diagnostic);
    failures += check(mwx_scene_quickjs_domain_stage_video_observations(domain, NULL, 0, 1,
        diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK
        && mwx_scene_quickjs_domain_commit_layer_snapshot(domain, diagnostic, sizeof(diagnostic))
            == MWX_SCENE_QUICKJS_OK, "one operation withdraws all video data", diagnostic);
    failures += check(domain->video_observation_count == 0
        && domain->layers[0].video_source_index == UINT32_MAX
        && domain->layers[1].video_source_index == UINT32_MAX, "no stale authored consumer survives empty table", diagnostic);
    failures += check(mwx_scene_quickjs_domain_rollback_layer_snapshot(domain)
        && domain->video_observation_count == 2 && domain->layers[0].video_source_index == 0
        && domain->layers[1].video_source_index == 0, "empty rollback restores table and both consumers", diagnostic);
    return failures;
}

int main(void) {
    int failures = 0;
    char diagnostic[256] = {0};
    MWXSceneQuickJSDomain domain = {0};
    domain.layers = calloc(2, sizeof(*domain.layers));
    failures += check(domain.layers != NULL, "layer allocation", diagnostic);
    if (domain.layers == NULL) return 1;
    domain.layer_count = 2;
    domain.authored_layer_count = 2;
    domain.layer_snapshot_generation = 7;
    domain.camera_transforms.eye[0] = -9;
    domain.camera_transforms.zoom = 1;
    double camera_eye[3] = {9, 8, 7}, camera_center[3] = {9, 8, 6}, camera_up[3] = {0, 1, 0};
    failures += check(
        configure_record(&domain.layers[0], 10, 0, "old-a"),
        "first record configuration",
        diagnostic
    );
    failures += check(
        configure_record(&domain.layers[1], 20, 1, "old-b"),
        "second record configuration",
        diagnostic
    );

    MWXSceneQuickJSResult result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 8, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin commit", diagnostic);
    result = stage_fields(&domain, 0, 2, 0.25, "new-a", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage first", diagnostic);
    result = stage_fields(&domain, 1, 3, 0.75, "new-b", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage second", diagnostic);
    uint8_t effects[2] = {1, 0};
    failures += check(mwx_scene_quickjs_domain_update_layer_effects(&domain, 0, 2, effects) == MWX_SCENE_QUICKJS_OK, "stage effects", diagnostic);
    uint8_t invalid_effects[2] = {0, 2};
    failures += check(mwx_scene_quickjs_domain_update_layer_effects(&domain, 0, 2, invalid_effects) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT, "reject invalid effect snapshot", diagnostic);
    failures += check(domain.layers[0].effect_visible[0] == 0, "effects unchanged before commit", diagnostic);
    uint8_t unchanged[2] = {0, 1};
    uint8_t *peer_effects = domain.layers[1].effect_visible;
    failures += check(mwx_scene_quickjs_domain_update_layer_effects(&domain, 1, 2, unchanged) == MWX_SCENE_QUICKJS_OK, "equal peer effects stage", diagnostic);
    failures += check(mwx_scene_quickjs_domain_update_layer_effects(&domain, 0, 2, unchanged) == MWX_SCENE_QUICKJS_OK, "restaging original values supersedes first update", diagnostic);
    failures += check(mwx_scene_quickjs_domain_update_layer_effects(&domain, 0, 2, effects) == MWX_SCENE_QUICKJS_OK, "a subsequent update still wins", diagnostic);
    double committed_origin[3] = {9, 8, 7};
    result = mwx_scene_quickjs_domain_set_layer_origin(
        &domain, 0, committed_origin, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage origin", diagnostic);
    result = mwx_scene_quickjs_domain_update_camera_transforms(
        &domain, camera_eye, camera_center, camera_up, 2, diagnostic, sizeof(diagnostic));
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage camera", diagnostic);
    failures += check_number(domain.camera_transforms.eye[0], -9, "camera frozen before commit");
    result = mwx_scene_quickjs_domain_commit_layer_snapshot(
        &domain, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "commit", diagnostic);
    failures += check_number(domain.camera_transforms.eye[0], 9, "camera committed");
    failures += check_number(domain.camera_transforms.center[2], 6, "camera center committed");
    failures += check_number(domain.camera_transforms.up[1], 1, "camera up committed");
    failures += check_number(domain.camera_transforms.zoom, 2, "camera zoom committed");
    failures += check(domain.layers[0].effect_visible[0] == 1 && domain.layers[0].effect_visible[1] == 0, "effects committed", diagnostic);
    failures += check(domain.layers[1].effect_visible == peer_effects
        && domain.rollback_layer_snapshot[1].effect_visible == NULL,
        "equal effect peer keeps its original storage and has no rollback bytes", diagnostic);
    failures += check(domain.layer_snapshot_generation == 8, "committed generation", diagnostic);
    failures += check(strcmp(domain.layers[0].text, "new-a") == 0, "committed first text", diagnostic);
    failures += check_number(domain.layers[0].scale[0], 2, "committed first scale");
    failures += check_number(domain.layers[0].color[0], 0.25, "committed first color");
    failures += check_number(domain.layers[0].current_origin[0], 9, "committed explicit origin");
    failures += check(strcmp(domain.layers[1].text, "new-b") == 0, "committed second text", diagnostic);
    failures += check_number(domain.layers[1].scale[0], 3, "committed second scale");
    failures += check_number(domain.layers[1].color[0], 0.75, "committed second color");
    failures += check_number(domain.layers[1].current_origin[0], 1, "committed authored origin");

    failures += check(
        mwx_scene_quickjs_domain_rollback_layer_snapshot(&domain),
        "rollback committed snapshot",
        diagnostic
    );
    failures += check(domain.layers[0].effect_visible[0] == 0 && domain.layers[0].effect_visible[1] == 1, "effects rolled back", diagnostic);
    failures += check(domain.layers[1].effect_visible == peer_effects
        && domain.layers[1].effect_visible[0] == 0 && domain.layers[1].effect_visible[1] == 1,
        "rollback leaves an unchanged peer with its original storage and values", diagnostic);
    failures += check(domain.layer_snapshot_generation == 7, "rolled back generation", diagnostic);
    failures += check_number(domain.camera_transforms.eye[0], -9, "camera rolled back");
    failures += check_number(domain.camera_transforms.zoom, 1, "camera zoom rolled back");
    failures += check(strcmp(domain.layers[0].text, "old-a") == 0, "rolled back first text", diagnostic);
    failures += check_number(domain.layers[0].scale[0], 1, "rolled back first scale");
    failures += check_number(domain.layers[0].color[0], 1, "rolled back first color");
    failures += check_number(domain.layers[0].current_origin[0], 0, "rolled back first origin");
    failures += check(strcmp(domain.layers[1].text, "old-b") == 0, "rolled back second text", diagnostic);
    failures += check_number(domain.layers[1].scale[0], 1, "rolled back second scale");

    result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 8, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin accepted retry", diagnostic);
    result = stage_fields(&domain, 0, 2, 0.25, "new-a", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage retry first", diagnostic);
    result = stage_fields(&domain, 1, 3, 0.75, "new-b", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage retry second", diagnostic);
    result = mwx_scene_quickjs_domain_commit_layer_snapshot(
        &domain, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "commit retry", diagnostic);
    mwx_scene_quickjs_domain_finalize_layer_snapshot(&domain);

    result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 9, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin reuse", diagnostic);
    result = mwx_scene_quickjs_domain_reuse_layer_runtime_fields(
        &domain, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "reuse first", diagnostic);
    result = stage_fields(&domain, 1, 4, 0.5, "newer-b", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage after reuse", diagnostic);
    result = mwx_scene_quickjs_domain_commit_layer_snapshot(
        &domain, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "commit reuse", diagnostic);
    failures += check(strcmp(domain.layers[0].text, "new-a") == 0, "reused text preserved", diagnostic);
    failures += check_number(domain.layers[0].scale[0], 2, "reused scale preserved");
    failures += check(strcmp(domain.layers[1].text, "newer-b") == 0, "updated text after reuse", diagnostic);
    failures += check_number(domain.layers[1].scale[0], 4, "updated scale after reuse");
    mwx_scene_quickjs_domain_finalize_layer_snapshot(&domain);

    result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 10, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin destroy", diagnostic);
    double lifecycle_scale[3] = {2, 2, 2};
    double lifecycle_angles[3] = {0, 0, 0};
    double lifecycle_color[3] = {1, 1, 1};
    result = mwx_scene_quickjs_domain_update_layer_runtime_fields(
        &domain, 0, lifecycle_scale, lifecycle_angles, 1, 0, 0, 1, 1,
        "new-a", 5, "font", 4, 32, lifecycle_color,
        diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage destroy", diagnostic);
    result = stage_fields(&domain, 1, 4, 0.5, "newer-b", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage destroy peer", diagnostic);
    result = mwx_scene_quickjs_domain_commit_layer_snapshot(
        &domain, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "commit destroy", diagnostic);
    failures += check(domain.layers[0].destroyed, "destroyed lifecycle committed", diagnostic);
    failures += check(!domain.layers[0].solid, "solid false committed", diagnostic);
    failures += check(domain.layers[0].perspective == 1, "perspective true committed", diagnostic);
    failures += check(
        mwx_scene_quickjs_domain_rollback_layer_snapshot(&domain),
        "rollback destroyed lifecycle", diagnostic
    );
    failures += check(!domain.layers[0].destroyed, "destroyed lifecycle rolled back", diagnostic);
    failures += check(domain.layers[0].solid, "solid true restored", diagnostic);
    failures += check(domain.layers[0].perspective == 0, "perspective false restored", diagnostic);

    result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 10, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin rollback", diagnostic);
    result = stage_fields(&domain, 0, 7, 0.9, "poisoned-a", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage rollback first", diagnostic);
    camera_eye[0] = 17;
    failures += check(mwx_scene_quickjs_domain_update_camera_transforms(
        &domain, camera_eye, camera_center, camera_up, 3, diagnostic, sizeof(diagnostic))
        == MWX_SCENE_QUICKJS_OK, "stage aborted camera", diagnostic);
    camera_up[0] = NAN;
    failures += check(mwx_scene_quickjs_domain_update_camera_transforms(
        &domain, camera_eye, camera_center, camera_up, 3, diagnostic, sizeof(diagnostic))
        == MWX_SCENE_QUICKJS_INVALID_ARGUMENT, "reject non-finite camera", diagnostic);
    camera_up[0] = 0;
    double invalid_scale[3] = {NAN, 4, 4};
    double angles[3] = {0, 0, 0};
    double color[3] = {1, 1, 1};
    result = mwx_scene_quickjs_domain_update_layer_runtime_fields(
        &domain, 1, invalid_scale, angles, 0, 1, 1, 0, 1,
        "poisoned-b", 10, "font", 4, 32, color,
        diagnostic, sizeof(diagnostic)
    );
    failures += check(
        result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "later layer failure is typed",
        diagnostic
    );
    failures += check(domain.layer_snapshot_generation == 9, "failed generation unchanged", diagnostic);
    failures += check(strcmp(domain.layers[0].text, "new-a") == 0, "first active text unchanged before abort", diagnostic);
    failures += check_number(domain.layers[0].scale[0], 2, "first active scale unchanged before abort");
    failures += check_number(domain.layers[0].color[0], 0.25, "first active color unchanged before abort");
    mwx_scene_quickjs_domain_abort_layer_snapshot(&domain);
    failures += check(domain.pending_layer_snapshot == NULL, "abort clears pending", diagnostic);
    failures += check_number(domain.camera_transforms.eye[0], -9, "camera abort preserves current");
    failures += check_number(domain.camera_transforms.zoom, 1, "camera abort preserves zoom");
    failures += check(domain.layer_snapshot_generation == 9, "aborted generation unchanged", diagnostic);
    failures += check(strcmp(domain.layers[0].text, "new-a") == 0, "first active text unchanged after abort", diagnostic);
    failures += check_number(domain.layers[0].scale[0], 2, "first active scale unchanged after abort");
    failures += check_number(domain.layers[0].color[0], 0.25, "first active color unchanged after abort");

    result = mwx_scene_quickjs_domain_begin_layer_snapshot(
        &domain, 10, 0, diagnostic, sizeof(diagnostic)
    );
    failures += check(result == MWX_SCENE_QUICKJS_OK, "begin incomplete", diagnostic);
    result = stage_fields(&domain, 0, 5, 0.6, "incomplete-a", diagnostic);
    failures += check(result == MWX_SCENE_QUICKJS_OK, "stage incomplete first", diagnostic);
    result = mwx_scene_quickjs_domain_commit_layer_snapshot(
        &domain, diagnostic, sizeof(diagnostic)
    );
    failures += check(
        result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "incomplete commit rejected",
        diagnostic
    );
    failures += check(domain.layer_snapshot_generation == 9, "incomplete generation unchanged", diagnostic);
    failures += check(strcmp(domain.layers[0].text, "new-a") == 0, "incomplete active text unchanged", diagnostic);
    failures += check_number(domain.layers[0].color[0], 0.25, "incomplete active color unchanged");
    mwx_scene_quickjs_domain_abort_layer_snapshot(&domain);

    failures += video_table_case(&domain);
    free(domain.video_observations);
    for (uint32_t index = 0; index < domain.layer_count; ++index) {
        free(domain.layers[index].name);
        free(domain.layers[index].text);
        free(domain.layers[index].font);
        free(domain.layers[index].effect_visible);
    }
    free(domain.layers);
    return failures == 0 ? 0 : 1;
}
'''


class SceneQuickJSLayerSnapshotAtomicityTest(unittest.TestCase):
    def test_late_layer_failure_preserves_active_snapshot(self) -> None:
        clang = shutil.which("clang")
        if clang is None:
            raise unittest.SkipTest("clang is required for the layer snapshot gate")
        with tempfile.TemporaryDirectory(
            prefix="mwx-scene-layer-snapshot-"
        ) as temporary_directory:
            temporary = Path(temporary_directory)
            harness = temporary / "harness.c"
            binary = temporary / "harness"
            harness.write_text(HARNESS, encoding="utf-8")
            compilation = subprocess.run(
                [
                    clang,
                    "-std=c11",
                    "-O0",
                    "-I",
                    str(SCENE_SCRIPT),
                    "-I",
                    str(QUICKJS),
                    str(ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneQuickJSLayerSnapshotHost.c"),
                    str(harness),
                    "-lm",
                    "-o",
                    str(binary),
                ],
                cwd=ROOT,
                capture_output=True,
                text=True,
            )
            self.assertEqual(
                compilation.returncode,
                0,
                compilation.stdout + compilation.stderr,
            )
            execution = subprocess.run(
                [str(binary)], cwd=ROOT, capture_output=True, text=True
            )
            self.assertEqual(
                execution.returncode,
                0,
                execution.stdout + execution.stderr,
            )


if __name__ == "__main__":
    unittest.main()
