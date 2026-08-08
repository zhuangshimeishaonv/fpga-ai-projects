param(
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$quartusDir = Join-Path $projectRoot 'hardware\quartus'
$logDir = Join-Path $projectRoot 'logs'
$status = Join-Path $logDir 'fit_sta.status'
$log = Join-Path $logDir 'fit_sta.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
"FIT_STA RUNNING $([DateTimeOffset]::Now.ToString('o'))" |
    Set-Content -LiteralPath $status

try {
    Push-Location $quartusDir
    try {
        & (Join-Path $QuartusRoot 'bin64\quartus_fit.exe') `
            --read_settings_files=on --write_settings_files=off `
            channel_simulator *> $log
        if ($LASTEXITCODE -ne 0) { throw "quartus_fit exit $LASTEXITCODE" }
        & (Join-Path $QuartusRoot 'bin64\quartus_sta.exe') `
            channel_simulator *>> $log
        if ($LASTEXITCODE -ne 0) { throw "quartus_sta exit $LASTEXITCODE" }
        & (Join-Path $QuartusRoot 'bin64\quartus_asm.exe') `
            channel_simulator *>> $log
        if ($LASTEXITCODE -ne 0) { throw "quartus_asm exit $LASTEXITCODE" }
    } finally {
        Pop-Location
    }
    "FIT_STA PASS $([DateTimeOffset]::Now.ToString('o'))" |
        Set-Content -LiteralPath $status
} catch {
    "FIT_STA FAIL $([DateTimeOffset]::Now.ToString('o')) $($_.Exception.Message)" |
        Set-Content -LiteralPath $status
    throw
}
