[CmdletBinding()]
param(
    [string]$QuartusRoot = $env:QUARTUS_ROOTDIR,
    [switch]$ReportsOnly
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$quartusProject = Join-Path $projectRoot 'quartus'

if ([string]::IsNullOrWhiteSpace($QuartusRoot)) {
    throw 'QuartusRoot or QUARTUS_ROOTDIR must name one Quartus installation.'
}

$quartusShell = Join-Path $QuartusRoot 'bin64\quartus_sh.exe'
if (-not (Test-Path -LiteralPath $quartusShell)) {
    throw "quartus_sh.exe not found: $quartusShell"
}

Push-Location $quartusProject
try {
    if (-not $ReportsOnly) {
        & $quartusShell --version
        if ($LASTEXITCODE -ne 0) { throw "Quartus version probe failed: $LASTEXITCODE" }

        & $quartusShell --flow compile doomgpu_rtl_smoke -c doomgpu_rtl_smoke
        if ($LASTEXITCODE -ne 0) { throw "Quartus compile failed: $LASTEXITCODE" }
    }

    $summary = Join-Path $projectRoot 'build\rtl_smoke\doomgpu_rtl_smoke.sta.summary'
    if (-not (Test-Path -LiteralPath $summary)) {
        throw "Timing summary was not generated: $summary"
    }

    $reportRoot = Join-Path $projectRoot 'build\rtl_smoke'
    $mapReport = Join-Path $reportRoot 'doomgpu_rtl_smoke.map.rpt'
    $fitReport = Join-Path $reportRoot 'doomgpu_rtl_smoke.fit.rpt'
    $staReport = Join-Path $reportRoot 'doomgpu_rtl_smoke.sta.rpt'
    $asmReport = Join-Path $reportRoot 'doomgpu_rtl_smoke.asm.rpt'
    foreach ($report in @($mapReport, $fitReport, $staReport, $asmReport)) {
        if (-not (Test-Path -LiteralPath $report)) {
            throw "Required Quartus report was not generated: $report"
        }
    }

    $reports = @(Get-Content -Raw -LiteralPath `
        $mapReport, $fitReport, $staReport, $asmReport) -join "`n"
    if ($reports -match 'Critical Warning') {
        throw 'Quartus reports contain a Critical Warning.'
    }
    if ($reports -match 'Warning \(15714\)') {
        throw 'Quartus reports contain incomplete I/O assignments.'
    }
    if ($reports -notmatch 'Design is fully constrained for setup requirements' -or
        $reports -notmatch 'Design is fully constrained for hold requirements') {
        throw 'Timing Analyzer did not report a fully constrained design.'
    }

    $allowedWarningCodes = @('276020', '292013')
    $warningCodes = [regex]::Matches($reports, 'Warning \((\d+)\)') |
        ForEach-Object { $_.Groups[1].Value } |
        Sort-Object -Unique
    $unexpectedWarningCodes = @($warningCodes | Where-Object {
        $_ -notin $allowedWarningCodes
    })
    if ($unexpectedWarningCodes.Count -ne 0) {
        throw "Unexpected Quartus warning code(s): $($unexpectedWarningCodes -join ', ')"
    }

    Get-Content -LiteralPath $summary
    Write-Host 'DOOMGPU_RTL_SMOKE_PASS'
} finally {
    Pop-Location
}
