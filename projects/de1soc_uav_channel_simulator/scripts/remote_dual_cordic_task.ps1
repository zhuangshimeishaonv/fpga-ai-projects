param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_rework',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$config = Join-Path $DeployDir 'jtag_run_dual_cordic_model.cfg'
$stdoutLog = Join-Path $DeployDir 'dual_cordic.out.log'
$stderrLog = Join-Path $DeployDir 'dual_cordic.err.log'
foreach ($file in @($openOcd, $config)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}
Remove-Item $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
$process = Start-Process $openOcd -ArgumentList '-f', $config `
    -RedirectStandardOutput $stdoutLog `
    -RedirectStandardError $stderrLog `
    -WindowStyle Hidden -Wait -PassThru
"DUAL_CORDIC_TASK_EXIT=$($process.ExitCode)" |
    Add-Content -LiteralPath $stdoutLog
exit $process.ExitCode
