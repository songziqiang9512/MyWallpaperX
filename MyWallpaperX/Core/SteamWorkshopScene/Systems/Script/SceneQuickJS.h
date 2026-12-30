#ifndef MWX_SCENE_QUICKJS_H
#define MWX_SCENE_QUICKJS_H

#include "SceneQuickJSHostTypes.h"
#include "SceneQuickJSUserShortcutHost.h"

// Authored and dynamic records share the domain's stable slot catalog.
#define MWX_SCENE_QUICKJS_MAX_LAYERS 4096
#define MWX_SCENE_QUICKJS_MAX_LAYER_ASSET_PATH 1024

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_puppet_animation(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, uint32_t authored_index,
    int64_t animation_layer_id, uint32_t has_animation_layer_id,
    char *diagnostic, size_t diagnostic_capacity);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_publish_puppet_animations(
    MWXSceneQuickJSDomain *domain,
    const MWXSceneQuickJSPuppetAnimationSnapshot *snapshots, size_t count,
    char *diagnostic, size_t diagnostic_capacity);
void mwx_scene_quickjs_domain_bind_puppet_animation_sources(MWXSceneQuickJSDomain *,
    MWXSceneQuickJSPuppetAnimationSourceLookup, void *);
size_t mwx_scene_quickjs_owner_puppet_animation_registration_count(const MWXSceneQuickJSOwner *owner);
size_t mwx_scene_quickjs_domain_animation_owner_count(const MWXSceneQuickJSDomain *domain);
size_t mwx_scene_quickjs_owner_puppet_animation_command_count(const MWXSceneQuickJSOwner *owner);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_puppet_animation_command_at(
    const MWXSceneQuickJSOwner *owner, size_t index,
    MWXSceneQuickJSPuppetAnimationCommand *command,
    char *diagnostic, size_t diagnostic_capacity);
bool mwx_scene_quickjs_owner_has_pending_puppet_animation_end(const MWXSceneQuickJSOwner *owner);
uint32_t mwx_scene_quickjs_owner_animation_event_export(const MWXSceneQuickJSOwner *owner);
void mwx_scene_quickjs_owner_configure_animation_events(MWXSceneQuickJSOwner *owner, uint32_t exported);
bool mwx_scene_quickjs_owner_has_pending_animation_events(const MWXSceneQuickJSOwner *owner);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_publish_animation_events(
    MWXSceneQuickJSDomain *domain, const MWXSceneQuickJSAnimationEvent *events,
    size_t count, char *diagnostic, size_t diagnostic_capacity);

void mwx_scene_quickjs_domain_begin_particle_frame(MWXSceneQuickJSDomain *domain,
    MWXSceneQuickJSParticleEmission callback, MWXSceneQuickJSParticleBoundary boundary,
    void *opaque, uint64_t work, size_t bytes);
void mwx_scene_quickjs_domain_end_particle_frame(MWXSceneQuickJSDomain *domain);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_particle_charge(
    MWXSceneQuickJSDomain *domain, uint64_t work, size_t bytes);
void mwx_scene_quickjs_domain_particle_release(MWXSceneQuickJSDomain *domain, size_t bytes);
typedef struct MWXSceneQuickJSParticleTransform {
    double origin[3], scale[3], angles[3];
} MWXSceneQuickJSParticleTransform;
// The Swift offset is advisory. Native record identity remains authoritative.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_transform(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, uint32_t slot_hint,
    MWXSceneQuickJSParticleTransform *output);
size_t mwx_scene_quickjs_domain_particle_reserved(const MWXSceneQuickJSDomain *domain);
uint64_t mwx_scene_quickjs_domain_particle_work(const MWXSceneQuickJSDomain *domain);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_particle_playback(
    MWXSceneQuickJSDomain *domain, uint32_t layer_index,
    MWXSceneQuickJSParticlePlaybackState state, char *diagnostic, size_t diagnostic_capacity);
// The instance projection is independent of playback-command admission.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_particle_instance(
    MWXSceneQuickJSDomain *domain, uint32_t layer_index, uint32_t available,
    MWXSceneQuickJSParticleValues particle, char *diagnostic, size_t diagnostic_capacity);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_instance_alpha(
    MWXSceneQuickJSOwner *owner, int64_t layer_id, double *alpha);
size_t mwx_scene_quickjs_owner_particle_playback_command_count(const MWXSceneQuickJSOwner *owner);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_particle_playback_command_at(
    const MWXSceneQuickJSOwner *owner, size_t requested,
    MWXSceneQuickJSParticlePlaybackCommand *command, char *diagnostic, size_t diagnostic_capacity);
MWXSceneQuickJSDomain *mwx_scene_quickjs_domain_create(
    size_t heap_limit,
    size_t stack_limit,
    uint64_t interrupt_budget,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_storage(
    MWXSceneQuickJSDomain *domain,
    MWXSceneQuickJSStorageRead read_callback,
    void *opaque,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_storage_screen_identity(
    MWXSceneQuickJSDomain *domain,
    const char *identity,
    size_t identity_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_domain_destroy(MWXSceneQuickJSDomain *domain);

/* Exclusive handoff only: the previous thread must no longer use the domain. */
void mwx_scene_quickjs_domain_adopt_current_thread(MWXSceneQuickJSDomain *domain);

void mwx_scene_quickjs_domain_set_cancellation_check(
    MWXSceneQuickJSDomain *domain,
    MWXSceneQuickJSCancellationCheck cancellation_check,
    void *opaque
);

void mwx_scene_quickjs_domain_reset_budget(
    MWXSceneQuickJSDomain *domain,
    uint64_t interrupt_budget
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_layer_catalog(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_count,
    uint32_t defaults_to_perspective,
    char *diagnostic,
    size_t diagnostic_capacity
);

typedef void (*MWXSceneQuickJSAssetRegistrationObserver)(void *opaque, const char *path, size_t length);
void mwx_scene_quickjs_domain_observe_asset_registrations(
    MWXSceneQuickJSDomain *domain, MWXSceneQuickJSAssetRegistrationObserver observer, void *opaque
);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_asset_path_normalizer(
    MWXSceneQuickJSDomain *domain, MWXSceneQuickJSAssetPathNormalizer normalizer
);

/* Copied launch resource-layer metadata, including empty composition.
 * Despite the legacy ABI name, this catalog neither loads nor publishes textures. */
MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_dynamic_image_catalog(
    MWXSceneQuickJSDomain *domain, uint32_t count,
    const MWXSceneQuickJSDynamicImageDescriptor *descriptors,
    char *diagnostic, size_t diagnostic_capacity
);

/* Prepared authored identity mapping, local to one owner. No namespace parsing.
 * The trusted host key may expand in UTF-8 during its identity conversion;
 * canonical model paths retain the original authored-path validation bound. */
MWXSceneQuickJSResult mwx_scene_quickjs_owner_add_dynamic_image_alias(
    MWXSceneQuickJSOwner *owner,
    const char *authored_path, size_t authored_path_length,
    const char *model_path, size_t model_path_length,
    char *diagnostic, size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_layer_descriptor(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    int64_t layer_id,
    uint32_t has_parent,
    int64_t parent_id,
    const char *name,
    size_t name_length,
    const double origin[3],
    const double size[2],
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Preparation-only immutable authored configuration; returned copies never alias it.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_layer_initial_configuration(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    const char *json,
    size_t json_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_layer_runtime_descriptor(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    int64_t layer_id,
    uint32_t has_parent,
    int64_t parent_id,
    const char *name,
    size_t name_length,
    const double origin[3],
    const double size[2],
    const double scale[3],
    const double angles[3],
    uint32_t visible,
    double alpha,
    const char *text,
    size_t text_length,
    const char *font,
    size_t font_length,
    double point_size,
    const double color[3],
    char *diagnostic,
    size_t diagnostic_capacity
);

enum { MWX_SCENE_QUICKJS_LAYER_CAPABILITY_TEXT = 1,
       MWX_SCENE_QUICKJS_LAYER_CAPABILITY_IMAGE_FONT = 2 };

MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_layer_mutation_capabilities(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    uint32_t capabilities,
    uint32_t image_alignment,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_runtime_fields(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    const double scale[3],
    const double angles[3],
    uint32_t destroyed,
    uint32_t visible,
    uint32_t solid,
    uint32_t perspective,
    double alpha,
    const char *text,
    size_t text_length,
    const char *font,
    size_t font_length,
    double point_size,
    const double color[3],
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Marks one layer's previously committed runtime fields as unchanged for the
/// current snapshot transaction.  The transaction still requires an explicit
/// mark for every configured layer, but callers do not need to rebuild the
/// typed Swift/C payload for layers with no dynamic owner.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_reuse_layer_runtime_fields(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Updates only a script-published image alignment in the staged snapshot.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_stage_layer_image_alignment(
    MWXSceneQuickJSDomain *domain, uint32_t layer_index, uint32_t image_alignment
);

/// Copies a renderer-resolved column-major world matrix into the snapshot;
/// coordinate math stays in Swift world-frame resolvers.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_world_transform(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    const double world_transform[16],
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Optionally clear all authored layer bindings before restaging actual consumers.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_stage_video_observations(
    MWXSceneQuickJSDomain *domain,
    const MWXSceneQuickJSVideoObservation *observations,
    uint32_t count, uint32_t replace_authored_bindings,
    char *diagnostic,
    size_t diagnostic_capacity
);

/// UINT32_MAX withdraws a consumer binding. Indices refer to the observation
/// table published in this same layer snapshot transaction.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_video_source(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    uint32_t source_index,
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Bind a prepared video template before its first script callback. The
/// renderer owns this launch-stable Source index; the catalog owns eligibility.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_prepared_video_source(
    MWXSceneQuickJSDomain *domain,
    const char *model_path,
    size_t model_path_length,
    uint32_t source_index,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_sound_fields(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    uint32_t available,
    uint32_t is_playing,
    uint32_t has_volume,
    double volume,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_texture_animation_fields(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    uint32_t available,
    uint32_t frame_count,
    double duration,
    double rate,
    double current_frame,
    uint32_t is_playing,
    double shared_rate,
    double shared_current_frame,
    uint32_t shared_is_playing,
    char *diagnostic,
    size_t diagnostic_capacity
);

/* Pending topology is independent of the owner's property DTO buffer. */
uint64_t mwx_scene_quickjs_owner_pending_layer_topology_identity(MWXSceneQuickJSOwner *owner);
uint32_t mwx_scene_quickjs_domain_has_pending_layer_topology(MWXSceneQuickJSDomain *domain);
/* Pure projection of the original journal. Callback must be inactive; authored
 * tombstone slots remain until the host's common retirement boundary. */
MWXSceneQuickJSResult mwx_scene_quickjs_domain_project_pending_layer_order(
    MWXSceneQuickJSDomain *domain,
    const uint64_t *accepted_owner_ids, uint32_t accepted_owner_count,
    int64_t *layer_ids, uint32_t capacity, uint32_t *count
);

size_t mwx_scene_quickjs_owner_layer_mutation_count(
    const MWXSceneQuickJSOwner *owner
);
size_t mwx_scene_quickjs_owner_puppet_bone_mutation_count(
    MWXSceneQuickJSOwner *owner
);
/* The constraint anchor's public world uses its query local and actual parent. */
#define MWX_SCENE_QUICKJS_MAX_PUPPET_BONE_MUTATIONS 4096
typedef struct MWXSceneQuickJSRig MWXSceneQuickJSRig;
MWXSceneQuickJSRig *mwx_scene_quickjs_rig(MWXSceneQuickJSDomain *domain, int64_t layer_id,
    uint32_t count, const double *locals);
void mwx_scene_quickjs_rig_name(MWXSceneQuickJSRig *rig, uint32_t index, const char *name);
void mwx_scene_quickjs_rig_pose(MWXSceneQuickJSRig *rig, uint32_t count, const float *locals);
void mwx_scene_quickjs_rig_attachment(MWXSceneQuickJSRig *rig, const char *name, const float *matrix);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_puppet_bones(
    MWXSceneQuickJSOwner *owner,
    int64_t layer_id,
    uint32_t bone_count,
    const double *local_matrices,
    const double *render_local_matrices,
    int32_t query_world_anchor,
    const int32_t *parents,
    const double *layer_to_world,
    const uint8_t *impulse_unavailable,
    char *diagnostic,
    size_t diagnostic_capacity
);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_set_puppet_bone_name(
    MWXSceneQuickJSOwner *owner,
    uint32_t bone_index,
    const char *name,
    size_t name_length,
    char *diagnostic,
    size_t diagnostic_capacity
);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_puppet_bone_mutation_at(
    MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSPuppetBoneMutation *mutation,
    char *diagnostic,
    size_t diagnostic_capacity
);

// Layer mutations remain visible to subsequent callbacks in the same frame.
// The host commits or discards this owner-local transaction after Swift
// admission and surface submission decide whether the frame is safe to keep.
void mwx_scene_quickjs_owner_commit_layer_mutations(
    MWXSceneQuickJSOwner *owner
);

void mwx_scene_quickjs_owner_discard_layer_mutations(
    MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_add_model_material(
    MWXSceneQuickJSDomain *domain, const char *path
);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_layer_mutation_at(
    MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSLayerMutation *mutation,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_media_playback_command_count(
    const MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_media_playback_command_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSMediaPlaybackCommand *command,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_texture_animation_command_count(
    const MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_texture_animation_command_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSTextureAnimationCommand *command,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_camera_command_count(const MWXSceneQuickJSOwner *owner);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_camera_command_at(
    const MWXSceneQuickJSOwner *owner, size_t index, MWXSceneQuickJSCameraCommand *command,
    char *diagnostic, size_t diagnostic_capacity);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_camera_transforms(
    MWXSceneQuickJSDomain *domain, const double eye[3], const double center[3], const double up[3],
    double zoom, char *diagnostic, size_t diagnostic_capacity);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_begin_layer_snapshot(
    MWXSceneQuickJSDomain *domain,
    uint64_t generation,
    uint32_t defaults_to_perspective,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_set_layer_origin(
    MWXSceneQuickJSDomain *domain,
    uint32_t layer_index,
    const double origin[3],
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Sparse prepared dynamic text projection in the existing snapshot transaction.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_text_clone_value(
    MWXSceneQuickJSDomain *domain, int64_t layer_id, const char *text, size_t length,
    char *diagnostic, size_t diagnostic_capacity);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_commit_layer_snapshot(
    MWXSceneQuickJSDomain *domain,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_domain_abort_layer_snapshot(
    MWXSceneQuickJSDomain *domain
);

/// Restores the last layer snapshot that was committed before the host frame
/// outcome was known. Returns true when a committed candidate was restored.
bool mwx_scene_quickjs_domain_rollback_layer_snapshot(
    MWXSceneQuickJSDomain *domain
);

/// Drops the rollback copy after the host has accepted the frame submission.
void mwx_scene_quickjs_domain_finalize_layer_snapshot(
    MWXSceneQuickJSDomain *domain
);

MWXSceneQuickJSOwner *mwx_scene_quickjs_owner_create(
    MWXSceneQuickJSDomain *domain,
    const char *source,
    size_t source_length,
    uint64_t generation,
    char *diagnostic,
    size_t diagnostic_capacity
);


/// Prepared catalog text binding; 1=value, 2=user, 3=script. A script source
/// must use create_text_with_budget so its original compile can supply bytes.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_prepare_text_template(
    MWXSceneQuickJSDomain *domain, MWXSceneQuickJSOwner *source_owner,
    int64_t authored_layer_id, uint32_t binding_kind,
    const char *authored_seed, size_t seed_length,
    const char *current_input, size_t input_length,
    const char *script_properties_json, size_t properties_length,
    uint64_t *template_identity, char *diagnostic, size_t diagnostic_capacity);

/// NULL input with length zero marks current inputs unavailable without
/// retiring the prepared identity. NULL properties with zero length means none.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_refresh_text_template_inputs(
    MWXSceneQuickJSDomain *domain, uint64_t template_identity,
    const char *current_input, size_t input_length,
    const char *script_properties_json, size_t properties_length,
    char *diagnostic, size_t diagnostic_capacity);

/// Transfers one committed child to the original StringProgram. An empty queue
/// returns OK and *child=NULL. The caller now owns/destroys a non-NULL child.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_take_committed_text_clone(
    MWXSceneQuickJSDomain *domain, MWXSceneQuickJSOwner **child,
    uint64_t *template_identity, int64_t *dynamic_layer_id,
    uint64_t *creator_identity, char *diagnostic, size_t diagnostic_capacity);

MWXSceneQuickJSOwner *mwx_scene_quickjs_owner_create_text_with_budget(
    MWXSceneQuickJSDomain *domain, const char *source, size_t source_length,
    uint64_t generation, uint64_t interrupt_budget, MWXSceneQuickJSResult *result,
    char *diagnostic, size_t diagnostic_capacity);

MWXSceneQuickJSOwner *mwx_scene_quickjs_owner_create_with_budget(
    MWXSceneQuickJSDomain *domain,
    const char *source,
    size_t source_length,
    uint64_t generation,
    uint64_t interrupt_budget,
    MWXSceneQuickJSResult *result,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSOwner *mwx_scene_quickjs_owner_create_value_only_with_budget(
    MWXSceneQuickJSDomain *domain,
    const char *source,
    size_t source_length,
    uint64_t generation,
    uint64_t interrupt_budget,
    MWXSceneQuickJSResult *result,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSOwner *mwx_scene_quickjs_owner_create_effectful_bool_with_budget(
    MWXSceneQuickJSDomain *domain,
    const char *source,
    size_t source_length,
    uint64_t generation,
    uint64_t interrupt_budget,
    MWXSceneQuickJSResult *result,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_layer_identity(
    MWXSceneQuickJSOwner *owner,
    int64_t layer_id,
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Layer/text properties rebind `thisObject` to the layer; components retain
/// their property-object handle and its current-property animation accessor.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_set_property_object_scope(
    MWXSceneQuickJSOwner *owner,
    uint32_t property_object_is_layer,
    char *diagnostic,
    size_t diagnostic_capacity
);

/// Declares that this owner drives an effect's visibility. The property-object
/// handle then exposes a writable `visible` whose staged value the update
/// passthrough publishes for the frame. `seed_visible` is the getter's read
/// default before any staged write: the binding's authored `visible` seed.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_effect_visibility_target(
    MWXSceneQuickJSOwner *owner,
    int64_t layer_id,
    int64_t effect_index,
    bool seed_visible,
    char *diagnostic,
    size_t diagnostic_capacity
);

bool mwx_scene_quickjs_owner_has_staged_effect_visibility(
    const MWXSceneQuickJSOwner *owner
);

/// Defines the current-property animation accessor on the owner's own layer
/// handle. Only layer/text property owners may call this: for component
/// properties the current property belongs to the component, not the layer.
bool mwx_scene_quickjs_define_property_animation_accessor(
    MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_add_authored_layer_mutation_baseline(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    int64_t layer_id,
    uint32_t fields,
    const double origin[3],
    const double scale[3],
    const double angles[3],
    uint32_t visible,
    uint32_t solid,
    uint32_t perspective,
    uint32_t image_alignment,
    const char *text,
    size_t text_length,
    const char *font,
    size_t font_length,
    double alpha,
    MWXSceneQuickJSParticleValues particle,
    double volume,
    double point_size,
    const double color[3],
    uint32_t effect_count, const uint8_t *effect_visible,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_owner_clear_authored_layer_mutation_baselines(
    MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_has_function(
    MWXSceneQuickJSOwner *owner,
    const char *name,
    size_t name_length,
    uint32_t *available,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_audio_registration_count(
    const MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_refresh_audio_resolution(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    uint32_t resolution,
    const float *left,
    const float *right,
    size_t count,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_effect_catalog(
    MWXSceneQuickJSOwner *owner,
    uint32_t effect_count,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_set_effect_name(
    MWXSceneQuickJSOwner *owner,
    uint32_t effect_index,
    const char *name,
    size_t name_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

// Non-component targets use UINT32_MAX for both component ordinals.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_configure_animation_target(
    MWXSceneQuickJSOwner *owner,
    uint32_t available,
    uint32_t effect_index,
    uint32_t pass_index,
    uint32_t target_index,
    uint32_t playback_index,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_domain_bind_animation_rate_lookup(
    MWXSceneQuickJSDomain *, MWXSceneQuickJSAnimationRateLookup, void *);

// Configure once after authored layer descriptors and before callbacks. Names
// are 1...256 bytes; count is at most 4096. Invalid input publishes no catalog.
MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_named_animations(
    MWXSceneQuickJSDomain *domain,
    const MWXSceneQuickJSNamedAnimation *animations,
    size_t count,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_owner_destroy(MWXSceneQuickJSOwner *owner);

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
);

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
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_lifecycle_snapshot(
    MWXSceneQuickJSOwner *owner,
    MWXSceneQuickJSLifecycleSnapshot *snapshot
);

uint32_t mwx_scene_quickjs_owner_active_timer_count(
    MWXSceneQuickJSOwner *owner
);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_read_bound_scalar(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const char *property_name,
    size_t property_name_length,
    double *value,
    uint32_t *present,
    char *diagnostic,
    size_t diagnostic_capacity
);
// Effective initialization state in the current owner transaction.
bool mwx_scene_quickjs_owner_is_initialized(const MWXSceneQuickJSOwner *owner);
// Only the existing property-revision consumer may reopen this bounded fuse.
bool mwx_scene_quickjs_owner_can_retry_user_properties(MWXSceneQuickJSOwner *owner);
bool mwx_scene_quickjs_owner_retry_user_properties(MWXSceneQuickJSOwner *owner, uint64_t generation);

MWXSceneQuickJSTimerFrameSnapshot *mwx_scene_quickjs_owner_timer_snapshot(
    MWXSceneQuickJSOwner *owner
);
bool mwx_scene_quickjs_owner_timer_restore(
    MWXSceneQuickJSOwner *owner,
    MWXSceneQuickJSTimerFrameSnapshot *snapshot
);
void mwx_scene_quickjs_owner_timer_snapshot_destroy(
    MWXSceneQuickJSTimerFrameSnapshot *snapshot,
    MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_scalar(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    double input,
    const MWXSceneQuickJSFrameInput *frame,
    double *output,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_scalar_with_user_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    double input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    char *diagnostic,
    size_t diagnostic_capacity
);

// A property refresh evaluates this callback without advancing scheduled work
// or consuming ended events. Promise jobs still complete with the callback.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_primitive_with_properties_mode(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    double input,
    uint32_t boolean_value,
    uint32_t property_refresh,
    uint32_t returned_value_field,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    char *diagnostic,
    size_t diagnostic_capacity, uint32_t *event_value_produced
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_bool_with_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    uint32_t input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    uint32_t *output,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_effectful_bool_with_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    uint32_t input,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    uint32_t *output,
    char *diagnostic,
    size_t diagnostic_capacity
);

// Uses the configured layer owner and validated raw output of a successful vector value call.
MWXSceneQuickJSResult mwx_scene_quickjs_owner_record_transform_return(
    MWXSceneQuickJSOwner *, uint32_t field, double value[3], char *, size_t
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_vector(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const double *input,
    uint32_t dimensions,
    uint32_t authored_transform_field,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    char *diagnostic,
    size_t diagnostic_capacity, uint32_t *event_value_produced
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_initialize_primitive_with_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    double input,
    uint32_t boolean_value,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    uint32_t *did_initialize,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_initialize_primitive_with_properties_mode(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    double input,
    uint32_t boolean_value,
    uint32_t property_refresh,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    uint32_t *did_initialize,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_initialize_vector(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const double *input,
    uint32_t dimensions,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    double *output,
    uint32_t *did_initialize,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_update_string(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const char *input,
    size_t input_length,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    char *output,
    size_t output_capacity,
    size_t *output_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_initialize_string(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const char *input,
    size_t input_length,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    char *output,
    size_t output_capacity,
    size_t *output_length,
    uint32_t *did_initialize,
    char *diagnostic,
    size_t diagnostic_capacity
);

bool mwx_scene_quickjs_owner_has_screen_resize(const MWXSceneQuickJSOwner *owner);
void mwx_scene_quickjs_owner_take_model_mutations(
    const MWXSceneQuickJSOwner *owner, MWXSceneQuickJSModelMutationVisitor visitor, void *opaque
);
bool mwx_scene_quickjs_owner_needs_screen_resize(
    const MWXSceneQuickJSOwner *owner, double width, double height
);
MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_media_thumbnail(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSMediaThumbnailEvent *event,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_media_playback(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSMediaPlaybackEvent *event,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_media_timeline(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSMediaTimelineEvent *event,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_media_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const MWXSceneQuickJSMediaPropertiesEvent *event,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_user_properties(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    const char *changed_properties_json,
    size_t changed_properties_length,
    const char *script_properties_json,
    size_t script_properties_length,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_user_properties_mode(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    uint32_t property_refresh,
    const char *changed_properties_json,
    size_t changed_properties_length,
    const char *script_properties_json,
    size_t script_properties_length,
    const MWXSceneQuickJSFrameInput *frame,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_dispatch_cursor(
    MWXSceneQuickJSOwner *owner,
    uint64_t expected_generation,
    MWXSceneQuickJSCursorEventKind kind,
    const MWXSceneQuickJSCursorEvent *event,
    const MWXSceneQuickJSFrameInput *frame,
    const char *script_properties_json,
    size_t script_properties_length,
    const char *user_properties_json,
    size_t user_properties_length,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_material_function_count(
    const MWXSceneQuickJSOwner *owner
);

size_t mwx_scene_quickjs_owner_storage_mutation_count(
    const MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_storage_mutation_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSStorageMutation *mutation,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_owner_discard_storage_transaction(
    MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_material_function_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    uint32_t *effect_index,
    char *function_name,
    size_t function_name_capacity,
    char *diagnostic,
    size_t diagnostic_capacity
);

size_t mwx_scene_quickjs_owner_animation_command_count(
    const MWXSceneQuickJSOwner *owner
);

MWXSceneQuickJSResult mwx_scene_quickjs_owner_animation_command_at(
    const MWXSceneQuickJSOwner *owner,
    size_t index,
    MWXSceneQuickJSAnimationCommand *command,
    uint32_t *target_index, // UINT32_MAX means this owner's current property.
    double *frame, uint64_t *callback_epoch, uint32_t *ordinal,
    char *diagnostic,
    size_t diagnostic_capacity
);

void mwx_scene_quickjs_owner_invalidate(MWXSceneQuickJSOwner *owner);

MWXSceneQuickJSResult mwx_scene_quickjs_domain_configure_layer_effects(
    MWXSceneQuickJSDomain *, uint32_t, uint32_t, const char *const *, const uint8_t *);
MWXSceneQuickJSResult mwx_scene_quickjs_domain_update_layer_effects(
    MWXSceneQuickJSDomain *, uint32_t, uint32_t, const uint8_t *);

#endif
