param(
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$quartusDir = Join-Path $projectRoot 'hardware\quartus'
$logDir = Join-Path $projectRoot 'logs'
$statusFile = Join-Path $logDir 'full_compile.status'
$logFile = Join-Path $logDir 'full_compile.log'
$generatedSubmodules = Join-Path $projectRoot `
    'hardware\channel_system\generated\synthesis\submodules'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

# Platform Designer copies custom components into its generated tree.  Refuse
# to compile a stale copy because Quartus consumes that copy, not necessarily
# the canonical source that was just edited.
$canonicalSources = @(
    Get-ChildItem (Join-Path $projectRoot 'hardware\rtl') -File |
        Where-Object { $_.Extension -in @('.sv', '.v') }
    Get-ChildItem (Join-Path $projectRoot 'hardware\ip') `
        -Recurse -File -Include '*.sv', '*.v'
)
foreach ($source in $canonicalSources) {
    $generated = Join-Path $generatedSubmodules $source.Name
    if (-not (Test-Path -LiteralPath $generated)) {
        continue
    }
    $sourceHash = (Get-FileHash -LiteralPath $source.FullName `
        -Algorithm SHA256).Hash
    $generatedHash = (Get-FileHash -LiteralPath $generated `
        -Algorithm SHA256).Hash
    if ($sourceHash -ne $generatedHash) {
        Set-Content -LiteralPath $statusFile -Value (
            "FULL_COMPILE FAILED stale Qsys copy: {0}; run " +
            "scripts\regen_channel_system.ps1" -f $source.Name)
        throw "Stale Platform Designer copy for $($source.FullName)"
    }
}

Set-Content -LiteralPath $statusFile `
    -Value "FULL_COMPILE RUNNING $(Get-Date -Format o)"
Push-Location $quartusDir
try {
    & (Join-Path $QuartusRoot 'bin64\quartus_sh.exe') '--flow' 'compile' `
        'channel_simulator' *> $logFile
    if ($LASTEXITCODE -ne 0) {
        Set-Content -LiteralPath $statusFile `
            -Value "FULL_COMPILE FAILED exit=$LASTEXITCODE $(Get-Date -Format o)"
        exit $LASTEXITCODE
    }
    Set-Content -LiteralPath $statusFile `
        -Value "FULL_COMPILE PASS $(Get-Date -Format o)"
} catch {
    Set-Content -LiteralPath $statusFile `
        -Value "FULL_COMPILE FAILED $($_.Exception.Message)"
    exit 1
} finally {
    Pop-Location
}
