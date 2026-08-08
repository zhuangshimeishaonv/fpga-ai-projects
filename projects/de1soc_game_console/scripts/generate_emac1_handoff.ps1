$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$handoff = Join-Path $root 'hardware\gpu_quartus\hps_isw_handoff\gpu_system_hps'
$bsp = Join-Path $root 'software\generated_hps_init_emac1'
$generated = Join-Path $bsp 'generated'
$qts = Join-Path $root 'software\ddr_stage0\qts_emac1_generated'
$iswgen = 'E:\intelFPGA\20.1\embedded\ip\altera\preloader\scripts\iswgen.py'
$filter = Join-Path $root `
    'official_sources\u-boot-socfpga-ACDS20.1STD\arch\arm\mach-socfpga\qts-filter.sh'

foreach ($path in @($handoff, $iswgen, $filter)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing input: $path" }
}
New-Item -ItemType Directory -Force -Path $generated, $qts | Out-Null

# The SoC EDS 20.1 wrapper silently succeeds even when its bundled Python lacks
# xml.dom.expatbuilder. Run the official generator with the installed system
# Python, then filter its output with the project-owned U-Boot 20.1 source.
# iswgen opens pll_config.h in append mode, so clear only this task-specific
# generated directory before each run to make regeneration deterministic.
Get-ChildItem -LiteralPath $generated -Force -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force
& python $iswgen --input-dir $handoff --output-dir $generated
if ($LASTEXITCODE -ne 0) { throw "iswgen failed: $LASTEXITCODE" }

$wslRoot = '/mnt/e/FPGA_Projects/de1soc_game_console'
$command = "cd $wslRoot && sed 's/\r$//' " +
    'official_sources/u-boot-socfpga-ACDS20.1STD/arch/arm/mach-socfpga/qts-filter.sh ' +
    '| sh -s -- cyclone5 hardware/gpu_quartus ' +
    'software/generated_hps_init_emac1 software/ddr_stage0/qts_emac1_generated'
& wsl bash -lc $command
if ($LASTEXITCODE -ne 0) { throw "qts-filter failed: $LASTEXITCODE" }

foreach ($name in @('iocsr_config.h', 'pinmux_config.h',
                     'pll_config.h', 'sdram_config.h')) {
    Copy-Item -LiteralPath (Join-Path $qts $name) `
        -Destination (Join-Path $root "software\ddr_stage0\qts_800\$name") -Force
}

$pinmux = Get-Content -LiteralPath (Join-Path $qts 'pinmux_config.h') -Raw
$pll = Get-Content -LiteralPath (Join-Path $qts 'pll_config.h') -Raw
if (($pinmux -notmatch '2, /\* MIXED1IO0 \*/') -or
    ($pinmux -notmatch '2, /\* MIXED1IO13 \*/') -or
    ($pinmux -notmatch '2, /\* EMACIO1 \*/') -or
    ($pinmux -notmatch '2, /\* EMACIO13 \*/') -or
    ($pll -notmatch 'CONFIG_HPS_PERPLLGRP_EMAC1CLK_CNT 3') -or
    ($pll -notmatch 'CONFIG_HPS_CLK_EMAC1_HZ 250000000')) {
    throw 'EMAC1/USB1 generated-content gate failed'
}

'EMAC1_USB1_HANDOFF_GENERATE_PASS'
Get-FileHash (Join-Path $qts '*.h') -Algorithm SHA256
