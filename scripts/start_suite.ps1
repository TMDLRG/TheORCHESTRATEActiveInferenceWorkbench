#Requires -Version 5.1
<#
.SYNOPSIS
  Active Inference Masterclass — unified Windows launcher.
  Mirrors scripts/start_suite.sh in PowerShell.

.DESCRIPTION
  Boots Qwen, ClaudeSpeak HTTP, LibreChat Docker, and Phoenix Workbench in
  sequence with readiness checks.  Idempotent — skips anything already up.

  Run from the repo root:
      ./scripts/start_suite.ps1

  Skip opening the workbench in a browser (CI / headless):
      ./scripts/start_suite.ps1 -NoBrowser

  Stop everything:
      ./scripts/stop_suite.ps1
#>
param(
  [int]$PhoenixPort = 4000,
  [int]$SpeakPort   = 7712,
  [int]$SpeechMcpPort = 7711,
  [int]$LibrechatPort = 3080,
  [int]$QwenPort    = 8090,
  [switch]$NoBrowser
)

$ErrorActionPreference = "Stop"
# Immediate banner so the window is never mistaken for "hung" before first HTTP check.
Write-Host "Active Inference suite launcher (logs under scripts\.suite\logs)" -ForegroundColor DarkGray
$root = Resolve-Path (Join-Path $PSScriptRoot "..")
$state = Join-Path $PSScriptRoot ".suite"
$logs  = Join-Path $state "logs"
New-Item -ItemType Directory -Force -Path $state, $logs | Out-Null

. (Join-Path $PSScriptRoot "lib\suite_common.ps1")
Ensure-VoiceToken $state

# docker-compose publishes `${PORT}:${PORT}` from librechat/.env — keep HTTP checks in sync when the default param was not overridden.
$LibrechatHttpPort = $LibrechatPort
if (-not $PSBoundParameters.ContainsKey('LibrechatPort')) {
  $lcEnv = Join-Path $root "Qwen3.6\librechat\.env"
  if (Test-Path $lcEnv) {
    foreach ($line in Get-Content $lcEnv -ErrorAction SilentlyContinue) {
      if ($line -match '^\s*PORT\s*=\s*(\d+)') {
        $LibrechatHttpPort = [int]$Matches[1]
        break
      }
    }
  }
}
if ($LibrechatHttpPort -ne $LibrechatPort) {
  Write-Host "  (using LibreChat PORT=$LibrechatHttpPort from Qwen3.6\librechat\.env for readiness checks)" -ForegroundColor DarkGray
}

function Write-Cyan($m)   { Write-Host $m -ForegroundColor Cyan }
function Write-Green($m)  { Write-Host $m -ForegroundColor Green }
function Write-Yellow($m) { Write-Host $m -ForegroundColor Yellow }
function Write-Red($m)    { Write-Host $m -ForegroundColor Red }

function Write-LogTail([string]$path, [int]$lines = 25) {
  if (Test-Path $path) {
    Write-Host "--- last $lines lines: $path ---" -ForegroundColor DarkGray
    Get-Content $path -Tail $lines -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  $_" }
  } else {
    Write-Host "(log not found: $path)" -ForegroundColor DarkGray
  }
}

function Test-HttpSuccess([string]$url, [int]$timeout=3) {
  $c = Test-Http $url $timeout
  return (($c -ge 200 -and $c -lt 300) -or ($c -eq 304))
}

# Fails at once when $Starter (the process just started for it) has already exited.
function Wait-Up($name, $url, [int]$maxSec, [int]$ok=200, [switch]$HttpSuccess, [string]$Token="", $Starter=$null) {
  $t = 0
  $last = 0
  while ($t -lt $maxSec) {
    # Looked up before the probe: the starter exits 0 once the server is healthy, and a
    # probe made before that must not count as a failure.
    $exited = $null -ne $Starter -and $Starter.HasExited
    $code = Test-Http $url 3 $Token
    $last = $code
    $ready = if ($HttpSuccess) {
      (($code -ge 200 -and $code -lt 300) -or ($code -eq 304))
    } else {
      ($code -eq $ok)
    }
    if ($ready) { Write-Green "  + $name ready at $url (HTTP $code, ${t}s)"; return $true }
    if ($exited) { Write-Red "  x $name process exited before becoming ready (see logs)"; return $false }
    if ($code -gt 0) {
      Write-Host "  ... waiting for $name (${t}s / ${maxSec}s)... (last HTTP $code)" -ForegroundColor DarkGray
    } else {
      Write-Host "  ... waiting for $name (${t}s / ${maxSec}s)..." -ForegroundColor DarkGray
    }
    Start-Sleep -Seconds 5
    $t += 5
  }
  Write-Red "  x $name did not come up within ${maxSec}s (last HTTP status: $last; 0 = no TCP response or no status from server)"
  return $false
}

# [1/3] Qwen
Write-Cyan ">> [1/4] Starting Qwen 3.6..."
$qwenNow = Test-Http "http://127.0.0.1:$QwenPort/v1/models" 3 $env:QWEN_API_KEY
$qwenUp = $false
if ($qwenNow -eq 200) {
  Write-Green "  + Qwen already running on :$QwenPort"
  $qwenUp = $true
} elseif ($qwenNow -eq 401 -or $qwenNow -eq 403) {
  # A keyed llama-server is already there: never start a second one (#281).
  Write-Red "  x Qwen on :$QwenPort answered HTTP ${qwenNow}: set QWEN_API_KEY to the key it was started with. Not starting a second server."
} else {
  $qwenScript = Join-Path $root "Qwen3.6\scripts\start_qwen.ps1"
  if (Test-Path $qwenScript) {
    $qwenLog = Join-Path $logs "qwen.log"
    $qwenErr = Join-Path $logs "qwen.err"
    $portFile = Join-Path $root "Qwen3.6\.qwen_port"
    Remove-Item $portFile -Force -ErrorAction SilentlyContinue
    try {
      # Hidden: stdout/stderr go to log files; a visible window would look blank.
      # -StartPort: start where -QwenPort says, as start_suite.sh does with START_PORT (#180).
      Start-Process powershell -WindowStyle Hidden -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","`"$qwenScript`"","-StartPort","$QwenPort" -WorkingDirectory (Join-Path $root "Qwen3.6") -RedirectStandardOutput $qwenLog -RedirectStandardError $qwenErr -PassThru -OutVariable qwenStarter | ForEach-Object { $_.Id } | Out-File (Join-Path $state "qwen.pid")
    } catch {
      Write-Red "  x could not start Qwen helper process: $($_.Exception.Message)"
      exit 1
    }
    # start_qwen.ps1 moves to another port when this one is taken: follow it.
    for ($i = 0; $i -lt 100 -and -not (Test-Path $portFile) -and -not $qwenStarter[0].HasExited; $i++) { Start-Sleep -Milliseconds 200 }
    if (Test-Path $portFile) { $QwenPort = [int](Get-Content $portFile -Raw).Trim() }
    Write-Yellow "  ... loading 36 GB weights may take up to 2 minutes (detail: $qwenLog)"
    $qwenUp = Wait-Up "Qwen" "http://127.0.0.1:$QwenPort/v1/models" 240 -Token $env:QWEN_API_KEY -Starter $qwenStarter[0]
    if (-not $qwenUp) {
      Write-Red "  x Qwen did not start; suite continues but local LLM tab may be offline."
      Write-LogTail $qwenErr
      Write-LogTail $qwenLog
    }
  } else {
    Write-Yellow "  skipped — Qwen3.6\scripts\start_qwen.ps1 missing"
  }
}

# Test hook (scripts/tests): stop after step 1 so the Qwen branch can be exercised alone.
if ($env:SUITE_STOP_AFTER -eq "qwen") { exit 0 }

# [2/3] (removed) — the voice service now lives inside the LibreChat Docker
# stack as the `voice` container. docker compose up brings it online alongside
# LibreChat, MongoDB, etc.  No standalone PowerShell speech processes.

# [2/4] LibreChat Docker (includes voice container exposing 7711/7712)
Write-Cyan ">> [2/4] Starting LibreChat Docker stack (includes voice service)..."
$libreDir = Join-Path $root "Qwen3.6\librechat"
$libreLog = Join-Path $logs "librechat.log"
$speakUrl = "http://127.0.0.1:$SpeakPort/healthz"
$mcpUrl = "http://127.0.0.1:$SpeechMcpPort/sse"
$librechatUp = $false; $speakUp = $false; $mcpUp = $false; $startedStack = $false
$haveCompose = (Test-Path (Join-Path $libreDir "docker-compose.yml")) -and [bool](Get-Command docker -ErrorAction SilentlyContinue)
$workshopPath = Join-Path $root "Qwen3.6\compose.librechat-workshop.yml"
if ($haveCompose -and -not (Test-Path $workshopPath)) {
  Write-Red "  x missing $workshopPath (required workshop Docker overlay): LibreChat is left out."
  $haveCompose = $false
}
if ($haveCompose) {
  Ensure-ComposeUidGid
  # The overlay publishes the voice ports from these variables (#227).
  $env:SPEAK_PORT = "$SpeakPort"
  $env:SPEECH_MCP_PORT = "$SpeechMcpPort"
  $composeFiles = (Get-LibrechatFiles $libreDir | ForEach-Object { if ($_ -eq "-f") { $_ } else { "`"$_`"" } }) -join " "
}

# `docker compose up -d [services]` of the LibreChat stack, its output in librechat.log; returns the exit code.
function Invoke-StackUp([string]$services = "", [switch]$Append) {
  $into = if ($Append) { ">>" } else { ">" }
  Push-Location $libreDir
  try {
    # Docker writes progress to stderr. PowerShell 7+ can treat that as a terminating error when
    # $ErrorActionPreference is Stop. cmd.exe redirection avoids aborting the script mid-compose.
    # Workshop overlay lives under Qwen3.6/ (git-tracked); librechat/ stays gitignored for local data.
    cmd /c "docker compose $composeFiles up -d $services $into `"$libreLog`" 2>&1"
    return $LASTEXITCODE
  } finally {
    Pop-Location
  }
}

# Says why, then the launcher goes on: the workbench does not need this stack (#180).
function Write-ComposeFailed([string]$what, [int]$code) {
  Write-Red "  x docker compose up failed (exit $code): $what."
  Write-LogTail $libreLog 10
  Write-Yellow "  Going on without it; the workbench does not need it. Full log: $libreLog"
}

function Test-Success([int]$code) { return (($code -ge 200 -and $code -lt 300) -or ($code -eq 304)) }

if (Test-HttpSuccess "http://127.0.0.1:$LibrechatHttpPort/") {
  Write-Green "  + LibreChat already running on :$LibrechatHttpPort"
  $librechatUp = $true
} elseif ($haveCompose) {
  Initialize-Librechat $libreDir $QwenPort
  $dc = Invoke-StackUp
  if ($dc -ne 0) {
    Write-ComposeFailed "the chat and voice stack did not start" $dc
  } else {
    $startedStack = $true
    $librechatUp = Wait-Up "LibreChat" "http://127.0.0.1:$LibrechatHttpPort/" 120 -HttpSuccess
    if (-not $librechatUp) {
      Write-Red "  x LibreChat startup timed out; full chat tab may show an offline page. See $libreLog"
      Write-LogTail $libreLog
    }
  }
} else {
  Write-Yellow "  skipped — Docker or compose file missing"
}

# The voice service is a container of the same stack and can be down while LibreChat is up,
# so it is checked in every case, and started when it is missing (#180).
if ($startedStack) {
  $speakUp = Wait-Up "Speech HTTP (voice)" $speakUrl 30 -HttpSuccess -Token $env:VOICE_API_TOKEN
  if (-not $speakUp) { Write-Yellow "  ! voice HTTP slow — narrator may fall back to Web Speech until :$SpeakPort answers." }
  $mcpUp = Wait-Up "Speech MCP  (voice)" $mcpUrl 30 -HttpSuccess -Token $env:VOICE_API_TOKEN
  if (-not $mcpUp) { Write-Yellow "  ! voice MCP slow — LibreChat speak~voice tool may attach late." }
} else {
  $speakCode = Test-Http $speakUrl 3 $env:VOICE_API_TOKEN
  $mcpCode = Test-Http $mcpUrl 3 $env:VOICE_API_TOKEN
  $speakUp = Test-Success $speakCode
  $mcpUp = Test-Success $mcpCode
  if ($speakUp -and $mcpUp) {
    Write-Green "  + voice service already running (:$SpeakPort, :$SpeechMcpPort)"
  } elseif ($librechatUp) {
    Write-Yellow "  ! LibreChat is up, but the voice service is not (HTTP :$SpeakPort/healthz -> $speakCode, MCP :$SpeechMcpPort/sse -> $mcpCode; 0 = no answer)."
    if ($haveCompose) {
      Write-Yellow "  ... starting it: docker compose up -d voice (log: $libreLog)"
      $dc = Invoke-StackUp "voice" -Append
      if ($dc -ne 0) {
        Write-ComposeFailed "the voice service did not start" $dc
      } else {
        $speakUp = Wait-Up "Speech HTTP (voice)" $speakUrl 30 -HttpSuccess -Token $env:VOICE_API_TOKEN
        $mcpUp = Wait-Up "Speech MCP  (voice)" $mcpUrl 30 -HttpSuccess -Token $env:VOICE_API_TOKEN
      }
    } else {
      Write-Yellow "  Docker or compose file missing, so it cannot be started from here."
    }
  }
}

# [3/4] LibreChat bootstrap + seed (requires Python)
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command python3 -ErrorAction SilentlyContinue }
if ((Test-HttpSuccess "http://127.0.0.1:$LibrechatHttpPort/") -and $py) {
  Write-Cyan ">> [3/4] LibreChat bootstrap + API seeding (idempotent; the first start can take some minutes)..."
  $env:LC_BASE_URL = "http://127.0.0.1:$LibrechatHttpPort"
  $bootLog = Join-Path $logs "librechat_bootstrap.log"
  $seedLog = Join-Path $logs "librechat_seed.log"
  Invoke-Logged $bootLog $py.Source (Join-Path $root "scripts\librechat_bootstrap.py")
  if ($LASTEXITCODE -eq 0) { Write-Green "  + librechat_bootstrap.py" }
  else { Write-Yellow "  ! librechat_bootstrap.py failed — see $bootLog" }
  Invoke-Logged $seedLog $py.Source (Join-Path $root "tools\librechat_seed\seed.py")
  if ($LASTEXITCODE -eq 0) { Write-Green "  + tools/librechat_seed/seed.py" }
  else {
    Write-Yellow "  ! librechat_seed/seed.py failed — see $seedLog"
    # Its last lines say what is missing (chapter search, or everything after the failed step).
    Get-Content $seedLog -Tail 3 -Encoding UTF8 | Where-Object { $_ -match '^\[seed\]' } | ForEach-Object { Write-Yellow "    $_" }
  }
}
elseif (Test-HttpSuccess "http://127.0.0.1:$LibrechatHttpPort/") {
  Write-Yellow "  python not found — skipping LibreChat bootstrap/seed"
}

# [4/4] Phoenix
Write-Cyan ">> [4/4] Starting Phoenix Workbench..."
if ((Test-Http "http://127.0.0.1:$PhoenixPort/") -eq 200) {
  Write-Green "  + Phoenix already running on :$PhoenixPort"
} else {
  if (-not (Get-Command mix -ErrorAction SilentlyContinue)) {
    Write-Red "  x mix (Elixir) is not on PATH — Phoenix cannot start."
    Write-Host "    Install Elixir, ensure mix is on your user PATH, then open a new PowerShell in the repo and run:" -ForegroundColor Yellow
    Write-Host "      .\scripts\start_suite.ps1" -ForegroundColor Yellow
    Write-Host "    (Double-clicking often uses a minimal PATH; VS Code / Windows Terminal inherit your dev PATH.)" -ForegroundColor Yellow
    exit 1
  }
  $phxDir = Join-Path $root "active_inference"
  if (-not (Test-Path $phxDir)) {
    Write-Red "  x Phoenix app directory missing: $phxDir"
    exit 1
  }
  $phxOut = Join-Path $logs "phoenix.log"
  $phxErr = Join-Path $logs "phoenix.err"
  $env:MIX_ENV = "dev"
  $env:PORT = "$PhoenixPort"
  try {
    Start-Process cmd -WindowStyle Hidden -ArgumentList "/c","mix phx.server" -WorkingDirectory $phxDir -RedirectStandardOutput $phxOut -RedirectStandardError $phxErr -PassThru | ForEach-Object { $_.Id } | Out-File (Join-Path $state "phoenix.pid")
  } catch {
    Write-Red "  x could not start Phoenix: $($_.Exception.Message)"
    exit 1
  }
  if (-not (Wait-Up "Phoenix" "http://127.0.0.1:$PhoenixPort/" 60)) {
    Write-Red "  x Phoenix failed to listen on :$PhoenixPort. See logs:"
    Write-LogTail $phxErr
    Write-LogTail $phxOut
    exit 1
  }
}

Write-Host ""
Write-Green "================================================="
Write-Green " Active Inference Masterclass is live."
Write-Green "================================================="
# Only what answered is listed as live (#180).
$notRunning = @()
function Write-Service([bool]$up, [string]$label, [string]$url) {
  if ($up) { Write-Cyan "  $label : $url" } else { $script:notRunning += "  $label : $url" }
}
Write-Service $true "Learn hub " "http://127.0.0.1:$PhoenixPort/learn"
Write-Service $true "Workbench " "http://127.0.0.1:$PhoenixPort/"
Write-Service $librechatUp "Full chat " "http://127.0.0.1:$LibrechatHttpPort/"
Write-Service $qwenUp "Qwen API  " "http://127.0.0.1:$QwenPort/v1/models"
Write-Service $speakUp "Speech TTS" "http://127.0.0.1:$SpeakPort/healthz"
Write-Service $mcpUp "Speech MCP" "http://127.0.0.1:$SpeechMcpPort/sse"
if ($notRunning) {
  Write-Host ""
  Write-Yellow " NOT running (see the messages above):"
  $notRunning | ForEach-Object { Write-Yellow $_ }
}
Write-Host ""
Write-Cyan ("  Logs       : " + $logs + '\')
Write-Cyan  "  Stop       : $(Join-Path $PSScriptRoot 'stop_suite.ps1')"
Write-Host ""

if (-not $NoBrowser) {
  $workbench = "http://127.0.0.1:$PhoenixPort/"
  Write-Host "Opening workbench in your default browser..." -ForegroundColor DarkGray
  Start-Process $workbench
}
