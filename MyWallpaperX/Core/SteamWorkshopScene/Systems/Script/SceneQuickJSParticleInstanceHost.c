#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdlib.h>

// QuickJS stores closure magic in 16 bits, so carry a table index rather than the field mask.
static const struct { const char *name; uint32_t field; } instance_fields[] = {
    { "alpha", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA },
    { "rate", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE },
    { "count", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT },
    { "size", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE },
    { "speed", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SPEED },
    { "lifetime", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_LIFETIME },
    { "brightness", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_BRIGHTNESS },
    { "colorn", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN },
    { "controlpoint0", 1u << 24 },
    { "controlpoint1", 1u << 25 },
    { "controlpoint2", 1u << 26 },
    { "controlpoint3", 1u << 27 },
    { "controlpoint4", 1u << 28 },
    { "controlpoint5", 1u << 29 },
    { "controlpoint6", 1u << 30 },
    { "controlpoint7", 1u << 31 },
};

// The instance object borrows the ordinary layer identity. Its writes
// stay in the same owner journal as transform, visibility and text writes.
static MWXSceneQuickJSLayerAccessHandle *copy_instance_handle(
    const MWXSceneQuickJSLayerAccessHandle *source
) {
    MWXSceneQuickJSLayerAccessHandle *copy = malloc(sizeof(*copy));
    if (copy != NULL) *copy = *source;
    return copy;
}

static MWXSceneQuickJSLayerRecord *instance_record_for_handle(MWXSceneQuickJSLayerAccessHandle *handle) {
    MWXSceneQuickJSLayerRecord *record = mwx_scene_quickjs_layer_record_for_handle(handle, MWX_SCENE_QUICKJS_LAYER_OWNER_BOUND);
    if (record == NULL || record->dynamic || !record->particle_instance_available) return NULL;
    MWXSceneQuickJSAuthoredLayerMutationRecord *mutation = mwx_scene_quickjs_authored_mutation_for_layer(
        handle->domain->active_owner, (uint32_t)(record - handle->domain->layers));
    return mutation != NULL && mutation->destroyed ? NULL : record;
}

bool mwx_scene_quickjs_particle_values_finite(MWXSceneQuickJSParticleValues values) {
    for (int point = 0; point < 8; ++point)
        for (int axis = 0; axis < 3; ++axis)
            if (!isfinite(values.points[point][axis])) return false;
    return isfinite(values.alpha) && isfinite(values.rate) && isfinite(values.count) &&
        isfinite(values.size) && isfinite(values.speed) && isfinite(values.lifetime) &&
        isfinite(values.brightness) && isfinite(values.colorn[0]) && isfinite(values.colorn[1]) &&
        isfinite(values.colorn[2]);
}

static double *instance_value(MWXSceneQuickJSParticleValues *values, uint32_t field) {
    switch (field) {
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA: return &values->alpha;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE: return &values->rate;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT: return &values->count;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE: return &values->size;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SPEED: return &values->speed;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_LIFETIME: return &values->lifetime;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_BRIGHTNESS: return &values->brightness;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN: return values->colorn;
    default: return values->points[__builtin_ctz(field) - 24];
    }
}

static double *particle_projection(
    MWXSceneQuickJSOwner *owner, uint32_t index, MWXSceneQuickJSLayerRecord *record, uint32_t field
) {
    MWXSceneQuickJSAuthoredLayerMutationRecord *mutation =
        mwx_scene_quickjs_authored_mutation_for_layer(owner, index);
    if (mutation == NULL || (mutation->fields & field) == 0)
        mutation = mwx_scene_quickjs_authored_mutation_baseline_for_layer(owner, index);
    const bool staged = mutation != NULL && (mutation->fields & field) != 0;
    return instance_value(staged ? &mutation->particle : &record->particle, field);
}

static bool is_vector(uint32_t field) {
    return (field & (MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_POINTS)) != 0;
}

static JSValue instance_field_get(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value; (void)argc; (void)argv;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    MWXSceneQuickJSLayerRecord *record = instance_record_for_handle(handle);
    if (record == NULL)
        return JS_ThrowTypeError(context, "particle instance handle is stale or unavailable");
    uint32_t field = instance_fields[magic].field;
    double *value = particle_projection(handle->domain->active_owner,
        (uint32_t)(record - handle->domain->layers), record, field);
    return is_vector(field)
        ? mwx_scene_quickjs_layer_make_vec3(context, handle->domain, value)
        : JS_NewFloat64(context, *value);
}

static JSValue instance_field_set(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    MWXSceneQuickJSLayerRecord *record = instance_record_for_handle(handle);
    if (record == NULL || argc != 1)
        return JS_ThrowTypeError(context, "particle instance mutation target is stale or unavailable");
    MWXSceneQuickJSOwner *owner = handle->domain->active_owner;
    if (owner->value_only)
        return JS_ThrowTypeError(context, "Boolean value owner cannot write particle instance fields");
    const uint32_t field = instance_fields[magic].field;
    double value[3];
    bool nonfinite = false;
    if (is_vector(field)) {
        if (!mwx_scene_quickjs_layer_read_vec3(context, argv[0], value, &nonfinite) || nonfinite)
            return JS_ThrowTypeError(context, "particle instance vector requires a finite Vec3");
    } else if (!JS_IsNumber(argv[0]) || JS_ToFloat64(context, value, argv[0]) < 0 || !isfinite(value[0]))
        return JS_ThrowTypeError(context, "particle instance scalar requires a finite Number");
    MWXSceneQuickJSAuthoredLayerMutationRecord *mutation = mwx_scene_quickjs_stage_authored_mutation(
        owner, (uint32_t)(record - handle->domain->layers));
    if (mutation == NULL)
        return JS_ThrowInternalError(context, "layer mutation buffer exceeded");
    memcpy(instance_value(&mutation->particle, field), value,
        is_vector(field) ? sizeof(value) : sizeof(double));
    mutation->fields |= field;
    return JS_UNDEFINED;
}

static JSValue instance_get(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value; (void)argc; (void)argv; (void)magic;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    MWXSceneQuickJSLayerRecord *record = instance_record_for_handle(handle);
    if (record == NULL)
        return JS_ThrowTypeError(context, "particle instance is unavailable for this layer");
    JSValue instance = JS_NewObject(context);
    if (JS_IsException(instance)) return instance;
    for (size_t index = 0; index < sizeof(instance_fields) / sizeof(instance_fields[0]); ++index) {
        MWXSceneQuickJSLayerAccessHandle *getter_handle = copy_instance_handle(handle);
        MWXSceneQuickJSLayerAccessHandle *setter_handle = copy_instance_handle(handle);
        if (getter_handle == NULL || setter_handle == NULL) {
            free(getter_handle); free(setter_handle); JS_FreeValue(context, instance);
            return JS_ThrowOutOfMemory(context);
        }
        JSValue getter = mwx_scene_quickjs_layer_access_closure(context, instance_field_get,
            instance_fields[index].name, 0, (int)index, getter_handle);
        if (JS_IsException(getter)) {
            free(setter_handle); JS_FreeValue(context, instance); return JS_EXCEPTION;
        }
        JSValue setter = mwx_scene_quickjs_layer_access_closure(context, instance_field_set,
            instance_fields[index].name, 1, (int)index, setter_handle);
        if (JS_IsException(setter)) {
            JS_FreeValue(context, getter);
            JS_FreeValue(context, instance); return JS_EXCEPTION;
        }
        JSAtom atom = JS_NewAtom(context, instance_fields[index].name);
        if (atom == JS_ATOM_NULL) {
            JS_FreeValue(context, getter); JS_FreeValue(context, setter);
            JS_FreeValue(context, instance); return JS_EXCEPTION;
        }
        int result = JS_DefinePropertyGetSet(context, instance, atom, getter, setter, JS_PROP_ENUMERABLE);
        JS_FreeAtom(context, atom);
        if (result < 0) { JS_FreeValue(context, instance); return JS_EXCEPTION; }
    }
    // SceneScript modules are strict. Sealing prevents unsupported fields from
    // becoming inert JS properties that appear to accept native writes.
    if (JS_PreventExtensions(context, instance) < 0) {
        JS_FreeValue(context, instance); return JS_EXCEPTION;
    }
    return instance;
}

bool mwx_scene_quickjs_define_particle_instance(
    MWXSceneQuickJSOwner *owner, JSValue layer, uint32_t index,
    bool owner_target, bool persistent
) {
    MWXSceneQuickJSLayerAccessHandle identity = {
        .domain = owner->domain, .owner_identity = owner->identity,
        .layer_index = index, .callback_epoch = owner->domain->callback_epoch,
        .expected_layer_id = owner_target ? 0 : owner->domain->layers[index].layer_id,
        .owner_target = owner_target, .persistent = persistent,
    };
    MWXSceneQuickJSLayerAccessHandle *handle = copy_instance_handle(&identity);
    if (handle == NULL) { JS_ThrowOutOfMemory(owner->domain->context); return false; }
    JSValue getter = mwx_scene_quickjs_layer_access_closure(
        owner->domain->context, instance_get, "instance", 0, 0, handle);
    if (JS_IsException(getter)) return false;
    JSAtom atom = JS_NewAtom(owner->domain->context, "instance");
    if (atom == JS_ATOM_NULL) { JS_FreeValue(owner->domain->context, getter); return false; }
    int result = JS_DefinePropertyGetSet(owner->domain->context, layer, atom,
        getter, JS_UNDEFINED, JS_PROP_ENUMERABLE);
    JS_FreeAtom(owner->domain->context, atom);
    return result >= 0;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_instance_alpha(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, double *alpha
) {
    if (owner == NULL || owner->domain == NULL || owner->disabled || alpha == NULL ||
        owner->domain->active_owner != owner || !owner->domain->callback_active)
        return MWX_SCENE_QUICKJS_STALE_OWNER;
    if (owner->layer_mutation_overflow) return MWX_SCENE_QUICKJS_MUTATION_OVERFLOW;
    for (uint32_t index = 0; index < owner->domain->authored_layer_count; ++index) {
        MWXSceneQuickJSLayerRecord *record = &owner->domain->layers[index];
        if (!record->configured || record->destroyed || record->layer_id != layer_id) continue;
        MWXSceneQuickJSAuthoredLayerMutationRecord *mutation = mwx_scene_quickjs_authored_mutation_for_layer(owner, index);
        if (mutation != NULL && mutation->destroyed) return MWX_SCENE_QUICKJS_STALE_OWNER;
        if (!record->particle_instance_available) return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
        *alpha = *particle_projection(owner, index, record,
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA);
        return MWX_SCENE_QUICKJS_OK;
    }
    return MWX_SCENE_QUICKJS_STALE_OWNER;
}

size_t mwx_scene_quickjs_owner_particle_playback_command_count(const MWXSceneQuickJSOwner *owner) {
    // A failed first native emit can be caught with an empty journal. Expose
    // its unsafe status before Swift's zero-count fast path can accept it.
    if (owner != NULL && owner->particle_playback_command_overflow)
        return MWX_SCENE_QUICKJS_MAX_PARTICLE_PLAYBACK_COMMANDS + 1;
    return owner == NULL ? 0 : owner->particle_playback_command_count;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_playback_command_at(
    const MWXSceneQuickJSOwner *owner, size_t requested,
    MWXSceneQuickJSParticlePlaybackCommand *command, char *diagnostic, size_t diagnostic_capacity) {
    // A script may catch the JS exception; native admission must still reject
    // the complete callback journal when its fixed capacity was exceeded.
    if (owner != NULL && owner->particle_playback_command_overflow) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "particle playback command budget exceeded");
        return MWX_SCENE_QUICKJS_MUTATION_OVERFLOW;
    }
    if (owner == NULL || command == NULL || requested >= owner->particle_playback_command_count ||
        requested >= MWX_SCENE_QUICKJS_MAX_PARTICLE_PLAYBACK_COMMANDS) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "invalid particle playback command index");
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    *command = owner->particle_playback_commands[requested];
    return MWX_SCENE_QUICKJS_OK;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_transform(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, uint32_t slot_hint,
    MWXSceneQuickJSParticleTransform *output
) {
    if (owner == NULL || owner->domain->active_owner != owner ||
        !owner->domain->callback_active || output == NULL)
        return MWX_SCENE_QUICKJS_STALE_OWNER;
    const MWXSceneQuickJSDomain *domain = owner->domain;
    uint32_t first = 0;
    if (domain->configured_layer_runtime_count == domain->authored_layer_count &&
        slot_hint < domain->authored_layer_count && slot_hint < domain->layer_count) {
        const MWXSceneQuickJSLayerRecord *hinted = &domain->layers[slot_hint];
        if (hinted->configured && !hinted->destroyed && hinted->layer_id == layer_id) first = slot_hint;
    }
    for (uint32_t index = first; index < domain->layer_count; ++index) {
        MWXSceneQuickJSLayerRecord *record = &owner->domain->layers[index];
        if (!record->configured || record->destroyed || record->layer_id != layer_id) continue;
        MWXSceneQuickJSAuthoredLayerMutationRecord *mutation = mwx_scene_quickjs_authored_mutation_for_layer(owner, index);
        MWXSceneQuickJSAuthoredLayerMutationRecord *baseline = mwx_scene_quickjs_authored_mutation_baseline_for_layer(owner, index);
        memcpy(output->origin, mwx_scene_quickjs_layer_authored_transform_value(mutation, baseline,
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ORIGIN, mutation ? mutation->origin : record->current_origin, record->current_origin), 3 * sizeof(double));
        memcpy(output->scale, mwx_scene_quickjs_layer_authored_transform_value(mutation, baseline,
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_SCALE, mutation ? mutation->scale : record->scale, record->scale), 3 * sizeof(double));
        memcpy(output->angles, mwx_scene_quickjs_layer_authored_transform_value(mutation, baseline,
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ANGLES, mutation ? mutation->angles : record->angles, record->angles), 3 * sizeof(double));
        return MWX_SCENE_QUICKJS_OK;
    }
    return MWX_SCENE_QUICKJS_STALE_OWNER;
}
