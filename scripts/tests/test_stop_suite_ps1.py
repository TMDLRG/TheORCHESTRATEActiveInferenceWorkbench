"""stop_suite.ps1 with every process cmdlet replaced by a recording fake.

PowerShell resolves a function before a cmdlet of the same name, so the fakes
below stand in for process lookup, process kill, the port query and docker.
Nothing on the machine is enumerated or stopped, by name or by pid.
"""
from __future__ import annotations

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
function Add-Call([string]$line) { Add-Content -LiteralPath $Log -Value $line }
function Get-Process {
  [CmdletBinding()] param([string[]]$Name, [int]$Id)
  if ($Name) {
    Add-Call "lookup-name $($Name -join ',')"
    return [pscustomobject]@{ Id = @BEAM_PID@ }
  }
  [pscustomobject]@{ Id = $Id }
}
function Stop-Process { [CmdletBinding()] param([int]$Id, [switch]$Force) Add-Call "stop-process $Id" }
function Start-Process {
  [CmdletBinding()]
  param([string]$FilePath, [string[]]$ArgumentList, [string]$WindowStyle, [switch]$Wait, [switch]$PassThru)
  Add-Call "start-process $(($FilePath -split '[\\/]')[-1]) $($ArgumentList -join ' ')"
  [pscustomobject]@{ ExitCode = 0 }
}
function Get-NetTCPConnection {
  [CmdletBinding()] param([int]$LocalPort, [string]$State)
  $owners = @{ @LISTENERS@ }
  if ($owners.ContainsKey($LocalPort)) { [pscustomobject]@{ OwningProcess = $owners[$LocalPort] } }
}
function docker { Add-Call "docker $args" }
& $Script @PORTS@ -SweepBeam:$SweepBeam
"""


def run_stop(tmp_path, *flags):
    root = tmp_path / "suite with space"
    (root / "scripts" / ".suite").mkdir(parents=True)
    script = root / "scripts" / "stop_suite.ps1"
    shutil.copy(REPO / "scripts" / "stop_suite.ps1", script)
    pid_file = root / "scripts" / ".suite" / "phoenix.pid"
    pid_file.write_text(f"{PHOENIX_PID}\r\n", encoding="utf-16")  # as Out-File writes it
    harness = tmp_path / "harness.ps1"
    harness.write_text(
        HARNESS.replace("@BEAM_PID@", str(BEAM_PID))
        .replace("@LISTENERS@", "; ".join(f"{port} = {pid}" for port, pid in LISTENERS.items()))
        .replace("@PORTS@", " ".join(f"-{name} {port}" for name, port in PORTS.items()))
    )
    log = tmp_path / "calls.log"
    r = subprocess.run(
        [POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(harness), "-Script", str(script), "-Log", str(log), *flags],
        capture_output=True, text=True, timeout=120,
    )
    assert r.returncode == 0, r.stdout + r.stderr
    assert "Suite stopped." in r.stdout, r.stdout + r.stderr
    assert not pid_file.exists()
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
