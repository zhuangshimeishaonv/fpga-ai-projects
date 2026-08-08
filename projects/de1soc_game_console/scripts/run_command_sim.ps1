$ErrorActionPreference = 'Stop'
$iverilog = 'E:\Tools\iverilog\bin\iverilog.exe'
$vvp = 'E:\Tools\iverilog\bin\vvp.exe'
$project = Split-Path -Parent $PSScriptRoot
$output = Join-Path $project 'hardware\sim\voxel_command_processor.vvp'

& $iverilog -g2012 -Wall -s tb_voxel_command_processor -o $output `
    (Join-Path $project 'hardware\rtl\voxel_command_processor.sv') `
    (Join-Path $project 'hardware\sim\tb_voxel_command_processor.sv')
if ($LASTEXITCODE -ne 0) { throw "iverilog failed: $LASTEXITCODE" }

& $vvp $output
if ($LASTEXITCODE -ne 0) { throw "simulation failed: $LASTEXITCODE" }
