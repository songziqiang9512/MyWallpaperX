#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>



typedef struct MWXSceneQuickJSModelData {
    uint64_t identity;
    uint64_t owner_identity;
    JSValue transaction_handle;
    struct MWXSceneQuickJSModelData *next;
    float *vertices;
    uint16_t *indices;
    float *pending_vertices;
    uint16_t *pending_indices;
    uint32_t vertex_stride, material_index;
    size_t vertex_bytes;
    size_t index_bytes;
    uint64_t vertex_revision;
    uint64_t index_revision;
    size_t layer_references;
    bool dynamic_vertices;
    bool dynamic_indices;
    bool destroyed;
    bool pending_destroy;
    bool staged;
    bool vertices_dirty;
    bool indices_dirty;
} MWXSceneQuickJSModelData;

static void model_finalizer(JSRuntime *runtime, JSValue value) {
    MWXSceneQuickJSModelData *model = JS_GetOpaque(value, JS_GetClassID(value));
    if (model == NULL) return;
    js_free_rt(runtime, model->vertices);
    js_free_rt(runtime, model->indices);
    js_free_rt(runtime, model);
}

static void *copy_buffer(JSContext *context, JSValue value, int type,
                         size_t *length, size_t maximum) {
    if (JS_GetTypedArrayType(value) != type) return NULL;
    size_t offset = 0, bytes = 0, capacity = 0;
    JSValue buffer = JS_GetTypedArrayBuffer(context, value, &offset, &bytes, NULL);
    if (JS_IsException(buffer)) return NULL;
    uint8_t *data = JS_GetArrayBuffer(context, &capacity, buffer);
    void *copy = NULL;
    if (data != NULL && bytes > 0 && bytes <= maximum &&
        offset <= capacity && bytes <= capacity - offset) {
        copy = js_malloc(context, bytes);
        if (copy != NULL) {
            memcpy(copy, data + offset, bytes);
            *length = bytes;
        }
    }
    JS_FreeValue(context, buffer);
    return copy;
}

static bool valid_vertices(const float *data, size_t bytes, uint32_t stride) {
    if (data == NULL || bytes % stride != 0) return false;
    for (size_t index = 0; index < bytes / sizeof(float); ++index)
        if (!isfinite(data[index])) return false;
    return true;
}

static bool valid_indices(const uint16_t *data, size_t bytes, size_t vertices) {
    if (data == NULL || bytes % (3 * sizeof(uint16_t)) != 0) return false;
    for (size_t index = 0; index < bytes / sizeof(uint16_t); ++index)
        if (data[index] >= vertices) return false;
    return true;
}

static bool matches_string(JSContext *context, JSValue value, const char *expected) {
    const char *string = JS_IsString(value) ? JS_ToCString(context, value) : NULL;
    bool matches = string != NULL && strcmp(string, expected) == 0;
    JS_FreeCString(context, string);
    JS_FreeValue(context, value);
    return matches;
}

static JSValue single_shape(JSContext *context, JSValueConst shapes) {
    JSValue length = JS_GetPropertyStr(context, shapes, "length");
    double count = 0;
    bool single = JS_IsNumber(length) && JS_ToFloat64(context, &count, length) == 0 && count == 1;
    JS_FreeValue(context, length);
    return single ? JS_GetPropertyUint32(context, shapes, 0) : JS_UNDEFINED;
}

static bool prepared_material(uint32_t *slot, JSContext *context, MWXSceneQuickJSDomain *domain, JSValue value) {
    size_t length = 0;
    const char *path = JS_IsString(value) ? JS_ToCStringLen(context, &length, value) : NULL;
    char *identity = NULL;
    bool prepared = false;
    if (path != NULL && strlen(path) == length) {
        identity = domain->asset_path_normalizer == NULL ? NULL :
            domain->asset_path_normalizer(path, length);
        for (size_t index = 0; index < domain->model_material_count; ++index) {
            const char *key = domain->model_materials[index];
            if (domain->asset_path_normalizer == NULL ? strcasecmp(key, path) == 0 :
                (identity != NULL && strcmp(key, identity) == 0)) {
                *slot = (uint32_t)index;
                prepared = true;
                break;
            }
        }
    }
    free(identity);
    JS_FreeCString(context, path);
    JS_FreeValue(context, value);
    return prepared;
}

static void *read_buffer(JSContext *context, JSValueConst shape, const char *name,
                         int type, size_t *bytes, size_t maximum) {
    JSValue value = JS_GetPropertyStr(context, shape, name);
    void *data = copy_buffer(context, value, type, bytes, maximum);
    JS_FreeValue(context, value);
    return data;
}

static bool read_flag(JSContext *context, JSValueConst shape, const char *name) {
    JSValue value = JS_GetPropertyStr(context, shape, name);
    bool flag = JS_IsBool(value) && JS_ToBool(context, value) != 0;
    JS_FreeValue(context, value);
    return flag;
}

JSValue mwx_scene_quickjs_create_model_data(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value; (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (!mwx_scene_quickjs_layer_callback_owns(owner) || owner->value_only ||
        argc != 1 || !JS_IsObject(argv[0]))
        return JS_ThrowTypeError(context, "createModelData expects a shape configuration");
    MWXSceneQuickJSDomain *domain = owner->domain;
    JSValue shapes = JS_GetPropertyStr(context, argv[0], "shapes");
    JSValue shape = JS_IsArray(shapes) ? single_shape(context, shapes) : JS_UNDEFINED;
    JS_FreeValue(context, shapes);
    if (!JS_IsObject(shape)) {
        JS_FreeValue(context, shape);
        return JS_HasException(context) ? JS_EXCEPTION : JS_NULL;
    }
    JSValue format = JS_GetPropertyStr(context, shape, "vertexFormat");
    JSValue count = JS_IsArray(format) ? JS_GetPropertyStr(context, format, "length") : JS_UNDEFINED;
    double field_count = 0;
    MWXSceneQuickJSModelData value = {0};
    if (JS_IsNumber(count) && JS_ToFloat64(context, &field_count, count) == 0 &&
        matches_string(context, JS_GetPropertyUint32(context, format, 0), "position")) {
        if (field_count == 2 && matches_string(context, JS_GetPropertyUint32(context, format, 1), "color"))
            value.vertex_stride = 7 * sizeof(float);
        else if ((field_count == 3 || field_count == 4) &&
                 matches_string(context, JS_GetPropertyUint32(context, format, 1), "normal") &&
                 matches_string(context, JS_GetPropertyUint32(context, format, 2), "uv") &&
                 (field_count == 3 || matches_string(context, JS_GetPropertyUint32(context, format, 3), "color")))
            value.vertex_stride = (field_count == 3 ? 8 : 12) * sizeof(float);
    }
    JS_FreeValue(context, count);
    JS_FreeValue(context, format);
    bool indexed = true;
    if (value.vertex_stride && prepared_material(&value.material_index, context, domain,
                                                 JS_GetPropertyStr(context, shape, "material"))) {
        value.vertices = read_buffer(context, shape, "vertexBuffer", JS_TYPED_ARRAY_FLOAT32,
                                     &value.vertex_bytes, 65536 * value.vertex_stride);
        if (!JS_HasException(context)) {
            JSValue indices = JS_GetPropertyStr(context, shape, "indexBuffer");
            indexed = !JS_IsUndefined(indices);
            if (indexed) value.indices = copy_buffer(context, indices, JS_TYPED_ARRAY_UINT16,
                                                     &value.index_bytes, 65536 * 3 * sizeof(uint16_t));
            JS_FreeValue(context, indices);
        }
        if (!JS_HasException(context))
            value.dynamic_vertices = read_flag(context, shape, "isVertexBufferDynamic");
        if (!JS_HasException(context))
            value.dynamic_indices = read_flag(context, shape, "isIndexBufferDynamic");
    }
    JS_FreeValue(context, shape);
    if (!valid_vertices(value.vertices, value.vertex_bytes, value.vertex_stride) ||
        (indexed ? !valid_indices(value.indices, value.index_bytes, value.vertex_bytes / value.vertex_stride)
                 : value.vertex_bytes % (3 * value.vertex_stride) != 0) ||
        JS_HasException(context)) {
        js_free(context, value.vertices);
        js_free(context, value.indices);
        return JS_HasException(context) ? JS_EXCEPTION : JS_NULL;
    }
    JSValue result = JS_NewObjectClass(context, domain->model_data_class_id);
    MWXSceneQuickJSModelData *model = JS_IsException(result) ? NULL : js_malloc(context, sizeof(*model));
    if (model == NULL) {
        JS_FreeValue(context, result);
        js_free(context, value.vertices);
        js_free(context, value.indices);
        return JS_EXCEPTION;
    }
    value.identity = ++domain->next_model_data_identity;
    value.owner_identity = owner->identity;
    value.vertex_revision = value.index_revision = 1;
    *model = value;
    JS_SetOpaque(result, model);
    return result;
}

bool mwx_scene_quickjs_read_layer_model_data(
    MWXSceneQuickJSOwner *owner, JSValueConst config, JSValue *handle
) {
    JSContext *context = owner->domain->context;
    *handle = JS_GetClassID(config) == owner->domain->model_data_class_id
        ? JS_DupValue(context, config)
        : JS_GetPropertyStr(context, config, "model");
    if (JS_IsUndefined(*handle) || JS_IsNull(*handle) || JS_IsString(*handle))
        return true;
    MWXSceneQuickJSModelData *model = JS_GetOpaque(*handle, owner->domain->model_data_class_id);
    return model != NULL && !model->destroyed && !model->pending_destroy && model->owner_identity == owner->identity;
}

void mwx_scene_quickjs_change_model_layer_reference(MWXSceneQuickJSDomain *domain, JSValueConst handle, int delta) {
    MWXSceneQuickJSModelData *model = JS_GetOpaque(handle, domain->model_data_class_id);
    if (model != NULL) model->layer_references += delta;
}

static void stage_model(MWXSceneQuickJSOwner *owner, MWXSceneQuickJSModelData *model, JSValueConst handle) {
    if (model->staged) return;
    model->staged = true;
    model->transaction_handle = JS_DupValue(owner->domain->context, handle);
    model->next = owner->pending_model_data;
    owner->pending_model_data = model;
}

JSValue mwx_scene_quickjs_destroy_model_data(
    JSContext *context, JSValueConst this_value, int argc,
    JSValueConst *argv, int magic, void *opaque
) {
    (void)this_value; (void)magic;
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_bound_handle_owner(context, opaque, false);
    if (!mwx_scene_quickjs_layer_callback_owns(owner) || owner->value_only || argc != 1)
        return JS_ThrowTypeError(context, "destroyModelData expects a model data handle");
    MWXSceneQuickJSModelData *model = JS_GetOpaque(argv[0], owner->domain->model_data_class_id);
    if (model != NULL && model->owner_identity == owner->identity && !model->destroyed) {
        if (!mwx_scene_quickjs_layer_ensure_dynamic_layer_transaction(owner))
            return JS_ThrowInternalError(context, "model data transaction unavailable");
        stage_model(owner, model, argv[0]);
        model->pending_destroy = true;
    }
    return JS_UNDEFINED;
}

static JSValue apply_data(JSContext *context, JSValueConst handle, int argc, JSValueConst *argv) {
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    MWXSceneQuickJSOwner *owner = domain->active_owner;
    MWXSceneQuickJSModelData *model = JS_GetOpaque(handle, domain->model_data_class_id);
    if (!mwx_scene_quickjs_layer_callback_owns(owner) || owner->value_only ||
        model == NULL || model->destroyed || model->pending_destroy || model->owner_identity != owner->identity || argc != 1)
        return JS_ThrowTypeError(context, "applyData expects a live model data handle");
    JSValue shape = JS_IsArray(argv[0]) ? single_shape(context, argv[0]) : JS_DupValue(context, argv[0]);
    if (!JS_IsObject(shape)) {
        JS_FreeValue(context, shape);
        return JS_HasException(context) ? JS_EXCEPTION : JS_ThrowTypeError(context, "applyData expects one shape");
    }
    JSValue vertex_input = JS_GetPropertyStr(context, shape, "vertexBuffer");
    JSValue index_input = JS_IsException(vertex_input) ? JS_UNDEFINED :
        JS_GetPropertyStr(context, shape, "indexBuffer");
    JS_FreeValue(context, shape);
    bool has_vertices = !JS_IsUndefined(vertex_input);
    bool has_indices = !JS_IsUndefined(index_input);
    size_t vertex_bytes = 0, index_bytes = 0;
    float *vertices = has_vertices && model->dynamic_vertices ? copy_buffer(
        context, vertex_input, JS_TYPED_ARRAY_FLOAT32, &vertex_bytes, model->vertex_bytes) : NULL;
    uint16_t *indices = has_indices && model->dynamic_indices && !JS_HasException(context) ? copy_buffer(
        context, index_input, JS_TYPED_ARRAY_UINT16, &index_bytes, model->index_bytes) : NULL;
    JS_FreeValue(context, vertex_input);
    JS_FreeValue(context, index_input);
    if ((has_vertices && (vertex_bytes != model->vertex_bytes || !valid_vertices(vertices, vertex_bytes, model->vertex_stride))) ||
        (has_indices && (index_bytes != model->index_bytes ||
         !valid_indices(indices, index_bytes, model->vertex_bytes / model->vertex_stride))) ||
        JS_HasException(context) || model->pending_destroy) {
        js_free(context, vertices);
        js_free(context, indices);
        return JS_HasException(context) ? JS_EXCEPTION :
            JS_ThrowTypeError(context, "applyData requires same-sized dynamic buffers");
    }
    if (vertices == NULL && indices == NULL) return JS_UNDEFINED;
    if (!mwx_scene_quickjs_layer_ensure_dynamic_layer_transaction(owner)) {
        js_free(context, vertices);
        js_free(context, indices);
        return JS_ThrowInternalError(context, "model data transaction unavailable");
    }
    stage_model(owner, model, handle);
    if (vertices != NULL) {
        js_free(context, model->pending_vertices);
        model->pending_vertices = vertices;
        model->vertices_dirty = true;
    }
    if (indices != NULL) {
        js_free(context, model->pending_indices);
        model->pending_indices = indices;
        model->indices_dirty = true;
    }
    return JS_UNDEFINED;
}

void mwx_scene_quickjs_finish_model_data(MWXSceneQuickJSOwner *owner, bool commit) {
    JSContext *context = owner->domain->context;
    while (owner->pending_model_data != NULL) {
        MWXSceneQuickJSModelData *model = owner->pending_model_data;
        owner->pending_model_data = model->next;
        if (model->pending_vertices != NULL) {
            js_free(context, commit ? model->vertices : model->pending_vertices);
            if (commit) { model->vertices = model->pending_vertices; model->vertex_revision += 1; }
            model->pending_vertices = NULL;
        }
        if (model->pending_indices != NULL) {
            js_free(context, commit ? model->indices : model->pending_indices);
            if (commit) { model->indices = model->pending_indices; model->index_revision += 1; }
            model->pending_indices = NULL;
        }
        if (commit && model->pending_destroy) {
            model->destroyed = true;
            // Surviving layers already own their committed, typed snapshots.
            js_free(context, model->vertices);
            js_free(context, model->indices);
            model->vertices = NULL;
            model->indices = NULL;
        }
        model->pending_destroy = false;
        model->vertices_dirty = model->indices_dirty = false;
        model->staged = false;
        JS_FreeValue(context, model->transaction_handle);
    }
}

static void export_model_streams(const MWXSceneQuickJSModelData *model, bool birth,
                                 MWXSceneQuickJSModelStreams *streams
) {
    streams->identity = model->identity;
    streams->vertex_stride = model->vertex_stride;
    streams->material_index = model->material_index;
    if (birth || model->vertices_dirty) {
        streams->vertices = model->pending_vertices != NULL ? model->pending_vertices : model->vertices;
        streams->vertex_bytes = model->vertex_bytes;
        streams->vertex_revision = model->vertex_revision + (model->pending_vertices != NULL);
    }
    if (birth || model->indices_dirty) {
        streams->indices = model->pending_indices != NULL ? model->pending_indices : model->indices;
        streams->index_bytes = model->index_bytes;
        streams->index_revision = model->index_revision + (model->pending_indices != NULL);
    }
}

void mwx_scene_quickjs_export_model_data(MWXSceneQuickJSOwner *owner,
    const MWXSceneQuickJSLayerRecord *layer, MWXSceneQuickJSLayerMutation *mutation
) {
    const MWXSceneQuickJSModelData *model = JS_GetOpaque(layer->model_data, owner->domain->model_data_class_id);
    if (model != NULL) export_model_streams(model, true, &mutation->model);
}

void mwx_scene_quickjs_owner_take_model_mutations(
    const MWXSceneQuickJSOwner *owner, MWXSceneQuickJSModelMutationVisitor visitor, void *opaque
) {
    for (MWXSceneQuickJSModelData *model = owner->pending_model_data; model != NULL; model = model->next) {
        if (model->layer_references > 0 && (model->vertices_dirty || model->indices_dirty)) {
            MWXSceneQuickJSModelStreams streams = {0};
            export_model_streams(model, false, &streams);
            visitor(opaque, &streams);
        }
        model->vertices_dirty = model->indices_dirty = false;
    }
}

bool mwx_scene_quickjs_install_model_data(MWXSceneQuickJSDomain *domain) {
    JSContext *context = domain->context;
    JSClassDef definition = { .class_name = "IModelData", .finalizer = model_finalizer };
    JS_NewClassID(domain->runtime, &domain->model_data_class_id);
    if (JS_NewClass(domain->runtime, domain->model_data_class_id, &definition) < 0) return false;
    JSValue proto = JS_NewObject(context);
    JSValue flags = JS_NewObject(context);
    if (JS_IsException(proto) || JS_IsException(flags) ||
        JS_DefinePropertyValueStr(context, proto, "applyData",
            JS_NewCFunction(context, apply_data, "applyData", 1), 0) < 0 ||
        JS_DefinePropertyValueStr(context, flags, "POSITION", JS_NewString(context, "position"), 0) < 0 ||
        JS_DefinePropertyValueStr(context, flags, "NORMAL", JS_NewString(context, "normal"), 0) < 0 ||
        JS_DefinePropertyValueStr(context, flags, "UV", JS_NewString(context, "uv"), 0) < 0 ||
        JS_DefinePropertyValueStr(context, flags, "COLOR", JS_NewString(context, "color"), 0) < 0) {
        JS_FreeValue(context, proto);
        JS_FreeValue(context, flags);
        return false;
    }
    JS_SetClassProto(context, domain->model_data_class_id, proto);
    JSValue global = JS_GetGlobalObject(context);
    bool installed = JS_DefinePropertyValueStr(context, global, "IModelData", flags, 0) >= 0;
    JS_FreeValue(context, global);
    return installed;
}

MWXSceneQuickJSResult mwx_scene_quickjs_domain_add_model_material(
    MWXSceneQuickJSDomain *domain, const char *path
) {
    if (domain->model_material_count >= MWX_SCENE_QUICKJS_MAX_LAYERS)
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    char *copy = domain->asset_path_normalizer == NULL ? strdup(path) :
        domain->asset_path_normalizer(path, strlen(path));
    if (copy == NULL) return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    size_t count = domain->model_material_count;
    for (size_t index = 0; index < count; ++index) {
        bool same = domain->asset_path_normalizer == NULL
            ? strcasecmp(domain->model_materials[index], copy) == 0
            : strcmp(domain->model_materials[index], copy) == 0;
        if (same) {
            free(copy);
            return MWX_SCENE_QUICKJS_OK;
        }
    }
    char **paths = realloc(domain->model_materials, (count + 1) * sizeof(*paths));
    if (paths == NULL) {
        free(copy);
        return MWX_SCENE_QUICKJS_MEMORY_EXCEEDED;
    }
    domain->model_materials = paths;
    paths[count] = copy;
    domain->model_material_count += 1;
    return MWX_SCENE_QUICKJS_OK;
}
