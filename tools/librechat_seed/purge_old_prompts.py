"""Delete seed-managed prompt groups that are no longer in the generated YAML.

Only groups the seeder itself created (ids recorded in
``scripts/.suite/state/librechat.prompts.json`` by ``prompts.py``) are ever
removed: learner-created groups are never touched (#83). Run after the content
taxonomy changes so the library stays in sync with the source of truth."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import extract_groups, lc_curl, load_admin  # noqa: E402
from guards import mass_removal  # noqa: E402

REPO_ROOT = HERE.parent.parent
MANAGED_STATE = REPO_ROOT / "scripts" / ".suite" / "state" / "librechat.prompts.json"


def managed_ids() -> dict[str, str]:
    """{group name -> group id} for groups this seeder created."""
    if not MANAGED_STATE.exists():
        return {}
    try:
        data = json.loads(MANAGED_STATE.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return {}
    return data if isinstance(data, dict) else {}


def stale_groups(groups: list[dict], keep: set[str], managed: dict[str, str]) -> list[dict]:
    """Groups to delete: seed-managed (id recorded) and no longer in ``keep``."""
    managed_set = set(managed.values())
    return [
        g for g in groups
        if g.get("_id") in managed_set and g.get("name") and g["name"] not in keep
    ]


def main() -> int:
    admin = load_admin()
    generated = HERE / "prompts.generated.yaml"
    legacy = HERE / "prompts.yaml"
    source = generated if generated.exists() else legacy
    keep: set[str] = set()
    if source.exists():
        cfg = yaml.safe_load(source.read_text(encoding="utf-8")) or {}
        from prompts import expand_groups

        keep = {g["name"] for g in expand_groups(cfg) if g.get("name")}
    if not keep:
        print(f"[purge] {source} has no groups; refusing to purge everything", file=sys.stderr)
        return 1

    r = lc_curl("GET", "/api/prompts/groups?pageSize=200", token=admin.token)
    r.raise_for_status()
    groups = extract_groups(r.json())
    managed = managed_ids()

    removed = 0
    failed = 0
    stale = stale_groups(groups, keep, managed)
    why = mass_removal(len(stale), len(managed))
    if why:
        print(f"[purge] {why}", file=sys.stderr)
        return 1
    for g in stale:
        print(f"  removing stale seed-managed group: {g['name']}")
        d = lc_curl("DELETE", f"/api/prompts/groups/{g['_id']}", token=admin.token)
        if d.status_code in (200, 204):
            removed += 1
            managed.pop(g["name"], None)
        else:
            failed += 1
            print(f"  delete of {g['name']} failed: HTTP {d.status_code}", file=sys.stderr)
    from common import atomic_write_text

    atomic_write_text(MANAGED_STATE, json.dumps(managed, indent=2))
    print(f"[purge] removed {removed} stale prompt groups")
    if failed:
        print(f"[purge] {failed} delete(s) failed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
