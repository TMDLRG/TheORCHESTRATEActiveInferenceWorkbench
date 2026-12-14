"""The browser autoplay shim must match the job ids the server really issues (#327)."""
from __future__ import annotations

import json
import secrets
import shutil
import subprocess
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
REPO = HERE.parents[1]
SHIM = HERE / "voice-autoplay.js"
COPY = REPO / "active_inference/apps/workbench_web/priv/static/assets/voice-autoplay.js"

# A minimal browser: the page's text is what the shim scans, fetch is recorded.
HARNESS = """
const fs = require("fs");
const [shim, pageText, scriptSrc] = process.argv.slice(1);
const fetched = [], played = [];
global.window = { location: { protocol: "http:", hostname: "localhost" } };
const el = () => ({ style: {}, dataset: {}, set innerHTML(v) {}, querySelector: () => el(), appendChild() {} });
global.document = {
  currentScript: scriptSrc ? { src: scriptSrc } : null,
  body: { innerText: pageText, appendChild() {} },
  createElement: el,
  querySelectorAll: () => [],
};
global.MutationObserver = class { observe() {} };
global.Audio = class { addEventListener() {} removeEventListener() {} load() { played.push(this.src); } };
global.requestAnimationFrame = () => 0;
global.fetch = async (url) => { fetched.push(url); return { ok: false, status: 404 }; };
eval(fs.readFileSync(shim, "utf8"));
setTimeout(() => { console.log(JSON.stringify({ fetched, played })); process.exit(0); }, 50);
"""


def run(page, script_src=""):
    node = shutil.which("node")
    if node is None:
        pytest.skip("node not available")
    r = subprocess.run([node, "-e", HARNESS, str(SHIM), page, script_src],
                       capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)


def test_job_id_from_the_server_is_polled():
    for job_id in (secrets.token_urlsafe(16), "Ab-_" * 5 + "xy"):
        out = run(json.dumps({"job_id": job_id, "audio_url": None}))
        assert out["fetched"] == [f"http://localhost:7712/voice/status/{job_id}"]


def test_play_url_from_the_server_is_played():
    job_id = "Zz-_" + secrets.token_urlsafe(16)[4:]
    url = f"http://localhost:7712/voice/play/{job_id}.wav"
    assert run(f"listen: {url}")["played"] == [url]


def test_status_is_polled_on_the_port_the_shim_was_loaded_from():
    job_id = secrets.token_urlsafe(16)
    out = run(json.dumps({"job_id": job_id}), "http://localhost:7999/assets/voice-autoplay.js")
    assert out["fetched"] == [f"http://localhost:7999/voice/status/{job_id}"]


def test_the_phoenix_copy_is_identical():
    assert COPY.read_bytes().replace(b"\r\n", b"\n") == SHIM.read_bytes().replace(b"\r\n", b"\n")
