#include "SceneQuickJSInternal.h"
#include <string.h>

JSValue mwx_scene_quickjs_make_vector(MWXSceneQuickJSDomain *domain, const double *input, uint32_t dimensions) {
    JSValue arguments[3];
    for (uint32_t index = 0; index < dimensions; ++index)
        arguments[index] = JS_NewFloat64(domain->context, input[index]);
    JSValue value = JS_CallConstructor(domain->context,
        dimensions == 2 ? domain->vec2_constructor : domain->vec3_constructor, (int)dimensions, arguments);
    for (uint32_t index = 0; index < dimensions; ++index) JS_FreeValue(domain->context, arguments[index]);
    return value;
}

static JSValue active_engine_getter(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv
) {
    (void)this_value;
    (void)argc;
    (void)argv;
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    if (domain == NULL) return JS_UNDEFINED;
    return JS_DupValue(context, domain->active_engine);
}

static JSValue wallpaper_host_query(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv
) {
    (void)context;
    (void)this_value;
    (void)argc;
    (void)argv;
    // This Scene host runs wallpapers, never editor or screen saver sessions.
    return JS_FALSE;
}

static MWXSceneQuickJSOwner *current_owner(MWXSceneQuickJSDomain *domain) {
    if (domain == NULL) return NULL;
    return domain->callback_active ? domain->active_owner : domain->module_owner;
}

// shared belongs to the ordinary scene-domain JS heap. Host frame rejection
// discards typed journals, not script execution: cloning this root would split
// retained aliases and reject legal functions/accessors on later frames.
static JSValue shared_getter(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv
) {
    (void)this_value;
    (void)argc;
    (void)argv;
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    MWXSceneQuickJSOwner *owner = current_owner(domain);
    if (domain == NULL) return JS_UNDEFINED;
    if (owner == NULL || domain->value_only_guard_active || owner->value_only) {
        return JS_ThrowTypeError(
            context, "shared is unavailable outside a stateful SceneScript owner"
        );
    }
    return JS_DupValue(context, domain->shared_value);
}

static JSValue shared_setter(
    JSContext *context,
    JSValueConst this_value,
    int argc,
    JSValueConst *argv
) {
    (void)this_value;
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    MWXSceneQuickJSOwner *owner = current_owner(domain);
    if (domain == NULL || argc != 1) {
        return JS_ThrowTypeError(context, "invalid shared value");
    }
    if (owner == NULL || domain->value_only_guard_active || owner->value_only) {
        return JS_ThrowTypeError(
            context, "shared is unavailable outside a stateful SceneScript owner"
        );
    }
    JSValue next = JS_DupValue(context, argv[0]);
    if (JS_IsException(next)) return next;
    JS_FreeValue(context, domain->shared_value);
    domain->shared_value = next;
    return JS_UNDEFINED;
}

bool mwx_scene_quickjs_install_active_engine_host(
    MWXSceneQuickJSDomain *domain
) {
    JSContext *context = domain->context;
    JSValue getter = JS_NewCFunction(
        context, active_engine_getter, "get engine", 0
    );
    if (JS_IsException(getter)) return false;
    JSValue global = JS_GetGlobalObject(context);
    if (JS_IsException(global)) {
        JS_FreeValue(context, getter);
        return false;
    }
    JSAtom atom = JS_NewAtom(context, "engine");
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(context, getter);
        JS_FreeValue(context, global);
        return false;
    }
    int result = JS_DefinePropertyGetSet(
        context, global, atom, getter, JS_UNDEFINED, JS_PROP_ENUMERABLE
    );
    JS_FreeAtom(context, atom);
    JS_FreeValue(context, global);
    return result >= 0;
}

bool mwx_scene_quickjs_bind_active_engine(
    MWXSceneQuickJSDomain *domain,
    JSValue engine,
    JSValue *previous_engine
) {
    if (domain == NULL || domain->context == NULL ||
        JS_IsException(engine) || previous_engine == NULL) {
        return false;
    }
    const char *queries[] = { "isScreensaver", "isRunningInEditor", "isMobileDevice" };
    for (size_t index = 0; index < sizeof(queries) / sizeof(queries[0]); ++index) {
        JSValue query = JS_NewCFunction(
            domain->context, wallpaper_host_query, queries[index], 0
        );
        if (JS_IsException(query) || JS_DefinePropertyValueStr(
                domain->context, engine, queries[index], query, JS_PROP_ENUMERABLE
            ) < 0) {
            return false;
        }
    }
    *previous_engine = domain->active_engine;
    domain->active_engine = engine;
    return true;
}

bool mwx_scene_quickjs_restore_active_engine(
    MWXSceneQuickJSDomain *domain,
    JSValue previous_engine
) {
    if (domain == NULL || domain->context == NULL ||
        JS_IsException(previous_engine)) {
        return false;
    }
    JS_FreeValue(domain->context, domain->active_engine);
    domain->active_engine = previous_engine;
    return true;
}

static JSValue frame_wall_time(JSContext *context, JSValueConst this_value,
                              int argc, JSValueConst *argv) {
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    return domain->frame_input_active
        ? JS_NewFloat64(context, domain->active_frame_input.wall_time_milliseconds)
        : JS_UNDEFINED;
}

static JSValue implicit_script_properties(JSContext *context, JSValueConst this_value,
                                          int argc, JSValueConst *argv) {
    MWXSceneQuickJSDomain *domain = JS_GetContextOpaque(context);
    MWXSceneQuickJSOwner *owner = current_owner(domain);
    return owner == NULL ? JS_UNDEFINED
        : JS_DupValue(context, owner->implicit_script_properties);
}

bool mwx_scene_quickjs_assign_script_properties(
    MWXSceneQuickJSOwner *owner, const char *json, size_t length
) {
    if (json == NULL || length == 0) return true;

    const size_t previous_length = owner->script_property_input_length;
    const char *previous_json = owner->script_property_input_json;
    if (length == previous_length && memcmp(json, previous_json, length) == 0) return true;

    JSContext *context = owner->domain->context;
    JSValue target = JS_GetPropertyStr(context, owner->module, "scriptProperties");
    if (JS_IsUndefined(target)) {
        if (JS_IsUndefined(owner->implicit_script_properties))
            owner->implicit_script_properties = JS_NewObject(context);
        target = JS_DupValue(context, owner->implicit_script_properties);
    }
    JSValue source = JS_ParseJSON(context, json, length, "scriptProperties");
    // Parsed structured values can escape through the mutable target.
    // Compare against the host bytes, never against a script-owned alias.
    JSValue previous = previous_length == 0 ? JS_UNDEFINED
        : JS_ParseJSON(context, previous_json, previous_length, "scriptProperties");
    bool success = false;
    if (!JS_IsObject(target) || !JS_IsObject(source) || JS_IsException(previous)) goto done;
    char *snapshot = js_strndup(context, json, length);
    if (snapshot == NULL) goto done;

    JSValue arguments[] = {target, source, previous};
    JSValue result = JS_Call(context, owner->domain->script_property_assigner,
                             JS_UNDEFINED, 3, arguments);
    success = !JS_IsException(result);
    JS_FreeValue(context, result);
    if (success) {
        js_free(context, owner->script_property_input_json);
        owner->script_property_input_json = snapshot;
        owner->script_property_input_length = length;
    } else {
        js_free(context, snapshot);
    }

done:
    JS_FreeValue(context, target);
    JS_FreeValue(context, source);
    JS_FreeValue(context, previous);
    return success;
}

bool mwx_scene_quickjs_install_value_host(MWXSceneQuickJSDomain *domain) {
    // Author console output is a compatibility sink. User-requested diagnostics
    // own collection and serialization, so normal launch/frame work stays clean.
    static const char source[] =
        "(() => {"
        "class Vec2 {"
        "constructor(x=0,y=x){if(typeof x==='string'){"
        "const p=x.trim().split(/[\\s,]+/);"
        "if(p.length<2)throw new TypeError('invalid Vec2 string');"
        "this.x=Number(p[0]);this.y=Number(p[1]);return;}"
        "if(x&&typeof x==='object'){this.x=Number(x.x);this.y=Number(x.y);return;}"
        "this.x=Number(x);this.y=Number(y);}"
        "copy(){return new Vec2(this.x,this.y);}"
        "length(){return Math.hypot(this.x,this.y);}"
        "normalize(){const n=this.length();return n===0?new Vec2():this.divide(n);}"
        "add(v){if(typeof v==='number'){return new Vec2(this.x+v,this.y+v);}"
        "return new Vec2(this.x+v.x,this.y+v.y);}"
        "subtract(v){if(typeof v==='number'){return new Vec2(this.x-v,this.y-v);}"
        "return new Vec2(this.x-v.x,this.y-v.y);}"
        "multiply(v){if(typeof v==='number'){return new Vec2(this.x*v,this.y*v);}"
        "return new Vec2(this.x*v.x,this.y*v.y);}"
        "divide(v){if(typeof v==='number'){return new Vec2(this.x/v,this.y/v);}"
        "return new Vec2(this.x/v.x,this.y/v.y);}"
        "mix(v,a){const t=typeof a==='number'?{x:a,y:a}:a;"
        "return new Vec2(this.x+(v.x-this.x)*t.x,this.y+(v.y-this.y)*t.y);}"
        "isFinite(){return Number.isFinite(this.x)&&Number.isFinite(this.y);}"
        "toString(){return `${this.x} ${this.y}`;}"
        "}"
        "class Vec3 {"
        "constructor(x=0,y,z){if(typeof x==='string'){"
        "const p=x.trim().split(/[\\s,]+/);"
        "if(p.length!==3)throw new TypeError('invalid Vec3 string');"
        "this.x=Number(p[0]);this.y=Number(p[1]);this.z=Number(p[2]);return;}"
        "if(x&&typeof x==='object'){"
        "this.x=Number(x.x);this.y=Number(x.y);"
        "this.z=Number(x.z===undefined?(arguments.length>1?y:0):x.z);return;}"
        "if(arguments.length===0){this.x=0;this.y=0;this.z=0;return;}"
        "if(arguments.length===1){this.x=Number(x);this.y=Number(x);this.z=Number(x);return;}"
        "this.x=Number(x);this.y=Number(y);"
        "this.z=Number(arguments.length>2?z:0);}"
        "copy(){return new Vec3(this.x,this.y,this.z);}"
        "equals(v){return Math.abs(this.x-v.x)<0.00001&&"
        "Math.abs(this.y-v.y)<0.00001&&Math.abs(this.z-v.z)<0.00001;}"
        "length(){return Math.hypot(this.x,this.y,this.z);}"
        "normalize(){const n=this.length();return n===0?new Vec3():this.divide(n);}"
        "add(v){if(typeof v==='number'){return new Vec3(this.x+v,this.y+v,this.z+v);}"
        "return new Vec3(this.x+v.x,this.y+v.y,v instanceof Vec2?this.z:this.z+v.z);}"
        "subtract(v){if(typeof v==='number'){return new Vec3(this.x-v,this.y-v,this.z-v);}"
        "return new Vec3(this.x-v.x,this.y-v.y,v instanceof Vec2?this.z:this.z-v.z);}"
        "multiply(v){if(typeof v==='number'){return new Vec3(this.x*v,this.y*v,this.z*v);}"
        "return new Vec3(this.x*v.x,this.y*v.y,v instanceof Vec2?this.z:this.z*v.z);}"
        "divide(v){if(typeof v==='number'){return new Vec3(this.x/v,this.y/v,this.z/v);}"
        "return new Vec3(this.x/v.x,this.y/v.y,v instanceof Vec2?this.z:this.z/v.z);}"
        "cross(v){return new Vec3(this.y*v.z-this.z*v.y,"
        "this.z*v.x-this.x*v.z,this.x*v.y-this.y*v.x);}"
        "reflect(normal){const factor=2*(this.x*normal.x+this.y*normal.y+this.z*normal.z);"
        "return new Vec3(this.x-factor*normal.x,this.y-factor*normal.y,this.z-factor*normal.z);}"
        "mix(v,a){const t=typeof a==='number'?{x:a,y:a,z:a}:a;"
        "return new Vec3(this.x+(v.x-this.x)*t.x,this.y+(v.y-this.y)*t.y,this.z+(v.z-this.z)*t.z);}"
        "isFinite(){return Number.isFinite(this.x)&&Number.isFinite(this.y)&&Number.isFinite(this.z);}"
        "toString(){return `${this.x} ${this.y} ${this.z}`;}"
        "}"
        "class Mat4 {"
        "constructor(m){this.m=Array.isArray(m)&&m.length===16?m.slice():[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1];}"
        "static identity(){return new Mat4();}"
        "static fromTranslation(v){const r=new Mat4();r.m[12]=Number(v.x);r.m[13]=Number(v.y);r.m[14]=Number(v.z||0);return r;}"
        "translation(v){if(v===undefined)return new Vec3(this.m[12],this.m[13],this.m[14]);this.m[12]=Number(v.x);this.m[13]=Number(v.y);this.m[14]=Number(v.z||0);return this;}"
        "transformDirection(v){const a=this.m;return new Vec3(a[0]*v.x+a[4]*v.y+a[8]*v.z,a[1]*v.x+a[5]*v.y+a[9]*v.z,a[2]*v.x+a[6]*v.y+a[10]*v.z);}"
        "transformPoint(v){const p=this.transformDirection(v);return new Vec3(p.x+this.m[12],p.y+this.m[13],p.z+this.m[14]);}"
        "copy(){return new Mat4(this.m);}"
        "toString(){return this.m.join(' ');}"
        "}"
        "function createScriptProperties(){"
        "const values=Object.create(null);"
        "const add=d=>{if(!d||typeof d.name!=='string'||d.name.length===0)throw new TypeError('invalid script property');values[d.name]=d.value;return builder;};"
        "const builder={addSlider:add,addCheckbox:add,addText:add,addColor:add,addCombo:add,finish:()=>values};"
        "return builder;"
        "}"
        "const sameValue=Object.is,hasOwn=Object.hasOwn,keys=Object.keys,isArray=Array.isArray;"
        "function equalPropertyInput(value,previous){"
        "if(sameValue(value,previous))return true;"
        "if(value===null||previous===null||typeof value!=='object'||typeof previous!=='object'"
        "||isArray(value)!==isArray(previous))return false;"
        "const fields=keys(value);"
        "if(fields.length!==keys(previous).length)return false;"
        "for(let i=0;i<fields.length;i++){const key=fields[i];"
        "if(!hasOwn(previous,key)||!equalPropertyInput(value[key],previous[key]))return false;}"
        "return true;"
        "}"
        "function assignScriptProperties(target,source,previous){"
        "for(const key of keys(source)){const next=source[key];"
        "if(previous&&hasOwn(previous,key)&&equalPropertyInput(next,previous[key]))continue;"
        "target[key]=target[key] instanceof Vec2?new Vec2(next):"
        "target[key] instanceof Vec3?new Vec3(next):next;}}"
        "function deepFreeze(value){if(value&&typeof value==='object'){Object.getOwnPropertyNames(value).forEach(k=>deepFreeze(value[k]));Object.freeze(value);}return value;}"
        "const console={log(...args){},error(...args){}};"
        "const MediaPlaybackEvent=Object.freeze({PLAYBACK_STOPPED:0,PLAYBACK_PLAYING:1,PLAYBACK_PAUSED:2});"
        "function createDate(wallTime){"
        "const NativeDate=Date,nativeNow=NativeDate.now;"
        "const constructDate=Reflect.construct,formatDate=Reflect.apply,dateString=NativeDate.prototype.toString;"
        "const now=()=>wallTime()??nativeNow();"
        "NativeDate.now=function now(){return wallTime()??nativeNow();};"
        "const SceneDate=new Proxy(NativeDate,{"
        "construct(target,args,newTarget){return constructDate(target,args.length?args:[now()],newTarget);},"
        "apply(target){return formatDate(dateString,new target(now()),[]);}});"
        "Object.defineProperty(NativeDate.prototype,'constructor',{value:SceneDate,writable:true,configurable:true});"
        "return SceneDate;}"
        "return {Vec2,Vec3,Mat4,createScriptProperties,assignScriptProperties,deepFreeze,console,MediaPlaybackEvent,createDate};"
        "})()";
    JSContext *context = domain->context;
    JSValue host = JS_Eval(
        context,
        source,
        sizeof(source) - 1,
        "scene-value-host.js",
        JS_EVAL_TYPE_GLOBAL
    );
    if (JS_IsException(host)) {
        JS_FreeValue(context, host);
        return false;
    }
    JSValue vec2 = JS_GetPropertyStr(context, host, "Vec2");
    JSValue vec3 = JS_GetPropertyStr(context, host, "Vec3");
    JSValue mat4 = JS_GetPropertyStr(context, host, "Mat4");
    JSValue builder = JS_GetPropertyStr(context, host, "createScriptProperties");
    JSValue media_playback = JS_GetPropertyStr(
        context, host, "MediaPlaybackEvent"
    );
    JSValue console = JS_GetPropertyStr(context, host, "console");
    domain->script_property_assigner = JS_GetPropertyStr(
        context, host, "assignScriptProperties"
    );
    domain->deep_freeze = JS_GetPropertyStr(context, host, "deepFreeze");
    JSValue date_factory = JS_GetPropertyStr(context, host, "createDate");
    JSValue wall_time = JS_NewCFunction(context, frame_wall_time, "frameWallTime", 0);
    JSValue date = JS_Call(context, date_factory, JS_UNDEFINED, 1, &wall_time);
    JS_FreeValue(context, date_factory);
    JS_FreeValue(context, wall_time);
    JS_FreeValue(context, host);
    if (!JS_IsFunction(context, vec2) || !JS_IsFunction(context, vec3) ||
        !JS_IsFunction(context, mat4) ||
        !JS_IsFunction(context, builder) ||
        !JS_IsObject(media_playback) || !JS_IsObject(console) ||
        !JS_IsFunction(context, domain->script_property_assigner) ||
        !JS_IsFunction(context, domain->deep_freeze) || !JS_IsFunction(context, date)) {
        JS_FreeValue(context, date);
        JS_FreeValue(context, vec2);
        JS_FreeValue(context, vec3);
        JS_FreeValue(context, mat4);
        JS_FreeValue(context, builder);
        JS_FreeValue(context, media_playback);
        JS_FreeValue(context, console);
        JS_FreeValue(context, domain->script_property_assigner);
        JS_FreeValue(context, domain->deep_freeze);
        domain->script_property_assigner = JS_UNDEFINED;
        domain->deep_freeze = JS_UNDEFINED;
        return false;
    }
    domain->vec2_constructor = JS_DupValue(context, vec2);
    domain->vec3_constructor = JS_DupValue(context, vec3);
    domain->mat4_constructor = JS_DupValue(context, mat4);
    JSValue global = JS_GetGlobalObject(context);
    int date_result = JS_DefinePropertyValueStr(context, global, "Date", date,
                                               JS_PROP_WRITABLE | JS_PROP_CONFIGURABLE);
    JSAtom properties_atom = JS_NewAtom(context, "scriptProperties");
    int properties_result = JS_DefinePropertyGetSet(context, global, properties_atom,
        JS_NewCFunction(context, implicit_script_properties, "get scriptProperties", 0),
        JS_UNDEFINED, 0);
    JS_FreeAtom(context, properties_atom);
    const int read_only = JS_PROP_ENUMERABLE;
    int vec2_result = JS_DefinePropertyValueStr(
        context, global, "Vec2", vec2, read_only
    );
    int vec3_result = JS_DefinePropertyValueStr(
        context, global, "Vec3", vec3, read_only
    );
    int mat4_result = JS_DefinePropertyValueStr(
        context, global, "Mat4", mat4, read_only
    );
    int builder_result = JS_DefinePropertyValueStr(
        context,
        global,
        "createScriptProperties",
        builder,
        read_only
    );
    int media_playback_result = JS_DefinePropertyValueStr(
        context,
        global,
        "MediaPlaybackEvent",
        media_playback,
        read_only
    );
    int print_result = JS_DefinePropertyValueStr(
        context, global, "print", JS_GetPropertyStr(context, console, "log"),
        JS_PROP_WRITABLE | JS_PROP_CONFIGURABLE
    );
    int console_result = JS_DefinePropertyValueStr(
        context,
        global,
        "console",
        console,
        JS_PROP_ENUMERABLE | JS_PROP_WRITABLE
    );
    JSValue shared = JS_NewObject(context);
    JSValue shared_get = JS_NewCFunction(
        context, shared_getter, "get shared", 0
    );
    JSValue shared_set = JS_NewCFunction(
        context, shared_setter, "set shared", 1
    );
    JSAtom shared_atom = JS_NewAtom(context, "shared");
    int shared_result = -1;
    if (!JS_IsException(shared) && !JS_IsException(shared_get) &&
        !JS_IsException(shared_set) && shared_atom != JS_ATOM_NULL) {
        domain->shared_value = shared;
        shared = JS_UNDEFINED;
        shared_result = JS_DefinePropertyGetSet(
            context,
            global,
            shared_atom,
            shared_get,
            shared_set,
            JS_PROP_ENUMERABLE
        );
        shared_get = JS_UNDEFINED;
        shared_set = JS_UNDEFINED;
    }
    JS_FreeAtom(context, shared_atom);
    JS_FreeValue(context, shared);
    JS_FreeValue(context, shared_get);
    JS_FreeValue(context, shared_set);
    JS_FreeValue(context, global);
    return vec2_result >= 0 && vec3_result >= 0 && mat4_result >= 0 && builder_result >= 0
        && media_playback_result >= 0 && print_result >= 0 && console_result >= 0
        && shared_result >= 0 && date_result >= 0 && properties_result >= 0;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_scalar(
    MWXSceneQuickJSOwner *owner, uint64_t expected_generation, double input,
    const MWXSceneQuickJSFrameInput *frame, double *output,
    char *diagnostic, size_t diagnostic_capacity
) {
    return mwx_scene_quickjs_owner_update_scalar_with_user_properties(
        owner, expected_generation, input, frame, NULL, 0, output,
        diagnostic, diagnostic_capacity
    );
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_scalar_with_user_properties(
    MWXSceneQuickJSOwner *owner, uint64_t expected_generation, double input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json, size_t user_properties_length,
    double *output, char *diagnostic, size_t diagnostic_capacity
) {
    return mwx_scene_quickjs_owner_update_primitive_with_properties(
        owner, expected_generation, input, 0, frame,
        NULL, 0,
        user_properties_json, user_properties_length, output,
        diagnostic, diagnostic_capacity
    );
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_bool_with_properties(
    MWXSceneQuickJSOwner *owner, uint64_t expected_generation, uint32_t input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json, size_t script_properties_length,
    const char *user_properties_json, size_t user_properties_length,
    uint32_t *output, char *diagnostic, size_t diagnostic_capacity
) {
    if (owner == NULL || !owner->value_only || input > 1 || output == NULL) {
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    double primitive_output = 0;
    MWXSceneQuickJSResult result =
        mwx_scene_quickjs_owner_update_primitive_with_properties(
            owner, expected_generation, input, 1, frame,
            script_properties_json, script_properties_length,
            user_properties_json, user_properties_length, &primitive_output,
            diagnostic, diagnostic_capacity
        );
    if (result == MWX_SCENE_QUICKJS_OK) *output = primitive_output != 0;
    return result;
}

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_effectful_bool_with_properties(
    MWXSceneQuickJSOwner *owner, uint64_t expected_generation, uint32_t input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json, size_t script_properties_length,
    const char *user_properties_json, size_t user_properties_length,
    uint32_t *output, char *diagnostic, size_t diagnostic_capacity
) {
    if (owner == NULL || owner->value_only || !owner->effectful_boolean ||
        input > 1 || output == NULL) {
        return MWX_SCENE_QUICKJS_INVALID_ARGUMENT;
    }
    double primitive_output = 0;
    MWXSceneQuickJSResult result =
        mwx_scene_quickjs_owner_update_primitive_with_properties(
            owner, expected_generation, input, 1, frame,
            script_properties_json, script_properties_length,
            user_properties_json, user_properties_length, &primitive_output,
            diagnostic, diagnostic_capacity
        );
    if (result == MWX_SCENE_QUICKJS_OK) *output = primitive_output != 0;
    return result;
}
