$ErrorActionPreference = 'Stop'
$iverilog = 'E:\Tools\iverilog\bin\iverilog.exe'
$vvp = 'E:\Tools\iverilog\bin\vvp.exe'
$project = Split-Path -Parent $PSScriptRoot
$output = Join-Path $project 'hardware\sim\voxel_raster_core.vvp'

Push-Location (Join-Path $project 'hardware\gpu_quartus')
try {
& $iverilog -g2012 -Wall -s tb_voxel_raster_core -o $output `
    (Join-Path $project 'hardware\rtl\voxel_texture_rom.sv') `
    (Join-Path $project 'hardware\rtl\voxel_pixel_shader.sv') `
    (Join-Path $project 'hardware\rtl\voxel_raster_core.sv') `
    (Join-Path $project 'hardware\sim\tb_voxel_raster_core.sv')
if ($LASTEXITCODE -ne 0) { throw "iverilog failed: $LASTEXITCODE" }

& $vvp $output
if ($LASTEXITCODE -ne 0) { throw "simulation failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}
