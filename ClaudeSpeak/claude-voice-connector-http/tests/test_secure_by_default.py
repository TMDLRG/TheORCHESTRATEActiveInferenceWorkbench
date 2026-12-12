"""The voice service is secure by default (#22): no token => it refuses, it does not run open."""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest
from starlette.testclient import TestClient

import mcp_sse_server
import security
import server as http_server

HERE = Path(__file__).resolve().parent.parent


@pytest.fixture(autouse=True)
def _secure(monkeypatch):
    monkeypatch.delenv("VOICE_ALLOW_INSECURE", raising=False)
    monkeypatch.delenv("VOICE_API_TOKEN", raising=False)


def test_without_a_token_every_protected_http_endpoint_is_refused():
    with TestClient(http_server.app) as client:
        for method, path, kw in [
            ("post", "/speak", {"json": {"text": "hi"}}),
            ("post", "/voice/submit", {"json": {"text": "hi"}}),
        ]:
            r = getattr(client, method)(path, **kw)
            assert r.status_code == 503 and "VOICE_API_TOKEN" in r.json()["detail"], (path, r.text)
        assert client.get("/healthz").status_code == 200  # liveness stays open


def test_without_a_token_the_queue_and_the_mcp_sse_are_refused_or_redacted():
    with TestClient(http_server.app) as client:
        body = client.get("/voice/queue").json()["jobs"]
        assert all("job_id" not in j and "text_head" not in j for j in body)
    mcp = TestClient(mcp_sse_server.app)
    r = mcp.get("/sse")
    assert r.status_code == 503 and "VOICE_API_TOKEN" in r.json()["error"]
    assert mcp.post("/messages/?session_id=x", json={}).status_code == 503


def test_with_a_token_wrong_is_401_and_right_passes(monkeypatch):
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    with TestClient(http_server.app) as client:
        assert client.post("/speak", json={"text": "hi"}).status_code == 401
        assert client.post("/speak", json={"text": "hi"}, headers={"Authorization": "Bearer nope"}).status_code == 401
        # right token passes auth (then fails on the missing model, not on auth)
        r = client.post("/speak", json={"text": "hi", "voice": "piper_nope"}, headers={"Authorization": "Bearer s3cret"})
        assert r.status_code == 400
    assert TestClient(mcp_sse_server.app).get("/sse").status_code == 401


def test_the_container_entrypoint_refuses_to_start_without_a_token():
    env = {"PATH": __import__("os").environ["PATH"], "PYTHONPATH": str(HERE.parent / "claude-voice-connector-stdio" / "src")}
    r = subprocess.run([sys.executable, "run.py"], cwd=HERE, env={**__import__("os").environ, **env, "VOICE_API_TOKEN": ""},
                       capture_output=True, text=True, timeout=60)
    assert r.returncode != 0
    assert "refusing to start" in (r.stderr + r.stdout)


def test_insecure_opt_out_is_explicit(monkeypatch):
    monkeypatch.setenv("VOICE_ALLOW_INSECURE", "1")
    assert security.token_valid(None) is True
    assert "NO authentication" in security.exposure_warning("127.0.0.1")


def test_require_token_passes_with_a_token_and_with_the_explicit_opt_out(monkeypatch):
    import run  # imports only uvicorn + security: heavy imports are deferred into main()

    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    assert run.require_token() is None
    monkeypatch.delenv("VOICE_API_TOKEN")
    with pytest.raises(SystemExit, match="refusing to start"):
        run.require_token()
    monkeypatch.setenv("VOICE_ALLOW_INSECURE", "1")
    assert run.require_token() is None
