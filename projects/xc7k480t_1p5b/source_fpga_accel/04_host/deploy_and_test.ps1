[CmdletBinding()]
param(
    [string]$DdrTool = 'C:\Xilinx\XDMA\ddr_tool\bin\xdma_ddr.exe',
    [string]$GemvTool = (Join-Path $PSScriptRoot 'bin\gemv_host.exe'),
    [string]$ImageDir = (Join-Path $PSScriptRoot '..\02_memory\output'),
    [string]$VectorDir = (Join-Path $PSScriptRoot 'test_vector'),
    [switch]$SkipBench
)

$ErrorActionPreference = 'Stop'

$packagedImageDir = Join-Path $PSScriptRoot '..\model'
if (-not (Test-Path -LiteralPath $ImageDir) -and
    (Test-Path -LiteralPath (Join-Path $packagedImageDir 'load_plan.json'))) {
    $ImageDir = $packagedImageDir
}

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    Write-Host ('> {0} {1}' -f $Program, ($Arguments -join ' '))
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE"
    }
}

foreach ($path in @($DdrTool, $GemvTool, $ImageDir, $VectorDir)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Required path does not exist: $path"
    }
}

Write-Host '=== XDMA discovery ==='
Invoke-Checked $DdrTool @('info')

Write-Host '=== MIG calibration gate ==='
$statusOutput = & $DdrTool @('peek', '--address', '0x100300000') 2>&1
$statusOutput | ForEach-Object { Write-Host $_ }
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to read MIG status GPIO at 0x100300000'
}
$statusText = $statusOutput -join "`n"
if ($statusText -notmatch '(?i)0x0*cf\b') {
    throw "MIG status is not 0xCF; both DDR channels must calibrate before any DDR write"
}

Write-Host '=== Read-only MIG AXI control probes ==='
Invoke-Checked $DdrTool @('peek', '--address', '0x100000008')
Invoke-Checked $DdrTool @('peek', '--address', '0x100100008')

Write-Host '=== 4 GiB DDR landmark and boundary verification ==='
$verifyCases = @(
    @('0x00000000', '4K'),
    @('0x40000000', '4K'),
    @('0x7ffff000', '4K'),
    @('0x7ff00000', '2M'),
    @('0x80000000', '4K'),
    @('0xc0000000', '4K'),
    @('0xfffff000', '4K'),
    @('0x70000000', '64M'),
    @('0x80000000', '64M'),
    @('0xfff00000', '1M')
)
foreach ($case in $verifyCases) {
    Invoke-Checked $DdrTool @('verify', '--address', $case[0], '--size', $case[1])
}

if (-not $SkipBench) {
    Write-Host '=== Bidirectional bandwidth ==='
    Invoke-Checked $DdrTool @('bench', '--address', '0x70000000', '--size', '256M', '--iterations', '5')
    Invoke-Checked $DdrTool @('bench', '--address', '0x80000000', '--size', '256M', '--iterations', '5')
}

Write-Host '=== Sparse model load ==='
$planPath = Join-Path $ImageDir 'load_plan.json'
$plan = Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json
foreach ($segment in $plan.segments) {
    $input = Join-Path $ImageDir $segment.file
    Invoke-Checked $DdrTool @('write', '--address', [string]$segment.address, '--input', $input)
}

$job = Get-Content -LiteralPath (Join-Path $VectorDir 'job.json') -Raw | ConvertFrom-Json
$inputPath = Join-Path $VectorDir 'input_i8.bin'
$expectedPath = Join-Path $VectorDir 'expected_i32.bin'
$actualPath = Join-Path $VectorDir 'actual_i32.bin'

Write-Host '=== Exact INT8 GEMV hardware test ==='
Invoke-Checked $DdrTool @('write', '--address', [string]$job.input_address, '--input', $inputPath)
Invoke-Checked $GemvTool @(
    'run',
    '--weights', [string]$job.weights_address,
    '--input', [string]$job.input_address,
    '--output', [string]$job.output_address,
    '--rows', [string]$job.rows,
    '--cols', [string]$job.cols,
    '--output-file', $actualPath,
    '--expected', $expectedPath
)

Write-Host 'ALL HARDWARE TESTS PASSED'
