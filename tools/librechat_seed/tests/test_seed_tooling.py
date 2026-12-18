"""Seed/bootstrap regression tests (#82 #83 #98 #120 #125 #126 #127, #22/#46 creds).

No LibreChat is needed: HTTP is faked at the ``lc_curl`` / ``requests`` seam."""
from __future__ import annotations

import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

import common
import export_agent_ids
import files
import globalize
import memories
import prompts
import prompts_from_content
import purge_old_prompts
import seed
import verify_suite


class Resp:
    def __init__(self, status=200, body=None):
        self.status_code = status
        self._body = body
        self.text = json.dumps(body)

    def json(self):
        return self._body

    def raise_for_status(self):
        if self.status_code >= 400:
            raise RuntimeError(f"HTTP {self.status_code}")


# ------------------------------------------------------------ extract_groups


@pytest.mark.parametrize("body,n", [
    ({"promptGroups": []}, 0),          # crashed with AttributeError: 'str' ... .get
    ({"promptGroups": [{"name": "a"}]}, 1),
    ([{"name": "a"}, {"name": "b"}], 2),
    ({"data": {"items": [{"name": "a"}]}}, 1),
    ({}, 0),
])
def test_extract_groups_handles_empty_and_shapes(body, n):
    assert len(common.extract_groups(body)) == n


# ------------------------------------------------------------ purge


def test_purge_deletes_only_seed_managed_groups():
    groups = [
        {"_id": "1", "name": "Old seeded"},       # managed, no longer wanted -> delete
        {"_id": "2", "name": "Learner group"},    # NOT managed -> must survive
        {"_id": "3", "name": "Kept"},             # managed and wanted
    ]
    managed = {"Old seeded": "1", "Kept": "3"}
    stale = purge_old_prompts.stale_groups(groups, {"Kept"}, managed)
    assert [g["_id"] for g in stale] == ["1"]


def test_purge_refuses_empty_catalogue(monkeypatch, tmp_path):
    empty = tmp_path / "prompts.generated.yaml"
    empty.write_text("groups: []\n")
    monkeypatch.setattr(purge_old_prompts, "HERE", tmp_path)
    monkeypatch.setattr(purge_old_prompts, "load_admin", lambda: type("A", (), {"token": "t"})())
    called = []
    monkeypatch.setattr(purge_old_prompts, "lc_curl", lambda *a, **k: called.append(a))
    assert purge_old_prompts.main() == 1
    assert called == []


# ------------------------------------------------------------ memories (#83)


def test_memories_update_uses_patch(monkeypatch):
    calls = []

    def fake(method, path, **kw):
        calls.append((method, path))
        return Resp(409 if method == "POST" else 200, {})

    monkeypatch.setattr(memories, "lc_curl", fake)
    memories._put("tok", "preferred_voice", "piper_amy")
    assert ("PATCH", "/api/memories/preferred_voice") in calls
    assert not any(m == "PUT" for m, _ in calls)


# ------------------------------------------------------------ prompts (#120 #98)


def test_failed_prompt_listing_is_fatal_not_empty(monkeypatch):
    monkeypatch.setattr(prompts, "lc_curl", lambda *a, **k: Resp(500, {}))
    with pytest.raises(RuntimeError):
        prompts._list_prompts_in_group("t", "g1")


def test_command_on_first_prompt_reaches_the_group_payload():
    p = prompts.group_payload({"name": "Ch 1", "category": "chapter"}, {"command": "ch1-big-idea", "prompt": "x"})
    assert p["command"] == "ch1-big-idea"
    # an explicit group command wins
    assert prompts.group_payload({"name": "g", "command": "mine"}, {"command": "other", "prompt": "x"})["command"] == "mine"


def test_prompts_main_refuses_empty_catalogue(monkeypatch, tmp_path):
    f = tmp_path / "p.yaml"
    f.write_text("groups: []\n")
    monkeypatch.setattr(prompts, "PROMPTS_YAML", f)
    monkeypatch.setattr(prompts, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    assert prompts.main() == 1


# ------------------------------------------------------------ files (#127)


def test_edited_chapter_is_reuploaded_but_unchanged_is_reused(tmp_path, monkeypatch):
    (tmp_path / "ch01.txt").write_text("v1")
    (tmp_path / "ch02.txt").write_text("same")
    monkeypatch.setattr(files, "CHAPTERS", {"ch01": "ch01.txt", "ch02": "ch02.txt", "ch03": "ch03.txt"})
    existing = {"ch01.txt": "id1", "ch02.txt": "id2"}
    ids = {"ch01": "id1", "ch02": "id2"}
    hashes = {"ch01": files._sha256(tmp_path / "ch01.txt"), "ch02": files._sha256(tmp_path / "ch02.txt")}
    assert files.plan(existing, ids, hashes, tmp_path) == {"ch01": "reuse", "ch02": "reuse", "ch03": "missing"}
    (tmp_path / "ch01.txt").write_text("v2 corrected")
    assert files.plan(existing, ids, hashes, tmp_path)["ch01"] == "upload"  # was a silent "reuse"
    assert files.plan(existing, {}, {}, tmp_path)["ch02"] == "upload"        # unknown provenance -> upload


def test_failed_upload_keeps_previous_file_id_and_exits_nonzero(tmp_path, monkeypatch):
    (tmp_path / "ch05.txt").write_text("new text")
    state, hashf = tmp_path / "files.json", tmp_path / "hash.json"
    state.write_text(json.dumps({"ch05": "old-id"}))
    monkeypatch.setattr(files, "CHAPTERS", {"ch05": "ch05.txt"})
    monkeypatch.setattr(files, "CHAPTER_DIR", tmp_path)
    monkeypatch.setattr(files, "STATE_FILE", state)
    monkeypatch.setattr(files, "HASH_FILE", hashf)
    monkeypatch.setattr(files, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    monkeypatch.setattr(files, "_holder_agent_id", lambda t: "holder")
    monkeypatch.setattr(files, "_existing_files", lambda t: {"ch05.txt": "old-id"})
    monkeypatch.setattr(files, "_upload", lambda *a: None)  # simulated 500
    assert files.main() == 1
    assert json.loads(state.read_text()) == {"ch05": "old-id"}  # not detached


# ------------------------------------------------------------ export (#127)


def test_export_validates_before_writing_and_is_atomic(tmp_path):
    src, dst = tmp_path / "src.json", tmp_path / "out" / "agents.json"
    dst.parent.mkdir()
    dst.write_text('{"keep": "me"}')
    src.write_text('{"truncated": "x"')  # torn JSON
    assert export_agent_ids.export(src, dst) == 1
    assert json.loads(dst.read_text()) == {"keep": "me"}
    src.write_text('{"a": "agent_1"}')
    assert export_agent_ids.export(src, dst) == 0
    assert json.loads(dst.read_text()) == {"a": "agent_1"}
    assert not [p for p in dst.parent.iterdir() if p.suffix == ".tmp"]


# ------------------------------------------------------------ seed.py / generators (#82)


def test_generators_skip_on_fresh_clone_using_committed_output(tmp_path):
    here = tmp_path / "tools" / "librechat_seed"
    here.mkdir(parents=True)
    (here / "agents.generated.yaml").write_text("agents: []")
    assert "committed" in seed.should_skip("agents_from_content.py", here)
    assert seed.should_skip("prompts_from_content.py", here) is None  # no committed output -> must run
    snapshot = tmp_path / "scripts" / ".suite" / "state" / "suite_content.json"
    snapshot.parent.mkdir(parents=True)
    snapshot.write_text("{}")
    assert seed.should_skip("agents_from_content.py", here) is None   # input present -> regenerate
    assert seed.should_skip("files.py", here) is None


def test_seed_looks_for_the_snapshot_where_the_generators_read_it():
    import agents_from_content

    wanted = Path(common.__file__).parents[2] / seed.CONTENT
    assert agents_from_content.CONTENT_JSON == wanted == prompts_from_content.CONTENT_JSON


def test_missing_suite_content_does_not_truncate_the_committed_prompts(tmp_path, monkeypatch):
    out = tmp_path / "prompts.generated.yaml"
    out.write_text("groups:\n- name: precious\n")
    monkeypatch.setattr(prompts_from_content, "CONTENT_JSON", tmp_path / "suite_content.json")
    monkeypatch.setattr(prompts_from_content, "OUTPUT_YAML", out)
    assert prompts_from_content.main() == 1
    assert "precious" in out.read_text()


def test_committed_generated_catalogues_exist_for_a_fresh_clone():
    root = Path(common.__file__).parent
    assert (root / "agents.generated.yaml").exists() and (root / "prompts.generated.yaml").exists()


def test_seed_stops_at_first_failing_step(monkeypatch):
    ran = []
    monkeypatch.setattr(seed, "STEPS", ("a.py", "b.py", "c.py"))
    monkeypatch.setattr(seed, "_run", lambda n: (ran.append(n), 3 if n == "b.py" else 0)[1])
    assert seed.main() == 3
    assert ran == ["a.py", "b.py"]


# ------------------------------------------------------------ globalize (#125 #126)


def test_acl_js_grants_view_only_and_is_idempotent():
    js = globalize.build_acl_js(["a" * 24], ["b" * 24])
    assert 'accessRoleId: "agent_viewer"' in js and 'accessRoleId: "promptGroup_viewer"' in js
    grants = js.replace(globalize.CORRECT_OLD_GRANTS_JS, "")  # see test_acl_in_mongodb.py
    assert grants != js
    assert "permBits: 1" in grants and "permBits: 3" not in grants and "editor" not in grants
    # nothing is $set on existing documents: re-runs must not rewrite timestamps
    assert "$set:" not in grants and "$setOnInsert" in grants


def test_globalize_survives_an_empty_prompt_group_list(monkeypatch):
    monkeypatch.setattr(globalize, "lc_curl", lambda *a, **k: Resp(200, {"promptGroups": []}))
    assert globalize._workshop_prompt_group_oids("t") == []


def test_globalize_publishes_only_seeded_groups(monkeypatch):
    groups = [{"_id": "seeded1", "name": "Ch 1"}, {"_id": "learner1", "name": "My private prompts"}]
    assert globalize.seeded_group_ids(groups, {"Ch 1": "seeded1"}, {"Ch 1"}) == ["seeded1"]
    # no state file yet: fall back to the catalogue's names, still not learner groups
    assert globalize.seeded_group_ids(groups, {}, {"Ch 1"}) == ["seeded1"]


def test_purge_failures_make_the_run_fail(monkeypatch, tmp_path):
    f = tmp_path / "prompts.generated.yaml"
    f.write_text("groups:\n- name: Keep\n  prompts: [{prompt: x}]\n")
    state = tmp_path / "state.json"
    state.write_text(json.dumps({"Gone": "g9"}))
    monkeypatch.setattr(purge_old_prompts, "HERE", tmp_path)
    monkeypatch.setattr(purge_old_prompts, "MANAGED_STATE", state)
    monkeypatch.setattr(purge_old_prompts, "load_admin", lambda: type("A", (), {"token": "t"})())

    def fake(method, path, **k):
        if method == "GET":
            return Resp(200, {"promptGroups": [{"_id": "g9", "name": "Gone"}]})
        return Resp(500, {})

    monkeypatch.setattr(purge_old_prompts, "lc_curl", fake)
    assert purge_old_prompts.main() == 1


def test_file_holder_uses_the_raw_model_id():
    src = Path(files.__file__).read_text(encoding="utf-8")
    assert '"model": "Qwen3.6-35B-A3B-Q8_0"' in src and '"qwen-36-direct"' not in src.replace("modelSpec", "")


def test_every_authored_slash_command_is_carried():
    cfg = yaml.safe_load((Path(prompts.__file__).parent / "prompts.yaml").read_text(encoding="utf-8"))
    authored = sorted(
        [g["command"] for g in cfg["groups"] if g.get("command")]
        + [p["command"] for g in cfg["groups"] for p in g.get("prompts", []) if p.get("command")]
    )
    groups = prompts.expand_groups(cfg)
    carried = sorted(g["command"] for g in groups if g.get("command"))
    assert carried == authored and len(authored) >= 39
    assert sum(len(g["prompts"]) for g in groups) == sum(len(g.get("prompts", [])) for g in cfg["groups"])
    assert len({g["name"] for g in groups}) == len(groups)  # unique names


def test_agents_are_not_marked_collaborative():
    src = (Path(globalize.__file__)).read_text(encoding="utf-8")
    assert "isCollaborative: true" not in src


# ------------------------------------------------------------ verify_suite (#98 #120)


@pytest.mark.parametrize("catalogue", ["agents.yaml", "agents.generated.yaml"])
def test_lab_coaches_send_learners_to_labs_that_exist(catalogue):
    root = Path(seed.__file__).resolve().parent
    static = root.parents[1] / "active_inference/apps/workbench_web/priv/static"
    agents = yaml.safe_load((root / catalogue).read_text(encoding="utf-8"))["agents"]
    coaches = {a["slug"]: a["instructions"] for a in agents if a["slug"].startswith("aif-lab-")}
    labs = {slug: re.search(r"Learners run `/([^`]+)`", text)[1] for slug, text in coaches.items()}
    assert len(labs) == 7 and len(set(labs.values())) == 7
    assert [slug for slug, path in labs.items() if not (static / path).is_file()] == []


def test_verify_uses_the_generated_catalogues():
    assert verify_suite.AGENTS_YAML.name == "agents.generated.yaml"
    agents = yaml.safe_load(verify_suite.AGENTS_YAML.read_text(encoding="utf-8"))["agents"]
    assert len(agents) >= 27
    want = verify_suite.expected_prompt_groups()
    assert len(want) >= 16 and sum(want.values()) >= 66 and all(n > 0 for n in want.values())


def test_verify_reports_admin_auth_failure_instead_of_crashing(monkeypatch, capsys):
    monkeypatch.setattr(verify_suite.requests, "get", lambda *a, **k: Resp(200, {"voices": []}))

    def boom():
        raise RuntimeError("login failed")

    monkeypatch.setattr(verify_suite, "load_admin", boom)
    assert verify_suite.main() == 1
    assert "[FAIL] admin auth" in capsys.readouterr().out


# ------------------------------------------------------------ credentials (#22 #46)


def test_no_well_known_default_password_anywhere():
    root = Path(common.__file__).resolve().parent.parent.parent
    for rel in ("tools/librechat_seed/common.py", "scripts/librechat_bootstrap.py"):
        assert "NotASecret123" not in (root / rel).read_text(encoding="utf-8")


def test_state_file_is_private_and_atomic(tmp_path, monkeypatch):
    monkeypatch.setattr(common, "STATE_DIR", tmp_path)
    monkeypatch.setattr(common, "STATE_FILE", tmp_path / "admin.json")
    common._write_state(common.AdminState("e", "p", "t", "u"))
    assert json.loads((tmp_path / "admin.json").read_text())["token"] == "t"
    if sys.platform != "win32":
        assert stat.S_IMODE(os.stat(tmp_path / "admin.json").st_mode) == 0o600


def test_load_admin_requires_credentials_when_nothing_is_configured(monkeypatch, tmp_path):
    monkeypatch.setattr(common, "STATE_FILE", tmp_path / "none.json")
    monkeypatch.setattr(common, "_CACHED", None)
    monkeypatch.delenv("LC_ADMIN_EMAIL", raising=False)
    monkeypatch.delenv("LC_ADMIN_PASSWORD", raising=False)
    with pytest.raises(RuntimeError, match="bootstrap"):
        common.load_admin()


def test_env_credentials_beat_the_state_file_and_stored_jwt_is_tried_first(monkeypatch, tmp_path):
    state = tmp_path / "admin.json"
    monkeypatch.setattr(common, "STATE_DIR", tmp_path)
    monkeypatch.setattr(common, "STATE_FILE", state)
    monkeypatch.setattr(common, "_CACHED", None)
    common._write_state(common.AdminState("old@x", "oldpw", "oldtok", "u0"))
    logins = []
    monkeypatch.setattr(common, "_token_valid", lambda t: t == "oldtok")
    monkeypatch.setattr(common, "_login", lambda e, p: (logins.append((e, p)), ("newtok", "u1"))[1])
    # same identity, valid JWT: no login at all (rate limit)
    monkeypatch.delenv("LC_ADMIN_EMAIL", raising=False)
    monkeypatch.delenv("LC_ADMIN_PASSWORD", raising=False)
    assert common.load_admin().token == "oldtok" and logins == []
    # changed env credentials are honoured even though a state file exists
    monkeypatch.setattr(common, "_CACHED", None)
    monkeypatch.setenv("LC_ADMIN_EMAIL", "new@x")
    monkeypatch.setenv("LC_ADMIN_PASSWORD", "newpw")
    st = common.load_admin()
    assert (st.email, st.token) == ("new@x", "newtok") and logins == [("new@x", "newpw")]


def test_bootstrap_fails_when_promotion_fails(monkeypatch, tmp_path):
    import librechat_bootstrap as b

    monkeypatch.setattr(b, "STATE_FILE", tmp_path / "s.json")
    monkeypatch.setattr(b, "STATE_DIR", tmp_path)
    monkeypatch.setattr(b, "_read_state", lambda: None)
    monkeypatch.setattr(b, "_register", lambda *a, **k: True)
    monkeypatch.setenv("LC_ADMIN_EMAIL", "a@b")
    monkeypatch.setenv("LC_ADMIN_PASSWORD", "pw")

    def fail(_):
        raise RuntimeError("mongosh missing")

    monkeypatch.setattr(b, "_promote_to_admin", fail)
    written = []
    monkeypatch.setattr(b, "_write_state", lambda s: written.append(s))
    assert b.main() == 1 and written == []


def test_bootstrap_does_not_persist_a_non_admin_token(monkeypatch, tmp_path):
    import librechat_bootstrap as b

    monkeypatch.setattr(b, "_read_state", lambda: None)
    monkeypatch.setattr(b, "_register", lambda *a, **k: True)
    monkeypatch.setattr(b, "_promote_to_admin", lambda e: None)
    monkeypatch.setattr(b, "_login", lambda e, p: ("jwt-user-role", "u"))
    monkeypatch.setattr(b, "_is_admin", lambda t: False)
    written = []
    monkeypatch.setattr(b, "_write_state", lambda s: written.append(s))
    monkeypatch.setenv("LC_ADMIN_EMAIL", "a@b")
    monkeypatch.setenv("LC_ADMIN_PASSWORD", "pw")
    assert b.main() == 1 and written == []


# ------------------------------------------------------------ idempotent rerun (#228)


class FakeLibreChat:
    """Just enough of the prompts API to run prompts.main() twice."""

    def __init__(self):
        self.groups: dict[str, dict] = {}
        self.prompts: dict[str, list[dict]] = {}
        self.posts = 0

    def _p(self, text):
        self.next_id = getattr(self, "next_id", 0) + 1
        return {"_id": f"p{self.next_id}", "prompt": text}

    def __call__(self, method, path, **kw):
        import re

        if method == "GET" and path.startswith("/api/prompts/groups"):
            return Resp(200, {"promptGroups": list(self.groups.values())})
        if method == "GET" and path.startswith("/api/prompts?groupId="):
            gid = path.split("=")[1]
            return Resp(200, self.prompts.get(gid, []))
        if method == "POST" and path == "/api/prompts":
            self.posts += 1
            g = dict(kw["json"]["group"])
            g["_id"] = f"g{len(self.groups) + 1}"
            self.groups[g["_id"]] = g
            self.prompts[g["_id"]] = [self._p(kw["json"]["prompt"]["prompt"])]
            return Resp(200, {"group": g})
        m = re.match(r"/api/prompts/groups/(\w+)/prompts", path)
        if method == "POST" and m:
            self.posts += 1
            self.prompts[m.group(1)].append(self._p(kw["json"]["prompt"]["prompt"]))
            return Resp(200, {})
        m = re.match(r"/api/prompts/(\w+)$", path)
        if method == "DELETE" and m:
            gid = kw["params"]["groupId"]
            self.prompts[gid] = [p for p in self.prompts[gid] if p["_id"] != m.group(1)]
            return Resp(200, {})
        if method == "PUT" and path.startswith("/api/permissions/promptGroup/"):
            return Resp(200, {})
        return Resp(404, {})


def test_prompts_seeding_is_idempotent_and_publishes_every_command(monkeypatch, tmp_path):
    fake = FakeLibreChat()
    cat = tmp_path / "p.yaml"
    cat.write_text(yaml.safe_dump({"groups": [
        {"name": "G", "prompts": [{"command": "a", "prompt": "one"}, {"command": "b", "prompt": "two"},
                                  {"prompt": "three"}]}]}))
    monkeypatch.setattr(prompts, "PROMPTS_YAML", cat)
    monkeypatch.setattr(prompts, "MANAGED_STATE", tmp_path / "managed.json")
    monkeypatch.setattr(prompts, "lc_curl", fake)
    monkeypatch.setattr(prompts, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    assert prompts.main() == 0
    first = fake.posts
    assert {g.get("command") for g in fake.groups.values()} == {"a", "b"}
    assert first == 3  # 2 groups + the uncommanded prompt
    assert prompts.main() == 0
    assert fake.posts == first, "rerun must create nothing"
    assert set(json.loads((tmp_path / "managed.json").read_text())) == {"G", "G / b"}


def test_edited_prompt_replaces_the_old_text_instead_of_appending(monkeypatch, tmp_path):
    fake = FakeLibreChat()
    cat = tmp_path / "p.yaml"
    monkeypatch.setattr(prompts, "PROMPTS_YAML", cat)
    monkeypatch.setattr(prompts, "MANAGED_STATE", tmp_path / "managed.json")
    monkeypatch.setattr(prompts, "lc_curl", fake)
    monkeypatch.setattr(prompts, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())

    cat.write_text(yaml.safe_dump({"groups": [{"name": "G", "prompts": [{"prompt": "OLD TEXT"}, {"prompt": "keep"}]}]}))
    assert prompts.main() == 0
    cat.write_text(yaml.safe_dump({"groups": [{"name": "G", "prompts": [{"prompt": "NEW TEXT"}, {"prompt": "keep"}]}]}))
    assert prompts.main() == 0
    texts = sorted(p["prompt"] for ps in fake.prompts.values() for p in ps)
    assert texts == ["NEW TEXT", "keep"]  # was ["NEW TEXT", "OLD TEXT", "keep"]


def test_stale_prompt_ids_never_empties_a_group():
    items = [{"_id": "1", "prompt": "a"}, {"_id": "2", "prompt": "b"}]
    assert prompts.stale_prompt_ids(items, ["a"]) == ["2"]
    assert prompts.stale_prompt_ids(items, ["zzz"]) == []


def test_agents_removed_from_the_catalogue_are_pruned():
    import agents

    assert agents.stale_agents({"a": "1", "b": "2"}, {"a": "1"}) == [("b", "2")]
    assert agents.stale_agents({}, {"a": "1"}) == []


def test_admin_state_dir_is_private(tmp_path, monkeypatch):
    if sys.platform == "win32":
        pytest.skip("POSIX permission bits")
    d = tmp_path / "state"
    monkeypatch.setattr(common, "STATE_DIR", d)
    monkeypatch.setattr(common, "STATE_FILE", d / "admin.json")
    common._write_state(common.AdminState("e", "p", "t", "u"))
    assert stat.S_IMODE(os.stat(d).st_mode) == 0o700


windows_only = pytest.mark.skipif(
    sys.platform != "win32",
    reason="checks a Windows ACL with icacls; test_admin_state_dir_is_private checks the POSIX mode bits",
)


def _windows_dacl(path, scratch):
    """(DACL flags, entries) of ``path``, read from the SDDL text that ``icacls /save`` writes.

    An entry is [type, flags, rights, object, inherited object, trustee]. SDDL does not depend on
    the display language: the trustee is a SID, or an alias for a well-known group
    (WD = Everyone, BU = BUILTIN\\Users, AU = Authenticated Users)."""
    saved = scratch / (path.name + ".acl")
    icacls = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "icacls.exe"
    subprocess.run([str(icacls), str(path), "/save", str(saved)], check=True, capture_output=True, timeout=30)
    sddl = saved.read_bytes().decode("utf-16-le").splitlines()[1]
    flags, entries = re.search(r"D:([A-Z]*)((?:\([^)]*\))*)", sddl).groups()
    return flags, [entry.split(";") for entry in re.findall(r"\(([^)]*)\)", entries)]


@windows_only
def test_admin_state_is_readable_only_by_the_current_windows_user(tmp_path, monkeypatch):
    d = tmp_path / "state"
    monkeypatch.setattr(common, "STATE_DIR", d)
    monkeypatch.setattr(common, "STATE_FILE", d / "admin.json")
    common._write_state(common.AdminState("e", "p", "t", "u"))
    common._write_state(common.AdminState("e", "p", "t2", "u"))  # a restricted file can still be replaced
    assert common._read_state().token == "t2"
    me = common._current_user_sid()
    for path, inherit in ((d / "admin.json", ""), (d, "OICI")):
        flags, entries = _windows_dacl(path, tmp_path)
        assert "P" in flags, f"{path.name}: access is still inherited from the parent folder ({flags})"
        # one allow entry, for this user: nothing for Everyone, BUILTIN\Users or Authenticated Users
        assert [(e[0], e[1], e[5]) for e in entries] == [("A", inherit, me)], entries
        assert not {e[5] for e in entries} & {"WD", "BU", "AU", "S-1-1-0", "S-1-5-32-545", "S-1-5-11"}


@windows_only
def test_restricting_fails_loudly_when_icacls_cannot_apply_it(tmp_path):
    with pytest.raises(RuntimeError, match="Could not restrict .*missing.json"):
        common.restrict_to_current_user(tmp_path / "missing.json", "(R,W,D)")


def test_admin_state_is_not_written_when_it_cannot_be_restricted(tmp_path, monkeypatch):
    d = tmp_path / "state"
    monkeypatch.setattr(common, "STATE_DIR", d)
    monkeypatch.setattr(common, "STATE_FILE", d / "admin.json")
    monkeypatch.setattr(common, "_WINDOWS", True)

    def refuse(path, rights):
        raise RuntimeError(f"Could not restrict {path}")

    monkeypatch.setattr(common, "restrict_to_current_user", refuse)
    with pytest.raises(RuntimeError, match="Could not restrict"):
        common._write_state(common.AdminState("e", "p", "t", "u"))
    assert list(d.iterdir()) == []  # neither the state file nor a temporary copy of the password


def test_runbook_agent_count_matches_the_generated_catalogue():
    root = Path(common.__file__).resolve().parent
    n = len(yaml.safe_load((root / "agents.generated.yaml").read_text(encoding="utf-8"))["agents"])
    runbook = (root.parent.parent / "scripts" / "RELEASE_RUNBOOK.md").read_text(encoding="utf-8")
    assert f"| Agents | {n} " in runbook


# ------------------------------------------------------------ #330


def _snapshot(**overrides):
    data = {
        "chapters": [{"num": n, "slug": f"c{n}", "title": f"T{n}", "hero": "h"} for n in range(11)],
        "equations": [{"id": f"eq_{n}_x"} for n in range(12)],
        "models": [{"id": "m", "name": "M"}],
        "sessions": [{"chapter": 1, "slug": "s", "minutes": 5, "title": "S"}],
        "glossary": [{"key": "k", "name": "n"}],
        "labs": ["lab"],
        "paths": ["kid", "real"],
    }
    data.update(overrides)
    return data


def _generator(monkeypatch, tmp_path, name, content):
    """Point a generator at a made-up snapshot and a temp output file."""
    import importlib
    import json

    mod = importlib.import_module(name)
    source = tmp_path / "suite_content.json"
    source.write_text(json.dumps(content))
    out = tmp_path / f"{name}.yaml"
    monkeypatch.setattr(mod, "CONTENT_JSON", source)
    monkeypatch.setattr(mod, "OUT_YAML" if name.startswith("agents") else "OUTPUT_YAML", out)
    monkeypatch.delenv("SEED_ALLOW_SHRINK", raising=False)
    return mod, source, out


@pytest.mark.parametrize("name", ["agents_from_content", "prompts_from_content"])
@pytest.mark.parametrize("content", [{}, [], _snapshot(chapters=[]), _snapshot(glossary=None)])
def test_an_empty_or_partial_snapshot_is_refused(monkeypatch, tmp_path, name, content):
    mod, _, out = _generator(monkeypatch, tmp_path, name, content)
    assert mod.main() == 1
    assert not out.exists()


@pytest.mark.parametrize("name,truncated", [
    ("agents_from_content", {"chapters": _snapshot()["chapters"][:3]}),
    ("prompts_from_content", {"chapters": _snapshot()["chapters"][:3]}),
    ("prompts_from_content", {"equations": [{"id": "eq_1_x"}]}),  # same groups, smaller dropdowns
])
def test_a_truncated_snapshot_cannot_shrink_the_catalogue(monkeypatch, tmp_path, name, truncated):
    import json

    mod, source, out = _generator(monkeypatch, tmp_path, name, _snapshot())
    assert mod.main() == 0
    before = out.read_text(encoding="utf-8")
    source.write_text(json.dumps(_snapshot(**truncated)))
    assert mod.main() == 1
    assert out.read_text(encoding="utf-8") == before
    monkeypatch.setenv("SEED_ALLOW_SHRINK", "1")  # deliberate removal
    assert mod.main() == 0 and out.read_text(encoding="utf-8") != before


def test_agent_reconcile_refuses_a_mass_delete(monkeypatch):
    import guards

    monkeypatch.delenv("SEED_ALLOW_SHRINK", raising=False)
    assert guards.mass_removal(2, 27) is None
    assert guards.mass_removal(11, 27)
    assert guards.mass_removal(13, 16)
    monkeypatch.setenv("SEED_ALLOW_SHRINK", "1")
    assert guards.mass_removal(11, 27) is None


def test_agents_seeder_does_not_delete_most_of_the_catalogue(monkeypatch, tmp_path):
    import json

    import agents

    catalogue = tmp_path / "agents.yaml"
    catalogue.write_text("agents:\n- {slug: a0, name: A0}\n")
    state = tmp_path / "state.json"
    state.write_text(json.dumps({f"a{i}": f"id{i}" for i in range(12)}))
    deleted = []

    class Response:
        status_code = 200

        def raise_for_status(self):
            pass

        def json(self):
            return {"id": "id0", "_id": "m0"}

    def fake(method, url, **kwargs):
        if method == "DELETE":
            deleted.append(url)
        return Response()

    monkeypatch.delenv("SEED_ALLOW_SHRINK", raising=False)
    monkeypatch.setattr(agents, "AGENTS_YAML", catalogue)
    monkeypatch.setattr(agents, "AGENTS_STATE", state)
    monkeypatch.setattr(agents, "FILES_STATE", tmp_path / "none.json")
    monkeypatch.setattr(agents, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    monkeypatch.setattr(agents, "list_agents", lambda token: [])
    monkeypatch.setattr(agents, "lc_curl", fake)
    monkeypatch.setattr(agents, "_payload", lambda *a: {})
    monkeypatch.setattr(agents, "_ensure_file_ids_attached", lambda *a: None)
    monkeypatch.setattr(agents, "_share_agent_public", lambda *a: None)

    assert agents.main() == 1
    assert deleted == []
    assert len(json.loads(state.read_text())) == 12  # still tracked for later


# ------------------------------------------------------------ #98: the 39 slash commands reach LibreChat


def _authored_commands() -> dict[str, str]:
    """{command: prompt text} as authored in prompts.yaml."""
    cfg = yaml.safe_load((Path(prompts.__file__).parent / "prompts.yaml").read_text(encoding="utf-8"))
    out = {}
    for g in cfg["groups"]:
        for i, p in enumerate(g.get("prompts") or []):
            command = p.get("command") or (i == 0 and g.get("command"))
            if command:
                assert command not in out, f"{command} authored twice"
                out[command] = p["prompt"]
    return out


def _commands_as_seeded(cfg: dict) -> list[tuple[str, str]]:
    """(command, production prompt) per seeded group: a command inserts its group's first prompt."""
    return [(g["command"], g["prompts"][0]["prompt"]) for g in prompts.expand_groups(cfg) if g.get("command")]


def test_the_shipped_catalogue_carries_the_39_authored_slash_commands():
    authored = _authored_commands()
    assert len(authored) == 39
    shipped = Path(prompts.__file__).parent / "prompts.generated.yaml"
    cfg = yaml.safe_load(shipped.read_text(encoding="utf-8"))
    seeded = _commands_as_seeded(cfg)
    commands = [c for c, _ in seeded]
    assert len(commands) == 39 and len(set(commands)) == 39  # all of them, each once
    assert dict(seeded) == authored  # each on the prompt it was written for
    # Every command group holds that prompt alone, so it is the group's production prompt.
    for g in prompts.expand_groups(cfg):
        if g.get("command"):
            assert [p.get("command") for p in g["prompts"]] == [g["command"]], g["name"]
    # The committed file is what the generator makes of it now (regenerated, not hand-edited).
    regenerated = prompts_from_content.with_authored_commands(cfg, prompts_from_content.load_authored())
    assert regenerated == cfg
    assert yaml.safe_dump(regenerated, sort_keys=False, allow_unicode=True, width=120) == shipped.read_text(
        encoding="utf-8"
    )
    # The README's counts are this file's.
    generated = [g for g in cfg["groups"] if not any(p.get("command") for p in g["prompts"])]
    n_prompts = sum(len(g["prompts"]) for g in generated)
    readme = (Path(prompts.__file__).parent / "README.md").read_text(encoding="utf-8")
    assert f"{len(generated)} generated groups ({n_prompts} prompts) and {len(authored)} slash-command groups" in readme


def test_the_generator_writes_the_authored_commands_from_a_snapshot(monkeypatch, tmp_path):
    mod, _, out = _generator(monkeypatch, tmp_path, "prompts_from_content", _snapshot())
    assert mod.main() == 0
    cfg = yaml.safe_load(out.read_text(encoding="utf-8"))
    assert dict(_commands_as_seeded(cfg)) == _authored_commands()
    names = {g["name"] for g in cfg["groups"]}
    # Chapter groups take the catalogue's title; no second group per chapter appears.
    assert "Ch 1 - T1 / ch1-big-idea" in names
    assert not [n for n in names if n.startswith("Ch 1 - Active Inference Overview")]
    assert len(names) == len(cfg["groups"])
    # Without a snapshot, --commands-only leaves a current catalogue as it is.
    before = out.read_bytes()
    monkeypatch.setattr(mod, "CONTENT_JSON", tmp_path / "absent.json")
    assert mod.main(["--commands-only"]) == 0
    assert out.read_bytes() == before and b"\r\n" not in before


def test_seeding_the_shipped_catalogue_publishes_every_command_on_its_prompt(monkeypatch, tmp_path):
    fake = FakeLibreChat()
    monkeypatch.setattr(prompts, "PROMPTS_YAML", Path(prompts.__file__).parent / "prompts.generated.yaml")
    monkeypatch.setattr(prompts, "MANAGED_STATE", tmp_path / "managed.json")
    monkeypatch.setattr(prompts, "lc_curl", fake)
    monkeypatch.setattr(prompts, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    assert prompts.main() == 0
    published = {g["command"]: fake.prompts[gid][0]["prompt"] for gid, g in fake.groups.items() if g.get("command")}
    assert published == _authored_commands()
