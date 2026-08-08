$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$linuxRoot = (wsl wslpath -a ($root -replace '\\','/')).Trim()
wsl bash -lc "set -e; cd '$linuxRoot'; mkdir -p artifacts; iverilog -g2012 -Wall -s tb_yolov5_tensor_engine -o artifacts/tb_yolov5_tensor_engine.vvp hardware/ip/yolov5_tensor_engine/yolov5_tensor_engine.sv sim/tb_yolov5_tensor_engine.sv; vvp artifacts/tb_yolov5_tensor_engine.vvp | tee artifacts/tensor_rtl_selftest.log"
if ($LASTEXITCODE -ne 0) { throw "Tensor-engine RTL self-test failed: $LASTEXITCODE" }
