$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$linuxRoot = (wsl wslpath -a ($root -replace '\\','/')).Trim()
wsl bash -lc "set -e; cd '$linuxRoot'; mkdir -p artifacts; iverilog -g2012 -Wall -s tb_npu_int8 -o artifacts/tb_npu_int8.vvp hardware/ip/npu_int8/npu_int8.sv sim/tb_npu_int8.sv; vvp artifacts/tb_npu_int8.vvp | tee artifacts/rtl_selftest.log"
if ($LASTEXITCODE -ne 0) { throw "RTL self-test failed: $LASTEXITCODE" }
