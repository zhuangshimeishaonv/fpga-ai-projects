# Phase 2: program the SOF and run the Stage0 GPU gate.
# HARD GATE (ERR-052): refuses to touch the FPGA unless fresh halt evidence
# from halt_and_verify_hps.ps1 exists. The evidence file is consumed, so the
# next SOF programming requires a new verified halt.

param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_gpu_gate',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedSofSha256,
    [Parameter(Mandatory=$true)][string]$ExpectedBinSha256,
    [int]$MaxEvidenceAgeMinutes = 15
)

$ErrorActionPreference = 'Stop'
$sof = Join-Path $DeployDir 'gpu_bridge_gate.sof'
$bin = Join-Path $DeployDir 'ddr_stage0.bin'
$cfg = Join-Path $DeployDir 'jtag_run_gpu_gate.cfg'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$quartusPgm = Join-Path $QuartusRoot 'bin64\quartus_pgm.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'

foreach ($file in @($sof, $bin, $cfg, $jtagConfig, $quartusPgm, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing required file: $file" }
}

# --- HALT EVIDENCE GATE -------------------------------------------------
if (-not (Test-Path -LiteralPath $evidence)) {
    throw ('REFUSED: no halt evidence. Run halt_and_verify_hps.ps1 first; ' +
           'programming a SOF while Stage1 uses the bridges wedges the CPU (ERR-052).')
}
$evidenceText = Get-Content -LiteralPath $evidence -Raw
if ($evidenceText -notmatch 'HPS_HALT_VERIFIED') {
    throw 'REFUSED: halt evidence file does not contain HPS_HALT_VERIFIED.'
}
$ageMinutes = ((Get-Date) - (Get-Item -LiteralPath $evidence).LastWriteTime).TotalMinutes
if ($ageMinutes -gt $MaxEvidenceAgeMinutes) {
    throw ("REFUSED: halt evidence is {0:n1} minutes old (limit $MaxEvidenceAgeMinutes). " -f $ageMinutes) +
          'Rerun halt_and_verify_hps.ps1 immediately before programming.'
}
# Consume the evidence: one verified halt authorizes exactly one SOF program.
Remove-Item -LiteralPath $evidence -Force

# --- ARTIFACT IDENTITY GATE --------------------------------------------
$sofHash = (Get-FileHash -LiteralPath $sof -Algorithm SHA256).Hash
$binHash = (Get-FileHash -LiteralPath $bin -Algorithm SHA256).Hash
if ($sofHash -ne $ExpectedSofSha256) {
    throw "SOF hash mismatch: expected=$ExpectedSofSha256 actual=$sofHash"
}
if ($binHash -ne $ExpectedBinSha256) {
    throw "stage0 hash mismatch: expected=$ExpectedBinSha256 actual=$binHash"
}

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

& $quartusPgm -c 1 -m JTAG -o "p;$sof@2"
if ($LASTEXITCODE -ne 0) { throw "SOF programming failed: $LASTEXITCODE" }

$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
& $openOcd -f $cfg
if ($LASTEXITCODE -ne 0) { throw "GPU gate JTAG test failed: $LASTEXITCODE" }

"GPU_GATE_REMOTE_RUN_PASS sof_sha256=$sofHash bin_sha256=$binHash"
