$ErrorActionPreference = 'Stop'
$iverilog = 'E:\Tools\iverilog\bin\iverilog.exe'
$vvp = 'E:\Tools\iverilog\bin\vvp.exe'
$projectRoot = Split-Path -Parent $PSScriptRoot
$outputDir = Join-Path $projectRoot 'hardware\sim\out'
$output = Join-Path $outputDir 'voxel_gpu_shell.vvp'

foreach ($tool in @($iverilog, $vvp)) {
    if (-not (Test-Path -LiteralPath $tool)) { throw "Missing simulator: $tool" }
}
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

Push-Location (Join-Path $projectRoot 'hardware\gpu_quartus')
try {
& $iverilog -g2012 -Wall -s tb_voxel_gpu_shell -o $output `
    (Join-Path $projectRoot 'hardware\rtl\voxel_command_processor.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_geometry_frontend.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_texture_rom.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_pixel_shader.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_raster_core.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_vga_scanout.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_input_controller.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_tile_flusher.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_ddr_arbiter.sv') `
    (Join-Path $projectRoot 'hardware\rtl\voxel_gpu_shell.sv') `
    (Join-Path $projectRoot 'hardware\sim\tb_voxel_gpu_shell.sv')
if ($LASTEXITCODE -ne 0) { throw "iverilog compile failed: $LASTEXITCODE" }

& $vvp $output
if ($LASTEXITCODE -ne 0) { throw "vvp simulation failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}
