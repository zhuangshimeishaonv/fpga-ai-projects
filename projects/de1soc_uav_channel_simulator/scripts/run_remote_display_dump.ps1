param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_realtime_20260802'
)

$ErrorActionPreference = 'Stop'
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
$openocd = 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe'
& $openocd -f (Join-Path $DeployDir 'jtag_dump_channel_display.cfg')
exit $LASTEXITCODE
