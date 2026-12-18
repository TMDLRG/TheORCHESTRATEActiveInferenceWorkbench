"""The LibreChat + voice stack can be built from a clean checkout (#179).

The build context of the voice service resolved to a folder that does not exist, and the
release runbook left out the overlay that defines the service.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys

import pytest
import yaml

from conftest import REPO, needs_bash, run_bash

POWERSHELL = shutil.which("powershell")
OVERLAY = REPO / "Qwen3.6" / "compose.librechat-workshop.yml"
# Compose resolves relative paths from the folder of the first -f file.
PROJECT_DIR = REPO / "Qwen3.6" / "librechat"
SERVICES = yaml.safe_load(OVERLAY.read_text(encoding="utf-8"))["services"]


def check_build(build, project_dir=PROJECT_DIR):
    context = (project_dir / build["context"]).resolve()
    dockerfile = context / build["dockerfile"]
    assert dockerfile.is_file(), f"{build['context']} from {project_dir} has no {build['dockerfile']}"
    for line in dockerfile.read_text(encoding="utf-8").splitlines():
        if copy := re.match(r"COPY\s+(?!--from)(.+)\s+\S+$", line):
            for source in copy[1].split():
                assert (context / source).exists(), f"{line}: not in the build context {context}"


def test_every_build_context_of_the_overlay_exists():
    builds = [s["build"] for s in SERVICES.values() if "build" in s]
    assert builds, "the overlay defines the voice image"
    for build in builds:
        check_build(build)


@pytest.mark.skipif(shutil.which("docker") is None, reason="docker compose not available")
def test_docker_compose_resolves_the_launchers_files_to_that_context(tmp_path):
    """`docker compose config` needs no engine. LibreChat's own file is not in this
    repository; a stand-in with the same service names takes its place."""
    (tmp_path / "Qwen3.6" / "librechat").mkdir(parents=True)
    shutil.copy(OVERLAY, tmp_path / "Qwen3.6")
    shutil.copytree(REPO / "ClaudeSpeak", tmp_path / "ClaudeSpeak", ignore=shutil.ignore_patterns("*.onnx", "venv"))
    base = {"services": {name: {"image": "stand-in"} for name in SERVICES if name != "voice"}}
    (tmp_path / "Qwen3.6" / "librechat" / "docker-compose.yml").write_text(yaml.safe_dump(base))
    r = subprocess.run(
        ["docker", "compose", "-f", "docker-compose.yml", "-f", "../compose.librechat-workshop.yml", "config", "--format", "json"],
        cwd=tmp_path / "Qwen3.6" / "librechat", capture_output=True, text=True,
        env={**os.environ, "VOICE_API_TOKEN": "t", "MEILI_MASTER_KEY": "m"},
    )
    assert r.returncode == 0, r.stderr
    build = json.loads(r.stdout)["services"]["voice"]["build"]
    assert (tmp_path / "ClaudeSpeak").samefile(build["context"])
    check_build(build, project_dir=tmp_path)


DOCS = sorted({p for pattern in ("*.md", "Qwen3.6/*.md", "scripts/*.md", "tools/**/*.md", "active_inference/*.md")
               for p in REPO.glob(pattern)})


def test_every_file_the_overlay_mounts_is_shipped_or_made_by_the_launchers():
    """A clean checkout lacked librechat.yaml and overrides/index.html; Docker made folders
    of them, and LibreChat could not start."""
    mounted = {v.split(":")[0] for s in SERVICES.values() for v in s.get("volumes", [])}
    assert mounted == {"./librechat.yaml"}
    template = yaml.safe_load((REPO / "Qwen3.6" / "librechat.yaml.template").read_text(encoding="utf-8"))
    assert template["mcpServers"]["voice"]["headers"]["Authorization"] == "Bearer ${VOICE_API_TOKEN}"


def test_the_voice_mcp_server_is_not_taken_for_an_oauth_server():
    """LibreChat probes an MCP server's URL without the configured headers. The voice
    service answers 401 with `WWW-Authenticate: Bearer`, which LibreChat reads as an OAuth
    challenge: on 18 December 2026 (librechat-dev:latest) the log said `[MCP][voice] OAuth
    Required: true` and `Initialized with 1 configured server and 0 tools`, and no tutor
    could use the voice tools. The server authenticates with the static bearer header, so
    the template says it needs no OAuth, which skips the probe."""
    template = yaml.safe_load((REPO / "Qwen3.6" / "librechat.yaml.template").read_text(encoding="utf-8"))
    assert template["mcpServers"]["voice"].get("requiresOAuth") is False


def test_librechat_sends_the_key_the_model_server_was_started_with():
    """start_qwen gives llama-server QWEN_API_KEY when it is set (#281, #327), and the
    launchers pass it on to Phoenix, but LibreChat sent `Bearer none`: on 18 December
    2026 every tutor answer ended in "Upstream model error" (llama-server: 401). The
    template reads the key from the environment, and the overlay gives the LibreChat
    container that variable ("none" when the server has no key, as before)."""
    template = yaml.safe_load((REPO / "Qwen3.6" / "librechat.yaml.template").read_text(encoding="utf-8"))
    for endpoint in template["endpoints"]["custom"]:
        assert endpoint["apiKey"] == "${QWEN_API_KEY}", endpoint["name"]
    env = SERVICES["api"]["environment"]
    assert "QWEN_API_KEY=${QWEN_API_KEY:-none}" in env


def prepare(tmp_path, shell):
    """The launcher's preparation of a new host, with a docker that only notes its arguments."""
    lc = tmp_path / "Qwen3.6" / "librechat"
    if not lc.exists():
        lc.mkdir(parents=True)
        shutil.copy(REPO / "Qwen3.6" / "librechat.yaml.template", lc.parent)
        (lc / "librechat.yaml").mkdir()  # what an earlier failed start leaves behind
    log = tmp_path / "docker.log"
    lib = REPO / "scripts" / "lib"
    if shell == "bash":
        code = f'docker() {{ echo "$*" >> "{log.as_posix()}"; }}; source "{lib.as_posix()}/suite_common.sh"; ' \
               f'prepare_librechat "{lc.as_posix()}" 8123; librechat_files "{lc.as_posix()}"; echo "${{LIBRECHAT_FILES[@]}}"'
        r = run_bash(["-c", code])
    else:
        code = f"function docker {{ Add-Content '{log}' \"$args\"; $global:LASTEXITCODE = 0 }}; . '{lib}\\suite_common.ps1'; " \
               f"Initialize-Librechat '{lc}' 8123; (Get-LibrechatFiles '{lc}') -join ' '"
        r = subprocess.run([POWERSHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", code],
                           capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stdout + r.stderr
    calls = log.read_text().splitlines() if log.exists() else []
    log.unlink(missing_ok=True)
    return lc, calls, r.stdout


@pytest.mark.parametrize("shell", [
    pytest.param("bash", marks=needs_bash),
    pytest.param("powershell", marks=pytest.mark.skipif(sys.platform != "win32", reason="Windows launcher")),
])
def test_the_launchers_prepare_a_new_host_once_and_keep_what_is_there(tmp_path, shell):
    lc, calls, files = prepare(tmp_path, shell)
    made = yaml.safe_load((lc / "librechat.yaml").read_text(encoding="utf-8"))
    assert made["endpoints"]["custom"][0]["baseURL"] == "http://host.docker.internal:8123/v1"
    assert len(calls) == 1 and calls[0].endswith("--entrypoint chown mongodb 999:999 /data/db")
    assert "autoplay" not in files

    (lc / "librechat.yaml").write_text("mine: true")
    (lc / "data-node" / "WiredTiger").write_text("data")
    (lc / "overrides").mkdir()
    (lc / "overrides" / "index.html").write_text("<html>")
    lc, calls, files = prepare(tmp_path, shell)
    assert (lc / "librechat.yaml").read_text() == "mine: true" and calls == []
    assert files.strip().endswith("compose.librechat-autoplay.yml")


def test_documented_commands_that_start_voice_name_the_overlay():
    """A shell block that builds or mentions voice and calls compose must use the overlay."""
    checked = 0
    for doc in DOCS:
        for block in re.findall(r"```(?:bash|sh|powershell)\n(.*?)```", doc.read_text(encoding="utf-8"), re.S):
            commands = [c for c in block.splitlines() if re.match(r"\s*docker compose\b", c)]
            if not commands or not re.search(r"\bvoice\b|VOICE_", block):
                continue
            checked += 1
            for command in commands:
                assert "compose.librechat-workshop.yml" in command, f"{doc.name}: {command.strip()}"
    assert checked, "the release runbook builds the voice image"


def test_the_runbook_sets_an_embedding_model_that_the_rag_image_can_run():
    """LibreChat's example sets none, so every chapter went to OpenAI, without a valid key."""
    text = (REPO / "scripts" / "RELEASE_RUNBOOK.md").read_text(encoding="utf-8")
    section = text[text.index("## 2. "):text.index("## 3. ")]
    commands = re.search(r"```bash\n(.*?)```", section, re.S)[1]
    assert "EMBEDDINGS_PROVIDER=huggingface EMBEDDINGS_MODEL=sentence-transformers/" in commands
    assert "lite" not in SERVICES["rag_api"]["image"], "the lite image has no local models"


def test_the_runbook_names_the_token_file_the_launchers_write():
    text = (REPO / "scripts" / "RELEASE_RUNBOOK.md").read_text(encoding="utf-8")
    assert "scripts/.suite/voice.token" in text and "state/voice.token" not in text
    assert 'ensure_voice_token "$STATE_DIR"' in (REPO / "scripts/start_suite.sh").read_text(encoding="utf-8")
