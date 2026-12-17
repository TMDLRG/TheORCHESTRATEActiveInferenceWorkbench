"""Register every workshop agent + prompt group in the LibreChat `instance`
project (the built-in "global" project) and flip `is_promoted: true` on each agent (isCollaborative stays false: learners may
use, not edit, shared agents).

Why: LibreChat's agent picker segments results into "My Agents" (author ==
current user), "Shared" (via ACL), and "Marketplace" (in `instance` project
+ `is_promoted: true`).  A learner who is not the seeder admin sees the
marketplace/shared tabs, but "My Agents" stays near-empty — even though they
can USE every seeded agent.  Pushing the catalogue into the `instance`
project makes the agents behave globally (every user sees them under the
marketplace filter by default and the picker doesn't hide them).

Phoenix deep-links continue to use `agent_id=<agent_XXX>` so the chat-bridge
still lands on the right specialist.  This change only affects which tab the
agent appears in inside LibreChat's picker UI."""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import LC_CONTAINER_CLI, LC_MONGO_CONTAINER, extract_groups, lc_curl, load_admin  # noqa: E402

INSTANCE_PROJECT = "instance"


def _mongo(js: str) -> str:
    res = subprocess.run(
        [LC_CONTAINER_CLI, "exec", LC_MONGO_CONTAINER, "mongosh", "--quiet", "LibreChat", "--eval", js],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        raise RuntimeError(f"mongosh failed: {res.stderr}")
    return res.stdout.strip()


def _workshop_agent_oids(token: str) -> list[str]:
    """Return MongoDB ObjectId strings of every agent the seeder authored."""
    agents_state = HERE.parent.parent / "scripts" / ".suite" / "state" / "librechat.agents.json"
    slugs = list(json.loads(agents_state.read_text(encoding="utf-8")).values())
    oids: list[str] = []
    for slug in slugs:
        r = lc_curl("GET", f"/api/agents/{slug}/expanded", token=token)
        if r.status_code == 200:
            oid = r.json().get("_id")
            if oid:
                oids.append(oid)
    # Always include the file-holder -- it owns the uploaded chapter TXTs
    # so sharing its files across the tenant needs it globalised too.
    r = lc_curl("GET", "/api/agents?pageSize=200&requiredPermission=1", token=token)
    if r.status_code == 200:
        for a in (r.json().get("data") or []):
            if a.get("name") == "aif-file-holder" and a.get("_id") not in oids:
                oids.append(a["_id"])
                break
    return oids


def seeded_group_ids(groups: list[dict], managed: dict[str, str], names: set[str]) -> list[str]:
    """Only the groups this seeder created are shared with every user.

    Selected by the ids recorded by prompts.py, falling back to the catalogue's
    group names when no state file exists. Learner-created groups are never
    published (#228)."""
    managed_ids = set(managed.values())
    return [
        g["_id"]
        for g in groups
        if g.get("_id") and (g["_id"] in managed_ids or (not managed_ids and g.get("name") in names))
    ]


def _catalogue_group_names() -> set[str]:
    import yaml
    from prompts import expand_groups

    for fname in ("prompts.generated.yaml", "prompts.yaml"):
        path = HERE / fname
        if path.exists():
            return {g["name"] for g in expand_groups(yaml.safe_load(path.read_text(encoding="utf-8")) or {})}
    return set()


def _workshop_prompt_group_oids(token: str) -> list[str]:
    import json as _json

    from common import PROMPTS_STATE

    r = lc_curl("GET", "/api/prompts/groups?pageSize=200", token=token)
    r.raise_for_status()
    managed: dict[str, str] = {}
    if PROMPTS_STATE.exists():
        try:
            managed = _json.loads(PROMPTS_STATE.read_text(encoding="utf-8"))
        except ValueError:
            managed = {}
    return seeded_group_ids(extract_groups(r.json()), managed, _catalogue_group_names())


# Corrects what this script granted before #126, when every user got the editor role on
# every shared agent and prompt group. Those entries are found by `grantedBy`: the script
# wrote the user's own id there, while LibreChat records who made the change. A role that an
# admin gave somebody is therefore left alone, and so is an admin's own editor role, which
# an admin may have chosen.
#
#   * the author had been the owner before the script overwrote that entry: owner again;
#   * every other user who is not an admin: viewer.
#
# It looks at all agents and prompt groups, since the old script also covered ones that are
# no longer in the catalogue. Nothing matches once corrected, so re-runs change nothing.
CORRECT_OLD_GRANTS_JS = """
    const roleOf = (type, name) => db.accessroles.findOne({ accessRoleId: type + "_" + name });
    const admins = new Set(db.users.find({ role: "ADMIN" }, { _id: 1 }).toArray().map(u => String(u._id)));
    const corrected = { viewer: 0, owner: 0 };
    for (const [type, resources] of [["agent", db.agents], ["promptGroup", db.promptgroups]]) {
      const editor = roleOf(type, "editor");
      if (!editor) continue;
      const old = db.aclentries.find({
        principalType: "user", resourceType: type, roleId: editor._id, permBits: 3,
        $expr: { $eq: ["$grantedBy", "$principalId"] }
      }).toArray();
      for (const entry of old) {
        const user = String(entry.principalId);
        const resource = resources.findOne({ _id: entry.resourceId }, { author: 1 });
        const isAuthor = resource && String(resource.author) === user;
        if (!isAuthor && admins.has(user)) continue;
        const name = isAuthor ? "owner" : "viewer";
        const role = roleOf(type, name);
        db.aclentries.updateOne(
          { _id: entry._id, permBits: 3 },
          { $set: { roleId: role._id, permBits: role.permBits, updatedAt: new Date() } }
        );
        corrected[name]++;
      }
    }
    print("old editor grants corrected: " + corrected.viewer + " to viewer, " + corrected.owner + " back to owner");
"""

LEARNER_AGENT_ROLE = "agent_viewer"
LEARNER_GROUP_ROLE = "promptGroup_viewer"
VIEW_BITS = 1  # LibreChat: view=1, edit=3. Learners may USE, never edit/delete.


def build_acl_js(agent_oids: list[str], group_oids: list[str]) -> str:
    """mongosh script granting every user VIEW access to the seeded resources.

    * viewer role / permBits 1 (not editor/3, #126): learners can use shared
      agents and prompt groups but cannot modify or delete them;
    * everything lives in ``$setOnInsert`` so re-runs (the watcher ticks every
      minute) are no-ops instead of rewriting ``grantedAt/updatedAt`` on every
      document (#125), and an admin's manual role change is not overwritten;
    * what an old version of this script granted is corrected first."""
    agent_list = json.dumps(agent_oids)
    group_list = json.dumps(group_oids)
    return f"""
    const roleAgent = db.accessroles.findOne({{ accessRoleId: "{LEARNER_AGENT_ROLE}" }});
    const roleGroup = db.accessroles.findOne({{ accessRoleId: "{LEARNER_GROUP_ROLE}" }});
    if (!roleAgent || !roleGroup) {{
      print("[grant] ERROR accessroles missing; re-seed LibreChat roles first");
      quit(2);
    }}
    {CORRECT_OLD_GRANTS_JS}
    const agentOids = {agent_list}.map(s => ObjectId(s));
    const groupOids = {group_list}.map(s => ObjectId(s));
    const users = db.users.find({{}}, {{_id: 1, email: 1}}).toArray();
    const before = db.aclentries.countDocuments({{}});
    const grant = (u, rid, type, role) => db.aclentries.updateOne(
      {{ principalId: u._id, principalType: "user", resourceId: rid, resourceType: type }},
      {{
        $setOnInsert: {{
          principalModel: "User",
          resourceType: type,
          principalType: "user",
          principalId: u._id,
          resourceId: rid,
          roleId: role._id,
          permBits: {VIEW_BITS},
          grantedBy: u._id,
          grantedAt: new Date(),
          createdAt: new Date(),
          updatedAt: new Date()
        }}
      }},
      {{ upsert: true }}
    );
    for (const u of users) {{
      for (const aid of agentOids) {{ grant(u, aid, "agent", roleAgent); }}
      for (const gid of groupOids) {{ grant(u, gid, "promptGroup", roleGroup); }}
    }}
    // updateOne(...).upsertedId was not reliably set by mongosh, so count by delta.
    print("new ACL entries: " + (db.aclentries.countDocuments({{}}) - before));
    print("users reached: " + users.length);
    """


def main() -> int:
    admin = load_admin()
    print(f"[globalize] admin={admin.email}")

    agent_oids = _workshop_agent_oids(admin.token)
    group_oids = _workshop_prompt_group_oids(admin.token)
    print(f"[globalize] {len(agent_oids)} agents, {len(group_oids)} prompt groups")

    # Upsert the `instance` project.  agentIds must be strings — LibreChat's
    # schema stores them as Mongo ObjectId-as-string.
    agent_list = json.dumps(agent_oids)
    group_list = json.dumps(group_oids)
    js = f"""
    db.projects.updateOne(
      {{ name: "{INSTANCE_PROJECT}" }},
      {{
        $set: {{
          name: "{INSTANCE_PROJECT}",
          updatedAt: new Date()
        }},
        $addToSet: {{
          agentIds:       {{ $each: {agent_list} }},
          promptGroupIds: {{ $each: {group_list} }}
        }},
        $setOnInsert: {{ createdAt: new Date() }}
      }},
      {{ upsert: true }}
    );
    print("instance project agentIds=" + (db.projects.findOne({{name:"{INSTANCE_PROJECT}"}}).agentIds || []).length);
    print("instance project promptGroupIds=" + (db.projects.findOne({{name:"{INSTANCE_PROJECT}"}}).promptGroupIds || []).length);
    """
    print(_mongo(js))

    # Flip is_promoted + isCollaborative on every workshop agent.  projectIds
    # is also set so the agent doc knows it belongs to the instance project.
    # Look up the instance project's _id for projectIds.
    js2 = f"""
    const inst = db.projects.findOne({{ name: "{INSTANCE_PROJECT}" }});
    const oids = {agent_list}.map(s => ObjectId(s));
    const r = db.agents.updateMany(
      {{ _id: {{ $in: oids }} }},
      {{
        $set: {{
          is_promoted: true,
          isCollaborative: false
        }},
        $addToSet: {{ projectIds: inst._id }}
      }}
    );
    print("updated agents: " + r.modifiedCount);
    """
    print(_mongo(js2))

    # Same for prompt groups (project reference + public field if any).
    js3 = f"""
    const inst = db.projects.findOne({{ name: "{INSTANCE_PROJECT}" }});
    const oids = {group_list}.map(s => ObjectId(s));
    const r = db.promptgroups.updateMany(
      {{ _id: {{ $in: oids }} }},
      {{ $addToSet: {{ projectIds: inst._id }} }}
    );
    print("updated prompt groups: " + r.modifiedCount);
    """
    print(_mongo(js3))

    js4 = build_acl_js(agent_oids, group_oids)
    print(_mongo(js4))

    print("[globalize] done")
    return 0


if __name__ == "__main__":
    sys.exit(main())
