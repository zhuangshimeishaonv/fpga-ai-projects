$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$handoff = Join-Path $root 'hardware\quartus\hps_isw_handoff\yolov5_display_system_hps'
$generated = Join-Path $root 'software\ddr_init\generated'
$qts = Join-Path $root 'software\ddr_init\qts'
$iswgen = 'E:\intelFPGA\20.1\embedded\ip\altera\preloader\scripts\iswgen.py'
$vendor = 'E:\FPGA_Projects\de1soc_game_console\official_sources\u-boot-socfpga-ACDS20.1STD'
$filter = Join-Path $vendor 'arch\arm\mach-socfpga\qts-filter.sh'

foreach ($path in @($handoff, $iswgen, $filter)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing input: $path" }
}
New-Item -ItemType Directory -Force -Path $generated,$qts | Out-Null
Get-ChildItem -LiteralPath $generated -Force -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force

& python $iswgen --input-dir $handoff --output-dir $generated
if ($LASTEXITCODE -ne 0) { throw "iswgen failed: $LASTEXITCODE" }

# Quartus 25.1 exposes h2f_user1_clk at 100 MHz in Platform Designer and in
# the generated HDL, but its Cyclone V HPS ISW handoff leaves the peripheral
# PLL S2FUSER1 counter at the disabled/default value 511.  The peripheral PLL
# VCO is 1 GHz, and the Gen5 counter divides by CNT+1, so 100 MHz requires 9.
# Patch the generated handoff before qts-filter consumes it.  Exact matching
# makes a future generator change fail loudly instead of silently producing
# a non-video 0.488 MHz VGA clock after the scanout's divide-by-four.
$pllGenerated = Join-Path $generated 'pll_config.h'
$pllText = Get-Content -LiteralPath $pllGenerated -Raw
$oldUser1 = '#define CONFIG_HPS_PERPLLGRP_S2FUSER1CLK_CNT (511)'
$newUser1 = '#define CONFIG_HPS_PERPLLGRP_S2FUSER1CLK_CNT (9)'
$oldCount = [regex]::Matches($pllText, [regex]::Escape($oldUser1)).Count
$newCount = [regex]::Matches($pllText, [regex]::Escape($newUser1)).Count
if ($oldCount -eq 1 -and $newCount -eq 0) {
    $pllText = $pllText.Replace($oldUser1, $newUser1)
    Set-Content -LiteralPath $pllGenerated -Value $pllText -NoNewline
} elseif (-not ($oldCount -eq 0 -and $newCount -eq 1)) {
    throw 'Expected exactly one default or corrected S2FUSER1 clock counter'
}

$filterWsl = '/mnt/e/FPGA_Projects/de1soc_game_console/official_sources/' +
    'u-boot-socfpga-ACDS20.1STD/arch/arm/mach-socfpga/qts-filter.sh'
$quartusWsl = '/mnt/e/FPGA_Projects/de1soc_yolov5_display/hardware/quartus'
$generatedWsl = '/mnt/e/FPGA_Projects/de1soc_yolov5_display/software/ddr_init'
$qtsWsl = '/mnt/e/FPGA_Projects/de1soc_yolov5_display/software/ddr_init/qts'
$command = "sed 's/\r$//' $filterWsl | sh -s -- cyclone5 " +
    "$quartusWsl $generatedWsl $qtsWsl"
& wsl bash -lc $command
if ($LASTEXITCODE -ne 0) { throw "qts-filter failed: $LASTEXITCODE" }

foreach ($name in @('iocsr_config.h','pinmux_config.h','pll_config.h',
                     'sdram_config.h')) {
    if (-not (Test-Path -LiteralPath (Join-Path $qts $name))) {
        throw "Missing generated QTS header: $name"
    }
}
if ((Select-String -LiteralPath (Join-Path $qts 'pll_config.h') `
        -SimpleMatch 'CONFIG_HPS_PERPLLGRP_S2FUSER1CLK_CNT 9').Count -ne 1) {
    throw 'S2FUSER1 100 MHz handoff gate failed'
}
'DDR_INIT_HANDOFF_GENERATE_PASS'
'DDR_INIT_S2FUSER1_100MHZ_GATE_PASS'
Get-FileHash (Join-Path $qts '*.h') -Algorithm SHA256
