"""Shared helpers for the LibreChat seeders.

Handles auth state (email + password → JWT, stored in
`scripts/.suite/state/librechat.admin.json`) and provides `lc_curl()` which
wraps `requests.request` with the browser User-Agent that LibreChat's
`uaParser` middleware requires (any short UA trips NON_BROWSER_VIOLATION)."""
from __future__ import annotations

import json
import os
import re
import secrets
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Optional

import requests  # noqa: F401  (re-exported for seeders)

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
STATE_DIR = REPO_ROOT / "scripts" / ".suite" / "state"
STATE_FILE = STATE_DIR / "librechat.admin.json"
PROMPTS_STATE = STATE_DIR / "librechat.prompts.json"

LC_BASE_URL = os.environ.get("LC_BASE_URL", "http://localhost:3080")
# Name of the MongoDB container used for the few operations the HTTP API cannot do
# (ADMIN promotion, ACL grants). Overridable so a scratch stack can run beside a real one.
LC_MONGO_CONTAINER = os.environ.get("LC_MONGO_CONTAINER", "chat-mongodb")
# Name of LibreChat's own container, asked whether it can reach the RAG service (files.py).
LC_API_CONTAINER = os.environ.get("LC_API_CONTAINER", "LibreChat")
# Container CLI used for those operations ("docker" by default; "podman" works too).
LC_CONTAINER_CLI = os.environ.get("LC_CONTAINER_CLI", "docker")
BROWSER_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
)

#: What a step could not set up, in words for the operator. seed.py repeats it at the end,
#: and the suite launchers show those last lines.
SUMMARY: list[str] = []


@dataclass
class AdminState:
    email: str
    password: str
    token: str
    user_id: str

    def as_dict(self) -> dict:
        return {"email": self.email, "password": self.password, "token": self.token, "user_id": self.user_id}


def _read_state() -> Optional[AdminState]:
    """The stored admin state, or None.

    On Windows the state folder and file are restricted to the current user again first: a
    file written by an earlier version keeps its inherited ACL until it is rewritten, and a
    still-valid stored token means it is not rewritten (#46). RuntimeError if that fails."""
    if not STATE_FILE.exists():
        return None
    if _WINDOWS:
        _private_state_dir()
        restrict_to_current_user(STATE_FILE, "(R,W,D)")
    try:
        data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        return AdminState(**data)
    except (json.JSONDecodeError, TypeError):
        return None


_WINDOWS = os.name == "nt"
_USER_SID: Optional[str] = None


def _system32(tool: str, *args: str) -> subprocess.CompletedProcess:
    """Run a Windows system tool by its full path (Git Bash has its own ``whoami`` on PATH)."""
    exe = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / tool
    return subprocess.run([str(exe), *args], capture_output=True, text=True, errors="replace", timeout=30)


def _current_user_sid() -> str:
    """The SID of the account running this process; an account *name* can be ambiguous."""
    global _USER_SID
    if _USER_SID is None:
        out = _system32("whoami.exe", "/user", "/fo", "csv", "/nh")
        found = re.search(r'"(S-1-\d+(?:-\d+)+)"\s*$', out.stdout)
        if out.returncode != 0 or not found:
            raise RuntimeError(f"`whoami /user` did not name the current Windows user (exit code {out.returncode})")
        _USER_SID = found.group(1)
    return _USER_SID


def restrict_to_current_user(path: Path | str, rights: str) -> None:
    """Windows: remove inherited access to ``path`` and grant ``rights`` to the current user only.

    The counterpart of chmod 0600 / 0700, which cannot hide a file from other accounts on
    Windows (#46). Same approach as ``Ensure-VoiceToken`` in scripts/lib/suite_common.ps1.
    Raises RuntimeError when icacls cannot apply it, so that a secret is never left readable."""
    try:
        done = _system32("icacls.exe", str(path), "/inheritance:r", "/grant:r", f"*{_current_user_sid()}:{rights}")
    except (OSError, subprocess.SubprocessError) as exc:
        problem = f"{type(exc).__name__}: {exc}"
    else:
        problem = "" if done.returncode == 0 else (done.stderr or done.stdout).strip() or f"exit code {done.returncode}"
    if problem:
        raise RuntimeError(
            f"Could not restrict {path} to the current Windows user with icacls: {problem}. "
            "Stopping, because the LibreChat admin password must not be readable by other accounts."
        )


def atomic_write_text(path: Path, text: str, mode: int | None = None) -> None:
    """Write ``text`` to ``path`` via tmp file + rename (never leaves a torn file).

    ``mode`` is applied with chmod. On Windows chmod cannot hide a file from other accounts,
    so there an owner-only ``mode`` (no group or other bits) also restricts the file's ACL to
    the current user, before the text is written into it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            if _WINDOWS and mode is not None and not mode & 0o077:
                restrict_to_current_user(tmp, "(R,W,D)")  # D: the rename below, and the next replace
            fh.write(text)
        if mode is not None:
            try:
                os.chmod(tmp, mode)
            except OSError:  # pragma: no cover - non-POSIX filesystems
                pass
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _private_state_dir() -> None:
    """Create the state folder owner-only: 0700, or on Windows an ACL for the current user only.

    Done before a state file is written, so that on Windows the temporary file is born with
    the folder's restricted ACL instead of the one it would inherit from further up (#46)."""
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    if _WINDOWS:
        restrict_to_current_user(STATE_DIR, "(OI)(CI)(F)")  # the counterpart of 0700 below
        return
    try:
        os.chmod(STATE_DIR, 0o700)  # holds a plaintext password + JWT
    except OSError:  # pragma: no cover - non-POSIX filesystems
        pass


def _write_state(state: AdminState) -> None:
    """Persist admin credentials + JWT; owner-only (0600) because it holds a password.

    On Windows the file and its directory get an ACL for the current user only (icacls)."""
    _private_state_dir()
    atomic_write_text(STATE_FILE, json.dumps(state.as_dict(), indent=2), mode=0o600)


def generate_password() -> str:
    """A random admin password; the suite no longer ships a well-known one (#46)."""
    return secrets.token_urlsafe(18)


def extract_groups(body) -> list[dict]:
    """Normalise the several shapes of GET /api/prompts/groups.

    ``{"promptGroups": []}`` is a valid *empty* result: the old
    ``body.get("promptGroups") or body`` fell back to the dict itself and then
    iterated its keys as strings (AttributeError) (#83, #127)."""
    if isinstance(body, list):
        groups = body
    elif isinstance(body, dict):
        if "promptGroups" in body:
            groups = body["promptGroups"]
        elif "data" in body:
            groups = body["data"]
        else:
            groups = []
        if isinstance(groups, dict):
            groups = groups.get("items", [])
    else:
        groups = []
    return [g for g in (groups or []) if isinstance(g, dict)]


def _login(email: str, password: str) -> Optional[tuple[str, str]]:
    r = requests.post(
        f"{LC_BASE_URL}/api/auth/login",
        headers={"User-Agent": BROWSER_UA, "Content-Type": "application/json"},
        json={"email": email, "password": password},
        timeout=10,
    )
    if r.status_code != 200:
        return None
    data = r.json()
    token = data.get("token")
    uid = (data.get("user") or {}).get("_id")
    if not token or not uid:
        return None
    return token, uid


_CACHED: Optional[AdminState] = None


def _token_valid(token: str) -> bool:
    r = requests.get(
        f"{LC_BASE_URL}/api/user",
        headers={"User-Agent": BROWSER_UA, "Authorization": f"Bearer {token}"},
        timeout=5,
    )
    return r.status_code == 200


def load_admin(email: str | None = None, password: str | None = None) -> AdminState:
    """Return admin state, preferring a still-valid cached JWT.

    Credential precedence, for each of email and password on its own: explicit
    args, then ``LC_ADMIN_EMAIL`` / ``LC_ADMIN_PASSWORD`` (re-read on every call,
    so changing either takes effect even when a state file exists), then the state
    file. The stored password is used only for the stored email (#127). There is
    no built-in default password: run ``scripts/librechat_bootstrap.py`` first.

    LibreChat rate-limits login to 7/5min, so a stored token that belongs to the
    configured credentials is validated (GET /api/user) before any login attempt."""
    global _CACHED
    email = email or os.environ.get("LC_ADMIN_EMAIL") or None
    password = password or os.environ.get("LC_ADMIN_PASSWORD") or None

    def configured(state: AdminState) -> bool:
        """``state`` is for the configured credentials: none differs from it."""
        return (email is None or state.email == email) and (password is None or state.password == password)

    if _CACHED is not None and configured(_CACHED) and _token_valid(_CACHED.token):
        return _CACHED

    existing = _read_state()
    if existing is not None and configured(existing) and _token_valid(existing.token):
        _CACHED = existing
        return existing

    if existing is not None:
        if email is None:
            email = existing.email
        if password is None and existing.email == email:
            password = existing.password
    if not (email and password):
        raise RuntimeError(
            f"No LibreChat admin credentials{f' for {email}' if email else ''}: run "
            "scripts/librechat_bootstrap.py or set LC_ADMIN_EMAIL and LC_ADMIN_PASSWORD."
        )

    result = _login(email, password)
    if result is None:
        raise RuntimeError(
            f"LibreChat admin login failed for {email} (rate-limited or banned?) -- "
            "wait 5 minutes or run scripts/librechat_bootstrap.py after the window clears."
        )
    token, uid = result
    state = AdminState(email=email, password=password, token=token, user_id=uid)
    _write_state(state)
    _CACHED = state
    return state


def lc_curl(method: str, path: str, *, token: str, **kwargs: Any) -> requests.Response:
    """Authenticated request with a browser UA."""
    headers = {"User-Agent": BROWSER_UA, "Authorization": f"Bearer {token}"}
    headers.update(kwargs.pop("headers", None) or {})
    url = path if path.startswith("http") else f"{LC_BASE_URL}{path}"
    return requests.request(method, url, headers=headers, timeout=kwargs.pop("timeout", 60), **kwargs)


def list_agents(token: str) -> list[dict]:
    """Return every agent the admin can see."""
    r = lc_curl("GET", "/api/agents?requiredPermission=1", token=token)
    r.raise_for_status()
    body = r.json()
    return body.get("data", []) if isinstance(body, dict) else body
