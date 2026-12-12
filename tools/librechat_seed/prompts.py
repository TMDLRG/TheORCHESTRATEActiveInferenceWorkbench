"""Seed the LibreChat Prompts library from `prompts.yaml`.

Each top-level `groups:` entry becomes a PromptGroup; each nested `prompts:`
entry becomes a Prompt attached to that group.  Idempotent -- prompts are
matched to existing groups by name; duplicate prompts (same text) are skipped.

Phase F of LIBRECHAT_EXTENSIONS_PLAN.md."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import atomic_write_text, extract_groups, lc_curl, load_admin  # noqa: E402

REPO_ROOT = HERE.parent.parent
MANAGED_STATE = REPO_ROOT / "scripts" / ".suite" / "state" / "librechat.prompts.json"

# Prefer the data-driven generated yaml (every variable backed by a real
# suite-content enum dropdown).  Fall back to the hand-authored prompts.yaml
# if the generator hasn't been run yet.
_GENERATED = HERE / "prompts.generated.yaml"
_LEGACY = HERE / "prompts.yaml"
PROMPTS_YAML = _GENERATED if _GENERATED.exists() else _LEGACY


def _list_groups(token: str) -> dict[str, dict]:
    """Return {group_name -> group_dict}; a failed listing is fatal (#120)."""
    r = lc_curl("GET", "/api/prompts/groups?pageNumber=1&pageSize=200", token=token)
    r.raise_for_status()
    return {g["name"]: g for g in extract_groups(r.json()) if "name" in g}


def _list_prompt_items(token: str, group_id: str) -> list[dict]:
    """Prompts in the group. A failed listing raises: treating it as "no
    prompts" re-created every prompt (#120)."""
    r = lc_curl("GET", f"/api/prompts?groupId={group_id}", token=token)
    r.raise_for_status()
    body = r.json()
    items = body if isinstance(body, list) else body.get("prompts", [])
    return [p for p in items if isinstance(p, dict) and p.get("prompt")]


def _list_prompts_in_group(token: str, group_id: str) -> set[str]:
    return {p["prompt"] for p in _list_prompt_items(token, group_id)}


def stale_prompt_ids(items: list[dict], wanted: list[str]) -> list[str]:
    """Ids of server prompts whose text is no longer in the catalogue.

    Seeding used to be append-only, so editing a prompt left the old text next to
    the new one in every learner's library (#181). Never returns every prompt of
    a group (a group must keep at least one)."""
    wanted_set = set(wanted)
    stale = [p["_id"] for p in items if p.get("_id") and p["prompt"] not in wanted_set]
    if len(stale) >= len(items):
        return []
    return stale


def expand_groups(cfg: dict) -> list[dict]:
    """Turn the authored catalogue into the groups that get seeded.

    LibreChat allows ONE slash ``command`` per prompt group, but the authored
    YAML puts ``command:`` on individual prompts. To carry *every* authored
    command (#98) the first command-bearing prompt stays in its group; each
    further prompt that has its own command becomes a single-prompt group named
    ``"<group> / <command>"`` carrying that command. Prompts without a command
    stay in the original group."""
    out: list[dict] = []
    for g in cfg.get("groups") or []:
        keep: list[dict] = []
        extra: list[dict] = []
        group_command = g.get("command")
        seen_command = bool(group_command)
        for p in g.get("prompts") or []:
            cmd = p.get("command")
            if cmd and seen_command:
                extra.append(
                    {
                        **{k: v for k, v in g.items() if k not in ("prompts", "command")},
                        "name": f"{g['name']} / {cmd}",
                        "command": cmd,
                        "prompts": [p],
                    }
                )
                continue
            if cmd:
                seen_command = True
                group_command = cmd
            keep.append(p)
        head = {**g, "prompts": keep}
        if group_command:
            head["command"] = group_command
        out.append(head)
        out.extend(extra)
    return out


def group_payload(group: dict, first: dict) -> dict:
    """Group fields for POST /api/prompts.

    LibreChat has one slash ``command`` per *group*; the authored YAML puts
    ``command:`` on prompts, which used to be silently dropped (#98). The first
    prompt's command is promoted to the group when the group has none."""
    out = {k: v for k, v in group.items() if k in ("name", "category", "oneliner", "command")}
    if not out.get("command") and first.get("command"):
        out["command"] = first["command"]
    return out


def _create_group_with_first_prompt(token: str, group: dict, first: dict) -> dict:
    body = {
        "prompt": {"type": first.get("type", "chat"), "prompt": first["prompt"]},
        "group": group_payload(group, first),
    }
    r = lc_curl("POST", "/api/prompts", token=token, json=body)
    r.raise_for_status()
    return r.json()


def _add_prompt_to_group(token: str, group_id: str, prompt: dict) -> None:
    body = {
        "prompt": {
            "type": prompt.get("type", "chat"),
            "prompt": prompt["prompt"],
        }
    }
    r = lc_curl("POST", f"/api/prompts/groups/{group_id}/prompts", token=token, json=body)
    r.raise_for_status()


def _share_group_public(token: str, group_id: str) -> None:
    """Grant the PUBLIC principal viewer access so every learner sees the
    prompt in their library.  Without this, only the author sees it."""
    body = {
        "public": True,
        "publicAccessRoleId": "promptGroup_viewer",
        "updated": [],
        "removed": [],
    }
    r = lc_curl(
        "PUT",
        f"/api/permissions/promptGroup/{group_id}",
        token=token,
        json=body,
    )
    # A stale group may 404 on the permissions endpoint; ignore so seeding continues.
    if r.status_code not in (200, 404):
        r.raise_for_status()


def main() -> int:
    admin = load_admin()
    print(f"[prompts] admin={admin.email}")

    cfg = yaml.safe_load(PROMPTS_YAML.read_text(encoding="utf-8")) or {}
    if not cfg.get("groups"):
        print(f"[prompts] {PROMPTS_YAML} has no groups; refusing to continue", file=sys.stderr)
        return 1
    existing_groups = _list_groups(admin.token)
    managed: dict[str, str] = {}

    created_groups = 0
    created_prompts = 0
    removed_prompts = 0
    for g in expand_groups(cfg):
        prompts = g.get("prompts") or []
        if not prompts:
            print(f"  [{g['name']}] has no prompts, skipping")
            continue

        if g["name"] in existing_groups:
            group = existing_groups[g["name"]]
            group_id = group["_id"]
            print(f"  [{g['name']}] reuse {group_id}")
        else:
            result = _create_group_with_first_prompt(admin.token, g, prompts[0])
            group_id = result["group"]["_id"]
            existing_groups[g["name"]] = result["group"]
            created_groups += 1
            created_prompts += 1
            print(f"  [{g['name']}] created {group_id} with first prompt")

        known = _list_prompts_in_group(admin.token, group_id)
        for p in prompts:
            if p["prompt"] in known:
                continue
            _add_prompt_to_group(admin.token, group_id, p)
            created_prompts += 1

        # Reconcile: drop prompts whose text was edited/removed in the catalogue.
        for pid in stale_prompt_ids(_list_prompt_items(admin.token, group_id), [p["prompt"] for p in prompts]):
            d = lc_curl("DELETE", f"/api/prompts/{pid}", token=admin.token, params={"groupId": group_id})
            if d.status_code in (200, 204, 404):
                removed_prompts += 1
            else:
                print(f"  [{g['name']}] could not delete stale prompt {pid}: HTTP {d.status_code}", file=sys.stderr)
                return 1

        # Make every group visible to every learner, not only the seeder admin.
        _share_group_public(admin.token, group_id)
        managed[g["name"]] = group_id

    # Remember which groups the seeder owns so purge never deletes learner groups.
    atomic_write_text(MANAGED_STATE, json.dumps(managed, indent=2))
    print(f"[prompts] groups created: {created_groups}; prompts created: {created_prompts}; stale removed: {removed_prompts}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
