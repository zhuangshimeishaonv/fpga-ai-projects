$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'hardware\sim\out\voxel_input_controller.vvp'
$iverilog = 'E:\Tools\iverilog\bin\iverilog.exe'
$vvp = 'E:\Tools\iverilog\bin\vvp.exe'
& $iverilog -g2012 -Wall -s tb_voxel_input_controller `
  -o $out `
  (Join-Path $root 'hardware\rtl\voxel_input_controller.sv') `
  (Join-Path $root 'hardware\sim\tb_voxel_input_controller.sv')
if ($LASTEXITCODE) { exit $LASTEXITCODE }
& $vvp $out
exit $LASTEXITCODE
