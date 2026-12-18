# Start the local Qwen 3.6-35B-A3B llama-server on a free port.
# - Auto-resolves port conflicts (scans upward from $StartPort).
# - Binds 127.0.0.1 by default (set $env:QWEN_HOST='0.0.0.0' only if Docker on Linux needs
#   host-gateway access, and then also set $env:QWEN_API_KEY: the endpoint has no other auth).
# - Writes chosen port to .qwen_port and regenerates librechat/librechat.yaml from the template.
# - Runs llama-server in the background; PID captured in .qwen_pid.

param(
    [int]$StartPort = 8090,
    [int]$CtxSize  = 524288,
    [int]$NGPULayers = 20,
    [int]$NCpuMoE  = 999,
    [string]$Quant = "Q8_0",
    [string]$KvCacheType = "q8_0",   # q8_0 halves KV-cache RAM vs default fp16
    [switch]$NoYarn,                  # pass -NoYarn to disable YaRN (for ctx <= 262144)
    [int]$YarnOrigCtx = 262144,       # Qwen 3.6-35B-A3B native context
    [switch]$KvOffload                # pass -KvOffload to let KV cache use GPU (default: CPU-only KV)
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$model = Join-Path $root "models\Qwen3.6-35B-A3B-$Quant.gguf"
if (-not (Test-Path $model)) { throw "Model missing: $model. Run scripts/download_model.ps1." }

$bin = Join-Path $root "llama.cpp-bin\llama-server.exe"
if (-not (Test-Path $bin)) { throw "llama-server.exe missing at $bin." }

function Test-PortFree([int]$p) {
    # .NET API only — avoids NetTCPIP / Get-NetTCPConnection (missing or restricted on some Windows setups).
    $props = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    foreach ($l in $props.GetActiveTcpListeners()) {
        if ($l.Port -eq $p) { return $false }
    }
    return $true
}

$port = $StartPort
while (-not (Test-PortFree $port)) {
    Write-Host "Port $port is in use; trying $($port + 1)"
    $port++
    if ($port -gt ($StartPort + 50)) { throw "No free port found in range." }
}
Set-Content -Path ".qwen_port" -Value $port -NoNewline
Write-Host "Selected port: $port"

# The template is the one tracked in the repository (Qwen3.6\librechat.yaml.template), the same
# one the suite's launchers use. librechat\ is a separate, untracked LibreChat checkout: a
# template left there by an earlier version would overwrite the file with stale settings (no
# voice token header, no Qwen key), so it is not read.
$tpl = Join-Path $root "librechat.yaml.template"
$yaml = Join-Path $root "librechat\librechat.yaml"
if ((Test-Path $tpl) -and (Test-Path (Join-Path $root "librechat"))) {
    (Get-Content $tpl -Raw).Replace("__PORT__", "$port") | Set-Content -Path $yaml -NoNewline
    Write-Host "Regenerated $yaml with port $port"
}

$logDir = Join-Path $root "logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$stdout = Join-Path $logDir "llama-server.stdout.log"
$stderr = Join-Path $logDir "llama-server.stderr.log"

$args = @(
    "-m", $model,
    "--host", $(if ($env:QWEN_HOST) { $env:QWEN_HOST } else { "127.0.0.1" }),
    "--port", "$port",
    "--ctx-size", "$CtxSize",
    "--parallel", "1",
    "--n-cpu-moe", "$NCpuMoE",
    "-ngl", "$NGPULayers",
    "--jinja",
    "--alias", "Qwen3.6-35B-A3B-Q8_0",
    "--cache-type-k", "$KvCacheType",
    "--cache-type-v", "$KvCacheType",
    "--flash-attn", "on",
    "--log-file", (Join-Path $logDir "llama-server.log"),
    "--metrics"
)

# The key goes in a file only this user can read, not on the command line, which
# other users can list (and which the "Launching:" line below would log) (#327).
$keyFile = $null
if ($env:QWEN_API_KEY) {
    $keyFile = Join-Path $root ".qwen_api_key"
    Remove-Item $keyFile -Force -ErrorAction SilentlyContinue
    New-Item -ItemType File -Path $keyFile | Out-Null
    & icacls $keyFile /inheritance:r /grant:r "$($env:USERNAME):(R,W,D)" | Out-Null
    Set-Content -Path $keyFile -Value $env:QWEN_API_KEY -Encoding ascii
    $args += @("--api-key-file", $keyFile)
}

if (-not $KvOffload) {
    # Keep the full KV cache in system RAM. At 500K ctx it would blow through the T1000's 4 GB.
    $args += @("--no-kv-offload")
}

if (-not $NoYarn -and $CtxSize -gt $YarnOrigCtx) {
    # Model is native-262K. For longer windows, apply YaRN extension.
    $scale = [math]::Round($CtxSize / $YarnOrigCtx, 4)
    $args += @(
        "--rope-scaling", "yarn",
        "--rope-scale",   "$scale",
        "--yarn-orig-ctx", "$YarnOrigCtx"
    )
    Write-Host "YaRN enabled: rope-scale=$scale (orig-ctx=$YarnOrigCtx, target=$CtxSize)"
}

# Start-Process joins -ArgumentList with spaces and does NOT quote elements, so a
# model path containing a space (or the log-file path) was split into several
# arguments ("The argument '.../rt' is not recognized"). Quote anything with
# whitespace or a quote character.
$args = @($args | ForEach-Object {
    $a = "$_"
    if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
})

Write-Host "Launching: $bin $($args -join ' ')"
$proc = Start-Process -FilePath $bin -ArgumentList $args -NoNewWindow -PassThru `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
Set-Content -Path ".qwen_pid" -Value $proc.Id -NoNewline
Write-Host "llama-server started (PID $($proc.Id)). Waiting for /v1/models..."

try {
    $deadline = (Get-Date).AddMinutes(10)
    while ((Get-Date) -lt $deadline) {
        try {
            $url = "http://127.0.0.1:$port/v1/models"
            try {
                $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 5
            } catch {
                # Send the key only when the server asks for it.
                if (-not $env:QWEN_API_KEY -or [int]$_.Exception.Response.StatusCode -notin 401, 403) { throw }
                $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 5 -Headers @{ Authorization = "Bearer $env:QWEN_API_KEY" }
            }
            if ($r.StatusCode -eq 200) {
                Write-Host "llama-server is healthy on http://127.0.0.1:$port"
                Write-Host ($r.Content)
                exit 0
            }
        } catch {
            if ($proc.HasExited) {
                Remove-Item ".qwen_pid" -Force -ErrorAction SilentlyContinue
                throw "llama-server exited before becoming healthy. See logs/llama-server.stderr.log"
            }
            Start-Sleep -Seconds 5
        }
    }
    throw "llama-server did not become healthy within 10 minutes. Check logs/llama-server.stderr.log"
} finally {
    # llama-server has read the file by now (or we gave up).
    if ($keyFile) { Remove-Item $keyFile -Force -ErrorAction SilentlyContinue }
}
