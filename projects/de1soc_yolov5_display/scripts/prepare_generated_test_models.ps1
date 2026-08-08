$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$python = 'C:\Users\minga\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe'
$env:PYTHONPATH = Join-Path $root 'tools\python-win'
$tool = Join-Path $root 'tools\prepare_test_image_package.py'
$base = Join-Path $root 'models\compiled\yolov5n_int8.bin'
$manifest = Join-Path $root 'models\compiled\manifest.json'
$imageDir = Join-Path $root 'assets\generated_tests'
$outputDir = Join-Path $root 'artifacts\generated_test_models'
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

foreach ($image in Get-ChildItem -LiteralPath $imageDir -Filter '*.png' | Sort-Object Name) {
    $output = Join-Path $outputDir ($image.BaseName + '.bin')
    & $python $tool $image.FullName $base $manifest $output
    if ($LASTEXITCODE -ne 0) {
        throw "Test image package generation failed: $($image.FullName)"
    }
}

'GENERATED_TEST_MODELS_PASS'
Get-ChildItem -LiteralPath $outputDir -Filter '*.bin' |
    Get-FileHash -Algorithm SHA256
