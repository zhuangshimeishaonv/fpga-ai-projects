param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedBinSha256
)

$ErrorActionPreference = 'Stop'
$bin = Join-Path $DeployDir 'channel_runtime.bin'
$cfg = Join-Path $DeployDir 'jtag_load_channel_runtime.cfg'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
foreach ($file in @($bin, $cfg, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}
$hash = (Get-FileHash $bin -Algorithm SHA256).Hash
if ($hash -ne $ExpectedBinSha256) { throw "Runtime hash mismatch: $hash" }
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
& $openOcd -f $cfg
if ($LASTEXITCODE -ne 0) { throw 'Runtime verification failed.' }
"CHANNEL_RUNTIME_LOAD_PASS bin=$hash"
