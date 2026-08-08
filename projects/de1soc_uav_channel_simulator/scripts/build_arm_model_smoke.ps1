param(
    [string]$ToolchainBin =
        'E:\FPGA_Projects\FPGA_AI_PROJECTS_INDEX\projects\legacy_de1soc_doom_soc\build\soceds20.1\toolchain-gcc10\gcc-arm-none-eabi-10.3-2021.10\bin'
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$source = Join-Path $project 'software\channel_model_port'
$frozen = Join-Path $source 'vitis_source_frozen'
$output = Join-Path $source 'build'
$gcc = Join-Path $ToolchainBin 'arm-none-eabi-gcc.exe'
$objcopy = Join-Path $ToolchainBin 'arm-none-eabi-objcopy.exe'
$size = Join-Path $ToolchainBin 'arm-none-eabi-size.exe'

foreach ($path in @($gcc, $objcopy, $size)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing ARM tool: $path"
    }
}
New-Item -ItemType Directory -Force -Path $output | Out-Null

$common = @(
    '-std=gnu11',
    '-mcpu=cortex-a9',
    '-marm',
    '-mfpu=neon',
    '-mfloat-abi=softfp',
    '-O3',
    '-ffunction-sections',
    '-fdata-sections',
    '-fno-common',
    '-Wall',
    '-Wextra',
    '-Werror',
    '-Wno-unused-parameter',
    '-Wno-unused-function',
    '-Wno-unused-variable',
    '-Wno-unused-but-set-variable',
    '-Wno-return-type',
    '-I', (Join-Path $source 'compat'),
    '-I', $source,
    '-I', $frozen
)

$units = @(
    @{ Source = Join-Path $source 'model_start.S'; Object = 'model_start.o' },
    @{ Source = Join-Path $source 'model_smoke_main.c'; Object = 'model_smoke_main.o' },
    @{ Source = Join-Path $source 'uavground_port.c'; Object = 'uavground_port.o' },
    @{ Source = Join-Path $source 'de1soc_vitis_compat.c'; Object = 'de1soc_vitis_compat.o' },
    @{ Source = Join-Path $source 'random_streams_generated.c'; Object = 'random_streams_generated.o' },
    @{ Source = Join-Path $frozen 'P1.c'; Object = 'P1.o' }
)

$objects = @()
foreach ($unit in $units) {
    $object = Join-Path $output $unit.Object
    & $gcc @common -c $unit.Source -o $object
    if ($LASTEXITCODE -ne 0) {
        throw "Compile failed: $($unit.Source)"
    }
    $objects += $object
}

$elf = Join-Path $output 'arm_model_smoke.elf'
$binary = Join-Path $output 'arm_model_smoke.bin'
$map = Join-Path $output 'arm_model_smoke.map'

& $gcc `
    -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp `
    -nostartfiles `
    '-Wl,--gc-sections' `
    "-Wl,-Map,$map" `
    -T (Join-Path $source 'model_stage1.ld') `
    @objects `
    '-Wl,--start-group' -lm -lc -lgcc -lnosys '-Wl,--end-group' `
    -o $elf
if ($LASTEXITCODE -ne 0) {
    throw 'ARM model link failed.'
}

& $objcopy -O binary $elf $binary
if ($LASTEXITCODE -ne 0) {
    throw 'ARM model objcopy failed.'
}
& $size $elf

$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $binary).Hash
$bytes = (Get-Item -LiteralPath $binary).Length
"ARM_MODEL_BUILD_PASS bytes=$bytes sha256=$hash"
"ELF=$elf"
"BIN=$binary"
"MAP=$map"
