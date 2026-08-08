param(
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$quartusDir = Join-Path $projectRoot 'hardware\quartus'
$logDir = Join-Path $projectRoot 'logs'
$statusFile = Join-Path $logDir 'resume_compile.status'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Invoke-QuartusStage {
    param([string]$Executable, [string[]]$Arguments, [string]$Stage)
    Set-Content -LiteralPath $statusFile -Value "$Stage RUNNING $(Get-Date -Format o)"
    & (Join-Path $QuartusRoot "bin64\$Executable") @Arguments `
        *> (Join-Path $logDir "resume_$($Stage.ToLower()).log")
    if ($LASTEXITCODE -ne 0) {
        Set-Content -LiteralPath $statusFile `
            -Value "$Stage FAILED exit=$LASTEXITCODE $(Get-Date -Format o)"
        throw "$Stage failed with exit code $LASTEXITCODE"
    }
    Set-Content -LiteralPath $statusFile -Value "$Stage PASS $(Get-Date -Format o)"
}

Push-Location $quartusDir
try {
    Invoke-QuartusStage 'quartus_fit.exe' @(
        '--read_settings_files=on', '--write_settings_files=off',
        'channel_simulator', '-c', 'channel_simulator') 'FIT'
    Invoke-QuartusStage 'quartus_asm.exe' @(
        '--read_settings_files=on', '--write_settings_files=off',
        'channel_simulator', '-c', 'channel_simulator') 'ASM'
    Invoke-QuartusStage 'quartus_sta.exe' @(
        'channel_simulator', '-c', 'channel_simulator') 'STA'
    Set-Content -LiteralPath $statusFile -Value "COMPLETE PASS $(Get-Date -Format o)"
} catch {
    Add-Content -LiteralPath $statusFile -Value $_.Exception.Message
    exit 1
} finally {
    Pop-Location
}
