$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$repoWin = Join-Path $root 'models\upstream\yolov5'
$weightsWin = Join-Path $root 'models\yolov5n.pt'
$outputWin = Join-Path $root 'models\yolov5n.onnx'
$python = 'C:\Users\minga\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe'
$packages = Join-Path $root 'tools\python-win'

if (-not (Test-Path -LiteralPath $weightsWin)) {
    throw "Missing official YOLOv5n checkpoint: $weightsWin"
}

if (-not (Test-Path -LiteralPath $python)) {
    throw "Missing Windows Python runtime: $python"
}

$previousPythonPath = $env:PYTHONPATH
$env:PYTHONPATH = if ($previousPythonPath) {
    "$packages;$previousPythonPath"
} else {
    $packages
}
Push-Location $repoWin
try {
    & $python export.py `
        --weights $weightsWin `
        --imgsz 160 160 `
        --batch-size 1 `
        --device cpu `
        --include onnx `
        --opset 12 `
        --simplify
    if ($LASTEXITCODE -ne 0) {
        throw "Official YOLOv5 ONNX export failed: $LASTEXITCODE"
    }
} finally {
    Pop-Location
    $env:PYTHONPATH = $previousPythonPath
}
if (-not (Test-Path -LiteralPath $outputWin)) {
    throw "Exporter did not create $outputWin"
}

$modelInfo = Get-Item -LiteralPath $outputWin
if ($modelInfo.Length -lt 1MB) {
    throw "Exported ONNX model is unexpectedly small: $($modelInfo.Length) bytes"
}

'YOLOV5N_ONNX_EXPORT_PASS'
$modelInfo | Select-Object FullName, Length, LastWriteTime
Get-FileHash -LiteralPath $outputWin -Algorithm SHA256
