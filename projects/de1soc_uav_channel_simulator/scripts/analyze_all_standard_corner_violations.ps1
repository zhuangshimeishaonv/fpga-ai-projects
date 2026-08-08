param(
    [string]$ProjectRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'
$timingDir = Join-Path $ProjectRoot 'verification\timing'
$setupFile = Join-Path $timingDir 'standard_corner_all_setup_violations.tsv'
$holdFile = Join-Path $timingDir 'standard_corner_all_hold_violations.tsv'
$outputFile = Join-Path $timingDir 'standard_corner_all_violations_grouped.md'

foreach ($required in @($setupFile, $holdFile)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing all-path TimeQuest export: $required"
    }
}

function Get-ModuleClass([string]$node) {
    if ($node -match 'channel_adc_ad7928:adc') { return 'AD7928' }
    if ($node -match 'channel_parallel_convolver:convolver') {
        return 'Convolver'
    }
    if ($node -match 'channel_accelerator:accelerator') {
        return 'Accelerator'
    }
    if ($node -match 'channel_model_engine:model') { return 'ModelEngine' }
    if ($node -match 'channel_model_pipeline:model_pipeline') {
        return 'ModelPipeline'
    }
    if ($node -match 'channel_vga_display:vga') { return 'VGA' }
    if ($node -match 'mm_interconnect') { return 'Interconnect' }
    if ($node -match 'channel_system_hps:hps') { return 'HPS' }
    return 'Other'
}

function Get-SignalClass([string]$node) {
    $leaf = ($node -split '\|')[-1]
    $leaf = $leaf -replace '~DUPLICATE(?:_\d+)?', '~DUPLICATE'
    $leaf = $leaf -replace '\[\d+\]', '[*]'
    $leaf = $leaf -replace '_reg\d*$', '_reg'
    return $leaf
}

function Read-Paths([string]$path, [string]$type) {
    $rows = @(Import-Csv -LiteralPath $path -Delimiter "`t")
    foreach ($row in $rows) {
        [pscustomobject]@{
            Type = $type
            Slack = [double]$row.slack_ns
            DataDelay = [double]$row.data_delay_ns
            LogicLevels = [int]$row.logic_levels
            FromClock = $row.from_clock
            ToClock = $row.to_clock
            FromNode = $row.from_node
            ToNode = $row.to_node
            FromModule = Get-ModuleClass $row.from_node
            ToModule = Get-ModuleClass $row.to_node
            ToSignal = Get-SignalClass $row.to_node
        }
    }
}

$all = @(
    Read-Paths $setupFile 'Setup'
    Read-Paths $holdFile 'Hold'
)

$groups = @(
    $all |
        Group-Object Type, FromModule, ToModule, ToSignal |
        ForEach-Object {
            $members = @($_.Group)
            [pscustomobject]@{
                Type = $members[0].Type
                From = $members[0].FromModule
                To = $members[0].ToModule
                Signal = $members[0].ToSignal
                Count = $members.Count
                Worst = ($members | Measure-Object Slack -Minimum).Minimum
                Best = ($members | Measure-Object Slack -Maximum).Maximum
                MaxDelay = ($members |
                    Measure-Object DataDelay -Maximum).Maximum
                MaxLevels = ($members |
                    Measure-Object LogicLevels -Maximum).Maximum
            }
        } |
        Sort-Object Type, @{Expression='Worst'; Ascending=$true},
            @{Expression='Count'; Descending=$true}
)

$setup = @($all | Where-Object Type -eq 'Setup')
$hold = @($all | Where-Object Type -eq 'Hold')
$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add('# Standard-corner all violating paths')
$lines.Add('')
$lines.Add('- Corner: Slow 1100mV 0C Model')
$lines.Add('- Selection: `less_than_slack 0`, `npaths 1000000`, `nworst 1` (one worst path for every violating endpoint; hard failure if the ceiling is reached)')
$lines.Add("- Setup violations: $($setup.Count)")
$lines.Add("- Hold violations: $($hold.Count)")
$lines.Add("- Structural groups: $($groups.Count)")
$lines.Add('')
$lines.Add('| Type | From block | To block | Endpoint class | Paths | Worst (ns) | Best (ns) | Max data delay (ns) | Max levels |')
$lines.Add('|---|---|---|---|---:|---:|---:|---:|---:|')
foreach ($group in $groups) {
    $signal = $group.Signal -replace '\|', '\|'
    $lines.Add((
        '| {0} | {1} | {2} | `{3}` | {4} | {5:F3} | {6:F3} | {7:F3} | {8} |' -f
        $group.Type, $group.From, $group.To, $signal, $group.Count,
        $group.Worst, $group.Best, $group.MaxDelay, $group.MaxLevels
    ))
}
$lines.Add('')
$lines.Add('This file is generated from every violating path, not a top-N sample.')
Set-Content -LiteralPath $outputFile -Value $lines -Encoding UTF8

[pscustomobject]@{
    Corner = 'Slow 1100mV 0C Model'
    SetupViolations = $setup.Count
    HoldViolations = $hold.Count
    StructuralGroups = $groups.Count
    Report = $outputFile
}
