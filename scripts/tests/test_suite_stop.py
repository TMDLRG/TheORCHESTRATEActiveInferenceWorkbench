"""start_suite.sh -> stop_suite.sh against real processes (#328), and what the stop and
restart scripts say about the Docker stacks (#48).

Runs a throw-away copy of scripts/ with a fake `mix`. Every port is a random free
one and `powershell`/`docker` are stubbed, so nothing outside the test is touched.
"""
from __future__ import annotations

import os
import shutil
import socket
import subprocess
import sys
import time

import pytest

from conftest import BASH, REPO, needs_bash, run_bash

pytestmark = needs_bash


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def script(path, body):
    path.write_text("#!/usr/bin/env bash\n" + body, newline="\n")
    path.chmod(0o755)


def alive(pid):
    return run_bash(["-c", f"kill -0 {pid} 2>/dev/null"]).returncode == 0


@pytest.fixture
def suite(tmp_path):
    root = tmp_path / "suite with space"
    shutil.copytree(REPO / "scripts", root / "scripts",
                    ignore=shutil.ignore_patterns(".suite", "tests", "__pycache__", "live"))
    (root / "active_inference").mkdir()
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    # `mix phx.server`: record our own pid, then become the long-running server.
    script(bin_ / "mix", 'echo $$ > "$SUITE_TEST_DIR/mix.pid"\nexec sleep 120\n')
    # curl: Phoenix answers 200 once the fake mix is up; everything else is down.
    script(bin_ / "curl",
           'for a in "$@"; do url="$a"; done\n'
           'if [[ "$url" == *":$PHOENIX_PORT/"* && -s "$SUITE_TEST_DIR/mix.pid" ]]; then printf 200; else printf 000; fi\n')
    for stub in ("powershell", "docker"):
        script(bin_ / stub, "exit 0\n")
    env = {
        "PATH": f"{bin_}{os.pathsep}{os.environ['PATH']}",
        "SUITE_TEST_DIR": tmp_path.as_posix(),
        "SUITE_POLL_SECONDS": "1",
        "SUITE_STOP_GRACE": "3",
        "PHOENIX_PORT": str(free_port()),
        "SPEAK_PORT": str(free_port()),
        "SPEECH_MCP_PORT": str(free_port()),
        "QWEN_PORT": str(free_port()),
        "LIBRECHAT_PORT": str(free_port()),
    }
    yield root, tmp_path, env
    pid_file = tmp_path / "mix.pid"
    if pid_file.exists():
        run_bash(["-c", f"kill -9 {pid_file.read_text().strip()} 2>/dev/null || true"])


def test_stop_suite_ends_the_real_phoenix_process(suite):
    root, tmp, env = suite
    # Output goes to a file: the fake server must not hold the test's pipes open.
    with open(tmp / "start.log", "w") as log:
        r = subprocess.run([BASH, str(root / "scripts" / "start_suite.sh")],
                           env={**os.environ, **env}, stdout=log, stderr=log, timeout=90)
    assert r.returncode == 0, (tmp / "start.log").read_text(errors="replace")
    mix_pid = (tmp / "mix.pid").read_text().strip()
    recorded = (root / "scripts" / ".suite" / "phoenix.pid").read_text().strip()
    assert recorded == mix_pid, "pid file must hold mix itself, not a wrapper subshell"
    assert alive(mix_pid)

    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
    assert s.returncode == 0, s.stdout + s.stderr
    assert not alive(mix_pid), s.stdout
    assert not (root / "scripts" / ".suite" / "phoenix.pid").exists()


@pytest.mark.skipif(sys.platform == "win32" or not any(map(shutil.which, ("lsof", "ss", "fuser"))),
                    reason="POSIX port cleanup (Windows uses powershell)")
def test_stop_suite_frees_a_port_on_posix_without_a_pid_file(suite):
    root, tmp, env = suite
    # A real untracked listener on the Phoenix port, and no powershell stub result.
    server = subprocess.Popen([sys.executable, "-m", "http.server", env["PHOENIX_PORT"], "--bind", "127.0.0.1"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(100):
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1", int(env["PHOENIX_PORT"]))) == 0:
                    break
            time.sleep(0.1)
        os.remove(tmp / "bin" / "powershell")
        s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
        assert server.wait(timeout=10) is not None, s.stdout + s.stderr
    finally:
        if server.poll() is None:
            server.kill()


# ------------------------------------------------------------------ #48

# Like the real one, it refuses compose files whose `${VAR:?...}` is unset, for every command.
FAKE_DOCKER = r"""
echo "$*" >> "$SUITE_TEST_DIR/docker.log"
if [[ "$1" == version ]]; then [[ "${FAKE_DOCKER:-}" != engine-down ]]; exit; fi
need=VOICE_API_TOKEN; [[ "$PWD" == */librechat ]] || need=SECRET_KEY_BASE
if [[ -z "${!need:-}" || "${FAKE_DOCKER:-}" == refuses ]]; then
  echo "error while interpolating: required variable $need is missing a value" >&2; exit 1
fi
echo "${!need}" >> "$SUITE_TEST_DIR/secrets.log"
state="$SUITE_TEST_DIR/running.$need"
case " $* " in
  *" ps "*) cat "$state" 2>/dev/null ;;
  *" up "*) echo abcdef012345 > "$state" ;;
  *) [[ "${FAKE_DOCKER:-}" == keeps-running ]] || rm -f "$state" ;;
esac
exit 0
"""


@pytest.fixture
def stacks(suite):
    root, tmp, env = suite
    lc = root / "Qwen3.6" / "librechat"
    lc.mkdir(parents=True)
    for f in (root / "docker-compose.yml", lc / "docker-compose.yml", lc.parent / "compose.librechat-workshop.yml"):
        f.write_text("services: {}")
    shutil.copy(REPO / "Qwen3.6" / "librechat.yaml.template", lc.parent)
    script(tmp / "bin" / "docker", FAKE_DOCKER)
    (tmp / "running.VOICE_API_TOKEN").write_text("abcdef012345\nabcdef012346\n")
    env.update(VOICE_API_TOKEN="", SECRET_KEY_BASE="")
    return root, tmp, env


def test_stop_suite_stops_both_stacks_without_exported_secrets(stacks):
    root, tmp, env = stacks
    (tmp / "running.SECRET_KEY_BASE").write_text("abcdef012347\n")
    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
    assert s.returncode == 0, s.stdout + s.stderr
    assert "stopped LibreChat Docker stack (2 containers)" in s.stdout
    assert "stopped Workbench container (1 containers)" in s.stdout
    assert not list(tmp.glob("running.*"))


@pytest.mark.parametrize("fault", ["refuses", "keeps-running"])
def test_stop_suite_never_claims_a_stack_stopped_that_did_not(stacks, fault):
    root, tmp, env = stacks
    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env={**env, "FAKE_DOCKER": fault})
    assert s.returncode == 1
    assert "FAILED to stop LibreChat Docker stack" in s.stdout
    assert "stopped LibreChat" not in s.stdout and "Suite stopped." not in s.stdout
    assert ("required variable" in s.stdout) is (fault == "refuses"), s.stdout


def test_stop_suite_says_when_the_engine_is_down(stacks):
    root, _, env = stacks
    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env={**env, "FAKE_DOCKER": "engine-down"})
    assert s.returncode == 0 and "Docker is not answering, so LibreChat Docker stack was not checked" in s.stdout


def test_stop_suite_keeps_a_busy_port_busy_in_its_report(stacks):
    """What holds a port at the end is named; it is not called free."""
    root, tmp, env = stacks
    script(tmp / "bin" / "powershell", 'echo "com.docker.backend pid=4242"\n')
    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
    assert f":{env['SPEAK_PORT']} (Speech HTTP) is NOT free: held by com.docker.backend pid=4242" in s.stdout
    assert s.returncode == 0  # the stack itself did stop; the port is not ours to free


@pytest.mark.skipif(sys.platform == "win32", reason="POSIX port cleanup (Windows uses powershell)")
def test_stop_suite_survives_an_lsof_that_lists_every_process(suite):
    """BusyBox's lsof does; the script went on to kill every process on the host."""
    root, tmp, env = suite
    bystander = subprocess.Popen(["sleep", "60"])
    try:
        os.remove(tmp / "bin" / "powershell")
        script(tmp / "bin" / "ss", "exit 127\n")
        script(tmp / "bin" / "lsof", f'printf "{bystander.pid}\\t/bin/sleep\\t0\\t/dev/null\\n"\n')
        run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
        assert bystander.poll() is None
    finally:
        bystander.kill()


def restart_scripts(root, tmp):
    """The real restart_all scripts, with the model server's scripts replaced."""
    dst = root / "Qwen3.6" / "scripts"
    dst.mkdir(parents=True)
    for name in ("restart_all.sh", "restart_all.ps1"):
        shutil.copy(REPO / "Qwen3.6" / "scripts" / name, dst / name)
    for name in ("stop_qwen", "start_qwen"):
        script(dst / f"{name}.sh", f'echo "{name}" >> "{tmp.as_posix()}/qwen.log"\necho -n 8090 > "{root.as_posix()}/Qwen3.6/.qwen_port"\n')
        (dst / f"{name}.ps1").write_text(
            '$ErrorActionPreference = "SilentlyContinue"\n'
            f'Add-Content "{tmp.as_posix()}/qwen.log" "{name}"\nSet-Content (Join-Path $PSScriptRoot "..\\.qwen_port") 8090\nexit 0\n')
    return dst


POWERSHELL = shutil.which("powershell") or shutil.which("pwsh")
RESTARTS = ["restart_all.sh", pytest.param("restart_all.ps1", marks=pytest.mark.skipif(
    sys.platform != "win32", reason="runs the bash fake docker through cmd"))]


def run_restart(dst, tmp, name, env):
    if name.endswith(".sh"):
        return run_bash([str(dst / name)], env=env)
    (tmp / "bin" / "docker.cmd").write_text(f'@"{BASH}" "%~dp0docker" %*\r\n')
    return subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(dst / name)],
                          env={**os.environ, **env}, capture_output=True, text=True, timeout=120)


@pytest.mark.parametrize("name", RESTARTS)
def test_restart_all_restarts_librechat_with_the_suites_own_token(stacks, name):
    root, tmp, env = stacks
    dst = restart_scripts(root, tmp)
    (root / "scripts" / ".suite").mkdir()
    (root / "scripts" / ".suite" / "voice.token").write_text("the-suites-token")
    r = run_restart(dst, tmp, name, env)
    assert r.returncode == 0, r.stdout + r.stderr
    log = (tmp / "docker.log").read_text()
    assert "compose.librechat-workshop.yml down" in log and "compose.librechat-workshop.yml up -d" in log
    assert set((tmp / "secrets.log").read_text().split()) == {"the-suites-token"}
    assert (tmp / "qwen.log").read_text().split() == ["stop_qwen", "start_qwen"]
    assert "should be reachable" in r.stdout


@pytest.mark.parametrize("name", RESTARTS)
def test_restart_all_does_not_announce_a_librechat_that_did_not_start(stacks, name):
    root, tmp, env = stacks
    r = run_restart(restart_scripts(root, tmp), tmp, name, {**env, "FAKE_DOCKER": "refuses"})
    assert r.returncode != 0
    assert "should be reachable" not in r.stdout
    assert "was not stopped" in r.stdout + r.stderr


def test_start_suite_says_why_the_stack_did_not_start_and_goes_on(stacks):
    """It says why, and still starts the workbench, which does not need the stack (#180)."""
    root, tmp, env = stacks
    # Output goes to a file: the fake Phoenix must not hold the test's pipes open.
    with open(tmp / "start.log", "w") as log:
        r = subprocess.run([BASH, str(root / "scripts" / "start_suite.sh")],
                           env={**os.environ, **env, "FAKE_DOCKER": "refuses"}, stdout=log, stderr=log, timeout=90)
    out = (tmp / "start.log").read_text(errors="replace")
    assert r.returncode == 0, out
    assert "docker compose up failed" in out and "required variable" in out
    assert (tmp / "mix.pid").exists(), "Phoenix was not started:\n" + out


@pytest.mark.skipif(sys.platform != "win32", reason="Windows launcher")
def test_windows_launcher_does_not_wait_for_a_model_server_that_is_gone(suite):
    root, tmp, env = suite
    (root / "Qwen3.6").mkdir()
    shutil.copytree(REPO / "Qwen3.6" / "scripts", root / "Qwen3.6" / "scripts")  # no model file
    start = time.time()
    r = subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                        str(root / "scripts" / "start_suite.ps1"), "-NoBrowser", "-QwenPort", env["QWEN_PORT"]],
                       env={**os.environ, "SUITE_STOP_AFTER": "qwen"}, capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "exited before becoming ready" in r.stdout and "Model missing" in r.stdout
    assert time.time() - start < 60, "must not wait out the 240 s"
