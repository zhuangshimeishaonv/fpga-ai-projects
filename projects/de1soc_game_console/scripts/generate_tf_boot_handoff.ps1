$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$qsysDir = Join-Path $root 'hardware\gpu_system'
$qsysFile = Join-Path $qsysDir 'gpu_system.qsys'
$qsysOutput = Join-Path $qsysDir 'generated'
$customIp = Join-Path $root 'hardware\ip\voxel_gpu_shell'
$qsysGenerate = 'E:\intelFPGA_lite\25.1\quartus\sopc_builder\bin\qsys-generate.exe'
$generatedHps = Join-Path $qsysOutput 'synthesis\submodules\hps.pre.xml'
$handoffDir = Join-Path $root 'hardware\gpu_quartus\hps_isw_handoff\gpu_system_hps'
$handoffHps = Join-Path $handoffDir 'hps.xml'
$bsp = Join-Path $root 'software\generated_hps_init_tf_boot'
$generated = Join-Path $bsp 'generated'
$qts = Join-Path $root 'software\ddr_stage0\qts_tf_boot'
$iswgen = 'E:\intelFPGA\20.1\embedded\ip\altera\preloader\scripts\iswgen.py'
$filter = Join-Path $root `
    'official_sources\u-boot-socfpga-ACDS20.1STD\arch\arm\mach-socfpga\qts-filter.sh'

foreach ($path in @($qsysFile, $customIp, $qsysGenerate, $handoffDir, $iswgen, $filter)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing input: $path" }
}

& $qsysGenerate $qsysFile --synthesis=VERILOG --output-directory=$qsysOutput `
    --part=5CSEMA5F31C6 "--search-path=$customIp,`$"
if ($LASTEXITCODE -ne 0) { throw "qsys-generate failed: $LASTEXITCODE" }

$report = Get-Content -LiteralPath (Join-Path $qsysOutput 'gpu_system_generation.rpt') -Raw
if ($report -notmatch 'qsys-generate succeeded') {
    throw 'Platform Designer generation report does not contain success marker'
}

$hpsText = Get-Content -LiteralPath $generatedHps -Raw
foreach ($required in @(
    "<peripheral name='sdmmc' used='true'>",
    "CONFIG_HPS_SDMMC_BUSWIDTH' value='4'",
    "FLASHIO0' choice='SDIO_CMD' value='3'",
    "FLASHIO9' choice='SDIO_CLK' value='3'",
    "FLASHIO11' choice='SDIO_D3' value='3'",
    "<peripheral name='rgmii1' used='true'",
    "<peripheral name='usb1' used='true'"
)) {
    if ($hpsText -notmatch [regex]::Escape($required)) {
        throw "Generated HPS handoff gate failed: $required"
    }
}

# The DDR sequencer inputs in the handoff directory are unchanged by SDMMC
# pin-mux selection. Replace only the generated HPS configuration XML.
Copy-Item -LiteralPath $generatedHps -Destination $handoffHps -Force

New-Item -ItemType Directory -Force -Path $generated, $qts | Out-Null
Get-ChildItem -LiteralPath $generated -Force -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force
& python $iswgen --input-dir $handoffDir --output-dir $generated
if ($LASTEXITCODE -ne 0) { throw "iswgen failed: $LASTEXITCODE" }

$wslRoot = '/mnt/e/FPGA_Projects/de1soc_game_console'
$command = "cd $wslRoot && sed 's/\r$//' " +
    'official_sources/u-boot-socfpga-ACDS20.1STD/arch/arm/mach-socfpga/qts-filter.sh ' +
    '| sh -s -- cyclone5 hardware/gpu_quartus ' +
    'software/generated_hps_init_tf_boot software/ddr_stage0/qts_tf_boot'
& wsl.exe -d Quartus-Ubuntu-22.04 -- bash -lc $command
if ($LASTEXITCODE -ne 0) { throw "qts-filter failed: $LASTEXITCODE" }

$pinmux = Get-Content -LiteralPath (Join-Path $qts 'pinmux_config.h') -Raw
$pll = Get-Content -LiteralPath (Join-Path $qts 'pll_config.h') -Raw
foreach ($required in @(
    '3, /* FLASHIO0 */',
    '3, /* FLASHIO2 */',
    '3, /* FLASHIO3 */',
    '3, /* FLASHIO9 */',
    '3, /* FLASHIO10 */',
    '3, /* FLASHIO11 */',
    '2, /* MIXED1IO0 */',
    '2, /* MIXED1IO13 */',
    '2, /* EMACIO1 */',
    '2, /* EMACIO13 */'
)) {
    if ($pinmux -notmatch [regex]::Escape($required)) {
        throw "QTS pinmux gate failed: $required"
    }
}
foreach ($required in @(
    'CONFIG_HPS_PERPLLGRP_EMAC1CLK_CNT 3',
    'CONFIG_HPS_PERPLLGRP_PERNANDSDMMCCLK_CNT 4',
    'CONFIG_HPS_CLK_EMAC1_HZ 250000000',
    'CONFIG_HPS_CLK_SDMMC_HZ 200000000',
    'CONFIG_HPS_CLK_USBCLK_HZ 200000000'
)) {
    if ($pll -notmatch [regex]::Escape($required)) {
        throw "QTS clock gate failed: $required"
    }
}

'TF_BOOT_HANDOFF_GENERATE_PASS'
Get-ChildItem -LiteralPath $qts -File |
    Get-FileHash -Algorithm SHA256 |
    Select-Object Hash, Path
