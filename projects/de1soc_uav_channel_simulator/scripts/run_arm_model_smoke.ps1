param(
    [string]$ModelDir =
        'C:\Users\minga\Desktop\vps\de1soc_uav_channel_simulator_work\software\channel_model_port\build',
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory = $true)]
    [string]$ExpectedBinSha256
)

$ErrorActionPreference = 'Stop'
$binary = Join-Path $ModelDir 'arm_model_smoke.bin'
$cfg = Join-Path (Split-Path -Parent $PSScriptRoot) `
    'scripts\jtag_run_arm_model_smoke.cfg'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'

foreach ($path in @($binary, $cfg, $openOcd)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing: $path"
    }
}
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $binary).Hash
if ($hash -ne $ExpectedBinSha256) {
    throw "ARM model hash mismatch: $hash"
}

$env:DE1SOC_MODEL_DIR = $ModelDir.Replace('\', '/')
& $openOcd -f $cfg
if ($LASTEXITCODE -ne 0) {
    throw 'ARM model hardware run failed.'
}
"ARM_MODEL_HARDWARE_PASS bin=$hash"
