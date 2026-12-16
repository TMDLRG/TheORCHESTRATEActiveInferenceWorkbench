"""ClaudeSpeak/claude-voice-connector-http/start.ps1 runs under Windows PowerShell 5.1.

The script is run for real with `python` replaced by a fake function, so no
server is started. CI on Linux has only `pwsh`, which accepts syntax that 5.1
does not, so the parse check also rejects the newer operators.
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

SCRIPT = REPO / "ClaudeSpeak" / "claude-voice-connector-http" / "start.ps1"

PARSE = r"""
param([string]$Script)
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$tokens, [ref]$errors)
$errors | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" }
# 5.1 reports the lines above. PowerShell 7 parses these without complaint.
$ast.FindAll({
    param($node)
    $node.GetType().Name -in 'TernaryExpressionAst', 'PipelineChainAst' -or
    "$($node.Operator)" -like 'QuestionQuestion*' -or
    $node.NullConditional
  }, $true) | ForEach-Object { "line $($_.Extent.StartLineNumber): needs PowerShell 7: $($_.Extent.Text)" }
"""

RUN = r"""
function python {
  "server: $args"
  "env: host=$env:CLAUDE_SPEAK_HOST port=$env:CLAUDE_SPEAK_PORT"
}
& '@SCRIPT@' @ARGS@
"""


def powershell(tmp_path, source, *args, env=None):
    harness = tmp_path / "harness.ps1"
    harness.write_text(source)
    r = subprocess.run(
        [POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(harness), *args],
        capture_output=True, text=True, timeout=120, env=env,
    )
    assert r.returncode == 0, r.stdout + r.stderr
    return r.stdout.splitlines(), r.stderr


def test_parses_without_newer_powershell_syntax(tmp_path):
    lines, stderr = powershell(tmp_path, PARSE, "-Script", str(SCRIPT))
    assert lines == [] and stderr == "", "\n".join(lines) + stderr


@pytest.mark.parametrize(
    "overrides, args, shown, host, port",
    [
        ({}, "", "127.0.0.1:7712", "", ""),
        ({"CLAUDE_SPEAK_HOST": "0.0.0.0", "CLAUDE_SPEAK_PORT": "9001"}, "",
         "0.0.0.0:9001", "0.0.0.0", "9001"),
        ({"CLAUDE_SPEAK_HOST": "0.0.0.0", "CLAUDE_SPEAK_PORT": "9001"},
         "-BindHost 10.0.0.1 -Port 9002", "10.0.0.1:9002", "10.0.0.1", "9002"),
    ],
    ids=["defaults", "environment", "parameters"],
)
def test_reaches_the_server_with_host_and_port(tmp_path, overrides, args, shown, host, port):
    # A copy, so that no sibling venv is picked up in place of the fake.
    script = tmp_path / "suite with space" / "http" / "start.ps1"
    script.parent.mkdir(parents=True)
    shutil.copy(SCRIPT, script)
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("CLAUDE_SPEAK_")}
    env.update(overrides)

    lines, stderr = powershell(
        tmp_path, RUN.replace("@SCRIPT@", str(script)).replace("@ARGS@", args), env=env
    )

    assert f"Starting ClaudeSpeak HTTP TTS on {shown}" in lines, lines + [stderr]
    assert any(l.startswith("server: ") and l.endswith("server.py") for l in lines), lines
    assert f"env: host={host} port={port}" in lines, lines
