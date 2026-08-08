$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'software\runtime\build'
New-Item -ItemType Directory -Force -Path $out | Out-Null

wsl bash /mnt/e/FPGA_Projects/de1soc_yolov5_display/scripts/build_runtime.sh
if ($LASTEXITCODE -ne 0) { throw "Runtime build failed: $LASTEXITCODE" }
'RUNTIME_BUILD_PASS'
Get-FileHash -LiteralPath (Join-Path $out 'runtime.elf') -Algorithm SHA256
Get-FileHash -LiteralPath (Join-Path $out 'runtime.bin') -Algorithm SHA256
