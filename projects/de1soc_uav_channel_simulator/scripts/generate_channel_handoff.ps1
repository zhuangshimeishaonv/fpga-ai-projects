param(
    [string]$QuartusEdsRoot = 'E:\intelFPGA\20.1\embedded',
    [string]$VendorSourceRoot =
        'C:\Users\minga\Desktop\vps\de1soc_baremetal_voxel_gpu\official_sources\u-boot-socfpga-ACDS20.1STD'
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$handoff = Join-Path $projectRoot 'hardware\quartus\hps_isw_handoff\channel_system_hps'
$generatedRoot = Join-Path $projectRoot 'software\generated_hps_init'
$generated = Join-Path $generatedRoot 'generated'
$qts = Join-Path $projectRoot 'software\stage0\qts_generated'
$iswgen = Join-Path $QuartusEdsRoot 'ip\altera\preloader\scripts\iswgen.py'
$filter = Join-Path $VendorSourceRoot 'arch\arm\mach-socfpga\qts-filter.sh'

foreach ($path in @($handoff, $iswgen, $filter)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing handoff input: $path"
    }
}

New-Item -ItemType Directory -Force -Path $generated, $qts | Out-Null
Get-ChildItem -LiteralPath $generated -Force -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force

& python $iswgen --input-dir $handoff --output-dir $generated
if ($LASTEXITCODE -ne 0) {
    throw "iswgen failed: $LASTEXITCODE"
}

function Convert-ToWslPath([string]$Path) {
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    $drive = $resolved.Substring(0, 1).ToLowerInvariant()
    $tail = $resolved.Substring(2).Replace('\', '/')
    return "/mnt/$drive$tail"
}

$wslProject = Convert-ToWslPath $projectRoot
$wslFilter = Convert-ToWslPath $filter
$command = "cd '$wslProject' && sed 's/\r$//' '$wslFilter' | " +
    "sh -s -- cyclone5 hardware/quartus software/generated_hps_init " +
    'software/stage0/qts_generated'
& wsl bash -lc $command
if ($LASTEXITCODE -ne 0) {
    throw "qts-filter failed: $LASTEXITCODE"
}

$required = @('iocsr_config.h', 'pinmux_config.h',
              'pll_config.h', 'sdram_config.h')
foreach ($name in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $qts $name))) {
        throw "Missing generated QTS header: $name"
    }
}

$pinmux = Get-Content -LiteralPath (Join-Path $qts 'pinmux_config.h') -Raw
$pll = Get-Content -LiteralPath (Join-Path $qts 'pll_config.h') -Raw
if (($pinmux -notmatch '2, /\* MIXED1IO0 \*/') -or
    ($pinmux -notmatch '2, /\* MIXED1IO13 \*/') -or
    ($pll -notmatch 'CONFIG_HPS_PERPLLGRP_EMAC1CLK_CNT 3') -or
    ($pll -notmatch 'CONFIG_HPS_CLK_EMAC1_HZ 250000000')) {
    throw 'Generated HPS handoff failed the EMAC1 configuration gate.'
}

Write-Output 'CHANNEL_HANDOFF_GENERATE_PASS'
Get-FileHash (Join-Path $qts '*.h') -Algorithm SHA256
