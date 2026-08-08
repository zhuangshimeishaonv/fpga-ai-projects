param(
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [string]$ConfigPath = 'C:\Users\viva\jtag_sample_tf_autoboot.cfg'
)

$ErrorActionPreference = 'Stop'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'

foreach ($path in @($jtagConfig, $openOcd, $ConfigPath)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Required diagnostic input is missing: $path"
    }
}

Write-Output '=== REMOTE IDENTITY ==='
hostname.exe
whoami.exe

Write-Output '=== JTAG CHAIN ==='
& $jtagConfig
if ($LASTEXITCODE -ne 0) {
    throw "jtagconfig failed with exit code $LASTEXITCODE"
}

Write-Output '=== READ-ONLY TF AUTOBOOT SAMPLE ==='
& $openOcd -f $ConfigPath
if ($LASTEXITCODE -ne 0) {
    throw "OpenOCD sampling failed with exit code $LASTEXITCODE"
}

Write-Output 'TF_REMOTE_DIAGNOSTIC_PASS'
