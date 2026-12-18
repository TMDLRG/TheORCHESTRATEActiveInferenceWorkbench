#Requires -Version 5.1
<#
  Stop every service started by start_suite.ps1.

  IMPORTANT: Do not use $pid as a variable name — it aliases the read-only
  automatic variable $PID (this process). The old script never read pidfiles.
#>
param(
  [int]$PhoenixPort = 4000,
  [int]$SpeakPort   = 7712,
  [int]$SpeechMcpPort = 7711,
  [int]$LibrechatPort = 3080,
  [int]$QwenPort    = 8090,
  [switch]$SweepBeam
)

$ErrorActionPreference = "Continue"
$root  = Resolve-Path (Join-Path $PSScriptRoot "..")
$state = Join-Path $PSScriptRoot ".suite"
$qwenRoot = Join-Path $root "Qwen3.6"

Write-Host "Stopping Active Inference suite..." -ForegroundColor Cyan

. (Join-Path $PSScriptRoot "lib\suite_common.ps1")
$script:failed = $false

# $true once the process is really gone.
function Stop-ProcessTree([int]$processId) {
  if ($processId -le 0) { return $true }
  # /T = kill children (mix -> beam, cmd -> mix, etc.)
  # Cannot combine -WindowStyle with -NoNewWindow on Start-Process (Windows PowerShell 5.1).
  $p = Start-Process -FilePath "$env:SystemRoot\System32\taskkill.exe" `
    -ArgumentList @("/F", "/T", "/PID", "$processId") `
    -WindowStyle Hidden -Wait -PassThru
  if ($p.ExitCode -ne 0 -and (Get-Process -Id $processId -ErrorAction SilentlyContinue)) {
    Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
  }
  Wait-Process -Id $processId -Timeout 10 -ErrorAction SilentlyContinue
  return -not (Get-Process -Id $processId -ErrorAction SilentlyContinue)
}

# The pid file stays while the process does, so that a failed stop can be retried.
# $names: the programs this pid file can belong to. Windows soon gives a number to another
# program; a pid file left by a crash or a reboot must not end that program (same fault as
# stop_qwen.ps1, #80), so anything else is left running and the stale file removed.
function Stop-Pidfile([string]$label, [string]$file, [string[]]$names) {
  if (-not (Test-Path $file)) { return }
  $raw = (Get-Content $file -Raw -ErrorAction SilentlyContinue).Trim()
  $targetId = 0
  [void][int]::TryParse($raw, [ref]$targetId)
  $proc = if ($targetId -gt 0) { Get-Process -Id $targetId -ErrorAction SilentlyContinue }
  if ($proc -and ($names -notcontains $proc.ProcessName)) {
    Write-Host "  $label pid=$targetId is now '$($proc.ProcessName)', not $($names -join '/'): left running" -ForegroundColor Yellow
  } elseif ($proc) {
    if (-not (Stop-ProcessTree $targetId)) {
      Write-Host "  FAILED to stop $label (pid=$targetId); keeping $file" -ForegroundColor Red
      $script:failed = $true
      return
    }
    Write-Host "  stopped $label (pid=$targetId)" -ForegroundColor Green
  }
  Remove-Item $file -Force -ErrorAction SilentlyContinue
}

function Get-PidsListeningOnPort([int]$port) {
  $ids = [System.Collections.Generic.HashSet[int]]::new()
  try {
    Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
      ForEach-Object { [void]$ids.Add($_.OwningProcess) }
  } catch { }
  if ($ids.Count -eq 0) {
    # Fallback when NetTCPIP is unavailable (same class of issue as start_qwen).
    $netstat = & "$env:SystemRoot\System32\netstat.exe" -ano 2>$null
    foreach ($line in $netstat) {
      if ($line -notmatch "LISTENING") { continue }
      if ($line -notmatch ":$port\s") { continue }
      if ($line -match "\s+(\d+)\s*$") {
        [void]$ids.Add([int]$Matches[1])
      }
    }
  }
  return @($ids)
}

function Stop-Port([int]$port, [string]$name) {
  $holders = @()
  foreach ($procId in (Get-PidsListeningOnPort $port)) {
    if ($procId -le 4) { $holders += "the system"; continue }
    $holder = (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName
    # A published container port is held by the engine's proxy; leave that to
    # `compose stop`, killing it would break the engine and every other container.
    if ($holder -match 'docker|wslrelay|podman|gvproxy|vpnkit') {
      $holders += "$holder pid=$procId"
    } elseif (-not (Stop-ProcessTree $procId)) {
      $holders += "$holder pid=$procId"
      $script:failed = $true
    }
  }
  if ($holders) {
    Write-Host "  :$port ($name) is NOT free: held by $($holders -join ', ')" -ForegroundColor Yellow
  } else {
    Write-Host "  :$port is free ($name)" -ForegroundColor DarkGray
  }
}

# llama-server PID lives in Qwen3.6 (written by start_qwen.ps1), not scripts/.suite/qwen.pid
# Each with the program start_suite.ps1 / start_qwen.ps1 records in it (the last three are
# from older launchers, which ran the voice services with Python).
$python = @("python", "pythonw", "py")
Stop-Pidfile "Qwen llama-server" (Join-Path $qwenRoot ".qwen_pid") @("llama-server")
Stop-Pidfile "Phoenix helper"     (Join-Path $state "phoenix.pid") @("cmd")
Stop-Pidfile "Qwen helper shell" (Join-Path $state "qwen.pid") @("powershell", "pwsh")
Stop-Pidfile "Speech HTTP"       (Join-Path $state "speech_http.pid") $python
Stop-Pidfile "Speech MCP"        (Join-Path $state "speech_mcp.pid") $python
Stop-Pidfile "ClaudeSpeak"       (Join-Path $state "claudespeak.pid") $python

# Stop Docker-published services first; killing :3080 on the host can hit Docker's proxy before containers stop.
$libreDir = Join-Path $root "Qwen3.6\librechat"
$composeMain = Join-Path $libreDir "docker-compose.yml"
$haveDocker = [bool](Get-Command docker -ErrorAction SilentlyContinue)
if ((Test-Path $composeMain) -and $haveDocker) {
  $files = @("-f", $composeMain)
  $workshopCompose = Join-Path $root "Qwen3.6\compose.librechat-workshop.yml"
  if (Test-Path $workshopCompose) { $files += @("-f", $workshopCompose) }
  if (-not (Stop-ComposeStack "LibreChat Docker stack" $libreDir $files)) { $script:failed = $true }
}

# The workbench container of the root compose file (production release).
if ((Test-Path (Join-Path $root "docker-compose.yml")) -and $haveDocker) {
  if (-not (Stop-ComposeStack "Workbench container" "$root")) { $script:failed = $true }
}

Stop-Port $PhoenixPort    "Phoenix"
Stop-Port $SpeakPort     "Speech HTTP"
Stop-Port $SpeechMcpPort "Speech MCP"
Stop-Port $QwenPort      "Qwen API"

# Optional nuclear option: sweep *every* BEAM / epmd process on the machine.
# This also kills unrelated Elixir work, so it is opt-in (-SweepBeam, the
# counterpart of stop_suite.sh --sweep-beam). The pidfile and port stops above
# normally release Mnesia locks; use the switch only when a stalled
# `mix phx.server` that never opened :4000 is holding them.
if ($SweepBeam) {
  Get-Process -Name 'beam','beam.smp','erl','erlsrv','werl','epmd' -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
  Write-Host "  swept any lingering BEAM/erl/epmd processes" -ForegroundColor DarkGray
}

if ($script:failed) {
  Write-Host "Suite stop INCOMPLETE: see the FAILED lines above." -ForegroundColor Red
  exit 1
}
Write-Host "Suite stopped." -ForegroundColor Green
exit 0
