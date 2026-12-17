"""Shared access-control helpers for the voice HTTP + MCP-SSE services (#22, #46).

Policy
------
* Listeners bind loopback unless the operator opts in (``VOICE_BIND_HOST`` /
  ``SPEECH_MCP_HOST``).  The Docker image opts in (a container port can only be
  published from ``0.0.0.0``) and compose publishes the ports on
  ``127.0.0.1`` only.
* SECURE BY DEFAULT (#22): ``VOICE_API_TOKEN`` is required to make speech
  (``/speak``, ``/voice/submit``) and for every request to the MCP-SSE service:
  ``Authorization: Bearer <token>`` (or ``X-Voice-Token``); comparison is
  constant-time. Open without a token: ``/healthz``, ``/voices``, the autoplay
  script, and ``/voice/queue`` (job ids and text only for a caller with the
  token). ``/voice/play/<id>.wav`` and ``/voice/status/<id>`` answer anyone who
  holds the job's random id, because the browser player cannot send a header. With no token configured the service FAILS CLOSED:
  ``run.py`` refuses to start and, if the app is imported anyway, every protected
  request gets 503. ``start_suite`` generates a random token and hands it to the
  voice container, LibreChat and Phoenix.
* ``VOICE_ALLOW_INSECURE=1`` is the explicit, loud opt-out for local development
  (loopback only); it never returns narration text or other callers' job ids to
  anonymous callers.
* CORS is an allow-list (``VOICE_ALLOWED_ORIGINS``), never ``*``.
"""
from __future__ import annotations

import hmac
import json
import os
from typing import Iterable, Mapping, Optional

TOKEN_ENV = "VOICE_API_TOKEN"
INSECURE_ENV = "VOICE_ALLOW_INSECURE"
ORIGINS_ENV = "VOICE_ALLOWED_ORIGINS"
MAX_TEXT_CHARS = 16_000
MAX_TEXT_BYTES = 64_000

DEFAULT_ORIGINS = (
    "http://localhost:3080",
    "http://127.0.0.1:3080",
    "http://localhost:4000",
    "http://127.0.0.1:4000",
)

LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})


def configured_token() -> Optional[str]:
    """The shared secret, or ``None`` when the service runs in open mode."""
    tok = os.environ.get(TOKEN_ENV, "").strip()
    return tok or None


def extract_token(headers: Mapping[str, str]) -> Optional[str]:
    """Pull a presented token out of request headers (case-insensitive keys)."""
    lowered = {k.lower(): v for k, v in headers.items()}
    auth = lowered.get("authorization", "")
    if auth.lower().startswith("bearer "):
        return auth[7:].strip() or None
    return (lowered.get("x-voice-token") or "").strip() or None


def insecure_allowed() -> bool:
    """Explicit development opt-out: ``VOICE_ALLOW_INSECURE=1``."""
    return os.environ.get(INSECURE_ENV, "").strip().lower() in ("1", "true", "yes")


def token_valid(presented: Optional[str]) -> bool:
    """True when ``presented`` matches the configured token.

    With no token configured only the explicit ``VOICE_ALLOW_INSECURE`` opt-out
    lets a request through; otherwise the service fails closed."""
    expected = configured_token()
    if expected is None:
        return insecure_allowed()
    if not presented:
        return False
    return hmac.compare_digest(presented.encode(), expected.encode())


def auth_failure(presented: Optional[str]) -> Optional[tuple[int, str]]:
    """``None`` when the request may proceed, else ``(status, message)``:
    503 when the server has no token (misconfiguration), 401 for a bad/missing one."""
    if token_valid(presented):
        return None
    if configured_token() is None:
        return 503, f"{TOKEN_ENV} is not configured; refusing requests (set it, or {INSECURE_ENV}=1 for local development)"
    return 401, "unauthorized"


def is_authenticated(headers: Mapping[str, str]) -> bool:
    """True only when a token is configured *and* correctly presented.

    Used to decide whether to disclose private details (text, job ids)."""
    expected = configured_token()
    if expected is None:
        return False
    return token_valid(extract_token(headers))


def allowed_origins() -> list[str]:
    raw = os.environ.get(ORIGINS_ENV)
    if raw is None:
        return list(DEFAULT_ORIGINS)
    return [o.strip() for o in raw.split(",") if o.strip() and o.strip() != "*"]


def bind_host(env_name: str) -> str:
    """Listener address: loopback unless the operator overrides ``env_name``."""
    return os.environ.get(env_name, "").strip() or "127.0.0.1"


def exposure_warning(host: str) -> Optional[str]:
    """A human-readable warning when ``host`` is non-loopback without a token."""
    if configured_token() is not None:
        return None
    if insecure_allowed():
        return (
            f"{INSECURE_ENV}=1: voice service on {host} has NO authentication; "
            "anyone who can reach the port can synthesize speech."
        )
    return f"no {TOKEN_ENV} configured: every protected request will be refused until it is set."


def validate_text(text: object) -> Optional[str]:
    """Return an error string for invalid narration text, else ``None``."""
    if not isinstance(text, str):
        return "text must be a string"
    if not text.strip():
        return "text required"
    if len(text) > MAX_TEXT_CHARS:
        return f"text too long (max {MAX_TEXT_CHARS} characters)"
    if len(text.encode("utf-8")) > MAX_TEXT_BYTES:
        return f"text too large (max {MAX_TEXT_BYTES} bytes)"
    return None


class TokenGate:
    """ASGI middleware enforcing :func:`token_valid` on http/websocket scopes.

    ``open_paths`` stay reachable without a token (health probes)."""

    def __init__(self, app, open_paths: Iterable[str] = ("/healthz",)):
        self.app = app
        self.open_paths = frozenset(open_paths)

    async def __call__(self, scope, receive, send):
        if scope["type"] in ("http", "websocket") and scope.get("path") not in self.open_paths:
            if scope.get("method") != "OPTIONS":
                headers = {k.decode("latin-1"): v.decode("latin-1") for k, v in scope.get("headers", [])}
                failure = auth_failure(extract_token(headers))
                if failure is not None:
                    status, message = failure
                    if scope["type"] == "http":
                        body = json.dumps({"error": message}).encode()
                        await send({"type": "http.response.start", "status": status,
                                    "headers": [(b"content-type", b"application/json"),
                                                (b"www-authenticate", b"Bearer")]})
                        await send({"type": "http.response.body", "body": body})
                    else:
                        await send({"type": "websocket.close", "code": 1008})
                    return
        await self.app(scope, receive, send)
