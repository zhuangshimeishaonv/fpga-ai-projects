param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_yolov5_npu',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedSofSha256,
    [Parameter(Mandatory=$true)][string]$ExpectedElfSha256
)
$ErrorActionPreference = 'Stop'
$sof = Join-Path $DeployDir 'yolov5_npu.sof'
$elf = Join-Path $DeployDir 'npu-selftest.elf'
$cfg = Join-Path $DeployDir 'jtag_run_npu_selftest.cfg'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'
foreach ($file in @($sof, $elf, $cfg, $evidence)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing: $file" }
}
if ((Get-Content -Raw $evidence) -notmatch 'HPS_HALT_VERIFIED') {
    throw 'Invalid CPU halt evidence.'
}
if (((Get-Date) - (Get-Item $evidence).LastWriteTime).TotalMinutes -gt 15) {
    throw 'CPU halt evidence expired.'
}
$sofHash = (Get-FileHash -Algorithm SHA256 $sof).Hash
$elfHash = (Get-FileHash -Algorithm SHA256 $elf).Hash
if ($sofHash -ne $ExpectedSofSha256) { throw "SOF hash mismatch: $sofHash" }
if ($elfHash -ne $ExpectedElfSha256) { throw "ELF hash mismatch: $elfHash" }
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$chain = (& $jtagConfig 2>&1 | Out-String)
$jtagExit = $LASTEXITCODE
$ErrorActionPreference = $saved
if ($jtagExit -ne 0 -or $chain -notmatch '4BA00477' -or
        $chain -notmatch '02D120DD') { throw 'DE1-SoC JTAG chain mismatch.' }

Remove-Item -LiteralPath $evidence -Force
& (Join-Path $QuartusRoot 'bin64\quartus_pgm.exe') -c 1 -m JTAG -o "p;$sof@2"
if ($LASTEXITCODE -ne 0) { throw 'Volatile SOF programming failed.' }

# FPGA reconfiguration can leave a stale Cortex-A9 debug instruction transfer.
# The read-ID operation with BootROM watchpoint reset is non-destructive and
# returns CPU0 to a clean, halted context before OpenOCD loads OCRAM.
& (Join-Path $QuartusRoot 'bin64\quartus_hps.exe') -c 1 --boot=2 -o I
if ($LASTEXITCODE -ne 0) { throw 'BootROM warm-reset/halt failed.' }
$env:DE1SOC_NPU_DEPLOY_DIR = $DeployDir.Replace('\','/')
& (Join-Path $QuartusRoot 'bin64\openocd.exe') -f $cfg
if ($LASTEXITCODE -ne 0) { throw 'ARM-to-NPU hardware self-test failed.' }
"NPU_PROGRAM_AND_TEST_PASS sof_sha256=$sofHash elf_sha256=$elfHash"
