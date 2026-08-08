[CmdletBinding()]
param(
    [string]$ModelSimRoot = $env:DOOMGPU_MODELSIM_ROOT,
    [string]$BuildDir = $env:DOOMGPU_SIM_BUILD_DIR
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

if ([string]::IsNullOrWhiteSpace($ModelSimRoot)) {
    throw 'ModelSimRoot or DOOMGPU_MODELSIM_ROOT must name the directory containing vlib.exe, vlog.exe, and vsim.exe.'
}
if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = Join-Path $projectRoot 'build\regression'
}

$vlib = Join-Path $ModelSimRoot 'vlib.exe'
$vlog = Join-Path $ModelSimRoot 'vlog.exe'
$vsim = Join-Path $ModelSimRoot 'vsim.exe'
foreach ($tool in @($vlib, $vlog, $vsim)) {
    if (-not (Test-Path -LiteralPath $tool)) {
        throw "Required ModelSim executable was not found: $tool"
    }
}

$sources = @(
    (Join-Path $projectRoot 'rtl\doomgpu_pkg.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_fifo.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_cmd_assembler.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_raster_core.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_csr.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_dma_bounds.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_byte_avalon_bridge.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_vga_timing.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_vga_scanout.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_doom_ops.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_async_fifo.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_framebuffer_cache.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_platform_component.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_milestone1.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_csr.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_dma_bounds.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_dma_bad_params.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_byte_avalon_bridge.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_vga_scanout.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_doom_ops.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_platform_component.sv')
)

$tests = @(
    [pscustomobject]@{
        Top = 'tb_doomgpu_milestone1'
        Marker = 'DOOMGPU_MILESTONE1_PASS'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_csr'
        Marker = 'DOOMGPU_CSR_PASS'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_dma_bounds'
        Marker = 'DOOMGPU_DMA_BOUNDS_PASS vectors=12013'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_byte_avalon_bridge'
        Marker = 'DOOMGPU_BYTE_AVALON_BRIDGE_PASS requests=542'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_vga_scanout'
        Marker = 'DOOMGPU_VGA_SCANOUT_PASS'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_doom_ops'
        Marker = 'DOOMGPU_DOOM_OPS_PASS'
    },
    [pscustomobject]@{
        Top = 'tb_doomgpu_platform_component'
        Marker = 'DOOMGPU_PLATFORM_COMPONENT_PASS commands=3 pixels=6 vga_red=1 copy_rect=1'
    }
)

$expectedFailures = @(
    [pscustomobject]@{
        Top = 'tb_doomgpu_dma_bad_params'
        Diagnostic = 'ADDRESS_ALIGNMENT must be a positive power of two'
        Forbidden = 'DOOMGPU_DMA_BAD_PARAMS_GUARD_MISSING'
    }
)

$runDir = Join-Path $BuildDir (
    'modelsim_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff'))
New-Item -ItemType Directory -Force -Path $runDir | Out-Null

Push-Location $runDir
try {
    & $vlib work
    if ($LASTEXITCODE -ne 0) {
        throw "ModelSim vlib failed: $LASTEXITCODE"
    }

    $compileOutput = @(& $vlog -sv @sources 2>&1)
    $compileExit = $LASTEXITCODE
    $compileOutput | ForEach-Object { Write-Host $_ }
    $compileText = $compileOutput -join "`n"
    if ($compileExit -ne 0) {
        throw "ModelSim vlog failed: $compileExit"
    }
    if ($compileText -match 'Errors:\s*[1-9]' -or
        $compileText -match 'Warnings:\s*[1-9]') {
        throw 'ModelSim compilation was not warning/error clean.'
    }

    foreach ($test in $tests) {
        $simOutput = @(& $vsim -c -onfinish exit ("work." + $test.Top) `
            -do 'run -all; quit -f' 2>&1)
        $simExit = $LASTEXITCODE
        $simOutput | ForEach-Object { Write-Host $_ }
        $simText = $simOutput -join "`n"

        if ($simExit -ne 0) {
            throw "ModelSim test $($test.Top) failed: $simExit"
        }
        if ($simText -match '(?m)^\s*#?\s*\*\*\s+(Fatal|Error):') {
            throw "ModelSim test $($test.Top) emitted a fatal/error diagnostic."
        }
        if ($simText -match 'Errors:\s*[1-9]' -or
            $simText -match 'Warnings:\s*[1-9]') {
            throw "ModelSim test $($test.Top) was not warning/error clean."
        }
        if ($simText -notmatch [regex]::Escape($test.Marker)) {
            throw "ModelSim test $($test.Top) did not emit $($test.Marker)."
        }
        Write-Host "DOOMGPU_RTL_TEST_PASS top=$($test.Top)"
    }

    foreach ($test in $expectedFailures) {
        $simOutput = @(& $vsim -c -onfinish exit ("work." + $test.Top) `
            -do 'run -all; quit -f' 2>&1)
        $simOutput | ForEach-Object { Write-Host $_ }
        $simText = $simOutput -join "`n"
        if ($simText -notmatch [regex]::Escape($test.Diagnostic) -or
            $simText -match [regex]::Escape($test.Forbidden)) {
            throw "Expected-failure guard $($test.Top) did not fail for the intended reason."
        }
        Write-Host "DOOMGPU_RTL_EXPECTED_FAIL_PASS top=$($test.Top)"
    }

    $totalTests = $tests.Count + $expectedFailures.Count
    Write-Host "DOOMGPU_RTL_REGRESSION_PASS tests=$totalTests"
} finally {
    Pop-Location
}
