$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$modelDir = Join-Path $root 'artifacts\generated_test_models'
$resultDir = Join-Path $root 'artifacts\generated_test_results'
$deploy = Join-Path $root 'scripts\remote_deploy_and_run.ps1'
New-Item -ItemType Directory -Force -Path $resultDir | Out-Null

foreach ($model in Get-ChildItem -LiteralPath $modelDir -Filter '*.bin' |
        Sort-Object Name) {
    & $deploy -ModelPath $model.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "Hardware test deployment failed: $($model.Name)"
    }
    Copy-Item -LiteralPath (Join-Path $root 'artifacts\final_frame.rgb565') `
        -Destination (Join-Path $resultDir ($model.BaseName + '.rgb565'))
    Copy-Item -LiteralPath (Join-Path $root 'artifacts\final_frame.png') `
        -Destination (Join-Path $resultDir ($model.BaseName + '.png'))
    "GENERATED_IMAGE_HARDWARE_TEST_PASS name=$($model.BaseName)"
}

'ALL_GENERATED_IMAGE_HARDWARE_TESTS_PASS'
Get-ChildItem -LiteralPath $resultDir -Filter '*.png' |
    Get-FileHash -Algorithm SHA256
