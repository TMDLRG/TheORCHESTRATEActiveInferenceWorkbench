"""stop_suite.ps1 with every process cmdlet replaced by a recording fake.

PowerShell resolves a function before a cmdlet of the same name, so the fakes
below stand in for process lookup, process kill, the port query and docker. The fake
docker refuses compose files with an unset `${VAR:?...}`, as the real one does (#48).
Nothing on the machine is enumerated or stopped, by name or by pid.
"""
from __future__ import annotations

import os
import shutil
import subprocess

import pytest

from conftest import REPO

# Windows PowerShell 5.1 is the script's target; CI on Linux has `pwsh`.
POWERSHELL = shutil.which("powershell") or shutil.which("pwsh")

pytestmark = pytest.mark.skipif(POWERSHELL is None, reason="PowerShell not available")

PHOENIX_PID = 990001
PORTS = {"PhoenixPort": 61001, "SpeakPort": 61002, "SpeechMcpPort": 61003, "QwenPort": 61004}
LISTENERS = {61001: 990101, 61002: 990102, 61003: 990103, 61004: 990104}
BEAM_PID = 990201

HARNESS = r"""
param([string]$Script, [string]$Log, [switch]$SweepBeam)
$global:Dead = @()
$global:Running = [int]"0$env:FAKE_RUNNING"
function Add-Call([string]$line) { Add-Content -LiteralPath $Log -Value $line }
function Get-Process {
  [CmdletBinding()] param([string[]]$Name, [int]$Id)
  if ($Name) {
    Add-Call "lookup-name $($Name -join ',')"
    return [pscustomobject]@{ Id = @BEAM_PID@ }
  }
  if ($global:Dead -contains $Id) { return }
  # phoenix.pid holds the pid of the `cmd` that start_suite.ps1 starts; the script checks that name (#80).
  $name = if ("$Id" -eq $env:FAKE_PROXY_PID) { "com.docker.backend" } elseif ("$Id" -eq "@PHOENIX_PID@") { "cmd" } else { "beam" }
  [pscustomobject]@{ Id = $Id; ProcessName = $name }
}
function Wait-Process { [CmdletBinding()] param([int]$Id, [int]$Timeout) }
function Stop-Process { [CmdletBinding()] param([int]$Id, [switch]$Force) Add-Call "stop-process $Id" }
function Start-Process {
  [CmdletBinding()]
  param([string]$FilePath, [string[]]$ArgumentList, [string]$WindowStyle, [switch]$Wait, [switch]$PassThru)
  Add-Call "start-process $(($FilePath -split '[\\/]')[-1]) $($ArgumentList -join ' ')"
  if ($ArgumentList[-1] -ne $env:FAKE_IMMORTAL_PID) { $global:Dead += [int]$ArgumentList[-1] }
  [pscustomobject]@{ ExitCode = 0 }
}
function Get-NetTCPConnection {
  [CmdletBinding()] param([int]$LocalPort, [string]$State)
  $owners = @{ @LISTENERS@ }
  if ($owners.ContainsKey($LocalPort)) { [pscustomobject]@{ OwningProcess = $owners[$LocalPort] } }
}
function docker {
  $global:LASTEXITCODE = 0
  if ($args[0] -eq "version") {
    if ($env:FAKE_DOCKER -eq "engine-down") { $global:LASTEXITCODE = 1 }
    return
  }
  $command = @($args | Where-Object { $_ -in "stop", "down", "ps" })[0]
  Add-Call "docker $command"
  if (-not $env:VOICE_API_TOKEN -or -not $env:SECRET_KEY_BASE -or $env:FAKE_DOCKER -eq "refuses") {
    $global:LASTEXITCODE = 1
    return "required variable VOICE_API_TOKEN is missing a value"
  }
  if ($command -eq "ps") { for ($i = 0; $i -lt $global:Running; $i++) { "abcdef01234$i" } }
  elseif ($env:FAKE_DOCKER -ne "keeps-running") { $global:Running = 0 }
}
$ErrorActionPreference = "Stop"
$global:LASTEXITCODE = 0
& $Script @PORTS@ -SweepBeam:$SweepBeam
$code = $LASTEXITCODE
"left in the session: [$env:VOICE_API_TOKEN][$env:SECRET_KEY_BASE]"
exit $code
"""


def run_stop(tmp_path, *flags, stacks=False, env=None, ok=True):
    root = tmp_path / "suite with space"
    (root / "scripts" / ".suite").mkdir(parents=True)
    script = root / "scripts" / "stop_suite.ps1"
    shutil.copy(REPO / "scripts" / "stop_suite.ps1", script)
    shutil.copytree(REPO / "scripts" / "lib", root / "scripts" / "lib")
    if stacks:
        (root / "Qwen3.6" / "librechat").mkdir(parents=True)
        for compose in ("docker-compose.yml", "Qwen3.6/librechat/docker-compose.yml", "Qwen3.6/compose.librechat-workshop.yml"):
            (root / compose).write_text("services: {}")
    pid_file = root / "scripts" / ".suite" / "phoenix.pid"
    pid_file.write_text(f"{PHOENIX_PID}\r\n", encoding="utf-16")  # as Out-File writes it
    harness = tmp_path / "harness.ps1"
    harness.write_text(
        HARNESS.replace("@BEAM_PID@", str(BEAM_PID))
        .replace("@PHOENIX_PID@", str(PHOENIX_PID))
        .replace("@LISTENERS@", "; ".join(f"{port} = {pid}" for port, pid in LISTENERS.items()))
        .replace("@PORTS@", " ".join(f"-{name} {port}" for name, port in PORTS.items()))
    )
    log = tmp_path / "calls.log"
    r = subprocess.run(
        [POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(harness), "-Script", str(script), "-Log", str(log), *flags],
        capture_output=True, text=True, timeout=120,
        env={**{k: v for k, v in os.environ.items() if k not in ("VOICE_API_TOKEN", "SECRET_KEY_BASE")}, **(env or {})},
    )
    out = r.stdout + r.stderr
    assert r.returncode == (0 if ok else 1), out
    assert ("Suite stopped." in out) is ok and ("INCOMPLETE" in out) is not ok, out
    assert pid_file.exists() is (str(PHOENIX_PID) == (env or {}).get("FAKE_IMMORTAL_PID"))
    run_stop.out = out
    return log.read_text().splitlines()


def tree_kill(pid):
    return f"start-process taskkill.exe /F /T /PID {pid}"


def test_default_stop_ends_the_phoenix_tree_and_port_listeners_only(tmp_path):
    calls = run_stop(tmp_path)
    assert calls == [tree_kill(pid) for pid in (PHOENIX_PID, *LISTENERS.values())]


def test_sweep_beam_switch_adds_the_machine_wide_sweep(tmp_path):
    calls = run_stop(tmp_path, "-SweepBeam")
    assert calls[-2:] == ["lookup-name beam,beam.smp,erl,erlsrv,werl,epmd", f"stop-process {BEAM_PID}"]
    assert calls[:-2] == [tree_kill(pid) for pid in (PHOENIX_PID, *LISTENERS.values())]


# ------------------------------------------------------------------ #48


def test_stops_both_stacks_without_exported_secrets_and_leaves_none_behind(tmp_path):
    calls = run_stop(tmp_path, stacks=True, env={"FAKE_RUNNING": "3"})
    assert [c for c in calls if c.startswith("docker")] == ["docker ps", "docker stop", "docker ps"] * 2
    assert "stopped LibreChat Docker stack (3 containers)" in run_stop.out
    assert "Workbench container was not running" in run_stop.out
    # A placeholder left in the session would become the next start's voice token.
    assert "left in the session: [][]" in run_stop.out


@pytest.mark.parametrize("fault", ["refuses", "keeps-running"])
def test_never_claims_a_stack_stopped_that_did_not(tmp_path, fault):
    run_stop(tmp_path, stacks=True, env={"FAKE_RUNNING": "2", "FAKE_DOCKER": fault}, ok=False)
    assert "FAILED to stop LibreChat Docker stack" in run_stop.out
    assert "stopped LibreChat" not in run_stop.out


def test_an_engine_that_is_down_is_said_to_be_so(tmp_path):
    calls = run_stop(tmp_path, stacks=True, env={"FAKE_DOCKER": "engine-down"})
    assert not any(c.startswith("docker") for c in calls)
    assert "Docker is not answering, so LibreChat Docker stack was not checked" in run_stop.out


def test_the_engine_proxy_on_a_port_is_never_killed(tmp_path):
    proxy = LISTENERS[61002]
    calls = run_stop(tmp_path, env={"FAKE_PROXY_PID": str(proxy)})
    assert tree_kill(proxy) not in calls and tree_kill(LISTENERS[61001]) in calls
    assert f":61002 (Speech HTTP) is NOT free: held by com.docker.backend pid={proxy}" in run_stop.out


def test_a_process_that_survives_is_reported_and_keeps_its_pid_file(tmp_path):
    run_stop(tmp_path, env={"FAKE_IMMORTAL_PID": str(PHOENIX_PID)}, ok=False)
    assert f"FAILED to stop Phoenix helper (pid={PHOENIX_PID})" in run_stop.out
