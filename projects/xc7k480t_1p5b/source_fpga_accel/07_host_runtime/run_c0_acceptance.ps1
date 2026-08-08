[CmdletBinding()]
param(
    [string]$RuntimeRoot = 'C:\Xilinx\XDMA\llm_runtime',
    [string]$Python = 'C:\Users\viva\AppData\Local\Programs\Python\Python312\python.exe',
    [string]$DdrTool = 'C:\Xilinx\XDMA\ddr_tool\bin\xdma_ddr.exe',
    [string]$Prompt = 'Once upon a time',
    [int]$MaxNewTokens = 2
)

$ErrorActionPreference = 'Stop'
$InputAddress = '0x01000000'
$OutputAddress = '0x01100000'
$StatusAddress = '0x100300000'

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)

    Write-Host ('> {0} {1}' -f $Program, ($Arguments -join ' '))
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE"
    }
}

foreach ($path in @(
    $Python,
    $DdrTool,
    (Join-Path $RuntimeRoot 'bin\gemv_host.exe'),
    (Join-Path $RuntimeRoot 'hardware_cli.py'),
    (Join-Path $RuntimeRoot 'model\model.bin'),
    (Join-Path $RuntimeRoot 'test_vector\job.json'),
    (Join-Path $RuntimeRoot 'test_vector\input_i8.bin'),
    (Join-Path $RuntimeRoot 'test_vector\expected_i32.bin')
)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Required path does not exist: $path"
    }
}

Write-Host '=== PCIe endpoint gate ==='
$devices = @(
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object {
            $_.InstanceId -like 'PCI\VEN_10EE&DEV_7024*' -and $_.Status -eq 'OK'
        }
)
if ($devices.Count -ne 1) {
    throw "Expected exactly one active VEN_10EE&DEV_7024 endpoint; found $($devices.Count)"
}
Write-Host $devices[0].InstanceId
Invoke-Checked $DdrTool @('info')

Write-Host '=== C0 calibration gate ==='
$statusOutput = & $DdrTool peek --address $StatusAddress 2>&1
$statusExit = $LASTEXITCODE
$statusOutput | ForEach-Object { Write-Host $_ }
if ($statusExit -ne 0) {
    throw "Unable to read MIG status at $StatusAddress"
}
$statusText = $statusOutput -join "`n"
$match = [regex]::Match($statusText, 'value=(0x[0-9a-fA-F]+)')
if (-not $match.Success) {
    throw "Unable to parse MIG status from: $statusText"
}
$status = [Convert]::ToUInt32($match.Groups[1].Value.Substring(2), 16)
# Mask bits 0,2,4,6. Required values are 1,1,0,1 respectively.
if (($status -band 0x55) -ne 0x45) {
    throw ('C0 is not ready: status=0x{0:x2}, masked=0x{1:x2}, expected=0x45' -f $status, ($status -band 0x55))
}
Write-Host ('C0_READY=1 STATUS=0x{0:x2}' -f $status)

Write-Host '=== C0 memory smoke test ==='
Invoke-Checked $DdrTool @('verify', '--address', $InputAddress, '--size', '4K')
Invoke-Checked $DdrTool @('verify', '--address', $OutputAddress, '--size', '4K')

Write-Host '=== Model load ==='
$model = Join-Path $RuntimeRoot 'model\model.bin'
Invoke-Checked $DdrTool @('write', '--address', '0x00100000', '--input', $model)

Write-Host '=== Exact real-weight INT8 GEMV ==='
$job = Get-Content -LiteralPath (Join-Path $RuntimeRoot 'test_vector\job.json') -Raw | ConvertFrom-Json
$inputFile = Join-Path $RuntimeRoot 'test_vector\input_i8.bin'
$expectedFile = Join-Path $RuntimeRoot 'test_vector\expected_i32.bin'
$actualFile = Join-Path $RuntimeRoot 'test_vector\actual_i32.bin'
Invoke-Checked $DdrTool @('write', '--address', $InputAddress, '--input', $inputFile)
Invoke-Checked (Join-Path $RuntimeRoot 'bin\gemv_host.exe') @(
    'run',
    '--weights', [string]$job.weights_address,
    '--input', $InputAddress,
    '--output', $OutputAddress,
    '--rows', [string]$job.rows,
    '--cols', [string]$job.cols,
    '--timeout-ms', '10000',
    '--output-file', $actualFile,
    '--expected', $expectedFile
)

Write-Host '=== Complete hybrid tiny LLM inference ==='
$started = Get-Date
$runtimeOutput = & $Python (Join-Path $RuntimeRoot 'hardware_cli.py') `
    --skip-model-load `
    --input-address $InputAddress `
    --output-address $OutputAddress `
    --prompt $Prompt `
    --max-new-tokens $MaxNewTokens 2>&1
$runtimeExit = $LASTEXITCODE
$runtimeOutput | ForEach-Object { Write-Host $_ }
if ($runtimeExit -ne 0) {
    throw "hardware_cli.py failed with exit code $runtimeExit"
}
$runtimeText = $runtimeOutput -join "`n"
if ($Prompt -eq 'Once upon a time' -and $MaxNewTokens -eq 2 -and
    $runtimeText -notmatch 'FPGA_GEMV_CALLS=378') {
    throw 'Complete inference did not report the expected 378 FPGA GEMV calls'
}
$elapsed = ((Get-Date) - $started).TotalSeconds
Write-Host ('INFERENCE_SECONDS={0:F3}' -f $elapsed)
Write-Host 'C0 HARDWARE AND TINY LLM ACCEPTANCE PASSED'
