param(
    [string] $Runtime = (Join-Path $PSScriptRoot '../.build/hy-mt3-benchmark/llama-vulkan/llama-server.exe'),
    [string] $Model = (Join-Path $PSScriptRoot '../.build/hy-mt3-benchmark/Hy-MT3-7B-Q4_K_M.gguf'),
    [string] $Device = 'Vulkan0',
    [ValidateRange(1, 65535)]
    [int] $Port = 19097
)

$ErrorActionPreference = 'Stop'
$runtimePath = (Resolve-Path -LiteralPath $Runtime).Path
$modelPath = (Resolve-Path -LiteralPath $Model).Path
$buildDir = Join-Path (Split-Path $PSScriptRoot) '.build'
$keyFile = Join-Path $buildDir 'miwayomi-model.key'
if (-not (Test-Path -LiteralPath $keyFile)) {
    $generatedKey = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
    Set-Content -LiteralPath $keyFile -Value $generatedKey -Encoding ascii
}
$key = (Get-Content -LiteralPath $keyFile -Raw).Trim()

if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
    $arguments = "-m `"$modelPath`" --alias Hy-MT3 --device $Device -c 8192 -np 1 --host 127.0.0.1 --port $Port " +
        "--no-webui --no-ui-mcp-proxy --offline --gpu-layers auto --fit-target 512 --api-key-file `"$keyFile`""
    $process = Start-Process -FilePath $runtimePath -ArgumentList $arguments -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput (Join-Path $buildDir 'miwayomi-model.out.log') `
        -RedirectStandardError (Join-Path $buildDir 'miwayomi-model.err.log')
}

$ready = $false
for ($attempt = 0; $attempt -lt 90; $attempt++) {
    if ($process -and $process.HasExited) { break }
    try {
        $catalog = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/v1/models" -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 2
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2
        if ($catalog.data.id -contains 'Hy-MT3' -and $health.status -eq 'ok') { $ready = $true; break }
    } catch { }
    Start-Sleep -Seconds 1
}
if (-not $ready) {
    throw "Hy-MT3 did not become ready on port $Port. Check .build/miwayomi-model.err.log."
}

@(
    "MIWAYOMI_TRANSLATION_MODEL_URL=http://host.docker.internal:$Port"
    "MIWAYOMI_TRANSLATION_API_KEY=$key"
) | Set-Content -LiteralPath (Join-Path $buildDir 'miwayomi-translation.env') -Encoding ascii
Write-Output "Hy-MT3 is ready on Windows loopback port $Port."
