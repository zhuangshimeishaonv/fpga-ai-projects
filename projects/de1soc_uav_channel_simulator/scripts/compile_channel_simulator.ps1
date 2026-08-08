param(
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus'
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$quartusSh = Join-Path $QuartusRoot 'bin64\quartus_sh.exe'
& (Join-Path $PSScriptRoot 'regen_channel_system.ps1') -QuartusRoot $QuartusRoot
Push-Location (Join-Path $projectRoot 'hardware\quartus')
try {
    & $quartusSh '--flow' 'compile' 'channel_simulator'
    if ($LASTEXITCODE -ne 0) { throw "Quartus compile failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}
