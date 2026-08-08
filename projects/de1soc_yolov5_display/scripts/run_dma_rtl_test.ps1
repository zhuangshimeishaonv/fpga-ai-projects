$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$rtl = Join-Path $projectRoot 'hardware\ip\yolov5_dma_engine\yolov5_dma_engine.sv'
$tb = Join-Path $projectRoot 'sim\tb_yolov5_dma_engine.sv'
$output = Join-Path $projectRoot 'artifacts\tb_yolov5_dma_engine.vvp'
$log = Join-Path $projectRoot 'artifacts\dma_rtl_selftest.log'

$rtlWsl = wsl -e wslpath -a $rtl
$tbWsl = wsl -e wslpath -a $tb
$outputWsl = wsl -e wslpath -a $output

wsl -e bash -lc "set -e; iverilog -g2012 -Wall -s tb_yolov5_dma_engine -o '$outputWsl' '$rtlWsl' '$tbWsl'; vvp '$outputWsl'" |
    Tee-Object -FilePath $log

if ($LASTEXITCODE -ne 0) {
    throw "DMA RTL self-test failed with exit code $LASTEXITCODE"
}
if (-not (Select-String -LiteralPath $log -SimpleMatch 'YOLOV5_DMA_ENGINE_RTL_PASS')) {
    throw 'DMA RTL self-test did not emit its PASS marker'
}
