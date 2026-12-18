# Stop the llama-server started by start_qwen.ps1: the PID recorded in .qwen_pid, and only
# that one. Pass -All to also stop every process named llama-server on this computer (the
# counterpart of stop_qwen.sh --all). The by-name sweep used to run every time and so could
# end a llama-server that someone else had started (#80).
# Exits 1, keeping .qwen_pid so that the stop can be retried, if a process survives.
param([switch]$All)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$pidFile = Join-Path $root ".qwen_pid"
$failed = $false

# $true once the process is gone.
function Stop-LlamaServer([int]$id, [string]$why) {
  Write-Host "Stopping llama-server PID $id$why"
  Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
  Wait-Process -Id $id -Timeout 10 -ErrorAction SilentlyContinue
  if (Get-Process -Id $id -ErrorAction SilentlyContinue) {
    Write-Host "FAILED to stop llama-server PID $id" -ForegroundColor Red
    return $false
  }
  return $true
}

if (Test-Path $pidFile) {
  $target = 0
  [void][int]::TryParse("$(Get-Content $pidFile -Raw -ErrorAction SilentlyContinue)".Trim(), [ref]$target)
  $proc = $null
  if ($target -gt 0) { $proc = Get-Process -Id $target -ErrorAction SilentlyContinue }
  if (-not $proc) {
    Write-Host "llama-server PID $target from .qwen_pid is not running"
  } elseif ($proc.ProcessName -ne "llama-server") {
    # The server is gone and Windows has given its number to another program.
    Write-Host "PID $target from .qwen_pid is now '$($proc.ProcessName)', not llama-server: left running"
  } elseif (-not (Stop-LlamaServer $target "")) {
    $failed = $true
  }
  if (-not $failed) { Remove-Item $pidFile -Force -ErrorAction SilentlyContinue }
}

if ($All) {
  foreach ($proc in @(Get-Process llama-server -ErrorAction SilentlyContinue)) {
    if (-not (Stop-LlamaServer $proc.Id " (-All)")) { $failed = $true }
  }
}

if ($failed) { exit 1 }
Remove-Item (Join-Path $root ".qwen_port") -Force -ErrorAction SilentlyContinue
Write-Host "Stopped."
