"""The grant step of globalize.py in a real, disposable MongoDB (#126).

Off unless SEED_TEST_MONGO=1, because it needs a container engine and the mongo image; CI
sets it. LC_CONTAINER_CLI picks the engine (docker or podman). The container has a random
name, publishes no port and is removed afterwards.
"""
from __future__ import annotations

import json
import os
import subprocess
import time
import uuid
from pathlib import Path

import pytest

import globalize

CLI = os.environ.get("LC_CONTAINER_CLI", "docker")
IMAGE = os.environ.get("SEED_TEST_MONGO_IMAGE", "docker.io/library/mongo:8.0")
OLD_GRANTS_JS = (Path(__file__).parent / "data" / "globalize_before_126.js").read_text(encoding="utf-8")

pytestmark = pytest.mark.skipif(os.environ.get("SEED_TEST_MONGO") != "1", reason="set SEED_TEST_MONGO=1 to run")

# Fixed ids, so that a failure names who and what.
IDS = {name: f"{i:024x}" for i, name in enumerate(
    ["seeder", "second_admin", "learner", "promoted", "author", "agent", "group", "learner_group", "private_group"], 1)}

# What LibreChat itself writes: the roles, and the owner entry of whoever creates something.
SETUP_JS = """
db.dropDatabase();
const I = %s; const id = n => ObjectId(I[n]);
for (const type of ["agent", "promptGroup"])
  for (const [name, bits] of [["viewer", 1], ["editor", 3], ["owner", 15]])
    db.accessroles.insertOne({ accessRoleId: type + "_" + name, resourceType: type, permBits: bits });
for (const [n, role] of [["seeder", "ADMIN"], ["second_admin", "ADMIN"], ["learner", "USER"], ["promoted", "USER"], ["author", "USER"]])
  db.users.insertOne({ _id: id(n), email: n + "@local.test", role });
db.agents.insertOne({ _id: id("agent"), author: id("seeder") });
for (const [g, author] of [["group", "seeder"], ["learner_group", "author"], ["private_group", "author"]])
  db.promptgroups.insertOne({ _id: id(g), author: id(author) });
for (const [type, what, who] of [["agent", "agent", "seeder"], ["promptGroup", "group", "seeder"],
                                 ["promptGroup", "learner_group", "author"], ["promptGroup", "private_group", "author"]])
  db.aclentries.insertOne({ principalType: "user", principalModel: "User", principalId: id(who), resourceType: type,
    resourceId: id(what), permBits: 15, roleId: db.accessroles.findOne({ accessRoleId: type + "_owner" })._id,
    grantedBy: id(who), grantedAt: new Date() });
""" % json.dumps(IDS)

ADMIN_CHANGE_JS = """
const I = %s;
// LibreChat's PUT /api/permissions: bulkUpdateResourcePermissions, acting user = who changed it.
const role = db.accessroles.findOne({ accessRoleId: "%s" });
db.aclentries.updateOne(
  { principalType: "user", principalId: ObjectId(I["%s"]), resourceType: role.resourceType, resourceId: ObjectId(I["%s"]) },
  { $set: { permBits: role.permBits, roleId: role._id, grantedBy: ObjectId(I["%s"]), grantedAt: new Date() } });
"""

STATE_JS = """
const I = %s; const nameOf = Object.fromEntries(Object.entries(I).map(([k, v]) => [v, k]));
const roles = Object.fromEntries(db.accessroles.find().toArray().map(r => [String(r._id), r.accessRoleId.split("_")[1]]));
const out = {};
for (const e of db.aclentries.find().toArray())
  (out[nameOf[String(e.resourceId)]] ??= {})[nameOf[String(e.principalId)]] = [roles[String(e.roleId)], e.permBits];
print(JSON.stringify(out));
""" % json.dumps(IDS)


@pytest.fixture(scope="module")
def mongo():
    name = f"seed-acl-test-{uuid.uuid4().hex[:8]}"
    subprocess.run([CLI, "run", "-d", "--rm", "--name", name, "--network", "none", IMAGE], check=True, capture_output=True, timeout=600)

    def run(js):
        r = subprocess.run([CLI, "exec", "-i", name, "mongosh", "--quiet", "LibreChat", "--eval", js],
                           capture_output=True, text=True, timeout=60)
        assert r.returncode == 0, r.stdout + r.stderr
        return r.stdout.strip()

    try:
        for _ in range(60):
            if subprocess.run([CLI, "exec", name, "mongosh", "--quiet", "--eval", "db.runCommand({ping:1}).ok"],
                              capture_output=True).returncode == 0:
                break
            time.sleep(1)
        yield run
    finally:
        subprocess.run([CLI, "rm", "-f", "-v", name], capture_output=True)


def change(mongo, who, what, role, by):
    mongo(ADMIN_CHANGE_JS % (json.dumps(IDS), role, who, what, by))


def state(mongo):
    return json.loads(mongo(STATE_JS))


def grant(mongo):
    """What globalize.py runs today, for the resources in the catalogue."""
    return mongo(globalize.build_acl_js([IDS["agent"]], [IDS["group"]]))


def old_grant(mongo):
    # The old script shared every group the admin could see, not only the catalogue's.
    mongo(OLD_GRANTS_JS.replace("{agent_list}", json.dumps([IDS["agent"]]))
          .replace("{group_list}", json.dumps([IDS["group"], IDS["learner_group"]])))


VIEW, EDIT, OWN = ["viewer", 1], ["editor", 3], ["owner", 15]


def test_an_installation_set_up_by_the_old_script_is_corrected(mongo):
    mongo(SETUP_JS)
    old_grant(mongo)
    before = state(mongo)
    everyone = ("seeder", "second_admin", "learner", "promoted", "author")
    for what in ("agent", "group", "learner_group"):
        assert before[what] == {who: EDIT for who in everyone}, "the fault: everybody edits, nobody owns"

    # An admin then decides, through LibreChat, that one learner may edit the agent.
    change(mongo, "promoted", "agent", "agent_editor", by="seeder")

    out = grant(mongo)
    after = state(mongo)
    assert after["agent"] == {"seeder": OWN, "second_admin": EDIT, "learner": VIEW, "promoted": EDIT, "author": VIEW}
    assert after["group"] == {"seeder": OWN, "second_admin": EDIT, "learner": VIEW, "promoted": VIEW, "author": VIEW}
    # No longer (or never) in the catalogue: corrected too, and its author owns it again.
    assert after["learner_group"] == {"seeder": EDIT, "second_admin": EDIT, "learner": VIEW, "promoted": VIEW, "author": OWN}
    assert after["private_group"] == {"author": OWN}
    assert "old editor grants corrected: 7 to viewer, 3 back to owner" in out


def test_once_corrected_nothing_is_written_again(mongo):
    grant(mongo)
    everything = "print(JSON.stringify(db.aclentries.find().sort({_id: 1}).toArray()))"
    first = mongo(everything)
    out = grant(mongo)
    assert mongo(everything) == first
    assert "corrected: 0 to viewer, 0 back to owner" in out and "new ACL entries: 0" in out


def test_roles_chosen_by_an_admin_survive_every_run(mongo):
    mongo(SETUP_JS)
    grant(mongo)
    assert state(mongo)["agent"]["learner"] == VIEW
    change(mongo, "learner", "agent", "agent_editor", by="seeder")
    change(mongo, "promoted", "agent", "agent_owner", by="second_admin")
    change(mongo, "second_admin", "agent", "agent_editor", by="second_admin")  # an admin's own choice
    chosen = state(mongo)
    grant(mongo)
    assert state(mongo) == chosen
    assert chosen["agent"] == {"seeder": OWN, "second_admin": EDIT, "learner": EDIT, "promoted": OWN, "author": VIEW}
