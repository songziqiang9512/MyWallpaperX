#!/usr/bin/env python3

from __future__ import annotations

import copy
import hashlib
import io
import json
import os
import re
import subprocess
import tarfile
import tempfile
import unittest
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import patch

from script.governance.document_registry import managed_documents
from script.governance.document_links import markdown_anchors, relative_link_violations
from script.governance.source_authority import (
    authority_metric_digest,
    authority_relocation_transition_violations,
    capability_addition_transition_violations,
    classification_transition_violations,
    passive_result_inventory_correction_valid,
    render_chain_authority_violations,
    render_chain_completion_violations,
    scene_source_layout_violations,
)


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
DOCUMENTATION_ROOT = REPOSITORY_ROOT / "docs"
SEMANTICS_ROOT = REPOSITORY_ROOT / "docs/scene/capabilities"
SCENE_SOURCE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
SCENE_LAYOUT_PATH = REPOSITORY_ROOT / "script/data/scene_source_layout.json"
def validation_base() -> str:
    requested = os.environ.get("MWX_VALIDATION_BASE", "HEAD")
    result = subprocess.run(
        ["git", "rev-parse", "--verify", f"{requested}^{{commit}}"],
        cwd=REPOSITORY_ROOT, capture_output=True, text=True, check=True,
    )
    return result.stdout.strip()


def committed_scene_layout(base_ref: str | None = None) -> dict[str, object] | None:
    base_ref = base_ref or validation_base()
    # Only a valid historical tree that predates this file may omit its baseline.
    listing = subprocess.run(
        ["git", "ls-tree", "--name-only", base_ref, "--", "script/data/scene_source_layout.json"],
        cwd=REPOSITORY_ROOT, capture_output=True, text=True, check=True,
    )
    if not listing.stdout.strip():
        return None
    result = subprocess.run(
        ["git", "show", f"{base_ref}:script/data/scene_source_layout.json"],
        cwd=REPOSITORY_ROOT, capture_output=True, text=True, check=True,
    )
    return json.loads(result.stdout)


def frozen_git_swift_sources(base_ref: str, roots: list[str]) -> dict[str, str]:
    payload = subprocess.run(
        ["git", "archive", "--format=tar", base_ref, "--", *roots],
        cwd=REPOSITORY_ROOT, capture_output=True, check=True,
    ).stdout
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:") as archive:
        return {member.name: archive.extractfile(member).read().decode("utf-8")
                for member in archive if member.isfile() and member.name.endswith(".swift")}


@contextmanager
def isolated_git_fixture(prefix: str | None = None):
    # A caller may be inspecting another checkout or index; none of its
    # repository-specific environment should affect these local Git fixtures.
    local_git_vars = set(subprocess.check_output(
        ["git", "rev-parse", "--local-env-vars"], text=True,
        env={name: value for name, value in os.environ.items() if not name.startswith("GIT_")},
    ).splitlines()) | {"GIT_NAMESPACE"}
    fixture_env = {name: value for name, value in os.environ.items() if name not in local_git_vars}
    with patch.dict(os.environ, fixture_env, clear=True), tempfile.TemporaryDirectory(prefix=prefix) as folder:
        yield Path(folder)


class SceneSemanticsCoverageTests(unittest.TestCase):
    def test_scene_sources_follow_the_documented_directory_layout(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text(encoding="utf-8"))
        self.assertEqual(layout["schema_version"], 3)
        self.assertEqual(REPOSITORY_ROOT / layout["source_root"], SCENE_SOURCE_ROOT)
        violations = scene_source_layout_violations(SCENE_SOURCE_ROOT, layout)
        self.assertEqual(violations, [], "Scene source layout violations:\n" + "\n".join(violations))

    def test_flat_layout_rejects_unregistered_missing_and_relocated_files(self) -> None:
        layout = {
            "top_level_directories": ["Format", "Diagnostics"],
            "declared_second_level_directories": {},
            "declared_flat_directories": {
                "Format": {"files": ["Model.swift"]},
                "Diagnostics": {"files": ["Trace.swift"]},
            },
            "forbidden_directory_names": ["Misc"],
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in ("Format/Model.swift", "Diagnostics/Trace.swift"):
                path = root / relative
                path.parent.mkdir(exist_ok=True)
                path.touch()
            self.assertEqual(scene_source_layout_violations(root, layout), [])
            for relative in ("Format/New.swift", "Diagnostics/New.swift", "Rendering/New.swift",
                             "New.swift", "Format/Deep/New.swift", "Format/Deep/More/New.swift"):
                with self.subTest(relative=relative):
                    path = root / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.touch()
                    self.assertTrue(any(relative in value for value in
                                        scene_source_layout_violations(root, layout)))
                    path.unlink()
            (root / "Format/Model.swift").rename(root / "Diagnostics/Model.swift")
            self.assertTrue(any("belongs in Format" in value for value in
                                scene_source_layout_violations(root, layout)))
            (root / "Diagnostics/Model.swift").unlink()
            self.assertTrue(any("matched no files" in value for value in
                                scene_source_layout_violations(root, layout)))

    def test_render_chain_authority_matches_the_ratcheted_inventory(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text(encoding="utf-8"))
        contract = layout["render_chain_authority_ratchet"]
        states = contract["completion_state"]
        self.assertEqual(set(states), {"r4", "r5"})
        self.assertIn(states["r4"], {"partial", "complete"})
        self.assertIn(states["r5"], {"not_started", "partial", "complete"})
        rules = contract["rules"]
        ids = [rule["id"] for rule in rules]
        self.assertEqual(len(ids), len(set(ids)))
        rules_by_id = {rule["id"]: rule for rule in rules}
        for rule_id in (
            "legacy-script-source-profile-selector",
            "numeric-workshop-runtime-dispatch",
        ):
            rule = rules_by_id[rule_id]
            self.assertEqual(rule["baseline_occurrences"], 0)
            self.assertEqual(rule["completion_target_occurrences"], 0)
            self.assertEqual(rule["completion_phase"], "r4")
            self.assertEqual(rule["allowed_files"], [])
        for rule in rules:
            self.assertIn(rule["role"], {"required", "inventory", "retirement"})
            if rule.get("classifications"):
                self.assertEqual(rule["role"], "inventory")
                self.assertIn(rule.get("metric"), {"classified-declarations", "local-alias-declarations"})
                for classification in rule["classifications"]:
                    for field in ("owner", "reason", "retirement", "scope", "declaration", "file"):
                        self.assertTrue(classification.get(field), f"missing classification {field}")
            self.assertEqual(rule["allowed_files"], sorted(rule["allowed_files"]))
            if "scope_files" in rule:
                self.assertEqual(rule["scope_files"], sorted(rule["scope_files"]))
            if rule["role"] == "required":
                self.assertNotIn("completion_phase", rule)
                self.assertEqual(
                    rule["completion_target_occurrences"],
                    rule["baseline_occurrences"],
                )
            elif rule["role"] == "inventory":
                self.assertNotIn("completion_phase", rule)
                self.assertNotIn("completion_target_occurrences", rule)
            else:
                self.assertIn(rule["completion_phase"], {"r4", "r5"})
                self.assertEqual(rule["completion_target_occurrences"], 0)
        image_blend_rule = rules_by_id["legacy-image-blend-product-owner"]
        self.assertEqual(image_blend_rule.get("scan_root"), "MyWallpaperX")
        self.assertNotIn("scope_files", image_blend_rule)
        for rule_id in (
            "base-layer-inline-effect-authority",
            "heuristic-shared-effect-texture-loading",
            "deprecated-direct-target-allocation",
            "sample-specific-product-dispatch",
        ):
            rule = rules_by_id[rule_id]
            self.assertEqual(rule["baseline_occurrences"], 0)
            self.assertEqual(rule["completion_target_occurrences"], 0)
            self.assertEqual(rule["completion_phase"], "r5")
            self.assertEqual(rule["allowed_files"], [])
            self.assertNotIn("scope_files", rule)
        self.assertNotIn(
            "scan_root", rules_by_id["sample-specific-product-dispatch"]
        )
        r5_retirement_rules = [
            rule for rule in rules
            if rule.get("role") == "retirement"
            and rule.get("completion_phase") == "r5"
        ]
        self.assertTrue(r5_retirement_rules)
        for rule in r5_retirement_rules:
            self.assertEqual(rule["baseline_occurrences"], 0)
            self.assertEqual(rule["completion_target_occurrences"], 0)
            self.assertEqual(rule["completion_phase"], "r5")
            self.assertEqual(rule["allowed_files"], [])
            self.assertNotIn("scope_files", rule)
        self.assertEqual(states, {"r4": "complete", "r5": "complete"})
        violations = render_chain_authority_violations(
            SCENE_SOURCE_ROOT,
            rules,
            REPOSITORY_ROOT,
        )
        self.assertEqual(
            violations,
            [],
            "Render-chain authority ratchet violations:\n" + "\n".join(violations),
        )

    def test_render_chain_declared_completion_state_meets_targets(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text(encoding="utf-8"))
        violations = render_chain_completion_violations(
            SCENE_SOURCE_ROOT,
            layout,
            REPOSITORY_ROOT,
        )
        self.assertEqual(
            violations,
            [],
            "Render-chain completion violations:\n" + "\n".join(violations),
        )

    def test_render_chain_ratchet_cannot_rise_above_committed_baseline(self) -> None:
        base_ref = validation_base()
        committed = committed_scene_layout(base_ref)
        if committed is None or "render_chain_authority_ratchet" not in committed:
            self.skipTest("the committed checkout predates the R4-0 authority ratchet")
        previous = {
            rule["id"]: rule
            for rule in committed["render_chain_authority_ratchet"]["rules"]
        }
        current = {
            rule["id"]: rule
            for rule in json.loads(SCENE_LAYOUT_PATH.read_text(encoding="utf-8"))[
                "render_chain_authority_ratchet"
            ]["rules"]
        }
        violations: list[str] = []
        old_contract = committed["render_chain_authority_ratchet"]
        new_contract = json.loads(SCENE_LAYOUT_PATH.read_text(encoding="utf-8"))[
            "render_chain_authority_ratchet"
        ]
        from script.governance.source_relocations import unchanged_source_relocations
        scene_prefix = "MyWallpaperX/Core/SteamWorkshopScene/"
        old_paths = {
            scene_prefix + path
            for rule in old_contract["rules"]
            for path in rule["allowed_files"]
        }
        moves = unchanged_source_relocations(
            REPOSITORY_ROOT, base_ref, old_paths,
            (path.relative_to(REPOSITORY_ROOT).as_posix()
             for path in SCENE_SOURCE_ROOT.rglob("*.swift")),
        )
        renamed_scene_files = {
            old.removeprefix(scene_prefix): new.removeprefix(scene_prefix)
            for old, new in moves.items()
        }
        fresh_relocations = [old for rule_id, old in previous.items()
                             if current.get(rule_id, {}).get("owner_relocation") is not None
                             and old.get("owner_relocation") is None]
        frozen_sources, current_snapshots, approved_design_docs = {}, {}, set()
        if fresh_relocations:
            roots = sorted({rule.get("scan_root", scene_prefix.rstrip("/")) for rule in fresh_relocations})
            frozen_sources = frozen_git_swift_sources(base_ref, roots)
            approved_design_docs = {area["designDoc"] for area in json.loads(
                (REPOSITORY_ROOT / "script/data/design_gated_areas.json").read_text())["areas"]
                if area["status"] == "approved"}
        old_states = old_contract.get("completion_state")
        if old_states is not None:
            new_states = new_contract["completion_state"]
            state_orders = {
                "r4": {"partial": 0, "complete": 1},
                "r5": {"not_started": 0, "partial": 1, "complete": 2},
            }
            for phase, order in state_orders.items():
                if order[new_states[phase]] < order[old_states[phase]]:
                    violations.append(f"{phase}: completion state regressed")
        for rule_id, old_rule in previous.items():
            new_rule = current.get(rule_id)
            if new_rule is None:
                violations.append(f"{rule_id}: committed rule was removed")
                continue
            correction_sources = {}
            if new_rule.get("passive_result_correction") is not None and old_rule.get("passive_result_correction") is None:
                for relative in new_rule["passive_result_correction"]["source_sha256"]:
                    path = SCENE_SOURCE_ROOT / relative
                    if path.is_file():
                        correction_sources[relative] = path.read_bytes().decode("utf-8")
            corrected_inventory = passive_result_inventory_correction_valid(old_rule, new_rule, correction_sources)
            violations.extend(classification_transition_violations(old_rule, new_rule, correction_sources))
            renamed_allowed = {
                renamed_scene_files.get(path, path)
                for path in old_rule["allowed_files"]
            }
            relocation_errors = []
            previous_sources, current_sources = {}, {}
            if new_rule.get("owner_relocation") is not None and old_rule.get("owner_relocation") is None:
                prefix = old_rule.get("scan_root", scene_prefix.rstrip("/")) + "/"
                previous_sources = {path.removeprefix(prefix): source for path, source in frozen_sources.items()
                                    if path.startswith(prefix)}
                if prefix not in current_snapshots:
                    root = REPOSITORY_ROOT / prefix
                    current_snapshots[prefix] = {path.relative_to(root).as_posix(): path.read_text()
                                                 for path in root.rglob("*.swift")}
                current_sources = dict(current_snapshots[prefix])
            relocation_errors = authority_relocation_transition_violations(
                old_rule, new_rule, previous_sources, current_sources,
                approved_design_docs=approved_design_docs)
            violations.extend(relocation_errors)
            exact_owner_relocated = (new_rule.get("owner_relocation") is not None
                                     and old_rule.get("owner_relocation") is None and not relocation_errors)
            if new_rule.get("capability_addition") is not None and old_rule.get("capability_addition") is None:
                for relative in set(old_rule["allowed_files"]) | {"Format/SceneWebMContainer.swift"}:
                    source = subprocess.run(
                        ["git", "show", f"{base_ref}:{scene_prefix}{relative}"], cwd=REPOSITORY_ROOT,
                        capture_output=True, text=True, check=False)
                    if source.returncode == 0:
                        previous_sources[relative] = source.stdout
                current_sources = {path.relative_to(SCENE_SOURCE_ROOT).as_posix(): path.read_bytes().decode("utf-8")
                                   for path in SCENE_SOURCE_ROOT.rglob("*.swift")}
            elif new_rule.get("capability_addition") is not None:
                path = SCENE_SOURCE_ROOT / "Format/SceneWebMContainer.swift"
                if path.is_file():
                    current_sources["Format/SceneWebMContainer.swift"] = path.read_bytes().decode("utf-8")
            current_sources.update(correction_sources)
            addition_errors = capability_addition_transition_violations(
                old_rule, new_rule, previous_sources, current_sources)
            violations.extend(addition_errors)
            exact_capability_added = (new_rule.get("capability_addition") is not None
                                     and old_rule.get("capability_addition") is None and not addition_errors)
            if int(new_rule["baseline_occurrences"]) > int(old_rule["baseline_occurrences"]) and not exact_capability_added:
                violations.append(f"{rule_id}: baseline occurrence increased")
            new_allowed = set(new_rule["allowed_files"])
            new_only_allowed = new_allowed - renamed_allowed
            old_only_allowed = renamed_allowed - new_allowed
            preexisting_new_allowed = all(
                subprocess.run(
                    [
                        "git", "cat-file", "-e",
                        f"{base_ref}:MyWallpaperX/Core/SteamWorkshopScene/{path}",
                    ],
                    cwd=REPOSITORY_ROOT,
                    check=False,
                    capture_output=True,
                ).returncode == 0
                for path in new_only_allowed
            )
            removed_old_allowed = all(
                not (SCENE_SOURCE_ROOT / path).exists()
                for path in old_only_allowed
            )
            inventory_consolidated_without_growth = (
                old_rule.get("role") == "inventory"
                and int(new_rule["baseline_occurrences"])
                    <= int(old_rule["baseline_occurrences"])
                and len(new_allowed) <= len(renamed_allowed)
                and bool(new_only_allowed)
                and bool(old_only_allowed)
                and preexisting_new_allowed
                and removed_old_allowed
            )
            if (
                not new_allowed.issubset(renamed_allowed)
                and not inventory_consolidated_without_growth
                and not exact_owner_relocated
                and not exact_capability_added
                and not corrected_inventory
            ):
                violations.append(f"{rule_id}: allowed file set increased")
            renamed_scope = {
                renamed_scene_files.get(path, path)
                for path in old_rule.get("scope_files", [])
            }
            if not set(new_rule.get("scope_files", [])).issubset(renamed_scope):
                violations.append(f"{rule_id}: scope file set increased")
            old_role = old_rule.get("role")
            if old_role == "required" and new_rule.get("role") != "required":
                violations.append(f"{rule_id}: required rule was weakened")
            if old_role == "retirement" and new_rule.get("role") != "retirement":
                violations.append(f"{rule_id}: retirement rule was weakened")
            if old_rule.get("completion_phase") is not None:
                if new_rule.get("completion_phase") != old_rule["completion_phase"]:
                    violations.append(f"{rule_id}: completion phase changed")
                if new_rule.get("completion_target_occurrences") is None:
                    violations.append(f"{rule_id}: completion target was removed")
                elif int(new_rule["completion_target_occurrences"]) > int(
                    old_rule["completion_target_occurrences"]
                ):
                    violations.append(f"{rule_id}: completion target increased")
            reaches_retirement_target = (
                old_rule.get("role") == "retirement"
                and int(new_rule["baseline_occurrences"])
                    == int(new_rule["completion_target_occurrences"])
                and not new_rule.get("allowed_files")
                and not new_rule.get("scope_files")
                and int(old_rule["baseline_occurrences"])
                    >= int(new_rule["baseline_occurrences"])
            )
            definition_moved_without_authority_growth = (
                old_rule.get("role") == "inventory"
                and int(new_rule["baseline_occurrences"])
                    == int(old_rule["baseline_occurrences"])
                and (
                    new_allowed == renamed_allowed
                    or inventory_consolidated_without_growth
                    or exact_owner_relocated
                    or corrected_inventory
                )
                and set(new_rule.get("scope_files", [])) == renamed_scope
            )
            if not reaches_retirement_target and not definition_moved_without_authority_growth:
                for field in ("pattern", "start_marker", "end_marker"):
                    if new_rule.get(field) != old_rule.get(field):
                        violations.append(f"{rule_id}: {field} changed")
        self.assertEqual(violations, [])

    def test_ci_base_rejects_committed_receipt_tampering_and_invalid_base(self) -> None:
        with isolated_git_fixture(prefix="mwx-authority-ci-base-") as root:
            def git(*arguments: str) -> str:
                return subprocess.run(["git", *arguments], cwd=root, check=True,
                                      capture_output=True, text=True).stdout.strip()
            git("init", "--quiet")
            git("config", "user.name", "Ratchet Fixture")
            git("config", "user.email", "ratchet@example.invalid")
            scene = root / "MyWallpaperX/Core/SteamWorkshopScene"
            scene.mkdir(parents=True)
            source = "func draw() { mainPass.encoder(); frame.mainPass.encoder() }\n"
            (scene / "Origin.swift").write_text(source)
            (scene / "Stable.swift").write_text(source)
            path = root / "script/data/scene_source_layout.json"
            path.parent.mkdir(parents=True, exist_ok=True)
            design_doc = "docs/scene/architecture/runtime-architecture.md"
            (path.parent / "design_gated_areas.json").write_text(json.dumps({"areas": [
                {"status": "approved", "designDoc": design_doc}]}))
            prior_rule = {"id": "main-pass-writers", "role": "inventory",
                          "pattern": r"(?:\bmainPass|\bframe\.mainPass)\.encoder\(\)",
                          "baseline_occurrences": 4, "allowed_files": ["Origin.swift", "Stable.swift"]}
            path.write_text(json.dumps({"render_chain_authority_ratchet": {"rules": [prior_rule]}}))
            git("add", "script/data/scene_source_layout.json", "script/data/design_gated_areas.json",
                "MyWallpaperX/Core/SteamWorkshopScene/Origin.swift", "MyWallpaperX/Core/SteamWorkshopScene/Stable.swift")
            git("commit", "--quiet", "-m", "before owner relocation")
            rule = {**prior_rule, "allowed_files": ["Owner.swift", "Stable.swift"]}
            rule["owner_relocation"] = {
                "from_file": "Origin.swift", "to_file": "Owner.swift",
                "from_contract_sha256": authority_metric_digest(prior_rule),
                "to_contract_sha256": authority_metric_digest(rule),
                "design_doc": design_doc,
                "owner": "variant preparation", "reason": "original committed receipt",
                "retirement": "retire only after all calls disappear",
            }
            layout = {"render_chain_authority_ratchet": {"rules": [rule]}}
            (scene / "Origin.swift").unlink()
            (scene / "Owner.swift").write_text(source.replace("draw()", "drawParticles()"))
            path.write_text(json.dumps(layout))
            with patch.dict(globals(), REPOSITORY_ROOT=root, SCENE_SOURCE_ROOT=scene, SCENE_LAYOUT_PATH=path):
                with patch.dict(os.environ, MWX_VALIDATION_BASE="HEAD"):
                    self.test_render_chain_ratchet_cannot_rise_above_committed_baseline()
            git("add", "script/data/scene_source_layout.json", "MyWallpaperX/Core/SteamWorkshopScene/Origin.swift",
                "MyWallpaperX/Core/SteamWorkshopScene/Owner.swift")
            git("commit", "--quiet", "-m", "original receipt")
            original = git("rev-parse", "HEAD")
            rule["owner_relocation"]["reason"] = "rewritten in a later commit"
            path.write_text(json.dumps(layout))
            git("add", "script/data/scene_source_layout.json")
            git("commit", "--quiet", "-m", "tamper receipt")
            with patch.dict(globals(), REPOSITORY_ROOT=root, SCENE_SOURCE_ROOT=scene,
                            SCENE_LAYOUT_PATH=path):
                with patch.dict(os.environ, MWX_VALIDATION_BASE="HEAD"):
                    self.test_render_chain_ratchet_cannot_rise_above_committed_baseline()
                with patch.dict(os.environ, MWX_VALIDATION_BASE=original):
                    with self.assertRaisesRegex(AssertionError, "committed owner relocation"):
                        self.test_render_chain_ratchet_cannot_rise_above_committed_baseline()
                with patch.dict(os.environ, MWX_VALIDATION_BASE="missing-base-ref"):
                    with self.assertRaises(subprocess.CalledProcessError):
                        committed_scene_layout()

    def test_owner_relocation_preserves_calls_and_refuses_forged_receipts(self) -> None:
        cases = (
            ("bounded-frontend-product-entry", r"SceneAuthoredShaderFrontend\.compile\(",
             'SceneAuthoredShaderFrontend.compile(vertexSource: "a", fragmentSource: make("b"))'),
            ("main-pass-writers", r"(?:\bmainPass|\bframe\.mainPass)\.encoder\(\)",
             "mainPass.encoder()\nframe.mainPass.encoder()"),
        )
        approved = {"docs/scene/architecture/runtime-architecture.md"}
        for rule_id, pattern, call in cases:
            with self.subTest(rule=rule_id):
                old = {"id": rule_id, "role": "inventory", "pattern": pattern,
                       "baseline_occurrences": 2 * len(call.splitlines()),
                       "allowed_files": ["Origin.swift", "Stable.swift"]}
                new = {**old, "allowed_files": ["Destination.swift", "Stable.swift"]}
                new["owner_relocation"] = {
                    "from_file": "Origin.swift", "to_file": "Destination.swift",
                    "from_contract_sha256": authority_metric_digest(old),
                    "to_contract_sha256": authority_metric_digest(new), "design_doc": next(iter(approved)),
                    "owner": "render preparation", "reason": "whole call inventory moved",
                    "retirement": "retire only after all calls disappear"}
                previous = {"Origin.swift": call, "Stable.swift": call}
                current = {"Origin.swift": "struct Retained {}", "Destination.swift": call, "Stable.swift": call}
                def validate(before, after, old_sources, new_sources):
                    return authority_relocation_transition_violations(
                        before, after, old_sources, new_sources, approved_design_docs=approved)
                self.assertEqual(validate(old, new, previous, current), [])
                self.assertTrue(authority_relocation_transition_violations(old, new, previous, current))
                self.assertTrue(validate(old, new, {**previous, "Third.swift": call}, current))
                changed_call = call.replace('"a"', '"changed"').replace("encoder()", "encoder(depthTexture: target)")
                for path in ("Destination.swift", "Stable.swift"):
                    self.assertTrue(validate(old, new, previous, {**current, path: changed_call}))
                for path in ("Destination.swift", "Third.swift", "Origin.swift"):
                    self.assertTrue(validate(old, new, previous, {**current, path: call + "\n" + call}))
                for field, value in (("id", "another-inventory"), ("role", "retirement"), ("pattern", "compile"),
                                     ("scope_files", ["Destination.swift"]), ("scan_root", "Other"),
                                     ("start_marker", "START"), ("end_marker", "END"),
                                     ("baseline_occurrences", 5), ("allowed_files", ["Destination.swift", "Third.swift"])):
                    altered = copy.deepcopy(new)
                    altered[field] = value
                    altered["owner_relocation"]["to_contract_sha256"] = authority_metric_digest(altered)
                    self.assertTrue(validate(old, altered, previous, current))
                for field in ("from_contract_sha256", "to_contract_sha256", "from_file", "to_file", "design_doc", "owner"):
                    altered = copy.deepcopy(new)
                    altered["owner_relocation"][field] = "" if field == "owner" else "forged"
                    self.assertTrue(validate(old, altered, previous, current))
                self.assertEqual(validate(new, copy.deepcopy(new), {}, {}), [])
                for field, changed in (("pattern", "compile"), ("scope_files", ["Destination.swift"]),
                                       ("allowed_files", ["Destination.swift", "NewOwner.swift"])):
                    altered = copy.deepcopy(new); altered[field] = changed
                    self.assertTrue(validate(new, altered, {}, {}))
                for action in ("rewrite", "delete"):
                    altered = copy.deepcopy(new)
                    if action == "rewrite":
                        altered["owner_relocation"]["reason"] = "rewrite a committed receipt"
                    else:
                        del altered["owner_relocation"]
                    self.assertTrue(validate(new, altered, {}, {}))
                retired = {**new, "baseline_occurrences": 0, "allowed_files": []}
                del retired["owner_relocation"]
                self.assertEqual(validate(new, retired, {}, {}), [])
                self.assertTrue(validate(retired, new, previous, current))
                bounded_old = {**old, "scan_root": "Product", "scope_files": [
                    "Origin.swift", "Destination.swift", "Stable.swift"], "start_marker": "START", "end_marker": "END"}
                bounded_new = {**new, **{key: bounded_old[key] for key in (
                    "scan_root", "scope_files", "start_marker", "end_marker")}}
                bounded_new["owner_relocation"] = {**new["owner_relocation"],
                    "from_contract_sha256": authority_metric_digest(bounded_old),
                    "to_contract_sha256": authority_metric_digest(bounded_new)}
                bounded_previous = {path: "START\n" + source + "\nEND\n" + call for path, source in {
                    **previous, "Destination.swift": "", "Outside.swift": call}.items()}
                bounded_current = {path: "START\n" + source + "\nEND\n" + call for path, source in {
                    **current, "Outside.swift": call}.items()}
                self.assertEqual(validate(bounded_old, bounded_new, bounded_previous, bounded_current), [])

    def test_render_chain_ratchet_rejects_new_owner_recovery_and_selector(self) -> None:
        rules = [
            {
                "id": "owner",
                "pattern": r"OWNER\(",
                "baseline_occurrences": 1,
                "allowed_files": ["Owner.swift"],
            },
            {
                "id": "recovery",
                "pattern": r"^    case [A-Za-z]+$",
                "baseline_occurrences": 1,
                "allowed_files": ["Recovery.swift"],
                "scope_files": ["Recovery.swift"],
            },
            {
                "id": "selector",
                "pattern": r"workshop/[0-9]+",
                "baseline_occurrences": 1,
                "allowed_files": ["Selector.swift"],
            },
            {
                "id": "product-wide",
                "pattern": r"RETIRED_OWNER",
                "baseline_occurrences": 0,
                "allowed_files": [],
                "scan_root": "Product",
            },
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Product").mkdir()
            (root / "Owner.swift").write_text(
                "OWNER()\n// OWNER() is documentation only.\n",
                encoding="utf-8",
            )
            (root / "Recovery.swift").write_text(
                "enum Recovery {\n    case iris\n}\n",
                encoding="utf-8",
            )
            (root / "Selector.swift").write_text(
                'let path = "workshop/123/effect.json"\n',
                encoding="utf-8",
            )
            self.assertEqual(
                render_chain_authority_violations(root, rules, root),
                [],
            )

            (root / "Unexpected.swift").write_text(
                'OWNER()\nlet path = "workshop/456/effect.json"\n',
                encoding="utf-8",
            )
            (root / "Recovery.swift").write_text(
                "enum Recovery {\n    case iris\n    case shine\n}\n",
                encoding="utf-8",
            )
            (root / "Product/Unexpected.swift").write_text(
                "RETIRED_OWNER\n",
                encoding="utf-8",
            )
            violations = render_chain_authority_violations(root, rules, root)
            self.assertTrue(any(value.startswith("owner:") for value in violations))
            self.assertTrue(any(value.startswith("recovery:") for value in violations))
            self.assertTrue(any(value.startswith("selector:") for value in violations))
            self.assertTrue(
                any(value.startswith("product-wide:") for value in violations)
            )

    def test_passive_declaration_classification_preserves_global_analyzer_discovery(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text())
        rule = copy.deepcopy(next(rule for rule in layout["render_chain_authority_ratchet"]["rules"]
                                  if rule.get("metric") == "classified-declarations"))
        rule.update(baseline_occurrences=0, allowed_files=[])
        classification = rule["classifications"][0]
        rule["classifications"] = [classification]
        declaration = classification["declaration"]
        positive = "#if DEBUG\nfinal class SceneDebugFrameCapture {\n" + declaration + "\n}\n#endif\n"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / classification["file"]
            source.parent.mkdir(parents=True)
            source.write_text(positive)
            self.assertEqual(render_chain_authority_violations(root, [rule]), [])
            source.write_text(positive.replace(declaration, 'let message = """\n#endif\n"""\n' + declaration))
            self.assertEqual(render_chain_authority_violations(root, [rule]), [])
            mutations = {
                "same-file analyzer": positive.replace("\n}\n", "\nstruct NewAdmission {}\n}\n"),
                "method in passive enum": positive.replace("rejected(String) }", "rejected(String); func resolve() {} }"),
                "state in passive enum": positive.replace("rejected(String) }", "rejected(String); static var count = 0 }"),
                "changed condition": positive.replace("#if DEBUG", "#if RELEASE"),
                "alternate branch": positive.replace("#if DEBUG", "#if DEBUG\n#else"),
                "changed owner": positive.replace("SceneDebugFrameCapture", "OtherCapture"),
                "nested scope": positive.replace(declaration, "func nested() { " + declaration + " }"),
                "removed declaration": positive.replace(declaration, ""),
                "signature in string": positive.replace(declaration, 'let text = "' + declaration + '"'),
                "fake conditional in string": positive.replace("#if DEBUG\n", "", 1).replace(
                    "\n#endif\n", "\n").replace(declaration, 'let message = """\n#if DEBUG\n"""\n' + declaration),
            }
            for name, content in mutations.items():
                with self.subTest(name=name):
                    source.write_text(content)
                    self.assertTrue(render_chain_authority_violations(root, [rule]))
            source.write_text(positive)
            (root / "New.swift").write_text("struct NewAdmission {}\n")
            self.assertTrue(render_chain_authority_violations(root, [rule]))
            (root / "New.swift").write_text("extension SceneDebugFrameCapture.Admission { func resolve() {} }\n")
            self.assertTrue(render_chain_authority_violations(root, [rule]))
            (root / "New.swift").write_text("extension SceneDebugFrameCapture.`Admission` { func resolve() {} }\n")
            self.assertTrue(render_chain_authority_violations(root, [rule]))
            (root / "New.swift").write_text("typealias ResultType = SceneDebugFrameCapture.Admission\nextension ResultType { func resolve() {} }\n")
            self.assertTrue(render_chain_authority_violations(root, [rule]))
            (root / "New.swift").write_text("typealias Holder = SceneDebugFrameCapture\n")
            (root / "Alias.swift").write_text("typealias ResultType = Holder.Admission\n")
            (root / "Extension.swift").write_text("extension ResultType { func resolve() {} }\n")
            self.assertTrue(any("New.swift: typealias" in value for value in
                                render_chain_authority_violations(root, [rule])))

        # The Session result is a second concrete passive value, not a file or
        # suffix exemption. Exercise its real owner and all three allowed cases.
        rule = copy.deepcopy(next(value for value in layout["render_chain_authority_ratchet"]["rules"]
                                  if value["id"] == "shape-derived-analyzer-fleet"))
        value = rule["classifications"][-1]
        rule.update(baseline_occurrences=0, allowed_files=[], classifications=[value])
        positive = "nonisolated struct SceneUserShortcutInputState {\n" + value["declaration"] + "\n}\n"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); source = root / value["file"]
            source.parent.mkdir(parents=True); source.write_text(positive)
            self.assertEqual(render_chain_authority_violations(root, [rule]), [])
            for content in (
                positive.replace("revoked }", "revoked; func consume() {} }"),
                positive.replace("revoked }", "revoked; static var count = 0 }"),
                positive.replace("duplicate", "other"),
                positive + "enum OtherAdmission { case allowed }\n",
                positive + "extension SceneUserShortcutInputState.Admission { func consume() {} }\n",
                positive + "typealias Result = SceneUserShortcutInputState.Admission\n",
            ):
                source.write_text(content)
                self.assertTrue(render_chain_authority_violations(root, [rule]))

    def test_local_alias_metric_rejects_new_owners_and_unclassified_references(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text())
        rule = next(rule for rule in layout["render_chain_authority_ratchet"]["rules"]
                    if rule.get("metric") == "local-alias-declarations")
        classification = rule["classifications"][0]
        declaration = classification["declaration"]
        body = declaration + "\nlet texture = dependencyEffect?.texture\n"
        def wrapped(body: str) -> str:
            return "struct SceneImageLayerCompositor {\nfunc drawOutcome() {\n" + body + "\n}\n}\n"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / classification["file"]
            source.parent.mkdir(parents=True)
            source.write_text(wrapped(body))
            self.assertEqual(render_chain_authority_violations(root, [rule]), [])
            source.write_text(wrapped(body + "let second = dependencyEffect?.texture\n"))
            self.assertEqual(render_chain_authority_violations(root, [rule]), [])
            mutations = {
                "second declaration": wrapped(body + declaration),
                "mutable alias": wrapped(body.replace("let dependencyEffect", "var dependencyEffect")),
                "different producer": wrapped(body.replace("dependencyEffects.first", "otherEffects.first")),
                "extended producer": wrapped(body.replace("dependencyEffects.first", "dependencyEffects.first ?? other")),
                "new unknown read": wrapped(body + "consume(dependencyEffect)"),
                "property owner": wrapped(body) + "struct Other { let dependencyEffect: Int }",
                "outside scope": wrapped(body) + "let other = dependencyEffect?.texture",
                "wrong owning function": wrapped(body).replace("func drawOutcome", "func other"),
                "nested declaration": wrapped("if enabled { " + body + " }"),
                "member reference": wrapped(body + "let other = request.dependencyEffect?.texture"),
                "assignment": wrapped(body + "dependencyEffect?.texture = replacement"),
                "compound assignment": wrapped(body + "dependencyEffect?.blendMode %= 2"),
                "indexed assignment": wrapped(body + "dependencyEffect?.texture[0] = replacement"),
                "inout": wrapped(body + "mutate(&dependencyEffect?.texture)"),
            }
            for name, content in mutations.items():
                with self.subTest(name=name):
                    source.write_text(content)
                    self.assertTrue(render_chain_authority_violations(root, [rule]))
            source.write_text(wrapped(body))
            (root / "New.swift").write_text("let dependencyEffect = other.first\n")
            self.assertTrue(render_chain_authority_violations(root, [rule]))

    def test_classification_migration_binds_both_measured_contracts(self) -> None:
        # Protocol counterexamples must not depend on whether the repository's
        # first migration has already been committed. The separate live ratchet
        # test checks the selected Git base against the real current inventory.
        for metric in ("classified-declarations", "local-alias-declarations"):
            old = {
                "id": "fixture-inventory", "role": "inventory",
                "pattern": "fixtureOwner", "baseline_occurrences": 5,
                "allowed_files": ["Owner.swift"],
            }
            new = copy.deepcopy(old)
            new.update(metric=metric, baseline_occurrences=1, classifications=[{
                "declaration": "let fixtureOwner = request.owners.first",
            }])
            new["classification_migration"] = {
                "from_contract_sha256": authority_metric_digest(old),
                "to_contract_sha256": authority_metric_digest(new),
                "design_doc": "docs/development/structural-governance-design.md",
                "owner": "fixture owner", "reason": "reviewed metric migration",
                "retirement": "remove with the retired inventory",
            }
            self.assertEqual(classification_transition_violations(old, new), [])
            self.assertEqual(classification_transition_violations(new, copy.deepcopy(new)), [])
            for digest in ("from_contract_sha256", "to_contract_sha256"):
                invalid = copy.deepcopy(new)
                invalid["classification_migration"][digest] = "0" * 64
                self.assertTrue(classification_transition_violations(old, invalid))
            altered = copy.deepcopy(new)
            altered["classifications"][0]["declaration"] += " changed"
            self.assertTrue(classification_transition_violations(old, altered))
            altered["classification_migration"]["to_contract_sha256"] = authority_metric_digest(altered)
            self.assertTrue(classification_transition_violations(new, altered))
            retired = copy.deepcopy(old)
            retired["role"] = "retirement"
            self.assertTrue(classification_transition_violations(retired, new))
            removed = copy.deepcopy(new)
            del removed["classification_migration"]
            self.assertTrue(classification_transition_violations(new, removed))
            reopened = copy.deepcopy(altered)
            reopened["classification_migration"]["from_contract_sha256"] = authority_metric_digest(removed)
            reopened["classification_migration"]["to_contract_sha256"] = authority_metric_digest(reopened)
            self.assertTrue(classification_transition_violations(removed, reopened))
            for field, value in (("pattern", "NEVER"), ("scan_root", "Elsewhere"),
                                 ("scope_files", ["Only.swift"]), ("start_marker", "START"),
                                 ("end_marker", "END")):
                with self.subTest(field=field):
                    narrowed = copy.deepcopy(new)
                    narrowed[field] = value
                    self.assertTrue(classification_transition_violations(new, narrowed))
                    narrowed["classification_migration"]["to_contract_sha256"] = authority_metric_digest(narrowed)
                    self.assertTrue(classification_transition_violations(old, narrowed))
            shrunk = copy.deepcopy(new)
            shrunk["baseline_occurrences"] -= 1
            self.assertEqual(classification_transition_violations(new, shrunk), [])
            retired = copy.deepcopy(new)
            retired.update(classifications=[], baseline_occurrences=0, allowed_files=[])
            del retired["classification_migration"]
            self.assertEqual(classification_transition_violations(new, retired), [])
            reopened["classification_migration"]["from_contract_sha256"] = authority_metric_digest(retired)
            self.assertTrue(classification_transition_violations(retired, reopened))

        live = copy.deepcopy(next(rule for rule in json.loads(SCENE_LAYOUT_PATH.read_text())[
            "render_chain_authority_ratchet"]["rules"] if rule["id"] == "shape-derived-analyzer-fleet"))
        # This fixture models the historical 66-declaration correction;
        # later owner retirement changes the live inventory independently.
        live["baseline_occurrences"] = 66
        before = copy.deepcopy(live)
        del before["passive_result_correction"]
        before["classifications"].pop()
        origin = "Compilation/Material/SceneResolvedMaterialExecutionCapability.swift"
        destination = "Runtime/Frame/SceneResolvedMaterialPreparedFrameInput.swift"
        before["allowed_files"] = sorted(origin if path == destination else path for path in live["allowed_files"])
        sources = {path: (SCENE_SOURCE_ROOT / path).read_bytes().decode("utf-8")
                   for path in live["passive_result_correction"]["source_sha256"]}
        # This copied fixture models one measured transaction; the registered
        # historical receipt stays immutable as its production sources evolve.
        live["passive_result_correction"]["source_sha256"] = {
            path: hashlib.sha256(source.encode()).hexdigest() for path, source in sources.items()
        }
        live["passive_result_correction"]["from_contract_sha256"] = authority_metric_digest(before)
        live["passive_result_correction"]["to_contract_sha256"] = authority_metric_digest(live)
        self.assertTrue(passive_result_inventory_correction_valid(before, live, sources))
        self.assertEqual(classification_transition_violations(before, live, sources), [])
        self.assertEqual(classification_transition_violations(live, copy.deepcopy(live)), [])
        for key, replacement in (("baseline_occurrences", 67), ("pattern", "NEVER"),
                                 ("allowed_files", live["allowed_files"] + ["New.swift"])):
            changed = copy.deepcopy(live); changed[key] = replacement
            changed["passive_result_correction"]["to_contract_sha256"] = authority_metric_digest(changed)
            self.assertTrue(classification_transition_violations(before, changed, sources))
        changed = copy.deepcopy(live)
        changed["classifications"][-1]["declaration"] = "enum Admission { case allowed }"
        changed["passive_result_correction"]["to_contract_sha256"] = authority_metric_digest(changed)
        self.assertTrue(classification_transition_violations(before, changed, sources))
        changed = copy.deepcopy(live); changed["passive_result_correction"]["source_sha256"][origin] = "0" * 64
        self.assertTrue(classification_transition_violations(before, changed, sources))
        self.assertTrue(classification_transition_violations(live, changed, sources))
        self.assertTrue(classification_transition_violations(before, live))
        drifted_sources = {**sources, origin: sources[origin] + "\n// fixture source drift\n"}
        self.assertFalse(passive_result_inventory_correction_valid(before, live, drifted_sources))
        self.assertTrue(classification_transition_violations(before, live, drifted_sources))

    def test_capability_addition_binds_exact_source_and_cannot_reopen_growth(self) -> None:
        old = next(rule for rule in json.loads(SCENE_LAYOUT_PATH.read_text())["render_chain_authority_ratchet"]["rules"]
                   if rule["id"] == "shape-derived-analyzer-fleet")
        old = {**old, "baseline_occurrences": 65, "allowed_files": ["Legacy.swift"], "classifications": []}
        old.pop("capability_addition", None)
        file = "Format/SceneWebMContainer.swift"
        source = "nonisolated enum SceneWebMContainer {\n    private struct Parser { func read() {} }\n}\n"
        previous = {"Legacy.swift": "\n".join(f"struct Legacy{i}Parser {{}}" for i in range(65))}
        current = {**previous, file: source}
        new = {**old, "baseline_occurrences": 66, "allowed_files": [file, "Legacy.swift"]}
        new["capability_addition"] = {
            "file": file, "scope": [{"kind": "enum", "name": "SceneWebMContainer"}],
            "declaration": "private struct Parser", "source_sha256": hashlib.sha256(source.encode()).hexdigest(),
            "from_contract_sha256": authority_metric_digest(old), "to_contract_sha256": authority_metric_digest(new),
            "design_doc": "docs/scene/architecture/runtime-architecture.md", "design_area": "scene-embedded-webm-video",
            "owner": "format preparation", "reason": "public container capability", "retirement": "complete inventory retirement",
        }
        self.assertEqual(capability_addition_transition_violations(old, new, previous, current), [])
        for field in new["capability_addition"]:
            changed = copy.deepcopy(new)
            changed["capability_addition"].pop(field)
            self.assertTrue(capability_addition_transition_violations(old, changed, previous, current), field)
        for field in ("from_contract_sha256", "to_contract_sha256", "source_sha256", "design_doc", "design_area", "file"):
            changed = copy.deepcopy(new); changed["capability_addition"][field] = "forged"
            self.assertTrue(capability_addition_transition_violations(old, changed, previous, current), field)
        for mutation in (source + "\nstruct ExtraParser {}", source.replace("SceneWebMContainer", "OtherOwner"),
                         source.replace("    private struct", "#if DEBUG\n    private struct").replace("\n}", "\n#endif\n}")):
            changed = copy.deepcopy(new)
            changed["capability_addition"]["source_sha256"] = hashlib.sha256(mutation.encode()).hexdigest()
            self.assertTrue(capability_addition_transition_violations(old, changed, previous, {**current, file: mutation}))
        for sources in ({**current, "Extra.swift": "struct ExtraParser {}"}, previous,
                        {**current, "Legacy.swift": previous["Legacy.swift"] + "\nstruct ExtraParser {}"}):
            self.assertTrue(capability_addition_transition_violations(old, new, previous, sources))
        self.assertTrue(capability_addition_transition_violations(old, new, {**previous, file: "struct Prior {}"}, current))
        for field, value in (("baseline_occurrences", 67), ("allowed_files", [file, "Legacy.swift", "Extra.swift"]),
                             ("scope_files", [file]), ("pattern", "NEVER"), ("classifications", [])):
            changed = copy.deepcopy(new); changed[field] = value
            if field == "classifications": changed[field] = [{"file": file}]
            changed["capability_addition"]["to_contract_sha256"] = authority_metric_digest(changed)
            self.assertTrue(capability_addition_transition_violations(old, changed, previous, current), field)
            self.assertTrue(capability_addition_transition_violations(new, changed, {}, {}), field)
        self.assertEqual(capability_addition_transition_violations(new, copy.deepcopy(new), {}, current), [])
        self.assertEqual(capability_addition_transition_violations(new, copy.deepcopy(new), {},
                         {**current, file: source.replace("func read() {}", "func read() { let fixed = 1 }")}), [])
        self.assertTrue(capability_addition_transition_violations(new, copy.deepcopy(new), {},
                        {**current, file: source.replace("SceneWebMContainer", "OtherOwner")}))
        for action in ("remove", "rewrite"):
            changed = copy.deepcopy(new)
            if action == "remove": del changed["capability_addition"]
            else: changed["capability_addition"]["reason"] = "rewritten receipt"
            self.assertTrue(capability_addition_transition_violations(new, changed, {}, {}))
        retired = {**new, "baseline_occurrences": 0, "allowed_files": [], "classifications": []}
        del retired["capability_addition"]
        self.assertEqual(capability_addition_transition_violations(new, retired, {}, {}), [])
        self.assertTrue(capability_addition_transition_violations(retired, new, {}, current))

    def test_capability_addition_missing_receipt_cannot_raise_live_ratchet(self) -> None:
        layout = json.loads(SCENE_LAYOUT_PATH.read_text())
        rule = next(rule for rule in layout["render_chain_authority_ratchet"]["rules"]
                    if rule["id"] == "shape-derived-analyzer-fleet")
        committed = next(rule for rule in committed_scene_layout()["render_chain_authority_ratchet"]["rules"]
                         if rule["id"] == "shape-derived-analyzer-fleet")
        message = "committed capability receipt" if "capability_addition" in committed else "baseline occurrence increased"
        # Isolate this committed receipt's removal from an independent live
        # passive-result/path correction, which has its own tampering cases.
        rule.clear()
        rule.update(copy.deepcopy(committed))
        rule.pop("capability_addition", None)
        if "capability_addition" not in committed:
            rule["baseline_occurrences"] = committed["baseline_occurrences"] + 1
        with tempfile.TemporaryDirectory(prefix="mwx-capability-receipt-") as temporary:
            path = Path(temporary) / "layout.json"
            path.write_text(json.dumps(layout))
            with patch.dict(globals(), SCENE_LAYOUT_PATH=path):
                with self.assertRaisesRegex(AssertionError, message):
                    self.test_render_chain_ratchet_cannot_rise_above_committed_baseline()

    def test_render_chain_completion_distinguishes_inventory_from_retirement(self) -> None:
        rules = [
            {
                "id": "inventory",
                "role": "inventory",
                "pattern": r"INVENTORY\(",
                "baseline_occurrences": 1,
                "allowed_files": ["Inventory.swift"],
            },
            {
                "id": "retirement",
                "role": "retirement",
                "pattern": r"OWNER\(",
                "baseline_occurrences": 1,
                "completion_phase": "r4",
                "completion_target_occurrences": 0,
                "allowed_files": ["Owner.swift"],
            },
        ]
        layout = {
            "render_chain_authority_ratchet": {
                "completion_state": {"r4": "partial", "r5": "not_started"},
                "rules": rules,
            }
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Inventory.swift").write_text("INVENTORY()\n", encoding="utf-8")
            (root / "Owner.swift").write_text("OWNER()\n", encoding="utf-8")
            self.assertEqual(render_chain_completion_violations(root, layout), [])

            layout["render_chain_authority_ratchet"]["completion_state"]["r4"] = (
                "complete"
            )
            violations = render_chain_completion_violations(root, layout)
            self.assertTrue(any(value.startswith("retirement:") for value in violations))

            (root / "Owner.swift").write_text("// retired\n", encoding="utf-8")
            rules[1]["baseline_occurrences"] = 0
            rules[1]["allowed_files"] = []
            self.assertEqual(render_chain_completion_violations(root, layout), [])

            layout["render_chain_authority_ratchet"]["completion_state"] = {
                "r4": "partial",
                "r5": "complete",
            }
            violations = render_chain_completion_violations(root, layout)
            self.assertIn("r5: cannot start before r4 is complete", violations)

    def test_relative_markdown_links_and_fragments_in_documentation_exist(self) -> None:
        missing = relative_link_violations(REPOSITORY_ROOT, managed_documents(REPOSITORY_ROOT))
        self.assertEqual(missing, [], "Invalid relative Markdown links:\n" + "\n".join(missing))

    def test_render_chain_scan_preserves_rule_ranges_and_refreshes_between_calls(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "Owner.swift"
            source.write_text("FIRST\nOWNER()\nSECOND\nOWNER()\nEND\n// OWNER()\n")
            rules = [
                {"id": "first", "pattern": "OWNER", "allowed_files": ["Owner.swift"],
                 "baseline_occurrences": 1, "start_marker": "FIRST", "end_marker": "SECOND"},
                {"id": "second", "pattern": "OWNER", "allowed_files": ["Owner.swift"],
                 "baseline_occurrences": 1, "start_marker": "SECOND", "end_marker": "END"},
            ]
            self.assertEqual(render_chain_authority_violations(root, rules), [])
            source.write_text("FIRST\nOWNER()\nSECOND\nOWNER()\nOWNER()\nEND\n")
            violations = render_chain_authority_violations(root, rules)
            self.assertEqual(len(violations), 1)
            self.assertIn("second: occurrences 2 != baseline 1", violations[0])

    def test_documentation_links_include_untracked_but_exclude_ignored_artifacts(self) -> None:
        with isolated_git_fixture() as root:
            subprocess.run(["git", "init", "--quiet"], cwd=root, check=True, capture_output=True)
            (root / ".gitignore").write_text("docs/evidence/\n")
            (root / "docs/evidence").mkdir(parents=True)
            (root / "docs/evidence/ignored.md").write_text("[ignored broken link](missing.md)")
            (root / "docs/one.md").write_text("[two](two.md)")
            (root / "docs/two.md").write_text("# Two\n")
            with patch(__name__ + ".REPOSITORY_ROOT", root):
                self.test_relative_markdown_links_and_fragments_in_documentation_exist()
                (root / "docs/untracked.md").write_text("[broken](missing.md)")
                with self.assertRaisesRegex(AssertionError, "untracked.md"):
                    self.test_relative_markdown_links_and_fragments_in_documentation_exist()


if __name__ == "__main__":
    unittest.main()
