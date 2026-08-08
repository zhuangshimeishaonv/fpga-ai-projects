param(
    [string]$ModelSimRoot = 'E:\modeltest'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$simulationDir = Join-Path $projectRoot 'sim'
$workDir = Join-Path $simulationDir 'modelsim_throughput_work'
$evidenceDir = Join-Path $projectRoot 'verification\simulation'
$logFile = Join-Path $evidenceDir 'modelsim_throughput.log'
$vlib = Join-Path $ModelSimRoot 'win64\vlib.exe'
$vlog = Join-Path $ModelSimRoot 'win64\vlog.exe'
$vsim = Join-Path $ModelSimRoot 'win64\vsim.exe'

foreach ($tool in @($vlib, $vlog, $vsim)) {
    if (-not (Test-Path -LiteralPath $tool)) {
        throw "Missing ModelSim tool: $tool"
    }
}

New-Item -ItemType Directory -Force -Path $workDir | Out-Null
New-Item -ItemType Directory -Force -Path $evidenceDir | Out-Null
Push-Location $workDir
try {
    if (-not (Test-Path -LiteralPath (Join-Path $workDir 'work'))) {
        & $vlib work
        if ($LASTEXITCODE -ne 0) {
            throw "vlib failed with exit code $LASTEXITCODE"
        }
    }
    & $vlog -sv -work work `
        (Join-Path $projectRoot 'hardware\rtl\channel_parallel_convolver.sv') `
        (Join-Path $projectRoot 'sim\tb_channel_throughput.sv')
    if ($LASTEXITCODE -ne 0) {
        throw "vlog failed with exit code $LASTEXITCODE"
    }
    & $vsim -c -quiet -l $logFile -lib work tb_channel_throughput `
        -do 'run -all; quit -f'
    if ($LASTEXITCODE -ne 0) {
        throw "vsim failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}
