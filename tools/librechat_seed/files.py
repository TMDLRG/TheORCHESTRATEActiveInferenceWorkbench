"""Upload chapter TXTs to LibreChat as RAG files.

Writes a map `{slug -> file_id}` to `scripts/.suite/state/librechat.files.json`
so the agents seeder can attach the right subset to each agent.

LibreChat's `/api/files` requires an agent_id when tool_resource=file_search,
so we maintain a hidden `aif-file-holder` agent that receives every upload;
real agents reference the same file_ids via PATCH tool_resources in agents.py.

Idempotent -- files present under the holder agent are reused rather than
re-uploaded.

LibreChat hands every upload to its RAG service, which starts later than LibreChat
itself (on a new host it first downloads its embedding model). So the uploads wait
until LibreChat can reach it, at most LC_RAG_WAIT_SECONDS.

Phase H of LIBRECHAT_EXTENSIONS_PLAN.md."""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import time
import uuid
from pathlib import Path

import requests

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import (  # noqa: E402
    BROWSER_UA,
    LC_API_CONTAINER,
    LC_BASE_URL,
    LC_CONTAINER_CLI,
    SUMMARY,
    atomic_write_text,
    lc_curl,
    list_agents,
    load_admin,
)

REPO_ROOT = HERE.parent.parent
CHAPTER_DIR = REPO_ROOT / "active_inference" / "apps" / "workbench_web" / "priv" / "book" / "chapters"
STATE_FILE = REPO_ROOT / "scripts" / ".suite" / "state" / "librechat.files.json"
HASH_FILE = REPO_ROOT / "scripts" / ".suite" / "state" / "librechat.files.sha256.json"

HOLDER_AGENT_NAME = "aif-file-holder"

RAG_WAIT_SECONDS = float(os.environ.get("LC_RAG_WAIT_SECONDS", "300"))
# Runs in LibreChat's container: the RAG service has no port on the host, and this is the
# address LibreChat will send the chapters to. Like LibreChat, it also looks in /app/.env.
RAG_PROBE_JS = """
try { require("dotenv").config({ quiet: true }); } catch {}
const url = process.env.RAG_API_URL;
if (!url) { console.log("rag:unset"); process.exit(0); }
fetch(url + "/health", { signal: AbortSignal.timeout(5000) }).then(
  r => console.log(r.ok ? "rag:up" : "rag:down HTTP " + r.status),
  e => console.log("rag:down " + ((e.cause && e.cause.code) || e.message)));
"""

CHAPTERS: dict[str, str] = {
    "preface": "preface.txt",
    "ch01": "ch01.txt",
    "ch02": "ch02.txt",
    "ch03": "ch03.txt",
    "ch04": "ch04.txt",
    "ch05": "ch05.txt",
    "ch06": "ch06.txt",
    "ch07": "ch07.txt",
    "ch08": "ch08.txt",
    "ch09": "ch09.txt",
    "ch10": "ch10.txt",
}


def _holder_agent_id(token: str) -> str:
    """Ensure a hidden holder agent exists; return its id.

    This agent is never surfaced to learners -- it only exists to satisfy
    LibreChat's `agent_id required` check when uploading RAG files."""
    existing = {a.get("name"): a for a in list_agents(token)}
    if HOLDER_AGENT_NAME in existing:
        return existing[HOLDER_AGENT_NAME]["id"]
    body = {
        "name": HOLDER_AGENT_NAME,
        "description": "Hidden holder -- receives RAG uploads so other agents can share the file ids.",
        "instructions": "Internal only.",
        "model": "Qwen3.6-35B-A3B-Q8_0",  # raw id; the modelSpec name is rejected (agents.yaml)
        "provider": "Qwen 3.6 Direct",
        "tools": ["file_search"],
    }
    r = lc_curl("POST", "/api/agents", token=token, json=body)
    r.raise_for_status()
    return r.json()["id"]


def _existing_files(token: str) -> dict[str, str]:
    r = lc_curl("GET", "/api/files", token=token)
    r.raise_for_status()
    return {item["filename"]: item["file_id"] for item in r.json() if item.get("embedded")}


def _ask_rag() -> str:
    """LibreChat's view of its RAG service: "rag:up", "rag:down <why>", "rag:unset", or
    "" when there is no container to ask."""
    try:
        r = subprocess.run([LC_CONTAINER_CLI, "exec", LC_API_CONTAINER, "node", "-e", RAG_PROBE_JS],
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return next((line for line in r.stdout.splitlines() if line.startswith("rag:")), "")


def wait_for_rag(limit: float) -> str | None:
    """Wait until LibreChat reaches its RAG service. Returns why uploads cannot work, or None."""
    start = time.monotonic()
    waiting = False
    while True:
        answer = _ask_rag()
        waited = time.monotonic() - start
        if answer == "rag:up":
            if waiting:
                print(f"[files] the RAG service is ready after {waited:.0f} s")
            return None
        if answer == "rag:unset":
            return "LibreChat has no RAG_API_URL, so it has no RAG service"
        if not answer:
            print(f"[files] no container {LC_API_CONTAINER} to ask about the RAG service; trying the uploads")
            return None
        if waited >= limit:
            return f"LibreChat did not reach its RAG service within {limit:.0f} s ({answer.removeprefix('rag:down ')})"
        if not waiting:
            print(f"[files] waiting for the RAG service, at most {limit:.0f} s "
                  f"({answer.removeprefix('rag:down ')}; a new host downloads the embedding model first)")
            waiting = True
        time.sleep(2)


def _upload(token: str, holder_id: str, slug: str, filename: str) -> str | None:
    path = CHAPTER_DIR / filename
    if not path.exists():
        print(f"  [{slug}] missing {path}, skipping", file=sys.stderr)
        return None
    file_id = str(uuid.uuid4())
    try:
        with path.open("rb") as fh:
            r = requests.post(
                f"{LC_BASE_URL}/api/files",
                headers={"User-Agent": BROWSER_UA, "Authorization": f"Bearer {token}"},
                files={"file": (filename, fh, "text/plain")},
                data={
                    "file_id": file_id,
                    "agent_id": holder_id,
                    "tool_resource": "file_search",
                    "endpoint": "agents",
                },
                timeout=180,
            )
    except requests.RequestException as e:
        print(f"  [{slug}] upload failed: {e}", file=sys.stderr)
        return None
    if r.status_code >= 300:
        print(f"  [{slug}] upload failed {r.status_code}: {r.text[:200]}", file=sys.stderr)
        return None
    body = r.json()
    return body.get("file_id")


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _load_json(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}
    return data if isinstance(data, dict) else {}


def plan(existing: dict[str, str], prev_ids: dict[str, str], prev_hashes: dict[str, str],
         chapter_dir: Path = None) -> dict[str, str]:
    """Decide per slug: "reuse" only when LibreChat still has the filename AND the
    local content hash equals the hash recorded at upload; otherwise "upload".

    Keyed by content (#127): editing ch01.txt used to print `reuse` and upload
    nothing, so corrected extracts never reached the vector store."""
    chapter_dir = chapter_dir or CHAPTER_DIR
    out: dict[str, str] = {}
    for slug, filename in CHAPTERS.items():
        path = chapter_dir / filename
        if not path.exists():
            out[slug] = "missing"
        elif filename in existing and prev_hashes.get(slug) == _sha256(path) and prev_ids.get(slug) == existing[filename]:
            out[slug] = "reuse"
        else:
            out[slug] = "upload"
    return out


def _say_what_is_missing(failed: list[str], searchable: set[str], why: str) -> None:
    missing = [s for s in failed if s not in searchable]
    outdated = [s for s in failed if s in searchable]
    lines = []
    if missing:
        lines.append(f"CHAPTER SEARCH IS MISSING for: {', '.join(missing)}. Tutors answer, but cannot look up the text.")
    if outdated:
        lines.append(f"Chapter search still uses the earlier text for: {', '.join(outdated)}.")
    lines.append(f"Cause: {why}. "
                 "Settings: scripts/RELEASE_RUNBOOK.md section 2. Then run tools/librechat_seed/seed.py again.")
    for line in lines:
        print(f"[files] {line}", file=sys.stderr)
    SUMMARY.extend(lines)


def main() -> int:
    admin = load_admin()
    print(f"[files] admin={admin.email}")

    holder_id = _holder_agent_id(admin.token)
    print(f"[files] holder agent_id={holder_id}")

    existing = _existing_files(admin.token)
    prev_ids = _load_json(STATE_FILE)
    prev_hashes = _load_json(HASH_FILE)
    decisions = plan(existing, prev_ids, prev_hashes)

    # Start from the previous state: a failed upload must not detach a file that
    # agents already reference (LibreChat replaces the whole file_ids list).
    result: dict[str, str] = dict(prev_ids)
    hashes: dict[str, str] = dict(prev_hashes)
    failed: list[str] = []
    why = wait_for_rag(RAG_WAIT_SECONDS) if "upload" in decisions.values() else None
    for slug, filename in CHAPTERS.items():
        decision = decisions[slug]
        if decision == "reuse":
            print(f"  [{slug}] reuse {filename} -> {existing[filename]}")
            result[slug] = existing[filename]
            continue
        if decision == "missing":
            print(f"  [{slug}] missing {filename}", file=sys.stderr)
            failed.append(slug)
            continue
        fid = None if why else _upload(admin.token, holder_id, slug, filename)
        if fid is None:
            failed.append(slug)  # keep the previous id (if any) in `result`
            continue
        print(f"  [{slug}] uploaded {filename} -> {fid}")
        result[slug] = fid
        hashes[slug] = _sha256(CHAPTER_DIR / filename)

    atomic_write_text(STATE_FILE, json.dumps(result, indent=2))
    atomic_write_text(HASH_FILE, json.dumps(hashes, indent=2))
    print(f"[files] wrote {STATE_FILE} ({len(result)} entries)")
    if failed:
        print(f"[files] FAILED: {failed}", file=sys.stderr)
        absent = [s for s in failed if decisions[s] == "missing"]
        if not why and absent == failed:
            why = f"no text file for {', '.join(absent)} in {CHAPTER_DIR}"
        _say_what_is_missing(failed, {s for s, name in CHAPTERS.items() if name in existing},
                             why or "the upload failed; `docker logs rag_api` says why")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
