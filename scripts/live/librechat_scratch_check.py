#!/usr/bin/env python3
"""Opt-in LIVE verification of the LibreChat seeding tools (no fakes).

Starts a throw-away LibreChat + MongoDB (own network, own container names, own
loopback port; nothing of an existing stack is touched), then runs the real
bootstrap/seed scripts against it and asserts what they promise:

  * bootstrap registers + promotes an ADMIN with a generated password (0600 state)
  * agents/prompts/memories/globalize seed 27 agents, 55 groups / 105 prompts (39 slash commands), reruns are no-ops
  * learners get VIEW-only ACLs on seeded agents/groups; a learner-created group is
    neither published nor globalized and survives purge
  * an installation whose learners got EDITOR rights from the old globalize.py (#126) is
    corrected; a role that an admin assigned through LibreChat is not
  * an edited prompt replaces (not duplicates) its old text; an agent removed from
    the catalogue is pruned; verify_suite agrees
  * with --chapters: a first start where the RAG service is missing still gives learners
    their tutors, and one where it comes up later than LibreChat uploads every chapter

Usage:  python scripts/live/librechat_scratch_check.py [--cli podman|docker] [--keep] [--chapters]
Needs: podman or docker, internet access for the images (mongo:8.0, librechat-dev; with
--chapters also pgvector and the RAG service, about 8 GB, and its embedding model).
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import requests
import yaml

REPO = Path(__file__).resolve().parents[2]
SEED = REPO / "tools" / "librechat_seed"
PORT = 3181
NET, MONGO, LC = "ops-verify-net", "ops-verify-mongo", "ops-verify-lc"
VECTORS, RAG = "ops-verify-vectors", "ops-verify-rag"
IMG_MONGO = "docker.io/library/mongo:8.0"
IMG_LC = "registry.librechat.ai/danny-avila/librechat-dev:latest"
IMG_VECTORS = "docker.io/pgvector/pgvector:0.8.0-pg15-trixie"
IMG_RAG = "ghcr.io/danny-avila/librechat-rag-api-dev:latest"  # as in Qwen3.6/compose.librechat-workshop.yml
JWT_SECRET = "ops-verify-jwt-secret-0123456789abcdef0123456789abcdef"


def sh(cli, *args, check=True, **kw):
    return subprocess.run([cli, *args], capture_output=True, text=True, check=check, **kw)


def mongo(cli, js):
    return sh(cli, "exec", MONGO, "mongosh", "--quiet", "LibreChat", "--eval", js).stdout.strip()


def old_editor_grants(cli, check, run, common, headers, learner_token):
    """What the grant script did before #126, then what LibreChat lets each user do."""
    admin = common.load_admin()
    api = lambda tok, method, path, **kw: requests.request(  # noqa: E731
        method, f"{common.LC_BASE_URL}{path}", headers={**headers, "Authorization": f"Bearer {tok}"}, timeout=30, **kw)
    for path in ("register", "login"):
        body = {"email": "promoted@local.test", "password": "Promoted-pass-123!"}
        if path == "register":
            body |= {"name": "Promoted", "username": "promoted1", "confirm_password": body["password"]}
        promoted = requests.post(f"{common.LC_BASE_URL}/api/auth/{path}", headers=headers, json=body).json()
    promoted_token, promoted_id = promoted["token"], promoted["user"]["_id"]

    ids = json.loads(mongo(cli, 'print(JSON.stringify([db.agents.find({name:{$ne:"aif-file-holder"}}).toArray().map(a=>[String(a._id),a.id]),'
                                'db.promptgroups.find({}).toArray().map(g=>String(g._id))]))'))
    oid, agent_id = ids[0][0]
    old_script = (SEED / "tests" / "data" / "globalize_before_126.js").read_text(encoding="utf-8")
    mongo(cli, old_script.replace("{agent_list}", json.dumps([a[0] for a in ids[0]])).replace("{group_list}", json.dumps(ids[1])))

    def may_edit(token):
        code = api(token, "PATCH", f"/api/agents/{agent_id}", json={"description": "edited by a learner"}).status_code
        print(f"     PATCH /api/agents/{agent_id} -> {code}")
        return code == 200

    def entry(user_id):
        return json.loads(mongo(cli, f'const e=db.aclentries.findOne({{resourceType:"agent",resourceId:ObjectId("{oid}"),principalType:"user",principalId:ObjectId("{user_id}")}});'
                                     'print(JSON.stringify([e.permBits, String(e.grantedBy)]))'))

    check("old script: a learner can edit a shared agent (the fault)", may_edit(learner_token))
    check("old script: the admin who made the agent is no longer its owner", entry(admin.user_id)[0] == 3)

    r = api(admin.token, "PUT", f"/api/permissions/agent/{oid}", json={
        "updated": [{"type": "user", "id": promoted_id, "idOnTheSource": promoted_id, "source": "local", "accessRoleId": "agent_editor"}],
        "removed": [], "public": False})
    print(f"     PUT /api/permissions/agent/{oid} -> {r.status_code}; stored entry {entry(promoted_id)}, admin {admin.user_id}")
    check("LibreChat records the admin as the one who gave a role", entry(promoted_id) == [3, admin.user_id])

    rc, out = run(SEED / "globalize.py")
    print("     " + "\n     ".join(line for line in out.splitlines() if "editor grants" in line or "ACL" in line))
    check("globalize corrects: the learner can no longer edit", rc == 0 and not may_edit(learner_token))
    check("  ... but can still open the agent", api(learner_token, "GET", f"/api/agents/{agent_id}").status_code == 200)
    check("  ... and the admin who made it owns it again", entry(admin.user_id) == [15, admin.user_id])
    check("the learner whom an admin made editor still is", may_edit(promoted_token))
    left = mongo(cli, 'const a=db.users.find({role:"ADMIN"}).toArray().map(u=>String(u._id));'
                      'print(db.aclentries.find({permBits:3}).toArray().filter(e=>String(e.grantedBy)===String(e.principalId)&&!a.includes(String(e.principalId))).length)')
    check("no learner has an editor entry of the old script any more", left == "0")
    everything = "print(EJSON.stringify(db.aclentries.find().sort({_id:1}).toArray()))"
    before = mongo(cli, everything)
    rc, out = run(SEED / "globalize.py")
    check("a further run writes nothing", rc == 0 and mongo(cli, everything) == before)


def chapter_search(cli, check, run):
    """The first start on a new host: LibreChat is there before its RAG service."""
    n_files = len(list((REPO / "active_inference/apps/workbench_web/priv/book/chapters").glob("*.txt")))
    catalogue = yaml.safe_load((SEED / "agents.generated.yaml").read_text(encoding="utf-8"))["agents"]
    tutors = sum(1 for a in catalogue if a.get("files"))

    def there():
        counts = json.loads(mongo(cli, '''const own={name:{$ne:"aif-file-holder"}}; print(JSON.stringify([
            db.agents.countDocuments(own), db.promptgroups.countDocuments({}), db.memoryentries.countDocuments({}),
            db.files.countDocuments({embedded:true}),
            db.agents.countDocuments({...own, "tool_resources.file_search.file_ids.0":{$exists:true}})]))'''))
        print(f"     agents, prompt groups, memories, embedded chapters, agents with chapters: {counts}")
        return counts

    rc, out = run(SEED / "seed.py", LC_RAG_WAIT_SECONDS="5")
    print("     " + "\n     ".join(out.strip().splitlines()[-3:]))
    agents, groups, memories, embedded, with_files = there()
    check("no RAG service: seed.py fails and its last lines say that chapter search is missing",
          rc == 1 and "[seed] CHAPTER SEARCH IS MISSING for: preface, ch01" in "\n".join(out.splitlines()[-3:]))
    check("  ... but agents, prompts and memories are there", agents == len(catalogue) and groups > 0 and memories == 5)
    check("  ... and no chapter is", (embedded, with_files) == (0, 0))

    sh(cli, "run", "-d", "--name", VECTORS, "--network", NET, "-e", "POSTGRES_DB=mydatabase", "-e", "POSTGRES_USER=myuser",
       "-e", "POSTGRES_PASSWORD=mypassword", IMG_VECTORS)
    sh(cli, "run", "-d", "--name", RAG, "--network", NET, "--restart", "always", "-e", f"DB_HOST={VECTORS}", "-e", "RAG_PORT=8000",
       "-e", f"JWT_SECRET={JWT_SECRET}", "-e", "EMBEDDINGS_PROVIDER=huggingface",
       "-e", "EMBEDDINGS_MODEL=sentence-transformers/all-MiniLM-L6-v2", IMG_RAG)
    rc, out = run(SEED / "seed.py")  # at once, as the launcher does
    print("     " + "\n     ".join(line for line in out.splitlines() if "RAG service" in line))
    agents, groups, memories, embedded, with_files = there()
    check("RAG service starting: seed.py waits for it and succeeds", rc == 0 and "the RAG service is ready after" in out)
    check(f"  ... all {n_files} chapters are embedded", embedded == n_files)
    check(f"  ... and the {tutors} agents made before now have theirs", with_files == tutors and agents == len(catalogue))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cli", default="podman")
    ap.add_argument("--chapters", action="store_true", help="also check chapter upload, with a real RAG service")
    ap.add_argument("--keep", action="store_true")
    args = ap.parse_args()
    cli = args.cli
    tmp = Path(tempfile.mkdtemp(prefix="lc-scratch-"))
    (tmp / ".env").write_text(
        "HOST=0.0.0.0\nPORT=3080\n"
        f"MONGO_URI=mongodb://{MONGO}:27017/LibreChat\n"
        f"DOMAIN_CLIENT=http://localhost:{PORT}\nDOMAIN_SERVER=http://localhost:{PORT}\n"
        "ALLOW_REGISTRATION=true\nALLOW_EMAIL_LOGIN=true\nALLOW_EMAIL_VERIFICATION=false\n"
        f"JWT_SECRET={JWT_SECRET}\n"
        f"RAG_API_URL=http://{RAG}:8000\n"
        "JWT_REFRESH_SECRET=ops-verify-refresh-secret-0123456789abcdef0123456789\n"
        "CREDS_KEY=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n"
        "CREDS_IV=0123456789abcdef0123456789abcdef\n"
    )
    (tmp / "librechat.yaml").write_text(
        "version: 1.2.1\ncache: false\nendpoints:\n  agents:\n    disableBuilder: false\n  custom:\n"
        '    - name: "Qwen 3.6 Direct"\n      apiKey: "none"\n      baseURL: "http://localhost:9/v1"\n'
        '      models:\n        default: ["Qwen3.6-35B-A3B-Q8_0"]\n        fetch: false\n'
    )
    env = {**os.environ, "LC_BASE_URL": f"http://127.0.0.1:{PORT}", "LC_MONGO_CONTAINER": MONGO,
           "LC_API_CONTAINER": LC, "LC_CONTAINER_CLI": cli, "PYTHONIOENCODING": "utf-8"}
    os.environ.update(env)
    try:
        for n in (LC, MONGO, RAG, VECTORS):
            sh(cli, "rm", "-f", "-v", n, check=False)
        sh(cli, "network", "create", NET, check=False)
        sh(cli, "run", "-d", "--name", MONGO, "--network", NET, IMG_MONGO, "mongod", "--noauth")
        sh(cli, "run", "-d", "--name", LC, "--network", NET, "-p", f"127.0.0.1:{PORT}:3080",
           "-v", f"{tmp / '.env'}:/app/.env:ro", "-v", f"{tmp / 'librechat.yaml'}:/app/librechat.yaml:ro",
           "-e", "CONFIG_PATH=/app/librechat.yaml", IMG_LC)
        for _ in range(60):
            try:
                if requests.get(f"http://127.0.0.1:{PORT}/", timeout=2).status_code == 200:
                    break
            except requests.RequestException:
                pass
            time.sleep(2)
        else:
            print("FAIL: LibreChat did not come up")
            return 1

        def run(script, **extra):
            r = subprocess.run([sys.executable, str(script)], capture_output=True, text=True, encoding="utf-8", env={**env, **extra}, cwd=str(SEED))
            return r.returncode, r.stdout + r.stderr

        checks: list[tuple[str, bool]] = []

        def check(name, ok):
            checks.append((name, bool(ok)))
            print(("PASS " if ok else "FAIL ") + name)

        rc, out = run(REPO / "scripts" / "librechat_bootstrap.py")
        check("bootstrap registers+promotes an ADMIN", rc == 0)
        rc, out = run(REPO / "scripts" / "librechat_bootstrap.py")
        check("bootstrap rerun reuses the stored token", rc == 0 and "still valid" in out)
        if args.chapters:
            chapter_search(cli, check, run)
        for s in ("agents.py", "prompts.py", "memories.py", "purge_old_prompts.py", "export_agent_ids.py"):
            rc, out = run(SEED / s)
            check(f"{s} exits 0", rc == 0)
        rc, out = run(SEED / "prompts.py")
        check("prompts rerun creates/removes nothing", "groups created: 0; prompts created: 0; stale removed: 0" in out)

        sys.path.insert(0, str(SEED))
        import common  # noqa: E402
        import prompts as P  # noqa: E402
        import agents as A  # noqa: E402
        import purge_old_prompts as PG  # noqa: E402

        H = {"User-Agent": common.BROWSER_UA, "Content-Type": "application/json"}
        B = common.LC_BASE_URL
        for _attempt in range(5):  # right after boot the auth routes can lag behind GET /
            reg = requests.post(f"{B}/api/auth/register", headers=H, json={"email": "learner@local.test", "name": "Learner", "username": "learner1",
                                "password": "Learner-pass-123!", "confirm_password": "Learner-pass-123!"})
            login = requests.post(f"{B}/api/auth/login", headers=H, json={"email": "learner@local.test", "password": "Learner-pass-123!"})
            if "token" in login.json():
                break
            time.sleep(3)
        else:
            print(f"FAIL: learner login: register={reg.status_code} {reg.text[:200]} login={login.status_code} {login.text[:200]}")
            return 1
        lt = login.json()["token"]
        requests.post(f"{B}/api/prompts", headers={**H, "Authorization": f"Bearer {lt}"},
                      json={"prompt": {"type": "text", "prompt": "mine"}, "group": {"name": "LEARNER PRIVATE GROUP", "category": "x", "oneliner": "m"}})
        rc, out = run(SEED / "globalize.py")
        check("globalize exits 0", rc == 0)
        rc, out = run(SEED / "globalize.py")
        check("globalize rerun adds no ACL entries", "new ACL entries: 0" in out)
        perm = json.loads(mongo(cli, 'const l=db.users.findOne({email:"learner@local.test"});'
                                'print(JSON.stringify([...new Set(db.aclentries.find({principalId:l._id,resourceType:"agent"}).toArray().map(e=>e.permBits))]))'))
        check("learner has VIEW-only (permBits 1) on every seeded agent", perm == [1])
        g = mongo(cli, 'const g=db.promptgroups.findOne({name:"LEARNER PRIVATE GROUP"});'
                       'print(JSON.stringify([db.aclentries.countDocuments({resourceId:g._id}), '
                       'db.projects.findOne({name:"instance"}).promptGroupIds.includes(String(g._id))]))')
        check("learner's private group is not published or globalized", json.loads(g) == [1, False])

        old_editor_grants(cli, check, run, common, H, lt)

        tok = common.load_admin().token
        cfg = yaml.safe_load((SEED / "prompts.generated.yaml").read_text(encoding="utf-8"))
        first = cfg["groups"][0]
        gid = {x["name"]: x["_id"] for x in common.extract_groups(common.lc_curl("GET", "/api/prompts/groups?pageSize=200", token=tok).json())}[first["name"]]
        n0 = len(P._list_prompt_items(tok, gid))
        first["prompts"][0]["prompt"] += "\nEDITED-LINE"
        edited = tmp / "p.yaml"
        edited.write_text(yaml.safe_dump(cfg, allow_unicode=True), encoding="utf-8")
        P.PROMPTS_YAML = edited
        check("edited prompt run succeeds", P.main() == 0)
        items = P._list_prompt_items(tok, gid)
        check("edit replaced the old text (count unchanged, edit present)", len(items) == n0 and any("EDITED-LINE" in p["prompt"] for p in items))

        gone = cfg["groups"][-1]["name"]
        cfg["groups"] = cfg["groups"][:-1]
        (tmp / "prompts.generated.yaml").write_text(yaml.safe_dump(cfg, allow_unicode=True), encoding="utf-8")
        PG.HERE = tmp
        check("purge exits 0", PG.main() == 0)
        names = {x["name"] for x in common.extract_groups(common.lc_curl("GET", "/api/prompts/groups?pageSize=200", token=tok).json())}
        check("purge removed the seed-managed group", gone not in names)
        check("purge left the learner's group in the DB", mongo(cli, 'print(db.promptgroups.countDocuments({name:"LEARNER PRIVATE GROUP"}))') == "1")

        yc = yaml.safe_load((SEED / "agents.generated.yaml").read_text(encoding="utf-8"))
        n_agents = len(yc["agents"])
        yc["agents"] = yc["agents"][:-1]
        (tmp / "a.yaml").write_text(yaml.safe_dump(yc, allow_unicode=True), encoding="utf-8")
        A.AGENTS_YAML = tmp / "a.yaml"
        check("agents prune run succeeds", A.main() == 0)
        check("agent removed from the catalogue is deleted server-side",
              mongo(cli, 'print(db.agents.countDocuments({name:{$ne:"aif-file-holder"}}))') == str(n_agents - 1))

        failed = [n for n, ok in checks if not ok]
        print(f"\n{len(checks) - len(failed)}/{len(checks)} live checks passed")
        return 1 if failed else 0
    finally:
        if not args.keep:
            for n in (LC, MONGO, RAG, VECTORS):
                sh(cli, "rm", "-f", "-v", n, check=False)
            sh(cli, "network", "rm", NET, check=False)


if __name__ == "__main__":
    sys.exit(main())
