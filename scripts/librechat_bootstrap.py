#!/usr/bin/env python3
"""Bootstrap the LibreChat admin user used by the seeder scripts.

Idempotent:
  1. If `scripts/.suite/state/librechat.admin.json` exists and the stored JWT
     still authenticates (and no different LC_ADMIN_* credentials are given),
     exit immediately without logging in again.
  2. Else POST `/api/auth/register` with the stored (or default) email +
     password.  Ignores "email exists" / "verify" flows.
  3. `docker exec $LC_MONGO_CONTAINER mongosh` (default chat-mongodb) → promote the user to ADMIN.
  4. Login to capture a fresh JWT.
  5. Write the state file.

Env (each variable on its own wins over the state file, on every run):
  LC_BASE_URL   (default http://localhost:3080)
  LC_ADMIN_EMAIL    (default: the state file's email, else admin@local.test)
  LC_ADMIN_PASSWORD (default: the state file's password when the email is the
                     stored one, else a random password generated now; it is
                     stored in the state file, which only the current user can
                     read: mode 0600, or on Windows an ACL for that user alone.
                     There is no well-known default credential.)

Exits non-zero if the user cannot be promoted to ADMIN: persisting a non-admin
token as "success" made every later seeder fail confusingly."""
from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import requests

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parent
sys.path.insert(0, str(REPO_ROOT / "tools" / "librechat_seed"))

from common import (  # noqa: E402
    BROWSER_UA,
    LC_BASE_URL,
    LC_CONTAINER_CLI,
    LC_MONGO_CONTAINER,
    STATE_FILE,
    STATE_DIR,
    AdminState,
    _login,
    _read_state,
    _token_valid,
    _write_state,
    generate_password,
)


def _promote_to_admin(email: str) -> None:
    """Use `docker exec chat-mongodb mongosh` to set role=ADMIN."""
    cmd = [
        LC_CONTAINER_CLI,
        "exec",
        LC_MONGO_CONTAINER,
        "mongosh",
        "--quiet",
        "LibreChat",
        "--eval",
        f'db.users.updateOne({{email: "{email}"}}, {{$set: {{role: "ADMIN"}}}})',
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if res.returncode != 0:
        raise RuntimeError(
            "Failed to promote admin via mongosh. "
            "Run manually: "
            f'{LC_CONTAINER_CLI} exec {LC_MONGO_CONTAINER} mongosh --quiet LibreChat --eval \'db.users.updateOne({{email:"{email}"}}, {{$set:{{role:"ADMIN"}}}})\''
            f"\nstderr: {res.stderr}"
        )


def _register(email: str, password: str, name: str = "Workshop Admin", username: str = "workshopadmin") -> bool:
    r = requests.post(
        f"{LC_BASE_URL}/api/auth/register",
        headers={"User-Agent": BROWSER_UA, "Content-Type": "application/json"},
        json={
            "email": email,
            "name": name,
            "username": username,
            "password": password,
            "confirm_password": password,
        },
        timeout=20,
    )
    if r.status_code in (200, 201):
        return True
    body = (r.text or "").lower()
    # Already-registered → treat as success
    return any(s in body for s in ("already exists", "email already", "already taken"))


def _is_admin(token: str) -> bool:
    r = requests.get(
        f"{LC_BASE_URL}/api/user",
        headers={"User-Agent": BROWSER_UA, "Authorization": f"Bearer {token}"},
        timeout=10,
    )
    return r.status_code == 200 and (r.json() or {}).get("role") == "ADMIN"


def resolve_credentials() -> tuple[str, str, bool]:
    """(email, password, explicit), each field resolved on its own (#127).

    email: LC_ADMIN_EMAIL, else the state file's, else admin@local.test.
    password: LC_ADMIN_PASSWORD, else the state file's when it is for that email,
    else a new random one. ``explicit``: an LC_ADMIN_* value differs from the state."""
    env_email = os.environ.get("LC_ADMIN_EMAIL") or None
    env_pw = os.environ.get("LC_ADMIN_PASSWORD") or None
    existing = _read_state()
    email = env_email or (existing.email if existing is not None else "admin@local.test")
    if env_pw:
        password = env_pw
    elif existing is not None and existing.email == email:
        password = existing.password
    else:
        password = generate_password()
    explicit = bool(env_email or env_pw) if existing is None else (
        (env_email is not None and env_email != existing.email)
        or (env_pw is not None and env_pw != existing.password)
    )
    return email, password, explicit


def private_file_note() -> str:
    """How the state file is kept private on this platform (see common._write_state)."""
    return "readable only by the current Windows user" if os.name == "nt" else "mode 0600"


def main() -> int:
    email, password, explicit = resolve_credentials()
    existing = _read_state()

    # Reuse a still-valid stored JWT: logging in again burns LibreChat's
    # 7-per-5-minutes login limit.
    if existing is not None and existing.email == email and existing.password == password:
        if _token_valid(existing.token) and _is_admin(existing.token):
            print(f"[bootstrap] stored token still valid for {email}")
            return 0
        result = _login(email, password)
        if result is not None and _is_admin(result[0]):
            token, uid = result
            _write_state(AdminState(email=email, password=password, token=token, user_id=uid))
            print(f"[bootstrap] state refreshed for {email} ({uid})")
            return 0

    print(f"[bootstrap] registering {email}...")
    if not _register(email, password):
        print("[bootstrap] register request was rejected; continuing (user may already exist)", file=sys.stderr)

    try:
        _promote_to_admin(email)
    except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
        print(f"[bootstrap] ERROR: could not promote {email} to ADMIN: {exc}", file=sys.stderr)
        return 1

    login_result = _login(email, password)
    if login_result is None:
        print(
            f"[bootstrap] ERROR: login for {email} failed even after register+promote. "
            "Inspect LibreChat logs with `docker logs LibreChat --tail 60`.",
            file=sys.stderr,
        )
        return 1
    token, uid = login_result
    if not _is_admin(token):
        # A token minted before the role change (or a failed promotion) must
        # not be persisted as success.
        print(f"[bootstrap] ERROR: {email} is not ADMIN after promotion; not saving state", file=sys.stderr)
        return 1

    STATE_DIR.mkdir(parents=True, exist_ok=True)
    _write_state(AdminState(email=email, password=password, token=token, user_id=uid))
    print(f"[bootstrap] wrote {STATE_FILE} ({private_file_note()}) - admin {email} id={uid}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
