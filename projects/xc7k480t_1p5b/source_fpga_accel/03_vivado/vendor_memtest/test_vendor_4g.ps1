[CmdletBinding()]
param(
    [string]$DdrTool = 'C:\Xilinx\XDMA\ddr_tool\bin\xdma_ddr.exe',
    [switch]$SkipBench
)

$ErrorActionPreference = 'Stop'

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)

    Write-Host ('> {0} {1}' -f $Program, ($Arguments -join ' '))
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE"
    }
}

if (-not (Test-Path -LiteralPath $DdrTool)) {
    throw "DDR tool does not exist: $DdrTool"
}

Write-Host '=== Manufacturer XDMA discovery ==='
Invoke-Checked $DdrTool @('info')

# Start with tiny accesses. A failed C1 calibration then stops the test before
# any large transfer can hang or obscure which half of the address map failed.
Write-Host '=== 4 GiB DDR landmarks ==='
$landmarks = @(
    @('0x00000000', '4K'),
    @('0x40000000', '4K'),
    @('0x7ffff000', '4K'),
    @('0x80000000', '4K'),
    @('0xc0000000', '4K'),
    @('0xfffff000', '4K')
)
foreach ($case in $landmarks) {
    Invoke-Checked $DdrTool @('verify', '--address', $case[0], '--size', $case[1])
}

Write-Host '=== Boundary and large-block verification ==='
$largeCases = @(
    @('0x7ff00000', '2M'),
    @('0x70000000', '64M'),
    @('0x80000000', '64M'),
    @('0xfc000000', '64M')
)
foreach ($case in $largeCases) {
    Invoke-Checked $DdrTool @('verify', '--address', $case[0], '--size', $case[1])
}

if (-not $SkipBench) {
    Write-Host '=== Bidirectional bandwidth, one region per MIG ==='
    Invoke-Checked $DdrTool @('bench', '--address', '0x60000000', '--size', '256M', '--iterations', '5')
    Invoke-Checked $DdrTool @('bench', '--address', '0xc0000000', '--size', '256M', '--iterations', '5')
}

Write-Host 'VENDOR 4 GIB DDR TEST PASSED'
