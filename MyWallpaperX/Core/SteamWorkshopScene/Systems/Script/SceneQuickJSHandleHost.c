#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct MWXSceneQuickJSLayerHandle {
    MWXSceneQuickJSDomain *domain;
    uint32_t layer_index;
    uint64_t callback_epoch;
} MWXSceneQuickJSLayerHandle;

enum ActiveOwnerHandleKind {
    ACTIVE_OWNER_HANDLE_LAYER,
    ACTIVE_OWNER_HANDLE_SCENE,
    ACTIVE_OWNER_HANDLE_OBJECT,
};

static JSValue active_owner_handle_getter(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv,
    int magic
) {
    (void)this_value;
    (void)argc;
    (void)argv;
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    if (domain == NULL) return JS_UNDEFINED;
    switch ((enum ActiveOwnerHandleKind)magic) {
    case ACTIVE_OWNER_HANDLE_LAYER:
        return JS_DupValue(context, domain->active_layer);
    case ACTIVE_OWNER_HANDLE_SCENE:
        return JS_DupValue(context, domain->active_scene);
    case ACTIVE_OWNER_HANDLE_OBJECT:
        if (domain->callback_active && domain->active_owner != NULL &&
            domain->active_owner->puppet_animation_configured)
            return mwx_scene_quickjs_puppet_animation_handle(domain->active_owner);
        return JS_DupValue(context, domain->active_object);
    }
    return JS_UNDEFINED;
}

bool mwx_scene_quickjs_install_owner_handle_globals(
    MWXSceneQuickJSDomain *domain
) {
    if (domain == NULL || domain->context == NULL) return false;
    JSContext *context = domain->context;
    JSValue global = JS_GetGlobalObject(context);
    if (JS_IsException(global)) return false;
    const struct {
        const char *name;
        enum ActiveOwnerHandleKind kind;
    } handles[] = {
        {"thisLayer", ACTIVE_OWNER_HANDLE_LAYER},
        {"thisScene", ACTIVE_OWNER_HANDLE_SCENE},
        {"thisObject", ACTIVE_OWNER_HANDLE_OBJECT},
    };
    for (size_t index = 0; index < sizeof(handles) / sizeof(handles[0]); ++index) {
        JSValue getter = JS_NewCFunctionMagic(
            context,
            active_owner_handle_getter,
            handles[index].name,
            0,
            JS_CFUNC_generic_magic,
            handles[index].kind
        );
        if (JS_IsException(getter)) {
            JS_FreeValue(context, global);
            return false;
        }
        JSAtom atom = JS_NewAtom(context, handles[index].name);
        if (atom == JS_ATOM_NULL) {
            JS_FreeValue(context, getter);
            JS_FreeValue(context, global);
            return false;
        }
        int result = JS_DefinePropertyGetSet(
            context,
            global,
            atom,
            getter,
            JS_UNDEFINED,
            JS_PROP_ENUMERABLE
        );
        JS_FreeAtom(context, atom);
        if (result < 0) {
            JS_FreeValue(context, global);
            return false;
        }
    }
    JS_FreeValue(context, global);
    return true;
}

static bool callback_owns_epoch(
    const MWXSceneQuickJSDomain *domain,
    uint64_t callback_epoch
) {
    return domain != NULL && domain->callback_active &&
        domain->callback_epoch == callback_epoch;
}

static JSValue execute_material_function(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv,
    int magic,
    void *opaque
) {
    (void)this_value;
    (void)magic;
    MWXSceneQuickJSLayerAccessHandle *handle = opaque;
    if (handle == NULL || argc != 1 ||
        !JS_IsString(argv[0])) {
        return JS_ThrowTypeError(context, "executeMaterialFunction expects one string");
    }
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, handle, false);
    if (owner == NULL ||
        !callback_owns_epoch(owner->domain, handle->callback_epoch)) {
        return JS_ThrowTypeError(context, "effect handle is stale");
    }
    if (owner->material_function_count >=
        MWX_SCENE_QUICKJS_MAX_MATERIAL_FUNCTION_MUTATIONS) {
        owner->material_function_overflow = true;
        return JS_ThrowInternalError(context, "material function mutation buffer exceeded");
    }
    size_t length = 0;
    const char *name = JS_ToCStringLen(context, &length, argv[0]);
    if (name == NULL || length == 0 ||
        length >= MWX_SCENE_QUICKJS_MAX_MATERIAL_FUNCTION_NAME) {
        if (name != NULL) JS_FreeCString(context, name);
        return JS_ThrowTypeError(context, "material function name is invalid");
    }
    MWXSceneQuickJSMaterialFunctionMutationRecord *record =
        &owner->material_functions[owner->material_function_count];
    record->effect_index = handle->layer_index;
    memcpy(record->function_name, name, length);
    record->function_name[length] = '\0';
    owner->material_function_count += 1;
    JS_FreeCString(context, name);
    return JS_UNDEFINED;
}

static void free_effect_handle(void *opaque) {
    free(opaque);
}

static bool define_effect_accessors(MWXSceneQuickJSOwner *, JSValue, uint32_t, uint32_t);

static JSValue get_effect(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv,
    int magic,
    void *opaque
) {
    (void)this_value;
    (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (owner == NULL || owner->effect_names == NULL) {
        return JS_ThrowTypeError(context, "getEffect host is unavailable");
    }
    // An empty prepared catalog returns null before interpreting the selector.
    if (owner->effect_count == 0) return JS_NULL;
    if (argc != 1) return JS_ThrowTypeError(context, "getEffect host is unavailable");
    int64_t index = -1;
    if (JS_IsString(argv[0])) {
        size_t length = 0;
        const char *name = JS_ToCStringLen(context, &length, argv[0]);
        if (name == NULL) return JS_EXCEPTION;
        for (uint32_t candidate = 0; candidate < owner->effect_count; ++candidate) {
            const char *candidate_name = owner->effect_names[candidate];
            if (candidate_name != NULL && strlen(candidate_name) == length &&
                memcmp(candidate_name, name, length) == 0) {
                index = candidate;
                break;
            }
        }
        JS_FreeCString(context, name);
    } else if (JS_IsNumber(argv[0])) {
        double numeric_index = -1;
        if (JS_ToFloat64(context, &numeric_index, argv[0]) < 0 ||
            !isfinite(numeric_index) || floor(numeric_index) != numeric_index ||
            numeric_index < 0 || numeric_index > UINT32_MAX) {
            return JS_ThrowRangeError(context, "getEffect index is invalid");
        }
        index = (int64_t)numeric_index;
    } else {
        return JS_ThrowTypeError(context, "getEffect expects one name or index");
    }
    if (index < 0 || index >= owner->effect_count) {
        return JS_ThrowRangeError(context, "getEffect target does not exist");
    }
    JSValue effect = JS_NewObject(context);
    if (JS_IsException(effect)) return effect;
    MWXSceneQuickJSLayerAccessHandle *handle = calloc(1, sizeof(*handle));
    if (handle == NULL) {
        JS_FreeValue(context, effect);
        return JS_ThrowInternalError(context, "material effect handle allocation failed");
    }
    *handle = (MWXSceneQuickJSLayerAccessHandle){
        .domain = owner->domain, .owner_identity = owner->identity,
        .layer_index = (uint32_t)index, .callback_epoch = owner->domain->callback_epoch,
    };
    JSValue callback = mwx_scene_quickjs_layer_access_closure(
        context, execute_material_function, "executeMaterialFunction", 1, 0, handle
    );
    if (JS_IsException(callback) ||
        JS_DefinePropertyValueStr(
            context, effect, "executeMaterialFunction", callback, JS_PROP_ENUMERABLE
        ) < 0) {
        JS_FreeValue(context, effect);
        return JS_EXCEPTION;
    }
    if (owner->target_layer_configured &&
        !define_effect_accessors(owner, effect, owner->target_layer_index, (uint32_t)index)) {
        JS_FreeValue(context, effect); return JS_EXCEPTION;
    }
    const char *effect_name = owner->effect_names[index];
    if (effect_name != NULL &&
        JS_DefinePropertyValueStr(
            context, effect, "name", JS_NewString(context, effect_name),
            JS_PROP_ENUMERABLE
        ) < 0) {
        JS_FreeValue(context, effect);
        return JS_EXCEPTION;
    }
    return effect;
}

static JSValue get_effect_count(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv,
    int magic,
    void *opaque
) {
    (void)this_value;
    (void)argc;
    (void)argv;
    (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (owner == NULL || owner->effect_names == NULL) {
        return JS_ThrowTypeError(context, "getEffectCount host is unavailable");
    }
    return JS_NewUint32(context, owner->effect_count);
}

static bool install_effect_handle(MWXSceneQuickJSOwner *owner) {
    JSContext *context = owner->domain->context;
    JSValue layer = mwx_scene_quickjs_create_owner_layer_handle(owner);
    if (JS_IsException(layer)) return false;
    JSValue getter = mwx_scene_quickjs_owner_bound_closure(owner, get_effect, "getEffect", 1, 0);
    JSValue count = mwx_scene_quickjs_owner_bound_closure(
        owner, get_effect_count, "getEffectCount", 0, 0
    );
    if (JS_IsException(getter) || JS_IsException(count)) {
        JS_FreeValue(context, getter);
        JS_FreeValue(context, count);
        JS_FreeValue(context, layer);
        return false;
    }
    if (JS_DefinePropertyValueStr(
            context, layer, "getEffect", getter, JS_PROP_ENUMERABLE
        ) < 0) {
        // DefineProperty consumes getter even on failure. count has not been
        // transferred yet and must be released before this partial owner exits.
        JS_FreeValue(context, count);
        JS_FreeValue(context, layer);
        return false;
    }
    if (JS_DefinePropertyValueStr(
            context, layer, "getEffectCount", count, JS_PROP_ENUMERABLE
        ) < 0) {
        JS_FreeValue(context, layer);
        return false;
    }
    owner->material_function_layer = layer;
    return true;
}

bool mwx_scene_quickjs_install_owner_handles(
    MWXSceneQuickJSOwner *owner,
    const char **failed_phase
) {
    if (owner == NULL) return false;
    if (failed_phase != NULL) *failed_phase = "effect";
    if (!install_effect_handle(owner)) goto failed;
    if (failed_phase != NULL) *failed_phase = "layer";
    if (!mwx_scene_quickjs_install_layer_handles(owner)) goto failed;
    if (failed_phase != NULL) *failed_phase = "object";
    if (!mwx_scene_quickjs_install_object_handle(owner)) goto failed;
    if (failed_phase != NULL) *failed_phase = NULL;
    return true;
failed:
    // Native atom allocation can fail without leaving a pending JS exception.
    if (!JS_HasException(owner->domain->context))
        JS_ThrowOutOfMemory(owner->domain->context);
    return false;
}

void mwx_scene_quickjs_destroy_owner_handles(MWXSceneQuickJSOwner *owner) {
    if (owner == NULL) return;
    mwx_scene_quickjs_clear_video_ended_callbacks(owner);
    if (owner->domain != NULL && owner->domain->context != NULL) {
        JS_FreeValue(owner->domain->context, owner->material_function_layer);
        JS_FreeValue(owner->domain->context, owner->scene_handle);
        JS_FreeValue(owner->domain->context, owner->object_handle);
    }
    if (owner->effect_names != NULL) {
        for (uint32_t index = 0; index < owner->effect_count; ++index) {
            free(owner->effect_names[index]);
        }
        free(owner->effect_names);
    }
}

bool mwx_scene_quickjs_owner_has_staged_effect_visibility(
    const MWXSceneQuickJSOwner *owner
) {
    return owner != NULL && !owner->disabled && owner->effect_visibility_staged;
}

static JSValue effect_visibility_getter(JSContext *context, JSValueConst this_value,
    int argc, JSValueConst *argv, int magic, void *opaque) {
    (void)this_value; (void)argc; (void)argv; (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (owner == NULL) {
        return JS_ThrowTypeError(context, "effect visibility host is unavailable");
    }
    return JS_NewBool(
        context,
        owner->effect_visibility_staged
            ? owner->effect_visibility_staged_visible
            : (owner->effect_visibility_pending
                ? owner->effect_visibility_pending_visible
                : owner->effect_visibility_committed_visible)
    );
}

static JSValue effect_visibility_setter(JSContext *context, JSValueConst this_value,
    int argc, JSValueConst *argv, int magic, void *opaque) {
    (void)this_value; (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (owner == NULL ||
        argc != 1 || !JS_IsBool(argv[0])) {
        return JS_ThrowTypeError(
            context, "effect visibility expects a boolean"
        );
    }
    owner->effect_visibility_staged = true;
    owner->effect_visibility_staged_visible = JS_ToBool(context, argv[0]) > 0;
    return JS_UNDEFINED;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_effect_visibility_target(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, int64_t effect_index,
    bool seed_visible, char *diagnostic, size_t diagnostic_capacity) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || owner->domain == NULL ||
        owner->domain->callback_active || layer_id < -9007199254740991LL ||
        layer_id > 9007199254740991LL || effect_index < 0 ||
        effect_index > INT32_MAX || !JS_IsObject(owner->object_handle)) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity,
            "invalid effect visibility target"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    JSContext *context = owner->domain->context;
    JSValue getter = mwx_scene_quickjs_owner_bound_closure(
        owner, effect_visibility_getter, "get visible", 0, 0
    );
    JSValue setter = mwx_scene_quickjs_owner_bound_closure(
        owner, effect_visibility_setter, "set visible", 1, 0
    );
    if (JS_IsException(getter) || JS_IsException(setter)) {
        JS_FreeValue(context, getter);
        JS_FreeValue(context, setter);
        return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    }
    // JS_DefinePropertyGetSet consumes both closures when it runs; a failed
    // atom allocation leaves them unconsumed and must free them here.
    JSAtom atom = JS_NewAtom(context, "visible");
    int defined = -1;
    if (atom != JS_ATOM_NULL) {
        defined = JS_DefinePropertyGetSet(
            context, owner->object_handle, atom, getter, setter,
            JS_PROP_ENUMERABLE
        );
        JS_FreeAtom(context, atom);
    } else {
        JS_FreeValue(context, getter);
        JS_FreeValue(context, setter);
    }
    if (defined < 0) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity,
            "effect visibility accessor define failed"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    owner->effect_visibility_configured = true;
    owner->effect_visibility_layer_id = layer_id;
    owner->effect_visibility_effect_index = (int32_t)effect_index;
    owner->effect_visibility_committed_visible = seed_visible;
    owner->effect_visibility_staged = false;
    owner->effect_visibility_pending = false;
    return MWX_SCENE_QUICKJS_OK;
}

bool mwx_scene_quickjs_bind_owner_handles(
    MWXSceneQuickJSOwner *owner,
    JSValue *previous_layer,
    JSValue *previous_scene,
    JSValue *previous_object
) {
    if (owner == NULL || owner->domain == NULL ||
        owner->domain->context == NULL ||
        previous_layer == NULL || previous_scene == NULL ||
        previous_object == NULL ||
        JS_IsUndefined(owner->material_function_layer) ||
        JS_IsUndefined(owner->scene_handle) || JS_IsUndefined(owner->object_handle)) return false;
    JSContext *context = owner->domain->context;
    *previous_layer = owner->domain->active_layer;
    *previous_scene = owner->domain->active_scene;
    *previous_object = owner->domain->active_object;
    owner->domain->active_layer = owner->value_only
        ? JS_UNDEFINED
        : JS_DupValue(context, owner->material_function_layer);
    owner->domain->active_scene = JS_DupValue(context, owner->scene_handle);
    // A layer property belongs to the layer, so `thisObject` is that layer's
    // own object: property writes then reach the owner mutation journal. The
    // `object_handle` still owns the bound property values for component
    // properties and for the bound-scalar read path.
    JSValue object = owner->object_handle;
    if (owner->property_object_is_layer &&
        !JS_IsUndefined(owner->material_function_layer)) {
        object = owner->material_function_layer;
    }
    owner->domain->active_object = owner->value_only
        ? JS_UNDEFINED
        : JS_DupValue(context, object);
    return true;
}

bool mwx_scene_quickjs_restore_owner_handles(
    MWXSceneQuickJSOwner *owner,
    JSValue previous_layer,
    JSValue previous_scene,
    JSValue previous_object
) {
    if (owner == NULL || owner->domain == NULL ||
        owner->domain->context == NULL || JS_IsException(previous_layer) ||
        JS_IsException(previous_scene) || JS_IsException(previous_object)) {
        return false;
    }
    JSContext *context = owner->domain->context;
    JS_FreeValue(context, owner->domain->active_layer);
    JS_FreeValue(context, owner->domain->active_scene);
    JS_FreeValue(context, owner->domain->active_object);
    owner->domain->active_layer = previous_layer;
    owner->domain->active_scene = previous_scene;
    owner->domain->active_object = previous_object;
    return true;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_effect_catalog(
    MWXSceneQuickJSOwner *owner,
    uint32_t effect_count,
    char *diagnostic,
    size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || owner->effect_names == NULL || owner->effect_count != 0 ||
        effect_count > MWX_SCENE_QUICKJS_MAX_EFFECTS) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "invalid effect catalog");
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    if (effect_count == 0) return MWX_SCENE_QUICKJS_OK;
    char **effect_names = calloc(effect_count, sizeof(*effect_names));
    if (effect_names == NULL) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "effect catalog allocation failed");
        return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    }
    free(owner->effect_names);
    owner->effect_names = effect_names;
    owner->effect_count = effect_count;
    return MWX_SCENE_QUICKJS_OK;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_set_effect_name(
    MWXSceneQuickJSOwner *owner,
    uint32_t effect_index,
    const char *name,
    size_t name_length,
    char *diagnostic,
    size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || owner->effect_names == NULL || name == NULL ||
        effect_index >= owner->effect_count || name_length == 0 ||
        name_length > MWX_SCENE_QUICKJS_MAX_EFFECT_NAME ||
        memchr(name, '\0', name_length) != NULL ||
        owner->effect_names[effect_index] != NULL) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "invalid effect name");
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    char *copy = malloc(name_length + 1);
    if (copy == NULL) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "effect name allocation failed");
        return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    }
    memcpy(copy, name, name_length);
    copy[name_length] = '\0';
    owner->effect_names[effect_index] = copy;
    return MWX_SCENE_QUICKJS_OK;
}

size_t mwx_scene_quickjs_owner_material_function_count(
    const MWXSceneQuickJSOwner *owner
) {
    return owner == NULL ? 0 : owner->material_function_count;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_material_function_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    uint32_t *effect_index,
    char *function_name,
    size_t function_name_capacity,
    char *diagnostic,
    size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (owner == NULL || effect_index == NULL || function_name == NULL ||
        function_name_capacity == 0 || index >= owner->material_function_count) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "invalid material function mutation");
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    const MWXSceneQuickJSMaterialFunctionMutationRecord *record =
        &owner->material_functions[index];
    size_t length = strlen(record->function_name);
    if (length + 1 > function_name_capacity) {
        mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "material function name buffer is too small");
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    *effect_index = record->effect_index;
    memcpy(function_name, record->function_name, length + 1);
    return MWX_SCENE_QUICKJS_OK;
}

void mwx_scene_quickjs_domain_adopt_current_thread(MWXSceneQuickJSDomain *domain) {
    if (domain == NULL) return;
    // QuickJS retains the creating thread's native stack boundary. Preparation
    // hands the domain to the main thread exclusively before frame execution.
    // Keep the configured stack limit; only rebase it onto its new owner thread.
    JS_UpdateStackTop(domain->runtime);
}

void mwx_scene_quickjs_domain_reset_budget(
    MWXSceneQuickJSDomain *domain,
    uint64_t interrupt_budget
) {
    if (domain == NULL) return;
    domain->interrupt_budget = interrupt_budget;
    domain->interrupted = false;
}

void mwx_scene_quickjs_owner_invalidate(MWXSceneQuickJSOwner *owner) {
    if (owner == NULL) return;
    // Invalidation can be requested while a frame is between VM extraction
    // and the surface barrier.  Drop the C-side dynamic journal before the
    // generation becomes stale so provisional records cannot retain the
    // domain topology lock or leak into a later snapshot.
    mwx_scene_quickjs_owner_discard_layer_mutations(owner);
    mwx_scene_quickjs_destroy_animation_events(owner);
    if (owner->puppet_animation_configured) mwx_scene_quickjs_destroy_puppet_animation_host(owner);
    owner->generation += 1;
    owner->disabled = true;
}

static bool valid_teardown_frame(const MWXSceneQuickJSFrameInput *frame) {
    return frame != NULL && isfinite(frame->time_of_day) &&
        frame->time_of_day >= 0 && frame->time_of_day <= 1 &&
        isfinite(frame->frame_time) && frame->frame_time >= 0 &&
        isfinite(frame->runtime) && frame->runtime >= 0;
}

static uint32_t active_dynamic_layer_count(const MWXSceneQuickJSOwner *owner) {
    if (owner == NULL || owner->domain == NULL) return 0;
    uint32_t count = 0;
    for (uint32_t index = 0; index < owner->domain->layer_count; ++index) {
        const MWXSceneQuickJSLayerRecord *record = &owner->domain->layers[index];
        if (record->configured && record->dynamic && !record->destroyed &&
            record->owner_identity == owner->identity) count += 1;
    }
    return count;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_lifecycle_snapshot(
    MWXSceneQuickJSOwner *owner,
    MWXSceneQuickJSLifecycleSnapshot *snapshot
) {
    if (owner == NULL || snapshot == NULL) {
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    *snapshot = (MWXSceneQuickJSLifecycleSnapshot){
        .teardown_started = owner->teardown_started ? 1 : 0,
        .destroy_callback_count = owner->destroy_callback_count,
        .active_timer_count = mwx_scene_quickjs_owner_active_timer_count(owner),
        .pending_layer_mutation_count = (uint32_t)owner->layer_mutation_count,
        .active_dynamic_layer_count = active_dynamic_layer_count(owner),
        .has_job_residue = mwx_scene_quickjs_owner_has_job_residue(owner) ? 1 : 0,
        .callback_active = owner->domain != NULL &&
            owner->domain->callback_active && owner->domain->active_owner == owner ? 1 : 0,
    };
    return MWX_SCENE_QUICKJS_OK;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_teardown_with_provenance(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    uint32_t *destroy_callback_invoked,
    uint32_t *destroy_callback_threw,
    char *diagnostic,
    size_t diagnostic_capacity
) {
    mwx_scene_quickjs_write_diagnostic(diagnostic, diagnostic_capacity, "");
    if (destroy_callback_invoked != NULL) *destroy_callback_invoked = 0;
    if (destroy_callback_threw != NULL) *destroy_callback_threw = 0;
    if (owner == NULL || destroy_callback_invoked == NULL ||
        destroy_callback_threw == NULL ||
        !valid_teardown_frame(frame)) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "invalid SceneScript teardown"
        );
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    if (owner->teardown_started) {
        // A direct retry may arrive after a peer released the domain topology
        // lock.  Teardown is idempotent, but permanent dynamic-layer removal
        // still needs to be retried so a failed first attempt cannot leak the
        // owner's records or leave the domain in a partially retired state.
        if (mwx_scene_quickjs_owner_remove_dynamic_layers(owner)) {
            return MWX_SCENE_QUICKJS_OK;
        }
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity,
            "SceneScript dynamic layer teardown is waiting for a peer transaction"
        );
        return MWX_SCENE_QUICKJS_EXCEPTION;
    }
    if (owner->generation != expected_generation) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "stale SceneScript owner generation"
        );
        return MWX_SCENE_QUICKJS_STALE_OWNER;
    }

    owner->teardown_started = true;
    MWXSceneQuickJSDomain *domain = owner->domain;
    const bool previous_value_only_guard = domain->value_only_guard_active;
    domain->value_only_guard_active = previous_value_only_guard || owner->value_only;
    JSContext *context = domain->context;
    domain->interrupted = false;
    mwx_scene_quickjs_discard_jobs(owner);
    mwx_scene_quickjs_destroy_job_host(owner);
    mwx_scene_quickjs_destroy_timer_host(owner);
    // Clear this owner's journal before invoking its destroy callback.  The
    // Swift scene lifecycle releases all owner journals at its scene-wide
    // barrier, so permanent removal cannot inherit a dropped-frame lock.
    mwx_scene_quickjs_owner_discard_layer_mutations(owner);
    mwx_scene_quickjs_owner_begin_layer_mutations(owner);
    owner->material_function_count = 0;
    owner->material_function_overflow = false;
    owner->animation_command_count = 0;
    owner->animation_command_overflow = false;

    MWXSceneQuickJSResult result = MWX_SCENE_QUICKJS_OK;
    JSValue function = JS_UNDEFINED;
    if (owner->value_only) {
        function = JS_UNDEFINED;
    } else if (!mwx_scene_quickjs_assign_script_properties(
                   owner, script_properties_json, script_properties_length
               )) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity, "SceneScript teardown properties unavailable"
        );
        result = MWX_SCENE_QUICKJS_EXCEPTION;
    } else {
        function = JS_GetPropertyStr(context, owner->module, "destroy");
        if (JS_IsException(function)) {
            mwx_scene_quickjs_write_exception(domain, diagnostic, diagnostic_capacity);
            result = MWX_SCENE_QUICKJS_EXCEPTION;
        }
    }

    JSValue previous_layer = JS_UNDEFINED;
    JSValue previous_scene = JS_UNDEFINED;
    JSValue previous_object = JS_UNDEFINED;
    JSValue previous_engine = JS_UNDEFINED;
    bool callback_started = false;
    bool callback_threw = false;
    bool handles_bound = false;
    bool engine_bound = false;
    if (result == MWX_SCENE_QUICKJS_OK && JS_IsFunction(context, function)) {
        mwx_scene_quickjs_begin_callback(owner);
        callback_started = true;
        handles_bound = mwx_scene_quickjs_bind_owner_handles(
            owner, &previous_layer, &previous_scene, &previous_object
        );
        engine_bound = handles_bound && mwx_scene_quickjs_bind_frame_engine_host(
            owner, frame, user_properties_json, user_properties_length,
            &previous_engine
        );
        if (!engine_bound) {
            mwx_scene_quickjs_write_diagnostic(
                diagnostic, diagnostic_capacity, "SceneScript teardown host unavailable"
            );
            result = MWX_SCENE_QUICKJS_EXCEPTION;
        } else {
            owner->destroy_callback_count += 1;
            *destroy_callback_invoked = 1;
            JSValue callback_result = JS_Call(
                context, function, owner->module, 0, NULL
            );
            if (JS_IsException(callback_result)) {
                callback_threw = true;
                result = mwx_scene_quickjs_exception_result(
                    domain, diagnostic, diagnostic_capacity
                );
            }
            JS_FreeValue(context, callback_result);
        }
    }

    bool restore_failed = false;
    if (engine_bound && !mwx_scene_quickjs_restore_frame_engine_host(
            owner, previous_engine
        )) {
        restore_failed = true;
        result = MWX_SCENE_QUICKJS_EXCEPTION;
    }
    if (handles_bound && !mwx_scene_quickjs_restore_owner_handles(
            owner, previous_layer, previous_scene, previous_object
        )) {
        restore_failed = true;
        result = MWX_SCENE_QUICKJS_EXCEPTION;
    }
    if (owner->material_function_overflow || owner->animation_command_overflow ||
        owner->media_playback_command_overflow || owner->texture_animation_command_overflow ||
            owner->storage_mutation_overflow) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic,
            diagnostic_capacity,
            owner->storage_mutation_overflow
                ? "localStorage mutation buffer exceeded"
                : (owner->texture_animation_command_overflow
                ? "texture animation command buffer exceeded"
                : (owner->media_playback_command_overflow
                ? "media playback command buffer exceeded"
                : (owner->animation_command_overflow
                    ? "animation command buffer exceeded"
                    : "material function mutation buffer exceeded")))
        );
        result = MWX_SCENE_QUICKJS_MUTATION_OVERFLOW;
    }
    if (callback_threw && !restore_failed) *destroy_callback_threw = 1;
    if (callback_started) mwx_scene_quickjs_end_callback(owner);
    JS_FreeValue(context, function);

    mwx_scene_quickjs_discard_jobs(owner);
    mwx_scene_quickjs_destroy_job_host(owner);
    mwx_scene_quickjs_destroy_timer_host(owner);
    mwx_scene_quickjs_owner_begin_layer_mutations(owner);
    const bool dynamic_layers_removed =
        mwx_scene_quickjs_owner_remove_dynamic_layers(owner);
    if (!dynamic_layers_removed && result == MWX_SCENE_QUICKJS_OK) {
        mwx_scene_quickjs_write_diagnostic(
            diagnostic, diagnostic_capacity,
            "SceneScript dynamic layer teardown is waiting for a peer transaction"
        );
        result = MWX_SCENE_QUICKJS_EXCEPTION;
    }
    owner->material_function_count = 0;
    owner->animation_command_count = 0;
    // Unlink only enrolled owners, before clearing the Puppet-only enrollment fact.
    if (owner->handles_animation_events || owner->puppet_animation_configured)
        mwx_scene_quickjs_destroy_animation_events(owner);
    mwx_scene_quickjs_destroy_puppet_animation_host(owner);
    mwx_scene_quickjs_clear_video_ended_callbacks(owner);
    owner->generation += 1;
    owner->disabled = true;
    domain->value_only_guard_active = previous_value_only_guard;
    return result;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_teardown(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    uint32_t *destroy_callback_invoked,
    char *diagnostic,
    size_t diagnostic_capacity
) {
    uint32_t destroy_callback_threw = 0;
    return mwx_scene_quickjs_owner_teardown_with_provenance(
        owner, expected_generation, frame,
        script_properties_json, script_properties_length,
        user_properties_json, user_properties_length,
        destroy_callback_invoked, &destroy_callback_threw,
        diagnostic, diagnostic_capacity
    );
}

// Effect access uses the same authored layer identity and mutation journal.
// Handles retain the originating owner identity; another owner cannot borrow them.
typedef struct MWXSceneQuickJSLayerEffectHandle {
    MWXSceneQuickJSDomain *domain;
    uint64_t owner_identity;
    uint32_t layer_index;
    uint32_t effect_index;
} MWXSceneQuickJSLayerEffectHandle;

static MWXSceneQuickJSLayerRecord *effect_layer_record(MWXSceneQuickJSLayerEffectHandle *h) {
    if (h == NULL || h->domain == NULL || !h->domain->callback_active ||
        h->domain->active_owner == NULL ||
        h->domain->active_owner->identity != h->owner_identity ||
        h->layer_index >= h->domain->authored_layer_count) return NULL;
    MWXSceneQuickJSLayerRecord *r = &h->domain->layers[h->layer_index];
    return r->configured && !r->destroyed ? r : NULL;
}

static JSValue layer_effect_access(JSContext *ctx, JSValueConst this_value,
    int argc, JSValueConst *argv, int write, void *opaque) {
    (void)this_value;
    MWXSceneQuickJSLayerEffectHandle *h = opaque;
    MWXSceneQuickJSLayerRecord *r = effect_layer_record(h);
    if (r == NULL || h->effect_index >= r->effect_count)
        return JS_ThrowTypeError(ctx, "effect handle is stale");
    MWXSceneQuickJSOwner *owner = h->domain->active_owner;
    if (write == 2)
        return mwx_scene_quickjs_stage_effect_property(ctx, owner, h->layer_index, h->effect_index, argc, argv);
    if (write && (owner->value_only || argc != 1 || !JS_IsBool(argv[0])))
        return JS_ThrowTypeError(ctx, "effect visibility expects an effectful Boolean write");
    // Both handles name the same owner state, including staged reads and rollback.
    if (owner->effect_visibility_configured && owner->effect_visibility_layer_id == r->layer_id &&
        owner->effect_visibility_effect_index == h->effect_index) {
        MWXSceneQuickJSLayerAccessHandle identity = {
            .domain = owner->domain, .owner_identity = owner->identity,
        };
        return write ? effect_visibility_setter(ctx, this_value, argc, argv, 0, &identity)
                     : effect_visibility_getter(ctx, this_value, argc, argv, 0, &identity);
    }
    MWXSceneQuickJSAuthoredLayerMutationRecord *m =
        mwx_scene_quickjs_authored_mutation_for_layer(owner, h->layer_index);
    if (write) {
        if (m == NULL) m = mwx_scene_quickjs_stage_authored_mutation(owner, h->layer_index);
        if (m == NULL) return JS_ThrowInternalError(ctx, "effect mutation budget exceeded");
        if (m->effect_visible == NULL) {
            m->effect_visible = malloc(r->effect_count);
            if (m->effect_visible == NULL) return JS_ThrowInternalError(ctx, "effect mutation allocation failed");
            memset(m->effect_visible, 2, r->effect_count);
        }
        m->effect_visible[h->effect_index] = JS_ToBool(ctx, argv[0]) > 0;
        m->fields |= MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_EFFECT_VISIBILITY;
        return JS_UNDEFINED;
    }
    MWXSceneQuickJSAuthoredLayerMutationRecord *b =
        mwx_scene_quickjs_authored_mutation_baseline_for_layer(owner, h->layer_index);
    uint8_t value = m != NULL && m->effect_visible != NULL ? m->effect_visible[h->effect_index] : 2;
    if (value == 2 && b != NULL && b->effect_visible != NULL) value = b->effect_visible[h->effect_index];
    if (value == 2) value = r->effect_visible[h->effect_index];
    return JS_NewBool(ctx, value != 0);
}

static JSValue effect_closure(JSContext *ctx, JSCClosure *callback,
    const char *name, int argc, int magic, MWXSceneQuickJSLayerEffectHandle identity) {
    MWXSceneQuickJSLayerEffectHandle *h = malloc(sizeof(*h));
    if (h == NULL) return JS_EXCEPTION;
    *h = identity;
    return JS_NewCClosure(ctx, callback, name, free_effect_handle, argc, magic, h);
}

static bool define_effect_accessors(MWXSceneQuickJSOwner *owner, JSValue effect,
    uint32_t layer_index, uint32_t effect_index) {
    JSContext *ctx = owner->domain->context;
    MWXSceneQuickJSLayerEffectHandle id = { owner->domain, owner->identity, layer_index, effect_index };
    JSValue set_property = effect_closure(ctx, layer_effect_access, "setMaterialProperty", 2, 2, id);
    if (JS_IsException(set_property) ||
        JS_DefinePropertyValueStr(ctx, effect, "setMaterialProperty", set_property, 0) < 0) return false;
    JSValue get = effect_closure(ctx, layer_effect_access, "get visible", 0, 0, id);
    JSValue set = effect_closure(ctx, layer_effect_access, "set visible", 1, 1, id);
    JSAtom atom = JS_NewAtom(ctx, "visible");
    if (JS_IsException(get) || JS_IsException(set) || atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, get); JS_FreeValue(ctx, set); JS_FreeAtom(ctx, atom); return false;
    }
    int result = JS_DefinePropertyGetSet(ctx, effect, atom, get, set, JS_PROP_ENUMERABLE);
    JS_FreeAtom(ctx, atom);
    return result >= 0;
}

static JSValue layer_get_effect(JSContext *ctx, JSValueConst this_value,
    int argc, JSValueConst *argv, int count_only, void *opaque) {
    (void)this_value;
    MWXSceneQuickJSLayerEffectHandle *h = opaque;
    MWXSceneQuickJSLayerRecord *r = effect_layer_record(h);
    if (r == NULL) return JS_ThrowTypeError(ctx, "layer effect handle is stale");
    if (count_only) return JS_NewUint32(ctx, r->effect_count);
    if (r->effect_count == 0) return JS_NULL;
    int64_t index = -1;
    if (argc == 1 && JS_IsString(argv[0])) {
        size_t length = 0;
        const char *name = JS_ToCStringLen(ctx, &length, argv[0]);
        if (name == NULL) return JS_EXCEPTION;
        for (uint32_t i = 0; i < r->effect_count; ++i) {
            if (r->effect_names[i] != NULL && strlen(r->effect_names[i]) == length &&
                memcmp(r->effect_names[i], name, length) == 0) { index = i; break; }
        }
        JS_FreeCString(ctx, name);
    } else if (argc == 1 && JS_IsNumber(argv[0])) {
        double number;
        if (JS_ToFloat64(ctx, &number, argv[0]) < 0) return JS_EXCEPTION;
        if (isfinite(number) && number >= 0 && number <= UINT32_MAX && floor(number) == number)
            index = (int64_t)number;
    }
    if (index < 0 || index >= r->effect_count)
        return JS_ThrowRangeError(ctx, "getEffect target does not exist");
    JSValue effect = JS_NewObject(ctx);
    if (JS_IsException(effect)) return effect;
    if (!define_effect_accessors(h->domain->active_owner, effect, h->layer_index, (uint32_t)index) ||
        JS_DefinePropertyValueStr(ctx, effect, "name",
            JS_NewString(ctx, r->effect_names[index] == NULL ? "" : r->effect_names[index]),
            JS_PROP_ENUMERABLE) < 0) {
        JS_FreeValue(ctx, effect); return JS_EXCEPTION;
    }
    return effect;
}

bool mwx_scene_quickjs_define_layer_effect_access(MWXSceneQuickJSOwner *owner,
    JSValue layer, uint32_t layer_index) {
    JSContext *ctx = owner->domain->context;
    MWXSceneQuickJSLayerEffectHandle id = { owner->domain, owner->identity, layer_index, 0 };
    const char *names[] = { "getEffect", "getEffectCount" };
    for (int i = 0; i < 2; ++i) {
        JSValue fn = effect_closure(ctx, layer_get_effect, names[i], i == 0 ? 1 : 0, i, id);
        if (JS_IsException(fn) || JS_DefinePropertyValueStr(ctx, layer, names[i], fn, JS_PROP_ENUMERABLE) < 0)
            return false;
    }
    return true;
}

MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_layer_effects(
    MWXSceneQuickJSDomain *domain, uint32_t layer_index, uint32_t count,
    const char *const *names, const uint8_t *visible) {
    if (domain == NULL || domain->callback_active || domain->layer_snapshot_generation != 0 ||
        layer_index >= domain->authored_layer_count || count > MWX_SCENE_QUICKJS_MAX_EFFECTS ||
        (count > 0 && (names == NULL || visible == NULL))) return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    // Authored effect tables are installed once; dynamic retirement never releases one.
    const uint32_t total = domain->configured_authored_effect_count + count;
    if (total > 16384) return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    MWXSceneQuickJSLayerRecord *r = &domain->layers[layer_index];
    if (!r->configured || r->effect_names != NULL) return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    for (uint32_t i = 0; i < count; ++i)
        if (visible[i] > 1 || (names[i] != NULL && strlen(names[i]) > 256))
            return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    if (count == 0) return MWX_SCENE_QUICKJS_OK;
    char **copies = calloc(count, sizeof(*copies));
    uint8_t *values = malloc(count);
    if (copies == NULL || values == NULL) { free(copies); free(values); return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED; }
    for (uint32_t i = 0; i < count; ++i) {
        if (names[i] == NULL) continue;
        copies[i] = strdup(names[i]);
        if (copies[i] == NULL) {
            for (uint32_t j = 0; j < i; ++j) free(copies[j]);
            free(copies); free(values); return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
        }
    }
    memcpy(values, visible, count);
    r->effect_names = copies; r->effect_visible = values; r->effect_count = count;
    domain->configured_authored_effect_count = total;
    return MWX_SCENE_QUICKJS_OK;
}
