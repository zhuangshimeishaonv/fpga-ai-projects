# Phase 1: halt Cortex-A9 CPU0 and record hard evidence of the halt.
# Run this on the remote cable host BEFORE any SOF programming.
# On success it writes halt_evidence.txt, which phase 2
# (program_sof_and_run_stage0.ps1) requires and consumes.

param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_gpu_gate',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$cfg = Join-Path $DeployDir 'jtag_halt_verify.cfg'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'

foreach ($file in @($cfg, $jtagConfig, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing required file: $file" }
}

# Read-only chain scan first: both TAPs must be present.
$savedPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$chain = (& $jtagConfig 2>&1 | Out-String)
$jtagExit = $LASTEXITCODE
$ErrorActionPreference = $savedPreference
$chain
if ($jtagExit -ne 0) { throw "jtagconfig failed: $jtagExit" }
if (($chain -notmatch '4BA00477') -or ($chain -notmatch '02D120DD')) {
    throw 'Expected DE1-SoC HPS and FPGA JTAG IDs were not both detected'
}

if (Test-Path -LiteralPath $evidence) { Remove-Item -LiteralPath $evidence -Force }

$ErrorActionPreference = 'Continue'
$log = (& $openOcd -f $cfg 2>&1 | Out-String)
$ocdExit = $LASTEXITCODE
$ErrorActionPreference = $savedPreference
$log
if ($ocdExit -ne 0 -or $log -notmatch 'HPS_HALT_VERIFIED') {
    throw ('CPU0 halt could NOT be verified. Do NOT program a SOF. ' +
           'Recover per manual section 13: press KEY7 (HPS_WARM_RST_N), ' +
           'then KEY5 (HPS_RESET_N), then power-cycle, and rerun this phase.')
}

$stamp = (Get-Date).ToUniversalTime().ToString('o')
@("HPS_HALT_VERIFIED", "timestamp_utc=$stamp", '--- openocd log ---', $log) |
    Set-Content -LiteralPath $evidence -Encoding UTF8
"HPS_HALT_PHASE1_PASS evidence=$evidence"
