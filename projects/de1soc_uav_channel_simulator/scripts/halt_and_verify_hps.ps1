param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_uav_channel',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$cfg = Join-Path $DeployDir 'jtag_halt_verify.cfg'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'
foreach ($file in @($cfg, $jtagConfig, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}

$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$chain = (& $jtagConfig 2>&1 | Out-String)
$chainExit = $LASTEXITCODE
$log = (& $openOcd -f $cfg 2>&1 | Out-String)
$ocdExit = $LASTEXITCODE
$ErrorActionPreference = $saved
if ($chainExit -ne 0 -or $chain -notmatch '4BA00477' -or
    $chain -notmatch '02D120DD') {
    throw 'DE1-SoC HPS/FPGA JTAG chain mismatch.'
}
if ($ocdExit -ne 0 -or $log -notmatch 'HPS_HALT_VERIFIED') {
    throw 'CPU0 halt was not proven; SOF programming is refused.'
}
@('HPS_HALT_VERIFIED',
  "timestamp_utc=$((Get-Date).ToUniversalTime().ToString('o'))",
  $log) | Set-Content -LiteralPath $evidence -Encoding UTF8
"HPS_HALT_PHASE1_PASS evidence=$evidence"
