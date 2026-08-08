param([string]$ModelSimRoot = 'E:\modeltest\win64')

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$generated = Join-Path $projectRoot 'hardware\channel_system\generated\synthesis\submodules'
$work = Join-Path $projectRoot 'sim\modelsim_fp_pipeline_work'
$simLib = 'E:\intelFPGA_lite\25.1\quartus\eda\sim_lib'
New-Item -ItemType Directory -Force -Path $work | Out-Null

$vlib = Join-Path $ModelSimRoot 'vlib.exe'
$vmap = Join-Path $ModelSimRoot 'vmap.exe'
$vcom = Join-Path $ModelSimRoot 'vcom.exe'
$vlog = Join-Path $ModelSimRoot 'vlog.exe'
$vsim = Join-Path $ModelSimRoot 'vsim.exe'

Push-Location $generated
try {
    if (-not (Test-Path (Join-Path $work '_info'))) {
        & $vlib $work
        if ($LASTEXITCODE -ne 0) { throw "vlib failed: $LASTEXITCODE" }
    }
    & $vmap work $work
    if ($LASTEXITCODE -ne 0) { throw "vmap failed: $LASTEXITCODE" }
    foreach ($library in @('lpm', 'altera_mf', 'altera_lnsim')) {
        $libraryPath = Join-Path (Split-Path $work -Parent) `
            "modelsim_fp_pipeline_${library}"
        if (-not (Test-Path (Join-Path $libraryPath '_info'))) {
            & $vlib $libraryPath
            if ($LASTEXITCODE -ne 0) {
                throw "vlib failed for ${library}: $LASTEXITCODE"
            }
        }
        & $vmap $library $libraryPath
        if ($LASTEXITCODE -ne 0) { throw "vmap failed for ${library}" }
    }
    & $vcom -2008 -work lpm (Join-Path $simLib '220pack.vhd') `
        (Join-Path $simLib '220model.vhd')
    if ($LASTEXITCODE -ne 0) { throw "lpm compile failed: $LASTEXITCODE" }
    & $vcom -2008 -work altera_mf `
        (Join-Path $simLib 'altera_mf_components.vhd') `
        (Join-Path $simLib 'altera_mf.vhd')
    if ($LASTEXITCODE -ne 0) { throw "altera_mf compile failed: $LASTEXITCODE" }
    & $vcom -2008 -work altera_lnsim `
        (Join-Path $simLib 'altera_lnsim_components.vhd')
    if ($LASTEXITCODE -ne 0) { throw "altera_lnsim package failed: $LASTEXITCODE" }
    & $vlog -sv -work altera_lnsim (Join-Path $simLib 'altera_lnsim.sv')
    if ($LASTEXITCODE -ne 0) { throw "altera_lnsim model failed: $LASTEXITCODE" }
    foreach ($source in @(
        'dspba_library_package.vhd',
        'dspba_library.vhd',
        'channel_system_fp_mul.vhd',
        'channel_system_fp_add.vhd',
        'channel_system_fp_div.vhd')) {
        & $vcom -2008 -work work (Join-Path $generated $source)
        if ($LASTEXITCODE -ne 0) { throw "vcom failed for ${source}: $LASTEXITCODE" }
    }
    & $vlog -sv -work work `
        (Join-Path $projectRoot 'hardware\ip\channel_model_pipeline\channel_model_pipeline.sv') `
        (Join-Path $projectRoot 'sim\tb_channel_model_pipeline.sv')
    if ($LASTEXITCODE -ne 0) { throw "vlog failed: $LASTEXITCODE" }
    & $vsim -c -t 1ps work.tb_channel_model_pipeline `
        -do 'run -all; quit -f'
    if ($LASTEXITCODE -ne 0) { throw "vsim failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}
