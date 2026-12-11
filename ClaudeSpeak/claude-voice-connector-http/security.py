"""Shared access-control helpers for the voice HTTP + MCP-SSE services (#22, #46).

Policy
------
* Listeners bind loopback unless the operator opts in (``VOICE_BIND_HOST`` /
  ``SPEECH_MCP_HOST``).  The Docker image opts in (a container port can only be
  published from ``0.0.0.0``) and compose publishes the ports on
  ``127.0.0.1`` only.
* When ``VOICE_API_TOKEN`` is set, every endpoint except ``/healthz`` requires
  ``Authorization: Bearer <token>`` (or ``X-Voice-Token``).  Comparison is
  constant-time.
* Without a token the services are "open" (developer mode).  Open mode never
  returns narration text or other callers' job ids: those details are only
  disclosed to an authenticated caller.
* CORS is an allow-list (``VOICE_ALLOWED_ORIGINS``), never ``*``.
"""
from __future__ import annotations

import hmac
import os
from typing import Iterable, Mapping, Optional

TOKEN_ENV = "VOICE_API_TOKEN"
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


def token_valid(presented: Optional[str]) -> bool:
    """True when no token is configured, or ``presented`` matches it."""
    expected = configured_token()
    if expected is None:
        return True
    if not presented:
        return False
    return hmac.compare_digest(presented.encode(), expected.encode())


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
    if host in LOOPBACK_HOSTS or configured_token() is not None:
        return None
    return (
        f"voice service bound to {host} with no {TOKEN_ENV}; anyone who can reach "
        "the port can synthesize speech. Set the token or publish the port on loopback only."
    )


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
                if not token_valid(extract_token(headers)):
                    if scope["type"] == "http":
                        body = b'{"error":"unauthorized"}'
                        await send({"type": "http.response.start", "status": 401,
                                    "headers": [(b"content-type", b"application/json"),
                                                (b"www-authenticate", b"Bearer")]})
                        await send({"type": "http.response.body", "body": body})
                    else:
                        await send({"type": "websocket.close", "code": 1008})
                    return
        await self.app(scope, receive, send)
