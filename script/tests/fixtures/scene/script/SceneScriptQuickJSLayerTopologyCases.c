#include "SceneScriptQuickJSFixture.h"
#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *watched_storage[4];
static size_t watched_reallocations, watched_frees;

void *mwx_fixture_storage_realloc(void *pointer, size_t size) {
    int matched = -1;
    for (int i = 0; i < 4; ++i)
        if (pointer != NULL && pointer == watched_storage[i]) matched = i;
    void *result = realloc(pointer, size);
    if (matched >= 0) {
        ++watched_reallocations;
        if (result != NULL) watched_storage[matched] = result;
    }
    return result;
}

void mwx_fixture_storage_free(void *pointer) {
    for (int i = 0; i < 4; ++i)
        if (pointer != NULL && pointer == watched_storage[i]) {
            ++watched_frees;
            watched_storage[i] = NULL;
        }
    free(pointer);
}

static size_t watch_layer_storage(MWXSceneQuickJSOwner *owner) {
    watched_storage[0] = owner->dynamic_layer_created_indices;
    watched_storage[1] = owner->dynamic_layer_value_baselines;
    watched_storage[2] = owner->authored_layer_mutations;
    watched_storage[3] = owner->authored_layer_mutation_baselines;
    watched_reallocations = watched_frees = 0;
    size_t count = 0;
    for (int i = 0; i < 4; ++i) count += watched_storage[i] != NULL;
    return count;
}

static void dynamic_storage_cases(MWXSceneScriptQuickJSFixture *fixture) {
    const double zero[3] = {0, 0, 0}, one[3] = {1, 1, 1}, size[2] = {5, 5};
    const char *source =
        "let peers=[],old;function build(){for(const p of peers)thisScene.destroyLayer(p);"
        "peers=[];for(let n=0;n<511;n++){const p=thisScene.createLayer({name:'tile'+n,text:'tile'});"
        "if(!p)throw Error('birth '+n);peers.push(p);}}"
        "export function init(){build();thisLayer.alpha=.25;}"
        "export function update(v){if(v<3){for(const p of peers)p.scale=new Vec3(v);"
        "thisLayer.alpha=v/10;}"
        "if(v===3||v===5){old=peers[0];build();thisLayer.alpha=.75;"
        "if(v===5)throw Error('throw after rebuild');}"
        "if(v===6)build();if(v===4){try{old.visible;return 0;}catch(e){return 1;}}return peers.length;}";
    for (int outcome = 0; outcome < 3; ++outcome) {
        MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
            32 * 1024 * 1024, 512 * 1024, 100000, fixture->diagnostic, sizeof(fixture->diagnostic));
        fixture->failures += mwx_fixture_check(domain != NULL, "storage domain", fixture->diagnostic);
        if (domain == NULL) continue;
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_catalog(
            domain, 1, 0, fixture->diagnostic, sizeof(fixture->diagnostic)) == MWX_SCENE_QUICKJS_OK,
            "one authored slot", fixture->diagnostic);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_runtime_descriptor(
            domain, 0, 17, 0, 0, "root", 4, zero, size, one, zero, 1, 1, "root", 4, "", 0, 32,
            one, fixture->diagnostic, sizeof(fixture->diagnostic)) == MWX_SCENE_QUICKJS_OK,
            "storage authored record", fixture->diagnostic);
        const char *idle_source = "export function update(v){return v;}";
        MWXSceneQuickJSOwner *idle = mwx_scene_quickjs_owner_create(domain,
            idle_source, strlen(idle_source), 900, fixture->diagnostic, sizeof(fixture->diagnostic));
        fixture->failures += mwx_fixture_check(idle != NULL, "empty owner", fixture->diagnostic);
        if (idle != NULL) {
            fixture->failures += mwx_fixture_check(watch_layer_storage(idle) == 0,
                "empty owner allocates no four journal payloads", fixture->diagnostic);
            memset(watched_storage, 0, sizeof(watched_storage));
            mwx_scene_quickjs_owner_destroy(idle);
        }
        MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(domain, source, strlen(source),
            901, fixture->diagnostic, sizeof(fixture->diagnostic));
        fixture->failures += mwx_fixture_check(owner != NULL, "511 writer compiles", fixture->diagnostic);
        if (owner == NULL) { mwx_scene_quickjs_domain_destroy(domain); continue; }
        fixture->failures += mwx_fixture_configure_owner_layer(owner, 17, "511 writer identity");
        int initial = mwx_fixture_update(owner, 901, 1, MWX_SCENE_QUICKJS_OK, 511,
            "init and update create 511 without intermediate commit");
        fixture->failures += initial;
        if (initial) { mwx_scene_quickjs_owner_destroy(owner); mwx_scene_quickjs_domain_destroy(domain); continue; }
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_layer_mutation_count(owner) == 512,
            "511 births plus authored value exported", fixture->diagnostic);
        mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        fixture->failures += mwx_fixture_update(owner, 901, 2, MWX_SCENE_QUICKJS_OK, 511,
            "writer grows dynamic value baseline on demand");
        mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_add_authored_layer_mutation_baseline(
            owner, 901, 17, MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ALPHA, zero, one, zero,
            1, 1, 0, 0, "", 0, "", 0, .2, (MWXSceneQuickJSParticleValues){1, 1, 1, 1, 1, 1, 1, {1,1,1}}, 0, 32, one, 0, NULL,
            fixture->diagnostic, sizeof(fixture->diagnostic)) == MWX_SCENE_QUICKJS_OK,
            "host publishes authored baseline through real ABI", fixture->diagnostic);
        fixture->failures += mwx_fixture_check(watch_layer_storage(owner) == 4,
            "one writer allocates the four used buffers", fixture->diagnostic);
        for (int repeat = 0; repeat < 4; ++repeat) {
            fixture->failures += mwx_fixture_update(owner, 901, 1 + repeat % 2, MWX_SCENE_QUICKJS_OK, 511,
                "same high-water writer callback");
            if (repeat % 2) mwx_scene_quickjs_owner_discard_layer_mutations(owner);
            else mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        }
        fixture->failures += mwx_fixture_check(watched_reallocations == 0,
            "warm commit and discard do not realloc journal buffers", fixture->diagnostic);
        memset(watched_storage, 0, sizeof(watched_storage));
        fixture->failures += mwx_fixture_update(owner, 901, outcome == 2 ? 5 : 3,
            outcome == 2 ? MWX_SCENE_QUICKJS_EXCEPTION : MWX_SCENE_QUICKJS_OK,
            outcome == 2 ? 0 : 511, "same callback destroy511 create511 and authored write");
        if (outcome != 2) {
            fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_layer_mutation_count(owner) == 1023,
                "rebuild exports 1023 distinct affected records", fixture->diagnostic);
            if (outcome == 1) mwx_scene_quickjs_owner_discard_layer_mutations(owner);
            else mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        }
        if (outcome == 0) {
            const uint32_t recycled = domain->free_dynamic_layer_head;
            fixture->failures += mwx_fixture_check(recycled != UINT32_MAX,
                "accepted destruction releases physical slots at frame barrier", fixture->diagnostic);
            fixture->failures += mwx_fixture_update(owner, 901, 6, MWX_SCENE_QUICKJS_OK, 511,
                "third generation reuses released physical slots");
            fixture->failures += mwx_fixture_check(recycled < domain->layer_count
                && domain->layers[recycled].configured && !domain->layers[recycled].destroyed,
                "free-list slot contains replacement generation", fixture->diagnostic);
            mwx_scene_quickjs_owner_commit_layer_mutations(owner);
            fixture->failures += mwx_fixture_update(owner, 901, 4, MWX_SCENE_QUICKJS_OK, 1,
                "retired handle stays stale after its physical slot is reused");
        }
        const char *observer_source = "export function update(){return thisScene.getLayerCount();}";
        MWXSceneQuickJSOwner *observer = mwx_scene_quickjs_owner_create(domain, observer_source,
            strlen(observer_source), 902, fixture->diagnostic, sizeof(fixture->diagnostic));
        fixture->failures += mwx_fixture_update(observer, 902, 0, MWX_SCENE_QUICKJS_OK, 512,
            "accepted rebuild or rejected callback preserves 512 live layers");
        mwx_scene_quickjs_owner_destroy(observer);
        size_t allocated = watch_layer_storage(owner);
        if (outcome == 0) {
            fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_remove_dynamic_layers(owner),
                "permanent teardown reaches existing lifecycle barrier", fixture->diagnostic);
            fixture->failures += mwx_fixture_check(watched_frees == allocated && watch_layer_storage(owner) == 0,
                "permanent teardown releases all allocated journal buffers", fixture->diagnostic);
        }
        allocated = watch_layer_storage(owner);
        mwx_scene_quickjs_owner_destroy(owner);
        fixture->failures += mwx_fixture_check(watched_frees == allocated,
            "owner destroy releases any retained journal buffers", fixture->diagnostic);
        memset(watched_storage, 0, sizeof(watched_storage));
        mwx_scene_quickjs_domain_destroy(domain);
    }
}

void mwx_fixture_dynamic_layer_creation_cases(MWXSceneScriptQuickJSFixture *fixture) {
    const char *dynamic_layer_source =
        "let shadow;"
        "export function init(value){"
        "shadow=thisScene.createLayer({text:'shadow',color:'0 0 0',alpha:1,"
        "pointsize:thisLayer.pointsize,font:thisLayer.font});"
        "shadow.origin=thisLayer.origin;shadow.scale=thisLayer.scale;"
        "thisScene.sortLayer(shadow,thisScene.getLayerIndex(thisLayer));"
        "shared.dynamicLayer=shadow;return value;}"
        "export function update(value){"
        "shadow.text='tick';shadow.angles=new Vec3(1,2,3);"
        "const listed=thisScene.enumerateLayers();"
        "if(listed.length!==3||listed[0].id!==17||"
        "listed[1].id!==shadow.id||listed[2].id!==42)"
        "throw new Error('dynamic render order');"
        "return thisScene.getLayerIndex(shadow)*100+thisScene.getLayerCount();}";
    fixture->dynamic_layer = mwx_scene_quickjs_owner_create(
        fixture->domain, dynamic_layer_source, strlen(dynamic_layer_source),
        40, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->dynamic_layer != NULL, "dynamic layer owner compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(fixture->dynamic_layer, 42, "dynamic layer owner identity");
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_layer, 40, 1, MWX_SCENE_QUICKJS_OK, 103,
        "dynamic layer create update"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->dynamic_layer) == 1,
        "dynamic layer mutation coalesced", ""
    );
    fixture->failures += mwx_fixture_layer_mutation(
        fixture->dynamic_layer, 0, MWX_SCENE_QUICKJS_LAYER_MUTATION_UPSERT,
        1, MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_TEXT |
            MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_CREATED,
        0, 1, "tick", "dynamic layer snapshot"
    );
    // The product host finalizes every owner after the surface barrier.  Keep
    // the direct C harness at that same boundary before the next owner may
    // perform topology work.
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->dynamic_layer);

    const char *dynamic_matrix_source =
        "export function update(value){"
        "const layer=thisScene.createLayer({text:'matrix'});"
        "layer.getTransformMatrix();return value;}";
    fixture->dynamic_matrix = mwx_scene_quickjs_owner_create(
        fixture->domain, dynamic_matrix_source, strlen(dynamic_matrix_source),
        69, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->dynamic_matrix, 42, "dynamic matrix owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_matrix, 69, 1, MWX_SCENE_QUICKJS_EXCEPTION, 0,
        "uncommitted dynamic layer has no guessed world matrix"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_layer, 40, 1, MWX_SCENE_QUICKJS_OK, 103,
        "dynamic layer handle persists"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->dynamic_layer) == 0,
        "unchanged dynamic layer setters are deduplicated", ""
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->dynamic_layer);

    const char *dynamic_image_configuration_source =
        "let image;export function init(value){image=thisScene.createLayer({"
        "image:'models/trail.json',origin:new Vec3(3,4,5),"
        "scale:new Vec3(6,7,8),color:new Vec3(0.1,0.2,0.3),"
        "alpha:0.4,visible:false});return value;}"
        "export function update(value){image.color=new Vec3(0.7,0.8,0.9);"
        "image.alpha=0.6;image.visible=true;return value;}";
    fixture->dynamic_image_configuration =
        mwx_scene_quickjs_owner_create(
            fixture->domain, dynamic_image_configuration_source,
            strlen(dynamic_image_configuration_source),
            61, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_image_configuration != NULL,
        "dynamic image configuration compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->dynamic_image_configuration, 17,
        "dynamic image configuration owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_image_configuration, 61, 1, MWX_SCENE_QUICKJS_OK, 1,
        "dynamic image configuration update"
    );
    MWXSceneQuickJSLayerMutation dynamic_image_configuration_mutation = {0};
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_at(
            fixture->dynamic_image_configuration, 0,
            &dynamic_image_configuration_mutation,
            fixture->diagnostic, sizeof(fixture->diagnostic)
        ) == MWX_SCENE_QUICKJS_OK &&
            strcmp(
                dynamic_image_configuration_mutation.asset_path,
                "models/trail.json"
            ) == 0 &&
            dynamic_image_configuration_mutation.origin[0] == 3 &&
            dynamic_image_configuration_mutation.origin[1] == 4 &&
            dynamic_image_configuration_mutation.origin[2] == 5 &&
            dynamic_image_configuration_mutation.scale[0] == 6 &&
            dynamic_image_configuration_mutation.scale[1] == 7 &&
            dynamic_image_configuration_mutation.scale[2] == 8 &&
            dynamic_image_configuration_mutation.color[0] == 0.7 &&
            dynamic_image_configuration_mutation.color[1] == 0.8 &&
            dynamic_image_configuration_mutation.color[2] == 0.9 &&
            dynamic_image_configuration_mutation.alpha == 0.6 &&
            dynamic_image_configuration_mutation.visible == 1,
        "dynamic image configuration fields published", fixture->diagnostic
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->dynamic_image_configuration);

    const char *destroyed_enumerated_source =
        "export function update(value){"
        "const created=thisScene.createLayer({text:'temporary'});"
        "const listed=thisScene.enumerateLayers();const saved=listed[listed.length-1];"
        "if(saved.id!==created.id)throw new Error('dynamic enumeration tail');"
        "thisScene.destroyLayer(created);"
        "let stale=false;try{saved.id;}catch(error){stale=true;}"
        "if(!stale)throw new Error('destroyed handle survived');"
        "stale=false;try{saved.scale=new Vec3(NaN);}catch(error){stale=true;}"
        "if(!stale)throw new Error('stale NaN write survived');return value;}";
    fixture->destroyed_enumerated = mwx_scene_quickjs_owner_create(
        fixture->domain, destroyed_enumerated_source, strlen(destroyed_enumerated_source),
        53, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->destroyed_enumerated != NULL, "destroyed enumeration compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->destroyed_enumerated, 17, "destroyed enumeration owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->destroyed_enumerated, 53, 1, MWX_SCENE_QUICKJS_OK, 1,
        "destroyed enumerated handle becomes stale"
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->destroyed_enumerated);

    fixture->dynamic_intruder = mwx_scene_quickjs_owner_create(
        fixture->domain,
        "export function update(value){const layer=thisScene.enumerateLayers()[1];"
        "let rejected=false;try{layer.text='intrusion';}catch(error){rejected=true;}"
        "if(!rejected)throw new Error('foreign dynamic write');"
        "rejected=false;try{layer.scale=new Vec3(NaN);}catch(error){rejected=true;}"
        "if(!rejected)throw new Error('foreign NaN write survived');"
        "rejected=false;try{thisScene.sortLayer(layer,0);}catch(error){rejected=error instanceof TypeError;}"
        "if(!rejected)throw new Error('foreign dynamic sort');"
        "return layer.text==='tick'?1:0;}",
        strlen(
            "export function update(value){const layer=thisScene.enumerateLayers()[1];"
            "let rejected=false;try{layer.text='intrusion';}catch(error){rejected=true;}"
            "if(!rejected)throw new Error('foreign dynamic write');"
        "rejected=false;try{layer.scale=new Vec3(NaN);}catch(error){rejected=true;}"
        "if(!rejected)throw new Error('foreign NaN write survived');"
        "rejected=false;try{thisScene.sortLayer(layer,0);}catch(error){rejected=error instanceof TypeError;}"
        "if(!rejected)throw new Error('foreign dynamic sort');"
            "return layer.text==='tick'?1:0;}"
        ),
        41, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->dynamic_intruder != NULL, "dynamic intruder compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(fixture->dynamic_intruder, 17, "dynamic intruder identity");
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_intruder, 41, 1, MWX_SCENE_QUICKJS_OK, 1,
        "cross-owner dynamic layer is readable but not writable"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_pending_layer_topology_identity(fixture->dynamic_intruder) == 0
            && mwx_scene_quickjs_owner_layer_mutation_count(fixture->dynamic_intruder) == 0,
        "foreign dynamic sort stages neither topology nor properties", ""
    );

}

void mwx_fixture_dynamic_layer_transaction_cases(MWXSceneScriptQuickJSFixture *fixture) {
    dynamic_storage_cases(fixture);
    const char *dynamic_budget_source =
        "export function update(value){let created=0;for(let i=0;i<65;i+=1)"
        "if(thisScene.createLayer({text:'x'}))created+=1;return created;}";
    fixture->dynamic_budget = mwx_scene_quickjs_owner_create(
        fixture->domain, dynamic_budget_source, strlen(dynamic_budget_source),
        42, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->dynamic_budget != NULL, "dynamic budget compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(fixture->dynamic_budget, 17, "dynamic budget identity");
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_budget, 42, 1, MWX_SCENE_QUICKJS_OK, 65,
        "dynamic layer creation crosses former owner cap"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->dynamic_budget) == 65,
        "every admitted dynamic layer has a mutation", fixture->diagnostic
    );
    // Discarding the bounded batch also exercises the provisional-create
    // tombstones and keeps later fixtures independent of these 65 records.
    mwx_scene_quickjs_owner_discard_layer_mutations(fixture->dynamic_budget);

    // One owner may consume the existing scene-wide capacity. A second owner
    // cannot bypass it, and every admitted value still participates in rollback.
    MWXSceneQuickJSDomain *capacity_domain = mwx_scene_quickjs_domain_create(
        128 * 1024 * 1024, 512 * 1024, 100000, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(capacity_domain != NULL, "capacity domain", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_layers(capacity_domain);
    mwx_scene_quickjs_domain_finalize_layer_snapshot(capacity_domain);
    const char *capacity_source =
        "let layers=[];export function update(v){"
        "if(v===1){for(let i=0;i<4097;i++){"
        "let x=thisScene.createLayer({text:'x',name:'wide'+i});"
        "if(x)layers.push(x);}thisLayer.alpha=.5;thisScene.getLayer(1).alpha=.25;return layers.length;}"
        "if(v===2){for(let x of layers)x.scale=new Vec3(2);return layers.length;}"
        "if(v===3){for(let x of layers)if(x.scale.x!==1)throw new Error('leak');"
        "return layers.length;}"
        "if(v===4){for(let i=0;i<128;i++)thisScene.destroyLayer(layers[i]);return 128;}"
        "return v;}";
    MWXSceneQuickJSOwner *capacity_owner = mwx_scene_quickjs_owner_create(
        capacity_domain, capacity_source, strlen(capacity_source),
        800, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(capacity_owner != NULL, "capacity owner", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(capacity_owner, 17, "capacity target");
    fixture->failures += mwx_fixture_update(capacity_owner, 800, 1, MWX_SCENE_QUICKJS_OK, 4094,
        "single owner can fill scene capacity and excess returns null");
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_layer_mutation_count(capacity_owner) == 4096,
        "all creations publish", fixture->diagnostic);
    mwx_scene_quickjs_owner_commit_layer_mutations(capacity_owner);
    const char *competitor_source =
        "export function update(v){let n=0;for(let i=0;i<v;i++)"
        "if(thisScene.createLayer({text:'other'}))n++;return n;}";
    MWXSceneQuickJSOwner *competitor = mwx_scene_quickjs_owner_create(
        capacity_domain, competitor_source, strlen(competitor_source),
        801, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(competitor != NULL, "competing owner", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(competitor, 42, "competing target");
    fixture->failures += mwx_fixture_update(competitor, 801, 1, MWX_SCENE_QUICKJS_OK, 0,
        "scene capacity applies across owners");
    mwx_scene_quickjs_owner_commit_layer_mutations(competitor);
    fixture->failures += mwx_fixture_update(capacity_owner, 800, 2, MWX_SCENE_QUICKJS_OK, 4094,
        "full-capacity values stage");
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_layer_mutation_count(capacity_owner) == 4094,
        "full-capacity values publish", fixture->diagnostic);
    mwx_scene_quickjs_owner_discard_layer_mutations(capacity_owner);
    fixture->failures += mwx_fixture_update(capacity_owner, 800, 3, MWX_SCENE_QUICKJS_OK, 4094,
        "discard restores every value above old owner cap");
    fixture->failures += mwx_fixture_update(capacity_owner, 800, 4, MWX_SCENE_QUICKJS_OK, 128,
        "destroy releases scene capacity");
    mwx_scene_quickjs_owner_commit_layer_mutations(capacity_owner);
    fixture->failures += mwx_fixture_update(competitor, 801, 129, MWX_SCENE_QUICKJS_OK, 128,
        "released capacity reusable but still bounded");
    mwx_scene_quickjs_owner_discard_layer_mutations(competitor);
    fixture->failures += mwx_fixture_update(competitor, 801, 129, MWX_SCENE_QUICKJS_OK, 128,
        "discarded creations release capacity for retry");
    mwx_scene_quickjs_owner_destroy(competitor);
    mwx_scene_quickjs_owner_destroy(capacity_owner);
    mwx_scene_quickjs_domain_destroy(capacity_domain);

    const char *dynamic_rollback_source =
        "let layer;"
        "export function init(value){layer=thisScene.createLayer({"
        "name:'rollback',text:'stable'});return value;}"
        "export function update(value){if(value===2){layer.text='leak';"
        "thisScene.sortLayer(layer,0);throw new Error('reject frame');}"
        "return value;}";
    fixture->dynamic_rollback = mwx_scene_quickjs_owner_create(
        fixture->domain, dynamic_rollback_source, strlen(dynamic_rollback_source),
        67, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_rollback != NULL, "dynamic rollback owner compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->dynamic_rollback, 17, "dynamic rollback owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback, 67, 1, MWX_SCENE_QUICKJS_OK, 1,
        "dynamic rollback baseline created"
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->dynamic_rollback);

    const char *dynamic_rollback_observer_source =
        "export function update(value){let marker=-1;"
        "for(const layer of thisScene.enumerateLayers())"
        "if(layer.name==='rollback')marker=layer.text==='stable'"
        "?thisScene.getLayerIndex(layer):-2;"
        "return thisScene.getLayerCount()*10+marker;}";
    fixture->dynamic_rollback_observer =
        mwx_scene_quickjs_owner_create(
            fixture->domain, dynamic_rollback_observer_source,
            strlen(dynamic_rollback_observer_source),
            68, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_rollback_observer != NULL,
        "dynamic rollback observer compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback_observer, 68, 0, MWX_SCENE_QUICKJS_OK, 54,
        "dynamic rollback baseline is observable"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback, 67, 2, MWX_SCENE_QUICKJS_EXCEPTION, 0,
        "dynamic value and order failure rejects owner transaction"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback_observer, 68, 0, MWX_SCENE_QUICKJS_OK, 54,
        "dynamic value and order failure restores previous current"
    );

    const char *dynamic_create_failure_source =
        "export function update(value){"
        "thisScene.createLayer({name:'ghost',text:'ghost'});"
        "throw new Error('reject create');}";
    fixture->dynamic_create_failure =
        mwx_scene_quickjs_owner_create(
            fixture->domain, dynamic_create_failure_source,
            strlen(dynamic_create_failure_source),
            69, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_create_failure != NULL,
        "dynamic create failure owner compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_create_failure, 69, 0,
        MWX_SCENE_QUICKJS_EXCEPTION, 0,
        "failed callback tombstones provisional dynamic layer"
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback_observer, 68, 0, MWX_SCENE_QUICKJS_OK, 54,
        "failed create leaves no observable ghost layer"
    );

    const char *dynamic_explicit_discard_source =
        "export function update(value){"
        "thisScene.createLayer({name:'discard',text:'discard'});"
        "return thisScene.getLayerCount();}";
    fixture->dynamic_explicit_discard =
        mwx_scene_quickjs_owner_create(
            fixture->domain, dynamic_explicit_discard_source,
            strlen(dynamic_explicit_discard_source),
            70, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_explicit_discard != NULL,
        "dynamic explicit discard owner compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_explicit_discard, 70, 0, MWX_SCENE_QUICKJS_OK, 6,
        "provisional create is visible to its callback"
    );
    mwx_scene_quickjs_owner_discard_layer_mutations(
        fixture->dynamic_explicit_discard
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback_observer, 68, 0, MWX_SCENE_QUICKJS_OK, 54,
        "explicit discard restores dynamic topology"
    );

    const char *dynamic_invalidate_source =
        "export function update(value){"
        "thisScene.createLayer({name:'invalidate',text:'invalidate'});"
        "return thisScene.getLayerCount();}";
    fixture->dynamic_invalidate = mwx_scene_quickjs_owner_create(
        fixture->domain, dynamic_invalidate_source, strlen(dynamic_invalidate_source),
        71, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->dynamic_invalidate != NULL,
        "dynamic invalidate owner compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_invalidate, 71, 0, MWX_SCENE_QUICKJS_OK, 6,
        "provisional create precedes owner invalidation"
    );
    mwx_scene_quickjs_owner_invalidate(fixture->dynamic_invalidate);
    fixture->failures += mwx_fixture_update(
        fixture->dynamic_rollback_observer, 68, 0, MWX_SCENE_QUICKJS_OK, 54,
        "owner invalidation discards provisional dynamic topology"
    );

    // Dynamic topology is a frame-scoped candidate, not a single-owner lock.
    // Both callbacks may observe and extend the same provisional order before
    // the host reaches its surface barrier.
    const char *multi_owner_a_source =
        "let layer;export function update(value){"
        "layer=thisScene.createLayer({name:'multi-a',text:'a'});"
        "thisScene.sortLayer(layer,0);"
        "if(thisScene.getLayerIndex(layer)!==0)throw new Error('multi-a order');"
        "return thisScene.getLayerCount();}";
    fixture->multi_owner_a = mwx_scene_quickjs_owner_create(
        fixture->domain, multi_owner_a_source, strlen(multi_owner_a_source),
        73, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->multi_owner_a != NULL, "multi-owner A compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->multi_owner_a, 17, "multi-owner A identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->multi_owner_a, 73, 1, MWX_SCENE_QUICKJS_OK, 6,
        "multi-owner A provisional topology"
    );

    const char *multi_owner_b_source =
        "let layer;export function update(value){"
        "const listed=thisScene.enumerateLayers();"
        "if(listed[0].name!=='multi-a')throw new Error('multi-owner A missing');"
        "layer=thisScene.createLayer({name:'multi-b',text:'b'});"
        "thisScene.sortLayer(layer,1);"
        "if(thisScene.getLayerIndex(layer)!==1)throw new Error('multi-b order');"
        "return thisScene.getLayerCount();}";
    fixture->multi_owner_b = mwx_scene_quickjs_owner_create(
        fixture->domain, multi_owner_b_source, strlen(multi_owner_b_source),
        74, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->multi_owner_b != NULL, "multi-owner B compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->multi_owner_b, 42, "multi-owner B identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->multi_owner_b, 74, 1, MWX_SCENE_QUICKJS_OK, 7,
        "multi-owner B appends before barrier"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->multi_owner_a) == 1 &&
            mwx_scene_quickjs_owner_layer_mutation_count(fixture->multi_owner_b) == 1,
        "multi-owner topology mutations remain owner-scoped", fixture->diagnostic
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->multi_owner_a);
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->multi_owner_b);

    const char *multi_owner_bad_source =
        "export function update(value){"
        "thisScene.createLayer({name:'multi-bad',text:'bad'});"
        "thisScene.sortLayer(thisScene.getLayer('multi-bad'),0);"
        "return thisScene.getLayerCount();}";
    fixture->multi_owner_bad = mwx_scene_quickjs_owner_create(
        fixture->domain, multi_owner_bad_source, strlen(multi_owner_bad_source),
        75, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->multi_owner_bad != NULL, "multi-owner rollback bad compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->multi_owner_bad, 17, "multi-owner rollback bad identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->multi_owner_bad, 75, 1, MWX_SCENE_QUICKJS_OK, 8,
        "multi-owner rejected candidate succeeds before admission"
    );

    const char *multi_owner_good_source =
        "export function update(value){"
        "let sawBad=false;for(const layer of thisScene.enumerateLayers())"
        "if(layer.name==='multi-bad')sawBad=true;"
        "if(!sawBad)throw new Error('multi-bad was not provisional');"
        "thisScene.createLayer({name:'multi-good',text:'good'});"
        "return thisScene.getLayerCount();}";
    fixture->multi_owner_good = mwx_scene_quickjs_owner_create(
        fixture->domain, multi_owner_good_source, strlen(multi_owner_good_source),
        76, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->multi_owner_good != NULL, "multi-owner rollback good compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->multi_owner_good, 42, "multi-owner rollback good identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->multi_owner_good, 76, 1, MWX_SCENE_QUICKJS_OK, 9,
        "multi-owner good peer observes rejected candidate"
    );
    mwx_scene_quickjs_owner_discard_layer_mutations(fixture->multi_owner_bad);
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->multi_owner_good);

    const char *multi_owner_observer_source =
        "export function update(value){let bad=false,good=false;"
        "for(const layer of thisScene.enumerateLayers()){"
        "if(layer.name==='multi-bad')bad=true;"
        "if(layer.name==='multi-good')good=true;}"
        "return (bad?100:0)+(good?10:0)+thisScene.getLayerCount();}";
    fixture->multi_owner_observer = mwx_scene_quickjs_owner_create(
        fixture->domain, multi_owner_observer_source,
        strlen(multi_owner_observer_source), 77,
        fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->multi_owner_observer != NULL, "multi-owner rollback observer compile",
        fixture->diagnostic
    );
    fixture->failures += mwx_fixture_update(
        fixture->multi_owner_observer, 77, 0, MWX_SCENE_QUICKJS_OK, 18,
        "multi-owner discard replays admitted peer only"
    );
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->multi_owner_observer);

}

static void layer_list_own_elements_cases(MWXSceneScriptQuickJSFixture *fixture) {
    char diagnostic[512] = {0};
    MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
        16 * 1024 * 1024, 512 * 1024, 100000, diagnostic, sizeof(diagnostic));
    if (mwx_fixture_check(domain != NULL, "layer list domain", diagnostic)) {
        ++fixture->failures; return;
    }
    const double origin[3] = {0, 0, 0}, size[2] = {32, 32};
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_catalog(
        domain, 5, 0, diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "layer list catalog", diagnostic);
    const char *names[] = {"root", "pane", "other", "shadow", "end"};
    for (uint32_t slot = 0; slot < 5; ++slot) {
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_descriptor(
            domain, slot, (slot + 1) * 10, slot == 1 || slot == 3, 10, names[slot], strlen(names[slot]),
            origin, size, diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "layer list descriptor", diagnostic);
    }
    const char *labels[2][3] = {
        {"ordinary layer list", "layer list ignores array prototype setter", "layer list ignores inherited read-only index"},
        {"ordinary child list", "child list ignores array prototype setter", "child list ignores inherited read-only index"}
    };
    for (int children = 0; children < 2; ++children) {
        for (int mode = 0; mode < 3; ++mode) {
            char source[1800];
            snprintf(source, sizeof(source), "export function update(){let hits=0,list;"
                "const proto=Array.prototype;"
                "if(%d)Object.defineProperty(proto,'1',%s);"
                "try{list=%s;if(thisScene.getLayer('other').getChildren().length!==0)"
                    "throw Error('leaf list');}"
                "finally{if(%d)delete proto[1];}"
                "if(hits!==0)throw Error('inherited setter was called');"
                "if(!Array.isArray(list)||Object.getPrototypeOf(list)!==proto||"
                    "list.map(layer=>layer.id).join(',')!=='%s')throw Error('layer list identity or order');"
                "const own=Object.getOwnPropertyDescriptor(list,'1');"
                "if(!own||!own.writable||!own.enumerable||!own.configurable)throw Error('ordinary own element');"
                "const target=list.find(layer=>layer.name==='%s');target.alpha=.25;"
                "list[1]='author value';if(list[1]!=='author value'||!delete list[1])"
                    "throw Error('array mutation');return 75;}",
                mode, mode == 1 ? "{configurable:true,set(_){hits++;}}" : "{configurable:true,value:0}",
                children ? "thisLayer.getChildren()" : "thisScene.enumerateLayers()", mode,
                children ? "20,40" : "10,20,30,40,50", children ? "shadow" : "pane");
            const uint64_t generation = 801 + children * 3 + mode;
            MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(
                domain, source, strlen(source), generation, diagnostic, sizeof(diagnostic));
            int failures = mwx_fixture_check(owner != NULL, labels[children][mode], diagnostic);
            if (owner != NULL) {
                failures += mwx_fixture_configure_owner_layer(owner, 10, labels[children][mode]);
                failures += mwx_fixture_update(owner, generation, 0, MWX_SCENE_QUICKJS_OK, 75, labels[children][mode]);
                if (!failures) {
                    MWXSceneQuickJSLayerMutation mutation = {0};
                    failures += mwx_fixture_check(mwx_scene_quickjs_owner_layer_mutation_count(owner) == 1
                        && mwx_scene_quickjs_owner_layer_mutation_at(owner, 0, &mutation,
                            diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK
                        && mutation.layer_id == (children ? 40 : 20) && mutation.alpha == .25
                        && mutation.fields == MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_ALPHA,
                        "listed handle writes the actual layer", diagnostic);
                }
                mwx_scene_quickjs_owner_discard_layer_mutations(owner);
                mwx_scene_quickjs_owner_destroy(owner);
            }
            fixture->failures += failures;
        }
    }
    mwx_scene_quickjs_domain_destroy(domain);
}

static void wide_layer_list_case(MWXSceneScriptQuickJSFixture *fixture) {
    char diagnostic[512] = {0};
    MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
        32 * 1024 * 1024, 512 * 1024, 100000, diagnostic, sizeof(diagnostic));
    if (mwx_fixture_check(domain != NULL, "wide lists domain", diagnostic)) {
        ++fixture->failures; return;
    }
    const double origin[3] = {0, 0, 0}, size[2] = {32, 32};
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_catalog(
        domain, 72, 0, diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "wide lists catalog", diagnostic);
    for (uint32_t slot = 0; slot < 72; ++slot) {
        char name[16];
        snprintf(name, sizeof(name), "layer%u", slot + 1);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_descriptor(
            domain, slot, slot + 1, slot > 0 && slot % 10 == 0, 1, name, strlen(name),
            origin, size, diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK, "wide lists descriptor", diagnostic);
    }
    const char *source =
        "let old,clone;const ids=layers=>layers.map(layer=>layer.id).join(',');"
        "export function update(mode){const authored=thisScene.getLayer('layer71');"
        "if(mode===1){clone=thisScene.createLayer({name:'one',text:'copy'});"
            "thisScene.sortLayer(authored,1);thisScene.sortLayer(clone,2);}"
        "if(mode===2||mode===3){old=clone;thisScene.destroyLayer(old);"
            "clone=thisScene.createLayer({name:'replacement'+mode,text:'copy'});thisScene.sortLayer(clone,5);}"
        "const layers=thisScene.enumerateLayers(),kids=thisLayer.getChildren();"
        "if(layers.length!==(mode?73:72)||layers[0].id!==1||thisScene.getLayer('layer2').getChildren().length)"
            "throw Error('wide list sizes');"
        "if(mode&&(layers[1].id!==71||layers[mode===1?2:5].id!==clone.id))throw Error('wide sort');"
        "if(ids(kids)!==(mode?'71,11,21,31,41,51,61':'11,21,31,41,51,61,71'))"
            "throw Error('wide child order');"
        "if(mode>1){let stale=false;try{old.getChildren()}catch(e){stale=true;}"
            "if(!stale)throw Error('wide retired handle');}"
        "if(!mode)for(let i=0;i<layers.length;i++)if(layers[i].id!==i+1)throw Error('wide original order');"
        "return 75;}";
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(
        domain, source, strlen(source), 809, diagnostic, sizeof(diagnostic));
    fixture->failures += mwx_fixture_check(owner != NULL, "wide lists owner", diagnostic);
    if (owner != NULL) {
        fixture->failures += mwx_fixture_configure_owner_layer(owner, 1, "wide lists target");
        for (int mode = 0; mode <= 3; ++mode) {
            fixture->failures += mwx_fixture_update(
                owner, 809, mode, MWX_SCENE_QUICKJS_OK, 75, "wide render order, child order and handle identity");
            mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        }
        fixture->failures += mwx_fixture_check(
            domain->layer_count == 74 && domain->layers[72].configured && !domain->layers[72].destroyed,
            "wide lists observe the recycled clone slot", diagnostic);
        mwx_scene_quickjs_owner_destroy(owner);
    }
    mwx_scene_quickjs_domain_destroy(domain);
}

void mwx_fixture_layer_order_cases(MWXSceneScriptQuickJSFixture *fixture) {
    layer_list_own_elements_cases(fixture);
    wide_layer_list_case(fixture);
    // Run after other order-sensitive fixtures: the committed sort changes
    // the shared catalog order through the topology journal alone.
    fixture->static_sort = mwx_scene_quickjs_owner_create(
        fixture->domain,
        "export function update(value){thisScene.sortLayer(thisLayer,0);return value;}",
        strlen("export function update(value){thisScene.sortLayer(thisLayer,0);return value;}"),
        44, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->static_sort != NULL, "static sort owner compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(fixture->static_sort, 42, "static sort owner identity");
    fixture->failures += mwx_fixture_update(
        fixture->static_sort, 44, 1, MWX_SCENE_QUICKJS_OK, 1,
        "authored layer sort accepted"
    );
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->static_sort) == 0
            && mwx_scene_quickjs_owner_pending_layer_topology_identity(fixture->static_sort) != 0,
        "authored sort stages topology without a property DTO", ""
    );
    // Committing the sort owner runs the topology rebuild: the journaled
    // authored SORT op replays through the relaxed authored branch and the
    // new order is what later owners read.
    mwx_scene_quickjs_owner_commit_layer_mutations(fixture->static_sort);
    const char *sort_order_readback_source =
        "export function update(value){"
        "return thisScene.getLayer(0).id===42?1:0;}";
    fixture->sort_order_readback = mwx_scene_quickjs_owner_create(
        fixture->domain, sort_order_readback_source, strlen(sort_order_readback_source),
        49, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->sort_order_readback != NULL, "sort order readback compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->sort_order_readback, 17, "sort order readback owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->sort_order_readback, 49, 1, MWX_SCENE_QUICKJS_OK, 1,
        "committed authored sort survives the topology rebuild"
    );

    // Mixed-frame cross-check: one callback creates a dynamic text layer at
    // index 0 and sorts authored layer 42 to index 1. The committed rebuild
    // must reproduce the C final order [created, 42, ...] - the same
    // final-position pattern the Swift runtime fixtures assert.
    fixture->mixed_frame = mwx_scene_quickjs_owner_create(
        fixture->domain,
        "export function update(value){"
        "const created=thisScene.createLayer({text:'mwx-mixed'});"
        "if(created==null)return -1;"
        "thisScene.sortLayer(thisLayer,1);"
        "const createdIndex=thisScene.getLayerIndex(created);"
        "const sortedIndex=thisScene.getLayerIndex(thisLayer);"
        "const ok=(createdIndex>1&&sortedIndex===1)?1:0;"
        "thisScene.destroyLayer(created);"
        "return ok;}",
        strlen("export function update(value){"
        "const created=thisScene.createLayer({text:'mwx-mixed'});"
        "if(created==null)return -1;"
        "thisScene.sortLayer(thisLayer,1);"
        "const createdIndex=thisScene.getLayerIndex(created);"
        "const sortedIndex=thisScene.getLayerIndex(thisLayer);"
        "const ok=(createdIndex>1&&sortedIndex===1)?1:0;"
        "thisScene.destroyLayer(created);"
        "return ok;}"),
        52, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->mixed_frame != NULL, "mixed frame compile", fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->mixed_frame, 42, "mixed frame owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->mixed_frame, 52, 1, MWX_SCENE_QUICKJS_OK, 1,
        "mixed frame reproduces the C final order [created, 42, ...]"
    );

}
