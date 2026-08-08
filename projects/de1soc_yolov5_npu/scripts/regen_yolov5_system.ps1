param([string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus')
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$qsysScript = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-script.exe'
$qsysGenerate = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-generate.exe'
$searchRoot = $projectRoot.Replace('\', '/')
$search = "$searchRoot/hardware/ip/**/*,`$"
$qsys = Join-Path $projectRoot 'hardware\yolov5_system\yolov5_system.qsys'
Push-Location $projectRoot
try {
    & $qsysScript "--search-path=$search" "--script=$projectRoot\scripts\create_yolov5_system.tcl"
    if ($LASTEXITCODE -ne 0) { throw "qsys-script failed: $LASTEXITCODE" }
    & $qsysGenerate $qsys '--synthesis=VERILOG' "--search-path=$search" `
        "--output-directory=$projectRoot\hardware\yolov5_system\generated"
    if ($LASTEXITCODE -ne 0) { throw "qsys-generate failed: $LASTEXITCODE" }
} finally { Pop-Location }
