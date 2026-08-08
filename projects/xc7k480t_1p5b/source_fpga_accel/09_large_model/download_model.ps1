$ErrorActionPreference = "Stop"

$ModelDir = "E:\accelerator\qwen2g\model"
$MirrorBase = "https://hf-mirror.com/Qwen/Qwen2.5-1.5B-Instruct/resolve/main"
$Files = @(
    "config.json",
    "generation_config.json",
    "merges.txt",
    "tokenizer.json",
    "tokenizer_config.json",
    "vocab.json"
)
$WeightName = "model.safetensors"
$WeightBytes = 3087467144
$WeightSha256 = "dd924a11b4c220f385b51ffa522daea7c9f3d850e31b162bb5661df483c6d3ee"

New-Item -ItemType Directory -Force -Path $ModelDir | Out-Null

foreach ($Name in $Files) {
    $Destination = Join-Path $ModelDir $Name
    if (-not (Test-Path -LiteralPath $Destination)) {
        & curl.exe -L --fail --retry 20 --retry-all-errors --connect-timeout 30 `
            --output $Destination "$MirrorBase/$Name"
        if ($LASTEXITCODE -ne 0) {
            throw "Download failed for $Name with exit code $LASTEXITCODE"
        }
    }
}

$WeightPath = Join-Path $ModelDir $WeightName
if ((-not (Test-Path -LiteralPath $WeightPath)) -or
    ((Get-Item -LiteralPath $WeightPath).Length -ne $WeightBytes)) {
    & curl.exe -L --fail --retry 20 --retry-all-errors --connect-timeout 30 `
        --continue-at - --output $WeightPath "$MirrorBase/$WeightName"
    if ($LASTEXITCODE -ne 0) {
        throw "Weight download failed with exit code $LASTEXITCODE"
    }
}

$ActualBytes = (Get-Item -LiteralPath $WeightPath).Length
if ($ActualBytes -ne $WeightBytes) {
    throw "Weight size mismatch: expected $WeightBytes, got $ActualBytes"
}
$ActualSha256 = (Get-FileHash -LiteralPath $WeightPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($ActualSha256 -ne $WeightSha256) {
    throw "Weight SHA256 mismatch: $ActualSha256"
}

Write-Host "QWEN_MODEL_DOWNLOAD_PASS"
Write-Host "MODEL_PATH=$ModelDir"
Write-Host "MODEL_BYTES=$ActualBytes"
Write-Host "MODEL_SHA256=$ActualSha256"
