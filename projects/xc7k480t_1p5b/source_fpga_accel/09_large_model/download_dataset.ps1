$ErrorActionPreference = "Stop"

$DatasetDir = "E:\accelerator\qwen2g\dataset\everyday-conversations"
$MirrorBase = "https://hf-mirror.com/datasets/HuggingFaceTB/smoltalk/resolve/main/data/everyday-conversations"
$Files = @(
    @{
        Remote = "train-00000-of-00001.parquet"
        Local = "train.parquet"
        Bytes = 946449
        Sha256 = "32eec6e30ae3110302a70285a272088bd4f228026935dd8cb3efab90f9efb0f0"
    },
    @{
        Remote = "test-00000-of-00001.parquet"
        Local = "test.parquet"
        Bytes = 52603
        Sha256 = "b707e4eea46c39c13103ec7d72b315b98923c42af8c343cd4dceef81ad423f32"
    }
)

New-Item -ItemType Directory -Force -Path $DatasetDir | Out-Null
foreach ($File in $Files) {
    $Destination = Join-Path $DatasetDir $File.Local
    if ((-not (Test-Path -LiteralPath $Destination)) -or
        ((Get-Item -LiteralPath $Destination).Length -ne $File.Bytes)) {
        & curl.exe -L --fail --retry 20 --retry-all-errors --connect-timeout 30 `
            --output $Destination "$MirrorBase/$($File.Remote)"
        if ($LASTEXITCODE -ne 0) {
            throw "Dataset download failed for $($File.Remote)"
        }
    }
    $ActualBytes = (Get-Item -LiteralPath $Destination).Length
    $ActualSha256 = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($ActualBytes -ne $File.Bytes -or $ActualSha256 -ne $File.Sha256) {
        throw "Dataset validation failed for $Destination"
    }
    Write-Host "DATASET_FILE_PASS=$Destination"
}

Write-Host "SMOLTALK_DATASET_DOWNLOAD_PASS"
