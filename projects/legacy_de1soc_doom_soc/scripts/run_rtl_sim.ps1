[CmdletBinding()]
param(
    [ValidateSet('Auto', 'ModelSim', 'Verilator', 'Docker')]
    [string]$Simulator = 'Auto',
    [string]$ModelSimRoot = $env:DOOMGPU_MODELSIM_ROOT,
    [string]$ContainerImage = $env:DOOMGPU_VERILATOR_IMAGE,
    [string]$VerilatorRoot = $env:DOOMGPU_VERILATOR_ROOT,
    [string]$HostToolchainBin = $env:DOOMGPU_HOST_TOOLCHAIN_BIN,
    [string]$BuildDir = $env:DOOMGPU_SIM_BUILD_DIR,
    [switch]$PullOnly
)

$ErrorActionPreference = 'Stop'
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($BuildDir)) {
    $BuildDir = Join-Path $projectRoot 'build\sim'
}

if ([string]::IsNullOrWhiteSpace($ContainerImage)) {
    # Keep a versioned fallback. A release manifest must replace this tag with
    # the locally verified image digest before publication.
    $ContainerImage = 'verilator/verilator:v5.050'
}

$sourceFiles = @(
    (Join-Path $projectRoot 'rtl\doomgpu_pkg.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_fifo.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_cmd_assembler.sv'),
    (Join-Path $projectRoot 'rtl\doomgpu_raster_core.sv'),
    (Join-Path $projectRoot 'sim\tb_doomgpu_milestone1.sv')
)

function Test-ModelSimRoot {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
    foreach ($tool in @('vlib.exe', 'vlog.exe', 'vsim.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Root $tool))) {
            return $false
        }
    }
    try {
        & (Join-Path $Root 'vsim.exe') -version *> $null
        return $LASTEXITCODE -eq 0
    } catch {
        return $false
    }
}

function Invoke-ModelSim {
    param([string]$Root)

    $runDir = Join-Path $BuildDir (
        'modelsim_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff'))
    New-Item -ItemType Directory -Force -Path $runDir | Out-Null
    Push-Location $runDir
    try {
        & (Join-Path $Root 'vlib.exe') work
        if ($LASTEXITCODE -ne 0) { throw "ModelSim vlib failed: $LASTEXITCODE" }

        & (Join-Path $Root 'vlog.exe') -sv @sourceFiles
        if ($LASTEXITCODE -ne 0) { throw "ModelSim vlog failed: $LASTEXITCODE" }

        $simOutput = @(& (Join-Path $Root 'vsim.exe') -c -onfinish exit `
            work.tb_doomgpu_milestone1 -do 'run -all' 2>&1)
        $simExit = $LASTEXITCODE
        $simOutput | ForEach-Object { Write-Host $_ }
        if ($simExit -ne 0) { throw "ModelSim run failed: $simExit" }
        if (($simOutput -join "`n") -notmatch 'DOOMGPU_MILESTONE1_PASS') {
            throw 'ModelSim exited successfully without the required PASS marker.'
        }
        Write-Host 'DOOMGPU_RTL_SIM_PASS simulator=ModelSim'
    } finally {
        Pop-Location
    }
}

$nativeVerilator = Get-Command verilator -ErrorAction SilentlyContinue
$verilatorExecutable = $null
if (-not [string]::IsNullOrWhiteSpace($VerilatorRoot)) {
    $candidate = Join-Path $VerilatorRoot 'bin\verilator_bin.exe'
    if (-not (Test-Path -LiteralPath $candidate)) {
        throw "Verilator binary not found under VerilatorRoot: $candidate"
    }
    $verilatorExecutable = $candidate
    $env:VERILATOR_ROOT = $VerilatorRoot
} elseif ($nativeVerilator) {
    $verilatorExecutable = $nativeVerilator.Source
}

if (-not [string]::IsNullOrWhiteSpace($HostToolchainBin)) {
    $env:PATH = $HostToolchainBin + [IO.Path]::PathSeparator + $env:PATH
}

if ([string]::IsNullOrWhiteSpace($ModelSimRoot)) {
    $pathVsim = Get-Command vsim -ErrorAction SilentlyContinue
    if ($pathVsim) {
        $ModelSimRoot = Split-Path -Parent $pathVsim.Source
    }
}
$modelSimUsable = Test-ModelSimRoot $ModelSimRoot

if ($PullOnly) {
    $Simulator = 'Docker'
}

if ($Simulator -eq 'Auto') {
    if ($modelSimUsable) {
        $Simulator = 'ModelSim'
    } elseif ($verilatorExecutable) {
        $Simulator = 'Verilator'
    } else {
        $Simulator = 'Docker'
    }
}

if ($Simulator -eq 'ModelSim') {
    if (-not $modelSimUsable) {
        throw 'ModelSimRoot does not contain a runnable vlib/vlog/vsim tool set.'
    }
    Invoke-ModelSim $ModelSimRoot
    exit 0
}

if ($Simulator -eq 'Verilator') {
    if (-not $verilatorExecutable) {
        throw 'A native Verilator executable was requested but was not found.'
    }
    $verilatorBuild = Join-Path $BuildDir 'verilator'
    New-Item -ItemType Directory -Force -Path $verilatorBuild | Out-Null
    Push-Location $projectRoot
    try {
        & $verilatorExecutable --binary --timing --assert -Wall -Wno-fatal `
            -Wno-UNUSEDPARAM -Wno-UNUSEDSIGNAL -Wno-SYNCASYNCNET `
            @sourceFiles `
            --top-module tb_doomgpu_milestone1 `
            -Mdir $verilatorBuild
        if ($LASTEXITCODE -ne 0) { throw "Verilator compile failed: $LASTEXITCODE" }
        $simulationBinary = Join-Path $verilatorBuild 'Vtb_doomgpu_milestone1.exe'
        $simOutput = @(& $simulationBinary 2>&1)
        $simExit = $LASTEXITCODE
        $simOutput | ForEach-Object { Write-Host $_ }
        if ($simExit -ne 0) { throw "RTL simulation failed: $simExit" }
        if (($simOutput -join "`n") -notmatch 'DOOMGPU_MILESTONE1_PASS') {
            throw 'Verilator exited successfully without the required PASS marker.'
        }
        Write-Host 'DOOMGPU_RTL_SIM_PASS simulator=Verilator'
    } finally {
        Pop-Location
    }
    exit 0
}

$docker = Get-Command docker -ErrorAction SilentlyContinue
if (-not $docker) {
    throw 'Docker simulation was requested but docker is not available.'
}

if ($PullOnly) {
    & $docker.Source pull $ContainerImage
    if ($LASTEXITCODE -ne 0) { throw "Docker pull failed: $LASTEXITCODE" }
    exit 0
}

$dockerBuild = Join-Path $BuildDir 'docker'
New-Item -ItemType Directory -Force -Path $dockerBuild | Out-Null
$projectMount = "${projectRoot}:/work:ro"
$buildMount = "${dockerBuild}:/sim-build"
$command = @'
set -eu
verilator --binary --timing --assert -Wall -Wno-fatal \
  -Wno-UNUSEDPARAM -Wno-UNUSEDSIGNAL -Wno-SYNCASYNCNET \
  /work/rtl/doomgpu_pkg.sv \
  /work/rtl/doomgpu_fifo.sv \
  /work/rtl/doomgpu_cmd_assembler.sv \
  /work/rtl/doomgpu_raster_core.sv \
  /work/sim/tb_doomgpu_milestone1.sv \
  --top-module tb_doomgpu_milestone1 \
  -Mdir /sim-build
/sim-build/Vtb_doomgpu_milestone1
'@

$simOutput = @(& $docker.Source run --rm `
    -v $projectMount -v $buildMount -w /work --entrypoint sh `
    $ContainerImage -lc $command 2>&1)
$simExit = $LASTEXITCODE
$simOutput | ForEach-Object { Write-Host $_ }
if ($simExit -ne 0) { throw "Containerized RTL simulation failed: $simExit" }
if (($simOutput -join "`n") -notmatch 'DOOMGPU_MILESTONE1_PASS') {
    throw 'Container simulation exited successfully without the required PASS marker.'
}
Write-Host 'DOOMGPU_RTL_SIM_PASS simulator=Docker'
