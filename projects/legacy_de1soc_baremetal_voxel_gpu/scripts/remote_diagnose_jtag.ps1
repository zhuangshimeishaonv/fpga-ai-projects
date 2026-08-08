param(
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)

$ErrorActionPreference = 'Continue'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'

'=== Matching present PnP devices ==='
Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
    Where-Object {
        $_.FriendlyName -match 'USB.Blaster|Altera|Intel.*FPGA' -or
        $_.InstanceId -match 'VID_09FB'
    } |
    Format-List Status, Class, FriendlyName, InstanceId, Problem

'=== JTAG-related processes ==='
Get-Process jtagd, quartus_pgm, quartus_stp, system-console -ErrorAction SilentlyContinue |
    Select-Object ProcessName, Id, Path |
    Format-Table -AutoSize

'=== JTAG-related services ==='
Get-Service -ErrorAction SilentlyContinue |
    Where-Object {
        $_.Name -match 'jtag|altera' -or $_.DisplayName -match 'jtag|altera'
    } |
    Format-Table -AutoSize

'=== jtagconfig ==='
if (Test-Path -LiteralPath $jtagConfig) {
    & $jtagConfig
    "jtagconfig exit code: $LASTEXITCODE"
} else {
    "Missing: $jtagConfig"
}
