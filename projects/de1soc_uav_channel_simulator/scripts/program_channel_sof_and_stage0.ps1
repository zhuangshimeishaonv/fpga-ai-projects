param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedSofSha256,
    [Parameter(Mandatory=$true)][string]$ExpectedStage0Sha256,
    [int]$MaxEvidenceAgeMinutes = 15
)

$ErrorActionPreference = 'Stop'
$sof = Join-Path $DeployDir 'channel_simulator.sof'
$stage0 = Join-Path $DeployDir 'ddr_stage0.bin'
$cfg = Join-Path $DeployDir 'jtag_run_channel_stage0.cfg'
$bridgeResetCfg = Join-Path $DeployDir 'jtag_assert_bridge_reset.cfg'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'
$pgm = Join-Path $QuartusRoot 'bin64\quartus_pgm.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
foreach ($file in @($sof, $stage0, $cfg, $bridgeResetCfg, $evidence,
                    $pgm, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}
if ((Get-Content $evidence -Raw) -notmatch 'HPS_HALT_VERIFIED') {
    throw 'Invalid halt evidence.'
}
if (((Get-Date) - (Get-Item $evidence).LastWriteTime).TotalMinutes -gt
    $MaxEvidenceAgeMinutes) {
    throw 'Halt evidence expired.'
}
$sofHash = (Get-FileHash $sof -Algorithm SHA256).Hash
$stage0Hash = (Get-FileHash $stage0 -Algorithm SHA256).Hash
if ($sofHash -ne $ExpectedSofSha256) { throw "SOF hash mismatch: $sofHash" }
if ($stage0Hash -ne $ExpectedStage0Sha256) {
    throw "Stage0 hash mismatch: $stage0Hash"
}
Remove-Item -LiteralPath $evidence -Force
& $openOcd -f $bridgeResetCfg
if ($LASTEXITCODE -ne 0) { throw 'Failed to isolate HPS/FPGA bridges.' }
& $pgm -c 1 -m JTAG -o "p;$sof@2"
if ($LASTEXITCODE -ne 0) { throw 'SOF programming failed.' }
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
& $openOcd -f $cfg
if ($LASTEXITCODE -ne 0) { throw 'Channel Stage0 gate failed.' }
"CHANNEL_SOF_STAGE0_PASS sof=$sofHash stage0=$stage0Hash"
