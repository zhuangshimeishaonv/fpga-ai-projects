[CmdletBinding()]
param(
    [string]$ModelSimRoot = $env:DOOMGPU_MODELSIM_ROOT,
    [string]$BuildDir = $env:DOOMGPU_BYTE_BRIDGE_SIM_BUILD_DIR
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

if ([string]::IsNullOrWhiteSpace($ModelSimRoot)) {
    $pathVsim = Get-Command vsim -ErrorAction SilentlyContinue
    if ($pathVsim) {
        $ModelSimRoot = Split-Path -Parent $pathVsim.Source
    }
}
if ([string]::IsNullOrWhiteSpace($ModelSimRoot)) {
    throw 'Set -ModelSimRoot or DOOMGPU_MODELSIM_ROOT.'
}
foreach ($tool in @('vlib.exe', 'vlog.exe', 'vsim.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $ModelSimRoot $tool))) {
        throw "ModelSim tool not found: $(Join-Path $ModelSimRoot $tool)"
    }
}

if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = Join-Path $projectRoot 'build\byte_bridge_sim'
}
$runDir = Join-Path $BuildDir (
    'modelsim_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff'))
New-Item -ItemType Directory -Force -Path $runDir | Out-Null

$sources = @(
    (Join-Path $projectRoot 'rtl\doomgpu_pkg.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_dma_bounds.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_byte_avalon_bridge.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_byte_avalon_bridge.sv')
)

Push-Location $runDir
try {
    & (Join-Path $ModelSimRoot 'vlib.exe') work
    if ($LASTEXITCODE -ne 0) {
        throw "ModelSim vlib failed: $LASTEXITCODE"
    }

    & (Join-Path $ModelSimRoot 'vlog.exe') -sv @sources
    if ($LASTEXITCODE -ne 0) {
        throw "ModelSim vlog failed: $LASTEXITCODE"
    }

    $simOutput = @(& (Join-Path $ModelSimRoot 'vsim.exe') -c `
        -onfinish exit work.tb_doomgpu_byte_avalon_bridge `
        -do 'run -all' 2>&1)
    $simExit = $LASTEXITCODE
    $simOutput | ForEach-Object { Write-Host $_ }
    if ($simExit -ne 0) {
        throw "ModelSim run failed: $simExit"
    }
    if (($simOutput -join "`n") -notmatch
        'DOOMGPU_BYTE_AVALON_BRIDGE_PASS') {
        throw 'Simulation exited without the required PASS marker.'
    }
    Write-Host 'DOOMGPU_BYTE_BRIDGE_SIM_PASS simulator=ModelSim'
} finally {
    Pop-Location
}
