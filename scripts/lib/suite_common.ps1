# Shared helpers for start_suite.ps1, stop_suite.ps1 and Qwen3.6/scripts/restart_all.ps1
# (dot-sourced). Windows PowerShell 5.1.

# docker-compose.yml uses user: "${UID}:${GID}"; unset vars make Compose warn on Windows.
function Ensure-ComposeUidGid {
  if ([string]::IsNullOrWhiteSpace($env:UID)) { $env:UID = '1000' }
  if ([string]::IsNullOrWhiteSpace($env:GID)) { $env:GID = '1000' }
}

# Secure by default (#22): the voice service refuses to run without VOICE_API_TOKEN.
# Restrict $path to the account running this script: inheritance removed, one entry for
# its SID (a user name can be ambiguous). Throws if icacls cannot apply it, so a secret
# is never written into, or read from, a file other accounts can open (#22, #46).
function Set-PrivateAcl([string]$path, [string]$rights) {
  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  & icacls $path /inheritance:r /grant:r "*$($sid):$rights" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Could not restrict $path to the current Windows user (icacls exit $LASTEXITCODE)" }
}

# Keep an exported token; otherwise create a random one once, store it in the
# (gitignored) state dir readable only by this user, and expose it to docker compose
# (voice + LibreChat) and to the Phoenix process. The file is restricted while still
# empty, before the token goes in, and again on every start (a file from an earlier
# version may have kept the folder's inherited access).
function Ensure-VoiceToken([string]$state) {
  if ($env:VOICE_API_TOKEN) { return }
  New-Item -ItemType Directory -Force -Path $state | Out-Null
  $tokenFile = Join-Path $state "voice.token"
  if (-not (Test-Path $tokenFile) -or (Get-Item $tokenFile).Length -eq 0) {
    New-Item -ItemType File -Force -Path $tokenFile | Out-Null
    Set-PrivateAcl $tokenFile "(R,W)"
    $bytes = New-Object byte[] 32
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $hex = ($bytes | ForEach-Object { $_.ToString("x2") }) -join ""
    Set-Content -Path $tokenFile -Value $hex -NoNewline -Encoding ascii
  } else {
    Set-PrivateAcl $tokenFile "(R,W)"
  }
  $env:VOICE_API_TOKEN = (Get-Content $tokenFile -Raw).Trim()
}

# The HTTP status of GET $url; 0 = no answer.
function Test-Http($url, [int]$timeout=3, [string]$token="") {
  # Anonymous first: the token is only sent to something that asks for it (#327).
  $code = Invoke-Probe $url $timeout ""
  if ($token -and ($code -eq 401 -or $code -eq 403)) { $code = Invoke-Probe $url $timeout $token }
  return $code
}

# Not Invoke-WebRequest: that reads the whole answer, and the voice service's /sse never
# ends, so the launcher hung there for good (#48). This one stops after the headers.
function Invoke-Probe($url, [int]$timeout, [string]$token) {
  $request = [System.Net.HttpWebRequest]::Create($url)
  $request.Timeout = $timeout * 1000
  # A token-gated endpoint (llama-server --api-key, VOICE_API_TOKEN) answers 401 to an anonymous probe (#281).
  if ($token) { $request.Headers["Authorization"] = "Bearer $token" }
  try {
    return [int]$request.GetResponse().StatusCode
  } catch {
    # 4xx and 5xx arrive as an exception that has the response; a refused connection has none.
    $response = $_.Exception.GetBaseException().Response
    if ($null -ne $response) { return [int]$response.StatusCode }
    return 0
  } finally {
    $request.Abort()
  }
}

# docker compose in the current folder; returns its output as plain lines, and the exit
# code in $LASTEXITCODE. Compose writes its progress to stderr, which Windows PowerShell
# turns into a terminating error when $ErrorActionPreference is Stop.
function Invoke-Compose {
  $ErrorActionPreference = "Continue"
  & docker compose @args 2>&1 | ForEach-Object { "$_" }
}

# The same for any program, with its output in a file: a warning on stderr must not end the
# launcher.
function Invoke-Logged([string]$log, [string]$program, [string[]]$arguments) {
  $ErrorActionPreference = "Continue"
  & $program @arguments 2>&1 | ForEach-Object { "$_" } | Out-File -FilePath $log -Encoding utf8
}

# The compose options of the LibreChat stack, for use in $dir (Qwen3.6\librechat).
function Get-LibrechatFiles([string]$dir) {
  "-f", (Join-Path $dir "docker-compose.yml"), "-f", (Join-Path $dir "..\compose.librechat-workshop.yml")
  if (Test-Path -PathType Leaf (Join-Path $dir "overrides\index.html")) {
    "-f", (Join-Path $dir "..\compose.librechat-autoplay.yml")
  }
}

# Create what the overlay mounts and a new host lacks (#179). An installation that has these
# is left as it is.
function Initialize-Librechat([string]$dir, [int]$qwenPort) {
  $yaml = Join-Path $dir "librechat.yaml"
  # Docker makes an empty folder out of a file it was told to mount and did not find.
  if ((Test-Path -PathType Container $yaml) -and -not (Get-ChildItem $yaml)) { Remove-Item $yaml }
  if (-not (Test-Path $yaml)) {
    $utf8 = New-Object System.Text.UTF8Encoding $false
    $template = [IO.File]::ReadAllText((Resolve-Path (Join-Path $dir "..\librechat.yaml.template")), $utf8)
    [IO.File]::WriteAllText((Join-Path (Resolve-Path $dir) "librechat.yaml"), $template.Replace("__PORT__", "$qwenPort"), $utf8)
    Write-Host "  created $yaml"
  }
  # With an engine on Linux, the folder would belong to root, and MongoDB (uid 999) could not write to it.
  $data = Join-Path $dir "data-node"
  if (-not (Test-Path $data) -or -not (Get-ChildItem $data -Force)) {
    New-Item -ItemType Directory -Force -Path $data | Out-Null
    $files = Get-LibrechatFiles $dir
    Push-Location $dir
    Invoke-Compose @files run --rm --no-deps --user 0:0 --entrypoint chown mongodb 999:999 /data/db
    Pop-Location
  }
}

# Stop the containers of the Compose project in $dir and report what happened. $false when
# they could not be stopped, or when one still runs afterwards.
#
# Compose refuses to read a file whose ${VAR:?message} is unset, also for `stop`, which has
# no use for the value (#48). So placeholders stand in here. They must not outlive this
# call: in an interactive session, the next start would take one for the real token.
function Stop-ComposeStack([string]$name, [string]$dir, [string[]]$files = @()) {
  $ErrorActionPreference = "Continue"
  & docker version --format '{{.Server.Version}}' 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) {
    Write-Host "  Docker is not answering, so $name was not checked" -ForegroundColor Yellow
    return $true
  }
  $saved = @{}
  foreach ($var in "VOICE_API_TOKEN", "SECRET_KEY_BASE", "UID", "GID") {
    $saved[$var] = [Environment]::GetEnvironmentVariable($var)
    if (-not $saved[$var]) {
      [Environment]::SetEnvironmentVariable($var, $(if ($var -like "?ID") { "1000" } else { "not-needed-to-stop" }))
    }
  }
  Push-Location $dir
  try {
    # Container ids only: warnings go to the same stream.
    $ids = { Invoke-Compose @files ps -q | Where-Object { $_ -match '^[0-9a-f]{12,}$' } }
    $before = @(& $ids).Count
    $out = @(Invoke-Compose @files stop)
    if ($LASTEXITCODE -ne 0) {
      Write-Host "  docker compose stop returned $LASTEXITCODE (trying down...)" -ForegroundColor Yellow
      $out = @(Invoke-Compose @files down)
    }
    $stopped = $LASTEXITCODE -eq 0
    if ($stopped) {
      $left = @(& $ids).Count
      $stopped = $LASTEXITCODE -eq 0 -and $left -eq 0
      if (-not $stopped) { $out = @("containers are still running") }
    }
  } finally {
    Pop-Location
    foreach ($var in $saved.Keys) { [Environment]::SetEnvironmentVariable($var, $saved[$var]) }
  }
  if (-not $stopped) {
    Write-Host "  FAILED to stop ${name}:" -ForegroundColor Red
    $out | Select-Object -Last 5 | ForEach-Object { Write-Host "    $_" }
  } elseif ($before) {
    Write-Host "  stopped $name ($before containers)" -ForegroundColor Green
  } else {
    Write-Host "  $name was not running" -ForegroundColor DarkGray
  }
  return $stopped
}
