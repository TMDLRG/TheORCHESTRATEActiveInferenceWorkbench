# One-shot: stop everything, re-start the model server, bring LibreChat up
# (with the workshop overlay, exactly as scripts/start_suite.ps1 does).
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
. (Join-Path $root "..\scripts\lib\suite_common.ps1")

$libreDir = Join-Path $root "librechat"
$files = @(Get-LibrechatFiles $libreDir)
$haveLibrechat = (Test-Path $files[1]) -and (Test-Path $files[3]) -and (Get-Command docker -ErrorAction SilentlyContinue)
if ($haveLibrechat) {
  # The overlay needs it, for `down` as much as for `up`. The suite's own token, so that a
  # running Phoenix can still use the voice service (#48).
  Ensure-VoiceToken (Join-Path $root "..\scripts\.suite")
  Ensure-ComposeUidGid
} else {
  Write-Host "NOTE: LibreChat compose files or docker not found; restarting llama-server only." -ForegroundColor Yellow
}

# Called, not dot-sourced: stop_qwen.ps1 sets $ErrorActionPreference to SilentlyContinue,
# which would hide every later failure of this script.
Write-Host "== Stopping any existing llama-server =="
& (Join-Path $PSScriptRoot "stop_qwen.ps1")

if ($haveLibrechat) {
  Write-Host "== Stopping LibreChat if running =="
  Push-Location $libreDir
  Invoke-Compose @files down | Out-Host
  if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: LibreChat was not stopped (see the message above)." -ForegroundColor Yellow }
  Pop-Location
}

Write-Host "== Starting llama-server =="
& (Join-Path $PSScriptRoot "start_qwen.ps1")

if ($haveLibrechat) {
  Write-Host "== Starting LibreChat =="
  Initialize-Librechat $libreDir ([int](Get-Content (Join-Path $root ".qwen_port")))
  Push-Location $libreDir
  Invoke-Compose @files up -d | Out-Host
  $code = $LASTEXITCODE
  Pop-Location
  if ($code -ne 0) { throw "LibreChat did not start (docker compose exit $code, see the message above)." }
  Write-Host ""
  Write-Host "== LibreChat should be reachable at http://localhost:3080 =="
}
Write-Host "   llama-server on port: $(Get-Content (Join-Path $root '.qwen_port'))"
