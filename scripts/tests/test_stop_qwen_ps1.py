"""Qwen3.6/scripts/stop_qwen.ps1 with the process cmdlets replaced by recording fakes.

PowerShell resolves a function before a cmdlet of the same name, so the fakes below stand in
for Get-Process, Stop-Process and Wait-Process. The "computer" has two llama-servers (the one
in .qwen_pid, and one someone else started) and a PING. Nothing real is enumerated or stopped.
Like stop_qwen.sh, the script must stop only its own server unless told -All (#80).
"""
from __future__ import annotations

import os
import shutil
import subprocess

import pytest

from conftest import REPO

POWERSHELL = shutil.which("powershell") or shutil.which("pwsh")

pytestmark = pytest.mark.skipif(POWERSHELL is None, reason="PowerShell not available")

OURS, OTHERS, PING = 990001, 990002, 990003

HARNESS = r"""
param([string]$Script, [string]$Log, [switch]$All)
$global:Procs = @{ @OURS@ = "llama-server"; @OTHERS@ = "llama-server"; @PING@ = "PING" }
$global:Immortal = @([int]"0$env:FAKE_IMMORTAL_PID")
function Add-Call([string]$line) { Add-Content -LiteralPath $Log -Value $line }
function Get-Process {
  [CmdletBinding()] param([Parameter(Position = 0)][string[]]$Name, [int]$Id)
  if ($Name) {
    Add-Call "lookup-name $($Name -join ',')"
    return @($global:Procs.Keys | Where-Object { $global:Procs[$_] -in $Name } |
      ForEach-Object { [pscustomobject]@{ Id = $_; ProcessName = $global:Procs[$_] } })
  }
  if ($global:Procs.ContainsKey($Id)) { [pscustomobject]@{ Id = $Id; ProcessName = $global:Procs[$Id] } }
}
function Stop-Process {
  [CmdletBinding()] param([Parameter(ValueFromPipelineByPropertyName = $true)][int]$Id, [switch]$Force)
  process {
    Add-Call "stop $Id"
    if ($global:Immortal -notcontains $Id) { $global:Procs.Remove($Id) }
  }
}
function Wait-Process { [CmdletBinding()] param([int]$Id, [int]$Timeout) }
$global:LASTEXITCODE = 0
& $Script -All:$All
exit $LASTEXITCODE
"""


def run_stop(tmp_path, recorded, *flags, immortal=None):
    root = tmp_path / "Qwen3 dir with space"
    (root / "scripts").mkdir(parents=True)
    shutil.copy(REPO / "Qwen3.6" / "scripts" / "stop_qwen.ps1", root / "scripts")
    (root / ".qwen_pid").write_text(str(recorded))
    (root / ".qwen_port").write_text("8090")
    harness = tmp_path / "harness.ps1"
    harness.write_text(HARNESS.replace("@OURS@", str(OURS)).replace("@OTHERS@", str(OTHERS)).replace("@PING@", str(PING)))
    log = tmp_path / "calls.log"
    log.write_text("")
    env = {**os.environ, "FAKE_IMMORTAL_PID": str(immortal or 0)}
    r = subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(harness),
                        "-Script", str(root / "scripts" / "stop_qwen.ps1"), "-Log", str(log), *flags],
                       capture_output=True, text=True, timeout=120, env=env)
    return r, log.read_text().splitlines(), root


def test_stops_only_the_recorded_server(tmp_path):
    r, calls, root = run_stop(tmp_path, OURS)
    assert r.returncode == 0, r.stdout + r.stderr
    assert calls == [f"stop {OURS}"], calls  # no by-name sweep: the other llama-server is not touched
    assert "Stopped." in r.stdout
    assert not (root / ".qwen_pid").exists() and not (root / ".qwen_port").exists()


def test_all_also_stops_every_other_llama_server(tmp_path):
    r, calls, _ = run_stop(tmp_path, OURS, "-All")
    assert r.returncode == 0, r.stdout + r.stderr
    assert calls == [f"stop {OURS}", "lookup-name llama-server", f"stop {OTHERS}"], calls


def test_a_server_that_survives_is_reported_and_keeps_its_pid_file(tmp_path):
    r, calls, root = run_stop(tmp_path, OURS, immortal=OURS)
    assert r.returncode == 1, r.stdout + r.stderr
    assert f"FAILED to stop llama-server PID {OURS}" in r.stdout and "Stopped." not in r.stdout
    assert (root / ".qwen_pid").exists() and (root / ".qwen_port").exists()


def test_a_reused_pid_of_another_program_is_left_alone(tmp_path):
    """The server is gone and Windows has given its number to another program."""
    r, calls, root = run_stop(tmp_path, PING)
    assert r.returncode == 0, r.stdout + r.stderr
    assert not any(c.startswith("stop") for c in calls), calls
    assert "not llama-server: left running" in r.stdout
    assert not (root / ".qwen_pid").exists()
