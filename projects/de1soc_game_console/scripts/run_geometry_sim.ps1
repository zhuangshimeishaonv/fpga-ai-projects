$ErrorActionPreference = 'Stop'
$iverilog = 'E:\Tools\iverilog\bin\iverilog.exe'
$vvp = 'E:\Tools\iverilog\bin\vvp.exe'
$projectRoot = Split-Path -Parent $PSScriptRoot
$outputDir = Join-Path $projectRoot 'hardware\sim\out'
$output = Join-Path $outputDir 'voxel_geometry_frontend.vvp'

foreach ($tool in @($iverilog, $vvp)) {
    if (-not (Test-Path -LiteralPath $tool)) {
        throw "Missing simulator: $tool"
    }
}
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
& $iverilog -g2012 -Wall -s tb_voxel_geometry_frontend -o $output `
    (Join-Path $projectRoot 'hardware\rtl\voxel_geometry_frontend.sv') `
    (Join-Path $projectRoot 'hardware\sim\tb_voxel_geometry_frontend.sv')
if ($LASTEXITCODE -ne 0) {
    throw "iverilog compile failed: $LASTEXITCODE"
}
& $vvp $output
if ($LASTEXITCODE -ne 0) {
    throw "vvp simulation failed: $LASTEXITCODE"
}
