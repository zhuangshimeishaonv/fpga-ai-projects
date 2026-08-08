param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$env:DE1SOC_MODEL_DIR = $DeployDir.Replace('\', '/')
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$cfg = Join-Path $DeployDir 'jtag_dump_arm_model_output.cfg'
& $openOcd -f $cfg
exit $LASTEXITCODE
