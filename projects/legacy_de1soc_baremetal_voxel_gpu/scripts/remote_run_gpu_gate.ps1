# Two-phase orchestrator for the GPU gate (rewritten per manual 14.3 / ERR-052).
# Phase 1 halts CPU0 and records evidence; phase 2 refuses to program the SOF
# without that evidence. Never call quartus_pgm outside this flow.

param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_gpu_gate',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedSofSha256,
    [Parameter(Mandatory=$true)][string]$ExpectedBinSha256
)

$ErrorActionPreference = 'Stop'
$phase1 = Join-Path $DeployDir 'halt_and_verify_hps.ps1'
$phase2 = Join-Path $DeployDir 'program_sof_and_run_stage0.ps1'
foreach ($file in @($phase1, $phase2)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing required file: $file" }
}

& $phase1 -DeployDir $DeployDir -QuartusRoot $QuartusRoot
if ($LASTEXITCODE -ne 0) {
    throw 'Phase 1 (halt verification) failed; SOF was NOT programmed.'
}

& $phase2 -DeployDir $DeployDir -QuartusRoot $QuartusRoot `
    -ExpectedSofSha256 $ExpectedSofSha256 -ExpectedBinSha256 $ExpectedBinSha256
if ($LASTEXITCODE -ne 0) {
    throw 'Phase 2 (program + stage0 gate) failed.'
}
