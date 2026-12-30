#ifndef MWX_SCENE_QUICKJS_HOST_TYPES_H
#define MWX_SCENE_QUICKJS_HOST_TYPES_H

// Shared host ABI data contracts. Domain/owner entry points stay in SceneQuickJS.h.
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct MWXSceneQuickJSDomain MWXSceneQuickJSDomain;
typedef struct MWXSceneQuickJSOwner MWXSceneQuickJSOwner;
// Prepared Timeline target indices belong to the Swift Program. C copies only
// this immutable lookup metadata; it owns no playback state or clock.
typedef struct MWXSceneQuickJSNamedAnimation {
    uint32_t target_index;
    int64_t layer_id;
    const char *name;
    size_t name_length;
    uint32_t scene_only; // 1 excludes ILayer lookup; components require exact effect/pass.
    uint32_t effect_index, pass_index;
    uint32_t playback_index;
} MWXSceneQuickJSNamedAnimation;
typedef uint32_t (*MWXSceneQuickJSAnimationRateLookup)(void *, uint32_t, double *);
typedef struct MWXSceneQuickJSTimerFrameSnapshot
    MWXSceneQuickJSTimerFrameSnapshot;

typedef struct MWXSceneQuickJSCameraCommand {
    uint32_t mask; // eye=1, center=2, up=4, zoom=8; omitted fields are untouched.
    double eye[3], center[3], up[3], zoom;
    uint64_t callback_epoch;
    uint32_t ordinal;
} MWXSceneQuickJSCameraCommand;

typedef struct MWXSceneQuickJSPuppetAnimationIdentity {
    int64_t layer_id;
    uint32_t kind;
    uint32_t animation_layer_index;
    int64_t animation_layer_id;
    uint32_t has_animation_layer_id;
    uint64_t creation_epoch;
    uint32_t creation_ordinal;
} MWXSceneQuickJSPuppetAnimationIdentity;

typedef struct MWXSceneQuickJSPuppetAnimationSnapshot {
    MWXSceneQuickJSPuppetAnimationIdentity identity;
    int64_t animation_id;
    const char *name;
    double fps, frame_count, duration, current_frame, rate, blend;
    uint32_t is_playing, visible, supports_ended_callbacks, ended_failure;
    uint64_t ended_sequence;
} MWXSceneQuickJSPuppetAnimationSnapshot;

// Native source occurrence. Strings are borrowed during publication; the
// existing receiver owner retains any uncommitted payload.
typedef struct MWXSceneQuickJSAnimationEvent {
    uint32_t source_kind; // property=0, Puppet=1; only Puppet uses clip identity/sequence.
    int64_t layer_id, animation_layer_id;
    uint32_t animation_layer_index, has_animation_layer_id;
    uint64_t sequence;
    const char *name;
    double frame;
    uint32_t failure; // zero occurrence; 1...6 native source failure
} MWXSceneQuickJSAnimationEvent;

typedef struct MWXSceneQuickJSPuppetAnimationCommand {
    MWXSceneQuickJSPuppetAnimationIdentity identity;
    uint32_t action; // play/pause/stop/frame/rate/blend/visible/createSingle = 0...7
    double value;
    int64_t animation_id;
    uint64_t callback_epoch;
    uint32_t ordinal;
} MWXSceneQuickJSPuppetAnimationCommand;

typedef struct MWXSceneQuickJSPuppetAnimationSource {
    int64_t animation_id;
    double fps, frame_count, duration;
} MWXSceneQuickJSPuppetAnimationSource;

typedef uint32_t (*MWXSceneQuickJSPuppetAnimationSourceLookup)(
    void *opaque, int64_t layer_id, const char *name, size_t name_length, int64_t animation_id,
    MWXSceneQuickJSPuppetAnimationSource *source, char *source_name, size_t source_name_capacity);

typedef int (*MWXSceneQuickJSCancellationCheck)(void *opaque);
typedef enum MWXSceneQuickJSStorageReadResult {
    MWX_SCENE_QUICKJS_STORAGE_READ_ERROR = -1,
    MWX_SCENE_QUICKJS_STORAGE_READ_MISSING = 0,
    MWX_SCENE_QUICKJS_STORAGE_READ_FOUND = 1,
    MWX_SCENE_QUICKJS_STORAGE_READ_BUFFER_TOO_SMALL = 2
} MWXSceneQuickJSStorageReadResult;
// All input pointers are borrowed for the duration of this call. The callback
// must copy any bytes it retains and must report the required JSON byte count.
typedef MWXSceneQuickJSStorageReadResult (*MWXSceneQuickJSStorageRead)(
    void *opaque,
    MWXSceneQuickJSOwner *owner,
    const char *screen_identity,
    size_t screen_identity_length,
    uint32_t global_scope,
    const char *key,
    size_t key_length,
    char *json,
    size_t json_capacity,
    size_t *json_length
);

typedef enum MWXSceneQuickJSResult {
    MWX_SCENE_QUICKJS_OK = 0,
    MWX_SCENE_QUICKJS_INVALID_ARGUMENT = 1,
    MWX_SCENE_QUICKJS_COMPILE_ERROR = 2,
    MWX_SCENE_QUICKJS_EXCEPTION = 3,
    MWX_SCENE_QUICKJS_BUDGET_EXCEEDED = 4,
    MWX_SCENE_QUICKJS_MEMORY_EXCEEDED = 5,
    MWX_SCENE_QUICKJS_BAD_RETURN = 6,
    MWX_SCENE_QUICKJS_DISABLED = 7,
    MWX_SCENE_QUICKJS_STALE_OWNER = 8,
    MWX_SCENE_QUICKJS_MUTATION_OVERFLOW = 9,
    MWX_SCENE_QUICKJS_INIT_EXCEPTION = 10
} MWXSceneQuickJSResult;

typedef struct MWXSceneQuickJSMaterialFunctionMutation {
    uint32_t effect_index;
    const char *function_name;
} MWXSceneQuickJSMaterialFunctionMutation;

typedef enum MWXSceneQuickJSStorageMutationKind {
    MWX_SCENE_QUICKJS_STORAGE_SET = 1,
    MWX_SCENE_QUICKJS_STORAGE_DELETE = 2,
    MWX_SCENE_QUICKJS_STORAGE_CLEAR = 3
} MWXSceneQuickJSStorageMutationKind;

typedef struct MWXSceneQuickJSStorageMutation {
    uint32_t kind;
    uint32_t global_scope;
    const char *screen_identity;
    size_t screen_identity_length;
    const char *key;
    size_t key_length;
    const char *json;
    size_t json_length;
} MWXSceneQuickJSStorageMutation;
// Pointers returned in this DTO remain borrowed from the owner until its
// storage transaction is discarded or the owner is destroyed.

typedef enum MWXSceneQuickJSLayerMutationKind {
    MWX_SCENE_QUICKJS_LAYER_MUTATION_UPSERT = 1,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_DESTROY = 2
} MWXSceneQuickJSLayerMutationKind;

typedef struct {
    double alpha, rate, count, size, speed, lifetime, brightness;
    double colorn[3];
    double points[8][3];
} MWXSceneQuickJSParticleValues;

typedef enum MWXSceneQuickJSLayerMutationField {
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ORIGIN = 1u << 0,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_SCALE = 1u << 1,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ANGLES = 1u << 2,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_VISIBILITY = 1u << 3,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_TEXT = 1u << 4,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_FONT = 1u << 5,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ALPHA = 1u << 6,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_COLOR = 1u << 7,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_EFFECT_VISIBILITY = 1u << 8,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_SOLID = 1u << 9,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA = 1u << 10,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PERSPECTIVE = 1u << 11,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_POINT_SIZE = 1u << 12,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_CREATED = 1u << 13, /* read-only, this callback */
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_VOLUME = 1u << 14,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE = 1u << 15,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT = 1u << 16,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE = 1u << 17,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_IMAGE_ALIGNMENT = 1u << 18,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SPEED = 1u << 19,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_LIFETIME = 1u << 20,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_BRIGHTNESS = 1u << 21,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN = 1u << 22,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_EFFECT_PROPERTY = 1u << 23,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_POINTS = 0xff000000u,
    MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_INSTANCE =
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_POINTS |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_ALPHA |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_RATE |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COUNT |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SIZE |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_SPEED |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_LIFETIME |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_BRIGHTNESS |
        MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_PARTICLE_COLORN,
} MWXSceneQuickJSLayerMutationField;

typedef enum MWXSceneQuickJSImageAlignment {
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_UNAVAILABLE,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_CENTER,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_TOP,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_TOPRIGHT,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_RIGHT,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_BOTTOMRIGHT,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_BOTTOM,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_BOTTOMLEFT,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_LEFT,
    MWX_SCENE_QUICKJS_IMAGE_ALIGNMENT_TOPLEFT,
} MWXSceneQuickJSImageAlignment;

typedef struct MWXSceneQuickJSModelStreams {
    uint64_t identity, vertex_revision, index_revision;
    uint32_t vertex_stride, material_index;
    const float *vertices;
    const uint16_t *indices;
    size_t vertex_bytes, index_bytes;
} MWXSceneQuickJSModelStreams;

typedef struct {
    uint32_t effect_index;
    char name[128];
    double value;
} MWXSceneQuickJSEffectProperty;

typedef struct MWXSceneQuickJSLayerMutation {
    const MWXSceneQuickJSEffectProperty *effect_properties;
    uint32_t effect_property_count;
    uint32_t effect_count;
    const uint8_t *effect_visible; /* 0/1 writes, 2 untouched */
    uint32_t kind;
    uint32_t dynamic;
    uint32_t fields;
    int64_t layer_id;
    int32_t order_index;
    uint32_t visible;
    uint32_t solid;
    uint32_t perspective; /* dynamic: 2 retains the inherited camera policy */
    uint32_t image_alignment;
    uint32_t size_available; /* dynamic image creation geometry, read-only */
    double size[2];
    double alpha;
    MWXSceneQuickJSParticleValues particle;
    double volume;
    double origin[3];
    double scale[3];
    double angles[3];
    double color[3];
    double point_size;
    const char *text;
    const char *font;
    const char *asset_path;
    uint64_t text_template_identity; /* 0: ordinary String */
    MWXSceneQuickJSModelStreams model;
} MWXSceneQuickJSLayerMutation;

typedef void (*MWXSceneQuickJSModelMutationVisitor)(
    void *opaque, const MWXSceneQuickJSModelStreams *streams);

typedef enum MWXSceneQuickJSPuppetBoneMutationKind {
    MWX_SCENE_QUICKJS_PUPPET_BONE_MATRIX = 0,
    MWX_SCENE_QUICKJS_PUPPET_BONE_LINEAR_IMPULSE = 1
} MWXSceneQuickJSPuppetBoneMutationKind;

/// Ordered commands in the existing layer owner transaction. Matrices are
/// parent-relative, column-major; impulses retain their authored Vec3 values.
typedef struct MWXSceneQuickJSPuppetBoneMutation {
    int64_t layer_id;
    int16_t bone_index; /* dense zero-based index, at most 255 */
    uint16_t kind;
    uint32_t ordinal; /* order within the existing domain callback epoch */
    uint64_t callback_epoch;
    union {
        double matrix[16];
        double impulse[3];
    } payload;
} MWXSceneQuickJSPuppetBoneMutation;
// text/font/asset_path are borrowed from the owner/domain. Callers must copy
// them before the next layer-mutation begin/discard, snapshot replacement, or
// owner/domain destruction.

typedef enum MWXSceneQuickJSAnimationCommand {
    MWX_SCENE_QUICKJS_ANIMATION_PLAY = 1,
    MWX_SCENE_QUICKJS_ANIMATION_PAUSE = 2,
    MWX_SCENE_QUICKJS_ANIMATION_STOP = 3,
    MWX_SCENE_QUICKJS_ANIMATION_SET_FRAME = 4,
    MWX_SCENE_QUICKJS_ANIMATION_SET_RATE = 5
} MWXSceneQuickJSAnimationCommand;

typedef enum MWXSceneQuickJSMediaPlaybackCommandKind {
    MWX_SCENE_QUICKJS_MEDIA_PLAY = 1,
    MWX_SCENE_QUICKJS_MEDIA_PAUSE = 2,
    MWX_SCENE_QUICKJS_MEDIA_STOP = 3,
    MWX_SCENE_QUICKJS_MEDIA_SET_CURRENT_TIME = 4,
    MWX_SCENE_QUICKJS_MEDIA_SET_RATE = 5,
    MWX_SCENE_QUICKJS_MEDIA_SET_LOOP = 6
} MWXSceneQuickJSMediaPlaybackCommandKind;

typedef enum MWXSceneQuickJSMediaPlaybackDestination {
    MWX_SCENE_QUICKJS_MEDIA_VIDEO_TEXTURE = 0,
    MWX_SCENE_QUICKJS_MEDIA_SOUND_LAYER = 1
} MWXSceneQuickJSMediaPlaybackDestination;

typedef struct MWXSceneQuickJSMediaPlaybackCommand {
    uint32_t kind;
    uint32_t destination;
    int64_t layer_id;
    double number_value;
    uint32_t bool_value;
    uint32_t ordinal;
    uint64_t callback_epoch;
    uint64_t video_source_incarnation[2];
} MWXSceneQuickJSMediaPlaybackCommand;

// Prepared observations only; C owns no particle simulation or persistent intent.
typedef struct MWXSceneQuickJSParticlePlaybackState {
    uint32_t available, live, emission_pending, rearm_has_work, intent;
    uint64_t revision;
} MWXSceneQuickJSParticlePlaybackState;
typedef struct MWXSceneQuickJSParticlePlaybackCommand {
    int64_t layer_id;
    uint32_t action, ordinal, count;
    uint64_t callback_epoch;
    MWXSceneQuickJSParticlePlaybackState verified_projection;
} MWXSceneQuickJSParticlePlaybackCommand;
typedef MWXSceneQuickJSResult (*MWXSceneQuickJSParticleEmission)(
    void *opaque, MWXSceneQuickJSOwner *owner,
    const MWXSceneQuickJSParticlePlaybackCommand *command,
    MWXSceneQuickJSParticlePlaybackState *projection);
typedef void (*MWXSceneQuickJSParticleBoundary)(void *opaque, MWXSceneQuickJSOwner *owner, uint32_t discard);

typedef enum MWXSceneQuickJSTextureAnimationCommandKind {
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_PLAY = 1,
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_PAUSE = 2,
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_STOP = 3,
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_SET_FRAME = 4,
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_SET_RATE = 5,
    MWX_SCENE_QUICKJS_TEXTURE_ANIMATION_JOIN = 6
} MWXSceneQuickJSTextureAnimationCommandKind;

typedef struct MWXSceneQuickJSTextureAnimationCommand {
    // All Layer IDs are validated JavaScript-safe integers; store the captured
    // identity and action together rather than retaining a recyclable slot.
    uint32_t kind : 3;
    int64_t layer_id : 54;
    double number_value;
    uint64_t callback_epoch;
} MWXSceneQuickJSTextureAnimationCommand;

typedef struct MWXSceneQuickJSFrameInput {
    double time_of_day;
    double frame_time;
    double runtime;
    uint32_t has_surface_input;
    double canvas_width;
    double canvas_height;
    double screen_width;
    double screen_height;
    double cursor_world_x;
    double cursor_world_y;
    double cursor_world_z;
    double cursor_screen_x;
    double cursor_screen_y;
    uint32_t cursor_left_down;
    double wall_time_milliseconds;
    double resize_screen_width, resize_screen_height;
    double resize_canvas_width, resize_canvas_height;
} MWXSceneQuickJSFrameInput;

typedef struct MWXSceneQuickJSLifecycleSnapshot {
    uint32_t teardown_started;
    uint32_t destroy_callback_count;
    uint32_t active_timer_count;
    uint32_t pending_layer_mutation_count;
    uint32_t active_dynamic_layer_count;
    uint32_t has_job_residue;
    uint32_t callback_active;
} MWXSceneQuickJSLifecycleSnapshot;

typedef struct MWXSceneQuickJSMediaThumbnailEvent {
    uint32_t has_thumbnail;
    double primary_red;
    double primary_green;
    double primary_blue;
    double secondary_red;
    double secondary_green;
    double secondary_blue;
    double tertiary_red;
    double tertiary_green;
    double tertiary_blue;
    double text_red;
    double text_green;
    double text_blue;
    double high_contrast_red;
    double high_contrast_green;
    double high_contrast_blue;
} MWXSceneQuickJSMediaThumbnailEvent;

typedef struct MWXSceneQuickJSMediaPlaybackEvent {
    uint32_t state;
} MWXSceneQuickJSMediaPlaybackEvent;

typedef struct MWXSceneQuickJSMediaTimelineEvent {
    double position;
    double duration;
} MWXSceneQuickJSMediaTimelineEvent;

typedef struct MWXSceneQuickJSMediaPropertiesEvent {
    const char *title;
    size_t title_length;
    const char *artist;
    size_t artist_length;
    const char *sub_title;
    size_t sub_title_length;
    const char *album_title;
    size_t album_title_length;
    const char *album_artist;
    size_t album_artist_length;
    const char *genres;
    size_t genres_length;
    const char *content_type;
    size_t content_type_length;
} MWXSceneQuickJSMediaPropertiesEvent;

typedef enum MWXSceneQuickJSCursorEventKind {
    MWX_SCENE_QUICKJS_CURSOR_ENTER = 1,
    MWX_SCENE_QUICKJS_CURSOR_LEAVE = 2,
    MWX_SCENE_QUICKJS_CURSOR_DOWN = 3,
    MWX_SCENE_QUICKJS_CURSOR_UP = 4,
    MWX_SCENE_QUICKJS_CURSOR_CLICK = 5,
    MWX_SCENE_QUICKJS_CURSOR_MOVE = 6
} MWXSceneQuickJSCursorEventKind;

typedef struct MWXSceneQuickJSCursorEvent {
    double world_x;
    double world_y;
    double world_z;
    double local_x;
    double local_y;
    double local_z;
} MWXSceneQuickJSCursorEvent;

/* The host's existing identity rule. Installed once before any owner/catalog.
 * Returns an independently malloc-allocated UTF-8 key; C owns and frees it.
 * This pure function has no opaque state and must not call author JavaScript. */
typedef char *(*MWXSceneQuickJSAssetPathNormalizer)(const char *path, size_t length);

typedef enum MWXSceneQuickJSPreparedLayerKind {
    MWX_SCENE_QUICKJS_PREPARED_LAYER_IMAGE = 0,
    MWX_SCENE_QUICKJS_PREPARED_LAYER_PUPPET = 1,
    MWX_SCENE_QUICKJS_PREPARED_LAYER_COMPOSITION = 2
} MWXSceneQuickJSPreparedLayerKind;

typedef struct MWXSceneQuickJSDynamicImageDescriptor {
    const char *model_path;
    size_t model_path_length;
    double natural_size[2];
    uint32_t autosize;
    uint32_t resource_kind;
    uint32_t is_video;
} MWXSceneQuickJSDynamicImageDescriptor;

/// One renderer observation per ordinary Source, independent of its consumers.
typedef struct MWXSceneQuickJSVideoObservation {
    double duration, rate, current_time;
    uint64_t ended_generation;
    uint32_t loop, is_playing;
    uint32_t available;
    uint64_t source_incarnation[2];
} MWXSceneQuickJSVideoObservation;

#endif
