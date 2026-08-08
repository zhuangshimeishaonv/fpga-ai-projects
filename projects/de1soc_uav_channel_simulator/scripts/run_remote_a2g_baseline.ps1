param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_realtime_20260802'
)

$env:CHANNEL_SCENARIO = '0'
$openocd = 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe'
& $openocd -f (Join-Path $DeployDir 'jtag_run_channel_scenarios.cfg')
exit $LASTEXITCODE
