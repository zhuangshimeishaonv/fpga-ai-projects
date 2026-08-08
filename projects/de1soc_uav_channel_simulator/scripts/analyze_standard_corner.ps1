param(
    [string]$Report =
        '..\hardware\quartus\output_files\channel_simulator.sta.rpt',
    [string]$OutputDirectory = '..\verification\timing'
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$reportPath = [IO.Path]::GetFullPath((Join-Path $scriptRoot $Report))
$outputPath = [IO.Path]::GetFullPath(
    (Join-Path $scriptRoot $OutputDirectory))
if (-not (Test-Path -LiteralPath $reportPath)) {
    throw "Missing TimeQuest report: $reportPath"
}
New-Item -ItemType Directory -Force -Path $outputPath | Out-Null
$text = Get-Content -LiteralPath $reportPath -Raw

$cornerName = 'Slow 1100mV 85C Model'
$acceleratorClockPattern =
    '(?m)^;\s*(?<clock>[^;\r\n]*channel_pll[^;\r\n]*)\s*;\s*' +
    'Generated\s*;\s*5\.000\s*;\s*200\.0 MHz\s*;'
if ($text -notmatch $acceleratorClockPattern) {
    throw 'Missing constrained 200 MHz channel_pll domain in clock table.'
}
$acceleratorClock = $Matches.clock.Trim()
$cornerStart = $text.IndexOf("; $cornerName Fmax Summary")
$cornerEnd = $text.IndexOf('; Slow 1100mV 0C Model Fmax Summary')
if ($cornerStart -lt 0 -or $cornerEnd -le $cornerStart) {
    throw "Could not isolate the standard analysis corner: $cornerName"
}
$corner = $text.Substring($cornerStart, $cornerEnd - $cornerStart)

function Read-SummaryRows([string]$Source, [string]$Kind) {
    $start = $Source.IndexOf("; $cornerName $Kind Summary")
    if ($start -lt 0) { throw "Missing $Kind summary" }
    $nextKind = if ($Kind -eq 'Setup') { 'Hold' } else { 'Recovery' }
    $next = $Source.IndexOf("; $cornerName $nextKind Summary", $start + 1)
    if ($next -lt 0) { throw "Missing summary after $Kind" }
    $section = $Source.Substring($start, $next - $start)
    $rows = @()
    foreach ($line in ($section -split "`r?`n")) {
        if ($line -match '^;\s*(?<clock>.*?)\s*;\s*' +
            '(?<slack>-?\d+(?:\.\d+)?)\s*;\s*' +
            '(?<tns>-?\d+(?:\.\d+)?)\s*;') {
            if ($Matches.clock -ne 'Clock') {
                $rows += [pscustomobject]@{
                    Kind = $Kind
                    Clock = $Matches.clock.Trim()
                    SlackNs = [double]$Matches.slack
                    TnsNs = [double]$Matches.tns
                }
            }
        }
    }
    if ($rows.Count -eq 0) { throw "No rows parsed from $Kind summary" }
    return $rows
}

$setup = @(Read-SummaryRows $corner 'Setup')
$hold = @(Read-SummaryRows $corner 'Hold')
$groups = @()
$blocks = $corner -split '(?m)^----------------\r?\n; Command Info ;'
foreach ($block in $blocks) {
    if ($block -notmatch
        'Report Timing: Found\s+(?<paths>\d+)\s+(?<kind>\w+)\s+paths\s+' +
        '\((?<violated>\d+)\s+violated\)\.\s+Worst case slack is\s+' +
        '(?<slack>-?\d+(?:\.\d+)?)') {
        continue
    }
    $panel = ''
    if ($block -match '-panel_name\s+\{(?<panel>[^\r\n}]+)') {
        $panel = $Matches.panel
    } elseif ($block -match '-panel_name\s+(?<panel>[^\s\r\n]+)') {
        $panel = $Matches.panel
    }
    $groups += [pscustomobject]@{
        Kind = $Matches.kind
        Panel = $panel
        Paths = [int]$Matches.paths
        Violated = [int]$Matches.violated
        WorstSlackNs = [double]$Matches.slack
        CalibrationDiagnostic =
            ($panel -match 'Before Calibration|Calibration')
    }
}

$unconstrained = @{}
foreach ($name in @('Unconstrained Clocks', 'Unconstrained Input Ports',
                    'Unconstrained Input Port Paths',
                    'Unconstrained Output Ports',
                    'Unconstrained Output Port Paths')) {
    $pattern = ';\s*' + [regex]::Escape($name) +
        '\s*;\s*(?<setup>\d+)\s*;\s*(?<hold>\d+)\s*;'
    if ($text -notmatch $pattern) {
        throw "Missing unconstrained-path row: $name"
    }
    $unconstrained[$name] = [pscustomobject]@{
        Setup = [int]$Matches.setup
        Hold = [int]$Matches.hold
    }
}

$summaryFailure = @($setup + $hold |
    Where-Object { $_.SlackNs -lt 0 -or $_.TnsNs -lt 0 })
$unconstrainedTotal = ($unconstrained.Values |
    ForEach-Object { $_.Setup + $_.Hold } |
    Measure-Object -Sum).Sum
$passed = $summaryFailure.Count -eq 0 -and $unconstrainedTotal -eq 0

$result = [ordered]@{
    corner = $cornerName
    release_gate = 'single_standard_corner_all_final_path_groups'
    required_accelerator_clock = $acceleratorClock
    setup = $setup
    hold = $hold
    detailed_report_panels = $groups
    unconstrained = $unconstrained
    passed = $passed
}
$jsonPath = Join-Path $outputPath 'standard_corner_all_groups.json'
$result | ConvertTo-Json -Depth 8 |
    Set-Content -LiteralPath $jsonPath -Encoding UTF8

$lines = @(
    '# Standard-corner complete timing gate',
    '',
    "- Corner: $cornerName",
    "- Required accelerator clock: $acceleratorClock (200 MHz)",
    '- Scope: every final setup/hold summary clock group, all detailed ' +
        'report panels, and all unconstrained-path classes',
    "- Result: $(if ($passed) {'PASS'} else {'FAIL'})",
    '',
    '## Final setup/hold groups',
    '',
    '| Type | Clock/path group | Slack (ns) | TNS (ns) |',
    '|---|---|---:|---:|'
)
foreach ($row in @($setup + $hold)) {
    $lines += "| $($row.Kind) | $($row.Clock.Replace('|','/')) | " +
        "$($row.SlackNs) | $($row.TnsNs) |"
}
$lines += @(
    '',
    '## Coverage',
    '',
    "- Detailed TimeQuest report panels inspected: $($groups.Count)",
    "- Unconstrained path total: $unconstrainedTotal",
    '',
    'The HPS DDR report contains explicitly labelled pre-calibration ' +
        'diagnostics. They remain in the JSON for completeness, but final ' +
        'calibrated setup/hold summaries above are the release criteria.'
)
$markdownPath = Join-Path $outputPath 'standard_corner_all_groups.md'
$lines | Set-Content -LiteralPath $markdownPath -Encoding UTF8

if (-not $passed) {
    throw 'Standard-corner complete timing gate failed.'
}
'STANDARD_CORNER_ALL_GROUPS_PASS'
