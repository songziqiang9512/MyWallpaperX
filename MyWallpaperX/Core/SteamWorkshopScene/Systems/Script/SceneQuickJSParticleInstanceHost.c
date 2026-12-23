#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdlib.h>

// QuickJS stores closure magic in 16 bits, so carry a table index rather than the field mask.
static const struct { const char *name; uint32_t field; } instance_scalars[] = {
    { "alpha", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA },
    { "rate", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE },
    { "count", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT },
    { "size", MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE },
};

// The instance object borrows the ordinary layer identity. Its scalar writes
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

static double particle_scalar_projection(
    MWXSceneQuickJSOwner *owner, uint32_t index,
    const MWXSceneQuickJSLayerRecord *record, uint32_t field
) {
    MWXSceneQuickJSAuthoredLayerMutationRecord *mutation =
        mwx_scene_quickjs_authored_mutation_for_layer(owner, index);
    if (mutation == NULL || (mutation->fields & field) == 0)
        mutation = mwx_scene_quickjs_authored_mutation_baseline_for_layer(owner, index);
    const bool staged = mutation != NULL && (mutation->fields & field) != 0;
    switch (field) {
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA:
        return staged ? mutation->particle_alpha : record->particle_alpha;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE:
        return staged ? mutation->particle_rate : record->particle_rate;
    case MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE:
        return staged ? mutation->particle_size : record->particle_size;
    default:
        return staged ? mutation->particle_count : record->particle_count;
    }
}

static JSValue instance_scalar_get(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value; (void)argc; (void)argv;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    MWXSceneQuickJSLayerRecord *record = instance_record_for_handle(handle);
    if (record == NULL)
        return JS_ThrowTypeError(context, "particle instance handle is stale or unavailable");
    return JS_NewFloat64(context, particle_scalar_projection(handle->domain->active_owner,
        (uint32_t)(record - handle->domain->layers), record, instance_scalars[magic].field));
}

static JSValue instance_scalar_set(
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
    double value;
    if (!JS_IsNumber(argv[0]) || JS_ToFloat64(context, &value, argv[0]) < 0 || !isfinite(value))
        return JS_ThrowTypeError(context, "particle instance scalar requires a finite Number");
    MWXSceneQuickJSAuthoredLayerMutationRecord *mutation = mwx_scene_quickjs_stage_authored_mutation(
        owner, (uint32_t)(record - handle->domain->layers));
    if (mutation == NULL)
        return JS_ThrowInternalError(context, "layer mutation buffer exceeded");
    const uint32_t field = instance_scalars[magic].field;
    if (field == MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA)
        mutation->particle_alpha = value;
    else if (field == MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE)
        mutation->particle_rate = value;
    else if (field == MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE)
        mutation->particle_size = value;
    else
        mutation->particle_count = value;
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
    for (size_t index = 0; index < sizeof(instance_scalars) / sizeof(instance_scalars[0]); ++index) {
        MWXSceneQuickJSLayerAccessHandle *getter_handle = copy_instance_handle(handle);
        MWXSceneQuickJSLayerAccessHandle *setter_handle = copy_instance_handle(handle);
        if (getter_handle == NULL || setter_handle == NULL) {
            free(getter_handle); free(setter_handle); JS_FreeValue(context, instance);
            return JS_ThrowOutOfMemory(context);
        }
        JSValue getter = mwx_scene_quickjs_layer_access_closure(context, instance_scalar_get,
            instance_scalars[index].name, 0, (int)index, getter_handle);
        if (JS_IsException(getter)) {
            free(setter_handle); JS_FreeValue(context, instance); return JS_EXCEPTION;
        }
        JSValue setter = mwx_scene_quickjs_layer_access_closure(context, instance_scalar_set,
            instance_scalars[index].name, 1, (int)index, setter_handle);
        if (JS_IsException(setter)) {
            JS_FreeValue(context, getter);
            JS_FreeValue(context, instance); return JS_EXCEPTION;
        }
        JSAtom atom = JS_NewAtom(context, instance_scalars[index].name);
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
        *alpha = particle_scalar_projection(owner, index, record,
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
