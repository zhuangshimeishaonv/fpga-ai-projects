param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Continue'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$cfg = Join-Path $DeployDir 'jtag_run_arm_model_smoke.cfg'
$stdout = Join-Path $DeployDir 'arm_model.stdout.log'
$stderr = Join-Path $DeployDir 'arm_model.stderr.log'
$exitFile = Join-Path $DeployDir 'arm_model.exit.txt'

Remove-Item -LiteralPath $stdout, $stderr, $exitFile `
    -Force -ErrorAction SilentlyContinue
$env:DE1SOC_MODEL_DIR = $DeployDir.Replace('\', '/')
& $openOcd -f $cfg 1> $stdout 2> $stderr
$LASTEXITCODE | Set-Content -LiteralPath $exitFile -Encoding ASCII
