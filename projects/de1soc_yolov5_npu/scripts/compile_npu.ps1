param([string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus')
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'run_rtl_test.ps1')
& (Join-Path $PSScriptRoot 'regen_npu_system.ps1') -QuartusRoot $QuartusRoot
Push-Location (Join-Path $projectRoot 'hardware\quartus')
try {
    & (Join-Path $QuartusRoot 'bin64\quartus_sh.exe') '--flow' 'compile' 'npu'
    if ($LASTEXITCODE -ne 0) { throw "Quartus compile failed: $LASTEXITCODE" }
} finally { Pop-Location }
