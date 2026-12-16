#Requires -Version 5.1
<#
.SYNOPSIS
  Start the ClaudeSpeak HTTP TTS wrapper on 127.0.0.1:7712.

.DESCRIPTION
  Reuses the sibling venv at
  `../claude-voice-connector-stdio/.venv` if present.  Otherwise falls
  back to the first `python` on PATH.  Run without arguments; set
  CLAUDE_SPEAK_PORT / CLAUDE_SPEAK_HOST (or pass -Port / -BindHost)
  to override.
#>

param(
    [string]$Port = $env:CLAUDE_SPEAK_PORT,
    # Not `$Host`: that is a read-only PowerShell variable.
    [string]$BindHost = $env:CLAUDE_SPEAK_HOST
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$venv = Join-Path (Split-Path -Parent $here) "claude-voice-connector-stdio\.venv"
$python = "python"

if (Test-Path "$venv\Scripts\python.exe") {
    $python = "$venv\Scripts\python.exe"
}

if ($Port) { $env:CLAUDE_SPEAK_PORT = $Port }
if ($BindHost) { $env:CLAUDE_SPEAK_HOST = $BindHost }

$shownHost = if ($env:CLAUDE_SPEAK_HOST) { $env:CLAUDE_SPEAK_HOST } else { "127.0.0.1" }
$shownPort = if ($env:CLAUDE_SPEAK_PORT) { $env:CLAUDE_SPEAK_PORT } else { "7712" }
Write-Host "Starting ClaudeSpeak HTTP TTS on ${shownHost}:$shownPort"
& $python "$here\server.py"
