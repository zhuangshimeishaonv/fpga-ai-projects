param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$config = Join-Path $DeployDir 'jtag_run_dual_cordic_model_reverse.cfg'
$stdoutLog = Join-Path $DeployDir 'reverse.task.out.log'
$stderrLog = Join-Path $DeployDir 'reverse.task.err.log'
Remove-Item $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
$process = Start-Process $openOcd -ArgumentList '-f', $config `
    -RedirectStandardOutput $stdoutLog `
    -RedirectStandardError $stderrLog `
    -WindowStyle Hidden -Wait -PassThru
$exitCode = $process.ExitCode
"DUAL_REVERSE_TASK_EXIT=$exitCode" | Add-Content -LiteralPath $stdoutLog
exit $exitCode
