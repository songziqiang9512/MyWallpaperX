#include "SceneQuickJSInternal.h"

#include <math.h>
#include <float.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

enum PuppetBoneFunction {
    PUPPET_BONE_COUNT, PUPPET_BONE_INDEX, PUPPET_BONE_PARENT_INDEX,
    PUPPET_BONE_GET_WORLD, PUPPET_BONE_GET_LOCAL,
    PUPPET_BONE_SET_WORLD, PUPPET_BONE_SET_LOCAL,
    PUPPET_BONE_GET_LOCAL_ORIGIN, PUPPET_BONE_SET_LOCAL_ORIGIN,
    PUPPET_BONE_GET_ANGLES, PUPPET_BONE_SET_ANGLES,
    PUPPET_ATTACHMENT_INDEX, PUPPET_ATTACHMENT_MATRIX,
    PUPPET_BONE_APPLY_IMPULSE,
};

JSValue mwx_scene_quickjs_layer_make_mat4(JSContext *context, MWXSceneQuickJSDomain *domain,
                         const double matrix[16]) {
    JSValue values = JS_NewArray(context);
    if (JS_IsException(values)) return values;
    for (uint32_t i = 0; i < 16; ++i) {
        JSValue v = JS_NewFloat64(context, matrix[i]);
        if (JS_SetPropertyUint32(context, values, i, v) < 0) {
            JS_FreeValue(context, values);
            return JS_EXCEPTION;
        }
    }
    JSValue args[1] = { values };
    JSValue result = JS_CallConstructor(context, domain->mat4_constructor, 1, args);
    JS_FreeValue(context, values);
    return result;
}

static bool read_mat4(JSContext *context, JSValueConst value, double output[16]) {
    if (!JS_IsObject(value)) return false;
    JSValue elements = JS_GetPropertyStr(context, value, "m");
    if (JS_IsException(elements) || !JS_IsObject(elements)) {
        JS_FreeValue(context, elements); return false;
    }
    for (uint32_t i = 0; i < 16; ++i) {
        JSValue component = JS_GetPropertyUint32(context, elements, i);
        double candidate = 0;
        bool valid = !JS_IsException(component) &&
            JS_ToFloat64(context, &candidate, component) >= 0 && isfinite(candidate);
        JS_FreeValue(context, component);
        if (!valid) { JS_FreeValue(context, elements); return false; }
        output[i] = candidate;
    }
    JS_FreeValue(context, elements);
    return true;
}

typedef struct {
    char *name;
    double local[16];
    size_t write;
} RigJoint;

struct MWXSceneQuickJSRig {
    MWXSceneQuickJSRig *next;
    int64_t layer;
    uint32_t count, attachment_count;
    RigJoint *attachments;
    RigJoint joints[];
};

void mwx_scene_quickjs_free_rigs(MWXSceneQuickJSDomain *domain) {
    while (domain->rigs) {
        MWXSceneQuickJSRig *rig = domain->rigs;
        domain->rigs = rig->next;
        for (uint32_t i = 0; i < rig->count; ++i) free(rig->joints[i].name);
        for (uint32_t i = 0; i < rig->attachment_count; ++i) free(rig->attachments[i].name);
        free(rig->attachments);
        free(rig);
    }
}

MWXSceneQuickJSRig *mwx_scene_quickjs_rig(MWXSceneQuickJSDomain *domain, int64_t layer_id,
    uint32_t count, const double *locals) {
    MWXSceneQuickJSRig *rig = domain->rigs;
    while (rig && rig->layer != layer_id) rig = rig->next;
    if (!locals) return rig;
    if (!count || count > MWX_SCENE_QUICKJS_MAX_PUPPET_BONES) return NULL;
    if (!rig) {
        rig = calloc(1, sizeof(*rig) + count * sizeof(RigJoint));
        if (!rig) return NULL;
        rig->count = count;
        rig->layer = layer_id;
        rig->next = domain->rigs;
        domain->rigs = rig;
    }
    if (count != rig->count) return NULL;
    for (uint32_t i = 0; i < count; ++i)
        memcpy(rig->joints[i].local, locals + i * 16, 16 * sizeof(double));
    return rig;
}

void mwx_scene_quickjs_rig_name(MWXSceneQuickJSRig *rig, uint32_t index, const char *name) {
    if (index < rig->count && !rig->joints[index].name) rig->joints[index].name = strdup(name);
}

void mwx_scene_quickjs_rig_pose(MWXSceneQuickJSRig *rig, uint32_t count, const float *locals) {
    if (count != rig->count) return;
    for (uint32_t i = 0; i < count; ++i)
        for (int k = 0; k < 16; ++k) rig->joints[i].local[k] = locals[16*i+k];
}

void mwx_scene_quickjs_rig_attachment(MWXSceneQuickJSRig *rig, const char *name, const float *matrix) {
    uint32_t i = 0;
    while (i < rig->attachment_count && strcmp(rig->attachments[i].name, name)) ++i;
    if (i == rig->attachment_count) {
        RigJoint *rows = realloc(rig->attachments, (i+1) * sizeof(RigJoint));
        if (!rows) return;
        rig->attachments = rows;
        rows[i].name = strdup(name);
        if (!rows[i].name) return;
        ++rig->attachment_count;
    }
    for (int k = 0; k < 16; ++k) rig->attachments[i].local[k] = matrix[k];
}

static void set_angles(double *m, const double a[3]) {
    double cx = cos(a[0]), sx = sin(a[0]), cy = cos(a[1]), sy = sin(a[1]), cz = cos(a[2]), sz = sin(a[2]);
    const double basis[3][3] = {{cz*cy, sz*cy, -sy},
        {cz*sy*sx-sz*cx, sz*sy*sx+cz*cx, cy*sx}, {cz*sy*cx+sz*sx, sz*sy*cx-cz*sx, cy*cx}};
    for (int i = 0; i < 3; ++i) {
        double *v = m + 4*i;
        double scale = hypot(hypot(v[0], v[1]), v[2]);
        for (int j = 0; j < 3; ++j) v[j] = basis[i][j] * scale;
    }
}

// Column-major matrices at the VM boundary. Reject values that cannot reach
// the Float skinning ABI; all candidate work stays off the committed pose.
static bool puppet_matrix_finite(const double m[16]) {
    for (int i = 0; i < 16; ++i)
        if (!isfinite(m[i]) || fabs(m[i]) > FLT_MAX) return false;
    return true;
}

static bool puppet_matrix_multiply(const double a[16], const double b[16], double out[16]) {
    double result[16] = {0};
    for (int col = 0; col < 4; ++col)
        for (int row = 0; row < 4; ++row)
            for (int k = 0; k < 4; ++k)
                result[col * 4 + row] += a[k * 4 + row] * b[col * 4 + k];
    if (!puppet_matrix_finite(result)) return false;
    memcpy(out, result, sizeof(result));
    return true;
}

static bool puppet_matrix_inverse(const double source[16], double result[16]) {
    double rows[4][8] = {0};
    if (!puppet_matrix_finite(source)) return false;
    for (int row = 0; row < 4; ++row) {
        for (int col = 0; col < 4; ++col) rows[row][col] = source[col * 4 + row];
        rows[row][row + 4] = 1;
    }
    for (int col = 0; col < 4; ++col) {
        int pivot = col;
        for (int row = col + 1; row < 4; ++row)
            if (fabs(rows[row][col]) > fabs(rows[pivot][col])) pivot = row;
        if (!isfinite(rows[pivot][col]) || rows[pivot][col] == 0) return false;
        for (int k = 0; k < 8; ++k) {
            double swap = rows[col][k]; rows[col][k] = rows[pivot][k]; rows[pivot][k] = swap;
        }
        double divisor = rows[col][col];
        for (int k = 0; k < 8; ++k) rows[col][k] /= divisor;
        for (int row = 0; row < 4; ++row) if (row != col) {
            double factor = rows[row][col];
            for (int k = 0; k < 8; ++k) rows[row][k] -= factor * rows[col][k];
        }
    }
    for (int row = 0; row < 4; ++row)
        for (int col = 0; col < 4; ++col) result[col * 4 + row] = rows[row][col + 4];
    return puppet_matrix_finite(result);
}

static bool puppet_world_pose(uint32_t count, const int32_t *parents,
    const double layer[16], const double local[][16], double world[][16]) {
    for (uint32_t bone = 0; bone < count; ++bone) {
        int32_t parent = parents[bone];
        if (parent < -1 || parent >= (int32_t)bone || !puppet_matrix_finite(local[bone])) return false;
        if (!puppet_matrix_multiply(parent < 0 ? layer : world[parent], local[bone], world[bone])) return false;
    }
    return true;
}

static JSValue puppet_bone_call(JSContext *context, JSValueConst this_value,
                                int argc, JSValueConst *argv, int magic,
                                void *opaque) {
    (void)this_value;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    MWXSceneQuickJSLayerRecord *record = mwx_scene_quickjs_layer_record_for_handle(handle, MWX_SCENE_QUICKJS_LAYER_OWNER_BOUND);
    if (!record) return JS_ThrowTypeError(context, "Puppet bone handle is unavailable");
    MWXSceneQuickJSOwner *owner = handle->domain->active_owner;
    MWXSceneQuickJSRig *rig = handle->rig;
    if (magic == PUPPET_ATTACHMENT_INDEX || magic == PUPPET_ATTACHMENT_MATRIX) {
        if (!rig || argc != 1) return JS_ThrowTypeError(context, "attachment lookup expects one argument");
        if (magic == PUPPET_ATTACHMENT_MATRIX) {
            uint32_t i;
            if (JS_ToUint32(context, &i, argv[0]) < 0) return JS_EXCEPTION;
            return i < rig->attachment_count ? mwx_scene_quickjs_layer_make_mat4(context, handle->domain,
                rig->attachments[i].local) : JS_NULL;
        }
        const char *name = JS_ToCString(context, argv[0]);
        if (!name) return JS_EXCEPTION;
        int index = -1;
        for (uint32_t i = 0; i < rig->attachment_count; ++i)
            if (!strcmp(name, rig->attachments[i].name)) { index = (int)i; break; }
        JS_FreeCString(context, name);
        return JS_NewInt32(context, index);
    }
    if (handle->owner_target) rig = NULL;
    uint32_t count = rig ? rig->count : owner->puppet_bone_count;
    if (!count || (!rig && owner->puppet_bone_layer_id != record->layer_id))
        return JS_ThrowTypeError(context, "Puppet bone handle is unavailable");
    if (magic == PUPPET_BONE_COUNT) {
        if (argc != 0) return JS_ThrowTypeError(context, "getBoneCount expects no arguments");
        return JS_NewInt32(context, (int32_t)count);
    }
    const bool lookup = magic == PUPPET_BONE_INDEX || magic == PUPPET_BONE_PARENT_INDEX;
    const bool setter = magic == PUPPET_BONE_SET_WORLD || magic == PUPPET_BONE_SET_LOCAL
        || magic == PUPPET_BONE_SET_LOCAL_ORIGIN || magic == PUPPET_BONE_SET_ANGLES;
    const bool impulse = magic == PUPPET_BONE_APPLY_IMPULSE;
    if (impulse ? (argc != 2 && argc != 3) : argc != (setter ? 2 : 1))
        return JS_ThrowTypeError(context, "invalid bone API argument count");
    int32_t bone_index = -1;
    if (JS_IsString(argv[0])) {
        size_t length = 0;
        const char *name = JS_ToCStringLen(context, &length, argv[0]);
        if (name == NULL) return JS_EXCEPTION;
        for (uint32_t i = 0; i < count; ++i) {
            const char *candidate = rig ? rig->joints[i].name : owner->puppet_bone_names[i];
            if (length > 0 && candidate != NULL &&
                strlen(candidate) == length &&
                memcmp(candidate, name, length) == 0) {
                bone_index = (int32_t)i; break;
            }
        }
        JS_FreeCString(context, name);
    } else {
        double index;
        if (JS_ToFloat64(context, &index, argv[0]) < 0) return JS_EXCEPTION;
        if (isfinite(index) && index >= 0 && index < count && floor(index) == index)
            bone_index = (int32_t)index;
    }
    if (lookup) return JS_NewInt32(context,
        magic == PUPPET_BONE_PARENT_INDEX && bone_index >= 0
            ? owner->puppet_bone_parent[bone_index] : bone_index);
    if (bone_index < 0) return JS_ThrowRangeError(context, "bone index is out of range");
    uint32_t bone = (uint32_t)bone_index;
    const double *local = rig ? rig->joints[bone].local : owner->puppet_bone_local[bone];
    // Cross-layer setters compose within this journal. A discarded journal never changes the shared pose.
    if (rig && rig->joints[bone].write < owner->puppet_bone_mutation_count) {
        const MWXSceneQuickJSPuppetBoneMutation *last = &owner->puppet_bone_mutations[rig->joints[bone].write];
        if (last->layer_id == rig->layer && last->bone_index == bone_index)
            local = last->payload.matrix;
    }
    if (magic == PUPPET_BONE_GET_ANGLES) {
        double angles[] = {atan2(local[6], local[10]), atan2(-local[2], hypot(local[0], local[1])),
                           atan2(local[1], local[0])};
        return mwx_scene_quickjs_layer_make_vec3(context, handle->domain, angles);
    }
    if (impulse && owner->puppet_bone_impulse_unavailable[bone] != 0)
        return JS_ThrowTypeError(context, "bone physics impulse is unsupported for this bone");
    if (magic == PUPPET_BONE_GET_LOCAL_ORIGIN)
        return mwx_scene_quickjs_layer_make_vec3(context, handle->domain, local + 12);
    if (magic == PUPPET_BONE_GET_WORLD && bone_index == owner->puppet_bone_query_world_anchor) {
        int32_t parent = owner->puppet_bone_parent[bone];
        const double *basis = parent < 0 ? owner->puppet_layer_to_world : owner->puppet_bone_world[parent];
        double query_world[16];
        if (!puppet_matrix_multiply(basis, owner->puppet_bone_local[bone], query_world))
            return JS_ThrowRangeError(context, "Puppet world transform is out of range");
        return mwx_scene_quickjs_layer_make_mat4(context, handle->domain, query_world);
    }
    if (magic == PUPPET_BONE_GET_WORLD || magic == PUPPET_BONE_GET_LOCAL)
        return mwx_scene_quickjs_layer_make_mat4(context, handle->domain,
            magic == PUPPET_BONE_GET_WORLD
                ? owner->puppet_bone_world[bone] : local);
    double matrix[16];
    if (impulse) {
        if (!JS_IsObject(argv[1]) ||
            !mwx_scene_quickjs_layer_read_vec3(context, argv[1], matrix, NULL))
            return JS_ThrowTypeError(context, "bone impulse expects finite Vec3");
        if (argc == 3) {
            double angular[3];
            if (!JS_IsObject(argv[2]) ||
                !mwx_scene_quickjs_layer_read_vec3(context, argv[2], angular, NULL))
                return JS_ThrowTypeError(context, "bone angular impulse expects finite Vec3");
            if (angular[0] != 0 || angular[1] != 0 || angular[2] != 0)
                return JS_ThrowTypeError(context, "nonzero bone angular impulse is unsupported");
        }
    } else if (magic == PUPPET_BONE_SET_LOCAL_ORIGIN || magic == PUPPET_BONE_SET_ANGLES) {
        double value[3];
        memcpy(matrix, local, sizeof(matrix));
        if (!JS_IsObject(argv[1]) || !mwx_scene_quickjs_layer_read_vec3(context, argv[1], value, NULL))
            return JS_ThrowTypeError(context, "bone component expects finite Vec3");
        if (magic == PUPPET_BONE_SET_ANGLES) set_angles(matrix, value);
        else memcpy(matrix + 12, value, sizeof(value));
    } else if (!read_mat4(context, argv[1], matrix)) {
        return JS_ThrowTypeError(context, "bone transform expects Mat4");
    }
    if (owner->puppet_bone_mutation_count >= MWX_SCENE_QUICKJS_MAX_PUPPET_BONE_MUTATIONS)
        return JS_ThrowInternalError(context, "Puppet bone mutation buffer exceeded");
    if (owner->puppet_bone_mutation_count == owner->puppet_bone_mutation_capacity) {
        size_t capacity = owner->puppet_bone_mutation_capacity ? 2 * owner->puppet_bone_mutation_capacity : 16;
        void *entries = realloc(owner->puppet_bone_mutations, capacity * sizeof(MWXSceneQuickJSPuppetBoneMutation));
        if (!entries) return JS_ThrowOutOfMemory(context);
        owner->puppet_bone_mutations = entries;
        owner->puppet_bone_mutation_capacity = capacity;
    }
    if (rig) {
        if (!puppet_matrix_finite(matrix)) return JS_ThrowRangeError(context, "Puppet pose is out of range");
        rig->joints[bone].write = owner->puppet_bone_mutation_count;
    } else if (!impulse) {
        double render_local[MWX_SCENE_QUICKJS_MAX_PUPPET_BONES][16];
        double world[MWX_SCENE_QUICKJS_MAX_PUPPET_BONES][16];
        memcpy(render_local, owner->puppet_bone_render_local,
               owner->puppet_bone_count * sizeof(render_local[0]));
        if (magic == PUPPET_BONE_SET_WORLD) {
            int32_t parent = owner->puppet_bone_parent[bone];
            double inverse[16];
            if (!puppet_matrix_inverse(parent < 0 ? owner->puppet_layer_to_world
                                                   : owner->puppet_bone_world[parent], inverse) ||
                !puppet_matrix_multiply(inverse, matrix, matrix))
                return JS_ThrowRangeError(context, "Puppet parent transform is singular or out of range");
        }
        // A matrix write replaces both views for its bone. Impulses leave the
        // published getters unchanged until the existing physics owner commits.
        memcpy(render_local[bone], matrix, sizeof(matrix));
        if (!puppet_world_pose(owner->puppet_bone_count, owner->puppet_bone_parent,
                              owner->puppet_layer_to_world, render_local, world))
            return JS_ThrowRangeError(context, "Puppet pose is out of range");
        memcpy(owner->puppet_bone_local[bone], matrix, sizeof(matrix));
        memcpy(owner->puppet_bone_render_local, render_local,
               owner->puppet_bone_count * sizeof(render_local[0]));
        memcpy(owner->puppet_bone_world, world, owner->puppet_bone_count * sizeof(world[0]));
    }
    size_t mutation_index = owner->puppet_bone_mutation_count++;
    MWXSceneQuickJSPuppetBoneMutation *mutation = &owner->puppet_bone_mutations[mutation_index];
    mutation->layer_id = record->layer_id;
    mutation->bone_index = (int16_t)bone_index;
    mutation->kind = impulse ? MWX_SCENE_QUICKJS_PUPPET_BONE_LINEAR_IMPULSE
                             : MWX_SCENE_QUICKJS_PUPPET_BONE_MATRIX;
    mutation->callback_epoch = owner->domain->callback_epoch;
    mutation->ordinal = mutation_index > 0
        && owner->puppet_bone_mutations[mutation_index - 1].callback_epoch == mutation->callback_epoch
        ? owner->puppet_bone_mutations[mutation_index - 1].ordinal + 1 : 0;
    // Publish the resolved parent-relative transform, never a surface-world
    // coordinate mislabeled as evaluator-local data.
    if (impulse) memcpy(mutation->payload.impulse, matrix, 3 * sizeof(double));
    else memcpy(mutation->payload.matrix, matrix, sizeof(matrix));
    return JS_UNDEFINED;
}

bool mwx_scene_quickjs_layer_define_puppet_bone_functions(
    JSContext *context, JSValue layer, MWXSceneQuickJSOwner *owner,
    uint32_t index, bool owner_target, bool persistent
) {
    MWXSceneQuickJSRig *rig = owner_target ? NULL :
        mwx_scene_quickjs_rig(owner->domain, owner->domain->layers[index].layer_id, 0, NULL);
    if (!owner_target && !rig) return true;
    const struct { const char *name; enum PuppetBoneFunction function; int argc; } functions[] = {
        {"getLocalBoneAngles", PUPPET_BONE_GET_ANGLES, 1},
        {"setLocalBoneAngles", PUPPET_BONE_SET_ANGLES, 2},
        {"getAttachmentIndex", PUPPET_ATTACHMENT_INDEX, 1},
        {"getAttachmentMatrix", PUPPET_ATTACHMENT_MATRIX, 1},
        {"getBoneCount", PUPPET_BONE_COUNT, 0},
        {"getBoneIndex", PUPPET_BONE_INDEX, 1},
        {"getBoneParentIndex", PUPPET_BONE_PARENT_INDEX, 1},
        {"getBoneTransform", PUPPET_BONE_GET_WORLD, 1},
        {"getLocalBoneTransform", PUPPET_BONE_GET_LOCAL, 1},
        {"setBoneTransform", PUPPET_BONE_SET_WORLD, 2},
        {"setLocalBoneTransform", PUPPET_BONE_SET_LOCAL, 2},
        {"getLocalBoneOrigin", PUPPET_BONE_GET_LOCAL_ORIGIN, 1},
        {"setLocalBoneOrigin", PUPPET_BONE_SET_LOCAL_ORIGIN, 2},
        {"applyBonePhysicsImpulse", PUPPET_BONE_APPLY_IMPULSE, 2},
    };
    for (size_t i = 0; i < sizeof(functions) / sizeof(functions[0]); ++i) {
        int op = functions[i].function;
        if (rig && (op == PUPPET_BONE_GET_WORLD || op == PUPPET_BONE_SET_WORLD ||
                    op == PUPPET_BONE_PARENT_INDEX || op == PUPPET_BONE_APPLY_IMPULSE)) continue;
        if (!rig && (op == PUPPET_ATTACHMENT_INDEX || op == PUPPET_ATTACHMENT_MATRIX)) continue;
        MWXSceneQuickJSLayerAccessHandle *handle = calloc(1, sizeof(*handle));
        if (handle == NULL) { JS_ThrowOutOfMemory(context); return false; }
        *handle = (MWXSceneQuickJSLayerAccessHandle){
            .rig = rig, .domain = owner->domain, .owner_identity = owner->identity,
            .layer_index = index, .callback_epoch = owner->domain->callback_epoch,
            .expected_layer_id = owner_target ? 0 : owner->domain->layers[index].layer_id,
            .owner_target = owner_target, .persistent = persistent,
        };
        JSValue function = mwx_scene_quickjs_layer_access_closure(
            context, puppet_bone_call, functions[i].name, functions[i].argc, functions[i].function, handle
        );
        if (JS_IsException(function) || JS_DefinePropertyValueStr(
                context, layer, functions[i].name, function,
                JS_PROP_ENUMERABLE
            ) < 0) return false;
    }
    return true;
}

size_t mwx_scene_quickjs_owner_puppet_bone_mutation_count(
    MWXSceneQuickJSOwner *owner
) {
    return owner == NULL || owner->disabled ? 0 : owner->puppet_bone_mutation_count;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_puppet_bone_mutation_at(
    MWXSceneQuickJSOwner *owner, size_t requested,
    MWXSceneQuickJSPuppetBoneMutation *mutation,
    char *diagnostic, size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || owner->disabled || mutation == NULL ||
        requested >= owner->puppet_bone_mutation_count) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "invalid Puppet bone mutation index"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    *mutation = owner->puppet_bone_mutations[requested];
    return MWX_SCENE_QUICKJS_OK;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_puppet_bones(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, uint32_t bone_count,
    const double *local_matrices, const double *render_local_matrices,
    int32_t query_world_anchor, const int32_t *parents,
    const double *layer_to_world,
    const uint8_t *impulse_unavailable,
    char *diagnostic, size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || owner->domain == NULL || owner->domain->callback_active ||
        !owner->target_layer_configured || bone_count == 0 ||
        bone_count > MWX_SCENE_QUICKJS_MAX_PUPPET_BONES ||
        query_world_anchor < -1 || query_world_anchor >= (int32_t)bone_count ||
        local_matrices == NULL || render_local_matrices == NULL ||
        parents == NULL || layer_to_world == NULL ||
        layer_id != owner->domain->layers[owner->target_layer_index].layer_id) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "invalid Puppet bone catalog"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    // Derive and validate the complete pose before publishing any field. A
    // malformed refresh must leave the previous matrices and hierarchy intact.
    double world[MWX_SCENE_QUICKJS_MAX_PUPPET_BONES][16];
    bool local_finite = true;
    for (uint32_t bone = 0; bone < bone_count; ++bone) {
        if (!puppet_matrix_finite(local_matrices + bone * 16)) {
            local_finite = false;
            break;
        }
    }
    if (!local_finite || !puppet_matrix_finite(layer_to_world) ||
        !puppet_world_pose(bone_count, parents, layer_to_world,
                          (const double (*)[16])render_local_matrices, world)) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "invalid Puppet pose or hierarchy"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    if (bone_count > owner->puppet_bone_render_capacity) {
        double (*candidate)[16] = malloc(bone_count * 2 * sizeof(*candidate));
        if (candidate == NULL) {
            mwx_scene_quickjs_write_diagnostic(
                diagnostic, diagnostic_capacity, "Puppet render pose allocation failed"
            );
            return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
        }
        double (*baseline)[16] = candidate + bone_count;
        memset(baseline, 0, bone_count * sizeof(*baseline));
        if (owner->puppet_bone_render_capacity > 0) {
            memcpy(baseline, owner->puppet_bone_render_local_baseline,
                   owner->puppet_bone_render_capacity * sizeof(*baseline));
        }
        memcpy(candidate, render_local_matrices, bone_count * sizeof(*candidate));
        free(owner->puppet_bone_render_local);
        owner->puppet_bone_render_local = candidate;
        owner->puppet_bone_render_local_baseline = baseline;
        owner->puppet_bone_render_capacity = bone_count;
    } else {
        memcpy(owner->puppet_bone_render_local, render_local_matrices,
               bone_count * sizeof(world[0]));
    }
    memcpy(owner->puppet_bone_local, local_matrices, bone_count * sizeof(world[0]));
    memcpy(owner->puppet_bone_world, world, bone_count * sizeof(world[0]));
    memcpy(owner->puppet_bone_parent, parents, bone_count * sizeof(int32_t));
    memcpy(owner->puppet_layer_to_world, layer_to_world, sizeof(double) * 16);
    // Immutable launch capability; ordinary pose refreshes pass NULL.
    if (impulse_unavailable != NULL)
        memcpy(owner->puppet_bone_impulse_unavailable, impulse_unavailable, bone_count);
    owner->puppet_bone_layer_id = layer_id;
    owner->puppet_bone_count = bone_count;
    owner->puppet_bone_query_world_anchor = query_world_anchor;
    return MWX_SCENE_QUICKJS_OK;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_set_puppet_bone_name(
    MWXSceneQuickJSOwner *owner, uint32_t bone_index, const char *name,
    size_t name_length, char *diagnostic, size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || name == NULL || bone_index >= owner->puppet_bone_count ||
        name_length == 0 || name_length > MWX_SCENE_QUICKJS_MAX_LAYER_NAME ||
        memchr(name, '\0', name_length) != NULL) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "invalid Puppet bone name"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    char *copy = malloc(name_length + 1);
    if (copy == NULL) return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    memcpy(copy, name, name_length); copy[name_length] = '\0';
    free(owner->puppet_bone_names[bone_index]);
    owner->puppet_bone_names[bone_index] = copy;
    return MWX_SCENE_QUICKJS_OK;
}
