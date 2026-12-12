#!/usr/bin/env python3
"""Container entrypoint — runs the FastAPI /speech HTTP server (7712) and the
MCP SSE server (7711) in the same asyncio event loop.  Host speakers are
unreachable from inside the container, so the HTTP server streams WAV bytes
to the browser (Phoenix Narrator) and the MCP server returns playback
metadata + (Phase B) audio_urls that the agent can surface to the client."""
from __future__ import annotations

import asyncio
import os

import uvicorn

import security


def _cfg(app, port_env: str, default_port: int, host_env: str) -> uvicorn.Config:
    host = security.bind_host(host_env)
    warning = security.exposure_warning(host)
    if warning:
        print(f"[voice] WARNING: {warning}", flush=True)
    return uvicorn.Config(
        app,
        host=host,
        port=int(os.environ.get(port_env, str(default_port))),
        log_level=os.environ.get("VOICE_LOG_LEVEL", "info"),
        access_log=False,
    )


def require_token() -> None:
    """Fail closed (#22): a voice service without a token must not start silently.

    Runs before the heavy imports (audio stack, models) so the refusal is instant
    and independent of what is installed."""
    if security.configured_token() is None and not security.insecure_allowed():
        raise SystemExit(
            f"refusing to start: {security.TOKEN_ENV} is not set. Set it to a random secret "
            f"(scripts/start_suite does this for you) or set {security.INSECURE_ENV}=1 for local development."
        )


async def main() -> None:
    from server import app as http_app
    from mcp_sse_server import app as mcp_sse_app

    servers = [
        uvicorn.Server(_cfg(http_app, "CLAUDE_SPEAK_PORT", 7712, "CLAUDE_SPEAK_HOST")),
        uvicorn.Server(_cfg(mcp_sse_app, "SPEECH_MCP_PORT", 7711, "SPEECH_MCP_HOST")),
    ]
    await asyncio.gather(*(s.serve() for s in servers))


if __name__ == "__main__":
    require_token()
    asyncio.run(main())
