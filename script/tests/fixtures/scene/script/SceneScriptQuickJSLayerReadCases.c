#include "SceneScriptQuickJSFixture.h"
#include "SceneQuickJSInternal.h"

#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

static MWXSceneQuickJSDomain *make_authored_effect_catalog(
    MWXSceneScriptQuickJSFixture *fixture, uint32_t layer_count
) {
    char diagnostic[256] = "";
    const double origin[3] = {0, 0, 0};
    const double size[2] = {20, 30};
    MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
        2 * 1024 * 1024, 512 * 1024, 100000, diagnostic, sizeof(diagnostic)
    );
    fixture->failures += mwx_fixture_check(domain != NULL, "authored effect domain", diagnostic);
    if (domain == NULL) return NULL;
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_catalog(
        domain, layer_count, 0, diagnostic, sizeof(diagnostic)) == MWX_SCENE_QUICKJS_OK,
        "authored effect layer catalog", diagnostic);
    for (uint32_t index = 0; index < layer_count; ++index) {
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_descriptor(
            domain, index, index + 1, 0, 0, "layer", 5, origin, size, diagnostic, sizeof(diagnostic)) ==
            MWX_SCENE_QUICKJS_OK, "authored effect layer descriptor", diagnostic);
    }
    return domain;
}

static void check_authored_effect_budget(MWXSceneScriptQuickJSFixture *fixture) {
    const uint32_t layer_count = 20;
    const char *names[1024] = {"opacity"};
    uint8_t visible[1024] = {0};
    MWXSceneQuickJSDomain *domain = make_authored_effect_catalog(fixture, layer_count);
    if (domain == NULL) return;
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 0, 0, NULL, NULL) == MWX_SCENE_QUICKJS_OK &&
        mwx_scene_quickjs_domain_configure_layer_effects(domain, 0, 0, NULL, NULL) == MWX_SCENE_QUICKJS_OK,
        "empty effect configuration is repeatable and does not claim the slot", NULL);
    for (uint32_t index = 0; index < 15; ++index) {
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
            domain, index, 1024, names, visible) == MWX_SCENE_QUICKJS_OK,
            "authored effect catalog below shared budget", NULL);
    }
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 0, 1, names, visible) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "already installed catalog is rejected before reaching its budget", NULL);
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 15, 1023, names, visible) == MWX_SCENE_QUICKJS_OK,
        "authored effect catalog one below shared budget", NULL);

    const char *source = "export function update(){const layer=thisScene.createLayer({text:'sample'});"
        "return layer?thisScene.getLayerCount():0;}";
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(
        domain, source, strlen(source), 51, fixture->diagnostic, sizeof(fixture->diagnostic));
    fixture->failures += mwx_fixture_check(owner != NULL, "dynamic effect-budget peer owner", fixture->diagnostic);
    if (owner != NULL) {
        fixture->failures += mwx_fixture_configure_owner_layer(owner, 1, "dynamic peer owner identity");
        fixture->failures += mwx_fixture_update(owner, 51, 0, MWX_SCENE_QUICKJS_OK, 21,
            "dynamic layer is created without altering authored effect budget");
        mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
            domain, layer_count, 1, names, visible) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
            "dynamic layer cannot enter authored effect budget", NULL);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_owner_remove_dynamic_layers(owner),
            "dynamic peer is cleared before installing the last authored effect", NULL);
        mwx_scene_quickjs_owner_destroy(owner);
    }
    visible[0] = 2;
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 16, 2, names, visible) == MWX_SCENE_QUICKJS_MEMORY_EXCEEDED,
        "shared limit precedes invalid values", NULL);
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 16, 1, names, visible) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "invalid value at capacity does not consume budget", NULL);
    visible[0] = 1;
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 16, 1, names, visible) == MWX_SCENE_QUICKJS_OK,
        "corrected retry reaches the exact shared limit", NULL);
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_domain_configure_layer_effects(domain, 17, 0, NULL, NULL) == MWX_SCENE_QUICKJS_OK &&
        mwx_scene_quickjs_domain_configure_layer_effects(domain, 17, 1, NULL, visible) == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
        "empty and malformed requests keep their behavior at the limit", NULL);
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_domain_configure_layer_effects(domain, 0, 1, names, visible) == MWX_SCENE_QUICKJS_MEMORY_EXCEEDED &&
        mwx_scene_quickjs_domain_configure_layer_effects(domain, 17, 1, names, visible) == MWX_SCENE_QUICKJS_MEMORY_EXCEEDED,
        "shared limit also precedes duplicate slot rejection", NULL);
    mwx_scene_quickjs_domain_destroy(domain);

    domain = make_authored_effect_catalog(fixture, 1);
    if (domain == NULL) return;
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_effects(
        domain, 0, 1, names, visible) == MWX_SCENE_QUICKJS_OK,
        "rebuilt domain starts with a fresh authored budget", NULL);
    mwx_scene_quickjs_domain_destroy(domain);
}

static int64_t catalog_fixture_identity(uint32_t index) {
    if (index == 0) return -9007199254740991LL;
    if (index == 1) return 9007199254740991LL;
    return (int64_t)(index * 131 % 10007) - 5003;
}

static void check_complete_catalog_order(MWXSceneScriptQuickJSFixture *fixture) {
    const struct {
        uint32_t count, orphan, duplicate;
        const char *diagnostic;
    } cases[] = {
        {511, UINT32_MAX, UINT32_MAX, ""},
        {512, UINT32_MAX, UINT32_MAX, ""},
        {513, UINT32_MAX, UINT32_MAX, ""},
        {640, 7, UINT32_MAX, "invalid authored parent identity"},
        {640, 27, 29, "invalid authored parent identity"},
        {640, 27, 27, "duplicate authored layer identity"},
        {640, 29, 27, "duplicate authored layer identity"},
        {640, 639, UINT32_MAX, "invalid authored parent identity"},
        {MWX_SCENE_QUICKJS_MAX_LAYERS, UINT32_MAX, UINT32_MAX, ""},
    };
    const double origin[3] = {0, 0, 0};
    const double size[2] = {15, 20};
    for (size_t run = 0; run < sizeof(cases) / sizeof(cases[0]); ++run) {
        char diagnostic[256] = "";
        MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
            2 * 1024 * 1024, 512 * 1024, 100000, diagnostic, sizeof(diagnostic)
        );
        fixture->failures += mwx_fixture_check(domain != NULL,
            "large authored catalog domain creates", diagnostic);
        if (domain == NULL) continue;
        const uint32_t count = cases[run].count;
        MWXSceneQuickJSResult result = mwx_scene_quickjs_domain_configure_layer_catalog(
            domain, count, 0, diagnostic, sizeof(diagnostic)
        );
        uint32_t remaining = count;
        // Configure in reverse so storage order does not equal registration order.
        while (remaining != 0 && result == MWX_SCENE_QUICKJS_OK) {
            const uint32_t index = --remaining;
            const uint32_t idIndex = index == count - 1 && cases[run].duplicate != UINT32_MAX
                ? cases[run].duplicate : index;
            const bool orphan = index == cases[run].orphan;
            const bool hasParent = count != 513 && (index == 2 || (index > 2 && index % 2 == 0) || orphan);
            const int64_t parent = orphan ? 9007199254740990LL
                : catalog_fixture_identity(index == 2 ? count - 2 : 0);
            result = mwx_scene_quickjs_domain_set_layer_descriptor(
                domain, index, catalog_fixture_identity(idIndex), hasParent ? 1 : 0, parent,
                "layer", 5, origin, size, diagnostic, sizeof(diagnostic)
            );
        }
        const char *expected = cases[run].diagnostic;
        fixture->failures += mwx_fixture_check(
            remaining == 0 && strcmp(diagnostic, expected) == 0 && result ==
                (*expected == '\0' ? MWX_SCENE_QUICKJS_OK : MWX_SCENE_QUICKJS_INVALID_ARGUMENT),
            "complete catalog reports the first authored slot, with duplicate preceding missing parent",
            diagnostic
        );
        mwx_scene_quickjs_domain_destroy(domain);
    }
}

static void check_layer_index_operands(MWXSceneScriptQuickJSFixture *fixture) {
    MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(
        2 * 1024 * 1024, 512 * 1024, 100000, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    if (mwx_fixture_check(domain != NULL, "index operand domain", fixture->diagnostic)) {
        fixture->failures++; return;
    }
    fixture->failures += mwx_fixture_configure_layers(domain);
    const char *initial = "{\"marker\":71}";
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_initial_configuration(
        domain, 1, initial, strlen(initial), fixture->diagnostic, sizeof(fixture->diagnostic)) == MWX_SCENE_QUICKJS_OK,
        "retirement initial seed", fixture->diagnostic);
    const char *source =
        "let first,moved;export function update(phase){"
        "const index=(x)=>thisScene.getLayerIndex(x);let success=true;"
        "if(phase===1){first=thisLayer;moved=thisScene.getLayer('C1');"
        "const invalid=['17','Anchor','anchor\\0tail','missing',2,-1,.5,NaN,Infinity,2**31,17n,"
        "Symbol(),true,null,undefined,{},new String('anchor'),new Number(0),"
        "{get id(){throw Error('must not inspect argument')}},new Proxy(first,{})];"
        "if(invalid.some(x=>index(x)!==-1)||index(first)!==0||index(moved)!==1)throw Error('handle/miss');"
        "const anchorIndex=index('anchor');"
        "success=anchorIndex===0&&index('C1')===1&&index(0)===0&&index(-0)===0&&index(1)===1;"
        "shared.indexNamespace=thisScene;shared.indexForeignLayer=moved;shared.anchor=first;"
        "thisScene.sortLayer(moved,anchorIndex<0?0:anchorIndex);"
        "success=success&&index('C1')===0&&index('anchor')===1&&index(0)===0&&index(first)===1;"
        "}else if(phase===2){"
        "success=index('C1')===0&&index('anchor')===1&&index(moved)===0;"
        "thisScene.destroyLayer(moved);if(index(moved)!==0)throw Error('destroy must remain deferred');"
        "if(thisScene.getInitialLayerConfig(0)?.marker!==71||thisScene.getInitialLayerConfig('C1')?.marker!==71)"
        "throw Error('initial catalog changed before retirement');"
        "}else success=index('C1')===-1&&index(moved)===-1&&index(1)===-1&&index('anchor')===0&&"
        "thisScene.getInitialLayerConfig('C1')===null&&thisScene.getInitialLayerConfig(moved)===null&&"
        "thisScene.getInitialLayerConfig(0)===null;"
        "return success?phase:-phase;};";
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(
        domain, source, strlen(source), 231, fixture->diagnostic, sizeof(fixture->diagnostic));
    fixture->failures += mwx_fixture_check(owner != NULL, "index operand author", fixture->diagnostic);
    if (owner != NULL) {
        fixture->failures += mwx_fixture_configure_owner_layer(owner, 17, "index operand owner");
        for (int phase = 1; phase <= 2; ++phase) {
            fixture->failures += mwx_fixture_update(owner, 231, phase, MWX_SCENE_QUICKJS_OK, phase,
                phase == 1 ? "exact name and render ordinal can anchor authored sorting"
                           : "name and handle keep the committed move order");
            mwx_scene_quickjs_owner_commit_layer_mutations(owner);
        }
        // The script commit exports an authored destroy; the host's next
        // published layer snapshot installs the actual retirement and new ranks.
        mwx_scene_quickjs_domain_finalize_layer_snapshot(domain);
        const double scale[3] = {1, 1, 1}, angles[3] = {0, 0, 0}, color[3] = {1, 1, 1};
        char *d = fixture->diagnostic; const size_t n = sizeof(fixture->diagnostic);
        fixture->failures += mwx_fixture_check(
            mwx_scene_quickjs_domain_begin_layer_snapshot(domain, 2, 0, d, n) == MWX_SCENE_QUICKJS_OK &&
            mwx_scene_quickjs_domain_reuse_layer_runtime_fields(domain, 0, d, n) == MWX_SCENE_QUICKJS_OK &&
            mwx_scene_quickjs_domain_update_layer_runtime_fields(domain, 1, scale, angles, 1, 1, 1, 0,
                1, "", 0, "", 0, 32, color, d, n) == MWX_SCENE_QUICKJS_OK &&
            mwx_scene_quickjs_domain_commit_layer_snapshot(domain, d, n) == MWX_SCENE_QUICKJS_OK,
            "index author retirement publishes from host", d);
        mwx_scene_quickjs_domain_finalize_layer_snapshot(domain);
        fixture->failures += mwx_fixture_update(owner, 231, 3, MWX_SCENE_QUICKJS_OK, 3,
            "index operands see author retirement and survivor rank");
        const char *foreign = "export function update(v){const s=shared.indexNamespace;"
            "if(s.getLayerIndex('anchor')!==-1||s.getLayerIndex(0)!==-1||"
            "s.getLayerIndex(thisLayer)!==-1||thisScene.getLayerIndex(shared.indexForeignLayer)!==-1)"
            "throw Error('borrowed owner or handle gained authority');"
            "if(thisScene.getLayerIndex(shared.anchor)!==0)throw Error('shared anchor lost current rank');"
            "let denied=false;try{thisScene.sortLayer(shared.anchor,0);}catch(e){denied=true;}"
            "if(!denied)throw Error('shared reference granted mutation');"
            "if(thisScene.getInitialLayerConfig(shared.indexForeignLayer)!==null)throw Error('foreign initial handle');"
            "try{s.getInitialLayerConfig(0);}catch(e){if(e instanceof TypeError)return v;throw e;}"
            "throw Error('foreign initial namespace');}";
        MWXSceneQuickJSOwner *peer = mwx_scene_quickjs_owner_create(
            domain, foreign, strlen(foreign), 232, fixture->diagnostic, sizeof(fixture->diagnostic));
        fixture->failures += mwx_fixture_check(peer != NULL, "index operand peer", fixture->diagnostic);
        if (peer != NULL) {
            fixture->failures += mwx_fixture_configure_owner_layer(peer, 17, "index operand peer target");
            fixture->failures += mwx_fixture_update(peer, 232, 4, MWX_SCENE_QUICKJS_OK, 4, "foreign index operands still refused");
            mwx_scene_quickjs_owner_destroy(owner); owner = NULL;
            fixture->failures += mwx_fixture_update(peer, 232, 5, MWX_SCENE_QUICKJS_OK, 5, "retired index namespace still refused");
            mwx_scene_quickjs_owner_destroy(peer);
        }
        mwx_scene_quickjs_owner_destroy(owner);
    }
    mwx_scene_quickjs_domain_destroy(domain);
}

static void check_layer_index_exact_names(MWXSceneScriptQuickJSFixture *fixture) {
    static const char *const names[] = {"é", "e\xcc\x81", "é", ""};
    const double origin[3] = {0, 0, 0}, size[2] = {1, 1};
    char *d = fixture->diagnostic; const size_t n = sizeof(fixture->diagnostic);
    MWXSceneQuickJSDomain *domain = mwx_scene_quickjs_domain_create(2 * 1024 * 1024, 512 * 1024, 100000, d, n);
    if (mwx_fixture_check(domain != NULL, "exact-name domain", d)) { fixture->failures++; return; }
    fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_configure_layer_catalog(domain, 4, 0, d, n)
        == MWX_SCENE_QUICKJS_OK, "exact-name catalog", d);
    for (uint32_t slot = 0; slot < 4; ++slot) {
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_descriptor(domain, slot,
            100 + slot, 0, 0, names[slot], strlen(names[slot]), origin, size, d, n) == MWX_SCENE_QUICKJS_OK,
            "exact-name layer", d);
        char initial[96];
        int bytes = snprintf(initial, sizeof(initial), "{\"rank\":%u,\"nested\":{\"marker\":93}}", slot);
        fixture->failures += mwx_fixture_check(mwx_scene_quickjs_domain_set_layer_initial_configuration(
            domain, slot, initial, (size_t)bytes, d, n) == MWX_SCENE_QUICKJS_OK, "exact-name seed", d);
    }
    const char *source =
        "export function update(){const s=thisScene; const one=s.getLayer(0);const duplicate=s.getLayer(2);"
        "s.sortLayer(duplicate,0);if(s.getLayer('é').id!==one.id||s.getLayer(0).id!==duplicate.id)"
        "throw Error('name and render order lost original selection');"
        "const names=s.getLayerIndex('é')===1&&s.getLayerIndex('e\\u0301')===2&&s.getLayerIndex('')===3;"
        "const c=s.getInitialLayerConfig('é');c.nested.marker=7;"
        "const copy=s.getInitialLayerConfig('é');"
        "if(c===copy||copy.nested.marker!==93||copy.rank!==0||s.getInitialLayerConfig(0).rank!==2||"
        "s.getInitialLayerConfig('e\\u0301').rank!==1||s.getInitialLayerConfig('').rank!==3||"
        "s.getInitialLayerConfig(one).rank!==0)throw Error('initial catalog read');"
        "for(const bad of ['É','é\\0tail',100,-1,NaN,Infinity,.5,2**31,17n,Symbol(),null,new Number(0),"
        "{get id(){throw Error('no id access');}},new Proxy(one,{})])"
        "if(s.getInitialLayerConfig(bad)!==null)throw Error('invalid initial selector');"
        "return Number(names&&s.getLayerIndex(one)===1&&s.getLayerIndex(0)===0&&s.getLayerIndex(100)===-1);}";
    MWXSceneQuickJSOwner *owner = mwx_scene_quickjs_owner_create(domain, source, strlen(source), 233, d, n);
    fixture->failures += mwx_fixture_check(owner != NULL, "exact-name author", d);
    if (owner != NULL) {
        fixture->failures += mwx_fixture_configure_owner_layer(owner, 100, "exact-name owner");
        fixture->failures += mwx_fixture_update(owner, 233, 1, MWX_SCENE_QUICKJS_OK, 1,
            "names retain duplicate first slot, Unicode byte identity and empty names");
        mwx_scene_quickjs_owner_discard_layer_mutations(owner);
        mwx_scene_quickjs_owner_destroy(owner);
    }
    mwx_scene_quickjs_domain_destroy(domain);
}

void mwx_fixture_layer_catalog_admission_cases(MWXSceneScriptQuickJSFixture *fixture) {
    check_layer_index_operands(fixture);
    check_layer_index_exact_names(fixture);
    check_complete_catalog_order(fixture);
    check_authored_effect_budget(fixture);
    MWXSceneQuickJSDomain *invalid_parent_domain = mwx_scene_quickjs_domain_create(
        2 * 1024 * 1024, 512 * 1024, 100000, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        invalid_parent_domain != NULL, "invalid parent domain", fixture->diagnostic
    );
    if (invalid_parent_domain != NULL) {
        const double origin[3] = {0, 0, 0};
        const double size[2] = {0, 0};
        MWXSceneQuickJSResult invalid_parent_result =
            mwx_scene_quickjs_domain_configure_layer_catalog(
                invalid_parent_domain, 1, 0, fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        if (invalid_parent_result == MWX_SCENE_QUICKJS_OK) {
            invalid_parent_result = mwx_scene_quickjs_domain_set_layer_descriptor(
                invalid_parent_domain, 0, 7, 1, 999,
                "orphan", strlen("orphan"), origin,
                size,
                fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        }
        fixture->failures += mwx_fixture_check(
            invalid_parent_result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
            "invalid authored parent rejected",
            fixture->diagnostic
        );
        mwx_scene_quickjs_domain_destroy(invalid_parent_domain);
    }
    MWXSceneQuickJSDomain *invalid_size_domain =
        mwx_scene_quickjs_domain_create(
            2 * 1024 * 1024, 512 * 1024, 100000,
            fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        invalid_size_domain != NULL, "invalid size domain", fixture->diagnostic
    );
    if (invalid_size_domain != NULL) {
        const double origin[3] = {0, 0, 0};
        const double invalid_size[2] = {NAN, 1};
        MWXSceneQuickJSResult invalid_size_result =
            mwx_scene_quickjs_domain_configure_layer_catalog(
                invalid_size_domain, 1, 0, fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        if (invalid_size_result == MWX_SCENE_QUICKJS_OK) {
            invalid_size_result = mwx_scene_quickjs_domain_set_layer_descriptor(
                invalid_size_domain, 0, 8, 0, 0,
                "invalid-size", strlen("invalid-size"), origin,
                invalid_size, fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        }
        fixture->failures += mwx_fixture_check(
            invalid_size_result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
            "non-finite authored size rejected", fixture->diagnostic
        );
        mwx_scene_quickjs_domain_destroy(invalid_size_domain);
    }
    // Configuration may arrive out of order. Failed/repeated slots must not
    // publish a partial catalog or bypass final parent/identity checks.
    for (int scenario = 0; scenario < 3; ++scenario) {
        MWXSceneQuickJSDomain *reordered = mwx_scene_quickjs_domain_create(
            2 * 1024 * 1024, 512 * 1024, 100000,
            fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            reordered != NULL, "reordered catalog domain", fixture->diagnostic
        );
        if (reordered == NULL) continue;
        const double origin[3] = {0, 0, 0};
        const double size[2] = {1, 1};
        const double bad_size[2] = {NAN, 1};
        MWXSceneQuickJSResult result = mwx_scene_quickjs_domain_configure_layer_catalog(
            reordered, 3, 0, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        if (result == MWX_SCENE_QUICKJS_OK) {
            result = mwx_scene_quickjs_domain_set_layer_descriptor(
                reordered, 2, 30, 1, scenario == 2 ? 999 : 20,
                "child", 5, origin, size, fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        }
        fixture->failures += mwx_fixture_check(
            result == MWX_SCENE_QUICKJS_OK,
            "later parent may be configured after child", fixture->diagnostic
        );
        result = mwx_scene_quickjs_domain_set_layer_descriptor(
            reordered, 2, 30, 0, 0, "repeated", 8,
            origin, size, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
            "repeated slot is rejected before complete catalog", fixture->diagnostic
        );
        result = mwx_scene_quickjs_domain_set_layer_descriptor(
            reordered, 0, 10, 0, 0, "root", 4,
            origin, size, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            result == MWX_SCENE_QUICKJS_OK, "reordered root accepted", fixture->diagnostic
        );
        result = mwx_scene_quickjs_domain_set_layer_descriptor(
            reordered, 1, 20, 1, 10, "parent", 6,
            origin, bad_size, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            result == MWX_SCENE_QUICKJS_INVALID_ARGUMENT,
            "failed slot remains available for correction", fixture->diagnostic
        );
        result = mwx_scene_quickjs_domain_set_layer_descriptor(
            reordered, 1, scenario == 1 ? 10 : 20, scenario == 1 ? 0 : 1, 10,
            "parent", 6, origin, size, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            result == (scenario == 0 ? MWX_SCENE_QUICKJS_OK : MWX_SCENE_QUICKJS_INVALID_ARGUMENT),
            scenario == 0 ? "reordered corrected catalog is accepted"
                : "complete catalog still rejects duplicate identity or missing parent",
            fixture->diagnostic
        );
        mwx_scene_quickjs_domain_destroy(reordered);
    }
    MWXSceneQuickJSDomain *empty_catalog = mwx_scene_quickjs_domain_create(
        2 * 1024 * 1024, 512 * 1024, 100000,
        fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(empty_catalog != NULL, "empty catalog domain", fixture->diagnostic);
    if (empty_catalog != NULL) {
        fixture->failures += mwx_fixture_check(
            mwx_scene_quickjs_domain_configure_layer_catalog(
                empty_catalog, 0, 0, fixture->diagnostic, sizeof(fixture->diagnostic)
            ) == MWX_SCENE_QUICKJS_OK,
            "empty authored catalog remains valid", fixture->diagnostic
        );
        mwx_scene_quickjs_domain_destroy(empty_catalog);
    }
    MWXSceneQuickJSDomain *authored_budget_domain = mwx_scene_quickjs_domain_create(
        2 * 1024 * 1024, 512 * 1024, 100000,
        fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        authored_budget_domain != NULL, "authored mutation budget domain", fixture->diagnostic
    );
    if (authored_budget_domain != NULL) {
        MWXSceneQuickJSResult budget_catalog_result =
            mwx_scene_quickjs_domain_configure_layer_catalog(
                authored_budget_domain, 4096, 0, fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        for (uint32_t index = 0;
             index < 4096 && budget_catalog_result == MWX_SCENE_QUICKJS_OK;
             ++index) {
            char name[32] = {0};
            snprintf(name, sizeof(name), "authored-%u", index);
            const double origin[3] = {(double)index, 0, 0};
            const double size[2] = {0, 0};
            budget_catalog_result = mwx_scene_quickjs_domain_set_layer_descriptor(
                authored_budget_domain, index, 1000 + index, 0, 0,
                name, strlen(name), origin, size,
                fixture->diagnostic, sizeof(fixture->diagnostic)
            );
        }
        fixture->failures += mwx_fixture_check(
            budget_catalog_result == MWX_SCENE_QUICKJS_OK,
            "authored mutation budget catalog", fixture->diagnostic
        );
        const char *authored_budget_source =
            "export function update(value){for(let i=0;i<4096;i+=1)"
            "thisScene.getLayerByID(1000+i).visible=false;return value;}";
        MWXSceneQuickJSOwner *authored_budget = mwx_scene_quickjs_owner_create(
            authored_budget_domain, authored_budget_source,
            strlen(authored_budget_source), 61, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
        fixture->failures += mwx_fixture_check(
            authored_budget != NULL, "authored mutation budget compile", fixture->diagnostic
        );
        if (authored_budget != NULL) {
            fixture->failures += mwx_fixture_configure_owner_layer(
                authored_budget, 1000, "authored mutation budget owner identity"
            );
            fixture->failures += mwx_fixture_update(
                authored_budget, 61, 1, MWX_SCENE_QUICKJS_OK, 1,
                "authored mutation budget admits 4096 targets"
            );
            fixture->failures += mwx_fixture_check(
                mwx_scene_quickjs_owner_layer_mutation_count(authored_budget) == 4096,
                "all 4096 authored intents reach the public journal", fixture->diagnostic
            );
            mwx_scene_quickjs_owner_destroy(authored_budget);
        }
        mwx_scene_quickjs_domain_destroy(authored_budget_domain);
    }
}

void mwx_fixture_layer_read_snapshot_cases(MWXSceneScriptQuickJSFixture *fixture) {
    const char *layer_source =
        "export function update(value) {"
        "const day=1; const layer=thisScene.getLayer(`C${day}`);"
        "const listed=thisScene.enumerateLayers();"
        "if(listed.length!==2||listed[0].id!==17||listed[1].id!==42||"
        "listed[0].getParent()!==undefined||layer.getParent().id!==17||"
        "thisScene.getLayerCount()!==2||thisScene.getLayer(1).id!==42||"
        "thisScene.getLayerByID(42).name!=='C1'||"
        "thisScene.getLayer('missing')!==null||thisScene.getLayer(9)!==null||"
        "thisScene.getLayerByID(999)!==null)throw new Error('layer identity');"
        "return layer.origin.copy().add(new Vec3(1,1,1));}";
    fixture->layer_owner = mwx_scene_quickjs_owner_create(
        fixture->domain, layer_source, strlen(layer_source),
        13, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->layer_owner != NULL, "layer handle compile", fixture->diagnostic);
    const double layer_input[3] = {0, 0, 0};
    const double layer_output[3] = {5, 6, 7};
    fixture->failures += mwx_fixture_update_vec3(
        fixture->layer_owner, 13, layer_input, "", "{}", MWX_SCENE_QUICKJS_OK,
        layer_output, "layer current origin"
    );

    const char *persistent_layer_source =
        "let saved; export function init(){"
        "saved=thisScene.enumerateLayers()[1].getParent();}"
        "export function update(){return saved.origin;}";
    fixture->persistent_layer = mwx_scene_quickjs_owner_create(
        fixture->domain, persistent_layer_source, strlen(persistent_layer_source),
        14, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(
        fixture->persistent_layer != NULL, "persistent layer compile", fixture->diagnostic
    );
    const double current_layer[3] = {1, 2, 3};
    fixture->failures += mwx_fixture_update_vec3(
        fixture->persistent_layer, 14, layer_input, "", "{}", MWX_SCENE_QUICKJS_OK,
        current_layer, "layer handle survives init to update"
    );
    fixture->failures += mwx_fixture_update_vec3(
        fixture->persistent_layer, 14, layer_input, "", "{}", MWX_SCENE_QUICKJS_OK,
        current_layer, "layer handle survives later callbacks"
    );

    const char *matrix_source =
        "let parent,oldCopy;"
        "export function init(){"
        "parent=thisLayer.getParent();oldCopy=thisLayer.getTransformMatrix();}"
        "export function update(value){"
        "const current=thisLayer.getTransformMatrix();"
        "const parentMatrix=parent.getTransformMatrix();"
        "if(!(current instanceof Mat4)||!(parentMatrix instanceof Mat4))"
        "throw new Error('matrix type');"
        "if(value===1){"
        "if(current.m[12]!==33||current.m[13]!==44||"
        "parentMatrix.m[12]!==11||parentMatrix.m[13]!==22)"
        "throw new Error('initial matrix');"
        "const isolated=thisLayer.getTransformMatrix();isolated.m[12]=999;"
        "thisLayer.origin=new Vec3(9,9,9);"
        "if(thisLayer.getTransformMatrix().m[12]!==33)"
        "throw new Error('same callback matrix changed');"
        "}else if(value===2){"
        "if(current.m[12]!==33||parentMatrix.m[12]!==11||oldCopy.m[12]!==33)"
        "throw new Error('aborted matrix leaked');"
        "}else if(value===3){"
        "if(current.m[12]!==55||current.m[13]!==66||"
        "parentMatrix.m[12]!==77||parentMatrix.m[13]!==88||"
        "oldCopy.m[12]!==33||oldCopy.m[13]!==44)"
        "throw new Error('committed matrix visibility');"
        "}return value;}";
    fixture->matrix_owner = mwx_scene_quickjs_owner_create(
        fixture->domain, matrix_source, strlen(matrix_source),
        67, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->matrix_owner != NULL, "world matrix compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->matrix_owner, 42, "world matrix owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->matrix_owner, 67, 1, MWX_SCENE_QUICKJS_OK, 1,
        "world matrix initial immutable snapshot"
    );
    fixture->failures += mwx_fixture_reject_nonfinite_layer_world_snapshot(fixture->domain);
    fixture->failures += mwx_fixture_update(
        fixture->matrix_owner, 67, 2, MWX_SCENE_QUICKJS_OK, 2,
        "aborted world matrix snapshot remains invisible"
    );
    fixture->failures += mwx_fixture_commit_layer_world_snapshot(fixture->domain);
    fixture->failures += mwx_fixture_update(
        fixture->matrix_owner, 67, 3, MWX_SCENE_QUICKJS_OK, 3,
        "persistent handles see next committed world matrix"
    );

    const char *invalid_matrix_argument_source =
        "export function update(value){"
        "thisLayer.getTransformMatrix(1);return value;}";
    fixture->invalid_matrix_argument =
        mwx_scene_quickjs_owner_create(
            fixture->domain, invalid_matrix_argument_source,
            strlen(invalid_matrix_argument_source),
            68, fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->invalid_matrix_argument, 42, "matrix argument owner identity"
    );
    fixture->failures += mwx_fixture_update(
        fixture->invalid_matrix_argument, 68, 1, MWX_SCENE_QUICKJS_EXCEPTION, 0,
        "getTransformMatrix rejects arguments"
    );

    const char *value_only_layers_source =
        "export function update(value){"
        "const listed=thisScene.enumerateLayers();"
        "if(listed.length!==2||listed[1].getParent().id!==17)"
        "throw new Error('value-only enumeration');"
        "const writes=["
        "()=>{listed[0].origin=new Vec3(7,8,9);},"
        "()=>{listed[0].scale=new Vec3(2,3,4);},"
        "()=>{listed[0].angles=new Vec3(1,2,3);},"
        "()=>{listed[0].visible=false;},"
        "()=>{listed[0].solid=false;},"
        "()=>{listed[0].perspective=true;},"
        "()=>{listed[1].solid=false;},"
        "()=>{listed[0].text='peer';}];"
        "for(const write of writes){let rejected=false;"
        "try{write();}catch(error){rejected=true;}"
        "if(!rejected)throw new Error('writable peer');}"
        "if(listed[0].visible!==true||listed[0].text!=='')"
        "throw new Error('value-only peer residue');"
        "listed[1].visible=value;"
        "if(listed[1].visible!==true)throw new Error('readonly owner target');"
        "return value;}";
    fixture->value_only_create_result = MWX_SCENE_QUICKJS_OK;
    fixture->value_only_layers =
        mwx_scene_quickjs_owner_create_value_only_with_budget(
            fixture->domain, value_only_layers_source, strlen(value_only_layers_source),
            52, 100000, &fixture->value_only_create_result,
            fixture->diagnostic, sizeof(fixture->diagnostic)
        );
    fixture->failures += mwx_fixture_check(
        fixture->value_only_layers != NULL &&
            fixture->value_only_create_result == MWX_SCENE_QUICKJS_OK,
        "value-only layer enumeration compile",
        fixture->diagnostic
    );
    fixture->failures += mwx_fixture_configure_owner_layer(
        fixture->value_only_layers, 42, "value-only layer identity"
    );
    fixture->failures += mwx_fixture_update_bool(
        fixture->value_only_layers, 52, 1, MWX_SCENE_QUICKJS_OK, 1,
        "value-only enumeration preserves exact target authority"
    );
    MWXSceneQuickJSLayerMutation own_intent = {0};
    fixture->failures += mwx_fixture_check(
        mwx_scene_quickjs_owner_layer_mutation_count(fixture->value_only_layers) == 1
            && mwx_scene_quickjs_owner_layer_mutation_at(fixture->value_only_layers, 0, &own_intent,
                fixture->diagnostic, sizeof(fixture->diagnostic)) == MWX_SCENE_QUICKJS_OK
            && own_intent.layer_id == 42 && own_intent.visible
            && own_intent.fields == MWX_SCENE_QUICKJS_LAYER_MUTATION_FIELD_VISIBILITY,
        "value-only enumeration rejects peers and retains target visibility intent",
        fixture->diagnostic
    );

}

void mwx_fixture_forged_layer_cases(MWXSceneScriptQuickJSFixture *fixture) {
    const char *forged_layer_source =
        "export function update(value){"
        "if(thisScene.getLayerIndex({id:42})!==-1)throw new Error('forged index');"
        "thisScene.sortLayer({id:42},0);return value;}";
    fixture->forged_layer = mwx_scene_quickjs_owner_create(
        fixture->domain, forged_layer_source, strlen(forged_layer_source),
        43, fixture->diagnostic, sizeof(fixture->diagnostic)
    );
    fixture->failures += mwx_fixture_check(fixture->forged_layer != NULL, "forged layer owner compile", fixture->diagnostic);
    fixture->failures += mwx_fixture_configure_owner_layer(fixture->forged_layer, 42, "forged layer owner identity");
    fixture->failures += mwx_fixture_update(
        fixture->forged_layer, 43, 1, MWX_SCENE_QUICKJS_EXCEPTION, 0,
        "forged layer object rejected"
    );

}
