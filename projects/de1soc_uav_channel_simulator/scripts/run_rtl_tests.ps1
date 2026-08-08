param(
    [string]$WslDistribution = "",
    [switch]$LongThroughput
)

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
$rtl = (Join-Path $projectRoot "hardware/rtl/channel_parallel_convolver.sv")
$tb = (Join-Path $projectRoot "sim/tb_channel_parallel_convolver.sv")
$out = (Join-Path $projectRoot "sim/tb_channel_parallel_convolver.vvp")

function Convert-ToWslPath([string]$path) {
    $full = [IO.Path]::GetFullPath($path)
    $drive = $full.Substring(0, 1).ToLowerInvariant()
    return "/mnt/$drive/" + $full.Substring(3).Replace('\', '/')
}

$argsPrefix = @()
if ($WslDistribution) {
    $argsPrefix = @("-d", $WslDistribution)
}

$rtlWsl = Convert-ToWslPath $rtl
$tbWsl = Convert-ToWslPath $tb
$outWsl = Convert-ToWslPath $out

& wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_parallel_convolver `
    -o $outWsl $rtlWsl $tbWsl
if ($LASTEXITCODE -ne 0) {
    throw "Icarus compile failed with exit code $LASTEXITCODE"
}

& wsl @argsPrefix vvp $outWsl
if ($LASTEXITCODE -ne 0) {
    throw "RTL regression failed with exit code $LASTEXITCODE"
}

$adcRtl = Convert-ToWslPath (Join-Path $projectRoot `
    "hardware/ip/channel_adc_ad7928/channel_adc_ad7928.sv")
$adcTb = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_adc_ad7928.sv")
$adcOut = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_adc_ad7928.vvp")

& wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_adc_ad7928 `
    -o $adcOut $adcRtl $adcTb
if ($LASTEXITCODE -ne 0) {
    throw "AD7928 test compile failed with exit code $LASTEXITCODE"
}
& wsl @argsPrefix vvp $adcOut
if ($LASTEXITCODE -ne 0) {
    throw "AD7928 regression failed with exit code $LASTEXITCODE"
}

$modelRtl = Convert-ToWslPath (Join-Path $projectRoot `
    "hardware/ip/channel_model_engine/channel_model_engine.sv")
$modelTb = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_model_engine.sv")
$modelOut = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_model_engine.vvp")

& wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_model_engine `
    -o $modelOut $modelRtl $modelTb
if ($LASTEXITCODE -ne 0) {
    throw "Model-engine test compile failed with exit code $LASTEXITCODE"
}
& wsl @argsPrefix vvp $modelOut
if ($LASTEXITCODE -ne 0) {
    throw "Model-engine regression failed with exit code $LASTEXITCODE"
}

$acceleratorRtl = Convert-ToWslPath (Join-Path $projectRoot `
    "hardware/ip/channel_accelerator/channel_accelerator.sv")
$acceleratorTb = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_accelerator_dma.sv")
$acceleratorOut = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_accelerator_dma.vvp")

& wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_accelerator_dma `
    -o $acceleratorOut $rtlWsl $acceleratorRtl $acceleratorTb
if ($LASTEXITCODE -ne 0) {
    throw "DMA accelerator test compile failed with exit code $LASTEXITCODE"
}
& wsl @argsPrefix vvp $acceleratorOut
if ($LASTEXITCODE -ne 0) {
    throw "DMA accelerator regression failed with exit code $LASTEXITCODE"
}

$displayRtl = Convert-ToWslPath (Join-Path $projectRoot `
    "hardware/ip/channel_display/channel_display.sv")
$scanoutRtl = Convert-ToWslPath (Join-Path $projectRoot `
    "hardware/rtl/channel_vga_scanout.sv")
$displayTb = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_display.sv")
$displayOut = Convert-ToWslPath (Join-Path $projectRoot `
    "sim/tb_channel_display.vvp")

& wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_display `
    -o $displayOut $scanoutRtl $displayRtl $displayTb
if ($LASTEXITCODE -ne 0) {
    throw "Display/button test compile failed with exit code $LASTEXITCODE"
}
& wsl @argsPrefix vvp $displayOut
if ($LASTEXITCODE -ne 0) {
    throw "Display/button regression failed with exit code $LASTEXITCODE"
}

# The precision pipeline instantiates Intel's generated VHDL floating-point
# operators.  Run it in the mixed-language simulator instead of Icarus.
& (Join-Path $PSScriptRoot "run_modelsim_fp_pipeline.ps1")
if ($LASTEXITCODE -ne 0) {
    throw "Floating-point model-pipeline regression failed with exit code $LASTEXITCODE"
}

if ($LongThroughput) {
    $longTb = Convert-ToWslPath (Join-Path $projectRoot `
        "sim/tb_channel_throughput.sv")
    $longOut = Convert-ToWslPath (Join-Path $projectRoot `
        "sim/tb_channel_throughput.vvp")
    & wsl @argsPrefix iverilog -g2012 -Wall -s tb_channel_throughput `
        -o $longOut $rtlWsl $longTb
    if ($LASTEXITCODE -ne 0) {
        throw "Long throughput test compile failed with exit code $LASTEXITCODE"
    }
    & wsl @argsPrefix vvp $longOut
    if ($LASTEXITCODE -ne 0) {
        throw "Long throughput regression failed with exit code $LASTEXITCODE"
    }
}
