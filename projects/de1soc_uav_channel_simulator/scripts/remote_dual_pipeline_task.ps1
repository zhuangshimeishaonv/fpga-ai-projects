param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$config = Join-Path $DeployDir 'jtag_run_dual_pipeline_model.cfg'
$stdoutLog = Join-Path $DeployDir 'dual_pipeline.out.log'
$stderrLog = Join-Path $DeployDir 'dual_pipeline.err.log'
foreach ($file in @($openOcd, $config)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}
Remove-Item $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
$process = Start-Process $openOcd -ArgumentList '-f', $config `
    -RedirectStandardOutput $stdoutLog `
    -RedirectStandardError $stderrLog `
    -WindowStyle Hidden -Wait -PassThru
"DUAL_PIPELINE_TASK_EXIT=$($process.ExitCode)" |
    Add-Content -LiteralPath $stdoutLog
exit $process.ExitCode
